#import "YSForwardManager.h"
#import "YSAdapter.h"
#import "YSPreferences.h"
#import <Photos/Photos.h>
#import <objc/runtime.h>

@implementation YSMoment
@end

#pragma mark - 通用提取工具

/// 安全 KVC：key 不存在返回 nil，绝不抛异常把微信带崩
static id YSSafeValue(id object, NSString *key) {
    if (!object || !key) return nil;
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static id YSFirstValue(id object, NSString *const *keys, NSUInteger count) {
    for (NSUInteger i = 0; i < count; i++) {
        id value = YSSafeValue(object, keys[i]);
        if (value) return value;
    }
    return nil;
}

static NSURL *YSURLFromValue(id value) {
    if ([value isKindOfClass:[NSURL class]]) return value;
    if ([value isKindOfClass:[NSString class]] && [(NSString *)value length] > 0) {
        return [NSURL URLWithString:value];
    }
    return nil;
}

static BOOL YSLooksLikeVideo(NSURL *url, id media) {
    NSString *ext = url.pathExtension.lowercaseString;
    if ([@[@"mp4", @"mov", @"m4v"] containsObject:ext]) return YES;
    // 媒体类型字段：微信里视频通常 type != 1（图片），有就参考，没有按扩展名
    id type = YSSafeValue(media, @"type");
    if ([type respondsToSelector:@selector(intValue)] && [type intValue] == 4) return YES;
    return NO;
}

#pragma mark - 转发确认页

@interface YSForwardComposeViewController : UIViewController
@property (nonatomic, strong) YSMoment *moment;
@end

@implementation YSForwardComposeViewController {
    UITextView *_textView;
    UILabel *_mediaLabel;
    UISwitch *_locationSwitch;
    UIActivityIndicatorView *_spinner;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"转发朋友圈";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                      target:self
                                                      action:@selector(close)];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"发表"
                                         style:UIBarButtonItemStyleDone
                                        target:self
                                        action:@selector(publish)];

    _textView = [[UITextView alloc] init];
    _textView.font = [UIFont systemFontOfSize:16];
    _textView.text = self.moment.text ?: @"";
    _textView.layer.borderWidth = 0.5;
    _textView.layer.borderColor = [UIColor separatorColor].CGColor;
    _textView.layer.cornerRadius = 10;

    _mediaLabel = [[UILabel alloc] init];
    _mediaLabel.numberOfLines = 0;
    _mediaLabel.font = [UIFont systemFontOfSize:14];
    _mediaLabel.textColor = [UIColor secondaryLabelColor];
    if (self.moment.videoURL) {
        _mediaLabel.text = @"包含 1 个视频，发表时会先保存到相册并复制文案";
    } else {
        _mediaLabel.text = [NSString stringWithFormat:@"包含 %lu 张图片，发表时会先保存到相册并复制文案",
                            (unsigned long)MAX(self.moment.imageURLs.count, self.moment.fallbackImages.count)];
    }

    UILabel *locationTitle = [[UILabel alloc] init];
    locationTitle.text = self.moment.locationName.length > 0
        ? [NSString stringWithFormat:@"带定位：%@", self.moment.locationName]
        : @"带定位（原动态无定位）";
    locationTitle.font = [UIFont systemFontOfSize:15];
    locationTitle.numberOfLines = 0;

    _locationSwitch = [[UISwitch alloc] init];
    // 初始值跟随全局「转发带定位」开关，这一次转发里还能临时改
    _locationSwitch.on = YSPreferences.includeLocation && self.moment.locationName.length > 0;
    _locationSwitch.enabled = self.moment.locationName.length > 0;

    UIStackView *locationRow = [[UIStackView alloc] initWithArrangedSubviews:@[locationTitle, _locationSwitch]];
    locationRow.axis = UILayoutConstraintAxisHorizontal;
    locationRow.spacing = 12;
    locationRow.alignment = UIStackViewAlignmentCenter;

    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.hidesWhenStopped = YES;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_textView, _mediaLabel, locationRow, _spinner]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:guide.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-16],
        [_textView.heightAnchor constraintEqualToConstant:140],
    ]];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSString *)finalText {
    NSString *text = _textView.text ?: @"";
    if (_locationSwitch.on && self.moment.locationName.length > 0) {
        // 原生发表页定位字段适配前，先把定位以文案形式带上，不丢信息
        text = [text stringByAppendingFormat:@"\n📍%@", self.moment.locationName];
    }
    return text;
}

