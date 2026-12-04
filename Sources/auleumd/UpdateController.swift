import AppKit
import AuleumKit

enum UpdatePhase: Equatable {
    case idle
    case checking
    case upToDate
    case available
    case downloading
    case ready
    case installing
    case failed
}

struct UpdateState: Equatable {
    var phase: UpdatePhase = .idle
    var currentVersion = "0.0.0"
    var latestVersion: String?
    var title: String?
    var notes = ""
    var message: String?
    var releasePageURL: URL?
    var canInstall = false
    var isManual = false
}

/// 更新检查、下载和安装的协调器。网络和文件操作都在后台执行，
/// 状态统一回到主线程；真正退出应用交给 `onInstallScheduled`。
/// 可变状态只在主线程读写，后台任务只负责等待结果后投递回主线程，
/// 因此这里显式承担 Sendable 检查。
final class UpdateController: @unchecked Sendable {
    var onStateChange: ((UpdateState) -> Void)?
    var onInstallScheduled: (() -> Void)?
    var onAudit: ((String, [String: Any]) -> Void)?
    var isBusy: () -> Bool = { false }
    var isAutoCheckEnabled: () -> Bool = { true }
    var isAutoInstallEnabled: () -> Bool = { true }

    let currentVersion: String
    private(set) var state: UpdateState

    private var release: UpdateRelease?
    private var staged: StagedUpdate?
    private var checkTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var timer: Timer?
    private var initialTimer: Timer?
    private var started = false
    private var wantsInstall = false
    /// 已启动安装脚本。此后的检查/下载/再次安装都必须被拒绝，
    /// 否则会把正在退出替换的进程重新写回一个“可更新”状态。
    private var installerLaunched = false

    private let lastCheckKey = "io.github.notochen.auleum.lastUpdateCheck"
    private let checkInterval: TimeInterval = 6 * 60 * 60
    private let launchCheckDelay: TimeInterval = 8

    init(currentVersion: String) {
        self.currentVersion = currentVersion
        state = UpdateState(currentVersion: currentVersion)
    }

    deinit {
        checkTask?.cancel()
        downloadTask?.cancel()
        timer?.invalidate()
        initialTimer?.invalidate()
    }

    func start() {
        guard !started else { return }
        started = true
        DispatchQueue.global(qos: .utility).async {
            UpdateInstaller.cleanupOldUpdates()
        }
        refreshSchedule()
    }

    func stop() {
        checkTask?.cancel()
        checkTask = nil
        downloadTask?.cancel()
        downloadTask = nil
        timer?.invalidate()
        timer = nil
        initialTimer?.invalidate()
        initialTimer = nil
    }

