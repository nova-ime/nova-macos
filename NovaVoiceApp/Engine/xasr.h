// Native C++ streaming Zipformer2 INT8 (X-ASR) via ONNX Runtime C++ API.
// Supports lazy loading, incremental pre-encoding, and cooperative cancellation.
#pragma once

#include "fbank.h"
#include "ort_path.h"
#include <onnxruntime_cxx_api.h>
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <string>
#include <vector>

namespace nova_voice {

class NativeXASR {
 public:
  NativeXASR(Ort::Env &env, std::string root_dir, int threads = 4)
      : env_(env),
        root_(std::move(root_dir)),
        threads_(threads),
        mem_(Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault)),
        fbank_(make_cfg()) {}

  bool is_loaded() const { return loaded_.load(std::memory_order_acquire); }

  bool available() const {
    namespace fs = std::filesystem;
    bool has_enc = fs::is_regular_file(root_ + "/encoder-480ms.int8.onnx") ||
                   fs::is_regular_file(root_ + "/encoder-480ms.onnx");
    return has_enc && fs::is_regular_file(root_ + "/decoder-480ms.onnx") &&
           fs::is_regular_file(root_ + "/joiner-480ms.onnx") &&
           fs::is_regular_file(root_ + "/cjk.txt");
  }

  void reset_stream() {
    std::lock_guard<std::mutex> lk(stream_mu_);
    stream_.reset();
  }

  // Incrementally advance encoder during live speech ONLY if already loaded.
  bool preencode(const float *chunk, size_t n, bool reset) {
    if (!is_loaded()) return false;
    std::lock_guard<std::mutex> lk(stream_mu_);
    if (reset || !stream_) stream_ = make_stream();
    if (n > 0) {
      stream_->pcm.insert(stream_->pcm.end(), chunk, chunk + n);
      advance_stream(*stream_, false, nullptr);
    }
    return true;
  }

  std::string recognize(const float *pcm, size_t n, std::atomic<bool> *cancel = nullptr,
                        bool use_stream = false, float pad_sec = 0.6f) {
    ensure_loaded();
    std::unique_ptr<StreamState> st;
    {
      std::lock_guard<std::mutex> lk(stream_mu_);
      if (use_stream && stream_ && !stream_->pcm.empty() && stream_->pcm.size() <= n) {
        st = std::move(stream_);
      } else {
        stream_.reset();
      }
    }
    if (!st) st = make_stream();
    if (st->pcm.size() < n) {
      st->pcm.insert(st->pcm.end(), pcm + st->pcm.size(), pcm + n);
    }
    const size_t pad = static_cast<size_t>(16000.0f * pad_sec);
    st->pcm.insert(st->pcm.end(), pad, 0.0f);
    if (!advance_stream(*st, true, cancel)) return "";

    std::string out;
    for (size_t i = 2; i < st->hyp.size(); ++i) {
      int64_t id = st->hyp[i];
      if (id >= 0 && id < static_cast<int64_t>(tokens_.size())) out += tokens_[id];
    }
    size_t a = out.find_first_not_of(" \t\r\n");
    size_t b = out.find_last_not_of(" \t\r\n");
    return (a == std::string::npos) ? "" : out.substr(a, b - a + 1);
  }

 private:
  struct StateSpec {
    std::string name;
    std::vector<int64_t> shape;
    size_t count = 1;
    bool is_int64 = false;
  };

  struct StreamState {
    std::vector<float> pcm;
    std::vector<float> feats;  // [computed_frames * 80]
    int computed_frames = 0;
    int pos = 0;
    std::vector<std::vector<float>> fstates;
    std::vector<std::vector<int64_t>> istates;
    std::vector<std::vector<int64_t>> shapes;
    std::vector<int64_t> hyp = {0, 0};
    std::vector<float> dec_out;
    std::vector<float> fbuf, fre, fim;
  };

  static FbankConfig make_cfg() {
    FbankConfig c;
    c.hamming = false;      // Povey (Kaldi default)
    c.snip_edges = false;
    c.high_freq = -400.0f;
    return c;
  }

