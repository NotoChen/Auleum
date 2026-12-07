# Changelog

本项目使用语义化版本号。0.x 版本仍可能调整配置字段和界面结构。

## 0.1.3 — 2026-12-07

### CLI 生态、菜单栏倒计时与工程化分发

- **一键安装 `auleumctl` 到 `PATH`**：在「设置 → 通用」新增命令行工具卡片，优先无密码直链到 `/opt/homebrew/bin/auleumctl`（或提权链接 `/usr/local/bin/auleumctl`），内置非幕帘文件冲突保护，支持一键移除链接。
- **Shell 自动补全**：新增 `auleumctl completion zsh` 与 `auleumctl completion bash`，覆盖全部子命令、场景预设名和选项参数。
- **菜单栏精简倒计时**：定时保护期间可选在菜单栏图标旁显示剩余时长（如 `42m`、`1h15m`、`<1m`），待命或不限时自动还原为纯图标；对应配置 `showMenuBarCountdown`（默认开启）。
- **Homebrew Cask 与 Apple Silicon CI/Release**：新增 GitHub Actions Apple Silicon（`macos-15`）CI 与 `v*` tag 自动发布流水线，支持 `brew install --cask --no-quarantine notochen/tap/auleum` 一行安装并自动暴露 `auleumctl`；明确仅面向 Apple Silicon（macOS 14+），文档默认切换为英文 README（保留 `README.zh-CN.md`）。

## 0.1.2 — 2026-12-07

### 严重回归修复与深度加固

- **修复两个必发递归锁死锁（P0）**：
  - 修复 `InputGuard.handlePrimary()` 在物理按下 `Esc` 时持锁读取计算属性 `doubleEscapeSeconds` 导致的递归 `NSLock` 死锁；
  - 修复 `CaptureHelperClient.stopRecording()` 持 `session.lock` 调用 `currentFD()` 导致的递归 `NSLock` 死锁。
- **输入拦截与 `TapThread` 加固**：
  - `InputGuard.setEnabled(true)` 初始化当前物理 HID 修饰键快照，修复快捷键起幕后松开修饰键黏连；隔离非物理来源不污染 `lastModifierFlags`，明确拦截 `.deniedProcess` 及非远程模式下的 `.virtualDevice` `flagsChanged`；
  - `TapThread` 停止时同步等待 RunLoop 退出消除回调 UAF 风险，启动超时不再泄漏孤儿线程。
- **`Shield` 与控制面 / 看门狗可靠性修复**：
  - 修复 `Shield.restoreLevel()` 失败后永久卡在 `demotedForAuth` 认证黑窗态并误清 `veilDegraded` 的问题；
  - 修复 `Shield.refreshBlackout()` 二次刷新掩盖硬件镜像从属屏失败的问题；保留 `rebuildIfNeeded()` 的分屏子集并修复 `reconfigure(displayIDs: [])` 在认证态下未调用 `lower()`；
  - `ControlServer` 读取请求行后立刻归还 `readSlots`，避免大量慢命令排队饿死应急 `panic` 通道；
  - `HealthWatchdog.start()` 在锁内二次校验 generation 防 `stop()` 竞态泄漏心跳定时器。
- **采集助手与交互细节打磨**：
  - `CaptureHelperClient` 改用 IO 引用计数管理长连接 FD、支持 `.starting` 阶段 `abandonRecording()`、停录等待延长至 42s、同步后调用 `LSRegisterURL` 刷新元信息、长 `TMPDIR` 自动回退 `/tmp`、独立 `requestAccessQueue` 与强制探测追检；`Recorder` 启动阶段写入器失败不再抢发 `onUnexpectedStop`；
  - `doctor` 写探测与实时 `veilOn` 主线程同步防闪现桌面；未开启空闲/定时自动化时停掉 5s 定时器省电；手动检查「已是最新版本」5 秒后自动收起并即时刷新弹窗；菜单栏状态徽点静态缓存并增加 1pt 镂空描边。

## 0.1.1 — 2026-12-07

### 权限体验与核心修复

