import CryptoKit
import Darwin
import Foundation

public struct StagedUpdate: Sendable {
    public let release: UpdateRelease
    public let appURL: URL
    public let archiveURL: URL
    public let stagingDirectory: URL
    public let logURL: URL
}

/// 下载、校验并安装 GitHub Release 里的 Auleum.app。
///
/// 安全边界：只信任 HTTPS 下载到的 SHA-256 校验文件，并在替换前再校验
/// app bundle id、版本和代码签名完整性。ad-hoc 签名不能证明发布者身份，
/// 所以 SHA-256 仍是从 GitHub Release 到本地安装之间的信任锚点。
public enum UpdateInstaller {
    private static let maxArchiveBytes = 512 * 1024 * 1024
    private static let maxChecksumBytes = 256 * 1024

    public static func downloadAndStage(
        _ release: UpdateRelease,
        session: URLSession = UpdateChecker.sharedSession
    ) async throws -> StagedUpdate {
        guard ReleaseURLPolicy.isSafeFileName(release.assetName),
              ReleaseURLPolicy.isTrusted(release.assetURL),
              ReleaseURLPolicy.isTrusted(release.checksumURL) else {
            throw UpdateError.untrustedURL(release.assetURL.absoluteString)
        }
        guard Paths.ensureSupportDir() else {
            throw UpdateError.notWritable(Paths.supportDir.path)
        }
        let updatesDir = Paths.updatesDir
        try FileManager.default.createDirectory(
            at: updatesDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: updatesDir.path
        )

        let root = updatesDir.appendingPathComponent(
            "v\(release.version)",
            isDirectory: true
        )
        let extracted = root.appendingPathComponent("extracted", isDirectory: true)
        let archive = root.appendingPathComponent(release.assetName)
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        do {
            let checksumData = try await fetchChecksum(
                release.checksumURL,
                session: session
            )
            guard let checksumText = String(data: checksumData, encoding: .utf8),
                  let expected = UpdateChecksum.parse(
                    checksumText,
                    matching: release.assetName
                  ) else {
                throw UpdateError.releaseMissingChecksum
            }

            let actualDigest = try await downloadArchiveAndHash(
                release.assetURL,
                session: session,
                to: archive
            )
            guard actualDigest == expected else {
                throw UpdateError.checksumMismatch
            }

            try FileManager.default.createDirectory(
                at: extracted,
                withIntermediateDirectories: true
            )
            try run(
                "/usr/bin/ditto",
                ["-x", "-k", archive.path, extracted.path]
            )

            let appURL = try locateApp(in: extracted)
            try validateBundle(appURL, expectedVersion: release.version)
            try verifySignature(appURL)

            return StagedUpdate(
                release: release,
                appURL: appURL,
                archiveURL: archive,
                stagingDirectory: root,
                logURL: Paths.updateLogURL
            )
        } catch {
            // 校验或解压失败立即清掉暂存目录，不把不可信产物留在磁盘。
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    /// 写入安装脚本并启动它。脚本会等待当前进程退出，再替换 app 并重启。
    /// 调用方返回后应当清理幕帘并调用 `NSApp.terminate(nil)`。
    @discardableResult
    public static func install(
        _ staged: StagedUpdate,
        target: URL = Bundle.main.bundleURL
    ) throws -> URL {
        guard target.pathExtension.lowercased() == "app" else {
            throw UpdateError.notWritable("目标不是 Auleum.app：\(target.path)")
        }
        let parent = target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateError.notWritable(parent.path)
        }
        guard Paths.ensureSupportDir() else {
            throw UpdateError.notWritable(Paths.supportDir.path)
        }

        let script = staged.stagingDirectory.appendingPathComponent("install.sh")
        let content = installScript(
            target: target,
            stagedApp: staged.appURL,
            logURL: staged.logURL,
            parentPID: ProcessInfo.processInfo.processIdentifier
        )
        try content.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: script.path
        )

        try spawnDetached(script: script)
        return script
    }

