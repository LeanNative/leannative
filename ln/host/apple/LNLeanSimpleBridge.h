#ifndef LN_LEAN_SIMPLE_BRIDGE_H
#define LN_LEAN_SIMPLE_BRIDGE_H

#include "LNWire.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Initialize the Lean runtime and `LN.Render.CAbi` module (once per process),
 * without initializing `LN.Meta.UiSchema` or linking `libLean.a`.
 */
void ln_simple_runtime_boot(void);

/** Return the LNHostBackend wired to `Examples.Simple` via `LN.Render.CAbi`. */
LNHostBackend ln_simple_backend(void);

#ifdef __cplusplus
}
#endif

#endif /* LN_LEAN_SIMPLE_BRIDGE_H */
