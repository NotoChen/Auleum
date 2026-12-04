import AppKit

/// 认证期间遮挡窗使用的窗口层级。
///
/// 实测系统 Touch ID 面板由 coreautha 以 1000（kCGScreenSaverWindowLevel）
/// 显示；Dock 是 20，菜单栏是 24，overlay/help/dragging 落在 102–500。
/// 把遮挡窗抬到 990、内嵌认证卡片放在 991，可盖住浮动面板/提示气泡，
/// 同时仍稳妥留在系统认证面板之下。
enum AuthWindowLevel {
    static let value = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 10)
    /// 认证卡片压在黑窗之上，但仍低于系统面板层级。
    static let card = NSWindow.Level(rawValue: value.rawValue + 1)
}
