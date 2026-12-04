import Darwin
import Foundation

/// 固定路径：全部落在 ~/Library/Application Support/Auleum 下。
public enum Paths {
    public static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Auleum", isDirectory: true)
    }

    public static var socketURL: URL {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["AULEUM_CONTROL_SOCKET"],
           override.hasPrefix("/") {
            return URL(fileURLWithPath: override)
        }
        let preferred = supportDir.appendingPathComponent("control.sock")
        // AF_UNIX 的 sun_path 只有 104 字节；用户名很长或主目录在外置卷时，
        // 优先回落到当前用户独享（0700）的 NSTemporaryDirectory，避免多用户 /tmp 占位冲突。
        if preferred.path.utf8.count < 100 {
            return preferred
        }
        let userTemp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("auleum.sock")
        if userTemp.path.utf8.count < 100 {
            return userTemp
        }
        return URL(fileURLWithPath: "/tmp/auleum-\(getuid()).sock")
    }
    public static var configURL: URL { supportDir.appendingPathComponent("config.json") }
    public static var auditURL: URL { supportDir.appendingPathComponent("audit.log") }
    public static var updatesDir: URL {
        supportDir.appendingPathComponent("updates", isDirectory: true)
    }
    public static var updateLogURL: URL {
        supportDir.appendingPathComponent("update.log")
    }

    @discardableResult
    public static func ensureSupportDir() -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: supportDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: supportDir.path
            )
            return true
        } catch {
            return false
        }
    }
}
