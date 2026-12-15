/* Freestanding C99 TrueType (glyf) outline parser & scanline AA rasterizer.
 * Zero libc file I/O, zero malloc, zero <stdio.h>/<stdlib.h>/<math.h>.
 */

#include "ln_ttf.h"

/* ---------- Freestanding tiny helpers ---------- */

static inline float ln_minf(float a, float b) { return a < b ? a : b; }
static inline float ln_clamp01(float x) { return x < 0.0f ? 0.0f : (x > 1.0f ? 1.0f : x); }

static inline int ln_floori(float x) {
  int i = (int)x;
  return (x < (float)i) ? (i - 1) : i;
}

static inline int ln_ceili(float x) {
  int i = (int)x;
  return (x > (float)i) ? (i + 1) : i;
}

static inline int ln_roundi(float x) {
  return x >= 0.0f ? (int)(x + 0.5f) : (int)(x - 0.5f);
}

static void ln_zero_bytes(void *dst, size_t n) {
  uint8_t *p = (uint8_t *)dst;
  for (size_t i = 0; i < n; i++) p[i] = 0;
}

static inline uint16_t rd_u16(const uint8_t *d, uint32_t len, uint32_t off) {
  if (off + 2u > len) return 0u;
  return (uint16_t)(((uint16_t)d[off] << 8) | (uint16_t)d[off + 1u]);
}

static inline int16_t rd_i16(const uint8_t *d, uint32_t len, uint32_t off) {
  return (int16_t)rd_u16(d, len, off);
}

static inline uint32_t rd_u32(const uint8_t *d, uint32_t len, uint32_t off) {
  if (off + 4u > len) return 0u;
  return ((uint32_t)d[off] << 24) |
         ((uint32_t)d[off + 1u] << 16) |
         ((uint32_t)d[off + 2u] << 8) |
         (uint32_t)d[off + 3u];
}

static inline float rd_f2dot14(const uint8_t *d, uint32_t len, uint32_t off) {
  return (float)rd_i16(d, len, off) / 16384.0f;
}

static inline uint32_t make_tag(char a, char b, char c, char d) {
  return ((uint32_t)(uint8_t)a << 24) |
         ((uint32_t)(uint8_t)b << 16) |
         ((uint32_t)(uint8_t)c << 8) |
         (uint32_t)(uint8_t)d;
}

/* ---------- UTF-8 helpers ---------- */

int ln_ttf_is_zero_width(uint32_t cp) {
  return cp == 0x200Bu || cp == 0x200Cu || cp == 0x200Du || cp == 0xFEFFu;
}

uint32_t ln_utf8_next(const char **p, const char *end) {
  if (!p || !*p || *p >= end) return 0u;
  const uint8_t *s = (const uint8_t *)(*p);
  size_t rem = (size_t)(end - *p);
  uint8_t b0 = s[0];
  if (b0 < 0x80u) {
    *p += 1;
    return (uint32_t)b0;
  }
  if ((b0 & 0xE0u) == 0xC0u && rem >= 2u && (s[1] & 0xC0u) == 0x80u) {
    uint32_t cp = ((uint32_t)(b0 & 0x1Fu) << 6) | (uint32_t)(s[1] & 0x3Fu);
    *p += 2;
    return cp >= 0x80u ? cp : 0xFFFDu;
  }
  if ((b0 & 0xF0u) == 0xE0u && rem >= 3u &&
      (s[1] & 0xC0u) == 0x80u && (s[2] & 0xC0u) == 0x80u) {
    uint32_t cp = ((uint32_t)(b0 & 0x0Fu) << 12) |
                  ((uint32_t)(s[1] & 0x3Fu) << 6) |
                  (uint32_t)(s[2] & 0x3Fu);
    *p += 3;
    return cp >= 0x800u ? cp : 0xFFFDu;
  }
  if ((b0 & 0xF8u) == 0xF0u && rem >= 4u &&
      (s[1] & 0xC0u) == 0x80u && (s[2] & 0xC0u) == 0x80u &&
      (s[3] & 0xC0u) == 0x80u) {
    uint32_t cp = ((uint32_t)(b0 & 0x07u) << 18) |
                  ((uint32_t)(s[1] & 0x3Fu) << 12) |
                  ((uint32_t)(s[2] & 0x3Fu) << 6) |
                  (uint32_t)(s[3] & 0x3Fu);
    *p += 4;
    return (cp >= 0x10000u && cp <= 0x10FFFFu) ? cp : 0xFFFDu;
  }
  *p += 1;
  return 0xFFFDu;
}

/* ---------- Font table parsing ---------- */

