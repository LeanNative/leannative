/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import Init.Data.MutByteSlice
import Init.System.Volatile

/-!
  # LeanNativeObjC.DarwinRt.FFI

  Generic `lean-silicon` `ImpureBridge` intrinsics and Apple Darwin `libSystem.B.dylib`
  POSIX / pthread / libdispatch extern declarations for zero-`libleanrt`/zero-`libgmp`/
  zero-`libuv`/zero-`libc++` Apple Silicon binaries.

  Every helper is `@[always_inline]` and `set_option compiler.extract_closed false` is used
  so runtime modules have zero `once` cells and run safely before module initialization.
-/

set_option compiler.extract_closed false

namespace LeanNativeObjC.DarwinRt.FFI

/-! ## 1. Generic `lean-silicon` `ImpureBridge` Intrinsics & `MutByteSlice` / `Volatile` Helpers -/

@[extern "__ls_cstr"]             opaque cstr            (s : @& String) : BaseIO UInt64
@[extern "__ls_sym_addr"]         opaque symAddr         (sym : @& String) : BaseIO UInt64
@[extern "__ls_alloca"]           opaque alloca          (sizeBytes : UInt64) : BaseIO UInt64
@[always_inline] def memZero  (ptr sizeBytes : UInt64) : BaseIO Unit   := MutByteSlice.zeroLoop ptr sizeBytes.toUInt32
@[always_inline] def mutSlice (ptr : UInt64) (len : UInt32) : MutByteSlice := MutByteSlice.fromRawAddr ptr len
@[always_inline] def loadU8   (ptr off : UInt64) : BaseIO UInt8        := MutByteSlice.rawLoadU8 (ptr + off)
@[always_inline] def loadU16  (ptr off : UInt64) : BaseIO UInt16       := MutByteSlice.rawLoadU16LE (ptr + off)
@[always_inline] def loadU32  (ptr off : UInt64) : BaseIO UInt32       := MutByteSlice.rawLoadU32LE (ptr + off)
@[always_inline] def loadU64  (ptr off : UInt64) : BaseIO UInt64       := MutByteSlice.rawLoadU64LE (ptr + off)
@[always_inline] def storeU8  (ptr off : UInt64) (v : UInt8)  : BaseIO Unit := MutByteSlice.rawStoreU8 (ptr + off) v
@[always_inline] def storeU16 (ptr off : UInt64) (v : UInt16) : BaseIO Unit := MutByteSlice.rawStoreU16LE (ptr + off) v
@[always_inline] def storeU32 (ptr off : UInt64) (v : UInt32) : BaseIO Unit := MutByteSlice.rawStoreU32LE (ptr + off) v
@[always_inline] def storeU64 (ptr off : UInt64) (v : UInt64) : BaseIO Unit := MutByteSlice.rawStoreU64LE (ptr + off) v
@[always_inline] def vloadU8   (ptr off : UInt64) : BaseIO UInt8  := Volatile.load8 (ptr + off)
@[always_inline] def vloadU16  (ptr off : UInt64) : BaseIO UInt16 := Volatile.load16 (ptr + off)
@[always_inline] def vloadU32  (ptr off : UInt64) : BaseIO UInt32 := Volatile.load32 (ptr + off)
@[always_inline] def vloadU64  (ptr off : UInt64) : BaseIO UInt64 := Volatile.load64 (ptr + off)
@[always_inline] def vstoreU8  (ptr off : UInt64) (v : UInt8)  : BaseIO Unit := Volatile.store8 (ptr + off) v
@[always_inline] def vstoreU16 (ptr off : UInt64) (v : UInt16) : BaseIO Unit := Volatile.store16 (ptr + off) v
@[always_inline] def vstoreU32 (ptr off : UInt64) (v : UInt32) : BaseIO Unit := Volatile.store32 (ptr + off) v
@[always_inline] def vstoreU64 (ptr off : UInt64) (v : UInt64) : BaseIO Unit := Volatile.store64 (ptr + off) v
@[always_inline] def memoryFence : BaseIO Unit := Volatile.fence
@[always_inline] def spinPause   : BaseIO Unit := Volatile.cpuPause
@[extern "__ls_sext32"]           opaque sext32          (x : UInt32) : BaseIO UInt64
@[extern "__ls_slt"]              opaque slt             (a b : UInt64) : BaseIO Bool
@[extern "__ls_sgt"]              opaque sgt             (a b : UInt64) : BaseIO Bool
@[extern "__ls_trap"]             opaque trap            : BaseIO Unit
@[extern "__ls_call_ind1"]        opaque callInd1        (fn a0 : UInt64) : BaseIO UInt64
@[extern "__ls_call_ind1_v"]      opaque callInd1V       (fn a0 : UInt64) : BaseIO Unit
@[extern "__ls_lean_inc"]         opaque leanInc         (obj : UInt64) : BaseIO Unit
@[extern "__ls_lean_dec"]         opaque leanDec         (obj : UInt64) : BaseIO Unit
@[extern "__ls_lean_dec_ref"]     opaque leanDecRef      (obj : UInt64) : BaseIO Unit
/-- Atomic 32-bit fetch-add (`LDADDAL` on ARM64 LSE), returning the PREVIOUS 32-bit value. -/
@[extern "__ls_atomic_fetch_add32"] opaque atomicFetchAdd32 (addr : UInt64) (delta : UInt32) : BaseIO UInt32
/-- Atomic 32-bit exchange (`SWPAL` on ARM64 LSE), returning the PREVIOUS 32-bit value. -/
@[extern "__ls_atomic_xchg32"]      opaque atomicXchg32      (addr : UInt64) (val : UInt32)   : BaseIO UInt32

