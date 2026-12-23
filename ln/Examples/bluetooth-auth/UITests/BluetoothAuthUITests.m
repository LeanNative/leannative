#import <XCTest/XCTest.h>

/**
 * End-to-end iOS Simulator UI tests for `ln/Examples/bluetooth-auth` (zero Swift),
 * mirroring all scenarios from `examples/bluetooth-auth/BluetoothAuth/Journeys.lean`:
 *   1. Unlock -> Connect -> >= 3 BPM readings -> Reset energy expended -> Disconnect -> Lock ->
 *      Relaunch persists Last sensor: LeanNative HR -> Forget
 *   2. Absent sensor (`-LNBLEMockAbsent`): timeout error and Connect re-enabled
 *   3. Drops after 3 readings (`-LNBLEMockDrops`): readings stopped + 3 readings;
 *      and Lock while reading stops stream without overwriting "locked"
 */
@interface BluetoothAuthUITests : XCTestCase
@end

@implementation BluetoothAuthUITests

- (void)setUp {
    self.continueAfterFailure = NO;
}

- (BOOL)waitForPredicate:(BOOL (^)(void))pred timeout:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0) {
        if (pred()) return YES;
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    }
    return pred();
}

- (void)tapElement:(XCUIElement *)el inApp:(XCUIApplication *)app {
    XCTAssertTrue([el waitForExistenceWithTimeout:10.0], @"element %@ missing", el);
    for (int i = 0; i < 6 && !el.isHittable; i++) {
        [app swipeUp];
    }
    [el tap];
}

- (XCUIApplication *)launchWithArgs:(NSArray<NSString *> *)args {
    XCUIApplication *app = [[XCUIApplication alloc] init];
    app.launchArguments = args;
    [app launch];
    return app;
}

- (void)testHappyPathAndRememberedPersistence {
    XCUIApplication *app = [self launchWithArgs:@[@"-LNBLEMock", @"-LNResetKV"]];
    XCTAssertTrue([app.staticTexts[@"testMode"] waitForExistenceWithTimeout:15.0], @"testMode banner missing");
    XCTAssertTrue([app.staticTexts[@"Locked"] waitForExistenceWithTimeout:5.0], @"Locked title missing");

    /* Unlock */
    [self tapElement:app.buttons[@"unlock"] inApp:app];
    XCUIElement *bleState = app.staticTexts[@"bleState"];
    XCTAssertTrue([bleState waitForExistenceWithTimeout:10.0], @"bleState missing");
    XCTAssertTrue([self waitForPredicate:^BOOL { return [bleState.label isEqualToString:@"Bluetooth: on"]; } timeout:5.0],
                  @"expected Bluetooth: on, got %@", bleState.label);

    /* Connect and observe >= 3 BPM readings */
    [self tapElement:app.buttons[@"connect"] inApp:app];
    XCUIElement *sensor = app.staticTexts[@"sensor"];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return [sensor.label isEqualToString:@"Connected: LeanNative HR"];
    } timeout:5.0], @"expected Connected: LeanNative HR, got %@", sensor.label);

    XCUIElement *readings = app.staticTexts[@"readings"];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        if (!readings.exists) return NO;
        NSInteger n = [readings.label integerValue];
        return n >= 3;
    } timeout:10.0], @"did not reach 3 readings, got %@", readings.label);

    XCUIElement *bpm = app.staticTexts[@"bpm"];
    XCTAssertTrue([bpm.label hasSuffix:@" bpm"], @"expected BPM reading, got %@", bpm.label);
    XCTAssertEqualObjects(app.staticTexts[@"remembered"].label, @"Last sensor: LeanNative HR");

    /* Reset energy expended, Disconnect, Lock */
    [self tapElement:app.buttons[@"resetEnergy"] inApp:app];
    XCUIElement *status = app.staticTexts[@"status"];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return [status.label isEqualToString:@"energy expended reset"];
    } timeout:5.0], @"expected energy expended reset, got %@", status.label);

    [self tapElement:app.buttons[@"disconnect"] inApp:app];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return [sensor.label isEqualToString:@"Not connected"] && [bpm.label isEqualToString:@"—"];
    } timeout:5.0], @"disconnect did not reset sensor/bpm");

    [self tapElement:app.buttons[@"lock"] inApp:app];
    XCTAssertTrue([app.staticTexts[@"Locked"] waitForExistenceWithTimeout:5.0], @"Lock did not return to Locked");

    /* Relaunch without -LNResetKV: remembered sensor must persist until Forget */
    [app terminate];
    app = [self launchWithArgs:@[@"-LNBLEMock"]];
    [self tapElement:app.buttons[@"unlock"] inApp:app];
    XCUIElement *rem = app.staticTexts[@"remembered"];
    XCTAssertTrue([rem waitForExistenceWithTimeout:10.0], @"remembered label missing");
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return [rem.label isEqualToString:@"Last sensor: LeanNative HR"];
    } timeout:5.0], @"persisted sensor not recalled, got %@", rem.label);

    [self tapElement:app.buttons[@"forget"] inApp:app];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return [rem.label isEqualToString:@"No sensor remembered"] && !app.buttons[@"forget"].enabled;
    } timeout:5.0], @"Forget did not clear remembered sensor");
}

- (void)testAbsentSensor {
    XCUIApplication *app = [self launchWithArgs:@[@"-LNBLEMockAbsent", @"-LNResetKV"]];
    [self tapElement:app.buttons[@"unlock"] inApp:app];
    [self tapElement:app.buttons[@"connect"] inApp:app];
    XCUIElement *status = app.staticTexts[@"status"];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return [status.label isEqualToString:@"not connected: failed (timeout)"];
    } timeout:5.0], @"expected timeout status, got %@", status.label);
    XCTAssertEqualObjects(app.staticTexts[@"sensor"].label, @"Not connected");
    XCTAssertTrue(app.buttons[@"connect"].enabled);
    XCTAssertFalse(app.buttons[@"disconnect"].enabled);
}

- (void)testDropsAfterThreeAndLockWhileReading {
    /* Drops after 3 readings */
    XCUIApplication *app = [self launchWithArgs:@[@"-LNBLEMockDrops", @"-LNResetKV"]];
    [self tapElement:app.buttons[@"unlock"] inApp:app];
    [self tapElement:app.buttons[@"connect"] inApp:app];
    XCUIElement *status = app.staticTexts[@"status"];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return [status.label isEqualToString:@"readings stopped: disconnected"];
    } timeout:10.0], @"expected readings stopped, got %@", status.label);
    XCTAssertEqualObjects(app.staticTexts[@"sensor"].label, @"Not connected");
    XCTAssertEqualObjects(app.staticTexts[@"bpm"].label, @"—");
    XCTAssertEqualObjects(app.staticTexts[@"readings"].label, @"3 readings");

    /* Lock while reading: locked screen keeps status "locked" */
    [app terminate];
    app = [self launchWithArgs:@[@"-LNBLEMock", @"-LNResetKV"]];
    [self tapElement:app.buttons[@"unlock"] inApp:app];
    [self tapElement:app.buttons[@"connect"] inApp:app];
    XCUIElement *readings = app.staticTexts[@"readings"];
    XCTAssertTrue([self waitForPredicate:^BOOL {
        return readings.exists && [readings.label integerValue] >= 1;
    } timeout:5.0], @"expected >= 1 reading before Lock");
    [self tapElement:app.buttons[@"lock"] inApp:app];
    XCTAssertTrue([app.staticTexts[@"Locked"] waitForExistenceWithTimeout:5.0]);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.8]];
    XCTAssertEqualObjects(app.staticTexts[@"status"].label, @"locked");
}

@end
