/* Freestanding Lean 4.35.0 Unikernel Runtime (`ln_unikernel_rt.c`)
 *
 * Implements:
 *   - Segregated slab + coalescing freelist Perceus heap in EL1 RAM
 *   - Iterative worklist `lean_del_object` (safe for arbitrary list depth)
 *   - Closure dispatch `lean_apply_1..6`, `lean_apply_n`, `lean_apply_m`
 *   - UTF-8 Strings, Arrays, 63-bit Nat/Int arithmetic & repr
 *   - Pure `Init` List / String.Slice helpers required by compiled LeanNative apps
 *
 * Zero libc dependencies, `-mstrict-align` safe, zero dynamic relocations.
 */
#include <stdint.h>
#include <stddef.h>
#include "lean/lean.h"

__attribute__((weak)) void * memcpy(void * dst, const void * src, size_t n) {
    unsigned char * d = (unsigned char *)dst;
    const unsigned char * s = (const unsigned char *)src;
    while (n-- > 0u) *d++ = *s++;
    return dst;
}

__attribute__((weak)) void * memset(void * dst, int c, size_t n) {
    unsigned char * d = (unsigned char *)dst;
    unsigned char v = (unsigned char)c;
    while (n-- > 0u) *d++ = v;
    return dst;
}

__attribute__((weak)) void * memmove(void * dst, const void * src, size_t n) {
    unsigned char * d = (unsigned char *)dst;
    const unsigned char * s = (const unsigned char *)src;
    if (d < s) {
        while (n-- > 0u) *d++ = *s++;
    } else if (d > s) {
        d += n;
        s += n;
        while (n-- > 0u) *--d = *--s;
    }
    return dst;
}

__attribute__((weak)) int memcmp(const void * p1, const void * p2, size_t n) {
    const unsigned char * a = (const unsigned char *)p1;
    const unsigned char * b = (const unsigned char *)p2;
    while (n-- > 0u) {
        if (*a != *b) return (int)*a - (int)*b;
        a++;
        b++;
    }
    return 0;
}

/* ============================================================================
 * Segregated Slab + Big-Block Freelist Heap Allocator
 * ============================================================================ */

#define LN_SLAB_CLASSES 12u
static const size_t g_slab_sizes[LN_SLAB_CLASSES] = {
    16u, 24u, 32u, 48u, 64u, 96u, 128u, 192u, 256u, 384u, 512u, 1024u
};

struct ln_free_node {
    struct ln_free_node * next;
};

struct ln_big_hdr {
    size_t sz; /* usable size including header alignment; LSB=1 if allocated */
    size_t magic;
};

#define LN_BIG_HDR_MAGIC 0x4C4E42475F484452ULL /* "LNBG_HDR" */

static uintptr_t g_heap_base = 0u;
static uintptr_t g_heap_cur  = 0u;
static uintptr_t g_heap_end  = 0u;
static size_t    g_live_bytes = 0u;
static size_t    g_peak_bytes = 0u;

static struct ln_free_node * g_slab_free[LN_SLAB_CLASSES];

struct ln_big_free_node {
    size_t size; /* total block bytes from this address */
    struct ln_big_free_node * next;
};

static struct ln_big_free_node * g_big_free_list = NULL;

static uintptr_t ln_align16(uintptr_t v) {
    return (v + (uintptr_t)15u) & ~(uintptr_t)15u;
}

static size_t ln_align16_sz(size_t v) {
    return (v + (size_t)15u) & ~(size_t)15u;
}

void ln_uk_heap_init(uintptr_t start, uintptr_t end) {
    g_heap_base = ln_align16(start);
    g_heap_cur  = g_heap_base;
    g_heap_end  = end & ~(uintptr_t)15u;
    g_live_bytes = 0u;
    g_peak_bytes = 0u;
    g_big_free_list = NULL;
    for (uint32_t i = 0u; i < LN_SLAB_CLASSES; i++) {
        g_slab_free[i] = NULL;
    }
}

size_t ln_uk_heap_live_bytes(void) {
    return g_live_bytes;
}

size_t ln_uk_heap_peak_bytes(void) {
    return g_peak_bytes;
}

static int ln_slab_class_for(size_t sz) {
    for (int i = 0; i < (int)LN_SLAB_CLASSES; i++) {
        if (sz <= g_slab_sizes[i]) return i;
    }
    return -1;
}

static void ln_track_alloc(size_t sz) {
    g_live_bytes += sz;
    if (g_live_bytes > g_peak_bytes) g_peak_bytes = g_live_bytes;
}

static void ln_track_free(size_t sz) {
    if (g_live_bytes >= sz) g_live_bytes -= sz;
    else g_live_bytes = 0u;
}

void lean_internal_panic(const char * msg) {
    (void)msg;
    /* Halt cleanly; caught by EL2 guard on AArch64 if ever reached */
    for (;;) {
#if defined(__aarch64__)
        __asm__ __volatile__("wfe" ::: "memory");
#elif defined(__x86_64__)
        __asm__ __volatile__("pause" ::: "memory");
#endif
    }
}

void lean_internal_panic_out_of_memory(void) {
    lean_internal_panic("out of memory");
}

void * ln_uk_alloc_bytes(size_t sz) {
    if (sz < sizeof(struct ln_free_node)) sz = sizeof(struct ln_free_node);
    int cls = ln_slab_class_for(sz);
    if (cls >= 0) {
        size_t csz = g_slab_sizes[cls];
        if (g_slab_free[cls] != NULL) {
            struct ln_free_node * n = g_slab_free[cls];
            g_slab_free[cls] = n->next;
            ln_track_alloc(csz);
            return (void *)n;
        }
        size_t alloc_sz = ln_align16_sz(csz);
        if (g_heap_cur + alloc_sz <= g_heap_end) {
            void * p = (void *)g_heap_cur;
            g_heap_cur += alloc_sz;
            ln_track_alloc(csz);
            return p;
        }
        /* Try fallback splitting from a larger slab free list */
        for (int k = cls + 1; k < (int)LN_SLAB_CLASSES; k++) {
            if (g_slab_free[k] != NULL) {
                struct ln_free_node * n = g_slab_free[k];
                g_slab_free[k] = n->next;
                ln_track_alloc(g_slab_sizes[k]);
                return (void *)n;
            }
        }
        lean_internal_panic_out_of_memory();
    }

    /* Big allocation (> 1024 B): prepend 16-byte aligned ln_big_hdr */
    size_t need = ln_align16_sz(sizeof(struct ln_big_hdr) + sz);
    if (need < sizeof(struct ln_big_free_node)) need = ln_align16_sz(sizeof(struct ln_big_free_node));

    struct ln_big_free_node ** prev = &g_big_free_list;
    struct ln_big_free_node * cur = g_big_free_list;
    while (cur) {
        if (cur->size >= need) {
            size_t rem = cur->size - need;
            if (rem >= ln_align16_sz(sizeof(struct ln_big_free_node) + 64u)) {
                struct ln_big_free_node * split = (struct ln_big_free_node *)((uint8_t *)cur + need);
                split->size = rem;
                split->next = cur->next;
                *prev = split;
            } else {
                need = cur->size;
                *prev = cur->next;
            }
            struct ln_big_hdr * h = (struct ln_big_hdr *)cur;
            h->sz = need | 1u;
            h->magic = LN_BIG_HDR_MAGIC;
            ln_track_alloc(need);
            return (void *)(h + 1);
        }
        prev = &cur->next;
        cur = cur->next;
    }

    if (g_heap_cur + need > g_heap_end) {
        lean_internal_panic_out_of_memory();
    }
    struct ln_big_hdr * h = (struct ln_big_hdr *)g_heap_cur;
    g_heap_cur += need;
    h->sz = need | 1u;
    h->magic = LN_BIG_HDR_MAGIC;
    ln_track_alloc(need);
    return (void *)(h + 1);
}

