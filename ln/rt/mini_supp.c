// Supplement for lean-silicon's Mini runtime: platform hooks and the C runtime helpers Mini lacks.
// Derived from origin/ln/spike-tree:ln/spikes/tree/backends/rt_supp.c.
// Does NOT stub Init initializers: freestanding links must compile and run Init's real initializers.
#include <stdint.h>
#include <stddef.h>

typedef struct { int32_t rc; uint16_t cs_sz; uint8_t other, tag; } O;
typedef struct { O h; O *f[]; } Ctor;
typedef struct { O h; void *fun; uint16_t arity, nfixed; O *f[]; } Clo;
typedef struct { O h; size_t size, cap; O *f[]; } Arr;
typedef struct { O h; size_t size, cap; uint8_t d[]; } SArr;
typedef struct { O h; size_t size, cap, len; char d[]; } Str;

extern O *lean_alloc_object(size_t);
extern void lean_free_object(O *);
extern O *lean_alloc_sarray(unsigned, size_t, size_t);

#define SC(o) ((uintptr_t)(o) & 1)

uint64_t rt_live, rt_total, rt_heap_peak;

// --- Platform hooks
#ifdef HOSTED
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

void rt_stop(const char *s) {
  fprintf(stderr, "stop: %s\n", s);
  exit(3);
}

void *rt_malloc(size_t n) {
  void *p = malloc(n ? n : 8);
  if (!p) rt_stop("out of memory");
  rt_live++;
  rt_total++;
  return p;
}

void rt_free(void *p) {
  rt_live--;
  free(p);
}
#else
void *memcpy(void *d, const void *s, size_t n) {
  uint8_t *a = (uint8_t *)d;
  const uint8_t *b = (const uint8_t *)s;
  while (n--) *a++ = *b++;
  return d;
}

int memcmp(const void *s1, const void *s2, size_t n) {
  const uint8_t *a = (const uint8_t *)s1;
  const uint8_t *b = (const uint8_t *)s2;
  for (size_t i = 0; i < n; i++) {
    if (a[i] != b[i]) return (int)a[i] - (int)b[i];
  }
  return 0;
}

void rt_stop(const char *s) {
  (void)s;
#if defined(__aarch64__)
  for (;;) __asm__ volatile("wfe");
#elif defined(__x86_64__)
  for (;;) __asm__ volatile("hlt");
#else
  for (;;) {}
#endif
}

#define HEAP (16u << 20)
static uint8_t heap[HEAP] __attribute__((aligned(16)));
static size_t top;
static void *freel[64];

void *rt_malloc(size_t n) {
  // Sizes up to 1008 bytes keep a free list; each block stores its 16-byte chunk count before it.
  if (n > HEAP - 16) rt_stop("out of memory");
  size_t c = (n + 15) / 16;
  if (!c) c = 1;
  if (c < 64 && freel[c]) {
    void *p = freel[c];
    freel[c] = *(void **)p;
    rt_live++;
    rt_total++;
    return p;
  }
  if (c > (HEAP / 16) || top + c * 16 + 16 > HEAP) rt_stop("out of memory");
  *(size_t *)(heap + top + 8) = c;
  void *p = heap + top + 16;
  top += c * 16 + 16;
  if (top > rt_heap_peak) rt_heap_peak = top;
  rt_live++;
  rt_total++;
  return p;
}

void rt_free(void *p) {
  if (!p) return;
  rt_live--;
  size_t c = ((size_t *)p)[-1];
  if (c < 64) {
    *(void **)p = freel[c];
    freel[c] = p;
  }
}
#endif

int32_t rt_utf8_strict(uint32_t a, uint32_t b, uint32_t c, uint32_t d, size_t n) {
  (void)a; (void)b; (void)c; (void)d; (void)n;
  rt_stop("utf8");
  return 0;
}

void lean_internal_panic_overflow(void) { rt_stop("overflow"); }
void lean_internal_panic_out_of_memory(void) { rt_stop("out of memory"); }
void lean_internal_panic_unreachable(void) { rt_stop("unreachable"); }
void lean_initialize_runtime_module(void) {}

// --- C runtime helpers missing from MiniRt
// Iterative drop: pending objects are linked through the low 48 bits of their header (rc + cs_sz).
// Use memcpy for header punning to avoid strict-aliasing and alignment UB.
typedef struct { O h; O *value; O *closure; } Thunk;
typedef struct { O h; O *value; } Ref;

