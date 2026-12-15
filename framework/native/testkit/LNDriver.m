// LNDriver: Journey v2 XCTest driver implementing the 10-op JSON-lines protocol (plus `end`).
// Connects to the host listener on 127.0.0.1:<LEANNATIVE_DRIVER_PORT>, reads one JSON command per line,
// and replies with one JSON object per line (`{"ok":true,...}` or `{"ok":false,"error":"..."}`).
//
// In Debug builds of the app under test, LNDriver opens an ephemeral 127.0.0.1:0 listener and passes
// LEANNATIVE_INSPECTOR_PORT in app.launchEnvironment so the app's strictly read-only `#if DEBUG`
// LNDebugInspector connects back to expose geometry, clipping, truncation, 5-point hitTest occlusion,
// WCAG relative-luminance contrast, and row custom actions (swipe/menu/pointer). Release builds omit
// LNDebugInspector completely; LNDriver degrades cleanly when the inspector does not connect.
//
// XCTest idle waits remain enabled: skipping them drops taps during UIKit screen transitions.

#import <XCTest/XCTest.h>
#import <CommonCrypto/CommonDigest.h>
#include <arpa/inet.h>
#include <errno.h>
#include <math.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
#import "LNTest.h"

typedef id<XCUIElementSnapshot> LNNode;

// Keep XCTest idle waits intact: skipping them (tried 2026-11-01) caused touches to land during
// screen transitions where UIKit drops them.

static NSTimeInterval const LNPollInterval = 0.15;
static NSTimeInterval const LNStillTimeout = 5.0;
static NSTimeInterval const LNFocusTimeout = 15.0;
static NSTimeInterval const LNRefocusInterval = 3.0;
static NSTimeInterval const LNDefaultActTimeout = 10.0;

static NSString *LNStripped(NSString *text) {
    return [(text ?: @"") stringByReplacingOccurrencesOfString:@"\u200B" withString:@""];
}

static NSNumber *LNBool(BOOL b) { return b ? @YES : @NO; }

static double LNFinite(double v) { return isfinite(v) ? v : 0.0; }

static NSDictionary *LNRectDict(CGRect r) {
    if (CGRectIsNull(r) || CGRectIsEmpty(r)) return @{@"x": @0, @"y": @0, @"w": @0, @"h": @0};
    return @{@"x": @(LNFinite(r.origin.x)), @"y": @(LNFinite(r.origin.y)),
             @"w": @(LNFinite(r.size.width)), @"h": @(LNFinite(r.size.height))};
}

static BOOL LNParseRectDict(id obj, CGRect *out) {
    if (![obj isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *d = (NSDictionary *)obj;
    if (![d[@"x"] respondsToSelector:@selector(doubleValue)] ||
        ![d[@"y"] respondsToSelector:@selector(doubleValue)] ||
        ![d[@"w"] respondsToSelector:@selector(doubleValue)] ||
        ![d[@"h"] respondsToSelector:@selector(doubleValue)]) return NO;
    *out = CGRectMake([d[@"x"] doubleValue], [d[@"y"] doubleValue], [d[@"w"] doubleValue], [d[@"h"] doubleValue]);
    return YES;
}

static NSString *LNStripRowKey(NSString *ident) {
    if (![ident isKindOfClass:NSString.class]) return @"";
    if ([ident hasPrefix:@"rowKey:"]) return [ident substringFromIndex:7];
    return @"";
}

static NSString *LNSha256Hex(const void *bytes, size_t len) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes, (CC_LONG)len, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static BOOL LNIsTextInputType(XCUIElementType t) {
    return t == XCUIElementTypeTextField || t == XCUIElementTypeSecureTextField || t == XCUIElementTypeTextView;
}

static NSString *LNLabelOf(LNNode n) { return LNStripped(n.label ?: @""); }

static NSString *LNValueStringOf(LNNode n) {
    if ([n.value isKindOfClass:NSString.class]) return LNStripped(n.value);
    if ([n.value isKindOfClass:NSNumber.class]) return [((NSNumber *)n.value) stringValue];
    return @"";
}

static NSString *LNPlaceholderOf(LNNode n) {
    return [n.placeholderValue isKindOfClass:NSString.class] ? LNStripped(n.placeholderValue) : @"";
}

static BOOL LNHasKeyboardFocus(LNNode n) {
    id node = n;
    if (![node respondsToSelector:NSSelectorFromString(@"hasKeyboardFocus")]) return NO;
    return [[node valueForKey:@"hasKeyboardFocus"] boolValue];
}

static BOOL LNIsSelected(LNNode n) {
    id node = n;
    if ([node respondsToSelector:@selector(isSelected)]) return n.isSelected;
    return NO;
}

@interface LNHit : NSObject
@property (nonatomic, strong) LNNode node;
@property (nonatomic, strong) NSArray<LNNode> *ancestors;
@property (nonatomic) NSUInteger order;
@property (nonatomic, copy) NSString *handle;
@property (nonatomic, copy, nullable) NSString *parentHandle;
@property (nonatomic, copy) NSString *role;
@property (nonatomic, copy) NSString *rowKey;
@end

@implementation LNHit
@end

static NSString *LNRoleOf(LNNode n, NSArray<LNNode> *ancestors) {
    XCUIElementType t = n.elementType;
    if (t == XCUIElementTypeButton) {
        BOOL inTabBar = NO, inNavBar = NO;
        for (LNNode a in ancestors) {
            if (a.elementType == XCUIElementTypeTabBar) inTabBar = YES;
            if (a.elementType == XCUIElementTypeNavigationBar) inNavBar = YES;
        }
        if (inTabBar) return @"tab";
        NSString *ident = n.identifier ?: @"";
        NSString *label = LNLabelOf(n);
        if (inNavBar && ([ident isEqualToString:@"BackButton"] || [label isEqualToString:@"Back"])) return @"navBack";
        NSString *val = LNValueStringOf(n);
        if ([val isEqualToString:@"expanded"] || [val isEqualToString:@"collapsed"]) return @"disclosure";
        return @"button";
    }
    if (t == XCUIElementTypeTextField) return @"field";
    if (t == XCUIElementTypeSecureTextField) return @"secureField";
    if (t == XCUIElementTypeTextView) return @"textArea";
    if (t == XCUIElementTypeSwitch) return @"toggle";
    if (t == XCUIElementTypeStepper) return @"stepper";
    if (t == XCUIElementTypeCell) return @"row";
    if (t == XCUIElementTypeNavigationBar) return @"navBar";
    if (t == XCUIElementTypeTabBar) return @"tabBar";
    if (t == XCUIElementTypeToolbar) return @"toolbar";
    if (t == XCUIElementTypeStatusBar) return @"statusBadge";
    if (t == XCUIElementTypeAlert) return @"alert";
    if (t == XCUIElementTypeSheet) return @"sheet";
    if (t == XCUIElementTypeTable || t == XCUIElementTypeCollectionView) return @"list";
    if (t == XCUIElementTypeKeyboard) return @"keyboard";
    if (t == XCUIElementTypeLink) return @"link";
    if (t == XCUIElementTypeActivityIndicator) return @"progress";
    if (t == XCUIElementTypeImage) return @"icon";
    if (t == XCUIElementTypeGroup) return @"group";
    if (t == XCUIElementTypeStaticText) {
        NSString *val = LNValueStringOf(n);
        if (val.length > 0 && ![val isEqualToString:LNLabelOf(n)]) return @"labeled";
        return @"text";
    }
    return @"other";
}

static NSArray<LNHit *> *LNFlatten(LNNode root) {
    NSMutableArray<LNHit *> *hits = [NSMutableArray array];
    NSMutableArray<LNNode> *ancestors = [NSMutableArray array];
    NSMutableArray<NSString *> *handles = [NSMutableArray array];
    void (^__block walk)(LNNode) = nil;
    void (^w)(LNNode) = ^(LNNode n) {
        LNHit *h = [LNHit new];
        h.node = n;
        h.ancestors = [ancestors copy];
        h.order = hits.count;
        h.handle = [NSString stringWithFormat:@"%lu", (unsigned long)h.order];
        h.parentHandle = handles.lastObject;
        h.role = LNRoleOf(n, h.ancestors);
        h.rowKey = LNStripRowKey(n.identifier);
        [hits addObject:h];
        [ancestors addObject:n];
        [handles addObject:h.handle];
        for (LNNode c in n.children) walk(c);
        [handles removeLastObject];
        [ancestors removeLastObject];
    };
    walk = w;
    w(root);
    return hits;
}

static BOOL LNIsIn(LNHit *h, LNNode container) { return [h.ancestors containsObject:container]; }

static BOOL LNRoleMatches(LNHit *h, NSString *wantRole) {
    if (!wantRole.length || [wantRole isEqualToString:@"other"]) return YES;
    NSString *have = h.role;
    XCUIElementType t = h.node.elementType;
    if ([have isEqualToString:wantRole]) return YES;
    if ([wantRole isEqualToString:@"button"]) {
        return t == XCUIElementTypeButton;
    }
    if ([wantRole isEqualToString:@"picker"]) {
        return t == XCUIElementTypeButton;
    }
    if ([wantRole isEqualToString:@"disclosure"]) {
        return t == XCUIElementTypeButton && ([LNValueStringOf(h.node) isEqualToString:@"expanded"] || [LNValueStringOf(h.node) isEqualToString:@"collapsed"]);
    }
    if ([wantRole isEqualToString:@"navBack"]) {
        if (t != XCUIElementTypeButton) return NO;
        NSString *ident = h.node.identifier ?: @"";
        NSString *label = LNLabelOf(h.node);
        return [ident isEqualToString:@"BackButton"] || [label isEqualToString:@"Back"];
    }
    if ([wantRole isEqualToString:@"field"]) {
        return LNIsTextInputType(t);
    }
    if ([wantRole isEqualToString:@"text"]) {
        return t == XCUIElementTypeStaticText;
    }
    if ([wantRole isEqualToString:@"labeled"]) {
        return t == XCUIElementTypeStaticText;
    }
    if ([wantRole isEqualToString:@"tab"]) {
        return t == XCUIElementTypeButton || t == XCUIElementTypeCell;
    }
    if ([wantRole isEqualToString:@"row"]) {
        return t == XCUIElementTypeCell;
    }
    if ([wantRole isEqualToString:@"group"]) {
        return t == XCUIElementTypeGroup || t == XCUIElementTypeOther;
    }
    return NO;
}

static BOOL LNLabelMatches(LNHit *h, NSString *wantRole, NSString *wantLabel) {
    if (wantLabel.length == 0) return YES;
    NSString *label = LNLabelOf(h.node);
    if ([label isEqualToString:wantLabel]) return YES;
    if ([wantRole isEqualToString:@"field"] || [wantRole isEqualToString:@"secureField"] || [wantRole isEqualToString:@"textArea"]) {
        if ([LNPlaceholderOf(h.node) isEqualToString:wantLabel]) return YES;
    }
    if ([wantRole isEqualToString:@"text"]) {
        if ([LNValueStringOf(h.node) isEqualToString:wantLabel]) return YES;
    }
    if ([wantRole isEqualToString:@"tab"] || [wantRole isEqualToString:@"row"]) {
        // A row's label may live on a primary child label when the cell itself is a container.
        if (label.length == 0) {
            for (LNNode c in h.node.children) {
                if ([LNLabelOf(c) isEqualToString:wantLabel]) return YES;
            }
        }
    }
    return NO;
}

static BOOL LNNodeContainsText(LNNode n, NSString *anchor) {
    if ([LNLabelOf(n) isEqualToString:anchor] || [LNValueStringOf(n) isEqualToString:anchor]) return YES;
    for (LNNode c in n.children) {
        if (LNNodeContainsText(c, anchor)) return YES;
    }
    return NO;
}

static BOOL LNKeyOf(id name, id modifiers, NSString **key, XCUIKeyModifierFlags *flags, NSString **why) {
    if (![name isKindOfClass:NSString.class] || ![name length]) { *why = @"key: no key"; return NO; }
    if (modifiers && ![modifiers isKindOfClass:NSArray.class]) { *why = @"key: modifiers must be a list"; return NO; }
    NSDictionary<NSString *, NSString *> *named = @{
        @"return": XCUIKeyboardKeyReturn, @"escape": XCUIKeyboardKeyEscape,
        @"tab": XCUIKeyboardKeyTab, @"space": XCUIKeyboardKeySpace, @"delete": XCUIKeyboardKeyDelete,
        @"up": XCUIKeyboardKeyUpArrow, @"down": XCUIKeyboardKeyDownArrow,
        @"left": XCUIKeyboardKeyLeftArrow, @"right": XCUIKeyboardKeyRightArrow
    };
    NSString *k = named[name];
    if (!k && [name rangeOfComposedCharacterSequenceAtIndex:0].length == [name length]) k = name;
    if (!k) { *why = [NSString stringWithFormat:@"key: %@ is not a valid key", name]; return NO; }
    XCUIKeyModifierFlags f = XCUIKeyModifierNone;
    for (id m in (NSArray *)modifiers ?: @[]) {
        if ([m isEqual:@"cmd"]) f |= XCUIKeyModifierCommand;
        else if ([m isEqual:@"shift"]) f |= XCUIKeyModifierShift;
        else if ([m isEqual:@"alt"]) f |= XCUIKeyModifierOption;
        else if ([m isEqual:@"ctrl"]) f |= XCUIKeyModifierControl;
        else { *why = [NSString stringWithFormat:@"key: %@ is not a valid modifier", m]; return NO; }
    }
    *key = k;
    *flags = f;
    return YES;
}

static void LNSleep(NSTimeInterval s) {
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]];
}

