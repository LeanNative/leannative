#include "LNWire.h"

#include <stdlib.h>
#include <string.h>

/* ============================================================================
 * Buffer & String helpers
 * ============================================================================ */

void ln_buf_init(LNBuf *b) {
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

void ln_buf_free(LNBuf *b) {
    free(b->data);
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

static bool ln_buf_reserve(LNBuf *b, size_t extra) {
    if (extra > SIZE_MAX - b->len) return false;
    size_t need = b->len + extra;
    if (need <= b->cap) return true;
    size_t ncap = b->cap ? b->cap : 64;
    while (ncap < need) {
        if (ncap > SIZE_MAX / 2) { ncap = need; break; }
        ncap *= 2;
    }
    uint8_t *p = (uint8_t *)realloc(b->data, ncap);
    if (!p) return false;
    b->data = p;
    b->cap = ncap;
    return true;
}

bool ln_buf_push(LNBuf *b, uint8_t v) {
    if (!ln_buf_reserve(b, 1)) return false;
    b->data[b->len++] = v;
    return true;
}

bool ln_buf_append(LNBuf *b, const uint8_t *data, size_t len) {
    if (len == 0) return true;
    if (!ln_buf_reserve(b, len)) return false;
    memcpy(b->data + b->len, data, len);
    b->len += len;
    return true;
}

static bool ln_str_set(LNStr *out, const char *src, size_t len) {
    char *copy = (char *)malloc(len + 1);
    if (!copy) return false;
    if (len > 0) memcpy(copy, src, len);
    copy[len] = '\0';
    out->data = copy;
    out->len = len;
    return true;
}

static bool ln_str_clone(const LNStr *in, LNStr *out) {
    return ln_str_set(out, in->data ? in->data : "", in->len);
}

static void ln_str_free(LNStr *s) {
    free(s->data);
    s->data = NULL;
    s->len = 0;
}

static void ln_strlist_free(LNStrList *l) {
    for (size_t i = 0; i < l->count; i++) {
        ln_str_free(&l->items[i]);
    }
    free(l->items);
    l->items = NULL;
    l->count = 0;
}

static bool ln_strlist_clone(const LNStrList *in, LNStrList *out) {
    out->items = NULL;
    out->count = 0;
    if (in->count == 0) return true;
    out->items = (LNStr *)calloc(in->count, sizeof(LNStr));
    if (!out->items) return false;
    for (size_t i = 0; i < in->count; i++) {
        if (!ln_str_clone(&in->items[i], &out->items[i])) {
            out->count = i;
            ln_strlist_free(out);
            return false;
        }
    }
    out->count = in->count;
    return true;
}

/* ============================================================================
 * Strict UTF-8 validation (matches Lean ByteArray.IsValidUTF8 / RFC 3629)
 * ============================================================================ */

bool ln_is_valid_utf8(const uint8_t *s, size_t len) {
    size_t i = 0;
    while (i < len) {
        uint8_t b0 = s[i];
        if (b0 < 0x80) {
            i += 1;
        } else if (b0 >= 0xC2 && b0 <= 0xDF) {
            if (i + 1 >= len) return false;
            if ((s[i + 1] & 0xC0) != 0x80) return false;
            i += 2;
        } else if (b0 >= 0xE0 && b0 <= 0xEF) {
            if (i + 2 >= len) return false;
            uint8_t b1 = s[i + 1], b2 = s[i + 2];
            if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80) return false;
            if (b0 == 0xE0 && b1 < 0xA0) return false; /* overlong */
            if (b0 == 0xED && b1 >= 0xA0) return false; /* UTF-16 surrogates */
            i += 3;
        } else if (b0 >= 0xF0 && b0 <= 0xF4) {
            if (i + 3 >= len) return false;
            uint8_t b1 = s[i + 1], b2 = s[i + 2], b3 = s[i + 3];
            if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80) return false;
            if (b0 == 0xF0 && b1 < 0x90) return false; /* overlong */
            if (b0 == 0xF4 && b1 > 0x8F) return false; /* > U+10FFFF */
            i += 4;
        } else {
            return false;
        }
    }
    return true;
}

/* ============================================================================
 * Canonical LEB128 & primitives (9-byte cap, shortest-form only)
 * ============================================================================ */

static bool ln_get_byte(const uint8_t *s, size_t len, size_t *pos, uint8_t *out) {
    if (*pos >= len) return false;
    *out = s[(*pos)++];
    return true;
}

static bool ln_put_bool(LNBuf *b, bool v) {
    return ln_buf_push(b, v ? 1u : 0u);
}

static bool ln_get_bool(const uint8_t *s, size_t len, size_t *pos, bool *out) {
    uint8_t v = 0;
    if (!ln_get_byte(s, len, pos, &v)) return false;
    if (v == 0) { *out = false; return true; }
    if (v == 1) { *out = true; return true; }
    return false;
}

bool ln_put_nat(LNBuf *b, uint64_t n) {
    if (n >= LN_MAX_VARINT) return false;
    while (n >= 128u) {
        if (!ln_buf_push(b, (uint8_t)((n & 0x7Fu) | 0x80u))) return false;
        n >>= 7;
    }
    return ln_buf_push(b, (uint8_t)n);
}

bool ln_get_nat(const uint8_t *s, size_t len, size_t *pos, uint64_t *out) {
    uint64_t sum = 0;
    for (unsigned k = 0; k < LN_MAX_VARINT_BYTES; k++) {
        if (*pos >= len) return false;
        uint8_t x = s[(*pos)++];
        if (x < 128u) {
            if (x == 0 && k > 0) return false; /* reject non-canonical trailing 0 */
            sum |= ((uint64_t)x) << (7u * k);
            *out = sum;
            return true;
        }
        if (k + 1u == LN_MAX_VARINT_BYTES) return false; /* exceeded 9-byte cap */
        sum |= ((uint64_t)(x & 0x7Fu)) << (7u * k);
    }
    return false;
}

bool ln_put_bytes(LNBuf *b, const uint8_t *data, size_t n) {
    if (!ln_put_nat(b, (uint64_t)n)) return false;
    return ln_buf_append(b, data, n);
}

bool ln_get_bytes(const uint8_t *s, size_t len, size_t *pos, uint8_t **out, size_t *out_len) {
    uint64_t n = 0;
    if (!ln_get_nat(s, len, pos, &n)) return false;
    if (n > (uint64_t)(len - *pos)) return false;
    size_t sz = (size_t)n;
    uint8_t *buf = NULL;
    if (sz > 0) {
        buf = (uint8_t *)malloc(sz);
        if (!buf) return false;
        memcpy(buf, s + *pos, sz);
        *pos += sz;
    }
    *out = buf;
    *out_len = sz;
    return true;
}

bool ln_put_str(LNBuf *b, const char *str, size_t n) {
    if (n > 0 && !ln_is_valid_utf8((const uint8_t *)str, n)) return false;
    return ln_put_bytes(b, (const uint8_t *)str, n);
}

bool ln_get_str(const uint8_t *s, size_t len, size_t *pos, LNStr *out) {
    uint64_t n = 0;
    if (!ln_get_nat(s, len, pos, &n)) return false;
    if (n > (uint64_t)(len - *pos)) return false;
    size_t sz = (size_t)n;
    if (!ln_is_valid_utf8(s + *pos, sz)) return false;
    if (!ln_str_set(out, (const char *)(s + *pos), sz)) return false;
    *pos += sz;
    return true;
}

static bool ln_put_strlist(LNBuf *b, const LNStrList *l) {
    if (!ln_put_nat(b, (uint64_t)l->count)) return false;
    for (size_t i = 0; i < l->count; i++) {
        if (!ln_put_str(b, l->items[i].data ? l->items[i].data : "", l->items[i].len)) return false;
    }
    return true;
}

