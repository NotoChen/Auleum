import AppKit
import AuleumKit
import Security

extension AppDelegate {
    // MARK: - 自检

    func doctorReport() -> ControlResponse {
        let mainState = onMain {
            () -> (
                veil: Bool,
                shieldUp: Bool,
                recording: Bool,
                displays: Int,
                controlServer: Bool,
                degraded: Bool,
                degradedReason: String?
            ) in
            (
                self.veilOn,
                self.shield.isUp,
                self.captureService.recordingSnapshot().isRecording,
                NSScreen.screens.count,
                self.controlServerReady,
                self.veilDegraded,
                self.lastVeilFailureReason
            )
        }
        // doctor 在控制面队列上执行，耗时检查（审计、SCK）不能占住主线程，
        // 但配置、快捷键和电源状态都由主线程维护，先在这里做一次快照。
        let settings = onMain {
            (
                config: self.config,
                hotkeyActive: self.hotkeyDispatcher?.isActive == true,
                clamshellStatus: self.sentinel.clamshellStatus,
                hasExternalDisplay: self.sentinel.hasExternalDisplay,
                remoteMode: self.effectiveRemoteMode,
                remoteSource: self.remoteModeSource,
                remoteTools: self.remoteRegistry.snapshot().toolNames,
                remoteProcessCount: self.remoteRegistry.snapshot().remotePIDs.count,
                inputCounters: self.inputGuard.counters()
            )
        }
        let config = settings.config
        var lines: [String] = []
        let ax = Permissions.hasAccessibility()
        let screen = Permissions.hasScreenRecordingLive()
        let helperPath = CaptureHelperClient.helperAppURL?.path ?? ""
        lines.append("权限 设备控制和数据访问：\(ax ? "已授权" : "缺失")")
        lines.append("权限 录屏与系统录音：\(screen ? "已授权" : "缺失")（\(Permissions.usesCaptureHelper ? "独立按需助手" : "进程内")）")
        if Permissions.usesCaptureHelper && !helperPath.isEmpty {
            lines.append("采集助手：\(helperPath)")
        }
        lines.append("分屏排除：\(config.excludedDisplayUUIDs.count) 块")
        lines.append("远控仅输入激活：\(config.remoteActivateOnInputOnly ? "开启" : "关闭")")

        let displayCount = mainState.displays
        if screen {
            let sckCount = captureService.displayCount() ?? 0
            lines.append("显示器：\(displayCount) 块（SCK 可见 \(sckCount) 块）")
        } else {
            lines.append("显示器：\(displayCount) 块（录屏未授权，跳过 SCK 探测）")
        }
        // 在主线程上与实时 veilOn 状态同步执行写探测：避免 doctor 耗时检查期间用户起幕，
        // 导致 supportsOutputBlackout 调用 CGDisplayRestoreColorSyncSettings 闪现桌面。
        let blackoutProbe: (supported: Bool, state: String) = onMain {
            if self.veilOn {
                return (true, "幕帘开启中，跳过写探测")
            }
            let displayIDs = ScreenInventory.current().map(\.displayID)
            guard !displayIDs.isEmpty else {
                return (false, "没有可用显示器")
            }
            let unsupported = displayIDs.filter { !Shield.supportsOutputBlackout($0) }
            if unsupported.isEmpty {
                return (true, "\(displayIDs.count) 块显示器支持")
            }
            return (false, "不支持：\(unsupported.map(String.init).joined(separator: ","))")
        }
        let blackoutSupported = blackoutProbe.supported
        let blackoutState = blackoutProbe.state
        lines.append("输出层黑幕 API：\(blackoutState)")
        let tapOK = canCreateTap()
        let gestureTapOK = canCreateGestureTap()
        let hotkeyOK = settings.hotkeyActive
        let expectedSceneHotkeys = AuleumScene.allCases.filter {
            config.sceneHotkey(for: $0).isValid
        }.count
        let activeSceneHotkeys = hotkeyOK ? expectedSceneHotkeys : 0
        let sceneHotkeysOK = activeSceneHotkeys == expectedSceneHotkeys
        let touchIDOK = auth.isAvailable()
        let passwordAuthOK = auth.canUseSystemAuthentication()
        let exitMethodOK = touchIDOK
            || (config.allowPasswordFallback && passwordAuthOK)
        lines.append("事件 tap：\(tapOK ? "可创建" : "创建失败")")
        lines.append("手势 tap：\(gestureTapOK ? "可创建" : "创建失败")")
        lines.append("全局快捷键：\(hotkeyOK ? "已生效" : "未生效")")
        let sceneHotkeySummary = AuleumScene.allCases.map {
            "\($0.title) \(config.sceneHotkey(for: $0).displayString)"
        }.joined(separator: " / ")
        lines.append(
            "场景快捷键：\(sceneHotkeysOK ? "已生效" : "未完全生效")"
                + "（\(activeSceneHotkeys)/\(expectedSceneHotkeys)）"
                + " · \(sceneHotkeySummary)"
        )
        lines.append("Touch ID：\(touchIDOK ? "可用" : "不可用")")
        lines.append(
            "密码兜底：\(config.allowPasswordFallback ? "已开启" : "关闭")"
                + " · 系统验证\(passwordAuthOK ? "可用" : "不可用")"
        )
        let hotkeyText = HotkeyPolicy.displayString(
            keyCode: config.hotkeyKeyCode,
            modifiers: CGEventFlags(rawValue: config.hotkeyModifiers)
        )
        lines.append("快捷键：\(hotkeyText)（全局监听）")
        lines.append("合盖模式：\(settings.clamshellStatus)")
        let remoteEnabledText = config.remoteCompatibilityEnabled ? "开启" : "关闭"
        let remoteAutoText = config.remoteAutoDetectEnabled ? "开启" : "关闭"
        let remoteActiveText = settings.remoteMode ? "已启用" : "未启用"
        let remoteLine = "远程兼容：\(remoteEnabledText)"
            + " · 自动识别\(remoteAutoText)"
            + " · 当前\(remoteActiveText)"
            + "（\(settings.remoteSource)）"
        lines.append(remoteLine)
        let remoteToolsText = settings.remoteTools.isEmpty
            ? "未检测到"
            : settings.remoteTools
        let remoteSPIText = HIDDeviceInspector.isSPIAvailable ? "可用" : "不可用"
        let remoteToolsLine = "远控工具：\(remoteToolsText)"
            + " · 进程 \(settings.remoteProcessCount) 个"
            + " · 虚拟 HID 识别 \(remoteSPIText)"
        lines.append(remoteToolsLine)
        if settings.remoteMode, !config.allowPasswordFallback {
            lines.append(
                "提示：远程兼容已开启但密码兜底关闭；远控输入无法完成 Touch ID，"
                    + "由远控输入触发的撤幕会保持幕帘并提示。"
            )
        }
        let inputCounters = settings.inputCounters
        let inputLine = "输入计数：物理拦截 \(inputCounters.physicalBlocked)"
            + " · 远控放行 \(inputCounters.remotePassed)"
            + " · 虚拟放行 \(inputCounters.virtualPassed)"
            + " · 虚拟拦截 \(inputCounters.virtualBlocked)"
            + " · 名单拦截 \(inputCounters.deniedBlocked)"
        lines.append(inputLine)

        let agent = LaunchAgent.status()
        lines.append("开机自启：\(agent.installed ? "已安装" : "未安装")\(agent.installed ? (agent.loaded ? "、已加载" : "、未加载") : "")")

        let verify = AuditLog.verify()
        let auditLine = verify.ok
            ? "审计：\(verify.count) 条已校验" + (verify.legacy > 0 ? "（另有 \(verify.legacy) 条旧格式）" : "") + "，哈希链完整"
            : "审计：第 \(verify.brokenAtLine ?? -1) 行断裂（\(verify.reason ?? "")）"
        lines.append(auditLine)
        let auditStatus = audit.status()
        if auditStatus.writeFailures > 0 {
            lines.append("审计写入失败：\(auditStatus.writeFailures) 次（\(auditStatus.lastWriteError ?? "unknown")）")
        }
        if let issue = AuleumConfig.lastLoadIssue {
            lines.append("配置：\(issue)")
        }
        let updateState = onMain { self.updates.state }
        lines.append(
            "更新：\(updatePhaseName(updateState.phase))"
                + (updateState.latestVersion.map { " · 最新 v\($0)" } ?? "")
                + (updateState.message.map { " · \($0)" } ?? "")
        )

        lines.append("签名：\(signingIdentity())")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        lines.append("版本：\(version)")
        lines.append("可执行文件：\(Bundle.main.bundlePath)")
        lines.append("状态：幕帘\(mainState.veil ? "开启" : "关闭")、录屏\(mainState.recording ? "进行中" : "空闲")")
        if mainState.degraded {
            lines.append("降级：\(mainState.degradedReason ?? "未知原因")")
        }
        lines.append("控制面：\(mainState.controlServer ? "可用" : "不可用")")

        let data: [String: String] = [
            "accessibility": ax ? "granted" : "missing",
            "screen_recording": screen ? "granted" : "missing",
            "capture_helper": Permissions.usesCaptureHelper ? "helper" : "in-process",
            "capture_helper_path": helperPath,
            "excluded_displays": "\(config.excludedDisplayUUIDs.count)",
            "remote_activate_on_input_only": config.remoteActivateOnInputOnly ? "on" : "off",
            "displays": "\(displayCount)",
            "output_blackout": mainState.veil
                ? "active"
                : (blackoutSupported ? "ok" : "failed"),
            "tap": tapOK ? "ok" : "failed",
            "gesture_tap": gestureTapOK ? "ok" : "failed",
            "global_hotkey": hotkeyOK ? "ok" : "failed",
            "scene_hotkeys": sceneHotkeysOK ? "ok" : "failed",
            "scene_hotkeys_active": "\(activeSceneHotkeys)/\(expectedSceneHotkeys)",
            "clamshell_status": config.clamshellModeEnabled
                ? (settings.hasExternalDisplay
                    ? "external-display"
                    : "idle-assertion-only")
                : "off",
            "touchid": touchIDOK ? "ok" : "unavailable",
            "password_fallback": config.allowPasswordFallback ? "on" : "off",
            "password_auth": passwordAuthOK ? "ok" : "unavailable",
            "audit_ok": verify.ok ? "yes" : "no",
            "audit_write_failures": "\(auditStatus.writeFailures)",
            "launch_agent": agent.installed ? "installed" : "absent",
            "control_server": mainState.controlServer ? "ok" : "failed",
            "degraded": mainState.degraded ? "yes" : "no",
            "degraded_reason": mainState.degradedReason ?? "",
            "config": AuleumConfig.lastLoadIssue == nil ? "ok" : "defaults",
            "config_issue": AuleumConfig.lastLoadIssue ?? "",
            "update_phase": updatePhaseName(updateState.phase),
            "update_latest": updateState.latestVersion ?? "",
            "update_auto_check": config.automaticUpdateChecksEnabled ? "on" : "off",
            "update_auto_install": config.automaticUpdateInstallsEnabled ? "on" : "off",
            "shield_up": mainState.shieldUp ? "yes" : "no",
            "clamshell": config.clamshellModeEnabled ? "on" : "off",
            "remote_mode": settings.remoteMode ? "on" : "off",
            "remote_mode_source": settings.remoteSource,
            "remote_compatibility": config.remoteCompatibilityEnabled ? "on" : "off",
            "remote_auto_detect": config.remoteAutoDetectEnabled ? "on" : "off",
            "remote_tools": settings.remoteTools,
            "remote_processes": "\(settings.remoteProcessCount)",
            "remote_hid_spi": HIDDeviceInspector.isSPIAvailable ? "ok" : "unavailable",
            "input_physical_blocked": "\(settings.inputCounters.physicalBlocked)",
            "input_remote_passed": "\(settings.inputCounters.remotePassed)",
            "input_virtual_passed": "\(settings.inputCounters.virtualPassed)",
            "input_virtual_blocked": "\(settings.inputCounters.virtualBlocked)",
            "input_denied_blocked": "\(settings.inputCounters.deniedBlocked)",
            "overall": "pending",
        ]
        let veilReady = ax
            && blackoutSupported
            && tapOK
            && gestureTapOK
            && hotkeyOK
            && sceneHotkeysOK
            && exitMethodOK
            && verify.ok
            && auditStatus.writeFailures == 0
            && AuleumConfig.lastLoadIssue == nil
            && !mainState.degraded
            && mainState.controlServer
            && (!mainState.veil || mainState.shieldUp)
        let checksOK = veilReady && screen
        var finalData = data
        finalData["veil_ready"] = veilReady ? "ok" : "failed"
        finalData["capture_ready"] = screen ? "ok" : "missing"
        finalData["overall"] = checksOK ? "ok" : "failed"
        if checksOK {
            lines.append("结论：全部关键项可用")
        } else if veilReady {
            lines.append("结论：核心防窥可用；录屏权限未授权（仅影响内置截图/录屏）")
        } else {
            lines.append("结论：存在缺失项，不能宣称可用")
        }
        return ControlResponse(
            ok: checksOK,
            message: lines.joined(separator: "\n"),
            data: finalData
        )
    }

