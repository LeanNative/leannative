#import <UIKit/UIKit.h>
#import "LNAppleHost.h"
#import "LNBluetoothBridge.h"
#import "LNLeanNativeDemoBridge.h"

@interface LNNativeDemoSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) LNAppleHost *host;
@property (nonatomic, strong) LNBluetoothBridge *bridge;
@end

@implementation LNNativeDemoSceneDelegate

- (void)scene:(UIScene *)scene
willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)connectionOptions {
    (void)session;
    (void)connectionOptions;
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    UIWindowScene *windowScene = (UIWindowScene *)scene;

    NSArray<NSString *> *args = [[NSProcessInfo processInfo] arguments];
    BOOL mockMode = [args containsObject:@"-LNMockHost"];

    self.bridge = [[LNBluetoothBridge alloc]
        initWithMockMode:(mockMode ? LNBluetoothMockModeInRange : LNBluetoothMockModeLive)
                mockAuth:mockMode
             kvSuiteName:@"art.fralex.leannative.ln.nativedemo"];
    if (mockMode) {
        self.bridge.mockClipboardText = @"Select these words.";
    }

    self.host = [[LNAppleHost alloc] initWithBackend:ln_nativedemo_backend()];
    self.host.delegate = self.bridge;

    CGRect bounds = windowScene.coordinateSpace.bounds;
    BOOL dark = (windowScene.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    [self.host startWithWidth:(uint32_t)bounds.size.width dark:dark];

    self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
    self.window.rootViewController = self.host.rootViewController;
    [self.window makeKeyAndVisible];
}

@end

@interface LNNativeDemoAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation LNNativeDemoAppDelegate

- (UISceneConfiguration *)application:(UIApplication *)application
configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
                               options:(UISceneConnectionOptions *)options {
    (void)application;
    (void)options;
    UISceneConfiguration *cfg = [[UISceneConfiguration alloc] initWithName:@"Default Configuration"
                                                              sessionRole:connectingSceneSession.role];
    cfg.delegateClass = [LNNativeDemoSceneDelegate class];
    return cfg;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([LNNativeDemoAppDelegate class]));
    }
}
