#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
cd "$SCRIPT_DIR"

APP_NAME="触写"
APP_PATH="$PWD/dist/$APP_NAME.app"
VERSION="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
DMG_PATH="$PWD/dist/$APP_NAME-$VERSION.dmg"
PACKAGE_TEMP="$(mktemp -d /private/tmp/trackwrite-dmg.XXXXXX)"
STAGING="$PACKAGE_TEMP/$APP_NAME"

cleanup() {
    rm -rf "$PACKAGE_TEMP"
}
trap cleanup EXIT INT TERM

for command_name in swift codesign hdiutil plutil ditto; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "错误：缺少命令 $command_name" >&2
        exit 1
    fi
done

echo "① 构建 Release App…"
"$PWD/build-app.sh"

echo "② 准备无 Finder 扩展属性的 DMG 内容…"
mkdir -p "$STAGING"
ditto --norsrc --noextattr "$APP_PATH" "$STAGING/$APP_NAME.app"
ln -s /Applications "$STAGING/Applications"
xattr -cr "$STAGING/$APP_NAME.app"

echo "③ 验证临时 App 副本签名…"
codesign --verify --deep --strict --verbose=2 "$STAGING/$APP_NAME.app"

echo "④ 生成压缩 DMG…"
mkdir -p "$PWD/dist"
hdiutil create \
    -volname "$APP_NAME $VERSION" \
    -srcfolder "$STAGING" \
    -format UDZO \
    -ov \
    "$DMG_PATH"

echo "⑤ 校验 DMG…"
hdiutil verify "$DMG_PATH"
CHECKSUM="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"

echo "⑥ 清理构建缓存和 Finder 垃圾文件…"
rm -rf "$PWD/.build"
find "$PWD" \
    -path "$PWD/.git" -prune -o \
    -type f -name ".DS_Store" -delete

echo
echo "完成：$DMG_PATH"
echo "SHA-256：$CHECKSUM"
echo "已清理：.build、.DS_Store 和临时打包目录"
