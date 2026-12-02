#!/usr/bin/env bash
# Rebuilds the subtitle CLI and regenerates captions for one recording.
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

if [[ $# -lt 1 ]]; then
	echo "用法: Scripts/regen-subtitles.sh <video.mp4>" >&2
	exit 2
fi

VIDEO="$1"
BUILD_DIR="build/subtitle-cli"
mkdir -p "$BUILD_DIR"

sdk_path="$(xcrun --show-sdk-path)"
arch="$(uname -m)"

sources=()
while IFS= read -r source_file; do
	sources+=("$source_file")
done < <(
	find Sources/DemoStudio/Subtitles Sources/DemoStudio/Support -name '*.swift' | sort
)

swiftc \
	-parse-as-library \
	-O \
	-target "${arch}-apple-macos14.0" \
	-sdk "$sdk_path" \
	-module-name DemoStudioSubtitles \
	-o "${BUILD_DIR}/regen-subtitles" \
	Scripts/regen-subtitles.swift \
	"${sources[@]}"

echo "==> 运行识别"
"${BUILD_DIR}/regen-subtitles" "$VIDEO"
