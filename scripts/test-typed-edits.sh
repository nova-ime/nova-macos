#!/bin/bash
# 终端里直通键改上文的前端部分（sources/NovaTypedEdits.swift）：哪些键跟得上、操作怎样合并。
# nova_lm 怎样照着增删上文见 scripts/test-terminal-context.sh。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cp "$ROOT/scripts/test-typed-edits.swift" "$T/main.swift"
CLANG_MODULE_CACHE_PATH="$T/clang" SWIFTC_MODULE_CACHE_PATH="$T/swift" TMPDIR="$T" \
  swiftc "$ROOT/sources/NovaTypedEdits.swift" "$T/main.swift" -o "$T/t"
"$T/t"
