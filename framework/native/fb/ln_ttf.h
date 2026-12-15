/* Freestanding C99 TrueType (glyf) outline parser & scanline AA rasterizer.
 * Zero libc file I/O, zero malloc, zero <stdio.h>/<stdlib.h>/<math.h>.
 */

#ifndef LN_TTF_H
#define LN_TTF_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define LN_TTF_MAX_POINTS   1024
#define LN_TTF_MAX_CONTOURS   64
#define LN_TTF_MAX_EDGES    6144
#define LN_TTF_MAX_HITS      256
#define LN_TTF_MAX_COV_DIM   256
#define LN_TTF_MAX_COMP_DEPTH  4

typedef struct {
  float x0, y0;
  float x1, y1;
  int8_t dir;
} ln_ttf_edge_t;

typedef struct {
  const uint8_t *data;
  uint32_t len;

  uint32_t head_off, head_len;
  uint32_t hhea_off, hhea_len;
  uint32_t maxp_off, maxp_len;
  uint32_t cmap_off, cmap_len;
  uint32_t loca_off, loca_len;
  uint32_t hmtx_off, hmtx_len;
  uint32_t glyf_off, glyf_len;
  uint32_t kern_off, kern_len;

  uint32_t cmap4_off;
  uint32_t cmap12_off;
  uint32_t kern0_off;
  uint16_t kern0_npairs;

  uint16_t units_per_em;
  uint16_t num_glyphs;
  uint16_t num_hmetrics;
  int16_t ascender;
  int16_t descender;
  int16_t line_gap;
  int16_t loca_fmt; /* 0 = short (uint16*2), 1 = long (uint32) */
  int valid;
} ln_ttf_font_t;

/* Caller-owned scratch arena so ln_ttf.c needs zero heap or static mutables. */
typedef struct {
  float px[LN_TTF_MAX_POINTS];
  float py[LN_TTF_MAX_POINTS];
  uint8_t on[LN_TTF_MAX_POINTS];
  uint16_t end_pts[LN_TTF_MAX_CONTOURS];

  ln_ttf_edge_t edges[LN_TTF_MAX_EDGES];
  int edge_count;

  float row_cov[LN_TTF_MAX_COV_DIM];
  uint8_t cov_buf[LN_TTF_MAX_COV_DIM * LN_TTF_MAX_COV_DIM];

  struct {
    float x;
    int8_t dir;
  } hits[LN_TTF_MAX_HITS];
} ln_ttf_scratch_t;

/* Initialize a font view over embedded TTF bytes. Returns 0 on success, -1 on error. */
int ln_ttf_init(ln_ttf_font_t *font, const uint8_t *data, uint32_t len);

/* Look up glyph index for Unicode codepoint (cmap format 12 then 4). Returns 0 if missing. */
uint16_t ln_ttf_glyph_index(const ln_ttf_font_t *font, uint32_t cp);

/* Scaled vertical font metrics in pixels (ascent > 0, descent <= 0, line_gap >= 0). */
void ln_ttf_get_vmetrics(const ln_ttf_font_t *font, float px_size,
                         int *ascent_px, int *descent_px, int *line_gap_px);

/* Decode next UTF-8 codepoint in [*p, end). Invalid bytes yield U+FFFD. */
uint32_t ln_utf8_next(const char **p, const char *end);

/* Returns 1 for zero-width formatting characters stripped in measurements/UI text. */
int ln_ttf_is_zero_width(uint32_t cp);

/* Advance width in pixels (with optional kerning against prev_cp). */
float ln_ttf_measure_char_f(const ln_ttf_font_t *font,
                            const ln_ttf_font_t *fallback,
                            uint32_t cp, uint32_t prev_cp,
                            float px_size, int bold);

/* Rounded advance width in pixels for a UTF-8 string of byte length len (<0 => NUL-terminated). */
int ln_ttf_measure_utf8(const ln_ttf_font_t *font,
                        const ln_ttf_font_t *fallback,
                        const char *s, int len,
                        float px_size, int bold);

/* Rasterize a single glyph (or fallback / procedural vector glyph) into 8-bit coverage [0..255].
 * Coordinates: out_xoff, out_yoff are offsets relative to pen (x, baseline_y),
 * so bitmap pixel (0,0) draws at (pen_x + out_xoff, baseline_y + out_yoff).
 * Returns 0 on success (including empty space glyphs where out_gw == 0), -1 on error.
 */
int ln_ttf_rasterize_glyph(const ln_ttf_font_t *font,
                           const ln_ttf_font_t *fallback,
                           ln_ttf_scratch_t *scratch,
                           uint32_t cp, float px_size, int bold,
                           uint8_t *out_cov, int buf_w, int buf_h,
                           int *out_xoff, int *out_yoff,
                           int *out_gw, int *out_gh,
                           float *out_adv);

/* Check whether a codepoint has either a font glyph or a built-in procedural vector glyph. */
int ln_ttf_has_procedural(uint32_t cp);

#ifdef __cplusplus
}
#endif

#endif /* LN_TTF_H */
