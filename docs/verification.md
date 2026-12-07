# 验证记录

Auleum 的采集透明性和失败保护来自实测，不是推断。旧版本的结果不代表当前版本；下表注明日期和版本。

测试机：Apple M1、双屏（内置 Retina + DELL 1920×1080）、macOS 27.2。目标系统是 macOS 14+，但 macOS 14/15 的 gamma 行为、权限面板名称和 ScreenCaptureKit 兼容性仍需单独实测。

2026-11-25 起公开版本号重置为 **0.0.1**；更早记录里的内部预发布编号也统一按 0.0.1 记录。

## 当前源码

2026-12-07（0.1.3 CLI 生态、菜单栏倒计时与工程化发布）：新增设置页一键链接 `auleumctl` 到 `PATH`（优先 `/opt/homebrew/bin`、安全防冲突覆盖）、`auleumctl completion zsh|bash` 自动补全、定时保护期间菜单栏可选精简倒计时（`showMenuBarCountdown`，15 秒低功耗刷新）；补充 GitHub Actions Apple Silicon CI 与自动发布工作流、Homebrew Cask（`notochen/tap/auleum`）及英文默认 README；124 个 Swift Testing 单元测试（20 个 Suite）全部通过。

2026-12-07（0.1.2 反向审查回归修复与并发深度加固）：修复 0.1.1 引入的两处递归 `NSLock` 死锁（`InputGuard` 物理按 `Esc`、`CaptureHelperClient.stopRecording()`），补全 `InputGuard` 快捷键起幕修饰键防黏连与 `TapThread` 同步退出、`CaptureHelperClient` IO 引用计数 FD 与 `.starting` 中止、`Shield.restoreLevel()` / 硬件镜像屏刷新 / `rebuildIfNeeded()` 分屏保留、`ControlServer` `panic` 抗拥塞与 `HealthWatchdog` 心跳竞态；同时补齐 `doctor` 主线程同步防闪屏、自动化空闲停表、`UpdateStateMachine` 手动已是最新自动收起与菜单栏徽点缓存。`./Scripts/test.sh` 为 **118 tests / 19 suites** 全通过（含真实 socketpair 录屏起停/中止与 24 并发慢命令下 `panic` 回归测试）。

2026-12-07（0.1.1 独立按需采集助手与全项目加固）：将 ScreenCaptureKit 截图、录屏和窗口枚举拆分至独立按需助手 `AuleumCapture.app`（运行时自动同步到 `~/Library/Application Support/Auleum/AuleumCapture.app` 并经 LaunchServices 拉起，系统权限列表统一显示为「幕帘」），实机验证授权录屏时不再弹「退出并重新打开」重启框，主程序全程免重启；核心防窥与录屏权限解耦（仅辅助功能即可开启 gamma 黑幕与物理输入拦截）。同步修复窗口/应用采集在助手主线程同步等待 `NSScreen` 的 30 秒死锁与多屏坐标系缩放错位、助手 `RunLoop.main` 与 MP4 异常停录收尾、按 Bundle ID 排除主程序与助手自身窗口、状态面板 1 Hz 主线程读取 2 MB 审计日志卡顿、设置页与浮窗无谓拉起助手、FD 二次关闭与并发录屏竞态、`InputGuard` 热路径锁与修饰键切换、`HealthWatchdog` 后台线程 `deinit` 泄漏；构建脚本合并为单次并行 `swift build -c release` 并精简助手图标。`./Scripts/test.sh` 为 **113 tests / 19 suites** 全通过。

2026-12-04（0.1.0 中文显示名「幕帘」与核心扩展）：中文本地化显示名实机验证在 Finder、Spotlight、系统设置权限/登录项中均显示为「幕帘」（底层保持 `Auleum.app` 与既有配置/CLI 兼容）；上线按真实远控输入激活的远程兼容模式（实机后台运行 4 个 `UU 远程` 驻留进程时正确保持 `auto-standby`）、按持久 UUID 分屏选择遮挡、窗口/应用级截图与录屏、认证遮挡层抬升至 990/991、`InputGuard` 迁入独立高优先级 `CFRunLoop` 线程、`GlobalHotkeyDispatcher` 单 tap 合并以及 `UpdateStateMachine`。`./Scripts/test.sh` 为 **102 tests / 17 suites** 全通过。

