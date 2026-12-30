// Input-side normalization shared by the GPT-2 filter and standalone tests.
#pragma once

#include <algorithm>
#include <string>

namespace nova_lm::context_helpers {

inline bool ascii_word(char32_t c) {
  return (c >= U'A' && c <= U'Z') || (c >= U'a' && c <= U'z') ||
         (c >= U'0' && c <= U'9') || c == U'_';
}
inline bool horizontal(char32_t c) { return c == U' ' || c == U'\t' || c == U'\u3000'; }
inline bool whitespace(char32_t c) { return horizontal(c) || c == U'\r' || c == U'\n'; }

inline std::u32string normalize_context_punctuation(const std::u32string &s) {
  std::u32string out;
  for (char32_t c : s) {
    switch (c) {
      case U'\u2018':
      case U'\u2019': out += U'\''; break;
      case U'\u201c':
      case U'\u201d': out += U'"'; break;
      case U'\u2013':
      case U'\u2014':
      case U'\u2015': out += U'-'; break;
      case U'\u2026': out += U"..."; break;
      default: out += c; break;
    }
  }
  return out;
}

inline std::u32string normalize_history(const std::u32string &s, bool mixed = true) {
  std::u32string out;
  for (char32_t c : s) {
    if (whitespace(c) || c == U'\ufffc' || c < 0x20) {
      if (mixed && !out.empty() && out.back() != U' ') out += U' ';
    } else if (c == U'\u200b' || c == U'\u200c' || c == U'\u200d' || c == U'\ufeff') {
      continue;
    } else out += c;
  }
  return out;
}

inline size_t boundary(const std::u32string &s, size_t from) {
  if (from && from < s.size() && ascii_word(s[from - 1]) && ascii_word(s[from]))
    while (from < s.size() && ascii_word(s[from])) ++from;
  while (from < s.size() && whitespace(s[from])) ++from;
  return from;
}

inline std::u32string trailing_history(const std::u32string &s, size_t chars, bool mixed,
                                       bool normalize_punctuation = false) {
  auto text = normalize_history(s, mixed);
  if (normalize_punctuation) text = normalize_context_punctuation(text);
  size_t from = text.size() > chars ? text.size() - chars : 0;
  if (mixed) from = boundary(text, from);
  return text.substr(from);
}

}  // namespace nova_lm::context_helpers
