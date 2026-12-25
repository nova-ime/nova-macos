// Native C++ SenseVoice Small INT8 via ONNX Runtime C++ API.
// Produces literal greedy CTC transcript (without_itn) and top-2 non-blank peak mean entropy.
#pragma once

#include "fbank.h"
#include "ort_path.h"
#include <onnxruntime_cxx_api.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace nova_voice {

struct SenseVoiceResult {
  std::string raw;
  double entropy = 0.0;
};

class SenseVoice {
 public:
  SenseVoice(Ort::Env &env, const std::string &model_path, const std::string &tokens_path, int threads = 2)
      : mem_(Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault)),
        fbank_(make_cfg()) {
    Ort::SessionOptions opt;
    opt.SetIntraOpNumThreads(threads);
    opt.SetInterOpNumThreads(1);
    opt.DisableCpuMemArena();
    opt.DisableMemPattern();
    auto wpath = to_ort_path(model_path);
    sess_ = std::make_unique<Ort::Session>(env, wpath.c_str(), opt);

    Ort::AllocatorWithDefaultOptions alloc;
    auto meta = sess_->GetModelMetadata();
    auto get_meta = [&](const char *key) -> std::string {
      auto p = meta.LookupCustomMetadataMapAllocated(key, alloc);
      return p ? std::string(p.get()) : "";
    };
    neg_mean_ = parse_csv_floats(get_meta("neg_mean"));
    inv_std_ = parse_csv_floats(get_meta("inv_stddev"));
    without_itn_ = std::stoi(get_meta("without_itn"));
    with_itn_ = std::stoi(get_meta("with_itn"));
    if (neg_mean_.size() != 560 || inv_std_.size() != 560) {
      throw std::runtime_error("SenseVoice CMVN metadata mismatch");
    }

    std::ifstream tf(tokens_path);
    if (!tf) throw std::runtime_error("cannot open tokens.txt");
    std::string line;
    while (std::getline(tf, line)) {
      if (line.empty()) continue;
      auto sp = line.rfind(' ');
      if (sp == std::string::npos) continue;
      int id = std::stoi(line.substr(sp + 1));
      std::string tok = line.substr(0, sp);
      // Replace UTF-8 ▁ (\xE2\x96\x81) with ASCII space
      std::string clean;
      for (size_t i = 0; i < tok.size();) {
        if (i + 2 < tok.size() && static_cast<unsigned char>(tok[i]) == 0xE2 &&
            static_cast<unsigned char>(tok[i + 1]) == 0x96 &&
            static_cast<unsigned char>(tok[i + 2]) == 0x81) {
          clean.push_back(' ');
          i += 3;
        } else {
          clean.push_back(tok[i++]);
        }
      }
      if (id >= static_cast<int>(tokens_.size())) tokens_.resize(id + 1);
      tokens_[id] = std::move(clean);
    }
  }

  SenseVoiceResult recognize_literal(const float *pcm, size_t n) {
    // SenseVoice expects 16-bit PCM amplitude scale (* 32768)
    std::vector<float> scaled(n);
    for (size_t i = 0; i < n; ++i) scaled[i] = pcm[i] * 32768.0f;

    int nf = 0;
    auto feats = fbank_.compute(scaled.data(), scaled.size(), &nf);
    if (nf <= 0) return {};

    // LFR: stride 6, stack 7 frames centered at c in {0, 6, 12, ...} with edge clamp
    const int n_lfr = (nf + 5) / 6;
    std::vector<float> lfr(static_cast<size_t>(n_lfr) * 560);
    for (int i = 0; i < n_lfr; ++i) {
      const int center = i * 6;
      float *dst = lfr.data() + static_cast<size_t>(i) * 560;
      for (int k = 0; k < 7; ++k) {
        int idx = std::clamp(center + k - 3, 0, nf - 1);
        const float *src = feats.data() + static_cast<size_t>(idx) * 80;
        for (int b = 0; b < 80; ++b) {
          int d = k * 80 + b;
          dst[d] = (src[b] + neg_mean_[d]) * inv_std_[d];
        }
      }
    }

    int32_t x_len = n_lfr;
    int32_t lang = 0;
    int32_t text_norm = without_itn_;
    const int64_t x_shape[3] = {1, n_lfr, 560};
    const int64_t s_shape[1] = {1};
    const char *in_names[4] = {"x", "x_length", "language", "text_norm"};
    const char *out_names[1] = {"logits"};

    std::array<Ort::Value, 4> inputs = {
        Ort::Value::CreateTensor<float>(mem_, lfr.data(), lfr.size(), x_shape, 3),
        Ort::Value::CreateTensor<int32_t>(mem_, &x_len, 1, s_shape, 1),
        Ort::Value::CreateTensor<int32_t>(mem_, &lang, 1, s_shape, 1),
        Ort::Value::CreateTensor<int32_t>(mem_, &text_norm, 1, s_shape, 1),
    };

    auto outputs = sess_->Run(Ort::RunOptions{nullptr}, in_names, inputs.data(), 4, out_names, 1);
    auto shape = outputs[0].GetTensorTypeAndShapeInfo().GetShape();
    const int T = static_cast<int>(shape[1]);
    const int V = static_cast<int>(shape[2]);
    const float *logits = outputs[0].GetTensorData<float>();

    // Greedy CTC decode (skip first 4 control frames) + top-2 non-blank peak mean entropy
    SenseVoiceResult res;
    std::vector<int> ids;
    int prev = -1;
    std::vector<double> entropies;
    for (int t = 0; t < T; ++t) {
      const float *row = logits + static_cast<size_t>(t) * V;
      int best = 0;
      float maxv = row[0];
      for (int v = 1; v < V; ++v) {
        if (row[v] > maxv) { maxv = row[v]; best = v; }
      }
      if (t >= 4) {
        int prev_after4 = (t == 4) ? -1 : prev;
        if (best != 0 && best != prev_after4) {
          // Compute frame softmax entropy
          double sum = 0.0;
          for (int v = 0; v < V; ++v) sum += std::exp(static_cast<double>(row[v] - maxv));
          double inv_sum = 1.0 / sum;
          double h = 0.0;
          for (int v = 0; v < V; ++v) {
            double p = std::exp(static_cast<double>(row[v] - maxv)) * inv_sum;
            h -= p * std::log(std::max(p, 1e-30));
          }
          entropies.push_back(h);
        }
      }
      if (best != 0 && best != prev) {
        ids.push_back(best);
      }
      prev = best;
    }

    // Build text from ids[4:] (first 4 non-blank tokens are language/emotion/event/itn tags)
    std::string text;
    for (size_t i = 4; i < ids.size(); ++i) {
      int id = ids[i];
      if (id >= 0 && id < static_cast<int>(tokens_.size())) text += tokens_[id];
    }
    // Strip leading/trailing ASCII whitespace
    size_t a = text.find_first_not_of(" \t\r\n");
    size_t b = text.find_last_not_of(" \t\r\n");
    res.raw = (a == std::string::npos) ? "" : text.substr(a, b - a + 1);

    if (!entropies.empty()) {
      std::sort(entropies.begin(), entropies.end());
      if (entropies.size() == 1) res.entropy = entropies[0];
      else res.entropy = 0.5 * (entropies[entropies.size() - 1] + entropies[entropies.size() - 2]);
    }
    return res;
  }

 private:
  static FbankConfig make_cfg() {
    FbankConfig c;
    c.hamming = true;
    c.snip_edges = true;
    c.high_freq = 0.0f;
    return c;
  }

  static std::vector<float> parse_csv_floats(const std::string &s) {
    std::vector<float> out;
    std::stringstream ss(s);
    std::string item;
    while (std::getline(ss, item, ',')) {
      if (!item.empty()) out.push_back(std::stof(item));
    }
    return out;
  }

  Ort::MemoryInfo mem_;
  FbankExtractor fbank_;
  std::unique_ptr<Ort::Session> sess_;
  std::vector<float> neg_mean_, inv_std_;
  int without_itn_ = 15, with_itn_ = 14;
  std::vector<std::string> tokens_;
};

}  // namespace nova_voice
