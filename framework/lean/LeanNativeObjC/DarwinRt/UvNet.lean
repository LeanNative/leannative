/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import LeanNativeObjC.DarwinRt.FFI

/-!
  # LeanNativeObjC.DarwinRt.UvNet

  Zero-`libuv`, zero-C, zero-C++ Apple Darwin BSD sockets + `libdispatch` (GCD)
  implementation of Lean 4's `Std.Internal.UV` & `Std.Net` primitives:
  - `lean_uv_{pton,ntop}_{v4,v6}` (`inet_pton`/`inet_ntop`)
  - `lean_uv_dns_get_info` (async POSIX `getaddrinfo` on GCD global queue)
  - `lean_uv_timer_{mk,next,stop,cancel,reset}` (cancellable GCD `DISPATCH_SOURCE_TYPE_TIMER`)
  - `lean_uv_tcp_{new,connect,send,recv,cancel_recv,shutdown,nodelay,getsockname,getpeername}`
    (serial GCD write queue + zero-thread kqueue `dispatch_source_create(DISPATCH_SOURCE_TYPE_READ)`)
  - `lean_uv_udp_{new,bind,connect,getsockname,getpeername,send,recv,cancel_recv}`

  Compiled straight to ARM64 Mach-O by `lean-silicon` into `libLeanRtSilicon.a`.
  Darwin ARM64 verified constants:
    `AF_INET = 2`, `AF_INET6 = 30`, `SOCK_STREAM = 1`, `SOCK_DGRAM = 2`,
    `SOL_SOCKET = 65535`, `SO_REUSEADDR = 4`, `SO_ERROR = 4103`, `SO_NOSIGPIPE = 4130`,
    `IPPROTO_TCP = 6`, `TCP_NODELAY = 1`, `SHUT_WR = 1`, `SHUT_RDWR = 2`,
    `MSG_DONTWAIT = 0x80`, `POLLOUT = 0x4`,
    `EINTR = 4`, `ENOMEM = 12`, `EINVAL = 22`, `EPIPE = 32`, `EAGAIN = 35`,
    `EALREADY = 37`, `ECONNRESET = 54`, `EISCONN = 56`, `ENOTCONN = 57`,
    `sizeof(sockaddr_in) = 16`, `sizeof(sockaddr_in6) = 28`, `sizeof(sockaddr_storage) = 128`,
    `sizeof(addrinfo) = 48` (`ai_family@4`, `ai_socktype@8`, `ai_addrlen@16`, `ai_addr@32`, `ai_next@40`),
    `sizeof(pollfd) = 8` (`fd@0`, `events@4`, `revents@6`).
-/

set_option compiler.extract_closed false

namespace LeanNativeObjC.DarwinRt.UvNet

open LeanNativeObjC.DarwinRt.FFI

/-! ## 1. Apple Darwin `libSystem.B.dylib` Socket / DNS / GCD Externs -/

@[extern "socket"]      opaque c_socket      (domain type proto : UInt32) : BaseIO UInt32
@[extern "connect"]     opaque c_connect     (fd : UInt32) (addr : UInt64) (len : UInt32) : BaseIO UInt32
@[extern "bind"]        opaque c_bind        (fd : UInt32) (addr : UInt64) (len : UInt32) : BaseIO UInt32
@[extern "setsockopt"]  opaque c_setsockopt  (fd level optname : UInt32) (optval : UInt64) (optlen : UInt32) : BaseIO UInt32
@[extern "getsockopt"]  opaque c_getsockopt  (fd level optname : UInt32) (optval optlen : UInt64) : BaseIO UInt32
@[extern "getsockname"] opaque c_getsockname (fd : UInt32) (addr lenPtr : UInt64) : BaseIO UInt32
@[extern "getpeername"] opaque c_getpeername (fd : UInt32) (addr lenPtr : UInt64) : BaseIO UInt32
@[extern "shutdown"]    opaque c_shutdown    (fd how : UInt32) : BaseIO UInt32
@[extern "close"]       opaque c_close       (fd : UInt32) : BaseIO UInt32
@[extern "poll"]        opaque c_poll        (fds : UInt64) (nfds timeout : UInt32) : BaseIO UInt32
@[extern "send"]        opaque c_send        (fd : UInt32) (buf len : UInt64) (flags : UInt32) : BaseIO UInt64
@[extern "sendto"]      opaque c_sendto      (fd : UInt32) (buf len : UInt64) (flags : UInt32) (addr : UInt64) (alen : UInt32) : BaseIO UInt64
@[extern "recv"]        opaque c_recv        (fd : UInt32) (buf len : UInt64) (flags : UInt32) : BaseIO UInt64
@[extern "recvfrom"]    opaque c_recvfrom    (fd : UInt32) (buf len : UInt64) (flags : UInt32) (addr alenPtr : UInt64) : BaseIO UInt64
@[extern "inet_pton"]   opaque c_inet_pton   (af : UInt32) (src dst : UInt64) : BaseIO UInt32
@[extern "inet_ntop"]   opaque c_inet_ntop   (af : UInt32) (src dst : UInt64) (sz : UInt32) : BaseIO UInt64
@[extern "strchr"]      opaque c_strchr      (s : UInt64) (c : UInt32) : BaseIO UInt64
@[extern "getaddrinfo"] opaque c_getaddrinfo (node service hints resPtr : UInt64) : BaseIO UInt32
@[extern "freeaddrinfo"] opaque c_freeaddrinfo (res : UInt64) : BaseIO Unit
@[extern "gai_strerror"] opaque c_gai_strerror (ecode : UInt32) : BaseIO UInt64

@[extern "dispatch_queue_create"]           opaque c_dispatch_queue_create (label attr : UInt64) : BaseIO UInt64
@[extern "dispatch_release"]                opaque c_dispatch_release      (obj : UInt64) : BaseIO Unit
@[extern "dispatch_resume"]                 opaque c_dispatch_resume       (obj : UInt64) : BaseIO Unit
@[extern "dispatch_set_context"]            opaque c_dispatch_set_context  (obj ctx : UInt64) : BaseIO Unit
@[extern "dispatch_time"]                   opaque c_dispatch_time         (whenVal deltaNs : UInt64) : BaseIO UInt64
@[extern "dispatch_source_create"]          opaque c_dispatch_source_create (stype handle mask q : UInt64) : BaseIO UInt64
@[extern "dispatch_source_set_timer"]       opaque c_dispatch_source_set_timer (src start interval leeway : UInt64) : BaseIO Unit
@[extern "dispatch_source_set_event_handler_f"]  opaque c_dispatch_source_set_event_handler_f  (src fn : UInt64) : BaseIO Unit
@[extern "dispatch_source_set_cancel_handler_f"] opaque c_dispatch_source_set_cancel_handler_f (src fn : UInt64) : BaseIO Unit
@[extern "dispatch_source_cancel"]          opaque c_dispatch_source_cancel (src : UInt64) : BaseIO Unit

-- Lean DarwinRt / Std exports already in libLeanRtSilicon.a & libLeanStdSilicon.a
@[extern "lean_io_promise_new"]              opaque rt_promise_new     : BaseIO UInt64
@[extern "lean_io_promise_resolve"]          opaque rt_promise_resolve (val p : UInt64) : BaseIO Unit
@[extern "lean_io_get_task_state_core"]      opaque rt_get_task_state  (t : UInt64) : BaseIO UInt8
@[extern "lean_decode_io_error"]             opaque rt_decode_io_error (errnum : UInt32) (optFname : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_other_error"]     opaque rt_mk_err_other    (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_invalid_argument"] opaque rt_mk_err_einval  (c : UInt32) (d : UInt64) : BaseIO UInt64

