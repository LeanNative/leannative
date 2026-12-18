/* Freestanding C99 LeanNative Wire (Html Msg) layout, rasterizer, hit-test & audit engine.
 * Zero libc malloc/stdio/stdlib/math.
 */

#include "ln_fb_core.h"
#include "ln_fonts_data.h"

/* ---------- Freestanding utility helpers ---------- */

static inline int ln_mini(int a, int b) { return a < b ? a : b; }
static inline int ln_maxi(int a, int b) { return a > b ? a : b; }
static inline int ln_clampi(int v, int lo, int hi) { return v < lo ? lo : (v > hi ? hi : v); }
static inline float ln_minf(float a, float b) { return a < b ? a : b; }
static inline float ln_maxf(float a, float b) { return a > b ? a : b; }
static inline float ln_clampf(float v, float lo, float hi) { return v < lo ? lo : (v > hi ? hi : v); }
static inline float ln_absf(float x) { return x < 0.0f ? -x : x; }
static inline int ln_iabs(int x) { return x < 0 ? -x : x; }

static inline int ln_roundi(float x) {
  return x >= 0.0f ? (int)(x + 0.5f) : (int)(x - 0.5f);
}

static float ln_sqrtf(float x) {
  if (x <= 0.0f) return 0.0f;
  float g = x > 1.0f ? x * 0.5f : 0.5f;
  for (int i = 0; i < 8; i++) g = 0.5f * (g + x / g);
  return g;
}

static void ln_zero(void *p, size_t n) {
  uint8_t *b = (uint8_t *)p;
  while (n > 0u && (((uintptr_t)b & 7u) != 0u)) {
    *b++ = 0u;
    n--;
  }
  if (n >= 8u) {
    uint64_t *w = (uint64_t *)b;
    size_t q = n >> 3;
    for (size_t i = 0; i < q; i++) w[i] = 0ULL;
    b += q << 3;
    n &= 7u;
  }
  for (size_t i = 0; i < n; i++) b[i] = 0u;
}

static inline uint32_t ln_float_bits(float f) {
  union { float f; uint32_t u; } v;
  v.f = f;
  return v.u;
}

static int ln_strlen(const char *s) {
  if (!s) return 0;
  int n = 0;
  while (s[n] != '\0') n++;
  return n;
}

static int ln_streq(const char *a, const char *b) {
  if (!a || !b) return 0;
  while (*a && *b) {
    if (*a != *b) return 0;
    a++; b++;
  }
  return *a == *b;
}

static int ln_streq_n(const char *a, int alen, const char *b) {
  if (!a || !b) return 0;
  int i = 0;
  while (i < alen && b[i] != '\0') {
    if (a[i] != b[i]) return 0;
    i++;
  }
  return i == alen && b[i] == '\0';
}

static int ln_starts_with(const char *s, const char *prefix) {
  if (!s || !prefix) return 0;
  while (*prefix) {
    if (*s++ != *prefix++) return 0;
  }
  return 1;
}

static void ln_copy_str(char *dst, int cap, const char *src) {
  if (!dst || cap <= 0) return;
  if (!src) { dst[0] = '\0'; return; }
  int i = 0;
  while (i < cap - 1 && src[i] != '\0') {
    dst[i] = src[i];
    i++;
  }
  dst[i] = '\0';
}

static void ln_append_str(char *dst, int cap, const char *src) {
  int len = ln_strlen(dst);
  if (len >= cap - 1) return;
  ln_copy_str(dst + len, cap - len, src);
}

static void ln_append_int(char *dst, int cap, int v) {
  char tmp[16];
  int pos = 0;
  unsigned int uv;
  if (v < 0) {
    ln_append_str(dst, cap, "-");
    uv = (unsigned int)(-(v + 1)) + 1u;
  } else {
    uv = (unsigned int)v;
  }
  if (uv == 0u) tmp[pos++] = '0';
  while (uv > 0u && pos < 15) {
    tmp[pos++] = (char)('0' + (uv % 10u));
    uv /= 10u;
  }
  char rev[16];
  for (int i = 0; i < pos; i++) rev[i] = tmp[pos - 1 - i];
  rev[pos] = '\0';
  ln_append_str(dst, cap, rev);
}

static int ln_str_contains(const char *hay, const char *needle) {
  if (!hay || !needle || !needle[0]) return 0;
  int nlen = ln_strlen(needle);
  for (int i = 0; hay[i] != '\0'; i++) {
    int j = 0;
    while (j < nlen && hay[i + j] == needle[j]) j++;
    if (j == nlen) return 1;
  }
  return 0;
}

static void ln_fmt_handle(char *dst, int cap, uint32_t id) {
  dst[0] = 'n';
  dst[1] = '\0';
  ln_append_int(dst, cap, (int)id);
}

/* ---------- Exact sRGB -> linear luminance LUT (WCAG 2.1) ---------- */

static const float ln_srgb_lut[256] = {
  0.000000f,0.000304f,0.000607f,0.000911f,0.001214f,0.001518f,0.001821f,0.002125f,
  0.002428f,0.002732f,0.003035f,0.003347f,0.003677f,0.004025f,0.004391f,0.004777f,
  0.005182f,0.005605f,0.006049f,0.006512f,0.006995f,0.007499f,0.008023f,0.008568f,
  0.009134f,0.009721f,0.010330f,0.010960f,0.011612f,0.012286f,0.012983f,0.013702f,
  0.014444f,0.015209f,0.015996f,0.016807f,0.017642f,0.018500f,0.019382f,0.020289f,
  0.021219f,0.022174f,0.023153f,0.024158f,0.025187f,0.026241f,0.027321f,0.028426f,
  0.029557f,0.030713f,0.031896f,0.033105f,0.034340f,0.035601f,0.036889f,0.038204f,
  0.039546f,0.040915f,0.042311f,0.043735f,0.045186f,0.046665f,0.048172f,0.049707f,
  0.051269f,0.052861f,0.054480f,0.056128f,0.057805f,0.059511f,0.061246f,0.063010f,
  0.064803f,0.066626f,0.068478f,0.070360f,0.072272f,0.074214f,0.076185f,0.078187f,
  0.080220f,0.082283f,0.084376f,0.086500f,0.088656f,0.090842f,0.093059f,0.095307f,
  0.097587f,0.099899f,0.102242f,0.104616f,0.107023f,0.109462f,0.111932f,0.114435f,
  0.116971f,0.119538f,0.122139f,0.124772f,0.127438f,0.130136f,0.132868f,0.135633f,
  0.138432f,0.141263f,0.144128f,0.147027f,0.149960f,0.152926f,0.155926f,0.158961f,
  0.162029f,0.165132f,0.168269f,0.171441f,0.174647f,0.177888f,0.181164f,0.184475f,
  0.187821f,0.191202f,0.194618f,0.198069f,0.201556f,0.205079f,0.208637f,0.212231f,
  0.215861f,0.219526f,0.223228f,0.226966f,0.230740f,0.234551f,0.238398f,0.242281f,
  0.246201f,0.250158f,0.254152f,0.258183f,0.262251f,0.266356f,0.270498f,0.274677f,
  0.278894f,0.283149f,0.287441f,0.291771f,0.296138f,0.300544f,0.304987f,0.309469f,
  0.313989f,0.318547f,0.323143f,0.327778f,0.332452f,0.337164f,0.341914f,0.346704f,
  0.351533f,0.356400f,0.361307f,0.366253f,0.371238f,0.376262f,0.381326f,0.386429f,
  0.391572f,0.396755f,0.401978f,0.407240f,0.412543f,0.417885f,0.423268f,0.428691f,
  0.434154f,0.439657f,0.445201f,0.450786f,0.456411f,0.462077f,0.467784f,0.473531f,
  0.479320f,0.485150f,0.491021f,0.496933f,0.502886f,0.508881f,0.514918f,0.520996f,
  0.527115f,0.533276f,0.539479f,0.545724f,0.552011f,0.558340f,0.564712f,0.571125f,
  0.577580f,0.584078f,0.590619f,0.597202f,0.603827f,0.610496f,0.617207f,0.623960f,
  0.630757f,0.637597f,0.644480f,0.651406f,0.658375f,0.665387f,0.672443f,0.679542f,
  0.686685f,0.693872f,0.701102f,0.708376f,0.715693f,0.723055f,0.730461f,0.737910f,
  0.745404f,0.752942f,0.760525f,0.768151f,0.775822f,0.783538f,0.791298f,0.799103f,
  0.806952f,0.814847f,0.822786f,0.830770f,0.838799f,0.846873f,0.854993f,0.863157f,
  0.871367f,0.879622f,0.887923f,0.896269f,0.904661f,0.913099f,0.921582f,0.930111f,
  0.938686f,0.947307f,0.955973f,0.964686f,0.973445f,0.982251f,0.991102f,1.000000f
};

static float rel_lum(uint32_t argb) {
  uint8_t r = (uint8_t)((argb >> 16) & 0xFFu);
  uint8_t g = (uint8_t)((argb >> 8) & 0xFFu);
  uint8_t b = (uint8_t)(argb & 0xFFu);
  return 0.2126f * ln_srgb_lut[r] + 0.7152f * ln_srgb_lut[g] + 0.0722f * ln_srgb_lut[b];
}

int ln_fb_contrast_x10(uint32_t fg_argb, uint32_t bg_argb) {
  float l1 = rel_lum(fg_argb);
  float l2 = rel_lum(bg_argb);
  if (l1 < l2) { float t = l1; l1 = l2; l2 = t; }
  float ratio = (l1 + 0.05f) / (l2 + 0.05f);
  return ln_roundi(ratio * 10.0f);
}

static inline int rgb_diff_l1(uint32_t a, uint32_t b) {
  int dr = (int)((a >> 16) & 0xFFu) - (int)((b >> 16) & 0xFFu);
  int dg = (int)((a >> 8) & 0xFFu) - (int)((b >> 8) & 0xFFu);
  int db = (int)(a & 0xFFu) - (int)(b & 0xFFu);
  return ln_iabs(dr) + ln_iabs(dg) + ln_iabs(db);
}

/* ---------- Design tokens (strict >= 4.5:1 WCAG 2.1 in BOTH themes) ---------- */

typedef struct {
  uint32_t canvas;
  uint32_t card;
  uint32_t elevated;
  uint32_t border;
  uint32_t divider;
  uint32_t primary;
  uint32_t primary_text;
  uint32_t destructive;
  uint32_t destructive_text;
  uint32_t secondary_btn;
  uint32_t secondary_btn_border;
  uint32_t secondary_btn_text;
  uint32_t disabled_bg;
  uint32_t disabled_text;
  uint32_t text;
  uint32_t secondary;
  uint32_t placeholder;
  uint32_t accent;
  uint32_t positive;
  uint32_t negative;
  uint32_t warning;
  uint32_t badge_pos_bg;
  uint32_t badge_pos_fg;
  uint32_t badge_neg_bg;
  uint32_t badge_neg_fg;
  uint32_t badge_warn_bg;
  uint32_t badge_warn_fg;
  uint32_t badge_tint_bg;
  uint32_t badge_tint_fg;
  uint32_t input_bg;
  uint32_t row_sel;
  uint32_t toggle_on;
  uint32_t toggle_off;
  uint32_t toggle_thumb;
  uint32_t nav_bg;
  uint32_t dock_bg;
  uint32_t dock_pill;
  uint32_t scrim_rgb;
  uint8_t scrim_alpha;
} ln_palette_t;

static ln_palette_t get_palette(int dark) {
  ln_palette_t p;
  if (dark) {
    p.canvas               = 0xFF0B1120u;
    p.card                 = 0xFF162033u;
    p.elevated             = 0xFF1E293Bu;
    p.border               = 0xFF334155u;
    p.divider              = 0xFF263348u;
    p.primary              = 0xFF2563EBu;
    p.primary_text         = 0xFFFFFFFFu; /* 5.17:1 */
    p.destructive          = 0xFFB91C1Cu;
    p.destructive_text     = 0xFFFFFFFFu; /* 6.47:1 */
    p.secondary_btn        = 0xFF1E293Bu;
    p.secondary_btn_border = 0xFF3B4C63u;
    p.secondary_btn_text   = 0xFFF8FAFCu; /* 13.98:1 */
    p.disabled_bg          = 0xFF1E293Bu;
    p.disabled_text        = 0xFF64748Bu;
    p.text                 = 0xFFF8FAFCu; /* 18.0:1 canvas, 15.6:1 card */
    p.secondary            = 0xFFCBD5E1u; /* 12.7:1 canvas, 11.0:1 card */
    p.placeholder          = 0xFF94A3B8u;
    p.accent               = 0xFF60A5FAu; /* 7.4:1 canvas, 6.4:1 card */
    p.positive             = 0xFF4ADE80u; /* 9.3:1 card */
    p.negative             = 0xFFF87171u; /* 5.9:1 card */
    p.warning              = 0xFFFBBF24u; /* 9.8:1 card */
    p.badge_pos_bg         = 0xFF14532Du;
    p.badge_pos_fg         = 0xFF86EFACu; /* ~7.5:1 */
    p.badge_neg_bg         = 0xFF450A0Au;
    p.badge_neg_fg         = 0xFFFCA5A5u; /* ~8.8:1 */
    p.badge_warn_bg        = 0xFF451A03u;
    p.badge_warn_fg        = 0xFFFDE047u; /* ~12.4:1 */
    p.badge_tint_bg        = 0xFF172554u;
    p.badge_tint_fg        = 0xFF93C5FDu; /* ~7.6:1 */
    p.input_bg             = 0xFF0F172Au;
    p.row_sel              = 0xFF1E3A5Fu;
    p.toggle_on            = 0xFF16A34Au;
    p.toggle_off           = 0xFF334155u;
    p.toggle_thumb         = 0xFFFFFFFFu;
    p.nav_bg               = 0xFF0B1120u;
    p.dock_bg              = 0xFF162033u;
    p.dock_pill            = 0xFF172554u;
    p.scrim_rgb            = 0xFF020617u;
    p.scrim_alpha          = 170u;
  } else {
    p.canvas               = 0xFFF2F4F8u;
    p.card                 = 0xFFFFFFFFu;
    p.elevated             = 0xFFE2E8F0u;
    p.border               = 0xFFCBD5E1u;
    p.divider              = 0xFFE2E8F0u;
    p.primary              = 0xFF1D4ED8u;
    p.primary_text         = 0xFFFFFFFFu; /* 6.70:1 */
    p.destructive          = 0xFFB91C1Cu;
    p.destructive_text     = 0xFFFFFFFFu; /* 6.47:1 */
    p.secondary_btn        = 0xFFE2E8F0u;
    p.secondary_btn_border = 0xFFCBD5E1u;
    p.secondary_btn_text   = 0xFF0F172Au; /* 14.48:1 */
    p.disabled_bg          = 0xFFE2E8F0u;
    p.disabled_text        = 0xFF94A3B8u;
    p.text                 = 0xFF0F172Au; /* 16.2:1 canvas, 17.8:1 card */
    p.secondary            = 0xFF475569u; /* 6.9:1 canvas, 7.6:1 card */
    p.placeholder          = 0xFF64748Bu;
    p.accent               = 0xFF1D4ED8u; /* 6.1:1 canvas, 6.7:1 card */
    p.positive             = 0xFF166534u; /* 6.4:1 canvas, 7.1:1 card */
    p.negative             = 0xFFB91C1Cu; /* 5.9:1 canvas, 6.5:1 card */
    p.warning              = 0xFF92400Eu; /* 6.4:1 canvas, 7.1:1 card */
    p.badge_pos_bg         = 0xFFDCFCE7u;
    p.badge_pos_fg         = 0xFF166534u; /* 6.4:1 */
    p.badge_neg_bg         = 0xFFFEE2E2u;
    p.badge_neg_fg         = 0xFF991B1Bu; /* 6.7:1 */
    p.badge_warn_bg        = 0xFFFEF3C7u;
    p.badge_warn_fg        = 0xFF92400Eu; /* 6.4:1 */
    p.badge_tint_bg        = 0xFFDBEAFEu;
    p.badge_tint_fg        = 0xFF1E40AFu; /* 7.1:1 */
    p.input_bg             = 0xFFF8FAFCu;
    p.row_sel              = 0xFFDBEAFEu;
    p.toggle_on            = 0xFF15803Du;
    p.toggle_off           = 0xFFCBD5E1u;
    p.toggle_thumb         = 0xFFFFFFFFu;
    p.nav_bg               = 0xFFF2F4F8u;
    p.dock_bg              = 0xFFFFFFFFu;
    p.dock_pill            = 0xFFDBEAFEu;
    p.scrim_rgb            = 0xFF0F172Au;
    p.scrim_alpha          = 120u;
  }
  return p;
}

static uint32_t tone_fg(const ln_palette_t *p, const char *tone, uint32_t dflt) {
  if (!tone || !tone[0] || ln_streq(tone, "standard")) return dflt;
  if (ln_streq(tone, "secondary")) return p->secondary;
  if (ln_streq(tone, "tint")) return p->accent;
  if (ln_streq(tone, "positive")) return p->positive;
  if (ln_streq(tone, "negative")) return p->negative;
  if (ln_streq(tone, "warning")) return p->warning;
  return dflt;
}

static void badge_colors(const ln_palette_t *p, const char *tone, uint32_t *bg, uint32_t *fg) {
  if (tone && ln_streq(tone, "positive")) { *bg = p->badge_pos_bg; *fg = p->badge_pos_fg; return; }
  if (tone && ln_streq(tone, "negative")) { *bg = p->badge_neg_bg; *fg = p->badge_neg_fg; return; }
  if (tone && ln_streq(tone, "warning"))  { *bg = p->badge_warn_bg; *fg = p->badge_warn_fg; return; }
  *bg = p->badge_tint_bg; *fg = p->badge_tint_fg;
}

/* ---------- Minimal freestanding JSON parser ---------- */

typedef struct {
  ln_fb_ctx_t *ctx;
  const char *s;
  int len;
  int pos;
  int ok;
} ln_jp_t;

static void jp_err(ln_jp_t *p, const char *msg) {
  if (p->ok) {
    ln_copy_str(p->ctx->last_error, (int)sizeof(p->ctx->last_error), msg);
    p->ok = 0;
  }
}

static void jp_ws(ln_jp_t *p) {
  while (p->pos < p->len) {
    char c = p->s[p->pos];
    if (c == ' ' || c == '\t' || c == '\n' || c == '\r') p->pos++;
    else break;
  }
}

static int jp_alloc(ln_jp_t *p, uint8_t type) {
  if (p->ctx->json_count >= p->ctx->json_cap) {
    jp_err(p, "json node capacity exceeded");
    return -1;
  }
  int idx = p->ctx->json_count++;
  ln_fb_json_node_t *n = &p->ctx->json_nodes[idx];
  ln_zero(n, sizeof(*n));
  n->type = type;
  n->first_child = -1;
  n->next_sibling = -1;
  return idx;
}

static void jp_put_byte(ln_jp_t *p, char c) {
  if (p->ctx->str_used < p->ctx->str_cap) {
    p->ctx->str_arena[p->ctx->str_used++] = c;
  } else {
    jp_err(p, "string arena exceeded");
  }
}

static void jp_put_utf8(ln_jp_t *p, uint32_t cp) {
  if (cp < 0x80u) {
    jp_put_byte(p, (char)cp);
  } else if (cp < 0x800u) {
    jp_put_byte(p, (char)(0xC0u | (cp >> 6)));
    jp_put_byte(p, (char)(0x80u | (cp & 0x3Fu)));
  } else if (cp < 0x10000u) {
    jp_put_byte(p, (char)(0xE0u | (cp >> 12)));
    jp_put_byte(p, (char)(0x80u | ((cp >> 6) & 0x3Fu)));
    jp_put_byte(p, (char)(0x80u | (cp & 0x3Fu)));
  } else if (cp <= 0x10FFFFu) {
    jp_put_byte(p, (char)(0xF0u | (cp >> 18)));
    jp_put_byte(p, (char)(0x80u | ((cp >> 12) & 0x3Fu)));
    jp_put_byte(p, (char)(0x80u | ((cp >> 6) & 0x3Fu)));
    jp_put_byte(p, (char)(0x80u | (cp & 0x3Fu)));
  }
}

static int jp_hex4(ln_jp_t *p, uint32_t *out) {
  if (p->pos + 4 > p->len) return -1;
  uint32_t v = 0u;
  for (int i = 0; i < 4; i++) {
    char c = p->s[p->pos++];
    uint32_t d;
    if (c >= '0' && c <= '9') d = (uint32_t)(c - '0');
    else if (c >= 'a' && c <= 'f') d = (uint32_t)(10 + c - 'a');
    else if (c >= 'A' && c <= 'F') d = (uint32_t)(10 + c - 'A');
    else return -1;
    v = (v << 4) | d;
  }
  *out = v;
  return 0;
}

static int jp_parse_string(ln_jp_t *p, int32_t *out_off, int32_t *out_len) {
  jp_ws(p);
  if (p->pos >= p->len || p->s[p->pos] != '"') {
    jp_err(p, "expected '\"'");
    return -1;
  }
  p->pos++;
  int32_t start = p->ctx->str_used;
  while (p->pos < p->len && p->ok) {
    char c = p->s[p->pos++];
    if (c == '"') {
      jp_put_byte(p, '\0');
      *out_off = start;
      *out_len = (p->ctx->str_used - start) - 1;
      return 0;
    }
    if (c == '\\') {
      if (p->pos >= p->len) { jp_err(p, "unterminated escape"); return -1; }
      char e = p->s[p->pos++];
      switch (e) {
        case '"':  jp_put_byte(p, '"'); break;
        case '\\': jp_put_byte(p, '\\'); break;
        case '/':  jp_put_byte(p, '/'); break;
        case 'b':  jp_put_byte(p, '\b'); break;
        case 'f':  jp_put_byte(p, '\f'); break;
        case 'n':  jp_put_byte(p, '\n'); break;
        case 'r':  jp_put_byte(p, '\r'); break;
        case 't':  jp_put_byte(p, '\t'); break;
        case 'u': {
          uint32_t cp = 0u;
          if (jp_hex4(p, &cp) != 0) { jp_err(p, "invalid \\u escape"); return -1; }
          if (cp >= 0xD800u && cp <= 0xDBFFu && p->pos + 2 <= p->len &&
              p->s[p->pos] == '\\' && p->s[p->pos + 1] == 'u') {
            p->pos += 2;
            uint32_t lo = 0u;
            if (jp_hex4(p, &lo) != 0) { jp_err(p, "invalid surrogate"); return -1; }
            if (lo >= 0xDC00u && lo <= 0xDFFFu) {
              cp = 0x10000u + (((cp - 0xD800u) << 10) | (lo - 0xDC00u));
            }
          }
          jp_put_utf8(p, cp);
          break;
        }
        default:
          jp_err(p, "unknown escape");
          return -1;
      }
    } else {
      jp_put_byte(p, c);
    }
  }
  jp_err(p, "unterminated string");
  return -1;
}

