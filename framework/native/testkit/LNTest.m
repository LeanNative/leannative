#import <objc/message.h>
#import <objc/runtime.h>
#import "LNTest.h"

NSTimeInterval LNAppearTimeout = 20;
NSTimeInterval LNEnabledTimeout = 15;

@implementation LNScreenshots

+ (instancetype)attachmentsOnly {
    LNScreenshots *s = [self new];
    s.lifetime = XCTAttachmentLifetimeKeepAlways;
    return s;
}

+ (instancetype)inDirectory:(NSString *)directory {
    LNScreenshots *s = [self attachmentsOnly];
    s.directory = directory;
    return s;
}

+ (instancetype)fromEnvironment:(NSString *)name {
    NSString *dir = NSProcessInfo.processInfo.environment[name];
    return dir.length ? [self inDirectory:dir] : [self attachmentsOnly];
}

@end

void LNFail(NSString *file, NSUInteger line, NSString *message) {
    // what XCTFail does, at the caller's file and line (the running test; nil is the current one)
    _XCTPreformattedFailureHandler(nil, YES, file, line, @"LNTest", message);
}

XCUIElement *LNElement(XCUIApplication *app, NSString *identifier) {
#if TARGET_OS_MACCATALYST
    // never the menu bar's: a Mac names a menu's item after its title (Name is `name`), and a key's item
    // (`decor.key`) has its node's label, which is often what the app calls the node too
    NSArray<NSNumber *> *menus = @[@(XCUIElementTypeMenuBar), @(XCUIElementTypeMenuBarItem), @(XCUIElementTypeMenu), @(XCUIElementTypeMenuItem)];
    NSPredicate *node = [NSPredicate predicateWithFormat:@"identifier == %@ AND NOT (elementType IN %@)", identifier, menus];
    return [[app descendantsMatchingType:XCUIElementTypeAny] matchingPredicate:node].firstMatch;
#else
    return [[app descendantsMatchingType:XCUIElementTypeAny] matchingIdentifier:identifier].firstMatch;
#endif
}

BOOL LNPoll(NSTimeInterval timeout, NSTimeInterval interval, BOOL (^condition)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:timeout];
    do {
        if (condition()) return YES;
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:interval]];
    } while (end.timeIntervalSinceNow > 0);
    return condition();
}

BOOL LNAppears(XCUIElement *element, NSTimeInterval timeout) {
    if (timeout <= 0) return element.exists;
    return LNPoll(timeout, 0.1, ^BOOL{ return element.exists; });
}

NSString *LNText(XCUIElement *element) {
    NSString *val = [element.value isKindOfClass:NSString.class] ? element.value : @"";
    XCUIElementType t = element.elementType;
    NSString *text;
    if (t == XCUIElementTypeTextField || t == XCUIElementTypeSecureTextField || t == XCUIElementTypeTextView) {
        text = val.length ? val : (element.placeholderValue ?: @"");
    } else if ((t == XCUIElementTypeButton || t == XCUIElementTypeStaticText) && val.length) {
        text = val;
    } else {
        text = element.label.length ? element.label : val;
    }
    return [text stringByReplacingOccurrencesOfString:@"​" withString:@""];
}

/// One scroll of the content, down (towards the end) or up.
static void LNScrollStep(XCUIApplication *app, BOOL down) {
#if TARGET_OS_MACCATALYST
    // no touch screen: the scroll wheel, over the window's middle (negative deltaY scrolls the content up); the
    // window's, as a Mac application's own frame is unbounded (a point in it is at infinity)
    [[app.windows.firstMatch coordinateWithNormalizedOffset:CGVectorMake(0.5, 0.5)] scrollByDeltaX:0 deltaY:down ? -200 : 200];
#else
    // drag in the middle of the screen: the bottom edge belongs to the home indicator
    XCUICoordinate *from = [app coordinateWithNormalizedOffset:CGVectorMake(0.5, down ? 0.7 : 0.35)];
    [from pressForDuration:0.05 thenDragToCoordinate:[app coordinateWithNormalizedOffset:CGVectorMake(0.5, down ? 0.35 : 0.7)]];
#endif
}

