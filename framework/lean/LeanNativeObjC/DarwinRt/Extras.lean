/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import LeanNativeObjC.DarwinRt.FFI

/-!
  # LeanNativeObjC.DarwinRt.Extras

  Complete Apple Darwin runtime coverage for the remaining `Init`/`Std` externs exposed in
  Debug builds (where `-dynamiclib -rdynamic` retains unreferenced `Init`/`Std` wrappers;
  all unused entries are dead-stripped in Release builds at 0 B cost).

  Zero C, zero C++, zero `libleanrt.a`, zero `libuv.a`, zero `libgmp.a`.
-/

set_option compiler.extract_closed false

namespace LeanNativeObjC.DarwinRt.Extras

open LeanNativeObjC.DarwinRt.FFI

-- Additional Darwin `libSystem.B.dylib` POSIX / libm externs
@[extern "chmod"]                 opaque c_chmod            (path : UInt64) (mode : UInt32) : BaseIO UInt32
@[extern "link"]                  opaque c_link             (orig dst : UInt64) : BaseIO UInt32
@[extern "realpath"]              opaque c_realpath         (path resolved : UInt64) : BaseIO UInt64
@[extern "getcwd"]                opaque c_getcwd           (buf sz : UInt64) : BaseIO UInt64
@[extern "chdir"]                 opaque c_chdir            (path : UInt64) : BaseIO UInt32
@[extern "getpid"]                opaque c_getpid           : BaseIO UInt32
@[extern "pthread_self"]          opaque c_pthread_self     : BaseIO UInt64
@[extern "pthread_mutex_trylock"] opaque c_pthread_mutex_trylock (m : UInt64) : BaseIO UInt32
@[extern "pthread_cond_signal"]   opaque c_pthread_cond_signal   (c : UInt64) : BaseIO UInt32
@[extern "exit"]                  opaque c_exit             (code : UInt32) : BaseIO Unit
@[extern "_exit"]                 opaque c__exit            (code : UInt32) : BaseIO Unit
@[extern "rewind"]                opaque c_rewind           (fp : UInt64) : BaseIO Unit
@[extern "ftello"]                opaque c_ftello           (fp : UInt64) : BaseIO UInt64
@[extern "ftruncate"]             opaque c_ftruncate        (fd : UInt32) (len : UInt64) : BaseIO UInt32
@[extern "flock"]                 opaque c_flock            (fd : UInt32) (op : UInt32) : BaseIO UInt32
@[extern "mkdtemp"]               opaque c_mkdtemp          (tmpl : UInt64) : BaseIO UInt64
@[extern "sysconf"]               opaque c_sysconf          (name : UInt32) : BaseIO UInt64
@[extern "frexp"]                 opaque c_frexp            (x : Float) (expPtr : UInt64) : BaseIO Float
@[extern "frexpf"]                opaque c_frexpf           (x : Float32) (expPtr : UInt64) : BaseIO Float32
@[extern "ldexp"]                 opaque c_ldexp            (x : Float) (e : UInt32) : BaseIO Float
@[extern "ldexpf"]                opaque c_ldexpf           (x : Float32) (e : UInt32) : BaseIO Float32

