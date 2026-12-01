import Foundation

/// 单个场景的配置。场景只影响本次会话的起幕时长，不修改全局设置。
public struct AuleumSceneProfile: Codable, Equatable {
    public var protectionMinutes: Int

    private enum CodingKeys: String, CodingKey {
        case protectionMinutes
    }

    public init(protectionMinutes: Int) {
        self.protectionMinutes = min(1440, max(0, protectionMinutes))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 只读取当前字段；未知字段会被自动忽略。
        let minutes = (try? c.decodeIfPresent(
            Int.self,
            forKey: .protectionMinutes
        )) ?? 0
        self.init(protectionMinutes: minutes)
    }

    public func sanitized() -> AuleumSceneProfile {
        AuleumSceneProfile(protectionMinutes: protectionMinutes)
    }
}

/// 菜单栏里的一键保护预设。场景只决定本次会话的时长，
/// 不会改写用户保存的幕帘颜色或自动化设置。
public enum AuleumScene: String, CaseIterable, Codable, Hashable {
    case away
    case meeting
    case guest
    case focus

    public var title: String {
        switch self {
        case .away: return "离开"
        case .meeting: return "会议"
        case .guest: return "访客"
        case .focus: return "专注"
        }
    }

    public var detail: String {
        switch self {
        case .away: return "适合长时间离座，到点发起验证。"
        case .meeting: return "适合会议或投屏，保持纯色遮挡。"
        case .guest: return "适合短时间离开，到点发起验证。"
        case .focus: return "保持长时间遮挡，减少旁人干扰。"
        }
    }

    public var symbol: String {
        switch self {
        case .away: return "figure.walk"
        case .meeting: return "person.2.fill"
        case .guest: return "person.crop.circle"
        case .focus: return "scope"
        }
    }

    public var defaultProtectionMinutes: Int {
        switch self {
        case .away: return 120
        case .meeting: return 60
        case .guest: return 30
        case .focus: return 90
        }
    }

    /// 每个场景使用独立数字键，避免和主快捷键及系统常用快捷键冲突。
    public var defaultHotkey: SceneHotkey {
        let keyCode: Int64
        switch self {
        case .away: keyCode = 18 // 1
        case .meeting: keyCode = 19 // 2
        case .guest: keyCode = 20 // 3
        case .focus: keyCode = 21 // 4
        }
        return SceneHotkey(
            keyCode: keyCode,
            modifiers: HotkeyPolicy.modifiers
        )
    }

    public var defaultProfile: AuleumSceneProfile {
        AuleumSceneProfile(protectionMinutes: defaultProtectionMinutes)
    }

    public static func durationText(minutes: Int) -> String {
        let bounded = min(1440, max(0, minutes))
        if bounded == 0 { return "不限时" }
        if bounded % 60 == 0 { return "\(bounded / 60) 小时" }
        return "\(bounded) 分钟"
    }
}
