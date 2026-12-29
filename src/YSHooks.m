#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "YSAdapter.h"
#import "YSPreferences.h"
#import "YSLog.h"
#import "YSForwardManager.h"
#import "YSSettingsViewController.h"
#import "YSChatFeatures.h"

static BOOL YSLoadAlertShown = NO;
static BOOL YSRegisteredToWCPlugins = NO;
static const void *kYSGestureInstalledKey = &kYSGestureInstalledKey;
static const void *kYSSettingsButtonKey = &kYSSettingsButtonKey;
static const void *kYSMenuInjectedKey = &kYSMenuInjectedKey;
static const void *kYSMenuOrigWidthKey = &kYSMenuOrigWidthKey;
static const void *kYSMenuCellKey = &kYSMenuCellKey;
static const void *kYSMenuViewKey = &kYSMenuViewKey;
static const void *kYSMenuPillKey = &kYSMenuPillKey;
static const void *kYSMenuOriginalFrameKey = &kYSMenuOriginalFrameKey;
static __weak UITableView *YSLastTimelineTableView = nil;
static __weak UIViewController *YSLastTimelineVC = nil;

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
- (void)ys_forwardFromOperateMenu:(UIButton *)sender;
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

// 点「··」菜单里的「转发」：菜单注入时已绑好 cell，绑不到就按菜单位置反查行
- (void)ys_forwardFromOperateMenu:(UIButton *)sender {
    YSLogSync(@"forward tap");
    if (!YSPreferences.enabled) return;
    UITableViewCell *cell = objc_getAssociatedObject(sender, kYSMenuCellKey);
    UIView *menu = objc_getAssociatedObject(sender, kYSMenuViewKey);
    if (!cell && menu && YSLastTimelineTableView) {
        CGPoint point = [menu convertPoint:CGPointMake(CGRectGetMidX(menu.bounds),
                                                        CGRectGetMidY(menu.bounds))
                                    toView:YSLastTimelineTableView];
        // 菜单贴在动态底部，中心点容易落到下一条（广告），先取菜单上方一点
        NSIndexPath *indexPath = [YSLastTimelineTableView
            indexPathForRowAtPoint:CGPointMake(point.x, point.y - 30)];
        if (!indexPath) {
            indexPath = [YSLastTimelineTableView indexPathForRowAtPoint:point];
        }
        if (indexPath) cell = [YSLastTimelineTableView cellForRowAtIndexPath:indexPath];
    }
    // 先模拟再点一次「··」让微信自己关菜单，避免状态错乱下次点不开
    if (cell) {
        NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:cell];
        while (stack.count > 0) {
            UIView *view = stack.lastObject;
            [stack removeLastObject];
            if ([view isKindOfClass:[UIButton class]] && view != sender) {
                CGRect vf = [view convertRect:view.bounds toView:cell];
                if (vf.size.width >= 28 && vf.size.width <= 64 &&
                    vf.size.height >= 20 && vf.size.height <= 44 &&
                    CGRectGetMaxX(vf) > cell.bounds.size.width - 24 &&
                    CGRectGetMaxY(vf) > cell.bounds.size.height - 64) {
                    [(UIButton *)view sendActionsForControlEvents:
                        UIControlEventTouchUpInside];
                    break;
                }
            }
            [stack addObjectsFromArray:view.subviews];
        }
    }
    // 不要移除菜单内层视图：微信复用它，移除了下次点「··」就没反应。
    // 尺寸恢复交给布局钩子在菜单隐藏时处理。
    UIViewController *presenter = YSLastTimelineVC;
    YSLogSync(@"forward cell=%@ presenter=%@",
              cell ? NSStringFromClass([cell class]) : @"(nil)",
              presenter ? NSStringFromClass([presenter class]) : @"(nil)");
    if (!cell || !presenter) return;
    YSMoment *moment = nil;
    @try {
        moment = [YSForwardManager momentFromCell:cell];
    } @catch (NSException *e) {
        YSLogSync(@"extract exception %@ %@", e.name, e.reason);
    }
    YSLogSync(@"forward moment=%@", moment ? @"ok" : @"(nil)");
    if (!moment) {
        UIAlertController *alert =
            [UIAlertController alertControllerWithTitle:@"没提取到这条动态"
                                                message:[NSString stringWithFormat:@"把下面这行截图发给插件作者调适配：\n%@", [YSForwardManager lastDiagnostic]]
                                         preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [presenter presentViewController:alert animated:YES completion:nil];
        return;
    }
    [YSForwardManager presentForwardForMoment:moment fromViewController:presenter];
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
            title.text = @"暴暴助手";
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
    YSLastTimelineTableView = tableView;
    YSLastTimelineVC = vc;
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
        @"暴暴助手", @"2.5.0", [YSSettingsViewController class]);
    YSRegisteredToWCPlugins = YES;
    YSLog(@"registered to WCPluginsMgr");
}