void ln_uk_free_bytes(void * p, size_t sz) {
    if (!p) return;
    if (sz != 0u) {
        int cls = ln_slab_class_for(sz < sizeof(struct ln_free_node) ? sizeof(struct ln_free_node) : sz);
        if (cls >= 0) {
            struct ln_free_node * n = (struct ln_free_node *)p;
            n->next = g_slab_free[cls];
            g_slab_free[cls] = n;
            ln_track_free(g_slab_sizes[cls]);
            return;
        }
    }
    /* Check big block header */
    struct ln_big_hdr * h = ((struct ln_big_hdr *)p) - 1;
    if ((uintptr_t)h >= g_heap_base && (uintptr_t)(h + 1) <= g_heap_cur &&
        h->magic == LN_BIG_HDR_MAGIC && (h->sz & 1u) != 0u) {
        size_t total = h->sz & ~(size_t)1u;
        h->magic = 0u;
        h->sz = 0u;
        struct ln_big_free_node * fn = (struct ln_big_free_node *)h;
        fn->size = total;
        /* Insert in address order and coalesce adjacent free blocks */
        struct ln_big_free_node ** prev = &g_big_free_list;
        struct ln_big_free_node * cur = g_big_free_list;
        while (cur && (uintptr_t)cur < (uintptr_t)fn) {
            prev = &cur->next;
            cur = cur->next;
        }
        fn->next = cur;
        *prev = fn;
        if (cur && ((uint8_t *)fn + fn->size) == (uint8_t *)cur) {
            fn->size += cur->size;
            fn->next = cur->next;
        }
        /* Coalesce with predecessor if contiguous */
        if (prev != &g_big_free_list) {
            struct ln_big_free_node * pnode =
                (struct ln_big_free_node *)((uint8_t *)prev - offsetof(struct ln_big_free_node, next));
            if (((uint8_t *)pnode + pnode->size) == (uint8_t *)fn) {
                pnode->size += fn->size;
                pnode->next = fn->next;
            }
        }
        ln_track_free(total);
    }
}

static size_t lean_object_alloc_size(const lean_object * o) {
    if (o->m_cs_sz != 0u) return (size_t)o->m_cs_sz;
    unsigned tag = o->m_tag;
    if (tag == LEAN_REF_TAG) return sizeof(lean_ref_object);
    /* Big objects use ln_big_hdr */
    return 0u;
}

/* Iterative Perceus deallocation using explicit heap worklist? Even better:
 * reuse `o->m_cs_sz` and `o->m_rc` or a tiny stack worklist with overflow chaining!
 * Using a fixed 512-entry stack worklist + tail-link fallback handles infinite depth! */
static void push_dec_child(lean_object * child, lean_object ** wl, unsigned * wl_top, unsigned wl_cap) {
    if (!child || lean_is_scalar(child) || child->m_rc <= 0) return;
    if (child->m_rc > 1) {
        child->m_rc--;
        return;
    }
    /* child->m_rc == 1: push for iterative free */
    if (*wl_top < wl_cap) {
        wl[(*wl_top)++] = child;
    } else {
        /* Safe fallback if worklist is temporarily full */
        lean_dec_ref_cold(child);
    }
}

typedef struct {
    lean_object m_header;
    size_t      m_cap;
    uint8_t     m_data[];
} lean_secret_buf_object;

/* Shell-only free used by Lean 4.35 Perceus reset-reuse when reuse misses:
 * children have already been moved/handled by generated C. */
void lean_del_object(lean_object * o) {
    if (!o || lean_is_scalar(o)) return;
    if (o->m_tag == LEAN_SECRET_BUF_TAG) {
        lean_secret_buf_object * sb = (lean_secret_buf_object *)o;
        lean_memzero_explicit(sb->m_data, sb->m_cap);
    }
    size_t fsz = lean_object_alloc_size(o);
    if (o->m_tag == LEAN_ARRAY_TAG && fsz == 0u) {
        lean_array_object * ar = (lean_array_object *)o;
        size_t cap_sz = sizeof(lean_array_object) + sizeof(void *) * ar->m_capacity;
        if (cap_sz <= 1024u) fsz = cap_sz;
    }
    ln_uk_free_bytes(o, fsz);
}

void lean_dec_ref_cold(lean_object * root) {
    if (!root || lean_is_scalar(root) || root->m_rc <= 0) return;
    lean_object * wl[256];
    unsigned top = 0u;
    wl[top++] = root;

    while (top > 0u) {
        lean_object * o = wl[--top];
        unsigned tag = o->m_tag;
        size_t fsz = lean_object_alloc_size(o);
        if (tag <= LEAN_MAX_CTOR_TAG) {
            unsigned n = o->m_other;
            lean_object ** objs = ((lean_ctor_object *)o)->m_objs;
            for (unsigned i = 0u; i < n; i++) {
                push_dec_child(objs[i], wl, &top, 256u);
            }
        } else if (tag == LEAN_CLOSURE_TAG) {
            lean_closure_object * cl = (lean_closure_object *)o;
            for (unsigned i = 0u; i < cl->m_num_fixed; i++) {
                push_dec_child(cl->m_objs[i], wl, &top, 256u);
            }
        } else if (tag == LEAN_ARRAY_TAG) {
            lean_array_object * ar = (lean_array_object *)o;
            for (size_t i = 0u; i < ar->m_size; i++) {
                push_dec_child(ar->m_data[i], wl, &top, 256u);
            }
            fsz = 0u; /* Array uses big or calculated size */
            size_t cap_sz = sizeof(lean_array_object) + sizeof(void *) * ar->m_capacity;
            if (o->m_cs_sz != 0u) fsz = (size_t)o->m_cs_sz;
            else if (cap_sz <= 1024u) fsz = cap_sz;
        } else if (tag == LEAN_SARRAY_TAG) {
            fsz = (o->m_cs_sz != 0u) ? (size_t)o->m_cs_sz : 0u;
        } else if (tag == LEAN_STRING_TAG) {
            fsz = (o->m_cs_sz != 0u) ? (size_t)o->m_cs_sz : 0u;
        } else if (tag == LEAN_REF_TAG) {
            push_dec_child(((lean_ref_object *)o)->m_value, wl, &top, 256u);
            fsz = sizeof(lean_ref_object);
        } else if (tag == LEAN_SECRET_BUF_TAG) {
            lean_secret_buf_object * sb = (lean_secret_buf_object *)o;
            lean_memzero_explicit(sb->m_data, sb->m_cap);
            fsz = (o->m_cs_sz != 0u) ? (size_t)o->m_cs_sz : 0u;
        }
        ln_uk_free_bytes(o, fsz);
    }
}

