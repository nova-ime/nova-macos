#!/bin/bash
# 同一离线包验证前后端格式和市场隔离。只在临时目录解包，不安装。
set -euo pipefail
cd "$(dirname "$0")/.."
W=${NOVA_WINDOWS_DIR:-../nova-windows}
P=${NOVA_PLUGINS_DIR_ROOT:-../nova-plugins}
D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
export CLANG_MODULE_CACHE_PATH="$D/clang" SWIFT_MODULE_CACHE_PATH="$D/swift" TMPDIR="$D"
python3 -I -B scripts/check-capture-archive.py "$D"
python3 -I -B - "$P" "$D/letter-navigation" <<'PY'
import sys
from pathlib import Path
plugins, directory = map(Path, sys.argv[1:3])
sys.path.insert(0, str(plugins / "scripts"))
import build_registry as market
errors = market.validate_one_dir(directory, None, None)[3]
assert len(errors) == 1 and "capture_keys" in errors[0], errors
assert market.preview_only({"compat":{"capture_keys":{}}})
assert not market.preview_only({"capabilities":"navigation"})
PY
python3 -I -B scripts/novaplugin.py check "$D/letter-navigation"
python3 -I -B "$P/scripts/novaplugin.py" check "$D/letter-navigation"
clang++ -std=c++17 -I"$W/include" "$W/nova/tests/plugins/novaplugin_check.cpp" -o "$D/cpp"
swiftc sources/NovaPlugins.swift "$W/nova/tests/plugins/novaplugin_check.swift" -o "$D/swift-check"
"$D/cpp" "$D/letter-navigation"
"$D/swift-check" "$D/letter-navigation"
cat > "$D/registry.json" <<'JSON'
{"plugins":[{"id":"visible","type":"hook","name":"visible","version":"1.0.0"},{"id":"preview","type":"hook","name":"preview","version":"1.0.0","compat":{"capture_keys":{}}},{"id":"preview-requires","type":"hook","name":"preview","version":"1.0.0","compat":{"macos":"1.0.6","windows":"1.0.6","requires":["capture_keys"]}}]}
JSON
cat > "$D/main.swift" <<'SWIFT'
import Foundation
let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let registry = try JSONDecoder().decode(MarketRegistry.self, from: bytes)
precondition(registry.plugins.map { $0.id } == ["visible"])
SWIFT
swiftc sources/NovaPlugins.swift NovaPluginsApp/MarketplaceClient.swift "$D/main.swift" -o "$D/swift-market"
"$D/swift-market" "$D/registry.json"
cat > "$D/check.cpp" <<'CPP'
#include "NovaMarketplace.h"
#include <fstream>
#include <iterator>
int main(int argc, char** argv) {
  std::ifstream f(argv[1]);
  std::string json((std::istreambuf_iterator<char>(f)), {});
  nova_market::MarketRegistry r;
  std::string why;
  return !(nova_market::parse_registry_json(json, &r, &why) &&
           r.plugins.size() == 1 && r.plugins.front().id == "visible");
}
CPP
clang++ -std=c++17 -I"$W/include" -I"$W/NovaPlugins" "$W/NovaPlugins/NovaMarketplace.cpp" "$D/check.cpp" -o "$D/cpp-market"
"$D/cpp-market" "$D/registry.json"
echo "PASS offline capture package and marketplace preview isolation"
