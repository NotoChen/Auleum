<div align="center">

<br/>

<img src="docs/assets/app-icon.png" width="108" alt="幕帘 Auleum 图标">

<h1>幕帘 · Auleum</h1>

<p><strong>人眼见幕，Agent 见屏。</strong></p>

<p>面向 macOS（Apple Silicon）的纯输出层可见性开关 —— 用显示器 gamma 纯色挡住物理视线、拦截物理键鼠，同时让拥有录屏权限的 Agent 与远控继续看见真实桌面。</p>

<p>
  <a href="https://github.com/NotoChen/Auleum/releases"><img src="https://img.shields.io/github/v/release/NotoChen/Auleum?style=flat-square&amp;label=release&amp;color=b8894a" alt="Release"></a>
  <a href="https://github.com/NotoChen/Auleum/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/NotoChen/Auleum/ci.yml?branch=main&amp;style=flat-square&amp;label=CI" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-1c1c1e?style=flat-square&amp;logo=apple&amp;logoColor=white" alt="macOS 14+ Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-5.9-1c1c1e?style=flat-square&amp;logo=swift&amp;logoColor=F05138" alt="Swift 5.9">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-444444?style=flat-square" alt="License: MIT"></a>
</p>

<p>
  <a href="README.md">English</a> &nbsp;·&nbsp; <strong>简体中文</strong>
</p>

<p>
  <a href="#工作方式">工作方式</a> &nbsp;·&nbsp;
  <a href="#核心能力">核心能力</a> &nbsp;·&nbsp;
  <a href="#快速安装">快速安装</a> &nbsp;·&nbsp;
  <a href="#命令行-auleumctl">命令行</a> &nbsp;·&nbsp;
  <a href="#已知边界">已知边界</a> &nbsp;·&nbsp;
  <a href="https://github.com/NotoChen/Auleum/releases">下载安装包</a>
</p>

<br/>

<img src="docs/assets/showcase.webp" width="960" alt="幕帘（Auleum）暗色与浅色状态面板预览">

</div>

<br/>

## 为什么不是锁屏，也不是普通黑窗？

离开工位、会议室投屏或访客经过时，如果你正让 AI Agent 在电脑上操作浏览器、IDE 或桌面应用，常见方案各有硬伤：

| 维度 | 幕帘（Auleum） | macOS 系统锁屏 | 传统全屏覆盖窗 |
|---|:---:|:---:|:---:|
| 人眼看不到屏幕内容 | 是（输出层 gamma 纯色） | 是 | 是 |
| Agent 通过 ScreenCaptureKit 实时截屏/录屏 | **真实桌面** | 失效（切入 loginwindow） | 截到黑窗或受限 |
| Chromium / WebKit 保持正常渲染不休眠 | **正常合成**（无遮挡窗口） | 暂停 | 触发窗口遮挡判定而暂停 |
| 拦截本机物理键鼠，放行 Agent 合成输入 | **按来源精准分流** | 全部阻断 | 通常无来源分流 |
| Touch ID 撤幕与远控按需兼容 | **原生支持** | 仅系统解锁 | 视实现而定 |

> [!IMPORTANT]
> 幕帘不是系统锁屏。会话保持解锁状态，第三方采集才能继续工作；它的定位是「物理视线与物理键鼠的可见性边界」。

---

## 工作方式

```mermaid
flowchart LR
    FB["Framebuffer<br/>真实桌面持续合成"]
    FB -->|"ScreenCaptureKit（独立按需助手）"| AG["Agent / 远控<br/>获取真实画面与窗口"]
    FB -->|"显示输出层 gamma LUT"| VEIL["纯色幕帘<br/>无覆盖窗口 · 不触发遮挡"]
    VEIL -->|"物理显示输出"| EYE["人眼仅见纯色"]

    style FB fill:#1c1c1e,stroke:#b8894a,stroke-width:1.5px,color:#f5f2eb
    style VEIL fill:#1c1c1e,stroke:#b8894a,stroke-width:1.5px,color:#f5f2eb
    style AG fill:#141518,stroke:#4a4d55,stroke-width:1px,color:#e5e2dc
    style EYE fill:#141518,stroke:#4a4d55,stroke-width:1px,color:#e5e2dc
```

