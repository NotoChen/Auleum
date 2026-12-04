# 幕帘（Auleum）0.1.0

幕帘（Auleum）是一个 macOS 菜单栏可见性开关：它用输出层 gamma 纯色盖住显示器，拦下物理键鼠，但让拥有录屏权限的 Agent 继续通过 ScreenCaptureKit 截图、录屏和合成输入。

## 下载

- `Auleum-0.1.0.dmg`：推荐安装包。
- `Auleum-0.1.0.zip`：应用压缩包（供内置自动更新与手动解压使用）。
- `*.sha256`：对应单个产物的 SHA-256。
- `Auleum-0.1.0.SHA256SUMS`：zip 与 DMG 的合并校验清单。

要求 macOS 14 或更高版本。当前使用 ad-hoc 签名，没有 Apple Developer ID 公证。

## 首次打开

首次打开可能在 Gatekeeper 处被拦截，二选一：

1. 在 Finder 中右键「幕帘」（`Auleum.app`），选择「打开」。
2. 放入 `/Applications` 后执行：

```bash
xattr -dr com.apple.quarantine /Applications/Auleum.app
```

首次启动后，在「系统设置 → 隐私与安全性」勾选「幕帘」的**录屏与系统录音**和**设备控制和数据访问**（旧版 macOS 为「辅助功能」）。

## 0.1.0 更新亮点

### 新特性

- **中文显示名「幕帘」**：系统（Finder、Spotlight、登录项、权限列表）和应用界面统一显示为「幕帘」，底层 `Auleum.app`、CLI 与配置完全向后兼容。
- **远程控制兼容 + 按需激活**：支持 UU 远程、向日葵、AnyDesk、RustDesk、ToDesk、Parsec、屏幕共享等；默认「仅远控输入时激活」，后台常驻远控服务平时不削弱本机手势拦截与指针隐藏，收到第一帧远控输入立即生效，5 分钟无远控输入自动回落。
- **多屏按屏选择遮挡范围**：设置页可按显示器独立勾选参与遮挡的屏幕（纯 gamma），`auleumctl on/protect/scene` 支持 `--display-id <ID>`。
- **窗口 / 应用级截图与录屏**：新增 `auleumctl windows`、`auleumctl capture --window/--app`、`auleumctl record start --window/--app`，幕帘开启期间 Agent 可直接采集单个应用窗口；`capture --all` 改为并发采集。
- **保护统计摘要**：状态面板与 `auleumctl status` 展示累计保护时长、会话次数与物理误触拦截次数。

### 核心修复与架构优化

- 回归纯输出层 gamma 幕帘，移除会触发窗口遮挡导致 Chromium/WebKit 暂停合成的覆盖窗口。
- `InputGuard` 迁至独立高优先级 `CFRunLoop` 线程，5 个快捷键合并为单个 `GlobalHotkeyDispatcher` 事件 tap；补拦亮度/媒体/功能键，修复 Karabiner 长按 Esc 与 Touch ID 路由。
- 修复 `Shield` 副屏失败误撤健康屏、撤幕后 Night Shift / True Tone 冻结、认证层层级偏低与切层闪露、4Hz 堆分配抖动。
- `ControlServer` 改 `DispatchSource` + `panic` 快通道；补全 `O_CLOEXEC` / `POSIX_SPAWN_CLOEXEC_DEFAULT`；自动更新加 3xx 域名拦截、ETag/304、流式 SHA-256、修复 `ps` 判定与 `launchctl kickstart`。
- 修复 `Recorder` 停止期误杀与 writer 状态风险、`AuditLog` 流式校验与 20MB 轮转、`PermissionWindow` 定时器泄漏、`HealthWatchdog` 跨线程竞态、锁屏期认证误触发及 `SettingsWindow` 事件驱动重构。
