/* Native macOS ARM64 FramebufferShell host driver for Journey v2.
 *
 * Links any LeanNative native-mode app (`leannative.h`) with the freestanding
 * C99 renderer (`ln_ttf.c` + `ln_fb_core.c`) and speaks Journey v2's exact
 * 10-op JSON-lines protocol (plus `end`) over 127.0.0.1:<LEANNATIVE_DRIVER_PORT>.
 */
#include <CommonCrypto/CommonDigest.h>
#include <arpa/inet.h>
#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <netinet/in.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

#include "leannative.h"
#include "ln_fb_core.h"
#include "ln_fb_host.h"
#include "ln_ttf.h"

/* Optional app-provided capability fixture hook (override in APP_DIR/fb_caps.c). */
__attribute__((weak))
int leannative_fb_cap_handler(const char *name, const char *args_json,
                              char *out_json, size_t out_cap) {
    (void)name;
    (void)args_json;
    (void)out_json;
    (void)out_cap;
    return 0;
}

/* =========================================================================
 * Dynamic string builder
 * ========================================================================= */
typedef struct {
    char *data;
    size_t len;
    size_t cap;
} sbuf_t;

static void sbuf_init(sbuf_t *b) {
    b->cap = 256;
    b->len = 0;
    b->data = (char *)malloc(b->cap);
    if (b->data) b->data[0] = '\0';
}

static void sbuf_free(sbuf_t *b) {
    free(b->data);
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

static void sbuf_reserve(sbuf_t *b, size_t add) {
    if (!b->data) return;
    if (b->len + add + 1 <= b->cap) return;
    size_t ncap = b->cap * 2;
    while (ncap < b->len + add + 1) ncap *= 2;
    char *nd = (char *)realloc(b->data, ncap);
    if (!nd) {
        free(b->data);
        b->data = NULL;
        return;
    }
    b->data = nd;
    b->cap = ncap;
}

static void sbuf_append_len(sbuf_t *b, const char *s, size_t n) {
    sbuf_reserve(b, n);
    if (!b->data) return;
    memcpy(b->data + b->len, s, n);
    b->len += n;
    b->data[b->len] = '\0';
}

static void sbuf_append(sbuf_t *b, const char *s) {
    if (s) sbuf_append_len(b, s, strlen(s));
}

static void sbuf_putc(sbuf_t *b, char c) {
    sbuf_append_len(b, &c, 1);
}

static void sbuf_printf(sbuf_t *b, const char *fmt, ...) {
    va_list ap, ap2;
    va_start(ap, fmt);
    va_copy(ap2, ap);
    int need = vsnprintf(NULL, 0, fmt, ap);
    va_end(ap);
    if (need < 0) {
        va_end(ap2);
        return;
    }
    sbuf_reserve(b, (size_t)need);
    if (!b->data) {
        va_end(ap2);
        return;
    }
    vsnprintf(b->data + b->len, (size_t)need + 1, fmt, ap2);
    b->len += (size_t)need;
    va_end(ap2);
}

static void sbuf_json_str(sbuf_t *b, const char *s) {
    sbuf_putc(b, '"');
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
            unsigned char c = *p;
            switch (c) {
                case '"':  sbuf_append(b, "\\\""); break;
                case '\\': sbuf_append(b, "\\\\"); break;
                case '\b': sbuf_append(b, "\\b"); break;
                case '\f': sbuf_append(b, "\\f"); break;
                case '\n': sbuf_append(b, "\\n"); break;
                case '\r': sbuf_append(b, "\\r"); break;
                case '\t': sbuf_append(b, "\\t"); break;
                default:
                    if (c < 0x20) sbuf_printf(b, "\\u%04x", c);
                    else sbuf_putc(b, (char)c);
                    break;
            }
        }
    }
    sbuf_putc(b, '"');
}

static void sbuf_json_rect(sbuf_t *b, ln_fb_rect_t r) {
    float x = isfinite(r.x) ? r.x : 0.0f;
    float y = isfinite(r.y) ? r.y : 0.0f;
    float w = isfinite(r.w) ? r.w : 0.0f;
    float h = isfinite(r.h) ? r.h : 0.0f;
    sbuf_printf(b, "{\"x\":%.3f,\"y\":%.3f,\"w\":%.3f,\"h\":%.3f}", x, y, w, h);
}

/* =========================================================================
 * Minimal DOM JSON parser (preserves raw slice for exact forwarding)
 * ========================================================================= */
typedef enum {
    JV_NULL = 0,
    JV_BOOL,
    JV_NUM,
    JV_STR,
    JV_ARR,
    JV_OBJ
} jv_type_t;

typedef struct jval {
    jv_type_t type;
    bool bval;
    double nval;
    char *sval;
    const char *raw_start;
    size_t raw_len;
    struct jval *first;
    struct jval *next;
    char *key;
} jval_t;

typedef struct {
    const char *src;
    const char *p;
    const char *end;
    int depth;
} jparser_t;

static void jv_free(jval_t *v) {
    while (v) {
        jval_t *next = v->next;
        if (v->first) jv_free(v->first);
        free(v->sval);
        free(v->key);
        free(v);
        v = next;
    }
}

static void jp_ws(jparser_t *jp) {
    while (jp->p < jp->end) {
        char c = *jp->p;
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r') jp->p++;
        else break;
    }
}

static int hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return 10 + (c - 'a');
    if (c >= 'A' && c <= 'F') return 10 + (c - 'A');
    return -1;
}

static bool jp_hex4(jparser_t *jp, uint32_t *out) {
    if (jp->end - jp->p < 4) return false;
    uint32_t v = 0;
    for (int i = 0; i < 4; i++) {
        int h = hex_val(jp->p[i]);
        if (h < 0) return false;
        v = (v << 4) | (uint32_t)h;
    }
    jp->p += 4;
    *out = v;
    return true;
}

static void sbuf_utf8(sbuf_t *b, uint32_t cp) {
    if (cp <= 0x7F) {
        sbuf_putc(b, (char)cp);
    } else if (cp <= 0x7FF) {
        sbuf_putc(b, (char)(0xC0 | (cp >> 6)));
        sbuf_putc(b, (char)(0x80 | (cp & 0x3F)));
    } else if (cp <= 0xFFFF) {
        sbuf_putc(b, (char)(0xE0 | (cp >> 12)));
        sbuf_putc(b, (char)(0x80 | ((cp >> 6) & 0x3F)));
        sbuf_putc(b, (char)(0x80 | (cp & 0x3F)));
    } else if (cp <= 0x10FFFF) {
        sbuf_putc(b, (char)(0xF0 | (cp >> 18)));
        sbuf_putc(b, (char)(0x80 | ((cp >> 12) & 0x3F)));
        sbuf_putc(b, (char)(0x80 | ((cp >> 6) & 0x3F)));
        sbuf_putc(b, (char)(0x80 | (cp & 0x3F)));
    }
}

static char *jp_parse_string(jparser_t *jp) {
    if (jp->p >= jp->end || *jp->p != '"') return NULL;
    jp->p++;
    sbuf_t b;
    sbuf_init(&b);
    while (jp->p < jp->end) {
        char c = *jp->p++;
        if (c == '"') return b.data;
        if (c == '\\') {
            if (jp->p >= jp->end) break;
            char e = *jp->p++;
            switch (e) {
                case '"':  sbuf_putc(&b, '"'); break;
                case '\\': sbuf_putc(&b, '\\'); break;
                case '/':  sbuf_putc(&b, '/'); break;
                case 'b':  sbuf_putc(&b, '\b'); break;
                case 'f':  sbuf_putc(&b, '\f'); break;
                case 'n':  sbuf_putc(&b, '\n'); break;
                case 'r':  sbuf_putc(&b, '\r'); break;
                case 't':  sbuf_putc(&b, '\t'); break;
                case 'u': {
                    uint32_t cp = 0;
                    if (!jp_hex4(jp, &cp)) { sbuf_free(&b); return NULL; }
                    if (cp >= 0xD800 && cp <= 0xDBFF && jp->end - jp->p >= 6 &&
                        jp->p[0] == '\\' && jp->p[1] == 'u') {
                        jp->p += 2;
                        uint32_t lo = 0;
                        if (!jp_hex4(jp, &lo)) { sbuf_free(&b); return NULL; }
                        if (lo >= 0xDC00 && lo <= 0xDFFF) {
                            cp = 0x10000 + (((cp - 0xD800) << 10) | (lo - 0xDC00));
                        }
                    }
                    sbuf_utf8(&b, cp);
                    break;
                }
                default: sbuf_free(&b); return NULL;
            }
        } else {
            sbuf_putc(&b, c);
        }
    }
    sbuf_free(&b);
    return NULL;
}

static jval_t *jp_parse_val(jparser_t *jp) {
    if (jp->depth > 128) return NULL;
    jp_ws(jp);
    if (jp->p >= jp->end) return NULL;
    const char *start = jp->p;
    jval_t *v = (jval_t *)calloc(1, sizeof(jval_t));
    if (!v) return NULL;
    v->raw_start = start;
    char c = *jp->p;
    if (c == 'n' && jp->end - jp->p >= 4 && memcmp(jp->p, "null", 4) == 0) {
        jp->p += 4;
        v->type = JV_NULL;
    } else if (c == 't' && jp->end - jp->p >= 4 && memcmp(jp->p, "true", 4) == 0) {
        jp->p += 4;
        v->type = JV_BOOL;
        v->bval = true;
    } else if (c == 'f' && jp->end - jp->p >= 5 && memcmp(jp->p, "false", 5) == 0) {
        jp->p += 5;
        v->type = JV_BOOL;
        v->bval = false;
    } else if (c == '"') {
        char *s = jp_parse_string(jp);
        if (!s) { free(v); return NULL; }
        v->type = JV_STR;
        v->sval = s;
    } else if (c == '-' || (c >= '0' && c <= '9')) {
        char *ep = NULL;
        v->nval = strtod(jp->p, &ep);
        if (ep == jp->p) { free(v); return NULL; }
        jp->p = ep;
        v->type = JV_NUM;
    } else if (c == '[') {
        jp->p++;
        jp->depth++;
        v->type = JV_ARR;
        jval_t **tail = &v->first;
        jp_ws(jp);
        if (jp->p < jp->end && *jp->p == ']') {
            jp->p++;
        } else {
            for (;;) {
                jval_t *elem = jp_parse_val(jp);
                if (!elem) { jv_free(v); return NULL; }
                *tail = elem;
                tail = &elem->next;
                jp_ws(jp);
                if (jp->p < jp->end && *jp->p == ',') { jp->p++; continue; }
                if (jp->p < jp->end && *jp->p == ']') { jp->p++; break; }
                jv_free(v);
                return NULL;
            }
        }
        jp->depth--;
    } else if (c == '{') {
        jp->p++;
        jp->depth++;
        v->type = JV_OBJ;
        jval_t **tail = &v->first;
        jp_ws(jp);
        if (jp->p < jp->end && *jp->p == '}') {
            jp->p++;
        } else {
            for (;;) {
                jp_ws(jp);
                char *k = jp_parse_string(jp);
                if (!k) { jv_free(v); return NULL; }
                jp_ws(jp);
                if (jp->p >= jp->end || *jp->p != ':') { free(k); jv_free(v); return NULL; }
                jp->p++;
                jval_t *val = jp_parse_val(jp);
                if (!val) { free(k); jv_free(v); return NULL; }
                val->key = k;
                *tail = val;
                tail = &val->next;
                jp_ws(jp);
                if (jp->p < jp->end && *jp->p == ',') { jp->p++; continue; }
                if (jp->p < jp->end && *jp->p == '}') { jp->p++; break; }
                jv_free(v);
                return NULL;
            }
        }
        jp->depth--;
    } else {
        free(v);
        return NULL;
    }
    v->raw_len = (size_t)(jp->p - start);
    return v;
}

