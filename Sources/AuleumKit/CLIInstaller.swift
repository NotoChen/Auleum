import Foundation

/// 将应用包内的 `auleumctl` 符号链接到用户 `PATH` 目录（优先 `/opt/homebrew/bin`，其次 `/usr/local/bin`）。
public enum CLIInstaller {
    public struct Status: Equatable, Sendable {
        public let bundledPath: String?
        public let installedPath: String?
        public let preferredTargetPath: String
        public let conflictPath: String?

        public var isInstalled: Bool { installedPath != nil }

        public init(
            bundledPath: String?,
            installedPath: String?,
            preferredTargetPath: String,
            conflictPath: String?
        ) {
            self.bundledPath = bundledPath
            self.installedPath = installedPath
            self.preferredTargetPath = preferredTargetPath
            self.conflictPath = conflictPath
        }
    }

    public enum InstallError: LocalizedError, Equatable, Sendable {
        case bundledCLINotFound
        case conflictExists(String)
        case permissionDenied(String)
        case operationFailed(String)

        public var errorDescription: String? {
            switch self {
            case .bundledCLINotFound:
                return "未在当前应用包内找到 auleumctl 可执行文件"
            case .conflictExists(let path):
                return "\(path) 已存在且不是指向幕帘 CLI 的符号链接，请先手动处理"
            case .permissionDenied(let message):
                return message
            case .operationFailed(let message):
                return message
            }
        }
    }

