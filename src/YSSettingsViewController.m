#import "YSSettingsViewController.h"
#import "YSPreferences.h"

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
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 2 : 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"开关" : @"说明";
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

- (void)enabledChanged:(UISwitch *)sender {
    YSPreferences.enabled = sender.on;
}

- (void)locationChanged:(UISwitch *)sender {
    YSPreferences.includeLocation = sender.on;
    [self.tableView reloadData];
}

@end
