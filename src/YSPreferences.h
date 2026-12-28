#import <Foundation/Foundation.h>

/// 插件开关，存在微信自己的沙盒 NSUserDefaults 里，重签版也能持久保存。
@interface YSPreferences : NSObject

/// 总开关：关掉后长按菜单不出现「转发」
@property (class, nonatomic, assign) BOOL enabled;

/// 转发时是否带定位：默认关（不带），避免把原作者位置扩散出去
@property (class, nonatomic, assign) BOOL includeLocation;

@end