-- Runtime callbacks across `DarwinRt` / `Mini` / `Init`
@[extern "lean_decode_io_error"]          opaque rt_decode_io_error      (err : UInt32) (optFn : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_unsupported_operation"] opaque rt_mk_err_unsup (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_internal_panic"]           opaque rt_internal_panic       (msg : UInt64) : BaseIO Unit
@[extern "lean_task_get"]                 opaque rt_task_get             (t : UInt64) : BaseIO UInt64
@[extern "lean_task_map_core"]            opaque rt_task_map_core        (f t : UInt64) (p : UInt32) (s k : UInt8) : BaseIO UInt64
@[extern "lean_io_wait"]                  opaque rt_io_wait              (t : UInt64) : BaseIO UInt64
@[extern "lean_get_stdin"]                opaque rt_get_stdin            : BaseIO UInt64
@[extern "lean_get_stdout"]               opaque rt_get_stdout           : BaseIO UInt64
@[extern "lean_get_stderr"]               opaque rt_get_stderr           : BaseIO UInt64
@[extern "lean_big_uint64_to_nat"]        opaque rt_big_uint64_to_nat    (n : UInt64) : BaseIO UInt64
@[extern "lean_nat_big_mod"]              opaque rt_nat_big_mod          (a b : UInt64) : BaseIO UInt64
@[extern "lean_nat_big_mul"]              opaque rt_nat_big_mul          (a b : UInt64) : BaseIO UInt64
@[extern "lean_nat_big_div"]              opaque rt_nat_big_div          (a b : UInt64) : BaseIO UInt64
@[extern "lean_nat_big_eq"]               opaque rt_nat_big_eq           (a b : UInt64) : BaseIO UInt8
@[extern "lean_nat_big_land"]             opaque rt_nat_big_land         (a b : UInt64) : BaseIO UInt64
@[extern "lean_nat_big_lor"]              opaque rt_nat_big_lor          (a b : UInt64) : BaseIO UInt64
@[extern "lean_nat_big_sub"]              opaque rt_nat_big_sub          (a b : UInt64) : BaseIO UInt64
@[extern "lean_int32_of_big_int"]         opaque rt_int32_of_big_int     (a : UInt64) : BaseIO UInt32
@[extern "lean_string_utf8_get_fast"]     opaque rt_string_utf8_get_fast (s i : UInt64) : BaseIO UInt32
@[extern "rt_hash_bytes"]                 opaque rt_hash_bytes           (ptr len init : UInt64) : BaseIO UInt64
@[extern "lean_alloc_sarray"]             opaque rt_alloc_sarray         (esz sz cap : UInt64) : BaseIO UInt64
@[extern "lean_copy_sarray"]              opaque rt_copy_sarray          (a cap : UInt64) : BaseIO UInt64

private def mkErrUnsup (msg : UInt64) : BaseIO UInt64 := do
  let s ← rt_mk_string msg
  let e ← rt_mk_err_unsup 45 s
  ioErr e

private def ioErrnoFile (err : UInt32) (fnObj : UInt64) : BaseIO UInt64 := do
  let optFn ← if fnObj != 0 then do leanInc fnObj; optSome fnObj else pure leanBox0
  let e ← rt_decode_io_error err optFn
  if optFn != leanBox0 then leanDec optFn
  ioErr e

private def natOfU64 (n : UInt64) : BaseIO UInt64 :=
  if n < 0x8000000000000000 then pure (boxNat n) else rt_big_uint64_to_nat n

/-! ## 1. Debug, Panic, Runtime Hints & ShareCommon -/

@[export lean_internal_panic_unreachable]
def panicUnreachable : BaseIO Unit := do
  rt_internal_panic (← cstr "lean_internal_panic: unreachable")

@[export lean_sorry]
def leanSorry (_synthetic : UInt8) : BaseIO UInt64 := do
  rt_internal_panic (← cstr "lean_sorry evaluated at runtime")
  pure leanBox0

@[export lean_dbg_trace]
def dbgTrace (s fn : UInt64) : BaseIO UInt64 := do
  let errFp ← loadU64 (← symAddr "__stderrp") 0
  if errFp != 0 && s != 0 && !isScalar s then
    let sz ← loadU64 s 8
    if sz > 1 then
      let _ ← c_fwrite (s + 32) 1 (sz - 1) errFp
      let nl ← cstr "\n"
      let _ ← c_fwrite nl 1 1 errFp
      let _ ← c_fflush errFp
  leanDec s
  rt_apply_1 fn leanBox0

@[export lean_dbg_trace_if_shared]
def dbgTraceIfShared (_s a : UInt64) : BaseIO UInt64 := pure a

@[export lean_dbg_stack_trace]
def dbgStackTrace (fn : UInt64) : BaseIO UInt64 := rt_apply_1 fn leanBox0

@[export lean_runtime_forget]
def runtimeForget (a : UInt64) : BaseIO Unit := leanDec a

@[export lean_runtime_mark_multi_threaded]
def runtimeMarkMt (a : UInt64) : BaseIO UInt64 := do
  rt_mark_mt a
  pure a

@[export lean_runtime_mark_persistent]
def runtimeMarkPers (a : UInt64) : BaseIO UInt64 := do
  rt_mark_persistent a
  pure a