int ln_ttf_init(ln_ttf_font_t *font, const uint8_t *data, uint32_t len) {
  if (!font || !data || len < 12u) return -1;
  ln_zero_bytes(font, sizeof(*font));
  font->data = data;
  font->len = len;

  uint32_t sfnt = rd_u32(data, len, 0u);
  if (sfnt != 0x00010000u && sfnt != make_tag('t', 'r', 'u', 'e')) return -1;

  uint16_t ntab = rd_u16(data, len, 4u);
  if (12u + (uint32_t)ntab * 16u > len) return -1;

  for (uint16_t i = 0; i < ntab; i++) {
    uint32_t rec = 12u + (uint32_t)i * 16u;
    uint32_t tag = rd_u32(data, len, rec);
    uint32_t off = rd_u32(data, len, rec + 8u);
    uint32_t tlen = rd_u32(data, len, rec + 12u);
    if (off > len || tlen > len - off) continue;
    if (tag == make_tag('h', 'e', 'a', 'd')) { font->head_off = off; font->head_len = tlen; }
    else if (tag == make_tag('h', 'h', 'e', 'a')) { font->hhea_off = off; font->hhea_len = tlen; }
    else if (tag == make_tag('m', 'a', 'x', 'p')) { font->maxp_off = off; font->maxp_len = tlen; }
    else if (tag == make_tag('c', 'm', 'a', 'p')) { font->cmap_off = off; font->cmap_len = tlen; }
    else if (tag == make_tag('l', 'o', 'c', 'a')) { font->loca_off = off; font->loca_len = tlen; }
    else if (tag == make_tag('h', 'm', 't', 'x')) { font->hmtx_off = off; font->hmtx_len = tlen; }
    else if (tag == make_tag('g', 'l', 'y', 'f')) { font->glyf_off = off; font->glyf_len = tlen; }
    else if (tag == make_tag('k', 'e', 'r', 'n')) { font->kern_off = off; font->kern_len = tlen; }
  }

  if (font->head_len < 54u || font->hhea_len < 36u || font->maxp_len < 6u ||
      font->cmap_len < 4u || font->loca_len < 4u || font->hmtx_len < 4u ||
      font->glyf_len == 0u) {
    return -1;
  }

  font->units_per_em = rd_u16(data, len, font->head_off + 18u);
  font->loca_fmt = rd_i16(data, len, font->head_off + 50u);
  font->ascender = rd_i16(data, len, font->hhea_off + 4u);
  font->descender = rd_i16(data, len, font->hhea_off + 6u);
  font->line_gap = rd_i16(data, len, font->hhea_off + 8u);
  font->num_hmetrics = rd_u16(data, len, font->hhea_off + 34u);
  font->num_glyphs = rd_u16(data, len, font->maxp_off + 4u);

  if (font->units_per_em == 0u || font->num_glyphs == 0u || font->num_hmetrics == 0u) {
    return -1;
  }

  /* Discover cmap format 4 and format 12 subtables (prefer Unicode / Windows). */
  uint16_t nsub = rd_u16(data, len, font->cmap_off + 2u);
  int best4_prio = 0, best12_prio = 0;
  for (uint16_t i = 0; i < nsub; i++) {
    uint32_t rec = font->cmap_off + 4u + (uint32_t)i * 8u;
    if (rec + 8u > font->cmap_off + font->cmap_len) break;
    uint16_t pid = rd_u16(data, len, rec);
    uint16_t eid = rd_u16(data, len, rec + 2u);
    uint32_t sub = font->cmap_off + rd_u32(data, len, rec + 4u);
    if (sub + 4u > len) continue;
    uint16_t fmt = rd_u16(data, len, sub);
    int prio = 0;
    if (pid == 3u && eid == 10u) prio = 4;
    else if (pid == 0u && eid >= 3u) prio = 3;
    else if (pid == 3u && eid == 1u) prio = 2;
    else if (pid == 0u) prio = 1;
    if (prio == 0) continue;
    if (fmt == 4u && prio > best4_prio) {
      best4_prio = prio;
      font->cmap4_off = sub;
    } else if (fmt == 12u && prio > best12_prio) {
      best12_prio = prio;
      font->cmap12_off = sub;
    }
  }
  if (font->cmap4_off == 0u && font->cmap12_off == 0u) return -1;

  /* Optional kern table format 0 (horizontal kerning pairs). */
  if (font->kern_len >= 12u) {
    uint16_t ver = rd_u16(data, len, font->kern_off);
    uint16_t kntab = rd_u16(data, len, font->kern_off + 2u);
    if (ver == 0u && kntab > 0u) {
      uint32_t sub = font->kern_off + 4u;
      for (uint16_t i = 0; i < kntab; i++) {
        if (sub + 6u > font->kern_off + font->kern_len) break;
        uint16_t slen = rd_u16(data, len, sub + 2u);
        uint16_t cov = rd_u16(data, len, sub + 4u);
        uint8_t kfmt = (uint8_t)(cov >> 8);
        uint8_t horiz = (uint8_t)(cov & 1u);
        uint8_t cross = (uint8_t)(cov & 4u);
        if (kfmt == 0u && horiz && !cross && slen >= 14u && sub + 14u <= len) {
          font->kern0_off = sub + 14u;
          font->kern0_npairs = rd_u16(data, len, sub + 6u);
          break;
        }
        if (slen == 0u) break;
        sub += slen;
      }
    }
  }

  font->valid = 1;
  return 0;
}

static uint16_t cmap4_lookup(const ln_ttf_font_t *f, uint32_t cp) {
  if (!f->cmap4_off || cp > 0xFFFFu) return 0u;
  const uint8_t *d = f->data;
  uint32_t len = f->len;
  uint32_t sub = f->cmap4_off;
  uint16_t seg_count_x2 = rd_u16(d, len, sub + 6u);
  uint16_t seg_count = seg_count_x2 / 2u;
  if (seg_count == 0u) return 0u;
  uint32_t end_off = sub + 14u;
  uint32_t start_off = end_off + (uint32_t)seg_count * 2u + 2u;
  uint32_t delta_off = start_off + (uint32_t)seg_count * 2u;
  uint32_t ro_off = delta_off + (uint32_t)seg_count * 2u;
  if (ro_off + (uint32_t)seg_count * 2u > len) return 0u;

  for (uint16_t i = 0; i < seg_count; i++) {
    uint16_t ec = rd_u16(d, len, end_off + (uint32_t)i * 2u);
    if (cp <= (uint32_t)ec) {
      uint16_t sc = rd_u16(d, len, start_off + (uint32_t)i * 2u);
      if (cp < (uint32_t)sc) return 0u;
      int16_t id_delta = rd_i16(d, len, delta_off + (uint32_t)i * 2u);
      uint16_t id_ro = rd_u16(d, len, ro_off + (uint32_t)i * 2u);
      if (id_ro == 0u) {
        return (uint16_t)((int32_t)cp + (int32_t)id_delta);
      }
      uint32_t addr = ro_off + (uint32_t)i * 2u + (uint32_t)id_ro + (cp - (uint32_t)sc) * 2u;
      if (addr + 2u > len) return 0u;
      uint16_t g = rd_u16(d, len, addr);
      if (g == 0u) return 0u;
      return (uint16_t)((int32_t)g + (int32_t)id_delta);
    }
  }
  return 0u;
}

static uint16_t cmap12_lookup(const ln_ttf_font_t *f, uint32_t cp) {
  if (!f->cmap12_off) return 0u;
  const uint8_t *d = f->data;
  uint32_t len = f->len;
  uint32_t sub = f->cmap12_off;
  uint32_t ngroups = rd_u32(d, len, sub + 12u);
  uint32_t base = sub + 16u;
  /* Binary search over sequential map groups. */
  uint32_t lo = 0u, hi = ngroups;
  while (lo < hi) {
    uint32_t mid = lo + (hi - lo) / 2u;
    uint32_t rec = base + mid * 12u;
    if (rec + 12u > len) return 0u;
    uint32_t sc = rd_u32(d, len, rec);
    uint32_t ec = rd_u32(d, len, rec + 4u);
    if (cp < sc) hi = mid;
    else if (cp > ec) lo = mid + 1u;
    else {
      uint32_t sg = rd_u32(d, len, rec + 8u);
      uint32_t g = sg + (cp - sc);
      return g < (uint32_t)f->num_glyphs ? (uint16_t)g : 0u;
    }
  }
  return 0u;
}

