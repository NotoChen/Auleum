import Foundation

/// 按远控活跃状态计算远程兼容模式，解决后台常驻服务（如 UU/向日葵/屏幕共享）
/// 在无人远控时常年压制本机手势拦截、光标隐藏和空闲自动起幕的问题。
public enum RemoteActivityPolicy {
    /// 远控输入停止超过该时长后自动回落到严格模式（默认 5 分钟）。
    public static let defaultIdleTimeout: TimeInterval = 300

    public struct Evaluation: Equatable, Sendable {
        public let effectiveRemoteMode: Bool
        /// 是否处于“已检测到远控工具、随时响应第一帧远控输入”的待命态。
        public let standby: Bool
        /// disabled / manual-on / manual-off / auto / auto-active / auto-standby / auto-idle / auto-off
        public let source: String
    }

    public static func evaluate(
        compatibilityEnabled: Bool,
        autoDetectEnabled: Bool,
        activateOnInputOnly: Bool,
        manualOverride: Bool?,
        hasRemoteProcess: Bool,
        lastRemoteActivityAt: TimeInterval?,
        now: TimeInterval,
        idleTimeout: TimeInterval = defaultIdleTimeout
    ) -> Evaluation {
        guard compatibilityEnabled else {
            return Evaluation(effectiveRemoteMode: false, standby: false, source: "disabled")
        }
        if let manualOverride {
            return Evaluation(
                effectiveRemoteMode: manualOverride,
                standby: false,
                source: manualOverride ? "manual-on" : "manual-off"
            )
        }
        guard autoDetectEnabled else {
            return Evaluation(effectiveRemoteMode: false, standby: false, source: "auto-off")
        }
        guard hasRemoteProcess else {
            return Evaluation(effectiveRemoteMode: false, standby: false, source: "auto-idle")
        }
        guard activateOnInputOnly else {
            return Evaluation(effectiveRemoteMode: true, standby: true, source: "auto")
        }
        if let lastRemoteActivityAt {
            let elapsed = now - lastRemoteActivityAt
            if elapsed >= 0, elapsed <= max(1, idleTimeout) {
                return Evaluation(effectiveRemoteMode: true, standby: true, source: "auto-active")
            }
        }
        return Evaluation(effectiveRemoteMode: false, standby: true, source: "auto-standby")
    }
}
