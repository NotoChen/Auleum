import AppKit
import CoreGraphics
import CoreServices
import CryptoKit
import Darwin
import Foundation
import Security

/// 通过独立按需助手 `AuleumCapture.app` 执行所有 ScreenCaptureKit 截图、录屏与权限探测。
///
/// 关键原理：
/// - 主程序 `Auleum.app` 通过 LaunchServices（`NSWorkspace.openApplication`）拉起
///   同步到主包之外的 `~/Library/Application Support/Auleum/AuleumCapture.app`，
///   父进程为 `launchd`（PID 1），因此 TCC 赋予其独立身份，与主程序完全隔离。
/// - 助手在完成单次探测/截图或录屏结束后立即退出；用户打开系统设置勾选录屏权限时，
///   助手并未运行，macOS 不会弹出「将无法录制屏幕内容，直至退出」，主程序也无需重启。
/// - 未打包为 `.app`（如 `swift run` / `swift test`）时自动回退到进程内 `CaptureBroker` / `Recorder`。
public final class CaptureHelperClient {
    public static let shared = CaptureHelperClient()

    public static let helperRelativePath = "Contents/Helpers/AuleumCapture.app"
    public static let helperExecutableRelativePath = "Contents/MacOS/auleum-capture"
    public static let helperBundleIdentifier = "io.github.notochen.auleum.capture"

    private static let helperSyncLock = NSLock()
    private static var cachedStagedHelperURL: URL?
    private static var cachedHasBundledHelper: Bool?

