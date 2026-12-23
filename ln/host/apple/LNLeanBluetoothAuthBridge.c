#include "LNLeanBluetoothAuthBridge.h"
#include <lean/lean.h>
#include <stdlib.h>
#include <string.h>

extern void lean_initialize_runtime_module(void);
extern void lean_io_mark_end_initialization(void);
extern lean_object *runtime_initialize_ln_LN_Render_CAbiBluetoothAuth(uint8_t builtin);

extern lean_obj_res ln_btauth_init(uint32_t width, uint8_t dark, uint8_t test_mode);
extern lean_obj_res ln_btauth_take_patches(uint64_t handle);
extern lean_obj_res ln_btauth_step_event(uint64_t handle, lean_obj_arg event_bytes);
extern lean_obj_res ln_btauth_reply_cap(uint64_t handle, uint64_t call_id, uint8_t is_ok,
                                        uint32_t err_code, lean_obj_arg payload);
extern lean_obj_res ln_btauth_fire_timer(uint64_t handle, uint64_t timer_id);
extern lean_obj_res ln_btauth_emit_sub(uint64_t handle, uint64_t sub_id, lean_obj_arg payload);
extern lean_obj_res ln_btauth_set_env(uint64_t handle, uint32_t width, uint8_t dark);
extern lean_obj_res ln_btauth_drain_asks(uint64_t handle);
extern lean_obj_res ln_btauth_free(uint64_t handle);

static int g_bt_booted = 0;
static uint8_t g_bt_test_mode = 0;

void ln_btauth_runtime_boot(void) {
    if (g_bt_booted) return;
    lean_initialize_runtime_module();
    lean_set_panic_messages(false);
    lean_object *res = runtime_initialize_ln_LN_Render_CAbiBluetoothAuth(1);
    if (lean_io_result_is_ok(res)) {
        lean_dec_ref(res);
    } else {
        lean_io_result_show_error(res);
        lean_dec_ref(res);
        abort();
    }
    lean_io_mark_end_initialization();
    lean_set_panic_messages(true);
    g_bt_booted = 1;
}

static lean_object *bt_make_byte_array(const uint8_t *data, size_t len) {
    lean_object *ba = lean_alloc_sarray(1, len, len);
    if (len > 0 && data) {
        memcpy(lean_sarray_cptr(ba), data, len);
    }
    return ba;
}

static uint8_t *bt_consume_io_byte_array(lean_obj_res res, size_t *out_len) {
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

static uint64_t bt_bridge_init(uint32_t width, uint8_t dark) {
    ln_btauth_runtime_boot();
    lean_obj_res res = ln_btauth_init(width, dark, g_bt_test_mode);
    if (!lean_io_result_is_ok(res)) {
        lean_dec(res);
        return 0;
    }
    uint64_t h = lean_unbox_uint64(lean_io_result_get_value(res));
    lean_dec(res);
    return h;
}

static uint8_t *bt_bridge_take_patches(uint64_t handle, size_t *out_len) {
    return bt_consume_io_byte_array(ln_btauth_take_patches(handle), out_len);
}

static uint8_t *bt_bridge_step_event(uint64_t handle, const uint8_t *ev, size_t ev_len, size_t *out_len) {
    lean_object *ba = bt_make_byte_array(ev, ev_len);
    return bt_consume_io_byte_array(ln_btauth_step_event(handle, ba), out_len);
}

static uint8_t *bt_bridge_reply_cap(uint64_t handle, uint64_t call_id, uint8_t is_ok, uint32_t err_code,
                                    const uint8_t *payload, size_t payload_len, size_t *out_len) {
    lean_object *ba = bt_make_byte_array(payload, payload_len);
    return bt_consume_io_byte_array(ln_btauth_reply_cap(handle, call_id, is_ok, err_code, ba), out_len);
}

static uint8_t *bt_bridge_set_env(uint64_t handle, uint32_t width, uint8_t dark, size_t *out_len) {
    return bt_consume_io_byte_array(ln_btauth_set_env(handle, width, dark), out_len);
}

static uint8_t *bt_bridge_drain_asks(uint64_t handle, size_t *out_len) {
    return bt_consume_io_byte_array(ln_btauth_drain_asks(handle), out_len);
}

static void bt_bridge_free(uint64_t handle) {
    lean_dec(ln_btauth_free(handle));
}

static uint8_t *bt_bridge_fire_timer(uint64_t handle, uint64_t timer_id, size_t *out_len) {
    return bt_consume_io_byte_array(ln_btauth_fire_timer(handle, timer_id), out_len);
}

static uint8_t *bt_bridge_emit_sub(uint64_t handle, uint64_t sub_id, const uint8_t *payload,
                                   size_t payload_len, size_t *out_len) {
    lean_object *ba = bt_make_byte_array(payload, payload_len);
    return bt_consume_io_byte_array(ln_btauth_emit_sub(handle, sub_id, ba), out_len);
}

LNHostBackend ln_btauth_backend(uint8_t test_mode) {
    g_bt_test_mode = test_mode;
    LNHostBackend b = {
        .init_fn = bt_bridge_init,
        .take_patches_fn = bt_bridge_take_patches,
        .step_event_fn = bt_bridge_step_event,
        .reply_cap_fn = bt_bridge_reply_cap,
        .set_env_fn = bt_bridge_set_env,
        .drain_asks_fn = bt_bridge_drain_asks,
        .free_fn = bt_bridge_free,
        .fire_timer_fn = bt_bridge_fire_timer,
        .emit_sub_fn = bt_bridge_emit_sub,
    };
    return b;
}
