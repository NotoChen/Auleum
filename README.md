<div align="center">

<br/>

<img src="docs/assets/app-icon.png" width="108" alt="Auleum App Icon">

<h1>Auleum · 幕帘</h1>

<p><strong>Hidden from eyes, visible to agents.</strong></p>

<p>A pure output-layer visibility curtain for macOS — blacks out physical displays via gamma LUT and intercepts local keyboard &amp; mouse input, while keeping your live desktop completely visible and controllable to authorized AI agents and remote tools.</p>

<p>
  <a href="https://github.com/NotoChen/Auleum/releases"><img src="https://img.shields.io/github/v/release/NotoChen/Auleum?style=flat-square&amp;label=release&amp;color=b8894a" alt="Release"></a>
  <a href="https://github.com/NotoChen/Auleum/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/NotoChen/Auleum/ci.yml?branch=main&amp;style=flat-square&amp;label=CI" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-1c1c1e?style=flat-square&amp;logo=apple&amp;logoColor=white" alt="macOS 14+ Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-5.9-1c1c1e?style=flat-square&amp;logo=swift&amp;logoColor=F05138" alt="Swift 5.9">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-444444?style=flat-square" alt="License: MIT"></a>
</p>

<p>
  <strong>English</strong> &nbsp;·&nbsp; <a href="README.zh-CN.md">简体中文</a>
</p>

<p>
  <a href="#how-it-works">How It Works</a> &nbsp;·&nbsp;
  <a href="#capabilities">Capabilities</a> &nbsp;·&nbsp;
  <a href="#installation">Installation</a> &nbsp;·&nbsp;
  <a href="#cli-auleumctl">CLI</a> &nbsp;·&nbsp;
  <a href="#known-boundaries">Boundaries</a> &nbsp;·&nbsp;
  <a href="https://github.com/NotoChen/Auleum/releases">Releases</a>
</p>

<br/>

<img src="docs/assets/showcase.webp" width="960" alt="Auleum Dark and Light Menu Bar Panels">

</div>

<br/>

## Why Not Screen Lock or a Fullscreen Overlay Window?

When you step away from your desk, connect to a meeting room display, or have visitors walk past while an AI agent is actively driving browsers, IDEs, or native apps, existing approaches break down:

| Capability | Auleum | macOS Screen Lock | Fullscreen Overlay Window |
|---|:---:|:---:|:---:|
| Hides screen from physical eyes | Yes (output-layer gamma) | Yes | Yes |
| Agent sees real desktop via ScreenCaptureKit | **Real desktop** | Broken (`loginwindow`) | Captures black window / blocked |
| Chromium / WebKit keeps rendering without throttling | **Uninterrupted** (no occluding window) | Paused | Throttled by window occlusion |
| Blocks physical keyboard/mouse, passes synthetic input | **Source-aware routing** | Blocks everything | Rarely separated |
| Touch ID unlock & on-demand remote control support | **Native** | System unlock only | Varies |

> [!IMPORTANT]
> Auleum is **not** a replacement for macOS Screen Lock. The user session stays unlocked so authorized capture pipelines can continue working; Auleum establishes a physical visibility and physical input boundary.

---

## How It Works

```mermaid
flowchart LR
    FB["Framebuffer<br/>Live Desktop Compositing"]
    FB -->|"ScreenCaptureKit (On-Demand Helper)"| AG["AI Agent / Remote Control<br/>Receives Real Pixels & Windows"]
    FB -->|"Display Output Gamma LUT"| VEIL["Pure Color Curtain<br/>Zero Overlay Windows · Zero Occlusion"]
    VEIL -->|"Physical Display Output"| EYE["Eyes See Solid Color Only"]

    style FB fill:#1c1c1e,stroke:#b8894a,stroke-width:1.5px,color:#f5f2eb
    style VEIL fill:#1c1c1e,stroke:#b8894a,stroke-width:1.5px,color:#f5f2eb
    style AG fill:#141518,stroke:#4a4d55,stroke-width:1px,color:#e5e2dc
    style EYE fill:#141518,stroke:#4a4d55,stroke-width:1px,color:#e5e2dc
```

Auleum modifies only the display output gamma lookup table and never places an opaque overlay window on top of your apps. WindowServer continues compositing normally, Chromium and WebKit never enter occluded-pause state, and ScreenCaptureKit snapshots or recordings always receive the live desktop—while anyone looking at the monitor sees only a uniform solid color.

---

## Capabilities

<table>
<tr>
<td width="50%" valign="top">

**Output-Layer Gamma Curtain & Per-Display Selection**  
Zero overlay windows, custom `#RRGGBB` solid colors, persistent UUID display exclusion in Settings, and single-display targeting via `--display-id`.

</td>
<td width="50%" valign="top">

**High-Priority Event Tap Input Routing**  
Primary and gesture taps run on a dedicated high-priority `CFRunLoop` thread: physical keyboard, mouse, media keys, and trackpad gestures are blocked while synthetic agent events pass straight through.

</td>
</tr>
<tr>
<td width="50%" valign="top">

