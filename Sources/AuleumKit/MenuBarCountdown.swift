import Foundation

/// 定时保护期间菜单栏图标旁的精简倒计时文案策略。
public enum MenuBarCountdown {
    /// 待命、未开启显示或无限时不返回文案（菜单栏保持纯图标极简态）。
    public static func label(
        veilOn: Bool,
        enabled: Bool,
        remainingSeconds: Int
    ) -> String? {
        guard veilOn, enabled, remainingSeconds > 0 else {
            return nil
        }
        if remainingSeconds < 60 {
            return "<1m"
        }
        let totalMinutes = (remainingSeconds + 59) / 60
        if totalMinutes >= 60 {
            let hours = totalMinutes / 60
            let mins = totalMinutes % 60
            return mins == 0 ? "\(hours)h" : "\(hours)h\(mins)m"
        }
        return "\(totalMinutes)m"
    }
}