幕帘只修改显示输出阶段的 gamma 查找表，不创建任何常驻覆盖窗口：系统像素照常合成，Chromium / WebKit 不被标记为遮挡，Agent 的整屏、区域、单窗口截图与录屏拿到的始终是真实桌面；人眼看到的则是均匀纯色。

---

## 核心能力

<table>
<tr>
<td width="50%" valign="top">

**纯输出层 gamma 幕帘与分屏选择**  
不建覆盖窗，支持任意 `#RRGGBB` 纯色；多显示器下可按持久 UUID 在设置中排除指定屏幕，或用 CLI `--display-id` 单次指定。

</td>
<td width="50%" valign="top">

**高优先级事件 tap 精准输入分流**  
主事件与手势 tap 运行在独立高优先级 `CFRunLoop` 线程：本机物理键鼠、媒体键与触控板手势全部拦截，Agent 合成事件透明送达。

</td>
</tr>
<tr>
<td width="50%" valign="top">

**按需激活的远程控制兼容**  
支持 UU 远程、向日葵、AnyDesk、RustDesk、ToDesk、TeamViewer、Parsec、屏幕共享等。后台驻留时保持待命（`auto-standby`），收到首帧远控输入即激活，5 分钟无远控输入自动回落。

</td>
<td width="50%" valign="top">

**Touch ID 默认出口与多重兜底**  
认证时在 990/991 层先建认证黑窗与内嵌 Touch ID 卡片再恢复 gamma，不闪桌面；可选开启系统密码兜底，并保留本地终端 `auleumctl panic` 应急出口。

</td>
</tr>
<tr>
<td width="50%" valign="top">

**免重启录屏授权与窗口级采集**  
ScreenCaptureKit 采集与录屏拆至独立按需助手，**两项权限授权均无需重启主程序**。支持整屏、区域、多屏并发以及 `--window` / `--app` 窗口级截图与 H.264 MP4 分片录屏。

</td>
<td width="50%" valign="top">

**场景预设、菜单栏倒计时与原生更新**  
内置离开 / 会议 / 访客 / 专注 4 个场景与单 tap 全局快捷键；定时保护期间支持菜单栏可选精简倒计时（`42m`）、真实 HID 空闲自动起幕、分星期定时保护与带 SHA-256 校验的原生自动更新。

</td>
</tr>
</table>

---

## 快速安装

### 环境要求

| 项目 | 说明 |
|---|---|
| 系统 | **macOS 14+（Apple Silicon）** |
| 认证硬件 | 带 Touch ID 的 Mac 或键盘（无 Touch ID 可在设置中开启系统密码兜底） |
| 运行方式 | 纯本地菜单栏应用，零账号、零云服务、零后台遥测 |

### Homebrew（推荐）

一行安装 `Auleum.app`、自动把 `auleumctl` 暴露进 `PATH`，并跳过 ad-hoc 构建的 Gatekeeper 隔离提示：

```bash
brew install --cask --no-quarantine notochen/tap/auleum
```

### 直接下载或从源码构建

