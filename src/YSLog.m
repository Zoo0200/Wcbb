#import "YSLog.h"
#import <execinfo.h>
#import <signal.h>
#import <fcntl.h>
#import <unistd.h>
#import <string.h>

NSString *YSLogFilePath(void) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    return [docs stringByAppendingPathComponent:@"YSForward.log"];
}

void YSClearLog(void) {
    [[NSFileManager defaultManager] removeItemAtPath:YSLogFilePath() error:nil];
}

static void YSWriteLogLine(NSString *message) {
    NSString *path = YSLogFilePath();
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"MM-dd HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"%@ %@\n",
                      [formatter stringFromDate:[NSDate date]], message];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!handle) {
        [data writeToFile:path atomically:YES];
        return;
    }
    [handle seekToEndOfFile];
    [handle writeData:data];
    [handle synchronizeFile];
    [handle closeFile];
}

void YSLogSync(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[YSForward] %@", message);
    YSWriteLogLine(message);
}

void YSLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[YSForward] %@", message);
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.zoo0200.ysforward.log",
                                      DISPATCH_QUEUE_SERIAL);
    });
    dispatch_async(queue, ^{
        NSString *path = YSLogFilePath();
        NSFileManager *fm = [NSFileManager defaultManager];
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        if ([attrs fileSize] > 1024 * 1024) {
            [fm removeItemAtPath:path error:nil];
        }
        NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
        formatter.dateFormat = @"MM-dd HH:mm:ss";
        NSString *line = [NSString stringWithFormat:@"%@ %@\n",
                          [formatter stringFromDate:[NSDate date]], message];
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        if (![fm fileExistsAtPath:path]) {
            [data writeToFile:path atomically:YES];
            return;
        }
        NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
        [handle seekToEndOfFile];
        [handle writeData:data];
        [handle closeFile];
    });
}

NSString *YSCrashLogFilePath(void) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    return [docs stringByAppendingPathComponent:@"YSForward-crash.log"];
}

static char YSCrashPath[1024];
static NSUncaughtExceptionHandler *YSPreviousHandler;

static void YSWriteCrashHeader(const char *kind) {
    int fd = open(YSCrashPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) return;
    write(fd, "\n=== YSForward crash: ", 23);
    write(fd, kind, strlen(kind));
    write(fd, " ===\n", 5);
    void *frames[64];
    int count = backtrace(frames, 64);
    backtrace_symbols_fd(frames, count, fd);
    write(fd, "\n", 1);
    close(fd);
}

static void YSSignalHandler(int sig) {
    const char *name = sig == SIGSEGV ? "SIGSEGV" :
                       sig == SIGABRT ? "SIGABRT" :
                       sig == SIGBUS  ? "SIGBUS"  :
                       sig == SIGILL  ? "SIGILL"  : "SIGFPE";
    YSWriteCrashHeader(name);
    signal(sig, SIG_DFL);
    raise(sig);
}

static void YSExceptionHandler(NSException *exception) {
    NSString *text = [NSString stringWithFormat:
        @"\n=== YSForward crash: NSException %@ reason=%@ ===\n%@\n",
        exception.name, exception.reason,
        [exception.callStackSymbols componentsJoinedByString:@"\n"]];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:
                            YSCrashLogFilePath()];
    if (!handle) {
        [text writeToFile:YSCrashLogFilePath() atomically:YES
                 encoding:NSUTF8StringEncoding error:nil];
    } else {
        [handle seekToEndOfFile];
        [handle writeData:[text dataUsingEncoding:NSUTF8StringEncoding]];
        [handle closeFile];
    }
    if (YSPreviousHandler) YSPreviousHandler(exception);
}

void YSInstallCrashLogger(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        strlcpy(YSCrashPath, YSCrashLogFilePath().fileSystemRepresentation,
                sizeof(YSCrashPath));
        YSPreviousHandler = NSGetUncaughtExceptionHandler();
        NSSetUncaughtExceptionHandler(YSExceptionHandler);
        signal(SIGSEGV, YSSignalHandler);
        signal(SIGABRT, YSSignalHandler);
        signal(SIGBUS, YSSignalHandler);
        signal(SIGILL, YSSignalHandler);
        signal(SIGFPE, YSSignalHandler);
    });
}
