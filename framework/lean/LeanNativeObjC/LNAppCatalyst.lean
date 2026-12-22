/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import LeanNativeObjC.LNApp

/-!
  # LeanNativeObjC.LNAppCatalyst

  Mac Catalyst entry module for `LNApp.m` (`isMacCatalyst := true`).
  Compiled directly via `lean-silicon --no-init --no-main --no-boxed compile-file`.
-/

namespace LeanNativeObjC.LNAppCatalyst

open LeanNativeObjC.FFI
open LeanNativeObjC.LNApp

def __ls_globals : Array (String × Nat × Bool × Array UInt8) := appGlobals
def __ls_objc_global_blocks : Array (String × String × String) := appGlobalBlocks
def __ls_objc_classes : Array (String × String × Array (String × String × String × Bool)) := appObjcClasses
def __ls_objc_imageinfo : Bool := true

@[export main]
def appMain (argc : UInt32) (argv : UInt64) : BaseIO UInt32 := mainCore argc argv

@[export ls_lnapp_scene_connect_invoke]
def sceneConnectInvoke (blk note : UInt64) : BaseIO Unit := sceneConnectInvokeCore blk note

@[export ls_lnapp_didFinishLaunching]
def didFinishLaunching (selfV sel app opts : UInt64) : BaseIO UInt64 :=
  didFinishLaunchingCore selfV sel app opts

@[export ls_lnapp_configForSession]
def configForSession (selfV sel app session opts : UInt64) : BaseIO UInt64 :=
  configForSessionCore selfV sel app session opts

@[export ls_lnapp_buildMenu]
def buildMenu (selfV sel builder : UInt64) : BaseIO Unit := buildMenuCore selfV sel builder

@[export ls_lnapp_keyCommands]
def keyCommands (selfV sel : UInt64) : BaseIO UInt64 := keyCommandsCore selfV sel

@[export ls_lnapp_lnKey]
def lnKey (selfV sel cmd : UInt64) : BaseIO Unit := lnKeyCore selfV sel cmd

@[export ls_lnapp_canPerformAction]
def canPerformAction (selfV sel act sender : UInt64) : BaseIO UInt64 :=
  canPerformActionCore selfV sel act sender

@[export ls_lnapp_validateCommand]
def validateCommand (selfV sel cmd : UInt64) : BaseIO Unit := validateCommandCore selfV sel cmd

@[export ls_lnscene_window]
def sceneWindow (selfV sel : UInt64) : BaseIO UInt64 := sceneWindowCore selfV sel

@[export ls_lnscene_setWindow]
def sceneSetWindow (selfV sel win : UInt64) : BaseIO Unit := sceneSetWindowCore selfV sel win

@[export ls_lnscene_willConnect]
def sceneWillConnect (selfV sel scene sess opts : UInt64) : BaseIO Unit :=
  sceneWillConnectCore true selfV sel scene sess opts

@[export ls_lnscene_didBecomeActive]
def sceneDidBecomeActive (selfV _sel _scene : UInt64) : BaseIO Unit := do
  msgSend1V selfV "phase:" (← nsStr "active")
  msgSend0V (← objcClass "LNKeys") "ensureMenu"

@[export ls_lnscene_willResignActive]
def sceneWillResignActive (selfV _sel _scene : UInt64) : BaseIO Unit := do
  msgSend1V selfV "phase:" (← nsStr "inactive")

@[export ls_lnscene_willEnterForeground]
def sceneWillEnterForeground (selfV _sel _scene : UInt64) : BaseIO Unit := do
  msgSend1V selfV "phase:" (← nsStr "inactive")

@[export ls_lnscene_didEnterBackground]
def sceneDidEnterBackground (selfV _sel _scene : UInt64) : BaseIO Unit := do
  msgSend1V selfV "phase:" (← nsStr "background")

@[export ls_lnscene_didDisconnect]
def sceneDidDisconnect (selfV sel scene : UInt64) : BaseIO Unit :=
  sceneDidDisconnectCore selfV sel scene

@[export ls_lnscene_phase]
def scenePhase (selfV sel name : UInt64) : BaseIO Unit :=
  scenePhaseCore true selfV sel name

@[export ls_lnscene_capturedChanged]
def sceneCapturedChanged (selfV sel : UInt64) : BaseIO Unit :=
  sceneCapturedChangedCore selfV sel

end LeanNativeObjC.LNAppCatalyst
