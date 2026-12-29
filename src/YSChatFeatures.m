#import "YSChatFeatures.h"
#import "YSPreferences.h"
#import "YSLog.h"
#import <objc/runtime.h>
#import <objc/message.h>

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

NSArray<NSDictionary *> *YSRecordsForType(NSString *type) {
    NSArray *list = YSLoadRecords()[type];
    return [list isKindOfClass:[NSArray class]] ? list : @[];
}

void YSClearRecordsForType(NSString *type) {
    NSMutableDictionary *all = YSLoadRecords();
    [all removeObjectForKey:type];
    [all writeToFile:YSRecordsPath() atomically:YES];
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
        CGFloat width = MIN(window.bounds.size.width - 48, 340);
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
    cache[from] = summary;
    id msgId = YSSafeValue(wrap, @"m_n64MesSvrID")
        ?: YSSafeValue(wrap, @"m_uiMesLocalID");
    if (msgId) cache[[msgId description]] = summary;
    if (cache.count > 500) [cache removeAllObjects];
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

#pragma mark - 红包/收款识别（只记录）

static void YSCheckPayment(id wrap) {
    if (!YSPreferences.paymentRecord) return;
    NSString *content = YSSafeString(wrap, @"m_nsContent") ?: @"";
    NSInteger type = YSSafeInt(wrap, @"m_uiMessageType");
    NSString *kind = nil;
    if ([content containsString:@"hongbao"] ||
        [content containsString:@"<wcpayinfo"] ||
        [content containsString:@"sendertitle"]) {
        kind = @"红包";
    }
    if ([content containsString:@"<transferid>"] ||
        [content containsString:@"paysubtype"]) {
        kind = @"转账/收款";
    }
    if (!kind && type == 49 &&
        (YSSafeValue(wrap, @"m_oWCPayInfoItem") ||
         YSSafeString(wrap, @"m_nsTransferID").length)) {
        kind = @"红包/收款";
    }
    if (!kind) return;
    NSString *from = YSSafeString(wrap, @"m_nsFromUsr") ?: @"";
    YSAddRecord(@"payment", [NSString stringWithFormat:@"%@ · %@", kind, from],
                YSTruncate(content, 120));
    YSLog(@"payment recorded kind=%@ from=%@", kind, from);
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

static BOOL YSHook(Class cls, NSString *selName, IMP replacement, IMP *original) {
    if (!cls) {
        YSLog(@"chat hook skip, class nil for %@", selName);
        return NO;
    }
    SEL sel = NSSelectorFromString(selName);
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) {
        YSLog(@"chat hook skip, %@ has no %@", NSStringFromClass(cls), selName);
        return NO;
    }
    if (original) *original = method_getImplementation(method);
    method_setImplementation(method, replacement);
    YSLog(@"chat hook ok %@ %@", NSStringFromClass(cls), selName);
    return YES;
}

#pragma mark - 新消息（缓存 + 红包记录）

static NSString *YSRevokeSummary(id arg);
static void YSAddMsg(id self, SEL _cmd, id arg1, id arg2) {
    @try {
        // AsyncOnAddMsg:MsgWrap: 第二参是 CMessageWrap（也兼容第一参）
        id wrap = [NSStringFromClass([arg2 class]) containsString:@"MessageWrap"]
            ? arg2 : arg1;
        if (wrap) {
            YSCacheWrap(wrap);
            YSCheckPayment(wrap);
            NSString *content = YSSafeString(wrap, @"m_nsContent") ?: @"";
            if ([content containsString:@"revokemsg"]) {
                YSLog(@"revoke sysmsg via addMsg antiRevoke=%d content=%@",
                      YSPreferences.antiRevoke, YSTruncate(content, 120));
                if (YSPreferences.antiRevoke) {
                    YSAddRecord(@"revoke", @"拦截一次撤回",
                                YSRevokeSummary(content));
                    YSShowToast(@"已拦截一次撤回");
                    return;
                }
            }
        }
    } @catch (__unused NSException *e) {}
    if (YSOrigAddMsg) YSOrigAddMsg(self, _cmd, arg1, arg2);
}

#pragma mark - 防撤回

static NSString *YSRevokeSummary(id arg) {
    // arg 可能是 CMessageWrap / NSDictionary / XML 字符串，逐一兼容
    if ([arg isKindOfClass:[NSString class]]) {
        NSString *xml = arg;
        NSString *session = nil;
        NSRange r = [xml rangeOfString:@"<session>"];
        if (r.location != NSNotFound) {
            NSString *rest = [xml substringFromIndex:r.location + r.length];
            NSRange end = [rest rangeOfString:@"</session>"];
            if (end.location != NSNotFound) session = [rest substringToIndex:end.location];
        }
        NSString *cached = session ? YSMessageCache()[session] : nil;
        return cached
            ? [NSString stringWithFormat:@"%@：%@", session, YSTruncate(cached, 60)]
            : YSTruncate(xml, 80);
    }
    if ([arg isKindOfClass:[NSDictionary class]]) {
        NSString *session = arg[@"session"];
        NSString *cached = session ? YSMessageCache()[session] : nil;
        return cached
            ? [NSString stringWithFormat:@"%@：%@", session, YSTruncate(cached, 60)]
            : YSTruncate([arg description], 80);
    }
    if (arg) return YSDescribeWrap(arg);
    return @"未知消息";
}

static void YSHandleRevoke(id self, SEL _cmd, id arg, YSVoidIMP original) {
    @try {
        NSString *summary = YSRevokeSummary(arg);
        YSLog(@"revoke intercepted argClass=%@ summary=%@ antiRevoke=%d",
              arg ? NSStringFromClass([arg class]) : @"(nil)", summary,
              YSPreferences.antiRevoke);
        if (YSPreferences.antiRevoke) {
            YSAddRecord(@"revoke", @"拦截一次撤回", summary);
            YSShowToast([NSString stringWithFormat:@"已拦截撤回：%@", summary]);
            return; // 不调用原方法，原消息保留
        }
    } @catch (__unused NSException *e) {}
    if (original) original(self, _cmd, arg);
}

static void YSRevokeMgr(id self, SEL _cmd, id arg) {
    YSHandleRevoke(self, _cmd, arg, YSOrigRevokeMgr);
}
static void YSRevokeLegacy(id self, SEL _cmd, id arg) {
    YSHandleRevoke(self, _cmd, arg, YSOrigRevokeLegacy);
}

#pragma mark - 退群监控

static NSSet<NSString *> *YSMemberSet(id value) {
    if ([value isKindOfClass:[NSArray class]]) {
        return [NSSet setWithArray:value];
    }
    if ([value isKindOfClass:[NSString class]] && [value length]) {
        NSArray *parts = [value componentsSeparatedByString:@";"];
        return [NSSet setWithArray:parts];
    }
    return [NSSet set];
}

static void YSSetMemList(id self, SEL _cmd, id newValue) {
    @try {
        if (YSPreferences.quitMonitor) {
            NSSet *oldSet = YSMemberSet(YSSafeValue(self, @"m_nsChatRoomMemList"));
            NSSet *newSet = YSMemberSet(newValue);
            if (oldSet.count && newSet.count && newSet.count < oldSet.count) {
                NSMutableSet *left = [oldSet mutableCopy];
                [left minusSet:newSet];
                NSString *room = YSSafeString(self, @"m_nsUsrName")
                    ?: YSSafeString(self, @"m_nsNickName") ?: @"群聊";
                for (NSString *member in left) {
                    if (!member.length) continue;
                    YSAddRecord(@"quit",
                        [NSString stringWithFormat:@"%@ 退出了 %@", member, room], @"");
                    YSShowToast([NSString stringWithFormat:@"%@ 退出了群聊", member]);
                    YSLog(@"quit detected room=%@ member=%@", room, member);
                }
            }
        }
    } @catch (__unused NSException *e) {}
    if (YSOrigSetMemList) YSOrigSetMemList(self, _cmd, newValue);
}

#pragma mark - 长按菜单：复读 / 语音转发

static const void *kYSWrapKey = &kYSWrapKey;
static id YSLastWrap = nil;

static BOOL YSIsWrap(id obj) {
    return obj && [NSStringFromClass([obj class]) containsString:@"MessageWrap"];
}

static id YSWrapFromCell(id cell) {
    NSArray<NSString *> *keys = @[
        @"m_messageWrap", @"messageWrap", @"msgWrap", @"m_oMessageWrap",
        @"m_refMessageWrap", @"m_oSelectedMessageWrap", @"selectedMessageWrap",
        @"m_viewModel", @"viewModel", @"m_messageViewModel", @"messageViewModel",
        @"parentViewModel", @"m_parentViewModel", @"parentModel", @"m_parentModel",
        @"cellData", @"m_cellData", @"messageModel", @"m_messageModel",
        @"m_parent", @"parent", @"delegate", @"_delegate",
    ];
    // BFS 三层：cell -> viewModel -> messageWrap 等路径
    NSMutableArray *queue = [NSMutableArray arrayWithObject:@[cell, @""]];
    NSMutableSet *seen = [NSMutableSet set];
    while (queue.count) {
        NSArray *entry = queue.firstObject;
        [queue removeObjectAtIndex:0];
        id obj = entry[0];
        NSString *path = entry[1];
        if (!obj || [seen containsObject:obj]) continue;
        [seen addObject:obj];
        if ([path componentsSeparatedByString:@"."].count > 3) continue;
        for (NSString *key in keys) {
            id value = YSSafeValue(obj, key);
            if (!value) continue;
            NSString *nextPath = path.length
                ? [NSString stringWithFormat:@"%@.%@", path, key] : key;
            if (YSIsWrap(value)) {
                YSLog(@"wrap hit via %@", nextPath);
                return value;
            }
            if (![value isKindOfClass:[NSString class]] &&
                ![value isKindOfClass:[NSNumber class]] &&
                ![value isKindOfClass:[NSArray class]] &&
                ![value isKindOfClass:[NSDictionary class]]) {
                [queue addObject:@[value, nextPath]];
            }
        }
    }
    // 取不到：dump cell 属性名供下轮定位
    NSMutableArray *names = [NSMutableArray array];
    for (Class cls = [cell class]; cls && cls != [UIView class];
         cls = class_getSuperclass(cls)) {
        unsigned int count = 0;
        objc_property_t *props = class_copyPropertyList(cls, &count);
        for (unsigned int i = 0; i < count; i++) {
            [names addObject:@(property_getName(props[i]))];
        }
        if (props) free(props);
    }
    YSLog(@"wrap not found cell=%@ props=%@",
          NSStringFromClass([cell class]),
          [names componentsJoinedByString:@","]);
    return nil;
}

static id YSMakeMenuItem(id target, NSString *title, SEL action) {
    Class cls = NSClassFromString(@"MMMenuItem");
    if (!cls) return nil;
    id item = nil;
    @try {
        item = ((id (*)(id, SEL, id))objc_msgSend)(
            [cls alloc], NSSelectorFromString(@"initWithTitle:"), title);
    } @catch (__unused NSException *e) {}
    if (!item) return nil;
    BOOL okTarget = NO;
    for (NSString *key in @[@"target", @"_target"]) {
        @try { [item setValue:target forKey:key]; okTarget = YES; break; }
        @catch (__unused NSException *e) {}
    }
    BOOL okAction = NO;
    SEL setAction = NSSelectorFromString(@"setAction:");
    if ([item respondsToSelector:setAction]) {
        @try {
            ((void (*)(id, SEL, SEL))objc_msgSend)(item, setAction, action);
            okAction = YES;
        } @catch (__unused NSException *e) {}
    }
    // 图标：_menuType + setIconImage: SF Symbol（对照 chunqing AddMenuItem）
    BOOL isRepeat = [title isEqualToString:@"复读"];
    @try {
        [item setValue:@(isRepeat ? 21067 : 21068) forKey:@"_menuType"];
    } @catch (__unused NSException *e) {}
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration
        configurationWithPointSize:24 weight:UIImageSymbolWeightRegular];
    UIImage *icon = [[UIImage systemImageNamed:
        isRepeat ? @"repeat" : @"arrowshape.turn.up.right"
        withConfiguration:cfg]
        imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    BOOL iconOK = NO;
    SEL iconSel = NSSelectorFromString(@"setIconImage:");
    if (icon && [item respondsToSelector:iconSel]) {
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(item, iconSel, icon);
            iconOK = YES;
        } @catch (__unused NSException *e) {}
    }
    for (NSString *key in @[@"iconImage", @"_iconImage", @"icon", @"_icon"]) {
        @try { [item setValue:icon forKey:key]; } @catch (__unused NSException *e) {}
    }
    id readIcon = YSSafeValue(item, @"iconImage");
    YSLog(@"menu item title=%@ iconSet=%d menuType=%@ iconRead=%@ size=%@",
          title, iconOK, YSSafeValue(item, @"_menuType"),
          readIcon ? NSStringFromClass([readIcon class]) : @"(nil)",
          [readIcon isKindOfClass:[UIImage class]]
              ? NSStringFromCGSize(((UIImage *)readIcon).size) : @"-");
    if (!okTarget || !okAction) {
        YSLog(@"menu item target/action set failed title=%@", title);
        return nil;
    }
    return item;
}