uint16_t ln_ttf_glyph_index(const ln_ttf_font_t *font, uint32_t cp) {
  if (!font || !font->valid) return 0u;
  uint16_t g = 0u;
  if (font->cmap12_off) g = cmap12_lookup(font, cp);
  if (g == 0u && font->cmap4_off) g = cmap4_lookup(font, cp);
  return g < font->num_glyphs ? g : 0u;
}

static int16_t get_kern_funit(const ln_ttf_font_t *f, uint16_t g_left, uint16_t g_right) {
  if (!f || !f->valid || !f->kern0_off || f->kern0_npairs == 0u) return 0;
  uint32_t key = ((uint32_t)g_left << 16) | (uint32_t)g_right;
  uint32_t lo = 0u, hi = (uint32_t)f->kern0_npairs;
  while (lo < hi) {
    uint32_t mid = lo + (hi - lo) / 2u;
    uint32_t rec = f->kern0_off + mid * 6u;
    if (rec + 6u > f->len) return 0;
    uint32_t k = rd_u32(f->data, f->len, rec);
    if (key < k) hi = mid;
    else if (key > k) lo = mid + 1u;
    else return rd_i16(f->data, f->len, rec + 4u);
  }
  return 0;
}

static void get_hmetrics_funit(const ln_ttf_font_t *f, uint16_t gid,
                               uint16_t *out_adv, int16_t *out_lsb) {
  if (gid < f->num_hmetrics) {
    uint32_t off = f->hmtx_off + (uint32_t)gid * 4u;
    *out_adv = rd_u16(f->data, f->len, off);
    *out_lsb = rd_i16(f->data, f->len, off + 2u);
  } else {
    uint32_t last = f->hmtx_off + (uint32_t)(f->num_hmetrics - 1u) * 4u;
    *out_adv = rd_u16(f->data, f->len, last);
    uint32_t lsb_off = f->hmtx_off + (uint32_t)f->num_hmetrics * 4u +
                       (uint32_t)(gid - f->num_hmetrics) * 2u;
    *out_lsb = rd_i16(f->data, f->len, lsb_off);
  }
}

static int get_glyph_offset(const ln_ttf_font_t *f, uint16_t gid,
                            uint32_t *out_off, uint32_t *out_end) {
  if (gid >= f->num_glyphs) return -1;
  uint32_t o0, o1;
  if (f->loca_fmt == 0) {
    uint32_t l0 = f->loca_off + (uint32_t)gid * 2u;
    if (l0 + 4u > f->len) return -1;
    o0 = (uint32_t)rd_u16(f->data, f->len, l0) * 2u;
    o1 = (uint32_t)rd_u16(f->data, f->len, l0 + 2u) * 2u;
  } else {
    uint32_t l0 = f->loca_off + (uint32_t)gid * 4u;
    if (l0 + 8u > f->len) return -1;
    o0 = rd_u32(f->data, f->len, l0);
    o1 = rd_u32(f->data, f->len, l0 + 4u);
  }
  if (o1 < o0 || o1 > f->glyf_len) return -1;
  *out_off = f->glyf_off + o0;
  *out_end = f->glyf_off + o1;
  return 0;
}

void ln_ttf_get_vmetrics(const ln_ttf_font_t *font, float px_size,
                         int *ascent_px, int *descent_px, int *line_gap_px) {
  if (!font || !font->valid) {
    if (ascent_px) *ascent_px = ln_roundi(px_size * 0.8f);
    if (descent_px) *descent_px = -ln_roundi(px_size * 0.2f);
    if (line_gap_px) *line_gap_px = ln_roundi(px_size * 0.15f);
    return;
  }
  float s = px_size / (float)font->units_per_em;
  if (ascent_px) *ascent_px = ln_ceili((float)font->ascender * s);
  if (descent_px) *descent_px = ln_floori((float)font->descender * s);
  if (line_gap_px) *line_gap_px = ln_roundi((float)font->line_gap * s);
}

static inline float bold_extra_px(float px_size, int bold) {
  if (!bold) return 0.0f;
  float dx = px_size * 0.042f;
  if (dx < 0.70f) dx = 0.70f;
  if (dx > 2.40f) dx = 2.40f;
  return dx;
}

int ln_ttf_has_procedural(uint32_t cp) {
  switch (cp) {
    case 0x2212u: /* minus */
    case 0x2022u: /* bullet */
    case 0x2713u: /* checkmark */
    case 0x2714u: /* heavy checkmark */
    case 0x2715u: /* multiplication X */
    case 0x00D7u: /* times */
    case 0x2039u: /* single left angle quote / back chevron */
    case 0x203Au: /* single right angle quote / forward chevron */
    case 0x25B8u: /* right-pointing small triangle */
    case 0x25BEu: /* down-pointing small triangle */
    case 0x2014u: /* em dash */
    case 0x2013u: /* en dash */
    case 0x2026u: /* ellipsis */
    case 0x00B7u: /* middle dot */
    case 0x003Cu: /* < */
    case 0x003Eu: /* > */
    case 0x002Bu: /* + */
    case 0x002Du: /* - */
      return 1;
    default:
      return 0;
  }
}

static float procedural_advance(uint32_t cp, float px_size, int bold) {
  float b = bold ? bold_extra_px(px_size, 1) * 0.6f : 0.0f;
  switch (cp) {
    case 0x2014u: return px_size * 0.88f + b;
    case 0x2026u: return px_size * 0.78f + b;
    case 0x00B7u: return px_size * 0.34f + b;
    case 0x2039u:
    case 0x203Au: return px_size * 0.44f + b;
    case 0x2713u:
    case 0x2714u: return px_size * 0.72f + b;
    case 0x2715u:
    case 0x00D7u: return px_size * 0.64f + b;
    case 0x2022u: return px_size * 0.48f + b;
    case 0x2212u:
    case 0x2013u:
    case 0x002Bu: return px_size * 0.58f + b;
    case 0x002Du: return px_size * 0.38f + b;
    case 0x25B8u:
    case 0x25BEu: return px_size * 0.60f + b;
    case 0x003Cu:
    case 0x003Eu: return px_size * 0.54f + b;
    default:      return px_size * 0.56f + b;
  }
}

