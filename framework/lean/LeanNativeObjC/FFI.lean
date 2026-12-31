/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import Init.Data.MutByteSlice
import Init.System.Volatile
import LeanNativeObjC.Bindings

/-!
  # LeanNativeObjC.FFI

  Generic `lean-silicon` `ImpureBridge` FFI primitives for native ARM64 Darwin Objective-C,
  AAPCS64 HFA (`CGPoint`/`CGSize`/`CGRect`/`UIEdgeInsets`), ARC, Blocks, and legacy C/Swift
  `@_cdecl` adapters.

  Design rules for freestanding zero-`libleanrt` Mach-O bundles (such as `LNMenuBar.bundle`):
  - Every primitive returning a raw pointer/address/float constant lives in `BaseIO` so Lean's
    `ExtractClosed` pass never hoists calls into `lean_*_once` closed terms.
  - Every `String` parameter is borrowed (`@& String`) and wrapped in `@[always_inline]` helpers
    so `ImpureBridge` sees compile-time string literals directly and emits `.strAddr` / `.globalAddr`
    without retaining, releasing, or allocating `lean_string_object` values.
  - Every helper in this module is `@[always_inline]` so downstream modules compiled with
    `lean-silicon --no-init --no-main --no-boxed compile-file` have zero external dependencies
    on `LeanNativeObjC.FFI` or `LeanNativeObjC.Bindings`.
-/

namespace LeanNativeObjC.FFI

open LeanNativeObjC.Bindings

/-! ## 1. Generic `lean-silicon` `ImpureBridge` Intrinsics (`__ls_*`) -/

/-- Address of a NUL-terminated UTF-8 C string (`.strAddr` for literals, `s + 32` for runtime strings). -/
@[extern "__ls_cstr"]
opaque cstr (s : @& String) : BaseIO UInt64

/-- Address of a linker symbol (`.globalAddr`). `sym` must resolve to a compile-time string literal. -/
@[extern "__ls_sym_addr"]
opaque symAddr (sym : @& String) : BaseIO UInt64

/-- Allocate `sizeBytes` bytes on the current stack frame (8-byte aligned). `sizeBytes` must be a constant. -/
@[extern "__ls_alloca"]
opaque alloca (sizeBytes : UInt64) : BaseIO UInt64

/-- Zero `sizeBytes` bytes starting at `ptr` via freestanding `MutByteSlice.zeroLoop`. -/
@[always_inline] def memZero (ptr sizeBytes : UInt64) : BaseIO Unit :=
  MutByteSlice.zeroLoop ptr sizeBytes.toUInt32

/-- Borrowed mutable byte slice view over `[ptr, ptr + len)`. -/
@[always_inline] def mutSlice (ptr : UInt64) (len : UInt32) : MutByteSlice :=
  MutByteSlice.fromRawAddr ptr len

@[always_inline] def loadU8  (ptr off : UInt64) : BaseIO UInt8  := MutByteSlice.rawLoadU8 (ptr + off)
@[always_inline] def loadU16 (ptr off : UInt64) : BaseIO UInt16 := MutByteSlice.rawLoadU16LE (ptr + off)
@[always_inline] def loadU32 (ptr off : UInt64) : BaseIO UInt32 := MutByteSlice.rawLoadU32LE (ptr + off)
@[always_inline] def loadU64 (ptr off : UInt64) : BaseIO UInt64 := MutByteSlice.rawLoadU64LE (ptr + off)
@[extern "__ls_load_f64"] opaque loadF64 (ptr off : UInt64) : BaseIO Float

@[always_inline] def storeU8  (ptr off : UInt64) (v : UInt8)  : BaseIO Unit := MutByteSlice.rawStoreU8 (ptr + off) v
@[always_inline] def storeU16 (ptr off : UInt64) (v : UInt16) : BaseIO Unit := MutByteSlice.rawStoreU16LE (ptr + off) v
@[always_inline] def storeU32 (ptr off : UInt64) (v : UInt32) : BaseIO Unit := MutByteSlice.rawStoreU32LE (ptr + off) v
@[always_inline] def storeU64 (ptr off : UInt64) (v : UInt64) : BaseIO Unit := MutByteSlice.rawStoreU64LE (ptr + off) v
@[extern "__ls_store_f64"] opaque storeF64 (ptr off : UInt64) (v : Float)  : BaseIO Unit

