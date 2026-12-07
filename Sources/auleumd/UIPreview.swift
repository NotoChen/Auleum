#if DEBUG
import AppKit
import AuleumKit

final class UIPreviewAppDelegate: NSObject, NSApplicationDelegate {
    private var controllers: [AnyObject] = []
    private var windows: [NSWindow] = []
    private var dashboard: DashboardViewController?
    private var statusItems: [NSStatusItem] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["AULEUM_UI_PREVIEW_DARK"] == "1" {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        } else if ProcessInfo.processInfo.environment["AULEUM_UI_PREVIEW_LIGHT"] == "1" {
            NSApp.appearance = NSAppearance(named: .aqua)
        }
        NSApp.activate(ignoringOtherApps: true)
        let mode = ProcessInfo.processInfo.environment["AULEUM_UI_PREVIEW"] ?? "settings"
        switch mode {
        case "permission":
            showPermissionWindow()
        case "companion":
            showPermissionCompanion()
        case "onboarding":
            showOnboarding()
        case "dashboard":
            showDashboard()
        case "menubar":
            showMenuBarIcons()
        case "capture-probe":
            showCaptureProbe()
        default:
            let page = Int(mode.split(separator: "-").last ?? "0") ?? 0
            showSettings(page: page)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func showSettings(page: Int) {
        var config = AuleumConfig.default
        if let raw = ProcessInfo.processInfo.environment[
            "AULEUM_UI_PREVIEW_VEIL_COLOR"
        ], let color = AuleumColor(hex: raw) {
            config.veilColor = color.hex
        }
        let controller = SettingsWindowController(config: config)
        controllers.append(controller)
        if let rawSize = ProcessInfo.processInfo.environment[
            "AULEUM_UI_PREVIEW_SIZE"
        ] {
            let parts = rawSize.lowercased().split(separator: "x")
            if parts.count == 2,
               let width = Double(parts[0]),
               let height = Double(parts[1]) {
                controller.window?.setContentSize(
                    NSSize(width: width, height: height)
                )
            }
        }
        controller.show()
        controller.previewSelectPage(page)
        if let raw = ProcessInfo.processInfo.environment[
            "AULEUM_UI_PREVIEW_SCENE"
        ], let scene = AuleumScene(rawValue: raw) {
            controller.previewSelectScene(scene)
        }
        if ProcessInfo.processInfo.environment[
            "AULEUM_UI_PREVIEW_DIRTY"
        ] == "1" {
            controller.previewSetDirty()
        }
        report("settings-\(page)", window: controller.window)
    }

    private func showPermissionWindow() {
        showPermissionCompanion()
    }

    private func showPermissionCompanion() {
        let model = PermissionStatusModel()
        let controller = PermissionCompanionWindowController(
            model: model,
            onOpen: { _ in }
        )
        controllers.append(controller)
        controller.show()
        report("companion", window: controller.window)
    }

    private func showOnboarding() {
        let controller = OnboardingWindowController(hotkey: "⌃⌥⌘C")
        controllers.append(controller)
        controller.show()
        if let raw = ProcessInfo.processInfo.environment[
            "AULEUM_UI_PREVIEW_STEP"
        ], let step = Int(raw) {
            controller.previewStep(step)
        }
        report("onboarding", window: controller.window)
    }

    private func showDashboard() {
        let missingPermissions = ProcessInfo.processInfo.environment[
            "AULEUM_UI_PREVIEW_MISSING"
        ] == "1"
        let isIdle = ProcessInfo.processInfo.environment[
            "AULEUM_UI_PREVIEW_STATE"
        ] == "idle"
        let authMode = ProcessInfo.processInfo.environment[
            "AULEUM_UI_PREVIEW_AUTH"
        ]
        let degraded = ProcessInfo.processInfo.environment[
            "AULEUM_UI_PREVIEW_DEGRADED"
        ] == "1"
        let previewVersion = ProcessInfo.processInfo.environment[
            "AULEUM_UI_PREVIEW_VERSION"
        ] ?? "0.1.2"
        var updateState = UpdateState(currentVersion: previewVersion)
        if let mode = ProcessInfo.processInfo.environment[
            "AULEUM_UI_PREVIEW_UPDATE"
        ] {
            updateState.latestVersion = "0.2.0"
            updateState.title = "Auleum 0.2.0"
            updateState.message = "发现新版本 v0.2.0"
            updateState.notes = "优化远程兼容与采集助手性能。"
            updateState.releasePageURL = URL(
                string: "https://github.com/NotoChen/Auleum/releases"
            )
            switch mode {
            case "available":
                updateState.phase = .available
            case "ready":
                updateState.phase = .ready
                updateState.canInstall = true
                updateState.message = "v0.2.0 已通过 SHA-256 和签名校验"
            case "failed":
                updateState.phase = .failed
                updateState.isManual = true
                updateState.message = "连不上 GitHub，请稍后重试"
            default:
                break
            }
        }
        let remoteActive = ProcessInfo.processInfo.environment[
            "AULEUM_UI_PREVIEW_REMOTE_ACTIVE"
        ] == "1"
        let snapshot = DashboardSnapshot(
            veilState: authMode != nil
                ? .authenticating
                : (isIdle ? .idle : .active),
            authMethod: authMode == "password"
                ? .password
                : (authMode == "touchid" ? .touchID : nil),
            degradedReason: degraded ? "输入拦截 tap 已失效" : nil,
            recording: false,
            hotkey: "⌃⌥⌘C",
            elapsed: isIdle ? "00:00" : "00:42:17",
            scene: isIdle ? nil : .away,
            sceneMinutes: Dictionary(
                uniqueKeysWithValues: AuleumScene.allCases.map {
                    ($0, $0.defaultProtectionMinutes)
                }
            ),
            sceneHotkeys: Dictionary(
                uniqueKeysWithValues: AuleumScene.allCases.map {
                    ($0, $0.defaultHotkey.displayString)
                }
            ),
            protectionRemaining: isIdle ? nil : "01:17:43",
            hasAccessibility: !missingPermissions,
            hasScreenRecording: !missingPermissions,
            version: previewVersion,
            update: updateState,
            remoteMode: remoteActive,
            remoteModeSource: remoteActive ? "auto-active" : "auto-standby",
            remoteTools: ["UU 远程"],
            remoteCompatibilityEnabled: true,
            sessionSummary: AuditLog.SessionSummary(
                sessionCount: 18,
                totalDurationSeconds: 14_700,
                lastDurationSeconds: 2537,
                lastReason: "touchid",
                lastEndedAt: nil,
                totalPhysicalBlocked: 342
            ),
            coveredDisplayCount: 2,
            totalDisplayCount: 2
        )
        let controller = DashboardViewController(
            provider: { snapshot },
            actions: DashboardActions(
                toggle: {},
                activateScene: { _ in },
                quickProtect: { _ in },
                stopRecording: {},
                permissions: {},
                settings: {},
                quit: {}
            )
        )
        dashboard = controller
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.contentViewController = controller
        window.center()
        window.makeKeyAndOrderFront(nil)
        controller.start()
        window.setContentSize(controller.preferredPopoverSize)
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.cornerRadius = 18
        window.contentView?.layer?.masksToBounds = true
        window.center()
        windows.append(window)
        report("dashboard", window: window)
    }

    private func showMenuBarIcons() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = AuleumGlyph.image()
        item.button?.imagePosition = .imageOnly
        item.button?.toolTip = "Auleum"
        statusItems.append(item)
        print("PREVIEW_MENUBAR \(statusItems.count)")
        fflush(stdout)
    }