float ln_ttf_measure_char_f(const ln_ttf_font_t *font,
                            const ln_ttf_font_t *fallback,
                            uint32_t cp, uint32_t prev_cp,
                            float px_size, int bold) {
  if (ln_ttf_is_zero_width(cp)) return 0.0f;
  if (cp == '\n' || cp == '\r') return 0.0f;

  /* Prefer crisp procedural checkmark if primary sans font lacks it. */
  const ln_ttf_font_t *use = NULL;
  uint16_t gid = 0u;
  if (font && font->valid) {
    gid = ln_ttf_glyph_index(font, cp);
    if (gid != 0u) use = font;
  }
  if (!use && fallback && fallback->valid && cp != 0x2713u && cp != 0x2714u) {
    gid = ln_ttf_glyph_index(fallback, cp);
    if (gid != 0u) use = fallback;
  }
  if (!use) {
    return procedural_advance(cp, px_size, bold);
  }
  uint16_t adv_fu = 0u;
  int16_t lsb_fu = 0;
  get_hmetrics_funit(use, gid, &adv_fu, &lsb_fu);
  float s = px_size / (float)use->units_per_em;
  float adv = (float)adv_fu * s;
  if (prev_cp != 0u && use == font) {
    uint16_t pg = ln_ttf_glyph_index(use, prev_cp);
    if (pg != 0u) adv += (float)get_kern_funit(use, pg, gid) * s;
  }
  if (bold && cp != ' ') adv += bold_extra_px(px_size, 1) * 0.65f;
  return adv;
}

int ln_ttf_measure_utf8(const ln_ttf_font_t *font,
                        const ln_ttf_font_t *fallback,
                        const char *s, int len,
                        float px_size, int bold) {
  if (!s) return 0;
  int byte_len = len;
  if (byte_len < 0) {
    byte_len = 0;
    while (s[byte_len] != '\0') byte_len++;
  }
  const char *p = s;
  const char *end = s + byte_len;
  float total = 0.0f;
  uint32_t prev = 0u;
  while (p < end) {
    uint32_t cp = ln_utf8_next(&p, end);
    if (cp == 0u || ln_ttf_is_zero_width(cp)) continue;
    total += ln_ttf_measure_char_f(font, fallback, cp, prev, px_size, bold);
    prev = cp;
  }
  return ln_ceili(total);
}

/* ---------- Outline extraction & quadratic Bezier flattening ---------- */

typedef struct {
  float a, b, c, d, e, f;
} ln_mat2d_t;

static void push_edge(ln_ttf_scratch_t *sc, float x0, float y0, float x1, float y1) {
  if (sc->edge_count >= LN_TTF_MAX_EDGES) return;
  if (y0 == y1) return; /* horizontal edges never cross scanlines */
  ln_ttf_edge_t *e = &sc->edges[sc->edge_count++];
  if (y0 < y1) {
    e->x0 = x0; e->y0 = y0;
    e->x1 = x1; e->y1 = y1;
    e->dir = 1;
  } else {
    e->x0 = x1; e->y0 = y1;
    e->x1 = x0; e->y1 = y0;
    e->dir = -1;
  }
}

static void flatten_quad(ln_ttf_scratch_t *sc,
                         float x0, float y0,
                         float cx, float cy,
                         float x1, float y1,
                         int depth) {
  float mx = 0.5f * (x0 + x1);
  float my = 0.5f * (y0 + y1);
  float dx = cx - mx;
  float dy = cy - my;
  /* Flatness tolerance ~0.35 px in screen space. */
  if (depth >= 5 || (dx * dx + dy * dy) <= 0.12f) {
    push_edge(sc, x0, y0, x1, y1);
    return;
  }
  float x01 = 0.5f * (x0 + cx), y01 = 0.5f * (y0 + cy);
  float x12 = 0.5f * (cx + x1), y12 = 0.5f * (cy + y1);
  float x012 = 0.5f * (x01 + x12), y012 = 0.5f * (y01 + y12);
  flatten_quad(sc, x0, y0, x01, y01, x012, y012, depth + 1);
  flatten_quad(sc, x012, y012, x12, y12, x1, y1, depth + 1);
}

