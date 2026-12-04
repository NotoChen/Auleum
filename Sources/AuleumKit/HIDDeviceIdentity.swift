import CoreGraphics
import Darwin
import Foundation
import IOKit

/// 一个输入 HID 设备的身份。`senderID` 来自 IOHIDEvent 的 sender，
/// 用于把 event tap 里的事件对应回 IORegistry 中的设备。
public struct HIDDeviceIdentity: Equatable, Sendable {
    public var senderID: UInt64
    public var transport: String
    public var product: String
    public var manufacturer: String
    public var isVirtual: Bool
    public var isDeniedVirtualDevice: Bool

    public init(senderID: UInt64,
                transport: String,
                product: String,
                manufacturer: String,
                isVirtual: Bool,
                isDeniedVirtualDevice: Bool) {
        self.senderID = senderID
        self.transport = transport
        self.product = product
        self.manufacturer = manufacturer
        self.isVirtual = isVirtual
        self.isDeniedVirtualDevice = isDeniedVirtualDevice
    }

    public static func classify(senderID: UInt64,
                                transport: String,
                                product: String,
                                manufacturer: String) -> HIDDeviceIdentity {
        let transportText = transport.lowercased()
        let productText = product.lowercased()
        let manufacturerText = manufacturer.lowercased()
        // `v-` 前缀只是一个弱信号：USB/蓝牙外设也可能叫 V-Track、V-PRO。
        // 只有传输层不像真实硬件时才把它当成虚拟设备，避免把物理外设
        // 放行到远程模式。
        let looksPhysical = transportText.contains("usb")
            || transportText.contains("bluetooth")
            || transportText.contains("built-in")
            || transportText.contains("internal")
            || transportText == "spi"
            || transportText == "fifo"
            || transportText == "i2c"
        let isDenied = productText.contains("karabiner")
            || manufacturerText.contains("karabiner")
            || manufacturerText.contains("pqrs")
            || productText.contains("driverkit virtualhid")
        let isVirtual = isDenied
            || transportText.contains("virtual")
            || productText.contains("virtual")
            || manufacturerText.contains("virtual")
            || (productText.hasPrefix("v-") && !looksPhysical)
        return HIDDeviceIdentity(
            senderID: senderID,
            transport: transport,
            product: product,
            manufacturer: manufacturer,
            isVirtual: isVirtual,
            isDeniedVirtualDevice: isDenied
        )
    }
}

/// 通过私有 SPI 读取事件背后的 IOHIDEvent sender，再查 IORegistry 判断
/// 它是不是虚拟 HID 设备。SPI 不可用时返回 nil，调用方仍按物理输入处理。
///
/// 这是「远程兼容模式」下放行 UU/向日葵等虚拟键盘的最后一块拼图：
/// 这类设备的 CGEvent 可能带着 PID 0 和 HID stateID 1，单看事件来源
/// 与真实键盘无法区分。
public final class HIDDeviceInspector: @unchecked Sendable {
    private typealias CopyIOHIDEvent = @convention(c) (CGEvent) -> Unmanaged<CFTypeRef>?
    private typealias GetSenderID = @convention(c) (CFTypeRef) -> UInt64

    private struct Symbols {
        let copyIOHIDEvent: CopyIOHIDEvent
        let getSenderID: GetSenderID
    }

    private static let symbols: Symbols? = {
        guard let copySymbol = loadSymbol("CGEventCopyIOHIDEvent"),
              let senderSymbol = loadSymbol("IOHIDEventGetSenderID") else {
            return nil
        }
        return Symbols(
            copyIOHIDEvent: unsafeBitCast(copySymbol, to: CopyIOHIDEvent.self),
            getSenderID: unsafeBitCast(senderSymbol, to: GetSenderID.self)
        )
    }()

    public static var isSPIAvailable: Bool {
        symbols != nil
    }

    private let lock = NSLock()
    private var cache: [UInt64: HIDDeviceIdentity] = [:]
    /// IORegistry 查不到时的负缓存。鼠标以 120–1000Hz 移动时，每次 miss
    /// 都做同步 IOKit IPC 会拖慢主线程上的事件 tap，反而更容易被系统禁用。
    private var misses: [UInt64: TimeInterval] = [:]
    private var lastCacheReset = ProcessInfo.processInfo.systemUptime
    private static let missTTL: TimeInterval = 5
    private static let cacheTTL: TimeInterval = 60

