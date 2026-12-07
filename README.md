<p align="center">
  <img src="docs/assets/app-icon.png" width="104" alt="Auleum 应用图标">
</p>

<h1 align="center">Auleum（幕帘）</h1>

<p align="center">
  <strong>人看不到屏幕，Agent 的截图和录屏仍然拿到真实桌面。</strong>
</p>

<p align="center">
  <a href="https://github.com/NotoChen/Auleum/releases"><img src="https://img.shields.io/github/v/release/NotoChen/Auleum?label=release" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-1c1c1e?logo=apple&amp;logoColor=white" alt="macOS 14+">
</p>

它把显示器的 gamma 输出改成纯色，盖住人眼看到的内容；framebuffer 和窗口本身不受影响。与此同时，拥有录屏权限的 Agent 通过 `auleumctl` 继续截图、录屏和合成输入，物理键盘和鼠标则由 Auleum 拦下，默认只留 Touch ID 作为正常出口（也可以显式开启密码兜底）。

适合离开工位、会议投屏或访客经过时：既挡住人的视线，又不打断正在运行的 Agent。

> [!IMPORTANT]
> 这不是锁屏。系统锁屏会把会话切到 loginwindow，第三方采集直接失效；幕帘是解锁状态下的遮挡层，所以 Agent 才能继续工作。

## 工作方式

```mermaid
flowchart LR
    FB["framebuffer<br/>真实桌面"]
    FB -->|ScreenCaptureKit| AG["Agent<br/>拿到真实桌面"]
    FB -->|gamma 输出层| VEIL["纯色幕帘"]
    VEIL -->|人眼| EYE["看不到桌面"]
    classDef accent stroke:#b87333,stroke-width:1.5px
    class FB,VEIL accent
```

幕帘只改显示器的 gamma 查找表：屏幕上的每个像素仍由系统正常合成，应用继续出帧，Agent 的整屏截图、窗口截图和录屏都拿到未遮挡的桌面。人眼看到的则是统一的纯色。

> [!NOTE]
> Agent 采集的边界：gamma 幕帘不创建覆盖窗口，所以不会触发 macOS 的窗口遮挡判定，WebKit/Chromium 等应用不会因为幕帘暂停合成。它也不改变 framebuffer，硬件采集卡和 HDMI 输出可能仍会看到真实画面；需要防止物理采集时，应同时关闭外接输出或使用系统锁屏。

## 主要能力

- **物理输入拦截**：按事件来源区分物理、远控和合成输入；物理键鼠、滚轮、触控板和系统手势被吞掉，Agent 的合成点击和键盘正常送达。
- **远程控制兼容**：默认开启。识别 UU 远程、向日葵、AnyDesk、RustDesk、ToDesk、TeamViewer、Parsec、屏幕共享等进程；默认开启「仅远控输入时激活」（常驻远控守护进程未操控时停留在待命态 `auto-standby`，不削弱本机手势拦截与隐藏光标，收到第一帧远控输入即切入 `auto-active` 并在 5 分钟空闲后自动回落）。幕帘期间放行远控键鼠、显示鼠标指针、放行系统手势，并允许远控端用双击 Esc 或撤幕快捷键发起验证，本机物理键鼠仍然拦截。gamma 幕帘没有覆盖窗口，远控和 Agent 的合成点击会直接落到下层应用；远控模式下切幕后主动让出应用焦点，键盘输入留给前台应用。可自动识别，也可用状态面板或 `auleumctl remote on|off|auto` 手动切换。远控输入发起的撤幕在开启密码兜底后使用系统密码面板，未开启兜底时保持幕帘并记录提示，因为 Touch ID 需要本地手指；本机物理输入仍优先 Touch ID。
- **默认 Touch ID 出口**：双击 <kbd>Esc</kbd>、长按 <kbd>Esc</kbd>、全局快捷键、`auleumctl off` 都进入同一个验证流程；验证界面是幕帘内的自定义 Touch ID 卡片（指纹比对仍由系统完成），不会弹系统认证面板；认证失败或取消时回到幕帘。密码兜底默认关闭，开启后 Touch ID 不可用、验证失败或锁定时改用系统密码面板，期间物理键鼠放行给面板，合成输入仍被拦截。Touch ID 不可用、权限撤销、tap 失效、覆盖失败或睡眠时都保持幕帘；锁屏时让系统登录界面可见、解锁后立即补涂，幕帘状态不撤销。`panic` 和结束进程是仅有的应急出口，不走认证。
- **场景**：离开、会议、访客、专注四套预设，可独立配置保护时长和快捷键。
- **自动化**：空闲自动起幕、每日定时保护、默认保护时长；所有自动路径只负责起幕或发起 Touch ID，不会自动解锁。
- **多屏与热插拔**：按 `CGDirectDisplayID` 定位屏幕；显示器变化时先给新增屏幕补 gamma，再释放旧目标，避免露出一帧桌面。
- **控制面与审计**：本地 socket + `auleumctl`，截图/录屏记录真实调用方；审计日志带哈希链。
- **内置更新**：启动后和每 6 小时检查 GitHub Releases；发现新版本后下载 `Auleum-<version>.zip`，用 Release 里的 SHA-256 校验，再校验 Bundle ID、版本号和代码签名。自动安装在幕帘关闭且未录制时进行，安装后重启；也可以在设置或状态面板手动检查、下载和安装。