    /// 启动一个脱离当前会话/进程组的 `/bin/sh`。
    /// launchd 或终端在 auleumd 退出时会清理同进程组的子进程，普通 `Process`
    /// 启动的更新脚本可能刚好死在"旧包已移走"和"新包已就位"之间。
    private static func spawnDetached(script: URL) throws {
        var fileActions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0,
              posix_spawnattr_init(&attributes) == 0 else {
            throw UpdateError.commandFailed("无法初始化 posix_spawn 属性")
        }
        defer {
            posix_spawn_file_actions_destroy(&fileActions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_addopen(&fileActions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fileActions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&fileActions, 2, "/dev/null", O_WRONLY, 0)
        // POSIX_SPAWN_CLOEXEC_DEFAULT：关闭除 0/1/2 外的所有继承 fd，
        // 避免更新脚本继续持有 daemon.lock、控制 socket 或审计句柄。
        posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)
        )

        var pid: pid_t = 0
        var argv: [UnsafeMutablePointer<CChar>?] = [
            strdup("/bin/sh"),
            strdup(script.path),
            nil,
        ]
        defer { argv.forEach { free($0) } }
        let result = argv.withUnsafeMutableBufferPointer { buffer in
            posix_spawn(
                &pid,
                "/bin/sh",
                &fileActions,
                &attributes,
                buffer.baseAddress,
                environ
            )
        }
        guard result == 0 else {
            throw UpdateError.commandFailed(
                "无法启动安装脚本：\(String(cString: strerror(result)))"
            )
        }
    }

