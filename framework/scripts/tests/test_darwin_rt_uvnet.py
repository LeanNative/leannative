"""Tests for LeanNativeObjC.DarwinRt.UvNet (BSD sockets + GCD timers/kqueue/DNS).

Compiles all six pure-Lean DarwinRt modules (including UvNet) with `lean-silicon` to
native ARM64 Mach-O objects, verifies zero duplicate exported symbols across `mini_rt.o`
and all six DarwinRt modules, links a C test harness directly against
`mini_rt.o + darwin_rt_core.o + darwin_rt_sync.o + darwin_rt_extras.o + darwin_rt_uvnet.o`
(no `libleanrt.a`, no `libgmp.a`, no `libuv.a`, no `libc++`), and executes loopback
IPv4/IPv6 TCP, UDP, GCD timer (incl. instant cancel & stop+next), pton/ntop, and DNS tests.
"""

import os
import platform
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
#include <arpa/inet.h>
#include <assert.h>
#include <errno.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

typedef uint64_t lean_obj_t;

/* Exported by mini_rt.o + DarwinRt.{Core,Sync,UvNet}.o */
extern void lean_init_task_manager(void);
extern lean_obj_t lean_alloc_object(size_t sz);
extern void lean_dec_ref_cold(lean_obj_t o);
extern lean_obj_t lean_mk_string_from_bytes(const char *s, size_t sz);
extern lean_obj_t lean_io_promise_result_opt(lean_obj_t p);
extern lean_obj_t lean_task_get(lean_obj_t t);
extern lean_obj_t lean_io_wait(lean_obj_t t);

extern lean_obj_t lean_uv_pton_v4(lean_obj_t s);
extern lean_obj_t lean_uv_ntop_v4(lean_obj_t ip4);
extern lean_obj_t lean_uv_pton_v6(lean_obj_t s);
extern lean_obj_t lean_uv_ntop_v6(lean_obj_t ip6);
extern lean_obj_t lean_uv_dns_get_info(lean_obj_t host, lean_obj_t svc, uint8_t fam);

extern lean_obj_t lean_uv_timer_mk(uint64_t timeout_ms, uint8_t repeating);
extern lean_obj_t lean_uv_timer_next(lean_obj_t timer);
extern lean_obj_t lean_uv_timer_stop(lean_obj_t timer);
extern lean_obj_t lean_uv_timer_cancel(lean_obj_t timer);
extern lean_obj_t lean_uv_timer_reset(lean_obj_t timer);

extern lean_obj_t lean_uv_tcp_new(void);
extern lean_obj_t lean_uv_tcp_connect(lean_obj_t sock, lean_obj_t addr);
extern lean_obj_t lean_uv_tcp_send(lean_obj_t sock, lean_obj_t data_arr);
extern lean_obj_t lean_uv_tcp_recv(lean_obj_t sock, uint64_t sz);
extern lean_obj_t lean_uv_tcp_cancel_recv(lean_obj_t sock);
extern lean_obj_t lean_uv_tcp_shutdown(lean_obj_t sock);
extern lean_obj_t lean_uv_tcp_nodelay(lean_obj_t sock);
extern lean_obj_t lean_uv_tcp_getsockname(lean_obj_t sock);
extern lean_obj_t lean_uv_tcp_getpeername(lean_obj_t sock);

extern lean_obj_t lean_uv_udp_new(void);
extern lean_obj_t lean_uv_udp_bind(lean_obj_t sock, lean_obj_t addr);
extern lean_obj_t lean_uv_udp_connect(lean_obj_t sock, lean_obj_t addr);
extern lean_obj_t lean_uv_udp_getsockname(lean_obj_t sock);
extern lean_obj_t lean_uv_udp_getpeername(lean_obj_t sock);
extern lean_obj_t lean_uv_udp_send(lean_obj_t sock, lean_obj_t data_arr, lean_obj_t opt_addr);
extern lean_obj_t lean_uv_udp_recv(lean_obj_t sock, uint64_t sz);
extern lean_obj_t lean_uv_udp_cancel_recv(lean_obj_t sock);

static inline int is_scalar(lean_obj_t o) { return (o & 1) != 0; }
static inline lean_obj_t lean_box0(void) { return 1; }

