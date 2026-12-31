/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import LeanNativeObjC.DarwinRt.FFI

/-!
  # LeanNativeObjC.DarwinRt.Core

  Thread-safe Apple Darwin `libSystem` allocator (`malloc`/`free`), MT-aware non-recursive
  reference-count deallocator (`lean_dec_ref_cold`), non-recursive `lean_mark_mt`, external
  class registration, panic handlers, and platform/init/thread runtime entrypoints.

  Replaces `mimalloc.cpp.o` (150 KB), `thread.cpp.o`, `platform.cpp.o`, `init_module.cpp.o`,
  and core `object.cpp.o` RC/alloc/panic with zero C and zero C++.
-/

set_option compiler.extract_closed false

namespace LeanNativeObjC.DarwinRt.Core

open LeanNativeObjC.DarwinRt.FFI

@[extern "darwin_rt_task_finalize"] opaque darwinTaskFinalize (taskObj : UInt64) : BaseIO Unit

def __ls_globals : Array (String × Nat × Bool × Array UInt8) := #[
  ("g_darwin_rt_init_flag",   8, false, #[1, 0, 0, 0, 0, 0, 0, 0])
]

/-! ## 1. Panic & Thread-Safe Darwin `libSystem` Allocator -/

@[export lean_internal_panic]
def internalPanic (msg : UInt64) : BaseIO Unit := do
  let errFp ← loadU64 (← symAddr "__stderrp") 0
  if errFp != 0 && msg != 0 then
    let n ← c_strlen msg
    let _ ← c_fwrite msg 1 n errFp
    let nl ← cstr "\n"
    let _ ← c_fwrite nl 1 1 errFp
    let _ ← c_fflush errFp
  c_abort

@[export rt_stop]
def rtStop (msg : UInt64) : BaseIO Unit :=
  internalPanic msg

@[export lean_internal_panic_out_of_memory]
def internalPanicOom : BaseIO Unit := do
  internalPanic (← cstr "lean_internal_panic: out of memory")

@[export lean_internal_panic_overflow]
def internalPanicOverflow : BaseIO Unit := do
  internalPanic (← cstr "lean_internal_panic: arithmetic overflow")

@[export lean_panic_fn]
def panicFn (defVal msg : UInt64) : BaseIO UInt64 := do
  let errFp ← loadU64 (← symAddr "__stderrp") 0
  if errFp != 0 && msg != 0 && !isScalar msg then
    let sz ← loadU64 msg 8
    if sz > 1 then
      let _ ← c_fwrite (msg + 32) 1 (sz - 1) errFp
      let nl ← cstr "\n"
      let _ ← c_fwrite nl 1 1 errFp
      let _ ← c_fflush errFp
  leanDec msg
  pure defVal

@[export lean_panic_fn_borrowed]
def panicFnBorrowed (defVal msg : UInt64) : BaseIO UInt64 := do
  leanInc defVal
  panicFn defVal msg

@[export lean_register_external_class]
def registerExternalClass (finFn foreachFn : UInt64) : BaseIO UInt64 := do
  let cls ← c_malloc 16
  if cls == 0 then internalPanicOom
  storeU64 cls 0 finFn
  storeU64 cls 8 foreachFn
  pure cls

/-! ## 2. MT-Aware Non-Recursive `lean_dec_ref_cold` (Intrusive 48-bit Worklist) -/

/-- Decrement a single child object; if its last reference dropped, push it onto `waiting`
    using the low 48 bits of its header (preserving `m_other` and `m_tag` in bits [63:48]). -/
private def decChild (o waiting : UInt64) : BaseIO UInt64 := do
  if o == 0 || isScalar o then
    return waiting
  let rc ← loadU32 o 0
  if rc == 0 then
    return waiting -- persistent
  if rc < 0x80000000 then
    -- Single-threaded object (`m_rc > 0`)
    if rc > 1 then
      storeU32 o 0 (rc - 1)
      return waiting
    else
      -- Last ST ref (`rc == 1`): link into intrusive worklist
      let hdr ← loadU64 o 0
      storeU64 o 0 ((hdr &&& 0xFFFF000000000000) ||| (waiting &&& 0x0000FFFFFFFFFFFF))
      return o
  else
    -- Multi-threaded object (`m_rc < 0`); `LEAN_RC_STICKY = 0x90000000`
    if rc <= 0x90000000 then
      return waiting -- sticky overflowed MT object
    let old ← atomicFetchAdd32 o 1
    if old == 0xFFFFFFFF then
      -- Last MT ref (`-1 + 1 == 0`): link into intrusive worklist
      let hdr ← loadU64 o 0
      storeU64 o 0 ((hdr &&& 0xFFFF000000000000) ||| (waiting &&& 0x0000FFFFFFFFFFFF))
      return o
    else
      return waiting

private def decRange (base count waiting : UInt64) : BaseIO UInt64 := do
  let mut idx : UInt64 := 0
  let mut w := waiting
  while idx < count do
    let child ← loadU64 base (idx * 8)
    w ← decChild child w
    idx := idx + 1
  pure w

