import AppKit
import AuleumKit

struct DashboardSnapshot {
    var veilState: AuleumState
    var authMethod: AuthMethod?
    var degradedReason: String?
    var recording: Bool
    var hotkey: String
    var elapsed: String
    var scene: AuleumScene?
    var sceneMinutes: [AuleumScene: Int]
    var sceneHotkeys: [AuleumScene: String]
    var protectionRemaining: String?
    var hasAccessibility: Bool
    var hasScreenRecording: Bool
    var version: String
    var update = UpdateState()
    var remoteMode = false
    var remoteModeSource = "disabled"
    var remoteTools: [String] = []
    var remoteCompatibilityEnabled = false
    var sessionSummary: AuditLog.SessionSummary?
    var coveredDisplayCount = 0
    var totalDisplayCount = 0

    var permissionsReady: Bool {
        hasAccessibility && hasScreenRecording
    }
}

struct DashboardActions {
    let toggle: () -> Void
    let activateScene: (AuleumScene) -> Void
    let quickProtect: (Int) -> Void
    let stopRecording: () -> Void
    let permissions: () -> Void
    let settings: () -> Void
    let quit: () -> Void
    var checkForUpdates: () -> Void = {}
    var installUpdate: () -> Void = {}
    var toggleRemoteMode: () -> Void = {}
}

final class StatusPopoverController: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let actions: DashboardActions
    private var dashboard: DashboardViewController!
    private var lastContentSize: NSSize?

    init(provider: @escaping () -> DashboardSnapshot,
         actions: DashboardActions) {
        self.actions = actions
        super.init()

        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 420, height: 360)
        popover.delegate = self
        let wrapped = DashboardActions(
            toggle: { [weak self] in
                guard let self else { return }
                self.perform(self.actions.toggle)
            },
            activateScene: { [weak self] scene in
                guard let self else { return }
                self.perform { self.actions.activateScene(scene) }
            },
            quickProtect: { [weak self] minutes in
                guard let self else { return }
                self.perform { self.actions.quickProtect(minutes) }
            },
            stopRecording: { [weak self] in
                guard let self else { return }
                self.perform(self.actions.stopRecording)
            },
            permissions: { [weak self] in
                guard let self else { return }
                self.perform(self.actions.permissions)
            },
            settings: { [weak self] in
                guard let self else { return }
                self.perform(self.actions.settings)
            },
            quit: { [weak self] in
                guard let self else { return }
                self.perform(self.actions.quit)
            },
            checkForUpdates: { [weak self] in
                guard let self else { return }
                // 检查更新与切换远程兼容为就地反馈动作，保持弹窗打开以便用户直接看到结果。
                self.actions.checkForUpdates()
                self.dashboard.refreshNow()
            },
            installUpdate: { [weak self] in
                guard let self else { return }
                self.perform(self.actions.installUpdate)
            },
            toggleRemoteMode: { [weak self] in
                guard let self else { return }
                self.actions.toggleRemoteMode()
                self.dashboard.refreshNow()
            }
        )
        dashboard = DashboardViewController(provider: provider, actions: wrapped)
        dashboard.onPreferredSizeChange = { [weak self] in
            guard let self, self.popover.isShown else { return }
            self.applyPreferredSizeIfNeeded()
        }
        popover.contentViewController = dashboard
    }

    var isShown: Bool {
        popover.isShown
    }

    func toggle(relativeTo button: NSStatusBarButton) {
        if popover.isShown {
            close()
            return
        }
        dashboard.start()
        applyPreferredSizeIfNeeded()
        popover.show(
            relativeTo: button.bounds,
            of: button,
            preferredEdge: .minY
        )
        popover.contentViewController?.view.window?.makeKey()
    }

    func close() {
        popover.performClose(nil)
    }

    func refreshIfShown() {
        guard popover.isShown else { return }
        dashboard.refreshNow()
    }

    func popoverDidClose(_ notification: Notification) {
        dashboard.stop()
    }

    private func applyPreferredSizeIfNeeded() {
        let size = dashboard.preferredPopoverSize
        guard size != lastContentSize else { return }
        lastContentSize = size
        popover.contentSize = size
    }

    private func perform(_ action: @escaping () -> Void) {
        close()
        DispatchQueue.main.async {
            action()
        }
    }
}