static BOOL LNShowsAt(LNNode n, CGPoint point) {
    for (LNNode c in n.children) {
        XCUIElementType t = c.elementType;
        BOOL shows = t == XCUIElementTypeButton || t == XCUIElementTypeStaticText || t == XCUIElementTypeTextField ||
                     t == XCUIElementTypeTextView || t == XCUIElementTypeSecureTextField || t == XCUIElementTypeImage ||
                     t == XCUIElementTypeCell || t == XCUIElementTypeTable || t == XCUIElementTypeScrollView ||
                     t == XCUIElementTypeCollectionView || t == XCUIElementTypeAlert || t == XCUIElementTypeSheet ||
                     t == XCUIElementTypeKeyboard || t == XCUIElementTypeSwitch || t == XCUIElementTypeStepper;
        if (shows && CGRectContainsPoint(c.frame, point)) return YES;
        if (LNShowsAt(c, point)) return YES;
    }
    return NO;
}

static NSDictionary *LNScreenshotBitmap(CGRect regionPts, CGSize viewportPts, NSString *saveTo,
                                        NSData **outPixels, NSUInteger *outW, NSUInteger *outH,
                                        NSString **outHash, BOOL *outBlank, NSError **outErr) {
    XCUIScreenshot *shot = XCUIScreen.mainScreen.screenshot;
    UIImage *img = shot.image;
    CGImageRef cg = img.CGImage;
    if (!cg) {
        if (outErr) *outErr = [NSError errorWithDomain:@"LNDriver" code:1 userInfo:@{NSLocalizedDescriptionKey: @"screenshot has no CGImage"}];
        return nil;
    }
    size_t fullW = CGImageGetWidth(cg);
    size_t fullH = CGImageGetHeight(cg);
    CGImageRef target = CGImageRetain(cg);
    if (!CGRectIsNull(regionPts) && !CGRectIsEmpty(regionPts) && viewportPts.width > 0 && viewportPts.height > 0) {
        double sx = (double)fullW / viewportPts.width;
        double sy = (double)fullH / viewportPts.height;
        CGRect pxRect = CGRectMake(floor(regionPts.origin.x * sx), floor(regionPts.origin.y * sy),
                                   ceil(regionPts.size.width * sx), ceil(regionPts.size.height * sy));
        CGRect bounds = CGRectMake(0, 0, fullW, fullH);
        pxRect = CGRectIntersection(pxRect, bounds);
        if (!CGRectIsNull(pxRect) && !CGRectIsEmpty(pxRect)) {
            CGImageRef cropped = CGImageCreateWithImageInRect(cg, pxRect);
            if (cropped) {
                CGImageRelease(target);
                target = cropped;
            }
        }
    }
    size_t w = CGImageGetWidth(target);
    size_t h = CGImageGetHeight(target);
    size_t bpr = w * 4;
    NSMutableData *buf = [NSMutableData dataWithLength:bpr * h];
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(buf.mutableBytes, w, h, 8, bpr, srgb,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(srgb);
    if (!ctx) {
        CGImageRelease(target);
        if (outErr) *outErr = [NSError errorWithDomain:@"LNDriver" code:2 userInfo:@{NSLocalizedDescriptionKey: @"bitmap context failed"}];
        return nil;
    }
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), target);
    CGContextRelease(ctx);

    BOOL blank = YES;
    const uint8_t *px = (const uint8_t *)buf.bytes;
    size_t totalPx = w * h;
    if (totalPx > 0) {
        size_t stride = totalPx > 10000 ? (totalPx / 10000) : 1;
        uint8_t r0 = px[0], g0 = px[1], b0 = px[2];
        for (size_t i = stride; i < totalPx; i += stride) {
            const uint8_t *p = px + i * 4;
            if (p[0] != r0 || p[1] != g0 || p[2] != b0) { blank = NO; break; }
        }
    }
    NSString *hash = LNSha256Hex(buf.bytes, buf.length);
    NSString *savedPath = nil;
    if (saveTo.length > 0) {
        NSString *parent = saveTo.stringByDeletingLastPathComponent;
        if (parent.length > 0) {
            [NSFileManager.defaultManager createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:nil];
        }
        UIImage *outImg = [UIImage imageWithCGImage:target];
        NSData *png = UIImagePNGRepresentation(outImg);
        if (!png || ![png writeToFile:saveTo atomically:YES]) {
            CGImageRelease(target);
            if (outErr) *outErr = [NSError errorWithDomain:@"LNDriver" code:3 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"failed writing PNG to %@", saveTo]}];
            return nil;
        }
        savedPath = saveTo;
    }
    CGImageRelease(target);
    if (outPixels) *outPixels = buf;
    if (outW) *outW = w;
    if (outH) *outH = h;
    if (outHash) *outHash = hash;
    if (outBlank) *outBlank = blank;
    return @{@"width": @(w), @"height": @(h), @"sha256": hash, @"blank": LNBool(blank),
             @"pngPath": savedPath ?: [NSNull null]};
}

static double LNChangedPct(NSData *prev, NSUInteger pw, NSUInteger ph, NSData *cur, NSUInteger cw, NSUInteger ch) {
    if (!prev || pw != cw || ph != ch || prev.length != cur.length || cw == 0 || ch == 0) return 100.0;
    const uint8_t *a = (const uint8_t *)prev.bytes;
    const uint8_t *b = (const uint8_t *)cur.bytes;
    size_t total = cw * ch;
    size_t changed = 0;
    for (size_t i = 0; i < total; i++) {
        size_t o = i * 4;
        if (a[o] != b[o] || a[o + 1] != b[o + 1] || a[o + 2] != b[o + 2]) changed++;
    }
    return ((double)changed * 100.0) / (double)total;
}

@interface LNDriver : XCTestCase
@property (nonatomic, strong) XCUIApplication *app;
@property (nonatomic, strong, nullable) LNNode root;
@property (nonatomic, strong) NSArray<LNHit *> *hits;
@property (nonatomic) NSUInteger snapshots;
@property (nonatomic) NSUInteger frameId;
@property (nonatomic, copy) NSString *lastFrameHash;
@property (nonatomic, strong, nullable) NSData *lastPixels;
@property (nonatomic) NSUInteger lastPixelW;
@property (nonatomic) NSUInteger lastPixelH;
@property (nonatomic) int inspectorListenFd;
@property (nonatomic) int inspectorClientFd;
@property (nonatomic, strong) NSLock *inspectorLock;
@property (nonatomic) BOOL inspectorAccepting;
@end

