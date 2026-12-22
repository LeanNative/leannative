/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import LeanNativeObjC.Bindings
import LeanNativeObjC.FFI

/-!
  # LeanNativeObjC.LNApp

  Shared pure Lean 4 implementation of `LNApp.m` (143 LOC -> 0):
  `main`, `LNAppDelegate`, and `LNSceneDelegate` (including AAPCS64 HFA `CGSize` 2×f64
  and `CGRect` 4×f64 passed/returned directly in `d0..d3`).

  Parameterized by `isMacCatalyst : Bool` and instantiated by `LNAppIOS.lean` and
  `LNAppCatalyst.lean`.
-/

namespace LeanNativeObjC.LNApp

open LeanNativeObjC.Bindings
open LeanNativeObjC.FFI

@[extern "LNApplyFontAppearance"] opaque LNApplyFontAppearance : BaseIO Unit
@[extern "LNAppearance"]          opaque LNAppearance          : BaseIO UInt64

/-- Static globals required by `LNAppDelegate` / `LNSceneDelegate`. -/
abbrev appGlobals : Array (String × Nat × Bool × Array UInt8) := #[
  ("ls_key_scene_window", 8, false, #[]),
  ("ls_key_scene_cover",  8, false, #[])
]

/-- GlobalBlock used for `UISceneWillConnectNotification`. -/
abbrev appGlobalBlocks : Array (String × String × String) := #[
  ("ls_lnapp_scene_connect_blk", "ls_lnapp_scene_connect_invoke", "v24@?0@16")
]

/-- Static Objective-C ABI v2 class descriptors for `LNAppDelegate` and `LNSceneDelegate`
    so Clang-compiled categories (e.g. `LNAppDelegate (LNPush)` in `LNCapabilities.m`) link directly. -/
abbrev appObjcClasses : Array (String × String × Array (String × String × String × Bool)) := #[
  ("LNAppDelegate", "UIResponder", #[
    ("application:didFinishLaunchingWithOptions:", "B32@0:8@16@24", "ls_lnapp_didFinishLaunching", false),
    ("application:configurationForConnectingSceneSession:options:", "@40@0:8@16@24@32", "ls_lnapp_configForSession", false),
    ("buildMenuWithBuilder:", "v24@0:8@16", "ls_lnapp_buildMenu", false),
    ("keyCommands", "@16@0:8", "ls_lnapp_keyCommands", false),
    ("lnKey:", "v24@0:8@16", "ls_lnapp_lnKey", false),
    ("canPerformAction:withSender:", "B32@0:8:16@24", "ls_lnapp_canPerformAction", false),
    ("validateCommand:", "v24@0:8@16", "ls_lnapp_validateCommand", false)
  ]),
  ("LNSceneDelegate", "UIResponder", #[
    ("window", "@16@0:8", "ls_lnscene_window", false),
    ("setWindow:", "v24@0:8@16", "ls_lnscene_setWindow", false),
    ("scene:willConnectToSession:options:", "v40@0:8@16@24@32", "ls_lnscene_willConnect", false),
    ("sceneDidBecomeActive:", "v24@0:8@16", "ls_lnscene_didBecomeActive", false),
    ("sceneWillResignActive:", "v24@0:8@16", "ls_lnscene_willResignActive", false),
    ("sceneWillEnterForeground:", "v24@0:8@16", "ls_lnscene_willEnterForeground", false),
    ("sceneDidEnterBackground:", "v24@0:8@16", "ls_lnscene_didEnterBackground", false),
    ("sceneDidDisconnect:", "v24@0:8@16", "ls_lnscene_didDisconnect", false),
    ("phase:", "v24@0:8@16", "ls_lnscene_phase", false),
    ("capturedChanged", "v16@0:8", "ls_lnscene_capturedChanged", false)
  ])
]

