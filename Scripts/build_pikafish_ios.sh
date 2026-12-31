#!/usr/bin/env bash
# Cross-compile Pikafish (pinned commit) into a static XCFramework for iOS device (and optionally Simulator),
# and place the matching NNUE weight file into App/Resources/pikafish.nnue.
#
# Environment options:
#   SKIP_SIMULATOR=1   Only build the iphoneos arm64 slice (faster; ideal for device-only IPA builds).
#   BUILD_JOBS=N       Parallel clang++ jobs per batch (default: min(hw.ncpu, 6)).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR_DIR="$ROOT_DIR/Vendor"
PIKAFISH_DIR="$VENDOR_DIR/Pikafish"
PINNED_COMMIT="0de49d5bca9797e0e13827cdffac34d823aa0431"
NNUE_URL="https://github.com/official-pikafish/Networks/releases/download/master-net/pikafish.nnue"
NNUE_SHA256="071aefc0730e124876a97609a4a75624d62fa5d3155858c9646a1a8272e9e458"
NNUE_DEST="$ROOT_DIR/App/Resources/pikafish.nnue"
XCFRAMEWORK_OUT="$ROOT_DIR/Frameworks/PikafishEngine.xcframework"
SKIP_SIMULATOR="${SKIP_SIMULATOR:-0}"

if [[ "$(uname)" != "Darwin" ]]; then
  echo "错误：此脚本必须在 macOS + Xcode 27+ 上运行（需要 xcrun、iphoneos SDK 和 xcodebuild）。" >&2
  exit 1
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "错误：未找到 xcodebuild，请安装 Xcode 27+ 并执行 sudo xcode-select --switch /Applications/Xcode.app" >&2
  exit 1
fi

mkdir -p "$VENDOR_DIR" "$ROOT_DIR/App/Resources" "$ROOT_DIR/Frameworks"

# 1. Fetch pinned Pikafish source
if [[ ! -d "$PIKAFISH_DIR/.git" ]]; then
  git clone https://github.com/official-pikafish/Pikafish.git "$PIKAFISH_DIR"
fi
cd "$PIKAFISH_DIR"
git fetch --all --quiet || true
git checkout --quiet "$PINNED_COMMIT"
echo "已切换到皮卡鱼固定版本：$PINNED_COMMIT"

# 2. Download matching NNUE and verify hash (prevents Pikafish exit(EXIT_FAILURE) on hash mismatch)
if [[ ! -f "$NNUE_DEST" ]] || [[ "$(shasum -a 256 "$NNUE_DEST" | awk '{print $1}')" != "$NNUE_SHA256" ]]; then
  echo "正在下载 NNUE 权重（约 50MB）…"
  TMP_NNUE="$NNUE_DEST.download"
  curl -fL --retry 3 --connect-timeout 30 "$NNUE_URL" -o "$TMP_NNUE"
  ACTUAL_SHA="$(shasum -a 256 "$TMP_NNUE" | awk '{print $1}')"
  if [[ "$ACTUAL_SHA" != "$NNUE_SHA256" ]]; then
    rm -f "$TMP_NNUE"
    cat >&2 <<EOF
NNUE 哈希不匹配（上游 master-net 可能已更新权重）。
期望：$NNUE_SHA256
实际：$ACTUAL_SHA
处理：Pikafish 引擎会校验 NNUE 内部哈希，权重与代码不匹配会导致进程退出。
你可以改用官方 Release 页面中与该提交匹配的权重，或同步更新 PINNED_COMMIT 后重试。
EOF
    exit 1
  fi
  mv "$TMP_NNUE" "$NNUE_DEST"
fi
echo "NNUE 已就绪并通过 SHA-256 校验：$NNUE_DEST"

# 3. Compile static libraries (batched parallel, compatible with macOS default bash 3.2)
SRC_DIR="$PIKAFISH_DIR/src"
BUILD_ROOT="$ROOT_DIR/build/pikafish-ios"
rm -rf "$BUILD_ROOT"
mkdir -p "$BUILD_ROOT/headers"