static bool ln_get_strlist(const uint8_t *s, size_t len, size_t *pos, LNStrList *out) {
    out->items = NULL;
    out->count = 0;
    uint64_t n = 0;
    if (!ln_get_nat(s, len, pos, &n)) return false;
    if (n > (uint64_t)(len - *pos)) return false;
    if (n == 0) return true;
    size_t cnt = (size_t)n;
    out->items = (LNStr *)calloc(cnt, sizeof(LNStr));
    if (!out->items) return false;
    for (size_t i = 0; i < cnt; i++) {
        if (!ln_get_str(s, len, pos, &out->items[i])) {
            out->count = i;
            ln_strlist_free(out);
            return false;
        }
    }
    out->count = cnt;
    return true;
}

static bool ln_put_nat_list(LNBuf *b, const uint64_t *xs, size_t count) {
    if (!ln_put_nat(b, (uint64_t)count)) return false;
    for (size_t i = 0; i < count; i++) {
        if (!ln_put_nat(b, xs[i])) return false;
    }
    return true;
}

static bool ln_get_nat_list(const uint8_t *s, size_t len, size_t *pos, uint64_t **out, size_t *out_len) {
    *out = NULL;
    *out_len = 0;
    uint64_t n = 0;
    if (!ln_get_nat(s, len, pos, &n)) return false;
    if (n > (uint64_t)(len - *pos)) return false;
    if (n == 0) return true;
    size_t cnt = (size_t)n;
    uint64_t *arr = (uint64_t *)calloc(cnt, sizeof(uint64_t));
    if (!arr) return false;
    for (size_t i = 0; i < cnt; i++) {
        if (!ln_get_nat(s, len, pos, &arr[i])) {
            free(arr);
            return false;
        }
    }
    *out = arr;
    *out_len = cnt;
    return true;
}

static bool ln_get_enum(const uint8_t *s, size_t len, size_t *pos, uint64_t max_excl, uint64_t *out) {
    uint64_t v = 0;
    if (!ln_get_nat(s, len, pos, &v)) return false;
    if (v >= max_excl) return false;
    *out = v;
    return true;
}

/* ============================================================================
 * Decor codec (orDefault {} ...)
 * ============================================================================ */

static bool ln_decor_is_default(const LNDecor *d) {
    return d->tone == LN_TONE_STANDARD &&
           !d->mono &&
           !d->badge &&
           !d->centered &&
           d->symbol.len == 0 &&
           !d->chevron &&
           d->swipe == LN_SWIPE_NONE &&
           !d->selected &&
           !d->menu &&
           d->key.len == 0 &&
           d->keys.count == 0 &&
           !d->over_field &&
           d->pointer.len == 0 &&
           !d->selectable &&
           !d->autofocus;
}

static bool ln_decor_init_default(LNDecor *d) {
    memset(d, 0, sizeof(*d));
    if (!ln_str_set(&d->symbol, "", 0)) return false;
    if (!ln_str_set(&d->key, "", 0)) { ln_str_free(&d->symbol); return false; }
    if (!ln_str_set(&d->pointer, "", 0)) { ln_str_free(&d->symbol); ln_str_free(&d->key); return false; }
    return true;
}

void ln_decor_free(LNDecor *d) {
    ln_str_free(&d->symbol);
    ln_str_free(&d->key);
    ln_strlist_free(&d->keys);
    ln_str_free(&d->pointer);
    memset(d, 0, sizeof(*d));
}

static bool ln_decor_clone(const LNDecor *in, LNDecor *out) {
    memset(out, 0, sizeof(*out));
    *out = *in;
    out->symbol.data = NULL;
    out->key.data = NULL;
    out->keys.items = NULL;
    out->keys.count = 0;
    out->pointer.data = NULL;
    if (!ln_str_clone(&in->symbol, &out->symbol)) goto fail;
    if (!ln_str_clone(&in->key, &out->key)) goto fail;
    if (!ln_strlist_clone(&in->keys, &out->keys)) goto fail;
    if (!ln_str_clone(&in->pointer, &out->pointer)) goto fail;
    return true;
fail:
    ln_decor_free(out);
    return false;
}

static bool ln_put_decor(LNBuf *b, const LNDecor *d) {
    if (ln_decor_is_default(d)) {
        return ln_put_bool(b, false);
    }
    if (!ln_put_bool(b, true)) return false;
    if (!ln_put_nat(b, (uint64_t)d->tone)) return false;
    if (!ln_put_bool(b, d->mono)) return false;
    if (!ln_put_bool(b, d->badge)) return false;
    if (!ln_put_bool(b, d->centered)) return false;
    if (!ln_put_str(b, d->symbol.data ? d->symbol.data : "", d->symbol.len)) return false;
    if (!ln_put_bool(b, d->chevron)) return false;
    if (!ln_put_nat(b, (uint64_t)d->swipe)) return false;
    if (!ln_put_bool(b, d->selected)) return false;
    if (!ln_put_bool(b, d->menu)) return false;
    if (!ln_put_str(b, d->key.data ? d->key.data : "", d->key.len)) return false;
    if (!ln_put_strlist(b, &d->keys)) return false;
    if (!ln_put_bool(b, d->over_field)) return false;
    if (!ln_put_str(b, d->pointer.data ? d->pointer.data : "", d->pointer.len)) return false;
    if (!ln_put_bool(b, d->selectable)) return false;
    if (!ln_put_bool(b, d->autofocus)) return false;
    return true;
}

static bool ln_get_decor(const uint8_t *s, size_t len, size_t *pos, LNDecor *out) {
    memset(out, 0, sizeof(*out));
    bool present = false;
    if (!ln_get_bool(s, len, pos, &present)) return false;
    if (!present) {
        return ln_decor_init_default(out);
    }
    uint64_t tone = 0, swipe = 0;
    if (!ln_get_enum(s, len, pos, LN_TONE_COUNT, &tone)) goto fail;
    out->tone = (LNTone)tone;
    if (!ln_get_bool(s, len, pos, &out->mono)) goto fail;
    if (!ln_get_bool(s, len, pos, &out->badge)) goto fail;
    if (!ln_get_bool(s, len, pos, &out->centered)) goto fail;
    if (!ln_get_str(s, len, pos, &out->symbol)) goto fail;
    if (!ln_get_bool(s, len, pos, &out->chevron)) goto fail;
    if (!ln_get_enum(s, len, pos, LN_SWIPE_COUNT, &swipe)) goto fail;
    out->swipe = (LNSwipe)swipe;
    if (!ln_get_bool(s, len, pos, &out->selected)) goto fail;
    if (!ln_get_bool(s, len, pos, &out->menu)) goto fail;
    if (!ln_get_str(s, len, pos, &out->key)) goto fail;
    if (!ln_get_strlist(s, len, pos, &out->keys)) goto fail;
    if (!ln_get_bool(s, len, pos, &out->over_field)) goto fail;
    if (!ln_get_str(s, len, pos, &out->pointer)) goto fail;
    if (!ln_get_bool(s, len, pos, &out->selectable)) goto fail;
    if (!ln_get_bool(s, len, pos, &out->autofocus)) goto fail;
    /* Canonical orDefault check: `some {}` is forbidden on the wire */
    if (ln_decor_is_default(out)) goto fail;
    return true;
fail:
    ln_decor_free(out);
    return false;
}

/* ============================================================================
 * UI.Kind slots & Props codec
 * ============================================================================ */

