#!/bin/bash
# 从源码交叉编译 macOS Universal（arm64 + x86_64）ggml，输出到 .scratch/ggml-universal/。
#
# 版本与 nova-windows/nova/win-setup/versions.bat 锁定一致，关闭 OpenMP（用 ggml 原生线程池，
# 省掉 libomp.dylib 依赖），启用动态后端与全 CPU 指令集变体（GGML_BACKEND_DL + GGML_CPU_ALL_VARIANTS）：
#   - arm64：libggml-cpu-apple_m1/m2_m3/m4 等 .so
#   - x86_64：libggml-cpu-x64/sse42/sandybridge/haswell/... 等 .so（老 Intel CPU 不会触发 SIGILL）
#   - Metal：合并为 Universal libggml-metal.so
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

GGML_URL="https://github.com/ggml-org/ggml.git"
GGML_SHA="417a024b4fb6bc3116d41af7c067166a039bdf12"
SRC_DIR="$ROOT/.scratch/dl/ggml"
OUT_DIR="${NOVA_GGML_DIR:-$ROOT/.scratch/ggml-universal}"
STAMP="$OUT_DIR/.stamp"
STAMP_VAL="sha=${GGML_SHA} archs=arm64+x86_64 deploy=13.0 omp=off metal=on"

if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$STAMP_VAL" ] && \
   [ -f "$OUT_DIR/lib/libggml.dylib" ] && [ -f "$OUT_DIR/lib/libggml-base.dylib" ] && \
   ls "$OUT_DIR/libexec"/libggml-cpu-*.so >/dev/null 2>&1; then
  echo "ggml universal 已缓存：$OUT_DIR"
  exit 0
fi

if [ ! -d "$SRC_DIR/.git" ]; then
  mkdir -p "$(dirname "$SRC_DIR")"
  git clone "$GGML_URL" "$SRC_DIR"
fi
if [ "$(git -C "$SRC_DIR" rev-parse HEAD 2>/dev/null || true)" != "$GGML_SHA" ]; then
  git -C "$SRC_DIR" fetch --depth 1 origin "$GGML_SHA" 2>/dev/null || git -C "$SRC_DIR" fetch origin
  git -C "$SRC_DIR" checkout --force "$GGML_SHA"
fi

JOBS="$(sysctl -n hw.ncpu)"

build_arch() {
  local arch="$1"
  local bdir="$ROOT/.scratch/ggml-build-${arch}"
  local idir="$ROOT/.scratch/ggml-install-${arch}"
  rm -rf "$bdir" "$idir"

  # 交叉编译 x86_64 时显式设置 CMAKE_SYSTEM_PROCESSOR，让 ggml 按目标架构生成对应 CPU 变体。
  cmake -S "$SRC_DIR" -B "$bdir" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES="$arch" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 \
    -DCMAKE_SYSTEM_PROCESSOR="$arch" \
    -DCMAKE_INSTALL_PREFIX="$idir" \
    -DBUILD_SHARED_LIBS=ON \
    -DGGML_BACKEND_DL=ON \
    -DGGML_CPU_ALL_VARIANTS=ON \
    -DGGML_NATIVE=OFF \
    -DGGML_OPENMP=OFF \
    -DGGML_BLAS=OFF \
    -DGGML_METAL=ON \
    -DGGML_CPU_REPACK=ON \
    -DGGML_LLAMAFILE=ON \
    -DGGML_BUILD_TESTS=OFF \
    -DGGML_BUILD_EXAMPLES=OFF
  cmake --build "$bdir" -j "$JOBS"
  cmake --install "$bdir"
}

build_arch arm64
build_arch x86_64

ARM_DIR="$ROOT/.scratch/ggml-install-arm64"
X64_DIR="$ROOT/.scratch/ggml-install-x86_64"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/lib" "$OUT_DIR/libexec"
cp -R "$ARM_DIR/include" "$OUT_DIR/include"

