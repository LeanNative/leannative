"""Tests for LeanNativeObjC.DarwinRt task runtime (dedicated threads, cancellation, waitAny).

Compiles the pure-Lean DarwinRt modules with `lean-silicon` to native ARM64 Mach-O objects,
verifies zero duplicate exported symbols across `mini_rt.o` and all five DarwinRt modules,
links a small C harness directly against `mini_rt.o` + `darwin_rt_Core.o` + `darwin_rt_Sync.o`
(no `libleanrt.a`, no `libgmp.a`, no `libuv.a`, no `libc++`), and executes it.
"""

import os
import platform
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

FW_LEAN = Path(__file__).resolve().parents[2] / "lean"
DARWIN_DIR = FW_LEAN / "LeanNativeObjC" / "DarwinRt"

MT_OVERRIDES = [
    "lean_dec_ref_cold",
    "lean_initialize_runtime_module",
    "lean_internal_panic_out_of_memory",
    "lean_internal_panic_overflow",
    "lean_internal_panic_unreachable",
    "lean_mark_persistent",
    "lean_st_ref_get",
    "lean_st_ref_put",
    "lean_st_ref_swap",
    "lean_st_ref_take",
    "lean_thunk_get_core",
]

DARWIN_RT_MODS = ["Core", "Sync", "PosixIO", "StringsAndBig", "Extras", "UvNet"]


def _silicon_repo_toolchain(silicon: Path):
    for parent in silicon.parents:
        tc_file = parent / "lean-toolchain"
        if tc_file.is_file():
            return tc_file.read_text().strip()
    return None


def find_lean_silicon():
    ls = os.environ.get("LEAN_SILICON", "").strip()
    if ls and os.path.isfile(ls) and os.access(ls, os.X_OK):
        return Path(ls).resolve()
    want_tc = (FW_LEAN / "lean-toolchain").read_text().strip() if (FW_LEAN / "lean-toolchain").is_file() else None
    for rel in (
        ".gemini/antigravity/scratch/sw8-lean-silicon/.lake/build/bin/lean-silicon",
        ".gemini/antigravity/scratch/lean-silicon/.lake/build/bin/lean-silicon",
    ):
        cand = Path.home() / rel
        if cand.is_file() and os.access(cand, os.X_OK):
            cand_tc = _silicon_repo_toolchain(cand)
            if want_tc is None or cand_tc == want_tc:
                return cand
    return None


def find_matching_toolchain(silicon: Path):
    tc = os.environ.get("LEAN_SILICON_TOOLCHAIN", "").strip()
    if tc and Path(tc).is_dir():
        return Path(tc).resolve()
    raw = _silicon_repo_toolchain(silicon)
    if not raw and (FW_LEAN / "lean-toolchain").is_file():
        raw = (FW_LEAN / "lean-toolchain").read_text().strip()
    if raw:
        names = [raw.replace("/", "--").replace(":", "---"), raw.split(":")[-1]]
        for name in names:
            cand = Path.home() / ".elan/toolchains" / name
            if cand.is_dir():
                return cand.resolve()
    return None


