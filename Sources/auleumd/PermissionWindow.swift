import AppKit
import CoreGraphics
import AuleumKit

enum PermissionPane {
    case accessibility
    case screenRecording
}

final class PermissionStatusModel {
    private(set) var hasAccessibility = Permissions.hasAccessibility()
    private(set) var hasScreenRecording = Permissions.hasScreenRecording()
    var onChange: (() -> Void)?

    var allGranted: Bool {
        hasAccessibility && hasScreenRecording
    }

    var nextMissing: PermissionPane? {
        if !hasAccessibility { return .accessibility }
        if !hasScreenRecording { return .screenRecording }
        return nil
    }

    func refresh() {
        let accessibility = Permissions.hasAccessibility()
        let screenRecording = Permissions.hasScreenRecording()
        if accessibility != hasAccessibility || screenRecording != hasScreenRecording {
            hasAccessibility = accessibility
            hasScreenRecording = screenRecording
            onChange?()
        }
        // 录屏已授权时不再反复拉起独立助手。
        if Permissions.usesCaptureHelper && !hasScreenRecording {
            Permissions.refreshScreenRecordingAsync(force: true) { [weak self] freshScreen in
                guard let self else { return }
                let freshAccessibility = Permissions.hasAccessibility()
                guard freshAccessibility != self.hasAccessibility
                    || freshScreen != self.hasScreenRecording else {
                    return
                }
                self.hasAccessibility = freshAccessibility
                self.hasScreenRecording = freshScreen
                self.onChange?()
            }
        }
    }
}

/// A lightweight authorization guide. It deliberately has no second large
/// window: System Settings is the source of truth, and the floating companion
/// exists only to make Auleum.app draggable into the right privacy list.
final class PermissionGuideController {
    var onAllGranted: (() -> Void)?

    private let model = PermissionStatusModel()
    private var companion: PermissionCompanionWindowController?
    private var timer: Timer?
    private var completionWorkItem: DispatchWorkItem?
    private var reportedGranted = false
    private var isRefreshing = false

    deinit {
        stop()
    }

    func present(openSettings: Bool, pane: PermissionPane? = nil) {
        showCompanion()
        if openSettings, let target = pane ?? model.nextMissing {
            open(target)
        }
        startPolling()
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        completionWorkItem?.cancel()
        completionWorkItem = nil
        companion?.hide()
    }

    private func showCompanion() {
        if companion == nil {
            let controller = PermissionCompanionWindowController(
                model: model,
                onOpen: { [weak self] pane in
                    self?.open(pane)
                },
                onDismiss: { [weak self] in
                    self?.stop()
                }
            )
            model.onChange = { [weak self] in
                // 只刷新展示与完成态，不再递归调用 model.refresh() 避免重复拉起助手。
                self?.renderAndCheckCompletion()
            }
            companion = controller
        }
        companion?.show()
    }

    private func open(_ pane: PermissionPane) {
        switch pane {
        case .accessibility:
            Permissions.openAccessibilitySettings()
        case .screenRecording:
            // 不调用 CGRequestScreenCaptureAccess()，避免额外弹出系统的「想要录制此电脑的屏幕和音频」框；
            // 直接打开系统设置，由独立按需助手在授权后新起进程读取最新 TCC 状态。
            Permissions.openScreenRecordingSettings()
        }
        showCompanion()
        startPolling()
    }

    private func startPolling() {
        guard timer == nil else { return }
        let interval: TimeInterval = Permissions.usesCaptureHelper ? 1.5 : 0.7
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        model.refresh()
        renderAndCheckCompletion()
    }

    private func renderAndCheckCompletion() {
        companion?.render()
        if model.allGranted {
            guard !reportedGranted else { return }
            reportedGranted = true
            companion?.complete()
            completionWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.stop()
                self?.onAllGranted?()
            }
            completionWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: item)
        } else {
            reportedGranted = false
            completionWorkItem?.cancel()
            completionWorkItem = nil
        }
    }
}

