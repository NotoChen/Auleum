import CoreGraphics
import Foundation

public struct HotkeyBinding: Equatable {
    public var keyCode: Int64
    public var modifiers: CGEventFlags

    public init(keyCode: Int64, modifiers: CGEventFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(HotkeyPolicy.relevantModifiers)
    }

    public var isValid: Bool {
        let required = modifiers.intersection([.maskControl, .maskAlternate, .maskCommand])
        return (0...127).contains(keyCode) && !required.isEmpty
    }
}

/// 场景快捷键的持久化值。与主快捷键分开保存，避免场景配置影响起幕/撤幕路径。
public struct SceneHotkey: Codable, Equatable {
    public var keyCode: Int64
    public var modifiers: UInt64

    public init(keyCode: Int64, modifiers: CGEventFlags) {
        let binding = HotkeyBinding(
            keyCode: keyCode,
            modifiers: modifiers
        )
        self.keyCode = binding.keyCode
        self.modifiers = binding.modifiers.rawValue
    }

    public init(binding: HotkeyBinding) {
        self.init(keyCode: binding.keyCode, modifiers: binding.modifiers)
    }

    public var binding: HotkeyBinding {
        HotkeyBinding(
            keyCode: keyCode,
            modifiers: CGEventFlags(rawValue: modifiers)
        )
    }

    public var isValid: Bool {
        binding.isValid
    }

    public var displayString: String {
        binding.displayString
    }
}

public extension HotkeyBinding {
    var displayString: String {
        HotkeyPolicy.displayString(
            keyCode: keyCode,
            modifiers: modifiers
        )
    }
}

/// 快捷键匹配规则单独抽出来，避免事件 tap 的边界条件只能靠真机试。
public enum HotkeyPolicy {
    public static let defaultKeyCode: Int64 = 8 // kVK_ANSI_C
    public static let defaultModifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
    public static let keyCode: Int64 = defaultKeyCode
    public static let modifiers: CGEventFlags = defaultModifiers
    public static let relevantModifiers: CGEventFlags = [
        .maskControl, .maskAlternate, .maskCommand, .maskShift,
    ]

    public static func matches(eventKeyCode: Int64,
                               flags: CGEventFlags,
                               sourcePID: Int32,
                               sourceStateID: Int64? = nil,
                               expectedKeyCode: Int64 = defaultKeyCode,
                               expectedModifiers: CGEventFlags = defaultModifiers) -> Bool {
        let stateIsPhysical = sourceStateID == nil
            || sourceStateID == Int64(CGEventSourceStateID.hidSystemState.rawValue)
        return sourcePID == 0
            && stateIsPhysical
            && matchesIgnoringSource(
                eventKeyCode: eventKeyCode,
                flags: flags,
                expectedKeyCode: expectedKeyCode,
                expectedModifiers: expectedModifiers
            )
    }

    /// 已知远控来源的快捷键匹配。远控进程和虚拟 HID 的 PID/stateID 与
    /// 本机 HID 不同，调用方已自行确认来源可信后再用这个入口。
    public static func matchesIgnoringSource(eventKeyCode: Int64,
                                             flags: CGEventFlags,
                                             expectedKeyCode: Int64 = defaultKeyCode,
                                             expectedModifiers: CGEventFlags = defaultModifiers) -> Bool {
        let relevant = flags.intersection(relevantModifiers)
        let expected = expectedModifiers.intersection(relevantModifiers)
        return eventKeyCode == expectedKeyCode
            && relevant == expected
    }

    public static func displayString(keyCode: Int64, modifiers: CGEventFlags) -> String {
        let normalized = modifiers.intersection(relevantModifiers)
        var result = ""
        if normalized.contains(.maskControl) { result += "⌃" }
        if normalized.contains(.maskAlternate) { result += "⌥" }
        if normalized.contains(.maskShift) { result += "⇧" }
        if normalized.contains(.maskCommand) { result += "⌘" }
        return result + keyName(for: keyCode)
    }