#pragma mark - 「··」菜单注入转发

static BOOL YSViewContainsText(UIView *view, NSString *text, NSUInteger depth) {
    if (!view || depth > 3) return NO;
    if ([view isKindOfClass:[UILabel class]] &&
        [((UILabel *)view).text isEqualToString:text]) return YES;
    if ([view isKindOfClass:[UIButton class]] &&
        [[(UIButton *)view titleForState:UIControlStateNormal] isEqualToString:text]) return YES;
    for (UIView *subview in view.subviews) {
        if (YSViewContainsText(subview, text, depth + 1)) return YES;
    }
    return NO;
}


/// 液态玻璃下 pill 背景是父视图里的毛玻璃/玻璃子视图（与含赞/评论的内层并列），
/// 只加宽内层+父视图时背景不跟随，转发就落在 pill 外、底色跳动。
/// 把所有「满高、近满宽、不含文字」的背景子视图同步到容器宽度。
static BOOL YSIsMenuBackgroundView(UIView *view, UIView *container) {
    if (!view || view.tag == 9911 || view.tag == 9912) return NO;
    if ([view isKindOfClass:[UILabel class]] ||
        [view isKindOfClass:[UIButton class]] ||
        [view isKindOfClass:[UIImageView class]]) return NO;
    if (YSViewContainsText(view, @"赞", 0) ||
        YSViewContainsText(view, @"评论", 0)) return NO;
    CGFloat h = view.bounds.size.height;
    CGFloat w = view.bounds.size.width;
    if (h < container.bounds.size.height - 6) return NO;
    if (w < container.bounds.size.width - 80) return NO;
    NSString *name = NSStringFromClass([view class]);
    if ([name containsString:@"VisualEffect"] ||
        [name containsString:@"Glass"] ||
        [name containsString:@"Blur"] ||
        [name containsString:@"Background"] ||
        [name containsString:@"Backdrop"] ||
        view.backgroundColor != nil ||
        view.layer.cornerRadius > 4) return YES;
    return NO;
}

static void YSSyncMenuBackgrounds(UIView *candidate) {
    if (!candidate) return;
    for (UIView *container in @[candidate, candidate.superview ?: candidate]) {
        for (UIView *sub in container.subviews) {
            if (sub == candidate) continue;
            if (!YSIsMenuBackgroundView(sub, container)) continue;
            CGRect f = sub.frame;
            if (fabs(f.size.width - container.bounds.size.width) > 0.5 ||
                fabs(f.origin.x) > 0.5) {
                f.origin.x = 0;
                f.size.width = container.bounds.size.width;
                sub.frame = f;
            }
            sub.autoresizingMask |= UIViewAutoresizingFlexibleWidth;
        }
    }
}

static void YSDumpMenuTree(UIView *root, NSUInteger depth, NSMutableString *out) {
    if (!root || depth > 3) return;
    for (NSUInteger i = 0; i < depth; i++) [out appendString:@"  "];
    [out appendFormat:@"%@ %@ bg=%d corner=%.0f\n",
        NSStringFromClass([root class]), NSStringFromCGRect(root.frame),
        root.backgroundColor != nil, root.layer.cornerRadius];
    for (UIView *sub in root.subviews) YSDumpMenuTree(sub, depth + 1, out);
}

