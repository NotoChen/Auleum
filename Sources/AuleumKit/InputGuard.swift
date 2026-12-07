import AppKit
import CoreGraphics
import Foundation

/// 输入事件的纯策略层，便于单测。真正的 tap 只负责把系统事件翻译成这里的结论。
public enum InputDisposition: Equatable {
    case pass
    case block
    case beginHold
    case cancelHold
}

/// 输入来源。区分物理设备、远控进程、普通合成输入和虚拟 HID 设备。
/// 只有 `.physical` 会触发 Esc 手势/全局快捷键，也只有它始终被拦截。
public enum InputOrigin: Equatable {
    case physical
    /// 来自已知远控工具的进程（CGEventPost，来源 PID 非 0）。
    case remoteProcess
    /// 其他合成输入，或 PID 0 但 stateID 不是 HID system 的事件。
    case synthetic
    /// PID 0、stateID 1，但底层是虚拟 HID 设备。
    case virtualDevice
    case deniedProcess
    case deniedVirtualDevice

    /// 属于本机物理键盘或其本地重映射（如 Karabiner），退幕时应优先 Touch ID。
    public var isLocalPhysical: Bool {
        self == .physical || self == .deniedVirtualDevice
    }
}

/// 只用于诊断的计数；帮助判断远控键鼠最终被归为哪一类。
public struct InputGuardCounters: Equatable, Sendable {
    public var physicalBlocked = 0
    public var remotePassed = 0
    public var virtualPassed = 0
    public var virtualBlocked = 0
    public var deniedBlocked = 0

    public init() {}
}

public enum InputPolicy {
    /// CoreGraphics 没有公开的 CGEventType case，但它们会出现在 session 事件流里：
    /// 旋转/缩放手势、Dock 的 Space/Mission Control 控制流、三指滑动等。
    /// 30 与 NSEvent.magnify 共用原始值，必须按 Dock control 处理。
    public static let gestureEventRawValues: Set<UInt32> = [18, 19, 20, 29, 30, 31, 32]

    public static func isGesture(rawValue: UInt32) -> Bool {
        gestureEventRawValues.contains(rawValue)
    }

    /// 物理事件必须同时满足 PID 0 和 HID system state；只满足其一的事件
    /// 是合成/远程注入。`eventSourceUserData` 非 0 是软件设置的标记，
    /// 也按合成输入处理（RustDesk 等会用它标记自己注入的输入）。
    public static func origin(sourcePID: Int32,
                              sourceStateID: Int64,
                              sourceUserData: Int64 = 0,
                              isRemoteProcess: Bool = false,
                              isDeniedProcess: Bool = false,
                              isVirtualDevice: Bool = false,
                              isDeniedVirtualDevice: Bool = false) -> InputOrigin {
        if sourcePID != 0 {
            if isDeniedProcess { return .deniedProcess }
            if isRemoteProcess { return .remoteProcess }
            return .synthetic
        }
        guard sourceStateID == Int64(CGEventSourceStateID.hidSystemState.rawValue) else {
            return .synthetic
        }
        guard sourceUserData == 0 else { return .synthetic }
        if isDeniedVirtualDevice {
            return .deniedVirtualDevice
        }
        if isVirtualDevice {
            return .virtualDevice
        }
        return .physical
    }

    /// 物理输入一律拦；远程进程和普通合成输入放行。
    /// 虚拟 HID 设备只有在远程兼容模式下放行，避免本机 Karabiner 之类的
    /// 重映射设备绕过物理输入拦截。
    /// Esc 长按/双击和撤幕快捷键允许哪些来源触发。远程模式下已知远控进程
    /// 和虚拟 HID 也可以发起验证，最终仍要过 Touch ID 或密码。普通合成
    /// 输入不参与，避免本机 Agent 误触认证面板。
    public static func canTriggerExitGesture(origin: InputOrigin,
                                             remoteMode: Bool) -> Bool {
        switch origin {
        case .physical:
            return true
        case .remoteProcess, .virtualDevice:
            return remoteMode
        case .deniedVirtualDevice:
            // Karabiner/pqrs 重映射的是本机物理键盘，用户坐在电脑前
            // 却按不出 Esc 的体验不可接受。该路径只发起验证，仍要过
            // Touch ID/密码，不存在提权风险。
            return true
        case .synthetic, .deniedProcess:
            return false
        }
    }

