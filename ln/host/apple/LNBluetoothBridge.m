#import "LNBluetoothBridge.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <Security/Security.h>

/* Capability IDs matching ln/LN/Core/Cap.lean & ln/caps.lock */
static const uint64_t kCapKvGet           = 0x0201ULL;
static const uint64_t kCapKvSet           = 0x0202ULL;
static const uint64_t kCapKvDelete        = 0x0203ULL;
static const uint64_t kCapAuth            = 0x0401ULL;
static const uint64_t kCapBleState        = 0x0501ULL;
static const uint64_t kCapBleConnect      = 0x0502ULL;
static const uint64_t kCapBleClose        = 0x0503ULL;
static const uint64_t kCapBleWrite        = 0x0504ULL;
static const uint64_t kCapBleMeasurements = 0x0505ULL;
static const uint64_t kCapClipboardGet    = 0x0601ULL;
static const uint64_t kCapProbeRun        = 0x0602ULL;

static NSString * const kHRServiceUUID = @"180D";
static NSString * const kHRMeasurementUUID = @"2A37";
static NSString * const kHRControlPointUUID = @"2A39";
static NSString * const kFakeSensorId = @"fake-heart-rate-sensor";
static NSString * const kFakeSensorName = @"LeanNative HR";
static const uint64_t kFakeRates[] = { 72, 74, 77, 79, 76, 73, 71, 70 };
static const size_t kFakeRatesCount = sizeof(kFakeRates) / sizeof(kFakeRates[0]);

static NSString *LNBridgeNSString(LNStr s) {
    if (!s.data || s.len == 0) return @"";
    NSString *res = [[NSString alloc] initWithBytes:s.data length:s.len encoding:NSUTF8StringEncoding];
    return res ?: @"";
}

static NSData *LNDataFromBuf(const LNBuf *b) {
    if (!b->data || b->len == 0) return [NSData data];
    return [NSData dataWithBytes:b->data length:b->len];
}