/// 朋友圈点「··」弹出的菜单里有「赞 / 评论」，把「转发」加到它右边
static void YSReapplyMenuLayout(UIView *candidate) {
    UIButton *button = [candidate viewWithTag:9912];
    UIView *line = [candidate viewWithTag:9911];
    if (!button) return;
    CGFloat addWidth = 64;
    __weak UIView *weakCandidate = candidate;
    __weak UIButton *weakButton = button;
    __weak UIView *weakLine = line;
    for (NSNumber *delay in @[]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIView *menu = weakCandidate;
            UIButton *btn = weakButton;
            UIView *ln = weakLine;
            if (!menu || !btn || btn.superview != menu) return;
            CGFloat orig = [objc_getAssociatedObject(menu, kYSMenuOrigWidthKey)
                            doubleValue];
            if (orig > 0 && menu.bounds.size.width < orig + addWidth - 1) {
                CGRect f = menu.frame;
                f.size.width = orig + addWidth;
                menu.frame = f;
            }
            UIView *parent = menu.superview;
            CGFloat parentOrig = [objc_getAssociatedObject(parent,
                                    kYSMenuOrigWidthKey) doubleValue];
            if (parent && parentOrig > 0 &&
                parent.bounds.size.width < parentOrig + addWidth - 1) {
                CGRect pf = parent.frame;
                pf.origin.x -= (parentOrig + addWidth - parent.bounds.size.width);
                pf.size.width = parentOrig + addWidth;
                parent.frame = pf;
            }
            if (menu.bounds.size.width < addWidth + 80) return;
            btn.frame = CGRectMake(menu.bounds.size.width - addWidth, 0,
                                   addWidth, menu.bounds.size.height);
            if (ln && ln.superview == menu) {
                ln.frame = CGRectMake(menu.bounds.size.width - addWidth, 8, 0.5,
                                      menu.bounds.size.height - 16);
            }
        });
    }
}

/// 同步修正菜单尺寸（微信重开菜单会把 frame 改回去且不走 addSubview，
/// 靠 layoutSubviews 每次布局时纠正）
static BOOL YSMenuFixing = NO;
static void YSFixMenuLayoutNow(UIView *candidate) {
    // 展开/收起动画期间绝不改菜单 frame（与微信动画打架就是跳动根源），
    // 只把转发按钮/分隔线钉在右端；加宽在 show 时同步完成一次。
    if (!candidate || YSMenuFixing) return;
    UIButton *button = [candidate viewWithTag:9912];
    if (!button || button.superview != candidate) return;
    CGFloat addWidth = 64;
    if (candidate.bounds.size.width < addWidth + 80) return;
    YSMenuFixing = YES;
    CGRect bf = CGRectMake(candidate.bounds.size.width - addWidth, 0,
                           addWidth, candidate.bounds.size.height);
    if (!CGRectEqualToRect(button.frame, bf)) button.frame = bf;
    UIView *line = [candidate viewWithTag:9911];
    if (line && line.superview == candidate) {
        CGRect lf = CGRectMake(candidate.bounds.size.width - addWidth, 8, 0.5,
                               candidate.bounds.size.height - 16);
        if (!CGRectEqualToRect(line.frame, lf)) line.frame = lf;
    }
    YSSyncMenuBackgrounds(candidate);
    YSMenuFixing = NO;
}

static void (*YSOriginalOperateLayout)(id, SEL);
static void YSOperateLayout(id self, SEL _cmd) {
    if (YSOriginalOperateLayout) YSOriginalOperateLayout(self, _cmd);
    for (UIView *sub in [(UIView *)self subviews]) {
        if ([sub viewWithTag:9912]) YSFixMenuLayoutNow(sub);
    }
    if ([(UIView *)self viewWithTag:9912] &&
        [(UIView *)self viewWithTag:9912].superview == self) {
        YSFixMenuLayoutNow((UIView *)self);
    }
}

static void YSInstallOperateLayoutHook(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class cls = NSClassFromString(@"WCOperateFloatView");
    if (!cls) return;
    Method m = class_getInstanceMethod(cls, @selector(layoutSubviews));
    if (!m) return;
    YSOriginalOperateLayout = (void *)method_getImplementation(m);
    // 若该类没重写 layoutSubviews，直接改 method 会污染 UIView 全局，先尝试给子类加方法
    BOOL added = class_addMethod(cls, @selector(layoutSubviews),
                                 (IMP)YSOperateLayout,
                                 method_getTypeEncoding(m));
    if (!added) method_setImplementation(m, (IMP)YSOperateLayout);
    installed = YES;
    YSLog(@"operate layout hook installed");
}