static uint64_t load_hdr(const O *o) {
  uint64_t v;
  memcpy(&v, o, sizeof(v));
  return v;
}

static void store_hdr(O *o, uint64_t v) {
  memcpy(o, &v, sizeof(v));
}

static void dec_child(O *y, O **todo) {
  if (!y || SC(y) || y->rc <= 0) return;
  if (y->rc > 1) { y->rc--; return; }
  uint64_t h = (load_hdr(y) & (0xffffull << 48)) | (uint64_t)(uintptr_t)(*todo);
  store_hdr(y, h);
  *todo = y;
}

void lean_dec_ref_cold(O *o) {
  if (!o || SC(o) || o->rc <= 0) return;
  if (o->rc > 1) { o->rc--; return; }
  O *todo = 0;
  store_hdr(o, load_hdr(o) & (0xffffull << 48));
  for (;;) {
    size_t n = 0;
    O **f = 0;
    if (o->tag <= 243) { n = o->other; f = ((Ctor *)o)->f; }
    else if (o->tag == 245) { n = ((Clo *)o)->nfixed; f = ((Clo *)o)->f; }
    else if (o->tag == 246) { n = ((Arr *)o)->size; f = ((Arr *)o)->f; }
    else if (o->tag == 251) {
      Thunk *t = (Thunk *)o;
      dec_child(t->value, &todo);
      dec_child(t->closure, &todo);
    } else if (o->tag == 253) {
      dec_child(((Ref *)o)->value, &todo);
    }
    for (size_t i = 0; i < n; i++) dec_child(f[i], &todo);
    lean_free_object(o);
    if (!(o = todo)) return;
    todo = (O *)(uintptr_t)(load_hdr(o) & 0xffffffffffffull);
  }
}

static SArr *alloc_grown_sarr(SArr *a, size_t need, uint8_t exact) {
  if (a->h.rc == 1 && a->cap >= need) return a;
  size_t c = need;
  if (!exact) {
    if (need > SIZE_MAX - 8) rt_stop("overflow");
    size_t doubled = a->cap <= SIZE_MAX / 2 ? a->cap * 2 : SIZE_MAX;
    c = doubled > need ? doubled : need + 8;
  }
  SArr *r = (SArr *)lean_alloc_sarray(1, a->size, c);
  for (size_t i = 0; i < a->size; i++) r->d[i] = a->d[i];
  return r;
}

O *lean_byte_array_push(O *a, uint8_t b) {
  SArr *s = (SArr *)a;
  if (s->size == SIZE_MAX) rt_stop("overflow");
  SArr *r = alloc_grown_sarr(s, s->size + 1, 0);
  r->d[r->size++] = b;
  if (r != s) lean_dec_ref_cold(&s->h);
  return &r->h;
}

static size_t unbox_nat_saturating(O *o) {
  return SC(o) ? (size_t)((uintptr_t)o >> 1) : ((size_t)-1 >> 1);
}

// src is borrowed, dst is owned (matches lean.h).
O *lean_byte_array_copy_slice(O *src, O *oso, O *dst, O *odo, O *olen, uint8_t exact) {
  SArr *s = (SArr *)src;
  SArr *d = (SArr *)dst;
  size_t so = unbox_nat_saturating(oso);
  size_t dn = unbox_nat_saturating(odo);
  size_t len = unbox_nat_saturating(olen);
  if (so >= s->size || len == 0) return dst;
  if (len > s->size - so) len = s->size - so;
  if (dn > d->size) dn = d->size;
  if (len > SIZE_MAX - dn) rt_stop("overflow");
  size_t end = dn + len > d->size ? dn + len : d->size;
  SArr *r = alloc_grown_sarr(d, end, exact);
  if (r == s && dn > so) {
    for (size_t i = len; i > 0; i--) r->d[dn + i - 1] = s->d[so + i - 1];
  } else {
    for (size_t i = 0; i < len; i++) r->d[dn + i] = s->d[so + i];
  }
  r->size = end;
  if (r != d) lean_dec_ref_cold(&d->h);
  return &r->h;
}

