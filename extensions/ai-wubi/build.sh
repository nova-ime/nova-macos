#!/bin/bash
set -eu
cd "$(dirname "$0")"
fw='/Library/Input Methods/NovaSquirrel.app/Contents/Frameworks'
python3 prepare_dictionary.py
python3 prepare_context.py
clang++ -O3 -arch arm64 -std=c++17 -bundle native/scorer.cc \
  -Wl,-rpath,"$fw" -Wl,-rpath,"$fw/rime-plugins" \
  "$fw/libggml-base.1.dylib" "$fw/rime-plugins/librime-lua.dylib" -o lua/nova_wubi_score.so
codesign --force --sign - lua/nova_wubi_score.so