static int decode_glyph_edges(const ln_ttf_font_t *f, ln_ttf_scratch_t *sc,
                              uint16_t gid, float scale, ln_mat2d_t m, int depth) {
  if (depth > LN_TTF_MAX_COMP_DEPTH) return 0;
  uint32_t goff = 0u, gend = 0u;
  if (get_glyph_offset(f, gid, &goff, &gend) != 0) return -1;
  if (goff == gend) return 0; /* empty glyph (e.g. space) */
  if (goff + 10u > gend) return -1;

  const uint8_t *d = f->data;
  uint32_t len = f->len;
  int16_t n_contours = rd_i16(d, len, goff);
  uint32_t pos = goff + 10u;

  if (n_contours > 0) {
    if (n_contours > LN_TTF_MAX_CONTOURS) n_contours = LN_TTF_MAX_CONTOURS;
    if (pos + (uint32_t)n_contours * 2u + 2u > gend) return -1;
    uint16_t n_pts = 0u;
    for (int i = 0; i < n_contours; i++) {
      uint16_t ep = rd_u16(d, len, pos);
      pos += 2u;
      sc->end_pts[i] = ep;
      if (ep + 1u > n_pts) n_pts = (uint16_t)(ep + 1u);
    }
    if (n_pts == 0u || n_pts > LN_TTF_MAX_POINTS) return -1;

    uint16_t ins_len = rd_u16(d, len, pos);
    pos += 2u + (uint32_t)ins_len;
    if (pos > gend) return -1;

    /* Flags (RLE decoded) */
    uint16_t fi = 0u;
    while (fi < n_pts) {
      if (pos >= gend) return -1;
      uint8_t fl = d[pos++];
      sc->on[fi++] = fl;
      if (fl & 0x08u) {
        if (pos >= gend) return -1;
        uint8_t rep = d[pos++];
        while (rep-- > 0u && fi < n_pts) sc->on[fi++] = fl;
      }
    }

    /* X deltas */
    int32_t cx = 0;
    for (uint16_t i = 0; i < n_pts; i++) {
      uint8_t fl = sc->on[i];
      if (fl & 0x02u) {
        if (pos >= gend) return -1;
        int32_t dx = (int32_t)d[pos++];
        cx += (fl & 0x10u) ? dx : -dx;
      } else if (!(fl & 0x10u)) {
        if (pos + 2u > gend) return -1;
        cx += (int32_t)rd_i16(d, len, pos);
        pos += 2u;
      }
      sc->px[i] = (float)cx;
    }

    /* Y deltas */
    int32_t cy = 0;
    for (uint16_t i = 0; i < n_pts; i++) {
      uint8_t fl = sc->on[i];
      if (fl & 0x04u) {
        if (pos >= gend) return -1;
        int32_t dy = (int32_t)d[pos++];
        cy += (fl & 0x20u) ? dy : -dy;
      } else if (!(fl & 0x20u)) {
        if (pos + 2u > gend) return -1;
        cy += (int32_t)rd_i16(d, len, pos);
        pos += 2u;
      }
      float fx = sc->px[i];
      float fy = (float)cy;
      /* Apply component transform, then scale into screen coords (Y down). */
      float tx = m.a * fx + m.c * fy + m.e;
      float ty = m.b * fx + m.d * fy + m.f;
      sc->px[i] = tx * scale;
      sc->py[i] = -ty * scale;
      sc->on[i] = (uint8_t)(fl & 0x01u);
    }

    /* Convert each contour into flattened edges. */
    uint16_t start = 0u;
    for (int ci = 0; ci < n_contours; ci++) {
      uint16_t end = sc->end_pts[ci];
      if (end >= n_pts || end < start) break;
      uint16_t count = (uint16_t)(end - start + 1u);
      if (count < 2u) { start = (uint16_t)(end + 1u); continue; }

      /* Determine contour starting on-curve point. */
      float sx, sy;
      uint16_t p_idx;
      if (sc->on[start]) {
        sx = sc->px[start];
        sy = sc->py[start];
        p_idx = 1u;
      } else if (sc->on[end]) {
        sx = sc->px[end];
        sy = sc->py[end];
        p_idx = 0u;
      } else {
        sx = 0.5f * (sc->px[start] + sc->px[end]);
        sy = 0.5f * (sc->py[start] + sc->py[end]);
        p_idx = 0u;
      }

      float cur_x = sx, cur_y = sy;
      int have_ctrl = 0;
      float ctrl_x = 0.0f, ctrl_y = 0.0f;

      for (uint16_t k = 0; k < count; k++) {
        uint16_t idx = (uint16_t)(start + ((p_idx + k) % count));
        float x = sc->px[idx];
        float y = sc->py[idx];
        if (sc->on[idx]) {
          if (have_ctrl) {
            flatten_quad(sc, cur_x, cur_y, ctrl_x, ctrl_y, x, y, 0);
            have_ctrl = 0;
          } else {
            push_edge(sc, cur_x, cur_y, x, y);
          }
          cur_x = x; cur_y = y;
        } else {
          if (have_ctrl) {
            float mx = 0.5f * (ctrl_x + x);
            float my = 0.5f * (ctrl_y + y);
            flatten_quad(sc, cur_x, cur_y, ctrl_x, ctrl_y, mx, my, 0);
            cur_x = mx; cur_y = my;
          }
          ctrl_x = x; ctrl_y = y;
          have_ctrl = 1;
        }
      }
      if (have_ctrl) {
        flatten_quad(sc, cur_x, cur_y, ctrl_x, ctrl_y, sx, sy, 0);
      } else if (cur_x != sx || cur_y != sy) {
        push_edge(sc, cur_x, cur_y, sx, sy);
      }

      start = (uint16_t)(end + 1u);
    }
    return 0;
  }

  /* Compound glyph */
  if (n_contours < 0) {
    uint16_t flags;
    do {
      if (pos + 4u > gend) return -1;
      flags = rd_u16(d, len, pos);
      uint16_t sub_gid = rd_u16(d, len, pos + 2u);
      pos += 4u;

      int32_t arg1 = 0, arg2 = 0;
      if (flags & 0x0001u) { /* ARG_1_AND_2_ARE_WORDS */
        if (pos + 4u > gend) return -1;
        arg1 = rd_i16(d, len, pos);
        arg2 = rd_i16(d, len, pos + 2u);
        pos += 4u;
      } else {
        if (pos + 2u > gend) return -1;
        arg1 = (int8_t)d[pos];
        arg2 = (int8_t)d[pos + 1u];
        pos += 2u;
      }

      ln_mat2d_t cm = { 1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f };
      if (flags & 0x0002u) { /* ARGS_ARE_XY_VALUES */
        cm.e = (float)arg1;
        cm.f = (float)arg2;
      }
      if (flags & 0x0008u) { /* WE_HAVE_A_SCALE */
        if (pos + 2u > gend) return -1;
        float s = rd_f2dot14(d, len, pos);
        pos += 2u;
        cm.a = s; cm.d = s;
      } else if (flags & 0x0040u) { /* WE_HAVE_AN_X_AND_Y_SCALE */
        if (pos + 4u > gend) return -1;
        cm.a = rd_f2dot14(d, len, pos);
        cm.d = rd_f2dot14(d, len, pos + 2u);
        pos += 4u;
      } else if (flags & 0x0080u) { /* WE_HAVE_A_TWO_BY_TWO */
        if (pos + 8u > gend) return -1;
        cm.a = rd_f2dot14(d, len, pos);
        cm.b = rd_f2dot14(d, len, pos + 2u);
        cm.c = rd_f2dot14(d, len, pos + 4u);
        cm.d = rd_f2dot14(d, len, pos + 6u);
        pos += 8u;
      }

      /* Compose: M_total = m * cm (apply cm first, then outer m). */
      ln_mat2d_t comp;
      comp.a = m.a * cm.a + m.c * cm.b;
      comp.b = m.b * cm.a + m.d * cm.b;
      comp.c = m.a * cm.c + m.c * cm.d;
      comp.d = m.b * cm.c + m.d * cm.d;
      comp.e = m.a * cm.e + m.c * cm.f + m.e;
      comp.f = m.b * cm.e + m.d * cm.f + m.f;

      /* Note: recursive calls overwrite sc->px/py/on/end_pts, which is safe
       * because compound glyphs only append to sc->edges. */
      (void)decode_glyph_edges(f, sc, sub_gid, scale, comp, depth + 1);
    } while (flags & 0x0020u); /* MORE_COMPONENTS */
    return 0;
  }

  return 0;
}

