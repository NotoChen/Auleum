import AuleumKit
import CoreGraphics
import Darwin
import Foundation

/// 独立按需录屏/截屏助手（打包在 Auleum.app/Contents/Helpers/AuleumCapture.app）。
/// 由主程序通过 LaunchServices 拉起，拥有独立 TCC 归属，执行完毕即退出，不常驻。
private func parseSocketPath(from args: [String]) -> String? {
    guard let idx = args.firstIndex(of: "--socket"), idx + 1 < args.count else {
        return nil
    }
    return args[idx + 1]
}

private func connectUnixSocket(at path: String) -> Int32? {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    let pathBytes = Array(path.utf8)
    guard pathBytes.count < maxLen else {
        Darwin.close(fd)
        return nil
    }
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
        ptr.withMemoryRebound(to: UInt8.self, capacity: maxLen) { buf in
            for (i, byte) in pathBytes.enumerated() {
                buf[i] = byte
            }
            buf[pathBytes.count] = 0
        }
    }

    let addrLen = socklen_t(MemoryLayout.size(ofValue: addr))
    let rc = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            Darwin.connect(fd, sa, addrLen)
        }
    }
    guard rc == 0 else {
        Darwin.close(fd)
        return nil
    }
    return fd
}

private func runRecordingSession(
    fd: Int32,
    request: CaptureHelperRequest,
    broker: CaptureBroker
) -> Never {
    guard let outputPath = request.outputPath else {
        _ = CaptureHelperWire.writeMessage(CaptureHelperResponse.failure("缺少输出路径"), to: fd)
        Darwin.close(fd)
        exit(0)
    }

    let options = request.options?.captureOptions ?? CaptureOptions()
    let recorder = Recorder()
    let writeLock = NSLock()
    var finished = false

    func sendOnce(_ response: CaptureHelperResponse) {
        writeLock.lock()
        let already = finished
        finished = true
        writeLock.unlock()
        guard !already else { return }
        _ = CaptureHelperWire.writeMessage(response, to: fd)
        Darwin.close(fd)
    }

    recorder.onUnexpectedStop = { reason in
        sendOnce(CaptureHelperResponse(
            ok: false,
            error: reason,
            unexpectedStopReason: reason
        ))
        exit(0)
    }

    let outURL = URL(fileURLWithPath: outputPath)
    do {
        switch request.action {
        case .recordStartDisplayIndex:
            try broker.startRecording(
                recorder,
                to: outURL,
                displayIndex: request.displayIndex ?? 0,
                options: options
            )
        case .recordStartDisplayID:
            guard let displayID = request.displayID else {
                throw CaptureError.underlying("缺少 display_id")
            }
            try broker.startRecording(
                recorder,
                to: outURL,
                displayID: displayID,
                options: options
            )
        case .recordStartWindow:
            guard let windowID = request.windowID else {
                throw CaptureError.underlying("缺少 window_id")
            }
            try broker.startRecordingWindow(
                recorder,
                to: outURL,
                windowID: windowID,
                options: options
            )
        case .recordStartApp:
            guard let query = request.appQuery, !query.isEmpty else {
                throw CaptureError.underlying("缺少 app")
            }
            try broker.startRecordingApp(
                recorder,
                to: outURL,
                query: query,
                options: options
            )
        default:
            throw CaptureError.underlying("不支持的录制动作")
        }
    } catch {
        sendOnce(.failure("\(error)"))
        exit(0)
    }

    // 告知主进程录制已启动，随后在同一个连接上等待 stop 指令或父进程断开。
    guard CaptureHelperWire.writeMessage(
        CaptureHelperResponse(ok: true, recordingStarted: true),
        to: fd
    ) else {
        recorder.abandon()
        Darwin.close(fd)
        exit(0)
    }

    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)
    let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global(qos: .userInitiated))
    termSource.setEventHandler {
        _ = try? recorder.stop()
        Darwin.close(fd)
        exit(0)
    }
    termSource.resume()

    let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global(qos: .userInitiated))
    intSource.setEventHandler {
        _ = try? recorder.stop()
        Darwin.close(fd)
        exit(0)
    }
    intSource.resume()

    if let next = CaptureHelperWire.readMessage(CaptureHelperRequest.self, from: fd),
       next.action == .recordStop,
       next.token == request.token {
        do {
            let result = try recorder.stop()
            sendOnce(CaptureHelperResponse(
                ok: true,
                recordingStopped: CaptureHelperStopResultPayload(result)
            ))
        } catch {
            sendOnce(.failure("\(error)"))
        }
    } else {
        // 主进程关闭连接或崩溃：主动收尾 mp4 并退出，避免遗留孤儿进程。
        _ = try? recorder.stop()
        Darwin.close(fd)
    }
    exit(0)
}

