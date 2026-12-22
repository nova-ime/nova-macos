#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
W=${NOVA_WINDOWS_DIR:-../nova-windows}
P=${NOVA_PREVIEW_EXAMPLES:-${NOVA_MARKET_REPO:-../nova-plugins}/examples}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export CLANG_MODULE_CACHE_PATH="$T/cache"
cat >"$T/scan.swift" <<'SWIFT'
import Foundation
@main struct Probe {
  static func main() {
    let plugins = NovaPlugins.scan(builtin: nil, user: URL(fileURLWithPath: CommandLine.arguments[1]), novaVersion: "1.0.6.3")
    guard let p = plugins.first(where: { $0.id == CommandLine.arguments[2] }) else { exit(2) }
    print(p.usable ? "ok" : "broken")
  }
}
SWIFT
for v in current old; do
  mkdir -p "$T/$v"
  if [ "$v" = old ]; then
    git show v1.0.6.3-beta.8:sources/NovaPlugins.swift >"$T/$v/NovaPlugins.swift"
    git show v1.0.6.3-beta.8:scripts/novaplugin.py >"$T/$v/novaplugin.py"
    git -C "$W" archive v1.0.6.3-beta.8 include | tar xf - -C "$T/$v"
  else
    cp scripts/novaplugin.py sources/NovaPlugins.swift "$T/$v/"
    cp -R "$W/include" "$T/$v/"
  fi
  clang++ -std=c++17 -I"$T/$v/include" "$W/nova/tests/plugins/novaplugin_check.cpp" -o "$T/$v/check"
  swiftc "$T/$v/NovaPlugins.swift" "$T/scan.swift" -o "$T/$v/scan"
  swiftc "$T/$v/NovaPlugins.swift" "$W/nova/tests/plugins/novaplugin_check.swift" -o "$T/$v/sw"
done
for pid in aux-code-hint keymap-letter-cursor; do
  cap=candidate_annotation
  if [ "$pid" = keymap-letter-cursor ]; then cap=navigation; fi
  "$T/current/check" --install "$P/$pid" plugins "$T/user-$pid" nova-schema/nova_quanpin.txt
  cp -R "$T/user-$pid" "$T/swift-$pid"
  D="$T/user-$pid/$pid"
  test -s "$D/hook.lua"
  shasum -a 256 "$D"/* >"$T/before"
  for v in current old current; do
    for checker in py sw check; do
      cmd=("$T/$v/$checker")
      if [ "$checker" = py ]; then cmd=(python3 "$T/$v/novaplugin.py" check); fi
      if "${cmd[@]}" "$D" >"$T/check.log" 2>&1; then
        test "$v" = current
      else
        cat "$T/check.log"
        test "$v" = old && grep -q "$cap" "$T/check.log" || exit 1
      fi
    done
    expected=ok
    if [ "$v" = old ]; then expected=broken; fi
    "$T/$v/check" --scan plugins "$T/user-$pid" | grep "$pid .* $expected$"
    "$T/$v/scan" "$T/swift-$pid" "$pid" | grep -x "$expected"
    shasum -a 256 -c "$T/before" >/dev/null
  done
done
echo "PASS isolated installation, Beta.8 rejection, restored validation for both hooks"
