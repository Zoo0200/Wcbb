#import "YSSettingsViewController.h"
#import "YSPreferences.h"
#import "YSLog.h"

@implementation YSSettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"朋友圈转发";
    // 微信/收纳插件的导航栏是透明的且容器不传 safe area，
    // 不处理的话列表会整体上移钻到导航栏底下。
    self.edgesForExtendedLayout = UIRectEdgeNone;
    self.extendedLayoutIncludesOpaqueBars = NO;
    self.tableView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // 模态打开才需要「完成」关闭；被 push 进来（如收纳插件列表）用返回箭头即可
    BOOL isModal = self.navigationController.viewControllers.count <= 1;
    self.navigationItem.rightBarButtonItem = isModal
        ? [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                        target:self
                                                        action:@selector(close)]
        : nil;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat top = self.view.safeAreaInsets.top;
    UINavigationController *nav = self.navigationController;
    if (nav && !nav.navigationBarHidden && nav.navigationBar.superview) {
        CGRect navFrame = [self.view convertRect:nav.navigationBar.frame
                                        fromView:nav.navigationBar.superview];
        top = MAX(top, CGRectGetMaxY(navFrame));
    }
    if (top < 0) top = 0;
    UIEdgeInsets inset = self.tableView.contentInset;
    if (fabs(inset.top - top) > 0.5) {
        inset.top = top;
        self.tableView.contentInset = inset;
        self.tableView.scrollIndicatorInsets = inset;
    }
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 2 : (section == 1 ? 1 : 3);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"开关" : (section == 1 ? @"说明" : @"运行日志");
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section != 0) return nil;
    return @"关掉总开关后，朋友圈动态的「··」菜单里不再出现「转发」。\n"
           @"「转发带定位」打开时保留原动态定位，关掉则只转发图文/视频。";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                                   reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    if (indexPath.section == 2) {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (indexPath.row == 0) {
            cell.textLabel.text = @"导出运行日志";
            cell.detailTextLabel.text = @"出问题时导出发给作者定位";
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"导出崩溃日志";
            cell.detailTextLabel.text = @"闪退后导出发给作者定位";
        } else {
            cell.textLabel.text = @"清空运行日志";
            cell.detailTextLabel.text = @"复现问题前先清空，日志更干净";
        }
        return cell;
    }
    if (indexPath.section == 1) {
        cell.textLabel.text = @"使用方法";
        cell.detailTextLabel.text = @"点朋友圈动态右下角「··」，在「赞 / 评论」旁边点「转发」";
        cell.detailTextLabel.numberOfLines = 0;
        return cell;
    }

    UISwitch *toggle = [[UISwitch alloc] init];
    if (indexPath.row == 0) {
        cell.textLabel.text = @"朋友圈转发";
        cell.detailTextLabel.text = @"总开关";
        toggle.on = YSPreferences.enabled;
        [toggle addTarget:self action:@selector(enabledChanged:) forControlEvents:UIControlEventValueChanged];
    } else {
        cell.textLabel.text = @"转发时带定位";
        cell.detailTextLabel.text = YSPreferences.includeLocation ? @"保留原动态定位" : @"不带定位，只转图文/视频";
        toggle.on = YSPreferences.includeLocation;
        [toggle addTarget:self action:@selector(locationChanged:) forControlEvents:UIControlEventValueChanged];
    }
    cell.accessoryView = toggle;
    return cell;
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 2) return;
    if (indexPath.row == 2) {
        YSClearLog();
        YSLog(@"log cleared by user");
        return;
    }
    NSString *path = indexPath.row == 1 ? YSCrashLogFilePath() : YSLogFilePath();
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [@"(暂无日志)" writeToFile:path atomically:YES
                           encoding:NSUTF8StringEncoding error:nil];
    }
    UIActivityViewController *share = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]]
        applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    share.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(self.view.bounds),
                   CGRectGetMidY(self.view.bounds), 1, 1);
    [self presentViewController:share animated:YES completion:nil];
}

- (void)enabledChanged:(UISwitch *)sender {
    YSPreferences.enabled = sender.on;
}

- (void)locationChanged:(UISwitch *)sender {
    YSPreferences.includeLocation = sender.on;
    [self.tableView reloadData];
}

@end
