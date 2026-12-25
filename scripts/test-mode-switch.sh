#!/bin/bash
# 繁体输出（钩子 API set_output + librime FormatText 转换）与市场插件 mode-switch（简繁转换与模式快捷键）实机门禁。
# 实机 librime + GPT-2，每种配置用全新的用户目录各跑一遍（学词互不干扰），最后统一对比：
#   1. 装插件、简繁关：逐键的编码区、候选（文字 + 注释）、词块树、上屏和不装插件逐字节一致；
#   2. 装插件、s2t / s2twp：逐键的编码区、候选、词块树仍和不装插件逐字节一致（内部始终是简体），
#      只有上屏 = OpenCC(不装插件的上屏)；辅助码输入（gvAX 等）也一样；
#   3. 学词：s2t 下选字上屏后，学词文件、个人记忆和不装插件、同样操作的结果一致（都是简体）；
#   4. 快捷键 Ctrl+. 切中英标点、Ctrl+Shift+F 切简繁；卸掉插件后 nova_output 被清掉、上屏回到简体；
#   5. RimeNovaOutputConvert（前端显示用）和上屏的转换结果一致。
# 不碰 ~/Library/NovaSquirrel 或系统输入法，使用独立临时目录并在退出时清理。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${NOVA_APP:-$ROOT/build-release/Build/Products/Release/Squirrel.app}"
FW="$APP/Contents/Frameworks"
SS="$APP/Contents/SharedSupport"
PLUGIN="${NOVA_MODE_SWITCH_DIR:-$ROOT/../nova-plugins/plugins/mode-switch}"

[ -d "$SS/build" ] || { echo "缺少构建产物：$SS/build，请先运行 scripts/build-nova.sh"; exit 1; }
[ -f "$PLUGIN/hook.lua" ] || { echo "缺少插件：$PLUGIN"; exit 1; }

