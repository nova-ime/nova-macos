#!/bin/bash
# 小鹤形码实机回归（nova-macos#68）：用更正后的码表编一份词库，按小鹤双拼 + 形码打，首选必须是对应的字。
#   更正过的字：新码能打出来，以前随包的旧码也照样能打；常用字抽查。
# 不碰 ~/Library/NovaSquirrel，独立临时目录，退出即清理。用法：bash scripts/test-aux-flypy.sh（NOVA_APP 可换一份构建）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${NOVA_APP:-$ROOT/build-release/Build/Products/Release/Squirrel.app}/Contents"
APP="$(cd "$APP" && pwd)"; SS="$APP/SharedSupport"; A="$ROOT/.scratch/wanxiang/aux"
T=$(mktemp -d -t nova-auxflypy); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/user/build" "$T/shared" "$T/log"
for item in "$SS"/*; do
  base="$(basename "$item")"
  if [ "$base" = lua ]; then ln -s "$ROOT/nova-schema/lua" "$T/shared/lua"; else ln -s "$item" "$T/shared/$base"; fi
done
python3 -I -B "$ROOT/scripts/wanxiang/aux_tables.py" fix "$A/nova_aux_flypy.txt" "$ROOT/scripts/wanxiang/aux_fixes/flypy.tsv" "$T/codes.tsv"
cmp "$T/codes.tsv" "$SS/plugins/aux-flypy/codes.tsv" || { echo "FAIL 随包码表不是更正后的"; exit 1; }
python3 -I -B "$ROOT/scripts/wanxiang/aux_tables.py" gen "$A/nova_wx.base.txt" "$T/codes.tsv" "$T/user" flypy
(cd "$T/user" && "$APP/MacOS/rime_deployer" --compile "$SS/nova.schema.yaml" "$T/user" "$SS" "$T/user/build") > "$T/log/deploy" 2>&1 \
  || { tail -5 "$T/log/deploy"; exit 1; }
cat > "$T/t.cc" <<'EOF'
#include <cstdio>
#include <string>
#include <vector>
#include "librime/src/rime_api.h"
int main(int, char** v) {
  auto* a = rime_get_api(); RIME_STRUCT(RimeTraits, t);
  t.shared_data_dir = v[1]; t.user_data_dir = v[2]; t.log_dir = v[3]; t.app_name = "rime.nova-auxflypy"; t.min_log_level = 2;
  a->setup(&t); a->initialize(&t);
  auto s = a->create_session(); if (!a->select_schema(s, "nova")) return 1;
  a->set_option(s, "zrm", False); a->set_option(s, "quanpin", False);
  a->set_property(s, "nova_layout", "flypy"); a->set_property(s, "nova_plugins_gen", "1");
  int bad = 0;
  const std::vector<std::pair<std::string, std::string>> cases{
      {"dzPE", "兜"}, {"dzBE", "兜"}, {"ytAD", "戉"}, {"ytGV", "戉"},
      // 现行拆法和以前随包的拆法都能打
      {"gjWX", "感"}, {"gjXX", "感"}, {"muAN", "木"}, {"muUN", "木"}, {"njAG", "南"}, {"njUG", "南"}, {"nnPA", "鸟"}, {"nnWD", "鸟"},
      {"yjAH", "燕"}, {"yjNH", "燕"}, {"ulAN", "爽"}, {"wwAD", "威"}, {"xmAD", "咸"}, {"vuGG", "竹"}, {"jbAV", "今"},
      {"niRX", "你"}, {"dz`pe", "兜"}, {"hcNZ", "好"}, {"xkKP", "形"}, {"mkOO", "明"}, {"xtXZ", "学"}, {"glDI", "广"}};
  for (const auto& [in, want] : cases) {
    a->clear_composition(s);
    for (unsigned char c : in) a->process_key(s, c, 0);
    RIME_STRUCT(RimeContext, c); std::string all; bool ok = false;
    if (a->get_context(s, &c)) {
      for (int i = 0; i < c.menu.num_candidates; i++) { all += std::string(" ") + c.menu.candidates[i].text; if (!i) ok = want == c.menu.candidates[i].text; }
      a->free_context(&c);
    }
    std::printf("%s %s 要 %s：%s\n", ok ? "PASS" : "FAIL", in.c_str(), want.c_str(), all.c_str()); bad += !ok;
  }
  a->destroy_session(s); a->finalize();
  return bad ? 1 : 0;
}
EOF
clang++ -std=c++17 -O2 "$T/t.cc" -I"$ROOT" -L"$APP/Frameworks" -lrime.1 -Wl,-rpath,"$APP/Frameworks" -o "$T/t"
(cd "$APP/MacOS" && "$T/t" "$T/shared" "$T/user" "$T/log" 2> "$T/log/err")