static void LNPutNSString(LNBuf *b, NSString *str) {
    NSData *utf8 = [(str ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
    ln_put_str(b, (const char *)utf8.bytes, (size_t)utf8.length);
}

static NSString *LNBleStateString(CBManagerState st) {
    switch (st) {
        case CBManagerStatePoweredOn:    return @"poweredOn";
        case CBManagerStatePoweredOff:   return @"poweredOff";
        case CBManagerStateUnauthorized: return @"unauthorized";
        case CBManagerStateUnsupported:  return @"unsupported";
        case CBManagerStateResetting:    return @"resetting";
        case CBManagerStateUnknown:
        default:                         return @"unknown";
    }
}

static BOOL LNParseHeartRatePacket(NSData *data, uint64_t *outBpm) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    size_t len = (size_t)data.length;
    if (len < 2) return NO;
    if ((bytes[0] & 0x01) == 0) {
        *outBpm = (uint64_t)bytes[1];
        return YES;
    }
    if (len < 3) return NO;
    *outBpm = (uint64_t)bytes[1] + 256ULL * (uint64_t)bytes[2];
    return YES;
}

@interface LNBluetoothBridge () <CBCentralManagerDelegate, CBPeripheralDelegate>
@end

@implementation LNBluetoothBridge {
    LNBluetoothMockMode _mockMode;
    NSString *_kvSuiteName;
    NSUserDefaults *_kvDefaults;

    /* Live CoreBluetooth state */
    CBCentralManager *_central;
    CBPeripheral *_connectedPeripheral;
    CBCharacteristic *_measurementChar;
    CBCharacteristic *_controlPointChar;
    __weak LNAppleHost *_activeHost;
    BOOL _hasPendingConnect;
    uint64_t _pendingConnectCallId;
    NSString *_pendingConnectService;
    BOOL _hasPendingWrite;
    uint64_t _pendingWriteCallId;
    BOOL _hasActiveSub;
    uint64_t _activeSubId;

    /* Deterministic mock sensor state */
    BOOL _mockConnected;
    NSUInteger _mockBeatIndex;
    dispatch_source_t _mockBeatTimer;
}

- (instancetype)initWithMockMode:(LNBluetoothMockMode)mockMode
                        mockAuth:(BOOL)mockAuth
                     kvSuiteName:(NSString * _Nullable)suiteName {
    self = [super init];
    if (self) {
        _mockMode = mockMode;
        _mockAuth = mockAuth;
        _kvSuiteName = suiteName.length > 0 ? [suiteName copy] : @"art.fralex.leannative.ln.btauth";
        _kvDefaults = [NSUserDefaults standardUserDefaults];
    }
    return self;
}

- (void)dealloc {
    [self stopMockTimer];
}

- (LNBluetoothMockMode)mockMode { return _mockMode; }

- (NSString *)defaultsKeyFor:(NSString *)key {
    return [NSString stringWithFormat:@"ln.kv.%@.%@", _kvSuiteName, key];
}

- (void)resetKVStore {
    NSString *prefix = [NSString stringWithFormat:@"ln.kv.%@.", _kvSuiteName];
    NSDictionary<NSString *, id> *all = [_kvDefaults dictionaryRepresentation];
    for (NSString *k in all.allKeys) {
        if ([k hasPrefix:prefix]) {
            [_kvDefaults removeObjectForKey:k];
        }
    }
    [_kvDefaults synchronize];
}

- (void)ensureCentral {
    if (!_central && _mockMode == LNBluetoothMockModeLive) {
        _central = [[CBCentralManager alloc] initWithDelegate:self queue:dispatch_get_main_queue()];
    }
}

/* ============================================================================
 * KV / Keychain helpers
 * ============================================================================ */

- (NSString * _Nullable)kvGetKey:(NSString *)key {
    if (_mockMode != LNBluetoothMockModeLive || _mockAuth) {
        return [_kvDefaults stringForKey:[self defaultsKeyFor:key]];
    }
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: _kvSuiteName,
        (__bridge id)kSecAttrAccount: key,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (st != errSecSuccess || !result) return nil;
    NSData *data = (__bridge_transfer NSData *)result;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

- (BOOL)kvSetKey:(NSString *)key value:(NSString *)value {
    if (_mockMode != LNBluetoothMockModeLive || _mockAuth) {
        [_kvDefaults setObject:value forKey:[self defaultsKeyFor:key]];
        [_kvDefaults synchronize];
        return YES;
    }
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: _kvSuiteName,
        (__bridge id)kSecAttrAccount: key,
    };
    OSStatus st = SecItemUpdate((__bridge CFDictionaryRef)query,
                                (__bridge CFDictionaryRef)@{ (__bridge id)kSecValueData: data });
    if (st == errSecItemNotFound) {
        NSMutableDictionary *add = [query mutableCopy];
        add[(__bridge id)kSecValueData] = data;
        st = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
    }
    return (st == errSecSuccess);
}

- (BOOL)kvDeleteKey:(NSString *)key {
    if (_mockMode != LNBluetoothMockModeLive || _mockAuth) {
        [_kvDefaults removeObjectForKey:[self defaultsKeyFor:key]];
        [_kvDefaults synchronize];
        return YES;
    }
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: _kvSuiteName,
        (__bridge id)kSecAttrAccount: key,
    };
    OSStatus st = SecItemDelete((__bridge CFDictionaryRef)query);
    return (st == errSecSuccess || st == errSecItemNotFound);
}

/* ============================================================================
 * Mock BLE Heart Rate Measurement emitter
 * ============================================================================ */

- (void)stopMockTimer {
    if (_mockBeatTimer) {
        dispatch_source_cancel(_mockBeatTimer);
        _mockBeatTimer = nil;
    }
}

- (void)emitMeasurementToHost:(LNAppleHost *)host
                        subId:(uint64_t)subId
                       isBeat:(BOOL)isBeat
                          bpm:(uint64_t)bpm
                       reason:(NSString *)reason {
    LNBuf b;
    ln_buf_init(&b);
    ln_put_bool(&b, isBeat);
    ln_put_nat(&b, bpm);
    LNPutNSString(&b, reason);
    NSData *payload = LNDataFromBuf(&b);
    ln_buf_free(&b);
    [host emitSubId:subId payload:payload];
}

