/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import LeanNativeObjC.Bindings
import LeanNativeObjC.FFI

/-!
  # LeanNativeObjC.LNNode

  Pure Lean 4 native ARM64 Mach-O replacement for:
  - `LNNode.m` (90 LOC -> 0): `LNDecode` and `LNIsOverlay` across all 29 LeanNative node kinds
    and 12 `Decor` fields.
  - `LNEvent*` constructors from `LNStore.m` (6 LOC -> 0): `LNEventClick`, `LNEventSubmit`,
    `LNEventDismiss`, `LNEventInput`, `LNEventToggle`, `LNEventSelect`.

  Compiled directly via `lean-silicon --no-init --no-main --no-boxed compile-file`.
-/

namespace LeanNativeObjC.LNNode

open LeanNativeObjC.Bindings
open LeanNativeObjC.FFI

@[extern "LNDecode"]
private opaque callLNDecode (json : UInt64) : BaseIO UInt64

private def els (o k : UInt64) : BaseIO UInt64 := do
  let v ← sendSig1 o NSDictionary.sel_objectForKey_ k
  if ← isKindOf v "NSString" then pure v else nsStr ""

private def elb (o k dflt : UInt64) : BaseIO UInt64 := do
  let v ← sendSig1 o NSDictionary.sel_objectForKey_ k
  if ← isKindOf v "NSNumber" then
    let b := (← sendSig0 v NSNumber.sel_boolValue) &&& 0xFF
    nsNumBool b
  else
    nsNumBool dflt

private def eln (o k : UInt64) : BaseIO UInt64 := do
  let v ← sendSig1 o NSDictionary.sel_objectForKey_ k
  if ← isKindOf v "NSNumber" then
    nsNumInt (← sendSig0 v NSNumber.sel_integerValue)
  else
    nsNumInt 0

private partial def elssLoop (arr out strCls i cnt : UInt64) : BaseIO Unit := do
  if i < cnt then
    let x ← sendSig1 arr NSArray.sel_objectAtIndex_ i
    let isS := (← msgSend1 x "isKindOfClass:" strCls) &&& 0xFF
    let elem ← if isS != 0 then pure x else nsStr ""
    sendSig1V out NSMutableArray.sel_addObject_ elem
    elssLoop arr out strCls (i + 1) cnt

private def elss (o k : UInt64) : BaseIO UInt64 := do
  let out ← nsMutArr
  let arr ← sendSig1 o NSDictionary.sel_objectForKey_ k
  if ← isKindOf arr "NSArray" then
    let cnt ← sendSig0 arr NSArray.sel_count
    let strCls ← objcClass "NSString"
    elssLoop arr out strCls 0 cnt
  pure out

private partial def elkLoop (arr out i cnt : UInt64) : BaseIO Unit := do
  if i < cnt then
    let x ← sendSig1 arr NSArray.sel_objectAtIndex_ i
    let dec ← callLNDecode x
    sendSig1V out NSMutableArray.sel_addObject_ dec
    elkLoop arr out (i + 1) cnt

private def elk (o : UInt64) : BaseIO UInt64 := do
  let out ← nsMutArr
  let arr ← dictGet o "c"
  if ← isKindOf arr "NSArray" then
    let cnt ← sendSig0 arr NSArray.sel_count
    elkLoop arr out 0 cnt
  pure out

@[always_inline] private def setStr (o m : UInt64) (key : @& String) : BaseIO Unit := do
  let k ← nsStr key
  dictSet m key (← els o k)

@[always_inline] private def setBool (o m : UInt64) (key : @& String) (dflt : Bool) : BaseIO Unit := do
  let k ← nsStr key
  dictSet m key (← elb o k (if dflt then 1 else 0))

@[always_inline] private def setInt (o m : UInt64) (key : @& String) : BaseIO Unit := do
  let k ← nsStr key
  dictSet m key (← eln o k)

@[always_inline] private def setStrs (o m : UInt64) (key : @& String) : BaseIO Unit := do
  let k ← nsStr key
  dictSet m key (← elss o k)

@[always_inline] private def setKids (o m : UInt64) : BaseIO Unit := do
  dictSet m "c" (← elk o)

private def decodeTone (o : UInt64) : BaseIO UInt64 := do
  let s ← els o (← nsStr "tone")
  if (← nsStrEq s "standard") || (← nsStrEq s "secondary") || (← nsStrEq s "tint") ||
     (← nsStrEq s "positive") || (← nsStrEq s "negative") || (← nsStrEq s "warning") then
    pure s
  else
    nsStr "standard"

private def decodeSwipe (o : UInt64) : BaseIO UInt64 := do
  let s ← els o (← nsStr "swipe")
  if (← nsStrEq s "none") || (← nsStrEq s "leading") || (← nsStrEq s "trailing") then
    pure s
  else
    nsStr "none"

