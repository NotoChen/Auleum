import AppKit
import AuleumKit

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    var onSave: ((AuleumConfig) -> Void)?
    var onOpenPermissions: (() -> Void)?
    var onAudit: ((String, [String: Any]) -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onInstallUpdate: (() -> Void)?
    var onOpenUpdateRelease: (() -> Void)?
    /// 关闭开机自启、且当前进程正被 launchd 托管：需要上层在安全时机
    /// 正常退出，launchd 才会真正卸载这个 job。
    var onDisableLaunchAtLogin: (() -> Void)?
    /// 录制快捷键的开始/结束：期间必须暂停全局和场景快捷键，
    /// 否则按下的组合会被 CGEventTap 消费，甚至直接起幕。
    var onHotkeyRecordingChanged: ((Bool) -> Void)?

    var config: AuleumConfig
    var selectedPage: SettingsPage = .general
    var pages: [SettingsPage: NSView] = [:]
    var navRows: [SettingsPage: AuleumNavRow] = [:]
    var permissionTimer: Timer?
    var keyboardMonitor: Any?
    var hasLoadedValues = false
    var hasAccessibility = Permissions.hasAccessibility()
    var hasScreenRecording = Permissions.hasScreenRecording()
    var excludedDisplayUUIDs: Set<String> = []
    var displaySwitches: [(uuid: String, toggle: NSSwitch)] = []
    let displaysStack = NSStackView()

    let headerTitle = NSTextField(labelWithString: "")
    let headerPill = AuleumStatusPillView(text: "未完成", color: AuleumTheme.danger)
    let sidebarPill = AuleumStatusPillView(text: "需要授权", color: AuleumTheme.warning)
    let pageHost = NSView()
    let scrollView = NSScrollView()
    let footerNote = NSTextField(
        labelWithString: "保存后立即生效，不需要重开\(AuleumBrand.displayName)。"
    )
    let cancelButton = AuleumButton(
        title: "取消",
        style: .secondary,
        target: nil,
        action: nil
    )
    let saveButton = AuleumButton(
        title: "保存",
        style: .primary,
        target: nil,
        action: nil
    )

    let doubleField = AuleumNumberField(
        value: 0.7,
        suffix: "秒",
        range: 0.3...1.5
    )
    let holdField = AuleumNumberField(
        value: 2.0,
        suffix: "秒",
        range: 1...5
    )
    let colorWell = NSColorWell()
    let hideCursorSwitch = NSSwitch()
    let showMenuBarCountdownSwitch = NSSwitch()
    let passwordFallbackSwitch = NSSwitch()
    let cliStatusLabel = NSTextField(wrappingLabelWithString: "")
    let cliActionButton = AuleumButton(
        title: "安装 CLI",
        symbol: "terminal",
        style: .secondary,
        target: nil,
        action: nil
    )
    let remoteCompatibilitySwitch = NSSwitch()
    let remoteAutoSwitch = NSSwitch()
    let remoteActivateOnInputOnlySwitch = NSSwitch()
    let launchAtLoginSwitch = NSSwitch()
    var launchAtLoginInitial = false
    let autoUpdateCheckSwitch = NSSwitch()
    let autoUpdateInstallSwitch = NSSwitch()
    let updateVersionLabel = NSTextField(labelWithString: "")
    let updateLatestLabel = NSTextField(labelWithString: "")
    let updateStatusLabel = NSTextField(wrappingLabelWithString: "")
    let updateNotesLabel = NSTextField(wrappingLabelWithString: "")
    var updateNotesCard: AuleumCardView?
    let updateCheckButton = AuleumButton(
        title: "检查更新",
        symbol: "arrow.triangle.2.circlepath",
        style: .secondary,
        target: nil,
        action: nil
    )
    let updateInstallButton = AuleumButton(
        title: "下载并安装",
        symbol: "arrow.down.circle.fill",
        style: .primary,
        target: nil,
        action: nil
    )
    let updateReleaseButton = AuleumButton(
        title: "打开发布页",
        symbol: "safari",
        style: .secondary,
        target: nil,
        action: nil
    )
    var currentUpdateState = UpdateState()
    let clamshellSwitch = NSSwitch()
    let idleSwitch = NSSwitch()
    let idleMinutesField = AuleumNumberField(
        value: 10,
        suffix: "分钟",
        range: 1...1440,
        decimalPlaces: 0
    )
    let scheduleSwitch = NSSwitch()
    let scheduleStartPicker = NSDatePicker()
    let scheduleEndPicker = NSDatePicker()
    let scheduleAutoExitSwitch = NSSwitch()
    let protectionMinutesField = AuleumNumberField(
        value: 0,
        suffix: "分钟",
        range: 0...1440,
        decimalPlaces: 0
    )
    var sceneProfiles: [AuleumScene: AuleumSceneProfile] = Dictionary(
        uniqueKeysWithValues: AuleumScene.allCases.map {
            ($0, $0.defaultProfile)
        }
    )
    var sceneHotkeys: [AuleumScene: SceneHotkey] = [:]
    var selectedScene: AuleumScene = .away
    let sceneSelector = NSSegmentedControl()
    let sceneDetailLabel = NSTextField(labelWithString: "")
    let sceneResetButton = AuleumButton(
        title: "恢复默认",
        style: .secondary,
        target: nil,
        action: nil
    )
    let sceneMinuteField = AuleumNumberField(
        value: 120,
        suffix: "分钟",
        range: 0...1440,
        decimalPlaces: 0
    )
    var weekdayButtons: [NSButton] = []
    let accessibilityRow = PermissionStateRowView(
        symbol: "keyboard",
        title: "设备控制和数据访问",
        detail: "拦截物理键鼠与 Esc 手势。",
        granted: false
    )
    let screenRecordingRow = PermissionStateRowView(
        symbol: "rectangle.dashed.badge.record",
        title: "录屏与系统录音",
        detail: "仅供 Agent 截图和录屏。",
        granted: false
    )
    let permissionActionButton = AuleumButton(
        title: "打开系统设置",
        symbol: "gearshape",
        style: .primary,
        target: nil,
        action: nil
    )
    let diagnosticsDisplaysValue = NSTextField(labelWithString: "")
    let diagnosticsHotkeyValue = NSTextField(labelWithString: "")
    let diagnosticsModeValue = NSTextField(labelWithString: "")
    let diagnosticsRemoteValue = NSTextField(labelWithString: "")

    var numberFields: [AuleumNumberField] {
        [
            doubleField,
            holdField,
            idleMinutesField,
            protectionMinutesField,
            sceneMinuteField,
        ]
    }

    lazy var hotkeyButton = HotkeyRecorderButton(
        binding: HotkeyBinding(
            keyCode: config.hotkeyKeyCode,
            modifiers: CGEventFlags(rawValue: config.hotkeyModifiers)
        )
    )
    lazy var sceneHotkeyButton = HotkeyRecorderButton(
        binding: config.sceneHotkey(for: .away).binding
    )

    init(config: AuleumConfig) {
        self.config = config
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 820),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        AuleumWindowChrome.apply(to: window, title: "\(AuleumBrand.displayName) 设置")
        window.minSize = NSSize(width: 820, height: 620)
        AuleumWindowChrome.centerOnActiveScreen(window)
        super.init(window: window)
        window.delegate = self
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func reloadExternalConfig(_ latest: AuleumConfig) {
        guard !hasUnsavedChanges else { return }
        config = latest
        hasLoadedValues = false
    }

    func show() {
        // 没有未保存修改时重新读取一次配置：设置可能在别处（控制面、
        // 场景保存、自启变更、手工编辑 config.json）被改过，旧值会让页面显示与实际不一致。
        if !hasLoadedValues || !hasUnsavedChanges {
            loadValues()
            hasLoadedValues = true
        }
        refreshDisplays()
        refreshPermissions(forceHelper: selectedPage == .permissions)
        updatePermissionPollingState()
        updateDirtyState()
        startKeyboardMonitor()
        if let window {
            AuleumWindowChrome.centerOnActiveScreen(window)
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func hide() {
        dismissWindow()
    }

#if DEBUG
    func previewSelectPage(_ index: Int) {
        let pages = SettingsPage.allCases
        guard pages.indices.contains(index) else { return }
        select(pages[index])
    }

    func previewSelectScene(_ scene: AuleumScene) {
        selectedScene = scene
        loadSelectedScene()
    }

    func previewSetDirty() {
        doubleField.value += 0.1
        updateDirtyState()
    }
#endif

    func windowWillClose(_ notification: Notification) {
        stopPermissionPolling()
        stopKeyboardMonitor()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        requestClose()
        return false
    }

    func requestClose() {
        guard hasUnsavedChanges else {
            dismissWindow()
            return
        }
        let alert = NSAlert()
        alert.messageText = "保存对设置的更改？"
        alert.informativeText = "不保存会丢失当前修改。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "不保存")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if persistChanges() {
                dismissWindow()
            }
        case .alertSecondButtonReturn:
            loadValues()
            dismissWindow()
        default:
            break
        }
    }

    deinit {
        stopPermissionPolling()
        stopKeyboardMonitor()
    }

    private func buildUI() {
        guard let window else { return }
        let root = NSView()
        root.wantsLayer = true
        root.addSubview(AuleumBackdropView())
        root.subviews[0].translatesAutoresizingMaskIntoConstraints = false

        let sidebar = buildSidebar()
        root.addSubview(sidebar)
        sidebar.translatesAutoresizingMaskIntoConstraints = false

        let sidebarDivider = NSView()
        sidebarDivider.wantsLayer = true
        sidebarDivider.layer?.backgroundColor = NSColor.separatorColor.cgColor
        root.addSubview(sidebarDivider)
        sidebarDivider.translatesAutoresizingMaskIntoConstraints = false

        let detail = buildDetail()
        root.addSubview(detail)
        detail.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            root.subviews[0].leadingAnchor.constraint(equalTo: root.leadingAnchor),
            root.subviews[0].trailingAnchor.constraint(equalTo: root.trailingAnchor),
            root.subviews[0].topAnchor.constraint(equalTo: root.topAnchor),
            root.subviews[0].bottomAnchor.constraint(equalTo: root.bottomAnchor),

            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 210),

            sidebarDivider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarDivider.topAnchor.constraint(equalTo: root.topAnchor),
            sidebarDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebarDivider.widthAnchor.constraint(equalToConstant: 0.7),

            detail.leadingAnchor.constraint(equalTo: sidebarDivider.trailingAnchor),
            detail.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            detail.topAnchor.constraint(equalTo: root.topAnchor),
            detail.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        for recorder in [hotkeyButton, sceneHotkeyButton] {
            recorder.onRecordingStateChange = { [weak self] _ in
                guard let self else { return }
                self.onHotkeyRecordingChanged?(
                    self.hotkeyButton.isRecording
                        || self.sceneHotkeyButton.isRecording
                )
            }
        }
        pages = [
            .general: makeGeneralPage(),
            .automation: makeAutomationPage(),
            .scenes: makeScenesPage(),
            .updates: makeUpdatesPage(),
            .permissions: makePermissionPage(),
            .diagnostics: makeDiagnosticsPage(),
        ]
        window.contentView = root
        for field in numberFields where field !== sceneMinuteField {
            field.onChange = { [weak self] in
                self?.updateDirtyState()
            }
        }
        select(.general)
    }

    private func buildSidebar() -> NSView {
        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.blendingMode = .withinWindow
        sidebar.state = .followsWindowActiveState

        let icon = AuleumBrandIconView(size: 38)
        let brandName = AuleumBrand.displayName
        let name = NSTextField(labelWithString: brandName)
        name.font = .systemFont(ofSize: 14, weight: .bold)
        name.attributedStringValue = NSAttributedString(
            string: brandName,
            attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .bold),
                .kern: 0.4,
                .foregroundColor: AuleumTheme.ink,
            ]
        )
        let subtitle = NSTextField(labelWithString: "可见性开关")
        subtitle.font = .systemFont(ofSize: 10)
        subtitle.textColor = AuleumTheme.secondaryInk
        let brandText = AuleumTheme.stack([name, subtitle], spacing: 1)
        let brand = AuleumTheme.stack(
            [icon, brandText],
            orientation: .horizontal,
            spacing: 13,
            alignment: .centerY
        )

        let nav = NSStackView()
        nav.orientation = .vertical
        nav.spacing = 5
        nav.alignment = .leading
        nav.translatesAutoresizingMaskIntoConstraints = false
        for page in SettingsPage.allCases {
            let row = AuleumNavRow(symbol: page.symbol, title: page.title)
            row.onClick = { [weak self] in self?.select(page) }
            navRows[page] = row
            nav.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: nav.widthAnchor).isActive = true
        }
        for (index, page) in SettingsPage.allCases.enumerated() {
            navRows[page]?.toolTip = "\(page.title)（⌘\(index + 1)）"
        }

        let version = NSTextField(labelWithString: "\(AuleumBrand.displayName) \(Self.version)")
        version.font = .monospacedSystemFont(ofSize: 9.5, weight: .regular)
        version.textColor = AuleumTheme.tertiaryInk
        let footer = AuleumTheme.stack([sidebarPill, version], spacing: 10)

        sidebar.addSubview(brand)
        sidebar.addSubview(nav)
        sidebar.addSubview(footer)
        brand.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            brand.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 22),
            brand.trailingAnchor.constraint(lessThanOrEqualTo: sidebar.trailingAnchor, constant: -16),
            brand.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 46),

            nav.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 14),
            nav.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -14),
            nav.topAnchor.constraint(equalTo: brand.bottomAnchor, constant: 30),

            footer.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 22),
            footer.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -24),
        ])
        return sidebar
    }

    private func buildDetail() -> NSView {
        let detail = NSView()

        headerTitle.font = .systemFont(ofSize: 22, weight: .semibold)
        headerTitle.textColor = AuleumTheme.ink

        detail.addSubview(headerTitle)
        detail.addSubview(headerPill)
        detail.addSubview(scrollView)
        headerTitle.translatesAutoresizingMaskIntoConstraints = false
        headerPill.translatesAutoresizingMaskIntoConstraints = false

        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(pageHost)
        pageHost.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document

        let footerDivider = AuleumDividerView()
        footerNote.font = .systemFont(ofSize: 9.5)
        footerNote.textColor = AuleumTheme.tertiaryInk
        footerNote.lineBreakMode = .byTruncatingTail
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.toolTip = "放弃未保存的修改"
        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        saveButton.toolTip = "保存设置（⌘S）"
        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footerButtons = AuleumTheme.stack(
            [footerNote, footerSpacer, cancelButton, saveButton],
            orientation: .horizontal,
            spacing: 10,
            alignment: .centerY
        )
        detail.addSubview(footerDivider)
        detail.addSubview(footerButtons)
        footerDivider.translatesAutoresizingMaskIntoConstraints = false
        footerButtons.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            headerTitle.leadingAnchor.constraint(equalTo: detail.leadingAnchor, constant: 32),
            headerTitle.topAnchor.constraint(equalTo: detail.topAnchor, constant: 40),
            headerTitle.trailingAnchor.constraint(lessThanOrEqualTo: headerPill.leadingAnchor, constant: -18),

            headerPill.trailingAnchor.constraint(equalTo: detail.trailingAnchor, constant: -32),
            headerPill.centerYAnchor.constraint(equalTo: headerTitle.centerYAnchor),

            scrollView.leadingAnchor.constraint(equalTo: detail.leadingAnchor, constant: 32),
            scrollView.trailingAnchor.constraint(equalTo: detail.trailingAnchor, constant: -32),
            scrollView.topAnchor.constraint(equalTo: headerTitle.bottomAnchor, constant: 18),
            scrollView.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -14),

            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            pageHost.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            pageHost.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            pageHost.topAnchor.constraint(equalTo: document.topAnchor),
            pageHost.bottomAnchor.constraint(equalTo: document.bottomAnchor),

            footerDivider.leadingAnchor.constraint(equalTo: detail.leadingAnchor, constant: 32),
            footerDivider.trailingAnchor.constraint(equalTo: detail.trailingAnchor, constant: -32),
            footerDivider.bottomAnchor.constraint(equalTo: footerButtons.topAnchor, constant: -14),

            footerButtons.leadingAnchor.constraint(equalTo: detail.leadingAnchor, constant: 32),
            footerButtons.trailingAnchor.constraint(equalTo: detail.trailingAnchor, constant: -32),
            footerButtons.bottomAnchor.constraint(equalTo: detail.bottomAnchor, constant: -18),
        ])
        return detail
    }

    func select(_ page: SettingsPage) {
        selectedPage = page
        for (key, row) in navRows {
            row.isSelected = key == page
        }
        headerTitle.stringValue = page.title
        headerPill.isHidden = page != .permissions
        guard let selected = pages[page] else { return }
        pageHost.subviews.forEach { $0.removeFromSuperview() }
        pageHost.addSubview(selected)
        selected.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            selected.leadingAnchor.constraint(equalTo: pageHost.leadingAnchor),
            selected.trailingAnchor.constraint(equalTo: pageHost.trailingAnchor),
            selected.topAnchor.constraint(equalTo: pageHost.topAnchor),
            selected.bottomAnchor.constraint(equalTo: pageHost.bottomAnchor),
        ])
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        if page == .permissions {
            refreshPermissions(forceHelper: !hasScreenRecording)
        }
        updatePermissionPollingState()
    }

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "-"
    }
}