/-! ## 2. Apple Darwin `libSystem.B.dylib` POSIX / pthread / libdispatch Externs -/

-- Allocator & memory
@[extern "malloc"]   opaque c_malloc  (sz : UInt64) : BaseIO UInt64
@[extern "calloc"]   opaque c_calloc  (n sz : UInt64) : BaseIO UInt64
@[extern "realloc"]  opaque c_realloc (ptr sz : UInt64) : BaseIO UInt64
@[extern "free"]     opaque c_free    (ptr : UInt64) : BaseIO Unit
@[extern "memcpy"]   opaque c_memcpy  (dst src n : UInt64) : BaseIO UInt64
@[extern "memmove"]  opaque c_memmove (dst src n : UInt64) : BaseIO UInt64
@[extern "memcmp"]   opaque c_memcmp  (a b n : UInt64) : BaseIO UInt32
@[extern "strlen"]   opaque c_strlen  (s : UInt64) : BaseIO UInt64
@[extern "abort"]    opaque c_abort   : BaseIO Unit
@[extern "__error"]  opaque c_errno_ptr : BaseIO UInt64

-- Stdio & FILE*
@[extern "fopen"]    opaque c_fopen   (path mode : UInt64) : BaseIO UInt64
@[extern "fclose"]   opaque c_fclose  (fp : UInt64) : BaseIO UInt32
@[extern "fread"]    opaque c_fread   (ptr sz nmemb fp : UInt64) : BaseIO UInt64
@[extern "fwrite"]   opaque c_fwrite  (ptr sz nmemb fp : UInt64) : BaseIO UInt64
@[extern "fflush"]   opaque c_fflush  (fp : UInt64) : BaseIO UInt32
@[extern "ferror"]   opaque c_ferror  (fp : UInt64) : BaseIO UInt32
@[extern "feof"]     opaque c_feof    (fp : UInt64) : BaseIO UInt32
@[extern "getline"]  opaque c_getline (lineptr nptr fp : UInt64) : BaseIO UInt64
@[extern "fileno"]   opaque c_fileno  (fp : UInt64) : BaseIO UInt32
@[extern "isatty"]   opaque c_isatty  (fd : UInt32) : BaseIO UInt32

-- Filesystem, env, time, random
@[extern "mkdir"]         opaque c_mkdir         (path : UInt64) (mode : UInt32) : BaseIO UInt32
@[extern "rmdir"]         opaque c_rmdir         (path : UInt64) : BaseIO UInt32
@[extern "unlink"]        opaque c_unlink        (path : UInt64) : BaseIO UInt32
@[extern "rename"]        opaque c_rename        (old new_ : UInt64) : BaseIO UInt32
@[extern "stat"]          opaque c_stat          (path stBuf : UInt64) : BaseIO UInt32
@[extern "lstat"]         opaque c_lstat         (path stBuf : UInt64) : BaseIO UInt32
@[extern "opendir"]       opaque c_opendir       (path : UInt64) : BaseIO UInt64
@[extern "readdir"]       opaque c_readdir       (dirp : UInt64) : BaseIO UInt64
@[extern "closedir"]      opaque c_closedir      (dirp : UInt64) : BaseIO UInt32
@[extern "getenv"]        opaque c_getenv        (name : UInt64) : BaseIO UInt64
@[extern "clock_gettime"] opaque c_clock_gettime (clkId : UInt32) (tsPtr : UInt64) : BaseIO UInt32
@[extern "nanosleep"]     opaque c_nanosleep     (req rem : UInt64) : BaseIO UInt32
@[extern "sched_yield"]   opaque c_sched_yield   : BaseIO UInt32
@[extern "arc4random_buf"] opaque c_arc4random_buf (buf sz : UInt64) : BaseIO Unit