    private static func keyName(for keyCode: Int64) -> String {
        switch keyCode {
        case 0: return "A"
        case 1: return "S"
        case 2: return "D"
        case 3: return "F"
        case 4: return "H"
        case 5: return "G"
        case 6: return "Z"
        case 7: return "X"
        case 8: return "C"
        case 9: return "V"
        case 11: return "B"
        case 12: return "Q"
        case 13: return "W"
        case 14: return "E"
        case 15: return "R"
        case 16: return "Y"
        case 17: return "T"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 22: return "6"
        case 23: return "5"
        case 24: return "="
        case 25: return "9"
        case 26: return "7"
        case 27: return "-"
        case 28: return "8"
        case 29: return "0"
        case 30: return "]"
        case 31: return "O"
        case 32: return "U"
        case 33: return "["
        case 34: return "I"
        case 35: return "P"
        case 36: return "Return"
        case 37: return "L"
        case 38: return "J"
        case 39: return "'"
        case 40: return "K"
        case 41: return ";"
        case 42: return "\\"
        case 43: return ","
        case 44: return "/"
        case 45: return "N"
        case 46: return "M"
        case 47: return "."
        case 48: return "Tab"
        case 49: return "Space"
        case 50: return "`"
        case 51: return "Delete"
        case 53: return "Escape"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 99: return "F3"
        case 100: return "F8"
        case 101: return "F9"
        case 103: return "F11"
        case 105: return "F13"
        case 106: return "F16"
        case 107: return "F14"
        case 109: return "F10"
        case 111: return "F12"
        case 113: return "F15"
        case 114: return "Help"
        case 115: return "Home"
        case 116: return "Page Up"
        case 117: return "Forward Delete"
        case 118: return "F4"
        case 119: return "End"
        case 120: return "F2"
        case 121: return "Page Down"
        case 122: return "F1"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 79: return "F18"
        case 80: return "F19"
        case 64: return "F17"
        case 90: return "F20"
        default: return "Key \(keyCode)"
        }
    }
}

/// 全局起幕帘快捷键。用 session 级事件 tap 消费热键，避免快捷键里的 `c`
/// 漏进当前应用；物理来源、非合成事件才触发。
public final class GlobalHotkey {
    public var onPressed: (() -> Void)?
    /// tap 被系统禁用且无法恢复时调用。调用方应尝试重建监听。
    public var onUnavailable: (() -> Void)?

    private let keyCode: Int64
    private let modifiers: CGEventFlags
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var failureReported = false
    private var reenableBreaker = ReenableCircuitBreaker()

    public init(keyCode: Int64 = HotkeyPolicy.keyCode,
                modifiers: CGEventFlags = HotkeyPolicy.modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(HotkeyPolicy.relevantModifiers)
    }

    public var isActive: Bool {
        lock.lock()
        let currentTap = tap
        lock.unlock()
        guard let currentTap else { return false }
        return CGEvent.tapIsEnabled(tap: currentTap)
    }

    @discardableResult
    public func start() -> Bool {
        stop()
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let hotkey = Unmanaged<GlobalHotkey>.fromOpaque(refcon).takeUnretainedValue()
                return hotkey.handle(type: type, event: event)
            },
            userInfo: userInfo
        ) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }

        lock.lock()
        self.tap = tap
        runLoopSource = source
        failureReported = false
        reenableBreaker = ReenableCircuitBreaker()
        lock.unlock()

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else {
            stop()
            return false
        }
        return true
    }

    public func stop() {
        lock.lock()
        let currentTap = tap
        let currentSource = runLoopSource
        tap = nil
        runLoopSource = nil
        failureReported = false
        reenableBreaker = ReenableCircuitBreaker()
        lock.unlock()

        if let currentTap { CGEvent.tapEnable(tap: currentTap, enable: false) }
        if let currentSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), currentSource, .commonModes) }
        if let currentTap { CFMachPortInvalidate(currentTap) }
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let currentTap = tap
            let tripped = reenableBreaker.isTripped || reenableBreaker.recordAttempt()
            lock.unlock()
            if !tripped, let currentTap {
                CGEvent.tapEnable(tap: currentTap, enable: true)
                if CGEvent.tapIsEnabled(tap: currentTap) {
                    lock.lock()
                    failureReported = false
                    lock.unlock()
                    return nil
                }
            }
            reportUnavailable()
            return nil
        }

        guard type == .keyDown || type == .keyUp else {
            return Unmanaged.passUnretained(event)
        }
        let sourcePID = Int32(event.getIntegerValueField(.eventSourceUnixProcessID))
        let sourceStateID = event.getIntegerValueField(.eventSourceStateID)
        let sourceUserData = event.getIntegerValueField(.eventSourceUserData)
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        // 与 InputGuard 使用同一套来源判定：带软件标记的合成事件不能
        // 通过全局快捷键绕过 Agent/远控的退出策略。
        guard sourceUserData == 0,
              HotkeyPolicy.matches(
                eventKeyCode: key,
                flags: event.flags,
                sourcePID: sourcePID,
                sourceStateID: sourceStateID,
                expectedKeyCode: keyCode,
                expectedModifiers: modifiers
              ) else {
            return Unmanaged.passUnretained(event)
        }

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        // 按住快捷键时的自动连发不能反复触发；起幕瞬间的连发会立刻
        // 进入撤幕验证，用户看起来像"刚开就关"。
        if type == .keyDown, !isRepeat {
            DispatchQueue.main.async { [weak self] in
                self?.onPressed?()
            }
        }
        return nil
    }

    private func reportUnavailable() {
        lock.lock()
        let shouldReport = !failureReported
        failureReported = true
        lock.unlock()
        guard shouldReport else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onUnavailable?()
        }
    }

    deinit {
        lock.lock()
        let currentTap = tap
        tap = nil
        runLoopSource = nil
        lock.unlock()
        if let currentTap {
            CGEvent.tapEnable(tap: currentTap, enable: false)
            CFMachPortInvalidate(currentTap)
        }
    }
}