static jval_t *json_parse_str(const char *s, size_t len) {
    if (!s) return NULL;
    jparser_t jp = { s, s, s + len, 0 };
    jval_t *root = jp_parse_val(&jp);
    if (!root) return NULL;
    jp_ws(&jp);
    if (jp.p != jp.end) { jv_free(root); return NULL; }
    return root;
}

static const jval_t *jv_get(const jval_t *obj, const char *key) {
    if (!obj || obj->type != JV_OBJ) return NULL;
    for (const jval_t *c = obj->first; c; c = c->next) {
        if (c->key && strcmp(c->key, key) == 0) return c;
    }
    return NULL;
}

static const char *jv_str(const jval_t *v, const char *def) {
    return (v && v->type == JV_STR && v->sval) ? v->sval : def;
}

static bool jv_bool(const jval_t *v, bool def) {
    return (v && v->type == JV_BOOL) ? v->bval : def;
}

static double jv_num(const jval_t *v, double def) {
    return (v && v->type == JV_NUM) ? v->nval : def;
}

static bool jv_parse_rect(const jval_t *v, ln_fb_rect_t *out) {
    if (!v || v->type != JV_OBJ) return false;
    const jval_t *jx = jv_get(v, "x");
    const jval_t *jy = jv_get(v, "y");
    const jval_t *jw = jv_get(v, "w");
    const jval_t *jh = jv_get(v, "h");
    if (!jx || jx->type != JV_NUM || !jy || jy->type != JV_NUM ||
        !jw || jw->type != JV_NUM || !jh || jh->type != JV_NUM) {
        return false;
    }
    out->x = (float)jx->nval;
    out->y = (float)jy->nval;
    out->w = (float)jw->nval;
    out->h = (float)jh->nval;
    return true;
}

/* =========================================================================
 * SHA-256 + CRC32 + PNG writer
 * ========================================================================= */
static void sha256_hex(const void *bytes, size_t len, char out_hex[65]) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes, (CC_LONG)len, digest);
    static const char hx[] = "0123456789abcdef";
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        out_hex[i * 2] = hx[(digest[i] >> 4) & 0xF];
        out_hex[i * 2 + 1] = hx[digest[i] & 0xF];
    }
    out_hex[64] = '\0';
}

static uint32_t crc32_update(uint32_t crc, const uint8_t *buf, size_t len) {
    static uint32_t table[256];
    static int init = 0;
    if (!init) {
        for (uint32_t n = 0; n < 256; n++) {
            uint32_t c = n;
            for (int k = 0; k < 8; k++) {
                c = (c & 1) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
            }
            table[n] = c;
        }
        init = 1;
    }
    for (size_t i = 0; i < len; i++) {
        crc = table[(crc ^ buf[i]) & 0xFFu] ^ (crc >> 8);
    }
    return crc;
}

static void write_be32(uint8_t out[4], uint32_t v) {
    out[0] = (uint8_t)((v >> 24) & 0xFFu);
    out[1] = (uint8_t)((v >> 16) & 0xFFu);
    out[2] = (uint8_t)((v >> 8) & 0xFFu);
    out[3] = (uint8_t)(v & 0xFFu);
}

static int png_write_chunk(FILE *fp, const char type[4], const uint8_t *data, uint32_t len) {
    uint8_t hdr[8];
    write_be32(hdr, len);
    memcpy(hdr + 4, type, 4);
    if (fwrite(hdr, 1, 8, fp) != 8) return -1;
    if (len > 0 && fwrite(data, 1, len, fp) != len) return -1;
    uint32_t crc = 0xFFFFFFFFu;
    crc = crc32_update(crc, (const uint8_t *)type, 4);
    if (len > 0) crc = crc32_update(crc, data, len);
    crc ^= 0xFFFFFFFFu;
    uint8_t tail[4];
    write_be32(tail, crc);
    return (fwrite(tail, 1, 4, fp) == 4) ? 0 : -1;
}

static int mkdir_p_parent(const char *path) {
    char *copy = strdup(path);
    if (!copy) return -1;
    char *slash = strrchr(copy, '/');
    if (slash && slash != copy) {
        *slash = '\0';
        for (char *p = copy + 1; *p; p++) {
            if (*p == '/') {
                *p = '\0';
                if (mkdir(copy, 0755) != 0 && errno != EEXIST) { free(copy); return -1; }
                *p = '/';
            }
        }
        if (mkdir(copy, 0755) != 0 && errno != EEXIST) { free(copy); return -1; }
    }
    free(copy);
    return 0;
}

static int write_png_argb(const char *path, const uint32_t *argb, int w, int h) {
    if (!path || !argb || w <= 0 || h <= 0) return -1;
    if (mkdir_p_parent(path) != 0) return -1;

    size_t row_bytes = 1u + (size_t)w * 3u;
    size_t raw_len = row_bytes * (size_t)h;
    uint8_t *raw = (uint8_t *)malloc(raw_len);
    if (!raw) return -1;
    for (int y = 0; y < h; y++) {
        uint8_t *dst = raw + (size_t)y * row_bytes;
        *dst++ = 0; /* filter: None */
        const uint32_t *src = argb + (size_t)y * (size_t)w;
        for (int x = 0; x < w; x++) {
            uint32_t p = src[x];
            *dst++ = (uint8_t)((p >> 16) & 0xFFu);
            *dst++ = (uint8_t)((p >> 8) & 0xFFu);
            *dst++ = (uint8_t)(p & 0xFFu);
        }
    }

    uLongf zlen = compressBound((uLong)raw_len);
    uint8_t *zbuf = (uint8_t *)malloc((size_t)zlen);
    if (!zbuf) { free(raw); return -1; }
    int zrc = compress2(zbuf, &zlen, raw, (uLong)raw_len, 6);
    free(raw);
    if (zrc != Z_OK) { free(zbuf); return -1; }

    size_t tlen = strlen(path) + 5;
    char *tmp = (char *)malloc(tlen);
    if (!tmp) { free(zbuf); return -1; }
    snprintf(tmp, tlen, "%s.tmp", path);

    FILE *fp = fopen(tmp, "wb");
    if (!fp) { free(tmp); free(zbuf); return -1; }

    static const uint8_t sig[8] = {137, 80, 78, 71, 13, 10, 26, 10};
    uint8_t ihdr[13];
    write_be32(ihdr, (uint32_t)w);
    write_be32(ihdr + 4, (uint32_t)h);
    ihdr[8] = 8; /* bit depth */
    ihdr[9] = 2; /* RGB */
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;

    int rc = 0;
    if (fwrite(sig, 1, 8, fp) != 8) rc = -1;
    if (rc == 0) rc = png_write_chunk(fp, "IHDR", ihdr, 13);
    if (rc == 0) rc = png_write_chunk(fp, "IDAT", zbuf, (uint32_t)zlen);
    if (rc == 0) rc = png_write_chunk(fp, "IEND", NULL, 0);
    if (fclose(fp) != 0) rc = -1;
    free(zbuf);
    if (rc == 0 && rename(tmp, path) != 0) rc = -1;
    if (rc != 0) unlink(tmp);
    free(tmp);
    return rc;
}

/* =========================================================================
 * Host state & Lean runtime bridge
 * ========================================================================= */
#define FB_HOST_STR_ARENA_CAP 131072
#define FB_HOST_MAX_CAP_ROUNDS 16

typedef struct {
    ln_fb_ctx_t ctx;
    ln_fb_config_t cfg;
    uint32_t *fb;
    uint16_t *owner;
    ln_fb_glyph_t *glyphs;
    ln_fb_node_t *nodes;
    ln_fb_json_node_t *json_nodes;
    char *str_arena;
    ln_ttf_scratch_t *ttf_scratch;
    void *glyph_cache;

    bool booted;
    bool started;
    int64_t seq;
    char *view_json;
    size_t view_len;

    uint32_t frame_id;
    char last_hash[65];

    uint32_t *prev_pixels;
    int prev_w;
    int prev_h;

    char clipboard[16384];
} fb_host_t;

static void fb_host_free(fb_host_t *h) {
    free(h->fb);
    free(h->owner);
    free(h->glyphs);
    free(h->nodes);
    free(h->json_nodes);
    free(h->str_arena);
    free(h->ttf_scratch);
    free(h->glyph_cache);
    free(h->view_json);
    free(h->prev_pixels);
    memset(h, 0, sizeof(*h));
}

static bool parse_viewport(const char *spec, int *out_w_px, int *out_h_px, float *out_scale) {
    int w = 390, h = 844;
    float s = 2.0f;
    if (spec && spec[0]) {
        int matched = sscanf(spec, "%dx%d@%f", &w, &h, &s);
        if (matched < 2) return false;
        if (matched == 2) s = (w >= 1000) ? 3.0f : 2.0f;
    }
    if (w < 64 || h < 64 || s < 1.0f || s > 6.0f) return false;
    if (w >= 1000) {
        *out_w_px = w;
        *out_h_px = h;
    } else {
        *out_w_px = (int)llroundf((float)w * s);
        *out_h_px = (int)llroundf((float)h * s);
    }
    if (*out_w_px > 4096 || *out_h_px > 8192) return false;
    *out_scale = s;
    return true;
}

