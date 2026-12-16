/* Reusable LeanNative Wire <-> FramebufferShell bridge */
#ifndef LN_UNIKERNEL_WIRE_H
#define LN_UNIKERNEL_WIRE_H

#include "lean/lean.h"
#include "ln_fb_core.h"

/* Serialize a compiled `LeanNative.Wire` tree directly into `buf` with
 * alphabetically sorted JSON object keys matching `LeanNative/Json.lean`.
 * Returns byte length written (not counting NUL), or -1 on buffer overflow. */
int ln_uk_wire_to_json(b_lean_obj_arg wire, char * buf, int cap);

/* Convert a tapped `ln_fb_node_t` into a Lean `List Nat` path and `LeanNative.Event`
 * suitable for `ln_uk_dispatch(last_view, path, event)`. */
void ln_uk_node_to_event(const ln_fb_node_t * node, lean_object ** out_path, lean_object ** out_ev);

#endif /* LN_UNIKERNEL_WIRE_H */
