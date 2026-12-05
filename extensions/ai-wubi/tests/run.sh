#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
here="$PWD"
data=$(mktemp -d)
trap 'rm -rf "$data"' EXIT
base='/Library/Input Methods/NovaSquirrel.app/Contents'
fw="$base/Frameworks"
mkdir -p "$data/lua" "$data/build"
cp lua/* "$data/lua/"
cp *.dict.yaml *.schema.yaml jidian_context.tsv "$data/"

printf 'patch:\n  schema_list:\n    - schema: nova_ai_wubi\n' > "$data/default.custom.yaml"
"$base/MacOS/rime_deployer" --build "$data" "$base/SharedSupport" "$data/build" >/dev/null 2>&1
clang++ -O2 -std=c++17 tests/probe.cc -o "$data/probe" -Wl,-rpath,"$fw" -Wl,-rpath,"$fw/rime-plugins" "$fw/librime.1.dylib" "$fw/rime-plugins/librime-lua.dylib"
python3 tests/regression.py "$data/probe" "$base/SharedSupport" "$data"
python3 tests/auto_split.py "$data/probe" "$base/SharedSupport" "$data"