uint8_t ln_kind_slot_count(LNKind k) {
    switch (k) {
        case LN_KIND_BUTTON:     return 1; /* onClick */
        case LN_KIND_FIELD:      return 2; /* onInput, onSubmit */
        case LN_KIND_TOGGLE:     return 1; /* onToggle */
        case LN_KIND_INPUT:      return 2; /* onInput, onSubmit */
        case LN_KIND_SCREEN:     return 2; /* onBack, onRefresh */
        case LN_KIND_TABS:       return 1; /* onSelect */
        case LN_KIND_SHEET:      return 1; /* onDismiss */
        case LN_KIND_PICKER:     return 1; /* onSelect */
        case LN_KIND_DOCUMENT:   return 1; /* onLink */
        case LN_KIND_DISCLOSURE: return 1; /* onToggle */
        case LN_KIND_STEPPER:    return 1; /* onChange */
        default:                 return 0;
    }
}

void ln_props_free(LNKind k, LNProps *p) {
    switch (k) {
        case LN_KIND_TEXT: ln_str_free(&p->text.s); break;
        case LN_KIND_BUTTON: ln_str_free(&p->button.label); break;
        case LN_KIND_FIELD:
            ln_str_free(&p->field.placeholder);
            ln_str_free(&p->field.value);
            break;
        case LN_KIND_TOGGLE: ln_str_free(&p->toggle.label); break;
        case LN_KIND_INPUT:
            ln_str_free(&p->input.label);
            ln_str_free(&p->input.placeholder);
            ln_str_free(&p->input.value);
            break;
        case LN_KIND_SECTION:
            ln_str_free(&p->section.header);
            ln_str_free(&p->section.footer);
            break;
        case LN_KIND_LABELED:
            ln_str_free(&p->labeled.label);
            ln_str_free(&p->labeled.value);
            break;
        case LN_KIND_SCREEN: ln_str_free(&p->screen.title); break;
        case LN_KIND_TABS:
            ln_strlist_free(&p->tabs.labels);
            ln_strlist_free(&p->tabs.icons);
            break;
        case LN_KIND_SHEET: ln_str_free(&p->sheet.title); break;
        case LN_KIND_ALERT:
            ln_str_free(&p->alert.title);
            ln_str_free(&p->alert.message);
            break;
        case LN_KIND_PICKER:
            ln_str_free(&p->picker.label);
            ln_strlist_free(&p->picker.options);
            break;
        case LN_KIND_PROGRESS: ln_str_free(&p->progress.label); break;
        case LN_KIND_ICON: ln_str_free(&p->icon.name); break;
        case LN_KIND_QR: ln_str_free(&p->qr.text); break;
        case LN_KIND_SHARE:
            ln_str_free(&p->share.label);
            ln_str_free(&p->share.text);
            break;
        case LN_KIND_LINK:
            ln_str_free(&p->link.label);
            ln_str_free(&p->link.url);
            break;
        case LN_KIND_PAGE: ln_str_free(&p->page.path); break;
        case LN_KIND_DOCUMENT: ln_str_free(&p->document.doc); break;
        case LN_KIND_EMPTY:
            ln_str_free(&p->empty.title);
            ln_str_free(&p->empty.icon);
            ln_str_free(&p->empty.message);
            break;
        case LN_KIND_DISCLOSURE: ln_str_free(&p->disclosure.title); break;
        case LN_KIND_STEPPER:
            ln_str_free(&p->stepper.label);
            ln_str_free(&p->stepper.detail);
            break;
        default: break;
    }
    memset(p, 0, sizeof(*p));
}

static bool ln_props_clone(LNKind k, const LNProps *in, LNProps *out) {
    memset(out, 0, sizeof(*out));
    switch (k) {
        case LN_KIND_TEXT:
            out->text.style = in->text.style;
            return ln_str_clone(&in->text.s, &out->text.s);
        case LN_KIND_BUTTON:
            out->button.role = in->button.role;
            return ln_str_clone(&in->button.label, &out->button.label);
        case LN_KIND_FIELD:
            if (!ln_str_clone(&in->field.placeholder, &out->field.placeholder)) goto fail;
            if (!ln_str_clone(&in->field.value, &out->field.value)) goto fail;
            return true;
        case LN_KIND_TOGGLE:
            out->toggle.on = in->toggle.on;
            return ln_str_clone(&in->toggle.label, &out->toggle.label);
        case LN_KIND_INPUT:
            out->input.kind = in->input.kind;
            if (!ln_str_clone(&in->input.label, &out->input.label)) goto fail;
            if (!ln_str_clone(&in->input.placeholder, &out->input.placeholder)) goto fail;
            if (!ln_str_clone(&in->input.value, &out->input.value)) goto fail;
            return true;
        case LN_KIND_SECTION:
            if (!ln_str_clone(&in->section.header, &out->section.header)) goto fail;
            if (!ln_str_clone(&in->section.footer, &out->section.footer)) goto fail;
            return true;
        case LN_KIND_LABELED:
            if (!ln_str_clone(&in->labeled.label, &out->labeled.label)) goto fail;
            if (!ln_str_clone(&in->labeled.value, &out->labeled.value)) goto fail;
            return true;
        case LN_KIND_SCREEN:
            out->screen.large_title = in->screen.large_title;
            out->screen.depth = in->screen.depth;
            return ln_str_clone(&in->screen.title, &out->screen.title);
        case LN_KIND_TOOLBAR:
            out->toolbar.placement = in->toolbar.placement;
            return true;
        case LN_KIND_TABS:
            out->tabs.selected = in->tabs.selected;
            if (!ln_strlist_clone(&in->tabs.labels, &out->tabs.labels)) goto fail;
            if (!ln_strlist_clone(&in->tabs.icons, &out->tabs.icons)) goto fail;
            return true;
        case LN_KIND_SPLIT:
            out->split.shown = in->split.shown;
            return true;
        case LN_KIND_SHEET:
            out->sheet.large_title = in->sheet.large_title;
            out->sheet.size = in->sheet.size;
            return ln_str_clone(&in->sheet.title, &out->sheet.title);
        case LN_KIND_ALERT:
            out->alert.style = in->alert.style;
            if (!ln_str_clone(&in->alert.title, &out->alert.title)) goto fail;
            if (!ln_str_clone(&in->alert.message, &out->alert.message)) goto fail;
            return true;
        case LN_KIND_PICKER:
            out->picker.selected = in->picker.selected;
            if (!ln_str_clone(&in->picker.label, &out->picker.label)) goto fail;
            if (!ln_strlist_clone(&in->picker.options, &out->picker.options)) goto fail;
            return true;
        case LN_KIND_PROGRESS:
            return ln_str_clone(&in->progress.label, &out->progress.label);
        case LN_KIND_ICON:
            return ln_str_clone(&in->icon.name, &out->icon.name);
        case LN_KIND_QR:
            return ln_str_clone(&in->qr.text, &out->qr.text);
        case LN_KIND_SHARE:
            out->share.file = in->share.file;
            if (!ln_str_clone(&in->share.label, &out->share.label)) goto fail;
            if (!ln_str_clone(&in->share.text, &out->share.text)) goto fail;
            return true;
        case LN_KIND_LINK:
            if (!ln_str_clone(&in->link.label, &out->link.label)) goto fail;
            if (!ln_str_clone(&in->link.url, &out->link.url)) goto fail;
            return true;
        case LN_KIND_PAGE:
            return ln_str_clone(&in->page.path, &out->page.path);
        case LN_KIND_DOCUMENT:
            out->document.remote = in->document.remote;
            return ln_str_clone(&in->document.doc, &out->document.doc);
        case LN_KIND_EMPTY:
            if (!ln_str_clone(&in->empty.title, &out->empty.title)) goto fail;
            if (!ln_str_clone(&in->empty.icon, &out->empty.icon)) goto fail;
            if (!ln_str_clone(&in->empty.message, &out->empty.message)) goto fail;
            return true;
        case LN_KIND_DISCLOSURE:
            out->disclosure.expanded = in->disclosure.expanded;
            return ln_str_clone(&in->disclosure.title, &out->disclosure.title);
        case LN_KIND_STEPPER:
            out->stepper.value = in->stepper.value;
            out->stepper.lo = in->stepper.lo;
            out->stepper.hi = in->stepper.hi;
            if (!ln_str_clone(&in->stepper.label, &out->stepper.label)) goto fail;
            if (!ln_str_clone(&in->stepper.detail, &out->stepper.detail)) goto fail;
            return true;
        default:
            return true;
    }
fail:
    ln_props_free(k, out);
    return false;
}

