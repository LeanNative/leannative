import LeanNativeShell.ObjC

/-! # LeanNativeShell.Calendar: `LNCalendar`, in `LNCapabilities.m`

One event, offered to the person's calendar (`calendar.add`). The system's editor runs in a process of its own: it shows the
event, the person picks the calendar and saves it or not, and the app is told only which. So it needs no permission and no
text in Info.plist, and sees nothing that is in the calendar. -/

namespace LeanNativeShell

set_option maxRecDepth 8000 in
def calendarClass : List Stmt := ("/// `calendar.add`: one editor at a time, and an answer for each.
@interface LNCalendar : NSObject <EKEventEditViewDelegate, UIAdaptivePresentationControllerDelegate>
+ (instancetype)shared;
- (void)add:(NSDictionary *)args answer:(void (^)(NSDictionary *))answer;
@end

@implementation LNCalendar {
    void (^_answer)(NSDictionary *);
    EKEventStore *_store;
    BOOL _left;
}

+ (instancetype)shared {
    static LNCalendar *calendar;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ calendar = [LNCalendar new]; });
    return calendar;
}

/// The rules people use: daily to yearly, every so many, on these days, until a date or so many times. Nil for any other,
/// rather than an event on the wrong days.
+ (nullable EKRecurrenceRule *)rule:(NSString *)text zone:(NSTimeZone *)zone {
    NSDictionary *kinds = @{@\"DAILY\": @(EKRecurrenceFrequencyDaily), @\"WEEKLY\": @(EKRecurrenceFrequencyWeekly), @\"MONTHLY\": @(EKRecurrenceFrequencyMonthly), @\"YEARLY\": @(EKRecurrenceFrequencyYearly)};
    NSDictionary *names = @{@\"SU\": @1, @\"MO\": @2, @\"TU\": @3, @\"WE\": @4, @\"TH\": @5, @\"FR\": @6, @\"SA\": @7};
    NSNumber *kind = nil;
    NSInteger every = 1;
    NSMutableArray *days = nil, *monthDays = nil, *places = nil, *months = nil;
    EKRecurrenceEnd *end = nil;
    for (NSString *part in [text componentsSeparatedByString:@\";\"]) {
        NSArray *p = [part componentsSeparatedByString:@\"=\"];
        if (p.count != 2) return nil;
        NSString *k = [p[0] uppercaseString], *v = [p[1] uppercaseString];
        if ([k isEqualToString:@\"FREQ\"]) kind = kinds[v];
        else if ([k isEqualToString:@\"INTERVAL\"]) every = v.integerValue;
        else if ([k isEqualToString:@\"COUNT\"]) { if (v.integerValue < 1) return nil; end = [EKRecurrenceEnd recurrenceEndWithOccurrenceCount:(NSUInteger)v.integerValue]; }
        else if ([k isEqualToString:@\"UNTIL\"]) {
            NSDateFormatter *f = [NSDateFormatter new];
            f.locale = [NSLocale localeWithLocaleIdentifier:@\"en_US_POSIX\"];
            f.timeZone = [v hasSuffix:@\"Z\"] ? [NSTimeZone timeZoneForSecondsFromGMT:0] : zone;
            f.dateFormat = v.length == 8 ? @\"yyyyMMdd\" : [v hasSuffix:@\"Z\"] ? @\"yyyyMMdd'T'HHmmss'Z'\" : @\"yyyyMMdd'T'HHmmss\";
            NSDate *d = [f dateFromString:v];
            if (!d) return nil;
            // a day means all of it
            end = [EKRecurrenceEnd recurrenceEndWithEndDate:v.length == 8 ? [d dateByAddingTimeInterval:86399] : d];
        } else if ([k isEqualToString:@\"BYDAY\"]) {
            days = [NSMutableArray array];
            for (NSString *d in [v componentsSeparatedByString:@\",\"]) {
                if (d.length < 2) return nil;
                NSNumber *day = names[[d substringFromIndex:d.length - 2]];
                if (!day) return nil;
                [days addObject:[EKRecurrenceDayOfWeek dayOfWeek:day.integerValue weekNumber:[d substringToIndex:d.length - 2].integerValue]];
            }
        } else if ([k isEqualToString:@\"BYMONTHDAY\"] || [k isEqualToString:@\"BYSETPOS\"] || [k isEqualToString:@\"BYMONTH\"]) {
            NSMutableArray *ns = [NSMutableArray array];
            for (NSString *d in [v componentsSeparatedByString:@\",\"]) { if (d.integerValue == 0) return nil; [ns addObject:@(d.integerValue)]; }
            if ([k isEqualToString:@\"BYMONTHDAY\"]) monthDays = ns; else if ([k isEqualToString:@\"BYMONTH\"]) months = ns; else places = ns;
        } else if (![k isEqualToString:@\"WKST\"]) return nil;
    }
    if (!kind || every < 1) return nil;
    EKRecurrenceFrequency frequency = (EKRecurrenceFrequency)kind.integerValue;
    // EventKit raises for parts that do not go with the frequency
    if ((monthDays && frequency != EKRecurrenceFrequencyMonthly) || (months && frequency != EKRecurrenceFrequencyYearly) || (days && frequency == EKRecurrenceFrequencyDaily)) return nil;
    @try {
        return [[EKRecurrenceRule alloc] initRecurrenceWithFrequency:frequency interval:every daysOfTheWeek:days daysOfTheMonth:monthDays monthsOfTheYear:months weeksOfTheYear:nil daysOfTheYear:nil setPositions:places end:end];
    } @catch (NSException *e) { return nil; }
}

+ (nullable UIViewController *)top {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState == UISceneActivationStateUnattached) continue;
        UIViewController *vc = ((UIWindowScene *)scene).keyWindow.rootViewController;
        while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
        if (vc) return vc;
    }
    return nil;
}

- (void)end:(BOOL)saved {
    void (^answer)(NSDictionary *) = _answer;
    _answer = nil;
    _store = nil;
    if (answer) answer(_left ? @{@\"saved\": @(saved), @\"ruleLeftOut\": @YES} : @{@\"saved\": @(saved)});
}

- (void)add:(NSDictionary *)args answer:(void (^)(NSDictionary *))answer {
    NSNumber *start = LNArgNumber(args, @\"start\"), *end = LNArgNumber(args, @\"end\");
    if (!start || !end || end.doubleValue < start.doubleValue) { answer(@{@\"error\": @\"bad-time\"}); return; }
    if (_answer) { answer(@{@\"error\": @\"busy\"}); return; }
    UIViewController *top = [LNCalendar top];
    if (!top) { answer(@{@\"error\": @\"no-window\"}); return; }
    _store = [EKEventStore new];
    EKEvent *event = [EKEvent eventWithEventStore:_store];
    event.title = LNArgString(args, @\"title\") ?: @\"\";
    event.startDate = [NSDate dateWithTimeIntervalSince1970:start.doubleValue];
    event.endDate = [NSDate dateWithTimeIntervalSince1970:end.doubleValue];
    event.allDay = [LNArgNumber(args, @\"allDay\") boolValue];
    NSString *zone = LNArgString(args, @\"zone\"), *url = LNArgString(args, @\"url\"), *rule = LNArgString(args, @\"rule\");
    NSTimeZone *there = zone ? [NSTimeZone timeZoneWithName:zone] : nil;
    if (there && !event.allDay) event.timeZone = there;
    event.location = LNArgString(args, @\"place\");
    event.notes = LNArgString(args, @\"notes\");
    if (url) event.URL = [NSURL URLWithString:url];
    _left = NO;
    if (rule.length) {
        EKRecurrenceRule *r = [LNCalendar rule:rule zone:there ?: NSTimeZone.localTimeZone];
        if (r) event.recurrenceRules = @[r]; else _left = YES;
    }
    EKEventEditViewController *editor = [EKEventEditViewController new];
    editor.eventStore = _store;
    editor.event = event;
    editor.editViewDelegate = self;
    _answer = [answer copy];
    [top presentViewController:editor animated:YES completion:nil];
    editor.presentationController.delegate = self;
}

- (void)eventEditViewController:(EKEventEditViewController *)controller didCompleteWithAction:(EKEventEditViewAction)action {
    [controller dismissViewControllerAnimated:YES completion:nil];
    [self end:action == EKEventEditViewActionSaved];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController { [self end:NO]; }
@end".splitOn "\n").map fun l => if l.isEmpty then .blank else if l.startsWith "#" then .pp l else .l l

end LeanNativeShell