final class PermissionCompanionWindowController: NSWindowController, NSWindowDelegate {
    private let model: PermissionStatusModel
    private let onOpen: (PermissionPane) -> Void
    private let onDismiss: () -> Void
    private let accessibilityRow: CompanionStatusRow
    private let screenRecordingRow: CompanionStatusRow
    private let dragView: AppBundleDragView
    private let instructionLabel = NSTextField(labelWithString: "")
    private let noteLabel = NSTextField(
        labelWithString: "拖动后会自动检测；如果列表里已有旧版\(AuleumBrand.displayName)，先移除旧项，再拖入当前版本。"
    )
    private let actionButton: AuleumButton
    private let successView: NSView
    private var completed = false
    private var positioningTimer: Timer?
    private var lastSettingsFrame: NSRect?
    private var hasPositioned = false

    init(
        model: PermissionStatusModel,
        onOpen: @escaping (PermissionPane) -> Void,
        onDismiss: @escaping () -> Void = {}
    ) {
        self.model = model
        self.onOpen = onOpen
        self.onDismiss = onDismiss
        let appURL = Self.appURL
        dragView = AppBundleDragView(appURL: appURL)
        accessibilityRow = CompanionStatusRow(
            symbol: "keyboard",
            title: "设备控制和数据访问",
            granted: false
        )
        screenRecordingRow = CompanionStatusRow(
            symbol: "rectangle.dashed.badge.record",
            title: "录屏与系统录音",
            granted: false
        )
        actionButton = AuleumButton(
            title: "打开系统设置",
            symbol: "gearshape",
            style: .primary,
            target: nil,
            action: nil
        )

        let checkIcon = NSImageView()
        checkIcon.image = NSImage(
            systemSymbolName: "checkmark.circle.fill",
            accessibilityDescription: "授权完成"
        )
        checkIcon.contentTintColor = AuleumTheme.success
        checkIcon.imageScaling = .scaleProportionallyDown
        let checkLabel = AuleumTheme.label(
            "两项权限已就绪",
            size: 12,
            weight: .semibold,
            color: AuleumTheme.success
        )
        let successStack = AuleumTheme.stack(
            [checkIcon, checkLabel],
            orientation: .horizontal,
            spacing: 7,
            alignment: .centerY
        )
        successStack.translatesAutoresizingMaskIntoConstraints = false
        checkIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            checkIcon.widthAnchor.constraint(equalToConstant: 15),
            checkIcon.heightAnchor.constraint(equalToConstant: 15),
        ])
        successView = NSView()
        successView.wantsLayer = true
        successView.layer?.cornerRadius = 10
        successView.layer?.backgroundColor = AuleumTheme.success.withAlphaComponent(0.12).cgColor
        successView.addSubview(successStack)
        NSLayoutConstraint.activate([
            successStack.centerXAnchor.constraint(equalTo: successView.centerXAnchor),
            successStack.centerYAnchor.constraint(equalTo: successView.centerYAnchor),
            successView.heightAnchor.constraint(equalToConstant: 36),
        ])

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 548),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        AuleumWindowChrome.apply(to: window, title: "\(AuleumBrand.displayName) 授权")
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .ignoresCycle,
        ]
        super.init(window: window)
        window.delegate = self
        actionButton.target = self
        actionButton.action = #selector(openNext)
        buildUI(appURL: appURL)
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        stopPositioning()
    }

    func show() {
        completed = false
        if window?.isVisible != true {
            hasPositioned = false
            lastSettingsFrame = nil
            positionWindow()
        }
        window?.orderFrontRegardless()
        startPositioning()
    }

    func hide() {
        stopPositioning()
        window?.orderOut(nil)
    }

    func complete() {
        guard !completed else { return }
        completed = true
        stopPositioning()
    }

    func render() {
        accessibilityRow.setGranted(model.hasAccessibility)
        screenRecordingRow.setGranted(model.hasScreenRecording)
        successView.isHidden = !model.allGranted
        actionButton.isHidden = model.allGranted
        if model.allGranted {
            dragView.setTargetURL(Self.appURL)
            instructionLabel.stringValue = "授权完成"
            instructionLabel.textColor = AuleumTheme.success
            noteLabel.stringValue = "权限已就绪，无需重启\(AuleumBrand.displayName)。"
        } else if !model.hasAccessibility {
            dragView.setTargetURL(Self.appURL)
            instructionLabel.stringValue = "拖进「设备控制和数据访问」"
            instructionLabel.textColor = AuleumTheme.ink
            noteLabel.stringValue = "授权「\(AuleumBrand.displayName)」后即刻生效，无需重启；黑幕防窥可直接启用。"
            actionButton.setTitle("打开辅助功能设置")
        } else {
            dragView.setTargetURL(Permissions.screenRecordingTargetURL)
            instructionLabel.stringValue = "再拖进「录屏与系统录音」"
            if Permissions.usesCaptureHelper {
                noteLabel.stringValue = "拖入「\(AuleumBrand.displayName)」并打开开关即可生效，无需重启。"
            } else {
                noteLabel.stringValue = "用于内置截图与录屏功能。"
            }
            instructionLabel.textColor = AuleumTheme.ink
            actionButton.setTitle("打开录屏设置")
        }
    }

    private func buildUI(appURL: URL) {
        guard let window else { return }
        let root = NSView()
        root.addSubview(AuleumBackdropView())
        root.subviews[0].translatesAutoresizingMaskIntoConstraints = false

        let brand = AuleumBrandIconView(size: 28)
        let title = AuleumTheme.label("拖拽授权", size: 13, weight: .semibold)
        let subtitle = AuleumTheme.label(
            "窗口会跟随系统设置",
            size: 9.5,
            color: AuleumTheme.secondaryInk
        )
        let titleStack = AuleumTheme.stack([title, subtitle], spacing: 1)
        let closeButton = AuleumIconButton(
            symbol: "xmark",
            accessibilityLabel: "关闭授权浮窗",
            target: self,
            action: #selector(closeClicked)
        )
        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = AuleumTheme.stack(
            [brand, titleStack, headerSpacer, closeButton],
            orientation: .horizontal,
            spacing: 12,
            alignment: .centerY
        )

        let dashedCard = DashedBorderView()
        let dragStack = AuleumTheme.stack(
            [dragView, instructionLabel],
            spacing: 8,
            alignment: .centerX
        )
        instructionLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        instructionLabel.alignment = .center
        let dragHint = AuleumTheme.label(
            "按住图标，拖到系统设置的 app 列表",
            size: 9.5,
            color: AuleumTheme.tertiaryInk
        )
        dragHint.alignment = .center
        let dragCopy = AuleumTheme.stack(
            [dragStack, dragHint],
            spacing: 4,
            alignment: .centerX
        )
        dashedCard.addSubview(dragCopy)
        dragCopy.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dragView.widthAnchor.constraint(equalToConstant: 92),
            dragView.heightAnchor.constraint(equalToConstant: 92),
            dragCopy.centerXAnchor.constraint(equalTo: dashedCard.centerXAnchor),
            dragCopy.centerYAnchor.constraint(equalTo: dashedCard.centerYAnchor),
            dragCopy.leadingAnchor.constraint(greaterThanOrEqualTo: dashedCard.leadingAnchor, constant: 12),
            dragCopy.trailingAnchor.constraint(lessThanOrEqualTo: dashedCard.trailingAnchor, constant: -12),
            dashedCard.heightAnchor.constraint(equalToConstant: 170),
        ])

        let statusRows = NSStackView()
        statusRows.orientation = .vertical
        statusRows.spacing = 0
        statusRows.alignment = .leading
        let statusDivider = AuleumDividerView()
        statusRows.addArrangedSubview(accessibilityRow)
        statusRows.addArrangedSubview(statusDivider)
        statusRows.addArrangedSubview(screenRecordingRow)
        accessibilityRow.widthAnchor.constraint(equalTo: statusRows.widthAnchor).isActive = true
        statusDivider.widthAnchor.constraint(equalTo: statusRows.widthAnchor).isActive = true
        screenRecordingRow.widthAnchor.constraint(equalTo: statusRows.widthAnchor).isActive = true
        let statusCard = AuleumCardView(
            padding: NSEdgeInsets(top: 6, left: 15, bottom: 6, right: 15)
        )
        statusCard.contentView.addSubview(statusRows)
        pin(statusRows, to: statusCard.contentView)

        noteLabel.font = .systemFont(ofSize: 9)
        noteLabel.textColor = AuleumTheme.tertiaryInk
        noteLabel.maximumNumberOfLines = 2
        noteLabel.lineBreakMode = .byWordWrapping

        let noteContainer = NSView()
        noteContainer.addSubview(noteLabel)
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            noteLabel.leadingAnchor.constraint(equalTo: noteContainer.leadingAnchor, constant: 12),
            noteLabel.trailingAnchor.constraint(equalTo: noteContainer.trailingAnchor, constant: -12),
            noteLabel.topAnchor.constraint(equalTo: noteContainer.topAnchor),
            noteLabel.bottomAnchor.constraint(equalTo: noteContainer.bottomAnchor),
        ])

        let actionContainer = NSView()
        actionContainer.addSubview(actionButton)
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            actionButton.leadingAnchor.constraint(equalTo: actionContainer.leadingAnchor, constant: 10),
            actionButton.trailingAnchor.constraint(equalTo: actionContainer.trailingAnchor, constant: -10),
            actionButton.topAnchor.constraint(equalTo: actionContainer.topAnchor),
            actionButton.bottomAnchor.constraint(equalTo: actionContainer.bottomAnchor),
        ])

        let content = AuleumTheme.stack(
            [header, dashedCard, statusCard, actionContainer, successView, noteContainer],
            spacing: 14
        )
        content.setCustomSpacing(12, after: statusCard)
        content.setCustomSpacing(12, after: actionContainer)
        header.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        dashedCard.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        statusCard.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        actionContainer.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        successView.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        noteContainer.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true

        root.addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            root.subviews[0].leadingAnchor.constraint(equalTo: root.leadingAnchor),
            root.subviews[0].trailingAnchor.constraint(equalTo: root.trailingAnchor),
            root.subviews[0].topAnchor.constraint(equalTo: root.topAnchor),
            root.subviews[0].bottomAnchor.constraint(equalTo: root.bottomAnchor),

            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 38),
            content.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -20),
        ])
        window.contentView = root
    }

    private func pin(_ child: NSView, to parent: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
        ])
    }

    private func positionWindow() {
        guard let window else { return }
        if let settingsFrame = systemSettingsFrame() {
            guard settingsFrame != lastSettingsFrame || !hasPositioned else { return }
            guard let targetScreen = screen(containing: settingsFrame) else {
                AuleumWindowChrome.centerOnActiveScreen(window)
                hasPositioned = true
                return
            }
            let visible = targetScreen.visibleFrame
            let size = window.frame.size
            let gap: CGFloat = 18
            var x = settingsFrame.maxX + gap
            if x + size.width > visible.maxX {
                x = settingsFrame.minX - gap - size.width
            }
            if x < visible.minX {
                x = visible.maxX - size.width - 20
            }
            let y = min(
                max(settingsFrame.maxY - size.height - 22, visible.minY + 20),
                visible.maxY - size.height - 20
            )
            window.setFrameOrigin(NSPoint(x: x, y: y))
            lastSettingsFrame = settingsFrame
            hasPositioned = true
        } else if !hasPositioned {
            let screen = NSScreen.main ?? NSScreen.screens.first
            guard let visible = screen?.visibleFrame else {
                AuleumWindowChrome.centerOnActiveScreen(window)
                hasPositioned = true
                return
            }
            let size = window.frame.size
            window.setFrameOrigin(
                NSPoint(
                    x: visible.maxX - size.width - 26,
                    y: visible.minY + max(26, (visible.height - size.height) * 0.42)
                )
            )
            hasPositioned = true
        }
    }

    private func startPositioning() {
        guard positioningTimer == nil else { return }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.positionWindow()
        }
        RunLoop.main.add(timer, forMode: .common)
        positioningTimer = timer
    }

    private func stopPositioning() {
        positioningTimer?.invalidate()
        positioningTimer = nil
    }

    private func systemSettingsFrame() -> NSRect? {
        let bundleIDs = ["com.apple.systempreferences", "com.apple.SystemSettings"]
        let pids = Set(bundleIDs.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0)
                .map(\.processIdentifier)
        })
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else { return nil }

        var best: CGRect?
        for item in windows {
            let pid = (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            let owner = item[kCGWindowOwnerName as String] as? String
            let isSettings = pid.map(pids.contains) == true
                || owner == "System Settings"
                || owner == "系统设置"
            guard isSettings else { continue }
            guard (item[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let bounds = item[kCGWindowBounds as String] as? [String: Any],
                  let x = (bounds["X"] as? NSNumber)?.doubleValue,
                  let y = (bounds["Y"] as? NSNumber)?.doubleValue,
                  let width = (bounds["Width"] as? NSNumber)?.doubleValue,
                  let height = (bounds["Height"] as? NSNumber)?.doubleValue,
                  width >= 320, height >= 240 else { continue }
            let rect = CGRect(x: x, y: y, width: width, height: height)
            if best == nil || rect.width * rect.height > (best?.width ?? 0) * (best?.height ?? 0) {
                best = rect
            }
        }
        guard let bounds = best else { return nil }
        let reference = NSScreen.screens.first(where: { $0.frame.origin == .zero })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let reference else { return nil }
        return NSRect(
            x: bounds.origin.x,
            y: reference.frame.maxY - bounds.maxY,
            width: bounds.width,
            height: bounds.height
        )
    }

    private func screen(containing frame: NSRect) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.intersects(frame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    @objc private func openNext() {
        if let next = model.nextMissing {
            onOpen(next)
        }
    }

    @objc private func closeClicked() {
        stopPositioning()
        window?.orderOut(nil)
        onDismiss()
    }

    func windowWillClose(_ notification: Notification) {
        stopPositioning()
        onDismiss()
    }

    private static var appURL: URL {
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension.lowercased() == "app" {
            return bundle
        }
        let installed = URL(fileURLWithPath: "/Applications/Auleum.app")
        if FileManager.default.fileExists(atPath: installed.path) {
            return installed
        }
        return bundle
    }
}

private final class CompanionStatusRow: NSView {
    private let tile: AuleumIconTile
    private let pill: AuleumStatusPillView

    init(symbol: String, title: String, granted: Bool) {
        tile = AuleumIconTile(
            symbol: symbol,
            color: granted ? AuleumTheme.success : AuleumTheme.secondaryInk,
            size: 24
        )
        pill = AuleumStatusPillView(
            text: granted ? "已授权" : "未授权",
            color: granted ? AuleumTheme.success : AuleumTheme.warning
        )
        super.init(frame: .zero)
        let titleLabel = AuleumTheme.label(title, size: 10.5)
        let row = AuleumTheme.stack(
            [tile, titleLabel, pill],
            orientation: .horizontal,
            spacing: 10,
            alignment: .centerY
        )
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
        ])
        setGranted(granted)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setGranted(_ granted: Bool) {
        tile.setColor(granted ? AuleumTheme.success : AuleumTheme.secondaryInk)
        pill.update(
            text: granted ? "已授权" : "未授权",
            color: granted ? AuleumTheme.success : AuleumTheme.warning
        )
    }
}

private final class DashedBorderView: NSView {
    private let border = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.backgroundColor = AuleumTheme.field.cgColor
        border.fillColor = NSColor.clear.cgColor
        border.strokeColor = AuleumTheme.accent.withAlphaComponent(0.34).cgColor
        border.lineWidth = 1
        border.lineDashPattern = [5, 5]
        layer?.addSublayer(border)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func layout() {
        super.layout()
        border.frame = bounds
        border.path = CGPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            cornerWidth: 15,
            cornerHeight: 15,
            transform: nil
        )
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = AuleumTheme.field.cgColor
            border.strokeColor = AuleumTheme.accent.withAlphaComponent(0.34).cgColor
        }
    }
}