-- Volatile loads, stores, and hardware memory barriers (`Init.System.Volatile`)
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

/-- Materialize an IEEE-754 `f64` from its raw 64-bit representation inside `BaseIO` (never hoisted). -/
@[extern "__ls_f64_bits"] opaque f64OfBits (bits : UInt64) : BaseIO Float

/-- Truncating conversion `double -> int64_t`. -/
@[extern "__ls_f64_to_i64"] opaque f64ToI64 (x : Float) : BaseIO UInt64

/-- Sign-extend 32-bit value to 64-bit. -/
@[extern "__ls_sext32"] opaque sext32 (x : UInt32) : BaseIO UInt64

/-- Signed 64-bit `<` comparison (`NSInteger < 0`, `ptrdiff_t`, etc.). -/
@[extern "__ls_slt"] opaque slt (a b : UInt64) : BaseIO Bool

/-- Signed 64-bit `>` comparison (`ptrdiff_t > 0`, etc.). -/
@[extern "__ls_sgt"] opaque sgt (a b : UInt64) : BaseIO Bool

/-- Emit hardware trap (`brk #1` / `ud2`). -/
@[extern "__ls_trap"] opaque trap : BaseIO Unit

-- Indirect function-pointer calls (used for Objective-C Block `invoke` pointers & C callbacks)
@[extern "__ls_call_ind0"]   opaque callInd0  (fn : UInt64) : BaseIO UInt64
@[extern "__ls_call_ind1"]   opaque callInd1  (fn a0 : UInt64) : BaseIO UInt64
@[extern "__ls_call_ind2"]   opaque callInd2  (fn a0 a1 : UInt64) : BaseIO UInt64
@[extern "__ls_call_ind3"]   opaque callInd3  (fn a0 a1 a2 : UInt64) : BaseIO UInt64
@[extern "__ls_call_ind4"]   opaque callInd4  (fn a0 a1 a2 a3 : UInt64) : BaseIO UInt64
@[extern "__ls_call_ind1_v"] opaque callInd1V (fn a0 : UInt64) : BaseIO Unit
@[extern "__ls_call_ind2_v"] opaque callInd2V (fn a0 a1 : UInt64) : BaseIO Unit
@[extern "__ls_call_ind3_v"] opaque callInd3V (fn a0 a1 a2 : UInt64) : BaseIO Unit

-- Generic Lean runtime RC intrinsics (for bridges that link `libleanrt`)
@[extern "__ls_lean_inc"]     opaque leanInc    (obj : UInt64) : BaseIO Unit
@[extern "__ls_lean_dec"]     opaque leanDec    (obj : UInt64) : BaseIO Unit
@[extern "__ls_lean_dec_ref"] opaque leanDecRef (obj : UInt64) : BaseIO Unit

-- Generic AAPCS64 HFA `objc_msgSend` return intrinsics (`2×f64` = `CGPoint`/`CGSize`, `4×f64` = `CGRect`/`UIEdgeInsets`)
@[extern "__ls_objc_send_ret_hfa2"] opaque objcSendRetHfa2 (recv sel : UInt64) : BaseIO UInt64
@[extern "__ls_objc_send_ret_hfa4"] opaque objcSendRetHfa4 (recv sel : UInt64) : BaseIO UInt64

/-! ## 2. Standard Darwin Runtime, ObjC, ARC, GCD, pthread, and libc Externs -/

@[extern "objc_getClass"]         opaque objc_getClass         (name : UInt64) : BaseIO UInt64
@[extern "object_getClass"]       opaque object_getClass       (obj : UInt64) : BaseIO UInt64
@[extern "sel_registerName"]      opaque sel_registerName      (name : UInt64) : BaseIO UInt64
@[extern "objc_allocateClassPair"] opaque objc_allocateClassPair (sup name extra : UInt64) : BaseIO UInt64
@[extern "class_addIvar"]         opaque class_addIvar         (cls name sz align types : UInt64) : BaseIO UInt8
@[extern "class_addMethod"]       opaque class_addMethod       (cls sel imp types : UInt64) : BaseIO UInt8
@[extern "objc_registerClassPair"] opaque objc_registerClassPair (cls : UInt64) : BaseIO Unit
@[extern "objc_getProtocol"]      opaque objc_getProtocol      (name : UInt64) : BaseIO UInt64
@[extern "class_addProtocol"]     opaque class_addProtocol     (cls proto : UInt64) : BaseIO UInt8

