#!/usr/bin/env bash
#
# 打出一个可以直接发给用户下载的 DMG（通用二进制，Apple 芯片和 Intel 都能跑）。
#
#   Scripts/make-dmg.sh              # 生成 dist/DemoStudio-<版本>-macOS.dmg
#   DEMO_STUDIO_VERSION=0.4.1 Scripts/make-dmg.sh
#
# 没有 Apple Developer ID 时，App 使用临时签名（ad-hoc），用户第一次打开需要在
# 「系统设置 › 隐私与安全性」里点「仍要打开」。有 Developer ID 的正式发布请走
# .github/workflows/release-macos.yml（签名 + 公证）。

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

version="${DEMO_STUDIO_VERSION:-0.4.1}"
export DEMO_STUDIO_VERSION="$version"

echo "==> 编译通用版本 ${version}"
Scripts/build-app.sh --universal --adhoc --no-install

app="build/DemoStudio.app"
lipo -info "${app}/Contents/MacOS/DemoStudio"

staging="build/dmg-root"
rm -rf "$staging"
mkdir -p "$staging"
cp -R "$app" "${staging}/Demo Studio.app"
ln -s /Applications "${staging}/Applications"

cat >"${staging}/安装说明.txt" <<'EOF'
Demo Studio 安装说明
====================

1. 把「Demo Studio」拖进「Applications」文件夹。
2. 第一次打开时，如果提示“无法验证开发者”：
   打开「系统设置 › 隐私与安全性」，在页面下方找到 Demo Studio，点「仍要打开」。
   （或者在「应用程序」里右键 Demo Studio › 打开。）
3. 第一次录制时，按提示允许「屏幕录制」权限；用到摄像头 / 麦克风时也会分别询问。
   授权屏幕录制后需要重新打开一次 App。

快捷键
------
⌘⇧2       随时开始录制 / 停止录制
空格       编辑器里播放 / 暂停
Z / C      在播放头处添加缩放 / 字幕
I / O      把播放头设为开头 / 结尾
⌘E         导出

录制文件保存在「影片 › DemoStudio」，导出的视频在「影片 › DemoStudio › Exports」。
系统要求：macOS 14 Sonoma 或更新版本。
EOF

mkdir -p dist
dmg="dist/DemoStudio-${version}-macOS.dmg"
rm -f "$dmg"
echo "==> 生成 ${dmg}"
hdiutil create -volname "Demo Studio" -srcfolder "$staging" -ov -format UDZO "$dmg" >/dev/null
rm -rf "$staging"

(cd dist && shasum -a 256 "$(basename "$dmg")" >"$(basename "$dmg").sha256")
echo "==> 完成: ${PROJECT_ROOT}/${dmg}"
du -h "$dmg" | cut -f1
