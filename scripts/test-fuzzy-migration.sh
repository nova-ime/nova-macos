#!/bin/bash
# 市场模糊音插件（1.0.6.3 起只给 1.0.6.2 及以前列出）→ 内置 11 对开关的升级迁移单测（NovaPluginMigration.builtinFuzzyPairs），规则写在 .swift 里。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cp "$ROOT/scripts/test-fuzzy-migration.swift" "$T/main.swift"
CLANG_MODULE_CACHE_PATH="$T/clang" SWIFTC_MODULE_CACHE_PATH="$T/swift" TMPDIR="$T" \
  swiftc "$ROOT/sources/NovaPlugins.swift" "$T/main.swift" -o "$T/t"
"$T/t"
