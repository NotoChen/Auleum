import CoreGraphics
import Foundation

/// 显示器输出层幕帘。
///
/// gamma table 作用在显示输出阶段，位于 framebuffer 之后。把 gamma 全置为同一
/// 纯色后，人眼看到的是整屏纯色，但任何读取 framebuffer 的截图/录屏仍然拿到真实桌面。
/// macOS 会在进程退出、显示器重配和唤醒时恢复 gamma；这里仍保存原表并主动恢复。
struct GammaTable: Equatable {
    var red: [CGGammaValue]
    var green: [CGGammaValue]
    var blue: [CGGammaValue]
    var count: UInt32
}

protocol GammaControlling {
    func read(_ displayID: CGDirectDisplayID) -> GammaTable?
    func setUniform(_ displayID: CGDirectDisplayID, sampleCount: UInt32, color: AuleumColor) -> Bool
    func set(_ table: GammaTable, for displayID: CGDirectDisplayID) -> Bool
    func isUniform(_ displayID: CGDirectDisplayID, color: AuleumColor) -> Bool
    func restoreAll()
}

final class SystemGamma: GammaControlling {
    /// 真实显示器常见 256/1024 个采样点。读取容量不能按 256 截断，
    /// 否则撤幕时会把原始色表按较低分辨率写回，留下可见色偏。
    private static let sampleCapacity = 4096
    /// 8-bit LUT 的最小步长约 1/255 ≈ 0.00392；留一点余量避免非纯黑幕帘色误判，
    /// 同时仍然远小于正常色表的斜率差异。
    static let uniformTolerance: CGGammaValue = 0.006

    private let lock = NSLock()
    private var readRed = [CGGammaValue](repeating: 0, count: sampleCapacity)
    private var readGreen = [CGGammaValue](repeating: 0, count: sampleCapacity)
    private var readBlue = [CGGammaValue](repeating: 0, count: sampleCapacity)

    func read(_ displayID: CGDirectDisplayID) -> GammaTable? {
        lock.lock()
        defer { lock.unlock() }
        var count: UInt32 = 0
        let result = CGGetDisplayTransferByTable(
            displayID,
            UInt32(Self.sampleCapacity),
            &readRed,
            &readGreen,
            &readBlue,
            &count
        )
        guard result == .success, count > 0, count <= UInt32(Self.sampleCapacity) else { return nil }
        let n = Int(count)
        return GammaTable(
            red: Array(readRed.prefix(n)),
            green: Array(readGreen.prefix(n)),
            blue: Array(readBlue.prefix(n)),
            count: count
        )
    }

    func setUniform(_ displayID: CGDirectDisplayID, sampleCount: UInt32, color: AuleumColor) -> Bool {
        guard sampleCount > 0, sampleCount <= UInt32(Self.sampleCapacity) else { return false }
        let red = [CGGammaValue](repeating: CGGammaValue(color.red), count: Int(sampleCount))
        let green = [CGGammaValue](repeating: CGGammaValue(color.green), count: Int(sampleCount))
        let blue = [CGGammaValue](repeating: CGGammaValue(color.blue), count: Int(sampleCount))
        return CGSetDisplayTransferByTable(
            displayID,
            sampleCount,
            red,
            green,
            blue
        ) == .success
    }

    func set(_ table: GammaTable, for displayID: CGDirectDisplayID) -> Bool {
        guard table.count > 0 else { return false }
        return CGSetDisplayTransferByTable(
            displayID,
            table.count,
            table.red,
            table.green,
            table.blue
        ) == .success
    }

    func isUniform(_ displayID: CGDirectDisplayID, color: AuleumColor) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var count: UInt32 = 0
        let result = CGGetDisplayTransferByTable(
            displayID,
            UInt32(Self.sampleCapacity),
            &readRed,
            &readGreen,
            &readBlue,
            &count
        )
        guard result == .success, count > 0, count <= UInt32(Self.sampleCapacity) else { return false }
        let n = Int(count)
        let r = CGGammaValue(color.red)
        let g = CGGammaValue(color.green)
        let b = CGGammaValue(color.blue)
        let tolerance = Self.uniformTolerance
        for i in 0..<n {
            if abs(readRed[i] - r) > tolerance
                || abs(readGreen[i] - g) > tolerance
                || abs(readBlue[i] - b) > tolerance {
                return false
            }
        }
        return true
    }

    func restoreAll() {
        CGDisplayRestoreColorSyncSettings()
    }
}

