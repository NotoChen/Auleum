import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import AuleumKit

@Suite("CaptureHelper")
struct CaptureHelperTests {
    @Test("Wire framing round-trips CaptureHelperRequest and CaptureHelperResponse over socketpair")
    func wireRoundTrip() throws {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer {
            Darwin.close(fds[0])
            Darwin.close(fds[1])
        }

        let options = CaptureOptions(
            cursor: true,
            region: CGRect(x: 10, y: 20, width: 300, height: 200),
            fps: 60,
            bitrate: 8_000_000
        )
        let req = CaptureHelperRequest(
            token: "0123456789abcdef",
            action: .screenshotWindow,
            outputPath: "/tmp/test.png",
            windowID: 42,
            options: CaptureHelperOptions(options)
        )
        #expect(CaptureHelperWire.writeMessage(req, to: fds[0]))
        let decodedReq = CaptureHelperWire.readMessage(CaptureHelperRequest.self, from: fds[1])
        #expect(decodedReq == req)
        #expect(decodedReq?.options?.captureOptions.region == options.region)
        #expect(decodedReq?.options?.captureOptions.fps == 60)

        let resp = CaptureHelperResponse(
            ok: true,
            windows: [
                CaptureWindowInfo(
                    windowID: 42,
                    title: "Editor",
                    appName: "Xcode",
                    bundleID: "com.apple.dt.Xcode",
                    pid: 1234,
                    width: 1280,
                    height: 800,
                    onScreen: true
                ),
            ]
        )
        #expect(CaptureHelperWire.writeMessage(resp, to: fds[1]))
        let decodedResp = CaptureHelperWire.readMessage(CaptureHelperResponse.self, from: fds[0])
        #expect(decodedResp == resp)
    }

    @Test("Wire framing rejects zero-length or oversized frames safely")
    func wireRejectsMalformedHeader() throws {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer {
            Darwin.close(fds[0])
            Darwin.close(fds[1])
        }

        var zeroLen = UInt32(0).bigEndian
        let header = Data(bytes: &zeroLen, count: 4)
        #expect(CaptureHelperWire.writeAll(header, to: fds[0]))
        let decoded = CaptureHelperWire.readMessage(CaptureHelperResponse.self, from: fds[1])
        #expect(decoded == nil)
    }

    @Test("CaptureHelperClient falls back cleanly when unbundled")
    func unbundledFallback() {
        let client = CaptureHelperClient(helperURLProvider: { nil })
        #expect(!client.usesHelperApp)
        #expect(!client.isRecording)
        #expect(!client.isRecordingBusy)
        let snap = client.recordingSnapshot()
        #expect(!snap.isRecording)
    }

    @Test("CaptureHelperOptions preserves CGRect and encoding settings")
    func optionsConversion() {
        let original = CaptureOptions(
            cursor: false,
            region: CGRect(x: 1.5, y: 2.5, width: 640, height: 480),
            fps: 24,
            bitrate: 4_000_000
        )
        let wire = CaptureHelperOptions(original)
        let back = wire.captureOptions
        #expect(back.cursor == original.cursor)
        #expect(back.region == original.region)
        #expect(back.fps == original.fps)
        #expect(back.bitrate == original.bitrate)
    }

    @Test("syncExternalHelper strips quarantine xattr and detects nested resource changes")
    func syncExternalHelperStripsQuarantineAndDetectsUpdates() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("auleum-sync-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }

        let src = tmp.appendingPathComponent("Bundled/AuleumCapture.app", isDirectory: true)
        let support = tmp.appendingPathComponent("Support", isDirectory: true)
        let files: [(String, String)] = [
            ("Contents/MacOS/auleum-capture", "bin-v1"),
            ("Contents/Info.plist", "plist-v1"),
            ("Contents/_CodeSignature/CodeResources", "sig-v1"),
            ("Contents/Resources/AppIcon.icns", "icon-v1"),
            ("Contents/Resources/zh_CN.lproj/InfoPlist.strings", "zh-cn-v1"),
            ("Contents/Resources/zh-Hans.lproj/InfoPlist.strings", "zh-hans-v1"),
            ("Contents/Resources/en.lproj/InfoPlist.strings", "en-v1"),
        ]
        for (rel, content) in files {
            let url = src.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }

        // 模拟从浏览器下载的 quarantine 扩展属性。
        let qval = Array("0081;65000000;Safari;".utf8)
        let execSrc = src.appendingPathComponent("Contents/MacOS/auleum-capture")
        _ = setxattr(src.path, "com.apple.quarantine", qval, qval.count, 0, XATTR_NOFOLLOW)
        _ = setxattr(execSrc.path, "com.apple.quarantine", qval, qval.count, 0, XATTR_NOFOLLOW)

        let staged = CaptureHelperClient.syncExternalHelper(from: src, into: support)
        #expect(staged != nil)
        guard let staged else { return }

        #expect(CaptureHelperClient.helperBundlesMatch(src, staged))
        // 同步后的外部助手不得残留 com.apple.quarantine。
        let stagedExec = staged.appendingPathComponent("Contents/MacOS/auleum-capture")
        #expect(getxattr(staged.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) == -1)
        #expect(getxattr(stagedExec.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) == -1)

        // 修改 CodeResources 或 en.lproj 后应判定为不匹配并重新同步。
        let enSrc = src.appendingPathComponent("Contents/Resources/en.lproj/InfoPlist.strings")
        try Data("en-v2".utf8).write(to: enSrc)
        #expect(!CaptureHelperClient.helperBundlesMatch(src, staged))

        let resynced = CaptureHelperClient.syncExternalHelper(from: src, into: support)
        #expect(resynced == staged)
        #expect(CaptureHelperClient.helperBundlesMatch(src, staged))
        let updatedEn = try String(
            contentsOf: staged.appendingPathComponent("Contents/Resources/en.lproj/InfoPlist.strings"),
            encoding: .utf8
        )
        #expect(updatedEn == "en-v2")
    }

