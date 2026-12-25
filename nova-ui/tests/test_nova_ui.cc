// nova-ui 的单元测试：解析、内容组装、排版（用固定宽度的假测宽函数）。
// 构建运行：make -C nova-ui test
#include <cmath>
#include <filesystem>
#include <fstream>
#include <cstdio>
#include <cstring>
#include <set>
#include <string>
#include <vector>

#include "../include/nova_ui.h"
#include "../include/nova_skin.h"

static int g_failures = 0, g_checks = 0;
#define CHECK(cond)                                                          \
  do {                                                                       \
    g_checks++;                                                              \
    if (!(cond)) {                                                           \
      g_failures++;                                                          \
      std::printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond);            \
    }                                                                        \
  } while (0)
#define CHECK_NEAR(a, b) CHECK(std::fabs((a) - (b)) < 1e-9)
#define CHECK_STR(a, b) CHECK(std::string(a) == std::string(b))

// 假测宽：每个 Unicode 字符的宽度由字体角色决定，和平台无关，结果可以手算。
static double FakeMeasure(const char* text, NovaUIFont font, void*) {
  int chars = 0;
  for (const char* p = text; *p; p++) chars += (static_cast<unsigned char>(*p) & 0xC0) != 0x80;
  static const double per[] = {10, 6, 5, 8};
  return chars * per[font];
}

static const char US = '\x1F';
static std::string Line(const std::string& flags, int from, int to, const std::string& key, const std::string& word,
                        const std::vector<std::string>& alts = {}) {
  std::string s = flags + "\t" + std::to_string(from) + "\t" + std::to_string(to) + "\t" + key + "\t" + word;
  for (const auto& a : alts) s += "\t" + a;
  return s + "\n";
}

static void TestParse() {
  std::string tree = Line("0fp2/5h3", 0, 2, "wo", std::string("我") + US + "62", {std::string("窝") + US + "20", "沃"});
  tree += Line("1", 2, 4, "ni", "你");
  tree += Line("0cu", 4, 6, "hao", "好");
  tree += Line("0uo", 6, 8, "a", "啊");
  NovaUITree* t = nova_ui_tree_parse(tree.c_str());
  int n = 0;
  const NovaUIBlock* b = nova_ui_tree_blocks(t, &n);
  CHECK(n == 4);
  CHECK(b[0].from == 0 && b[0].to == 2 && b[0].focused && !b[0].pinned && !b[0].corrected && !b[0].uncertain);
  CHECK_STR(b[0].word.text, "我");
  CHECK(b[0].word.has_share && b[0].word.share == 62);
  CHECK(b[0].alt_count == 2);
  CHECK_STR(b[0].alts[0].text, "窝");
  CHECK(b[0].alts[0].has_share && b[0].alts[0].share == 20);
  CHECK_STR(b[0].alts[1].text, "沃");
  CHECK(!b[0].alts[1].has_share);
  CHECK_STR(b[0].page, "2/5");
  CHECK(b[0].has_current && b[0].current == 3);
  CHECK_STR(b[0].flags, "0fp2/5h3");
  CHECK(b[1].pinned && !b[1].focused);
  CHECK_STR(b[1].page, "");
  CHECK(!b[1].has_current);
  CHECK(b[2].corrected && b[2].uncertain);
  CHECK(b[3].overview && b[3].uncertain);
  CHECK(nova_ui_block_color(&b[1]) == NOVA_COLOR_GREEN);
  CHECK(nova_ui_block_color(&b[2]) == NOVA_COLOR_PURPLE);  // 紫优先于橙
  CHECK(nova_ui_block_color(&b[3]) == NOVA_COLOR_ORANGE);
  CHECK(nova_ui_block_color(&b[0]) == NOVA_COLOR_BLUE);
  CHECK_STR(nova_ui_block_tone(&b[2]), "purple");
  nova_ui_tree_free(t);

  // 空行被跳过；空字段也被跳过（和 Swift 的 split 默认行为一致）：后面的字段整体前移。
  t = nova_ui_tree_parse("0\t0\t2\t\t我\t窝\n\n0f\t2\t4\tshi\t是\n");
  b = nova_ui_tree_blocks(t, &n);
  CHECK(n == 2);
  CHECK_STR(b[0].word.text, "窝");  // 键是空字段被跳过，「我」落到第 3 位
  CHECK(b[0].alt_count == 0);
  CHECK_STR(b[1].word.text, "是");
  nova_ui_tree_free(t);

  t = nova_ui_tree_parse("\n");
  nova_ui_tree_blocks(t, &n);
  CHECK(n == 0);
  nova_ui_tree_free(t);
  t = nova_ui_tree_parse("x\tabc\t-3\tk\tw");  // 解析不了的数字按 0，负数照收
  b = nova_ui_tree_blocks(t, &n);
  CHECK(b[0].from == 0 && b[0].to == -3);
  nova_ui_tree_free(t);
  t = nova_ui_tree_parse("0f p3/x h\tk");  // p 后面不是「数字/数字」、h 后面没数字，都不算
  b = nova_ui_tree_blocks(t, &n);
  CHECK_STR(b[0].page, "");
  CHECK(!b[0].has_current);
  nova_ui_tree_free(t);
}

static void TestPalette() {
  double c[4];
  nova_ui_default_color(NOVA_COLOR_BLUE, c);
  CHECK_NEAR(c[0], 0x2f / 255.0);
  CHECK_NEAR(c[1], 0x6f / 255.0);
  CHECK_NEAR(c[2], 0xde / 255.0);
  CHECK_NEAR(c[3], 1);
  nova_ui_default_color(NOVA_COLOR_FOCUS, c);
  CHECK_NEAR(c[0], 0xf5 / 255.0);
  nova_ui_default_color(NOVA_COLOR_CARD, c);
  CHECK_NEAR(c[1], 0.13);
  CHECK_NEAR(nova_ui_font_size(NOVA_FONT_LABEL, 15), 10);   // round(10.2)
  CHECK_NEAR(nova_ui_font_size(NOVA_FONT_SHARE, 15), 9);    // round(9.3)
  CHECK_NEAR(nova_ui_font_size(NOVA_FONT_LETTER, 15), 14);  // round(13.5) 向远离 0 的方向
  CHECK_NEAR(nova_ui_font_size(NOVA_FONT_BODY, 15), 15);
}

struct Assembled {
  NovaUIContentHandle* h;
  const NovaUIContent* v;
  explicit Assembled(const NovaUIAssembleInput& in) : h(nova_ui_assemble(&in)), v(nova_ui_content_view(h)) {}
  ~Assembled() { nova_ui_content_free(h); }
};

static void TestAssemble() {
  const std::string tree = Line("0", 0, 2, "wo", "我") + Line("0", 2, 4, "ni", "你");
  const char* texts[] = {"我你", "我"};
  const char* comments[] = {"", "c"};
  NovaUIAssembleInput in = {};
  in.input = "woni";
  in.prop_tree = tree.c_str();
  in.num_candidates = 2;
  in.count = 2;
  in.texts = texts;
  in.comments = comments;
  in.preedit = "我你";
  in.sel_location = 0;
  in.sel_length = 2;
  in.highlighted = 0;
  {
    Assembled a(in);  // 显示树：字母行出现，preedit 清空，光标默认在末尾
    CHECK(a.v->block_count == 2);
    CHECK_STR(a.v->letters, "woni");
    CHECK(a.v->cursor == 4);
    CHECK_STR(a.v->preedit, "");
    CHECK(a.v->candidate_count == 2);
    CHECK_STR(a.v->candidates[0].label, "1");  // labels 缺时按序号补
    CHECK_STR(a.v->candidates[1].label, "2");
    CHECK_STR(a.v->candidates[1].comment, "c");
    CHECK(a.v->sel_location == 0 && a.v->sel_length == 2);
  }
  {
    NovaUIAssembleInput x = in;  // 翻页：看普通列表
    x.page_no = 1;
    Assembled a(x);
    CHECK(a.v->block_count == 0);
    CHECK_STR(a.v->letters, "");
    CHECK_STR(a.v->preedit, "我你");
  }
  {
    NovaUIAssembleInput x = in;  // 高亮移动
    x.highlighted = 1;
    Assembled a(x);
    CHECK(a.v->block_count == 0 && a.v->highlighted == 1);
  }
  {
    NovaUIAssembleInput x = in;  // nova_list 等于当前输入：列表已打开
    x.prop_list = "woni";
    Assembled a(x);
    CHECK(a.v->block_count == 0);
    x.prop_list = "wo";  // 是上一次输入留下的，不算
    Assembled b(x);
    CHECK(b.v->block_count == 2);
  }
  {
    NovaUIAssembleInput x = in;  // 没有候选
    x.num_candidates = 0;
    x.count = 0;
    Assembled a(x);
    CHECK(a.v->block_count == 0);
  }
  {
    NovaUIAssembleInput x = in;  // 只有一个字母：树是空行，没有词块，面板用字母行显示这个字母
    std::string one = "\n";
    x.prop_tree = one.c_str();
    x.input = "w";
    Assembled a(x);
    CHECK(a.v->block_count == 0 && a.v->candidate_count == 0);
    CHECK_STR(a.v->letters, "w");
    CHECK_STR(a.v->preedit, "");
    x.inline_preedit = 1;  // 输入框里已经显示了这个字母：面板不再显示
    Assembled b(x);
    CHECK_STR(b.v->preedit, "");
    CHECK_STR(b.v->letters, "");
  }
  {
    NovaUIAssembleInput x = in;  // 光标：属性有效时夹在 [0, 长度]，解析不了就在末尾
    x.prop_cursor = "2";
    Assembled a(x);
    CHECK(a.v->cursor == 2);
    x.prop_cursor = "99";
    Assembled b(x);
    CHECK(b.v->cursor == 4);
    x.prop_cursor = "-5";
    Assembled c(x);
    CHECK(c.v->cursor == 0);
    x.prop_cursor = "";
    Assembled d(x);
    CHECK(d.v->cursor == 4);
  }
  {
    NovaUIAssembleInput x = in;  // 全拼：map 长度 = 编码长度 + 1 才采用
    x.prop_qp_raw = "wo'ni";
    x.prop_qp_map = "0,1,2,4,5";
    Assembled a(x);
    CHECK_STR(a.v->letters, "wo'ni");
    CHECK(a.v->letter_map_count == 5 && a.v->letter_map[3] == 4);
    CHECK_STR(a.v->preedit, "");
    CHECK(nova_ui_letter_position(a.v, 3) == 4);
    CHECK(nova_ui_letter_position(a.v, 99) == 5);  // 夹在范围内
    CHECK(nova_ui_code_position(a.v, 3) == 3);     // 第一个不小于 3 的是下标 3（值 4）
    CHECK(nova_ui_code_position(a.v, 99) == 4);
    CHECK(!a.v->has_letter_cursor);
    // 拼音光标：记的双拼光标对得上 nova_cursor 才用
    x.prop_cursor = "3";
    x.prop_qp_caret = "4:3";
    Assembled c(x);
    CHECK(c.v->has_letter_cursor && c.v->letter_cursor == 4);
    x.prop_qp_caret = "4:2";
    Assembled d(x);
    CHECK(!d.v->has_letter_cursor);
    x.prop_qp_caret = "9:3";  // 超出拼音长度
    Assembled e(x);
    CHECK(!e.v->has_letter_cursor);
    x.prop_cursor = nullptr;
    x.prop_qp_caret = nullptr;
    x.prop_qp_map = "0,1,2";
    Assembled b(x);
    CHECK_STR(b.v->letters, "woni");
    CHECK(b.v->letter_map_count == 0);
    CHECK(nova_ui_letter_position(b.v, 3) == 3);
  }
  {
    NovaUIAssembleInput x = in;  // 别家双拼没有候选：preedit 是换算后的码，显示打的字母（nova-macos#9）
    x.input = "widl";
    x.prop_tree = "";
    x.num_candidates = 0;
    x.count = 0;
    x.preedit = "widl";
    x.prop_qp_raw = "will";
    x.prop_qp_map = "0,2,2,4,4";
    Assembled a(x);
    CHECK_STR(a.v->preedit, "will");
    x.prop_qp_raw = "";  // 自然码：没有 nova_qp_raw，照旧
    Assembled b(x);
    CHECK_STR(b.v->preedit, "widl");
    x.prop_qp_raw = "will";  // preedit 不是输入本身时（比如已经选了前半段）不动
    x.preedit = "我widl";
    Assembled c(x);
    CHECK_STR(c.v->preedit, "我widl");
  }
  {
    NovaUIAssembleInput x = in;  // 输入框里已经内嵌 preedit：面板里不重复
    x.page_no = 1;
    x.inline_preedit = 1;
    Assembled a(x);
    CHECK_STR(a.v->preedit, "");
  }
  {
    const char* labels[] = {"a"};
    NovaUIAssembleInput x = in;
    x.page_no = 1;
    x.labels = labels;
    x.label_count = 1;
    Assembled a(x);
    CHECK_STR(a.v->candidates[0].label, "a");
    CHECK_STR(a.v->candidates[1].label, "2");
  }
}