@interface NSObject (YSChatActions)
- (void)ys_repeatMessage:(id)sender;
- (void)ys_voiceForward:(id)sender;
@end

static id YSLastChatVC = nil;
static BOOL YSCanSend(id obj) {
    for (NSString *name in @[@"AsyncSendMessage:replyingMsg:referPartialInfo:isPasted:",
                             @"AsyncSendMessage:replyingMsg:isPasted:",
                             @"AsyncSendMessage:"]) {
        if ([obj respondsToSelector:NSSelectorFromString(name)]) return YES;
    }
    return NO;
}
static id YSFindChatVC(id source) {
    if (!source) return nil;
    NSMutableArray *queue = [NSMutableArray arrayWithObject:source];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSUInteger i = 0; i < queue.count && i < 60; i++) {
        id obj = queue[i];
        if (!obj || [seen containsObject:obj]) continue;
        [seen addObject:obj];
        if (YSCanSend(obj)) return obj;
        for (NSString *key in @[@"viewController", @"m_viewController",
                                @"_delegate", @"m_delegate", @"delegate",
                                @"m_viewModel", @"parentViewModel"]) {
            id next = YSSafeValue(obj, key);
            if (next && next != obj &&
                ![next isKindOfClass:[NSString class]] &&
                ![next isKindOfClass:[NSNumber class]])
                [queue addObject:next];
        }
        if ([obj isKindOfClass:[UIResponder class]]) {
            id next = [(UIResponder *)obj nextResponder];
            if (next) [queue addObject:next];
        }
        if ([obj isKindOfClass:[UIViewController class]]) {
            UIViewController *vc = obj;
            if (vc.parentViewController) [queue addObject:vc.parentViewController];
            if (vc.presentingViewController) [queue addObject:vc.presentingViewController];
            for (UIViewController *child in vc.childViewControllers)
                [queue addObject:child];
        }
    }
    return nil;
}
static UIViewController *YSViewControllerOfView(UIView *view) {
    UIResponder *r = view;
    while (r) {
        if ([r isKindOfClass:[UIViewController class]]) {
            return (UIViewController *)r;
        }
        r = r.nextResponder;
    }
    return nil;
}