static inline void store_u8(lean_obj_t p, size_t off, uint8_t v)   { *(uint8_t *)(p + off) = v; }
static inline void store_u16(lean_obj_t p, size_t off, uint16_t v) { *(uint16_t *)(p + off) = v; }
static inline void store_u32(lean_obj_t p, size_t off, uint32_t v) { *(uint32_t *)(p + off) = v; }
static inline void store_u64(lean_obj_t p, size_t off, uint64_t v) { *(uint64_t *)(p + off) = v; }
static inline uint8_t  load_u8(lean_obj_t p, size_t off)  { return *(uint8_t *)(p + off); }
static inline uint16_t load_u16(lean_obj_t p, size_t off) { return *(uint16_t *)(p + off); }
static inline uint32_t load_u32(lean_obj_t p, size_t off) { return *(uint32_t *)(p + off); }
static inline uint64_t load_u64(lean_obj_t p, size_t off) { return *(uint64_t *)(p + off); }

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
    if (v == 1) lean_dec_ref_cold(o);
    else if (v > 1) *rc = v - 1;
    else if ((uint32_t)v > 0x90000000U) lean_dec_ref_cold(o);
}

/* Minimal Lean string/array/IO.Error runtime stubs so we link without libleanrt / Init.o */
extern lean_obj_t lean_mk_string_unchecked(const char *s, size_t sz, size_t len);

lean_obj_t lean_mk_string(const char *s) {
    size_t sz = strlen(s);
    return lean_mk_string_unchecked(s, sz, sz);
}

lean_obj_t lean_mk_array(lean_obj_t n_obj, lean_obj_t v) {
    size_t n = (size_t)(n_obj >> 1);
    size_t cap = n > 8 ? n : 8;
    lean_obj_t a = lean_alloc_object(24 + cap * 8);
    store_u32(a, 0, 1);
    store_u16(a, 4, 0);
    store_u8(a, 6, 0);
    store_u8(a, 7, 246); /* tagArray */
    store_u64(a, 8, n);
    store_u64(a, 16, cap);
    for (size_t i = 0; i < n; i++) {
        lean_inc(v);
        store_u64(a, 24 + i * 8, v);
    }
    lean_dec(v);
    return a;
}

lean_obj_t lean_array_push(lean_obj_t arr, lean_obj_t v) {
    size_t sz = (size_t)load_u64(arr, 8);
    size_t cap = (size_t)load_u64(arr, 16);
    if (sz < cap && load_u32(arr, 0) == 1) {
        store_u64(arr, 24 + sz * 8, v);
        store_u64(arr, 8, sz + 1);
        return arr;
    }
    size_t new_cap = cap == 0 ? 8 : cap * 2;
    lean_obj_t a2 = lean_alloc_object(24 + new_cap * 8);
    store_u32(a2, 0, 1);
    store_u16(a2, 4, 0);
    store_u8(a2, 6, 0);
    store_u8(a2, 7, 246);
    store_u64(a2, 8, sz + 1);
    store_u64(a2, 16, new_cap);
    for (size_t i = 0; i < sz; i++) {
        lean_obj_t elem = load_u64(arr, 24 + i * 8);
        lean_inc(elem);
        store_u64(a2, 24 + i * 8, elem);
    }
    store_u64(a2, 24 + sz * 8, v);
    lean_dec(arr);
    return a2;
}

static lean_obj_t mk_err_obj(uint8_t tag, uint32_t code, lean_obj_t msg) {
    lean_obj_t o = lean_alloc_object(24);
    store_u32(o, 0, 1);
    store_u16(o, 4, 0);
    store_u8(o, 6, 1);
    store_u8(o, 7, tag);
    store_u64(o, 8, msg);
    store_u32(o, 16, code);
    return o;
}

lean_obj_t lean_decode_io_error(uint32_t errnum, lean_obj_t opt_fname) {
    (void)opt_fname;
    return mk_err_obj(1, errnum, lean_box0());
}

lean_obj_t lean_mk_io_error_other_error(uint32_t c, lean_obj_t d) {
    return mk_err_obj(2, c, d);
}

lean_obj_t lean_mk_io_error_invalid_argument(uint32_t c, lean_obj_t d) {
    return mk_err_obj(3, c, d);
}

static uint32_t err_code(lean_obj_t err) {
    assert(!is_scalar(err));
    return load_u32(err, 16);
}

static lean_obj_t unwrap_io_ok(lean_obj_t res) {
    assert(!is_scalar(res));
    assert(load_u8(res, 7) == 0);
    lean_obj_t v = load_u64(res, 8);
    lean_inc(v);
    lean_dec(res);
    return v;
}