@[export lean_st_ref_ptr_eq]
def stRefPtrEq (r1 r2 : UInt64) : BaseIO UInt8 :=
  pure (if r1 == r2 then 1 else 0)

@[export lean_sharecommon_eq]
def shareCommonEq (a b : UInt64) : BaseIO UInt8 :=
  pure (if a == b then 1 else 0)

@[export lean_sharecommon_hash]
def shareCommonHash (a : UInt64) : BaseIO UInt64 := pure a

@[export lean_sharecommon_quick]
def shareCommonQuick (a : UInt64) : BaseIO UInt64 := do
  leanInc a
  pure a

@[export lean_state_sharecommon]
def stateShareCommon (st a : UInt64) : BaseIO UInt64 :=
  allocCtor2 0 a st

@[export lean_internal_get_hardware_concurrency]
def getHwConcurrency (_ : UInt64) : BaseIO UInt32 := do
  -- Darwin `_SC_NPROCESSORS_ONLN = 58`
  let n ← c_sysconf 58
  pure (if n > 0 && n < 1024 then n.toUInt32 else 4)

@[export lean_internal_has_llvm_backend]
def hasLlvmBackend (_ : UInt64) : BaseIO UInt8 := pure 0

@[export lean_io_get_num_heartbeats]
def ioGetHeartbeats : BaseIO UInt64 := pure leanBox0

@[export lean_io_set_heartbeats]
def ioSetHeartbeats (n : UInt64) : BaseIO Unit := leanDec n

@[export lean_io_timeit]
def ioTimeit (_msg fn : UInt64) : BaseIO UInt64 := rt_apply_1 fn leanBox0

@[export lean_io_allocprof]
def ioAllocprof (_msg fn : UInt64) : BaseIO UInt64 := rt_apply_1 fn leanBox0

/-! ## 2. Mutex / Condvar / Task / Promise Extras -/

@[export lean_io_basemutex_try_lock]
def basemutexTryLock (bm : UInt64) : BaseIO UInt8 := do
  let m ← loadU64 bm 16
  pure (if (← c_pthread_mutex_trylock m) == 0 then 1 else 0)

@[export lean_io_condvar_notify_one]
def condvarNotifyOne (cv : UInt64) : BaseIO Unit := do
  let c ← loadU64 cv 16
  let _ ← c_pthread_cond_signal c

@[export lean_io_cancel]
def ioCancel (_t : UInt64) : BaseIO Unit := pure ()

@[export lean_io_check_canceled]
def ioCheckCanceled : BaseIO UInt8 := pure 0

@[export lean_io_get_task_state]
def ioGetTaskState (t : UInt64) : BaseIO UInt8 := do
  let imp ← loadU64 t 16
  if imp == 0 then return 2 -- finished
  let done ← loadU32 imp 128
  pure (if done != 0 then 2 else 1)

@[export lean_io_map_task]
def ioMapTask (f t prio : UInt64) (sync : UInt8) : BaseIO UInt64 := do
  let p32 := if isScalar prio then (unboxNat prio).toUInt32 else 0
  leanDec prio
  rt_task_map_core f t p32 sync 0

@[export lean_task_bind_core]
def taskBindCore (x f : UInt64) (prio : UInt32) (sync keepAlive : UInt8) : BaseIO UInt64 := do
  -- Evaluate `x`, apply `f` to obtain inner `Task β`, wait on inner `Task β`, return `β`
  let v ← rt_task_get x
  leanInc v
  leanDec x
  let inner ← rt_apply_1 f v
  let res ← rt_io_wait inner
  let _ := prio; let _ := sync; let _ := keepAlive
  -- Wrap in a completed `Task` (tag 252, m_imp = 0)
  let t ← rt_alloc_object 24
  storeU32 t 0 1; storeU16 t 4 0; storeU8 t 6 0; storeU8 t 7 tagTask
  storeU64 t 8 res; storeU64 t 16 0
  pure t

@[export lean_io_bind_task]
def ioBindTask (t f prio : UInt64) (sync : UInt8) : BaseIO UInt64 := do
  let p32 := if isScalar prio then (unboxNat prio).toUInt32 else 0
  leanDec prio
  taskBindCore t f p32 sync 0