@[extern "objc_msgSend"] opaque objc_msgSend0  (recv sel : UInt64) : BaseIO UInt64
@[extern "objc_msgSend"] opaque objc_msgSend1  (recv sel a0 : UInt64) : BaseIO UInt64
@[extern "objc_msgSend"] opaque objc_msgSend2  (recv sel a0 a1 : UInt64) : BaseIO UInt64
@[extern "objc_msgSend"] opaque objc_msgSend3  (recv sel a0 a1 a2 : UInt64) : BaseIO UInt64
@[extern "objc_msgSend"] opaque objc_msgSend4  (recv sel a0 a1 a2 a3 : UInt64) : BaseIO UInt64
@[extern "objc_msgSend"] opaque objc_msgSend0V (recv sel : UInt64) : BaseIO Unit
@[extern "objc_msgSend"] opaque objc_msgSend1V (recv sel a0 : UInt64) : BaseIO Unit
@[extern "objc_msgSend"] opaque objc_msgSend2V (recv sel a0 a1 : UInt64) : BaseIO Unit
@[extern "objc_msgSend"] opaque objc_msgSend3V (recv sel a0 a1 a2 : UInt64) : BaseIO Unit
@[extern "objc_msgSend"] opaque objc_msgSend4V (recv sel a0 a1 a2 a3 : UInt64) : BaseIO Unit
@[extern "objc_msgSend"] opaque objc_msgSend1F64  (recv sel : UInt64) (a0 : Float) : BaseIO UInt64
@[extern "objc_msgSend"] opaque objc_msgSend2F64V (recv sel : UInt64) (d0 d1 : Float) : BaseIO Unit
@[extern "objc_msgSend"] opaque objc_msgSend4F64V (recv sel : UInt64) (d0 d1 d2 d3 : Float) : BaseIO Unit
@[extern "objc_msgSend"] opaque objc_msgSendSelObjF64ObjV (recv sel a0 a1 : UInt64) (a2 : Float) (a3 : UInt64) : BaseIO Unit

@[extern "objc_msgSendSuper"] opaque objc_msgSendSuper0  (sup sel : UInt64) : BaseIO UInt64
@[extern "objc_msgSendSuper"] opaque objc_msgSendSuper1  (sup sel a0 : UInt64) : BaseIO UInt64
@[extern "objc_msgSendSuper"] opaque objc_msgSendSuper2  (sup sel a0 a1 : UInt64) : BaseIO UInt64
@[extern "objc_msgSendSuper"] opaque objc_msgSendSuper0V (sup sel : UInt64) : BaseIO Unit
@[extern "objc_msgSendSuper"] opaque objc_msgSendSuper1V (sup sel a0 : UInt64) : BaseIO Unit
@[extern "objc_msgSendSuper"] opaque objc_msgSendSuper2V (sup sel a0 a1 : UInt64) : BaseIO Unit

@[extern "objc_retain"]                       opaque arcRetain                     (obj : UInt64) : BaseIO UInt64
@[extern "objc_release"]                      opaque arcRelease                    (obj : UInt64) : BaseIO Unit
@[extern "objc_autorelease"]                  opaque arcAutorelease                (obj : UInt64) : BaseIO UInt64
@[extern "objc_autoreleaseReturnValue"]       opaque arcAutoreleaseReturnValue     (obj : UInt64) : BaseIO UInt64
@[extern "objc_retainAutoreleasedReturnValue"] opaque arcRetainAutoreleasedReturnValue (obj : UInt64) : BaseIO UInt64
@[extern "objc_storeStrong"]                  opaque arcStoreStrong                (addr val : UInt64) : BaseIO Unit
@[extern "objc_autoreleasePoolPush"]          opaque arcPoolPush                   : BaseIO UInt64
@[extern "objc_autoreleasePoolPop"]           opaque arcPoolPop                    (pool : UInt64) : BaseIO Unit
@[extern "objc_getAssociatedObject"]          opaque objc_getAssociatedObject      (obj key : UInt64) : BaseIO UInt64
@[extern "objc_setAssociatedObject"]          opaque objc_setAssociatedObject      (obj key val policy : UInt64) : BaseIO Unit

