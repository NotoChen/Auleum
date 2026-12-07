import AppKit
import AuleumKit
import LocalAuthentication

/// 正常撤幕的验证方式。Touch ID 是默认出口，密码兜底需要显式开启。
enum AuthMethod: String {
    case touchID = "touchid"
    case password = "password"
}

/// 正常撤幕请求的来源，只写审计，不参与授权判断。
enum ExitTrigger: String {
    case escape
    case hotkey
    case dashboard
    case control
    case url
    case schedule
    case protection
    case safety
}

extension AppDelegate {
    // MARK: - 幕帘

    func turnOn(
        trigger: AuleumTrigger = .manual,
        protectionMinutes: Int? = nil,
        scene: AuleumScene? = nil,
        displayID: CGDirectDisplayID? = nil
    ) -> ControlResponse {
        if state == .active {
            if let protectionMinutes {
                configureProtection(
                    minutes: protectionMinutes,
                    auditReason: "updated_by_\(trigger.rawValue)"
                )
                return ControlResponse(
                    ok: true,
                    message: protectionMinutes > 0
                        ? "幕帘已开启，保护时长已更新"
                        : "幕帘已开启，已取消自动结束",
                    data: [
                        "trigger": sessionTrigger.rawValue,
                        "protection_minutes": "\(sessionProtectionMinutes)",
                        "protection_remaining": "\(protectionRemainingSeconds())",
                    ]
                )
            }
            return ControlResponse(ok: true, message: "幕帘已经开着")
        }
        guard state == .idle else {
            return .failure("正在等待验证，不能重复起幕")
        }
        // 没有可用验证方式时不要起幕：开着幕帘却无法正常退出，只能 panic。
        let touchIDAvailable = auth?.isAvailable() == true
        let passwordAvailable = config.allowPasswordFallback
            && auth?.canUseSystemAuthentication() == true
        guard touchIDAvailable || passwordAvailable else {
            audit.write("veil_start_refused", [
                "reason": "no_authentication_method",
                "touchid": touchIDAvailable ? "available" : "unavailable",
                "password_fallback": config.allowPasswordFallback ? "enabled" : "disabled",
            ])
            if config.allowPasswordFallback {
                return .failure("此 Mac 没有可用的 Touch ID，系统密码验证也不可用。幕帘开启后无法正常撤幕，因此未开启。")
            }
            return .failure("此 Mac 没有可用的 Touch ID。幕帘开启后无法正常撤幕，因此未开启；可在设置中开启密码验证，或先启用 Touch ID。")
        }
        guard !systemAsleep, !sessionInactive else {
            return .failure("系统睡眠或会话未激活，幕帘未开启")
        }
        guard controlServerReady else {
            return .failure("本地控制面不可用，无法安全开启幕帘")
        }
        guard Permissions.hasAccessibility() else {
            return .failure("缺少「设备控制和数据访问」权限，幕帘未开启。请先在辅助功能中授权 \(AuleumBrand.displayName)（无需重启）。")
        }
        let screens = ScreenInventory.current()
        guard !screens.isEmpty else {
            return .failure("没有可用的显示器，幕帘未开启")
        }
        // 在写入任何会话字段之前先校验目标显示器，避免 `--display-id` 无效时残留半初始化状态。
        let displaySelection = DisplaySelectionPolicy.select(
            screens: screens,
            excludedUUIDs: Set(config.excludedDisplayUUIDs),
            overrideDisplayID: displayID
        )
        guard !displaySelection.targetDisplayIDs.isEmpty else {
            return .failure(
                displayID.map { "找不到显示器 ID \($0)" } ?? "没有可用的显示器"
            )
        }
        let effectiveMinutes = min(
            1440,
            max(
                0,
                protectionMinutes
                    ?? scene.map { config.protectionMinutes(for: $0) }
                    ?? config.defaultProtectionMinutes
            )
        )

        let startedAt = Date()
        // 起幕前刷新一次，确保刚启动/刚切换的远控工具在本次会话里生效。
        refreshRemoteMode()
        sessionStartedAt = startedAt
        veilDegraded = false
        lastVeilFailureReason = nil
        coverRecoveryAttempts = 0
        failureAuditTimes.removeAll()
        sessionAuthPrompts = 0
        sessionAuthFailures = 0
        // 录制元数据属于录制会话，不属于幕帘会话：起幕时不能清掉，
        // 否则正在进行的录制会失去开始时间和调用方归属。
        sessionTrigger = trigger
        sessionScene = scene
        sessionProtectionMinutes = effectiveMinutes
        sessionDisplayOverrideID = displayID
        protectionPrompted = false
        if hotkeysNeedRestart {
            startGlobalHotkeyIfPermitted()
        }

        func rollback(_ message: String) -> ControlResponse {
            shield?.lower()
            inputGuard.setEnabled(false)
            inputGuard.stop()
            sessionStartedAt = nil
            sessionTrigger = .manual
            sessionScene = nil
            sessionProtectionMinutes = 0
            sessionDisplayOverrideID = nil
            protectionDeadline = nil
            protectionPrompted = false
            audit.write("veil_start_failed", [
                "trigger": trigger.rawValue,
                "reason": message,
            ])
            return .failure(message)
        }

        NSLog("veil.turnOn begin displays=%d targets=%d", screens.count, displaySelection.targetDisplayIDs.count)
        guard inputGuard.start() else {
            NSLog("veil.turnOn tap FAILED")
            DispatchQueue.main.async { [weak self] in
                self?.showPermissionGuide(openSettings: true)
            }
            // 走同一条回滚路径：清掉已写入的会话状态和快捷键重挂，
            // 否则失败的起幕会留下“半个会话”。
            return rollback("事件拦截启动失败：请在「系统设置 → 隐私与安全性 → 辅助功能」里勾选 \(AuleumBrand.displayName)，然后重新开启幕帘")
        }
        // 先启用拦截，再铺遮挡层：铺层期间物理输入也不能漏过去。
        // 如果铺层失败，rollback 会立即停掉 tap。
        inputGuard.setEnabled(true)

        shield.hidesCursor = config.hideCursorDuringVeil
        shield.remoteMode = effectiveRemoteMode
        shield.backgroundColor = AuleumColor(hex: config.veilColor) ?? .black
        guard shield.raise(displayIDs: displaySelection.targetDisplayIDs) else {
            return rollback(shield.lastError ?? "无法建立输出层黑幕，幕帘未开启")
        }
        NSLog("veil.turnOn shield raised")

        sentinel.preventsClamshellSleep = config.clamshellModeEnabled
        sentinel.enable()
        state = .active
        // 从状态面板起幕时 Auleum 仍是活动应用；远控模式下让出焦点，
        // 否则远控端的键盘输入没有可接收的下层应用。
        relinquishFocusForRemoteMode()
        healthWatchdog?.start()
        configureProtection(
            minutes: effectiveMinutes,
            auditReason: "session_start_\(trigger.rawValue)"
        )
        updateStatusItem()
        let blackDisplaysCount = displaySelection.targetDisplayIDs.count
        audit.write("veil_on", [
            "displays": screens.count,
            "black_displays": blackDisplaysCount,
            "trigger": trigger.rawValue,
            "scene": scene?.rawValue ?? "",
            "protection_minutes": effectiveMinutes,
            "remote_mode": effectiveRemoteMode,
            "remote_tools": remoteToolsSummary,
        ])
        NSLog("veil.turnOn complete")

        if config.safetyTimeoutSeconds > 0 {
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.veilOn else { return }
                // 开发兜底也只发起验证，不直接撤幕。
                self.audit.write("safety_timeout", ["action": "auth_requested"])
                self.requestExit(trigger: .safety)
            }
            safetyItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + config.safetyTimeoutSeconds, execute: item)
        }

        return ControlResponse(ok: true, message: "幕帘已开启", data: [
            "displays": "\(screens.count)",
            "black_displays": "\(blackDisplaysCount)",
            "trigger": trigger.rawValue,
            "scene": scene?.rawValue ?? "",
            "protection_minutes": "\(effectiveMinutes)",
            "protection_remaining": "\(protectionRemainingSeconds())",
            "hold_to_auth": "\(config.holdToAuthSeconds)s",
            "remote_mode": effectiveRemoteMode ? "on" : "off",
            "remote_mode_source": remoteModeSource,
        ])
    }

    func turnOff(reason: String) {
        guard state.isOn else { return }
        let endedAt = Date()
        let duration = sessionStartedAt.map { endedAt.timeIntervalSince($0) } ?? 0
        state = .idle
        authGeneration &+= 1
        auth.cancel()
        authCard?.close()
        authCard = nil
        healthWatchdog?.stop()
        coverRecoveryItem?.cancel()
        coverRecoveryItem = nil
        coverRecoveryAttempts = 0
        veilDegraded = false
        lastVeilFailureReason = nil
        failureAuditTimes.removeAll()
        safetyItem?.cancel()
        safetyItem = nil
        protectionItem?.cancel()
        protectionItem = nil
        protectionDeadline = nil
        syncStatusCountdownTimer()
        // 先恢复屏幕，再放行物理输入。反过来会留下几毫秒“看不见但能点”的窗口。
        shield.lower()
        inputGuard.setEnabled(false)
        inputGuard.stop()
        sentinel.disable()
        if hotkeysNeedRestart {
            startGlobalHotkeyIfPermitted()
        }
        screensAsleepWithClamshell = false
        updateStatusItem()
        audit.write("veil_off", [
            "reason": reason,
            "trigger": sessionTrigger.rawValue,
        ])
        finishSession(
            reason: reason,
            endedAt: endedAt,
            duration: duration
        )
        sessionStartedAt = nil
        sessionTrigger = .manual
        sessionScene = nil
        sessionProtectionMinutes = 0
        sessionDisplayOverrideID = nil
        protectionPrompted = false
        maybeInstallUpdateAfterIdle()
        // 关闭开机自启的延后退出要等幕帘真正撤下后才能执行。
        terminateForManagedAgentIfIdle()
    }

    func finishSession(reason: String,
                       endedAt: Date,
                       duration: TimeInterval) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let inputCounters = inputGuard.counters()

        var details: [String: Any] = [
            "reason": reason,
            "duration_seconds": (duration * 10).rounded() / 10,
            "auth_prompts": sessionAuthPrompts,
            "auth_failures": sessionAuthFailures,
            "physical_blocked": inputCounters.physicalBlocked,
            "trigger": sessionTrigger.rawValue,
            "protection_minutes": sessionProtectionMinutes,
        ]
        if let started = sessionStartedAt { details["started_at"] = formatter.string(from: started) }
        details["ended_at"] = formatter.string(from: endedAt)
        if let sessionScene {
            details["scene"] = sessionScene.rawValue
        }
        audit.write("session_summary", details)
        audit.flush()
        reloadSessionSummaryAsync()
    }

    /// 没有可用验证方式时保持幕帘。gamma 幕帘不能显示文字，
    /// 只记录审计并在日志里留下可操作提示。
    private func keepVeilWithoutAuthentication(trigger: ExitTrigger,
                                               remoteRequest: Bool = false) {
        audit.write("biometrics_unavailable", [
            "action": "veil_kept",
            "trigger": trigger.rawValue,
            "password_fallback": config.allowPasswordFallback ? "enabled" : "disabled",
            "remote_input": remoteRequest,
        ])
        let hint: String
        if remoteRequest, !config.allowPasswordFallback {
            hint = "远控输入需要密码验证；请开启密码兜底、在本机用 Touch ID，或用 auleumctl panic 应急撤幕"
        } else if config.allowPasswordFallback {
            hint = "系统密码验证不可用；修复后重试，或使用 auleumctl panic 应急撤幕"
        } else {
            hint = "Touch ID 不可用；可在设置中开启密码验证，或使用 auleumctl panic 应急撤幕"
        }
        NSLog("Auleum: %@", hint)
    }

    /// 双击/长按 Esc、再次按起幕快捷键或 auleumctl off：
    /// 默认在幕帘内显示自定义 Touch ID 卡片；Touch ID 不可用时直接用
    /// 系统密码面板。开启密码兜底后，指纹失败或锁定也会转入密码面板。
    /// 撤幕方式按输入来源选择：本机物理输入优先 Touch ID；远控输入不能
    /// 完成 Touch ID，只有密码兜底开启时才走系统密码，否则保持幕帘。
    func requestExit(trigger: ExitTrigger,
                     inputOrigin: InputOrigin? = nil) {
        // 锁屏/睡眠期间不拉起认证界面，避免在登录界面背后静默失败并消耗退出触发。
        guard state == .active, !sessionInactive, !systemAsleep else { return }

        let remoteRequest = effectiveRemoteMode
            && (inputOrigin == .remoteProcess
                || inputOrigin == .virtualDevice)
        let biometricsContext = auth.makeContext()
        let systemContext = auth.makeSystemContext()
        let preferred = ExitAuthPolicy.preferredMethod(
            remoteRequest: remoteRequest,
            physicalRequest: inputOrigin?.isLocalPhysical == true,
            remoteMode: effectiveRemoteMode,
            passwordFallbackEnabled: config.allowPasswordFallback,
            biometricsAvailable: biometricsContext != nil,
            systemAuthAvailable: systemContext != nil
        )
        let method: AuthMethod
        let context: LAContext
        if let preferred {
            let selected: LAContext?
            switch preferred {
            case .password:
                selected = systemContext
            case .touchID:
                selected = biometricsContext
            }
            guard let selected else {
                // 策略选中的方式在生成上下文时不可用：保持幕帘。
                keepVeilWithoutAuthentication(
                    trigger: trigger,
                    remoteRequest: remoteRequest
                )
                return
            }
            method = preferred == .password ? .password : .touchID
            context = selected
        } else {
            // 普通出口没有可用验证方式时保持幕帘，应急路径仍可用 panic。
            keepVeilWithoutAuthentication(
                trigger: trigger,
                remoteRequest: remoteRequest
            )
            return
        }

        state = .authenticating
        authGeneration &+= 1
        let generation = authGeneration
        authMethod = method
        updateStatusItem()
        if shield.isUp, !shield.demoteForAuth() {
            // 降层失败：回到未认证状态，不要在幕帘后面留下半个认证界面。
            state = .active
            inputGuard.setAuthenticationMode(false)
            updateStatusItem()
            refreshVeilHealth()
            audit.write("auth_aborted", [
                "trigger": trigger.rawValue,
                "method": method.rawValue,
                "reason": "cover_unavailable",
            ])
            return
        }
        switch method {
        case .touchID:
            inputGuard.setAuthenticationMode(true)
            let card = AuthCard(
                context: context,
                passwordFallbackEnabled: config.allowPasswordFallback
            )
            authCard = card
            card.show()
        case .password:
            // 系统密码面板需要物理键盘和鼠标；合成输入已经在 tap 里拦截。
            inputGuard.setPasswordAuthenticationMode(true)
            shield.revealCursorForAuth()
        }
        sessionAuthPrompts += 1
        audit.write("auth_prompt", [
            "trigger": trigger.rawValue,
            "method": method.rawValue,
            "remote_mode": effectiveRemoteMode,
            "remote_input": remoteRequest,
            "physical_input": inputOrigin == .physical,
        ])

        let completion: (Bool, Error?) -> Void = { [weak self] ok, error in
            guard let self else { return }
            guard self.authGeneration == generation, self.state == .authenticating else { return }
            if ok {
                self.completeAuthentication(method: method, generation: generation)
                return
            }
            // 用户主动取消不回退到密码；指纹失败、锁定或硬件错误才进入密码兜底。
            if method == .touchID,
               self.config.allowPasswordFallback,
               self.shouldFallBackToPassword(after: error),
               let systemContext = self.auth.makeSystemContext() {
                self.startPasswordFallback(
                    trigger: trigger,
                    previousGeneration: generation,
                    context: systemContext
                )
                return
            }
            self.failAuthentication(method: method, trigger: trigger)
        }
        switch method {
        case .touchID:
            auth.authenticate(using: context, reason: "解除幕帘", completion: completion)
        case .password:
            auth.authenticateWithSystem(
                using: context,
                reason: "解除幕帘",
                completion: completion
            )
        }
    }

    /// 认证成功：Touch ID 卡片停留一小会儿展示成功勾选，然后撤幕。
    private func completeAuthentication(method: AuthMethod, generation: UInt64) {
        let delay: TimeInterval = method == .touchID ? 0.35 : 0.1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            guard self.authGeneration == generation,
                  self.state == .authenticating else { return }
            self.turnOff(reason: method.rawValue)
        }
    }

    private func failAuthentication(method: AuthMethod, trigger: ExitTrigger) {
        authCard?.close()
        authCard = nil
        state = .active
        inputGuard.setAuthenticationMode(false)
        if shield.isUp {
            shield.restoreLevel()
        }
        // restoreLevel 失败只会降级，不会撤幕；随后刷新健康状态并重试补涂。
        guard state == .active else { return }
        sessionAuthFailures += 1
        audit.write("auth_failed", [
            "trigger": trigger.rawValue,
            "method": method.rawValue,
        ])
        updateStatusItem()
        refreshVeilHealth()
        // 认证面板关闭后把焦点还给前台应用，避免远控键盘继续落在 Auleum。
        relinquishFocusForRemoteMode()
    }

    /// 指纹失败、锁定、硬件错误和用户主动选择「使用密码」都回退；
    /// Esc、应用取消和系统取消保持幕帘。
    private func shouldFallBackToPassword(after error: Error?) -> Bool {
        guard let error = error as? LAError else { return false }
        switch error.code {
        case .userCancel, .appCancel, .systemCancel:
            return false
        default:
            return true
        }
    }

    /// 从 Touch ID 卡片切换到系统密码面板，不撤幕、不关闭认证黑窗。
    private func startPasswordFallback(trigger: ExitTrigger,
                                       previousGeneration: UInt64,
                                       context: LAContext) {
        guard state == .authenticating,
              authGeneration == previousGeneration else { return }
        // 先让旧的 Touch ID 回调失效，再取消 context，避免取消触发的
        // 完成回调把刚起步的密码验证误判成失败。
        authGeneration &+= 1
        let generation = authGeneration
        auth.cancel()
        authCard?.close()
        authCard = nil
        authMethod = .password
        inputGuard.setPasswordAuthenticationMode(true)
        shield.revealCursorForAuth()
        updateStatusItem()
        sessionAuthPrompts += 1
        audit.write("auth_prompt", [
            "trigger": trigger.rawValue,
            "method": AuthMethod.password.rawValue,
            "fallback": "touchid_failed",
            "remote_mode": effectiveRemoteMode,
        ])
        auth.authenticateWithSystem(
            using: context,
            reason: "解除幕帘"
        ) { [weak self] ok, _ in
            guard let self else { return }
            guard self.authGeneration == generation, self.state == .authenticating else { return }
            if ok {
                self.completeAuthentication(method: .password, generation: generation)
            } else {
                self.failAuthentication(method: .password, trigger: trigger)
            }
        }
    }

    /// 认证界面显示期间再按一次物理 Esc：取消认证，回到仍然锁住的幕帘。
    func cancelAuthentication() {
        guard state == .authenticating else { return }
        let method = authMethod
        authGeneration &+= 1
        auth.cancel()
        authCard?.close()
        authCard = nil
        state = .active
        inputGuard.setAuthenticationMode(false)
        if shield.isUp {
            shield.restoreLevel()
        }
        // restoreLevel 失败只会降级，不会撤幕。
        guard state == .active else { return }
        audit.write("auth_cancelled", ["method": method.rawValue])
        updateStatusItem()
        refreshVeilHealth()
        relinquishFocusForRemoteMode()
    }

    func configureProtection(minutes: Int, auditReason: String) {
        protectionItem?.cancel()
        protectionItem = nil
        protectionDeadline = nil
        protectionPrompted = false
        sessionProtectionMinutes = min(1440, max(0, minutes))
        guard sessionProtectionMinutes > 0, veilOn else {
            audit.write("protection_cleared", ["reason": auditReason])
            syncStatusCountdownTimer()
            updateStatusItem()
            return
        }
        let seconds = TimeInterval(sessionProtectionMinutes * 60)
        let deadline = Date().addingTimeInterval(seconds)
        protectionDeadline = deadline
        audit.write("protection_scheduled", [
            "minutes": sessionProtectionMinutes,
            "deadline": ISO8601DateFormatter().string(from: deadline),
            "reason": auditReason,
        ])
        let item = DispatchWorkItem { [weak self] in
            self?.protectionExpired()
        }
        protectionItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
        syncStatusCountdownTimer()
        updateStatusItem()
    }

    func protectionExpired() {
        guard veilOn else { return }
        guard state == .active, !sessionInactive, !systemAsleep else {
            // 到期的瞬间可能正在验证、锁屏或睡眠。不能把事件丢掉，否则用户解锁/取消验证后
            // 保护时长已经结束，却永远等不到下一次到期。期间每秒复查。
            guard !protectionPrompted else { return }
            let item = DispatchWorkItem { [weak self] in
                self?.protectionExpired()
            }
            protectionItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
            return
        }
        guard !protectionPrompted else { return }
        protectionPrompted = true
        audit.write("protection_elapsed", [
            "minutes": sessionProtectionMinutes,
            "trigger": sessionTrigger.rawValue,
        ])
        requestExit(trigger: .protection)
    }

    func protectionRemainingSeconds() -> Int {
        guard let protectionDeadline else { return 0 }
        return max(0, Int(protectionDeadline.timeIntervalSinceNow.rounded(.up)))
    }

    func elapsedText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}