static int jp_parse_value(ln_jp_t *p, int depth) {
  if (!p->ok) return -1;
  if (depth > LN_FB_MAX_DEPTH + 12) {
    jp_err(p, "json nesting too deep");
    return -1;
  }
  jp_ws(p);
  if (p->pos >= p->len) { jp_err(p, "unexpected EOF"); return -1; }
  char c = p->s[p->pos];

  if (c == 'n') {
    if (p->pos + 4 <= p->len && p->s[p->pos + 1] == 'u' &&
        p->s[p->pos + 2] == 'l' && p->s[p->pos + 3] == 'l') {
      p->pos += 4;
      return jp_alloc(p, LN_JSON_NULL);
    }
    jp_err(p, "invalid literal");
    return -1;
  }
  if (c == 't') {
    if (p->pos + 4 <= p->len && p->s[p->pos + 1] == 'r' &&
        p->s[p->pos + 2] == 'u' && p->s[p->pos + 3] == 'e') {
      p->pos += 4;
      int id = jp_alloc(p, LN_JSON_BOOL);
      if (id >= 0) p->ctx->json_nodes[id].bool_val = 1;
      return id;
    }
    jp_err(p, "invalid literal");
    return -1;
  }
  if (c == 'f') {
    if (p->pos + 5 <= p->len && p->s[p->pos + 1] == 'a' &&
        p->s[p->pos + 2] == 'l' && p->s[p->pos + 3] == 's' && p->s[p->pos + 4] == 'e') {
      p->pos += 5;
      int id = jp_alloc(p, LN_JSON_BOOL);
      if (id >= 0) p->ctx->json_nodes[id].bool_val = 0;
      return id;
    }
    jp_err(p, "invalid literal");
    return -1;
  }
  if (c == '"') {
    int32_t off = 0, len = 0;
    if (jp_parse_string(p, &off, &len) != 0) return -1;
    int id = jp_alloc(p, LN_JSON_STR);
    if (id >= 0) {
      p->ctx->json_nodes[id].str_off = off;
      p->ctx->json_nodes[id].str_len = len;
    }
    return id;
  }
  if (c == '-' || (c >= '0' && c <= '9')) {
    int neg = 0;
    if (p->s[p->pos] == '-') { neg = 1; p->pos++; }
    int32_t val = 0;
    int digits = 0;
    while (p->pos < p->len && p->s[p->pos] >= '0' && p->s[p->pos] <= '9') {
      val = val * 10 + (int32_t)(p->s[p->pos++] - '0');
      digits++;
    }
    if (digits == 0) { jp_err(p, "invalid number"); return -1; }
    if (p->pos < p->len && p->s[p->pos] == '.') {
      p->pos++;
      while (p->pos < p->len && p->s[p->pos] >= '0' && p->s[p->pos] <= '9') p->pos++;
    }
    if (p->pos < p->len && (p->s[p->pos] == 'e' || p->s[p->pos] == 'E')) {
      p->pos++;
      if (p->pos < p->len && (p->s[p->pos] == '+' || p->s[p->pos] == '-')) p->pos++;
      while (p->pos < p->len && p->s[p->pos] >= '0' && p->s[p->pos] <= '9') p->pos++;
    }
    int id = jp_alloc(p, LN_JSON_INT);
    if (id >= 0) p->ctx->json_nodes[id].int_val = neg ? -val : val;
    return id;
  }
  if (c == '[') {
    p->pos++;
    int arr_id = jp_alloc(p, LN_JSON_ARR);
    if (arr_id < 0) return -1;
    int prev = -1;
    jp_ws(p);
    if (p->pos < p->len && p->s[p->pos] == ']') { p->pos++; return arr_id; }
    while (p->pos < p->len && p->ok) {
      int child = jp_parse_value(p, depth + 1);
      if (child < 0) return -1;
      if (prev < 0) p->ctx->json_nodes[arr_id].first_child = child;
      else p->ctx->json_nodes[prev].next_sibling = child;
      prev = child;
      jp_ws(p);
      if (p->pos < p->len && p->s[p->pos] == ',') { p->pos++; continue; }
      if (p->pos < p->len && p->s[p->pos] == ']') { p->pos++; return arr_id; }
      jp_err(p, "expected ',' or ']'");
      return -1;
    }
    jp_err(p, "unterminated array");
    return -1;
  }
  if (c == '{') {
    p->pos++;
    int obj_id = jp_alloc(p, LN_JSON_OBJ);
    if (obj_id < 0) return -1;
    int prev = -1;
    jp_ws(p);
    if (p->pos < p->len && p->s[p->pos] == '}') { p->pos++; return obj_id; }
    while (p->pos < p->len && p->ok) {
      int32_t koff = 0, klen = 0;
      if (jp_parse_string(p, &koff, &klen) != 0) return -1;
      jp_ws(p);
      if (p->pos >= p->len || p->s[p->pos] != ':') { jp_err(p, "expected ':'"); return -1; }
      p->pos++;
      int child = jp_parse_value(p, depth + 1);
      if (child < 0) return -1;
      p->ctx->json_nodes[child].key_off = koff;
      p->ctx->json_nodes[child].key_len = klen;
      if (prev < 0) p->ctx->json_nodes[obj_id].first_child = child;
      else p->ctx->json_nodes[prev].next_sibling = child;
      prev = child;
      jp_ws(p);
      if (p->pos < p->len && p->s[p->pos] == ',') { p->pos++; continue; }
      if (p->pos < p->len && p->s[p->pos] == '}') { p->pos++; return obj_id; }
      jp_err(p, "expected ',' or '}'");
      return -1;
    }
    jp_err(p, "unterminated object");
    return -1;
  }

  jp_err(p, "unexpected json token");
  return -1;
}

static const char *jstr_ptr(const ln_fb_ctx_t *ctx, int id) {
  if (id < 0 || id >= ctx->json_count) return "";
  const ln_fb_json_node_t *n = &ctx->json_nodes[id];
  if (n->type != LN_JSON_STR) return "";
  return ctx->str_arena + n->str_off;
}

static int jget(const ln_fb_ctx_t *ctx, int obj_id, const char *key) {
  if (obj_id < 0 || obj_id >= ctx->json_count) return -1;
  const ln_fb_json_node_t *obj = &ctx->json_nodes[obj_id];
  if (obj->type != LN_JSON_OBJ) return -1;
  int ch = obj->first_child;
  while (ch >= 0 && ch < ctx->json_count) {
    const ln_fb_json_node_t *cn = &ctx->json_nodes[ch];
    if (ln_streq_n(ctx->str_arena + cn->key_off, cn->key_len, key)) return ch;
    ch = cn->next_sibling;
  }
  return -1;
}

static const char *jget_str(const ln_fb_ctx_t *ctx, int obj_id, const char *key, const char *dflt) {
  int id = jget(ctx, obj_id, key);
  if (id < 0 || ctx->json_nodes[id].type != LN_JSON_STR) return dflt;
  return jstr_ptr(ctx, id);
}

static int jget_bool(const ln_fb_ctx_t *ctx, int obj_id, const char *key, int dflt) {
  int id = jget(ctx, obj_id, key);
  if (id < 0 || ctx->json_nodes[id].type != LN_JSON_BOOL) return dflt;
  return (int)ctx->json_nodes[id].bool_val;
}

static int jget_int(const ln_fb_ctx_t *ctx, int obj_id, const char *key, int dflt) {
  int id = jget(ctx, obj_id, key);
  if (id < 0 || ctx->json_nodes[id].type != LN_JSON_INT) return dflt;
  return (int)ctx->json_nodes[id].int_val;
}

static int jarr_len(const ln_fb_ctx_t *ctx, int arr_id) {
  if (arr_id < 0 || ctx->json_nodes[arr_id].type != LN_JSON_ARR) return 0;
  int c = 0, ch = ctx->json_nodes[arr_id].first_child;
  while (ch >= 0) { c++; ch = ctx->json_nodes[ch].next_sibling; }
  return c;
}

static int jarr_at(const ln_fb_ctx_t *ctx, int arr_id, int idx) {
  if (arr_id < 0 || ctx->json_nodes[arr_id].type != LN_JSON_ARR || idx < 0) return -1;
  int i = 0, ch = ctx->json_nodes[arr_id].first_child;
  while (ch >= 0) {
    if (i == idx) return ch;
    i++;
    ch = ctx->json_nodes[ch].next_sibling;
  }
  return -1;
}

/* ---------- Pixel raster primitives ---------- */

static ln_fb_pxrect_t rect_intersect(ln_fb_pxrect_t a, ln_fb_pxrect_t b) {
  int x0 = ln_maxi(a.x, b.x);
  int y0 = ln_maxi(a.y, b.y);
  int x1 = ln_mini(a.x + a.w, b.x + b.w);
  int y1 = ln_mini(a.y + a.h, b.y + b.h);
  ln_fb_pxrect_t r = { x0, y0, ln_maxi(0, x1 - x0), ln_maxi(0, y1 - y0) };
  return r;
}

static ln_fb_rect_t px_to_pt(const ln_fb_ctx_t *ctx, ln_fb_pxrect_t r) {
  float inv = ctx->cfg.scale > 0.01f ? (1.0f / ctx->cfg.scale) : 1.0f;
  ln_fb_rect_t pt = { (float)r.x * inv, (float)r.y * inv, (float)r.w * inv, (float)r.h * inv };
  return pt;
}

static inline uint32_t blend_argb(uint32_t dst, uint32_t src, uint8_t alpha) {
  if (alpha == 0u) return dst;
  if (alpha == 255u) return src | 0xFF000000u;
  uint32_t inv = 255u - (uint32_t)alpha;
  uint32_t dr = (dst >> 16) & 0xFFu, dg = (dst >> 8) & 0xFFu, db = dst & 0xFFu;
  uint32_t sr = (src >> 16) & 0xFFu, sg = (src >> 8) & 0xFFu, sb = src & 0xFFu;
  uint32_t r = (sr * alpha + dr * inv + 127u) / 255u;
  uint32_t g = (sg * alpha + dg * inv + 127u) / 255u;
  uint32_t b = (sb * alpha + db * inv + 127u) / 255u;
  return 0xFF000000u | (r << 16) | (g << 8) | b;
}

static void stamp_owner_rect(ln_fb_ctx_t *ctx, ln_fb_pxrect_t r, ln_fb_pxrect_t clip, uint16_t oid) {
  if (oid == 0u) return;
  ln_fb_pxrect_t vp = { 0, 0, ctx->cfg.width_px, ctx->cfg.height_px };
  ln_fb_pxrect_t c = rect_intersect(rect_intersect(r, clip), vp);
  int W = ctx->cfg.width_px;
  for (int y = c.y; y < c.y + c.h; y++) {
    uint16_t *row = ctx->owner + y * W;
    for (int x = c.x; x < c.x + c.w; x++) row[x] = oid;
  }
}

static void fill_rect(ln_fb_ctx_t *ctx, int x, int y, int w, int h,
                      uint32_t argb, uint8_t alpha, ln_fb_pxrect_t clip, uint16_t oid) {
  ln_fb_pxrect_t r = { x, y, w, h };
  ln_fb_pxrect_t vp = { 0, 0, ctx->cfg.width_px, ctx->cfg.height_px };
  ln_fb_pxrect_t c = rect_intersect(rect_intersect(r, clip), vp);
  int W = ctx->cfg.width_px;
  if (alpha == 0u) {
    if (oid != 0u) {
      for (int py = c.y; py < c.y + c.h; py++) {
        uint16_t *ow_row = ctx->owner + py * W;
        for (int px = c.x; px < c.x + c.w; px++) ow_row[px] = oid;
      }
    }
    return;
  }
  if (alpha == 255u) {
    uint32_t solid = argb | 0xFF000000u;
    for (int py = c.y; py < c.y + c.h; py++) {
      uint32_t *fb_row = ctx->fb + py * W;
      for (int px = c.x; px < c.x + c.w; px++) fb_row[px] = solid;
      if (oid != 0u) {
        uint16_t *ow_row = ctx->owner + py * W;
        for (int px = c.x; px < c.x + c.w; px++) ow_row[px] = oid;
      }
    }
    return;
  }
  for (int py = c.y; py < c.y + c.h; py++) {
    uint32_t *fb_row = ctx->fb + py * W;
    uint16_t *ow_row = ctx->owner + py * W;
    for (int px = c.x; px < c.x + c.w; px++) {
      fb_row[px] = blend_argb(fb_row[px], argb, alpha);
      if (oid != 0u) ow_row[px] = oid;
    }
  }
}

static float sdf_round_box(float px, float py, float cx, float cy, float hx, float hy, float r) {
  float ax = ln_absf(px - cx) - (hx - r);
  float ay = ln_absf(py - cy) - (hy - r);
  float ox = ax > 0.0f ? ax : 0.0f;
  float oy = ay > 0.0f ? ay : 0.0f;
  float out_d = (ox > 0.0f && oy > 0.0f) ? ln_sqrtf(ox * ox + oy * oy) : (ox + oy);
  float in_d = ln_minf(ln_maxf(ax, ay), 0.0f);
  return out_d + in_d - r;
}

static void fill_round_rect_span_sdf(uint32_t *fb_row, uint16_t *ow_row,
                                     int px0, int px1, float fy,
                                     float cx, float cy, float hx, float hy, float rad,
                                     uint32_t fill_argb, uint8_t fill_a,
                                     int has_border, uint32_t border_argb,
                                     float border_w, uint8_t brd_a, uint16_t oid) {
  for (int px = px0; px < px1; px++) {
    float fx = (float)px + 0.5f;
    float sd = sdf_round_box(fx, fy, cx, cy, hx, hy, rad);
    float cov = ln_clampf(0.5f - sd, 0.0f, 1.0f);
    if (cov <= 0.0f) continue;
    uint32_t cur = fb_row[px];
    if (fill_a > 0u) {
      uint8_t a = (uint8_t)(cov * (float)fill_a + 0.5f);
      cur = blend_argb(cur, fill_argb, a);
    }
    if (has_border) {
      float inner_cov = ln_clampf(0.5f - (sd + border_w), 0.0f, 1.0f);
      float ring = ln_clampf(cov - inner_cov, 0.0f, 1.0f);
      if (ring > 0.0f) {
        uint8_t ba = (uint8_t)(ring * (float)brd_a + 0.5f);
        cur = blend_argb(cur, border_argb, ba);
      }
    }
    fb_row[px] = cur;
    if (oid != 0u && cov >= 0.45f) ow_row[px] = oid;
  }
}

static void fill_round_rect(ln_fb_ctx_t *ctx, int x, int y, int w, int h, float radius,
                            uint32_t fill_argb, uint32_t border_argb, float border_w,
                            ln_fb_pxrect_t clip, uint16_t oid) {
  if (w <= 0 || h <= 0) return;
  ln_fb_pxrect_t r = { x, y, w, h };
  ln_fb_pxrect_t vp = { 0, 0, ctx->cfg.width_px, ctx->cfg.height_px };
  ln_fb_pxrect_t c = rect_intersect(rect_intersect(r, clip), vp);
  if (c.w <= 0 || c.h <= 0) return;

  float hx = (float)w * 0.5f;
  float hy = (float)h * 0.5f;
  float cx = (float)x + hx;
  float cy = (float)y + hy;
  float rad = ln_clampf(radius, 0.0f, ln_minf(hx, hy));
  int has_border = (border_w > 0.01f && (border_argb >> 24) > 0u);
  uint8_t fill_a = (uint8_t)((fill_argb >> 24) & 0xFFu);
  uint8_t brd_a = (uint8_t)((border_argb >> 24) & 0xFFu);
  uint32_t solid = fill_argb | 0xFF000000u;
  int W = ctx->cfg.width_px;

  /* Strictly interior pixels satisfy sd <= -(border_w + 1.0f), so cov == 1 and ring == 0. */
  float margin = (has_border ? border_w : 0.0f) + 1.0f;
  int edge_pad = (int)(margin + 1.5f);
  int rad_pad = (int)(rad + 2.0f);
  int corner_pad = (int)(rad + margin + 2.0f);
  int c_x1 = c.x + c.w;

  for (int py = c.y; py < c.y + c.h; py++) {
    uint32_t *fb_row = ctx->fb + py * W;
    uint16_t *ow_row = ctx->owner + py * W;
    float fy = (float)py + 0.5f;
    if (py >= y + edge_pad && py < y + h - edge_pad) {
      int hm = (py >= y + rad_pad && py < y + h - rad_pad) ? edge_pad : corner_pad;
      int ix0 = ln_maxi(c.x, x + hm);
      int ix1 = ln_mini(c_x1, x + w - hm);
      if (ix1 > ix0) {
        if (ix0 > c.x) {
          fill_round_rect_span_sdf(fb_row, ow_row, c.x, ix0, fy, cx, cy, hx, hy, rad,
                                   fill_argb, fill_a, has_border, border_argb, border_w, brd_a, oid);
        }
        if (fill_a == 255u) {
          for (int px = ix0; px < ix1; px++) fb_row[px] = solid;
        } else if (fill_a > 0u) {
          for (int px = ix0; px < ix1; px++) fb_row[px] = blend_argb(fb_row[px], fill_argb, fill_a);
        }
        if (oid != 0u) {
          for (int px = ix0; px < ix1; px++) ow_row[px] = oid;
        }
        if (c_x1 > ix1) {
          fill_round_rect_span_sdf(fb_row, ow_row, ix1, c_x1, fy, cx, cy, hx, hy, rad,
                                   fill_argb, fill_a, has_border, border_argb, border_w, brd_a, oid);
        }
        continue;
      }
    }
    fill_round_rect_span_sdf(fb_row, ow_row, c.x, c_x1, fy, cx, cy, hx, hy, rad,
                             fill_argb, fill_a, has_border, border_argb, border_w, brd_a, oid);
  }
}

static void fill_circle(ln_fb_ctx_t *ctx, float cx, float cy, float radius,
                        uint32_t argb, ln_fb_pxrect_t clip, uint16_t oid) {
  int x0 = (int)(cx - radius - 1.5f);
  int y0 = (int)(cy - radius - 1.5f);
  int x1 = (int)(cx + radius + 2.5f);
  int y1 = (int)(cy + radius + 2.5f);
  ln_fb_pxrect_t r = { x0, y0, x1 - x0, y1 - y0 };
  ln_fb_pxrect_t vp = { 0, 0, ctx->cfg.width_px, ctx->cfg.height_px };
  ln_fb_pxrect_t c = rect_intersect(rect_intersect(r, clip), vp);
  uint8_t src_a = (uint8_t)((argb >> 24) & 0xFFu);
  int W = ctx->cfg.width_px;
  for (int py = c.y; py < c.y + c.h; py++) {
    uint32_t *fb_row = ctx->fb + py * W;
    uint16_t *ow_row = ctx->owner + py * W;
    float dy = (float)py + 0.5f - cy;
    for (int px = c.x; px < c.x + c.w; px++) {
      float dx = (float)px + 0.5f - cx;
      float sd = ln_sqrtf(dx * dx + dy * dy) - radius;
      float cov = ln_clampf(0.5f - sd, 0.0f, 1.0f);
      if (cov <= 0.0f) continue;
      fb_row[px] = blend_argb(fb_row[px], argb, (uint8_t)(cov * (float)src_a + 0.5f));
      if (oid != 0u && cov >= 0.45f) ow_row[px] = oid;
    }
  }
}

static float dist_seg(float px, float py, float ax, float ay, float bx, float by) {
  float abx = bx - ax, aby = by - ay;
  float apx = px - ax, apy = py - ay;
  float denom = abx * abx + aby * aby;
  float t = denom > 1e-6f ? ln_clampf((apx * abx + apy * aby) / denom, 0.0f, 1.0f) : 0.0f;
  float dx = px - (ax + t * abx);
  float dy = py - (ay + t * aby);
  return ln_sqrtf(dx * dx + dy * dy);
}

static void draw_line_aa(ln_fb_ctx_t *ctx, float x0, float y0, float x1, float y1,
                         float thickness, uint32_t argb, ln_fb_pxrect_t clip, uint16_t oid) {
  float hr = thickness * 0.5f;
  ln_fb_pxrect_t r = {
    (int)(ln_minf(x0, x1) - hr - 1.5f),
    (int)(ln_minf(y0, y1) - hr - 1.5f),
    (int)(ln_absf(x1 - x0) + 2.0f * hr + 4.0f),
    (int)(ln_absf(y1 - y0) + 2.0f * hr + 4.0f)
  };
  ln_fb_pxrect_t vp = { 0, 0, ctx->cfg.width_px, ctx->cfg.height_px };
  ln_fb_pxrect_t c = rect_intersect(rect_intersect(r, clip), vp);
  uint8_t src_a = (uint8_t)((argb >> 24) & 0xFFu);
  int W = ctx->cfg.width_px;
  for (int py = c.y; py < c.y + c.h; py++) {
    uint32_t *fb_row = ctx->fb + py * W;
    uint16_t *ow_row = ctx->owner + py * W;
    float fy = (float)py + 0.5f;
    for (int px = c.x; px < c.x + c.w; px++) {
      float fx = (float)px + 0.5f;
      float sd = dist_seg(fx, fy, x0, y0, x1, y1) - hr;
      float cov = ln_clampf(0.5f - sd, 0.0f, 1.0f);
      if (cov <= 0.0f) continue;
      fb_row[px] = blend_argb(fb_row[px], argb, (uint8_t)(cov * (float)src_a + 0.5f));
      if (oid != 0u && cov >= 0.45f) ow_row[px] = oid;
    }
  }
}

/* Crisp procedural vector icon renderer (SF Symbols subset + dock icons). */
static void draw_symbol(ln_fb_ctx_t *ctx, const char *name,
                        int cx, int cy, int size, uint32_t argb,
                        ln_fb_pxrect_t clip, uint16_t oid) {
  float s = (float)size;
  float fx = (float)cx;
  float fy = (float)cy;
  float t = ln_maxf(1.8f, s * 0.105f);

  if (!name || !name[0]) return;

  if (ln_str_contains(name, "phone")) {
    /* Classic curved telephone handset silhouette (quarter-circle spine + earpiece/mouthpiece cups). */
    static const float arc[8][2] = {
      {-0.300f, -0.217f}, {-0.287f, -0.088f}, {-0.241f,  0.035f}, {-0.166f,  0.141f},
      {-0.065f,  0.224f}, { 0.054f,  0.278f}, { 0.183f,  0.300f}, { 0.217f,  0.300f}
    };
    float spine_t = t * 1.15f;
    for (int i = 0; i < 7; i++) {
      draw_line_aa(ctx, fx + arc[i][0] * s, fy + arc[i][1] * s,
                   fx + arc[i + 1][0] * s, fy + arc[i + 1][1] * s,
                   spine_t, argb, clip, oid);
    }
    /* Upper earpiece cup pointing inward */
    draw_line_aa(ctx, fx - 0.29f * s, fy - 0.22f * s, fx - 0.17f * s, fy - 0.28f * s, t * 1.35f, argb, clip, oid);
    draw_line_aa(ctx, fx - 0.17f * s, fy - 0.28f * s, fx - 0.12f * s, fy - 0.14f * s, t * 1.15f, argb, clip, oid);
    draw_line_aa(ctx, fx - 0.12f * s, fy - 0.14f * s, fx - 0.24f * s, fy - 0.08f * s, t * 1.15f, argb, clip, oid);
    /* Lower mouthpiece cup pointing upward */
    draw_line_aa(ctx, fx + 0.22f * s, fy + 0.29f * s, fx + 0.28f * s, fy + 0.17f * s, t * 1.35f, argb, clip, oid);
    draw_line_aa(ctx, fx + 0.28f * s, fy + 0.17f * s, fx + 0.14f * s, fy + 0.12f * s, t * 1.15f, argb, clip, oid);
    draw_line_aa(ctx, fx + 0.14f * s, fy + 0.12f * s, fx + 0.08f * s, fy + 0.24f * s, t * 1.15f, argb, clip, oid);
  } else if (ln_str_contains(name, "bubble") || ln_str_contains(name, "message")) {
    /* Speech bubble outline + tail + lines */
    float bw = s * 0.72f, bh = s * 0.50f;
    fill_round_rect(ctx, (int)(fx - bw * 0.5f), (int)(fy - bh * 0.58f),
                    (int)bw, (int)bh, s * 0.15f, 0u, argb, t, clip, oid);
    draw_line_aa(ctx, fx - bw * 0.22f, fy + bh * 0.40f - s * 0.08f,
                 fx - bw * 0.34f, fy + bh * 0.42f + s * 0.10f, t, argb, clip, oid);
    draw_line_aa(ctx, fx - bw * 0.34f, fy + bh * 0.42f + s * 0.10f,
                 fx - bw * 0.04f, fy + bh * 0.40f - s * 0.08f, t, argb, clip, oid);
    draw_line_aa(ctx, fx - s * 0.18f, fy - s * 0.12f, fx + s * 0.18f, fy - s * 0.12f, t * 0.7f, argb, clip, oid);
    draw_line_aa(ctx, fx - s * 0.18f, fy + s * 0.02f, fx + s * 0.08f, fy + s * 0.02f, t * 0.7f, argb, clip, oid);
  } else if (ln_str_contains(name, "shield") || ln_str_contains(name, "lock")) {
    /* Shield outline + keyhole dot */
    float hw = s * 0.32f;
    float top = fy - s * 0.34f;
    float mid = fy + s * 0.04f;
    float bot = fy + s * 0.36f;
    draw_line_aa(ctx, fx, top, fx + hw, top + s * 0.10f, t, argb, clip, oid);
    draw_line_aa(ctx, fx, top, fx - hw, top + s * 0.10f, t, argb, clip, oid);
    draw_line_aa(ctx, fx - hw, top + s * 0.10f, fx - hw * 0.85f, mid, t, argb, clip, oid);
    draw_line_aa(ctx, fx + hw, top + s * 0.10f, fx + hw * 0.85f, mid, t, argb, clip, oid);
    draw_line_aa(ctx, fx - hw * 0.85f, mid, fx, bot, t, argb, clip, oid);
    draw_line_aa(ctx, fx + hw * 0.85f, mid, fx, bot, t, argb, clip, oid);
    fill_circle(ctx, fx, fy - s * 0.03f, t * 0.75f, argb, clip, oid);
    draw_line_aa(ctx, fx, fy - s * 0.02f, fx, fy + s * 0.12f, t * 0.7f, argb, clip, oid);
  } else if (ln_str_contains(name, "gear")) {
    /* Clean gear cog ring + inner ring */
    /* Inner hole using background color captured before filling the gear disc. */
    int icx = ln_clampi(cx, 0, ctx->cfg.width_px - 1);
    int icy = ln_clampi(cy, 0, ctx->cfg.height_px - 1);
    uint32_t hole = ctx->fb[icy * ctx->cfg.width_px + icx];
    float ro = s * 0.28f;
    float ri = s * 0.14f;
    fill_circle(ctx, fx, fy, ro, argb, clip, oid);
    /* Punch teeth spokes around perimeter */
    const float dirs[8][2] = {
      {1,0}, {-1,0}, {0,1}, {0,-1},
      {0.707f,0.707f}, {-0.707f,0.707f}, {0.707f,-0.707f}, {-0.707f,-0.707f}
    };
    for (int i = 0; i < 8; i++) {
      draw_line_aa(ctx, fx + dirs[i][0] * s * 0.22f, fy + dirs[i][1] * s * 0.22f,
                   fx + dirs[i][0] * s * 0.36f, fy + dirs[i][1] * s * 0.36f, t * 1.15f, argb, clip, oid);
    }
    fill_circle(ctx, fx, fy, ri, hole, clip, oid);
  } else if (ln_streq(name, "chevron.left")) {
    draw_line_aa(ctx, fx + s * 0.12f, fy - s * 0.24f, fx - s * 0.12f, fy, t, argb, clip, oid);
    draw_line_aa(ctx, fx - s * 0.12f, fy, fx + s * 0.12f, fy + s * 0.24f, t, argb, clip, oid);
  } else if (ln_streq(name, "chevron.right") || ln_streq(name, "chevron.forward")) {
    draw_line_aa(ctx, fx - s * 0.12f, fy - s * 0.24f, fx + s * 0.12f, fy, t, argb, clip, oid);
    draw_line_aa(ctx, fx + s * 0.12f, fy, fx - s * 0.12f, fy + s * 0.24f, t, argb, clip, oid);
  } else if (ln_streq(name, "chevron.down")) {
    draw_line_aa(ctx, fx - s * 0.24f, fy - s * 0.10f, fx, fy + s * 0.14f, t, argb, clip, oid);
    draw_line_aa(ctx, fx, fy + s * 0.14f, fx + s * 0.24f, fy - s * 0.10f, t, argb, clip, oid);
  } else if (ln_streq(name, "chevron.up.chevron.down")) {
    draw_line_aa(ctx, fx - s * 0.18f, fy - s * 0.08f, fx, fy - s * 0.26f, t * 0.85f, argb, clip, oid);
    draw_line_aa(ctx, fx, fy - s * 0.26f, fx + s * 0.18f, fy - s * 0.08f, t * 0.85f, argb, clip, oid);
    draw_line_aa(ctx, fx - s * 0.18f, fy + s * 0.08f, fx, fy + s * 0.26f, t * 0.85f, argb, clip, oid);
    draw_line_aa(ctx, fx, fy + s * 0.26f, fx + s * 0.18f, fy + s * 0.08f, t * 0.85f, argb, clip, oid);
  } else if (ln_str_contains(name, "arrow.up") || ln_str_contains(name, "share")) {
    float bw = s * 0.56f, bh = s * 0.42f;
    fill_round_rect(ctx, (int)(fx - bw * 0.5f), (int)(fy - s * 0.06f),
                    (int)bw, (int)bh, s * 0.08f, 0u, argb, t * 0.85f, clip, oid);
    draw_line_aa(ctx, fx, fy + s * 0.12f, fx, fy - s * 0.34f, t * 0.9f, argb, clip, oid);
    draw_line_aa(ctx, fx - s * 0.14f, fy - s * 0.20f, fx, fy - s * 0.34f, t * 0.9f, argb, clip, oid);
    draw_line_aa(ctx, fx + s * 0.14f, fy - s * 0.20f, fx, fy - s * 0.34f, t * 0.9f, argb, clip, oid);
  } else if (ln_str_contains(name, "check")) {
    draw_line_aa(ctx, fx - s * 0.24f, fy + s * 0.02f, fx - s * 0.06f, fy + s * 0.20f, t * 1.1f, argb, clip, oid);
    draw_line_aa(ctx, fx - s * 0.06f, fy + s * 0.20f, fx + s * 0.26f, fy - s * 0.20f, t * 1.1f, argb, clip, oid);
  } else {
    fill_round_rect(ctx, (int)(fx - s * 0.24f), (int)(fy - s * 0.24f),
                    (int)(s * 0.48f), (int)(s * 0.48f), s * 0.12f, 0u, argb, t, clip, oid);
    fill_circle(ctx, fx, fy, t * 0.85f, argb, clip, oid);
  }
}