@[extern "_Block_copy"]    opaque blockCopy    (blk : UInt64) : BaseIO UInt64
@[extern "_Block_release"] opaque blockRelease (blk : UInt64) : BaseIO Unit

@[extern "NSClassFromString"] opaque NSClassFromString (name : UInt64) : BaseIO UInt64
@[extern "NSStringFromClass"] opaque NSStringFromClass (cls : UInt64) : BaseIO UInt64

@[extern "dispatch_once"] opaque dispatch_once (predicate block : UInt64) : BaseIO Unit
@[extern "dispatch_sync"] opaque dispatch_sync (queue block : UInt64) : BaseIO Unit

@[extern "pthread_once"]        opaque pthread_once        (once initFn : UInt64) : BaseIO UInt32
@[extern "pthread_key_create"]  opaque pthread_key_create  (keyPtr dtor : UInt64) : BaseIO UInt32
@[extern "pthread_getspecific"] opaque pthread_getspecific (key : UInt64) : BaseIO UInt64
@[extern "pthread_setspecific"] opaque pthread_setspecific (key val : UInt64) : BaseIO UInt32

@[extern "UIApplicationMain"] opaque UIApplicationMain (argc : UInt32) (argv principalCls delegateCls : UInt64) : BaseIO UInt32

@[extern "malloc"] opaque c_malloc (sz : UInt64) : BaseIO UInt64
@[extern "free"]   opaque c_free   (ptr : UInt64) : BaseIO Unit
@[extern "memcpy"] opaque c_memcpy (dst src n : UInt64) : BaseIO UInt64
@[extern "strdup"] opaque c_strdup (s : UInt64) : BaseIO UInt64

/-! ## 3. Strongly-Typed `@[always_inline]` Objective-C, HFA, ARC & Block Helpers -/

@[always_inline] def objcClass (name : @& String) : BaseIO UInt64 := do
  objc_getClass (← cstr name)

@[always_inline] def objcSel (name : @& String) : BaseIO UInt64 := do
  sel_registerName (← cstr name)

/-- Load an external global pointer variable (e.g. `NSApp`, `UISceneWillConnectNotification`). -/
@[always_inline] def loadExtPtr (sym : @& String) : BaseIO UInt64 := do
  loadU64 (← symAddr sym) 0

@[always_inline] def msgSend0 (recv : UInt64) (selName : @& String) : BaseIO UInt64 := do
  objc_msgSend0 recv (← objcSel selName)

@[always_inline] def msgSend1 (recv : UInt64) (selName : @& String) (a0 : UInt64) : BaseIO UInt64 := do
  objc_msgSend1 recv (← objcSel selName) a0

@[always_inline] def msgSend2 (recv : UInt64) (selName : @& String) (a0 a1 : UInt64) : BaseIO UInt64 := do
  objc_msgSend2 recv (← objcSel selName) a0 a1

@[always_inline] def msgSend3 (recv : UInt64) (selName : @& String) (a0 a1 a2 : UInt64) : BaseIO UInt64 := do
  objc_msgSend3 recv (← objcSel selName) a0 a1 a2

@[always_inline] def msgSend4 (recv : UInt64) (selName : @& String) (a0 a1 a2 a3 : UInt64) : BaseIO UInt64 := do
  objc_msgSend4 recv (← objcSel selName) a0 a1 a2 a3

@[always_inline] def msgSend0V (recv : UInt64) (selName : @& String) : BaseIO Unit := do
  objc_msgSend0V recv (← objcSel selName)

@[always_inline] def msgSend1V (recv : UInt64) (selName : @& String) (a0 : UInt64) : BaseIO Unit := do
  objc_msgSend1V recv (← objcSel selName) a0

@[always_inline] def msgSend2V (recv : UInt64) (selName : @& String) (a0 a1 : UInt64) : BaseIO Unit := do
  objc_msgSend2V recv (← objcSel selName) a0 a1

