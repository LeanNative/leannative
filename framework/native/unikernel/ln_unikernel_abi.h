/* Freestanding LeanNative Unikernel <-> Hypervisor Stage-2 ABI
 *
 * Shared memory layout inside the Stage-2 shared region (`shared_region_base`, 2 MiB):
 *   [0x00000, 0x00800)  Legacy EL1 self-test + interactive framebuffer/Wi-Fi slots
 *   [0x00800, 0x01000)  ln_uk_ctrl: Dual CPU mode, L2 link metadata, scoped keychain slot
 *   [0x01000, 0x05000)  ln_spsc_ui_ring: EL2 -> EL1 touch/scroll/hw events + EL1 -> EL2 hw actions
 *   [0x08000, 0x18000)  ln_spsc_l2_rx: EL2 -> EL1 lock-free Ethernet RX ring (32 x 2048 B)
 *   [0x18000, 0x28000)  ln_spsc_l2_tx: EL1 -> EL2 lock-free Ethernet TX ring (32 x 2048 B)
 *
 * Zero libc dependencies. All shared indices use ARM64 `dmb ish` acquire/release
 * ordering so the exact same binary runs cooperatively on Core 0 (Standard Mode)
 * or dedicated on Core 1 (Lockdown Mode).
 */
#ifndef LN_UNIKERNEL_ABI_H
#define LN_UNIKERNEL_ABI_H

#include <stdint.h>
#include <stddef.h>

#define LN_UK_CTRL_OFF          0x00800u
#define LN_UK_CTRL_MAGIC        0x4C4E554B30303031ULL /* "LNUK0001" */

#define LN_UK_UI_RING_OFF       0x01000u
#define LN_UK_UI_RING_CAP       32u

#define LN_UK_L2_RX_OFF         0x08000u
#define LN_UK_L2_TX_OFF         0x18000u
#define LN_UK_L2_RING_SLOTS     32u
#define LN_UK_L2_SLOT_BYTES     2048u
#define LN_UK_L2_MAX_FRAME      1536u

/* EL1 persistent cold-boot / sentinel offsets at guest_base + [0x20FFF0, 0x210000) */
#define LN_UK_STATE_OFF         0x00200000ULL
#define LN_UK_STATE_MAX_BYTES   65520u
#define LN_UK_BOOT_BASE_OFF     0x0020FFF0ULL
#define LN_UK_BOOT_MAGIC_OFF    0x0020FFF8ULL
#define LN_UK_BOOT_INIT_MAGIC   0x454C31494E495431ULL /* "EL1INIT1" */

/* CPU scheduling modes requested via Lockdown */
#define LN_UK_CPU_STANDARD      0u /* Non-lockdown: EL1 yields back to Core 0 hypervisor */
#define LN_UK_CPU_LOCKDOWN      1u /* Lockdown: EL1 owns Core 1 continuously; Core 0 runs kernel/NIC */

/* Hypercall opcodes shared between EL1 Unikernel and EL2 Hypervisor */
#define LN_UK_HVC_TEST_LOG      0u
#define LN_UK_HVC_SMS_TEST      1u
#define LN_UK_HVC_CAM_TEST      2u
#define LN_UK_HVC_VAULT_TEST    3u
#define LN_UK_HVC_EXIT          4u
#define LN_UK_HVC_FB_SUBMIT     5u
#define LN_UK_HVC_VOICE_PCMU    6u
#define LN_UK_HVC_YIELD         7u
#define LN_UK_HVC_NET_KICK      8u
#define LN_UK_HVC_TIME_MS       9u
#define LN_UK_HVC_CONSOLE_WRITE 10u
#define LN_UK_HVC_KEYCHAIN_GET  0x0103u

/* Keychain slots permitted across EL2 Vault -> EL1 Unikernel boundary.
 * Canonical Vault slot map in pixel_main.c:
 *   0/14 = beeper_tok (part0/part1), 1 = beeper_host, 5 = sip_host,
 *   6 = beeper_pub_host, 7 = beeper_tls_pin, 15 = sip_auth.
 * Wi-Fi PSK slots (2, 3, 8..11), cam_cfg (4), and Vault PIN are strictly DENIED. */
