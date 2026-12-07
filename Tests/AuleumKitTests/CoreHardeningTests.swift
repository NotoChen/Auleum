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

    @Test("ControlServer panic bypasses saturated clientSlots without being starved by readSlots")
    func controlServerPanicBypassesSaturation() throws {
        let sock = "/tmp/acp-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(sock) }

        let releaseSlow = DispatchSemaphore(value: 0)
        let enteredSlow = DispatchSemaphore(value: 0)
        let server = ControlServer(path: sock)
        defer {
            for _ in 0..<40 { releaseSlow.signal() }
            server.stop()
        }
        try server.start { req, _ in
            if req.cmd == "panic" {
                return ControlResponse(ok: true, message: "panic-ok")
            }
            enteredSlow.signal()
            _ = releaseSlow.wait(timeout: .now() + 5.0)
            return ControlResponse(ok: true, message: "slow-done")
        }

        // 启动 24 个阻塞的慢命令（超过 16 个工作槽，制造排队压力）
        let slowCount = 24
        for _ in 0..<slowCount {
            DispatchQueue.global(qos: .utility).async {
                _ = try? ControlClient.send(ControlRequest(cmd: "status"), path: sock)
            }
        }
        for _ in 0..<16 {
            #expect(enteredSlow.wait(timeout: .now() + 2.0) == .success)
        }
        usleep(50_000)

        let panicResp = try ControlClient.send(ControlRequest(cmd: "panic"), path: sock)
        #expect(panicResp.ok)
        #expect(panicResp.message == "panic-ok")
    }

    @Test("InputGuard non-physical flagsChanged blocks denied processes and non-remote virtual devices")
    func inputGuardNonPhysicalFlagsChanged() {
        #expect(!InputGuard.shouldPassNonPhysicalFlagsChanged(
            origin: .deniedProcess, remoteMode: true, passwordAuthentication: false
        ))
        #expect(!InputGuard.shouldPassNonPhysicalFlagsChanged(
            origin: .deniedProcess, remoteMode: true, passwordAuthentication: true
        ))
        #expect(!InputGuard.shouldPassNonPhysicalFlagsChanged(
            origin: .virtualDevice, remoteMode: false, passwordAuthentication: false
        ))
        #expect(!InputGuard.shouldPassNonPhysicalFlagsChanged(
            origin: .virtualDevice, remoteMode: false, passwordAuthentication: true
        ))
        #expect(InputGuard.shouldPassNonPhysicalFlagsChanged(
            origin: .virtualDevice, remoteMode: true, passwordAuthentication: false
        ))
        #expect(InputGuard.shouldPassNonPhysicalFlagsChanged(
            origin: .synthetic, remoteMode: false, passwordAuthentication: false
        ))
        #expect(!InputGuard.shouldPassNonPhysicalFlagsChanged(
            origin: .synthetic, remoteMode: false, passwordAuthentication: true
        ))
        #expect(InputGuard.shouldPassNonPhysicalFlagsChanged(
            origin: .remoteProcess, remoteMode: false, passwordAuthentication: true
        ))
    }

    @Test("UpdateStateMachine dismisses manual upToDate flag cleanly")
    func updateStateMachineDismissUpToDate() throws {
        var machine = UpdateStateMachine(currentVersion: "0.1.2")
        let started = machine.beginCheck(manual: true, autoCheckEnabled: true)
        #expect(started)
        let current = try #require(UpdateVersion("0.1.2"))
        _ = machine.finishCheck(
            .upToDate(current: current, latest: current),
            manual: true,
            isBusy: false,
            autoInstallEnabled: true
        )
        #expect(machine.state.phase == .upToDate)
        #expect(machine.state.isManual)
        let dismissed = machine.dismissUpToDateIfStillCurrent()
        #expect(dismissed)
        #expect(!machine.state.isManual)
        let dismissedAgain = machine.dismissUpToDateIfStillCurrent()
        #expect(!dismissedAgain)
    }
}