    private func showCaptureProbe() {
        guard let screen = NSScreen.main else { return }
        let size = NSSize(width: 180, height: 180)
        let origin = NSPoint(
            x: screen.frame.midX - size.width - 20,
            y: screen.frame.midY - size.height / 2
        )
        let excluded = makeProbeWindow(
            frame: NSRect(origin: origin, size: size),
            color: .systemPink,
            title: "NONE",
            sharingType: .none
        )
        let visible = makeProbeWindow(
            frame: NSRect(
                origin: NSPoint(x: origin.x + size.width + 40, y: origin.y),
                size: size
            ),
            color: .systemGreen,
            title: "READ",
            sharingType: .readOnly
        )
        windows.append(contentsOf: [excluded, visible])
        for window in [excluded, visible] {
            window.orderFrontRegardless()
        }
        print("CAPTURE_PROBE_READY \(excluded.windowNumber) \(visible.windowNumber)")
        fflush(stdout)
    }

    private func makeProbeWindow(frame: NSRect,
                                 color: NSColor,
                                 title: String,
                                 sharingType: NSWindow.SharingType) -> NSWindow {
        let window = NSWindow(
            contentRect: frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.backgroundColor = color
        window.isOpaque = true
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .floating
        window.sharingType = sharingType
        window.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 30, weight: .bold)
        label.textColor = .black
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
        window.contentView = content
        return window
    }

    private func report(_ name: String, window: NSWindow?) {
        guard let window else {
            print("PREVIEW_WINDOW \(name) 0")
            return
        }
        print("PREVIEW_WINDOW \(name) \(window.windowNumber)")
        print("PREVIEW_FRAME \(name) \(window.frame) \(window.minSize) \(window.contentView?.frame ?? .zero)")
        fflush(stdout)
        captureIfRequested(name: name, window: window)
    }

    private func captureIfRequested(name: String, window: NSWindow) {
        guard let path = ProcessInfo.processInfo.environment["AULEUM_UI_PREVIEW_CAPTURE"] else {
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let view = window.contentView, !view.bounds.isEmpty,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                print("PREVIEW_CAPTURE_FAILED \(name)")
                fflush(stdout)
                return
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else {
                print("PREVIEW_CAPTURE_FAILED \(name)")
                fflush(stdout)
                return
            }
            do {
                try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                print("PREVIEW_CAPTURE \(name) \(path)")
                fflush(stdout)
            } catch {
                print("PREVIEW_CAPTURE_FAILED \(name) \(error)")
                fflush(stdout)
            }
            if ProcessInfo.processInfo.environment["AULEUM_UI_PREVIEW_CAPTURE_EXIT"] == "1" {
                NSApp.terminate(nil)
            }
        }
    }
}
#endif
