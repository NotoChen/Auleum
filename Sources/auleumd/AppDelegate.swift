import AppKit
import ApplicationServices
import AuleumKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    // MARK: - 运行状态

    var shield: Shield!
    var inputGuard: InputGuard!
    var auth: AuthGate!
    var authCard: AuthCard?
    var captureService: CaptureHelperClient!
    var sentinel: Sentinel!
    var audit: AuditLog!
    var server: ControlServer!
    var updates: UpdateController!
    var statusItem: NSStatusItem?
    var statusPopover: StatusPopoverController?
    var statusCountdownTimer: Timer?
    var signalSource: DispatchSourceSignal?
    var intSignalSource: DispatchSourceSignal?

    var config = AuleumConfig.load()
    var state: AuleumState = .idle
    var authGeneration: UInt64 = 0
    var authMethod: AuthMethod = .touchID
    var safetyItem: DispatchWorkItem?
    var protectionItem: DispatchWorkItem?
    var protectionDeadline: Date?
    var sessionProtectionMinutes = 0
    var protectionPrompted = false
    var sessionTrigger: AuleumTrigger = .manual
    var sessionScene: AuleumScene?
    var automationTimer: Timer?
    var idleTriggerArmed = true
    var scheduleWasInside = false
    var automationRetryAfter = Date.distantPast
    var screensAsleepWithClamshell = false
    var systemAsleep = false
    var sessionInactive = false
    var healthWatchdog: HealthWatchdog?
    var veilDegraded = false
    var lastVeilFailureReason: String?
    var coverRecoveryItem: DispatchWorkItem?
    var coverRecoveryAttempts = 0
    var failureAuditTimes: [String: Date] = [:]
    var hotkeyDispatcher: GlobalHotkeyDispatcher?
    let remoteRegistry = RemoteProcessRegistry()
    var remoteModeOverride: Bool?
    var effectiveRemoteMode = false
    var lastRemoteActivityAt: TimeInterval?
    var remoteIdleTimer: Timer?
    var sessionDisplayOverrideID: CGDirectDisplayID?
    var permissionGuide: PermissionGuideController?
    var settingsWindow: SettingsWindowController?
    var onboardingWindow: OnboardingWindowController?
    var singleInstance: SingleInstance?
    var controlServerReady = false
    var didTeardown = false
    var sessionStartedAt: Date?
    var sessionAuthPrompts = 0
    var sessionAuthFailures = 0
    var activeRecordingClient: String?
    var cachedSessionSummary: AuditLog.SessionSummary?
    /// 关闭开机自启后等待一次安全退出，让 launchd 卸载当前 job。
    var pendingManagedAgentTermination = false

    var veilOn: Bool { state.isOn }
    var authPending: Bool { state.isAuthenticating }

    // MARK: - 启动与退出

    func applicationDidFinishLaunching(_ notification: Notification) {
        Paths.ensureSupportDir()

        // 单实例：第二个实例直接退出，避免两个进程抢同一个 socket 和同一块屏。
        let instance = SingleInstance()
        guard instance.acquire() else {
            // 锁被占用时先问一下在跑的那个：能应答就是健康实例，安静退出（
            // launchd 的 RunAtLoad 也会走到这里，不该弹窗打扰用户）。
            if (try? ControlClient.send(ControlRequest(cmd: "status"))) != nil {
                NSApp.terminate(nil)
                return
            }
            NSSound.beep()
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "\(AuleumBrand.displayName) 已经在运行"
            alert.informativeText = "菜单栏里已经有它的图标，但当前实例没有响应。可以先退出旧实例再打开。"
            alert.addButton(withTitle: "好")
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        singleInstance = instance
        if !FileManager.default.fileExists(atPath: Paths.configURL.path) {
            _ = config.save()
        } else {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: Paths.configURL.path
            )
        }

        shield = Shield()
        shield.hidesCursor = config.hideCursorDuringVeil
        shield.backgroundColor = AuleumColor(hex: config.veilColor) ?? .black
        shield.onUnavailable = { [weak self] message in
            self?.handleShieldFailure(message)
        }
        inputGuard = InputGuard()
        inputGuard.holdToAuthSeconds = config.holdToAuthSeconds
        inputGuard.doubleEscapeSeconds = config.doubleEscapeSeconds
        applyHotkeySettings(to: inputGuard)
        inputGuard.onHoldEscape = { [weak self] origin in
            self?.requestExit(trigger: .escape, inputOrigin: origin)
        }
        inputGuard.onExitHotkey = { [weak self] origin in
            self?.requestExit(trigger: .hotkey, inputOrigin: origin)
        }
        inputGuard.onCancelAuthentication = { [weak self] in self?.cancelAuthentication() }
        inputGuard.onTapUnavailable = { [weak self] in
            self?.handleHealthFailure("输入拦截 tap 已失效")
        }
        inputGuard.processClassificationLookup = { [weak self] pid in
            self?.remoteRegistry.classify(pid) ?? (false, false)
        }
        inputGuard.onRemoteActivity = { [weak self] in
            self?.recordRemoteActivity()
        }
        inputGuard.deviceInspector = HIDDeviceInspector()
        auth = AuthGate()
        captureService = CaptureHelperClient.shared
        captureService.onUnexpectedRecordingStop = { [weak self] message in
            guard let self else { return }
            self.audit.write("record_stream_stopped", ["error": message])
            self.activeRecordingClient = nil
            self.updateStatusItem()
            self.maybeInstallUpdateAfterIdle()
            self.terminateForManagedAgentIfIdle()
        }
        sentinel = Sentinel()
        sentinel.preventsClamshellSleep = config.clamshellModeEnabled
        audit = AuditLog()
        if let issue = AuleumConfig.lastLoadIssue {
            audit.write("config_load_failed", ["issue": issue])
        }
        remoteRegistry.onChange = { [weak self] _ in
            self?.refreshRemoteMode()
        }
        syncRemoteRegistryState()
        CaptureHelperClient.warmUpAsync()
        reloadSessionSummaryAsync()

        let version = Bundle.main.infoDictionary?[
            "CFBundleShortVersionString"
        ] as? String ?? "0.0.0"
        updates = UpdateController(currentVersion: version)
        updates.isBusy = { [weak self] in
            guard let self else { return true }
            return self.state.isOn
                || self.state.isAuthenticating
                || self.captureService.isRecordingBusy
                || NSApp.modalWindow != nil
                || (self.settingsWindow?.hasUnsavedChanges == true)
        }
        updates.isAutoCheckEnabled = { [weak self] in
            self?.config.automaticUpdateChecksEnabled ?? true
        }
        updates.isAutoInstallEnabled = { [weak self] in
            self?.config.automaticUpdateInstallsEnabled ?? true
        }
        updates.onStateChange = { [weak self] state in
            self?.updateStateChanged(state)
        }
        updates.onInstallScheduled = { [weak self] in
            guard let self else { return }
            self.teardown()
            NSApp.terminate(nil)
        }
        updates.onAudit = { [weak self] event, details in
            self?.audit.write(event, details)
        }

        setupStatusItem()
        refreshRemoteMode()
        setupSignalHandling()
        setupHealthWatchdog()
        setupHotkeyDispatcher()
        startGlobalHotkeyIfPermitted()

        server = ControlServer()
        do {
            try server.start { [weak self] request, peer in
                guard let self else { return ControlResponse.failure("auleumd 已退出") }
                return self.handle(request, peer: peer)
            }
            controlServerReady = true
        } catch {
            NSLog("Auleum control server failed: \(error)")
            DispatchQueue.main.async { [weak self] in
                self?.presentError(
                    "本地控制面启动失败，无法保证 auleumctl 的应急出口可用。\n\n\(error)",
                    title: "\(AuleumBrand.displayName) 启动失败"
                )
                NSApp.terminate(nil)
            }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        setupSystemObservers()
        startAutomationScheduler()
        updates.start()

        audit.write("daemon_start", [
            "displays": NSScreen.screens.count,
            "capture_helper": Permissions.usesCaptureHelper,
        ])
        preflightPermissionsAndPrompt()
    }

    /// 权限入口只打开系统设置和拖拽浮窗，不再叠一个重复的大授权窗口。
    func showPermissionGuide(openSettings: Bool = false) {
        if permissionGuide == nil {
            let controller = PermissionGuideController()
            controller.onAllGranted = { [weak self] in
                guard let self else { return }
                self.audit.write("permissions_granted", [:])
                self.startGlobalHotkeyIfPermitted()
                self.recoverVeilLayers()
                if !self.config.hasShownOnboarding {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                        self?.showOnboarding()
                    }
                }
            }
            permissionGuide = controller
        }
        permissionGuide?.present(openSettings: openSettings)
    }

    /// 启动时异步探测权限状态（不阻塞主线程，也不弹出系统授权框）。
    private func preflightPermissionsAndPrompt() {
        let trusted = Permissions.hasAccessibility()
        if !trusted {
            NSLog("Auleum: 设备控制和数据访问 未授权")
        }
        Permissions.refreshScreenRecordingAsync(force: true) { [weak self] screen in
            guard let self else { return }
            self.audit.write("accessibility_check", [
                "trusted": trusted,
                "screen": screen,
                "capture_helper": Permissions.usesCaptureHelper,
            ])
            if !screen {
                NSLog("Auleum: 录屏与系统录音 未授权")
            }
            self.updateStatusItem()
            // 缺任一权限都弹出轻量引导浮窗；主防窥功能在辅助功能到位后即可直接使用。
            if !trusted || !screen {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    self?.showPermissionGuide()
                }
            } else if !self.config.hasShownOnboarding {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    self?.showOnboarding()
                }
            }
        }
    }

    /// 异步读取最近会话统计并缓存到主线程，避免 1 Hz 仪表盘与 `status` 在主线程同步扫描 2 MB 日志。
    func reloadSessionSummaryAsync() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let summary = AuditLog.recentSessionSummary()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.cachedSessionSummary = summary
                self.updateStatusItem()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        teardown()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let command = AuleumURLCommand(url: url) else {
                audit.write("url_ignored", ["url": url.absoluteString])
                continue
            }
            switch command.action {
            case .on, .protect:
                startVeil(
                    trigger: .url,
                    protectionMinutes: command.minutes
                )
            case .off:
                if state == .active {
                    requestExit(trigger: .url)
                }
            case .status:
                statusItemClicked()
            case .settings:
                showSettings()
            }
        }
    }

    func teardown() {
        guard !didTeardown else { return }
        didTeardown = true
        healthWatchdog?.stop()
        safetyItem?.cancel()
        safetyItem = nil
        protectionItem?.cancel()
        protectionItem = nil
        coverRecoveryItem?.cancel()
        coverRecoveryItem = nil
        automationTimer?.invalidate()
        automationTimer = nil
        remoteIdleTimer?.invalidate()
        remoteIdleTimer = nil
        remoteRegistry.stop()
        remoteRegistry.onChange = nil
        updates?.stop()
        auth?.cancel()
        authCard?.close()
        authCard = nil
        permissionGuide?.stop()
        // 进程退出前通知录屏助手收尾并断开，避免留下无主录制会话或损坏文件。
        captureService?.abandonRecording()
        if state.isOn {
            turnOff(reason: "daemon_exit")
        }
        // 状态机之外再兜底清理一次，避免任何异常路径留下 gamma 黑幕或事件 tap。
        shield?.lower()
        inputGuard?.stop()
        sentinel?.disable()
        hotkeyDispatcher?.stop()
        hotkeyDispatcher = nil
        server?.stop()
        singleInstance?.release()
        singleInstance = nil
        if let audit {
            audit.write("daemon_stop", [:])
            audit.flush()
        }
    }
}
