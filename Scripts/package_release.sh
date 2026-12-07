#!/bin/bash
# GitHub Release 用的 ad-hoc 产物：zip、DMG 和各自的 SHA-256 sidecar。
# 不依赖 Developer ID、公证或付费证书。
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
BUILD_NUM="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist)"
HELPER_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/CaptureHelper/Info.plist)"
HELPER_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/CaptureHelper/Info.plist)"

if [ "$VERSION" != "$HELPER_VERSION" ] || [ "$BUILD_NUM" != "$HELPER_BUILD" ]; then
    echo "错误：主包与录屏助手版本号不一致（main=${VERSION}/${BUILD_NUM}, helper=${HELPER_VERSION}/${HELPER_BUILD}）" >&2
    exit 1
fi

ZIP_NAME="Auleum-${VERSION}.zip"
DMG_NAME="Auleum-${VERSION}.dmg"
ZIP="dist/${ZIP_NAME}"
DMG="dist/${DMG_NAME}"
CHECKSUMS="dist/Auleum-${VERSION}.SHA256SUMS"
DMG_ROOT="dist/.dmg-root"
trap 'rm -rf "$DMG_ROOT"' EXIT

if [ "${SKIP_TESTS:-0}" != "1" ]; then
    ./Scripts/test.sh
fi

./Scripts/make_app.sh

# 打包归档前先严格校验主包、嵌套助手和 plist，避免坏产物写入 dist/。
plutil -lint build/Auleum.app/Contents/Info.plist
plutil -lint build/Auleum.app/Contents/Helpers/AuleumCapture.app/Contents/Info.plist
codesign --verify --strict --verbose=2 build/Auleum.app/Contents/Helpers/AuleumCapture.app
codesign --verify --strict --verbose=2 build/Auleum.app/Contents/MacOS/auleumctl
codesign --verify --deep --strict --verbose=2 build/Auleum.app

mkdir -p dist
rm -f "$ZIP" "$ZIP.sha256" "$DMG" "$DMG.sha256" "$CHECKSUMS"
rm -rf "$DMG_ROOT"
ditto -c -k --norsrc --keepParent build/Auleum.app "$ZIP"
(cd dist && shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256")

mkdir -p "$DMG_ROOT"
ditto build/Auleum.app "$DMG_ROOT/Auleum.app"
ln -s /Applications "$DMG_ROOT/Applications"
rm -f "$DMG"
if diskutil image create from --help 2>&1 | grep -q -- "--volumeName"; then
    diskutil image create from \
        --format UDZO \
        --volumeName "Auleum" \
        "$DMG_ROOT" \
        "$DMG" >/dev/null
else
    hdiutil create \
        -volname "Auleum" \
        -srcfolder "$DMG_ROOT" \
        -ov \
        -format UDZO \
        "$DMG" >/dev/null
fi
rm -rf "$DMG_ROOT"
(cd dist && shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256")
(cd dist && shasum -a 256 \
    "$ZIP_NAME" \
    "$DMG_NAME" > "Auleum-${VERSION}.SHA256SUMS")

echo
echo "==> GitHub Release 产物"
echo "$ZIP"
echo "$ZIP.sha256"
echo "$DMG"
echo "$DMG.sha256"
echo "$CHECKSUMS"
echo
echo "用户首次打开 ad-hoc 构建时（macOS 15+）：二选一"
echo "  1) 终端清除隔离标记：xattr -dr com.apple.quarantine /Applications/Auleum.app"
echo "  2) 尝试打开一次后，前往「系统设置 → 隐私与安全性」点击「仍要打开」"
echo
echo "发布："
echo "  gh release create v${VERSION} '$ZIP' '$ZIP.sha256' '$DMG' '$DMG.sha256' '$CHECKSUMS' \\"
echo "    --title 'Auleum ${VERSION}' --notes-file RELEASE_NOTES.md"
