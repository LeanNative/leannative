#import <UIKit/UIKit.h>
#import "LNAppleHost.h"
#import "LNLeanSimpleBridge.h"

@interface LNSimpleSceneDelegate : UIResponder <UIWindowSceneDelegate, LNAppleHostDelegate>
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) LNAppleHost *host;
@end

@implementation LNSimpleSceneDelegate

- (void)scene:(UIScene *)scene
willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)connectionOptions {
    (void)session;
    (void)connectionOptions;
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    UIWindowScene *windowScene = (UIWindowScene *)scene;

    NSArray<NSString *> *args = [[NSProcessInfo processInfo] arguments];
    BOOL mockOpenURL = [args containsObject:@"-LNMockOpenURL"];

    self.host = [[LNAppleHost alloc] initWithBackend:ln_simple_backend()];
    if (mockOpenURL) {
        self.host.delegate = self;
    }

    CGRect bounds = windowScene.coordinateSpace.bounds;
    BOOL dark = (windowScene.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    [self.host startWithWidth:(uint32_t)bounds.size.width dark:dark];

    self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
    self.window.rootViewController = self.host.rootViewController;
    [self.window makeKeyAndVisible];
}

- (void)lnHost:(LNAppleHost *)host openURL:(NSURL *)url completion:(void (^)(BOOL opened))completion {
    (void)host;
    BOOL allowed = [url.scheme isEqualToString:@"https"] || [url.scheme isEqualToString:@"http"];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (completion) completion(allowed);
    });
}

@end

@interface LNSimpleAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation LNSimpleAppDelegate

- (UISceneConfiguration *)application:(UIApplication *)application
configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
                               options:(UISceneConnectionOptions *)options {
    (void)application;
    (void)options;
    UISceneConfiguration *cfg = [[UISceneConfiguration alloc] initWithName:@"Default Configuration"
                                                              sessionRole:connectingSceneSession.role];
    cfg.delegateClass = [LNSimpleSceneDelegate class];
    return cfg;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([LNSimpleAppDelegate class]));
    }
}