#define LN_UK_KC_BEEPER_TOK0    0u
#define LN_UK_KC_BEEPER_HOST    1u
#define LN_UK_KC_SIP_HOST       5u
#define LN_UK_KC_BEEPER_PUBHOST 6u
#define LN_UK_KC_BEEPER_PIN     7u
#define LN_UK_KC_BEEPER_TOK1    14u
#define LN_UK_KC_SIP_AUTH       15u

/* SPSC L2 Ethernet packet ring (EL2 <-> EL1). Layout size = 65536 bytes. */
struct ln_uk_l2_slot {
    uint16_t len;
    uint16_t flags;
    uint8_t  rsvd[60];
    uint8_t  frame[1984];
};

struct ln_uk_l2_ring {
    union {
        struct {
            volatile uint32_t head;
            uint8_t pad0[60];
            volatile uint32_t tail;
            uint8_t pad1[60];
            uint32_t magic;
            uint32_t drops;
            uint8_t pad2[1912];
        };
        uint8_t hdr_block[2048];
    };
    struct ln_uk_l2_slot slots[LN_UK_L2_RING_SLOTS - 1u];
};

/* Lock-free UI / hardware-action SPSC ring (16 KiB at offset 0x1000). */
struct ln_uk_ui_in_ev {
    uint32_t ev_type; /* 1=tap, 2=scroll, 3=next_tab, 4=hw_sync */
    int32_t  x;
    int32_t  y;
    uint32_t seq;
};

struct ln_uk_hw_act {
    uint32_t action_id;
    uint32_t action_arg;
    uint32_t seq;
    uint32_t rsvd;
};

struct ln_uk_ui_ring {
    volatile uint32_t in_head;
    volatile uint32_t in_tail;
    volatile uint32_t act_head;
    volatile uint32_t act_tail;
    struct ln_uk_ui_in_ev in_ev[LN_UK_UI_RING_CAP];
    struct ln_uk_hw_act   acts[LN_UK_UI_RING_CAP];
};

/* Scoped control block inside shared_region_base + [2048, 4096). */
struct ln_uk_ctrl {
    uint64_t magic;
    volatile uint32_t cpu_mode;       /* LN_UK_CPU_STANDARD or LN_UK_CPU_LOCKDOWN */
    volatile uint32_t el1_cpu_online; /* 1 while Core 1 is running Lockdown loop */
    volatile uint32_t el1_stop_req;   /* Core 0 requests Core 1 clean exit */
    volatile uint32_t fb_dirty_seq;   /* Incremented by EL1 after FB submit */
    volatile uint32_t fb_ack_seq;     /* Incremented by Core 0 after DECON composite */
    volatile uint32_t tick_ms;        /* Monotonic ms snapshot */
    uint8_t  net_mac[6];
    uint8_t  net_link_up;
    uint8_t  rsvd0;
    uint32_t net_ip_be;
    uint32_t net_gw_be;
    uint32_t net_mask_be;
    uint32_t net_dns_be;
    volatile uint32_t el1_sip_state;  /* EL1 -> EL2 mirror of MirageOS call state */
    volatile uint32_t el1_beeper_unread;
    volatile uint32_t keychain_slot;
    volatile uint32_t keychain_len;
    volatile uint8_t  keychain_buf[96];
    volatile uint32_t el1_heap_live_kb;
    volatile uint32_t el1_heap_peak_kb;
    volatile uint32_t el1_l2_rx_cnt;
    volatile uint32_t el1_l2_tx_cnt;
};

static inline void ln_uk_dmb(void) {
    __asm__ __volatile__("dmb ish" ::: "memory");
}

static inline void ln_uk_sev(void) {
    __asm__ __volatile__("sev" ::: "memory");
}

static inline void ln_uk_wfe(void) {
    __asm__ __volatile__("wfe" ::: "memory");
}

static inline struct ln_uk_ctrl * ln_uk_get_ctrl(uintptr_t shared_base) {
    return (struct ln_uk_ctrl *)(shared_base + LN_UK_CTRL_OFF);
}

static inline struct ln_uk_ui_ring * ln_uk_get_ui_ring(uintptr_t shared_base) {
    return (struct ln_uk_ui_ring *)(shared_base + LN_UK_UI_RING_OFF);
}

