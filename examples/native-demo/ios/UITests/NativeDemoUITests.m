// native-demo's UI tests: the framework's XCTest kit (framework/native/testkit) against real LeanNative-rendered
// controls. Run them with the framework's runner (a throwaway simulator, a recording, device.json):
//
//   APP_DIR=examples/native-demo APP_ROOT=NativeDemo SCHEME=NativeDemo framework/native/ci/ui-tests
//
// The screenshots also go to $SCREENSHOTS when the runner passes it (UI_BEFORE writes SCREENSHOTS=… to
// test-env); otherwise to a temporary directory, so writing them is always tested.
#import <XCTest/XCTest.h>
#import "LNTest.h"

@interface NativeDemoUITests : XCTestCase
@property (nonatomic, strong) XCUIApplication *app;
/// Set by a test that must run to its last line (one with expected failures: an expected failure would
/// stop it early if it did not continue after failures); `tearDown` fails it if it did not get there.
@property (nonatomic) BOOL mustFinish;
@property (nonatomic) BOOL finished;
@end

@implementation NativeDemoUITests

- (void)setUp {
    self.continueAfterFailure = NO;
    LNAppearTimeout = 20;
    LNEnabledTimeout = 15;
    self.app = [XCUIApplication new];
    [self.app launch];
}

- (void)tearDown {
    if (self.mustFinish) XCTAssertTrue(self.finished, @"the test did not run to its end");
}

/// A tab by its title: a tab bar button on iOS, the sidebar's item under Mac Catalyst.
- (BOOL)openTab:(NSString *)title {
    NSPredicate *named = [NSPredicate predicateWithFormat:@"label == %@ AND (elementType == %d OR elementType == %d)",
                          title, XCUIElementTypeButton, XCUIElementTypeCell];
    XCUIElement *tab = [[self.app descendantsMatchingType:XCUIElementTypeAny] matchingPredicate:named].firstMatch;
    if (![tab waitForExistenceWithTimeout:LNAppearTimeout]) { LNFail(@__FILE__, __LINE__, [title stringByAppendingString:@" tab missing"]); return NO; }
#if TARGET_OS_MACCATALYST
    [tab click];
#else
    [tab tap];
#endif
    return YES;
}

- (void)testTapCountsInLean {
    if (!LNWait(self.app, @"count")) return;
    XCTAssertEqualObjects(LNText(LNElement(self.app, @"count")), @"Count: 0");
    if (!LNTap(self.app, @"inc") || !LNTap(self.app, @"inc")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(LNElement(self.app, @"count")) isEqualToString:@"Count: 2"]; }),
                  @"the count is %@", LNText(LNElement(self.app, @"count")));
}

- (void)testTypingReplacesText {
    if (!LNType(self.app, @"name", @"Ada")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(LNElement(self.app, @"greeting")) isEqualToString:@"Hello, Ada"]; }),
                  @"greeting: %@", LNText(LNElement(self.app, @"greeting")));
    // a second LNType replaces, it does not append
    if (!LNType(self.app, @"name", @"Grace Hopper")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(LNElement(self.app, @"greeting")) isEqualToString:@"Hello, Grace Hopper"]; }),
                  @"greeting: %@", LNText(LNElement(self.app, @"greeting")));
    // and an empty replacement clears it
    if (!LNType(self.app, @"name", @"")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(LNElement(self.app, @"greeting")) isEqualToString:@"Nobody yet"]; }),
                  @"greeting: %@", LNText(LNElement(self.app, @"greeting")));
}

- (void)testDisabledControl {
    // `Start` has an action until the ticker runs; then the view gives it none and the shell disables it
    if (!LNTap(self.app, @"startTicks")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return !LNElement(self.app, @"startTicks").isEnabled; }), @"Start stays enabled");
    XCTAssertTrue(LNExpectDisabled(self.app, @"startTicks"));
}

- (void)testFailedPreconditionsStopTheAction {
    // expected failures are failures: without this the first would end the test
    self.continueAfterFailure = YES;
    self.mustFinish = YES;
    LNAppearTimeout = 1; LNEnabledTimeout = 1;
    // a missing control: a failure, NO, and nothing tapped
    __block BOOL tapped = YES;
    XCTExpectFailureInBlock(@"there is no such control", ^{ tapped = LNTap(self.app, @"noSuchControl"); });
    XCTAssertFalse(tapped);
    __block BOOL typed = YES;
    XCTExpectFailureInBlock(@"there is no such field", ^{ typed = LNType(self.app, @"noSuchField", @"x"); });
    XCTAssertFalse(typed);
    XCTAssertTrue(LNExpectMissing(self.app, @"noSuchControl", 1));
    // a disabled control: a failure, NO, and the tap does not happen (the count would not change anyway, so
    // check the kit's answer and that the control is still the disabled one)
    if (!LNTap(self.app, @"startTicks")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return !LNElement(self.app, @"startTicks").isEnabled; }));
    XCTExpectFailureInBlock(@"Start is disabled while ticking", ^{ tapped = LNTap(self.app, @"startTicks"); });
    XCTAssertFalse(tapped);
    // expecting an enabled control to be disabled is a failure too
    __block BOOL disabled = YES;
    XCTExpectFailureInBlock(@"+1 is enabled", ^{ disabled = LNExpectDisabled(self.app, @"inc"); });
    XCTAssertFalse(disabled);
    // the count never moved: no failed action tapped something else
    XCTAssertEqualObjects(LNText(LNElement(self.app, @"count")), @"Count: 0");
    self.finished = YES;
}

// Not on a Mac: a row is swiped there with two fingers on a trackpad, which XCTest does not have. Left out and
// not skipped: the evidence of a run counts a skipped test as one that did not pass.
#if !TARGET_OS_MACCATALYST
- (void)testSwipingARowDoesItsAction {
    if (![self openTab:@"Widgets"]) return;
    XCUIElement *row = LNElement(self.app, @"swipeRow"), *value = LNElement(self.app, @"swipedValue");
    XCTAssertTrue(LNScrollTo(self.app, row), @"the swipe row cannot be scrolled into view");
    XCTAssertEqualObjects(LNText(value), @"Nothing yet");
    // a swipe action is not drawn in its row
    XCTAssertFalse(LNElement(self.app, @"swipe-archive").exists, @"the Archive button is drawn in the row");
    XCTAssertFalse(LNElement(self.app, @"swipe-flag").exists, @"the Flag button is drawn in the row");
    // from the trailing edge: Archive and Delete, and not the disabled one
    NSString *why = LNSwipeAction(self.app, row, @"the swipe row", YES, @"Delete");
    XCTAssertNil(why, @"%@", why);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(value) isEqualToString:@"Deleted"]; }), @"after Delete: %@", LNText(value));
    XCTAssertFalse(self.app.buttons[@"Never"].exists, @"a disabled button is offered as a swipe action");
    why = LNSwipeAction(self.app, row, @"the swipe row", YES, @"Archive");
    XCTAssertNil(why, @"%@", why);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(value) isEqualToString:@"Archived"]; }), @"after Archive: %@", LNText(value));
    // and from the leading edge
    why = LNSwipeAction(self.app, row, @"the swipe row", NO, @"Flag");
    XCTAssertNil(why, @"%@", why);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(value) isEqualToString:@"Flagged"]; }), @"after Flag: %@", LNText(value));
}
#endif

/// A row's context menu (`decor.menu`): a long press on a phone, a right click on a Mac. Its items are the row's
/// buttons, which are not drawn in the row; a disabled one is there and greyed.
- (void)testARowsMenuDoesItsActions {
    if (![self openTab:@"Widgets"]) return;
    XCUIElement *row = LNElement(self.app, @"swipeRow"), *value = LNElement(self.app, @"swipedValue");
    XCTAssertTrue(LNScrollTo(self.app, row), @"the row cannot be scrolled into view");
    XCTAssertEqualObjects(LNText(value), @"Nothing yet");
    // a menu's item is not drawn in its row
    XCTAssertFalse(LNElement(self.app, @"menu-unread").exists, @"Mark unread is drawn in the row");
    NSString *why = LNOpenMenu(self.app, row, @"the row", @"Mark unread");
    XCTAssertNil(why, @"%@", why);
    if (why) return;
    // the swipe actions that are in the menu too, the one that is only a swipe action not, and the disabled one greyed
    XCTAssertTrue(LNMenuItem(self.app, @"Archive").exists && LNMenuItem(self.app, @"Delete").exists, @"the menu lacks Archive or Delete");
    XCTAssertFalse(LNMenuItem(self.app, @"Flag").exists, @"a swipe action that is no menu item is in the menu");
    XCTAssertTrue(LNMenuItem(self.app, @"Locked").exists, @"the disabled item is not in the menu");
    XCTAssertFalse(LNMenuItem(self.app, @"Locked").enabled, @"the disabled item is enabled");
#if TARGET_OS_MACCATALYST
    [LNMenuItem(self.app, @"Mark unread") click];
#else
    [LNMenuItem(self.app, @"Mark unread") tap];
#endif
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(value) isEqualToString:@"Marked unread"]; }), @"after Mark unread: %@", LNText(value));
    why = LNMenuAction(self.app, row, @"the row", @"Delete");
    XCTAssertNil(why, @"%@", why);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(value) isEqualToString:@"Deleted"]; }), @"after Delete: %@", LNText(value));
}