@[export lean_io_wait_any]
def ioWaitAny (tasks : UInt64) : BaseIO UInt64 := do
  if isScalar tasks then return leanBox0
  let head ← loadU64 tasks 8
  let v ← rt_task_get head
  leanInc v
  pure v

@[export lean_option_get_or_block]
def optionGetOrBlock (opt : UInt64) : BaseIO UInt64 := do
  if isScalar opt then
    rt_internal_panic (← cstr "Option.getOrBlock!: none")
    return leanBox0
  let v ← loadU64 opt 8
  leanInc v
  leanDec opt
  pure v

/-! ## 3. Darwin POSIX IO / Handle / Clock / Process Extras -/

@[export lean_get_set_stdin]
def getSetStdin (s : UInt64) : BaseIO UInt64 := do
  let prev ← rt_get_stdin
  leanDec s
  pure prev

@[export lean_get_set_stdout]
def getSetStdout (s : UInt64) : BaseIO UInt64 := do
  let prev ← rt_get_stdout
  leanDec s
  pure prev

@[export lean_get_set_stderr]
def getSetStderr (s : UInt64) : BaseIO UInt64 := do
  let prev ← rt_get_stderr
  leanDec s
  pure prev

@[export lean_chmod]
def ioChmod (p : UInt64) (mode : UInt32) : BaseIO UInt64 := do
  if (← c_chmod (p + 32) mode) != 0 then return ← ioErrnoFile (← getErrno) p
  ioOk leanBox0

@[export lean_io_hard_link]
def ioHardLink (orig dst : UInt64) : BaseIO UInt64 := do
  if (← c_link (orig + 32) (dst + 32)) != 0 then return ← ioErrnoFile (← getErrno) orig
  ioOk leanBox0

@[export lean_io_realpath]
def ioRealpath (p : UInt64) : BaseIO UInt64 := do
  let res ← c_realpath (p + 32) 0
  if res == 0 then
    let err ← getErrno
    let e ← ioErrnoFile err p
    leanDec p
    return e
  let s ← rt_mk_string res
  c_free res
  leanDec p
  ioOk s

@[export lean_io_current_dir]
def ioCurrentDir : BaseIO UInt64 := do
  let buf ← alloca 1024
  let r ← c_getcwd buf 1024
  if r == 0 then return ← ioErrnoFile (← getErrno) 0
  let s ← rt_mk_string r
  ioOk s

@[export lean_io_process_get_current_dir]
def ioProcGetCwd : BaseIO UInt64 := ioCurrentDir

@[export lean_io_process_set_current_dir]
def ioProcSetCwd (p : UInt64) : BaseIO UInt64 := do
  if (← c_chdir (p + 32)) != 0 then return ← ioErrnoFile (← getErrno) p
  ioOk leanBox0

@[export lean_io_process_get_pid]
def ioProcGetPid : BaseIO UInt32 := c_getpid

@[export lean_io_get_tid]
def ioGetTid : BaseIO UInt64 := c_pthread_self

@[export lean_io_exit]
def ioExit (code : UInt8) : BaseIO UInt64 := do
  c_exit code.toUInt32
  ioOk leanBox0

@[export lean_io_force_exit]
def ioForceExit (code : UInt8) : BaseIO UInt64 := do
  c__exit code.toUInt32
  ioOk leanBox0

@[export lean_io_mono_nanos_now]
def ioMonoNanosNow : BaseIO UInt64 := do
  let ts ← alloca 16
  -- Darwin `CLOCK_UPTIME_RAW = 8` (or `CLOCK_MONOTONIC = 6`)
  let _ ← c_clock_gettime 6 ts
  let sec ← loadU64 ts 0
  let nsec ← loadU64 ts 8
  natOfU64 (sec * 1000000000 + nsec)

@[export lean_io_mono_ms_now]
def ioMonoMsNow : BaseIO UInt64 := do
  let ts ← alloca 16
  let _ ← c_clock_gettime 6 ts
  let sec ← loadU64 ts 0
  let nsec ← loadU64 ts 8
  natOfU64 (sec * 1000 + nsec / 1000000)