## 安装

| 项目 | 要求 |
|---|---|
| 系统 | macOS 14+ |
| 硬件 | 带 Touch ID 的 Mac 或键盘；没有 Touch ID 时需在设置中开启密码兜底 |
| 工具链 | Command Line Tools；不需要完整 Xcode |
| 权限 | 两项：设备控制和数据访问（旧版为辅助功能）、录屏与系统录音 |
| 运行 | 本地运行，不需要账号或云服务 |

```bash
./Scripts/make_app.sh          # 产物：build/Auleum.app
open build/Auleum.app
```

安装到 `/Applications`：

```bash
INSTALL=1 ./Scripts/make_app.sh
```

发布包见 [GitHub Releases](https://github.com/NotoChen/Auleum/releases)：每个版本提供 `Auleum-<version>.dmg`、`Auleum-<version>.zip` 和对应的 SHA-256 校验文件。应用内置更新检查，默认会自动下载并安装新版本；也可以在「设置 → 更新」里关闭自动检查或手动触发。

项目使用 ad-hoc 签名，没有 Apple Developer ID 公证；在解决签名与公证之前，`brew` 也无法绕过 Gatekeeper。首次打开若被 Gatekeeper 拦截（macOS 15+ 已移除 Finder「右键 → 打开」绕过），二选一：

1. 终端清除隔离标记（推荐）：

```bash
xattr -dr com.apple.quarantine /Applications/Auleum.app
```

2. 尝试双击打开一次后，前往「系统设置 → 隐私与安全性」底部点击「仍要打开」。

首次启动后，在「系统设置 → 隐私与安全性」授予两项权限（**均无需重启主程序**）：

1. **设备控制和数据访问**（旧版 macOS 为「辅助功能」）：主防窥与物理键鼠拦截，勾上即刻生效；只授此项即可直接开启幕帘防窥。
2. **录屏与系统录音**：供内置截图、录屏与窗口枚举使用。采集由独立按需助手在后台按次拉起执行，授权时助手未运行，**不会触发主程序「退出并重新打开」弹窗**。

设置页和权限引导会显示可拖拽的图标；两项权限都变绿后浮窗自动收起。

> [!WARNING]
> ad-hoc 代码身份会随构建变化。重装后需要在权限面板里移除旧项再拖入当前版本重新勾选（免重启）。

## 使用

菜单栏图标左键打开状态面板；设置、场景和退出入口都在面板里。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/dashboard-dark.jpg">
    <img src="docs/assets/dashboard-light.jpg" width="360" alt="Auleum 状态面板：幕帘已遮挡，显示保护时长、解除按钮和延长选项">
  </picture>
  <br>
  <sub>状态面板 · 已遮挡</sub>
</p>

### 快捷操作

| 动作 | 方式 |
|---|---|
| 起幕 | <kbd>⌃⌥⌘C</kbd>、`auleumctl on` 或状态面板 |
| 带时长起幕 | `auleumctl protect --minutes 30` 或对应场景快捷键 |
| 撤幕 | 双击 <kbd>Esc</kbd>、再按 <kbd>⌃⌥⌘C</kbd>、或 `auleumctl off`，然后通过 Touch ID（开启密码兜底时可用系统密码） |
| 取消认证 | 认证框或密码面板显示期间再按一次 <kbd>Esc</kbd> |
| 应急撤幕 | `auleumctl panic` 或 `pkill -TERM auleumd` |

### 命令行

```bash
auleumctl on [--minutes N] [--display-id ID]          # 起幕（可指定单屏）
auleumctl protect --minutes 30 [--display-id ID]      # 起幕并设置保护时长
auleumctl scene away --minutes 120 [--display-id ID]  # 场景起幕：away / meeting / guest / focus
auleumctl off                                         # 请求解除（Touch ID / 密码兜底）
auleumctl panic                                       # 应急强制撤幕，不验指纹
auleumctl status                                      # JSON 状态（含近期会话复盘摘要）
auleumctl doctor                                      # 权限 / 屏 / gamma / tap / 快捷键 / Touch ID / 密码兜底 / 远程兼容 / 审计链
auleumctl remote on|off|auto                          # 远程兼容：手动开 / 手动关 / 回到自动识别
auleumctl remote status                               # 远程兼容状态、检测到的远控工具与输入计数

auleumctl windows                                     # 列出可单独截取/录制的应用窗口（CGWindowID）
auleumctl capture --out shot.png [--all | --display-id 1 | --region x,y,w,h | --window ID | --app NAME] [--cursor]
auleumctl record start --out rec.mp4 [--display N | --display-id ID | --window ID | --app NAME] [--fps 30] [--bitrate 8000000]
auleumctl record stop

auleumctl audit 20                  # 最近 20 条审计
auleumctl audit --verify            # 校验哈希链
auleumctl install-agent             # 开机自启
auleumctl uninstall-agent
auleumctl agent-status
```

### URL

```text
auleum://on?minutes=30
auleum://protect?minutes=30
auleum://off
auleum://status
auleum://settings
```

`minutes` 会限制在 0–1440；`off` 仍走 Touch ID。URL 有意不支持 `panic`。

`capture` / `record` 会从 socket peer PID 和父进程链识别真实调用方，例如 `Codex`、`Claude`、`Terminal` 或 `python3`，并写入审计。`--client` / `AULEUM_CLIENT` 只是任务标签，不是身份认证。

> [!TIP]
> 不确定哪里没配好？运行 `auleumctl doctor`，它会逐项检查权限、屏幕、gamma、tap、快捷键、Touch ID 和审计链。

### 卡住了怎么办

1. `auleumctl panic`：走本地 socket 强制撤幕，不验指纹。
2. `pkill -TERM auleumd`：进程退出后 macOS 恢复 gamma，黑幕和输入限制一起消失。
3. 没有可用 Touch ID 且未开启密码兜底时不会允许起幕。若幕帘开启后 Touch ID 失效且已开启密码兜底，再次触发撤幕会改用系统密码面板；未开启兜底时快捷键、`auleumctl off` 和非输入来源只会记录 `biometrics_unavailable` 审计并保持幕帘，请使用 `panic` / 结束进程应急撤幕。远控输入同样受密码兜底开关限制，未开启时会保持幕帘并提示。
4. 输入 tap 失效或权限被撤销时，幕帘也会保持。画面仍然遮挡，但物理键鼠可能已经不被拦截；请修复权限，或用 `panic` / 结束进程应急撤幕。

## 场景与自动化

| 场景 | 快捷键 | 默认时长 |
|---|:---:|---:|
| 离开 | <kbd>⌃⌥⌘1</kbd> | 120 分钟 |
| 会议 | <kbd>⌃⌥⌘2</kbd> | 60 分钟 |
| 访客 | <kbd>⌃⌥⌘3</kbd> | 30 分钟 |
| 专注 | <kbd>⌃⌥⌘4</kbd> | 90 分钟 |

场景只影响当前这次会话，不修改全局幕帘颜色或自动化设置。每个场景可以覆盖保护时长和快捷键。

自动化支持空闲起幕、每日定时保护和默认保护时长。所有自动路径到点只发起验证（默认 Touch ID）；系统睡眠、权限失效或覆盖失败都不会自动撤幕，而是保持遮挡、记录降级并重试；锁屏时暂时让出登录界面，解锁后立即补涂。

## 设置

菜单栏图标 → 状态面板 → 设置。设置窗口分六页：

| 页面 | 内容 |
|---|---|
| 幕帘 | Esc 手势、快捷键、幕帘颜色、鼠标指针、密码验证兜底、远程控制兼容、自动识别远控、开机自启、合盖继续运行 |
| 自动化 | 空闲起幕、每日定时、时段结束验证、默认保护时长 |
| 场景 | 四个场景的保护时长和快捷键 |
| 更新 | 自动检查、自动下载安装、立即检查、版本与发布说明 |
| 权限 | 两项权限状态和系统设置入口 |
| 诊断 | 复制诊断信息、打开审计日志、打开配置文件 |

保存后立即生效。支持 <kbd>⌘S</kbd> 保存、<kbd>⌘1</kbd>–<kbd>⌘6</kbd> 切换页面、<kbd>Esc</kbd> 关闭；有未保存修改时会询问保存、不保存或取消。

## 更新

默认开启自动更新检查。Auleum 启动后 8 秒检查一次，此后每 6 小时检查 `github.com/NotoChen/Auleum/releases/latest`；发现新版本后自动下载 `Auleum-<version>.zip`，用 Release 提供的 SHA-256 校验，再校验 Bundle ID、版本号和代码签名。只有幕帘关闭且没有录制时才会安装，安装后自动重启。如果当时正在保护，更新会保持「已就绪」，等撤幕或结束录制后再安装。

手动入口有两个：

- 菜单栏状态面板底部的刷新按钮。
- 「设置 → 更新」里的「检查更新」和「下载并安装」。

自动检查可以在设置里关闭；关闭后仍然可以手动检查。更新包只从 GitHub Releases 下载，Auleum 不上传设备信息。ad-hoc 签名意味着每次更新后 macOS 可能重新要求确认两项隐私权限。

## 配置

配置文件：`~/Library/Application Support/Auleum/config.json`

> [!NOTE]
> 文件以 `0600` 权限写入；非法值会回退到安全默认值。手工编辑后重启 `auleumd` 或重新保存设置即可生效。

常用字段：

| 字段 | 默认值 | 说明 |
|---|:---:|---|
| `veilColor` | `"#000000"` | gamma 幕帘颜色 |
| `allowPasswordFallback` | `false` | Touch ID 不可用或验证失败时允许系统密码验证 |
| `remoteCompatibilityEnabled` | `true` | 幕帘期间放行远控输入、显示指针并放行系统手势 |
| `remoteAutoDetectEnabled` | `true` | 检测到常见远控进程时自动进入远程兼容模式 |
| `automaticUpdateChecksEnabled` | `true` | 启动后和每 6 小时检查 GitHub Releases |
| `automaticUpdateInstallsEnabled` | `true` | 自动下载、校验并安装新版本 |
| `holdToAuthSeconds` | `2` | 长按 Esc 的认证阈值 |
| `defaultProtectionMinutes` | `0` | 默认保护时长，0 表示不限时 |
| `remoteActivateOnInputOnly` | `true` | 仅收到远控输入时激活远程兼容（5 分钟空闲回落待命） |
| `excludedDisplayUUIDs` | `[]` | 按显示器持久 UUID 排除不遮挡的屏幕（全排除时自动兜底全部） |

完整字段、取值范围和场景配置见 [docs/configuration.md](docs/configuration.md)。

## 边界

- **不是锁屏**：会话保持解锁，第三方采集才能继续工作；系统一旦锁屏，采集立即失效。
- **默认需要 Touch ID**：密码兜底默认关闭；开启后 Touch ID 不可用或验证失败时使用系统密码面板，密码始终由 macOS 处理，Auleum 不接触明文。没有可用验证方式时不会允许起幕；Apple Watch/Companion 还没有接入。
- **不是软件安全边界**：只区分用户，不隔离同一用户下的进程；同用户可以调用 `panic`、结束进程或自行申请 TCC。
- **gamma 改的是显示输出，不是 framebuffer**：本机截图、录屏和远程屏幕共享读取 framebuffer 时仍能看到真实桌面。这是 Agent 继续工作的前提，也意味着它不是远程隐私工具。
- **幕帘是纯色，不是半透明遮罩**：`veilColor` 没有 alpha；gamma 表没有空间信息，无法在幕帘上显示文字、图片、时钟或进度消息。
- **硬件输出不在保证范围内**：gamma 改的是系统合成后的显示输出，HDMI、采集卡等直接读取信号的通路可能仍看到真实画面。
- **挡不住物理动作**：电源键、长按强关、USB 设备接入不在事件流里。合盖运行只申请防休眠断言，真实行为由 macOS 电源策略决定。
- **合成事件需要来源 PID**：来源 PID 为 0 且 HID stateID 为 1 的事件按物理输入处理；带来源 PID、非 HID state 或带软件 userData 标记的事件按合成/远控输入处理。Agent 应通过 `CGEventSource` 投递点击和键盘。
- **远程兼容不是安全边界**：进程名单和 HID 设备识别用于兼容，不用于防伪；同一用户下的程序可以改名或直接投递合成事件。无法取得设备身份的虚拟 HID 输入在远程模式下仍按物理输入拦截，若某个远控工具的键盘仍不可用，`doctor` 的 `remote_hid_spi` 和进程列表可用于排查。
- **手势按模式处理**：严格模式下合成触控板手势也会被拦截；远程兼容模式下系统手势放行，Agent 仍应使用点击、键盘和截图。
- **自动化不会自动解锁**：空闲、定时和倒计时只负责起幕或发起 Touch ID。
- **失败不会自动撤幕**：tap 失效或权限撤销时画面仍保持遮挡，但物理输入可能已经不被拦截；这是严格保持幕帘的代价，应急出口是 `panic` 或结束进程。
- **锁屏会暂时撤销幕帘**：锁屏/切换用户时 gamma 会恢复，让系统登录界面可见；幕帘状态保持为开启，解锁后立即重新涂黑。这不是 `veil_off`，但登录界面期间桌面可见。
- **审计不是防篡改**：哈希链能发现中途修改、删除和损坏，不能防同一用户重写整份文件或截断末尾。

## 设计与可靠性

主程序 `auleumd` 负责菜单栏 UI、gamma 幕帘、输入拦截与 Touch ID；ScreenCaptureKit 截图、录屏和窗口枚举由独立按需助手 `AuleumCapture.app`（运行时同步到主包之外并经 LaunchServices 拉起）执行，拥有独立 TCC 归属且不常驻，授权录屏时无需重启主程序。Agent 通过 `auleumctl` 连接本地 socket，自身不持有录屏权限。

单实例、LaunchAgent、录制分片、审计哈希链、稳定屏幕身份、多屏热插拔先遮后换、gamma 精度、崩溃恢复、tap 失效 watchdog、主线程心跳和失败保持幕帘等设计见 [docs/architecture.md](docs/architecture.md)。

## 相关项目

- [Lockpaw](https://github.com/sorkila/lockpaw)：覆盖层、agent hook、Touch ID/密码 fallback 和分发更完整；但锁屏是可被采集到的 overlay。
- [acamarata/curtain](https://github.com/acamarata/curtain)：面向 Screen Sharing 的物理/远程输入分流，不解决本机 Agent 的截图透明性。
- [iwaller/curtain](https://github.com/iwaller/curtain)：同样使用 gamma 输出层和 Touch ID，验证记录扎实；有密码 fallback 和系统锁屏恢复。

详细对比见 [docs/architecture.md](docs/architecture.md#与相关项目)。

## 开发与测试

```bash
./Scripts/test.sh
```

只依赖 Command Line Tools；脚本会处理 Swift Testing 宏插件路径，用 Xcode 工具链时也可以直接 `swift test`。最近一次源码测试：**113 tests / 19 suites**。仓库不包含 CI；发布和产物校验走本地脚本。

测试机为 Apple M1、双屏、macOS 27.2；代码目标 macOS 14+，但 macOS 14/15 的 gamma、权限面板和 ScreenCaptureKit 行为仍需单独实测。历史验证记录见 [docs/verification.md](docs/verification.md)。

版本变化见 [CHANGELOG.md](CHANGELOG.md)，发布说明见 [RELEASE_NOTES.md](RELEASE_NOTES.md)。

## License

MIT。见 [LICENSE](LICENSE)。

---

<p align="center">
  <a href="docs/configuration.md">配置参考</a> ·
  <a href="docs/architecture.md">架构与可靠性</a> ·
  <a href="docs/verification.md">验证记录</a>
</p>