/// Under `node`, the snapshot with this type, identifier and frame: YES, and in `found` the frame of the
/// nearest scroll view, table, collection view or window around it (`around`, the one around `node`).
static BOOL LNFindScroller(id<XCUIElementSnapshot> node, XCUIElementType type, NSString *identifier, CGRect frame,
                           CGRect around, CGRect *found) {
    if (node.elementType == type && [node.identifier isEqualToString:identifier] && CGRectEqualToRect(node.frame, frame)) {
        *found = around;
        return YES;
    }
    XCUIElementType t = node.elementType;
    BOOL scrolls = t == XCUIElementTypeScrollView || t == XCUIElementTypeTable || t == XCUIElementTypeCollectionView ||
                   t == XCUIElementTypeWindow;
    for (id<XCUIElementSnapshot> child in node.children)
        if (LNFindScroller(child, type, identifier, frame, scrolls ? node.frame : around, found)) return YES;
    return NO;
}

/// The part of the window the element's scroll view shows (from one snapshot of the app); CGRectNull if it is not
/// found. A scroll view's frame can be its content's, far taller than the screen, so it is cut to the window.
static CGRect LNScrollerFrame(XCUIApplication *app, XCUIElement *element) {
    id<XCUIElementSnapshot> target = [element snapshotWithError:nil];
    id<XCUIElementSnapshot> root = target ? [app snapshotWithError:nil] : nil;
    CGRect found = CGRectNull;
    if (root) LNFindScroller(root, target.elementType, target.identifier, target.frame, CGRectNull, &found);
    if (CGRectIsNull(found)) return found;
    CGRect window = app.windows.firstMatch.frame;
    return CGRectIsEmpty(window) ? found : CGRectIntersection(found, window);
}

/// Whether the element can be tapped where it is, asked only of one the window shows. XCTest records a failure of
/// its own ("Failed to determine hittability of … : Activation point invalid and no suggested hit points based
/// on element frame") when it is asked of an element that is in the hierarchy with no place on the screen,
/// which a list's row is while the list scrolls to it: the question failed tests whose row was then found. So
/// the element's frame is looked at first, and what is left (the screen moving between the look and the
/// question) is a failure XCTest is told to expect, which counts for nothing.
static BOOL LNHittable(XCUIApplication *app, XCUIElement *element) {
    if (!element.exists) return NO;
    CGRect frame = element.frame, window = app.windows.firstMatch.frame;
    if (CGRectIsNull(frame) || CGRectIsEmpty(frame)) return NO;
    if (!CGRectIsEmpty(window) && !CGRectContainsPoint(window, CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame)))) return NO;
    __block BOOL hittable = NO;
    XCTExpectedFailureOptions *moving = [XCTExpectedFailureOptions new];
    moving.strict = NO;
    XCTExpectFailureWithOptionsInBlock(@"XCTest may fail to say whether an element can be tapped while the screen moves", moving, ^{
        hittable = element.hittable;
    });
    return hittable;
}

/// Scrolls until the element is hittable or `deadline` passes. An element in the hierarchy but out of view (or
/// covered) is scrolled towards: down while its middle is below the middle of what its scroll view shows, else
/// up, and the other way once a step leaves it where it was (the content's end, or something over it). One not
/// there (a list makes its rows only as they come into view) is looked for 8 steps down, then up past where it
/// started.
static BOOL LNScrollUntil(XCUIApplication *app, XCUIElement *element, NSDate *_Nullable deadline) {
    CGRect scroller = CGRectNull;
    int searched = 0;
    BOOL turned = NO;
    int stalls = 0;
    int turns = 0;
    CGFloat last = NAN;
    for (int step = 0; step < 24; step++) {
        BOOL exists = element.exists;
        if (exists && LNHittable(app, element)) return YES;
        if (deadline && deadline.timeIntervalSinceNow <= 0) return NO;
        if (exists && CGRectIsNull(scroller)) scroller = LNScrollerFrame(app, element);
        BOOL down;
        if (exists && !CGRectIsNull(scroller)) {
            CGFloat y = CGRectGetMidY(element.frame);
            if (!isnan(last)) {
                if (fabs(y - last) < 1.0) {
                    if (++stalls >= 2) {
                        if (++turns >= 2) return NO;
                        turned = !turned;
                        stalls = 0;
                    }
                } else {
                    stalls = 0;
                    turns = 0;
                }
            }
            last = y;
            down = (y > CGRectGetMidY(scroller)) != turned;
        } else {
            down = searched++ < 8;
        }
        LNScrollStep(app, down);
    }
    return LNHittable(app, element);
}

