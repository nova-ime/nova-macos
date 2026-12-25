// NovaVoiceEngine: standalone native C++17 voice engine for Nova IME.
// Zero Python, zero sherpa_onnx, zero re2/abseil. Only links libonnxruntime + libggml.
#include "json_mini.h"
#include "lm_scorer.h"
#include "local_rerank.h"
#include "polish.h"
#include "sensevoice.h"
#include "vad.h"
#include "xasr.h"

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <future>
#include <string>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#else
#include <unistd.h>
#endif
#include <vector>

using namespace nova_voice;

namespace {

constexpr int kRate = 16000;
constexpr int64_t kLimit = 30 * kRate;

double now_ms() {
  using clk = std::chrono::steady_clock;
  return std::chrono::duration<double, std::milli>(clk::now().time_since_epoch()).count();
}

void send_json(const Json &j) {
  std::string line = j.dump();
  line.push_back('\n');
  std::fwrite(line.data(), 1, line.size(), stdout);
  std::fflush(stdout);
}

bool read_exact(void *dst, size_t bytes) {
  size_t got = 0;
  char *p = static_cast<char *>(dst);
  while (got < bytes) {
    size_t n = std::fread(p + got, 1, bytes - got, stdin);
    if (n == 0) return false;
    got += n;
  }
  return true;
}

bool read_header_line(std::string &out) {
  out.clear();
  int ch = 0;
  while ((ch = std::fgetc(stdin)) != EOF) {
    if (ch == '\n') return true;
    out.push_back(static_cast<char>(ch));
    if (out.size() > 16384) return false;
  }
  return false;
}

bool has_ctrl_char(const std::string &s) {
  for (unsigned char c : s) if (c < 32) return true;
  return false;
}

double load_threshold(const std::string &path) {
  std::ifstream f(path);
  if (!f) return 0.7818697541952133;
  std::string body((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
  auto j = Json::parse(body);
  return j.at("threshold").num;
}

#define NOVA_CHECK(cond) do { if (!(cond)) { std::fprintf(stderr, "FAIL: %s (%s:%d)\n", #cond, __FILE__, __LINE__); return 1; } } while (0)

int run_self_test(Ort::Env &env, const std::string &punct_path, const std::string &charmap_path) {
  NOVA_CHECK(NativePolish::clean_disfluency("我们我们今天开会") == "我们今天开会");
  NOVA_CHECK(NativePolish::clean_disfluency("周三不对周四下午开会") == "周四下午开会");
  NOVA_CHECK(NativePolish::clean_disfluency("延迟控制在五百毫秒不对三百毫秒以内") == "延迟控制在三百毫秒以内");
  NOVA_CHECK(NativePolish::clean_disfluency("至少五百毫秒不对三百毫秒") == "至少五百毫秒不对三百毫秒");
  NOVA_CHECK(NativePolish::clean_disfluency("原话是周三不对周四") == "原话是周三不对周四");

  NOVA_CHECK(NativePolish::format_numbers("二零二六年十二月二十二号") == "2026年12月22号");
  NOVA_CHECK(NativePolish::format_numbers("降低了百分之二十，误差百分之零点五") == "降低了20%，误差0.5%");
  NOVA_CHECK(NativePolish::format_numbers("周四下午三点半开会，十点十五分结束") == "周四下午3:30开会，10:15结束");
  NOVA_CHECK(NativePolish::format_numbers("延迟三百毫秒以内，内存一点八G，预算一千二百元") == "延迟300毫秒以内，内存1.8G，预算1200元");
  NOVA_CHECK(NativePolish::format_numbers("我觉得有点慢，等一会儿一起看一下，一般没问题") == "我觉得有点慢，等一会儿一起看一下，一般没问题");
  NOVA_CHECK(NativePolish::format_numbers("原话是五百毫秒，不要改") == "原话是五百毫秒，不要改");

  NativePolish pol(env, punct_path);
  auto r = pol.polish({"我们我们今天主要讨论一下语音输入法的内存占用", "你觉得五百毫秒不对三百毫秒以内可以接受吗"}, true);
  NOVA_CHECK(r.text.find("我们我们") == std::string::npos);
  NOVA_CHECK(r.text.find("300毫秒") != std::string::npos);
  NOVA_CHECK(r.text.find("500") == std::string::npos);
  if (std::filesystem::is_regular_file(punct_path)) {
    NOVA_CHECK(r.text.find("，") != std::string::npos);
    NOVA_CHECK(r.text.size() >= 3 && r.text.compare(r.text.size() - 3, 3, "？") == 0);
  }

  auto spans = compute_diff_spans(utf8_decode("我们测试模胡音和另一个词"), utf8_decode("我们测试模糊音和另二个词"));
  NOVA_CHECK(spans.size() == 2);

  if (std::filesystem::is_regular_file(charmap_path)) {
    PinyinTable py;
    NOVA_CHECK(py.load(charmap_path, ""));
    auto vocab = split_custom_terms("星语 词块 翻页 模糊音 简拼");
    NOVA_CHECK(retrieve_hotwords(utf8_decode("聚焦一块之后按逗号和句号翻译"), vocab, py, 8).size() == 2);
    NOVA_CHECK(retrieve_hotwords(utf8_decode("聚焦1块之后版本1.0.6"), vocab, py, 8).empty());
    auto conflict_vocab = split_custom_terms("星语 星宇");
    auto r_conf = retrieve_hotwords(utf8_decode("这是星雨输入法"), conflict_vocab, py, 8);
    NOVA_CHECK(r_conf.size() == 1 && r_conf[0].cands.size() == 2);
  }
  std::printf("PASS: NovaVoiceEngine zero-dep C++ self-test (%.2f ms): %s\n", r.ms, r.text.c_str());
  return 0;
}

}  // namespace

int main(int argc, char **argv) {
#ifdef _WIN32
  _setmode(_fileno(stdin), _O_BINARY);
  _setmode(_fileno(stdout), _O_BINARY);
#endif
  namespace fs = std::filesystem;
  std::string models_dir = ".";
  std::string ggml_backends;
  std::string charmap_path;
  std::string near_path;
  std::string lm_large;
  std::string lm_ultra;
  bool self_test = false;

  for (int i = 1; i < argc; ++i) {
    std::string a = argv[i];
    auto next = [&]() -> std::string { return (i + 1 < argc) ? argv[++i] : ""; };
    if (a == "--self-test") self_test = true;
    else if (a == "--models-dir") models_dir = next();
    else if (a == "--ggml-backends") ggml_backends = next();
    else if (a == "--charmap") charmap_path = next();
    else if (a == "--near") near_path = next();
    else if (a == "--lm-large") lm_large = next();
    else if (a == "--lm-ultra") lm_ultra = next();
  }

  auto join_m = [&](const std::string &rel) { return (fs::path(models_dir) / rel).string(); };
  if (charmap_path.empty()) charmap_path = join_m("charmap.tsv");
  if (near_path.empty()) near_path = join_m("near.json");
  if (lm_large.empty()) lm_large = join_m("large.gguf");
  if (lm_ultra.empty()) lm_ultra = join_m("ultra.gguf");

  Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "nova_voice");
  if (self_test) {
    return run_self_test(env, join_m("punct-ct.slim.onnx"), charmap_path);
  }

  try {
    const double threshold = load_threshold(join_m("route12.json"));
    const bool has_large = fs::is_regular_file(lm_large);
    SileroVAD vad(env, join_m("silero_vad.onnx"));
    SenseVoice sv(env, join_m("model.int8.onnx"), join_m("tokens.txt"), 2);
    NativeXASR xasr(env, join_m("x"), 4);
    LMScorer scorer(ggml_backends, lm_large, lm_ultra);
    NativePolish polisher(env, join_m("punct-ct.slim.onnx"));
    PinyinTable pinyin;
    pinyin.load(charmap_path, near_path);

    Json ready = Json::obj_v();
    ready.obj["ready"] = Json::bool_v(true);
    ready.obj["large"] = Json::bool_v(has_large);
    ready.obj["native"] = Json::bool_v(true);
    send_json(ready);

    std::string header_line;
    while (read_header_line(header_line)) {
      Json opts;
      try {
        opts = Json::parse(header_line);
        if (opts.type != Json::Object) throw std::runtime_error("header");
      } catch (...) {
        Json err = Json::obj_v();
        err.obj["error"] = Json::str_v("protocol");
        send_json(err);
        return 0;
      }

      try {
        if (opts.has("preencode")) {
          int64_t n = opts.get_int("preencode", -1);
          if (n < 0 || n > kLimit) throw std::runtime_error("protocol");
          std::vector<float> buf(static_cast<size_t>(n));
          if (n > 0 && !read_exact(buf.data(), static_cast<size_t>(n) * 4)) {
            Json err = Json::obj_v(); err.obj["error"] = Json::str_v("protocol"); send_json(err); return 0;
          }
          bool reset = false;
          if (opts.has("reset")) {
            const auto &rv = opts.at("reset");
            reset = (rv.type == Json::Bool) ? rv.b : (rv.num != 0);
          }
          Json res = Json::obj_v();
          res.obj["ok"] = Json::bool_v(xasr.preencode(buf.data(), buf.size(), reset));
          send_json(res);
          continue;
        }

        if (opts.has("semantic")) {
          const auto &s = opts.at("semantic");
          auto vocab = split_custom_terms(s.get_str("custom"));
          auto d = decide_local(
              s.get_str("raw"), s.get_str("alt"),
              s.get_str("left"), s.get_str("right"),
              s.get_bool("ultra", false), scorer, vocab, pinyin);
          Json res = Json::obj_v();
          res.obj["useAlt"] = Json::bool_v(d.use_alt);
          res.obj["reason"] = Json::str_v(d.reason);
          res.obj["peak"] = Json::num_v(d.peak);
          if (!d.text.empty()) res.obj["text"] = Json::str_v(d.text);
          send_json(res);
          continue;
        }

        if (opts.has("polish")) {
          const auto &p = opts.at("polish");
          std::vector<std::string> parts;
          if (p.has("parts") && p.at("parts").type == Json::Array) {
            for (const auto &el : p.at("parts").arr) {
              if (el.type == Json::String) parts.push_back(el.str);
            }
          }
          auto r = polisher.polish(parts, p.get_bool("final", false));
          Json res = Json::obj_v();
          res.obj["text"] = Json::str_v(r.text);
          res.obj["ms"] = Json::num_v(r.ms);
          res.obj["peak"] = Json::num_v(r.peak);
          send_json(res);
          continue;
        }

        int64_t n = opts.get_int("samples", -1);
        if (n < 1 || n > kLimit) {
          Json err = Json::obj_v(); err.obj["error"] = Json::str_v("protocol"); send_json(err); return 0;
        }
        std::vector<float> audio(static_cast<size_t>(n));
        if (!read_exact(audio.data(), static_cast<size_t>(n) * 4)) {
          Json err = Json::obj_v(); err.obj["error"] = Json::str_v("protocol"); send_json(err); return 0;
        }

        const double t_start = now_ms();
        bool finite = true;
        for (float v : audio) if (!std::isfinite(v)) { finite = false; break; }
        if (!finite) { Json e = Json::obj_v(); e.obj["error"] = Json::str_v("audio"); send_json(e); continue; }
        if (audio.size() < 2400) { Json e = Json::obj_v(); e.obj["error"] = Json::str_v("short"); send_json(e); continue; }
        if (opts.get_bool("vad", true) && !vad.has_speech(audio.data(), audio.size())) {
          xasr.reset_stream();
          Json e = Json::obj_v(); e.obj["error"] = Json::str_v("silent"); send_json(e); continue;
        }
        const double t_vad = now_ms();

        const bool is_tail = opts.get_bool("tail", false);
        const bool use_stream = opts.get_bool("streamX", false);
        const std::string pend_raw = opts.get_str("pendingRaw");
        const std::string pend_alt = opts.get_str("pendingAlt");
        const std::string pend_left = opts.get_str("pendingLeft");
        const std::string custom_str = opts.get_str("custom");
        const bool has_pending = !pend_raw.empty() && !pend_alt.empty();
        const bool ultra = opts.get_bool("ultra", false);

        const bool speculative = is_tail && xasr.is_loaded() && xasr.available();
        std::atomic<bool> cancel{false};
        std::future<std::string> fut_alt;
        if (speculative) {
          fut_alt = std::async(std::launch::async, [&]() {
            return xasr.recognize(audio.data(), audio.size(), &cancel, use_stream);
          });
        }

        auto sv_res = sv.recognize_literal(audio.data(), audio.size());
        if (plain_cps(sv_res.raw).empty()) {
          cancel.store(true, std::memory_order_release);
          if (fut_alt.valid()) { try { (void)fut_alt.get(); } catch (...) {} }
          xasr.reset_stream();
          Json e = Json::obj_v(); e.obj["error"] = Json::str_v("empty"); send_json(e); continue;
        }

        const bool routed = sv_res.entropy >= threshold;
        std::future<Decision> fut_prev;
        if (has_pending && has_large) {
          auto raw_cps = utf8_decode(sv_res.raw);
          std::string right16 = utf8_encode(raw_cps, 0, 16);
          auto vocab = split_custom_terms(custom_str);
          fut_prev = std::async(std::launch::async, [&, right16, vocab]() {
            return decide_local(pend_raw, pend_alt, pend_left, right16, ultra, scorer, vocab, pinyin);
          });
        }

        std::string alt_text, compare_err;
        if (routed && xasr.available()) {
          try {
            std::string cand = fut_alt.valid()
                                   ? fut_alt.get()
                                   : xasr.recognize(audio.data(), audio.size(), nullptr, use_stream);
            if (plain_cps(cand).empty() || utf8_decode(cand).size() > 400 || has_ctrl_char(cand)) {
              throw std::runtime_error("invalid alt");
            }
            alt_text = std::move(cand);
          } catch (...) {
            compare_err = "第二路不可用，保留主稿";
          }
        } else {
          cancel.store(true, std::memory_order_release);
          if (fut_alt.valid()) { try { (void)fut_alt.get(); } catch (...) {} }
          xasr.reset_stream();
        }

        bool have_prev_sel = false;
        Decision prev_sel;
        if (fut_prev.valid()) {
          try { prev_sel = fut_prev.get(); have_prev_sel = true; } catch (...) {}
        }

        const double t_end = now_ms();
        Json res = Json::obj_v();
        res.obj["raw"] = Json::str_v(sv_res.raw);
        res.obj["picked"] = Json::str_v(sv_res.raw);
        res.obj["corrected"] = Json::str_v(sv_res.raw);
        res.obj["final"] = Json::str_v(sv_res.raw);
        res.obj["status"] = Json::str_v(compare_err.empty() ? "single" : "fallback");
        res.obj["uncertainty"] = Json::num_v(sv_res.entropy);
        res.obj["routed"] = Json::bool_v(routed);
        if (!alt_text.empty()) res.obj["alternate"] = Json::str_v(alt_text);
        if (!compare_err.empty()) res.obj["compareError"] = Json::str_v(compare_err);
        if (have_prev_sel) {
          Json ps = Json::obj_v();
          ps.obj["useAlt"] = Json::bool_v(prev_sel.use_alt);
          ps.obj["reason"] = Json::str_v(prev_sel.reason);
          ps.obj["peak"] = Json::num_v(prev_sel.peak);
          if (!prev_sel.text.empty()) ps.obj["text"] = Json::str_v(prev_sel.text);
          res.obj["prevSelection"] = std::move(ps);
        }
        res.obj["candidates"] = Json::num_v(1);
        res.obj["duration"] = Json::num_v(static_cast<double>(audio.size()) / kRate);
        res.obj["vadMS"] = Json::num_v(t_vad - t_start);
        res.obj["asrMS"] = Json::num_v(t_end - t_vad);
        res.obj["lmMS"] = Json::num_v(0);
        res.obj["editMS"] = Json::num_v(0);
        res.obj["totalMS"] = Json::num_v(t_end - t_start);
        res.obj["peakMiB"] = Json::num_v(peak_mib());
        send_json(res);
      } catch (...) {
        Json e = Json::obj_v(); e.obj["error"] = Json::str_v("inference"); send_json(e);
      }
    }
    return 0;
  } catch (const std::exception &e) {
    std::fprintf(stderr, "NovaVoiceEngine fatal: %s\n", e.what());
    return 1;
  }
}
