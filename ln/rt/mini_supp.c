// Supplement for lean-silicon v0.2.0's Mini runtime (`emit-mini-rt --small-nat`):
// platform hooks (`rt_malloc`, `rt_free`, `rt_stop`, `rt_utf8_strict`) and the minimal
// freestanding platform/metadata/array/small-int cold helpers that `mini_rt.o` does not emit.
//
// `lean-silicon v0.2.0` natively emits `lean_dec_ref_cold`, `lean_byte_array_push`,
// `lean_byte_array_copy_slice`, `lean_string_to_utf8`, `lean_string_mk`, `lean_string_append`,
// `lean_mk_string_unchecked`, `lean_string_eq_cold`, `lean_sarray_eq_cold`,
// `lean_internal_panic_{unreachable,overflow,out_of_memory}`, and `lean_initialize_runtime_module`
// inside `mini_rt.o`; none of those are duplicated here.
//
// Does NOT stub Init initializers: freestanding links must compile and run Init's real initializers.
#include <stdint.h>
#include <stddef.h>

typedef struct { int32_t rc; uint16_t cs_sz; uint8_t other, tag; } O;
typedef struct { O h; O *f[]; } Ctor;
typedef struct { O h; size_t size, cap; O *f[]; } Arr;

extern O *lean_alloc_object(size_t);
extern void lean_free_object(O *);
extern O *lean_mk_string_unchecked(const char *, size_t, size_t);
extern void lean_dec_ref_cold(O *);

#define SC(o) ((uintptr_t)(o) & 1)
#define BOX(n) ((O *)(uintptr_t)(((size_t)(n) << 1) | 1))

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
  if (!p) return;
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

// RFC 3629 strict UTF-8 step validator for `lean_string_validate_utf8`.
// Returns byte length (1..4) of the valid sequence starting at `a`, or 0 if invalid/truncated.
int32_t rt_utf8_strict(uint32_t a, uint32_t b, uint32_t c, uint32_t d, size_t n) {
  if (n == 0) return 0;
  if (a < 0x80) return 1;
  if (a >= 0xC2 && a <= 0xDF) {
    return (n >= 2 && (b & 0xC0) == 0x80) ? 2 : 0;
  }
  if (a == 0xE0) {
    return (n >= 3 && b >= 0xA0 && b <= 0xBF && (c & 0xC0) == 0x80) ? 3 : 0;
  }
  if ((a >= 0xE1 && a <= 0xEC) || (a >= 0xEE && a <= 0xEF)) {
    return (n >= 3 && (b & 0xC0) == 0x80 && (c & 0xC0) == 0x80) ? 3 : 0;
  }
  if (a == 0xED) {
    return (n >= 3 && b >= 0x80 && b <= 0x9F && (c & 0xC0) == 0x80) ? 3 : 0;
  }
  if (a == 0xF0) {
    return (n >= 4 && b >= 0x90 && b <= 0xBF && (c & 0xC0) == 0x80 && (d & 0xC0) == 0x80) ? 4 : 0;
  }
  if (a >= 0xF1 && a <= 0xF3) {
    return (n >= 4 && (b & 0xC0) == 0x80 && (c & 0xC0) == 0x80 && (d & 0xC0) == 0x80) ? 4 : 0;
  }
  if (a == 0xF4) {
    return (n >= 4 && b >= 0x80 && b <= 0x8F && (c & 0xC0) == 0x80 && (d & 0xC0) == 0x80) ? 4 : 0;
  }
  return 0;
}

// --- Platform/version metadata & Init cold helpers not yet emitted by MiniRt
O *lean_system_platform_nbits(O *u) { (void)u; return BOX(64); }
uint8_t lean_system_platform_osx(O *u) {
  (void)u;
#if defined(__APPLE__)
  return 1;
#else
  return 0;
#endif
}
uint8_t lean_system_platform_linux(O *u) {
  (void)u;
#if defined(__linux__)
  return 1;
#else
  return 0;
#endif
}
uint8_t lean_system_platform_windows(O *u) { (void)u; return 0; }
uint8_t lean_system_platform_emscripten(O *u) { (void)u; return 0; }
O *lean_system_platform_target(O *u) {
  (void)u;
  return lean_mk_string_unchecked("freestanding", 12, 12);
}

O *lean_version_get_major(O *u) { (void)u; return BOX(4); }
O *lean_version_get_minor(O *u) { (void)u; return BOX(38); }
O *lean_version_get_patch(O *u) { (void)u; return BOX(0); }
uint8_t lean_version_get_is_release(O *u) { (void)u; return 1; }
O *lean_version_get_special_desc(O *u) { (void)u; return lean_mk_string_unchecked("", 0, 0); }
O *lean_get_githash(O *u) { (void)u; return lean_mk_string_unchecked("", 0, 0); }

O *lean_cstr_to_nat(const char *s) {
  // Small-nat mode: parse values <= 2^63-1 accurately; mask larger proof-level constants
  // (such as `UInt64.size = 2^64` initialized by `Init.Data.UInt`) like `lean_nat_pow` below.
  size_t acc = 0;
  if (s) {
    while (*s >= '0' && *s <= '9') {
      acc = acc * 10 + (size_t)(*s++ - '0');
    }
  }
  return BOX(acc & (((size_t)1 << 63) - 1));
}

