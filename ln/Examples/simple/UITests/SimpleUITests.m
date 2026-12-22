#import <XCTest/XCTest.h>

/**
 * End-to-end iOS Simulator UI test mirroring `Examples.Simple.tour`:
 *   - Initial state: Count: 0, Greeting: Nobody yet, Add & Clear disabled
 *   - Count +1 (x3), −1 (x1) -> Count: 2
 *   - Type "Ada" into Name -> Greeting: Hello, Ada
 *   - Add notes "Buy milk" and "Prove it in Lean" -> "2 notes", Clear -> gone & Clear disabled
 *   - Tap "leannative.com" -> Status: "opened https://leannative.com"
 */
@interface SimpleUITests : XCTestCase
@property (nonatomic, strong) XCUIApplication *app;
@end

@implementation SimpleUITests

- (void)setUp {
    self.continueAfterFailure = NO;
    self.app = [[XCUIApplication alloc] init];
    self.app.launchArguments = @[@"-LNMockOpenURL"];
    [self.app launch];
}

- (BOOL)waitForPredicate:(BOOL (^)(void))pred timeout:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0) {
        if (pred()) return YES;
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    }
    return pred();
}

- (void)replaceTextInField:(XCUIElement *)field withText:(NSString *)text {
    XCTAssertTrue([field waitForExistenceWithTimeout:10.0], @"field %@ missing", field);
    [field tap];
    /* Clear existing text if any */
    id curVal = field.value;
    if ([curVal isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)curVal;
        NSString *ph = field.placeholderValue ?: @"";
        if (s.length > 0 && ![s isEqualToString:ph]) {
            NSMutableString *del = [NSMutableString string];
            for (NSUInteger i = 0; i < s.length; i++) {
                [del appendString:XCUIKeyboardKeyDelete];
            }
            [field typeText:del];
        }
    }
    if (text.length > 0) {
        [field typeText:[text stringByAppendingString:@"\n"]];
    } else {
        [field typeText:@"\n"];
    }
}

- (void)testSimpleTour {
    XCUIElement *countLabel = self.app.staticTexts[@"count"];
    XCTAssertTrue([countLabel waitForExistenceWithTimeout:15.0], @"count label did not appear");
    XCTAssertEqualObjects(countLabel.label, @"Count: 0");

    XCUIElement *helloLabel = self.app.staticTexts[@"hello"];
    XCTAssertTrue([helloLabel waitForExistenceWithTimeout:5.0], @"hello label missing");
    XCTAssertEqualObjects(helloLabel.label, @"Nobody yet");

    XCUIElement *addBtn = self.app.buttons[@"Add"];
    XCUIElement *clearBtn = self.app.buttons[@"Clear"];
    XCTAssertTrue([addBtn waitForExistenceWithTimeout:5.0]);
    XCTAssertTrue([clearBtn waitForExistenceWithTimeout:5.0]);
    XCTAssertFalse(addBtn.enabled, @"Add should start disabled");
    XCTAssertFalse(clearBtn.enabled, @"Clear should start disabled");

    /* Tap +1 three times and −1 once */
    XCUIElement *plusBtn = self.app.buttons[@"+1"];
    XCUIElement *minusBtn = self.app.buttons[@"−1"];
    XCTAssertTrue([plusBtn waitForExistenceWithTimeout:5.0]);
    XCTAssertTrue([minusBtn waitForExistenceWithTimeout:5.0]);
    [plusBtn tap];
    [plusBtn tap];
    [plusBtn tap];
    [minusBtn tap];
    XCTAssertTrue([self waitForPredicate:^BOOL { return [countLabel.label isEqualToString:@"Count: 2"]; } timeout:5.0],
                  @"expected Count: 2, got %@", countLabel.label);

    /* Type "Ada" into Name field */
    XCUIElement *nameField = self.app.textFields[@"name"];
    [self replaceTextInField:nameField withText:@"Ada"];
    XCTAssertTrue([self waitForPredicate:^BOOL { return [helloLabel.label isEqualToString:@"Hello, Ada"]; } timeout:5.0],
                  @"expected Hello, Ada, got %@", helloLabel.label);

    /* Add two notes: "Buy milk" and "Prove it in Lean" */
    XCUIElement *draftField = self.app.textFields[@"draft"];
    [self replaceTextInField:draftField withText:@"Buy milk"];
    XCTAssertTrue([self waitForPredicate:^BOOL { return addBtn.enabled; } timeout:5.0], @"Add did not enable");
    [addBtn tap];
    XCTAssertTrue([self.app.staticTexts[@"Buy milk"] waitForExistenceWithTimeout:5.0], @"Buy milk note missing");

    [self replaceTextInField:draftField withText:@"Prove it in Lean"];
    XCTAssertTrue([self waitForPredicate:^BOOL { return addBtn.enabled; } timeout:5.0], @"Add did not enable for note 2");
    [addBtn tap];
    XCTAssertTrue([self.app.staticTexts[@"Prove it in Lean"] waitForExistenceWithTimeout:5.0], @"Prove it in Lean note missing");
    XCTAssertTrue([self.app.staticTexts[@"2 notes"] waitForExistenceWithTimeout:5.0], @"footer '2 notes' missing");

    /* Clear notes */
    XCTAssertTrue(clearBtn.enabled, @"Clear should be enabled");
    [clearBtn tap];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return !self.app.staticTexts[@"Buy milk"].exists &&
               !self.app.staticTexts[@"Prove it in Lean"].exists &&
               !clearBtn.enabled;
    } timeout:5.0], @"notes were not cleared");

    /* Open site via Caps.openUrl */
    XCUIElement *openBtn = self.app.buttons[@"leannative.com"];
    XCTAssertTrue([openBtn waitForExistenceWithTimeout:5.0], @"open button missing");
    if (!openBtn.isHittable) {
        [self.app swipeUp];
    }
    [openBtn tap];

    XCUIElement *statusLabel = self.app.staticTexts[@"status"];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return [statusLabel.label isEqualToString:@"opened https://leannative.com"];
    } timeout:10.0], @"expected opened https://leannative.com, got %@", statusLabel.label);
}

@end