/* ---------- Text rendering & glyph ring emission ---------- */

typedef struct {
  float px_size;
  int bold;
  int mono;
} ln_font_spec_t;

static ln_font_spec_t text_style_spec(const ln_fb_ctx_t *ctx, const char *style, int mono) {
  float sc = ctx->cfg.scale * ctx->cfg.text_scale;
  ln_font_spec_t sp;
  sp.bold = 0;
  sp.mono = mono;
  if (ln_streq(style, "largeTitle"))     { sp.px_size = 28.0f * sc; sp.bold = 1; }
  else if (ln_streq(style, "title"))     { sp.px_size = 21.0f * sc; sp.bold = 1; }
  else if (ln_streq(style, "title3"))    { sp.px_size = 18.0f * sc; sp.bold = 1; }
  else if (ln_streq(style, "headline"))  { sp.px_size = 15.5f * sc; sp.bold = 1; }
  else if (ln_streq(style, "callout"))   { sp.px_size = 14.5f * sc; }
  else if (ln_streq(style, "subheadline")){ sp.px_size = 13.5f * sc; sp.bold = 1; }
  else if (ln_streq(style, "footnote"))  { sp.px_size = 11.5f * sc; }
  else if (ln_streq(style, "caption"))   { sp.px_size = 12.0f * sc; }
  else if (ln_streq(style, "caption2"))  { sp.px_size = 11.0f * sc; }
  else                                   { sp.px_size = 15.0f * sc; }
  if (sp.px_size < 10.0f) sp.px_size = 10.0f;
  if (sp.px_size > 120.0f) sp.px_size = 120.0f;
  return sp;
}

static void pick_fonts(const ln_fb_ctx_t *ctx, const ln_font_spec_t *sp,
                       const ln_ttf_font_t **primary, const ln_ttf_font_t **fallback,
                       int *synth_bold) {
  if (sp->mono) {
    if (sp->bold) {
      *primary = &ctx->font_mono_bold;
      *fallback = &ctx->font_mono;
      *synth_bold = 0;
    } else {
      *primary = &ctx->font_mono;
      *fallback = &ctx->font_sans;
      *synth_bold = 0;
    }
  } else {
    *primary = &ctx->font_sans;
    *fallback = &ctx->font_mono;
    *synth_bold = sp->bold;
  }
}

static int measure_text_px(const ln_fb_ctx_t *ctx, const char *s, int len,
                           const ln_font_spec_t *sp) {
  const ln_ttf_font_t *pf = NULL, *ff = NULL;
  int sb = 0;
  pick_fonts(ctx, sp, &pf, &ff, &sb);
  return ln_ttf_measure_utf8(pf, ff, s, len, sp->px_size, sb);
}

static int line_height_px(const ln_fb_ctx_t *ctx, const ln_font_spec_t *sp) {
  const ln_ttf_font_t *pf = NULL, *ff = NULL;
  int sb = 0;
  pick_fonts(ctx, sp, &pf, &ff, &sb);
  int asc = 0, desc = 0, gap = 0;
  ln_ttf_get_vmetrics(pf, sp->px_size, &asc, &desc, &gap);
  int h = asc - desc + gap;
  int min_h = ln_roundi(sp->px_size * 1.24f);
  return h > min_h ? h : min_h;
}

/* Word-wrap a UTF-8 string into lines stored as (byte_off, byte_len). */
typedef struct {
  int off;
  int len;
  int width_px;
} ln_line_t;

static int wrap_text(const ln_fb_ctx_t *ctx, const char *s, const ln_font_spec_t *sp,
                     int max_w_px, ln_line_t *lines, int max_lines, int *out_truncated) {
  if (out_truncated) *out_truncated = 0;
  if (!s || !s[0] || max_lines <= 0) return 0;
  int total_len = ln_strlen(s);
  if (max_w_px <= 8) max_w_px = 8;

  int nlines = 0;
  int pos = 0;
  while (pos < total_len && nlines < max_lines) {
    /* Explicit newline handling */
    if (s[pos] == '\n') {
      lines[nlines].off = pos;
      lines[nlines].len = 0;
      lines[nlines].width_px = 0;
      nlines++;
      pos++;
      continue;
    }

    int line_start = pos;
    int last_break = -1;
    int last_break_after = -1;
    int last_break_w = 0;
    float cur_w = 0.0f;
    uint32_t prev_cp = 0u;
    const ln_ttf_font_t *pf = NULL, *ff = NULL;
    int sb = 0;
    pick_fonts(ctx, sp, &pf, &ff, &sb);

    int fit_end = pos;
    while (pos < total_len) {
      if (s[pos] == '\n') {
        fit_end = pos;
        break;
      }
      const char *p = s + pos;
      const char *end = s + total_len;
      uint32_t cp = ln_utf8_next(&p, end);
      int next_pos = (int)(p - s);
      float adv = ln_ttf_measure_char_f(pf, ff, cp, prev_cp, sp->px_size, sb);
      if (cp == ' ' || cp == '-' || cp == '/') {
        last_break = (cp == ' ') ? pos : next_pos;
        last_break_after = next_pos;
        last_break_w = (int)(cur_w + (cp == ' ' ? 0.0f : adv));
      }
      if (cur_w + adv > (float)max_w_px && pos > line_start) {
        if (last_break > line_start) {
          lines[nlines].off = line_start;
          lines[nlines].len = last_break - line_start;
          lines[nlines].width_px = last_break_w;
          nlines++;
          pos = last_break_after;
          goto next_line;
        }
        fit_end = pos;
        break;
      }
      cur_w += adv;
      prev_cp = cp;
      pos = next_pos;
      fit_end = pos;
    }

    lines[nlines].off = line_start;
    lines[nlines].len = fit_end - line_start;
    lines[nlines].width_px = (int)(cur_w + 0.5f);
    nlines++;
    if (pos < total_len && s[pos] == '\n') pos++;

    next_line:
    continue;
  }
  if (pos < total_len && out_truncated) *out_truncated = 1;
  return nlines;
}

static void record_glyph(ln_fb_ctx_t *ctx, uint16_t oid, uint32_t cp,
                         int x, int y, int w, int h,
                         uint32_t fg_argb, uint32_t bg_argb) {
  if (w <= 0 || h <= 0) return;
  if (ctx->glyph_count >= ctx->glyph_cap) return;
  ln_fb_glyph_t *g = &ctx->glyphs[ctx->glyph_count++];
  g->owner_id = oid;
  g->codepoint = cp;
  g->x = (int16_t)ln_clampi(x, -32000, 32000);
  g->y = (int16_t)ln_clampi(y, -32000, 32000);
  g->w = (int16_t)ln_clampi(w, 0, 32000);
  g->h = (int16_t)ln_clampi(h, 0, 32000);
  g->fg_argb = fg_argb;
  g->bg_argb = bg_argb;
}

/* ---------- Zero-malloc caller-backed glyph bitmap cache ---------- */

#define LN_GCACHE_MAGIC      0x4C4E4743u
#define LN_GCACHE_MIN_BYTES  16384u
#define LN_GCACHE_MAX_PROBES 8u

typedef struct {
  uint32_t magic;
  uint32_t slot_count;
  uint32_t pool_cap;
  uint32_t pool_used;
  uint32_t entry_off;
  uint32_t pool_off;
} ln_gcache_hdr_t;

typedef struct {
  uint32_t cp;
  uint32_t px_bits;
  uint8_t font_key;
  uint8_t bold;
  uint8_t occupied;
  uint8_t rc_ok;
  int16_t xoff;
  int16_t yoff;
  int16_t gw;
  int16_t gh;
  float adv;
  uint32_t pix_off;
  uint32_t reserved;
} ln_gcache_entry_t;

static uint32_t gcache_hash(uint32_t cp, uint32_t px_bits, uint8_t font_key, uint8_t bold) {
  uint32_t h = 2166136261u;
  h = (h ^ cp) * 16777619u;
  h = (h ^ px_bits) * 16777619u;
  h = (h ^ (uint32_t)font_key) * 16777619u;
  h = (h ^ (uint32_t)bold) * 16777619u;
  h ^= h >> 16;
  h *= 0x7FEB352Du;
  h ^= h >> 15;
  h *= 0x846CA68Bu;
  h ^= h >> 16;
  return h;
}

static ln_gcache_hdr_t *gcache_get_hdr(const ln_fb_ctx_t *ctx) {
  if (!ctx || !ctx->glyph_cache_mem || ctx->glyph_cache_bytes < LN_GCACHE_MIN_BYTES) {
    return NULL;
  }
  uintptr_t aligned = ((uintptr_t)ctx->glyph_cache_mem + (uintptr_t)7u) & ~(uintptr_t)7u;
  ln_gcache_hdr_t *hdr = (ln_gcache_hdr_t *)aligned;
  if (hdr->magic != LN_GCACHE_MAGIC || hdr->slot_count == 0u) return NULL;
  return hdr;
}

static void gcache_reset_hdr(ln_gcache_hdr_t *hdr) {
  uint8_t *base = (uint8_t *)hdr;
  ln_gcache_entry_t *entries = (ln_gcache_entry_t *)(base + hdr->entry_off);
  ln_zero(entries, (size_t)hdr->slot_count * sizeof(ln_gcache_entry_t));
  hdr->pool_used = 0u;
}

static const ln_gcache_entry_t *gcache_lookup(const ln_gcache_hdr_t *hdr,
                                              uint32_t cp, uint32_t px_bits,
                                              uint8_t font_key, uint8_t bold) {
  const uint8_t *base = (const uint8_t *)hdr;
  const ln_gcache_entry_t *entries = (const ln_gcache_entry_t *)(base + hdr->entry_off);
  uint32_t mask = hdr->slot_count - 1u;
  uint32_t idx = gcache_hash(cp, px_bits, font_key, bold) & mask;
  for (uint32_t p = 0u; p < LN_GCACHE_MAX_PROBES; p++) {
    const ln_gcache_entry_t *e = &entries[(idx + p) & mask];
    if (!e->occupied) return NULL;
    if (e->cp == cp && e->px_bits == px_bits &&
        e->font_key == font_key && e->bold == bold) {
      return e;
    }
  }
  return NULL;
}

static void gcache_insert(ln_gcache_hdr_t *hdr,
                          uint32_t cp, uint32_t px_bits,
                          uint8_t font_key, uint8_t bold,
                          int xoff, int yoff, int gw, int gh, float adv,
                          const uint8_t *src_cov, int src_stride) {
  if (gw < 0 || gh < 0 || xoff < -32768 || xoff > 32767 ||
      yoff < -32768 || yoff > 32767 || gw > 32767 || gh > 32767) {
    return;
  }
  uint32_t need = (uint32_t)gw * (uint32_t)gh;
  if (need > hdr->pool_cap) return;

  uint8_t *base = (uint8_t *)hdr;
  ln_gcache_entry_t *entries = (ln_gcache_entry_t *)(base + hdr->entry_off);
  uint8_t *pool = base + hdr->pool_off;
  uint32_t mask = hdr->slot_count - 1u;
  uint32_t idx = gcache_hash(cp, px_bits, font_key, bold) & mask;

  int target = -1;
  for (uint32_t p = 0u; p < LN_GCACHE_MAX_PROBES; p++) {
    uint32_t s = (idx + p) & mask;
    if (!entries[s].occupied) {
      target = (int)s;
      break;
    }
  }
  if (target < 0 || hdr->pool_used + need > hdr->pool_cap) {
    gcache_reset_hdr(hdr);
    target = (int)idx;
  }

  uint32_t pix_off = hdr->pool_used;
  if (need > 0u) {
    uint8_t *dst = pool + pix_off;
    for (int by = 0; by < gh; by++) {
      const uint8_t *srow = src_cov + by * src_stride;
      uint8_t *drow = dst + by * gw;
      for (int bx = 0; bx < gw; bx++) drow[bx] = srow[bx];
    }
    hdr->pool_used += need;
  }

  ln_gcache_entry_t *e = &entries[target];
  e->cp = cp;
  e->px_bits = px_bits;
  e->font_key = font_key;
  e->bold = bold;
  e->occupied = 1u;
  e->rc_ok = 1u;
  e->xoff = (int16_t)xoff;
  e->yoff = (int16_t)yoff;
  e->gw = (int16_t)gw;
  e->gh = (int16_t)gh;
  e->adv = adv;
  e->pix_off = pix_off;
  e->reserved = 0u;
}

/* Draw one line of UTF-8 text at (x, top_y) with baseline computed from metrics. */
static void draw_text_line(ln_fb_ctx_t *ctx, const char *s, int len,
                           int x, int top_y, const ln_font_spec_t *sp,
                           uint32_t fg_argb, uint32_t bg_argb,
                           ln_fb_pxrect_t clip, uint16_t oid) {
  if (!s || len <= 0) return;
  const ln_ttf_font_t *pf = NULL, *ff = NULL;
  int sb = 0;
  pick_fonts(ctx, sp, &pf, &ff, &sb);
  uint8_t font_key = sp->mono ? (sp->bold ? 2u : 1u) : 0u;
  uint8_t bold_key = (uint8_t)(sb ? 1u : 0u);
  uint32_t px_bits = ln_float_bits(sp->px_size);
  ln_gcache_hdr_t *gcache = gcache_get_hdr(ctx);

  int asc = 0, desc = 0, gap = 0;
  ln_ttf_get_vmetrics(pf, sp->px_size, &asc, &desc, &gap);
  int lh = line_height_px(ctx, sp);
  int baseline_y = top_y + (lh - (asc - desc)) / 2 + asc;

  ln_fb_pxrect_t vp = { 0, 0, ctx->cfg.width_px, ctx->cfg.height_px };
  ln_fb_pxrect_t eff = rect_intersect(clip, vp);
  if (eff.w <= 0 || eff.h <= 0) return;

  float pen_x = (float)x;
  const char *p = s;
  const char *end = s + len;
  uint32_t prev = 0u;
  int W = ctx->cfg.width_px;

  while (p < end) {
    uint32_t cp = ln_utf8_next(&p, end);
    if (cp == 0u || ln_ttf_is_zero_width(cp) || cp == '\n' || cp == '\r') continue;
    float adv = 0.0f;
    int xoff = 0, yoff = 0, gw = 0, gh = 0;
    /* Apply kerning before placing glyph */
    float kern = 0.0f;
    if (prev != 0u && pf && pf->valid) {
      float with_k = ln_ttf_measure_char_f(pf, ff, cp, prev, sp->px_size, sb);
      float no_k = ln_ttf_measure_char_f(pf, ff, cp, 0u, sp->px_size, sb);
      kern = with_k - no_k;
    }
    pen_x += kern;

    int r = 0;
    const uint8_t *cov_base = NULL;
    int cov_stride = 0;
    const ln_gcache_entry_t *hit = gcache ? gcache_lookup(gcache, cp, px_bits, font_key, bold_key) : NULL;
    if (hit) {
      ctx->glyph_cache_hits++;
      r = hit->rc_ok ? 0 : -1;
      xoff = (int)hit->xoff;
      yoff = (int)hit->yoff;
      gw = (int)hit->gw;
      gh = (int)hit->gh;
      adv = hit->adv;
      if (gw > 0 && gh > 0) {
        cov_base = (const uint8_t *)gcache + gcache->pool_off + hit->pix_off;
        cov_stride = gw;
      }
    } else {
      ctx->glyph_cache_misses++;
      r = ln_ttf_rasterize_glyph(pf, ff, ctx->ttf_scratch, cp, sp->px_size, sb,
                                 ctx->ttf_scratch->cov_buf,
                                 LN_TTF_MAX_COV_DIM, LN_TTF_MAX_COV_DIM,
                                 &xoff, &yoff, &gw, &gh, &adv);
      cov_base = ctx->ttf_scratch->cov_buf;
      cov_stride = LN_TTF_MAX_COV_DIM;
      if (gcache && r == 0 && gw >= 0 && gh >= 0) {
        gcache_insert(gcache, cp, px_bits, font_key, bold_key,
                      xoff, yoff, gw, gh, adv,
                      ctx->ttf_scratch->cov_buf, LN_TTF_MAX_COV_DIM);
      }
    }

    if (r == 0 && gw > 0 && gh > 0 && cp != ' ' && cov_base) {
      int gx0 = ln_roundi(pen_x) + xoff;
      int gy0 = baseline_y + yoff;
      int ink_min_x = 0x7FFFFFFF, ink_min_y = 0x7FFFFFFF;
      int ink_max_x = -1, ink_max_y = -1;
      for (int by = 0; by < gh; by++) {
        int py = gy0 + by;
        if (py < eff.y || py >= eff.y + eff.h) continue;
        const uint8_t *cov_row = cov_base + by * cov_stride;
        uint32_t *fb_row = ctx->fb + py * W;
        uint16_t *ow_row = ctx->owner + py * W;
        for (int bx = 0; bx < gw; bx++) {
          uint8_t cov = cov_row[bx];
          if (cov == 0u) continue;
          int px = gx0 + bx;
          if (px < eff.x || px >= eff.x + eff.w) continue;
          fb_row[px] = blend_argb(fb_row[px], fg_argb, cov);
          if (oid != 0u) ow_row[px] = oid;
          if (cov >= 40u) {
            if (px < ink_min_x) ink_min_x = px;
            if (px > ink_max_x) ink_max_x = px;
            if (py < ink_min_y) ink_min_y = py;
            if (py > ink_max_y) ink_max_y = py;
          }
        }
      }
      if (ink_max_x >= ink_min_x && ink_max_y >= ink_min_y && oid != 0u) {
        record_glyph(ctx, oid, cp,
                     ink_min_x, ink_min_y,
                     ink_max_x - ink_min_x + 1,
                     ink_max_y - ink_min_y + 1,
                     fg_argb, bg_argb);
      }
    }
    pen_x += adv;
    prev = cp;
  }
}

static void draw_text_wrapped(ln_fb_ctx_t *ctx, const char *s, int x, int y, int max_w,
                              const ln_font_spec_t *sp, int centered, int right_align,
                              uint32_t fg_argb, uint32_t bg_argb,
                              ln_fb_pxrect_t clip, uint16_t oid,
                              int max_lines, int *out_h, int *out_trunc) {
  ln_line_t lines[32];
  int cap = max_lines > 0 && max_lines < 32 ? max_lines : 32;
  int trunc = 0;
  int nl = wrap_text(ctx, s, sp, max_w, lines, cap, &trunc);
  int lh = line_height_px(ctx, sp);
  int cy = y;
  for (int i = 0; i < nl; i++) {
    int lx = x;
    if (centered) lx = x + (max_w - lines[i].width_px) / 2;
    else if (right_align) lx = x + (max_w - lines[i].width_px);
    if (lx < x) lx = x;
    draw_text_line(ctx, s + lines[i].off, lines[i].len, lx, cy,
                   sp, fg_argb, bg_argb, clip, oid);
    cy += lh;
  }
  if (out_h) *out_h = nl * lh;
  if (out_trunc) *out_trunc = trunc;
}

/* ---------- Node table helpers ---------- */

typedef struct {
  int parent_node_idx;
  int wire_path[LN_FB_MAX_DEPTH];
  int wire_path_len;
  char container[LN_FB_MAX_HANDLE];
  char row_key[96];
  int in_scroll;
  int in_modal;
  int z;
  uint32_t bg_argb;
  ln_fb_pxrect_t clip;
  int is_list_cell;
} ln_emit_env_t;

