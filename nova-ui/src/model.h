// 内部头文件：解析和内容组装用到的小工具，不对外。
#ifndef NOVA_UI_MODEL_H_
#define NOVA_UI_MODEL_H_

#include <cstdint>
#include <string>
#include <vector>

#include "../include/nova_ui.h"

namespace nova {

// 和 Swift 的 Int(String) 一致：可选的 +/-，后面全是数字，放得下就行；不然算解析失败。
bool ParseInt(const std::string& s, int* out);

// UTF-8 字符串按 UTF-16 码元数的长度。
int Utf16Length(const std::string& s);

struct BlockStore {
  std::string flags, page, word;
  std::vector<std::string> alt_texts;
  NovaUIBlock block;
  std::vector<NovaUIChoice> alts;
};

// 供 layout.cc 读取的无副作用主题快照（不修改 const NovaUITheme*）。
struct ResolvedThemeStyle {
  double font_size = 15;
  double preedit_size = 0;  // 0 表示跟随 font_size
  double card_radius = 10;
  double chip_radius = 6;
  double edge = 10;
  double chip_padding = 8;
  double column_gap = 12;
  double row_height = 1.5;
  double chip_height = 1.6;
  double preedit_gap = 6;
  NovaUISelectedCharStyle selected_char_style = NOVA_SELECTED_CHAR_UNDERLINE;
  NovaUIPreviewAltStyle preview_alt_style = NOVA_PREVIEW_ALT_DASHED;
  NovaUILayoutMode mode = NOVA_LAYOUT_SEGMENTED;
  NovaUIBackdrop backdrop = NOVA_BACKDROP_AUTO;
  NovaUIPreeditPosition preedit_position = NOVA_PREEDIT_AUTO;
  NovaUIConnectorStyle connector = NOVA_CONNECTOR_BAR;
  NovaUIBranchStyle branch = NOVA_BRANCH_ROUNDED;
  NovaUIDividerStyle divider = NOVA_DIVIDER_NONE;
  NovaUISyllableSeparator syllable_separator = NOVA_SYLLABLE_SPACE;
  bool has_preedit_color = false;
  bool has_connector_color = false;
};

void FillResolvedThemeStyle(const NovaUITheme* theme, ResolvedThemeStyle* out);

}  // namespace nova

struct NovaUITree {
  std::vector<nova::BlockStore> stores;
  std::vector<NovaUIBlock> blocks;
};

struct NovaUIContentHandle {
  std::string preedit, letters;
  NovaUITree tree;
  std::vector<int> letter_map;
  std::vector<int> letter_breaks;
  std::string annotations;
  std::vector<std::string> label_s, text_s, comment_s;
  std::vector<NovaUICandidate> candidates;
  NovaUIContent view;
};

#endif