@[always_inline] def msgSend3V (recv : UInt64) (selName : @& String) (a0 a1 a2 : UInt64) : BaseIO Unit := do
  objc_msgSend3V recv (← objcSel selName) a0 a1 a2

@[always_inline] def msgSend4V (recv : UInt64) (selName : @& String) (a0 a1 a2 a3 : UInt64) : BaseIO Unit := do
  objc_msgSend4V recv (← objcSel selName) a0 a1 a2 a3

-- Strongly-typed message sends driven by Clang-AST-generated `MethodSig` descriptors
@[always_inline] def sendSig0 {cls : String} (recv : UInt64) (sig : MethodSig cls) : BaseIO UInt64 := do
  objc_msgSend0 recv (← objcSel sig.selector)

@[always_inline] def sendSig1 {cls : String} (recv : UInt64) (sig : MethodSig cls) (a0 : UInt64) : BaseIO UInt64 := do
  objc_msgSend1 recv (← objcSel sig.selector) a0

@[always_inline] def sendSig2 {cls : String} (recv : UInt64) (sig : MethodSig cls) (a0 a1 : UInt64) : BaseIO UInt64 := do
  objc_msgSend2 recv (← objcSel sig.selector) a0 a1

@[always_inline] def sendSig3 {cls : String} (recv : UInt64) (sig : MethodSig cls) (a0 a1 a2 : UInt64) : BaseIO UInt64 := do
  objc_msgSend3 recv (← objcSel sig.selector) a0 a1 a2

@[always_inline] def sendSig4 {cls : String} (recv : UInt64) (sig : MethodSig cls) (a0 a1 a2 a3 : UInt64) : BaseIO UInt64 := do
  objc_msgSend4 recv (← objcSel sig.selector) a0 a1 a2 a3

@[always_inline] def sendSig0V {cls : String} (recv : UInt64) (sig : MethodSig cls) : BaseIO Unit := do
  objc_msgSend0V recv (← objcSel sig.selector)

@[always_inline] def sendSig1V {cls : String} (recv : UInt64) (sig : MethodSig cls) (a0 : UInt64) : BaseIO Unit := do
  objc_msgSend1V recv (← objcSel sig.selector) a0

@[always_inline] def sendSig2V {cls : String} (recv : UInt64) (sig : MethodSig cls) (a0 a1 : UInt64) : BaseIO Unit := do
  objc_msgSend2V recv (← objcSel sig.selector) a0 a1

@[always_inline] def sendSig3V {cls : String} (recv : UInt64) (sig : MethodSig cls) (a0 a1 a2 : UInt64) : BaseIO Unit := do
  objc_msgSend3V recv (← objcSel sig.selector) a0 a1 a2

@[always_inline] def sendSig4V {cls : String} (recv : UInt64) (sig : MethodSig cls) (a0 a1 a2 a3 : UInt64) : BaseIO Unit := do
  objc_msgSend4V recv (← objcSel sig.selector) a0 a1 a2 a3

@[always_inline] def sendSig1F64 {cls : String} (recv : UInt64) (sig : MethodSig cls) (a0 : Float) : BaseIO UInt64 := do
  objc_msgSend1F64 recv (← objcSel sig.selector) a0

-- Value-typed AAPCS64 HFA message sends (`CGPoint`, `CGSize`, `CGRect`, `UIEdgeInsets` unboxed in `d0..d3`)
@[always_inline] def sendSigCGPoint {cls : String} (recv : UInt64) (sig : MethodSig cls) : BaseIO CGPoint := do
  let p ← objcSendRetHfa2 recv (← objcSel sig.selector)
  pure { x := ← loadF64 p 0, y := ← loadF64 p 8 }

@[always_inline] def sendSigCGSize {cls : String} (recv : UInt64) (sig : MethodSig cls) : BaseIO CGSize := do
  let p ← objcSendRetHfa2 recv (← objcSel sig.selector)
  pure { width := ← loadF64 p 0, height := ← loadF64 p 8 }

@[always_inline] def sendSigCGRect {cls : String} (recv : UInt64) (sig : MethodSig cls) : BaseIO CGRect := do
  let p ← objcSendRetHfa4 recv (← objcSel sig.selector)
  pure {
    origin := { x := ← loadF64 p 0, y := ← loadF64 p 8 }
    size   := { width := ← loadF64 p 16, height := ← loadF64 p 24 }
  }