    public static let defaultCandidateDirectories = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
    ]

    public static func defaultBundledCLIPath(
        bundleURL: URL = Bundle.main.bundleURL,
        executablePath: String? = CommandLine.arguments.first
    ) -> String? {
        let fm = FileManager.default
        let bundleCandidate = bundleURL
            .appendingPathComponent("Contents/MacOS/auleumctl")
            .path
        if fm.isExecutableFile(atPath: bundleCandidate) {
            return URL(fileURLWithPath: bundleCandidate).standardizedFileURL.path
        }
        if let executablePath, !executablePath.isEmpty {
            let sibling = URL(fileURLWithPath: executablePath)
                .resolvingSymlinksInPath()
                .deletingLastPathComponent()
                .appendingPathComponent("auleumctl")
                .path
            if fm.isExecutableFile(atPath: sibling) {
                return URL(fileURLWithPath: sibling).standardizedFileURL.path
            }
        }
        return nil
    }

    public static func status(
        bundledCLI: String? = defaultBundledCLIPath(),
        candidateDirectories: [String] = defaultCandidateDirectories,
        fileManager: FileManager = .default
    ) -> Status {
        let normalizedBundled = bundledCLI.map {
            URL(fileURLWithPath: $0).standardizedFileURL.path
        }
        let dirs = candidateDirectories.isEmpty ? defaultCandidateDirectories : candidateDirectories

        var installedPath: String?
        var conflictPath: String?

        for dir in dirs {
            let linkPath = URL(fileURLWithPath: dir)
                .appendingPathComponent("auleumctl")
                .path
            guard let entry = inspect(path: linkPath, fileManager: fileManager) else {
                continue
            }
            switch entry {
            case .matchingAuleumCLI(let destination):
                if let normalizedBundled {
                    if destination == normalizedBundled {
                        installedPath = linkPath
                    } else if installedPath == nil {
                        installedPath = linkPath
                    }
                } else {
                    installedPath = linkPath
                }
            case .other:
                if conflictPath == nil {
                    conflictPath = linkPath
                }
            }
        }

        let preferredDir = dirs.first(where: { isDirectory($0, fileManager: fileManager) && fileManager.isWritableFile(atPath: $0) })
            ?? dirs.first(where: { isDirectory($0, fileManager: fileManager) })
            ?? dirs[0]
        let preferredTargetPath = installedPath
            ?? URL(fileURLWithPath: preferredDir).appendingPathComponent("auleumctl").path

        return Status(
            bundledPath: normalizedBundled,
            installedPath: installedPath,
            preferredTargetPath: preferredTargetPath,
            conflictPath: installedPath == nil ? conflictPath : nil
        )
    }

    public static func install(
        bundledCLI: String? = defaultBundledCLIPath(),
        targetPath: String? = nil,
        candidateDirectories: [String] = defaultCandidateDirectories,
        allowAdminPrompt: Bool = true,
        fileManager: FileManager = .default
    ) -> Result<String, InstallError> {
        guard let source = bundledCLI.map({ URL(fileURLWithPath: $0).standardizedFileURL.path }),
              fileManager.isExecutableFile(atPath: source) else {
            return .failure(.bundledCLINotFound)
        }

        let current = status(
            bundledCLI: source,
            candidateDirectories: candidateDirectories,
            fileManager: fileManager
        )
        let target = targetPath ?? current.preferredTargetPath

        if let existing = inspect(path: target, fileManager: fileManager) {
            if case .other = existing {
                return .failure(.conflictExists(target))
            }
        }

        let parentDir = URL(fileURLWithPath: target).deletingLastPathComponent().path
        if isDirectory(parentDir, fileManager: fileManager) && fileManager.isWritableFile(atPath: parentDir) {
            do {
                if inspect(path: target, fileManager: fileManager) != nil {
                    try fileManager.removeItem(atPath: target)
                }
                try fileManager.createSymbolicLink(atPath: target, withDestinationPath: source)
                return .success(target)
            } catch {
                return .failure(.operationFailed(error.localizedDescription))
            }
        }

        guard allowAdminPrompt else {
            return .failure(.permissionDenied("目标目录 \(parentDir) 没有写入权限"))
        }

        let shellCmd = "mkdir -p \(shellQuote(parentDir)) && ln -sfn \(shellQuote(source)) \(shellQuote(target))"
        return runElevatedShell(shellCmd).map { target }
    }

    public static func uninstall(
        targetPath: String? = nil,
        candidateDirectories: [String] = defaultCandidateDirectories,
        allowAdminPrompt: Bool = true,
        fileManager: FileManager = .default
    ) -> Result<String, InstallError> {
        let target: String
        if let targetPath {
            target = targetPath
        } else if let installed = status(
            candidateDirectories: candidateDirectories,
            fileManager: fileManager
        ).installedPath {
            target = installed
        } else {
            return .failure(.operationFailed("未检测到已安装的 auleumctl 符号链接"))
        }

        guard let existing = inspect(path: target, fileManager: fileManager) else {
            return .success(target)
        }
        guard case .matchingAuleumCLI = existing else {
            return .failure(.conflictExists(target))
        }

        let parentDir = URL(fileURLWithPath: target).deletingLastPathComponent().path
        if fileManager.isWritableFile(atPath: parentDir) {
            do {
                try fileManager.removeItem(atPath: target)
                return .success(target)
            } catch {
                return .failure(.operationFailed(error.localizedDescription))
            }
        }

        guard allowAdminPrompt else {
            return .failure(.permissionDenied("目标目录 \(parentDir) 没有写入权限"))
        }

        let shellCmd = "rm -f \(shellQuote(target))"
        return runElevatedShell(shellCmd).map { target }
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private enum EntryKind {
        case matchingAuleumCLI(String)
        case other
    }

    private static func inspect(path: String, fileManager: FileManager) -> EntryKind? {
        guard let attrs = try? fileManager.attributesOfItem(atPath: path) else {
            return nil
        }
        guard let type = attrs[.type] as? FileAttributeType, type == .typeSymbolicLink else {
            return .other
        }
        guard let destination = try? fileManager.destinationOfSymbolicLink(atPath: path) else {
            return .other
        }
        let resolved: String
        if destination.hasPrefix("/") {
            resolved = URL(fileURLWithPath: destination).standardizedFileURL.path
        } else {
            let base = URL(fileURLWithPath: path).deletingLastPathComponent()
            resolved = base.appendingPathComponent(destination).standardizedFileURL.path
        }
        if URL(fileURLWithPath: resolved).lastPathComponent == "auleumctl" {
            return .matchingAuleumCLI(resolved)
        }
        return .other
    }

    private static func isDirectory(_ path: String, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func runElevatedShell(_ command: String) -> Result<Void, InstallError> {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return .failure(.operationFailed(error.localizedDescription))
        }

        if process.terminationStatus == 0 {
            return .success(())
        }
        let errText = String(
            data: errPipe.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if errText.contains("-128") || errText.localizedCaseInsensitiveContains("cancel") {
            return .failure(.permissionDenied("已取消管理员授权"))
        }
        return .failure(.operationFailed(errText.isEmpty ? "管理员权限操作失败" : errText))
    }
}
