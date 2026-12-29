#import "YSSettingsViewController.h"
#import "YSPreferences.h"
#import "YSLog.h"
#import "YSChatFeatures.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// 设置页：普通 Grouped 样式（液态玻璃下 inset-grouped 曾崩、
// viewDidLayoutSubviews 改 inset 曾卡死，均不用），顶部渐变卡片头，
// 分组：朋友圈转发 / 聊天功能 / 记录管理 / 配置备份 / 运行日志。

#pragma mark - 记录列表页

@interface YSRecordsViewController : UITableViewController
@property (nonatomic, copy) NSString *recordType;
- (instancetype)initWithType:(NSString *)type title:(NSString *)title;
@end

@implementation YSRecordsViewController

- (instancetype)initWithType:(NSString *)type title:(NSString *)title {
    if (self = [super initWithStyle:UITableViewStyleGrouped]) {
        _recordType = [type copy];
        self.title = title;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.edgesForExtendedLayout = UIRectEdgeNone;
    self.tableView.contentInsetAdjustmentBehavior =
        UIScrollViewContentInsetAdjustmentNever;
    self.tableView.contentInset = UIEdgeInsetsMake(110, 0, 0, 0);
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"清空"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(clearAll)];
}

- (void)clearAll {
    YSClearRecordsForType(self.recordType);
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView
    numberOfRowsInSection:(NSInteger)section {
    return MAX((NSInteger)YSRecordsForType(self.recordType).count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell =
        [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                               reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    NSArray *records = YSRecordsForType(self.recordType);
    if (!records.count) {
        cell.textLabel.text = @"暂无记录";
        cell.textLabel.textColor = UIColor.secondaryLabelColor;
        return cell;
    }
    NSDictionary *record = records[indexPath.row];
    cell.textLabel.text = record[@"title"];
    cell.textLabel.numberOfLines = 0;
    NSString *detail = record[@"detail"];
    cell.detailTextLabel.text = detail.length
        ? [NSString stringWithFormat:@"%@  %@", record[@"time"], detail]
        : record[@"time"];
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    return cell;
}

@end

#pragma mark - 设置页

@interface YSSettingsViewController () <UIDocumentPickerDelegate>
@end

@implementation YSSettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleGrouped];
}

- (UIView *)headerCard {
    CGFloat width = UIScreen.mainScreen.bounds.size.width - 32;
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(16, 12, width, 96)];
    CAGradientLayer *gradient = [CAGradientLayer layer];
    gradient.frame = card.bounds;
    gradient.colors = @[
        (id)[UIColor colorWithRed:0.10 green:0.62 blue:0.35 alpha:1].CGColor,
        (id)[UIColor colorWithRed:0.05 green:0.45 blue:0.55 alpha:1].CGColor,
    ];
    gradient.startPoint = CGPointMake(0, 0);
    gradient.endPoint = CGPointMake(1, 1);
    gradient.cornerRadius = 18;
    [card.layer addSublayer:gradient];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(20, 18, width - 40, 30)];
    title.text = @"暴暴助手";
    title.font = [UIFont systemFontOfSize:24 weight:UIFontWeightBold];
    title.textColor = UIColor.whiteColor;
    [card addSubview:title];

    UILabel *sub = [[UILabel alloc] initWithFrame:CGRectMake(20, 52, width - 40, 22)];
    sub.text = @"朋友圈转发 · 防撤回 · 复读 · 语音转发    作者：暴暴";
    sub.font = [UIFont systemFontOfSize:13];
    sub.textColor = [UIColor.whiteColor colorWithAlphaComponent:0.85];
    [card addSubview:sub];

    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0,
        UIScreen.mainScreen.bounds.size.width, 120)];
    [wrap addSubview:card];
    return wrap;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"暴暴助手";
    self.edgesForExtendedLayout = UIRectEdgeNone;
    self.extendedLayoutIncludesOpaqueBars = NO;
    self.tableView.contentInsetAdjustmentBehavior =
        UIScrollViewContentInsetAdjustmentNever;
    self.tableView.contentInset = UIEdgeInsetsMake(110, 0, 0, 0);
    self.tableView.tableHeaderView = [self headerCard];
    self.tableView.rowHeight = 56;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    BOOL isModal = self.navigationController.viewControllers.count <= 1;
    self.navigationItem.rightBarButtonItem = isModal
        ? [[UIBarButtonItem alloc]
              initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                   target:self
                                   action:@selector(close)]
        : nil;
    [self.tableView reloadData];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

// section: 0 朋友圈 1 聊天 2 记录 3 备份 4 日志
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 5;
}

- (NSInteger)tableView:(UITableView *)tableView
    numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return 2;
        case 1: return 5;
        case 2: return 3;
        case 3: return 2;
        default: return 3;
    }
}

