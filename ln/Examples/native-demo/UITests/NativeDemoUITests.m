#import <XCTest/XCTest.h>

/**
 * End-to-end iOS Simulator UI tests for `ln/Examples/native-demo` (zero Swift):
 *   - Demo tab: counting, typing Name, timer ticks, clipboard, Face ID, TCP echo, Command keys sheet
 *   - Widgets tab: Fee picker, Copies stepper, Enable alerts toggle, Details disclosure,
 *     A sheet -> Pushed screen -> Back, Commands sheet, Alert -> OK
 *   - Probes tab: Refresh status probe
 *   - Split columns view & Letter document screen
 */
@interface NativeDemoUITests : XCTestCase
@property (nonatomic, strong) XCUIApplication *app;
@end

@implementation NativeDemoUITests

- (void)setUp {
    self.continueAfterFailure = NO;
    self.app = [[XCUIApplication alloc] init];
    self.app.launchArguments = @[@"-LNMockHost"];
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

- (void)tapElement:(XCUIElement *)el {
    XCTAssertTrue([el waitForExistenceWithTimeout:10.0], @"element %@ missing", el);
    for (int i = 0; i < 6 && !el.isHittable; i++) {
        [self.app swipeUp];
    }
    [el tap];
}

- (void)testDemoTabAndCommandKeys {
    XCUIElement *countLabel = self.app.staticTexts[@"count"];
    XCTAssertTrue([countLabel waitForExistenceWithTimeout:15.0], @"count label missing");
    XCTAssertEqualObjects(countLabel.label, @"Count: 0");

    /* Tap +1 twice */
    XCUIElement *incBtn = self.app.buttons[@"inc"];
    [self tapElement:incBtn];
    [self tapElement:incBtn];
    XCTAssertTrue([self waitForPredicate:^BOOL { return [countLabel.label isEqualToString:@"Count: 2"]; } timeout:5.0],
                  @"expected Count: 2, got %@", countLabel.label);

    /* Start Lean timer ticks and verify tick counter increments */
    XCUIElement *startBtn = self.app.buttons[@"startTicks"];
    [self tapElement:startBtn];
    XCUIElement *ticksLabel = self.app.staticTexts[@"ticks"];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return ticksLabel.exists && ![ticksLabel.label isEqualToString:@"Ticks from a Lean task: 0"];
    } timeout:5.0], @"ticks did not increment: %@", ticksLabel.label);

    /* Type Name -> Greeting */
    XCUIElement *nameField = self.app.textFields[@"name"];
    [self tapElement:nameField];
    [nameField typeText:@"Ada\n"];
    XCUIElement *greeting = self.app.staticTexts[@"greeting"];
    XCTAssertTrue([self waitForPredicate:^BOOL { return [greeting.label isEqualToString:@"Hello, Ada"]; } timeout:5.0],
                  @"expected Hello, Ada, got %@", greeting.label);

    /* Read clipboard, Face ID, TCP echo */
    [self tapElement:self.app.buttons[@"readClipboard"]];
    XCUIElement *pasted = self.app.staticTexts[@"pasted"];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return [pasted.label isEqualToString:@"Copied: Select these words."];
    } timeout:5.0], @"unexpected pasted: %@", pasted.label);

    [self tapElement:self.app.buttons[@"faceID"]];
    [self tapElement:self.app.buttons[@"tcpEcho"]];
    XCTAssertTrue([self.app.staticTexts[@"TCP echo: echo: ping 2"] waitForExistenceWithTimeout:5.0],
                  @"TCP echo log missing");

    /* Command keys sheet */
    [self tapElement:self.app.buttons[@"openKeyBar"]];
    XCUIElement *chosen = self.app.staticTexts[@"chosen"];
    XCTAssertTrue([chosen waitForExistenceWithTimeout:5.0], @"Command keys sheet did not appear");
    XCTAssertEqualObjects(chosen.label, @"Archive");
    [self.app.buttons[@"choiceDown"] tap];
    XCTAssertTrue([self waitForPredicate:^BOOL { return [chosen.label isEqualToString:@"Snooze"]; } timeout:5.0]);
    [self.app.buttons[@"runChoice"] tap];
    XCUIElement *ran = self.app.staticTexts[@"ran"];
    XCTAssertTrue([self waitForPredicate:^BOOL { return [ran.label isEqualToString:@"Snooze"]; } timeout:5.0]);
    [self.app.buttons[@"closeKeyBar"] tap];
    XCTAssertTrue([self waitForPredicate:^BOOL { return !chosen.exists; } timeout:5.0], @"Command keys did not close");
}

