import Foundation

/// 开机自启用 LaunchAgent。
/// 写成 gui/<uid> 域的 LaunchAgent，KeepAlive 顺带当崩溃看门狗。
public enum LaunchAgent {
    public static let label = "io.github.notochen.auleum"

    public static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// 当前进程是否就是 launchd 托管的那个 job。
    /// 这种情况下 `bootout` 会直接终止自己，install/uninstall 必须绕开。
    public static var isManagedByLaunchd: Bool {
        ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label
    }

    public struct Status {
        public let installed: Bool
        public let loaded: Bool
        public let executablePath: String?
    }

    /// 快速检查是否已写入 LaunchAgent plist，不派生 launchctl 子进程（适合 UI 初始化）。
    public static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    public static func status() -> Status {
        Status(installed: isInstalled,
               loaded: isLoaded(),
               executablePath: installedExecutable())
    }

    private static func isLoaded() -> Bool {
        runLaunchctl(["print", "gui/\(getuid())/\(label)"]) == nil
    }

    /// bootstrap/bootout 是异步的，读状态前给它一点时间收敛。
    private static func waitLoaded(_ want: Bool, timeout: TimeInterval = 1.5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isLoaded() == want { return true }
            usleep(100_000)
        }
        return isLoaded() == want
    }

    /// 安装/更新并立即加载。executable 默认取当前可执行文件。
    @discardableResult
    public static func install(executable: String = CommandLine.arguments[0]) -> String? {
        guard Paths.ensureSupportDir() else {
            return "无法创建 \(Paths.supportDir.path)"
        }
        let dir = plistURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "Label": label,
            "AssociatedBundleIdentifiers": [label],
            "ProgramArguments": [executable],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ProcessType": "Interactive",
            // launchd 在 job 退出时会清掉同进程组里的子进程。更新脚本必须
            // 活过 auleumd 退出，否则安装会被打断在"旧包已移走"的半途。
            "AbandonProcessGroup": true,
            "StandardOutPath": Paths.supportDir.appendingPathComponent("launchd.out.log").path,
            "StandardErrorPath": Paths.supportDir.appendingPathComponent("launchd.err.log").path,
        ]
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
        } catch {
            return "写入 \(plistURL.path) 失败：\(error)"
        }

        // 当前进程就是被 launchd 托管时绝不能 bootout：那会立刻 SIGTERM 自己，
        // 让设置页的保存流程死在中途。新定义已写入 plist，下次 job 重新加载时生效。
        if isManagedByLaunchd, isLoaded() {
            return nil
        }

        // 先卸载旧定义，避免 bootstrap 报 already bootstrapped。
        // bootstrap/bootout 是异步的，bootstrap 前要等旧 job 真正消失。
        _ = runLaunchctl(["bootout", "gui/\(getuid())/\(label)"])
        if !waitLoaded(false) {
            return "旧的 LaunchAgent 未能卸载，稍后重试"
        }
        if let error = runLaunchctl(["bootstrap", "gui/\(getuid())", plistURL.path]) {
            return "launchctl bootstrap 失败：\(error)"
        }
        if !waitLoaded(true) {
            return "LaunchAgent 已提交，但 launchd 尚未确认加载"
        }
        return nil
    }

    @discardableResult
    public static func uninstall() -> String? {
        // 先删 plist：即使后面 bootout 失败，下次登录也不会再自启。
        do {
            if FileManager.default.fileExists(atPath: plistURL.path) {
                try FileManager.default.removeItem(at: plistURL)
            }
        } catch {
            return "删除 \(plistURL.path) 失败：\(error)"
        }
        // 当前进程就是 launchd job 时，bootout 会终止自己并且可能卡住
        // 调用线程。这里只移除自启定义，由调用方走正常的退出流程。
        guard !isManagedByLaunchd else { return nil }
        _ = runLaunchctl(["bootout", "gui/\(getuid())/\(label)"])
        _ = waitLoaded(false)
        return nil
    }

    private static func installedExecutable() -> String? {
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let args = plist["ProgramArguments"] as? [String] else { return nil }
        return args.first
    }

    /// 执行 launchctl，成功返回 nil，失败返回错误输出。
    /// 执行 launchctl，成功返回 nil，失败返回错误输出；带超时防止永久挂起。
    private static func runLaunchctl(_ args: [String], timeout: TimeInterval = 10) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let exitDone = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exitDone.signal() }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            return "\(error)"
        }
        let outputLock = NSLock()
        var outputData = Data()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            outputLock.lock()
            outputData = data
            outputLock.unlock()
            readGroup.leave()
        }
        if exitDone.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = exitDone.wait(timeout: .now() + 1)
            return "launchctl \(args.first ?? "") 超时"
        }
        _ = readGroup.wait(timeout: .now() + 2)
        guard process.terminationStatus == 0 else {
            outputLock.lock()
            let data = outputData
            outputLock.unlock()
            let output = String(data: data, encoding: .utf8) ?? ""
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "exit \(process.terminationStatus)" : trimmed
        }
        return nil
    }
}