@implementation LNDriver

- (void)setUp {
    self.continueAfterFailure = YES;
    self.executionTimeAllowance = 4 * 3600;
    self.app = [XCUIApplication new];
    self.hits = @[];
    self.frameId = 0;
    self.lastFrameHash = @"";
    self.inspectorListenFd = -1;
    self.inspectorClientFd = -1;
    self.inspectorLock = [NSLock new];
}

- (void)tearDown {
    [self closeInspector];
    [self.app terminate];
}

- (void)event:(void (^)(void))block { block(); }

// -- inspector socket -----------------------------------------------------------------------------------

- (void)closeInspector {
    [self.inspectorLock lock];
    if (self.inspectorClientFd >= 0) { close(self.inspectorClientFd); self.inspectorClientFd = -1; }
    if (self.inspectorListenFd >= 0) { close(self.inspectorListenFd); self.inspectorListenFd = -1; }
    self.inspectorAccepting = NO;
    [self.inspectorLock unlock];
}

- (NSInteger)startInspectorListener {
    [self closeInspector];
    int lfd = socket(AF_INET, SOCK_STREAM, 0);
    if (lfd < 0) return -1;
    int yes = 1;
    setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    setsockopt(lfd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_port = 0};
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(lfd, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(lfd, 1) != 0) {
        close(lfd);
        return -1;
    }
    socklen_t alen = sizeof(addr);
    if (getsockname(lfd, (struct sockaddr *)&addr, &alen) != 0) {
        close(lfd);
        return -1;
    }
    NSInteger port = (NSInteger)ntohs(addr.sin_port);
    [self.inspectorLock lock];
    self.inspectorListenFd = lfd;
    self.inspectorAccepting = YES;
    [self.inspectorLock unlock];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        struct pollfd pfd = {.fd = lfd, .events = POLLIN};
        int ready = poll(&pfd, 1, 15000);
        if (ready > 0 && (pfd.revents & POLLIN)) {
            int cfd = accept(lfd, NULL, NULL);
            if (cfd >= 0) {
                int sYes = 1;
                setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &sYes, sizeof(sYes));
                struct timeval tv = {.tv_sec = 3, .tv_usec = 0};
                setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
                [self.inspectorLock lock];
                if (self.inspectorListenFd == lfd) {
                    if (self.inspectorClientFd >= 0) close(self.inspectorClientFd);
                    self.inspectorClientFd = cfd;
                } else {
                    close(cfd);
                }
                [self.inspectorLock unlock];
            }
        }
        [self.inspectorLock lock];
        if (self.inspectorListenFd == lfd) self.inspectorAccepting = NO;
        [self.inspectorLock unlock];
    });
    return port;
}

- (NSDictionary *_Nullable)queryInspector:(NSTimeInterval)waitSeconds {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:waitSeconds];
    int cfd = -1;
    while (YES) {
        [self.inspectorLock lock];
        cfd = self.inspectorClientFd;
        BOOL accepting = self.inspectorAccepting;
        [self.inspectorLock unlock];
        if (cfd >= 0 || !accepting || deadline.timeIntervalSinceNow <= 0) break;
        usleep(50000);
    }
    if (cfd < 0) return nil;
    const char *req = "{\"op\":\"inspect\"}\n";
    ssize_t reqLen = (ssize_t)strlen(req);
    [self.inspectorLock lock];
    if (self.inspectorClientFd != cfd) { [self.inspectorLock unlock]; return nil; }
    ssize_t written = send(cfd, req, (size_t)reqLen, 0);
    if (written != reqLen) {
        close(cfd);
        self.inspectorClientFd = -1;
        [self.inspectorLock unlock];
        return nil;
    }
    NSMutableData *respData = [NSMutableData data];
    char buf[4096];
    BOOL gotNewline = NO;
    while (!gotNewline) {
        ssize_t n = recv(cfd, buf, sizeof(buf), 0);
        if (n <= 0) {
            close(cfd);
            self.inspectorClientFd = -1;
            [self.inspectorLock unlock];
            return nil;
        }
        for (ssize_t i = 0; i < n; i++) {
            if (buf[i] == '\n') {
                if (i > 0) [respData appendBytes:buf length:(NSUInteger)i];
                gotNewline = YES;
                break;
            }
        }
        if (!gotNewline) [respData appendBytes:buf length:(NSUInteger)n];
    }
    [self.inspectorLock unlock];
    NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:respData options:0 error:nil];
    return [dict isKindOfClass:NSDictionary.class] && [dict[@"ok"] boolValue] ? dict : nil;
}

// -- snapshot & geometry --------------------------------------------------------------------------------

- (BOOL)look {
    NSError *error = nil;
    LNNode root = [self.app snapshotWithError:&error];
    self.snapshots++;
    if (!root) { self.root = nil; self.hits = @[]; return NO; }
    self.root = root;
    self.hits = LNFlatten(root);
    return YES;
}

- (NSString *)captureHashOnly {
    NSString *hash = nil;
    CGSize vp = self.root ? self.root.frame.size : CGSizeZero;
    LNScreenshotBitmap(CGRectNull, vp, nil, NULL, NULL, NULL, &hash, NULL, NULL);
    return hash ?: @"";
}

- (CGRect)clipRectOf:(LNHit *)h {
    if (!self.root) return h.node.frame;
    CGRect r = CGRectIntersection(h.node.frame, self.root.frame);
    for (LNNode a in h.ancestors) {
        XCUIElementType t = a.elementType;
        if (t == XCUIElementTypeScrollView || t == XCUIElementTypeTable || t == XCUIElementTypeCollectionView || t == XCUIElementTypeWindow) {
            r = CGRectIntersection(r, a.frame);
        }
    }
    return r;
}

- (CGRect)visibleRectOf:(LNHit *)h {
    CGRect r = [self clipRectOf:h];
    if (!self.root) return r;
    for (LNHit *bar in self.hits) {
        XCUIElementType t = bar.node.elementType;
        if (t != XCUIElementTypeNavigationBar && t != XCUIElementTypeTabBar && t != XCUIElementTypeToolbar) continue;
        if (bar.node == h.node || LNIsIn(h, bar.node) || CGRectIsNull(r)) continue;
        CGRect b = bar.node.frame;
        if (b.size.height > self.root.frame.size.height * 0.25) continue;
        if (t != XCUIElementTypeTabBar && b.size.width < self.root.frame.size.width * 0.5) continue;
        if (CGRectGetMaxX(r) <= CGRectGetMinX(b) || CGRectGetMinX(r) >= CGRectGetMaxX(b)) continue;
        if (CGRectGetMidY(b) < CGRectGetMidY(self.root.frame)) {
            CGFloat top = MAX(CGRectGetMinY(r), CGRectGetMaxY(b));
            r = CGRectMake(r.origin.x, top, r.size.width, MAX(0, CGRectGetMaxY(r) - top));
        } else {
            CGFloat bottom = MIN(CGRectGetMaxY(r), CGRectGetMinY(b));
            r = CGRectMake(r.origin.x, r.origin.y, r.size.width, MAX(0, bottom - r.origin.y));
        }
    }
    return r;
}

- (BOOL)hitPointOf:(LNHit *)h point:(CGPoint *)point {
    CGRect r = [self visibleRectOf:h];
    if (CGRectIsNull(r) || CGRectIsEmpty(r) || r.size.width < 1 || r.size.height < 1) return NO;
    *point = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
    return YES;
}

- (LNHit *)coverOf:(LNHit *)h at:(CGPoint)point {
    for (LNHit *c in self.hits) {
        if (c.order <= h.order || LNIsIn(h, c.node)) continue;
        XCUIElementType t = c.node.elementType;
        if (!CGRectContainsPoint(c.node.frame, point)) continue;
        if (t == XCUIElementTypeAlert || t == XCUIElementTypeSheet || t == XCUIElementTypeKeyboard) return c;
        if (t == XCUIElementTypeWindow && LNShowsAt(c.node, point)) return c;
    }
    return nil;
}

- (XCUICoordinate *)coordinateAt:(CGPoint)point {
    CGPoint origin = self.root ? self.root.frame.origin : CGPointZero;
    return [[self.app coordinateWithNormalizedOffset:CGVectorMake(0, 0)]
            coordinateWithOffset:CGVectorMake(point.x - origin.x, point.y - origin.y)];
}

- (void)touch:(CGPoint)point {
    XCUICoordinate *c = [self coordinateAt:point];
#if TARGET_OS_MACCATALYST
    [self event:^{ [c click]; }];
#else
    [self event:^{ [c tap]; }];
#endif
}

- (void)scrollStep:(BOOL)down {
    if (!self.root) return;
    CGRect f = self.root.frame;
#if TARGET_OS_MACCATALYST
    [[self coordinateAt:CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f))] scrollByDeltaX:0 deltaY:down ? -200 : 200];
#else
    CGFloat x = CGRectGetMidX(f);
    XCUICoordinate *from = [self coordinateAt:CGPointMake(x, CGRectGetMinY(f) + f.size.height * (down ? 0.7 : 0.35))];
    XCUICoordinate *to = [self coordinateAt:CGPointMake(x, CGRectGetMinY(f) + f.size.height * (down ? 0.35 : 0.7))];
    [self event:^{ [from pressForDuration:0.05 thenDragToCoordinate:to]; }];
#endif
}

// -- scope & target resolution (strict count == 1, rowKey policy) ---------------------------------------

