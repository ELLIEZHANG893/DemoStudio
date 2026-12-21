#!/usr/bin/env bash
#
# Builds DemoStudio.app and installs it into /Applications.
#
# swiftc is invoked directly instead of going through `swift build` because the
# Command Line Tools installation on this machine ships a broken SwiftPM
# ManifestAPI. See README.md for details.

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

readonly EXECUTABLE_NAME="DemoStudio"
readonly BUNDLE_IDENTIFIER="com.demostudio.recorder"
readonly DEPLOYMENT_TARGET="14.0"
readonly BUILD_DIR="build"
readonly APP_BUNDLE="${BUILD_DIR}/${EXECUTABLE_NAME}.app"

readonly SIGNING_IDENTITY="DemoStudio Local Signing"
readonly SIGNING_KEYCHAIN="${HOME}/Library/Keychains/demostudio-signing.keychain-db"
readonly SIGNING_PASSWORD_FILE="${HOME}/.config/demostudio/signing-keychain-password"

configuration="release"
should_install=1
universal=0
force_adhoc=0

usage() {
	cat <<'EOF'
用法: Scripts/build-app.sh [选项]

选项:
  --debug        编译调试版本（-Onone -g），默认为 release
  --no-install   只在 build/ 下生成 .app，不安装到 /Applications
  --universal    同时编译 arm64 与 x86_64 并合并为通用二进制
  --adhoc        强制临时签名（给别人分发时用，不使用本机的自签名证书）
  -h, --help     显示本帮助
EOF
}

while [[ $# -gt 0 ]]; do
	case "$1" in
	--debug) configuration="debug" ;;
	--release) configuration="release" ;;
	--no-install) should_install=0 ;;
	--universal) universal=1 ;;
	--adhoc) force_adhoc=1 ;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		echo "未知选项: $1" >&2
		usage >&2
		exit 1
		;;
	esac
	shift
done

if [[ "$configuration" == "release" ]]; then
	optimization_flags=(-O)
else
	optimization_flags=(-Onone -g)
fi

if [[ "$universal" -eq 1 ]]; then
	architectures=(arm64 x86_64)
else
	architectures=("$(uname -m)")
fi

sdk_path="$(xcrun --show-sdk-path)"

# Read into an array the long way round, because macOS still ships bash 3.2.
sources=()
while IFS= read -r source_file; do
	sources+=("$source_file")
done < <(find Sources -name '*.swift' | sort)

