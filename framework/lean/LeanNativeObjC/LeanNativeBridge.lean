/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import LeanNativeObjC.FFI

/-!
  # LeanNativeObjC.LeanNativeBridge

  Pure Lean 4 native ARM64 Mach-O replacement for `framework/native/c/leannative.c` (92 LOC -> 0).
  Bridges the native shell (`LNStore`) to Lean's runtime and exported `leannative_lean_*` entrypoints
  with POSIX thread registration/finalization (`pthread_once` + `pthread_key_create`).

  Compiled directly via `lean-silicon --no-init --no-main --no-boxed compile-file`.
-/

namespace LeanNativeObjC.LeanNativeBridge

open LeanNativeObjC.FFI

@[extern "leannative_app_initialize"]          opaque leannative_app_initialize          : BaseIO UInt64
@[extern "leannative_lean_start"]              opaque leannative_lean_start              (unit : UInt64) : BaseIO UInt64
@[extern "leannative_lean_event"]              opaque leannative_lean_event              (strObj : UInt64) : BaseIO UInt64
@[extern "leannative_lean_system"]             opaque leannative_lean_system             (strObj : UInt64) : BaseIO UInt64
@[extern "leannative_lean_drain"]              opaque leannative_lean_drain              (unit : UInt64) : BaseIO UInt64
@[extern "leannative_lean_cap_result"]         opaque leannative_lean_cap_result         (strObj : UInt64) : BaseIO UInt64
@[extern "leannative_lean_wait"]               opaque leannative_lean_wait               (unit : UInt64) : BaseIO UInt64
@[extern "lean_initialize_runtime_module"]     opaque lean_initialize_runtime_module     : BaseIO Unit
@[extern "lean_initialize_thread"]             opaque lean_initialize_thread             : BaseIO Unit
@[extern "lean_finalize_thread"]               opaque lean_finalize_thread               : BaseIO Unit
@[extern "lean_io_mark_end_initialization"]    opaque lean_io_mark_end_initialization    : BaseIO Unit
@[extern "lean_io_result_show_error"]          opaque lean_io_result_show_error          (res : UInt64) : BaseIO Unit
@[extern "lean_internal_set_thread_stack_size"] opaque lean_internal_set_thread_stack_size (sz : UInt64) : BaseIO Unit
@[extern "lean_init_task_manager"]             opaque lean_init_task_manager             : BaseIO Unit

def __ls_globals : Array (String × Nat × Bool × Array UInt8) := #[
  ("ls_ln_registered_key",  8,  false, #[]),
  ("ls_ln_registered_once", 16, false, applePthreadOnceInitBytes)
]

@[export lean_initialize]
def leanInitialize : BaseIO Unit :=
  lean_initialize_runtime_module

@[export ls_ln_finalize_foreign_thread]
def finalizeForeignThread (val : UInt64) : BaseIO Unit := do
  if val == 1 then
    lean_finalize_thread

@[export ls_ln_make_key]
def makeKey : BaseIO Unit := do
  let _ ← pthread_key_create (← symAddr "ls_ln_registered_key") (← symAddr "ls_ln_finalize_foreign_thread")
  pure ()

private def enterLean : BaseIO Unit := do
  let _ ← pthread_once (← symAddr "ls_ln_registered_once") (← symAddr "ls_ln_make_key")
  let key ← loadU64 (← symAddr "ls_ln_registered_key") 0
  let spec ← pthread_getspecific key
  if spec == 0 then
    lean_initialize_thread
    let _ ← pthread_setspecific key 1
    pure ()

private def takeString (res : UInt64) : BaseIO UInt64 := do
  let tag ← loadU8 res 7
  if tag != 0 then
    lean_io_result_show_error res
    leanDecRef res
    return (← c_strdup (← cstr "{\"error\":\"lean-io\"}"))
  let s ← loadU64 res 8
  let out ← c_strdup (leanStringCstr s)
  leanDecRef res
  pure out

private def dropResult (res : UInt64) : BaseIO Unit := do
  let tag ← loadU8 res 7
  if tag != 0 then
    lean_io_result_show_error res
  leanDecRef res

@[export leannative_boot]
def boot : BaseIO UInt32 := do
  let res ← leannative_app_initialize
  lean_io_mark_end_initialization
  let tag ← loadU8 res 7
  if tag != 0 then
    lean_io_result_show_error res
    leanDecRef res
    return 1
  leanDecRef res
  lean_internal_set_thread_stack_size 16777216 -- 16 MiB
  lean_init_task_manager
  let _ ← pthread_once (← symAddr "ls_ln_registered_once") (← symAddr "ls_ln_make_key")
  let key ← loadU64 (← symAddr "ls_ln_registered_key") 0
  let _ ← pthread_setspecific key 2
  pure 0

@[export leannative_start]
def start : BaseIO UInt64 := do
  enterLean
  takeString (← leannative_lean_start leanBox0)

@[export leannative_event]
def event (json : UInt64) : BaseIO UInt64 := do
  enterLean
  let sPtr ← if json != 0 then pure json else cstr ""
  takeString (← leannative_lean_event (← lean_mk_string sPtr))

@[export leannative_system]
def system (json : UInt64) : BaseIO UInt64 := do
  enterLean
  let sPtr ← if json != 0 then pure json else cstr ""
  takeString (← leannative_lean_system (← lean_mk_string sPtr))

@[export leannative_drain]
def drain : BaseIO UInt64 := do
  enterLean
  takeString (← leannative_lean_drain leanBox0)

@[export leannative_cap_result]
def capResult (json : UInt64) : BaseIO Unit := do
  enterLean
  let sPtr ← if json != 0 then pure json else cstr ""
  dropResult (← leannative_lean_cap_result (← lean_mk_string sPtr))

@[export leannative_wait]
def wait : BaseIO Unit := do
  enterLean
  dropResult (← leannative_lean_wait leanBox0)

end LeanNativeObjC.LeanNativeBridge