/// A row's click with a modifier key held (`decor.pointer`): plain, the row's own click; with command or control,
/// or with shift, the button of the row that names the key, which is not drawn in the row.
- (void)testARowsClickWithAModifierKey {
    if (![self openTab:@"Widgets"]) return;
    XCUIElement *row = LNElement(self.app, @"pickRow"), *value = LNElement(self.app, @"swipedValue");
    XCTAssertTrue(LNScrollTo(self.app, row), @"the row cannot be scrolled into view");
    XCTAssertFalse(LNElement(self.app, @"pick-one").exists || LNElement(self.app, @"pick-run").exists, @"a modifier's button is drawn in the row");
    void (^press)(void) = ^{
#if TARGET_OS_MACCATALYST
        [row click];
#else
        [row tap];
#endif
    };
    press();
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(value) isEqualToString:@"Opened"]; }), @"a plain click: %@", LNText(value));
    [XCUIElement performWithKeyModifiers:XCUIKeyModifierCommand block:press];
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(value) isEqualToString:@"Picked"]; }), @"a click with command held: %@", LNText(value));
    [XCUIElement performWithKeyModifiers:XCUIKeyModifierShift block:press];
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(value) isEqualToString:@"Picked to here"]; }), @"a click with shift held: %@", LNText(value));
    press();
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(value) isEqualToString:@"Opened"]; }), @"a plain click after them: %@", LNText(value));
    [XCUIElement performWithKeyModifiers:XCUIKeyModifierControl block:press];
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(value) isEqualToString:@"Picked"]; }), @"a click with control held: %@", LNText(value));
}

/// Keys (`decor.key`): a button's key is its click, in the page or in a bar, an input's puts the cursor in it
/// (here cmd-F, the system's Find), and cmd-[ goes back from a screen.
- (void)testKeysDoWhatTheirNodesDo {
    if (!LNWait(self.app, @"inc")) return;
    XCUIElement *count = LNElement(self.app, @"count");
    // the keys are commands of the main menu, which the system builds a moment after the first screen is drawn:
    // a key pressed before that is nobody's (seen on one CI Mac, twice, at this first press). So the first key
    // is pressed again until it is taken; a key is not kept, so one that is taken counts once
    for (int press = 0; press < 4 && ![LNText(count) isEqualToString:@"Count: 1"]; press++) {
        LNPressKey(self.app, @"k", XCUIKeyModifierCommand);
        LNPoll(3, 0.1, ^BOOL{ return ![LNText(count) isEqualToString:@"Count: 0"]; });
    }
    XCTAssertEqualObjects(LNText(count), @"Count: 1", @"after cmd-K; the keyboard is with: words %@, name %@",
                          [LNElement(self.app, @"words") valueForKey:@"hasKeyboardFocus"], [LNElement(self.app, @"name") valueForKey:@"hasKeyboardFocus"]);
    // the field has the cursor: what is typed next is its text (typing fails when nothing has the keyboard)
    LNPressKey(self.app, @"f", XCUIKeyModifierCommand);
    LNPoll(3, 0.1, ^BOOL{ return [[LNElement(self.app, @"name") valueForKey:@"hasKeyboardFocus"] boolValue]; });
    [self.app typeText:@"Ada"];
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(LNElement(self.app, @"greeting")) isEqualToString:@"Hello, Ada"]; }),
                  @"typed after cmd-F: %@", LNText(LNElement(self.app, @"greeting")));
    // a key with command is a key while a field is being typed in, and pressed once it counts once
    LNPressKey(self.app, @"k", XCUIKeyModifierCommand);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(count) isEqualToString:@"Count: 2"]; }), @"after cmd-K in the field: %@", LNText(count));
    XCTAssertFalse(LNPoll(1, 0.1, ^BOOL{ return ![LNText(count) isEqualToString:@"Count: 2"]; }), @"one press counted twice: %@", LNText(count));
    // in the columns: a bar's button has its key, and cmd-[ is the screen's back
    if (!LNTap(self.app, @"openColumns") || !LNWait(self.app, @"box-1")) return;
    BOOL wide = LNAppears(LNElement(self.app, @"columnItem"), 2);
    if (!LNTap(self.app, @"box-1") || !LNWait(self.app, @"item-2")) return;
    if (!LNTap(self.app, @"item-2") || !LNWait(self.app, @"columnItem")) return;
    LNPressKey(self.app, @"k", XCUIKeyModifierCommand);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(LNElement(self.app, @"columnCount")) isEqualToString:@"Count: 3"]; }),
                  @"after cmd-K in the column: %@", LNText(LNElement(self.app, @"columnCount")));
    if (!wide) {
        LNPressKey(self.app, @"[", XCUIKeyModifierCommand);
        XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return !LNElement(self.app, @"columnItem").exists; }), @"cmd-[ did not go back from the item");
        if (!LNWait(self.app, @"item-0")) return;
        LNPressKey(self.app, @"[", XCUIKeyModifierCommand);
        XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return !LNElement(self.app, @"item-0").exists; }), @"cmd-[ did not go back from the list");
    }
    if (!LNTap(self.app, @"closeColumns") || !LNWait(self.app, @"count")) return;
    XCTAssertEqualObjects(LNText(count), @"Count: 3");
}

/// Several keys on one node (`decor.keys`): +1 (↓) has ↓ (`decor.key`), J, cmd-J and !, each its own command that
/// counts one. While the name field is being typed in, J and ! (no command, no control) are the field's text and
/// count nothing, and cmd-J still counts.
- (void)testANodeWithSeveralKeys {
    if (!LNWait(self.app, @"incDown")) return;
    XCUIElement *count = LNElement(self.app, @"count");
    // the main menu, which holds the keys, is built a moment after the first screen (testKeysDoWhatTheirNodesDo):
    // the first key is pressed again until it is taken
    for (int press = 0; press < 4 && ![LNText(count) isEqualToString:@"Count: 1"]; press++) {
        if (press > 0) NSLog(@"several keys: j pressed again (%d), count still %@", press, LNText(count));
        LNPressKey(self.app, @"j", 0);
        LNPoll(3, 0.1, ^BOOL{ return ![LNText(count) isEqualToString:@"Count: 0"]; });
    }
    XCTAssertEqualObjects(LNText(count), @"Count: 1", @"after J");
    LNPressKey(self.app, @"j", XCUIKeyModifierCommand);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(count) isEqualToString:@"Count: 2"]; }), @"after cmd-J: %@", LNText(count));
    LNPressKey(self.app, XCUIKeyboardKeyDownArrow, 0);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(count) isEqualToString:@"Count: 3"]; }), @"after ↓: %@", LNText(count));
    // `!` is a character typed with shift (shift-1 on a US keyboard): the key written `!` is that press, whether
    // the character or its keys are pressed
    LNPressKey(self.app, @"!", 0);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(count) isEqualToString:@"Count: 4"]; }), @"after !: %@", LNText(count));
    LNPressKey(self.app, @"1", XCUIKeyModifierShift);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(count) isEqualToString:@"Count: 5"]; }), @"after shift-1: %@", LNText(count));
    // the field has the cursor: J is its text, not a key
    LNPressKey(self.app, @"f", XCUIKeyModifierCommand);
    XCTAssertTrue(LNPoll(3, 0.1, ^BOOL{ return [[LNElement(self.app, @"name") valueForKey:@"hasKeyboardFocus"] boolValue]; }),
                  @"cmd-F did not put the cursor in the name field");
    LNPressKey(self.app, @"j", 0);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(LNElement(self.app, @"greeting")) isEqualToString:@"Hello, j"]; }),
                  @"J typed in the field: %@", LNText(LNElement(self.app, @"greeting")));
    XCTAssertFalse(LNPoll(1, 0.1, ^BOOL{ return ![LNText(count) isEqualToString:@"Count: 5"]; }), @"J counted while the field was typed in: %@", LNText(count));
    // shift is neither command nor control: ! is text too. The on-screen keyboard goes away as this key is pressed, and
    // on a CI simulator the key was twice nobody's: neither typed nor counted. So it is pressed again while nothing has
    // changed; one that is typed or counted is pressed once, and one that never arrives still fails here
    BOOL (^untouched)(void) = ^BOOL{
        return [LNText(LNElement(self.app, @"greeting")) isEqualToString:@"Hello, j"] && [LNText(count) isEqualToString:@"Count: 5"];
    };
    for (int press = 0; press < 3 && untouched(); press++) {
        if (press > 0) NSLog(@"several keys: ! pressed again (%d), neither typed nor counted", press);
        LNPressKey(self.app, @"!", 0);
        LNPoll(5, 0.1, ^BOOL{ return !untouched(); });
    }
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(LNElement(self.app, @"greeting")) isEqualToString:@"Hello, j!"]; }),
                  @"! typed in the field: %@", LNText(LNElement(self.app, @"greeting")));
    XCTAssertFalse(LNPoll(1, 0.1, ^BOOL{ return ![LNText(count) isEqualToString:@"Count: 5"]; }), @"! counted while the field was typed in: %@", LNText(count));
    // with command it is a key while the field is typed in
    LNPressKey(self.app, @"j", XCUIKeyModifierCommand);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(count) isEqualToString:@"Count: 6"]; }), @"after cmd-J in the field: %@", LNText(count));
    XCTAssertEqualObjects(LNText(LNElement(self.app, @"greeting")), @"Hello, j!", @"cmd-J was typed in the field");
}

