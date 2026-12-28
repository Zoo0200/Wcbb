#import "YSSettingsViewController.h"
#import "YSPreferences.h"

@implementation YSSettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"朋友圈转发";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(close)];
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
    return @"关掉总开关后，长按朋友圈动态不再出现「转发」。\n"
           @"「转发带定位」打开时保留原动态定位，关掉则只转发图文/视频。";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                                   reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    if (indexPath.section == 1) {
        cell.textLabel.text = @"使用方法";
        cell.detailTextLabel.text = @"在朋友圈长按任意图文/视频动态，点「转发」";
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