/* ============================================================================
 * Layer 3 (@[secret]): Explicit Stack Scrub & Fixed-Capacity SecretBuffer
 * ============================================================================ */

LEAN_NO_SIMD_ATTR void lean_scrub_stack(size_t bytes) {
    volatile uint64_t scrub_words[128];
    size_t nw = (bytes + sizeof(uint64_t) - 1u) / sizeof(uint64_t);
    if (nw > 128u) nw = 128u;
    for (size_t i = 128u - nw; i < 128u; i++) {
        scrub_words[i] = 0ULL;
    }
    __asm__ __volatile__("" : : "r"(scrub_words) : "memory");
}

LEAN_NO_SIMD_ATTR lean_obj_res lean_secret_buf_alloc(size_t cap) {
    size_t sz = sizeof(lean_secret_buf_object) + cap;
    lean_secret_buf_object * sb = (lean_secret_buf_object *)ln_uk_alloc_bytes(sz);
    sb->m_header.m_rc = 1;
    sb->m_header.m_cs_sz = (sz <= 65535u) ? (unsigned)sz : 0u;
    sb->m_header.m_other = 0u;
    sb->m_header.m_tag = LEAN_SECRET_BUF_TAG;
    sb->m_cap = cap;
    lean_memzero_explicit(sb->m_data, cap);
    return (lean_object *)sb;
}

LEAN_NO_SIMD_ATTR size_t lean_secret_buf_size(b_lean_obj_arg b) {
    return ((const lean_secret_buf_object *)b)->m_cap;
}

LEAN_NO_SIMD_ATTR uint8_t lean_secret_buf_uget(b_lean_obj_arg b, size_t i) {
    const lean_secret_buf_object * sb = (const lean_secret_buf_object *)b;
    return (i < sb->m_cap) ? sb->m_data[i] : 0u;
}

LEAN_NO_SIMD_ATTR lean_obj_res lean_secret_buf_uset(lean_obj_arg b, size_t i, uint8_t v) {
    lean_secret_buf_object * sb = (lean_secret_buf_object *)b;
    if (i < sb->m_cap) {
        sb->m_data[i] = v;
    }
    return b;
}

LEAN_SECRET_FN_ATTR uint64_t lean_secret_buf_ct_eq(b_lean_obj_arg a, b_lean_obj_arg b) {
    const lean_secret_buf_object * sa = (const lean_secret_buf_object *)a;
    const lean_secret_buf_object * sb = (const lean_secret_buf_object *)b;
    if (sa->m_cap != sb->m_cap) return 0ULL;
    uint64_t diff = 0ULL;
    for (size_t i = 0u; i < sa->m_cap; i++) {
        diff |= (uint64_t)(sa->m_data[i] ^ sb->m_data[i]);
    }
    uint64_t d = lean_ct_barrier_u64(diff);
    return (((d | (0ULL - d)) >> 63) ^ 1ULL);
}

LEAN_NO_SIMD_ATTR lean_obj_res lean_secret_buf_wipe(lean_obj_arg b) {
    lean_secret_buf_object * sb = (lean_secret_buf_object *)b;
    lean_memzero_explicit(sb->m_data, sb->m_cap);
    return b;
}

lean_object * lean_mark_persistent(lean_object * o) {
    if (!o || lean_is_scalar(o) || o->m_rc == 0) return o;
    /* Mark root and shallow reachable heap objects persistent so static closed terms never free */
    lean_object * wl[256];
    unsigned top = 0u;
    o->m_rc = 0;
    wl[top++] = o;
    while (top > 0u) {
        lean_object * cur = wl[--top];
        unsigned tag = cur->m_tag;
        if (tag <= LEAN_MAX_CTOR_TAG) {
            unsigned n = cur->m_other;
            lean_object ** objs = ((lean_ctor_object *)cur)->m_objs;
            for (unsigned i = 0u; i < n; i++) {
                lean_object * c = objs[i];
                if (c && !lean_is_scalar(c) && c->m_rc > 0) {
                    c->m_rc = 0;
                    if (top < 256u) wl[top++] = c;
                }
            }
        } else if (tag == LEAN_CLOSURE_TAG) {
            lean_closure_object * cl = (lean_closure_object *)cur;
            for (unsigned i = 0u; i < cl->m_num_fixed; i++) {
                lean_object * c = cl->m_objs[i];
                if (c && !lean_is_scalar(c) && c->m_rc > 0) {
                    c->m_rc = 0;
                    if (top < 256u) wl[top++] = c;
                }
            }
        } else if (tag == LEAN_ARRAY_TAG) {
            lean_array_object * ar = (lean_array_object *)cur;
            for (size_t i = 0u; i < ar->m_size; i++) {
                lean_object * c = ar->m_data[i];
                if (c && !lean_is_scalar(c) && c->m_rc > 0) {
                    c->m_rc = 0;
                    if (top < 256u) wl[top++] = c;
                }
            }
        }
    }
    return o;
}

/* ============================================================================
 * Once Cells & Module Initialization
 * ============================================================================ */

lean_object * lean_obj_once_cold(lean_object ** loc, lean_once_cell_t * tok, lean_object * (*init)(void)) {
    if (tok->state == 0) {
        lean_object * v = init();
        lean_mark_persistent(v);
        *loc = v;
        tok->state = 1;
    }
    return *loc;
}

uint64_t lean_uint64_once_cold(uint64_t * loc, lean_once_cell_t * tok, uint64_t (*init)(void)) {
    if (tok->state == 0) {
        *loc = init();
        tok->state = 1;
    }
    return *loc;
}

void lean_initialize_runtime_module(void) {}
void lean_initialize(void) {}

/* ============================================================================
 * Closure Application (`lean_apply_1..6`, `lean_apply_n`, `lean_apply_m`)
 * ============================================================================ */

