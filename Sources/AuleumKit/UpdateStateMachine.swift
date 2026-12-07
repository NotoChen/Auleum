import Foundation

public enum UpdatePhase: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case available
    case downloading
    case ready
    case installing
    case failed
}

public struct UpdateState: Equatable, Sendable {
    public var phase: UpdatePhase = .idle
    public var currentVersion: String = ""
    public var latestVersion: String?
    public var title: String?
    public var notes: String = ""
    public var message: String?
    public var releasePageURL: URL?
    public var canInstall: Bool = false
    public var isManual: Bool = false

    public init(
        phase: UpdatePhase = .idle,
        currentVersion: String = "",
        latestVersion: String? = nil,
        title: String? = nil,
        notes: String = "",
        message: String? = nil,
        releasePageURL: URL? = nil,
        canInstall: Bool = false,
        isManual: Bool = false
    ) {
        self.phase = phase
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.title = title
        self.notes = notes
        self.message = message
        self.releasePageURL = releasePageURL
        self.canInstall = canInstall
        self.isManual = isManual
    }
}

/// 更新控制器的纯状态机：脱离 Timer/Task/AppKit，便于直接单测全部边界转移。
public struct UpdateStateMachine: Sendable {
    public enum Action: Sendable {
        case none
        case startDownload(UpdateRelease, manual: Bool)
        case triggerInstall(StagedUpdate, manual: Bool)
    }

    public private(set) var state: UpdateState
    public private(set) var release: UpdateRelease?
    public private(set) var staged: StagedUpdate?
    public private(set) var wantsInstall = false
    public private(set) var installerLaunched = false
    public private(set) var isChecking = false
    public private(set) var isDownloading = false

    public init(currentVersion: String) {
        self.state = UpdateState(currentVersion: currentVersion)
    }

    public mutating func beginCheck(manual: Bool, autoCheckEnabled: Bool) -> Bool {
        guard !installerLaunched, state.phase != .installing, !isDownloading else { return false }
        if isChecking {
            if manual {
                state.message = "正在检查更新…"
            }
            return false
        }
        guard manual || autoCheckEnabled else { return false }

        isChecking = true
        let hadReadyStaged = staged != nil && state.phase == .ready
        if manual || !hadReadyStaged {
            state.phase = .checking
            state.isManual = manual
            state.message = manual ? "正在连接 GitHub…" : nil
        }
        return true
    }

    public mutating func finishCheck(
        _ result: UpdateCheckResult,
        manual: Bool,
        isBusy: Bool,
        autoInstallEnabled: Bool
    ) -> Action {
        isChecking = false
        guard !installerLaunched, state.phase != .installing else { return .none }
        switch result {
        case let .upToDate(current, latest):
            release = nil
            staged = nil
            wantsInstall = false
            state.phase = .upToDate
            state.latestVersion = latest.description
            state.title = "已是最新版本"
            state.notes = ""
            state.message = "当前 v\(current)，最新 v\(latest)"
            state.releasePageURL = nil
            state.canInstall = false
            state.isManual = manual
            return .none

        case let .available(found):
            release = found
            let alreadyStaged = staged?.release.version == found.version
            if !alreadyStaged {
                staged = nil
            }
            state.latestVersion = found.version.description
            state.title = found.title
            state.notes = found.notes
            state.releasePageURL = found.pageURL
            state.canInstall = true
            state.isManual = manual

            if alreadyStaged, let ready = staged {
                state.phase = .ready
                state.message = "已下载并校验，可安装"
                if !isBusy, (wantsInstall || autoInstallEnabled) {
                    return beginInstall(ready, manual: manual)
                }
                return .none
            }

            state.phase = .available
            state.message = "发现新版本 v\(found.version)"
            if autoInstallEnabled, !isDownloading {
                return beginDownload(found, manual: manual)
            }
            return .none
        }
    }