TMP=$(mktemp -d -t nova-mode-switch)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/shared" "$TMP/log"
for item in "$SS"/*; do
  base="$(basename "$item")"
  if [ "$base" = "lua" ]; then ln -s "$ROOT/nova-schema/lua" "$TMP/shared/lua"; else ln -s "$item" "$TMP/shared/$base"; fi
done

cat > "$TMP/test.cc" << 'EOF'
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <sstream>
#include <string>
#include <thread>
#include <vector>
#include "librime/src/rime_api.h"
#include <opencc/Config.hpp>
#include <opencc/Converter.hpp>

// 每个序列逐键打，记下每一步的状态；最后按空格上屏，记下上屏文字。
static const char* SEQS[] = {
    "gvdhanmu", "tofa", "zluoyibmvegewfti", "vegefhan", "huliwh", "uiuofgdrxi",
    "gvAX", "gvdhMD", "gv`ax", nullptr};

static std::string esc(const std::string& s) {
  std::string o;
  for (char c : s) {
    if (c == '\n') o += "\\n"; else if (c == '\t') o += "\\t"; else if (c == '\\') o += "\\\\"; else o += c;
  }
  return o;
}
static std::string unesc(const std::string& s) {
  std::string o;
  for (size_t i = 0; i < s.size(); ++i) {
    if (s[i] == '\\' && i + 1 < s.size()) {
      char n = s[++i];
      o += n == 'n' ? '\n' : n == 't' ? '\t' : n;
    } else o += s[i];
  }
  return o;
}
static std::vector<std::string> split(const std::string& s, char d) {
  std::vector<std::string> v; std::string cur;
  for (char c : s) { if (c == d) { v.push_back(cur); cur.clear(); } else cur += c; }
  v.push_back(cur); return v;
}

struct Step { std::string preedit, cands, tree, commit; };  // cands: text\x1fcomment\x1e...

struct Eng {
  RimeApi* api; RimeSessionId sid; int gen = 2;
  void boot(const char* shared, const char* user, const char* log) {
    api = rime_get_api();
    RimeTraits t = {0}; RIME_STRUCT_INIT(RimeTraits, t);
    t.shared_data_dir = shared; t.user_data_dir = user; t.log_dir = log;
    t.distribution_code_name = "Squirrel"; t.distribution_name = "Nova"; t.distribution_version = "1.0.6.3";
    t.app_name = "rime.mode_switch";
    api->setup(&t); api->initialize(&t); api->join_maintenance_thread();
    sid = api->create_session(); api->select_schema(sid, "nova");
    api->process_key(sid, 'a', 0);
    for (int i = 0; i < 40; ++i) {
      char ready[8] = {0}; api->get_property(sid, "nova_lm_ready", ready, sizeof(ready));
      if (!std::strcmp(ready, "1")) break;
      std::this_thread::sleep_for(std::chrono::milliseconds(50));
      api->process_key(sid, 0xff08, 0); api->process_key(sid, 'a', 0);
    }
    api->clear_composition(sid);
  }
  void setup(const std::string& hooks) {
    api->clear_composition(sid);
    api->set_option(sid, "zrm", True); api->set_option(sid, "quanpin", False);
    api->set_property(sid, "nova_layout", "zrm");
    api->set_property(sid, "nova_hooks", hooks.c_str());
    api->set_property(sid, "nova_plugins_gen", std::to_string(gen++).c_str());
    api->set_property(sid, "nova_lm_reset", "1");
  }
  std::string prop(const char* k) { static char b[65536]; b[0] = 0; api->get_property(sid, k, b, sizeof(b)); return b; }
  Step snap() {
    Step s; RimeContext c = {0}; RIME_STRUCT_INIT(RimeContext, c); api->get_context(sid, &c);
    s.preedit = c.composition.preedit ? c.composition.preedit : "";
    for (int i = 0; i < c.menu.num_candidates; ++i) {
      s.cands += c.menu.candidates[i].text ? c.menu.candidates[i].text : "";
      s.cands += '\x1f'; s.cands += c.menu.candidates[i].comment ? c.menu.candidates[i].comment : ""; s.cands += '\x1e';
    }
    api->free_context(&c);
    s.tree = prop("nova_tree");
    return s;
  }
  std::string take_commit() {
    RimeCommit cm = {0}; RIME_STRUCT_INIT(RimeCommit, cm); std::string out;
    if (api->get_commit(sid, &cm)) { out = cm.text ? cm.text : ""; api->free_commit(&cm); }
    return out;
  }
};

// 模式 run：argv = run shared user log hooks out
static int run(int argc, char** argv) {
  Eng e; e.boot(argv[2], argv[3], argv[4]);
  std::string hooks = argv[5]; std::ofstream out(argv[6]);
  for (int i = 0; SEQS[i]; ++i) {
    e.setup(hooks);
    std::string seq = SEQS[i];
    for (char ch : seq) {
      e.api->process_key(e.sid, (unsigned char)ch, 0);
      Step s = e.snap();
      out << i << "\tkey\t" << esc(s.preedit) << "\t" << esc(s.cands) << "\t" << esc(s.tree) << "\n";
    }
    const std::string output = e.prop("nova_output");
    e.api->process_key(e.sid, ' ', 0);
    out << i << "\tcommit\t" << esc(e.take_commit()) << "\t" << output << "\n";
  }
  return 0;
}

static int failures = 0;
static void check(bool ok, const std::string& name, const std::string& detail = "") {
  if (ok) std::printf("PASS [%s]\n", name.c_str());
  else { std::fprintf(stderr, "FAIL [%s] %s\n", name.c_str(), detail.c_str()); ++failures; }
}

struct Dump { std::vector<std::vector<std::string>> rows; };
static Dump load(const char* p) {
  Dump d; std::ifstream f(p); std::string ln;
  while (std::getline(f, ln)) { auto v = split(ln, '\t'); for (auto& x : v) x = unesc(x); d.rows.push_back(v); }
  return d;
}

struct CC {
  opencc::ConverterPtr c;
  explicit CC(const std::string& path) { opencc::Config cfg; c = cfg.NewFromFile(path); }
  std::string operator()(const std::string& s) const { return s.empty() ? s : c->Convert(s); }
};

// 模式 compare：argv = compare opencc_dir off on_noop on_s2t on_s2twp
static int compare(int, char** argv) {
  std::string dir = argv[2];
  CC s2t(dir + "/s2t.json"), s2twp(dir + "/s2twp.json");
  Dump off = load(argv[3]), noop = load(argv[4]), t = load(argv[5]), twp = load(argv[6]);
  auto strip_output = [](Dump d) { for (auto& r : d.rows) if (r.size() > 3 && r[1] == "commit") r.resize(3); return d; };
  check(strip_output(off).rows == strip_output(noop).rows, "装插件简繁关：逐键逐字节一致（" + std::to_string(off.rows.size()) + " 步）");
  struct Arm { const char* name; Dump* d; CC* cc; const char* cfg; };
  for (Arm arm : {Arm{"s2t", &t, &s2t, "s2t.json"}, Arm{"s2twp", &twp, &s2twp, "s2twp.json"}}) {
    bool same_state = off.rows.size() == arm.d->rows.size(), commit_ok = same_state, output_ok = true;
    int commits = 0, changed = 0;
    for (size_t i = 0; same_state && i < off.rows.size(); ++i) {
      auto& a = off.rows[i]; auto& b = arm.d->rows[i];
      if (a[1] == "commit") {
        ++commits;
        std::string want = (*arm.cc)(a[2]);
        if (want != a[2]) ++changed;
        if (b[2] != want) { commit_ok = false; std::fprintf(stderr, "  %s 上屏 %s，应为 %s（原 %s）\n", arm.name, b[2].c_str(), want.c_str(), a[2].c_str()); }
        if (b.size() < 4 || b[3] != arm.cfg) { output_ok = false; std::fprintf(stderr, "  %s nova_output=%s\n", arm.name, b.size() > 3 ? b[3].c_str() : "?"); }
      } else if (a != b) {
        same_state = false;
        std::fprintf(stderr, "  %s 序列 %s 第 %zu 行内部状态不同：\n    off %s | %s\n    on  %s | %s\n", arm.name, a[0].c_str(), i,
                     a[3].substr(0, 120).c_str(), a[4].substr(0, 160).c_str(), b[3].substr(0, 120).c_str(), b[4].substr(0, 160).c_str());
      }
    }
    check(same_state, std::string(arm.name) + "：逐键编码区、候选、词块树和简体逐字节一致");
    check(commit_ok && output_ok, std::string(arm.name) + "：上屏 = OpenCC(简体上屏)（" + std::to_string(changed) + "/" + std::to_string(commits) + " 句有变化）");
  }
  return 0;
}

// 模式 learn：argv = learn shared user log hooks opencc_dir settings_file mode(off|s2t) out
// 同样的选字操作，把学词文件和个人记忆（去掉时间戳列）写到 out，脚本对比 off 与 s2t 两次的结果。
static int learn(int, char** argv) {
  Eng e; e.boot(argv[2], argv[3], argv[4]);
  std::string hooks = argv[5], dir = argv[6], settings = argv[7], mode = argv[8], user = argv[3];
  std::ofstream out(argv[9]);
  if (mode != "off") std::ofstream(settings) << "trad_mode\t" << mode << "\n";
  const char* picks[] = {"gvdh", "tofa", "huliwh", "uiuo", "vegefhan", nullptr};
  for (int r = 0; r < 2; ++r)
    for (int i = 0; picks[i]; ++i) {
      e.setup(hooks);
      for (const char* p = picks[i]; *p; ++p) e.api->process_key(e.sid, (unsigned char)*p, 0);
      e.api->process_key(e.sid, '2', 0);  // 选第 2 个候选（触发学词）
      e.api->process_key(e.sid, ' ', 0);
      out << "commit\t" << e.take_commit() << "\n";
    }
  e.api->sync_user_data();
  for (const char* f : {"nova_learned.txt", "nova_pairs.txt", "nova_learned_apps.txt", "nova_lm/personal_memory.tsv"}) {
    std::ifstream in(user + "/" + f); std::string ln;
    while (std::getline(in, ln)) {
      auto cols = split(ln, '\t');
      // nova_learned / pairs：编码、文字；个人记忆：文字。时间戳、分数这些列不比。
      std::string key = std::string(f) + "\t" + cols[0] + (cols.size() > 1 && std::string(f).find("personal") == std::string::npos ? "\t" + cols[1] : "");
      out << key << "\n";
    }
  }
  return 0;
}

// 模式 keys：argv = keys shared user log hooks opencc_dir
static int keys(int, char** argv) {
  Eng e; e.boot(argv[2], argv[3], argv[4]);
  std::string hooks = argv[5], dir = argv[6];
  CC s2t(dir + "/s2t.json");
  auto top = [&]() { auto c = split(e.snap().cands, '\x1e'); return c.empty() ? std::string() : split(c[0], '\x1f')[0]; };
  e.setup(hooks);
  Bool before = e.api->get_option(e.sid, "ascii_punct");
  e.api->process_key(e.sid, '.', 1 << 2);
  check(e.api->get_option(e.sid, "ascii_punct") != before, "Ctrl+. 切换中英标点");
  e.api->process_key(e.sid, '.', 1 << 2);
  check(e.api->get_option(e.sid, "ascii_punct") == before, "再按 Ctrl+. 切回");
  e.api->process_key(e.sid, 'F', (1 << 0) | (1 << 2));
  check(e.prop("nova_output") == "s2t.json", "Ctrl+Shift+F 切到繁体输出", "nova_output=" + e.prop("nova_output"));
  e.setup(hooks);
  for (const char* p = "tofa"; *p; ++p) e.api->process_key(e.sid, (unsigned char)*p, 0);
  std::string simp = top();
  e.api->process_key(e.sid, ' ', 0);
  std::string committed = e.take_commit();
  check(committed == s2t(simp) && committed != simp, "繁体输出时上屏是繁体、候选仍是简体", simp + " -> " + committed);
  char* view = RimeNovaOutputConvert(e.prop("nova_output").c_str(), simp.c_str());
  check(view && committed == view, "RimeNovaOutputConvert 与上屏一致", view ? view : "(null)");
  RimeNovaOutputFree(view);
  e.api->process_key(e.sid, 'F', (1 << 0) | (1 << 2));
  check(e.prop("nova_output").empty(), "再按 Ctrl+Shift+F 回到简体输出");
  // 卸掉插件：nova_output 被清掉
  e.api->process_key(e.sid, 'F', (1 << 0) | (1 << 2));
  e.setup("");
  for (const char* p = "tofa"; *p; ++p) e.api->process_key(e.sid, (unsigned char)*p, 0);
  e.api->process_key(e.sid, ' ', 0);
  std::string after = e.take_commit();
  check(e.prop("nova_output").empty() && after == simp, "卸掉插件后清掉 nova_output、上屏回到简体", after);
  return 0;
}

int main(int argc, char** argv) {
  if (argc < 2) return 2;
  std::string m = argv[1];
  if (m == "run") return run(argc, argv);
  if (m == "learn") return learn(argc, argv);
  if (m == "keys") { keys(argc, argv); return failures ? 1 : 0; }
  if (m == "compare") { compare(argc, argv); return failures ? 1 : 0; }
  return 2;
}
EOF

clang++ -std=c++17 -O2 "$TMP/test.cc" -I"$ROOT" -I"$ROOT/librime/include" \
  -L"$FW" -lrime.1 -Wl,-rpath,"$FW" -o "$TMP/t"

HOOK="$PLUGIN/"
fresh() { rm -rf "$TMP/u"; mkdir -p "$TMP/u/nova_lm" "$TMP/u/plugin_settings"; }
cd "$APP/Contents/MacOS"
fresh; "$TMP/t" run "$TMP/shared" "$TMP/u" "$TMP/log" "" "$TMP/off.tsv"
fresh; "$TMP/t" run "$TMP/shared" "$TMP/u" "$TMP/log" "$HOOK" "$TMP/noop.tsv"
fresh; printf 'trad_mode\ts2t\n' > "$TMP/u/plugin_settings/mode-switch.tsv"
"$TMP/t" run "$TMP/shared" "$TMP/u" "$TMP/log" "$HOOK" "$TMP/s2t.tsv"
fresh; printf 'trad_mode\ts2twp\n' > "$TMP/u/plugin_settings/mode-switch.tsv"
"$TMP/t" run "$TMP/shared" "$TMP/u" "$TMP/log" "$HOOK" "$TMP/s2twp.tsv"
rc=0
"$TMP/t" compare "$SS/opencc" "$TMP/off.tsv" "$TMP/noop.tsv" "$TMP/s2t.tsv" "$TMP/s2twp.tsv" || rc=1
fresh; "$TMP/t" learn "$TMP/shared" "$TMP/u" "$TMP/log" "" "$SS/opencc" "$TMP/u/plugin_settings/mode-switch.tsv" off "$TMP/learn-off.txt"
fresh; "$TMP/t" learn "$TMP/shared" "$TMP/u" "$TMP/log" "$HOOK" "$SS/opencc" "$TMP/u/plugin_settings/mode-switch.tsv" s2t "$TMP/learn-s2t.txt"
grep -v '^commit' "$TMP/learn-off.txt" | sort > "$TMP/lo"; grep -v '^commit' "$TMP/learn-s2t.txt" | sort > "$TMP/ls"
echo "  学词记录：不装插件 $(wc -l < "$TMP/lo") 行，s2t $(wc -l < "$TMP/ls") 行"
if cmp -s "$TMP/lo" "$TMP/ls" && [ -s "$TMP/lo" ]; then echo "PASS [s2t 下学词、个人记忆和简体输出时一致]"; else echo "FAIL [s2t 下学词、个人记忆和简体输出时一致]"; diff "$TMP/lo" "$TMP/ls" | head -10; rc=1; fi
fresh; "$TMP/t" keys "$TMP/shared" "$TMP/u" "$TMP/log" "$HOOK" "$SS/opencc" || rc=1
grep -h 'nova_hooks: disabled' "$TMP/log"/* 2>/dev/null | head -3 && rc=1 || true
[ $rc -eq 0 ] && echo "ALL mode-switch checks PASSED" || { echo "mode-switch checks FAILED"; exit 1; }
