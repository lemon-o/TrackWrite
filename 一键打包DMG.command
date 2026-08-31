#!/bin/zsh

SCRIPT_DIR="${0:A:h}"
cd "$SCRIPT_DIR" || exit 1

clear
echo "========================================"
echo "        触写 App + DMG 一键打包"
echo "========================================"
echo

"$SCRIPT_DIR/package-dmg.sh"
RESULT=$?

echo
if (( RESULT == 0 )); then
    VERSION="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
    DMG_PATH="$SCRIPT_DIR/dist/触写-$VERSION.dmg"
    echo "✅ 打包成功"
    echo "$DMG_PATH"
    open -R "$DMG_PATH"
else
    echo "❌ 打包失败，退出代码：$RESULT"
    echo "请查看上面的错误信息。"
fi

echo
echo "按回车键关闭此窗口…"
read -r
exit "$RESULT"