private func runOneShot(fd: Int32, request: CaptureHelperRequest) -> Never {
    let response: CaptureHelperResponse
    switch request.action {
    case .preflight:
        response = CaptureHelperResponse(ok: true, granted: CGPreflightScreenCaptureAccess())

    case .requestAccess:
        let granted = CGRequestScreenCaptureAccess()
        response = CaptureHelperResponse(ok: true, granted: granted)

    case .displayCount:
        let broker = CaptureBroker()
        response = CaptureHelperResponse(ok: true, displayCount: broker.displayCount())

    case .listWindows:
        let broker = CaptureBroker()
        do {
            let windows = try broker.listWindows()
            response = CaptureHelperResponse(ok: true, windows: windows)
        } catch {
            response = .failure("\(error)")
        }

    case .screenshotDisplayIndex:
        let broker = CaptureBroker()
        if let out = request.outputPath {
            do {
                let result = try broker.screenshot(
                    to: URL(fileURLWithPath: out),
                    displayIndex: request.displayIndex ?? 0,
                    options: request.options?.captureOptions ?? CaptureOptions()
                )
                response = CaptureHelperResponse(ok: true, capture: CaptureHelperResultPayload(result))
            } catch {
                response = .failure("\(error)")
            }
        } else {
            response = .failure("缺少输出路径")
        }

    case .screenshotDisplayID:
        let broker = CaptureBroker()
        if let out = request.outputPath, let displayID = request.displayID {
            do {
                let result = try broker.screenshot(
                    to: URL(fileURLWithPath: out),
                    displayID: displayID,
                    options: request.options?.captureOptions ?? CaptureOptions()
                )
                response = CaptureHelperResponse(ok: true, capture: CaptureHelperResultPayload(result))
            } catch {
                response = .failure("\(error)")
            }
        } else {
            response = .failure("缺少输出路径或 display_id")
        }

    case .screenshotAllDisplays:
        let broker = CaptureBroker()
        if let dir = request.outputPath {
            do {
                let results = try broker.screenshotAllDisplays(
                    to: URL(fileURLWithPath: dir),
                    baseName: request.baseName ?? "shot-\(Int(Date().timeIntervalSince1970))",
                    options: request.options?.captureOptions ?? CaptureOptions()
                )
                response = CaptureHelperResponse(
                    ok: true,
                    captures: results.map(CaptureHelperResultPayload.init)
                )
            } catch {
                response = .failure("\(error)")
            }
        } else {
            response = .failure("缺少输出目录")
        }

    case .screenshotWindow:
        let broker = CaptureBroker()
        if let out = request.outputPath, let windowID = request.windowID {
            do {
                let result = try broker.screenshotWindow(
                    to: URL(fileURLWithPath: out),
                    windowID: windowID,
                    options: request.options?.captureOptions ?? CaptureOptions()
                )
                response = CaptureHelperResponse(ok: true, capture: CaptureHelperResultPayload(result))
            } catch {
                response = .failure("\(error)")
            }
        } else {
            response = .failure("缺少输出路径或 window_id")
        }

    case .screenshotApp:
        let broker = CaptureBroker()
        if let out = request.outputPath, let query = request.appQuery, !query.isEmpty {
            do {
                let result = try broker.screenshotApp(
                    to: URL(fileURLWithPath: out),
                    query: query,
                    options: request.options?.captureOptions ?? CaptureOptions()
                )
                response = CaptureHelperResponse(ok: true, capture: CaptureHelperResultPayload(result))
            } catch {
                response = .failure("\(error)")
            }
        } else {
            response = .failure("缺少输出路径或应用名")
        }

    case .recordStartDisplayIndex, .recordStartDisplayID, .recordStartWindow, .recordStartApp:
        runRecordingSession(fd: fd, request: request, broker: CaptureBroker())

    case .recordStop:
        response = .failure("当前无活动录制会话")
    }

    _ = CaptureHelperWire.writeMessage(response, to: fd)
    Darwin.close(fd)
    // preflight / requestAccess 极快结束，用 _exit 避免多余的退出钩子开销。
    if request.action == .preflight || request.action == .requestAccess {
        _exit(0)
    }
    exit(0)
}

// MARK: - 入口

signal(SIGPIPE, SIG_IGN)

guard let socketPath = parseSocketPath(from: CommandLine.arguments) else {
    // 直接无参启动（例如误双击助手包）时安静退出，不常驻。
    exit(0)
}

guard let fd = connectUnixSocket(at: socketPath) else {
    exit(1)
}

guard let request = CaptureHelperWire.readMessage(CaptureHelperRequest.self, from: fd) else {
    Darwin.close(fd)
    exit(1)
}

if let expectedToken = ProcessInfo.processInfo.environment["AULEUM_CAPTURE_TOKEN"],
   !expectedToken.isEmpty,
   request.token != expectedToken {
    _ = CaptureHelperWire.writeMessage(CaptureHelperResponse.failure("令牌校验失败"), to: fd)
    Darwin.close(fd)
    exit(1)
}

runOneShot(fd: fd, request: request)