struct Laid {
  NovaUILayout* l;
  const NovaUILayoutView* v;
  Laid(const NovaUIContent& c, double size, bool linear, bool share, double max_width, bool upward) {
    NovaUIStyle s = {};
    s.font_size = size;
    s.linear = linear;
    s.show_share = share;
    l = nova_ui_layout_create(&c, &s, FakeMeasure, nullptr, max_width, upward);
    v = nova_ui_layout_view(l);
  }
  Laid(const NovaUIContent& c, const NovaUIStyle& s, double max_width, bool upward) {
    l = nova_ui_layout_create(&c, &s, FakeMeasure, nullptr, max_width, upward);
    v = nova_ui_layout_view(l);
  }
  ~Laid() { nova_ui_layout_free(l); }
  const NovaUIRun* Run(const char* text) const {
    for (int i = 0; i < v->run_count; i++) if (std::strcmp(v->runs[i].text, text) == 0) return &v->runs[i];
    return nullptr;
  }
};

static NovaUIContent ContentFromTree(NovaUITree* t) {
  NovaUIContent c = {};
  c.preedit = "";
  c.sel_location = -1;
  c.blocks = nova_ui_tree_blocks(t, &c.block_count);
  c.letters = "";
  return c;
}

static void TestLayoutStatusAndEmpty() {
  NovaUIContent c = {};
  c.preedit = "ab";
  c.sel_location = -1;
  c.letters = "";
  {
    Laid L(c, 15, false, false, 900, false);  // 状态消息：一行字，有底色
    CHECK(L.v->card);
    CHECK(L.v->run_count == 1);
    CHECK_STR(L.v->runs[0].text, "ab");
    CHECK_NEAR(L.v->runs[0].x, 10);
    CHECK_NEAR(L.v->runs[0].baseline, 10 + 23 / 2.0 + 15 * 0.38);  // rowHeight = ceil(22.5) = 23
    CHECK(L.v->runs[0].color == NOVA_COLOR_PRIMARY && L.v->runs[0].hl_start < 0);
    CHECK_NEAR(L.v->width, std::ceil(10 + 20) + 10);
    CHECK_NEAR(L.v->height, std::ceil(10 + 23) + 10);
  }
  {
    NovaUIContent e = {};  // 空内容
    e.preedit = "";
    e.sel_location = -1;
    e.letters = "";
    Laid L(e, 15, false, false, 900, false);
    CHECK(L.v->card && L.v->run_count == 0 && L.v->box_count == 0 && L.v->hit_count == 0);
    CHECK_NEAR(L.v->width, 10);
    CHECK_NEAR(L.v->height, 20);
  }
  {
    NovaUIContent e = {};  // 只打了一个字母：画成和有词块时同一个字母行（深色底、光标），不画卡片
    e.preedit = "";
    e.sel_location = -1;
    e.letters = "w";
    e.cursor = 1;
    Laid L(e, 15, false, false, 900, false);
    CHECK(!L.v->card && L.v->run_count == 1 && L.v->hit_count == 1 && L.v->box_count == 2);
    CHECK(L.Run("w") != nullptr && L.Run("w")->font == NOVA_FONT_LETTER);
  }
  {
    c.sel_location = 1;  // 有效选中范围：已转换 DIM，选中 PRIMARY
    c.sel_length = 1;
    Laid L(c, 15, false, false, 900, false);
    CHECK(L.v->runs[0].color == NOVA_COLOR_DIM && L.v->runs[0].hl_start == 1 && L.v->runs[0].hl_end == 2);
    CHECK(L.v->runs[0].hl_color == NOVA_COLOR_PRIMARY);
    c.sel_length = 5;  // 超出长度：当作无效
    Laid M(c, 15, false, false, 900, false);
    CHECK(M.v->runs[0].hl_start < 0 && M.v->runs[0].color == NOVA_COLOR_PRIMARY);
    c.sel_location = 0;  // UTF-16 码元：「𠮷」占两个
    c.sel_length = 2;
    c.preedit = "\xF0\xA0\xAE\xB7";
    Laid N(c, 15, false, false, 900, false);
    CHECK(N.v->runs[0].hl_start == 0 && N.v->runs[0].hl_end == 2);
  }
}

static void TestLayoutTree() {
  std::string tree = Line("0", 0, 2, "wo", "我") + Line("0f", 2, 4, "ni", "你好", {std::string("泥") + US + "5", "尼"});
  NovaUITree* t = nova_ui_tree_parse(tree.c_str());
  NovaUIContent c = ContentFromTree(t);
  {
    Laid L(c, 15, false, false, 900, false);  // 往下长，字体 15：chip 高 ceil(24) = 24，备选行 23 + 3
    CHECK(!L.v->card);
    // 词块宽：「我」10+16 = 26；「你好」20+16 = 36
    CHECK(L.v->hit_count == 4);
    CHECK(L.v->hits[0].action == NOVA_ACTION_FOCUS && L.v->hits[0].value == 0);
    CHECK_NEAR(L.v->hits[0].rect.x, 10);
    CHECK_NEAR(L.v->hits[0].rect.y, 10);
    CHECK_NEAR(L.v->hits[0].rect.width, 26);
    CHECK_NEAR(L.v->hits[0].rect.height, 24);
    CHECK_NEAR(L.v->hits[1].rect.x, 10 + 26 + 12);
    CHECK_NEAR(L.v->hits[1].rect.width, 36);
    CHECK(L.v->hits[2].action == NOVA_ACTION_PIN && L.v->hits[2].value == 1);  // 焦点块的备选从 1 编号
    CHECK(L.v->hits[3].value == 2);
    // 连线夹在两个词块之间，颜色是后一块的（蓝）
    CHECK(L.v->link_count == 1);
    CHECK_NEAR(L.v->links[0].rect.x, 10 + 26 - 2);
    CHECK_NEAR(L.v->links[0].rect.width, 12 + 4);
    CHECK_NEAR(L.v->links[0].rect.height, 3);
    CHECK_NEAR(L.v->links[0].rect.y, 10 + 12 - 1.5);
    CHECK(L.v->links[0].color == NOVA_COLOR_BLUE);
    // 焦点块用 FOCUS 底色，字是黑的
    CHECK(L.v->boxes[1].color == NOVA_COLOR_FOCUS);
    CHECK(L.Run("你好")->color == NOVA_COLOR_BLACK);
    CHECK(L.Run("我")->color == NOVA_COLOR_CHIP_TEXT);
    // 备选 cell：x = 词块 x + 16；第一行 y = 10 + 24 + 5
    CHECK_NEAR(L.v->hits[2].rect.x, 48 + 16);
    CHECK_NEAR(L.v->hits[2].rect.y, 10 + 24 + 5);
    CHECK_NEAR(L.v->hits[3].rect.y, 10 + 24 + 5 + 26);
    CHECK_NEAR(L.v->hits[2].rect.height, 23);
    // 宽 = 6*2 + ceil(label 6) + 4 + ceil(text 10) = 32
    CHECK_NEAR(L.v->hits[2].rect.width, 32);
    // 分支路径：3 段主干 + 每个备选 4 段（含一个曲线）
    CHECK(L.v->path_count == 3 + 4 * 2);
    CHECK(L.v->path[0].kind == NOVA_PATH_MOVE && L.v->path[3].kind == NOVA_PATH_MOVE && L.v->path[5].kind == NOVA_PATH_CURVE);
    CHECK_NEAR(L.v->path[0].x, 48 + 6);
    CHECK_NEAR(L.v->path[0].y, 10 + 24);
    CHECK_NEAR(L.v->path[5].c1x, L.v->path[5].c2x);  // 控制点重合在转角
    CHECK(L.Run("1") && L.Run("1")->font == NOVA_FONT_LABEL && L.Run("1")->color == NOVA_COLOR_DIM);
    CHECK_NEAR(L.v->height, std::ceil(10 + 24 + 5 + 2 * 26) + 10);
    CHECK_NEAR(L.v->width, 64 + 32 + 10);
  }
  {
    Laid L(c, 15, false, true, 900, false);  // 显示比例：每个有比例的项下面多 13 高
    CHECK(L.Run("5") && L.Run("5")->font == NOVA_FONT_SHARE && L.Run("5")->color == NOVA_COLOR_SHARE);
    CHECK_NEAR(L.v->hits[3].rect.y - L.v->hits[2].rect.y, 23 + 13);
  }
  {
    Laid L(c, 15, false, false, 900, true);  // 往上长：词块在整排的底部，备选在上面
    const double tier_height = 24 + 5 + 2 * 26;
    // 词块的下边在 top + height（top = 10，没有字母行）
    CHECK_NEAR(L.v->hits[0].rect.y + L.v->hits[0].rect.height, 10 + tier_height);
    CHECK(L.v->hits[2].rect.y < L.v->hits[0].rect.y);
    CHECK(L.v->hits[3].rect.y > L.v->hits[2].rect.y);  // 编号仍从上往下读：第二个备选在第一个下面
    CHECK(L.v->hits[3].rect.y < L.v->hits[0].rect.y);  // 两个备选都在词块上方
  }
  {
    Laid L(c, 15, false, false, 60, false);  // 很窄：每块各占一排（limit = 40，36 放得下一块）
    CHECK_NEAR(L.v->hits[0].rect.x, 10);
    CHECK_NEAR(L.v->hits[1].rect.x, 10);
    CHECK(L.v->hits[1].rect.y > L.v->hits[0].rect.y + 24);
    CHECK(L.v->link_count == 0);
  }
  nova_ui_tree_free(t);
}

