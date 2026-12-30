// LNDriver: the UI journeys' driver. A journey is a Lean program on the host (LeanNative.Journey); this test
// carries out its steps in the app and answers each. It is the same for every app: framework/native/ci/ui-tests
// runs it alone (`-only-testing:<target>/LNDriver/testDrive`) when the app has a journey (UI_JOURNEY).
//
// The host listens on 127.0.0.1 (the simulator shares the Mac's network) and passes its port as
// LEANNATIVE_DRIVER_PORT (TEST_RUNNER_LEANNATIVE_DRIVER_PORT for xcodebuild). The driver connects, then reads one
// JSON command per line and writes one JSON answer per line, `{"ok":true,…}` or `{"ok":false,"error":…}`,
// until `end` or the host closes. Without the port the test is skipped, so an app's own Objective-C tests run
// as before.
//
// One snapshot per look. Every XCUIElementQuery makes the app walk its whole accessibility tree, fetching each
// element's attributes, on its main thread; a step that asks `exists`, `hittable`, `isEnabled` and then taps
// pays that four to six times, and a journey's time is mostly those walks. This driver instead takes one
// snapshot of the whole app (`-snapshotWithError:`, the same walk, once) and finds the element in it: its
// identifier, label, frame, type, whether it is enabled, and what is over it. A tap is then a touch at the
// middle of the element's visible part (`XCUICoordinate`), with no element to resolve again. What stays
// XCTest's: the touch itself, typing, and its wait for the app to go idle before each event.
//
// Commands (`find` is an element, below; `timeout` in seconds):
//   launch {env}           the app, launched again with this environment (any running one is terminated)
//   terminate
//   exists {find, timeout} {"exists": bool}: whether it appears within the timeout (0: now)
//   gone {find, timeout}   {"gone": bool}: whether it is absent, or disappears within the timeout
//   tap {find, times?}     the checks first (appears, scrolled into view, enabled, nothing over it, still), then a
//                          tap (a click on the Mac); `times` more than 1: then that many taps in all, without
//                          checking again
//   press {find, seconds, at?}  the same checks, then the element held down for `seconds` (a stepper's autorepeat);
//                          `at` {x, y}: at that point from the element's top left corner, not its middle (a word of a
//                          text, held to select it), refused if it is not on the screen
//   drag {find, dx, dy}    the same checks, then a press at its middle dragged by (dx, dy) points, slowly, and held a
//                          moment at the end before it lifts: a list scrolled by a set distance, a sheet pulled down
//   key {key, modifiers}   a key pressed on the hardware keyboard with its modifiers (any of "cmd", "shift", "alt",
//                          "ctrl"): one character, or return, escape, tab, space, delete, up, down, left, right
//   type {find, text}      the same checks, then a tap, until the field has the keyboard's focus (tapped again
//                          every few seconds; refused after LNFocusTimeout), then its text replaced and the
//                          keyboard closed
//   text {find, timeout}   {"text": …}: its label or value, without zero-width spaces; an error if it never appears
//   state {find}           {"exists", "enabled", "hittable"}, now
//   scroll {find}          {"hittable": bool}: scrolled until it can be tapped
//   describe {find}        {"exists", "type", "label", "value", "frame", "enabled", "focused", "children": […]}: for
//                          working out a step, and for where an element is (`frame`) and whether it has the keyboard
//   shot {name, directory?} a screenshot attached to the test as `name`, and written to <directory>/<name>.png
//   home, activate         (iOS) the Home button; the app brought back
//   log {message}          into the test's log
//   fail {message}         an XCTest failure with the host's message (the journey failed there), and a
//                          screenshot attached ("journey-failure")
//   end
//
// An element (`find`): {"id": identifier} (any type), {"tab": title} (a tab bar button; with no tab bar, a
// button or row with that label), {"alert": button label}, {"button": label}, {"nav": title} (a navigation bar),
// {"back": true} (the navigation bar's first button, else a button BackButton or Back) or {"text": regular
// expression} (an element whose label, without zero-width spaces, matches). With "in": identifier, an "id" or
// "button" is looked for only inside that element.
//
// A refusal names what is on screen (the identifiers and labels the snapshot holds), so a journey's author sees
// what the step could have named.
#import <XCTest/XCTest.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#import "LNTest.h"

typedef id<XCUIElementSnapshot> LNNode;

// XCTest's waits for the app to go idle before and after each event stay: skipping them (XCUIApplication's
// private `_performWithInteractionOptions:block:`, tried 2026-11-01 with either bit) had touches land during a
// screen's transition, which UIKit drops, and Winnow's journeys lost taps on Receive and the member picker.

static NSTimeInterval const LNPollInterval = 0.15;
static NSTimeInterval const LNStillTimeout = 5;
/// How long a field may take to have the keyboard's focus after its tap, tapped again every LNRefocusInterval
static NSTimeInterval const LNFocusTimeout = 15;
static NSTimeInterval const LNRefocusInterval = 3;

static NSString *LNStripped(NSString *text) { return [text stringByReplacingOccurrencesOfString:@"​" withString:@""]; }
/// A JSON boolean: `@(a && b)` and `@(c ? x : y)` box C's int (`1`), which a JSON reader takes for a number.
static NSNumber *LNBool(BOOL b) { return b ? @YES : @NO; }

/// An element of one snapshot: the node, those above it (outermost first) and its place in the walk.
@interface LNHit : NSObject
@property (nonatomic, strong) LNNode node;
@property (nonatomic, strong) NSArray<LNNode> *ancestors;
@property (nonatomic) NSUInteger order;
@end
@implementation LNHit
@end

/// The whole snapshot as a list, in walk order (a parent before its children).
static NSArray<LNHit *> *LNFlatten(LNNode root) {
    NSMutableArray<LNHit *> *hits = [NSMutableArray array];
    NSMutableArray<LNNode> *ancestors = [NSMutableArray array];
    void (^__block walk)(LNNode) = nil;
    void (^w)(LNNode) = ^(LNNode n) {
        LNHit *h = [LNHit new];
        h.node = n;
        h.ancestors = [ancestors copy];
        h.order = hits.count;
        [hits addObject:h];
        [ancestors addObject:n];
        for (LNNode c in n.children) walk(c);
        [ancestors removeLastObject];
    };
    walk = w;
    w(root);
    return hits;
}

