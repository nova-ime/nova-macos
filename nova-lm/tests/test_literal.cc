// Literal runs laid over a sentence (nova_literal.h): what the model reads before each character, what it never
// scores, and the text shown / committed. Build and run: bash nova-lm/tests/run_literal.sh
#include "nova_literal.h"

#include <cassert>
#include <cmath>
#include <cstdio>
#include <functional>
#include <string>

using nova_lm::literal::Layout;
using nova_lm::literal::is_literal_flags;
using nova_lm::literal::model_text;

static int failures = 0;
#define CHECK(cond)                                                    \
  do {                                                                 \
    if (!(cond)) {                                                     \
      std::fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #cond); \
      failures++;                                                      \
    }                                                                  \
  } while (0)

// A sentence score the way the filter's character path adds it: one log-probability per character, read after
// context_of(prefix). Literal runs only ever appear inside the contexts.
static double score(const Layout &lits, const std::u32string &s,
                    const std::function<double(const std::u32string &, char32_t)> &logp) {
  double total = 0;
  for (size_t k = 0; k < s.size(); k++) total += logp(lits.context_of(s.substr(0, k)), s[k]);
  return total;
}

// Same score by walking the token sequence the model reads, with the mask written out: every token after the
// literal-free prefix is fed, only characters of the sentence add their log-probability.
static double score_by_tokens(const Layout &lits, const std::u32string &s,
                              const std::function<double(const std::u32string &, char32_t)> &logp) {
  const std::u32string merged = lits.merge(s);
  std::u32string read;
  double total = 0;
  size_t k = 0, pos = 0;
  size_t r = 0;
  const auto &runs = lits.runs();
  while (pos < merged.size()) {
    bool in_run = false;
    // runs at the place of character k come first
    if (r < runs.size() && runs[r].at == k) {
      const auto &t = runs[r].text;
      if (k < lits.length()) read += model_text(t);
      pos += t.size();
      r++;
      in_run = true;
    }
    if (in_run) continue;
    total += logp(read, merged[pos]);
    read += merged[pos];
    pos++;
    k++;
  }
  return total;
}

