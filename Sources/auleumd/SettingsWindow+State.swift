import AppKit
import AuleumKit

extension SettingsWindowController {
    func loadValues() {
        doubleField.value = config.doubleEscapeSeconds
        holdField.value = config.holdToAuthSeconds
        colorWell.color = nsColor(from: config.veilColor)
        hideCursorSwitch.state = config.hideCursorDuringVeil ? .on : .off
        passwordFallbackSwitch.state = config.allowPasswordFallback ? .on : .off
        remoteCompatibilitySwitch.state = config.remoteCompatibilityEnabled
            ? .on
            : .off
        remoteAutoSwitch.state = config.remoteAutoDetectEnabled ? .on : .off
        updateRemoteControls()
        launchAtLoginInitial = LaunchAgent.isInstalled
        launchAtLoginSwitch.state = launchAtLoginInitial ? .on : .off
        autoUpdateCheckSwitch.state = config.automaticUpdateChecksEnabled
            ? .on
            : .off
        autoUpdateInstallSwitch.state = config.automaticUpdateInstallsEnabled
            ? .on
            : .off
        updateVersionLabel.stringValue = "\(Self.version) (\(Self.build))"
        updateLatestLabel.stringValue = currentUpdateState.latestVersion ?? "—"
        clamshellSwitch.state = config.clamshellModeEnabled ? .on : .off
        idleSwitch.state = config.idleAutoVeilEnabled ? .on : .off
        idleMinutesField.value = config.idleAutoVeilSeconds / 60
        scheduleSwitch.state = config.scheduleEnabled ? .on : .off
        scheduleStartPicker.dateValue = date(fromMinutes: config.scheduleStartMinutes)
        scheduleEndPicker.dateValue = date(fromMinutes: config.scheduleEndMinutes)
        scheduleAutoExitSwitch.state = config.scheduleAutoExit ? .on : .off
        protectionMinutesField.value = Double(config.defaultProtectionMinutes)
        for button in weekdayButtons {
            button.state = (config.scheduleWeekdays & (1 << button.tag)) != 0
                ? .on
                : .off
        }
        loadSceneProfiles()
        hotkeyButton.binding = HotkeyBinding(
            keyCode: config.hotkeyKeyCode,
            modifiers: CGEventFlags(rawValue: config.hotkeyModifiers)
        )
        diagnosticsHotkeyValue.stringValue = hotkeyDisplay
        diagnosticsModeValue.stringValue = "输出层 gamma"
        diagnosticsRemoteValue.stringValue = config.remoteCompatibilityEnabled
            ? (config.remoteAutoDetectEnabled ? "自动识别" : "手动")
            : "关闭"
        updateAutomationControls()
        updateDirtyState()
    }