BOOL LNScrollTo(XCUIApplication *app, XCUIElement *element) {
    return LNScrollUntil(app, element, nil);
}

/// The element, present, in view and enabled; nil with why not in `why`.
static XCUIElement *LNReadyElement(XCUIApplication *app, XCUIElement *e, NSString *identifier, NSString **why) {
    // a list makes its rows only as they scroll into view: an element not there after a moment is looked for
    // by scrolling, then waited for the rest of the time
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:LNAppearTimeout];
    if (!LNAppears(e, MIN(2, LNAppearTimeout)) && !LNScrollUntil(app, e, deadline) &&
        !LNAppears(e, deadline.timeIntervalSinceNow)) {
        *why = [NSString stringWithFormat:@"%@ does not appear within %.0f s, nor by scrolling", identifier, LNAppearTimeout];
        return nil;
    }
    if (!LNScrollTo(app, e)) {
        *why = [NSString stringWithFormat:@"%@ cannot be scrolled into view", identifier];
        return nil;
    }
    if (!LNPoll(LNEnabledTimeout, 0.2, ^BOOL{ return e.isEnabled; })) {
        *why = [NSString stringWithFormat:@"%@ stays disabled for %.0f s", identifier, LNEnabledTimeout];
        return nil;
    }
    return e;
}

/// LNReadyElement for the element with this identifier, recording why not as a failure at the caller's line.
static XCUIElement *LNReady(XCUIApplication *app, NSString *identifier, NSString *file, NSUInteger line) {
    NSString *why = nil;
    XCUIElement *e = LNReadyElement(app, LNElement(app, identifier), identifier, &why);
    if (!e) LNFail(file, line, why);
    return e;
}

BOOL LNWaitAt(XCUIApplication *app, NSString *identifier, NSString *file, NSUInteger line) {
    if (LNAppears(LNElement(app, identifier), LNAppearTimeout)) return YES;
    LNFail(file, line, [NSString stringWithFormat:@"%@ does not appear within %.0f s", identifier, LNAppearTimeout]);
    return NO;
}

static void LNPress(XCUIElement *e) {
#if TARGET_OS_MACCATALYST
    [e click];
#else
    [e tap];
#endif
}

NSString *_Nullable LNTapElement(XCUIApplication *app, XCUIElement *element, NSString *name) {
    NSString *why = nil;
    XCUIElement *e = LNReadyElement(app, element, name, &why);
    if (e) LNPress(e);
    return why;
}

NSString *_Nullable LNPressElement(XCUIApplication *app, XCUIElement *element, NSString *name, NSTimeInterval seconds) {
    NSString *why = nil;
    XCUIElement *e = LNReadyElement(app, element, name, &why);
#if TARGET_OS_MACCATALYST
    if (e) [e clickForDuration:seconds thenDragToElement:e];
#else
    if (e) [e pressForDuration:seconds];
#endif
    return why;
}

BOOL LNTapAt(XCUIApplication *app, NSString *identifier, NSString *file, NSUInteger line) {
    XCUIElement *e = LNReady(app, identifier, file, line);
    if (!e) return NO;
    LNPress(e);
    return YES;
}

