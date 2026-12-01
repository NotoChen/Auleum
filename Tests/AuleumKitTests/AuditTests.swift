import Foundation
import Testing
@testable import AuleumKit

@Suite("Audit")
struct AuditTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AuleumAuditTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Negative tail count does not trap")
    func negativeTailCount() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("audit.log")
        let log = AuditLog(url: url)
        log.write("first")
        log.flush()

        #expect(log.tail(-1).isEmpty)
        #expect(log.tail(0).isEmpty)
        #expect(log.tail(1).count == 1)
    }

    @Test("Tail reads only the last complete lines")
    func tailReadsBoundedSuffix() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("audit.log")
        try Data("aaa\nbbb\nccc\n".utf8).write(to: url)

        #expect(try AuditLog.readTailText(at: url, maxBytes: 1024)
            == "aaa\nbbb\nccc\n")
        #expect(try AuditLog.readTailText(at: url, maxBytes: 8) == "ccc\n")

        let log = AuditLog(url: url)
        #expect(log.tail(2) == ["bbb", "ccc"])
    }

    @Test("Hashless record after hashed chain is rejected")
    func hashlessRecordAfterChain() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("audit.log")
        let log = AuditLog(url: url)
        log.write("first")
        log.write("second")
        log.flush()

        #expect(AuditLog.verify(url).ok)

        var forged = Data(#"{"event":"forged","prev":"","ts":"2026-01-01T00:00:00.000Z"}"#.utf8)
        forged.append(0x0A)
        let handle = try FileHandle(forWritingTo: url)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: forged)
        try handle.close()

        let result = AuditLog.verify(url)
        #expect(!result.ok)
        #expect(result.brokenAtLine == 3)
    }

    @Test("Legacy records before a new chain are accepted")
    func legacyRecordBeforeNewChain() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("audit.log")
        // 真正常见的迁移场景：旧版本先写下无 hash 记录，新版本才接上哈希链。
        var legacy = Data(
            #"{"event":"legacy","ts":"2026-01-01T00:00:00.000Z"}"#.utf8
        )
        legacy.append(0x0A)
        try legacy.write(to: url)

        let log = AuditLog(url: url)
        log.write("first")
        log.write("second")
        log.flush()

        let result = AuditLog.verify(url)
        #expect(result.ok)
        #expect(result.count == 2)
        #expect(result.legacy == 1)
    }

    @Test("A file with only legacy records still verifies")
    func legacyOnlyFile() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("audit.log")
        try Data("{\"event\":\"a\"}\n{\"event\":\"b\"}\n".utf8).write(to: url)

        let result = AuditLog.verify(url)
        #expect(result.ok)
        #expect(result.count == 0)
        #expect(result.legacy == 2)
        #expect(result.reason != nil)
    }

    @Test("Non-finite and negative-zero details keep the chain intact")
    func sanitizedDetails() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("audit.log")
        let log = AuditLog(url: url)
        log.write("metrics", [
            "ratio": Double.nan,
            "growth": Double.infinity,
            "offset": -0.0,
            "nested": ["value": Double.nan],
        ])
        log.flush()

        // 重新打开会从最后一条记录恢复链，-0.0 若被写成 -0 会在校验时断裂。
        let continuation = AuditLog(url: url)
        continuation.write("second")
        continuation.flush()

        let result = AuditLog.verify(url)
        #expect(result.ok)
        #expect(result.count == 2)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("NaN"))
        #expect(!text.contains("Infinity"))
    }
}