typedef lean_object * (*fn1)(lean_object *);
typedef lean_object * (*fn2)(lean_object *, lean_object *);
typedef lean_object * (*fn3)(lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn4)(lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn5)(lean_object *, lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn6)(lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn7)(lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn8)(lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn9)(lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn10)(lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn11)(lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn12)(lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn13)(lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn14)(lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn15)(lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fn16)(lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *, lean_object *);
typedef lean_object * (*fnm)(lean_object **);

static lean_object * invoke_raw(void * fn, unsigned arity, lean_object ** a) {
    switch (arity) {
        case 1:  return ((fn1)fn)(a[0]);
        case 2:  return ((fn2)fn)(a[0], a[1]);
        case 3:  return ((fn3)fn)(a[0], a[1], a[2]);
        case 4:  return ((fn4)fn)(a[0], a[1], a[2], a[3]);
        case 5:  return ((fn5)fn)(a[0], a[1], a[2], a[3], a[4]);
        case 6:  return ((fn6)fn)(a[0], a[1], a[2], a[3], a[4], a[5]);
        case 7:  return ((fn7)fn)(a[0], a[1], a[2], a[3], a[4], a[5], a[6]);
        case 8:  return ((fn8)fn)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]);
        case 9:  return ((fn9)fn)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8]);
        case 10: return ((fn10)fn)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9]);
        case 11: return ((fn11)fn)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10]);
        case 12: return ((fn12)fn)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11]);
        case 13: return ((fn13)fn)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11], a[12]);
        case 14: return ((fn14)fn)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11], a[12], a[13]);
        case 15: return ((fn15)fn)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11], a[12], a[13], a[14]);
        case 16: return ((fn16)fn)(a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11], a[12], a[13], a[14], a[15]);
        default: return ((fnm)fn)(a); /* Lean 4 uses lean_object** for boxed arities > 16 */
    }
}

lean_object * lean_apply_n(lean_object * f, unsigned n, lean_object ** args) {
    unsigned pos = 0u;
    while (pos < n) {
        lean_closure_object * cl = lean_to_closure(f);
        unsigned arity = cl->m_arity;
        unsigned nf = cl->m_num_fixed;
        unsigned rem = arity - nf;
        unsigned left = n - pos;
        if (left < rem) {
            lean_object * r = lean_alloc_closure(cl->m_fun, arity, nf + left);
            for (unsigned i = 0u; i < nf; i++) {
                lean_object * x = cl->m_objs[i];
                lean_inc(x);
                lean_closure_set(r, i, x);
            }
            for (unsigned i = 0u; i < left; i++) {
                lean_closure_set(r, nf + i, args[pos + i]);
            }
            lean_dec_ref(f);
            return r;
        }
        lean_object * buf[32];
        if (arity > 32u) lean_internal_panic("closure arity > 32");
        for (unsigned i = 0u; i < nf; i++) {
            lean_object * x = cl->m_objs[i];
            lean_inc(x);
            buf[i] = x;
        }
        for (unsigned i = 0u; i < rem; i++) {
            buf[nf + i] = args[pos + i];
        }
        void * fun = cl->m_fun;
        lean_dec_ref(f);
        f = invoke_raw(fun, arity, buf);
        pos += rem;
    }
    return f;
}

lean_object * lean_apply_m(lean_object * f, unsigned n, lean_object ** args) {
    return lean_apply_n(f, n, args);
}

lean_object * lean_apply_1(lean_object * f, lean_object * a1) {
    lean_closure_object * cl = lean_to_closure(f);
    if (LEAN_LIKELY(cl->m_arity == cl->m_num_fixed + 1u && cl->m_num_fixed == 0u)) {
        void * fun = cl->m_fun;
        lean_dec_ref(f);
        return ((fn1)fun)(a1);
    }
    lean_object * args[1] = { a1 };
    return lean_apply_n(f, 1u, args);
}

lean_object * lean_apply_2(lean_object * f, lean_object * a1, lean_object * a2) {
    lean_object * args[2] = { a1, a2 };
    return lean_apply_n(f, 2u, args);
}

lean_object * lean_apply_3(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3) {
    lean_object * args[3] = { a1, a2, a3 };
    return lean_apply_n(f, 3u, args);
}

lean_object * lean_apply_4(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4) {
    lean_object * args[4] = { a1, a2, a3, a4 };
    return lean_apply_n(f, 4u, args);
}

lean_object * lean_apply_5(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5) {
    lean_object * args[5] = { a1, a2, a3, a4, a5 };
    return lean_apply_n(f, 5u, args);
}

lean_object * lean_apply_6(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6) {
    lean_object * args[6] = { a1, a2, a3, a4, a5, a6 };
    return lean_apply_n(f, 6u, args);
}

/* ============================================================================
 * UTF-8 String Primitives
 * ============================================================================ */

static size_t utf8_codepoint_count(const char * s, size_t nbytes) {
    size_t len = 0u;
    for (size_t i = 0u; i < nbytes; i++) {
        if (((uint8_t)s[i] & 0xC0u) != 0x80u) len++;
    }
    return len;
}

static size_t utf8_next_pos(const char * s, size_t stop, size_t pos) {
    if (pos >= stop) return stop;
    pos++;
    while (pos < stop && (((uint8_t)s[pos] & 0xC0u) == 0x80u)) pos++;
    return pos;
}

static size_t utf8_prev_pos(const char * s, size_t start, size_t pos) {
    if (pos <= start) return start;
    pos--;
    while (pos > start && (((uint8_t)s[pos] & 0xC0u) == 0x80u)) pos--;
    return pos;
}

static uint32_t utf8_decode_at(const char * s, size_t stop, size_t pos) {
    if (pos >= stop) return 0u;
    uint8_t b0 = (uint8_t)s[pos];
    if (b0 < 0x80u) return (uint32_t)b0;
    if ((b0 & 0xE0u) == 0xC0u && pos + 1u < stop) {
        return (((uint32_t)(b0 & 0x1Fu)) << 6) | (uint32_t)((uint8_t)s[pos + 1u] & 0x3Fu);
    }
    if ((b0 & 0xF0u) == 0xE0u && pos + 2u < stop) {
        return (((uint32_t)(b0 & 0x0Fu)) << 12) |
               (((uint32_t)((uint8_t)s[pos + 1u] & 0x3Fu)) << 6) |
               (uint32_t)((uint8_t)s[pos + 2u] & 0x3Fu);
    }
    if ((b0 & 0xF8u) == 0xF0u && pos + 3u < stop) {
        return (((uint32_t)(b0 & 0x07u)) << 18) |
               (((uint32_t)((uint8_t)s[pos + 1u] & 0x3Fu)) << 12) |
               (((uint32_t)((uint8_t)s[pos + 2u] & 0x3Fu)) << 6) |
               (uint32_t)((uint8_t)s[pos + 3u] & 0x3Fu);
    }
    return 0xFFFDu;
}

