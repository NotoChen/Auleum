import AppKit
import AuleumKit

extension AppDelegate {
    func updateStateChanged(_ state: UpdateState) {
        updateStatusItem()
        statusPopover?.refreshIfShown()
        settingsWindow?.applyUpdateState(state)
    }

    func checkForUpdates() {
        updates.check(manual: true)
    }

    func installAvailableUpdate() {
        updates.installAvailable(manual: true)
    }

    func maybeInstallUpdateAfterIdle() {
        // 退出过程中（包括更新脚本已经接管后）不能再发起新的安装。
        guard !didTeardown else { return }
        // 可能从控制面或采集回调线程调用；UpdateController 的状态只在
        // 主线程读写，安装动作也必须在主线程发起。
        onMain {
            self.updates?.installIfIdle()
        }
    }

    func openUpdateReleasePage() {
        updates.openReleasePage()
    }
}