static NSString *LNLabelOf(LNNode n) { return LNStripped(n.label ?: @""); }
static BOOL LNIsTextInputType(XCUIElementType t) {
    return t == XCUIElementTypeTextField || t == XCUIElementTypeSecureTextField || t == XCUIElementTypeTextView;
}
static NSString *LNValueStringOf(LNNode n) {
    return [n.value isKindOfClass:NSString.class] ? LNStripped(n.value) : @"";
}
static NSString *LNTextOf(LNNode n) {
    XCUIElementType t = n.elementType;
    if (LNIsTextInputType(t)) {
        NSString *val = LNValueStringOf(n);
        if (val.length) return val;
        return [n.placeholderValue isKindOfClass:NSString.class] ? LNStripped(n.placeholderValue) : @"";
    }
    if (t == XCUIElementTypeButton || t == XCUIElementTypeStaticText) {
        NSString *val = LNValueStringOf(n);
        if (val.length) return val;
    }
    NSString *label = LNLabelOf(n);
    if (label.length) return label;
    return LNValueStringOf(n);
}
static BOOL LNIsIn(LNHit *h, LNNode container) { return [h.ancestors containsObject:container]; }

@interface LNDriver : XCTestCase
@property (nonatomic, strong) XCUIApplication *app;
/// The snapshot the current command is working from, and the elements of it.
@property (nonatomic, strong) LNNode root;
@property (nonatomic, strong) NSArray<LNHit *> *hits;
@property (nonatomic) NSUInteger snapshots;
- (BOOL)hitPointOf:(LNHit *)h point:(CGPoint *)point;
- (LNHit *)coverOf:(LNHit *)h at:(CGPoint)point;
@end

@implementation LNDriver

- (void)setUp {
    // a failed journey step is the host's to report (`fail`); the next journey still runs
    self.continueAfterFailure = YES;
    self.executionTimeAllowance = 4 * 3600;
    self.app = [XCUIApplication new];
}

/// One synthesized event (a touch, a drag, typing), with XCTest's idle waits around it.
- (void)event:(void (^)(void))block { block(); }

- (void)tearDown {
    [self.app terminate];
}

// -- looking ---------------------------------------------------------------------------------------------

/// One snapshot of the whole app; NO when there is none (the app not running).
- (BOOL)look {
    NSError *error = nil;
    LNNode root = [self.app snapshotWithError:&error];
    self.snapshots++;
    if (!root) { self.root = nil; self.hits = @[]; return NO; }
    self.root = root;
    self.hits = LNFlatten(root);
    return YES;
}

- (LNHit *)first:(BOOL (^)(LNHit *h))match {
    for (LNHit *h in self.hits) if (match(h)) return h;
    return nil;
}

- (LNHit *)firstIn:(LNNode)container matching:(BOOL (^)(LNHit *h))match {
    for (LNHit *h in self.hits) if (h.node != container && LNIsIn(h, container) && match(h)) return h;
    return nil;
}

- (LNHit *)byIdentifier:(NSString *)identifier {
    return [self first:^BOOL(LNHit *h) { return [h.node.identifier isEqualToString:identifier]; }];
}

