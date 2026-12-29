#import "YSPreferences.h"

static NSString *const kEnabledKey = @"YSForward.enabled";
static NSString *const kIncludeLocationKey = @"YSForward.includeLocation";
static NSString *const kAntiRevokeKey = @"YSForward.antiRevoke";
static NSString *const kRepeatMenuKey = @"YSForward.repeatMenu";
static NSString *const kVoiceForwardKey = @"YSForward.voiceForward";
static NSString *const kQuitMonitorKey = @"YSForward.quitMonitor";
static NSString *const kPaymentRecordKey = @"YSForward.paymentRecord";

@implementation YSPreferences

+ (BOOL)boolForKey:(NSString *)key defaultValue:(BOOL)def {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:key] == nil) return def;
    return [defaults boolForKey:key];
}

+ (BOOL)enabled { return [self boolForKey:kEnabledKey defaultValue:YES]; }
+ (void)setEnabled:(BOOL)v {
    [[NSUserDefaults standardUserDefaults] setBool:v forKey:kEnabledKey];
}
+ (BOOL)includeLocation {
    return [self boolForKey:kIncludeLocationKey defaultValue:NO];
}
+ (void)setIncludeLocation:(BOOL)v {
    [[NSUserDefaults standardUserDefaults] setBool:v forKey:kIncludeLocationKey];
}
+ (BOOL)antiRevoke { return [self boolForKey:kAntiRevokeKey defaultValue:YES]; }
+ (void)setAntiRevoke:(BOOL)v {
    [[NSUserDefaults standardUserDefaults] setBool:v forKey:kAntiRevokeKey];
}
+ (BOOL)repeatMenu { return [self boolForKey:kRepeatMenuKey defaultValue:NO]; }
+ (void)setRepeatMenu:(BOOL)v {
    [[NSUserDefaults standardUserDefaults] setBool:v forKey:kRepeatMenuKey];
}
+ (BOOL)voiceForward {
    return [self boolForKey:kVoiceForwardKey defaultValue:NO];
}
+ (void)setVoiceForward:(BOOL)v {
    [[NSUserDefaults standardUserDefaults] setBool:v forKey:kVoiceForwardKey];
}
+ (BOOL)quitMonitor { return [self boolForKey:kQuitMonitorKey defaultValue:NO]; }
+ (void)setQuitMonitor:(BOOL)v {
    [[NSUserDefaults standardUserDefaults] setBool:v forKey:kQuitMonitorKey];
}
+ (BOOL)paymentRecord {
    return [self boolForKey:kPaymentRecordKey defaultValue:NO];
}
+ (void)setPaymentRecord:(BOOL)v {
    [[NSUserDefaults standardUserDefaults] setBool:v forKey:kPaymentRecordKey];
}

+ (NSDictionary<NSString *, NSString *> *)keyMap {
    return @{
        @"enabled" : kEnabledKey,
        @"includeLocation" : kIncludeLocationKey,
        @"antiRevoke" : kAntiRevokeKey,
        @"repeatMenu" : kRepeatMenuKey,
        @"voiceForward" : kVoiceForwardKey,
        @"quitMonitor" : kQuitMonitorKey,
        @"paymentRecord" : kPaymentRecordKey,
    };
}

+ (NSDictionary *)exportDictionary {
    return @{
        @"app" : @"YSForward",
        @"version" : @1,
        @"enabled" : @(self.enabled),
        @"includeLocation" : @(self.includeLocation),
        @"antiRevoke" : @(self.antiRevoke),
        @"repeatMenu" : @(self.repeatMenu),
        @"voiceForward" : @(self.voiceForward),
        @"quitMonitor" : @(self.quitMonitor),
        @"paymentRecord" : @(self.paymentRecord),
    };
}

+ (NSInteger)importDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return 0;
    NSInteger count = 0;
    NSDictionary *map = [self keyMap];
    for (NSString *name in map) {
        id value = dict[name];
        if ([value isKindOfClass:[NSNumber class]]) {
            [[NSUserDefaults standardUserDefaults] setBool:[value boolValue]
                                                    forKey:map[name]];
            count++;
        }
    }
    return count;
}

@end
