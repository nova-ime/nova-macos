#!/bin/bash
# 编译独立语音伴侣应用 NovaVoice.app（Swift 壳 + C++17 NovaVoiceEngine），放进 Squirrel.app：
#   scripts/build-voice-app.sh <Squirrel.app>
# 放在 <Squirrel.app>/Contents/Helpers/NovaVoice.app；libonnxruntime.1.dylib 放进 Contents/Frameworks/
# 并改写为 @rpath，复用主包已有的 libggml*.dylib。零 Python、零外部 Homebrew 运行时路径。
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:?用法：scripts/build-voice-app.sh <Squirrel.app>}"
OUT="$APP/Contents/Helpers/NovaVoice.app"
FW="$APP/Contents/Frameworks"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")

ORT="${NOVA_ORT_DIR:-/opt/homebrew/opt/onnxruntime}"
GGML="${NOVA_GGML_DIR:-/opt/homebrew/opt/ggml}"
ORT_DYLIB="${NOVA_ORT_DYLIB:-}"
if [ -z "$ORT_DYLIB" ]; then
  for cand in \
    "$PWD/lib/onnxruntime/libonnxruntime.1.dylib" \
    "$PWD/../nova-eval/voice-lab/build/assets/deps/onnxruntime/capi/libonnxruntime.1.32.0.dylib" \
    "$ORT/lib/libonnxruntime.1.dylib"; do
    if [ -f "$cand" ]; then ORT_DYLIB="$cand"; break; fi
  done
fi
if [ ! -d "$ORT/include/onnxruntime" ] || [ -z "$ORT_DYLIB" ] || [ ! -f "$ORT_DYLIB" ]; then
  echo "跳过 NovaVoice.app：未找到 onnxruntime（$ORT）。" >&2
  exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# 1. 编译 Swift 伴侣壳（arm64，macOS 13+）
CACHE_ARGS=()
if [ -n "${CLANG_MODULE_CACHE_PATH:-}" ]; then
  CACHE_ARGS=(-module-cache-path "$CLANG_MODULE_CACHE_PATH")
fi
swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos13.0 \
  ${CACHE_ARGS[@]+"${CACHE_ARGS[@]}"} \
  NovaVoiceApp/*.swift -o "$TMP/NovaVoice"

# 2. 放入自包含 libonnxruntime.1.dylib 到 Squirrel.app/Contents/Frameworks 并重写 @rpath
mkdir -p "$FW"
cp -L "$ORT_DYLIB" "$FW/libonnxruntime.1.dylib"
chmod u+w "$FW/libonnxruntime.1.dylib"
install_name_tool -id @rpath/libonnxruntime.1.dylib "$FW/libonnxruntime.1.dylib"

# 3. 编译 C++17 原生语音引擎（直接链接自包含 libonnxruntime.1.dylib 与主包 libggml，零外部路径）
clang++ -std=c++17 -O3 -DNDEBUG -target arm64-apple-macos13.0 \
  -DACCELERATE_NEW_LAPACK -framework Accelerate \
  -I NovaVoiceApp/Engine \
  -I "$ORT/include/onnxruntime" \
  -I "$GGML/include" \
  -I nova-lm \
  NovaVoiceApp/Engine/main.cc \
  "$FW/libonnxruntime.1.dylib" \
  -L "$GGML/lib" -lggml -lggml-base \
  -o "$TMP/NovaVoiceEngine"

# 4. 改写 NovaVoiceEngine 的所有动态库引用指向 Squirrel.app/Contents/Frameworks（@executable_path/../../../../Frameworks）
install_name_tool -add_rpath "@executable_path/../../../../Frameworks" "$TMP/NovaVoiceEngine"
for dep in $(otool -L "$TMP/NovaVoiceEngine" | awk '$1 ~ /lib(onnxruntime|ggml)[^\/]*\.dylib$/ {print $1}' | sort -u); do
  name=$(basename "$dep")
  install_name_tool -change "$dep" "@rpath/$name" "$TMP/NovaVoiceEngine"
done
if otool -L "$TMP/NovaVoiceEngine" "$FW/libonnxruntime.1.dylib" | grep -Eq '/opt/homebrew|/usr/local|\.scratch'; then
  echo "NovaVoiceEngine 或 libonnxruntime 仍引用外部绝对路径！" >&2
  otool -L "$TMP/NovaVoiceEngine" "$FW/libonnxruntime.1.dylib" >&2
  exit 1
fi

# 5. 组装 NovaVoice.app 并 ad-hoc 签名（有 Developer ID 时由 build-nova.sh 统一由内到外重签）
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$TMP/NovaVoice" "$OUT/Contents/MacOS/NovaVoice"
cp "$TMP/NovaVoiceEngine" "$OUT/Contents/MacOS/NovaVoiceEngine"
sed "s/@VERSION@/${VERSION}/g" NovaVoiceApp/Info.plist > "$OUT/Contents/Info.plist"
[ -f "$APP/Contents/Resources/Rime.icns" ] && cp "$APP/Contents/Resources/Rime.icns" "$OUT/Contents/Resources/"
plutil -lint "$OUT/Contents/Info.plist" > /dev/null
codesign --force --sign - "$FW/libonnxruntime.1.dylib"
codesign --force --sign - "$OUT/Contents/MacOS/NovaVoiceEngine"
codesign --force --sign - "$OUT"

# 6. 立即跑一遍零依赖 C++ 自测
"$OUT/Contents/MacOS/NovaVoiceEngine" --self-test --charmap nova-lm/model/charmap.tsv
echo "已放入语音伴侣：${OUT}（arm64，${VERSION}）"
