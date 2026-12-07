import AppKit
import AuleumKit

extension SettingsWindowController {
    func makePermissionPage() -> NSView {
        accessibilityRow.setGranted(hasAccessibility)
        screenRecordingRow.setGranted(hasScreenRecording)
        permissionActionButton.target = self
        permissionActionButton.action = #selector(openPermissions)

        let actionTitle = AuleumTheme.label(
            "在系统设置中完成授权",
            size: 12.5,
            weight: .semibold
        )
        let actionDetailText = Permissions.usesCaptureHelper
            ? "打开后把「\(AuleumBrand.displayName)」拖入列表并开启开关，两项权限均无需重启。"
            : "打开后把\(AuleumBrand.displayName)拖入列表。重装后如存在旧项，先移除再拖入当前版本。"
        let actionDetail = AuleumTheme.label(
            actionDetailText,
            size: 10.5,
            color: AuleumTheme.secondaryInk
        )
        let actionText = AuleumTheme.stack([actionTitle, actionDetail], spacing: 4)
        let actionStack = AuleumTheme.stack(
            [actionText, permissionActionButton],
            spacing: 14,
            alignment: .leading
        )
        actionText.widthAnchor.constraint(equalTo: actionStack.widthAnchor).isActive = true
        let actionContainer = NSView()
        actionContainer.addSubview(actionStack)
        actionStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            actionStack.leadingAnchor.constraint(equalTo: actionContainer.leadingAnchor),
            actionStack.trailingAnchor.constraint(equalTo: actionContainer.trailingAnchor),
            actionStack.topAnchor.constraint(equalTo: actionContainer.topAnchor, constant: 12),
            actionStack.bottomAnchor.constraint(equalTo: actionContainer.bottomAnchor, constant: -10),
        ])
        let permissionCard = card(
            containing: [accessibilityRow, screenRecordingRow, actionContainer]
        )

        return page(views: [permissionCard], spacing: AuleumTheme.sectionSpacing)
    }

    func makeDiagnosticsPage() -> NSView {
        diagnosticsDisplaysValue.stringValue = "\(NSScreen.screens.count) 块"
        diagnosticsHotkeyValue.stringValue = hotkeyDisplay
        let versionCard = card(containing: [
            diagnosticRow(title: "版本", value: "\(Self.version) (\(Self.build))"),
            diagnosticRow(
                title: "显示器",
                valueView: diagnosticsDisplaysValue
            ),
            diagnosticRow(
                title: "快捷键",
                valueView: diagnosticsHotkeyValue
            ),
            diagnosticRow(
                title: "默认幕帘",
                valueView: diagnosticsModeValue
            ),
            diagnosticRow(
                title: "远程兼容",
                valueView: diagnosticsRemoteValue
            ),
        ])

        let copyButton = AuleumButton(
            title: "复制诊断信息",
            symbol: "doc.on.doc",
            style: .secondary,
            target: self,
            action: #selector(copyDiagnostics)
        )
        let auditButton = AuleumButton(
            title: "打开审计日志",
            symbol: "list.bullet.rectangle",
            style: .secondary,
            target: self,
            action: #selector(openAuditLog)
        )
        let configButton = AuleumButton(
            title: "打开配置文件",
            symbol: "doc.badge.gearshape",
            style: .secondary,
            target: self,
            action: #selector(openConfigFile)
        )
        let buttons = AuleumTheme.stack(
            [copyButton, auditButton, configButton],
            orientation: .horizontal,
            spacing: 10,
            alignment: .centerY
        )
        let pathLabel = NSTextField(labelWithString: Paths.configURL.path)
        pathLabel.font = .monospacedSystemFont(ofSize: 9.5, weight: .regular)
        pathLabel.textColor = AuleumTheme.tertiaryInk
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.isSelectable = true
        let diagnosticsCard = AuleumCardView()
        let diagnosticsStack = AuleumTheme.stack(
            [buttons, pathLabel],
            spacing: 14
        )
        diagnosticsCard.contentView.addSubview(diagnosticsStack)
        pin(diagnosticsStack, to: diagnosticsCard.contentView)
        buttons.widthAnchor.constraint(equalTo: diagnosticsStack.widthAnchor).isActive = true
        pathLabel.widthAnchor.constraint(equalTo: diagnosticsStack.widthAnchor).isActive = true

        return page(views: [versionCard, diagnosticsCard], spacing: AuleumTheme.sectionSpacing)
    }

    func refreshPermissions(forceHelper: Bool = false) {
        let ax = Permissions.hasAccessibility()
        let cachedScreen = Permissions.hasScreenRecording()
        applyPermissionStatus(
            accessibility: ax,
            screenRecording: cachedScreen
        )
        // 仅在显式强制刷新或录屏尚未授权时触发独立助手探测，避免已授权时每 1.8s 拉起助手。
        if Permissions.usesCaptureHelper && (forceHelper || !cachedScreen) {
            Permissions.refreshScreenRecordingAsync(force: forceHelper || !cachedScreen) { [weak self] screen in
                self?.applyPermissionStatus(
                    accessibility: Permissions.hasAccessibility(),
                    screenRecording: screen
                )
            }
        }
    }

    private func applyPermissionStatus(accessibility: Bool, screenRecording: Bool) {
        hasAccessibility = accessibility
        hasScreenRecording = screenRecording
        accessibilityRow.setGranted(hasAccessibility)
        screenRecordingRow.setGranted(hasScreenRecording)
        let ready = hasAccessibility && hasScreenRecording
        sidebarPill.update(
            text: ready ? "权限就绪" : "需要授权",
            color: ready ? AuleumTheme.success : AuleumTheme.warning
        )
        headerPill.update(
            text: ready ? "已就绪" : "未完成",
            color: ready ? AuleumTheme.success : AuleumTheme.danger
        )
        permissionActionButton.setTitle(ready ? "重新检查" : "打开系统设置")
        permissionActionButton.image = NSImage(
            systemSymbolName: ready ? "arrow.clockwise" : "gearshape",
            accessibilityDescription: nil
        )
        updatePermissionPollingState()
    }

    /// 仅在停留在权限页且存在缺失项时才轮询，离开权限页或两项均已授权后自动停止定时器。
    func updatePermissionPollingState() {
        let needsPolling = window?.isVisible == true
            && selectedPage == .permissions
            && (!hasAccessibility || !hasScreenRecording)
        if needsPolling {
            startPermissionPolling()
        } else {
            stopPermissionPolling()
        }
    }

    func startPermissionPolling() {
        guard permissionTimer == nil else { return }
        let interval: TimeInterval = Permissions.usesCaptureHelper ? 1.8 : 1.0
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.refreshPermissions(forceHelper: !self.hasScreenRecording)
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    func stopPermissionPolling() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    @objc func openPermissions() {
        if hasAccessibility && hasScreenRecording {
            refreshPermissions(forceHelper: true)
            return
        }
        onOpenPermissions?()
    }

    @objc func copyDiagnostics() {
        let lines = [
            "accessibility: \(Permissions.hasAccessibility() ? "granted" : "missing")",
            "screen_recording: \(Permissions.hasScreenRecording() ? "granted" : "missing")",
            "capture_helper: \(Permissions.usesCaptureHelper ? "helper" : "in-process")",
            "excluded_displays: \(config.excludedDisplayUUIDs.count)",
            "displays: \(NSScreen.screens.count)",
            "hold_to_auth: \(holdField.value)",
            "double_escape: \(doubleField.value)",
            "veil_color: \(veilColorHex)",
            "hotkey: \(hotkeyDisplay)",
            "hide_cursor: \(hideCursorSwitch.state == .on)",
            "remote_compatibility: \(remoteCompatibilitySwitch.state == .on)",
            "remote_auto_detect: \(remoteAutoSwitch.state == .on)",
            "remote_activate_on_input_only: \(remoteActivateOnInputOnlySwitch.state == .on)",
            "clamshell: \(clamshellSwitch.state == .on)",
            "idle_auto: \(idleSwitch.state == .on)",
            "idle_minutes: \(Int(idleMinutesField.value.rounded()))",
            "schedule: \(scheduleSwitch.state == .on)",
            "schedule_start: \(minutes(from: scheduleStartPicker))",
            "schedule_end: \(minutes(from: scheduleEndPicker))",
            "schedule_weekdays: \(selectedWeekdays)",
            "default_protection_minutes: \(Int(protectionMinutesField.value.rounded()))",
            "version: \(Self.version)",
            "config: \(Paths.configURL.path)",
        ]
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    @objc func openAuditLog() {
        NSWorkspace.shared.open(Paths.auditURL)
    }

    @objc func openConfigFile() {
        NSWorkspace.shared.open(Paths.configURL)
    }
}