/// Keys typed with shift on a hardware keyboard: `Html.key "#"` is what types # (Shift-3 on the simulator's US
/// keyboard), however it is sent; `Html.key "G"` is Shift-G, and plain G is `Html.key "g"`, another key;
/// `Html.key "shift+4"` is the 4 key with shift, which is also what types $ there; `Html.key "cmd+J"` is
/// cmd-shift-J. A number without shift, and cmd-J (+1 (↓)'s, `decor.keys`), are none of them.
- (void)testShiftedKeysMatchTheirNodes {
    if (!LNWait(self.app, @"keyed")) return;
    XCUIElement *keyed = LNElement(self.app, @"keyed");
    XCTAssertEqualObjects(LNText(keyed), @"Keys: none yet");
    // the main menu, whose commands the keys are, is built a moment after the first screen (see
    // testKeysDoWhatTheirNodesDo): the first key is pressed again until it is taken
    for (int press = 0; press < 4 && ![LNText(keyed) isEqualToString:@"Keys: #"]; press++) {
        LNPressKey(self.app, @"#", 0);
        LNPoll(3, 0.1, ^BOOL{ return ![LNText(keyed) isEqualToString:@"Keys: none yet"]; });
    }
    XCTAssertEqualObjects(LNText(keyed), @"Keys: #", @"after # (typed as Shift-3)");
    // each press, and what the row reads after it
    NSArray<NSArray *> *presses = @[
        @[@"3", @(XCUIKeyModifierShift), @"Keys: # #"],          // Shift-3 itself
        @[@"G", @(XCUIKeyModifierNone), @"Keys: # # G"],         // a capital (sent as Shift-G)
        @[@"g", @(XCUIKeyModifierShift), @"Keys: # # G G"],      // Shift-G itself
        @[@"g", @(XCUIKeyModifierNone), @"Keys: # # G G g"],     // G alone: g's key, not G's
        @[@"4", @(XCUIKeyModifierShift), @"Keys: # # G G g $"],   // Shift-4: shift+4's key
        @[@"$", @(XCUIKeyModifierNone), @"Keys: # # G G g $ $"],  // $ (typed as Shift-4): the same key
        @[@"j", @(XCUIKeyModifierCommand | XCUIKeyModifierShift), @"Keys: # # G G g $ $ ⌘J"],  // cmd-shift-J
        @[@"J", @(XCUIKeyModifierCommand), @"Keys: # # G G g $ $ ⌘J ⌘J"],                      // cmd and a capital J
    ];
    for (NSArray *p in presses) {
        LNPressKey(self.app, p[0], [p[1] unsignedIntegerValue]);
        XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(keyed) isEqualToString:p[2]]; }),
                      @"after %@ with modifier flags %@: %@, not %@", p[0], p[1], LNText(keyed), p[2]);
    }
    // 3 and 4 without shift, and cmd-J without it (+1 (↓)'s), are none of this row's keys
    NSArray<NSArray *> *none = @[@[@"3", @(XCUIKeyModifierNone)], @[@"4", @(XCUIKeyModifierNone)], @[@"j", @(XCUIKeyModifierCommand)]];
    for (NSArray *p in none) {
        LNPressKey(self.app, p[0], [p[1] unsignedIntegerValue]);
        XCTAssertFalse(LNPoll(1, 0.1, ^BOOL{ return ![LNText(keyed) isEqualToString:@"Keys: # # G G g $ $ ⌘J ⌘J"]; }),
                       @"%@ with modifier flags %@ was a key: %@", p[0], p[1], LNText(keyed));
    }
}

/// A text that can be selected (`decor.selectable`): a double click picks a word, the system's own menu on it
/// copies it, and a key with no command is still the app's while that text has the keyboard (nothing is typed
/// in it). The text reads as it did when it was a label.
- (void)testASelectableTextIsSelectedCopiedAndLeavesTheKeys {
    if (!LNWait(self.app, @"words")) return;
    XCUIElement *words = LNElement(self.app, @"words");
    XCTAssertEqualObjects(LNText(words), @"Select these words.");
    // the system's Copy, wherever the platform puts it: an item of the menu a right click opens on a Mac, of
    // the bar a double tap brings on a phone
    XCUIElement *(^copy)(void) = ^XCUIElement *{
        NSPredicate *named = [NSPredicate predicateWithFormat:@"label == 'Copy' OR title == 'Copy'"];
        for (XCUIElementQuery *q in @[self.app.menuItems, self.app.buttons, self.app.staticTexts])
            for (XCUIElement *e in [q matchingPredicate:named].allElementsBoundByIndex) if (e.exists && e.hittable) return e;
        return nil;
    };
    // on its first word: the text is as wide as the screen, and its middle may be past the words' end
    XCUICoordinate *word1 = [[words coordinateWithNormalizedOffset:CGVectorMake(0, 0.5)] coordinateWithOffset:CGVectorMake(24, 0)];
#if TARGET_OS_MACCATALYST
    [word1 doubleClick];
    [word1 rightClick];
#else
    [word1 doubleTap];
#endif
    XCTAssertTrue(LNPoll(5, 0.2, ^BOOL{ return copy() != nil; }), @"a selected word brought no menu with Copy");
#if TARGET_OS_MACCATALYST
    [copy() click];
#else
    [copy() tap];
#endif
    // what was copied is a word of the text, not the whole of it and not nothing
    if (!LNTap(self.app, @"readClipboard")) return;
    XCUIElement *pasted = LNElement(self.app, @"pasted");
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(pasted) hasPrefix:@"Copied: "]; }), @"after Copy the clipboard read: %@", LNText(pasted));
    NSString *word = [LNText(pasted) substringFromIndex:[@"Copied: " length]];
    BOOL oneWord = [word isEqualToString:@"Select"] || [word isEqualToString:@"these"] || [word isEqualToString:@"words"];
    XCTAssertTrue(oneWord, @"what was copied is not one word of the text: %@", word);
    // the text has the keyboard now, and ↓ is still +1's key
    XCUIElement *count = LNElement(self.app, @"count");
    NSString *before = LNText(count);
#if TARGET_OS_MACCATALYST
    [word1 doubleClick];
#else
    [word1 doubleTap];
#endif
    LNPressKey(self.app, XCUIKeyboardKeyDownArrow, 0);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return ![LNText(count) isEqualToString:before]; }), @"with a word selected, ↓ was not the app's key: %@", LNText(count));
}

