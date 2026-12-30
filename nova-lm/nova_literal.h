// Literal runs (原样段) inside a sentence being typed: ASCII letters, digits and symbols the user typed as they are
// (right Shift, see nova-schema/lua/nova_literal.lua). nova_sentences writes each run as a tree line with the `l` flag,
// zero width in the input (from == to), between two syllables.
//
// The filter keeps its sentences one character per syllable and lays the runs over them here: GPT-2 reads a run as
// fixed context before the next character, and the run's own log-probabilities are never added to a sentence's score
// (scheme b of nova-training/work/opt/literal_input). The current model cannot predict spelled-out ASCII (about -13
// nats a character, below a uniform guess), so counting it re-picks the character before the run toward rare
// homophones (scheme c: 217 against 270 of 307). A run is read the way committed text is read as context
// (trailing_history with mixed = false and punctuation normalised, then one token per character), so the same text
// encodes the same tokens whether it is still being typed or already committed.
#pragma once

#include "nova_context_normalization.h"

#include <cstddef>
#include <limits>
#include <string>
#include <utility>
#include <vector>

namespace nova_lm::literal {

// A tree line's flags (field 0) mark a literal run when they hold `l` before the age `a`.
inline bool is_literal_flags(const std::string &flags) {
  const size_t a = flags.find('a');
  const size_t l = flags.find('l');
  return l != std::string::npos && (a == std::string::npos || l < a);
}

// What the model reads for a run: the context path of the character model (no whitespace, normalised punctuation).
inline std::u32string model_text(const std::u32string &raw) {
  return context_helpers::trailing_history(raw, std::numeric_limits<size_t>::max(), false, true);
}

struct Run {
  size_t at = 0;          // before character `at` of the sentence (== length: after the last one)
  std::u32string text;    // as typed: shown and committed
  std::u32string model;   // as the model reads it
};

class Layout {
 public:
  void clear() {
    runs_.clear();
    length_ = 0;
  }
  // Runs come in sentence order; two at the same place are one run.
  void add(size_t at, const std::u32string &text) {
    if (text.empty()) return;
    if (!runs_.empty() && runs_.back().at == at) {
      runs_.back().text += text;
      runs_.back().model = model_text(runs_.back().text);
      return;
    }
    runs_.push_back({at, text, model_text(text)});
  }
  // Length of the sentence (characters) the runs are laid over.
  void set_length(size_t n) { length_ = n; }
  size_t length() const { return length_; }
  bool any() const { return !runs_.empty(); }
  const std::vector<Run> &runs() const { return runs_; }
  // Runs some character reads as context (not after the last character).
  bool any_scored() const {
    for (const auto &r : runs_)
      if (r.at < length_) return true;
    return false;
  }
  // Literal characters in all runs (for the position budget).
  size_t tokens() const {
    size_t n = 0;
    for (const auto &r : runs_) n += r.model.size();
    return n;
  }
  // A run sits right before character k (0 < k < length: two characters are separated by it).
  bool cut(size_t k) const {
    for (const auto &r : runs_)
      if (r.at == k) return true;
    return false;
  }
  // First character a word ending at character k may start from: characters on both sides of a run are not one word.
  size_t word_start(size_t k) const {
    size_t from = 0;
    for (const auto &r : runs_)
      if (r.at <= k && r.at > from) from = r.at;
    return from;
  }
  // The text the model reads before character prefix.size(): the prefix with the runs at their places, including the
  // run right before that next character. A run after the last character is never read.
  std::u32string context_of(const std::u32string &prefix) const {
    if (runs_.empty()) return prefix;
    std::u32string out;
    out.reserve(prefix.size() + tokens());
    size_t r = 0;
    for (size_t k = 0; k <= prefix.size(); k++) {
      while (r < runs_.size() && runs_[r].at < k) r++;
      if (r < runs_.size() && runs_[r].at == k && k < length_) out += runs_[r].model;
      if (k < prefix.size()) out += prefix[k];
    }
    return out;
  }
  // The text the model has read through the last character of prefix (the state of that character).
  std::u32string through(const std::u32string &prefix) const {
    if (runs_.empty() || prefix.empty()) return prefix;
    std::u32string out;
    out.reserve(prefix.size() + tokens());
    size_t r = 0;
    for (size_t k = 0; k < prefix.size(); k++) {
      while (r < runs_.size() && runs_[r].at < k) r++;
      if (r < runs_.size() && runs_[r].at == k) out += runs_[r].model;
      out += prefix[k];
    }
    return out;
  }
  // Shown / committed text: the characters with the runs as typed.
  std::u32string merge(const std::u32string &chars) const {
    if (runs_.empty()) return chars;
    std::u32string out;
    size_t r = 0;
    for (size_t k = 0; k <= chars.size(); k++) {
      while (r < runs_.size() && runs_[r].at == k) out += runs_[r++].text;
      if (k < chars.size()) out += chars[k];
    }
    while (r < runs_.size()) out += runs_[r++].text;  // past the end: keep them, in order
    return out;
  }
  // Inverse of merge for a sentence of `length()` characters: false when `full` does not hold the runs there.
  bool strip(const std::u32string &full, std::u32string *chars) const {
    size_t total = 0;
    for (const auto &r : runs_) total += r.text.size();
    if (full.size() != length_ + total) return false;
    std::u32string out;
    size_t pos = 0, r = 0;
    for (size_t k = 0; k <= length_; k++) {
      while (r < runs_.size() && runs_[r].at == k) {
        const auto &t = runs_[r++].text;
        if (full.compare(pos, t.size(), t) != 0) return false;
        pos += t.size();
      }
      if (k < length_) out += full[pos++];
    }
    if (r != runs_.size() || pos != full.size()) return false;
    *chars = std::move(out);
    return true;
  }
  // Index in merge(chars) of character k.
  size_t full_index(size_t k) const {
    size_t add = 0;
    for (const auto &r : runs_)
      if (r.at <= k) add += r.text.size();
    return k + add;
  }
  // What a beam step reads beyond its syllable code: the run right before character k, if any.
  std::u32string before(size_t k) const {
    for (const auto &r : runs_)
      if (r.at == k && k < length_) return r.model;
    return {};
  }
  // Same runs at the same places (for caches keyed by the last key).
  bool operator==(const Layout &o) const {
    if (runs_.size() != o.runs_.size() || length_ != o.length_) return false;
    for (size_t i = 0; i < runs_.size(); i++)
      if (runs_[i].at != o.runs_[i].at || runs_[i].text != o.runs_[i].text) return false;
    return true;
  }
  bool operator!=(const Layout &o) const { return !(*this == o); }

 private:
  std::vector<Run> runs_;
  size_t length_ = 0;
};

}  // namespace nova_lm::literal
