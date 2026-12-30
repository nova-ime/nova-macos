#include "../nova_context_normalization.h"
#include <iostream>
#include <stdexcept>

namespace h = nova_lm::context_helpers;

int main() {
  if (h::trailing_history(U"前文\t\u3000CUDA\n后", 5, false) != U"CUDA后")
    throw std::runtime_error("runtime context must remove whitespace before clipping");
  if (h::trailing_history(U"前文 “API”…—v2", 32, false, true) != U"前文\"API\"...-v2")
    throw std::runtime_error("punctuation normalization mismatch");
  if (h::normalize_history(U"模型が", false) != U"模型が")
    throw std::runtime_error("normalization must preserve unrelated unknown characters");
  std::cout << "context normalization: 3 checks passed\n";
}
