#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "YSAdapter.h"
#import "YSPreferences.h"
#import "YSForwardManager.h"
#import "YSSettingsViewController.h"

static BOOL YSLoadAlertShown = NO;
static BOOL YSRegisteredToWCPlugins = NO;
static const void *kYSGestureInstalledKey = &kYSGestureInstalledKey;
static const void *kYSSettingsButtonKey = &kYSSettingsButtonKey;

static BOOL YSClassNameMatches(UIViewController *vc, NSString *const *names, NSUInteger count) {
    NSString *className = NSStringFromClass([vc class]);
    for (NSUInteger i = 0; i < count; i++) {
        if ([className isEqualToString:names[i]] ||
            [className localizedCaseInsensitiveContainsString:names[i]]) {
            return YES;
        }
    }
    return NO;
}

static UITableView *YSFindTableView(UIView *view) {
    if ([view isKindOfClass:[UITableView class]]) return (UITableView *)view;
    for (UIView *subview in view.subviews) {
        UITableView *found = YSFindTableView(subview);
        if (found) return found;
    }
    return nil;
}

#pragma mark - 长按转发

@interface NSObject (YSForwardGesture)
- (void)ys_handleLongPress:(UILongPressGestureRecognizer *)gesture;
- (void)ys_openSettings;
@end

@implementation NSObject (YSForwardGesture)

- (void)ys_openSettings {
    UIViewController *presenter = nil;
    if ([self isKindOfClass:[UIViewController class]]) {
        presenter = (UIViewController *)self;
    }
    if (!presenter) return;
    YSSettingsViewController *settings = [[YSSettingsViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settings];
    [presenter presentViewController:nav animated:YES completion:nil];
}

- (void)ys_handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    if (!YSPreferences.enabled) return; // 总开关关了，什么都不做

    UITableView *tableView = (UITableView *)gesture.view;
    CGPoint point = [gesture locationInView:tableView];
    NSIndexPath *indexPath = [tableView indexPathForRowAtPoint:point];
    if (!indexPath) return;
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    if (!cell) return;

    YSMoment *moment = [YSForwardManager momentFromCell:cell];
    UIViewController *presenter = nil;
    UIResponder *responder = tableView;
    while (responder) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            presenter = (UIViewController *)responder;
            break;
        }
        responder = responder.nextResponder;
    }
    if (!presenter) return;

    if (!moment) {
        UIAlertController *alert =
            [UIAlertController alertControllerWithTitle:@"没提取到这条动态"
                                                message:[NSString stringWithFormat:@"把下面这行截图发给插件作者调适配：\n%@", [YSForwardManager lastDiagnostic]]
                                         preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [presenter presentViewController:alert animated:YES completion:nil];
        return;
    }

    NSString *locationHint = moment.locationName.length > 0
        ? (YSPreferences.includeLocation
               ? [NSString stringWithFormat:@"将带定位转发：%@", moment.locationName]
               : @"将不带定位转发（可在下一步临时改）")
        : @"原动态无定位";
    UIAlertController *sheet =
        [UIAlertController alertControllerWithTitle:@"转发朋友圈"
                                            message:locationHint
                                     preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"转发图文/视频"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [YSForwardManager presentForwardForMoment:moment fromViewController:presenter];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"转发设置"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [presenter ys_openSettings];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = cell;
    sheet.popoverPresentationController.sourceRect = cell.bounds;
    [presenter presentViewController:sheet animated:YES completion:nil];
}

@end

#pragma mark - 页面注入

static void YSInstallOnViewController(UIViewController *vc) {
    BOOL isTimeLine = YSClassNameMatches(vc, YSAdapterTimeLineVCNames, YS_COUNT(YSAdapterTimeLineVCNames));
    // 设置入口：标题必须是「设置」且类名含 Setting（微信自己的设置页），
    // 其他插件页面标题不是「设置」（如黄白助手），不会被塞入遮挡。
    BOOL isSetting = NO;
    {
        NSString *className = NSStringFromClass([vc class]);
        BOOL classLooksSetting = [className localizedCaseInsensitiveContainsString:@"Setting"];
        BOOL titleIsSetting = [vc.title isEqualToString:@"设置"];
        for (NSUInteger i = 0; i < YS_COUNT(YSAdapterSettingVCNames); i++) {
            if ([className isEqualToString:YSAdapterSettingVCNames[i]]) { isSetting = YES; break; }
        }
        if (!isSetting) isSetting = classLooksSetting && titleIsSetting;
        if (isSetting && vc.title.length > 0 && !titleIsSetting) isSetting = NO;
    }
        if (isSetting && vc.title.length > 0 && ![vc.title isEqualToString:@"设置"]) {
            isSetting = NO;
        }
    }
    if (!isTimeLine && !isSetting) return;

    // 设置入口：只放在「我 → 设置」页列表顶部一行「朋友圈转发」，
    // 点进去是总开关 + 转发带定位开关。不再往朋友圈页/导航栏加按钮。
    if (isSetting && !objc_getAssociatedObject(vc, kYSSettingsButtonKey)) {
        UITableView *settingTable = YSFindTableView(vc.view);
        if (settingTable) {
            objc_setAssociatedObject(vc, kYSSettingsButtonKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            CGFloat width = settingTable.bounds.size.width > 0 ? settingTable.bounds.size.width : UIScreen.mainScreen.bounds.size.width;
            UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 56)];
            row.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
            row.autoresizingMask = UIViewAutoresizingFlexibleWidth;
            UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(20, 0, width - 60, 56)];
            title.text = @"朋友圈转发";
            title.font = [UIFont systemFontOfSize:17];
            title.textColor = [UIColor labelColor];
            title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
            [row addSubview:title];
            UILabel *chevron = [[UILabel alloc] initWithFrame:CGRectMake(width - 36, 0, 20, 56)];
            chevron.text = @">";
            chevron.font = [UIFont systemFontOfSize:17];
            chevron.textColor = [UIColor tertiaryLabelColor];
            chevron.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
            [row addSubview:chevron];
            UITapGestureRecognizer *tap =
                [[UITapGestureRecognizer alloc] initWithTarget:vc action:@selector(ys_openSettings)];
            [row addGestureRecognizer:tap];
            UIView *oldHeader = settingTable.tableHeaderView;
            if (oldHeader) {
                UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 56 + oldHeader.frame.size.height)];
                container.autoresizingMask = UIViewAutoresizingFlexibleWidth;
                [container addSubview:row];
                oldHeader.frame = CGRectMake(0, 56, width, oldHeader.frame.size.height);
                [container addSubview:oldHeader];
                settingTable.tableHeaderView = container;
            } else {
                settingTable.tableHeaderView = row;
            }
        }
    }

    if (!isTimeLine) return;
    UITableView *tableView = YSFindTableView(vc.view);
    if (!tableView) return;
    if (objc_getAssociatedObject(tableView, kYSGestureInstalledKey)) return;
    objc_setAssociatedObject(tableView, kYSGestureInstalledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UILongPressGestureRecognizer *gesture =
        [[UILongPressGestureRecognizer alloc] initWithTarget:vc action:@selector(ys_handleLongPress:)];
    gesture.minimumPressDuration = 0.55;
    // 不拦截微信自己的长按/点击，只在旁边监听
    gesture.cancelsTouchesInView = NO;
    [tableView addGestureRecognizer:gesture];
}