**On-Demand Remote Control Compatibility**  
Detects UU Remote, Sunlogin, AnyDesk, RustDesk, ToDesk, TeamViewer, Parsec, macOS Screen Sharing, and more. Stays in standby (`auto-standby`) when idle in background, activates on the first real remote input frame, and falls back after 5 minutes of inactivity.

</td>
<td width="50%" valign="top">

**Touch ID Unlock Without Desktop Flash**  
Raises a black auth shield and an embedded Touch ID card at window level 990/991 before restoring gamma, preventing any desktop flash. Optional system password fallback plus emergency local terminal escape (`auleumctl panic`).

</td>
</tr>
<tr>
<td width="50%" valign="top">

**Zero-Restart Permissions & Window-Level Capture**  
ScreenCaptureKit capture and H.264 MP4 recording run in an isolated on-demand helper—**neither Accessibility nor Screen Recording requires restarting Auleum**. Supports full screen, multi-display, region, `--window`, and `--app` capture.

</td>
<td width="50%" valign="top">

**Scenes, Menu Bar Countdown & Native Updates**  
Four customizable scenes (Away / Meeting / Guest / Focus) with global hotkeys, optional compact menu bar countdown (`42m`) during timed sessions, HID idle auto-curtain, weekly schedules, and SHA-256 verified auto-updates.

</td>
</tr>
</table>

---

## Installation

### Requirements

| Requirement | Details |
|---|---|
| Platform | **macOS 14+ on Apple Silicon** (`arm64`) |
| Unlock Hardware | Mac or keyboard with Touch ID (or enable system password fallback in Settings) |
| Runtime Footprint | 100% local menu bar app — no accounts, no cloud, no telemetry |

### Homebrew (Recommended)

Installs `Auleum.app`, exposes `auleumctl` in your `PATH`, and skips macOS Gatekeeper quarantine prompts for ad-hoc signed builds:

```bash
brew install --cask --no-quarantine notochen/tap/auleum
```

### Direct Download or Build from Source

