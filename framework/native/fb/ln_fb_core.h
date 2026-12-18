/* Freestanding C99 LeanNative Wire (Html Msg) layout, rasterizer, hit-test & audit engine.
 *
 * Units:
 *   - Framebuffer pixels (`ARGB8888`), owner buffer (`uint16_t`), glyph bboxes,
 *     `safe_top_px`, `safe_bottom_px`, `frame_px`, `clip_px`, and hit-test `(px, py)`
 *     are in PHYSICAL PIXELS.
 *   - `frame_pt`, `clip_frame_pt`, and `issue.rect_pt` are in LOGICAL POINTS
 *     (`px / cfg.scale`), matching `LeanNative.Journey.Protocol.Rect`.
 *
 * Zero libc malloc/stdio/stdlib/math. Caller supplies all backing buffers.
 */

#ifndef LN_FB_CORE_H
#define LN_FB_CORE_H

#include <stdint.h>
#include <stddef.h>
#include "ln_ttf.h"

#ifdef __cplusplus
extern "C" {
#endif

#define LN_FB_MAX_NODES       512
#define LN_FB_MAX_GLYPHS     8192
#define LN_FB_MAX_JSON_NODES 2048
#define LN_FB_MAX_DEPTH        32
#define LN_FB_MAX_TEXT        192
#define LN_FB_MAX_LABEL       160
#define LN_FB_MAX_HANDLE       48
#define LN_FB_MAX_ACTIONS       8
#define LN_FB_MAX_ISSUES       64
#define LN_FB_MAX_OPTIONS      24
#define LN_FB_MAX_TABS          8

typedef struct {
  float x, y, w, h;
} ln_fb_rect_t;

typedef struct {
  int x, y, w, h;
} ln_fb_pxrect_t;

typedef struct {
  int width_px;
  int height_px;
  float scale;          /* pixels per logical point (e.g. 2.0f or 3.0f) */
  int safe_top_px;      /* top unsafe band height in px (e.g. 170 on Pixel) */
  int safe_bottom_px;   /* bottom safe Y boundary in px (0 => height_px) */
  int dark;             /* 0 = light, 1 = dark */
  float text_scale;     /* 1.0f default; clamped to [0.75f, 1.85f] */
} ln_fb_config_t;

typedef struct {
  uint16_t owner_id;
  uint32_t codepoint;
  int16_t x, y, w, h;   /* pixel rect in final framebuffer */
  uint32_t fg_argb;
  uint32_t bg_argb;
} ln_fb_glyph_t;

typedef struct {
  char handle[LN_FB_MAX_HANDLE];
  char parent[LN_FB_MAX_HANDLE];
  int parent_idx;       /* -1 if root */
  uint16_t owner_id;    /* 1-based; 0 = canvas background */
  char role[24];        /* Protocol.lean Role.toWire string */
  char label[LN_FB_MAX_LABEL];
  char value[LN_FB_MAX_TEXT];
  char placeholder[LN_FB_MAX_LABEL];
  uint8_t has_placeholder;
  uint8_t enabled;
  uint8_t selected;
  uint8_t expanded;
  uint8_t focused;
  uint8_t hidden;
  uint8_t obscured;
  ln_fb_rect_t frame_pt;
  ln_fb_rect_t clip_frame_pt;
  ln_fb_pxrect_t frame_px;
  ln_fb_pxrect_t clip_px;
  int z;
  char container[LN_FB_MAX_HANDLE];
  char row_key[96];     /* populated from "id":"rowKey:<domain>:<key>" as "<domain>:<key>" */
  char id[96];          /* raw wire "id" for diagnostics (not a selector) */
  char actions[LN_FB_MAX_ACTIONS][20];
  int action_count;
  int wire_path[LN_FB_MAX_DEPTH];
  int wire_path_len;
  uint32_t fg_argb;
  uint32_t bg_argb;
  int contrast_x10;
  uint8_t truncated;
  uint8_t clipped;
  uint8_t is_placeholder;
  uint8_t is_text;
  uint8_t is_interactive;
  uint8_t is_scroll_child;
  uint8_t is_row_container;
  uint8_t in_modal;
  uint8_t emits_owner;
  uint8_t toggle_on;
  uint8_t accepts_submit;
  uint8_t has_stepper_rects;
  ln_fb_pxrect_t stepper_minus_px;
  ln_fb_pxrect_t stepper_plus_px;
  int stepper_val, stepper_lo, stepper_hi;
  int tab_index;
  int option_count, option_selected;
  char options[LN_FB_MAX_OPTIONS][48];
} ln_fb_node_t;

typedef struct {
  int safe_top_px;      /* <0 => ctx->cfg.safe_top_px */
  int safe_bottom_px;   /* <=0 => ctx->cfg.safe_bottom_px */
  int min_contrast_x10; /* e.g. 45 for strict WCAG 2.1 AA 4.5:1 */
  uint8_t check_occlusion;
  uint8_t check_clipping;
  uint8_t check_truncation;
  uint8_t check_blank;
  uint8_t check_contrast;
} ln_fb_audit_rules_t;

typedef struct {
  char kind[32];        /* blankFrame, occluded, clipped, truncated, lowContrast, missingInk */
  char label[LN_FB_MAX_LABEL];
  char detail[224];
  ln_fb_pxrect_t rect_px;
  ln_fb_rect_t rect_pt;
} ln_fb_issue_t;

typedef enum {
  LN_JSON_NULL = 0,
  LN_JSON_BOOL,
  LN_JSON_INT,
  LN_JSON_STR,
  LN_JSON_ARR,
  LN_JSON_OBJ
} ln_json_type_t;

typedef struct {
  uint8_t type;
  uint8_t bool_val;
  int32_t int_val;
  int32_t key_off;      /* offset into str_arena for object property name */
  int32_t key_len;
  int32_t str_off;      /* offset into str_arena for LN_JSON_STR */
  int32_t str_len;
  int32_t first_child;  /* -1 if none */
  int32_t next_sibling; /* -1 if none */
} ln_fb_json_node_t;

typedef struct {
  size_t fb_bytes;
  size_t owner_bytes;
  size_t glyphs_bytes;
  size_t nodes_bytes;
  size_t json_nodes_bytes;
  size_t str_arena_bytes;
  size_t ttf_scratch_bytes;
  size_t total_bytes;
  int glyph_count;
  int node_count;
  int json_count;
  int str_used;
} ln_fb_mem_stats_t;

typedef struct {
  ln_fb_config_t cfg;

  uint32_t *fb;         /* width_px * height_px ARGB8888 */
  uint16_t *owner;      /* width_px * height_px ownerId shadow buffer */

  ln_fb_glyph_t *glyphs;
  int glyph_cap;
  int glyph_count;

  ln_fb_node_t *nodes;
  int node_cap;
  int node_count;

  ln_fb_json_node_t *json_nodes;
  int json_cap;
  int json_count;
  int json_root;

  char *str_arena;
  int str_cap;
  int str_used;

  ln_ttf_scratch_t *ttf_scratch;
  ln_ttf_font_t font_sans;
  ln_ttf_font_t font_mono;
  ln_ttf_font_t font_mono_bold;

  int scroll_y_px;
  int max_scroll_y_px;
  int content_height_px;
  int scroll_area_top_px;
  int scroll_area_bot_px;

  int modal_scroll_y_px;
  int modal_max_scroll_y_px;
  int modal_scroll_top_px;
  int modal_scroll_bot_px;

  int has_focus;
  int focus_path[LN_FB_MAX_DEPTH];
  int focus_path_len;

  int has_picker_open;
  int picker_path[LN_FB_MAX_DEPTH];
  int picker_path_len;

  uint32_t frame_id;
  uint16_t next_owner_id;
  int modal_active;
  int modal_root_node;
  int nav_bar_bottom_px;
  int tab_bar_top_px;

  void *glyph_cache_mem;
  size_t glyph_cache_bytes;
  uint32_t glyph_cache_hits;
  uint32_t glyph_cache_misses;

  char last_error[128];
} ln_fb_ctx_t;

/* Populate default 390x844@2x light config. */
void ln_fb_default_config(ln_fb_config_t *cfg);

/* Populate strict WCAG AA audit rules matching ctx->cfg safe area. */
void ln_fb_default_audit_rules(const ln_fb_ctx_t *ctx, ln_fb_audit_rules_t *rules);

/* Initialize renderer context with caller-provided buffers and embedded OFL fonts.
 * Returns 0 on success, -1 on invalid args or font init failure.
 */
int ln_fb_init(ln_fb_ctx_t *ctx,
               const ln_fb_config_t *cfg,
               uint32_t *fb,
               uint16_t *owner,
               ln_fb_glyph_t *glyphs, int glyph_cap,
               ln_fb_node_t *nodes, int node_cap,
               ln_fb_json_node_t *json_nodes, int json_cap,
               char *str_arena, int str_cap,
               ln_ttf_scratch_t *ttf_scratch);

/* Update appearance/textScale/safe-area config (call ln_fb_render_last to redraw). */
void ln_fb_set_config(ln_fb_ctx_t *ctx, const ln_fb_config_t *cfg);

/* Track focused wire path (pass path == NULL or path_len <= 0 to clear). */
void ln_fb_set_focus(ln_fb_ctx_t *ctx, const int *path, int path_len);

/* Track open picker modal wire path (pass path == NULL or path_len <= 0 to close). */
void ln_fb_set_picker_open(ln_fb_ctx_t *ctx, const int *path, int path_len);

/* Attach an optional caller-owned glyph bitmap cache (zero malloc).
 * Passing mem == NULL or bytes < 16384 disables caching and falls back to direct rasterization.
 * Preserved across ln_fb_render_wire_json / ln_fb_render_last / ln_fb_set_scroll calls.
 */
void ln_fb_set_glyph_cache(ln_fb_ctx_t *ctx, void *mem, size_t bytes);

/* Read cumulative glyph cache hit/miss counters. */
void ln_fb_glyph_cache_stats(const ln_fb_ctx_t *ctx, uint32_t *out_hits, uint32_t *out_misses);

/* Parse Wire JSON (`Html.toWire` JSON) and render a complete frame in one pass.
 * Returns 0 on success, -1 on parse/render error (see ctx->last_error).
 */
int ln_fb_render_wire_json(ln_fb_ctx_t *ctx, const char *wire_json, int json_len);

/* Re-render the last parsed Wire tree (after scroll, config, or focus change). */
int ln_fb_render_last(ln_fb_ctx_t *ctx);

/* Scroll vertically by delta_px (clamped to [0, max_scroll_y_px]) and re-render.
 * Returns the clamped scroll_y_px.
 */
int ln_fb_set_scroll(ln_fb_ctx_t *ctx, int delta_px);

/* Scroll the given node index into the visible scroll viewport and re-render if moved.
 * Returns 1 if scroll_y_px changed, 0 otherwise.
 */
int ln_fb_scroll_into_view(ln_fb_ctx_t *ctx, int node_idx);

/* Hit-test physical pixel (px, py) strictly against owner buffer, frame ∩ clip,
 * enabled, !hidden, !obscured, topmost z. Returns node index or -1.
 */
int ln_fb_hit_test(const ln_fb_ctx_t *ctx, int px, int py);

/* For a stepper node, returns -1 if (px,py) hits '-', +1 if '+', 0 otherwise. */
int ln_fb_stepper_hit_delta(const ln_fb_ctx_t *ctx, int node_idx, int px, int py);

/* Exact WCAG 2.1 contrast ratio * 10 (e.g. 45 == 4.5:1) between two ARGB colors. */
int ln_fb_contrast_x10(uint32_t fg_argb, uint32_t bg_argb);

/* Audit framebuffer + owner shadow buffer + glyph ring + node table.
 * Returns total number of issues detected (writes up to max_issues into issues[]).
 */
int ln_fb_audit_visual(const ln_fb_ctx_t *ctx,
                       const ln_fb_audit_rules_t *rules,
                       ln_fb_issue_t *issues, int max_issues);

/* Compute backing buffer memory footprint and current usage counters. */
void ln_fb_get_mem_stats(const ln_fb_ctx_t *ctx, ln_fb_mem_stats_t *out);

/* Negative-control test helpers (plant defects directly into rendered frame state). */
void ln_fb_plant_occluder(ln_fb_ctx_t *ctx, int x, int y, int w, int h,
                          uint32_t argb, uint16_t fake_owner_id);
void ln_fb_plant_glyph(ln_fb_ctx_t *ctx, uint16_t owner_id, uint32_t cp,
                       int x, int y, int w, int h,
                       uint32_t fg_argb, uint32_t bg_argb);
void ln_fb_plant_pixel_rect(ln_fb_ctx_t *ctx, int x, int y, int w, int h,
                            uint32_t argb);

#ifdef __cplusplus
}
#endif

#endif /* LN_FB_CORE_H */
