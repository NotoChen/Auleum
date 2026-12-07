# 配置参考

配置文件：

```text
~/Library/Application Support/Auleum/config.json
```

设置窗口保存时会以 `0600` 权限写入。未知字段会被忽略，非法值会回退到安全默认值；单个字段类型写错只影响该字段。手工编辑后重启 `auleumd` 或重新保存设置即可生效。如果整份文件无法读取或解析，Auleum 会先把原文件备份为同目录下的 `config.corrupt-<时间戳>.json`，再以默认配置启动；`auleumctl status` 的 `config_issue` 和 `doctor` 会给出备份文件名。

## 默认配置

```json
{
  "holdToAuthSeconds": 2,
  "doubleEscapeSeconds": 0.7,
  "safetyTimeoutSeconds": 0,
  "hideCursorDuringVeil": true,
  "allowPasswordFallback": false,
  "veilColor": "#000000",
  "hotkeyKeyCode": 8,
  "hotkeyModifiers": 1835008,
  "sceneHotkeys": {},
  "hasShownOnboarding": false,
  "idleAutoVeilEnabled": false,
  "idleAutoVeilSeconds": 600,
  "scheduleEnabled": false,
  "scheduleStartMinutes": 540,
  "scheduleEndMinutes": 1080,
  "scheduleWeekdays": 127,
  "scheduleAutoExit": false,
  "defaultProtectionMinutes": 0,
  "sceneProfiles": {},
  "clamshellModeEnabled": false,
  "automaticUpdateChecksEnabled": true,
  "automaticUpdateInstallsEnabled": true,
  "remoteCompatibilityEnabled": true,
  "remoteAutoDetectEnabled": true,
  "remoteActivateOnInputOnly": true,
  "excludedDisplayUUIDs": [],
  "showMenuBarCountdown": true
}
```

## 幕帘与会话

| 字段 | 范围 / 取值 | 说明 |
|---|---|---|
| `holdToAuthSeconds` | 1–5 秒 | 长按 Esc 多久后发起 Touch ID。默认 2。 |
| `doubleEscapeSeconds` | 0.3–1.5 秒 | 双击 Esc 的判定窗口。默认 0.7。 |
| `safetyTimeoutSeconds` | 0–86400 秒 | 开发兜底：到时发起 Touch ID，不直接撤幕。`0` 关闭，默认关闭。 |
| `hideCursorDuringVeil` | 布尔 | 幕帘期间隐藏鼠标指针，不影响 Agent 截图。密码面板显示期间和远程兼容模式下会强制显示指针。 |
| `allowPasswordFallback` | 布尔 | Touch ID 不可用或验证失败时允许系统密码验证。默认 `false`。密码由系统的 `coreautha` 面板处理，Auleum 不接触明文；面板期间物理键鼠放行，合成输入仍被拦截。 |
| `veilColor` | `#RRGGBB` | 输出层 gamma 幕帘的纯色；不含透明度。 |
| `defaultProtectionMinutes` | 0–1440 分钟 | 普通起幕的默认倒计时；`0` 表示不限时。到点只发起验证，不自动撤幕。 |
| `clamshellModeEnabled` | 布尔 | 请求屏幕/系统防休眠断言。真实合盖是否继续运行仍由 macOS 电源策略决定。 |
| `excludedDisplayUUIDs` | 字符串数组 | 按显示器持久 UUID 排除不参与遮挡的屏幕（支持在「设置 → 通用」勾选）；全部排除时自动兜底遮挡全部屏幕。 |
| `showMenuBarCountdown` | 布尔 | 定时保护期间在菜单栏图标旁显示剩余时长（如 `42m`、`1h15m`、`<1m`）；待命或不限时始终仅显示图标。默认 `true`。 |

gamma 幕帘不支持图片或文字：gamma 表没有空间信息，任何可见内容都会进入 framebuffer，破坏 Agent 采集透明性。

## 远程兼容

| 字段 | 默认值 | 说明 |
|---|:---:|---|
| `remoteCompatibilityEnabled` | `true` | 幕帘期间放行已知远控进程的输入、显示鼠标指针并放行系统手势；本机物理键鼠仍然拦截。 |
| `remoteAutoDetectEnabled` | `true` | 扫描 `UURemote`、`SunloginClient`、`AnyDesk`、`RustDesk`、`ToDesk`、`TeamViewer`、`Parsec`、`Screen Sharing`、`ARDAgent`、Chrome Remote Desktop、VNC、NoMachine、Splashtop、LogMeIn 等进程，检测到时自动进入远程兼容模式。 |
| `remoteActivateOnInputOnly` | `true` | 仅当收到来自远控进程或虚拟 HID 的实际输入时才激活远程兼容模式（`auto-active`），常驻后台远控进程无操作时保持待命（`auto-standby`），连续 5 分钟无远控输入后自动回落。 |

远程兼容模式只改变远控输入的放行方式，不会放行物理键鼠。gamma 幕帘不创建覆盖窗口，远控和 Agent 的合成点击直接落到下层应用；远控模式下切幕后 Auleum 会主动让出应用焦点，保证远控键盘有前台应用可接收。手动开关可用状态面板的「远程兼容」卡片或命令行：

```bash
auleumctl remote on      # 手动开启
auleumctl remote off     # 手动关闭
auleumctl remote auto    # 清除手动覆盖，回到自动识别
auleumctl remote status  # 查看模式、检测到的工具和 HID SPI 状态
```

只有远程设置本身变化时，保存设置才会清除手动覆盖并重新按配置计算。撤幕方式按来源选择：本机物理输入优先 Touch ID；远控输入发起的撤幕在开启密码兜底且系统验证可用时使用系统密码面板，未开启兜底时保持幕帘并提示；状态面板、定时任务、`auleumctl` 等非输入来源沿用旧规则，在远程模式且开启密码兜底时优先密码。密码面板期间放行已知远控来源和物理键鼠，普通合成输入仍然拦截。