- (NSString *)tableView:(UITableView *)tableView
    titleForHeaderInSection:(NSInteger)section {
    return @[@"朋友圈转发", @"聊天功能", @"记录管理", @"配置备份", @"运行日志"][section];
}

- (NSString *)tableView:(UITableView *)tableView
    titleForFooterInSection:(NSInteger)section {
    switch (section) {
        case 0:
            return @"点朋友圈动态右下角「··」，在「赞 / 评论」旁边点「转发」，"
                   @"图文/视频、文案、定位预填好，只需点发表。";
        case 1:
            return @"防撤回默认开启：拦截对方撤回并保留原消息，同时记录到下方列表。"
                   @"红包与收款只记录展示，不会自动抢红包或收款。";
        case 3:
            return @"备份导出全部开关配置为 JSON 文件，还原时选择该文件即可。";
        default:
            return nil;
    }
}

- (void)configureIcon:(UITableViewCell *)cell
                 name:(NSString *)symbol
                color:(UIColor *)color {
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:17
                                                        weight:UIImageSymbolWeightMedium];
    UIImage *image = [UIImage systemImageNamed:symbol withConfiguration:config];
    cell.imageView.image = image;
    cell.imageView.tintColor = UIColor.whiteColor;
    cell.imageView.backgroundColor = color;
    cell.imageView.layer.cornerRadius = 7;
    cell.imageView.layer.masksToBounds = YES;
    cell.imageView.contentMode = UIViewContentModeCenter;
}

- (UITableViewCell *)switchCell:(NSString *)title
                         detail:(NSString *)detail
                           icon:(NSString *)icon
                          color:(UIColor *)color
                             on:(BOOL)on
                         action:(SEL)action {
    UITableViewCell *cell =
        [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                               reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = title;
    cell.detailTextLabel.text = detail;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    [self configureIcon:cell name:icon color:color];
    UISwitch *toggle = [[UISwitch alloc] init];
    toggle.on = on;
    toggle.onTintColor = [UIColor colorWithRed:0.10 green:0.62 blue:0.35 alpha:1];
    [toggle addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = toggle;
    return cell;
}

- (UITableViewCell *)actionCell:(NSString *)title
                         detail:(NSString *)detail
                           icon:(NSString *)icon
                          color:(UIColor *)color {
    UITableViewCell *cell =
        [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                               reuseIdentifier:nil];
    cell.textLabel.text = title;
    cell.detailTextLabel.text = detail;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    [self configureIcon:cell name:icon color:color];
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSInteger s = indexPath.section, r = indexPath.row;
    if (s == 0) {
        if (r == 0) {
            return [self switchCell:@"朋友圈转发" detail:@"「··」菜单出现转发按钮"
                               icon:@"arrowshape.turn.up.right.fill"
                              color:UIColor.systemGreenColor
                                 on:YSPreferences.enabled
                             action:@selector(enabledChanged:)];
        }
        return [self switchCell:@"转发时带定位"
                         detail:YSPreferences.includeLocation
                             ? @"保留原动态定位" : @"不带定位，只转图文/视频"
                           icon:@"location.fill"
                          color:UIColor.systemBlueColor
                             on:YSPreferences.includeLocation
                         action:@selector(locationChanged:)];
    }
    if (s == 1) {
        switch (r) {
            case 0:
                return [self switchCell:@"消息防撤回" detail:@"拦截撤回，保留原消息（默认开）"
                                   icon:@"shield.fill" color:UIColor.systemOrangeColor
                                     on:YSPreferences.antiRevoke
                                 action:@selector(antiRevokeChanged:)];
            case 1:
                return [self switchCell:@"长按复读" detail:@"文本消息长按菜单加「复读」"
                                   icon:@"plus.bubble.fill" color:UIColor.systemPurpleColor
                                     on:YSPreferences.repeatMenu
                                 action:@selector(repeatChanged:)];
            case 2:
                return [self switchCell:@"语音转发" detail:@"语音消息长按菜单加「转发」"
                                   icon:@"mic.fill" color:UIColor.systemTealColor
                                     on:YSPreferences.voiceForward
                                 action:@selector(voiceChanged:)];
            case 3:
                return [self switchCell:@"退群监控" detail:@"群成员退出时提示并记录"
                                   icon:@"person.crop.circle.badge.minus"
                                  color:UIColor.systemIndigoColor
                                     on:YSPreferences.quitMonitor
                                 action:@selector(quitChanged:)];
            default:
                return [self switchCell:@"红包与收款记录" detail:@"只记录展示，不自动抢/收款"
                                   icon:@"envelope.fill" color:UIColor.systemRedColor
                                     on:YSPreferences.paymentRecord
                                 action:@selector(paymentChanged:)];
        }
    }
    if (s == 2) {
        NSArray *titles = @[@"撤回记录", @"退群记录", @"红包与收款"];
        NSArray *types = @[@"revoke", @"quit", @"payment"];
        NSArray *icons = @[@"arrow.uturn.backward", @"person.2.slash", @"list.bullet.rectangle"];
        NSUInteger count = YSRecordsForType(types[r]).count;
        return [self actionCell:titles[r]
                         detail:[NSString stringWithFormat:@"共 %lu 条",
                                     (unsigned long)count]
                           icon:icons[r] color:UIColor.systemGrayColor];
    }
    if (s == 3) {
        if (r == 0) {
            return [self actionCell:@"备份配置" detail:@"导出开关配置 JSON 文件"
                               icon:@"square.and.arrow.up" color:UIColor.systemBlueColor];
        }
        return [self actionCell:@"还原配置" detail:@"选择备份文件恢复开关"
                           icon:@"square.and.arrow.down" color:UIColor.systemGreenColor];
    }
    NSArray *titles = @[@"导出运行日志", @"导出崩溃日志", @"清空运行日志"];
    NSArray *details = @[@"出问题时导出发给作者定位", @"闪退后导出发给作者定位",
                         @"复现问题前先清空，日志更干净"];
    return [self actionCell:titles[r] detail:details[r]
                       icon:@"doc.text" color:UIColor.systemGrayColor];
}

#pragma mark - 点击处理

- (void)shareFileAtPath:(NSString *)path {
    UIActivityViewController *share = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]]
        applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    share.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(self.view.bounds),
                   CGRectGetMidY(self.view.bounds), 1, 1);
    [self presentViewController:share animated:YES completion:nil];
}

