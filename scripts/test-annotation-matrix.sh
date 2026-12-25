#!/bin/bash
# Rebuild individual aux dictionaries outside the app and user profile.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
APP="${NOVA_APP:-$PWD/build-release/Build/Products/Release/Squirrel.app}/Contents"
SS="$APP/SharedSupport"
A="$PWD/.scratch/wanxiang/aux"
MARKET="$(cd "${NOVA_MARKET_REPO:-../nova-plugins}" && pwd)"
export NOVA_ANNOTATION_DIR="$MARKET/plugins/aux-code-hint/"
test -s "$NOVA_ANNOTATION_DIR/hook.lua"
export NOVA_PLUGINS_DIR="$MARKET/plugins"
unset NOVA_ANNOTATION_BUILD NOVA_ANNOTATION_BENCH
for s in zrm flypy moqi tiger; do
  echo "SCHEME $s"
  export NOVA_ANNOTATION_CODES="$A/nova_aux_$s.txt"
  if [ -f "scripts/wanxiang/aux_fixes/$s.tsv" ]; then  # 和 build-nova.sh 一样先更正
    python3 -I -B scripts/wanxiang/aux_tables.py fix "$NOVA_ANNOTATION_CODES" "scripts/wanxiang/aux_fixes/$s.tsv" "$T/codes-$s.tsv"
    export NOVA_ANNOTATION_CODES="$T/codes-$s.tsv"
  fi
  if [ "$s" = tiger ]; then
    cmp "$NOVA_ANNOTATION_CODES" "$MARKET/plugins/aux-tiger/codes.tsv"
  else
    cmp "$NOVA_ANNOTATION_CODES" "$SS/plugins/aux-$s/codes.tsv"
  fi
  if [ "$s" = zrm ]; then
    export NOVA_ANNOTATION_BENCH=1
  else
    unset NOVA_ANNOTATION_BENCH
    d="$T/$s"
    mkdir -p "$d/build"
    python3 -I scripts/wanxiang/aux_tables.py gen "$A/nova_wx.base.txt" "$NOVA_ANNOTATION_CODES" "$d" "$s"
    (cd "$d"; GLOG_logtostderr=1 "$APP/MacOS/rime_deployer" --compile "$SS/nova.schema.yaml" "$d" "$SS" "$d/build")
    test -s "$d/build/nova_wx.reverse.bin"
    export NOVA_ANNOTATION_BUILD="$d/build"
  fi
  bash scripts/test-sentence-invariants.sh
done
