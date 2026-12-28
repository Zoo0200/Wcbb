#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "YSAdapter.h"
#import "YSPreferences.h"
#import "YSForwardManager.h"
#import "YSSettingsViewController.h"

static BOOL YSLoadAlertShown = NO;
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
                                                message:@"8.0.81 的内部结构可能和适配表对不上，把这条动态截图发给插件作者调适配即可。"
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
    BOOL isSetting = YSClassNameMatches(vc, YSAdapterSettingVCNames, YS_COUNT(YSAdapterSettingVCNames));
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

#pragma mark - Swizzle

static void (*YSOriginalViewDidAppear)(id, SEL, BOOL);

static void YSViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (YSOriginalViewDidAppear) YSOriginalViewDidAppear(self, _cmd, animated);
    if ([self isKindOfClass:[UIViewController class]]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *vc = (UIViewController *)self;
            // 诊断提示：注入成功且被主程序加载，打开微信就会弹一次。
            // 没弹 = dylib 没被加载（注入方式问题）；弹了但朋友圈没反应 = 类名适配问题。
            if (!YSLoadAlertShown && vc.view.window) {
                YSLoadAlertShown = YES;
                UIAlertController *alert =
                    [UIAlertController alertControllerWithTitle:@"YSForward 已加载"
                                                        message:@"朋友圈转发插件注入成功。去朋友圈长按图文/视频试试转发，右上角有「转发设置」。"
                                                 preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
                [vc presentViewController:alert animated:YES completion:nil];
            }
            YSInstallOnViewController(vc);
        });
    }
}

#pragma mark - Bundle ID 伪装

// 重签/多开会改掉 Bundle ID，微信服务器据此把客户端判成测试/非正式渠道，
// 弹「账号没有测试功能，请下载最新版」。进程内把主 Bundle 的 ID 报回官方值。
static NSString *(*YSOriginalBundleIdentifier)(id, SEL);
static NSString *YSBundleIdentifier(id self, SEL _cmd) {
    if (self == [NSBundle mainBundle]) return @"com.tencent.xin";
    return YSOriginalBundleIdentifier ? YSOriginalBundleIdentifier(self, _cmd) : nil;
}

static void YSInstallBundleIDSpoof(void) {
    Method method = class_getInstanceMethod([NSBundle class], @selector(bundleIdentifier));
    if (!method) return;
    YSOriginalBundleIdentifier = (void *)method_getImplementation(method);
    method_setImplementation(method, (IMP)YSBundleIdentifier);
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
    YSInstallBundleIDSpoof();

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
