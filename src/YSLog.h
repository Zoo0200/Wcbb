#import <Foundation/Foundation.h>

/// 运行日志：写到微信沙盒 Documents/YSForward.log，可在设置页导出
void YSLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
void YSLogSync(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
NSString *YSLogFilePath(void);
void YSClearLog(void);
NSString *YSCrashLogFilePath(void);
void YSInstallCrashLogger(void);
void YSClearCrashLog(void);