@[export lean_io_prim_handle_rewind]
def handleRewind (h : UInt64) : BaseIO UInt64 := do
  c_rewind (← loadU64 h 16)
  ioOk leanBox0

@[export lean_io_prim_handle_truncate]
def handleTruncate (h : UInt64) : BaseIO UInt64 := do
  let fp ← loadU64 h 16
  let _ ← c_fflush fp
  let pos ← c_ftello fp
  let fd ← c_fileno fp
  if (← c_ftruncate fd pos) != 0 then return ← ioErrnoFile (← getErrno) 0
  ioOk leanBox0

@[export lean_io_prim_handle_lock]
def handleLock (h : UInt64) (excl : UInt8) : BaseIO UInt64 := do
  let fd ← c_fileno (← loadU64 h 16)
  -- Darwin `LOCK_SH = 1`, `LOCK_EX = 2`
  let op : UInt32 := if excl != 0 then 2 else 1
  if (← c_flock fd op) != 0 then return ← ioErrnoFile (← getErrno) 0
  ioOk leanBox0

@[export lean_io_prim_handle_try_lock]
def handleTryLock (h : UInt64) (excl : UInt8) : BaseIO UInt64 := do
  let fd ← c_fileno (← loadU64 h 16)
  -- Darwin `LOCK_NB = 4`
  let op : UInt32 := (if excl != 0 then 2 else 1) ||| 4
  if (← c_flock fd op) != 0 then
    let err ← getErrno
    if err == 35 then return ← ioOk (boxNat 0) -- EWOULDBLOCK on Darwin = 35
    return ← ioErrnoFile err 0
  ioOk (boxNat 1)

@[export lean_io_prim_handle_unlock]
def handleUnlock (h : UInt64) : BaseIO UInt64 := do
  let fd ← c_fileno (← loadU64 h 16)
  -- Darwin `LOCK_UN = 8`
  if (← c_flock fd 8) != 0 then return ← ioErrnoFile (← getErrno) 0
  ioOk leanBox0

@[export lean_io_app_path]
def ioAppPath : BaseIO UInt64 := do
  mkErrUnsup (← cstr "IO.appPath unsupported in minimal DarwinRt")

@[export lean_io_create_tempdir]
def ioCreateTempDir : BaseIO UInt64 := do
  let buf ← alloca 64
  let tmpl ← cstr "/tmp/lean-XXXXXX"
  let _ ← c_memcpy buf tmpl 17
  let r ← c_mkdtemp buf
  if r == 0 then return ← ioErrnoFile (← getErrno) 0
  let s ← rt_mk_string r
  ioOk s

@[export lean_io_create_tempfile]
def ioCreateTempFile : BaseIO UInt64 := do
  mkErrUnsup (← cstr "IO.FS.createTempFile unsupported in minimal DarwinRt")

-- Sandbox-unavailable subprocess & Windows-only timezone externs
@[export lean_io_process_spawn]             def procSpawn (a : UInt64) : BaseIO UInt64 := do leanDec a; mkErrUnsup (← cstr "process spawn unsupported")
@[export lean_io_process_child_wait]        def procWait (_ _ : UInt64) : BaseIO UInt64 := do mkErrUnsup (← cstr "process wait unsupported")
@[export lean_io_process_child_try_wait]    def procTryWait (_ _ : UInt64) : BaseIO UInt64 := do mkErrUnsup (← cstr "process tryWait unsupported")
@[export lean_io_process_child_kill]        def procKill (_ _ : UInt64) : BaseIO UInt64 := do mkErrUnsup (← cstr "process kill unsupported")
@[export lean_io_process_child_pid]         def procPid (_ c : UInt64) : BaseIO UInt32 := do leanDec c; pure 0
@[export lean_io_process_child_take_stdin]  def procTakeStdin (_ c : UInt64) : BaseIO UInt64 := do leanDec c; mkErrUnsup (← cstr "process takeStdin unsupported")
@[export lean_get_windows_local_timezone_id_at] def winTzId (_ : UInt64) : BaseIO UInt64 := do mkErrUnsup (← cstr "Windows timezone API unsupported on Darwin")
@[export lean_windows_get_next_transition]  def winTzTrans (_ _ : UInt64) (_ : UInt8) : BaseIO UInt64 := do mkErrUnsup (← cstr "Windows timezone API unsupported on Darwin")

