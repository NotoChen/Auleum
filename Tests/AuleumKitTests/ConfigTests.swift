import Foundation
import Testing
@testable import AuleumKit

@Suite("Config")
struct ConfigTests {
    @Test("Decoded values are clamped")
    func decodedValuesAreClamped() throws {
        let data = Data(#"""
        {
          "holdToAuthSeconds": -3,
          "doubleEscapeSeconds": 9,
          "veilColor": "#12abEF",
          "safetyTimeoutSeconds": 9999999,
          "hideCursorDuringVeil": false
        }
        """#.utf8)

        let config = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(config.holdToAuthSeconds == 1.0)
        #expect(config.doubleEscapeSeconds == 1.5)
        #expect(config.veilColor == "#12ABEF")
        #expect(config.safetyTimeoutSeconds == 86_400)
        #expect(!config.hideCursorDuringVeil)
    }

    @Test("Missing and unknown fields use defaults")
    func unknownFieldsUseDefaults() throws {
        let data = Data(#"{"unknown":true,"holdToAuthSeconds":3.5}"#.utf8)
        let config = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(config.holdToAuthSeconds == 3.5)
        #expect(config.doubleEscapeSeconds == 0.7)
        #expect(config.veilColor == "#000000")
        #expect(config.safetyTimeoutSeconds == 0)
        #expect(config.hideCursorDuringVeil)
        #expect(!config.allowPasswordFallback)
    }

    @Test("Password fallback is off by default and round-trips")
    func passwordFallbackRoundTrips() throws {
        var config = try JSONDecoder().decode(
            AuleumConfig.self,
            from: Data("{}".utf8)
        )
        #expect(!config.allowPasswordFallback)

        config.allowPasswordFallback = true
        let decoded = try JSONDecoder().decode(
            AuleumConfig.self,
            from: JSONEncoder().encode(config)
        )
        #expect(decoded.allowPasswordFallback)
    }

    @Test("Invalid veil colors fall back to black")
    func invalidColorFallsBack() throws {
        let data = Data(#"{"veilColor":"not-a-color"}"#.utf8)
        let config = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(config.veilColor == "#000000")
    }

    @Test("Invalid hotkey falls back to the default binding")
    func invalidHotkeyFallsBack() throws {
        let data = Data(#"{"hotkeyKeyCode":8,"hotkeyModifiers":0}"#.utf8)
        let config = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(config.hotkeyKeyCode == HotkeyPolicy.keyCode)
        #expect(config.hotkeyModifiers == HotkeyPolicy.modifiers.rawValue)
    }

    @Test("Scene hotkeys have unique defaults and round-trip")
    func sceneHotkeysRoundTrip() throws {
        var config = try JSONDecoder().decode(
            AuleumConfig.self,
            from: Data("{}".utf8)
        )
        #expect(AuleumScene.allCases.map {
            config.sceneHotkey(for: $0).displayString
        } == ["⌃⌥⌘1", "⌃⌥⌘2", "⌃⌥⌘3", "⌃⌥⌘4"])
        let defaults = AuleumScene.allCases.map {
            config.sceneHotkey(for: $0)
        }
        #expect(Set(defaults.map {
            "\($0.keyCode):\($0.modifiers)"
        }).count == AuleumScene.allCases.count)

        config.sceneHotkeys["away"] = SceneHotkey(
            keyCode: 0,
            modifiers: [.maskControl, .maskAlternate]
        )
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(decoded.sceneHotkey(for: .away).keyCode == 0)
        #expect(decoded.sceneHotkey(for: .meeting) ==
            AuleumScene.meeting.defaultHotkey)
    }

    @Test("Invalid stored scene hotkeys fall back to that scene default")
    func invalidSceneHotkeyFallsBack() throws {
        let data = Data(#"""
        {
          "sceneHotkeys": {
            "away": {
              "keyCode": 8,
              "modifiers": 0
            },
            "meeting": {
              "keyCode": 19,
              "modifiers": 1835008
            }
          }
        }
        """#.utf8)
        let config = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(config.sceneHotkey(for: .away) ==
            AuleumScene.away.defaultHotkey)
        #expect(config.sceneHotkey(for: .meeting).keyCode == 19)
    }

    @Test("Automation settings use safe defaults")
    func automationDefaults() throws {
        let config = try JSONDecoder().decode(AuleumConfig.self, from: Data("{}".utf8))
        #expect(!config.idleAutoVeilEnabled)
        #expect(config.idleAutoVeilSeconds == 600)
        #expect(!config.scheduleEnabled)
        #expect(!config.scheduleAutoExit)
        #expect(config.defaultProtectionMinutes == 0)
        #expect(!config.clamshellModeEnabled)
    }

    @Test("Automation values are clamped")
    func automationClamps() throws {
        let data = Data(#"""
        {
          "idleAutoVeilSeconds": 5,
          "scheduleWeekdays": 999,
          "scheduleStartMinutes": -4,
          "scheduleEndMinutes": 99999,
          "defaultProtectionMinutes": 99999
        }
        """#.utf8)
        let config = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(config.idleAutoVeilSeconds == 60)
        #expect(config.scheduleWeekdays == 0b1111111)
        #expect(config.scheduleStartMinutes == 0)
        #expect(config.scheduleEndMinutes == 1439)
        #expect(config.defaultProtectionMinutes == 1440)
    }

    @Test("An empty weekday selection is preserved for a disabled schedule")
    func emptyWeekdaySelection() throws {
        let data = Data(#"{"scheduleEnabled":false,"scheduleWeekdays":0}"#.utf8)
        let config = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(config.scheduleWeekdays == 0)
        #expect(!config.scheduleEnabled)
    }

    @Test("Scene profiles use defaults and sanitize overrides")
    func sceneProfiles() throws {
        let data = Data(#"""
        {
          "sceneProfiles": {
            "away": {
              "protectionMinutes": 15
            },
            "meeting": {
              "protectionMinutes": 99999
            },
            "guest": {
              "protectionMinutes": -3
            },
            "unknown": {
              "protectionMinutes": 20
            }
          }
        }
        """#.utf8)
        let config = try JSONDecoder().decode(AuleumConfig.self, from: data)

        #expect(config.protectionMinutes(for: .away) == 15)
        #expect(config.protectionMinutes(for: .meeting) == 1440)
        #expect(config.protectionMinutes(for: .guest) == 0)
        #expect(config.protectionMinutes(for: .focus) ==
            AuleumScene.focus.defaultProtectionMinutes)
        #expect(config.sceneProfiles["unknown"] == nil)
    }

    @Test("Scene profiles round-trip without changing defaults")
    func sceneProfileRoundTrip() throws {
        var config = AuleumConfig.default
        config.sceneProfiles = [
            "away": AuleumSceneProfile(protectionMinutes: 180)
        ]
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(AuleumConfig.self, from: data)

        #expect(decoded.protectionMinutes(for: .away) == 180)
        #expect(decoded.protectionMinutes(for: .meeting) ==
            AuleumScene.meeting.defaultProtectionMinutes)
        #expect(AuleumScene.durationText(minutes: 120) == "2 小时")
        #expect(AuleumScene.durationText(minutes: 45) == "45 分钟")
        #expect(AuleumScene.durationText(minutes: 0) == "不限时")
    }

    @Test("Legacy scene minute overrides become profiles")
    func legacySceneMinutesBecomeProfiles() throws {
        let data = Data(#"""
        {
          "sceneProtectionMinutes": {
            "away": 45,
            "meeting": 120
          }
        }
        """#.utf8)
        let config = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(config.protectionMinutes(for: .away) == 45)
        #expect(config.protectionMinutes(for: .meeting) == 120)
    }

    @Test("Unknown keys are ignored without resetting the config")
    func unknownKeysAreIgnored() throws {
        let data = Data(#"""
        {
          "holdToAuthSeconds": 1.5,
          "legacyOverlayEnabled": false,
          "legacyLayout": "custom",
          "sceneProfiles": {
            "away": {
              "protectionMinutes": 30,
              "legacyFlag": true,
              "legacyMessage": "旧字段"
            }
          }
        }
        """#.utf8)
        let config = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(config.holdToAuthSeconds == 1.5)
        #expect(config.protectionMinutes(for: .away) == 30)
    }

    @Test("A wrong field type only resets that field")
    func wrongFieldTypeIsIsolated() throws {
        let data = Data(#"""
        {
          "holdToAuthSeconds": "soon",
          "doubleEscapeSeconds": 1.1,
          "allowPasswordFallback": true,
          "sceneHotkeys": "nope",
          "sceneProfiles": "nope"
        }
        """#.utf8)
        let config = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(config.holdToAuthSeconds == 2.0)
        #expect(config.doubleEscapeSeconds == 1.1)
        #expect(config.allowPasswordFallback)
        #expect(config.sceneHotkey(for: .away) ==
            AuleumScene.away.defaultHotkey)
        #expect(config.protectionMinutes(for: .away) ==
            AuleumScene.away.defaultProtectionMinutes)
    }

    @Test("A valid config file loads without an issue")
    func validConfigFileLoads() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let expected = AuleumConfig(allowPasswordFallback: true)
        try JSONEncoder().encode(expected).write(to: url)

        let result = AuleumConfig.loadResult(
            at: url,
            backupDirectory: directory
        )
        #expect(result.issue == nil)
        #expect(result.config.allowPasswordFallback)
    }

    @Test("A corrupt config file falls back to defaults and is backed up")
    func corruptConfigFileIsBackedUp() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let broken = Data(#"{"holdToAuthSeconds": "#.utf8)
        try broken.write(to: url)

        let result = AuleumConfig.loadResult(
            at: url,
            backupDirectory: directory
        )
        #expect(result.issue != nil)
        #expect(result.config == .default)

        let backups = try FileManager.default.contentsOfDirectory(
            atPath: directory.path
        ).filter { $0.hasPrefix("config.corrupt-") }
        #expect(backups.count == 1)
        let backup = try Data(
            contentsOf: directory.appendingPathComponent(backups[0])
        )
        #expect(backup == broken)
    }

    @Test("A missing config file is not reported as an issue")
    func missingConfigFileUsesDefaults() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let result = AuleumConfig.loadResult(
            at: directory.appendingPathComponent("config.json"),
            backupDirectory: directory
        )
        #expect(result.issue == nil)
        #expect(result.config == .default)
    }

    @Test("Update settings default on and decode independently")
    func updateSettings() throws {
        let defaults = AuleumConfig.default
        #expect(defaults.automaticUpdateChecksEnabled)
        #expect(defaults.automaticUpdateInstallsEnabled)

        let data = Data(#"""
        {
          "automaticUpdateChecksEnabled": false,
          "automaticUpdateInstallsEnabled": "not-a-bool"
        }
        """#.utf8)
        let config = try JSONDecoder().decode(AuleumConfig.self, from: data)
        #expect(config.automaticUpdateChecksEnabled == false)
        #expect(config.automaticUpdateInstallsEnabled)
    }

    @Test("Remote compatibility defaults on and round-trips")
    func remoteCompatibility() throws {
        let defaults = try JSONDecoder().decode(
            AuleumConfig.self,
            from: Data("{}".utf8)
        )
        #expect(defaults.remoteCompatibilityEnabled)
        #expect(defaults.remoteAutoDetectEnabled)

        var config = defaults
        config.remoteCompatibilityEnabled = false
        config.remoteAutoDetectEnabled = false
        let decoded = try JSONDecoder().decode(
            AuleumConfig.self,
            from: JSONEncoder().encode(config)
        )
        #expect(!decoded.remoteCompatibilityEnabled)
        #expect(!decoded.remoteAutoDetectEnabled)

        let partial = try JSONDecoder().decode(
            AuleumConfig.self,
            from: Data(#"{"remoteCompatibilityEnabled":false}"#.utf8)
        )
        #expect(!partial.remoteCompatibilityEnabled)
        #expect(partial.remoteAutoDetectEnabled)
    }
}
