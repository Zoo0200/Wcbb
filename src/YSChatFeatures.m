#import "YSChatFeatures.h"
#import "YSPreferences.h"
#import "YSLog.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <CommonCrypto/CommonDigest.h>

// 接口名参考公开仓库 cpdd18/chunqing-ios 的自检清单（只取类名/方法名思路，
// 实现为本插件自写）：MessageRevokeMgr onRevokeMsg:、CMessageMgr
// AsyncOnAddMsg:MsgWrap:、BaseMessageCellView operationMenuItems、MMMenuItem
// initWithTitle:、ForwardMessageLogicController forwardNoConfirmForMsgList:toContacts:、
// CContact setM_nsChatRoomMemList:、聊天页 AsyncSendMessage: 系列。

#pragma mark - 记录存储

static NSString *YSRecordsPath(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"YSRecords.plist"];
}

static NSMutableDictionary *YSLoadRecords(void) {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:YSRecordsPath()];
    return dict ? [dict mutableCopy] : [NSMutableDictionary dictionary];
}

static void YSAddRecord(NSString *type, NSString *title, NSString *detail) {
    @synchronized ([NSString class]) {
    @try {
        NSMutableDictionary *all = YSLoadRecords();
        NSMutableArray *list = [all[type] mutableCopy] ?: [NSMutableArray array];
        NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"MM-dd HH:mm";
        [list insertObject:@{
            @"time" : [fmt stringFromDate:[NSDate date]],
            @"title" : title ?: @"",
            @"detail" : detail ?: @"",
        } atIndex:0];
        while (list.count > 200) [list removeLastObject];
        all[type] = list;
        [all writeToFile:YSRecordsPath() atomically:YES];
    } @catch (__unused NSException *e) {}
    }
}

NSArray<NSDictionary *> *YSRecordsForType(NSString *type) {
    @synchronized ([NSString class]) {
        NSArray *list = YSLoadRecords()[type];
        return [list isKindOfClass:[NSArray class]] ? list : @[];
    }
}

void YSClearRecordsForType(NSString *type) {
    @synchronized ([NSString class]) {
        NSMutableDictionary *all = YSLoadRecords();
        [all removeObjectForKey:type];
        [all writeToFile:YSRecordsPath() atomically:YES];
    }
}

#pragma mark - Toast

void YSShowToast(NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = nil;
        for (UIWindowScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (scene.activationState == UISceneActivationStateForegroundActive) {
                window = scene.windows.firstObject;
                break;
            }
        }
        if (!window) window = UIApplication.sharedApplication.windows.firstObject;
        if (!window) return;
        UILabel *label = [[UILabel alloc] init];
        label.text = text;
        label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        label.textColor = UIColor.whiteColor;
        label.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.75];
        label.textAlignment = NSTextAlignmentCenter;
        label.numberOfLines = 2;
        label.layer.cornerRadius = 18;
        label.layer.masksToBounds = YES;
        CGFloat width = MAX(120, MIN(window.bounds.size.width - 48, 340));
        label.frame = CGRectMake((window.bounds.size.width - width) / 2,
                                 window.safeAreaInsets.top + 12, width, 44);
        label.alpha = 0;
        [window addSubview:label];
        [UIView animateWithDuration:0.25 animations:^{ label.alpha = 1; }
            completion:^(__unused BOOL f) {
                [UIView animateWithDuration:0.3 delay:2.2 options:0
                    animations:^{ label.alpha = 0; }
                    completion:^(__unused BOOL f2) { [label removeFromSuperview]; }];
            }];
    });
}

#pragma mark - 安全取值

static id YSSafeValue(id obj, NSString *key) {
    if (!obj || !key) return nil;
    @try { return [obj valueForKey:key]; } @catch (__unused NSException *e) {
        return nil;
    }
}

static NSString *YSSafeString(id obj, NSString *key) {
    id v = YSSafeValue(obj, key);
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

static NSInteger YSSafeInt(id obj, NSString *key) {
    id v = YSSafeValue(obj, key);
    return [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : 0;
}

static NSString *YSTruncate(NSString *s, NSUInteger max) {
    if (s.length <= max) return s ?: @"";
    return [[s substringToIndex:max] stringByAppendingString:@"…"];
}

// 最近消息缓存（防撤回时还原内容）：key=session|msgid 或 session|content 前缀
static NSMutableDictionary *YSMessageCache(void) {
    static NSMutableDictionary *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });
    return cache;
}

static void YSCacheWrap(id wrap) {
    NSString *from = YSSafeString(wrap, @"m_nsFromUsr");
    NSString *content = YSSafeString(wrap, @"m_nsContent");
    NSInteger type = YSSafeInt(wrap, @"m_uiMessageType");
    if (!from.length || !content.length) return;
    NSString *summary = type == 1 ? content
        : [NSString stringWithFormat:@"[消息类型 %ld]", (long)type];
    NSMutableDictionary *cache = YSMessageCache();
    @synchronized (cache) {
    cache[from] = summary;
    id msgId = YSSafeValue(wrap, @"m_n64MesSvrID")
        ?: YSSafeValue(wrap, @"m_uiMesLocalID");
    if (msgId) cache[[msgId description]] = summary;
    if (cache.count > 500) [cache removeAllObjects];
    }
}

static NSString *YSDescribeWrap(id wrap) {
    NSString *from = YSSafeString(wrap, @"m_nsFromUsr") ?: @"";
    NSString *content = YSSafeString(wrap, @"m_nsContent") ?: @"";
    NSInteger type = YSSafeInt(wrap, @"m_uiMessageType");
    if (type == 1 && content.length) {
        return [NSString stringWithFormat:@"%@：%@", from, YSTruncate(content, 60)];
    }
    return [NSString stringWithFormat:@"%@ 发来一条消息（类型 %ld）", from, (long)type];
}

#pragma mark - Hook 基础设施

typedef void (*YSVoidIMP)(id, SEL, id);
typedef void (*YSVoid2IMP)(id, SEL, id, id);
typedef id (*YSIdIMP)(id, SEL);

static YSVoid2IMP YSOrigAddMsg = NULL;
static YSVoidIMP YSOrigRevokeMgr = NULL;
static YSVoidIMP YSOrigRevokeLegacy = NULL;
static YSVoidIMP YSOrigSetMemList = NULL;
static YSIdIMP YSOrigMenuItemsBase = NULL;
static YSIdIMP YSOrigMenuItemsText = NULL;
static YSIdIMP YSOrigMenuItemsVoice = NULL;

static BOOL YSHook(Class cls, NSString *selName, IMP replacement, IMP *original,
                   NSUInteger argCount) {
    if (!cls) {
        YSLog(@"chat hook skip, class nil for %@", selName);
        return NO;
    }
    SEL sel = NSSelectorFromString(selName);
    Method method = NULL;
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    for (unsigned int i = 0; i < count; i++)
        if (method_getName(methods[i]) == sel) method = methods[i];
    free(methods);
    if (!method && class_getInstanceMethod(cls, sel)) {
        YSLog(@"chat hook skip inherited %@ %@ (superclass hook covers)",
              NSStringFromClass(cls), selName);
        return NO;
    }
    if (!method) {
        YSLog(@"chat hook skip, %@ has no %@", NSStringFromClass(cls), selName);
        return NO;
    }
    // 签名校验：参数个数/类型与替换 IMP 不符就不 hook，防版本差异崩溃
    NSMethodSignature *sig = [cls instanceMethodSignatureForSelector:sel];
    if (!sig || sig.numberOfArguments != argCount + 2 ||
        !strchr("v@", sig.methodReturnType[0])) {
        YSLog(@"chat hook skip signature %@ %@ args=%lu want=%lu",
              NSStringFromClass(cls), selName,
              (unsigned long)(sig ? sig.numberOfArguments : 0),
              (unsigned long)(argCount + 2));
        return NO;
    }
    for (NSUInteger i = 2; i < sig.numberOfArguments; i++) {
        char t = [sig getArgumentTypeAtIndex:i][0];
        if (t != '@' && t != 'B' && t != 'c') {
            YSLog(@"chat hook skip argtype %@ %@ idx=%lu type=%c",
                  NSStringFromClass(cls), selName, (unsigned long)i, t);
            return NO;
        }
    }
    if (original) *original = method_getImplementation(method);
    method_setImplementation(method, replacement);
    YSLog(@"chat hook ok %@ %@", NSStringFromClass(cls), selName);
    return YES;
}

static id YSService(NSString *name);
static NSString *YSActiveAccount(void);
static NSString *YSRepeatSession(id wrap, NSString *own);
static id YSNewMessage(unsigned int type);
static BOOL YSPerform(id target, NSString *name, NSArray *args);
static __weak id YSMessageManager;

#pragma mark - 新消息（缓存）

