#!/usr/bin/env bash
#
# Builds whisper.cpp (Vendor/whisper.cpp) as static libraries with Metal, for the on-device
# Whisper caption engine. Output: .build/whisper/lib/*.a (fat when several architectures are
# given). The result is cached and rebuilt only when the submodule commit or the architectures
# change.
#
# 用法: Scripts/build-whisper.sh [arm64] [x86_64]   （默认当前机器架构）

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

readonly SOURCE_DIR="Vendor/whisper.cpp"
readonly OUTPUT_DIR=".build/whisper"
readonly DEPLOYMENT_TARGET="14.0"
readonly LIBRARIES=(libwhisper.a libggml.a libggml-base.a libggml-cpu.a libggml-metal.a libggml-blas.a)

architectures=("$@")
if [[ ${#architectures[@]} -eq 0 ]]; then
	architectures=("$(uname -m)")
fi

if [[ ! -f "${SOURCE_DIR}/include/whisper.h" ]]; then
	echo "==> 拉取 whisper.cpp 子模块"
	git submodule update --init --depth 1 "$SOURCE_DIR"
fi

commit="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
stamp="${commit} ${architectures[*]} ${DEPLOYMENT_TARGET}"
if [[ -f "${OUTPUT_DIR}/stamp" && "$(cat "${OUTPUT_DIR}/stamp")" == "$stamp" ]]; then
	exit 0
fi

# cmake is only needed here. Use the one on PATH (Homebrew: brew install cmake), otherwise a
# private copy from PyPI so nothing is installed system-wide.
cmake_bin="$(command -v cmake || true)"
if [[ -z "$cmake_bin" && -x /opt/homebrew/bin/cmake ]]; then
	cmake_bin=/opt/homebrew/bin/cmake
fi
if [[ -z "$cmake_bin" ]]; then
	venv=".build/cmake-venv"
	if [[ ! -x "${venv}/bin/cmake" ]]; then
		echo "==> 没有找到 cmake，安装一份私有副本到 ${venv}"
		python3 -m venv "$venv"
		"${venv}/bin/pip" install --quiet cmake
	fi
	cmake_bin="${venv}/bin/cmake"
fi

echo "==> 编译 whisper.cpp ${commit:0:7} (${architectures[*]})"
for arch in "${architectures[@]}"; do
	build_dir="${OUTPUT_DIR}/build-${arch}"
	"$cmake_bin" -S "$SOURCE_DIR" -B "$build_dir" \
		-DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_OSX_ARCHITECTURES="$arch" \
		-DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
		-DBUILD_SHARED_LIBS=OFF \
		-DGGML_NATIVE=OFF \
		-DGGML_METAL=ON \
		-DGGML_METAL_EMBED_LIBRARY=ON \
		-DGGML_BLAS=ON \
		-DGGML_OPENMP=OFF \
		-DWHISPER_BUILD_TESTS=OFF \
		-DWHISPER_BUILD_EXAMPLES=OFF \
		-DWHISPER_BUILD_SERVER=OFF \
		-Wno-deprecated >/dev/null
	"$cmake_bin" --build "$build_dir" --config Release -j "$(sysctl -n hw.ncpu)" --target whisper >/dev/null
done

mkdir -p "${OUTPUT_DIR}/lib"
for library in "${LIBRARIES[@]}"; do
	slices=()
	for arch in "${architectures[@]}"; do
		found="$(find "${OUTPUT_DIR}/build-${arch}" -name "$library" -print -quit)"
		if [[ -z "$found" ]]; then
			echo "编译产物里缺少 ${library} (${arch})" >&2
			exit 1
		fi
		slices+=("$found")
	done
	if [[ ${#slices[@]} -gt 1 ]]; then
		lipo -create -output "${OUTPUT_DIR}/lib/${library}" "${slices[@]}"
	else
		cp "${slices[0]}" "${OUTPUT_DIR}/lib/${library}"
	fi
done

echo "$stamp" >"${OUTPUT_DIR}/stamp"
echo "==> whisper.cpp 静态库: ${PROJECT_ROOT}/${OUTPUT_DIR}/lib"