/// The element `find` names in the current snapshot (inside `container` when non-nil), and a name for it in
/// errors; nil when it is not there. `*known` is NO for a find this driver does not understand.
- (LNHit *)findIn:(LNNode)container spec:(NSDictionary *)find name:(NSString **)name known:(BOOL *)known {
    *known = YES;
    LNHit *(^pick)(BOOL (^)(LNHit *)) = ^LNHit *(BOOL (^match)(LNHit *)) {
        return container ? [self firstIn:container matching:match] : [self first:match];
    };
    if ([find[@"id"] isKindOfClass:NSString.class]) {
        *name = find[@"id"];
        return pick(^BOOL(LNHit *h) { return [h.node.identifier isEqualToString:find[@"id"]]; });
    }
    if (!container && [find[@"tab"] isKindOfClass:NSString.class]) {
        NSString *title = find[@"tab"];
        *name = [NSString stringWithFormat:@"the %@ tab", title];
        BOOL (^titled)(LNHit *) = ^BOOL(LNHit *h) {
            return (h.node.elementType == XCUIElementTypeButton || h.node.elementType == XCUIElementTypeCell) && [LNLabelOf(h.node) isEqualToString:title];
        };
        // the tab bar's button (a screen may also have a button with the tab's title); only an app with no tab
        // bar at all (a sidebar, a custom bar) gets the one anywhere
        LNHit *bar = [self first:^BOOL(LNHit *h) { return h.node.elementType == XCUIElementTypeTabBar; }];
        if (bar) return [self firstIn:bar.node matching:titled];
        return [self first:titled];
    }
    if (!container && [find[@"alert"] isKindOfClass:NSString.class]) {
        *name = [NSString stringWithFormat:@"the alert's %@", find[@"alert"]];
        LNHit *alert = [self first:^BOOL(LNHit *h) { return h.node.elementType == XCUIElementTypeAlert; }];
        if (!alert) return nil;
        return [self firstIn:alert.node matching:^BOOL(LNHit *h) {
            return h.node.elementType == XCUIElementTypeButton && [LNLabelOf(h.node) isEqualToString:find[@"alert"]]; }];
    }
    if ([find[@"button"] isKindOfClass:NSString.class]) {
        NSString *target = find[@"button"];
        *name = [NSString stringWithFormat:@"the button %@", target];
        // when a picker's UIMenu is open over the screen, prefer the uncovered button in front
        LNHit *uncovered = pick(^BOOL(LNHit *h) {
            if (h.node.elementType != XCUIElementTypeButton || ![LNLabelOf(h.node) isEqualToString:target]) return NO;
            CGPoint p;
            return [self hitPointOf:h point:&p] && ![self coverOf:h at:p];
        });
        if (uncovered) return uncovered;
        return pick(^BOOL(LNHit *h) {
            return h.node.elementType == XCUIElementTypeButton && [LNLabelOf(h.node) isEqualToString:target]; });
    }
    if ([find[@"field"] isKindOfClass:NSString.class]) {
        NSString *target = find[@"field"];
        *name = [NSString stringWithFormat:@"the %@ field", target];
        LNHit *byLabel = pick(^BOOL(LNHit *h) {
            return LNIsTextInputType(h.node.elementType) && [LNLabelOf(h.node) isEqualToString:target]; });
        if (byLabel) return byLabel;
        LNHit *byPlaceholder = pick(^BOOL(LNHit *h) {
            NSString *ph = [h.node.placeholderValue isKindOfClass:NSString.class] ? LNStripped(h.node.placeholderValue) : @"";
            return LNIsTextInputType(h.node.elementType) && [ph isEqualToString:target];
        });
        if (byPlaceholder) return byPlaceholder;
        return pick(^BOOL(LNHit *h) {
            return LNIsTextInputType(h.node.elementType) && [h.node.identifier isEqualToString:target]; });
    }
    if ([find[@"toggle"] isKindOfClass:NSString.class]) {
        NSString *target = find[@"toggle"];
        *name = [NSString stringWithFormat:@"the %@ toggle", target];
        LNHit *byLabel = pick(^BOOL(LNHit *h) {
            return h.node.elementType == XCUIElementTypeSwitch && [LNLabelOf(h.node) isEqualToString:target]; });
        if (byLabel) return byLabel;
        return pick(^BOOL(LNHit *h) {
            return h.node.elementType == XCUIElementTypeSwitch && [h.node.identifier isEqualToString:target]; });
    }
    if ([find[@"picker"] isKindOfClass:NSString.class]) {
        NSString *target = find[@"picker"];
        *name = [NSString stringWithFormat:@"the %@ picker", target];
        LNHit *byLabel = pick(^BOOL(LNHit *h) {
            return h.node.elementType == XCUIElementTypeButton && [LNLabelOf(h.node) isEqualToString:target]; });
        if (byLabel) return byLabel;
        return pick(^BOOL(LNHit *h) {
            return h.node.elementType == XCUIElementTypeButton && [h.node.identifier isEqualToString:target]; });
    }
    if ([find[@"labeled"] isKindOfClass:NSString.class]) {
        NSString *target = find[@"labeled"];
        *name = target;
        LNHit *byPair = pick(^BOOL(LNHit *h) {
            return h.node.elementType == XCUIElementTypeStaticText && [h.node.value isKindOfClass:NSString.class] &&
                   [LNLabelOf(h.node) isEqualToString:target];
        });
        if (byPair) return byPair;
        LNHit *byLabel = pick(^BOOL(LNHit *h) {
            return h.node.elementType == XCUIElementTypeStaticText && [LNLabelOf(h.node) isEqualToString:target];
        });
        if (byLabel) return byLabel;
        return pick(^BOOL(LNHit *h) { return [h.node.identifier isEqualToString:target]; });
    }
    if (!container && [find[@"nav"] isKindOfClass:NSString.class]) {
        NSString *title = find[@"nav"];
        *name = [NSString stringWithFormat:@"the %@ navigation bar", title];
        return [self first:^BOOL(LNHit *h) {
            return h.node.elementType == XCUIElementTypeNavigationBar &&
                   ([h.node.identifier isEqualToString:title] || [LNLabelOf(h.node) isEqualToString:title]); }];
    }
    if (!container && [find[@"back"] isEqual:@YES]) {
        // the navigation bar's first button; where a layout floats back outside any bar (iOS 27's iPhone Duo,
        // its tabs in a sidebar), the system's back button wherever it is
        *name = @"the back button";
        LNHit *bar = [self first:^BOOL(LNHit *h) { return h.node.elementType == XCUIElementTypeNavigationBar; }];
        LNHit *inBar = bar ? [self firstIn:bar.node matching:^BOOL(LNHit *h) { return h.node.elementType == XCUIElementTypeButton; }] : nil;
        if (inBar) return inBar;
        return [self first:^BOOL(LNHit *h) {
            return h.node.elementType == XCUIElementTypeButton &&
                   ([h.node.identifier isEqualToString:@"BackButton"] || [LNLabelOf(h.node) isEqualToString:@"Back"]); }];
    }
    if ([find[@"text"] isKindOfClass:NSString.class]) {
        *name = [NSString stringWithFormat:@"a text matching %@", find[@"text"]];
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:find[@"text"] options:0 error:nil];
        if (!re) { *known = NO; return nil; }
        return pick(^BOOL(LNHit *h) {
            NSString *label = LNLabelOf(h.node);
            if (label.length && [re firstMatchInString:label options:0 range:NSMakeRange(0, label.length)] != nil) return YES;
            NSString *val = LNValueStringOf(h.node);
            return val.length && [re firstMatchInString:val options:0 range:NSMakeRange(0, val.length)] != nil;
        });
    }
    *name = [NSString stringWithFormat:@"%@", find];
    *known = NO;
    return nil;
}

- (LNHit *)find:(NSDictionary *)find name:(NSString **)name known:(BOOL *)known {
    *known = YES;
    if ([find[@"in"] isKindOfClass:NSString.class]) {
        NSString *parentId = find[@"in"];
        NSMutableDictionary *inner = [find mutableCopy];
        [inner removeObjectForKey:@"in"];
        NSString *innerName = nil;
        LNHit *parent = [self byIdentifier:parentId];
        if (!parent) {
            // validate `inner` even when `parent` has not appeared yet
            [self findIn:self.root spec:inner name:&innerName known:known];
            *name = [NSString stringWithFormat:@"%@ in %@", innerName ?: inner.description, parentId];
            return nil;
        }
        LNHit *hit = [self findIn:parent.node spec:inner name:&innerName known:known];
        *name = [NSString stringWithFormat:@"%@ in %@", innerName ?: inner.description, parentId];
        return hit;
    }
    return [self findIn:nil spec:find name:name known:known];
}

// -- geometry ---------------------------------------------------------------------------------------------