static bool ln_put_props(LNBuf *b, LNKind k, const LNProps *p) {
    switch (k) {
        case LN_KIND_TEXT:
            return ln_put_str(b, p->text.s.data, p->text.s.len) && ln_put_nat(b, p->text.style);
        case LN_KIND_COL:
        case LN_KIND_ROW:
        case LN_KIND_DIVIDER:
        case LN_KIND_SPACER:
        case LN_KIND_LIST:
            return true;
        case LN_KIND_BUTTON:
            return ln_put_str(b, p->button.label.data, p->button.label.len) && ln_put_nat(b, p->button.role);
        case LN_KIND_FIELD:
            return ln_put_str(b, p->field.placeholder.data, p->field.placeholder.len) &&
                   ln_put_str(b, p->field.value.data, p->field.value.len);
        case LN_KIND_TOGGLE:
            return ln_put_str(b, p->toggle.label.data, p->toggle.label.len) && ln_put_bool(b, p->toggle.on);
        case LN_KIND_INPUT:
            return ln_put_nat(b, p->input.kind) &&
                   ln_put_str(b, p->input.label.data, p->input.label.len) &&
                   ln_put_str(b, p->input.placeholder.data, p->input.placeholder.len) &&
                   ln_put_str(b, p->input.value.data, p->input.value.len);
        case LN_KIND_SECTION:
            return ln_put_str(b, p->section.header.data, p->section.header.len) &&
                   ln_put_str(b, p->section.footer.data, p->section.footer.len);
        case LN_KIND_LABELED:
            return ln_put_str(b, p->labeled.label.data, p->labeled.label.len) &&
                   ln_put_str(b, p->labeled.value.data, p->labeled.value.len);
        case LN_KIND_SCREEN:
            return ln_put_str(b, p->screen.title.data, p->screen.title.len) &&
                   ln_put_bool(b, p->screen.large_title) &&
                   ln_put_nat(b, p->screen.depth);
        case LN_KIND_TOOLBAR:
            return ln_put_nat(b, p->toolbar.placement);
        case LN_KIND_TABS:
            return ln_put_strlist(b, &p->tabs.labels) &&
                   ln_put_strlist(b, &p->tabs.icons) &&
                   ln_put_nat(b, p->tabs.selected);
        case LN_KIND_SPLIT:
            return ln_put_nat(b, p->split.shown);
        case LN_KIND_SHEET:
            return ln_put_str(b, p->sheet.title.data, p->sheet.title.len) &&
                   ln_put_bool(b, p->sheet.large_title) &&
                   ln_put_nat(b, p->sheet.size);
        case LN_KIND_ALERT:
            return ln_put_str(b, p->alert.title.data, p->alert.title.len) &&
                   ln_put_str(b, p->alert.message.data, p->alert.message.len) &&
                   ln_put_nat(b, p->alert.style);
        case LN_KIND_PICKER:
            return ln_put_str(b, p->picker.label.data, p->picker.label.len) &&
                   ln_put_strlist(b, &p->picker.options) &&
                   ln_put_nat(b, p->picker.selected);
        case LN_KIND_PROGRESS:
            return ln_put_str(b, p->progress.label.data, p->progress.label.len);
        case LN_KIND_ICON:
            return ln_put_str(b, p->icon.name.data, p->icon.name.len);
        case LN_KIND_QR:
            return ln_put_str(b, p->qr.text.data, p->qr.text.len);
        case LN_KIND_SHARE:
            return ln_put_str(b, p->share.label.data, p->share.label.len) &&
                   ln_put_str(b, p->share.text.data, p->share.text.len) &&
                   ln_put_bool(b, p->share.file);
        case LN_KIND_LINK:
            return ln_put_str(b, p->link.label.data, p->link.label.len) &&
                   ln_put_str(b, p->link.url.data, p->link.url.len);
        case LN_KIND_PAGE:
            return ln_put_str(b, p->page.path.data, p->page.path.len);
        case LN_KIND_DOCUMENT:
            return ln_put_str(b, p->document.doc.data, p->document.doc.len) &&
                   ln_put_bool(b, p->document.remote);
        case LN_KIND_EMPTY:
            return ln_put_str(b, p->empty.title.data, p->empty.title.len) &&
                   ln_put_str(b, p->empty.icon.data, p->empty.icon.len) &&
                   ln_put_str(b, p->empty.message.data, p->empty.message.len);
        case LN_KIND_DISCLOSURE:
            return ln_put_str(b, p->disclosure.title.data, p->disclosure.title.len) &&
                   ln_put_bool(b, p->disclosure.expanded);
        case LN_KIND_STEPPER:
            return ln_put_str(b, p->stepper.label.data, p->stepper.label.len) &&
                   ln_put_nat(b, p->stepper.value) &&
                   ln_put_nat(b, p->stepper.lo) &&
                   ln_put_nat(b, p->stepper.hi) &&
                   ln_put_str(b, p->stepper.detail.data, p->stepper.detail.len);
        default:
            return false;
    }
}