static BOOL YSProtectRevoke(id arg, id fallbackManager);
static void YSObserveGroupMessage(id wrap);
static void YSAddMsg(id self, SEL _cmd, id arg1, id arg2) {
    YSMessageManager = self;
    @try {
        id wrap = [NSStringFromClass([arg2 class]) containsString:@"MessageWrap"]
            ? arg2 : arg1;
        if (wrap) {
            // 部分版本撤回系统消息先走 AsyncOnAddMsg（type=10002）
            if (YSPreferences.antiRevoke &&
                YSSafeInt(wrap, @"m_uiMessageType") == 10002 &&
                YSProtectRevoke(wrap, self)) {
                YSLog(@"revoke protected via addMsg, original kept");
                return;
            }
            YSCacheWrap(wrap);
            YSObserveGroupMessage(wrap);
        }
    } @catch (__unused NSException *e) {}
    if (YSOrigAddMsg) YSOrigAddMsg(self, _cmd, arg1, arg2);
}

#pragma mark - 防撤回（按 chunqing-ios 调用路径：解析 revokemsg ->
// GetMsg:n64SvrID: 取原消息 -> 确认对方发送 -> 拦截不调原方法 ->
// AddLocalMsg 插入 type=10000 本地提示，失败 toast 兜底）

static NSString *YSXMLField(NSString *xml, NSString *name) {
    NSString *open = [NSString stringWithFormat:@"<%@>", name];
    NSString *close = [NSString stringWithFormat:@"</%@>", name];
    NSRange r = [xml rangeOfString:open];
    if (r.location == NSNotFound) return nil;
    NSString *rest = [xml substringFromIndex:NSMaxRange(r)];
    NSRange e = [rest rangeOfString:close];
    if (e.location == NSNotFound) return nil;
    return [[rest substringToIndex:e.location]
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static NSDictionary *YSRevokeInfo(id arg) {
    NSString *xml = [arg isKindOfClass:[NSString class]]
        ? arg : YSSafeString(arg, @"m_nsContent");
    if (!xml.length || xml.length > 1024 * 1024) return nil;
    if (![xml containsString:@"<revokemsg"]) return nil;
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    for (NSString *field in @[@"session", @"newmsgid", @"msgid"]) {
        NSString *v = YSXMLField(xml, field);
        if (v.length) info[field] = v;
    }
    return info.count ? info : nil;
}

static id YSOriginalMessage(id manager, NSString *session, NSString *identifier) {
    if (!manager || !session.length || !identifier.length ||
        identifier.length > 20) return nil;
    for (NSUInteger i = 0; i < identifier.length; i++) {
        unichar c = [identifier characterAtIndex:i];
        if (c < '0' || c > '9') return nil;
    }
    uint64_t messageID = strtoull(identifier.UTF8String, NULL, 10);
    if (!messageID) return nil;
    SEL sel = NSSelectorFromString(@"GetMsg:n64SvrID:");
    if (![manager respondsToSelector:sel]) {
        YSLog(@"revoke GetMsg missing on %@", NSStringFromClass([manager class]));
        return nil;
    }
    NSMethodSignature *sig = [manager methodSignatureForSelector:sel];
    if (!sig || sig.numberOfArguments != 4 || sig.methodReturnType[0] != '@' ||
        [sig getArgumentTypeAtIndex:2][0] != '@' ||
        !strchr("qQ", [sig getArgumentTypeAtIndex:3][0])) {
        YSLog(@"revoke GetMsg signature mismatch");
        return nil;
    }
    @try {
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = manager;
        inv.selector = sel;
        [inv retainArguments];
        [inv setArgument:&session atIndex:2];
        [inv setArgument:&messageID atIndex:3];
        YSLog(@"invoke begin");
        [inv invoke];
        __unsafe_unretained id result = nil;
        [inv getReturnValue:&result];
        YSLog(@"newMessage result=%@", result);
        return result;
    } @catch (__unused NSException *e) { return nil; }
}

static id YSPeerMessage(id manager, id arg, NSDictionary *info, NSString *account) {
    NSString *session = info[@"session"];
    if (!account.length || !session.length || [session isEqual:account]) return nil;
    if ([YSSafeString(arg, @"m_nsFromUsr") isEqual:account] ||
        [YSSafeString(arg, @"m_nsRealChatUsr") isEqual:account]) return nil;
    id original = YSOriginalMessage(manager, session, info[@"newmsgid"]);
    if (!original) return nil;
    if (![YSRepeatSession(original, account) isEqual:session]) return nil;
    NSString *from = YSSafeString(original, @"m_nsFromUsr");
    NSString *real = YSSafeString(original, @"m_nsRealChatUsr");
    if ([from isEqual:account] || [real isEqual:account]) return nil;
    NSString *sender = ([from isEqual:session] &&
        [session hasSuffix:@"@chatroom"]) ? real : from;
    if (!sender.length || [sender hasSuffix:@"@chatroom"]) return nil;
    return original;
}

static NSString *YSRevokeContent(id original) {
    NSInteger type = YSSafeInt(original, @"m_uiMessageType");
    switch (type) {
        case 1: {
            NSString *text = YSSafeString(original, @"m_nsContent") ?: @"";
            // 群聊文本带发送者前缀，剥掉
            NSRange colon = [text rangeOfString:@":\n"];
            if (colon.location != NSNotFound && colon.location < 64)
                text = [text substringFromIndex:NSMaxRange(colon)];
            return text.length ? YSTruncate(text, 60) : @"[空文字]";
        }
        case 3: return @"[图片]";
        case 34: return @"[语音]";
        case 42: return @"[名片]";
        case 43: case 62: return @"[视频]";
        case 47: return @"[表情]";
        case 48: return @"[位置]";
        case 49: return @"[链接/文件/小程序]";
        default: return original ? @"[其他消息]" : @"[未能读取原消息]";
    }
}

static BOOL YSInsertRevokeNotice(id manager, NSDictionary *info,
                                 NSString *own, NSString *summary) {
    NSString *session = info[@"session"];
    if (!manager || !session.length) return NO;
    @try {
        id wrap = YSNewMessage(10000);
        if (!wrap) return NO;
        NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"HH:mm:ss";
        NSString *text = [NSString stringWithFormat:@"%@\n%@",
            [fmt stringFromDate:[NSDate date]], summary];
        [wrap setValue:text forKey:@"m_nsContent"];
        [wrap setValue:session forKey:@"m_nsFromUsr"];
        [wrap setValue:own ?: @"" forKey:@"m_nsToUsr"];
        [wrap setValue:@((uint32_t)NSDate.date.timeIntervalSince1970)
                forKey:@"m_uiCreateTime"];
        BOOL ok = YSPerform(manager, @"AddLocalMsg:MsgWrap:", @[session, wrap]);
        YSLog(@"revoke notice AddLocalMsg ok=%d session=%@", ok, session);
        return ok;
    } @catch (__unused NSException *e) { return NO; }
}

static void YSNotifyRevoke(id manager, id original, NSDictionary *info,
                           NSString *account) {
    dispatch_async(dispatch_get_main_queue(), ^{
        static NSMutableOrderedSet *shown;
        if (!shown) shown = [NSMutableOrderedSet new];
        NSString *key = [NSString stringWithFormat:@"%@|%@|%@",
            account, info[@"session"], info[@"newmsgid"]];
        if ([shown containsObject:key]) return;
        NSString *summary = [NSString stringWithFormat:
            @"对方撤回了一条消息，已保留：%@", YSRevokeContent(original)];
        YSAddRecord(@"revoke", @"拦截一次撤回", summary);
        BOOL inserted = YSInsertRevokeNotice(manager, info, account, summary);
        if (!inserted) YSShowToast(summary);
        if (shown.count >= 128) [shown removeObjectAtIndex:0];
        [shown addObject:key];
        YSLog(@"revoke notified inserted=%d summary=%@", inserted, summary);
    });
}

static BOOL YSProtectRevoke(id arg, id fallbackManager) {
    if (!YSPreferences.antiRevoke) return NO;
    @try {
        NSDictionary *info = YSRevokeInfo(arg);
        NSString *account = YSActiveAccount();
        id manager = YSService(@"CMessageMgr") ?: fallbackManager;
        YSLog(@"revoke check argClass=%@ info=%@ account=%@ mgr=%@",
              arg ? NSStringFromClass([arg class]) : @"(nil)", info,
              account.length ? @"ok" : @"(empty)",
              manager ? NSStringFromClass([manager class]) : @"(nil)");
        if (!info || !account.length) return NO;
        id original = YSPeerMessage(manager, arg, info, account);
        YSLog(@"revoke peer original=%@ type=%ld",
              original ? NSStringFromClass([original class]) : @"(nil)",
              (long)YSSafeInt(original, @"m_uiMessageType"));
        if (!original) return NO;
        YSNotifyRevoke(manager, original, info, account);
        return YES; // 调用方不调原方法，原消息保留
    } @catch (NSException *e) {
        YSLog(@"revoke protect exception %@", e.reason);
        return NO;
    }
}

static void YSRevokeMgr(id self, SEL _cmd, id arg) {
    if (!YSProtectRevoke(arg, YSMessageManager) && YSOrigRevokeMgr)
        YSOrigRevokeMgr(self, _cmd, arg);
}
static void YSRevokeLegacy(id self, SEL _cmd, id arg) {
    if (!YSProtectRevoke(arg, self) && YSOrigRevokeLegacy)
        YSOrigRevokeLegacy(self, _cmd, arg);
}

#pragma mark - 退群监控（按 chunqing-ios 调用路径：成员名单快照持久化对比 ->
// setter/CGroupMgr 写入后延迟 1s 重读 contact -> 群消息到达时节流复查 ->
// 本地 type=10000 系统提示插入群聊，失败 toast 兜底）

static id YSDeclaredValue(id obj, NSString *key);
static id YSCallObject(id target, NSString *name, NSArray *args);
static BOOL YSLookingUpContact; // 仅主线程

static id YSContactFor(NSString *identifier) {
    if (!identifier.length) return nil;
    BOOL main = NSThread.isMainThread, outer = YSLookingUpContact;
    if (main) YSLookingUpContact = YES;
    id contact = YSCallObject(YSService(@"CContactMgr"),
                              @"getContactByName:", @[identifier]);
    if (main) YSLookingUpContact = outer;
    return contact;
}

static NSString *YSContactDisplayName(NSString *identifier) {
    id contact = YSContactFor(identifier);
    NSString *name = YSSafeString(contact, @"m_nsRemark");
    if (!name.length)
        name = YSCallObject(contact, @"getContactDisplayName", @[]);
    if (![name isKindOfClass:[NSString class]] || !name.length)
        name = YSSafeString(contact, @"m_nsNickName");
    return name.length ? name : (identifier ?: @"");
}

// 名单格式：分号分隔字符串（也兼容数组/集合），去空白、去重、限长
static NSArray<NSString *> *YSParseMemberList(id value) {
    NSArray *parts = nil;
    if ([value isKindOfClass:[NSString class]])
        parts = [value componentsSeparatedByString:@";"];
    else if ([value isKindOfClass:[NSArray class]])
        parts = value;
    else if ([value isKindOfClass:[NSSet class]] ||
             [value isKindOfClass:[NSOrderedSet class]])
        parts = [value allObjects];
    NSMutableOrderedSet *members = [NSMutableOrderedSet orderedSet];
    for (id part in parts) {
        if (![part isKindOfClass:[NSString class]]) continue;
        NSString *name = [part stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (name.length && name.length <= 128) [members addObject:name];
    }
    return members.array;
}

static NSString *YSMemberSnapshotPath(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"YSGroupMembers.plist"];
}

// 快照：{账号: {群: [成员]}}，仅主线程访问
static NSMutableDictionary *YSMemberSnapshots(NSString *account) {
    static NSMutableDictionary *all;
    static NSString *loadedAccount;
    if (!all) {
        NSDictionary *stored = [NSDictionary
            dictionaryWithContentsOfFile:YSMemberSnapshotPath()];
        all = stored ? [stored mutableCopy] : [NSMutableDictionary dictionary];
    }
    if (![loadedAccount isEqual:account]) loadedAccount = [account copy];
    NSMutableDictionary *mine = all[account];
    if (![mine isKindOfClass:[NSMutableDictionary class]]) {
        mine = [all[account] isKindOfClass:[NSDictionary class]]
            ? [all[account] mutableCopy] : [NSMutableDictionary dictionary];
        all[account] = mine;
    }
    return mine;
}

static void YSSaveMemberSnapshots(NSString *account) {
    static BOOL pending;
    if (pending) return;
    pending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        pending = NO;
        NSDictionary *stored = [NSDictionary
            dictionaryWithContentsOfFile:YSMemberSnapshotPath()];
        NSMutableDictionary *all = stored ? [stored mutableCopy]
                                          : [NSMutableDictionary dictionary];
        all[account] = [YSMemberSnapshots(account) copy];
        BOOL ok = [all writeToFile:YSMemberSnapshotPath() atomically:YES];
        YSLog(@"quit snapshot saved ok=%d groups=%lu", ok,
              (unsigned long)[YSMemberSnapshots(account) count]);
    });
}