/// A field that takes the keyboard when it appears (`decor.autofocus`): the command bar's field has it as its sheet
/// opens, with no tap, and keeps it while it is typed in (a new tree for each key, the field still marked). Once
/// the person moves to the other field, a new tree that changes the command field (Clear) leaves the keyboard
/// where it is. A tree that moves the mark to the other field (Move mark) gives that field the keyboard: newly
/// marked, it appears. Closed and opened again with the mark still there, the sheet's second field has the
/// keyboard and its first does not: a new appearance, and the mark's doing, not the platform's first field. The
/// mark moved back gives the command field, marked again, the keyboard again.
- (void)testAnAutofocusFieldTakesTheKeyboardWhenItAppears {
    if (![self openTab:@"Widgets"]) return;
    BOOL (^focused)(NSString *) = ^BOOL(NSString *identifier) {
        return [[LNElement(self.app, identifier) valueForKey:@"hasKeyboardFocus"] boolValue];
    };
    if (!LNTap(self.app, @"openCommands") || !LNWait(self.app, @"command")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return focused(@"command"); }), @"the command field did not take the keyboard as its sheet opened");
    XCTAssertFalse(focused(@"commandElsewhere"), @"the field that is not marked has the keyboard as the sheet opened");
    // typed with no tap: the keys are the field's, and the trees they make keep the keyboard there. A person types
    // once the keyboard is up: on a phone the test waits for it too. On a fresh hosted simulator this is the run's
    // first keyboard, and keys typed while it was still coming were nobody's: the field had the keyboard (above),
    // and the text stayed empty. So the word is typed again while the field is still empty; a key is not kept, so
    // a word that is taken is typed once, and a field that never takes typing still fails here
    XCUIElement *echo = LNElement(self.app, @"commandEcho"), *command = LNElement(self.app, @"command");
#if !TARGET_OS_MACCATALYST
    BOOL keyboard = LNPoll(10, 0.2, ^BOOL{ return self.app.keyboards.count > 0; });
    NSLog(@"autofocus: the on-screen keyboard is %@ before typing", keyboard ? @"up" : @"not up (a hardware keyboard?)");
#endif
    BOOL (^empty)(void) = ^BOOL{
        NSString *text = LNText(command);
        return [LNText(echo) isEqualToString:@"No command yet"] && (text.length == 0 || [text isEqualToString:@"Type a command"]);
    };
    for (int typed = 0; typed < 3 && empty(); typed++) {
        if (typed > 0) NSLog(@"autofocus: typed again (%d), the field still empty and %@ the keyboard", typed, focused(@"command") ? @"with" : @"without");
        [self.app typeText:@"arch"];
        LNPoll(3, 0.1, ^BOOL{ return !empty(); });
    }
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(echo) isEqualToString:@"Command: arch"]; }), @"typed into the sheet: %@", LNText(echo));
    XCTAssertTrue(focused(@"command"), @"the command field lost the keyboard while it was typed in");
    // the person moves to the other field and types there; Clear makes a tree that changes the command field
    XCTAssertNil(LNTapElement(self.app, LNElement(self.app, @"commandElsewhere"), @"the Elsewhere field"));
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return focused(@"commandElsewhere"); }), @"a tap on the Elsewhere field did not give it the keyboard");
    [self.app typeText:@"x"];
    if (!LNTap(self.app, @"clearCommand")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(echo) isEqualToString:@"No command yet"]; }), @"after Clear: %@", LNText(echo));
    XCTAssertFalse(LNPoll(1.5, 0.1, ^BOOL{ return focused(@"command"); }), @"a new tree took the keyboard back to the command field");
    XCTAssertTrue(focused(@"commandElsewhere"), @"the Elsewhere field lost the keyboard to a new tree");
    // back in the command field, then the mark moves to the Elsewhere field: newly marked, it takes the keyboard
    XCTAssertNil(LNTapElement(self.app, LNElement(self.app, @"command"), @"the Command field"));
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return focused(@"command"); }), @"a tap on the Command field did not give it the keyboard");
    if (!LNTap(self.app, @"moveMark")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return focused(@"commandElsewhere"); }), @"the Elsewhere field, newly marked, did not take the keyboard");
    XCTAssertFalse(LNPoll(1.5, 0.1, ^BOOL{ return focused(@"command"); }), @"the command field took the keyboard back once it was no longer marked");
    // closed and opened again, the mark still on the Elsewhere field: it appears again and takes the keyboard, and
    // the command field, the sheet's first, does not
    if (!LNTap(self.app, @"closeCommands")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return !LNElement(self.app, @"command").exists; }), @"the command bar did not close");
    if (!LNTap(self.app, @"openCommands") || !LNWait(self.app, @"commandElsewhere")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return focused(@"commandElsewhere"); }), @"the marked Elsewhere field did not take the keyboard when the sheet opened again");
    XCTAssertFalse(focused(@"command"), @"the command field, not marked, has the keyboard as the sheet opened again");
    // the mark back on the command field: unmarked a moment ago, marked again, it takes the keyboard again
    if (!LNTap(self.app, @"moveMark")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return focused(@"command"); }), @"the command field, marked again, did not take the keyboard");
}

/// Keys over a field (`decor.overField`): in the command keys' bar, ↓, ↑ and return are its buttons' while its field
/// keeps the keyboard, and every other key is still typed into the field.
- (void)testKeysClaimedOverAFieldReachTheirNodes {
    if (!LNTap(self.app, @"openKeyBar") || !LNWait(self.app, @"keyCommand")) return;
    XCUIElement *field = LNElement(self.app, @"keyCommand"), *chosen = LNElement(self.app, @"chosen"), *ran = LNElement(self.app, @"ran");
    XCTAssertEqualObjects(LNText(chosen), @"Archive");
#if TARGET_OS_MACCATALYST
    [field click];
#else
    [field tap];
#endif
    BOOL (^focused)(void) = ^BOOL{ return [[field valueForKey:@"hasKeyboardFocus"] boolValue]; };
    XCTAssertTrue(LNPoll(5, 0.1, focused), @"the command keys' field did not take the keyboard");
    // the keys are commands of the main menu, built a moment after the sheet is drawn (see
    // testKeysDoWhatTheirNodesDo): the first ↓ is pressed again until it is taken, and taken it moves the choice once
    for (int press = 0; press < 4 && [LNText(chosen) isEqualToString:@"Archive"]; press++) {
        LNPressKey(self.app, XCUIKeyboardKeyDownArrow, 0);
        LNPoll(3, 0.1, ^BOOL{ return ![LNText(chosen) isEqualToString:@"Archive"]; });
    }
    XCTAssertEqualObjects(LNText(chosen), @"Snooze", @"after ↓ in the field");
    LNPressKey(self.app, XCUIKeyboardKeyDownArrow, 0);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(chosen) isEqualToString:@"Reply"]; }), @"after a second ↓: %@", LNText(chosen));
    LNPressKey(self.app, XCUIKeyboardKeyUpArrow, 0);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(chosen) isEqualToString:@"Snooze"]; }), @"after ↑: %@", LNText(chosen));
    LNPressKey(self.app, XCUIKeyboardKeyReturn, 0);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(ran) isEqualToString:@"Snooze"]; }), @"after return: %@", LNText(ran));
    XCTAssertTrue(focused(), @"the field lost the keyboard to ↑, ↓ or return");
    // a key no node claims is typed into the field, which filters the commands; return runs the one left
    [self.app typeText:@"r"];
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(field) isEqualToString:@"r"]; }), @"typed r: the field reads %@", LNText(field));
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(chosen) isEqualToString:@"Reply"]; }), @"after r: %@", LNText(chosen));
    LNPressKey(self.app, XCUIKeyboardKeyReturn, 0);
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(ran) isEqualToString:@"Reply"]; }), @"return after r: %@", LNText(ran));
    XCTAssertTrue(focused(), @"the field lost the keyboard to return");
    XCTAssertEqualObjects(LNText(field), @"r", @"return or the arrows changed the field's text");
    // the claimed ↑ is the node's only: the field does not also take it (its ↑ would put the cursor at the start,
    // and the next letter there)
    [self.app typeText:@"e"];
    LNPressKey(self.app, XCUIKeyboardKeyUpArrow, 0);
    [self.app typeText:@"p"];
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(field) isEqualToString:@"rep"]; }), @"r, e, ↑, p: the field reads %@", LNText(field));
    XCTAssertEqualObjects(LNText(chosen), @"Reply");
    if (!LNTap(self.app, @"closeKeyBar")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return !chosen.exists; }), @"the command keys' bar did not close");
    // none of those keys was +1's ↓ (a key reaches what is on top)
    XCUIElement *count = LNElement(self.app, @"count");
    XCTAssertEqualObjects(LNText(count), @"Count: 0");
    // a key no node claims over a field is the field's: +1's plain ↓ counts with no field typed in, and not
    // while one is. The menu is built again once the sheet is gone, so the first ↓ is pressed until it is taken
    for (int press = 0; press < 4 && [LNText(count) isEqualToString:@"Count: 0"]; press++) {
        LNPressKey(self.app, XCUIKeyboardKeyDownArrow, 0);
        LNPoll(3, 0.1, ^BOOL{ return ![LNText(count) isEqualToString:@"Count: 0"]; });
    }
    XCTAssertEqualObjects(LNText(count), @"Count: 1", @"↓ with no field typed in");
    XCUIElement *name = LNElement(self.app, @"name");