- **直接安装**：从 [GitHub Releases](https://github.com/NotoChen/Auleum/releases) 下载最新 `Auleum-<version>.dmg`（系统中文显示名为 **幕帘**）。
- **源码构建**（仅需 Command Line Tools，无需完整 Xcode）：

```bash
./Scripts/make_app.sh              # 生成 build/Auleum.app（单次并行编译）
INSTALL=1 ./Scripts/make_app.sh    # 原子替换安装到 /Applications/Auleum.app
```

### 首次打开（macOS 15+ Gatekeeper）

当前开源分发使用 ad-hoc 签名，没有付费 Apple Developer ID 公证。若手工下载 DMG 且未通过 Homebrew `--no-quarantine` 安装，二选一：

1. 放入 `/Applications` 后在终端清除隔离标记（推荐）：
   ```bash
   xattr -dr com.apple.quarantine /Applications/Auleum.app
   ```
2. 尝试双击打开一次后，前往「系统设置 → 隐私与安全性」底部点击「仍要打开」。

### 权限授权（均免重启）

首次启动后跟随拖拽浮窗在「系统设置 → 隐私与安全性」授权两项权限：

| 权限项 | 用途 | 是否需要重启 |
|---|---|:---:|
| **设备控制和数据访问**（旧版为「辅助功能」） | 开启幕帘防窥、物理键鼠与快捷键拦截（仅此项即可开启核心防窥） | **无需重启** |
| **录屏与系统录音** | 供 `auleumctl` 截图、录屏与窗口枚举使用（由独立按需助手执行） | **无需重启** |

> [!NOTE]
> 由于 ad-hoc 签名的代码身份绑定二进制哈希，覆盖重装新构建后需要在权限列表移除旧项并重新拖入勾选（全程依然免重启）。

---

## 命令行（`auleumctl`）

通过 Homebrew 安装时 `auleumctl` 会自动加入 `PATH`；若通过 DMG 或源码安装，可在「设置 → 通用」点击 **安装 CLI** 一键链接到 `/opt/homebrew/bin/auleumctl`（或 `/usr/local/bin/auleumctl`）。CLI 本身无需单独授任何系统权限：

```bash
# 幕帘与场景
auleumctl on                                       # 立即开启幕帘
auleumctl protect --minutes 60                     # 开启并设置 60 分钟保护
auleumctl on --display-id 2                        # 仅遮挡指定显示器
auleumctl scene away                               # 使用场景预设（away / meeting / guest / focus）
auleumctl off                                      # 发起验证并撤幕

# 窗口 / 应用 / 桌面采集（幕帘开启时依然获取真实画面）
auleumctl windows                                  # 列出可单独采集的可见应用窗口 ID
auleumctl capture --out /tmp/shot.png              # 截取主屏（支持 --all / --display-id / --region / --cursor）
auleumctl capture --window 1234 --out /tmp/win.png # 按窗口 ID 单独截图
auleumctl capture --app Safari --out /tmp/app.png  # 按应用名或 Bundle ID 截图
auleumctl record start --window 1234 --out /tmp/v.mp4
auleumctl record stop                              # 停止并收尾 H.264 MP4

# 远程兼容、状态自检与 Shell 补全
auleumctl remote on | off | auto | status          # 控制远程兼容模式
auleumctl status                                   # JSON 状态（含实时调用方与累计保护统计）
auleumctl doctor                                   # 全链路自检（权限 / gamma / tap / 审计链 / 自启）
auleumctl audit --verify                           # 校验防篡改哈希链
eval "$(auleumctl completion zsh)"                 # 开启 zsh Tab 自动补全（也支持 bash）
```

---

## 更多用法与参考

<details>
<summary><strong>快捷操作、撤幕手势与菜单栏状态指示</strong></summary>

- **起幕 / 撤幕快捷键**：默认 `⌃⌥⌘C`；4 个场景默认 `⌃⌥⌘1`–`⌃⌥⌘4`（可在「设置 → 场景」自定义）。
- **物理双击 `Esc`**：默认 0.7 秒内双击直接唤起 Touch ID 卡片；按住 `Esc` 达 2 秒同样触发验证。
- **取消认证**：Touch ID 卡片显示期间再次按本机物理 `Esc` 取消并回到幕帘（远控 `Esc` 不会误取消本机认证）。
- **菜单栏状态与倒计时**：常规待命为纯色模板图标；幕帘开启（琥珀色）、后台录制中（红色）或保护降级（橙色）时右下角显示轻量状态点；定时保护期间可选在图标旁显示精简剩余时长（如 `42m`）。

</details>

<details>
<summary><strong>URL Scheme（供 Raycast / Shortcuts / Alfred 调用）</strong></summary>

```bash
open "auleum://on"
open "auleum://protect?minutes=60"
open "auleum://off"
open "auleum://status"
open "auleum://settings"
```

</details>

<details>
<summary><strong>应急自救（卡住了怎么办）</strong></summary>

如果 Touch ID 异常、外接屏失联或需要跳过验证立即恢复画面，在任意本机终端执行：

```bash
auleumctl panic
# 或：/Applications/Auleum.app/Contents/MacOS/auleumctl panic
```

或直接结束进程（`pkill -x auleumd`）——进程退出时 macOS 内核会自动归还 gamma 色表并销毁事件 tap。此外主线程若连续 8 秒无心跳，后台看门狗也会自动退出进程以恢复桌面与输入。

</details>

<details>
<summary><strong>常用配置字段速查</strong></summary>

配置文件路径：`~/Library/Application Support/Auleum/config.json`（`0600` 权限写入，支持手工编辑后重开设置或重启生效）。

| 字段 | 默认值 | 说明 |
|---|:---:|---|
| `veilColor` | `"#000000"` | 输出层 gamma 纯色（`#RRGGBB`） |
| `holdToAuthSeconds` | `2` | 长按 `Esc` 触发验证时长（1–5 秒） |
| `doubleEscapeSeconds` | `0.7` | 双击 `Esc` 窗口（0.3–1.5 秒） |
| `allowPasswordFallback` | `false` | Touch ID 不可用/失败时允许系统密码面板兜底 |
| `showMenuBarCountdown` | `true` | 定时保护期间在菜单栏图标旁显示精简剩余时长（`42m`） |
| `remoteCompatibilityEnabled` | `true` | 开启远程控制兼容 |
| `remoteActivateOnInputOnly` | `true` | 仅收到远控输入时激活，5 分钟无输入回落待命 |
| `excludedDisplayUUIDs` | `[]` | 按持久 UUID 排除不参与遮挡的显示器 |
| `defaultProtectionMinutes` | `0` | 默认保护时长（0 表示不限时） |

完整字段、场景模板与自动化配置见 [docs/configuration.md](docs/configuration.md)。

</details>

<details>
<summary><strong>同类项目对比</strong></summary>

- [Lockpaw](https://github.com/sorkila/lockpaw)：覆盖层、Agent hook、Touch ID/密码 fallback 与分发更完整，但锁屏属于可被采集到的覆盖窗口。
- [acamarata/curtain](https://github.com/acamarata/curtain)：面向 Screen Sharing 的物理/远程输入分流，不解决本机 Agent 的 framebuffer 采集透明性。

</details>

---

## 已知边界

我们更看重把边界说透，而不是夸大安全承诺：

- **不是软件级安全沙箱**：只区分操作系统用户，不隔离同用户下的其他进程；同用户可调用 `panic` 或结束进程。
- **不防硬件级截获**：gamma 作用于显示输出层而非 framebuffer，本机有权限程序、远程屏幕共享与 HDMI 采集卡仍可看到真实画面——这正是 Agent 透明采集的前提。
- **不支持图案或文字遮罩**：gamma LUT 没有空间坐标，幕帘只能是纯色，避免任何覆盖窗口破坏下层应用合成。
- **系统锁屏会暂停遮挡**：切到系统锁屏/登录界面时会自动恢复 gamma 以便输入密码，解锁后立即重新涂黑。
- **失败严格保持幕帘**：事件 tap 失效或权限被撤销时不会自动撤幕，而是保持遮挡、标为降级并持续重试；应急出口始终为 `auleumctl panic`。

深入架构说明、完整配置与实机验证记录见：
[架构与可靠性](docs/architecture.md) &nbsp;·&nbsp; [配置参考](docs/configuration.md) &nbsp;·&nbsp; [验证记录](docs/verification.md) &nbsp;·&nbsp; [更新日志](CHANGELOG.md)

---

## 开发与测试

```bash
./Scripts/test.sh              # 运行全套单元测试（124 tests / 20 suites）
./Scripts/package_release.sh   # 校验签名与 plist，输出 dist/ 下的 zip、DMG 与 SHA256SUMS
```

项目采用 MIT 协议开源，详见 [LICENSE](LICENSE)。
