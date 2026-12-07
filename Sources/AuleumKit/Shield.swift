import AppKit
import CoreGraphics

/// 幕帘：默认把显示器 gamma 设为统一纯色，黑在输出层，framebuffer 采集不受影响。
/// 认证时需要让系统 Touch ID 面板显形，才临时恢复 gamma 并用黑色窗口盖住桌面；
/// 这些窗口留在 Dock/菜单栏之上、系统面板之下，验证前不会露出 Dock。
public final class Shield {
    private var authWindows: [CGDirectDisplayID: NSWindow] = [:]
    public private(set) var isUp = false
    /// 输出层纯色失效时在主线程回调；调用方保持幕帘状态、记录降级并重试。
    public var onUnavailable: ((String) -> Void)?
    public private(set) var lastError: String?
    /// 幕帘期间是否隐藏鼠标指针（设置里可关）。
    public var hidesCursor = true
    /// 远程兼容模式：远控端需要看到指针，否则鼠标完全不可见。
    public var remoteMode = false {
        didSet {
            if oldValue != remoteMode { applyCursorVisibility() }
        }
    }
    /// 输出层纯色。gamma 表没有空间信息，不能承载图片或文字。
    public var backgroundColor: AuleumColor = .black
    private var cursorHidden = false
    private var cursorRevealedForAuth = false
    private let blackout = DisplayBlackout()
    private var refreshTimer: Timer?
    private var targetDisplayIDs: Set<CGDirectDisplayID> = []
    public var displayIDs: Set<CGDirectDisplayID> { targetDisplayIDs }
    /// 当前实际处于遮挡中的显示器集合（认证态看黑窗，常规态看 gamma）。
    public var coveredDisplayIDs: Set<CGDirectDisplayID> {
        demotedForAuth ? Set(authWindows.keys) : blackout.blackedDisplayIDs
    }

    private var demotedForAuth = false
    private var lastPartialFailureAt: TimeInterval?

    public init() {}

    deinit {
        lower()
    }

    public static func supportsOutputBlackout(_ displayID: CGDirectDisplayID) -> Bool {
        DisplayBlackout.supportsBlackout(displayID)
    }