/* ---------- 4x vertical sub-row exact-horizontal scanline rasterizer ---------- */

static int rasterize_edges(ln_ttf_scratch_t *sc, int bold, float bold_dx,
                           uint8_t *out_cov, int buf_w, int buf_h,
                           int *out_xoff, int *out_yoff,
                           int *out_gw, int *out_gh) {
  if (sc->edge_count <= 0) {
    *out_xoff = 0; *out_yoff = 0; *out_gw = 0; *out_gh = 0;
    return 0;
  }

  float min_x = sc->edges[0].x0, max_x = sc->edges[0].x0;
  float min_y = sc->edges[0].y0, max_y = sc->edges[0].y1;
  for (int i = 0; i < sc->edge_count; i++) {
    const ln_ttf_edge_t *e = &sc->edges[i];
    if (e->x0 < min_x) min_x = e->x0;
    if (e->x1 < min_x) min_x = e->x1;
    if (e->x0 > max_x) max_x = e->x0;
    if (e->x1 > max_x) max_x = e->x1;
    if (e->y0 < min_y) min_y = e->y0;
    if (e->y1 > max_y) max_y = e->y1;
  }

  if (bold) max_x += bold_dx;

  int ox = ln_floori(min_x);
  int oy = ln_floori(min_y);
  int gw = ln_ceili(max_x) - ox + 1;
  int gh = ln_ceili(max_y) - oy + 1;
  if (gw < 1) gw = 1;
  if (gh < 1) gh = 1;
  if (gw > buf_w) gw = buf_w;
  if (gh > buf_h) gh = buf_h;
  if (gw > LN_TTF_MAX_COV_DIM) gw = LN_TTF_MAX_COV_DIM;
  if (gh > LN_TTF_MAX_COV_DIM) gh = LN_TTF_MAX_COV_DIM;

  const int SUB_Y = 4;
  const float inv_sub = 1.0f / (float)SUB_Y;

  for (int py = 0; py < gh; py++) {
    float row_y0 = (float)(oy + py);
    float row_y1 = row_y0 + 1.0f;
    for (int px = 0; px < gw; px++) sc->row_cov[px] = 0.0f;

    for (int s = 0; s < SUB_Y; s++) {
      float sy = row_y0 + ((float)s + 0.5f) * inv_sub;
      int nhits = 0;
      for (int i = 0; i < sc->edge_count; i++) {
        const ln_ttf_edge_t *e = &sc->edges[i];
        if (e->y1 <= row_y0 || e->y0 >= row_y1) continue;
        if (e->y0 <= sy && e->y1 > sy) {
          if (nhits < LN_TTF_MAX_HITS) {
            float t = (sy - e->y0) / (e->y1 - e->y0);
            sc->hits[nhits].x = e->x0 + t * (e->x1 - e->x0);
            sc->hits[nhits].dir = e->dir;
            nhits++;
          }
        }
      }
      if (nhits < 2) continue;

      /* Insertion sort hits by x (usually 2..16 items). */
      for (int i = 1; i < nhits; i++) {
        float kx = sc->hits[i].x;
        int8_t kd = sc->hits[i].dir;
        int j = i - 1;
        while (j >= 0 && sc->hits[j].x > kx) {
          sc->hits[j + 1] = sc->hits[j];
          j--;
        }
        sc->hits[j + 1].x = kx;
        sc->hits[j + 1].dir = kd;
      }

      /* Non-zero winding rule sweep with exact horizontal pixel overlap. */
      int wind = 0;
      float span_x0 = 0.0f;
      for (int i = 0; i < nhits; i++) {
        int prev_wind = wind;
        wind += sc->hits[i].dir;
        if (prev_wind == 0 && wind != 0) {
          span_x0 = sc->hits[i].x;
        } else if (prev_wind != 0 && wind == 0) {
          float span_x1 = sc->hits[i].x;
          float rx0 = span_x0 - (float)ox;
          float rx1 = span_x1 - (float)ox;
          if (rx1 <= 0.0f || rx0 >= (float)gw) continue;
          if (rx0 < 0.0f) rx0 = 0.0f;
          if (rx1 > (float)gw) rx1 = (float)gw;
          int ix0 = (int)rx0;
          int ix1 = (int)rx1;
          if (ix0 == ix1) {
            if (ix0 < gw) sc->row_cov[ix0] += (rx1 - rx0) * inv_sub;
          } else {
            if (ix0 < gw) sc->row_cov[ix0] += ((float)(ix0 + 1) - rx0) * inv_sub;
            for (int px = ix0 + 1; px < ix1 && px < gw; px++) {
              sc->row_cov[px] += inv_sub;
            }
            if (ix1 < gw) sc->row_cov[ix1] += (rx1 - (float)ix1) * inv_sub;
          }
        }
      }
    }

    uint8_t *dst = out_cov + py * buf_w;
    if (!bold) {
      for (int px = 0; px < gw; px++) {
        float c = ln_clamp01(sc->row_cov[px]);
        dst[px] = (uint8_t)(c * 255.0f + 0.5f);
      }
    } else {
      /* Crisp synthetic bold: union original coverage with horizontally shifted copy. */
      for (int px = 0; px < gw; px++) {
        float c = ln_clamp01(sc->row_cov[px]);
        float sx = (float)px - bold_dx;
        if (sx >= 0.0f) {
          int i0 = (int)sx;
          float fr = sx - (float)i0;
          float a0 = (i0 >= 0 && i0 < gw) ? ln_clamp01(sc->row_cov[i0]) : 0.0f;
          float a1 = (i0 + 1 >= 0 && i0 + 1 < gw) ? ln_clamp01(sc->row_cov[i0 + 1]) : 0.0f;
          float cs = a0 + (a1 - a0) * fr;
          if (cs > c) c = cs;
        }
        /* Subtle boost keeps thin diagonal stems sharp at mobile sizes. */
        float c_out = c < 1.0f ? (c * 1.06f) : 1.0f;
        if (c_out > 1.0f) c_out = 1.0f;
        dst[px] = (uint8_t)(c_out * 255.0f + 0.5f);
      }
    }
  }

  *out_xoff = ox;
  *out_yoff = oy;
  *out_gw = gw;
  *out_gh = gh;
  return 0;
}