/// 尝试跳微信原生发表页；类不存在/实例化失败返回 NO，走保存相册兜底
- (BOOL)tryNativeCompose {
    for (NSUInteger i = 0; i < YS_COUNT(YSAdapterComposeVCNames); i++) {
        Class cls = NSClassFromString(YSAdapterComposeVCNames[i]);
        if (!cls || ![cls isSubclassOfClass:[UIViewController class]]) continue;
        UIViewController *compose = [[cls alloc] init];
        if (!compose) continue;
        // 常见属性名逐个尝试注入，注入不上也不影响页面打开
        @try { [compose setValue:[self finalText] forKey:@"text"]; } @catch (__unused NSException *e) {}
        @try { [compose setValue:[self finalText] forKey:@"contentDesc"]; } @catch (__unused NSException *e) {}
        if (_locationSwitch.on && self.moment.locationName.length > 0) {
            @try { [compose setValue:self.moment.locationName forKey:@"locationName"]; } @catch (__unused NSException *e) {}
        }
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:compose];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [self presentViewController:nav animated:YES completion:nil];
        return YES;
    }
    return NO;
}

- (void)publish {
    if ([self tryNativeCompose]) return;

    // 兜底：媒体存相册 + 文案进剪贴板，用户到朋友圈选图粘贴即可发表
    [_spinner startAnimating];
    self.navigationItem.rightBarButtonItem.enabled = NO;
    [UIPasteboard generalPasteboard].string = [self finalText];

    NSMutableArray<NSURL *> *urls = [NSMutableArray arrayWithArray:self.moment.imageURLs ?: @[]];
    BOOL isVideo = self.moment.videoURL != nil;
    if (isVideo) [urls addObject:self.moment.videoURL];

    NSArray<UIImage *> *fallbackImages = self.moment.fallbackImages ?: @[];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSString *> *files = [NSMutableArray array];
        if (urls.count == 0) {
            for (UIImage *image in fallbackImages) {
                NSData *data = UIImageJPEGRepresentation(image, 0.95);
                if (!data) continue;
                NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                  [NSString stringWithFormat:@"%@.jpg", NSUUID.UUID.UUIDString]];
                if ([data writeToFile:path atomically:YES]) [files addObject:path];
            }
        }
        for (NSURL *url in urls) {
            NSData *data = [NSData dataWithContentsOfURL:url];
            if (!data) continue;
            NSString *ext = url.pathExtension.length > 0 ? url.pathExtension : (isVideo ? @"mp4" : @"jpg");
            NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"%@.%@", NSUUID.UUID.UUIDString, ext]];
            if ([data writeToFile:path atomically:YES]) [files addObject:path];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [self saveFilesToPhotos:files isVideo:isVideo];
        });
    });
}

- (void)saveFilesToPhotos:(NSArray<NSString *> *)files isVideo:(BOOL)isVideo {
    void (^finish)(NSString *) = ^(NSString *message) {
        [self->_spinner stopAnimating];
        UIAlertController *alert =
            [UIAlertController alertControllerWithTitle:@"转发准备好了"
                                                message:message
                                         preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            [self close];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    };

    if (files.count == 0) {
        finish(@"文案已复制，但媒体下载失败。可以先手动保存原图/视频，再粘贴文案发表。");
        return;
    }

    [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly handler:^(PHAuthorizationStatus status) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (status != PHAuthorizationStatusAuthorized && status != PHAuthorizationStatusLimited) {
                finish(@"文案已复制，但没拿到相册权限，媒体没存上。去设置里允许微信访问照片后再试。");
                return;
            }
            [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
                for (NSString *path in files) {
                    PHAssetCreationRequest *request = [PHAssetCreationRequest creationRequestForAsset];
                    [request addResourceWithType:isVideo ? PHAssetResourceTypeVideo : PHAssetResourceTypePhoto
                                         fileURL:[NSURL fileURLWithPath:path]
                                         options:nil];
                }
            } completionHandler:^(BOOL success, NSError *error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    finish(success
                        ? @"媒体已保存到相册，文案已复制。去朋友圈发表时选上这些媒体，粘贴文案即可。"
                        : [NSString stringWithFormat:@"文案已复制，媒体保存失败：%@", error.localizedDescription ?: @"未知错误"]);
                });
            }];
        });
    }];
}

@end


#pragma mark - 深度扫描兜底（8.0.81 内部结构未知时）

static NSString *YSLastDiagnostic = nil;

static BOOL YSIsSystemClass(Class cls) {
    NSString *name = NSStringFromClass(cls);
    return [name hasPrefix:@"NS"] || [name hasPrefix:@"UI"] || [name hasPrefix:@"CA"] ||
           [name hasPrefix:@"_"] || [name isEqualToString:@"NSObject"];
}