- (void)startMockMeasurementsForHost:(LNAppleHost *)host subId:(uint64_t)subId {
    [self stopMockTimer];
    if (!_mockConnected) {
        [self emitMeasurementToHost:host subId:subId isBeat:NO bpm:0 reason:@"disconnected"];
        return;
    }
    _mockBeatIndex = 0;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(200 * NSEC_PER_MSEC)),
                              250 * NSEC_PER_MSEC,
                              20 * NSEC_PER_MSEC);
    __weak typeof(self) weakSelf = self;
    __weak LNAppleHost *weakHost = host;
    dispatch_source_set_event_handler(timer, ^{
        __strong typeof(weakSelf) s = weakSelf;
        __strong LNAppleHost *h = weakHost;
        if (!s || !h || !s->_hasActiveSub || s->_activeSubId != subId) {
            dispatch_source_cancel(timer);
            return;
        }
        if (!s->_mockConnected) {
            [s stopMockTimer];
            [s emitMeasurementToHost:h subId:subId isBeat:NO bpm:0 reason:@"disconnected"];
            return;
        }
        if (s->_mockMode == LNBluetoothMockModeDropsAfter3 && s->_mockBeatIndex >= 3) {
            s->_mockConnected = NO;
            [s stopMockTimer];
            [s emitMeasurementToHost:h subId:subId isBeat:NO bpm:0 reason:@"disconnected"];
            return;
        }
        uint64_t bpm = kFakeRates[s->_mockBeatIndex % kFakeRatesCount];
        s->_mockBeatIndex += 1;
        [s emitMeasurementToHost:h subId:subId isBeat:YES bpm:bpm reason:@""];
    });
    _mockBeatTimer = timer;
    dispatch_resume(timer);
}

/* ============================================================================
 * LNAppleHostDelegate capability handlers
 * ============================================================================ */

