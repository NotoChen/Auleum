# 架构与可靠性

## 进程与组件

```text
auleumd            菜单栏常驻进程（持有辅助功能 TCC 权限）
  Shield           gamma 输出层纯色；认证时临时恢复 gamma 并使用 990/991 层黑窗与认证卡片
  InputGuard       独立高优先级 CFRunLoop 线程 HID 拦截（物理/远控/合成/虚拟 HID）+ Esc 手势
  GlobalHotkey     单 tap 全局/场景快捷键分发器（GlobalHotkeyDispatcher）
  RemoteInput      远控进程扫描 + 虚拟 HID 设备识别 + RemoteActivityPolicy 按需激活
  DisplaySelection 按持久 UUID 排除屏幕 / CLI --display-id 临时覆盖
  CaptureHelperClient 经 LaunchServices 拉起按需助手并走私有 0600 Unix socket 通信
  AuthGate         Touch ID（默认出口）/ 可选系统密码兜底
  Sentinel         防显示器休眠 / 系统睡眠
  HealthWatchdog   后台 tap/辅助功能检查 + 主线程 8 秒卡死看门狗
  ScreenSnapshot   用 displayID + UUID 锁定屏幕身份，不用数组下标
  ControlServer    DispatchSource Unix socket 控制面（panic 快路径）+ 20 MB 轮转 JSONL 审计
AuleumCapture.app  独立按需采集助手（同步到 ~/Library/Application Support/Auleum/，持有录屏 TCC）
  CaptureBroker    SCScreenshotManager / SCStream（整屏/区域/窗口/应用并发采集）
  Recorder         H.264/MP4 分片录制（支持整屏/窗口/应用）
auleumctl          瘦客户端，不需要任何权限
```

设计前提：主程序 `auleumd` 与按需助手 `AuleumCapture.app` 通过 LaunchServices（`NSWorkspace.openApplication`，父进程 PID 1）隔离 TCC 归属——核心黑幕防窥仅需「辅助功能」，录屏权限归属到不常驻的 `AuleumCapture.app`，因此两项授权均**无需重启主程序**。Agent 通过 `auleumctl` 连接本地 socket，自己不持有录屏权限；这条边界只区分用户，不隔离同一用户下的进程。

## 输入策略

