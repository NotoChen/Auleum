import AppKit
import CryptoKit
import Darwin
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

public struct CaptureResult: Sendable {
    public let url: URL
    public let width: Int
    public let height: Int
    public let sha256: String
}

/// 可采集窗口信息，供 `auleumctl windows` 与窗口/应用级截图使用。
public struct CaptureWindowInfo: Codable, Equatable, Sendable {
    public let windowID: UInt32
    public let title: String
    public let appName: String
    public let bundleID: String
    public let pid: Int32
    public let width: Int
    public let height: Int
    public let onScreen: Bool

    public init(windowID: UInt32, title: String, appName: String, bundleID: String,
                pid: Int32, width: Int, height: Int, onScreen: Bool) {
        self.windowID = windowID
        self.title = title
        self.appName = appName
        self.bundleID = bundleID
        self.pid = pid
        self.width = width
        self.height = height
        self.onScreen = onScreen
    }
}

public struct CaptureOptions {
    public var cursor: Bool
    /// 区域截图，单位是点，相对该屏左上角
    public var region: CGRect?
    public var fps: Int
    /// 0 表示交给编码器自动决定
    public var bitrate: Int

    public init(cursor: Bool = false, region: CGRect? = nil, fps: Int = 30, bitrate: Int = 0) {
        self.cursor = cursor
        self.region = region
        self.fps = fps
        self.bitrate = bitrate
    }
}

public enum CaptureError: Error, CustomStringConvertible {
    case noDisplay
    case encodeFailed
    case timedOut
    case underlying(String)

    public var description: String {
        switch self {
        case .noDisplay: return "没有可用的显示器"
        case .encodeFailed: return "PNG 编码失败"
        case .timedOut: return "采集超时"
        case .underlying(let m): return m
        }
    }
}

private final class AsyncResultBox<T> {
    var value: Result<T, Error>?
    var task: Task<Void, Never>?
}

/// 采集：按屏抓取完整桌面，并用 `excludingApplications` 把 Auleum 自己排除掉。
/// 认证窗口另外设置了 sharingType = .none；默认幕帘走 gamma，不依赖窗口排除。
public final class CaptureBroker {
    public init() {}

    public func displayCount() -> Int {
        (try? sync {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return content.displays.count
        }) ?? 0
    }

    public func displayIDs() -> [CGDirectDisplayID] {
        resolveOnMain { ScreenInventory.current().map(\.displayID) }
    }

    public func screenshot(to outURL: URL, displayIndex: Int = 0, options: CaptureOptions = CaptureOptions()) throws -> CaptureResult {
        guard let screen = resolveOnMain({ ScreenInventory.screen(at: displayIndex) }) else {
            throw CaptureError.noDisplay
        }
        return try screenshot(to: outURL, screen: screen, options: options)
    }

    public func screenshot(to outURL: URL, displayID: CGDirectDisplayID,
                           options: CaptureOptions = CaptureOptions()) throws -> CaptureResult {
        guard let screen = resolveOnMain({ ScreenInventory.screen(for: displayID) }) else {
            throw CaptureError.noDisplay
        }
        return try screenshot(to: outURL, screen: screen, options: options)
    }

    /// 对每块屏各截一张：<base>-0.png、<base>-1.png …
    /// 一次枚举 SCShareableContent 并并发截所有显示器，避免多屏串行超长等待。
    public func screenshotAllDisplays(to directory: URL, baseName: String, options: CaptureOptions = CaptureOptions()) throws -> [CaptureResult] {
        let screens = resolveOnMain { ScreenInventory.current() }
        guard !screens.isEmpty else { throw CaptureError.noDisplay }
        return try sync {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            return try await withThrowingTaskGroup(of: (Int, CaptureResult).self) { group in
                for (index, screen) in screens.enumerated() {
                    let url = directory.appendingPathComponent("\(baseName)-\(index).png")
                    group.addTask {
                        let result = try await self.capture(
                            to: url,
                            screen: screen,
                            options: options,
                            content: content
                        )
                        return (index, result)
                    }
                }
                var ordered = [(Int, CaptureResult)]()
                for try await item in group {
                    ordered.append(item)
                }
                return ordered.sorted { $0.0 < $1.0 }.map(\.1)
            }
        }
    }

    public static let selfExcludedBundleIDs: Set<String> = [
        "io.github.notochen.auleum",
        CaptureHelperClient.helperBundleIdentifier,
    ]

    static func isSelfApplication(pid: Int32, bundleID: String, currentPID: Int32 = getpid()) -> Bool {
        if pid == currentPID { return true }
        return selfExcludedBundleIDs.contains(bundleID)
    }