/// The part of the element on screen: its frame cut to the app's and to every scroll view, table and collection
/// view around it (a scroll view's frame can be its content's, far taller than the screen), and then to what the
/// bars leave: content scrolls under the translucent navigation bar, tab bar and toolbars (the scroll view's
/// adjusted content inset), and a touch there reaches the bar, not the content. A bar around the element itself
/// (its own toolbar button) does not cut it.
- (CGRect)visibleRectOf:(LNHit *)h {
    CGRect r = CGRectIntersection(h.node.frame, self.root.frame);
    for (LNNode a in h.ancestors) {
        XCUIElementType t = a.elementType;
        if (t == XCUIElementTypeScrollView || t == XCUIElementTypeTable || t == XCUIElementTypeCollectionView || t == XCUIElementTypeWindow)
            r = CGRectIntersection(r, a.frame);
    }
    for (LNHit *bar in self.hits) {
        XCUIElementType t = bar.node.elementType;
        if (t != XCUIElementTypeNavigationBar && t != XCUIElementTypeTabBar && t != XCUIElementTypeToolbar) continue;
        if (bar.node == h.node || LNIsIn(h, bar.node) || CGRectIsNull(r)) continue;
        CGRect b = bar.node.frame;
        // a bar along the top or the bottom: short, and wide unless it is the tab bar (iOS 26's floats as a
        // capsule narrower than the screen); a sidebar or a toolbar laid over the content is not one
        if (b.size.height > self.root.frame.size.height * 0.25) continue;
        if (t != XCUIElementTypeTabBar && b.size.width < self.root.frame.size.width * 0.5) continue;
        // beside the bar (the floating tab bar's capsule leaves the screen's edges free) it cuts nothing
        if (CGRectGetMaxX(r) <= CGRectGetMinX(b) || CGRectGetMinX(r) >= CGRectGetMaxX(b)) continue;
        // the bar takes its side of the screen, to the screen's edge: content scrolled past a top bar is under
        // the status bar, where a touch scrolls to the top and reaches no control (a stepper pressed there, at
        // y = 20, did nothing), and content past a bottom bar is under the home indicator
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

/// Where a finger lands: the middle of the visible part; CGPointZero with NO when nothing of it is on screen.
- (BOOL)hitPointOf:(LNHit *)h point:(CGPoint *)point {
    CGRect r = [self visibleRectOf:h];
    if (CGRectIsNull(r) || CGRectIsEmpty(r) || r.size.width < 1 || r.size.height < 1) return NO;
    *point = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
    return YES;
}

/// Whether the node shows something at the point: a control, a text, an image or a list there (a window that
/// holds nothing, iOS's text-effects window for one, covers nothing).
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

/// What is over the point: an alert, a sheet, the keyboard, or a later window showing something there, drawn
/// after the element (later in the walk) and not around it. Approximates XCTest's hit-test from the snapshot alone.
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
    CGPoint origin = self.root.frame.origin;
    return [[self.app coordinateWithNormalizedOffset:CGVectorMake(0, 0)] coordinateWithOffset:CGVectorMake(point.x - origin.x, point.y - origin.y)];
}

- (void)touch:(CGPoint)point {
    XCUICoordinate *c = [self coordinateAt:point];
#if TARGET_OS_MACCATALYST
    [self event:^{ [c click]; }];
#else
    [self event:^{ [c tap]; }];
#endif
}

/// One scroll of the content, down (towards the end) or up: a drag in the middle of the screen (the bottom edge
/// belongs to the home indicator); the scroll wheel on the Mac.
- (void)scrollStep:(BOOL)down {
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

// -- what is on screen, for a refusal ------------------------------------------------------------------------

- (NSString *)onScreen {
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    for (LNHit *h in self.hits) {
        if (items.count >= 40) { [items addObject:@"…"]; break; }
        NSString *ident = h.node.identifier;
        if (ident.length) { [items addObject:ident]; continue; }
        XCUIElementType t = h.node.elementType;
        if (t == XCUIElementTypeButton || t == XCUIElementTypeNavigationBar || t == XCUIElementTypeAlert || t == XCUIElementTypeSheet) {
            NSString *label = LNLabelOf(h.node);
            if (label.length) [items addObject:[NSString stringWithFormat:@"\"%@\"", [label length] > 40 ? [[label substringToIndex:40] stringByAppendingString:@"…"] : label]];
        }
    }
    return items.count ? [items componentsJoinedByString:@", "] : @"nothing identified";
}

- (NSDictionary *)refuse:(NSString *)why {
    return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"%@ — on screen: %@", why, [self onScreen]]};
}

// -- readiness ---------------------------------------------------------------------------------------------

/// The longest the `scroll` command scrolls for: its 24 steps at 5 s a step.
static const NSTimeInterval LNScrollTimeout = 120;

static void LNSleep(NSTimeInterval s) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }

/// Snapshots until `find` names an element or the deadline passes; the hit, in the current snapshot.
- (LNHit *)appear:(NSDictionary *)find name:(NSString **)name known:(BOOL *)known until:(NSDate *)deadline {
    while (YES) {
        if ([self look]) {
            LNHit *h = [self find:find name:name known:known];
            if (h || !*known) return h;
        }
        if (deadline.timeIntervalSinceNow <= 0) return nil;
        LNSleep(LNPollInterval);
    }
}

/// Scrolls until the element has a part on screen (or exists, for one a list makes as it scrolls in); the hit
/// in the current snapshot, or nil. An element in view already is returned at once.
- (LNHit *)intoView:(NSDictionary *)find name:(NSString **)name until:(NSDate *)deadline {
    BOOL known = YES;
    int searched = 0;
    BOOL turned = NO;
    int stalls = 0;
    int turns = 0;
    CGFloat last = NAN;
    for (int step = 0; step < 24; step++) {
        if (![self look]) return nil;
        LNHit *h = [self find:find name:name known:&known];
        if (!known) return nil;
        CGPoint p;
        if (h && [self hitPointOf:h point:&p]) return h;
        if (deadline.timeIntervalSinceNow <= 0) return nil;
        BOOL down;
        if (h) {
            // towards it: down while its middle is below the middle of what shows it, and the other way once
            // two consecutive steps leave it where it was (a single dropped drag during a transition retries the
            // same direction; two stalls mean the content's end or something over it)
            CGRect around = self.root.frame;
            for (LNNode a in h.ancestors) {
                XCUIElementType t = a.elementType;
                if (t == XCUIElementTypeScrollView || t == XCUIElementTypeTable || t == XCUIElementTypeCollectionView)
                    around = CGRectIntersection(a.frame, self.root.frame);
            }
            CGFloat y = CGRectGetMidY(h.node.frame);
            if (!isnan(last)) {
                if (fabs(y - last) < 1.0) {
                    if (++stalls >= 2) {
                        if (++turns >= 2) return nil;
                        turned = !turned;
                        stalls = 0;
                    }
                } else {
                    stalls = 0;
                    turns = 0;
                }
            }
            last = y;
            down = (y > CGRectGetMidY(around)) != turned;
        } else {
            // not there: a list makes its rows as they come into view; 8 steps down, then up past the start
            down = searched++ < 8;
        }
        [self scrollStep:down];
    }
    return nil;
}