static int alloc_node(ln_fb_ctx_t *ctx, const ln_emit_env_t *env,
                      int jid, const char *role, const char *label,
                      const char *value, ln_fb_pxrect_t frame_px,
                      int emits_owner) {
  if (ctx->node_count >= ctx->node_cap) return -1;
  int idx = ctx->node_count++;
  ln_fb_node_t *n = &ctx->nodes[idx];
  ln_zero(n, sizeof(*n));

  uint16_t oid = 0u;
  if (emits_owner && ctx->next_owner_id < 65000u) oid = ctx->next_owner_id++;
  n->owner_id = oid;
  ln_fmt_handle(n->handle, LN_FB_MAX_HANDLE, (uint32_t)(idx + 1));
  if (env->parent_node_idx >= 0 && env->parent_node_idx < ctx->node_count) {
    ln_copy_str(n->parent, LN_FB_MAX_HANDLE, ctx->nodes[env->parent_node_idx].handle);
  }
  n->parent_idx = env->parent_node_idx;
  ln_copy_str(n->role, (int)sizeof(n->role), role);
  ln_copy_str(n->label, LN_FB_MAX_LABEL, label ? label : "");
  ln_copy_str(n->value, LN_FB_MAX_TEXT, value ? value : "");
  ln_copy_str(n->container, LN_FB_MAX_HANDLE, env->container);

  const char *wire_id = jid >= 0 ? jget_str(ctx, jid, "id", "") : "";
  if (wire_id[0]) {
    ln_copy_str(n->id, (int)sizeof(n->id), wire_id);
    if (ln_starts_with(wire_id, "rowKey:")) {
      ln_copy_str(n->row_key, (int)sizeof(n->row_key), wire_id + 7);
    }
  }
  if (!n->row_key[0] && env->row_key[0]) {
    ln_copy_str(n->row_key, (int)sizeof(n->row_key), env->row_key);
  }

  n->enabled = 1;
  n->obscured = (uint8_t)(ctx->modal_active && !env->in_modal);
  n->in_modal = (uint8_t)env->in_modal;
  n->is_scroll_child = (uint8_t)env->in_scroll;
  n->is_row_container = (uint8_t)(env->is_list_cell || ln_streq(role, "row"));
  n->emits_owner = (uint8_t)(emits_owner ? 1 : 0);
  n->z = env->z;

  n->frame_px = frame_px;
  n->clip_px = rect_intersect(frame_px, env->clip);
  n->frame_pt = px_to_pt(ctx, frame_px);
  n->clip_frame_pt = px_to_pt(ctx, n->clip_px);

  if (env->wire_path_len > 0) {
    int plen = ln_mini(env->wire_path_len, LN_FB_MAX_DEPTH);
    for (int i = 0; i < plen; i++) n->wire_path[i] = env->wire_path[i];
    n->wire_path_len = plen;
  }

  if (n->is_scroll_child) {
    /* Only flag horizontal clipping on scrollable children. */
    if (frame_px.x < env->clip.x || frame_px.x + frame_px.w > env->clip.x + env->clip.w) {
      n->clipped = 1;
    }
  } else if (frame_px.w > 0 && frame_px.h > 0) {
    if (frame_px.x < env->clip.x || frame_px.y < env->clip.y ||
        frame_px.x + frame_px.w > env->clip.x + env->clip.w ||
        frame_px.y + frame_px.h > env->clip.y + env->clip.h) {
      n->clipped = 1;
    }
  }
  return idx;
}

static void add_action(ln_fb_node_t *n, const char *act) {
  if (!n || !act || n->action_count >= LN_FB_MAX_ACTIONS) return;
  ln_copy_str(n->actions[n->action_count++], 20, act);
}

static void set_node_colors(ln_fb_node_t *n, uint32_t fg, uint32_t bg) {
  n->fg_argb = fg;
  n->bg_argb = bg;
  n->contrast_x10 = ln_fb_contrast_x10(fg, bg);
}

static int path_equal(const int *a, int alen, const int *b, int blen) {
  if (alen != blen) return 0;
  for (int i = 0; i < alen; i++) {
    if (a[i] != b[i]) return 0;
  }
  return 1;
}

/* ---------- Decor parsing helper ---------- */

typedef struct {
  const char *tone;
  int mono;
  int badge;
  int centered;
  const char *symbol;
  int chevron;
  const char *swipe;
  int selected;
  int menu;
} ln_decor_t;

static ln_decor_t read_decor(const ln_fb_ctx_t *ctx, int jid) {
  ln_decor_t d;
  d.tone = "standard";
  d.mono = 0;
  d.badge = 0;
  d.centered = 0;
  d.symbol = "";
  d.chevron = 0;
  d.swipe = "none";
  d.selected = 0;
  d.menu = 0;
  int dec = jget(ctx, jid, "decor");
  if (dec < 0) return d;
  d.tone = jget_str(ctx, dec, "tone", "standard");
  d.mono = jget_bool(ctx, dec, "mono", 0);
  d.badge = jget_bool(ctx, dec, "badge", 0);
  d.centered = jget_bool(ctx, dec, "centered", 0);
  d.symbol = jget_str(ctx, dec, "symbol", "");
  d.chevron = jget_bool(ctx, dec, "chevron", 0);
  d.swipe = jget_str(ctx, dec, "swipe", "none");
  d.selected = jget_bool(ctx, dec, "selected", 0);
  d.menu = jget_bool(ctx, dec, "menu", 0);
  return d;
}

/* ---------- Deterministic QR module matrix ---------- */

static uint32_t qr_hash(const char *s, int x, int y) {
  uint32_t h = 2166136261u ^ ((uint32_t)x * 2654435761u) ^ ((uint32_t)y * 2246822519u);
  if (s) {
    for (int i = 0; s[i] != '\0'; i++) {
      h ^= (uint8_t)s[i];
      h *= 16777619u;
    }
  }
  return h;
}

static int qr_finder_at(int lx, int ly) {
  if (lx == 0 || lx == 6 || ly == 0 || ly == 6) return 1;
  if (lx >= 2 && lx <= 4 && ly >= 2 && ly <= 4) return 1;
  return 0;
}

static void draw_qr(ln_fb_ctx_t *ctx, const char *text, int x, int y, int size,
                    ln_fb_pxrect_t clip, uint16_t oid) {
  fill_round_rect(ctx, x, y, size, size, ctx->cfg.scale * 10.0f,
                  0xFFFFFFFFu, 0xFFCBD5E1u, ln_maxf(1.0f, ctx->cfg.scale * 0.6f), clip, oid);
  int quiet = ln_maxi(4, size / 14);
  int inner = size - quiet * 2;
  const int N = 21;
  int mod = inner / N;
  if (mod < 1) mod = 1;
  int ox = x + (size - mod * N) / 2;
  int oy = y + (size - mod * N) / 2;

  for (int my = 0; my < N; my++) {
    for (int mx = 0; mx < N; mx++) {
      int dark = 0;
      if (mx < 7 && my < 7) dark = qr_finder_at(mx, my);
      else if (mx >= N - 7 && my < 7) dark = qr_finder_at(mx - (N - 7), my);
      else if (mx < 7 && my >= N - 7) dark = qr_finder_at(mx, my - (N - 7));
      else if ((mx == 7 && my <= 7) || (my == 7 && mx <= 7) ||
               (mx == N - 8 && my <= 7) || (my == 7 && mx >= N - 8) ||
               (mx == 7 && my >= N - 8) || (my == N - 8 && mx <= 7)) dark = 0;
      else if (my == 6 || mx == 6) dark = ((mx + my) % 2 == 0);
      else dark = (qr_hash(text, mx, my) & 1u) != 0u;
      if (dark) {
        fill_rect(ctx, ox + mx * mod, oy + my * mod, mod, mod, 0xFF0F172Au, 255u, clip, oid);
      }
    }
  }
}

/* ---------- Measure & Render recursive engine ---------- */

static int measure_node(const ln_fb_ctx_t *ctx, int jid, int avail_w, int in_card);
static int render_node(ln_fb_ctx_t *ctx, const ln_palette_t *pal, const ln_emit_env_t *env,
                       int jid, int x, int y, int avail_w, int in_card, int dry_run);

static inline int pt(const ln_fb_ctx_t *ctx, float v) {
  return ln_roundi(v * ctx->cfg.scale);
}

static void find_modal_node(const ln_fb_ctx_t *ctx, int jid, const int *path, int plen,
                            int *out_jid, int *out_path, int *out_plen) {
  if (jid < 0 || *out_jid >= 0) return;
  const char *tag = jget_str(ctx, jid, "t", "");
  if (ln_streq(tag, "sheet") || ln_streq(tag, "alert")) {
    *out_jid = jid;
    *out_plen = plen;
    for (int i = 0; i < plen; i++) out_path[i] = path[i];
    return;
  }
  int kids = jget(ctx, jid, "c");
  int n = jarr_len(ctx, kids);
  for (int i = 0; i < n; i++) {
    int np[LN_FB_MAX_DEPTH];
    int nlen = plen;
    for (int k = 0; k < plen; k++) np[k] = path[k];
    if (nlen < LN_FB_MAX_DEPTH) np[nlen++] = i;
    find_modal_node(ctx, jarr_at(ctx, kids, i), np, nlen, out_jid, out_path, out_plen);
    if (*out_jid >= 0) return;
  }
}

static int find_node_by_path(const ln_fb_ctx_t *ctx, int jid,
                             const int *target, int tlen, int depth) {
  if (jid < 0) return -1;
  if (depth == tlen) return jid;
  int kids = jget(ctx, jid, "c");
  int ch = jarr_at(ctx, kids, target[depth]);
  if (ch < 0) return -1;
  return find_node_by_path(ctx, ch, target, tlen, depth + 1);
}

static int is_hidden_swipe_or_menu_btn(const ln_fb_ctx_t *ctx, int jid, int in_row) {
  if (!in_row) return 0;
  if (!ln_streq(jget_str(ctx, jid, "t", ""), "button")) return 0;
  ln_decor_t d = read_decor(ctx, jid);
  if (!ln_streq(d.swipe, "none") || d.menu) return 1;
  return 0;
}

static int button_natural_width(const ln_fb_ctx_t *ctx, int jid, int max_w) {
  const char *label = jget_str(ctx, jid, "label", "");
  const char *role = jget_str(ctx, jid, "role", "plain");
  ln_decor_t d = read_decor(ctx, jid);
  ln_font_spec_t sp = text_style_spec(ctx, "callout", d.mono);
  sp.bold = ln_streq(role, "primary") || ln_streq(role, "destructive") ||
            ln_streq(role, "secondary") || ln_streq(role, "cancel");
  int tw = measure_text_px(ctx, label, -1, &sp);
  int sym_w = d.symbol[0] ? pt(ctx, 22.0f) : 0;
  int pad_x = ln_streq(role, "plain") ? pt(ctx, 8.0f) : pt(ctx, 16.0f);
  int w = tw + sym_w + pad_x * 2;
  int min_w = pt(ctx, 44.0f);
  if (w < min_w) w = min_w;
  if (w > max_w) w = max_w;
  return w;
}

static int measure_node(const ln_fb_ctx_t *ctx, int jid, int avail_w, int in_card) {
  if (jid < 0) return 0;
  const char *tag = jget_str(ctx, jid, "t", "");
  if (ln_streq(tag, "spacer") || ln_streq(tag, "toolbar") ||
      ln_streq(tag, "sheet") || ln_streq(tag, "alert")) {
    return 0;
  }
  if (ln_streq(tag, "divider")) {
    return ln_maxi(1, pt(ctx, 1.0f));
  }
  if (ln_streq(tag, "text")) {
    const char *s = jget_str(ctx, jid, "s", "");
    const char *style = jget_str(ctx, jid, "style", "body");
    ln_decor_t d = read_decor(ctx, jid);
    ln_font_spec_t sp = text_style_spec(ctx, style, d.mono);
    int pad_x = d.badge ? pt(ctx, 20.0f) : 0;
    int pad_y = d.badge ? pt(ctx, 8.0f) : 0;
    ln_line_t lines[32];
    int tr = 0;
    int nl = wrap_text(ctx, s, &sp, ln_maxi(16, avail_w - pad_x), lines, 32, &tr);
    if (nl < 1) nl = 1;
    return nl * line_height_px(ctx, &sp) + pad_y;
  }
  if (ln_streq(tag, "button") || ln_streq(tag, "share") || ln_streq(tag, "link")) {
    return pt(ctx, 38.0f);
  }
  if (ln_streq(tag, "field")) {
    return pt(ctx, 40.0f);
  }
  if (ln_streq(tag, "input")) {
    const char *kind = jget_str(ctx, jid, "kind", "plain");
    const char *lbl = jget_str(ctx, jid, "label", "");
    int h = ln_streq(kind, "multiline") ? pt(ctx, 78.0f) : pt(ctx, 40.0f);
    if (lbl[0]) h += pt(ctx, 18.0f);
    return h;
  }
  if (ln_streq(tag, "toggle") || ln_streq(tag, "picker")) {
    return pt(ctx, 34.0f);
  }
  if (ln_streq(tag, "stepper")) {
    return pt(ctx, 36.0f);
  }
  if (ln_streq(tag, "labeled")) {
    const char *lbl = jget_str(ctx, jid, "label", "");
    const char *val = jget_str(ctx, jid, "value", "");
    ln_decor_t d = read_decor(ctx, jid);
    ln_font_spec_t sp = text_style_spec(ctx, "callout", d.mono);
    int lw = measure_text_px(ctx, lbl, -1, &sp);
    int max_vw = ln_maxi(pt(ctx, 64.0f), avail_w - lw - pt(ctx, 14.0f));
    ln_line_t lines[8];
    int tr = 0;
    int nl = val[0] ? wrap_text(ctx, val, &sp, max_vw, lines, 8, &tr) : 1;
    if (nl < 1) nl = 1;
    int h = nl * line_height_px(ctx, &sp) + pt(ctx, 4.0f);
    return ln_maxi(pt(ctx, 24.0f), h);
  }
  if (ln_streq(tag, "progress")) {
    const char *lbl = jget_str(ctx, jid, "label", "");
    return lbl[0] ? pt(ctx, 56.0f) : pt(ctx, 34.0f);
  }
  if (ln_streq(tag, "icon")) {
    return pt(ctx, 32.0f);
  }
  if (ln_streq(tag, "qr")) {
    return ln_mini(avail_w, pt(ctx, 210.0f));
  }
  if (ln_streq(tag, "page")) {
    return pt(ctx, 140.0f);
  }
  if (ln_streq(tag, "disclosure")) {
    int h = pt(ctx, 36.0f);
    if (jget_bool(ctx, jid, "expanded", 0)) {
      int kids = jget(ctx, jid, "c");
      int n = jarr_len(ctx, kids);
      for (int i = 0; i < n; i++) {
        int kh = measure_node(ctx, jarr_at(ctx, kids, i), avail_w - pt(ctx, 16.0f), in_card);
        if (kh > 0) h += pt(ctx, 8.0f) + kh;
      }
    }
    return h;
  }
  if (ln_streq(tag, "empty")) {
    int h = pt(ctx, 92.0f);
    int kids = jget(ctx, jid, "c");
    int n = jarr_len(ctx, kids);
    for (int i = 0; i < n; i++) {
      int kh = measure_node(ctx, jarr_at(ctx, kids, i), avail_w, 0);
      if (kh > 0) h += pt(ctx, 10.0f) + kh;
    }
    return h;
  }
  if (ln_streq(tag, "row")) {
    int kids = jget(ctx, jid, "c");
    int n = jarr_len(ctx, kids);
    int max_h = pt(ctx, 32.0f);
    int gap = pt(ctx, 8.0f);
    int vis_count = 0;
    int has_col = 0;
    for (int i = 0; i < n; i++) {
      int ch = jarr_at(ctx, kids, i);
      const char *ct = jget_str(ctx, ch, "t", "");
      if (ln_streq(ct, "spacer") || is_hidden_swipe_or_menu_btn(ctx, ch, 1)) continue;
      if (ln_streq(ct, "col")) has_col = 1;
      vis_count++;
    }
    int item_w = (vis_count > 0) ? ln_maxi(pt(ctx, 40.0f), (avail_w - gap * (vis_count - 1)) / vis_count) : avail_w;
    for (int i = 0; i < n; i++) {
      int ch = jarr_at(ctx, kids, i);
      const char *ct = jget_str(ctx, ch, "t", "");
      if (ln_streq(ct, "spacer") || is_hidden_swipe_or_menu_btn(ctx, ch, 1)) continue;
      int cw = has_col && ln_streq(ct, "col") ? ln_maxi(pt(ctx, 80.0f), avail_w - pt(ctx, 120.0f)) : item_w;
      int kh = measure_node(ctx, ch, cw, in_card);
      if (kh > max_h) max_h = kh;
    }
    return max_h;
  }
  if (ln_streq(tag, "col") || ln_streq(tag, "list")) {
    int kids = jget(ctx, jid, "c");
    int n = jarr_len(ctx, kids);
    int gap = ln_streq(tag, "list") ? pt(ctx, 16.0f) : pt(ctx, 4.0f);
    int h = 0;
    int first = 1;
    for (int i = 0; i < n; i++) {
      int kh = measure_node(ctx, jarr_at(ctx, kids, i), avail_w, in_card);
      if (kh <= 0) continue;
      if (!first) h += gap;
      h += kh;
      first = 0;
    }
    return h;
  }
  if (ln_streq(tag, "section")) {
    const char *hdr = jget_str(ctx, jid, "header", "");
    const char *ftr = jget_str(ctx, jid, "footer", "");
    int h = 0;
    if (hdr[0]) {
      ln_font_spec_t hsp = text_style_spec(ctx, "footnote", 0);
      hsp.bold = 1;
      h += line_height_px(ctx, &hsp) + pt(ctx, 8.0f);
    }
    int card_pad = pt(ctx, 14.0f);
    int inner_w = ln_maxi(pt(ctx, 40.0f), avail_w - card_pad * 2);
    int kids = jget(ctx, jid, "c");
    int n = jarr_len(ctx, kids);
    int card_h = card_pad * 2;
    int gap = pt(ctx, 12.0f);
    int first = 1;
    for (int i = 0; i < n; i++) {
      int kh = measure_node(ctx, jarr_at(ctx, kids, i), inner_w, 1);
      if (kh <= 0) continue;
      if (!first) card_h += gap;
      card_h += kh;
      first = 0;
    }
    h += card_h;
    if (ftr[0]) {
      ln_font_spec_t fsp = text_style_spec(ctx, "footnote", 0);
      ln_line_t lines[8];
      int tr = 0;
      int nl = wrap_text(ctx, ftr, &fsp, avail_w - pt(ctx, 8.0f), lines, 8, &tr);
      if (nl < 1) nl = 1;
      h += pt(ctx, 6.0f) + nl * line_height_px(ctx, &fsp);
    }
    return h;
  }
  if (ln_streq(tag, "screen") || ln_streq(tag, "tabs") || ln_streq(tag, "split")) {
    int kids = jget(ctx, jid, "c");
    int n = jarr_len(ctx, kids);
    int h = 0;
    for (int i = 0; i < n; i++) {
      h += measure_node(ctx, jarr_at(ctx, kids, i), avail_w, 0);
    }
    return h;
  }
  return pt(ctx, 28.0f);
}