/// 收集一个对象所有对象型 ivar 的值（只看自定义类层级，防爆）
static NSArray *YSIvarValues(id object) {
    NSMutableArray *values = [NSMutableArray array];
    Class cls = [object class];
    while (cls && !YSIsSystemClass(cls)) {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(cls, &count);
        for (unsigned int i = 0; i < count; i++) {
            const char *type = ivar_getTypeEncoding(ivars[i]);
            if (!type || type[0] != '@') continue;
            @try {
                id value = object_getIvar(object, ivars[i]);
                if (value) [values addObject:value];
            } @catch (__unused NSException *e) {}
        }
        free(ivars);
        cls = class_getSuperclass(cls);
    }
    return values;
}

static BOOL YSLooksLikeMediaURL(NSString *string, BOOL *isVideo) {
    NSString *lower = string.lowercaseString;
    if (![lower hasPrefix:@"http"]) return NO;
    if ([lower containsString:@"headimg"] || [lower containsString:@"avatar"]) return NO;
    NSArray *videoExts = @[@".mp4", @".mov", @".m4v"];
    for (NSString *ext in videoExts) {
        if ([lower containsString:ext]) { *isVideo = YES; return YES; }
    }
    NSArray *imageMarks = @[@".jpg", @".jpeg", @".png", @".webp", @".gif",
                            @"mmbiz", @"qpic", @"snsvideo", @"wxsns", @"/sns/"];
    for (NSString *mark in imageMarks) {
        if ([lower containsString:mark]) { *isVideo = NO; return YES; }
    }
    return NO;
}

/// BFS 深扫 cell 及其模型图，收集文案候选、媒体 URL、界面上已显示的图片
static YSMoment *YSDeepScanMoment(UITableViewCell *cell) {
    NSMutableArray *queue = [NSMutableArray arrayWithObject:cell];
    NSMutableSet *visited = [NSMutableSet set];
    NSMutableArray<NSString *> *textCandidates = [NSMutableArray array];
    NSMutableArray<NSURL *> *images = [NSMutableArray array];
    NSMutableSet<NSString *> *seenURLs = [NSMutableSet set];
    NSURL *videoURL = nil;
    NSMutableArray<UIImage *> *fallbackImages = [NSMutableArray array];
    NSMutableArray<NSString *> *classNames = [NSMutableArray array];

    // 先扫界面：标签文案 + 已显示的大图
    NSMutableArray<UIView *> *viewQueue = [NSMutableArray arrayWithObject:cell];
    while (viewQueue.count > 0) {
        UIView *view = viewQueue.firstObject;
        [viewQueue removeObjectAtIndex:0];
        if ([view isKindOfClass:[UILabel class]]) {
            NSString *text = ((UILabel *)view).text;
            if (text.length >= 2) [textCandidates addObject:text];
        }
        if ([view isKindOfClass:[UIImageView class]]) {
            UIImage *image = ((UIImageView *)view).image;
            if (image && image.size.width >= 100 && image.size.height >= 100 &&
                view.bounds.size.width >= 80) {
                [fallbackImages addObject:image];
            }
        }
        [viewQueue addObjectsFromArray:view.subviews];
    }

    NSUInteger scanned = 0;
    while (queue.count > 0 && scanned < 3000) {
        id object = queue.firstObject;
        [queue removeObjectAtIndex:0];
        NSValue *key = [NSValue valueWithPointer:(__bridge void *)object];
        if ([visited containsObject:key]) continue;
        [visited addObject:key];
        scanned++;

        if ([object isKindOfClass:[NSString class]]) {
            NSString *string = object;
            BOOL isVideo = NO;
            if (YSLooksLikeMediaURL(string, &isVideo)) {
                if (![seenURLs containsObject:string]) {
                    [seenURLs addObject:string];
                    NSURL *url = [NSURL URLWithString:string];
                    if (url) {
                        if (isVideo) { if (!videoURL) videoURL = url; }
                        else [images addObject:url];
                    }
                }
            } else if (string.length >= 4 && ![string hasPrefix:@"http"]) {
                [textCandidates addObject:string];
            }
            continue;
        }
        if ([object isKindOfClass:[NSURL class]]) {
            NSString *string = [(NSURL *)object absoluteString];
            BOOL isVideo = NO;
            if (string && YSLooksLikeMediaURL(string, &isVideo) && ![seenURLs containsObject:string]) {
                [seenURLs addObject:string];
                if (isVideo) { if (!videoURL) videoURL = object; }
                else [images addObject:object];
            }
            continue;
        }
        if ([object isKindOfClass:[NSArray class]] || [object isKindOfClass:[NSSet class]]) {
            for (id item in object) [queue addObject:item];
            continue;
        }
        if ([object isKindOfClass:[NSDictionary class]]) {
            for (id item in [(NSDictionary *)object allValues]) [queue addObject:item];
            continue;
        }
        if ([object isKindOfClass:[NSData class]] || [object isKindOfClass:[NSNumber class]] ||
            [object isKindOfClass:[NSDate class]] || [object isKindOfClass:[UIImage class]]) {
            continue;
        }
        NSString *className = NSStringFromClass([object class]);
        if (classNames.count < 8 && ![classNames containsObject:className]) {
            [classNames addObject:className];
        }
        // UIView 只沿子视图走，不钻系统 ivar
        if ([object isKindOfClass:[UIView class]]) {
            for (UIView *subview in ((UIView *)object).subviews) [queue addObject:subview];
        }
        [queue addObjectsFromArray:YSIvarValues(object)];
    }

    // 文案取最长的非日期候选
    NSString *bestText = @"";
    for (NSString *candidate in textCandidates) {
        if ([candidate containsString:@"(昨天)"] || [candidate containsString:@"分钟前"] ||
            [candidate containsString:@"小时前"]) continue;
        if (candidate.length > bestText.length && candidate.length < 2000) bestText = candidate;
    }

    YSLastDiagnostic = [NSString stringWithFormat:@"cell=%@ 扫描=%lu 文案=%lu字 图片URL=%lu 视频=%@ 界面图=%lu 类=%@",
                        NSStringFromClass([cell class]), (unsigned long)scanned,
                        (unsigned long)bestText.length, (unsigned long)images.count,
                        videoURL ? @"有" : @"无", (unsigned long)fallbackImages.count,
                        [classNames componentsJoinedByString:@","]];
    NSLog(@"[YSForward] %@", YSLastDiagnostic);

    if (bestText.length == 0 && images.count == 0 && !videoURL && fallbackImages.count == 0) {
        return nil;
    }
    YSMoment *moment = [[YSMoment alloc] init];
    moment.text = bestText;
    moment.imageURLs = images;
    moment.videoURL = videoURL;
    moment.fallbackImages = fallbackImages;
    return moment;
}

