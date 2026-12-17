// Objective-C verification harness linking generated LNCapabilities.m against Security + Foundation + UIKit
// on Apple iOS Simulator (`iphonesimulator`), exercising key.*, random.bytes, clock.*, timezone, audio.*, camera.*.
#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <UIKit/UIKit.h>
#import "LeanNativeShell.h"

// Minimal shell symbols referenced by unrelated arms in the full LNCapabilities.m emitted by `leannative-shell`.
UIUserInterfaceStyle LNAppearance(void) { return UIUserInterfaceStyleUnspecified; }

@implementation LNDocuments
+ (NSMutableDictionary<NSString *, NSDictionary *> *)all {
    static NSMutableDictionary *d;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ d = [NSMutableDictionary dictionary]; });
    return d;
}
@end

@implementation LNStore
+ (instancetype)shared { return nil; }
- (NSDictionary *)view { return @{}; }
- (NSInteger)seq { return 0; }
- (NSString *)failure { return nil; }
- (void)start {}
- (void)send:(LNPath *)path event:(NSDictionary *)event {}
- (void)drain {}
- (void)system:(NSDictionary *)event {}
@end

@implementation LNAppDelegate
- (void)lnKey:(UICommand *)command {}
@end

static NSDictionary *runCap(LNCapabilities *caps, NSString *name, NSDictionary *args) {
    __block NSDictionary *out = nil;
    [caps run:name args:args answer:^(NSDictionary *res) { out = res; }];
    return out;
}

static NSData *hexToData(NSString *hex) {
    if (![hex isKindOfClass:NSString.class] || hex.length % 2 != 0) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:hex.length / 2];
    uint8_t *bytes = data.mutableBytes;
    for (NSUInteger i = 0; i < hex.length; i += 2) {
        unsigned int v = 0;
        if (sscanf([[hex substringWithRange:NSMakeRange(i, 2)] UTF8String], "%02x", &v) != 1) return nil;
        bytes[i / 2] = (uint8_t)v;
    }
    return data;
}

static NSString *dataToHex(NSData *data) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSMutableString *s = [NSMutableString stringWithCapacity:data.length * 2];
    for (NSUInteger i = 0; i < data.length; i++) [s appendFormat:@"%02x", bytes[i]];
    return s;
}