/* ---------- Procedural SDF vector glyph fallbacks ---------- */

static float dist_seg(float px, float py, float ax, float ay, float bx, float by) {
  float abx = bx - ax, aby = by - ay;
  float apx = px - ax, apy = py - ay;
  float denom = abx * abx + aby * aby;
  float t = denom > 1e-6f ? (apx * abx + apy * aby) / denom : 0.0f;
  t = ln_clamp01(t);
  float dx = px - (ax + t * abx);
  float dy = py - (ay + t * aby);
  /* Newton-Raphson sqrt for freestanding C99 */
  float d2 = dx * dx + dy * dy;
  if (d2 <= 1e-9f) return 0.0f;
  float g = d2 > 1.0f ? d2 * 0.5f : 0.5f;
  for (int i = 0; i < 6; i++) g = 0.5f * (g + d2 / g);
  return g;
}

static float ln_sqrtf(float x) {
  if (x <= 0.0f) return 0.0f;
  float g = x > 1.0f ? x * 0.5f : 0.5f;
  for (int i = 0; i < 7; i++) g = 0.5f * (g + x / g);
  return g;
}

static float sdf_triangle(float px, float py,
                          float x0, float y0, float x1, float y1, float x2, float y2) {
  float d0 = dist_seg(px, py, x0, y0, x1, y1);
  float d1 = dist_seg(px, py, x1, y1, x2, y2);
  float d2 = dist_seg(px, py, x2, y2, x0, y0);
  float d = ln_minf(d0, ln_minf(d1, d2));
  float c0 = (x1 - x0) * (py - y0) - (y1 - y0) * (px - x0);
  float c1 = (x2 - x1) * (py - y1) - (y2 - y1) * (px - x1);
  float c2 = (x0 - x2) * (py - y2) - (y0 - y2) * (px - x2);
  int inside = ((c0 >= 0.0f && c1 >= 0.0f && c2 >= 0.0f) ||
                (c0 <= 0.0f && c1 <= 0.0f && c2 <= 0.0f));
  return inside ? -d : d;
}

static int rasterize_procedural(uint32_t cp, float px_size, int bold,
                                uint8_t *out_cov, int buf_w, int buf_h,
                                int *out_xoff, int *out_yoff,
                                int *out_gw, int *out_gh, float *out_adv) {
  float adv = procedural_advance(cp, px_size, bold);
  int gw = ln_ceili(adv) + 2;
  int gh = ln_ceili(px_size * 0.96f) + 2;
  if (gw < 4) gw = 4;
  if (gh < 4) gh = 4;
  if (gw > buf_w) gw = buf_w;
  if (gh > buf_h) gh = buf_h;

  int ox = -1;
  int oy = -ln_ceili(px_size * 0.78f);
  float stroke = px_size * (bold ? 0.095f : 0.072f);
  if (stroke < 1.15f) stroke = 1.15f;
  float hr = stroke * 0.5f;

  float w = (float)(gw - 2);
  float cy_mid = (float)(-oy) - px_size * 0.30f; /* optical middle */
  float cx_mid = (float)(-ox) + adv * 0.5f;
  float cap_top = (float)(-oy) - px_size * 0.68f;
  float base_y = (float)(-oy);

  for (int y = 0; y < gh; y++) {
    uint8_t *dst = out_cov + y * buf_w;
    float py = (float)y + 0.5f;
    for (int x = 0; x < gw; x++) {
      float px = (float)x + 0.5f;
      float sd = 999.0f;
      switch (cp) {
        case 0x2212u: /* minus */
        case 0x2013u: /* en dash */
          sd = dist_seg(px, py, cx_mid - w * 0.34f, cy_mid, cx_mid + w * 0.34f, cy_mid) - hr;
          break;
        case 0x2014u: /* em dash */
          sd = dist_seg(px, py, cx_mid - w * 0.42f, cy_mid, cx_mid + w * 0.42f, cy_mid) - hr;
          break;
        case 0x002Du: /* hyphen */
          sd = dist_seg(px, py, cx_mid - w * 0.28f, cy_mid, cx_mid + w * 0.28f, cy_mid) - hr;
          break;
        case 0x002Bu: { /* plus */
          float s1 = dist_seg(px, py, cx_mid - w * 0.34f, cy_mid, cx_mid + w * 0.34f, cy_mid) - hr;
          float s2 = dist_seg(px, py, cx_mid, cy_mid - w * 0.34f, cx_mid, cy_mid + w * 0.34f) - hr;
          sd = ln_minf(s1, s2);
          break;
        }
        case 0x2022u: { /* bullet */
          float r = px_size * (bold ? 0.165f : 0.145f);
          if (r < 2.2f) r = 2.2f;
          sd = ln_sqrtf((px - cx_mid) * (px - cx_mid) + (py - cy_mid) * (py - cy_mid)) - r;
          break;
        }
        case 0x00B7u: { /* middle dot */
          float r = px_size * (bold ? 0.085f : 0.072f);
          if (r < 1.3f) r = 1.3f;
          sd = ln_sqrtf((px - cx_mid) * (px - cx_mid) + (py - cy_mid) * (py - cy_mid)) - r;
          break;
        }
        case 0x2026u: { /* ellipsis */
          float r = px_size * 0.062f;
          if (r < 1.1f) r = 1.1f;
          float dy = py - (base_y - r - 0.5f);
          float d0 = ln_sqrtf((px - (cx_mid - px_size * 0.24f)) * (px - (cx_mid - px_size * 0.24f)) + dy * dy) - r;
          float d1 = ln_sqrtf((px - cx_mid) * (px - cx_mid) + dy * dy) - r;
          float d2 = ln_sqrtf((px - (cx_mid + px_size * 0.24f)) * (px - (cx_mid + px_size * 0.24f)) + dy * dy) - r;
          sd = ln_minf(d0, ln_minf(d1, d2));
          break;
        }
        case 0x2713u: /* checkmark */
        case 0x2714u: {
          float s1 = dist_seg(px, py,
                              cx_mid - px_size * 0.26f, cy_mid + px_size * 0.02f,
                              cx_mid - px_size * 0.07f, cy_mid + px_size * 0.23f) - hr * 1.15f;
          float s2 = dist_seg(px, py,
                              cx_mid - px_size * 0.07f, cy_mid + px_size * 0.23f,
                              cx_mid + px_size * 0.27f, cy_mid - px_size * 0.21f) - hr * 1.15f;
          sd = ln_minf(s1, s2);
          break;
        }
        case 0x2715u: /* X */
        case 0x00D7u: {
          float e = px_size * 0.21f;
          float s1 = dist_seg(px, py, cx_mid - e, cy_mid - e, cx_mid + e, cy_mid + e) - hr;
          float s2 = dist_seg(px, py, cx_mid - e, cy_mid + e, cx_mid + e, cy_mid - e) - hr;
          sd = ln_minf(s1, s2);
          break;
        }
        case 0x2039u: /* left chevron */
        case 0x003Cu: { /* < */
          float hx = px_size * (cp == 0x2039u ? 0.13f : 0.18f);
          float hy = px_size * (cp == 0x2039u ? 0.23f : 0.25f);
          float s1 = dist_seg(px, py, cx_mid + hx, cy_mid - hy, cx_mid - hx, cy_mid) - hr;
          float s2 = dist_seg(px, py, cx_mid - hx, cy_mid, cx_mid + hx, cy_mid + hy) - hr;
          sd = ln_minf(s1, s2);
          break;
        }
        case 0x203Au: /* right chevron */
        case 0x003Eu: { /* > */
          float hx = px_size * (cp == 0x203Au ? 0.13f : 0.18f);
          float hy = px_size * (cp == 0x203Au ? 0.23f : 0.25f);
          float s1 = dist_seg(px, py, cx_mid - hx, cy_mid - hy, cx_mid + hx, cy_mid) - hr;
          float s2 = dist_seg(px, py, cx_mid + hx, cy_mid, cx_mid - hx, cy_mid + hy) - hr;
          sd = ln_minf(s1, s2);
          break;
        }
        case 0x25B8u: { /* right triangle */
          float r = px_size * 0.20f;
          sd = sdf_triangle(px, py, cx_mid - r * 0.65f, cy_mid - r,
                            cx_mid + r * 0.85f, cy_mid,
                            cx_mid - r * 0.65f, cy_mid + r);
          break;
        }
        case 0x25BEu: { /* down triangle */
          float r = px_size * 0.20f;
          sd = sdf_triangle(px, py, cx_mid - r, cy_mid - r * 0.55f,
                            cx_mid + r, cy_mid - r * 0.55f,
                            cx_mid, cy_mid + r * 0.85f);
          break;
        }
        default: { /* missing-glyph hollow box */
          float hw = px_size * 0.20f;
          float x0 = cx_mid - hw, x1 = cx_mid + hw;
          float y0 = cap_top + px_size * 0.06f, y1 = base_y - px_size * 0.06f;
          float d0 = dist_seg(px, py, x0, y0, x1, y0);
          float d1 = dist_seg(px, py, x1, y0, x1, y1);
          float d2 = dist_seg(px, py, x1, y1, x0, y1);
          float d3 = dist_seg(px, py, x0, y1, x0, y0);
          sd = ln_minf(ln_minf(d0, d1), ln_minf(d2, d3)) - hr * 0.8f;
          break;
        }
      }
      float cov = ln_clamp01(0.5f - sd);
      dst[x] = (uint8_t)(cov * 255.0f + 0.5f);
    }
  }

  *out_xoff = ox;
  *out_yoff = oy;
  *out_gw = gw;
  *out_gh = gh;
  if (out_adv) *out_adv = adv;
  return 0;
}