@interface YSVoiceFlow : NSObject
@property (nonatomic, strong) id wrap;
@property (nonatomic, weak) UIViewController *presenter;
@end
static id YSService(NSString *name) {
    Class cls = NSClassFromString(name);
    if (!cls) return nil;
    for (NSString *entry in @[@"currentContext", @"activeUserContext"]) {
        SEL sel = NSSelectorFromString(entry);
        Class ctxCls = NSClassFromString(@"MMContext");
        if (![ctxCls respondsToSelector:sel]) continue;
        id ctx = ((id (*)(id, SEL))objc_msgSend)(ctxCls, sel);
        SEL getSel = NSSelectorFromString(@"getService:");
        if ([ctx respondsToSelector:getSel]) {
            id svc = ((id (*)(id, SEL, id))objc_msgSend)(ctx, getSel, cls);
            if (svc) return svc;
        }
    }
    return nil;
}
@implementation YSVoiceFlow
- (void)OnSelectSession:(id)contact SessionSelectController:(UIViewController *)picker {
    NSString *session = YSSafeString(contact, @"m_nsUsrName");
    YSLog(@"voice picker selected session=%@", session);
    [picker.navigationController dismissViewControllerAnimated:YES completion:^{
        if (!session.length) { YSShowToast(@"语音转发失败：没拿到会话"); return; }
        @try {
            id src = self.wrap;
            id info = nil;
            @try { info = [src valueForKey:@"m_extendInfoWithMsgType"]; } @catch (__unused NSException *e) {}
            NSData *data = nil;
            for (id cand in @[src, info]) {
                if (!cand) continue;
                @try { id v = [cand valueForKey:@"m_dtVoice"];
                      if ([v isKindOfClass:[NSData class]] && [v length]) data = v; }
                @catch (__unused NSException *e) {}
                if (data) break;
            }
            if (!data) {
                NSString *path = YSSafeString(src, @"m_nsVoicePath");
                if (!path.length) {
                    SEL gp = NSSelectorFromString(@"getPathOfAudio:");
                    Class wc = NSClassFromString(@"CMessageWrap");
                    if ([wc respondsToSelector:gp])
                        path = ((id (*)(id, SEL, id))objc_msgSend)(wc, gp, src);
                }
                if ([path isKindOfClass:[NSString class]] && path.length)
                    data = [NSData dataWithContentsOfFile:path];
            }
            unsigned int duration = (unsigned int)YSSafeInt(src, @"m_uiVoiceTime");
            if (!duration) duration = (unsigned int)YSSafeInt(info, @"m_uiVoiceTime");
            NSNumber *format = nil;
            @try { format = [info valueForKey:@"m_uiVoiceFormat"]; } @catch (__unused NSException *e) {}
            if (![format isKindOfClass:[NSNumber class]]) format = @4;
            YSLog(@"voice data=%lu duration=%u format=%@",
                  (unsigned long)data.length, duration, format);
            if (!data.length || !duration) {
                YSShowToast(@"语音尚未缓存，请先完整播放后再转发");
                return;
            }
            id mgr = YSService(@"CMessageMgr");
            Class wrapCls = NSClassFromString(@"CMessageWrap");
            SEL initSel = NSSelectorFromString(@"initWithMsgType:");
            id wrap = nil;
            if ([wrapCls instancesRespondToSelector:initSel]) {
                wrap = ((id (*)(id, SEL, unsigned int))objc_msgSend)(
                    [wrapCls alloc], initSel, 34);
            }
            id extra = [[NSClassFromString(@"CExtendInfoOfVoiceMsg") alloc] init];
            if (!mgr || !wrap || !extra) {
                YSShowToast(@"语音转发接口不可用（已记日志）");
                YSLog(@"voice send unavailable mgr=%@ wrap=%@ extra=%@", mgr, wrap, extra);
                return;
            }
            NSString *own = YSSafeString(src, @"m_nsToUsr");
            [wrap setValue:own forKey:@"m_nsFromUsr"];
            [wrap setValue:session forKey:@"m_nsToUsr"];
            [wrap setValue:@1 forKey:@"m_uiStatus"];
            [wrap setValue:@((uint32_t)NSDate.date.timeIntervalSince1970)
                    forKey:@"m_uiCreateTime"];
            [wrap setValue:@"" forKey:@"m_nsMsgSource"];
            [extra setValue:@(duration) forKey:@"m_uiVoiceTime"];
            [extra setValue:format forKey:@"m_uiVoiceFormat"];
            [extra setValue:@1 forKey:@"m_uiVoiceEndFlag"];
            [extra setValue:data forKey:@"m_dtVoice"];
            [extra setValue:wrap forKey:@"m_refMessageWrap"];
            [wrap setValue:extra forKey:@"m_extendInfoWithMsgType"];
            @try { [wrap setValue:data forKey:@"m_dtVoice"]; } @catch (__unused NSException *e) {}
            [wrap setValue:[NSString stringWithFormat:
                @"<msg><voicemsg voicelength=\"%u\" voiceformat=\"%u\" forwardflag=\"0\" /></msg>",
                duration, format.unsignedIntValue] forKey:@"m_nsContent"];
            SEL addSel = NSSelectorFromString(@"AddLocalMsg:MsgWrap:");
            BOOL inserted = NO;
            if ([mgr respondsToSelector:addSel]) {
                inserted = ((BOOL (*)(id, SEL, id, id))objc_msgSend)(
                    mgr, addSel, session, wrap);
            }
            YSLog(@"voice AddLocalMsg inserted=%d localID=%@", inserted,
                  [wrap valueForKey:@"m_uiMesLocalID"]);
            SEL resendSel = NSSelectorFromString(@"ResendVoiceMsg:MsgWrap:");
            id sender = [mgr respondsToSelector:resendSel] ? mgr : YSService(@"AudioSender");
            if ([sender respondsToSelector:resendSel]) {
                ((void (*)(id, SEL, id, id))objc_msgSend)(sender, resendSel, session, wrap);
                YSLog(@"voice ResendVoiceMsg called sender=%@",
                      NSStringFromClass([sender class]));
                YSShowToast(@"语音已转发");
            } else {
                YSShowToast(@"语音重发接口不可用（已记日志）");
            }
        } @catch (NSException *e) {
            YSLog(@"voice send exception %@", e.reason);
            YSShowToast(@"语音转发失败（已记日志）");
        }
    }];
}
- (void)OnSelectSessions:(NSArray *)contacts SessionSelectController:(UIViewController *)picker {
    YSLog(@"voice picker selected sessions count=%lu", (unsigned long)contacts.count);
    [self OnSelectSession:contacts.firstObject SessionSelectController:picker];
}
- (void)OnSelectSessionCancel:(UIViewController *)picker {
    YSLog(@"voice picker cancelled");
    [picker.navigationController dismissViewControllerAnimated:YES completion:nil];
}
@end