    func startDirtyTracking() {
        guard dirtyTimer == nil else {
            updateDirtyState()
            return
        }
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            self?.updateDirtyState()
        }
        RunLoop.main.add(timer, forMode: .common)
        dirtyTimer = timer
        updateDirtyState()
    }

    func stopDirtyTracking() {
        dirtyTimer?.invalidate()
        dirtyTimer = nil
    }

    func updateDirtyState() {
        let invalidInput = hasInvalidInput
        let dirty = hasUnsavedChanges
        window?.isDocumentEdited = dirty
        if invalidInput {
            footerNote.stringValue = "请输入范围内的有效数值"
            footerNote.textColor = AuleumTheme.danger
        } else {
            footerNote.stringValue = dirty
                ? "有未保存的更改 · ⌘S 保存"
                : "⌘1–⌘\(SettingsPage.allCases.count) 切换页面 · Esc 关闭"
            footerNote.textColor = dirty
                ? AuleumTheme.accent
                : AuleumTheme.tertiaryInk
        }
        saveButton.isEnabled = dirty && !invalidInput
        cancelButton.setTitle(dirty ? "取消" : "关闭")
        cancelButton.toolTip = dirty ? "放弃未保存的修改" : "关闭设置"
    }

    @objc func remoteCompatibilityChanged() {
        updateRemoteControls()
        updateDirtyState()
    }

    func updateRemoteControls() {
        let enabled = remoteCompatibilitySwitch.state == .on
        remoteAutoSwitch.isEnabled = enabled
        remoteAutoSwitch.alphaValue = enabled ? 1 : 0.45
    }

    func startKeyboardMonitor() {
        guard keyboardMonitor == nil else { return }
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak self] event in
            guard let self,
                  event.window === self.window else {
                return event
            }
            // 录制快捷键时，Esc、⌘S 和 ⌘1–⌘9 都属于录制器，
            // 不能被设置窗口的快捷键抢先处理。
            if self.hotkeyButton.isRecording
                || self.sceneHotkeyButton.isRecording {
                return event
            }
            let flags = event.modifierFlags.intersection(
                .deviceIndependentFlagsMask
            )
            if event.keyCode == 53, flags.isEmpty {
                self.requestClose()
                return nil
            }
            guard flags.contains(.command),
                  !flags.contains(.control),
                  !flags.contains(.option),
                  let character = event.charactersIgnoringModifiers?
                    .lowercased() else {
                return event
            }
            if character == "s" {
                if self.hasUnsavedChanges {
                    self.saveClicked()
                }
                return nil
            }
            if let pageNumber = Int(character),
               (1...SettingsPage.allCases.count).contains(pageNumber) {
                self.select(SettingsPage.allCases[pageNumber - 1])
                return nil
            }
            return event
        }
    }

    func stopKeyboardMonitor() {
        if let keyboardMonitor {
            NSEvent.removeMonitor(keyboardMonitor)
            self.keyboardMonitor = nil
        }
    }

    var hotkeyDisplay: String {
        HotkeyPolicy.displayString(
            keyCode: hotkeyButton.binding.keyCode,
            modifiers: hotkeyButton.binding.modifiers
        )
    }

    func draftConfig() -> AuleumConfig {
        var updated = config
        updated.doubleEscapeSeconds = min(1.5, max(0.3, doubleField.value))
        updated.holdToAuthSeconds = min(5, max(1, holdField.value))
        updated.veilColor = veilColorHex
        updated.hideCursorDuringVeil = hideCursorSwitch.state == .on
        updated.allowPasswordFallback = passwordFallbackSwitch.state == .on
        updated.remoteCompatibilityEnabled =
            remoteCompatibilitySwitch.state == .on
        updated.remoteAutoDetectEnabled = remoteAutoSwitch.state == .on
        updated.clamshellModeEnabled = clamshellSwitch.state == .on
        updated.automaticUpdateChecksEnabled =
            autoUpdateCheckSwitch.state == .on
        updated.automaticUpdateInstallsEnabled =
            autoUpdateInstallSwitch.state == .on
        updated.idleAutoVeilEnabled = idleSwitch.state == .on
        updated.idleAutoVeilSeconds = min(
            86_400,
            max(60, idleMinutesField.value.rounded() * 60)
        )
        updated.scheduleEnabled = scheduleSwitch.state == .on
        updated.scheduleStartMinutes = minutes(from: scheduleStartPicker)
        updated.scheduleEndMinutes = minutes(from: scheduleEndPicker)
        let weekdays = selectedWeekdays
        updated.scheduleWeekdays = weekdays
        updated.scheduleAutoExit = scheduleAutoExitSwitch.state == .on
        updated.defaultProtectionMinutes = min(
            1440,
            max(0, Int(protectionMinutesField.value.rounded()))
        )
        // 纯读取：不在 draftConfig() 里就地修改 sceneProfiles，避免高频检查产生副作用。
        var sceneOverrides: [String: AuleumSceneProfile] = [:]
        for scene in AuleumScene.allCases {
            let profile: AuleumSceneProfile
            if scene == selectedScene {
                profile = AuleumSceneProfile(
                    protectionMinutes: Int(sceneMinuteField.value.rounded())
                )
            } else {
                profile = sceneProfiles[scene] ?? scene.defaultProfile
            }
            if profile != scene.defaultProfile {
                sceneOverrides[scene.rawValue] = profile
            }
        }
        updated.sceneProfiles = sceneOverrides
        var customSceneHotkeys: [String: SceneHotkey] = [:]
        for scene in AuleumScene.allCases {
            let hotkey = sceneHotkeys[scene] ?? scene.defaultHotkey
            if hotkey != scene.defaultHotkey {
                customSceneHotkeys[scene.rawValue] = hotkey
            }
        }
        updated.sceneHotkeys = customSceneHotkeys
        updated.hotkeyKeyCode = hotkeyButton.binding.keyCode
        updated.hotkeyModifiers = hotkeyButton.binding.modifiers.rawValue
        return updated
    }

    @objc func saveClicked() {
        if persistChanges() {
            dismissWindow()
        }
    }

    func persistChanges() -> Bool {
        if hasInvalidInput {
            NSSound.beep()
            return false
        }
        window?.makeFirstResponder(nil)
        if !hotkeyButton.binding.isValid {
            presentAlert(
                title: "快捷键不可用",
                message: "请使用包含 Control、Option 或 Command 的组合键。"
            )
            return false
        }
        let sceneBindings = AuleumScene.allCases.map {
            ($0, (sceneHotkeys[$0] ?? $0.defaultHotkey).binding)
        }
        for (index, entry) in sceneBindings.enumerated() {
            if entry.1 == hotkeyButton.binding {
                presentAlert(
                    title: "场景快捷键冲突",
                    message: "「\(entry.0.title)」的场景快捷键不能和起幕/撤幕快捷键相同。"
                )
                return false
            }
            for other in sceneBindings.dropFirst(index + 1)
                where entry.1 == other.1 {
                presentAlert(
                    title: "场景快捷键冲突",
                    message: "「\(entry.0.title)」和「\(other.0.title)」使用了同一个快捷键。"
                )
                return false
            }
        }
        let weekdays = selectedWeekdays
        if scheduleSwitch.state == .on, weekdays == 0 {
            presentAlert(
                title: "至少选择一天",
                message: "每日定时保护开启时需要选择至少一个星期。"
            )
            return false
        }

        commitSceneProfile()
        let updated = draftConfig()

        // 先落盘配置再变更 LaunchAgent：避免配置保存失败时 plist 已被误删。
        if let error = updated.save() {
            presentAlert(title: "设置保存失败", message: error)
            return false
        }

        let wantsLaunchAtLogin = launchAtLoginSwitch.state == .on
        var disabledManagedLaunchAgent = false
        if wantsLaunchAtLogin != launchAtLoginInitial {
            let executable = Bundle.main.executablePath
                ?? CommandLine.arguments[0]
            let error = wantsLaunchAtLogin
                ? LaunchAgent.install(executable: executable)
                : LaunchAgent.uninstall()
            if let error {
                presentAlert(
                    title: "开机自启设置失败",
                    message: error
                )
                return false
            }
            launchAtLoginInitial = wantsLaunchAtLogin
            onAudit?("launch_agent_changed", [
                "enabled": wantsLaunchAtLogin,
                "executable": executable,
            ])
            if !wantsLaunchAtLogin, LaunchAgent.isManagedByLaunchd {
                // uninstall() 只删 plist，不 bootout 当前 job（那会杀死自己）。
                // 配置保存完成后再交给上层在空闲时正常退出。
                disabledManagedLaunchAgent = true
            }
        }

        config = updated
        hasLoadedValues = true
        updateDirtyState()
        onSave?(updated)
        if disabledManagedLaunchAgent {
            onDisableLaunchAtLogin?()
        }
        return true
    }

    @objc func cancelClicked() {
        loadValues()
        hasLoadedValues = true
        dismissWindow()
    }

    func dismissWindow() {
        stopPermissionPolling()
        stopDirtyTracking()
        stopKeyboardMonitor()
        // 结束快捷键录制；resignFirstResponder 会恢复全局/场景快捷键。
        window?.makeFirstResponder(nil)
        window?.orderOut(nil)
    }

    var hasUnsavedChanges: Bool {
        hasInvalidInput
            || draftConfig() != config
            || ((launchAtLoginSwitch.state == .on) != launchAtLoginInitial)
    }

    var hasInvalidInput: Bool {
        numberFields.contains { !$0.isValid }
    }

    var veilColorHex: String {
        guard let color = colorWell.color.usingColorSpace(.sRGB) else {
            return config.veilColor
        }
        return AuleumColor(
            red: Double(color.redComponent),
            green: Double(color.greenComponent),
            blue: Double(color.blueComponent)
        ).hex
    }

    var selectedWeekdays: Int {
        weekdayButtons.reduce(0) { result, button in
            result | (button.state == .on ? (1 << button.tag) : 0)
        }
    }

    func nsColor(from hex: String) -> NSColor {
        let color = AuleumColor(hex: hex) ?? .black
        return NSColor(
            srgbRed: CGFloat(color.red),
            green: CGFloat(color.green),
            blue: CGFloat(color.blue),
            alpha: 1
        )
    }

    func presentAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