HARNESS_C = r'''
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

typedef uint64_t lean_obj_t;

/* Exported by mini_rt.o + DarwinRt.{Core,Sync}.o */
extern void lean_init_task_manager(void);
extern lean_obj_t lean_alloc_object(size_t sz);
extern void lean_dec_ref_cold(lean_obj_t o);
extern void lean_mark_mt(lean_obj_t o);
extern lean_obj_t lean_task_pure(lean_obj_t a);
extern lean_obj_t lean_task_spawn_core(lean_obj_t c, uint32_t prio, uint8_t keep_alive);
extern lean_obj_t lean_task_map_core(lean_obj_t f, lean_obj_t t, uint32_t prio, uint8_t sync, uint8_t keep_alive);
extern lean_obj_t lean_task_bind_core(lean_obj_t x, lean_obj_t f, uint32_t prio, uint8_t sync, uint8_t keep_alive);
extern lean_obj_t lean_task_get(lean_obj_t t);
extern lean_obj_t lean_io_as_task(lean_obj_t act, lean_obj_t prio);
extern lean_obj_t lean_io_map_task(lean_obj_t f, lean_obj_t t, lean_obj_t prio, uint8_t sync);
extern lean_obj_t lean_io_bind_task(lean_obj_t t, lean_obj_t f, lean_obj_t prio, uint8_t sync);
extern lean_obj_t lean_io_wait(lean_obj_t t);
extern lean_obj_t lean_io_wait_any(lean_obj_t tasks);
extern lean_obj_t lean_io_wait_any_core(lean_obj_t tasks);
extern void lean_io_cancel(lean_obj_t t);
extern void lean_io_cancel_core(lean_obj_t t);
extern uint8_t lean_io_check_canceled(void);
extern uint8_t lean_io_check_canceled_core(void);
extern uint8_t lean_io_get_task_state(lean_obj_t t);
extern uint8_t lean_io_get_task_state_core(lean_obj_t t);
extern lean_obj_t lean_io_promise_new(void);
extern void lean_io_promise_resolve(lean_obj_t val, lean_obj_t p);
extern lean_obj_t lean_io_promise_result_opt(lean_obj_t p);

static inline int is_scalar(lean_obj_t o) { return (o & 1) != 0; }
static inline lean_obj_t box_nat(uint64_t n) { return (n << 1) | 1; }
static inline uint64_t unbox_nat(lean_obj_t o) { return o >> 1; }
static inline lean_obj_t lean_box0(void) { return 1; }

static inline void store_u8(lean_obj_t p, size_t off, uint8_t v)   { *(uint8_t *)(p + off) = v; }
static inline void store_u16(lean_obj_t p, size_t off, uint16_t v) { *(uint16_t *)(p + off) = v; }
static inline void store_u32(lean_obj_t p, size_t off, uint32_t v) { *(uint32_t *)(p + off) = v; }
static inline void store_u64(lean_obj_t p, size_t off, uint64_t v) { *(uint64_t *)(p + off) = v; }
static inline uint64_t load_u64(lean_obj_t p, size_t off) { return *(uint64_t *)(p + off); }
static inline uint8_t load_u8(lean_obj_t p, size_t off)   { return *(uint8_t *)(p + off); }

static void lean_inc(lean_obj_t o) {
    if (is_scalar(o) || o == 0) return;
    int32_t *rc = (int32_t *)o;
    int32_t v = __atomic_load_n(rc, __ATOMIC_RELAXED);
    if (v == 0) return;
    if (v > 0) *rc = v + 1;
    else if ((uint32_t)v > 0x90000000U) __atomic_fetch_sub(rc, 1, __ATOMIC_RELAXED);
}

static void lean_dec(lean_obj_t o) {
    if (is_scalar(o) || o == 0) return;
    int32_t *rc = (int32_t *)o;
    int32_t v = __atomic_load_n(rc, __ATOMIC_RELAXED);
    if (v == 1) {
        lean_dec_ref_cold(o);
    } else if (v > 1) {
        *rc = v - 1;
    } else if ((uint32_t)v > 0x90000000U) {
        lean_dec_ref_cold(o);
    }
}

/* External object wrapper for raw C context pointers passed via Lean closures */
static void noop_fin(void *p) { (void)p; }
static lean_obj_t mk_ext_ctx(void *ctx) {
    lean_obj_t cls = (lean_obj_t)malloc(16);
    assert(cls != 0);
    store_u64(cls, 0, (uint64_t)(uintptr_t)&noop_fin);
    store_u64(cls, 8, 0);
    lean_obj_t o = lean_alloc_object(24);
    store_u32(o, 0, 1);
    store_u16(o, 4, 0);
    store_u8(o, 6, 0);
    store_u8(o, 7, 254);
    store_u64(o, 8, cls);
    store_u64(o, 16, (uint64_t)(uintptr_t)ctx);
    return o;
}
static void *get_ext_ctx(lean_obj_t o) { return (void *)(uintptr_t)load_u64(o, 16); }

static lean_obj_t mk_closure_0(void *fn) {
    lean_obj_t o = lean_alloc_object(24);
    store_u32(o, 0, 1);
    store_u16(o, 4, 0);
    store_u8(o, 6, 0);
    store_u8(o, 7, 245);
    store_u64(o, 8, (uint64_t)(uintptr_t)fn);
    store_u16(o, 16, 1);
    store_u16(o, 18, 0);
    return o;
}

/* Make a unary Lean closure with 1 captured fixed object (invoked as fn(cap, arg)). */
static lean_obj_t mk_closure_1(void *fn, lean_obj_t cap) {
    lean_obj_t o = lean_alloc_object(32);
    store_u32(o, 0, 1);
    store_u16(o, 4, 0);
    store_u8(o, 6, 0);
    store_u8(o, 7, 245);
    store_u64(o, 8, (uint64_t)(uintptr_t)fn);
    store_u16(o, 16, 2);
    store_u16(o, 18, 1);
    store_u64(o, 24, cap);
    return o;
}

/* Make a binary BaseIO closure `α → BaseIO β` with 1 captured fixed object (invoked as fn(cap, arg, world)). */
static lean_obj_t mk_io_closure_1(void *fn, lean_obj_t cap) {
    lean_obj_t o = lean_alloc_object(32);
    store_u32(o, 0, 1);
    store_u16(o, 4, 0);
    store_u8(o, 6, 0);
    store_u8(o, 7, 245);
    store_u64(o, 8, (uint64_t)(uintptr_t)fn);
    store_u16(o, 16, 3);
    store_u16(o, 18, 1);
    store_u64(o, 24, cap);
    return o;
}

static lean_obj_t mk_cons(lean_obj_t head, lean_obj_t tail) {
    lean_obj_t o = lean_alloc_object(24);
    store_u32(o, 0, 1);
    store_u16(o, 4, 0);
    store_u8(o, 6, 2);
    store_u8(o, 7, 1); /* List.cons */
    store_u64(o, 8, head);
    store_u64(o, 16, tail);
    return o;
}

static uint64_t unwrap_some(lean_obj_t opt) {
    assert(!is_scalar(opt));
    assert(load_u8(opt, 7) == 1);
    return unbox_nat(load_u64(opt, 8));
}

static void sleep_ms(long ms) {
    struct timespec ts = { ms / 1000, (ms % 1000) * 1000000L };
    nanosleep(&ts, NULL);
}

/* Simple latch/gate helper */
typedef struct {
    pthread_mutex_t mu;
    pthread_cond_t cv;
    int flag;
} Gate;

static void gate_init(Gate *g) {
    pthread_mutex_init(&g->mu, NULL);
    pthread_cond_init(&g->cv, NULL);
    g->flag = 0;
}
static void gate_destroy(Gate *g) {
    pthread_cond_destroy(&g->cv);
    pthread_mutex_destroy(&g->mu);
}
static void gate_open(Gate *g) {
    pthread_mutex_lock(&g->mu);
    g->flag = 1;
    pthread_cond_broadcast(&g->cv);
    pthread_mutex_unlock(&g->mu);
}
static void gate_wait(Gate *g) {
    pthread_mutex_lock(&g->mu);
    while (!g->flag) pthread_cond_wait(&g->cv, &g->mu);
    pthread_mutex_unlock(&g->mu);
}

/* --- Test 1: Dedicated thread stack size & distinct thread --- */
typedef struct {
    pthread_t tid;
    size_t stack_sz;
    Gate *started;
    Gate *release;
} ThreadInfo;

static lean_obj_t fn_record_thread(lean_obj_t ctx_obj, lean_obj_t unused) {
    (void)unused;
    ThreadInfo *ti = (ThreadInfo *)get_ext_ctx(ctx_obj);
    ti->tid = pthread_self();
    ti->stack_sz = pthread_get_stacksize_np(pthread_self());
    if (ti->started) gate_open(ti->started);
    if (ti->release) gate_wait(ti->release);
    return box_nat(ti->stack_sz);
}

static lean_obj_t mk_mpz_stub(void) {
    lean_obj_t o = lean_alloc_object(24);
    store_u32(o, 0, 1);
    store_u16(o, 4, 0);
    store_u8(o, 6, 0);
    store_u8(o, 7, 250); /* tagMPZ: non-scalar big Nat */
    store_u64(o, 8, 0);
    store_u64(o, 16, 0);
    return o;
}

static void test_dedicated_thread_identity_and_stack(void) {
    pthread_t main_tid = pthread_self();
    Gate g_rel, s9, s10, sbig, smpz;
    gate_init(&g_rel); gate_init(&s9); gate_init(&s10); gate_init(&sbig); gate_init(&smpz);

    ThreadInfo pool_info = {0};
    ThreadInfo ded9_info = {0, 0, &s9, &g_rel};
    ThreadInfo ded10_info = {0, 0, &s10, &g_rel};
    ThreadInfo big_info = {0, 0, &sbig, &g_rel};
    ThreadInfo mpz_info = {0, 0, &smpz, &g_rel};

    lean_obj_t t_pool = lean_task_spawn_core(mk_closure_1((void *)&fn_record_thread, mk_ext_ctx(&pool_info)), 0, 0);
    lean_obj_t t_d9   = lean_task_spawn_core(mk_closure_1((void *)&fn_record_thread, mk_ext_ctx(&ded9_info)), 9, 0);
    lean_obj_t t_d10  = lean_task_spawn_core(mk_closure_1((void *)&fn_record_thread, mk_ext_ctx(&ded10_info)), 10, 0);
    /* 1ULL << 32 tests decodePrio doesn't truncate to UInt32(0) */
    lean_obj_t t_big  = lean_io_as_task(mk_closure_1((void *)&fn_record_thread, mk_ext_ctx(&big_info)), box_nat(1ULL << 32));
    /* non-scalar big Nat (MPZ) tests decodePrio treats non-scalar prio as dedicated and decs it */
    lean_obj_t t_mpz  = lean_io_as_task(mk_closure_1((void *)&fn_record_thread, mk_ext_ctx(&mpz_info)), mk_mpz_stub());

    /* Wait until all 4 dedicated threads are alive simultaneously so pthread_t cannot be reused */
    gate_wait(&s9); gate_wait(&s10); gate_wait(&sbig); gate_wait(&smpz);
    gate_open(&g_rel);

    lean_obj_t w_pool = lean_io_wait(t_pool);
    lean_obj_t w_d9   = lean_io_wait(t_d9);
    lean_obj_t w_d10  = lean_io_wait(t_d10);
    lean_obj_t w_big  = lean_io_wait(t_big);
    lean_obj_t w_mpz  = lean_io_wait(t_mpz);
    assert(unbox_nat(w_pool) == pool_info.stack_sz);
    assert(unbox_nat(w_d9)   >= 8388608ULL);
    assert(unbox_nat(w_d10)  >= 8388608ULL);
    assert(unbox_nat(w_big)  >= 8388608ULL);
    assert(unbox_nat(w_mpz)  >= 8388608ULL);

    assert(!pthread_equal(ded9_info.tid, main_tid));
    assert(!pthread_equal(ded10_info.tid, main_tid));
    assert(!pthread_equal(big_info.tid, main_tid));
    assert(!pthread_equal(mpz_info.tid, main_tid));
    assert(!pthread_equal(ded9_info.tid, pool_info.tid));
    assert(!pthread_equal(ded9_info.tid, ded10_info.tid));
    assert(!pthread_equal(ded9_info.tid, big_info.tid));
    assert(!pthread_equal(ded9_info.tid, mpz_info.tid));
    /* Darwin GCD worker threads default to 512 KiB stack (+12 KiB guard), dedicated pthreads get 8 MiB */
    assert(pool_info.stack_sz < 8388608ULL);
    gate_destroy(&g_rel); gate_destroy(&s9); gate_destroy(&s10); gate_destroy(&sbig); gate_destroy(&smpz);
    printf("PASS test_dedicated_thread_identity_and_stack (pool=%zu, ded=%zu)\n",
           pool_info.stack_sz, ded9_info.stack_sz);
}

/* --- Test 2: Dedicated thread bypasses saturated GCD pool --- */
#define POOL_SAT_COUNT 72
typedef struct {
    Gate gate;
    int started;
} SatCtx;

static lean_obj_t fn_pool_blocker(lean_obj_t ctx_obj, lean_obj_t unused) {
    (void)unused;
    SatCtx *sc = (SatCtx *)get_ext_ctx(ctx_obj);
    __atomic_fetch_add(&sc->started, 1, __ATOMIC_SEQ_CST);
    gate_wait(&sc->gate);
    return box_nat(1);
}

static lean_obj_t fn_ded_releaser(lean_obj_t ctx_obj, lean_obj_t unused) {
    (void)unused;
    SatCtx *sc = (SatCtx *)get_ext_ctx(ctx_obj);
    assert(pthread_get_stacksize_np(pthread_self()) >= 8388608ULL);
    gate_open(&sc->gate);
    return box_nat(99);
}

static void test_dedicated_bypasses_saturated_pool(void) {
    SatCtx sc;
    gate_init(&sc.gate);
    sc.started = 0;

    lean_obj_t tasks[POOL_SAT_COUNT];
    for (int i = 0; i < POOL_SAT_COUNT; i++) {
        tasks[i] = lean_task_spawn_core(
            mk_closure_1((void *)&fn_pool_blocker, mk_ext_ctx(&sc)), 0, 0);
    }
    /* Let GCD spawn and saturate its global queue workers waiting on sc.gate */
    for (int i = 0; i < 20 && __atomic_load_n(&sc.started, __ATOMIC_SEQ_CST) < 60; i++) {
        sleep_ms(10);
    }
    assert(__atomic_load_n(&sc.started, __ATOMIC_SEQ_CST) > 0);

    /* Dedicated task must run immediately and unblock all 72 pool tasks */
    lean_obj_t rel = lean_task_spawn_core(
        mk_closure_1((void *)&fn_ded_releaser, mk_ext_ctx(&sc)), 9, 0);
    assert(unbox_nat(lean_io_wait(rel)) == 99);

    uint64_t sum = 0;
    for (int i = 0; i < POOL_SAT_COUNT; i++) {
        sum += unbox_nat(lean_io_wait(tasks[i]));
    }
    assert(sum == POOL_SAT_COUNT);
    gate_destroy(&sc.gate);
    printf("PASS test_dedicated_bypasses_saturated_pool (started_before_rel=%d)\n", sc.started);
}

/* --- Test 3: IO.cancel & IO.checkCanceled --- */
typedef struct {
    Gate started;
    Gate release;
    uint8_t c1;
    uint8_t c2;
} CancelCtx;

static lean_obj_t fn_check_cancel(lean_obj_t ctx_obj, lean_obj_t unused) {
    (void)unused;
    CancelCtx *cc = (CancelCtx *)get_ext_ctx(ctx_obj);
    gate_open(&cc->started);
    gate_wait(&cc->release);
    cc->c1 = lean_io_check_canceled();
    cc->c2 = lean_io_check_canceled_core();
    return box_nat(((uint64_t)cc->c1 << 1) | cc->c2);
}

static void test_cancel_and_check_canceled(void) {
    /* Main thread is not canceled; canceling null/pure is safe no-op */
    assert(lean_io_check_canceled() == 0);
    assert(lean_io_check_canceled_core() == 0);
    lean_io_cancel(0);
    lean_obj_t pure_t = lean_task_pure(box_nat(7));
    lean_io_cancel(pure_t);
    assert(lean_io_get_task_state(pure_t) == 2);
    lean_dec(pure_t);

    /* Pool task canceled while running */
    CancelCtx c_pool;
    gate_init(&c_pool.started); gate_init(&c_pool.release);
    c_pool.c1 = c_pool.c2 = 9;
    lean_obj_t t1 = lean_task_spawn_core(mk_closure_1((void *)&fn_check_cancel, mk_ext_ctx(&c_pool)), 0, 0);
    gate_wait(&c_pool.started);
    assert(lean_io_get_task_state(t1) == 1); /* RUNNING */
    lean_io_cancel(t1);
    gate_open(&c_pool.release);
    assert(unbox_nat(lean_task_get(t1)) == 3); /* c1=1, c2=1 */
    assert(c_pool.c1 == 1 && c_pool.c2 == 1);
    assert(lean_io_get_task_state(t1) == 2); /* FINISHED */
    lean_dec(t1);
    gate_destroy(&c_pool.started); gate_destroy(&c_pool.release);

    /* Uncanceled pool task sees 0 (per-task, not global, cleanly restored) */
    CancelCtx c_ok;
    gate_init(&c_ok.started); gate_init(&c_ok.release);
    c_ok.c1 = c_ok.c2 = 9;
    lean_obj_t t2 = lean_task_spawn_core(mk_closure_1((void *)&fn_check_cancel, mk_ext_ctx(&c_ok)), 0, 0);
    gate_wait(&c_ok.started);
    gate_open(&c_ok.release);
    assert(unbox_nat(lean_io_wait(t2)) == 0);
    assert(c_ok.c1 == 0 && c_ok.c2 == 0);
    gate_destroy(&c_ok.started); gate_destroy(&c_ok.release);

    /* Dedicated task canceled via lean_io_cancel_core */
    CancelCtx c_ded;
    gate_init(&c_ded.started); gate_init(&c_ded.release);
    c_ded.c1 = c_ded.c2 = 9;
    lean_obj_t t3 = lean_task_spawn_core(mk_closure_1((void *)&fn_check_cancel, mk_ext_ctx(&c_ded)), 9, 0);
    gate_wait(&c_ded.started);
    lean_io_cancel_core(t3);
    gate_open(&c_ded.release);
    assert(unbox_nat(lean_io_wait(t3)) == 3);
    gate_destroy(&c_ded.started); gate_destroy(&c_ded.release);

    printf("PASS test_cancel_and_check_canceled\n");
}

/* --- Test 4: Cancellation propagation through map & bind (plus async bind) --- */
typedef struct {
    Gate dep_gate;
    Gate inner_started;
    Gate inner_release;
    uint8_t dep_canceled;
    uint8_t map_canceled;
    uint8_t bind_fn_canceled;
    uint8_t inner_canceled;
    size_t bind_stack_sz;
} PropCtx;

static lean_obj_t fn_dep(lean_obj_t ctx_obj, lean_obj_t unused) {
    (void)unused;
    PropCtx *pc = (PropCtx *)get_ext_ctx(ctx_obj);
    gate_wait(&pc->dep_gate);
    pc->dep_canceled = lean_io_check_canceled();
    return box_nat(10);
}

static lean_obj_t fn_map(lean_obj_t ctx_obj, lean_obj_t val) {
    PropCtx *pc = (PropCtx *)get_ext_ctx(ctx_obj);
    pc->map_canceled = lean_io_check_canceled();
    return box_nat(unbox_nat(val) + 5);
}

static lean_obj_t fn_inner(lean_obj_t ctx_obj, lean_obj_t unused) {
    (void)unused;
    PropCtx *pc = (PropCtx *)get_ext_ctx(ctx_obj);
    gate_open(&pc->inner_started);
    gate_wait(&pc->inner_release);
    pc->inner_canceled = lean_io_check_canceled();
    return box_nat(pc->inner_canceled ? 111 : 222);
}

static lean_obj_t fn_io_map(lean_obj_t ctx_obj, lean_obj_t val, lean_obj_t world) {
    assert(world == lean_box0());
    PropCtx *pc = (PropCtx *)get_ext_ctx(ctx_obj);
    pc->map_canceled = lean_io_check_canceled();
    return box_nat(unbox_nat(val) + 7);
}

static lean_obj_t fn_bind(lean_obj_t ctx_obj, lean_obj_t val) {
    (void)val;
    PropCtx *pc = (PropCtx *)get_ext_ctx(ctx_obj);
    pc->bind_stack_sz = pthread_get_stacksize_np(pthread_self());
    pc->bind_fn_canceled = lean_io_check_canceled();
    return lean_task_spawn_core(mk_closure_1((void *)&fn_inner, mk_ext_ctx(pc)), 0, 0);
}

static lean_obj_t fn_io_bind(lean_obj_t ctx_obj, lean_obj_t val, lean_obj_t world) {
    assert(world == lean_box0());
    return fn_bind(ctx_obj, val);
}

static lean_obj_t fn_nested_bind(lean_obj_t ctx_obj, lean_obj_t val) {
    PropCtx *pc = (PropCtx *)get_ext_ctx(ctx_obj);
    lean_obj_t inner_dep = lean_task_pure(val);
    return lean_task_bind_core(inner_dep, mk_closure_1((void *)&fn_bind, mk_ext_ctx(pc)), 0, 0, 0);
}

static lean_obj_t fn_pure_bind(lean_obj_t val) {
    return lean_task_pure(box_nat(unbox_nat(val) * 3));
}

static void test_cancel_propagation_map_and_bind(void) {
    /* bind over Task.pure returning Task.pure works cleanly */
    lean_obj_t bp = lean_task_bind_core(lean_task_pure(box_nat(14)), mk_closure_0((void *)&fn_pure_bind), 0, 0, 0);
    assert(unbox_nat(lean_io_wait(bp)) == 42);

    /* map: canceling mapped sets mapped's flag without canceling upstream dep */
    PropCtx pm = {0};
    gate_init(&pm.dep_gate); gate_init(&pm.inner_started); gate_init(&pm.inner_release);
    lean_obj_t dep = lean_task_spawn_core(mk_closure_1((void *)&fn_dep, mk_ext_ctx(&pm)), 0, 0);
    lean_inc(dep);
    lean_obj_t mapped = lean_task_map_core(mk_closure_1((void *)&fn_map, mk_ext_ctx(&pm)), dep, 0, 0, 0);
    lean_io_cancel(mapped);
    gate_open(&pm.dep_gate);
    assert(unbox_nat(lean_io_wait(mapped)) == 15);
    assert(unbox_nat(lean_io_wait(dep)) == 10);
    assert(pm.dep_canceled == 0);
    assert(pm.map_canceled == 1);
    gate_destroy(&pm.dep_gate); gate_destroy(&pm.inner_started); gate_destroy(&pm.inner_release);

    /* BaseIO.mapTask: 2-arg BaseIO closure (depVal, world) + dedicated prio */
    PropCtx piom = {0};
    gate_init(&piom.dep_gate); gate_init(&piom.inner_started); gate_init(&piom.inner_release);
    lean_obj_t iodep = lean_task_spawn_core(mk_closure_1((void *)&fn_dep, mk_ext_ctx(&piom)), 0, 0);
    lean_obj_t iomapped = lean_io_map_task(mk_io_closure_1((void *)&fn_io_map, mk_ext_ctx(&piom)), iodep, box_nat(9), 0);
    lean_io_cancel(iomapped);
    gate_open(&piom.dep_gate);
    assert(unbox_nat(lean_io_wait(iomapped)) == 17);
    assert(piom.dep_canceled == 0);
    assert(piom.map_canceled == 1);
    gate_destroy(&piom.dep_gate); gate_destroy(&piom.inner_started); gate_destroy(&piom.inner_release);

    /* bind Case 1: async bind, cancel outer WHILE inner is running */
    PropCtx pb1 = {0};
    gate_init(&pb1.dep_gate); gate_init(&pb1.inner_started); gate_init(&pb1.inner_release);
    gate_open(&pb1.dep_gate);
    lean_obj_t bdep1 = lean_task_spawn_core(mk_closure_1((void *)&fn_dep, mk_ext_ctx(&pb1)), 0, 0);
    lean_obj_t outer1 = lean_task_bind_core(bdep1, mk_closure_1((void *)&fn_bind, mk_ext_ctx(&pb1)), 9, 0, 0);
    gate_wait(&pb1.inner_started);
    lean_io_cancel(outer1);
    gate_open(&pb1.inner_release);
    assert(unbox_nat(lean_io_wait(outer1)) == 111);
    assert(pb1.inner_canceled == 1);
    assert(pb1.bind_stack_sz >= 8388608ULL); /* prio=9 honored on bind! */
    gate_destroy(&pb1.dep_gate); gate_destroy(&pb1.inner_started); gate_destroy(&pb1.inner_release);

    /* bind Case 2: BaseIO.bindTask (2-arg closure (depVal, world)), cancel outer BEFORE f returns inner */
    PropCtx pb2 = {0};
    gate_init(&pb2.dep_gate); gate_init(&pb2.inner_started); gate_init(&pb2.inner_release);
    lean_obj_t bdep2 = lean_task_spawn_core(mk_closure_1((void *)&fn_dep, mk_ext_ctx(&pb2)), 0, 0);
    lean_obj_t outer2 = lean_io_bind_task(bdep2, mk_io_closure_1((void *)&fn_io_bind, mk_ext_ctx(&pb2)), box_nat(1ULL << 32), 0);
    lean_io_cancel(outer2);
    gate_open(&pb2.dep_gate);
    gate_wait(&pb2.inner_started);
    gate_open(&pb2.inner_release);
    assert(unbox_nat(lean_io_wait(outer2)) == 111);
    assert(pb2.dep_canceled == 0);
    assert(pb2.bind_fn_canceled == 1);
    assert(pb2.inner_canceled == 1);
    assert(pb2.bind_stack_sz >= 8388608ULL);
    gate_destroy(&pb2.dep_gate); gate_destroy(&pb2.inner_started); gate_destroy(&pb2.inner_release);

    /* bind Case 3: nested bind -> bind cancellation while innermost is running */
    PropCtx pb3 = {0};
    gate_init(&pb3.dep_gate); gate_init(&pb3.inner_started); gate_init(&pb3.inner_release);
    gate_open(&pb3.dep_gate);
    lean_obj_t bdep3 = lean_task_spawn_core(mk_closure_1((void *)&fn_dep, mk_ext_ctx(&pb3)), 0, 0);
    lean_obj_t outer3 = lean_task_bind_core(bdep3, mk_closure_1((void *)&fn_nested_bind, mk_ext_ctx(&pb3)), 0, 0, 0);
    gate_wait(&pb3.inner_started);
    lean_io_cancel(outer3);
    gate_open(&pb3.inner_release);
    assert(unbox_nat(lean_io_wait(outer3)) == 111);
    assert(pb3.inner_canceled == 1);
    gate_destroy(&pb3.dep_gate); gate_destroy(&pb3.inner_started); gate_destroy(&pb3.inner_release);

    printf("PASS test_cancel_propagation_map_and_bind\n");
}

/* --- Test 5 & 6: lean_io_wait_any --- */
static lean_obj_t fn_ret_42(lean_obj_t unused) {
    (void)unused;
    sleep_ms(15);
    return box_nat(42);
}

typedef struct {
    lean_obj_t promise;
    uint64_t val;
    long delay_ms;
} ResolveArg;

static void *resolve_after(void *arg) {
    ResolveArg *ra = (ResolveArg *)arg;
    sleep_ms(ra->delay_ms);
    lean_io_promise_resolve(box_nat(ra->val), ra->promise);
    return NULL;
}

static void *drop_promise_after(void *arg) {
    ResolveArg *ra = (ResolveArg *)arg;
    sleep_ms(ra->delay_ms);
    lean_dec(ra->promise);
    return NULL;
}

static void test_wait_any_returns_later_task(void) {
    /* Head and middle are unresolved promises that CANNOT finish until after waitAny returns! */
    lean_obj_t p_head = lean_io_promise_new();
    lean_obj_t p_mid  = lean_io_promise_new();
    lean_obj_t t_head = lean_io_promise_result_opt(p_head);
    lean_obj_t t_mid  = lean_io_promise_result_opt(p_mid);
    lean_obj_t t_tail = lean_task_spawn_core(mk_closure_0((void *)&fn_ret_42), 0, 0);

    assert(lean_io_get_task_state(t_head) == 0); /* WAITING */

    lean_obj_t list = mk_cons(t_head, mk_cons(t_mid, mk_cons(t_tail, lean_box0())));
    lean_obj_t winner = lean_io_wait_any(list);
    assert(unbox_nat(winner) == 42);

    /* Now resolve head and drop mid unresolved; verify both complete cleanly (no UAF/stale waiter) */
    lean_io_promise_resolve(box_nat(100), p_head);
    lean_dec(p_head);
    lean_dec(p_mid);
    assert(unwrap_some(lean_task_get(t_head)) == 100);
    assert(lean_task_get(t_mid) == lean_box0());
    lean_dec(list);

    /* Promise resolved asynchronously by another thread (later task in list) */
    lean_obj_t p_slow = lean_io_promise_new();
    lean_obj_t p_fast = lean_io_promise_new();
    lean_obj_t t_slow = lean_io_promise_result_opt(p_slow);
    lean_obj_t t_fast = lean_io_promise_result_opt(p_fast);
    ResolveArg ra = { p_fast, 77, 20 };
    pthread_t th;
    pthread_create(&th, NULL, resolve_after, &ra);
    lean_obj_t plist = mk_cons(t_slow, mk_cons(t_fast, lean_box0()));
    lean_obj_t pw = lean_io_wait_any(plist);
    assert(unwrap_some(pw) == 77);
    pthread_join(th, NULL);
    lean_io_promise_resolve(box_nat(88), p_slow);
    assert(unwrap_some(lean_task_get(t_slow)) == 88);
    lean_dec(p_slow); lean_dec(p_fast); lean_dec(plist);

    /* Pure task in tail position returns immediately */
    lean_obj_t p_blk = lean_io_promise_new();
    lean_obj_t t_blk = lean_io_promise_result_opt(p_blk);
    lean_obj_t t_pure = lean_task_pure(box_nat(99));
    lean_obj_t pure_list = mk_cons(t_blk, mk_cons(t_pure, lean_box0()));
    assert(unbox_nat(lean_io_wait_any(pure_list)) == 99);
    lean_dec(p_blk);
    assert(lean_task_get(t_blk) == lean_box0());
    lean_dec(pure_list);

    /* Duplicate task in list + unresolved promise drop wakes waitAny with Option.none */
    lean_obj_t p_dup = lean_io_promise_new();
    lean_obj_t t_dup = lean_io_promise_result_opt(p_dup);
    lean_inc(t_dup);
    lean_obj_t dup_list = mk_cons(t_dup, mk_cons(t_dup, lean_box0()));
    ResolveArg ra2 = { p_dup, 55, 15 };
    pthread_create(&th, NULL, resolve_after, &ra2);
    assert(unwrap_some(lean_io_wait_any(dup_list)) == 55);
    pthread_join(th, NULL);
    lean_dec(p_dup); lean_dec(dup_list);

    /* Dropping an unresolved promise wakes waitAny with Option.none */
    lean_obj_t p_stay = lean_io_promise_new();
    lean_obj_t p_drop = lean_io_promise_new();
    lean_obj_t t_stay = lean_io_promise_result_opt(p_stay);
    lean_obj_t t_drop = lean_io_promise_result_opt(p_drop);
    lean_obj_t drop_list = mk_cons(t_stay, mk_cons(t_drop, lean_box0()));
    ResolveArg ra_drop = { p_drop, 0, 15 };
    pthread_create(&th, NULL, drop_promise_after, &ra_drop);
    assert(lean_io_wait_any(drop_list) == lean_box0());
    pthread_join(th, NULL);
    lean_dec(p_stay);
    assert(lean_task_get(t_stay) == lean_box0());
    lean_dec(drop_list);

    /* Duplicate pending tasks followed by Task.pure verifies multi-node cleanup on immediate winner */
    lean_obj_t p_dup2 = lean_io_promise_new();
    lean_obj_t t_dup2 = lean_io_promise_result_opt(p_dup2);
    lean_inc(t_dup2);
    lean_obj_t t_p2 = lean_task_pure(box_nat(321));
    lean_obj_t dup_pure_list = mk_cons(t_dup2, mk_cons(t_dup2, mk_cons(t_p2, lean_box0())));
    assert(lean_io_wait_any_core(dup_pure_list) == t_p2);
    assert(unbox_nat(lean_io_wait_any(dup_pure_list)) == 321);
    lean_io_promise_resolve(box_nat(654), p_dup2);
    assert(unwrap_some(lean_task_get(t_dup2)) == 654);
    lean_dec(p_dup2); lean_dec(dup_pure_list);

    /* Empty list and length-1 fast path + get_task_state_core */
    assert(lean_io_wait_any_core(lean_box0()) == 0);
    assert(lean_io_wait_any(lean_box0()) == lean_box0());
    lean_obj_t t_one = lean_task_pure(box_nat(123));
    assert(lean_io_get_task_state_core(t_one) == 2);
    lean_obj_t one_list = mk_cons(t_one, lean_box0());
    assert(lean_io_wait_any_core(one_list) == t_one);
    assert(unbox_nat(lean_io_wait_any(one_list)) == 123);
    lean_dec(one_list);

    printf("PASS test_wait_any_returns_later_task\n");
}

/* --- Test 6b: Second promise resolve drops value outside lock (no self-deadlock) --- */
typedef struct {
    lean_obj_t task;
    int fin_ran;
} ReentrantFinCtx;

static void reentrant_promise_fin(void *p) {
    ReentrantFinCtx *rc = (ReentrantFinCtx *)p;
    /* Re-enters imp->lock; would deadlock if leanDec val ran while holding imp->lock */
    assert(lean_io_get_task_state_core(rc->task) == 2);
    rc->fin_ran = 1;
}

static void test_promise_double_resolve_unlocked_dec(void) {
    lean_obj_t p = lean_io_promise_new();
    lean_obj_t t = lean_io_promise_result_opt(p);
    lean_io_promise_resolve(box_nat(11), p);

    ReentrantFinCtx rc = { t, 0 };
    lean_obj_t cls = (lean_obj_t)malloc(16);
    assert(cls != 0);
    store_u64(cls, 0, (uint64_t)(uintptr_t)&reentrant_promise_fin);
    store_u64(cls, 8, 0);
    lean_obj_t ext = lean_alloc_object(24);
    store_u32(ext, 0, 1);
    store_u16(ext, 4, 0);
    store_u8(ext, 6, 0);
    store_u8(ext, 7, 254);
    store_u64(ext, 8, cls);
    store_u64(ext, 16, (uint64_t)(uintptr_t)&rc);

    lean_io_promise_resolve(ext, p);
    assert(rc.fin_ran == 1);
    assert(unwrap_some(lean_task_get(t)) == 11);
    lean_dec(t);
    lean_dec(p);
    free((void *)(uintptr_t)cls);
    printf("PASS test_promise_double_resolve_unlocked_dec\n");
}

/* --- Test 7: Stress concurrent waitAny across mixed pool & dedicated tasks --- */
static lean_obj_t fn_ret_id(lean_obj_t val_obj, lean_obj_t unused) {
    (void)unused;
    return val_obj;
}

static void test_wait_any_stress(void) {
    for (int i = 0; i < 200; i++) {
        lean_obj_t ts[4];
        ts[0] = lean_task_spawn_core(mk_closure_1((void *)&fn_ret_id, box_nat(1000 + i)), 0, 0);
        ts[1] = lean_task_spawn_core(mk_closure_1((void *)&fn_ret_id, box_nat(2000 + i)), 9, 0);
        ts[2] = lean_task_spawn_core(mk_closure_1((void *)&fn_ret_id, box_nat(3000 + i)), 0, 0);
        ts[3] = lean_task_spawn_core(mk_closure_1((void *)&fn_ret_id, box_nat(4000 + i)), 9, 0);
        lean_obj_t l = mk_cons(ts[0], mk_cons(ts[1], mk_cons(ts[2], mk_cons(ts[3], lean_box0()))));
        uint64_t r = unbox_nat(lean_io_wait_any(l));
        assert(r == (uint64_t)(1000 + i) || r == (uint64_t)(2000 + i) ||
               r == (uint64_t)(3000 + i) || r == (uint64_t)(4000 + i));
        for (int j = 0; j < 4; j++) {
            assert(unbox_nat(lean_task_get(ts[j])) == (uint64_t)((j + 1) * 1000 + i));
        }
        lean_dec(l);
    }
    printf("PASS test_wait_any_stress (200 iterations)\n");
}

int main(void) {
    lean_init_task_manager();
    test_dedicated_thread_identity_and_stack();
    test_dedicated_bypasses_saturated_pool();
    test_cancel_and_check_canceled();
    test_cancel_propagation_map_and_bind();
    test_wait_any_returns_later_task();
    test_promise_double_resolve_unlocked_dec();
    test_wait_any_stress();
    printf("ALL DARWIN RT TASK TESTS PASSED\n");
    return 0;
}
'''