static void TestLayoutOverviewAndPage() {
  std::string tree = Line("0", 0, 2, "a", "甲") + Line("0uo", 2, 4, "b", "乙", {"乙1", "乙2"}) +
                     Line("0uo", 4, 6, "c", "丙", {"丙1"}) + Line("0", 6, 8, "d", "丁", {"丁1"});
  NovaUITree* t = nova_ui_tree_parse(tree.c_str());
  NovaUIContent c = ContentFromTree(t);
  Laid L(c, 15, false, false, 900, false);
  // 没有焦点：只有 o 块显示备选，数字键连续编号 1,2,3
  int pins = 0, last = 0;
  for (int i = 0; i < L.v->hit_count; i++) {
    if (L.v->hits[i].action == NOVA_ACTION_PIN) {
      pins++;
      CHECK(L.v->hits[i].value == ++last);
    }
  }
  CHECK(pins == 3);
  int orange = 0;
  // 两个 o 块；备选格是 ALT_FILL。没有焦点时自动挂出的列，每格内侧有一圈词块颜色的虚线（厚 1 的小矩形）。
  int cells = 0, dashes = 0;
  for (int i = 0; i < L.v->box_count; i++) {
    const NovaUIBox& b = L.v->boxes[i];
    const bool dash = b.color == NOVA_COLOR_ORANGE && (b.rect.width == 1 || b.rect.height == 1);
    orange += b.color == NOVA_COLOR_ORANGE && !dash;
    dashes += dash;
    cells += b.color == NOVA_COLOR_ALT_FILL;
    if (!dash) continue;
    bool inside = false;  // 虚线都在某个备选格里面，离边至少 2
    for (int k = 0; k < L.v->hit_count; k++) {
      const NovaUIHit& h = L.v->hits[k];
      if (h.action != NOVA_ACTION_PIN) continue;
      inside = inside || (b.rect.x >= h.rect.x + 2 && b.rect.y >= h.rect.y + 2 &&
                          b.rect.x + b.rect.width <= h.rect.x + h.rect.width - 2 &&
                          b.rect.y + b.rect.height <= h.rect.y + h.rect.height - 2);
    }
    CHECK(inside);
  }
  CHECK(orange == 2 && cells == 3 && dashes >= 3 * 8);
  // 橙块和后一块之间的连线用后一块的颜色
  CHECK(L.v->link_count == 3 && L.v->links[0].color == NOVA_COLOR_ORANGE && L.v->links[2].color == NOVA_COLOR_BLUE);
  nova_ui_tree_free(t);

  // 备选分页：页码标在最后一个备选右边；h 标出的当前项铺蓝色
  tree = Line("0fp2/5h2", 0, 2, "a", "甲", {"甲1", "甲2", "甲3"});
  t = nova_ui_tree_parse(tree.c_str());
  c = ContentFromTree(t);
  Laid P(c, 15, false, false, 900, false);
  const NovaUIRun* page = P.Run("\xE2\x80\xB9 2/5 \xE2\x80\xBA");
  CHECK(page != nullptr && page->font == NOVA_FONT_LABEL);
  // 备选 cell 宽 = 12 + 6 + 4 + ceil(30) = 52 ... 「甲1」两个字：20
  const NovaUIHit& last_alt = P.v->hits[3];
  CHECK_NEAR(page->x, last_alt.rect.x + last_alt.rect.width + 8);
  int blue = 0;
  for (int i = 0; i < P.v->box_count; i++) blue += P.v->boxes[i].color == NOVA_COLOR_BLUE;
  CHECK(blue == 1 && P.v->boxes[2].color == NOVA_COLOR_BLUE);  // 第二个备选
  nova_ui_tree_free(t);
}

// 选中词里的一个字（标记 k）：黄底上这个字反色；选中整块时没有；焦点块的备选格没有虚线。
static void TestLayoutSelectedChar() {
  auto black = [](const Laid& laid, NovaUIRect* rect) {
    int n = 0;
    for (int i = 0; i < laid.v->box_count; i++)
      if (laid.v->boxes[i].color == NOVA_COLOR_BLACK) { n++; *rect = laid.v->boxes[i].rect; }
    return n;
  };
  NovaUIRect r{};
  {
    std::string tree = Line("0fa0p1/2k2", 0, 4, "vswu", "中午", {"无", "五"});
    NovaUITree* t = nova_ui_tree_parse(tree.c_str());
    int count = 0;
    CHECK(nova_ui_tree_blocks(t, &count)[0].selected_char == 2);
    NovaUIContent c = ContentFromTree(t);
    Laid L(c, 15, false, false, 900, false);
    CHECK(black(L, &r) == 1);
    CHECK_NEAR(r.x, 10 + 8 + 10 - 1);  // 词块 x + 留白 + 「中」的宽
    CHECK_NEAR(r.width, 10 + 2);
    const NovaUIRun* chip = L.Run("中午");
    CHECK(chip && chip->hl_start == 1 && chip->hl_end == 2 && chip->hl_color == NOVA_COLOR_FOCUS &&
          chip->color == NOVA_COLOR_BLACK);
    int dashes = 0;
    for (int i = 0; i < L.v->box_count; i++) dashes += L.v->boxes[i].rect.width == 1 || L.v->boxes[i].rect.height == 1;
    CHECK(dashes == 0);
    nova_ui_tree_free(t);
  }
  {
    std::string tree = Line("0fa0", 0, 4, "vswu", "中午", {"重物"}) + Line("0a0k1", 4, 8, "iifj", "吃饭");
    NovaUITree* t = nova_ui_tree_parse(tree.c_str());
    int count = 0;
    CHECK(nova_ui_tree_blocks(t, &count)[0].selected_char == 0 && nova_ui_tree_blocks(t, &count)[1].selected_char == 0);
    NovaUIContent c = ContentFromTree(t);
    Laid L(c, 15, false, false, 900, false);
    CHECK(black(L, &r) == 0);
    CHECK(L.Run("中午")->hl_start < 0);
    nova_ui_tree_free(t);
  }
  {
    // 扩展区的字占两个 UTF-16 码元；序号超出字数时不画。
    std::string tree = Line("0fa0k2", 0, 4, "hkma", "𡚽吗");
    NovaUITree* t = nova_ui_tree_parse(tree.c_str());
    NovaUIContent c = ContentFromTree(t);
    Laid L(c, 15, false, false, 900, false);
    CHECK(L.Run("𡚽吗")->hl_start == 2 && L.Run("𡚽吗")->hl_end == 3);
    nova_ui_tree_free(t);
    tree = Line("0fa0k5", 0, 4, "vswu", "中午");
    t = nova_ui_tree_parse(tree.c_str());
    c = ContentFromTree(t);
    Laid M(c, 15, false, false, 900, false);
    CHECK(black(M, &r) == 0);
    nova_ui_tree_free(t);
  }
  {
    // 默认主题：不反色（hl_start < 0），底部画 2pt 高 focus_text 下划线。
    std::string tree = Line("0fa0k2", 0, 4, "vswu", "中午", {"无", "五"});
    NovaUITree* t = nova_ui_tree_parse(tree.c_str());
    NovaUIContent c = ContentFromTree(t);
    NovaUIStyle s = {};
    s.font_size = 15;
    NovaUITheme* theme = nova_ui_theme_new();
    nova_ui_theme_style(theme, &s);
    nova_ui_theme_free(theme);
    CHECK(s.selected_char_style == NOVA_SELECTED_CHAR_UNDERLINE);
    Laid L(c, s, 900, false);
    CHECK(black(L, &r) == 1);
    CHECK_NEAR(r.x, 10 + 8 + 10);
    CHECK_NEAR(r.width, 10);
    CHECK_NEAR(r.height, 2);
    const NovaUIRun* chip = L.Run("中午");
    CHECK(chip && chip->hl_start < 0 && chip->color == NOVA_COLOR_FOCUS_TEXT);
    nova_ui_tree_free(t);
  }
  {
    // shape/preview_alt = solid：预测列不画虚线；默认 dashed 会画虚线。
    std::string tree = Line("0oa0", 0, 4, "vswu", "中午", {"重物"});
    NovaUITree* t = nova_ui_tree_parse(tree.c_str());
    NovaUIContent c = ContentFromTree(t);
    auto count_dashes = [](const Laid& laid) {
      int n = 0;
      for (int i = 0; i < laid.v->box_count; i++)
        n += laid.v->boxes[i].rect.width == 1 || laid.v->boxes[i].rect.height == 1;
      return n;
    };
    Laid dashed(c, 15, false, false, 900, false);
    CHECK(count_dashes(dashed) > 0);
    NovaUIStyle s = {};
    s.font_size = 15;
    s.preview_alt_style = NOVA_PREVIEW_ALT_SOLID;
    Laid solid(c, s, 900, false);
    CHECK(count_dashes(solid) == 0);
    nova_ui_tree_free(t);
  }
}

static void TestLayoutLetters() {
  std::string tree = Line("0", 0, 2, "wo", "我") + Line("0f", 2, 4, "ni", "你");
  NovaUITree* t = nova_ui_tree_parse(tree.c_str());
  NovaUIContent c = ContentFromTree(t);
  c.letters = "woni";
  c.cursor = 3;
  {
    Laid L(c, 15, false, false, 900, false);  // 字母行在最上面，字母宽 ceil(8) = 8，行高 23
    // 底：整行 insetBy(-8)；然后每块一条线；最后光标
    CHECK(L.v->boxes[0].color == NOVA_COLOR_ALT_FILL);
    CHECK_NEAR(L.v->boxes[0].rect.x, 10);
    CHECK_NEAR(L.v->boxes[0].rect.width, 4 * 8 + 16);
    CHECK(L.v->boxes[1].color == NOVA_COLOR_BLUE && L.v->boxes[2].color == NOVA_COLOR_FOCUS);
    CHECK_NEAR(L.v->boxes[1].rect.x, 18 + 1);
    CHECK_NEAR(L.v->boxes[1].rect.width, 2 * 8 - 2);
    CHECK_NEAR(L.v->boxes[1].rect.height, 2);
    // 光标：x = 18 + 3 * 8 - 1，宽 2，高 rowHeight - 6，圆角 1
    bool found = false;
    for (int i = 0; i < L.v->box_count; i++) {
      const NovaUIBox& b = L.v->boxes[i];
      if (b.color == NOVA_COLOR_FOCUS && b.radius == 1) {
        found = true;
        CHECK_NEAR(b.rect.x, 18 + 24 - 1);
        CHECK_NEAR(b.rect.width, 2);
        CHECK_NEAR(b.rect.height, 23 - 6);
      }
    }
    CHECK(found);
    // 点字母：光标移到它后面（第 i 个字母 -> i+1）
    int cursors = 0;
    for (int i = 0; i < L.v->hit_count; i++) {
      if (L.v->hits[i].action == NOVA_ACTION_LETTER) CHECK(L.v->hits[i].value == ++cursors);
    }
    CHECK(cursors == 4);
    CHECK_NEAR(L.v->hits[0].rect.y, 10);  // 往下长：字母行在最上面
  }
  {
    Laid L(c, 15, false, false, 900, true);  // 往上长：字母行在最下面（词块之后），上面多 6
    double letter_y = 0;
    for (int i = 0; i < L.v->hit_count; i++) {
      if (L.v->hits[i].action == NOVA_ACTION_LETTER) letter_y = L.v->hits[i].rect.y;
    }
    CHECK(letter_y > 10 + 24);
  }
  {
    // 全拼：letters 是拼音，块范围和光标是编码位置，按 letter_map 转换
    c.letters = "wo'ni";
    int map[] = {0, 1, 2, 4, 5};
    c.letter_map = map;
    c.letter_map_count = 5;
    c.cursor = 4;
    Laid L(c, 15, false, false, 900, false);
    // 块 [0,2) 对应拼音位置 [0,2)；块 [2,4) 对应 [2,5)
    CHECK_NEAR(L.v->boxes[1].rect.width, 2 * 8 - 2);
    CHECK_NEAR(L.v->boxes[2].rect.width, 3 * 8 - 2);
    // 全拼点字母按拼音位置：第 i 个拼音字母 -> 拼音光标 i+1，可以落在音节中间
    int values[5], k = 0;
    for (int i = 0; i < L.v->hit_count; i++) if (L.v->hits[i].action == NOVA_ACTION_LETTER) values[k++] = L.v->hits[i].value;
    CHECK(k == 5);
    CHECK(values[0] == 1 && values[1] == 2 && values[2] == 3 && values[4] == 5);
    // 字母着色：被块覆盖的是白色，撇号（下标 2）也在块 [2,5) 内
    CHECK(L.v->runs[0].color == NOVA_COLOR_PRIMARY);
    // 光标按编码位置 4 -> 拼音位置 5
    auto caret_x = [](const Laid& laid) {
      for (int i = 0; i < laid.v->box_count; i++)
        if (laid.v->boxes[i].color == NOVA_COLOR_FOCUS && laid.v->boxes[i].radius == 1) return laid.v->boxes[i].rect.x;
      return -1.0;
    };
    CHECK_NEAR(caret_x(L), 18 + 5 * 8 - 1);
  }
  {
    // 拼音光标停在音节中间（拼音位置 4，「n」后面）：竖线画在拼音位置上
    c.has_letter_cursor = 1;
    c.letter_cursor = 4;
    Laid L(c, 15, false, false, 900, false);
    bool found = false;
    for (int i = 0; i < L.v->box_count; i++)
      if (L.v->boxes[i].color == NOVA_COLOR_FOCUS && L.v->boxes[i].radius == 1) {
        found = true;
        CHECK_NEAR(L.v->boxes[i].rect.x, 18 + 4 * 8 - 1);
      }
    CHECK(found);
    c.has_letter_cursor = 0;
  }
  nova_ui_tree_free(t);
}