    /// 只创建并立刻销毁一个 listen-only tap，用来判断事件拦截权限是否到位。
    /// 缺辅助功能权限时创建 tap 会弹出系统 TCC 同意框，自检不能触发它。
    func canCreateTap() -> Bool {
        guard Permissions.hasAccessibility() else { return false }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
            userInfo: nil
        ) else { return false }
        CFMachPortInvalidate(tap)
        return true
    }

    func canCreateGestureTap() -> Bool {
        guard Permissions.hasAccessibility() else { return false }
        var mask: CGEventMask = 0
        for rawValue in InputPolicy.gestureEventRawValues {
            mask |= (CGEventMask(1) << rawValue)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
            userInfo: nil
        ) else { return false }
        CFMachPortInvalidate(tap)
        return true
    }

    func signingIdentity() -> String {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: getpid()] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
              let code, let staticCode = try? staticCode(of: code) else {
            return "未知"
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return "未知" }
        let identifier = dict[kSecCodeInfoIdentifier as String] as? String ?? "?"
        let team = dict[kSecCodeInfoTeamIdentifier as String] as? String
        let certs = dict[kSecCodeInfoCertificates as String] as? [Any]
        let kind = certs == nil ? "ad-hoc" : (team.map { "Team \($0)" } ?? "自签名")
        return "\(identifier)（\(kind)）"
    }

    func staticCode(of code: SecCode) throws -> SecStaticCode {
        var staticCode: SecStaticCode?
        let status = SecCodeCopyStaticCode(code, [], &staticCode)
        guard status == errSecSuccess, let staticCode else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return staticCode
    }
}