static uint32_t unwrap_io_err_code(lean_obj_t res) {
    assert(!is_scalar(res));
    assert(load_u8(res, 7) == 1);
    uint32_t c = err_code(load_u64(res, 8));
    lean_dec(res);
    return c;
}

/* Wait on a Promise (consumes `prom`), returning `Option α` (`lean_box0()` if dropped unresolved, `Option.some v` otherwise). */
static lean_obj_t await_promise_opt(lean_obj_t prom) {
    lean_obj_t t = lean_io_promise_result_opt(prom);
    lean_dec(prom);
    return lean_io_wait(t);
}

/* Wait on a Promise that must resolve to `Option.some v` (consumes `prom`), returning `v`. */
static lean_obj_t await_promise_some(lean_obj_t prom) {
    lean_obj_t opt = await_promise_opt(prom);
    assert(!is_scalar(opt) && load_u8(opt, 7) == 1);
    lean_obj_t v = load_u64(opt, 8);
    lean_inc(v);
    lean_dec(opt);
    return v;
}

static lean_obj_t unwrap_except_ok(lean_obj_t ex) {
    assert(!is_scalar(ex));
    assert(load_u8(ex, 7) == 1); /* Except.ok */
    lean_obj_t v = load_u64(ex, 8);
    lean_inc(v);
    lean_dec(ex);
    return v;
}

static uint32_t unwrap_except_err_code(lean_obj_t ex) {
    assert(!is_scalar(ex));
    assert(load_u8(ex, 7) == 0); /* Except.error */
    uint32_t c = err_code(load_u64(ex, 8));
    lean_dec(ex);
    return c;
}

static lean_obj_t mk_byte_array(const void *data, size_t n) {
    lean_obj_t ba = lean_alloc_object(24 + n);
    store_u32(ba, 0, 1);
    store_u16(ba, 4, 0);
    store_u8(ba, 6, 1);
    store_u8(ba, 7, 248); /* ScalarArray */
    store_u64(ba, 8, n);
    store_u64(ba, 16, n);
    if (n > 0) memcpy((void *)(ba + 24), data, n);
    return ba;
}

static lean_obj_t mk_sockaddr_v4(const char *ip_str, uint16_t port) {
    lean_obj_t s = lean_mk_string(ip_str);
    lean_obj_t opt = lean_uv_pton_v4(s);
    lean_dec(s);
    assert(!is_scalar(opt) && load_u8(opt, 7) == 1);
    lean_obj_t ip = load_u64(opt, 8);
    lean_inc(ip);
    lean_dec(opt);

    lean_obj_t inner = lean_alloc_object(24);
    store_u32(inner, 0, 1);
    store_u16(inner, 4, 0);
    store_u8(inner, 6, 1);
    store_u8(inner, 7, 0);
    store_u64(inner, 8, ip);
    store_u16(inner, 16, port);

    lean_obj_t sa = lean_alloc_object(16);
    store_u32(sa, 0, 1);
    store_u16(sa, 4, 0);
    store_u8(sa, 6, 1);
    store_u8(sa, 7, 0); /* v4 */
    store_u64(sa, 8, inner);
    return sa;
}

static lean_obj_t mk_sockaddr_v6(const char *ip_str, uint16_t port) {
    lean_obj_t s = lean_mk_string(ip_str);
    lean_obj_t opt = lean_uv_pton_v6(s);
    lean_dec(s);
    assert(!is_scalar(opt) && load_u8(opt, 7) == 1);
    lean_obj_t ip = load_u64(opt, 8);
    lean_inc(ip);
    lean_dec(opt);

    lean_obj_t inner = lean_alloc_object(24);
    store_u32(inner, 0, 1);
    store_u16(inner, 4, 0);
    store_u8(inner, 6, 1);
    store_u8(inner, 7, 0);
    store_u64(inner, 8, ip);
    store_u16(inner, 16, port);

    lean_obj_t sa = lean_alloc_object(16);
    store_u32(sa, 0, 1);
    store_u16(sa, 4, 0);
    store_u8(sa, 6, 1);
    store_u8(sa, 7, 1); /* v6 */
    store_u64(sa, 8, inner);
    return sa;
}

static uint16_t sockaddr_port(lean_obj_t sa) {
    lean_obj_t inner = load_u64(sa, 8);
    return load_u16(inner, 16);
}

static uint64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)ts.tv_nsec / 1000000ULL;
}