2026-12-01（gamma 幕帘截图覆盖实测）：安装版开启双屏幕帘（`black_display_ids=1,2`）后，自己用 `auleumctl`（ScreenCaptureKit 整屏/区域）、系统 `screencapture`（整屏/窗口）和 ScreenCaptureKit `desktopIndependentWindow`（窗口）分别验证截图。受控探针窗口为 800×500 点、2× 输出、纯蓝背景并每秒更新计时文字；幕帘开启期间 `NSWindow.occlusionState` 持续为 visible，连续两帧窗口截图有 5.64% 像素变化，说明应用仍在渲染。同一探针窗口在幕帘开/关下的对比：窗口截图平均绝对差 0.88（0.81% 像素变化，全部来自计时文字），区域截图 1.72（1.61%），整屏截图 0.69（1.05%），SCK 窗口截图 1.30（1.21%）；背景色和画面内容完全一致，没有变黑或变成幕帘颜色。区域截图与窗口截图像素差为 0.000；整屏裁切与区域截图平均差 0.719，幕帘关闭时同样为 0.717，属于采集色彩管线差异而非幕帘影响。另用系统窗口截图验证钉钉窗口和 Chromium 浏览器 Dia 窗口在幕帘开启时均能截到完整真实页面，Chromium 页面在测试期间继续渲染和切换。审计链完整（632 条），测试后 `panic` 撤幕、`degraded=no`。

2026-12-01（只保留 gamma 幕帘）：移除额外的全屏窗口层，产品只保留输出层 gamma 纯色幕帘。原因是遮挡实测表明：不透明全屏窗口会让 WindowServer 把下层窗口标记为完全遮挡，WebKit/Chromium 等应用随之暂停合成，与「Agent 仍能实时取帧」的初衷冲突。现在幕帘不创建任何覆盖窗口，因此不触发遮挡判定。场景只保留保护时长和快捷键；旧配置文件里的未知字段会被忽略而不会重置整份配置；认证期间仍先建 101 层黑窗、恢复 gamma、在 102 层显示 Touch ID 卡片，验证结束后先涂回 gamma 再关窗。设置窗口收敛为六页。`./Scripts/test.sh` 为 **93 tests / 14 suites** 全通过；已替换 `/Applications/Auleum.app`，两项 TCC 权限待重新授权后由用户真机确认。

2026-12-01（全项目健壮性修复）：按全项目审计做根因修复。录制改为拒绝覆盖已存在文件、只清理本次创建的文件、检查写入器失败/背压/PTS 单调性，零帧不再留下损坏文件；截图区域做有限性和范围校验，超时会取消后台任务；审计详情先清洗再写链字段，NaN/Infinity/`-0.0` 不再破坏哈希链，旧格式记录只允许出现在链首；LaunchAgent 在自己被 launchd 托管时不再 bootout 自杀，plist 原子写入并排空 launchctl 管道；更新包只接受 GitHub 域名和合法资产名，下载有大小上限，安装脚本等待父进程退出并用 `ditto`/`codesign` 校验后原子替换、失败回滚，进程用 `POSIX_SPAWN_SETSID` 脱离进程组；KERN_PROCARGS2 环境变量解析修正首字母被吞的问题。幕帘侧修复认证期间到期保护被丢弃、起幕失败未回滚、合成快捷键绕过和按住连发、`flagsChanged` 卡修饰键、Karabiner 键盘无法发起退出验证等问题。设置页修复快捷键录制被全局 tap 抢走、开机自启关闭后 launchd job 未卸载、外部配置变化不刷新、保存无关设置重置自动化窗口等问题。`./Scripts/test.sh` 为 **93 tests / 14 suites** 全通过。