@[always_inline] def sendSigUIEdgeInsets {cls : String} (recv : UInt64) (sig : MethodSig cls) : BaseIO UIEdgeInsets := do
  let p ← objcSendRetHfa4 recv (← objcSel sig.selector)
  pure {
    top    := ← loadF64 p 0
    left   := ← loadF64 p 8
    bottom := ← loadF64 p 16
    right  := ← loadF64 p 24
  }

@[always_inline] def sendSigSetCGPoint {cls : String} (recv : UInt64) (sig : MethodSig cls) (pt : CGPoint) : BaseIO Unit := do
  objc_msgSend2F64V recv (← objcSel sig.selector) pt.x pt.y

@[always_inline] def sendSigSetCGSize {cls : String} (recv : UInt64) (sig : MethodSig cls) (sz : CGSize) : BaseIO Unit := do
  objc_msgSend2F64V recv (← objcSel sig.selector) sz.width sz.height

@[always_inline] def sendSigSetCGRect {cls : String} (recv : UInt64) (sig : MethodSig cls) (r : CGRect) : BaseIO Unit := do
  objc_msgSend4F64V recv (← objcSel sig.selector) r.origin.x r.origin.y r.size.width r.size.height

@[always_inline] def sendSigSetUIEdgeInsets {cls : String} (recv : UInt64) (sig : MethodSig cls) (ins : UIEdgeInsets) : BaseIO Unit := do
  objc_msgSend4F64V recv (← objcSel sig.selector) ins.top ins.left ins.bottom ins.right

-- `super` message sends (`struct objc_super { id receiver; Class super_class; }`)
@[always_inline] def sendSuper0 (selfV : UInt64) (superName selName : @& String) : BaseIO UInt64 := do
  let supPtr ← alloca 16
  storeU64 supPtr 0 selfV
  storeU64 supPtr 8 (← objcClass superName)
  objc_msgSendSuper0 supPtr (← objcSel selName)

@[always_inline] def sendSuper1 (selfV : UInt64) (superName selName : @& String) (a0 : UInt64) : BaseIO UInt64 := do
  let supPtr ← alloca 16
  storeU64 supPtr 0 selfV
  storeU64 supPtr 8 (← objcClass superName)
  objc_msgSendSuper1 supPtr (← objcSel selName) a0

@[always_inline] def sendSuper2 (selfV : UInt64) (superName selName : @& String) (a0 a1 : UInt64) : BaseIO UInt64 := do
  let supPtr ← alloca 16
  storeU64 supPtr 0 selfV
  storeU64 supPtr 8 (← objcClass superName)
  objc_msgSendSuper2 supPtr (← objcSel selName) a0 a1

@[always_inline] def sendSuper1V (selfV : UInt64) (superName selName : @& String) (a0 : UInt64) : BaseIO Unit := do
  let supPtr ← alloca 16
  storeU64 supPtr 0 selfV
  storeU64 supPtr 8 (← objcClass superName)
  objc_msgSendSuper1V supPtr (← objcSel selName) a0

-- Associated object instance storage (ARC-safe, zero ivar-sliding fragility)
@[always_inline] def assocGet (obj : UInt64) (keySym : @& String) : BaseIO UInt64 := do
  objc_getAssociatedObject obj (← symAddr keySym)

@[always_inline] def assocSet (obj : UInt64) (keySym : @& String) (val : UInt64)
    (policy : UInt64 := Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC) : BaseIO Unit := do
  objc_setAssociatedObject obj (← symAddr keySym) val policy

-- Autorelease pool scopes
@[always_inline] def withAutoreleasePool {α : Type} (body : BaseIO α) : BaseIO α := do
  let pool ← arcPoolPush
  let r ← body
  arcPoolPop pool
  pure r

@[always_inline] def withAutoreleasePoolV (body : BaseIO Unit) : BaseIO Unit := do
  let pool ← arcPoolPush
  body
  arcPoolPop pool

-- Foundation convenience builders
@[always_inline] def nsStr (lit : @& String) : BaseIO UInt64 := do
  sendSig1 (← objcClass "NSString") NSString.cls_stringWithUTF8String_ (← cstr lit)