static bool ln_get_props(const uint8_t *s, size_t len, size_t *pos, LNKind k, LNProps *p) {
    memset(p, 0, sizeof(*p));
    uint64_t ev = 0;
    switch (k) {
        case LN_KIND_TEXT:
            if (!ln_get_str(s, len, pos, &p->text.s)) goto fail;
            if (!ln_get_enum(s, len, pos, LN_TEXT_STYLE_COUNT, &ev)) goto fail;
            p->text.style = (LNTextStyle)ev;
            return true;
        case LN_KIND_COL:
        case LN_KIND_ROW:
        case LN_KIND_DIVIDER:
        case LN_KIND_SPACER:
        case LN_KIND_LIST:
            return true;
        case LN_KIND_BUTTON:
            if (!ln_get_str(s, len, pos, &p->button.label)) goto fail;
            if (!ln_get_enum(s, len, pos, LN_BTN_ROLE_COUNT, &ev)) goto fail;
            p->button.role = (LNButtonRole)ev;
            return true;
        case LN_KIND_FIELD:
            if (!ln_get_str(s, len, pos, &p->field.placeholder)) goto fail;
            if (!ln_get_str(s, len, pos, &p->field.value)) goto fail;
            return true;
        case LN_KIND_TOGGLE:
            if (!ln_get_str(s, len, pos, &p->toggle.label)) goto fail;
            if (!ln_get_bool(s, len, pos, &p->toggle.on)) goto fail;
            return true;
        case LN_KIND_INPUT:
            if (!ln_get_enum(s, len, pos, LN_INPUT_COUNT, &ev)) goto fail;
            p->input.kind = (LNInputKind)ev;
            if (!ln_get_str(s, len, pos, &p->input.label)) goto fail;
            if (!ln_get_str(s, len, pos, &p->input.placeholder)) goto fail;
            if (!ln_get_str(s, len, pos, &p->input.value)) goto fail;
            return true;
        case LN_KIND_SECTION:
            if (!ln_get_str(s, len, pos, &p->section.header)) goto fail;
            if (!ln_get_str(s, len, pos, &p->section.footer)) goto fail;
            return true;
        case LN_KIND_LABELED:
            if (!ln_get_str(s, len, pos, &p->labeled.label)) goto fail;
            if (!ln_get_str(s, len, pos, &p->labeled.value)) goto fail;
            return true;
        case LN_KIND_SCREEN:
            if (!ln_get_str(s, len, pos, &p->screen.title)) goto fail;
            if (!ln_get_bool(s, len, pos, &p->screen.large_title)) goto fail;
            if (!ln_get_nat(s, len, pos, &p->screen.depth)) goto fail;
            return true;
        case LN_KIND_TOOLBAR:
            if (!ln_get_enum(s, len, pos, LN_PLACEMENT_COUNT, &ev)) goto fail;
            p->toolbar.placement = (LNPlacement)ev;
            return true;
        case LN_KIND_TABS:
            if (!ln_get_strlist(s, len, pos, &p->tabs.labels)) goto fail;
            if (!ln_get_strlist(s, len, pos, &p->tabs.icons)) goto fail;
            if (!ln_get_nat(s, len, pos, &p->tabs.selected)) goto fail;
            return true;
        case LN_KIND_SPLIT:
            return ln_get_nat(s, len, pos, &p->split.shown);
        case LN_KIND_SHEET:
            if (!ln_get_str(s, len, pos, &p->sheet.title)) goto fail;
            if (!ln_get_bool(s, len, pos, &p->sheet.large_title)) goto fail;
            if (!ln_get_enum(s, len, pos, LN_SHEET_COUNT, &ev)) goto fail;
            p->sheet.size = (LNSheetSize)ev;
            return true;
        case LN_KIND_ALERT:
            if (!ln_get_str(s, len, pos, &p->alert.title)) goto fail;
            if (!ln_get_str(s, len, pos, &p->alert.message)) goto fail;
            if (!ln_get_enum(s, len, pos, LN_ALERT_STYLE_COUNT, &ev)) goto fail;
            p->alert.style = (LNAlertStyle)ev;
            return true;
        case LN_KIND_PICKER:
            if (!ln_get_str(s, len, pos, &p->picker.label)) goto fail;
            if (!ln_get_strlist(s, len, pos, &p->picker.options)) goto fail;
            if (!ln_get_nat(s, len, pos, &p->picker.selected)) goto fail;
            return true;
        case LN_KIND_PROGRESS:
            return ln_get_str(s, len, pos, &p->progress.label);
        case LN_KIND_ICON:
            return ln_get_str(s, len, pos, &p->icon.name);
        case LN_KIND_QR:
            return ln_get_str(s, len, pos, &p->qr.text);
        case LN_KIND_SHARE:
            if (!ln_get_str(s, len, pos, &p->share.label)) goto fail;
            if (!ln_get_str(s, len, pos, &p->share.text)) goto fail;
            if (!ln_get_bool(s, len, pos, &p->share.file)) goto fail;
            return true;
        case LN_KIND_LINK:
            if (!ln_get_str(s, len, pos, &p->link.label)) goto fail;
            if (!ln_get_str(s, len, pos, &p->link.url)) goto fail;
            return true;
        case LN_KIND_PAGE:
            return ln_get_str(s, len, pos, &p->page.path);
        case LN_KIND_DOCUMENT:
            if (!ln_get_str(s, len, pos, &p->document.doc)) goto fail;
            if (!ln_get_bool(s, len, pos, &p->document.remote)) goto fail;
            return true;
        case LN_KIND_EMPTY:
            if (!ln_get_str(s, len, pos, &p->empty.title)) goto fail;
            if (!ln_get_str(s, len, pos, &p->empty.icon)) goto fail;
            if (!ln_get_str(s, len, pos, &p->empty.message)) goto fail;
            return true;
        case LN_KIND_DISCLOSURE:
            if (!ln_get_str(s, len, pos, &p->disclosure.title)) goto fail;
            if (!ln_get_bool(s, len, pos, &p->disclosure.expanded)) goto fail;
            return true;
        case LN_KIND_STEPPER:
            if (!ln_get_str(s, len, pos, &p->stepper.label)) goto fail;
            if (!ln_get_nat(s, len, pos, &p->stepper.value)) goto fail;
            if (!ln_get_nat(s, len, pos, &p->stepper.lo)) goto fail;
            if (!ln_get_nat(s, len, pos, &p->stepper.hi)) goto fail;
            if (!ln_get_str(s, len, pos, &p->stepper.detail)) goto fail;
            return true;
        default:
            return false;
    }
fail:
    ln_props_free(k, p);
    return false;
}

/* ============================================================================
 * Wire UI node codec & hash
 * ============================================================================ */

void ln_node_free(LNNode *node) {
    if (!node) return;
    if (node->has_id) ln_str_free(&node->id);
    ln_decor_free(&node->decor);
    ln_props_free(node->kind, &node->props);
    for (size_t i = 0; i < node->kid_count; i++) {
        ln_node_free(node->kids[i]);
    }
    free(node->kids);
    free(node);
}

LNNode *ln_node_clone(const LNNode *node) {
    if (!node) return NULL;
    LNNode *c = (LNNode *)calloc(1, sizeof(LNNode));
    if (!c) return NULL;
    c->kind = node->kind;
    c->has_id = node->has_id;
    c->slot_count = node->slot_count;
    memcpy(c->slots, node->slots, sizeof(c->slots));
    if (node->has_id && !ln_str_clone(&node->id, &c->id)) goto fail;
    if (!ln_decor_clone(&node->decor, &c->decor)) goto fail;
    if (!ln_props_clone(node->kind, &node->props, &c->props)) goto fail;
    if (node->kid_count > 0) {
        c->kids = (LNNode **)calloc(node->kid_count, sizeof(LNNode *));
        if (!c->kids) goto fail;
        for (size_t i = 0; i < node->kid_count; i++) {
            c->kids[i] = ln_node_clone(node->kids[i]);
            if (!c->kids[i]) {
                c->kid_count = i;
                goto fail;
            }
        }
        c->kid_count = node->kid_count;
    }
    return c;
fail:
    ln_node_free(c);
    return NULL;
}

static bool ln_put_head(const LNNode *n, LNBuf *b) {
    if (!ln_put_nat(b, (uint64_t)n->kind)) return false;
    if (!ln_put_bool(b, n->has_id)) return false;
    if (n->has_id && !ln_put_str(b, n->id.data, n->id.len)) return false;
    if (!ln_put_decor(b, &n->decor)) return false;
    if (!ln_put_props(b, n->kind, &n->props)) return false;
    uint8_t sc = ln_kind_slot_count(n->kind);
    for (uint8_t i = 0; i < sc; i++) {
        if (!ln_put_bool(b, n->slots[i])) return false;
    }
    return true;
}

static bool ln_put_node(const LNNode *n, LNBuf *b) {
    if (!ln_put_head(n, b)) return false;
    if (!ln_put_nat(b, (uint64_t)n->kid_count)) return false;
    for (size_t i = 0; i < n->kid_count; i++) {
        if (!ln_put_node(n->kids[i], b)) return false;
    }
    return true;
}

static bool ln_get_node(const uint8_t *s, size_t len, size_t *pos, unsigned depth, LNNode **out) {
    *out = NULL;
    if (depth == 0) return false;
    uint64_t kval = 0;
    if (!ln_get_enum(s, len, pos, LN_KIND_COUNT, &kval)) return false;
    LNNode *n = (LNNode *)calloc(1, sizeof(LNNode));
    if (!n) return false;
    n->kind = (LNKind)kval;
    if (!ln_get_bool(s, len, pos, &n->has_id)) goto fail;
    if (n->has_id && !ln_get_str(s, len, pos, &n->id)) goto fail;
    if (!ln_get_decor(s, len, pos, &n->decor)) goto fail;
    if (!ln_get_props(s, len, pos, n->kind, &n->props)) goto fail;
    n->slot_count = ln_kind_slot_count(n->kind);
    for (uint8_t i = 0; i < n->slot_count; i++) {
        if (!ln_get_bool(s, len, pos, &n->slots[i])) goto fail;
    }
    uint64_t nkids = 0;
    if (!ln_get_nat(s, len, pos, &nkids)) goto fail;
    if (nkids > (uint64_t)(len - *pos)) goto fail;
    if (nkids > 0) {
        size_t cnt = (size_t)nkids;
        n->kids = (LNNode **)calloc(cnt, sizeof(LNNode *));
        if (!n->kids) goto fail;
        for (size_t i = 0; i < cnt; i++) {
            if (!ln_get_node(s, len, pos, depth - 1u, &n->kids[i])) {
                n->kid_count = i;
                goto fail;
            }
        }
        n->kid_count = cnt;
    }
    *out = n;
    return true;
fail:
    ln_node_free(n);
    return false;
}

