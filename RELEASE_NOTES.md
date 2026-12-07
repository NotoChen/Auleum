# 幕帘（Auleum）0.1.2

幕帘（Auleum）是一个 macOS 菜单栏可见性开关：它用输出层 gamma 纯色盖住显示器，拦下物理键鼠，但让拥有录屏权限的 Agent 继续通过 ScreenCaptureKit 截图、录屏和合成输入。

## 下载

- `Auleum-0.1.2.dmg`：推荐安装包。
- `Auleum-0.1.2.zip`：应用压缩包（供内置自动更新与手动解压使用）。
- `*.sha256`：对应单个产物的 SHA-256。
- `Auleum-0.1.2.SHA256SUMS`：zip 与 DMG 的合并校验清单。

要求 macOS 14 或更高版本。当前使用 ad-hoc 签名，没有 Apple Developer ID 公证。

## 首次打开（macOS 15+）

首次打开可能在 Gatekeeper 处被拦截，二选一：

1. 放入 `/Applications` 后在终端清除隔离标记（推荐）：

```bash
xattr -dr com.apple.quarantine /Applications/Auleum.app
```

2. 尝试双击打开一次后，前往「系统设置 → 隐私与安全性」底部点击「仍要打开」。

首次启动后，在「系统设置 → 隐私与安全性」授权「幕帘」的**设备控制和数据访问**（旧版 macOS 为「辅助功能」）和**录屏与系统录音**——两项授权均**无需重启主程序**。

## 0.1.2 更新亮点（强烈建议升级）

### 严重回归修复（P0）

- 修复 `0.1.1` 中幕帘开启时物理按 `Esc` 触发的 `InputGuard` 递归锁死锁。
- 修复 `0.1.1` 中独立助手模式下停止录屏（`auleumctl record stop`）触发的 `CaptureHelperClient` 递归锁死锁。

### 稳定性、安全与体验加固

- 修复快捷键起幕后修饰键释放黏连与非物理 `flagsChanged` 拦截漏洞，`TapThread` 停止同步等待退出消除回调悬空风险。
- 修复 `Shield` 认证结束后 gamma 恢复失败卡在认证黑窗态、硬件镜像从属屏漂移被静默忽略，以及 `rebuildIfNeeded()` 覆盖分屏排除的问题。
- 强化 `CaptureHelperClient` IO 引用计数 FD 生命周期、`.starting` 阶段中止、长 `TMPDIR` 自动回退 `/tmp`、同步后自动刷新 LaunchServices 注册与 42s 停录余量。
- 修复 `ControlServer` 高并发慢命令排队时 `readSlots` 饿死应急 `panic` 的边界，以及 `HealthWatchdog` 启停竞态泄漏心跳定时器。
- 优化 `doctor` 防闪屏同步探测、关闭自动化时停表省电、手动更新提示 5 秒自动收起以及菜单栏状态徽点视觉清晰度。