static BOOL verifyP256Signature(NSString *pubHex, SecKeyAlgorithm alg, NSData *input, NSString *sigHex) {
    NSData *pubData = hexToData(pubHex);
    NSData *rawSig = hexToData(sigHex);
    if (!pubData || !rawSig || rawSig.length != 64) return NO;
    SecKeyRef pubKey = SecKeyCreateWithData((__bridge CFDataRef)pubData,
        (__bridge CFDictionaryRef)@{
            (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
            (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPublic
        }, NULL);
    if (!pubKey) return NO;
    // Encode raw 64-byte (r||s) into ASN.1 DER SEQUENCE { INTEGER r, INTEGER s } for SecKeyVerifySignature.
    const uint8_t *raw = (const uint8_t *)rawSig.bytes;
    NSMutableData *inner = [NSMutableData data];
    for (int comp = 0; comp < 2; comp++) {
        const uint8_t *c = raw + comp * 32;
        NSUInteger off = 0;
        while (off < 31 && c[off] == 0) off++;
        BOOL padZero = (c[off] & 0x80) != 0;
        uint8_t len = (uint8_t)((32 - off) + (padZero ? 1 : 0));
        uint8_t hdr[2] = {0x02, len};
        [inner appendBytes:hdr length:2];
        if (padZero) {
            uint8_t z = 0;
            [inner appendBytes:&z length:1];
        }
        [inner appendBytes:c + off length:32 - off];
    }
    NSMutableData *der = [NSMutableData data];
    uint8_t seq[2] = {0x30, (uint8_t)inner.length};
    [der appendBytes:seq length:2];
    [der appendData:inner];
    CFErrorRef err = NULL;
    BOOL ok = SecKeyVerifySignature(pubKey, alg, (__bridge CFDataRef)input, (__bridge CFDataRef)der, &err);
    if (err) CFRelease(err);
    CFRelease(pubKey);
    return ok;
}

@interface CapVerifyDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation CapVerifyDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    int failures = 0;
    LNCapabilities *caps = [LNCapabilities new];

    #define CHECK(label, cond, extra) do { \
        BOOL _ok = (cond); \
        NSString *_line = [NSString stringWithFormat:@"%@ %-38s %@", _ok ? @"ok  " : @"FAIL", label, (extra) ?: @""]; \
        [lines addObject:_line]; \
        NSLog(@"%@", _line); \
        if (!_ok) failures++; \
    } while (0)

    // 1. clock.now, clock.timezone, timezone
    NSDictionary *clk = runCap(caps, @"clock.now", @{});
    CHECK("clock.now",
          [clk[@"monoMs"] unsignedLongLongValue] > 0 &&
          [clk[@"wallMs"] longLongValue] > 1700000000000LL &&
          [clk[@"wallSource"] isEqualToString:@"rtc"] &&
          clk[@"tzOffsetMin"] != nil,
          clk);

    NSDictionary *ctz = runCap(caps, @"clock.timezone", @{@"zone": @"UTC"});
    CHECK("clock.timezone(UTC)",
          ([ctz[@"id"] isEqualToString:@"GMT"] || [ctz[@"id"] isEqualToString:@"UTC"]) &&
          [ctz[@"offset"] integerValue] == 0,
          ctz);

    NSDictionary *tz = runCap(caps, @"timezone", @{@"zone": @"America/New_York", @"at": @1704067200});
    CHECK("timezone(America/New_York)",
          [tz[@"id"] isEqualToString:@"America/New_York"] &&
          [tz[@"offset"] integerValue] == -18000,
          tz);

    NSDictionary *tzUnknown = runCap(caps, @"clock.timezone", @{@"zone": @"Invalid/Nowhere"});
    CHECK("clock.timezone(unknown)", [tzUnknown[@"error"] isEqualToString:@"unknown"], tzUnknown);

    // 2. random.bytes
    NSDictionary *rndA = runCap(caps, @"random.bytes", @{@"count": @32});
    NSDictionary *rndB = runCap(caps, @"random.bytes", @{@"count": @32});
    NSDictionary *rnd0 = runCap(caps, @"random.bytes", @{@"count": @0});
    NSDictionary *rndBig = runCap(caps, @"random.bytes", @{@"count": @4097});
    CHECK("random.bytes(32) distinct",
          [rndA[@"ok"] boolValue] && [rndB[@"ok"] boolValue] &&
          [rndA[@"hex"] length] == 64 && [rndB[@"hex"] length] == 64 &&
          ![rndA[@"hex"] isEqualToString:rndB[@"hex"]],
          rndA);
    CHECK("random.bytes(0)", [rnd0[@"ok"] boolValue] && [rnd0[@"hex"] isEqualToString:@""], rnd0);
    CHECK("random.bytes(4097) badArgs",
          ![rndBig[@"ok"] boolValue] && [rndBig[@"error"] isEqualToString:@"badArgs"],
          rndBig);

    // 3. audio.* & camera.* structured unsupported arms
    NSDictionary *audOpen = runCap(caps, @"audio.open", @{@"direction": @"playback", @"sampleRate": @48000, @"channels": @1, @"frameSamples": @160});
    NSDictionary *audClose = runCap(caps, @"audio.close", @{@"handle": @1});
    NSDictionary *camOpen = runCap(caps, @"camera.open", @{@"sensorId": @0, @"width": @640, @"height": @480, @"format": @"raw10"});
    NSDictionary *camList = runCap(caps, @"camera.list", @{});
    CHECK("audio.open unsupported", [audOpen[@"error"] isEqualToString:@"unsupported"] && [audOpen[@"kind"] isEqualToString:@"unsupported"], audOpen);
    CHECK("audio.close unsupported", [audClose[@"error"] isEqualToString:@"unsupported"] && [audClose[@"kind"] isEqualToString:@"unsupported"], audClose);
    CHECK("camera.open unsupported", [camOpen[@"error"] isEqualToString:@"unsupported"] && [camOpen[@"kind"] isEqualToString:@"unsupported"], camOpen);
    CHECK("camera.list unsupported", [camList[@"error"] isEqualToString:@"unsupported"] && [camList[@"kind"] isEqualToString:@"unsupported"], camList);

    // 4. key.* lifecycle
    NSString *svc = @"com.leannative.verify";
    runCap(caps, @"key.delete", @{@"key": @"verify-a", @"service": svc});
    runCap(caps, @"key.delete", @{@"key": @"verify-b", @"service": svc});
    runCap(caps, @"key.delete", @{@"key": @"verify-req", @"service": svc});

    NSDictionary *kBadCurve = runCap(caps, @"key.create", @{@"key": @"verify-bad", @"service": svc, @"curve": @"ed25519"});
    CHECK("key.create(ed25519) unsupported", ![kBadCurve[@"ok"] boolValue] && [kBadCurve[@"kind"] isEqualToString:@"unsupported"], kBadCurve);

    NSDictionary *kReq = runCap(caps, @"key.create", @{@"key": @"verify-req", @"service": svc, @"hardware": @"required"});
    BOOL reqValid = ([kReq[@"ok"] boolValue] && [kReq[@"backed"] isEqualToString:@"secureEnclave"] && [kReq[@"publicKey"] length] == 130) ||
                    (![kReq[@"ok"] boolValue] && [kReq[@"kind"] isEqualToString:@"unsupported"]);
    CHECK("key.create(required) SE or unsup", reqValid, kReq);
    if ([kReq[@"ok"] boolValue]) runCap(caps, @"key.delete", @{@"key": @"verify-req", @"service": svc});

    NSDictionary *ka = runCap(caps, @"key.create", @{@"key": @"verify-a", @"service": svc, @"hardware": @"preferred", @"access": @"unlocked"});
    NSDictionary *kb = runCap(caps, @"key.create", @{@"key": @"verify-b", @"service": svc, @"hardware": @"preferred", @"access": @"unlocked"});
    NSString *pubA = ka[@"publicKey"] ?: @"";
    NSString *pubB = kb[@"publicKey"] ?: @"";
    BOOL backedValidA = [ka[@"backed"] isEqualToString:@"secureEnclave"] || [ka[@"backed"] isEqualToString:@"software"];
    CHECK("key.create(A)", [ka[@"ok"] boolValue] && [ka[@"curve"] isEqualToString:@"p256"] && pubA.length == 130 && [pubA hasPrefix:@"04"] && backedValidA, ka);
    CHECK("key.create(B)", [kb[@"ok"] boolValue] && [kb[@"curve"] isEqualToString:@"p256"] && pubB.length == 130 && [pubB hasPrefix:@"04"], kb);

    NSDictionary *kDup = runCap(caps, @"key.create", @{@"key": @"verify-a", @"service": svc, @"hardware": @"preferred"});
    CHECK("key.create(duplicate) rejected", ![kDup[@"ok"] boolValue] && [kDup[@"error"] isEqualToString:@"duplicate"], kDup);

    NSDictionary *kPubA = runCap(caps, @"key.public", @{@"key": @"verify-a", @"service": svc});
    CHECK("key.public(A) matches create", [kPubA[@"ok"] boolValue] && [kPubA[@"publicKey"] isEqualToString:pubA], kPubA);

    NSDictionary *kInfoA = runCap(caps, @"key.info", @{@"key": @"verify-a", @"service": svc});
    CHECK("key.info(A) exists",
          [kInfoA[@"ok"] boolValue] && [kInfoA[@"exists"] boolValue] &&
          [kInfoA[@"curve"] isEqualToString:@"p256"] &&
          [kInfoA[@"publicKey"] isEqualToString:pubA] &&
          [kInfoA[@"backed"] isEqualToString:(ka[@"backed"] ?: @"")] &&
          [kInfoA[@"access"] isEqualToString:@"unlocked"],
          kInfoA);

    NSDictionary *dhAB = runCap(caps, @"key.agree", @{@"key": @"verify-a", @"service": svc, @"peerPublicKey": pubB});
    NSDictionary *dhBA = runCap(caps, @"key.agree", @{@"key": @"verify-b", @"service": svc, @"peerPublicKey": pubA});
    CHECK("key.agree(A,B) == key.agree(B,A) 32B",
          [dhAB[@"ok"] boolValue] && [dhBA[@"ok"] boolValue] &&
          [dhAB[@"sharedSecret"] length] == 64 &&
          [dhAB[@"sharedSecret"] isEqualToString:dhBA[@"sharedSecret"]],
          dhAB);

    NSData *msgData = [@"hello silo" dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *sigMsg = runCap(caps, @"key.sign", @{@"key": @"verify-a", @"service": svc, @"message": dataToHex(msgData)});
    BOOL msgSigOk = [sigMsg[@"ok"] boolValue] && verifyP256Signature(pubA, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, msgData, sigMsg[@"signature"]);
    CHECK("key.sign(message) + SecKeyVerify", msgSigOk && [sigMsg[@"signature"] length] == 128, sigMsg);

    uint8_t digestBuf[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(msgData.bytes, (CC_LONG)msgData.length, digestBuf);
    NSData *digestData = [NSData dataWithBytes:digestBuf length:CC_SHA256_DIGEST_LENGTH];
    NSDictionary *sigDig = runCap(caps, @"key.sign", @{@"key": @"verify-a", @"service": svc, @"digest32": dataToHex(digestData)});
    BOOL digSigOk = [sigDig[@"ok"] boolValue] && verifyP256Signature(pubA, kSecKeyAlgorithmECDSASignatureDigestX962SHA256, digestData, sigDig[@"signature"]);
    CHECK("key.sign(digest32) + SecKeyVerify", digSigOk && [sigDig[@"signature"] length] == 128, sigDig);

    NSDictionary *delA = runCap(caps, @"key.delete", @{@"key": @"verify-a", @"service": svc});
    NSDictionary *delB = runCap(caps, @"key.delete", @{@"key": @"verify-b", @"service": svc});
    NSDictionary *delA2 = runCap(caps, @"key.delete", @{@"key": @"verify-a", @"service": svc});
    NSDictionary *infoAfter = runCap(caps, @"key.info", @{@"key": @"verify-a", @"service": svc});
    CHECK("key.delete(A,B) + key.info absent",
          [delA[@"ok"] boolValue] && [delB[@"ok"] boolValue] && [delA2[@"ok"] boolValue] &&
          [infoAfter[@"ok"] boolValue] && ![infoAfter[@"exists"] boolValue],
          infoAfter);

    NSString *summary = [NSString stringWithFormat:@"CAP_VERIFY_STATUS=%d\n%@\n",
                         failures == 0 ? 0 : 1, [lines componentsJoinedByString:@"\n"]];
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    [summary writeToURL:[docs URLByAppendingPathComponent:@"cap_verify_result.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return YES;
}
@end

@interface CapVerifySceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation CapVerifySceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [UIViewController new];
    [self.window makeKeyAndVisible];
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([CapVerifyDelegate class]));
    }
}