/* --- Test 1: IPv4 / IPv6 pton & ntop --- */
static void test_pton_ntop(void) {
    lean_obj_t s4 = lean_mk_string("127.0.0.1");
    lean_obj_t o4 = lean_uv_pton_v4(s4);
    lean_dec(s4);
    assert(!is_scalar(o4) && load_u8(o4, 7) == 1);
    lean_obj_t ip4 = load_u64(o4, 8);
    lean_obj_t out4 = lean_uv_ntop_v4(ip4);
    assert(strcmp((const char *)(out4 + 32), "127.0.0.1") == 0);
    lean_dec(out4);
    lean_dec(o4);

    /* Embedded NUL rejected */
    lean_obj_t nul4 = lean_mk_string_from_bytes("127.0.0.1\0bad", 13);
    assert(lean_uv_pton_v4(nul4) == lean_box0());
    lean_dec(nul4);

    lean_obj_t bad4 = lean_mk_string("999.0.0.1");
    assert(lean_uv_pton_v4(bad4) == lean_box0());
    lean_dec(bad4);

    /* IPv6 round-trip + zone ID rejected */
    lean_obj_t s6 = lean_mk_string("::1");
    lean_obj_t o6 = lean_uv_pton_v6(s6);
    lean_dec(s6);
    assert(!is_scalar(o6) && load_u8(o6, 7) == 1);
    lean_obj_t ip6 = load_u64(o6, 8);
    lean_obj_t out6 = lean_uv_ntop_v6(ip6);
    assert(strcmp((const char *)(out6 + 32), "::1") == 0);
    lean_dec(out6);
    lean_dec(o6);

    lean_obj_t zone6 = lean_mk_string("fe80::1%lo0");
    assert(lean_uv_pton_v6(zone6) == lean_box0());
    lean_dec(zone6);

    printf("PASS test_pton_ntop\n");
}

/* --- Test 2: Async DNS --- */
static void test_dns(void) {
    lean_obj_t host = lean_mk_string("localhost");
    lean_obj_t svc = lean_mk_string("");
    lean_obj_t prom = unwrap_io_ok(lean_uv_dns_get_info(host, svc, 1)); /* IPv4 */
    lean_obj_t arr = unwrap_except_ok(await_promise_some(prom));
    uint64_t n = load_u64(arr, 8);
    assert(n >= 1);
    lean_obj_t first = load_u64(arr, 24);
    assert(load_u8(first, 7) == 0); /* IPAddr.v4 */
    lean_obj_t ip4_str = lean_uv_ntop_v4(load_u64(first, 8));
    assert(strcmp((const char *)(ip4_str + 32), "127.0.0.1") == 0);
    lean_dec(ip4_str);
    lean_dec(arr);

    /* IPv6 localhost */
    lean_obj_t prom6 = unwrap_io_ok(lean_uv_dns_get_info(host, svc, 2));
    lean_obj_t arr6 = unwrap_except_ok(await_promise_some(prom6));
    assert(load_u64(arr6, 8) >= 1);
    lean_dec(arr6);

    /* Non-ASCII / embedded NUL rejected synchronously with EINVAL */
    lean_obj_t bad_host = lean_mk_string("bad host\n");
    assert(unwrap_io_err_code(lean_uv_dns_get_info(bad_host, svc, 0)) == EINVAL);
    lean_dec(bad_host);
    lean_obj_t nul_host = lean_mk_string_from_bytes("local\0host", 10);
    assert(unwrap_io_err_code(lean_uv_dns_get_info(nul_host, svc, 0)) == EINVAL);
    lean_dec(nul_host);

    lean_dec(host);
    lean_dec(svc);
    printf("PASS test_dns\n");
}