#if TARGET_OS_MACCATALYST
    [name click];
#else
    [name tap];
#endif
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [[name valueForKey:@"hasKeyboardFocus"] boolValue]; }), @"the name field did not take the keyboard");
    LNPressKey(self.app, XCUIKeyboardKeyDownArrow, 0);
    XCTAssertFalse(LNPoll(1, 0.1, ^BOOL{ return ![LNText(count) isEqualToString:@"Count: 1"]; }), @"a plain ↓ was +1's over the name field: %@", LNText(count));
}

/// The columns (`Html.split`): side by side in a wide window (a Mac, an iPad), one at a time in a narrow one (a
/// phone), where a choice shows the next column and going back from one is its screen's own `onBack`.
- (void)testColumnsSideBySideOrOneAtATime {
    if (!LNTap(self.app, @"openColumns") || !LNWait(self.app, @"box-1")) return;
    // a wide window has the sidebar, the list and the item at once; a narrow one has the sidebar alone
    BOOL wide = LNAppears(LNElement(self.app, @"columnItem"), 2);
    if (!wide) XCTAssertFalse(LNElement(self.app, @"item-0").exists, @"a narrow window shows the list beside the sidebar");
    if (!LNTap(self.app, @"box-1") || !LNWait(self.app, @"item-2")) return;
    if (!LNTap(self.app, @"item-2") || !LNWait(self.app, @"columnItem")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(LNElement(self.app, @"columnItem")) isEqualToString:@"Archive item 3"]; }),
                  @"the item's column: %@", LNText(LNElement(self.app, @"columnItem")));
    // a button in a column's bar is that screen's
    if (!LNTap(self.app, @"columnInc")) return;
    XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return [LNText(LNElement(self.app, @"columnCount")) isEqualToString:@"Count: 1"]; }),
                  @"the count in the column: %@", LNText(LNElement(self.app, @"columnCount")));
    if (wide) {
        XCTAssertTrue(LNElement(self.app, @"box-1").exists && LNElement(self.app, @"item-0").exists, @"a wide window lost a column");
        // the chosen rows read as selected
        XCTAssertTrue(LNElement(self.app, @"box-1").selected, @"the chosen box is not selected");
        XCTAssertFalse(LNElement(self.app, @"box-0").selected, @"the other box is selected");
        XCTAssertTrue(LNElement(self.app, @"item-2").selected, @"the chosen item is not selected");
    } else {
        // back from the item is the list, and back from the list is the sidebar
        XCTAssertNil(LNTapElement(self.app, self.app.navigationBars.buttons.firstMatch, @"Back (from the item)"));
        if (!LNWait(self.app, @"item-0")) return;
        XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return !LNElement(self.app, @"columnItem").exists; }), @"the item is still up after going back");
        XCTAssertNil(LNTapElement(self.app, self.app.navigationBars.buttons.firstMatch, @"Back (from the list)"));
        if (!LNWait(self.app, @"box-0")) return;
        XCTAssertTrue(LNPoll(5, 0.1, ^BOOL{ return !LNElement(self.app, @"item-0").exists; }), @"the list is still up after going back");
    }
    // and the tabs again, with what the column's button counted
    if (!LNTap(self.app, @"closeColumns") || !LNWait(self.app, @"count")) return;
    XCTAssertEqualObjects(LNText(LNElement(self.app, @"count")), @"Count: 1");
}

/// What a list's rows are seen in: the window, less the bars over it (a navigation bar, a toolbar, a tab bar; not
/// one as tall as the window, which iOS 26 reports for the containers of hidden ones). The bars stay put while
/// a list scrolls, so they are read once.
typedef struct { CGRect window; CGRect bars[16]; NSUInteger count; } NDView;

static NDView NDViewOf(XCUIApplication *app) {
    NDView v = {app.windows.firstMatch.frame, {}, 0};
    for (XCUIElementQuery *bars in @[app.navigationBars, app.toolbars, app.tabBars])
        for (XCUIElement *bar in bars.allElementsBoundByIndex)
            if (v.count < 16 && bar.exists && bar.frame.size.height < v.window.size.height / 2) v.bars[v.count++] = bar.frame;
    return v;
}

/// Whether the whole of `frame` is seen: inside the window less `bottom` points (the home indicator's room, where
/// a list's last row is not taken to be in view), and under no bar.
static BOOL NDSeen(NDView v, CGRect frame, CGFloat bottom) {
    CGRect window = v.window;
    window.size.height -= bottom;
    if (CGRectIsEmpty(frame) || !CGRectContainsRect(window, frame)) return NO;
    for (NSUInteger i = 0; i < v.count; i++) if (CGRectIntersectsRect(CGRectInset(v.bars[i], 0, 0.5), frame)) return NO;
    return YES;
}

/// The person scrolls the list `row` is in, not the app: a third of the window further down (`direction` 1) or up
/// (-1). A drag over the list held at its end, so it does not coast; the scroll wheel on a Mac.
static void NDScrollBy(XCUIApplication *app, XCUIElement *row, int direction) {
    XCUIElement *window = app.windows.firstMatch;
    CGRect w = window.frame, r = row.frame;
    CGFloat third = w.size.height / 3;
    // over the row's column, in the window's middle
    XCUICoordinate *from = [[window coordinateWithNormalizedOffset:CGVectorMake(0, 0)]
                            coordinateWithOffset:CGVectorMake(CGRectGetMidX(r) - w.origin.x, w.size.height / 2)];
#if TARGET_OS_MACCATALYST
    [from scrollByDeltaX:0 deltaY:-direction * third];
#else
    XCUICoordinate *to = [from coordinateWithOffset:CGVectorMake(0, -direction * third)];
    [from pressForDuration:0.05 thenDragToCoordinate:to withVelocity:XCUIGestureVelocitySlow thenHoldForDuration:0.3];
#endif
}

/// Whether `e` stops moving: the same frame twice, a fifth of a second apart.
static BOOL NDSettled(XCUIElement *e) {
    __block CGRect last = e.frame;
    return LNPoll(5, 0.2, ^BOOL{
        CGRect now = e.frame;
        BOOL same = CGRectEqualToRect(now, last);
        last = now;
        return same;
    });
}

