import AppKit
import AuleumKit

extension AppDelegate {
    /// 设置窗口：保存后立即生效（不必重启 app）。
    func showSettings() {
        let shouldReloadDisk = settingsWindow?.hasUnsavedChanges != true
        if shouldReloadDisk {
            config = AuleumConfig.load()
        }
        if settingsWindow == nil {
            let controller = SettingsWindowController(config: config)
            controller.onOpenPermissions = { [weak self] in
                guard let self else { return }
                self.settingsWindow?.hide()
                self.showPermissionGuide(openSettings: true)
            }
            controller.onAudit = { [weak self] event, details in
                self?.audit.write(event, details)
            }
            controller.onCheckForUpdates = { [weak self] in
                self?.checkForUpdates()
            }
            controller.onInstallUpdate = { [weak self] in
                self?.installAvailableUpdate()
            }
            controller.onOpenUpdateRelease = { [weak self] in
                self?.openUpdateReleasePage()
            }
            controller.onHotkeyRecordingChanged = { [weak self] recording in
                guard let self else { return }
                if recording {
                    // 录制期间必须停掉 tap：否则按下的组合会被全局快捷键
                    // 消费，录制器拿不到事件，甚至直接起幕。
                    self.hotkeyDispatcher?.stop()
                    self.audit.write("hotkey_recording_started", [:])
                } else if self.hotkeysNeedRestart {
                    self.startGlobalHotkeyIfPermitted()
                    self.audit.write("hotkey_recording_finished", [:])
                }
            }
            controller.onDisableLaunchAtLogin = { [weak self] in
                self?.handleManagedLaunchAgentDisabled()
            }
            controller.onSave = { [weak self] updated in
                guard let self else { return }
                let previous = self.config
                let remoteSettingsChanged =
                    updated.remoteCompatibilityEnabled
                        != previous.remoteCompatibilityEnabled
                    || updated.remoteAutoDetectEnabled
                        != previous.remoteAutoDetectEnabled
                    || updated.remoteActivateOnInputOnly
                        != previous.remoteActivateOnInputOnly
                let displaySelectionChanged =
                    updated.excludedDisplayUUIDs != previous.excludedDisplayUUIDs
                // 只有定时/空闲自动起幕相关设置变化时才重置调度状态；
                // 改颜色这类保存不应把已经过的定时窗口重新算一遍。
                let automationSettingsChanged =
                    updated.scheduleEnabled != previous.scheduleEnabled
                    || updated.scheduleWeekdays != previous.scheduleWeekdays
                    || updated.scheduleStartMinutes
                        != previous.scheduleStartMinutes
                    || updated.scheduleEndMinutes
                        != previous.scheduleEndMinutes
                    || updated.scheduleAutoExit != previous.scheduleAutoExit
                    || updated.idleAutoVeilEnabled
                        != previous.idleAutoVeilEnabled
                    || updated.idleAutoVeilSeconds
                        != previous.idleAutoVeilSeconds
                let updateCheckChanged =
                    updated.automaticUpdateChecksEnabled != previous.automaticUpdateChecksEnabled
                self.config = updated
                // 只有远程设置本身变化时才清除手动覆盖；改颜色之类不应
                // 把用户刚从面板关掉的远程兼容又自动打开。
                if remoteSettingsChanged {
                    self.remoteModeOverride = nil
                    self.syncRemoteRegistryState()
                }
                self.shield.hidesCursor = updated.hideCursorDuringVeil
                self.refreshRemoteMode()
                if displaySelectionChanged, self.veilOn {
                    self.screensChanged()
                }
                self.shield.setBackgroundColor(AuleumColor(hex: updated.veilColor) ?? .black)
                self.sentinel.preventsClamshellSleep = updated.clamshellModeEnabled
                if automationSettingsChanged {
                    self.resetAutomationState()
                }
                self.inputGuard.holdToAuthSeconds = updated.holdToAuthSeconds
                self.inputGuard.doubleEscapeSeconds = updated.doubleEscapeSeconds
                self.applyHotkeySettings(to: self.inputGuard)
                self.applyHotkey(updated)
                self.audit.write("config_saved", [
                    "hold": updated.holdToAuthSeconds,
                    "double_escape": updated.doubleEscapeSeconds,
                    "hide_cursor": updated.hideCursorDuringVeil,
                    "color": updated.veilColor,
                    "idle_auto": updated.idleAutoVeilEnabled,
                    "idle_auto_seconds": updated.idleAutoVeilSeconds,
                    "schedule": updated.scheduleEnabled,
                    "default_protection_minutes": updated.defaultProtectionMinutes,
                    "clamshell": updated.clamshellModeEnabled,
                    "remote_compatibility": updated.remoteCompatibilityEnabled,
                    "remote_auto_detect": updated.remoteAutoDetectEnabled,
                    "hotkey": HotkeyPolicy.displayString(
                        keyCode: updated.hotkeyKeyCode,
                        modifiers: CGEventFlags(rawValue: updated.hotkeyModifiers)
                    ),
                ])
                if updateCheckChanged {
                    self.updates.refreshSchedule()
                }
                self.syncStatusCountdownTimer()
                self.updateStatusItem()
            }
            settingsWindow = controller
        } else if shouldReloadDisk {
            settingsWindow?.reloadExternalConfig(config)
        }
        settingsWindow?.show()
        settingsWindow?.applyUpdateState(updates.state)
    }

