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
  - `Task` & `IO.Promise` (`lean_init_task_manager`, `lean_task_{spawn_core,map_core,bind_core,get}`,
    `lean_io_as_task`, `lean_io_map_task`, `lean_io_bind_task`, `lean_io_wait`,
    `lean_io_wait_any`, `lean_io_wait_any_core`, `lean_io_cancel`, `lean_io_cancel_core`,
    `lean_io_check_canceled`, `lean_io_check_canceled_core`, `lean_io_get_task_state`,
    `lean_io_get_task_state_core`, `lean_io_promise_{new,resolve,result_opt}`)

  Darwin ARM64 verified sizes: `sizeof(pthread_mutex_t) = 64`, `sizeof(pthread_cond_t) = 48`,
  `sizeof(pthread_attr_t) = 64`, `sizeof(pthread_key_t) = 8`, `PTHREAD_CREATE_DETACHED = 2`,
  `QOS_CLASS_DEFAULT = 0x15`. Zero C, zero C++, zero `libleanrt.a`.
-/

set_option compiler.extract_closed false

namespace LeanNativeObjC.DarwinRt.Sync

open LeanNativeObjC.DarwinRt.FFI

@[extern "lean_internal_panic"] opaque rt_internal_panic (msg : UInt64) : BaseIO Unit

