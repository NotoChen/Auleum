import AppKit
import AuleumKit

/// 更新检查、下载和安装的协调器。网络和文件操作都在后台执行，
/// 状态转移全部委托给 `AuleumKit.UpdateStateMachine`（主线程串行驱动）。
final class UpdateController: @unchecked Sendable {
    var onStateChange: ((UpdateState) -> Void)?
    var onInstallScheduled: (() -> Void)?
    var onAudit: ((String, [String: Any]) -> Void)?
    var isBusy: () -> Bool = { false }
    var isAutoCheckEnabled: () -> Bool = { true }
    var isAutoInstallEnabled: () -> Bool = { true }

    let currentVersion: String
    var state: UpdateState { machine.state }

    private var machine: UpdateStateMachine
    private var checkTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var timer: Timer?
    private var initialTimer: Timer?
    private var upToDateResetWorkItem: DispatchWorkItem?
    private var started = false

    private let lastCheckKey = "io.github.notochen.auleum.lastUpdateCheck"
    private let checkInterval: TimeInterval = 6 * 60 * 60
    private let launchCheckDelay: TimeInterval = 8

    init(currentVersion: String) {
        self.currentVersion = currentVersion
        self.machine = UpdateStateMachine(currentVersion: currentVersion)
    }

    deinit {
        checkTask?.cancel()
        downloadTask?.cancel()
        timer?.invalidate()
        initialTimer?.invalidate()
        upToDateResetWorkItem?.cancel()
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
        upToDateResetWorkItem?.cancel()
        upToDateResetWorkItem = nil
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
        guard machine.beginCheck(
            manual: manual,
            autoCheckEnabled: isAutoCheckEnabled()
        ) else {
            if manual { publish() }
            return
        }

        upToDateResetWorkItem?.cancel()
        upToDateResetWorkItem = nil
        publish()
        onAudit?("update_check_started", ["manual": manual])

        checkTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await UpdateChecker.check(
                    currentVersion: self.currentVersion
                )
                guard !Task.isCancelled else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.checkTask = nil
                    // 仅在网络检查真正成功后记录冷却时间，避免离线开机检查把 6 小时周期写死。
                    UserDefaults.standard.set(Date(), forKey: self.lastCheckKey)
                    let action = self.machine.finishCheck(
                        result,
                        manual: manual,
                        isBusy: self.isBusy(),
                        autoInstallEnabled: self.isAutoInstallEnabled()
                    )
                    switch result {
                    case let .upToDate(current, latest):
                        self.onAudit?("update_up_to_date", [
                            "current": current.description,
                            "latest": latest.description,
                            "manual": manual,
                        ])
                        if manual {
                            let item = DispatchWorkItem { [weak self] in
                                guard let self else { return }
                                self.upToDateResetWorkItem = nil
                                if self.machine.dismissUpToDateIfStillCurrent() {
                                    self.publish()
                                }
                            }
                            self.upToDateResetWorkItem = item
                            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: item)
                        }
                    case let .available(found):
                        self.onAudit?("update_available", [
                            "version": found.version.description,
                            "manual": manual,
                        ])
                    }
                    self.publish()
                    self.perform(action)
                }
            } catch {
                guard !Task.isCancelled else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.checkTask = nil
                    self.machine.finishCheckFailure(error.localizedDescription, manual: manual)
                    self.publish()
                    self.onAudit?("update_failed", [
                        "error": error.localizedDescription,
                        "manual": manual,
                    ])
                }
            }
        }
    }

    /// 用户在发现新版本后点击下载/安装。
    func installAvailable(manual: Bool = true) {
        let action = machine.requestInstall(manual: manual, isBusy: isBusy())
        publish()
        perform(action)
    }

    /// 撤幕或录制结束回到空闲时调用：如有已校验的待安装包，立即替换并重启。
    func installIfIdle() {
        let action = machine.installIfIdle(
            isBusy: isBusy(),
            autoInstallEnabled: isAutoInstallEnabled()
        )
        publish()
        perform(action)
    }

    func openReleasePage() {
        guard let url = state.releasePageURL,
              ReleaseURLPolicy.isTrusted(url) else { return }
        NSWorkspace.shared.open(url)
    }

    private var shouldCheckOnLaunch: Bool {
        guard let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date else {
            return true
        }
        return Date().timeIntervalSince(last) >= checkInterval
    }

    private func perform(_ action: UpdateStateMachine.Action) {
        switch action {
        case .none:
            return
        case let .startDownload(release, manual):
            startDownload(release, manual: manual)
        case let .triggerInstall(staged, manual):
            launchInstaller(staged, manual: manual)
        }
    }

    private func startDownload(_ release: UpdateRelease, manual: Bool) {
        guard downloadTask == nil else { return }
        onAudit?("update_download_started", [
            "version": release.version.description,
            "manual": manual,
        ])
        downloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let staged = try await UpdateInstaller.downloadAndStage(release)
                guard !Task.isCancelled else { return }
                DispatchQueue.main.async {
                    self.downloadTask = nil
                    let action = self.machine.finishDownload(
                        staged,
                        manual: manual,
                        isBusy: self.isBusy(),
                        autoInstallEnabled: self.isAutoInstallEnabled()
                    )
                    self.onAudit?("update_staged", [
                        "version": staged.release.version.description,
                        "manual": manual,
                    ])
                    self.publish()
                    self.perform(action)
                }
            } catch {
                guard !Task.isCancelled else { return }
                DispatchQueue.main.async {
                    self.downloadTask = nil
                    self.machine.finishDownloadFailure(error.localizedDescription, manual: manual)
                    self.publish()
                    self.onAudit?("update_failed", [
                        "error": error.localizedDescription,
                        "manual": manual,
                    ])
                }
            }
        }
    }

    private func launchInstaller(_ staged: StagedUpdate, manual: Bool) {
        do {
            try UpdateInstaller.install(staged)
            onAudit?("update_install_started", [
                "version": staged.release.version.description,
                "manual": manual,
            ])
            onInstallScheduled?()
        } catch {
            machine.failInstall(
                error.localizedDescription,
                restoredStaged: staged,
                manual: manual
            )
            publish()
            onAudit?("update_install_failed", [
                "error": error.localizedDescription,
            ])
        }
    }

    private func publish() {
        onStateChange?(state)
    }
}
