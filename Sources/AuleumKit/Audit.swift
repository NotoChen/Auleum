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
            var payload = AuditLog.sanitize(details) as? [String: Any] ?? [:]
            payload["ts"] = timestamp
            payload["event"] = event
            payload["prev"] = self.lastHash
            // JSONSerialization 对 NaN/Infinity 或非 JSON 对象会抛 ObjC 异常，
            // `try?` 接不住（会直接 SIGABRT）；必须先用 isValidJSONObject 拦截。
            guard JSONSerialization.isValidJSONObject(payload),
                  let body = try? JSONSerialization.data(
                    withJSONObject: payload,
                    options: [.sortedKeys]
                  ) else {
                self.recordFailure("无法序列化审计事件 \(event)")
                return
            }
            let hash = AuditLog.sha256(body)
            payload["hash"] = hash
            guard JSONSerialization.isValidJSONObject(payload),
                  var record = try? JSONSerialization.data(
                    withJSONObject: payload,
                    options: [.sortedKeys]
                  ) else {
                self.recordFailure("无法序列化带 hash 的审计事件 \(event)")
                return
            }
            record.append(0x0A)

            do {
                try AuditLog.append(record, to: url)
                self.lastHash = hash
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
        let text: String
        do {
            guard let read = try readText(at: url) else {
                return VerifyResult(ok: true, count: 0, legacy: 0, brokenAtLine: nil, reason: "没有审计文件")
            }
            text = read
        } catch {
            return VerifyResult(ok: false, count: 0, legacy: 0, brokenAtLine: nil, reason: "无法读取审计文件：\(error)")
        }

        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true {
            lines.removeLast()
        }

        var previous = ""
        var count = 0
        var legacy = 0
        var hashedSeen = false
        for (index, line) in lines.enumerated() {
            guard !line.isEmpty else {
                return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: index + 1, reason: "空行")
            }
            guard let data = line.data(using: .utf8),
                  var payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: index + 1, reason: "第 \(index + 1) 行不是合法 JSON")
            }
            let storedHash = payload["hash"] as? String ?? ""
            if storedHash.isEmpty {
                // 旧格式只允许出现在链开始之前；链中间出现无 hash 记录
                // 意味着有人插入/删除了记录，不能当作"旧记录"放过。
                guard !hashedSeen else {
                    return VerifyResult(
                        ok: false,
                        count: count,
                        legacy: legacy,
                        brokenAtLine: index + 1,
                        reason: "哈希链中间存在无 hash 记录"
                    )
                }
                legacy += 1
                continue
            }
            payload.removeValue(forKey: "hash")

            hashedSeen = true
            let prev = payload["prev"] as? String ?? ""
            if prev != previous {
                return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: index + 1, reason: "prev 与上一条 hash 不一致")
            }
            guard let body = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
                return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: index + 1, reason: "无法重新序列化")
            }
            if sha256(body) != storedHash {
                return VerifyResult(ok: false, count: count, legacy: legacy, brokenAtLine: index + 1, reason: "hash 不匹配（内容被改过）")
            }
            previous = storedHash
            count += 1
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

    // MARK: - 文件

    private static func append(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else {
            throw posixError("open")
        }
        defer { close(fd) }
        _ = fchmod(fd, 0o600)
        guard flock(fd, LOCK_EX) == 0 else {
            throw posixError("flock")
        }
        defer { _ = flock(fd, LOCK_UN) }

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
    }

    /// 读取文件末尾最多 `maxBytes`；从中间开始时丢掉第一行。
    /// 返回的文本可能不足 `maxBytes`，由调用方按行截取。
    static func readTailText(at url: URL, maxBytes: Int) throws -> String? {
        let fd = open(url.path, O_RDONLY)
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

    /// 始终用加锁的同一个 fd 读取，避免按路径重新打开拿到被替换的文件，
    /// 也避免调用方持有锁、实际却读的是另一份内容。
    private static func readText(at url: URL) throws -> String? {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw posixError("open")
        }
        defer { close(fd) }
        guard flock(fd, LOCK_SH) == 0 else {
            throw posixError("flock")
        }
        defer { _ = flock(fd, LOCK_UN) }

        let data = try readAll(fd: fd)
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(
                domain: "AuleumAudit",
                code: Int(EILSEQ),
                userInfo: [NSLocalizedDescriptionKey: "审计文件不是 UTF-8"]
            )
        }
        return text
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
