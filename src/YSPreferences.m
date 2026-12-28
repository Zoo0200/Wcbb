#import "YSPreferences.h"

static NSString *const kEnabledKey = @"YSForward.enabled";
static NSString *const kIncludeLocationKey = @"YSForward.includeLocation";

@implementation YSPreferences

+ (BOOL)enabled {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:kEnabledKey] == nil) return YES; // 默认开
    return [defaults boolForKey:kEnabledKey];
}

+ (void)setEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kEnabledKey];
}

+ (BOOL)includeLocation {
    // 默认关：转发不带定位，需要时用户自己打开
    return [[NSUserDefaults standardUserDefaults] boolForKey:kIncludeLocationKey];
}

+ (void)setIncludeLocation:(BOOL)includeLocation {
    [[NSUserDefaults standardUserDefaults] setBool:includeLocation forKey:kIncludeLocationKey];
}

@end