private def decodeStyle (o : UInt64) : BaseIO UInt64 := do
  let s ← els o (← nsStr "style")
  if (← nsStrEq s "title") || (← nsStrEq s "body") || (← nsStrEq s "caption") ||
     (← nsStrEq s "largeTitle") || (← nsStrEq s "title3") || (← nsStrEq s "headline") ||
     (← nsStrEq s "subheadline") || (← nsStrEq s "callout") || (← nsStrEq s "footnote") ||
     (← nsStrEq s "caption2") then
    pure s
  else
    nsStr "body"

private def decodeRole (o : UInt64) : BaseIO UInt64 := do
  let s ← els o (← nsStr "role")
  if (← nsStrEq s "plain") || (← nsStrEq s "primary") || (← nsStrEq s "destructive") ||
     (← nsStrEq s "secondary") || (← nsStrEq s "cancel") then
    pure s
  else
    nsStr "plain"

private def decodeInputKind (o : UInt64) : BaseIO UInt64 := do
  let s ← els o (← nsStr "kind")
  if (← nsStrEq s "plain") || (← nsStrEq s "secure") || (← nsStrEq s "multiline") ||
     (← nsStrEq s "number") || (← nsStrEq s "decimal") || (← nsStrEq s "email") ||
     (← nsStrEq s "letter") then
    pure s
  else
    nsStr "plain"

private def decodePlacement (o : UInt64) : BaseIO UInt64 := do
  let s ← els o (← nsStr "placement")
  if (← nsStrEq s "trailing") || (← nsStrEq s "leading") || (← nsStrEq s "cancel") ||
     (← nsStrEq s "confirm") || (← nsStrEq s "bottom") then
    pure s
  else
    nsStr "trailing"

private def decodeSheetSize (o : UInt64) : BaseIO UInt64 := do
  let s ← els o (← nsStr "size")
  if (← nsStrEq s "large") || (← nsStrEq s "medium") then pure s else nsStr "large"

private def decodeAlertStyle (o : UInt64) : BaseIO UInt64 := do
  let s ← els o (← nsStr "style")
  if (← nsStrEq s "alert") || (← nsStrEq s "actionSheet") then pure s else nsStr "alert"

private def decodeDecor (json : UInt64) : BaseIO UInt64 := do
  let o ← if ← isKindOf json "NSDictionary" then pure json else nsMutDict
  let m ← nsMutDict
  dictSet m "tone" (← decodeTone o)
  setBool o m "mono" false
  setBool o m "badge" false
  setBool o m "centered" false
  setStr  o m "symbol"
  setBool o m "chevron" false
  dictSet m "swipe" (← decodeSwipe o)
  setBool o m "selected" false
  setBool o m "menu" false
  setStr  o m "key"
  setStr  o m "pointer"
  setBool o m "selectable" false
  pure m

private def withId (o m : UInt64) : BaseIO UInt64 := do
  let ident ← els o (← nsStr "id")
  let len ← sendSig0 ident NSString.sel_length
  if len > 0 then
    dictSet m "id" ident
  let rawDecor ← dictGet o "decor"
  dictSet m "decor" (← decodeDecor rawDecor)
  pure m

/-! ## Exported `LNEvent*` Constructors -/

@[export LNEventClick]
def eventClick : BaseIO UInt64 := do
  let m ← nsMutDict; dictSet m "k" (← nsStr "click"); pure m

@[export LNEventSubmit]
def eventSubmit : BaseIO UInt64 := do
  let m ← nsMutDict; dictSet m "k" (← nsStr "submit"); pure m

@[export LNEventDismiss]
def eventDismiss : BaseIO UInt64 := do
  let m ← nsMutDict; dictSet m "k" (← nsStr "dismiss"); pure m

@[export LNEventInput]
def eventInput (val : UInt64) : BaseIO UInt64 := do
  let m ← nsMutDict; dictSet m "k" (← nsStr "input"); dictSet m "value" val; pure m

@[export LNEventToggle]
def eventToggle (val : UInt8) : BaseIO UInt64 := do
  let m ← nsMutDict
  dictSet m "k" (← nsStr "toggle")
  dictSet m "value" (← nsNumBool val.toUInt64)
  pure m

@[export LNEventSelect]
def eventSelect (val : UInt64) : BaseIO UInt64 := do
  let m ← nsMutDict
  dictSet m "k" (← nsStr "select")
  dictSet m "value" (← nsNumInt val)
  pure m

/-! ## Exported `LNIsOverlay` & `LNDecode` -/

