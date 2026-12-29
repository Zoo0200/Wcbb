#import <Foundation/Foundation.h>

/// 插件开关，存在微信自己的沙盒 NSUserDefaults 里，重签版也能持久保存。
@interface YSPreferences : NSObject

/// 朋友圈转发总开关（默认开）
@property (class, nonatomic, assign) BOOL enabled;
/// 转发时是否带定位（默认关）
@property (class, nonatomic, assign) BOOL includeLocation;
/// 消息防撤回（默认开：拦截撤回并保留原消息）
@property (class, nonatomic, assign) BOOL antiRevoke;
/// 长按菜单「复读」（默认关）
@property (class, nonatomic, assign) BOOL repeatMenu;
/// 语音消息长按「转发」（默认关）
@property (class, nonatomic, assign) BOOL voiceForward;
/// 群聊退群监控（默认关）
@property (class, nonatomic, assign) BOOL quitMonitor;
/// 旧版红包记录开关（功能已去除，仅保留键兼容）
@property (class, nonatomic, assign) BOOL paymentRecord;

@end