/// A list's chosen row (`Html.chosen`) is scrolled into view when the app chooses another, by as little as it takes:
/// not at all while the row chosen is in view, about a row for the first one below the fold, then to the end of the
/// list and back to its top; a row chosen just past either edge after the person scrolled is brought to that edge,
/// no further, and a row that stays chosen is left where the person scrolled it. The item list's keys choose
/// without a touch: ↓ and ↑ the next and the previous item, cmd-↓ and cmd-↑ the last and the first (native-demo's
/// 40 items are more than a window shows).
- (void)testTheChosenRowIsScrolledIntoView {
    if (!LNTap(self.app, @"openColumns")) return;
    // a wide window has the list already (an iPad held upright shows it and the item, the sidebar hidden); a narrow
    // one shows it once a box is chosen
    if (!LNAppears(LNElement(self.app, @"item-0"), 3) && (!LNTap(self.app, @"box-0") || !LNWait(self.app, @"item-0"))) return;
    XCUIElement *(^item)(NSUInteger) = ^XCUIElement *(NSUInteger i) {
        return LNElement(self.app, [NSString stringWithFormat:@"item-%lu", (unsigned long)i]);
    };
    BOOL (^chosen)(NSUInteger) = ^BOOL(NSUInteger i) { return LNPoll(5, 0.1, ^BOOL{ return item(i).selected; }); };
    NDView view = NDViewOf(self.app);
    // seen wholly, and nothing over its middle
    BOOL (^seen)(NSUInteger) = ^BOOL(NSUInteger i) {
        return LNPoll(5, 0.2, ^BOOL{ return NDSeen(view, item(i).frame, 0) && item(i).hittable; });
    };
    XCTAssertTrue(chosen(0) && seen(0), @"the first item is not chosen and in view: %@", NSStringFromCGRect(item(0).frame));
    CGRect top = item(0).frame;
    CGFloat step = item(1).frame.origin.y - top.origin.y;
    // the keys are the main menu's commands, which the system builds again a moment after the columns came: ↓ is
    // pressed until it is taken (a key is not kept, so one taken counts once)
    BOOL taken = NO;
    for (int i = 0; i < 10 && !taken; i++) {
        LNPressKey(self.app, XCUIKeyboardKeyDownArrow, 0);
        taken = LNPoll(1, 0.1, ^BOOL{ return item(1).selected; });
    }
    if (!taken) { XCTFail(@"↓ never chose the second item"); return; }
    // ↓ item by item: the list stays put while the item chosen is in view (well above the window's bottom edge:
    // there either is right), and the first that is not is scrolled into view by about a row, not a page
    NSUInteger fold = 0;
    for (NSUInteger i = 2; i < 40 && !fold; i++) {
        CGRect before = item(i).frame;
        LNPressKey(self.app, XCUIKeyboardKeyDownArrow, 0);
        if (!chosen(i)) { XCTFail(@"↓ did not choose item-%lu", (unsigned long)i); return; }
        BOOL clear = NDSeen(view, before, 60);
        // the list is moved on the turn after the row is chosen: a moment is given to a move that should not come
        BOOL moved = LNPoll(clear ? 0.5 : NDSeen(view, before, 0) ? 1 : 5, 0.1, ^BOOL{ return !CGRectEqualToRect(item(0).frame, top); });
        if (!moved) {
            XCTAssertTrue(NDSeen(view, before, 0), @"item-%lu, chosen below the fold, was not scrolled into view: %@", (unsigned long)i,
                          NSStringFromCGRect(before));
            continue;
        }
        XCTAssertFalse(clear, @"the list moved for item-%lu, in view at %@: item-0 went from %@ to %@", (unsigned long)i,
                       NSStringFromCGRect(before), NSStringFromCGRect(top), NSStringFromCGRect(item(0).frame));
        fold = i;
    }
    if (!fold) { XCTFail(@"the window shows all 40 items"); return; }
    XCTAssertTrue(seen(fold), @"item-%lu, chosen, is not scrolled into view: %@", (unsigned long)fold, NSStringFromCGRect(item(fold).frame));
    CGFloat moved = top.origin.y - item(0).frame.origin.y;
    NSLog(@"chosen item-%lu, the first below the fold: the list moved %.1f points (a row is %.1f)", (unsigned long)fold, moved, step);
    XCTAssertTrue(moved > 0 && moved <= 2 * step, @"the list moved %.1f points for a row of %.1f", moved, step);
    // the last item, far below: in view
    LNPressKey(self.app, XCUIKeyboardKeyDownArrow, XCUIKeyModifierCommand);
    if (!chosen(39)) { XCTFail(@"cmd-↓ did not choose the last item"); return; }
    XCTAssertTrue(seen(39), @"the last item, chosen, is not scrolled into view: %@", NSStringFromCGRect(item(39).frame));
    CGRect end = item(39).frame;
    // the person scrolls back up, the last item still chosen: a new list that chooses it again (cmd-K counts in the
    // list's footer) leaves it where the person put it
    NDScrollBy(self.app, item(39), -1);
    if (!NDSettled(item(0))) { XCTFail(@"the list does not stop after a scroll"); return; }
    if (NDSeen(view, item(38).frame, 0)) { XCTFail(@"scrolling up left item-38 in view: %@", NSStringFromCGRect(item(38).frame)); return; }
    CGRect scrolled = item(0).frame;
    LNPressKey(self.app, @"k", XCUIKeyModifierCommand);
    XCUIElement *footer = self.app.staticTexts[@"40 items, count 1"];
    if (!LNAppears(footer, 5)) { XCTFail(@"cmd-K did not count in the list's footer"); return; }
    XCTAssertFalse(LNPoll(1.5, 0.1, ^BOOL{ return !CGRectEqualToRect(item(0).frame, scrolled); }),
                   @"the list moved for a row that stayed chosen: item-0 went from %@ to %@", NSStringFromCGRect(scrolled),
                   NSStringFromCGRect(item(0).frame));
    // the one above it, now below the fold: in view at the bottom, the last item left below (not the list's end)
    LNPressKey(self.app, XCUIKeyboardKeyUpArrow, 0);
    if (!chosen(38)) { XCTFail(@"↑ did not choose item-38"); return; }
    XCTAssertTrue(seen(38), @"item-38, chosen below the fold, is not scrolled into view: %@", NSStringFromCGRect(item(38).frame));
    XCTAssertTrue(CGRectGetMinY(item(39).frame) >= CGRectGetMinY(end) + step / 2,
                  @"the list went to its end for item-38: item-39 at %@, at the end %@", NSStringFromCGRect(item(39).frame), NSStringFromCGRect(end));
    // the one above that, in view already: no jump
    CGRect at = item(38).frame;
    LNPressKey(self.app, XCUIKeyboardKeyUpArrow, 0);
    if (!chosen(37)) { XCTFail(@"↑ did not choose item-37"); return; }
    XCTAssertFalse(LNPoll(0.5, 0.1, ^BOOL{ return !CGRectEqualToRect(item(38).frame, at); }), @"the list moved for an item in view: %@ then %@",
                   NSStringFromCGRect(at), NSStringFromCGRect(item(38).frame));
    // back to the first, far above
    LNPressKey(self.app, XCUIKeyboardKeyUpArrow, XCUIKeyModifierCommand);
    if (!chosen(0)) { XCTFail(@"cmd-↑ did not choose the first item"); return; }
    XCTAssertTrue(seen(0), @"the first item, chosen, is not scrolled into view: %@", NSStringFromCGRect(item(0).frame));
    // the third, then the person scrolls it away above; ↑ chooses the second, above the fold: in view at the top,
    // the first left above (not the list's top)
    LNPressKey(self.app, XCUIKeyboardKeyDownArrow, 0);
    if (!chosen(1)) { XCTFail(@"↓ did not choose item-1"); return; }
    LNPressKey(self.app, XCUIKeyboardKeyDownArrow, 0);
    if (!chosen(2)) { XCTFail(@"↓ did not choose item-2"); return; }
    if (!NDSettled(item(0))) { XCTFail(@"the list does not stop"); return; }
    NDScrollBy(self.app, item(2), 1);
    if (!NDSettled(item(0))) { XCTFail(@"the list does not stop after a scroll"); return; }
    if (NDSeen(view, item(1).frame, 0)) { XCTFail(@"scrolling down left item-1 in view: %@", NSStringFromCGRect(item(1).frame)); return; }
    LNPressKey(self.app, XCUIKeyboardKeyUpArrow, 0);
    if (!chosen(1)) { XCTFail(@"↑ did not choose item-1"); return; }
    XCTAssertTrue(seen(1), @"item-1, chosen above the fold, is not scrolled into view: %@", NSStringFromCGRect(item(1).frame));
    XCTAssertTrue(CGRectGetMinY(item(0).frame) <= CGRectGetMinY(top) - step / 2,
                  @"the list went to its top for item-1: item-0 at %@, at the top %@", NSStringFromCGRect(item(0).frame), NSStringFromCGRect(top));
}

/// A sheet's button that opens a screen: the sheet goes, the screen is pushed, and it stays. UIKit keeps a push
/// back while a sheet over the stack is on its way out, and the shell used to push the screen again for each view
/// that came meanwhile (here the answer of the TCP echo the button also starts), then read the first to land as a
/// pop the person made: the app was told to go back, and did, within a second.
- (void)testAScreenOpenedFromASheetStays {
    if (![self openTab:@"Widgets"]) return;
    XCUIElement *open = self.app.buttons[@"Open sheet"].firstMatch;
    XCTAssertTrue(LNScrollTo(self.app, open), @"Open sheet cannot be scrolled into view");
    XCTAssertNil(LNTapElement(self.app, open, @"Open sheet"));
    if (!LNTap(self.app, @"sheetPush") || !LNWait(self.app, @"pushedText")) return;
    // the view after the push has come: the echo's answer is the newest line of the log
    XCUIElement *pushed = LNElement(self.app, @"pushedText"), *log = LNElement(self.app, @"pushedLog");
    XCTAssertTrue(LNPoll(10, 0.1, ^BOOL{ return log.exists && [LNText(log) hasPrefix:@"TCP echo"]; }), @"the echo never answered");
    // three seconds on, the screen is still up: nothing told the app to go back
    [NSThread sleepForTimeInterval:3];
    XCTAssertTrue(LNPoll(2, 0.1, ^BOOL{ return pushed.exists && !open.exists; }), @"the screen opened from the sheet went back by itself");
    // and back from it, as a person goes, is the Widgets tab's own screen
    XCTAssertNil(LNTapElement(self.app, self.app.navigationBars.buttons.firstMatch, @"Back (from the pushed screen)"));
    XCTAssertTrue(LNPoll(10, 0.1, ^BOOL{ return open.exists && !pushed.exists; }), @"going back did not show the Widgets tab's screen");
}