/// 按 displayID 维护 gamma 黑幕，并保存原始 gamma 供认证/撤幕时恢复。
final class DisplayBlackout {
    private let gamma: GammaControlling
    private var savedTables: [CGDirectDisplayID: GammaTable] = [:]
    private(set) var blackedDisplayIDs: Set<CGDirectDisplayID> = []
    private(set) var activeColor: AuleumColor = .black

    init(gamma: GammaControlling = SystemGamma()) {
        self.gamma = gamma
    }

    var isActive: Bool {
        !blackedDisplayIDs.isEmpty
    }

    /// 对指定显示器应用输出层纯色；不再存在的显示器会恢复原 gamma。
    @discardableResult
    func apply(to displayIDs: [CGDirectDisplayID], color: AuleumColor = .black) -> Bool {
        activeColor = color
        let targets = Set(displayIDs)
        for displayID in blackedDisplayIDs.subtracting(targets) {
            restore(displayID)
        }

        for displayID in targets {
            if blackedDisplayIDs.contains(displayID) {
                guard gamma.isUniform(displayID, color: color) else {
                    // 系统在唤醒/重配显示器时可能重置 gamma；颜色变化也走这里，
                    // 用原始采样点数重涂，期间不恢复原表，避免短暂露出桌面。
                    let count = savedTables[displayID]?.count ?? 0
                    _ = gamma.setUniform(displayID, sampleCount: count, color: color)
                    if !gamma.isUniform(displayID, color: color) {
                        if let original = savedTables.removeValue(forKey: displayID) {
                            _ = gamma.set(original, for: displayID)
                        }
                        blackedDisplayIDs.remove(displayID)
                    }
                    continue
                }
                continue
            }

            guard let original = gamma.read(displayID) else { continue }
            savedTables[displayID] = original
            guard gamma.setUniform(displayID, sampleCount: original.count, color: color),
                  gamma.isUniform(displayID, color: color) else {
                _ = gamma.set(original, for: displayID)
                savedTables.removeValue(forKey: displayID)
                continue
            }
            blackedDisplayIDs.insert(displayID)
        }
        return isActive
    }

    /// macOS 在唤醒/显示器重配后会重置 gamma，定时检查并按需重涂。
    /// 某块屏无法维持统一色表时从 `blackedDisplayIDs` 移除，让上层能准确识别缺失屏幕。
    @discardableResult
    func refresh() -> Bool {
        var allBlack = true
        for displayID in Array(blackedDisplayIDs) where !gamma.isUniform(displayID, color: activeColor) {
            let count = savedTables[displayID]?.count ?? 0
            _ = gamma.setUniform(displayID, sampleCount: count, color: activeColor)
            if !gamma.isUniform(displayID, color: activeColor) {
                blackedDisplayIDs.remove(displayID)
                allBlack = false
            }
        }
        return allBlack
    }

    /// 不把屏幕变黑，只做一次“读原表并用同一张表写回”的能力探测。
    /// 用于 doctor 判断当前显示器是否支持输出层黑幕；探测后归还 ColorSync 控制权。
    static func supportsBlackout(_ displayID: CGDirectDisplayID) -> Bool {
        let gamma = SystemGamma()
        guard let table = gamma.read(displayID) else { return false }
        let ok = gamma.set(table, for: displayID)
        if ok {
            gamma.restoreAll()
        }
        return ok
    }

    func restoreAll() {
        let hadBlackout = !blackedDisplayIDs.isEmpty || !savedTables.isEmpty
        for displayID in Array(blackedDisplayIDs) {
            restore(displayID)
        }
        savedTables.removeAll()
        blackedDisplayIDs.removeAll()
        activeColor = .black
        if hadBlackout {
            // 归还 ColorSync 控制权，避免 Night Shift / True Tone 在长驻进程下一直停住。
            gamma.restoreAll()
        }
    }

    private func restore(_ displayID: CGDirectDisplayID) {
        if let original = savedTables.removeValue(forKey: displayID) {
            if !gamma.set(original, for: displayID) {
                // 单屏写回失败（通常是显示器已经断开）时不能再调用全局
                // CGDisplayRestoreColorSyncSettings：那会把其他仍在遮挡的
                // 屏幕一起恢复，直接把桌面露出来。
                restoredFailureCount += 1
            }
        }
        blackedDisplayIDs.remove(displayID)
    }

    private(set) var restoredFailureCount = 0
}
