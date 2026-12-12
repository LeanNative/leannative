# Living Specification

## Unlocking, reading the heart rate, and what happens when the sensor fails

A person unlocks the monitor with Face ID, connects to the LeanNative HR sensor, watches its readings, resets its energy expended and locks the app; on a new launch the sensor is remembered until they forget it. Then the sensor is out of range, goes out of range after three readings, and is disconnected by locking the app, and each time the screen says so.

### Steps

- ✓ Launching in test mode shows the 'Locked' screen with 'Unlock'
- ✓ Unlocking and connecting shows 'Connected: LeanNative HR', its readings, and 'Last sensor: LeanNative HR'
- ✓ 'Reset energy expended' is acknowledged, 'Disconnect' leaves it 'Not connected', and 'Lock' locks it
- ✓ A new launch, unlocked, still shows 'Last sensor: LeanNative HR' until 'Forget'
- ✓ A sensor out of range: 'not connected: failed (timeout)', and Connect is offered again
- ✓ A sensor that goes out of range after '3 readings': 'readings stopped: disconnected'
- ✓ Locking while it reads disconnects the sensor, and the locked screen still says 'locked'

### Visual Checkpoints

- `bluetooth-auth-locked` — The screen reads 'Locked' and offers 'Unlock'
- `bluetooth-auth-reading` — The monitor reads 'Connected: LeanNative HR' and offers 'Reset energy expended'
- `bluetooth-auth-remembered` — The monitor reads 'Last sensor: LeanNative HR' and offers 'Forget'
