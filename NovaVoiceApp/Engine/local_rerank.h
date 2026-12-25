// Local diff-span dual-ASR fusion + dynamic draft pinyin/near-sound retrieval (top 3-8 words)
// with homophone & version-number conflict isolation.
#pragma once

#include "json_mini.h"
#include "lm_scorer.h"
#include "polish.h"
#include <algorithm>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <map>
#include <set>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

namespace nova_voice {

struct DiffSpan {
  size_t a_l = 0, a_r = 0;
  size_t b_l = 0, b_r = 0;
};

// Exact UTF-8 codepoint LCS diff spans; merges spans separated by <= 1 identical char.
inline std::vector<DiffSpan> compute_diff_spans(const std::vector<uint32_t> &a,
                                                const std::vector<uint32_t> &b) {
  const size_t n = a.size(), m = b.size();
  std::vector<uint16_t> dp((n + 1) * (m + 1), 0);
  auto at = [&](size_t i, size_t j) -> uint16_t & { return dp[i * (m + 1) + j]; };
  for (size_t i = n; i-- > 0;) {
    for (size_t j = m; j-- > 0;) {
      if (a[i] == b[j]) at(i, j) = static_cast<uint16_t>(at(i + 1, j + 1) + 1);
      else at(i, j) = std::max(at(i + 1, j), at(i, j + 1));
    }
  }
  std::vector<std::pair<size_t, size_t>> anchors;
  size_t i = 0, j = 0;
  while (i < n && j < m) {
    if (a[i] == b[j]) {
      anchors.emplace_back(i, j);
      ++i; ++j;
    } else if (at(i + 1, j) >= at(i, j + 1)) {
      ++i;
    } else {
      ++j;
    }
  }
  anchors.emplace_back(n, m);

  std::vector<DiffSpan> raw;
  size_t pa = 0, pb = 0;
  for (auto [na, nb] : anchors) {
    if (na > pa || nb > pb) raw.push_back({pa, na, pb, nb});
    pa = na + 1;
    pb = nb + 1;
  }
  // Merge adjacent diff spans separated by <= 1 identical char so multi-char words stay intact
  std::vector<DiffSpan> merged;
  for (const auto &s : raw) {
    if (!merged.empty() && s.a_l - merged.back().a_r <= 1 && s.b_l - merged.back().b_r <= 1) {
      merged.back().a_r = s.a_r;
      merged.back().b_r = s.b_r;
    } else {
      merged.push_back(s);
    }
  }
  return merged;
}

class PinyinTable {
 public:
  bool load(const std::string &charmap_path, const std::string &near_path) {
    std::ifstream cf(charmap_path);
    if (!cf) return false;
    std::string line;
    while (std::getline(cf, line)) {
      auto tab = line.find('\t');
      if (tab == std::string::npos || tab < 2) continue;
      uint16_t syl = pack_syl(line[0], line[1]);
      auto cps = utf8_decode(line.substr(tab + 1));
      for (uint32_t cp : cps) {
        auto &v = char_to_syls_[cp];
        if (std::find(v.begin(), v.end(), syl) == v.end()) v.push_back(syl);
      }
    }
    std::ifstream nf(near_path);
    if (nf) {
      std::string body((std::istreambuf_iterator<char>(nf)), std::istreambuf_iterator<char>());
      try {
        auto j = Json::parse(body);
        if (j.type == Json::Array) {
          for (const auto &pair : j.arr) {
            if (pair.type == Json::Array && pair.arr.size() == 2 &&
                pair.arr[0].str.size() >= 2 && pair.arr[1].str.size() >= 2) {
              uint16_t s1 = pack_syl(pair.arr[0].str[0], pair.arr[0].str[1]);
              uint16_t s2 = pack_syl(pair.arr[1].str[0], pair.arr[1].str[1]);
              near_pairs_.insert((static_cast<uint32_t>(s1) << 16) | s2);
              near_pairs_.insert((static_cast<uint32_t>(s2) << 16) | s1);
            }
          }
        }
      } catch (...) {}
    }
    return !char_to_syls_.empty();
  }