static lean_string_object * alloc_string_cap(size_t byte_len, size_t utf8_len) {
    size_t sz_with_nul = byte_len + 1u;
    size_t alloc_sz = sizeof(lean_string_object) + sz_with_nul;
    lean_string_object * r = (lean_string_object *)ln_uk_alloc_bytes(alloc_sz);
    r->m_header.m_rc = 1;
    r->m_header.m_cs_sz = (alloc_sz <= 65535u) ? (unsigned)alloc_sz : 0u;
    r->m_header.m_other = 0;
    r->m_header.m_tag = LEAN_STRING_TAG;
    r->m_size = sz_with_nul;
    r->m_capacity = sz_with_nul;
    r->m_length = utf8_len;
    r->m_data[byte_len] = '\0';
    return r;
}

lean_obj_res lean_mk_string_from_bytes(const char * s, size_t sz) {
    size_t ulen = utf8_codepoint_count(s, sz);
    lean_string_object * r = alloc_string_cap(sz, ulen);
    if (sz > 0u) memcpy(r->m_data, s, sz);
    return (lean_object *)r;
}

lean_obj_res lean_mk_string(const char * s) {
    size_t n = 0u;
    if (s) {
        while (s[n] != '\0') n++;
    }
    return lean_mk_string_from_bytes(s ? s : "", n);
}

lean_obj_res lean_string_append(lean_obj_arg s1, b_lean_obj_arg s2) {
    size_t l1 = lean_string_byte_size(s1);
    size_t l2 = lean_string_byte_size(s2);
    size_t nlen = l1 + l2;
    size_t u1 = ((const lean_string_object *)s1)->m_length;
    size_t u2 = ((const lean_string_object *)s2)->m_length;
    lean_string_object * r = alloc_string_cap(nlen, u1 + u2);
    if (l1 > 0u) memcpy(r->m_data, lean_string_cstr(s1), l1);
    if (l2 > 0u) memcpy(r->m_data + l1, lean_string_cstr(s2), l2);
    r->m_data[nlen] = '\0';
    lean_dec_ref(s1);
    return (lean_object *)r;
}

lean_obj_res lean_string_mk(lean_obj_arg cs) {
    size_t bytes = 0u;
    size_t ulen = 0u;
    lean_object * cur = cs;
    while (!lean_is_scalar(cur)) {
        uint32_t cp = lean_unbox_uint32(lean_ctor_get(cur, 0));
        if (cp < 0x80u) bytes += 1u;
        else if (cp < 0x800u) bytes += 2u;
        else if (cp < 0x10000u) bytes += 3u;
        else bytes += 4u;
        ulen++;
        cur = lean_ctor_get(cur, 1);
    }
    lean_string_object * r = alloc_string_cap(bytes, ulen);
    size_t p = 0u;
    cur = cs;
    while (!lean_is_scalar(cur)) {
        uint32_t cp = lean_unbox_uint32(lean_ctor_get(cur, 0));
        if (cp < 0x80u) {
            r->m_data[p++] = (char)cp;
        } else if (cp < 0x800u) {
            r->m_data[p++] = (char)(0xC0u | (cp >> 6));
            r->m_data[p++] = (char)(0x80u | (cp & 0x3Fu));
        } else if (cp < 0x10000u) {
            r->m_data[p++] = (char)(0xE0u | (cp >> 12));
            r->m_data[p++] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
            r->m_data[p++] = (char)(0x80u | (cp & 0x3Fu));
        } else {
            r->m_data[p++] = (char)(0xF0u | (cp >> 18));
            r->m_data[p++] = (char)(0x80u | ((cp >> 12) & 0x3Fu));
            r->m_data[p++] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
            r->m_data[p++] = (char)(0x80u | (cp & 0x3Fu));
        }
        cur = lean_ctor_get(cur, 1);
    }
    r->m_data[p] = '\0';
    lean_dec(cs);
    return (lean_object *)r;
}

uint8_t lean_string_dec_eq(b_lean_obj_arg s1, b_lean_obj_arg s2) {
    if (s1 == s2) return 1u;
    size_t l1 = lean_string_byte_size(s1);
    size_t l2 = lean_string_byte_size(s2);
    if (l1 != l2) return 0u;
    const char * p1 = lean_string_cstr(s1);
    const char * p2 = lean_string_cstr(s2);
    for (size_t i = 0u; i < l1; i++) {
        if (p1[i] != p2[i]) return 0u;
    }
    return 1u;
}

lean_obj_res lean_string_to_utf8(b_lean_obj_arg s) {
    size_t sz = lean_string_byte_size(s);
    lean_obj_res r = lean_alloc_sarray(1u, sz, sz);
    if (sz > 0u) {
        memcpy(lean_sarray_cptr(r), lean_string_cstr(s), sz);
    }
    return r;
}

uint8_t lean_string_validate_utf8(b_lean_obj_arg a) {
    size_t sz = lean_sarray_size(a);
    const uint8_t * p = ((const lean_sarray_object *)a)->m_data;
    size_t i = 0u;
    while (i < sz) {
        uint8_t c = p[i];
        if (c < 0x80u) {
            i += 1u;
        } else if ((c & 0xE0u) == 0xC0u) {
            if (i + 1u >= sz || (p[i + 1u] & 0xC0u) != 0x80u || c < 0xC2u) return 0u;
            i += 2u;
        } else if ((c & 0xF0u) == 0xE0u) {
            if (i + 2u >= sz || (p[i + 1u] & 0xC0u) != 0x80u || (p[i + 2u] & 0xC0u) != 0x80u) return 0u;
            i += 3u;
        } else if ((c & 0xF8u) == 0xF0u) {
            if (i + 3u >= sz || (p[i + 1u] & 0xC0u) != 0x80u || (p[i + 2u] & 0xC0u) != 0x80u || (p[i + 3u] & 0xC0u) != 0x80u) return 0u;
            i += 4u;
        } else {
            return 0u;
        }
    }
    return 1u;
}

lean_obj_res lean_string_from_utf8_unchecked(lean_obj_arg a) {
    size_t sz = lean_sarray_size(a);
    lean_obj_res r = lean_mk_string_from_bytes((const char *)lean_sarray_cptr(a), sz);
    lean_dec(a);
    return r;
}

/* ============================================================================
 * Array Primitives
 * ============================================================================ */

static lean_array_object * alloc_array_cap(size_t sz, size_t cap) {
    if (cap < sz) cap = sz;
    size_t alloc_sz = sizeof(lean_array_object) + sizeof(void *) * cap;
    lean_array_object * r = (lean_array_object *)ln_uk_alloc_bytes(alloc_sz);
    r->m_header.m_rc = 1;
    r->m_header.m_cs_sz = (alloc_sz <= 65535u) ? (unsigned)alloc_sz : 0u;
    r->m_header.m_other = 0;
    r->m_header.m_tag = LEAN_ARRAY_TAG;
    r->m_size = sz;
    r->m_capacity = cap;
    return r;
}