/// Replaces the text of a field already present, in view and enabled.
static void LNReplaceText(XCUIApplication *app, XCUIElement *field, NSString *text) {
#if TARGET_OS_MACCATALYST
    [field click];
    // whatever is there, selected, is replaced by what is typed
    [field typeKey:@"a" modifierFlags:XCUIKeyModifierCommand];
    if (text.length) [field typeText:text];
    else [field typeKey:XCUIKeyboardKeyDelete modifierFlags:XCUIKeyModifierNone];
#else
    [field tap];
    NSString *current = [field.value isKindOfClass:NSString.class] ? field.value : @"";
    if (current.length && ![current isEqualToString:field.placeholderValue]) {
        NSMutableString *delete = [NSMutableString string];
        for (NSUInteger i = 0; i < current.length; i++) [delete appendString:XCUIKeyboardKeyDelete];
        [field typeText:delete];
        NSString *remaining = [field.value isKindOfClass:NSString.class] ? field.value : @"";
        if (remaining.length && ![remaining isEqualToString:field.placeholderValue] && field.hittable) {
            [[field coordinateWithNormalizedOffset:CGVectorMake(0.95, 0.5)] tap];
            NSMutableString *remDelete = [NSMutableString string];
            for (NSUInteger i = 0; i < remaining.length; i++) [remDelete appendString:XCUIKeyboardKeyDelete];
            [field typeText:remDelete];
        }
    }
    if (text.length) [field typeText:text];
    XCUIElement *done = LNElement(app, @"keyboardDone");
    if (done.exists && done.hittable) [done tap];
    else if (app.keyboards.count > 0 && app.keyboards.buttons[@"return"].exists) [app.keyboards.buttons[@"return"] tap];
#endif
}

NSString *_Nullable LNTypeElement(XCUIApplication *app, XCUIElement *element, NSString *name, NSString *text) {
    NSString *why = nil;
    XCUIElement *field = LNReadyElement(app, element, name, &why);
    if (field) LNReplaceText(app, field, text);
    return why;
}

NSString *_Nullable LNSwipeAction(XCUIApplication *app, XCUIElement *element, NSString *name, BOOL trailing, NSString *title) {
#if TARGET_OS_MACCATALYST
    // a Mac's list is swiped with two fingers on a trackpad, which XCTest does not have
    return [NSString stringWithFormat:@"%@: a row cannot be swiped on a Mac", name];
#else
    if (!LNAppears(element, LNAppearTimeout)) return [NSString stringWithFormat:@"%@ does not appear within %.0f s", name, LNAppearTimeout];
    if (!LNScrollTo(app, element)) return [NSString stringWithFormat:@"%@ could not be scrolled into view", name];
    // across the window at the row's height: half the width shows the actions; a full swipe would fire the first
    CGFloat width = app.frame.size.width, y = CGRectGetMidY(element.frame);
    XCUICoordinate *origin = [app coordinateWithNormalizedOffset:CGVectorMake(0, 0)];
    XCUICoordinate *start = [origin coordinateWithOffset:CGVectorMake(width * (trailing ? 0.85 : 0.15), y)];
    XCUICoordinate *end = [origin coordinateWithOffset:CGVectorMake(width * (trailing ? 0.40 : 0.60), y)];
    [start pressForDuration:0.05 thenDragToCoordinate:end withVelocity:XCUIGestureVelocitySlow thenHoldForDuration:0.2];
    XCUIElement *action = app.buttons[title].firstMatch;
    if (!LNPoll(5, 0.2, ^BOOL{ return action.exists && action.hittable; })) {
        return [NSString stringWithFormat:@"%@: swiped, and no action named %@ appeared", name, title];
    }
    [action tap];
    return nil;
#endif
}

XCUIElement *LNMenuItem(XCUIApplication *app, NSString *title) {
#if TARGET_OS_MACCATALYST
    // the menu bar has items too (Edit's Delete), in menus that are closed: the open menu's is the one in reach
    XCUIElementQuery *named = [app.menuItems matchingPredicate:[NSPredicate predicateWithFormat:@"title == %@ OR label == %@", title, title]];
    for (XCUIElement *item in named.allElementsBoundByIndex) if (item.exists && item.hittable) return item;
    return app.menus[@"no menu is open"].menuItems[title].firstMatch;
#else
    // the one in reach: not a button of the same label that is on the screen under the menu
    XCUIElementQuery *named = [app.buttons matchingPredicate:[NSPredicate predicateWithFormat:@"label == %@", title]];
    for (XCUIElement *item in named.allElementsBoundByIndex) if (item.exists && item.hittable) return item;
    return named.firstMatch;
#endif
}