    public mutating func finishCheckFailure(_ errorMessage: String, manual: Bool) {
        isChecking = false
        guard !installerLaunched, state.phase != .installing else { return }
        if !manual, staged != nil {
            // 离线自动复查失败不覆盖已经就绪的安装包。
            state.phase = .ready
            state.canInstall = true
            return
        }
        state.phase = manual ? .failed : .idle
        state.isManual = manual
        state.message = errorMessage
    }

    public mutating func requestInstall(manual: Bool, isBusy: Bool) -> Action {
        guard !installerLaunched, state.phase != .installing else { return .none }
        wantsInstall = true
        if let staged {
            if isBusy {
                state.phase = .ready
                state.message = "已下载并校验，退出幕帘后自动安装"
                state.canInstall = true
                state.isManual = manual
                return .none
            }
            return beginInstall(staged, manual: manual)
        }
        guard let release, !isDownloading else { return .none }
        return beginDownload(release, manual: manual)
    }

    private mutating func beginDownload(_ target: UpdateRelease, manual: Bool) -> Action {
        guard !installerLaunched, !isDownloading else { return .none }
        isDownloading = true
        state.phase = .downloading
        state.latestVersion = target.version.description
        state.title = target.title
        state.notes = target.notes
        state.releasePageURL = target.pageURL
        state.message = "正在下载并校验 v\(target.version)…"
        state.canInstall = false
        state.isManual = manual
        return .startDownload(target, manual: manual)
    }

    public mutating func finishDownload(
        _ stagedUpdate: StagedUpdate,
        manual: Bool,
        isBusy: Bool,
        autoInstallEnabled: Bool
    ) -> Action {
        isDownloading = false
        guard !installerLaunched, state.phase != .installing else { return .none }
        staged = stagedUpdate
        state.phase = .ready
        state.latestVersion = stagedUpdate.release.version.description
        state.title = stagedUpdate.release.title
        state.notes = stagedUpdate.release.notes
        state.releasePageURL = stagedUpdate.release.pageURL
        state.canInstall = true
        state.isManual = manual
        state.message = isBusy
            ? "已下载并校验，退出幕帘后自动安装"
            : "已下载并校验，准备安装"
        if !isBusy, (wantsInstall || autoInstallEnabled) {
            return beginInstall(stagedUpdate, manual: manual)
        }
        return .none
    }

    public mutating func finishDownloadFailure(_ errorMessage: String, manual: Bool) {
        isDownloading = false
        guard !installerLaunched, state.phase != .installing else { return }
        state.phase = manual ? .failed : .available
        state.canInstall = release != nil
        state.isManual = manual
        state.message = errorMessage
    }

    public mutating func installIfIdle(isBusy: Bool, autoInstallEnabled: Bool) -> Action {
        guard !installerLaunched,
              state.phase != .installing,
              !isBusy,
              let staged,
              wantsInstall || autoInstallEnabled else {
            return .none
        }
        return beginInstall(staged, manual: wantsInstall)
    }

    private mutating func beginInstall(_ stagedUpdate: StagedUpdate, manual: Bool) -> Action {
        guard !installerLaunched else { return .none }
        installerLaunched = true
        wantsInstall = false
        staged = nil
        state.phase = .installing
        state.canInstall = false
        state.isManual = manual
        state.message = "正在替换应用并重启…"
        return .triggerInstall(stagedUpdate, manual: manual)
    }

    public mutating func failInstall(_ errorMessage: String, restoredStaged: StagedUpdate, manual: Bool) {
        installerLaunched = false
        staged = restoredStaged
        state.phase = .failed
        state.canInstall = true
        state.isManual = manual
        state.message = errorMessage
    }

    /// 手动检查结果为 `.upToDate` 展示数秒后自动收起，避免永久占住状态面板高度。
    public mutating func dismissUpToDateIfStillCurrent() -> Bool {
        guard state.phase == .upToDate, state.isManual else { return false }
        state.isManual = false
        return true
    }
}
