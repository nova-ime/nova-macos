#!/bin/bash
# 学词的实机回放门禁（librime + GPT-2 + 工作区的 Lua），阶段 4a：学到的词记在 nova_learned、由 nova_sentences 注入，
# librime 的用户词库关掉。每个情景一个新的用户目录、一个进程（「重启」是同一个用户目录再起一个进程），按真实按键回放：
#   A. ] 并出来的新词（切词器）：改一次 → 单独打、放进别的句子里都直接出；重启后还在；
#   B. 逐字选出来的新词（刘荣）：同上；原首选（六榕）不是常用词，学到的排第 1 位；换回去一次就退到后面，再选回来又排第 1 位；
#      删词（Shift+Delete，没装键位插件时 Ctrl+K 也一样）后恢复原样；
#   C. 撞常用词（偏好分）：收到词频 1823（log10 ≈ 3.26），守道不在词表；选 1～3 次首选仍是「收到」、守道第 2 位，
#      选满 4 次（0 + 4 > 3.26）守道升第 1 位；
#   D. 辅助码筛学到的词：李克（like）学到后，liMke（李的辅助码对得上）出、liLke / likeD 对不上不出；
#   E. 上屏后紧跟退格作废：学到的词撤掉、候选回到原样；隔了别的键不作废；
#   Q. 全拼整音和拆音共用拆音词的学习记录；连打时只放备选，不抢整音的首选。
#   F. 关掉用户词库：用户目录里不生成 nova.userdb、编好的 schema 里 enable_user_dict 是 false；自定义短语（nova_phrases.txt）
#      照常排第 1 位；词库插件的词照常出；同一串编码空格上屏 5 次，候选前几项逐字相同、什么都不学。
#   S. 换掉学过的词：学到过的「立刻」是常用词，换成「李克」上屏：李克一次就学到，立刻标成被退回（1.0.6 起常用词不再例外）；
#      立刻词频高，李克只选 1 次分不够，再打仍是立刻第 1 位、李克第 2 位；
#      不是常用词的（B 里换回「六榕」）一次就学到新词。
# 下面几个只在 GPT-2 的个人记忆和复制加分开着时跑（NOVA_REPLAY_LM_MEMORY=1），看 nova_lm/personal_memory.tsv：
#   G. 错的不再回来：lqrsuo 解码出词表外的「刘融说」、原样空格上屏；之后（新的上文、重启）跟+lqrs+说 仍是「跟刘蓉说」，
#      记忆里没有刘融（旧插件会记下刘融、把它顶成「跟刘融说」）；
#   H. 选过的照旧记：树里逐字选的刘荣（标记 1）、学到的词块（w）、整段选的备选星雨、辅助码选的刘融（x）记进去，后文再打出得来；
#      词表内的词（归档、按钮）空格上屏照旧记；
#   K、P. 删词：记忆里有刘荣，Shift+Delete 删掉后记忆里没有了，句子里不再出；同一段上文里删掉的词不再有复制加分；
#   R、R2. 换掉（退回）：记忆里有刘荣，换回六榕上屏后记忆里没有刘荣（整段换备选、句子里换各一个）；
#   H2. 按 App 记：nova_learned_apps.txt、nova_lm/personal_memory_apps.tsv 另记一份，全局的照旧；
#   L. 不学词的地方（nova_learn_off=1）：什么都不记；
#   U. 上屏后紧跟退格：记忆回到上屏前（预先放好的条目原样、这次加的撤掉），上文去掉这次上屏的字（候选和上屏前一样）；
#      隔了别的键不撤；P2：前端随后同步的上文为准，这次上屏记下的「用户选过」撤掉。
# 编码和期望都先用引擎实际跑过（自然码双拼）。
#
# 用的是 build-release 里编好的 librime、GPT-2 模型和共享数据（词库、编好的 schema），Lua 是工作区的 nova-schema/lua。
# 共享目录里编好的 nova.schema.yaml 是上次 build-nova.sh 的产物，还开着用户词库：这里在用户目录写 nova.custom.yaml
# 打补丁（translator/enable_user_dict: false）并部署一次 schema，等于工作区 nova.schema.yaml 的改动。
# 要进安装包还得重新跑 build-nova.sh。
# GPT-2 的个人记忆和上文复制偏置（nova_lm/personal_memory、nova_lm/copy_bias：它们把上屏过的词记在
# nova_lm/personal_memory.tsv 里）会掺进学词的结果。默认两种设置各跑一遍：NOVA_REPLAY_LM_MEMORY=0 在同一个补丁里关掉它们
# （只看学词本身；环境变量 NOVA_PERSONAL_MEMORY 只在 nova_lm 的调试模式下读，这里靠不住），NOVA_REPLAY_LM_MEMORY=1
# 照用户的默认设置开着，另外跑 G、H、K、P、P2、R、R2、U。设了 NOVA_REPLAY_LM_MEMORY 时只跑那一种。
# NOVA_REPLAY_LUA=<目录> 换一份 Lua（植入错误、确认门禁抓得到时用）。
# 不碰 ~/Library/NovaSquirrel、~/Library/Rime 或系统输入法，使用独立临时目录并在退出时清理。
set -euo pipefail
if [ -z "${NOVA_REPLAY_LM_MEMORY:-}" ]; then
  rc=0
  for mode in 0 1; do
    echo "== NOVA_REPLAY_LM_MEMORY=$mode"
    NOVA_REPLAY_LM_MEMORY=$mode bash "$0" || rc=1
  done
  if [ "$rc" = 0 ]; then echo "ALL learning replay checks PASSED (NOVA_REPLAY_LM_MEMORY=0 and 1)"
  else echo "SOME learning replay checks FAILED (NOVA_REPLAY_LM_MEMORY=0 or 1)"; fi
  exit $rc
fi
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build-release/Build/Products/Release/Squirrel.app"
FW="$APP/Contents/Frameworks"
SS="$APP/Contents/SharedSupport"
LUA_DIR="${NOVA_REPLAY_LUA:-$ROOT/nova-schema/lua}"

[ -d "$SS/build" ] || { echo "缺少构建产物：$SS/build，请先运行 scripts/build-nova.sh"; exit 1; }
[ -f "$FW/librime.1.dylib" ] || { echo "缺少 $FW/librime.1.dylib"; exit 1; }
[ -d "$LUA_DIR" ] || { echo "缺少 Lua 目录：$LUA_DIR"; exit 1; }

PATCH=$'patch:\n  translator/enable_user_dict: false\n'
if [ "${NOVA_REPLAY_LM_MEMORY:-0}" != "1" ]; then
  PATCH+=$'  nova_lm/personal_memory: false\n  nova_lm/copy_bias: false\n'
fi

