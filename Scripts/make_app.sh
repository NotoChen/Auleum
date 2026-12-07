#!/bin/bash
# 组 Auleum.app：单次 release 构建 + Info.plist + 独立按需录屏助手 + 签名。
#
# 默认 ad-hoc 签名，不依赖任何证书。代价：每次重新编译后，系统设置里的
# TCC 授权（设备控制和数据访问 / 录屏与系统录音）需要把 幕帘 重新授权一次
# ——ad-hoc 的代码身份就是 cdhash，代码变了就匹配不上。
#
# 想避免反复授权，可以指定固定签名身份（可选）：
#   SIGN_ID="某张代码签名证书的 CN" INSTALL=1 ./Scripts/make_app.sh
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/Auleum.app"
SIGN_ID="${SIGN_ID:--}"

MAIN_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
MAIN_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist)"
HELPER_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/CaptureHelper/Info.plist)"
HELPER_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/CaptureHelper/Info.plist)"
if [ "$MAIN_VER" != "$HELPER_VER" ] || [ "$MAIN_BUILD" != "$HELPER_BUILD" ]; then
    echo "错误：主包与录屏助手版本号不一致（main=${MAIN_VER}/${MAIN_BUILD}, helper=${HELPER_VER}/${HELPER_BUILD}）" >&2
    exit 1
fi

echo "==> swift build -c release (auleumd + auleumctl + auleum-capture)"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"

echo "==> assemble $APP (v${MAIN_VER}, build ${MAIN_BUILD})"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN_DIR/auleumd" "$APP/Contents/MacOS/auleumd"
cp "$BIN_DIR/auleumctl" "$APP/Contents/MacOS/auleumctl"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/MenuBarIcon.png "$APP/Contents/Resources/MenuBarIcon.png"
cp Resources/MenuBarIcon@2x.png "$APP/Contents/Resources/MenuBarIcon@2x.png"
cp Resources/MenuBarIcon@3x.png "$APP/Contents/Resources/MenuBarIcon@3x.png"
for lproj in Resources/*.lproj; do
    if [ -d "$lproj" ]; then
        cp -R "$lproj" "$APP/Contents/Resources/"
        target_strings="$APP/Contents/Resources/$(basename "$lproj")/InfoPlist.strings"
        [ -f "$target_strings" ] && plutil -convert binary1 "$target_strings"
    fi
done
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"

HELPER_APP="$APP/Contents/Helpers/AuleumCapture.app"
mkdir -p "$HELPER_APP/Contents/MacOS" "$HELPER_APP/Contents/Resources"
cp "$BIN_DIR/auleum-capture" "$HELPER_APP/Contents/MacOS/auleum-capture"
cp Resources/CaptureHelper/Info.plist "$HELPER_APP/Contents/Info.plist"

# 助手仅在系统设置列表和拖拽浮窗里以小图标展示，生成 256px 精简 icns 可为安装包节省 ~2.3 MB。
make_lean_helper_icon() {
    local src="Resources/AppIconSource.png"
    local dst="$HELPER_APP/Contents/Resources/AppIcon.icns"
    if [ -f "$src" ] && command -v sips >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
        local tmpdir
        tmpdir="$(mktemp -d)"
        local iconset="$tmpdir/Helper.iconset"
        mkdir -p "$iconset"
        for pair in "16 icon_16x16.png" "32 icon_16x16@2x.png" "32 icon_32x32.png" "64 icon_32x32@2x.png" "128 icon_128x128.png" "256 icon_128x128@2x.png"; do
            set -- $pair
            sips -z "$1" "$1" "$src" --out "$iconset/$2" >/dev/null 2>&1
        done
        if iconutil -c icns "$iconset" -o "$dst" >/dev/null 2>&1; then
            rm -rf "$tmpdir"
            return 0
        fi
        rm -rf "$tmpdir"
    fi
    cp Resources/AppIcon.icns "$dst"
}
make_lean_helper_icon

for lproj in Resources/CaptureHelper/*.lproj; do
    if [ -d "$lproj" ]; then
        cp -R "$lproj" "$HELPER_APP/Contents/Resources/"
        target_strings="$HELPER_APP/Contents/Resources/$(basename "$lproj")/InfoPlist.strings"
        [ -f "$target_strings" ] && plutil -convert binary1 "$target_strings"
    fi
done

echo "==> codesign (identity: $SIGN_ID)"
if [ "$SIGN_ID" = "-" ]; then
    echo "    ad-hoc 签名：重装后需要在系统设置里把 幕帘 重新授权一次。"
    codesign --force --sign - "$HELPER_APP"
    codesign --force --sign - "$APP/Contents/MacOS/auleumctl"
    codesign --force --sign - "$APP"
else
    codesign --force --timestamp=none --sign "$SIGN_ID" "$HELPER_APP"
    codesign --force --timestamp=none --sign "$SIGN_ID" "$APP/Contents/MacOS/auleumctl"
    codesign --force --timestamp=none --sign "$SIGN_ID" "$APP"
fi

echo "==> verify bundle & plists"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
plutil -lint "$HELPER_APP/Contents/Info.plist" >/dev/null
codesign --verify --strict "$HELPER_APP"
codesign --verify --strict "$APP/Contents/MacOS/auleumctl"
codesign --verify --deep --strict "$APP"

echo "==> 签名信息"
codesign -dv "$APP" 2>&1 | grep -E "Identifier|Authority|Signature|TeamIdentifier" || true

echo "==> done: $APP"
file "$APP/Contents/MacOS/auleumd"
echo "启动：open $APP"
echo "CLI： $APP/Contents/MacOS/auleumctl status"

if [ "${INSTALL:-0}" = "1" ]; then
    echo "==> atomic install to /Applications/Auleum.app"
    TARGET="/Applications/Auleum.app"
    STAGING="/Applications/.Auleum.app.new.$$"
    BACKUP="/Applications/.Auleum.app.old.$$"
    trap 'rm -rf "$STAGING"' EXIT

    ditto "$APP" "$STAGING"
    pkill -x auleum-capture 2>/dev/null || true

    LABEL="io.github.notochen.auleum"
    USER_UID="$(id -u)"
    AGENT_PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
    MANAGED=0
    if [ -f "$AGENT_PLIST" ] && launchctl print "gui/$USER_UID/$LABEL" >/dev/null 2>&1; then
        AGENT_EXEC="$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$AGENT_PLIST" 2>/dev/null || true)"
        if [ "$AGENT_EXEC" = "$TARGET/Contents/MacOS/auleumd" ]; then
            MANAGED=1
        fi
    fi

    if [ "$MANAGED" = "0" ]; then
        pkill -x auleumd 2>/dev/null || true
        sleep 0.5
    fi

    rm -rf "$BACKUP"
    if [ -e "$TARGET" ]; then
        mv "$TARGET" "$BACKUP"
    fi
    if ! mv "$STAGING" "$TARGET"; then
        [ -e "$BACKUP" ] && mv "$BACKUP" "$TARGET"
        echo "安装失败，已恢复旧版本" >&2
        exit 1
    fi
    rm -rf "$BACKUP"
    trap - EXIT

    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET" >/dev/null 2>&1 || true
    codesign --verify --deep --strict "$TARGET"
    if [ "$MANAGED" = "1" ]; then
        launchctl kickstart -k "gui/$USER_UID/$LABEL" || true
    fi
    echo "已安装：$TARGET"
fi