/* --- Test 3: Cancellable GCD Timers --- */
static void test_timers(void) {
    /* One-shot timer fires after ~25 ms */
    uint64_t t0 = now_ms();
    lean_obj_t tm = unwrap_io_ok(lean_uv_timer_mk(25, 0));
    lean_obj_t p = unwrap_io_ok(lean_uv_timer_next(tm));
    assert(await_promise_some(p) == lean_box0());
    uint64_t elapsed = now_ms() - t0;
    assert(elapsed >= 15);
    /* Subsequent next on finished one-shot returns already-resolved promise */
    lean_obj_t p_again = unwrap_io_ok(lean_uv_timer_next(tm));
    assert(await_promise_some(p_again) == lean_box0());
    lean_dec(tm);

    /* Instant cancel on a 60-second timer MUST wake result? with Option.none immediately! */
    uint64_t tc0 = now_ms();
    lean_obj_t tm_long = unwrap_io_ok(lean_uv_timer_mk(60000, 0));
    lean_obj_t p_long = unwrap_io_ok(lean_uv_timer_next(tm_long));
    lean_obj_t t_long = lean_io_promise_result_opt(p_long);
    lean_dec(p_long);
    lean_dec(unwrap_io_ok(lean_uv_timer_cancel(tm_long)));
    assert(lean_io_wait(t_long) == lean_box0()); /* Option.none! */
    assert(now_ms() - tc0 < 1000);
    /* Re-arming canceled one-shot timer works */
    lean_obj_t tm_short_cancel = unwrap_io_ok(lean_uv_timer_mk(15, 0));
    lean_obj_t pc1 = unwrap_io_ok(lean_uv_timer_next(tm_short_cancel));
    lean_dec(unwrap_io_ok(lean_uv_timer_cancel(tm_short_cancel)));
    assert(await_promise_opt(pc1) == lean_box0());
    lean_obj_t pc2 = unwrap_io_ok(lean_uv_timer_next(tm_short_cancel));
    assert(await_promise_some(pc2) == lean_box0());
    lean_dec(tm_short_cancel);
    lean_dec(tm_long);

    /* Stop + subsequent next on one-shot must return a valid unresolved promise (NOT NULL!) */
    lean_obj_t tm_stop = unwrap_io_ok(lean_uv_timer_mk(60000, 0));
    lean_obj_t ps1 = unwrap_io_ok(lean_uv_timer_next(tm_stop));
    lean_dec(unwrap_io_ok(lean_uv_timer_stop(tm_stop)));
    assert(await_promise_opt(ps1) == lean_box0());
    lean_obj_t ps2 = unwrap_io_ok(lean_uv_timer_next(tm_stop));
    assert(ps2 != 0 && !is_scalar(ps2));
    assert(await_promise_opt(ps2) == lean_box0());
    lean_dec(tm_stop);

    /* Overflow-safe huge timeout (UINT64_MAX) + instant stop */
    lean_obj_t tm_huge = unwrap_io_ok(lean_uv_timer_mk(UINT64_MAX, 0));
    lean_obj_t ph = unwrap_io_ok(lean_uv_timer_next(tm_huge));
    lean_dec(unwrap_io_ok(lean_uv_timer_stop(tm_huge)));
    assert(await_promise_opt(ph) == lean_box0());
    lean_dec(tm_huge);

    /* Repeating timer: first tick immediate, second tick after ~20ms, reset + stop */
    lean_obj_t tm_rep = unwrap_io_ok(lean_uv_timer_mk(20, 1));
    lean_obj_t pr1 = unwrap_io_ok(lean_uv_timer_next(tm_rep));
    assert(await_promise_some(pr1) == lean_box0());
    uint64_t tr0 = now_ms();
    lean_obj_t pr2 = unwrap_io_ok(lean_uv_timer_next(tm_rep));
    lean_dec(unwrap_io_ok(lean_uv_timer_reset(tm_rep)));
    assert(await_promise_some(pr2) == lean_box0());
    assert(now_ms() - tr0 >= 10);
    lean_dec(unwrap_io_ok(lean_uv_timer_stop(tm_rep)));
    lean_dec(tm_rep);

    printf("PASS test_timers\n");
}

/* --- Test 4: Loopback TCP (IPv4 + IPv6 echo, multi-chunk send, EOF, cancelRecv, error paths, stress) --- */
typedef struct {
    int listen_fd;
    int expected_conns;
} EchoSrv;

static void *tcp_echo_server(void *arg) {
    EchoSrv *srv = (EchoSrv *)arg;
    for (int i = 0; i < srv->expected_conns; i++) {
        int cfd = accept(srv->listen_fd, NULL, NULL);
        if (cfd < 0) break;
        char buf[4096];
        ssize_t n;
        while ((n = recv(cfd, buf, sizeof(buf), 0)) > 0) {
            ssize_t off = 0;
            while (off < n) {
                ssize_t w = send(cfd, buf + off, (size_t)(n - off), 0);
                if (w <= 0) break;
                off += w;
            }
        }
        close(cfd);
    }
    return NULL;
}

