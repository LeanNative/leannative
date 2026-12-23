#include "LNLeanSimpleBridge.h"
#include <lean/lean.h>
#include <stdlib.h>
#include <string.h>

/* Runtime-only Lean initializers (no libLean.a, no LN.Meta.UiSchema!) */
extern void lean_initialize_runtime_module(void);
extern void lean_init_task_manager(void);
extern void lean_io_mark_end_initialization(void);
extern lean_object *runtime_initialize_ln_LN_Render_CAbi(uint8_t builtin);

/* `@[export ...]` functions from ln/LN/Render/CAbi.lean (Lean 4.38 erases IO world) */
extern lean_obj_res ln_simple_init(uint32_t width, uint8_t dark);
extern lean_obj_res ln_simple_take_patches(uint64_t handle);
extern lean_obj_res ln_simple_step_event(uint64_t handle, lean_obj_arg event_bytes);
extern lean_obj_res ln_simple_reply_cap(uint64_t handle, uint64_t call_id, uint8_t is_ok,
                                        uint32_t err_code, lean_obj_arg payload);
extern lean_obj_res ln_simple_fire_timer(uint64_t handle, uint64_t timer_id);
extern lean_obj_res ln_simple_emit_sub(uint64_t handle, uint64_t sub_id, lean_obj_arg payload);
extern lean_obj_res ln_simple_set_env(uint64_t handle, uint32_t width, uint8_t dark);
extern lean_obj_res ln_simple_drain_asks(uint64_t handle);
extern lean_obj_res ln_simple_free(uint64_t handle);

static int g_ln_booted = 0;

void ln_simple_runtime_boot(void) {
    if (g_ln_booted) return;
    lean_initialize_runtime_module();
    lean_set_panic_messages(false);
    lean_object *res = runtime_initialize_ln_LN_Render_CAbi(1);
    if (lean_io_result_is_ok(res)) {
        lean_dec_ref(res);
    } else {
        lean_io_result_show_error(res);
        lean_dec_ref(res);
        abort();
    }
    lean_io_mark_end_initialization();
    lean_set_panic_messages(true);
    g_ln_booted = 1;
}

static lean_object *ln_make_byte_array(const uint8_t *data, size_t len) {
    lean_object *ba = lean_alloc_sarray(1, len, len);
    if (len > 0 && data) {
        memcpy(lean_sarray_cptr(ba), data, len);
    }
    return ba;
}

static uint8_t *ln_consume_io_byte_array(lean_obj_res res, size_t *out_len) {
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

static uint64_t bridge_init(uint32_t width, uint8_t dark) {
    ln_simple_runtime_boot();
    lean_obj_res res = ln_simple_init(width, dark);
    if (!lean_io_result_is_ok(res)) {
        lean_dec(res);
        return 0;
    }
    uint64_t h = lean_unbox_uint64(lean_io_result_get_value(res));
    lean_dec(res);
    return h;
}

static uint8_t *bridge_take_patches(uint64_t handle, size_t *out_len) {
    lean_obj_res res = ln_simple_take_patches(handle);
    return ln_consume_io_byte_array(res, out_len);
}

static uint8_t *bridge_step_event(uint64_t handle, const uint8_t *ev, size_t ev_len, size_t *out_len) {
    lean_object *ba = ln_make_byte_array(ev, ev_len);
    lean_obj_res res = ln_simple_step_event(handle, ba);
    return ln_consume_io_byte_array(res, out_len);
}

static uint8_t *bridge_reply_cap(uint64_t handle, uint64_t call_id, uint8_t is_ok, uint32_t err_code,
                                 const uint8_t *payload, size_t payload_len, size_t *out_len) {
    lean_object *ba = ln_make_byte_array(payload, payload_len);
    lean_obj_res res = ln_simple_reply_cap(handle, call_id, is_ok, err_code, ba);
    return ln_consume_io_byte_array(res, out_len);
}

static uint8_t *bridge_set_env(uint64_t handle, uint32_t width, uint8_t dark, size_t *out_len) {
    lean_obj_res res = ln_simple_set_env(handle, width, dark);
    return ln_consume_io_byte_array(res, out_len);
}

static uint8_t *bridge_drain_asks(uint64_t handle, size_t *out_len) {
    lean_obj_res res = ln_simple_drain_asks(handle);
    return ln_consume_io_byte_array(res, out_len);
}

static void bridge_free(uint64_t handle) {
    lean_obj_res res = ln_simple_free(handle);
    lean_dec(res);
}

static uint8_t *bridge_fire_timer(uint64_t handle, uint64_t timer_id, size_t *out_len) {
    lean_obj_res res = ln_simple_fire_timer(handle, timer_id);
    return ln_consume_io_byte_array(res, out_len);
}

static uint8_t *bridge_emit_sub(uint64_t handle, uint64_t sub_id, const uint8_t *payload,
                                size_t payload_len, size_t *out_len) {
    lean_object *ba = ln_make_byte_array(payload, payload_len);
    lean_obj_res res = ln_simple_emit_sub(handle, sub_id, ba);
    return ln_consume_io_byte_array(res, out_len);
}

LNHostBackend ln_simple_backend(void) {
    LNHostBackend b = {
        .init_fn = bridge_init,
        .take_patches_fn = bridge_take_patches,
        .step_event_fn = bridge_step_event,
        .reply_cap_fn = bridge_reply_cap,
        .set_env_fn = bridge_set_env,
        .drain_asks_fn = bridge_drain_asks,
        .free_fn = bridge_free,
        .fire_timer_fn = bridge_fire_timer,
        .emit_sub_fn = bridge_emit_sub,
    };
    return b;
}
