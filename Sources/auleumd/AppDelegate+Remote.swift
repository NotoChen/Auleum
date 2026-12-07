import AppKit
import AuleumKit
import Foundation

extension AppDelegate {
    // MARK: - 远程兼容模式

    var remoteEvaluation: RemoteActivityPolicy.Evaluation {
        RemoteActivityPolicy.evaluate(
            compatibilityEnabled: config.remoteCompatibilityEnabled,
            autoDetectEnabled: config.remoteAutoDetectEnabled,
            activateOnInputOnly: config.remoteActivateOnInputOnly,
            manualOverride: remoteModeOverride,
            hasRemoteProcess: !remoteRegistry.snapshot().remotePIDs.isEmpty,
            lastRemoteActivityAt: lastRemoteActivityAt,
            now: ProcessInfo.processInfo.systemUptime
        )
    }

    /// 远程兼容只在配置开启时生效；手动开关优先于自动识别。
    var desiredRemoteMode: Bool {
        remoteEvaluation.effectiveRemoteMode
    }

    /// disabled / manual-on / manual-off / auto / auto-active / auto-standby / auto-idle / auto-off。
    var remoteModeSource: String {
        remoteEvaluation.source
    }

    var remoteToolsSummary: String {
        let names = remoteRegistry.snapshot().toolNames
        return names.isEmpty ? "无" : names
    }

    /// 仅在启用远程兼容且开启自动识别时扫描后台进程表，关闭时停扫省电。
    func syncRemoteRegistryState() {
        if config.remoteCompatibilityEnabled && config.remoteAutoDetectEnabled {
            remoteRegistry.start()
        } else {
            remoteRegistry.stop()
        }
    }

    /// 收到来自远控进程或虚拟 HID 的实际输入时刷新活跃租约，立即开启兼容并在空闲后回落。
    func recordRemoteActivity() {
        lastRemoteActivityAt = ProcessInfo.processInfo.systemUptime
        refreshRemoteMode()
    }

    func scheduleRemoteIdleFallback() {
        remoteIdleTimer?.invalidate()
        remoteIdleTimer = nil
        guard config.remoteCompatibilityEnabled,
              config.remoteAutoDetectEnabled,
              config.remoteActivateOnInputOnly,
              remoteModeOverride == nil,
              effectiveRemoteMode else {
            return
        }
        let timer = Timer(
            timeInterval: RemoteActivityPolicy.defaultIdleTimeout + 2,
            repeats: false
        ) { [weak self] _ in
            self?.refreshRemoteMode()
        }
        RunLoop.main.add(timer, forMode: .common)
        remoteIdleTimer = timer
    }

    func refreshRemoteMode() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.refreshRemoteMode()
            }
            return
        }
        let evaluation = remoteEvaluation
        let previous = effectiveRemoteMode
        effectiveRemoteMode = evaluation.effectiveRemoteMode
        inputGuard?.remoteStandby = evaluation.standby
        inputGuard?.remoteMode = effectiveRemoteMode
        shield?.remoteMode = effectiveRemoteMode
        shield?.applyCursorVisibility()
        if !effectiveRemoteMode {
            remoteIdleTimer?.invalidate()
            remoteIdleTimer = nil
        } else if evaluation.source == "auto-active" {
            scheduleRemoteIdleFallback()
        }
        updateStatusItem()
        guard previous != effectiveRemoteMode else { return }
        audit?.write("remote_mode_changed", [
            "enabled": effectiveRemoteMode,
            "source": evaluation.source,
            "tools": remoteToolsSummary,
        ])
        if effectiveRemoteMode {
            relinquishFocusForRemoteMode()
        }
    }

    /// 远控模式下把键盘焦点还给下层应用。幕帘窗口不接收键盘，如果幕帘
    /// 仍是活动应用（例如刚从状态面板起幕），远控端的按键会全部落在幕帘
    /// 上，看起来像键盘失灵。异步执行，等面板收起、窗口层级稳定后再让出。
    func relinquishFocusForRemoteMode() {
        // 认证期间不要抢走系统验证面板的焦点。
        guard effectiveRemoteMode, state == .active else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.effectiveRemoteMode,
                  self.state == .active else { return }
            NSApp.deactivate()
        }
    }

    func toggleRemoteModeOverride() {
        let next = !effectiveRemoteMode
        remoteModeOverride = next
        refreshRemoteMode()
        audit?.write("remote_mode_override", [
            "enabled": next,
            "source": remoteModeSource,
        ])
    }

    func remoteStatusData() -> [String: String] {
        let snapshot = remoteRegistry.snapshot()
        let evaluation = remoteEvaluation
        return [
            "remote_mode": effectiveRemoteMode ? "on" : "off",
            "remote_mode_source": evaluation.source,
            "remote_standby": evaluation.standby ? "yes" : "no",
            "remote_compatibility": config.remoteCompatibilityEnabled ? "on" : "off",
            "remote_auto_detect": config.remoteAutoDetectEnabled ? "on" : "off",
            "remote_activate_on_input_only": config.remoteActivateOnInputOnly ? "on" : "off",
            "remote_tools": snapshot.tools.map(\.rawValue).sorted()
                .joined(separator: ","),
            "remote_tool_names": snapshot.toolNames,
            "remote_processes": "\(snapshot.remotePIDs.count)",
            "remote_denied_processes": "\(snapshot.deniedPIDs.count)",
            "remote_hid_spi": HIDDeviceInspector.isSPIAvailable
                ? "available"
                : "unavailable",
        ]
    }
}