static void run_tcp_loopback(int is_v6) {
    int lfd = socket(is_v6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0);
    assert(lfd >= 0);
    int one = 1;
    setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    uint16_t port = 0;
    if (!is_v6) {
        struct sockaddr_in sin;
        memset(&sin, 0, sizeof(sin));
        sin.sin_len = sizeof(sin);
        sin.sin_family = AF_INET;
        sin.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        assert(bind(lfd, (struct sockaddr *)&sin, sizeof(sin)) == 0);
        socklen_t sl = sizeof(sin);
        assert(getsockname(lfd, (struct sockaddr *)&sin, &sl) == 0);
        port = ntohs(sin.sin_port);
    } else {
        struct sockaddr_in6 sin6;
        memset(&sin6, 0, sizeof(sin6));
        sin6.sin6_len = sizeof(sin6);
        sin6.sin6_family = AF_INET6;
        sin6.sin6_addr = in6addr_loopback;
        assert(bind(lfd, (struct sockaddr *)&sin6, sizeof(sin6)) == 0);
        socklen_t sl = sizeof(sin6);
        assert(getsockname(lfd, (struct sockaddr *)&sin6, &sl) == 0);
        port = ntohs(sin6.sin6_port);
    }
    assert(listen(lfd, 8) == 0);

    EchoSrv srv = { lfd, 2 };
    pthread_t th;
    assert(pthread_create(&th, NULL, tcp_echo_server, &srv) == 0);

    lean_obj_t addr = is_v6 ? mk_sockaddr_v6("::1", port) : mk_sockaddr_v4("127.0.0.1", port);
    lean_obj_t sock = unwrap_io_ok(lean_uv_tcp_new());
    lean_obj_t pc = unwrap_io_ok(lean_uv_tcp_connect(sock, addr));
    lean_dec(unwrap_except_ok(await_promise_some(pc)));

    /* nodelay, getsockname, getpeername */
    lean_dec(unwrap_io_ok(lean_uv_tcp_nodelay(sock)));
    lean_obj_t local_sa = unwrap_io_ok(lean_uv_tcp_getsockname(sock));
    lean_obj_t peer_sa = unwrap_io_ok(lean_uv_tcp_getpeername(sock));
    assert(sockaddr_port(local_sa) != 0);
    assert(sockaddr_port(peer_sa) == port);
    assert(load_u8(peer_sa, 7) == (is_v6 ? 1 : 0));
    lean_dec(local_sa);
    lean_dec(peer_sa);

    /* Double connect rejected with EISCONN */
    lean_obj_t pc2 = unwrap_io_ok(lean_uv_tcp_connect(sock, addr));
    assert(unwrap_except_err_code(await_promise_some(pc2)) == EISCONN);

    /* Multi-chunk send + recv */
    lean_obj_t chunks = lean_mk_array(lean_box0(), lean_box0());
    chunks = lean_array_push(chunks, mk_byte_array("hello ", 6));
    chunks = lean_array_push(chunks, mk_byte_array("darwin", 6));
    lean_obj_t ps = unwrap_io_ok(lean_uv_tcp_send(sock, chunks));
    lean_dec(unwrap_except_ok(await_promise_some(ps)));

    char got[32] = {0};
    size_t got_len = 0;
    while (got_len < 12) {
        lean_obj_t pr = unwrap_io_ok(lean_uv_tcp_recv(sock, 64));
        lean_obj_t opt_ba = unwrap_except_ok(await_promise_some(pr));
        assert(!is_scalar(opt_ba) && load_u8(opt_ba, 7) == 1);
        lean_obj_t ba = load_u64(opt_ba, 8);
        uint64_t n = load_u64(ba, 8);
        assert(got_len + n <= 12);
        memcpy(got + got_len, (const void *)(ba + 24), (size_t)n);
        got_len += (size_t)n;
        lean_dec(opt_ba);
    }
    assert(memcmp(got, "hello darwin", 12) == 0);

    /* Recv size 0 rejected with EINVAL */
    assert(unwrap_io_err_code(lean_uv_tcp_recv(sock, 0)) == EINVAL);

    /* Pending recv + duplicate recv returns EALREADY + cancelRecv drops promise to Option.none */
    lean_obj_t pr_blk = unwrap_io_ok(lean_uv_tcp_recv(sock, 64));
    assert(unwrap_io_err_code(lean_uv_tcp_recv(sock, 64)) == EALREADY);
    lean_obj_t t_blk = lean_io_promise_result_opt(pr_blk);
    lean_dec(pr_blk);
    lean_dec(unwrap_io_ok(lean_uv_tcp_cancel_recv(sock)));
    assert(lean_io_wait(t_blk) == lean_box0()); /* Option.none */

    /* Shutdown write side -> server sees EOF and closes -> client recv sees EOF (Option.none) */
    lean_obj_t psh = unwrap_io_ok(lean_uv_tcp_shutdown(sock));
    lean_dec(unwrap_except_ok(await_promise_some(psh)));
    /* Double shutdown rejected with EALREADY */
    assert(unwrap_io_err_code(lean_uv_tcp_shutdown(sock)) == EALREADY);

    lean_obj_t pr_eof = unwrap_io_ok(lean_uv_tcp_recv(sock, 64));
    lean_obj_t eof_opt = unwrap_except_ok(await_promise_some(pr_eof));
    assert(eof_opt == lean_box0());
    lean_dec(sock);

    /* Rapid recv+cancelRecv stress loop on a second connection (tests dispatch_source cancel race safety) */
    lean_obj_t sock2 = unwrap_io_ok(lean_uv_tcp_new());
    lean_obj_t pc_s2 = unwrap_io_ok(lean_uv_tcp_connect(sock2, addr));
    lean_dec(unwrap_except_ok(await_promise_some(pc_s2)));
    for (int i = 0; i < 40; i++) {
        lean_obj_t pr = unwrap_io_ok(lean_uv_tcp_recv(sock2, 128));
        lean_obj_t t = lean_io_promise_result_opt(pr);
        lean_dec(pr);
        lean_dec(unwrap_io_ok(lean_uv_tcp_cancel_recv(sock2)));
        assert(lean_io_wait(t) == lean_box0());
    }
    lean_dec(sock2);
    lean_dec(addr);

    pthread_join(th, NULL);
    close(lfd);
}