/// The element: appeared, in view, enabled, nothing over it, and still (its frame the same on two looks: no
/// sheet or screen is carrying it). The hit and its touch point, or nil with why not.
- (LNHit *)ready:(NSDictionary *)find name:(NSString **)name point:(CGPoint *)point why:(NSString **)why {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:LNAppearTimeout];
    BOOL known = YES;
    LNHit *h = [self appear:find name:name known:&known until:[NSDate dateWithTimeIntervalSinceNow:MIN(2, LNAppearTimeout)]];
    if (!known) { *why = [NSString stringWithFormat:@"%@: no such element", *name]; return nil; }
    CGPoint p;
    if (!h || ![self hitPointOf:h point:&p]) {
        // not there after a moment, or out of view: looked for by scrolling, then waited for the rest of the time
        h = [self intoView:find name:name until:deadline];
        if (!h) h = [self appear:find name:name known:&known until:deadline];
        if (!h) { *why = [NSString stringWithFormat:@"%@ does not appear within %.0f s, nor by scrolling", *name, LNAppearTimeout]; return nil; }
        if (![self hitPointOf:h point:&p]) { *why = [NSString stringWithFormat:@"%@ cannot be scrolled into view", *name]; return nil; }
    }
    // enabled: a control the view gives no action to stays disabled
    NSDate *enabledBy = [NSDate dateWithTimeIntervalSinceNow:LNEnabledTimeout];
    while (!h.node.isEnabled) {
        if (enabledBy.timeIntervalSinceNow <= 0) { *why = [NSString stringWithFormat:@"%@ stays disabled for %.0f s", *name, LNEnabledTimeout]; return nil; }
        LNSleep(LNPollInterval);
        if (![self look] || !(h = [self find:find name:name known:&known])) { *why = [NSString stringWithFormat:@"%@ went away while disabled", *name]; return nil; }
    }
    // still, and uncovered: the same frame on the next look (a presentation or push in flight moves it), and
    // nothing drawn over its middle
    NSDate *stillBy = [NSDate dateWithTimeIntervalSinceNow:LNStillTimeout];
    while (YES) {
        CGRect before = h.node.frame;
        LNSleep(0.05);
        if (![self look] || !(h = [self find:find name:name known:&known])) { *why = [NSString stringWithFormat:@"%@ went away", *name]; return nil; }
        if (![self hitPointOf:h point:&p]) { *why = [NSString stringWithFormat:@"%@ moved off screen", *name]; return nil; }
        LNHit *cover = [self coverOf:h at:p];
        if (CGRectEqualToRect(before, h.node.frame) && !cover) break;
        if (stillBy.timeIntervalSinceNow <= 0) {
            *why = cover ? [NSString stringWithFormat:@"%@ is under %@ (type %ld%@) after %.0f s", *name,
                            cover.node.elementType == XCUIElementTypeKeyboard ? @"the keyboard" : LNLabelOf(cover.node).length ? LNLabelOf(cover.node) : @"another view",
                            (long)cover.node.elementType, cover.node.identifier.length ? [@", " stringByAppendingString:cover.node.identifier] : @"", LNStillTimeout]
                         : [NSString stringWithFormat:@"%@ is still moving after %.0f s", *name, LNStillTimeout];
            return nil;
        }
    }
    *point = p;
    return h;
}

// -- the commands -----------------------------------------------------------------------------------------

/// Whether the field has the keyboard's focus, from XCTest's snapshot (its `hasKeyboardFocus`, not in the public
/// protocol): YES where a snapshot does not say, as before this was checked.
static BOOL LNHasKeyboardFocus(LNNode n) {
    id node = n;
    if (![node respondsToSelector:NSSelectorFromString(@"hasKeyboardFocus")]) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ NSLog(@"journey type: this XCTest's snapshots do not say which element has the keyboard's focus: typing without waiting for it"); });
        return YES;
    }
    return [[node valueForKey:@"hasKeyboardFocus"] boolValue];
}

/// The key `name` with `modifiers`, as XCTest presses it: one character, or a key's name as `decor.key` writes it
/// (return, escape, tab, space, delete, up, down, left, right); the modifiers "cmd", "shift", "alt" and "ctrl". NO,
/// with `*why`, for anything else.
static BOOL LNKeyOf(id name, id modifiers, NSString **key, XCUIKeyModifierFlags *flags, NSString **why) {
    if (![name isKindOfClass:NSString.class] || ![name length]) { *why = @"key: no key"; return NO; }
    if (modifiers && ![modifiers isKindOfClass:NSArray.class]) { *why = @"key: modifiers are a list"; return NO; }
    NSDictionary<NSString *, NSString *> *named = @{@"return": XCUIKeyboardKeyReturn, @"escape": XCUIKeyboardKeyEscape,
        @"tab": XCUIKeyboardKeyTab, @"space": XCUIKeyboardKeySpace, @"delete": XCUIKeyboardKeyDelete,
        @"up": XCUIKeyboardKeyUpArrow, @"down": XCUIKeyboardKeyDownArrow, @"left": XCUIKeyboardKeyLeftArrow,
        @"right": XCUIKeyboardKeyRightArrow};
    NSString *k = named[name];
#if !TARGET_OS_MACCATALYST
    // a simulator takes XCUIKeyboardKeyReturn ("\r") as no key at all (seen on iOS 27.2: no key command, no field's
    // return); "\n" is its Return key
    if ([name isEqual:@"return"]) k = @"\n";
#endif
    if (!k && [name rangeOfComposedCharacterSequenceAtIndex:0].length == [name length]) k = name;
    if (!k) { *why = [NSString stringWithFormat:@"key: %@ is not a key (one character, or return, escape, tab, space, delete, up, down, left, right)", name]; return NO; }
    XCUIKeyModifierFlags f = XCUIKeyModifierNone;
    for (id m in (NSArray *)modifiers ?: @[]) {
        if ([m isEqual:@"cmd"]) f |= XCUIKeyModifierCommand;
        else if ([m isEqual:@"shift"]) f |= XCUIKeyModifierShift;
        else if ([m isEqual:@"alt"]) f |= XCUIKeyModifierOption;
        else if ([m isEqual:@"ctrl"]) f |= XCUIKeyModifierControl;
        else { *why = [NSString stringWithFormat:@"key: %@ is not a modifier (cmd, shift, alt, ctrl)", m]; return NO; }
    }
    *key = k;
    *flags = f;
    return YES;
}