/// 单事件 tap 多绑定全局快捷键分发器：将主快捷键与所有场景快捷键合并进
/// 同一个 `.cgSessionEventTap`，把待机态全系统按键 IPC 减少 5 倍。
public final class GlobalHotkeyDispatcher {
    public struct Entry {
        public let id: String
        public let keyCode: Int64
        public let modifiers: CGEventFlags

        public init(id: String, keyCode: Int64, modifiers: CGEventFlags) {
            self.id = id
            self.keyCode = keyCode
            self.modifiers = modifiers.intersection(HotkeyPolicy.relevantModifiers)
        }
    }

    public var onTriggered: ((String) -> Void)?
    public var onUnavailable: (() -> Void)?

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var failureReported = false
    private var reenableBreaker = ReenableCircuitBreaker()

    public init() {}

    public var isActive: Bool {
        lock.lock()
        let currentTap = tap
        lock.unlock()
        guard let currentTap else { return false }
        return CGEvent.tapIsEnabled(tap: currentTap)
    }

    public func setEntries(_ entries: [Entry]) {
        lock.lock()
        self.entries = entries
        lock.unlock()
    }

    @discardableResult
    public func start() -> Bool {
        if isActive { return true }
        stop()
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let dispatcher = Unmanaged<GlobalHotkeyDispatcher>.fromOpaque(refcon).takeUnretainedValue()
                return dispatcher.handle(type: type, event: event)
            },
            userInfo: userInfo
        ) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }

        lock.lock()
        self.tap = tap
        runLoopSource = source
        failureReported = false
        reenableBreaker = ReenableCircuitBreaker()
        lock.unlock()

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else {
            stop()
            return false
        }
        return true
    }

    public func stop() {
        lock.lock()
        let currentTap = tap
        let currentSource = runLoopSource
        tap = nil
        runLoopSource = nil
        failureReported = false
        reenableBreaker = ReenableCircuitBreaker()
        lock.unlock()

        if let currentTap { CGEvent.tapEnable(tap: currentTap, enable: false) }
        if let currentSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), currentSource, .commonModes) }
        if let currentTap { CFMachPortInvalidate(currentTap) }
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let currentTap = tap
            let tripped = reenableBreaker.isTripped || reenableBreaker.recordAttempt()
            lock.unlock()
            if !tripped, let currentTap {
                CGEvent.tapEnable(tap: currentTap, enable: true)
                if CGEvent.tapIsEnabled(tap: currentTap) {
                    lock.lock()
                    failureReported = false
                    lock.unlock()
                    return nil
                }
            }
            reportUnavailable()
            return nil
        }

        guard type == .keyDown || type == .keyUp else {
            return Unmanaged.passUnretained(event)
        }
        let sourcePID = Int32(event.getIntegerValueField(.eventSourceUnixProcessID))
        let sourceStateID = event.getIntegerValueField(.eventSourceStateID)
        let sourceUserData = event.getIntegerValueField(.eventSourceUserData)
        guard sourceUserData == 0 else {
            return Unmanaged.passUnretained(event)
        }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags

        lock.lock()
        let snapshot = entries
        lock.unlock()

        guard let matched = snapshot.first(where: { entry in
            HotkeyPolicy.matches(
                eventKeyCode: key,
                flags: flags,
                sourcePID: sourcePID,
                sourceStateID: sourceStateID,
                expectedKeyCode: entry.keyCode,
                expectedModifiers: entry.modifiers
            )
        }) else {
            return Unmanaged.passUnretained(event)
        }

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if type == .keyDown, !isRepeat {
            let triggeredID = matched.id
            DispatchQueue.main.async { [weak self] in
                self?.onTriggered?(triggeredID)
            }
        }
        return nil
    }

    private func reportUnavailable() {
        lock.lock()
        let shouldReport = !failureReported
        failureReported = true
        lock.unlock()
        guard shouldReport else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onUnavailable?()
        }
    }

    deinit {
        lock.lock()
        let currentTap = tap
        tap = nil
        runLoopSource = nil
        lock.unlock()
        if let currentTap {
            CGEvent.tapEnable(tap: currentTap, enable: false)
            CFMachPortInvalidate(currentTap)
        }
    }
}