static BOOL YSInsertGroupNotice(NSString *group, NSString *text,
                                NSString *account) {
    id manager = YSService(@"CMessageMgr") ?: YSMessageManager;
    if (!manager || !group.length || !text.length || !account.length)
        return NO;
    @try {
        id wrap = YSNewMessage(10000);
        if (!wrap) return NO;
        NSString *escaped = [[[text
            stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"]
            stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"]
            stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
        [wrap setValue:escaped forKey:@"m_nsContent"];
        [wrap setValue:group forKey:@"m_nsFromUsr"];
        [wrap setValue:account forKey:@"m_nsToUsr"];
        [wrap setValue:@((uint32_t)NSDate.date.timeIntervalSince1970)
                forKey:@"m_uiCreateTime"];
        BOOL ok = YSPerform(manager, @"AddLocalMsg:MsgWrap:", @[group, wrap]);
        YSLog(@"quit notice AddLocalMsg ok=%d group=%@", ok, group);
        return ok;
    } @catch (__unused NSException *e) { return NO; }
}

// 对比快照，返回退群者（不含自己，最多 10）；部分加载的残缺名单不误报
static NSArray<NSString *> *YSRecordMembers(NSString *account,
                                            NSString *group, id list) {
    NSArray<NSString *> *members = YSParseMemberList(list);
    if (!members.count) return @[];
    NSMutableDictionary *snapshots = YSMemberSnapshots(account);
    NSArray *before = YSParseMemberList(snapshots[group]);
    if ([before isEqual:members]) return @[];
    if (before.count && (members.count * 2 < before.count ||
        ([before containsObject:account] &&
         ![members containsObject:account]))) {
        YSLog(@"quit partial list ignored group=%@ before=%lu now=%lu",
              group, (unsigned long)before.count,
              (unsigned long)members.count);
        return @[];
    }
    snapshots[group] = members;
    YSSaveMemberSnapshots(account);
    YSLog(@"quit members group=%@ before=%lu now=%lu", group,
          (unsigned long)before.count, (unsigned long)members.count);
    if (!before.count) return @[]; // 首次只建快照
    NSSet *remaining = [NSSet setWithArray:members];
    NSMutableArray *departed = [NSMutableArray array];
    for (NSString *member in before)
        if (![remaining containsObject:member] &&
            ![member isEqual:account])
            [departed addObject:member];
    if (departed.count * 2 > before.count) {
        YSLog(@"quit mass departure ignored group=%@ departed=%lu",
              group, (unsigned long)departed.count);
        return @[];
    }
    return [departed subarrayWithRange:
        NSMakeRange(0, MIN(departed.count, (NSUInteger)10))];
}

static void YSCheckGroupMembers(NSString *group, BOOL force) {
    if (![group hasSuffix:@"@chatroom"] || !YSPreferences.quitMonitor)
        return;
    NSString *account = YSActiveAccount();
    if (!account.length) return;
    static NSMutableDictionary<NSString *, NSNumber *> *lastCheck;
    static NSString *lastAccount;
    if (![lastAccount isEqual:account]) {
        lastAccount = [account copy];
        lastCheck = nil;
    }
    if (!lastCheck) lastCheck = [NSMutableDictionary dictionary];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!force && lastCheck[group] &&
        now - lastCheck[group].doubleValue < 15) return;
    if (lastCheck.count >= 512) [lastCheck removeAllObjects];
    lastCheck[group] = @(now);
    id list = YSDeclaredValue(YSContactFor(group), @"m_nsChatRoomMemList");
    if (![list conformsToProtocol:@protocol(NSCopying)]) {
        YSLog(@"quit check no member list group=%@ listClass=%@", group,
              list ? NSStringFromClass([list class]) : @"(nil)");
        return;
    }
    NSArray<NSString *> *departed =
        YSRecordMembers(account, group, [list copy]);
    for (NSString *member in departed) {
        NSString *name = YSContactDisplayName(member);
        NSString *text = [NSString stringWithFormat:
            @"「%@」已不在群聊中（退出或被移出）", name];
        YSAddRecord(@"quit", text, group);
        if (!YSInsertGroupNotice(group, text, account))
            YSShowToast(text);
        YSLog(@"quit detected group=%@ member=%@ name=%@", group, member,
              name);
    }
}

// setter 写入后名单/用户名可能还没填好，收集 1 秒再统一检查
static void YSCheckMembersSoon(id contact) {
    static NSHashTable *pending;
    static BOOL scheduled;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!pending)
            pending = [NSHashTable hashTableWithOptions:
                NSPointerFunctionsWeakMemory |
                NSPointerFunctionsObjectPointerPersonality];
        [pending addObject:contact];
        if (scheduled) return;
        scheduled = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                       dispatch_get_main_queue(), ^{
            NSArray *items = pending.allObjects;
            [pending removeAllObjects];
            scheduled = NO;
            NSMutableSet *seen = [NSMutableSet set];
            for (id item in items) {
                NSString *group = [item isKindOfClass:[NSString class]]
                    ? item : YSSafeString(item, @"m_nsUsrName");
                if (![group hasSuffix:@"@chatroom"] ||
                    [seen containsObject:group]) continue;
                [seen addObject:group];
                YSCheckGroupMembers(group, YES);
            }
        });
    });
}

