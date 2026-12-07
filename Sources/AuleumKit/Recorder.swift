import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

public enum RecorderError: Error, CustomStringConvertible {
    case writerSetup(String)
    case notRecording
    case finishFailed(String)

    public var description: String {
        switch self {
        case .writerSetup(let message): return "无法创建录制文件：\(message)"
        case .notRecording: return "当前没有在录制"
        case .finishFailed(let message): return "录制收尾失败：\(message)"
        }
    }
}

private final class StartErrorBox {
    var value: Error?
}

/// 录屏：SCStream -> AVAssetWriter(H.264/MP4)，走 pixel buffer adaptor。
/// 所有 writer/stream 状态都由 stateLock 串行化，采集回调只从 sampleQueue 进入。
public final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    public struct Status {
        public let isRecording: Bool
        public let framesAppended: Int
        public let appendFailures: Int
        public let outputURL: URL?
        public let lastError: String?
    }

    /// 一次录制的收尾结果。帧数随 stop 一起返回，避免调用方在 stop 之后
    /// 再读快照时读到下一段录制的计数。
    public struct StopResult {
        public let url: URL
        public let frames: Int
    }

    private enum State {
        case idle
        case starting
        case recording
        case stopping
    }

    public var onUnexpectedStop: ((String) -> Void)?

    private let stateLock = NSLock()
    private let sampleQueue = DispatchQueue(label: "io.github.notochen.auleum.recorder.samples")
    private var state: State = .idle
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var firstPTS: CMTime?
    private var lastPTS: CMTime?
    private var frameCount = 0
    private var failureCount = 0
    private var currentOutputURL: URL?
    private var lastFailure: String?
    private var startupFailure: String?

    public var isRecording: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return state == .recording
    }

    /// 包含 starting / recording / stopping，避免在 MP4 封尾阶段误判空闲而终止守护进程。
    public var isBusy: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return state != .idle
    }

    public var outputURL: URL? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return currentOutputURL
    }

    public var framesAppended: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return frameCount
    }

    public var appendFailures: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return failureCount
    }

    public var lastError: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lastFailure
    }

    public func snapshot() -> Status {
        stateLock.lock()
        defer { stateLock.unlock() }
        return Status(
            isRecording: state == .recording,
            framesAppended: frameCount,
            appendFailures: failureCount,
            outputURL: currentOutputURL,
            lastError: lastFailure
        )
    }

    public func start(filter: SCContentFilter, configuration: SCStreamConfiguration, to url: URL, bitrate: Int = 0) throws {
        // 目标路径必须在进入 starting 之前检查。拒绝已存在的路径时不能走
        // abortStart 的清理逻辑，否则会把用户原有的文件甚至目录删掉。
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw RecorderError.writerSetup("目标文件已存在：\(url.path)")
        }

        stateLock.lock()
        guard state == .idle else {
            stateLock.unlock()
            throw RecorderError.writerSetup("已经在录制或正在切换录制状态")
        }
        state = .starting
        startupFailure = nil
        frameCount = 0
        failureCount = 0
        currentOutputURL = url
        lastFailure = nil
        firstPTS = nil
        lastPTS = nil
        stateLock.unlock()

        var createdWriter: AVAssetWriter?
        var createdStream: SCStream?
        var streamStarted = false
        // 只有 startWriting 成功后才拥有输出文件；中途失败的清理只删除自己创建的文件。
        var createdOutputFile = false

        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            createdWriter = writer
            writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)

            let width = configuration.width
            let height = configuration.height
            var settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
            ]
            if bitrate > 0 {
                settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: bitrate]
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else {
                throw RecorderError.writerSetup("writer 不接受视频输入")
            }
            writer.add(input)

            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: attributes
            )

            guard writer.startWriting() else {
                throw RecorderError.writerSetup(
                    "startWriting 失败：\(writer.error.map { "\($0)" } ?? "unknown")"
                )
            }
            createdOutputFile = true
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )

            let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
            createdStream = stream
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)

            stateLock.lock()
            self.stream = stream
            self.writer = writer
            self.input = input
            self.adaptor = adaptor
            self.firstPTS = nil
            self.lastPTS = nil
            stateLock.unlock()

            let semaphore = DispatchSemaphore(value: 0)
            let startError = StartErrorBox()
            stream.startCapture { error in
                startError.value = error
                semaphore.signal()
            }
            streamStarted = true

            if semaphore.wait(timeout: .now() + 10) == .timedOut {
                throw RecorderError.writerSetup("startCapture 超时")
            }
            if let error = startError.value {
                throw RecorderError.writerSetup("\(error)")
            }

            stateLock.lock()
            guard state == .starting, self.stream === stream, startupFailure == nil else {
                let reason = startupFailure ?? "stream 在启动期间停止"
                stateLock.unlock()
                throw RecorderError.writerSetup(reason)
            }
            state = .recording
            startupFailure = nil
            stateLock.unlock()
        } catch {
            abortStart(
                stream: createdStream,
                streamStarted: streamStarted,
                writer: createdWriter,
                outputURL: url,
                removeOutputFile: createdOutputFile
            )
            throw error
        }
    }

    public func stop() throws -> StopResult {
        stateLock.lock()
        guard state == .recording, let writer, let input else {
            stateLock.unlock()
            throw RecorderError.notRecording
        }
        state = .stopping
        let stream = self.stream
        let outputURL = currentOutputURL ?? writer.outputURL
        stateLock.unlock()

        if let stream {
            let semaphore = DispatchSemaphore(value: 0)
            stream.stopCapture { _ in semaphore.signal() }
            _ = semaphore.wait(timeout: .now() + 5)
        }

        input.markAsFinished()

        stateLock.lock()
        let frames = frameCount
        let failures = failureCount
        let statusBeforeFinish = writer.status
        let errorBeforeFinish = writer.error
        stateLock.unlock()

        // 零帧时 finishWriting 只会留下 0 字节的损坏文件；直接取消并清理。
        guard frames > 0 else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            stateLock.lock()
            clearSessionLocked()
            currentOutputURL = nil
            lastFailure = "没有写入任何视频帧"
            stateLock.unlock()
            throw RecorderError.finishFailed("没有写入任何视频帧")
        }

        // 写入器已经 failed 时 finishWriting 不会成功；保留已落盘的分片，
        // 交给上层报告失败，而不是再 cancelWriting 把这些分片删掉。
        guard statusBeforeFinish != .failed else {
            stateLock.lock()
            clearSessionLocked()
            lastFailure = "录制中途失败：\(errorBeforeFinish.map { "\($0)" } ?? "writer status 异常")"
            stateLock.unlock()
            throw RecorderError.finishFailed(
                "录制中途失败：\(errorBeforeFinish.map { "\($0)" } ?? "writer status 异常")"
            )
        }

        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        let finished = semaphore.wait(timeout: .now() + 30) == .success

        stateLock.lock()
        let status = writer.status
        let writerError = writer.error
        var failure: String?
        if !finished {
            failure = "finishWriting 超时"
        } else if status != .completed {
            failure = "status=\(status.rawValue) frames=\(frames) failedAppends=\(failures) \(writerError.map { "\($0)" } ?? "")"
        }
        lastFailure = failure
        clearSessionLocked()
        stateLock.unlock()

        if !finished {
            writer.cancelWriting()
            throw RecorderError.finishFailed("finishWriting 超时")
        }
        guard status == .completed else {
            throw RecorderError.finishFailed(failure ?? "writer 状态异常")
        }
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: writer.outputURL.path
        )
        return StopResult(url: writer.outputURL, frames: frames)
    }

    /// 守护进程退出时调用：停流并异步收尾，不阻塞退出。
    /// 2 秒分片保证已写入的内容在进程退出后仍可播放。
    public func abandon() {
        stateLock.lock()
        // stop() 已经接管收尾时不要再并发 finishWriting；starting 阶段只置失败标记，
        // 交由 start() 的 abortStart 统一清理，避免两边竞态操作同一 writer/文件。
        if state == .starting {
            startupFailure = "录制已中止"
            stateLock.unlock()
            return
        }
        guard state == .recording else {
            stateLock.unlock()
            return
        }
        let stream = self.stream
        let writer = self.writer
        let input = self.input
        let frames = frameCount
        let outputURL = currentOutputURL
        clearSessionLocked()
        currentOutputURL = nil
        stateLock.unlock()

        if let stream {
            stream.stopCapture { _ in }
        }
        if let writer, writer.status == .writing {
            input?.markAsFinished()
            if frames > 0 {
                writer.finishWriting {}
            } else {
                writer.cancelWriting()
                if let outputURL {
                    try? FileManager.default.removeItem(at: outputURL)
                }
            }
        } else if frames == 0, let outputURL {
            writer?.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
        }
    }

    public func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen, sampleBuffer.isValid else { return }

        stateLock.lock()
        guard state == .starting || state == .recording,
              let writer,
              let input,
              let adaptor else {
            stateLock.unlock()
            return
        }

        // writer 一旦 failed，后面所有 append 都会被静默丢弃；
        // 启动阶段（.starting）只记录 startupFailure 交由 start() 统一回滚，不触发 onUnexpectedStop 抢退。
        if writer.status == .failed {
            let message = "写入器失败：\(writer.error.map { "\($0)" } ?? "unknown")"
            lastFailure = message
            if state == .starting {
                startupFailure = message
                stateLock.unlock()
                return
            }
            let activeStream = self.stream
            clearSessionLocked()
            stateLock.unlock()
            activeStream?.stopCapture { _ in }
            DispatchQueue.main.async { [weak self] in
                self?.onUnexpectedStop?(message)
            }
            return
        }
        guard writer.status == .writing else {
            stateLock.unlock()
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            stateLock.unlock()
            return
        }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let frameStatus = SCFrameStatus(rawValue: statusRaw),
           frameStatus != .complete {
            stateLock.unlock()
            return
        }

        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard presentationTime.isValid, presentationTime.isNumeric else {
            failureCount += 1
            stateLock.unlock()
            return
        }
        // 时间戳倒退（刷新率切换、唤醒等）会让 AVAssetWriter 直接进入 failed。
        if let lastPTS, presentationTime <= lastPTS {
            failureCount += 1
            stateLock.unlock()
            return
        }
        // 编码器跟不上时主动丢帧；不检查 isReadyForMoreMediaData 会累积
        // 无法消费的 pixel buffer，最终把 writer 拖死。
        guard input.isReadyForMoreMediaData else {
            failureCount += 1
            stateLock.unlock()
            return
        }

        if firstPTS == nil {
            firstPTS = presentationTime
            writer.startSession(atSourceTime: presentationTime)
        }
        if adaptor.append(pixelBuffer, withPresentationTime: presentationTime) {
            frameCount += 1
            lastPTS = presentationTime
        } else {
            failureCount += 1
        }
        stateLock.unlock()
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        stateLock.lock()
        guard self.stream === stream else {
            stateLock.unlock()
            return
        }
        if state == .starting {
            let message = "录屏流在启动期间停止：\(error)"
            startupFailure = message
            lastFailure = message
            stateLock.unlock()
            return
        }
        guard state == .recording else {
            stateLock.unlock()
            return
        }
        let input = self.input
        let writer = self.writer
        let frames = frameCount
        let outputURL = currentOutputURL
        let message = "录屏流意外停止：\(error)"
        lastFailure = message
        clearSessionLocked()
        currentOutputURL = nil
        stateLock.unlock()

        if let writer, writer.status == .writing {
            input?.markAsFinished()
            if frames > 0 {
                let finishSem = DispatchSemaphore(value: 0)
                writer.finishWriting { finishSem.signal() }
                _ = finishSem.wait(timeout: .now() + 5.0)
            } else {
                writer.cancelWriting()
                if let outputURL {
                    try? FileManager.default.removeItem(at: outputURL)
                }
            }
        } else if frames == 0, let outputURL {
            writer?.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
        }
        DispatchQueue.main.async { [weak self] in
            self?.onUnexpectedStop?(message)
        }
    }

    private func abortStart(stream: SCStream?,
                            streamStarted: Bool,
                            writer: AVAssetWriter?,
                            outputURL: URL,
                            removeOutputFile: Bool) {
        stateLock.lock()
        if let stream, self.stream === stream {
            self.stream = nil
        }
        if let writer, self.writer === writer {
            self.writer = nil
            self.input = nil
            self.adaptor = nil
            self.firstPTS = nil
            self.lastPTS = nil
        }
        if state == .starting {
            state = .idle
            startupFailure = nil
        }
        currentOutputURL = nil
        stateLock.unlock()

        writer?.cancelWriting()
        if streamStarted, let stream {
            stream.stopCapture { _ in }
        }
        // 只清理本次 start 创建的文件；用户原有路径在上面的前置检查里已经拒绝。
        if removeOutputFile {
            try? FileManager.default.removeItem(at: outputURL)
        }
    }

    private func clearSessionLocked() {
        stream = nil
        writer = nil
        input = nil
        adaptor = nil
        firstPTS = nil
        lastPTS = nil
        state = .idle
    }
}
