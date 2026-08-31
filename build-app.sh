#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")"
swift build -c release --arch arm64

APP_DIR="$PWD/dist/触写.app"
CONTENTS="$APP_DIR/Contents"
rm -rf "$APP_DIR"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp ".build/arm64-apple-macosx/release/TrackWrite" "$CONTENTS/MacOS/TrackWrite"
cp "Resources/Info.plist" "$CONTENTS/Info.plist"
cp "Resources/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"
xattr -cr "$APP_DIR"
codesign \
    --force \
    --deep \
    --timestamp=none \
    --sign "TrackWrite Local Code Signing" \
    "$APP_DIR"
xattr -cr "$APP_DIR"
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

echo "已生成：$APP_DIR"
echo "首次运行后，请在“系统设置 → 隐私与安全性 → 辅助功能”中允许“触写”。"