/-- `int main(int argc, char *argv[])` -/
@[always_inline]
def mainCore (argc : UInt32) (argv : UInt64) : BaseIO UInt32 := do
  withAutoreleasePool do
    let appDelCls ← objcClass "LNAppDelegate"
    attachProtocol appDelCls "UIApplicationDelegate"
    let sceneDelCls ← objcClass "LNSceneDelegate"
    attachProtocol sceneDelCls "UIWindowSceneDelegate"
    attachProtocol sceneDelCls "UISceneDelegate"
    let clsName ← NSStringFromClass appDelCls
    UIApplicationMain argc argv 0 clsName

/-- GlobalBlock invoke for `UISceneWillConnectNotification`. -/
@[always_inline]
def sceneConnectInvokeCore (_blk note : UInt64) : BaseIO Unit := do
  let scene ← msgSend0 note "object"
  let del ← sendSig0 scene UIScene.sel_delegate
  if ← isKindOf del "LNSceneDelegate" then
    return ()
  if !(← isKindOf scene "UIWindowScene") then
    return ()
  let sess ← sendSig0 scene UIScene.sel_session
  let role ← sendSig0 sess UISceneSession.sel_role
  let appRole ← loadExtPtr "UIWindowSceneSessionRoleApplication"
  let eqRole := (← sendSig1 role NSString.sel_isEqualToString_ appRole) &&& 0xFF
  if eqRole == 0 then
    return ()
  let dAlloc ← msgSend0 (← objcClass "LNSceneDelegate") "alloc"
  let newDel ← msgSend0 dAlloc "init"
  sendSig1V scene UIScene.sel_setDelegate_ newDel
  msgSend3V newDel "scene:willConnectToSession:options:" scene sess 0
  arcRelease newDel

/-- `-[LNAppDelegate application:didFinishLaunchingWithOptions:]` -/
@[always_inline]
def didFinishLaunchingCore (_self _sel _app _opts : UInt64) : BaseIO UInt64 := do
  let bg ← msgSend0 (← objcClass "LNBackgroundTasks") "shared"
  msgSend0V bg "registerLaunch"
  let pushCls ← nsClassFromStr "LNPush"
  let push ← msgSend0 pushCls "shared"
  msgSend0V push "registerLaunch"
  let macCls ← nsClassFromStr "LNMac"
  let mac ← msgSend0 macCls "shared"
  msgSend0V mac "registerLaunch"
  let nc ← sendSig0 (← objcClass "NSNotificationCenter") NSNotificationCenter.cls_defaultCenter
  let noteName ← loadExtPtr "UISceneWillConnectNotification"
  let _ ← sendSig4 nc NSNotificationCenter.sel_addObserverForName_object_queue_usingBlock_
    noteName 0 0 (← symAddr "ls_lnapp_scene_connect_blk")
  let store ← msgSend0 (← objcClass "LNStore") "shared"
  msgSend0V store "start"
  pure 1

/-- `-[LNAppDelegate application:configurationForConnectingSceneSession:options:]` -/
@[always_inline]
def configForSessionCore (_self _sel _app session _opts : UInt64) : BaseIO UInt64 := do
  let role ← sendSig0 session UISceneSession.sel_role
  let cfgAlloc ← msgSend0 (← objcClass "UISceneConfiguration") "alloc"
  let cfg ← sendSig2 cfgAlloc UISceneConfiguration.sel_initWithName_sessionRole_ (← nsStr "Default") role
  sendSig1V cfg UISceneConfiguration.sel_setDelegateClass_ (← objcClass "LNSceneDelegate")
  arcAutorelease cfg

/-- `-[LNAppDelegate buildMenuWithBuilder:]` -/
@[always_inline]
def buildMenuCore (selfV _sel builder : UInt64) : BaseIO Unit := do
  sendSuper1V selfV "UIResponder" "buildMenuWithBuilder:" builder
  let sys ← msgSend0 builder "system"
  let mainSys ← sendSig0 (← objcClass "UIMenuSystem") UIMenuSystem.cls_mainSystem
  if sys == mainSys then
    msgSend1V (← objcClass "LNKeys") "build:" builder
  let macCls ← nsClassFromStr "LNMac"
  if macCls != 0 then
    let newSceneId ← loadExtPtr "UIMenuNewScene"
    msgSend1V builder "removeMenuForIdentifier:" newSceneId