static Str *alloc_str(size_t bytes, size_t cap) {
  Str *s = (Str *)lean_alloc_object(sizeof(Str) + cap);
  s->h.rc = 1;
  s->h.cs_sz = 0;
  s->h.other = 0;
  s->h.tag = 249;
  s->size = bytes;
  s->cap = cap;
  s->len = 0;
  return s;
}

O *lean_mk_string_unchecked(const char *src, size_t sz, size_t len) {
  Str *s = alloc_str(sz + 1, sz + 1);
  s->len = len;
  for (size_t i = 0; i < sz; i++) s->d[i] = src[i];
  s->d[sz] = 0;
  return &s->h;
}

uint8_t lean_string_eq_cold(O *o, O *p) {
  Str *a = (Str *)o;
  Str *b = (Str *)p;
  if (a->size != b->size) return 0;
  for (size_t i = 0; i < a->size; i++) {
    if (a->d[i] != b->d[i]) return 0;
  }
  return 1;
}

uint8_t lean_sarray_eq_cold(O *o, O *p) {
  SArr *a = (SArr *)o;
  SArr *b = (SArr *)p;
  if (a->size != b->size) return 0;
  for (size_t i = 0; i < a->size; i++) {
    if (a->d[i] != b->d[i]) return 0;
  }
  return 1;
}

O *lean_string_to_utf8(O *o) {
  Str *s = (Str *)o;
  size_t n = s->size > 0 ? s->size - 1 : 0;
  SArr *r = (SArr *)lean_alloc_sarray(1, n, n);
  for (size_t i = 0; i < n; i++) r->d[i] = (uint8_t)s->d[i];
  lean_dec_ref_cold(o);
  return &r->h;
}

// o is owned, p is borrowed (matches lean.h).
O *lean_string_append(O *o, O *p) {
  Str *a = (Str *)o;
  Str *b = (Str *)p;
  if (b->size <= 1) return o;
  size_t sa_bytes = a->size > 0 ? a->size - 1 : 0;
  size_t sb_bytes = b->size - 1;
  if (sb_bytes > SIZE_MAX - sa_bytes - 1) rt_stop("overflow");
  size_t n = sa_bytes + sb_bytes + 1;
  size_t la = a->len;
  size_t lb = b->len;
  Str *r = a;
  if (a->h.rc != 1 || a->cap < n) {
    size_t cap = n <= SIZE_MAX / 2 ? n * 2 : n;
    r = alloc_str(n, cap);
    for (size_t i = 0; i < sa_bytes; i++) r->d[i] = a->d[i];
  }
  for (size_t i = 0; i < sb_bytes; i++) r->d[sa_bytes + i] = b->d[i];
  r->d[sa_bytes + sb_bytes] = 0;
  r->size = n;
  r->len = la + lb;
  if (r != a) lean_dec_ref_cold(o);
  return &r->h;
}

// cs is consumed (matches lean.h).
O *lean_string_mk(O *cs) {
  size_t n = 0, k = 0;
  for (O *c = cs; !SC(c); c = ((Ctor *)c)->f[1]) {
    uint32_t x = (uint32_t)((uintptr_t)((Ctor *)c)->f[0] >> 1);
    n += x < 0x80 ? 1 : x < 0x800 ? 2 : x < 0x10000 ? 3 : 4;
    k++;
  }
  Str *s = alloc_str(n + 1, n + 1);
  s->len = k;
  char *d = s->d;
  for (O *c = cs; !SC(c); c = ((Ctor *)c)->f[1]) {
    uint32_t x = (uint32_t)((uintptr_t)((Ctor *)c)->f[0] >> 1);
    if (x < 0x80) {
      *d++ = (char)x;
    } else if (x < 0x800) {
      *d++ = (char)(0xc0 | (x >> 6));
      *d++ = (char)(0x80 | (x & 63));
    } else if (x < 0x10000) {
      *d++ = (char)(0xe0 | (x >> 12));
      *d++ = (char)(0x80 | ((x >> 6) & 63));
      *d++ = (char)(0x80 | (x & 63));
    } else {
      *d++ = (char)(0xf0 | (x >> 18));
      *d++ = (char)(0x80 | ((x >> 12) & 63));
      *d++ = (char)(0x80 | ((x >> 6) & 63));
      *d++ = (char)(0x80 | (x & 63));
    }
  }
  *d = 0;
  lean_dec_ref_cold(cs);
  return &s->h;
}
