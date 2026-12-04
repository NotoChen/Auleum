import AppKit
import AuleumKit

extension AppDelegate {
    @objc func screensChanged() {
        sentinel?.refreshDisplays()
        guard veilOn, !sessionInactive, !systemAsleep else { return }
        let screens = ScreenInventory.current()
        guard !screens.isEmpty else {
            handleShieldFailure("所有显示器已断开")
            return
        }
        let targets = screens.map(\.displayID)
        let ok = shield.isUp
            ? shield.reconfigure(displayIDs: targets)
            : shield.raise(displayIDs: targets)
        guard ok else {
            if state.isOn {
                handleShieldFailure(
                    shield.lastError ?? "显示器变化后无法恢复输出层黑幕"
                )
            }
            return
        }

        if state == .authenticating {
            if shield.isUp, !shield.demoteForAuth() {
                // 降层失败不能在幕帘后面留半个认证界面：取消验证，
                // 交给 restoreLevel 的固有失败路径继续降级重试。
                audit.write("auth_aborted", [
                    "reason": "cover_unavailable_after_display_change",
                ])
                cancelAuthentication()
            } else {
                if authMethod == .password {
                    shield.revealCursorForAuth()
                }
                // 卡片以当前主屏为中心；显示器变化后重新摆一次。
                authCard?.show()
            }
        }
        coverRecoveryItem?.cancel()
        coverRecoveryItem = nil
        coverRecoveryAttempts = 0
        refreshVeilHealth()
    }
}