- (NSArray<LNHit *> *)hitsMatchingScope:(NSDictionary *)scope pool:(NSArray<LNHit *> *)pool
                              usesRowKey:(BOOL *)usesRowKey error:(NSString **)err {
    if (![scope isKindOfClass:NSDictionary.class]) return pool;
    NSString *kind = scope[@"kind"] ?: @"any";
    if ([kind isEqualToString:@"any"]) return pool;
    if ([kind isEqualToString:@"inStatusBar"]) {
        return [pool filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(LNHit *h, id b) {
            if (h.node.elementType == XCUIElementTypeStatusBar) return YES;
            for (LNNode a in h.ancestors) if (a.elementType == XCUIElementTypeStatusBar) return YES;
            return NO;
        }]];
    }
    if ([kind isEqualToString:@"inDock"]) {
        return [pool filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(LNHit *h, id b) {
            for (LNNode a in h.ancestors) {
                if (a.elementType == XCUIElementTypeTabBar || a.elementType == XCUIElementTypeToolbar) return YES;
            }
            return h.node.elementType == XCUIElementTypeTabBar || h.node.elementType == XCUIElementTypeToolbar;
        }]];
    }
    if ([kind isEqualToString:@"inKeyboard"]) {
        return [pool filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(LNHit *h, id b) {
            for (LNNode a in h.ancestors) if (a.elementType == XCUIElementTypeKeyboard) return YES;
            return h.node.elementType == XCUIElementTypeKeyboard;
        }]];
    }
    if ([kind isEqualToString:@"inAlert"]) {
        NSString *title = scope[@"title"] ?: @"";
        NSMutableArray<LNNode> *alerts = [NSMutableArray array];
        for (LNHit *h in self.hits) {
            if (h.node.elementType != XCUIElementTypeAlert) continue;
            if (title.length == 0 || [LNLabelOf(h.node) isEqualToString:title] || LNNodeContainsText(h.node, title)) {
                [alerts addObject:h.node];
            }
        }
        return [pool filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(LNHit *h, id b) {
            for (LNNode a in alerts) if (h.node == a || LNIsIn(h, a)) return YES;
            return NO;
        }]];
    }
    if ([kind isEqualToString:@"inSheet"]) {
        NSString *title = scope[@"title"] ?: @"";
        NSMutableArray<LNNode> *sheets = [NSMutableArray array];
        for (LNHit *h in self.hits) {
            if (h.node.elementType == XCUIElementTypeSheet) {
                if (title.length == 0 || [LNLabelOf(h.node) isEqualToString:title] || LNNodeContainsText(h.node, title)) {
                    [sheets addObject:h.node];
                }
            }
        }
        if (sheets.count > 0) {
            return [pool filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(LNHit *h, id b) {
                for (LNNode s in sheets) if (h.node == s || LNIsIn(h, s)) return YES;
                return NO;
            }]];
        }
        // Page sheets on iOS often appear as a NavigationBar inside a transition container without XCUIElementTypeSheet.
        LNHit *nav = nil;
        for (LNHit *h in self.hits.reverseObjectEnumerator) {
            if (h.node.elementType == XCUIElementTypeNavigationBar &&
                (title.length == 0 || [h.node.identifier isEqualToString:title] || [LNLabelOf(h.node) isEqualToString:title] || LNNodeContainsText(h.node, title))) {
                nav = h;
                break;
            }
        }
        if (!nav || !nav.ancestors.lastObject) return @[];
        LNNode sheetRoot = nav.ancestors.lastObject;
        return [pool filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(LNHit *h, id b) {
            return h.node == sheetRoot || LNIsIn(h, sheetRoot);
        }]];
    }
    if ([kind isEqualToString:@"inScreen"]) {
        NSString *title = scope[@"title"] ?: @"";
        if (title.length == 0) return pool;
        LNHit *nav = nil;
        for (LNHit *h in self.hits.reverseObjectEnumerator) {
            if (h.node.elementType == XCUIElementTypeNavigationBar &&
                ([h.node.identifier isEqualToString:title] || [LNLabelOf(h.node) isEqualToString:title] || LNNodeContainsText(h.node, title))) {
                nav = h;
                break;
            }
        }
        if (!nav) return @[];
        return [pool filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(LNHit *h, id b) {
            for (LNNode a in h.ancestors) {
                if (a.elementType == XCUIElementTypeAlert) return NO;
            }
            return YES;
        }]];
    }
    if ([kind isEqualToString:@"inRowContaining"]) {
        NSString *anchor = scope[@"anchor"] ?: @"";
        NSMutableArray<LNNode> *rows = [NSMutableArray array];
        for (LNHit *h in self.hits) {
            if (h.node.elementType == XCUIElementTypeCell && LNNodeContainsText(h.node, anchor)) {
                [rows addObject:h.node];
            }
        }
        return [pool filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(LNHit *h, id b) {
            for (LNNode r in rows) if (h.node == r || LNIsIn(h, r)) return YES;
            return NO;
        }]];
    }
    if ([kind isEqualToString:@"rowKey"]) {
        if (usesRowKey) *usesRowKey = YES;
        NSString *domain = scope[@"domain"] ?: @"";
        NSString *key = scope[@"key"] ?: @"";
        NSString *want = [NSString stringWithFormat:@"%@:%@", domain, key];
        // Enforce rowKey policy: ONLY valid when matched node is role=="row" with matching rowKey,
        // OR has an ancestor with role=="row" and matching rowKey.
        NSMutableArray<LNNode> *matchingRows = [NSMutableArray array];
        for (LNHit *h in self.hits) {
            if ([h.role isEqualToString:@"row"] && [h.rowKey isEqualToString:want]) {
                [matchingRows addObject:h.node];
            }
        }
        if (matchingRows.count == 0) {
            // Check whether a non-row static control erroneously carries this rowKey so we refuse explicitly.
            for (LNHit *h in self.hits) {
                if (![h.role isEqualToString:@"row"] && [h.rowKey isEqualToString:want]) {
                    if (err) *err = [NSString stringWithFormat:@"rowKey '%@' is invalid on non-row/static control (%@, label=\"%@\")", want, h.role, LNLabelOf(h.node)];
                    return nil;
                }
            }
            return @[];
        }
        return [pool filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(LNHit *h, id b) {
            for (LNNode r in matchingRows) if (h.node == r || LNIsIn(h, r)) return YES;
            return NO;
        }]];
    }
    if ([kind isEqualToString:@"inside"]) {
        NSArray<LNHit *> *mid = [self hitsMatchingScope:scope[@"outer"] pool:pool usesRowKey:usesRowKey error:err];
        if (!mid) return nil;
        return [self hitsMatchingScope:scope[@"inner"] pool:mid usesRowKey:usesRowKey error:err];
    }
    if ([kind isEqualToString:@"nth"]) {
        // Handled after role+label matching in resolveTarget:.
        return [self hitsMatchingScope:scope[@"scope"] pool:pool usesRowKey:usesRowKey error:err];
    }
    if (err) *err = [NSString stringWithFormat:@"unknown scope kind: %@", kind];
    return nil;
}

- (LNHit *)resolveTarget:(NSDictionary *)target count:(NSUInteger *)outCount error:(NSString **)err {
    NSString *role = [target[@"role"] isKindOfClass:NSString.class] ? target[@"role"] : @"other";
    NSString *label = [target[@"label"] isKindOfClass:NSString.class] ? target[@"label"] : @"";
    NSDictionary *scope = [target[@"scope"] isKindOfClass:NSDictionary.class] ? target[@"scope"] : @{@"kind": @"any"};
    BOOL usesRowKey = NO;
    NSArray<LNHit *> *scoped = [self hitsMatchingScope:scope pool:self.hits usesRowKey:&usesRowKey error:err];
    if (!scoped) { if (outCount) *outCount = 0; return nil; }
    // Handle `tab` fallback when no TabBar exists.
    BOOL hasTabBar = NO;
    if ([role isEqualToString:@"tab"]) {
        for (LNHit *h in self.hits) if (h.node.elementType == XCUIElementTypeTabBar) { hasTabBar = YES; break; }
    }
    NSMutableArray<LNHit *> *matches = [NSMutableArray array];
    for (LNHit *h in scoped) {
        if ([role isEqualToString:@"tab"] && hasTabBar && ![h.role isEqualToString:@"tab"]) continue;
        if (!LNRoleMatches(h, role)) continue;
        if (!LNLabelMatches(h, role, label)) continue;
        if (usesRowKey && ![h.role isEqualToString:@"row"]) {
            // Ensure an ancestor is genuinely a row (already guaranteed by hitsMatchingScope, double-checked here).
            BOOL hasRowAnc = NO;
            for (LNNode a in h.ancestors) if (a.elementType == XCUIElementTypeCell) { hasRowAnc = YES; break; }
            if (!hasRowAnc) {
                if (err) *err = [NSString stringWithFormat:@"rowKey scope refused on static control (%@, label=\"%@\")", h.role, label];
                if (outCount) *outCount = 0;
                return nil;
            }
        }
        [matches addObject:h];
    }
    // Special case for `navBack` with empty label: fallback to first button in NavigationBar.
    if (matches.count == 0 && [role isEqualToString:@"navBack"] && label.length == 0) {
        for (LNHit *h in self.hits) {
            if (h.node.elementType != XCUIElementTypeNavigationBar) continue;
            for (LNHit *c in scoped) {
                if (c.node.elementType == XCUIElementTypeButton && LNIsIn(c, h.node)) {
                    [matches addObject:c];
                    break;
                }
            }
            if (matches.count > 0) break;
        }
    }
    if ([scope[@"kind"] isEqualToString:@"nth"]) {
        NSUInteger idx = [scope[@"index"] unsignedIntegerValue];
        if (outCount) *outCount = (idx < matches.count) ? 1 : 0;
        if (idx >= matches.count) return nil;
        return matches[idx];
    }
    if (outCount) *outCount = matches.count;
    if (matches.count == 1) return matches[0];
    if (matches.count > 1 && err) {
        NSMutableArray<NSString *> *desc = [NSMutableArray array];
        for (NSUInteger i = 0; i < MIN(matches.count, (NSUInteger)5); i++) {
            LNHit *m = matches[i];
            [desc addObject:[NSString stringWithFormat:@"(%@,\"%@\"@%@)", m.role, LNLabelOf(m.node), NSStringFromCGRect(m.node.frame)]];
        }
        *err = [NSString stringWithFormat:@"ambiguous target (%@,\"%@\"): matched %lu elements (expected exactly 1): %@",
                role, label, (unsigned long)matches.count, [desc componentsJoinedByString:@", "]];
    }
    return nil;
}