/// The field `find` names after a tap at `point`, once it has the keyboard's focus; nil, with `*why`, when it has
/// not within LNFocusTimeout. A tap can be lost: on a hosted runner, one on a field just as the keyboard closed
/// from the field before left the second without focus, and XCTest's typing then waited 100 s and failed.
- (LNHit *)focus:(NSDictionary *)find name:(NSString **)name at:(CGPoint)point why:(NSString **)why {
    [self touch:point];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:LNFocusTimeout];
    NSDate *again = [NSDate dateWithTimeIntervalSinceNow:LNRefocusInterval];
    NSUInteger taps = 1;
    for (;;) {
        BOOL known;
        LNHit *h = [self look] ? [self find:find name:name known:&known] : nil;
        if (h && LNHasKeyboardFocus(h.node)) return h;
        if (NSDate.date.timeIntervalSince1970 > deadline.timeIntervalSince1970) break;
        CGPoint p;
        if (h && NSDate.date.timeIntervalSince1970 > again.timeIntervalSince1970 && [self hitPointOf:h point:&p] && ![self coverOf:h at:p]) {
            NSLog(@"journey type: %@ has no keyboard focus %.0f s after its tap: tapped again", *name, LNRefocusInterval);
            [self touch:p];
            taps++;
            again = [NSDate dateWithTimeIntervalSinceNow:LNRefocusInterval];
        }
        LNSleep(LNPollInterval);
    }
    *why = [NSString stringWithFormat:@"%@ does not take the keyboard's focus within %.0f s (%lu taps)", *name, LNFocusTimeout, (unsigned long)taps];
    return nil;
}

/// The field's text replaced by `text` and the keyboard closed; NO, with `*why`, when the field never has the
/// keyboard's focus.
- (BOOL)replaceText:(NSDictionary *)find name:(NSString **)name at:(CGPoint)point with:(NSString *)text why:(NSString **)why {
#if TARGET_OS_MACCATALYST
    [self touch:point];
    // whatever is there, selected, is replaced by what is typed
    [self event:^{ [self.app typeKey:@"a" modifierFlags:XCUIKeyModifierCommand]; }];
    if (text.length) [self event:^{ [self.app typeText:text]; }];
    else [self event:^{ [self.app typeKey:XCUIKeyboardKeyDelete modifierFlags:XCUIKeyModifierNone]; }];
#else
    LNHit *field = [self focus:find name:name at:point why:why];
    if (!field) return NO;
    NSString *current = [field.node.value isKindOfClass:NSString.class] ? field.node.value : @"";
    if (current.length && ![current isEqualToString:field.node.placeholderValue]) {
        NSMutableString *delete = [NSMutableString string];
        for (NSUInteger i = 0; i < current.length; i++) [delete appendString:XCUIKeyboardKeyDelete];
        [self event:^{ [self.app typeText:delete]; }];
        if ([self look]) {
            BOOL known = YES;
            LNHit *again = [self find:find name:name known:&known];
            NSString *remaining = (again && [again.node.value isKindOfClass:NSString.class]) ? again.node.value : @"";
            if (remaining.length && ![remaining isEqualToString:again.node.placeholderValue]) {
                CGRect f = again.node.frame;
                CGPoint endPoint = CGPointMake(CGRectGetMaxX(f) - 8.0, CGRectGetMidY(f));
                if (CGRectGetWidth(f) > 16.0 && CGRectContainsPoint(self.root.frame, endPoint) && ![self coverOf:again at:endPoint]) {
                    [self touch:endPoint];
                    NSMutableString *remDelete = [NSMutableString string];
                    for (NSUInteger i = 0; i < remaining.length; i++) [remDelete appendString:XCUIKeyboardKeyDelete];
                    [self event:^{ [self.app typeText:remDelete]; }];
                }
            }
        }
    }
    if (text.length) [self event:^{ [self.app typeText:text]; }];
    // the keyboard closed: the shell's Done bar, else return
    if ([self look]) {
        LNHit *done = [self byIdentifier:@"keyboardDone"];
        CGPoint p;
        if (done && [self hitPointOf:done point:&p]) { [self touch:p]; return YES; }
        LNHit *keyboard = [self first:^BOOL(LNHit *h) { return h.node.elementType == XCUIElementTypeKeyboard; }];
        LNHit *ret = keyboard ? [self firstIn:keyboard.node matching:^BOOL(LNHit *h) {
            return h.node.elementType == XCUIElementTypeButton && ([LNLabelOf(h.node) isEqualToString:@"return"] || [LNLabelOf(h.node) isEqualToString:@"Return"] || [LNLabelOf(h.node) isEqualToString:@"Done"]); }] : nil;
        if (ret && [self hitPointOf:ret point:&p]) [self touch:p];
    }
#endif
    return YES;
}

- (NSDictionary *)describe:(LNHit *)h {
    NSMutableArray *children = [NSMutableArray array];
    for (LNNode c in h.node.children) {
        if (children.count >= 30) break;
        [children addObject:@{@"type": @(c.elementType), @"id": c.identifier ?: @"", @"label": LNLabelOf(c), @"frame": NSStringFromCGRect(c.frame)}];
    }
    return @{@"ok": @YES, @"exists": @YES, @"type": @(h.node.elementType), @"id": h.node.identifier ?: @"", @"label": LNLabelOf(h.node),
             @"value": [h.node.value isKindOfClass:NSString.class] ? h.node.value : @"", @"frame": NSStringFromCGRect(h.node.frame),
             @"enabled": LNBool(h.node.isEnabled), @"focused": LNBool(LNHasKeyboardFocus(h.node)), @"children": children};
}