def __ls_globals : Array (String × Nat × Bool × Array UInt8) := #[
  ("g_darwin_uv_once",          16, false, applePthreadOnceInitBytes),
  ("g_darwin_uv_tcp_ext_cls",    8, false, #[]),
  ("g_darwin_uv_udp_ext_cls",    8, false, #[]),
  ("g_darwin_uv_timer_ext_cls",  8, false, #[])
]

private abbrev maxTimerMs : UInt64 := 9223372036854 -- INT64_MAX / 1_000_000 (avoids signed int64 overflow in dispatch_time)
private abbrev dispatchTimeForever : UInt64 := 0xFFFFFFFFFFFFFFFF
private abbrev maxRecvBufSize : UInt64 := 0x100000000 -- 4 GiB limit (matching Lean 4 uv/buffer.h)

/-! ## 2. Helpers: `Except`, MT `Promise`, `SocketAddress`, `IPv4Addr`, `IPv6Addr` -/

-- `Except.error e` has tag 0; `Except.ok v` has tag 1.
@[always_inline] private def exceptErr (e : UInt64) : BaseIO UInt64 := allocCtor1 0 e
@[always_inline] private def exceptOk  (v : UInt64) : BaseIO UInt64 := allocCtor1 1 v

/-- Allocate an `IO.Promise` marked multi-threaded (`m_rc < 0`) so concurrent `leanInc`/`leanDec`
    across caller and GCD worker threads uses atomic refcounting. -/
private def mkMtPromise : BaseIO UInt64 := do
  let p ← rt_promise_new
  rt_mark_mt p
  pure p

private def exceptErrno (errnum : UInt32) : BaseIO UInt64 := do
  let e ← rt_decode_io_error errnum leanBox0
  exceptErr e

private def ioErrno (errnum : UInt32) : BaseIO UInt64 := do
  let e ← rt_decode_io_error errnum leanBox0
  ioErr e

private def setNoSigPipe (fd : UInt32) : BaseIO Unit := do
  let one ← alloca 4
  storeU32 one 0 1
  let _ ← c_setsockopt fd 65535 4130 one 4 -- SOL_SOCKET, SO_NOSIGPIPE
  pure ()

private def mkIpv4FromBytes (p4 : UInt64) : BaseIO UInt64 := do
  let a0 ← rt_mk_array leanBox0 leanBox0
  let b0 ← loadU8 p4 0
  let a1 ← rt_array_push a0 (boxNat b0.toUInt64)
  let b1 ← loadU8 p4 1
  let a2 ← rt_array_push a1 (boxNat b1.toUInt64)
  let b2 ← loadU8 p4 2
  let a3 ← rt_array_push a2 (boxNat b2.toUInt64)
  let b3 ← loadU8 p4 3
  rt_array_push a3 (boxNat b3.toUInt64)

private partial def pushIpv6Loop (arr p16 idx : UInt64) : BaseIO UInt64 := do
  if idx < 8 then
    let hi ← loadU8 p16 (idx * 2)
    let lo ← loadU8 p16 (idx * 2 + 1)
    let seg := (hi.toUInt64 <<< 8) ||| lo.toUInt64
    let arr' ← rt_array_push arr (boxNat seg)
    pushIpv6Loop arr' p16 (idx + 1)
  else
    pure arr

private def mkIpv6FromBytes (p16 : UInt64) : BaseIO UInt64 := do
  let a0 ← rt_mk_array leanBox0 leanBox0
  pushIpv6Loop a0 p16 0

private def ipv4ObjToBytes (ipv4Obj dst4 : UInt64) : BaseIO Unit := do
  let b0 := unboxNat (← loadU64 ipv4Obj 24)
  let b1 := unboxNat (← loadU64 ipv4Obj 32)
  let b2 := unboxNat (← loadU64 ipv4Obj 40)
  let b3 := unboxNat (← loadU64 ipv4Obj 48)
  storeU8 dst4 0 b0.toUInt8
  storeU8 dst4 1 b1.toUInt8
  storeU8 dst4 2 b2.toUInt8
  storeU8 dst4 3 b3.toUInt8

private partial def ipv6ObjToBytesLoop (ipv6Obj dst16 idx : UInt64) : BaseIO Unit := do
  if idx < 8 then
    let seg := unboxNat (← loadU64 ipv6Obj (24 + idx * 8))
    storeU8 dst16 (idx * 2) ((seg >>> 8) &&& 0xFF).toUInt8
    storeU8 dst16 (idx * 2 + 1) (seg &&& 0xFF).toUInt8
    ipv6ObjToBytesLoop ipv6Obj dst16 (idx + 1)

private def mkSocketAddressInner (ipObj : UInt64) (port : UInt16) : BaseIO UInt64 := do
  -- `lean_alloc_ctor(0, 1, 2)`: header (8B) + 1 obj field (8B) + uint16 port (2B)
  let o ← rt_alloc_object 24
  storeU32 o 0 1
  storeU16 o 4 0
  storeU8 o 6 1
  storeU8 o 7 0
  storeU64 o 8 ipObj
  storeU16 o 16 port
  pure o

private def sockAddrLeanToStorage (saObj ssPtr : UInt64) : BaseIO UInt32 := do
  memZero ssPtr 128
  let tag ← loadU8 saObj 7
  let inner ← loadU64 saObj 8
  let ipObj ← loadU64 inner 8
  let port ← loadU16 inner 16
  let pHi := ((port >>> 8) &&& 0xFF).toUInt8
  let pLo := (port &&& 0xFF).toUInt8
  if tag == 0 then
    storeU8 ssPtr 0 16 -- sin_len
    storeU8 ssPtr 1 2  -- AF_INET
    storeU8 ssPtr 2 pHi
    storeU8 ssPtr 3 pLo
    ipv4ObjToBytes ipObj (ssPtr + 4)
    pure 16
  else
    storeU8 ssPtr 0 28 -- sin6_len
    storeU8 ssPtr 1 30 -- AF_INET6
    storeU8 ssPtr 2 pHi
    storeU8 ssPtr 3 pLo
    ipv6ObjToBytesLoop ipObj (ssPtr + 8) 0
    pure 28

private def sockaddrToLean (saPtr : UInt64) : BaseIO UInt64 := do
  let fam ← loadU8 saPtr 1
  let pHi ← loadU8 saPtr 2
  let pLo ← loadU8 saPtr 3
  let port : UInt16 := (pHi.toUInt16 <<< 8) ||| pLo.toUInt16
  if fam == 2 then
    let ip4 ← mkIpv4FromBytes (saPtr + 4)
    let inner ← mkSocketAddressInner ip4 port
    allocCtor1 0 inner
  else
    let ip6 ← mkIpv6FromBytes (saPtr + 8)
    let inner ← mkSocketAddressInner ip6 port
    allocCtor1 1 inner

private def copyCstr (strObj : UInt64) : BaseIO UInt64 := do
  let sz ← loadU64 strObj 8 -- includes NUL terminator
  if sz <= 1 then return 0
  let p ← c_malloc sz
  if p == 0 then rt_oom
  let _ ← c_memcpy p (strObj + 32) sz
  pure p

private partial def isSafeAsciiLoop (ptr idx len : UInt64) : BaseIO Bool := do
  if idx >= len then return true
  let c ← loadU8 ptr idx
  let ok :=
    (c >= 97 && c <= 122) || -- a-z
    (c >= 65 && c <= 90)  || -- A-Z
    (c >= 48 && c <= 57)  || -- 0-9
    c == 45 || c == 95 || c == 46 || -- - _ .
    c == 58 || c == 47 || c == 43 || -- : / +
    c == 126 || c == 64 || c == 61 || -- ~ @ =
    c == 44 || c == 37                -- , %
  if !ok then return false
  isSafeAsciiLoop ptr (idx + 1) len

private def isSafeAsciiStr (strObj : UInt64) : BaseIO Bool := do
  let sz ← loadU64 strObj 8
  if sz == 0 then return false
  isSafeAsciiLoop (strObj + 32) 0 (sz - 1)

/-! ## 3. One-Time Subsystem Init & External Class Registration -/

@[export darwin_rt_uv_init_once]
def uvInitOnce : BaseIO Unit := do
  let tCls ← rt_register_external_class (← symAddr "darwin_rt_uv_tcp_fin") 0
  storeU64 (← symAddr "g_darwin_uv_tcp_ext_cls") 0 tCls
  let uCls ← rt_register_external_class (← symAddr "darwin_rt_uv_udp_fin") 0
  storeU64 (← symAddr "g_darwin_uv_udp_ext_cls") 0 uCls
  let tmCls ← rt_register_external_class (← symAddr "darwin_rt_uv_timer_fin") 0
  storeU64 (← symAddr "g_darwin_uv_timer_ext_cls") 0 tmCls

@[always_inline] private def ensureUvInit : BaseIO Unit := do
  let _ ← c_pthread_once (← symAddr "g_darwin_uv_once") (← symAddr "darwin_rt_uv_init_once")
  pure ()

/-! ## 4. IPv4 / IPv6 `pton` and `ntop` -/

@[export lean_uv_pton_v4]
def uvPtonV4 (strObj : UInt64) : BaseIO UInt64 := do
  let sz ← loadU64 strObj 8
  let cptr := strObj + 32
  if sz == 0 || (← c_strlen cptr) != sz - 1 then
    return leanBox0
  let dst ← alloca 16
  let rc ← c_inet_pton 2 cptr dst -- AF_INET = 2
  if rc == 1 then
    optSome (← mkIpv4FromBytes dst)
  else
    pure leanBox0

@[export lean_uv_ntop_v4]
def uvNtopV4 (ipv4Obj : UInt64) : BaseIO UInt64 := do
  let src ← alloca 16
  ipv4ObjToBytes ipv4Obj src
  let dst ← alloca 64
  memZero dst 64
  let r ← c_inet_ntop 2 src dst 64
  if r != 0 then rt_mk_string dst else rt_mk_string (← cstr "0.0.0.0")

@[export lean_uv_pton_v6]
def uvPtonV6 (strObj : UInt64) : BaseIO UInt64 := do
  let sz ← loadU64 strObj 8
  let cptr := strObj + 32
  -- Reject embedded NULs and `%` zone suffixes (IPv6Addr has no zone field, matching Lean 4 uv/net_addr.cpp)
  if sz == 0 || (← c_strlen cptr) != sz - 1 || (← c_strchr cptr 37) != 0 then
    return leanBox0
  let dst ← alloca 16
  let rc ← c_inet_pton 30 cptr dst -- AF_INET6 = 30
  if rc == 1 then
    optSome (← mkIpv6FromBytes dst)
  else
    pure leanBox0

@[export lean_uv_ntop_v6]
def uvNtopV6 (ipv6Obj : UInt64) : BaseIO UInt64 := do
  let src ← alloca 16
  ipv6ObjToBytesLoop ipv6Obj src 0
  let dst ← alloca 64
  memZero dst 64
  let r ← c_inet_ntop 30 src dst 64
  if r != 0 then rt_mk_string dst else rt_mk_string (← cstr "::")

/-! ## 5. Async DNS (`lean_uv_dns_get_info`) -/

private partial def collectAddrInfoLoop (ai arr : UInt64) : BaseIO UInt64 := do
  if ai == 0 then return arr
  let sa ← loadU64 ai 32 -- ai_addr
  let next ← loadU64 ai 40 -- ai_next
  let arr' ←
    if sa != 0 then do
      let fam ← loadU8 sa 1
      if fam == 2 then
        let ip4 ← mkIpv4FromBytes (sa + 4)
        let ipAddr ← allocCtor1 0 ip4
        rt_array_push arr ipAddr
      else if fam == 30 then
        let ip6 ← mkIpv6FromBytes (sa + 8)
        let ipAddr ← allocCtor1 1 ip6
        rt_array_push arr ipAddr
      else
        pure arr
    else
      pure arr
  collectAddrInfoLoop next arr'

-- DnsWork (32 B): +0 hostC, +8 svcC, +16 promise, +24 family (UInt32)
@[export darwin_rt_uv_dns_worker]
def uvDnsWorker (w : UInt64) : BaseIO Unit := do
  let hostC ← loadU64 w 0
  let svcC  ← loadU64 w 8
  let prom  ← loadU64 w 16
  let fam   ← loadU32 w 24
  c_free w
  let hints ← alloca 48
  memZero hints 48
  let aiFam : UInt32 := if fam == 1 then 2 else if fam == 2 then 30 else 0
  storeU32 hints 4 aiFam
  storeU32 hints 8 1 -- SOCK_STREAM (avoids 3x duplicate IPs per host)
  let resPtr ← alloca 8
  storeU64 resPtr 0 0
  let rc ← c_getaddrinfo hostC svcC hints resPtr
  if hostC != 0 then c_free hostC
  if svcC != 0 then c_free svcC
  if rc == 0 then
    let res ← loadU64 resPtr 0
    let a0 ← rt_mk_array leanBox0 leanBox0
    let arr ← collectAddrInfoLoop res a0
    if res != 0 then c_freeaddrinfo res
    rt_promise_resolve (← exceptOk arr) prom
  else
    let msgPtr ← c_gai_strerror rc
    let effMsg ← if msgPtr != 0 then pure msgPtr else cstr "DNS resolution failed"
    let msg ← rt_mk_string effMsg
    let ioe ← rt_mk_err_other rc msg
    rt_promise_resolve (← exceptErr ioe) prom
  leanDec prom

@[export lean_uv_dns_get_info]
def uvDnsGetInfo (hostObj svcObj : UInt64) (family : UInt8) : BaseIO UInt64 := do
  ensureUvInit
  if !(← isSafeAsciiStr hostObj) then
    let msg ← rt_mk_string (← cstr "name is not ASCII")
    return ← ioErr (← rt_mk_err_einval 22 msg)
  if !(← isSafeAsciiStr svcObj) then
    let msg ← rt_mk_string (← cstr "service is not ASCII")
    return ← ioErr (← rt_mk_err_einval 22 msg)
  let hostC ← copyCstr hostObj
  let svcC  ← copyCstr svcObj
  let prom ← mkMtPromise
  let w ← c_malloc 32
  if w == 0 then
    if hostC != 0 then c_free hostC
    if svcC != 0 then c_free svcC
    leanDec prom
    rt_oom
  leanInc prom
  storeU64 w 0 hostC
  storeU64 w 8 svcC
  storeU64 w 16 prom
  storeU32 w 24 family.toUInt32
  let q ← c_dispatch_get_global_queue 0x15 0
  c_dispatch_async_f q w (← symAddr "darwin_rt_uv_dns_worker")
  ioOk prom

/-! ## 6. Cancellable GCD Timers (`lean_uv_timer_{mk,next,stop,cancel,reset}`)

  `TimerCtx` (112 B):
    +0:   pthread_mutex_t lock (64 B)
    +64:  timeoutMs  (UInt64)
    +72:  repeating  (UInt32)
    +76:  state      (UInt32: 0 = initial, 1 = running, 2 = finished)
    +80:  gen        (UInt64)
    +88:  promise    (lean_object*, owned by ctx, 0 if none)
    +96:  timerQueue (dispatch_queue_t, serial)
    +104: activeSrc  (dispatch_source_t, 0 if none; canceled under lock on fire/stop/cancel/reset)

  `TimerSrcCtx` (24 B, owned by the `dispatch_source` until `darwin_rt_uv_timer_cancel`):
    +0:   timerObj   (lean_object*, retained while source is active)
    +8:   src        (dispatch_source_t, released in cancel handler)
    +16:  gen        (UInt64)

  The active dispatch source never holds a reference to `promise`; only `ctx.promise` does,
  so `stop`/`cancel` drops `promise` outside the lock and wakes `Promise.result?` with
  `Option.none` immediately even for long timeouts.
-/

@[export darwin_rt_uv_timer_fin]
def uvTimerFin (ctx : UInt64) : BaseIO Unit := do
  if ctx == 0 then return
  let p ← loadU64 ctx 88
  if p != 0 then leanDec p
  let tq ← loadU64 ctx 96
  if tq != 0 then c_dispatch_release tq
  let _ ← c_pthread_mutex_destroy ctx
  c_free ctx

@[export darwin_rt_uv_timer_cancel]
def uvTimerSrcCancel (sctx : UInt64) : BaseIO Unit := do
  let timerObj ← loadU64 sctx 0
  let src      ← loadU64 sctx 8
  c_free sctx
  if src != 0 then c_dispatch_release src
  leanDec timerObj

@[export darwin_rt_uv_timer_ev]
def uvTimerSrcEv (sctx : UInt64) : BaseIO Unit := do
  let timerObj ← loadU64 sctx 0
  let src      ← loadU64 sctx 8
  let gen      ← loadU64 sctx 16
  let ctx      ← loadU64 timerObj 16
  let _ ← c_pthread_mutex_lock ctx
  let curGen ← loadU64 ctx 80
  let st     ← loadU32 ctx 76
  let rep    ← loadU32 ctx 72
  let curSrc ← loadU64 ctx 104
  let promToResolve ←
    if curGen == gen && st == 1 && curSrc == src then do
      storeU64 ctx 104 0
      c_dispatch_source_cancel src
      let p ← loadU64 ctx 88
      if rep == 0 then do
        storeU32 ctx 76 2 -- finished; keep ctx.promise so future `next` returns it
        if p != 0 then leanInc p
        pure p
      else do
        storeU64 ctx 88 0 -- repeating: move promise out so dropped timers are collectible
        pure p
    else
      pure 0
  let _ ← c_pthread_mutex_unlock ctx
  if promToResolve != 0 then
    rt_promise_resolve leanBox0 promToResolve
    leanDec promToResolve

private def cancelTimerSrcLocked (ctx : UInt64) : BaseIO Unit := do
  let oldSrc ← loadU64 ctx 104
  if oldSrc != 0 then
    storeU64 ctx 104 0
    c_dispatch_source_cancel oldSrc

private def armTimerLocked (ctx timerObj gen timeoutMs : UInt64) : BaseIO Unit := do
  cancelTimerSrcLocked ctx
  let tq ← loadU64 ctx 96
  let stype ← symAddr "_dispatch_source_type_timer"
  let src ← c_dispatch_source_create stype 0 0 tq
  if src == 0 then rt_oom
  let sctx ← c_malloc 24
  if sctx == 0 then
    c_dispatch_release src
    rt_oom
  let clampedMs := if timeoutMs > maxTimerMs then maxTimerMs else timeoutMs
  let whenVal ← c_dispatch_time 0 (clampedMs * 1000000)
  leanInc timerObj
  storeU64 sctx 0 timerObj
  storeU64 sctx 8 src
  storeU64 sctx 16 gen
  storeU64 ctx 104 src
  c_dispatch_set_context src sctx
  c_dispatch_source_set_timer src whenVal dispatchTimeForever 0
  c_dispatch_source_set_event_handler_f src (← symAddr "darwin_rt_uv_timer_ev")
  c_dispatch_source_set_cancel_handler_f src (← symAddr "darwin_rt_uv_timer_cancel")
  c_dispatch_resume src

@[export lean_uv_timer_mk]
def uvTimerMk (timeout : UInt64) (repeating : UInt8) : BaseIO UInt64 := do
  ensureUvInit
  let ctx ← c_calloc 1 112
  if ctx == 0 then rt_oom
  let _ ← c_pthread_mutex_init ctx 0
  let effTimeout := if repeating != 0 && timeout == 0 then 1 else timeout
  let tq ← c_dispatch_queue_create (← cstr "ln.uv.timer") 0
  storeU64 ctx 64 effTimeout
  storeU32 ctx 72 repeating.toUInt32
  storeU32 ctx 76 0
  storeU64 ctx 80 0
  storeU64 ctx 88 0
  storeU64 ctx 96 tq
  storeU64 ctx 104 0
  let obj ← allocExternal (← loadU64 (← symAddr "g_darwin_uv_timer_ext_cls") 0) ctx
  rt_mark_mt obj
  ioOk obj

private def promiseIsDone (p : UInt64) : BaseIO Bool := do
  if p == 0 then return true
  let t ← loadU64 p 16
  if t == 0 then return true
  pure ((← rt_get_task_state t) == 2)

@[export lean_uv_timer_next]
def uvTimerNext (timerObj : UInt64) : BaseIO UInt64 := do
  let ctx ← loadU64 timerObj 16
  let _ ← c_pthread_mutex_lock ctx
  let timeoutMs ← loadU64 ctx 64
  let rep ← loadU32 ctx 72
  let st  ← loadU32 ctx 76
  if rep == 0 then
    if st == 0 then
      let p ← mkMtPromise
      let gen := (← loadU64 ctx 80) + 1
      storeU64 ctx 80 gen
      storeU32 ctx 76 1 -- running
      storeU64 ctx 88 p
      leanInc p
      armTimerLocked ctx timerObj gen timeoutMs
      let _ ← c_pthread_mutex_unlock ctx
      ioOk p
    else
      let oldP ← loadU64 ctx 88
      if oldP != 0 then
        leanInc oldP
        let _ ← c_pthread_mutex_unlock ctx
        ioOk oldP
      else
        -- `stop` dropped the timer's promise; return a fresh unresolved promise (matching Lean 4 uv/timer.cpp)
        let _ ← c_pthread_mutex_unlock ctx
        ioOk (← mkMtPromise)
  else
    if st == 0 then
      let p ← mkMtPromise
      storeU32 ctx 76 1
      storeU64 ctx 88 0
      let _ ← c_pthread_mutex_unlock ctx
      rt_promise_resolve leanBox0 p
      ioOk p
    else if st == 1 then
      let oldP ← loadU64 ctx 88
      let isDone ← promiseIsDone oldP
      if !isDone then
        leanInc oldP
        let _ ← c_pthread_mutex_unlock ctx
        ioOk oldP
      else
        let p ← mkMtPromise
        let gen := (← loadU64 ctx 80) + 1
        storeU64 ctx 80 gen
        storeU64 ctx 88 p
        leanInc p
        armTimerLocked ctx timerObj gen timeoutMs
        let _ ← c_pthread_mutex_unlock ctx
        if oldP != 0 then leanDec oldP
        ioOk p
    else
      let oldP ← loadU64 ctx 88
      if oldP != 0 then
        leanInc oldP
        let _ ← c_pthread_mutex_unlock ctx
        ioOk oldP
      else
        let _ ← c_pthread_mutex_unlock ctx
        ioOk (← mkMtPromise)

@[export lean_uv_timer_stop]
def uvTimerStop (timerObj : UInt64) : BaseIO UInt64 := do
  let ctx ← loadU64 timerObj 16
  let _ ← c_pthread_mutex_lock ctx
  let st ← loadU32 ctx 76
  let oldP ←
    if st == 1 then do
      storeU64 ctx 80 ((← loadU64 ctx 80) + 1)
      storeU32 ctx 76 2
      cancelTimerSrcLocked ctx
      let p ← loadU64 ctx 88
      storeU64 ctx 88 0
      pure p
    else
      pure 0
  let _ ← c_pthread_mutex_unlock ctx
  if oldP != 0 then leanDec oldP
  ioOk leanBox0

@[export lean_uv_timer_cancel]
def uvTimerCancel (timerObj : UInt64) : BaseIO UInt64 := do
  let ctx ← loadU64 timerObj 16
  let _ ← c_pthread_mutex_lock ctx
  let st ← loadU32 ctx 76
  let rep ← loadU32 ctx 72
  let oldP ←
    if st == 1 then do
      storeU64 ctx 80 ((← loadU64 ctx 80) + 1)
      cancelTimerSrcLocked ctx
      if rep == 0 then storeU32 ctx 76 0
      let p ← loadU64 ctx 88
      storeU64 ctx 88 0
      pure p
    else
      pure 0
  let _ ← c_pthread_mutex_unlock ctx
  if oldP != 0 then leanDec oldP
  ioOk leanBox0

@[export lean_uv_timer_reset]
def uvTimerReset (timerObj : UInt64) : BaseIO UInt64 := do
  let ctx ← loadU64 timerObj 16
  let _ ← c_pthread_mutex_lock ctx
  let st ← loadU32 ctx 76
  let p ← loadU64 ctx 88
  if st == 1 && p != 0 then
    if !(← promiseIsDone p) then
      let gen := (← loadU64 ctx 80) + 1
      let timeoutMs ← loadU64 ctx 64
      storeU64 ctx 80 gen
      armTimerLocked ctx timerObj gen timeoutMs
  let _ ← c_pthread_mutex_unlock ctx
  ioOk leanBox0

/-! ## 7. Async TCP (`lean_uv_tcp_*`)

  `TcpCtx` (112 B):
    +0:   pthread_mutex_t lock (64 B)
    +64:  fd            (UInt32, 0xFFFFFFFF = -1)
    +68:  shutdownSent  (UInt32)
    +72:  sendQueue     (dispatch_queue_t, serial)
    +80:  recvQueue     (dispatch_queue_t, serial)
    +88:  recvSrc       (dispatch_source_t, 0 if none; canceled under lock)
    +96:  recvPromise   (lean_object*, borrowed while recvSrc != 0)
    +104: connecting    (UInt32: 0 = idle, 1 = connect in flight)
    +108: reserved      (UInt32)
-/

@[export darwin_rt_uv_tcp_fin]
def uvTcpFin (ctx : UInt64) : BaseIO Unit := do
  if ctx == 0 then return
  let fd ← loadU32 ctx 64
  if fd != 0xFFFFFFFF then
    let _ ← c_close fd
    pure ()
  let sq ← loadU64 ctx 72
  if sq != 0 then c_dispatch_release sq
  let rq ← loadU64 ctx 80
  if rq != 0 then c_dispatch_release rq
  let _ ← c_pthread_mutex_destroy ctx
  c_free ctx

@[export lean_uv_tcp_new]
def uvTcpNew : BaseIO UInt64 := do
  ensureUvInit
  let ctx ← c_calloc 1 112
  if ctx == 0 then rt_oom
  let _ ← c_pthread_mutex_init ctx 0
  storeU32 ctx 64 0xFFFFFFFF
  storeU64 ctx 72 (← c_dispatch_queue_create (← cstr "ln.uv.tcp.send") 0)
  storeU64 ctx 80 (← c_dispatch_queue_create (← cstr "ln.uv.tcp.recv") 0)
  let obj ← allocExternal (← loadU64 (← symAddr "g_darwin_uv_tcp_ext_cls") 0) ctx
  rt_mark_mt obj
  ioOk obj

private partial def waitConnectReadyLoop (fd : UInt32) : BaseIO UInt32 := do
  let pfd ← alloca 8
  storeU32 pfd 0 fd
  storeU16 pfd 4 4 -- POLLOUT
  storeU16 pfd 6 0
  let rc ← c_poll pfd 1 0xFFFFFFFF -- timeout = -1 (infinite)
  if rc == 0xFFFFFFFF then
    let err ← getErrno
    if err == 4 then return ← waitConnectReadyLoop fd -- EINTR
    else return err
  let soErr ← alloca 4
  let soLen ← alloca 4
  storeU32 soErr 0 0
  storeU32 soLen 0 4
  let grc ← c_getsockopt fd 65535 4103 soErr soLen -- SOL_SOCKET, SO_ERROR
  if grc != 0 then getErrno
  else loadU32 soErr 0

-- TcpConnectWork (160 B): +0 sockObj, +8 prom, +16 salen (UInt32), +24 sockaddr_storage[128]
@[export darwin_rt_uv_tcp_connect_cb]
def uvTcpConnectCb (w : UInt64) : BaseIO Unit := do
  let sockObj ← loadU64 w 0
  let prom    ← loadU64 w 8
  let salen   ← loadU32 w 16
  let ss      := w + 24
  let fam     ← loadU8 ss 1
  let ctx     ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let existingFd ← loadU32 ctx 64
  let isShutdown ← loadU32 ctx 68
  let isConn     ← loadU32 ctx 104
  if isShutdown != 0 then
    let _ ← c_pthread_mutex_unlock ctx
    rt_promise_resolve (← exceptErrno 54) prom -- ECONNRESET
  else if isConn != 0 then
    let _ ← c_pthread_mutex_unlock ctx
    rt_promise_resolve (← exceptErrno 37) prom -- EALREADY
  else if existingFd != 0xFFFFFFFF then
    let _ ← c_pthread_mutex_unlock ctx
    rt_promise_resolve (← exceptErrno 56) prom -- EISCONN
  else
    storeU32 ctx 104 1
    let _ ← c_pthread_mutex_unlock ctx
    let fd ← c_socket fam.toUInt32 1 0 -- SOCK_STREAM = 1
    if fd == 0xFFFFFFFF then
      let err ← getErrno
      let _ ← c_pthread_mutex_lock ctx
      storeU32 ctx 104 0
      let _ ← c_pthread_mutex_unlock ctx
      rt_promise_resolve (← exceptErrno err) prom
    else
      setNoSigPipe fd
      let rc ← c_connect fd ss salen
      let connErr ←
        if rc == 0 then
          pure 0
        else do
          let err ← getErrno
          if err == 4 then waitConnectReadyLoop fd -- EINTR: poll POLLOUT + SO_ERROR
          else pure err
      if connErr != 0 then
        let _ ← c_close fd
        let _ ← c_pthread_mutex_lock ctx
        storeU32 ctx 104 0
        let _ ← c_pthread_mutex_unlock ctx
        rt_promise_resolve (← exceptErrno connErr) prom
      else
        let _ ← c_pthread_mutex_lock ctx
        let shutNow ← loadU32 ctx 68
        storeU32 ctx 104 0
        if shutNow != 0 then
          let _ ← c_pthread_mutex_unlock ctx
          let _ ← c_close fd
          rt_promise_resolve (← exceptErrno 54) prom -- ECONNRESET
        else
          storeU32 ctx 64 fd
          let _ ← c_pthread_mutex_unlock ctx
          rt_promise_resolve (← exceptOk leanBox0) prom
  leanDec prom
  leanDec sockObj
  c_free w

@[export lean_uv_tcp_connect]
def uvTcpConnect (sockObj addrObj : UInt64) : BaseIO UInt64 := do
  let prom ← mkMtPromise
  let w ← c_calloc 1 160
  if w == 0 then
    leanDec prom
    rt_oom
  leanInc sockObj
  leanInc prom
  storeU64 w 0 sockObj
  storeU64 w 8 prom
  let salen ← sockAddrLeanToStorage addrObj (w + 24)
  storeU32 w 16 salen
  let q ← c_dispatch_get_global_queue 0x15 0
  c_dispatch_async_f q w (← symAddr "darwin_rt_uv_tcp_connect_cb")
  ioOk prom

private partial def sendAllLoop (fd ptr rem : UInt64) : BaseIO UInt32 := do
  if rem == 0 then return 0
  let n ← c_send fd.toUInt32 ptr rem 0
  if ← slt n 0 then
    let err ← getErrno
    if err == 4 then sendAllLoop fd ptr rem -- EINTR
    else return err
  else if n == 0 then
    return 32 -- EPIPE
  else
    sendAllLoop fd (ptr + n) (rem - n)

private partial def sendArrayLoop (fd arr idx count : UInt64) : BaseIO UInt32 := do
  if idx >= count then return 0
  let ba ← loadU64 arr (24 + idx * 8)
  let sz ← loadU64 ba 8
  let err ← sendAllLoop fd (ba + 24) sz
  if err != 0 then return err
  sendArrayLoop fd arr (idx + 1) count

-- TcpSendWork (24 B): +0 sockObj, +8 dataArr (owned), +16 prom
@[export darwin_rt_uv_tcp_send_cb]
def uvTcpSendCb (w : UInt64) : BaseIO Unit := do
  let sockObj ← loadU64 w 0
  let dataArr ← loadU64 w 8
  let prom    ← loadU64 w 16
  c_free w
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let fd ← loadU32 ctx 64
  let _ ← c_pthread_mutex_unlock ctx
  if fd == 0xFFFFFFFF then
    rt_promise_resolve (← exceptErrno 57) prom -- ENOTCONN
  else
    let count ← loadU64 dataArr 8
    let err ← sendArrayLoop fd.toUInt64 dataArr 0 count
    if err == 0 then
      rt_promise_resolve (← exceptOk leanBox0) prom
    else
      rt_promise_resolve (← exceptErrno err) prom
  leanDec dataArr
  leanDec prom
  leanDec sockObj

@[export lean_uv_tcp_send]
def uvTcpSend (sockObj dataArr : UInt64) : BaseIO UInt64 := do
  let count ← loadU64 dataArr 8
  if count == 0 then
    leanDec dataArr
    let prom ← mkMtPromise
    rt_promise_resolve (← exceptOk leanBox0) prom
    return ← ioOk prom
  rt_mark_mt dataArr
  let prom ← mkMtPromise
  let w ← c_malloc 24
  if w == 0 then
    leanDec dataArr
    leanDec prom
    rt_oom
  leanInc sockObj
  leanInc prom
  storeU64 w 0 sockObj
  storeU64 w 8 dataArr
  storeU64 w 16 prom
  let ctx ← loadU64 sockObj 16
  let sq ← loadU64 ctx 72
  c_dispatch_async_f sq w (← symAddr "darwin_rt_uv_tcp_send_cb")
  ioOk prom

-- TcpRecvCtx (32 B): +0 sockObj, +8 src, +16 prom, +24 cap
@[export darwin_rt_uv_tcp_recv_cancel]
def uvTcpRecvCancel (rctx : UInt64) : BaseIO Unit := do
  let sockObj ← loadU64 rctx 0
  let src     ← loadU64 rctx 8
  let prom    ← loadU64 rctx 16
  c_free rctx
  if src != 0 then c_dispatch_release src
  leanDec prom
  leanDec sockObj

@[export darwin_rt_uv_tcp_recv_ev]
def uvTcpRecvEv (rctx : UInt64) : BaseIO Unit := do
  let sockObj ← loadU64 rctx 0
  let src     ← loadU64 rctx 8
  let prom    ← loadU64 rctx 16
  let cap     ← loadU64 rctx 24
  let ctx     ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let curSrc ← loadU64 ctx 88
  let fd ← loadU32 ctx 64
  let _ ← c_pthread_mutex_unlock ctx
  if curSrc != src || fd == 0xFFFFFFFF then return
  let tmp ← c_malloc cap
  if tmp == 0 then rt_oom
  let n ← c_recv fd tmp cap 0x80 -- MSG_DONTWAIT
  if ← slt n 0 then
    let err ← getErrno
    c_free tmp
    if err == 35 || err == 4 then return -- EAGAIN / EINTR: wait for next kqueue tick
    let _ ← c_pthread_mutex_lock ctx
    let stillActive := (← loadU64 ctx 88) == src
    if stillActive then
      storeU64 ctx 88 0
      storeU64 ctx 96 0
      c_dispatch_source_cancel src
    let _ ← c_pthread_mutex_unlock ctx
    if stillActive then
      rt_promise_resolve (← exceptErrno err) prom
    return
  let _ ← c_pthread_mutex_lock ctx
  let stillActive := (← loadU64 ctx 88) == src
  if stillActive then
    storeU64 ctx 88 0
    storeU64 ctx 96 0
    c_dispatch_source_cancel src
  let _ ← c_pthread_mutex_unlock ctx
  if !stillActive then
    c_free tmp
    return
  if n == 0 then
    c_free tmp
    -- EOF: Except.ok Option.none
    rt_promise_resolve (← exceptOk leanBox0) prom
  else
    let ba ← allocByteArray n
    let _ ← c_memcpy (ba + 24) tmp n
    storeU64 ba 8 n
    c_free tmp
    -- Data: Except.ok (Option.some ba)
    rt_promise_resolve (← exceptOk (← optSome ba)) prom

@[export lean_uv_tcp_recv]
def uvTcpRecv (sockObj size : UInt64) : BaseIO UInt64 := do
  if size == 0 || size >= maxRecvBufSize then
    return ← ioErrno 22 -- EINVAL
  let cap := if size > 65536 then 65536 else size
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let existingSrc ← loadU64 ctx 88
  if existingSrc != 0 then
    let _ ← c_pthread_mutex_unlock ctx
    return ← ioErrno 37 -- EALREADY
  let fd ← loadU32 ctx 64
  let rq ← loadU64 ctx 80
  if fd == 0xFFFFFFFF then
    let _ ← c_pthread_mutex_unlock ctx
    let prom ← mkMtPromise
    rt_promise_resolve (← exceptOk leanBox0) prom
    return ← ioOk prom
  let stype ← symAddr "_dispatch_source_type_read"
  let src ← c_dispatch_source_create stype fd.toUInt64 0 rq
  if src == 0 then
    let _ ← c_pthread_mutex_unlock ctx
    return ← ioErrno 12 -- ENOMEM
  let rctx ← c_malloc 32
  if rctx == 0 then
    let _ ← c_pthread_mutex_unlock ctx
    c_dispatch_release src
    rt_oom
  let prom ← mkMtPromise
  leanInc sockObj
  leanInc prom
  storeU64 rctx 0 sockObj
  storeU64 rctx 8 src
  storeU64 rctx 16 prom
  storeU64 rctx 24 cap
  storeU64 ctx 88 src
  storeU64 ctx 96 prom
  c_dispatch_set_context src rctx
  c_dispatch_source_set_event_handler_f src (← symAddr "darwin_rt_uv_tcp_recv_ev")
  c_dispatch_source_set_cancel_handler_f src (← symAddr "darwin_rt_uv_tcp_recv_cancel")
  c_dispatch_resume src
  let _ ← c_pthread_mutex_unlock ctx
  ioOk prom

@[export lean_uv_tcp_cancel_recv]
def uvTcpCancelRecv (sockObj : UInt64) : BaseIO UInt64 := do
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let src ← loadU64 ctx 88
  if src != 0 then
    storeU64 ctx 88 0
    storeU64 ctx 96 0
    c_dispatch_source_cancel src
  let _ ← c_pthread_mutex_unlock ctx
  ioOk leanBox0

-- TcpShutdownWork (16 B): +0 sockObj, +8 prom
@[export darwin_rt_uv_tcp_shutdown_cb]
def uvTcpShutdownCb (w : UInt64) : BaseIO Unit := do
  let sockObj ← loadU64 w 0
  let prom    ← loadU64 w 8
  c_free w
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let fd ← loadU32 ctx 64
  storeU32 ctx 68 1
  let _ ← c_pthread_mutex_unlock ctx
  if fd != 0xFFFFFFFF then
    let _ ← c_shutdown fd 1 -- SHUT_WR = 1
    pure ()
  rt_promise_resolve (← exceptOk leanBox0) prom
  leanDec prom
  leanDec sockObj

@[export lean_uv_tcp_shutdown]
def uvTcpShutdown (sockObj : UInt64) : BaseIO UInt64 := do
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let alreadyShut ← loadU32 ctx 68
  if alreadyShut != 0 then
    let _ ← c_pthread_mutex_unlock ctx
    let msg ← rt_mk_string (← cstr "shutdown already requested")
    return ← ioErr (← rt_mk_err_other 37 msg) -- EALREADY
  storeU32 ctx 68 1
  let sq ← loadU64 ctx 72
  let _ ← c_pthread_mutex_unlock ctx
  let prom ← mkMtPromise
  let w ← c_malloc 16
  if w == 0 then
    leanDec prom
    rt_oom
  leanInc sockObj
  leanInc prom
  storeU64 w 0 sockObj
  storeU64 w 8 prom
  c_dispatch_async_f sq w (← symAddr "darwin_rt_uv_tcp_shutdown_cb")
  ioOk prom

@[export lean_uv_tcp_nodelay]
def uvTcpNoDelay (sockObj : UInt64) : BaseIO UInt64 := do
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let fd ← loadU32 ctx 64
  let _ ← c_pthread_mutex_unlock ctx
  if fd != 0xFFFFFFFF then
    let one ← alloca 4
    storeU32 one 0 1
    let _ ← c_setsockopt fd 6 1 one 4 -- IPPROTO_TCP=6, TCP_NODELAY=1
    pure ()
  ioOk leanBox0

@[export lean_uv_tcp_getsockname]
def uvTcpGetSockName (sockObj : UInt64) : BaseIO UInt64 := do
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let fd ← loadU32 ctx 64
  let _ ← c_pthread_mutex_unlock ctx
  if fd == 0xFFFFFFFF then return ← ioErrno 57
  let ss ← alloca 128
  memZero ss 128
  let lenPtr ← alloca 4
  storeU32 lenPtr 0 128
  let rc ← c_getsockname fd ss lenPtr
  if rc != 0 then return ← ioErrno (← getErrno)
  ioOk (← sockaddrToLean ss)

@[export lean_uv_tcp_getpeername]
def uvTcpGetPeerName (sockObj : UInt64) : BaseIO UInt64 := do
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let fd ← loadU32 ctx 64
  let _ ← c_pthread_mutex_unlock ctx
  if fd == 0xFFFFFFFF then return ← ioErrno 57
  let ss ← alloca 128
  memZero ss 128
  let lenPtr ← alloca 4
  storeU32 lenPtr 0 128
  let rc ← c_getpeername fd ss lenPtr
  if rc != 0 then return ← ioErrno (← getErrno)
  ioOk (← sockaddrToLean ss)

/-! ## 8. Async UDP (`lean_uv_udp_*`)

  `UdpCtx` (96 B):
    +0:  pthread_mutex_t lock (64 B)
    +64: fd          (UInt32, 0xFFFFFFFF = -1)
    +68: family      (UInt32)
    +72: recvQueue   (dispatch_queue_t, serial)
    +80: recvSrc     (dispatch_source_t, 0 if none; canceled under lock)
    +88: recvPromise (lean_object*, borrowed while recvSrc != 0)
-/

@[export darwin_rt_uv_udp_fin]
def uvUdpFin (ctx : UInt64) : BaseIO Unit := do
  if ctx == 0 then return
  let fd ← loadU32 ctx 64
  if fd != 0xFFFFFFFF then
    let _ ← c_close fd
    pure ()
  let rq ← loadU64 ctx 72
  if rq != 0 then c_dispatch_release rq
  let _ ← c_pthread_mutex_destroy ctx
  c_free ctx

@[export lean_uv_udp_new]
def uvUdpNew : BaseIO UInt64 := do
  ensureUvInit
  let ctx ← c_calloc 1 96
  if ctx == 0 then rt_oom
  let _ ← c_pthread_mutex_init ctx 0
  storeU32 ctx 64 0xFFFFFFFF
  storeU64 ctx 72 (← c_dispatch_queue_create (← cstr "ln.uv.udp.recv") 0)
  let obj ← allocExternal (← loadU64 (← symAddr "g_darwin_uv_udp_ext_cls") 0) ctx
  rt_mark_mt obj
  ioOk obj

private def ensureUdpFdLocked (ctx : UInt64) (fam : UInt32) : BaseIO UInt32 := do
  let fd ← loadU32 ctx 64
  if fd != 0xFFFFFFFF then return fd
  let effFam := if fam == 0 then 2 else fam
  let newFd ← c_socket effFam 2 0 -- SOCK_DGRAM = 2
  if newFd == 0xFFFFFFFF then return 0xFFFFFFFF
  setNoSigPipe newFd
  storeU32 ctx 64 newFd
  storeU32 ctx 68 effFam
  pure newFd

@[export lean_uv_udp_bind]
def uvUdpBind (sockObj addrObj : UInt64) : BaseIO UInt64 := do
  let ss ← alloca 128
  let salen ← sockAddrLeanToStorage addrObj ss
  let fam ← loadU8 ss 1
  let pHi ← loadU8 ss 2
  let pLo ← loadU8 ss 3
  let hasPort := (pHi != 0) || (pLo != 0)
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let fd ← ensureUdpFdLocked ctx fam.toUInt32
  let _ ← c_pthread_mutex_unlock ctx
  if fd == 0xFFFFFFFF then return ← ioErrno (← getErrno)
  if hasPort then
    let one ← alloca 4
    storeU32 one 0 1
    let _ ← c_setsockopt fd 65535 4 one 4 -- SO_REUSEADDR only for explicit non-zero port
    pure ()
  let rc ← c_bind fd ss salen
  if rc != 0 then return ← ioErrno (← getErrno)
  ioOk leanBox0

@[export lean_uv_udp_connect]
def uvUdpConnect (sockObj addrObj : UInt64) : BaseIO UInt64 := do
  let ss ← alloca 128
  let salen ← sockAddrLeanToStorage addrObj ss
  let fam ← loadU8 ss 1
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let fd ← ensureUdpFdLocked ctx fam.toUInt32
  let _ ← c_pthread_mutex_unlock ctx
  if fd == 0xFFFFFFFF then return ← ioErrno (← getErrno)
  let rc ← c_connect fd ss salen
  if rc != 0 then return ← ioErrno (← getErrno)
  ioOk leanBox0

@[export lean_uv_udp_getsockname]
def uvUdpGetSockName (sockObj : UInt64) : BaseIO UInt64 := do
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let fd ← loadU32 ctx 64
  let _ ← c_pthread_mutex_unlock ctx
  if fd == 0xFFFFFFFF then return ← ioErrno 22 -- EINVAL
  let ss ← alloca 128
  memZero ss 128
  let lenPtr ← alloca 4
  storeU32 lenPtr 0 128
  let rc ← c_getsockname fd ss lenPtr
  if rc != 0 then return ← ioErrno (← getErrno)
  ioOk (← sockaddrToLean ss)

@[export lean_uv_udp_getpeername]
def uvUdpGetPeerName (sockObj : UInt64) : BaseIO UInt64 := do
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let fd ← loadU32 ctx 64
  let _ ← c_pthread_mutex_unlock ctx
  if fd == 0xFFFFFFFF then return ← ioErrno 57
  let ss ← alloca 128
  memZero ss 128
  let lenPtr ← alloca 4
  storeU32 lenPtr 0 128
  let rc ← c_getpeername fd ss lenPtr
  if rc != 0 then return ← ioErrno (← getErrno)
  ioOk (← sockaddrToLean ss)

private partial def totalBytesLoop (arr idx count acc : UInt64) : BaseIO UInt64 := do
  if idx >= count then return acc
  let ba ← loadU64 arr (24 + idx * 8)
  let sz ← loadU64 ba 8
  totalBytesLoop arr (idx + 1) count (acc + sz)

private partial def copyBytesLoop (arr idx count dst off : UInt64) : BaseIO Unit := do
  if idx >= count then return
  let ba ← loadU64 arr (24 + idx * 8)
  let sz ← loadU64 ba 8
  if sz > 0 then
    let _ ← c_memcpy (dst + off) (ba + 24) sz
    pure ()
  copyBytesLoop arr (idx + 1) count dst (off + sz)

private partial def udpSendLoop (fd flat tot : UInt64) (hasAddr salen : UInt32) (ss : UInt64) : BaseIO UInt32 := do
  let n ←
    if hasAddr != 0 then
      c_sendto fd.toUInt32 flat tot 0 ss salen
    else
      c_send fd.toUInt32 flat tot 0
  if ← slt n 0 then
    let err ← getErrno
    if err == 4 then udpSendLoop fd flat tot hasAddr salen ss -- EINTR
    else return err
  else
    return 0

-- UdpSendWork (168 B): +0 sockObj, +8 dataArr, +16 prom, +24 hasAddr (UInt32), +28 salen (UInt32), +32 ss[128]
@[export darwin_rt_uv_udp_send_cb]
def uvUdpSendCb (w : UInt64) : BaseIO Unit := do
  let sockObj ← loadU64 w 0
  let dataArr ← loadU64 w 8
  let prom    ← loadU64 w 16
  let hasAddr ← loadU32 w 24
  let salen   ← loadU32 w 28
  let ss      := w + 32
  let ctx     ← loadU64 sockObj 16
  let fam : UInt32 ← if hasAddr != 0 then do pure (← loadU8 ss 1).toUInt32 else pure 2
  let _ ← c_pthread_mutex_lock ctx
  let fd ← ensureUdpFdLocked ctx fam
  let _ ← c_pthread_mutex_unlock ctx
  if fd == 0xFFFFFFFF then
    let err ← getErrno
    rt_promise_resolve (← exceptErrno err) prom
  else
    let count ← loadU64 dataArr 8
    let tot ← totalBytesLoop dataArr 0 count 0
    let flat ← if tot > 0 then c_malloc tot else c_malloc 1
    if flat == 0 then rt_oom
    copyBytesLoop dataArr 0 count flat 0
    let err ← udpSendLoop fd.toUInt64 flat tot hasAddr salen ss
    c_free flat
    if err != 0 then
      rt_promise_resolve (← exceptErrno err) prom
    else
      rt_promise_resolve (← exceptOk leanBox0) prom
  leanDec dataArr
  leanDec prom
  leanDec sockObj
  c_free w

@[export lean_uv_udp_send]
def uvUdpSend (sockObj dataArr optAddr : UInt64) : BaseIO UInt64 := do
  let count ← loadU64 dataArr 8
  if count == 0 then
    leanDec dataArr
    let prom ← mkMtPromise
    rt_promise_resolve (← exceptOk leanBox0) prom
    return ← ioOk prom
  rt_mark_mt dataArr
  let prom ← mkMtPromise
  let w ← c_calloc 1 168
  if w == 0 then
    leanDec dataArr
    leanDec prom
    rt_oom
  leanInc sockObj
  leanInc prom
  storeU64 w 0 sockObj
  storeU64 w 8 dataArr
  storeU64 w 16 prom
  if optAddr != 0 && !isScalar optAddr then
    let saObj ← loadU64 optAddr 8
    let salen ← sockAddrLeanToStorage saObj (w + 32)
    storeU32 w 24 1
    storeU32 w 28 salen
  let q ← c_dispatch_get_global_queue 0x15 0
  c_dispatch_async_f q w (← symAddr "darwin_rt_uv_udp_send_cb")
  ioOk prom

-- UdpRecvCtx (32 B): +0 sockObj, +8 src, +16 prom, +24 cap
@[export darwin_rt_uv_udp_recv_cancel]
def uvUdpRecvCancel (rctx : UInt64) : BaseIO Unit := do
  let sockObj ← loadU64 rctx 0
  let src     ← loadU64 rctx 8
  let prom    ← loadU64 rctx 16
  c_free rctx
  if src != 0 then c_dispatch_release src
  leanDec prom
  leanDec sockObj

@[export darwin_rt_uv_udp_recv_ev]
def uvUdpRecvEv (rctx : UInt64) : BaseIO Unit := do
  let sockObj ← loadU64 rctx 0
  let src     ← loadU64 rctx 8
  let prom    ← loadU64 rctx 16
  let cap     ← loadU64 rctx 24
  let ctx     ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let curSrc ← loadU64 ctx 80
  let fd ← loadU32 ctx 64
  let _ ← c_pthread_mutex_unlock ctx
  if curSrc != src || fd == 0xFFFFFFFF then return
  let tmp ← c_malloc cap
  if tmp == 0 then rt_oom
  let ss ← alloca 128
  memZero ss 128
  let lenPtr ← alloca 4
  storeU32 lenPtr 0 128
  let n ← c_recvfrom fd tmp cap 0x80 ss lenPtr -- MSG_DONTWAIT
  if ← slt n 0 then
    let err ← getErrno
    c_free tmp
    if err == 35 || err == 4 then return -- EAGAIN / EINTR
    let _ ← c_pthread_mutex_lock ctx
    let stillActive := (← loadU64 ctx 80) == src
    if stillActive then
      storeU64 ctx 80 0
      storeU64 ctx 88 0
      c_dispatch_source_cancel src
    let _ ← c_pthread_mutex_unlock ctx
    if stillActive then
      rt_promise_resolve (← exceptErrno err) prom
    return
  let _ ← c_pthread_mutex_lock ctx
  let stillActive := (← loadU64 ctx 80) == src
  if stillActive then
    storeU64 ctx 80 0
    storeU64 ctx 88 0
    c_dispatch_source_cancel src
  let _ ← c_pthread_mutex_unlock ctx
  if !stillActive then
    c_free tmp
    return
  let ba ← allocByteArray n
  if n > 0 then
    let _ ← c_memcpy (ba + 24) tmp n
    pure ()
  storeU64 ba 8 n
  c_free tmp
  let gotLen ← loadU32 lenPtr 0
  let fam ← loadU8 ss 1
  let optSa ←
    if gotLen > 0 && (fam == 2 || fam == 30) then
      optSome (← sockaddrToLean ss)
    else
      pure leanBox0
  let pair ← allocCtor2 0 ba optSa
  rt_promise_resolve (← exceptOk pair) prom

private def bindUdpAnyV4 (fd : UInt32) : BaseIO Unit := do
  let ss ← alloca 16
  memZero ss 16
  storeU8 ss 0 16
  storeU8 ss 1 2 -- AF_INET
  let _ ← c_bind fd ss 16
  pure ()

@[export lean_uv_udp_recv]
def uvUdpRecv (sockObj size : UInt64) : BaseIO UInt64 := do
  if size == 0 || size >= maxRecvBufSize then
    return ← ioErrno 22 -- EINVAL
  let cap := if size > 65536 then 65536 else size
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let existingSrc ← loadU64 ctx 80
  if existingSrc != 0 then
    let _ ← c_pthread_mutex_unlock ctx
    return ← ioErrno 37 -- EALREADY
  let hadFd := (← loadU32 ctx 64) != 0xFFFFFFFF
  let fd ← ensureUdpFdLocked ctx 2
  let rq ← loadU64 ctx 72
  if fd == 0xFFFFFFFF then
    let err ← getErrno
    let _ ← c_pthread_mutex_unlock ctx
    let prom ← mkMtPromise
    rt_promise_resolve (← exceptErrno err) prom
    return ← ioOk prom
  if !hadFd then
    -- Auto-bind unbound UDP socket to 0.0.0.0:0 (matching Lean 4 UDP.Socket.recv docs)
    bindUdpAnyV4 fd
  let stype ← symAddr "_dispatch_source_type_read"
  let src ← c_dispatch_source_create stype fd.toUInt64 0 rq
  if src == 0 then
    let _ ← c_pthread_mutex_unlock ctx
    return ← ioErrno 12 -- ENOMEM
  let rctx ← c_malloc 32
  if rctx == 0 then
    let _ ← c_pthread_mutex_unlock ctx
    c_dispatch_release src
    rt_oom
  let prom ← mkMtPromise
  leanInc sockObj
  leanInc prom
  storeU64 rctx 0 sockObj
  storeU64 rctx 8 src
  storeU64 rctx 16 prom
  storeU64 rctx 24 cap
  storeU64 ctx 80 src
  storeU64 ctx 88 prom
  c_dispatch_set_context src rctx
  c_dispatch_source_set_event_handler_f src (← symAddr "darwin_rt_uv_udp_recv_ev")
  c_dispatch_source_set_cancel_handler_f src (← symAddr "darwin_rt_uv_udp_recv_cancel")
  c_dispatch_resume src
  let _ ← c_pthread_mutex_unlock ctx
  ioOk prom

@[export lean_uv_udp_cancel_recv]
def uvUdpCancelRecv (sockObj : UInt64) : BaseIO UInt64 := do
  let ctx ← loadU64 sockObj 16
  let _ ← c_pthread_mutex_lock ctx
  let src ← loadU64 ctx 80
  if src != 0 then
    storeU64 ctx 80 0
    storeU64 ctx 88 0
    c_dispatch_source_cancel src
  let _ ← c_pthread_mutex_unlock ctx
  ioOk leanBox0

end LeanNativeObjC.DarwinRt.UvNet