static void test_tcp(void) {
    run_tcp_loopback(0);
    run_tcp_loopback(1);

    /* Connect to refused port cleans up fd (getsockname returns ENOTCONN after failure) */
    int tmp_fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in sin;
    memset(&sin, 0, sizeof(sin));
    sin.sin_len = sizeof(sin);
    sin.sin_family = AF_INET;
    sin.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    assert(bind(tmp_fd, (struct sockaddr *)&sin, sizeof(sin)) == 0);
    socklen_t sl = sizeof(sin);
    assert(getsockname(tmp_fd, (struct sockaddr *)&sin, &sl) == 0);
    uint16_t dead_port = ntohs(sin.sin_port);
    close(tmp_fd);

    lean_obj_t dead_addr = mk_sockaddr_v4("127.0.0.1", dead_port);
    lean_obj_t sock = unwrap_io_ok(lean_uv_tcp_new());
    lean_obj_t pc = unwrap_io_ok(lean_uv_tcp_connect(sock, dead_addr));
    assert(unwrap_except_err_code(await_promise_some(pc)) == ECONNREFUSED);
    assert(unwrap_io_err_code(lean_uv_tcp_getsockname(sock)) == ENOTCONN);
    lean_dec(sock);
    lean_dec(dead_addr);

    printf("PASS test_tcp\n");
}

