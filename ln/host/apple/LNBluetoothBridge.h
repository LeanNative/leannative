#ifndef LN_BLUETOOTH_BRIDGE_H
#define LN_BLUETOOTH_BRIDGE_H

#import <Foundation/Foundation.h>
#import "LNAppleHost.h"

NS_ASSUME_NONNULL_BEGIN

/** Scripted mock sensor behavior for simulator & headless tests (matches `BluetoothAuth.Fake.Script`). */
typedef NS_ENUM(NSInteger, LNBluetoothMockMode) {
    LNBluetoothMockModeLive = 0,       /* Real CoreBluetooth + LocalAuthentication + Keychain */
    LNBluetoothMockModeInRange = 1,    /* Scripted `LeanNative HR` sending BPM every 250ms */
    LNBluetoothMockModeAbsent = 2,     /* Connection times out immediately (`failed (timeout)`) */
    LNBluetoothMockModeDropsAfter3 = 3 /* Disconnects cleanly after 3 BPM readings */
};

/**
 * Pure Objective-C (ZERO Swift) capability bridge implementing `LNAppleHostDelegate` for:
 *   - `Caps.auth` (`0x0401`): `LAContext` (LocalAuthentication) or deterministic mock
 *   - `Caps.kvGet/kvSet/kvDelete` (`0x0201`–`0x0203`): Keychain (`Security`) or `NSUserDefaults` in mock mode
 *   - `Caps.bleState/bleConnect/bleClose/bleWrite/bleMeasurements` (`0x0501`–`0x0505`):
 *       `CBCentralManager` + `CBPeripheral` (CoreBluetooth) for Heart Rate Service `180D` (`2A37` / `2A39`),
 *       or deterministic simulator mock sensor.
 *   - `Caps.clipboardGet` (`0x0601`) & `Caps.probeRun` (`0x0602`) for `NativeDemo`.
 */
@interface LNBluetoothBridge : NSObject <LNAppleHostDelegate>

@property (nonatomic, assign, readonly) LNBluetoothMockMode mockMode;
@property (nonatomic, assign) BOOL mockAuth;
@property (nonatomic, copy, nullable) NSString *mockClipboardText;

- (instancetype)initWithMockMode:(LNBluetoothMockMode)mockMode
                        mockAuth:(BOOL)mockAuth
                      kvSuiteName:(nullable NSString *)suiteName NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/** Clear any persisted KV entries in the configured suite (used by clean test launches). */
- (void)resetKVStore;

@end

NS_ASSUME_NONNULL_END

#endif /* LN_BLUETOOTH_BRIDGE_H */
