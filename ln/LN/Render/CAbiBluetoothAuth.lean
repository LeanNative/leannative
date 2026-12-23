module

public import Examples.BluetoothAuth
public import LN.Render.CAbi

/-! C-callable ABI exports for `Examples.BluetoothAuth`. -/

public section

namespace LN.Render.CAbiBluetoothAuth

open LN LN.Render LN.Render.CAbi

initialize btAuthSessions : SessionTable Examples.BluetoothAuth.Model Examples.BluetoothAuth.Msg ← IO.mkRef #[]

@[export ln_btauth_init]
def lnBtAuthInit (width : UInt32) (dark : UInt8) (testMode : UInt8) : IO UInt64 := do
  let app :=
    if testMode != 0 then
      { Examples.BluetoothAuth.app with init := ({ testMode := true }, .none) }
    else
      Examples.BluetoothAuth.app
  allocSession btAuthSessions (Session.init app { width, dark := dark != 0 })

@[export ln_btauth_take_patches]
def lnBtAuthTakePatches (handle : UInt64) : IO ByteArray :=
  withSession btAuthSessions handle Session.takePatches

@[export ln_btauth_step_event]
def lnBtAuthStepEvent (handle : UInt64) (eventBytes : ByteArray) : IO ByteArray :=
  match Event.decode eventBytes with
  | none => pure encodeError
  | some ev => withSession btAuthSessions handle (Session.stepInput Examples.BluetoothAuth.app · (.event ev))

@[export ln_btauth_reply_cap]
def lnBtAuthReplyCap (handle : UInt64) (callId : UInt64) (isOk : UInt8) (errCode : UInt32)
    (payload : ByteArray) : IO ByteArray :=
  let res : Result := if isOk != 0 then .ok payload else .error ⟨errCode⟩
  withSession btAuthSessions handle (Session.stepInput Examples.BluetoothAuth.app · (.signal callId.toNat (.reply res)))

@[export ln_btauth_fire_timer]
def lnBtAuthFireTimer (handle : UInt64) (timerId : UInt64) : IO ByteArray :=
  withSession btAuthSessions handle (Session.stepInput Examples.BluetoothAuth.app · (.signal timerId.toNat .tick))

@[export ln_btauth_emit_sub]
def lnBtAuthEmitSub (handle : UInt64) (subId : UInt64) (payload : ByteArray) : IO ByteArray :=
  withSession btAuthSessions handle (Session.stepInput Examples.BluetoothAuth.app · (.sub subId.toNat payload))

@[export ln_btauth_set_env]
def lnBtAuthSetEnv (handle : UInt64) (width : UInt32) (dark : UInt8) : IO ByteArray :=
  withSession btAuthSessions handle (Session.stepInput Examples.BluetoothAuth.app · (.env { width, dark := dark != 0 }))

@[export ln_btauth_drain_asks]
def lnBtAuthDrainAsks (handle : UInt64) : IO ByteArray :=
  withSession btAuthSessions handle Session.drainAsks

@[export ln_btauth_free]
def lnBtAuthFree (handle : UInt64) : IO Unit :=
  freeSession btAuthSessions handle

end LN.Render.CAbiBluetoothAuth