// 注册到 wcplugins 收纳插件：WCPluginsMgr 提供
// registerControllerWithTitle:version:controller: 接口，
// 注册后「朋友圈转发」会出现在收纳插件的插件列表里，点进去是开关页。
static void YSRegisterToWCPluginsIfAvailable(void) {
    if (YSRegisteredToWCPlugins) return;
    Class mgrClass = NSClassFromString(@"WCPluginsMgr");
    if (!mgrClass) return; // 收纳插件没注入，下次页面出现再试
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    SEL registerSel = NSSelectorFromString(@"registerControllerWithTitle:version:controller:");
    if (![mgrClass respondsToSelector:sharedSel]) return;
    id mgr = ((id (*)(id, SEL))objc_msgSend)(mgrClass, sharedSel);
    if (!mgr || ![mgr respondsToSelector:registerSel]) return;
    ((void (*)(id, SEL, id, id, id))objc_msgSend)(mgr, registerSel,
        @"朋友圈转发", @"1.2.2", [YSSettingsViewController class]);
    YSRegisteredToWCPlugins = YES;
    NSLog(@"[YSForward] registered to WCPluginsMgr");
}

#pragma mark - Swizzle

static void (*YSOriginalViewDidAppear)(id, SEL, BOOL);

static void YSViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (YSOriginalViewDidAppear) YSOriginalViewDidAppear(self, _cmd, animated);
    if ([self isKindOfClass:[UIViewController class]]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *vc = (UIViewController *)self;
            // 诊断提示：注入成功且被主程序加载，打开微信就会弹一次。
            // 没弹 = dylib 没被加载（注入方式问题）；弹了但朋友圈没反应 = 类名适配问题。
            NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
            if (!YSLoadAlertShown && vc.view.window &&
                ![defaults boolForKey:@"YSForward.loadAlertShown"]) {
                YSLoadAlertShown = YES;
                [defaults setBool:YES forKey:@"YSForward.loadAlertShown"];
                UIAlertController *alert =
                    [UIAlertController alertControllerWithTitle:@"YSForward 已加载"
                                                        message:@"朋友圈转发插件注入成功。\n作者：暴暴\n去朋友圈长按图文/视频试试转发，开关在「我 → 设置」顶部。"
                                                 preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
                [vc presentViewController:alert animated:YES completion:nil];
            }
            YSRegisterToWCPluginsIfAvailable();
            YSInstallOnViewController(vc);
        });
    }
}

__attribute__((constructor))
static void YSForwardInit(void) {
    // 重签/多开版微信的 Bundle ID 常被改掉，不能只认 com.tencent.xin，
    // 否则插件注入成功也会直接不干活。含 tencent/xin/wechat 任一就生效；
    // 实在认不出也照常加载（靠朋友圈类名命中才挂手势，误伤面很小）。
    NSString *bundleID = [[NSBundle mainBundle].bundleIdentifier lowercaseString] ?: @"";
    BOOL looksLikeWeChat = [bundleID containsString:@"tencent"] ||
                           [bundleID containsString:@"xin"] ||
                           [bundleID containsString:@"wechat"];
    NSLog(@"[YSForward] init bundleID=%@ looksLikeWeChat=%d", bundleID, looksLikeWeChat);

    dispatch_async(dispatch_get_main_queue(), ^{
        Class cls = [UIViewController class];
        Method method = class_getInstanceMethod(cls, @selector(viewDidAppear:));
        if (!method) return;
        YSOriginalViewDidAppear = (void *)method_getImplementation(method);
        method_setImplementation(method, (IMP)YSViewDidAppear);
        NSLog(@"[YSForward] 朋友圈转发插件已加载，总开关=%d 带定位=%d",
              YSPreferences.enabled, YSPreferences.includeLocation);
    });
}