private def freeOne (o waiting : UInt64) : BaseIO UInt64 := do
  let tag ← loadU8 o 7
  let mut w := waiting
  if tag <= 243 then
    let numObjs := (← loadU8 o 6).toUInt64
    w ← decRange (o + 8) numObjs w
  else if tag == tagClosure then
    let numFixed := (← loadU16 o 18).toUInt64
    w ← decRange (o + 24) numFixed w
  else if tag == tagArray then
    let sz ← loadU64 o 8
    w ← decRange (o + 24) sz w
  else if tag == tagThunk then
    let v ← loadU64 o 8
    let c ← loadU64 o 16
    w ← decChild v w
    w ← decChild c w
  else if tag == tagTask then
    darwinTaskFinalize o
  else if tag == tagRef then
    let v ← loadU64 o 8
    w ← decChild v w
  else if tag == tagExternal then
    let cls ← loadU64 o 8
    let data ← loadU64 o 16
    if cls != 0 then
      let finFn ← loadU64 cls 0
      if finFn != 0 then
        callInd1V finFn data
  -- Tags 247 (StructArray), 248 (ScalarArray), 249 (String), 250 (MPZ): no child objects
  c_free o
  pure w

private def drainFreeList (start : UInt64) : BaseIO Unit := do
  let mut cur := start
  let mut waiting : UInt64 := 0
  while cur != 0 do
    let w ← freeOne cur waiting
    if w != 0 then
      waiting := (← loadU64 w 0) &&& 0x0000FFFFFFFFFFFF
      cur := w
    else
      cur := 0

@[export lean_dec_ref_cold]
def decRefCold (o : UInt64) : BaseIO Unit := do
  if o == 0 || isScalar o then
    return
  let rc ← loadU32 o 0
  if rc == 0 then
    return -- persistent
  if rc == 1 then
    drainFreeList o
  else if rc > 0x90000000 then
    -- MT object (`m_rc < 0` and not sticky): atomic +1
    let old ← atomicFetchAdd32 o 1
    if old == 0xFFFFFFFF then
      drainFreeList o

/-! ## 3. Non-Recursive `lean_mark_mt` (Converts ST Graph `m_rc > 0` to MT `m_rc = -rc`, Zero Lean Heap Alloc) -/

-- Stack-allocated DFS header `hdr` (24 bytes): +0 = buf, +8 = len, +16 = cap
private def markMtPush (hdr obj : UInt64) : BaseIO Unit := do
  if obj == 0 || isScalar obj then return
  let rc ← loadU32 obj 0
  if rc == 0 || rc >= 0x80000000 then return -- already persistent or MT
  let mut buf ← loadU64 hdr 0
  let len ← loadU64 hdr 8
  let mut cap ← loadU64 hdr 16
  if len >= cap then
    let newCap := if cap == 0 then 64 else cap * 2
    let newBuf ← c_realloc buf (newCap * 8)
    if newBuf == 0 then internalPanicOom
    buf := newBuf
    cap := newCap
    storeU64 hdr 0 buf
    storeU64 hdr 16 cap
  storeU64 buf (len * 8) obj
  storeU64 hdr 8 (len + 1)

private def markMtRange (hdr base count : UInt64) : BaseIO Unit := do
  let mut idx : UInt64 := 0
  while idx < count do
    markMtPush hdr (← loadU64 base (idx * 8))
    idx := idx + 1

@[export lean_mark_mt]
def markMt (o : UInt64) : BaseIO Unit := do
  if o == 0 || isScalar o then return
  let rc0 ← loadU32 o 0
  if rc0 == 0 || rc0 >= 0x80000000 then return
  let hdr ← alloca 24
  storeU64 hdr 0 0
  storeU64 hdr 8 0
  storeU64 hdr 16 0
  markMtPush hdr o
  while (← loadU64 hdr 8) != 0 do
    let len ← loadU64 hdr 8
    let newLen := len - 1
    storeU64 hdr 8 newLen
    let buf ← loadU64 hdr 0
    let cur ← loadU64 buf (newLen * 8)
    let rc ← loadU32 cur 0
    if rc != 0 && rc < 0x80000000 then
      -- Convert ST `m_rc > 0` to MT `-m_rc` (0 - rc)
      storeU32 cur 0 (0 - rc)
      let tag ← loadU8 cur 7
      if tag <= 243 then
        markMtRange hdr (cur + 8) (← loadU8 cur 6).toUInt64
      else if tag == tagClosure then
        markMtRange hdr (cur + 24) (← loadU16 cur 18).toUInt64
      else if tag == tagArray then
        markMtRange hdr (cur + 24) (← loadU64 cur 8)
      else if tag == tagThunk then
        markMtPush hdr (← loadU64 cur 8)
        markMtPush hdr (← loadU64 cur 16)
      else if tag == tagRef then
        markMtPush hdr (← loadU64 cur 8)
      else if tag == tagTask then
        markMtPush hdr (← loadU64 cur 8)
  let finalBuf ← loadU64 hdr 0
  if finalBuf != 0 then
    c_free finalBuf