static int fb_host_init(fb_host_t *h) {
    memset(h, 0, sizeof(*h));
    ln_fb_default_config(&h->cfg);

    int w_px = 780, h_px = 1688;
    float scale = 2.0f;
    const char *vp_env = getenv("FB_VIEWPORT");
    if (!parse_viewport(vp_env, &w_px, &h_px, &scale)) {
        fprintf(stderr, "fb-shell: invalid FB_VIEWPORT='%s'\n", vp_env ? vp_env : "");
        return -1;
    }
    h->cfg.width_px = w_px;
    h->cfg.height_px = h_px;
    h->cfg.scale = scale;

    const char *st_env = getenv("FB_SAFE_TOP");
    h->cfg.safe_top_px = (st_env && st_env[0]) ? atoi(st_env) : 0;
    if (h->cfg.safe_top_px < 0) h->cfg.safe_top_px = 0;

    const char *sb_env = getenv("FB_SAFE_BOTTOM");
    h->cfg.safe_bottom_px = (sb_env && sb_env[0]) ? atoi(sb_env) : h_px;
    if (h->cfg.safe_bottom_px <= 0 || h->cfg.safe_bottom_px > h_px) {
        h->cfg.safe_bottom_px = h_px;
    }

    const char *dark_env = getenv("FB_DARK");
    h->cfg.dark = (dark_env && strcmp(dark_env, "1") == 0) ? 1 : 0;
    h->cfg.text_scale = 1.0f;

    size_t npx = (size_t)w_px * (size_t)h_px;
    h->fb = (uint32_t *)calloc(npx, sizeof(uint32_t));
    h->owner = (uint16_t *)calloc(npx, sizeof(uint16_t));
    h->glyphs = (ln_fb_glyph_t *)calloc(LN_FB_MAX_GLYPHS, sizeof(ln_fb_glyph_t));
    h->nodes = (ln_fb_node_t *)calloc(LN_FB_MAX_NODES, sizeof(ln_fb_node_t));
    h->json_nodes = (ln_fb_json_node_t *)calloc(LN_FB_MAX_JSON_NODES, sizeof(ln_fb_json_node_t));
    h->str_arena = (char *)calloc(FB_HOST_STR_ARENA_CAP, 1);
    h->ttf_scratch = (ln_ttf_scratch_t *)calloc(1, sizeof(ln_ttf_scratch_t));
    h->glyph_cache = calloc(1u, 1024u * 1024u);
    if (!h->fb || !h->owner || !h->glyphs || !h->nodes ||
        !h->json_nodes || !h->str_arena || !h->ttf_scratch || !h->glyph_cache) {
        fprintf(stderr, "fb-shell: out of memory allocating framebuffer buffers\n");
        fb_host_free(h);
        return -1;
    }
    if (ln_fb_init(&h->ctx, &h->cfg, h->fb, h->owner,
                   h->glyphs, LN_FB_MAX_GLYPHS,
                   h->nodes, LN_FB_MAX_NODES,
                   h->json_nodes, LN_FB_MAX_JSON_NODES,
                   h->str_arena, FB_HOST_STR_ARENA_CAP,
                   h->ttf_scratch) != 0) {
        fprintf(stderr, "fb-shell: ln_fb_init failed: %s\n", h->ctx.last_error);
        fb_host_free(h);
        return -1;
    }
    ln_fb_set_glyph_cache(&h->ctx, h->glyph_cache, 1024u * 1024u);
    return 0;
}

static void fb_host_hash_full(const fb_host_t *h, char out_hex[65]) {
    size_t bytes = (size_t)h->cfg.width_px * (size_t)h->cfg.height_px * sizeof(uint32_t);
    sha256_hex(h->fb, bytes, out_hex);
}

static bool fb_host_render_view(fb_host_t *h, char **err_out) {
    if (!h->view_json) {
        if (err_out) *err_out = strdup("no view rendered yet (did you call launch?)");
        return false;
    }
    if (ln_fb_render_wire_json(&h->ctx, h->view_json, (int)h->view_len) != 0) {
        if (err_out) *err_out = strdup(h->ctx.last_error[0] ? h->ctx.last_error : "ln_fb_render_wire_json failed");
        return false;
    }
    return true;
}

static bool fb_host_rerender(fb_host_t *h, char **err_out) {
    if (ln_fb_render_last(&h->ctx) != 0) {
        return fb_host_render_view(h, err_out);
    }
    return true;
}

static bool fb_host_handle_cap(fb_host_t *h, const char *name, const char *args_raw,
                               size_t args_len, const jval_t *args_val, sbuf_t *result_out) {
    char *args_copy = (char *)malloc(args_len + 1);
    if (args_copy) {
        memcpy(args_copy, args_raw ? args_raw : "null", args_len);
        args_copy[args_len] = '\0';
    }
    char custom_buf[4096];
    custom_buf[0] = '\0';
    if (leannative_fb_cap_handler(name, args_copy ? args_copy : "null", custom_buf, sizeof(custom_buf)) == 1) {
        free(args_copy);
        sbuf_append(result_out, custom_buf[0] ? custom_buf : "null");
        return true;
    }
    free(args_copy);

    if (strcmp(name, "open") == 0) {
        sbuf_append(result_out, "{\"ok\":true}");
        return true;
    }
    if (strcmp(name, "build") == 0) {
        sbuf_append(result_out, "{\"debug\":true}");
        return true;
    }
    if (strcmp(name, "appearance") == 0) {
        const char *mode = jv_str(jv_get(args_val, "dark"), NULL);
        const jval_t *dark_v = jv_get(args_val, "dark");
        if (dark_v && dark_v->type == JV_BOOL) {
            h->cfg.dark = dark_v->bval ? 1 : 0;
        } else {
            if (!mode) mode = jv_str(jv_get(args_val, "mode"), NULL);
            if (!mode) mode = jv_str(jv_get(args_val, "value"), NULL);
            if (mode) {
                if (strcmp(mode, "dark") == 0) h->cfg.dark = 1;
                else if (strcmp(mode, "light") == 0) h->cfg.dark = 0;
            }
        }
        ln_fb_set_config(&h->ctx, &h->cfg);
        sbuf_append(result_out, "{\"ok\":true}");
        return true;
    }
    if (strcmp(name, "device") == 0) {
        sbuf_append(result_out, "{\"idiom\":\"phone\"}");
        return true;
    }
    if (strcmp(name, "conditions") == 0) {
        sbuf_printf(result_out,
                    "{\"network\":\"wifi\",\"online\":true,\"lowPower\":false,"
                    "\"thermal\":\"nominal\",\"reduceMotion\":false,\"dark\":%s}",
                    h->cfg.dark ? "true" : "false");
        return true;
    }
    if (strcmp(name, "clipboard.set") == 0) {
        const char *txt = jv_str(jv_get(args_val, "text"), NULL);
        if (!txt) txt = jv_str(jv_get(args_val, "value"), "");
        snprintf(h->clipboard, sizeof(h->clipboard), "%s", txt);
        sbuf_append(result_out, "{\"ok\":true}");
        return true;
    }
    if (strcmp(name, "clipboard.get") == 0) {
        sbuf_append(result_out, "{\"text\":");
        sbuf_json_str(result_out, h->clipboard);
        sbuf_putc(result_out, '}');
        return true;
    }
    sbuf_append(result_out, "{\"ok\":false,\"error\":\"unsupported-cap\"}");
    return false;
}

static bool fb_host_absorb_reply(fb_host_t *h, char *reply, bool *out_had_caps, char **err_out) {
    if (out_had_caps) *out_had_caps = false;
    if (!reply) {
        if (err_out) *err_out = strdup("Lean runtime returned NULL");
        return false;
    }
    jval_t *root = json_parse_str(reply, strlen(reply));
    if (!root || root->type != JV_OBJ) {
        if (err_out) *err_out = strdup("Lean runtime returned invalid JSON");
        jv_free(root);
        free(reply);
        return false;
    }
    const jval_t *err_v = jv_get(root, "error");
    if (err_v && err_v->type == JV_STR) {
        const char *detail = jv_str(jv_get(root, "detail"), "");
        sbuf_t eb;
        sbuf_init(&eb);
        if (detail[0]) sbuf_printf(&eb, "lean error: %s (%s)", err_v->sval, detail);
        else sbuf_printf(&eb, "lean error: %s", err_v->sval);
        if (err_out) *err_out = eb.data;
        else sbuf_free(&eb);
        jv_free(root);
        free(reply);
        return false;
    }
    const jval_t *seq_v = jv_get(root, "seq");
    if (seq_v && seq_v->type == JV_NUM) {
        h->seq = (int64_t)llround(seq_v->nval);
    }
    const jval_t *view_v = jv_get(root, "view");
    if (view_v && view_v->raw_start && view_v->raw_len > 0) {
        char *nv = (char *)malloc(view_v->raw_len + 1);
        if (nv) {
            memcpy(nv, view_v->raw_start, view_v->raw_len);
            nv[view_v->raw_len] = '\0';
            free(h->view_json);
            h->view_json = nv;
            h->view_len = view_v->raw_len;
        }
    }
    const jval_t *caps_v = jv_get(root, "caps");
    if (caps_v && caps_v->type == JV_ARR && caps_v->first) {
        if (out_had_caps) *out_had_caps = true;
        for (const jval_t *c = caps_v->first; c; c = c->next) {
            int64_t id = (int64_t)llround(jv_num(jv_get(c, "id"), -1));
            const char *name = jv_str(jv_get(c, "name"), "");
            const jval_t *args_v = jv_get(c, "args");
            sbuf_t res_json;
            sbuf_init(&res_json);
            (void)fb_host_handle_cap(h, name,
                                     args_v ? args_v->raw_start : "null",
                                     args_v ? args_v->raw_len : 4,
                                     args_v, &res_json);
            sbuf_t cap_msg;
            sbuf_init(&cap_msg);
            sbuf_printf(&cap_msg, "{\"id\":%lld,\"result\":%s}", (long long)id, res_json.data);
            leannative_cap_result(cap_msg.data);
            sbuf_free(&cap_msg);
            sbuf_free(&res_json);
        }
    }
    jv_free(root);
    free(reply);
    return true;
}