2026-11-25（0.0.1 发布）：新增 GitHub Releases 更新检查与自动升级。启动后 8 秒检查一次、之后每 6 小时检查；下载 zip 后校验 SHA-256、Bundle ID、版本和代码签名，幕帘关闭且未录制时由安装脚本替换 app 并在新进程未启动时回滚。设置窗口新增「更新」页，状态面板新增更新卡片和手动检查按钮，`status` / `doctor` 暴露更新阶段。仓库名统一为 `NotoChen/Auleum`，版本重置为 0.0.1（build 1），移除 GitHub Actions CI；所有历史提交压缩为一次 commit，并发布 zip、DMG 和 SHA-256 产物。`./Scripts/test.sh` 为 **89 tests / 16 suites** 全通过。更新检查/下载/安装脚本的端到端替换和界面截图仍待本次发布流程完成后确认。

2026-11-25：修复认证期间露出 Dock/菜单栏的问题。用 `CGWindowListCopyWindowInfo` 实测系统 Touch ID 面板（`coreautha`）层级为 **1000**，Dock 为 **20**，菜单栏为 **24**；原实现把认证覆盖层降到 **0**，因此验证前会露出 Dock。现在认证黑窗使用 **101**（`.popUpMenu`），仍在 Dock/菜单栏之上、系统面板之下；新增层级不变量测试。`./Scripts/test.sh` 为 **71 tests / 14 suites** 全通过。

2026-11-25（同日稍后）：撤幕认证改为幕帘内的自定义 Touch ID 卡片，使用 Apple `LAAuthenticationView`（`LocalAuthenticationEmbeddedUI`）。样机确认指纹图标在卡片内渲染，系统 `coreautha` 的 1000 层认证面板不再出现；卡片窗口在 **102** 层，认证黑窗在 **101** 层。布局复测发现 `LAAuthenticationView` 会自己撑到 128×128，已按 128 重新排布并加容器裁剪，避免与文字重叠。同时起幕前增加 Touch ID 可用性检查：不可用时拒绝起幕，避免开启后无法退出。`./Scripts/test.sh` 为 **71 tests / 14 suites** 全通过。

2026-11-25（密码兜底）：新增 `allowPasswordFallback`，默认关闭。开启后 Touch ID 不可用（无硬件、被锁定或暂时不可用）或指纹验证失败时使用系统 `.deviceOwnerAuthentication` 密码面板，用户按 Esc 取消不回退；密码由 `coreautha` 处理，Auleum 不接触明文。面板期间输入策略改为放行物理键鼠、拦截合成键鼠和系统手势，物理 Esc 取消认证，鼠标指针临时显示；起幕守卫改为「Touch ID 可用，或密码兜底已开启且系统验证可用」。新增配置默认值/往返和输入策略测试。`./Scripts/test.sh` 为 **73 tests / 14 suites** 全通过；密码面板样式、合成输入拦截、Esc 取消和 `veil_off reason=password` 仍待在安装版上人工验证。

2026-11-25（降级可观测与配置保护）：`auleumctl status` 新增 `degraded` / `degraded_reason`，`doctor` 在降级时列出最近原因并把降级计入失败结论，菜单栏提示同步显示原因；恢复后清空。`doctor` 改为先在主线程快照配置、快捷键和电源状态，再在控制面队列执行审计校验和 SCK 探测，避免跨线程读 AppKit 状态。Touch ID 失败转入密码面板前先递增 generation，防止取消旧 context 触发的回调误判。配置文件无法解析时不再静默重置：原文件复制为 `config.corrupt-<时间戳>.json`（0600），默认配置继续运行，`status` / `doctor` 和审计 `config_load_failed` 都会报告。新增配置加载/损坏备份测试和单字段类型容错测试。状态面板新增「保护降级」卡片，设置页新增「开机自启」开关。`./Scripts/test.sh` 为 **81 tests / 15 suites** 全通过。

## 关键结论

