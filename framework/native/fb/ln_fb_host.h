#pragma once

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Optional app-provided capability handler for FramebufferShell.
 *
 * Apps may define a strong symbol `leannative_fb_cap_handler` in `APP_DIR/fb_caps.c`
 * to plug in custom simulator fixtures. Return 1 if handled and `out_json` contains
 * a valid JSON result value, or 0 to fall back to the default simulator handler.
 */
int leannative_fb_cap_handler(const char *name, const char *args_json,
                              char *out_json, size_t out_cap);

/**
 * Run the FramebufferShell Journey v2 TCP host driver using environment variables:
 *   LEANNATIVE_DRIVER_PORT  (required) TCP port on 127.0.0.1
 *   FB_VIEWPORT             (optional) "<W>x<H>@<scale>", default "390x844@2"
 *   FB_SAFE_TOP             (optional) top inset in pixels, default 0
 *   FB_SAFE_BOTTOM          (optional) bottom safe y in pixels, default viewport height
 *   FB_DARK                 (optional) "0" or "1", default "0"
 */
int ln_fb_host_main(int argc, char **argv);

#ifdef __cplusplus
}
#endif