int main() {
  CHECK(is_literal_flags("0la0"));
  CHECK(is_literal_flags("1la3"));
  CHECK(is_literal_flags("0l"));
  CHECK(!is_literal_flags("0a0"));
  CHECK(!is_literal_flags("0ta0"));
  CHECK(!is_literal_flags("0a0l"));  // after the age it is not a flag
  CHECK(!is_literal_flags("0ua12"));

  // Same reading as the context of the character model: no whitespace, curly quotes and dashes normalised.
  CHECK(model_text(U"chord") == U"chord");
  CHECK(model_text(U"a b") == U"ab");
  CHECK(model_text(U"x\u2014y") == U"x-y");

  Layout none;
  none.set_length(4);
  CHECK(!none.any());
  CHECK(none.context_of(U"提交") == U"提交");
  CHECK(none.through(U"提交") == U"提交");
  CHECK(none.merge(U"提交的改") == U"提交的改");
  CHECK(none.word_start(3) == 0);
  CHECK(!none.cut(2));

  // 提交chord的改动: the run stands before character 2.
  Layout lits;
  lits.add(2, U"chord");
  lits.set_length(5);
  CHECK(lits.any() && lits.any_scored());
  CHECK(lits.tokens() == 5);
  CHECK(lits.cut(2) && !lits.cut(1) && !lits.cut(3));
  CHECK(lits.context_of(U"") == U"");
  CHECK(lits.context_of(U"提") == U"提");
  CHECK(lits.context_of(U"提交") == U"提交chord");  // predicting 的 reads the run
  CHECK(lits.context_of(U"提交的") == U"提交chord的");
  CHECK(lits.through(U"提交") == U"提交");          // the state of 交 has not read the run yet
  CHECK(lits.through(U"提交的") == U"提交chord的");
  CHECK(lits.merge(U"提交的改动") == U"提交chord的改动");
  CHECK(lits.before(2) == U"chord" && lits.before(1).empty());
  CHECK(lits.full_index(0) == 0 && lits.full_index(1) == 1 && lits.full_index(2) == 7 && lits.full_index(4) == 9);
  CHECK(lits.word_start(1) == 0 && lits.word_start(2) == 2 && lits.word_start(4) == 2);
  std::u32string chars;
  CHECK(lits.strip(U"提交chord的改动", &chars) && chars == U"提交的改动");
  CHECK(!lits.strip(U"提交的改动", &chars));          // no run: not this layout's sentence
  CHECK(!lits.strip(U"提交chorD的改动", &chars));
  CHECK(!lits.strip(U"提chord交的改动", &chars));      // run at another place

  // Two runs, one at the very start and one after the last character (never read: nothing follows it).
  Layout ends;
  ends.add(0, U"ABc");
  ends.add(3, U"1.5");
  ends.set_length(3);
  CHECK(ends.any_scored());
  CHECK(ends.context_of(U"") == U"ABc");
  CHECK(ends.context_of(U"你好") == U"ABc你好");
  CHECK(ends.context_of(U"你好吗") == U"ABc你好吗");  // the trailing run is not read
  CHECK(ends.through(U"你") == U"ABc你");
  CHECK(ends.merge(U"你好吗") == U"ABc你好吗1.5");
  CHECK(ends.strip(U"ABc你好吗1.5", &chars) && chars == U"你好吗");
  CHECK(ends.tokens() == 6);

  // Only a trailing run: nothing reads it, the filter keeps its literal-free path.
  Layout tail;
  tail.add(2, U"abc");
  tail.set_length(2);
  CHECK(tail.any() && !tail.any_scored());
  CHECK(tail.context_of(U"你好") == U"你好");
  CHECK(tail.merge(U"你好") == U"你好abc");

  // Runs at the same place join (right Shift out and in again without typing pinyin between).
  Layout join;
  join.add(1, U"ab");
  join.add(1, U"cd");
  join.set_length(2);
  CHECK(join.runs().size() == 1 && join.runs()[0].text == U"abcd");
  CHECK(join.merge(U"你好") == U"你abcd好");
  join.add(1, U"");
  CHECK(join.runs().size() == 1);

  Layout same;
  same.add(1, U"abcd");
  same.set_length(2);
  CHECK(same == join);
  same.set_length(3);
  CHECK(same != join);

  // The mask: the scores of the literal tokens never count, wherever they are and however unlikely the model finds them.
  auto logp = [&](const std::u32string &ctx, char32_t c) {
    // deterministic, depends on the whole context: a literal changes what the following characters get
    double h = 0;
    for (char32_t x : ctx) h = std::fmod(h * 31 + (double)x, 997.0);
    if (c < 0x80) return -13.0 - std::fmod(h, 3.0);  // spelled-out ASCII: far below any character
    return -1.0 - std::fmod(h + (double)c, 7.0) / 7.0;
  };
  for (const Layout *l : {&lits, &ends, &tail, &none}) {
    const std::u32string s = l == &lits ? U"提交的改动" : l == &none ? U"提交的改" : l == &tail ? U"你好" : U"你好吗";
    const double a = score(*l, s, logp), b = score_by_tokens(*l, s, logp);
    CHECK(std::fabs(a - b) < 1e-9);
    CHECK(a > -2.0 * (double)s.size());  // no -13 nats literal term inside
  }
  // ... and the run does reach the characters after it.
  Layout other;
  other.add(2, U"large");
  other.set_length(5);
  CHECK(score(lits, U"提交的改动", logp) != score(other, U"提交的改动", logp));
  // Characters before the run do not depend on it.
  auto first_two = [&](const Layout &l) { return logp(l.context_of(U""), U'提') + logp(l.context_of(U"提"), U'交'); };
  CHECK(first_two(lits) == first_two(other));

  if (failures) {
    std::fprintf(stderr, "%d failures\n", failures);
    return 1;
  }
  std::printf("test_literal: ok\n");
  return 0;
}
