import AppKit
import AuleumKit

extension SettingsWindowController {
    func makeScenesPage() -> NSView {
        configureSceneControls()

        let title = AuleumTheme.label("场景预设", size: 13, weight: .semibold)
        let subtitle = AuleumTheme.label(
            "每个场景独立保存保护时长和快捷键。",
            size: 10.5,
            color: AuleumTheme.secondaryInk
        )
        let header = AuleumTheme.stack([title, subtitle], spacing: 3)
        header.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let headerRow = AuleumTheme.stack(
            [header, headerSpacer, sceneResetButton],
            orientation: .horizontal,
            spacing: 12,
            alignment: .top
        )

        sceneSelector.segmentCount = AuleumScene.allCases.count
        for (index, scene) in AuleumScene.allCases.enumerated() {
            sceneSelector.setLabel(scene.title, forSegment: index)
            sceneSelector.setWidth(0, forSegment: index)
        }
        sceneSelector.selectedSegment = 0
        sceneSelector.trackingMode = .selectOne
        sceneSelector.segmentStyle = .rounded
        sceneSelector.target = self
        sceneSelector.action = #selector(sceneSelectorChanged)
        sceneSelector.translatesAutoresizingMaskIntoConstraints = false
        sceneSelector.setContentHuggingPriority(.defaultLow, for: .horizontal)

        sceneDetailLabel.font = .systemFont(ofSize: 10.5)
        sceneDetailLabel.textColor = AuleumTheme.secondaryInk
        sceneDetailLabel.maximumNumberOfLines = 2
        sceneDetailLabel.lineBreakMode = .byWordWrapping

        let hotkeyRow = AuleumSettingRow(
            title: "场景快捷键",
            detail: "已起幕时不会切换场景。",
            control: sceneHotkeyButton
        )
        let selectorContent = AuleumTheme.stack(
            [headerRow, sceneSelector, sceneDetailLabel, hotkeyRow],
            spacing: 10
        )
        let selectorCard = AuleumCardView()
        selectorCard.contentView.addSubview(selectorContent)
        pin(selectorContent, to: selectorCard.contentView)
        headerRow.widthAnchor.constraint(equalTo: selectorContent.widthAnchor)
            .isActive = true
        sceneSelector.widthAnchor.constraint(equalTo: selectorContent.widthAnchor)
            .isActive = true
        hotkeyRow.widthAnchor.constraint(equalTo: selectorContent.widthAnchor)
            .isActive = true

        let minutesRow = AuleumSettingRow(
            title: "保护时长",
            detail: "到时只发起验证，不自动撤幕；0 表示不限时。",
            control: sceneMinuteField
        )
        let detailCard = card(containing: [minutesRow])

        let noteIcon = AuleumIconTile(
            symbol: "rectangle.inset.filled",
            color: AuleumTheme.accent,
            size: 32
        )
        let noteTitle = AuleumTheme.label(
            "场景只改变时长",
            size: 12,
            weight: .semibold
        )
        let noteText = AuleumTheme.label(
            "所有场景都使用输出层 gamma 幕帘。人眼看到纯色遮挡，Agent 的截图和录屏仍然能拿到真实桌面。",
            size: 10.5,
            color: AuleumTheme.secondaryInk
        )
        let noteStack = AuleumTheme.stack([noteTitle, noteText], spacing: 3)
        let noteRow = AuleumTheme.stack(
            [noteIcon, noteStack],
            orientation: .horizontal,
            spacing: 14,
            alignment: .top
        )
        let noteCard = AuleumCardView(
            padding: NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        )
        noteCard.contentView.addSubview(noteRow)
        pin(noteRow, to: noteCard.contentView)

        loadSelectedScene()
        return page(
            views: [selectorCard, detailCard, noteCard],
            spacing: AuleumTheme.sectionSpacing
        )
    }

    func configureSceneControls() {
        sceneMinuteField.onChange = { [weak self] in
            self?.sceneControlChanged()
        }
        sceneResetButton.target = self
        sceneResetButton.action = #selector(resetSceneProfile)

        sceneHotkeyButton.translatesAutoresizingMaskIntoConstraints = false
        sceneHotkeyButton.widthAnchor.constraint(equalToConstant: 124)
            .isActive = true
        sceneHotkeyButton.heightAnchor.constraint(equalToConstant: 32)
            .isActive = true
        sceneHotkeyButton.onCapture = { [weak self] binding in
            guard let self else { return }
            self.sceneHotkeys[self.selectedScene] = SceneHotkey(
                binding: binding
            )
            self.updateSceneDetailLabel()
            self.updateSceneControls()
            self.updateDirtyState()
        }
    }

    func loadSceneProfiles() {
        sceneHotkeys = Dictionary(
            uniqueKeysWithValues: AuleumScene.allCases.map {
                ($0, config.sceneHotkey(for: $0))
            }
        )
        sceneProfiles = Dictionary(
            uniqueKeysWithValues: AuleumScene.allCases.map {
                ($0, config.sceneProfile(for: $0))
            }
        )
        sceneSelector.selectedSegment = AuleumScene.allCases.firstIndex(
            of: selectedScene
        ) ?? 0
        loadSelectedScene()
    }

    func loadSelectedScene() {
        sceneHotkeyButton.cancelRecording()
        guard let profile = sceneProfiles[selectedScene] else { return }
        sceneSelector.selectedSegment = AuleumScene.allCases.firstIndex(
            of: selectedScene
        ) ?? 0
        sceneHotkeyButton.binding = (
            sceneHotkeys[selectedScene] ?? selectedScene.defaultHotkey
        ).binding
        updateSceneDetailLabel()
        sceneMinuteField.value = Double(profile.protectionMinutes)
        updateSceneControls()
    }

    func commitSceneProfile() {
        sceneProfiles[selectedScene] = AuleumSceneProfile(
            protectionMinutes: Int(sceneMinuteField.value.rounded())
        )
    }

    func updateSceneControls() {
        let profile = sceneProfiles[selectedScene] ?? selectedScene.defaultProfile
        let hotkey = sceneHotkeys[selectedScene] ?? selectedScene.defaultHotkey
        sceneResetButton.isEnabled = profile != selectedScene.defaultProfile
            || hotkey != selectedScene.defaultHotkey
    }

    @objc func sceneSelectorChanged() {
        commitSceneProfile()
        let index = sceneSelector.selectedSegment
        guard AuleumScene.allCases.indices.contains(index) else { return }
        selectedScene = AuleumScene.allCases[index]
        loadSelectedScene()
        updateDirtyState()
    }

    @objc func resetSceneProfile() {
        sceneProfiles[selectedScene] = selectedScene.defaultProfile
        sceneHotkeys[selectedScene] = selectedScene.defaultHotkey
        loadSelectedScene()
        updateDirtyState()
    }

    @objc func sceneControlChanged() {
        commitSceneProfile()
        updateSceneDetailLabel()
        updateSceneControls()
        updateDirtyState()
    }

    func updateSceneDetailLabel() {
        let profile = sceneProfiles[selectedScene] ?? selectedScene.defaultProfile
        let hotkey = sceneHotkeys[selectedScene] ?? selectedScene.defaultHotkey
        let suffix = profile == selectedScene.defaultProfile
            && hotkey == selectedScene.defaultHotkey
            ? ""
            : " · 已自定义"
        sceneDetailLabel.stringValue = selectedScene.detail + suffix
    }
}
