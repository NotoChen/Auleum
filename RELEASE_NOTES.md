# Auleum 0.1.3（幕帘）

Auleum is a pure output-layer macOS blackout curtain: it hides your displays with a solid gamma LUT and blocks physical keyboard/mouse input while keeping your desktop fully visible and controllable to authorized AI agents and remote control tools.

## What's New in 0.1.3

- **One-Click CLI Installation (`auleumctl` in `PATH`)**: Link or unlink `auleumctl` directly from **Settings → General** (prefers `/opt/homebrew/bin/auleumctl`, falls back to `/usr/local/bin/auleumctl`, with conflict protection).
- **Shell Completions**: Added `auleumctl completion zsh` and `auleumctl completion bash` covering all subcommands, scenes (`away`, `meeting`, `guest`, `focus`), and flags.
- **Optional Menu Bar Countdown**: Displays a compact remaining timer (`42m`, `1h15m`, `<1m`) beside the menu bar icon during timed protection sessions, staying pure-icon when idle or unlimited (`showMenuBarCountdown`, configurable in Settings → General).
- **Homebrew Cask & Apple Silicon CI**: Official Homebrew tap (`brew install --cask --no-quarantine notochen/tap/auleum`) + GitHub Actions Apple Silicon CI & automated release packaging.
- **English-First Documentation**: Default `README.md` in English with a full `README.zh-CN.md` Chinese edition; explicitly targeting macOS 14+ on Apple Silicon.

## Install

### Homebrew (Recommended)

```bash
brew install --cask --no-quarantine notochen/tap/auleum
```

### Direct Download

- `Auleum-0.1.3.dmg` — macOS Apple Silicon disk image
- `Auleum-0.1.3.zip` — zipped app bundle (also used by built-in auto-updater)
- `Auleum-0.1.3.SHA256SUMS` — combined SHA-256 checksums

Requires **macOS 14+ on Apple Silicon**. Distributed with ad-hoc signing (no paid Apple Developer ID notarization). If downloaded manually without Homebrew `--no-quarantine`, clear the quarantine flag after moving to `/Applications`:

```bash
xattr -dr com.apple.quarantine /Applications/Auleum.app
```

Both permissions (**Accessibility / Device Control** and **Screen & System Audio Recording**) take effect with **zero restart**.
