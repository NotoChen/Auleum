import AppKit
import ApplicationServices
import CoreGraphics

/// 两项系统权限的检测与引导跳转。
/// - 辅助功能：主程序 `auleumd` 建 CGEventTap 用（勾上即刻热生效，无需重启）
/// - 屏幕录制：独立按需助手 `AuleumCapture.app`（幕帘录屏）做 SCK 截图/录屏用，
///   授权时助手未运行，不触发主程序「退出并重新打开」。
public enum Permissions {
    public static func hasAccessibility() -> Bool {
        AXIsProcessTrusted()
    }

    public static func hasScreenRecording() -> Bool {
        CaptureHelperClient.shared.hasScreenRecordingPermission()
    }

    /// 实时同步探测录屏权限（仅在后台控制面线程调用）。
    public static func hasScreenRecordingLive() -> Bool {
        CaptureHelperClient.shared.checkScreenRecordingPermissionLive()
    }

    /// 异步刷新录屏权限状态，不阻塞主线程 UI。
    public static func refreshScreenRecordingAsync(
        force: Bool = true,
        completion: ((Bool) -> Void)? = nil
    ) {
        CaptureHelperClient.shared.refreshScreenRecordingPermissionAsync(
            force: force,
            completion: completion
        )
    }

    /// 触发录屏助手注册系统设置条目后立即退出，避免主程序或助手常驻导致重启弹窗。
    public static func requestScreenRecordingAccess(completion: ((Bool) -> Void)? = nil) {
        CaptureHelperClient.shared.requestScreenRecordingAccess(completion: completion)
    }

    public static var usesCaptureHelper: Bool {
        CaptureHelperClient.shared.usesHelperApp
    }

    /// 录屏权限实际归属的应用包路径（优先独立助手 `AuleumCapture.app`）。
    public static var screenRecordingTargetURL: URL {
        CaptureHelperClient.helperAppURL ?? Bundle.main.bundleURL
    }

    /// 录屏权限归属应用的友好显示名。
    public static var screenRecordingTargetDisplayName: String {
        AuleumBrand.displayName
    }

    public static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    public static func openScreenRecordingSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    private static func open(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}
