cask "auleum" do
  version "0.1.3"
  sha256 "3929ad630cf6215ace1206e240060febea54862befbe9c14a2b9ce0ca067144c"

  url "https://github.com/NotoChen/Auleum/releases/download/v#{version}/Auleum-#{version}.dmg"
  name "Auleum"
  name "幕帘"
  desc "Pure output-layer macOS blackout curtain with Touch ID unlock and transparent agent capture"
  homepage "https://github.com/NotoChen/Auleum"

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "Auleum.app"
  binary "#{appdir}/Auleum.app/Contents/MacOS/auleumctl"

  caveats <<~EOS
    Auleum is distributed with ad-hoc signing (no paid Apple Developer ID notarization).
    To install without macOS Gatekeeper quarantine prompts, use:
      brew install --cask --no-quarantine notochen/tap/auleum

    If macOS blocks the first launch, run:
      xattr -dr com.apple.quarantine /Applications/Auleum.app

    To enable shell completions for auleumctl:
      # zsh (~/.zshrc)
      eval "$(auleumctl completion zsh)"
      # bash (~/.bashrc)
      eval "$(auleumctl completion bash)"
  EOS

  zap trash: [
    "~/Library/Application Support/Auleum",
    "~/Library/LaunchAgents/io.github.notochen.auleum.plist",
  ]
end
