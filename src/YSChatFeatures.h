#import <UIKit/UIKit.h>

/// 聊天类功能：防撤回 / 复读 / 语音转发 / 退群监控 / 红包收款记录。
/// 全部运行时探测微信内部类，找不到就跳过并写日志，绝不瞎调用。
void YSInstallChatFeatures(void);

/// 记录类型：revoke / quit / payment
NSArray<NSDictionary *> *YSRecordsForType(NSString *type);
void YSClearRecordsForType(NSString *type);

/// 顶部小提示（防撤回/退群时用）
void YSShowToast(NSString *text);
