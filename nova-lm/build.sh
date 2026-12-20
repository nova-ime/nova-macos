#!/bin/bash
# Builds librime-nova-lm.dylib (Universal arm64 + x86_64 by default) into lib/rime-plugins/,
# next to the other Rime plugins.
# NOVA_LM_BACKEND=ane|dual|cpu; default: dual.
# NOVA_ARCHS="arm64 x86_64" by default (set NOVA_ARCHS=arm64 for a quick single-arch build).
set -euo pipefail
cd "$(dirname "$0")"
ROOT=..
BREW=$(brew --prefix)
ARCHS="${NOVA_ARCHS:-arm64 x86_64}"
BACKEND="${NOVA_LM_BACKEND:-dual}"

case "$BACKEND" in
  ane|dual|cpu) ;;
  *) echo "NOVA_LM_BACKEND must be ane, dual, or cpu (got $BACKEND)" >&2; exit 1 ;;
esac

GGML_PREFIX=""
if [[ "$BACKEND" != ane ]]; then
  if [[ -n "${NOVA_GGML_DIR:-}" ]]; then
    GGML_PREFIX="$NOVA_GGML_DIR"
  else
    "$ROOT/scripts/build-ggml.sh"
    GGML_PREFIX="$ROOT/.scratch/ggml-universal"
  fi
  if [[ ! -f "$GGML_PREFIX/lib/libggml.dylib" ]]; then
    echo "NOVA_LM_BACKEND=$BACKEND needs ggml in $GGML_PREFIX (run scripts/build-ggml.sh)" >&2
    exit 1
  fi
fi

SOURCES=(nova_lm.cc)
DEFINES=(-DACCELERATE_NEW_LAPACK)
COMPILE_FLAGS=()
INCLUDES=(-I include -I "$ROOT/librime/src" -I "$ROOT/librime/include")
LIBS=("$ROOT/lib/librime.1.dylib")
FRAMEWORKS=(-framework Accelerate)

if [[ "$BACKEND" == ane || "$BACKEND" == dual ]]; then
  SOURCES+=(ane_tree_lm.mm)
  DEFINES+=(-DNOVA_LM_HAS_ANE)
  COMPILE_FLAGS+=(-fobjc-arc)
  FRAMEWORKS+=(-framework CoreML -framework Foundation)
fi
if [[ "$BACKEND" == ane ]]; then
  DEFINES+=(-DNOVA_LM_ANE_ONLY)
else
  INCLUDES+=(-I "$GGML_PREFIX/include")
  LIBS+=(-L "$GGML_PREFIX/lib" -lggml -lggml-base)
fi
INCLUDES+=(-I "$BREW/include")

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

BINS=()
for arch in $ARCHS; do
  out="$TMP/librime-nova-lm-${arch}.dylib"
  clang++ -O3 -std=c++17 -arch "$arch" -mmacosx-version-min=13.0 -dynamiclib -fPIC \
    ${COMPILE_FLAGS[@]+"${COMPILE_FLAGS[@]}"} \
    "${DEFINES[@]}" "${INCLUDES[@]}" \
    "${SOURCES[@]}" -o "$out" \
    -install_name @rpath/librime-nova-lm.dylib \
    "${LIBS[@]}" "${FRAMEWORKS[@]}"
  BINS+=("$out")
done

mkdir -p "$ROOT/lib/rime-plugins"
OUT_PLUG="$ROOT/lib/rime-plugins/librime-nova-lm.dylib"
if [[ "${#BINS[@]}" -eq 1 ]]; then
  cp "${BINS[0]}" "$OUT_PLUG"
else
  xcrun lipo -create "${BINS[@]}" -output "$OUT_PLUG"
fi
codesign -s - -f "$OUT_PLUG"
echo "built $OUT_PLUG ($BACKEND backend, archs: $(xcrun lipo -archs "$OUT_PLUG"))"

if [[ "$BACKEND" != ane ]]; then
  # ggml picks its CPU/Metal backend at run time; the plugin looks for them in rime-plugins/nova-lm/.
  rm -rf "$ROOT/lib/rime-plugins/nova-lm"
  mkdir -p "$ROOT/lib/rime-plugins/nova-lm"
  for f in "$GGML_PREFIX/libexec"/libggml-cpu*.so "$GGML_PREFIX/libexec/libggml-metal.so"; do
    [ -f "$f" ] && cp "$f" "$ROOT/lib/rime-plugins/nova-lm/"
  done
  echo "copied ggml CPU/Metal backends to $ROOT/lib/rime-plugins/nova-lm/"
fi