static int render_node(ln_fb_ctx_t *ctx, const ln_palette_t *pal, const ln_emit_env_t *env,
                       int jid, int x, int y, int avail_w, int in_card, int dry_run) {
  if (jid < 0) return 0;
  const char *tag = jget_str(ctx, jid, "t", "");
  ln_decor_t dec = read_decor(ctx, jid);
  const char *wire_id = jget_str(ctx, jid, "id", "");

  ln_emit_env_t child_env = *env;
  if (wire_id[0] && ln_starts_with(wire_id, "rowKey:")) {
    ln_copy_str(child_env.row_key, (int)sizeof(child_env.row_key), wire_id + 7);
  }
  uint32_t bg = in_card ? pal->card : env->bg_argb;

  if (ln_streq(tag, "spacer") || ln_streq(tag, "toolbar") ||
      ln_streq(tag, "sheet") || ln_streq(tag, "alert")) {
    return 0;
  }

  /* ---- divider ---- */
  if (ln_streq(tag, "divider")) {
    int h = ln_maxi(1, pt(ctx, 1.0f));
    if (!dry_run) fill_rect(ctx, x, y, avail_w, h, pal->divider, 255u, env->clip, 0u);
    return h;
  }

  /* ---- text ---- */
  if (ln_streq(tag, "text")) {
    const char *s = jget_str(ctx, jid, "s", "");
    const char *style = jget_str(ctx, jid, "style", "body");
    ln_font_spec_t sp = text_style_spec(ctx, style, dec.mono);
    int pad_x = dec.badge ? pt(ctx, 10.0f) : 0;
    int pad_y = dec.badge ? pt(ctx, 4.0f) : 0;
    ln_line_t lines[32];
    int trunc = 0;
    int nl = wrap_text(ctx, s, &sp, ln_maxi(16, avail_w - pad_x * 2), lines, 32, &trunc);
    if (nl < 1) nl = 1;
    int lh = line_height_px(ctx, &sp);
    int h = nl * lh + pad_y * 2;
    if (dry_run) return h;

    uint32_t fg = tone_fg(pal, dec.tone, pal->text);
    uint32_t tbg = bg;
    int bx = x, bw = avail_w;
    if (dec.badge) {
      int max_lw = 0;
      for (int i = 0; i < nl; i++) if (lines[i].width_px > max_lw) max_lw = lines[i].width_px;
      bw = ln_mini(avail_w, max_lw + pad_x * 2);
      if (dec.centered) bx = x + (avail_w - bw) / 2;
      badge_colors(pal, dec.tone, &tbg, &fg);
    }
    ln_fb_pxrect_t fr = { bx, y, bw, h };
    const char *role = dec.badge ? "statusBadge" : "text";
    int ni = alloc_node(ctx, &child_env, jid, role, s, s, fr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    if (ni >= 0) {
      ctx->nodes[ni].is_text = 1;
      ctx->nodes[ni].truncated = (uint8_t)trunc;
      set_node_colors(&ctx->nodes[ni], fg, tbg);
    }
    if (dec.badge) {
      fill_round_rect(ctx, bx, y, bw, h, (float)h * 0.5f, tbg, 0u, 0.0f, env->clip, oid);
    } else if (oid != 0u) {
      stamp_owner_rect(ctx, fr, env->clip, oid);
    }
    int out_h = 0, out_tr = 0;
    draw_text_wrapped(ctx, s, bx + pad_x, y + pad_y, ln_maxi(8, bw - pad_x * 2),
                      &sp, dec.centered || dec.badge, 0, fg, tbg, env->clip, oid,
                      32, &out_h, &out_tr);
    return h;
  }

  /* ---- button / share / link ---- */
  if (ln_streq(tag, "button") || ln_streq(tag, "share") || ln_streq(tag, "link")) {
    const char *label = jget_str(ctx, jid, "label", "");
    const char *role = ln_streq(tag, "button") ? jget_str(ctx, jid, "role", "plain") : "plain";
    int enabled = ln_streq(tag, "button") ? jget_bool(ctx, jid, "enabled", 1) : 1;
    int h = pt(ctx, 38.0f);
    if (dry_run) return h;

    ln_font_spec_t sp = text_style_spec(ctx, "callout", dec.mono);
    int is_filled = ln_streq(role, "primary") || ln_streq(role, "destructive") ||
                    ln_streq(role, "secondary");
    sp.bold = is_filled || ln_streq(role, "cancel");

    uint32_t fill = 0u, brd = 0u, fg = pal->accent, contrast_bg = bg;
    float brd_w = 0.0f;
    if (!enabled) {
      if (is_filled) {
        fill = pal->disabled_bg;
        brd = pal->border;
        brd_w = ln_maxf(1.0f, ctx->cfg.scale * 0.5f);
        contrast_bg = fill;
      }
      fg = pal->disabled_text;
    } else if (ln_streq(role, "primary")) {
      fill = pal->primary; fg = pal->primary_text; contrast_bg = fill;
    } else if (ln_streq(role, "destructive")) {
      fill = pal->destructive; fg = pal->destructive_text; contrast_bg = fill;
    } else if (ln_streq(role, "secondary")) {
      fill = pal->secondary_btn; brd = pal->secondary_btn_border;
      brd_w = ln_maxf(1.0f, ctx->cfg.scale * 0.55f);
      fg = pal->secondary_btn_text; contrast_bg = fill;
    } else {
      fg = tone_fg(pal, dec.tone, pal->accent);
      if (ln_streq(role, "cancel")) fg = pal->accent;
      contrast_bg = bg;
    }

    ln_fb_pxrect_t fr = { x, y, avail_w, h };
    const char *prole = ln_streq(tag, "share") ? "share" :
                        (ln_streq(tag, "link") ? "link" : "button");
    int ni = alloc_node(ctx, &child_env, jid, prole, label, "", fr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    if (ni >= 0) {
      ctx->nodes[ni].enabled = (uint8_t)enabled;
      ctx->nodes[ni].is_interactive = 1;
      if (enabled) {
        add_action(&ctx->nodes[ni], "tap");
        add_action(&ctx->nodes[ni], "press");
      }
      set_node_colors(&ctx->nodes[ni], fg, contrast_bg);
    }

    if (is_filled) {
      fill_round_rect(ctx, x, y, avail_w, h, pt(ctx, 10.0f), fill, brd, brd_w, env->clip, oid);
    } else if (oid != 0u) {
      stamp_owner_rect(ctx, fr, env->clip, oid);
    }

    int sym_w = dec.symbol[0] ? pt(ctx, 20.0f) : 0;
    int chev_w = dec.chevron ? pt(ctx, 16.0f) : 0;
    int tw = measure_text_px(ctx, label, -1, &sp);
    int tx = x + (avail_w - (tw + sym_w)) / 2 + sym_w;
    if (!is_filled && dec.chevron) tx = x + pt(ctx, 4.0f) + sym_w;
    if (tx < x + pt(ctx, 6.0f) + sym_w) tx = x + pt(ctx, 6.0f) + sym_w;
    int max_tw = ln_maxi(8, avail_w - pt(ctx, 12.0f) - sym_w - chev_w);
    if (tw > max_tw && ni >= 0) ctx->nodes[ni].truncated = 1;

    if (dec.symbol[0]) {
      draw_symbol(ctx, dec.symbol, tx - pt(ctx, 11.0f), y + h / 2, pt(ctx, 15.0f), fg, env->clip, oid);
    }
    int lh = line_height_px(ctx, &sp);
    draw_text_line(ctx, label, ln_strlen(label), tx, y + (h - lh) / 2,
                   &sp, fg, contrast_bg, rect_intersect(env->clip, fr), oid);
    if (dec.chevron) {
      draw_symbol(ctx, "chevron.right", x + avail_w - pt(ctx, 10.0f), y + h / 2,
                  pt(ctx, 13.0f), pal->secondary, env->clip, oid);
    }
    return h;
  }

  /* ---- field / input ---- */
  if (ln_streq(tag, "field") || ln_streq(tag, "input")) {
    int is_input = ln_streq(tag, "input");
    const char *kind = is_input ? jget_str(ctx, jid, "kind", "plain") : "plain";
    const char *label = is_input ? jget_str(ctx, jid, "label", "") : "";
    const char *ph = jget_str(ctx, jid, "placeholder", "");
    const char *val = jget_str(ctx, jid, "value", "");
    int submits = jget_bool(ctx, jid, "submits", 0);
    int is_secure = ln_streq(kind, "secure");
    int is_multi = ln_streq(kind, "multiline");
    int lbl_h = (is_input && label[0]) ? pt(ctx, 18.0f) : 0;
    int box_h = is_multi ? pt(ctx, 78.0f) : pt(ctx, 40.0f);
    int total_h = lbl_h + box_h;
    if (dry_run) return total_h;

    int focused = ctx->has_focus && path_equal(ctx->focus_path, ctx->focus_path_len,
                                               child_env.wire_path, child_env.wire_path_len);

    if (lbl_h > 0) {
      ln_font_spec_t lsp = text_style_spec(ctx, "footnote", 0);
      lsp.bold = 1;
      draw_text_line(ctx, label, ln_strlen(label), x + pt(ctx, 2.0f), y,
                     &lsp, pal->secondary, bg, env->clip, 0u);
    }

    int by = y + lbl_h;
    ln_fb_pxrect_t fr = { x, by, avail_w, box_h };
    const char *role = is_secure ? "secureField" : (is_multi ? "textArea" : "field");
    const char *a11y_lbl = label[0] ? label : ph;

    char masked[LN_FB_MAX_TEXT];
    char a11y_val[LN_FB_MAX_TEXT];
    if (is_secure) {
      int nchars = 0;
      const char *p = val, *end = val + ln_strlen(val);
      while (p < end) {
        uint32_t cp = ln_utf8_next(&p, end);
        if (cp != 0u) nchars++;
      }
      int mp = 0;
      for (int i = 0; i < nchars && mp < LN_FB_MAX_TEXT - 4; i++) {
        /* UTF-8 bullet U+2022 */
        masked[mp++] = (char)0xE2; masked[mp++] = (char)0x80; masked[mp++] = (char)0xA2;
      }
      masked[mp] = '\0';
      a11y_val[0] = '\0';
      ln_append_str(a11y_val, (int)sizeof(a11y_val), "length:");
      ln_append_int(a11y_val, (int)sizeof(a11y_val), nchars);
    } else {
      ln_copy_str(masked, (int)sizeof(masked), val);
      ln_copy_str(a11y_val, (int)sizeof(a11y_val), val);
    }

    int showing_ph = (val[0] == '\0' && ph[0] != '\0');
    int ni = alloc_node(ctx, &child_env, jid, role, a11y_lbl, a11y_val, fr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    uint32_t fg = showing_ph ? pal->placeholder : pal->text;
    uint32_t brd = focused ? pal->accent : pal->border;
    float brd_w = focused ? ln_maxf(2.0f, ctx->cfg.scale * 1.1f) : ln_maxf(1.0f, ctx->cfg.scale * 0.55f);
    if (ni >= 0) {
      ctx->nodes[ni].is_interactive = 1;
      ctx->nodes[ni].focused = (uint8_t)focused;
      ctx->nodes[ni].accepts_submit = (uint8_t)submits;
      ctx->nodes[ni].has_placeholder = (uint8_t)(ph[0] ? 1 : 0);
      ctx->nodes[ni].is_placeholder = (uint8_t)showing_ph;
      ln_copy_str(ctx->nodes[ni].placeholder, LN_FB_MAX_LABEL, ph);
      add_action(&ctx->nodes[ni], "tap");
      add_action(&ctx->nodes[ni], "focus");
      add_action(&ctx->nodes[ni], "type");
      set_node_colors(&ctx->nodes[ni], fg, pal->input_bg);
    }
    fill_round_rect(ctx, x, by, avail_w, box_h, pt(ctx, 10.0f),
                    pal->input_bg, brd, brd_w, env->clip, oid);
    ln_font_spec_t sp = text_style_spec(ctx, "callout", dec.mono);
    int pad_x = pt(ctx, 12.0f);
    int lh = line_height_px(ctx, &sp);
    const char *shown = showing_ph ? ph : masked;
    if (is_multi) {
      int oh = 0, tr = 0;
      draw_text_wrapped(ctx, shown, x + pad_x, by + pt(ctx, 8.0f),
                        ln_maxi(8, avail_w - pad_x * 2), &sp, 0, 0, fg, pal->input_bg,
                        rect_intersect(env->clip, fr), oid, 4, &oh, &tr);
    } else {
      draw_text_line(ctx, shown, ln_strlen(shown), x + pad_x, by + (box_h - lh) / 2,
                     &sp, fg, pal->input_bg, rect_intersect(env->clip, fr), oid);
    }
    return total_h;
  }

  /* ---- toggle ---- */
  if (ln_streq(tag, "toggle")) {
    const char *label = jget_str(ctx, jid, "label", "");
    int on = jget_bool(ctx, jid, "on", 0);
    int h = pt(ctx, 34.0f);
    if (dry_run) return h;

    ln_fb_pxrect_t fr = { x, y, avail_w, h };
    int ni = alloc_node(ctx, &child_env, jid, "toggle", label, on ? "1" : "0", fr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    if (ni >= 0) {
      ctx->nodes[ni].is_interactive = 1;
      ctx->nodes[ni].toggle_on = (uint8_t)on;
      add_action(&ctx->nodes[ni], "toggle");
      add_action(&ctx->nodes[ni], "tap");
      set_node_colors(&ctx->nodes[ni], pal->text, bg);
    }
    if (oid != 0u) stamp_owner_rect(ctx, fr, env->clip, oid);

    ln_font_spec_t sp = text_style_spec(ctx, "callout", 0);
    int lh = line_height_px(ctx, &sp);
    draw_text_line(ctx, label, ln_strlen(label), x, y + (h - lh) / 2,
                   &sp, pal->text, bg, env->clip, oid);

    /* Crisp pill toggle switch */
    int sw_w = pt(ctx, 48.0f);
    int sw_h = pt(ctx, 27.0f);
    int sw_x = x + avail_w - sw_w;
    int sw_y = y + (h - sw_h) / 2;
    uint32_t track = on ? pal->toggle_on : pal->toggle_off;
    uint32_t tbrd = on ? 0u : pal->border;
    fill_round_rect(ctx, sw_x, sw_y, sw_w, sw_h, (float)sw_h * 0.5f,
                    track, tbrd, on ? 0.0f : ln_maxf(1.0f, ctx->cfg.scale * 0.5f), env->clip, oid);
    float thumb_r = (float)sw_h * 0.5f - ln_maxf(2.0f, ctx->cfg.scale * 2.2f);
    float thumb_cx = on ? ((float)(sw_x + sw_w) - (float)sw_h * 0.5f)
                        : ((float)sw_x + (float)sw_h * 0.5f);
    fill_circle(ctx, thumb_cx, (float)sw_y + (float)sw_h * 0.5f, thumb_r,
                pal->toggle_thumb, env->clip, oid);
    return h;
  }

  /* ---- labeled ---- */
  if (ln_streq(tag, "labeled")) {
    const char *label = jget_str(ctx, jid, "label", "");
    const char *value = jget_str(ctx, jid, "value", "");
    ln_font_spec_t lsp = text_style_spec(ctx, "callout", 0);
    ln_font_spec_t vsp = text_style_spec(ctx, "callout", dec.mono);
    int sym_w = dec.symbol[0] ? pt(ctx, 20.0f) : 0;
    int lw = measure_text_px(ctx, label, -1, &lsp);
    int max_vw = ln_maxi(pt(ctx, 60.0f), avail_w - sym_w - lw - pt(ctx, 12.0f));
    ln_line_t lines[8];
    int trunc = 0;
    int nl = value[0] ? wrap_text(ctx, value, &vsp, max_vw, lines, 8, &trunc) : 1;
    if (nl < 1) nl = 1;
    int lh = line_height_px(ctx, &vsp);
    int h = ln_maxi(pt(ctx, 24.0f), nl * lh + pt(ctx, 4.0f));
    if (dry_run) return h;

    uint32_t vfg = tone_fg(pal, dec.tone, pal->secondary);
    uint32_t vbg = bg;
    if (dec.badge) badge_colors(pal, dec.tone, &vbg, &vfg);

    ln_fb_pxrect_t fr = { x, y, avail_w, h };
    int ni = alloc_node(ctx, &child_env, jid, "labeled", label, value, fr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    if (ni >= 0) {
      ctx->nodes[ni].is_text = 1;
      ctx->nodes[ni].truncated = (uint8_t)trunc;
      set_node_colors(&ctx->nodes[ni], vfg, vbg);
    }
    if (oid != 0u) stamp_owner_rect(ctx, fr, env->clip, oid);
    if (dec.symbol[0]) {
      draw_symbol(ctx, dec.symbol, x + pt(ctx, 8.0f), y + h / 2, pt(ctx, 15.0f), pal->accent, env->clip, oid);
    }
    int llh = line_height_px(ctx, &lsp);
    draw_text_line(ctx, label, ln_strlen(label), x + sym_w, y + (pt(ctx, 24.0f) - llh) / 2,
                   &lsp, pal->text, bg, env->clip, oid);
    if (value[0]) {
      int vx = x + avail_w - max_vw;
      int oh = 0, otr = 0;
      if (dec.badge) {
        int bw = ln_mini(max_vw, measure_text_px(ctx, value, -1, &vsp) + pt(ctx, 16.0f));
        int bx = x + avail_w - bw;
        fill_round_rect(ctx, bx, y + (h - (lh + pt(ctx, 6.0f))) / 2,
                        bw, lh + pt(ctx, 6.0f), (float)(lh + pt(ctx, 6.0f)) * 0.5f,
                        vbg, 0u, 0.0f, env->clip, oid);
        draw_text_line(ctx, value, ln_strlen(value), bx + pt(ctx, 8.0f), y + (h - lh) / 2,
                       &vsp, vfg, vbg, env->clip, oid);
      } else {
        draw_text_wrapped(ctx, value, vx, y + (h - nl * lh) / 2, max_vw,
                          &vsp, 0, 1, vfg, bg, env->clip, oid, 8, &oh, &otr);
      }
    }
    return h;
  }

  /* ---- picker ---- */
  if (ln_streq(tag, "picker")) {
    const char *label = jget_str(ctx, jid, "label", "");
    int opts = jget(ctx, jid, "options");
    int nopts = jarr_len(ctx, opts);
    int sel = jget_int(ctx, jid, "selected", 0);
    const char *chosen = (sel >= 0 && sel < nopts) ? jstr_ptr(ctx, jarr_at(ctx, opts, sel)) : "";
    int h = pt(ctx, 34.0f);
    if (dry_run) return h;

    ln_fb_pxrect_t fr = { x, y, avail_w, h };
    int ni = alloc_node(ctx, &child_env, jid, "picker", label, chosen, fr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    if (ni >= 0) {
      ctx->nodes[ni].is_interactive = 1;
      ctx->nodes[ni].option_count = ln_mini(nopts, LN_FB_MAX_OPTIONS);
      ctx->nodes[ni].option_selected = sel;
      for (int i = 0; i < ctx->nodes[ni].option_count; i++) {
        ln_copy_str(ctx->nodes[ni].options[i], 48, jstr_ptr(ctx, jarr_at(ctx, opts, i)));
      }
      add_action(&ctx->nodes[ni], "tap");
      add_action(&ctx->nodes[ni], "select");
      set_node_colors(&ctx->nodes[ni], pal->accent, bg);
    }
    if (oid != 0u) stamp_owner_rect(ctx, fr, env->clip, oid);
    ln_font_spec_t sp = text_style_spec(ctx, "callout", 0);
    int lh = line_height_px(ctx, &sp);
    draw_text_line(ctx, label, ln_strlen(label), x, y + (h - lh) / 2,
                   &sp, pal->text, bg, env->clip, oid);
    int cw = measure_text_px(ctx, chosen, -1, &sp);
    draw_text_line(ctx, chosen, ln_strlen(chosen), x + avail_w - cw - pt(ctx, 18.0f),
                   y + (h - lh) / 2, &sp, pal->accent, bg, env->clip, oid);
    draw_symbol(ctx, "chevron.up.chevron.down", x + avail_w - pt(ctx, 8.0f), y + h / 2,
                pt(ctx, 13.0f), pal->accent, env->clip, oid);
    return h;
  }

  /* ---- stepper ---- */
  if (ln_streq(tag, "stepper")) {
    const char *label = jget_str(ctx, jid, "label", "");
    int val = jget_int(ctx, jid, "value", 0);
    int lo = jget_int(ctx, jid, "lo", 0);
    int hi = ln_maxi(lo, jget_int(ctx, jid, "hi", 10));
    const char *detail = jget_str(ctx, jid, "detail", "");
    int h = pt(ctx, 36.0f);
    if (dry_run) return h;

    char val_str[64];
    val_str[0] = '\0';
    if (detail[0]) ln_copy_str(val_str, (int)sizeof(val_str), detail);
    else ln_append_int(val_str, (int)sizeof(val_str), val);

    ln_fb_pxrect_t fr = { x, y, avail_w, h };
    int ni = alloc_node(ctx, &child_env, jid, "stepper", label, val_str, fr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    int pill_w = pt(ctx, 86.0f);
    int pill_h = pt(ctx, 30.0f);
    int px0 = x + avail_w - pill_w;
    int py0 = y + (h - pill_h) / 2;
    if (ni >= 0) {
      ctx->nodes[ni].is_interactive = 1;
      ctx->nodes[ni].stepper_val = val;
      ctx->nodes[ni].stepper_lo = lo;
      ctx->nodes[ni].stepper_hi = hi;
      ctx->nodes[ni].has_stepper_rects = 1;
      ctx->nodes[ni].stepper_minus_px = (ln_fb_pxrect_t){ px0, py0, pill_w / 2, pill_h };
      ctx->nodes[ni].stepper_plus_px = (ln_fb_pxrect_t){ px0 + pill_w / 2, py0, pill_w - pill_w / 2, pill_h };
      add_action(&ctx->nodes[ni], "tap");
      add_action(&ctx->nodes[ni], "select");
      set_node_colors(&ctx->nodes[ni], pal->secondary_btn_text, pal->secondary_btn);
    }
    if (oid != 0u) stamp_owner_rect(ctx, fr, env->clip, oid);
    ln_font_spec_t sp = text_style_spec(ctx, "callout", 0);
    int lh = line_height_px(ctx, &sp);
    draw_text_line(ctx, label, ln_strlen(label), x, y + (h - lh) / 2,
                   &sp, pal->text, bg, env->clip, oid);
    int vw = measure_text_px(ctx, val_str, -1, &sp);
    draw_text_line(ctx, val_str, ln_strlen(val_str), px0 - vw - pt(ctx, 10.0f),
                   y + (h - lh) / 2, &sp, pal->secondary, bg, env->clip, oid);
    fill_round_rect(ctx, px0, py0, pill_w, pill_h, pt(ctx, 8.0f),
                    pal->secondary_btn, pal->secondary_btn_border,
                    ln_maxf(1.0f, ctx->cfg.scale * 0.5f), env->clip, oid);
    fill_rect(ctx, px0 + pill_w / 2, py0 + pt(ctx, 5.0f), ln_maxi(1, pt(ctx, 1.0f)),
              pill_h - pt(ctx, 10.0f), pal->border, 255u, env->clip, oid);
    ln_font_spec_t bsp = text_style_spec(ctx, "title3", 0);
    int blh = line_height_px(ctx, &bsp);
    draw_text_line(ctx, "\xE2\x88\x92", 3, px0 + pill_w / 4 - pt(ctx, 5.0f),
                   py0 + (pill_h - blh) / 2, &bsp, pal->secondary_btn_text,
                   pal->secondary_btn, env->clip, oid);
    draw_text_line(ctx, "+", 1, px0 + (3 * pill_w) / 4 - pt(ctx, 5.0f),
                   py0 + (pill_h - blh) / 2, &bsp, pal->secondary_btn_text,
                   pal->secondary_btn, env->clip, oid);
    return h;
  }

  /* ---- disclosure ---- */
  if (ln_streq(tag, "disclosure")) {
    const char *title = jget_str(ctx, jid, "title", "");
    int expanded = jget_bool(ctx, jid, "expanded", 0);
    int hdr_h = pt(ctx, 36.0f);
    if (!dry_run) {
      ln_fb_pxrect_t fr = { x, y, avail_w, hdr_h };
      int ni = alloc_node(ctx, &child_env, jid, "disclosure", title,
                          expanded ? "expanded" : "collapsed", fr, 1);
      uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
      if (ni >= 0) {
        ctx->nodes[ni].is_interactive = 1;
        ctx->nodes[ni].expanded = (uint8_t)expanded;
        add_action(&ctx->nodes[ni], "tap");
        add_action(&ctx->nodes[ni], "toggle");
        set_node_colors(&ctx->nodes[ni], pal->text, bg);
        child_env.parent_node_idx = ni;
      }
      if (oid != 0u) stamp_owner_rect(ctx, fr, env->clip, oid);
      ln_font_spec_t sp = text_style_spec(ctx, "headline", 0);
      int lh = line_height_px(ctx, &sp);
      draw_text_line(ctx, title, ln_strlen(title), x, y + (hdr_h - lh) / 2,
                     &sp, pal->text, bg, env->clip, oid);
      draw_symbol(ctx, expanded ? "chevron.down" : "chevron.right",
                  x + avail_w - pt(ctx, 10.0f), y + hdr_h / 2, pt(ctx, 13.0f),
                  pal->accent, env->clip, oid);
    }
    int total_h = hdr_h;
    if (expanded) {
      int kids = jget(ctx, jid, "c");
      int n = jarr_len(ctx, kids);
      for (int i = 0; i < n; i++) {
        ln_emit_env_t ke = child_env;
        if (ke.wire_path_len < LN_FB_MAX_DEPTH) ke.wire_path[ke.wire_path_len++] = i;
        int kh = render_node(ctx, pal, &ke, jarr_at(ctx, kids, i),
                             x + pt(ctx, 16.0f), y + total_h + pt(ctx, 8.0f),
                             avail_w - pt(ctx, 16.0f), in_card, dry_run);
        if (kh > 0) total_h += pt(ctx, 8.0f) + kh;
      }
    }
    return total_h;
  }

  /* ---- progress ---- */
  if (ln_streq(tag, "progress")) {
    const char *label = jget_str(ctx, jid, "label", "");
    int h = label[0] ? pt(ctx, 56.0f) : pt(ctx, 34.0f);
    if (dry_run) return h;
    ln_fb_pxrect_t fr = { x, y, avail_w, h };
    int ni = alloc_node(ctx, &child_env, jid, "progress", label, "", fr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    if (ni >= 0) set_node_colors(&ctx->nodes[ni], pal->secondary, bg);
    if (oid != 0u) stamp_owner_rect(ctx, fr, env->clip, oid);
    int bar_w = ln_mini(avail_w, pt(ctx, 180.0f));
    int bar_h = pt(ctx, 6.0f);
    int bx = x + (avail_w - bar_w) / 2;
    int by = y + pt(ctx, 10.0f);
    fill_round_rect(ctx, bx, by, bar_w, bar_h, (float)bar_h * 0.5f,
                    pal->elevated, 0u, 0.0f, env->clip, oid);
    fill_round_rect(ctx, bx, by, bar_w / 2, bar_h, (float)bar_h * 0.5f,
                    pal->accent, 0u, 0.0f, env->clip, oid);
    if (label[0]) {
      ln_font_spec_t sp = text_style_spec(ctx, "footnote", 0);
      int lh = line_height_px(ctx, &sp);
      int lw = measure_text_px(ctx, label, -1, &sp);
      draw_text_line(ctx, label, ln_strlen(label), x + (avail_w - lw) / 2,
                     by + bar_h + pt(ctx, 10.0f), &sp, pal->secondary, bg, env->clip, oid);
      (void)lh;
    }
    return h;
  }

  /* ---- icon ---- */
  if (ln_streq(tag, "icon")) {
    const char *name = jget_str(ctx, jid, "name", "");
    int h = pt(ctx, 32.0f);
    if (dry_run) return h;
    ln_fb_pxrect_t fr = { x, y, pt(ctx, 32.0f), h };
    int ni = alloc_node(ctx, &child_env, jid, "icon", name, "", fr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    uint32_t fg = tone_fg(pal, dec.tone, pal->text);
    if (ni >= 0) set_node_colors(&ctx->nodes[ni], fg, bg);
    draw_symbol(ctx, name, x + pt(ctx, 16.0f), y + h / 2, pt(ctx, 22.0f), fg, env->clip, oid);
    return h;
  }

  /* ---- qr ---- */
  if (ln_streq(tag, "qr")) {
    const char *text = jget_str(ctx, jid, "text", "");
    int sz = ln_mini(avail_w, pt(ctx, 210.0f));
    if (dry_run) return sz;
    int qx = x + (avail_w - sz) / 2;
    ln_fb_pxrect_t fr = { qx, y, sz, sz };
    int ni = alloc_node(ctx, &child_env, jid, "qr", "QR code", text, fr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    draw_qr(ctx, text, qx, y, sz, env->clip, oid);
    return sz;
  }

  /* ---- page ---- */
  if (ln_streq(tag, "page")) {
    const char *path = jget_str(ctx, jid, "path", "");
    int h = pt(ctx, 140.0f);
    if (dry_run) return h;
    ln_fb_pxrect_t fr = { x, y, avail_w, h };
    int ni = alloc_node(ctx, &child_env, jid, "group", path, path, fr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    fill_round_rect(ctx, x, y, avail_w, h, pt(ctx, 12.0f), pal->card, pal->border,
                    ln_maxf(1.0f, ctx->cfg.scale * 0.5f), env->clip, oid);
    ln_font_spec_t sp = text_style_spec(ctx, "callout", 1);
    draw_text_line(ctx, path, ln_strlen(path), x + pt(ctx, 14.0f), y + pt(ctx, 14.0f),
                   &sp, pal->secondary, pal->card, env->clip, oid);
    return h;
  }

  /* ---- empty ---- */
  if (ln_streq(tag, "empty")) {
    const char *title = jget_str(ctx, jid, "title", "");
    const char *icon = jget_str(ctx, jid, "icon", "");
    const char *msg = jget_str(ctx, jid, "message", "");
    int h = pt(ctx, 92.0f);
    if (!dry_run) {
      ln_fb_pxrect_t fr = { x, y, avail_w, h };
      int ni = alloc_node(ctx, &child_env, jid, "empty", title, msg, fr, 1);
      uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
      if (oid != 0u) stamp_owner_rect(ctx, fr, env->clip, oid);
      if (icon[0]) draw_symbol(ctx, icon, x + avail_w / 2, y + pt(ctx, 20.0f),
                               pt(ctx, 28.0f), pal->secondary, env->clip, oid);
      ln_font_spec_t tsp = text_style_spec(ctx, "title3", 0);
      int tw = measure_text_px(ctx, title, -1, &tsp);
      draw_text_line(ctx, title, ln_strlen(title), x + (avail_w - tw) / 2, y + pt(ctx, 42.0f),
                     &tsp, pal->text, bg, env->clip, oid);
      if (msg[0]) {
        ln_font_spec_t msp = text_style_spec(ctx, "footnote", 0);
        int mw = measure_text_px(ctx, msg, -1, &msp);
        draw_text_line(ctx, msg, ln_strlen(msg), x + (avail_w - mw) / 2, y + pt(ctx, 68.0f),
                       &msp, pal->secondary, bg, env->clip, oid);
      }
      if (ni >= 0) child_env.parent_node_idx = ni;
    }
    int kids = jget(ctx, jid, "c");
    int n = jarr_len(ctx, kids);
    for (int i = 0; i < n; i++) {
      ln_emit_env_t ke = child_env;
      if (ke.wire_path_len < LN_FB_MAX_DEPTH) ke.wire_path[ke.wire_path_len++] = i;
      int kh = render_node(ctx, pal, &ke, jarr_at(ctx, kids, i),
                           x, y + h + pt(ctx, 10.0f), avail_w, 0, dry_run);
      if (kh > 0) h += pt(ctx, 10.0f) + kh;
    }
    return h;
  }

  /* ---- row ---- */
  if (ln_streq(tag, "row")) {
    int kids = jget(ctx, jid, "c");
    int n = jarr_len(ctx, kids);
    int gap = pt(ctx, 8.0f);
    int spacer_count = 0;
    int vis_count = 0;
    int fixed_total = 0;
    int has_flex = 0;
    int child_w[32];
    int child_h[32];
    int is_spacer[32];
    int is_skip[32];
    int count = ln_mini(n, 32);

    for (int i = 0; i < count; i++) {
      int ch = jarr_at(ctx, kids, i);
      const char *ct = jget_str(ctx, ch, "t", "");
      is_spacer[i] = ln_streq(ct, "spacer");
      is_skip[i] = is_hidden_swipe_or_menu_btn(ctx, ch, 1);
      child_w[i] = 0;
      child_h[i] = 0;
      if (is_skip[i]) continue;
      if (is_spacer[i]) { spacer_count++; continue; }
      vis_count++;
      if (ln_streq(ct, "col") || ln_streq(ct, "list")) has_flex = 1;
    }

    int row_h = pt(ctx, 32.0f);
    if (vis_count == 0) return row_h;

    if (spacer_count == 0 && !has_flex) {
      /* Even grid split (ideal for 3x4 PIN/dialer keypads & side-by-side buttons). */
      int gaps = gap * (vis_count - 1);
      int eq_w = ln_maxi(pt(ctx, 24.0f), (avail_w - gaps) / vis_count);
      int rem = avail_w - gaps - eq_w * vis_count;
      int seen = 0;
      for (int i = 0; i < count; i++) {
        if (is_skip[i] || is_spacer[i]) continue;
        child_w[i] = eq_w + (seen < rem ? 1 : 0);
        seen++;
        child_h[i] = measure_node(ctx, jarr_at(ctx, kids, i), child_w[i], in_card);
        if (child_h[i] > row_h) row_h = child_h[i];
      }
    } else {
      /* Intrinsic sizing for controls, remaining width split across spacers / flex cols. */
      int total_gaps = gap * ln_maxi(0, vis_count - 1);
      int flex_indices[32];
      int nflex = 0;
      for (int i = 0; i < count; i++) {
        if (is_skip[i] || is_spacer[i]) continue;
        int ch = jarr_at(ctx, kids, i);
        const char *ct = jget_str(ctx, ch, "t", "");
        if (ln_streq(ct, "col") || ln_streq(ct, "list")) {
          flex_indices[nflex++] = i;
        } else if (ln_streq(ct, "button") || ln_streq(ct, "share") || ln_streq(ct, "link")) {
          child_w[i] = button_natural_width(ctx, ch, avail_w);
        } else if (ln_streq(ct, "text")) {
          const char *s = jget_str(ctx, ch, "s", "");
          const char *st = jget_str(ctx, ch, "style", "body");
          ln_decor_t cd = read_decor(ctx, ch);
          ln_font_spec_t sp = text_style_spec(ctx, st, cd.mono);
          int tw = measure_text_px(ctx, s, -1, &sp) + (cd.badge ? pt(ctx, 22.0f) : pt(ctx, 4.0f));
          child_w[i] = ln_mini(avail_w, ln_maxi(pt(ctx, 24.0f), tw));
        } else if (ln_streq(ct, "icon")) {
          child_w[i] = pt(ctx, 32.0f);
        } else {
          child_w[i] = ln_mini(avail_w, pt(ctx, 120.0f));
        }
        fixed_total += child_w[i];
      }
      int leftover = avail_w - total_gaps - fixed_total;
      if (nflex > 0) {
        int fw = ln_maxi(pt(ctx, 64.0f), leftover / nflex);
        for (int k = 0; k < nflex; k++) child_w[flex_indices[k]] = fw;
        leftover -= fw * nflex;
      } else if (leftover < 0 && vis_count > 0) {
        /* Proportionally shrink widest items so nothing overflows horizontally. */
        int avail_items = ln_maxi(pt(ctx, 24.0f) * vis_count, avail_w - total_gaps);
        for (int i = 0; i < count; i++) {
          if (is_skip[i] || is_spacer[i]) continue;
          child_w[i] = ln_maxi(pt(ctx, 20.0f), (child_w[i] * avail_items) / ln_maxi(1, fixed_total));
        }
        leftover = 0;
      }
      for (int i = 0; i < count; i++) {
        if (is_skip[i] || is_spacer[i]) continue;
        child_h[i] = measure_node(ctx, jarr_at(ctx, kids, i), child_w[i], in_card);
        if (child_h[i] > row_h) row_h = child_h[i];
      }
      if (spacer_count > 0 && leftover > 0) {
        int sw = leftover / spacer_count;
        for (int i = 0; i < count; i++) {
          if (is_spacer[i]) child_w[i] = sw;
        }
      }
    }

    if (dry_run) return row_h;

    ln_fb_pxrect_t rfr = { x, y, avail_w, row_h };
    int rni = alloc_node(ctx, &child_env, jid, "row", "", "", rfr, 0);
    if (rni >= 0) {
      ctx->nodes[rni].is_row_container = 1;
      ctx->nodes[rni].selected = (uint8_t)dec.selected;
      child_env.parent_node_idx = rni;
      if (dec.selected) {
        fill_round_rect(ctx, x - pt(ctx, 4.0f), y - pt(ctx, 2.0f),
                        avail_w + pt(ctx, 8.0f), row_h + pt(ctx, 4.0f),
                        pt(ctx, 8.0f), pal->row_sel, 0u, 0.0f, env->clip, 0u);
        child_env.bg_argb = pal->row_sel;
      }
    }

    int cx = x;
    int prev_vis = 0;
    for (int i = 0; i < count; i++) {
      if (is_skip[i]) continue;
      if (is_spacer[i]) { cx += child_w[i]; continue; }
      if (prev_vis) cx += gap;
      int ch = jarr_at(ctx, kids, i);
      int cy = y + (row_h - child_h[i]) / 2;
      ln_emit_env_t ke = child_env;
      if (ke.wire_path_len < LN_FB_MAX_DEPTH) ke.wire_path[ke.wire_path_len++] = i;
      render_node(ctx, pal, &ke, ch, cx, cy, child_w[i], in_card, 0);
      cx += child_w[i];
      prev_vis = 1;
    }
    return row_h;
  }

  /* ---- col / list ---- */
  if (ln_streq(tag, "col") || ln_streq(tag, "list")) {
    int is_list = ln_streq(tag, "list");
    int kids = jget(ctx, jid, "c");
    int n = jarr_len(ctx, kids);
    int gap = is_list ? pt(ctx, 16.0f) : pt(ctx, 4.0f);
    if (!dry_run && is_list) {
      ln_fb_pxrect_t lfr = { x, y, avail_w, 0 };
      int lni = alloc_node(ctx, &child_env, jid, "list", "", "", lfr, 0);
      if (lni >= 0) child_env.parent_node_idx = lni;
    }
    int h = 0;
    int first = 1;
    for (int i = 0; i < n; i++) {
      ln_emit_env_t ke = child_env;
      if (ke.wire_path_len < LN_FB_MAX_DEPTH) ke.wire_path[ke.wire_path_len++] = i;
      ke.is_list_cell = is_list;
      int oy = first ? y : (y + h + gap);
      int kh = render_node(ctx, pal, &ke, jarr_at(ctx, kids, i), x, oy, avail_w, in_card, dry_run);
      if (kh <= 0) continue;
      h = first ? kh : (h + gap + kh);
      first = 0;
    }
    if (!dry_run && is_list && child_env.parent_node_idx >= 0) {
      ctx->nodes[child_env.parent_node_idx].frame_px.h = h;
      ctx->nodes[child_env.parent_node_idx].frame_pt =
          px_to_pt(ctx, ctx->nodes[child_env.parent_node_idx].frame_px);
    }
    return h;
  }

  /* ---- section (modern rounded card group) ---- */
  if (ln_streq(tag, "section")) {
    const char *hdr = jget_str(ctx, jid, "header", "");
    const char *ftr = jget_str(ctx, jid, "footer", "");
    int cur_y = y;

    if (hdr[0]) {
      ln_font_spec_t hsp = text_style_spec(ctx, "footnote", 0);
      hsp.bold = 1;
      int hh = line_height_px(ctx, &hsp);
      if (!dry_run) {
        ln_fb_pxrect_t hfr = { x + pt(ctx, 4.0f), cur_y, avail_w - pt(ctx, 8.0f), hh };
        int hni = alloc_node(ctx, &child_env, -1, "sectionHeader", hdr, "", hfr, 1);
        uint16_t oid = hni >= 0 ? ctx->nodes[hni].owner_id : 0u;
        if (hni >= 0) {
          ctx->nodes[hni].is_text = 1;
          set_node_colors(&ctx->nodes[hni], pal->secondary, env->bg_argb);
        }
        if (oid != 0u) stamp_owner_rect(ctx, hfr, env->clip, oid);
        draw_text_line(ctx, hdr, ln_strlen(hdr), x + pt(ctx, 4.0f), cur_y,
                       &hsp, pal->secondary, env->bg_argb, env->clip, oid);
      }
      cur_y += hh + pt(ctx, 8.0f);
    }

    int card_pad = pt(ctx, 14.0f);
    int inner_w = ln_maxi(pt(ctx, 40.0f), avail_w - card_pad * 2);
    int kids = jget(ctx, jid, "c");
    int n = jarr_len(ctx, kids);
    int card_h = card_pad * 2;
    int gap = pt(ctx, 12.0f);
    int first = 1;
    for (int i = 0; i < n; i++) {
      int kh = measure_node(ctx, jarr_at(ctx, kids, i), inner_w, 1);
      if (kh <= 0) continue;
      if (!first) card_h += gap;
      card_h += kh;
      first = 0;
    }

    if (!dry_run) {
      fill_round_rect(ctx, x, cur_y, avail_w, card_h, pt(ctx, 14.0f),
                      pal->card, pal->border, ln_maxf(1.0f, ctx->cfg.scale * 0.55f),
                      env->clip, 0u);
    }

    ln_emit_env_t card_env = child_env;
    card_env.bg_argb = pal->card;
    int cy = cur_y + card_pad;
    first = 1;
    for (int i = 0; i < n; i++) {
      ln_emit_env_t ke = card_env;
      if (ke.wire_path_len < LN_FB_MAX_DEPTH) ke.wire_path[ke.wire_path_len++] = i;
      ke.is_list_cell = 1;
      int ky = first ? cy : (cy + gap);
      int kh = render_node(ctx, pal, &ke, jarr_at(ctx, kids, i),
                           x + card_pad, ky, inner_w, 1, dry_run);
      if (kh <= 0) continue;
      cy = ky + kh;
      first = 0;
    }
    cur_y += card_h;

    if (ftr[0]) {
      ln_font_spec_t fsp = text_style_spec(ctx, "footnote", 0);
      ln_line_t lines[8];
      int tr = 0;
      int nl = wrap_text(ctx, ftr, &fsp, avail_w - pt(ctx, 8.0f), lines, 8, &tr);
      if (nl < 1) nl = 1;
      int fh = nl * line_height_px(ctx, &fsp);
      cur_y += pt(ctx, 6.0f);
      if (!dry_run) {
        ln_fb_pxrect_t ffr = { x + pt(ctx, 4.0f), cur_y, avail_w - pt(ctx, 8.0f), fh };
        int fni = alloc_node(ctx, &child_env, -1, "sectionFooter", ftr, "", ffr, 1);
        uint16_t oid = fni >= 0 ? ctx->nodes[fni].owner_id : 0u;
        if (fni >= 0) {
          ctx->nodes[fni].is_text = 1;
          ctx->nodes[fni].truncated = (uint8_t)tr;
          set_node_colors(&ctx->nodes[fni], pal->secondary, env->bg_argb);
        }
        if (oid != 0u) stamp_owner_rect(ctx, ffr, env->clip, oid);
        int oh = 0, otr = 0;
        draw_text_wrapped(ctx, ftr, x + pt(ctx, 4.0f), cur_y, avail_w - pt(ctx, 8.0f),
                          &fsp, 0, 0, pal->secondary, env->bg_argb, env->clip, oid, 8, &oh, &otr);
      }
      cur_y += fh;
    }

    return cur_y - y;
  }

  /* Fallback for unknown tag */
  int h = pt(ctx, 28.0f);
  if (!dry_run) {
    ln_font_spec_t sp = text_style_spec(ctx, "caption", 0);
    draw_text_line(ctx, tag, ln_strlen(tag), x, y, &sp, pal->secondary, bg, env->clip, 0u);
  }
  return h;
}

/* ---------- Screen / Tabs / Modal chrome & single-pass frame driver ---------- */

static void render_screen_chrome(ln_fb_ctx_t *ctx, const ln_palette_t *pal,
                                 int jid, const int *spath, int splen,
                                 int top_y, int bot_y, int in_modal_flag, int z) {
  const char *title = jget_str(ctx, jid, "title", "");
  int back = jget_bool(ctx, jid, "back", 0);
  int large_title = jget_bool(ctx, jid, "largeTitle", 1);
  int refreshable = jget_bool(ctx, jid, "refreshable", 0);
  int W = ctx->cfg.width_px;
  int pad_x = pt(ctx, 16.0f);
  int nav_h = large_title ? pt(ctx, 50.0f) : pt(ctx, 44.0f);
  ln_fb_pxrect_t full_clip = { 0, top_y, W, ln_maxi(0, bot_y - top_y) };

  ln_emit_env_t senv;
  ln_zero(&senv, sizeof(senv));
  senv.parent_node_idx = -1;
  senv.in_modal = in_modal_flag;
  senv.z = z;
  senv.bg_argb = pal->canvas;
  senv.clip = full_clip;
  for (int i = 0; i < splen && i < LN_FB_MAX_DEPTH; i++) senv.wire_path[i] = spath[i];
  senv.wire_path_len = splen;

  ln_fb_pxrect_t sfr = { 0, top_y, W, ln_maxi(0, bot_y - top_y) };
  int sni = alloc_node(ctx, &senv, jid, "screen", title, "", sfr, 0);
  if (sni >= 0) {
    if (back) add_action(&ctx->nodes[sni], "dismiss");
    if (refreshable) add_action(&ctx->nodes[sni], "refresh");
    add_action(&ctx->nodes[sni], "scroll");
    ln_copy_str(senv.container, LN_FB_MAX_HANDLE, ctx->nodes[sni].handle);
    senv.parent_node_idx = sni;
  }

  /* Nav bar background + crisp bottom hairline */
  ln_fb_pxrect_t nav_fr = { 0, top_y, W, nav_h };
  fill_rect(ctx, 0, top_y, W, nav_h, pal->nav_bg, 255u, full_clip, 0u);
  int nni = alloc_node(ctx, &senv, -1, "navBar", title, "", nav_fr, 0);
  if (nni >= 0) {
    set_node_colors(&ctx->nodes[nni], pal->text, pal->nav_bg);
  }

  int title_x = pad_x;
  if (back) {
    ln_fb_pxrect_t bfr = { pt(ctx, 8.0f), top_y + pt(ctx, 4.0f), pt(ctx, 76.0f), nav_h - pt(ctx, 8.0f) };
    int bni = alloc_node(ctx, &senv, -1, "navBack", "Back", "", bfr, 1);
    uint16_t oid = bni >= 0 ? ctx->nodes[bni].owner_id : 0u;
    if (bni >= 0) {
      ctx->nodes[bni].is_interactive = 1;
      add_action(&ctx->nodes[bni], "tap");
      add_action(&ctx->nodes[bni], "dismiss");
      set_node_colors(&ctx->nodes[bni], pal->accent, pal->nav_bg);
    }
    if (oid != 0u) stamp_owner_rect(ctx, bfr, full_clip, oid);
    draw_symbol(ctx, "chevron.left", bfr.x + pt(ctx, 10.0f), bfr.y + bfr.h / 2,
                pt(ctx, 16.0f), pal->accent, full_clip, oid);
    ln_font_spec_t bsp = text_style_spec(ctx, "callout", 0);
    bsp.bold = 1;
    int blh = line_height_px(ctx, &bsp);
    draw_text_line(ctx, "Back", 4, bfr.x + pt(ctx, 22.0f), bfr.y + (bfr.h - blh) / 2,
                   &bsp, pal->accent, pal->nav_bg, full_clip, oid);
    title_x = bfr.x + bfr.w + pt(ctx, 8.0f);
  }

  /* Toolbar buttons (leading/trailing) */
  int kids = jget(ctx, jid, "c");
  int nkids = jarr_len(ctx, kids);
  int trail_x = W - pad_x;
  for (int i = 0; i < nkids; i++) {
    int ch = jarr_at(ctx, kids, i);
    if (!ln_streq(jget_str(ctx, ch, "t", ""), "toolbar")) continue;
    int tks = jget(ctx, ch, "c");
    int nt = jarr_len(ctx, tks);
    for (int j = nt - 1; j >= 0; j--) {
      int tb = jarr_at(ctx, tks, j);
      if (!ln_streq(jget_str(ctx, tb, "t", ""), "button")) continue;
      int bw = button_natural_width(ctx, tb, pt(ctx, 110.0f));
      trail_x -= bw;
      ln_emit_env_t tenv = senv;
      if (tenv.wire_path_len < LN_FB_MAX_DEPTH) tenv.wire_path[tenv.wire_path_len++] = i;
      if (tenv.wire_path_len < LN_FB_MAX_DEPTH) tenv.wire_path[tenv.wire_path_len++] = j;
      tenv.bg_argb = pal->nav_bg;
      render_node(ctx, pal, &tenv, tb, trail_x, top_y + (nav_h - pt(ctx, 38.0f)) / 2, bw, 0, 0);
      trail_x -= pt(ctx, 6.0f);
    }
  }

  /* Screen Title */
  ln_font_spec_t tsp = text_style_spec(ctx, large_title ? "largeTitle" : "title3", 0);
  int tlh = line_height_px(ctx, &tsp);
  int t_max_w = ln_maxi(pt(ctx, 60.0f), trail_x - title_x);
  ln_fb_pxrect_t tfr = { title_x, top_y + (nav_h - tlh) / 2,
                         ln_mini(t_max_w, measure_text_px(ctx, title, -1, &tsp) + pt(ctx, 6.0f)), tlh };
  ln_fb_pxrect_t t_clip = rect_intersect(full_clip, (ln_fb_pxrect_t){ title_x, top_y, t_max_w, nav_h });
  int tni = alloc_node(ctx, &senv, -1, "text", title, title, tfr, 1);
  uint16_t toid = tni >= 0 ? ctx->nodes[tni].owner_id : 0u;
  if (tni >= 0) {
    ctx->nodes[tni].is_text = 1;
    set_node_colors(&ctx->nodes[tni], pal->text, pal->nav_bg);
  }
  if (toid != 0u) stamp_owner_rect(ctx, tfr, t_clip, toid);
  draw_text_line(ctx, title, ln_strlen(title), tfr.x, tfr.y,
                 &tsp, pal->text, pal->nav_bg, t_clip, toid);

  fill_rect(ctx, 0, top_y + nav_h - ln_maxi(1, pt(ctx, 1.0f)), W,
            ln_maxi(1, pt(ctx, 1.0f)), pal->divider, 255u, full_clip, 0u);

  int scroll_top = top_y + nav_h + pt(ctx, 14.0f);
  int scroll_bot = bot_y - pt(ctx, 8.0f);
  ctx->nav_bar_bottom_px = top_y + nav_h;
  ctx->scroll_area_top_px = scroll_top;
  ctx->scroll_area_bot_px = scroll_bot;

  int content_w = ln_maxi(pt(ctx, 120.0f), W - pad_x * 2);
  int gap = pt(ctx, 12.0f);
  int total_h = 0;
  int first = 1;
  for (int i = 0; i < nkids; i++) {
    int kh = render_node(ctx, pal, &senv, jarr_at(ctx, kids, i),
                         pad_x, scroll_top, content_w, 0, 1);
    if (kh <= 0) continue;
    total_h = first ? kh : (total_h + gap + kh);
    first = 0;
  }

  int view_h = ln_maxi(1, scroll_bot - scroll_top);
  ctx->content_height_px = total_h;
  ctx->max_scroll_y_px = ln_maxi(0, total_h - view_h);
  ctx->scroll_y_px = ln_clampi(ctx->scroll_y_px, 0, ctx->max_scroll_y_px);

  ln_emit_env_t cenv = senv;
  cenv.in_scroll = 1;
  cenv.clip = (ln_fb_pxrect_t){ 0, scroll_top, W, view_h };

  int cy = scroll_top - ctx->scroll_y_px;
  first = 1;
  for (int i = 0; i < nkids; i++) {
    int ch = jarr_at(ctx, kids, i);
    const char *ct = jget_str(ctx, ch, "t", "");
    if (ln_streq(ct, "toolbar") || ln_streq(ct, "sheet") || ln_streq(ct, "alert")) continue;
    ln_emit_env_t ke = cenv;
    if (ke.wire_path_len < LN_FB_MAX_DEPTH) ke.wire_path[ke.wire_path_len++] = i;
    int ky = first ? cy : (cy + gap);
    int kh = render_node(ctx, pal, &ke, ch, pad_x, ky, content_w, 0, 0);
    if (kh <= 0) continue;
    cy = ky + kh;
    first = 0;
  }

  /* Subtle scroll indicator thumb if content overflows */
  if (ctx->max_scroll_y_px > 0) {
    int track_x = W - pt(ctx, 5.0f);
    int track_w = ln_maxi(2, pt(ctx, 3.0f));
    int thumb_h = ln_maxi(pt(ctx, 28.0f), (view_h * view_h) / total_h);
    int thumb_y = scroll_top + ((view_h - thumb_h) * ctx->scroll_y_px) / ctx->max_scroll_y_px;
    fill_round_rect(ctx, track_x, thumb_y, track_w, thumb_h, (float)track_w * 0.5f,
                    pal->border, 0u, 0.0f, cenv.clip, 0u);
  }
}

static void render_tab_bar(ln_fb_ctx_t *ctx, const ln_palette_t *pal,
                           int tabs_jid, const int *tpath, int tplen,
                           int dock_y, int dock_h, int in_modal_flag, int z) {
  int W = ctx->cfg.width_px;
  int margin_x = pt(ctx, 12.0f);
  int bar_w = W - margin_x * 2;
  ln_fb_pxrect_t bar_fr = { margin_x, dock_y, bar_w, dock_h };
  ln_fb_pxrect_t vp = { 0, 0, W, ctx->cfg.height_px };

  fill_round_rect(ctx, bar_fr.x, bar_fr.y, bar_fr.w, bar_fr.h,
                  pt(ctx, 20.0f), pal->dock_bg, pal->border,
                  ln_maxf(1.0f, ctx->cfg.scale * 0.6f), vp, 0u);

  ln_emit_env_t benv;
  ln_zero(&benv, sizeof(benv));
  benv.parent_node_idx = -1;
  benv.in_modal = in_modal_flag;
  benv.z = z;
  benv.bg_argb = pal->dock_bg;
  benv.clip = bar_fr;
  for (int i = 0; i < tplen && i < LN_FB_MAX_DEPTH; i++) benv.wire_path[i] = tpath[i];
  benv.wire_path_len = tplen;

  int bni = alloc_node(ctx, &benv, tabs_jid, "tabBar", "", "", bar_fr, 0);
  if (bni >= 0) {
    ln_copy_str(benv.container, LN_FB_MAX_HANDLE, ctx->nodes[bni].handle);
    benv.parent_node_idx = bni;
  }

  int labels = jget(ctx, tabs_jid, "labels");
  int icons = jget(ctx, tabs_jid, "icons");
  int selected = jget_int(ctx, tabs_jid, "selected", 0);
  int n = ln_mini(jarr_len(ctx, labels), LN_FB_MAX_TABS);
  if (n <= 0) return;

  int item_w = (bar_w - pt(ctx, 12.0f)) / n;
  ln_font_spec_t tsp = text_style_spec(ctx, "caption2", 0);
  int lh = line_height_px(ctx, &tsp);

  for (int i = 0; i < n; i++) {
    const char *lbl = jstr_ptr(ctx, jarr_at(ctx, labels, i));
    const char *ico = (i < jarr_len(ctx, icons)) ? jstr_ptr(ctx, jarr_at(ctx, icons, i)) : "";
    int sel = (i == selected);
    int ix = bar_fr.x + pt(ctx, 6.0f) + i * item_w;
    ln_fb_pxrect_t ifr = { ix, bar_fr.y + pt(ctx, 4.0f), item_w, dock_h - pt(ctx, 8.0f) };

    uint32_t bg = sel ? pal->dock_pill : pal->dock_bg;
    uint32_t fg = sel ? (ctx->cfg.dark ? pal->badge_tint_fg : pal->badge_tint_fg) : pal->secondary;

    int ni = alloc_node(ctx, &benv, -1, "tab", lbl, sel ? "1" : "0", ifr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    if (ni >= 0) {
      ctx->nodes[ni].is_interactive = 1;
      ctx->nodes[ni].selected = (uint8_t)sel;
      ctx->nodes[ni].tab_index = i;
      add_action(&ctx->nodes[ni], "tap");
      add_action(&ctx->nodes[ni], "select");
      set_node_colors(&ctx->nodes[ni], fg, bg);
    }
    if (sel) {
      fill_round_rect(ctx, ifr.x + pt(ctx, 2.0f), ifr.y, ifr.w - pt(ctx, 4.0f), ifr.h,
                      pt(ctx, 14.0f), bg, 0u, 0.0f, bar_fr, oid);
    } else if (oid != 0u) {
      stamp_owner_rect(ctx, ifr, bar_fr, oid);
    }

    draw_symbol(ctx, ico, ix + item_w / 2, ifr.y + pt(ctx, 18.0f),
                pt(ctx, 20.0f), fg, bar_fr, oid);
    tsp.bold = sel;
    int lw = measure_text_px(ctx, lbl, -1, &tsp);
    draw_text_line(ctx, lbl, ln_strlen(lbl), ix + (item_w - lw) / 2,
                   ifr.y + ifr.h - lh - pt(ctx, 4.0f), &tsp, fg, bg, ifr, oid);
  }
}

static void render_modal(ln_fb_ctx_t *ctx, const ln_palette_t *pal,
                         int modal_jid, const int *mpath, int mplen,
                         int top_y, int bot_y) {
  int W = ctx->cfg.width_px;
  ln_fb_pxrect_t safe_clip = { 0, top_y, W, ln_maxi(0, bot_y - top_y) };
  fill_rect(ctx, 0, top_y, W, ln_maxi(0, bot_y - top_y),
            pal->scrim_rgb, pal->scrim_alpha, safe_clip, 0u);

  const char *tag = jget_str(ctx, modal_jid, "t", "");
  int is_alert = ln_streq(tag, "alert");
  const char *title = jget_str(ctx, modal_jid, "title", "");
  const char *msg = is_alert ? jget_str(ctx, modal_jid, "message", "") : "";
  int dismissable = is_alert ? 0 : jget_bool(ctx, modal_jid, "dismissable", 1);

  int card_w = is_alert ? ln_mini(W - pt(ctx, 48.0f), pt(ctx, 320.0f)) : (W - pt(ctx, 20.0f));
  int pad = pt(ctx, 18.0f);
  int kids = jget(ctx, modal_jid, "c");
  int nkids = jarr_len(ctx, kids);
  int gap = pt(ctx, 10.0f);
  int inner_h = 0;
  int first_m = 1;
  for (int i = 0; i < nkids; i++) {
    int kh = measure_node(ctx, jarr_at(ctx, kids, i), card_w - pad * 2, 1);
    if (kh <= 0) continue;
    inner_h = first_m ? kh : (inner_h + gap + kh);
    first_m = 0;
  }

  ln_font_spec_t tsp = text_style_spec(ctx, "title3", 0);
  int tlh = line_height_px(ctx, &tsp);
  ln_font_spec_t csp = text_style_spec(ctx, "callout", 0);
  csp.bold = 1;
  int clh = line_height_px(ctx, &csp);
  int close_w = (!is_alert && dismissable) ? (measure_text_px(ctx, "Close", -1, &csp) + pt(ctx, 22.0f)) : 0;
  int close_h = (!is_alert && dismissable) ? ln_maxi(pt(ctx, 30.0f), clh + pt(ctx, 10.0f)) : 0;
  int hdr_row_h = ln_maxi(tlh, close_h);

  int msg_h = 0;
  if (msg[0]) {
    ln_font_spec_t msp = text_style_spec(ctx, "callout", 0);
    ln_line_t mlines[6];
    int mtr = 0;
    int mnl = wrap_text(ctx, msg, &msp, card_w - pad * 2, mlines, 6, &mtr);
    if (mnl < 1) mnl = 1;
    msg_h = mnl * line_height_px(ctx, &msp) + pt(ctx, 8.0f);
  }
  int div_h = (!is_alert) ? pt(ctx, 8.0f) : 0;
  int hdr_h = hdr_row_h + pt(ctx, 6.0f) + msg_h + div_h;

  int max_card_h = ln_maxi(pt(ctx, 120.0f), bot_y - top_y - pt(ctx, 32.0f));
  int card_h = ln_mini(max_card_h, pad * 2 + hdr_h + inner_h);
  int card_x = (W - card_w) / 2;
  int card_y = is_alert ? (top_y + ((bot_y - top_y) - card_h) / 2)
                        : (bot_y - card_h - pt(ctx, 10.0f));

  ln_emit_env_t menv;
  ln_zero(&menv, sizeof(menv));
  menv.parent_node_idx = -1;
  menv.in_modal = 1;
  menv.z = 100;
  menv.bg_argb = pal->card;
  menv.clip = (ln_fb_pxrect_t){ card_x, card_y, card_w, card_h };
  for (int i = 0; i < mplen && i < LN_FB_MAX_DEPTH; i++) menv.wire_path[i] = mpath[i];
  menv.wire_path_len = mplen;

  ln_fb_pxrect_t mfr = { card_x, card_y, card_w, card_h };
  int mni = alloc_node(ctx, &menv, modal_jid, is_alert ? "alert" : "sheet", title, msg, mfr, 0);
  if (mni >= 0) {
    ctx->modal_root_node = mni;
    if (dismissable) add_action(&ctx->nodes[mni], "dismiss");
    ln_copy_str(menv.container, LN_FB_MAX_HANDLE, ctx->nodes[mni].handle);
    menv.parent_node_idx = mni;
  }

  fill_round_rect(ctx, card_x, card_y, card_w, card_h, pt(ctx, 18.0f),
                  pal->card, pal->border, ln_maxf(1.0f, ctx->cfg.scale * 0.7f), safe_clip, 0u);

  int cy = card_y + pad;
  int title_max_w = (!is_alert && dismissable)
                      ? ln_maxi(pt(ctx, 40.0f), card_w - pad * 2 - close_w - pt(ctx, 10.0f))
                      : (card_w - pad * 2);
  ln_fb_pxrect_t t_clip = rect_intersect(mfr, (ln_fb_pxrect_t){ card_x + pad, cy, title_max_w, hdr_row_h });
  draw_text_line(ctx, title, ln_strlen(title), card_x + pad, cy + (hdr_row_h - tlh) / 2,
                 &tsp, pal->text, pal->card, t_clip, 0u);

  if (!is_alert && dismissable) {
    int cx_btn = card_x + card_w - pad - close_w;
    int cy_btn = cy + (hdr_row_h - close_h) / 2;
    ln_fb_pxrect_t cfr = { cx_btn, cy_btn, close_w, close_h };
    int cni = alloc_node(ctx, &menv, -1, "dismiss", "Close", "", cfr, 1);
    uint16_t coid = cni >= 0 ? ctx->nodes[cni].owner_id : 0u;
    if (cni >= 0) {
      ctx->nodes[cni].is_interactive = 1;
      add_action(&ctx->nodes[cni], "tap");
      add_action(&ctx->nodes[cni], "dismiss");
      set_node_colors(&ctx->nodes[cni], pal->secondary_btn_text, pal->secondary_btn);
    }
    fill_round_rect(ctx, cfr.x, cfr.y, cfr.w, cfr.h, pt(ctx, 10.0f),
                    pal->secondary_btn, pal->secondary_btn_border,
                    ln_maxf(1.0f, ctx->cfg.scale * 0.55f), mfr, coid);
    int lw = measure_text_px(ctx, "Close", -1, &csp);
    draw_text_line(ctx, "Close", 5, cfr.x + (cfr.w - lw) / 2, cfr.y + (cfr.h - clh) / 2,
                   &csp, pal->secondary_btn_text, pal->secondary_btn,
                   rect_intersect(mfr, cfr), coid);
  }
  cy += hdr_row_h + pt(ctx, 6.0f);

  if (msg[0]) {
    ln_font_spec_t msp = text_style_spec(ctx, "callout", 0);
    int mh = 0, mtr = 0;
    draw_text_wrapped(ctx, msg, card_x + pad, cy, card_w - pad * 2,
                      &msp, 0, 0, pal->secondary, pal->card, mfr, 0u, 6, &mh, &mtr);
    cy += mh + pt(ctx, 8.0f);
  }

  if (!is_alert) {
    fill_rect(ctx, card_x + pad, cy, card_w - pad * 2, ln_maxi(1, pt(ctx, 1.0f)),
              pal->divider, 255u, mfr, 0u);
    cy += div_h;
  }

  int body_top = cy;
  int body_bot = ln_maxi(body_top + 1, card_y + card_h - pad);
  int view_h = ln_maxi(1, body_bot - body_top);
  if (!is_alert) {
    ctx->modal_scroll_top_px = body_top;
    ctx->modal_scroll_bot_px = body_bot;
    ctx->modal_max_scroll_y_px = ln_maxi(0, inner_h - view_h);
    ctx->modal_scroll_y_px = ln_clampi(ctx->modal_scroll_y_px, 0, ctx->modal_max_scroll_y_px);
    cy -= ctx->modal_scroll_y_px;
  } else {
    ctx->modal_scroll_top_px = 0;
    ctx->modal_scroll_bot_px = 0;
    ctx->modal_max_scroll_y_px = 0;
    ctx->modal_scroll_y_px = 0;
  }

  ln_emit_env_t body_env = menv;
  body_env.in_scroll = !is_alert;
  body_env.clip = rect_intersect(menv.clip, (ln_fb_pxrect_t){ card_x, body_top, card_w, view_h });

  int first_r = 1;
  for (int i = 0; i < nkids; i++) {
    ln_emit_env_t ke = body_env;
    if (ke.wire_path_len < LN_FB_MAX_DEPTH) ke.wire_path[ke.wire_path_len++] = i;
    int ky = first_r ? cy : (cy + gap);
    int kh = render_node(ctx, pal, &ke, jarr_at(ctx, kids, i),
                         card_x + pad, ky, card_w - pad * 2, 1, 0);
    if (kh > 0) {
      cy = ky + kh;
      first_r = 0;
    }
  }

  if (!is_alert && ctx->modal_max_scroll_y_px > 0) {
    int track_x = card_x + card_w - pt(ctx, 7.0f);
    int track_w = ln_maxi(2, pt(ctx, 3.0f));
    int thumb_h = ln_maxi(pt(ctx, 24.0f), (view_h * view_h) / ln_maxi(1, inner_h));
    int thumb_y = body_top + ((view_h - thumb_h) * ctx->modal_scroll_y_px) / ctx->modal_max_scroll_y_px;
    fill_round_rect(ctx, track_x, thumb_y, track_w, thumb_h, (float)track_w * 0.5f,
                    pal->border, 0u, 0.0f, body_env.clip, 0u);
  }
}

static void render_picker_overlay(ln_fb_ctx_t *ctx, const ln_palette_t *pal,
                                  int picker_jid, int top_y, int bot_y) {
  int W = ctx->cfg.width_px;
  ln_fb_pxrect_t safe_clip = { 0, top_y, W, ln_maxi(0, bot_y - top_y) };
  fill_rect(ctx, 0, top_y, W, ln_maxi(0, bot_y - top_y),
            pal->scrim_rgb, pal->scrim_alpha, safe_clip, 0u);

  const char *label = jget_str(ctx, picker_jid, "label", "Choose");
  int opts = jget(ctx, picker_jid, "options");
  int nopts = ln_mini(jarr_len(ctx, opts), LN_FB_MAX_OPTIONS);
  int sel = jget_int(ctx, picker_jid, "selected", 0);

  int row_h = pt(ctx, 42.0f);
  int pad = pt(ctx, 16.0f);
  int card_w = ln_mini(W - pt(ctx, 48.0f), pt(ctx, 320.0f));
  int card_h = ln_mini(bot_y - top_y - pt(ctx, 40.0f), pad * 2 + pt(ctx, 30.0f) + nopts * row_h);
  int card_x = (W - card_w) / 2;
  int card_y = top_y + ((bot_y - top_y) - card_h) / 2;

  ln_fb_pxrect_t cfr = { card_x, card_y, card_w, card_h };
  fill_round_rect(ctx, card_x, card_y, card_w, card_h, pt(ctx, 18.0f),
                  pal->card, pal->border, ln_maxf(1.0f, ctx->cfg.scale * 0.7f), safe_clip, 0u);

  ln_emit_env_t penv;
  ln_zero(&penv, sizeof(penv));
  penv.parent_node_idx = -1;
  penv.in_modal = 1;
  penv.z = 110;
  penv.bg_argb = pal->card;
  penv.clip = cfr;
  for (int i = 0; i < ctx->picker_path_len && i < LN_FB_MAX_DEPTH; i++) {
    penv.wire_path[i] = ctx->picker_path[i];
  }
  penv.wire_path_len = ctx->picker_path_len;

  ln_font_spec_t tsp = text_style_spec(ctx, "title3", 0);
  draw_text_line(ctx, label, ln_strlen(label), card_x + pad, card_y + pad,
                 &tsp, pal->text, pal->card, cfr, 0u);

  int ry = card_y + pad + pt(ctx, 30.0f);
  ln_font_spec_t osp = text_style_spec(ctx, "callout", 0);
  int lh = line_height_px(ctx, &osp);
  for (int i = 0; i < nopts; i++) {
    const char *opt = jstr_ptr(ctx, jarr_at(ctx, opts, i));
    ln_fb_pxrect_t ofr = { card_x + pt(ctx, 8.0f), ry, card_w - pt(ctx, 16.0f), row_h };
    int is_sel = (i == sel);
    uint32_t obg = is_sel ? pal->row_sel : pal->card;
    int ni = alloc_node(ctx, &penv, -1, "button", opt, is_sel ? "1" : "0", ofr, 1);
    uint16_t oid = ni >= 0 ? ctx->nodes[ni].owner_id : 0u;
    if (ni >= 0) {
      ctx->nodes[ni].is_interactive = 1;
      ctx->nodes[ni].selected = (uint8_t)is_sel;
      ctx->nodes[ni].option_selected = i;
      add_action(&ctx->nodes[ni], "tap");
      add_action(&ctx->nodes[ni], "select");
      set_node_colors(&ctx->nodes[ni], pal->text, obg);
    }
    fill_round_rect(ctx, ofr.x, ofr.y + pt(ctx, 2.0f), ofr.w, ofr.h - pt(ctx, 4.0f),
                    pt(ctx, 10.0f), obg, 0u, 0.0f, cfr, oid);
    draw_text_line(ctx, opt, ln_strlen(opt), ofr.x + pt(ctx, 12.0f), ry + (row_h - lh) / 2,
                   &osp, pal->text, obg, cfr, oid);
    if (is_sel) {
      draw_symbol(ctx, "checkmark", ofr.x + ofr.w - pt(ctx, 18.0f), ry + row_h / 2,
                  pt(ctx, 15.0f), pal->accent, cfr, oid);
    }
    ry += row_h;
  }
}

/* ---------- Public API ---------- */

void ln_fb_default_config(ln_fb_config_t *cfg) {
  if (!cfg) return;
  cfg->width_px = 780;
  cfg->height_px = 1688;
  cfg->scale = 2.0f;
  cfg->safe_top_px = 0;
  cfg->safe_bottom_px = 1688;
  cfg->dark = 0;
  cfg->text_scale = 1.0f;
}

void ln_fb_default_audit_rules(const ln_fb_ctx_t *ctx, ln_fb_audit_rules_t *rules) {
  if (!rules) return;
  rules->safe_top_px = ctx ? ctx->cfg.safe_top_px : 0;
  rules->safe_bottom_px = ctx ? ctx->cfg.safe_bottom_px : 0;
  rules->min_contrast_x10 = 45;
  rules->check_occlusion = 1;
  rules->check_clipping = 1;
  rules->check_truncation = 1;
  rules->check_blank = 1;
  rules->check_contrast = 1;
}

int ln_fb_init(ln_fb_ctx_t *ctx,
               const ln_fb_config_t *cfg,
               uint32_t *fb,
               uint16_t *owner,
               ln_fb_glyph_t *glyphs, int glyph_cap,
               ln_fb_node_t *nodes, int node_cap,
               ln_fb_json_node_t *json_nodes, int json_cap,
               char *str_arena, int str_cap,
               ln_ttf_scratch_t *ttf_scratch) {
  if (!ctx || !cfg || !fb || !owner || !glyphs || !nodes || !json_nodes ||
      !str_arena || !ttf_scratch || cfg->width_px <= 0 || cfg->height_px <= 0) {
    return -1;
  }
  ln_zero(ctx, sizeof(*ctx));
  ctx->cfg = *cfg;
  if (ctx->cfg.scale <= 0.1f) ctx->cfg.scale = 2.0f;
  if (ctx->cfg.safe_bottom_px <= 0 || ctx->cfg.safe_bottom_px > ctx->cfg.height_px) {
    ctx->cfg.safe_bottom_px = ctx->cfg.height_px;
  }
  ctx->cfg.text_scale = ln_clampf(ctx->cfg.text_scale <= 0.01f ? 1.0f : ctx->cfg.text_scale,
                                  0.75f, 1.85f);
  ctx->fb = fb;
  ctx->owner = owner;
  ctx->glyphs = glyphs;
  ctx->glyph_cap = glyph_cap;
  ctx->nodes = nodes;
  ctx->node_cap = node_cap;
  ctx->json_nodes = json_nodes;
  ctx->json_cap = json_cap;
  ctx->json_root = -1;
  ctx->str_arena = str_arena;
  ctx->str_cap = str_cap;
  ctx->ttf_scratch = ttf_scratch;
  ctx->next_owner_id = 1u;

  if (ln_ttf_init(&ctx->font_sans, ln_font_lato_regular, ln_font_lato_regular_len) != 0) {
    ln_copy_str(ctx->last_error, (int)sizeof(ctx->last_error), "failed to init Lato-Regular");
    return -1;
  }
  if (ln_ttf_init(&ctx->font_mono, ln_font_scp_regular, ln_font_scp_regular_len) != 0) {
    ln_copy_str(ctx->last_error, (int)sizeof(ctx->last_error), "failed to init SourceCodePro-Regular");
    return -1;
  }
  if (ln_ttf_init(&ctx->font_mono_bold, ln_font_scp_bold, ln_font_scp_bold_len) != 0) {
    ln_copy_str(ctx->last_error, (int)sizeof(ctx->last_error), "failed to init SourceCodePro-Bold");
    return -1;
  }
  return 0;
}

void ln_fb_set_config(ln_fb_ctx_t *ctx, const ln_fb_config_t *cfg) {
  if (!ctx || !cfg) return;
  ctx->cfg.dark = cfg->dark ? 1 : 0;
  ctx->cfg.safe_top_px = ln_clampi(cfg->safe_top_px, 0, ctx->cfg.height_px);
  ctx->cfg.safe_bottom_px = (cfg->safe_bottom_px <= 0 || cfg->safe_bottom_px > ctx->cfg.height_px)
                                ? ctx->cfg.height_px : cfg->safe_bottom_px;
  ctx->cfg.text_scale = ln_clampf(cfg->text_scale <= 0.01f ? 1.0f : cfg->text_scale,
                                  0.75f, 1.85f);
  if (cfg->scale > 0.1f) ctx->cfg.scale = cfg->scale;
}

void ln_fb_set_focus(ln_fb_ctx_t *ctx, const int *path, int path_len) {
  if (!ctx) return;
  if (!path || path_len <= 0) {
    ctx->has_focus = 0;
    ctx->focus_path_len = 0;
    return;
  }
  ctx->has_focus = 1;
  ctx->focus_path_len = ln_mini(path_len, LN_FB_MAX_DEPTH);
  for (int i = 0; i < ctx->focus_path_len; i++) ctx->focus_path[i] = path[i];
}

void ln_fb_set_picker_open(ln_fb_ctx_t *ctx, const int *path, int path_len) {
  if (!ctx) return;
  if (!path || path_len <= 0) {
    ctx->has_picker_open = 0;
    ctx->picker_path_len = 0;
    return;
  }
  ctx->has_picker_open = 1;
  ctx->picker_path_len = ln_mini(path_len, LN_FB_MAX_DEPTH);
  for (int i = 0; i < ctx->picker_path_len; i++) ctx->picker_path[i] = path[i];
}

void ln_fb_set_glyph_cache(ln_fb_ctx_t *ctx, void *mem, size_t bytes) {
  if (!ctx) return;
  ctx->glyph_cache_hits = 0u;
  ctx->glyph_cache_misses = 0u;
  if (!mem || bytes < LN_GCACHE_MIN_BYTES) {
    ctx->glyph_cache_mem = NULL;
    ctx->glyph_cache_bytes = 0u;
    return;
  }
  uintptr_t raw = (uintptr_t)mem;
  uintptr_t aligned = (raw + (uintptr_t)7u) & ~(uintptr_t)7u;
  size_t pad = (size_t)(aligned - raw);
  if (pad >= bytes || (bytes - pad) < LN_GCACHE_MIN_BYTES) {
    ctx->glyph_cache_mem = NULL;
    ctx->glyph_cache_bytes = 0u;
    return;
  }
  size_t avail = bytes - pad;
  uint32_t slot_count = (avail >= 65536u) ? 1024u : 256u;
  size_t hdr_sz = (sizeof(ln_gcache_hdr_t) + 7u) & ~(size_t)7u;
  size_t ent_sz = (size_t)slot_count * sizeof(ln_gcache_entry_t);
  if (hdr_sz + ent_sz >= avail) {
    ctx->glyph_cache_mem = NULL;
    ctx->glyph_cache_bytes = 0u;
    return;
  }
  ln_gcache_hdr_t *hdr = (ln_gcache_hdr_t *)aligned;
  hdr->magic = LN_GCACHE_MAGIC;
  hdr->slot_count = slot_count;
  hdr->entry_off = (uint32_t)hdr_sz;
  hdr->pool_off = (uint32_t)(hdr_sz + ent_sz);
  hdr->pool_cap = (uint32_t)(avail - hdr_sz - ent_sz);
  hdr->pool_used = 0u;
  gcache_reset_hdr(hdr);
  ctx->glyph_cache_mem = mem;
  ctx->glyph_cache_bytes = bytes;
}

void ln_fb_glyph_cache_stats(const ln_fb_ctx_t *ctx, uint32_t *out_hits, uint32_t *out_misses) {
  if (out_hits) *out_hits = ctx ? ctx->glyph_cache_hits : 0u;
  if (out_misses) *out_misses = ctx ? ctx->glyph_cache_misses : 0u;
}

int ln_fb_render_last(ln_fb_ctx_t *ctx) {
  if (!ctx || ctx->json_root < 0) return -1;
  ln_palette_t pal = get_palette(ctx->cfg.dark);
  int W = ctx->cfg.width_px;
  int H = ctx->cfg.height_px;
  int total_px = W * H;

  if (total_px > 0) {
    if ((((uintptr_t)ctx->fb) & 7u) == 0u) {
      uint64_t pair = ((uint64_t)pal.canvas << 32) | (uint64_t)pal.canvas;
      uint64_t *fb64 = (uint64_t *)ctx->fb;
      int pairs = total_px >> 1;
      for (int i = 0; i < pairs; i++) fb64[i] = pair;
      if ((total_px & 1) != 0) ctx->fb[total_px - 1] = pal.canvas;
    } else {
      for (int i = 0; i < total_px; i++) ctx->fb[i] = pal.canvas;
    }
    ln_zero(ctx->owner, (size_t)total_px * sizeof(uint16_t));
  }
  ctx->glyph_count = 0;
  ctx->node_count = 0;
  ctx->next_owner_id = 1u;
  ctx->modal_active = 0;
  ctx->modal_root_node = -1;
  ctx->nav_bar_bottom_px = ctx->cfg.safe_top_px;
  ctx->tab_bar_top_px = ctx->cfg.safe_bottom_px;

  int top_y = ln_clampi(ctx->cfg.safe_top_px, 0, H);
  int bot_y = (ctx->cfg.safe_bottom_px > 0 && ctx->cfg.safe_bottom_px <= H)
                  ? ctx->cfg.safe_bottom_px : H;
  if (bot_y <= top_y) bot_y = H;

  /* Check for modal overlay (`sheet` / `alert`) or open picker. */
  int modal_jid = -1;
  int mpath[LN_FB_MAX_DEPTH];
  int mplen = 0;
  int empty_path[LN_FB_MAX_DEPTH];
  find_modal_node(ctx, ctx->json_root, empty_path, 0, &modal_jid, mpath, &mplen);
  int picker_jid = -1;
  if (ctx->has_picker_open) {
    picker_jid = find_node_by_path(ctx, ctx->json_root, ctx->picker_path, ctx->picker_path_len, 0);
    if (picker_jid < 0 || !ln_streq(jget_str(ctx, picker_jid, "t", ""), "picker")) {
      picker_jid = -1;
      ctx->has_picker_open = 0;
    }
  }
  ctx->modal_active = (modal_jid >= 0 || picker_jid >= 0) ? 1 : 0;

  /* Walk top-level wrapper (`tabs`, `split`, `screen`, or bare widget tree). */
  int root = ctx->json_root;
  int rpath[LN_FB_MAX_DEPTH];
  int rplen = 0;
  const char *rtag = jget_str(ctx, root, "t", "");
  int tabs_jid = -1;
  int tpath[LN_FB_MAX_DEPTH];
  int tplen = 0;
  int content_bot = bot_y;

  if (ln_streq(rtag, "tabs")) {
    tabs_jid = root;
    tplen = 0;
    int dock_h = pt(ctx, 60.0f);
    int dock_margin_b = pt(ctx, 8.0f);
    int dock_y = bot_y - dock_h - dock_margin_b;
    ctx->tab_bar_top_px = dock_y;
    content_bot = dock_y - pt(ctx, 4.0f);

    int kids = jget(ctx, root, "c");
    if (jarr_len(ctx, kids) > 0) {
      root = jarr_at(ctx, kids, 0);
      rpath[rplen++] = 0;
      rtag = jget_str(ctx, root, "t", "");
    }
  } else if (ln_streq(rtag, "split")) {
    int shown = jget_int(ctx, root, "shown", 0);
    int kids = jget(ctx, root, "c");
    int nk = jarr_len(ctx, kids);
    if (nk > 0) {
      int idx = ln_clampi(shown, 0, nk - 1);
      root = jarr_at(ctx, kids, idx);
      rpath[rplen++] = idx;
      rtag = jget_str(ctx, root, "t", "");
    }
  }

  if (ln_streq(rtag, "screen")) {
    render_screen_chrome(ctx, &pal, root, rpath, rplen, top_y, content_bot, 0, 0);
  } else {
    /* Bare node tree (unit tests or non-screen Wire roots) */
    int pad_x = pt(ctx, 16.0f);
    int content_w = ln_maxi(pt(ctx, 120.0f), W - pad_x * 2);
    ln_emit_env_t benv;
    ln_zero(&benv, sizeof(benv));
    benv.parent_node_idx = -1;
    benv.bg_argb = pal.canvas;
    benv.clip = (ln_fb_pxrect_t){ 0, top_y, W, ln_maxi(0, content_bot - top_y) };
    int total_h = render_node(ctx, &pal, &benv, root, pad_x, top_y + pt(ctx, 12.0f), content_w, 0, 1);
    int view_h = ln_maxi(1, content_bot - top_y - pt(ctx, 24.0f));
    ctx->scroll_area_top_px = top_y + pt(ctx, 12.0f);
    ctx->scroll_area_bot_px = content_bot - pt(ctx, 12.0f);
    ctx->content_height_px = total_h;
    ctx->max_scroll_y_px = ln_maxi(0, total_h - view_h);
    ctx->scroll_y_px = ln_clampi(ctx->scroll_y_px, 0, ctx->max_scroll_y_px);
    benv.in_scroll = (total_h > view_h);
    (void)render_node(ctx, &pal, &benv, root, pad_x,
                      top_y + pt(ctx, 12.0f) - ctx->scroll_y_px, content_w, 0, 0);
  }

  if (tabs_jid >= 0) {
    int dock_h = pt(ctx, 60.0f);
    int dock_y = ctx->tab_bar_top_px;
    render_tab_bar(ctx, &pal, tabs_jid, tpath, tplen, dock_y, dock_h, 0, 20);
  }

  if (modal_jid >= 0) {
    render_modal(ctx, &pal, modal_jid, mpath, mplen, top_y, bot_y);
  } else {
    ctx->modal_scroll_y_px = 0;
    ctx->modal_max_scroll_y_px = 0;
    ctx->modal_scroll_top_px = 0;
    ctx->modal_scroll_bot_px = 0;
    if (picker_jid >= 0) {
      render_picker_overlay(ctx, &pal, picker_jid, top_y, bot_y);
    }
  }

  ctx->frame_id++;
  return 0;
}

int ln_fb_render_wire_json(ln_fb_ctx_t *ctx, const char *wire_json, int json_len) {
  if (!ctx || !wire_json) return -1;
  int len = json_len < 0 ? ln_strlen(wire_json) : json_len;
  ctx->json_count = 0;
  ctx->str_used = 0;
  ctx->json_root = -1;
  ctx->last_error[0] = '\0';

  ln_jp_t p;
  p.ctx = ctx;
  p.s = wire_json;
  p.len = len;
  p.pos = 0;
  p.ok = 1;

  int root = jp_parse_value(&p, 0);
  if (!p.ok || root < 0) return -1;
  ctx->json_root = root;
  return ln_fb_render_last(ctx);
}

int ln_fb_set_scroll(ln_fb_ctx_t *ctx, int delta_px) {
  if (!ctx) return 0;
  if (ctx->modal_active) {
    int next = ln_clampi(ctx->modal_scroll_y_px + delta_px, 0, ctx->modal_max_scroll_y_px);
    if (next != ctx->modal_scroll_y_px) {
      ctx->modal_scroll_y_px = next;
      (void)ln_fb_render_last(ctx);
    }
    return ctx->modal_scroll_y_px;
  }
  int next = ln_clampi(ctx->scroll_y_px + delta_px, 0, ctx->max_scroll_y_px);
  if (next != ctx->scroll_y_px) {
    ctx->scroll_y_px = next;
    (void)ln_fb_render_last(ctx);
  }
  return ctx->scroll_y_px;
}

int ln_fb_scroll_into_view(ln_fb_ctx_t *ctx, int node_idx) {
  if (!ctx || node_idx < 0 || node_idx >= ctx->node_count) return 0;
  const ln_fb_node_t *n = &ctx->nodes[node_idx];
  if (!n->is_scroll_child) return 0;
  if (n->in_modal) {
    if (ctx->modal_max_scroll_y_px <= 0) return 0;
    int top = ctx->modal_scroll_top_px + pt(ctx, 8.0f);
    int bot = ctx->modal_scroll_bot_px - pt(ctx, 8.0f);
    int delta = 0;
    if (n->frame_px.y < top) {
      delta = n->frame_px.y - top;
    } else if (n->frame_px.y + n->frame_px.h > bot) {
      delta = (n->frame_px.y + n->frame_px.h) - bot;
    }
    if (delta == 0) return 0;
    int prev = ctx->modal_scroll_y_px;
    int next = ln_clampi(prev + delta, 0, ctx->modal_max_scroll_y_px);
    if (next == prev) return 0;
    ctx->modal_scroll_y_px = next;
    (void)ln_fb_render_last(ctx);
    return 1;
  }
  int top = ctx->scroll_area_top_px + pt(ctx, 8.0f);
  int bot = ctx->scroll_area_bot_px - pt(ctx, 8.0f);
  int delta = 0;
  if (n->frame_px.y < top) {
    delta = n->frame_px.y - top;
  } else if (n->frame_px.y + n->frame_px.h > bot) {
    delta = (n->frame_px.y + n->frame_px.h) - bot;
  }
  if (delta == 0) return 0;
  int prev = ctx->scroll_y_px;
  int next = ln_clampi(prev + delta, 0, ctx->max_scroll_y_px);
  if (next == prev) return 0;
  ctx->scroll_y_px = next;
  (void)ln_fb_render_last(ctx);
  return 1;
}

/* ---------- Strict owner-buffer hit testing ---------- */

int ln_fb_hit_test(const ln_fb_ctx_t *ctx, int px, int py) {
  if (!ctx || px < 0 || py < 0 || px >= ctx->cfg.width_px || py >= ctx->cfg.height_px) {
    return -1;
  }
  uint16_t oid = ctx->owner[py * ctx->cfg.width_px + px];
  int best = -1;
  int best_z = -100000;
  for (int i = 0; i < ctx->node_count; i++) {
    const ln_fb_node_t *n = &ctx->nodes[i];
    if (!n->is_interactive || !n->enabled || n->hidden || n->obscured) continue;
    ln_fb_pxrect_t eff = rect_intersect(n->frame_px, n->clip_px);
    if (px < eff.x || px >= eff.x + eff.w || py < eff.y || py >= eff.y + eff.h) continue;
    if (n->owner_id != 0u && oid != n->owner_id) continue;
    if (n->z >= best_z) {
      best_z = n->z;
      best = i;
    }
  }
  return best;
}

int ln_fb_stepper_hit_delta(const ln_fb_ctx_t *ctx, int node_idx, int px, int py) {
  if (!ctx || node_idx < 0 || node_idx >= ctx->node_count) return 0;
  const ln_fb_node_t *n = &ctx->nodes[node_idx];
  if (!n->has_stepper_rects) return 0;
  ln_fb_pxrect_t m = n->stepper_minus_px;
  if (px >= m.x && px < m.x + m.w && py >= m.y && py < m.y + m.h) return -1;
  ln_fb_pxrect_t p = n->stepper_plus_px;
  if (px >= p.x && px < p.x + p.w && py >= p.y && py < p.y + p.h) return 1;
  return 0;
}

/* ---------- Visual / WCAG / ownership / ink audit ---------- */

static void push_issue(ln_fb_ctx_t *ctx, ln_fb_issue_t *issues, int max_issues, int *count,
                       const char *kind, const char *label, const char *detail,
                       ln_fb_pxrect_t rpx) {
  int idx = (*count)++;
  if (!issues || idx >= max_issues) return;
  ln_fb_issue_t *it = &issues[idx];
  ln_zero(it, sizeof(*it));
  ln_copy_str(it->kind, (int)sizeof(it->kind), kind);
  ln_copy_str(it->label, LN_FB_MAX_LABEL, label ? label : "");
  ln_copy_str(it->detail, (int)sizeof(it->detail), detail ? detail : "");
  it->rect_px = rpx;
  it->rect_pt = px_to_pt(ctx, rpx);
}

static int find_node_by_owner(const ln_fb_ctx_t *ctx, uint16_t oid) {
  if (oid == 0u) return -1;
  for (int i = 0; i < ctx->node_count; i++) {
    if (ctx->nodes[i].owner_id == oid) return i;
  }
  return -1;
}

static int is_descendant(const ln_fb_ctx_t *ctx, int child_idx, int anc_idx) {
  int cur = child_idx;
  int guard = 0;
  while (cur >= 0 && cur < ctx->node_count && guard++ < 64) {
    if (cur == anc_idx) return 1;
    cur = ctx->nodes[cur].parent_idx;
  }
  return 0;
}

int ln_fb_audit_visual(const ln_fb_ctx_t *ctx,
                       const ln_fb_audit_rules_t *rules,
                       ln_fb_issue_t *issues, int max_issues) {
  if (!ctx) return 0;
  ln_fb_audit_rules_t dflt;
  ln_fb_default_audit_rules(ctx, &dflt);
  const ln_fb_audit_rules_t *r = rules ? rules : &dflt;

  int safe_top = r->safe_top_px < 0 ? ctx->cfg.safe_top_px : r->safe_top_px;
  int safe_bot = r->safe_bottom_px <= 0 ? ctx->cfg.safe_bottom_px : r->safe_bottom_px;
  int min_c = r->min_contrast_x10 > 0 ? r->min_contrast_x10 : 45;
  int W = ctx->cfg.width_px;
  int H = ctx->cfg.height_px;
  int count = 0;

  /* 1. Blank frame check */
  if (r->check_blank) {
    uint32_t ref = ctx->fb[0] & 0x00FFFFFFu;
    int non_uniform = 0;
    int step = ln_maxi(1, ln_mini(W, H) / 120);
    for (int y = 0; y < H && !non_uniform; y += step) {
      for (int x = 0; x < W; x += step) {
        if ((ctx->fb[y * W + x] & 0x00FFFFFFu) != ref) {
          non_uniform = 1;
          break;
        }
      }
    }
    if (!non_uniform) {
      ln_fb_pxrect_t full = { 0, 0, W, H };
      push_issue((ln_fb_ctx_t *)ctx, issues, max_issues, &count,
                 "blankFrame", "framebuffer", "all sampled pixels are uniform", full);
    }
  }

  /* 2. Safe-area / punch-hole pixel leak check */
  if (r->check_clipping && safe_top > 0) {
    ln_palette_t pal = get_palette(ctx->cfg.dark);
    uint32_t canvas_bg = pal.canvas;
    int leak_x = -1, leak_y = -1;
    int ymax = ln_mini(safe_top, H);
    for (int y = 0; y < ymax && leak_x < 0; y++) {
      for (int x = 0; x < W; x++) {
        if (rgb_diff_l1(ctx->fb[y * W + x], canvas_bg) > 10) {
          leak_x = x; leak_y = y;
          break;
        }
      }
    }
    if (leak_x >= 0) {
      ln_fb_pxrect_t lrect = { leak_x, leak_y, 1, 1 };
      char det[128];
      det[0] = '\0';
      ln_append_str(det, (int)sizeof(det), "pixel leak in top safe area y=");
      ln_append_int(det, (int)sizeof(det), leak_y);
      ln_append_str(det, (int)sizeof(det), " < safeTop=");
      ln_append_int(det, (int)sizeof(det), safe_top);
      push_issue((ln_fb_ctx_t *)ctx, issues, max_issues, &count,
                 "clipped", "safeAreaTop", det, lrect);
    }
  }
  if (r->check_clipping && safe_bot < H) {
    ln_palette_t pal = get_palette(ctx->cfg.dark);
    uint32_t canvas_bg = pal.canvas;
    int leak_x = -1, leak_y = -1;
    for (int y = ln_maxi(0, safe_bot); y < H && leak_x < 0; y++) {
      for (int x = 0; x < W; x++) {
        if (rgb_diff_l1(ctx->fb[y * W + x], canvas_bg) > 10) {
          leak_x = x; leak_y = y;
          break;
        }
      }
    }
    if (leak_x >= 0) {
      ln_fb_pxrect_t lrect = { leak_x, leak_y, 1, 1 };
      char det[128];
      det[0] = '\0';
      ln_append_str(det, (int)sizeof(det), "pixel leak in bottom safe area y=");
      ln_append_int(det, (int)sizeof(det), leak_y);
      push_issue((ln_fb_ctx_t *)ctx, issues, max_issues, &count,
                 "clipped", "safeAreaBottom", det, lrect);
    }
  }

  /* 3. Per-node checks: safe area, clipping, truncation, occlusion, WCAG contrast */
  for (int i = 0; i < ctx->node_count; i++) {
    const ln_fb_node_t *n = &ctx->nodes[i];
    if (n->hidden || n->obscured) continue;
    ln_fb_pxrect_t eff = rect_intersect(n->frame_px, n->clip_px);

    if (r->check_clipping && n->emits_owner && eff.w > 0 && eff.h > 0) {
      if (safe_top > 0 && eff.y < safe_top) {
        push_issue((ln_fb_ctx_t *)ctx, issues, max_issues, &count,
                   "clipped", n->label[0] ? n->label : n->role,
                   "visible node enters top safe area", eff);
      }
      if (safe_bot < H && eff.y + eff.h > safe_bot) {
        push_issue((ln_fb_ctx_t *)ctx, issues, max_issues, &count,
                   "clipped", n->label[0] ? n->label : n->role,
                   "visible node enters bottom safe area", eff);
      }
      if (n->clipped) {
        push_issue((ln_fb_ctx_t *)ctx, issues, max_issues, &count,
                   "clipped", n->label[0] ? n->label : n->role,
                   "node extends past non-scroll clip rect", n->frame_px);
      }
    }

    if (r->check_truncation && n->truncated && eff.w > 0 && eff.h > 0) {
      push_issue((ln_fb_ctx_t *)ctx, issues, max_issues, &count,
                 "truncated", n->label[0] ? n->label : n->role,
                 "text exceeds available width/lines", eff);
    }

    if (r->check_occlusion && n->emits_owner && n->owner_id != 0u &&
        eff.w >= 4 && eff.h >= 4 && (n->is_interactive || n->is_text)) {
      /* 5-point ownership check inside visible rect */
      int ix = ln_maxi(1, eff.w / 5);
      int iy = ln_maxi(1, eff.h / 5);
      int pts[5][2] = {
        { eff.x + eff.w / 2, eff.y + eff.h / 2 },
        { eff.x + ix, eff.y + iy },
        { eff.x + eff.w - 1 - ix, eff.y + iy },
        { eff.x + ix, eff.y + eff.h - 1 - iy },
        { eff.x + eff.w - 1 - ix, eff.y + eff.h - 1 - iy }
      };
      int occ_by = -1;
      for (int k = 0; k < 5; k++) {
        int sx = ln_clampi(pts[k][0], 0, W - 1);
        int sy = ln_clampi(pts[k][1], 0, H - 1);
        uint16_t got = ctx->owner[sy * W + sx];
        if (got != n->owner_id && got != 0u) {
          int other = find_node_by_owner(ctx, got);
          if (other >= 0 && is_descendant(ctx, other, i)) continue;
          occ_by = (int)got;
          break;
        }
      }
      if (occ_by >= 0) {
        char det[128];
        det[0] = '\0';
        ln_append_str(det, (int)sizeof(det), "ownerId ");
        ln_append_int(det, (int)sizeof(det), (int)n->owner_id);
        ln_append_str(det, (int)sizeof(det), " occluded by ownerId ");
        ln_append_int(det, (int)sizeof(det), occ_by);
        push_issue((ln_fb_ctx_t *)ctx, issues, max_issues, &count,
                   "occluded", n->label[0] ? n->label : n->role, det, eff);
      }
    }

    if (r->check_contrast && n->enabled && !n->is_placeholder &&
        n->emits_owner && eff.w > 0 && eff.h > 0 &&
        (n->is_text || n->is_interactive) && (n->label[0] || n->value[0])) {
      int cx10 = ln_fb_contrast_x10(n->fg_argb, n->bg_argb);
      if (cx10 < min_c) {
        char det[128];
        det[0] = '\0';
        ln_append_str(det, (int)sizeof(det), "contrast ");
        ln_append_int(det, (int)sizeof(det), cx10 / 10);
        ln_append_str(det, (int)sizeof(det), ".");
        ln_append_int(det, (int)sizeof(det), cx10 % 10);
        ln_append_str(det, (int)sizeof(det), ":1 < min ");
        ln_append_int(det, (int)sizeof(det), min_c / 10);
        ln_append_str(det, (int)sizeof(det), ".");
        ln_append_int(det, (int)sizeof(det), min_c % 10);
        ln_append_str(det, (int)sizeof(det), ":1");
        push_issue((ln_fb_ctx_t *)ctx, issues, max_issues, &count,
                   "lowContrast", n->label[0] ? n->label : n->role, det, eff);
      }
    }
  }

  /* 4. Per-glyph contrast & final-framebuffer ink survival check */
  for (int i = 0; i < ctx->glyph_count; i++) {
    const ln_fb_glyph_t *g = &ctx->glyphs[i];
    if (g->w <= 0 || g->h <= 0) continue;
    int ni = find_node_by_owner(ctx, g->owner_id);
    if (ni >= 0) {
      const ln_fb_node_t *n = &ctx->nodes[ni];
      if (n->hidden || n->obscured || !n->enabled || n->is_placeholder) continue;
    }
    int cx10 = ln_fb_contrast_x10(g->fg_argb, g->bg_argb);
    ln_fb_pxrect_t gr = { g->x, g->y, g->w, g->h };
    const char *lbl = (ni >= 0 && ctx->nodes[ni].label[0]) ? ctx->nodes[ni].label : "glyph";
    if (r->check_contrast && cx10 < min_c) {
      char det[128];
      det[0] = '\0';
      ln_append_str(det, (int)sizeof(det), "glyph contrast ");
      ln_append_int(det, (int)sizeof(det), cx10 / 10);
      ln_append_str(det, (int)sizeof(det), ".");
      ln_append_int(det, (int)sizeof(det), cx10 % 10);
      ln_append_str(det, (int)sizeof(det), ":1 < min ");
      ln_append_int(det, (int)sizeof(det), min_c / 10);
      ln_append_str(det, (int)sizeof(det), ".");
      ln_append_int(det, (int)sizeof(det), min_c % 10);
      ln_append_str(det, (int)sizeof(det), ":1");
      push_issue((ln_fb_ctx_t *)ctx, issues, max_issues, &count,
                 "lowContrast", lbl, det, gr);
      continue;
    }
    /* Ink survival: verify glyph bbox has at least one ink pixel differing from bg_argb. */
    if (r->check_contrast && cx10 >= min_c) {
      int x0 = ln_clampi(g->x, 0, W);
      int y0 = ln_clampi(g->y, 0, H);
      int x1 = ln_clampi(g->x + g->w, 0, W);
      int y1 = ln_clampi(g->y + g->h, 0, H);
      if (x1 > x0 && y1 > y0) {
        int found = 0;
        for (int py = y0; py < y1 && !found; py++) {
          for (int px = x0; px < x1; px++) {
            if (rgb_diff_l1(ctx->fb[py * W + px], g->bg_argb) >= 16) {
              found = 1;
              break;
            }
          }
        }
        if (!found) {
          push_issue((ln_fb_ctx_t *)ctx, issues, max_issues, &count,
                     "missingInk", lbl, "glyph bbox has no visible ink over background", gr);
        }
      }
    }
  }

  return count;
}

void ln_fb_get_mem_stats(const ln_fb_ctx_t *ctx, ln_fb_mem_stats_t *out) {
  if (!ctx || !out) return;
  ln_zero(out, sizeof(*out));
  out->fb_bytes = (size_t)ctx->cfg.width_px * (size_t)ctx->cfg.height_px * sizeof(uint32_t);
  out->owner_bytes = (size_t)ctx->cfg.width_px * (size_t)ctx->cfg.height_px * sizeof(uint16_t);
  out->glyphs_bytes = (size_t)ctx->glyph_cap * sizeof(ln_fb_glyph_t);
  out->nodes_bytes = (size_t)ctx->node_cap * sizeof(ln_fb_node_t);
  out->json_nodes_bytes = (size_t)ctx->json_cap * sizeof(ln_fb_json_node_t);
  out->str_arena_bytes = (size_t)ctx->str_cap;
  out->ttf_scratch_bytes = sizeof(ln_ttf_scratch_t);
  out->total_bytes = out->fb_bytes + out->owner_bytes + out->glyphs_bytes +
                     out->nodes_bytes + out->json_nodes_bytes + out->str_arena_bytes +
                     out->ttf_scratch_bytes;
  out->glyph_count = ctx->glyph_count;
  out->node_count = ctx->node_count;
  out->json_count = ctx->json_count;
  out->str_used = ctx->str_used;
}

/* ---------- Negative-control planted defect helpers ---------- */

void ln_fb_plant_occluder(ln_fb_ctx_t *ctx, int x, int y, int w, int h,
                          uint32_t argb, uint16_t fake_owner_id) {
  if (!ctx) return;
  ln_fb_pxrect_t vp = { 0, 0, ctx->cfg.width_px, ctx->cfg.height_px };
  fill_rect(ctx, x, y, w, h, argb, 255u, vp, fake_owner_id ? fake_owner_id : 0xFFFEu);
}

void ln_fb_plant_glyph(ln_fb_ctx_t *ctx, uint16_t owner_id, uint32_t cp,
                       int x, int y, int w, int h,
                       uint32_t fg_argb, uint32_t bg_argb) {
  if (!ctx) return;
  record_glyph(ctx, owner_id, cp, x, y, w, h, fg_argb, bg_argb);
}

void ln_fb_plant_pixel_rect(ln_fb_ctx_t *ctx, int x, int y, int w, int h,
                            uint32_t argb) {
  if (!ctx) return;
  ln_fb_pxrect_t vp = { 0, 0, ctx->cfg.width_px, ctx->cfg.height_px };
  fill_rect(ctx, x, y, w, h, argb, 255u, vp, 0u);
}