    @Test("CaptureBroker excludes both main app and helper bundle IDs regardless of PID")
    func selfApplicationExclusionByBundleID() {
        #expect(CaptureBroker.isSelfApplication(pid: 9999, bundleID: "io.github.notochen.auleum", currentPID: 100))
        #expect(CaptureBroker.isSelfApplication(pid: 9999, bundleID: "io.github.notochen.auleum.capture", currentPID: 100))
        #expect(CaptureBroker.isSelfApplication(pid: 100, bundleID: "com.other.app", currentPID: 100))
        #expect(!CaptureBroker.isSelfApplication(pid: 200, bundleID: "com.apple.Safari", currentPID: 100))
    }

    @Test("CaptureBroker displayScale picks display with largest CoreGraphics overlap")
    func displayScaleCoreGraphicsOverlap() {
        let displays: [(bounds: CGRect, scale: CGFloat)] = [
            (CGRect(x: 0, y: 0, width: 1440, height: 900), 2.0),
            (CGRect(x: 1440, y: 0, width: 1920, height: 1080), 1.0),
        ]
        // 跨屏窗口，大部分在 1x 外接屏上
        let mostlyExternal = CGRect(x: 1400, y: 100, width: 800, height: 600)
        #expect(CaptureBroker.displayScale(forWindowFrame: mostlyExternal, displays: displays) == 1.0)

        // 完全在 2x 内置屏上
        let onRetina = CGRect(x: 100, y: 100, width: 600, height: 400)
        #expect(CaptureBroker.displayScale(forWindowFrame: onRetina, displays: displays) == 2.0)

        // 屏幕外窗口回退第一块屏缩放
        let offscreen = CGRect(x: 5000, y: 5000, width: 300, height: 200)
        #expect(CaptureBroker.displayScale(forWindowFrame: offscreen, displays: displays) == 2.0)
    }

    @Test("CaptureHelperClient startRecording and stopRecording complete without lock deadlock and record frames")
    func recordingStartStopRoundTripOverSocketpair() throws {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        let clientFD = fds[0]
        let helperFD = fds[1]
        let fakeHelperURL = URL(fileURLWithPath: "/tmp/FakeCaptureHelper.app")
        let token = "test-token-1234"

        let helperDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                Darwin.close(helperFD)
                helperDone.signal()
            }
            guard let startReq = CaptureHelperWire.readMessage(CaptureHelperRequest.self, from: helperFD),
                  startReq.token == token,
                  startReq.action == .recordStartDisplayIndex else {
                return
            }
            _ = CaptureHelperWire.writeMessage(
                CaptureHelperResponse(ok: true, recordingStarted: true),
                to: helperFD
            )
            guard let stopReq = CaptureHelperWire.readMessage(CaptureHelperRequest.self, from: helperFD),
                  stopReq.token == token,
                  stopReq.action == .recordStop else {
                return
            }
            let stopPayload = CaptureHelperStopResultPayload(
                Recorder.StopResult(url: URL(fileURLWithPath: startReq.outputPath ?? "/tmp/out.mp4"), frames: 42)
            )
            _ = CaptureHelperWire.writeMessage(
                CaptureHelperResponse(ok: true, recordingStopped: stopPayload),
                to: helperFD
            )
        }

        let client = CaptureHelperClient(
            helperURLProvider: { fakeHelperURL },
            customConnector: { _ in (fd: clientFD, token: token, pid: 0) }
        )
        let outURL = URL(fileURLWithPath: "/tmp/auleum-rec-test.mp4")
        try client.startRecording(to: outURL, displayIndex: 0)
        #expect(client.isRecording)
        #expect(client.isRecordingBusy)

        let stopped = try client.stopRecording()
        #expect(stopped.frames == 42)
        #expect(stopped.url.path == outURL.path)
        #expect(!client.isRecording)
        #expect(!client.isRecordingBusy)
        #expect(client.recordingSnapshot().framesAppended == 42)
        #expect(helperDone.wait(timeout: .now() + 2.0) == .success)
    }

    @Test("CaptureHelperClient abandonRecording cleanly closes active socket without double-close")
    func recordingAbandonUnblocksHelper() throws {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        let clientFD = fds[0]
        let helperFD = fds[1]
        let fakeHelperURL = URL(fileURLWithPath: "/tmp/FakeCaptureHelper.app")
        let token = "abandon-token-9999"

        let helperSawEOF = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                Darwin.close(helperFD)
                helperSawEOF.signal()
            }
            guard let startReq = CaptureHelperWire.readMessage(CaptureHelperRequest.self, from: helperFD),
                  startReq.token == token else {
                return
            }
            _ = CaptureHelperWire.writeMessage(
                CaptureHelperResponse(ok: true, recordingStarted: true),
                to: helperFD
            )
            // 等待主进程 abandon 关闭连接，readMessage 应立刻返回 nil。
            _ = CaptureHelperWire.readMessage(CaptureHelperRequest.self, from: helperFD)
        }

        let client = CaptureHelperClient(
            helperURLProvider: { fakeHelperURL },
            customConnector: { _ in (fd: clientFD, token: token, pid: 0) }
        )
        try client.startRecording(to: URL(fileURLWithPath: "/tmp/auleum-abandon.mp4"), displayIndex: 0)
        #expect(client.isRecording)

        client.abandonRecording()
        #expect(!client.isRecording)
        #expect(!client.isRecordingBusy)
        #expect(helperSawEOF.wait(timeout: .now() + 2.0) == .success)
    }
}