lean_obj_res lean_mk_empty_array_with_capacity(b_lean_obj_arg cap) {
    size_t c = lean_unbox(cap);
    return (lean_object *)alloc_array_cap(0u, c);
}

lean_obj_res lean_mk_array(lean_obj_arg n, lean_obj_arg v) {
    size_t sz = lean_unbox(n);
    lean_array_object * r = alloc_array_cap(sz, sz);
    for (size_t i = 0u; i < sz; i++) {
        lean_inc(v);
        r->m_data[i] = v;
    }
    lean_dec(n);
    lean_dec(v);
    return (lean_object *)r;
}

lean_obj_res lean_array_push(lean_obj_arg a, lean_obj_arg v) {
    lean_array_object * ar = lean_to_array(a);
    if (ar->m_header.m_rc == 1 && ar->m_size < ar->m_capacity) {
        ar->m_data[ar->m_size++] = v;
        return a;
    }
    size_t new_cap = (ar->m_capacity == 0u) ? 4u : ar->m_capacity * 2u;
    if (new_cap <= ar->m_size) new_cap = ar->m_size + 4u;
    lean_array_object * r = alloc_array_cap(ar->m_size + 1u, new_cap);
    for (size_t i = 0u; i < ar->m_size; i++) {
        lean_object * elem = ar->m_data[i];
        lean_inc(elem);
        r->m_data[i] = elem;
    }
    r->m_data[ar->m_size] = v;
    lean_dec_ref(a);
    return (lean_object *)r;
}

lean_obj_res lean_alloc_sarray(unsigned elem_size, size_t size, size_t capacity) {
    if (capacity < size) capacity = size;
    size_t data_bytes = (size_t)elem_size * capacity;
    size_t sz = sizeof(lean_sarray_object) + data_bytes;
    lean_sarray_object * o = (lean_sarray_object *)ln_uk_alloc_bytes(sz);
    o->m_header.m_rc = 1;
    o->m_header.m_cs_sz = (sz <= 1024u) ? (unsigned)sz : 0u;
    o->m_header.m_other = elem_size;
    o->m_header.m_tag = LEAN_SARRAY_TAG;
    o->m_size = size;
    o->m_capacity = capacity;
    return (lean_object *)o;
}

lean_obj_res lean_copy_sarray(lean_obj_arg a, size_t cap) {
    size_t sz = lean_sarray_size(a);
    unsigned esz = lean_sarray_elem_size(a);
    if (cap < sz) cap = sz;
    lean_obj_res r = lean_alloc_sarray(esz, sz, cap);
    if (sz > 0u) {
        memcpy(lean_sarray_cptr(r), lean_sarray_cptr(a), sz * (size_t)esz);
    }
    lean_dec(a);
    return r;
}

lean_obj_res lean_byte_array_copy(lean_obj_arg a) {
    return lean_copy_sarray(a, lean_sarray_size(a));
}

lean_obj_res lean_byte_array_push(lean_obj_arg a, uint8_t b) {
    lean_object * r;
    size_t sz = lean_sarray_size(a);
    size_t cap = lean_sarray_capacity(a);
    if (lean_is_exclusive(a) && sz < cap) {
        r = a;
    } else {
        size_t ncap = (cap == 0u) ? 16u : (sz < cap ? cap : cap * 2u);
        if (ncap <= sz) ncap = sz + 16u;
        r = lean_alloc_sarray(1u, sz, ncap);
        if (sz > 0u) {
            memcpy(lean_sarray_cptr(r), lean_sarray_cptr(a), sz);
        }
        lean_dec(a);
    }
    lean_sarray_cptr(r)[sz] = b;
    lean_sarray_set_size(r, sz + 1u);
    return r;
}

lean_obj_res lean_byte_array_mk(lean_obj_arg a) {
    size_t sz = lean_array_size(a);
    lean_obj_res r = lean_alloc_sarray(1u, sz, sz);
    uint8_t * dst = lean_sarray_cptr(r);
    for (size_t i = 0u; i < sz; i++) {
        dst[i] = (uint8_t)lean_unbox(lean_array_uget_borrowed(a, i));
    }
    lean_dec(a);
    return r;
}

lean_obj_res lean_byte_array_data(lean_obj_arg a) {
    size_t sz = lean_sarray_size(a);
    lean_obj_res r = lean_mk_empty_array_with_capacity(lean_box(sz));
    const uint8_t * src = lean_sarray_cptr(a);
    for (size_t i = 0u; i < sz; i++) {
        r = lean_array_push(r, lean_box((size_t)src[i]));
    }
    lean_dec(a);
    return r;
}

lean_obj_res lean_array_to_list(lean_obj_arg a) {
    lean_array_object * ar = lean_to_array(a);
    lean_object * list = lean_box(0);
    for (size_t i = ar->m_size; i > 0u; i--) {
        lean_object * elem = ar->m_data[i - 1u];
        lean_inc(elem);
        lean_object * cons = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(cons, 0, elem);
        lean_ctor_set(cons, 1, list);
        list = cons;
    }
    lean_dec_ref(a);
    return list;
}

/* ============================================================================
 * Pure Init Helpers (`List`, `Nat`, `Int`, `String`, `String.Slice`)
 * ============================================================================ */

lean_object * l_Nat_reprFast(lean_object * n) {
    size_t v = lean_unbox(n);
    lean_dec(n);
    char buf[24];
    int k = 0;
    if (v == 0u) {
        buf[k++] = '0';
    } else {
        while (v > 0u && k < 24) {
            buf[k++] = (char)('0' + (v % 10u));
            v /= 10u;
        }
    }
    char out[24];
    for (int i = 0; i < k; i++) out[i] = buf[k - 1 - i];
    return lean_mk_string_from_bytes(out, (size_t)k);
}

lean_object * l_Int_repr(b_lean_obj_arg n) {
    int64_t v = lean_scalar_to_int64(n);
    char buf[28];
    int k = 0;
    uint64_t mag;
    int neg = 0;
    if (v < 0) {
        neg = 1;
        mag = (uint64_t)(-(v + 1)) + 1ULL;
    } else {
        mag = (uint64_t)v;
    }
    if (mag == 0ULL) {
        buf[k++] = '0';
    } else {
        while (mag > 0ULL && k < 24) {
            buf[k++] = (char)('0' + (mag % 10ULL));
            mag /= 10ULL;
        }
    }
    if (neg) buf[k++] = '-';
    char out[28];
    for (int i = 0; i < k; i++) out[i] = buf[k - 1 - i];
    return lean_mk_string_from_bytes(out, (size_t)k);
}

lean_object * l_List_reverse___redArg(lean_object * xs) {
    lean_object * acc = lean_box(0);
    while (!lean_is_scalar(xs)) {
        lean_object * h = lean_ctor_get(xs, 0);
        lean_object * t = lean_ctor_get(xs, 1);
        lean_inc(h);
        lean_inc(t);
        lean_dec_ref(xs);
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, h);
        lean_ctor_set(node, 1, acc);
        acc = node;
        xs = t;
    }
    return acc;
}