- (NSString *)onScreenSummary {
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    for (LNHit *h in self.hits) {
        if (items.count >= 35) { [items addObject:@"…"]; break; }
        NSString *label = LNLabelOf(h.node);
        if (h.rowKey.length > 0) {
            [items addObject:[NSString stringWithFormat:@"rowKey:%@", h.rowKey]];
        } else if (label.length > 0 && (h.node.elementType == XCUIElementTypeButton || h.node.elementType == XCUIElementTypeNavigationBar ||
                                        h.node.elementType == XCUIElementTypeAlert || h.node.elementType == XCUIElementTypeSheet ||
                                        h.node.elementType == XCUIElementTypeSwitch || h.node.elementType == XCUIElementTypeTextField)) {
            NSString *shortLabel = label.length > 36 ? [[label substringToIndex:36] stringByAppendingString:@"…"] : label;
            [items addObject:[NSString stringWithFormat:@"%@:\"%@\"", h.role, shortLabel]];
        }
    }
    return items.count ? [items componentsJoinedByString:@", "] : @"nothing visible";
}

- (NSDictionary *)refuse:(NSString *)why {
    return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"%@ — on screen: %@", why, [self onScreenSummary]]};
}

// -- readiness ------------------------------------------------------------------------------------------

- (LNHit *)waitForTarget:(NSDictionary *)target timeout:(NSTimeInterval)timeout point:(CGPoint *)point why:(NSString **)why {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(0.1, timeout)];
    NSUInteger count = 0;
    NSString *err = nil;
    LNHit *h = nil;
    while (YES) {
        err = nil;
        count = 0;
        if ([self look]) {
            h = [self resolveTarget:target count:&count error:&err];
            if (err) { *why = err; return nil; }
            CGPoint p;
            if (h && [self hitPointOf:h point:&p]) break;
            if (h && deadline.timeIntervalSinceNow > 0) {
                [self scrollStep:(CGRectGetMidY(h.node.frame) > CGRectGetMidY(self.root.frame))];
            }
        }
        if (deadline.timeIntervalSinceNow <= 0) break;
        LNSleep(LNPollInterval);
    }
    if (!h) {
        // Attempt brief search scroll if not yet visible in tree.
        for (int i = 0; i < 6 && !h && deadline.timeIntervalSinceNow > 0; i++) {
            [self scrollStep:(i < 4)];
            LNSleep(LNPollInterval);
            if ([self look]) {
                err = nil;
                count = 0;
                h = [self resolveTarget:target count:&count error:&err];
                if (err) { *why = err; return nil; }
            }
        }
    }
    if (!h) {
        *why = [NSString stringWithFormat:@"target (%@,\"%@\") did not appear within %.1fs (count=%lu)",
                target[@"role"] ?: @"", target[@"label"] ?: @"", timeout, (unsigned long)count];
        return nil;
    }
    CGPoint p;
    if (![self hitPointOf:h point:&p]) {
        *why = [NSString stringWithFormat:@"target (%@,\"%@\") is off screen / zero-sized", target[@"role"] ?: @"", target[@"label"] ?: @""];
        return nil;
    }
    while (!h.node.isEnabled) {
        if (deadline.timeIntervalSinceNow <= 0) {
            *why = [NSString stringWithFormat:@"target (%@,\"%@\") stays disabled", target[@"role"] ?: @"", target[@"label"] ?: @""];
            return nil;
        }
        LNSleep(LNPollInterval);
        if (![self look]) { *why = @"app stopped responding"; return nil; }
        err = nil; count = 0;
        h = [self resolveTarget:target count:&count error:&err];
        if (err) { *why = err; return nil; }
        if (!h) { *why = @"target disappeared while disabled"; return nil; }
    }
    NSDate *stillBy = [NSDate dateWithTimeIntervalSinceNow:MIN(LNStillTimeout, MAX(0.5, timeout))];
    while (YES) {
        CGRect before = h.node.frame;
        LNSleep(0.05);
        if (![self look]) { *why = @"app stopped responding"; return nil; }
        err = nil; count = 0;
        h = [self resolveTarget:target count:&count error:&err];
        if (err) { *why = err; return nil; }
        if (!h) { *why = @"target disappeared before action"; return nil; }
        if (![self hitPointOf:h point:&p]) { *why = @"target moved off screen"; return nil; }
        LNHit *cover = [self coverOf:h at:p];
        if (CGRectEqualToRect(before, h.node.frame) && !cover) break;
        if (stillBy.timeIntervalSinceNow <= 0) {
            *why = cover ? [NSString stringWithFormat:@"target occluded by %@ (\"%@\")", cover.role, LNLabelOf(cover.node)]
                         : @"target still moving";
            return nil;
        }
    }
    *point = p;
    return h;
}

- (BOOL)replaceTextForTarget:(NSDictionary *)target at:(CGPoint)point with:(NSString *)text why:(NSString **)why {
#if TARGET_OS_MACCATALYST
    [self touch:point];
    [self event:^{ [self.app typeKey:@"a" modifierFlags:XCUIKeyModifierCommand]; }];
    if (text.length) [self event:^{ [self.app typeText:text]; }];
    else [self event:^{ [self.app typeKey:XCUIKeyboardKeyDelete modifierFlags:XCUIKeyModifierNone]; }];
#else
    [self touch:point];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:LNFocusTimeout];
    NSDate *again = [NSDate dateWithTimeIntervalSinceNow:LNRefocusInterval];
    LNHit *field = nil;
    for (;;) {
        if ([self look]) {
            NSString *err = nil; NSUInteger count = 0;
            LNHit *h = [self resolveTarget:target count:&count error:&err];
            if (h && LNHasKeyboardFocus(h.node)) { field = h; break; }
            if (h && NSDate.date.timeIntervalSince1970 > again.timeIntervalSince1970) {
                CGPoint p;
                if ([self hitPointOf:h point:&p] && ![self coverOf:h at:p]) [self touch:p];
                again = [NSDate dateWithTimeIntervalSinceNow:LNRefocusInterval];
            }
        }
        if (NSDate.date.timeIntervalSince1970 > deadline.timeIntervalSince1970) break;
        LNSleep(LNPollInterval);
    }
    if (!field) {
        *why = [NSString stringWithFormat:@"field did not receive keyboard focus within %.0fs", LNFocusTimeout];
        return NO;
    }
    NSString *current = LNValueStringOf(field.node);
    NSString *ph = LNPlaceholderOf(field.node);
    if (current.length && ![current isEqualToString:ph]) {
        NSMutableString *del = [NSMutableString string];
        for (NSUInteger i = 0; i < current.length; i++) [del appendString:XCUIKeyboardKeyDelete];
        [self event:^{ [self.app typeText:del]; }];
    }
    if (text.length) [self event:^{ [self.app typeText:text]; }];
    if ([self look]) {
        LNHit *done = nil;
        for (LNHit *h in self.hits) {
            if ([h.node.identifier isEqualToString:@"keyboardDone"]) { done = h; break; }
        }
        CGPoint p;
        if (done && [self hitPointOf:done point:&p]) { [self touch:p]; return YES; }
        LNHit *kb = nil;
        for (LNHit *h in self.hits) if (h.node.elementType == XCUIElementTypeKeyboard) { kb = h; break; }
        if (kb) {
            for (LNHit *h in self.hits) {
                if (h.node.elementType == XCUIElementTypeButton && LNIsIn(h, kb.node)) {
                    NSString *lbl = LNLabelOf(h.node);
                    if ([lbl isEqualToString:@"return"] || [lbl isEqualToString:@"Return"] || [lbl isEqualToString:@"Done"]) {
                        if ([self hitPointOf:h point:&p]) { [self touch:p]; break; }
                    }
                }
            }
        }
    }
#endif
    return YES;
}

