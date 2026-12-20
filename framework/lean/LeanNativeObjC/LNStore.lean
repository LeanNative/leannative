/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import LeanNativeObjC.Bindings
import LeanNativeObjC.FFI

/-!
  # LeanNativeObjC.LNStore

  Pure Lean 4 native ARM64 Mach-O replacement for `LNStore.m` (130 LOC -> 0):
  `LNAccepts`, static Objective-C ABI v2 `LNStore : NSObject`, `dispatch_once` singleton block,
  `NSThread initWithBlock:` + `dispatch_sync(&_dispatch_main_q, block)`, and ARC-retaining
  `_NSConcreteStackBlock` for async capability callbacks.

  Compiled directly via `lean-silicon --no-init --no-main --no-boxed compile-file`.
-/

namespace LeanNativeObjC.LNStore

open LeanNativeObjC.Bindings
open LeanNativeObjC.FFI

@[extern "LNDecode"]              opaque LNDecode              (json : UInt64) : BaseIO UInt64
@[extern "leannative_boot"]       opaque leannative_boot       : BaseIO UInt32
@[extern "leannative_start"]      opaque leannative_start      : BaseIO UInt64
@[extern "leannative_event"]      opaque leannative_event      (json : UInt64) : BaseIO UInt64
@[extern "leannative_system"]     opaque leannative_system     (json : UInt64) : BaseIO UInt64
@[extern "leannative_drain"]      opaque leannative_drain      : BaseIO UInt64
@[extern "leannative_cap_result"] opaque leannative_cap_result (json : UInt64) : BaseIO Unit
@[extern "leannative_wait"]       opaque leannative_wait       : BaseIO Unit