@[export LNIsOverlay]
def isOverlay (node : UInt64) : BaseIO UInt64 := do
  let t ← dictGet node "t"
  if (← nsStrEq t "spacer") || (← nsStrEq t "sheet") || (← nsStrEq t "alert") then
    pure 1
  else
    pure 0

@[export LNDecode]
def decodeNode (json : UInt64) : BaseIO UInt64 := do
  if !(← isKindOf json "NSDictionary") then
    let u ← nsMutDict
    dictSet u "t" (← nsStr "unknown")
    dictSet u "name" (← nsStr "not an object")
    return u
  let rawT ← dictGet json "t"
  let t ← if ← isKindOf rawT "NSString" then pure rawT else nsStr "?"
  let m ← nsMutDict
  dictSet m "t" t
  if ← nsStrEq t "text" then
    setStr json m "s"
    dictSet m "style" (← decodeStyle json)
    return (← withId json m)
  if ← nsStrEq t "col" then
    setKids json m; return (← withId json m)
  if ← nsStrEq t "row" then
    setKids json m; return (← withId json m)
  if ← nsStrEq t "button" then
    setStr json m "label"
    dictSet m "role" (← decodeRole json)
    setBool json m "enabled" true
    return (← withId json m)
  if ← nsStrEq t "field" then
    setStr json m "placeholder"; setStr json m "value"; setBool json m "submits" false
    return (← withId json m)
  if ← nsStrEq t "toggle" then
    setStr json m "label"; setBool json m "on" false
    return (← withId json m)
  if ← nsStrEq t "divider" then
    return (← withId json m)
  if ← nsStrEq t "spacer" then
    return (← withId json m)
  if ← nsStrEq t "input" then
    dictSet m "kind" (← decodeInputKind json)
    setStr json m "label"; setStr json m "placeholder"; setStr json m "value"; setBool json m "submits" false
    return (← withId json m)
  if ← nsStrEq t "list" then
    setKids json m; return (← withId json m)
  if ← nsStrEq t "section" then
    setStr json m "header"; setStr json m "footer"; setKids json m
    return (← withId json m)
  if ← nsStrEq t "labeled" then
    setStr json m "label"; setStr json m "value"
    return (← withId json m)
  if ← nsStrEq t "screen" then
    setStr json m "title"; setBool json m "back" false; setBool json m "refreshable" false
    setBool json m "largeTitle" true; setInt json m "depth"; setKids json m
    return (← withId json m)
  if ← nsStrEq t "toolbar" then
    dictSet m "placement" (← decodePlacement json); setKids json m
    return (← withId json m)
  if ← nsStrEq t "tabs" then
    setStrs json m "labels"; setStrs json m "icons"; setInt json m "selected"; setKids json m
    return (← withId json m)
  if ← nsStrEq t "split" then
    setInt json m "shown"; setKids json m
    return (← withId json m)
  if ← nsStrEq t "sheet" then
    setStr json m "title"; setBool json m "dismissable" false; setBool json m "largeTitle" false
    dictSet m "size" (← decodeSheetSize json); setKids json m
    return (← withId json m)
  if ← nsStrEq t "alert" then
    setStr json m "title"; setStr json m "message"
    dictSet m "style" (← decodeAlertStyle json); setKids json m
    return (← withId json m)
  if ← nsStrEq t "picker" then
    setStr json m "label"; setStrs json m "options"; setInt json m "selected"
    return (← withId json m)
  if ← nsStrEq t "progress" then
    setStr json m "label"; return (← withId json m)
  if ← nsStrEq t "icon" then
    setStr json m "name"; return (← withId json m)
  if ← nsStrEq t "qr" then
    setStr json m "text"; return (← withId json m)
  if ← nsStrEq t "share" then
    setStr json m "label"; setStr json m "text"; setBool json m "file" false
    return (← withId json m)
  if ← nsStrEq t "link" then
    setStr json m "label"; setStr json m "url"
    return (← withId json m)
  if ← nsStrEq t "page" then
    setStr json m "path"; return (← withId json m)
  if ← nsStrEq t "document" then
    setStr json m "doc"; setBool json m "remote" false
    return (← withId json m)
  if ← nsStrEq t "empty" then
    setStr json m "title"; setStr json m "icon"; setStr json m "message"; setKids json m
    return (← withId json m)
  if ← nsStrEq t "disclosure" then
    setStr json m "title"; setBool json m "expanded" false; setKids json m
    return (← withId json m)
  if ← nsStrEq t "stepper" then
    setStr json m "label"; setInt json m "value"; setInt json m "lo"; setInt json m "hi"; setStr json m "detail"
    return (← withId json m)
  let u ← nsMutDict
  dictSet u "t" (← nsStr "unknown")
  dictSet u "name" t
  pure u

end LeanNativeObjC.LNNode