static void YSSetMemList(id self, SEL _cmd, id newValue) {
    if (YSOrigSetMemList) YSOrigSetMemList(self, _cmd, newValue);
    @try {
        if (![newValue isKindOfClass:[NSString class]] ||
            ![(NSString *)newValue length]) return;
        if (!YSPreferences.quitMonitor ||
            (NSThread.isMainThread && YSLookingUpContact)) return;
        YSCheckMembersSoon(self);
    } @catch (__unused NSException *e) {}
}

typedef void (*YSGroupMgrIMP)(id, SEL, id, id, BOOL);
static YSGroupMgrIMP YSOrigGroupMgrSet = NULL;
static void YSGroupMgrSet(id self, SEL _cmd, id contact, id list,
                          BOOL notify) {
    if (YSOrigGroupMgrSet)
        YSOrigGroupMgrSet(self, _cmd, contact, list, notify);
    @try {
        if (contact && YSPreferences.quitMonitor)
            YSCheckMembersSoon(contact);
    } @catch (__unused NSException *e) {}
}

// 群消息到达时节流复查（名单变化不一定走 setter）
static void YSObserveGroupMessage(id wrap) {
    if (!wrap || !YSPreferences.quitMonitor) return;
    NSString *from = YSSafeString(wrap, @"m_nsFromUsr");
    NSString *to = YSSafeString(wrap, @"m_nsToUsr");
    NSString *group = [from hasSuffix:@"@chatroom"] ? from : to;
    if (![group hasSuffix:@"@chatroom"]) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        @try { YSCheckGroupMembers(group, NO); }
        @catch (__unused NSException *e) {}
    });
}

#pragma mark - 长按菜单：复读 / 语音转发
// 调用路径对照 cpdd18/chunqing-ios 的 Forwarding 实现核对（接口名/顺序/参数），
// 代码为本插件自写等价实现。

static const void *kYSWrapKey = &kYSWrapKey;
static const void *kYSMenuMarkKey = &kYSMenuMarkKey;
static const void *kYSFlowKey = &kYSFlowKey;
static id YSLastWrap = nil;

// 只读已声明的属性/ivar，避免 KVC 缺键抛异常的开销
static id YSDeclaredValue(id obj, NSString *key) {
    if (!obj || !key.length) return nil;
    BOOL declared = [obj respondsToSelector:NSSelectorFromString(key)];
    for (Class cls = object_getClass(obj); !declared && cls;
         cls = class_getSuperclass(cls)) {
        declared = class_getInstanceVariable(cls, key.UTF8String) != NULL ||
            class_getInstanceVariable(cls,
                [@"_" stringByAppendingString:key].UTF8String) != NULL;
    }
    return declared ? YSSafeValue(obj, key) : nil;
}

// 通用对象参数调用：签名校验后 NSInvocation（参数全为对象）
static id YSCallObject(id target, NSString *name, NSArray *args) {
    SEL sel = NSSelectorFromString(name);
    @try {
        if (![target respondsToSelector:sel]) return nil;
        NSMethodSignature *sig = [target methodSignatureForSelector:sel];
        if (!sig || sig.numberOfArguments != args.count + 2 ||
            sig.methodReturnType[0] != '@') return nil;
        for (NSUInteger i = 2; i < sig.numberOfArguments; i++) {
            char t = [sig getArgumentTypeAtIndex:i][0];
            if (t != '@' && t != '#') return nil;
            if (t == '#' && !object_isClass(args[i - 2])) return nil;
        }
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = target;
        inv.selector = sel;
        [inv retainArguments];
        for (NSUInteger i = 0; i < args.count; i++) {
            id a = args[i] == [NSNull null] ? nil : args[i];
            [inv setArgument:&a atIndex:i + 2];
        }
        YSLog(@"invoke begin");
        [inv invoke];
        __unsafe_unretained id result = nil;
        [inv getReturnValue:&result];
        YSLog(@"newMessage result=%@", result);
        return result;
    } @catch (__unused NSException *e) { return nil; }
}

static BOOL YSPerform(id target, NSString *name, NSArray *args) {
    SEL sel = NSSelectorFromString(name);
    @try {
        if (![target respondsToSelector:sel]) return NO;
        NSMethodSignature *sig = [target methodSignatureForSelector:sel];
        if (!sig || sig.numberOfArguments != args.count + 2 ||
            !strchr("vBcCsSiIlLqQ@", sig.methodReturnType[0])) return NO;
        for (NSUInteger i = 2; i < sig.numberOfArguments; i++)
            if ([sig getArgumentTypeAtIndex:i][0] != '@') return NO;
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = target;
        inv.selector = sel;
        [inv retainArguments];
        for (NSUInteger i = 0; i < args.count; i++) {
            id a = args[i] == [NSNull null] ? nil : args[i];
            [inv setArgument:&a atIndex:i + 2];
        }
        [inv invoke];
        return YES;
    } @catch (__unused NSException *e) { return NO; }
}

static id YSService(NSString *name) {
    Class cls = NSClassFromString(name);
    if (!cls) return nil;
    for (NSString *entry in @[@"currentContext", @"activeUserContext"]) {
        id ctx = YSCallObject(NSClassFromString(@"MMContext"), entry, @[]);
        id svc = YSCallObject(ctx, @"getService:", @[cls]);
        if (svc) return svc;
    }
    id center = YSCallObject(NSClassFromString(@"MMServiceCenter"),
                             @"defaultCenter", @[]);
    return YSCallObject(center, @"getService:", @[cls]);
}

static NSString *YSActiveAccount(void) {
    id selfContact = YSCallObject(YSService(@"CContactMgr"),
                                  @"getSelfContact", @[]);
    return YSSafeString(selfContact, @"m_nsUsrName") ?: @"";
}

static BOOL YSIsMessage(id value) {
    if (!value || !YSDeclaredValue(value, @"m_uiMessageType")) return NO;
    if (YSSafeInt(value, @"m_uiMessageType") <= 0) return NO;
    for (NSString *key in @[@"m_nsContent", @"m_nsFromUsr", @"m_nsToUsr"])
        if ([YSDeclaredValue(value, key) isKindOfClass:[NSString class]])
            return YES;
    return NO;
}

static id YSWrapFromCell(id cell) {
    if (!cell) return nil;
    // 直取：cell.viewModel.messageWrap（方法调用，非 KVC）
    id direct = YSCallObject(YSCallObject(cell, @"viewModel", @[]),
                             @"messageWrap", @[]);
    if (YSIsMessage(direct)) {
        YSLog(@"wrap hit via viewModel.messageWrap type=%ld",
              (long)YSSafeInt(direct, @"m_uiMessageType"));
        return direct;
    }
    NSMutableArray *queue = [NSMutableArray arrayWithObject:cell];
    NSHashTable *seen = [NSHashTable
        hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality |
                             NSPointerFunctionsStrongMemory];
    for (NSUInteger i = 0; i < queue.count && i < 64; i++) {
        id obj = queue[i];
        if ([seen containsObject:obj]) continue;
        [seen addObject:obj];
        if (YSIsMessage(obj)) return obj;
        for (NSString *key in @[@"messageWrap", @"m_messageWrap", @"m_msgWrap",
                                @"_msgWrap", @"_messageWrap"]) {
            id wrap = YSDeclaredValue(obj, key);
            if (YSIsMessage(wrap)) {
                YSLog(@"wrap hit via BFS %@", key);
                return wrap;
            }
        }
        for (NSString *key in @[@"m_viewModel", @"viewModel",
                                @"m_messageViewModel", @"messageViewModel",
                                @"parentViewModel", @"m_parentViewModel",
                                @"parentModel", @"m_parentModel", @"m_parent",
                                @"parent", @"_delegate", @"m_delegate",
                                @"delegate"]) {
            id next = YSDeclaredValue(obj, key);
            if (next && next != obj && ![seen containsObject:next])
                [queue addObject:next];
        }
    }
    YSLog(@"wrap not found cell=%@", NSStringFromClass([cell class]));
    return nil;
}

#pragma mark 菜单项构造（initWithTitle: -> _target -> setAction: -> _menuType -> setIconImage:）