- (BOOL)lnHost:(LNAppleHost *)host
  handleCallId:(uint64_t)callId
           cap:(uint64_t)capId
       request:(NSData *)request {
    _activeHost = host;
    const uint8_t *bytes = (const uint8_t *)request.bytes;
    size_t len = (size_t)request.length;

    if (capId == kCapKvGet) {
        size_t pos = 0;
        LNStr key = { NULL, 0 };
        if (!ln_get_str(bytes, len, &pos, &key) || pos != len) {
            free(key.data);
            [host replyCallId:callId isOk:NO errCode:0xE001 payload:nil];
            return YES;
        }
        NSString *val = [self kvGetKey:LNBridgeNSString(key)];
        free(key.data);
        LNBuf b;
        ln_buf_init(&b);
        if (val) {
            ln_put_bool(&b, true);
            LNPutNSString(&b, val);
        } else {
            ln_put_bool(&b, false);
        }
        NSData *resp = LNDataFromBuf(&b);
        ln_buf_free(&b);
        dispatch_async(dispatch_get_main_queue(), ^{
            [host replyCallId:callId isOk:YES errCode:0 payload:resp];
        });
        return YES;
    }

    if (capId == kCapKvSet) {
        size_t pos = 0;
        LNStr key = { NULL, 0 }, val = { NULL, 0 };
        if (!ln_get_str(bytes, len, &pos, &key) || !ln_get_str(bytes, len, &pos, &val) || pos != len) {
            free(key.data);
            free(val.data);
            [host replyCallId:callId isOk:NO errCode:0xE001 payload:nil];
            return YES;
        }
        BOOL ok = [self kvSetKey:LNBridgeNSString(key) value:LNBridgeNSString(val)];
        free(key.data);
        free(val.data);
        LNBuf b;
        ln_buf_init(&b);
        ln_put_bool(&b, ok);
        NSData *resp = LNDataFromBuf(&b);
        ln_buf_free(&b);
        dispatch_async(dispatch_get_main_queue(), ^{
            [host replyCallId:callId isOk:YES errCode:0 payload:resp];
        });
        return YES;
    }

    if (capId == kCapKvDelete) {
        size_t pos = 0;
        LNStr key = { NULL, 0 };
        if (!ln_get_str(bytes, len, &pos, &key) || pos != len) {
            free(key.data);
            [host replyCallId:callId isOk:NO errCode:0xE001 payload:nil];
            return YES;
        }
        BOOL ok = [self kvDeleteKey:LNBridgeNSString(key)];
        free(key.data);
        LNBuf b;
        ln_buf_init(&b);
        ln_put_bool(&b, ok);
        NSData *resp = LNDataFromBuf(&b);
        ln_buf_free(&b);
        dispatch_async(dispatch_get_main_queue(), ^{
            [host replyCallId:callId isOk:YES errCode:0 payload:resp];
        });
        return YES;
    }

    if (capId == kCapAuth) {
        size_t pos = 0;
        LNStr reason = { NULL, 0 };
        if (!ln_get_str(bytes, len, &pos, &reason) || pos != len) {
            free(reason.data);
            [host replyCallId:callId isOk:NO errCode:0xE001 payload:nil];
            return YES;
        }
        NSString *nsReason = LNBridgeNSString(reason);
        free(reason.data);
        if (_mockAuth || _mockMode != LNBluetoothMockModeLive) {
            LNBuf b;
            ln_buf_init(&b);
            ln_put_bool(&b, true);
            LNPutNSString(&b, @"");
            NSData *resp = LNDataFromBuf(&b);
            ln_buf_free(&b);
            dispatch_async(dispatch_get_main_queue(), ^{
                [host replyCallId:callId isOk:YES errCode:0 payload:resp];
            });
            return YES;
        }
        LAContext *ctx = [[LAContext alloc] init];
        NSError *canErr = nil;
        if (![ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&canErr]) {
            LNBuf b;
            ln_buf_init(&b);
            ln_put_bool(&b, false);
            LNPutNSString(&b, canErr.localizedDescription ?: @"unavailable");
            NSData *resp = LNDataFromBuf(&b);
            ln_buf_free(&b);
            dispatch_async(dispatch_get_main_queue(), ^{
                [host replyCallId:callId isOk:YES errCode:0 payload:resp];
            });
            return YES;
        }
        [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthentication
            localizedReason:(nsReason.length > 0 ? nsReason : @"Authenticate")
                      reply:^(BOOL success, NSError * _Nullable error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                LNBuf b;
                ln_buf_init(&b);
                ln_put_bool(&b, success);
                LNPutNSString(&b, success ? @"" : (error.localizedDescription ?: @"cancelled"));
                NSData *resp = LNDataFromBuf(&b);
                ln_buf_free(&b);
                [host replyCallId:callId isOk:YES errCode:0 payload:resp];
            });
        }];
        return YES;
    }

    if (capId == kCapBleState) {
        NSString *st = @"poweredOn";
        if (_mockMode == LNBluetoothMockModeLive) {
            [self ensureCentral];
            st = LNBleStateString(_central.state);
        }
        LNBuf b;
        ln_buf_init(&b);
        LNPutNSString(&b, st);
        NSData *resp = LNDataFromBuf(&b);
        ln_buf_free(&b);
        dispatch_async(dispatch_get_main_queue(), ^{
            [host replyCallId:callId isOk:YES errCode:0 payload:resp];
        });
        return YES;
    }

    if (capId == kCapBleConnect) {
        size_t pos = 0;
        LNStr svc = { NULL, 0 };
        if (!ln_get_str(bytes, len, &pos, &svc) || pos != len) {
            free(svc.data);
            [host replyCallId:callId isOk:NO errCode:0xE001 payload:nil];
            return YES;
        }
        NSString *serviceUUID = LNBridgeNSString(svc);
        free(svc.data);

        if (_mockMode != LNBluetoothMockModeLive) {
            LNBuf b;
            ln_buf_init(&b);
            if (_mockMode == LNBluetoothMockModeAbsent ||
                ![serviceUUID.uppercaseString isEqualToString:kHRServiceUUID]) {
                ln_put_bool(&b, false);
                LNPutNSString(&b, @"failed (timeout)");
                LNPutNSString(&b, @"");
            } else {
                _mockConnected = YES;
                _mockBeatIndex = 0;
                ln_put_bool(&b, true);
                LNPutNSString(&b, kFakeSensorId);
                LNPutNSString(&b, kFakeSensorName);
            }
            NSData *resp = LNDataFromBuf(&b);
            ln_buf_free(&b);
            dispatch_async(dispatch_get_main_queue(), ^{
                [host replyCallId:callId isOk:YES errCode:0 payload:resp];
            });
            return YES;
        }

        [self ensureCentral];
        _hasPendingConnect = YES;
        _pendingConnectCallId = callId;
        _pendingConnectService = serviceUUID;
        if (_central.state == CBManagerStatePoweredOn) {
            CBUUID *u = [CBUUID UUIDWithString:serviceUUID];
            [_central scanForPeripheralsWithServices:@[u] options:nil];
        } else {
            _hasPendingConnect = NO;
            LNBuf b;
            ln_buf_init(&b);
            ln_put_bool(&b, false);
            LNPutNSString(&b, LNBleStateString(_central.state));
            LNPutNSString(&b, @"");
            NSData *resp = LNDataFromBuf(&b);
            ln_buf_free(&b);
            dispatch_async(dispatch_get_main_queue(), ^{
                [host replyCallId:callId isOk:YES errCode:0 payload:resp];
            });
        }
        return YES;
    }

    if (capId == kCapBleClose) {
        if (_mockMode != LNBluetoothMockModeLive) {
            _mockConnected = NO;
            [self stopMockTimer];
        } else if (_connectedPeripheral) {
            [_central cancelPeripheralConnection:_connectedPeripheral];
            _connectedPeripheral = nil;
            _measurementChar = nil;
            _controlPointChar = nil;
        }
        LNBuf b;
        ln_buf_init(&b);
        ln_put_bool(&b, true);
        NSData *resp = LNDataFromBuf(&b);
        ln_buf_free(&b);
        dispatch_async(dispatch_get_main_queue(), ^{
            [host replyCallId:callId isOk:YES errCode:0 payload:resp];
        });
        return YES;
    }

    if (capId == kCapBleWrite) {
        size_t pos = 0;
        LNStr sid = { NULL, 0 }, charUuid = { NULL, 0 };
        uint8_t *payload = NULL;
        size_t payloadLen = 0;
        if (!ln_get_str(bytes, len, &pos, &sid) ||
            !ln_get_str(bytes, len, &pos, &charUuid) ||
            !ln_get_bytes(bytes, len, &pos, &payload, &payloadLen) ||
            pos != len) {
            free(sid.data);
            free(charUuid.data);
            free(payload);
            [host replyCallId:callId isOk:NO errCode:0xE001 payload:nil];
            return YES;
        }
        NSString *nsChar = LNBridgeNSString(charUuid);
        NSData *writeData = payloadLen > 0 ? [NSData dataWithBytes:payload length:payloadLen] : [NSData data];
        free(sid.data);
        free(charUuid.data);
        free(payload);

        if (_mockMode != LNBluetoothMockModeLive) {
            BOOL ok = _mockConnected &&
                      [nsChar.uppercaseString isEqualToString:kHRControlPointUUID] &&
                      writeData.length == 1 && ((const uint8_t *)writeData.bytes)[0] == 1;
            LNBuf b;
            ln_buf_init(&b);
            ln_put_bool(&b, ok);
            NSData *resp = LNDataFromBuf(&b);
            ln_buf_free(&b);
            dispatch_async(dispatch_get_main_queue(), ^{
                [host replyCallId:callId isOk:YES errCode:0 payload:resp];
            });
            return YES;
        }

        if (_connectedPeripheral && _controlPointChar) {
            _hasPendingWrite = YES;
            _pendingWriteCallId = callId;
            [_connectedPeripheral writeValue:writeData
                           forCharacteristic:_controlPointChar
                                        type:CBCharacteristicWriteWithResponse];
        } else {
            LNBuf b;
            ln_buf_init(&b);
            ln_put_bool(&b, false);
            NSData *resp = LNDataFromBuf(&b);
            ln_buf_free(&b);
            dispatch_async(dispatch_get_main_queue(), ^{
                [host replyCallId:callId isOk:YES errCode:0 payload:resp];
            });
        }
        return YES;
    }

    if (capId == kCapClipboardGet && self.mockClipboardText != nil) {
        LNBuf b;
        ln_buf_init(&b);
        LNPutNSString(&b, self.mockClipboardText);
        NSData *resp = LNDataFromBuf(&b);
        ln_buf_free(&b);
        dispatch_async(dispatch_get_main_queue(), ^{
            [host replyCallId:callId isOk:YES errCode:0 payload:resp];
        });
        return YES;
    }

    if (capId == kCapProbeRun) {
        size_t pos = 0;
        LNStr probe = { NULL, 0 };
        if (!ln_get_str(bytes, len, &pos, &probe) || pos != len) {
            free(probe.data);
            [host replyCallId:callId isOk:NO errCode:0xE001 payload:nil];
            return YES;
        }
        NSString *name = LNBridgeNSString(probe);
        free(probe.data);
        NSString *result = nil;
        if ([name hasPrefix:@"tcp.echo:"]) {
            result = [@"echo: " stringByAppendingString:[name substringFromIndex:9]];
        } else {
            result = [NSString stringWithFormat:@"{\"ok\":true,\"probe\":\"%@\"}", name];
        }
        LNBuf b;
        ln_buf_init(&b);
        LNPutNSString(&b, result);
        NSData *resp = LNDataFromBuf(&b);
        ln_buf_free(&b);
        dispatch_async(dispatch_get_main_queue(), ^{
            [host replyCallId:callId isOk:YES errCode:0 payload:resp];
        });
        return YES;
    }

    return NO;
}

