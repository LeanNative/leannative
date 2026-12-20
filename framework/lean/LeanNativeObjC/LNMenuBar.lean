/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import LeanNativeObjC.Bindings
import LeanNativeObjC.FFI

/-!
  # LeanNativeObjC.LNMenuBar

  Pure Lean 4 native ARM64 Mach-O replacement for `framework/native/mac/LNMenuBar.m` (109 LOC -> 0).
  Compiled directly via `lean-silicon --arch arm64 --format macho64 --platform macos --minos 14.0
  --no-init --no-main --no-boxed compile-file` and linked as a freestanding macOS AppKit bundle
  (`xcrun ld -bundle`, zero `libleanrt`, zero `.m` files, zero Clang).

  Registers `LNMenuBar : NSObject` at bundle load time via `__DATA,__mod_init_func` +
  `objc_allocateClassPair` / `class_addMethod` / `objc_registerClassPair`.
-/

namespace LeanNativeObjC.LNMenuBar

open LeanNativeObjC.Bindings
open LeanNativeObjC.FFI

/-- Static module globals (associated-object keys). -/
def __ls_globals : Array (String × Nat × Bool × Array UInt8) := #[
  ("ls_key_mb_item", 8, false, #[]),
  ("ls_key_mb_chosen", 8, false, #[])
]

/-- Emit Mach-O `__DATA,__objc_imageinfo` so dyld / `NSBundle` recognizes Objective-C image metadata. -/
def __ls_objc_imageinfo : Bool := true

/-- Run `ls_lnmb_register_class` automatically via `__DATA,__mod_init_func` on bundle load. -/
def __ls_mod_inits : Array String := #["ls_lnmb_register_class"]

/-- `-(BOOL)startedAtLogin` -/
@[export ls_lnmb_startedAtLogin]
def startedAtLogin (_self _sel : UInt64) : BaseIO UInt64 := do
  let mgr ← sendSig0 (← objcClass "NSAppleEventManager") NSAppleEventManager.cls_sharedAppleEventManager
  let evt ← sendSig0 mgr NSAppleEventManager.sel_currentAppleEvent
  if evt == 0 then
    return 0
  let eid := (← sendSig0 evt NSAppleEventDescriptor.sel_eventID) &&& 0xFFFFFFFF
  if eid != Constants.kAEOpenApplication then
    return 0
  let param ← sendSig1 evt NSAppleEventDescriptor.sel_paramDescriptorForKeyword_ Constants.keyAEPropData
  let code := (← sendSig0 param NSAppleEventDescriptor.sel_enumCodeValue) &&& 0xFFFFFFFF
  pure (if code == Constants.keyAELaunchedAsLogInItem then 1 else 0)

private partial def addMenuRowsLoop (selfV menu rows selChoose emptyS i cnt : UInt64) : BaseIO Unit := do
  if i < cnt then
    let row ← sendSig1 rows NSArray.sel_objectAtIndex_ i
    let rowId ← dictGet row "id"
    let idLen ← sendSig0 rowId NSString.sel_length
    if idLen == 0 then
      let sep ← sendSig0 (← objcClass "NSMenuItem") NSMenuItem.cls_separatorItem
      sendSig1V menu NSMenu.sel_addItem_ sep
    else
      let rTitleRaw ← dictGet row "title"
      let rTitle := if rTitleRaw != 0 then rTitleRaw else emptyS
      let miAlloc ← msgSend0 (← objcClass "NSMenuItem") "alloc"
      let mi ← sendSig3 miAlloc NSMenuItem.sel_initWithTitle_action_keyEquivalent_ rTitle selChoose emptyS
      sendSig1V mi NSMenuItem.sel_setTarget_ selfV
      sendSig1V mi NSMenuItem.sel_setRepresentedObject_ rowId
      let enObj ← dictGet row "enabled"
      let en := (← sendSig0 enObj NSNumber.sel_boolValue) &&& 0xFF
      sendSig1V mi NSMenuItem.sel_setEnabled_ en
      let chkObj ← dictGet row "checked"
      let chk := (← sendSig0 chkObj NSNumber.sel_boolValue) &&& 0xFF
      let stV := if chk != 0 then Constants.NSControlStateValueOn else Constants.NSControlStateValueOff
      sendSig1V mi NSMenuItem.sel_setState_ stV
      sendSig1V menu NSMenu.sel_addItem_ mi
      arcRelease mi
    addMenuRowsLoop selfV menu rows selChoose emptyS (i + 1) cnt

/-- `-(void)show:(NSDictionary *)menu chosen:(void (^)(NSString *))chosen` -/
@[export ls_lnmb_show_chosen]
def showChosen (selfV _sel menu chosen : UInt64) : BaseIO Unit := do
  assocSet selfV "ls_key_mb_chosen" chosen Constants.OBJC_ASSOCIATION_COPY_NONATOMIC
  let curItem ← assocGet selfV "ls_key_mb_item"
  let item ←
    if curItem != 0 then
      pure curItem
    else
      let sb ← sendSig0 (← objcClass "NSStatusBar") NSStatusBar.cls_systemStatusBar
      let sqLen ← f64OfBits Constants.NSSquareStatusItemLength_bits
      let created ← sendSig1F64 sb NSStatusBar.sel_statusItemWithLength_ sqLen
      assocSet selfV "ls_key_mb_item" created Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
      pure created
  let sym ← dictGet menu "symbol"
  let lblRaw ← dictGet menu "label"
  let lbl ← if lblRaw != 0 then pure lblRaw else nsStr ""
  let img ← sendSig2 (← objcClass "NSImage")
    NSImage.cls_imageWithSystemSymbolName_accessibilityDescription_ sym lbl
  if img != 0 then
    sendSig1V img NSImage.sel_setTemplate_ 1
  let btn ← sendSig0 item NSStatusItem.sel_button
  sendSig1V btn NSButton.sel_setImage_ img
  let title ← if img != 0 then nsStr "" else pure lbl
  sendSig1V btn NSButton.sel_setTitle_ title
  sendSig1V btn NSView.sel_setToolTip_ lbl
  let mAlloc ← msgSend0 (← objcClass "NSMenu") "alloc"
  let m ← msgSend0 mAlloc "init"
  sendSig1V m NSMenu.sel_setAutoenablesItems_ 0
  let rows ← dictGet menu "items"
  if ← isKindOf rows "NSArray" then
    let cnt ← sendSig0 rows NSArray.sel_count
    let selChoose ← objcSel "choose:"
    let emptyS ← nsStr ""
    addMenuRowsLoop selfV m rows selChoose emptyS 0 cnt
  sendSig1V item NSStatusItem.sel_setMenu_ m
  arcRelease m

/-- `-(void)choose:(NSMenuItem *)item` -/
@[export ls_lnmb_choose]
def choose (selfV _sel mi : UInt64) : BaseIO Unit := do
  let blk ← assocGet selfV "ls_key_mb_chosen"
  if blk != 0 then
    let rep ← sendSig0 mi NSMenuItem.sel_representedObject
    invokeBlock1V blk rep

private partial def pressLoop (menu arr name i cnt : UInt64) : BaseIO UInt64 := do
  if i < cnt then
    let mi ← sendSig1 arr NSArray.sel_objectAtIndex_ i
    let rep ← sendSig0 mi NSMenuItem.sel_representedObject
    let eq := (← msgSend1 rep "isEqual:" name) &&& 0xFF
    let en := (← sendSig0 mi NSMenuItem.sel_isEnabled) &&& 0xFF
    if eq != 0 && en != 0 then
      let idx ← sendSig1 menu NSMenu.sel_indexOfItem_ mi
      sendSig1V menu NSMenu.sel_performActionForItemAtIndex_ idx
      return 1
    pressLoop menu arr name (i + 1) cnt
  else
    return 0

/-- `-(BOOL)press:(NSString *)name` -/
@[export ls_lnmb_press]
def press (selfV _sel name : UInt64) : BaseIO UInt64 := do
  let item ← assocGet selfV "ls_key_mb_item"
  let menu ← sendSig0 item NSStatusItem.sel_menu
  let arr ← sendSig0 menu NSMenu.sel_itemArray
  let cnt ← sendSig0 arr NSArray.sel_count
  pressLoop menu arr name 0 cnt

/-- `-(void)dock:(BOOL)shown` -/
@[export ls_lnmb_dock]
def dock (_self _sel : UInt64) (shown : UInt8) : BaseIO Unit := do
  let app ← loadExtPtr "NSApp"
  let pol := if shown != 0 then Constants.NSApplicationActivationPolicyRegular
             else Constants.NSApplicationActivationPolicyAccessory
  let _ ← sendSig1 app NSApplication.sel_setActivationPolicy_ pol
  pure ()

/-- `-(void)front` -/
@[export ls_lnmb_front]
def front (_self _sel : UInt64) : BaseIO Unit := do
  let app ← loadExtPtr "NSApp"
  sendSig1V app NSApplication.sel_activateIgnoringOtherApps_ 1

/-- `-(void)quit` -/
@[export ls_lnmb_quit]
def quit (_self _sel : UInt64) : BaseIO Unit := do
  let app ← loadExtPtr "NSApp"
  let mode ← loadExtPtr "NSRunLoopCommonModes"
  let modes ← sendSig1 (← objcClass "NSArray") NSArray.cls_arrayWithObject_ mode
  let selTerm ← objcSel "terminate:"
  let zeroF ← f64OfBits 0
  objc_msgSendSelObjF64ObjV app (← objcSel NSObject.sel_performSelector_withObject_afterDelay_inModes_.selector)
    selTerm 0 zeroF modes

private partial def actionsLoop (arr i cnt : UInt64) : BaseIO UInt64 := do
  if i < cnt then
    let top ← sendSig1 arr NSArray.sel_objectAtIndex_ i
    let sub ← sendSig0 top NSMenuItem.sel_submenu
    let title ← sendSig0 sub NSMenu.sel_title
    if ← nsStrEq title "Actions" then
      sendSig0V sub NSMenu.sel_update
      return sub
    actionsLoop arr (i + 1) cnt
  else
    return 0

/-- `-(NSMenu *)actions` -/
@[export ls_lnmb_actions]
def actions (_self _sel : UInt64) : BaseIO UInt64 := do
  let app ← loadExtPtr "NSApp"
  let mainM ← sendSig0 app NSApplication.sel_mainMenu
  let arr ← sendSig0 mainM NSMenu.sel_itemArray
  let cnt ← sendSig0 arr NSArray.sel_count
  actionsLoop arr 0 cnt

/-- `-(BOOL)chooseAction:(NSString *)title` -/
@[export ls_lnmb_chooseAction]
def chooseAction (selfV _sel title : UInt64) : BaseIO UInt64 := do
  let menu ← msgSend0 selfV "actions"
  if menu == 0 then
    return 0
  let idx ← sendSig1 menu NSMenu.sel_indexOfItemWithTitle_ title
  if ← slt idx 0 then
    return 0
  let mi ← sendSig1 menu NSMenu.sel_itemAtIndex_ idx
  let en := (← sendSig0 mi NSMenuItem.sel_isEnabled) &&& 0xFF
  if en == 0 then
    return 0
  sendSig1V menu NSMenu.sel_performActionForItemAtIndex_ idx
  return 1

/-- `-(NSString *)nameOf:(NSString *)key` -/
@[export ls_lnmb_nameOf]
def nameOf (_self _sel key : UInt64) : BaseIO UInt64 := do
  let len ← sendSig0 key NSString.sel_length
  if len != 1 then
    return key
  let ch := (← sendSig1 key NSString.sel_characterAtIndex_ 0) &&& 0xFFFF
  if ch == Constants.NSUpArrowFunctionKey then return (← nsStr "up")
  if ch == Constants.NSDownArrowFunctionKey then return (← nsStr "down")
  if ch == Constants.NSLeftArrowFunctionKey then return (← nsStr "left")
  if ch == Constants.NSRightArrowFunctionKey then return (← nsStr "right")
  if ch == Constants.NSBackspaceCharacter || ch == Constants.NSDeleteCharacter then return (← nsStr "delete")
  if ch == Constants.NSCarriageReturnCharacter then return (← nsStr "return")
  if ch == 0x1B then return (← nsStr "escape")
  return key

private partial def stateMenuLoop (items menuArr chkPrefix i cnt : UInt64) : BaseIO Unit := do
  if i < cnt then
    let mi ← sendSig1 items NSArray.sel_objectAtIndex_ i
    let isSep := (← sendSig0 mi NSMenuItem.sel_isSeparatorItem) &&& 0xFF
    if isSep == 0 then
      let stV ← sendSig0 mi NSMenuItem.sel_state
      let title ← sendSig0 mi NSMenuItem.sel_title
      let entry ←
        if stV == Constants.NSControlStateValueOn then
          sendSig1 chkPrefix NSString.sel_stringByAppendingString_ title
        else
          pure title
      sendSig1V menuArr NSMutableArray.sel_addObject_ entry
    stateMenuLoop items menuArr chkPrefix (i + 1) cnt

private partial def stateKeysLoop (selfV actItems keysArr i cnt : UInt64) : BaseIO Unit := do
  if i < cnt then
    let mi ← sendSig1 actItems NSArray.sel_objectAtIndex_ i
    let buf ← nsMutStr
    let en := (← sendSig0 mi NSMenuItem.sel_isEnabled) &&& 0xFF
    if en == 0 then
      sendSig1V buf NSMutableString.sel_appendString_ (← nsStr "-")
    let f ← sendSig0 mi NSMenuItem.sel_keyEquivalentModifierMask
    if (f &&& Constants.NSEventModifierFlagControl) != 0 then
      sendSig1V buf NSMutableString.sel_appendString_ (← nsStr "ctrl+")
    if (f &&& Constants.NSEventModifierFlagOption) != 0 then
      sendSig1V buf NSMutableString.sel_appendString_ (← nsStr "alt+")
    if (f &&& Constants.NSEventModifierFlagShift) != 0 then
      sendSig1V buf NSMutableString.sel_appendString_ (← nsStr "shift+")
    if (f &&& Constants.NSEventModifierFlagCommand) != 0 then
      sendSig1V buf NSMutableString.sel_appendString_ (← nsStr "cmd+")
    let ke ← sendSig0 mi NSMenuItem.sel_keyEquivalent
    let kname ← msgSend1 selfV "nameOf:" ke
    if kname != 0 then
      sendSig1V buf NSMutableString.sel_appendString_ kname
    sendSig1V buf NSMutableString.sel_appendString_ (← nsStr " ")
    let mt ← sendSig0 mi NSMenuItem.sel_title
    if mt != 0 then
      sendSig1V buf NSMutableString.sel_appendString_ mt
    sendSig1V keysArr NSMutableArray.sel_addObject_ buf
    stateKeysLoop selfV actItems keysArr (i + 1) cnt

/-- `-(NSDictionary *)state` -/
@[export ls_lnmb_state]
def state (selfV _sel : UInt64) : BaseIO UInt64 := do
  let menuArr ← nsMutArr
  let keysArr ← nsMutArr
  let item ← assocGet selfV "ls_key_mb_item"
  let menu ← sendSig0 item NSStatusItem.sel_menu
  let items ← sendSig0 menu NSMenu.sel_itemArray
  let cnt ← sendSig0 items NSArray.sel_count
  let chkPrefix ← nsStr "✓ "
  stateMenuLoop items menuArr chkPrefix 0 cnt
  let actMenu ← msgSend0 selfV "actions"
  let actItems ← sendSig0 actMenu NSMenu.sel_itemArray
  let actCnt ← sendSig0 actItems NSArray.sel_count
  stateKeysLoop selfV actItems keysArr 0 actCnt
  let btn ← sendSig0 item NSStatusItem.sel_button
  let vis := (← sendSig0 item NSStatusItem.sel_isVisible) &&& 0xFF
  let img ← sendSig0 btn NSButton.sel_image
  let iconOk : UInt64 := if vis != 0 && img != 0 then 1 else 0
  let numItems ← sendSig0 menu NSMenu.sel_numberOfItems
  let tip ← sendSig0 btn NSView.sel_toolTip
  let lbl ← if tip != 0 then pure tip else nsStr ""
  let app ← loadExtPtr "NSApp"
  let pol ← sendSig0 app NSApplication.sel_activationPolicy
  let dockOk : UInt64 := if pol == Constants.NSApplicationActivationPolicyRegular then 1 else 0
  let d ← nsMutDict
  dictSet d "icon" (← nsNumBool iconOk)
  dictSet d "items" (← nsNumInt numItems)
  dictSet d "label" lbl
  dictSet d "menu" menuArr
  dictSet d "keys" keysArr
  dictSet d "dock" (← nsNumBool dockOk)
  pure d

/-- `__DATA,__mod_init_func` image constructor registering `LNMenuBar : NSObject` dynamically. -/
@[export ls_lnmb_register_class]
def registerClass : BaseIO Unit := do
  let existing ← objcClass "LNMenuBar"
  if existing != 0 then
    return ()
  let sup ← objcClass "NSObject"
  let cls ← objc_allocateClassPair sup (← cstr "LNMenuBar") 0
  if cls != 0 then
    addDynMethod cls "startedAtLogin" "B16@0:8" "ls_lnmb_startedAtLogin"
    addDynMethod cls "show:chosen:" "v32@0:8@16@?24" "ls_lnmb_show_chosen"
    addDynMethod cls "choose:" "v24@0:8@16" "ls_lnmb_choose"
    addDynMethod cls "press:" "B24@0:8@16" "ls_lnmb_press"
    addDynMethod cls "dock:" "v24@0:8B16" "ls_lnmb_dock"
    addDynMethod cls "front" "v16@0:8" "ls_lnmb_front"
    addDynMethod cls "quit" "v16@0:8" "ls_lnmb_quit"
    addDynMethod cls "actions" "@16@0:8" "ls_lnmb_actions"
    addDynMethod cls "chooseAction:" "B24@0:8@16" "ls_lnmb_chooseAction"
    addDynMethod cls "state" "@16@0:8" "ls_lnmb_state"
    addDynMethod cls "nameOf:" "@24@0:8@16" "ls_lnmb_nameOf"
    objc_registerClassPair cls

end LeanNativeObjC.LNMenuBar
