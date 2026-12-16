// The AppKit half of an app that keeps working with its window closed (`mac.*`, LeanNativeShell/Mac.lean): a Mac
// Catalyst app cannot make a menu bar icon or leave the Dock, and a bundle of AppKit inside it can. Built into the app's
// PlugIns only when its manifest says `menuBar := true`, and only for the Mac. `LNMac` loads it and talks to it.
#import <AppKit/AppKit.h>

@interface LNMenuBar : NSObject
@end

@implementation LNMenuBar {
    NSStatusItem *_item;
    void (^_chosen)(NSString *);
}

/// Whether the system opened the app because the person logged in. To be asked while the app launches: the event that
/// says so is the current one only then.
- (BOOL)startedAtLogin {
    NSAppleEventDescriptor *event = NSAppleEventManager.sharedAppleEventManager.currentAppleEvent;
    return event.eventID == kAEOpenApplication &&
        [event paramDescriptorForKeyword:keyAEPropData].enumCodeValue == keyAELaunchedAsLogInItem;
}

/// The icon with its menu, made or changed in place. An item with no id is a line between the others.
- (void)show:(NSDictionary *)menu chosen:(void (^)(NSString *))chosen {
    _chosen = [chosen copy];
    if (!_item) _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    NSImage *image = [NSImage imageWithSystemSymbolName:menu[@"symbol"] accessibilityDescription:menu[@"label"]];
    image.template = YES;
    _item.button.image = image;
    _item.button.title = image ? @"" : menu[@"label"];
    _item.button.toolTip = menu[@"label"];
    NSMenu *m = [NSMenu new];
    m.autoenablesItems = NO;
    for (NSDictionary *row in menu[@"items"]) {
        if ([row[@"id"] length] == 0) { [m addItem:NSMenuItem.separatorItem]; continue; }
        NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:row[@"title"] action:@selector(choose:) keyEquivalent:@""];
        i.target = self;
        i.representedObject = row[@"id"];
        i.enabled = [row[@"enabled"] boolValue];
        i.state = [row[@"checked"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
        [m addItem:i];
    }
    _item.menu = m;
}

- (void)choose:(NSMenuItem *)item { if (_chosen) _chosen(item.representedObject); }

/// Chooses an item as a click would; for a test (`LNMac`, in Debug builds). NO when there is no such item to click.
- (BOOL)press:(NSString *)name {
    for (NSMenuItem *i in _item.menu.itemArray)
        if ([i.representedObject isEqual:name] && i.enabled) { [_item.menu performActionForItemAtIndex:[_item.menu indexOfItem:i]]; return YES; }
    return NO;
}

- (void)dock:(BOOL)shown {
    [NSApp setActivationPolicy:shown ? NSApplicationActivationPolicyRegular : NSApplicationActivationPolicyAccessory];
}
- (void)front { [NSApp activateIgnoringOtherApps:YES]; }
/// Not at once: this is called from a block on the main queue, and `terminate:` waits in a run loop of its own for UIKit to
/// put the window away, which takes the main queue. It waited for itself: five seconds until the system ended the app, or for
/// good. A timer of the run loop is outside the queue.
- (void)quit { [NSApp performSelector:@selector(terminate:) withObject:nil afterDelay:0 inModes:@[NSRunLoopCommonModes]]; }

/// What a test reads: what is there, without a picture of the screen.
- (NSDictionary *)state {
    return @{@"icon": @((BOOL)(_item.visible && _item.button.image != nil)), @"items": @(_item.menu.numberOfItems),
             @"dock": @((BOOL)(NSApp.activationPolicy == NSApplicationActivationPolicyRegular))};
}
@end