cat > "$BUILD_ROOT/headers/PikafishStatic.h" <<'EOF'
// Static library header anchor for XCFramework. API bridge is compiled inside the app target.
EOF

MAX_JOBS="${BUILD_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 4)}"
if (( MAX_JOBS > 6 )); then MAX_JOBS=6; fi
if (( MAX_JOBS < 1 )); then MAX_JOBS=1; fi

compile_slice() {
  local NAME="$1"
  local SDK_NAME="$2"
  local TARGET_TRIPLE="$3"
  local OUT_DIR="$BUILD_ROOT/$NAME"
  mkdir -p "$OUT_DIR"

  local SDK_PATH CLANGXX
  SDK_PATH="$(xcrun --sdk "$SDK_NAME" --show-sdk-path)"
  CLANGXX="$(xcrun --sdk "$SDK_NAME" -f clang++)"

  local FLAGS=(
    -std=c++17 -O3 -DNDEBUG -fPIC -fno-exceptions
    -target "$TARGET_TRIPLE"
    -isysroot "$SDK_PATH"
    -march=armv8.2-a+dotprod
    -DIS_64BIT -DUSE_POPCNT -DUSE_NEON=8 -DUSE_NEON_DOTPROD
    -Wno-deprecated-declarations -Wno-cast-qual -Wno-unused-parameter
    -I"$SRC_DIR" -I"$SRC_DIR/nnue" -I"$SRC_DIR/nnue/features" -I"$SRC_DIR/external"
  )

  local SRCS=()
  local src
  while IFS= read -r src; do SRCS+=("$src"); done < <(
    find "$SRC_DIR" -name '*.cpp' \
      -not -name 'main.cpp' \
      -not -path '*/universal/*' \
      -not -path '*/temp_builds/*' | sort
  )

  echo "开始编译 $NAME ($TARGET_TRIPLE)：${#SRCS[@]} 个源文件，每批 $MAX_JOBS 并发…"
  local PIDS=()
  local pid
  for src in "${SRCS[@]}"; do
    local rel="${src#$SRC_DIR/}"
    local obj="$OUT_DIR/${rel//\//_}.o"
    "$CLANGXX" "${FLAGS[@]}" -c "$src" -o "$obj" &
    PIDS+=("$!")
    if (( ${#PIDS[@]} >= MAX_JOBS )); then
      for pid in "${PIDS[@]}"; do wait "$pid"; done
      PIDS=()
    fi
  done
  for pid in ${PIDS[@]+"${PIDS[@]}"}; do wait "$pid"; done

  local OBJS=()
  for src in "${SRCS[@]}"; do
    local rel="${src#$SRC_DIR/}"
    OBJS+=("$OUT_DIR/${rel//\//_}.o")
  done
  ar rcs "$OUT_DIR/libPikafishStatic.a" "${OBJS[@]}"
  ranlib "$OUT_DIR/libPikafishStatic.a"
  echo "$NAME 静态库完成：$OUT_DIR/libPikafishStatic.a"
}

compile_slice device iphoneos "arm64-apple-ios17.0"

if [[ "$SKIP_SIMULATOR" == "1" ]]; then
  rm -rf "$XCFRAMEWORK_OUT"
  xcodebuild -create-xcframework \
    -library "$BUILD_ROOT/device/libPikafishStatic.a" -headers "$BUILD_ROOT/headers" \
    -output "$XCFRAMEWORK_OUT"
else
  compile_slice sim iphonesimulator "arm64-apple-ios17.0-simulator"
  rm -rf "$XCFRAMEWORK_OUT"
  xcodebuild -create-xcframework \
    -library "$BUILD_ROOT/device/libPikafishStatic.a" -headers "$BUILD_ROOT/headers" \
    -library "$BUILD_ROOT/sim/libPikafishStatic.a" -headers "$BUILD_ROOT/headers" \
    -output "$XCFRAMEWORK_OUT"
fi

echo ""
echo "✅ 编译完成：$XCFRAMEWORK_OUT"