| 日期 / 版本 | 验证项 | 结果 |
|---|---|---|
| 0.4.0 | gamma 黑幕下的采集 | 全屏截图亮度 58.81，关闭幕帘时 58.81；幕帘下录屏抽帧均值 59.6。采集读的是 framebuffer。 |
| 0.5.0 | CUA 截图一致性 | gamma 全黑前后同一张 CUA 截图均为 190,494 bytes，SHA-256 相同，采集链路未被黑幕污染。 |
| 0.5.1 | gamma 表精度 | 两块屏各 1024 个采样点；全零写入后读回全黑，写回原表后恢复，最大通道值 1.0。 |
| 0.5.1 | 重新授权后运行 | `doctor` 全部关键项可用；幕帘下双屏截图均值 56.2667 / 42.8961，关闭后 56.2668 / 42.8853，平均绝对差 0.1036 / 0.0662；2 秒录屏无黑幕。 |
| 2026-11-13 | 0.7.0 安装验收 | 双屏截图 3360×2100，均值 186.33；15fps 录屏 30 帧 / 2.07 秒，均值 185.67；记录 96 次物理输入拦截。 |
| 2026-11-13 | 0.8.1 安装验收 | 菜单栏图标与权限恢复完成；截图 3360×2100，2 秒录屏 21 帧，调用方归因为 Codex。 |
| 2026-11-17 | 0.0.1 自动化与多屏 | 空闲自动起幕约 63 秒触发；双屏 gamma 幕帘正常；保护到点只发起 Touch ID。 |
| 2026-11-25 | 认证期间覆盖层级 | 实测 Touch ID 面板 1000、Dock 20、菜单栏 24；认证黑窗调到 101，验证前不再露出 Dock/菜单栏。 |
| 2026-11-25 | 幕帘内 Touch ID 卡片 | `LAAuthenticationView` 样机：指纹图标在卡片内渲染，系统 1000 层认证面板未出现；卡片 102 层高于认证黑窗 101。 |
| 2026-12-01 | 覆盖窗口遮挡语义 | 两个独立 AppKit 应用实测：不透明覆盖窗口会让下层窗口的 `NSWindowOcclusionState` 变为不可见，`isOpaque = false` 不能绕过。该结论直接导致产品只保留 gamma 幕帘；gamma 幕帘不创建覆盖窗口，不触发此判定。 |
| 2026-12-01 | gamma 幕帘下截图覆盖 | 双屏幕帘开启时，整屏、区域、窗口/应用截图均拿到真实内容；同一探针窗口开/关均值差 0.69–1.72，变化仅来自每秒更新的计时文字；探针窗口持续 visible 且继续渲染。 |

## 仍需人工复验

- 双屏起幕、撤幕、Touch ID 卡片和密码兜底完整流程。
- 物理键盘/鼠标拦截、三/四指系统手势、Mission Control、Dock、通知中心和全屏应用。
- 真实 Touch ID 成功解锁；自动测试覆盖的是状态机和失败路径。
- 密码兜底路径：系统密码面板的层级和样式、物理键鼠输入、合成键鼠拦截、Esc 取消、失败后重新隐藏指针，以及 `veil_off reason=password` 审计。
- 真实合盖运行；目前只验证了电源断言和模拟显示器休眠。
- macOS 14/15 上的权限面板、gamma 和 ScreenCaptureKit 行为。
- HDMI、采集卡和私有采集 API；gamma 不改变硬件输出，这些路径可能仍看到真实画面。

## 原始记录

<details>
<summary>按时间保留的版本记录</summary>