static void TestLayoutList() {
  NovaUICandidate cands[] = {{"1", "你好", ""}, {"2", "你", "注"}, {"3", "拟好吗", ""}};
  NovaUIContent c = {};
  c.preedit = "nihao";
  c.sel_location = 0;
  c.sel_length = 5;
  c.letters = "";
  c.candidates = cands;
  c.candidate_count = 3;
  c.highlighted = 1;
  {
    Laid L(c, 15, false, false, 900, false);  // 竖排：每行同宽，一行一个
    CHECK(L.v->card);
    CHECK(L.v->hit_count == 3 && L.v->hits[0].action == NOVA_ACTION_SELECT && L.v->hits[2].value == 2);
    // 最宽：6*2 + 序号 6 + 4 + 正文 30 = 52；「你」带注释：12 + 6+4 + 10 + 6+4 = 42
    CHECK_NEAR(L.v->hits[0].rect.width, 52);
    CHECK_NEAR(L.v->hits[2].rect.width, 52);
    CHECK_NEAR(L.v->hits[1].rect.y - L.v->hits[0].rect.y, 23);
    CHECK(L.v->box_count == 1 && L.v->boxes[0].color == NOVA_COLOR_BLUE);
    CHECK_NEAR(L.v->boxes[0].rect.y, L.v->hits[1].rect.y);
    CHECK_NEAR(L.v->boxes[0].radius, 6);
    // preedit 一行 23 + 6，候选从 10 + 29 开始
    CHECK_NEAR(L.v->hits[0].rect.y, 10 + 23 + 6);
    CHECK_NEAR(L.v->height, std::ceil(10 + 29 + 3 * 23) + 10);
    CHECK(L.Run("注") && L.Run("注")->font == NOVA_FONT_LABEL);
  }
  {
    Laid L(c, 15, true, false, 900, false);  // 横排：按各自宽度依次排
    CHECK_NEAR(L.v->hits[0].rect.y, L.v->hits[1].rect.y);
    CHECK_NEAR(L.v->hits[0].rect.width, 12 + 6 + 4 + 20);
    CHECK_NEAR(L.v->hits[1].rect.x, 10 + L.v->hits[0].rect.width);
    CHECK_NEAR(L.v->height, std::ceil(10 + 29 + 23) + 10);
  }
  {
    Laid L(c, 15, true, false, 100, false);  // 横排放不下：折到下一排（limit = 90）
    CHECK_NEAR(L.v->hits[0].rect.x, 10);
    CHECK(L.v->hits[1].rect.y == L.v->hits[0].rect.y || L.v->hits[1].rect.x == 10);
    bool wrapped = false;
    for (int i = 1; i < 3; i++) wrapped = wrapped || L.v->hits[i].rect.y > L.v->hits[0].rect.y;
    CHECK(wrapped);
  }
  NovaUIStyle s = {};  // fullHeight：20 + 24 + 0 + 5 + 6 * 26
  s.font_size = 15;
  CHECK_NEAR(nova_ui_full_height(&s), 20 + 24 + 5 + 6 * 26);
  s.show_share = 1;
  CHECK_NEAR(nova_ui_full_height(&s), 20 + 24 + 13 + 5 + 6 * (23 + 13));
  CHECK_NEAR(nova_ui_corner_radius(), 10);
  CHECK_NEAR(nova_ui_edge(), 10);
}

static void TestTheme() {
  // 默认主题和默认颜色表一致，dump 再 parse 回来不变。
  NovaUITheme* t = nova_ui_theme_new();
  double a[4], b[4];
  for (int i = 0; i < NOVA_COLOR_COUNT; i++) {
    nova_ui_theme_color(t, static_cast<NovaUIColor>(i), a);
    nova_ui_default_color(static_cast<NovaUIColor>(i), b);
    for (int k = 0; k < 4; k++) CHECK(std::fabs(a[k] - b[k]) < 1.0 / 255);
  }
  CHECK_STR(nova_ui_theme_check(t), "");
  const std::string dumped = nova_ui_theme_dump(t);
  NovaUITheme* back = nova_ui_theme_parse(dumped.c_str());
  CHECK_STR(nova_ui_theme_problems(back), "");
  CHECK_STR(nova_ui_theme_dump(back), dumped);
  nova_ui_theme_free(back);

  // set / get：颜色、数字夹到范围、非法值不改。
  CHECK(nova_ui_theme_set(t, "colors/blue", "#112233"));
  CHECK_STR(nova_ui_theme_get(t, "colors/blue"), "#112233");
  CHECK(nova_ui_theme_set(t, "colors/blue", "11223380"));
  CHECK_STR(nova_ui_theme_get(t, "colors/blue"), "#11223380");
  CHECK(!nova_ui_theme_set(t, "colors/blue", "#12"));
  CHECK_STR(nova_ui_theme_get(t, "colors/blue"), "#11223380");
  CHECK(nova_ui_theme_set(t, "font/size", "99"));
  CHECK_STR(nova_ui_theme_get(t, "font/size"), "40");
  CHECK(!nova_ui_theme_set(t, "font/size", "abc"));
  CHECK(!nova_ui_theme_set(t, "appearance", "blue"));
  CHECK(nova_ui_theme_set(t, "appearance", "light"));
  CHECK_STR(nova_ui_theme_get(t, "style/selected_char"), "underline");
  CHECK_STR(nova_ui_theme_get(t, "shape/preview_alt"), "dashed");
  CHECK(!nova_ui_theme_set(t, "shape/selected_char", "glow"));
  CHECK(nova_ui_theme_set(t, "shape/selected_char", "invert"));
  CHECK_STR(nova_ui_theme_get(t, "shape/selected_char"), "invert");
  CHECK(!nova_ui_theme_set(t, "shape/preview_alt", "dotted"));
  CHECK(nova_ui_theme_set(t, "shape/preview_alt", "solid"));
  CHECK_STR(nova_ui_theme_get(t, "shape/preview_alt"), "solid");
  NovaUIStyle custom_s = {};
  nova_ui_theme_style(t, &custom_s);
  CHECK(custom_s.selected_char_style == NOVA_SELECTED_CHAR_INVERT);
  CHECK(custom_s.preview_alt_style == NOVA_PREVIEW_ALT_SOLID);
  CHECK(!nova_ui_theme_set(t, "nope", "1"));
  CHECK(nova_ui_theme_get(t, "nope") == nullptr);
  nova_ui_theme_free(t);

  // parse：小节、引号、注释、不认识的键、缺的字段用默认。
  t = nova_ui_theme_parse(
      "\xEF\xBB\xBF# 注释\n"
      "version: 1\n"
      "name: \"浅 #色\"  # 引号里的 # 不是注释\n"
      "appearance: light\n"
      "font:\n"
      "  face: 'PingFang SC, Microsoft YaHei'\n"
      "  size: 18\n"
      "shape:\n"
      "  chip_radius: 0\n"
      "  wobble: 3\n"
      "colors:\n"
      "  blue: \"#0000ff\"\n"
      "  green: 绿\n"
      "oops\n");
  CHECK_STR(nova_ui_theme_get(t, "name"), "浅 #色");
  CHECK_STR(nova_ui_theme_get(t, "appearance"), "light");
  CHECK_STR(nova_ui_theme_get(t, "font/face"), "PingFang SC, Microsoft YaHei");
  CHECK_STR(nova_ui_theme_get(t, "colors/blue"), "#0000ff");
  CHECK_STR(nova_ui_theme_get(t, "shape/edge"), "10");
  const std::string problems = nova_ui_theme_problems(t);
  CHECK(problems.find("第 10 行") != std::string::npos);  // wobble
  CHECK(problems.find("第 13 行") != std::string::npos);  // 绿
  CHECK(problems.find("第 14 行") != std::string::npos);  // oops
  NovaUIStyle s = {};
  s.linear = 1;
  nova_ui_theme_style(t, &s);
  CHECK_NEAR(s.font_size, 18);
  CHECK(s.linear == 1);
  CHECK(s.chip_radius > 0 && s.chip_radius < 1e-6);  // 0 圆角是真的 0，不是「用默认」
  CHECK_NEAR(s.card_radius, 10);
  // 旧主题没写新定语时自动走默认规则，不报错。
  CHECK(s.selected_char_style == NOVA_SELECTED_CHAR_UNDERLINE);
  CHECK(s.preview_alt_style == NOVA_PREVIEW_ALT_DASHED);
  nova_ui_theme_free(t);

  // check：字看不清、两种词块颜色太像。
  t = nova_ui_theme_new();
  nova_ui_theme_set(t, "colors/chip_text", "#ffffff");
  nova_ui_theme_set(t, "colors/green", "#eeeeee");
  nova_ui_theme_set(t, "colors/purple", nova_ui_theme_get(t, "colors/blue"));
  const std::string warn = nova_ui_theme_check(t);
  CHECK(warn.find("「选过的词」上的「词块上的字」") != std::string::npos);
  CHECK(warn.find("「普通词块」和「改过的词」颜色太像") != std::string::npos);
  nova_ui_theme_free(t);

  // 圆角、留白真的进了排版。
  NovaUIStyle round = {};
  round.font_size = 15;
  NovaUIStyle square = round;
  square.card_radius = 1e-9;
  square.edge = 4;
  CHECK_NEAR(nova_ui_style_corner_radius(&round), 10);
  CHECK(nova_ui_style_corner_radius(&square) < 1e-6);
  CHECK_NEAR(nova_ui_style_edge(&square), 4);
}

