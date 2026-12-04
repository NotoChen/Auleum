import CoreGraphics
import Foundation
import Testing
@testable import AuleumKit

@Suite("Remote activity policy")
struct RemoteActivityPolicyTests {
    @Test("Input-only mode stays in standby when only background daemon is running")
    func inputOnlyStandbyAndActivation() {
        let standby = RemoteActivityPolicy.evaluate(
            compatibilityEnabled: true,
            autoDetectEnabled: true,
            activateOnInputOnly: true,
            manualOverride: nil,
            hasRemoteProcess: true,
            lastRemoteActivityAt: nil,
            now: 1000
        )
        #expect(!standby.effectiveRemoteMode)
        #expect(standby.standby)
        #expect(standby.source == "auto-standby")

        let active = RemoteActivityPolicy.evaluate(
            compatibilityEnabled: true,
            autoDetectEnabled: true,
            activateOnInputOnly: true,
            manualOverride: nil,
            hasRemoteProcess: true,
            lastRemoteActivityAt: 950,
            now: 1000
        )
        #expect(active.effectiveRemoteMode)
        #expect(active.standby)
        #expect(active.source == "auto-active")

        let expired = RemoteActivityPolicy.evaluate(
            compatibilityEnabled: true,
            autoDetectEnabled: true,
            activateOnInputOnly: true,
            manualOverride: nil,
            hasRemoteProcess: true,
            lastRemoteActivityAt: 500,
            now: 1000
        )
        #expect(!expired.effectiveRemoteMode)
        #expect(expired.standby)
        #expect(expired.source == "auto-standby")
    }

    @Test("Manual override and disabled switches take precedence")
    func manualAndDisabledPrecedence() {
        let disabled = RemoteActivityPolicy.evaluate(
            compatibilityEnabled: false,
            autoDetectEnabled: true,
            activateOnInputOnly: true,
            manualOverride: true,
            hasRemoteProcess: true,
            lastRemoteActivityAt: 999,
            now: 1000
        )
        #expect(!disabled.effectiveRemoteMode)
        #expect(disabled.source == "disabled")

        let manualOn = RemoteActivityPolicy.evaluate(
            compatibilityEnabled: true,
            autoDetectEnabled: false,
            activateOnInputOnly: true,
            manualOverride: true,
            hasRemoteProcess: false,
            lastRemoteActivityAt: nil,
            now: 1000
        )
        #expect(manualOn.effectiveRemoteMode)
        #expect(manualOn.source == "manual-on")
    }
}

@Suite("Display selection policy")
struct DisplaySelectionPolicyTests {
    private func screen(_ id: CGDirectDisplayID, uuid: String, main: Bool = false) -> ScreenSnapshot {
        ScreenSnapshot(
            displayID: id,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            scale: 2,
            isMain: main,
            uuid: uuid,
            localizedName: "Display \(id)"
        )
    }

    @Test("Excludes selected display UUIDs while falling back if all are excluded")
    func selectiveBlackoutAndFallback() {
        let screens = [
            screen(1, uuid: "UUID-1", main: true),
            screen(2, uuid: "UUID-2"),
        ]

        let partial = DisplaySelectionPolicy.select(
            screens: screens,
            excludedUUIDs: ["UUID-2"]
        )
        #expect(partial.targetDisplayIDs == [1])
        #expect(partial.excludedDisplayIDs == [2])
        #expect(!partial.fellBackToAll)

        let allExcluded = DisplaySelectionPolicy.select(
            screens: screens,
            excludedUUIDs: ["UUID-1", "UUID-2"]
        )
        #expect(allExcluded.targetDisplayIDs == [1, 2])
        #expect(allExcluded.fellBackToAll)

        let cliOverride = DisplaySelectionPolicy.select(
            screens: screens,
            excludedUUIDs: ["UUID-2"],
            overrideDisplayID: 2
        )
        #expect(cliOverride.targetDisplayIDs == [2])

        let missingOverride = DisplaySelectionPolicy.select(
            screens: screens,
            excludedUUIDs: [],
            overrideDisplayID: 99
        )
        #expect(missingOverride.targetDisplayIDs.isEmpty)
    }
}

