import CoreGraphics
import Foundation

/// 多屏按屏选择策略（纯 gamma，不涉及覆盖窗）。
/// 默认遮挡全部在线屏幕；排除列表仅跳过对应 UUID 的显示器。
/// 若所有在线屏都被排除（例如外接屏拔掉后只剩被排除的笔记本屏），
/// 兜底回退到全部在线屏，绝不静默“空起幕”。
public enum DisplaySelectionPolicy {
    public struct Selection: Equatable, Sendable {
        public let targetDisplayIDs: [CGDirectDisplayID]
        public let excludedDisplayIDs: [CGDirectDisplayID]
        public let fellBackToAll: Bool
    }

    public static func select(
        screens: [ScreenSnapshot],
        excludedUUIDs: Set<String>,
        overrideDisplayID: CGDirectDisplayID? = nil
    ) -> Selection {
        guard !screens.isEmpty else {
            return Selection(targetDisplayIDs: [], excludedDisplayIDs: [], fellBackToAll: false)
        }
        if let overrideDisplayID {
            let matched = screens.filter { $0.displayID == overrideDisplayID }.map(\.displayID)
            return Selection(targetDisplayIDs: matched, excludedDisplayIDs: [], fellBackToAll: false)
        }
        guard !excludedUUIDs.isEmpty else {
            return Selection(
                targetDisplayIDs: screens.map(\.displayID),
                excludedDisplayIDs: [],
                fellBackToAll: false
            )
        }
        var targets: [CGDirectDisplayID] = []
        var excluded: [CGDirectDisplayID] = []
        for screen in screens {
            if !screen.uuid.isEmpty, excludedUUIDs.contains(screen.uuid) {
                excluded.append(screen.displayID)
            } else {
                targets.append(screen.displayID)
            }
        }
        if targets.isEmpty {
            return Selection(
                targetDisplayIDs: screens.map(\.displayID),
                excludedDisplayIDs: [],
                fellBackToAll: true
            )
        }
        return Selection(
            targetDisplayIDs: targets,
            excludedDisplayIDs: excluded,
            fellBackToAll: false
        )
    }
}