/// show 时同步加宽一次（禁用隐式动画），展开动画只动微信自己的 transform/alpha，
/// 不再每帧改 frame，避免底色与按钮跳动。
static void YSWidenMenuOnce(UIView *candidate) {
    CGFloat addWidth = 64;
    CGFloat orig = [objc_getAssociatedObject(candidate, kYSMenuOrigWidthKey) doubleValue];
    if (orig <= 0) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    UIView *parent = candidate.superview;
    CGFloat parentOrig = parent
        ? [objc_getAssociatedObject(parent, kYSMenuOrigWidthKey) doubleValue] : 0;
    if (parent && parentOrig > 0 &&
        parent.bounds.size.width < parentOrig + addWidth - 1) {
        CGRect pf = parent.frame;
        pf.origin.x -= (parentOrig + addWidth - parent.bounds.size.width);
        pf.size.width = parentOrig + addWidth;
        parent.frame = pf;
    }
    if (candidate.bounds.size.width < orig + addWidth - 1) {
        CGRect f = candidate.frame;
        f.size.width = orig + addWidth;
        candidate.frame = f;
    }
    YSSyncMenuBackgrounds(candidate);
    [CATransaction commit];
    YSFixMenuLayoutNow(candidate);
}

static void (*YSOriginalOperateShow)(id, SEL, id, CGPoint);
static void (*YSOriginalOperateHide)(id, SEL);
static void (*YSOriginalOperateMove)(id, SEL);