static bool fb_host_drain_all(fb_host_t *h, char *initial_reply, char **err_out) {
    bool had_caps = false;
    if (initial_reply) {
        if (!fb_host_absorb_reply(h, initial_reply, &had_caps, err_out)) return false;
    } else {
        char *r = leannative_drain();
        if (!fb_host_absorb_reply(h, r, &had_caps, err_out)) return false;
    }
    for (int round = 0; round < FB_HOST_MAX_CAP_ROUNDS; round++) {
        if (!had_caps) break;
        char *r = leannative_drain();
        if (!fb_host_absorb_reply(h, r, &had_caps, err_out)) return false;
    }
    return true;
}

/* =========================================================================
 * Target / Scope resolution (strict count == 1, rowKey policy)
 * ========================================================================= */
static void strip_zero_width(const char *src, char *dst, size_t cap) {
    size_t o = 0;
    if (!src || cap == 0) { if (cap) dst[0] = '\0'; return; }
    const unsigned char *p = (const unsigned char *)src;
    while (*p && o + 1 < cap) {
        if (p[0] == 0xE2 && p[1] == 0x80 && (p[2] == 0x8B || p[2] == 0x8C || p[2] == 0x8D)) {
            p += 3;
            continue;
        }
        if (p[0] == 0xEF && p[1] == 0xBB && p[2] == 0xBF) {
            p += 3;
            continue;
        }
        dst[o++] = (char)*p++;
    }
    dst[o] = '\0';
}

static bool str_eq_zw(const char *a, const char *b) {
    char sa[LN_FB_MAX_TEXT], sb[LN_FB_MAX_TEXT];
    strip_zero_width(a, sa, sizeof(sa));
    strip_zero_width(b, sb, sizeof(sb));
    return strcmp(sa, sb) == 0;
}

static bool str_contains_zw(const char *hay, const char *needle) {
    char sh[LN_FB_MAX_TEXT], sn[LN_FB_MAX_TEXT];
    strip_zero_width(hay, sh, sizeof(sh));
    strip_zero_width(needle, sn, sizeof(sn));
    return sn[0] == '\0' || strstr(sh, sn) != NULL;
}

static bool node_is_row(const ln_fb_node_t *n) {
    return n->is_row_container || strcmp(n->role, "row") == 0;
}

static bool is_in_subtree(const ln_fb_ctx_t *ctx, int anc_idx, int node_idx) {
    int cur = node_idx;
    for (int fuel = ctx->node_count + 1; fuel > 0 && cur >= 0 && cur < ctx->node_count; fuel--) {
        if (cur == anc_idx) return true;
        cur = ctx->nodes[cur].parent_idx;
    }
    return false;
}

static bool row_key_matches(const char *node_rk, const char *want) {
    if (!node_rk || !node_rk[0] || !want || !want[0]) return false;
    if (strcmp(node_rk, want) == 0) return true;
    if (strncmp(node_rk, "rowKey:", 7) == 0 && strcmp(node_rk + 7, want) == 0) return true;
    return false;
}

static bool has_row_ancestor_with_key(const ln_fb_ctx_t *ctx, int node_idx, const char *want) {
    int cur = node_idx;
    for (int fuel = ctx->node_count + 1; fuel > 0 && cur >= 0 && cur < ctx->node_count; fuel--) {
        const ln_fb_node_t *n = &ctx->nodes[cur];
        if (node_is_row(n) && row_key_matches(n->row_key, want)) return true;
        cur = n->parent_idx;
    }
    return false;
}

static const char *wire_role_of(const ln_fb_node_t *n) {
    if (strcmp(n->role, "sectionHeader") == 0 || strcmp(n->role, "sectionFooter") == 0) {
        return "text";
    }
    return n->role;
}

static bool role_matches(const ln_fb_node_t *n, const char *want_role) {
    if (!want_role || !want_role[0] || strcmp(want_role, "other") == 0) return true;
    const char *have = wire_role_of(n);
    if (strcmp(have, want_role) == 0 || strcmp(n->role, want_role) == 0) return true;
    if (strcmp(want_role, "field") == 0) {
        return strcmp(n->role, "secureField") == 0 || strcmp(n->role, "textArea") == 0;
    }
    return false;
}

static bool label_matches(const ln_fb_ctx_t *ctx, int idx, const char *want_role, const char *want_label) {
    if (!want_label || !want_label[0]) return true;
    const ln_fb_node_t *n = &ctx->nodes[idx];
    if (str_eq_zw(n->label, want_label)) return true;
    if (strcmp(want_role, "field") == 0 || strcmp(want_role, "secureField") == 0 ||
        strcmp(want_role, "textArea") == 0) {
        if (n->has_placeholder && str_eq_zw(n->placeholder, want_label)) return true;
    }
    if (strcmp(want_role, "text") == 0) {
        if (str_eq_zw(n->value, want_label)) return true;
    }
    if ((strcmp(want_role, "row") == 0 || strcmp(want_role, "tab") == 0) && !n->label[0]) {
        for (int i = 0; i < ctx->node_count; i++) {
            if (i == idx || ctx->nodes[i].hidden) continue;
            if (is_in_subtree(ctx, idx, i) && str_eq_zw(ctx->nodes[i].label, want_label)) return true;
        }
    }
    return false;
}

static bool scope_contains_row_key(const jval_t *scope, char out_want[160]) {
    if (!scope || scope->type != JV_OBJ) return false;
    const char *kind = jv_str(jv_get(scope, "kind"), "any");
    if (strcmp(kind, "rowKey") == 0) {
        const char *d = jv_str(jv_get(scope, "domain"), "");
        const char *k = jv_str(jv_get(scope, "key"), "");
        snprintf(out_want, 160, "%s:%s", d, k);
        return true;
    }
    if (strcmp(kind, "nth") == 0) {
        return scope_contains_row_key(jv_get(scope, "scope"), out_want);
    }
    if (strcmp(kind, "inside") == 0) {
        return scope_contains_row_key(jv_get(scope, "outer"), out_want) ||
               scope_contains_row_key(jv_get(scope, "inner"), out_want);
    }
    return false;
}

static bool filter_by_scope(const ln_fb_ctx_t *ctx, const jval_t *scope,
                            const bool *in_mask, bool *out_mask, char **err_out) {
    int n = ctx->node_count;
    if (!scope || scope->type != JV_OBJ) {
        memcpy(out_mask, in_mask, (size_t)n * sizeof(bool));
        return true;
    }
    const char *kind = jv_str(jv_get(scope, "kind"), "any");
    if (strcmp(kind, "any") == 0) {
        memcpy(out_mask, in_mask, (size_t)n * sizeof(bool));
        return true;
    }
    memset(out_mask, 0, (size_t)n * sizeof(bool));

    if (strcmp(kind, "inScreen") == 0 || strcmp(kind, "inSheet") == 0 || strcmp(kind, "inAlert") == 0) {
        const char *want_role = strcmp(kind, "inScreen") == 0 ? "screen"
                              : strcmp(kind, "inSheet") == 0  ? "sheet"
                                                               : "alert";
        const char *title = jv_str(jv_get(scope, "title"), "");
        for (int c = 0; c < n; c++) {
            const ln_fb_node_t *cn = &ctx->nodes[c];
            if (strcmp(cn->role, want_role) != 0) continue;
            if (title[0] && !str_eq_zw(cn->label, title)) continue;
            for (int i = 0; i < n; i++) {
                if (in_mask[i] && is_in_subtree(ctx, c, i)) out_mask[i] = true;
            }
        }
        return true;
    }
    if (strcmp(kind, "inStatusBar") == 0) {
        for (int i = 0; i < n; i++) {
            if (!in_mask[i]) continue;
            if (strcmp(ctx->nodes[i].role, "statusBadge") == 0 ||
                strcmp(ctx->nodes[i].container, "statusBar") == 0) {
                out_mask[i] = true;
            }
        }
        return true;
    }
    if (strcmp(kind, "inDock") == 0) {
        for (int c = 0; c < n; c++) {
            const ln_fb_node_t *cn = &ctx->nodes[c];
            if (strcmp(cn->role, "tabBar") != 0 && strcmp(cn->role, "dockItem") != 0 &&
                strcmp(cn->container, "dock") != 0) {
                continue;
            }
            for (int i = 0; i < n; i++) {
                if (in_mask[i] && (is_in_subtree(ctx, c, i) || strcmp(ctx->nodes[i].container, "dock") == 0)) {
                    out_mask[i] = true;
                }
            }
        }
        return true;
    }
    if (strcmp(kind, "inKeyboard") == 0) {
        for (int c = 0; c < n; c++) {
            const ln_fb_node_t *cn = &ctx->nodes[c];
            if (strcmp(cn->role, "keyboard") != 0 && strcmp(cn->container, "keyboard") != 0) continue;
            for (int i = 0; i < n; i++) {
                if (in_mask[i] && is_in_subtree(ctx, c, i)) out_mask[i] = true;
            }
        }
        return true;
    }
    if (strcmp(kind, "inRowContaining") == 0) {
        const char *anchor = jv_str(jv_get(scope, "anchor"), "");
        for (int r = 0; r < n; r++) {
            if (!node_is_row(&ctx->nodes[r])) continue;
            bool hit = false;
            for (int d = 0; d < n; d++) {
                if (!is_in_subtree(ctx, r, d)) continue;
                if (str_contains_zw(ctx->nodes[d].label, anchor) ||
                    str_contains_zw(ctx->nodes[d].value, anchor)) {
                    hit = true;
                    break;
                }
            }
            if (hit) {
                for (int i = 0; i < n; i++) {
                    if (in_mask[i] && is_in_subtree(ctx, r, i)) out_mask[i] = true;
                }
            }
        }
        return true;
    }
    if (strcmp(kind, "rowKey") == 0) {
        const char *d = jv_str(jv_get(scope, "domain"), "");
        const char *k = jv_str(jv_get(scope, "key"), "");
        char want[160];
        snprintf(want, sizeof(want), "%s:%s", d, k);
        /* Explicit refusal if any static/non-row node directly carries this rowKey. */
        for (int i = 0; i < n; i++) {
            const ln_fb_node_t *nd = &ctx->nodes[i];
            if (row_key_matches(nd->row_key, want) && !has_row_ancestor_with_key(ctx, i, want)) {
                sbuf_t eb;
                sbuf_init(&eb);
                sbuf_printf(&eb, "Scope.rowKey %s is forbidden on static control %s \"%s\"",
                            want, nd->role, nd->label);
                if (err_out) *err_out = eb.data;
                else sbuf_free(&eb);
                return false;
            }
        }
        for (int i = 0; i < n; i++) {
            if (in_mask[i] && has_row_ancestor_with_key(ctx, i, want)) out_mask[i] = true;
        }
        return true;
    }
    if (strcmp(kind, "nth") == 0) {
        return filter_by_scope(ctx, jv_get(scope, "scope"), in_mask, out_mask, err_out);
    }
    if (strcmp(kind, "inside") == 0) {
        bool mid[LN_FB_MAX_NODES];
        if (!filter_by_scope(ctx, jv_get(scope, "outer"), in_mask, mid, err_out)) return false;
        return filter_by_scope(ctx, jv_get(scope, "inner"), mid, out_mask, err_out);
    }
    sbuf_t eb;
    sbuf_init(&eb);
    sbuf_printf(&eb, "unknown scope kind: %s", kind);
    if (err_out) *err_out = eb.data;
    else sbuf_free(&eb);
    return false;
}