private final class AppBundleDragView: NSView, NSDraggingSource {
    private var appURL: URL
    private var appIcon: NSImage
    private let iconView = NSImageView()
    private var mouseDownEvent: NSEvent?
    private var dragging = false

    init(appURL: URL) {
        self.appURL = appURL
        self.appIcon = Self.loadIcon(for: appURL)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -5)
        toolTip = "按住并拖到系统设置的隐私列表"
        iconView.image = appIcon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            iconView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            iconView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    func setTargetURL(_ url: URL) {
        guard url != appURL else { return }
        appURL = url
        appIcon = Self.loadIcon(for: url)
        iconView.image = appIcon
    }

    private static func loadIcon(for appURL: URL) -> NSImage {
        let iconURL = appURL
            .appendingPathComponent("Contents")
            .appendingPathComponent("Resources")
            .appendingPathComponent("AppIcon.icns")
        return AuleumAppIcon.image(at: iconURL, pointSize: 92)
            ?? NSWorkspace.shared.icon(forFile: appURL.path)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        dragging = false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        return bounds.contains(local) ? self : nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let mouseDownEvent else { return }
        dragging = true
        let item = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        item.setDraggingFrame(bounds, contents: appIcon)
        beginDraggingSession(
            with: [item],
            event: mouseDownEvent,
            source: self
        )
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        true
    }
}