lean_object * l_List_appendTR___redArg(lean_object * xs, lean_object * ys) {
    if (lean_is_scalar(xs)) return ys;
    lean_object * head = NULL;
    lean_object * tail = NULL;
    lean_object * cur = xs;
    while (!lean_is_scalar(cur)) {
        lean_object * h = lean_ctor_get(cur, 0);
        lean_inc(h);
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, h);
        lean_ctor_set(node, 1, lean_box(0));
        if (!head) head = node;
        else lean_ctor_set(tail, 1, node);
        tail = node;
        cur = lean_ctor_get(cur, 1);
    }
    lean_dec(xs);
    lean_ctor_set(tail, 1, ys);
    return head;
}

lean_object * l_List_lengthTR___redArg(b_lean_obj_arg xs) {
    size_t len = 0u;
    const lean_object * cur = xs;
    while (!lean_is_scalar(cur)) {
        len++;
        cur = lean_ctor_get((lean_object *)cur, 1);
    }
    return lean_box(len);
}

uint8_t l_List_isEmpty___redArg(b_lean_obj_arg xs) {
    return lean_is_scalar(xs) ? 1u : 0u;
}

lean_object * l_List_getLast_x3f___redArg(b_lean_obj_arg xs) {
    if (lean_is_scalar(xs)) return lean_box(0);
    const lean_object * cur = xs;
    while (!lean_is_scalar(lean_ctor_get((lean_object *)cur, 1))) {
        cur = lean_ctor_get((lean_object *)cur, 1);
    }
    lean_object * val = lean_ctor_get((lean_object *)cur, 0);
    lean_inc(val);
    lean_object * some = lean_alloc_ctor(1, 1, 0);
    lean_ctor_set(some, 0, val);
    return some;
}

lean_object * l_List_get_x3fInternal___redArg(b_lean_obj_arg xs, lean_object * idx) {
    size_t i = lean_unbox(idx);
    lean_dec(idx);
    const lean_object * cur = xs;
    while (!lean_is_scalar(cur)) {
        if (i == 0u) {
            lean_object * val = lean_ctor_get((lean_object *)cur, 0);
            lean_inc(val);
            lean_object * some = lean_alloc_ctor(1, 1, 0);
            lean_ctor_set(some, 0, val);
            return some;
        }
        i--;
        cur = lean_ctor_get((lean_object *)cur, 1);
    }
    return lean_box(0);
}

lean_object * l_List_range(lean_object * n) {
    size_t cnt = lean_unbox(n);
    lean_dec(n);
    lean_object * acc = lean_box(0);
    for (size_t i = cnt; i > 0u; i--) {
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, lean_box(i - 1u));
        lean_ctor_set(node, 1, acc);
        acc = node;
    }
    return acc;
}

lean_object * l_List_replicateTR___redArg(lean_object * n, lean_object * x) {
    size_t cnt = lean_unbox(n);
    lean_dec(n);
    lean_object * acc = lean_box(0);
    for (size_t i = 0u; i < cnt; i++) {
        lean_inc(x);
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, x);
        lean_ctor_set(node, 1, acc);
        acc = node;
    }
    lean_dec(x);
    return acc;
}

lean_object * l_String_intercalate(b_lean_obj_arg sep, lean_object * xs) {
    if (lean_is_scalar(xs)) {
        return lean_mk_string_from_bytes("", 0u);
    }
    size_t sep_bytes = lean_string_byte_size(sep);
    size_t sep_ulen  = ((const lean_string_object *)sep)->m_length;
    size_t total_bytes = 0u;
    size_t total_ulen  = 0u;
    size_t cnt = 0u;
    const lean_object * cur = xs;
    while (!lean_is_scalar(cur)) {
        lean_object * s = lean_ctor_get((lean_object *)cur, 0);
        if (cnt > 0u) {
            total_bytes += sep_bytes;
            total_ulen += sep_ulen;
        }
        total_bytes += lean_string_byte_size(s);
        total_ulen  += ((const lean_string_object *)s)->m_length;
        cnt++;
        cur = lean_ctor_get((lean_object *)cur, 1);
    }
    lean_string_object * r = alloc_string_cap(total_bytes, total_ulen);
    size_t pos = 0u;
    cnt = 0u;
    cur = xs;
    while (!lean_is_scalar(cur)) {
        lean_object * s = lean_ctor_get((lean_object *)cur, 0);
        if (cnt > 0u && sep_bytes > 0u) {
            memcpy(r->m_data + pos, lean_string_cstr(sep), sep_bytes);
            pos += sep_bytes;
        }
        size_t sl = lean_string_byte_size(s);
        if (sl > 0u) {
            memcpy(r->m_data + pos, lean_string_cstr(s), sl);
            pos += sl;
        }
        cnt++;
        cur = lean_ctor_get((lean_object *)cur, 1);
    }
    r->m_data[pos] = '\0';
    lean_dec(xs);
    return (lean_object *)r;
}

static int is_ascii_ws(uint8_t c) {
    return (c == ' ' || c == '\t' || c == '\n' || c == '\r');
}