@implementation NSObject (YSChatActions)

- (void)ys_repeatMessage:(id)sender {
    @try {
        id wrap = objc_getAssociatedObject(self, kYSWrapKey) ?: YSLastWrap;
        NSString *text = YSSafeString(wrap, @"m_nsContent");
        if (!text.length) text = YSSafeString(wrap, @"m_nsTitle");
        if (!text.length) text = YSSafeString(wrap, @"content");
        if (!text.length) {
            YSShowToast(@"复读失败：没拿到文本");
            YSLog(@"repeat no text wrap=%@", wrap);
            return;
        }
        id vc = YSFindChatVC(self) ?: YSLastChatVC;
        YSLog(@"repeat chatVC=%@", vc ? NSStringFromClass([vc class]) : @"(nil)");
        // 聊天页发送接口（参考仓库自检清单），逐个探测
        NSArray<NSString *> *candidates = @[
            @"AsyncSendMessage:replyingMsg:referPartialInfo:isPasted:",
            @"AsyncSendMessage:replyingMsg:isPasted:",
            @"AsyncSendMessage:",
        ];
        for (NSString *name in candidates) {
            SEL sel = NSSelectorFromString(name);
            if (![vc respondsToSelector:sel]) continue;
            NSUInteger args = [name componentsSeparatedByString:@":"].count - 1;
            if (args == 1) {
                ((void (*)(id, SEL, id))objc_msgSend)(vc, sel, text);
            } else if (args == 3) {
                ((void (*)(id, SEL, id, id, BOOL))objc_msgSend)(
                    vc, sel, text, nil, NO);
            } else if (args == 4) {
                ((void (*)(id, SEL, id, id, id, BOOL))objc_msgSend)(
                    vc, sel, text, nil, nil, NO);
            } else {
                continue;
            }
            YSLog(@"repeat sent via %@ vc=%@", name, NSStringFromClass([vc class]));
            return;
        }
        YSLog(@"repeat no send selector vc=%@",
              vc ? NSStringFromClass([vc class]) : @"(nil)");
        YSShowToast(@"复读失败：未找到发送接口（已记日志）");
    } @catch (NSException *e) {
        YSLog(@"repeat exception %@", e.reason);
    }
}