# 合并 libggml / libggml-base 为 Universal dylib，保留 SONAME 符号链接
merge_dylib() {
  local stem="$1"
  local arm_real x64_real base_name soname
  arm_real="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$ARM_DIR/lib/${stem}.dylib")"
  x64_real="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$X64_DIR/lib/${stem}.dylib")"
  base_name="$(basename "$arm_real")"
  soname="$(otool -D "$arm_real" | tail -n 1 | xargs basename)"

  xcrun lipo -create "$arm_real" "$x64_real" -output "$OUT_DIR/lib/$base_name"
  chmod u+w "$OUT_DIR/lib/$base_name"
  install_name_tool -id "@rpath/$soname" "$OUT_DIR/lib/$base_name"
  # 统一把 libggml-base 的绝对或 @rpath 依赖归一为 @rpath/<soname>
  for dep in $(otool -L "$OUT_DIR/lib/$base_name" | awk 'NR>1 && $1 ~ /libggml[^\/]*\.dylib$/ {print $1}'); do
    dep_base="$(basename "$dep")"
    if [ "$dep" != "@rpath/$dep_base" ]; then
      install_name_tool -change "$dep" "@rpath/$dep_base" "$OUT_DIR/lib/$base_name"
    fi
  done
  install_name_tool -add_rpath @loader_path "$OUT_DIR/lib/$base_name" 2>/dev/null || true

  if [ "$soname" != "$base_name" ]; then
    ln -sf "$base_name" "$OUT_DIR/lib/$soname"
  fi
  ln -sf "$soname" "$OUT_DIR/lib/${stem}.dylib"
}

merge_dylib libggml-base
merge_dylib libggml

# 收集后端插件（ggml 可能装在 bin/、lib/ 或 libexec/，三处都扫）
collect_backends() {
  local src_root="$1"
  find "$src_root/bin" "$src_root/lib" "$src_root/libexec" -maxdepth 2 -type f \( -name 'libggml-cpu*.so' -o -name 'libggml-metal.so' \) 2>/dev/null || true
}

ARM_METAL=""
X64_METAL=""
while IFS= read -r f; do
  [ -n "$f" ] || continue
  name="$(basename "$f")"
  if [ "$name" = "libggml-metal.so" ]; then
    ARM_METAL="$f"
  else
    cp "$f" "$OUT_DIR/libexec/$name"
  fi
done < <(collect_backends "$ARM_DIR")

while IFS= read -r f; do
  [ -n "$f" ] || continue
  name="$(basename "$f")"
  if [ "$name" = "libggml-metal.so" ]; then
    X64_METAL="$f"
  elif [ -f "$OUT_DIR/libexec/$name" ]; then
    xcrun lipo -create "$OUT_DIR/libexec/$name" "$f" -output "$OUT_DIR/libexec/$name.tmp"
    mv "$OUT_DIR/libexec/$name.tmp" "$OUT_DIR/libexec/$name"
  else
    cp "$f" "$OUT_DIR/libexec/$name"
  fi
done < <(collect_backends "$X64_DIR")

if [ -n "$ARM_METAL" ] && [ -n "$X64_METAL" ]; then
  xcrun lipo -create "$ARM_METAL" "$X64_METAL" -output "$OUT_DIR/libexec/libggml-metal.so"
elif [ -n "$ARM_METAL" ]; then
  cp "$ARM_METAL" "$OUT_DIR/libexec/libggml-metal.so"
elif [ -n "$X64_METAL" ]; then
  cp "$X64_METAL" "$OUT_DIR/libexec/libggml-metal.so"
fi

# 统一所有 .so 的 install_name 与依赖为 @rpath，并补 ad-hoc 签名
for f in "$OUT_DIR/libexec"/*.so; do
  [ -f "$f" ] || continue
  chmod u+w "$f"
  install_name_tool -id "@rpath/$(basename "$f")" "$f" 2>/dev/null || true
  for dep in $(otool -L "$f" | awk 'NR>1 && $1 ~ /libggml[^\/]*\.dylib$/ {print $1}'); do
    dep_base="$(basename "$dep")"
    if [ "$dep" != "@rpath/$dep_base" ]; then
      install_name_tool -change "$dep" "@rpath/$dep_base" "$f"
    fi
  done
  install_name_tool -add_rpath @loader_path/../lib "$f" 2>/dev/null || true
  codesign -s - -f "$f"
done

for f in "$OUT_DIR/lib"/*.dylib; do
  [ -f "$f" ] && [ ! -L "$f" ] && codesign -s - -f "$f"
done

if ! ls "$OUT_DIR/libexec"/libggml-cpu*.so >/dev/null 2>&1; then
  echo "未找到任何 libggml-cpu*.so，请检查 ggml 安装目录" >&2
  exit 1
fi

printf '%s\n' "$STAMP_VAL" > "$STAMP"
echo "ggml universal 构建完成：$OUT_DIR"
xcrun lipo -archs "$OUT_DIR/lib/libggml.dylib"
xcrun lipo -archs "$OUT_DIR/lib/libggml-base.dylib"
for f in "$OUT_DIR/libexec"/*.so; do
  printf "  %-36s %s\n" "$(basename "$f")" "$(xcrun lipo -archs "$f")"
done