static inline struct ln_uk_l2_ring * ln_uk_get_l2_rx(uintptr_t shared_base) {
    return (struct ln_uk_l2_ring *)(shared_base + LN_UK_L2_RX_OFF);
}

static inline struct ln_uk_l2_ring * ln_uk_get_l2_tx(uintptr_t shared_base) {
    return (struct ln_uk_l2_ring *)(shared_base + LN_UK_L2_TX_OFF);
}

static inline int ln_uk_l2_push(struct ln_uk_l2_ring * r, const uint8_t * frame, uint16_t len) {
    if (!r || !frame || len == 0u || len > LN_UK_L2_MAX_FRAME) return -1;
    uint32_t nslots = LN_UK_L2_RING_SLOTS - 1u;
    uint32_t h = r->head;
    ln_uk_dmb();
    uint32_t t = r->tail;
    if ((uint32_t)(h - t) >= nslots) {
        r->drops++;
        return -1;
    }
    struct ln_uk_l2_slot * s = &r->slots[h % nslots];
    s->len = len;
    s->flags = 0u;
    for (uint32_t i = 0u; i < len; i++) s->frame[i] = frame[i];
    ln_uk_dmb();
    r->head = h + 1u;
    ln_uk_dmb();
    ln_uk_sev();
    return 0;
}

static inline int ln_uk_l2_pop(struct ln_uk_l2_ring * r, uint8_t * out_frame, uint16_t cap, uint16_t * out_len) {
    if (!r || !out_frame || !out_len) return 0;
    uint32_t nslots = LN_UK_L2_RING_SLOTS - 1u;
    uint32_t t = r->tail;
    ln_uk_dmb();
    uint32_t h = r->head;
    if (h == t) return 0;
    struct ln_uk_l2_slot * s = &r->slots[t % nslots];
    uint16_t len = s->len;
    if (len > cap) len = cap;
    for (uint32_t i = 0u; i < len; i++) out_frame[i] = s->frame[i];
    ln_uk_dmb();
    r->tail = t + 1u;
    ln_uk_dmb();
    *out_len = len;
    return 1;
}

static inline uint64_t ln_uk_hvc0(uint64_t op) {
    register uint64_t x0 __asm__("x0") = op;
    __asm__ __volatile__("hvc #0" : "+r"(x0) : : "memory");
    return x0;
}

static inline uint64_t ln_uk_hvc1(uint64_t op, uint64_t a0) {
    register uint64_t x0 __asm__("x0") = op;
    register uint64_t x1 __asm__("x1") = a0;
    __asm__ __volatile__("hvc #0" : "+r"(x0) : "r"(x1) : "memory");
    return x0;
}

static inline uint64_t ln_uk_hvc2(uint64_t op, uint64_t a0, uint64_t a1) {
    register uint64_t x0 __asm__("x0") = op;
    register uint64_t x1 __asm__("x1") = a0;
    register uint64_t x2 __asm__("x2") = a1;
    __asm__ __volatile__("hvc #0" : "+r"(x0) : "r"(x1), "r"(x2) : "memory");
    return x0;
}

static inline uint64_t ln_uk_time_ms(void) {
    return ln_uk_hvc0(LN_UK_HVC_TIME_MS);
}

static inline void ln_uk_yield(void) {
    (void)ln_uk_hvc0(LN_UK_HVC_YIELD);
}

static inline void ln_uk_net_kick(void) {
    (void)ln_uk_hvc0(LN_UK_HVC_NET_KICK);
}

static inline void ln_uk_exit(uint64_t code) {
    (void)ln_uk_hvc1(LN_UK_HVC_EXIT, code);
}

static inline void ln_uk_console_write(const char * buf, size_t len) {
    if (!buf) return;
    size_t off = 0u;
    while (off < len) {
        size_t chunk = len - off;
        if (chunk > 512u) chunk = 512u;
        (void)ln_uk_hvc2(LN_UK_HVC_CONSOLE_WRITE, (uint64_t)(uintptr_t)(buf + off), (uint64_t)chunk);
        off += chunk;
    }
}

#endif /* LN_UNIKERNEL_ABI_H */