static int resolve_target(const ln_fb_ctx_t *ctx, const jval_t *target, char **err_out) {
    if (!target || target->type != JV_OBJ) {
        if (err_out) *err_out = strdup("missing target object");
        return -1;
    }
    const char *role = jv_str(jv_get(target, "role"), "other");
    const char *label = jv_str(jv_get(target, "label"), "");
    const jval_t *scope = jv_get(target, "scope");
    int n = ctx->node_count;

    bool pool[LN_FB_MAX_NODES];
    bool scoped[LN_FB_MAX_NODES];
    for (int i = 0; i < n; i++) pool[i] = (ctx->nodes[i].hidden == 0);
    if (!filter_by_scope(ctx, scope, pool, scoped, err_out)) return -1;

    bool has_tabbar = false;
    if (strcmp(role, "tab") == 0) {
        for (int i = 0; i < n; i++) {
            if (!ctx->nodes[i].hidden && strcmp(ctx->nodes[i].role, "tabBar") == 0) {
                has_tabbar = true;
                break;
            }
        }
    }

    int matches[LN_FB_MAX_NODES];
    int mcount = 0;
    for (int i = 0; i < n; i++) {
        if (!scoped[i]) continue;
        const ln_fb_node_t *nd = &ctx->nodes[i];
        if (strcmp(role, "tab") == 0 && has_tabbar && strcmp(nd->role, "tab") != 0) continue;
        if (!role_matches(nd, role)) continue;
        if (!label_matches(ctx, i, role, label)) continue;
        matches[mcount++] = i;
    }

    char rk_want[160];
    rk_want[0] = '\0';
    if (scope_contains_row_key(scope, rk_want) && mcount == 0) {
        /* Refuse explicitly when Scope.rowKey targets a static control outside any keyed row. */
        for (int i = 0; i < n; i++) {
            if (!pool[i]) continue;
            const ln_fb_node_t *nd = &ctx->nodes[i];
            if (!role_matches(nd, role) || !label_matches(ctx, i, role, label)) continue;
            if (!has_row_ancestor_with_key(ctx, i, rk_want)) {
                sbuf_t eb;
                sbuf_init(&eb);
                sbuf_printf(&eb, "Scope.rowKey %s is forbidden on static control %s \"%s\"",
                            rk_want, nd->role, nd->label);
                if (err_out) *err_out = eb.data;
                else sbuf_free(&eb);
                return -1;
            }
        }
    }

    const char *skind = scope ? jv_str(jv_get(scope, "kind"), "any") : "any";
    if (strcmp(skind, "nth") == 0) {
        int idx = (int)llround(jv_num(jv_get(scope, "index"), -1));
        if (idx >= 0 && idx < mcount) return matches[idx];
        sbuf_t eb;
        sbuf_init(&eb);
        sbuf_printf(&eb, "target not found: %s \"%s\" (nth=%d, count=%d)", role, label, idx, mcount);
        if (err_out) *err_out = eb.data;
        else sbuf_free(&eb);
        return -1;
    }

    if (mcount == 1) return matches[0];
    sbuf_t eb;
    sbuf_init(&eb);
    if (mcount == 0) {
        sbuf_printf(&eb, "target not found: %s \"%s\"", role, label);
    } else {
        sbuf_printf(&eb, "ambiguous target (%d matches): %s \"%s\"", mcount, role, label);
    }
    if (err_out) *err_out = eb.data;
    else sbuf_free(&eb);
    return -1;
}

/* =========================================================================
 * Node geometry & hit-test helpers
 * ========================================================================= */
static ln_fb_pxrect_t intersect_px(ln_fb_pxrect_t a, ln_fb_pxrect_t b) {
    int x0 = a.x > b.x ? a.x : b.x;
    int y0 = a.y > b.y ? a.y : b.y;
    int x1 = (a.x + a.w) < (b.x + b.w) ? (a.x + a.w) : (b.x + b.w);
    int y1 = (a.y + a.h) < (b.y + b.h) ? (a.y + a.h) : (b.y + b.h);
    ln_fb_pxrect_t r = {x0, y0, x1 > x0 ? x1 - x0 : 0, y1 > y0 ? y1 - y0 : 0};
    return r;
}

static bool hit_matches_target(const ln_fb_ctx_t *ctx, int hit_idx, int target_idx) {
    if (hit_idx < 0 || hit_idx >= ctx->node_count) return false;
    if (hit_idx == target_idx) return true;
    /* Allow tapping a child label/icon rendered inside a button, row, or tab. */
    if (is_in_subtree(ctx, target_idx, hit_idx)) return true;
    /* Allow tapping a row's interactive overlay belonging to the same wire_path. */
    const ln_fb_node_t *h = &ctx->nodes[hit_idx];
    const ln_fb_node_t *t = &ctx->nodes[target_idx];
    if (h->wire_path_len == t->wire_path_len && h->wire_path_len > 0 &&
        memcmp(h->wire_path, t->wire_path, (size_t)h->wire_path_len * sizeof(int)) == 0 &&
        strcmp(h->role, t->role) == 0 && h->tab_index == t->tab_index) {
        return true;
    }
    return false;
}

static bool dispatch_wire_event(fb_host_t *h, const int *path, int path_len,
                                const char *event_json, char **err_out) {
    sbuf_t msg;
    sbuf_init(&msg);
    sbuf_printf(&msg, "{\"seq\":%lld,\"path\":[", (long long)h->seq);
    for (int i = 0; i < path_len; i++) {
        if (i > 0) sbuf_putc(&msg, ',');
        sbuf_printf(&msg, "%d", path[i]);
    }
    sbuf_printf(&msg, "],\"event\":%s}", event_json);
    char *reply = leannative_event(msg.data);
    sbuf_free(&msg);
    if (!fb_host_drain_all(h, reply, err_out)) return false;
    return fb_host_render_view(h, err_out);
}

static bool node_toggle_is_on(const ln_fb_node_t *n) {
    if (n->toggle_on) return true;
    return strcmp(n->value, "1") == 0 || strcasecmp(n->value, "on") == 0 ||
           strcasecmp(n->value, "true") == 0;
}

static bool pointer_check_and_point(fb_host_t *h, int *io_idx, const jval_t *target,
                                    const jval_t *offset_v, int *out_px, int *out_py,
                                    char **err_out) {
    ln_fb_pxrect_t vis = intersect_px(h->ctx.nodes[*io_idx].frame_px, h->ctx.nodes[*io_idx].clip_px);
    if (vis.w <= 0 || vis.h <= 0 || h->ctx.nodes[*io_idx].clipped) {
        (void)ln_fb_scroll_into_view(&h->ctx, *io_idx);
        *io_idx = resolve_target(&h->ctx, target, err_out);
        if (*io_idx < 0) return false;
        vis = intersect_px(h->ctx.nodes[*io_idx].frame_px, h->ctx.nodes[*io_idx].clip_px);
    }
    /* Retry once if node was just below or above the scroll fold. */
    if (vis.w <= 0 || vis.h <= 0) {
        int dy = h->ctx.nodes[*io_idx].frame_px.y - h->ctx.scroll_area_top_px;
        ln_fb_set_scroll(&h->ctx, dy);
        *io_idx = resolve_target(&h->ctx, target, err_out);
        if (*io_idx < 0) return false;
        vis = intersect_px(h->ctx.nodes[*io_idx].frame_px, h->ctx.nodes[*io_idx].clip_px);
    }
    if (vis.w <= 0 || vis.h <= 0) {
        if (err_out) *err_out = strdup("target is off screen or zero-sized");
        return false;
    }

    int px = vis.x + vis.w / 2;
    int py = vis.y + vis.h / 2;
    if (offset_v && offset_v->type == JV_OBJ) {
        float ox = (float)jv_num(jv_get(offset_v, "x"), 0.0);
        float oy = (float)jv_num(jv_get(offset_v, "y"), 0.0);
        px = h->ctx.nodes[*io_idx].frame_px.x + (int)llroundf(ox * h->cfg.scale);
        py = h->ctx.nodes[*io_idx].frame_px.y + (int)llroundf(oy * h->cfg.scale);
        if (px < vis.x || px >= vis.x + vis.w || py < vis.y || py >= vis.y + vis.h) {
            if (err_out) *err_out = strdup("press offset is outside visible target rect");
            return false;
        }
    }

    const ln_fb_node_t *nd = &h->ctx.nodes[*io_idx];
    if (!nd->enabled) {
        sbuf_t eb;
        sbuf_init(&eb);
        sbuf_printf(&eb, "target %s \"%s\" is disabled", nd->role, nd->label);
        if (err_out) *err_out = eb.data;
        else sbuf_free(&eb);
        return false;
    }
    if (nd->obscured) {
        sbuf_t eb;
        sbuf_init(&eb);
        sbuf_printf(&eb, "target %s \"%s\" is obscured", nd->role, nd->label);
        if (err_out) *err_out = eb.data;
        else sbuf_free(&eb);
        return false;
    }

    int hit = ln_fb_hit_test(&h->ctx, px, py);
    if (!hit_matches_target(&h->ctx, hit, *io_idx)) {
        /* Try a couple interior sample points if the exact midpoint hit a seam. */
        int found_hit = -1;
        int sx[4] = { vis.x + vis.w / 4, vis.x + (vis.w * 3) / 4, vis.x + vis.w / 2, vis.x + vis.w / 2 };
        int sy[4] = { vis.y + vis.h / 2, vis.y + vis.h / 2, vis.y + vis.h / 4, vis.y + (vis.h * 3) / 4 };
        if (!offset_v || offset_v->type != JV_OBJ) {
            for (int i = 0; i < 4; i++) {
                int h2 = ln_fb_hit_test(&h->ctx, sx[i], sy[i]);
                if (hit_matches_target(&h->ctx, h2, *io_idx)) {
                    px = sx[i];
                    py = sy[i];
                    found_hit = h2;
                    break;
                }
            }
        }
        if (found_hit < 0) {
            sbuf_t eb;
            sbuf_init(&eb);
            if (hit >= 0 && hit < h->ctx.node_count) {
                sbuf_printf(&eb, "hit-test at (%d,%d) blocked by %s \"%s\" instead of %s \"%s\"",
                            px, py, h->ctx.nodes[hit].role, h->ctx.nodes[hit].label,
                            nd->role, nd->label);
            } else {
                sbuf_printf(&eb, "hit-test at (%d,%d) missed target %s \"%s\" (hit=-1)",
                            px, py, nd->role, nd->label);
            }
            if (err_out) *err_out = eb.data;
            else sbuf_free(&eb);
            return false;
        }
    }

    *out_px = px;
    *out_py = py;
    return true;
}

