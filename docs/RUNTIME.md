# Runtime limitations

Known runtime limitations of the Lean toolchain pinned by `framework/` ([`framework/lean/lean-toolchain`](../framework/lean/lean-toolchain), currently `leanprover/lean4:v4.35.0`).

## Lean 4.35 TCP server close race

Tracked in [LeanNative/leannative#161](https://github.com/LeanNative/leannative/issues/161).

While `framework/` is on Lean `v4.35.0`, a program running its own TCP server via `Std.Internal.UV.TCP` can crash when the listening socket closes or is finalized while connections are still arriving. The crash report shows `lean_uv_tcp_listen`'s callback faulting on the libuv event-loop thread while another thread runs `lean_uv_tcp_socket_finalizer`.

Measured with `native-demo`'s `localHttp` outside the app on macOS, with clients connecting in a loop while the server stops or reaches its connection limit:

| Compiler | Crashed |
|---|---|
| `leanprover/lean4:v4.35.0` | 5 of 80 runs |
| `leanplusplus/lean4` `v4.38.0-lnpp.2` | 0 of 80 runs |

### Cause

In `v4.35.0`'s `src/runtime/uv/tcp.cpp`, `lean_uv_tcp_socket_finalizer` rewrote `tcp_socket->m_uv_tcp->data = ptr` (replacing the `lean_object*` with the raw `lean_uv_tcp_socket_object*` struct pointer) before taking `event_loop_lock(&global_ev)`. The `uv_listen` callback in `lean_uv_tcp_listen` runs on the event-loop thread without holding a Lean reference to the socket and reads `stream->data` as a `lean_object*` (`lean_to_uv_tcp_socket((lean_object*)stream->data)`), so a concurrent finalize and incoming connection can race on `data` and fault.

### Upstream fix

Fixed upstream in [leanprover/lean4#15174](https://github.com/leanprover/lean4/pull/15174) (commit [`8648bf7a90`](https://github.com/leanprover/lean4/commit/8648bf7a9061034df67402a72110a941781e0082), merged 2026-09-22, first released in `v4.36.0`):

- Moves `tcp_socket->m_uv_tcp->data = ptr` inside `event_loop_lock(&global_ev)` right before `uv_close`.
- Moves `lean_dec(socket)` in the `uv_listen` callback so it also runs on error paths, and guards against `client == nullptr`.

The fix is present in `v4.36.0`, `v4.37.0`, `v4.38.0-rc1`, and `leanplusplus/lean4` `v4.38.0-lnpp.2` (which also includes the embedded-handle refactor from [leanprover/lean4#15545](https://github.com/leanprover/lean4/pull/15545), assigning `tcp_socket->m_uv_tcp.data = tcp_socket` under `event_loop_guard`).

### Guidance while on 4.35.0

- `examples/native-demo` does not hit this: the letter never stops its server, and the selftest stops it only after its requests complete.
- An app built on `framework/` that serves real traffic should either avoid closing a listening TCP socket while connections can still arrive, upgrade past `v4.35.0`, or carry the locked `data` assignment from `#15174` in a patched 4.35.0 runtime.