@Suite("Update state machine")
struct UpdateStateMachineTests {
    private func sampleRelease(_ version: String = "0.2.0") -> UpdateRelease {
        UpdateRelease(
            version: UpdateVersion(version)!,
            tagName: "v\(version)",
            title: "Auleum \(version)",
            notes: "notes",
            pageURL: URL(string: "https://github.com/NotoChen/Auleum/releases/tag/v\(version)")!,
            assetName: "Auleum-\(version).zip",
            assetURL: URL(string: "https://github.com/NotoChen/Auleum/releases/download/v\(version)/Auleum-\(version).zip")!,
            checksumName: "Auleum-\(version).SHA256SUMS",
            checksumURL: URL(string: "https://github.com/NotoChen/Auleum/releases/download/v\(version)/Auleum-\(version).SHA256SUMS")!,
            publishedAt: nil
        )
    }

    private func sampleStaged(_ version: String = "0.2.0") -> StagedUpdate {
        let root = URL(fileURLWithPath: "/tmp/auleum-staged-test-\(version)", isDirectory: true)
        return StagedUpdate(
            release: sampleRelease(version),
            appURL: root.appendingPathComponent("Auleum.app"),
            archiveURL: root.appendingPathComponent("Auleum-\(version).zip"),
            stagingDirectory: root,
            logURL: root.appendingPathComponent("update.log")
        )
    }

    @Test("Offline automatic check failure preserves ready staged update")
    func offlineAutoCheckPreservesReady() {
        var sm = UpdateStateMachine(currentVersion: "0.1.0")
        let started1 = sm.beginCheck(manual: false, autoCheckEnabled: true)
        #expect(started1)
        let action = sm.finishCheck(
            .available(sampleRelease()),
            manual: false,
            isBusy: true,
            autoInstallEnabled: true
        )
        if case .startDownload = action {
            // expected
        } else {
            Issue.record("Expected startDownload")
        }

        // Cannot start another check while downloading
        let startedWhileDownloading = sm.beginCheck(manual: false, autoCheckEnabled: true)
        #expect(!startedWhileDownloading)

        let stagedAction = sm.finishDownload(
            sampleStaged(),
            manual: false,
            isBusy: true,
            autoInstallEnabled: true
        )
        if case .none = stagedAction {} else {
            Issue.record("Should defer install while busy")
        }
        #expect(sm.state.phase == .ready)
        #expect(sm.state.canInstall)

        // Subsequent automatic check fails offline -> ready state must survive
        let started2 = sm.beginCheck(manual: false, autoCheckEnabled: true)
        #expect(started2)
        sm.finishCheckFailure("network offline", manual: false)
        #expect(sm.state.phase == .ready)
        #expect(sm.state.canInstall)

        // Becoming idle triggers install exactly once
        let installAction = sm.installIfIdle(isBusy: false, autoInstallEnabled: true)
        if case .triggerInstall = installAction {} else {
            Issue.record("Expected triggerInstall when idle")
        }
        #expect(sm.state.phase == .installing)
        // Second call is idempotent no-op
        let duplicate = sm.installIfIdle(isBusy: false, autoInstallEnabled: true)
        if case .none = duplicate {} else {
            Issue.record("Expected no duplicate install")
        }
    }

    @Test("Config round-trips new remote input-only and excluded display fields")
    func configNewFieldsRoundTrip() throws {
        let original = AuleumConfig(
            remoteActivateOnInputOnly: false,
            excludedDisplayUUIDs: [" UUID-A ", "", "UUID-A", "UUID-B"]
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(decoded.remoteActivateOnInputOnly == false)
        #expect(decoded.excludedDisplayUUIDs == ["UUID-A", "UUID-B"])
    }
}
