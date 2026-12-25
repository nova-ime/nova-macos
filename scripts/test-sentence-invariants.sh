#!/bin/bash
# 整句不变量与插件零副作用回归门禁（实机 librime + GPT-2 + 真实市场钩子插件）。
# 验证内容：
#   1. 句末真词保护：「你」+ zluo 保持「再说」，不误改成词表外的「在说」；
#   2. 整句连打稳定：「你」+ zluoyibmvegewfti -> 「再说一遍这个问题」；
#   3. 右文到位正常纠偏：「你」+ zluoufme -> 「在说什么」；
#   4. 句末真词对真词正常重选：「这个方案」+ tlvh -> 「太长」（不被误拦）；
#   5. 全开 nova-plugins 市场增强钩子（sp-jianpin/sp-typo-*/abbrev-memory/last-word-alts/idle-reveal）
#      vs 全关对拍：完整双拼整句首选与辅助码筛字（gvAX、gvdhMD、gv`ax）必须 100% 逐字节一致。
# 不碰 ~/Library/NovaSquirrel 或系统输入法，使用独立临时目录并在退出时清理。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${NOVA_APP:-$ROOT/build-release/Build/Products/Release/Squirrel.app}"
FW="$APP/Contents/Frameworks"
SS="$APP/Contents/SharedSupport"
PLUGINS_REPO="${NOVA_PLUGINS_DIR:-$ROOT/../nova-plugins/plugins}"

[ -d "$SS/build" ] || { echo "缺少构建产物：$SS/build，请先运行 scripts/build-nova.sh"; exit 1; }
[ -f "$FW/librime.1.dylib" ] || { echo "缺少 $FW/librime.1.dylib"; exit 1; }