static id YSMakeMenuItem(id target, NSString *title, SEL action,
                         NSInteger menuType, NSString *symbol) {
    Class cls = NSClassFromString(@"MMMenuItem");
    if (!cls) return nil;
    id item = YSCallObject([cls alloc], @"initWithTitle:", @[title]);
    if (!item) { YSLog(@"menu item init failed title=%@", title); return nil; }
    BOOL okTarget = NO;
    for (NSString *key in @[@"_target", @"target"]) {
        @try { [item setValue:target forKey:key]; okTarget = YES; break; }
        @catch (__unused NSException *e) {}
    }
    BOOL okAction = NO;
    SEL setAction = NSSelectorFromString(@"setAction:");
    NSMethodSignature *sig = [item methodSignatureForSelector:setAction];
    if ([item respondsToSelector:setAction] && sig.numberOfArguments == 3 &&
        [sig getArgumentTypeAtIndex:2][0] == ':') {
        @try {
            NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
            inv.target = item;
            inv.selector = setAction;
            [inv retainArguments];
            [inv setArgument:&action atIndex:2];
            [inv invoke];
            okAction = YES;
        } @catch (__unused NSException *e) {}
    }
    if (!okTarget || !okAction) {
        YSLog(@"menu item target/action failed title=%@ target=%d action=%d",
              title, okTarget, okAction);
        return nil;
    }
    @try { [item setValue:@(menuType) forKey:@"_menuType"]; }
    @catch (__unused NSException *e) {}
    // 图标：裸 SF Symbol，只调 setIconImage:（不加配置/模板渲染/KVC 兜底键）
    UIImage *icon = [UIImage systemImageNamed:symbol];
    BOOL iconOK = icon && YSPerform(item, @"setIconImage:", @[icon]);
    objc_setAssociatedObject(item, kYSMenuMarkKey, NSStringFromSelector(action),
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(item, kYSFlowKey, target,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    id readIcon = YSSafeValue(item, @"iconImage");
    YSLog(@"menu item title=%@ menuType=%@ iconSet=%d iconRead=%@ size=%@",
          title, YSSafeValue(item, @"_menuType"), iconOK,
          readIcon ? NSStringFromClass([readIcon class]) : @"(nil)",
          [readIcon isKindOfClass:[UIImage class]]
              ? NSStringFromCGSize(((UIImage *)readIcon).size) : @"-");
    return item;
}

#pragma mark 复读发送

static NSArray<NSString *> *YSRepeatTextSelectors(void) {
    return @[@"AsyncSendMessage:replyingMsg:referPartialInfo:isPasted:",
             @"AsyncSendMessage:replyingMsg:isPasted:",
             @"AsyncSendMessage:"];
}

static NSMethodSignature *YSRepeatTextSignature(id controller, NSString *name) {
    SEL sel = NSSelectorFromString(name);
    if (![controller respondsToSelector:sel]) return nil;
    NSMethodSignature *sig = [controller methodSignatureForSelector:sel];
    NSUInteger expected = [name componentsSeparatedByString:@":"].count + 1;
    if (!sig || sig.numberOfArguments != expected ||
        !strchr("vBcCsSiIlLqQ@", sig.methodReturnType[0])) return nil;
    for (NSUInteger i = 2; i < sig.numberOfArguments; i++) {
        BOOL flag = [name hasSuffix:@"isPasted:"] &&
                    i == sig.numberOfArguments - 1;
        char t = [sig getArgumentTypeAtIndex:i][0];
        if (flag ? !strchr("Bc", t) : t != '@') return nil;
    }
    return sig;
}

static BOOL YSCanRepeatText(id obj) {
    for (NSString *name in YSRepeatTextSelectors())
        if (YSRepeatTextSignature(obj, name)) return YES;
    return NO;
}

static id YSFindChatController(id source) {
    if (!source) return nil;
    NSMutableArray *queue = [NSMutableArray arrayWithObject:source];
    NSHashTable *seen = [NSHashTable
        hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality |
                             NSPointerFunctionsStrongMemory];
    for (NSUInteger i = 0; i < queue.count && i < 40; i++) {
        id obj = queue[i];
        if ([seen containsObject:obj]) continue;
        [seen addObject:obj];
        if (YSCanRepeatText(obj)) return obj;
        for (NSString *key in @[@"viewController", @"m_viewController",
                                @"_delegate", @"m_delegate", @"delegate"]) {
            id next = YSSafeValue(obj, key);
            if (next && next != obj) [queue addObject:next];
        }
        if ([obj isKindOfClass:[UIResponder class]]) {
            id next = [(UIResponder *)obj nextResponder];
            if (next) [queue addObject:next];
        }
    }
    return nil;
}

static NSString *YSRepeatText(id wrap) {
    NSString *text = YSSafeString(wrap, @"m_nsContent") ?: @"";
    if ([YSSafeString(wrap, @"m_nsFromUsr") hasSuffix:@"@chatroom"]) {
        NSRange d = [text rangeOfString:@":\n"];
        if (d.location != NSNotFound && d.location < 100) {
            NSString *prefix = [text substringToIndex:d.location];
            NSString *real = YSSafeString(wrap, @"m_nsRealChatUsr");
            if ((real.length && [prefix isEqual:real]) ||
                [prefix hasPrefix:@"wxid_"])
                text = [text substringFromIndex:NSMaxRange(d)];
        }
    }
    return text;
}

static NSString *YSRepeatSession(id wrap, NSString *own) {
    NSString *from = YSSafeString(wrap, @"m_nsFromUsr") ?: @"";
    NSString *to = YSSafeString(wrap, @"m_nsToUsr") ?: @"";
    if ([from hasSuffix:@"@chatroom"]) return from;
    if ([to hasSuffix:@"@chatroom"]) return to;
    if (!own.length) return @"";
    if ([from isEqual:own]) return to;
    if ([to isEqual:own]) return from;
    return @"";
}

static id YSNewMessage(unsigned int type) {
    Class cls = NSClassFromString(@"CMessageWrap");
    SEL sel = NSSelectorFromString(@"initWithMsgType:");
    NSMethodSignature *sig = [cls instanceMethodSignatureForSelector:sel];
    if (!sig || sig.numberOfArguments != 3 ||
        sig.methodReturnType[0] != '@') return nil;
    const char *t = [sig getArgumentTypeAtIndex:2];
    if (!strchr("iIlLqQ@", t[0])) return nil;
    @try {
        id allocated = [cls alloc];
        YSLog(@"newMessage allocated=%@", allocated);
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = allocated;
        inv.selector = sel;
        [inv retainArguments];
        uint64_t wide = type;
        id boxed = @(type);
        NSUInteger width = 0;
        if (t[0] != '@') NSGetSizeAndAlignment(t, &width, NULL);
        if (t[0] != '@' && width != sizeof(type) && width != sizeof(wide))
            return nil;
        void *arg = t[0] == '@' ? (void *)&boxed
            : (width == sizeof(wide) ? (void *)&wide : (void *)&type);
        [inv setArgument:arg atIndex:2];
        YSLog(@"newMessage invoke begin type=%u", type);
        [inv invoke];
        __unsafe_unretained id result = nil;
        [inv getReturnValue:&result];
        YSLog(@"newMessage result=%@", result);
        return result;
    } @catch (__unused NSException *e) { return nil; }
}

static void YSPrepareWrap(id wrap, NSString *own, NSString *session) {
    @try { [wrap setValue:own forKey:@"m_nsFromUsr"]; } @catch (__unused NSException *e) {}
    @try { [wrap setValue:session forKey:@"m_nsToUsr"]; } @catch (__unused NSException *e) {}
    @try { [wrap setValue:@1 forKey:@"m_uiStatus"]; } @catch (__unused NSException *e) {}
    @try {
        [wrap setValue:@((uint32_t)NSDate.date.timeIntervalSince1970)
                forKey:@"m_uiCreateTime"];
    } @catch (__unused NSException *e) {}
}

// 兜底：CMessageMgr AddMsg:MsgWrap: 新建 type=1 wrap 发送
static BOOL YSSubmitTextViaManager(id wrap, NSString *text) {
    NSString *own = YSActiveAccount();
    NSString *session = YSRepeatSession(wrap, own);
    id mgr = YSService(@"CMessageMgr");
    YSLog(@"repeat fallback mgr=%@ own=%@ session=%@",
          mgr ? NSStringFromClass([mgr class]) : @"(nil)", own, session);
    if (!mgr || !own.length || !session.length || !text.length) return NO;
    @try {
        YSLog(@"repeat step newMessage");
        id fresh = YSNewMessage(1);
        YSLog(@"repeat step fresh=%@", fresh);
        if (!fresh) return NO;
        YSPrepareWrap(fresh, own, session);
        YSLog(@"repeat step prepared");
        [fresh setValue:text forKey:@"m_nsContent"];
        YSLog(@"repeat step AddMsg begin");
        BOOL ok = YSPerform(mgr, @"AddMsg:MsgWrap:", @[session, fresh]);
        YSLog(@"repeat AddMsg ok=%d", ok);
        return ok;
    } @catch (__unused NSException *e) { return NO; }
}

#pragma mark 语音数据准备（先备好再弹 picker）

static NSNumber *YSRegexNumber(NSString *xml, NSString *pattern) {
    if (!xml.length) return nil;
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:pattern options:0 error:NULL];
    NSTextCheckingResult *m = [re firstMatchInString:xml options:0
                                               range:NSMakeRange(0, xml.length)];
    if (!m || m.numberOfRanges < 2) return nil;
    return @([[xml substringWithRange:[m rangeAtIndex:1]] longLongValue]);
}

// 返回 @{data,duration,format}，失败 nil 并写日志
static NSDictionary *YSPrepareVoice(id src) {
    id info = YSSafeValue(src, @"m_extendInfoWithMsgType");
    NSMutableArray *candidates = [NSMutableArray array];
    NSArray *paths = @[
        YSCallObject(NSClassFromString(@"CMessageWrap"),
                     @"getPathOfAudio:", @[src]) ?: [NSNull null],
        YSSafeValue(src, @"m_nsVoicePath") ?: [NSNull null],
        YSCallObject(src, @"getVoicePath", @[]) ?: [NSNull null],
    ];
    for (id p in paths)
        if ([p isKindOfClass:[NSString class]] ||
            [p isKindOfClass:[NSURL class]] ||
            [p isKindOfClass:[NSData class]])
            [candidates addObject:p];
    id endFlag = YSSafeValue(info, @"m_uiVoiceEndFlag");
    BOOL incomplete = [endFlag isKindOfClass:[NSNumber class]] &&
                      ![endFlag boolValue];
    if (!incomplete) {
        for (id bytes in @[YSSafeValue(src, @"m_dtVoice") ?: [NSNull null],
                           YSSafeValue(info, @"m_dtVoice") ?: [NSNull null]])
            if ([bytes isKindOfClass:[NSData class]])
                [candidates addObject:bytes];
    }
    NSData *data = nil;
    for (id cand in candidates) {
        if ([cand isKindOfClass:[NSData class]]) data = cand;
        else if ([cand isKindOfClass:[NSURL class]])
            data = [NSData dataWithContentsOfURL:cand];
        else if ([cand isKindOfClass:[NSString class]] && [cand length])
            data = [NSData dataWithContentsOfFile:cand];
        if (data.length) break;
        data = nil;
    }
    NSString *xml = YSSafeString(src, @"m_nsContent") ?: @"";
    NSNumber *duration = YSRegexNumber(xml, @"voicelength=[\"']([0-9]+)");
    if (!duration.unsignedIntValue)
        duration = YSSafeValue(src, @"m_uiVoiceTime");
    if (![duration isKindOfClass:[NSNumber class]] ||
        !duration.unsignedIntValue)
        duration = YSSafeValue(info, @"m_uiVoiceTime");
    NSNumber *format = YSRegexNumber(xml, @"voiceformat=[\"']([0-9]+)");
    if (!format) format = YSSafeValue(info, @"m_uiVoiceFormat");
    if (![format isKindOfClass:[NSNumber class]])
        format = YSSafeValue(src, @"m_uiVoiceFormat");
    YSLog(@"voice prepare data=%lu duration=%@ format=%@ candidates=%lu",
          (unsigned long)data.length, duration, format,
          (unsigned long)candidates.count);
    if (!data.length || ![duration isKindOfClass:[NSNumber class]] ||
        !duration.unsignedIntValue ||
        ![format isKindOfClass:[NSNumber class]])
        return nil;
    return @{@"data" : data, @"duration" : duration, @"format" : format};
}

static NSString *YSMD5Hex(NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_MD5(data.bytes, (CC_LONG)data.length, digest);
#pragma clang diagnostic pop
    NSMutableString *value = [NSMutableString string];
    for (NSUInteger i = 0; i < sizeof(digest); i++)
        [value appendFormat:@"%02x", digest[i]];
    return value;
}

// 新建 type=34 wrap + CExtendInfoOfVoiceMsg -> AddLocalMsg -> 写文件 -> ResendVoiceMsg
static BOOL YSSubmitVoice(NSDictionary *voice, NSString *own,
                          NSString *session) {
    NSData *data = voice[@"data"];
    unsigned int duration = [voice[@"duration"] unsignedIntValue];
    NSNumber *format = voice[@"format"];
    id mgr = YSService(@"CMessageMgr");
    if (!mgr || !own.length || !session.length || !data.length ||
        !duration || !format) {
        YSLog(@"voice submit precondition fail mgr=%@ own=%@ session=%@",
              mgr, own, session);
        return NO;
    }
    SEL resendSel = NSSelectorFromString(@"ResendVoiceMsg:MsgWrap:");
    id sender = nil;
    NSMethodSignature *sig = nil;
    for (id cand in @[mgr, YSService(@"AudioSender") ?: [NSNull null]]) {
        if (cand == [NSNull null] || ![cand respondsToSelector:resendSel])
            continue;
        NSMethodSignature *s = [cand methodSignatureForSelector:resendSel];
        if (s.numberOfArguments == 4 && strchr("vBcC", s.methodReturnType[0]) &&
            [s getArgumentTypeAtIndex:2][0] == '@' &&
            [s getArgumentTypeAtIndex:3][0] == '@') {
            sender = cand;
            sig = s;
            break;
        }
    }
    if (!sender) {
        YSLog(@"voice ResendVoiceMsg signature unavailable");
        return NO;
    }
    id wrap = YSNewMessage(34);
    id extra = [[NSClassFromString(@"CExtendInfoOfVoiceMsg") alloc] init];
    if (!wrap || !extra) {
        YSLog(@"voice wrap/extra unavailable wrap=%@ extra=%@", wrap, extra);
        return NO;
    }
    @try {
        YSPrepareWrap(wrap, own, session);
        [wrap setValue:@"" forKey:@"m_nsMsgSource"];
        [extra setValue:@(duration) forKey:@"m_uiVoiceTime"];
        [extra setValue:format forKey:@"m_uiVoiceFormat"];
        [extra setValue:@1 forKey:@"m_uiVoiceEndFlag"];
        [extra setValue:data forKey:@"m_dtVoice"];
        [extra setValue:wrap forKey:@"m_refMessageWrap"];
        [wrap setValue:extra forKey:@"m_extendInfoWithMsgType"];
        @try { [wrap setValue:data forKey:@"m_dtVoice"]; }
        @catch (__unused NSException *e) {}
        [wrap setValue:[NSString stringWithFormat:
            @"<msg><voicemsg voicelength=\"%u\" voiceformat=\"%u\" forwardflag=\"0\" /></msg>",
            duration, format.unsignedIntValue] forKey:@"m_nsContent"];
    } @catch (NSException *e) {
        YSLog(@"voice wrap setup exception %@", e.reason);
        return NO;
    }
    BOOL inserted = YSPerform(mgr, @"AddLocalMsg:MsgWrap:", @[session, wrap]);
    NSNumber *localID = YSSafeValue(wrap, @"m_uiMesLocalID");
    YSLog(@"voice AddLocalMsg inserted=%d localID=%@", inserted, localID);
    if (!inserted || !localID.unsignedIntValue) return NO;
    NSString *destination = YSCallObject(
        NSClassFromString(@"CMessageWrap"), @"getPathOfAudio:", @[wrap]);
    if (![destination isKindOfClass:[NSString class]] ||
        !destination.length) {
        NSString *docs = NSSearchPathForDirectoriesInDomains(
            NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *dir = [docs stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@/Audio/%@",
                YSMD5Hex(own), YSMD5Hex(session)]];
        destination = [dir stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%u.aud", localID.unsignedIntValue]];
    }
    BOOL ready = destination.isAbsolutePath &&
        [NSFileManager.defaultManager
            createDirectoryAtPath:destination.stringByDeletingLastPathComponent
            withIntermediateDirectories:YES attributes:nil error:NULL] &&
        [data writeToFile:destination options:NSDataWritingAtomic error:NULL];
    YSLog(@"voice file ready=%d dest=%@", ready, destination);
    if (!ready) return NO;
    @try { [wrap setValue:destination forKey:@"m_nsVoicePath"]; }
    @catch (__unused NSException *e) {}
    @try {
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = sender;
        inv.selector = resendSel;
        [inv retainArguments];
        [inv setArgument:&session atIndex:2];
        [inv setArgument:&wrap atIndex:3];
        [inv invoke];
        if (sig.methodReturnType[0] != 'v') {
            BOOL accepted = NO;
            [inv getReturnValue:&accepted];
            YSLog(@"voice ResendVoiceMsg accepted=%d sender=%@", accepted,
                  NSStringFromClass([sender class]));
            return accepted;
        }
        YSLog(@"voice ResendVoiceMsg called sender=%@",
              NSStringFromClass([sender class]));
        return YES;
    } @catch (NSException *e) {
        YSLog(@"voice resend exception %@", e.reason);
        return NO;
    }
}

#pragma mark 语音转发 flow（picker delegate）

static UIViewController *YSPresenterForSource(id source);
@interface YSVoiceFlow : NSObject
@property (nonatomic, copy) NSDictionary *voice;
@property (nonatomic, copy) NSString *account;
@property (nonatomic, weak) UIViewController *presenter;
@property (nonatomic) BOOL finished;
@end

static id YSActiveVoiceFlow = nil;
@implementation YSVoiceFlow
- (void)OnSelectSession:(id)contact
    SessionSelectController:(UIViewController *)picker {
    if (self.finished) return;
    NSString *session = YSSafeString(contact, @"m_nsUsrName");
    YSLog(@"voice picker selected session=%@", session);
    if (!session.length) return;
    session = [session copy];
    id label = YSCallObject(contact, @"getContactDisplayName", @[])
        ?: YSSafeValue(contact, @"m_nsNickName");
    NSString *name = [label isKindOfClass:[NSString class]] &&
                     [label length] ? label : session;
    self.finished = YES;
    YSVoiceFlow *flow = self;
    UIViewController *presenter = self.presenter;
    YSLog(@"voice confirm dismiss begin presenter=%@", presenter);
    [picker.navigationController dismissViewControllerAnimated:YES
        completion:^{
            YSLog(@"voice confirm dismiss done presenter=%@ window=%@ presented=%@",
                  presenter, presenter.viewIfLoaded.window,
                  presenter.presentedViewController);
            UIViewController *host = presenter;
            if (!host.viewIfLoaded.window || host.presentedViewController)
                host = YSPresenterForSource(nil);
            if (!host.viewIfLoaded.window ||
                host.presentedViewController) {
                YSLog(@"voice confirm skipped presenter unavailable");
                if (YSActiveVoiceFlow == flow) YSActiveVoiceFlow = nil;
                return;
            }
            // host used below
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:@"转发语音"
                message:[NSString stringWithFormat:
                    @"将这条语音发送给「%@」？", name]
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"取消"
                style:UIAlertActionStyleCancel
                handler:^(__unused UIAlertAction *a) {
                    if (YSActiveVoiceFlow == flow) YSActiveVoiceFlow = nil;
                }]];
            [alert addAction:[UIAlertAction actionWithTitle:@"发送"
                style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
                    BOOL ok = YSSubmitVoice(flow.voice, flow.account, session);
                    if (YSActiveVoiceFlow == flow) YSActiveVoiceFlow = nil;
                    YSLog(@"voice submit ok=%d session=%@", ok, session);
                    YSShowToast(ok ? @"语音已转发"
                                   : @"语音转发失败（已记日志）");
                }]];
            YSLog(@"voice confirm present begin");
            [host presentViewController:alert animated:YES
                                  completion:^{ YSLog(@"voice confirm presented"); }];
        }];
}
- (void)OnSelectSessions:(NSArray *)contacts
    SessionSelectController:(UIViewController *)picker {
    YSLog(@"voice picker selected sessions count=%lu",
          (unsigned long)contacts.count);
    if ([contacts isKindOfClass:[NSArray class]] && contacts.count == 1)
        [self OnSelectSession:contacts.firstObject
            SessionSelectController:picker];
}
- (void)OnSelectSessionCancel:(UIViewController *)picker {
    self.finished = YES;
    if (YSActiveVoiceFlow == self) YSActiveVoiceFlow = nil;
    YSLog(@"voice picker cancelled");
    if (picker.navigationController.presentingViewController &&
        !picker.navigationController.isBeingDismissed)
        [picker.navigationController dismissViewControllerAnimated:YES
                                                          completion:nil];
}
@end

