#import <UIKit/UIKit.h>
#import "LNAppleHost.h"
#import "LNBluetoothBridge.h"
#import "LNLeanBluetoothAuthBridge.h"

@interface LNBluetoothAuthSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) LNAppleHost *host;
@property (nonatomic, strong) LNBluetoothBridge *bridge;
@end

@implementation LNBluetoothAuthSceneDelegate

- (void)scene:(UIScene *)scene
willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)connectionOptions {
    (void)session;
    (void)connectionOptions;
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    UIWindowScene *windowScene = (UIWindowScene *)scene;

    NSArray<NSString *> *args = [[NSProcessInfo processInfo] arguments];
    LNBluetoothMockMode mode = LNBluetoothMockModeLive;
    if ([args containsObject:@"-LNBLEMockAbsent"]) {
        mode = LNBluetoothMockModeAbsent;
    } else if ([args containsObject:@"-LNBLEMockDrops"]) {
        mode = LNBluetoothMockModeDropsAfter3;
    } else if ([args containsObject:@"-LNBLEMock"]) {
        mode = LNBluetoothMockModeInRange;
    }
    BOOL testMode = (mode != LNBluetoothMockModeLive);

    self.bridge = [[LNBluetoothBridge alloc]
        initWithMockMode:mode
                mockAuth:testMode
             kvSuiteName:@"art.fralex.leannative.ln.bluetoothauth"];
    if ([args containsObject:@"-LNResetKV"]) {
        [self.bridge resetKVStore];
    }

    self.host = [[LNAppleHost alloc] initWithBackend:ln_btauth_backend(testMode ? 1 : 0)];
    self.host.delegate = self.bridge;

    CGRect bounds = windowScene.coordinateSpace.bounds;
    BOOL dark = (windowScene.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    [self.host startWithWidth:(uint32_t)bounds.size.width dark:dark];

    self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
    self.window.rootViewController = self.host.rootViewController;
    [self.window makeKeyAndVisible];
}

@end

@interface LNBluetoothAuthAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation LNBluetoothAuthAppDelegate

- (UISceneConfiguration *)application:(UIApplication *)application
configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
                               options:(UISceneConnectionOptions *)options {
    (void)application;
    (void)options;
    UISceneConfiguration *cfg = [[UISceneConfiguration alloc] initWithName:@"Default Configuration"
                                                              sessionRole:connectingSceneSession.role];
    cfg.delegateClass = [LNBluetoothAuthSceneDelegate class];
    return cfg;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([LNBluetoothAuthAppDelegate class]));
    }
}
