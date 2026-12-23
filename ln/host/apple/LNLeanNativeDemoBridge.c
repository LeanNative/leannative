#include "LNLeanNativeDemoBridge.h"
#include <lean/lean.h>
#include <stdlib.h>
#include <string.h>

extern void lean_initialize_runtime_module(void);
extern void lean_io_mark_end_initialization(void);
extern lean_object *runtime_initialize_ln_LN_Render_CAbiNativeDemo(uint8_t builtin);

extern lean_obj_res ln_nativedemo_init(uint32_t width, uint8_t dark);
extern lean_obj_res ln_nativedemo_take_patches(uint64_t handle);
extern lean_obj_res ln_nativedemo_step_event(uint64_t handle, lean_obj_arg event_bytes);
extern lean_obj_res ln_nativedemo_reply_cap(uint64_t handle, uint64_t call_id, uint8_t is_ok,
                                            uint32_t err_code, lean_obj_arg payload);
extern lean_obj_res ln_nativedemo_fire_timer(uint64_t handle, uint64_t timer_id);
extern lean_obj_res ln_nativedemo_emit_sub(uint64_t handle, uint64_t sub_id, lean_obj_arg payload);
extern lean_obj_res ln_nativedemo_set_env(uint64_t handle, uint32_t width, uint8_t dark);
extern lean_obj_res ln_nativedemo_drain_asks(uint64_t handle);
extern lean_obj_res ln_nativedemo_free(uint64_t handle);

static int g_nd_booted = 0;

void ln_nativedemo_runtime_boot(void) {
    if (g_nd_booted) return;
    lean_initialize_runtime_module();
    lean_set_panic_messages(false);
    lean_object *res = runtime_initialize_ln_LN_Render_CAbiNativeDemo(1);
    if (lean_io_result_is_ok(res)) {
        lean_dec_ref(res);
    } else {
        lean_io_result_show_error(res);
        lean_dec_ref(res);
        abort();
    }
    lean_io_mark_end_initialization();
    lean_set_panic_messages(true);
    g_nd_booted = 1;
}

static lean_object *nd_make_byte_array(const uint8_t *data, size_t len) {
    lean_object *ba = lean_alloc_sarray(1, len, len);
    if (len > 0 && data) {
        memcpy(lean_sarray_cptr(ba), data, len);
    }
    return ba;
}

static uint8_t *nd_consume_io_byte_array(lean_obj_res res, size_t *out_len) {
    *out_len = 0;
    if (!lean_io_result_is_ok(res)) {
        lean_dec(res);
        return NULL;
    }
    lean_object *ba = lean_io_result_get_value(res);
    size_t sz = lean_sarray_size(ba);
    uint8_t *copy = (uint8_t *)malloc(sz ? sz : 1);
    if (copy && sz > 0) {
        memcpy(copy, lean_sarray_cptr(ba), sz);
    }
    *out_len = copy ? sz : 0;
    lean_dec(res);
    return copy;
}

static uint64_t nd_bridge_init(uint32_t width, uint8_t dark) {
    ln_nativedemo_runtime_boot();
    lean_obj_res res = ln_nativedemo_init(width, dark);
    if (!lean_io_result_is_ok(res)) {
        lean_dec(res);
        return 0;
    }
    uint64_t h = lean_unbox_uint64(lean_io_result_get_value(res));
    lean_dec(res);
    return h;
}

static uint8_t *nd_bridge_take_patches(uint64_t handle, size_t *out_len) {
    return nd_consume_io_byte_array(ln_nativedemo_take_patches(handle), out_len);
}

static uint8_t *nd_bridge_step_event(uint64_t handle, const uint8_t *ev, size_t ev_len, size_t *out_len) {
    lean_object *ba = nd_make_byte_array(ev, ev_len);
    return nd_consume_io_byte_array(ln_nativedemo_step_event(handle, ba), out_len);
}

static uint8_t *nd_bridge_reply_cap(uint64_t handle, uint64_t call_id, uint8_t is_ok, uint32_t err_code,
                                    const uint8_t *payload, size_t payload_len, size_t *out_len) {
    lean_object *ba = nd_make_byte_array(payload, payload_len);
    return nd_consume_io_byte_array(ln_nativedemo_reply_cap(handle, call_id, is_ok, err_code, ba), out_len);
}

static uint8_t *nd_bridge_set_env(uint64_t handle, uint32_t width, uint8_t dark, size_t *out_len) {
    return nd_consume_io_byte_array(ln_nativedemo_set_env(handle, width, dark), out_len);
}

static uint8_t *nd_bridge_drain_asks(uint64_t handle, size_t *out_len) {
    return nd_consume_io_byte_array(ln_nativedemo_drain_asks(handle), out_len);
}

static void nd_bridge_free(uint64_t handle) {
    lean_dec(ln_nativedemo_free(handle));
}

static uint8_t *nd_bridge_fire_timer(uint64_t handle, uint64_t timer_id, size_t *out_len) {
    return nd_consume_io_byte_array(ln_nativedemo_fire_timer(handle, timer_id), out_len);
}

static uint8_t *nd_bridge_emit_sub(uint64_t handle, uint64_t sub_id, const uint8_t *payload,
                                   size_t payload_len, size_t *out_len) {
    lean_object *ba = nd_make_byte_array(payload, payload_len);
    return nd_consume_io_byte_array(ln_nativedemo_emit_sub(handle, sub_id, ba), out_len);
}

LNHostBackend ln_nativedemo_backend(void) {
    LNHostBackend b = {
        .init_fn = nd_bridge_init,
        .take_patches_fn = nd_bridge_take_patches,
        .step_event_fn = nd_bridge_step_event,
        .reply_cap_fn = nd_bridge_reply_cap,
        .set_env_fn = nd_bridge_set_env,
        .drain_asks_fn = nd_bridge_drain_asks,
        .free_fn = nd_bridge_free,
        .fire_timer_fn = nd_bridge_fire_timer,
        .emit_sub_fn = nd_bridge_emit_sub,
    };
    return b;
}
