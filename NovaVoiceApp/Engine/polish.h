// Native C++17 Stage-2 Post-Selection Polish (ZERO regex/re2/abseil dependencies!):
//   1. Disfluency & self-repair (repeats, week/hour/quantity repairs + contrast guards)
//   2. Slim CT-Transformer punctuation (ONNX Runtime C++ API, < 0.8 ms)
//   3. Bounded Chinese number ITN (years, percentages, times, dates, units)
#pragma once

#include "lm_scorer.h"
#include "ort_path.h"
#include <onnxruntime_cxx_api.h>
#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace nova_voice {

struct PolishResult {
  std::string text;
  double ms = 0.0;
  double peak = 0.0;
};

class NativePolish {
 public:
  NativePolish(Ort::Env &env, std::string punct_path = "punct-ct.slim.onnx")
      : env_(env),
        punct_path_(std::move(punct_path)),
        mem_(Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault)) {}

  static bool has_contrast_guard(const std::string &text) {
    static const char *kGuards[] = {
        "不是", "而是", "并非", "别把", "不要改", "不要把", "不能改",
        "原话", "原文", "分别叫", "“", "”", "「", "」", "『", "』"
    };
    for (const char *g : kGuards) {
      if (text.find(g) != std::string::npos) return true;
    }
    return false;
  }

  static bool has_rewrite_guard(const std::string &text) {
    auto ba = text.find("把");
    if (ba == std::string::npos) return false;
    static const char *kVerbs[] = {"改成", "更正为", "换成"};
    for (const char *v : kVerbs) {
      if (text.find(v, ba + 3) != std::string::npos) return true;
    }
    return false;
  }

  static std::string clean_disfluency(const std::string &text) {
    if (text.empty() || has_contrast_guard(text) || has_rewrite_guard(text)) return text;
    std::string out = text;

    // 1. Repeated starter / filler phrases (e.g. "我们我们" -> "我们")
    static const char *kRepeats[] = {
        "我觉得", "我们要", "我想要", "我们", "你们", "他们", "今天", "明天",
        "昨天", "请把", "我想", "可以把", "然后", "这个版本", "麻烦你", "我准备",
        "那个", "就是", "其实", "所以", "但是", "因为",
    };
    for (const char *w : kRepeats) {
      const size_t wlen = std::strlen(w);
      size_t pos = 0;
      while ((pos = out.find(w, pos)) != std::string::npos) {
        size_t end = pos + wlen;
        int reps = 0;
        while (reps < 3) {
          size_t next = skip_sep(out, end);
          if (next + wlen <= out.size() && out.compare(next, wlen, w) == 0) {
            end = next + wlen;
            ++reps;
          } else {
            break;
          }
        }
        if (reps > 0) out.erase(pos + wlen, end - (pos + wlen));
        pos += wlen;
      }
    }

    // 2. Self-repairs around "不对" / "我说错了" / "说错了"
    out = apply_marker_repairs(out);
    return out;
  }

  static std::string format_numbers(const std::string &text) {
    if (text.empty() || has_contrast_guard(text)) return text;
    std::string out = text;

    // 1. Years: [一二][零〇一二三四五六七八九]{3}年 -> 2026年
    out = replace_years(out);
    // 2. Percentages: 百分之[数字] -> 20%
    out = replace_percentages(out);
    // 3. Clock times: 三点半 -> 3:30, 十点十五分 -> 10:15
    out = replace_times(out);
    // 4. Dates: 十二月二十二号 -> 12月22号
    out = replace_dates(out);
    // 5. Explicit unit quantities: 五百毫秒 -> 500毫秒, 一点八G -> 1.8G
    out = replace_unit_nums(out);
    return out;
  }

  std::string punctuate(const std::string &text, bool final) {
    if (text.empty()) return text;
    ensure_punct();
    std::string out = sess_ ? run_punct(text) : text;
    if (final && utf8_decode(out).size() >= 4) {
      if (out.size() >= 3 && out.compare(out.size() - 3, 3, "，") == 0) {
        out.replace(out.size() - 3, 3, "。");
      } else if (!ends_with_any_utf8(out, out.size(),
                                     {"。", "！", "？", "…", "；", "：", ",", ".", "!", "?", ";", ":"})) {
        out += "。";
      }
    }
    return out;
  }

  PolishResult polish(const std::vector<std::string> &parts, bool final) {
    auto t0 = std::chrono::steady_clock::now();
    std::string joined;
    for (const auto &p : parts) joined += p;
    if (joined.empty()) return {"", 0.0, peak_mib()};
    std::string cleaned = clean_disfluency(joined);
    std::string puncted = punctuate(cleaned, final);
    std::string formatted = format_numbers(puncted);
    double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    return {std::move(formatted), ms, peak_mib()};
  }

 private:
  static size_t skip_sep(const std::string &s, size_t i) {
    while (i < s.size()) {
      if (s[i] == ',' || s[i] == ' ') { ++i; continue; }
      if (i + 2 < s.size() && (s.compare(i, 3, "，") == 0 || s.compare(i, 3, "、") == 0)) {
        i += 3; continue;
      }
      break;
    }
    return i;
  }

  static size_t rskip_sep(const std::string &s, size_t end) {
    while (end > 0) {
      if (s[end - 1] == ',' || s[end - 1] == ' ') { --end; continue; }
      if (end >= 3 && (s.compare(end - 3, 3, "，") == 0 || s.compare(end - 3, 3, "、") == 0)) {
        end -= 3; continue;
      }
      break;
    }
    return end;
  }

  static int cn_digit(uint32_t cp) {
    switch (cp) {
      case 0x96F6: case 0x3007: return 0;  // 零 〇
      case 0x4E00: return 1;               // 一
      case 0x4E8C: case 0x4E24: return 2;  // 二 两
      case 0x4E09: return 3;               // 三
      case 0x56DB: return 4;               // 四
      case 0x4E94: return 5;               // 五
      case 0x516D: return 6;               // 六
      case 0x4E03: return 7;               // 七
      case 0x516B: return 8;               // 八
      case 0x4E5D: return 9;               // 九
      default: return -1;
    }
  }

  static int cn_unit(uint32_t cp) {
    switch (cp) {
      case 0x5341: return 10;     // 十
      case 0x767E: return 100;    // 百
      case 0x5343: return 1000;   // 千
      case 0x4E07: return 10000;  // 万
      default: return 0;
    }
  }

  static bool is_cn_num_cp(uint32_t cp) { return cn_digit(cp) >= 0 || cn_unit(cp) > 0; }
  static bool is_cn_num_or_dot_cp(uint32_t cp) { return is_cn_num_cp(cp) || cp == 0x70B9; /* 点 */ }

  static int cn_to_int(const std::string &s) {
    if (s.empty()) return -1;
    bool all_ascii_digit = true;
    for (unsigned char c : s) {
      if (c < '0' || c > '9') { all_ascii_digit = false; break; }
    }
    if (all_ascii_digit) return std::stoi(s);
    auto cps = utf8_decode(s);
    if (cps.size() > 1) {
      bool all_d = true;
      for (uint32_t cp : cps) if (cn_digit(cp) < 0) { all_d = false; break; }
      if (all_d) return -1;
    }
    int total = 0, section = 0, num = 0;
    bool has_unit = false;
    for (uint32_t cp : cps) {
      int d = cn_digit(cp);
      if (d >= 0) {
        num = d;
      } else {
        int u = cn_unit(cp);
        if (u == 0) return -1;
        has_unit = true;
        if (u == 10000) {
          section = (section + num) * u; total += section; section = 0; num = 0;
        } else {
          if (num == 0 && u == 10 && section == 0 && total == 0) num = 1;
          section += num * u; num = 0;
        }
      }
    }
    if (num > 0 && has_unit && cps.size() >= 2) {
      int prev_u = cn_unit(cps[cps.size() - 2]);
      if (prev_u >= 100) return total + section + num * (prev_u / 10);
    }
    return total + section + num;
  }

  static std::string cn_to_num_str(const std::string &s) {
    auto dot = s.find("点");
    if (dot != std::string::npos) {
      std::string left = s.substr(0, dot);
      std::string right = s.substr(dot + 3);
      auto rcps = utf8_decode(right);
      if (rcps.empty()) return "";
      std::string frac;
      for (uint32_t cp : rcps) {
        int d = cn_digit(cp);
        if (d < 0) return "";
        frac.push_back(static_cast<char>('0' + d));
      }
      int whole = cn_to_int(left);
      if (whole < 0) return "";
      return std::to_string(whole) + "." + frac;
    }
    int v = cn_to_int(s);
    return v < 0 ? "" : std::to_string(v);
  }

  static bool ends_with_any_utf8(const std::string &s, size_t pos,
                                 std::initializer_list<const char *> suffixes) {
    for (const char *suf : suffixes) {
      size_t len = std::strlen(suf);
      if (pos >= len && s.compare(pos - len, len, suf) == 0) return true;
    }
    return false;
  }

  static bool starts_with_any_utf8(const std::string &s, size_t pos,
                                   std::initializer_list<const char *> prefixes) {
    for (const char *pre : prefixes) {
      size_t len = std::strlen(pre);
      if (pos + len <= s.size() && s.compare(pos, len, pre) == 0) return true;
    }
    return false;
  }

  static bool ends_with_num_or_ordinal(const std::string &s, size_t pos) {
    if (pos == 0) return false;
    unsigned char last = static_cast<unsigned char>(s[pos - 1]);
    if ((last >= '0' && last <= '9') || last == '.' || last == '-' || last == '+') return true;
    return ends_with_any_utf8(s, pos, {"零","〇","一","二","两","三","四","五","六","七","八","九","十","百","千","万","第","负","正"});
  }

  static bool has_repair_prefix_guard(const std::string &s, size_t pos) {
    size_t p = rskip_sep(s, pos);
    return ends_with_any_utf8(s, p, {
        "不对", "说错了", "负", "减", "加", "百分之", "到", "至",
        "超过", "至少", "最多", "不少于", "不低于", "不高于"
    });
  }

  static bool has_repair_tail_guard(const std::string &s, size_t pos) {
    if (starts_with_any_utf8(s, pos, {"钟", "整", "半", "分"})) return true;
    size_t p = skip_sep(s, pos);
    return starts_with_any_utf8(s, p, {"不对", "也不对", "说错了", "我说错了"});
  }

  static bool is_weekday_tail(const std::string &s, size_t end, size_t &start) {
    static const char *kDays[] = {"一", "二", "三", "四", "五", "六", "日", "天"};
    for (const char *d : kDays) {
      size_t dl = std::strlen(d);
      if (end >= dl && s.compare(end - dl, dl, d) == 0) {
        size_t p = end - dl;
        if (p >= 6 && s.compare(p - 6, 6, "星期") == 0) { start = p - 6; return true; }
        if (p >= 3 && s.compare(p - 3, 3, "周") == 0) { start = p - 3; return true; }
      }
    }
    return false;
  }

  static bool is_weekday_head(const std::string &s, size_t pos, size_t &end) {
    size_t p = pos;
    if (p + 6 <= s.size() && s.compare(p, 6, "星期") == 0) p += 6;
    else if (p + 3 <= s.size() && s.compare(p, 3, "周") == 0) p += 3;
    else return false;
    static const char *kDays[] = {"一", "二", "三", "四", "五", "六", "日", "天"};
    for (const char *d : kDays) {
      size_t dl = std::strlen(d);
      if (p + dl <= s.size() && s.compare(p, dl, d) == 0) { end = p + dl; return true; }
    }
    return false;
  }

  static size_t match_num_backward(const std::string &s, size_t end) {
    // Match ASCII number or Chinese number ending at `end`
    size_t p = end;
    while (p > 0 && ((s[p - 1] >= '0' && s[p - 1] <= '9') || s[p - 1] == '.')) --p;
    if (p < end) return p;
    auto cps = utf8_decode(s.substr(0, end));
    size_t keep = 0;
    for (size_t i = cps.size(); i-- > 0 && keep < 12;) {
      if (is_cn_num_or_dot_cp(cps[i])) ++keep;
      else break;
    }
    if (keep == 0) return end;
    std::string tail = utf8_encode(cps, cps.size() - keep);
    return end - tail.size();
  }

  static size_t match_num_forward(const std::string &s, size_t pos) {
    size_t p = pos;
    while (p < s.size() && ((s[p] >= '0' && s[p] <= '9') || s[p] == '.')) ++p;
    if (p > pos) return p;
    auto cps = utf8_decode(s.substr(pos));
    size_t take = 0;
    while (take < cps.size() && take < 12 && is_cn_num_or_dot_cp(cps[take])) ++take;
    if (take == 0) return pos;
    return pos + utf8_encode(cps, 0, take).size();
  }

  // Handles week, hour, and quantity+unit repairs around "不对" / "我说错了" / "说错了"
  static std::string apply_marker_repairs(std::string out) {
    static const char *kMarkers[] = {"我说错了", "说错了", "不对"};
    static const char *kUnits[] = {
        "毫秒", "分钟", "小时", "公里", "千米", "厘米", "千克", "公斤", "MiB", "GiB",
        "MB", "GB", "ms", "秒", "兆", "元", "块", "万", "亿", "个", "次", "天", "年",
        "月", "日", "号", "点", "度", "米", "克", "斤", "G", "M", "K"
    };
    size_t search = 0;
    while (search < out.size()) {
      size_t mpos = std::string::npos;
      size_t mlen = 0;
      for (const char *mk : kMarkers) {
        auto p = out.find(mk, search);
        if (p != std::string::npos && (mpos == std::string::npos || p < mpos)) {
          mpos = p; mlen = std::strlen(mk);
        }
      }
      if (mpos == std::string::npos) break;

      size_t lhs_end = rskip_sep(out, mpos);
      size_t rhs_start = skip_sep(out, mpos + mlen);

      // Case A: weekday repair ("周三不对周四")
      size_t wk_l = 0, wk_r = 0;
      if (is_weekday_tail(out, lhs_end, wk_l) && is_weekday_head(out, rhs_start, wk_r) &&
          !has_repair_tail_guard(out, wk_r)) {
        std::string rep = out.substr(rhs_start, wk_r - rhs_start);
        out.replace(wk_l, wk_r - wk_l, rep);
        search = wk_l + rep.size();
        continue;
      }

      // Case B: quantity + same unit repair ("五百毫秒不对三百毫秒", "三点不对四点")
      bool repaired = false;
      for (const char *u : kUnits) {
        size_t ul = std::strlen(u);
        if (lhs_end >= ul && out.compare(lhs_end - ul, ul, u) == 0) {
          size_t n1_start = match_num_backward(out, lhs_end - ul);
          size_t n2_end = match_num_forward(out, rhs_start);
          if (n1_start < lhs_end - ul && n2_end > rhs_start &&
              n2_end + ul <= out.size() && out.compare(n2_end, ul, u) == 0) {
            size_t rhs_end = n2_end + ul;
            if (!ends_with_num_or_ordinal(out, n1_start) &&
                !has_repair_prefix_guard(out, n1_start) &&
                !has_repair_tail_guard(out, rhs_end)) {
              std::string rep = out.substr(rhs_start, rhs_end - rhs_start);
              out.replace(n1_start, rhs_end - n1_start, rep);
              search = n1_start + rep.size();
              repaired = true;
              break;
            }
          }
        }
      }
      if (!repaired) search = mpos + mlen;
    }
    return out;
  }

  static std::string replace_years(const std::string &s) {
    auto cps = utf8_decode(s);
    std::string out;
    for (size_t i = 0; i < cps.size();) {
      if (i + 4 < cps.size() && (cps[i] == 0x4E00 || cps[i] == 0x4E8C) &&
          cn_digit(cps[i + 1]) >= 0 && cn_digit(cps[i + 2]) >= 0 &&
          cn_digit(cps[i + 3]) >= 0 && cps[i + 4] == 0x5E74 /* 年 */) {
        for (size_t k = 0; k < 4; ++k) out.push_back(static_cast<char>('0' + cn_digit(cps[i + k])));
        out += "年";
        i += 5;
      } else {
        utf8_push(cps[i++], out);
      }
    }
    return out;
  }

  static std::string replace_percentages(const std::string &s) {
    std::string out;
    size_t pos = 0;
    while (pos < s.size()) {
      auto p = s.find("百分之", pos);
      if (p == std::string::npos) { out.append(s, pos, s.size() - pos); break; }
      out.append(s, pos, p - pos);
      size_t nstart = p + 9;
      auto cps = utf8_decode(s.substr(nstart));
      size_t take = 0;
      while (take < cps.size() && take < 10 && is_cn_num_or_dot_cp(cps[take])) ++take;
      std::string raw_n = utf8_encode(cps, 0, take);
      std::string val = cn_to_num_str(raw_n);
      if (!val.empty()) {
        out += val + "%";
        pos = nstart + raw_n.size();
      } else {
        out += "百分之";
        pos = nstart;
      }
    }
    return out;
  }

  static std::string replace_times(const std::string &s) {
    auto cps = utf8_decode(s);
    std::string out;
    for (size_t i = 0; i < cps.size();) {
      // Check hour (1-3 cn num chars) + 点 + (半 | 1-3 cn num chars + 分)
      bool guarded = (i > 0) && (cps[i - 1] == 0x6709 || cps[i - 1] == 0x8FD9 || cps[i - 1] == 0x90A3 ||
                                 cps[i - 1] == 0x91CD || cps[i - 1] == 0x7279 || cps[i - 1] == 0x4F18 ||
                                 cps[i - 1] == 0x7F3A || cps[i - 1] == 0x4E00);
      if (!guarded && is_cn_num_cp(cps[i])) {
        size_t hlen = 0;
        while (i + hlen < cps.size() && hlen < 3 && is_cn_num_cp(cps[i + hlen])) ++hlen;
        size_t dot_i = i + hlen;
        if (dot_i + 1 < cps.size() && cps[dot_i] == 0x70B9 /* 点 */) {
          int h = cn_to_int(utf8_encode(cps, i, hlen));
          if (h >= 0 && h <= 24) {
            if (cps[dot_i + 1] == 0x534A /* 半 */) {
              out += std::to_string(h) + ":30";
              i = dot_i + 2;
              continue;
            }
            size_t mlen = 0;
            while (dot_i + 1 + mlen < cps.size() && mlen < 3 && is_cn_num_cp(cps[dot_i + 1 + mlen])) ++mlen;
            if (mlen > 0 && dot_i + 1 + mlen < cps.size() && cps[dot_i + 1 + mlen] == 0x5206 /* 分 */) {
              int m = cn_to_int(utf8_encode(cps, dot_i + 1, mlen));
              if (m >= 0 && m <= 59) {
                char buf[16];
                std::snprintf(buf, sizeof(buf), "%d:%02d", h, m);
                out += buf;
                i = dot_i + 2 + mlen;
                continue;
              }
            }
          }
        }
      }
      utf8_push(cps[i++], out);
    }
    return out;
  }

  static std::string replace_dates(const std::string &s) {
    auto cps = utf8_decode(s);
    std::string out;
    for (size_t i = 0; i < cps.size();) {
      if (is_cn_num_cp(cps[i])) {
        size_t ml = 0;
        while (i + ml < cps.size() && ml < 2 && is_cn_num_cp(cps[i + ml])) ++ml;
        if (i + ml + 2 < cps.size() && cps[i + ml] == 0x6708 /* 月 */) {
          size_t dl = 0;
          while (i + ml + 1 + dl < cps.size() && dl < 3 && is_cn_num_cp(cps[i + ml + 1 + dl])) ++dl;
          if (dl > 0 && i + ml + 1 + dl < cps.size() &&
              (cps[i + ml + 1 + dl] == 0x65E5 /* 日 */ || cps[i + ml + 1 + dl] == 0x53F7 /* 号 */)) {
            int mo = cn_to_int(utf8_encode(cps, i, ml));
            int da = cn_to_int(utf8_encode(cps, i + ml + 1, dl));
            if (mo >= 1 && mo <= 12 && da >= 1 && da <= 31) {
              out += std::to_string(mo) + "月" + std::to_string(da);
              utf8_push(cps[i + ml + 1 + dl], out);
              i = i + ml + 2 + dl;
              continue;
            }
          }
        }
      }
      utf8_push(cps[i++], out);
    }
    return out;
  }

  static std::string replace_unit_nums(const std::string &s) {
    static const char *kUnits[] = {
        "毫秒", "分钟", "小时", "公里", "千米", "厘米", "千克", "公斤",
        "GiB", "MiB", "GB", "MB", "ms", "秒", "兆", "元", "度", "G", "M"
    };
    std::string out = s;
    for (const char *u : kUnits) {
      size_t ul = std::strlen(u);
      size_t pos = 0;
      while ((pos = out.find(u, pos)) != std::string::npos) {
        // Find Chinese number immediately preceding `pos`
        auto cps = utf8_decode(out.substr(0, pos));
        size_t take = 0;
        for (size_t i = cps.size(); i-- > 0 && take < 12;) {
          if (is_cn_num_or_dot_cp(cps[i])) ++take;
          else break;
        }
        if (take > 0) {
          std::string raw_n = utf8_encode(cps, cps.size() - take);
          size_t nstart = pos - raw_n.size();
          if (!ends_with_num_or_ordinal(out, nstart)) {
            std::string val = cn_to_num_str(raw_n);
            if (!val.empty()) {
              out.replace(nstart, raw_n.size(), val);
              pos = nstart + val.size() + ul;
              continue;
            }
          }
        }
        pos += ul;
      }
    }
    return out;
  }

  void ensure_punct() {
    if (tried_load_) return;
    std::lock_guard<std::mutex> lk(mu_);
    if (tried_load_) return;
    tried_load_ = true;
    if (!std::filesystem::is_regular_file(punct_path_)) return;
    Ort::SessionOptions so;
    so.SetIntraOpNumThreads(2);
    so.SetInterOpNumThreads(1);
    so.DisableCpuMemArena();
    so.DisableMemPattern();
    auto w_punct = to_ort_path(punct_path_);
    sess_ = std::make_unique<Ort::Session>(env_, w_punct.c_str(), so);
    Ort::AllocatorWithDefaultOptions alloc;
    auto meta = sess_->GetModelMetadata();
    std::string toks_str(meta.LookupCustomMetadataMapAllocated("tokens", alloc).get());
    std::string puncs_str(meta.LookupCustomMetadataMapAllocated("punctuations", alloc).get());
    std::string unk_sym(meta.LookupCustomMetadataMapAllocated("unk_symbol", alloc).get());

    auto split_pipe = [](const std::string &s) {
      std::vector<std::string> res;
      size_t start = 0;
      while (true) {
        auto p = s.find('|', start);
        if (p == std::string::npos) { res.push_back(s.substr(start)); break; }
        res.push_back(s.substr(start, p - start));
        start = p + 1;
      }
      return res;
    };
    auto toks = split_pipe(toks_str);
    t2i_.reserve(toks.size());
    for (size_t i = 0; i < toks.size(); ++i) t2i_[toks[i]] = static_cast<int32_t>(i);
    unk_id_ = t2i_.count(unk_sym) ? t2i_[unk_sym] : 0;
    puncs_ = split_pipe(puncs_str);
  }

  std::string run_punct(const std::string &text) {
    std::vector<std::string> units;
    std::vector<bool> is_ascii;
    for (size_t i = 0; i < text.size();) {
      unsigned char c = static_cast<unsigned char>(text[i]);
      if (c <= 0x20) { ++i; continue; }
      if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
        size_t j = i + 1;
        while (j < text.size()) {
          unsigned char d = static_cast<unsigned char>(text[j]);
          if ((d >= 'A' && d <= 'Z') || (d >= 'a' && d <= 'z') || (d >= '0' && d <= '9')) ++j;
          else break;
        }
        units.push_back(text.substr(i, j - i));
        is_ascii.push_back(true);
        i = j;
      } else {
        size_t len = (c < 0x80) ? 1 : ((c & 0xE0) == 0xC0 ? 2 : ((c & 0xF0) == 0xE0 ? 3 : 4));
        if (i + len > text.size()) len = text.size() - i;
        units.push_back(text.substr(i, len));
        is_ascii.push_back(false);
        i += len;
      }
    }
    if (units.size() < 2) return text;

    std::vector<int32_t> ids(units.size());
    for (size_t i = 0; i < units.size(); ++i) {
      std::string key = units[i];
      if (is_ascii[i]) {
        for (char &ch : key) if (ch >= 'A' && ch <= 'Z') ch = static_cast<char>(ch - 'A' + 'a');
      }
      auto it = t2i_.find(key);
      ids[i] = (it != t2i_.end()) ? it->second : unk_id_;
    }
    int32_t n = static_cast<int32_t>(units.size());
    const int64_t in_shape[2] = {1, n};
    const int64_t len_shape[1] = {1};
    const char *in_names[2] = {"inputs", "text_lengths"};
    const char *out_names[1] = {"logits"};
    std::array<Ort::Value, 2> inputs = {
        Ort::Value::CreateTensor<int32_t>(mem_, ids.data(), ids.size(), in_shape, 2),
        Ort::Value::CreateTensor<int32_t>(mem_, &n, 1, len_shape, 1),
    };
    auto outs = sess_->Run(Ort::RunOptions{nullptr}, in_names, inputs.data(), 2, out_names, 1);
    const float *logits = outs[0].GetTensorData<float>();
    const int P = static_cast<int>(puncs_.size());

    std::string out;
    out.reserve(text.size() + units.size());
    for (size_t i = 0; i < units.size(); ++i) {
      if (i > 0 && is_ascii[i] && is_ascii[i - 1] &&
          !ends_with_any_utf8(out, out.size(), {"，", "。", "？", "、"})) {
        out.push_back(' ');
      }
      out += units[i];
      const float *row = logits + i * P;
      int best = 0;
      for (int p = 1; p < P; ++p) if (row[p] > row[best]) best = p;
      const std::string &mk = puncs_[best];
      if (mk != "<unk>" && mk != "_") out += mk;
    }
    return out;
  }

  Ort::Env &env_;
  std::string punct_path_;
  Ort::MemoryInfo mem_;
  std::mutex mu_;
  bool tried_load_ = false;
  std::unique_ptr<Ort::Session> sess_;
  std::unordered_map<std::string, int32_t> t2i_;
  int32_t unk_id_ = 0;
  std::vector<std::string> puncs_;
};

}  // namespace nova_voice
