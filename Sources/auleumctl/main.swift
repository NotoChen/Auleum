import AuleumKit
import Foundation

func usage() -> Never {
    print("""
    auleumctl — 控制幕帘（Auleum）

      auleumctl on [--minutes N] [--display-id ID]
                                               升起幕帘（纯色 + 拦截物理输入）
      auleumctl protect [--minutes N] [--display-id ID]
                                               同 on；并设置本次保护时长
      auleumctl scene <away|meeting|guest|focus> [--minutes N] [--display-id ID]
                                               使用场景预设起幕
      auleumctl off                           请求解除（双击 Esc / 快捷键 → 验证）
      auleumctl remote on|off|auto|status     远程兼容：手动开/关/恢复自动识别
      auleumctl panic                         应急强制撤幕（不验指纹，需本地 shell）
      auleumctl status                        查看状态（JSON，含真实调用方与近期摘要）
      auleumctl doctor                        自检：权限 / 屏 / gamma 纯色 / tap / 审计链 / 自启

      auleumctl windows                       列出可单独截取的应用窗口（CGWindowID）
      auleumctl capture [--out PATH] [--display N | --display-id ID | --all | --window ID | --app NAME]
                        [--cursor] [--region x,y,w,h] [--client NAME]
                                               截取桌面或单个窗口/应用（画面中不含幕帘）
      auleumctl record start [--out PATH] [--display N | --display-id ID | --window ID | --app NAME]
                             [--fps 30] [--bitrate 8000000] [--client NAME]
      auleumctl record stop

      auleumctl audit [N]                     最近 N 条审计（默认 20）
      auleumctl audit --verify                校验审计哈希链

      auleumctl install-agent                 安装开机自启（LaunchAgent）
      auleumctl uninstall-agent               移除开机自启
      auleumctl agent-status                  查看自启状态
      auleumctl completion <zsh|bash>         输出 Shell 自动补全脚本

    远端命令返回 JSON；失败时退出码 1。doctor 输出为纯文本。
    """)
    exit(2)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

struct ParsedArgs {
    let positionals: [String]
    let flags: Set<String>
    let values: [String: String]
}

func parseArgs(
    _ raw: [String],
    booleanFlags: Set<String> = [],
    valueFlags: Set<String> = []
) -> ParsedArgs {
    var positionals: [String] = []
    var flags: Set<String> = []
    var values: [String: String] = [:]
    var index = 0
    while index < raw.count {
        let token = raw[index]
        if token == "--help" || token == "-h" {
            usage()
        }
        if booleanFlags.contains(token) {
            flags.insert(token)
            index += 1
            continue
        }
        if valueFlags.contains(token) {
            guard index + 1 < raw.count else {
                fail("\(token) 缺少参数值")
            }
            let next = raw[index + 1]
            if next.hasPrefix("--") && (booleanFlags.contains(next) || valueFlags.contains(next)) {
                fail("\(token) 缺少参数值")
            }
            values[token] = next
            index += 2
            continue
        }
        if token.hasPrefix("-") {
            fail("未知选项：\(token)")
        }
        positionals.append(token)
        index += 1
    }
    return ParsedArgs(positionals: positionals, flags: flags, values: values)
}

func integerOption(_ parsed: ParsedArgs, flag: String, range: ClosedRange<Int>) -> Int? {
    guard let raw = parsed.values[flag] else { return nil }
    guard let value = Int(raw), range.contains(value) else {
        fail("\(flag) 必须是 \(range.lowerBound)–\(range.upperBound) 的整数")
    }
    return value
}

func uint32Option(_ parsed: ParsedArgs, flag: String) -> UInt32? {
    guard let raw = parsed.values[flag] else { return nil }
    guard let value = UInt32(raw), value > 0 else {
        fail("\(flag) 必须是 1–4294967295 的整数")
    }
    return value
}

func clientName(from parsed: ParsedArgs) -> String? {
    parsed.values["--client"] ?? ProcessInfo.processInfo.environment["AULEUM_CLIENT"]
}

func daemonPath() -> String {
    let installed = "/Applications/Auleum.app/Contents/MacOS/auleumd"
    if FileManager.default.isExecutableFile(atPath: installed) { return installed }
    let selfURL = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
        .resolvingSymlinksInPath()
    let sibling = selfURL.deletingLastPathComponent().appendingPathComponent("auleumd").path
    if FileManager.default.isExecutableFile(atPath: sibling) { return sibling }
    fail("找不到可执行的 auleumd（已检查 \(installed) 与 \(sibling)）")
}

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { usage() }
args.removeFirst()

if command == "-h" || command == "--help" || command == "help" {
    usage()
}

/// 本地命令（不需要 auleumd 在跑）
switch command {
case "install-agent":
    let parsed = parseArgs(args)
    guard parsed.positionals.isEmpty else { fail("install-agent 不接受位置参数") }
    let exe = daemonPath()
    if let error = LaunchAgent.install(executable: exe) {
        fail("安装失败：\(error)")
    }
    print("已安装开机自启：\(LaunchAgent.plistURL.path)")
    print("程序：\(exe)")
    exit(0)
case "uninstall-agent":
    let parsed = parseArgs(args)
    guard parsed.positionals.isEmpty else { fail("uninstall-agent 不接受位置参数") }
    if let error = LaunchAgent.uninstall() {
        fail("移除失败：\(error)")
    }
    print("已移除开机自启")
    exit(0)
case "agent-status":
    let parsed = parseArgs(args)
    guard parsed.positionals.isEmpty else { fail("agent-status 不接受位置参数") }
    let status = LaunchAgent.status()
    print("plist：\(status.installed ? "已安装" : "未安装")  \(LaunchAgent.plistURL.path)")
    print("launchd：\(status.loaded ? "已加载" : "未加载")")
    if let exe = status.executablePath { print("程序：\(exe)") }
    exit(0)
case "completion":
    let parsed = parseArgs(args)
    guard parsed.positionals.count == 1,
          let shell = ShellCompletion.Shell(rawValue: parsed.positionals[0].lowercased()) else {
        fail("completion 需要指定 shell：zsh 或 bash（例如：auleumctl completion zsh）")
    }
    print(ShellCompletion.script(for: shell))
    exit(0)
default:
    break
}

let request: ControlRequest
switch command {
case "on", "protect":
    let parsed = parseArgs(args, valueFlags: ["--minutes", "--display-id"])
    guard parsed.positionals.isEmpty else { fail("\(command) 不接受位置参数") }
    request = ControlRequest(
        cmd: command,
        displayID: uint32Option(parsed, flag: "--display-id"),
        minutes: integerOption(parsed, flag: "--minutes", range: 0...1440)
    )
case "scene":
    let parsed = parseArgs(args, valueFlags: ["--minutes", "--display-id"])
    guard parsed.positionals.count == 1,
          let scene = AuleumScene(rawValue: parsed.positionals[0]) else {
        fail("场景必须是 away、meeting、guest 或 focus")
    }
    request = ControlRequest(
        cmd: "scene",
        displayID: uint32Option(parsed, flag: "--display-id"),
        minutes: integerOption(parsed, flag: "--minutes", range: 0...1440),
        scene: scene.rawValue
    )
case "off", "status", "doctor", "panic", "windows":
    let parsed = parseArgs(args)
    guard parsed.positionals.isEmpty else { fail("\(command) 不接受位置参数") }
    request = ControlRequest(cmd: command)
case "remote":
    let parsed = parseArgs(args)
    guard parsed.positionals.count <= 1 else { fail("remote 只接受一个动作：on、off、auto 或 status") }
    let action = (parsed.positionals.first ?? "status").lowercased()
    guard ["on", "off", "auto", "status"].contains(action) else {
        fail("remote 需要 on、off、auto 或 status")
    }
    request = ControlRequest(cmd: "remote", remote: action)
case "capture":
    let parsed = parseArgs(
        args,
        booleanFlags: ["--all", "--cursor"],
        valueFlags: ["--out", "--display", "--display-id", "--region", "--client", "--window", "--app"]
    )
    guard parsed.positionals.isEmpty else { fail("capture 不接受位置参数：\(parsed.positionals.joined(separator: " "))") }
    let displayArg = parsed.values["--display"]
    let all = parsed.flags.contains("--all") || displayArg == "all"
    let windowID = uint32Option(parsed, flag: "--window")
    let appQuery = parsed.values["--app"]
    if windowID != nil && appQuery != nil {
        fail("--window 与 --app 不能同时指定")
    }
    if (windowID != nil || appQuery != nil) && (all || displayArg != nil || parsed.values["--display-id"] != nil || parsed.values["--region"] != nil) {
        fail("--window / --app 不能与 --all / --display / --display-id / --region 同时使用")
    }
    let displayIndex: Int?
    if all {
        displayIndex = nil
    } else if let raw = displayArg {
        guard let parsedIndex = Int(raw), (0...63).contains(parsedIndex) else {
            fail("--display 必须是 0–63 的整数，或 all")
        }
        displayIndex = parsedIndex
    } else {
        displayIndex = nil
    }
    request = ControlRequest(
        cmd: "capture",
        out: parsed.values["--out"],
        display: displayIndex,
        displayID: all ? nil : uint32Option(parsed, flag: "--display-id"),
        cursor: parsed.flags.contains("--cursor"),
        region: parsed.values["--region"],
        allDisplays: all,
        client: clientName(from: parsed),
        windowID: windowID,
        app: appQuery
    )
case "record":
    guard let action = args.first else { usage() }
    let rest = Array(args.dropFirst())
    if action == "start" {
        let parsed = parseArgs(
            rest,
            valueFlags: ["--out", "--display", "--display-id", "--window", "--app", "--fps", "--bitrate", "--client"]
        )
        guard parsed.positionals.isEmpty else { fail("record start 不接受位置参数") }
        let windowID = uint32Option(parsed, flag: "--window")
        let appQuery = parsed.values["--app"]
        if windowID != nil && appQuery != nil {
            fail("--window 与 --app 不能同时指定")
        }
        if (windowID != nil || appQuery != nil) && (parsed.values["--display"] != nil || parsed.values["--display-id"] != nil) {
            fail("--window / --app 不能与 --display / --display-id 同时使用")
        }
        request = ControlRequest(
            cmd: "record_start",
            out: parsed.values["--out"],
            display: integerOption(parsed, flag: "--display", range: 0...63),
            displayID: uint32Option(parsed, flag: "--display-id"),
            fps: integerOption(parsed, flag: "--fps", range: 1...60),
            bitrate: integerOption(parsed, flag: "--bitrate", range: 0...200_000_000),
            client: clientName(from: parsed),
            windowID: windowID,
            app: appQuery
        )
    } else if action == "stop" {
        let parsed = parseArgs(rest)
        guard parsed.positionals.isEmpty else { fail("record stop 不接受位置参数") }
        request = ControlRequest(cmd: "record_stop")
    } else {
        usage()
    }
case "audit":
    let parsed = parseArgs(args, booleanFlags: ["--verify"])
    if parsed.flags.contains("--verify") {
        guard parsed.positionals.isEmpty else { fail("audit --verify 不接受位置参数") }
        let result = AuditLog.verify()
        if result.ok {
            if let reason = result.reason {
                if result.legacy > 0 {
                    print("审计检查通过：\(result.legacy) 条旧格式记录（\(reason)）")
                } else {
                    print("审计检查通过：\(reason)")
                }
            } else if result.legacy > 0 {
                print("审计链完整：\(result.count) 条（另有 \(result.legacy) 条旧格式记录）")
            } else {
                print("审计链完整：\(result.count) 条")
            }
            exit(0)
        }
        print("审计链断裂：第 \(result.brokenAtLine ?? -1) 行，\(result.reason ?? "")")
        exit(1)
    }
    let count: Int
    if let raw = parsed.positionals.first {
        guard parsed.positionals.count == 1,
              let parsedCount = Int(raw), parsedCount > 0, parsedCount <= 10_000 else {
            fail("审计条数必须在 1–10000 之间")
        }
        count = parsedCount
    } else {
        count = 20
    }
    request = ControlRequest(cmd: "audit", display: count, limit: count)
default:
    usage()
}

do {
    let response = try ControlClient.send(request)
    if command == "doctor" {
        print(response.message)
        exit(response.ok ? 0 : 1)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(response), let text = String(data: data, encoding: .utf8) {
        print(text)
    }
    exit(response.ok ? 0 : 1)
} catch {
    fail("auleumctl: \(error)")
}