- (void)testWidgetsTabAndProbesTab {
    /* Switch to Widgets tab */
    XCUIElement *widgetsTab = self.app.tabBars.buttons[@"Widgets"];
    XCTAssertTrue([widgetsTab waitForExistenceWithTimeout:15.0], @"Widgets tab missing");
    [widgetsTab tap];

    XCUIElement *feeValue = self.app.staticTexts[@"feeValue"];
    XCTAssertTrue([feeValue waitForExistenceWithTimeout:5.0], @"feeValue missing");
    XCTAssertEqualObjects(feeValue.label, @"Medium");

    /* Picker: select High */
    XCUIElement *highSeg = self.app.segmentedControls[@"fee"].buttons[@"High"];
    [self tapElement:highSeg];
    XCTAssertTrue([self waitForPredicate:^BOOL { return [feeValue.label isEqualToString:@"High"]; } timeout:5.0],
                  @"expected High, got %@", feeValue.label);

    /* Stepper: increment Copies to 2 */
    XCUIElement *stepperInc = self.app.steppers[@"copies"].buttons[@"Increment"];
    [self tapElement:stepperInc];
    XCUIElement *copiesValue = self.app.staticTexts[@"copiesValue"];
    XCTAssertTrue([self waitForPredicate:^BOOL { return [copiesValue.label isEqualToString:@"2"]; } timeout:5.0],
                  @"expected Copies 2, got %@", copiesValue.label);

    /* Toggle: Enable alerts */
    XCUIElement *toggle = self.app.switches[@"alertsToggle"];
    [self tapElement:toggle];
    XCUIElement *alertsValue = self.app.staticTexts[@"alertsValue"];
    XCTAssertTrue([self waitForPredicate:^BOOL { return [alertsValue.label isEqualToString:@"On"]; } timeout:5.0],
                  @"expected Alerts On, got %@", alertsValue.label);

    /* Disclosure: expand Details */
    [self tapElement:self.app.buttons[@"details"]];
    XCTAssertTrue([self.app.staticTexts[@"detailsBody"] waitForExistenceWithTimeout:5.0], @"details body missing");

    /* Sheet -> Pushed screen -> Back */
    [self tapElement:self.app.buttons[@"openSheet"]];
    XCUIElement *sheetPush = self.app.buttons[@"sheetPush"];
    XCTAssertTrue([sheetPush waitForExistenceWithTimeout:5.0], @"sheet did not open");
    [sheetPush tap];
    XCTAssertTrue([self.app.staticTexts[@"pushedText"] waitForExistenceWithTimeout:5.0], @"pushed screen missing");
    XCTAssertTrue([self.app.staticTexts[@"TCP echo: echo: pushed"] waitForExistenceWithTimeout:5.0],
                  @"pushed echo log missing");
    [self.app.navigationBars.buttons[@"Back"] tap];
    XCTAssertTrue([feeValue waitForExistenceWithTimeout:5.0], @"did not return to Widgets");

    /* Alert -> OK */
    for (int i = 0; i < 4 && !self.app.buttons[@"openAlert"].isHittable; i++) {
        [self.app swipeDown];
    }
    [self tapElement:self.app.buttons[@"openAlert"]];
    XCUIElement *okBtn = self.app.alerts[@"An alert"].buttons[@"OK"];
    XCTAssertTrue([okBtn waitForExistenceWithTimeout:5.0], @"alert did not appear");
    [okBtn tap];
    XCTAssertTrue([self waitForPredicate:^BOOL { return !okBtn.exists; } timeout:5.0], @"alert did not dismiss");

    /* Probes tab */
    XCUIElement *probesTab = self.app.tabBars.buttons[@"Probes"];
    [probesTab tap];
    [self tapElement:self.app.buttons[@"probe-0"]];
    XCTAssertTrue([self.app.staticTexts[@"Refresh status: {\"ok\":true,\"probe\":\"bgtask.refreshStatus\"}"]
                   waitForExistenceWithTimeout:5.0], @"probe result missing");
}

- (void)testColumnsAndLetter {
    /* Split view columns */
    [self tapElement:self.app.buttons[@"openColumns"]];
    [self tapElement:self.app.buttons[@"box-1"]];
    [self tapElement:self.app.buttons[@"item-1"]];
    XCUIElement *colItem = self.app.staticTexts[@"columnItem"];
    XCTAssertTrue([colItem waitForExistenceWithTimeout:5.0], @"column detail missing");
    XCTAssertEqualObjects(colItem.label, @"Archive item 2");
    [self tapElement:self.app.buttons[@"columnInc"]];
    XCUIElement *colCount = self.app.staticTexts[@"columnCount"];
    XCTAssertTrue([self waitForPredicate:^BOOL { return [colCount.label isEqualToString:@"Count: 1"]; } timeout:5.0]);
    [self.app.navigationBars.buttons[@"Back"] tap];
    [self.app.navigationBars.buttons[@"Back"] tap];
    [self tapElement:self.app.buttons[@"closeColumns"]];
    XCTAssertTrue([self.app.staticTexts[@"count"] waitForExistenceWithTimeout:5.0]);

    /* Letter document screen */
    [self tapElement:self.app.buttons[@"openLetter"]];
    XCTAssertTrue([self.app.staticTexts[@"asked"] waitForExistenceWithTimeout:5.0]);
    XCTAssertEqualObjects(self.app.staticTexts[@"asked"].label, @"Requests: none");
    [self tapElement:self.app.buttons[@"document-link"]];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return [self.app.staticTexts[@"linked"].label containsString:@"/link?who=me"];
    } timeout:5.0], @"document link did not update");
    [self tapElement:self.app.buttons[@"letterImages"]];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return [self.app.staticTexts[@"asked"].label isEqualToString:@"Requests: /img-plain"];
    } timeout:5.0], @"Show images did not update");
    [self.app.navigationBars.buttons[@"Back"] tap];
    XCTAssertTrue([self.app.staticTexts[@"count"] waitForExistenceWithTimeout:5.0]);
}

@end
