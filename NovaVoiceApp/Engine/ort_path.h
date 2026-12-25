// Cross-platform ONNX Runtime path helper (UTF-8 std::string -> ORTCHAR_T string).
#pragma once

#include <onnxruntime_cxx_api.h>
#include <string>
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

namespace nova_voice {

#ifdef _WIN32
using OrtPathString = std::wstring;
inline OrtPathString to_ort_path(const std::string &utf8) {
  if (utf8.empty()) return {};
  int n = MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (n <= 0) return {};
  std::wstring out(static_cast<size_t>(n), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), out.data(), n);
  return out;
}
#else
using OrtPathString = std::string;
inline OrtPathString to_ort_path(const std::string &utf8) { return utf8; }
#endif

}  // namespace nova_voice