    /// 删除一周前的下载/解压目录，避免 support 目录越积越大。
    public static func cleanupOldUpdates(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-7 * 24 * 60 * 60)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: Paths.updatesDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for entry in entries {
            let values = try? entry.resourceValues(
                forKeys: [.contentModificationDateKey]
            )
            if let modified = values?.contentModificationDate, modified < cutoff {
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }

    /// 单引号安全拼接，供安装脚本使用。
    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func installScript(
        target: URL,
        stagedApp: URL,
        logURL: URL,
        parentPID: Int32
    ) -> String {
        let targetPath = shellQuote(target.path)
        let stagedPath = shellQuote(stagedApp.path)
        let logPath = shellQuote(logURL.path)
        return """
        #!/bin/sh
        set -u
        TARGET=\(targetPath)
        STAGED=\(stagedPath)
        LOG=\(logPath)
        PARENT_PID=\(parentPID)
        TARGET_DIR="$(dirname "$TARGET")"
        BACKUP="$TARGET_DIR/.auleum-backup-$$"
        NEW="${TARGET}.auleum-new-$$"
        exec >>"$LOG" 2>&1
        echo "=== $(date) Auleum update ==="
        echo "waiting for pid $PARENT_PID"
        # 父进程卡住时不要无限等待，更不要在父进程还可能写 bundle 时替换它。
        i=0
        while kill -0 "$PARENT_PID" 2>/dev/null; do
            if [ "$i" -ge 300 ]; then
                echo "parent did not exit within 60s; aborting without touching the app"
                exit 1
            fi
            sleep 0.2
            i=$((i + 1))
        done

        if [ ! -d "$STAGED" ]; then
            echo "staged app missing: $STAGED"
            exit 1
        fi
        if [ ! -w "$TARGET_DIR" ]; then
            echo "target not writable: $TARGET"
            exit 1
        fi

        cleanup() { rm -rf "$NEW"; }
        trap cleanup EXIT

        # 先复制并校验新包，再碰旧包：任何一步失败都保持现状可运行。
        rm -rf "$NEW"
        if ! /usr/bin/ditto "$STAGED" "$NEW"; then
            echo "copy failed; keeping current app"
            exit 1
        fi
        /usr/bin/xattr -dr com.apple.quarantine "$NEW" >/dev/null 2>&1 || true
        if ! /usr/bin/codesign --verify --deep --strict "$NEW"; then
            echo "signature check failed; keeping current app"
            exit 1
        fi

        rm -rf "$BACKUP"
        if [ -e "$TARGET" ]; then
            if ! mv "$TARGET" "$BACKUP"; then
                echo "could not move old app aside"
                exit 1
            fi
        fi
        if ! mv "$NEW" "$TARGET"; then
            echo "swap failed; restoring"
            [ -e "$BACKUP" ] && mv "$BACKUP" "$TARGET"
            exit 1
        fi

        echo "launching updated app"
        REAL_TARGET="$(cd "$(dirname "$TARGET")" && pwd -P)/$(basename "$TARGET")"
        LAUNCHD_LABEL="\(LaunchAgent.label)"
        USER_UID="$(id -u)"
        AGENT_PLIST="$HOME/Library/LaunchAgents/$LAUNCHD_LABEL.plist"
        USE_KICKSTART=0
        if [ -f "$AGENT_PLIST" ] && /bin/launchctl print "gui/$USER_UID/$LAUNCHD_LABEL" >/dev/null 2>&1; then
            AGENT_EXEC="$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$AGENT_PLIST" 2>/dev/null || true)"
            if [ "$AGENT_EXEC" = "$REAL_TARGET/Contents/MacOS/auleumd" ] || [ "$AGENT_EXEC" = "$TARGET/Contents/MacOS/auleumd" ]; then
                USE_KICKSTART=1
            fi
        fi
        if [ "$USE_KICKSTART" = "1" ]; then
            /bin/launchctl kickstart -k "gui/$USER_UID/$LAUNCHD_LABEL" || /usr/bin/open "$TARGET"
        else
            /usr/bin/open "$TARGET"
        fi
        i=0
        while [ "$i" -lt 150 ]; do
            # 不带 -a（BSD ps 的 -a 会覆盖 -u），并同时兼容真实路径与原路径，避免 symlink 误回滚。
            PS_OUT="$(/bin/ps -u "$USER_UID" -ww -o command=)"
            if printf '%s\n' "$PS_OUT" | /usr/bin/grep -F -- "$REAL_TARGET/Contents/MacOS/auleumd" | /usr/bin/grep -v grep >/dev/null 2>&1 \
               || printf '%s\n' "$PS_OUT" | /usr/bin/grep -F -- "$TARGET/Contents/MacOS/auleumd" | /usr/bin/grep -v grep >/dev/null 2>&1; then
                rm -rf "$BACKUP"
                echo "updated app is running"
                exit 0
            fi
            sleep 0.2
            i=$((i + 1))
        done

        echo "updated app did not start; rolling back"
        rm -rf "$TARGET"
        [ -e "$BACKUP" ] && mv "$BACKUP" "$TARGET"
        if [ "$USE_KICKSTART" = "1" ]; then
            /bin/launchctl kickstart -k "gui/$USER_UID/$LAUNCHD_LABEL" || /usr/bin/open "$TARGET"
        else
            /usr/bin/open "$TARGET"
        fi
        exit 1
        """
    }

    private static func fetchChecksum(
        _ url: URL,
        session: URLSession
    ) async throws -> Data {
        guard ReleaseURLPolicy.isTrusted(url) else {
            throw UpdateError.untrustedURL(url.absoluteString)
        }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse else {
                throw UpdateError.invalidResponse
            }
            guard (200..<300).contains(http.statusCode) else {
                throw UpdateError.httpStatus(http.statusCode)
            }
            if http.expectedContentLength > Int64(maxChecksumBytes) {
                throw UpdateError.downloadFailed("校验文件过大")
            }
            var data = Data()
            data.reserveCapacity(min(maxChecksumBytes, max(1024, Int(http.expectedContentLength))))
            for try await byte in bytes {
                if data.count >= maxChecksumBytes {
                    throw UpdateError.downloadFailed("校验文件过大")
                }
                data.append(byte)
            }
            return data
        } catch let error as UpdateError {
            throw error
        } catch {
            throw UpdateError.downloadFailed(error.localizedDescription)
        }
    }

