import Foundation
import Testing
@testable import AuleumKit

@Suite("CLI 安装、Shell 补全与菜单栏倒计时")
struct CLICompletionCountdownTests {
    @Test("菜单栏倒计时在待命、关闭或不限时时返回 nil")
    func countdownHiddenWhenInactiveOrDisabled() {
        #expect(MenuBarCountdown.label(veilOn: false, enabled: true, remainingSeconds: 300) == nil)
        #expect(MenuBarCountdown.label(veilOn: true, enabled: false, remainingSeconds: 300) == nil)
        #expect(MenuBarCountdown.label(veilOn: true, enabled: true, remainingSeconds: 0) == nil)
        #expect(MenuBarCountdown.label(veilOn: true, enabled: true, remainingSeconds: -10) == nil)
    }

    @Test("菜单栏倒计时格式化分钟与小时")
    func countdownFormatsCompactLabels() {
        #expect(MenuBarCountdown.label(veilOn: true, enabled: true, remainingSeconds: 1) == "<1m")
        #expect(MenuBarCountdown.label(veilOn: true, enabled: true, remainingSeconds: 59) == "<1m")
        #expect(MenuBarCountdown.label(veilOn: true, enabled: true, remainingSeconds: 60) == "1m")
        #expect(MenuBarCountdown.label(veilOn: true, enabled: true, remainingSeconds: 61) == "2m")
        #expect(MenuBarCountdown.label(veilOn: true, enabled: true, remainingSeconds: 2520) == "42m")
        #expect(MenuBarCountdown.label(veilOn: true, enabled: true, remainingSeconds: 3600) == "1h")
        #expect(MenuBarCountdown.label(veilOn: true, enabled: true, remainingSeconds: 3601) == "1h1m")
        #expect(MenuBarCountdown.label(veilOn: true, enabled: true, remainingSeconds: 7200) == "2h")
    }

    @Test("旧版配置文件缺少 showMenuBarCountdown 时默认开启")
    func configDefaultsMenuBarCountdownToTrue() throws {
        let legacyJSON = ##"{"veilColor":"#000000"}"##
        let decoded = try JSONDecoder().decode(AuleumConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.showMenuBarCountdown == true)

        var custom = AuleumConfig()
        custom.showMenuBarCountdown = false
        let encoded = try JSONEncoder().encode(custom)
        let roundtripped = try JSONDecoder().decode(AuleumConfig.self, from: encoded)
        #expect(roundtripped.showMenuBarCountdown == false)
    }

    @Test("Shell 补全包含所有子命令与场景名")
    func shellCompletionCoversCommandsAndScenes() {
        let zsh = ShellCompletion.script(for: .zsh)
        #expect(zsh.hasPrefix("#compdef auleumctl"))
        #expect(zsh.contains("compdef _auleumctl auleumctl"))
        #expect(zsh.contains("--bitrate"))
        #expect(zsh.contains("--window"))

        let bash = ShellCompletion.script(for: .bash)
        #expect(bash.contains("complete -F _auleumctl_complete auleumctl"))
        #expect(bash.contains("--display-id"))

        for entry in ShellCompletion.subcommands {
            #expect(zsh.contains("'\(entry.name):"))
            #expect(bash.contains(entry.name))
        }
        for scene in AuleumScene.allCases {
            #expect(zsh.contains(scene.rawValue))
            #expect(bash.contains(scene.rawValue))
        }
    }

    @Test("CLIInstaller 可在可写目录安装、查状态、避免冲突并安全卸载")
    func cliInstallerLifecycleInTempDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("auleum-cli-test-\(UUID().uuidString)")
        let binDir = root.appendingPathComponent("bin")
        let appMacOS = root.appendingPathComponent("Auleum.app/Contents/MacOS")
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: appMacOS, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let fakeCLI = appMacOS.appendingPathComponent("auleumctl")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: fakeCLI)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCLI.path)

        let before = CLIInstaller.status(
            bundledCLI: fakeCLI.path,
            candidateDirectories: [binDir.path],
            fileManager: fm
        )
        #expect(before.isInstalled == false)
        #expect(before.preferredTargetPath == binDir.appendingPathComponent("auleumctl").path)

        let installResult = CLIInstaller.install(
            bundledCLI: fakeCLI.path,
            candidateDirectories: [binDir.path],
            allowAdminPrompt: false,
            fileManager: fm
        )
        guard case .success(let installedPath) = installResult else {
            Issue.record("安装失败：\(installResult)")
            return
        }
        #expect(installedPath == binDir.appendingPathComponent("auleumctl").path)

        let afterInstall = CLIInstaller.status(
            bundledCLI: fakeCLI.path,
            candidateDirectories: [binDir.path],
            fileManager: fm
        )
        #expect(afterInstall.isInstalled == true)
        #expect(afterInstall.installedPath == installedPath)

        let uninstallResult = CLIInstaller.uninstall(
            candidateDirectories: [binDir.path],
            allowAdminPrompt: false,
            fileManager: fm
        )
        guard case .success(let removedPath) = uninstallResult else {
            Issue.record("卸载失败：\(uninstallResult)")
            return
        }
        #expect(removedPath == installedPath)
        #expect(!fm.fileExists(atPath: installedPath))

        // 冲突保护：非 auleumctl 的普通文件不能被覆盖或误删
        let conflictURL = binDir.appendingPathComponent("auleumctl")
        try Data("other-tool".utf8).write(to: conflictURL)
        let conflictStatus = CLIInstaller.status(
            bundledCLI: fakeCLI.path,
            candidateDirectories: [binDir.path],
            fileManager: fm
        )
        #expect(conflictStatus.isInstalled == false)
        #expect(conflictStatus.conflictPath == conflictURL.path)

        let blockedInstall = CLIInstaller.install(
            bundledCLI: fakeCLI.path,
            candidateDirectories: [binDir.path],
            allowAdminPrompt: false,
            fileManager: fm
        )
        #expect(blockedInstall == .failure(.conflictExists(conflictURL.path)))

        let blockedUninstall = CLIInstaller.uninstall(
            targetPath: conflictURL.path,
            candidateDirectories: [binDir.path],
            allowAdminPrompt: false,
            fileManager: fm
        )
        #expect(blockedUninstall == .failure(.conflictExists(conflictURL.path)))
        #expect(fm.fileExists(atPath: conflictURL.path))
    }

    @Test("shellQuote 正确转义含空格与单引号的路径")
    func shellQuoteEscapesSpecialChars() {
        #expect(CLIInstaller.shellQuote("/Applications/Auleum.app") == "'/Applications/Auleum.app'")
        #expect(CLIInstaller.shellQuote("/tmp/O'Brien/bin") == "'/tmp/O'\\''Brien/bin'")
    }
}
