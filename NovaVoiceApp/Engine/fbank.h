// Exact Kaldi-compatible 80-bin log-Mel Fbank in pure C++17 (batch & streaming).
// Matches kaldi-native-fbank for both SenseVoice (hamming, snip_edges=true, high_freq=0)
// and Zipformer2/X-ASR (povey, snip_edges=false, high_freq=-400).
#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <vector>
#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

namespace nova_voice {

struct FbankConfig {
  int sample_rate = 16000;
  int frame_length = 400;   // 25 ms
  int frame_shift = 160;    // 10 ms
  int fft_size = 512;
  int num_bins = 80;
  float low_freq = 20.0f;
  float high_freq = 0.0f;   // <= 0 means Nyquist + high_freq
  float preemph = 0.97f;
  bool hamming = false;     // false => Povey (Kaldi default)
  bool snip_edges = true;
};

class FbankExtractor {
 public:
  explicit FbankExtractor(const FbankConfig &cfg) : cfg_(cfg) {
    init_window();
    init_mel_banks();
    init_fft_tables();
  }

  // Batch extraction: returns [num_frames * num_bins] row-major float32.
  std::vector<float> compute(const float *pcm, size_t n, int *out_frames = nullptr) const {
    const int nframes = num_frames_for(n, true);
    if (out_frames) *out_frames = nframes;
    if (nframes <= 0) return {};
    std::vector<float> out(static_cast<size_t>(nframes) * cfg_.num_bins);
    std::vector<float> buf(cfg_.fft_size);
    std::vector<float> re(cfg_.fft_size), im(cfg_.fft_size);
    for (int f = 0; f < nframes; ++f) {
      extract_frame(pcm, n, f, buf.data());
      compute_mel_frame(buf.data(), re.data(), im.data(), out.data() + static_cast<size_t>(f) * cfg_.num_bins);
    }
    return out;
  }

  int num_frames_for(size_t n, bool finished) const {
    if (cfg_.snip_edges) {
      if (n < static_cast<size_t>(cfg_.frame_length)) return 0;
      return static_cast<int>(1 + (n - cfg_.frame_length) / cfg_.frame_shift);
    }
    if (!finished) {
      // Only emit frames whose right edge doesn't need future reflection.
      const int half_win = cfg_.frame_length / 2;
      if (static_cast<int>(n) < half_win + cfg_.frame_shift / 2) return 0;
      int max_f = (static_cast<int>(n) - half_win - cfg_.frame_shift / 2) / cfg_.frame_shift;
      return std::max(0, max_f + 1);
    }
    return static_cast<int>((n + cfg_.frame_shift / 2) / cfg_.frame_shift);
  }

  void compute_one(const float *pcm, size_t n, int frame_idx, float *out_mel,
                   std::vector<float> &buf, std::vector<float> &re, std::vector<float> &im) const {
    extract_frame(pcm, n, frame_idx, buf.data());
    compute_mel_frame(buf.data(), re.data(), im.data(), out_mel);
  }

  int num_bins() const { return cfg_.num_bins; }

 private:
  FbankConfig cfg_;
  std::vector<float> window_;
  struct MelBin {
    int first_bin = 0;
    std::vector<float> weights;
  };
  std::vector<MelBin> mel_bins_;
  std::vector<float> cos_tab_, sin_tab_;
  std::vector<int> bitrev_;

  static float mel_scale(float freq) {
    return 1127.0f * std::log(1.0f + freq / 700.0f);
  }

  void init_window() {
    window_.resize(cfg_.frame_length);
    const double two_pi = 2.0 * M_PI / (cfg_.frame_length - 1);
    for (int i = 0; i < cfg_.frame_length; ++i) {
      if (cfg_.hamming) {
        window_[i] = static_cast<float>(0.54 - 0.46 * std::cos(two_pi * i));
      } else {
        window_[i] = static_cast<float>(std::pow(0.5 - 0.5 * std::cos(two_pi * i), 0.85));
      }
    }
  }