static void TestThemeFiles() {
  namespace fs = std::filesystem;
  const fs::path root = fs::temp_directory_path() / "nova_ui_theme_test";
  fs::remove_all(root);
  fs::create_directories(root / "shared");
  fs::create_directories(root / "user");
  NovaUITheme* t = nova_ui_theme_new();
  CHECK(nova_ui_theme_save(t, (root / "shared" / "dark.yaml").string().c_str()));
  nova_ui_theme_set(t, "name", "浅色");
  nova_ui_theme_set(t, "appearance", "light");
  CHECK(nova_ui_theme_save(t, (root / "shared" / "light.yaml").string().c_str()));
  nova_ui_theme_set(t, "name", "我的浅色");
  CHECK(nova_ui_theme_save(t, (root / "user" / "light.yaml").string().c_str()));
  CHECK(!fs::exists(root / "user" / "light.yaml.tmp"));
  nova_ui_theme_free(t);
  std::ofstream(root / "user" / "notes.txt") << "x";

  NovaUIThemeList* list =
      nova_ui_theme_list((root / "shared").string().c_str(), (root / "user").string().c_str());
  int n = 0;
  const NovaUIThemeEntry* e = nova_ui_theme_list_entries(list, &n);
  CHECK(n == 2);
  if (n == 2) {
    CHECK_STR(e[0].id, "dark");
    CHECK_STR(e[0].name, "深色");
    CHECK(e[0].user == 0);
    CHECK_STR(e[1].id, "light");
    CHECK_STR(e[1].name, "我的浅色");  // 用户的覆盖自带的
    CHECK_STR(e[1].appearance, "light");
    CHECK(e[1].user == 1);
    NovaUITheme* loaded = nova_ui_theme_load(e[1].path);
    CHECK(loaded != nullptr);
    if (loaded) CHECK_STR(nova_ui_theme_get(loaded, "name"), "我的浅色");
    nova_ui_theme_free(loaded);
  }
  nova_ui_theme_list_free(list);
  CHECK(nova_ui_theme_load((root / "missing.yaml").string().c_str()) == nullptr);
  list = nova_ui_theme_list((root / "missing").string().c_str(), nullptr);
  nova_ui_theme_list_entries(list, &n);
  CHECK(n == 0);
  nova_ui_theme_list_free(list);
  fs::remove_all(root);
}

static void TestRefinedBadge() {
  // 未改写块不带 r 标记、不画 ✦；被 Stage-2 实际改写的块带 r 标记、在词块内画克制 ✦ 且宽度增加 2 + 6 = 8。
  std::string plain = Line("0", 0, 4, "yhpk", "杨平");
  std::string refined = Line("0r", 0, 4, "yhpk", "杨苹");
  NovaUITree* tp = nova_ui_tree_parse(plain.c_str());
  NovaUITree* tr = nova_ui_tree_parse(refined.c_str());
  int np = 0, nr = 0;
  const NovaUIBlock* bp = nova_ui_tree_blocks(tp, &np);
  const NovaUIBlock* br = nova_ui_tree_blocks(tr, &nr);
  CHECK(np == 1 && !bp[0].refined);
  CHECK(nr == 1 && br[0].refined);
  Laid lp(ContentFromTree(tp), 15, false, false, 400, false);
  Laid lr(ContentFromTree(tr), 15, false, false, 400, false);
  CHECK(lp.Run("\xE2\x9C\xA6") == nullptr);
  const NovaUIRun* star = lr.Run("\xE2\x9C\xA6");
  CHECK(star != nullptr);
  if (star) {
    CHECK(star->font == NOVA_FONT_LABEL);
    CHECK(star->color == NOVA_COLOR_CHIP_TEXT);
  }
  CHECK(lp.v->box_count == 1 && lr.v->box_count == 1);
  CHECK_NEAR(lr.v->boxes[0].rect.width - lp.v->boxes[0].rect.width, 8.0);  // kBadgeGap(2) + FakeMeasure("✦", LABEL=6)
  nova_ui_tree_free(tp);
  nova_ui_tree_free(tr);
}

// 字母行的音节空隙：nova_ui_assemble 按引擎编码切音节，排版时在空隙处让出半个字母宽。
static std::vector<int> Breaks(const char* input, const std::string& tree, const char* raw = nullptr,
                               const char* map = nullptr) {
  const char* texts[] = {"x"};
  const char* comments[] = {""};
  NovaUIAssembleInput in = {};
  in.input = input;
  in.prop_tree = tree.c_str();
  in.num_candidates = 1;
  in.count = 1;
  in.texts = texts;
  in.comments = comments;
  in.prop_qp_raw = raw;
  in.prop_qp_map = map;
  Assembled a(in);
  return std::vector<int>(a.v->letter_breaks, a.v->letter_breaks + a.v->letter_break_count);
}

static void TestLetterBreaks() {
  using V = std::vector<int>;
  // 自然码：一块里两个音节、两块之间都隔开
  CHECK(Breaks("wodeni", Line("0", 0, 4, "wode", "我的") + Line("0", 4, 6, "ni", "你")) == V({2, 4}));
  // 辅助码跟在音节后面，不单独隔开（大写、反引号两种）
  CHECK(Breaks("niREhk", Line("0", 0, 6, "niREhk", "你好")) == V({4}));
  CHECK(Breaks("ni`rehk", Line("0", 0, 7, "ni`rehk", "你好")) == V({5}));
  // 简拼（声母键 + V）：别家双拼、混输时字母行是用户打的键，按 nova_qp_map 换算：wm -> w m
  CHECK(Breaks("wVmV", Line("0", 0, 4, "wVmV", "我们"), "wm", "0,0,1,1,2") == V({1}));
  // 全拼：拼音 nihao，编码 nihk -> ni hao
  CHECK(Breaks("nihk", Line("0", 0, 4, "nihk", "你好"), "nihao", "0,0,2,2,5") == V({2}));
  // 没打完的音节不在词块里，也和前面隔开：cha c
  CHECK(Breaks("iai", Line("0", 0, 2, "ia", "查"), "chac", "0,0,3,4") == V({3}));
  // 用户自己打了撇号：不再加空隙
  CHECK(Breaks("woni", Line("0", 0, 2, "wo", "我") + Line("0", 2, 4, "ni", "你"), "wo'ni", "0,1,2,4,5").empty());
  // 英文块（e）、打错键的原样字母（t）里面不切
  CHECK(Breaks("github", Line("0ea0", 0, 6, "github", "github")).empty());
  CHECK(Breaks("woxyzq", Line("0", 0, 2, "wo", "我") + Line("0t", 2, 6, "xyzq", "xyzq")) == V({2}));
  // 只有一个字母（树是空行）：没有空隙
  CHECK(Breaks("w", "\n").empty());

  // 排版：字母宽 8，空隙 4。woni 在 2 前面有空隙：n 从 18 + 2*8 + 4 开始
  std::string tree = Line("0", 0, 2, "wo", "我") + Line("0f", 2, 4, "ni", "你");
  NovaUITree* t = nova_ui_tree_parse(tree.c_str());
  NovaUIContent c = ContentFromTree(t);
  c.letters = "woni";
  int br[] = {2};
  c.letter_breaks = br;
  c.letter_break_count = 1;
  c.cursor = 2;
  {
    Laid L(c, 15, false, false, 900, false);
    CHECK_NEAR(L.v->boxes[0].rect.width, 4 * 8 + 4 + 16);  // 底多出一个空隙
    CHECK_NEAR(L.v->boxes[2].rect.x, 18 + 2 * 8 + 4 + 1);  // 第二块的线从 n 的左边开始
    CHECK_NEAR(L.v->boxes[2].rect.width, 2 * 8 - 2);
    double xs[4];
    int k = 0;
    for (int i = 0; i < L.v->hit_count; i++)
      if (L.v->hits[i].action == NOVA_ACTION_LETTER && k < 4) xs[k++] = L.v->hits[i].rect.x;
    CHECK(k == 4);
    CHECK_NEAR(xs[1], 18 + 8);
    CHECK_NEAR(xs[2], 18 + 2 * 8 + 4);
    // 光标在空隙上（第 2 个字母之前）：画在空隙正中，x = 18 + 16 + 2 - 1
    for (int i = 0; i < L.v->box_count; i++)
      if (L.v->boxes[i].color == NOVA_COLOR_FOCUS && L.v->boxes[i].radius == 1) CHECK_NEAR(L.v->boxes[i].rect.x, 18 + 16 + 2 - 1);
  }
  {
    // 一块盖住两个音节（wode 我的）：线连着画过空隙
    std::string one = Line("0", 0, 4, "wode", "我的");
    NovaUITree* t1 = nova_ui_tree_parse(one.c_str());
    NovaUIContent d = ContentFromTree(t1);
    d.letters = "wode";
    d.letter_breaks = br;
    d.letter_break_count = 1;
    d.cursor = 4;
    Laid L(d, 15, false, false, 900, false);
    CHECK_NEAR(L.v->boxes[1].rect.width, 4 * 8 + 4 - 2);
    for (int i = 0; i < L.v->box_count; i++)
      if (L.v->boxes[i].color == NOVA_COLOR_FOCUS && L.v->boxes[i].radius == 1) CHECK_NEAR(L.v->boxes[i].rect.x, 18 + 4 * 8 + 4 - 1);
    nova_ui_tree_free(t1);
  }
  nova_ui_tree_free(t);
}