NSString *_Nullable LNOpenMenu(XCUIApplication *app, XCUIElement *element, NSString *name, NSString *first) {
    if (!LNAppears(element, LNAppearTimeout)) return [NSString stringWithFormat:@"%@ does not appear within %.0f s", name, LNAppearTimeout];
    if (!LNScrollTo(app, element)) return [NSString stringWithFormat:@"%@ could not be scrolled into view", name];
#if TARGET_OS_MACCATALYST
    [element rightClick];
#else
    [element pressForDuration:1.0];
#endif
    // looked for again each time: on the Mac the item is the open menu's, which is not there yet
    if (!LNPoll(5, 0.1, ^BOOL{ return LNMenuItem(app, first).exists; }))
        return [NSString stringWithFormat:@"%@: its menu has no item named %@", name, first];
    return nil;
}

NSString *_Nullable LNMenuAction(XCUIApplication *app, XCUIElement *element, NSString *name, NSString *title) {
    NSString *why = LNOpenMenu(app, element, name, title);
    if (why) return why;
    XCUIElement *item = LNMenuItem(app, title);
    if (!item.enabled) return [NSString stringWithFormat:@"%@: the menu's %@ is disabled", name, title];
#if TARGET_OS_MACCATALYST
    [item click];
#else
    [item tap];
#endif
    return nil;
}

#if !TARGET_OS_MACCATALYST
/// A key of the simulator's hardware keyboard, by its HID usage, held for `duration` seconds; NO when this XCTest has
/// no such event, or did not send it.
static BOOL LNPressUsageFor(uint32_t usage, double duration) {
    Class events = NSClassFromString(@"XCDeviceEvent");
    SEL make = NSSelectorFromString(@"deviceEventWithPage:usage:duration:"), perform = NSSelectorFromString(@"performDeviceEvent:error:");
    XCUIDevice *device = XCUIDevice.sharedDevice;
    if (![events respondsToSelector:make] || ![device respondsToSelector:perform]) return NO;
    id event = ((id (*)(id, SEL, uint32_t, uint32_t, double))objc_msgSend)(events, make, 7, usage, duration);
    return event && ((BOOL (*)(id, SEL, id, NSError **))objc_msgSend)(device, perform, event, NULL);
}

/// The USB HID usage (page 7, US layout) of a key pressed with no modifiers; 0 when the key needs Shift or is unknown
/// (`XCDeviceEvent` performs one gesture at a time, so modified keys use `typeKey:modifierFlags:`).
static uint32_t LNUnmodifiedUsage(NSString *key) {
    if ([key isEqualToString:XCUIKeyboardKeyReturn] || [key isEqualToString:@"\n"]) return 0x28;
    if ([key isEqualToString:XCUIKeyboardKeyEscape]) return 0x29;
    if ([key isEqualToString:XCUIKeyboardKeyDelete]) return 0x2a;
    if ([key isEqualToString:XCUIKeyboardKeyTab]) return 0x2b;
    if ([key isEqualToString:XCUIKeyboardKeySpace]) return 0x2c;
    if ([key isEqualToString:XCUIKeyboardKeyRightArrow]) return 0x4f;
    if ([key isEqualToString:XCUIKeyboardKeyLeftArrow]) return 0x50;
    if ([key isEqualToString:XCUIKeyboardKeyDownArrow]) return 0x51;
    if ([key isEqualToString:XCUIKeyboardKeyUpArrow]) return 0x52;
    if (key.length != 1) return 0;
    unichar c = [key characterAtIndex:0];
    if (c >= 'a' && c <= 'z') return 0x04 + (c - 'a');
    if (c >= '1' && c <= '9') return 0x1e + (c - '1');
    if (c == '0') return 0x27;
    switch (c) {
        case ' ': return 0x2c; case '-': return 0x2d; case '=': return 0x2e;
        case '[': return 0x2f; case ']': return 0x30; case '\\': return 0x31;
        case ';': return 0x33; case '\'': return 0x34; case '`': return 0x35;
        case ',': return 0x36; case '.': return 0x37; case '/': return 0x38;
        default: return 0;
    }
}
#endif