  bool loaded() const { return !char_to_syls_.empty(); }

  bool exact_char(uint32_t a, uint32_t b) const {
    if (a == b) return true;
    auto ia = char_to_syls_.find(a), ib = char_to_syls_.find(b);
    if (ia == char_to_syls_.end() || ib == char_to_syls_.end()) return false;
    for (uint16_t sa : ia->second) {
      for (uint16_t sb : ib->second) if (sa == sb) return true;
    }
    return false;
  }

  bool near_char(uint32_t a, uint32_t b) const {
    if (exact_char(a, b)) return true;
    auto ia = char_to_syls_.find(a), ib = char_to_syls_.find(b);
    if (ia == char_to_syls_.end() || ib == char_to_syls_.end()) return false;
    for (uint16_t sa : ia->second) {
      for (uint16_t sb : ib->second) {
        if (near_pairs_.count((static_cast<uint32_t>(sa) << 16) | sb)) return true;
        // Same initial or same final in 2-letter ZRM syllable (e.g. fanye/fanyi, cikuai/yikuai)
        if ((sa >> 8) == (sb >> 8) || (sa & 0xFF) == (sb & 0xFF)) return true;
      }
    }
    return false;
  }

 private:
  static uint16_t pack_syl(char a, char b) {
    return static_cast<uint16_t>((static_cast<unsigned char>(a) << 8) | static_cast<unsigned char>(b));
  }
  std::unordered_map<uint32_t, std::vector<uint16_t>> char_to_syls_;
  std::unordered_set<uint32_t> near_pairs_;
};

struct RetrievedSpan {
  size_t start = 0, end = 0;  // codepoint offsets in draft
  struct Cand {
    std::string word;
    int tier = 0;  // 0 = exact homophone, 1 = near-sound (1 char diff)
  };
  std::vector<Cand> cands;
};

struct RerankOutput {
  std::string text;
  std::vector<std::string> retrieved;
  int applied = 0;
};

// Retrieve up to max_words (default 8) phonetically matching custom terms from draft,
// isolating version numbers / digits and grouping colliding homophones on the same span.
inline std::vector<RetrievedSpan> retrieve_hotwords(
    const std::vector<uint32_t> &draft_cps,
    const std::vector<std::string> &vocab,
    const PinyinTable &py,
    size_t max_words = 8) {
  if (!py.loaded() || draft_cps.empty() || vocab.empty()) return {};

  auto is_version_or_digit = [](uint32_t cp) {
    return (cp >= '0' && cp <= '9') || cp == '.' || cp == 'v' || cp == 'V';
  };

  std::map<std::pair<size_t, size_t>, RetrievedSpan> by_span;
  for (const auto &word : vocab) {
    auto wcps = utf8_decode(word);
    const size_t L = wcps.size();
    if (L < 2 || L > 12 || L > draft_cps.size()) continue;
    for (size_t i = 0; i + L <= draft_cps.size(); ++i) {
      // Version-number / digit isolation
      bool skip = false;
      bool identical = true;
      int non_exact = 0;
      for (size_t k = 0; k < L; ++k) {
        uint32_t dc = draft_cps[i + k], wc = wcps[k];
        if (is_version_or_digit(dc)) { skip = true; break; }
        if (dc != wc) identical = false;
        if (!py.exact_char(dc, wc)) {
          if (++non_exact > 1 || !py.near_char(dc, wc)) { skip = true; break; }
        }
      }
      if (skip || identical) continue;
      // Also guard adjacent digit (e.g. "v1.0" or "第1块")
      if (i > 0 && is_version_or_digit(draft_cps[i - 1])) continue;
      if (i + L < draft_cps.size() && is_version_or_digit(draft_cps[i + L])) continue;

      auto key = std::make_pair(i, i + L);
      auto &sp = by_span[key];
      sp.start = i;
      sp.end = i + L;
      bool dup = false;
      for (const auto &c : sp.cands) if (c.word == word) { dup = true; break; }
      if (!dup) sp.cands.push_back({word, non_exact});
    }
  }

  std::vector<RetrievedSpan> spans;
  spans.reserve(by_span.size());
  for (auto &[k, sp] : by_span) {
    std::sort(sp.cands.begin(), sp.cands.end(),
              [](const auto &x, const auto &y) { return x.tier < y.tier; });
    spans.push_back(std::move(sp));
  }
  // Prefer exact homophones (tier 0) and longer spans; cap total retrieved words <= max_words
  std::sort(spans.begin(), spans.end(), [](const RetrievedSpan &a, const RetrievedSpan &b) {
    int ta = a.cands.front().tier, tb = b.cands.front().tier;
    if (ta != tb) return ta < tb;
    size_t la = a.end - a.start, lb = b.end - b.start;
    if (la != lb) return la > lb;
    return a.start < b.start;
  });

  std::vector<RetrievedSpan> selected;
  size_t budget = 0;
  for (auto &sp : spans) {
    // Skip overlapping spans with already-selected higher-priority spans
    bool overlap = false;
    for (const auto &prev : selected) {
      if (sp.start < prev.end && prev.start < sp.end) { overlap = true; break; }
    }
    if (overlap) continue;
    if (budget + sp.cands.size() > max_words) {
      if (budget >= max_words) break;
      sp.cands.resize(max_words - budget);
    }
    budget += sp.cands.size();
    selected.push_back(std::move(sp));
  }
  std::sort(selected.begin(), selected.end(),
            [](const RetrievedSpan &a, const RetrievedSpan &b) { return a.start < b.start; });
  return selected;
}

inline std::vector<std::string> split_custom_terms(const std::string &custom) {
  std::vector<std::string> out;
  std::string cur;
  auto flush = [&]() {
    if (!cur.empty()) {
      auto cps = utf8_decode(cur);
      if (cps.size() >= 2 && cps.size() <= 12) out.push_back(cur);
      cur.clear();
    }
  };
  for (size_t i = 0; i < custom.size();) {
    unsigned char c = static_cast<unsigned char>(custom[i]);
    if (c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == ',') { flush(); ++i; }
    else if (i + 2 < custom.size() &&
             (custom.compare(i, 3, "，") == 0 || custom.compare(i, 3, "、") == 0)) {
      flush(); i += 3;
    } else {
      cur.push_back(custom[i++]);
    }
  }
  flush();
  return out;
}

// Rerank retrieved hotword spans locally with TreeLM (sharing prefix context!).
inline RerankOutput apply_hotword_rerank(
    const std::string &draft, const std::string &left, const std::string &right,
    const std::vector<std::string> &vocab, const PinyinTable &py,
    LMScorer &scorer, bool ultra) {
  RerankOutput out{draft, {}, 0};
  if (draft.empty() || vocab.empty() || NativePolish::has_contrast_guard(draft)) return out;

  auto dcps = utf8_decode(draft);
  auto spans = retrieve_hotwords(dcps, vocab, py, 8);
  if (spans.empty()) return out;

  for (const auto &sp : spans) {
    for (const auto &c : sp.cands) out.retrieved.push_back(c.word);
  }

  auto lcps = plain_cps(left);
  auto rcps = plain_cps(right);
  size_t l_start = lcps.size() > 32 ? lcps.size() - 32 : 0;
  std::string l_str = utf8_encode(lcps, l_start);
  std::string r_str = utf8_encode(rcps, 0, std::min<size_t>(16, rcps.size()));

  std::vector<uint32_t> cur = dcps;
  int64_t offset = 0;
  for (const auto &sp : spans) {
    size_t st = static_cast<size_t>(static_cast<int64_t>(sp.start) + offset);
    size_t en = static_cast<size_t>(static_cast<int64_t>(sp.end) + offset);
    std::string pre = utf8_encode(cur, 0, st);
    std::string orig = utf8_encode(cur, st, en - st);
    std::string suf = utf8_encode(cur, en);

    std::vector<std::string> hyps;
    std::vector<size_t> lens;
    hyps.push_back(l_str + pre + orig + suf + r_str);
    lens.push_back(utf8_decode(hyps.back()).size());
    for (const auto &c : sp.cands) {
      hyps.push_back(l_str + pre + c.word + suf + r_str);
      lens.push_back(utf8_decode(hyps.back()).size());
    }
    if (*std::max_element(lens.begin(), lens.end()) > 120) continue;

    std::vector<double> scores;
    if (!scorer.score_batch(scorer.model_path(ultra), hyps, scores)) continue;

    // Pick best candidate against orig; enforce conflict-isolation & anti-false-positive gates
    int best_idx = -1;
    double best_delta = -1e9, second_delta = -1e9;
    for (size_t j = 0; j < sp.cands.size(); ++j) {
      double d = (scores[j + 1] / static_cast<double>(lens[j + 1]) -
                  scores[0] / static_cast<double>(lens[0])) *
                 static_cast<double>(lens[0]);
      if (d > best_delta) { second_delta = best_delta; best_delta = d; best_idx = static_cast<int>(j); }
      else if (d > second_delta) { second_delta = d; }
    }
    if (best_idx < 0) continue;

    const auto &best_c = sp.cands[best_idx];
    const size_t wlen = sp.end - sp.start;
    bool accept = false;
    if (sp.cands.size() > 1) {
      // Homophone conflict: require strong LM win AND clear margin over runner-up
      accept = (best_delta > 3.0) && (best_delta - second_delta >= 1.5);
    } else if (best_c.tier == 0) {
      // Exact homophone single custom term
      accept = (wlen >= 3) ? (best_delta > -0.5) : (best_delta > 0.5);
    } else {
      // Near-sound single custom term: require clear contextual LM win
      accept = (best_delta > 1.5);
    }
    if (accept) {
      auto rep = utf8_decode(best_c.word);
      cur.erase(cur.begin() + st, cur.begin() + en);
      cur.insert(cur.begin() + st, rep.begin(), rep.end());
      offset += static_cast<int64_t>(rep.size()) - static_cast<int64_t>(en - st);
      ++out.applied;
    }
  }
  out.text = utf8_encode(cur);
  return out;
}

// Local diff-span dual-ASR fusion: when SenseVoice and X-ASR disagree in 2+ disjoint
// spans, score each diff span independently in one TreeLM batch so one noisy span never
// vetoes a clear contextual fix elsewhere in the same segment.
inline Decision decide_local(const std::string &raw, const std::string &alt,
                             const std::string &left, const std::string &right,
                             bool ultra, LMScorer &scorer,
                             const std::vector<std::string> &vocab,
                             const PinyinTable &py) {
  auto a = plain_cps(raw);
  auto b = plain_cps(alt);
  Decision d;
  if (a.empty() || b.empty() || a == b) {
    d = {false, "保留主稿", peak_mib(), ""};
  } else {
    auto spans = compute_diff_spans(a, b);
    auto l = plain_cps(left);
    auto r = plain_cps(right);
    size_t l_start = l.size() > 32 ? l.size() - 32 : 0;
    size_t r_len = std::min<size_t>(16, r.size());
    std::string l_str = utf8_encode(l, l_start);
    std::string r_str = utf8_encode(r, 0, r_len);

    size_t diff_chars = 0;
    for (const auto &s : spans) diff_chars += std::max(s.a_r - s.a_l, s.b_r - s.b_l);

    if (spans.size() >= 2 && spans.size() <= 6 && diff_chars * 10 <= a.size() * 6) {
      std::vector<std::string> hyps;
      std::vector<size_t> lens;
      // [0] = base (raw), [1..K] = single-span replacements, [K+1] = full alt
      hyps.push_back(l_str + utf8_encode(a) + r_str);
      lens.push_back(utf8_decode(hyps.back()).size());
      for (const auto &s : spans) {
        std::vector<uint32_t> merged;
        merged.insert(merged.end(), a.begin(), a.begin() + s.a_l);
        merged.insert(merged.end(), b.begin() + s.b_l, b.begin() + s.b_r);
        merged.insert(merged.end(), a.begin() + s.a_r, a.end());
        hyps.push_back(l_str + utf8_encode(merged) + r_str);
        lens.push_back(utf8_decode(hyps.back()).size());
      }
      hyps.push_back(l_str + utf8_encode(b) + r_str);
      lens.push_back(utf8_decode(hyps.back()).size());

      if (*std::max_element(lens.begin(), lens.end()) <= 120) {
        std::vector<double> scores;
        const std::string weights = scorer.model_path(ultra);
        if (!scorer.score_batch(weights, hyps, scores)) {
          throw std::runtime_error("scoring unavailable");
        }
        const double s0 = scores[0];
        const double len0 = static_cast<double>(lens[0]);
        std::vector<bool> keep(spans.size(), false);
        int kept = 0;
        double sum_delta = 0.0;
        for (size_t k = 0; k < spans.size(); ++k) {
          double dk = (scores[k + 1] / static_cast<double>(lens[k + 1]) - s0 / len0) * len0;
          if (std::isfinite(dk) && dk > 3.0) {
            keep[k] = true;
            ++kept;
            sum_delta += dk;
          }
        }
        double d_full = (scores.back() / static_cast<double>(lens.back()) - s0 / len0) * len0;
        if (kept == static_cast<int>(spans.size())) {
          char buf[64];
          std::snprintf(buf, sizeof(buf), "分差 %+.2f", d_full);
          d = {true, buf, peak_mib(), ""};
        } else if (kept > 0) {
          std::vector<uint32_t> merged;
          size_t pos = 0;
          for (size_t k = 0; k < spans.size(); ++k) {
            merged.insert(merged.end(), a.begin() + pos, a.begin() + spans[k].a_l);
            if (keep[k]) merged.insert(merged.end(), b.begin() + spans[k].b_l, b.begin() + spans[k].b_r);
            else merged.insert(merged.end(), a.begin() + spans[k].a_l, a.begin() + spans[k].a_r);
            pos = spans[k].a_r;
          }
          merged.insert(merged.end(), a.begin() + pos, a.end());
          char buf[96];
          std::snprintf(buf, sizeof(buf), "局部融合 %+.2f (%d/%zu 处)", sum_delta, kept, spans.size());
          d = {true, buf, peak_mib(), utf8_encode(merged)};
        } else {
          char buf[64];
          std::snprintf(buf, sizeof(buf), "分差 %+.2f", d_full);
          d = {std::isfinite(d_full) && d_full > 3.0, buf, peak_mib(), ""};
        }
      } else {
        d = {false, "超长，保留主稿", peak_mib(), ""};
      }
    } else {
      d = scorer.decide(raw, alt, left, right, ultra);
    }
  }

  // Optional Stage-1.5: dynamic draft pinyin retrieval (3-8 custom terms) + local rerank
  if (!vocab.empty() && py.loaded()) {
    std::string cur = !d.text.empty() ? d.text : (d.use_alt ? alt : raw);
    auto rr = apply_hotword_rerank(cur, left, right, vocab, py, scorer, ultra);
    if (rr.applied > 0) {
      d.use_alt = true;
      d.text = rr.text;
      d.reason += " · 音近检索 " + std::to_string(rr.applied) + " 处";
      d.peak = peak_mib();
    }
  }
  return d;
}

}  // namespace nova_voice