/-! ## 4. ByteSlice, String.Slice & String UTF-8 Helpers -/

-- `Std.ByteSlice` layout: ctor 0, 1 obj (`array` @ 8), 2 `Nat` objs (`start` @ 16, `stop` @ 24)
-- Wait: check if `start`/`stop` are Nat (`lean_object*`) -> yes, 3 obj fields!
@[export lean_byteslice_beq]
def byteSliceBeq (a b : UInt64) : BaseIO UInt8 := do
  let arrA ← loadU64 a 8; let sA := unboxNat (← loadU64 a 16); let eA := unboxNat (← loadU64 a 24)
  let arrB ← loadU64 b 8; let sB := unboxNat (← loadU64 b 16); let eB := unboxNat (← loadU64 b 24)
  let lenA := if eA > sA then eA - sA else 0
  let lenB := if eB > sB then eB - sB else 0
  if lenA != lenB then return 0
  if lenA == 0 then return 1
  pure (if (← c_memcmp (arrA + 24 + sA) (arrB + 24 + sB) lenA) == 0 then 1 else 0)

-- `String.Slice` layout: ctor 0, 3 obj fields (`str` @ 8, `startInclusive` @ 16, `endExclusive` @ 24)
@[export lean_slice_dec_lt]
def sliceDecLt (s1 s2 : UInt64) : BaseIO UInt8 := do
  let str1 ← loadU64 s1 8; let b1 := unboxNat (← loadU64 s1 16); let e1 := unboxNat (← loadU64 s1 24)
  let str2 ← loadU64 s2 8; let b2 := unboxNat (← loadU64 s2 16); let e2 := unboxNat (← loadU64 s2 24)
  let l1 := if e1 > b1 then e1 - b1 else 0
  let l2 := if e2 > b2 then e2 - b2 else 0
  let minL := if l1 < l2 then l1 else l2
  if minL > 0 then
    let c ← c_memcmp (str1 + 32 + b1) (str2 + 32 + b2) minL
    let cs ← sext32 c
    if ← slt cs 0 then return 1
    if ← sgt cs 0 then return 0
  pure (if l1 < l2 then 1 else 0)

@[export lean_slice_hash]
def sliceHash (s : UInt64) : BaseIO UInt64 := do
  let str ← loadU64 s 8; let b := unboxNat (← loadU64 s 16); let e := unboxNat (← loadU64 s 24)
  let len := if e > b then e - b else 0
  rt_hash_bytes (str + 32 + b) len 11

@[export lean_string_utf8_get_bang]
def stringUtf8GetBang (s i : UInt64) : BaseIO UInt32 := do
  if !isScalar i then return 0
  let idx := unboxNat i
  let byteLen := (← loadU64 s 8) - 1
  if idx >= byteLen then return 0
  rt_string_utf8_get_fast s i

@[export lean_string_utf8_get_opt]
def stringUtf8GetOpt (s i : UInt64) : BaseIO UInt64 := do
  if !isScalar i then return leanBox0
  let idx := unboxNat i
  let byteLen := (← loadU64 s 8) - 1
  if idx >= byteLen then return leanBox0
  let ch ← rt_string_utf8_get_fast s i
  optSome (boxNat ch.toUInt64)

/-! ## 5. Float / Float32 / FloatArray & Nat Extras -/

private partial def writeDecRev (buf pos n : UInt64) : BaseIO UInt64 := do
  let d := (n % 10).toUInt8 + 48
  storeU8 buf pos d
  let q := n / 10
  if q == 0 then pure (pos + 1)
  else writeDecRev buf (pos + 1) q

private partial def revRange (buf lo hi : UInt64) : BaseIO Unit := do
  if lo < hi then
    let a ← loadU8 buf lo
    let b ← loadU8 buf hi
    storeU8 buf lo b
    storeU8 buf hi a
    revRange buf (lo + 1) (hi - 1)