- **独立按需录屏助手（免重启授权）**：将 ScreenCaptureKit 截图、录屏与窗口枚举拆分到独立按需助手 `AuleumCapture.app`（运行时自动同步到 `~/Library/Application Support/Auleum/AuleumCapture.app` 并经 LaunchServices 拉起，拥有独立 TCC 归属，系统列表统一显示为「幕帘」），授权录屏权限时不再弹出「退出并重新打开」，主程序全程无需重启。
- **核心防窥与录屏权限解耦**：开启/恢复 gamma 幕帘与物理键鼠拦截改为仅校验辅助功能权限，无需等待录屏权限即可立即防窥；`doctor` 与状态面板区分呈现防窥就绪与采集就绪。
- **修复助手模式关键缺陷**：修复窗口/应用截图与录屏在助手主线程同步等待 `NSScreen` 引起的 30 秒死锁及多屏坐标系缩放错位；驱动助手 `RunLoop.main` 保证 `Recorder.onUnexpectedStop` 与 MP4 收尾完整送达；按 Bundle ID 排除主程序与助手自身窗口，避免设置/浮窗漏进截图与 `windows` 列表。
- **并发与资源加固**：消除 `CaptureHelperClient` 录制会话 FD 二次关闭与并发启动竞态，支持停录回写帧数、自动清除同步助手的 `com.apple.quarantine` 并清扫残留 socket/staging；`InputGuard` 合并热路径锁并修复修饰键切换误放行；`HealthWatchdog` 修复后台线程 `deinit` 定时器泄漏；`UpdateInstaller` 修复软链路径与 LaunchAgent 匹配校验。
- **性能与交互优化**：缓存最近会话统计，彻底消除状态面板开启时主线程 1 Hz 同步读取 2 MB 审计日志的卡顿；设置页与引导浮窗仅在需要时探测录屏权限；状态面板保留「检查更新 / 远程兼容」就地反馈并支持菜单栏状态徽点与部分遮挡提示；`Scripts/make_app.sh` 改为单次并行 `swift build -c release`（打包提速约 3 倍）并精简助手图标、原子安装；更新 macOS 15+ Gatekeeper 说明与全套文档。

## 0.1.0 — 2026-12-04

### 新特性与体验提升

- **中文显示名本地化为「幕帘」**：在 Finder、Spotlight、启动台、系统设置（隐私与安全性、登录项）以及应用内全部界面显示为「幕帘」，同时保持磁盘包路径 `Auleum.app`、Bundle ID、CLI 与数据目录向后兼容。
- **远程控制兼容模式与按需激活**：支持 UU 远程、向日葵、AnyDesk、RustDesk、ToDesk、Parsec、屏幕共享等远控工具；默认开启「仅远控输入时激活」，常驻后台服务平时不削弱本机手势拦截、光标隐藏和空闲自动起幕，收到第一帧远控输入即激活并在 5 分钟无远控输入后自动回落。
- **多屏按屏选择遮挡范围（纯 gamma）**：设置页支持按显示器持久 UUID 独立勾选参与遮挡的屏幕（全不选时自动兜底全部）；`auleumctl on` / `protect` / `scene` 支持 `--display-id <ID>` 单次指定目标屏幕。
- **窗口 / 应用级截图与录屏**：新增 `auleumctl windows`、`auleumctl capture --window <ID> | --app <NAME>` 以及 `auleumctl record start --window <ID> | --app <NAME>`，配合纯输出层 gamma 幕帘让 Agent 直取真实应用窗口；多屏 `--all` 改并发采集，PNG 走 `CGImageDestination` + `0600` 原子落盘。
- **轻量保护统计**：`session_summary` 审计补充记录物理误触拦截次数，`auleumctl status` 与状态面板展示累计保护时长、会话数与拦截次数。

### 架构优化与稳定性加固

- 彻底回归纯输出层 gamma 幕帘，移除会触发 macOS 窗口遮挡判定、导致下层 Chromium/WebKit 暂停合成的展示覆盖层。
- `InputGuard` 迁至独立高优先级 `CFRunLoop` 线程，主快捷键与 4 个场景快捷键合并为单个 `GlobalHotkeyDispatcher` 事件 tap；补拦 `NX_SYSDEFINED` 媒体/功能键，修复 Karabiner 长按 Esc 与优先 Touch ID、远控 Esc 误取消本机认证。
- `Shield` / `DisplayBlackout` 修复部分屏失败误撤健康屏的问题、撤幕归还 ColorSync（恢复 Night Shift / True Tone）、8-bit LUT 容差调整、认证遮挡层抬升至 990/991、复用缓冲消除 4Hz 主线程堆分配。
- `ControlServer` 改 `DispatchSource` 并为 `panic` 预留无阻塞快通道；`posix_spawn` 与锁/socket/审计全部补齐 `CLOEXEC`；自动更新复用共享 `URLSession`、校检 3xx 重定向域名、支持 ETag/304、流式边下边算 SHA-256、安装脚本修复 `ps -u` 与 `launchctl kickstart`。
- `Recorder` 修复停止封尾期被误判空闲及 `AVAssetWriter` 状态未校验崩溃风险；`AuditLog` 改流式分块校验与 20MB 自动轮转；`PermissionWindow` 修复多处定时器泄漏；`SettingsWindow` 移除 0.35s 轮询改事件驱动；拆出纯状态机 `UpdateStateMachine`、`RemoteActivityPolicy`、`DisplaySelectionPolicy` 补齐单元测试。

## 0.0.1 — 2026-11-25

首个公开版本。仓库名称统一为 `Auleum`；此前没有公开 release，也没有保留旧版本号或 CI 配置。