远程模式下，已知远控来源和可识别的虚拟 HID 可以双击 Esc 或按撤幕快捷键发起验证。远控输入触发的撤幕受密码兜底开关限制：只有开启密码兜底才会进入系统密码面板，否则保持幕帘并提示；本机物理输入仍优先 Touch ID。普通合成输入不会触发认证。全局起幕快捷键由独立的 session 级事件 tap 实现，只匹配来源 PID 0、HID stateID 且没有软件标记的物理事件；远控或合成按键不会触发。Karabiner/pqrs 重映射的虚拟 HID 虽然输入被拦截，但可以发起退出验证（仍需 Touch ID/密码）。

事件来源判定：

- 来源 PID 非 0 且属于已知远控进程：放行。
- 来源 PID 非 0 的其他进程：按合成输入放行（与旧行为一致）。
- 来源 PID 0、HID stateID 为 1、没有软件 userData 标记：物理输入。严格模式拦截；远程模式仍拦截，除非底层 IOHIDEvent 能识别为虚拟 HID 设备。
- 底层设备是虚拟 HID：严格模式拦截；远程模式放行。Karabiner 等重映射设备的虚拟 HID 在两种模式下都拦截。
- 其他 stateID 或 userData 非 0：按合成/远控输入放行。

虚拟 HID 识别使用私有 SPI `CGEventCopyIOHIDEvent` / `IOHIDEventGetSenderID`，失败时按物理输入处理。`auleumctl doctor` 的 `remote_hid_spi` 会显示 SPI 是否可用。

`auleumctl status` 与 `doctor` 会给出幕帘期间的输入计数：`input_physical_blocked`、`input_remote_passed`、`input_virtual_passed`、`input_virtual_blocked`、`input_denied_blocked`。如果远控键盘仍不可用，先看 `remote_tools` 是否识别到工具、`remote_hid_spi` 是否可用，再看 `input_physical_blocked` 是否随按键增长——增长说明该远控事件被当成了物理输入。

## 快捷键

| 字段 | 说明 |
|---|---|
| `hotkeyKeyCode` / `hotkeyModifiers` | 起幕和撤幕共用的全局快捷键。默认 `⌃⌥⌘C`。必须包含 Control、Option 或 Command。 |
| `sceneHotkeys` | 键为场景 rawValue，值为 `{ "keyCode": Int64, "modifiers": UInt64 }`。缺省时使用 `⌃⌥⌘1`–`⌃⌥⌘4`。非法值回退到场景默认快捷键。 |

设置窗口会阻止主快捷键与场景快捷键、以及场景快捷键之间重复。

## 自动化

| 字段 | 说明 |
|---|---|
| `idleAutoVeilEnabled` / `idleAutoVeilSeconds` | 物理输入空闲达到阈值后自动起幕。范围 60–86400 秒；真实输入后重新计时。 |
| `scheduleEnabled` | 启用每日定时保护。 |
| `scheduleStartMinutes` / `scheduleEndMinutes` | 从 00:00 起的分钟数。开始晚于结束表示跨午夜；相同表示选中日期的全天。 |
| `scheduleWeekdays` | 周一至周日对应 bit 0–6，默认 127（每天）。启用定时时至少选择一天。 |
| `scheduleAutoExit` | 时段结束时只发起验证，不自动露出桌面。 |
| `defaultProtectionMinutes` | 见「幕帘与会话」。 |

所有自动路径只负责起幕或发起验证，不会自动解锁。

## 更新

| 字段 | 默认值 | 说明 |
|---|---|---|
| `automaticUpdateChecksEnabled` | `true` | 启动后 8 秒检查一次，此后每 6 小时检查 `github.com/NotoChen/Auleum/releases/latest`。关闭后不自动检查，但仍可在设置或状态面板手动检查。 |
| `automaticUpdateInstallsEnabled` | `true` | 发现新版本后自动下载 `Auleum-<version>.zip`，校验 Release 的 SHA-256、Bundle ID、版本号和代码签名，并在幕帘关闭且未录制时安装、重启。关闭后只检查，安装需要手动触发。 |

更新目录位于 `~/Library/Application Support/Auleum/updates/`，安装日志写入 `update.log`。安装脚本会等待 Auleum 退出，备份旧 app、复制新 app、再次校验签名并启动；新版本未启动时自动回滚。ad-hoc 代码身份会随版本变化，更新后可能需要重新确认 TCC 权限。

## 场景

`sceneProfiles` 的键为 `away`、`meeting`、`guest`、`focus`；未写入的键使用场景默认值。场景只影响本次会话，不修改全局幕帘颜色或自动化设置。

| 字段 | 说明 |
|---|---|
| `protectionMinutes` | 0–1440；`0` 表示不限时。 |

场景默认值：

| 场景 | 默认时长 |
|---|---:|
| `away` | 120 分钟 |
| `meeting` | 60 分钟 |
| `guest` | 30 分钟 |
| `focus` | 90 分钟 |

示例：

```json
{
  "sceneProfiles": {
    "away": {
      "protectionMinutes": 120
    }
  }
}
```

## 其它

- `hasShownOnboarding`：首次引导是否已显示。
- 审计日志：`~/Library/Application Support/Auleum/audit.log`，每行一条 JSON。审计链用于发现中途修改、删除和损坏，但不能防止同一用户重写整份文件或截断末尾。
- 截图目录、帧率、码率是 `auleumctl` 参数（`--out`、`--fps`、`--bitrate`），不进配置文件。