    /// 硬件镜像的从属屏不在 `NSScreen.screens` 里，但用户看到的画面同样
    /// 来自该显示器的输出。主屏被遮挡时把从属屏一并纳入 gamma 目标，
    /// 避免投影/镜像副屏露出桌面。从属屏写入失败不影响主屏的成败判定。
    static func expandingHardwareMirrors(
        of displayIDs: Set<CGDirectDisplayID>
    ) -> Set<CGDirectDisplayID> {
        guard !displayIDs.isEmpty else { return [] }
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
            return displayIDs
        }
        var online = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &online, &count) == .success else {
            return displayIDs
        }
        var result = displayIDs
        for display in online.prefix(Int(count)) {
            let master = CGDisplayMirrorsDisplay(display)
            if master != 0, displayIDs.contains(master) {
                result.insert(display)
            }
        }
        return result
    }

    @discardableResult
    public func raise(displayIDs: [CGDirectDisplayID]? = nil) -> Bool {
        guard !isUp else { return true }
        let screens = ScreenInventory.current()
        guard !screens.isEmpty else {
            lastError = "没有可用的显示器"
            return false
        }
        demotedForAuth = false
        cursorRevealedForAuth = false
        lastError = nil

        let targets = Set(displayIDs ?? screens.map(\.displayID))
        guard !targets.isEmpty else {
            lastError = "没有需要输出层遮挡的显示器"
            return false
        }
        targetDisplayIDs = targets
        let expanded = Self.expandingHardwareMirrors(of: targets)
        guard blackout.apply(to: Array(expanded), color: backgroundColor),
              blackout.blackedDisplayIDs.isSuperset(of: targets) else {
            let failed = targets.filter { !blackout.blackedDisplayIDs.contains($0) }
            // 不能把 sharingType=.none 的黑窗当成默认 fallback：它只覆盖尊重窗口
            // 共享排除的采集链路，不能覆盖硬件采集/私有采集路径。失败只上报，由上层保持幕帘状态。
            blackout.restoreAll()
            lastError = "显示器 \(failed.map(String.init).joined(separator: ",")) 不支持输出层黑幕"
            return false
        }
        isUp = true
        applyCursorVisibility()
        startRefreshTimer()
        return true
    }

    public func lower() {
        stopRefreshTimer()
        closeAuthWindows()
        blackout.restoreAll()
        isUp = false
        demotedForAuth = false
        cursorRevealedForAuth = false
        targetDisplayIDs.removeAll()
        if cursorHidden {
            CGDisplayShowCursor(kCGNullDirectDisplay)
            cursorHidden = false
        }
    }

    @discardableResult
    public func demoteForAuth() -> Bool {
        guard isUp, !demotedForAuth else { return isUp }
        let screens = ScreenInventory.current().filter {
            targetDisplayIDs.contains($0.displayID)
        }
        guard !screens.isEmpty else {
            reportUnavailable("认证前没有可用的输出层幕帘显示器")
            return false
        }
        demotedForAuth = true
        // 先用遮挡窗盖住桌面并立刻刷新合成，再恢复 gamma，减少切层闪露。
        buildAuthWindows(
            for: screens,
            level: AuthWindowLevel.value,
            ignoresMouseEvents: false
        )
        CATransaction.flush()
        blackout.restoreAll()
        return true
    }

    public func restoreLevel() {
        guard isUp, demotedForAuth else { return }
        demotedForAuth = false
        cursorRevealedForAuth = false
        let expanded = Self.expandingHardwareMirrors(of: targetDisplayIDs)
        // 先涂回 gamma、再关认证黑窗：黑窗还盖着时恢复 gamma 不会闪。
        // 若恢复失败，保持 demotedForAuth = false（使 refreshBlackout / reconfigure 持续重试 gamma，
        // 且 coveredDisplayIDs 真实反映未恢复，防止误清 veilDegraded），仅临时保留 authWindows 防露桌面。
        guard blackout.apply(to: Array(expanded), color: backgroundColor),
              blackout.blackedDisplayIDs.isSuperset(of: targetDisplayIDs) else {
            blackout.restoreAll()
            reportUnavailable("认证结束后无法恢复输出层黑幕")
            return
        }
        closeAuthWindows()
        applyCursorVisibility()
    }

    /// gamma 会在唤醒/显示器重配后被系统重置，定时补涂。
    /// 单个或全部显示器失败时都保持其余健康屏幕的黑幕并持续重试，不主动撤幕。
    public func refreshBlackout() {
        guard isUp, !demotedForAuth else { return }
        let needsReapply = !blackout.blackedDisplayIDs.isSuperset(of: targetDisplayIDs)
            || !authWindows.isEmpty
        if !needsReapply, blackout.refresh() { return }

        // refresh() 返回 false 时（包括镜像从属屏漂移被移出 blackedDisplayIDs），
        // 必须立刻对完整 expanded 集合重涂，绝不再盲调第二次 refresh() 掩盖失败屏。
        let expanded = Self.expandingHardwareMirrors(of: targetDisplayIDs)
        let applied = blackout.apply(to: Array(expanded), color: backgroundColor)
        if applied, blackout.blackedDisplayIDs.isSuperset(of: expanded), blackout.refresh() {
            if !authWindows.isEmpty {
                closeAuthWindows()
                applyCursorVisibility()
            }
            return
        }

        let missing = targetDisplayIDs.subtracting(blackout.blackedDisplayIDs)
        if missing.isEmpty {
            if !authWindows.isEmpty {
                closeAuthWindows()
                applyCursorVisibility()
            }
            // 目标屏都还在遮挡，只是某个镜像从属屏写不进去：保持幕帘并上报。
            if shouldReportPartialFailure() {
                reportUnavailable("镜像显示器无法维持输出层黑幕")
            }
            return
        }
        if missing.count < targetDisplayIDs.count {
            if shouldReportPartialFailure() {
                reportUnavailable("显示器 \(missing.sorted().map(String.init).joined(separator: ",")) 无法维持输出层黑幕")
            }
            return
        }
        if shouldReportPartialFailure() {
            reportUnavailable("显示器无法维持输出层黑幕")
        }
    }

    private func shouldReportPartialFailure() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let lastPartialFailureAt,
           now - lastPartialFailureAt < 30 {
            return false
        }
        lastPartialFailureAt = now
        return true
    }

    /// 单屏角色变化时只更新 gamma 目标集合；不再纳入集合的屏幕恢复原色表。
    @discardableResult
    public func reconfigure(displayIDs: [CGDirectDisplayID]) -> Bool {
        guard isUp else { return raise(displayIDs: displayIDs) }
        targetDisplayIDs = Set(displayIDs)
        guard !targetDisplayIDs.isEmpty else {
            lower()
            return true
        }
        if demotedForAuth {
            closeAuthWindows()
            let targets = ScreenInventory.current().filter {
                targetDisplayIDs.contains($0.displayID)
            }
            guard !targets.isEmpty else {
                reportUnavailable("认证期间输出层幕帘显示器已全部断开")
                return false
            }
            buildAuthWindows(
                for: targets,
                level: AuthWindowLevel.value,
                ignoresMouseEvents: false
            )
            return true
        }
        let expanded = Self.expandingHardwareMirrors(of: targetDisplayIDs)
        let applied = blackout.apply(to: Array(expanded), color: backgroundColor)
        if !applied || !blackout.blackedDisplayIDs.isSuperset(of: targetDisplayIDs) {
            let missing = targetDisplayIDs.subtracting(blackout.blackedDisplayIDs)
            // 保留已成功遮挡的健康屏幕，不整机撤黑，上报缺失屏给上层降级重试。
            reportUnavailable(
                missing.isEmpty
                    ? "显示器变化后无法恢复输出层黑幕"
                    : "显示器 \(missing.sorted().map(String.init).joined(separator: ",")) 不支持或无法恢复输出层黑幕"
            )
            applyCursorVisibility()
            return false
        }
        if !authWindows.isEmpty {
            closeAuthWindows()
        }
        applyCursorVisibility()
        return true
    }

    /// 显示器热插拔/分辨率变化时重建，保留既有分屏目标子集，避免覆写单屏排除配置。
    @discardableResult
    public func rebuildIfNeeded() -> Bool {
        guard isUp else { return true }
        let screens = ScreenInventory.current()
        guard !screens.isEmpty else {
            reportUnavailable("所有显示器已断开")
            return false
        }

        let currentIDs = Set(screens.map(\.displayID))
        let preserved = targetDisplayIDs.intersection(currentIDs)
        targetDisplayIDs = preserved.isEmpty ? currentIDs : preserved
        let targetScreens = screens.filter { targetDisplayIDs.contains($0.displayID) }
        for displayID in authWindows.keys where !targetDisplayIDs.contains(displayID) {
            if let window = authWindows.removeValue(forKey: displayID) {
                window.orderOut(nil)
                window.close()
            }
        }

        if demotedForAuth {
            for screen in targetScreens {
                if let window = authWindows[screen.displayID] {
                    if window.frame != screen.frame {
                        window.setFrame(screen.frame, display: true)
                    }
                    window.backgroundColor = backgroundColor.nsColor
                    window.level = AuthWindowLevel.value
                    window.ignoresMouseEvents = false
                } else {
                    authWindows[screen.displayID] = makeWindow(
                        for: screen,
                        level: AuthWindowLevel.value,
                        ignoresMouseEvents: false
                    )
                }
            }
        } else {
            let expanded = Self.expandingHardwareMirrors(of: currentIDs)
            let applied = blackout.apply(to: Array(expanded), color: backgroundColor)
            if !applied || !blackout.blackedDisplayIDs.isSuperset(of: currentIDs) {
                let missing = currentIDs.subtracting(blackout.blackedDisplayIDs)
                reportUnavailable(
                    missing.isEmpty
                        ? "显示器变化后无法恢复输出层黑幕"
                        : "显示器 \(missing.sorted().map(String.init).joined(separator: ",")) 无法恢复输出层黑幕"
                )
                applyCursorVisibility()
                return false
            }
        }

        applyCursorVisibility()
        return true
    }

    /// 幕帘升起期间切换背景色。直接重写 gamma，不清空原表，所以不会短暂露出桌面。
    public func setBackgroundColor(_ color: AuleumColor) {
        backgroundColor = color
        guard isUp else { return }
        if demotedForAuth {
            for window in authWindows.values {
                window.backgroundColor = color.nsColor
            }
            return
        }
        let displayIDs = targetDisplayIDs.isEmpty
            ? Set(ScreenInventory.current().map(\.displayID))
            : targetDisplayIDs
        let expanded = Self.expandingHardwareMirrors(of: displayIDs)
        guard !displayIDs.isEmpty,
              blackout.apply(to: Array(expanded), color: color),
              blackout.blackedDisplayIDs.isSuperset(of: displayIDs) else {
            reportUnavailable("无法应用新的幕帘背景色")
            return
        }
    }

    /// 系统密码面板需要可见指针，认证结束后再按设置重新隐藏。
    public func revealCursorForAuth() {
        guard isUp else { return }
        cursorRevealedForAuth = true
        if cursorHidden {
            CGDisplayShowCursor(kCGNullDirectDisplay)
            cursorHidden = false
        }
    }

    public func restoreCursorAfterAuth() {
        cursorRevealedForAuth = false
        applyCursorVisibility()
    }

    /// 设置里的「隐藏指针」变化后立即生效，不需要重新升幕帘。
    public func applyCursorVisibility() {
        guard isUp, !cursorRevealedForAuth else { return }
        let shouldHide = hidesCursor && !remoteMode
        if shouldHide, !cursorHidden {
            CGDisplayHideCursor(kCGNullDirectDisplay)
            cursorHidden = true
        } else if !shouldHide, cursorHidden {
            CGDisplayShowCursor(kCGNullDirectDisplay)
            cursorHidden = false
        }
    }

    private func buildAuthWindows(
        for screens: [ScreenSnapshot],
        level: NSWindow.Level,
        ignoresMouseEvents: Bool
    ) {
        closeAuthWindows()
        for screen in screens {
            authWindows[screen.displayID] = makeWindow(
                for: screen,
                level: level,
                ignoresMouseEvents: ignoresMouseEvents
            )
        }
    }

    private func closeAuthWindows() {
        for window in authWindows.values {
            window.orderOut(nil)
            window.close()
        }
        authWindows.removeAll()
    }

    private func reportUnavailable(_ message: String) {
        lastError = message
        onUnavailable?(message)
    }

    private func makeWindow(
        for screen: ScreenSnapshot,
        level: NSWindow.Level,
        ignoresMouseEvents: Bool
    ) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        // 默认 true：close() 会额外 release 一次，和 ARC 的强引用叠加就是 over-release，
        // 表现为"向已释放对象发消息"的崩溃（本次闪退的根因）。
        window.isReleasedWhenClosed = false
        window.level = level
        window.backgroundColor = backgroundColor.nsColor
        window.isOpaque = true
        window.hasShadow = false
        window.ignoresMouseEvents = ignoresMouseEvents
        window.sharingType = .none
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.setFrame(screen.frame, display: true)
        window.displayIfNeeded()
        window.orderFrontRegardless()
        return window
    }

    private func startRefreshTimer() {
        stopRefreshTimer()
        // Night Shift / True Tone / ColorSync 都可能重写 gamma；1 秒的窗口足以
        // 让屏幕短暂露出桌面。4 Hz 的成本很低，先保住可见性边界。
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.refreshBlackout()
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func stopRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }
}

private extension AuleumColor {
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: 1)
    }
}
