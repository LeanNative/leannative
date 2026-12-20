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

/// The menu "Actions" of the menu bar, where the shell lists the view's keys (`decor.key`), as it would open now.
- (NSMenu *)actions {
    for (NSMenuItem *top in NSApp.mainMenu.itemArray)
        if ([top.submenu.title isEqualToString:@"Actions"]) { [top.submenu update]; return top.submenu; }
    return nil;
}

/// Chooses what "Actions" lists under this title, as its key would; for a test. NO when it is not there, or greyed.
- (BOOL)chooseAction:(NSString *)title {
    NSMenu *menu = [self actions];
    NSInteger i = [menu indexOfItemWithTitle:title];
    if (i < 0 || ![menu itemAtIndex:i].enabled) return NO;
    [menu performActionForItemAtIndex:i];
    return YES;
}

/// What a test reads: what is there, without a picture of the screen. `menu`: the icon's, `✓ ` before a checked one. `keys`: each line of "Actions" as
/// `<modifiers><key> <title>`, with `-` before one that is greyed.
- (NSDictionary *)state {
    NSMutableArray *menu = [NSMutableArray array], *keys = [NSMutableArray array];
    for (NSMenuItem *i in _item.menu.itemArray) if (!i.isSeparatorItem) [menu addObject:i.state == NSControlStateValueOn ? [@"✓ " stringByAppendingString:i.title] : i.title];
    for (NSMenuItem *i in [self actions].itemArray) {
        NSEventModifierFlags f = i.keyEquivalentModifierMask;
        [keys addObject:[NSString stringWithFormat:@"%@%@%@%@%@%@ %@", i.enabled ? @"" : @"-", f & NSEventModifierFlagControl ? @"ctrl+" : @"",
            f & NSEventModifierFlagOption ? @"alt+" : @"", f & NSEventModifierFlagShift ? @"shift+" : @"", f & NSEventModifierFlagCommand ? @"cmd+" : @"",
            [self nameOf:i.keyEquivalent], i.title]];
    }
    return @{@"icon": @((BOOL)(_item.visible && _item.button.image != nil)), @"items": @(_item.menu.numberOfItems),
             @"label": _item.button.toolTip ?: @"", @"menu": menu, @"keys": keys,
             @"dock": @((BOOL)(NSApp.activationPolicy == NSApplicationActivationPolicyRegular))};
}

/// A key by the name the app gave it (PROTOCOL.md, `key`).
- (NSString *)nameOf:(NSString *)key {
    if (key.length != 1) return key;
    switch ([key characterAtIndex:0]) {
        case NSUpArrowFunctionKey: return @"up";
        case NSDownArrowFunctionKey: return @"down";
        case NSLeftArrowFunctionKey: return @"left";
        case NSRightArrowFunctionKey: return @"right";
        case NSBackspaceCharacter: case NSDeleteCharacter: return @"delete";
        case NSCarriageReturnCharacter: return @"return";
        case 0x1b: return @"escape";
        default: return key;
    }
}
@end