final class DashboardViewController: NSViewController {
    private let provider: () -> DashboardSnapshot
    private let actions: DashboardActions
    private var timer: Timer?
    private var snapshot: DashboardSnapshot?
    var onPreferredSizeChange: (() -> Void)?

    private let statusPill = AuleumStatusPillView(text: "待命", color: AuleumTheme.secondaryInk)
    private let hero = DashboardHeroView()
    private let degradedCard = DashboardDegradedCard()
    private let updateCard = DashboardUpdateCard()
    private let remoteCard = DashboardRemoteCard()
    private let quickPanel = DashboardQuickPanel()
    private let statsStrip = DashboardStatsStrip()
    private let permissionCard = DashboardPermissionCard()
    private let versionLabel = NSTextField(labelWithString: "")
    private let updateButton = AuleumIconButton(
        symbol: "arrow.triangle.2.circlepath",
        accessibilityLabel: "检查更新",
        target: nil,
        action: nil
    )

    init(provider: @escaping () -> DashboardSnapshot,
         actions: DashboardActions) {
        self.provider = provider
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 640))
        root.addSubview(AuleumBackdropView())
        root.subviews[0].translatesAutoresizingMaskIntoConstraints = false

        let icon = AuleumBrandIconView(size: 31)
        let brandName = AuleumBrand.displayName
        let name = NSTextField(labelWithString: brandName)
        name.attributedStringValue = NSAttributedString(
            string: brandName,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13.5, weight: .bold),
                .kern: 0.4,
                .foregroundColor: AuleumTheme.ink,
            ]
        )
        let subtitle = NSTextField(labelWithString: "可见性开关")
        subtitle.font = .systemFont(ofSize: 9)
        subtitle.textColor = AuleumTheme.tertiaryInk
        let brandText = AuleumTheme.stack([name, subtitle], spacing: 1)
        let quitButton = AuleumIconButton(
            symbol: "power",
            accessibilityLabel: "退出\(brandName)",
            target: self,
            action: #selector(quitClicked)
        )
        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = AuleumTheme.stack(
            [icon, brandText, headerSpacer, statusPill, quitButton],
            orientation: .horizontal,
            spacing: 11,
            alignment: .centerY
        )

        hero.onToggle = { [weak self] in
            self?.actions.toggle()
        }
        hero.onStopRecording = { [weak self] in
            self?.actions.stopRecording()
        }
        quickPanel.onScene = { [weak self] scene in
            self?.actions.activateScene(scene)
        }
        quickPanel.onMinutes = { [weak self] minutes in
            self?.actions.quickProtect(minutes)
        }

        permissionCard.onOpen = { [weak self] in
            self?.actions.permissions()
        }
        updateCard.onCheck = { [weak self] in
            self?.actions.checkForUpdates()
        }
        updateCard.onInstall = { [weak self] in
            self?.actions.installUpdate()
        }
        remoteCard.onToggle = { [weak self] in
            self?.actions.toggleRemoteMode()
        }
        updateButton.target = self
        updateButton.action = #selector(checkUpdatesClicked)

        let contentStack = NSStackView()
        contentStack.orientation = .vertical
        contentStack.spacing = 14
        contentStack.alignment = .leading
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        degradedCard.isHidden = true
        updateCard.isHidden = true
        let contentViews: [NSView] = [
            hero,
            degradedCard,
            updateCard,
            remoteCard,
            quickPanel,
            statsStrip,
            permissionCard,
        ]
        for view in contentViews {
            contentStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }

        let document = DashboardFlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(contentStack)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let footerDivider = AuleumDividerView()
        let settingsButton = AuleumButton(
            title: "设置",
            symbol: "slider.horizontal.3",
            style: .secondary,
            target: self,
            action: #selector(settingsClicked)
        )
        versionLabel.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        versionLabel.textColor = AuleumTheme.tertiaryInk
        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = AuleumTheme.stack(
            [settingsButton, updateButton, footerSpacer, versionLabel],
            orientation: .horizontal,
            spacing: 8,
            alignment: .centerY
        )

        root.addSubview(header)
        root.addSubview(scroll)
        root.addSubview(footerDivider)
        root.addSubview(footer)
        header.translatesAutoresizingMaskIntoConstraints = false
        footerDivider.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            root.subviews[0].leadingAnchor.constraint(equalTo: root.leadingAnchor),
            root.subviews[0].trailingAnchor.constraint(equalTo: root.trailingAnchor),
            root.subviews[0].topAnchor.constraint(equalTo: root.topAnchor),
            root.subviews[0].bottomAnchor.constraint(equalTo: root.bottomAnchor),

            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),

            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            scroll.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -12),

            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),

            contentStack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: document.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor),

            footerDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            footerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            footerDivider.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])
        view = root
    }

    func start() {
        update()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.update()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refreshNow() {
        update()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    var preferredPopoverSize: NSSize {
        guard let snapshot else {
            return NSSize(width: 420, height: 560)
        }
        let base: CGFloat = snapshot.veilState.isOn ? 450 : 540
        let missingPermissions: CGFloat = snapshot.permissionsReady ? 0 : 84
        let degraded: CGFloat = snapshot.degradedReason == nil ? 0 : 68
        let update: CGFloat = updateCard.isHidden ? 0 : 84
        let remote: CGFloat = remoteCard.isHidden ? 0 : 62
        let stats: CGFloat = statsStrip.isHidden ? 0 : 40
        let computed = base + missingPermissions + degraded + update + remote + stats
        let maxHeight = (NSScreen.main?.visibleFrame.height ?? 800) - 80
        return NSSize(
            width: 420,
            height: min(computed, max(460, min(maxHeight, 700)))
        )
    }

    private func update() {
        let snapshot = provider()
        self.snapshot = snapshot
        statusPill.update(text: stateLabel(snapshot), color: stateColor(snapshot))
        hero.update(snapshot: snapshot)
        degradedCard.update(reason: snapshot.degradedReason)
        degradedCard.isHidden = snapshot.degradedReason == nil
        updateCard.update(state: snapshot.update)
        updateCard.isHidden = updateCard.isHiddenState
        remoteCard.update(snapshot: snapshot)
        remoteCard.isHidden = !snapshot.remoteCompatibilityEnabled
        updateButton.isEnabled = snapshot.update.phase != .checking
            && snapshot.update.phase != .downloading
            && snapshot.update.phase != .installing
        updateButton.toolTip = snapshot.update.phase == .failed
            ? "更新检查失败，点击重试"
            : "检查更新"
        quickPanel.update(snapshot: snapshot)
        statsStrip.update(summary: snapshot.sessionSummary)
        statsStrip.isHidden = snapshot.sessionSummary == nil
        permissionCard.update(
            hasAccessibility: snapshot.hasAccessibility,
            hasScreenRecording: snapshot.hasScreenRecording
        )
        permissionCard.isHidden = snapshot.permissionsReady
        versionLabel.stringValue = "v\(snapshot.version)"
        onPreferredSizeChange?()
    }

    private func stateLabel(_ snapshot: DashboardSnapshot) -> String {
        switch snapshot.veilState {
        case .idle: return snapshot.recording ? "录制中" : "待命"
        case .active: return "已遮挡"
        case .authenticating: return "验证中"
        }
    }

    private func stateColor(_ snapshot: DashboardSnapshot) -> NSColor {
        switch snapshot.veilState {
        case .idle: return snapshot.recording ? AuleumTheme.danger : AuleumTheme.secondaryInk
        case .active: return snapshot.degradedReason == nil
            ? AuleumTheme.accent
            : AuleumTheme.warning
        case .authenticating: return AuleumTheme.warning
        }
    }

    @objc private func quitClicked() {
        actions.quit()
    }

    @objc private func settingsClicked() {
        actions.settings()
    }

    @objc private func checkUpdatesClicked() {
        actions.checkForUpdates()
    }

}