/-- `-[LNAppDelegate keyCommands]` -/
@[always_inline]
def keyCommandsCore (_self _sel : UInt64) : BaseIO UInt64 := do
  msgSend0 (← objcClass "LNKeys") "responderCommands"

/-- `-[LNAppDelegate lnKey:]` -/
@[always_inline]
def lnKeyCore (_self _sel cmd : UInt64) : BaseIO Unit := do
  let plist ← sendSig0 cmd UICommand.sel_propertyList
  msgSend1V (← objcClass "LNKeys") "perform:" plist

/-- `-[LNAppDelegate canPerformAction:withSender:]` -/
@[always_inline]
def canPerformActionCore (selfV _sel act sender : UInt64) : BaseIO UInt64 := do
  let lnKeySel ← objcSel "lnKey:"
  if act == lnKeySel then
    if !(← isKindOf sender "UICommand") then
      return 1
    let plist ← sendSig0 sender UICommand.sel_propertyList
    let avail := (← msgSend1 (← objcClass "LNKeys") "available:" plist) &&& 0xFF
    return avail
  sendSuper2 selfV "UIResponder" "canPerformAction:withSender:" act sender

/-- `-[LNAppDelegate validateCommand:]` -/
@[always_inline]
def validateCommandCore (selfV _sel cmd : UInt64) : BaseIO Unit := do
  sendSuper1V selfV "UIResponder" "validateCommand:" cmd
  let act ← sendSig0 cmd UICommand.sel_action
  let lnKeySel ← objcSel "lnKey:"
  if act == lnKeySel then
    let plist ← sendSig0 cmd UICommand.sel_propertyList
    let avail := (← msgSend1 (← objcClass "LNKeys") "available:" plist) &&& 0xFF
    if avail == 0 then
      let attrs ← sendSig0 cmd UICommand.sel_attributes
      let disabled := attrs ||| Constants.UIMenuElementAttributesDisabled
      sendSig1V cmd UICommand.sel_setAttributes_ disabled

/-- `-[LNSceneDelegate window]` -/
@[always_inline]
def sceneWindowCore (selfV _sel : UInt64) : BaseIO UInt64 :=
  assocGet selfV "ls_key_scene_window"

/-- `-[LNSceneDelegate setWindow:]` -/
@[always_inline]
def sceneSetWindowCore (selfV _sel win : UInt64) : BaseIO Unit :=
  assocSet selfV "ls_key_scene_window" win Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC

