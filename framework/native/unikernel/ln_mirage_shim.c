/* Freestanding Solo5/MirageOS-style EL1 C Shim for Pure Lean 4 Unikernels */
#include <stdint.h>
#include <stddef.h>
#include "lean/lean.h"
#include "ln_unikernel_abi.h"

extern uint8_t _el1_bss_end[];

extern lean_object * mirage_lean_init(uint8_t builtin);
extern uint64_t      mirage_main(void);

static uintptr_t g_mirage_shared_base = 0u;

LEAN_EXPORT lean_object * mirage_console_puts(b_lean_obj_arg s) {
    size_t sz = lean_string_size(s);
    if (sz > 1u) {
        ln_uk_console_write(lean_string_cstr(s), sz - 1u);
    }
    return lean_box(0);
}

LEAN_EXPORT uint64_t mirage_time_ms(void) {
    return ln_uk_time_ms();
}

LEAN_EXPORT lean_object * mirage_yield(void) {
    ln_uk_yield();
    return lean_box(0);
}

LEAN_EXPORT lean_object * mirage_net_mac(void) {
    lean_obj_res arr = lean_alloc_sarray(1u, 6u, 6u);
    uint8_t * dst = lean_sarray_cptr(arr);
    uint8_t nz = 0u;
    if (g_mirage_shared_base != 0u) {
        struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(g_mirage_shared_base);
        for (uint32_t i = 0u; i < 6u; i++) {
            dst[i] = ctrl->net_mac[i];
            nz |= dst[i];
        }
    }
    if (nz == 0u) {
        dst[0] = 0x02u; dst[1] = 0x53u; dst[2] = 0x49u;
        dst[3] = 0x4Cu; dst[4] = 0x4Fu; dst[5] = 0x01u;
    }
    return arr;
}

LEAN_EXPORT uint8_t mirage_net_link_up(void) {
    if (g_mirage_shared_base == 0u) return 0u;
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(g_mirage_shared_base);
    return ctrl->net_link_up ? 1u : 0u;
}

LEAN_EXPORT uint32_t mirage_net_ip(void) {
    if (g_mirage_shared_base == 0u) return 0u;
    return ln_uk_get_ctrl(g_mirage_shared_base)->net_ip_be;
}

LEAN_EXPORT uint32_t mirage_net_gw(void) {
    if (g_mirage_shared_base == 0u) return 0u;
    return ln_uk_get_ctrl(g_mirage_shared_base)->net_gw_be;
}

LEAN_EXPORT uint32_t mirage_net_mask(void) {
    if (g_mirage_shared_base == 0u) return 0u;
    return ln_uk_get_ctrl(g_mirage_shared_base)->net_mask_be;
}

LEAN_EXPORT uint32_t mirage_net_dns(void) {
    if (g_mirage_shared_base == 0u) return 0u;
    return ln_uk_get_ctrl(g_mirage_shared_base)->net_dns_be;
}

LEAN_EXPORT lean_object * mirage_net_rx(void) {
    if (g_mirage_shared_base == 0u) {
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    uint8_t tmp[LN_UK_L2_MAX_FRAME];
    uint16_t len = 0u;
    struct ln_uk_l2_ring * rx = ln_uk_get_l2_rx(g_mirage_shared_base);
    if (!ln_uk_l2_pop(rx, tmp, (uint16_t)sizeof(tmp), &len) || len == 0u) {
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    lean_obj_res arr = lean_alloc_sarray(1u, (size_t)len, (size_t)len);
    uint8_t * dst = lean_sarray_cptr(arr);
    for (uint16_t i = 0u; i < len; i++) dst[i] = tmp[i];
    return arr;
}

LEAN_EXPORT uint8_t mirage_net_tx(b_lean_obj_arg frame) {
    if (g_mirage_shared_base == 0u) return 0u;
    size_t sz = lean_sarray_size(frame);
    if (sz == 0u || sz > LN_UK_L2_MAX_FRAME) return 0u;
    struct ln_uk_l2_ring * tx = ln_uk_get_l2_tx(g_mirage_shared_base);
    if (ln_uk_l2_push(tx, lean_sarray_cptr(frame), (uint16_t)sz) != 0) return 0u;
    ln_uk_net_kick();
    return 1u;
}

LEAN_EXPORT uint8_t mirage_net_loopback_inject(b_lean_obj_arg frame) {
    if (g_mirage_shared_base == 0u) return 0u;
    size_t sz = lean_sarray_size(frame);
    if (sz == 0u || sz > LN_UK_L2_MAX_FRAME) return 0u;
    struct ln_uk_l2_ring * rx = ln_uk_get_l2_rx(g_mirage_shared_base);
    return (ln_uk_l2_push(rx, lean_sarray_cptr(frame), (uint16_t)sz) == 0) ? 1u : 0u;
}

LEAN_EXPORT uint64_t mirage_heap_live_bytes(void) {
    return (uint64_t)ln_uk_heap_live_bytes();
}

LEAN_EXPORT uint64_t mirage_heap_peak_bytes(void) {
    return (uint64_t)ln_uk_heap_peak_bytes();
}

LEAN_EXPORT lean_object * mirage_exit(uint64_t code) {
    ln_uk_exit(code);
    return lean_box(0);
}

void ln_mirage_boot(uint64_t secret_addr, uint64_t shared_base, uint64_t guest_base, uint64_t guest_limit) {
    (void)secret_addr;
    (void)guest_base;
    g_mirage_shared_base = (uintptr_t)shared_base;

    uintptr_t cur_sp = 0u;
    __asm__ __volatile__("mov %0, sp" : "=r"(cur_sp));

    uintptr_t heap_start = ((uintptr_t)_el1_bss_end + (uintptr_t)4095u) & ~(uintptr_t)4095u;
    uintptr_t heap_end = (cur_sp > heap_start + (uintptr_t)32768u)
        ? (cur_sp - (uintptr_t)16384u)
        : (uintptr_t)guest_limit;
    if (heap_end <= heap_start) {
        heap_end = (uintptr_t)guest_limit;
    }
    ln_uk_heap_init(heap_start, heap_end);

    lean_object * init_res = mirage_lean_init(1u);
    if (init_res) lean_dec(init_res);

    uint64_t rc = mirage_main();
    ln_uk_exit(rc);
    for (;;) {
        __asm__ __volatile__("wfe" ::: "memory");
    }
}