static void TestLongLettersAndPreeditWrap() {
  // 1. 极端长句：编码区在 max_width 内优先按音节边界折行，不超出 max_width，光标和点击热区均落在对应行。
  // FakeMeasure 下 NOVA_FONT_LETTER 字母宽 8，gap 4；edge=10，chip_padding=8。
  // max_width = 120 -> inner limit = 120 - 20 - 16 = 84；
  // 10 个 2 字母音节（每音节宽 16，空隙 4）：一行最多放 4 个音节（16*4 + 4*3 = 76 <= 84，5 个需 96 > 84）-> 折成 3 行（4+4+2）。
  std::string tree;
  std::string code;
  std::vector<int> br;
  for (int i = 0; i < 10; i++) {
    if (i > 0) br.push_back(i * 2);
    code += "ni";
    tree += Line(i == 9 ? "0f" : "0", i * 2, i * 2 + 2, "ni", "你");
  }
  NovaUITree* t = nova_ui_tree_parse(tree.c_str());
  NovaUIContent c = ContentFromTree(t);
  c.letters = code.c_str();
  c.letter_breaks = br.data();
  c.letter_break_count = static_cast<int>(br.size());
  c.cursor = static_cast<int>(code.size());
  {
    Laid L(c, 15, false, false, 120, false);
    CHECK(L.v->width <= 120.0);
    // 统计字母行的不同基线数（应折成 3 行）
    std::set<int> letter_ys;
    for (int i = 0; i < L.v->run_count; i++) {
      if (L.v->runs[i].font == NOVA_FONT_LETTER) {
        letter_ys.insert(static_cast<int>(std::round(L.v->runs[i].baseline)));
        CHECK(L.v->runs[i].x + 8.0 <= 120.0 - 10.0);
      }
    }
    CHECK(letter_ys.size() == 3);
    // 光标在末尾（第 3 行第 2 个音节右缘）
    bool found_cursor = false;
    for (int i = 0; i < L.v->box_count; i++) {
      const NovaUIBox& b = L.v->boxes[i];
      if (b.color == NOVA_COLOR_FOCUS && b.radius == 1 && b.rect.width == 2.0) {
        found_cursor = true;
        CHECK(b.rect.x > 18.0);
        CHECK(b.rect.x < 120.0);
        // 第 3 行：row=2 -> top = edge(10) + 2*row_h(23) + 3 = 59
        CHECK_NEAR(b.rect.y, 10.0 + 2 * 23.0 + 3.0);
      }
    }
    CHECK(found_cursor);
    // 字母热区覆盖全部 20 个字母且分布在 3 个不同 y 上
    std::set<int> hit_ys;
    int cursor_hits = 0;
    for (int i = 0; i < L.v->hit_count; i++) {
      if (L.v->hits[i].action == NOVA_ACTION_LETTER) {
        cursor_hits++;
        hit_ys.insert(static_cast<int>(std::round(L.v->hits[i].rect.y)));
      }
    }
    CHECK(cursor_hits == 20);
    CHECK(hit_ys.size() == 3);
  }
  {
    // upward=true 时编码区放最底部且不超宽
    Laid L(c, 15, false, false, 120, true);
    CHECK(L.v->width <= 120.0);
    // 背景深色底盒高度应为 3 行高（3 * 23 = 69）
    bool found_bg = false;
    for (int i = 0; i < L.v->box_count; i++) {
      if (L.v->boxes[i].color == NOVA_COLOR_ALT_FILL && L.v->boxes[i].rect.height >= 68.0) found_bg = true;
    }
    CHECK(found_bg);
  }
  nova_ui_tree_free(t);

  // 2. 单个跨行多音节词块：下划线在每一行独立绘制，不超出 max_width。
  {
    std::string big_tree = Line("0", 0, 12, "wodenitament", "我们你们他们");
    NovaUITree* tb = nova_ui_tree_parse(big_tree.c_str());
    NovaUIContent cb = ContentFromTree(tb);
    cb.letters = "wodenitament";
    int br2[] = {2, 4, 6, 8, 10};
    cb.letter_breaks = br2;
    cb.letter_break_count = 5;
    cb.cursor = 12;
    Laid L(cb, 15, false, false, 100, false);
    CHECK(L.v->width <= 100.0);
    int underline_segs = 0;
    for (int i = 0; i < L.v->box_count; i++) {
      const NovaUIBox& b = L.v->boxes[i];
      if (b.rect.height == 2.0 && b.radius == 0.0) {
        underline_segs++;
        CHECK(b.rect.x + b.rect.width <= 100.0);
      }
    }
    CHECK(underline_segs >= 2);
    nova_ui_tree_free(tb);
  }

  // 3. 无音节空隙的超长英文串：按字符折行不超宽。
  {
    NovaUIContent ce = {};
    ce.letters = "abcdefghijklmnopqrstuvwxyz0123456789";
    ce.cursor = 36;
    Laid L(ce, 15, false, false, 120, false);
    CHECK(L.v->width <= 120.0);
    std::set<int> ys;
    for (int i = 0; i < L.v->run_count; i++) ys.insert(static_cast<int>(std::round(L.v->runs[i].baseline)));
    CHECK(ys.size() >= 3);
  }

  // 4. 超长 preedit（无 letters 时）：按字符折行且保留选区高亮范围。
  {
    NovaUIContent cp = {};
    cp.preedit = "abcdefghijklmnopqrstuvwxyz";
    cp.sel_location = 5;
    cp.sel_length = 15;
    Laid L(cp, 15, false, false, 120, false);
    CHECK(L.v->width <= 120.0);
    CHECK(L.v->run_count >= 2);
    int total_hl = 0;
    for (int i = 0; i < L.v->run_count; i++) {
      if (L.v->runs[i].hl_end > L.v->runs[i].hl_start) total_hl += (L.v->runs[i].hl_end - L.v->runs[i].hl_start);
    }
    CHECK(total_hl == 15);
  }
}

static double FakeMeasureV2(const char* text, NovaUIFont font, double font_size, void* user) {
  if (user) *static_cast<double*>(user) = font_size;
  int chars = 0;
  for (const char* p = text; *p; p++) chars += (static_cast<unsigned char>(*p) & 0xC0) != 0x80;
  static const double per[] = {10, 6, 5, 8};
  if (font == NOVA_FONT_LETTER && font_size > 0) return chars * std::round(font_size * 0.6);
  return chars * per[font];
}

static void TestThemeV1AndAliases() {
  NovaUITheme* t = nova_ui_theme_new();
  // 默认可选色未设置，get 返回空串，color 回退基础语义色。
  CHECK(!nova_ui_theme_has_color(t, NOVA_COLOR_PREEDIT));
  CHECK(!nova_ui_theme_has_color(t, NOVA_COLOR_DIVIDER));
  CHECK(!nova_ui_theme_has_color(t, NOVA_COLOR_CONNECTOR));
  CHECK_STR(nova_ui_theme_get(t, "colors/preedit"), "");
  CHECK_STR(nova_ui_theme_get(t, "colors/divider"), "");
  CHECK_STR(nova_ui_theme_get(t, "colors/connector"), "");

  // 修改 colors/text 后，未设的 colors/preedit 应跟随回退到新 text 颜色。
  CHECK(nova_ui_theme_set(t, "colors/text", "#123456"));
  double a[4], b[4];
  nova_ui_theme_color(t, NOVA_COLOR_PREEDIT, a);
  nova_ui_theme_color(t, NOVA_COLOR_PRIMARY, b);
  CHECK_NEAR(a[0], b[0]);
  CHECK_NEAR(a[1], b[1]);
  CHECK_NEAR(a[2], b[2]);

  // 显式设置与清空可选色。
  CHECK(nova_ui_theme_set(t, "colors/preedit", "#abcdef"));
  CHECK(nova_ui_theme_has_color(t, NOVA_COLOR_PREEDIT));
  CHECK_STR(nova_ui_theme_get(t, "colors/preedit"), "#abcdef");
  CHECK(nova_ui_theme_set(t, "colors/preedit", ""));
  CHECK(!nova_ui_theme_has_color(t, NOVA_COLOR_PREEDIT));
  CHECK_STR(nova_ui_theme_get(t, "colors/preedit"), "");

  // font/preedit_size：0 允许，1..7 夹到 8，>40 夹到 40。
  CHECK_STR(nova_ui_theme_get(t, "font/preedit_size"), "0");
  CHECK(nova_ui_theme_set(t, "font/preedit_size", "5"));
  CHECK_STR(nova_ui_theme_get(t, "font/preedit_size"), "8");
  CHECK(nova_ui_theme_set(t, "font/preedit_size", "0"));
  CHECK_STR(nova_ui_theme_get(t, "font/preedit_size"), "0");
  CHECK(nova_ui_theme_set(t, "font/preedit_size", "55"));
  CHECK_STR(nova_ui_theme_get(t, "font/preedit_size"), "40");

  // 旧 shape/* 别名与规范 layout/*、style/* 双向同步。
  CHECK(nova_ui_theme_set(t, "shape/edge", "14"));
  CHECK_STR(nova_ui_theme_get(t, "layout/edge"), "14");
  CHECK(nova_ui_theme_set(t, "style/chip_radius", "3"));
  CHECK_STR(nova_ui_theme_get(t, "shape/chip_radius"), "3");

  // nova_ui_theme_fields 不暴露预留字段（v1.5/v2）和可选空色。
  int fcount = 0;
  const NovaUIThemeField* fields = nova_ui_theme_fields(&fcount);
  for (int i = 0; i < fcount; i++) {
    CHECK(std::string(fields[i].key) != "layout/item_gap");
    CHECK(std::string(fields[i].key) != "style/candidate_container");
    CHECK(std::string(fields[i].key) != "colors/preedit");
  }
  nova_ui_theme_free(t);

  // parse 同时含规范键与旧别名时，规范键优先；含预留字段不报错。
  t = nova_ui_theme_parse(
      "version: 1\n"
      "name: v1\n"
      "font:\n"
      "  latin: 'SF Pro'\n"
      "  preedit_size: 20\n"
      "layout:\n"
      "  mode: classic\n"
      "  backdrop: main_row\n"
      "  preedit_position: top\n"
      "  preedit_gap: 12\n"
      "  edge: 16\n"
      "  item_gap: 4\n"
      "shape:\n"
      "  edge: 6\n"
      "style:\n"
      "  connector: dot\n"
      "  branch: square\n"
      "  divider: line\n"
      "  syllable_separator: dot\n"
      "  candidate_container: card\n"
      "colors:\n"
      "  preedit: '#445566'\n"
      "  divider: '#778899'\n"
      "  connector: '#112233'\n");
  CHECK_STR(nova_ui_theme_problems(t), "");
  CHECK_STR(nova_ui_theme_get(t, "font/latin"), "SF Pro");
  CHECK_STR(nova_ui_theme_get(t, "font/preedit_size"), "20");
  CHECK_STR(nova_ui_theme_get(t, "layout/edge"), "16");  // 规范键优先于后续 shape/edge
  CHECK_STR(nova_ui_theme_get(t, "layout/backdrop"), "main_row");
  CHECK_STR(nova_ui_theme_get(t, "layout/preedit_position"), "top");
  CHECK_STR(nova_ui_theme_get(t, "layout/preedit_gap"), "12");
  CHECK_STR(nova_ui_theme_get(t, "style/connector"), "dot");
  CHECK_STR(nova_ui_theme_get(t, "style/branch"), "square");
  CHECK_STR(nova_ui_theme_get(t, "style/divider"), "line");
  CHECK_STR(nova_ui_theme_get(t, "style/syllable_separator"), "dot");
  CHECK_STR(nova_ui_theme_get(t, "style/candidate_container"), "card");
  CHECK(nova_ui_theme_has_color(t, NOVA_COLOR_PREEDIT));
  CHECK(nova_ui_theme_has_color(t, NOVA_COLOR_DIVIDER));
  CHECK(nova_ui_theme_has_color(t, NOVA_COLOR_CONNECTOR));
  // dump 再 parse 往返一致
  const std::string d1 = nova_ui_theme_dump(t);
  NovaUITheme* t2 = nova_ui_theme_parse(d1.c_str());
  CHECK_STR(nova_ui_theme_problems(t2), "");
  CHECK_STR(nova_ui_theme_dump(t2), d1);
  nova_ui_theme_free(t2);
  nova_ui_theme_free(t);
}