/-! ## 3b. Non-Recursive `lean_mark_persistent` (Supports All Tags incl. `Task` 252 & `External` 254) -/

private def markPersPush (hdr obj : UInt64) : BaseIO Unit := do
  if obj == 0 || isScalar obj then return
  let rc ← loadU32 obj 0
  if rc == 0 then return -- already persistent
  let mut buf ← loadU64 hdr 0
  let len ← loadU64 hdr 8
  let mut cap ← loadU64 hdr 16
  if len >= cap then
    let newCap := if cap == 0 then 64 else cap * 2
    let newBuf ← c_realloc buf (newCap * 8)
    if newBuf == 0 then internalPanicOom
    buf := newBuf
    cap := newCap
    storeU64 hdr 0 buf
    storeU64 hdr 16 cap
  storeU64 buf (len * 8) obj
  storeU64 hdr 8 (len + 1)

private def markPersRange (hdr base count : UInt64) : BaseIO Unit := do
  let mut idx : UInt64 := 0
  while idx < count do
    markPersPush hdr (← loadU64 base (idx * 8))
    idx := idx + 1

@[export lean_mark_persistent]
def markPersistent (o : UInt64) : BaseIO Unit := do
  if o == 0 || isScalar o then return
  let rc0 ← loadU32 o 0
  if rc0 == 0 then return
  let hdr ← alloca 24
  storeU64 hdr 0 0
  storeU64 hdr 8 0
  storeU64 hdr 16 0
  markPersPush hdr o
  while (← loadU64 hdr 8) != 0 do
    let len ← loadU64 hdr 8
    let newLen := len - 1
    storeU64 hdr 8 newLen
    let buf ← loadU64 hdr 0
    let cur ← loadU64 buf (newLen * 8)
    let rc ← loadU32 cur 0
    if rc != 0 then
      storeU32 cur 0 0 -- persistent
      let tag ← loadU8 cur 7
      if tag <= 243 then
        markPersRange hdr (cur + 8) (← loadU8 cur 6).toUInt64
      else if tag == tagClosure then
        markPersRange hdr (cur + 24) (← loadU16 cur 18).toUInt64
      else if tag == tagArray then
        markPersRange hdr (cur + 24) (← loadU64 cur 8)
      else if tag == tagThunk then
        markPersPush hdr (← loadU64 cur 8)
        markPersPush hdr (← loadU64 cur 16)
      else if tag == tagRef then
        markPersPush hdr (← loadU64 cur 8)
      else if tag == tagTask then
        markPersPush hdr (← loadU64 cur 8)
      -- tagExternal (254), leaves (247-250): no child Lean objects to mark
  let finalBuf ← loadU64 hdr 0
  if finalBuf != 0 then
    c_free finalBuf

/-! ## 4. Init, Platform & Thread Entrypoints -/

@[export lean_initialize_runtime_module]
def initRuntimeModule : BaseIO Unit := pure ()

@[export lean_io_initializing]
def ioInitializing : BaseIO UInt8 := do
  loadU8 (← symAddr "g_darwin_rt_init_flag") 0

@[export lean_io_mark_end_initialization]
def ioMarkEndInit : BaseIO Unit := do
  storeU8 (← symAddr "g_darwin_rt_init_flag") 0 0

@[export lean_system_platform_osx]        def platOsx        (_ : UInt64) : BaseIO UInt8 := pure 1
@[export lean_system_platform_linux]      def platLinux      (_ : UInt64) : BaseIO UInt8 := pure 0
@[export lean_system_platform_windows]    def platWindows    (_ : UInt64) : BaseIO UInt8 := pure 0
@[export lean_system_platform_emscripten] def platEmscripten (_ : UInt64) : BaseIO UInt8 := pure 0
@[export lean_system_platform_nbits]      def platNbits      (_ : UInt64) : BaseIO UInt64 := pure (boxNat 64)
@[export lean_get_githash]                def getGithash     (_ : UInt64) : BaseIO UInt64 := do rt_mk_string (← cstr "")
@[export lean_demangle_bt_line_cstr]      def demangleBt     (s : UInt64) : BaseIO UInt64 := pure s

@[export lean_dbg_sleep]
def dbgSleep (ms : UInt32) (fn : UInt64) : BaseIO UInt64 := do
  let ts ← alloca 16
  let ms64 := ms.toUInt64
  storeU64 ts 0 (ms64 / 1000)
  storeU64 ts 8 ((ms64 % 1000) * 1000000)
  let _ ← c_nanosleep ts 0
  rt_apply_1 fn leanBox0

@[export lean_initialize_thread]              def initThread     : BaseIO Unit := pure ()
@[export lean_finalize_thread]                def finalizeThread : BaseIO Unit := pure ()
@[export lean_internal_set_thread_stack_size] def setStackSz (_ : UInt64) : BaseIO Unit := pure ()

end LeanNativeObjC.DarwinRt.Core