- **0.5.1 gamma 表完整性**：本机两块屏实际各有 **1024** 个 gamma 采样点；用 1024 点全零写入后读回全黑，再写回原表，两块屏均恢复成功。旧实现只读写 256 点，撤幕后可能留下色偏；已修复。
- **0.5.1 重新授权后运行验收**：`doctor` 全部关键项可用；幕帘开启时两屏 gamma 1024 点全部为 0，撤幕后最大通道值恢复为 1.0；幕帘下双屏截图均值分别为 **56.2667 / 42.8961**，关闭后为 **56.2668 / 42.8853**，前后平均绝对差仅 **0.1036 / 0.0662**；2 秒录屏得到 21 帧，抽帧均值 **57.5464**，没有出现黑幕。`./Scripts/test.sh` 为 **21 tests / 8 suites** 全通过。
- **0.6.0 安装后运行验收**：重新授权后 `doctor` 全部关键项可用；幕帘下截图均值 **162.1239**，未出现黑幕；`AULEUM_CLIENT=codex` 的截图被审计为 `client=codex`，`session_summary` 记录了 1 次截图、1 次 Touch ID 请求和 `panic` 撤幕。`./Scripts/test.sh` 为 **26 tests / 9 suites** 全通过。双击 Esc、快捷键 toggle、认证取消和 Touch ID 成功解锁仍需人工确认。
- **0.5.0 输出层透明性**：gamma 全黑时截图亮度均值 **58.8798**，未黑时 **58.8077**；两次结果几乎一致，说明截图读取的是 framebuffer，不是被 gamma 改写后的显示输出。
- **0.5.0 CUA 对照**：在 gamma 全黑前后抓取同一张 CUA UI 截图，文件都是 **190,494 bytes**，SHA-256 都是 `47a3ca86093be73ceb2a107e328d8381d89799348e32712f1783e2249dacf060`，说明采集链路没有被黑幕污染。
- **0.4.0 历史回归**：全屏截图平均亮度 58.81，关闭幕帘时 58.81；幕帘下录屏 58 帧，抽帧平均亮度 59.6。
- **0.4.0 合成输入**：幕帘开启期间，系统 UI 自动化仍能向「系统设置」搜索框键入文本，随后 `auleumctl panic` 正常撤幕。
- Touch ID：`biometryType=1`，可用。
- **2026-11-13 0.7.0 验收**：重新授权后 `doctor` 全部关键项可用；双屏起幕后 `auleumctl capture` 得到 **3360×2100** 截图，均值 **186.33**；15fps 录屏得到 **30 帧 / 2.07 秒**，抽帧均值 **185.67**，没有整屏黑幕。幕帘期间记录 **96 次**物理输入拦截。
- **2026-11-13 0.8.0 UI/识别增量**：应用图标重绘；菜单栏改为与图标一致的自定义幕帘轮廓；权限页收敛为两项权限和一个拖拽入口，不再触发 TCC 请求弹窗或叠加大授权窗口；控制 socket 通过 `LOCAL_PEERPID`、进程祖先链和强 Agent 环境标识识别真实调用方。真实 `auleumctl` 经独立 socket 验证时，进程链只有 `auleumctl → zsh`，结果仍正确归因为 `Codex`，不会把 `auleumctl` 当调用方。当时源码为 **44 tests / 11 suites**。
- **2026-11-13 0.8.0 收尾修复**：`doctor` 在录屏权限缺失时跳过 SCK 可见窗口探测，避免打开系统录屏授权弹窗；状态和审计把 `caller_process` 固定为直接连接的可执行文件，并新增 `caller_parent` / `caller_parent_pid` / `caller_parent_path`，环境提示仍只作归因兜底；`record_stop` 在清理状态前保存真实调用方，不再把审计写成 `unspecified`。这些修复随后进入 0.8.1 安装包。
- **2026-11-13 0.8.1 本地安装**：应用图标改为本地图像模型生成的深炭黑/暗铜幕布源图，保留 `Resources/AppIconSource.png` 和可复现的 `Scripts/make_app_icon.sh`；菜单栏图标去掉外框，改用更宽的双帘片、帘杆和负空间下摆。启动时只有设备控制权限已授予才创建全局快捷键 tap。`/Applications/Auleum.app` 为 0.8.1（build 8，ad-hoc），两项权限已恢复，`doctor` 实测全部关键项可用；`auleumctl capture` 得到 **3360×2100** 截图，2 秒录屏得到 **21 帧**，调用方归因为 `Codex`。
- **0.8.2 报告行为收口**：撤销报告历史下拉、独立历史窗口、状态面板「报告」按钮和 `auleumctl report` 命令；撤幕时只在当次显示一次结构化报告。`session_summary` 审计不再写入完整报告文本，只保留时长、调用方、动作计数、物理拦截和撤幕原因等结构化审计字段。`./Scripts/test.sh` 为 **43 tests / 11 suites** 全通过。
- **0.8.3 体验收口**：状态面板待命时不再展示空的会话明细；撤幕报告只在有调用方/Agent 动作/误触时展开对应卡片；权限页与浮窗改为一句话告诉用户“打开系统设置、拖入当前 app、旧项先移除”；Release 脚本同时生成 zip、DMG 和各自 SHA-256。`./Scripts/test.sh` 为 **43 tests / 11 suites** 全通过。
- **2026-11-17 0.8.4 安装验证**：重新授权后 `doctor` 报告两项权限、双屏 SCK、输出层黑幕、tap、快捷键和审计链全部可用；`auleumctl capture` 得到 **3360×2100** 截图，2 秒录屏得到 **31 帧**，调用方审计归因为 `Codex`。
- **2026-11-17 0.8.5 历史验证**：新增 opt-in 活动颜色反馈；截图成功显示暖色脉冲，开始录制显示青色脉冲，结束录制显示灰色脉冲，只改写输出层 gamma，不进入 framebuffer。后续 0.8.6 已移除这条活动反馈和撤幕报告。
- **2026-11-17 0.0.1 自动化、多屏与倒计时**：空闲输入达到阈值后自动起幕已实测（约 63 秒）；`auleumctl on/protect --minutes` 和 `auleum://on|protect|off|status|settings` 已验证；双屏 gamma 幕帘正常。合盖模式使用屏幕/系统空闲断言，并已在模拟显示器休眠下保持幕帘；**真实合上笔记本盖子尚未验证**。`./Scripts/test.sh` 为 **54 tests / 13 suites** 全通过。
- **2026-11-18 0.0.1 设置交互**：设置页新增 `⌘S` 保存、`⌘1`–`⌘5` 切换页面、`Esc` 关闭和未保存状态；关闭、关闭按钮与 `Esc` 共用保存/不保存/取消确认。数字输入补齐范围校验、整数分钟格式和工具栏提示；定时保护关闭时保留空星期选择，空掩码不会误触发保护。`./Scripts/test.sh` 为 **56 tests / 13 suites** 全通过。
- **2026-11-19 0.0.1 场景快捷键**：四个场景新增独立全局快捷键，默认 `⌃⌥⌘1` / `⌃⌥⌘2` / `⌃⌥⌘3` / `⌃⌥⌘4`；设置页可录制、恢复默认，并阻止与主快捷键或彼此重复。状态面板场景卡片显示对应快捷键，`auleumctl status` 和 `doctor` 会报告监听状态。源码测试为 **63 tests / 13 suites** 全通过。
- **2026-11-24 撤幕审计与严格出口**：排查“快捷键撤幕是否先验 Touch ID”时确认，审计日志中的无认证撤幕发生在重装后权限尚未生效的阶段，事件为 `health_failure`（输入拦截 tap 失效），不是热键解锁；热键路径先写 `auth_prompt`，只有 Touch ID 返回成功后才写 `veil_off reason=touchid`。现在 `auth_prompt` / `auth_failed` 会记录来源（escape / hotkey / dashboard / control / url / schedule / protection / safety）；`biometrics_unavailable` 不再直接撤幕。失败路径改为严格保持幕帘：输入 tap 失效、权限撤销、gamma 覆盖失败、系统睡眠、屏幕睡眠都不再自动撤幕，而是写 `veil_kept` 降级审计、最多补涂三轮，并在唤醒或权限恢复后重新挂 tap 和补涂；锁屏/切换用户时恢复 gamma 让 loginwindow 可见，状态保持为开启，解锁后重建；`safetyTimeoutSeconds` 也改为发起 Touch ID。只有 Touch ID、`panic` 或进程退出会写入 `veil_off`。源码测试为 **70 tests / 13 suites** 全通过。

</details>