TMP=$(mktemp -d -t nova-learning-replay)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/shared" "$TMP/log"
for item in "$SS"/*; do
  base="$(basename "$item")"
  if [ "$base" = "lua" ]; then
    ln -s "$LUA_DIR" "$TMP/shared/lua"
  else
    ln -s "$item" "$TMP/shared/$base"
  fi
done

cat > "$TMP/replay.cc" << 'EOF'
// 学词回放：从 stdin 读命令，一行一条，照做并检查。参数里的 \t 是制表符。
#include <sys/stat.h>
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <map>
#include <regex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>
#include "librime/src/rime_api.h"

static RimeApi* api;
static RimeSessionId sid;
static int failures = 0, passes = 0;
static std::string user_dir, last_commit, case_name;
static std::map<std::string, std::string> snaps;

static std::vector<std::string> split(const std::string& s, char sep) {
  std::vector<std::string> out;
  std::string cur;
  for (char c : s) {
    if (c == sep) { out.push_back(cur); cur.clear(); } else cur += c;
  }
  out.push_back(cur);
  return out;
}

static std::string unescape(const std::string& s) {
  std::string out;
  for (size_t i = 0; i < s.size(); i++) {
    if (s[i] == '\\' && i + 1 < s.size() && s[i + 1] == 't') { out += '\t'; i++; }
    else out += s[i];
  }
  return out;
}

static std::string prop(const char* name) {
  static char buf[65536];
  buf[0] = 0;
  api->get_property(sid, name, buf, sizeof(buf));
  return buf;
}

static std::vector<std::string> cands() {
  std::vector<std::string> out;
  RimeContext ctx = {0};
  RIME_STRUCT_INIT(RimeContext, ctx);
  if (api->get_context(sid, &ctx)) {
    for (int i = 0; i < ctx.menu.num_candidates; ++i)
      out.push_back(ctx.menu.candidates[i].text ? ctx.menu.candidates[i].text : "");
    api->free_context(&ctx);
  }
  return out;
}

static std::string take_commit() {
  RimeCommit cm = {0};
  RIME_STRUCT_INIT(RimeCommit, cm);
  std::string text;
  if (api->get_commit(sid, &cm)) {
    text = cm.text ? cm.text : "";
    api->free_commit(&cm);
  }
  return text;
}

// 树：每块 { 标记, 文字, 备选... }
static std::vector<std::vector<std::string>> tree() {
  std::vector<std::vector<std::string>> blocks;
  std::string t = prop("nova_tree");
  if (t.empty() || t == "\n") return blocks;
  for (auto& line : split(t, '\n')) {
    if (line.empty()) continue;
    auto f = split(line, '\t');
    if (f.size() < 5) continue;
    std::vector<std::string> b;
    b.push_back(f[0]);
    for (size_t k = 4; k < f.size(); k++) b.push_back(split(f[k], '\x1f')[0]);
    blocks.push_back(b);
  }
  return blocks;
}

static std::string tree_text() {
  std::string s;
  for (auto& b : tree()) {
    s += "[" + b[0] + " " + b[1];
    for (size_t k = 2; k < b.size(); k++) s += (k == 2 ? " |" : ",") + b[k];
    s += "]";
  }
  return s;
}

static std::string top_text() {
  std::string s;
  for (auto& b : tree()) s += b[1];
  return s;
}

static std::string cand_list(size_t limit = 8) {
  std::string s;
  auto c = cands();
  for (size_t i = 0; i < c.size() && i < limit; i++) s += (i ? "," : "") + c[i];
  return s;
}

static std::string state() { return "cands=" + cand_list() + " tree=" + tree_text(); }

static void press(int code, int mask = 0) {
  api->process_key(sid, code, mask);
  std::string c = take_commit();
  if (!c.empty()) last_commit += c;
}

static void keys(const std::string& seq) {
  for (size_t i = 0; i < seq.size(); i++) {
    if (seq[i] == '{') {
      size_t j = seq.find('}', i);
      std::string name = seq.substr(i + 1, j - i - 1);
      i = j;
      if (name == "space") press(0x20);
      else if (name == "bs") press(0xff08);
      else if (name == "tab") press(0xff09);
      else if (name == "down") press(0xff54);
      else if (name == "esc") press(0xff1b);
      else if (name == "home") press(0xff50);
      else if (name == "end") press(0xff57);
      else if (name == "sdel") press(0xffff, 1);
      else if (name == "ctrlk") press(0x6b, 4);
      else { std::fprintf(stderr, "unknown key %s\n", name.c_str()); std::exit(2); }
    } else {
      press((unsigned char)seq[i]);
    }
  }
}

static void check(const std::string& name, bool ok, const std::string& detail) {
  if (ok) passes++; else failures++;
  std::printf("%s [%s/%s]: %s\n", ok ? "PASS" : "FAIL", case_name.c_str(), name.c_str(), detail.c_str());
  std::fflush(stdout);
}

static bool read_file(const std::string& name, std::string* data) {
  std::ifstream f(user_dir + "/" + name);
  if (!f) return false;
  std::stringstream ss;
  ss << f.rdbuf();
  *data = ss.str();
  return true;
}

// 文件里不以 # 开头的非空行，排好序连起来（个人记忆的条目没有固定先后）；文件不在时是空的。
static std::string sorted_lines(const std::string& name) {
  std::string data;
  if (!read_file(name, &data)) return "";
  std::vector<std::string> lines;
  for (auto& l : split(data, '\n')) if (!l.empty() && l[0] != '#') lines.push_back(l);
  std::sort(lines.begin(), lines.end());
  std::string out;
  for (auto& l : lines) out += l + "|";
  return out;
}

static bool has_text(const std::string& text) {
  auto c = cands();
  for (size_t i = 0; i < c.size() && i < 10; i++) if (c[i] == text) return true;
  for (auto& b : tree())
    for (size_t k = 1; k < b.size(); k++) if (b[k] == text) return true;
  return false;
}

int main(int argc, char** argv) {
  if (argc < 5) return 2;
  user_dir = argv[2];
  case_name = argv[4];
  api = rime_get_api();
  RimeTraits traits = {0};
  RIME_STRUCT_INIT(RimeTraits, traits);
  traits.shared_data_dir = argv[1];
  traits.user_data_dir = argv[2];
  traits.log_dir = argv[3];
  traits.distribution_code_name = "Squirrel";
  traits.distribution_name = "Nova";
  traits.distribution_version = "1.0.6";
  traits.app_name = "rime.learning";
  api->setup(&traits);
  api->deployer_initialize(&traits);
  api->initialize(&traits);
  // 用户目录的 nova.custom.yaml 只在部署时生效：只编 schema，词库用共享目录里编好的。
  api->deploy_config_file("nova.schema.yaml", "schema/version");
  api->join_maintenance_thread();
  sid = api->create_session();
  api->select_schema(sid, "nova");
  api->set_option(sid, "zrm", True);
  api->set_property(sid, "nova_layout", "zrm");
  api->process_key(sid, 'a', 0);
  for (int i = 0; i < 80; ++i) {
    if (prop("nova_lm_ready") == "1") break;
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
    api->process_key(sid, 0xff08, 0);
    api->process_key(sid, 'a', 0);
  }
  check("lm_ready", prop("nova_lm_ready") == "1", "nova_lm_ready=" + prop("nova_lm_ready"));
  api->clear_composition(sid);
  take_commit();

  std::string line;
  while (std::getline(std::cin, line)) {
    if (line.empty() || line[0] == '#') continue;
    size_t sp = line.find(' ');
    std::string cmd = line.substr(0, sp), arg = sp == std::string::npos ? "" : line.substr(sp + 1);
    auto p = split(arg, ' ');
    if (cmd == "reset") {  // 清空输入和 GPT-2 的上文
      api->clear_composition(sid);
      api->set_property(sid, "nova_lm_reset", "1");
      take_commit();
      last_commit.clear();
    } else if (cmd == "quanpin") {
      api->set_option(sid, "zrm", False);
      api->set_option(sid, "quanpin", True);
      api->set_property(sid, "nova_layout", "quanpin");
    } else if (cmd == "capture") {
      api->set_property(sid, "nova_hooks", getenv("NOVA_NAV_PREVIEW_DIR"));
      api->set_property(sid, "nova_plugins_gen", "preview");
    } else if (cmd == "mask") {
      auto keys = prop("nova_key_capture");
      check(p[0], keys == (p.size() > 1 ? p[1] : ""), "mask=" + keys);
    } else if (cmd == "navigation") {
      api->set_property(sid, "nova_hooks", getenv("NOVA_NAV_FIXTURE"));
      api->set_property(sid, "nova_plugins_gen", "navigation");
    } else if (cmd == "jump") {
      press(p[1][0], p[0] == "before" || p[0] == "ctrl" ? 4 : p[0] == "after" ? 8 : 5);
      auto caret = prop("nova_qp_caret");
      check(p[2], caret == p[3] && (prop("nova_jump_before").empty() == (p[0] != "before")),
            "caret=" + caret + " " + state());
    } else if (cmd == "graph") {
      api->set_property(sid, "nova_hooks", getenv("NOVA_GRAPH_FIXTURE"));
      api->set_property(sid, "nova_plugins_gen", "graph");
    } else if (cmd == "boundaries") {  // boundaries <名字> <分隔音节> <引擎输入>
      const char* input = api->get_input(sid);
      std::string compact = input ? input : "";
      auto marked = prop("nova_qp_syllables");
      check(p[0], marked == p[1] && compact == p[2], marked + " / " + compact);
    } else if (cmd == "keys") {
      keys(arg);
    } else if (cmd == "show") {
      std::printf("SHOW [%s/%s] top=%s %s commit=%s\n", case_name.c_str(), arg.c_str(), top_text().c_str(),
                  state().c_str(), last_commit.c_str());
    } else if (cmd == "commit") {  // commit <名字> <期望上屏>：上一次 reset 以来上屏的文字
      check(p[0], last_commit == p[1], "commit=" + last_commit);
      last_commit.clear();
    } else if (cmd == "top") {  // top <名字> <期望首选>：候选 0，树上的字连起来也是它
      auto c = cands();
      std::string c0 = c.empty() ? "" : c[0];
      check(p[0], c0 == p[1] && (top_text().empty() || top_text() == p[1]), state());
    } else if (cmd == "top_not") {  // top_not <名字> <文字>：候选 0 不是它
      auto c = cands();
      check(p[0], !c.empty() && c[0] != p[1], state());
    } else if (cmd == "first") {  // first <名字> <期望候选 0>（不看树）
      auto c = cands();
      check(p[0], !c.empty() && c[0] == p[1], state());
    } else if (cmd == "second") {  // second <名字> <期望第 2 位>：候选 1，和树第一块的第一个备选
      auto c = cands();
      auto t = tree();
      std::string c1 = c.size() > 1 ? c[1] : "", a1 = !t.empty() && t[0].size() > 2 ? t[0][2] : "";
      check(p[0], c1 == p[1] && a1 == p[1], state());
    } else if (cmd == "has") {  // has <名字> <文字>：在候选前 10 个或树上（块的字、备选）
      check(p[0], has_text(p[1]), state());
    } else if (cmd == "lacks") {
      check(p[0], !has_text(p[1]), state());
    } else if (cmd == "snap") {  // snap <槽>：记下候选和树
      snaps[p[0]] = state();
    } else if (cmd == "same") {  // same <名字> <槽>：候选和树和记下的一样
      check(p[0], snaps.count(p[1]) && snaps[p[1]] == state(), "now " + state() + " / then " + snaps[p[1]]);
    } else if (cmd == "file_has") {  // file_has <名字> <文件> <子串>
      std::string data;
      bool ok = read_file(p[1], &data);
      check(p[0], ok && data.find(unescape(p[2])) != std::string::npos, p[1] + "=" + (ok ? data : "(missing)"));
    } else if (cmd == "file_lacks") {
      std::string data;
      bool ok = read_file(p[1], &data);
      check(p[0], ok && data.find(unescape(p[2])) == std::string::npos, p[1] + "=" + (ok ? data : "(missing)"));
    } else if (cmd == "line_match") {  // line_match <名字> <文件> <正则>：有一行整行对得上
      std::string data;
      bool ok = read_file(p[1], &data), found = false;
      std::regex re(unescape(p[2]));
      if (ok) for (auto& l : split(data, '\n')) if (std::regex_match(l, re)) found = true;
      check(p[0], found, p[1] + "=" + (ok ? data : "(missing)"));
    } else if (cmd == "file_empty") {  // file_empty <名字> <文件>：在、是空的
      std::string data;
      bool ok = read_file(p[1], &data);
      check(p[0], ok && data.empty(), p[1] + "=" + (ok ? "[" + data + "]" : "(missing)"));
    } else if (cmd == "file_snap") {  // file_snap <槽> <文件>：记下文件的条目（sorted_lines）
      snaps["file:" + p[0]] = sorted_lines(p[1]);
    } else if (cmd == "file_same") {  // file_same <名字> <槽> <文件>：条目和记下的一样
      std::string now = sorted_lines(p[2]);
      check(p[0], snaps.count("file:" + p[1]) && snaps["file:" + p[1]] == now,
            p[2] + " now [" + now + "] / then [" + snaps["file:" + p[1]] + "]");
    } else if (cmd == "path_missing") {  // path_missing <名字> <用户目录下的路径>
      struct stat st;
      bool missing = stat((user_dir + "/" + p[1]).c_str(), &st) != 0;
      check(p[0], missing, p[1] + (missing ? " missing" : " exists"));
    } else if (cmd == "set") {
      api->set_property(sid, p[0].c_str(), p.size() > 1 ? p[1].c_str() : "");
    } else {
      std::fprintf(stderr, "unknown command %s\n", cmd.c_str());
      return 2;
    }
  }
  api->destroy_session(sid);
  api->finalize();
  std::printf("DONE [%s] pass=%d fail=%d\n", case_name.c_str(), passes, failures);
  return failures > 0 ? 1 : 0;
}
EOF

clang++ -std=c++17 -O2 "$TMP/replay.cc" \
  -I"$ROOT" \
  -L"$FW" -lrime.1 -Wl,-rpath,"$FW" \
  -o "$TMP/replay"

FAILED=0
# run_case <情景名> <用户目录>：命令从 stdin 读。用户目录不在就建一个新的（关掉用户词库的补丁、GPT-2 的调试日志）。
run_case() {
  local name="$1" user="$2"
  if [ ! -d "$user" ]; then
    mkdir -p "$user/nova_lm"
    touch "$user/nova_lm/debug.on"
    printf '%s' "$PATCH" > "$user/nova.custom.yaml"
  fi
  local out
  if out=$(cd "$APP/Contents/MacOS" && "$TMP/replay" "$TMP/shared" "$user" "$TMP/log" "$name" 2>/dev/null); then
    :
  else
    FAILED=1
  fi
  printf '%s\n' "$out" | grep -E '^(PASS|FAIL|SHOW|DONE)' || true
  printf '%s\n' "$out" | grep -q '^DONE ' || { echo "FAIL [$name]: 回放进程没跑完"; FAILED=1; }
}

# 同一份共享导航桥，不依赖任一宿主的系统拦键。只向已在组字的引擎投递按键。
export NOVA_NAV_FIXTURE="$TMP/nav-probe/"
mkdir -p "$NOVA_NAV_FIXTURE"
cat > "$NOVA_NAV_FIXTURE/manifest.yaml" <<'EOF'
id: nav-probe
name: Navigation
type: hook
version: 1.0.0
author: Test
license: MIT
capabilities: navigation
files:
  hook.lua: 0000000000000000000000000000000000000000000000000000000000000000
EOF
cat > "$NOVA_NAV_FIXTURE/hook.lua" <<'EOF'
return { on_key = function(key, ctx)
    local mask = key.modifier
    if mask ~= 4 and mask ~= 8 and mask ~= 5 then return end
    local state = nova.navigation(ctx)
    if not state then return end
    local letter = string.char(key.keycode)
    if mask == 5 then
        local pos = state.raw:lower():find(letter, 1, true)
        return pos and nova.move_cursor(ctx, pos, false)
    end
    for _, part in ipairs(state.segments) do
        if state.raw:sub(part.from+1, part.from+1):lower() == letter then
            return nova.move_cursor(ctx, mask == 4 and part.from or part.to, mask == 4)
        end
    end
end }
EOF
run_case Q-navigation "$TMP/user-nav" << 'EOF'
reset
quanpin
navigation
keys nihao
jump before h before 2:2
jump after h after 5:4
jump any a inside 4:3
reset
keys mi'an
jump before a separated 3:2
reset
keys mian{tab}{down}{down}{down}
jump before a split 2:1
boundaries no_rewrite mm mm
keys {space}
commit selected 谜案
file_has reading nova_learned.txt mian\t谜案\t
EOF

# 可选离线预览：先对照审核的整包摘要，再在临时目录校验和加载同一份包。
if [ -n "${NOVA_NAV_PREVIEW:-}" ]; then
  export NOVA_NAV_PREVIEW_DIR="$TMP/letter-navigation/"
  python3 -I -B "$ROOT/scripts/check-capture-archive.py" "$TMP"
  python3 -I -B "$ROOT/scripts/novaplugin.py" check "$NOVA_NAV_PREVIEW_DIR"
  run_case capture "$TMP/user-nav-default" << 'EOF'
reset
quanpin
capture
keys nihao
mask ctrl :4h:4n:
jump before h ctrl_before 2:2
reset
keys mian
mask single :4m:
keys {tab}{down}{down}{down}
mask split :4a:4m:
jump before a chosen 2:1
keys {space}
commit confirm 谜案
mask cleared
reset
keys niREhao
mask uppercase
reset
keys ni`rehao
mask grave
reset
keys nihaoni
jump before n first 0:0
jump before n second 5:4
jump before n wraps 0:0
reset
set nova_learn_off 1
keys nihao
mask private
reset
set nova_learn_off 0
keys nihao
mask resumed :4h:4n:
set nova_hooks
set nova_plugins_gen disabled
keys a
mask disabled
EOF
  printf 'modifier\talt\nmode\tafter\n' > "$TMP/user-nav-default/nova_psettings_letter-navigation.tsv"
  run_case capture-alt "$TMP/user-nav-default" << 'EOF'
reset
quanpin
capture
keys nihao
mask alt :8h:8n:
jump after h alt_after 5:4
EOF
  printf 'mode\tany\n' > "$TMP/user-nav-default/nova_psettings_letter-navigation.tsv"
  run_case capture-any "$TMP/user-nav-default" << 'EOF'
reset
quanpin
capture
keys nihao
jump ctrl a any_letter 4:3
EOF
fi

export NOVA_GRAPH_FIXTURE="$TMP/qp-graph/"
mkdir -p "$NOVA_GRAPH_FIXTURE"
cat > "$NOVA_GRAPH_FIXTURE/manifest.yaml" <<'EOF'
id: qp-graph
name: Graph
type: hook
version: 1.0.0
author: Test
license: MIT
files:
  hook.lua: 0000000000000000000000000000000000000000000000000000000000000000
EOF
{
  echo 'local graph = (function()'
  cat "$LUA_DIR/nova_qp_graph.lua"
  echo 'end)()'
  echo 'local codes = {'
  awk -F '\t' '$1=="s" { print "[\"" $2 "\"]=\"" $3 "\"," }' "$ROOT/nova-schema/nova_quanpin.txt"
  echo '}'
  cat "$ROOT/scripts/fixtures/qp-graph/hook.lua"
} > "$NOVA_GRAPH_FIXTURE/hook.lua"
run_case Q-graph "$TMP/user-graph" << 'EOF'
reset
quanpin
keys nire'hao
top baseline 你热好
lacks off 你好
reset
keys niREhao
snap upper
reset
keys ni`rehao
snap grave
reset
keys nihao
snap plain
reset
keys xianshi
snap normal_split
reset
graph
keys nihao
same no_noise plain
reset
keys xianshi
same split_safe normal_split
reset
keys niREhao
same upper_safe upper
reset
keys ni`rehao
same grave_safe grave
reset
keys nire'hao
top keep_top 你热好
boundaries unchanged ni're'hk nirehk
has lower 你好
reset
keys nirehao{bs}o
top keep_bare 你热好
has bare 你好
keys 1
commit choose 你好
file_has learned nova_learned.txt nihk\t你好\t
file_lacks wrong nova_learned.txt nirehk\t
reset
keys ni're'hao
lacks forced 你好
EOF
run_case Q-graph-restart "$TMP/user-graph" << 'EOF'
reset
quanpin
keys nihao
has standard 你好
file_has retained nova_learned.txt nihk\t你好\t
EOF
run_case Q-graph-undo "$TMP/user-graph-undo" << 'EOF'
reset
quanpin
graph
file_snap empty nova_learned.txt
keys nirehao{tab}7
commit focus 你好
file_has focus_reading nova_learned.txt nihk\t你好\t
keys {bs}
file_same undo empty nova_learned.txt
EOF
run_case Q-resegment "$TMP/user-resegment" << 'EOF'
reset
quanpin
keys fangan
top original 方案
keys 1
commit changed 反感
file_has normalized nova_learned.txt fjgj\t反感\t
file_lacks wrong_code nova_learned.txt fhan\t反感\t
reset
keys fangan
top retained 方案
second recalled 反感
reset
keys fang'an
lacks forced 反感
EOF
run_case Q-graph-private "$TMP/user-graph-private" << 'EOF'
reset
quanpin
graph
set nova_learn_off 1
file_snap empty nova_learned.txt
keys nire'hao1
commit private 你好
file_same no_learning empty nova_learned.txt
EOF

# Q. 数字键按面板实际编号选。mi'an 的「米安」和辅助码选出的「糜按」都不在 mian 原来的两条拆音备选里。
run_case Q "$TMP/user-q" << 'EOF'
reset
quanpin
keys niREhao
boundaries upper nire'hk niREhk
snap upper
reset
keys ni`rehao
boundaries lower nire'hk niREhk
same same_aux upper
reset
keys ni`r'hao
boundaries one_aux nir'hk niRhk
reset
keys ni're'hao
boundaries three ni're'hk nirehk
reset
keys mi'an
boundaries two mi'an mian
reset
keys mian
boundaries one mm mm
top intact 面
has split 谜案
keys 4
commit picked 迷案
line_match split_code nova_learned.txt ^mian\t迷案\t[0-9]+\t0$
reset
keys mian
top same_top 面
second recalled 迷案
keys 1
commit picked_again 迷案
line_match twice nova_learned.txt ^mian\t迷案\t[0-9]+\t0\t2$
reset
keys bian{tab}3
commit focus_pick 彼岸
file_has focus_code nova_learned.txt bian\t彼岸\t
reset
keys guai3
commit gu_ai 骨癌
file_has gu_ai_code nova_learned.txt guai\t骨癌\t
reset
keys xianshi3
commit xi_an_shi 西安市
file_has multi_code nova_learned.txt xianui\t西安市\t
EOF
run_case Q-restart "$TMP/user-q" << 'EOF'
reset
quanpin
keys mian
top restart_top 面
second restart_alt 迷案
reset
keys mi'an
has separated 迷案
reset
keys bian
top bian_top 变
second bi_an 彼岸
reset
keys guai
top guai_top 怪
second gu_ai 骨癌
reset
keys xianshi
second xi_an_shi 西安市
EOF
run_case Q-manual "$TMP/user-q-manual" << 'EOF'
reset
quanpin
file_snap empty nova_learned.txt
keys mian{space}
commit default 面
file_same default_not_learned empty nova_learned.txt
reset
keys mi'an1
commit separator 米安
reset
keys mian
top after_separator 面
second from_separator 米安
reset
keys mi`m'an{space}
commit aux 糜按
reset
keys mian
top after_aux 面
second from_aux 糜按
reset
keys mianM
lacks aux_filter 糜按
lacks aux_filter_2 米安
EOF
run_case Q-undo "$TMP/user-q-undo" << 'EOF'
reset
quanpin
file_snap empty nova_learned.txt
keys mian4{bs}
file_same undone empty nova_learned.txt
reset
set nova_learn_off 1
keys mian4
commit off_commit 迷案
file_same off empty nova_learned.txt
EOF
run_case Q-cycle "$TMP/user-q-cycle" << 'EOF'
reset
quanpin
keys mian{tab}{down}{down}{down}{space}
commit highlighted 谜案
line_match cycle_code nova_learned.txt ^mian\t谜案\t[0-9]+\t0$
reset
keys mian
top cycle_top 面
second cycle_recall 谜案
EOF

# A. ] 并出来的新词。切｜瓷器：Tab 两次把焦点放到「瓷器」，按 [ 拆成「瓷」「器」、选「词」（3），
#    焦点挪到最后一块（仍是模型选的「器」），回到「切」按两次 ] 并成「切词器」，空格上屏。
run_case A "$TMP/user-a" << 'EOF'
reset
keys qxciqi
top before_alone 切瓷器
reset
keys veuiqxciqidewfti
top before_sentence 这是切瓷器的问题
reset
keys qxciqi{home}{tab}{tab}[3{home}{tab}]]{space}
commit merge_commit 切词器
line_match learned_line nova_learned.txt ^qxciqi\t切词器\t[0-9]+\t0$
reset
keys qxciqi
top alone_direct 切词器
second alone_original_second 且瓷器
reset
keys veuiqxciqidewfti
top sentence_direct 这是切词器的问题
path_missing no_userdb nova.userdb
EOF
# 新起一个进程（等于重启）：学到的还在。
run_case A-restart "$TMP/user-a" << 'EOF'
reset
keys qxciqi
top restart_alone 切词器
reset
keys veuiqxciqidewfti
top restart_sentence 这是切词器的问题
path_missing no_userdb nova.userdb
EOF

# B. 逐字选出来的新词。六榕：焦点放到这块、[ 拆成「六」「榕」、选「刘」（2），焦点自动挪到「榕」选「荣」（2），空格上屏。
run_case B "$TMP/user-b" << 'EOF'
reset
keys lqrs
top before_alone 六榕
snap lqrs_before
reset
keys lqrsuo
top before_sentence 刘融说
reset
keys lqrs{home}{tab}[22{space}
commit char_by_char_commit 刘荣
line_match learned_line nova_learned.txt ^lqrs\t刘荣\t[0-9]+\t0$
reset
keys lqrs
top alone_direct 刘荣
second original_second 六榕
reset
keys lqrsuo
top sentence_direct 刘荣说
# 原首选不是常用词：换回去一次（数字 1 是原首选「六榕」）就退到后面。
reset
keys lqrs1
commit switch_back_commit 六榕
line_match rejected_line nova_learned.txt ^lqrs\t刘荣\t[0-9]+\t1$
# 换上的六榕一次就学到（阶段 4a 收尾：以前退回旧词的这一次不学新词）。
line_match switched_learned nova_learned.txt ^lqrs\t六榕\t[0-9]+\t0$
reset
keys lqrs
top rejected_top 六榕
second rejected_second 刘荣
# 再手动选中：清掉被退回、回到第 1 位。
reset
keys lqrs1
commit pick_again_commit 刘荣
line_match cleared_line nova_learned.txt ^lqrs\t刘荣\t[0-9]+\t0\t2$
reset
keys lqrs
top pick_again_top 刘荣
# 删词（没有焦点时删最后一块）：当场变回原首选，文件里没有了；再打和学之前一样。
reset
keys lqrs{sdel}
top deleted_now 六榕
keys {esc}
file_lacks deleted_file nova_learned.txt 刘荣
reset
keys lqrs
same deleted_restored lqrs_before
reset
keys lqrsuo
top deleted_sentence 刘融说
# 没装键位插件时 Ctrl+K 和 Shift+Delete 一样删词（nova-windows#43）。
reset
keys lqrs1
commit ctrlk_learn_commit 刘荣
reset
keys lqrs
top ctrlk_before 刘荣
keys {ctrlk}
top ctrlk_deleted_now 六榕
keys {esc}
file_lacks ctrlk_deleted_file nova_learned.txt 刘荣
path_missing no_userdb nova.userdb
EOF

# C. 撞常用词（偏好分）：收到词频 1823，log10 ≈ 3.26；守道不在词表，分 = 选过的次数。选「守道」（3）上屏以后首选仍是收到，
# 守道第 2 位（这时是数字 1）；选到第 4 次分超过收到，守道升第 1 位，nova_learned 记 4 次。
run_case C "$TMP/user-c" << 'EOF'
reset
keys ubdk
top before_top 收到
reset
keys ubdk3
commit pick_commit 守道
reset
keys ubdk
top top_1 收到
second second_1 守道
keys 1
commit pick_commit_2 守道
reset
keys ubdk
top top_2 收到
second second_2 守道
keys 1
commit pick_commit_3 守道
reset
keys ubdk
top top_3 收到
second second_3 守道
keys 1
commit pick_commit_4 守道
reset
keys ubdk
top top_4 守道
second second_4 收到
line_match learned_line nova_learned.txt ^ubdk\t守道\t[0-9]+\t0\t4$
path_missing no_userdb nova.userdb
EOF

# X. 尴尬首选：xyyu 原首选「性欲」（词表次数人工压到 5，scripts/jieba/adjust.tsv），「星语」不在词表。
#    选一次星语（0 + 1 > log10(6)）就升第 1 位；放进句子里（wodexyyu）也是；换回性欲一次就退回去。
run_case X "$TMP/user-x" << 'EOF'
reset
keys xyyu
top x_before 性欲
reset
keys xyyu4
commit x_pick 星语
line_match x_learned nova_learned.txt ^xyyu\t星语\t[0-9]+\t0$
reset
keys xyyu
top x_after 星语
second x_after_second 性欲
reset
keys wodexyyu
# 已知局限：句子里解码切成「我的星|欲」，学到的 xyyu 跨了块边界，套不上去，只在候选里。
has x_sentence 我的星语
reset
keys xyyu1
commit x_switch_back 性欲
line_match x_rejected nova_learned.txt ^xyyu\t星语\t[0-9]+\t1$
reset
keys xyyu
top x_back 性欲
path_missing no_userdb nova.userdb
EOF

# D. 辅助码：学「李克」（like 的备选 1）。李的辅助码 M 对得上，L 对不上；刻的辅助码 D 和克对不上。
run_case D "$TMP/user-d" << 'EOF'
reset
keys liMke
lacks before_aux_match 李克
reset
keys like1
commit learn_commit 李克
reset
keys like
top common_top 立刻
second learned_second 李克
reset
keys liMke
has aux_match_shown 李克
reset
keys liLke
lacks aux_mismatch_hidden 李克
reset
keys likeD
lacks aux_mismatch_hidden_2 李克
path_missing no_userdb nova.userdb
EOF

# E. 上屏后紧跟退格作废。星雨是 xyyu 的备选 3。
run_case E "$TMP/user-e" << 'EOF'
reset
keys xyyu
snap xyyu_before
reset
keys xyyu3{bs}
commit undo_commit 星雨
file_lacks undone_file nova_learned.txt 星雨
reset
keys xyyu
same undone_restored xyyu_before
# 反例：上屏后先打了别的键（a，再删掉），再退格：不作废。
reset
keys xyyu3a{bs}{bs}
commit kept_commit 星雨
line_match kept_line nova_learned.txt ^xyyu\t星雨\t[0-9]+\t0$
reset
keys xyyu
# 原首选性欲词频只有 5（log10 ≈ 0.78），选过一次的星雨（1）就排第 1 位。
top kept_top 星雨
path_missing no_userdb nova.userdb
EOF

# F. 关掉用户词库以后：自定义短语、词库插件照常（全部词库默认 fallback 零抢词，手动开启 boost 后优先出词）；空格上屏 5 次候选不变、什么都不学；不生成 nova.userdb。
mkdir -p "$TMP/user-f/nova_lm" "$TMP/user-f/plugin_settings" "$TMP/dictplug" "$TMP/bigdict"
touch "$TMP/user-f/nova_lm/debug.on"
printf '%s' "$PATCH" > "$TMP/user-f/nova.custom.yaml"
printf '测试短语\tubdk\n' > "$TMP/user-f/nova_phrases.txt"
printf '切词器\tqie ci qi\n' > "$TMP/dictplug/words.tsv"
{
  printf '切词器\tqie ci qi\t99999\n'
  printf '世杰\tshi jie\t99999\n'
  awk 'BEGIN { for (i = 1; i <= 1005; i++) printf "大词条%d\tce shi\t10\n", i }'
} > "$TMP/bigdict/words.tsv"
run_case F "$TMP/user-f" << EOF
file_has schema_user_dict_off build/nova.schema.yaml enable_user_dict: false
reset
keys ubdk
first phrase_first 测试短语
keys {esc}
reset
set nova_dicts $TMP/dictplug/
keys qxciqi
top dict_default_fallback 切瓷器
has dict_default_visible 切词器
keys {esc}
reset
set nova_dicts $TMP/bigdict/
set nova_plugins_gen 1
keys uijx
top bigdict_no_pollute_common 世界
keys {esc}
reset
keys qxciqi
top bigdict_fallback_no_hijack 切瓷器
has bigdict_fallback_visible 切词器
keys {esc}
reset
set nova_dicts
set nova_plugins_gen 2
keys qxciqi
top dict_off 切瓷器
keys {esc}
reset
keys gvdhannq
snap g
keys {space}
commit space_1 归档按钮
reset
keys gvdhannq
same same_2 g
keys {space}
reset
keys gvdhannq
same same_3 g
keys {space}
reset
keys gvdhannq
same same_4 g
keys {space}
reset
keys gvdhannq
same same_5 g
keys {space}
reset
keys xyyu
snap x
keys {space}
reset
keys xyyu
same xyyu_same_2 x
keys {space}
reset
keys xyyu
same xyyu_same_3 x
keys {space}
reset
keys xyyu
same xyyu_same_4 x
keys {space}
reset
keys xyyu
same xyyu_same_5 x
keys {space}
file_empty nothing_learned nova_learned.txt
path_missing no_userdb nova.userdb
EOF
printf 'boost\ttrue\n' > "$TMP/user-f/plugin_settings/dictplug.tsv"
run_case F-boost "$TMP/user-f" << EOF
reset
set nova_dicts $TMP/dictplug/
set nova_plugins_gen 3
keys qxciqi
top dict_boost_word 切词器
keys {esc}
EOF

# 预先建好一个用户目录（补丁、GPT-2 的调试日志），用例自己往里放文件。
prepare_user() {
  mkdir -p "$1/nova_lm"
  touch "$1/nova_lm/debug.on"
  printf '%s' "$PATCH" > "$1/nova.custom.yaml"
}

# S. 换掉学过的词：like 学到过「立刻」（常用词，原首选）；选备选 1「李克」上屏：李克一次就学到，立刻标成被退回。
prepare_user "$TMP/user-s"
printf 'like\t立刻\t1\t0\n' > "$TMP/user-s/nova_learned.txt"
run_case S "$TMP/user-s" << 'EOF'
reset
keys like
top s_before 立刻
keys 1
commit s_pick 李克
line_match s_learned nova_learned.txt ^like\t李克\t[0-9]+\t0$
line_match s_common_rejected nova_learned.txt ^like\t立刻\t1\t1$
reset
keys like
top s_after 立刻
second s_after_second 李克
path_missing no_userdb nova.userdb
EOF

if [ "${NOVA_REPLAY_LM_MEMORY:-0}" = "1" ]; then
# G. 错的不再回来：lqrsuo 解码出词表外的「刘融说」，原样空格上屏（没有选过）。同一段上文里接着空格上屏 4 句别的话
#    （刘融说离开 GPT-2 看的那几十个字，复制加分还看得到），再打 lqrs：首选不是刘融（旧插件给刘融复制加分，首选是刘融）。
#    新的上文里打 跟+lqrs+说 仍是「跟刘蓉说」；重启后也是，记忆里没有刘融（别的话里的归档记下了，文件写得出来）。
run_case G "$TMP/user-g" << 'EOF'
reset
keys gflqrsuo
top g_before 跟刘蓉说
reset
keys lqrsuo
top g_decoded 刘融说
keys {space}
commit g_space_commit 刘融说
keys gvdhannqfhzlvemeyige{space}gvdhannqfhzlvemeyige{space}gvdhannqfhzlvemeyige{space}gvdhannqfhzlvemeyige{space}
keys lqrs
top_not g_no_copy_bias 刘融
keys {esc}
reset
keys gflqrsuo
top g_not_back 跟刘蓉说
EOF
run_case G-restart "$TMP/user-g" << 'EOF'
line_match g_memory_saved nova_lm/personal_memory.tsv ^归档\t[0-9.]+\t[0-9]+$
file_lacks g_not_remembered nova_lm/personal_memory.tsv 刘融
reset
keys gflqrsuo
top g_not_back_restart 跟刘蓉说
EOF

# H. 选过的照旧记：树里逐字选出刘荣（标记 1）上屏，同一段上文里再打 跟+lqrs+说 出「跟刘荣说」；学到以后再打 lqrs
#    （一边输一边选时，打到「说」之前显示的「根」不再被改掉，只标橙、备选里有「跟」，所以默认风格下只查「刘荣」学到了、
#    「跟」在；输入完再选时首选照旧是「跟刘荣说」。）
#    空格上屏（块是学到的词，标记 w）又记一次；整段选的备选星雨（xyyu 的备选 3，走 ctx:select，nova_lm_chosen）；
#    词表内的词空格上屏；辅助码选出的「刘融」（lqDrsI，两块都是 x）。重启后记忆里都有（刘荣记了两次是 3）。
run_case H "$TMP/user-h" << 'EOF'
reset
keys lqrs{home}{tab}[22{space}
commit h_tree_pick 刘荣
keys gflqrsuo
has h_same_context_word 刘荣
has h_same_context_gen 跟
keys {esc}
set nova_lm_input_style pick_at_end
keys gflqrsuo
top h_same_context 跟刘荣说
keys {esc}
set nova_lm_input_style
reset
keys lqrs{space}
commit h_learned_block 刘荣
reset
keys xyyu3
commit h_alt_pick 星雨
reset
keys gvdhannq{space}
commit h_lexicon 归档按钮
reset
keys lqDrsI{space}
commit h_aux_pick 刘融
EOF
run_case H-restart "$TMP/user-h" << 'EOF'
line_match h_tree_and_learned_remembered nova_lm/personal_memory.tsv ^刘荣\t3\t[0-9]+$
line_match h_alt_remembered nova_lm/personal_memory.tsv ^星雨\t1.5\t[0-9]+$
line_match h_lexicon_remembered nova_lm/personal_memory.tsv ^归档\t1\t[0-9]+$
line_match h_lexicon_remembered_2 nova_lm/personal_memory.tsv ^按钮\t1\t[0-9]+$
line_match h_aux_remembered nova_lm/personal_memory.tsv ^刘融\t1.5\t[0-9]+$
EOF

# H2. 按 App 记：前端设了 nova_lm_app 时，学到的词另记一份在 nova_learned_apps.txt，
#     GPT-2 的个人记忆另记一份在 nova_lm/personal_memory_apps.tsv（App<Tab>词<Tab>次数<Tab>日），全局的照旧记。
run_case H2 "$TMP/user-h2" << 'EOF'
set nova_lm_app com.example.notes
reset
keys lqrs{home}{tab}[22{space}
commit h2_tree_pick 刘荣
reset
keys gvdhannq{space}
commit h2_lexicon 归档按钮
EOF
run_case H2-restart "$TMP/user-h2" << 'EOF'
line_match h2_learned_app nova_learned_apps.txt ^com.example.notes\tlqrs\t刘荣\t1\t[0-9]+$
line_match h2_learned_global nova_learned.txt ^lqrs\t刘荣\t[0-9]+\t0$
line_match h2_memory_app nova_lm/personal_memory_apps.tsv ^com.example.notes\t归档\t1\t[0-9]+$
line_match h2_memory_app_pick nova_lm/personal_memory_apps.tsv ^com.example.notes\t刘荣\t1.5\t[0-9]+$
line_match h2_memory_global nova_lm/personal_memory.tsv ^归档\t1\t[0-9]+$
EOF

# L. 不学词的地方（前端设 nova_learn_off=1：安全文本框、密码管理器）：逐字选、空格上屏都照常上屏，
#    但学到的词、按 App 记的、GPT-2 的个人记忆都不记。
run_case L "$TMP/user-l" << 'EOF'
set nova_lm_app com.example.vault
set nova_learn_off 1
reset
keys lqrs{home}{tab}[22{space}
commit l_tree_pick 刘荣
reset
keys gvdhannq{space}
commit l_lexicon 归档按钮
EOF
run_case L-restart "$TMP/user-l" << 'EOF'
file_lacks l_not_learned nova_learned.txt 刘荣
path_missing l_no_app_file nova_learned_apps.txt
path_missing l_no_app_memory nova_lm/personal_memory_apps.tsv
path_missing l_no_memory nova_lm/personal_memory.tsv
EOF

# P. 删词也清复制加分：辅助码选出词表外的「刘融」上屏，同一段上文里接着空格上屏 4 句别的话（刘融离开 GPT-2 看的那几十个字，
#    复制加分还看得到），再打 lqrs：首选是学到的刘融；Shift+Delete 删掉、重打 lqrs：首选不是刘融（上文里还有刘融，
#    删掉的词不再有复制加分）。
run_case P "$TMP/user-p" << 'EOF'
reset
keys lqDrsI{space}
commit p_aux_commit 刘融
keys gvdhannqfhzlvemeyige{space}gvdhannqfhzlvemeyige{space}gvdhannqfhzlvemeyige{space}gvdhannqfhzlvemeyige{space}
keys lqrs
top p_learned_top 刘融
keys {sdel}
keys {esc}
keys lqrs
top_not p_deleted_no_copy_bias 刘融
EOF

# P2. 退格作废也撤掉「用户选过」：辅助码选出刘融上屏、紧跟退格；前端随后用编辑器里的字同步上文（里面还有刘融，离得远），
#     以前端的为准；再打 lqrs：首选不是刘融（这次上屏记下的「用户选过」撤掉了，上文里的刘融没有复制加分）。
run_case P2 "$TMP/user-p2" << 'EOF'
reset
keys lqDrsI{space}
commit p2_aux_commit 刘融
keys {bs}
set nova_lm_surrounding 刘融说归档按钮放在这么一个归档按钮放在这么一个归档按钮放在这么一个归档按钮放在这么一个
keys lqrs
top_not p2_undone_no_copy_bias 刘融
file_has p2_undo_logged nova_lm/debug.log undo\tmemory=1\tcontext=reverted
file_has p2_surrounding_wins nova_lm/debug.log surrounding\tchars=43\t
EOF

# K. 删词：记忆里有刘荣（重启后看文件），Shift+Delete 删掉：当场变回六榕，记忆、学到的词里都没有了，句子里不再出。
run_case K "$TMP/user-k" << 'EOF'
reset
keys lqrs{home}{tab}[22{space}
commit k_learn 刘荣
EOF
run_case K-restart "$TMP/user-k" << 'EOF'
line_match k_remembered nova_lm/personal_memory.tsv ^刘荣\t1.5\t[0-9]+$
reset
keys gflqrsuo
top k_before_delete 跟刘荣说
keys {esc}
reset
keys lqrs{sdel}
top k_deleted_now 六榕
keys {esc}
file_lacks k_deleted_memory nova_lm/personal_memory.tsv 刘荣
file_lacks k_deleted_learned nova_learned.txt 刘荣
reset
keys gflqrsuo
top k_deleted_sentence 跟刘蓉说
EOF

# R. 换掉（退回）：记忆里有刘荣，打 lqrs（首选是学到的刘荣）选 1 换回六榕上屏：刘荣标成被退回、从记忆里清掉，六榕学到。
run_case R "$TMP/user-r" << 'EOF'
reset
keys lqrs{home}{tab}[22{space}
commit r_learn 刘荣
EOF
run_case R-restart "$TMP/user-r" << 'EOF'
line_match r_remembered nova_lm/personal_memory.tsv ^刘荣\t1.5\t[0-9]+$
reset
keys lqrs
top r_learned_top 刘荣
keys 1
commit r_switch_back 六榕
file_lacks r_forgotten nova_lm/personal_memory.tsv 刘荣
line_match r_rejected nova_learned.txt ^lqrs\t刘荣\t[0-9]+\t1$
line_match r_switched_learned nova_learned.txt ^lqrs\t六榕\t[0-9]+\t0$
EOF

# R2. 同 R，在句子里换：lqrsuo 首选是学到的「刘荣说」，焦点放到刘荣选 1「六榕」，空格上屏「六榕说」。退回在
#     nova_tree_keys 的上屏通知里做（它比 nova_lm 的上屏通知先连上），nova_lm 在同一次上屏里就清掉刘荣、写回文件。
run_case R2 "$TMP/user-r2" << 'EOF'
reset
keys lqrs{home}{tab}[22{space}
commit r2_learn 刘荣
EOF
run_case R2-restart "$TMP/user-r2" << 'EOF'
line_match r2_remembered nova_lm/personal_memory.tsv ^刘荣\t1.5\t[0-9]+$
reset
keys lqrsuo{home}{tab}1{space}
commit r2_commit 六榕说
file_lacks r2_forgotten nova_lm/personal_memory.tsv 刘荣
line_match r2_rejected nova_learned.txt ^lqrs\t刘荣\t[0-9]+\t1$
line_match r2_switched_learned nova_learned.txt ^lqrs\t六榕\t[0-9]+\t0$
EOF

# U. 上屏后紧跟退格：记忆里预先有星雨 3、归档 2。xyyu 选备选 3「星雨」上屏、紧跟退格，再打 xyyu（不清上文）：
#    候选和上屏前一样（上文去掉了星雨、记忆里的星雨回到 3），记忆文件回到上屏前。反例：上屏后先打了 a 再删掉、再退格：
#    不撤，重启后星雨是 4.5（3 + 1.5）、归档不动。
prepare_user "$TMP/user-u"
DAY=$(( $(date +%s) / 86400 ))
printf '星雨\t3\t%s\n归档\t2\t%s\n' "$DAY" "$DAY" > "$TMP/user-u/nova_lm/personal_memory.tsv"
run_case U "$TMP/user-u" << 'EOF'
reset
keys xyyu
snap u_before
keys {esc}
file_snap u_mem0 nova_lm/personal_memory.tsv
reset
keys xyyu3{bs}
commit u_commit 星雨
keys xyyu
same u_context_restored u_before
file_same u_memory_restored u_mem0 nova_lm/personal_memory.tsv
file_has u_logged nova_lm/debug.log undo\tmemory=1\tcontext=reverted
keys {esc}
reset
keys xyyu3a{bs}{bs}
commit u_kept_commit 星雨
EOF
run_case U-restart "$TMP/user-u" << 'EOF'
line_match u_kept_memory nova_lm/personal_memory.tsv ^星雨\t4.5\t[0-9]+$
line_match u_other_untouched nova_lm/personal_memory.tsv ^归档\t2\t[0-9]+$
EOF
fi

# GPT-2 的个人记忆确实关着：各情景的 personal_memory.tsv 里没有记下任何词（关着时不建这个文件）。
if [ "${NOVA_REPLAY_LM_MEMORY:-0}" != "1" ]; then
  for u in "$TMP"/user-*; do
    name="$(basename "$u")"
    if [ -f "$u/nova_lm/personal_memory.tsv" ] && grep -qv '^#' "$u/nova_lm/personal_memory.tsv"; then
      echo "FAIL [$name/lm_memory_off]: $(grep -v '^#' "$u/nova_lm/personal_memory.tsv" | tr '\n' ' ')"
      FAILED=1
    else
      echo "PASS [$name/lm_memory_off]: personal_memory.tsv 没有记词"
    fi
  done
fi

if [ "$FAILED" != 0 ]; then
  echo "SOME learning replay checks FAILED"
  exit 1
fi
echo "ALL learning replay checks PASSED"
