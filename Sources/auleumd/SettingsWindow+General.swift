import AppKit
import AuleumKit

extension SettingsWindowController {
    func makeGeneralPage() -> NSView {
        let colorControls = NSStackView()
        colorControls.orientation = .horizontal
        colorControls.spacing = 8
        colorWell.color = nsColor(from: config.veilColor)
        colorWell.target = self
        colorWell.action = #selector(colorChanged)
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            colorWell.widthAnchor.constraint(equalToConstant: 54),
            colorWell.heightAnchor.constraint(equalToConstant: 28),
        ])
        let resetColor = AuleumButton(
            title: "恢复黑色",
            style: .secondary,
            target: self,
            action: #selector(resetColor)
        )
        colorControls.addArrangedSubview(colorWell)
        colorControls.addArrangedSubview(resetColor)

        hotkeyButton.onCapture = { [weak self] binding in
            self?.diagnosticsHotkeyValue.stringValue = HotkeyPolicy.displayString(
                keyCode: binding.keyCode,
                modifiers: binding.modifiers
            )
            self?.updateDirtyState()
        }
        hotkeyButton.translatesAutoresizingMaskIntoConstraints = false
        hotkeyButton.widthAnchor.constraint(equalToConstant: 124).isActive = true
        hotkeyButton.heightAnchor.constraint(equalToConstant: 32).isActive = true

        for field in [doubleField, holdField, idleMinutesField, protectionMinutesField] {
            field.onChange = { [weak self] in
                self?.updateDirtyState()
            }
        }

        for control in [
            hideCursorSwitch,
            showMenuBarCountdownSwitch,
            passwordFallbackSwitch,
            remoteCompatibilitySwitch,
            remoteAutoSwitch,
            remoteActivateOnInputOnlySwitch,
            launchAtLoginSwitch,
            clamshellSwitch,
        ] {
            control.controlSize = .small
            control.translatesAutoresizingMaskIntoConstraints = false
            control.target = self
            control.action = #selector(controlDidChange)
        }
        remoteCompatibilitySwitch.action = #selector(remoteCompatibilityChanged)
        remoteAutoSwitch.action = #selector(remoteCompatibilityChanged)

        let rows: [NSView] = [
            AuleumSettingRow(
                title: "双击 Esc 解除",
                detail: "窗口内双击物理 Esc，直接验证。",
                control: doubleField
            ),
            AuleumSettingRow(
                title: "长按 Esc 兜底",
                detail: "按住达到时长后验证。",
                control: holdField
            ),
            AuleumSettingRow(
                title: "起幕 / 撤幕快捷键",
                detail: "必须包含 Control、Option 或 Command 中的至少一个。",
                control: hotkeyButton
            ),
            AuleumSettingRow(
                title: "幕帘颜色",
                detail: "输出层 gamma 幕帘的纯色；人眼只能看到这个颜色。",
                control: colorControls
            ),
            AuleumSettingRow(
                title: "隐藏鼠标指针",
                detail: "幕帘期间隐藏指针；远程兼容时强制显示。",
                control: hideCursorSwitch
            ),
            AuleumSettingRow(
                title: "菜单栏显示倒计时",
                detail: "定时保护期间在菜单栏图标旁显示剩余时长（如 42m）；不限时或待命时保持纯图标。",
                control: showMenuBarCountdownSwitch
            ),
            AuleumSettingRow(
                title: "密码验证兜底",
                detail: "Touch ID 不可用或验证失败时改用系统密码面板；默认关闭。",
                control: passwordFallbackSwitch
            ),
            AuleumSettingRow(
                title: "远程控制兼容",
                detail: "幕帘期间放行远控键鼠并显示指针；物理键鼠仍拦截。",
                control: remoteCompatibilitySwitch
            ),
            AuleumSettingRow(
                title: "自动识别远控",
                detail: "检测到 UU、向日葵、AnyDesk、RustDesk、屏幕共享等进程时自动响应。",
                control: remoteAutoSwitch
            ),
            AuleumSettingRow(
                title: "仅远控输入时激活",
                detail: "避免常驻后台远控服务平时放开手势和指针；收到第一帧远控输入即激活，5 分钟无输入自动回落。",
                control: remoteActivateOnInputOnlySwitch
            ),
            AuleumSettingRow(
                title: "开机自启",
                detail: "登录后自动启动；异常退出时由 launchd 拉起，不会绕过验证。",
                control: launchAtLoginSwitch
            ),
            AuleumSettingRow(
                title: "合盖继续运行",
                detail: "申请防休眠；是否继续由 macOS 电源策略决定。",
                control: clamshellSwitch
            ),
        ]
        let mainCard = card(containing: rows)

        displaysStack.orientation = .vertical
        displaysStack.spacing = 10
        displaysStack.alignment = .leading
        displaysStack.translatesAutoresizingMaskIntoConstraints = false
        let displaysHeader = AuleumTheme.label(
            "按显示器选择遮挡范围（纯 gamma）",
            size: 12,
            weight: .semibold
        )
        let displaysHint = AuleumTheme.label(
            "默认全部屏幕参与幕帘；取消勾选某块屏幕后仅遮挡其余屏幕（全不选时自动兜底遮挡全部）。",
            size: 10.5,
            color: AuleumTheme.secondaryInk
        )
        let displaysCardContent = AuleumTheme.stack(
            [displaysHeader, displaysHint, displaysStack],
            spacing: 8,
            alignment: .leading
        )
        displaysStack.widthAnchor.constraint(equalTo: displaysCardContent.widthAnchor).isActive = true
        let displaysCard = AuleumCardView()
        displaysCard.contentView.addSubview(displaysCardContent)
        pin(displaysCardContent, to: displaysCard.contentView)
        rebuildDisplaySwitches()

        cliActionButton.target = self
        cliActionButton.action = #selector(toggleCLIInstallation)
        cliStatusLabel.font = NSFont.systemFont(ofSize: 10.5)
        cliStatusLabel.textColor = AuleumTheme.secondaryInk
        cliStatusLabel.maximumNumberOfLines = 2
        let cliTitle = AuleumTheme.label(
            "命令行工具（auleumctl）",
            size: 12,
            weight: .semibold
        )
        let cliTextStack = AuleumTheme.stack([cliTitle, cliStatusLabel], spacing: 3)
        let cliRow = AuleumTheme.stack(
            [cliTextStack, cliActionButton],
            orientation: .horizontal,
            spacing: 14,
            alignment: .centerY
        )
        let cliCard = AuleumCardView(padding: NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18))
        cliCard.contentView.addSubview(cliRow)
        pin(cliRow, to: cliCard.contentView)
        refreshCLIStatus()

        let touchIcon = AuleumIconTile(
            symbol: "touchid",
            color: AuleumTheme.accent,
            size: 32
        )
        let noteTitle = AuleumTheme.label(
            "Touch ID 是默认出口",
            size: 12,
            weight: .semibold
        )
        let noteText = AuleumTheme.label(
            "验证界面显示在幕帘中央，指纹比对仍由系统完成。密码兜底默认关闭；开启后 Touch ID 不可用或验证失败时改用系统密码面板，期间物理键鼠放行给系统面板，合成输入仍被拦截。远程兼容开启时，已知远控进程和虚拟 HID 设备可以操作被幕帘挡住的桌面，鼠标指针会保持可见；本机物理键鼠仍然拦截。没有可用验证方式时不会允许起幕；应急撤幕使用 panic 或结束进程。",
            size: 10.5,
            color: AuleumTheme.secondaryInk
        )
        let noteStack = AuleumTheme.stack([noteTitle, noteText], spacing: 3)
        let noteRow = AuleumTheme.stack(
            [touchIcon, noteStack],
            orientation: .horizontal,
            spacing: 14,
            alignment: .top
        )
        let noteCard = AuleumCardView(padding: NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18))
        noteCard.contentView.addSubview(noteRow)
        pin(noteRow, to: noteCard.contentView)

        return page(views: [mainCard, displaysCard, cliCard, noteCard], spacing: AuleumTheme.sectionSpacing)
    }

    func refreshCLIStatus() {
        let status = CLIInstaller.status()
        if let installed = status.installedPath {
            cliStatusLabel.stringValue = "已链接到 \(installed)，可在任意终端直接运行 auleumctl。"
            cliStatusLabel.textColor = AuleumTheme.success
            cliActionButton.setTitle("移除链接")
            cliActionButton.isEnabled = true
        } else if let conflict = status.conflictPath {
            cliStatusLabel.stringValue = "\(conflict) 已被其他文件占用，请手动检查后再安装。"
            cliStatusLabel.textColor = AuleumTheme.warning
            cliActionButton.setTitle("重新检查")
            cliActionButton.isEnabled = true
        } else if status.bundledPath == nil {
            cliStatusLabel.stringValue = "当前调试运行未打包 auleumctl；从 Auleum.app 启动后可一键链接到 PATH。"
            cliStatusLabel.textColor = AuleumTheme.secondaryInk
            cliActionButton.setTitle("安装 CLI")
            cliActionButton.isEnabled = false
        } else {
            cliStatusLabel.stringValue = "点击链接到 \(status.preferredTargetPath)，无需输入完整路径即可调用。"
            cliStatusLabel.textColor = AuleumTheme.secondaryInk
            cliActionButton.setTitle("安装 CLI")
            cliActionButton.isEnabled = true
        }
    }

    @objc func toggleCLIInstallation() {
        let current = CLIInstaller.status()
        if current.isInstalled {
            switch CLIInstaller.uninstall() {
            case .success(let removed):
                onAudit?("cli_uninstalled", ["path": removed])
            case .failure(let error):
                presentAlert(title: "移除 CLI 链接失败", message: error.localizedDescription)
            }
        } else if current.conflictPath != nil {
            // Re-check status only
        } else {
            switch CLIInstaller.install() {
            case .success(let target):
                onAudit?("cli_installed", ["path": target])
            case .failure(let error):
                if case .permissionDenied(let msg) = error, msg.contains("取消") {
                    // User cancelled admin prompt; stay quiet.
                } else {
                    presentAlert(title: "安装 CLI 失败", message: error.localizedDescription)
                }
            }
        }
        refreshCLIStatus()
    }

    @objc func colorChanged() {
        updateDirtyState()
    }

    @objc func resetColor() {
        colorWell.color = .black
        updateDirtyState()
    }
}
