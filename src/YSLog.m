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
    @synchronized ([NSString class]) {
        [[NSFileManager defaultManager] removeItemAtPath:YSLogFilePath()
                                                   error:nil];
    }
}

static void YSWriteLogLine(NSString *message) {
    // 下载回调/新消息钩子可能在后台线程写日志，加锁防交错损坏
    @synchronized ([NSString class]) {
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
    unsigned long long end = [handle seekToEndOfFile];
    if (end > 5 * 1024 * 1024) { // 防日志无限增长占空间
        [handle truncateFileAtOffset:0];
        [handle seekToFileOffset:0];
    }
    [handle writeData:data];
    [handle synchronizeFile];
    [handle closeFile];
    }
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
    YSWriteLogLine(message);
}

NSString *YSCrashLogFilePath(void) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    return [docs stringByAppendingPathComponent:@"YSForward-crash.log"];
}

static char YSCrashPath[1024];
static int YSCrashFD = -1;
static NSUncaughtExceptionHandler *YSPreviousHandler;

void YSClearCrashLog(void) {
    [[NSFileManager defaultManager] removeItemAtPath:YSCrashLogFilePath()
                                               error:nil];
    if (YSCrashFD >= 0) { close(YSCrashFD); YSCrashFD = -1; }
    if (YSCrashPath[0]) {
        YSCrashFD = open(YSCrashPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    }
}

static void YSWriteCrashHeader(const char *kind) {
    int fd = YSCrashFD;
    if (fd < 0) fd = open(YSCrashPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) return;
    const char *prefix = "\n=== YSForward crash: ";
    write(fd, prefix, strlen(prefix));
    write(fd, kind, strlen(kind));
    write(fd, " ===\n", 5);
    void *frames[64];
    int count = backtrace(frames, 64);
    backtrace_symbols_fd(frames, count, fd);
    write(fd, "\n", 1);
    fsync(fd);
    if (fd != YSCrashFD) close(fd);
}

static void YSSignalHandler(int sig) {
    const char *name = sig == SIGSEGV ? "SIGSEGV" :
                       sig == SIGABRT ? "SIGABRT" :
                       sig == SIGBUS  ? "SIGBUS"  :
                       sig == SIGILL  ? "SIGILL"  :
                       sig == SIGTRAP ? "SIGTRAP" : "SIGFPE";
    YSWriteCrashHeader(name);
    signal(sig, SIG_DFL);
    raise(sig);
}

static void YSExceptionHandler(NSException *exception) {
    NSString *text = [NSString stringWithFormat:
        @"\n=== YSForward crash: NSException %@ reason=%@ ===\n%@\n",
        exception.name, exception.reason,
        [exception.callStackSymbols componentsJoinedByString:@"\n"]];
    const char *utf8 = text.UTF8String;
    int fd = YSCrashFD;
    if (fd < 0 && YSCrashPath[0]) {
        fd = open(YSCrashPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    }
    if (fd >= 0 && utf8) {
        write(fd, utf8, strlen(utf8));
        fsync(fd);
        if (fd != YSCrashFD) close(fd);
    }
    if (YSPreviousHandler && YSPreviousHandler != YSExceptionHandler) {
        YSPreviousHandler(exception);
    }
}

void YSInstallCrashLogger(void) {
    // 不用 dispatch_once：其他插件可能后装覆盖 handler，
    // 每次调用都重装并链式保留原 handler。
    if (!YSCrashPath[0]) {
        strlcpy(YSCrashPath, YSCrashLogFilePath().fileSystemRepresentation,
                sizeof(YSCrashPath));
    }
    if (YSCrashFD < 0) {
        YSCrashFD = open(YSCrashPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    }
    NSUncaughtExceptionHandler *current = NSGetUncaughtExceptionHandler();
    if (current != YSExceptionHandler) {
        YSPreviousHandler = current;
        NSSetUncaughtExceptionHandler(YSExceptionHandler);
    }
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_handler = YSSignalHandler;
    sigemptyset(&action.sa_mask);
    action.sa_flags = 0;
    int signals[] = {SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGFPE, SIGTRAP};
    for (int i = 0; i < 6; i++) {
        struct sigaction old;
        if (sigaction(signals[i], NULL, &old) == 0 &&
            old.sa_handler != YSSignalHandler) {
            sigaction(signals[i], &action, NULL);
        }
    }
    YSLog(@"crash logger installed fd=%d path=%s", YSCrashFD, YSCrashPath);
}