- (void)testScrollingToTheLastProbe {
    if (![self openTab:@"Probes"]) return;
    // the last capability button (19 probes: probe-18) is below the fold on a phone: LNTap scrolls to it first
    if (!LNTap(self.app, @"probe-18")) return;
    NSPredicate *asked = [NSPredicate predicateWithFormat:@"label BEGINSWITH 'asking: Push complete' OR label BEGINSWITH 'Push complete'"];
    XCUIElement *logged = [[self.app descendantsMatchingType:XCUIElementTypeAny] matchingPredicate:asked].firstMatch;
    XCTAssertTrue([logged waitForExistenceWithTimeout:10], @"the probe's answer is not logged");
}

- (void)testScrollingToTheEndOfTheLog {
    // the Probes list made longer than any window (19 probes, then 10 log rows), its oldest row looked for from
    // the top: LNScrollTo drags on iOS and turns the scroll wheel under Mac Catalyst. That row starts out of
    // view, so this always scrolls; then back up to the first probe.
    if (![self openTab:@"Probes"]) return;
    if (!LNTap(self.app, @"probe-18")) return;
    for (int i = 0; i < 4; i++) if (!LNTap(self.app, @"probe-0")) return;
    NSPredicate *oldest = [NSPredicate predicateWithFormat:@"label BEGINSWITH 'asking: Push complete'"];
    XCUIElement *row = [[self.app descendantsMatchingType:XCUIElementTypeAny] matchingPredicate:oldest].firstMatch;
    XCTAssertFalse(row.exists && row.hittable, @"the oldest log row is in view before scrolling: nothing to scroll");
    XCTAssertTrue(LNScrollTo(self.app, row), @"the oldest log row was not scrolled into view");
    XCUIElement *first = LNElement(self.app, @"probe-0");
    NSLog(@"after scrolling down, probe-0 is %@", first.exists && first.hittable ? @"still in view" : @"out of view");
    XCTAssertTrue(LNScrollTo(self.app, first), @"the first probe was not scrolled back into view");
}

/// The selftest (`NATIVEDEMO_SELFTEST=1`): BackgroundRun, an EffectScope drain and the typed clients, run by the
/// real shell on this platform, its lines shown on the Demo tab. Each line is logged, so the run's
/// xcodebuild.log keeps what this platform answered.
- (void)testSelftestThroughTheShell {
    [self.app terminate];
    self.app.launchEnvironment = @{@"NATIVEDEMO_SELFTEST": @"1"};
    [self.app launch];
    if (!LNWait(self.app, @"selftest-0")) return;
    // its lines are selftest-0, selftest-1, …; the last is "done"
    NSArray<NSString *> *(^lines)(void) = ^{
        NSMutableArray<NSString *> *all = [NSMutableArray array];
        for (NSUInteger i = 0; LNElement(self.app, [NSString stringWithFormat:@"selftest-%lu", (unsigned long)i]).exists; i++)
            [all addObject:LNText(LNElement(self.app, [NSString stringWithFormat:@"selftest-%lu", (unsigned long)i]))];
        return all;
    };
    XCTAssertTrue(LNPoll(90, 1, ^BOOL{ return [lines().lastObject isEqualToString:@"done"]; }), @"the selftest did not finish: %@", lines());
    NSMutableDictionary<NSString *, NSString *> *said = [NSMutableDictionary dictionary];
    for (NSString *line in lines()) {
        NSLog(@"selftest: %@", line);
        NSRange colon = [line rangeOfString:@": "];
        if (colon.location != NSNotFound) said[[line substringToIndex:colon.location]] = [line substringFromIndex:NSMaxRange(colon)];
    }
    XCTAssertEqualObjects(said[@"TCP echo"], @"echo: selftest");
    // BackgroundRun: one run completes, one that never stops is expired at its deadline
    XCTAssertEqualObjects(said[@"background run"], @"completed, work started, success true");
    XCTAssertEqualObjects(said[@"background run past its deadline"], @"expired, work started, success false");
    // EffectScope: the invalidation cancelled and drained the task, and its late result was not delivered
    XCTAssertEqualObjects(said[@"effect scope"], @"started, drained true, late result delivered false, now 0 tasks");
    // the device's time zone, asked of the shell
    XCTAssertEqualObjects(said[@"timezone"], @"an identifier and an offset");
    // and what kind of machine this is
    XCTAssertEqualObjects(said[@"device"], @"an idiom");
    // and what it runs on: a power and a network, each one of the shell's words
    XCTAssertEqualObjects(said[@"conditions"], @"a power and a network");
    // the typed clients: every answer decoded (ok, or a classified error; never malformed)
    NSRegularExpression *decoded = [NSRegularExpression regularExpressionWithPattern:@"^(ok|denied|cancelled|unsupported|failed)( .*)?$" options:0 error:nil];
    for (NSString *key in said) {
        if (![key hasPrefix:@"typed "]) continue;
        NSString *answer = said[key];
        XCTAssertNotNil([decoded firstMatchInString:answer options:0 range:NSMakeRange(0, answer.length)], @"%@: %@", key, answer);
    }
    XCTAssertEqualObjects(said[@"typed http.get ftp"], @"failed bad-url");
    XCTAssertTrue([said[@"typed http.get unreachable"] hasPrefix:@"failed system"], @"unreachable: %@", said[@"typed http.get unreachable"]);
    // http.* against the selftest's own two servers on 127.0.0.1. A redirect is followed within its origin and
    // not to another port of the same host: the answer is then the redirect itself, not the page behind it
    XCTAssertNil(said[@"http selftest"], @"the selftest's servers: %@", said[@"http selftest"]);
    XCTAssertEqualObjects(said[@"typed http.get redirect within the origin"], @"ok 200 landed");
    XCTAssertEqualObjects(said[@"typed http.get redirect to another port"], @"ok 302 moved");
    // maxBytes: a body declared to be over it is refused when its head arrives (the server never sends the rest:
    // a shell that waited for the body would answer a timeout), one exactly at it is read, and one without an
    // end is refused once it has passed it, the transfer cancelled (a shell that buffered it would have the
    // server send all 64 MiB)
    XCTAssertEqualObjects(said[@"typed http.get declared over maxBytes"], @"failed tooLarge");
    XCTAssertEqualObjects(said[@"typed http.request declared over maxBytes"], @"failed tooLarge");
    XCTAssertEqualObjects(said[@"typed http.get within maxBytes"], @"ok 200 landed");
    XCTAssertEqualObjects(said[@"typed http.get endless body"], @"failed tooLarge, the server cut short");
    // an ad-hoc build has no iCloud entitlement
    XCTAssertEqualObjects(said[@"typed cloudkit.account"], @"unsupported missingEntitlement");
    XCTAssertEqualObjects(said[@"typed cloudkit.loadMany none"], @"failed badArgs");
    XCTAssertEqualObjects(said[@"typed cloudkit.loadMany"], @"unsupported missingEntitlement");
    // nor a push entitlement: no token, and Apple is not asked; no notice was received, so none is pending
    XCTAssertEqualObjects(said[@"typed push.register"], @"unsupported missingEntitlement");
    XCTAssertEqualObjects(said[@"typed push.complete none"], @"ok false");
    // the Keychain: an iOS app (the simulator's ad-hoc signature included) and a team-signed Mac app have an
    // access group; an ad-hoc Mac app has none, and the data protection keychain refuses it
    // (errSecMissingEntitlement). A team-signed Mac run says so: NATIVEDEMO_KEYCHAIN=access-group in the
    // tests' environment (TEST_RUNNER_NATIVEDEMO_KEYCHAIN for xcodebuild; framework/native/README.md).
    BOOL accessGroup = !TARGET_OS_MACCATALYST
        || [NSProcessInfo.processInfo.environment[@"NATIVEDEMO_KEYCHAIN"] isEqualToString:@"access-group"];
    NSLog(@"keychain: %@", accessGroup ? @"an access group" : @"none (ad-hoc Mac app)");
    if (accessGroup) {
        XCTAssertEqualObjects(said[@"typed keychain.add"], @"ok added");
        XCTAssertEqualObjects(said[@"typed keychain.add again"], @"ok alreadyExists");
        XCTAssertEqualObjects(said[@"typed keychain.get"], @"ok 010203");
        XCTAssertTrue([said[@"typed keychain.delete"] hasPrefix:@"ok"], @"delete: %@", said[@"typed keychain.delete"]);
        XCTAssertEqualObjects(said[@"typed keychain.get after delete"], @"ok none");
        // keychain.set: makes the item, then gives it (and one `add` made) its new value in place
        XCTAssertEqualObjects(said[@"typed keychain.set"], @"ok set");
        XCTAssertEqualObjects(said[@"typed keychain.get after set"], @"ok 0a0b");
        XCTAssertEqualObjects(said[@"typed keychain.set again"], @"ok set");
        XCTAssertEqualObjects(said[@"typed keychain.get after set again"], @"ok 0c");
        XCTAssertEqualObjects(said[@"typed keychain.set over add"], @"ok set");
        XCTAssertEqualObjects(said[@"typed keychain.get after set over add"], @"ok 0d0e");
        XCTAssertEqualObjects(said[@"typed keychain.get after set and delete"], @"ok none");
    } else {
        XCTAssertEqualObjects(said[@"typed keychain.add"], @"unsupported status -34018 (-34018)");
    }
    // keychain-user-presence: an item behind the person's presence (an access control), and another upgraded to
    // it in place. Nobody is asked here (no NATIVEDEMO_KEYCHAIN_PROMPT), so the run shows what needs no person:
    // the flag applied and read back, the upgrade in place and its second run changing nothing, `set` rewriting
    // no such item and making none. Where the Keychain holds an item to its access control (a device, a
    // team-signed Mac) a read without an authentication is refused, -25308 (errSecInteractionNotAllowed): the
    // Keychain was not let ask. A simulator's Keychain takes the access control and gives the value all the same
    // (NOT ENFORCED), or on one that refuses it for want of a passcode the shell stores the item unlocked and
    // says so (SIMULATOR FALLBACK): either is accepted in a simulator only, with every line held to it. The reads
    // under a kept authentication are a device's to show (ci/device-run).
    NSString *presence = said[@"keychain-user-presence"];
    NSLog(@"keychain-user-presence: %@", presence);
    NSString *(^line)(NSString *) = ^(NSString *what) { return said[[@"keychain-user-presence " stringByAppendingString:what]]; };
    if (!accessGroup) {
        XCTAssertTrue([presence hasPrefix:@"UNSUPPORTED: "], @"keychain-user-presence: %@", presence);
        XCTAssertEqualObjects(line(@"add"), @"unsupported status -34018 (-34018)");
        return;
    }
    BOOL enforced = [presence hasPrefix:@"PASS WITHOUT THE PROMPT: "], fallback = NO;
#if TARGET_OS_SIMULATOR
    fallback = [presence hasPrefix:@"SIMULATOR FALLBACK: "];
    XCTAssertTrue(enforced || fallback || [presence hasPrefix:@"NOT ENFORCED: "], @"keychain-user-presence: %@", presence);
#else
    XCTAssertTrue(enforced, @"keychain-user-presence: %@", presence);
#endif
    NSString *flag = fallback ? @"ok userPresence false, " : @"ok userPresence true, ";
    XCTAssertEqualObjects(line(@"add"), fallback ? @"ok added, access unlocked" : @"ok added, access userPresence");
    XCTAssertTrue([line(@"attributes") hasPrefix:flag], @"attributes: %@", line(@"attributes"));
    XCTAssertTrue([line(@"attributes before protect") hasPrefix:@"ok userPresence false, "], @"attributes: %@", line(@"attributes before protect"));
    XCTAssertEqualObjects(line(@"protect"), fallback ? @"ok changed false" : @"ok changed true");
    XCTAssertEqualObjects(line(@"protect again"), @"ok changed false");
    XCTAssertTrue([line(@"attributes after protect") hasPrefix:flag], @"attributes: %@", line(@"attributes after protect"));
    // an upgrade in place keeps the item where it is, in its class
    XCTAssertTrue([line(@"attributes after protect") containsString:@"accessible whenUnlockedThisDeviceOnly, synchronizable false"],
                  @"attributes: %@", line(@"attributes after protect"));
    // `set` does not rewrite such an item (the shell's own refusal, where the Keychain's is not there to make it),
    // makes none, and an item that syncs cannot be one: the last two refused before the Keychain is asked
    if (!fallback) XCTAssertEqualObjects(line(@"set over it"), @"failed status -25308 (-25308)");
    XCTAssertEqualObjects(line(@"set asking for it"), @"failed status -50 (-50)");
    XCTAssertEqualObjects(line(@"add synchronizable"), @"failed status -50 (-50)");
    // a read without an authentication: refused, or in a simulator the value each item was given (so the refused
    // `set` changed nothing, and the upgrade kept the value)
    NSString *unread = enforced ? @"failed status -25308 (-25308)" : @"ok the value it was given";
    XCTAssertEqualObjects(line(@"get without a context"), unread);
    XCTAssertEqualObjects(line(@"get of the upgraded item without a context"), unread);
    XCTAssertEqualObjects(line(@"get with a context that never was"), unread);
    XCTAssertEqualObjects(line(@"cleanup"), @"ok nothing left");
    // nobody was asked
    XCTAssertNil(line(@"auth with keep"));
}

