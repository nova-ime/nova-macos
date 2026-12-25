// Native C++ Nova-1 Large / Ultra scorer reusing nova-macos/nova-lm TreeLM directly.
#pragma once

#include "mixed_tokenizer.h"
#include "tree_lm.h"
#include <cmath>
#include <cstdio>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <psapi.h>
#else
#include <sys/resource.h>
#endif
#include <utility>
#include <vector>

namespace nova_voice {

// UTF-8 codepoint helpers for plain() normalization and char-length slicing
inline std::vector<uint32_t> utf8_decode(const std::string &s) {
  std::vector<uint32_t> out;
  out.reserve(s.size());
  for (size_t i = 0; i < s.size();) {
    unsigned char c = static_cast<unsigned char>(s[i]);
    uint32_t cp = 0;
    if (c < 0x80) { cp = c; i += 1; }
    else if ((c & 0xE0) == 0xC0 && i + 1 < s.size()) {
      cp = ((c & 0x1F) << 6) | (static_cast<unsigned char>(s[i + 1]) & 0x3F); i += 2;
    } else if ((c & 0xF0) == 0xE0 && i + 2 < s.size()) {
      cp = ((c & 0x0F) << 12) | ((static_cast<unsigned char>(s[i + 1]) & 0x3F) << 6) |
           (static_cast<unsigned char>(s[i + 2]) & 0x3F); i += 3;
    } else if ((c & 0xF8) == 0xF0 && i + 3 < s.size()) {
      cp = ((c & 0x07) << 18) | ((static_cast<unsigned char>(s[i + 1]) & 0x3F) << 12) |
           ((static_cast<unsigned char>(s[i + 2]) & 0x3F) << 6) |
           (static_cast<unsigned char>(s[i + 3]) & 0x3F); i += 4;
    } else { ++i; continue; }
    out.push_back(cp);
  }
  return out;
}

inline void utf8_push(uint32_t cp, std::string &out) {
  if (cp < 0x80) out.push_back(static_cast<char>(cp));
  else if (cp < 0x800) {
    out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  } else if (cp < 0x10000) {
    out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  } else {
    out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  }
}

inline bool is_punct_or_space(uint32_t cp) {
  if (cp <= 0x20 || cp == 0x7F || cp == 0x3000 || cp == 0x00A0) return true;
  if ((cp >= 0x21 && cp <= 0x2F) || (cp >= 0x3A && cp <= 0x40) ||
      (cp >= 0x5B && cp <= 0x60) || (cp >= 0x7B && cp <= 0x7E)) return true;
  // CJK & general punctuation ranges
  if ((cp >= 0x2000 && cp <= 0x206F) || (cp >= 0x3001 && cp <= 0x303F) ||
      (cp >= 0xFE10 && cp <= 0xFE6F) || (cp >= 0xFF01 && cp <= 0xFF0F) ||
      (cp >= 0xFF1A && cp <= 0xFF20) || (cp >= 0xFF3B && cp <= 0xFF40) ||
      (cp >= 0xFF5B && cp <= 0xFF65)) return true;
  return false;
}

// Equivalent to adaptive.plain(text): fullwidth ASCII->halfwidth, lowercase, strip space & punct.
inline std::vector<uint32_t> plain_cps(const std::string &s) {
  auto cps = utf8_decode(s);
  std::vector<uint32_t> out;
  out.reserve(cps.size());
  for (uint32_t cp : cps) {
    if (cp >= 0xFF01 && cp <= 0xFF5E) cp -= 0xFEE0;  // NFKC fullwidth ASCII
    if (cp >= 'A' && cp <= 'Z') cp = cp - 'A' + 'a';
    if (is_punct_or_space(cp)) continue;
    out.push_back(cp);
  }
  return out;
}

inline std::string utf8_encode(const std::vector<uint32_t> &cps, size_t start = 0, size_t count = std::string::npos) {
  std::string out;
  size_t end = (count == std::string::npos) ? cps.size() : std::min(cps.size(), start + count);
  for (size_t i = start; i < end; ++i) utf8_push(cps[i], out);
  return out;
}

inline double peak_mib() {
#ifdef _WIN32
  PROCESS_MEMORY_COUNTERS pmc{};
  if (GetProcessMemoryInfo(GetCurrentProcess(), &pmc, sizeof(pmc))) {
    return static_cast<double>(pmc.PeakWorkingSetSize) / 1048576.0;
  }
  return 0.0;
#else
  struct rusage ru {};
  getrusage(RUSAGE_SELF, &ru);
  return static_cast<double>(ru.ru_maxrss) / 1048576.0;
#endif
}

struct Decision {
  bool use_alt = false;
  std::string reason = "保留主稿";
  double peak = 0.0;
  std::string text;  // Non-empty when local diff-span fusion merges a subset of spans
};

class LMScorer {
 public:
  explicit LMScorer(std::string backends_dir = "", std::string large_path = "large.gguf",
                    std::string ultra_path = "ultra.gguf")
      : backends_(std::move(backends_dir)),
        large_path_(std::move(large_path)),
        ultra_path_(std::move(ultra_path)) {}