if [[ ${#sources[@]} -eq 0 ]]; then
	echo "在 Sources/ 下没有找到任何 Swift 源文件" >&2
	exit 1
fi

# On-device Whisper captions: whisper.cpp as static libraries (cached under .build/whisper).
Scripts/build-whisper.sh "${architectures[@]}"
whisper_flags=(
	-I Vendor/CWhisper
	-Xcc -I -Xcc Vendor/whisper.cpp/include
	-Xcc -I -Xcc Vendor/whisper.cpp/ggml/include
	-L .build/whisper/lib
	-lwhisper -lggml -lggml-base -lggml-cpu -lggml-metal -lggml-blas -lc++
	-framework Metal -framework MetalKit -framework Accelerate
)

echo "==> 编译 ${EXECUTABLE_NAME} (${configuration}, ${architectures[*]})"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

slices=()
for arch in "${architectures[@]}"; do
	slice="${BUILD_DIR}/${EXECUTABLE_NAME}-${arch}"
	swiftc \
		-parse-as-library \
		"${optimization_flags[@]}" \
		-target "${arch}-apple-macos${DEPLOYMENT_TARGET}" \
		-sdk "$sdk_path" \
		-module-name "$EXECUTABLE_NAME" \
		"${whisper_flags[@]}" \
		-o "$slice" \
		"${sources[@]}"
	slices+=("$slice")
done

if [[ ${#slices[@]} -gt 1 ]]; then
	lipo -create -output "${BUILD_DIR}/${EXECUTABLE_NAME}" "${slices[@]}"
	rm -f "${slices[@]}"
else
	mv "${slices[0]}" "${BUILD_DIR}/${EXECUTABLE_NAME}"
fi

echo "==> 组装 ${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"
mkdir -p "${APP_BUNDLE}/Contents/Resources/zh-Hans.lproj" "${APP_BUNDLE}/Contents/Resources/en.lproj"
cp Packaging/Info.plist "${APP_BUNDLE}/Contents/Info.plist"
version="${DEMO_STUDIO_VERSION:-0.4.2}"
build_number="${DEMO_STUDIO_BUILD_NUMBER:-1}"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${version}" "${APP_BUNDLE}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${build_number}" "${APP_BUNDLE}/Contents/Info.plist"
mv "${BUILD_DIR}/${EXECUTABLE_NAME}" "${APP_BUNDLE}/Contents/MacOS/${EXECUTABLE_NAME}"
printf 'APPL????' >"${APP_BUNDLE}/Contents/PkgInfo"

if [[ -f Packaging/PrivacyInfo.xcprivacy ]]; then
	cp Packaging/PrivacyInfo.xcprivacy "${APP_BUNDLE}/Contents/Resources/PrivacyInfo.xcprivacy"
fi

if [[ -f Packaging/AppIcon.icns ]]; then
	cp Packaging/AppIcon.icns "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
elif [[ -f Packaging/AppIcon-1024.png ]]; then
	echo "==> 生成 AppIcon.icns"
	swiftc Scripts/make-app-icon.swift -o "${BUILD_DIR}/make-app-icon"
	iconset_dir="${BUILD_DIR}/AppIcon.iconset"
	rm -rf "$iconset_dir"
	mkdir -p "$iconset_dir"
	"${BUILD_DIR}/make-app-icon" "$(pwd)/Packaging/AppIcon-1024.png" "$iconset_dir"
	(
		cd "$iconset_dir"
		for f in *at2x.png; do
			mv "$f" "${f/at2x/@2x}"
		done
	)
	iconutil -c icns "$iconset_dir" -o Packaging/AppIcon.icns
	cp Packaging/AppIcon.icns "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
	rm -rf "$iconset_dir"
fi

# macOS records TCC grants against the code signature's designated requirement. A certificate
# yields a requirement bound to the certificate, which survives rebuilds; an ad-hoc signature
# yields one bound to the executable's cdhash, so every rebuild looks like a different app and
# Screen Recording has to be granted again.
sign_arguments=(--force --identifier "$BUNDLE_IDENTIFIER" --options runtime)
if [[ -f Packaging/DemoStudio.entitlements ]]; then
	sign_arguments+=(--entitlements Packaging/DemoStudio.entitlements)
fi
if [[ "$force_adhoc" -eq 0 && -f "$SIGNING_KEYCHAIN" && -s "$SIGNING_PASSWORD_FILE" ]]; then
	echo "==> 签名（本地签名身份 + App Sandbox entitlements）"
	security unlock-keychain -p "$(cat "$SIGNING_PASSWORD_FILE")" "$SIGNING_KEYCHAIN"
	sign_arguments+=(--sign "$SIGNING_IDENTITY" --keychain "$SIGNING_KEYCHAIN")
else
	echo "==> 签名（临时签名 + App Sandbox entitlements）"
	echo "    注意：每次重新编译后都需要重新授权屏幕录制权限。"
	echo "    运行 Scripts/create-signing-identity.sh 可以一次性解决。"
	sign_arguments+=(--sign -)
fi

codesign "${sign_arguments[@]}" "$APP_BUNDLE"
codesign --verify --strict "$APP_BUNDLE"
echo "    $(codesign -d -r- "$APP_BUNDLE" 2>&1 | grep designated)"
echo "    entitlements: $(codesign -d --entitlements - "$APP_BUNDLE" 2>/dev/null | grep -c 'com.apple.security' || true) keys"

if [[ "$should_install" -eq 0 ]]; then
	echo "==> 完成: ${PROJECT_ROOT}/${APP_BUNDLE}"
	exit 0
fi

install_dir="/Applications"
if [[ ! -w "$install_dir" ]]; then
	install_dir="${HOME}/Applications"
	mkdir -p "$install_dir"
	echo "==> /Applications 不可写，改为安装到 ${install_dir}"
fi

installed_app="${install_dir}/${EXECUTABLE_NAME}.app"

if pgrep -x "$EXECUTABLE_NAME" >/dev/null 2>&1; then
	echo "==> 退出正在运行的旧版本"
	osascript -e "quit app id \"${BUNDLE_IDENTIFIER}\"" >/dev/null 2>&1 || pkill -x "$EXECUTABLE_NAME" || true
	sleep 1
fi

echo "==> 安装到 ${installed_app}"
rm -rf "$installed_app"
cp -R "$APP_BUNDLE" "$installed_app"

echo "==> 完成"
echo "    启动: open \"${installed_app}\""
