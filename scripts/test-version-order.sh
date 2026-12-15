#!/bin/bash
# 版本号比较对拍：五处实现必须对 scripts/version-order.txt 里任意两个写法给出同样的先后。
#   Swift   NovaPluginCheck.compareVersions（sources/NovaPlugins.swift，输入法和插件中心共用）
#   Python  novaplugin.py 的 compare_versions（本仓库一份、../nova-plugins 一份）
#   C++     ../nova-windows/include/NovaVersion.h
#   Bash    ../nova-update/nova-update.sh 的 newer
#   PowerShell ../nova-update/nova-update.ps1 的 Compare-Ver（本机有 pwsh 才跑）
# 兄弟仓库不在就跳过那一项并说明。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; UP="$(cd "$ROOT/.." && pwd)"
FX="$ROOT/scripts/version-order.txt"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0

cat > "$T/main.swift" <<'SW'
import Foundation
let rows = try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).split(separator: "\n")
  .filter { !$0.hasPrefix("#") }.map { $0.split(separator: " ").map(String.init) }
var bad = 0
for (i, a) in rows.enumerated() { for (j, b) in rows.enumerated() { for x in a { for y in b {
  if NovaPluginCheck.compareVersions(x, y) != (i < j ? -1 : (i > j ? 1 : 0)) { bad += 1; print("  \(x) vs \(y)") }
}}}}
exit(bad == 0 ? 0 : 1)
SW
CLANG_MODULE_CACHE_PATH="$T/c" SWIFTC_MODULE_CACHE_PATH="$T/s" TMPDIR="$T" \
  swiftc "$ROOT/sources/NovaPlugins.swift" "$T/main.swift" -o "$T/sw" >/dev/null
if "$T/sw" "$FX"; then echo "PASS Swift"; else echo "FAIL Swift"; fail=1; fi

for py in "$ROOT/scripts/novaplugin.py" "$UP/nova-plugins/scripts/novaplugin.py"; do
  [ -f "$py" ] || { echo "SKIP Python（没有 $py）"; continue; }
  if python3 -I -B - "$py" "$FX" <<'PY'
import sys, importlib.util
spec = importlib.util.spec_from_file_location("np", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
rows = [l.split() for l in open(sys.argv[2], encoding="utf-8") if l.strip() and not l.startswith("#")]
bad = [(x, y) for i, a in enumerate(rows) for j, b in enumerate(rows) for x in a for y in b
       if m.compare_versions(x, y) != ((i > j) - (i < j))]
for x, y in bad[:10]: print("  ", x, "vs", y)
sys.exit(1 if bad else 0)
PY
  then echo "PASS Python ${py#$UP/}"; else echo "FAIL Python ${py#$UP/}"; fail=1; fi
done

if [ -f "$UP/nova-windows/include/NovaVersion.h" ]; then
  cat > "$T/t.cpp" <<'CC'
#include <NovaVersion.h>
#include <cstdio>
#include <fstream>
#include <sstream>
int main(int, char** argv) {
  std::ifstream f(argv[1]); std::vector<std::vector<std::string>> rows; std::string line;
  while (std::getline(f, line)) { if (line.empty() || line[0] == '#') continue; std::istringstream ss(line); std::vector<std::string> r; std::string w; while (ss >> w) r.push_back(w); rows.push_back(r); }
  int bad = 0;
  for (size_t i = 0; i < rows.size(); ++i) for (size_t j = 0; j < rows.size(); ++j) for (auto& x : rows[i]) for (auto& y : rows[j])
    if (nova_version::compare(x, y) != (i < j ? -1 : (i > j ? 1 : 0))) { ++bad; std::printf("  %s vs %s\n", x.c_str(), y.c_str()); }
  return bad != 0;
}
CC
  clang++ -std=c++17 -Wall -Wextra -Werror -I"$UP/nova-windows/include" "$T/t.cpp" -o "$T/cc"
  if "$T/cc" "$FX"; then echo "PASS C++ NovaVersion.h"; else echo "FAIL C++"; fail=1; fi
else echo "SKIP C++（没有 ../nova-windows）"; fi

SH="$UP/nova-update/nova-update.sh"
if [ -f "$SH" ]; then
  if bash -c '
    eval "$(sed -n "/^VER_RE=/,/^}/p" "$1")"
    rows=(); while IFS= read -r l; do [[ -z "$l" || "$l" == \#* ]] || rows+=("$l"); done < "$2"
    bad=0
    for ((i=0;i<${#rows[@]};i++)); do for ((j=0;j<${#rows[@]};j++)); do for x in ${rows[i]}; do for y in ${rows[j]}; do
      newer "$x" "$y"; got=$?; want=1; ((i>j)) && want=0
      [ $got = $want ] || { echo "  newer $x $y"; bad=1; }
      [[ "${x#v}" =~ $VER_RE ]] || { echo "  VER_RE 不认 $x"; bad=1; }
    done; done; done; done
    exit $bad' _ "$SH" "$FX"; then echo "PASS Bash nova-update.sh"; else echo "FAIL Bash"; fail=1; fi
else echo "SKIP Bash（没有 ../nova-update）"; fi

PS="$UP/nova-update/nova-update.ps1"
if [ -f "$PS" ] && command -v pwsh >/dev/null; then
  cat > "$T/t.ps1" <<'P1'
param($Script, $Fixture)
$src = Get-Content -Raw $Script
$start = $src.IndexOf('function Split-Ver'); $end = $src.IndexOf('# 已安装的版本')
Invoke-Expression $src.Substring($start, $end - $start)
$rows = @(Get-Content $Fixture | Where-Object { $_ -and -not $_.StartsWith('#') } | ForEach-Object { ,@($_ -split ' ') })
$bad = 0
for ($i = 0; $i -lt $rows.Count; $i++) { for ($j = 0; $j -lt $rows.Count; $j++) { foreach ($x in $rows[$i]) { foreach ($y in $rows[$j]) {
  $want = [Math]::Sign($i - $j)
  if ((Compare-Ver $x $y) -ne $want) { $bad++; Write-Host "  $x vs $y" } } } } }
exit ([int]($bad -ne 0))
P1
  if pwsh -NoProfile -File "$T/t.ps1" "$PS" "$FX"; then echo "PASS PowerShell nova-update.ps1"; else echo "FAIL PowerShell"; fail=1; fi
else echo "SKIP PowerShell（本机没有 pwsh；到 Windows 测试机上跑）"; fi

exit $fail
