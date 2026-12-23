#ifndef LN_LEAN_BLUETOOTH_AUTH_BRIDGE_H
#define LN_LEAN_BLUETOOTH_AUTH_BRIDGE_H

#include "LNWire.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Initialize the Lean runtime and `LN.Render.CAbiBluetoothAuth` module (once per process),
 * without initializing `LN.Meta.UiSchema` or linking `libLean.a`.
 */
void ln_btauth_runtime_boot(void);

/**
 * Return the LNHostBackend wired to `Examples.BluetoothAuth`.
 * Pass `test_mode != 0` to display the simulator/mock test-mode banner on launch.
 */
LNHostBackend ln_btauth_backend(uint8_t test_mode);

#ifdef __cplusplus
}
#endif

#endif /* LN_LEAN_BLUETOOTH_AUTH_BRIDGE_H */
