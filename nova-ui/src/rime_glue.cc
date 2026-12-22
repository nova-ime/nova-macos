// 基于 librime C API 的便捷层，见 nova_ui_rime.h。
#ifdef NOVA_UI_RIME_STDBOOL
#include <rime_api_stdbool.h>
#endif
#include <rime_api.h>

#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "../include/nova_ui_rime.h"

#ifdef NOVA_UI_RIME_STDBOOL
using Api = RimeApi_stdbool;
#else
using Api = RimeApi;
#endif

namespace {

constexpr int kKeyPageUp = 0xff55;
constexpr int kKeyPageDown = 0xff56;
constexpr int kKeyF20 = 0xffd1;

Api* A(void* api) { return static_cast<Api*>(api); }

// 属性不存在或放不进缓冲区时为 false。
// 属性比缓冲区长时，librime 的 strncpy 不补结尾的 0。这时当作没有这个属性，不往缓冲区外面读。
bool Property(void* api, uintptr_t session, const char* name, size_t capacity, std::string* out) {
  std::vector<char> buffer(capacity, 0);
  if (!A(api)->get_property(session, name, buffer.data(), capacity) || buffer[capacity - 1] != 0) return false;
  *out = buffer.data();
  return true;
}

// 繁体输出（会话属性 nova_output，见 librime 补丁里的 RimeNovaOutputConvert）：只转给界面看的文字，
// 引擎里的词块树、候选、学词一律是简体。没设 nova_output 时原样返回。
std::string Output(const std::string& config, const char* text) {
  if (!text) return std::string();
  if (config.empty() || !*text) return text;
  char* converted = RimeNovaOutputConvert(config.c_str(), text);
  if (!converted) return text;
  std::string out = converted;
  RimeNovaOutputFree(converted);
  return out;
}

size_t Utf16Length(const std::string& s) {
  size_t n = 0;
  for (unsigned char c : s) {
    if ((c & 0xC0) != 0x80) n += (c >= 0xF0) ? 2 : 1;
  }
  return n;
}

}  // namespace

NovaUIContentHandle* nova_ui_rime_assemble(void* api, uintptr_t session, const NovaUIAssembleInput* base) {
  NovaUIAssembleInput in = *base;
  const char* input = A(api)->get_input(session);
  std::string tree, list, cursor, raw, map, caret, pending, alt_start;
  const bool has_tree = Property(api, session, "nova_tree", 8192, &tree);
  const bool has_list = Property(api, session, "nova_list", 1024, &list);
  const bool has_cursor = Property(api, session, "nova_cursor", 32, &cursor);
  const bool has_raw = Property(api, session, "nova_qp_raw", 4096, &raw);
  const bool has_map = Property(api, session, "nova_qp_map", 16384, &map);
  const bool has_caret = Property(api, session, "nova_qp_caret", 64, &caret);
  const bool has_pending = Property(api, session, "nova_pending_prefix", 4096, &pending);
  const bool has_alt_start = Property(api, session, "nova_alt_label_start", 16, &alt_start);
  in.input = input ? input : "";
  in.prop_tree = has_tree ? tree.c_str() : nullptr;
  in.prop_list = has_list ? list.c_str() : nullptr;
  in.prop_cursor = has_cursor ? cursor.c_str() : nullptr;
  in.prop_qp_raw = has_raw ? raw.c_str() : nullptr;
  in.prop_qp_map = has_map ? map.c_str() : nullptr;
  in.prop_qp_caret = has_caret ? caret.c_str() : nullptr;
  in.prop_pending_prefix = has_pending ? pending.c_str() : nullptr;
  in.prop_alt_label_start = has_alt_start ? alt_start.c_str() : nullptr;

  in.prop_annotations = nullptr;
  std::string annotations, source, generation, scheme;
  if (has_tree && Property(api, session, "nova_annotations", 1024, &annotations) && !annotations.empty()) {
    Property(api, session, "nova_aux_scheme", 256, &scheme);
    Property(api, session, "nova_plugins_gen", 64, &generation);
    if (Property(api, session, "nova_annotation_source", 16384, &source) &&
        source == std::string(in.input) + "\n" + cursor + "\n" + generation + "\n" + scheme + "\n" + tree)
      in.prop_annotations = annotations.c_str();
  }
  std::string output;
  Property(api, session, "nova_output", 64, &output);
  std::vector<std::string> texts;
  std::vector<const char*> text_ptrs;
  std::string preedit;
  if (!output.empty()) {
    if (has_tree) tree = Output(output, tree.c_str());
    if (has_list) list = Output(output, list.c_str());
    if (has_pending) pending = Output(output, pending.c_str());
    in.prop_tree = has_tree ? tree.c_str() : nullptr;
    in.prop_list = has_list ? list.c_str() : nullptr;
    in.prop_pending_prefix = has_pending ? pending.c_str() : nullptr;
    if (in.texts && in.count > 0) {
      texts.reserve(in.count);
      for (int i = 0; i < in.count; ++i) texts.push_back(Output(output, in.texts[i]));
      for (const auto& t : texts) text_ptrs.push_back(t.c_str());
      in.texts = text_ptrs.data();
    }
    // 预编辑带 UTF-16 下标的选中范围：转换后长度变了（s2twp 会改词）就不转，免得高亮错位。
    if (in.preedit) {
      preedit = Output(output, in.preedit);
      if (Utf16Length(preedit) == Utf16Length(in.preedit)) in.preedit = preedit.c_str();
    }
  }
  return nova_ui_assemble(&in);
}

int nova_ui_rime_pin_alternative(void* api, uintptr_t session, int label) {
  return A(api)->process_key(session, 0x30 + label, 0) ? 1 : 0;
}

int nova_ui_rime_move_cursor(void* api, uintptr_t session, int position) {
  A(api)->set_property(session, "nova_jump_before", "");
  A(api)->set_property(session, "nova_cursor", std::to_string(position).c_str());
  return A(api)->process_key(session, kKeyF20, 0) ? 1 : 0;
}

// 全拼的拼音光标：lua/nova_quanpin.lua 收到 F20 时按 nova_qp_click 移光标。
int nova_ui_rime_move_letter_cursor(void* api, uintptr_t session, int letter) {
  A(api)->set_property(session, "nova_qp_click", std::to_string(letter).c_str());
  return A(api)->process_key(session, kKeyF20, 0) ? 1 : 0;
}

int nova_ui_rime_turn_page(void* api, uintptr_t session, int up) {
  return A(api)->process_key(session, up ? kKeyPageUp : kKeyPageDown, 0) ? 1 : 0;
}

int nova_ui_rime_select_candidate(void* api, uintptr_t session, int index) {
  return A(api)->select_candidate_on_current_page(session, static_cast<size_t>(index)) ? 1 : 0;
}

char* nova_ui_rime_output(void* api, uintptr_t session, const char* text) {
  if (!text) return nullptr;
  std::string output;
  Property(api, session, "nova_output", 64, &output);
  const std::string out = Output(output, text);
  char* buffer = static_cast<char*>(std::malloc(out.size() + 1));
  if (buffer) std::memcpy(buffer, out.c_str(), out.size() + 1);
  return buffer;
}
