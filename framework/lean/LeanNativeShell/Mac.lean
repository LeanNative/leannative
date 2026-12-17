import LeanNativeShell.ObjC

/-! # LeanNativeShell.Mac: `LNMac`, in `LNCapabilities.m`

For an app that keeps working on a Mac with its window closed: `menuBar := true` in its manifest and `mac.*` in its
`uses`. Only such an app has any of this, and only its Mac Catalyst build does anything: elsewhere each capability
answers `unsupported`.

**The icon** is drawn by a bundle of AppKit in the app's PlugIns (framework/native/mac/LNMenuBar.m): Catalyst has no
call for it. It is Objective-C, loaded into the app, so there is no second process and no Swift. The app says what
the menu is (`mac.menu`, again whenever it changes) and hears what is chosen as the system event `{"menu":id}`.

**The window.** The app has one. Closing it leaves the app running, which is the system's way for a Catalyst app;
`mac.window` opens it again or closes it. "New Window" is taken out of the File menu, and a second window that the
system brings (a restored one, a drag from the Dock) is closed as it opens. An app started by the person's login
opens with no window.

**The Dock.** With `mac.dock` off, the app is in the Dock while it has a window, and only then.

**Start at login** is the system's own list (`SMAppService.mainAppService`), where the person can turn it off: the
answer is always what the system says now, never what the app asked for last. -/

namespace LeanNativeShell