bool ln_wire_encode(const LNNode *root, LNBuf *out) {
    if (!root) return false;
    if (!ln_buf_push(out, LN_WIRE_VERSION)) return false;
    return ln_put_node(root, out);
}

bool ln_wire_decode(const uint8_t *data, size_t len, LNNode **out_root) {
    *out_root = NULL;
    size_t pos = 0;
    uint8_t ver = 0;
    if (!ln_get_byte(data, len, &pos, &ver) || ver != LN_WIRE_VERSION) return false;
    LNNode *root = NULL;
    if (!ln_get_node(data, len, &pos, LN_MAX_DEPTH, &root)) return false;
    if (pos != len) {
        ln_node_free(root);
        return false;
    }
    *out_root = root;
    return true;
}

static uint64_t ln_mix(uint64_t h, uint64_t x) {
    uint64_t z = (h ^ x) * 0x9e3779b97f4a7c15ULL;
    return z ^ (z >> 32);
}

uint64_t ln_wire_hash(const LNNode *node) {
    if (!node) return 0;
    LNBuf b;
    ln_buf_init(&b);
    if (!ln_put_head(node, &b)) {
        ln_buf_free(&b);
        return 0;
    }
    uint64_t h = 0xcbf29ce484222325ULL;
    for (size_t i = 0; i < b.len; i++) {
        h = (h ^ (uint64_t)b.data[i]) * 0x100000001b3ULL;
    }
    ln_buf_free(&b);
    for (size_t i = 0; i < node->kid_count; i++) {
        h = ln_mix(h, ln_wire_hash(node->kids[i]));
    }
    return h;
}

/* ============================================================================
 * Patch UI codec & patch application
 * ============================================================================ */

void ln_patch_free(LNPatch *p) {
    if (!p) return;
    free(p->path);
    switch (p->tag) {
        case LN_PATCH_REPLACE_ROOT:
            ln_node_free(p->u.tree);
            break;
        case LN_PATCH_UPDATE_DECOR:
            ln_decor_free(&p->u.decor);
            break;
        case LN_PATCH_UPDATE_PROPS:
            ln_props_free(p->kind, &p->u.props);
            break;
        case LN_PATCH_INSERT_CHILD:
            ln_node_free(p->u.insert_child.child);
            break;
        default:
            break;
    }
    memset(p, 0, sizeof(*p));
}

void ln_patch_list_free(LNPatchList *ps) {
    if (!ps) return;
    for (size_t i = 0; i < ps->count; i++) {
        ln_patch_free(&ps->items[i]);
    }
    free(ps->items);
    ps->items = NULL;
    ps->count = 0;
}

static bool ln_put_patch(const LNPatch *p, LNBuf *b) {
    if (!ln_buf_push(b, (uint8_t)p->tag)) return false;
    switch (p->tag) {
        case LN_PATCH_REPLACE_ROOT:
            return ln_put_node(p->u.tree, b);
        case LN_PATCH_UPDATE_DECOR:
            return ln_put_nat_list(b, p->path, p->path_len) && ln_put_decor(b, &p->u.decor);
        case LN_PATCH_UPDATE_PROPS:
            return ln_put_nat_list(b, p->path, p->path_len) &&
                   ln_put_nat(b, (uint64_t)p->kind) &&
                   ln_put_props(b, p->kind, &p->u.props);
        case LN_PATCH_UPDATE_SLOTS: {
            if (!ln_put_nat_list(b, p->path, p->path_len)) return false;
            if (!ln_put_nat(b, (uint64_t)p->kind)) return false;
            uint8_t sc = ln_kind_slot_count(p->kind);
            for (uint8_t i = 0; i < sc; i++) {
                if (!ln_put_bool(b, p->u.slots.vals[i])) return false;
            }
            return true;
        }
        case LN_PATCH_INSERT_CHILD:
            return ln_put_nat_list(b, p->path, p->path_len) &&
                   ln_put_nat(b, p->u.insert_child.index) &&
                   ln_put_node(p->u.insert_child.child, b);
        case LN_PATCH_REMOVE_CHILD:
            return ln_put_nat_list(b, p->path, p->path_len) &&
                   ln_put_nat(b, p->u.remove_child.index);
        case LN_PATCH_MOVE_CHILD:
            return ln_put_nat_list(b, p->path, p->path_len) &&
                   ln_put_nat(b, p->u.move_child.from_idx) &&
                   ln_put_nat(b, p->u.move_child.to_idx);
        default:
            return false;
    }
}

static bool ln_get_patch(const uint8_t *s, size_t len, size_t *pos, LNPatch *out) {
    memset(out, 0, sizeof(*out));
    uint8_t tag = 0;
    if (!ln_get_byte(s, len, pos, &tag)) return false;
    out->tag = (LNPatchTag)tag;
    switch (tag) {
        case LN_PATCH_REPLACE_ROOT:
            return ln_get_node(s, len, pos, LN_MAX_DEPTH, &out->u.tree);
        case LN_PATCH_UPDATE_DECOR:
            if (!ln_get_nat_list(s, len, pos, &out->path, &out->path_len)) goto fail;
            if (!ln_get_decor(s, len, pos, &out->u.decor)) goto fail;
            return true;
        case LN_PATCH_UPDATE_PROPS: {
            uint64_t kv = 0;
            if (!ln_get_nat_list(s, len, pos, &out->path, &out->path_len)) goto fail;
            if (!ln_get_enum(s, len, pos, LN_KIND_COUNT, &kv)) goto fail;
            out->kind = (LNKind)kv;
            if (!ln_get_props(s, len, pos, out->kind, &out->u.props)) goto fail;
            return true;
        }
        case LN_PATCH_UPDATE_SLOTS: {
            uint64_t kv = 0;
            if (!ln_get_nat_list(s, len, pos, &out->path, &out->path_len)) goto fail;
            if (!ln_get_enum(s, len, pos, LN_KIND_COUNT, &kv)) goto fail;
            out->kind = (LNKind)kv;
            out->u.slots.count = ln_kind_slot_count(out->kind);
            for (uint8_t i = 0; i < out->u.slots.count; i++) {
                if (!ln_get_bool(s, len, pos, &out->u.slots.vals[i])) goto fail;
            }
            return true;
        }
        case LN_PATCH_INSERT_CHILD:
            if (!ln_get_nat_list(s, len, pos, &out->path, &out->path_len)) goto fail;
            if (!ln_get_nat(s, len, pos, &out->u.insert_child.index)) goto fail;
            if (!ln_get_node(s, len, pos, LN_MAX_DEPTH, &out->u.insert_child.child)) goto fail;
            return true;
        case LN_PATCH_REMOVE_CHILD:
            if (!ln_get_nat_list(s, len, pos, &out->path, &out->path_len)) goto fail;
            if (!ln_get_nat(s, len, pos, &out->u.remove_child.index)) goto fail;
            return true;
        case LN_PATCH_MOVE_CHILD:
            if (!ln_get_nat_list(s, len, pos, &out->path, &out->path_len)) goto fail;
            if (!ln_get_nat(s, len, pos, &out->u.move_child.from_idx)) goto fail;
            if (!ln_get_nat(s, len, pos, &out->u.move_child.to_idx)) goto fail;
            return true;
        default:
            return false;
    }
fail:
    ln_patch_free(out);
    return false;
}