void LNPressKey(XCUIApplication *app, NSString *key, XCUIKeyModifierFlags flags) {
#if !TARGET_OS_MACCATALYST
    if (flags == XCUIKeyModifierNone) {
        uint32_t usage = LNUnmodifiedUsage(key);
        if (usage && LNPressUsageFor(usage, 0.05)) return;
    }
    // On iOS Simulator, the very first synthesized modifier key event (`typeKey:modifierFlags:`) in a freshly launched
    // process triggers UIKit's lazy hardware-keyboard / UIMenuSystem initialization on modifier key-down, dropping the
    // modifier (`cmd+[` arrives with `modifierFlags == 0`). `XCDeviceEvent` does not prime XCTest's synthesized modifier
    // path in relaunched processes on iOS 26.5, so prime `performWithKeyModifiers:` once per launched `XCUIApplication`
    // (tagged via associated object so heap-address reuse after `terminate` + `new` cannot skip it).
    static const char LNWarmedKey = 0;
    if (!objc_getAssociatedObject(app, &LNWarmedKey)) {
        objc_setAssociatedObject(app, &LNWarmedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [XCUIElement performWithKeyModifiers:XCUIKeyModifierShift block:^{}];
    }
    if ([key isEqualToString:XCUIKeyboardKeyReturn]) key = @"\n";
#endif
    [app typeKey:key modifierFlags:flags];
}

BOOL LNTypeAt(XCUIApplication *app, NSString *identifier, NSString *text, NSString *file, NSUInteger line) {
    XCUIElement *field = LNReady(app, identifier, file, line);
    if (!field) return NO;
    LNReplaceText(app, field, text);
    return YES;
}

BOOL LNExpectDisabledAt(XCUIApplication *app, NSString *identifier, NSString *file, NSUInteger line) {
    XCUIElement *e = LNElement(app, identifier);
    if (!LNAppears(e, LNAppearTimeout)) {
        LNFail(file, line, [NSString stringWithFormat:@"%@ does not appear within %.0f s", identifier, LNAppearTimeout]);
        return NO;
    }
    if (e.isEnabled) {
        LNFail(file, line, [NSString stringWithFormat:@"%@ is enabled", identifier]);
        return NO;
    }
    return YES;
}

BOOL LNExpectMissingAt(XCUIApplication *app, NSString *identifier, NSTimeInterval seconds, NSString *file, NSUInteger line) {
    if (!LNAppears(LNElement(app, identifier), seconds)) return YES;
    LNFail(file, line, [NSString stringWithFormat:@"%@ exists", identifier]);
    return NO;
}

BOOL LNShotAt(XCTestCase *test, XCUIApplication *app, NSString *name, LNScreenshots *screenshots, NSString *file, NSUInteger line) {
    XCUIScreenshot *shot = app.screenshot;
    XCTAttachment *attachment = [XCTAttachment attachmentWithScreenshot:shot];
    attachment.name = name;
    attachment.lifetime = screenshots.lifetime;
    [test addAttachment:attachment];
    if (!screenshots.directory.length) return YES;
    NSError *error = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:screenshots.directory withIntermediateDirectories:YES attributes:nil error:&error] ||
        ![shot.PNGRepresentation writeToFile:[screenshots.directory stringByAppendingPathComponent:[name stringByAppendingString:@".png"]]
                                     options:NSDataWritingAtomic error:&error]) {
        LNFail(file, line, [NSString stringWithFormat:@"screenshot %@ not written to %@: %@", name, screenshots.directory, error.localizedDescription]);
        return NO;
    }
    return YES;
}