  void ensure_loaded() {
    if (loaded_.load(std::memory_order_acquire)) return;
    std::lock_guard<std::mutex> lk(load_mu_);
    if (loaded_.load(std::memory_order_relaxed)) return;

    namespace fs = std::filesystem;
    std::string enc_path = root_ + "/encoder-480ms.int8.onnx";
    if (!fs::is_regular_file(enc_path)) enc_path = root_ + "/encoder-480ms.onnx";

    Ort::SessionOptions so;
    so.SetIntraOpNumThreads(threads_);
    so.SetInterOpNumThreads(1);
    so.DisableCpuMemArena();
    so.DisableMemPattern();
    auto w_enc = to_ort_path(enc_path);
    enc_ = std::make_unique<Ort::Session>(env_, w_enc.c_str(), so);

    Ort::SessionOptions so1;
    so1.SetIntraOpNumThreads(1);
    so1.SetInterOpNumThreads(1);
    so1.DisableCpuMemArena();
    so1.DisableMemPattern();
    auto w_dec = to_ort_path(root_ + "/decoder-480ms.onnx");
    auto w_join = to_ort_path(root_ + "/joiner-480ms.onnx");
    dec_ = std::make_unique<Ort::Session>(env_, w_dec.c_str(), so1);
    join_ = std::make_unique<Ort::Session>(env_, w_join.c_str(), so1);

    Ort::AllocatorWithDefaultOptions alloc;
    auto meta = enc_->GetModelMetadata();
    T_ = std::stoi(meta.LookupCustomMetadataMapAllocated("T", alloc).get());
    step_ = std::stoi(meta.LookupCustomMetadataMapAllocated("decode_chunk_len", alloc).get());

    size_t n_in = enc_->GetInputCount();
    enc_in_names_str_.reserve(n_in);
    for (size_t i = 0; i < n_in; ++i) {
      std::string name(enc_->GetInputNameAllocated(i, alloc).get());
      enc_in_names_str_.push_back(name);
      if (i > 0) {
        auto type_info = enc_->GetInputTypeInfo(i);
        auto ti = type_info.GetTensorTypeAndShapeInfo();
        StateSpec sp;
        sp.name = name;
        sp.is_int64 = (ti.GetElementType() == ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64);
        sp.shape = ti.GetShape();
        sp.count = 1;
        for (auto &d : sp.shape) {
          if (d <= 0) d = 1;
          sp.count *= static_cast<size_t>(d);
        }
        specs_.push_back(std::move(sp));
      }
    }
    for (const auto &s : enc_in_names_str_) enc_in_names_.push_back(s.c_str());

    size_t n_out = enc_->GetOutputCount();
    enc_out_names_str_.reserve(n_out);
    for (size_t i = 0; i < n_out; ++i) {
      enc_out_names_str_.push_back(enc_->GetOutputNameAllocated(i, alloc).get());
    }
    for (const auto &s : enc_out_names_str_) enc_out_names_.push_back(s.c_str());

    std::ifstream tf(root_ + "/cjk.txt");
    if (!tf) throw std::runtime_error("cannot open cjk.txt");
    std::string line;
    while (std::getline(tf, line)) {
      if (line.empty()) continue;
      auto sp = line.rfind(' ');
      if (sp == std::string::npos) continue;
      int id = std::stoi(line.substr(sp + 1));
      std::string tok = line.substr(0, sp);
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

    loaded_.store(true, std::memory_order_release);
  }

  std::unique_ptr<StreamState> make_stream() {
    auto st = std::make_unique<StreamState>();
    st->fbuf.resize(512);
    st->fre.resize(512);
    st->fim.resize(512);
    st->fstates.resize(specs_.size());
    st->istates.resize(specs_.size());
    st->shapes.resize(specs_.size());
    for (size_t i = 0; i < specs_.size(); ++i) {
      st->shapes[i] = specs_[i].shape;
      if (specs_[i].is_int64) st->istates[i].assign(specs_[i].count, 0);
      else st->fstates[i].assign(specs_[i].count, 0.0f);
    }
    run_decoder(st->hyp, st->dec_out);
    return st;
  }

  void run_decoder(const std::vector<int64_t> &hyp, std::vector<float> &out) {
    int64_t y[2] = {hyp[hyp.size() - 2], hyp[hyp.size() - 1]};
    const int64_t y_shape[2] = {1, 2};
    const char *in_n[1] = {"y"};
    const char *out_n[1] = {"decoder_out"};
    Ort::Value inp = Ort::Value::CreateTensor<int64_t>(mem_, y, 2, y_shape, 2);
    auto res = dec_->Run(Ort::RunOptions{nullptr}, in_n, &inp, 1, out_n, 1);
    const float *p = res[0].GetTensorData<float>();
    size_t sz = res[0].GetTensorTypeAndShapeInfo().GetElementCount();
    out.assign(p, p + sz);
  }

  bool advance_stream(StreamState &st, bool finished, std::atomic<bool> *cancel) {
    int ready = fbank_.num_frames_for(st.pcm.size(), finished);
    if (ready > st.computed_frames) {
      st.feats.resize(static_cast<size_t>(ready) * 80);
      for (int f = st.computed_frames; f < ready; ++f) {
        fbank_.compute_one(st.pcm.data(), st.pcm.size(), f,
                           st.feats.data() + static_cast<size_t>(f) * 80,
                           st.fbuf, st.fre, st.fim);
      }
      st.computed_frames = ready;
    }

    const int64_t x_shape[3] = {1, T_, 80};
    const int64_t j_shape[2] = {1, 512};
    const char *j_in[2] = {"encoder_out", "decoder_out"};
    const char *j_out[1] = {"logit"};

    while (st.pos + T_ <= st.computed_frames) {
      if (cancel && cancel->load(std::memory_order_acquire)) return false;

      std::vector<Ort::Value> inputs;
      inputs.reserve(1 + specs_.size());
      inputs.push_back(Ort::Value::CreateTensor<float>(
          mem_, st.feats.data() + static_cast<size_t>(st.pos) * 80,
          static_cast<size_t>(T_) * 80, x_shape, 3));
      for (size_t i = 0; i < specs_.size(); ++i) {
        if (specs_[i].is_int64) {
          inputs.push_back(Ort::Value::CreateTensor<int64_t>(
              mem_, st.istates[i].data(), st.istates[i].size(),
              st.shapes[i].data(), st.shapes[i].size()));
        } else {
          inputs.push_back(Ort::Value::CreateTensor<float>(
              mem_, st.fstates[i].data(), st.fstates[i].size(),
              st.shapes[i].data(), st.shapes[i].size()));
        }
      }

      auto outs = enc_->Run(Ort::RunOptions{nullptr},
                            enc_in_names_.data(), inputs.data(), inputs.size(),
                            enc_out_names_.data(), enc_out_names_.size());

      auto eo_shape = outs[0].GetTensorTypeAndShapeInfo().GetShape();
      const int frames = static_cast<int>(eo_shape[1]);
      const int dim = static_cast<int>(eo_shape[2]);
      const float *eo = outs[0].GetTensorData<float>();

      // Update streaming states
      for (size_t i = 0; i < specs_.size(); ++i) {
        auto ti = outs[i + 1].GetTensorTypeAndShapeInfo();
        st.shapes[i] = ti.GetShape();
        size_t cnt = ti.GetElementCount();
        if (specs_[i].is_int64) {
          const int64_t *p = outs[i + 1].GetTensorData<int64_t>();
          st.istates[i].assign(p, p + cnt);
        } else {
          const float *p = outs[i + 1].GetTensorData<float>();
          st.fstates[i].assign(p, p + cnt);
        }
      }

      // Greedy joiner loop (pure C++, zero Python call overhead!)
      std::vector<float> eframe(dim);
      for (int t = 0; t < frames; ++t) {
        const float *ep = eo + static_cast<size_t>(t) * dim;
        std::copy(ep, ep + dim, eframe.data());
        std::array<Ort::Value, 2> jin = {
            Ort::Value::CreateTensor<float>(mem_, eframe.data(), dim, j_shape, 2),
            Ort::Value::CreateTensor<float>(mem_, st.dec_out.data(), st.dec_out.size(), j_shape, 2),
        };
        auto jres = join_->Run(Ort::RunOptions{nullptr}, j_in, jin.data(), 2, j_out, 1);
        const float *logits = jres[0].GetTensorData<float>();
        size_t V = jres[0].GetTensorTypeAndShapeInfo().GetElementCount();
        size_t best = 0;
        float maxv = logits[0];
        for (size_t v = 1; v < V; ++v) {
          if (logits[v] > maxv) { maxv = logits[v]; best = v; }
        }
        if (best != 0) {
          st.hyp.push_back(static_cast<int64_t>(best));
          run_decoder(st.hyp, st.dec_out);
        }
      }
      st.pos += step_;
    }
    return true;
  }

  Ort::Env &env_;
  std::string root_;
  int threads_;
  Ort::MemoryInfo mem_;
  FbankExtractor fbank_;
  std::atomic<bool> loaded_{false};
  std::mutex load_mu_, stream_mu_;
  std::unique_ptr<Ort::Session> enc_, dec_, join_;
  int T_ = 61, step_ = 48;
  std::vector<StateSpec> specs_;
  std::vector<std::string> enc_in_names_str_, enc_out_names_str_;
  std::vector<const char *> enc_in_names_, enc_out_names_;
  std::vector<std::string> tokens_;
  std::unique_ptr<StreamState> stream_;
};

}  // namespace nova_voice
