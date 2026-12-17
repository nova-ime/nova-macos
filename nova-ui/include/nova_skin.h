/*
 * nova_skin.h
 * Nova 静态皮肤（L3 Skin）的平台无关纯数学层：skin.yaml 解析、九宫格切片与多层装饰几何规划。
 *
 * 零平台依赖、零图片解码依赖、零网络/文件 IO。
 * 各端（Windows 可选 DLL / macOS / Linux / 皮肤工坊）只需完成 SHA-256 核验与 PNG 解码，
 * 将图片宽高数组与 NovaUIRegions 传入 nova_skin_arrange，即可获得像素级一致的绘制指令。
 */
#ifndef NOVA_SKIN_H_
#define NOVA_SKIN_H_

#include <stddef.h>

#include "nova_ui.h"

#ifdef __cplusplus
extern "C" {
#endif

#define NOVA_SKIN_MAX_BYTES 16384
#define NOVA_SKIN_MAX_EDGE 2048
#define NOVA_SKIN_MAX_TOTAL_PIXELS 4194304
#define NOVA_SKIN_MAX_DECORATIONS 16
#define NOVA_SKIN_MAX_REPEAT 128

typedef enum {
  NOVA_SKIN_WRAP_PANEL = 0,    /* 包裹整个候选面板 */
  NOVA_SKIN_WRAP_MAIN_ROW = 1  /* 仅包裹编码行与全部主词块（含折行），备选列留在框外 */
} NovaSkinWrap;

typedef enum {
  NOVA_SKIN_SIDE_LEFT = 0,
  NOVA_SKIN_SIDE_RIGHT,
  NOVA_SKIN_SIDE_TOP,
  NOVA_SKIN_SIDE_BOTTOM
} NovaSkinSide;

typedef enum {
  NOVA_SKIN_MODE_START = 0,
  NOVA_SKIN_MODE_CENTER,
  NOVA_SKIN_MODE_END,
  NOVA_SKIN_MODE_REPEAT,
  NOVA_SKIN_MODE_SPACE_BETWEEN,
  NOVA_SKIN_MODE_STRETCH
} NovaSkinMode;

typedef enum {
  NOVA_SKIN_LAYER_BACKGROUND = 0,
  NOVA_SKIN_LAYER_FOREGROUND = 1
} NovaSkinLayer;

typedef enum {
  NOVA_SKIN_AVOID_NONE = 0,
  NOVA_SKIN_AVOID_LEFT,
  NOVA_SKIN_AVOID_RIGHT,
  NOVA_SKIN_AVOID_TOP,
  NOVA_SKIN_AVOID_BOTTOM
} NovaSkinAvoid;

typedef struct {
  double left, top, right, bottom;
} NovaSkinInsets;

typedef struct {
  int width, height;
} NovaSkinImageSize;

typedef struct {
  int image_index; /* 去重后的图片表下标（0 固定为 frame） */
  NovaSkinSide side;
  NovaSkinMode mode;
  NovaSkinLayer layer;
  NovaSkinAvoid avoid; /* 编辑器回读提示，运行时绘制忽略 */
  int width;           /* 0 表示使用原图宽度 */
  int x, y;
  int opacity; /* 0..100 */
  int spacing; /* repeat 用，4..2048 */
  int count;   /* space-between 用，2..64 */
} NovaSkinDecorationInfo;

typedef struct {
  int image_index;     /* 对应去重图像表下标，0 固定为 frame */
  NovaUIRect src_rect; /* 原图像素源矩形 */
  NovaUIRect dst_rect; /* 相对面板内容原点的逻辑目标矩形 */
  double opacity;      /* 0.0 .. 1.0 */
  int is_frame_patch;  /* 1 表示九宫格切片，各端绘制时应将共享边对齐到物理像素 */
} NovaSkinDrawCmd;

typedef struct {
  NovaSkinInsets extra;        /* 相对 panel_rect 四边外扩的逻辑像素 */
  NovaUIRect frame_rect;       /* 九宫格框体总矩形（相对面板内容原点） */
  const NovaSkinDrawCmd* cmds; /* 已按 background -> 9-slice -> foreground 排序 */
  int cmd_count;
} NovaSkinPlan;

typedef struct NovaSkinSpec NovaSkinSpec;
typedef struct NovaSkinPlanHandle NovaSkinPlanHandle;

/* 解析 skin.yaml 文本。失败返回 NULL，若提供 error_buf 则写入简明 UTF-8 错误说明。 */
NovaSkinSpec* nova_skin_spec_parse(const char* yaml, char* error_buf, size_t error_cap);
void nova_skin_spec_free(NovaSkinSpec* spec);

NovaSkinWrap nova_skin_spec_wrap(const NovaSkinSpec* spec);
NovaSkinInsets nova_skin_spec_slice(const NovaSkinSpec* spec);
NovaSkinInsets nova_skin_spec_frame_padding(const NovaSkinSpec* spec);
int nova_skin_spec_min_width(const NovaSkinSpec* spec);
int nova_skin_spec_frame_height(const NovaSkinSpec* spec);

/* 去重后的 PNG 文件列表；下标 0 永远是 frame。 */
int nova_skin_spec_image_count(const NovaSkinSpec* spec);
const char* nova_skin_spec_image_name(const NovaSkinSpec* spec, int index);

int nova_skin_spec_decoration_count(const NovaSkinSpec* spec);
int nova_skin_spec_decoration(const NovaSkinSpec* spec, int index, NovaSkinDecorationInfo* out);

/* 按已解码图片的宽高数组与语义锚框计算九宫格与装饰绘制计划。校验失败返回 NULL。 */
NovaSkinPlanHandle* nova_skin_arrange(const NovaSkinSpec* spec, const NovaSkinImageSize* image_sizes, int image_count,
                                      const NovaUIRegions* regions);
const NovaSkinPlan* nova_skin_plan_view(const NovaSkinPlanHandle* handle);
void nova_skin_plan_free(NovaSkinPlanHandle* handle);

#ifdef __cplusplus
}
#endif
#endif /* NOVA_SKIN_H_ */