- (BOOL)lnHost:(LNAppleHost *)host
 startListenId:(uint64_t)subId
           cap:(uint64_t)capId
       request:(NSData *)request {
    (void)request;
    if (capId != kCapBleMeasurements) return NO;
    _activeHost = host;
    _hasActiveSub = YES;
    _activeSubId = subId;
    if (_mockMode != LNBluetoothMockModeLive) {
        [self startMockMeasurementsForHost:host subId:subId];
    } else if (_connectedPeripheral && _measurementChar) {
        [_connectedPeripheral setNotifyValue:YES forCharacteristic:_measurementChar];
    }
    return YES;
}

- (void)lnHost:(LNAppleHost *)host stopId:(uint64_t)askId {
    (void)host;
    if (_hasActiveSub && _activeSubId == askId) {
        _hasActiveSub = NO;
        [self stopMockTimer];
        if (_connectedPeripheral && _measurementChar) {
            [_connectedPeripheral setNotifyValue:NO forCharacteristic:_measurementChar];
        }
    }
}

/* ============================================================================
 * Live CBCentralManagerDelegate & CBPeripheralDelegate
 * ============================================================================ */

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    (void)central;
}

- (void)centralManager:(CBCentralManager *)central
 didDiscoverPeripheral:(CBPeripheral *)peripheral
     advertisementData:(NSDictionary<NSString *, id> *)advertisementData
                  RSSI:(NSNumber *)RSSI {
    (void)advertisementData;
    (void)RSSI;
    if (!_hasPendingConnect) return;
    [central stopScan];
    _connectedPeripheral = peripheral;
    _connectedPeripheral.delegate = self;
    [central connectPeripheral:peripheral options:nil];
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    (void)central;
    CBUUID *svc = [CBUUID UUIDWithString:(_pendingConnectService ?: kHRServiceUUID)];
    [peripheral discoverServices:@[svc]];
}