def __ls_globals : Array (String × Nat × Bool × Array UInt8) := #[
  ("g_darwin_sync_once",       16, false, applePthreadOnceInitBytes),
  ("g_darwin_ref_locks",     4096, false, #[]),  -- 64 * 64B pthread_mutex_t
  ("g_darwin_mutex_ext_cls",    8, false, #[]),
  ("g_darwin_condvar_ext_cls",  8, false, #[]),
  ("g_darwin_promise_ext_cls",  8, false, #[]),
  ("g_darwin_cur_task_key",     8, false, #[])   -- pthread_key_t for current executing Task*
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
  let keyRc ← c_pthread_key_create (← symAddr "g_darwin_cur_task_key") 0
  if keyRc != 0 then
    rt_internal_panic (← cstr "DarwinRt: pthread_key_create failed")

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

/-! ## 4. Darwin `libdispatch` (GCD) + Dedicated `pthread` `Task` & `IO.Promise`

  `lean_task_object` (24 B, tag 252):
    +0:  lean_object header (8 B; m_rc starts negative/MT because tasks cross threads)
    +8:  m_value (lean_object*, 0 until completed)
    +16: m_imp   (TaskImp*, 160 B heap struct):
      +0:   pthread_mutex_t lock (64 B)
      +64:  pthread_cond_t  cv   (48 B)
      +112: closure    (lean_object*)
      +120: dep_task   (lean_object*, 0 for spawn/promise, upstream Task for map/bind)
      +128: done       (uint32_t: 0 = pending, 1 = finished)
      +132: kind       (uint32_t: 0 = spawn/promise, 1 = map, 2 = bind, 3 = io_map, 4 = io_bind)
      +136: canceled   (uint32_t: atomic monotonic 0 -> 1 cooperative cancel flag)
      +140: running    (uint32_t: 0 = waiting, 1 = running)
      +144: bind_inner (lean_object*: active inner Task* while kind == 2 or 4 waits)
      +152: waiters    (WaitNode*: linked list of active `lean_io_wait_any` waiters)

  Global lock order: `task->imp->lock` strictly precedes `WaitState->lock`.
  `WaitNode` and `WaitState` are owned and freed exclusively by `lean_io_wait_any` after
  re-acquiring each registered task's `imp->lock` to guarantee no notifier retains a pointer.
-/

private abbrev offCv        : UInt64 := 64
private abbrev offClosure   : UInt64 := 112
private abbrev offDep       : UInt64 := 120
private abbrev offDone      : UInt64 := 128
private abbrev offKind      : UInt64 := 132
private abbrev offCanceled  : UInt64 := 136
private abbrev offRunning   : UInt64 := 140
private abbrev offBindInner : UInt64 := 144
private abbrev offWaiters   : UInt64 := 152
private abbrev taskImpSize  : UInt64 := 160

private abbrev taskKindSpawn  : UInt32 := 0
private abbrev taskKindMap    : UInt32 := 1
private abbrev taskKindBind   : UInt32 := 2
private abbrev taskKindIoMap  : UInt32 := 3
private abbrev taskKindIoBind : UInt32 := 4

private abbrev taskPrioMax       : UInt32 := 8
private abbrev taskPrioDedicated : UInt32 := 9
private abbrev darwinDetachState : UInt32 := 2       -- PTHREAD_CREATE_DETACHED
private abbrev dedicatedStackSz  : UInt64 := 8388608 -- 8 MiB (Darwin secondary default is 512 KiB)

private abbrev waitStateSize : UInt64 := 128 -- mutex(64) + cond(48) + ready(4) + pad(4) + winner(8)
private abbrev waitNodeSize  : UInt64 := 24  -- next(8) + state(8) + task(8)

private def decodePrio (prio : UInt64) : BaseIO UInt32 := do
  let p32 : UInt32 :=
    if isScalar prio then
      let u := unboxNat prio
      if u > taskPrioDedicated.toUInt64 then taskPrioDedicated else u.toUInt32
    else
      taskPrioDedicated -- big Nat is strictly > Task.Priority.max (8)
  leanDec prio
  pure p32

private def allocTaskObj (closure depTask : UInt64) (kind : UInt32) : BaseIO UInt64 := do
  ensureSyncInit
  let imp ← c_calloc 1 taskImpSize
  if imp == 0 then rt_oom
  let _ ← c_pthread_mutex_init imp 0
  let _ ← c_pthread_cond_init (imp + offCv) 0
  storeU64 imp offClosure closure
  storeU64 imp offDep depTask
  storeU32 imp offDone 0
  storeU32 imp offKind kind
  let t ← rt_alloc_object 24
  -- Initialize as MT (`m_rc = -1 = 0xFFFFFFFF`) since tasks are shared across threads
  storeU32 t 0 0xFFFFFFFF
  storeU16 t 4 0
  storeU8 t 6 0
  storeU8 t 7 tagTask
  storeU64 t 8 0
  storeU64 t 16 imp
  pure t

private partial def wakeWaitersLoop (node : UInt64) : BaseIO Unit := do
  if node != 0 then
    let next ← loadU64 node 0
    let st ← loadU64 node 8
    let tk ← loadU64 node 16
    let _ ← c_pthread_mutex_lock st
    let ready ← loadU32 st 112
    if ready == 0 then
      storeU32 st 112 1
      storeU64 st 120 tk
      let _ ← c_pthread_cond_broadcast (st + 64)
    let _ ← c_pthread_mutex_unlock st
    wakeWaitersLoop next

private def wakeWaitersLocked (imp : UInt64) : BaseIO Unit := do
  let head ← loadU64 imp offWaiters
  if head != 0 then
    storeU64 imp offWaiters 0
    wakeWaitersLoop head

private def finishTaskLocked (t imp val : UInt64) : BaseIO Unit := do
  storeU64 t 8 val
  storeU64 imp offClosure 0
  storeU64 imp offDep 0
  storeU64 imp offBindInner 0
  storeU32 imp offRunning 0
  storeU32 imp offDone 1
  let _ ← c_pthread_cond_broadcast (imp + offCv)
  wakeWaitersLocked imp

private partial def waitTaskLoop (imp : UInt64) : BaseIO Unit := do
  let done ← loadU32 imp offDone
  if done == 0 then
    let _ ← c_pthread_cond_wait (imp + offCv) imp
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

private partial def cancelTaskLoop (t : UInt64) (owned : Bool) : BaseIO Unit := do
  if t == 0 || isScalar t then return
  let imp ← loadU64 t 16
  if imp == 0 then
    if owned then leanDec t
    return
  let _ ← c_pthread_mutex_lock imp
  let prev ← atomicXchg32 (imp + offCanceled) 1
  let inner ←
    if prev == 0 then do
      let x ← loadU64 imp offBindInner
      if x != 0 then leanInc x
      pure x
    else
      pure 0
  let _ ← c_pthread_mutex_unlock imp
  if owned then leanDec t
  if inner != 0 then
    cancelTaskLoop inner true

@[export lean_io_check_canceled_core]
def ioCheckCanceledCore : BaseIO UInt8 := do
  ensureSyncInit
  let key ← loadU64 (← symAddr "g_darwin_cur_task_key") 0
  let t ← c_pthread_getspecific key
  if t == 0 || isScalar t then return 0
  let imp ← loadU64 t 16
  if imp == 0 then return 0
  let c ← atomicFetchAdd32 (imp + offCanceled) 0
  pure (if c != 0 then 1 else 0)

@[export lean_io_check_canceled]
def ioCheckCanceled : BaseIO UInt8 :=
  ioCheckCanceledCore

@[export lean_io_cancel_core]
def ioCancelCore (t : UInt64) : BaseIO Unit :=
  cancelTaskLoop t false

@[export lean_io_cancel]
def ioCancel (t : UInt64) : BaseIO Unit :=
  cancelTaskLoop t false

@[export lean_io_get_task_state_core]
def ioGetTaskStateCore (t : UInt64) : BaseIO UInt8 := do
  if t == 0 || isScalar t then return 2
  let imp ← loadU64 t 16
  if imp == 0 then return 2 -- finished
  let _ ← c_pthread_mutex_lock imp
  let done ← loadU32 imp offDone
  let running ← loadU32 imp offRunning
  let _ ← c_pthread_mutex_unlock imp
  if done != 0 then pure 2
  else if running != 0 then pure 1
  else pure 0

@[export lean_io_get_task_state]
def ioGetTaskState (t : UInt64) : BaseIO UInt8 :=
  ioGetTaskStateCore t

@[export darwin_rt_task_worker]
def taskWorker (t : UInt64) : BaseIO Unit := do
  ensureSyncInit
  let key ← loadU64 (← symAddr "g_darwin_cur_task_key") 0
  let prev ← c_pthread_getspecific key
  let _ ← c_pthread_setspecific key t
  let imp ← loadU64 t 16
  let _ ← c_pthread_mutex_lock imp
  let closure ← loadU64 imp offClosure
  let dep ← loadU64 imp offDep
  let kind ← loadU32 imp offKind
  storeU64 imp offClosure 0
  storeU64 imp offDep 0
  storeU32 imp offRunning 1
  let _ ← c_pthread_mutex_unlock imp
  let mut res : UInt64 := leanBox0
  let mut innerToDec : UInt64 := 0
  if kind == taskKindMap || kind == taskKindIoMap then
    let depVal ← taskGet dep
    leanInc depVal
    leanDec dep
    if kind == taskKindIoMap then
      res ← rt_apply_2 closure depVal leanBox0
    else
      res ← rt_apply_1 closure depVal
  else if kind == taskKindBind || kind == taskKindIoBind then
    let depVal ← taskGet dep
    leanInc depVal
    leanDec dep
    let inner ←
      if kind == taskKindIoBind then
        rt_apply_2 closure depVal leanBox0
      else
        rt_apply_1 closure depVal
    rt_mark_mt inner
    let _ ← c_pthread_mutex_lock imp
    storeU64 imp offBindInner inner
    let canceled ← atomicFetchAdd32 (imp + offCanceled) 0
    let _ ← c_pthread_mutex_unlock imp
    if canceled != 0 then
      cancelTaskLoop inner false
    let r ← taskGet inner
    leanInc r
    res := r
    innerToDec := inner
  else
    res ← rt_apply_1 closure leanBox0
  rt_mark_mt res
  let _ ← c_pthread_mutex_lock imp
  finishTaskLocked t imp res
  let _ ← c_pthread_mutex_unlock imp
  if innerToDec != 0 then
    leanDec innerToDec
  let _ ← c_pthread_setspecific key prev
  leanDec t

@[export darwin_rt_task_thread_entry]
def taskThreadEntry (t : UInt64) : BaseIO UInt64 := do
  taskWorker t
  pure 0

private def scheduleTask (t : UInt64) (prio : UInt32) : BaseIO Unit := do
  if prio > taskPrioMax then do
    let tidPtr ← alloca 8
    let attrPtr ← alloca 64
    let rcInit ← c_pthread_attr_init attrPtr
    if rcInit != 0 then
      rt_internal_panic (← cstr "DarwinRt: pthread_attr_init failed for dedicated task")
    let _ ← c_pthread_attr_setdetachstate attrPtr darwinDetachState
    let _ ← c_pthread_attr_setstacksize attrPtr dedicatedStackSz
    let rcCreate ← c_pthread_create tidPtr attrPtr (← symAddr "darwin_rt_task_thread_entry") t
    let _ ← c_pthread_attr_destroy attrPtr
    if rcCreate != 0 then
      rt_internal_panic (← cstr "DarwinRt: pthread_create failed for dedicated task")
  else do
    let q ← c_dispatch_get_global_queue 0x15 0 -- QOS_CLASS_DEFAULT
    c_dispatch_async_f q t (← symAddr "darwin_rt_task_worker")

@[export darwin_rt_task_finalize]
def taskFinalize (t : UInt64) : BaseIO Unit := do
  let v ← loadU64 t 8
  if v != 0 then leanDec v
  let imp ← loadU64 t 16
  if imp != 0 then
    let cl ← loadU64 imp offClosure
    let dep ← loadU64 imp offDep
    let inner ← loadU64 imp offBindInner
    if cl != 0 then leanDec cl
    if dep != 0 then leanDec dep
    if inner != 0 then leanDec inner
    let _ ← c_pthread_cond_destroy (imp + offCv)
    let _ ← c_pthread_mutex_destroy imp
    c_free imp

@[export darwin_rt_promise_fin]
def promiseFin (taskObj : UInt64) : BaseIO Unit := do
  -- If Promise is dropped unresolved, resolve its underlying Task with `Option.none` (`leanBox0`)
  if taskObj != 0 then
    let imp ← loadU64 taskObj 16
    if imp != 0 then
      let _ ← c_pthread_mutex_lock imp
      let done ← loadU32 imp offDone
      if done == 0 then
        finishTaskLocked taskObj imp leanBox0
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

@[export lean_task_spawn_core]
def taskSpawnCore (c : UInt64) (prio : UInt32) (_keepAlive : UInt8) : BaseIO UInt64 := do
  rt_mark_mt c
  let t ← allocTaskObj c 0 taskKindSpawn
  leanInc t -- worker holds one ref until completion
  scheduleTask t prio
  pure t

@[export lean_task_map_core]
def taskMapCore (f t : UInt64) (prio : UInt32) (_sync _keepAlive : UInt8) : BaseIO UInt64 := do
  rt_mark_mt f
  rt_mark_mt t
  let outT ← allocTaskObj f t taskKindMap
  leanInc outT
  scheduleTask outT prio
  pure outT

@[export lean_task_bind_core]
def taskBindCore (x f : UInt64) (prio : UInt32) (_sync _keepAlive : UInt8) : BaseIO UInt64 := do
  rt_mark_mt x
  rt_mark_mt f
  let outT ← allocTaskObj f x taskKindBind
  leanInc outT
  scheduleTask outT prio
  pure outT

@[export lean_io_as_task]
def ioAsTask (act prio : UInt64) : BaseIO UInt64 := do
  let p32 ← decodePrio prio
  taskSpawnCore act p32 0

@[export lean_io_map_task]
def ioMapTask (f t prio : UInt64) (_sync : UInt8) : BaseIO UInt64 := do
  let p32 ← decodePrio prio
  rt_mark_mt f
  rt_mark_mt t
  let outT ← allocTaskObj f t taskKindIoMap
  leanInc outT
  scheduleTask outT p32
  pure outT

@[export lean_io_bind_task]
def ioBindTask (t f prio : UInt64) (_sync : UInt8) : BaseIO UInt64 := do
  let p32 ← decodePrio prio
  rt_mark_mt t
  rt_mark_mt f
  let outT ← allocTaskObj f t taskKindIoBind
  leanInc outT
  scheduleTask outT p32
  pure outT

@[export lean_io_wait]
def ioWait (t : UInt64) : BaseIO UInt64 := do
  let v ← taskGet t
  leanInc v
  leanDec t
  pure v

private partial def waitAnyCount (xs acc : UInt64) : BaseIO UInt64 := do
  if isScalar xs then pure acc
  else waitAnyCount (← loadU64 xs 16) (acc + 1)

private partial def waitAnyRegister (xs st nodesArr slot : UInt64) : BaseIO Unit := do
  if !isScalar xs then
    let tk ← loadU64 xs 8
    let imp ← loadU64 tk 16
    if imp == 0 then
      storeU64 slot 8 tk
    else
      let _ ← c_pthread_mutex_lock imp
      let done ← loadU32 imp offDone
      if done != 0 then
        let _ ← c_pthread_mutex_unlock imp
        storeU64 slot 8 tk
      else
        let node ← c_malloc waitNodeSize
        if node == 0 then
          let _ ← c_pthread_mutex_unlock imp
          rt_oom
        let prevHead ← loadU64 imp offWaiters
        storeU64 node 0 prevHead
        storeU64 node 8 st
        storeU64 node 16 tk
        storeU64 imp offWaiters node
        let idx ← loadU64 slot 0
        storeU64 nodesArr (idx * 8) node
        storeU64 slot 0 (idx + 1)
        let _ ← c_pthread_mutex_unlock imp
        waitAnyRegister (← loadU64 xs 16) st nodesArr slot

private partial def waitAnyCondLoop (st : UInt64) : BaseIO Unit := do
  let ready ← loadU32 st 112
  if ready == 0 then
    let _ ← c_pthread_cond_wait (st + 64) st
    waitAnyCondLoop st

private partial def unlinkWaitNodeLoop (prevPtr cur target : UInt64) : BaseIO Unit := do
  if cur != 0 then
    let next ← loadU64 cur 0
    if cur == target then
      storeU64 prevPtr 0 next
    else
      unlinkWaitNodeLoop cur next target

private partial def waitAnyCleanup (nodesArr idx regCount : UInt64) : BaseIO Unit := do
  if idx < regCount then
    let node ← loadU64 nodesArr (idx * 8)
    let tk ← loadU64 node 16
    let imp ← loadU64 tk 16
    let _ ← c_pthread_mutex_lock imp
    let head ← loadU64 imp offWaiters
    unlinkWaitNodeLoop (imp + offWaiters) head node
    let _ ← c_pthread_mutex_unlock imp
    c_free node
    waitAnyCleanup nodesArr (idx + 1) regCount

@[export lean_io_wait_any_core]
def ioWaitAnyCore (tasks : UInt64) : BaseIO UInt64 := do
  if isScalar tasks then return 0
  let n ← waitAnyCount tasks 0
  if n == 0 then return 0
  if n == 1 then
    let head ← loadU64 tasks 8
    let _ ← taskGet head
    return head
  let st ← c_calloc 1 waitStateSize
  if st == 0 then rt_oom
  let _ ← c_pthread_mutex_init st 0
  let _ ← c_pthread_cond_init (st + 64) 0
  let nodesArr ← c_malloc (n * 8)
  if nodesArr == 0 then rt_oom
  let slot ← alloca 16
  storeU64 slot 0 0 -- regCount
  storeU64 slot 8 0 -- immWinner
  waitAnyRegister tasks st nodesArr slot
  let regCount ← loadU64 slot 0
  let immWinner ← loadU64 slot 8
  let winner ←
    if immWinner != 0 then
      pure immWinner
    else do
      let _ ← c_pthread_mutex_lock st
      waitAnyCondLoop st
      let w ← loadU64 st 120
      let _ ← c_pthread_mutex_unlock st
      pure w
  waitAnyCleanup nodesArr 0 regCount
  let _ ← c_pthread_cond_destroy (st + 64)
  let _ ← c_pthread_mutex_destroy st
  c_free st
  c_free nodesArr
  pure winner

@[export lean_io_wait_any]
def ioWaitAny (tasks : UInt64) : BaseIO UInt64 := do
  let winner ← ioWaitAnyCore tasks
  if winner == 0 then return leanBox0
  let v ← taskGet winner
  leanInc v
  pure v

@[export lean_io_promise_new]
def ioPromiseNew : BaseIO UInt64 := do
  ensureSyncInit
  let t ← allocTaskObj 0 0 taskKindSpawn
  allocExternal (← loadU64 (← symAddr "g_darwin_promise_ext_cls") 0) t

@[export lean_io_promise_resolve]
def ioPromiseResolve (val p : UInt64) : BaseIO Unit := do
  let t ← loadU64 p 16
  let imp ← loadU64 t 16
  let _ ← c_pthread_mutex_lock imp
  let done ← loadU32 imp offDone
  if done == 0 then
    let wrapped ← optSome val
    rt_mark_mt wrapped
    finishTaskLocked t imp wrapped
    let _ ← c_pthread_mutex_unlock imp
  else
    let _ ← c_pthread_mutex_unlock imp
    leanDec val

@[export lean_io_promise_result_opt]
def ioPromiseResultOpt (p : UInt64) : BaseIO UInt64 := do
  let t ← loadU64 p 16
  leanInc t
  pure t

end LeanNativeObjC.DarwinRt.Sync