  std::string model_path(bool ultra) const { return ultra ? ultra_path_ : large_path_; }

  bool score_batch(const std::string &path, const std::vector<std::string> &texts,
                   std::vector<double> &out_scores) {
    if (texts.size() < 2 || texts.size() > 16) return false;
    std::lock_guard<std::mutex> lk(mu_);
    if (lm_ && loaded_ != path) {
      lm_.reset();
      tok_.reset();
      loaded_.clear();
    }
    if (!lm_) {
      auto model = std::make_unique<nova_lm::TreeLM>();
      // 8 threads, cap 512, repack=false, gpu=false, use_mmap=false (saves ~90 MiB RSS).
      if (!model->load(path, 8, 512, backends_, false, false, false, false, false)) return false;
      tok_ = std::make_unique<nova_lm::MixedTokenizer>(path);
      lm_ = std::move(model);
      loaded_ = path;
    }

    using Edge = std::pair<int, int>;
    lm_->truncate(0);
    int start = lm_->add(-1, tok_->root_token_id());
    if (start < 0) return false;
    for (auto id : tok_->encode("\n")) {
      start = lm_->add(start, id);
      if (start < 0) return false;
    }
    std::map<Edge, int> shared;
    std::vector<std::vector<Edge>> paths(texts.size());
    for (size_t i = 0; i < texts.size(); ++i) {
      int parent = start;
      auto ids = tok_->encode(texts[i]);
      if (ids.empty()) return false;
      for (size_t j = 0; j < ids.size(); ++j) {
        Edge key{parent, ids[j]};
        paths[i].push_back(key);
        if (j + 1 == ids.size()) break;
        auto [it, is_new] = shared.emplace(key, -1);
        if (is_new) it->second = lm_->add(parent, ids[j]);
        parent = it->second;
        if (parent < 0) return false;
      }
    }
    lm_->flush();
    out_scores.assign(texts.size(), 0.0);
    for (size_t i = 0; i < texts.size(); ++i) {
      double tot = 0.0;
      for (auto [node, id] : paths[i]) tot += lm_->logp(node, id);
      if (!std::isfinite(tot)) return false;
      out_scores[i] = tot;
    }
    lm_->truncate(0);
    return true;
  }

  Decision decide(const std::string &raw, const std::string &alt,
                  const std::string &left, const std::string &right, bool ultra) {
    auto a = plain_cps(raw);
    auto b = plain_cps(alt);
    if (a.empty() || b.empty() || a == b) {
      return {false, "保留主稿", peak_mib(), ""};
    }
    auto l = plain_cps(left);
    auto r = plain_cps(right);
    size_t l_start = l.size() > 32 ? l.size() - 32 : 0;
    size_t r_len = std::min<size_t>(16, r.size());

    size_t len0 = (l.size() - l_start) + a.size() + r_len;
    size_t len1 = (l.size() - l_start) + b.size() + r_len;
    if (std::max(len0, len1) > 120) {
      return {false, "超长，保留主稿", peak_mib(), ""};
    }

    std::string l_str = utf8_encode(l, l_start);
    std::string r_str = utf8_encode(r, 0, r_len);
    std::string n0 = l_str + utf8_encode(a) + r_str;
    std::string n1 = l_str + utf8_encode(b) + r_str;

    std::vector<double> scores;
    const std::string weights = model_path(ultra);
    if (!score_batch(weights, {n0, n1}, scores)) {
      throw std::runtime_error("scoring unavailable");
    }
    double delta = (scores[1] / static_cast<double>(len1) - scores[0] / static_cast<double>(len0)) *
                   static_cast<double>(len0);
    if (!std::isfinite(delta)) throw std::runtime_error("non-finite score");
    char buf[64];
    std::snprintf(buf, sizeof(buf), "分差 %+.2f", delta);
    return {delta > 3.0, buf, peak_mib(), ""};
  }

 private:
  std::string backends_;
  std::string large_path_;
  std::string ultra_path_;
  std::mutex mu_;
  std::string loaded_;
  std::unique_ptr<nova_lm::MixedTokenizer> tok_;
  std::unique_ptr<nova_lm::TreeLM> lm_;
};

}  // namespace nova_voice