    public static func disposition(rawEventType: UInt32,
                                   keyCode: Int64?,
                                   isRepeat: Bool,
                                   origin: InputOrigin,
                                   isEnabled: Bool,
                                   remoteMode: Bool = false,
                                   authenticationMode: Bool = false,
                                   passwordAuthentication: Bool = false) -> InputDisposition {
        guard isEnabled else { return .pass }
        if isGesture(rawValue: rawEventType) {
            // 系统手势没有可靠的来源，严格模式下全部拦；远程模式下远控
            // 用户需要双指滚动/切换 Space，放行由系统自行处理。
            return remoteMode ? .pass : .block
        }
        if authenticationMode {
            if passwordAuthentication {
                // 系统密码面板需要物理键盘和鼠标。远程模式下也允许已知远控
                // 来源输入密码；普通合成输入仍然拦截，避免同用户 Agent 代输。
                switch origin {
                case .physical, .deniedVirtualDevice:
                    // deniedVirtualDevice 是 Karabiner/pqrs 这类本机键盘
                    // 重映射工具；挡住它会让用户无法在密码面板输入。
                    return .pass
                case .remoteProcess, .virtualDevice:
                    return remoteMode ? .pass : .block
                case .synthetic, .deniedProcess:
                    return .block
                }
            }
            // Touch ID 使用独立硬件，认证面板不需要键盘或鼠标输入。
            // 远程模式下远控输入继续放行，但不会触发 Touch ID。
            switch origin {
            case .physical:
                return .block
            case .remoteProcess, .synthetic:
                return .pass
            case .virtualDevice:
                return remoteMode ? .pass : .block
            case .deniedProcess, .deniedVirtualDevice:
                return .block
            }
        }
        switch origin {
        case .deniedProcess:
            return .block
        case .remoteProcess, .synthetic:
            return .pass
        case .virtualDevice:
            return remoteMode ? .pass : .block
        case .physical, .deniedVirtualDevice:
            if rawEventType == CGEventType.keyDown.rawValue, keyCode == 53, !isRepeat {
                return .beginHold
            }
            if rawEventType == CGEventType.keyUp.rawValue, keyCode == 53 {
                return .cancelHold
            }
            return .block
        }
    }
}

struct DoubleEscapeRecognizer {
    private var lastDownAt: Date?

    /// 返回 true 表示这是窗口内的第二次按下，应触发退出。
    /// 拒绝负时间差（NTP 回拨时不会把几分钟前的按压误算在窗口内）。
    mutating func registerDown(at now: Date = Date(), window: TimeInterval) -> Bool {
        let boundedWindow = max(0.1, window)
        if let lastDownAt {
            let dt = now.timeIntervalSince(lastDownAt)
            if dt >= 0, dt <= boundedWindow {
                self.lastDownAt = nil
                return true
            }
        }
        lastDownAt = now
        return false
    }

    mutating func reset() {
        lastDownAt = nil
    }
}

/// 系统可能因为回调超时或输入压力反复禁用事件 tap。无限重试会让界面看起来
/// 仍在保护，实际物理输入却可能漏过去；这里用一个短窗口熔断，交给上层撤幕。
struct ReenableCircuitBreaker {
    static let threshold = 5
    static let window: TimeInterval = 10
    static let stableResetInterval: TimeInterval = 30

    private var attempts = 0
    private var windowStart: Date?
    private var lastAttempt: Date?
    private(set) var isTripped = false

    mutating func recordAttempt(at now: Date = Date()) -> Bool {
        if let windowStart {
            let dt = now.timeIntervalSince(windowStart)
            if dt >= 0, dt <= Self.window {
                attempts += 1
            } else {
                self.windowStart = now
                attempts = 1
            }
        } else {
            self.windowStart = now
            attempts = 1
        }
        lastAttempt = now
        if attempts >= Self.threshold {
            isTripped = true
        }
        return isTripped
    }

    mutating func resetIfStable(at now: Date = Date()) -> Bool {
        guard let lastAttempt else { return false }
        let dt = now.timeIntervalSince(lastAttempt)
        guard dt >= Self.stableResetInterval else {
            return false
        }
        attempts = 0
        windowStart = nil
        self.lastAttempt = nil
        isTripped = false
        return true
    }
}