-- pthread & libdispatch (GCD)
@[extern "pthread_once"]            opaque c_pthread_once            (once initFn : UInt64) : BaseIO UInt32
@[extern "pthread_mutex_init"]      opaque c_pthread_mutex_init      (m attr : UInt64) : BaseIO UInt32
@[extern "pthread_mutex_destroy"]   opaque c_pthread_mutex_destroy   (m : UInt64) : BaseIO UInt32
@[extern "pthread_mutex_lock"]      opaque c_pthread_mutex_lock      (m : UInt64) : BaseIO UInt32
@[extern "pthread_mutex_unlock"]    opaque c_pthread_mutex_unlock    (m : UInt64) : BaseIO UInt32
@[extern "pthread_cond_init"]       opaque c_pthread_cond_init       (c attr : UInt64) : BaseIO UInt32
@[extern "pthread_cond_destroy"]    opaque c_pthread_cond_destroy    (c : UInt64) : BaseIO UInt32
@[extern "pthread_cond_wait"]       opaque c_pthread_cond_wait       (c m : UInt64) : BaseIO UInt32
@[extern "pthread_cond_broadcast"]    opaque c_pthread_cond_broadcast    (c : UInt64) : BaseIO UInt32
@[extern "pthread_attr_init"]         opaque c_pthread_attr_init         (attr : UInt64) : BaseIO UInt32
@[extern "pthread_attr_destroy"]      opaque c_pthread_attr_destroy      (attr : UInt64) : BaseIO UInt32
@[extern "pthread_attr_setdetachstate"] opaque c_pthread_attr_setdetachstate (attr : UInt64) (state : UInt32) : BaseIO UInt32
@[extern "pthread_attr_setstacksize"] opaque c_pthread_attr_setstacksize (attr sz : UInt64) : BaseIO UInt32
@[extern "pthread_create"]            opaque c_pthread_create            (tid attr start arg : UInt64) : BaseIO UInt32
@[extern "pthread_key_create"]        opaque c_pthread_key_create        (key dtor : UInt64) : BaseIO UInt32
@[extern "pthread_getspecific"]       opaque c_pthread_getspecific       (key : UInt64) : BaseIO UInt64
@[extern "pthread_setspecific"]       opaque c_pthread_setspecific       (key val : UInt64) : BaseIO UInt32
@[extern "dispatch_get_global_queue"] opaque c_dispatch_get_global_queue (ident flags : UInt64) : BaseIO UInt64
@[extern "dispatch_async_f"]        opaque c_dispatch_async_f        (queue ctx work : UInt64) : BaseIO Unit

-- Lean runtime & Init callbacks
@[extern "lean_alloc_object"]        opaque rt_alloc_object        (sz : UInt64) : BaseIO UInt64
@[extern "lean_free_object"]         opaque rt_free_object         (o : UInt64) : BaseIO Unit
@[extern "lean_mark_mt"]             opaque rt_mark_mt             (o : UInt64) : BaseIO Unit
@[extern "lean_mark_persistent"]     opaque rt_mark_persistent     (o : UInt64) : BaseIO Unit
@[extern "lean_apply_1"]             opaque rt_apply_1             (f a : UInt64) : BaseIO UInt64
@[extern "lean_apply_2"]             opaque rt_apply_2             (f a b : UInt64) : BaseIO UInt64
@[extern "lean_mk_string"]           opaque rt_mk_string           (s : UInt64) : BaseIO UInt64
@[extern "lean_mk_string_from_bytes"] opaque rt_mk_string_from_bytes (s sz : UInt64) : BaseIO UInt64
@[extern "lean_mk_array"]            opaque rt_mk_array            (n v : UInt64) : BaseIO UInt64
@[extern "lean_array_push"]          opaque rt_array_push          (arr v : UInt64) : BaseIO UInt64
@[extern "lean_big_int64_to_int"]    opaque rt_big_int64_to_int    (n : UInt64) : BaseIO UInt64
@[extern "lean_stream_of_handle"]    opaque rt_stream_of_handle    (h : UInt64) : BaseIO UInt64
@[extern "lean_io_error_to_string"]  opaque rt_io_error_to_string  (e : UInt64) : BaseIO UInt64
@[extern "lean_io_eprintln"]         opaque rt_io_eprintln         (s : UInt64) : BaseIO UInt64
@[extern "lean_register_external_class"] opaque rt_register_external_class (fin foreach : UInt64) : BaseIO UInt64
@[extern "lean_internal_panic_out_of_memory"] opaque rt_oom : BaseIO Unit