#if !TARGET_OS_MACCATALYST
// Not under Mac Catalyst: there the passcode is the Mac's password, asked by a system sheet of another
// process that going to the background does not dismiss, and a CI Mac has no Touch ID.
- (void)testScopedAuthenticationEndsWithTheSession {
    // Face ID or the passcode runs in the session's EffectScope. The system's sheet is another process's;
    // going to the background dismisses it and ends the session. Whichever comes first, the answer is the
    // system's dismissal delivered while the session lived (a cancellation, or on some simulators an error the
    // shell names `unknown`: CI's iOS 26.5 gave one; the log keeps its code and domain), or a stale answer
    // dropped: never a success, and never reported as the person's denial.
    // The first tap after launch is not always taken: on a GitHub-hosted Mac the button was pressed and the app
    // logged nothing at all, not even that it was asking, so nothing was there to end. A tap that is not taken
    // asks nobody, so the button is tapped again until the app says it is asking.
    NSPredicate *asking = [NSPredicate predicateWithFormat:@"label BEGINSWITH 'asking for Face ID'"];
    XCUIElement *asked = [[self.app descendantsMatchingType:XCUIElementTypeAny] matchingPredicate:asking].firstMatch;
    for (int tap = 0; tap < 4 && !asked.exists; tap++) {
        if (!LNTap(self.app, @"faceID")) return;
        [asked waitForExistenceWithTimeout:5];
    }
    XCTAssertTrue(asked.exists, @"Face ID was tapped and the app never said it was asking");
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:2]];
    [XCUIDevice.sharedDevice pressButton:XCUIDeviceButtonHome];
    [self.app activate];
    NSPredicate *ended = [NSPredicate predicateWithFormat:
        @"label BEGINSWITH 'not authenticated: cancelled' OR label BEGINSWITH 'not authenticated: failed' OR label BEGINSWITH 'dropped a stale answer'"];
    XCUIElement *logged = [[self.app descendantsMatchingType:XCUIElementTypeAny] matchingPredicate:ended].firstMatch;
    XCTAssertTrue([logged waitForExistenceWithTimeout:15], @"neither the dismissal nor a dropped answer was logged");
    NSPredicate *wrong = [NSPredicate predicateWithFormat:@"label BEGINSWITH 'authenticated' OR label BEGINSWITH 'not authenticated: denied'"];
    XCTAssertFalse([[self.app descendantsMatchingType:XCUIElementTypeAny] matchingPredicate:wrong].firstMatch.exists);
    NSLog(@"scoped authentication ended as: %@", LNText(logged));
}
#endif

- (void)testScreenshots {
    self.continueAfterFailure = YES;
    self.mustFinish = YES;
    NSString *dir = NSProcessInfo.processInfo.environment[@"SCREENSHOTS"];
    if (!dir.length) dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    LNScreenshots *shots = [LNScreenshots inDirectory:dir];
    if (!LNWait(self.app, @"count")) return;
    XCTAssertTrue(LNShot(self, self.app, @"demo", shots));
    if (![self openTab:@"Widgets"]) return;
    XCTAssertTrue(LNShot(self, self.app, @"widgets", shots));
    for (NSString *name in @[@"demo", @"widgets"]) {
        NSString *path = [dir stringByAppendingPathComponent:[name stringByAppendingString:@".png"]];
        NSData *png = [NSData dataWithContentsOfFile:path];
        XCTAssertTrue(png.length > 8 && memcmp(png.bytes, "\x89PNG", 4) == 0, @"%@ is not a PNG", path);
    }
    // attachments only: nothing written
    XCTAssertTrue(LNShot(self, self.app, @"attached-only", [LNScreenshots attachmentsOnly]));
    // a directory that cannot be made is a failure, not a silent loss
    __block BOOL written = YES;
    XCTExpectFailureInBlock(@"a file is in the way", ^{
        NSString *blocked = [dir stringByAppendingPathComponent:@"demo.png/below"];
        written = LNShot(self, self.app, @"blocked", [LNScreenshots inDirectory:blocked]);
    });
    XCTAssertFalse(written);
    self.finished = YES;
}

@end