static bool fire_tap_for_node(fb_host_t *h, int idx, int px, int py, char **err_out) {
    const ln_fb_node_t *nd = &h->ctx.nodes[idx];
    char ev[256];
    if (strcmp(nd->role, "toggle") == 0) {
        bool next = !node_toggle_is_on(nd);
        snprintf(ev, sizeof(ev), "{\"k\":\"toggle\",\"value\":%s}", next ? "true" : "false");
    } else if (strcmp(nd->role, "disclosure") == 0) {
        bool next = !nd->expanded;
        snprintf(ev, sizeof(ev), "{\"k\":\"toggle\",\"value\":%s}", next ? "true" : "false");
    } else if (strcmp(nd->role, "tab") == 0) {
        snprintf(ev, sizeof(ev), "{\"k\":\"select\",\"value\":%d}", nd->tab_index);
    } else if (strcmp(nd->role, "navBack") == 0 || strcmp(nd->role, "sheet") == 0) {
        snprintf(ev, sizeof(ev), "{\"k\":\"dismiss\"}");
    } else if (strcmp(nd->role, "stepper") == 0) {
        int delta = ln_fb_stepper_hit_delta(&h->ctx, idx, px, py);
        if (delta == 0) delta = (nd->stepper_val < nd->stepper_hi) ? 1 : -1;
        int nv = nd->stepper_val + delta;
        if (nv < nd->stepper_lo) nv = nd->stepper_lo;
        if (nv > nd->stepper_hi) nv = nd->stepper_hi;
        snprintf(ev, sizeof(ev), "{\"k\":\"select\",\"value\":%d}", nv);
    } else if (strcmp(nd->role, "field") == 0 || strcmp(nd->role, "secureField") == 0 ||
               strcmp(nd->role, "textArea") == 0) {
        ln_fb_set_focus(&h->ctx, nd->wire_path, nd->wire_path_len);
        return fb_host_rerender(h, err_out);
    } else if (strcmp(nd->role, "picker") == 0) {
        ln_fb_set_picker_open(&h->ctx, nd->wire_path, nd->wire_path_len);
        return fb_host_rerender(h, err_out);
    } else {
        snprintf(ev, sizeof(ev), "{\"k\":\"click\"}");
    }
    return dispatch_wire_event(h, nd->wire_path, nd->wire_path_len, ev, err_out);
}

/* =========================================================================
 * Protocol command handlers
 * ========================================================================= */
static void reply_error(sbuf_t *out, const char *err, int snapshots) {
    sbuf_append(out, "{\"ok\":false,\"error\":");
    sbuf_json_str(out, err ? err : "error");
    sbuf_printf(out, ",\"snapshots\":%d}", snapshots);
}