/-! ## 3. Exact Darwin ARM64 Constants & Lean 4 Object ABI Helpers -/

abbrev applePthreadOnceInitBytes : Array UInt8 :=
  #[0xBA, 0xBC, 0xB1, 0x30, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]

abbrev leanBox0 : UInt64 := 1
abbrev tagClosure     : UInt8 := 245
abbrev tagArray       : UInt8 := 246
abbrev tagStructArray : UInt8 := 247
abbrev tagScalarArray : UInt8 := 248
abbrev tagString      : UInt8 := 249
abbrev tagMPZ         : UInt8 := 250
abbrev tagThunk       : UInt8 := 251
abbrev tagTask        : UInt8 := 252
abbrev tagRef         : UInt8 := 253
abbrev tagExternal    : UInt8 := 254

@[always_inline] def isScalar (o : UInt64) : Bool := (o &&& 1) != 0
@[always_inline] def boxNat (n : UInt64) : UInt64 := (n <<< 1) ||| 1
@[always_inline] def unboxNat (o : UInt64) : UInt64 := o >>> 1

@[always_inline] def getErrno : BaseIO UInt32 := do
  loadU32 (← c_errno_ptr) 0

@[always_inline] def setErrno (e : UInt32) : BaseIO Unit := do
  storeU32 (← c_errno_ptr) 0 e

@[always_inline] def allocCtor1 (tag : UInt8) (f0 : UInt64) : BaseIO UInt64 := do
  let o ← rt_alloc_object 16
  storeU32 o 0 1
  storeU16 o 4 0
  storeU8 o 6 1
  storeU8 o 7 tag
  storeU64 o 8 f0
  pure o

@[always_inline] def allocCtor2 (tag : UInt8) (f0 f1 : UInt64) : BaseIO UInt64 := do
  let o ← rt_alloc_object 24
  storeU32 o 0 1
  storeU16 o 4 0
  storeU8 o 6 2
  storeU8 o 7 tag
  storeU64 o 8 f0
  storeU64 o 16 f1
  pure o

@[always_inline] def ioOk (v : UInt64) : BaseIO UInt64 := allocCtor1 0 v
@[always_inline] def ioErr (e : UInt64) : BaseIO UInt64 := allocCtor1 1 e
@[always_inline] def optSome (v : UInt64) : BaseIO UInt64 := allocCtor1 1 v

@[always_inline] def allocExternal (cls data : UInt64) : BaseIO UInt64 := do
  let o ← rt_alloc_object 24
  storeU32 o 0 1
  storeU16 o 4 0
  storeU8 o 6 0
  storeU8 o 7 tagExternal
  storeU64 o 8 cls
  storeU64 o 16 data
  pure o

@[always_inline] def allocByteArray (cap : UInt64) : BaseIO UInt64 := do
  let o ← rt_alloc_object (24 + cap)
  storeU32 o 0 1
  storeU16 o 4 0
  storeU8 o 6 1
  storeU8 o 7 tagScalarArray
  storeU64 o 8 0
  storeU64 o 16 cap
  pure o

@[always_inline] def int64ToLeanInt (n : UInt64) : BaseIO UInt64 := do
  -- Small signed 32-bit fits in tagged scalar: (int64_t)(int32_t)n == n
  let sext ← sext32 n.toUInt32
  if sext == n then
    pure (((n &&& 0xFFFFFFFF) <<< 1) ||| 1)
  else
    rt_big_int64_to_int n

end LeanNativeObjC.DarwinRt.FFI