static void YSRemoveForwardPill(UIView *menu) {
    UIButton *pill = objc_getAssociatedObject(menu, kYSMenuPillKey);
    [pill removeFromSuperview];
    objc_setAssociatedObject(menu, kYSMenuPillKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void YSRestoreOperateMenuFrame(UIView *menu) {
    NSValue *value = objc_getAssociatedObject(menu, kYSMenuOriginalFrameKey);
    if (value) menu.frame = value.CGRectValue;
    objc_setAssociatedObject(menu, kYSMenuOriginalFrameKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/// 在菜单同一水平带、菜单右侧找最近的小按钮（通常是「··」），
/// 转发 pill 放在评论右侧时避开它。
static CGRect YSFindOperateDotsFrame(UIView *root, UIView *menu,
                                     UIView *container, CGFloat *bestX,
                                     NSUInteger depth) {
    CGRect found = CGRectNull;
    if (!root || depth > 7) return found;
    for (UIView *sub in root.subviews) {
        if (sub == menu || sub.tag == 9912 || sub.hidden || sub.alpha < 0.05) {
            continue;
        }
        if ([sub isKindOfClass:[UIButton class]]) {
            CGRect frame = [sub convertRect:sub.bounds toView:container];
            CGFloat centerDelta = fabs(CGRectGetMidY(frame) -
                                       CGRectGetMidY(menu.frame));
            if (CGRectGetMinX(frame) >= CGRectGetMaxX(menu.frame) - 2 &&
                centerDelta <= MAX(18, CGRectGetHeight(menu.frame) * 0.65) &&
                frame.size.width >= 24 && frame.size.width <= 76 &&
                frame.size.height >= 18 && frame.size.height <= 52 &&
                CGRectGetMinX(frame) < *bestX) {
                *bestX = CGRectGetMinX(frame);
                found = frame;
            }
        }
        CGRect child = YSFindOperateDotsFrame(sub, menu, container, bestX,
                                              depth + 1);
        if (!CGRectIsNull(child)) found = child;
    }
    return found;
}

/// 一体式 pill：show 同步（首帧渲染前、禁用隐式动画）一次性加宽原生菜单，
/// 背景子视图同步宽度，转发按钮加入赞/评论同一容器；展开动画期间不再改 frame。
static NSString *YSOperateButtonText(UIView *view) {
    if ([view isKindOfClass:[UIButton class]]) {
        NSString *t = [(UIButton *)view currentTitle] ?:
            [(UIButton *)view titleLabel].text;
        if (t.length) return [t stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:[UILabel class]] &&
            [(UILabel *)sub text].length) {
            return [[(UILabel *)sub text] stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet];
        }
    }
    return @"";
}

static void YSCollectOperateButtons(UIView *root, UIButton **likeOut,
                                    UIButton **commentOut) {
    if (!root || root.hidden) return;
    if ([root isKindOfClass:[UIButton class]] && root.tag != 9912) {
        NSString *t = YSOperateButtonText(root);
        if ([t isEqualToString:@"赞"] || [t isEqualToString:@"取消"] ||
            [t isEqualToString:@"Like"]) *likeOut = (UIButton *)root;
        else if ([t isEqualToString:@"评论"] || [t isEqualToString:@"Comment"])
            *commentOut = (UIButton *)root;
    }
    for (UIView *sub in root.subviews)
        YSCollectOperateButtons(sub, likeOut, commentOut);
}

static void YSOperateShow(id self, SEL _cmd, id item, CGPoint point) {
    UIView *menu = (UIView *)self;
    YSRestoreOperateMenuFrame(menu);
    if (YSOriginalOperateShow) YSOriginalOperateShow(self, _cmd, item, point);
    if (!YSPreferences.enabled || menu.hidden || !menu.superview) return;
    UIButton *likeBtn = nil, *commentBtn = nil;
    YSCollectOperateButtons(menu, &likeBtn, &commentBtn);
    if (!likeBtn || !commentBtn || !commentBtn.superview) {
        YSLog(@"menu unified skip like=%d comment=%d frame=%@",
              likeBtn != nil, commentBtn != nil,
              NSStringFromCGRect(menu.frame));
        return;
    }
    UIView *btnParent = commentBtn.superview;
    CGFloat forwardW = MAX(commentBtn.bounds.size.width, 64);
    CGFloat btnH = MAX(commentBtn.bounds.size.height, menu.bounds.size.height);
    CGRect originalFrame = menu.frame;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGFloat neededRight = CGRectGetMaxX(commentBtn.frame) + forwardW;
    CGFloat delta = neededRight - btnParent.bounds.size.width;
    if (delta > 2) {
        CGFloat oldOuterW = menu.frame.size.width;
        CGRect f = menu.frame;
        f.origin.x = MAX(8, f.origin.x - delta);
        f.size.width += delta;
        menu.frame = f;
        for (UIView *sub in menu.subviews) {
            if (fabs(sub.frame.size.width - oldOuterW) < 4) {
                CGRect sf = sub.frame;
                sf.size.width += delta;
                sub.frame = sf;
                sub.autoresizingMask |= UIViewAutoresizingFlexibleWidth;
            }
        }
        if (btnParent != menu &&
            fabs(btnParent.frame.size.width - oldOuterW) < 4) {
            CGRect pf = btnParent.frame;
            pf.size.width += delta;
            btnParent.frame = pf;
        }
        YSSyncMenuBackgrounds(menu);
        objc_setAssociatedObject(menu, kYSMenuOriginalFrameKey,
                                 [NSValue valueWithCGRect:originalFrame],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIButton *forwardBtn = [btnParent viewWithTag:9912];
    if (!forwardBtn) {
        forwardBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        forwardBtn.tag = 9912;
        forwardBtn.accessibilityLabel = @"转发到朋友圈";
        [forwardBtn addTarget:forwardBtn
                       action:@selector(ys_forwardFromOperateMenu:)
             forControlEvents:UIControlEventTouchUpInside];
        [btnParent addSubview:forwardBtn];
    }
    forwardBtn.hidden = NO;
    forwardBtn.alpha = 1;
    forwardBtn.transform = CGAffineTransformIdentity;
    forwardBtn.backgroundColor = [UIColor clearColor];
    forwardBtn.titleLabel.font = commentBtn.titleLabel.font ?:
        [UIFont systemFontOfSize:16];
    UIColor *color = [commentBtn titleColorForState:UIControlStateNormal] ?:
        [UIColor labelColor];
    [forwardBtn setTitle:@"转发" forState:UIControlStateNormal];
    [forwardBtn setTitleColor:color forState:UIControlStateNormal];
    [forwardBtn setTitleColor:[color colorWithAlphaComponent:0.65]
                     forState:UIControlStateHighlighted];
    forwardBtn.frame = CGRectMake(CGRectGetMaxX(commentBtn.frame),
                                  commentBtn.frame.origin.y, forwardW, btnH);
    forwardBtn.autoresizingMask = UIViewAutoresizingNone;
    // 按钮是菜单子视图，关联对象不能再强引用菜单（循环引用）
    objc_setAssociatedObject(forwardBtn, kYSMenuViewKey, menu,
                             OBJC_ASSOCIATION_ASSIGN);
    UIView *divider = [btnParent viewWithTag:9911];
    if (!divider) {
        divider = [[UIView alloc] initWithFrame:CGRectZero];
        divider.tag = 9911;
        [btnParent addSubview:divider];
    }
    divider.hidden = NO;
    divider.backgroundColor = [[UIColor labelColor] colorWithAlphaComponent:0.18];
    divider.frame = CGRectMake(CGRectGetMaxX(commentBtn.frame),
                               commentBtn.frame.origin.y + btnH * 0.25,
                               0.5, btnH * 0.5);
    divider.autoresizingMask = UIViewAutoresizingNone;
    [btnParent bringSubviewToFront:forwardBtn];
    [CATransaction commit];
    YSLog(@"menu unified shown frame=%@ original=%@ delta=%.1f "
          @"like=%@ comment=%@ forward=%@ parent=%@",
          NSStringFromCGRect(menu.frame), NSStringFromCGRect(originalFrame),
          MAX(delta, 0), NSStringFromCGRect(likeBtn.frame),
          NSStringFromCGRect(commentBtn.frame),
          NSStringFromCGRect(forwardBtn.frame),
          NSStringFromClass([btnParent class]));
}

static void YSOperateHide(id self, SEL _cmd) {
    // 一体式转发按钮留在原生容器内复用，隐藏时只恢复菜单原 frame
    (void)0;
    if (YSOriginalOperateHide) YSOriginalOperateHide(self, _cmd);
    YSRestoreOperateMenuFrame((UIView *)self);
}

static void YSOperateMove(id self, SEL _cmd) {
    (void)0;
    if (YSOriginalOperateMove) YSOriginalOperateMove(self, _cmd);
    if (![(UIView *)self superview]) {
        YSRestoreOperateMenuFrame((UIView *)self);
    }
}

static void YSInstallOperateShowHook(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class cls = NSClassFromString(@"WCOperateFloatView");
    if (!cls) return;
    SEL sel = NSSelectorFromString(@"showWithItemData:tipPoint:");
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) { YSLog(@"operate show hook skip no method"); return; }
    YSOriginalOperateShow = (void *)method_getImplementation(m);
    BOOL added = class_addMethod(cls, sel, (IMP)YSOperateShow,
                                 method_getTypeEncoding(m));
    if (!added) method_setImplementation(m, (IMP)YSOperateShow);
    Method hideM = class_getInstanceMethod(cls, NSSelectorFromString(@"hide"));
    if (hideM) {
        YSOriginalOperateHide = (void *)method_getImplementation(hideM);
        if (!class_addMethod(cls, NSSelectorFromString(@"hide"),
                             (IMP)YSOperateHide, method_getTypeEncoding(hideM))) {
            method_setImplementation(hideM, (IMP)YSOperateHide);
        }
    }
    Method moveM = class_getInstanceMethod(cls, @selector(didMoveToSuperview));
    if (moveM) {
        YSOriginalOperateMove = (void *)method_getImplementation(moveM);
        if (!class_addMethod(cls, @selector(didMoveToSuperview),
                             (IMP)YSOperateMove, method_getTypeEncoding(moveM))) {
            method_setImplementation(moveM, (IMP)YSOperateMove);
        }
    }
    installed = YES;
    YSLog(@"operate show hook installed");
}

static void YSTryInjectOperateMenu(UIView *candidate) {
    if (!candidate || !YSPreferences.enabled) return;
    // 独立 pill 方案：只确保 show/hide hook 已装，不再改原生菜单 frame
    YSInstallOperateShowHook();
}

static void (*YSOriginalAddSubview)(id, SEL, UIView *);

static void YSAddSubview(id self, SEL _cmd, UIView *subview) {
    if (YSOriginalAddSubview) YSOriginalAddSubview(self, _cmd, subview);
    if (!subview || !YSPreferences.enabled) return;
    if (subview.bounds.size.height > 80) return;
    if (!YSViewContainsText(subview, @"赞", 0) &&
        !YSViewContainsText(subview, @"评论", 0)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *candidate = subview;
        for (int i = 0; i < 6 && candidate; i++) {
            YSTryInjectOperateMenu(candidate);
            candidate = candidate.superview;
        }
        // 菜单复用重开时加的是父视图，内层候选在子视图里
        for (UIView *child in subview.subviews) {
            YSTryInjectOperateMenu(child);
        }
    });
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
            if (!YSLoadAlertShown && vc.view.window && !vc.presentedViewController &&
                ![defaults boolForKey:@"YSForward.loadAlertShown"]) {
                YSLoadAlertShown = YES;
                [defaults setBool:YES forKey:@"YSForward.loadAlertShown"];
                UIAlertController *alert =
                    [UIAlertController alertControllerWithTitle:@"Wcbb 已加载"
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

static BOOL YSSightValid(id self, SEL _cmd) { return YES; }

__attribute__((constructor))
static void YSForwardInit(void) {
    // 重签/多开版微信的 Bundle ID 常被改掉，不能只认 com.tencent.xin，
    // 否则插件注入成功也会直接不干活。含 tencent/xin/wechat 任一就生效；
    // 实在认不出也照常加载（靠朋友圈类名命中才挂手势，误伤面很小）。
    NSString *bundleID = [[NSBundle mainBundle].bundleIdentifier lowercaseString] ?: @"";
    BOOL looksLikeWeChat = [bundleID containsString:@"tencent"] ||
                           [bundleID containsString:@"xin"] ||
                           [bundleID containsString:@"wechat"];
    YSInstallCrashLogger();
    YSLog(@"init bundleID=%@ looksLikeWeChat=%d", bundleID, looksLikeWeChat);

    dispatch_async(dispatch_get_main_queue(), ^{
        YSInstallChatFeatures();
        YSInstallOperateShowHook();
        for (NSNumber *delay in @[@1, @3, @8, @20]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                    YSInstallChatFeatures();
                    YSInstallOperateShowHook();
                    YSInstallCrashLogger();
                });
        }
        Class sightCls = NSClassFromString(@"SightDraft");
        SEL validSel = NSSelectorFromString(@"isSightResourceValid");
        Method validM = sightCls
            ? class_getInstanceMethod(sightCls, validSel) : NULL;
        if (validM) {
            // 只改 SightDraft 自身方法；继承来的先给子类加方法，防污染父类
            BOOL own = NO;
            unsigned int mcount = 0;
            Method *methods = class_copyMethodList(sightCls, &mcount);
            for (unsigned int i = 0; i < mcount; i++)
                if (method_getName(methods[i]) == validSel) own = YES;
            free(methods);
            if (own) {
                method_setImplementation(validM, (IMP)YSSightValid);
            } else {
                class_addMethod(sightCls, validSel, (IMP)YSSightValid,
                                method_getTypeEncoding(validM));
            }
            YSLog(@"isSightResourceValid swizzled own=%d", own);
        }
        Class cls = [UIViewController class];
        Method method = class_getInstanceMethod(cls, @selector(viewDidAppear:));
        if (!method) return;
        YSOriginalViewDidAppear = (void *)method_getImplementation(method);
        method_setImplementation(method, (IMP)YSViewDidAppear);
        Method addSubviewMethod = class_getInstanceMethod([UIView class],
                                                          @selector(addSubview:));
        if (addSubviewMethod) {
            YSOriginalAddSubview = (void *)method_getImplementation(addSubviewMethod);
            method_setImplementation(addSubviewMethod, (IMP)YSAddSubview);
        }
        YSLog(@"朋友圈转发插件已加载，总开关=%d 带定位=%d",
              YSPreferences.enabled, YSPreferences.includeLocation);
    });
}