- **DMG**: Download the latest `Auleum-<version>.dmg` from [GitHub Releases](https://github.com/NotoChen/Auleum/releases) (localized as **幕帘** on Chinese macOS).
- **From Source** (only Xcode Command Line Tools required):

```bash
./Scripts/make_app.sh              # Build build/Auleum.app (single-pass release build)
INSTALL=1 ./Scripts/make_app.sh    # Atomically install to /Applications/Auleum.app
```

### First Launch (macOS 15+ Gatekeeper)

Open-source releases use ad-hoc signing (no paid Apple Developer ID notarization). If installed manually without Homebrew `--no-quarantine`, clear the quarantine attribute once:

```bash
xattr -dr com.apple.quarantine /Applications/Auleum.app
```

Alternatively, attempt to open the app once and click **Open Anyway** at the bottom of **System Settings → Privacy & Security**.

### Permissions (Zero Restart)

Follow the floating drag-and-drop permission guide on first launch:

| Permission | Purpose | Restart Needed? |
|---|---|:---:|
| **Accessibility** *(Device Control & Data Access)* | Enables gamma curtain, physical keyboard/mouse blocking, and hotkeys (sufficient for core blackout) | **No** |
| **Screen & System Audio Recording** | Used by the isolated on-demand helper for `auleumctl` screenshots, recordings, and window listing | **No** |

> [!NOTE]
> Because ad-hoc signing binds TCC identity to the binary hash, overwriting `Auleum.app` with a new build requires removing and re-adding the entries in System Settings (still with zero restart).

---

## CLI (`auleumctl`)

Homebrew links `auleumctl` automatically. If installed via DMG or source, click **Install CLI** in **Settings → General** to link it into `/opt/homebrew/bin/auleumctl` (or `/usr/local/bin/auleumctl`). No extra permissions are needed for the CLI itself.

```bash
# Curtain & scenes
auleumctl on                                       # Raise the curtain immediately
auleumctl protect --minutes 60                     # Raise with a 60-minute timed session
auleumctl on --display-id 2                        # Black out a specific display only
auleumctl scene away                               # Activate preset (away / meeting / guest / focus)
auleumctl off                                      # Request Touch ID / password unlock

# Screen, window & app capture (always sees the real desktop)
auleumctl windows                                  # List capturable application window IDs (JSON)
auleumctl capture --out /tmp/shot.png              # Capture primary display (--all / --display-id / --region / --cursor)
auleumctl capture --window 1234 --out /tmp/win.png # Capture a single window by CGWindowID
auleumctl capture --app Safari --out /tmp/app.png  # Capture by application name or bundle ID
auleumctl record start --window 1234 --out /tmp/v.mp4
auleumctl record stop                              # Finalize H.264 MP4 recording

# Remote compatibility, diagnostics & shell completion
auleumctl remote on | off | auto | status          # Control remote compatibility mode
auleumctl status                                   # JSON status (active callers & cumulative stats)
auleumctl doctor                                   # Full diagnostics (TCC / gamma / tap / audit / launchd)
auleumctl audit --verify                           # Verify tamper-evident SHA-256 hash chain
eval "$(auleumctl completion zsh)"                 # Enable zsh tab completion (or bash)
```

---

## Reference & Extras

<details>
<summary><strong>Shortcuts, Unlock Gestures & Menu Bar Indicators</strong></summary>

- **Toggle Curtain**: Default `⌃⌥⌘C`; preset scenes default to `⌃⌥⌘1`–`⌃⌥⌘4` (customizable in **Settings → Scenes**).
- **Physical Double-Tap `Esc`**: Double-tap `Esc` within 0.7s (or hold `Esc` for 2s) to summon the Touch ID card.
- **Cancel Auth**: Press physical `Esc` again while the Touch ID card is visible to return to the curtain (remote `Esc` will not cancel local auth).
- **Menu Bar Indicators**: Clean template icon while idle; subtle corner status dot when active (amber), recording (red), or degraded (orange); optional compact countdown (`42m`) during timed sessions.

</details>

<details>
<summary><strong>URL Scheme (Raycast / Shortcuts / Alfred)</strong></summary>

```bash
open "auleum://on"
open "auleum://protect?minutes=60"
open "auleum://off"
open "auleum://status"
open "auleum://settings"
```

</details>

<details>
<summary><strong>Emergency Escape (If Anything Ever Gets Stuck)</strong></summary>

If Touch ID is unavailable, an external monitor disconnects, or you need to restore displays immediately without authentication, run from any local terminal:

```bash
auleumctl panic
# or: /Applications/Auleum.app/Contents/MacOS/auleumctl panic
```

Or terminate the daemon (`pkill -x auleumd`)—macOS automatically restores gamma tables and tears down event taps on process exit. A background `HealthWatchdog` also auto-exits if the main thread stalls for 8 consecutive seconds.

</details>

<details>
<summary><strong>Common Configuration Fields</strong></summary>

Stored at `~/Library/Application Support/Auleum/config.json` (`0600` permissions).

| Field | Default | Description |
|---|:---:|---|
| `veilColor` | `"#000000"` | Output-layer solid gamma color (`#RRGGBB`) |
| `holdToAuthSeconds` | `2` | Hold `Esc` duration to trigger unlock (1–5s) |
| `doubleEscapeSeconds` | `0.7` | Double-tap `Esc` window (0.3–1.5s) |
| `allowPasswordFallback` | `false` | Fall back to system password sheet when Touch ID fails/unavailable |
| `showMenuBarCountdown` | `true` | Show compact remaining timer (`42m`) beside menu bar icon during timed sessions |
| `remoteCompatibilityEnabled` | `true` | Enable remote control compatibility |
| `remoteActivateOnInputOnly` | `true` | Activate only on real remote input; fall back after 5 minutes idle |
| `excludedDisplayUUIDs` | `[]` | Persistent UUIDs of displays excluded from blackout |
| `defaultProtectionMinutes` | `0` | Default timed protection duration (`0` = unlimited) |

See [docs/configuration.md](docs/configuration.md) for the complete schema (Chinese).

</details>

<details>
<summary><strong>Related Projects</strong></summary>

- [Lockpaw](https://github.com/sorkila/lockpaw): Richer overlay UI, agent hooks, and distribution, but uses a capturable overlay window rather than an output-layer gamma curtain.
- [acamarata/curtain](https://github.com/acamarata/curtain): Focused on Screen Sharing physical/remote input separation rather than local AI agent framebuffer capture transparency.

</details>

---

## Known Boundaries

We prefer being explicit about boundaries rather than overpromising security:

- **Not a software sandbox**: Auleum isolates by macOS user account, not between processes under the same user; same-user processes can call `panic` or terminate `auleumd`.
- **Does not block hardware capture**: Gamma applies after framebuffer compositing, so authorized screen capture apps, remote sharing, and HDMI capture cards still see the real desktop—that is the exact design property enabling transparent agent vision.
- **Solid color only**: Gamma LUTs carry no spatial coordinates, so text or image overlays are intentionally unsupported to preserve unoccluded window compositing.
- **Pauses during macOS Screen Lock**: Switching to the system lock/login screen temporarily restores gamma for password entry and re-applies blackout automatically upon unlock.
- **Fail-closed on protection errors**: If an event tap is invalidated or permissions are revoked mid-session, Auleum keeps the curtain active, marks protection degraded, and retries continuously; `auleumctl panic` remains the explicit escape hatch.

Further documentation (Chinese): [Architecture](docs/architecture.md) &nbsp;·&nbsp; [Configuration](docs/configuration.md) &nbsp;·&nbsp; [Verification Log](docs/verification.md) &nbsp;·&nbsp; [Changelog](CHANGELOG.md)

---

## Development & Testing

```bash
./Scripts/test.sh              # Run full Swift Testing suite (124 tests / 20 suites)
./Scripts/package_release.sh   # Verify bundle & build dist/ zip, DMG, and SHA256SUMS
```

Licensed under the [MIT License](LICENSE).