    public init() {}

    public var isAvailable: Bool {
        Self.symbols != nil
    }

    /// 返回 nil 表示无法判断，调用方应按物理输入处理（严格侧）。
    public func identify(event: CGEvent) -> HIDDeviceIdentity? {
        guard let symbols = Self.symbols,
              let eventRef = symbols.copyIOHIDEvent(event)?.takeRetainedValue() else {
            return nil
        }
        let senderID = symbols.getSenderID(eventRef)
        guard senderID != 0 else { return nil }
        let now = ProcessInfo.processInfo.systemUptime

        lock.lock()
        if now - lastCacheReset > Self.cacheTTL {
            cache.removeAll(keepingCapacity: true)
            misses.removeAll(keepingCapacity: true)
            lastCacheReset = now
        }
        if let cached = cache[senderID] {
            lock.unlock()
            return cached
        }
        if let missedAt = misses[senderID],
           now - missedAt < Self.missTTL {
            lock.unlock()
            return nil
        }
        lock.unlock()

        guard let properties = registryProperties(senderID: senderID) else {
            lock.lock()
            misses[senderID] = now
            if misses.count > 128 {
                misses.removeAll(keepingCapacity: true)
            }
            lock.unlock()
            return nil
        }
        let identity = HIDDeviceIdentity.classify(
            senderID: senderID,
            transport: properties.transport,
            product: properties.product,
            manufacturer: properties.manufacturer
        )

        lock.lock()
        if cache.count >= 128 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[senderID] = identity
        misses.removeValue(forKey: senderID)
        lock.unlock()
        return identity
    }

    private func registryProperties(
        senderID: UInt64
    ) -> (transport: String, product: String, manufacturer: String)? {
        let matching = IORegistryEntryIDMatching(senderID)
        var entry = IOServiceGetMatchingService(
            kIOMainPortDefault,
            matching
        )
        guard entry != 0 else { return nil }
        // 虚拟设备的 Transport / Product / Manufacturer 可能分散在子节点和父节点上：
        // 向上合并补齐缺失字段，直到三项都拿到或达到 4 层上限，避免子节点只有一项时早退漏判。
        var transport = ""
        var product = ""
        var manufacturer = ""
        for _ in 0..<4 {
            let current = readProperties(of: entry)
            if transport.isEmpty { transport = current.transport }
            if product.isEmpty { product = current.product }
            if manufacturer.isEmpty { manufacturer = current.manufacturer }
            if !transport.isEmpty && !product.isEmpty && !manufacturer.isEmpty {
                break
            }
            var parent: io_registry_entry_t = 0
            let result = IORegistryEntryGetParentEntry(
                entry,
                kIOServicePlane,
                &parent
            )
            IOObjectRelease(entry)
            guard result == KERN_SUCCESS, parent != 0 else {
                entry = 0
                break
            }
            entry = parent
        }
        if entry != 0 {
            IOObjectRelease(entry)
        }
        guard !transport.isEmpty || !product.isEmpty || !manufacturer.isEmpty else {
            return nil
        }
        return (transport, product, manufacturer)
    }

    private func readProperties(
        of entry: io_registry_entry_t
    ) -> (transport: String, product: String, manufacturer: String) {
        func stringProperty(_ key: String) -> String {
            guard let value = IORegistryEntryCreateCFProperty(
                entry,
                key as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() else {
                return ""
            }
            return value as? String ?? ""
        }

        let transport = stringProperty("Transport")
        let product = stringProperty("Product")
        let manufacturer = stringProperty("Manufacturer")
        return (transport, product, manufacturer)
    }

    private static func loadSymbol(_ name: String) -> UnsafeMutableRawPointer? {
        if let symbol = dlsym(
            UnsafeMutableRawPointer(bitPattern: -2),
            name
        ) {
            return symbol
        }
        let paths = [
            "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
            "/System/Library/Frameworks/IOKit.framework/IOKit",
            "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
        ]
        for path in paths {
            guard let handle = dlopen(path, RTLD_LAZY) else { continue }
            if let symbol = dlsym(handle, name) {
                return symbol
            }
        }
        return nil
    }
}
