#!/bin/bash
# 打错键的实机回归（librime + GPT-2）：
#   1. 全拼纠错：颠倒、邻键、重复、元音打混，由整句上下文选对的音节（nova-windows#63 的 nihooma）；打对的不变；
#   2. 双拼按出不成立的键对：标成打错键（树上 t 块），显示用户打的字母，备选按实际按键找，选中后整句重新解码；
#      以前小鹤 db 会原样传进引擎，变成自然码的 dou，悄悄出「都」；
#   3. 第一个音节就打错也有备选；正打到半个音节时备选不消失；连按两次空格，上屏的是用户打的字母；
#   4. 小鹤、微软、搜狗里每一对不成立的键都停在打错键，不出别的字。
# 不碰 ~/Library/NovaSquirrel，独立临时目录，退出即清理。用法：bash scripts/test-typo.sh（NOVA_APP 可换一份构建）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${NOVA_APP:-$ROOT/build-release/Build/Products/Release/Squirrel.app}"
FW="$APP/Contents/Frameworks"; SS="$APP/Contents/SharedSupport"
[ -d "$SS/build" ] || { echo "缺少构建产物，请先运行 scripts/build-nova.sh"; exit 1; }
T=$(mktemp -d -t nova-typotest); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/user" "$T/log" "$T/shared"
for item in "$SS"/*; do
  base="$(basename "$item")"
  if [ "$base" = lua ]; then ln -s "$ROOT/nova-schema/lua" "$T/shared/lua"; else ln -s "$item" "$T/shared/$base"; fi
done
cat > "$T/t.cc" <<'EOF'
#include <chrono>
#include <cstdio>
#include <fstream>
#include <map>
#include <set>
#include <string>
#include <thread>
#include "librime/src/rime_api.h"
using std::string;
static RimeApi* api; static RimeSessionId sid; static int failures = 0; static string committed;
static void key(int k) {
  api->process_key(sid, k, 0);
  RIME_STRUCT(RimeCommit, cm);
  if (api->get_commit(sid, &cm)) { committed += cm.text ? cm.text : ""; api->free_commit(&cm); }
}
static void use(const char* layout) {
  api->clear_composition(sid);
  const string l = layout;
  api->set_option(sid, "zrm", l == "zrm"); api->set_option(sid, "quanpin", l == "quanpin"); api->set_option(sid, "english", True);
  api->set_property(sid, "nova_layout", layout); api->set_property(sid, "nova_plugins_gen", "1");
  api->set_property(sid, "nova_lm_reset", "1"); committed.clear();
}
static void type(const string& s) { for (unsigned char c : s) key(c); }
static string prop(const char* n) { static char b[16384]; b[0] = 0; api->get_property(sid, n, b, sizeof b); return b; }
static string top() {
  RIME_STRUCT(RimeContext, c); string t;
  if (api->get_context(sid, &c)) { if (c.menu.num_candidates) t = c.menu.candidates[0].text; api->free_context(&c); }
  return t;
}
static void check(bool ok, const string& name, const string& detail) {
  if (!ok) failures++;
  if (!ok || name[0] != '.') std::printf("%s [%s] %s\n", ok ? "PASS" : "FAIL", name.c_str(), detail.c_str());
}
// 打错键那一行（标记头含 t）；没有时为空。
static string typo_line() {
  const string t = prop("nova_tree"); size_t p = 0;
  while (p < t.size()) {
    size_t e = t.find('\n', p); if (e == string::npos) e = t.size();
    const string l = t.substr(p, e - p); p = e + 1;
    if (l.substr(0, l.find('a')).find('t') != string::npos) return l;
  }
  return "";
}
int main(int, char** v) {
  api = rime_get_api(); RIME_STRUCT(RimeTraits, t);
  t.shared_data_dir = v[1]; t.user_data_dir = v[2]; t.log_dir = v[3]; t.app_name = "rime.nova-typo"; t.min_log_level = 2;
  api->setup(&t); api->initialize(&t);
  if (api->start_maintenance(True)) api->join_maintenance_thread();
  sid = api->create_session(); if (!api->select_schema(sid, "nova")) return 1;
  for (int i = 0; i < 600 && prop("nova_lm_ready") != "1"; i++) { use("zrm"); type("ni"); std::this_thread::sleep_for(std::chrono::milliseconds(50)); }
  if (prop("nova_lm_ready") != "1") { std::puts("FAIL 模型没加载"); return 1; }

  for (auto& [in, want] : std::map<string, string>{{"nihooma", "你好吗"}, {"nohaoma", "你好吗"}, {"nihaoma", "你好吗"},
         {"zhegewnetihenjiandan", "这个问题很简单"},
         {"zhegewentihenjiandan", "这个问题很简单"}, {"wm", "我们"}, {"zgr", "中国人"}}) {
    use("quanpin"); type(in); check(top() == want, "全拼 " + in, top());
  }
  // 句末只是英文词头、又能纠成常用音节：中文第 1，带英文的写法第 2；整个英文词不变。
  for (auto& [in, want] : std::map<string, std::pair<string, string>>{{"henhoo", {"很好", "很hoo"}}, {"henhoa", {"很好", "很hoa"}}}) {
    use("quanpin"); type(in); RIME_STRUCT(RimeContext, c); string second;
    if (api->get_context(sid, &c)) { if (c.menu.num_candidates > 1) second = c.menu.candidates[1].text; api->free_context(&c); }
    check(top() == want.first && second == want.second, "全拼 " + in, top() + "，第 2 位 " + second);
    key('1'); check(prop("nova_tree").find(want.second) != string::npos || committed == want.second, in + " 按 1 换成英文写法", prop("nova_tree") + committed);
  }
  for (auto& [in, want] : std::map<string, string>{{"henhook", "很hook"}, {"henhood", "很hood"}, {"zhegehook", "这个hook"}, {"henhooa", "很好啊"}}) {
    use("quanpin"); type(in); check(top() == want, "全拼 " + in, top());
  }
  use("flypy"); type("wodbvege");
  string l = typo_line();
  check(top() == "我" && l.find("\tdbvege\x1f") != string::npos, "小鹤 wodbvege 标成打错键", top());
  check(l.find("我对这个") != string::npos, "小鹤 wodbvege 备选有「我对这个」", "");
  key('1'); check(typo_line().empty() && top().size() == 12, "选备选后整句重新解码", top());
  use("flypy"); type("wodbveg"); check(typo_line().find("\x1f\x1f") != string::npos, "半个音节时备选还在", "");
  for (const char* lay : {"flypy", "zrm"}) {
    use(lay); type(string(lay) == "zrm" ? "syquiifj" : "dbvege");
    check(typo_line().find("\x1f\x1f") != string::npos, string(lay) + " 第一个音节打错也有备选", "");
  }
  use("flypy"); type("wohfwbqu  "); check(committed == "我很wbqu", "两次空格原样上屏打的字母", committed);
  use("flypy"); type("wohfxihrvege"); check(top() == "我很喜欢这个" && typo_line().empty(), "打对的不变", top());

  for (const char* lay : {"flypy", "mspy", "sogou"}) {
    std::set<string> valid; std::ifstream f(string(v[1]) + "/plugins/" + lay + "/keys.tsv"); string line;
    while (std::getline(f, line)) valid.insert(line.substr(0, 2));
    int bad = 0, n = 0;
    for (char a = 'a'; a <= 'z'; a++) for (char b = 'a'; b <= 'z'; b++) {
      const string p{a, b};
      if (valid.count(p) || p == "ck") continue;  // ni + ck 是英文 nick，中英混输认成英文
      n++; use(lay); type("ni"); const string first = top(); type(p);
      if (top() != first || typo_line().empty()) { if (bad++ < 5) std::printf("  %s %s → %s\n", lay, p.c_str(), top().c_str()); }
    }
    check(bad == 0 && n > 100, string(lay) + " 不成立的键对都标成打错键", std::to_string(n - bad) + "/" + std::to_string(n));
  }
  api->destroy_session(sid); api->finalize();
  if (failures) { std::printf("%d 处失败\n", failures); return 1; }
  std::puts("打错键回归全部通过");
}
EOF
clang++ -std=c++17 -O2 "$T/t.cc" -I"$ROOT" -L"$FW" -lrime.1 -Wl,-rpath,"$FW" -o "$T/t"
(cd "$APP/Contents/MacOS" && "$T/t" "$T/shared" "$T/user" "$T/log")
