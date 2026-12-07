import Foundation
import Testing
@testable import AuleumKit

@Suite("Core hardening")
struct CoreHardeningTests {
    @Test("Config memberwise init and JSON decoding use identical clamp ranges")
    func configClampConsistency() throws {
        let low = AuleumConfig(holdToAuthSeconds: 0.2, doubleEscapeSeconds: 0.1)
        #expect(low.holdToAuthSeconds == 1.0)
        #expect(low.doubleEscapeSeconds == 0.3)

        let lowData = try JSONEncoder().encode(low)
        let decodedLow = try JSONDecoder().decode(AuleumConfig.self, from: lowData)
        #expect(decodedLow.holdToAuthSeconds == 1.0)
        #expect(decodedLow.doubleEscapeSeconds == 0.3)

        let high = AuleumConfig(holdToAuthSeconds: 9.0, doubleEscapeSeconds: 4.0)
        #expect(high.holdToAuthSeconds == 5.0)
        #expect(high.doubleEscapeSeconds == 1.5)

        let highData = try JSONEncoder().encode(high)
        let decodedHigh = try JSONDecoder().decode(AuleumConfig.self, from: highData)
        #expect(decodedHigh.holdToAuthSeconds == 5.0)
        #expect(decodedHigh.doubleEscapeSeconds == 1.5)
    }

    @Test("RemoteProcessPolicy canonical path classification matches normalized classification")
    func canonicalRemoteClassification() {
        let samples = [
            "/Applications/UURemote.app/Contents/MacOS/UURemote",
            "/Library/Application Support/org.pqrs/Karabiner-Elements/bin/karabiner_grabber",
            "/System/Library/CoreServices/RemoteManagement/ARDAgent.app/Contents/MacOS/ARDAgent",
            "/Applications/Safari.app/Contents/MacOS/Safari",
        ]
        for path in samples {
            let a = RemoteProcessPolicy.classify(rawPath: path)
            let b = RemoteProcessPolicy.classifyCanonicalPath(path)
            #expect(a.tool == b.tool)
            #expect(a.isDenied == b.isDenied)
        }
    }

    @Test("HealthWatchdog stops cleanly when deallocated from a background thread")
    func watchdogBackgroundDeinit() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var dog: HealthWatchdog? = HealthWatchdog()
                dog?.interval = 0.05
                dog?.start()
                usleep(80_000)
                dog?.stop()
                dog = nil
                continuation.resume()
            }
        }
        #expect(true)
    }

    @Test("ControlServer start is idempotent and can be restarted cleanly")
    func controlServerIdempotentRestart() throws {
        let sock = "/tmp/ac-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(sock) }

        let server = ControlServer(path: sock)
        defer { server.stop() }
        try server.start { _ in ControlResponse(ok: true, message: "first") }
        try server.start { _ in ControlResponse(ok: true, message: "second") }

        let resp = try ControlClient.send(ControlRequest(cmd: "status"), path: sock)
        #expect(resp.ok)
        #expect(resp.message == "second")
    }
}