- (NSDictionary *)buildSnapshotResponse:(BOOL)includeHidden {
    if (![self look]) return @{@"ok": @NO, @"error": @"snapshot failed: app not running"};
    self.frameId++;
    NSDictionary *insp = [self queryInspector:0.5];
    CGRect vpRect = self.root ? self.root.frame : CGRectZero;
    CGRect safeRect = vpRect;
    NSArray<NSDictionary *> *inspViews = @[];
    if (insp) {
        CGRect sRect = CGRectZero;
        if (LNParseRectDict(insp[@"safeArea"], &sRect)) safeRect = sRect;
        if ([insp[@"views"] isKindOfClass:NSArray.class]) inspViews = insp[@"views"];
    }
    NSMutableArray<NSDictionary *> *nodes = [NSMutableArray array];
    for (LNHit *h in self.hits) {
        CGRect clip = [self clipRectOf:h];
        CGPoint p;
        BOOL hasPt = [self hitPointOf:h point:&p];
        BOOL obscured = hasPt && ([self coverOf:h at:p] != nil);
        NSString *lbl = LNLabelOf(h.node);
        CGRect hf = h.node.frame;
        NSMutableArray<NSString *> *extraActions = [NSMutableArray array];
        for (NSDictionary *v in inspViews) {
            if ([v[@"hidden"] boolValue] || [v[@"behindModal"] boolValue]) continue;
            CGRect vf = CGRectZero;
            BOOL sameFrame = LNParseRectDict(v[@"frame"], &vf)
                && fabs(hf.origin.x - vf.origin.x) < 2.0 && fabs(hf.origin.y - vf.origin.y) < 2.0
                && fabs(hf.size.width - vf.size.width) < 2.0 && fabs(hf.size.height - vf.size.height) < 2.0;
            NSString *vrk = [v[@"rowKey"] isKindOfClass:NSString.class] ? v[@"rowKey"] : @"";
            BOOL sameRowKey = h.rowKey.length > 0 && [vrk isEqualToString:h.rowKey];
            if (!obscured && sameFrame && [v[@"occluded"] boolValue]) obscured = YES;
            if ((sameRowKey || (sameFrame && [h.role isEqualToString:@"row"])) && [v[@"actions"] isKindOfClass:NSArray.class]) {
                for (NSString *a in v[@"actions"]) if (![extraActions containsObject:a]) [extraActions addObject:a];
            }
        }
        NSMutableArray<NSString *> *actions = [NSMutableArray array];
        if ([h.role isEqualToString:@"button"] || [h.role isEqualToString:@"disclosure"] || [h.role isEqualToString:@"navBack"] || [h.role isEqualToString:@"link"]) {
            [actions addObject:@"tap"];
            [actions addObject:@"press"];
        } else if ([h.role isEqualToString:@"field"] || [h.role isEqualToString:@"secureField"] || [h.role isEqualToString:@"textArea"]) {
            [actions addObject:@"tap"]; [actions addObject:@"focus"]; [actions addObject:@"type"];
        } else if ([h.role isEqualToString:@"toggle"]) {
            [actions addObject:@"tap"]; [actions addObject:@"toggle"];
        } else if ([h.role isEqualToString:@"picker"]) {
            [actions addObject:@"tap"]; [actions addObject:@"select"];
        } else if ([h.role isEqualToString:@"tab"]) {
            [actions addObject:@"tap"]; [actions addObject:@"select"];
        } else if ([h.role isEqualToString:@"stepper"]) {
            [actions addObject:@"tap"]; [actions addObject:@"press"]; [actions addObject:@"select"];
        } else if ([h.role isEqualToString:@"row"]) {
            [actions addObject:@"tap"]; [actions addObject:@"press"];
        } else if ([h.role isEqualToString:@"sheet"]) {
            [actions addObject:@"dismiss"];
        }
        for (NSString *a in extraActions) if (![actions containsObject:a]) [actions addObject:a];
        NSString *val = LNValueStringOf(h.node);
        NSString *ph = LNPlaceholderOf(h.node);
        NSDictionary *state = @{
            @"enabled": LNBool(h.node.isEnabled),
            @"selected": LNBool(LNIsSelected(h.node)),
            @"expanded": LNBool([val isEqualToString:@"expanded"]),
            @"focused": LNBool(LNHasKeyboardFocus(h.node)),
            @"hidden": @NO,
            @"obscured": LNBool(obscured)
        };
        [nodes addObject:@{
            @"handle": h.handle,
            @"parent": h.parentHandle ?: [NSNull null],
            @"role": h.role,
            @"label": lbl,
            @"value": val,
            @"placeholder": ph.length > 0 ? ph : [NSNull null],
            @"state": state,
            @"frame": LNRectDict(h.node.frame),
            @"clipFrame": LNRectDict(clip),
            @"z": @((NSInteger)h.order),
            @"container": [NSNull null],
            @"rowKey": h.rowKey.length > 0 ? h.rowKey : [NSNull null],
            @"actions": actions
        }];
    }
    if (includeHidden && insp) {
        NSUInteger extraIdx = 0;
        for (NSDictionary *v in (insp[@"views"] ?: @[])) {
            if (![v[@"hidden"] boolValue]) continue;
            CGRect f = CGRectZero, cf = CGRectZero;
            LNParseRectDict(v[@"frame"], &f);
            LNParseRectDict(v[@"clipFrame"], &cf);
            NSString *rk = [v[@"rowKey"] isKindOfClass:NSString.class] ? v[@"rowKey"] : @"";
            [nodes addObject:@{
                @"handle": [NSString stringWithFormat:@"h%lu", (unsigned long)extraIdx++],
                @"parent": [NSNull null],
                @"role": @"other",
                @"label": [v[@"label"] isKindOfClass:NSString.class] ? v[@"label"] : @"",
                @"value": [v[@"value"] isKindOfClass:NSString.class] ? v[@"value"] : @"",
                @"placeholder": [NSNull null],
                @"state": @{@"enabled": LNBool([v[@"enabled"] boolValue]), @"selected": @NO, @"expanded": @NO,
                            @"focused": @NO, @"hidden": @YES, @"obscured": @NO},
                @"frame": LNRectDict(f),
                @"clipFrame": LNRectDict(cf),
                @"z": @0,
                @"container": [NSNull null],
                @"rowKey": rk.length > 0 ? rk : [NSNull null],
                @"actions": [v[@"actions"] isKindOfClass:NSArray.class] ? v[@"actions"] : @[]
            }];
        }
    }
    NSString *hash = [self captureHashOnly];
    self.lastFrameHash = hash;
    return @{
        @"ok": @YES,
        @"frameId": @(self.frameId),
        @"viewport": LNRectDict(vpRect),
        @"safeArea": LNRectDict(safeRect),
        @"nodes": nodes,
        @"frameHash": hash
    };
}

- (NSDictionary *)tapMenuOptionWithLabel:(NSString *)option timeout:(NSTimeInterval)timeout error:(NSString **)err {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (YES) {
        if ([self look]) {
            NSMutableArray<LNHit *> *uncovered = [NSMutableArray array];
            NSMutableArray<LNHit *> *all = [NSMutableArray array];
            for (LNHit *h in self.hits) {
                if (h.node.elementType != XCUIElementTypeButton) continue;
                if (![LNLabelOf(h.node) isEqualToString:option]) continue;
                [all addObject:h];
                CGPoint p;
                if ([self hitPointOf:h point:&p] && ![self coverOf:h at:p]) [uncovered addObject:h];
            }
            NSArray<LNHit *> *pick = uncovered.count > 0 ? uncovered : all;
            if (pick.count == 1) {
                CGPoint p;
                if ([self hitPointOf:pick[0] point:&p]) {
                    [self touch:p];
                    return @{@"x": @(LNFinite(p.x)), @"y": @(LNFinite(p.y))};
                }
            } else if (pick.count > 1) {
                if (err) *err = [NSString stringWithFormat:@"ambiguous menu option \"%@\" (%lu matches)", option, (unsigned long)pick.count];
                return nil;
            }
        }
        if (deadline.timeIntervalSinceNow <= 0) break;
        LNSleep(LNPollInterval);
    }
    if (err) *err = [NSString stringWithFormat:@"menu option \"%@\" did not appear", option];
    return nil;
}