    /// 流式下载到 0600 文件并边下边算 SHA-256：超限立刻中断，同时省掉二次整包读盘。
    private static func downloadArchiveAndHash(
        _ url: URL,
        session: URLSession,
        to destination: URL
    ) async throws -> String {
        guard ReleaseURLPolicy.isTrusted(url) else {
            throw UpdateError.untrustedURL(url.absoluteString)
        }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(from: url)
        } catch {
            throw UpdateError.downloadFailed(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateError.httpStatus(http.statusCode)
        }
        if http.expectedContentLength > Int64(maxArchiveBytes) {
            throw UpdateError.downloadFailed("更新包超过大小上限")
        }

        try? FileManager.default.removeItem(at: destination)
        let fd = open(destination.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw UpdateError.downloadFailed("无法创建下载文件：\(String(cString: strerror(errno)))")
        }
        defer { close(fd) }

        var hasher = SHA256()
        var totalBytes = 0
        var chunk = [UInt8]()
        chunk.reserveCapacity(64 * 1024)

        func flushChunk() throws {
            guard !chunk.isEmpty else { return }
            hasher.update(data: chunk)
            try chunk.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw UpdateError.downloadFailed("写入下载文件失败：\(String(cString: strerror(errno)))")
                    }
                    offset += written
                }
            }
            chunk.removeAll(keepingCapacity: true)
        }

        do {
            for try await byte in bytes {
                totalBytes += 1
                if totalBytes > maxArchiveBytes {
                    throw UpdateError.downloadFailed("更新包超过大小上限")
                }
                chunk.append(byte)
                if chunk.count >= 64 * 1024 {
                    try flushChunk()
                }
            }
            try flushChunk()
        } catch let error as UpdateError {
            try? FileManager.default.removeItem(at: destination)
            throw error
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw UpdateError.downloadFailed(error.localizedDescription)
        }

        guard totalBytes > 0 else {
            try? FileManager.default.removeItem(at: destination)
            throw UpdateError.downloadFailed("下载结果为空")
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return ""
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let data: Data?
            do {
                data = try handle.read(upToCount: 1024 * 1024)
            } catch {
                return ""
            }
            guard let data, !data.isEmpty else { break }
            hasher.update(data: data)
        }
        return hasher.finalize()
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func locateApp(in directory: URL) throws -> URL {
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        var candidates: [URL] = []
        let direct = directory.appendingPathComponent("Auleum.app")
        if FileManager.default.fileExists(atPath: direct.path) {
            candidates.append(direct)
        } else {
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            candidates = entries.filter {
                $0.pathExtension.lowercased() == "app"
            }
        }
        for candidate in candidates {
            let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
            let inside = resolved.path == root.path
                || resolved.path.hasPrefix(root.path + "/")
            guard inside else {
                throw UpdateError.invalidArchive("app 路径逃出了解压目录")
            }
            return resolved
        }
        throw UpdateError.invalidArchive("没有找到 Auleum.app")
    }

    private static func validateBundle(
        _ app: URL,
        expectedVersion: UpdateVersion
    ) throws {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
              ) as? [String: Any] else {
            throw UpdateError.invalidBundle("无法读取 Info.plist")
        }
        guard info["CFBundleIdentifier"] as? String
            == "io.github.notochen.auleum" else {
            throw UpdateError.invalidBundle("Bundle ID 不匹配")
        }
        guard info["CFBundleExecutable"] as? String == "auleumd" else {
            throw UpdateError.invalidBundle("可执行文件名不匹配")
        }
        let executableURL = app.appendingPathComponent("Contents/MacOS/auleumd")
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw UpdateError.invalidBundle("缺少可执行文件 auleumd")
        }
        guard let rawVersion = info["CFBundleShortVersionString"] as? String,
              let version = UpdateVersion(rawVersion),
              version == expectedVersion else {
            throw UpdateError.invalidBundle(
                "版本号不匹配：\(info["CFBundleShortVersionString"] ?? "unknown")"
            )
        }
    }

    private static func verifySignature(_ app: URL) throws {
        do {
            try run(
                "/usr/bin/codesign",
                ["--verify", "--deep", "--strict", app.path]
            )
        } catch {
            throw UpdateError.signatureInvalid(error.localizedDescription)
        }
    }

    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            throw UpdateError.commandFailed(error.localizedDescription)
        }
        // 先读到 EOF 再等待退出，避免子进程输出超过管道缓冲区时互相阻塞。
        let output = String(
            data: pipe.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError.commandFailed(
                output.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }
}