/-- `-[LNSceneDelegate scene:willConnectToSession:options:]` -/
@[always_inline]
def sceneWillConnectCore (isMacCatalyst : Bool) (selfV _sel scene _sess _opts : UInt64) : BaseIO Unit := do
  let macCls ← nsClassFromStr "LNMac"
  let mac ← msgSend0 macCls "shared"
  if mac != 0 then
    let keep := (← msgSend1 mac "keepsScene:" scene) &&& 0xFF
    if keep == 0 then
      return ()
  LNApplyFontAppearance
  let winAlloc ← msgSend0 (← objcClass "UIWindow") "alloc"
  let win ← sendSig1 winAlloc UIWindow.sel_initWithWindowScene_ scene
  msgSend1V selfV "setWindow:" win
  arcRelease win
  let w ← msgSend0 selfV "window"
  let appStyle ← LNAppearance
  sendSig1V w UIView.sel_setOverrideUserInterfaceStyle_ appStyle
  let rootAlloc ← msgSend0 (← objcClass "LNRootController") "alloc"
  let rootVC ← msgSend0 rootAlloc "init"
  sendSig1V w UIWindow.sel_setRootViewController_ rootVC
  arcRelease rootVC
  let covAlloc ← msgSend0 (← objcClass "UIView") "alloc"
  let cover ← msgSend0 covAlloc "init"
  let bgCol ← sendSig0 (← objcClass "UIColor") UIColor.cls_systemBackgroundColor
  sendSig1V cover UIView.sel_setBackgroundColor_ bgCol
  -- UIViewAutoresizingFlexibleWidth (2) | UIViewAutoresizingFlexibleHeight (16) = 18
  sendSig1V cover UIView.sel_setAutoresizingMask_ 18
  assocSet selfV "ls_key_scene_cover" cover Constants.OBJC_ASSOCIATION_RETAIN_NONATOMIC
  arcRelease cover
  if isMacCatalyst then
    -- AAPCS64 2×f64 HFA (`CGSizeMake(390.0, 640.0)` passed directly in `d0, d1`)
    let szPtr ← alloca 16
    storeF64 szPtr 0 (← f64OfBits 0x4078600000000000) -- 390.0
    storeF64 szPtr 8 (← f64OfBits 0x4084000000000000) -- 640.0
    let restr ← sendSig0 scene UIWindowScene.sel_sizeRestrictions
    sendSigHfa2V restr UISceneSizeRestrictions.sel_setMinimumSize_ szPtr
  sendSig0V w UIWindow.sel_makeKeyAndVisible
  let nc ← sendSig0 (← objcClass "NSNotificationCenter") NSNotificationCenter.cls_defaultCenter
  let capNote ← loadExtPtr "UIScreenCapturedDidChangeNotification"
  sendSig4V nc NSNotificationCenter.sel_addObserver_selector_name_object_
    selfV (← objcSel "capturedChanged") capNote 0
  msgSend1V selfV "phase:" (← nsStr "inactive")

/-- `-[LNSceneDelegate sceneDidDisconnect:]` -/
@[always_inline]
def sceneDidDisconnectCore (selfV _sel _scene : UInt64) : BaseIO Unit := do
  let macCls ← nsClassFromStr "LNMac"
  let mac ← msgSend0 macCls "shared"
  if mac == 0 then
    return ()
  let w ← msgSend0 selfV "window"
  if w != 0 then
    let store ← msgSend0 (← objcClass "LNStore") "shared"
    msgSend1V store "setOnChange:" 0
  msgSend1V selfV "setWindow:" 0
  msgSend0V mac "sceneGone"

/-- `-[LNSceneDelegate phase:]` (uses AAPCS64 4×f64 HFA `CGRect` return + argument in `d0..d3`). -/
@[always_inline]
def scenePhaseCore (isMacCatalyst : Bool) (selfV _sel name : UInt64) : BaseIO Unit := do
  let covered ←
    if isMacCatalyst then
      nsStrEq name "background"
    else
      pure (!(← nsStrEq name "active"))
  let cover ← assocGet selfV "ls_key_scene_cover"
  if !covered then
    sendSig0V cover UIView.sel_removeFromSuperview
  else
    let w ← msgSend0 selfV "window"
    if w != 0 then
      -- AAPCS64 4×f64 HFA: `bounds` returns `CGRect` in `d0..d3`; `setFrame:` takes `CGRect` in `d0..d3`
      let boundsPtr ← sendSigRetHfa4 w UIView.sel_bounds
      sendSigHfa4V cover UIView.sel_setFrame_ boundsPtr
      sendSig1V w UIView.sel_addSubview_ cover
  let store ← msgSend0 (← objcClass "LNStore") "shared"
  let payload ← nsMutDict
  dictSet payload "scene" name
  msgSend1V store "system:" payload

/-- `-[LNSceneDelegate capturedChanged]` -/
@[always_inline]
def sceneCapturedChangedCore (selfV _sel : UInt64) : BaseIO Unit := do
  let w ← msgSend0 selfV "window"
  let ws ← sendSig0 w UIWindow.sel_windowScene
  let scr ← sendSig0 ws UIWindowScene.sel_screen
  let cap := (← sendSig0 scr UIScreen.sel_isCaptured) &&& 0xFF
  let store ← msgSend0 (← objcClass "LNStore") "shared"
  let payload ← nsMutDict
  dictSet payload "captured" (← nsNumBool cap)
  msgSend1V store "system:" payload

end LeanNativeObjC.LNApp