static bool ln_get_patch_list_raw(const uint8_t *s, size_t len, size_t *pos, LNPatchList *out) {
    out->items = NULL;
    out->count = 0;
    uint64_t n = 0;
    if (!ln_get_nat(s, len, pos, &n)) return false;
    if (n > (uint64_t)(len - *pos)) return false;
    if (n == 0) return true;
    size_t cnt = (size_t)n;
    out->items = (LNPatch *)calloc(cnt, sizeof(LNPatch));
    if (!out->items) return false;
    for (size_t i = 0; i < cnt; i++) {
        if (!ln_get_patch(s, len, pos, &out->items[i])) {
            out->count = i;
            ln_patch_list_free(out);
            return false;
        }
    }
    out->count = cnt;
    return true;
}

bool ln_patch_encode(const LNPatch *p, LNBuf *out) {
    if (!ln_buf_push(out, LN_PATCH_WIRE_VERSION)) return false;
    return ln_put_patch(p, out);
}

bool ln_patch_decode(const uint8_t *data, size_t len, LNPatch *out) {
    memset(out, 0, sizeof(*out));
    size_t pos = 0;
    uint8_t ver = 0;
    if (!ln_get_byte(data, len, &pos, &ver) || ver != LN_PATCH_WIRE_VERSION) return false;
    if (!ln_get_patch(data, len, &pos, out)) return false;
    if (pos != len) {
        ln_patch_free(out);
        return false;
    }
    return true;
}

bool ln_patch_list_encode(const LNPatchList *ps, LNBuf *out) {
    if (!ln_buf_push(out, LN_PATCH_WIRE_VERSION)) return false;
    if (!ln_put_nat(out, (uint64_t)ps->count)) return false;
    for (size_t i = 0; i < ps->count; i++) {
        if (!ln_put_patch(&ps->items[i], out)) return false;
    }
    return true;
}

bool ln_patch_list_decode(const uint8_t *data, size_t len, LNPatchList *out) {
    out->items = NULL;
    out->count = 0;
    size_t pos = 0;
    uint8_t ver = 0;
    if (!ln_get_byte(data, len, &pos, &ver) || ver != LN_PATCH_WIRE_VERSION) return false;
    if (!ln_get_patch_list_raw(data, len, &pos, out)) return false;
    if (pos != len) {
        ln_patch_list_free(out);
        return false;
    }
    return true;
}

static LNNode *ln_node_at(LNNode *root, const uint64_t *path, size_t path_len) {
    LNNode *cur = root;
    for (size_t i = 0; i < path_len; i++) {
        if (!cur || path[i] >= cur->kid_count) return NULL;
        cur = cur->kids[(size_t)path[i]];
    }
    return cur;
}

bool ln_apply_patch(const LNPatch *p, LNNode **root) {
    if (!p || !root) return false;
    if (p->tag == LN_PATCH_REPLACE_ROOT) {
        LNNode *copy = ln_node_clone(p->u.tree);
        if (!copy) return false;
        ln_node_free(*root);
        *root = copy;
        return true;
    }
    LNNode *target = ln_node_at(*root, p->path, p->path_len);
    if (!target) return false;
    switch (p->tag) {
        case LN_PATCH_UPDATE_DECOR: {
            LNDecor nd;
            if (!ln_decor_clone(&p->u.decor, &nd)) return false;
            ln_decor_free(&target->decor);
            target->decor = nd;
            return true;
        }
        case LN_PATCH_UPDATE_PROPS: {
            if (target->kind != p->kind) return false;
            LNProps np;
            if (!ln_props_clone(p->kind, &p->u.props, &np)) return false;
            ln_props_free(target->kind, &target->props);
            target->props = np;
            return true;
        }
        case LN_PATCH_UPDATE_SLOTS: {
            if (target->kind != p->kind) return false;
            target->slot_count = p->u.slots.count;
            memcpy(target->slots, p->u.slots.vals, sizeof(target->slots));
            return true;
        }
        case LN_PATCH_INSERT_CHILD: {
            uint64_t idx = p->u.insert_child.index;
            if (idx > target->kid_count) return false;
            LNNode *child = ln_node_clone(p->u.insert_child.child);
            if (!child) return false;
            LNNode **nk = (LNNode **)realloc(target->kids, (target->kid_count + 1) * sizeof(LNNode *));
            if (!nk) { ln_node_free(child); return false; }
            target->kids = nk;
            size_t pos = (size_t)idx;
            if (pos < target->kid_count) {
                memmove(&target->kids[pos + 1], &target->kids[pos], (target->kid_count - pos) * sizeof(LNNode *));
            }
            target->kids[pos] = child;
            target->kid_count += 1;
            return true;
        }
        case LN_PATCH_REMOVE_CHILD: {
            uint64_t idx = p->u.remove_child.index;
            if (idx >= target->kid_count) return false;
            size_t pos = (size_t)idx;
            ln_node_free(target->kids[pos]);
            if (pos + 1 < target->kid_count) {
                memmove(&target->kids[pos], &target->kids[pos + 1], (target->kid_count - pos - 1) * sizeof(LNNode *));
            }
            target->kid_count -= 1;
            return true;
        }
        case LN_PATCH_MOVE_CHILD: {
            uint64_t from = p->u.move_child.from_idx;
            uint64_t to = p->u.move_child.to_idx;
            if (from >= target->kid_count || to >= target->kid_count) return false;
            if (from == to) return true;
            size_t f = (size_t)from, t = (size_t)to;
            LNNode *item = target->kids[f];
            if (f < t) {
                memmove(&target->kids[f], &target->kids[f + 1], (t - f) * sizeof(LNNode *));
            } else {
                memmove(&target->kids[t + 1], &target->kids[t], (f - t) * sizeof(LNNode *));
            }
            target->kids[t] = item;
            return true;
        }
        default:
            return false;
    }
}

bool ln_apply_patches(const LNPatchList *ps, LNNode **root) {
    for (size_t i = 0; i < ps->count; i++) {
        if (!ln_apply_patch(&ps->items[i], root)) return false;
    }
    return true;
}

/* ============================================================================
 * Event codec & touch helper
 * ============================================================================ */

void ln_event_free(LNEvent *ev) {
    if (!ev) return;
    for (size_t i = 0; i < ev->path_len; i++) {
        if (ev->path[i].is_id) ln_str_free(&ev->path[i].id);
    }
    free(ev->path);
    free(ev->body);
    memset(ev, 0, sizeof(*ev));
}

bool ln_event_encode(const LNEvent *ev, LNBuf *out) {
    if (!ln_buf_push(out, LN_WIRE_VERSION)) return false;
    if (!ln_put_nat(out, ev->frame)) return false;
    if (!ln_put_nat(out, (uint64_t)ev->path_len)) return false;
    for (size_t i = 0; i < ev->path_len; i++) {
        if (ev->path[i].is_id) {
            if (!ln_put_bool(out, true)) return false;
            if (!ln_put_str(out, ev->path[i].id.data ? ev->path[i].id.data : "", ev->path[i].id.len)) return false;
            if (!ln_put_nat(out, 0)) return false;
        } else {
            if (!ln_put_bool(out, false)) return false;
            if (!ln_put_str(out, "", 0)) return false;
            if (!ln_put_nat(out, ev->path[i].index)) return false;
        }
    }
    if (!ln_put_nat(out, ev->kind)) return false;
    if (!ln_put_nat(out, ev->slot)) return false;
    if (!ln_put_bytes(out, ev->body, ev->body_len)) return false;
    return true;
}

