import CoreGraphics
import Darwin
import Foundation

public struct CaptureHelperRect: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(_ rect: CGRect) {
        self.x = rect.origin.x
        self.y = rect.origin.y
        self.width = rect.size.width
        self.height = rect.size.height
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

public struct CaptureHelperOptions: Codable, Equatable, Sendable {
    public let cursor: Bool
    public let region: CaptureHelperRect?
    public let fps: Int
    public let bitrate: Int

    public init(_ options: CaptureOptions) {
        self.cursor = options.cursor
        self.region = options.region.map(CaptureHelperRect.init)
        self.fps = options.fps
        self.bitrate = options.bitrate
    }

    public var captureOptions: CaptureOptions {
        CaptureOptions(
            cursor: cursor,
            region: region?.cgRect,
            fps: fps,
            bitrate: bitrate
        )
    }
}

public struct CaptureHelperResultPayload: Codable, Equatable, Sendable {
    public let path: String
    public let width: Int
    public let height: Int
    public let sha256: String

    public init(_ result: CaptureResult) {
        self.path = result.url.path
        self.width = result.width
        self.height = result.height
        self.sha256 = result.sha256
    }

    public var captureResult: CaptureResult {
        CaptureResult(
            url: URL(fileURLWithPath: path),
            width: width,
            height: height,
            sha256: sha256
        )
    }
}

public struct CaptureHelperStopResultPayload: Codable, Equatable, Sendable {
    public let path: String
    public let frames: Int

    public init(_ result: Recorder.StopResult) {
        self.path = result.url.path
        self.frames = result.frames
    }

    public var stopResult: Recorder.StopResult {
        Recorder.StopResult(url: URL(fileURLWithPath: path), frames: frames)
    }
}

public enum CaptureHelperAction: String, Codable, Sendable {
    case preflight
    case requestAccess = "request_access"
    case displayCount = "display_count"
    case listWindows = "list_windows"
    case screenshotDisplayIndex = "screenshot_display_index"
    case screenshotDisplayID = "screenshot_display_id"
    case screenshotAllDisplays = "screenshot_all_displays"
    case screenshotWindow = "screenshot_window"
    case screenshotApp = "screenshot_app"
    case recordStartDisplayIndex = "record_start_display_index"
    case recordStartDisplayID = "record_start_display_id"
    case recordStartWindow = "record_start_window"
    case recordStartApp = "record_start_app"
    case recordStop = "record_stop"
}

public struct CaptureHelperRequest: Codable, Equatable, Sendable {
    public let token: String
    public let action: CaptureHelperAction
    public let outputPath: String?
    public let baseName: String?
    public let displayIndex: Int?
    public let displayID: UInt32?
    public let windowID: UInt32?
    public let appQuery: String?
    public let options: CaptureHelperOptions?

    public init(
        token: String,
        action: CaptureHelperAction,
        outputPath: String? = nil,
        baseName: String? = nil,
        displayIndex: Int? = nil,
        displayID: UInt32? = nil,
        windowID: UInt32? = nil,
        appQuery: String? = nil,
        options: CaptureHelperOptions? = nil
    ) {
        self.token = token
        self.action = action
        self.outputPath = outputPath
        self.baseName = baseName
        self.displayIndex = displayIndex
        self.displayID = displayID
        self.windowID = windowID
        self.appQuery = appQuery
        self.options = options
    }
}

public struct CaptureHelperResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let error: String?
    public let granted: Bool?
    public let displayCount: Int?
    public let windows: [CaptureWindowInfo]?
    public let capture: CaptureHelperResultPayload?
    public let captures: [CaptureHelperResultPayload]?
    public let recordingStarted: Bool?
    public let recordingStopped: CaptureHelperStopResultPayload?
    public let unexpectedStopReason: String?

    public init(
        ok: Bool,
        error: String? = nil,
        granted: Bool? = nil,
        displayCount: Int? = nil,
        windows: [CaptureWindowInfo]? = nil,
        capture: CaptureHelperResultPayload? = nil,
        captures: [CaptureHelperResultPayload]? = nil,
        recordingStarted: Bool? = nil,
        recordingStopped: CaptureHelperStopResultPayload? = nil,
        unexpectedStopReason: String? = nil
    ) {
        self.ok = ok
        self.error = error
        self.granted = granted
        self.displayCount = displayCount
        self.windows = windows
        self.capture = capture
        self.captures = captures
        self.recordingStarted = recordingStarted
        self.recordingStopped = recordingStopped
        self.unexpectedStopReason = unexpectedStopReason
    }

    public static func failure(_ message: String) -> CaptureHelperResponse {
        CaptureHelperResponse(ok: false, error: message)
    }
}

/// 长度前缀帧（4 字节大端长度 + UTF-8 JSON），用于主进程与 AuleumCapture.app 的本地 socket 通信。
public enum CaptureHelperWire {
    public static let maxFrameBytes = 16 * 1024 * 1024

    public static func writeMessage<T: Encodable>(_ value: T, to fd: Int32) -> Bool {
        guard let payload = try? JSONEncoder().encode(value),
              payload.count <= maxFrameBytes else {
            return false
        }
        var length = UInt32(payload.count).bigEndian
        let header = Data(bytes: &length, count: 4)
        return writeAll(header, to: fd) && writeAll(payload, to: fd)
    }

    public static func readMessage<T: Decodable>(_ type: T.Type, from fd: Int32) -> T? {
        guard let header = readExact(4, from: fd) else { return nil }
        let length = header.withUnsafeBytes { raw -> Int in
            let v = raw.load(as: UInt32.self)
            return Int(UInt32(bigEndian: v))
        }
        guard length > 0, length <= maxFrameBytes,
              let payload = readExact(length, from: fd) else {
            return nil
        }
        return try? JSONDecoder().decode(type, from: payload)
    }

    public static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < data.count {
                let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    public static func readExact(_ count: Int, from fd: Int32) -> Data? {
        var data = Data(count: count)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return count == 0 }
            var offset = 0
            while offset < count {
                let n = Darwin.read(fd, base.advanced(by: offset), count - offset)
                if n > 0 {
                    offset += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        return ok ? data : nil
    }
}