static void TestLayoutV2AndRegions() {
  std::string tree = Line("0", 0, 2, "wo", "我") + Line("0f", 2, 4, "ni", "你好", {"泥泞道路", "尼"});
  NovaUITree* tr = nova_ui_tree_parse(tree.c_str());
  NovaUIContent c = ContentFromTree(tr);
  c.letters = "woni";
  int br[] = {2};
  c.letter_breaks = br;
  c.letter_break_count = 1;
  c.cursor = 4;

  // 1. preedit_size=24, preedit_gap=12, preedit_position=top (即使 upward=1 也在上方),
  //    divider=line, connector=dot, branch=square, syllable_separator=dot, colors/preedit 显式设置。
  NovaUITheme* theme = nova_ui_theme_new();
  nova_ui_theme_set(theme, "font/preedit_size", "24");
  nova_ui_theme_set(theme, "layout/preedit_position", "top");
  nova_ui_theme_set(theme, "layout/preedit_gap", "12");
  nova_ui_theme_set(theme, "layout/backdrop", "main_row");
  nova_ui_theme_set(theme, "style/connector", "dot");
  nova_ui_theme_set(theme, "style/branch", "square");
  nova_ui_theme_set(theme, "style/divider", "line");
  nova_ui_theme_set(theme, "style/syllable_separator", "dot");
  nova_ui_theme_set(theme, "colors/preedit", "#112233");
  nova_ui_theme_set(theme, "colors/connector", "#445566");

  NovaUILayoutOptions opt = {0, 0, 900, 1, 1.0};
  double last_size = 0;
  NovaUILayout* lay = nova_ui_layout_create_v2(&c, theme, &opt, FakeMeasureV2, &last_size);
  const NovaUILayoutView* v = nova_ui_layout_view(lay);
  const NovaUIRegions* reg = nova_ui_layout_regions(lay);
  CHECK(reg != nullptr);
  CHECK(reg->has_preedit && reg->has_blocks && reg->has_candidates && reg->has_backdrop && reg->has_divider);
  CHECK(reg->upward == 1);
  // preedit_size=24 -> row_h = ceil(24 * 1.5) = 36；preedit 在顶部 y=10，候选下移到 10 + 36 + 12 = 58
  CHECK_NEAR(reg->preedit_rect.y, 10);
  CHECK_NEAR(reg->preedit_rect.height, 36);
  CHECK_NEAR(reg->candidates_rect.y, 58);
  CHECK_NEAR(reg->divider_y, 10 + 36 + 6);
  // 备选列在词块下方（因为 preedit_position=top 强制自上而下排）
  double chip_y = 0, alt_y = 0;
  for (int i = 0; i < v->hit_count; i++) {
    if (v->hits[i].action == NOVA_ACTION_FOCUS) chip_y = v->hits[i].rect.y;
    if (v->hits[i].action == NOVA_ACTION_PIN) alt_y = v->hits[i].rect.y;
  }
  CHECK_NEAR(chip_y, 58);
  CHECK(alt_y > chip_y);
  // main_row_rect 只包编码行 + 主词块 + edge，不含备选列高度与宽度
  CHECK(reg->main_row_rect.height < reg->panel_rect.height);
  CHECK(reg->main_row_rect.width < reg->panel_rect.width);
  CHECK_NEAR(reg->backdrop_rect.width, reg->main_row_rect.width);
  CHECK_NEAR(reg->backdrop_rect.height, reg->main_row_rect.height);
  // connector=dot -> 0 links，boxes 里有 4x4 radius=2 NOVA_COLOR_CONNECTOR 圆点
  CHECK(v->link_count == 0);
  bool found_dot = false, found_divider = false, found_sep = false, found_preedit_color = false;
  for (int i = 0; i < v->box_count; i++) {
    if (v->boxes[i].color == NOVA_COLOR_CONNECTOR && v->boxes[i].rect.width == 4 && v->boxes[i].radius == 2)
      found_dot = true;
    if (v->boxes[i].color == NOVA_COLOR_DIVIDER && v->boxes[i].rect.height == 1) found_divider = true;
  }
  for (int i = 0; i < v->run_count; i++) {
    if (std::string(v->runs[i].text) == "\xC2\xB7" && v->runs[i].color == NOVA_COLOR_DIM) found_sep = true;
    if (v->runs[i].font == NOVA_FONT_LETTER && v->runs[i].color == NOVA_COLOR_PREEDIT && v->runs[i].font_size == 24)
      found_preedit_color = true;
  }
  CHECK(found_dot && found_divider && found_sep && found_preedit_color);
  // branch=square -> path 存在但没有 CURVE
  CHECK(v->path_count > 0);
  for (int i = 0; i < v->path_count; i++) CHECK(v->path[i].kind != NOVA_PATH_CURVE);
  nova_ui_layout_free(lay);

  // 2. connector=none, branch=none, syllable_separator=none, backdrop=panel
  nova_ui_theme_set(theme, "layout/backdrop", "panel");
  nova_ui_theme_set(theme, "style/connector", "none");
  nova_ui_theme_set(theme, "style/branch", "none");
  nova_ui_theme_set(theme, "style/syllable_separator", "none");
  nova_ui_theme_set(theme, "font/preedit_size", "0");
  opt.upward = 0;
  lay = nova_ui_layout_create_v2(&c, theme, &opt, FakeMeasureV2, nullptr);
  v = nova_ui_layout_view(lay);
  reg = nova_ui_layout_regions(lay);
  CHECK(v->card == 1);
  CHECK(v->link_count == 0);
  CHECK(v->path_count == 0);
  CHECK_NEAR(reg->backdrop_rect.width, reg->panel_rect.width);
  CHECK_NEAR(reg->backdrop_rect.height, reg->panel_rect.height);
  // syllable_separator=none -> 4 字母紧贴，bg 宽 = 4 * letter_w + 16（无 gap）
  const double lw = std::round(nova_ui_font_size(NOVA_FONT_LETTER, 15) * 0.6);
  CHECK_NEAR(reg->preedit_rect.width, 4 * lw + 16);
  nova_ui_layout_free(lay);

  // 2b. syllable_separator=apostrophe：普通边界画 '，相邻已有手打 ' 时不重复画
  nova_ui_theme_set(theme, "style/syllable_separator", "apostrophe");
  lay = nova_ui_layout_create_v2(&c, theme, &opt, FakeMeasureV2, nullptr);
  v = nova_ui_layout_view(lay);
  int apos_count = 0;
  for (int i = 0; i < v->run_count; i++) {
    if (std::string(v->runs[i].text) == "'" && v->runs[i].color == NOVA_COLOR_DIM) apos_count++;
  }
  CHECK(apos_count == 1);
  nova_ui_layout_free(lay);

  NovaUIContent c_manual = c;
  c_manual.letters = "wo'ni";
  int br_manual[] = {2, 3};
  c_manual.letter_breaks = br_manual;
  c_manual.letter_break_count = 2;
  lay = nova_ui_layout_create_v2(&c_manual, theme, &opt, FakeMeasureV2, nullptr);
  v = nova_ui_layout_view(lay);
  int extra_apos = 0;
  for (int i = 0; i < v->run_count; i++) {
    if (std::string(v->runs[i].text) == "'" && v->runs[i].color == NOVA_COLOR_DIM) extra_apos++;
  }
  CHECK(extra_apos == 0);
  nova_ui_layout_free(lay);

  // 2c. font_scale（如 Windows DirectWrite 96/72）同时缩放 font/size 与 font/preedit_size
  nova_ui_theme_set(theme, "font/size", "15");
  nova_ui_theme_set(theme, "font/preedit_size", "12");
  NovaUILayoutOptions scaled_opt = {0, 0, 900, 0, 96.0 / 72.0};
  lay = nova_ui_layout_create_v2(&c, theme, &scaled_opt, FakeMeasureV2, nullptr);
  v = nova_ui_layout_view(lay);
  reg = nova_ui_layout_regions(lay);
  // preedit_size = 12 * 96 / 72 = 16 -> row_h = ceil(16 * 1.5) = 24
  CHECK_NEAR(reg->preedit_rect.height, 24);
  bool found_scaled_body = false, found_scaled_letter = false;
  for (int i = 0; i < v->run_count; i++) {
    if (v->runs[i].font == NOVA_FONT_BODY && std::fabs(v->runs[i].font_size - 20.0) < 1e-6) found_scaled_body = true;
    if (v->runs[i].font == NOVA_FONT_LETTER && std::fabs(v->runs[i].font_size - 16.0) < 1e-6) found_scaled_letter = true;
  }
  CHECK(found_scaled_body && found_scaled_letter);
  nova_ui_layout_free(lay);
  nova_ui_theme_set(theme, "font/preedit_size", "0");

  // 3. 无编码行的普通翻页列表：preedit_gap 与 divider 不生效，沿用四边 edge
  NovaUICandidate cands[] = {{"1", "一", ""}, {"2", "二", ""}};
  NovaUIContent list_c = {};
  list_c.preedit = "";
  list_c.sel_location = -1;
  list_c.letters = "";
  list_c.candidates = cands;
  list_c.candidate_count = 2;
  lay = nova_ui_layout_create_v2(&list_c, theme, &opt, FakeMeasureV2, nullptr);
  v = nova_ui_layout_view(lay);
  reg = nova_ui_layout_regions(lay);
  CHECK(!reg->has_preedit && !reg->has_blocks && reg->has_candidates && !reg->has_divider);
  CHECK_NEAR(v->hits[0].rect.x, 10);
  CHECK_NEAR(v->hits[0].rect.y, 10);
  CHECK_NEAR(reg->main_row_rect.width, reg->panel_rect.width);
  CHECK_NEAR(reg->main_row_rect.height, reg->panel_rect.height);
  nova_ui_layout_free(lay);

  // 4. 多排词块折行：main_row_rect 包含全部折行主词块，不含末排备选列。
  std::string long_tree =
      Line("0", 0, 4, "womf", "我们") + Line("0", 4, 8, "mktm", "明天") +
      Line("0f", 8, 12, "nihk", "你好", {"泥泞道路很长很长", "尼姑"});
  NovaUITree* ltr = nova_ui_tree_parse(long_tree.c_str());
  NovaUIContent lc = ContentFromTree(ltr);
  lc.letters = "womfmktmnihk";
  lc.cursor = 12;
  NovaUILayoutOptions wrap_opt = {0, 0, 100, 0, 1.0};  // 强制折成多排
  lay = nova_ui_layout_create_v2(&lc, theme, &wrap_opt, FakeMeasureV2, nullptr);
  reg = nova_ui_layout_regions(lay);
  v = nova_ui_layout_view(lay);
  // 确认最后一块折到了新排，且 main_row_rect 覆盖全部 FOCUS 词块、不含超宽 PIN 备选
  double max_chip_x = 0, max_chip_y = 0, max_alt_x = 0, max_alt_y = 0;
  for (int i = 0; i < v->hit_count; i++) {
    const auto& r = v->hits[i].rect;
    if (v->hits[i].action == NOVA_ACTION_FOCUS) {
      max_chip_x = std::max(max_chip_x, r.x + r.width);
      max_chip_y = std::max(max_chip_y, r.y + r.height);
    } else if (v->hits[i].action == NOVA_ACTION_PIN) {
      max_alt_x = std::max(max_alt_x, r.x + r.width);
      max_alt_y = std::max(max_alt_y, r.y + r.height);
    }
  }
  CHECK(max_alt_x > max_chip_x);
  CHECK(max_alt_y > max_chip_y);
  CHECK(reg->main_row_rect.x + reg->main_row_rect.width >= max_chip_x + 10 - 1e-6);
  CHECK(reg->main_row_rect.x + reg->main_row_rect.width < max_alt_x);
  CHECK(reg->main_row_rect.y + reg->main_row_rect.height >= max_chip_y + 10 - 1e-6);
  CHECK(reg->main_row_rect.y + reg->main_row_rect.height < max_alt_y);
  nova_ui_layout_free(lay);
  nova_ui_tree_free(ltr);

  nova_ui_theme_free(theme);
  nova_ui_tree_free(tr);
}

