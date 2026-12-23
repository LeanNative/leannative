#ifndef LN_LEAN_NATIVE_DEMO_BRIDGE_H
#define LN_LEAN_NATIVE_DEMO_BRIDGE_H

#include "LNWire.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Initialize the Lean runtime and `LN.Render.CAbiNativeDemo` module (once per process),
 * without initializing `LN.Meta.UiSchema` or linking `libLean.a`.
 */
void ln_nativedemo_runtime_boot(void);

/** Return the LNHostBackend wired to `Examples.NativeDemo` via `LN.Render.CAbiNativeDemo`. */
LNHostBackend ln_nativedemo_backend(void);

#ifdef __cplusplus
}
#endif

#endif /* LN_LEAN_NATIVE_DEMO_BRIDGE_H */