O *lean_nat_pow(O *a, O *b) {
  size_t base = SC(a) ? ((uintptr_t)a >> 1) : 0;
  size_t exp = SC(b) ? ((uintptr_t)b >> 1) : 0;
  size_t acc = 1;
  while (exp--) acc *= base;
  return BOX(acc & (((size_t)1 << 63) - 1));
}

O *lean_string_of_usize(size_t n) {
  char buf[32];
  size_t len = 0;
  if (n == 0) {
    buf[len++] = '0';
  } else {
    char rev[32];
    size_t rlen = 0;
    while (n > 0) {
      rev[rlen++] = (char)('0' + (n % 10));
      n /= 10;
    }
    while (rlen > 0) buf[len++] = rev[--rlen];
  }
  return lean_mk_string_unchecked(buf, len, len);
}

O *lean_array_mk(O *list) {
  size_t n = 0;
  for (O *c = list; !SC(c); c = ((Ctor *)c)->f[1]) n++;
  Arr *a = (Arr *)lean_alloc_object(sizeof(Arr) + n * sizeof(O *));
  a->h.rc = 1; a->h.cs_sz = 0; a->h.other = 0; a->h.tag = 246;
  a->size = n; a->cap = n;
  size_t i = 0;
  for (O *c = list; !SC(c); c = ((Ctor *)c)->f[1]) {
    O *elem = ((Ctor *)c)->f[0];
    if (!SC(elem) && elem->rc > 0) elem->rc++;
    a->f[i++] = elem;
  }
  lean_dec_ref_cold(list);
  return &a->h;
}

O *lean_array_push(O *a, O *v) {
  Arr *arr = (Arr *)a;
  if (arr->h.rc == 1 && arr->size < arr->cap) {
    arr->f[arr->size++] = v;
    return a;
  }
  size_t n = arr->size;
  size_t ncap = (arr->h.rc == 1) ? (arr->cap ? arr->cap * 2 : 4) : (n + 1);
  if (ncap <= n) ncap = n + 1;
  if (ncap > ((size_t)-1 - sizeof(Arr)) / sizeof(O *)) rt_stop("out of memory");
  Arr *r = (Arr *)lean_alloc_object(sizeof(Arr) + ncap * sizeof(O *));
  r->h.rc = 1; r->h.cs_sz = 0; r->h.other = 0; r->h.tag = 246;
  r->size = n + 1; r->cap = ncap;
  if (arr->h.rc == 1) {
    for (size_t i = 0; i < n; i++) r->f[i] = arr->f[i];
    r->f[n] = v;
    lean_free_object(a);
  } else {
    for (size_t i = 0; i < n; i++) {
      O *elem = arr->f[i];
      if (!SC(elem) && elem->rc > 0) elem->rc++;
      r->f[i] = elem;
    }
    r->f[n] = v;
    lean_dec_ref_cold(a);
  }
  return &r->h;
}

O *lean_array_to_list(O *a) {
  Arr *arr = (Arr *)a;
  int exclusive = (arr->h.rc == 1);
  O *res = BOX(0);
  size_t i = arr->size;
  while (i > 0) {
    i--;
    O *elem = arr->f[i];
    if (!exclusive && !SC(elem) && elem->rc > 0) elem->rc++;
    Ctor *c = (Ctor *)lean_alloc_object(sizeof(Ctor) + 2 * sizeof(O *));
    c->h.rc = 1; c->h.cs_sz = 0; c->h.other = 2; c->h.tag = 1;
    c->f[0] = elem;
    c->f[1] = res;
    res = &c->h;
  }
  if (exclusive) lean_free_object(a);
  else lean_dec_ref_cold(a);
  return res;
}

// --- Small-int helpers (`--small-nat` mode: 32-bit signed tagged scalars, matching lean.h)
O *lean_int_neg_succ_of_nat(O *a) {
  if (!SC(a)) rt_stop("int overflow");
  size_t n = (uintptr_t)a >> 1;
  if (n > (size_t)INT32_MAX) rt_stop("int overflow");
  int64_t v = -(int64_t)(n + 1);
  return BOX((uint32_t)(int32_t)v);
}

O *lean_big_int64_to_int(int64_t n) { (void)n; rt_stop("int overflow"); return BOX(0); }
O *lean_big_int_to_nat(O *a) { (void)a; rt_stop("int overflow"); return BOX(0); }
O *lean_int_big_add(O *a, O *b) { (void)a; (void)b; rt_stop("int overflow"); return BOX(0); }
O *lean_int_big_sub(O *a, O *b) { (void)a; (void)b; rt_stop("int overflow"); return BOX(0); }
O *lean_int_big_neg(O *a) { (void)a; rt_stop("int overflow"); return BOX(0); }
uint8_t lean_int_big_eq(O *a, O *b) { (void)a; (void)b; rt_stop("int overflow"); return 0; }
uint8_t lean_int_big_lt(O *a, O *b) { (void)a; (void)b; rt_stop("int overflow"); return 0; }
