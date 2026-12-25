// Native C++ Silero VAD via ONNX Runtime C++ API.
// Zero residual state across utterances (fresh h/c zeros per call).
#pragma once

#include "ort_path.h"
#include <onnxruntime_cxx_api.h>
#include <algorithm>
#include <array>
#include <cstdint>
#include <string>
#include <vector>

namespace nova_voice {

class SileroVAD {
 public:
  SileroVAD(Ort::Env &env, const std::string &model_path)
      : mem_(Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault)) {
    Ort::SessionOptions opt;
    opt.SetIntraOpNumThreads(1);
    opt.SetInterOpNumThreads(1);
    opt.DisableCpuMemArena();
    opt.DisableMemPattern();
    auto wpath = to_ort_path(model_path);
    sess_ = std::make_unique<Ort::Session>(env, wpath.c_str(), opt);
  }

  // Matches worker.py speech(x): threshold=0.5, min_speech_duration=0.25s (8 windows of 512 @ 16kHz).
  bool has_speech(const float *pcm, size_t n) {
    constexpr size_t W = 512;
    constexpr int min_speech_windows = 8;  // 8 * 32ms = 256ms
    constexpr float threshold = 0.5f;

    std::vector<float> h(2 * 1 * 64, 0.0f);
    std::vector<float> c(2 * 1 * 64, 0.0f);
    std::array<float, W> xbuf{};

    const int64_t x_shape[2] = {1, static_cast<int64_t>(W)};
    const int64_t hc_shape[3] = {2, 1, 64};
    const char *in_names[3] = {"x", "h", "c"};
    const char *out_names[3] = {"prob", "new_h", "new_c"};

    int consecutive = 0;
    const size_t total = ((n + W - 1) / W) * W;
    for (size_t off = 0; off < total; off += W) {
      size_t take = (off < n) ? std::min(W, n - off) : 0;
      if (take > 0) std::copy(pcm + off, pcm + off + take, xbuf.data());
      if (take < W) std::fill(xbuf.data() + take, xbuf.data() + W, 0.0f);

      std::array<Ort::Value, 3> inputs = {
          Ort::Value::CreateTensor<float>(mem_, xbuf.data(), W, x_shape, 2),
          Ort::Value::CreateTensor<float>(mem_, h.data(), h.size(), hc_shape, 3),
          Ort::Value::CreateTensor<float>(mem_, c.data(), c.size(), hc_shape, 3),
      };
      auto outputs = sess_->Run(Ort::RunOptions{nullptr}, in_names, inputs.data(), 3, out_names, 3);
      float prob = outputs[0].GetTensorData<float>()[0];
      const float *nh = outputs[1].GetTensorData<float>();
      const float *nc = outputs[2].GetTensorData<float>();
      std::copy(nh, nh + h.size(), h.data());
      std::copy(nc, nc + c.size(), c.data());

      if (prob >= threshold) {
        if (++consecutive >= min_speech_windows) return true;
      } else {
        consecutive = 0;
      }
    }
    return false;
  }

 private:
  Ort::MemoryInfo mem_;
  std::unique_ptr<Ort::Session> sess_;
};

}  // namespace nova_voice