- 主事件 tap 与手势 tap 运行在独立高优先级 `CFRunLoop` 线程，按来源把事件分成 `.physical`、`.remoteProcess`、`.synthetic`、`.virtualDevice` 和两类 `.denied`。物理输入要求来源 PID 0、HID stateID 1 且没有软件 userData 标记；同时拦截 `NX_SYSDEFINED` 媒体/功能键，仅放行纯修饰键释放（真子集）。
- 远程兼容模式维护一份常见远控进程表（仅在开启远程兼容且开启自动识别时每 3 秒刷新），并通过 `CGEventCopyIOHIDEvent` → `IOHIDEventGetSenderID` → IORegistry（向上合并多级父节点并兼容 Apple Silicon `spi`/`fifo`/`i2c`）识别虚拟 HID。默认启用 `remoteActivateOnInputOnly`：常驻后台远控进程平时处于 `auto-standby`，收到真实远控输入首帧即激活 `auto-active`，5 分钟无远控输入后自动回落。
- 另一个 session tap 拦截 Mission Control、Space 切换、Dock control 等系统手势，避免滑动时露出桌面；远程兼容模式下放行这些手势给远控端使用。
- 物理键盘、鼠标、滚轮、平板事件在幕帘期间全部被拦截；合成点击和键盘仍可送达应用，Agent 的操作路径不受影响。远程兼容模式不改变物理输入拦截，只改变远控来源和指针可见性。
- 退出入口做在事件 tap 内部，因为幕帘期间菜单点不到。双击 Esc、长按 Esc、全局快捷键、`auleumctl off` 都进入同一个验证流程。远程兼容模式下，已知远控来源和可识别的虚拟 HID 也能用双击 Esc 或撤幕快捷键发起验证；普通合成输入不会触发。由远控输入发起的撤幕受密码兜底开关限制：开启兜底且系统验证可用时使用系统密码面板，否则保持幕帘并提示；本机物理输入优先 Touch ID，且远控 Esc 不会取消本机认证。Karabiner/pqrs 重映射的虚拟 HID 仍被拦截输入，但允许它发起退出验证并优先 Touch ID。全局起幕快捷键与 4 个场景快捷键合并在单个 `GlobalHotkeyDispatcher` 事件 tap 中，只接受物理 HID 来源。
- 默认认证界面是幕帘内的自定义 Touch ID 卡片：验证开始时先把 990 层（`screenSaver - 10`）不透明认证黑窗建好并刷新上屏，再恢复输出层 gamma（避免露出中间帧），随后由 Apple 的 `LAAuthenticationView` 在 991 层主屏居中卡片里绘制指纹和验证状态，不弹系统认证面板。验证结束后先重新涂黑 gamma、确认覆盖完整，再关闭黑窗。认证失败或取消后回到幕帘。
- 可选密码兜底默认关闭。开启后，Touch ID 不可用（无硬件、被锁定或暂时不可用）或验证失败时改用 `LAContext.evaluatePolicy(.deviceOwnerAuthentication)` 的系统密码面板；用户按 Esc 取消不会触发回退。密码由 `coreautha` 处理，Auleum 不接触明文。面板期间物理键鼠放行给系统，普通合成键鼠仍被拦截，远程兼容模式下已知远控来源和虚拟 HID 放行，系统手势在严格模式继续拦截、远程模式放行，Esc 取消认证；鼠标指针临时显示。`ExitAuthPolicy` 统一选择出口：本机物理输入优先 Touch ID；远控输入只有在密码兜底开启且系统验证可用时才走密码，否则保持幕帘；非输入来源在远程模式且密码兜底开启时优先密码。
- 起幕前检查可用验证方式：有 Touch ID，或开启密码兜底且系统验证可用；两者都没有时拒绝起幕，避免开启后无法正常退出。
- 权限撤销、tap 失效、gamma 覆盖失败和睡眠都保持幕帘：记录降级、持续重试，恢复后自动补涂。只有 Touch ID/密码验证、`panic` 或进程退出会真正撤幕。
- **降级可观测**：`status` 返回 `degraded` / `degraded_reason`，`doctor` 在降级时列出原因，菜单栏提示和状态面板的「保护降级」卡片也带上最近一次失败原因；恢复后清空。
- **配置损坏保护**：字段级解码容错，单个字段类型错误只回退该字段；整份文件无法解析时不静默重置，而是先把原文件复制为 `config.corrupt-<时间戳>.json`（0600），再用默认配置继续运行；`status` / `doctor` 和审计 `config_load_failed` 都会报告备份位置。
- **诊断线程边界**：`doctor` 在控制面队列上执行耗时检查，但配置、快捷键和电源状态先在主线程快照；避免跨线程读取 AppKit 状态。
- 锁屏/切换用户时先恢复 gamma 并停掉输入 tap，让系统登录界面可见；幕帘状态不撤销，`sessionDidBecomeActive` 后重新涂黑并重挂 tap。锁屏期间桌面由 loginwindow 遮挡。
- 严格出口意味着输入 tap 失效时画面仍被遮挡，但物理键鼠可能已经不被拦截；这是为避免“未验证就露出桌面”而接受的取舍。

## 显示与采集

### 输出层幕帘

把每块屏的 gamma 表写成统一纯色。gamma 作用于显示输出，不改变 framebuffer，因此本机截图、录屏和远程读取 framebuffer 的采集仍然得到真实桌面。

- 启动、睡眠唤醒、显示器重配后持续补涂；补涂失败只上报降级，幕帘状态保持并重试。
- 按显示器实际采样点数保存/恢复原 gamma（本机为 1024 点），避免撤幕后色偏。
- gamma 没有空间信息，所以不能显示文字、图标或图片。
- 幕帘期间不创建任何覆盖桌面内容的窗口，因此不会触发 macOS 的窗口遮挡判定；WebKit/Chromium 等遵循该状态的应用继续合成，Agent 仍能取到实时窗口画面。
- HDMI、采集卡和私有采集 API 直接读取显示信号，可能仍看到真实画面；常规 ScreenCaptureKit 采集读的是 framebuffer，不受幕帘影响。
- 认证黑窗只在验证期间存在，验证结束后先恢复 gamma 再关闭，确保中间帧不露出桌面。

## 可靠性设计