@[always_inline] def nsStrFromC (cptr : UInt64) : BaseIO UInt64 := do
  sendSig1 (← objcClass "NSString") NSString.cls_stringWithUTF8String_ cptr

@[always_inline] def nsNumBool (b : UInt64) : BaseIO UInt64 := do
  sendSig1 (← objcClass "NSNumber") NSNumber.cls_numberWithBool_ (b &&& 0xFF)

@[always_inline] def nsNumBoolK (b : Bool) : BaseIO UInt64 := do
  sendSig1 (← objcClass "NSNumber") NSNumber.cls_numberWithBool_ (if b then 1 else 0)

@[always_inline] def nsNumInt (n : UInt64) : BaseIO UInt64 := do
  sendSig1 (← objcClass "NSNumber") NSNumber.cls_numberWithInteger_ n

@[always_inline] def nsMutDict : BaseIO UInt64 := do
  msgSend0 (← objcClass "NSMutableDictionary") "dictionary"

@[always_inline] def nsMutArr : BaseIO UInt64 := do
  msgSend0 (← objcClass "NSMutableArray") "array"

@[always_inline] def nsMutStr : BaseIO UInt64 := do
  msgSend0 (← objcClass "NSMutableString") "string"

@[always_inline] def dictGet (d : UInt64) (key : @& String) : BaseIO UInt64 := do
  sendSig1 d NSDictionary.sel_objectForKey_ (← nsStr key)

@[always_inline] def dictSet (md : UInt64) (key : @& String) (val : UInt64) : BaseIO Unit := do
  sendSig2V md NSMutableDictionary.sel_setObject_forKey_ val (← nsStr key)

@[always_inline] def isKindOf (obj : UInt64) (clsName : @& String) : BaseIO Bool := do
  let b ← msgSend1 obj "isKindOfClass:" (← objcClass clsName)
  pure ((b &&& 0xFF) != 0)

@[always_inline] def nsStrEq (s : UInt64) (lit : @& String) : BaseIO Bool := do
  let b ← sendSig1 s NSString.sel_isEqualToString_ (← nsStr lit)
  pure ((b &&& 0xFF) != 0)

@[always_inline] def nsClassFromStr (lit : @& String) : BaseIO UInt64 := do
  NSClassFromString (← nsStr lit)

-- Block invocation & stack block initialization
@[always_inline] def invokeBlock0V (blk : UInt64) : BaseIO Unit := do
  let fnPtr ← loadU64 blk 16
  callInd1V fnPtr blk

@[always_inline] def invokeBlock1V (blk a0 : UInt64) : BaseIO Unit := do
  let fnPtr ← loadU64 blk 16
  callInd2V fnPtr blk a0

@[always_inline] def invokeBlock1 (blk a0 : UInt64) : BaseIO UInt64 := do
  let fnPtr ← loadU64 blk 16
  callInd2 fnPtr blk a0

/-- Allocate and initialize a 2-capture `_NSConcreteStackBlock` (48 bytes) on the stack. -/
@[always_inline] def initStackBlock2 (invokeSym descSym : @& String) (hasCopyDispose : Bool)
    (cap0 cap1 : UInt64) : BaseIO UInt64 := do
  let blk ← alloca 48
  storeU64 blk 0 (← symAddr "_NSConcreteStackBlock")
  let flags : UInt32 := if hasCopyDispose then 0x42000000 else 0x40000000
  storeU32 blk 8 flags
  storeU32 blk 12 0
  storeU64 blk 16 (← symAddr invokeSym)
  storeU64 blk 24 (← symAddr descSym)
  storeU64 blk 32 cap0
  storeU64 blk 40 cap1
  pure blk

/-- Register an instance method on a dynamically allocated Objective-C class pair. -/
@[always_inline] def addDynMethod (cls : UInt64) (selName types : @& String) (impSym : @& String) : BaseIO Unit := do
  let _ ← class_addMethod cls (← objcSel selName) (← symAddr impSym) (← cstr types)
  pure ()

/-- Register a class method on a dynamically allocated Objective-C class pair's metaclass. -/
@[always_inline] def addDynClassMethod (metaCls : UInt64) (selName types : @& String) (impSym : @& String) : BaseIO Unit := do
  let _ ← class_addMethod metaCls (← objcSel selName) (← symAddr impSym) (← cstr types)
  pure ()