#pragma mark - Manager

@implementation YSForwardManager

+ (YSMoment *)momentFromCell:(UITableViewCell *)cell {
    id model = YSFirstValue(cell, YSAdapterModelKeys, YS_COUNT(YSAdapterModelKeys));
    if (!model) {
        // 再往 cell 的 contentView 子视图上找一层
        for (UIView *subview in cell.contentView.subviews) {
            model = YSFirstValue(subview, YSAdapterModelKeys, YS_COUNT(YSAdapterModelKeys));
            if (model) break;
        }
    }
    if (!model) return YSDeepScanMoment(cell);

    YSMoment *moment = [[YSMoment alloc] init];
    id text = YSFirstValue(model, YSAdapterTextKeys, YS_COUNT(YSAdapterTextKeys));
    moment.text = [text isKindOfClass:[NSString class]] ? text : @"";

    NSMutableArray<NSURL *> *images = [NSMutableArray array];
    id mediaList = YSFirstValue(model, YSAdapterMediaListKeys, YS_COUNT(YSAdapterMediaListKeys));
    if ([mediaList isKindOfClass:[NSArray class]]) {
        for (id media in (NSArray *)mediaList) {
            NSURL *url = YSURLFromValue(YSFirstValue(media, YSAdapterMediaURLKeys, YS_COUNT(YSAdapterMediaURLKeys)));
            if (!url) continue;
            if (YSLooksLikeVideo(url, media)) {
                moment.videoURL = url;
            } else {
                [images addObject:url];
            }
        }
    }
    moment.imageURLs = images;

    id location = YSFirstValue(model, YSAdapterLocationKeys, YS_COUNT(YSAdapterLocationKeys));
    if ([location isKindOfClass:[NSString class]]) {
        moment.locationName = location;
    } else if (location) {
        id name = YSFirstValue(location, YSAdapterLocationNameKeys, YS_COUNT(YSAdapterLocationNameKeys));
        moment.locationName = [name isKindOfClass:[NSString class]] ? name : nil;
    }

    if (moment.text.length == 0 && images.count == 0 && !moment.videoURL) {
        YSMoment *scanned = YSDeepScanMoment(cell);
        if (scanned) {
            if (!scanned.locationName) scanned.locationName = moment.locationName;
            return scanned;
        }
        return nil;
    }
    return moment;
}

+ (NSString *)lastDiagnostic { return YSLastDiagnostic ?: @"无"; }

+ (void)presentForwardForMoment:(YSMoment *)moment fromViewController:(UIViewController *)presenter {
    YSForwardComposeViewController *compose = [[YSForwardComposeViewController alloc] init];
    compose.moment = moment;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:compose];
    [presenter presentViewController:nav animated:YES completion:nil];
}

@end