/* --- Test 5: Loopback UDP (IPv4 & IPv6 bind, sendto/recvfrom, connect, cancelRecv, stress) --- */
static void run_udp_loopback(int is_v6) {
    lean_obj_t bind_addr = is_v6 ? mk_sockaddr_v6("::1", 0) : mk_sockaddr_v4("127.0.0.1", 0);
    lean_obj_t srv = unwrap_io_ok(lean_uv_udp_new());
    lean_dec(unwrap_io_ok(lean_uv_udp_bind(srv, bind_addr)));
    lean_obj_t srv_sa = unwrap_io_ok(lean_uv_udp_getsockname(srv));
    uint16_t srv_port = sockaddr_port(srv_sa);
    assert(srv_port != 0);

    lean_obj_t cli = unwrap_io_ok(lean_uv_udp_new());
    lean_dec(unwrap_io_ok(lean_uv_udp_connect(cli, srv_sa)));
    lean_obj_t cli_peer = unwrap_io_ok(lean_uv_udp_getpeername(cli));
    assert(sockaddr_port(cli_peer) == srv_port);
    lean_dec(cli_peer);

    /* Arm recv on server, check duplicate recv returns EALREADY */
    lean_obj_t pr = unwrap_io_ok(lean_uv_udp_recv(srv, 1024));
    assert(unwrap_io_err_code(lean_uv_udp_recv(srv, 1024)) == EALREADY);

    /* Send from connected client (optAddr = Option.none) */
    lean_obj_t chunks = lean_mk_array(lean_box0(), lean_box0());
    chunks = lean_array_push(chunks, mk_byte_array("ping", 4));
    chunks = lean_array_push(chunks, mk_byte_array("!", 1));
    lean_obj_t ps = unwrap_io_ok(lean_uv_udp_send(cli, chunks, lean_box0()));
    lean_dec(unwrap_except_ok(await_promise_some(ps)));

    /* Server receives ("ping!", Option.some cli_addr) */
    lean_obj_t pair = unwrap_except_ok(await_promise_some(pr));
    assert(!is_scalar(pair) && load_u8(pair, 7) == 0);
    lean_obj_t ba = load_u64(pair, 8);
    lean_obj_t opt_from = load_u64(pair, 16);
    assert(load_u64(ba, 8) == 5);
    assert(memcmp((const void *)(ba + 24), "ping!", 5) == 0);
    assert(!is_scalar(opt_from) && load_u8(opt_from, 7) == 1);

    /* Server replies using opt_from (Option.some cli_addr) */
    lean_obj_t pr_cli = unwrap_io_ok(lean_uv_udp_recv(cli, 1024));
    lean_obj_t rchunks = lean_mk_array(lean_box0(), lean_box0());
    rchunks = lean_array_push(rchunks, mk_byte_array("pong", 4));
    lean_obj_t ps_srv = unwrap_io_ok(lean_uv_udp_send(srv, rchunks, opt_from));
    lean_dec(unwrap_except_ok(await_promise_some(ps_srv)));

    lean_obj_t rpair = unwrap_except_ok(await_promise_some(pr_cli));
    lean_obj_t rba = load_u64(rpair, 8);
    assert(load_u64(rba, 8) == 4 && memcmp((const void *)(rba + 24), "pong", 4) == 0);
    lean_dec(rpair);
    lean_dec(pair);

    /* Stress recv + cancelRecv */
    for (int i = 0; i < 40; i++) {
        lean_obj_t pu = unwrap_io_ok(lean_uv_udp_recv(srv, 256));
        lean_obj_t tu = lean_io_promise_result_opt(pu);
        lean_dec(pu);
        lean_dec(unwrap_io_ok(lean_uv_udp_cancel_recv(srv)));
        assert(lean_io_wait(tu) == lean_box0());
    }

    lean_dec(cli);
    lean_dec(srv);
    lean_dec(srv_sa);
    lean_dec(bind_addr);
}

static void test_udp(void) {
    run_udp_loopback(0);
    run_udp_loopback(1);
    printf("PASS test_udp\n");
}

int main(void) {
    lean_init_task_manager();
    test_pton_ntop();
    test_dns();
    test_timers();
    test_tcp();
    test_udp();
    printf("ALL DARWIN RT UVNET TESTS PASSED\n");
    return 0;
}
'''


@unittest.skipUnless(platform.system() == "Darwin" and platform.machine() == "arm64", "Darwin ARM64 only")
class DarwinRtUvNetTest(unittest.TestCase):
    def test_darwin_rt_uvnet(self):
        silicon = find_lean_silicon()
        if silicon is None:
            self.skipTest("lean-silicon not available (set LEAN_SILICON)")
        toolchain = find_matching_toolchain(silicon)
        if toolchain is None:
            self.skipTest("matching Lean toolchain for lean-silicon not found (set LEAN_SILICON_TOOLCHAIN)")

        with tempfile.TemporaryDirectory(prefix="darwin-rt-uvnet-test-") as td:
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

            # Compile all six DarwinRt modules (including UvNet) to native ARM64 Mach-O objects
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

            # Verify zero duplicate global symbols across mini_rt.o and all six DarwinRt modules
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

            # Compile and run the C test harness directly against mini_rt.o + Core.o + Sync.o + Extras.o + UvNet.o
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
                    str(tmp / "darwin_rt_extras.o"),
                    str(tmp / "darwin_rt_uvnet.o"),
                    "-o",
                    str(bin_path),
                ],
                check=True,
            )

            res = subprocess.run([str(bin_path)], capture_output=True, text=True, timeout=30)
            self.assertEqual(res.returncode, 0, f"stdout:\n{res.stdout}\nstderr:\n{res.stderr}")
            self.assertIn("ALL DARWIN RT UVNET TESTS PASSED", res.stdout)


if __name__ == "__main__":
    unittest.main()