static UIViewController *YSPresenterForSource(id source) {
    if ([source isKindOfClass:[UIResponder class]]) {
        for (UIResponder *item = source; item; item = item.nextResponder)
            if ([item isKindOfClass:[UIViewController class]])
                return (UIViewController *)item;
    }
    UIWindow *window = [source isKindOfClass:[UIView class]]
        ? ((UIView *)source).window : nil;
    if (!window) {
        for (UIWindowScene *scene in
             UIApplication.sharedApplication.connectedScenes)
            if (scene.activationState ==
                UISceneActivationStateForegroundActive) {
                window = scene.windows.firstObject;
                break;
            }
    }
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    return top;
}

@interface NSObject (YSChatActions)
- (void)ys_repeatMessage:(id)sender;
- (void)ys_voiceForward:(id)sender;
@end

@implementation NSObject (YSChatActions)

- (void)ys_repeatMessage:(id)sender {
    @try {
        static NSTimeInterval lastTap = 0;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (now - lastTap < 0.65) return;
        lastTap = now;
        // action 时从同一 cell 重新解析 wrap（与仓库一致），保存值兜底
        id wrap = YSWrapFromCell(self)
            ?: objc_getAssociatedObject(self, kYSWrapKey) ?: YSLastWrap;
        NSInteger type = YSSafeInt(wrap, @"m_uiMessageType");
        NSString *text = YSRepeatText(wrap);
        YSLog(@"repeat action wrap=%@ type=%ld textLen=%lu",
              wrap ? NSStringFromClass([wrap class]) : @"(nil)",
              (long)type, (unsigned long)text.length);
        if (!text.length) {
            YSShowToast(@"复读失败：没拿到文本");
            return;
        }
        id controller = YSFindChatController(self);
        YSLog(@"repeat controller=%@",
              controller ? NSStringFromClass([controller class]) : @"(nil)");
        if (controller) {
            for (NSString *name in YSRepeatTextSelectors()) {
                NSMethodSignature *sig =
                    YSRepeatTextSignature(controller, name);
                if (!sig) continue;
                NSInvocation *inv =
                    [NSInvocation invocationWithMethodSignature:sig];
                inv.target = controller;
                inv.selector = NSSelectorFromString(name);
                [inv retainArguments];
                [inv setArgument:&text atIndex:2];
                id empty = nil;
                BOOL pasted = NO;
                for (NSUInteger i = 3; i < sig.numberOfArguments; i++) {
                    BOOL flag = [name hasSuffix:@"isPasted:"] &&
                                i == sig.numberOfArguments - 1;
                    [inv setArgument:flag ? (void *)&pasted
                                          : (void *)&empty
                             atIndex:i];
                }
                [inv invoke];
                YSLog(@"repeat sent via %@ controller=%@", name,
                      NSStringFromClass([controller class]));
                return;
            }
        }
        if (YSSubmitTextViaManager(wrap, text)) return;
        YSShowToast(@"复读失败：未找到发送接口（已记日志）");
    } @catch (NSException *e) {
        YSLog(@"repeat exception %@", e.reason);
    }
}