- (NSDictionary *)answer:(NSDictionary *)command ended:(BOOL *)ended {
    NSString *op = [command[@"op"] isKindOfClass:NSString.class] ? command[@"op"] : @"";
    if ([op isEqualToString:@"end"]) {
        *ended = YES;
        [self closeInspector];
        return @{@"ok": @YES};
    }
    if ([op isEqualToString:@"log"]) {
        NSLog(@"journey: %@", command[@"message"] ?: @"");
        return @{@"ok": @YES};
    }
    if ([op isEqualToString:@"fail"]) {
        XCTAttachment *screen = [XCTAttachment attachmentWithScreenshot:XCUIScreen.mainScreen.screenshot];
        screen.name = @"journey failure";
        screen.lifetime = XCTAttachmentLifetimeKeepAlways;
        [self addAttachment:screen];
        XCTFail(@"%@", command[@"message"] ?: @"journey failed");
        return @{@"ok": @YES};
    }
    if ([op isEqualToString:@"launch"]) {
        [self.app terminate];
        [self closeInspector];
        self.app = [XCUIApplication new];
        NSMutableDictionary<NSString *, NSString *> *launchEnv = [NSMutableDictionary dictionary];
        if ([command[@"env"] isKindOfClass:NSDictionary.class]) {
            [launchEnv addEntriesFromDictionary:command[@"env"]];
        }
        NSDictionary<NSString *, NSString *> *runnerEnv = NSProcessInfo.processInfo.environment;
        NSString *covFile = runnerEnv[@"TEST_RUNNER_LEAN_COV_FILE"] ?: runnerEnv[@"LEAN_COV_FILE"];
        if (covFile.length > 0 && !launchEnv[@"LEAN_COV_FILE"]) launchEnv[@"LEAN_COV_FILE"] = covFile;
        NSString *covSites = runnerEnv[@"TEST_RUNNER_LEAN_COV_SITES"] ?: runnerEnv[@"LEAN_COV_SITES"];
        if (covSites.length > 0 && !launchEnv[@"LEAN_COV_SITES"]) launchEnv[@"LEAN_COV_SITES"] = covSites;
        NSInteger inspPort = [self startInspectorListener];
        if (inspPort > 0) launchEnv[@"LEANNATIVE_INSPECTOR_PORT"] = [NSString stringWithFormat:@"%ld", (long)inspPort];
        self.app.launchEnvironment = launchEnv;
        [self.app launch];
        self.frameId = 0;
        self.lastPixels = nil;
        self.lastFrameHash = @"";
        return @{@"ok": @YES};
    }
    if ([op isEqualToString:@"configure"]) {
        return @{@"ok": @YES, @"note": @"host-handled"};
    }
    if ([op isEqualToString:@"lifecycle"]) {
        NSString *action = [command[@"action"] isKindOfClass:NSString.class] ? command[@"action"] : @"";
        if ([action isEqualToString:@"background"]) {
#if !TARGET_OS_MACCATALYST
            [XCUIDevice.sharedDevice pressButton:XCUIDeviceButtonHome];
            return @{@"ok": @YES};
#else
            return @{@"ok": @NO, @"error": @"background unsupported on Mac Catalyst"};
#endif
        }
        if ([action isEqualToString:@"foreground"]) {
            [self.app activate];
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
            while (self.app.state != XCUIApplicationStateRunningForeground && deadline.timeIntervalSinceNow > 0) {
                LNSleep(LNPollInterval);
            }
            LNSleep(0.4);
            return @{@"ok": @YES};
        }
        if ([action isEqualToString:@"terminate"]) {
            [self.app terminate];
            [self closeInspector];
            return @{@"ok": @YES};
        }
        return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"lifecycle action unsupported on iOS Simulator XCTest: %@", action]};
    }
    if ([op isEqualToString:@"snapshot"]) {
        BOOL includeHidden = [command[@"includeHidden"] boolValue];
        return [self buildSnapshotResponse:includeHidden];
    }
    if ([op isEqualToString:@"waitIdle"]) {
        double timeoutMs = [command[@"timeoutMs"] respondsToSelector:@selector(doubleValue)] ? [command[@"timeoutMs"] doubleValue] : 5000.0;
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(0.1, timeoutMs / 1000.0)];
        NSString *prevHash = nil;
        while (YES) {
            if ([self look]) {
                NSString *curHash = [self captureHashOnly];
                if (prevHash && curHash.length > 0 && [prevHash isEqualToString:curHash]) {
                    self.frameId++;
                    self.lastFrameHash = curHash;
                    return @{@"ok": @YES, @"frameId": @(self.frameId), @"frameHash": curHash};
                }
                prevHash = curHash;
            }
            if (deadline.timeIntervalSinceNow <= 0) break;
            LNSleep(0.1);
        }
        return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"waitIdle timed out after %.0fms", timeoutMs]};
    }
    if ([op isEqualToString:@"pixels"]) {
        CGRect region = CGRectNull;
        if ([command[@"region"] isKindOfClass:NSDictionary.class]) {
            if (!LNParseRectDict(command[@"region"], &region)) return @{@"ok": @NO, @"error": @"pixels: invalid region"};
        }
        NSString *saveTo = [command[@"saveTo"] isKindOfClass:NSString.class] ? command[@"saveTo"] : nil;
        CGSize vp = self.root ? self.root.frame.size : UIScreen.mainScreen.bounds.size;
        NSData *buf = nil; NSUInteger w = 0, h = 0; NSString *hash = nil; BOOL blank = YES; NSError *err = nil;
        NSDictionary *info = LNScreenshotBitmap(region, vp, saveTo, &buf, &w, &h, &hash, &blank, &err);
        if (!info) return @{@"ok": @NO, @"error": err.localizedDescription ?: @"pixels failed"};
        double changedPct = LNChangedPct(self.lastPixels, self.lastPixelW, self.lastPixelH, buf, w, h);
        NSString *prevHash = [command[@"prevHash"] isKindOfClass:NSString.class] ? command[@"prevHash"] : nil;
        if (prevHash.length > 0 && [prevHash isEqualToString:hash]) changedPct = 0.0;
        self.lastPixels = buf; self.lastPixelW = w; self.lastPixelH = h;
        self.frameId++;
        self.lastFrameHash = hash;
        NSMutableDictionary *resp = [info mutableCopy];
        resp[@"ok"] = @YES;
        resp[@"frameId"] = @(self.frameId);
        resp[@"changedPct"] = @(LNFinite(changedPct));
        return resp;
    }
    if ([op isEqualToString:@"auditVisual"]) {
        NSDictionary *rules = [command[@"rules"] isKindOfClass:NSDictionary.class] ? command[@"rules"] : @{};
        double safeTop = [rules[@"safeTop"] respondsToSelector:@selector(doubleValue)] ? [rules[@"safeTop"] doubleValue] : 0.0;
        double safeBottom = [rules[@"safeBottom"] respondsToSelector:@selector(doubleValue)] ? [rules[@"safeBottom"] doubleValue] : 0.0;
        NSInteger minContrastX10 = [rules[@"minContrastX10"] respondsToSelector:@selector(integerValue)] ? [rules[@"minContrastX10"] integerValue] : 25;
        BOOL checkOcc = rules[@"checkOcclusion"] ? [rules[@"checkOcclusion"] boolValue] : YES;
        BOOL checkClip = rules[@"checkClipping"] ? [rules[@"checkClipping"] boolValue] : YES;
        BOOL checkTrunc = rules[@"checkTruncation"] ? [rules[@"checkTruncation"] boolValue] : YES;
        BOOL checkBlank = rules[@"checkBlank"] ? [rules[@"checkBlank"] boolValue] : YES;
        BOOL checkContrast = rules[@"checkContrast"] ? [rules[@"checkContrast"] boolValue] : YES;
        NSMutableArray<NSDictionary *> *issues = [NSMutableArray array];
        [self look];
        CGRect vpRect = self.root ? self.root.frame : UIScreen.mainScreen.bounds;
        if (checkBlank) {
            BOOL blank = NO;
            LNScreenshotBitmap(CGRectNull, vpRect.size, nil, NULL, NULL, NULL, NULL, &blank, NULL);
            if (blank) {
                [issues addObject:@{@"kind": @"blankFrame", @"label": @"screen",
                                    @"detail": @"all sampled screenshot pixels are uniform",
                                    @"rect": LNRectDict(vpRect)}];
            }
        }
        NSDictionary *insp = [self queryInspector:1.5];
        if (insp) {
            for (NSDictionary *v in (insp[@"views"] ?: @[])) {
                if ([v[@"hidden"] boolValue] || [v[@"behindModal"] boolValue]) continue;
                CGRect f = CGRectZero;
                LNParseRectDict(v[@"frame"], &f);
                NSString *label = [v[@"label"] isKindOfClass:NSString.class] ? v[@"label"] : @"";
                NSString *cls = [v[@"className"] isKindOfClass:NSString.class] ? v[@"className"] : @"";
                NSString *parentCls = [v[@"parentClass"] isKindOfClass:NSString.class] ? v[@"parentClass"] : @"";
                NSString *disp = label.length > 0 ? label : cls;
                double alpha = [v[@"effectiveAlpha"] doubleValue];
                if (([cls hasPrefix:@"_UINavigationBar"] || [cls containsString:@"NavigationBar"] ||
                     [cls containsString:@"LargeTitle"] || [cls containsString:@"TitleView"]) && alpha <= 0.05) continue;
                BOOL reportZero = v[@"zeroAlphaReported"]
                    ? [v[@"zeroAlphaReported"] boolValue]
                    : (alpha <= 0.05 && f.size.width > 1.0 && f.size.height > 1.0);
                if (reportZero) {
                    NSString *detail = parentCls.length > 0
                        ? [NSString stringWithFormat:@"%@ (in %@) has effectiveAlpha=%.2f", cls, parentCls, alpha]
                        : [NSString stringWithFormat:@"%@ has effectiveAlpha=%.2f", cls, alpha];
                    [issues addObject:@{@"kind": @"hiddenOrZeroAlpha", @"label": disp,
                                        @"detail": detail,
                                        @"rect": LNRectDict(f)}];
                }
                if (checkOcc && [v[@"occluded"] boolValue]) {
                    [issues addObject:@{@"kind": @"occluded", @"label": disp,
                                        @"detail": [NSString stringWithFormat:@"occluded by %@", v[@"occludedBy"] ?: @"overlay"],
                                        @"rect": LNRectDict(f)}];
                }
                if (checkClip && [v[@"clipped"] boolValue]) {
                    [issues addObject:@{@"kind": @"clipped", @"label": disp,
                                        @"detail": [NSString stringWithFormat:@"%@ clipped outside ancestor or horizontal bounds", cls],
                                        @"rect": LNRectDict(f)}];
                } else if (checkClip && ![v[@"offScreen"] boolValue] && f.size.height > 1.0) {
                    if (safeTop > 0 && CGRectGetMinY(f) < safeTop - 1.0) {
                        [issues addObject:@{@"kind": @"clipped", @"label": disp,
                                            @"detail": [NSString stringWithFormat:@"top %.1f violates safeTop %.1f", CGRectGetMinY(f), safeTop],
                                            @"rect": LNRectDict(f)}];
                    } else if (safeBottom > 0 && CGRectGetMaxY(f) > safeBottom + 1.0) {
                        [issues addObject:@{@"kind": @"clipped", @"label": disp,
                                            @"detail": [NSString stringWithFormat:@"bottom %.1f violates safeBottom %.1f", CGRectGetMaxY(f), safeBottom],
                                            @"rect": LNRectDict(f)}];
                    }
                }
                if (checkTrunc && [v[@"truncated"] boolValue]) {
                    [issues addObject:@{@"kind": @"truncated", @"label": disp,
                                        @"detail": [NSString stringWithFormat:@"%@ text exceeds bounds", cls],
                                        @"rect": LNRectDict(f)}];
                }
                if (checkContrast && [v[@"contrastKnown"] boolValue] && ![v[@"isPlaceholder"] boolValue] && [v[@"enabled"] boolValue]) {
                    NSInteger cx10 = [v[@"contrastX10"] integerValue];
                    if (cx10 < minContrastX10) {
                        unsigned int fg = [v[@"fgArgb"] unsignedIntValue];
                        unsigned int bg = [v[@"bgArgb"] unsignedIntValue];
                        [issues addObject:@{@"kind": @"lowContrast", @"label": disp,
                                            @"detail": [NSString stringWithFormat:@"contrast %.1f:1 < %.1f:1 (fg #%08X bg #%08X)",
                                                        cx10 / 10.0, minContrastX10 / 10.0, fg, bg],
                                            @"rect": LNRectDict(f)}];
                    }
                }
            }
        } else {
            // Fallback when running against a Release binary without LNDebugInspector.
            for (LNHit *h in self.hits) {
                if (!checkOcc) break;
                CGPoint p;
                if (![self hitPointOf:h point:&p]) continue;
                LNHit *cov = [self coverOf:h at:p];
                if (cov && (h.node.elementType == XCUIElementTypeButton || h.node.elementType == XCUIElementTypeSwitch)) {
                    [issues addObject:@{@"kind": @"occluded", @"label": LNLabelOf(h.node),
                                        @"detail": [NSString stringWithFormat:@"occluded by %@ (inspector unavailable)", cov.role],
                                        @"rect": LNRectDict(h.node.frame)}];
                }
            }
        }
        self.frameId++;
        return @{@"ok": @YES, @"frameId": @(self.frameId), @"issues": issues};
    }
    if ([op isEqualToString:@"act"]) {
        if ([command[@"frameId"] isKindOfClass:NSNumber.class]) {
            NSUInteger reqFrame = [command[@"frameId"] unsignedIntegerValue];
            if (reqFrame != self.frameId) {
                return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"stale frameId %lu (current %lu)", (unsigned long)reqFrame, (unsigned long)self.frameId]};
            }
        }
        NSDictionary *action = [command[@"action"] isKindOfClass:NSDictionary.class] ? command[@"action"] : nil;
        if (!action) return @{@"ok": @NO, @"error": @"act: missing action"};
        NSString *kind = [action[@"kind"] isKindOfClass:NSString.class] ? action[@"kind"] : @"";
        double timeoutMs = [command[@"timeoutMs"] respondsToSelector:@selector(doubleValue)] ? [command[@"timeoutMs"] doubleValue] : (LNDefaultActTimeout * 1000.0);
        NSTimeInterval timeout = MAX(0.1, timeoutMs / 1000.0);
        if ([kind isEqualToString:@"key"]) {
            NSString *key = nil, *why = nil;
            XCUIKeyModifierFlags flags = 0;
            if (!LNKeyOf(action[@"key"], action[@"modifiers"], &key, &flags, &why)) return @{@"ok": @NO, @"error": why};
            NSString *beforeHash = [self captureHashOnly];
            [self event:^{ [self.app typeKey:key modifierFlags:flags]; }];
            LNSleep(0.05);
            [self look];
            NSString *afterHash = [self captureHashOnly];
            self.frameId++;
            self.lastFrameHash = afterHash;
            return @{@"ok": @YES, @"frameId": @(self.frameId), @"hitPoint": @{@"x": @0, @"y": @0},
                     @"beforeHash": beforeHash, @"afterHash": afterHash};
        }
        NSDictionary *target = [command[@"target"] isKindOfClass:NSDictionary.class] ? command[@"target"] : nil;
        if (!target) return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"act(%@): missing target", kind]};
        CGPoint p = CGPointZero;
        NSString *why = nil;
        LNHit *h = [self waitForTarget:target timeout:timeout point:&p why:&why];
        if (!h) return [self refuse:why];
        NSString *beforeHash = [self captureHashOnly];
        NSDictionary *hitPt = @{@"x": @(LNFinite(p.x)), @"y": @(LNFinite(p.y))};
        if ([kind isEqualToString:@"tap"]) {
            NSInteger times = [action[@"times"] respondsToSelector:@selector(integerValue)] ? MAX(1, [action[@"times"] integerValue]) : 1;
            [self touch:p];
            for (NSInteger i = 1; i < times; i++) {
                if ([self look]) {
                    NSString *err = nil; NSUInteger count = 0;
                    LNHit *again = [self resolveTarget:target count:&count error:&err];
                    CGPoint q;
                    if (again && [self hitPointOf:again point:&q]) p = q;
                }
                [self touch:p];
            }
        } else if ([kind isEqualToString:@"press"]) {
            NSTimeInterval secs = [action[@"seconds"] respondsToSelector:@selector(doubleValue)] ? [action[@"seconds"] doubleValue] : 1.0;
            if ([action[@"offset"] isKindOfClass:NSDictionary.class]) {
                NSDictionary *off = action[@"offset"];
                CGPoint q = CGPointMake(CGRectGetMinX(h.node.frame) + [off[@"x"] doubleValue],
                                        CGRectGetMinY(h.node.frame) + [off[@"y"] doubleValue]);
                if (!CGRectContainsPoint([self visibleRectOf:h], q)) {
                    return [self refuse:@"press offset is outside visible target rect"];
                }
                p = q;
                hitPt = @{@"x": @(LNFinite(p.x)), @"y": @(LNFinite(p.y))};
            }
            XCUICoordinate *c = [self coordinateAt:p];
#if TARGET_OS_MACCATALYST
            [self event:^{ [c clickForDuration:secs thenDragToCoordinate:c]; }];
#else
            [self event:^{ [c pressForDuration:secs]; }];
#endif
        } else if ([kind isEqualToString:@"drag"]) {
            CGVector by = CGVectorMake([action[@"dx"] doubleValue], [action[@"dy"] doubleValue]);
            XCUICoordinate *from = [self coordinateAt:p];
            XCUICoordinate *to = [from coordinateWithOffset:by];
#if TARGET_OS_MACCATALYST
            [self event:^{ [from clickForDuration:0.05 thenDragToCoordinate:to withVelocity:XCUIGestureVelocitySlow thenHoldForDuration:0.2]; }];
#else
            [self event:^{ [from pressForDuration:0.05 thenDragToCoordinate:to withVelocity:XCUIGestureVelocitySlow thenHoldForDuration:0.2]; }];
#endif
        } else if ([kind isEqualToString:@"type"]) {
            NSString *text = [action[@"text"] isKindOfClass:NSString.class] ? action[@"text"] : @"";
            if (![self replaceTextForTarget:target at:p with:text why:&why]) return [self refuse:why];
        } else if ([kind isEqualToString:@"toggle"]) {
            BOOL wantOn = [action[@"on"] boolValue];
            NSString *val = LNValueStringOf(h.node);
            BOOL curOn = [val isEqualToString:@"1"] || [val.lowercaseString isEqualToString:@"on"] || [val.lowercaseString isEqualToString:@"true"];
            if (curOn != wantOn) [self touch:p];
        } else if ([kind isEqualToString:@"choose"]) {
            NSString *option = [action[@"option"] isKindOfClass:NSString.class] ? action[@"option"] : @"";
            [self touch:p];
            NSString *optErr = nil;
            NSDictionary *optPt = [self tapMenuOptionWithLabel:option timeout:3.0 error:&optErr];
            if (!optPt) return [self refuse:optErr];
        } else if ([kind isEqualToString:@"scroll"]) {
            // Already scrolled into view by waitForTarget.
        } else if ([kind isEqualToString:@"swipeLeading"] || [kind isEqualToString:@"swipeTrailing"]) {
            CGRect f = [self visibleRectOf:h];
            BOOL leading = [kind isEqualToString:@"swipeLeading"];
            CGPoint fromPt = CGPointMake(leading ? (CGRectGetMinX(f) + 12.0) : (CGRectGetMaxX(f) - 12.0), CGRectGetMidY(f));
            CGFloat dx = leading ? (f.size.width * 0.78) : -(f.size.width * 0.78);
            XCUICoordinate *from = [self coordinateAt:fromPt];
            XCUICoordinate *to = [from coordinateWithOffset:CGVectorMake(dx, 0)];
            [self event:^{ [from pressForDuration:0.05 thenDragToCoordinate:to]; }];
        } else if ([kind isEqualToString:@"contextMenu"]) {
            NSString *item = [action[@"item"] isKindOfClass:NSString.class] ? action[@"item"] : @"";
            XCUICoordinate *c = [self coordinateAt:p];
#if TARGET_OS_MACCATALYST
            [self event:^{ [c rightClick]; }];
#else
            [self event:^{ [c pressForDuration:0.8]; }];
#endif
            NSString *optErr = nil;
            NSDictionary *optPt = [self tapMenuOptionWithLabel:item timeout:3.0 error:&optErr];
            if (!optPt) return [self refuse:optErr];
        } else {
            return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"unknown act kind: %@", kind]};
        }
        LNSleep(0.05);
        [self look];
        NSString *afterHash = [self captureHashOnly];
        self.frameId++;
        self.lastFrameHash = afterHash;
        return @{@"ok": @YES, @"frameId": @(self.frameId), @"hitPoint": hitPt,
                 @"beforeHash": beforeHash, @"afterHash": afterHash};
    }
    return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"unknown op: %@", op]};
}