set_option maxRecDepth 8000 in
def macClass : List Stmt := ("/// An app that keeps working with its window closed (`mac.*`). Declared here, not in LeanNativeShell.h: only an app
/// that uses `mac.*` has it, and `LNApp.m` finds it by name.
@protocol LNMenuBarPlugIn <NSObject>
- (BOOL)startedAtLogin;
- (void)show:(NSDictionary *)menu chosen:(void (^)(NSString *))chosen;
- (BOOL)press:(NSString *)name;
- (BOOL)chooseAction:(NSString *)title;
- (void)dock:(BOOL)shown;
- (void)front;
- (void)quit;
- (NSDictionary *)state;
@end

@interface LNMac : NSObject
+ (instancetype)shared;
- (void)registerLaunch;
- (BOOL)keepsScene:(UIWindowScene *)scene;
- (void)sceneGone;
- (void)run:(NSString *)name args:(NSDictionary *)args answer:(LNAnswer)answer;
@end

@implementation LNMac {
    id<LNMenuBarPlugIn> _bar;
    BOOL _login, _quiet, _dockless;
}
+ (instancetype)shared {
    static LNMac *mac;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mac = [LNMac new]; });
    return mac;
}
/// Before launch ends: the event that says the login opened the app is the current one only now.
- (void)registerLaunch {
#if TARGET_OS_MACCATALYST
    NSBundle *plugIn = [NSBundle bundleWithPath:[NSBundle.mainBundle.builtInPlugInsPath stringByAppendingPathComponent:@\"LNMenuBar.bundle\"]];
    if ([plugIn load]) _bar = [plugIn.principalClass new];
    _login = [_bar startedAtLogin];
#if DEBUG
    if (getenv(\"LN_STARTED_AT_LOGIN\")) _login = YES; // a test cannot log in
#endif
    _quiet = _login;
#endif
}
static NSArray<UIWindowScene *> *LNOwnScenes(void) {
    NSMutableArray *own = [NSMutableArray array];
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if ([s isKindOfClass:UIWindowScene.class] && [s.session.role isEqualToString:UIWindowSceneSessionRoleApplication]) [own addObject:s];
    return own;
}
/// Whether a scene that connects is to have a window: not a second one, and not the first when the login opened the app.
- (BOOL)keepsScene:(UIWindowScene *)scene {
#if TARGET_OS_MACCATALYST
    BOOL second = NO;
    for (UIWindowScene *s in LNOwnScenes()) second = second || s != scene;
    BOOL quiet = _quiet;
    _quiet = NO;
    if (second || quiet) {
        [UIApplication.sharedApplication requestSceneSessionDestruction:scene.session options:nil errorHandler:nil];
        if (quiet && _dockless) [_bar dock:NO];
        return NO;
    }
    if (_dockless) [_bar dock:YES];
#endif
    return YES;
}
- (void)sceneGone {
#if TARGET_OS_MACCATALYST
    if (_dockless && LNOwnScenes().count == 0) [_bar dock:NO];
#endif
}
#if TARGET_OS_MACCATALYST
static NSString *LNLoginStatus(void) {
    switch (SMAppService.mainAppService.status) {
        case SMAppServiceStatusEnabled: return @\"enabled\";
        case SMAppServiceStatusRequiresApproval: return @\"requiresApproval\";
        case SMAppServiceStatusNotFound: return @\"notFound\";
        default: return @\"notRegistered\";
    }
}
#endif
- (void)run:(NSString *)name args:(NSDictionary *)args answer:(LNAnswer)answer {
#if TARGET_OS_MACCATALYST
    if (!_bar) { answer(@{@\"ok\": @NO, @\"error\": @\"unsupported\", @\"detail\": @\"no LNMenuBar.bundle in PlugIns\"}); return; }
    if ([name isEqualToString:@\"mac.menu\"]) {
        NSMutableArray *rows = [NSMutableArray array];
        id items = args[@\"items\"];
        for (id r in [items isKindOfClass:NSArray.class] ? items : @[]) {
            NSDictionary *row = [r isKindOfClass:NSDictionary.class] ? r : @{};
            [rows addObject:@{@\"id\": LNArgString(row, @\"id\") ?: @\"\", @\"title\": LNArgString(row, @\"title\") ?: @\"\",
                              @\"enabled\": LNArgNumber(row, @\"enabled\") ?: @YES, @\"checked\": LNArgNumber(row, @\"checked\") ?: @NO}];
        }
        [_bar show:@{@\"symbol\": LNArgString(args, @\"symbol\") ?: @\"\", @\"label\": LNArgString(args, @\"label\") ?: @\"\", @\"items\": rows}
            chosen:^(NSString *chosen) { [LNStore.shared system:@{@\"menu\": chosen}]; }];
        answer(@{@\"ok\": @YES});
    } else if ([name isEqualToString:@\"mac.window\"]) {
        UIWindowScene *scene = LNOwnScenes().firstObject;
        if ([LNArgNumber(args, @\"shown\") boolValue]) {
            if (_dockless) [_bar dock:YES];
            [UIApplication.sharedApplication requestSceneSessionActivation:scene.session userActivity:nil options:nil errorHandler:nil];
            [_bar front];
        } else if (scene) {
            [UIApplication.sharedApplication requestSceneSessionDestruction:scene.session options:nil errorHandler:nil];
        }
        answer(@{@\"ok\": @YES});
    } else if ([name isEqualToString:@\"mac.dock\"]) {
        _dockless = ![LNArgNumber(args, @\"always\") boolValue];
        [_bar dock:!_dockless || LNOwnScenes().count > 0];
        answer(@{@\"ok\": @YES});
    } else if ([name isEqualToString:@\"mac.login\"]) {
        NSNumber *enable = LNArgNumber(args, @\"enable\");
        NSError *error = nil;
        if (enable) {
            if (enable.boolValue) [SMAppService.mainAppService registerAndReturnError:&error];
            else [SMAppService.mainAppService unregisterAndReturnError:&error];
        }
        NSMutableDictionary *r = [@{@\"ok\": @((BOOL)(error == nil)), @\"status\": LNLoginStatus(), @\"started\": @(_login)} mutableCopy];
        if (error) { r[@\"error\"] = @\"failed\"; r[@\"code\"] = @(error.code); r[@\"detail\"] = error.localizedDescription ?: @\"\"; }
        answer(r);
    } else if ([name isEqualToString:@\"mac.quit\"]) {
        answer(@{@\"ok\": @YES});
        [_bar quit];
    } else {
        NSMutableDictionary *r = [[_bar state] mutableCopy];
        r[@\"ok\"] = @YES;
        r[@\"windows\"] = @(LNOwnScenes().count);
#if DEBUG
        NSString *press = LNArgString(args, @\"press\"); // a test cannot reach the menu bar
        // what the window shows, as VoiceOver would read it: that it came back with its view
        NSMutableArray *words = [NSMutableArray array];
        NSMutableArray<UIView *> *left = [NSMutableArray array];
        for (UIWindowScene *s in LNOwnScenes()) [left addObjectsFromArray:s.windows];
        while (left.count) {
            UIView *v = left.lastObject;
            [left removeLastObject];
            if ([v isKindOfClass:UILabel.class] && ((UILabel *)v).text.length && v.window && !v.isHidden) [words addObject:((UILabel *)v).text];
            [left addObjectsFromArray:v.subviews];
        }
        r[@\"words\"] = words;
        if (press) r[@\"ok\"] = @([_bar press:press]);
        NSString *choose = LNArgString(args, @\"choose\"); // nor the keyboard: what \"Actions\" in the menus lists under this title
        if (choose) r[@\"ok\"] = @([_bar chooseAction:choose]);
#endif
        answer(r);
    }
#else
    answer(@{@\"ok\": @NO, @\"error\": @\"unsupported\"});
#endif
}
@end".splitOn "\n").map fun l => if l.isEmpty then .blank else if l.startsWith "#" then .pp l else .l l

end LeanNativeShell