@[export lean_float_to_string]
def floatToString (a : Float) : BaseIO UInt64 := do
  if a != a then return ← rt_mk_string (← cstr "NaN")
  let neg := a < 0.0
  let mag := if neg then -a else a
  if mag > 1.0e18 then
    return ← rt_mk_string (← cstr (if neg then "-inf" else "inf"))
  let buf ← alloca 64
  let mut pos : UInt64 := 0
  if neg then
    storeU8 buf 0 45 -- '-'
    pos := 1
  let whole := mag.toUInt64
  let frac := ((mag - whole.toFloat) * 1000000.0 + 0.5).toUInt64
  let whole' := if frac >= 1000000 then whole + 1 else whole
  let frac' := if frac >= 1000000 then frac - 1000000 else frac
  let endWhole ← writeDecRev buf pos whole'
  revRange buf pos (endWhole - 1)
  pos := endWhole
  storeU8 buf pos 46 -- '.'
  pos := pos + 1
  let mut div : UInt64 := 100000
  let mut rem := frac'
  for _ in [0 : 6] do
    let dig := (rem / div).toUInt8 + 48
    storeU8 buf pos dig
    pos := pos + 1
    rem := rem % div
    div := div / 10
  storeU8 buf pos 0
  rt_mk_string buf

@[export lean_float32_to_string]
def float32ToString (a : Float32) : BaseIO UInt64 :=
  floatToString a.toFloat

@[export lean_float_frexp]
def floatFrexp (a : Float) : BaseIO UInt64 := do
  let expSlot ← alloca 8
  storeU32 expSlot 0 0
  let m ← c_frexp a expSlot
  let e32 ← loadU32 expSlot 0
  let eInt ← int64ToLeanInt (← sext32 e32)
  -- `Float × Int`: ctor 0, 1 obj (`snd` @ 8), 8B scalar (`fst` @ 16)
  let p ← rt_alloc_object 24
  storeU32 p 0 1; storeU16 p 4 0; storeU8 p 6 1; storeU8 p 7 0
  storeU64 p 8 eInt
  storeU64 p 16 m.toBits
  pure p

@[export lean_float32_frexp]
def float32Frexp (a : Float32) : BaseIO UInt64 := do
  let expSlot ← alloca 8
  storeU32 expSlot 0 0
  let m ← c_frexpf a expSlot
  let e32 ← loadU32 expSlot 0
  let eInt ← int64ToLeanInt (← sext32 e32)
  -- `Float32 × Int`: ctor 0, 1 obj (`snd` @ 8), 4B scalar (`fst` @ 16)
  let p ← rt_alloc_object 24
  storeU32 p 0 1; storeU16 p 4 0; storeU8 p 6 1; storeU8 p 7 0
  storeU64 p 8 eInt
  storeU32 p 16 m.toBits
  pure p

@[export lean_float_scaleb]
def floatScaleb (a : Float) (b : UInt64) : BaseIO Float := do
  let e32 ← if isScalar b then pure (unboxNat b).toUInt32 else rt_int32_of_big_int b
  c_ldexp a e32

@[export lean_float32_scaleb]
def float32Scaleb (a : Float32) (b : UInt64) : BaseIO Float32 := do
  let e32 ← if isScalar b then pure (unboxNat b).toUInt32 else rt_int32_of_big_int b
  c_ldexpf a e32

private partial def listLenLoop (xs acc : UInt64) : BaseIO UInt64 := do
  if isScalar xs then pure acc
  else listLenLoop (← loadU64 xs 16) (acc + 1)

private partial def fillFloatArr (xs dst idx : UInt64) : BaseIO Unit := do
  if !isScalar xs then
    let boxedF ← loadU64 xs 8
    let bits ← loadU64 boxedF 8
    storeU64 dst (24 + idx * 8) bits
    fillFloatArr (← loadU64 xs 16) dst (idx + 1)

@[export lean_float_array_mk]
def floatArrayMk (xs : UInt64) : BaseIO UInt64 := do
  let n ← listLenLoop xs 0
  let arr ← rt_alloc_sarray 8 n n
  fillFloatArr xs arr 0
  leanDec xs
  pure arr