- (void)testDrive {
    NSString *port = NSProcessInfo.processInfo.environment[@"LEANNATIVE_DRIVER_PORT"];
    if (!port.length) {
        XCTSkip(@"no journey host (LEANNATIVE_DRIVER_PORT): journeys run through framework/native/ci/ui-tests");
    }
    NSInteger portNum = port.integerValue;
    if (portNum <= 0 || portNum > 65535) {
        XCTFail(@"invalid journey host port: %@", port);
        return;
    }
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd >= 0) {
        int yes = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
    }
    struct sockaddr_in host = {.sin_family = AF_INET, .sin_port = htons((uint16_t)portNum)};
    host.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (fd < 0 || connect(fd, (struct sockaddr *)&host, sizeof host) != 0) {
        XCTFail(@"cannot reach journey host on 127.0.0.1:%@ (errno %d)", port, errno);
        if (fd >= 0) close(fd);
        return;
    }
    FILE *in = fdopen(dup(fd), "r");
    if (!in) {
        XCTFail(@"cannot open journey host stream on 127.0.0.1:%@ (errno %d)", port, errno);
        close(fd);
        return;
    }
    char *line = NULL;
    size_t capacity = 0;
    BOOL ended = NO;
    while (!ended && getline(&line, &capacity, in) > 0) {
        NSData *data = [NSData dataWithBytes:line length:strlen(line)];
        NSDictionary *command = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSDictionary *answer;
        NSUInteger before = self.snapshots;
        @try {
            answer = [command isKindOfClass:NSDictionary.class] ? [self answer:command ended:&ended]
                                                                 : @{@"ok": @NO, @"error": @"not a JSON object"};
        } @catch (NSException *exception) {
            answer = @{@"ok": @NO, @"error": [NSString stringWithFormat:@"%@: %@", exception.name, exception.reason]};
        }
        NSMutableDictionary *full = [answer mutableCopy];
        full[@"snapshots"] = @(self.snapshots - before);
        NSMutableData *out = [[NSJSONSerialization dataWithJSONObject:full options:0 error:nil] mutableCopy];
        [out appendBytes:"\n" length:1];
        for (NSUInteger sent = 0; sent < out.length;) {
            ssize_t n = send(fd, (const char *)out.bytes + sent, out.length - sent, 0);
            if (n <= 0) { ended = YES; break; }
            sent += (NSUInteger)n;
        }
    }
    free(line);
    fclose(in);
    close(fd);
    [self closeInspector];
    XCTAssertTrue(ended, @"the journey host closed the connection without `end`");
}

@end