/// HID 级事件拦截。
/// 规则：真实物理输入（PID 0 + HID state + 无软件标记）吞掉；合成事件放行；
/// 已知远控进程放行；虚拟 HID 设备只在远程兼容模式下放行；系统手势流单独拦。
/// 同时负责「长按 Esc」手势，触发 Touch ID。
public final class InputGuard {
    public var holdToAuthSeconds: Double {
        get { lock.lock(); defer { lock.unlock() }; return _holdToAuthSeconds }
        set { lock.lock(); _holdToAuthSeconds = newValue; lock.unlock() }
    }
    /// 两次物理 Esc 在这个窗口内按下时直接触发退出，不需要长按。
    public var doubleEscapeSeconds: Double {
        get { lock.lock(); defer { lock.unlock() }; return _doubleEscapeSeconds }
        set { lock.lock(); _doubleEscapeSeconds = newValue; lock.unlock() }
    }
    /// 幕帘期间的撤幕快捷键，必须和 GlobalHotkey 使用同一个绑定。
    public var exitHotkeyKeyCode: Int64 {
        get { lock.lock(); defer { lock.unlock() }; return _exitHotkeyKeyCode }
        set { lock.lock(); _exitHotkeyKeyCode = newValue; lock.unlock() }
    }
    public var exitHotkeyModifiers: CGEventFlags {
        get { lock.lock(); defer { lock.unlock() }; return _exitHotkeyModifiers }
        set { lock.lock(); _exitHotkeyModifiers = newValue; lock.unlock() }
    }
    public var onHoldEscape: ((InputOrigin) -> Void)?
    /// 幕帘期间再次按起幕快捷键时调用。
    public var onExitHotkey: ((InputOrigin) -> Void)?
    /// Touch ID 面板显示期间再次按物理 Esc 时取消认证。
    public var onCancelAuthentication: (() -> Void)?
    /// tap 被系统禁用且无法恢复时调用。调用方应尽快撤幕。
    public var onTapUnavailable: (() -> Void)?
    /// 已知远控进程查询。由 AppDelegate 接到 RemoteProcessRegistry。
    public var remoteProcessLookup: ((Int32) -> Bool)?
    /// 已知需要拦截的虚拟 HID/重映射进程查询。
    public var deniedProcessLookup: ((Int32) -> Bool)?
    /// 单次查锁返回 `(isRemote, isDenied)`，避免每个非零 PID 事件加两次锁。
    public var processClassificationLookup: ((Int32) -> (isRemote: Bool, isDenied: Bool))? {
        get { lock.lock(); defer { lock.unlock() }; return _processClassificationLookup }
        set { lock.lock(); _processClassificationLookup = newValue; lock.unlock() }
    }
    /// 虚拟 HID 设备识别（私有 SPI，失败时返回 nil）。
    public var deviceInspector: HIDDeviceInspector? {
        get { lock.lock(); defer { lock.unlock() }; return _deviceInspector }
        set { lock.lock(); _deviceInspector = newValue; lock.unlock() }
    }
    /// 收到来自已知远控进程或虚拟 HID 的实际输入时回调（已节流），用于按需激活远程兼容模式。
    public var onRemoteActivity: (() -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onRemoteActivity }
        set { lock.lock(); _onRemoteActivity = newValue; lock.unlock() }
    }

    /// 认证期间物理输入的放行方式。Touch ID 卡片不需要键鼠，
    /// 系统密码面板则必须收到物理键盘和鼠标。
    private enum AuthenticationInputMode {
        case none
        case biometrics
        case password
    }

    private let lock = NSLock()
    private var _holdToAuthSeconds: Double = 2.0
    private var _doubleEscapeSeconds: Double = 0.7
    private var _exitHotkeyKeyCode: Int64 = HotkeyPolicy.keyCode
    private var _exitHotkeyModifiers: CGEventFlags = HotkeyPolicy.modifiers
    private var _processClassificationLookup: ((Int32) -> (isRemote: Bool, isDenied: Bool))?
    private var _deviceInspector: HIDDeviceInspector?
    private var _onRemoteActivity: (() -> Void)?
    private var _isEnabled = false
    private var _remoteMode = false
    private var _remoteStandby = false
    private var lastRemoteActivityNotifiedAt: TimeInterval = 0
    private var inputCounters = InputGuardCounters()
    private var authenticationInputMode = AuthenticationInputMode.none
    private var tap: CFMachPort?
    private var gestureTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var gestureRunLoopSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: TapThread?
    private var tapGeneration: UInt64 = 0
    private var holdWorkItem: DispatchWorkItem?
    private var escDown = false
    private var holdOrigin: InputOrigin = .physical
    private var localEscapeTap = DoubleEscapeRecognizer()
    private var failureReported = false
    private var reenableBreaker = ReenableCircuitBreaker()
    private var lastModifierFlags: CGEventFlags = []

    /// 独立高优先级 RunLoop 线程承载 HID/手势事件 tap，避免主线程 UI 抖动导致系统超时禁用 tap。
    private final class TapThread: Thread {
        private let ready = DispatchSemaphore(value: 0)
        private let exited = DispatchSemaphore(value: 0)
        private let stateLock = NSLock()
        private var _runLoop: CFRunLoop?
        private var stopRequested = false

        var runLoop: CFRunLoop? {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _runLoop
        }

        override func main() {
            defer { exited.signal() }
            autoreleasepool {
                let current = CFRunLoopGetCurrent()
                stateLock.lock()
                _runLoop = current
                let shouldExitImmediately = stopRequested
                stateLock.unlock()
                ready.signal()
                guard !shouldExitImmediately else { return }

                // 空转源保持 RunLoop 在添加/移除 tap source 之间不退出。
                var context = CFRunLoopSourceContext()
                let keepAlive = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context)
                if let keepAlive {
                    CFRunLoopAddSource(current, keepAlive, .commonModes)
                }
                CFRunLoopRun()
                if let keepAlive {
                    CFRunLoopRemoveSource(current, keepAlive, .commonModes)
                }
            }
        }

        func startAndWaitForRunLoop() -> CFRunLoop? {
            name = "io.github.notochen.auleum.input-guard"
            qualityOfService = .userInteractive
            start()
            guard ready.wait(timeout: .now() + 2) == .success else {
                requestStop(waitTimeout: 0)
                return nil
            }
            return runLoop
        }

        func requestStop(waitTimeout: TimeInterval = 1.0) {
            stateLock.lock()
            stopRequested = true
            let loop = _runLoop
            stateLock.unlock()
            if let loop {
                CFRunLoopStop(loop)
                CFRunLoopWakeUp(loop)
            }
            if waitTimeout > 0, Thread.current != self {
                _ = exited.wait(timeout: .now() + waitTimeout)
            }
        }
    }

    public init() {}

    public var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isEnabled
    }

    public var remoteMode: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _remoteMode
        }
        set {
            setRemoteMode(newValue)
        }
    }

    /// 检测到远控进程、正等待第一帧真实远控输入触发兼容模式的待命标志。
    public var remoteStandby: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _remoteStandby
        }
        set {
            lock.lock()
            _remoteStandby = newValue
            lock.unlock()
        }
    }

    public func setRemoteMode(_ on: Bool) {
        lock.lock()
        let changed = _remoteMode != on
        _remoteMode = on
        if changed {
            // 任意方向切换模式都丢弃正在进行的 Esc 手势，避免旧状态跨模式触发验证。
            escDown = false
            localEscapeTap.reset()
            let item = holdWorkItem
            holdWorkItem = nil
            lock.unlock()
            item?.cancel()
            return
        }
        lock.unlock()
    }

    public func counters() -> InputGuardCounters {
        lock.lock()
        defer { lock.unlock() }
        return inputCounters
    }

    public func resetCounters() {
        lock.lock()
        inputCounters = InputGuardCounters()
        lock.unlock()
    }

    public var gesturesProtected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return gestureTap != nil
    }

    @discardableResult
    public func start() -> Bool {
        lock.lock()
        let existingPrimary = tap
        let existingGesture = gestureTap
        lock.unlock()
        let existingReady: Bool
        if let existingPrimary, let existingGesture {
            existingReady = CGEvent.tapIsEnabled(tap: existingPrimary)
                && CGEvent.tapIsEnabled(tap: existingGesture)
        } else {
            existingReady = false
        }
        if existingReady { return true }

        stop()

        guard let primaryTap = makePrimaryTap() else { return false }
        guard let gestureTap = makeGestureTap() else {
            CFMachPortInvalidate(primaryTap)
            return false
        }
        guard let primarySource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, primaryTap, 0),
              let gestureSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, gestureTap, 0) else {
            CFMachPortInvalidate(primaryTap)
            CFMachPortInvalidate(gestureTap)
            return false
        }

        let thread = TapThread()
        guard let runLoop = thread.startAndWaitForRunLoop() else {
            CFMachPortInvalidate(primaryTap)
            CFMachPortInvalidate(gestureTap)
            return false
        }

        lock.lock()
        tapGeneration &+= 1
        self.tap = primaryTap
        self.gestureTap = gestureTap
        self.runLoopSource = primarySource
        self.gestureRunLoopSource = gestureSource
        self.tapRunLoop = runLoop
        self.tapThread = thread
        failureReported = false
        reenableBreaker = ReenableCircuitBreaker()
        lock.unlock()

        CFRunLoopAddSource(runLoop, primarySource, .commonModes)
        CFRunLoopAddSource(runLoop, gestureSource, .commonModes)
        CFRunLoopWakeUp(runLoop)
        CGEvent.tapEnable(tap: primaryTap, enable: true)
        CGEvent.tapEnable(tap: gestureTap, enable: true)

        guard CGEvent.tapIsEnabled(tap: primaryTap), CGEvent.tapIsEnabled(tap: gestureTap) else {
            stop()
            return false
        }
        return true
    }

    public func setEnabled(_ on: Bool) {
        // 起幕时抓取当前物理 HID 修饰键快照（如快捷键 ⌃⌥⌘C 仍按着），
        // 避免用户随后松开快捷键修饰键时被误当成新按下而吞掉导致修饰键黏连。
        let initialPhysicalMods: CGEventFlags = on
            ? CGEventSource.flagsState(.hidSystemState).intersection(HotkeyPolicy.relevantModifiers)
            : []
        lock.lock()
        _isEnabled = on
        lastModifierFlags = initialPhysicalMods
        if !on {
            authenticationInputMode = .none
            escDown = false
            localEscapeTap.reset()
            let item = holdWorkItem
            holdWorkItem = nil
            lock.unlock()
            item?.cancel()
            return
        }
        lock.unlock()
    }

    /// Touch ID 面板显示期间，物理键盘/鼠标仍被吞掉；Touch ID 使用独立硬件。
    /// 合成输入继续放行，避免误伤正在执行任务的 Agent。
    /// 传入 `false` 会同时退出密码认证模式。
    public func setAuthenticationMode(_ on: Bool) {
        setAuthenticationInputMode(on ? .biometrics : .none)
    }

    /// 系统密码面板显示期间，物理输入必须送达面板；合成输入一律拦截，
    /// 防止同用户下的 Agent 代替用户输入密码。
    public func setPasswordAuthenticationMode(_ on: Bool) {
        setAuthenticationInputMode(on ? .password : .none)
    }

    private func setAuthenticationInputMode(_ mode: AuthenticationInputMode) {
        lock.lock()
        authenticationInputMode = mode
        if mode != .none {
            escDown = false
            localEscapeTap.reset()
            let item = holdWorkItem
            holdWorkItem = nil
            lock.unlock()
            item?.cancel()
            return
        }
        lock.unlock()
    }

    private var currentAuthenticationInputMode: AuthenticationInputMode {
        lock.lock()
        defer { lock.unlock() }
        return authenticationInputMode
    }

    /// 由后台 watchdog 定期调用。返回 false 表示至少一个 tap 已经无法恢复。
    public func healthCheck() -> Bool {
        lock.lock()
        let enabled = _isEnabled
        let primary = tap
        let gesture = gestureTap
        let gen = tapGeneration
        lock.unlock()

        guard enabled else { return true }
        guard let primary, let gesture else {
            reportUnavailable(generation: gen)
            return false
        }

        for target in [primary, gesture] where !CGEvent.tapIsEnabled(tap: target) {
            guard isCurrentGeneration(gen) else { return true }
            guard reenable(target, generation: gen) else {
                reportUnavailable(generation: gen)
                return false
            }
        }
        guard isCurrentGeneration(gen) else { return true }
        let ok = CGEvent.tapIsEnabled(tap: primary) && CGEvent.tapIsEnabled(tap: gesture)
        if ok {
            resetFailure(generation: gen)
            lock.lock()
            if tapGeneration == gen {
                _ = reenableBreaker.resetIfStable()
            }
            lock.unlock()
        } else {
            reportUnavailable(generation: gen)
        }
        return ok
    }

    public func stop() {
        lock.lock()
        tapGeneration &+= 1
        let primary = tap
        let gesture = gestureTap
        let primarySource = runLoopSource
        let gestureSource = gestureRunLoopSource
        let runLoop = tapRunLoop
        let thread = tapThread
        tap = nil
        gestureTap = nil
        runLoopSource = nil
        gestureRunLoopSource = nil
        tapRunLoop = nil
        tapThread = nil
        _isEnabled = false
        authenticationInputMode = .none
        failureReported = false
        reenableBreaker = ReenableCircuitBreaker()
        escDown = false
        localEscapeTap.reset()
        lastModifierFlags = []
        let item = holdWorkItem
        holdWorkItem = nil
        lock.unlock()

        item?.cancel()
        if let primary { CGEvent.tapEnable(tap: primary, enable: false) }
        if let gesture { CGEvent.tapEnable(tap: gesture, enable: false) }
        if let runLoop {
            if let primarySource {
                CFRunLoopRemoveSource(runLoop, primarySource, .commonModes)
            }
            if let gestureSource {
                CFRunLoopRemoveSource(runLoop, gestureSource, .commonModes)
            }
        }
        if let primary { CFMachPortInvalidate(primary) }
        if let gesture { CFMachPortInvalidate(gesture) }
        // 等待 TapThread 退出 CFRunLoopRun，保证回调不再解引用 self（消除 UAF）。
        if let thread {
            thread.requestStop(waitTimeout: 1.0)
        } else if let runLoop {
            CFRunLoopStop(runLoop)
            CFRunLoopWakeUp(runLoop)
        }
    }

    private func makePrimaryTap() -> CFMachPort? {
        var mask: CGEventMask = 0
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged,
            .mouseMoved,
            .leftMouseDown, .leftMouseUp,
            .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .scrollWheel,
            .tabletPointer, .tabletProximity,
        ]
        for type in types { mask |= (CGEventMask(1) << type.rawValue) }
        // NX_SYSDEFINED (14)：顶排亮度、音量、媒体、调度中心、启动台等功能键。
        mask |= (CGEventMask(1) << 14)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        return CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let guarder = Unmanaged<InputGuard>.fromOpaque(refcon).takeUnretainedValue()
                return guarder.handlePrimary(type: type, event: event)
            },
            userInfo: userInfo
        )
    }

    private func makeGestureTap() -> CFMachPort? {
        var mask: CGEventMask = 0
        for rawValue in InputPolicy.gestureEventRawValues {
            mask |= (CGEventMask(1) << rawValue)
        }

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        return CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let guarder = Unmanaged<InputGuard>.fromOpaque(refcon).takeUnretainedValue()
                return guarder.handleGesture(type: type, event: event)
            },
            userInfo: userInfo
        )
    }

    private func handlePrimary(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let primary = tap
            let gen = tapGeneration
            lock.unlock()
            if !reenable(primary, generation: gen) {
                reportUnavailable(generation: gen)
            }
            return nil
        }

        // 单次加锁抓取热路径状态快照，避免 120–1000 Hz HID 事件循环反复争锁。
        lock.lock()
        let enabled = _isEnabled
        var remoteMode = _remoteMode
        let standby = _remoteStandby
        let authInputMode = authenticationInputMode
        lock.unlock()

        // 未启用时直接放行，避免为每个事件查 IORegistry 和分类来源。
        guard enabled else { return Unmanaged.passUnretained(event) }
        let sourcePID = Int32(event.getIntegerValueField(.eventSourceUnixProcessID))
        let sourceStateID = event.getIntegerValueField(.eventSourceStateID)
        let sourceUserData = event.getIntegerValueField(.eventSourceUserData)
        let origin = inputOrigin(
            pid: sourcePID,
            stateID: sourceStateID,
            userData: sourceUserData,
            event: event,
            inspectVirtualHID: remoteMode || standby
        )
        // 待命态一旦收到真实远控进程或虚拟 HID 输入，立即当帧提升为远程兼容模式，
        // 保证第一帧鼠标移动/点击不丢失，同时通知上层显露指针并续期活跃窗口。
        if origin == .remoteProcess || origin == .virtualDevice {
            if standby && !remoteMode {
                setRemoteMode(true)
                remoteMode = true
                notifyRemoteActivity(force: true)
            } else if remoteMode || standby {
                notifyRemoteActivity(force: false)
            }
        }
        let authenticationMode = authInputMode != .none
        let passwordAuthentication = authInputMode == .password

        if type == .flagsChanged {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let currentMods = event.flags.intersection(HotkeyPolicy.relevantModifiers)
            let pass: Bool
            if origin.isLocalPhysical {
                // 仅使用物理来源维护 lastModifierFlags，避免合成/远控事件污染子集判断。
                lock.lock()
                let previousMods = lastModifierFlags
                lastModifierFlags = currentMods
                lock.unlock()
                if passwordAuthentication {
                    pass = true
                } else if keyCode == 57 || keyCode == 63 {
                    pass = false
                } else {
                    pass = currentMods.isStrictSubset(of: previousMods)
                }
            } else {
                pass = Self.shouldPassNonPhysicalFlagsChanged(
                    origin: origin,
                    remoteMode: remoteMode,
                    passwordAuthentication: passwordAuthentication
                )
            }
            return pass ? Unmanaged.passUnretained(event) : nil
        }

        let keyCode: Int64? = (type == .keyDown || type == .keyUp)
            ? event.getIntegerValueField(.keyboardEventKeycode)
            : nil
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let flags = event.flags

        let canTriggerExit = enabled && InputPolicy.canTriggerExitGesture(
            origin: origin,
            remoteMode: remoteMode
        )
        if canTriggerExit, let keyCode,
           type == .keyDown || type == .keyUp {
            // Touch ID 认证期间只允许本机物理键盘（含 Karabiner）按 Esc 取消，
            // 避免远控用户在 Vim/弹窗里按 Esc 误取消本机 Touch ID 面板。
            let canCancelAuth = passwordAuthentication || origin.isLocalPhysical
            if authenticationMode, keyCode == 53, canCancelAuth {
                if type == .keyDown, !isRepeat {
                    DispatchQueue.main.async { [weak self] in
                        self?.onCancelAuthentication?()
                    }
                }
                return nil
            }

            if !authenticationMode {
                let hotkeyMatches: Bool
                if origin == .physical {
                    hotkeyMatches = HotkeyPolicy.matches(
                        eventKeyCode: keyCode,
                        flags: flags,
                        sourcePID: sourcePID,
                        sourceStateID: sourceStateID,
                        expectedKeyCode: exitHotkeyKeyCode,
                        expectedModifiers: exitHotkeyModifiers
                    )
                } else {
                    // 远控进程和虚拟 HID 的 PID/stateID 不是本机 HID 来源，
                    // 但远程模式下应能用同一个快捷键发起验证。
                    hotkeyMatches = HotkeyPolicy.matchesIgnoringSource(
                        eventKeyCode: keyCode,
                        flags: flags,
                        expectedKeyCode: exitHotkeyKeyCode,
                        expectedModifiers: exitHotkeyModifiers
                    )
                }
                if hotkeyMatches {
                    if type == .keyDown, !isRepeat {
                        DispatchQueue.main.async { [weak self] in
                            self?.onExitHotkey?(origin)
                        }
                    }
                    return nil
                }
            }

            // 远控输入在远程软件里经常连按 Esc（Vim/取消弹窗），仅本机物理来源走双击 Esc；
            // 远控用户可通过撤幕快捷键退出，避免误触退出认证。
            if !authenticationMode, origin.isLocalPhysical, keyCode == 53, type == .keyDown, !isRepeat {
                lock.lock()
                // 已持有 lock，必须读取内部存储字段 _doubleEscapeSeconds，切勿经计算属性递归加锁。
                let triggered = localEscapeTap.registerDown(window: _doubleEscapeSeconds)
                if triggered {
                    escDown = false
                    let item = holdWorkItem
                    holdWorkItem = nil
                    lock.unlock()
                    item?.cancel()
                    DispatchQueue.main.async { [weak self] in
                        self?.onHoldEscape?(origin)
                    }
                    return nil
                }
                lock.unlock()
            }
        }

        let disposition = InputPolicy.disposition(
            rawEventType: type.rawValue,
            keyCode: keyCode,
            isRepeat: isRepeat,
            origin: origin,
            isEnabled: enabled,
            remoteMode: remoteMode,
            authenticationMode: authenticationMode,
            passwordAuthentication: passwordAuthentication
        )
        record(origin: origin, disposition: disposition)

        switch disposition {
        case .pass:
            return Unmanaged.passUnretained(event)
        case .block:
            return nil
        case .beginHold:
            scheduleHold(origin: origin)
            return nil
        case .cancelHold:
            cancelHold()
            return nil
        }
    }

    private func record(origin: InputOrigin,
                        disposition: InputDisposition) {
        lock.lock()
        switch disposition {
        case .block:
            switch origin {
            case .physical:
                inputCounters.physicalBlocked += 1
            case .virtualDevice:
                inputCounters.virtualBlocked += 1
            case .deniedProcess, .deniedVirtualDevice:
                inputCounters.deniedBlocked += 1
            case .remoteProcess, .synthetic:
                break
            }
        case .pass:
            switch origin {
            case .remoteProcess:
                inputCounters.remotePassed += 1
            case .virtualDevice:
                inputCounters.virtualPassed += 1
            default:
                break
            }
        case .beginHold, .cancelHold:
            break
        }
        lock.unlock()
    }

    private func notifyRemoteActivity(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let shouldNotify = force || (now - lastRemoteActivityNotifiedAt >= 2.0)
        if shouldNotify {
            lastRemoteActivityNotifiedAt = now
        }
        lock.unlock()
        guard shouldNotify else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onRemoteActivity?()
        }
    }

    private func inputOrigin(pid: Int32,
                             stateID: Int64,
                             userData: Int64,
                             event: CGEvent,
                             inspectVirtualHID: Bool) -> InputOrigin {
        let isRemoteProcess: Bool
        let isDeniedProcess: Bool
        if pid != 0 {
            if let lookup = processClassificationLookup {
                let classified = lookup(pid)
                isRemoteProcess = classified.isRemote
                isDeniedProcess = classified.isDenied
            } else {
                isRemoteProcess = remoteProcessLookup?(pid) ?? false
                isDeniedProcess = deniedProcessLookup?(pid) ?? false
            }
        } else {
            isRemoteProcess = false
            isDeniedProcess = false
        }
        var isVirtualDevice = false
        var isDeniedVirtualDevice = false
        // 只在远程模式或待命态、且事件看起来像物理输入时才查设备，避免每个事件都走 IORegistry。
        if pid == 0,
           stateID == Int64(CGEventSourceStateID.hidSystemState.rawValue),
           userData == 0,
           inspectVirtualHID,
           let deviceInspector,
           let identity = deviceInspector.identify(event: event) {
            isVirtualDevice = identity.isVirtual
            isDeniedVirtualDevice = identity.isDeniedVirtualDevice
        }
        return InputPolicy.origin(
            sourcePID: pid,
            sourceStateID: stateID,
            sourceUserData: userData,
            isRemoteProcess: isRemoteProcess,
            isDeniedProcess: isDeniedProcess,
            isVirtualDevice: isVirtualDevice,
            isDeniedVirtualDevice: isDeniedVirtualDevice
        )
    }

    private func handleGesture(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let gesture = gestureTap
            let gen = tapGeneration
            lock.unlock()
            if !reenable(gesture, generation: gen) {
                reportUnavailable(generation: gen)
            }
            return nil
        }
        guard isEnabled else { return Unmanaged.passUnretained(event) }
        // 远控用户需要双指滚动/切换 Space；严格模式下仍然吞掉全部手势。
        return remoteMode ? Unmanaged.passUnretained(event) : nil
    }

    private func isCurrentGeneration(_ generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return tapGeneration == generation
    }

    private func reenable(_ target: CFMachPort?, generation: UInt64) -> Bool {
        guard let target, isCurrentGeneration(generation) else { return false }
        if !CGEvent.tapIsEnabled(tap: target) {
            lock.lock()
            guard tapGeneration == generation else {
                lock.unlock()
                return false
            }
            if reenableBreaker.isTripped {
                lock.unlock()
                return false
            }
            let tripped = reenableBreaker.recordAttempt()
            lock.unlock()
            guard !tripped else { return false }
            CGEvent.tapEnable(tap: target, enable: true)
        }
        return CGEvent.tapIsEnabled(tap: target)
    }

    private func scheduleHold(origin: InputOrigin) {
        lock.lock()
        guard !escDown else {
            lock.unlock()
            return
        }
        escDown = true
        holdOrigin = origin
        let previous = holdWorkItem
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldFire = self._isEnabled && self.escDown
            let triggerOrigin = self.holdOrigin
            self.lock.unlock()
            guard shouldFire else { return }
            self.onHoldEscape?(triggerOrigin)
        }
        holdWorkItem = item
        lock.unlock()
        previous?.cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + holdToAuthSeconds, execute: item)
    }

    private func cancelHold() {
        lock.lock()
        escDown = false
        let item = holdWorkItem
        holdWorkItem = nil
        lock.unlock()
        item?.cancel()
    }

    private func reportUnavailable(generation: UInt64) {
        lock.lock()
        guard tapGeneration == generation else {
            lock.unlock()
            return
        }
        let shouldReport = !failureReported
        failureReported = true
        lock.unlock()
        guard shouldReport else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrentGeneration(generation) else { return }
            self.onTapUnavailable?()
        }
    }

    private func resetFailure(generation: UInt64) {
        lock.lock()
        if tapGeneration == generation {
            failureReported = false
        }
        lock.unlock()
    }

    /// 非物理来源的 `flagsChanged` 放行策略（便于单测覆盖）。
    static func shouldPassNonPhysicalFlagsChanged(
        origin: InputOrigin,
        remoteMode: Bool,
        passwordAuthentication: Bool
    ) -> Bool {
        switch origin {
        case .deniedProcess, .deniedVirtualDevice:
            return false
        case .synthetic:
            return !passwordAuthentication
        case .remoteProcess:
            return true
        case .virtualDevice:
            return remoteMode
        case .physical:
            return passwordAuthentication
        }
    }

    deinit {
        // tap 的 refcon 是 passUnretained(self)：未显式 stop 就释放会悬空。
        // 正常生命周期里 AppDelegate 会一直持有并在 teardown 调用 stop()；
        // 这里同步停止 TapThread 并等待退出，确保回调彻底结束后才释放内存。
        lock.lock()
        let primary = tap
        let gesture = gestureTap
        let runLoop = tapRunLoop
        let thread = tapThread
        tap = nil
        gestureTap = nil
        tapRunLoop = nil
        tapThread = nil
        lock.unlock()
        if let primary {
            CGEvent.tapEnable(tap: primary, enable: false)
            CFMachPortInvalidate(primary)
        }
        if let gesture {
            CGEvent.tapEnable(tap: gesture, enable: false)
            CFMachPortInvalidate(gesture)
        }
        if let thread {
            thread.requestStop(waitTimeout: 1.0)
        } else if let runLoop {
            CFRunLoopStop(runLoop)
            CFRunLoopWakeUp(runLoop)
        }
    }

}