/// Waits until two snapshots a tenth of a second apart have the same elements at the same places, so a key is not
/// pressed while a sheet or a screen is still moving into or out of place (before the root responder and the main
/// menu have settled).
- (void)settle {
    NSString *(^frames)(void) = ^NSString *{
        NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:self.hits.count];
        for (LNHit *h in self.hits)
            [out addObject:[NSString stringWithFormat:@"%ld:%@:%@", (long)h.node.elementType, h.node.identifier ?: @"", NSStringFromCGRect(h.node.frame)]];
        return [out componentsJoinedByString:@"\n"];
    };
    if (![self look]) return;
    NSString *before = frames();
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:LNStillTimeout];
    while (deadline.timeIntervalSinceNow > 0) {
        LNSleep(0.1);
        if (![self look]) return;
        NSString *now = frames();
        if ([now isEqualToString:before]) return;
        before = now;
    }
}

/// The answer to one command.
- (NSDictionary *)answer:(NSDictionary *)command ended:(BOOL *)ended {
    NSString *op = command[@"op"];
    NSTimeInterval timeout = [command[@"timeout"] respondsToSelector:@selector(doubleValue)] ? [command[@"timeout"] doubleValue] : LNAppearTimeout;
    if ([op isEqualToString:@"end"]) { *ended = YES; return @{@"ok": @YES}; }
    if ([op isEqualToString:@"launch"]) {
        [self.app terminate];
        self.app = [XCUIApplication new];
        if ([command[@"env"] isKindOfClass:NSDictionary.class]) self.app.launchEnvironment = command[@"env"];
        [self.app launch];
        return @{@"ok": @YES};
    }
    if ([op isEqualToString:@"terminate"]) { [self.app terminate]; return @{@"ok": @YES}; }
    if ([op isEqualToString:@"log"]) { NSLog(@"journey: %@", command[@"message"]); return @{@"ok": @YES}; }
    if ([op isEqualToString:@"fail"]) {
        // the screen as the journey failed, beside the failure
        XCTAttachment *screen = [XCTAttachment attachmentWithScreenshot:XCUIScreen.mainScreen.screenshot];
        screen.name = @"journey-failure";
        screen.lifetime = XCTAttachmentLifetimeKeepAlways;
        [self addAttachment:screen];
        XCTFail(@"%@", command[@"message"]);
        return @{@"ok": @YES};
    }
#if !TARGET_OS_MACCATALYST
    if ([op isEqualToString:@"home"]) { [XCUIDevice.sharedDevice pressButton:XCUIDeviceButtonHome]; return @{@"ok": @YES}; }
#endif
    if ([op isEqualToString:@"activate"]) {
        [self.app activate];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
        while (self.app.state != XCUIApplicationStateRunningForeground && deadline.timeIntervalSinceNow > 0) {
            LNSleep(LNPollInterval);
        }
        // SpringBoard's zoom-in animation can still be finishing when activate returns; let the window settle
        // so the first drag or touch after activate is not dropped.
        LNSleep(0.4);
        return @{@"ok": @YES};
    }
    if ([op isEqualToString:@"shot"]) {
        NSString *dir = [command[@"directory"] isKindOfClass:NSString.class] ? command[@"directory"] : nil;
        LNScreenshots *shots = dir.length ? [LNScreenshots inDirectory:dir] : [LNScreenshots attachmentsOnly];
        __block BOOL written = YES;
        // a PNG that cannot be written is the journey's failure to report, not one recorded here
        XCTExpectFailureWithOptionsInBlock(@"the host reports it", XCTExpectedFailureOptions.nonStrictOptions, ^{
            written = LNShot(self, self.app, command[@"name"], shots);
        });
        return written ? @{@"ok": @YES} : @{@"ok": @NO, @"error": [NSString stringWithFormat:@"screenshot %@ not written to %@", command[@"name"], dir]};
    }
    if ([op isEqualToString:@"key"]) {
        NSString *key = nil, *why = nil;
        XCUIKeyModifierFlags flags = 0;
        if (!LNKeyOf(command[@"key"], command[@"modifiers"], &key, &flags, &why)) return @{@"ok": @NO, @"error": why};
        [self settle];
        NSLog(@"journey key: %@ %@", command[@"modifiers"] ?: @[], command[@"key"]);
        [self event:^{ LNPressKey(self.app, key, flags); }];
        return @{@"ok": @YES};
    }
    NSDictionary *find = [command[@"find"] isKindOfClass:NSDictionary.class] ? command[@"find"] : nil;
    if (!find) return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"%@: no find", op]};
    NSString *name = nil;
    BOOL known = YES;
    if ([op isEqualToString:@"exists"]) {
        LNHit *h = [self appear:find name:&name known:&known until:[NSDate dateWithTimeIntervalSinceNow:MAX(0, timeout)]];
        if (!known) return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"%@: no such element (%@)", op, name]};
        return @{@"ok": @YES, @"exists": LNBool(h != nil)};
    }
    if ([op isEqualToString:@"gone"]) {
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(0, timeout)];
        while (YES) {
            if ([self look]) {
                LNHit *h = [self find:find name:&name known:&known];
                if (!known) return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"%@: no such element (%@)", op, name]};
                if (!h) return @{@"ok": @YES, @"gone": @YES};
            }
            if (deadline.timeIntervalSinceNow <= 0) return @{@"ok": @YES, @"gone": @NO};
            LNSleep(LNPollInterval);
        }
    }
    if ([op isEqualToString:@"text"]) {
        LNHit *h = [self appear:find name:&name known:&known until:[NSDate dateWithTimeIntervalSinceNow:MAX(0, timeout)]];
        if (!known) return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"%@: no such element (%@)", op, name]};
        if (!h) return [self refuse:[NSString stringWithFormat:@"%@ does not appear within %.0f s", name, timeout]];
        if ([find[@"labeled"] isKindOfClass:NSString.class] && [LNLabelOf(h.node) isEqualToString:find[@"labeled"]]) {
            return @{@"ok": @YES, @"text": LNValueStringOf(h.node)};
        }
        return @{@"ok": @YES, @"text": LNTextOf(h.node)};
    }
    if ([op isEqualToString:@"state"]) {
        LNHit *h = [self look] ? [self find:find name:&name known:&known] : nil;
        if (!known) return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"%@: no such element (%@)", op, name]};
        CGPoint p;
        BOOL hittable = h && [self hitPointOf:h point:&p] && ![self coverOf:h at:p];
        return @{@"ok": @YES, @"exists": LNBool(h != nil), @"enabled": LNBool(h && h.node.isEnabled), @"hittable": LNBool(hittable)};
    }
    if ([op isEqualToString:@"describe"]) {
        LNHit *h = [self look] ? [self find:find name:&name known:&known] : nil;
        if (!known) return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"%@: no such element (%@)", op, name]};
        if (!h) return @{@"ok": @YES, @"exists": @NO, @"onScreen": [self onScreen]};
        return [self describe:h];
    }
    if ([op isEqualToString:@"scroll"]) {
        // its limit is intoView's steps, not the time an element is given to appear: a long page is many drags,
        // and a drag with its look takes several seconds on a slow Mac (a GitHub-hosted one gave up six drags
        // down a page a faster Mac reaches the end of in the same 20 s). The host waits longer than this
        // (Journey.lean's answerMarginSecs).
        LNHit *h = [self intoView:find name:&name until:[NSDate dateWithTimeIntervalSinceNow:MAX(LNAppearTimeout, LNScrollTimeout)]];
        CGPoint p;
        return @{@"ok": @YES, @"hittable": LNBool(h && [self hitPointOf:h point:&p] && ![self coverOf:h at:p])};
    }
    if ([op isEqualToString:@"tap"] || [op isEqualToString:@"press"] || [op isEqualToString:@"type"] || [op isEqualToString:@"drag"]) {
        NSString *why = nil;
        CGPoint p;
        LNHit *h = [self ready:find name:&name point:&p why:&why];
        if (!h) return [self refuse:why];
        if ([op isEqualToString:@"type"]) {
            NSString *text = [command[@"text"] isKindOfClass:NSString.class] ? command[@"text"] : @"";
            if (![self replaceText:find name:&name at:p with:text why:&why]) return [self refuse:why];
            return @{@"ok": @YES};
        }
        if ([op isEqualToString:@"press"]) {
            // held down for `seconds` (a stepper's autorepeat, which speeds up as the hold goes on: one hold, not
            // several short ones, which would each start at the slow rate)
            NSTimeInterval seconds = [command[@"seconds"] respondsToSelector:@selector(doubleValue)] ? [command[@"seconds"] doubleValue] : 1;
            NSDictionary *at = [command[@"at"] isKindOfClass:NSDictionary.class] ? command[@"at"] : nil;
            if (at) {
                CGPoint q = CGPointMake(CGRectGetMinX(h.node.frame) + [at[@"x"] doubleValue], CGRectGetMinY(h.node.frame) + [at[@"y"] doubleValue]);
                if (!CGRectContainsPoint([self visibleRectOf:h], q))
                    return [self refuse:[NSString stringWithFormat:@"%@: (%@, %@) from its corner is not on the screen", name, at[@"x"], at[@"y"]]];
                p = q;
            }
            NSLog(@"journey press: %@ at (%.0f, %.0f) for %.1f s, frame %@", name, p.x, p.y, seconds, NSStringFromCGRect(h.node.frame));
            XCUICoordinate *c = [self coordinateAt:p];
#if TARGET_OS_MACCATALYST
            [self event:^{ [c clickForDuration:seconds thenDragToCoordinate:c]; }];
#else
            [self event:^{ [c pressForDuration:seconds]; }];
#endif
            return @{@"ok": @YES};
        }
        if ([op isEqualToString:@"drag"]) {
            // by a set distance from where the finger lands, not to another element: a list scrolls by that much.
            // Slowly, and held at the end, so the content follows the finger and is not flung on
            if (![command[@"dx"] respondsToSelector:@selector(doubleValue)] || ![command[@"dy"] respondsToSelector:@selector(doubleValue)])
                return @{@"ok": @NO, @"error": @"drag: dx and dy are numbers of points"};
            CGVector by = CGVectorMake([command[@"dx"] doubleValue], [command[@"dy"] doubleValue]);
            NSLog(@"journey drag: %@ at (%.0f, %.0f) by (%.0f, %.0f), frame %@", name, p.x, p.y, by.dx, by.dy, NSStringFromCGRect(h.node.frame));
            XCUICoordinate *from = [self coordinateAt:p];
            XCUICoordinate *to = [from coordinateWithOffset:by];
#if TARGET_OS_MACCATALYST
            [self event:^{ [from clickForDuration:0.05 thenDragToCoordinate:to withVelocity:XCUIGestureVelocitySlow thenHoldForDuration:0.2]; }];
#else
            [self event:^{ [from pressForDuration:0.05 thenDragToCoordinate:to withVelocity:XCUIGestureVelocitySlow thenHoldForDuration:0.2]; }];
#endif
            return @{@"ok": @YES};
        }
        NSLog(@"journey tap: %@ at (%.0f, %.0f), frame %@", name, p.x, p.y, NSStringFromCGRect(h.node.frame));
        [self touch:p];
        // `times`: the checks once, then plain taps where the element now is (a stepper's many steps)
        NSInteger times = [command[@"times"] respondsToSelector:@selector(integerValue)] ? [command[@"times"] integerValue] : 1;
        for (NSInteger i = 1; i < times; i++) {
            if ([self look]) {
                LNHit *again = [self find:find name:&name known:&known];
                CGPoint q;
                if (again && [self hitPointOf:again point:&q]) p = q;
            }
            [self touch:p];
        }
        return @{@"ok": @YES};
    }
    return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"unknown command %@", op]};
}

- (void)testDrive {
    NSString *port = NSProcessInfo.processInfo.environment[@"LEANNATIVE_DRIVER_PORT"];
    if (!port.length) {
        XCTSkip(@"no journey host (LEANNATIVE_DRIVER_PORT): this app's journeys run through framework/native/ci/ui-tests");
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
        XCTFail(@"cannot reach the journey host on 127.0.0.1:%@ (errno %d)", port, errno);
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
        // how many looks the command took, for the host's timing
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
    XCTAssertTrue(ended, @"the journey host closed the connection without `end`");
}

@end