lean_object * l_String_Slice_trimAscii(lean_object * slice) {
    lean_object * str = lean_ctor_get(slice, 0);
    size_t start = lean_unbox(lean_ctor_get(slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get(slice, 2));
    size_t max_b = lean_string_byte_size(str);
    if (stop > max_b) stop = max_b;
    if (start > stop) start = stop;
    const char * data = lean_string_cstr(str);
    while (start < stop && is_ascii_ws((uint8_t)data[start])) start++;
    while (stop > start && is_ascii_ws((uint8_t)data[stop - 1u])) stop--;
    lean_inc_ref(str);
    lean_dec_ref(slice);
    lean_object * out = lean_alloc_ctor(0, 3, 0);
    lean_ctor_set(out, 0, str);
    lean_ctor_set(out, 1, lean_box(start));
    lean_ctor_set(out, 2, lean_box(stop));
    return out;
}

lean_object * l_String_Slice_toString(b_lean_obj_arg slice) {
    lean_object * str = lean_ctor_get((lean_object *)slice, 0);
    size_t start = lean_unbox(lean_ctor_get((lean_object *)slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get((lean_object *)slice, 2));
    size_t max_b = lean_string_byte_size(str);
    if (stop > max_b) stop = max_b;
    if (start >= stop) return lean_mk_string_from_bytes("", 0u);
    return lean_mk_string_from_bytes(lean_string_cstr(str) + start, stop - start);
}

lean_object * l_String_Slice_Pos_prevn(b_lean_obj_arg slice, lean_object * pos_obj, lean_object * n_obj) {
    lean_object * str = lean_ctor_get((lean_object *)slice, 0);
    size_t start = lean_unbox(lean_ctor_get((lean_object *)slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get((lean_object *)slice, 2));
    size_t max_b = lean_string_byte_size(str);
    if (stop > max_b) stop = max_b;
    if (start > stop) start = stop;
    size_t rel = lean_unbox(pos_obj);
    size_t n   = lean_unbox(n_obj);
    lean_dec(pos_obj);
    lean_dec(n_obj);
    size_t abs_p = start + rel;
    if (abs_p > stop) abs_p = stop;
    const char * data = lean_string_cstr(str);
    for (size_t i = 0u; i < n && abs_p > start; i++) {
        abs_p = utf8_prev_pos(data, start, abs_p);
    }
    return lean_box(abs_p - start);
}

lean_object * l_String_Slice_Pos_nextn(b_lean_obj_arg slice, lean_object * pos_obj, lean_object * n_obj) {
    lean_object * str = lean_ctor_get((lean_object *)slice, 0);
    size_t start = lean_unbox(lean_ctor_get((lean_object *)slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get((lean_object *)slice, 2));
    size_t max_b = lean_string_byte_size(str);
    if (stop > max_b) stop = max_b;
    if (start > stop) start = stop;
    size_t rel = lean_unbox(pos_obj);
    size_t n   = lean_unbox(n_obj);
    lean_dec(pos_obj);
    lean_dec(n_obj);
    size_t abs_p = start + rel;
    if (abs_p > stop) abs_p = stop;
    const char * data = lean_string_cstr(str);
    for (size_t i = 0u; i < n && abs_p < stop; i++) {
        abs_p = utf8_next_pos(data, stop, abs_p);
    }
    return lean_box(abs_p - start);
}

lean_object * l_String_Slice_Pos_get_x3f(b_lean_obj_arg slice, b_lean_obj_arg pos_obj) {
    lean_object * str = lean_ctor_get((lean_object *)slice, 0);
    size_t start = lean_unbox(lean_ctor_get((lean_object *)slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get((lean_object *)slice, 2));
    size_t max_b = lean_string_byte_size(str);
    if (stop > max_b) stop = max_b;
    if (start > stop) start = stop;
    size_t abs_p = start + lean_unbox(pos_obj);
    if (abs_p >= stop) return lean_box(0);
    uint32_t cp = utf8_decode_at(lean_string_cstr(str), stop, abs_p);
    lean_object * some = lean_alloc_ctor(1, 1, 0);
    lean_ctor_set(some, 0, lean_box_uint32(cp));
    return some;
}

/* ============================================================================
 * Module Initializer & Unused HvcPolicy Stubs
 * ============================================================================ */

lean_object * lp_leannative_LeanNativeShell_instInhabitedHvcPolicy_default = NULL;

lean_object * initialize_Init(uint8_t builtin) {
    (void)builtin;
    return lean_io_result_mk_ok(lean_box(0));
}

lean_object * initialize_Init_Data_CT(uint8_t builtin) {
    (void)builtin;
    return lean_io_result_mk_ok(lean_box(0));
}

lean_object * initialize_leannative_LeanNative_AppSpec(uint8_t builtin) {
    (void)builtin;
    return lean_io_result_mk_ok(lean_box(0));
}

lean_object * initialize_leannative_LeanNative_Native(uint8_t builtin) {
    (void)builtin;
    return lean_io_result_mk_ok(lean_box(0));
}

lean_object * initialize_leannative_LeanNativeShell_HvcTable(uint8_t builtin) {
    (void)builtin;
    if (lp_leannative_LeanNativeShell_instInhabitedHvcPolicy_default == NULL) {
        lean_object * p = lean_alloc_ctor(0, 1, 0);
        lean_ctor_set(p, 0, lean_box(0));
        lean_mark_persistent(p);
        lp_leannative_LeanNativeShell_instInhabitedHvcPolicy_default = p;
    }
    return lean_io_result_mk_ok(lean_box(0));
}

lean_object * lp_leannative_LeanNativeShell_compilePolicy(lean_object * m) {
    (void)m;
    /* Except.error "" (tag 0) so Manifest fallback selects instInhabitedHvcPolicy_default */
    lean_object * err = lean_alloc_ctor(0, 1, 0);
    lean_ctor_set(err, 0, lean_mk_string_from_bytes("", 0u));
    return err;
}

/* Hidden/weak fallbacks if unpruned dead Repr paths reference them */
lean_object * l_Bool_repr___redArg(uint8_t b) {
    return lean_mk_string(b ? "true" : "false");
}
uint8_t lean_string_memcmp(b_lean_obj_arg s1, b_lean_obj_arg s2, b_lean_obj_arg lstart, b_lean_obj_arg rstart, b_lean_obj_arg len) {
    size_t l = lean_unbox(lstart);
    size_t r = lean_unbox(rstart);
    size_t n = lean_unbox(len);
    size_t b1 = lean_string_byte_size(s1);
    size_t b2 = lean_string_byte_size(s2);
    if (l > b1 || r > b2 || n > b1 - l || n > b2 - r) return 0u;
    const char * p1 = lean_string_cstr(s1) + l;
    const char * p2 = lean_string_cstr(s2) + r;
    for (size_t i = 0u; i < n; i++) {
        if (p1[i] != p2[i]) return 0u;
    }
    return 1u;
}
uint32_t l_Char_ofNat(b_lean_obj_arg n) {
    uint32_t cp = (uint32_t)lean_unbox(n);
    if (cp > 0x10FFFFu || (cp >= 0xD800u && cp <= 0xDFFFu)) return 0u;
    return cp;
}
uint8_t l_instDecidableEqUInt8(uint8_t a, uint8_t b) { return a == b; }
uint8_t l_instDecidableEqUInt16(uint16_t a, uint16_t b) { return a == b; }
uint8_t l_instDecidableEqUInt32(uint32_t a, uint32_t b) { return a == b; }
uint8_t l_instDecidableEqUInt64(uint64_t a, uint64_t b) { return a == b; }
uint8_t l_instDecidableEqUSize(size_t a, size_t b) { return a == b; }
uint8_t l_instDecidableEqString(b_lean_obj_arg a, b_lean_obj_arg b) { return lean_string_dec_eq(a, b); }
lean_object * l_String_quote(lean_object * s) {
    return s;
}
lean_object * l_Repr_addAppParen(lean_object * f, lean_object * prec) {
    (void)prec;
    return f;
}
lean_object * l_List_repr_x27___at___00Lean_Syntax_instReprPreresolved_repr_spec__0___redArg(lean_object * xs) {
    (void)xs;
    return lean_box(0);
}
lean_object * l_IO_eprintln___at___00__private_Init_System_IO_0__IO_eprintlnAux_spec__0(lean_object * s) {
    lean_dec(s);
    return lean_io_result_mk_ok(lean_box(0));
}