### 核心能力

- 幕帘使用输出层 gamma 纯色，不创建覆盖窗口；本机截图、录屏和 ScreenCaptureKit 采集仍能看到真实桌面。
- 设备控制和数据访问权限 + 录屏权限；Touch ID 是默认正常出口。
- 可选密码验证兜底（默认关闭）：没有可用 Touch ID 或指纹验证失败时改用系统密码面板，密码由 macOS 处理；面板期间物理键鼠放行给系统，合成输入仍被拦截。开启后没有 Touch ID 的 Mac 也能起幕。菜单栏和状态面板会按当前方式显示「等待 Touch ID」或「等待密码验证」。
- 起幕前检查可用验证方式；既没有 Touch ID、也没有开启密码兜底时拒绝起幕，避免开启后无法正常退出。
- 认证期间认证黑窗留在 Dock/菜单栏之上、系统 Touch ID 面板之下，验证前不会露出 Dock 或菜单栏。
- 撤幕认证改为幕帘内的自定义 Touch ID 卡片（`LAAuthenticationView`），不再弹系统认证面板；指纹比对仍由系统完成，卡片居中显示，Esc 取消。
- 双击 Esc、长按 Esc、全局快捷键和 `auleumctl off` 都进入同一认证流程。
- 撤幕审计记录请求来源；Touch ID 不可用时普通出口保持幕帘，只有 `panic` / 结束进程可应急撤幕。
- 失败路径严格保持幕帘：输入 tap 失效、权限撤销、系统睡眠或 gamma 覆盖失败都不再自动撤幕，而是记录降级并重试；锁屏/切换用户时临时让出登录界面，解锁后重建；`safetyTimeoutSeconds` 也改为发起 Touch ID。只有 Touch ID、`panic` 或进程退出会撤幕。
- 降级可观测：`status` 返回 `degraded` / `degraded_reason`，`doctor` 在降级时列出最近原因，菜单栏提示和状态面板同步显示；恢复后自动清空。
- 设置页新增「开机自启」开关，效果等同 `auleumctl install-agent` / `uninstall-agent`；变更写入 `launch_agent_changed` 审计，失败时保留窗口并提示原因。
- 配置损坏不再静默重置：原文件自动备份为 `config.corrupt-<时间戳>.json`，默认配置继续运行，`status` / `doctor` 与审计记录报告备份位置。
- 内置更新检查与自动升级：启动后和每 6 小时检查 GitHub Releases；下载 zip 后校验 SHA-256、Bundle ID、版本和代码签名，幕帘关闭且未录制时安装并重启。设置页和状态面板都可手动检查。
- 物理输入拦截、系统手势拦截、失效保持幕帘和主线程看门狗。
- 截图、录屏、区域截图、多屏截图和审计哈希链。

### 自动化与场景

- 空闲自动起幕、每日定时保护、跨午夜和按星期保护时段。
- 保护时长倒计时；到时只发起验证（默认 Touch ID），不直接露出桌面。
- 离开、会议、访客、专注四个场景预设，可分别配置保护时长和快捷键。
- 四个场景独立全局快捷键，默认 `⌃⌥⌘1`–`⌃⌥⌘4`，可在设置页录制。
- `auleumctl protect`、`auleumctl scene` 和 `auleum://` URL 控制。
- 设置窗口按屏幕自适应，支持未保存状态、快捷键和关闭确认。

### 命名与分发

- 应用、命令行、Bundle ID 和配置目录统一为 Auleum：`Auleum.app`、`auleumd`、`auleumctl`、`AuleumKit`、`io.github.notochen.auleum`、`~/Library/Application Support/Auleum`。
- GitHub 仓库名统一为 `NotoChen/Auleum`；移除无实际发布作用的 CI workflow，由本地 `Scripts/test.sh` 和 `Scripts/package_release.sh` 完成验证与打包。
- 配置字段和状态 JSON 使用 `veil` 作为「幕帘」的英文名，例如 `veilColor`、`"veil": "off"`。
- 不保留旧名称的配置迁移、URL scheme、环境变量或命令兼容入口。
- 首个公开版本为 0.0.1，提供 zip、DMG 和 SHA-256 校验文件；`./Scripts/test.sh` 为 **89 tests / 16 suites** 全通过。

### 已知边界

- 当前使用 ad-hoc 签名，没有 Apple Developer ID 公证。首次打开需要右键应用并选择「打开」。
- 重装或重新构建后，macOS 可能要求重新确认两项隐私权限。
- gamma 幕帘不改变硬件输出；HDMI、采集卡和私有采集 API 可能仍看到真实画面。
- 真实合盖行为仍取决于 macOS 电源策略和外接屏配置。
- 目标系统为 macOS 14+；公开验证主要来自 Apple Silicon 和当前 macOS 版本。

完整验证记录见 [docs/verification.md](docs/verification.md)。