- (void)ys_voiceForward:(id)sender {
    @try {
        id wrap = objc_getAssociatedObject(self, kYSWrapKey) ?: YSLastWrap;
        id found = YSFindChatVC(self) ?: YSLastChatVC;
        UIViewController *vc = [found isKindOfClass:[UIViewController class]]
            ? found
            : ([self isKindOfClass:[UIView class]]
                ? YSViewControllerOfView((UIView *)self) : nil);
        // 原生转发：先弹联系人选择，选完走 forwardNoConfirmForMsgList:toContacts:
        Class pickerCls = NSClassFromString(@"SessionSelectController")
            ?: NSClassFromString(@"MultiSelectContactsViewController");
        Class logicCls = NSClassFromString(@"ForwardMessageLogicController");
        YSLog(@"voice forward wrap=%@ picker=%@ logic=%@",
              wrap ? NSStringFromClass([wrap class]) : @"(nil)",
              pickerCls ? NSStringFromClass(pickerCls) : @"(nil)",
              logicCls ? NSStringFromClass(logicCls) : @"(nil)");
        if (!wrap || !vc) {
            YSShowToast(@"语音转发失败：没拿到语音消息");
            return;
        }
        if (pickerCls && logicCls) {
            // 保存待转发 wrap，联系人选择回调里取用（见 YSInstallChatFeatures
            // 对 getContactToForward 的探测日志；回调接口未确认前先打开选择页）
            YSVoiceFlow *flow = [[YSVoiceFlow alloc] init];
            flow.wrap = wrap;
            flow.presenter = vc;
            UIViewController *picker = [[pickerCls alloc] init];
            BOOL delegateOK = NO;
            for (NSString *delName in @[@"setM_delegate:", @"setDelegate:"]) {
                SEL delSel = NSSelectorFromString(delName);
                if ([picker respondsToSelector:delSel]) {
                    ((void (*)(id, SEL, id))objc_msgSend)(picker, delSel, flow);
                    delegateOK = YES;
                    YSLog(@"voice picker delegate set via %@", delName);
                    break;
                }
            }
            if (!delegateOK) YSLog(@"voice picker delegate setter missing");
            @try {
                [picker setValue:@0 forKey:@"confirmType"];
                [picker setValue:@NO forKey:@"m_bMultiSelect"];
                [picker setValue:@NO forKey:@"m_bShowMultiSelectRightBtn"];
                [picker setValue:@YES forKey:@"m_bKeepCurViewAfterSelect"];
            } @catch (__unused NSException *e) {}
            objc_setAssociatedObject(picker, kYSWrapKey, flow,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            picker.title = @"选择转发会话";
            Class navCls = NSClassFromString(@"MMUINavigationController");
            if (![navCls isSubclassOfClass:[UINavigationController class]])
                navCls = [UINavigationController class];
            UINavigationController *nav =
                [[navCls alloc] initWithRootViewController:picker];
            nav.modalPresentationStyle = UIModalPresentationFullScreen;
            [vc presentViewController:nav animated:YES completion:^{
                YSLog(@"voice picker presented presenter=%@",
                      NSStringFromClass([vc class]));
            }];
            return;
        }
        YSShowToast(@"语音转发接口未找到（已记日志）");
    } @catch (NSException *e) {
        YSLog(@"voice forward exception %@", e.reason);
    }
}

@end

static id YSMenuItems(id self, SEL _cmd, YSIdIMP original) {
    id items = original ? original(self, _cmd) : nil;
    @try {
        if (!YSPreferences.repeatMenu && !YSPreferences.voiceForward) return items;
        id wrap = YSWrapFromCell(self);
        NSInteger type = YSSafeInt(wrap, @"m_uiMessageType");
        NSMutableArray *list = [items isKindOfClass:[NSArray class]]
            ? [items mutableCopy] : [NSMutableArray array];
        static BOOL dumpedNative = NO;
        if (!dumpedNative && list.count > 0) {
            dumpedNative = YES;
            id native = list.firstObject;
            NSMutableArray *names = [NSMutableArray array];
            for (Class c = [native class]; c && c != [NSObject class];
                 c = class_getSuperclass(c)) {
                unsigned int cnt = 0;
                objc_property_t *props = class_copyPropertyList(c, &cnt);
                for (unsigned int i = 0; i < cnt; i++)
                    [names addObject:@(property_getName(props[i]))];
                if (props) free(props);
            }
            id nIcon = YSSafeValue(native, @"iconImage");
            YSLog(@"native menu item class=%@ title=%@ menuType=%@ icon=%@ size=%@ props=%@",
                  NSStringFromClass([native class]),
                  YSSafeValue(native, @"title"),
                  YSSafeValue(native, @"_menuType"),
                  nIcon ? NSStringFromClass([nIcon class]) : @"(nil)",
                  [nIcon isKindOfClass:[UIImage class]]
                      ? NSStringFromCGSize(((UIImage *)nIcon).size) : @"-",
                  [names componentsJoinedByString:@","]);
        }
        id chatVC = YSFindChatVC(self);
        if (chatVC) {
            YSLastChatVC = chatVC;
            YSLog(@"menu chatVC=%@", NSStringFromClass([chatVC class]));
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
        if (YSPreferences.repeatMenu && (type == 1 || isTextCell)) {
            id item = YSMakeMenuItem(self, @"复读",
                                     @selector(ys_repeatMessage:));
            if (item) [list addObject:item];
        }
        if (YSPreferences.voiceForward && (type == 34 || isVoiceCell)) {
            id item = YSMakeMenuItem(self, @"转发",
                                     @selector(ys_voiceForward:));
            if (item) [list addObject:item];
        }
        YSLog(@"menu items cell=%@ wrap=%@ type=%ld content=%@ count=%lu",
              NSStringFromClass([self class]),
              wrap ? NSStringFromClass([wrap class]) : @"(nil)",
              (long)type, YSTruncate(YSSafeString(wrap, @"m_nsContent"), 30),
              (unsigned long)list.count);
        return list;
    } @catch (__unused NSException *e) {
        return items;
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

#pragma mark - 安装

void YSInstallChatFeatures(void) {
    // 类可能延迟加载：可重复调用，已装的跳过，未装的重试
    if (!YSOrigAddMsg)
        YSHook(NSClassFromString(@"CMessageMgr"), @"AsyncOnAddMsg:MsgWrap:",
               (IMP)YSAddMsg, (IMP *)&YSOrigAddMsg);
    if (!YSOrigRevokeMgr)
        YSHook(NSClassFromString(@"MessageRevokeMgr"), @"onRevokeMsg:",
               (IMP)YSRevokeMgr, (IMP *)&YSOrigRevokeMgr);
    if (!YSOrigRevokeLegacy)
        YSHook(NSClassFromString(@"CMessageMgr"), @"onRevokeMsg:",
               (IMP)YSRevokeLegacy, (IMP *)&YSOrigRevokeLegacy);
    if (!YSOrigSetMemList)
        YSHook(NSClassFromString(@"CContact"), @"setM_nsChatRoomMemList:",
               (IMP)YSSetMemList, (IMP *)&YSOrigSetMemList);
    if (!YSOrigMenuItemsBase)
        YSHook(NSClassFromString(@"BaseMessageCellView"), @"operationMenuItems",
               (IMP)YSMenuItemsBase, (IMP *)&YSOrigMenuItemsBase);
    if (!YSOrigMenuItemsText)
        YSHook(NSClassFromString(@"TextMessageCellView"), @"operationMenuItems",
               (IMP)YSMenuItemsText, (IMP *)&YSOrigMenuItemsText);
    if (!YSOrigMenuItemsVoice)
        YSHook(NSClassFromString(@"VoiceMessageCellView"), @"operationMenuItems",
               (IMP)YSMenuItemsVoice, (IMP *)&YSOrigMenuItemsVoice);
    YSLog(@"chat hooks add=%d revoke=%d legacy=%d mem=%d menuBase=%d menuText=%d menuVoice=%d",
          YSOrigAddMsg != NULL, YSOrigRevokeMgr != NULL,
          YSOrigRevokeLegacy != NULL, YSOrigSetMemList != NULL,
          YSOrigMenuItemsBase != NULL, YSOrigMenuItemsText != NULL,
          YSOrigMenuItemsVoice != NULL);
}