def __ls_globals : Array (String × Nat × Bool × Array UInt8) := #[
  ("ls_lnstore_shared_inst", 8, false, #[]),
  ("ls_lnstore_shared_once", 8, false, #[]),
  ("ls_key_store_view",      8, false, #[]),
  ("ls_key_store_seq",       8, false, #[]),
  ("ls_key_store_failure",   8, false, #[]),
  ("ls_key_store_onChange",  8, false, #[]),
  ("ls_key_store_caps",      8, false, #[]),
  ("ls_key_store_started",   8, false, #[]),
  ("ls_key_store_booted",    8, false, #[])
]

def __ls_objc_global_blocks : Array (String × String × String) := #[
  ("ls_lnstore_once_blk",  "ls_lnstore_once_invoke",  "v8@?0"),
  ("ls_lnstore_wait_blk",  "ls_lnstore_wait_invoke",  "v8@?0"),
  ("ls_lnstore_drain_blk", "ls_lnstore_drain_invoke", "v8@?0")
]

/-- Stack-block descriptor capturing `(selfV : objcObj, capId : objcObj)` (`1 = objcObj`). -/
def __ls_objc_stack_blocks : Array (String × String × Array UInt8) := #[
  ("ls_lnstore_cap_bdesc", "v16@?0@8", #[1, 1])
]

def __ls_objc_classes : Array (String × String × Array (String × String × String × Bool)) := #[
  ("LNStore", "NSObject", #[
    ("shared",       "@16@0:8",    "ls_lnstore_shared",     true),
    ("init",         "@16@0:8",    "ls_lnstore_init",       false),
    ("view",         "@16@0:8",    "ls_lnstore_view",       false),
    ("seq",          "q16@0:8",    "ls_lnstore_seq",        false),
    ("failure",      "@16@0:8",    "ls_lnstore_failure",    false),
    ("onChange",     "@?16@0:8",   "ls_lnstore_onChange",   false),
    ("setOnChange:", "v24@0:8@?16", "ls_lnstore_setOnChange", false),
    ("start",        "v16@0:8",    "ls_lnstore_start",      false),
    ("send:event:",  "v32@0:8@16@24", "ls_lnstore_send_event", false),
    ("drain",        "v16@0:8",    "ls_lnstore_drain",      false),
    ("system:",      "v24@0:8@16", "ls_lnstore_system",     false),
    ("line:",        "@24@0:8@16", "ls_lnstore_line",       false),
    ("take:",        "@24@0:8*16", "ls_lnstore_take",       false),
    ("apply:",       "v24@0:8@16", "ls_lnstore_apply",      false)
  ])
]

def __ls_objc_imageinfo : Bool := true

private partial def walkPath (path curN i pCnt : UInt64) : BaseIO UInt64 := do
  if i < pCnt then
    let idxObj ← sendSig1 path NSArray.sel_objectAtIndex_ i
    let rawC ← dictGet curN "c"
    let cArr ← if ← isKindOf rawC "NSArray" then pure rawC else nsMutArr
    if !(← isKindOf idxObj "NSNumber") then
      return 0
    let iv ← sendSig0 idxObj NSNumber.sel_integerValue
    if ← slt iv 0 then
      return 0
    let cCnt ← sendSig0 cArr NSArray.sel_count
    if iv >= cCnt then
      return 0
    let nxt ← sendSig1 cArr NSArray.sel_objectAtIndex_ iv
    if !(← isKindOf nxt "NSDictionary") then
      return 0
    walkPath path nxt (i + 1) pCnt
  else
    pure curN

/-- `static BOOL LNAccepts(NSDictionary *view, LNPath *path, NSDictionary *event)` -/
@[export ls_lnstore_accepts]
def accepts (view path event : UInt64) : BaseIO UInt64 := do
  let pCnt ← sendSig0 path NSArray.sel_count
  let node ← walkPath path view 0 pCnt
  if node == 0 then
    return 0
  let t ← dictGet node "t"
  let evK ← dictGet event "k"
  if ← nsStrEq evK "click" then
    let isBtn ← nsStrEq t "button"
    let en := (← sendSig0 (← dictGet node "enabled") NSNumber.sel_boolValue) &&& 0xFF
    if isBtn && en != 0 then return 1
    let isScr ← nsStrEq t "screen"
    let ref := (← sendSig0 (← dictGet node "refreshable") NSNumber.sel_boolValue) &&& 0xFF
    return (if isScr && ref != 0 then 1 else 0)
  if ← nsStrEq evK "input" then
    let o1 ← nsStrEq t "field"
    let o2 ← nsStrEq t "input"
    let o3 ← nsStrEq t "document"
    return (if o1 || o2 || o3 then 1 else 0)
  if ← nsStrEq evK "submit" then
    let isF := (← nsStrEq t "field") || (← nsStrEq t "input")
    let sub := (← sendSig0 (← dictGet node "submits") NSNumber.sel_boolValue) &&& 0xFF
    return (if isF && sub != 0 then 1 else 0)
  if ← nsStrEq evK "toggle" then
    let ok := (← nsStrEq t "toggle") || (← nsStrEq t "disclosure")
    return (if ok then 1 else 0)
  if ← nsStrEq evK "select" then
    let o1 ← nsStrEq t "tabs"
    let o2 ← nsStrEq t "picker"
    let o3 ← nsStrEq t "stepper"
    return (if o1 || o2 || o3 then 1 else 0)
  if ← nsStrEq evK "dismiss" then
    let isScr ← nsStrEq t "screen"
    let back := (← sendSig0 (← dictGet node "back") NSNumber.sel_boolValue) &&& 0xFF
    if isScr && back != 0 then return 1
    let isSh ← nsStrEq t "sheet"
    let dis := (← sendSig0 (← dictGet node "dismissable") NSNumber.sel_boolValue) &&& 0xFF
    return (if isSh && dis != 0 then 1 else 0)
  pure 0

/-- `dispatch_once` singleton block invoke. -/
@[export ls_lnstore_once_invoke]
def onceInvoke (_blk : UInt64) : BaseIO Unit := do
  let alloc ← msgSend0 (← objcClass "LNStore") "alloc"
  let inst ← msgSend0 alloc "init"
  storeU64 (← symAddr "ls_lnstore_shared_inst") 0 inst

/-- `+[LNStore shared]` -/
@[export ls_lnstore_shared]
def shared (_cls _sel : UInt64) : BaseIO UInt64 := do
  dispatch_once (← symAddr "ls_lnstore_shared_once") (← symAddr "ls_lnstore_once_blk")
  loadU64 (← symAddr "ls_lnstore_shared_inst") 0

/-- `-[LNStore init]` -/
@[export ls_lnstore_init]
def initStore (selfIn _sel : UInt64) : BaseIO UInt64 := do
  let selfV ← sendSuper0 selfIn "NSObject" "init"
  if selfV != 0 then
    let initJson ← nsMutDict
    dictSet initJson "t" (← nsStr "col")
    dictSet initJson "c" (← nsMutArr)
    let dec ← LNDecode initJson
    assocSet selfV "ls_key_store_view" dec Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
    let capsAlloc ← msgSend0 (← objcClass "LNCapabilities") "alloc"
    let caps ← msgSend0 capsAlloc "init"
    assocSet selfV "ls_key_store_caps" caps Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
    arcRelease caps
    assocSet selfV "ls_key_store_seq" (← nsNumInt 0) Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
    assocSet selfV "ls_key_store_started" (← nsNumBoolK false) Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
    assocSet selfV "ls_key_store_booted" (← nsNumBoolK false) Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
  pure selfV

@[export ls_lnstore_view]
def viewGetter (selfV _sel : UInt64) : BaseIO UInt64 :=
  assocGet selfV "ls_key_store_view"

@[export ls_lnstore_seq]
def seqGetter (selfV _sel : UInt64) : BaseIO UInt64 := do
  let n ← assocGet selfV "ls_key_store_seq"
  sendSig0 n NSNumber.sel_integerValue

@[export ls_lnstore_failure]
def failureGetter (selfV _sel : UInt64) : BaseIO UInt64 :=
  assocGet selfV "ls_key_store_failure"

@[export ls_lnstore_onChange]
def onChangeGetter (selfV _sel : UInt64) : BaseIO UInt64 :=
  assocGet selfV "ls_key_store_onChange"

@[export ls_lnstore_setOnChange]
def onChangeSetter (selfV _sel blk : UInt64) : BaseIO Unit :=
  assocSet selfV "ls_key_store_onChange" blk Constants.OBJC_ASSOCIATION_COPY_NONATOMIC

/-- Main-queue drain block invoke. -/
@[export ls_lnstore_drain_invoke]
def drainInvoke (_blk : UInt64) : BaseIO Unit := do
  withAutoreleasePoolV do
    let store ← msgSend0 (← objcClass "LNStore") "shared"
    msgSend0V store "drain"

/-- Tail-recursive wait loop (1 explicit scalar param ensures TCO in `ImpureBridge`). -/
private partial def waitLoop (tick : UInt64) : BaseIO Unit := do
  leannative_wait
  dispatch_sync (← symAddr "_dispatch_main_q") (← symAddr "ls_lnstore_drain_blk")
  waitLoop tick

/-- Background wait-thread block invoke. -/
@[export ls_lnstore_wait_invoke]
def waitInvoke (_blk : UInt64) : BaseIO Unit := waitLoop 0

/-- `-[LNStore start]` -/
@[export ls_lnstore_start]
def startStore (selfV _sel : UInt64) : BaseIO Unit := do
  let stObj ← assocGet selfV "ls_key_store_started"
  let started := (← sendSig0 stObj NSNumber.sel_boolValue) &&& 0xFF
  if started != 0 then
    return ()
  assocSet selfV "ls_key_store_started" (← nsNumBoolK true) Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
  let rc ← leannative_boot
  if rc != 0 then
    assocSet selfV "ls_key_store_failure" (← nsStr "The app failed to start.") Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
    return ()
  assocSet selfV "ls_key_store_booted" (← nsNumBoolK true) Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
  let startRaw ← leannative_start
  let startStr ← msgSend1 selfV "take:" startRaw
  msgSend1V selfV "apply:" startStr
  let thAlloc ← msgSend0 (← objcClass "NSThread") "alloc"
  let th ← sendSig1 thAlloc NSThread.sel_initWithBlock_ (← symAddr "ls_lnstore_wait_blk")
  sendSig1V th NSThread.sel_setStackSize_ 8388608 -- 8 MiB
  sendSig0V th NSThread.sel_start
  arcRelease th

/-- `-[LNStore send:event:]` -/
@[export ls_lnstore_send_event]
def sendEvent (selfV _sel path event : UInt64) : BaseIO Unit := do
  let view ← assocGet selfV "ls_key_store_view"
  let ok ← accepts view path event
  if (ok &&& 0xFF) == 0 then
    return ()
  let seqObj ← assocGet selfV "ls_key_store_seq"
  let payload ← nsMutDict
  dictSet payload "seq" seqObj
  dictSet payload "path" path
  dictSet payload "event" event
  let line ← msgSend1 selfV "line:" payload
  if line == 0 then
    return ()
  let utf8 ← sendSig0 line NSString.sel_UTF8String
  let replyRaw ← leannative_event utf8
  let replyStr ← msgSend1 selfV "take:" replyRaw
  msgSend1V selfV "apply:" replyStr

/-- `-[LNStore drain]` -/
@[export ls_lnstore_drain]
def drainStore (selfV _sel : UInt64) : BaseIO Unit := do
  let raw ← leannative_drain
  let s ← msgSend1 selfV "take:" raw
  msgSend1V selfV "apply:" s

/-- `-[LNStore system:]` -/
@[export ls_lnstore_system]
def systemEvent (selfV _sel event : UInt64) : BaseIO Unit := do
  msgSend0V selfV "start"
  let bootedObj ← assocGet selfV "ls_key_store_booted"
  let booted := (← sendSig0 bootedObj NSNumber.sel_boolValue) &&& 0xFF
  if booted == 0 then
    return ()
  let line ← msgSend1 selfV "line:" event
  if line == 0 then
    return ()
  let utf8 ← sendSig0 line NSString.sel_UTF8String
  let raw ← leannative_system utf8
  let s ← msgSend1 selfV "take:" raw
  msgSend1V selfV "apply:" s

/-- `-[LNStore line:]` -/
@[export ls_lnstore_line]
def lineJson (_self _sel obj : UInt64) : BaseIO UInt64 := do
  if obj == 0 then
    return 0
  let jsonCls ← objcClass "NSJSONSerialization"
  let valid := (← sendSig1 jsonCls NSJSONSerialization.cls_isValidJSONObject_ obj) &&& 0xFF
  if valid == 0 then
    return 0
  let data ← sendSig3 jsonCls NSJSONSerialization.cls_dataWithJSONObject_options_error_ obj 0 0
  if data == 0 then
    return 0
  let sAlloc ← msgSend0 (← objcClass "NSString") "alloc"
  let s ← sendSig2 sAlloc NSString.sel_initWithData_encoding_ data Constants.NSUTF8StringEncoding
  arcAutorelease s

/-- `-[LNStore take:]` -/
@[export ls_lnstore_take]
def takeCStr (_self _sel ptr : UInt64) : BaseIO UInt64 := do
  if ptr == 0 then
    return (← nsStr "")
  let s ← nsStrFromC ptr
  c_free ptr
  if s != 0 then pure s else nsStr ""

/-- Stack-block invoke for capability replies: `^(NSDictionary *result)` capturing `(selfV, capId)`. -/
@[export ls_lnstore_cap_answer_invoke]
def capAnswerInvoke (blk result : UInt64) : BaseIO Unit := do
  withAutoreleasePoolV do
    let selfV ← loadU64 blk 32
    let capId ← loadU64 blk 40
    let resDict ← if result != 0 then pure result else nsMutDict
    let payload ← nsMutDict
    dictSet payload "id" capId
    dictSet payload "result" resDict
    let line ← msgSend1 selfV "line:" payload
    if line != 0 then
      let utf8 ← sendSig0 line NSString.sel_UTF8String
      leannative_cap_result utf8

private partial def dispatchCapsLoop (selfV capabilities capsObj i cnt : UInt64) : BaseIO Unit := do
  if i < cnt then
    let cap ← sendSig1 capsObj NSArray.sel_objectAtIndex_ i
    if ← isKindOf cap "NSDictionary" then
      let rawId ← dictGet cap "id"
      let capId ← if ← isKindOf rawId "NSNumber" then pure rawId else nsNumInt 0xFFFFFFFFFFFFFFFF
      let rawName ← dictGet cap "name"
      let name ← if ← isKindOf rawName "NSString" then pure rawName else nsStr ""
      let rawArgs ← dictGet cap "args"
      let args ← if ← isKindOf rawArgs "NSDictionary" then pure rawArgs else nsMutDict
      let ansBlk ← initStackBlock2 "ls_lnstore_cap_answer_invoke" "ls_lnstore_cap_bdesc" true selfV capId
      msgSend3V capabilities "run:args:answer:" name args ansBlk
    dispatchCapsLoop selfV capabilities capsObj (i + 1) cnt

/-- `-[LNStore apply:]` -/
@[export ls_lnstore_apply]
def applyReply (selfV _sel reply : UInt64) : BaseIO Unit := do
  let data ← sendSig1 reply NSString.sel_dataUsingEncoding_ Constants.NSUTF8StringEncoding
  if data == 0 then
    return ()
  let o ← sendSig3 (← objcClass "NSJSONSerialization")
    NSJSONSerialization.cls_JSONObjectWithData_options_error_ data 0 0
  if !(← isKindOf o "NSDictionary") then
    return ()
  let seqObj ← dictGet o "seq"
  if ← isKindOf seqObj "NSNumber" then
    assocSet selfV "ls_key_store_seq" seqObj Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
  let viewObj ← dictGet o "view"
  let hasView := viewObj != 0
  if hasView then
    let dec ← LNDecode viewObj
    assocSet selfV "ls_key_store_view" dec Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
  let errObj ← dictGet o "error"
  let isErrStr ← isKindOf errObj "NSString"
  let isStale ← nsStrEq errObj "stale"
  if isErrStr && !isStale then
    assocSet selfV "ls_key_store_failure" errObj Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
  else if hasView then
    assocSet selfV "ls_key_store_failure" 0 Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
  let capsObj ← dictGet o "caps"
  if ← isKindOf capsObj "NSArray" then
    let capabilities ← assocGet selfV "ls_key_store_caps"
    let cnt ← sendSig0 capsObj NSArray.sel_count
    dispatchCapsLoop selfV capabilities capsObj 0 cnt
  let onChg ← assocGet selfV "ls_key_store_onChange"
  if onChg != 0 then
    invokeBlock0V onChg

end LeanNativeObjC.LNStore
