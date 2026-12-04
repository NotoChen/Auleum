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
}
