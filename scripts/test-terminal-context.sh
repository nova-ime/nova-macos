#!/bin/bash
# 终端里直通按键后的上文（nova_lm_typed，nova-lm/nova_lm.cc 的 take_typed）实机回放：
#   1. 直通的数字接在上文后面，之后上屏的标点排在它后面（「只占」+ 1 退格 5 + Shift+5 -> 「只占5%」），
#      「左右」后打 ma 首选是「吗」；旧前端在这里发 "-" 清空上文（对照，只打印）；
#   2. 退格从上文末尾删一个字（汉字、emoji 按一个字删）；规整时并掉的空格不占退格；
#   3. 跟不上的键（方向键、回车……）前端照旧发 "-"：和 nova_lm_typed 同时到时 "-" 说了算；
#      普通应用读到的光标前文字（nova_lm_surrounding）也盖过 nova_lm_typed；nova_lm_reset 先清再接；
#   4. 上屏后紧跟退格（nova_lm_undo）：前端报了直通退格时上文按应用里的样子只删一个字，不整段撤掉；
#   5. 和标点暂存（nova_pending_prefix）交错：上屏文字接在直通字符后面，之后退格照删。
# 不碰 ~/Library/NovaSquirrel，独立临时目录，退出即清理。
# NOVA_APP：要测的 app（默认 build-release）；NOVA_CUSTOM：放进用户目录的 nova.custom.yaml（例如回放模板那份，
# 和线上用同一个模型）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${NOVA_APP:-$ROOT/build-release/Build/Products/Release/Squirrel.app}"
FW="$APP/Contents/Frameworks"
SS="$APP/Contents/SharedSupport"
RIME_PRESETS="${SQUIRREL_SHARED_SUPPORT:-/Library/Input Methods/Squirrel.app/Contents/SharedSupport}"
[ -d "$SS/build" ] || { echo "缺少构建产物：$SS/build，请先运行 scripts/build-nova.sh"; exit 1; }
[ -f "$FW/rime-plugins/librime-nova-lm.dylib" ] || { echo "缺少 $FW/rime-plugins/librime-nova-lm.dylib"; exit 1; }
TMP=$(mktemp -d -t nova-termctx); trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/user/nova_lm" "$TMP/log" "$TMP/shared" "$TMP/keymap"
touch "$TMP/user/nova_lm/debug.on"
[ -n "${NOVA_CUSTOM:-}" ] && cp "$NOVA_CUSTOM" "$TMP/user/nova.custom.yaml"
for item in "$SS"/*; do
  base="$(basename "$item")"
  if [ "$base" = lua ]; then
    ln -s "$ROOT/nova-schema/lua" "$TMP/shared/lua"
  elif [ "$base" = build ] && [ -d "$item" ]; then
    mkdir -p "$TMP/shared/build"
    for built in "$item"/*; do
      [ "$(basename "$built")" = nova.schema.yaml ] || ln -s "$built" "$TMP/shared/build/$(basename "$built")"
    done
  elif [ "$base" = nova.schema.yaml ] || [ "$base" = default.yaml ] ||
       [ "$base" = symbols.yaml ] || [ "$base" = symbols.custom.yaml ]; then
    [ -f "$ROOT/nova-schema/$base" ] && ln -s "$ROOT/nova-schema/$base" "$TMP/shared/$base"
  else
    ln -s "$item" "$TMP/shared/$base"
  fi
done
for preset in key_bindings.yaml punctuation.yaml; do
  [ -s "$RIME_PRESETS/$preset" ] && ln -sfn "$RIME_PRESETS/$preset" "$TMP/shared/$preset"
done
printf 'pending_punctuation: true\n' > "$TMP/keymap/keys.yaml"

cat > "$TMP/t.cc" <<'EOF'
#include <chrono>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <string>
#include <thread>
#include <vector>
#include "librime/src/rime_api.h"
static RimeApi* api; static RimeSessionId sid; static int failures = 0;
static std::string commits, logpath;
static const int kRelease = 1 << 30;
static const int BS = 0xff08, SHIFT_R = 0xffe2;
static void key(int k, int mask = 0) {
  api->process_key(sid, k, mask);
  RIME_STRUCT(RimeCommit, cm);
  if (api->get_commit(sid, &cm)) { if (cm.text) commits += cm.text; api->free_commit(&cm); }
}
static void keys(const char* s) { for (; *s; ++s) key((unsigned char)*s); }
static std::string prop(const char* n) { char b[4096] = {0}; api->get_property(sid, n, b, sizeof b); return b; }
static void set(const char* n, const std::string& v) { api->set_property(sid, n, v.c_str()); }
static std::string cand0() {
  RIME_STRUCT(RimeContext, ctx);
  std::string out;
  if (api->get_context(sid, &ctx)) {
    if (ctx.menu.num_candidates > 0 && ctx.menu.candidates[0].text) out = ctx.menu.candidates[0].text;
    api->free_context(&ctx);
  }
  return out;
}
static void expect(const char* name, const std::string& got, const std::string& want) {
  if (got == want) std::printf("PASS [%s]: %s\n", name, got.c_str());
  else { std::printf("FAIL [%s]: got '%s' want '%s'\n", name, got.c_str(), want.c_str()); ++failures; }
}
// debug.log 里最后一行 <kind> 的 context= 字段（commit、typed、surrounding、undo 行）。
static std::string last_context(const char* kind) {
  std::ifstream in(logpath);
  std::string line, found = "<none>";
  const std::string tag = std::string("\t") + kind + "\t";
  while (std::getline(in, line)) {
    if (line.find(tag) == std::string::npos) continue;
    size_t at = line.find("context=");
    if (kind == std::string("undo")) {  // undo\tmemory=0\tcontext=kept\t<text>
      found = at == std::string::npos ? "" : line.substr(at + 8);
    } else {
      found = at == std::string::npos ? "" : line.substr(at + 8);
      size_t tab = found.find('\t');
      if (tab != std::string::npos) found.resize(tab);
    }
  }
  return found;
}
static void reset(const char* keymap = "", const char* gen = "1") {
  api->clear_composition(sid);
  api->set_option(sid, "ascii_mode", False);
  api->set_option(sid, "zrm", True);
  api->set_option(sid, "quanpin", False);
  set("nova_layout", "zrm");
  set("nova_keymap_dirs", keymap);
  set("nova_plugins_gen", gen);
  set("nova_lm_typed", "");
  set("nova_lm_reset", "1");
  commits.clear();
}
// 前端在起手键前写的上文：打一个键让过滤器读走（和真实起手一样在 Apply 里），再删掉。
static void surrounding(const std::string& s) { set("nova_lm_surrounding", s); key('a'); key(BS); }
// 不上屏地让过滤器跑一次，读走 nova_lm_typed。
static void flush() { key('a'); key(BS); }

int main(int argc, char** argv) {
  api = rime_get_api();
  RIME_STRUCT(RimeTraits, tr);
  tr.shared_data_dir = argv[1]; tr.user_data_dir = argv[2]; tr.log_dir = argv[3];
  tr.distribution_code_name = "Squirrel"; tr.distribution_name = "Nova"; tr.distribution_version = "1.0.6";
  tr.app_name = "rime.termctx";
  logpath = std::string(argv[2]) + "/nova_lm/debug.log";
  api->setup(&tr); api->deployer_initialize(&tr); api->initialize(&tr);
  if (!api->deploy_config_file("nova.schema.yaml", "schema/version")) { std::printf("FAIL deploy\n"); return 2; }
  api->join_maintenance_thread();
  sid = api->create_session();
  if (!sid || !api->select_schema(sid, "nova")) { std::printf("FAIL select_schema\n"); return 2; }
  for (int i = 0; i < 2400 && prop("nova_lm_ready") != "1"; ++i) {
    key('a'); std::this_thread::sleep_for(std::chrono::milliseconds(50)); key(BS);
  }
  expect("model_ready", prop("nova_lm_ready"), "1");
  const std::string kDash = "-";

  // 1. 直通数字 + 之后上屏的标点：顺序照应用里的样子。前端没合并时（1 退格 5）也一样。
  reset();
  surrounding("之前不是个人数据只占");
  expect("start_context", last_context("surrounding"), "之前不是个人数据只占");
  set("nova_lm_typed", "1\b5");
  key('%');
  const std::string pct = commits;
  expect("percent_committed", pct.empty() ? "" : "1", "1");
  expect("typed_before_commit", last_context("commit"), "之前不是个人数据只占5" + pct);
  commits.clear();
  keys("zoyb"); key(' ');
  expect("commit_zuoyou", commits, "左右");
  expect("context_after_zuoyou", last_context("commit"), "之前不是个人数据只占5" + pct + "左右");
  keys("ma");
  expect("ma_first_is_吗", cand0(), "吗");
  // 对照：旧前端在「左右」前发 "-"，模型只看到「左右」。
  reset();
  surrounding("之前不是个人数据只占");
  key('%');
  set("nova_lm_surrounding", kDash);
  commits.clear();
  keys("zoyb"); key(' ');
  keys("ma");
  std::printf("INFO [old_frontend_wiped]: context=%s ma=%s\n", last_context("commit").c_str(), cand0().c_str());

  // 2. 退格删末尾一个字（按 Unicode 字符，不按字节）。
  reset();
  surrounding("价格😀");
  set("nova_lm_typed", "\b");
  flush();
  expect("bs_emoji", last_context("typed"), "价格");
  set("nova_lm_typed", "\b");
  flush();
  expect("bs_cjk", last_context("typed"), "价");
  set("nova_lm_typed", "\b\b\b");
  flush();
  expect("bs_past_start", last_context("typed"), "");
  // 规整时并掉的空格（第二个空格）不占上文，退格先删它、再删前一个空格、再删字。
  reset();
  surrounding("ab");
  set("nova_lm_typed", "  ");
  flush();
  expect("space_collapsed", last_context("typed"), "ab ");
  set("nova_lm_typed", "\b\b");
  flush();
  expect("bs_collapsed_space", last_context("typed"), "ab");
  set("nova_lm_typed", "\b");
  flush();
  expect("bs_after_collapsed", last_context("typed"), "a");
  // 直通的 ASCII 字母、符号、空格照原样接上。
  set("nova_lm_typed", "bc git status -s");
  flush();
  expect("ascii_appended", last_context("typed"), "abc git status -s");

  // 3. 方向键这类跟不上的键：前端照旧发 "-"，和 typed 同时到时上文清空。
  reset();
  surrounding("左右");
  set("nova_lm_typed", "5");
  set("nova_lm_surrounding", kDash);
  flush();
  expect("dash_wins_over_typed", last_context("surrounding"), "");
  // 普通应用：读到的光标前文字盖过 typed。
  reset();
  surrounding("左右");
  set("nova_lm_typed", "xyz");
  set("nova_lm_surrounding", "房东急着把手里那套旧房低价");
  flush();
  expect("surrounding_wins_over_typed", last_context("surrounding"), "房东急着把手里那套旧房低价");
  // 普通应用不受影响：没有 typed 时和以前一样。
  reset();
  set("nova_lm_surrounding", "房东急着把手里那套旧房低价");
  expect("normal_app_maifang", (keys("mlfh"), cand0()), "卖房");
  // nova_lm_reset 和 typed 同时到：先清再接。
  reset();
  surrounding("左右");
  set("nova_lm_reset", "1");
  set("nova_lm_typed", "5");
  flush();
  expect("reset_then_typed", last_context("typed"), "5");

  // 4. 上屏后紧跟退格（nova_pairs 报 nova_lm_undo）：终端里只删了一个字，上文跟着只删一个。
  reset();
  surrounding("我们");
  commits.clear();
  keys("nihk"); key(' ');
  expect("commit_nihao", commits, "你好");
  key(BS);  // 不在组字：nova_pairs 记下撤销，退格交给应用
  set("nova_lm_typed", "\b");
  flush();
  expect("undo_with_typed_kept", last_context("typed"), "我们你");
  // 对照：普通应用（没有 typed）照旧整段撤掉，之后前端读到的文字说了算。
  reset();
  surrounding("我们");
  keys("nihk"); key(' ');
  key(BS);
  flush();
  expect("undo_without_typed_reverted", last_context("undo"), "reverted\t我们");

  // 5. 标点暂存：直通「5」后「你好，」暂存，再「你好」空格一起上屏。
  reset((std::string(argv[4]) + "/").c_str(), "2");
  surrounding("我们");
  set("nova_lm_typed", "5");
  commits.clear();
  keys("nihk,");
  expect("pending_prefix", prop("nova_pending_prefix"), "你好，");
  keys("nihk"); key(' ');
  expect("pending_commit", commits, "你好，你好");
  expect("pending_context", last_context("commit"), "我们5你好，你好");
  set("nova_lm_typed", "\b");
  flush();
  expect("pending_bs", last_context("typed"), "我们5你好，你");

  api->destroy_session(sid);
  api->finalize();
  if (failures) { std::printf("FAILED %d\n", failures); return 1; }
  std::printf("ALL terminal context checks PASSED\n");
  return 0;
}
EOF
LR="${NOVA_LIBRIME_ROOT:-$ROOT}"
clang++ -std=c++17 -O1 "$TMP/t.cc" -I"$LR" -L"$FW" -lrime.1 -Wl,-rpath,"$FW" -o "$TMP/t"
nice -n 19 env OMP_NUM_THREADS="${THREADS:-2}" "$TMP/t" "$TMP/shared" "$TMP/user" "$TMP/log" "$TMP/keymap"
