import CryptoKit
import Darwin
import Foundation

/// 追加式 JSONL 审计，带哈希链。
/// 它用于发现中途改写、删除和损坏，不防同用户重写整份文件或截断末尾。
public final class AuditLog {
    private let url: URL
    private let queue = DispatchQueue(label: "io.github.notochen.auleum.audit")
    private var lastHash: String = ""
    private var writeFailures = 0
    private var lastWriteError: String?
    private let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    public struct Status {
        public let writeFailures: Int
        public let lastWriteError: String?
    }

    /// 轻量会话复盘摘要（只读自审计日志尾部）。
    public struct SessionSummary: Equatable, Sendable {
        public let sessionCount: Int
        public let totalDurationSeconds: Int
        public let lastDurationSeconds: Int?
        public let lastReason: String?
        public let lastEndedAt: String?
        public let totalPhysicalBlocked: Int

        public init(
            sessionCount: Int,
            totalDurationSeconds: Int,
            lastDurationSeconds: Int?,
            lastReason: String?,
            lastEndedAt: String?,
            totalPhysicalBlocked: Int
        ) {
            self.sessionCount = sessionCount
            self.totalDurationSeconds = totalDurationSeconds
            self.lastDurationSeconds = lastDurationSeconds
            self.lastReason = lastReason
            self.lastEndedAt = lastEndedAt
            self.totalPhysicalBlocked = totalPhysicalBlocked
        }
    }

    private static let maxLogBytes: off_t = 20 * 1024 * 1024

