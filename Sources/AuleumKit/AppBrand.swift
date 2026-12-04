import Foundation

/// 应用对外展示名称（系统与界面层本地化为「幕帘」，底层 bundle/CLI/配置路径保持 `Auleum`）。
public enum AuleumBrand {
    public static let defaultDisplayName = "幕帘"

    public static var displayName: String {
        if let localized = Bundle.main.localizedInfoDictionary?["CFBundleDisplayName"] as? String,
           !localized.isEmpty {
            return localized
        }
        if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
           !name.isEmpty {
            return name
        }
        return defaultDisplayName
    }
}