- **单实例**：`flock` 守门，第二个实例发现已有健康实例就静默退出；LaunchAgent 的 `RunAtLoad` 也走这条路。
- **开机自启**：LaunchAgent + `KeepAlive`，进程被杀会被 launchd 拉起；`doctor` 显示加载状态，设置页可以直接安装或移除。
- **录制抗崩溃**：`movieFragmentInterval = 2s`，进程被强杀后 mp4 仍可播放。
- **审计完整性**：每条记录带 `prev` 与 `hash`，`auleumctl audit --verify` 走流式分块校验能定位中途修改或删除（日志满 20 MB 自动轮转）。它不是密码学防篡改，不能防同用户重写整份文件或截断末尾。`auleumctl audit` 只读日志尾部最多 8 MB，避免长日志整份载入内存。
- **稳定屏幕身份**：gamma 幕帘、认证黑窗、截图、录屏与分屏排除均按 `CGDirectDisplayID` / 持久 UUID 定位，热插拔/重排不会把第 0 块屏指向另一块屏。
- **采集透明**：启动、睡眠唤醒和显示器重配后持续补涂 gamma；部分屏失败不误撤健康屏，撤幕时调用 `CGDisplayRestoreColorSyncSettings` 归还 Night Shift / True Tone。
- **崩溃自恢复**：gamma 属于当前进程，Auleum 退出/崩溃时 macOS 会自动恢复；正常撤幕还会用启动前保存的 gamma 表主动恢复。
- **输入失效保护**：后台 watchdog 每 500ms 检查主 tap、手势 tap 和辅助功能权限（核心防窥已与录屏权限解耦）；任一失效都保持幕帘，记录降级并持续重试，不会自动撤幕。
- **反复失效熔断**：tap 在 10 秒内被系统禁用并重试 5 次仍不稳定时，按降级处理并保持幕帘；稳定 30 秒后清除熔断状态。
- **权限撤销保护**：幕帘期间撤销辅助功能权限不会自动撤幕；保持遮挡，权限恢复后自动重挂 tap 并补涂。
- **空闲输入来源**：自动起幕读取 `IOHIDSystem.HIDIdleTime`，只把真实 HID 操作视为“有人在用”，Agent 合成事件不会让空闲阈值永远达不到。远程兼容模式下改用 combined session state，把远控注入的键鼠也算作有人在使用，避免正在被远控时自动起幕。
- **主线程故障保护**：主线程连续 8 秒没有心跳时，后台 watchdog 结束进程，让 macOS 恢复 gamma 和物理输入；已安装 LaunchAgent 时会自动拉起。
- **分辨率**：整屏与窗口截图/录屏按 CoreGraphics 显示器真实像素比例输出。

## 更新

更新由 `UpdateController`（状态转移委托给 `UpdateStateMachine`）在 `auleumd` 内完成，不引入 Sparkle 或第三方框架：

- 启动后 8 秒和之后每 6 小时请求 `api.github.com/repos/NotoChen/Auleum/releases/latest`（带 `ETag`/`304` 缓存并拦截不可信重定向）；User-Agent 只带当前版本号，使用 ephemeral URLSession，不读取浏览器 Cookie 或缓存。
- 选择 `Auleum-<version>.zip`，流式下载并单遍校验 SHA-256；解压后校验 `CFBundleIdentifier`、`CFBundleExecutable`、`CFBundleShortVersionString` 和 `codesign --verify --deep --strict`。
- 安装脚本在 support 目录生成，等待当前进程退出后把旧 `Auleum.app` 移到备份路径、原子替换新包、删除 quarantine、再次校验签名并按需 `launchctl kickstart` 或 `open`。新进程在 30 秒内没有出现时自动回滚旧包。
- 自动安装只在幕帘关闭、没有认证、没有录制、无模态窗且无未保存设置时进行；否则更新保持「已就绪」，等空闲后继续。
- 更新检查失败不会取消幕帘或影响控制面；`status` / `doctor` 暴露 `update_phase`、`update_latest` 和自动更新开关。
- ad-hoc 签名没有发布者身份，SHA-256 是从 GitHub Release 到本地安装的信任锚点；它不能防 GitHub 账号被攻破。

## 与相关项目

这个方向已有先行者，但没有一个开源成品同时满足「人看不到、Agent 的 framebuffer 采集仍然透明、Touch ID 是默认出口（密码兜底默认关闭）」：

- [Lockpaw](https://github.com/sorkila/lockpaw)：覆盖层、agent hook、Touch ID/密码 fallback、合盖模式和签名分发更完整；它的锁屏是可被采集到的 overlay，Agent 提示光效也会进入画面。Auleum 学习它的热键、可靠性和分发设计，但不接 agent hook，也不复制可见覆盖层和 root helper；密码 fallback 只作为默认关闭的可选项。
- [acamarata/curtain](https://github.com/acamarata/curtain)：面向 macOS Screen Sharing 的物理/远程输入分流，重点是远程会话，不是本机 Agent 的截图透明性。
- [iwaller/curtain](https://github.com/iwaller/curtain)：同样使用 gamma 输出层和 Touch ID，验证记录扎实；它有密码 fallback、系统锁屏恢复和更重的 watchdog 结构。Auleum 采用它的显示重配置和失败保护经验，密码 fallback 默认关闭且只在 Touch ID 不可用时启用。

可复用的是策略和实现经验，不是把现有 app 改个名字。