    /// 应用包内自带的录屏助手源路径；未打包为 `.app` 时为 nil。
    public static var bundledHelperAppURL: URL? {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension.lowercased() == "app" else { return nil }
        let candidate = bundle.appendingPathComponent(helperRelativePath, isDirectory: true)
        let executable = candidate.appendingPathComponent(helperExecutableRelativePath)
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            return nil
        }
        return candidate
    }

    /// 供 `PermissionWindow` 展示、拖拽及实际拉起的独立助手包路径。
    ///
    /// 必须把助手同步到主 `.app` 之外（`~/Library/Application Support/Auleum/AuleumCapture.app`）：
    /// macOS TCC 会将物理嵌套在 `Auleum.app/Contents/...` 内的助手向上归属回外层 `Auleum.app`，
    /// 放到主包之外才能拥有真正独立的 TCC 身份，实现授权零重启。
    public static var helperAppURL: URL? {
        guard let bundled = bundledHelperAppURL else { return nil }
        helperSyncLock.lock()
        defer { helperSyncLock.unlock() }
        if let cached = cachedStagedHelperURL,
           FileManager.default.isExecutableFile(
               atPath: cached.appendingPathComponent(helperExecutableRelativePath).path
           ) {
            return cached
        }
        if let staged = syncExternalHelper(from: bundled, into: Paths.supportDir) {
            cachedStagedHelperURL = staged
            return staged
        }
        return bundled
    }

    /// 启动时后台预热同步外部助手并清扫残留 staging / socket 文件，避免首次 UI 访问阻塞主线程。
    public static func warmUpAsync() {
        DispatchQueue.global(qos: .utility).async {
            _ = helperAppURL
            sweepStaleSockets()
        }
    }

    static func syncExternalHelper(from bundled: URL, into supportDir: URL) -> URL? {
        let fm = FileManager.default
        if !fm.fileExists(atPath: supportDir.path) {
            do {
                try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
            } catch {
                return nil
            }
        }
        sweepStaleStagingDirs(in: supportDir)

        let dest = supportDir.appendingPathComponent("AuleumCapture.app", isDirectory: true)
        if helperBundlesMatch(bundled, dest) {
            stripQuarantineRecursively(at: dest)
            return dest
        }
        let staging = supportDir.appendingPathComponent(
            "AuleumCapture.app.staging-\(UUID().uuidString.prefix(8))",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: staging) }
        do {
            try fm.copyItem(at: bundled, to: staging)
            stripQuarantineRecursively(at: staging)
            if fm.fileExists(atPath: dest.path) {
                _ = try fm.replaceItemAt(dest, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: dest)
            }
            // 更新外部助手后立刻重新注册 LaunchServices，确保图标与本地化显示名即时刷新。
            LSRegisterURL(dest as CFURL, true)
            return dest
        } catch {
            return nil
        }
    }

    static func helperBundlesMatch(_ a: URL, _ b: URL) -> Bool {
        let relativeFiles = [
            helperExecutableRelativePath,
            "Contents/Info.plist",
            "Contents/_CodeSignature/CodeResources",
            "Contents/Resources/AppIcon.icns",
            "Contents/Resources/zh_CN.lproj/InfoPlist.strings",
            "Contents/Resources/zh-Hans.lproj/InfoPlist.strings",
            "Contents/Resources/en.lproj/InfoPlist.strings",
        ]
        for rel in relativeFiles {
            guard let dataA = try? Data(contentsOf: a.appendingPathComponent(rel)),
                  let dataB = try? Data(contentsOf: b.appendingPathComponent(rel)),
                  SHA256.hash(data: dataA) == SHA256.hash(data: dataB) else {
                return false
            }
        }
        return true
    }

    static func stripQuarantineRecursively(at root: URL) {
        let attr = "com.apple.quarantine"
        _ = removexattr(root.path, attr, XATTR_NOFOLLOW)
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: []
        ) else { return }
        for case let item as URL in enumerator {
            _ = removexattr(item.path, attr, XATTR_NOFOLLOW)
        }
    }

    private static func sweepStaleStagingDirs(in supportDir: URL) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: supportDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-300)
        for url in entries where url.lastPathComponent.hasPrefix("AuleumCapture.app.staging-") {
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                ?? .distantPast
            if mtime < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    static func sweepStaleSockets(olderThan seconds: TimeInterval = 60) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("auleum-cap-\(getuid())", isDirectory: true)
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else { return }
        let cutoff = Date().addingTimeInterval(-seconds)
        for url in entries where url.lastPathComponent.hasPrefix("c-") && url.pathExtension == "sock" {
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                ?? .distantPast
            if mtime < cutoff {
                unlink(url.path)
            }
        }
    }

    public var usesHelperApp: Bool {
        if usesDefaultHelperProvider {
            Self.helperSyncLock.lock()
            if let cached = Self.cachedHasBundledHelper {
                Self.helperSyncLock.unlock()
                return cached
            }
            let has = Self.bundledHelperAppURL != nil
            Self.cachedHasBundledHelper = has
            Self.helperSyncLock.unlock()
            return has
        }
        return helperURLProvider() != nil
    }

    public var onUnexpectedRecordingStop: ((String) -> Void)? {
        get {
            callbackLock.lock()
            defer { callbackLock.unlock() }
            return _onUnexpectedRecordingStop
        }
        set {
            callbackLock.lock()
            _onUnexpectedRecordingStop = newValue
            callbackLock.unlock()
            fallbackRecorder.onUnexpectedStop = newValue
        }
    }

    private let helperURLProvider: () -> URL?
    private let usesDefaultHelperProvider: Bool
    private let fallbackBroker = CaptureBroker()
    private let fallbackRecorder = Recorder()

    private let callbackLock = NSLock()
    private var _onUnexpectedRecordingStop: ((String) -> Void)?

    // 录屏权限探测缓存与并发合并
    private let permissionLock = NSLock()
    private var cachedPermission: Bool?
    private var cachedPermissionAt: Date = .distantPast
    private var probeInFlight = false
    private var probeWaiters: [(DispatchQueue?, (Bool) -> Void)] = []
    private var followUpWaiters: [(DispatchQueue?, (Bool) -> Void)] = []
    private let probeQueue = DispatchQueue(
        label: "io.github.notochen.auleum.capture.probe",
        qos: .utility
    )
    private let requestAccessQueue = DispatchQueue(
        label: "io.github.notochen.auleum.capture.request",
        qos: .utility
    )

    // 录屏长连接会话状态（IO 引用计数保护 FD，确保 shutdown 唤醒阻塞读且仅在零在途 IO 时 close）
    private final class ActiveRecordingSession {
        let token: String
        let outputURL: URL
        let lock = NSLock()
        private var fd: Int32
        private var activeIO = 0
        private var closePending = false
        var helperPID: pid_t
        var stopRequested = false
        var stopResponse: CaptureHelperResponse?
        private var signaledStop = false
        let stopSemaphore = DispatchSemaphore(value: 0)

        init(fd: Int32, token: String, outputURL: URL, helperPID: pid_t) {
            self.fd = fd
            self.token = token
            self.outputURL = outputURL
            self.helperPID = helperPID
        }

        /// 在持有 IO 引用计数期间执行读写；期间并发调用 `closeSocketOnce()` 只会 shutdown 而不复用 FD。
        func withFD<T>(_ body: (Int32) -> T) -> T? {
            lock.lock()
            guard fd >= 0, !closePending else {
                lock.unlock()
                return nil
            }
            let rawFD = fd
            activeIO += 1
            lock.unlock()

            let result = body(rawFD)

            lock.lock()
            activeIO -= 1
            let shouldClose: Int32
            if closePending && activeIO == 0 && fd >= 0 {
                shouldClose = fd
                fd = -1
            } else {
                shouldClose = -1
            }
            lock.unlock()

            if shouldClose >= 0 {
                Darwin.close(shouldClose)
            }
            return result
        }

        func closeSocketOnce() {
            lock.lock()
            closePending = true
            let rawFD = fd
            let closeNow: Int32
            if activeIO == 0 && rawFD >= 0 {
                closeNow = rawFD
                fd = -1
            } else {
                closeNow = -1
            }
            lock.unlock()

            if closeNow >= 0 {
                Darwin.shutdown(closeNow, SHUT_RDWR)
                Darwin.close(closeNow)
            } else if rawFD >= 0 {
                // 仍有阻塞 read/write 在途：先 shutdown 唤醒，最后一个退出 withFD 的线程负责 close。
                Darwin.shutdown(rawFD, SHUT_RDWR)
            }
        }

        func signalStopDoneOnce() {
            lock.lock()
            let already = signaledStop
            signaledStop = true
            lock.unlock()
            if !already {
                stopSemaphore.signal()
            }
        }
    }

    private enum RecordingState {
        case idle
        case starting(generation: UInt64)
        case recording(ActiveRecordingSession)
    }

    private let recordLock = NSLock()
    private var recordingState: RecordingState = .idle
    private var recordingStartGeneration: UInt64 = 0
    private var lastRecordOutputURL: URL?
    private var lastRecordFrames = 0
    private var lastRecordError: String?

    /// 供单测注入本地 socketpair 模拟助手连接；生产环境默认通过 LaunchServices 拉起 AuleumCapture.app。
    typealias HelperConnector = (_ timeout: TimeInterval) throws -> (fd: Int32, token: String, pid: pid_t)
    private let customConnector: HelperConnector?

    public convenience init() {
        self.init(helperURLProvider: nil)
    }

    public convenience init(helperURLProvider: (() -> URL?)?) {
        self.init(helperURLProvider: helperURLProvider, customConnector: nil)
    }

    init(helperURLProvider: (() -> URL?)?, customConnector: HelperConnector?) {
        self.customConnector = customConnector
        if let helperURLProvider {
            self.helperURLProvider = helperURLProvider
            self.usesDefaultHelperProvider = false
        } else {
            self.helperURLProvider = { CaptureHelperClient.helperAppURL }
            self.usesDefaultHelperProvider = true
        }
    }

    deinit {
        abandonRecording()
    }

    // MARK: - 权限查询与申请

    /// 非阻塞读取（主线程 UI 用）：已授权时缓存 30 秒避免频繁拉起助手；未授权时缓存 2 秒以便快速感知授权变化。
    public func hasScreenRecordingPermission(maxCacheAge: TimeInterval? = nil) -> Bool {
        guard usesHelperApp else {
            return CGPreflightScreenCaptureAccess()
        }
        permissionLock.lock()
        let cached = cachedPermission
        let age = Date().timeIntervalSince(cachedPermissionAt)
        permissionLock.unlock()

        if let cached {
            let ttl = maxCacheAge ?? (cached ? 30.0 : 2.0)
            if age > ttl {
                refreshScreenRecordingPermissionAsync(force: false, completion: nil)
            }
            return cached
        }

        if Thread.isMainThread {
            refreshScreenRecordingPermissionAsync(force: true, completion: nil)
            return false
        }
        return checkScreenRecordingPermissionLive()
    }

    /// 实时同步探测（可在任意线程调用，不经主队列派发，绝不与主线程死锁）。
    public func checkScreenRecordingPermissionLive() -> Bool {
        guard usesHelperApp else {
            return CGPreflightScreenCaptureAccess()
        }
        let sem = DispatchSemaphore(value: 0)
        let box = BoolBox()
        enqueuePermissionProbe(force: true, deliveryQueue: nil) { granted in
            box.set(granted)
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 8)
        return box.get()
    }

    /// 异步刷新录屏权限状态；多个并发刷新自动合并为一次助手调用，回调在主线程触发。
    public func refreshScreenRecordingPermissionAsync(
        force: Bool = true,
        completion: ((Bool) -> Void)?
    ) {
        guard usesHelperApp else {
            let granted = CGPreflightScreenCaptureAccess()
            if let completion {
                DispatchQueue.main.async { completion(granted) }
            }
            return
        }
        enqueuePermissionProbe(force: force, deliveryQueue: .main, completion: completion)
    }

    private func enqueuePermissionProbe(
        force: Bool,
        deliveryQueue: DispatchQueue?,
        completion: ((Bool) -> Void)?
    ) {
        permissionLock.lock()
        if !force, let cached = cachedPermission {
            let ttl: TimeInterval = cached ? 30.0 : 1.2
            if Date().timeIntervalSince(cachedPermissionAt) < ttl {
                permissionLock.unlock()
                if let completion {
                    if let deliveryQueue {
                        deliveryQueue.async { completion(cached) }
                    } else {
                        completion(cached)
                    }
                }
                return
            }
        }
        if probeInFlight {
            if force {
                // 在途探测可能早于用户刚拨动权限开关，排入下一轮追检而非复用旧结果。
                if let completion {
                    followUpWaiters.append((deliveryQueue, completion))
                } else {
                    followUpWaiters.append((nil, { _ in }))
                }
            } else if let completion {
                probeWaiters.append((deliveryQueue, completion))
            }
            permissionLock.unlock()
            return
        }
        if let completion {
            probeWaiters.append((deliveryQueue, completion))
        }
        probeInFlight = true
        permissionLock.unlock()

        probeQueue.async { [weak self] in
            self?.runPermissionProbeLoop()
        }
    }

    private func runPermissionProbeLoop() {
        while true {
            let granted: Bool
            do {
                let response = try sendOneShot(action: .preflight, timeout: 6.0)
                granted = response.ok && (response.granted ?? false)
            } catch {
                granted = false
            }

            permissionLock.lock()
            cachedPermission = granted
            cachedPermissionAt = Date()
            let waiters = probeWaiters
            probeWaiters.removeAll()
            let hasFollowUp = !followUpWaiters.isEmpty
            if hasFollowUp {
                probeWaiters = followUpWaiters
                followUpWaiters.removeAll()
            } else {
                probeInFlight = false
            }
            permissionLock.unlock()

            for (queue, waiter) in waiters {
                if let queue {
                    queue.async { waiter(granted) }
                } else {
                    waiter(granted)
                }
            }
            if !hasFollowUp { break }
        }
    }

    /// 触发独立助手向系统注册「录屏与系统录音」条目（调用 `CGRequestScreenCaptureAccess` 后立即退出）。
    public func requestScreenRecordingAccess(completion: ((Bool) -> Void)? = nil) {
        guard usesHelperApp else {
            let granted = CGRequestScreenCaptureAccess()
            if let completion {
                DispatchQueue.main.async { completion(granted) }
            }
            return
        }
        requestAccessQueue.async { [weak self] in
            guard let self else { return }
            let granted: Bool
            do {
                let response = try self.sendOneShot(action: .requestAccess, timeout: 8.0)
                granted = response.ok && (response.granted ?? false)
            } catch {
                granted = false
            }
            self.permissionLock.lock()
            self.cachedPermission = granted
            self.cachedPermissionAt = Date()
            self.permissionLock.unlock()
            if let completion {
                DispatchQueue.main.async { completion(granted) }
            }
        }
    }

    // MARK: - 采集与截图

    public func displayCount() -> Int? {
        guard usesHelperApp else {
            return fallbackBroker.displayCount()
        }
        guard let response = try? sendOneShot(action: .displayCount, timeout: 10.0),
              response.ok else {
            return nil
        }
        return response.displayCount
    }

    public func listWindows() throws -> [CaptureWindowInfo] {
        guard usesHelperApp else {
            return try fallbackBroker.listWindows()
        }
        let response = try sendOneShot(action: .listWindows, timeout: 12.0)
        guard response.ok else {
            throw CaptureError.underlying(response.error ?? "助手返回未知错误")
        }
        return response.windows ?? []
    }

    public func screenshot(
        to url: URL,
        displayIndex: Int = 0,
        options: CaptureOptions = CaptureOptions()
    ) throws -> CaptureResult {
        guard usesHelperApp else {
            return try fallbackBroker.screenshot(to: url, displayIndex: displayIndex, options: options)
        }
        let response = try sendOneShot(
            action: .screenshotDisplayIndex,
            outputPath: url.path,
            displayIndex: displayIndex,
            options: options,
            timeout: 20.0
        )
        guard response.ok, let payload = response.capture else {
            throw CaptureError.underlying(response.error ?? "截图失败")
        }
        return payload.captureResult
    }

    public func screenshot(
        to url: URL,
        displayID: CGDirectDisplayID,
        options: CaptureOptions = CaptureOptions()
    ) throws -> CaptureResult {
        guard usesHelperApp else {
            return try fallbackBroker.screenshot(to: url, displayID: displayID, options: options)
        }
        let response = try sendOneShot(
            action: .screenshotDisplayID,
            outputPath: url.path,
            displayID: displayID,
            options: options,
            timeout: 20.0
        )
        guard response.ok, let payload = response.capture else {
            throw CaptureError.underlying(response.error ?? "截图失败")
        }
        return payload.captureResult
    }

    public func screenshotAllDisplays(
        to directory: URL,
        baseName: String,
        options: CaptureOptions = CaptureOptions()
    ) throws -> [CaptureResult] {
        guard usesHelperApp else {
            return try fallbackBroker.screenshotAllDisplays(
                to: directory,
                baseName: baseName,
                options: options
            )
        }
        let response = try sendOneShot(
            action: .screenshotAllDisplays,
            outputPath: directory.path,
            baseName: baseName,
            options: options,
            timeout: 25.0
        )
        guard response.ok, let payloads = response.captures else {
            throw CaptureError.underlying(response.error ?? "全屏截图失败")
        }
        return payloads.map(\.captureResult)
    }

    public func screenshotWindow(
        to url: URL,
        windowID: UInt32,
        options: CaptureOptions = CaptureOptions()
    ) throws -> CaptureResult {
        guard usesHelperApp else {
            return try fallbackBroker.screenshotWindow(to: url, windowID: windowID, options: options)
        }
        let response = try sendOneShot(
            action: .screenshotWindow,
            outputPath: url.path,
            windowID: windowID,
            options: options,
            timeout: 20.0
        )
        guard response.ok, let payload = response.capture else {
            throw CaptureError.underlying(response.error ?? "窗口截图失败")
        }
        return payload.captureResult
    }

    public func screenshotApp(
        to url: URL,
        query: String,
        options: CaptureOptions = CaptureOptions()
    ) throws -> CaptureResult {
        guard usesHelperApp else {
            return try fallbackBroker.screenshotApp(to: url, query: query, options: options)
        }
        let response = try sendOneShot(
            action: .screenshotApp,
            outputPath: url.path,
            appQuery: query,
            options: options,
            timeout: 20.0
        )
        guard response.ok, let payload = response.capture else {
            throw CaptureError.underlying(response.error ?? "应用窗口截图失败")
        }
        return payload.captureResult
    }

    // MARK: - 录屏会话管理

    public var isRecording: Bool {
        guard usesHelperApp else { return fallbackRecorder.isRecording }
        recordLock.lock()
        defer { recordLock.unlock() }
        if case .recording = recordingState { return true }
        return false
    }

    public var isRecordingBusy: Bool {
        guard usesHelperApp else { return fallbackRecorder.isBusy }
        recordLock.lock()
        defer { recordLock.unlock() }
        if case .idle = recordingState { return false }
        return true
    }

    public func recordingSnapshot() -> Recorder.Status {
        guard usesHelperApp else { return fallbackRecorder.snapshot() }
        recordLock.lock()
        defer { recordLock.unlock() }
        let activeURL: URL?
        let isActive: Bool
        if case .recording(let session) = recordingState {
            isActive = true
            activeURL = session.outputURL
        } else {
            isActive = false
            activeURL = lastRecordOutputURL
        }
        return Recorder.Status(
            isRecording: isActive,
            framesAppended: lastRecordFrames,
            appendFailures: 0,
            outputURL: activeURL,
            lastError: lastRecordError
        )
    }

    public func startRecording(
        to url: URL,
        displayIndex: Int = 0,
        options: CaptureOptions = CaptureOptions()
    ) throws {
        guard usesHelperApp else {
            try fallbackBroker.startRecording(
                fallbackRecorder,
                to: url,
                displayIndex: displayIndex,
                options: options
            )
            return
        }
        try startHelperRecording(
            action: .recordStartDisplayIndex,
            outputURL: url,
            displayIndex: displayIndex,
            options: options
        )
    }

    public func startRecording(
        to url: URL,
        displayID: CGDirectDisplayID,
        options: CaptureOptions = CaptureOptions()
    ) throws {
        guard usesHelperApp else {
            try fallbackBroker.startRecording(
                fallbackRecorder,
                to: url,
                displayID: displayID,
                options: options
            )
            return
        }
        try startHelperRecording(
            action: .recordStartDisplayID,
            outputURL: url,
            displayID: displayID,
            options: options
        )
    }

    public func startRecordingWindow(
        to url: URL,
        windowID: UInt32,
        options: CaptureOptions = CaptureOptions()
    ) throws {
        guard usesHelperApp else {
            try fallbackBroker.startRecordingWindow(
                fallbackRecorder,
                to: url,
                windowID: windowID,
                options: options
            )
            return
        }
        try startHelperRecording(
            action: .recordStartWindow,
            outputURL: url,
            windowID: windowID,
            options: options
        )
    }

    public func startRecordingApp(
        to url: URL,
        query: String,
        options: CaptureOptions = CaptureOptions()
    ) throws {
        guard usesHelperApp else {
            try fallbackBroker.startRecordingApp(
                fallbackRecorder,
                to: url,
                query: query,
                options: options
            )
            return
        }
        try startHelperRecording(
            action: .recordStartApp,
            outputURL: url,
            appQuery: query,
            options: options
        )
    }

    public func stopRecording() throws -> Recorder.StopResult {
        guard usesHelperApp else {
            return try fallbackRecorder.stop()
        }
        recordLock.lock()
        guard case .recording(let session) = recordingState else {
            recordLock.unlock()
            throw RecorderError.notRecording
        }
        recordLock.unlock()

        session.lock.lock()
        if session.stopRequested {
            session.lock.unlock()
            throw RecorderError.notRecording
        }
        session.stopRequested = true
        session.lock.unlock()

        let request = CaptureHelperRequest(token: session.token, action: .recordStop)
        let writeOK = session.withFD { fd in
            CaptureHelperWire.writeMessage(request, to: fd)
        } ?? false
        guard writeOK else {
            cleanupSession(session, error: "无法向录屏助手发送停止指令")
            throw RecorderError.finishFailed("无法向录屏助手发送停止指令")
        }

        // Recorder.stop() 最多耗时 5s(stopCapture) + 30s(finishWriting) = 35s，留出 7s IPC 余量。
        let waited = session.stopSemaphore.wait(timeout: .now() + 42.0)
        guard waited == .success else {
            session.lock.lock()
            let pid = session.helperPID
            session.lock.unlock()
            if pid > 0 {
                kill(pid, SIGTERM)
            }
            cleanupSession(session, error: "录屏助手收尾超时")
            throw RecorderError.finishFailed("录屏助手收尾超时")
        }

        session.lock.lock()
        let response = session.stopResponse
        session.lock.unlock()

        guard let response, response.ok, let stopped = response.recordingStopped else {
            let reason = response?.error ?? "录屏助手异常退出"
            throw RecorderError.finishFailed(reason)
        }
        recordLock.lock()
        lastRecordFrames = stopped.frames
        recordLock.unlock()
        return stopped.stopResult
    }

    public func abandonRecording() {
        fallbackRecorder.abandon()
        recordLock.lock()
        let session: ActiveRecordingSession?
        switch recordingState {
        case .recording(let active):
            session = active
            recordingState = .idle
        case .starting:
            // 推进 generation，令在途 startHelperRecording 完成握手后立刻终止并关闭连接。
            recordingStartGeneration &+= 1
            recordingState = .idle
            session = nil
        case .idle:
            session = nil
        }
        recordLock.unlock()
        guard let session else { return }
        session.lock.lock()
        session.stopRequested = true
        session.lock.unlock()
        session.closeSocketOnce()
        session.signalStopDoneOnce()
    }

    // MARK: - Helper 启动与本地 Socket IPC

    private func sendOneShot(
        action: CaptureHelperAction,
        outputPath: String? = nil,
        baseName: String? = nil,
        displayIndex: Int? = nil,
        displayID: UInt32? = nil,
        windowID: UInt32? = nil,
        appQuery: String? = nil,
        options: CaptureOptions? = nil,
        timeout: TimeInterval
    ) throws -> CaptureHelperResponse {
        let (clientFD, token, _) = try launchAndConnectHelper(timeout: min(timeout, 10.0))
        defer {
            Darwin.shutdown(clientFD, SHUT_RDWR)
            Darwin.close(clientFD)
        }

        setSocketTimeout(clientFD, seconds: timeout)
        let request = CaptureHelperRequest(
            token: token,
            action: action,
            outputPath: outputPath,
            baseName: baseName,
            displayIndex: displayIndex,
            displayID: displayID,
            windowID: windowID,
            appQuery: appQuery,
            options: options.map(CaptureHelperOptions.init)
        )
        guard CaptureHelperWire.writeMessage(request, to: clientFD) else {
            throw CaptureError.underlying("向录屏助手发送请求失败")
        }
        guard let response = CaptureHelperWire.readMessage(CaptureHelperResponse.self, from: clientFD) else {
            throw CaptureError.underlying("录屏助手未返回响应")
        }
        return response
    }

    private func startHelperRecording(
        action: CaptureHelperAction,
        outputURL: URL,
        displayIndex: Int? = nil,
        displayID: UInt32? = nil,
        windowID: UInt32? = nil,
        appQuery: String? = nil,
        options: CaptureOptions
    ) throws {
        recordLock.lock()
        guard case .idle = recordingState else {
            recordLock.unlock()
            throw RecorderError.writerSetup("已经在录制中")
        }
        recordingStartGeneration &+= 1
        let myGen = recordingStartGeneration
        recordingState = .starting(generation: myGen)
        lastRecordError = nil
        lastRecordFrames = 0
        recordLock.unlock()

        func resetStarting(error: String) {
            recordLock.lock()
            if case .starting(let g) = recordingState, g == myGen {
                recordingState = .idle
            }
            lastRecordError = error
            recordLock.unlock()
        }

        let clientFD: Int32
        let token: String
        let helperPID: pid_t
        do {
            (clientFD, token, helperPID) = try launchAndConnectHelper(timeout: 10.0)
        } catch {
            resetStarting(error: "\(error)")
            throw RecorderError.writerSetup("\(error)")
        }

        setSocketTimeout(clientFD, seconds: 20.0)
        let request = CaptureHelperRequest(
            token: token,
            action: action,
            outputPath: outputURL.path,
            displayIndex: displayIndex,
            displayID: displayID,
            windowID: windowID,
            appQuery: appQuery,
            options: CaptureHelperOptions(options)
        )
        guard CaptureHelperWire.writeMessage(request, to: clientFD),
              let response = CaptureHelperWire.readMessage(CaptureHelperResponse.self, from: clientFD) else {
            Darwin.shutdown(clientFD, SHUT_RDWR)
            Darwin.close(clientFD)
            resetStarting(error: "录屏助手启动无响应")
            throw RecorderError.writerSetup("录屏助手启动无响应")
        }
        guard response.ok, response.recordingStarted == true else {
            Darwin.shutdown(clientFD, SHUT_RDWR)
            Darwin.close(clientFD)
            let reason = response.error ?? "录屏助手启动失败"
            resetStarting(error: reason)
            throw RecorderError.writerSetup(reason)
        }

        // 进入长连接录屏态：取消读取超时，由专属读线程等待 stop 回执或异常中断通知。
        setSocketTimeout(clientFD, seconds: 0)
        let session = ActiveRecordingSession(
            fd: clientFD,
            token: token,
            outputURL: outputURL,
            helperPID: helperPID
        )

        recordLock.lock()
        guard case .starting(let currentGen) = recordingState, currentGen == myGen else {
            recordLock.unlock()
            // 启动期间被 abandonRecording() 取消：立刻断开通知助手收尾退出。
            session.closeSocketOnce()
            if helperPID > 0 {
                kill(helperPID, SIGTERM)
            }
            throw RecorderError.writerSetup("录屏在启动期间已被中止")
        }
        recordingState = .recording(session)
        lastRecordOutputURL = outputURL
        lastRecordError = nil
        recordLock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.monitorRecordingSession(session)
        }
    }

    private func monitorRecordingSession(_ session: ActiveRecordingSession) {
        let response: CaptureHelperResponse? = session.withFD { fd in
            CaptureHelperWire.readMessage(CaptureHelperResponse.self, from: fd)
        } ?? nil

        session.lock.lock()
        let wasStopRequested = session.stopRequested
        session.stopResponse = response
        session.lock.unlock()

        let unexpectedReason: String?
        if wasStopRequested {
            unexpectedReason = nil
        } else if let reason = response?.unexpectedStopReason ?? response?.error, !reason.isEmpty {
            unexpectedReason = reason
        } else {
            unexpectedReason = "录屏助手意外退出"
        }

        cleanupSession(session, error: unexpectedReason)

        if wasStopRequested {
            session.signalStopDoneOnce()
        } else if let unexpectedReason {
            let callback = onUnexpectedRecordingStop
            DispatchQueue.main.async {
                callback?(unexpectedReason)
            }
        }
    }

    private func cleanupSession(_ session: ActiveRecordingSession, error: String?) {
        recordLock.lock()
        if case .recording(let active) = recordingState, active === session {
            recordingState = .idle
        }
        if let error {
            lastRecordError = error
        }
        recordLock.unlock()
        session.closeSocketOnce()
        session.signalStopDoneOnce()
    }

    private func launchAndConnectHelper(timeout: TimeInterval) throws -> (Int32, String, pid_t) {
        if let customConnector {
            let conn = try customConnector(timeout)
            return (conn.fd, conn.token, conn.pid)
        }
        guard let helperURL = helperURLProvider() else {
            throw CaptureError.underlying("找不到独立录屏助手 AuleumCapture.app")
        }
        let socketPath = try makePrivateSocketPath()
        let listenFD = try bindUnixSocket(at: socketPath)
        // accept 完成后立即 unlink socket 文件，录制或崩溃均不会在磁盘遗留 .sock。
        defer {
            Darwin.close(listenFD)
            unlink(socketPath)
        }

        let token = generateToken()
        let launchState = LaunchStateBox()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.createsNewApplicationInstance = true
        config.arguments = ["--socket", socketPath]
        config.environment = ["AULEUM_CAPTURE_TOKEN": token]

        // LaunchServices 派生的助手父进程为 PID 1（launchd），拥有独立 TCC 归属。
        NSWorkspace.shared.openApplication(at: helperURL, configuration: config) { app, error in
            if let pid = app?.processIdentifier, pid > 0 {
                launchState.setPID(pid)
            }
            if let error {
                launchState.setError(error)
            }
        }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let err = launchState.getError() {
                throw CaptureError.underlying("启动录屏助手失败：\(err.localizedDescription)")
            }
            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let remainingMs = max(10, min(200, Int32(deadline.timeIntervalSinceNow * 1000)))
            let ready = poll(&pfd, 1, remainingMs)
            if ready < 0 {
                if errno == EINTR { continue }
                throw CaptureError.underlying("等待录屏助手连接失败（errno=\(errno)）")
            }
            if ready == 0 { continue }

            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                throw CaptureError.underlying("接收录屏助手连接失败（errno=\(errno)）")
            }

            let flags = fcntl(clientFD, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
            }
            _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)
            var noSigPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            guard verifySameUserPeer(clientFD) else {
                Darwin.close(clientFD)
                throw CaptureError.underlying("拒绝非当前用户的录屏助手连接")
            }

            let peerPID = peerProcessID(clientFD) ?? launchState.getPID() ?? 0
            return (clientFD, token, peerPID)
        }

        if let err = launchState.getError() {
            throw CaptureError.underlying("启动录屏助手失败：\(err.localizedDescription)")
        }
        throw CaptureError.timedOut
    }

    private func makePrivateSocketPath() throws -> String {
        let fm = FileManager.default
        let name = "c-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).sock"
        let primaryDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("auleum-cap-\(getuid())", isDirectory: true)
        let primaryPath = primaryDir.appendingPathComponent(name).path
        // macOS sockaddr_un.sun_path 上限 104 字节；若 TMPDIR 较长则回退到短路径 /tmp/auleum-cap-<uid>。
        let dir: URL = primaryPath.utf8.count < 100
            ? primaryDir
            : URL(fileURLWithPath: "/tmp/auleum-cap-\(getuid())", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        return dir.appendingPathComponent(name).path
    }

    private func bindUnixSocket(at path: String) throws -> Int32 {
        unlink(path)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw CaptureError.underlying("创建本地 socket 失败（errno=\(errno)）")
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < maxLen else {
            Darwin.close(fd)
            throw CaptureError.underlying("录屏助手 socket 路径过长")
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
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, addrLen)
            }
        }
        guard bindRC == 0 else {
            let err = errno
            Darwin.close(fd)
            throw CaptureError.underlying("绑定录屏助手 socket 失败（errno=\(err)）")
        }
        chmod(path, 0o600)

        guard Darwin.listen(fd, 4) == 0 else {
            let err = errno
            Darwin.close(fd)
            unlink(path)
            throw CaptureError.underlying("监听录屏助手 socket 失败（errno=\(err)）")
        }
        return fd
    }

    private func verifySameUserPeer(_ fd: Int32) -> Bool {
        var cred = xucred()
        var len = socklen_t(MemoryLayout<xucred>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, &cred, &len) == 0 else {
            return false
        }
        return cred.cr_uid == getuid()
    }

    private func peerProcessID(_ fd: Int32) -> pid_t? {
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0, pid > 0 else {
            return nil
        }
        return pid
    }

    private func setSocketTimeout(_ fd: Int32, seconds: TimeInterval) {
        var tv = timeval()
        if seconds > 0 {
            tv.tv_sec = Int(seconds)
            tv.tv_usec = Int32((seconds - floor(seconds)) * 1_000_000)
        }
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        return UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }
}

private final class LaunchStateBox {
    private let lock = NSLock()
    private var error: Error?
    private var pid: pid_t?

    func setError(_ error: Error) {
        lock.lock()
        self.error = error
        lock.unlock()
    }

    func getError() -> Error? {
        lock.lock()
        defer { lock.unlock() }
        return error
    }

    func setPID(_ pid: pid_t) {
        lock.lock()
        self.pid = pid
        lock.unlock()
    }

    func getPID() -> pid_t? {
        lock.lock()
        defer { lock.unlock() }
        return pid
    }
}

private final class BoolBox {
    private let lock = NSLock()
    private var value = false

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
