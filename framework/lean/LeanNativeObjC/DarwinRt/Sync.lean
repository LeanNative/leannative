/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import LeanNativeObjC.DarwinRt.FFI

/-!
  # LeanNativeObjC.DarwinRt.Sync

  Thread-safe Apple Darwin `pthread` + `libdispatch` (GCD) implementations of:
  - Striped-lock `ST.Ref` (`lean_st_ref_{get,put,swap,take}`)
  - `Std.BaseMutex` & `Std.Condvar` (`lean_io_basemutex_*`, `lean_io_condvar_*`)
  - `Task` & `IO.Promise` (`lean_init_task_manager`, `lean_task_{spawn_core,map_core,get}`,
    `lean_io_as_task`, `lean_io_wait`, `lean_io_promise_{new,resolve,result_opt}`)

  Darwin ARM64 verified sizes: `sizeof(pthread_mutex_t) = 64`, `sizeof(pthread_cond_t) = 48`,
  `QOS_CLASS_DEFAULT = 0x15`. Zero C, zero C++, zero `libleanrt.a`.
-/

set_option compiler.extract_closed false

namespace LeanNativeObjC.DarwinRt.Sync

open LeanNativeObjC.DarwinRt.FFI

def __ls_globals : Array (String × Nat × Bool × Array UInt8) := #[
  ("g_darwin_sync_once",       16, false, applePthreadOnceInitBytes),
  ("g_darwin_ref_locks",     4096, false, #[]),  -- 64 * 64B pthread_mutex_t
  ("g_darwin_mutex_ext_cls",    8, false, #[]),
  ("g_darwin_condvar_ext_cls",  8, false, #[]),
  ("g_darwin_promise_ext_cls",  8, false, #[])
]

/-! ## 1. External Class Finalizers & One-Time Sync Subsystem Init -/

@[export darwin_rt_mutex_fin]
def mutexFin (m : UInt64) : BaseIO Unit := do
  if m != 0 then
    let _ ← c_pthread_mutex_destroy m
    c_free m

@[export darwin_rt_condvar_fin]
def condvarFin (c : UInt64) : BaseIO Unit := do
  if c != 0 then
    let _ ← c_pthread_cond_destroy c
    c_free c

private partial def initRefLocksLoop (base idx : UInt64) : BaseIO Unit := do
  if idx < 64 then
    let _ ← c_pthread_mutex_init (base + idx * 64) 0
    initRefLocksLoop base (idx + 1)

@[export darwin_rt_sync_init_once]
def syncInitOnce : BaseIO Unit := do
  initRefLocksLoop (← symAddr "g_darwin_ref_locks") 0
  let mCls ← rt_register_external_class (← symAddr "darwin_rt_mutex_fin") 0
  storeU64 (← symAddr "g_darwin_mutex_ext_cls") 0 mCls
  let cCls ← rt_register_external_class (← symAddr "darwin_rt_condvar_fin") 0
  storeU64 (← symAddr "g_darwin_condvar_ext_cls") 0 cCls
  let pCls ← rt_register_external_class (← symAddr "darwin_rt_promise_fin") 0
  storeU64 (← symAddr "g_darwin_promise_ext_cls") 0 pCls

@[always_inline] private def ensureSyncInit : BaseIO Unit := do
  let _ ← c_pthread_once (← symAddr "g_darwin_sync_once") (← symAddr "darwin_rt_sync_init_once")
  pure ()

@[always_inline] private def refLockPtr (r : UInt64) : BaseIO UInt64 := do
  ensureSyncInit
  let stripe := (r >>> 4) &&& 63
  pure ((← symAddr "g_darwin_ref_locks") + stripe * 64)

/-! ## 2. Striped-Lock `ST.Ref` (`lean_st_ref_{get,put,swap,take}`) -/

@[export lean_st_ref_get]
def stRefGet (r : UInt64) : BaseIO UInt64 := do
  let lk ← refLockPtr r
  let _ ← c_pthread_mutex_lock lk
  let v ← loadU64 r 8
  leanInc v
  let _ ← c_pthread_mutex_unlock lk
  pure v

@[export lean_st_ref_put]
def stRefPut (r v : UInt64) : BaseIO Unit := do
  let rc ← loadU32 r 0
  if rc == 0 || rc >= 0x80000000 then
    rt_mark_mt v
  let lk ← refLockPtr r
  let _ ← c_pthread_mutex_lock lk
  let old ← loadU64 r 8
  storeU64 r 8 v
  let _ ← c_pthread_mutex_unlock lk
  leanDec old

@[export lean_st_ref_swap]
def stRefSwap (r v : UInt64) : BaseIO UInt64 := do
  let rc ← loadU32 r 0
  if rc == 0 || rc >= 0x80000000 then
    rt_mark_mt v
  let lk ← refLockPtr r
  let _ ← c_pthread_mutex_lock lk
  let old ← loadU64 r 8
  storeU64 r 8 v
  let _ ← c_pthread_mutex_unlock lk
  pure old

@[export lean_st_ref_take]
def stRefTake (r : UInt64) : BaseIO UInt64 := do
  let lk ← refLockPtr r
  let _ ← c_pthread_mutex_lock lk
  let old ← loadU64 r 8
  storeU64 r 8 leanBox0
  let _ ← c_pthread_mutex_unlock lk
  pure old

/-! ## 2b. MT-Safe `lean_thunk_get_core` (Lock Released During Evaluation — Deadlock-Free) -/

private partial def thunkWaitLoop (t lk : UInt64) : BaseIO UInt64 := do
  let _ ← c_pthread_mutex_lock lk
  let v ← loadU64 t 8
  if v != 0 then
    let _ ← c_pthread_mutex_unlock lk
    return v
  let c ← loadU64 t 16
  if c != 0 then
    storeU64 t 16 0
    let _ ← c_pthread_mutex_unlock lk
    let res ← rt_apply_1 c leanBox0
    let rc ← loadU32 t 0
    if rc == 0 then
      rt_mark_persistent res
    else if rc >= 0x80000000 then
      rt_mark_mt res
    let _ ← c_pthread_mutex_lock lk
    storeU64 t 8 res
    let _ ← c_pthread_mutex_unlock lk
    return res
  else
    let _ ← c_pthread_mutex_unlock lk
    let _ ← c_sched_yield
    thunkWaitLoop t lk

@[export lean_thunk_get_core]
def thunkGetCore (t : UInt64) : BaseIO UInt64 := do
  let lk ← refLockPtr t
  thunkWaitLoop t lk

/-! ## 3. `Std.BaseMutex` & `Std.Condvar` -/

@[export lean_io_basemutex_new]
def basemutexNew : BaseIO UInt64 := do
  ensureSyncInit
  let m ← c_malloc 64
  if m == 0 then rt_oom
  let _ ← c_pthread_mutex_init m 0
  allocExternal (← loadU64 (← symAddr "g_darwin_mutex_ext_cls") 0) m

@[export lean_io_basemutex_lock]
def basemutexLock (bm : UInt64) : BaseIO Unit := do
  let m ← loadU64 bm 16
  let _ ← c_pthread_mutex_lock m

@[export lean_io_basemutex_unlock]
def basemutexUnlock (bm : UInt64) : BaseIO Unit := do
  let m ← loadU64 bm 16
  let _ ← c_pthread_mutex_unlock m

@[export lean_io_condvar_new]
def condvarNew : BaseIO UInt64 := do
  ensureSyncInit
  let c ← c_malloc 48
  if c == 0 then rt_oom
  let _ ← c_pthread_cond_init c 0
  allocExternal (← loadU64 (← symAddr "g_darwin_condvar_ext_cls") 0) c

@[export lean_io_condvar_wait]
def condvarWait (cv bm : UInt64) : BaseIO Unit := do
  let c ← loadU64 cv 16
  let m ← loadU64 bm 16
  let _ ← c_pthread_cond_wait c m

@[export lean_io_condvar_notify_all]
def condvarNotifyAll (cv : UInt64) : BaseIO Unit := do
  let c ← loadU64 cv 16
  let _ ← c_pthread_cond_broadcast c

/-! ## 4. Darwin `libdispatch` (GCD) `Task` & `IO.Promise`

  `lean_task_object` (24 B, tag 252):
    +0:  lean_object header (8 B; m_rc starts negative/MT because tasks cross threads)
    +8:  m_value (lean_object*, 0 until completed)
    +16: m_imp   (TaskImp*, 136 B heap struct):
      +0:   pthread_mutex_t lock (64 B)
      +64:  pthread_cond_t  cv   (48 B)
      +112: closure   (lean_object*)
      +120: dep_task  (lean_object*, 0 for spawn/promise, upstream Task for map)
      +128: done      (uint32_t: 0 = pending, 1 = finished)
      +132: is_map    (uint32_t: 0 = spawn/promise, 1 = map)
-/

private def allocTaskObj (closure depTask : UInt64) (isMap : UInt32) : BaseIO UInt64 := do
  let imp ← c_calloc 1 136
  if imp == 0 then rt_oom
  let _ ← c_pthread_mutex_init imp 0
  let _ ← c_pthread_cond_init (imp + 64) 0
  storeU64 imp 112 closure
  storeU64 imp 120 depTask
  storeU32 imp 128 0
  storeU32 imp 132 isMap
  let t ← rt_alloc_object 24
  -- Initialize as MT (`m_rc = -1 = 0xFFFFFFFF`) since tasks are shared across GCD queues
  storeU32 t 0 0xFFFFFFFF
  storeU16 t 4 0
  storeU8 t 6 0
  storeU8 t 7 tagTask
  storeU64 t 8 0
  storeU64 t 16 imp
  pure t

private partial def waitTaskLoop (imp : UInt64) : BaseIO Unit := do
  let done ← loadU32 imp 128
  if done == 0 then
    let _ ← c_pthread_cond_wait (imp + 64) imp
    waitTaskLoop imp

@[export lean_task_get]
def taskGet (t : UInt64) : BaseIO UInt64 := do
  let imp ← loadU64 t 16
  if imp == 0 then
    return ← loadU64 t 8
  let _ ← c_pthread_mutex_lock imp
  waitTaskLoop imp
  let v ← loadU64 t 8
  let _ ← c_pthread_mutex_unlock imp
  pure v

@[export darwin_rt_task_worker]
def taskWorker (t : UInt64) : BaseIO Unit := do
  let imp ← loadU64 t 16
  let closure ← loadU64 imp 112
  let dep ← loadU64 imp 120
  let isMap ← loadU32 imp 132
  let res ←
    if isMap != 0 then do
      let depVal ← taskGet dep
      leanInc depVal
      leanDec dep
      rt_apply_1 closure depVal
    else
      rt_apply_1 closure leanBox0
  rt_mark_mt res
  let _ ← c_pthread_mutex_lock imp
  storeU64 t 8 res
  storeU64 imp 112 0
  storeU64 imp 120 0
  storeU32 imp 128 1
  let _ ← c_pthread_cond_broadcast (imp + 64)
  let _ ← c_pthread_mutex_unlock imp
  leanDec t

@[export darwin_rt_task_finalize]
def taskFinalize (t : UInt64) : BaseIO Unit := do
  let v ← loadU64 t 8
  if v != 0 then leanDec v
  let imp ← loadU64 t 16
  if imp != 0 then
    let cl ← loadU64 imp 112
    let dep ← loadU64 imp 120
    if cl != 0 then leanDec cl
    if dep != 0 then leanDec dep
    let _ ← c_pthread_cond_destroy (imp + 64)
    let _ ← c_pthread_mutex_destroy imp
    c_free imp

@[export darwin_rt_promise_fin]
def promiseFin (taskObj : UInt64) : BaseIO Unit := do
  -- If Promise is dropped unresolved, resolve its underlying Task with `Option.none` (`leanBox0`)
  if taskObj != 0 then
    let imp ← loadU64 taskObj 16
    if imp != 0 then
      let _ ← c_pthread_mutex_lock imp
      let done ← loadU32 imp 128
      if done == 0 then
        storeU64 taskObj 8 leanBox0
        storeU32 imp 128 1
        let _ ← c_pthread_cond_broadcast (imp + 64)
      let _ ← c_pthread_mutex_unlock imp
    leanDec taskObj

@[export lean_init_task_manager]
def initTaskManager : BaseIO Unit := pure ()

@[export lean_task_pure]
def taskPure (a : UInt64) : BaseIO UInt64 := do
  let t ← rt_alloc_object 24
  storeU32 t 0 1
  storeU16 t 4 0
  storeU8 t 6 0
  storeU8 t 7 tagTask
  storeU64 t 8 a
  storeU64 t 16 0
  pure t

@[export lean_io_check_canceled_core]
def ioCheckCanceledCore : BaseIO UInt8 := pure 0

@[export lean_io_cancel_core]
def ioCancelCore (_t : UInt64) : BaseIO Unit := pure ()

@[export lean_task_spawn_core]
def taskSpawnCore (c : UInt64) (_prio : UInt32) (_keepAlive : UInt8) : BaseIO UInt64 := do
  rt_mark_mt c
  let t ← allocTaskObj c 0 0
  leanInc t -- worker holds one ref until completion
  let q ← c_dispatch_get_global_queue 0x15 0 -- QOS_CLASS_DEFAULT
  c_dispatch_async_f q t (← symAddr "darwin_rt_task_worker")
  pure t

@[export lean_task_map_core]
def taskMapCore (f t : UInt64) (_prio : UInt32) (_sync _keepAlive : UInt8) : BaseIO UInt64 := do
  rt_mark_mt f
  rt_mark_mt t
  let outT ← allocTaskObj f t 1
  leanInc outT
  let q ← c_dispatch_get_global_queue 0x15 0
  c_dispatch_async_f q outT (← symAddr "darwin_rt_task_worker")
  pure outT

@[export lean_io_as_task]
def ioAsTask (act prio : UInt64) : BaseIO UInt64 := do
  let p32 := if isScalar prio then (unboxNat prio).toUInt32 else 0
  leanDec prio
  taskSpawnCore act p32 0

@[export lean_io_wait]
def ioWait (t : UInt64) : BaseIO UInt64 := do
  let v ← taskGet t
  leanInc v
  leanDec t
  pure v

@[export lean_io_promise_new]
def ioPromiseNew : BaseIO UInt64 := do
  ensureSyncInit
  let t ← allocTaskObj 0 0 0
  allocExternal (← loadU64 (← symAddr "g_darwin_promise_ext_cls") 0) t

@[export lean_io_promise_resolve]
def ioPromiseResolve (val p : UInt64) : BaseIO Unit := do
  let t ← loadU64 p 16
  let imp ← loadU64 t 16
  let _ ← c_pthread_mutex_lock imp
  let done ← loadU32 imp 128
  if done == 0 then
    let wrapped ← optSome val
    rt_mark_mt wrapped
    storeU64 t 8 wrapped
    storeU32 imp 128 1
    let _ ← c_pthread_cond_broadcast (imp + 64)
  else
    leanDec val
  let _ ← c_pthread_mutex_unlock imp

@[export lean_io_promise_result_opt]
def ioPromiseResultOpt (p : UInt64) : BaseIO UInt64 := do
  let t ← loadU64 p 16
  leanInc t
  pure t

end LeanNativeObjC.DarwinRt.Sync