    static func displayScale(forWindowFrame windowFrame: CGRect,
                             displays: [(bounds: CGRect, scale: CGFloat)]) -> CGFloat {
        var bestArea: CGFloat = 0
        var bestScale: CGFloat?
        for item in displays {
            let intersection = item.bounds.intersection(windowFrame)
            guard !intersection.isNull, !intersection.isEmpty else { continue }
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                bestScale = item.scale
            }
        }
        return bestScale ?? displays.first?.scale ?? 2.0
    }

    private static func activeDisplayBoundsAndScales() -> [(bounds: CGRect, scale: CGFloat)] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return []
        }
        return ids.prefix(Int(count)).map { id in
            let bounds = CGDisplayBounds(id)
            var scale: CGFloat = 2.0
            if let mode = CGDisplayCopyDisplayMode(id), mode.width > 0 {
                scale = max(1.0, CGFloat(mode.pixelWidth) / CGFloat(mode.width))
            }
            return (bounds: bounds, scale: scale)
        }
    }

    /// 枚举当前可采集的普通应用窗口（排除本应用与录屏助手窗口），供 Agent 定位 `--window` / `--app`。
    public func listWindows() throws -> [CaptureWindowInfo] {
        try sync {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            return content.windows.compactMap { window in
                guard window.windowLayer == 0,
                      window.frame.width >= 20,
                      window.frame.height >= 20,
                      let app = window.owningApplication,
                      !Self.isSelfApplication(pid: app.processID, bundleID: app.bundleIdentifier) else {
                    return nil
                }
                return CaptureWindowInfo(
                    windowID: window.windowID,
                    title: window.title ?? "",
                    appName: app.applicationName,
                    bundleID: app.bundleIdentifier,
                    pid: app.processID,
                    width: Int(window.frame.width.rounded()),
                    height: Int(window.frame.height.rounded()),
                    onScreen: window.isOnScreen
                )
            }
        }
    }

    /// 按 CGWindowID 单独截取一个窗口（desktopIndependentWindow），幕帘开启时同样拿到真实内容。
    public func screenshotWindow(to outURL: URL, windowID: UInt32,
                                 options: CaptureOptions = CaptureOptions()) throws -> CaptureResult {
        try sync {
            let window = try await self.resolveWindow(windowID: windowID)
            return try await self.captureWindow(window, to: outURL, options: options)
        }
    }

    /// 按应用名或 bundle identifier 匹配其主窗口并截图（优先面积最大的可见普通窗口）。
    public func screenshotApp(to outURL: URL, query: String,
                              options: CaptureOptions = CaptureOptions()) throws -> CaptureResult {
        try sync {
            let window = try await self.resolveAppWindow(query: query)
            return try await self.captureWindow(window, to: outURL, options: options)
        }
    }

    /// 按 CGWindowID 单独录制一个窗口。
    public func startRecordingWindow(_ recorder: Recorder, to url: URL, windowID: UInt32,
                                     options: CaptureOptions = CaptureOptions()) throws {
        try sync {
            let window = try await self.resolveWindow(windowID: windowID)
            let (filter, cfg) = try self.makeWindowFilter(window: window, options: options)
            try Task.checkCancellation()
            try recorder.start(filter: filter, configuration: cfg, to: url, bitrate: options.bitrate)
        }
    }

    /// 按应用名或 bundle identifier 单独录制其主窗口。
    public func startRecordingApp(_ recorder: Recorder, to url: URL, query: String,
                                  options: CaptureOptions = CaptureOptions()) throws {
        try sync {
            let window = try await self.resolveAppWindow(query: query)
            let (filter, cfg) = try self.makeWindowFilter(window: window, options: options)
            try Task.checkCancellation()
            try recorder.start(filter: filter, configuration: cfg, to: url, bitrate: options.bitrate)
        }
    }

    private func resolveWindow(windowID: UInt32) async throws -> SCWindow {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        try Task.checkCancellation()
        guard let window = content.windows.first(where: { window in
            guard window.windowID == windowID else { return false }
            if let app = window.owningApplication,
               Self.isSelfApplication(pid: app.processID, bundleID: app.bundleIdentifier) {
                return false
            }
            return true
        }) else {
            throw CaptureError.underlying("未找到窗口 ID \(windowID)")
        }
        return window
    }

    private func resolveAppWindow(query: String) async throws -> SCWindow {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else {
            throw CaptureError.underlying("--app 不能为空")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        let candidates = content.windows.filter { window in
            guard window.windowLayer == 0,
                  window.frame.width >= 20,
                  window.frame.height >= 20,
                  let app = window.owningApplication,
                  !Self.isSelfApplication(pid: app.processID, bundleID: app.bundleIdentifier) else {
                return false
            }
            let name = app.applicationName.lowercased()
            let bundle = app.bundleIdentifier.lowercased()
            return name == needle || bundle == needle || name.contains(needle) || bundle.contains(needle)
        }
        guard let target = candidates.max(by: { lhs, rhs in
            if lhs.isOnScreen != rhs.isOnScreen { return !lhs.isOnScreen && rhs.isOnScreen }
            return (lhs.frame.width * lhs.frame.height) < (rhs.frame.width * rhs.frame.height)
        }) else {
            throw CaptureError.underlying("未找到匹配「\(query)」的可见窗口")
        }
        return target
    }

    private func makeWindowFilter(window: SCWindow,
                                  options: CaptureOptions) throws -> (SCContentFilter, SCStreamConfiguration) {
        // 使用 CoreGraphics 全局坐标系直接匹配窗口所在屏幕与缩放因子，
        // 避免在后台 Task 中回主线程（否则主线程阻塞等待时会死锁），同时避免 AppKit/CG 坐标系错位。
        let scale = Self.displayScale(
            forWindowFrame: window.frame,
            displays: Self.activeDisplayBoundsAndScales()
        )
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let cfg = SCStreamConfiguration()
        cfg.showsCursor = options.cursor
        cfg.width = try Self.pixelDimension(max(1, window.frame.width), scale: max(1, scale))
        cfg.height = try Self.pixelDimension(max(1, window.frame.height), scale: max(1, scale))
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, options.fps)))
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        return (filter, cfg)
    }

    private func makeFilter(screen: ScreenSnapshot,
                            options: CaptureOptions,
                            content providedContent: SCShareableContent? = nil) async throws -> (SCContentFilter, SCStreamConfiguration) {
        let content: SCShareableContent
        if let providedContent {
            content = providedContent
        } else {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
        try Task.checkCancellation()
        guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
            throw CaptureError.noDisplay
        }
        let own = content.applications.filter {
            Self.isSelfApplication(pid: $0.processID, bundleID: $0.bundleIdentifier)
        }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])

        let cfg = SCStreamConfiguration()
        // SCK 的 width/height 按像素算，SCDisplay 给的常是点。几何信息在进入
        // async 任务前已经从主线程取好，避免后台线程再次同步主线程造成死锁。
        let scale = max(1, screen.scale)
        if let region = options.region {
            // CGFloat/Double 的 NaN、Infinity 能通过 CLI 的 Double(...) 解析，
            // 直接转 Int 会触发 trap 崩掉守护进程；这里先做有限性和范围校验。
            let rect = region.standardized
            let screenBounds = CGRect(origin: .zero, size: screen.frame.size)
            guard rect.width.isFinite, rect.height.isFinite,
                  rect.origin.x.isFinite, rect.origin.y.isFinite,
                  rect.width > 0, rect.height > 0 else {
                throw CaptureError.underlying("截图区域无效：\(region)")
            }
            let clamped = rect.intersection(screenBounds)
            guard !clamped.isNull, clamped.width > 0, clamped.height > 0 else {
                throw CaptureError.underlying(
                    "截图区域超出了显示器范围：\(region)"
                )
            }
            cfg.sourceRect = clamped
            cfg.width = try Self.pixelDimension(clamped.width, scale: scale)
            cfg.height = try Self.pixelDimension(clamped.height, scale: scale)
        } else {
            cfg.width = try Self.pixelDimension(screen.frame.width, scale: scale)
            cfg.height = try Self.pixelDimension(screen.frame.height, scale: scale)
        }
        cfg.showsCursor = options.cursor
        cfg.captureResolution = .best
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, options.fps)))
        cfg.queueDepth = 6
        return (filter, cfg)
    }

    /// 点 → 像素并按 SCK 的合理上限收敛；任何非有限值都直接报错而不是崩溃。
    private static func pixelDimension(_ points: CGFloat, scale: CGFloat) throws -> Int {
        let pixels = (points * scale).rounded()
        guard pixels.isFinite, pixels >= 1, pixels <= 16_384 else {
            throw CaptureError.underlying("截图尺寸无效：\(points) × \(scale)")
        }
        return Int(pixels)
    }

    public func startRecording(_ recorder: Recorder, to url: URL, displayIndex: Int = 0,
                               options: CaptureOptions = CaptureOptions()) throws {
        guard let screen = resolveOnMain({ ScreenInventory.screen(at: displayIndex) }) else {
            throw CaptureError.noDisplay
        }
        try startRecording(recorder, to: url, screen: screen, options: options)
    }

    public func startRecording(_ recorder: Recorder, to url: URL, displayID: CGDirectDisplayID,
                               options: CaptureOptions = CaptureOptions()) throws {
        guard let screen = resolveOnMain({ ScreenInventory.screen(for: displayID) }) else {
            throw CaptureError.noDisplay
        }
        try startRecording(recorder, to: url, screen: screen, options: options)
    }

    private func screenshot(to outURL: URL, screen: ScreenSnapshot,
                            options: CaptureOptions) throws -> CaptureResult {
        try sync { try await self.capture(to: outURL, screen: screen, options: options) }
    }

    private func startRecording(_ recorder: Recorder, to url: URL, screen: ScreenSnapshot,
                                options: CaptureOptions) throws {
        try sync {
            let (filter, cfg) = try await self.makeFilter(screen: screen, options: options)
            // 超时取消后绝不再启动后台孤儿录屏。
            try Task.checkCancellation()
            try recorder.start(filter: filter, configuration: cfg, to: url, bitrate: options.bitrate)
        }
    }

    private func capture(to outURL: URL, screen: ScreenSnapshot,
                         options: CaptureOptions,
                         content: SCShareableContent? = nil) async throws -> CaptureResult {
        let (filter, cfg) = try await makeFilter(screen: screen, options: options, content: content)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        try Task.checkCancellation()
        return try Self.writePNG(image, to: outURL)
    }

    private func captureWindow(_ window: SCWindow, to outURL: URL,
                               options: CaptureOptions) async throws -> CaptureResult {
        let (filter, cfg) = try makeWindowFilter(window: window, options: options)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        try Task.checkCancellation()
        return try Self.writePNG(image, to: outURL)
    }

    /// 直接走 CGImageDestination 编 PNG 并以 0600 临时文件原子替换，
    /// 省掉一次 NSBitmapImageRep 像素拷贝，同时消除 0644 → 0600 的隐私权限窗口。
    private static func writePNG(_ image: CGImage, to outURL: URL) throws -> CaptureResult {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw CaptureError.encodeFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CaptureError.encodeFailed
        }
        let pngData = data as Data
        try writePrivateFileAtomically(pngData, to: outURL)
        let digest = SHA256.hash(data: pngData).map { String(format: "%02x", $0) }.joined()
        return CaptureResult(url: outURL, width: image.width, height: image.height, sha256: digest)
    }

    static func writePrivateFileAtomically(_ data: Data, to outURL: URL) throws {
        let dir = outURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tempURL = dir.appendingPathComponent(".auleum-tmp-\(UUID().uuidString)")
        let fd = open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw CaptureError.underlying("无法创建临时文件：\(String(cString: strerror(errno)))")
        }
        var closed = false
        defer {
            if !closed { close(fd) }
        }
        do {
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let written = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw CaptureError.underlying("写入失败：\(String(cString: strerror(errno)))")
                    }
                    offset += written
                }
            }
            _ = fchmod(fd, 0o600)
            close(fd)
            closed = true
            guard rename(tempURL.path, outURL.path) == 0 else {
                throw CaptureError.underlying("移动文件失败：\(String(cString: strerror(errno)))")
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    /// 读取 NSScreen 几何必须在主线程；这里只从调用线程同步一次，
    /// 不会在 `sync` 内部的 async 任务里再次切主线程。
    private func resolveOnMain<T>(_ body: () -> T) -> T {
        if Thread.isMainThread {
            return body()
        }
        return DispatchQueue.main.sync(execute: body)
    }

    /// 把 async 的 SCK 调用折成同步，供 socket 线程直接调用。
    /// 超时后取消任务，避免遗留的后台任务继续持有 SCStream 或写文件。
    private func sync<T>(_ body: @escaping () async throws -> T) throws -> T {
        let sem = DispatchSemaphore(value: 0)
        let box = AsyncResultBox<T>()
        box.task = Task.detached {
            do { box.value = .success(try await body()) } catch { box.value = .failure(error) }
            sem.signal()
        }
        if sem.wait(timeout: .now() + 30) == .timedOut {
            box.task?.cancel()
            throw CaptureError.timedOut
        }
        guard let result = box.value else { throw CaptureError.underlying("采集未返回结果") }
        return try result.get()
    }
}
