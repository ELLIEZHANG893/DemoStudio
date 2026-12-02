#!/usr/bin/env bash
# Regenerates DemoStudio.xcodeproj from project.yml (requires xcodegen).
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

if ! command -v xcodegen >/dev/null 2>&1; then
	echo "请先安装 xcodegen: brew install xcodegen" >&2
	exit 1
fi

if [[ ! -f Packaging/AppIcon.icns && -f Packaging/AppIcon-1024.png ]]; then
	echo "==> 生成 AppIcon.icns"
	mkdir -p build
	swiftc Scripts/make-app-icon.swift -o build/make-app-icon
	iconset_dir="build/AppIcon.iconset"
	rm -rf "$iconset_dir"
	mkdir -p "$iconset_dir"
	./build/make-app-icon "$(pwd)/Packaging/AppIcon-1024.png" "$iconset_dir"
	(
		cd "$iconset_dir"
		for f in *at2x.png; do
			mv "$f" "${f/at2x/@2x}"
		done
	)
	iconutil -c icns "$iconset_dir" -o Packaging/AppIcon.icns
fi

xcodegen generate
echo "==> 已生成 DemoStudio.xcodeproj"
echo "    下一步: 在 Packaging/Config.xcconfig 填入 DEVELOPMENT_TEAM，然后用 Xcode 打开工程 Archive。"