/* ---------- Public rasterize entry point ---------- */

int ln_ttf_rasterize_glyph(const ln_ttf_font_t *font,
                           const ln_ttf_font_t *fallback,
                           ln_ttf_scratch_t *scratch,
                           uint32_t cp, float px_size, int bold,
                           uint8_t *out_cov, int buf_w, int buf_h,
                           int *out_xoff, int *out_yoff,
                           int *out_gw, int *out_gh,
                           float *out_adv) {
  if (!scratch || !out_cov || buf_w <= 0 || buf_h <= 0 ||
      !out_xoff || !out_yoff || !out_gw || !out_gh) {
    return -1;
  }
  *out_xoff = 0; *out_yoff = 0; *out_gw = 0; *out_gh = 0;
  if (out_adv) *out_adv = 0.0f;

  if (ln_ttf_is_zero_width(cp) || cp == '\n' || cp == '\r') {
    return 0;
  }

  if (cp == ' ') {
    if (out_adv) *out_adv = ln_ttf_measure_char_f(font, fallback, cp, 0u, px_size, bold);
    return 0;
  }

  const ln_ttf_font_t *use = NULL;
  uint16_t gid = 0u;
  if (font && font->valid) {
    gid = ln_ttf_glyph_index(font, cp);
    if (gid != 0u) use = font;
  }
  /* Use procedural checkmark for crisp modern rendering when primary sans lacks it. */
  if (!use && fallback && fallback->valid && cp != 0x2713u && cp != 0x2714u) {
    gid = ln_ttf_glyph_index(fallback, cp);
    if (gid != 0u) use = fallback;
  }
  if (!use) {
    return rasterize_procedural(cp, px_size, bold, out_cov, buf_w, buf_h,
                                out_xoff, out_yoff, out_gw, out_gh, out_adv);
  }

  uint16_t adv_fu = 0u;
  int16_t lsb_fu = 0;
  get_hmetrics_funit(use, gid, &adv_fu, &lsb_fu);
  float scale = px_size / (float)use->units_per_em;
  float bdx = bold_extra_px(px_size, bold);
  if (out_adv) {
    *out_adv = (float)adv_fu * scale + (bold ? bdx * 0.65f : 0.0f);
  }

  scratch->edge_count = 0;
  ln_mat2d_t id = { 1.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f };
  if (decode_glyph_edges(use, scratch, gid, scale, id, 0) != 0) {
    if (ln_ttf_has_procedural(cp)) {
      return rasterize_procedural(cp, px_size, bold, out_cov, buf_w, buf_h,
                                  out_xoff, out_yoff, out_gw, out_gh, out_adv);
    }
    return -1;
  }
  if (scratch->edge_count == 0) {
    return 0;
  }
  return rasterize_edges(scratch, bold, bdx, out_cov, buf_w, buf_h,
                         out_xoff, out_yoff, out_gw, out_gh);
}