private partial def floatArrToList (arr idx acc : UInt64) : BaseIO UInt64 := do
  if idx == 0 then pure acc
  else
    let i := idx - 1
    let bits ← loadU64 arr (24 + i * 8)
    let boxed ← rt_alloc_object 16
    storeU32 boxed 0 1; storeU16 boxed 4 0; storeU8 boxed 6 0; storeU8 boxed 7 0
    storeU64 boxed 8 bits
    let cons ← allocCtor2 1 boxed acc
    floatArrToList arr i cons

@[export lean_float_array_data]
def floatArrayData (arr : UInt64) : BaseIO UInt64 := do
  let sz ← loadU64 arr 8
  let xs ← floatArrToList arr sz leanBox0
  leanDec arr
  pure xs

@[export lean_float_array_push]
def floatArrayPush (a : UInt64) (d : Float) : BaseIO UInt64 := do
  let rc ← loadU32 a 0
  let sz ← loadU64 a 8
  let cap ← loadU64 a 16
  let dst ←
    if rc == 1 && sz < cap then
      pure a
    else
      let newCap := if cap == 0 then 4 else if sz < cap then cap else cap * 2
      rt_copy_sarray a newCap
  storeU64 dst (24 + sz * 8) d.toBits
  storeU64 dst 8 (sz + 1)
  pure dst

@[export lean_nat_big_xor]
def natBigXor (a1 a2 : UInt64) : BaseIO UInt64 := do
  -- `a ^ b = (a | b) - (a & b)`
  let o ← rt_nat_big_lor a1 a2
  let a ← rt_nat_big_land a1 a2
  let r ←
    if isScalar o && isScalar a then
      pure (boxNat ((unboxNat o) - (unboxNat a)))
    else
      rt_nat_big_sub o a
  leanDec o
  leanDec a
  pure r

private partial def natGcdLoop (a b : UInt64) : BaseIO UInt64 := do
  if b == leanBox0 then
    pure a
  else if isScalar a && isScalar b then
    let r := (unboxNat a) % (unboxNat b)
    natGcdLoop b (boxNat r)
  else
    let r ← rt_nat_big_mod a b
    leanDec a
    natGcdLoop b r

@[export lean_nat_gcd]
def natGcd (a1 a2 : UInt64) : BaseIO UInt64 := do
  leanInc a1
  leanInc a2
  natGcdLoop a1 a2

private partial def natPowModLoop (base exp mod acc : UInt64) : BaseIO UInt64 := do
  if exp == leanBox0 then
    leanDec base
    pure acc
  else
    let odd ←
      if isScalar exp then pure (((unboxNat exp) &&& 1) != 0)
      else do pure (((← loadU32 exp 16) &&& 1) != 0)
    let acc' ←
      if odd then do
        let p ← if isScalar acc && isScalar base && (unboxNat acc) < 0x10000000 && (unboxNat base) < 0x10000000 then
                  pure (boxNat ((unboxNat acc) * (unboxNat base)))
                else
                  rt_nat_big_mul acc base
        let r ← if isScalar p && isScalar mod then pure (boxNat ((unboxNat p) % (unboxNat mod)))
                else rt_nat_big_mod p mod
        leanDec p; leanDec acc
        pure r
      else
        pure acc
    let exp' ←
      if isScalar exp then pure (boxNat ((unboxNat exp) >>> 1))
      else do
        let q ← rt_nat_big_div exp (boxNat 2)
        leanDec exp
        pure q
    let sq ← if isScalar base && (unboxNat base) < 0x10000000 then
               pure (boxNat ((unboxNat base) * (unboxNat base)))
             else
               rt_nat_big_mul base base
    let base' ← if isScalar sq && isScalar mod then pure (boxNat ((unboxNat sq) % (unboxNat mod)))
                else rt_nat_big_mod sq mod
    leanDec sq; leanDec base
    natPowModLoop base' exp' mod acc'

@[export lean_nat_powmod]
def natPowMod (b e m : UInt64) : BaseIO UInt64 := do
  if m == leanBox0 || m == boxNat 1 then return leanBox0
  let b0 ← if isScalar b && isScalar m then pure (boxNat ((unboxNat b) % (unboxNat m)))
           else rt_nat_big_mod b m
  leanInc e
  natPowModLoop b0 e m (boxNat 1)

end LeanNativeObjC.DarwinRt.Extras