@unittest.skipUnless(platform.system() == "Darwin" and platform.machine() == "arm64", "Darwin ARM64 only")
class DarwinRtTasksTest(unittest.TestCase):
    def test_darwin_rt_tasks(self):
        silicon = find_lean_silicon()
        if silicon is None:
            self.skipTest("lean-silicon not available (set LEAN_SILICON)")
        toolchain = find_matching_toolchain(silicon)
        if toolchain is None:
            self.skipTest("matching Lean toolchain for lean-silicon not found (set LEAN_SILICON_TOOLCHAIN)")

        with tempfile.TemporaryDirectory(prefix="darwin-rt-task-test-") as td:
            tmp = Path(td)
            olean_root = tmp / "oleans"
            (olean_root / "LeanNativeObjC" / "DarwinRt").mkdir(parents=True)
            env = os.environ.copy()
            env["PATH"] = f"{toolchain / 'bin'}:{env.get('PATH', '')}"
            env["LEAN_PATH"] = f"{toolchain / 'lib' / 'lean'}:{olean_root}"

            # Build FFI.olean with the matching toolchain
            subprocess.run(
                [
                    "lean",
                    f"--root={FW_LEAN}",
                    "-o",
                    str(olean_root / "LeanNativeObjC/DarwinRt/FFI.olean"),
                    str(DARWIN_DIR / "FFI.lean"),
                ],
                env=env,
                check=True,
            )

            common = ["--arch", "arm64", "--format", "macho64", "--platform", "macos", "--minos", "17.0", "--quiet"]

            # Emit mini_rt.o
            mini_rt_o = tmp / "mini_rt.o"
            subprocess.run(
                [
                    str(silicon),
                    *common,
                    "emit-mini-rt",
                    "--allocator",
                    "libc",
                    "--exclude",
                    ",".join(MT_OVERRIDES),
                    str(mini_rt_o),
                ],
                env=env,
                check=True,
            )

            # Compile all five DarwinRt modules to native ARM64 Mach-O objects
            objs = [mini_rt_o]
            for mod in DARWIN_RT_MODS:
                opath = tmp / f"darwin_rt_{mod.lower()}.o"
                subprocess.run(
                    [
                        str(silicon),
                        *common,
                        "--no-init",
                        "--no-main",
                        "--no-boxed",
                        "--mod-name",
                        f"LeanNativeObjC.DarwinRt.{mod}",
                        "compile-file",
                        str(DARWIN_DIR / f"{mod}.lean"),
                        str(opath),
                    ],
                    env=env,
                    check=True,
                )
                objs.append(opath)

            # Check zero duplicate global symbols across mini_rt.o and all five DarwinRt objects
            defined = {}
            dups = []
            for opath in objs:
                nm = subprocess.check_output(["xcrun", "nm", "-g", "--defined-only", str(opath)], text=True)
                for line in nm.splitlines():
                    parts = line.split()
                    if len(parts) >= 3 and parts[1] in ("T", "D", "S", "B", "C"):
                        sym = parts[2]
                        if sym in defined:
                            dups.append(f"{sym} ({defined[sym]} vs {opath.name})")
                        else:
                            defined[sym] = opath.name
            self.assertEqual(dups, [], f"duplicate symbols: {dups}")

            # Compile and run the C test harness directly against mini_rt.o + Core.o + Sync.o
            c_path = tmp / "harness.c"
            c_path.write_text(HARNESS_C)
            bin_path = tmp / "harness"
            subprocess.run(
                [
                    "xcrun",
                    "clang",
                    "-arch",
                    "arm64",
                    "-O2",
                    "-Wall",
                    "-Wextra",
                    "-Werror",
                    "-Wl,-dead_strip",
                    str(c_path),
                    str(mini_rt_o),
                    str(tmp / "darwin_rt_core.o"),
                    str(tmp / "darwin_rt_sync.o"),
                    "-o",
                    str(bin_path),
                ],
                check=True,
            )

            res = subprocess.run([str(bin_path)], capture_output=True, text=True, timeout=30)
            self.assertEqual(res.returncode, 0, f"stdout:\n{res.stdout}\nstderr:\n{res.stderr}")
            self.assertIn("ALL DARWIN RT TASK TESTS PASSED", res.stdout)


if __name__ == "__main__":
    unittest.main()
