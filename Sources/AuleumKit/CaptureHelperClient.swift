import AppKit
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import Security

/// 通过独立按需助手 `AuleumCapture.app` 执行所有 ScreenCaptureKit 截图、录屏与权限探测。
///
/// 关键原理：
/// - 主程序 `Auleum.app` 通过 LaunchServices（`NSWorkspace.openApplication`）拉起
///   `Contents/Helpers/AuleumCapture.app`，父进程为 `launchd`（PID 1），因此 TCC 将
///   录屏权限归属到 `io.github.notochen.auleum.capture`（幕帘录屏），与主程序隔离。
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
    /// 放到主包之外才能让 `幕帘录屏.app` 拥有真正独立的 TCC 身份，实现授权零重启。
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
        if let staged = syncExternalHelper(from: bundled) {
            cachedStagedHelperURL = staged
            return staged
        }
        return bundled
    }

    private static func syncExternalHelper(from bundled: URL) -> URL? {
        guard Paths.ensureSupportDir() else { return nil }
        let fm = FileManager.default
        let dest = Paths.supportDir.appendingPathComponent("AuleumCapture.app", isDirectory: true)
        if helperBundlesMatch(bundled, dest) {
            return dest
        }
        let staging = Paths.supportDir.appendingPathComponent(
            "AuleumCapture.app.staging-\(UUID().uuidString.prefix(8))",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: staging) }
        do {
            try fm.copyItem(at: bundled, to: staging)
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.moveItem(at: staging, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    private static func helperBundlesMatch(_ a: URL, _ b: URL) -> Bool {
        let relativeFiles = [
            helperExecutableRelativePath,
            "Contents/Info.plist",
            "Contents/Resources/zh_CN.lproj/InfoPlist.strings",
            "Contents/Resources/zh-Hans.lproj/InfoPlist.strings",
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

    public var usesHelperApp: Bool {
        helperURLProvider() != nil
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
    private let fallbackBroker = CaptureBroker()
    private let fallbackRecorder = Recorder()

    private let callbackLock = NSLock()
    private var _onUnexpectedRecordingStop: ((String) -> Void)?

    // 录屏权限探测缓存与并发合并
    private let permissionLock = NSLock()
    private var cachedPermission: Bool?
    private var cachedPermissionAt: Date = .distantPast
    private var probeInFlight = false
    private var probeWaiters: [(Bool) -> Void] = []
    private let probeQueue = DispatchQueue(
        label: "io.github.notochen.auleum.capture.probe",
        qos: .utility
    )

    // 录屏长连接会话状态（单读线程所有权）
    private final class ActiveRecordingSession {
        let fd: Int32
        let socketPath: String
        let token: String
        let outputURL: URL
        let lock = NSLock()
        var stopRequested = false
        var stopResponse: CaptureHelperResponse?
        let stopSemaphore = DispatchSemaphore(value: 0)

        init(fd: Int32, socketPath: String, token: String, outputURL: URL) {
            self.fd = fd
            self.socketPath = socketPath
            self.token = token
            self.outputURL = outputURL
        }
    }

    private let recordLock = NSLock()
    private var activeSession: ActiveRecordingSession?
    private var lastRecordOutputURL: URL?
    private var lastRecordError: String?

    public init(helperURLProvider: @escaping () -> URL? = { CaptureHelperClient.helperAppURL }) {
        self.helperURLProvider = helperURLProvider
    }

    deinit {
        abandonRecording()
    }

    // MARK: - 权限查询与申请

    /// 非阻塞读取（主线程 UI 用）：若无缓存且在后台线程会直接同步探测；主线程返回缓存并异步刷新。
    public func hasScreenRecordingPermission(maxCacheAge: TimeInterval = 2.0) -> Bool {
        guard usesHelperApp else {
            return CGPreflightScreenCaptureAccess()
        }
        permissionLock.lock()
        let cached = cachedPermission
        let age = Date().timeIntervalSince(cachedPermissionAt)
        permissionLock.unlock()

        if let cached {
            if age > maxCacheAge {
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

    /// 实时同步探测（仅用于后台控制面 `status` / `doctor` 等非主线程调用）。
    public func checkScreenRecordingPermissionLive() -> Bool {
        guard usesHelperApp else {
            return CGPreflightScreenCaptureAccess()
        }
        let sem = DispatchSemaphore(value: 0)
        var result = false
        refreshScreenRecordingPermissionAsync(force: true) { granted in
            result = granted
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 8)
        return result
    }

    /// 异步刷新录屏权限状态；多个并发刷新自动合并为一次助手调用。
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

        permissionLock.lock()
        if !force, let cached = cachedPermission,
           Date().timeIntervalSince(cachedPermissionAt) < 1.2 {
            permissionLock.unlock()
            if let completion {
                DispatchQueue.main.async { completion(cached) }
            }
            return
        }
        if let completion {
            probeWaiters.append(completion)
        }
        if probeInFlight {
            permissionLock.unlock()
            return
        }
        probeInFlight = true
        permissionLock.unlock()

        probeQueue.async { [weak self] in
            guard let self else { return }
            let granted: Bool
            do {
                let response = try self.sendOneShot(action: .preflight, timeout: 6.0)
                granted = response.ok && (response.granted ?? false)
            } catch {
                granted = false
            }

            self.permissionLock.lock()
            self.cachedPermission = granted
            self.cachedPermissionAt = Date()
            let waiters = self.probeWaiters
            self.probeWaiters.removeAll()
            self.probeInFlight = false
            self.permissionLock.unlock()

            if !waiters.isEmpty {
                DispatchQueue.main.async {
                    for waiter in waiters {
                        waiter(granted)
                    }
                }
            }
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
        probeQueue.async { [weak self] in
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
        return activeSession != nil
    }

    public var isRecordingBusy: Bool {
        guard usesHelperApp else { return fallbackRecorder.isBusy }
        recordLock.lock()
        defer { recordLock.unlock() }
        return activeSession != nil
    }

    public func recordingSnapshot() -> Recorder.Status {
        guard usesHelperApp else { return fallbackRecorder.snapshot() }
        recordLock.lock()
        defer { recordLock.unlock() }
        return Recorder.Status(
            isRecording: activeSession != nil,
            framesAppended: 0,
            appendFailures: 0,
            outputURL: activeSession?.outputURL ?? lastRecordOutputURL,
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
        guard let session = activeSession else {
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
        guard CaptureHelperWire.writeMessage(request, to: session.fd) else {
            cleanupSession(session, error: "无法向录屏助手发送停止指令")
            throw RecorderError.finishFailed("无法向录屏助手发送停止指令")
        }

        let waited = session.stopSemaphore.wait(timeout: .now() + 35.0)
        guard waited == .success else {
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
        return stopped.stopResult
    }

    public func abandonRecording() {
        fallbackRecorder.abandon()
        recordLock.lock()
        let session = activeSession
        activeSession = nil
        recordLock.unlock()
        guard let session else { return }
        session.lock.lock()
        session.stopRequested = true
        session.lock.unlock()
        Darwin.close(session.fd)
        unlink(session.socketPath)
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
        let (clientFD, socketPath, token) = try launchAndConnectHelper(timeout: min(timeout, 10.0))
        defer {
            Darwin.close(clientFD)
            unlink(socketPath)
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
        if activeSession != nil {
            recordLock.unlock()
            throw RecorderError.writerSetup("已经在录制中")
        }
        lastRecordError = nil
        recordLock.unlock()

        let (clientFD, socketPath, token) = try launchAndConnectHelper(timeout: 10.0)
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
            Darwin.close(clientFD)
            unlink(socketPath)
            throw RecorderError.writerSetup("录屏助手启动无响应")
        }
        guard response.ok, response.recordingStarted == true else {
            Darwin.close(clientFD)
            unlink(socketPath)
            let reason = response.error ?? "录屏助手启动失败"
            recordLock.lock()
            lastRecordError = reason
            recordLock.unlock()
            throw RecorderError.writerSetup(reason)
        }

        // 进入长连接录屏态：取消读取超时，由专属读线程等待 stop 回执或异常中断通知。
        setSocketTimeout(clientFD, seconds: 0)
        let session = ActiveRecordingSession(
            fd: clientFD,
            socketPath: socketPath,
            token: token,
            outputURL: outputURL
        )

        recordLock.lock()
        activeSession = session
        lastRecordOutputURL = outputURL
        lastRecordError = nil
        recordLock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.monitorRecordingSession(session)
        }
    }

    private func monitorRecordingSession(_ session: ActiveRecordingSession) {
        let response = CaptureHelperWire.readMessage(CaptureHelperResponse.self, from: session.fd)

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
            session.stopSemaphore.signal()
        } else if let unexpectedReason {
            let callback = onUnexpectedRecordingStop
            DispatchQueue.main.async {
                callback?(unexpectedReason)
            }
        }
    }

    private func cleanupSession(_ session: ActiveRecordingSession, error: String?) {
        recordLock.lock()
        if activeSession === session {
            activeSession = nil
        }
        if let error {
            lastRecordError = error
        }
        recordLock.unlock()
        Darwin.close(session.fd)
        unlink(session.socketPath)
    }

    private func launchAndConnectHelper(timeout: TimeInterval) throws -> (Int32, String, String) {
        guard let helperURL = helperURLProvider() else {
            throw CaptureError.underlying("找不到独立录屏助手 AuleumCapture.app")
        }
        let socketPath = try makePrivateSocketPath()
        let listenFD = try bindUnixSocket(at: socketPath)
        defer { Darwin.close(listenFD) }

        let token = generateToken()
        let launchErrorBox = LaunchErrorBox()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.createsNewApplicationInstance = true
        config.arguments = ["--socket", socketPath]
        config.environment = ["AULEUM_CAPTURE_TOKEN": token]

        // LaunchServices 派生的助手父进程为 PID 1（launchd），拥有独立 TCC 归属。
        NSWorkspace.shared.openApplication(at: helperURL, configuration: config) { _, error in
            if let error {
                launchErrorBox.set(error)
            }
        }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let err = launchErrorBox.get() {
                unlink(socketPath)
                throw CaptureError.underlying("启动录屏助手失败：\(err.localizedDescription)")
            }
            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let remainingMs = max(10, min(200, Int32(deadline.timeIntervalSinceNow * 1000)))
            let ready = poll(&pfd, 1, remainingMs)
            if ready < 0 {
                if errno == EINTR { continue }
                unlink(socketPath)
                throw CaptureError.underlying("等待录屏助手连接失败（errno=\(errno)）")
            }
            if ready == 0 { continue }

            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                unlink(socketPath)
                throw CaptureError.underlying("接收录屏助手连接失败（errno=\(errno)）")
            }

            // 清除继承的 O_NONBLOCK，设置 CLOEXEC 与 NOSIGPIPE。
            let flags = fcntl(clientFD, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
            }
            _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)
            var noSigPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            guard verifySameUserPeer(clientFD) else {
                Darwin.close(clientFD)
                unlink(socketPath)
                throw CaptureError.underlying("拒绝非当前用户的录屏助手连接")
            }

            return (clientFD, socketPath, token)
        }

        unlink(socketPath)
        if let err = launchErrorBox.get() {
            throw CaptureError.underlying("启动录屏助手失败：\(err.localizedDescription)")
        }
        throw CaptureError.timedOut
    }

    private func makePrivateSocketPath() throws -> String {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("auleum-cap-\(getuid())", isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        let name = "c-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).sock"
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
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

private final class LaunchErrorBox {
    private let lock = NSLock()
    private var error: Error?

    func set(_ error: Error) {
        lock.lock()
        self.error = error
        lock.unlock()
    }

    func get() -> Error? {
        lock.lock()
        defer { lock.unlock() }
        return error
    }
}