static void TestSkinSpecAndArrange() {
  char err[256] = {};
  const char* yaml =
      "version: 1\n"
      "wrap: main_row\n"
      "frame: frame.png\n"
      "slice: [20, 16, 20, 16]\n"
      "frame_padding: [12, 10, 14, 30]\n"
      "min_width: 240\n"
      "frame_height: 160\n"
      "decorations:\n"
      "  - {image: bg.png, side: bottom, mode: stretch, layer: background, y: 8, opacity: 80}\n"
      "  - {image: corner.png, side: top, mode: end, width: 40, x: 6, y: -12, layer: foreground, avoid: right}\n"
      "  - {image: corner.png, side: left, mode: center, width: 32, x: -10, avoid: left}\n";
  NovaSkinSpec* spec = nova_skin_spec_parse(yaml, err, sizeof(err));
  CHECK(spec != nullptr);
  if (!spec) return;
  CHECK(nova_skin_spec_wrap(spec) == NOVA_SKIN_WRAP_MAIN_ROW);
  CHECK(nova_skin_spec_min_width(spec) == 240);
  CHECK(nova_skin_spec_frame_height(spec) == 160);
  CHECK(nova_skin_spec_image_count(spec) == 3);  // 去重：frame.png, bg.png, corner.png
  CHECK_STR(nova_skin_spec_image_name(spec, 0), "frame.png");
  CHECK_STR(nova_skin_spec_image_name(spec, 1), "bg.png");
  CHECK_STR(nova_skin_spec_image_name(spec, 2), "corner.png");
  CHECK(nova_skin_spec_decoration_count(spec) == 3);
  NovaSkinDecorationInfo d1{};
  CHECK(nova_skin_spec_decoration(spec, 1, &d1));
  CHECK(d1.avoid == NOVA_SKIN_AVOID_RIGHT && d1.image_index == 2 && d1.width == 40);

  // 1. 高度公式验证（H=80, T=10, B=30, H+T+B=120 < frame_height=160 -> extra=40）
  //    top_extra = floor(40 * 10 / 40) = 10, bottom_extra = 30
  //    top = 0 - 10 - 10 = -20, fh = 160 -> bottom = 140
  NovaUIRegions reg{};
  reg.panel_rect = {0, 0, 200, 180};
  reg.main_row_rect = {0, 0, 150, 80};
  reg.has_blocks = 1;
  NovaSkinImageSize sizes[] = {{100, 100}, {64, 16}, {80, 40}};
  NovaSkinPlanHandle* plan_h = nova_skin_arrange(spec, sizes, 3, &reg);
  CHECK(plan_h != nullptr);
  const NovaSkinPlan* plan = nova_skin_plan_view(plan_h);
  // left = 0 - 12 = -12; raw_right = 150 + 14 = 164; min_width 240 -> right = -12 + 240 = 228
  CHECK_NEAR(plan->frame_rect.x, -12);
  CHECK_NEAR(plan->frame_rect.y, -20);
  CHECK_NEAR(plan->frame_rect.width, 240);
  CHECK_NEAR(plan->frame_rect.height, 160);
  // 绘制顺序：1 个 background + 9 个九宫格 + 2 个 foreground = 12 条命令
  CHECK(plan->cmd_count == 12);
  CHECK(plan->cmds[0].image_index == 1 && plan->cmds[0].is_frame_patch == 0);
  for (int i = 1; i <= 9; i++) CHECK(plan->cmds[i].image_index == 0 && plan->cmds[i].is_frame_patch == 1);
  CHECK(plan->cmds[10].image_index == 2 && plan->cmds[10].is_frame_patch == 0);
  CHECK(plan->cmds[11].image_index == 2 && plan->cmds[11].is_frame_patch == 0);
  // 外扩边距：left 装饰 x=-12 + (-10) = -22 -> extra.left >= 22；top 装饰 y=-20 + (-12) = -32 -> extra.top >= 32
  CHECK_NEAR(plan->extra.left, 22);
  CHECK_NEAR(plan->extra.top, 32);
  CHECK_NEAR(plan->extra.right, 234 - 200);  // corner-tr right = -12 + 240 - 40 + 6 + 40 = 234
  nova_skin_plan_free(plan_h);

  // 2. 内容高度超过 frame_height 时，绝不压缩 frame_padding（H=200, T=10, B=30 -> fh=240）
  reg.main_row_rect = {0, 0, 150, 200};
  plan_h = nova_skin_arrange(spec, sizes, 3, &reg);
  plan = nova_skin_plan_view(plan_h);
  CHECK_NEAR(plan->frame_rect.y, -10);
  CHECK_NEAR(plan->frame_rect.height, 240);
  nova_skin_plan_free(plan_h);
  nova_skin_spec_free(spec);

  // 3. T=0, B=0 且 H < frame_height 时平分多余高度；同时测试旧别名 layout: classic & padding
  spec = nova_skin_spec_parse(
      "version: 1\n"
      "layout: classic\n"
      "frame: box.png\n"
      "slice: [30, 30, 30, 30]\n"
      "padding: [0, 0, 0, 0]\n"
      "frame_height: 101\n"
      "decorations:\n"
      "  - {image: dot.png, side: top, mode: space-between, width: 10, count: 4}\n"
      "  - {image: dot.png, side: bottom, mode: repeat, width: 10, spacing: 20}\n",
      err, sizeof(err));
  CHECK(spec != nullptr);
  if (spec) {
    reg.panel_rect = {0, 0, 100, 50};
    reg.has_blocks = 0;
    NovaSkinImageSize sz2[] = {{80, 80}, {10, 10}};
    plan_h = nova_skin_arrange(spec, sz2, 2, &reg);
    CHECK(plan_h != nullptr);
    plan = nova_skin_plan_view(plan_h);
    // extra = 51 -> top_extra = floor(25.5) = 25, bottom_extra = 26 -> y = -25, h = 101
    CHECK_NEAR(plan->frame_rect.y, -25);
    CHECK_NEAR(plan->frame_rect.height, 101);
    // 9 patches + 4 space-between + (1 + floor((100-10)/20) = 5) repeat = 18
    CHECK(plan->cmd_count == 18);
    nova_skin_plan_free(plan_h);

    // 极小框体（宽 40 < slice.l+slice.r=60）：四角等比缩放不重叠
    reg.panel_rect = {0, 0, 40, 40};
    plan_h = nova_skin_arrange(spec, sz2, 2, &reg);
    CHECK(plan_h != nullptr);
    plan = nova_skin_plan_view(plan_h);
    CHECK_NEAR(plan->cmds[0].dst_rect.width, 20);  // 30 * (40 / 60)
    nova_skin_plan_free(plan_h);
    nova_skin_spec_free(spec);
  }

  // 4. 非法输入拦截：保留设备名、重复冲突别名、left+repeat、切片超图宽、总像素超限
  CHECK(nova_skin_spec_parse("version: 1\nframe: aux.png\nslice: [1,1,1,1]\n", err, sizeof(err)) == nullptr);
  CHECK(nova_skin_spec_parse("version: 1\nframe: ../a.png\nslice: [1,1,1,1]\n", err, sizeof(err)) == nullptr);
  CHECK(nova_skin_spec_parse(
            "version: 1\nframe: a.png\nslice: [1,1,1,1]\npadding: [1,1,1,1]\nframe_padding: [1,1,1,1]\n", err,
            sizeof(err)) == nullptr);
  CHECK(nova_skin_spec_parse(
            "version: 1\nframe: a.png\nslice: [1,1,1,1]\ndecorations:\n  - {image: b.png, side: left, mode: repeat}\n",
            err, sizeof(err)) == nullptr);
  NovaSkinSpec* ok_spec = nova_skin_spec_parse("version: 1\nframe: a.png\nslice: [50,10,50,10]\n", err, sizeof(err));
  CHECK(ok_spec != nullptr);
  if (ok_spec) {
    NovaSkinImageSize too_small[] = {{100, 100}};  // 50 + 50 >= 100
    CHECK(nova_skin_arrange(ok_spec, too_small, 1, &reg) == nullptr);
    NovaSkinImageSize too_big[] = {{2049, 100}};  // > 2048
    CHECK(nova_skin_arrange(ok_spec, too_big, 1, &reg) == nullptr);
    nova_skin_spec_free(ok_spec);
  }
}

void TestAltLabelStart() {
  {
    auto tree = Line("0o", 0, 2, "ni", "你", {"妮"});
    NovaUIAssembleInput x = {};
    x.input = "ni";
    x.prop_tree = tree.c_str();
    x.num_candidates = 1;
    x.prop_annotations = "1:1:dim:12:nb";
    Assembled a(x);
    CHECK(std::string(a.v->blocks[0].alts[0].text) == "妮");
    for (bool linear : {true, false}) for (bool upward : {true, false})
      for (bool share : {true, false}) for (double size : {14., 20., 28.}) {
        Laid layout(*a.v, size, linear, share, 900, upward);
        CHECK(layout.Run("妮") && layout.Run("nb") && layout.Run("1"));
        CHECK(layout.Run("nb") && layout.Run("nb")->font_size == 12);
        int pins = 0;
        for (int i = 0; i < layout.v->hit_count; ++i) {
          const auto& h = layout.v->hits[i];
          if (h.action == NOVA_ACTION_PIN && h.value == 1) ++pins;
        }
        CHECK(pins == 1);
      }
    for (int width : {45, 900}) {
      Laid layout(*a.v, 15, false, false, width, false);
      bool seen = false;
      for (int i = 0; i < layout.v->run_count; ++i)
        if (std::string(layout.v->runs[i].text) == "nb") seen = true;
      CHECK(seen == (width == 900));
    }
  }

  // Overview mode with prop_alt_label_start = "2": labels and NOVA_ACTION_PIN start from 2.
  {
    std::string tree = Line("0o", 0, 4, "gvdh", "归档", {"柜当", "龟档"}) +
                       Line("0o", 4, 8, "annq", "按钮", {"暗牛"});
    NovaUIAssembleInput x = {};
    x.input = "gvdhannq";
    x.prop_tree = tree.c_str();
    x.prop_alt_label_start = "2";
    x.num_candidates = 1;
    Assembled a(x);
    CHECK(a.v->alt_label_start == 2);
    Laid L(*a.v, 15, false, false, 900, false);
    std::vector<int> pin_values;
    for (int i = 0; i < L.v->hit_count; i++) {
      if (L.v->hits[i].action == NOVA_ACTION_PIN) pin_values.push_back(L.v->hits[i].value);
    }
    CHECK(pin_values.size() == 3);
    if (pin_values.size() == 3) {
      CHECK(pin_values[0] == 2 && pin_values[1] == 3 && pin_values[2] == 4);
    }
    bool saw_label_1 = false, saw_label_2 = false, saw_label_4 = false;
    for (int i = 0; i < L.v->run_count; i++) {
      if (L.v->runs[i].font == NOVA_FONT_LABEL && L.v->runs[i].text) {
        if (std::string(L.v->runs[i].text) == "1") saw_label_1 = true;
        if (std::string(L.v->runs[i].text) == "2") saw_label_2 = true;
        if (std::string(L.v->runs[i].text) == "4") saw_label_4 = true;
      }
    }
    CHECK(!saw_label_1 && saw_label_2 && saw_label_4);
  }

  // Focused block with prop_alt_label_start = "2": focused block alts also start from 2.
  {
    std::string tree = Line("0o", 0, 4, "gvdh", "归档", {"柜当"}) +
                       Line("0f", 4, 8, "annq", "按钮", {"暗牛", "按纽"});
    NovaUIAssembleInput x = {};
    x.input = "gvdhannq";
    x.prop_tree = tree.c_str();
    x.prop_alt_label_start = "2";
    x.num_candidates = 1;
    Assembled a(x);
    Laid L(*a.v, 15, false, false, 900, false);
    std::vector<int> pin_values;
    for (int i = 0; i < L.v->hit_count; i++) {
      if (L.v->hits[i].action == NOVA_ACTION_PIN) pin_values.push_back(L.v->hits[i].value);
    }
    CHECK(pin_values.size() == 2);
    if (pin_values.size() == 2) {
      CHECK(pin_values[0] == 2 && pin_values[1] == 3);
    }
  }
}

int main() {
  TestParse();
  TestPalette();
  TestAssemble();
  TestLayoutStatusAndEmpty();
  TestLayoutTree();
  TestRefinedBadge();
  TestLayoutOverviewAndPage();
  TestLayoutSelectedChar();
  TestLayoutLetters();
  TestLetterBreaks();
  TestLongLettersAndPreeditWrap();
  TestLayoutList();
  TestTheme();
  TestThemeFiles();
  TestThemeV1AndAliases();
  TestLayoutV2AndRegions();
  TestSkinSpecAndArrange();
  TestAltLabelStart();
  std::printf("%d checks, %d failures\n", g_checks, g_failures);
  return g_failures == 0 ? 0 : 1;
}