bool ln_event_decode(const uint8_t *data, size_t len, LNEvent *out) {
    memset(out, 0, sizeof(*out));
    size_t pos = 0;
    uint8_t ver = 0;
    if (!ln_get_byte(data, len, &pos, &ver) || ver != LN_WIRE_VERSION) return false;
    if (!ln_get_nat(data, len, &pos, &out->frame)) goto fail;
    uint64_t plen = 0;
    if (!ln_get_nat(data, len, &pos, &plen)) goto fail;
    if (plen > (uint64_t)(len - pos)) goto fail;
    if (plen > 0) {
        size_t cnt = (size_t)plen;
        out->path = (LNStep *)calloc(cnt, sizeof(LNStep));
        if (!out->path) goto fail;
        for (size_t i = 0; i < cnt; i++) {
            bool is_id = false;
            LNStr s = { NULL, 0 };
            uint64_t idx = 0;
            if (!ln_get_bool(data, len, &pos, &is_id)) { out->path_len = i; goto fail; }
            if (!ln_get_str(data, len, &pos, &s)) { out->path_len = i; goto fail; }
            if (!ln_get_nat(data, len, &pos, &idx)) { ln_str_free(&s); out->path_len = i; goto fail; }
            if (is_id) {
                if (idx != 0) { ln_str_free(&s); out->path_len = i; goto fail; }
                out->path[i].is_id = true;
                out->path[i].id = s;
                out->path[i].index = 0;
            } else {
                if (s.len != 0) { ln_str_free(&s); out->path_len = i; goto fail; }
                ln_str_free(&s);
                out->path[i].is_id = false;
                out->path[i].index = idx;
            }
        }
        out->path_len = cnt;
    }
    if (!ln_get_nat(data, len, &pos, &out->kind)) goto fail;
    if (!ln_get_nat(data, len, &pos, &out->slot)) goto fail;
    if (!ln_get_bytes(data, len, &pos, &out->body, &out->body_len)) goto fail;
    if (pos != len) goto fail;
    return true;
fail:
    ln_event_free(out);
    return false;
}

bool ln_wire_touch_event(const LNNode *root, uint64_t frame,
                         const uint64_t *places, size_t places_len,
                         uint64_t slot, const uint8_t *body, size_t body_len,
                         LNEvent *out) {
    memset(out, 0, sizeof(*out));
    if (!root) return false;
    const LNNode *cur = root;
    if (places_len > 0) {
        out->path = (LNStep *)calloc(places_len, sizeof(LNStep));
        if (!out->path) return false;
    }
    for (size_t i = 0; i < places_len; i++) {
        if (places[i] >= cur->kid_count) {
            out->path_len = i;
            ln_event_free(out);
            return false;
        }
        cur = cur->kids[(size_t)places[i]];
        if (cur->has_id) {
            out->path[i].is_id = true;
            if (!ln_str_clone(&cur->id, &out->path[i].id)) {
                out->path_len = i;
                ln_event_free(out);
                return false;
            }
        } else {
            out->path[i].is_id = false;
            out->path[i].index = places[i];
        }
    }
    out->path_len = places_len;
    out->frame = frame;
    out->kind = (uint64_t)cur->kind;
    out->slot = slot;
    if (body_len > 0) {
        out->body = (uint8_t *)malloc(body_len);
        if (!out->body) { ln_event_free(out); return false; }
        memcpy(out->body, body, body_len);
        out->body_len = body_len;
    }
    return true;
}

/* ============================================================================
 * CAbi StepResult & AskList decoders
 * ============================================================================ */

void ln_step_result_free(LNStepResult *res) {
    if (!res) return;
    ln_patch_list_free(&res->patches);
    memset(res, 0, sizeof(*res));
}

bool ln_step_result_decode(const uint8_t *data, size_t len, LNStepResult *out) {
    memset(out, 0, sizeof(*out));
    size_t pos = 0;
    uint8_t ver = 0, st = 0;
    if (!ln_get_byte(data, len, &pos, &ver) || ver != LN_PATCH_WIRE_VERSION) return false;
    if (!ln_get_byte(data, len, &pos, &st)) return false;
    if (st == LN_STEP_ERROR) {
        if (pos != len) return false;
        out->status = LN_STEP_ERROR;
        return true;
    }
    if (st == LN_STEP_REJECT) {
        uint8_t why = 0;
        if (!ln_get_byte(data, len, &pos, &why) || why > LN_REJECT_BAD_EVENT) return false;
        out->status = LN_STEP_REJECT;
        out->reject_reason = (LNRejectReason)why;
    } else if (st == LN_STEP_PRESENT) {
        out->status = LN_STEP_PRESENT;
    } else {
        return false;
    }
    if (!ln_get_nat(data, len, &pos, &out->frame)) goto fail;
    if (!ln_get_patch_list_raw(data, len, &pos, &out->patches)) goto fail;
    if (pos != len) goto fail;
    return true;
fail:
    ln_step_result_free(out);
    return false;
}

void ln_ask_list_free(LNAskList *asks) {
    if (!asks) return;
    for (size_t i = 0; i < asks->count; i++) {
        free(asks->items[i].bytes);
    }
    free(asks->items);
    asks->items = NULL;
    asks->count = 0;
}

bool ln_ask_list_decode(const uint8_t *data, size_t len, LNAskList *out) {
    out->items = NULL;
    out->count = 0;
    size_t pos = 0;
    uint8_t ver = 0;
    if (!ln_get_byte(data, len, &pos, &ver) || ver != LN_PATCH_WIRE_VERSION) return false;
    uint64_t n = 0;
    if (!ln_get_nat(data, len, &pos, &n)) return false;
    if (n > (uint64_t)(len - pos)) return false;
    if (n > 0) {
        size_t cnt = (size_t)n;
        out->items = (LNAsk *)calloc(cnt, sizeof(LNAsk));
        if (!out->items) return false;
        for (size_t i = 0; i < cnt; i++) {
            LNAsk *a = &out->items[i];
            uint8_t tag = 0;
            if (!ln_get_byte(data, len, &pos, &tag)) { out->count = i; goto fail; }
            a->tag = (LNAskTag)tag;
            bool ok = false;
            switch (tag) {
                case LN_ASK_CALL:
                case LN_ASK_LISTEN:
                    ok = ln_get_nat(data, len, &pos, &a->id) &&
                         ln_get_nat(data, len, &pos, &a->cap) &&
                         ln_get_bytes(data, len, &pos, &a->bytes, &a->bytes_len);
                    break;
                case LN_ASK_SEND:
                    ok = ln_get_nat(data, len, &pos, &a->cap) &&
                         ln_get_bytes(data, len, &pos, &a->bytes, &a->bytes_len);
                    break;
                case LN_ASK_WITH_SECRET:
                    ok = ln_get_nat(data, len, &pos, &a->id) &&
                         ln_get_nat(data, len, &pos, &a->cap) &&
                         ln_get_nat(data, len, &pos, &a->extra) &&
                         ln_get_bytes(data, len, &pos, &a->bytes, &a->bytes_len);
                    break;
                case LN_ASK_TIMER:
                    ok = ln_get_nat(data, len, &pos, &a->id) &&
                         ln_get_nat(data, len, &pos, &a->extra);
                    break;
                case LN_ASK_STOP:
                    ok = ln_get_nat(data, len, &pos, &a->id);
                    break;
                default:
                    ok = false;
                    break;
            }
            if (!ok) { out->count = i + 1; goto fail; }
        }
        out->count = cnt;
    }
    if (pos != len) goto fail;
    return true;
fail:
    ln_ask_list_free(out);
    return false;
}