    func showOnboarding(force: Bool = false) {
        if !force, let existing = onboardingWindow {
            existing.show()
            return
        }
        onboardingWindow?.window?.close()
        onboardingWindow = nil
        let controller = OnboardingWindowController(hotkey: hotkeyDisplay)
        controller.onOpenSettings = { [weak self] in
            self?.showSettings()
        }
        controller.onFinish = { [weak self] dontShowAgain in
            guard let self else { return }
            if dontShowAgain, !self.config.hasShownOnboarding {
                self.config.hasShownOnboarding = true
                _ = self.config.save()
            }
            self.onboardingWindow = nil
        }
        onboardingWindow = controller
        controller.show()
    }

    var hotkeyDisplay: String {
        HotkeyPolicy.displayString(
            keyCode: config.hotkeyKeyCode,
            modifiers: CGEventFlags(rawValue: config.hotkeyModifiers)
        )
    }

    func applyHotkeySettings(to guarder: InputGuard) {
        guarder.exitHotkeyKeyCode = config.hotkeyKeyCode
        guarder.exitHotkeyModifiers = CGEventFlags(rawValue: config.hotkeyModifiers)
    }

    func setupHotkeyDispatcher() {
        let dispatcher = hotkeyDispatcher ?? GlobalHotkeyDispatcher()
        dispatcher.setEntries(buildHotkeyEntries(from: config))
        dispatcher.onTriggered = { [weak self] id in
            guard let self else { return }
            if id == "main" {
                self.handleHotkey()
            } else if let scene = AuleumScene(rawValue: id) {
                self.handleSceneHotkey(scene)
            }
        }
        dispatcher.onUnavailable = { [weak self] in
            guard let self else { return }
            self.audit.write("hotkey_unavailable", [:])
            DispatchQueue.main.async { [weak self] in
                guard let self, self.state == .idle, self.hotkeysNeedRestart else { return }
                // 始终通过权限守卫重启，避免权限被撤销后弹系统 TCC 同意框。
                self.startGlobalHotkeyIfPermitted()
            }
        }
        hotkeyDispatcher = dispatcher
    }

    func buildHotkeyEntries(from config: AuleumConfig) -> [GlobalHotkeyDispatcher.Entry] {
        var entries: [GlobalHotkeyDispatcher.Entry] = [
            GlobalHotkeyDispatcher.Entry(
                id: "main",
                keyCode: config.hotkeyKeyCode,
                modifiers: CGEventFlags(rawValue: config.hotkeyModifiers)
            ),
        ]
        for scene in AuleumScene.allCases {
            let binding = config.sceneHotkey(for: scene)
            guard binding.isValid else { continue }
            entries.append(
                GlobalHotkeyDispatcher.Entry(
                    id: scene.rawValue,
                    keyCode: binding.keyCode,
                    modifiers: binding.binding.modifiers
                )
            )
        }
        return entries
    }

    func applyHotkey(_ config: AuleumConfig) {
        if LaunchAgent.isInstalled {
            pendingManagedAgentTermination = false
        }
        setupHotkeyDispatcher()
        startGlobalHotkeyIfPermitted()
    }

    // MARK: - 开机自启卸载

    /// 关闭开机自启时，plist 已删除，但当前 launchd job 仍在运行。
    /// 只有在进程正常退出（SuccessfulExit = true）时 launchd 才不会重启它，
    /// 因此需要在安全时机主动退出；幕帘或录制期间绝不能退出。
    func handleManagedLaunchAgentDisabled() {
        guard LaunchAgent.isManagedByLaunchd else { return }
        pendingManagedAgentTermination = true
        audit.write("launch_agent_disabled", [
            "action": "terminate_when_idle",
            "veil": veilOn,
            "recording": captureService.isRecordingBusy,
        ])
        terminateForManagedAgentIfIdle()
    }

    func terminateForManagedAgentIfIdle() {
        guard pendingManagedAgentTermination,
              !didTeardown,
              state == .idle,
              !captureService.isRecordingBusy,
              NSApp.modalWindow == nil else { return }
        pendingManagedAgentTermination = false
        audit.write("launch_agent_unloading", [:])
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let bundlePath = Bundle.main.bundleURL.path
            self.teardown()
            // 关闭开机自启需要退出 launchd 托管进程，但随后以普通进程重新拉起，
            // 避免用户只是取消自启勾选，菜单栏里的幕帘却突然消失。
            if bundlePath.hasSuffix(".app") {
                let relaunch = Process()
                relaunch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                relaunch.arguments = ["-n", "-g", bundlePath]
                try? relaunch.run()
            }
            NSApp.terminate(nil)
        }
    }
}