- (void)showAlert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:title message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好"
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger s = indexPath.section, r = indexPath.row;
    if (s == 2) {
        NSArray *titles = @[@"撤回记录", @"退群记录", @"红包与收款"];
        NSArray *types = @[@"revoke", @"quit", @"payment"];
        YSRecordsViewController *vc =
            [[YSRecordsViewController alloc] initWithType:types[r] title:titles[r]];
        [self.navigationController pushViewController:vc animated:YES];
        return;
    }
    if (s == 3 && r == 0) {
        NSData *data = [NSJSONSerialization
            dataWithJSONObject:YSPreferences.exportDictionary
                       options:NSJSONWritingPrettyPrinted error:nil];
        NSString *docs = NSSearchPathForDirectoriesInDomains(
            NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *path = [docs stringByAppendingPathComponent:@"YSForward-backup.json"];
        [data writeToFile:path atomically:YES];
        [self shareFileAtPath:path];
        return;
    }
    if (s == 3 && r == 1) {
        UIDocumentPickerViewController *picker =
            [[UIDocumentPickerViewController alloc]
                initForOpeningContentTypes:@[UTTypeJSON, UTTypePlainText]
                                    asCopy:YES];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
        return;
    }
    if (s == 4) {
        if (r == 2) {
            YSClearLog();
            YSLog(@"log cleared by user");
            return;
        }
        NSString *path = r == 1 ? YSCrashLogFilePath() : YSLogFilePath();
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
            [@"(暂无日志)" writeToFile:path atomically:YES
                               encoding:NSUTF8StringEncoding error:nil];
        }
        [self shareFileAtPath:path];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    NSData *data = [NSData dataWithContentsOfURL:url];
    id json = data ? [NSJSONSerialization JSONObjectWithData:data
                                                      options:0 error:nil] : nil;
    NSInteger count = [YSPreferences importDictionary:json];
    [self.tableView reloadData];
    [self showAlert:count > 0 ? @"还原成功" : @"还原失败"
            message:count > 0
                ? [NSString stringWithFormat:@"已恢复 %ld 项开关配置", (long)count]
                : @"文件不是有效的暴暴助手备份"];
}

#pragma mark - 开关

- (void)enabledChanged:(UISwitch *)sender { YSPreferences.enabled = sender.on; }
- (void)locationChanged:(UISwitch *)sender {
    YSPreferences.includeLocation = sender.on;
    [self.tableView reloadData];
}
- (void)antiRevokeChanged:(UISwitch *)sender { YSPreferences.antiRevoke = sender.on; }
- (void)repeatChanged:(UISwitch *)sender { YSPreferences.repeatMenu = sender.on; }
- (void)voiceChanged:(UISwitch *)sender { YSPreferences.voiceForward = sender.on; }
- (void)quitChanged:(UISwitch *)sender { YSPreferences.quitMonitor = sender.on; }
- (void)paymentChanged:(UISwitch *)sender { YSPreferences.paymentRecord = sender.on; }

@end