static void handle_command(fb_host_t *h, const jval_t *cmd, sbuf_t *out, bool *ended) {
    if (!cmd || cmd->type != JV_OBJ) {
        reply_error(out, "not a JSON object", 0);
        return;
    }
    const char *op = jv_str(jv_get(cmd, "op"), "");

    if (strcmp(op, "end") == 0) {
        *ended = true;
        sbuf_append(out, "{\"ok\":true,\"snapshots\":0}");
        return;
    }
    if (strcmp(op, "log") == 0) {
        fprintf(stderr, "journey: %s\n", jv_str(jv_get(cmd, "message"), ""));
        sbuf_append(out, "{\"ok\":true,\"snapshots\":0}");
        return;
    }
    if (strcmp(op, "fail") == 0) {
        fprintf(stderr, "journey FAIL: %s\n", jv_str(jv_get(cmd, "message"), ""));
        sbuf_append(out, "{\"ok\":true,\"snapshots\":0}");
        return;
    }
    if (strcmp(op, "launch") == 0) {
        const jval_t *env = jv_get(cmd, "env");
        if (env && env->type == JV_OBJ) {
            for (const jval_t *kv = env->first; kv; kv = kv->next) {
                if (kv->key && kv->type == JV_STR && kv->sval) {
                    setenv(kv->key, kv->sval, 1);
                }
            }
        }
        char *err = NULL;
        if (!h->booted) {
            if (leannative_boot() != 0) {
                reply_error(out, "leannative_boot failed", 0);
                return;
            }
            h->booted = true;
        }
        char *initial = h->started ? leannative_drain() : leannative_start();
        h->started = true;
        if (!fb_host_drain_all(h, initial, &err) || !fb_host_render_view(h, &err)) {
            reply_error(out, err ? err : "launch failed", 0);
            free(err);
            return;
        }
        h->frame_id = 0;
        h->last_hash[0] = '\0';
        free(h->prev_pixels);
        h->prev_pixels = NULL;
        h->prev_w = 0;
        h->prev_h = 0;
        sbuf_append(out, "{\"ok\":true,\"snapshots\":0}");
        return;
    }
    if (strcmp(op, "snapshot") == 0) {
        bool include_hidden = jv_bool(jv_get(cmd, "includeHidden"), false);
        char *err = NULL;
        if (!h->started || !fb_host_drain_all(h, NULL, &err) || !fb_host_render_view(h, &err)) {
            reply_error(out, err ? err : "snapshot before launch", 1);
            free(err);
            return;
        }
        h->frame_id++;
        fb_host_hash_full(h, h->last_hash);

        ln_fb_rect_t vp = {0.0f, 0.0f,
                           (float)h->cfg.width_px / h->cfg.scale,
                           (float)h->cfg.height_px / h->cfg.scale};
        ln_fb_rect_t sa = {0.0f,
                           (float)h->cfg.safe_top_px / h->cfg.scale,
                           vp.w,
                           (float)(h->cfg.safe_bottom_px - h->cfg.safe_top_px) / h->cfg.scale};
        if (sa.h < 0.0f) sa.h = 0.0f;

        sbuf_printf(out, "{\"ok\":true,\"frameId\":%u,\"viewport\":", h->frame_id);
        sbuf_json_rect(out, vp);
        sbuf_append(out, ",\"safeArea\":");
        sbuf_json_rect(out, sa);
        sbuf_append(out, ",\"nodes\":[");
        bool first = true;
        for (int i = 0; i < h->ctx.node_count; i++) {
            const ln_fb_node_t *nd = &h->ctx.nodes[i];
            if (!include_hidden && nd->hidden) continue;
            if (!first) sbuf_putc(out, ',');
            first = false;
            sbuf_append(out, "{\"handle\":");
            sbuf_json_str(out, nd->handle);
            sbuf_append(out, ",\"parent\":");
            if (nd->parent_idx >= 0 && nd->parent[0]) sbuf_json_str(out, nd->parent);
            else sbuf_append(out, "null");
            sbuf_append(out, ",\"role\":");
            sbuf_json_str(out, wire_role_of(nd));
            sbuf_append(out, ",\"label\":");
            sbuf_json_str(out, nd->label);
            sbuf_append(out, ",\"value\":");
            sbuf_json_str(out, nd->value);
            sbuf_append(out, ",\"placeholder\":");
            if (nd->has_placeholder) sbuf_json_str(out, nd->placeholder);
            else sbuf_append(out, "null");
            sbuf_printf(out,
                        ",\"state\":{\"enabled\":%s,\"selected\":%s,\"expanded\":%s,"
                        "\"focused\":%s,\"hidden\":%s,\"obscured\":%s},\"frame\":",
                        nd->enabled ? "true" : "false",
                        nd->selected ? "true" : "false",
                        nd->expanded ? "true" : "false",
                        nd->focused ? "true" : "false",
                        nd->hidden ? "true" : "false",
                        nd->obscured ? "true" : "false");
            sbuf_json_rect(out, nd->frame_pt);
            sbuf_append(out, ",\"clipFrame\":");
            sbuf_json_rect(out, nd->clip_frame_pt);
            sbuf_printf(out, ",\"z\":%d,\"container\":", nd->z);
            if (nd->container[0]) sbuf_json_str(out, nd->container);
            else sbuf_append(out, "null");
            sbuf_append(out, ",\"rowKey\":");
            if (nd->row_key[0]) sbuf_json_str(out, nd->row_key);
            else sbuf_append(out, "null");
            sbuf_append(out, ",\"actions\":[");
            for (int a = 0; a < nd->action_count; a++) {
                if (a > 0) sbuf_putc(out, ',');
                sbuf_json_str(out, nd->actions[a]);
            }
            sbuf_append(out, "]}");
        }
        sbuf_append(out, "],\"frameHash\":");
        sbuf_json_str(out, h->last_hash);
        sbuf_append(out, ",\"snapshots\":1}");
        return;
    }
    if (strcmp(op, "waitIdle") == 0) {
        char *err = NULL;
        if (!h->started || !fb_host_drain_all(h, NULL, &err) || !fb_host_render_view(h, &err)) {
            reply_error(out, err ? err : "waitIdle failed", 0);
            free(err);
            return;
        }
        h->frame_id++;
        fb_host_hash_full(h, h->last_hash);
        sbuf_printf(out, "{\"ok\":true,\"frameId\":%u,\"frameHash\":", h->frame_id);
        sbuf_json_str(out, h->last_hash);
        sbuf_append(out, ",\"snapshots\":0}");
        return;
    }
    if (strcmp(op, "configure") == 0) {
        const char *app = jv_str(jv_get(cmd, "appearance"), NULL);
        if (app) {
            if (strcmp(app, "dark") == 0) h->cfg.dark = 1;
            else if (strcmp(app, "light") == 0) h->cfg.dark = 0;
            else {
                reply_error(out, "configure appearance must be \"light\" or \"dark\"", 0);
                return;
            }
        }
        const jval_t *ts = jv_get(cmd, "textScale");
        if (ts && ts->type == JV_NUM && ts->nval > 0.0) {
            h->cfg.text_scale = (float)ts->nval;
        }
        ln_fb_set_config(&h->ctx, &h->cfg);
        if (h->started && h->view_json) {
            char *err = NULL;
            if (!fb_host_rerender(h, &err)) {
                reply_error(out, err ? err : "configure rerender failed", 0);
                free(err);
                return;
            }
            h->frame_id++;
            fb_host_hash_full(h, h->last_hash);
        }
        sbuf_append(out, "{\"ok\":true,\"note\":\"framebuffer-configured\",\"snapshots\":0}");
        return;
    }
    if (strcmp(op, "lifecycle") == 0) {
        const char *action = jv_str(jv_get(cmd, "action"), "");
        const char *scene = NULL;
        if (strcmp(action, "background") == 0) scene = "background";
        else if (strcmp(action, "foreground") == 0) scene = "active";
        else if (strcmp(action, "lock") == 0 || strcmp(action, "powerBtn") == 0) scene = "inactive";
        else if (strcmp(action, "terminate") == 0) {
            sbuf_append(out, "{\"ok\":true,\"snapshots\":0}");
            return;
        } else {
            reply_error(out, "unknown lifecycle action", 0);
            return;
        }
        if (h->started) {
            char smsg[64];
            snprintf(smsg, sizeof(smsg), "{\"scene\":\"%s\"}", scene);
            char *reply = leannative_system(smsg);
            char *err = NULL;
            if (!fb_host_drain_all(h, reply, &err) || !fb_host_render_view(h, &err)) {
                reply_error(out, err ? err : "lifecycle failed", 0);
                free(err);
                return;
            }
            h->frame_id++;
            fb_host_hash_full(h, h->last_hash);
        }
        sbuf_append(out, "{\"ok\":true,\"snapshots\":0}");
        return;
    }
    if (strcmp(op, "pixels") == 0) {
        if (!h->started || !h->view_json) {
            reply_error(out, "pixels before launch", 0);
            return;
        }
        int fw = h->cfg.width_px, fh = h->cfg.height_px;
        int rx = 0, ry = 0, rw = fw, rh = fh;
        ln_fb_rect_t reg;
        if (jv_parse_rect(jv_get(cmd, "region"), &reg) && reg.w > 0.0f && reg.h > 0.0f) {
            int x0 = (int)floorf(reg.x * h->cfg.scale);
            int y0 = (int)floorf(reg.y * h->cfg.scale);
            int x1 = (int)ceilf((reg.x + reg.w) * h->cfg.scale);
            int y1 = (int)ceilf((reg.y + reg.h) * h->cfg.scale);
            if (x0 < 0) x0 = 0;
            if (y0 < 0) y0 = 0;
            if (x1 > fw) x1 = fw;
            if (y1 > fh) y1 = fh;
            if (x1 > x0 && y1 > y0) {
                rx = x0; ry = y0; rw = x1 - x0; rh = y1 - y0;
            }
        }
        size_t n = (size_t)rw * (size_t)rh;
        uint32_t *crop = (uint32_t *)malloc(n * sizeof(uint32_t));
        if (!crop) {
            reply_error(out, "out of memory", 0);
            return;
        }
        for (int y = 0; y < rh; y++) {
            memcpy(crop + (size_t)y * (size_t)rw,
                   h->fb + (size_t)(ry + y) * (size_t)fw + (size_t)rx,
                   (size_t)rw * sizeof(uint32_t));
        }

        bool blank = true;
        if (n > 0) {
            size_t stride = n > 10000 ? (n / 10000) : 1;
            uint32_t rgb0 = crop[0] & 0x00FFFFFFu;
            for (size_t i = stride; i < n; i += stride) {
                if ((crop[i] & 0x00FFFFFFu) != rgb0) { blank = false; break; }
            }
        }

        char hash[65];
        sha256_hex(crop, n * sizeof(uint32_t), hash);

        double changed_pct = 100.0;
        const char *prev_hash = jv_str(jv_get(cmd, "prevHash"), NULL);
        if (prev_hash && strcmp(prev_hash, hash) == 0) {
            changed_pct = 0.0;
        } else if (h->prev_pixels && h->prev_w == rw && h->prev_h == rh && n > 0) {
            size_t diff = 0;
            for (size_t i = 0; i < n; i++) {
                if ((h->prev_pixels[i] & 0x00FFFFFFu) != (crop[i] & 0x00FFFFFFu)) diff++;
            }
            changed_pct = ((double)diff * 100.0) / (double)n;
        }

        const char *save_to = jv_str(jv_get(cmd, "saveTo"), NULL);
        if (save_to && save_to[0]) {
            if (write_png_argb(save_to, crop, rw, rh) != 0) {
                free(crop);
                reply_error(out, "failed writing PNG file", 0);
                return;
            }
        }

        free(h->prev_pixels);
        h->prev_pixels = crop;
        h->prev_w = rw;
        h->prev_h = rh;
        h->frame_id++;
        memcpy(h->last_hash, hash, 65);

        sbuf_printf(out,
                    "{\"ok\":true,\"frameId\":%u,\"width\":%d,\"height\":%d,\"sha256\":",
                    h->frame_id, rw, rh);
        sbuf_json_str(out, hash);
        sbuf_printf(out, ",\"blank\":%s,\"changedPct\":%.3f,\"pngPath\":",
                    blank ? "true" : "false", isfinite(changed_pct) ? changed_pct : 0.0);
        if (save_to && save_to[0]) sbuf_json_str(out, save_to);
        else sbuf_append(out, "null");
        sbuf_append(out, ",\"snapshots\":0}");
        return;
    }
    if (strcmp(op, "auditVisual") == 0) {
        if (!h->started || !h->view_json) {
            reply_error(out, "auditVisual before launch", 0);
            return;
        }
        ln_fb_audit_rules_t rules;
        ln_fb_default_audit_rules(&h->ctx, &rules);
        const jval_t *rv = jv_get(cmd, "rules");
        if (rv && rv->type == JV_OBJ) {
            double st = jv_num(jv_get(rv, "safeTop"), 0.0);
            double sb = jv_num(jv_get(rv, "safeBottom"), 0.0);
            rules.safe_top_px = (st > 0.0) ? (int)llround(st * (double)h->cfg.scale) : h->cfg.safe_top_px;
            rules.safe_bottom_px = (sb > 0.0) ? (int)llround(sb * (double)h->cfg.scale) : h->cfg.safe_bottom_px;
            rules.min_contrast_x10 = (int)llround(jv_num(jv_get(rv, "minContrastX10"), 25.0));
            rules.check_occlusion = jv_bool(jv_get(rv, "checkOcclusion"), true) ? 1 : 0;
            rules.check_clipping = jv_bool(jv_get(rv, "checkClipping"), true) ? 1 : 0;
            rules.check_truncation = jv_bool(jv_get(rv, "checkTruncation"), true) ? 1 : 0;
            rules.check_blank = jv_bool(jv_get(rv, "checkBlank"), true) ? 1 : 0;
            rules.check_contrast = jv_bool(jv_get(rv, "checkContrast"), true) ? 1 : 0;
        }
        ln_fb_issue_t issues[LN_FB_MAX_ISSUES];
        int n_issues = ln_fb_audit_visual(&h->ctx, &rules, issues, LN_FB_MAX_ISSUES);
        if (n_issues > LN_FB_MAX_ISSUES) n_issues = LN_FB_MAX_ISSUES;
        h->frame_id++;
        sbuf_printf(out, "{\"ok\":true,\"frameId\":%u,\"issues\":[", h->frame_id);
        for (int i = 0; i < n_issues; i++) {
            if (i > 0) sbuf_putc(out, ',');
            sbuf_append(out, "{\"kind\":");
            sbuf_json_str(out, issues[i].kind);
            sbuf_append(out, ",\"label\":");
            sbuf_json_str(out, issues[i].label);
            sbuf_append(out, ",\"detail\":");
            sbuf_json_str(out, issues[i].detail);
            sbuf_append(out, ",\"rect\":");
            sbuf_json_rect(out, issues[i].rect_pt);
            sbuf_putc(out, '}');
        }
        sbuf_append(out, "],\"snapshots\":0}");
        return;
    }
    if (strcmp(op, "act") == 0) {
        if (!h->started || !h->view_json) {
            reply_error(out, "act before launch", 0);
            return;
        }
        const jval_t *fid_v = jv_get(cmd, "frameId");
        if (fid_v && fid_v->type == JV_NUM) {
            uint32_t req_fid = (uint32_t)llround(fid_v->nval);
            if (req_fid != h->frame_id) {
                char eb[96];
                snprintf(eb, sizeof(eb), "stale frameId %u (current %u)", req_fid, h->frame_id);
                reply_error(out, eb, 0);
                return;
            }
        }
        const jval_t *action = jv_get(cmd, "action");
        if (!action || action->type != JV_OBJ) {
            reply_error(out, "act: missing action", 0);
            return;
        }
        const char *kind = jv_str(jv_get(action, "kind"), "");

        char before_hash[65];
        fb_host_hash_full(h, before_hash);

        /* Keyboard key action (no target required). */
        if (strcmp(kind, "key") == 0) {
            const char *kname = jv_str(jv_get(action, "key"), "");
            char *err = NULL;
            if (strcmp(kname, "return") == 0 && h->ctx.has_focus) {
                if (!dispatch_wire_event(h, h->ctx.focus_path, h->ctx.focus_path_len,
                                         "{\"k\":\"submit\"}", &err)) {
                    reply_error(out, err ? err : "key submit failed", 1);
                    free(err);
                    return;
                }
            }
            char after_hash[65];
            fb_host_hash_full(h, after_hash);
            h->frame_id++;
            memcpy(h->last_hash, after_hash, 65);
            sbuf_printf(out,
                        "{\"ok\":true,\"frameId\":%u,\"hitPoint\":{\"x\":0,\"y\":0},\"beforeHash\":",
                        h->frame_id);
            sbuf_json_str(out, before_hash);
            sbuf_append(out, ",\"afterHash\":");
            sbuf_json_str(out, after_hash);
            sbuf_append(out, ",\"snapshots\":1}");
            return;
        }

        const jval_t *target = jv_get(cmd, "target");
        char *err = NULL;
        int idx = resolve_target(&h->ctx, target, &err);
        if (idx < 0) {
            reply_error(out, err ? err : "target not found", 1);
            free(err);
            return;
        }

        int px = 0, py = 0;

        if (strcmp(kind, "scroll") == 0) {
            (void)ln_fb_scroll_into_view(&h->ctx, idx);
            ln_fb_pxrect_t vis = intersect_px(h->ctx.nodes[idx].frame_px, h->ctx.nodes[idx].clip_px);
            px = vis.x + vis.w / 2;
            py = vis.y + vis.h / 2;
        } else if (strcmp(kind, "drag") == 0) {
            int dy_pt = (int)llround(jv_num(jv_get(action, "dy"), 0.0));
            ln_fb_pxrect_t vis = intersect_px(h->ctx.nodes[idx].frame_px, h->ctx.nodes[idx].clip_px);
            px = vis.x + vis.w / 2;
            py = vis.y + vis.h / 2;
            int dy_px = (int)llroundf((float)(-dy_pt) * h->cfg.scale);
            ln_fb_set_scroll(&h->ctx, dy_px);
        } else if (strcmp(kind, "tap") == 0) {
            int times = (int)llround(jv_num(jv_get(action, "times"), 1.0));
            if (times < 1) times = 1;
            for (int t = 0; t < times; t++) {
                if (t > 0) {
                    idx = resolve_target(&h->ctx, target, &err);
                    if (idx < 0) {
                        reply_error(out, err ? err : "target disappeared between taps", 1);
                        free(err);
                        return;
                    }
                }
                if (!pointer_check_and_point(h, &idx, target, NULL, &px, &py, &err) ||
                    !fire_tap_for_node(h, idx, px, py, &err)) {
                    reply_error(out, err ? err : "tap failed", 1);
                    free(err);
                    return;
                }
            }
        } else if (strcmp(kind, "press") == 0) {
            const jval_t *off_v = jv_get(action, "offset");
            if (!pointer_check_and_point(h, &idx, target, off_v, &px, &py, &err) ||
                !fire_tap_for_node(h, idx, px, py, &err)) {
                reply_error(out, err ? err : "press failed", 1);
                free(err);
                return;
            }
        } else if (strcmp(kind, "type") == 0) {
            const char *txt = jv_str(jv_get(action, "text"), "");
            if (!pointer_check_and_point(h, &idx, target, NULL, &px, &py, &err)) {
                reply_error(out, err ? err : "type hit-test failed", 1);
                free(err);
                return;
            }
            const ln_fb_node_t *nd = &h->ctx.nodes[idx];
            ln_fb_set_focus(&h->ctx, nd->wire_path, nd->wire_path_len);
            sbuf_t ev;
            sbuf_init(&ev);
            sbuf_append(&ev, "{\"k\":\"input\",\"value\":");
            sbuf_json_str(&ev, txt);
            sbuf_putc(&ev, '}');
            bool ok = dispatch_wire_event(h, nd->wire_path, nd->wire_path_len, ev.data, &err);
            sbuf_free(&ev);
            if (!ok) {
                reply_error(out, err ? err : "type dispatch failed", 1);
                free(err);
                return;
            }
        } else if (strcmp(kind, "toggle") == 0) {
            bool want_on = jv_bool(jv_get(action, "on"), false);
            if (!pointer_check_and_point(h, &idx, target, NULL, &px, &py, &err)) {
                reply_error(out, err ? err : "toggle hit-test failed", 1);
                free(err);
                return;
            }
            const ln_fb_node_t *nd = &h->ctx.nodes[idx];
            bool cur_on = (strcmp(nd->role, "disclosure") == 0) ? (nd->expanded != 0) : node_toggle_is_on(nd);
            if (cur_on != want_on) {
                char ev[64];
                snprintf(ev, sizeof(ev), "{\"k\":\"toggle\",\"value\":%s}", want_on ? "true" : "false");
                if (!dispatch_wire_event(h, nd->wire_path, nd->wire_path_len, ev, &err)) {
                    reply_error(out, err ? err : "toggle dispatch failed", 1);
                    free(err);
                    return;
                }
            }
        } else if (strcmp(kind, "choose") == 0) {
            const char *opt = jv_str(jv_get(action, "option"), "");
            if (!pointer_check_and_point(h, &idx, target, NULL, &px, &py, &err)) {
                reply_error(out, err ? err : "choose hit-test failed", 1);
                free(err);
                return;
            }
            const ln_fb_node_t *nd = &h->ctx.nodes[idx];
            int opt_idx = -1;
            for (int i = 0; i < nd->option_count; i++) {
                if (str_eq_zw(nd->options[i], opt)) { opt_idx = i; break; }
            }
            if (opt_idx < 0) {
                sbuf_t eb;
                sbuf_init(&eb);
                sbuf_printf(&eb, "picker option \"%s\" not found", opt);
                reply_error(out, eb.data, 1);
                sbuf_free(&eb);
                return;
            }
            ln_fb_set_picker_open(&h->ctx, NULL, 0);
            char ev[64];
            snprintf(ev, sizeof(ev), "{\"k\":\"select\",\"value\":%d}", opt_idx);
            if (!dispatch_wire_event(h, nd->wire_path, nd->wire_path_len, ev, &err)) {
                reply_error(out, err ? err : "choose dispatch failed", 1);
                free(err);
                return;
            }
        } else if (strcmp(kind, "swipeLeading") == 0 || strcmp(kind, "swipeTrailing") == 0 ||
                   strcmp(kind, "contextMenu") == 0) {
            sbuf_t eb;
            sbuf_init(&eb);
            sbuf_printf(&eb, "act kind '%s' is not supported by wire Event protocol", kind);
            reply_error(out, eb.data, 1);
            sbuf_free(&eb);
            return;
        } else {
            sbuf_t eb;
            sbuf_init(&eb);
            sbuf_printf(&eb, "unknown act kind: %s", kind);
            reply_error(out, eb.data, 1);
            sbuf_free(&eb);
            return;
        }

        char after_hash[65];
        fb_host_hash_full(h, after_hash);
        h->frame_id++;
        memcpy(h->last_hash, after_hash, 65);
        float pt_x = (float)px / h->cfg.scale;
        float pt_y = (float)py / h->cfg.scale;
        sbuf_printf(out,
                    "{\"ok\":true,\"frameId\":%u,\"hitPoint\":{\"x\":%.3f,\"y\":%.3f},\"beforeHash\":",
                    h->frame_id, pt_x, pt_y);
        sbuf_json_str(out, before_hash);
        sbuf_append(out, ",\"afterHash\":");
        sbuf_json_str(out, after_hash);
        sbuf_append(out, ",\"snapshots\":1}");
        return;
    }

    sbuf_t eb;
    sbuf_init(&eb);
    sbuf_printf(&eb, "unknown op: %s", op);
    reply_error(out, eb.data, 0);
    sbuf_free(&eb);
}