/-- Attach an Objective-C protocol conformance to a class at runtime if the protocol is loaded. -/
@[always_inline] def attachProtocol (cls : UInt64) (protoName : @& String) : BaseIO Unit := do
  let p ← objc_getProtocol (← cstr protoName)
  if p != 0 then
    let _ ← class_addProtocol cls p
    pure ()

/-! ## 4. Generic Legacy C & Swift `@_cdecl` Wrapper Helpers (Lean 4 Object ABI) -/

/-- Exact Darwin ARM64 `PTHREAD_ONCE_INIT` (`_PTHREAD_ONCE_SIG_init = 0x30B1BCBA` LE + 8 zero opaque bytes). -/
abbrev applePthreadOnceInitBytes : Array UInt8 :=
  #[0xBA, 0xBC, 0xB1, 0x30, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]

@[extern "lean_alloc_object"]             opaque lean_alloc_object             (sz : UInt64) : BaseIO UInt64
@[extern "lean_mk_string"]                opaque lean_mk_string                (cptr : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_user_error"]         opaque lean_mk_io_user_error         (strObj : UInt64) : BaseIO UInt64
@[extern "lean_register_external_class"]  opaque lean_register_external_class  (fin foreach : UInt64) : BaseIO UInt64
@[extern "lean_internal_panic_out_of_memory"] opaque lean_internal_panic_out_of_memory : BaseIO Unit

/-- Pointer to raw bytes inside a Lean `ByteArray` (`lean_sarray_object` data at offset +24). -/
@[always_inline] def leanBytesPtr (arr : UInt64) : UInt64 := arr + 24

/-- Byte length of a Lean `ByteArray` (`lean_sarray_object.m_size` at offset +8). -/
@[always_inline] def leanBytesLen (arr : UInt64) : BaseIO UInt64 := loadU64 arr 8

/-- Pointer to UTF-8 C string inside a Lean `String` (`lean_string_object.m_data` at offset +32). -/
@[always_inline] def leanStringCstr (strObj : UInt64) : UInt64 := strObj + 32

/-- Allocate a fresh Lean `ByteArray` (`LeanScalarArray`, tag 248, elem_size 1) of length `n`. -/
@[always_inline] def leanAllocBytes (n : UInt64) : BaseIO UInt64 := do
  let o ← lean_alloc_object (24 + n)
  storeU32 o 0 1
  storeU8 o 6 1
  storeU8 o 7 248
  storeU64 o 8 n
  storeU64 o 16 n
  pure o

/-- Allocate a 1-object-field Lean constructor (`Option.some` = tag 1, `IO.Result.ok` = tag 0, `IO.Result.error` = tag 1). -/
@[always_inline] def leanAllocCtor1 (tag : UInt8) (field0 : UInt64) : BaseIO UInt64 := do
  let o ← lean_alloc_object 16
  storeU32 o 0 1
  storeU8 o 6 1
  storeU8 o 7 tag
  storeU64 o 8 field0
  pure o

/-- Allocate a Lean external object (`LeanExternal`, tag 254, `m_class` at +8, `m_data` at +16). -/
@[always_inline] def leanAllocExternal (cls data : UInt64) : BaseIO UInt64 := do
  let o ← lean_alloc_object 24
  storeU32 o 0 1
  storeU8 o 6 0
  storeU8 o 7 254
  storeU64 o 8 cls
  storeU64 o 16 data
  pure o

/-- Extract the native `void *` payload from a Lean external object. -/
@[always_inline] def leanExternalData (obj : UInt64) : BaseIO UInt64 := loadU64 obj 16

/-- `lean_box(0)` (tagged scalar `1`: `Unit.unit`, `Option.none`, `List.nil`). -/
abbrev leanBox0 : UInt64 := 1

/-- Wrap `(status == 0 ? Option.some val : Option.none)`, releasing `val` on failure. -/
@[always_inline] def leanWrapOption (status : UInt32) (val : UInt64) : BaseIO UInt64 := do
  if status == 0 then
    leanAllocCtor1 1 val
  else
    leanDec val
    pure leanBox0

end LeanNativeObjC.FFI