    public init(url: URL = Paths.auditURL) {
        self.url = url
        self.lastHash = AuditLog.tailHash(of: url)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )
        }
    }

    public func write(_ event: String, _ details: [String: Any] = [:]) {
        queue.async { [url] in
            let timestamp = self.formatter.string(from: Date())
            // details 先写入，链字段后写入：调用方不能覆盖 ts/event/prev/hash。
            let baseDetails = AuditLog.sanitize(details) as? [String: Any] ?? [:]

            do {
                let newHash = try AuditLog.appendLocked(to: url) { currentSize, rotated in
                    if currentSize == 0 || rotated {
                        self.lastHash = ""
                    }
                    var payload = baseDetails
                    payload["ts"] = timestamp
                    payload["event"] = event
                    payload["prev"] = self.lastHash
                    guard JSONSerialization.isValidJSONObject(payload),
                          let body = try? JSONSerialization.data(
                            withJSONObject: payload,
                            options: [.sortedKeys]
                          ) else {
                        throw NSError(
                            domain: "AuleumAudit",
                            code: Int(EINVAL),
                            userInfo: [NSLocalizedDescriptionKey: "无法序列化审计事件 \(event)"]
                        )
                    }
                    let hash = AuditLog.sha256(body)
                    payload["hash"] = hash
                    guard JSONSerialization.isValidJSONObject(payload),
                          var record = try? JSONSerialization.data(
                            withJSONObject: payload,
                            options: [.sortedKeys]
                          ) else {
                        throw NSError(
                            domain: "AuleumAudit",
                            code: Int(EINVAL),
                            userInfo: [NSLocalizedDescriptionKey: "无法序列化带 hash 的审计事件 \(event)"]
                        )
                    }
                    record.append(0x0A)
                    return (record, hash)
                }
                self.lastHash = newHash
            } catch {
                self.recordFailure("\(error)")
            }
        }
    }

    /// 审计值必须能稳定地写入并读回：非有限浮点数会抛异常，
    /// -0.0 在序列化/反序列化之间可能变成 0，令哈希链在下次校验时"断裂"。
    private static func sanitize(_ value: Any) -> Any {
        if let dictionary = value as? [String: Any] {
            return dictionary.mapValues(sanitize)
        }
        if let array = value as? [Any] {
            return array.map(sanitize)
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue
            }
            if CFNumberIsFloatType(number) {
                let double = number.doubleValue
                guard double.isFinite else { return String(double) }
                if double == 0 { return 0 }
            }
            return number
        }
        if let double = value as? Double {
            guard double.isFinite else { return String(double) }
            return double == 0 ? 0 : double
        }
        if let float = value as? Float {
            guard float.isFinite else { return String(float) }
            return float == 0 ? 0 : Double(float)
        }
        return value
    }

    public func tail(_ count: Int) -> [String] {
        guard count > 0 else { return [] }
        // 只读尾部，避免长日志每次 `auleumctl audit` 都整份载入内存。
        return queue.sync {
            guard let text = try? AuditLog.readTailText(
                at: url,
                maxBytes: 8 * 1024 * 1024
            ) else { return [] }
            return text.split(separator: "\n").suffix(min(count, 10_000)).map(String.init)
        }
    }

    /// 等待当前队列中的审计写入完成。
    public func flush() {
        queue.sync {}
    }

    public func status() -> Status {
        queue.sync {
            Status(writeFailures: writeFailures, lastWriteError: lastWriteError)
        }
    }

    private func recordFailure(_ message: String) {
        writeFailures += 1
        lastWriteError = message
    }

    // MARK: - 链校验

    public struct VerifyResult {
        public let ok: Bool
        public let count: Int
        public let legacy: Int
        public let brokenAtLine: Int?
        public let reason: String?
    }

    public static func verify(_ url: URL = Paths.auditURL) -> VerifyResult {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT {
                return VerifyResult(ok: true, count: 0, legacy: 0, brokenAtLine: nil, reason: "没有审计文件")
            }
            return VerifyResult(ok: false, count: 0, legacy: 0, brokenAtLine: nil, reason: "无法读取审计文件：\(posixError("open"))")
        }
        defer { close(fd) }
        guard flock(fd, LOCK_SH) == 0 else {
            return VerifyResult(ok: false, count: 0, legacy: 0, brokenAtLine: nil, reason: "无法读取审计文件：\(posixError("flock"))")
        }
        defer { _ = flock(fd, LOCK_UN) }

        var previous = ""
        var count = 0
        var legacy = 0
        var hashedSeen = false
        var lineIndex = 0
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var pending = Data()

        func verifyLine(_ lineData: Data) -> VerifyResult? {
            lineIndex += 1
            guard !lineData.isEmpty else {
                return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: lineIndex, reason: "空行")
            }
            guard String(data: lineData, encoding: .utf8) != nil else {
                return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: lineIndex, reason: "第 \(lineIndex) 行不是有效 UTF-8")
            }
            guard var payload = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: lineIndex, reason: "第 \(lineIndex) 行不是合法 JSON")
            }
            if let rawHash = payload["hash"] {
                guard let storedHash = rawHash as? String, !storedHash.isEmpty else {
                    return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: lineIndex, reason: "hash 字段格式非法")
                }
                payload.removeValue(forKey: "hash")
                hashedSeen = true
                let prev = payload["prev"] as? String ?? ""
                if prev != previous {
                    return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: lineIndex, reason: "prev 与上一条 hash 不一致")
                }
                guard let body = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
                    return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: lineIndex, reason: "无法重新序列化")
                }
                if sha256(body) != storedHash {
                    return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: lineIndex, reason: "hash 不匹配（内容被改过）")
                }
                previous = storedHash
                count += 1
                return nil
            }
            // 旧格式只允许出现在链开始之前；链中间出现无 hash 记录意味着有人插入/删除了记录。
            guard !hashedSeen else {
                return VerifyResult(
                    ok: false,
                    count: count,
                    legacy: legacy,
                    brokenAtLine: lineIndex,
                    reason: "哈希链中间存在无 hash 记录"
                )
            }
            legacy += 1
            return nil
        }

        while true {
            let bytesRead = Darwin.read(fd, &buffer, buffer.count)
            if bytesRead < 0 {
                if errno == EINTR { continue }
                return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: nil, reason: "无法读取审计文件：\(posixError("read"))")
            }
            if bytesRead == 0 { break }
            pending.append(contentsOf: buffer[0..<bytesRead])

            var searchStart = pending.startIndex
            while let newline = pending[searchStart...].firstIndex(of: 0x0A) {
                let lineData = Data(pending[searchStart..<newline])
                if let failure = verifyLine(lineData) {
                    return failure
                }
                searchStart = pending.index(after: newline)
            }
            if searchStart > pending.startIndex {
                pending.removeSubrange(pending.startIndex..<searchStart)
            }
        }

        if !pending.isEmpty {
            if let failure = verifyLine(pending) {
                return failure
            }
        }

        if lineIndex == 0 {
            return VerifyResult(ok: true, count: 0, legacy: 0, brokenAtLine: nil, reason: "审计文件为空")
        }
        if !hashedSeen {
            return VerifyResult(
                ok: true,
                count: 0,
                legacy: legacy,
                brokenAtLine: nil,
                reason: "只有旧格式记录，不含哈希链"
            )
        }
        return VerifyResult(ok: true, count: count, legacy: legacy, brokenAtLine: nil, reason: nil)
    }

    /// 统计最近审计尾部中的幕帘会话摘要（供状态面板/命令行只读展示）。
    public static func recentSessionSummary(url: URL = Paths.auditURL) -> SessionSummary? {
        guard let text = try? readTailText(at: url, maxBytes: 2 * 1024 * 1024) else { return nil }
        var count = 0
        var totalDuration = 0
        var lastDuration: Int?
        var lastReason: String?
        var lastEndedAt: String?
        var totalBlocked = 0

        for line in text.split(separator: "\n") {
            guard line.contains("\"session_summary\""),
                  let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["event"] as? String == "session_summary" else {
                continue
            }
            count += 1
            let duration = Int(((obj["duration_seconds"] as? NSNumber)?.doubleValue ?? 0).rounded())
            totalDuration += max(0, duration)
            lastDuration = max(0, duration)
            lastReason = obj["reason"] as? String
            lastEndedAt = obj["ended_at"] as? String ?? obj["ts"] as? String
            let blocked = (obj["physical_blocked"] as? NSNumber)?.intValue ?? 0
            totalBlocked += max(0, blocked)
        }
        guard count > 0 else { return nil }
        return SessionSummary(
            sessionCount: count,
            totalDurationSeconds: totalDuration,
            lastDurationSeconds: lastDuration,
            lastReason: lastReason,
            lastEndedAt: lastEndedAt,
            totalPhysicalBlocked: totalBlocked
        )
    }

    // MARK: - 文件

    private static func appendLocked(
        to url: URL,
        build: (_ currentSize: off_t, _ rotated: Bool) throws -> (record: Data, hash: String)
    ) throws -> String {
        var rotated = false
        var fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw posixError("open")
        }
        defer { close(fd) }
        _ = fchmod(fd, 0o600)
        guard flock(fd, LOCK_EX) == 0 else {
            throw posixError("flock")
        }
        defer { _ = flock(fd, LOCK_UN) }

        var info = stat()
        guard fstat(fd, &info) == 0 else {
            throw posixError("fstat")
        }
        if info.st_size >= maxLogBytes {
            let stamp = Int(Date().timeIntervalSince1970)
            let archived = url.deletingLastPathComponent()
                .appendingPathComponent("audit.\(stamp).log")
            if rename(url.path, archived.path) == 0 {
                _ = flock(fd, LOCK_UN)
                close(fd)
                fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
                guard fd >= 0 else {
                    throw posixError("open")
                }
                _ = fchmod(fd, 0o600)
                guard flock(fd, LOCK_EX) == 0 else {
                    throw posixError("flock")
                }
                guard fstat(fd, &info) == 0 else {
                    throw posixError("fstat")
                }
                rotated = true
            }
        }

        let originalSize = info.st_size
        let (data, hash) = try build(originalSize, rotated)

        do {
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw posixError("write")
                    }
                    guard written > 0 else {
                        throw NSError(
                            domain: "AuleumAudit",
                            code: Int(EIO),
                            userInfo: [NSLocalizedDescriptionKey: "审计写入返回 0"]
                        )
                    }
                    offset += written
                }
            }
            guard fsync(fd) == 0 else {
                throw posixError("fsync")
            }
        } catch {
            // 部分写入失败时回滚到原文件长度，防止残行破坏后续哈希链。
            _ = ftruncate(fd, originalSize)
            throw error
        }
        return hash
    }

    /// 读取文件末尾最多 `maxBytes`；从中间开始时丢掉第一行。
    /// 返回的文本可能不足 `maxBytes`，由调用方按行截取。
    static func readTailText(at url: URL, maxBytes: Int) throws -> String? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw posixError("open")
        }
        defer { close(fd) }
        guard flock(fd, LOCK_SH) == 0 else { throw posixError("flock") }
        defer { _ = flock(fd, LOCK_UN) }

        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posixError("fstat") }
        let size = Int(info.st_size)
        let limit = max(1, maxBytes)
        let start = max(0, size - limit)
        if start > 0 {
            guard lseek(fd, off_t(start), SEEK_SET) >= 0 else {
                throw posixError("lseek")
            }
        }

        let data = try readAll(fd: fd)
        if start == 0 {
            guard let text = String(data: data, encoding: .utf8) else {
                throw NSError(
                    domain: "AuleumAudit",
                    code: Int(EILSEQ),
                    userInfo: [NSLocalizedDescriptionKey: "审计文件不是 UTF-8"]
                )
            }
            return text
        }
        // 从文件中间开始时第一行可能不完整；同时这一步会避开 UTF-8 多字节边界。
        guard let newline = data.firstIndex(of: 0x0A) else { return nil }
        return String(data: data[data.index(after: newline)...], encoding: .utf8)
    }

    private static func readAll(fd: Int32) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw posixError("read")
            }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
        }
        return data
    }

    private static func tailHash(of url: URL) -> String {
        // 启动时只需要最后一条记录的 hash，不要为长日志整份读入内存。
        guard let text = try? readTailText(at: url, maxBytes: 1024 * 1024),
              let last = text.split(separator: "\n").last,
              let data = last.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ""
        }
        return payload["hash"] as? String ?? ""
    }

    private static func posixError(_ operation: String) -> NSError {
        let code = errno
        return NSError(
            domain: "AuleumAudit",
            code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: "\(operation) 失败：\(String(cString: strerror(code)))"]
        )
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