- (void)centralManager:(CBCentralManager *)central
didFailToConnectPeripheral:(CBPeripheral *)peripheral
                 error:(NSError *)error {
    (void)central;
    (void)peripheral;
    if (_hasPendingConnect && _activeHost) {
        uint64_t cid = _pendingConnectCallId;
        _hasPendingConnect = NO;
        LNBuf b;
        ln_buf_init(&b);
        ln_put_bool(&b, false);
        LNPutNSString(&b, error.localizedDescription ?: @"connect failed");
        LNPutNSString(&b, @"");
        NSData *resp = LNDataFromBuf(&b);
        ln_buf_free(&b);
        [_activeHost replyCallId:cid isOk:YES errCode:0 payload:resp];
    }
}

- (void)centralManager:(CBCentralManager *)central
didDisconnectPeripheral:(CBPeripheral *)peripheral
                 error:(NSError *)error {
    (void)central;
    if (peripheral != _connectedPeripheral) return;
    _connectedPeripheral = nil;
    _measurementChar = nil;
    _controlPointChar = nil;
    if (_hasActiveSub && _activeHost) {
        NSString *why = error ? (error.localizedDescription ?: @"disconnected") : @"disconnected";
        [self emitMeasurementToHost:_activeHost subId:_activeSubId isBeat:NO bpm:0 reason:why];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (error || peripheral.services.count == 0) {
        if (_hasPendingConnect && _activeHost) {
            uint64_t cid = _pendingConnectCallId;
            _hasPendingConnect = NO;
            LNBuf b;
            ln_buf_init(&b);
            ln_put_bool(&b, false);
            LNPutNSString(&b, error.localizedDescription ?: @"no heart-rate service");
            LNPutNSString(&b, @"");
            NSData *resp = LNDataFromBuf(&b);
            ln_buf_free(&b);
            [_activeHost replyCallId:cid isOk:YES errCode:0 payload:resp];
        }
        return;
    }
    [peripheral discoverCharacteristics:@[
        [CBUUID UUIDWithString:kHRMeasurementUUID],
        [CBUUID UUIDWithString:kHRControlPointUUID],
    ] forService:peripheral.services.firstObject];
}

- (void)peripheral:(CBPeripheral *)peripheral
didDiscoverCharacteristicsForService:(CBService *)service
             error:(NSError *)error {
    (void)error;
    for (CBCharacteristic *c in service.characteristics) {
        if ([c.UUID isEqual:[CBUUID UUIDWithString:kHRMeasurementUUID]]) {
            _measurementChar = c;
        } else if ([c.UUID isEqual:[CBUUID UUIDWithString:kHRControlPointUUID]]) {
            _controlPointChar = c;
        }
    }
    if (_hasPendingConnect && _activeHost) {
        uint64_t cid = _pendingConnectCallId;
        _hasPendingConnect = NO;
        LNBuf b;
        ln_buf_init(&b);
        ln_put_bool(&b, true);
        LNPutNSString(&b, peripheral.identifier.UUIDString);
        LNPutNSString(&b, peripheral.name ?: peripheral.identifier.UUIDString);
        NSData *resp = LNDataFromBuf(&b);
        ln_buf_free(&b);
        [_activeHost replyCallId:cid isOk:YES errCode:0 payload:resp];
    }
    if (_hasActiveSub && _measurementChar) {
        [peripheral setNotifyValue:YES forCharacteristic:_measurementChar];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral
didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic
             error:(NSError *)error {
    (void)peripheral;
    if (error || !_hasActiveSub || !_activeHost) return;
    if (![characteristic.UUID isEqual:[CBUUID UUIDWithString:kHRMeasurementUUID]]) return;
    uint64_t bpm = 0;
    if (characteristic.value && LNParseHeartRatePacket(characteristic.value, &bpm)) {
        [self emitMeasurementToHost:_activeHost subId:_activeSubId isBeat:YES bpm:bpm reason:@""];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral
didWriteValueForCharacteristic:(CBCharacteristic *)characteristic
             error:(NSError *)error {
    (void)peripheral;
    (void)characteristic;
    if (_hasPendingWrite && _activeHost) {
        uint64_t cid = _pendingWriteCallId;
        _hasPendingWrite = NO;
        LNBuf b;
        ln_buf_init(&b);
        ln_put_bool(&b, error == nil);
        NSData *resp = LNDataFromBuf(&b);
        ln_buf_free(&b);
        [_activeHost replyCallId:cid isOk:YES errCode:0 payload:resp];
    }
}

@end