/* =========================================================================
 * TCP JSON-lines loop
 * ========================================================================= */
int ln_fb_host_main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    const char *port_str = getenv("LEANNATIVE_DRIVER_PORT");
    if (!port_str || !port_str[0]) {
        fprintf(stderr, "fb-shell: LEANNATIVE_DRIVER_PORT is not set\n");
        return 2;
    }
    int port = atoi(port_str);
    if (port <= 0 || port > 65535) {
        fprintf(stderr, "fb-shell: invalid LEANNATIVE_DRIVER_PORT='%s'\n", port_str);
        return 2;
    }

    fb_host_t host;
    if (fb_host_init(&host) != 0) return 1;

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        perror("fb-shell: socket");
        fb_host_free(&host);
        return 1;
    }
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        fprintf(stderr, "fb-shell: connect 127.0.0.1:%d failed: %s\n", port, strerror(errno));
        close(fd);
        fb_host_free(&host);
        return 1;
    }

    int rfd = dup(fd);
    FILE *in = (rfd >= 0) ? fdopen(rfd, "r") : NULL;
    if (!in) {
        fprintf(stderr, "fb-shell: fdopen failed: %s\n", strerror(errno));
        if (rfd >= 0) close(rfd);
        close(fd);
        fb_host_free(&host);
        return 1;
    }

    char *line = NULL;
    size_t cap = 0;
    ssize_t nread;
    bool ended = false;
    while (!ended && (nread = getline(&line, &cap, in)) > 0) {
        while (nread > 0 && (line[nread - 1] == '\n' || line[nread - 1] == '\r')) {
            line[--nread] = '\0';
        }
        jval_t *cmd = json_parse_str(line, (size_t)nread);
        sbuf_t resp;
        sbuf_init(&resp);
        handle_command(&host, cmd, &resp, &ended);
        jv_free(cmd);
        sbuf_putc(&resp, '\n');

        size_t sent = 0;
        while (sent < resp.len) {
            ssize_t n = send(fd, resp.data + sent, resp.len - sent, 0);
            if (n <= 0) { ended = true; break; }
            sent += (size_t)n;
        }
        sbuf_free(&resp);
    }

    free(line);
    fclose(in);
    close(fd);
    fb_host_free(&host);
    return ended ? 0 : 1;
}

#ifndef LN_FB_HOST_NO_MAIN
int main(int argc, char **argv) {
    return ln_fb_host_main(argc, argv);
}
#endif