    /// 设置页保存后调用：自动检查开关变化时重建定时器。
    func refreshSchedule() {
        timer?.invalidate()
        timer = nil
        initialTimer?.invalidate()
        initialTimer = nil
        guard isAutoCheckEnabled() else { return }

        if shouldCheckOnLaunch {
            let timer = Timer(timeInterval: launchCheckDelay, repeats: false) {
                [weak self] _ in
                self?.check(manual: false)
            }
            RunLoop.main.add(timer, forMode: .common)
            initialTimer = timer
        }

        let timer = Timer(timeInterval: checkInterval, repeats: true) {
            [weak self] _ in
            self?.check(manual: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func check(manual: Bool) {
        guard !installerLaunched,
              state.phase != .installing,
              downloadTask == nil else { return }
        guard checkTask == nil else {
            if manual {
                state.message = "正在检查更新…"
                publish()
            }
            return
        }
        guard manual || isAutoCheckEnabled() else { return }

        let hadReadyStaged = staged != nil && state.phase == .ready
        UserDefaults.standard.set(Date(), forKey: lastCheckKey)
        if manual || !hadReadyStaged {
            state.phase = .checking
            state.isManual = manual
            state.message = manual ? "正在连接 GitHub…" : nil
            publish()
        }
        onAudit?("update_check_started", ["manual": manual])

        checkTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await UpdateChecker.check(
                    currentVersion: self.currentVersion
                )
                guard !Task.isCancelled else { return }
                DispatchQueue.main.async {
                    self.finishCheck(result, manual: manual)
                    self.checkTask = nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                DispatchQueue.main.async {
                    // 已有校验完成的暂存更新时，自动检查离线失败不要把 .ready 冲成 .idle。
                    let fallbackPhase: UpdatePhase = (self.staged != nil) ? .ready : .idle
                    self.finishFailure(error, manual: manual, phase: fallbackPhase)
                    self.checkTask = nil
                }
            }
        }
    }

    /// 用户在发现新版本后点击下载/安装。
    func installAvailable(manual: Bool = true) {
        guard !installerLaunched, state.phase != .installing else { return }
        if staged != nil {
            wantsInstall = true
            _ = installIfPossible(manual: manual)
            return
        }
        guard release != nil else { return }
        wantsInstall = true
        downloadAndStage(manual: manual)
    }

    /// 撤幕或结束录制后调用：如果已经下载并通过校验，就在空闲时安装。
    func installIfIdle() {
        guard staged != nil, !isBusy() else { return }
        guard isAutoInstallEnabled() || wantsInstall else { return }
        _ = installIfPossible(manual: false)
    }

    func openReleasePage() {
        guard let url = state.releasePageURL else { return }
        NSWorkspace.shared.open(url)
    }

    private var shouldCheckOnLaunch: Bool {
        guard let last = UserDefaults.standard.object(
            forKey: lastCheckKey
        ) as? Date else {
            return true
        }
        return Date().timeIntervalSince(last) >= 60 * 60
    }

    private func finishCheck(
        _ result: UpdateCheckResult,
        manual: Bool
    ) {
        // 检查可能和安装同时进行：安装一旦开始，任何迟到的检查结果都作废。
        guard !installerLaunched, state.phase != .installing else { return }
        switch result {
        case let .upToDate(current, latest):
            release = nil
            staged = nil
            state.phase = .upToDate
            state.latestVersion = latest.description
            state.title = "已是最新版本"
            state.notes = ""
            state.message = "当前 v\(current)，最新 v\(latest)"
            state.releasePageURL = nil
            state.canInstall = false
            state.isManual = manual
            publish()
            onAudit?("update_up_to_date", [
                "current": current.description,
                "latest": latest.description,
                "manual": manual,
            ])
        case let .available(release):
            self.release = release
            // 同一版本的安装包已经下载并校验过：保留 ready 状态，
            // 不能因为一次定时复查就把可安装的包丢掉重新下载。
            if let staged, staged.release.version == release.version {
                finishDownload(staged, manual: manual)
                return
            }
            staged = nil
            state.phase = .available
            state.latestVersion = release.version.description
            state.title = release.title
            state.notes = String(release.notes.prefix(8_000))
            state.message = "发现新版本 v\(release.version)"
            state.releasePageURL = release.pageURL
            state.canInstall = false
            state.isManual = manual
            publish()
            onAudit?("update_available", [
                "version": release.version.description,
                "manual": manual,
            ])
            if isAutoInstallEnabled() {
                wantsInstall = true
                downloadAndStage(manual: manual)
            }
        }
    }

    private func downloadAndStage(manual: Bool) {
        guard !installerLaunched, state.phase != .installing else { return }
        guard downloadTask == nil, let release else { return }
        state.phase = .downloading
        state.isManual = manual
        state.message = "正在下载并校验 v\(release.version)…"
        state.canInstall = false
        publish()
        onAudit?("update_download_started", [
            "version": release.version.description,
            "manual": manual,
        ])

        downloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let package = try await UpdateInstaller.downloadAndStage(release)
                guard !Task.isCancelled else { return }
                DispatchQueue.main.async {
                    self.finishDownload(package, manual: manual)
                    self.downloadTask = nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                DispatchQueue.main.async {
                    self.finishFailure(
                        error,
                        manual: manual,
                        phase: .available
                    )
                    self.downloadTask = nil
                }
            }
        }
    }

    private func finishDownload(
        _ package: StagedUpdate,
        manual: Bool
    ) {
        guard !installerLaunched, state.phase != .installing else { return }
        staged = package
        state.phase = .ready
        state.title = "更新已下载"
        state.message = "v\(package.release.version) 已通过 SHA-256 和签名校验"
        state.canInstall = true
        state.isManual = manual
        publish()
        onAudit?("update_ready", [
            "version": package.release.version.description,
            "manual": manual,
        ])

        guard wantsInstall || isAutoInstallEnabled() else { return }
        if isBusy() {
            state.message = "更新已就绪；幕帘关闭或录制结束后自动安装"
            publish()
            return
        }
        _ = installIfPossible(manual: manual)
    }

    @discardableResult
    private func installIfPossible(manual: Bool) -> Bool {
        // 安装脚本一旦启动就不可逆；重复调用会让 onInstallScheduled
        // 在进程退出过程中再次触发 teardown。
        guard !installerLaunched, state.phase != .installing else { return false }
        guard let staged else {
            state.message = "更新还没有下载完成"
            state.phase = .failed
            publish()
            return false
        }
        guard !isBusy() else {
            state.phase = .ready
            state.canInstall = true
            state.message = "幕帘开启或正在录制，结束后自动安装"
            state.isManual = manual
            publish()
            return false
        }

        do {
            _ = try UpdateInstaller.install(staged)
            installerLaunched = true
            self.staged = nil
            state.phase = .installing
            state.canInstall = false
            state.message = "正在安装并重启…"
            state.isManual = manual
            publish()
            onAudit?("update_install_started", [
                "version": staged.release.version.description,
                "manual": manual,
            ])
            onInstallScheduled?()
            return true
        } catch {
            state.phase = .failed
            state.message = error.localizedDescription
            state.canInstall = true
            state.isManual = manual
            publish()
            onAudit?("update_install_failed", [
                "error": error.localizedDescription,
            ])
            return false
        }
    }

    private func finishFailure(
        _ error: Error,
        manual: Bool,
        phase: UpdatePhase
    ) {
        if !manual, phase == .ready, staged != nil {
            // 保留已就绪安装包状态，只写审计不覆盖用户可见的安装按钮。
            onAudit?("update_failed", [
                "error": error.localizedDescription,
                "manual": manual,
            ])
            return
        }
        state.phase = manual ? .failed : phase
        state.isManual = manual
        state.message = error.localizedDescription
        publish()
        onAudit?("update_failed", [
            "error": error.localizedDescription,
            "manual": manual,
        ])
    }

    private func publish() {
        onStateChange?(state)
    }
}