TMP=$(mktemp -d -t nova-invariants)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/user/nova_lm" "$TMP/log" "$TMP/shared"
touch "$TMP/user/nova_lm/debug.on"
# NOVA_INV_SEED：一个目录，里面的文件先拷进用户目录（如 nova_lm/personal_memory_apps.tsv），
# 用来验证带着个人记忆时整句保护照样成立。配合 NOVA_INV_APP 设当前 App。
if [ -n "${NOVA_INV_SEED:-}" ]; then cp -R "$NOVA_INV_SEED"/. "$TMP/user/"; fi
for item in "$SS"/*; do
  base="$(basename "$item")"
  if [ "$base" = "lua" ]; then
    ln -s "$ROOT/nova-schema/lua" "$TMP/shared/lua"
  else
    ln -s "$item" "$TMP/shared/$base"
  fi
done

if [ -n "${NOVA_ANNOTATION_BUILD:-}" ]; then
  mkdir -p "$TMP/user/build"
  cp "$NOVA_ANNOTATION_BUILD"/*.bin "$TMP/user/build/"
fi
cat > "$TMP/test.cc" << 'EOF'
#ifdef __APPLE__
#include <mach/mach.h>
#endif
#include <algorithm>
#include <map>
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

struct Runner {
  RimeApi* api;
  RimeSessionId sid;

  void setup(const std::string& layout, const std::string& hooks_prop) {
    api->clear_composition(sid);
    api->set_option(sid, "zrm", layout == "zrm" ? True : False);
    api->set_option(sid, "quanpin", False);
    api->set_option(sid, "sp_abbrev", False);
    api->set_option(sid, "last_alts", False);
    api->set_property(sid, "nova_layout", layout.c_str());
    api->set_property(sid, "nova_hooks", hooks_prop.c_str());
    api->set_property(sid, "nova_plugins_gen", hooks_prop.empty() ? "1" : "2");
    api->set_property(sid, "nova_lm_reset", "1");
  }

  void commit_keys(const std::string& seq) {
    for (char c : seq) api->process_key(sid, (int)(unsigned char)c, 0);
    RimeCommit cm = {0};
    RIME_STRUCT_INIT(RimeCommit, cm);
    if (api->get_commit(sid, &cm)) api->free_commit(&cm);
  }

  struct CandInfo {
    std::string text;
    std::string comment;
    std::string preedit;
    int sel_start = 0;
    int sel_end = 0;
    int length = 0;
  };

  CandInfo type_and_get_cand0_info(const std::string& seq) {
    for (char c : seq) api->process_key(sid, (int)(unsigned char)c, 0);
    RimeContext ctx = {0};
    RIME_STRUCT_INIT(RimeContext, ctx);
    api->get_context(sid, &ctx);
    CandInfo info;
    if (ctx.menu.num_candidates > 0) {
      info.text = ctx.menu.candidates[0].text ? ctx.menu.candidates[0].text : "";
      info.comment = ctx.menu.candidates[0].comment ? ctx.menu.candidates[0].comment : "";
    }
    info.preedit = ctx.composition.preedit ? ctx.composition.preedit : "";
    info.sel_start = ctx.composition.sel_start;
    info.sel_end = ctx.composition.sel_end;
    info.length = ctx.composition.length;
    api->free_context(&ctx);
    return info;
  }

  std::string type_and_get_cand0(const std::string& seq) {
    return type_and_get_cand0_info(seq).text;
  }

  std::string get_tree() {
    char buf[8192] = {0};
    api->get_property(sid, "nova_tree", buf, sizeof(buf));
    return buf;
  }
};

static int failures = 0;
static void expect_eq(const char* name, const std::string& got, const std::string& want) {
  if (got != want) {
    std::fprintf(stderr, "FAIL [%s]: got='%s', want='%s'\n", name, got.c_str(), want.c_str());
    failures++;
  } else {
    std::printf("PASS [%s]: %s\n", name, got.c_str());
  }
}

int main(int argc, char** argv) {
  if (argc < 4) return 2;
  const char* shared_dir = argv[1];
  const char* user_dir = argv[2];
  const char* log_dir = argv[3];
  const std::string hooks_prop = argc >= 5 ? argv[4] : "";

  RimeApi* api = rime_get_api();
  RimeTraits traits = {0};
  RIME_STRUCT_INIT(RimeTraits, traits);
  traits.shared_data_dir = shared_dir;
  traits.user_data_dir = user_dir;
  traits.log_dir = log_dir;
  traits.distribution_code_name = "Squirrel";
  traits.distribution_name = "Nova";
  traits.distribution_version = "1.0.6";
  traits.app_name = "rime.invariants";
  api->setup(&traits);
  api->initialize(&traits);
  api->join_maintenance_thread();

  RimeSessionId sid = api->create_session();
  api->select_schema(sid, "nova");
  // NOVA_INV_APP：像前端那样给会话设当前 App（按 App 学词、按 App 的个人记忆按它取）。
  if (const char* app = getenv("NOVA_INV_APP"); app && *app) api->set_property(sid, "nova_lm_app", app);
  // Wait for async GPT-2 model load in nova_lm_filter.
  api->process_key(sid, 'a', 0);
  for (int i = 0; i < 40; ++i) {
    char ready[8] = {0};
    api->get_property(sid, "nova_lm_ready", ready, sizeof(ready));
    if (std::strcmp(ready, "1") == 0) break;
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
    api->process_key(sid, 0xff08, 0);
    api->process_key(sid, 'a', 0);
  }
  api->clear_composition(sid);

  Runner r{api, sid};
#include "scripts/annotation-replay.inc"
#include "scripts/navigation-replay.inc"
  if (const char* plugin = getenv("NOVA_ANNOTATION_EXAMPLE")) {
    r.setup("zrm", "");
    auto first = r.type_and_get_cand0("ni");
    auto tree = r.get_tree();
    r.setup("zrm", plugin);
    expect_eq("annotation_top", r.type_and_get_cand0("ni"), first);
    expect_eq("annotation_tree", r.get_tree(), tree);
    char notes[1024] = {};
    api->get_property(sid, "nova_annotations", notes, sizeof(notes));
    char source[16384] = {};
    api->get_property(sid, "nova_annotation_source", source, sizeof(source));
    expect_eq("annotation_source", source, "ni\n\n2\n\n" + tree);
    expect_eq("annotation_zrm", std::string(notes).substr(0,12), "1:1:dim:12:u");
    expect_eq("annotation_visible", *notes ? "yes" : "no", "yes");
    r.setup("zrm", plugin);
    expect_eq("annotation_filters_niU", r.type_and_get_cand0("niU"), "尼");
    notes[0] = 0;
    api->get_property(sid, "nova_annotations", notes, sizeof(notes));
    expect_eq("annotation_suppressed_in_aux", notes, "");
    r.setup("zrm", plugin);
    expect_eq("annotation_reenabled", r.type_and_get_cand0("ni"), first);
    r.setup("zrm", "");
    expect_eq("annotation_disabled", r.type_and_get_cand0("ni"), first);
    notes[0] = 0;
    api->get_property(sid, "nova_annotations", notes, sizeof(notes));
    expect_eq("annotation_cleared", notes, "");
  }

  // 1. Tail real-word protection: 「你」+ zluo must stay 「再说」 (not the out-of-lexicon 「在说」).
  r.setup("zrm", "");
  r.commit_keys("ni ");
  expect_eq("tail_real_word_zluo", r.type_and_get_cand0("zluo"), "再说");
  // Continuing the sentence: 「你」+ zluoyibmvegewfti -> 「再说一遍这个问题」.
  std::string full_base = r.type_and_get_cand0("yibmvegewfti");
  expect_eq("full_sentence_zaishuo", full_base, "再说一遍这个问题");

  // 2. Right context arrives -> 「你」+ zluoufme repicks to 「在说什么」.
  r.setup("zrm", "");
  r.commit_keys("ni ");
  expect_eq("right_context_zaishuoshenme", r.type_and_get_cand0("zluoufme"), "在说什么");

  // 3. Real-word-to-real-word tail repick still works: 「这个方案」+ tlih -> 「太长」.
  r.setup("zrm", "");
  r.commit_keys("vegefhan ");
  expect_eq("real_word_to_real_word_taichang", r.type_and_get_cand0("tlih"), "太长");

  // 3b. Production nova_lm_surrounding: strict contrast against 0-context cold start,
  //     left-truncated 200-UTF-16 ASCII fragment guard, and "-" explicit empty-line clear.
  r.setup("zrm", "");
  std::string cold_mlfh = r.type_and_get_cand0("mlfh");
  expect_eq("cold_mlfh_baseline", cold_mlfh, "买房");

  r.setup("zrm", "");
  api->set_property(sid, "nova_lm_surrounding", "房东急着把手里那套旧房低价");
  expect_eq("surrounding_cold_start_maifang", r.type_and_get_cand0("mlfh"), "卖房");

  r.setup("zrm", "");
  api->set_property(sid, "nova_lm_surrounding", "\x1e" "onstexpr 房东急着把手里那套旧房低价");
  expect_eq("surrounding_truncated_prefix_maifang", r.type_and_get_cand0("mlfh"), "卖房");

  r.setup("zrm", "");
  api->set_property(sid, "nova_lm_surrounding", "房东急着把手里那套旧房低价");
  r.commit_keys("a ");
  api->set_property(sid, "nova_lm_surrounding", "-");
  expect_eq("surrounding_dash_clears_stale_history", r.type_and_get_cand0("mlfh"), "买房");

  r.setup("zrm", "");
  api->set_property(sid, "nova_lm_surrounding", "房东急着把手里那套旧房低价\n");
  expect_eq("surrounding_newline_respects_repick_min_syllables", r.type_and_get_cand0("mlfh"), "买房");

  // 3c. Quanpin canonical ü->u aliases: nue -> 虐, lue -> 略 (never split into nu+e / lu+e).
  api->clear_composition(sid);
  api->set_option(sid, "zrm", False);
  api->set_option(sid, "quanpin", True);
  api->set_property(sid, "nova_layout", "quanpin");
  api->set_property(sid, "nova_hooks", "");
  api->set_property(sid, "nova_lm_reset", "1");
  expect_eq("quanpin_nue_alias", r.type_and_get_cand0("nue"), "虐");
  api->clear_composition(sid);
  api->set_property(sid, "nova_lm_reset", "1");
  expect_eq("quanpin_lue_alias", r.type_and_get_cand0("lue"), "略");

  // 4. Auxiliary code baselines (no hooks).
  r.setup("zrm", "");
  std::string aux_gvAX_base = r.type_and_get_cand0("gvAX");
  expect_eq("aux_gvAX_base", aux_gvAX_base, "归");
  r.setup("zrm", "");
  std::string aux_gvdhMD_base = r.type_and_get_cand0("gvdhMD");
  expect_eq("aux_gvdhMD_base", aux_gvdhMD_base, "归档");
  r.setup("zrm", "");
  std::string aux_grave_base = r.type_and_get_cand0("gv`ax");
  expect_eq("aux_gv_grave_ax_base", aux_grave_base, "归");

  // 5. Zero-side-effect parity with ALL marketplace enhancer hooks enabled.
  if (!hooks_prop.empty()) {
    r.setup("zrm", hooks_prop);
    r.commit_keys("ni ");
    std::string zluo_hooks = r.type_and_get_cand0("zluo");
    std::string zluo_tree = r.get_tree();
    expect_eq("hooks_zluo_cand0", zluo_hooks, "再说");
    std::string full_hooks = r.type_and_get_cand0("yibmvegewfti");
    expect_eq("hooks_full_sentence_parity", full_hooks, full_base);

    r.setup("zrm", hooks_prop);
    expect_eq("hooks_aux_gvAX_parity", r.type_and_get_cand0("gvAX"), aux_gvAX_base);
    r.setup("zrm", hooks_prop);
    expect_eq("hooks_aux_gvdhMD_parity", r.type_and_get_cand0("gvdhMD"), aux_gvdhMD_base);
    r.setup("zrm", hooks_prop);
    expect_eq("hooks_aux_grave_parity", r.type_and_get_cand0("gv`ax"), aux_grave_base);
  }

  // 7. Real SimpleCandidate in-place mutation + same-text replacement spoofing blocked + nova.now_ms() steady_clock.
  if (argc > 5 && argv[5][0] != '\0') {
    r.setup("zrm", "");
    Runner::CandInfo base_gvdh = r.type_and_get_cand0_info("gvdh");
    std::string probe_hook = std::string(argv[5]) + "\n";
    r.setup("zrm", probe_hook);
    Runner::CandInfo spoof_gvdh = r.type_and_get_cand0_info("gvdh");
    expect_eq("sandbox_inplace_cand_blocked", spoof_gvdh.text, "归档");
    if (spoof_gvdh.comment == "spoofed") {
      std::fprintf(stderr, "FAIL [sandbox_same_text_spoof_comment_blocked]: got comment='spoofed'\n");
      failures++;
    } else {
      std::printf("PASS [sandbox_same_text_spoof_comment_blocked]: comment='%s'\n", spoof_gvdh.comment.c_str());
    }
    expect_eq("sandbox_same_text_spoof_preedit_preserved", spoof_gvdh.preedit, base_gvdh.preedit);
    expect_eq("sandbox_same_text_spoof_span_preserved",
              std::to_string(spoof_gvdh.sel_start) + ":" + std::to_string(spoof_gvdh.sel_end) + ":" + std::to_string(spoof_gvdh.length),
              std::to_string(base_gvdh.sel_start) + ":" + std::to_string(base_gvdh.sel_end) + ":" + std::to_string(base_gvdh.length));
    // Confirming with space must commit full "归档" and clear composition (fails if span was corrupted to 0..0).
    api->process_key(sid, ' ', 0);
    RimeCommit cm = {0};
    RIME_STRUCT_INIT(RimeCommit, cm);
    std::string committed;
    if (api->get_commit(sid, &cm)) {
      committed = cm.text ? cm.text : "";
      api->free_commit(&cm);
    }
    expect_eq("sandbox_same_text_spoof_commit_span", committed, "归档");
    std::string t1_str = r.type_and_get_cand0("z");
    // Read two timestamps 200ms apart from probe hook translator
    r.setup("zrm", probe_hook);
    std::string ms1 = r.type_and_get_cand0("nowms");
    std::this_thread::sleep_for(std::chrono::milliseconds(200));
    r.setup("zrm", probe_hook);
    std::string ms2 = r.type_and_get_cand0("nowms");
    long long v1 = 0, v2 = 0;
    try { v1 = std::stoll(ms1); v2 = std::stoll(ms2); } catch (...) {}
    long long dt = v2 - v1;
    if (dt >= 150 && dt < 2000) {
      std::printf("PASS [now_ms_steady_clock]: dt=%lldms\n", dt);
    } else {
      std::fprintf(stderr, "FAIL [now_ms_steady_clock]: ms1='%s' ms2='%s' dt=%lldms\n", ms1.c_str(), ms2.c_str(), dt);
      failures++;
    }
  }

  // 8. Real librime Stage-2 reranker tail real-word protection (nova_lm.cc:3563 tail_real_word_guard under has_rr_map).
  {
    std::string rr_path = std::string(shared_dir) + "/nova_lm/gpt2.gguf";
    r.setup("zrm", "");
    api->set_property(sid, "nova_lm_reranker", rr_path.c_str());
    api->set_property(sid, "nova_lm_reranker_weight", "1.0");
    api->process_key(sid, 'a', 0);
    bool rr_ready = false;
    for (int i = 0; i < 400; ++i) {
      char r2[8] = {0};
      api->get_property(sid, "nova_lm_reranker_ready", r2, sizeof(r2));
      if (std::strcmp(r2, "1") == 0) { rr_ready = true; break; }
      std::this_thread::sleep_for(std::chrono::milliseconds(50));
      api->process_key(sid, 0xff08, 0);
      api->process_key(sid, 'a', 0);
    }
    expect_eq("reranker_loaded_ready", rr_ready ? "1" : "0", "1");

    auto trigger_idle_rerank = [&]() {
      api->set_property(sid, "nova_idle_fired", "1");
      api->process_key(sid, 0xffd1, 0);
      std::this_thread::sleep_for(std::chrono::milliseconds(150));
      api->set_property(sid, "nova_idle_fired", "1");
      api->process_key(sid, 0xffd1, 0);
      RimeContext ctx = {0};
      RIME_STRUCT_INIT(RimeContext, ctx);
      api->get_context(sid, &ctx);
      std::string out = ctx.menu.num_candidates > 0 ? ctx.menu.candidates[0].text : "";
      api->free_context(&ctx);
      return out;
    };

    // 8a. 「你」+ zluo with reranker enabled stays 「再说」.
    r.setup("zrm", "");
    r.commit_keys("ni ");
    r.type_and_get_cand0("zluo");
    expect_eq("reranker_tail_ni_zluo", trigger_idle_rerank(), "再说");

    // 8b. 3-syllable nizluo meets reranker_min_syllables (3) so Stage-2 MAP (has_rr_map=true) actively scores
    //     and prefers 你在说, yet tail_real_word_guard preserves tail real word 再说 -> 「你再说」.
    r.setup("zrm", "");
    r.type_and_get_cand0("nizluo");
    expect_eq("reranker_tail_nizluo_rr_map", trigger_idle_rerank(), "你再说");

    // 8c. Once right context arrives (「你」+ zluoufme), Stage-2 MAP repicks normally -> 「在说什么」.
    r.setup("zrm", "");
    r.commit_keys("ni ");
    r.type_and_get_cand0("zluoufme");
    expect_eq("reranker_right_context_zaishuoshenme", trigger_idle_rerank(), "在说什么");

    // Verify debug.log proves Stage-2 reranker (rr=) actually executed on nizluo and zluoufme (non-vacuous).
    std::ifstream dbg(std::string(user_dir) + "/nova_lm/debug.log");
    std::string line;
    bool saw_nizluo_rr = false, saw_zluoufme_rr = false;
    while (std::getline(dbg, line)) {
      if (line.find("\tkey\tnizluo\t") != std::string::npos && line.find(" rr=") != std::string::npos)
        saw_nizluo_rr = true;
      if (line.find("\tkey\tzluoufme\t") != std::string::npos && line.find(" rr=") != std::string::npos)
        saw_zluoufme_rr = true;
    }
    expect_eq("reranker_nizluo_stage2_executed", saw_nizluo_rr ? "1" : "0", "1");
    expect_eq("reranker_zluoufme_stage2_executed", saw_zluoufme_rr ? "1" : "0", "1");
  }

  // 9. Real-librime Lua allocator OOM isolation: string doubling, gsub doubling, and pcall-wrapped OOM.
  if (argc >= 9) {
    struct OomCase {
      const char* name;
      const char* dir;
      const char* gen;
    } cases[] = {
        {"oom_concat_hook", argv[6], "oom_gen_1"},
        {"oom_gsub_hook", argv[7], "oom_gen_2"},
        {"oom_pcall_hook", argv[8], "oom_gen_3"},
    };
    for (const auto& tc : cases) {
      r.setup("zrm", tc.dir);
      api->set_property(sid, "nova_plugins_gen", tc.gen);
      expect_eq((std::string(tc.name) + "_first").c_str(), r.type_and_get_cand0("nihk"), "你好");
      r.setup("zrm", tc.dir);
      api->set_property(sid, "nova_plugins_gen", tc.gen);
      expect_eq((std::string(tc.name) + "_after_disable").c_str(), r.type_and_get_cand0("nihk"), "你好");
    }
  }

  // 10. Real-librime Quanpin fuzzy regression cases. 跑两遍：内置模糊音开关（nova_fuzzy，普通话常见的 9 对，
  //     argv[9]）；同样规则写成的自定义 algebra 插件（argv[10]，脚本在临时目录生成）。两条路都必须过。
  for (int mode = 0; mode < 2 && argc >= 11; ++mode) {
    const std::string pfx = mode == 0 ? "" : "algebra_";
    const std::string pairs = mode == 0 ? argv[9] : "";
    const std::string fdir = mode == 0 ? "" : std::string(argv[10]) + "\n";
    auto setup_qp_fuzzy = [&]() {
      api->clear_composition(sid);
      api->set_option(sid, "zrm", False);
      api->set_option(sid, "quanpin", True);
      api->set_property(sid, "nova_layout", "quanpin");
      api->set_property(sid, "nova_fuzzy", pairs.c_str());
      api->set_property(sid, "nova_algebra_dirs", fdir.c_str());
      api->set_property(sid, "nova_plugins_gen", mode == 0 ? "fuzzy_builtin" : "fuzzy_algebra");
      api->set_property(sid, "nova_hooks", "");
      api->set_property(sid, "nova_lm_reset", "1");
    };
    struct FuzzyTop1 {
      const char* keys;
      const char* want;
    } fuzzy_top1[] = {
        {"zhengde", "真的"},
        {"shikao", "思考"},
        {"qinkuang", "情况"},
        {"zongguo", "中国"},
        {"senme", "什么"},
        {"cifan", "吃饭"},
        {"lanfang", "南方"},
        {"penyou", "朋友"},
        {"jinchan", "经常"},
        {"rengzheng", "认真"},
        {"zeshi", "则是"},
        {"jinxing", "进行"},
        {"zhende", "真的"},
        {"sikao", "思考"},
    };
    for (const auto& tc : fuzzy_top1) {
      setup_qp_fuzzy();
      expect_eq((pfx + "fuzzy_" + tc.keys).c_str(), r.type_and_get_cand0(tc.keys), tc.want);
    }

    // Exact-vs-fuzzy balance: yishi -> 意识 with 意思 in tree; jingxin -> 精心 with 进行 in tree.
    setup_qp_fuzzy();
    expect_eq((pfx + "fuzzy_yishi_exact_top1").c_str(), r.type_and_get_cand0("yishi"), "意识");
    expect_eq((pfx + "fuzzy_yishi_tree_has_yisi").c_str(), r.get_tree().find("意思") != std::string::npos ? "1" : "0", "1");

    setup_qp_fuzzy();
    r.commit_keys("shenme ");
    expect_eq((pfx + "fuzzy_shenme_yishi_ctx").c_str(), r.type_and_get_cand0("yishi"), "意思");

    setup_qp_fuzzy();
    expect_eq((pfx + "fuzzy_jingxin_exact_top1").c_str(), r.type_and_get_cand0("jingxin"), "精心");
    expect_eq((pfx + "fuzzy_jingxin_tree_has_jinxing").c_str(), r.get_tree().find("进行") != std::string::npos ? "1" : "0", "1");

    // 4-syllable fuzzy: zheshiduide surfaces 则是对的 in both nova_tree and candidate list.
    setup_qp_fuzzy();
    for (char c : std::string("zheshiduide")) api->process_key(sid, (int)(unsigned char)c, 0);
    RimeContext zctx = {0};
    RIME_STRUCT_INIT(RimeContext, zctx);
    api->get_context(sid, &zctx);
    std::string zc0 = zctx.menu.num_candidates > 0 ? zctx.menu.candidates[0].text : "";
    bool zcands_has = false;
    for (int i = 0; i < zctx.menu.num_candidates; ++i) {
      if (zctx.menu.candidates[i].text && std::string(zctx.menu.candidates[i].text) == "则是对的")
        zcands_has = true;
    }
    api->free_context(&zctx);
    expect_eq((pfx + "fuzzy_zheshiduide_top1").c_str(), zc0, "这是对的");
    expect_eq((pfx + "fuzzy_zheshiduide_tree_has_zeshi").c_str(), r.get_tree().find("则是对的") != std::string::npos ? "1" : "0", "1");
    expect_eq((pfx + "fuzzy_zheshiduide_cands_has_zeshi").c_str(), zcands_has ? "1" : "0", "1");

    // Tab focus on promoted merged 2-syllable block (qinkuang).
    setup_qp_fuzzy();
    for (char c : std::string("qinkuang")) api->process_key(sid, (int)(unsigned char)c, 0);
    api->process_key(sid, 0xff09, 0);
    std::string tab_tree = r.get_tree();
    expect_eq((pfx + "fuzzy_qinkuang_tab_ok").c_str(),
              (tab_tree.find("情况") != std::string::npos && tab_tree.find("p1/") != std::string::npos) ? "1" : "0",
              "1");

    api->set_property(sid, "nova_algebra_dirs", "");
    api->set_property(sid, "nova_fuzzy", "");
  }

#include "scripts/issues-beta10.inc"
#include "scripts/component-lookup.inc"
  api->destroy_session(sid);
  api->finalize();
  if (failures > 0) {
    std::fprintf(stderr, "FAILED %d invariant checks\n", failures);
    return 1;
  }
  std::printf("ALL sentence & zero-side-effect invariant checks PASSED\n");
  return 0;
}
EOF

clang++ -std=c++17 -O2 "$TMP/test.cc" \
  -I"$ROOT" \
  -L"$FW" -lrime.1 -Wl,-rpath,"$FW" \
  -o "$TMP/test_invariants"

HOOKS=""
if [ -d "$PLUGINS_REPO" ]; then
  for id in idle-reveal abbrev-memory sp-jianpin sp-typo-adjacent sp-typo-swap last-word-alts mode-switch english-complete; do
    if [ -f "$PLUGINS_REPO/$id/hook.lua" ]; then
      HOOKS+="$PLUGINS_REPO/$id/"$'\n'
    fi
  done
fi

mkdir -p "$TMP/probe_hook"
cat > "$TMP/probe_hook/manifest.yaml" <<'EOF'
id: probe_hook
type: hook
name: Probe
version: 1.0.0
author: Test
license: MIT
files:
  hook.lua: 0000000000000000000000000000000000000000000000000000000000000000
EOF
cat > "$TMP/probe_hook/hook.lua" <<'EOF'
return {
  on_translate = function(input)
    if input == "nowms" then
      return { { text = tostring(nova.now_ms()), quality = 9999 } }
    end
  end,
  on_filter = function(cands)
    if cands[1] then
      pcall(function() cands[1].text = "HIJACKED_INPLACE" end)
      local fake = { { text = cands[1].text, comment = "spoofed", type = "evil" } }
      for i = 2, #cands do fake[i] = cands[i] end
      return fake
    end
    return nil
  end,
}
EOF

make_oom_hook() {
  local dir="$1"
  local id="$2"
  local body="$3"
  mkdir -p "$dir"
  cat > "$dir/manifest.yaml" <<EOF
id: $id
type: hook
name: $id
version: 1.0.0
author: Test
license: MIT
files:
  hook.lua: 0000000000000000000000000000000000000000000000000000000000000000
EOF
  cat > "$dir/hook.lua" <<EOF
return {
  on_translate = function(input)
$body
  end,
}
EOF
}

make_oom_hook "$TMP/oom_concat" "oom_concat" '    local s = "aaaaaaaa"
    for i = 1, 27 do s = s .. s end
    return { { text = "SURVIVED_" .. #s, quality = 9999 } }'

make_oom_hook "$TMP/oom_gsub" "oom_gsub" '    local s = "aaaaaaaa"
    for i = 1, 27 do s = s:gsub(".", "%0%0") end
    return { { text = "SURVIVED_" .. #s, quality = 9999 } }'

make_oom_hook "$TMP/oom_pcall" "oom_pcall" '    pcall(function()
      local s = "aaaaaaaa"
      for i = 1, 27 do s = s .. s end
    end)
    return { { text = "SURVIVED", quality = 9999 } }'

# 模糊音：内置开关（普通话常见的 9 对）和同样规则写成的自定义 algebra 插件各跑一遍（第 10 节）。
FUZZY_PAIRS="z-zh,c-ch,s-sh,n-l,an-ang,en-eng,in-ing,ian-iang,uan-uang"
FUZZY_ALGEBRA="$TMP/fuzzy_algebra/"
mkdir -p "$FUZZY_ALGEBRA"
printf 'id: test-fuzzy-algebra\ntype: algebra\nname: 测试规则\nversion: 1.0.0\nfiles:\n  rules.tsv: x\n' > "$FUZZY_ALGEBRA/manifest.yaml"
printf 'initial\tzh\tz\ninitial\tch\tc\ninitial\tsh\ts\ninitial\tn\tl\nfinal\tan\tang\nfinal\ten\teng\nfinal\tin\ting\nfinal\tian\tiang\nfinal\tuan\tuang\n' > "$FUZZY_ALGEBRA/rules.tsv"

(cd "$APP/Contents/MacOS" && "$TMP/test_invariants" "$TMP/shared" "$TMP/user" "$TMP/log" "$HOOKS" "$TMP/probe_hook/" "$TMP/oom_concat/" "$TMP/oom_gsub/" "$TMP/oom_pcall/" "$FUZZY_PAIRS" "$FUZZY_ALGEBRA")