  void init_mel_banks() {
    const float nyquist = 0.5f * cfg_.sample_rate;
    const float hi = (cfg_.high_freq <= 0.0f) ? (nyquist + cfg_.high_freq) : cfg_.high_freq;
    const float mel_low = mel_scale(cfg_.low_freq);
    const float mel_hi = mel_scale(hi);
    const float mel_delta = (mel_hi - mel_low) / (cfg_.num_bins + 1);
    const float fft_bin_width = static_cast<float>(cfg_.sample_rate) / cfg_.fft_size;
    const int num_fft_bins = cfg_.fft_size / 2;

    mel_bins_.resize(cfg_.num_bins);
    for (int b = 0; b < cfg_.num_bins; ++b) {
      float left_mel = mel_low + b * mel_delta;
      float center_mel = mel_low + (b + 1) * mel_delta;
      float right_mel = mel_low + (b + 2) * mel_delta;
      int first = -1, last = -1;
      std::vector<float> tmp(num_fft_bins, 0.0f);
      for (int i = 0; i < num_fft_bins; ++i) {
        float mel = mel_scale(fft_bin_width * i);
        if (mel > left_mel && mel < right_mel) {
          float w = (mel <= center_mel)
                        ? (mel - left_mel) / (center_mel - left_mel)
                        : (right_mel - mel) / (right_mel - center_mel);
          tmp[i] = w;
          if (first < 0) first = i;
          last = i;
        }
      }
      if (first >= 0) {
        mel_bins_[b].first_bin = first;
        mel_bins_[b].weights.assign(tmp.begin() + first, tmp.begin() + last + 1);
      }
    }
  }

  void init_fft_tables() {
    const int N = cfg_.fft_size;
    int bits = 0;
    while ((1 << bits) < N) ++bits;
    bitrev_.resize(N);
    for (int i = 0; i < N; ++i) {
      int r = 0;
      for (int b = 0; b < bits; ++b) r = (r << 1) | ((i >> b) & 1);
      bitrev_[i] = r;
    }
    cos_tab_.resize(N / 2);
    sin_tab_.resize(N / 2);
    for (int i = 0; i < N / 2; ++i) {
      double ang = -2.0 * M_PI * i / N;
      cos_tab_[i] = static_cast<float>(std::cos(ang));
      sin_tab_[i] = static_cast<float>(std::sin(ang));
    }
  }

  static int reflect_index(int idx, int len) {
    while (idx < 0 || idx >= len) {
      if (idx < 0) idx = -idx - 1;
      if (idx >= len) idx = 2 * len - 1 - idx;
    }
    return idx;
  }

  void extract_frame(const float *pcm, size_t n, int frame_idx, float *buf) const {
    const int len = static_cast<int>(n);
    const int W = cfg_.frame_length;
    if (cfg_.snip_edges) {
      const int start = frame_idx * cfg_.frame_shift;
      for (int i = 0; i < W; ++i) buf[i] = pcm[start + i];
    } else {
      const int start = frame_idx * cfg_.frame_shift + cfg_.frame_shift / 2 - W / 2;
      for (int i = 0; i < W; ++i) {
        int idx = start + i;
        if (idx < 0 || idx >= len) idx = reflect_index(idx, len);
        buf[i] = pcm[idx];
      }
    }
    // Remove DC offset
    double sum = 0.0;
    for (int i = 0; i < W; ++i) sum += buf[i];
    const float mean = static_cast<float>(sum / W);
    for (int i = 0; i < W; ++i) buf[i] -= mean;

    // Pre-emphasis
    if (cfg_.preemph != 0.0f) {
      for (int i = W - 1; i > 0; --i) buf[i] -= cfg_.preemph * buf[i - 1];
      buf[0] -= cfg_.preemph * buf[0];
    }
    // Apply window & zero-pad to fft_size
    for (int i = 0; i < W; ++i) buf[i] *= window_[i];
    for (int i = W; i < cfg_.fft_size; ++i) buf[i] = 0.0f;
  }

  void compute_mel_frame(const float *buf, float *re, float *im, float *out_mel) const {
    const int N = cfg_.fft_size;
    for (int i = 0; i < N; ++i) {
      re[bitrev_[i]] = buf[i];
      im[bitrev_[i]] = 0.0f;
    }
    for (int len = 2; len <= N; len <<= 1) {
      const int half = len >> 1;
      const int step = N / len;
      for (int i = 0; i < N; i += len) {
        for (int j = 0; j < half; ++j) {
          const float wr = cos_tab_[j * step];
          const float wi = sin_tab_[j * step];
          const int u = i + j;
          const int v = u + half;
          const float tr = wr * re[v] - wi * im[v];
          const float ti = wr * im[v] + wi * re[v];
          re[v] = re[u] - tr;
          im[v] = im[u] - ti;
          re[u] += tr;
          im[u] += ti;
        }
      }
    }
    const float eps = std::numeric_limits<float>::epsilon();
    for (int b = 0; b < cfg_.num_bins; ++b) {
      const auto &mb = mel_bins_[b];
      float energy = 0.0f;
      const int f0 = mb.first_bin;
      const int sz = static_cast<int>(mb.weights.size());
      for (int k = 0; k < sz; ++k) {
        const int idx = f0 + k;
        energy += (re[idx] * re[idx] + im[idx] * im[idx]) * mb.weights[k];
      }
      out_mel[b] = std::log(std::max(energy, eps));
    }
  }
};

}  // namespace nova_voice
