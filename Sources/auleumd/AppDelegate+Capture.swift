import AppKit
import AuleumKit

/// 采集参数的解析错误。区域写错时明确报错，而不是悄悄截整屏。
private enum CaptureOptionError: Error, CustomStringConvertible {
    case invalidRegion(String)

    var description: String {
        switch self {
        case .invalidRegion(let message): return message
        }
    }
}

extension AppDelegate {
    func listWindows(peer: ProcessPeer?) -> ControlResponse {
        do {
            let windows = try broker.listWindows()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let json = (try? encoder.encode(windows)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            return ControlResponse(
                ok: true,
                message: "找到 \(windows.count) 个可采集窗口",
                data: [
                    "count": "\(windows.count)",
                    "windows": json,
                ]
            )
        } catch {
            return .failure("枚举窗口失败：\(error)")
        }
    }

    func capture(_ request: ControlRequest, peer: ProcessPeer?) -> ControlResponse {
        let caller = requestCaller(request, peer: peer)
        do {
            let options = try captureOptions(request)
            if let windowID = request.windowID {
                let out = request.out ?? defaultOutputURL(extension: "png").path
                let result = try broker.screenshotWindow(
                    to: URL(fileURLWithPath: out),
                    windowID: windowID,
                    options: options
                )
                let veilState = veilStateString()
                audit.write("capture_window", [
                    "path": out,
                    "window_id": windowID,
                    "width": result.width,
                    "height": result.height,
                    "cursor": options.cursor,
                    "veil": veilState,
                ].merging(callerAudit(request, peer: peer)) { _, new in new })
                return ControlResponse(ok: true, message: "窗口截图已保存", data: [
                    "path": out,
                    "window_id": "\(windowID)",
                    "width": "\(result.width)",
                    "height": "\(result.height)",
                    "sha256": result.sha256,
                    "caller": caller ?? "unknown",
                ])
            }
            if let appQuery = request.app {
                let out = request.out ?? defaultOutputURL(extension: "png").path
                let result = try broker.screenshotApp(
                    to: URL(fileURLWithPath: out),
                    query: appQuery,
                    options: options
                )
                let veilState = veilStateString()
                audit.write("capture_app", [
                    "path": out,
                    "app": appQuery,
                    "width": result.width,
                    "height": result.height,
                    "cursor": options.cursor,
                    "veil": veilState,
                ].merging(callerAudit(request, peer: peer)) { _, new in new })
                return ControlResponse(ok: true, message: "应用窗口截图已保存", data: [
                    "path": out,
                    "app": appQuery,
                    "width": "\(result.width)",
                    "height": "\(result.height)",
                    "sha256": result.sha256,
                    "caller": caller ?? "unknown",
                ])
            }
            if request.allDisplays == true {
                let fallback = defaultOutputURL(extension: "png").deletingLastPathComponent()
                let dir = request.out.map { URL(fileURLWithPath: $0).deletingLastPathComponent() } ?? fallback
                let base = request.out.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
                    ?? "shot-\(Int(Date().timeIntervalSince1970))"
                let results = try broker.screenshotAllDisplays(to: dir, baseName: base, options: options)
                audit.write("capture_all", [
                    "count": results.count,
                    "dir": dir.path,
                    "cursor": options.cursor,
                ].merging(callerAudit(request, peer: peer)) { _, new in new })
                return ControlResponse(ok: true, message: "已保存 \(results.count) 张（每屏一张）", data: [
                    "count": "\(results.count)",
                    "dir": dir.path,
                    "paths": results.map { $0.url.path }.joined(separator: ","),
                    "caller": caller ?? "unknown",
                ])
            }

            let out = request.out ?? defaultOutputURL(extension: "png").path
            let result: CaptureResult
            if let displayID = request.displayID {
                result = try broker.screenshot(
                    to: URL(fileURLWithPath: out),
                    displayID: displayID,
                    options: options
                )
            } else {
                result = try broker.screenshot(
                    to: URL(fileURLWithPath: out),
                    displayIndex: request.display ?? 0,
                    options: options
                )
            }
            let veilState = veilStateString()
            audit.write("capture", [
                "path": result.url.path,
                "width": result.width,
                "height": result.height,
                "sha256": result.sha256,
                "cursor": options.cursor,
                "region": request.region ?? "",
                "veil": veilState,
            ].merging(callerAudit(request, peer: peer)) { _, new in new })
            return ControlResponse(ok: true, message: "已保存", data: [
                "path": result.url.path,
                "width": "\(result.width)",
                "height": "\(result.height)",
                "sha256": result.sha256,
                "caller": caller ?? "unknown",
            ])
        } catch {
            audit.write("capture_failed", ["error": "\(error)"])
            return .failure("截图失败：\(error)")
        }
    }

    func recordStart(_ request: ControlRequest, peer: ProcessPeer?) -> ControlResponse {
        guard !recorder.isRecording else { return .failure("已经在录制") }
        let out = request.out ?? defaultOutputURL(extension: "mp4").path
        let veilState = veilStateString()
        let caller = requestCaller(request, peer: peer)
        do {
            let options = try captureOptions(request)
            var targetLabel = "display"
            if let windowID = request.windowID {
                try broker.startRecordingWindow(
                    recorder,
                    to: URL(fileURLWithPath: out),
                    windowID: windowID,
                    options: options
                )
                targetLabel = "window:\(windowID)"
            } else if let appQuery = request.app {
                try broker.startRecordingApp(
                    recorder,
                    to: URL(fileURLWithPath: out),
                    query: appQuery,
                    options: options
                )
                targetLabel = "app:\(appQuery)"
            } else if let displayID = request.displayID {
                try broker.startRecording(
                    recorder,
                    to: URL(fileURLWithPath: out),
                    displayID: displayID,
                    options: options
                )
                targetLabel = "display:\(displayID)"
            } else {
                try broker.startRecording(
                    recorder,
                    to: URL(fileURLWithPath: out),
                    displayIndex: request.display ?? 0,
                    options: options
                )
                targetLabel = "display_index:\(request.display ?? 0)"
            }
            audit.write("record_start", [
                "path": out,
                "target": targetLabel,
                "fps": options.fps,
                "bitrate": options.bitrate,
                "veil": veilState,
            ].merging(callerAudit(request, peer: peer)) { _, new in new })
            // 控制面回调在并发队列上，录制元数据只能在主线程读写。
            onMain {
                self.activeRecordingClient = caller
                self.updateStatusItem()
            }
            return ControlResponse(ok: true, message: "开始录制", data: [
                "path": out,
                "target": targetLabel,
                "fps": "\(options.fps)",
                "bitrate": "\(options.bitrate)",
                "caller": caller ?? "unknown",
            ])
        } catch {
            onMain {
                self.updateStatusItem()
                self.audit.write("record_failed", ["error": "\(error)"])
            }
            return .failure("录制启动失败：\(error)")
        }
    }

    func recordStop() -> ControlResponse {
        do {
            let result = try recorder.stop()
            // 收尾可能耗时数十秒；状态、审计和自动更新检查都回到主线程，
            // 帧数随 stop 返回，不会和下一段录制的计数混淆。
            return onMain {
                let client = self.activeRecordingClient
                self.activeRecordingClient = nil
                self.updateStatusItem()
                self.audit.write("record_stop", [
                    "path": result.url.path,
                    "frames": result.frames,
                    "client": client ?? "unspecified",
                ])
                self.maybeInstallUpdateAfterIdle()
                self.terminateForManagedAgentIfIdle()
                return ControlResponse(ok: true, message: "录制结束", data: [
                    "path": result.url.path,
                    "frames": "\(result.frames)",
                ])
            }
        } catch {
            return onMain {
                self.updateStatusItem()
                self.audit.write("record_failed", ["error": "\(error)"])
                return .failure("结束录制失败：\(error)")
            }
        }
    }

    /// 区域参数写错时直接报错。之前会静默忽略整个 `--region` 去截整块屏，
    /// 调用方拿到一张看似成功、内容却不对的图。
    private func captureOptions(_ request: ControlRequest) throws -> CaptureOptions {
        var region: CGRect?
        if let raw = request.region {
            let parts = raw.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            let numbers = parts.compactMap(Double.init)
            guard parts.count == 4,
                  numbers.count == 4,
                  numbers.allSatisfy(\.isFinite),
                  numbers[2] > 0,
                  numbers[3] > 0 else {
                throw CaptureOptionError.invalidRegion(
                    "--region 需要四个有限数字，且宽高大于 0：\(raw)"
                )
            }
            region = CGRect(
                x: numbers[0],
                y: numbers[1],
                width: numbers[2],
                height: numbers[3]
            )
        }
        return CaptureOptions(
            cursor: request.cursor ?? false,
            region: region,
            fps: max(1, min(request.fps ?? 30, 60)),
            bitrate: max(0, request.bitrate ?? 0)
        )
    }

    func requestCaller(_ request: ControlRequest, peer: ProcessPeer?) -> String? {
        normalizedClient(
            CallerAttribution.displayName(peer: peer, label: request.client)
        )
    }

    private func callerAudit(_ request: ControlRequest, peer: ProcessPeer?) -> [String: Any] {
        var details: [String: Any] = [
            "client": request.client ?? "unspecified",
        ]
        if let peer {
            details["caller"] = peer.displayName
            details["caller_process"] = peer.direct.name
            details["caller_parent"] = peer.principal.name
            details["caller_environment"] = peer.environmentHint ?? ""
            details["caller_pid"] = peer.direct.pid
            details["caller_path"] = peer.direct.executablePath
            details["caller_parent_pid"] = peer.principal.pid
            details["caller_parent_path"] = peer.principal.executablePath
            details["caller_chain"] = peer.chainText
            details["caller_pids"] = peer.pidChain
        } else {
            details["caller"] = "unknown"
        }
        return details
    }

    private func normalizedClient(_ client: String?) -> String? {
        let trimmed = client?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(48))
    }

    /// 默认输出位置：Application Support（截图目录属于调用方参数，用户不需要配）。
    private func defaultOutputURL(extension ext: String) -> URL {
        let stamp = Int(Date().timeIntervalSince1970 * 1_000)
        return Paths.supportDir.appendingPathComponent("auleum-\(stamp).\(ext)")
    }
}
