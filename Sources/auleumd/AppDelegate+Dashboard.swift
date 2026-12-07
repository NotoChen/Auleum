import AppKit
import AuleumKit

extension AppDelegate {
    // MARK: - 菜单栏

    func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp])
        statusItem = item

        statusPopover = StatusPopoverController(
            provider: { [weak self] in
                self?.dashboardSnapshot() ?? DashboardSnapshot(
                    veilState: .idle,
                    authMethod: nil,
                    degradedReason: nil,
                    recording: false,
                    hotkey: "—",
                    elapsed: "00:00",
                    scene: nil,
                    sceneMinutes: Dictionary(
                        uniqueKeysWithValues: AuleumScene.allCases.map {
                            ($0, $0.defaultProtectionMinutes)
                        }
                    ),
                    sceneHotkeys: [:],
                    protectionRemaining: nil,
                    hasAccessibility: false,
                    hasScreenRecording: false,
                    version: "dev"
                )
            },
            actions: DashboardActions(
                toggle: { [weak self] in
                    self?.toggleFromDashboard()
                },
                activateScene: { [weak self] scene in
                    self?.activateScene(scene)
                },
                quickProtect: { [weak self] minutes in
                    self?.quickProtect(minutes: minutes)
                },
                stopRecording: { [weak self] in
                    self?.menuStopRecording()
                },
                permissions: { [weak self] in
                    self?.showPermissionGuide(openSettings: true)
                },
                settings: { [weak self] in
                    self?.showSettings()
                },
                quit: { [weak self] in
                    self?.menuQuit()
                },
                checkForUpdates: { [weak self] in
                    self?.checkForUpdates()
                },
                installUpdate: { [weak self] in
                    self?.installAvailableUpdate()
                },
                toggleRemoteMode: { [weak self] in
                    self?.toggleRemoteModeFromDashboard()
                }
            )
        )
        updateStatusItem()
    }

    func updateStatusItem() {
        let apply = { [weak self] in
            guard let self else { return }
            let brand = AuleumBrand.displayName
            var tooltip: String
            if self.authPending {
                tooltip = self.authMethod == .password
                    ? "\(brand)：等待密码验证"
                    : "\(brand)：等待 Touch ID"
            } else if self.veilOn && self.veilDegraded {
                if let reason = self.lastVeilFailureReason {
                    tooltip = "\(brand)：已开启（保护降级：\(reason)）"
                } else {
                    tooltip = "\(brand)：已开启（保护降级）"
                }
            } else if self.veilOn {
                tooltip = "\(brand)：已开启"
            } else if self.captureService.isRecording {
                tooltip = "\(brand)：正在录制"
            } else {
                tooltip = "\(brand)：待命"
            }
            if self.effectiveRemoteMode {
                tooltip += " · 远程兼容"
            }
            if let update = self.updates?.state {
                switch update.phase {
                case .available, .ready:
                    let version = update.latestVersion.map { " v\($0)" } ?? ""
                    tooltip += " · 可更新\(version)"
                case .downloading:
                    tooltip += " · 正在下载更新"
                case .installing:
                    tooltip += " · 正在安装更新"
                default:
                    break
                }
            }
            let badgeState: AuleumGlyph.BadgeState
            if self.veilOn && self.veilDegraded {
                badgeState = .degraded
            } else if self.captureService.isRecording {
                badgeState = .recording
            } else if self.veilOn || self.authPending {
                badgeState = .active
            } else {
                badgeState = .idle
            }
            let countdownText = MenuBarCountdown.label(
                veilOn: self.veilOn,
                enabled: self.config.showMenuBarCountdown,
                remainingSeconds: self.protectionRemainingSeconds()
            )
            if let countdownText {
                tooltip += " · 剩余 \(countdownText)"
            }
            let image = AuleumGlyph.image(state: badgeState)
            image.accessibilityDescription = tooltip
            if let button = self.statusItem?.button {
                button.image = image
                if let countdownText {
                    self.statusItem?.length = NSStatusItem.variableLength
                    button.imagePosition = .imageLeft
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
                        .baselineOffset: 0.5,
                    ]
                    button.attributedTitle = NSAttributedString(
                        string: " \(countdownText)",
                        attributes: attrs
                    )
                } else {
                    button.title = ""
                    button.imagePosition = .imageOnly
                    self.statusItem?.length = NSStatusItem.squareLength
                }
                button.toolTip = tooltip
                button.setAccessibilityLabel(tooltip)
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    func syncStatusCountdownTimer() {
        let shouldTick = veilOn && config.showMenuBarCountdown && protectionDeadline != nil
        if shouldTick {
            guard statusCountdownTimer == nil else { return }
            let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
                self?.updateStatusItem()
            }
            timer.tolerance = 5.0
            RunLoop.main.add(timer, forMode: .common)
            statusCountdownTimer = timer
        } else {
            statusCountdownTimer?.invalidate()
            statusCountdownTimer = nil
        }
    }

    @objc func statusItemClicked() {
        guard let button = statusItem?.button else { return }
        statusPopover?.toggle(relativeTo: button)
        if Permissions.usesCaptureHelper {
            Permissions.refreshScreenRecordingAsync(force: false) { [weak self] _ in
                self?.updateStatusItem()
            }
        }
    }

    func toggleFromDashboard() {
        if state == .active {
            requestExit(trigger: .dashboard)
        } else if state == .idle {
            startVeil()
        }
    }

    func activateScene(_ scene: AuleumScene) {
        guard state == .idle else { return }
        startVeil(
            trigger: .scene,
            protectionMinutes: config.protectionMinutes(for: scene),
            scene: scene
        )
    }

    func handleSceneHotkey(_ scene: AuleumScene) {
        guard state == .idle else { return }
        activateScene(scene)
    }

    func quickProtect(minutes: Int) {
        switch state {
        case .idle:
            startVeil(
                trigger: .manual,
                protectionMinutes: min(1440, max(0, minutes))
            )
        case .active:
            if minutes == 0 {
                clearProtection()
            } else {
                extendProtection(by: minutes)
            }
        case .authenticating:
            break
        }
    }

    func extendProtection(by minutes: Int) {
        guard veilOn else { return }
        let bounded = min(1440, max(1, minutes))
        let base = max(Date(), protectionDeadline ?? Date())
        let deadline = base.addingTimeInterval(TimeInterval(bounded * 60))
        protectionItem?.cancel()
        protectionDeadline = deadline
        protectionPrompted = false
        sessionProtectionMinutes = max(
            1,
            Int(ceil(deadline.timeIntervalSinceNow / 60))
        )
        let item = DispatchWorkItem { [weak self] in
            self?.protectionExpired()
        }
        protectionItem = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + max(0, deadline.timeIntervalSinceNow),
            execute: item
        )
        audit.write("protection_extended", [
            "minutes": bounded,
            "deadline": ISO8601DateFormatter().string(from: deadline),
            "trigger": sessionTrigger.rawValue,
        ])
        syncStatusCountdownTimer()
        updateStatusItem()
    }

    func clearProtection() {
        guard veilOn else { return }
        protectionItem?.cancel()
        protectionItem = nil
        protectionDeadline = nil
        protectionPrompted = false
        sessionProtectionMinutes = 0
        audit.write("protection_cleared", ["reason": "dashboard_unlimited"])
        syncStatusCountdownTimer()
        updateStatusItem()
    }

    func dashboardSnapshot() -> DashboardSnapshot {
        let elapsed = sessionStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        let recording = captureService.recordingSnapshot().isRecording
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let totalDisplays = NSScreen.screens.count
        let coveredDisplays = veilOn ? shield.coveredDisplayIDs.count : totalDisplays
        return DashboardSnapshot(
            veilState: state,
            authMethod: authPending ? authMethod : nil,
            degradedReason: veilDegraded
                ? (lastVeilFailureReason ?? "原因未记录")
                : nil,
            recording: recording,
            hotkey: hotkeyDisplay,
            elapsed: elapsedText(elapsed),
            scene: sessionScene,
            sceneMinutes: Dictionary(
                uniqueKeysWithValues: AuleumScene.allCases.map {
                    ($0, config.protectionMinutes(for: $0))
                }
            ),
            sceneHotkeys: Dictionary(
                uniqueKeysWithValues: AuleumScene.allCases.map {
                    ($0, config.sceneHotkey(for: $0).displayString)
                }
            ),
            protectionRemaining: protectionDeadline.map { _ in
                elapsedText(TimeInterval(protectionRemainingSeconds()))
            },
            hasAccessibility: Permissions.hasAccessibility(),
            hasScreenRecording: Permissions.hasScreenRecording(),
            version: version,
            update: updates.state,
            remoteMode: effectiveRemoteMode,
            remoteModeSource: remoteModeSource,
            remoteTools: remoteRegistry.snapshot().tools
                .map(\.displayName)
                .sorted(),
            remoteCompatibilityEnabled: config.remoteCompatibilityEnabled,
            sessionSummary: cachedSessionSummary,
            coveredDisplayCount: coveredDisplays,
            totalDisplayCount: totalDisplays
        )
    }

    func toggleRemoteModeFromDashboard() {
        toggleRemoteModeOverride()
    }

    func handleHotkey() {
        if state == .active {
            // 全局快捷键只接受本机物理 HID 来源；按物理输入处理，
            // 让退出验证优先 Touch ID。
            requestExit(trigger: .hotkey, inputOrigin: .physical)
            return
        }
        guard state == .idle else { return }
        startVeil()
    }

    func startVeil(
        trigger: AuleumTrigger = .manual,
        protectionMinutes: Int? = nil,
        scene: AuleumScene? = nil
    ) {
        // 保持 nil 透传给 turnOn：turnOn 在已起幕时把非 nil 视为显式修改保护时长，
        // 在待命起幕时会自动回退到 config.defaultProtectionMinutes。
        let response = turnOn(
            trigger: trigger,
            protectionMinutes: protectionMinutes,
            scene: scene
        )
        if !response.ok {
            if !Permissions.hasAccessibility() {
                // 缺辅助功能权限：直接摆引导面板并进入辅助功能设置。
                showPermissionGuide(openSettings: true)
            } else {
                presentError(response.message)
            }
        }
    }

    @objc func menuStopRecording() {
        let brand = AuleumBrand.displayName
        guard captureService.isRecording else {
            presentError("当前没有在录制", title: brand)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let response = self.recordStop()
            if !response.ok {
                DispatchQueue.main.async { [weak self] in
                    self?.presentError(response.message, title: brand)
                }
            }
        }
    }

    func presentError(_ message: String, title: String = "幕帘没能开启") {
        // 幕帘开着时弹模态框会被遮挡层盖住，还阻塞主线程上的保障逻辑；
        // 改为记录审计和日志，用声音提示用户。
        if veilOn {
            audit.write("ui_error", ["title": title, "message": message])
            NSLog("Auleum: %@ — %@", title, message)
            NSSound.beep()
            return
        }
        // 已经有模态框时不能再开一个：嵌套 runModal 会把界面卡在两层循环里。
        if NSApp.modalWindow != nil {
            NSSound.beep()
            NSLog("Auleum: %@ — %@", title, message)
            audit.write("ui_error", [
                "title": title,
                "message": message,
                "modal": true,
            ])
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    @objc func menuQuit() {
        teardown()
        NSApp.terminate(nil)
    }
}