- (void)ys_voiceForward:(id)sender {
    @try {
        id wrap = YSWrapFromCell(self)
            ?: objc_getAssociatedObject(self, kYSWrapKey) ?: YSLastWrap;
        NSInteger type = YSSafeInt(wrap, @"m_uiMessageType");
        UIViewController *presenter = YSPresenterForSource(self);
        NSString *account = YSActiveAccount();
        YSLog(@"voice forward action wrap=%@ type=%ld presenter=%@ account=%@",
              wrap ? NSStringFromClass([wrap class]) : @"(nil)", (long)type,
              presenter ? NSStringFromClass([presenter class]) : @"(nil)",
              account);
        if (!wrap || type != 34 || !presenter.viewIfLoaded.window ||
            presenter.presentedViewController || !account.length) {
            YSShowToast(@"语音转发失败：没拿到语音消息");
            return;
        }
        // 先备好语音数据，成功才弹 picker
        NSDictionary *voice = YSPrepareVoice(wrap);
        if (!voice) {
            YSShowToast(@"语音尚未缓存，请先完整播放后再转发");
            return;
        }
        Class pickerCls = NSClassFromString(@"SessionSelectController");
        UIViewController *picker = [[pickerCls alloc] init];
        if (![picker isKindOfClass:[UIViewController class]]) {
            YSShowToast(@"语音转发接口未找到（已记日志）");
            return;
        }
        YSVoiceFlow *flow = [[YSVoiceFlow alloc] init];
        YSActiveVoiceFlow = flow;
        flow.voice = voice;
        flow.account = account;
        flow.presenter = presenter;
        if (!YSPerform(picker, @"setM_delegate:", @[flow])) {
            YSLog(@"voice picker setM_delegate failed");
            YSShowToast(@"语音转发接口未找到（已记日志）");
            return;
        }
        @try {
            [picker setValue:@0 forKey:@"confirmType"];
            [picker setValue:@NO forKey:@"m_bMultiSelect"];
            [picker setValue:@NO forKey:@"m_bShowMultiSelectRightBtn"];
            [picker setValue:@YES forKey:@"m_bKeepCurViewAfterSelect"];
        } @catch (NSException *e) {
            YSLog(@"voice picker setup exception %@", e.reason);
            YSShowToast(@"语音转发设置不可用（已记日志）");
            return;
        }
        picker.title = @"选择转发会话";
        objc_setAssociatedObject(picker, kYSFlowKey, flow,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        Class navCls = NSClassFromString(@"MMUINavigationController");
        if (![navCls isSubclassOfClass:[UINavigationController class]])
            navCls = [UINavigationController class];
        UINavigationController *nav =
            [[navCls alloc] initWithRootViewController:picker];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [presenter presentViewController:nav animated:YES completion:^{
            YSLog(@"voice picker presented presenter=%@",
                  NSStringFromClass([presenter class]));
        }];
    } @catch (NSException *e) {
        YSLog(@"voice forward exception %@", e.reason);
    }
}

@end

static BOOL YSHasMenuItem(NSArray *items, SEL action) {
    for (id item in items)
        if ([objc_getAssociatedObject(item, kYSMenuMarkKey)
                isEqual:NSStringFromSelector(action)])
            return YES;
    return NO;
}

static BOOL YSHasTitle(id items, NSString *needle) {
    if (![items isKindOfClass:[NSArray class]]) return NO;
    for (id it in (NSArray *)items) {
        NSString *t = YSSafeString(it, @"title") ?: @"";
        if ([t containsString:needle]) return YES;
    }
    return NO;
}
static id YSMenuItems(id self, SEL _cmd, YSIdIMP original) {
    id incoming = original ? original(self, _cmd) : nil;
    @try {
        if (incoming && ![incoming isKindOfClass:[NSArray class]])
            return incoming;
        if (!YSPreferences.repeatMenu && !YSPreferences.voiceForward)
            return incoming;
        id wrap = YSWrapFromCell(self);
        NSInteger type = YSSafeInt(wrap, @"m_uiMessageType");
        NSMutableArray *list = [incoming mutableCopy]
            ?: [NSMutableArray array];
        static BOOL dumpedNative = NO;
        if (!dumpedNative && list.count > 0) {
            dumpedNative = YES;
            id native = list.firstObject;
            id nIcon = YSSafeValue(native, @"iconImage");
            YSLog(@"native menu item class=%@ title=%@ menuType=%@ icon=%@ size=%@",
                  NSStringFromClass([native class]),
                  YSSafeValue(native, @"title"),
                  YSSafeValue(native, @"_menuType"),
                  nIcon ? NSStringFromClass([nIcon class]) : @"(nil)",
                  [nIcon isKindOfClass:[UIImage class]]
                      ? NSStringFromCGSize(((UIImage *)nIcon).size) : @"-");
        }
        if (wrap) {
            YSLastWrap = wrap;
            objc_setAssociatedObject(self, kYSWrapKey, wrap,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        BOOL isTextCell = [NSStringFromClass([self class])
            containsString:@"TextMessageCellView"];
        BOOL isVoiceCell = [NSStringFromClass([self class])
            containsString:@"VoiceMessageCellView"];
        if (YSPreferences.repeatMenu && (type == 1 || isTextCell) &&
            !YSHasMenuItem(incoming, @selector(ys_repeatMessage:)) && !YSHasTitle(incoming, @"复读")) {
            id item = YSMakeMenuItem(self, @"复读 +1",
                                     @selector(ys_repeatMessage:),
                                     21067, @"repeat");
            if (item) [list addObject:item];
        }
        if (YSPreferences.voiceForward && (type == 34 || isVoiceCell) &&
            !YSHasMenuItem(incoming, @selector(ys_voiceForward:)) && !YSHasTitle(incoming, @"转发语音")) {
            id item = YSMakeMenuItem(self, @"转发语音",
                                     @selector(ys_voiceForward:),
                                     21068, @"arrowshape.turn.up.right");
            if (item) [list addObject:item];
        }
        YSLog(@"menu items cell=%@ wrap=%@ type=%ld count=%lu",
              NSStringFromClass([self class]),
              wrap ? NSStringFromClass([wrap class]) : @"(nil)",
              (long)type, (unsigned long)list.count);
        return list.count > [incoming count] ? list : incoming;
    } @catch (__unused NSException *e) {
        return incoming;
    }
}

static id YSMenuItemsBase(id self, SEL _cmd) {
    return YSMenuItems(self, _cmd, YSOrigMenuItemsBase);
}
static id YSMenuItemsText(id self, SEL _cmd) {
    return YSMenuItems(self, _cmd, YSOrigMenuItemsText);
}
static id YSMenuItemsVoice(id self, SEL _cmd) {
    return YSMenuItems(self, _cmd, YSOrigMenuItemsVoice);
}

// 富文本封面长按菜单入口（仓库同款）：showMenuWithItems: 先注入再调原方法
static YSVoidIMP YSOrigShowMenu = NULL;
static void YSShowMenu(id self, SEL _cmd, id items) {
    id merged = items;
    @try {
        if ((YSPreferences.repeatMenu || YSPreferences.voiceForward) &&
            [items isKindOfClass:[NSArray class]]) {
            // 复用菜单注入逻辑：把 incoming 当作原数组
            BOOL hasOurs = NO;
            for (id it in (NSArray *)items) {
                NSString *t = YSSafeString(it, @"title") ?: @"";
                if ([t containsString:@"复读"] || [t containsString:@"转发语音"])
                    hasOurs = YES;
            }
            merged = hasOurs ? items : YSMenuItems(self, _cmd, NULL);
            // YSMenuItems 无原数组时只含我们的项，需与 incoming 合并去重
            NSMutableArray *all = [items mutableCopy];
            for (id item in ([merged isKindOfClass:[NSArray class]]
                                  ? (NSArray *)merged : @[]))
                if (![all containsObject:item]) [all addObject:item];
            merged = all;
        }
    } @catch (__unused NSException *e) { merged = items; }
    if (YSOrigShowMenu) YSOrigShowMenu(self, _cmd, merged);
}

#pragma mark - 安装

void YSInstallChatFeatures(void) {
    @synchronized ([NSObject class]) {
    // 类可能延迟加载：可重复调用，已装的跳过，未装的重试
    if (!YSOrigAddMsg)
        YSHook(NSClassFromString(@"CMessageMgr"), @"AsyncOnAddMsg:MsgWrap:",
               (IMP)YSAddMsg, (IMP *)&YSOrigAddMsg, 2);
    if (!YSOrigRevokeMgr)
        YSHook(NSClassFromString(@"MessageRevokeMgr"), @"onRevokeMsg:",
               (IMP)YSRevokeMgr, (IMP *)&YSOrigRevokeMgr, 1);
    if (!YSOrigRevokeLegacy)
        YSHook(NSClassFromString(@"CMessageMgr"), @"onRevokeMsg:",
               (IMP)YSRevokeLegacy, (IMP *)&YSOrigRevokeLegacy, 1);
    if (!YSOrigSetMemList)
        YSHook(NSClassFromString(@"CContact"), @"setM_nsChatRoomMemList:",
               (IMP)YSSetMemList, (IMP *)&YSOrigSetMemList, 1);
    if (!YSOrigGroupMgrSet)
        YSHook(NSClassFromString(@"CGroupMgr"),
               @"setContact:chatRoomMemList:isNotify:",
               (IMP)YSGroupMgrSet, (IMP *)&YSOrigGroupMgrSet, 3);
    if (!YSOrigMenuItemsBase)
        YSHook(NSClassFromString(@"BaseMessageCellView"), @"operationMenuItems",
               (IMP)YSMenuItemsBase, (IMP *)&YSOrigMenuItemsBase, 0);
    if (!YSOrigMenuItemsText)
        YSHook(NSClassFromString(@"TextMessageCellView"), @"operationMenuItems",
               (IMP)YSMenuItemsText, (IMP *)&YSOrigMenuItemsText, 0);
    if (!YSOrigMenuItemsVoice)
        YSHook(NSClassFromString(@"VoiceMessageCellView"), @"operationMenuItems",
               (IMP)YSMenuItemsVoice, (IMP *)&YSOrigMenuItemsVoice, 0);
    if (!YSOrigShowMenu)
        YSHook(NSClassFromString(@"MMRichTextCoverView"), @"showMenuWithItems:",
               (IMP)YSShowMenu, (IMP *)&YSOrigShowMenu, 1);
    YSLog(@"chat hooks add=%d revoke=%d legacy=%d mem=%d groupMgr=%d menuBase=%d menuText=%d menuVoice=%d",
          YSOrigAddMsg != NULL, YSOrigRevokeMgr != NULL,
          YSOrigRevokeLegacy != NULL, YSOrigSetMemList != NULL,
          YSOrigGroupMgrSet != NULL,
          YSOrigMenuItemsBase != NULL, YSOrigMenuItemsText != NULL,
          YSOrigMenuItemsVoice != NULL);
    }
}
