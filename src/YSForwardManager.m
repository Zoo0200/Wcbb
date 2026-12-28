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

@interface YSForwardComposeViewController : UIViewController <NSURLSessionDownloadDelegate>
@property (nonatomic, strong) YSMoment *moment;
@end

@implementation YSForwardComposeViewController {
    UITextView *_textView;
    UILabel *_mediaLabel;
    UILabel *_progressLabel;
    UISwitch *_locationSwitch;
    UIActivityIndicatorView *_spinner;
    NSURLSession *_session;
    NSArray<NSURL *> *_downloadURLs;
    NSMutableArray<NSString *> *_downloadedFiles;
    NSUInteger _downloadIndex;
    BOOL _isVideoDownload;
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

    _progressLabel = [[UILabel alloc] init];
    _progressLabel.font = [UIFont systemFontOfSize:15];
    _progressLabel.textColor = [UIColor secondaryLabelColor];
    _progressLabel.hidden = YES;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_textView, _mediaLabel, locationRow, _progressLabel, _spinner]];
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
    if (urls.count == 0) {
        NSMutableArray<NSString *> *files = [NSMutableArray array];
        for (UIImage *image in fallbackImages) {
            NSData *data = UIImageJPEGRepresentation(image, 0.95);
            if (!data) continue;
            NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"%@.jpg", NSUUID.UUID.UUIDString]];
            if ([data writeToFile:path atomically:YES]) [files addObject:path];
        }
        [self updateProgress:1.0];
        [self saveFilesToPhotos:files isVideo:isVideo];
        return;
    }
    // 逐个下载并显示进度百分比
    _downloadURLs = urls;
    _downloadedFiles = [NSMutableArray array];
    _downloadIndex = 0;
    _isVideoDownload = isVideo;
    _session = [NSURLSession sessionWithConfiguration:
                    [NSURLSessionConfiguration defaultSessionConfiguration]
                                             delegate:self
                                        delegateQueue:nil];
    [self updateProgress:0];
    [self startNextDownload];
}

- (void)updateProgress:(double)fraction {
    if (fraction < 0) fraction = 0;
    if (fraction > 1) fraction = 1;
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_progressLabel.hidden = NO;
        self->_progressLabel.text = [NSString stringWithFormat:@"正在下载媒体… %d%%",
                                     (int)lround(fraction * 100)];
    });
}

- (void)startNextDownload {
    if (_downloadIndex >= _downloadURLs.count) {
        [_session finishTasksAndInvalidate];
        _session = nil;
        [self updateProgress:1.0];
        [self saveFilesToPhotos:_downloadedFiles isVideo:_isVideoDownload];
        return;
    }
    NSURLSessionDownloadTask *task =
        [_session downloadTaskWithURL:_downloadURLs[_downloadIndex]];
    [task resume];
}

- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
      didWriteData:(int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    double fileFraction = totalBytesExpectedToWrite > 0
        ? (double)totalBytesWritten / (double)totalBytesExpectedToWrite
        : 0;
    double overall = _downloadURLs.count > 0
        ? ((double)_downloadIndex + fileFraction) / (double)_downloadURLs.count
        : fileFraction;
    [self updateProgress:overall];
}

- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
didFinishDownloadingToURL:(NSURL *)location {
    NSURL *sourceURL = _downloadIndex < _downloadURLs.count
        ? _downloadURLs[_downloadIndex] : nil;
    NSString *ext = sourceURL.pathExtension.length > 0
        ? sourceURL.pathExtension : (_isVideoDownload ? @"mp4" : @"jpg");
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"%@.%@", NSUUID.UUID.UUIDString, ext]];
    NSError *error = nil;
    if ([[NSFileManager defaultManager] moveItemAtURL:location
                                                toURL:[NSURL fileURLWithPath:path]
                                                error:&error]) {
        [_downloadedFiles addObject:path];
    }
    _downloadIndex++;
    [self updateProgress:_downloadURLs.count > 0
        ? (double)_downloadIndex / (double)_downloadURLs.count : 1.0];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self startNextDownload];
    });
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    if (!error) return; // 成功已在 didFinishDownloadingToURL 里推进
    _downloadIndex++;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self startNextDownload];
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

/// 安全版深扫：只钻 cell/子视图一层找模型，再扫模型属性（KVC），全程限量防闪退
static YSMoment *YSDeepScanMoment(UITableViewCell *cell) {
    NSMutableArray<NSString *> *textCandidates = [NSMutableArray array];
    NSMutableArray<NSString *> *labelCandidates = [NSMutableArray array];
    NSMutableArray<NSURL *> *images = [NSMutableArray array];
    NSMutableSet<NSString *> *seenURLs = [NSMutableSet set];
    __block NSURL *videoURL = nil;
    __block NSString *parsedText = nil;
    NSMutableArray<UIImage *> *fallbackImages = [NSMutableArray array];
    NSMutableArray<NSString *> *classNames = [NSMutableArray array];
    NSMutableArray *roots = [NSMutableArray array];

    void (^collectURLString)(NSString *, BOOL) = ^(NSString *urlString, BOOL forceVideo) {
        if ([seenURLs containsObject:urlString]) return;
        NSURL *url = [NSURL URLWithString:urlString];
        if (!url) return;
        [seenURLs addObject:urlString];
        if (forceVideo) { if (!videoURL) videoURL = url; }
        else if (images.count < 9) [images addObject:url];
    };

    void (^collectString)(NSString *) = ^(NSString *string) {
        if (![string isKindOfClass:[NSString class]] || string.length == 0) return;
        // 微信模型 description 形如 feedId:..., content:title:..., desc:文案, media:({...url[http://...]})
        // 这种整串不能当文案，要把 desc 和媒体 URL 抠出来。
        if ([string containsString:@"feedId:"] && [string containsString:@"media:"]) {
            NSRange descRange = [string rangeOfString:@"desc:"];
            NSRange mediaRange = [string rangeOfString:@", media:"];
            if (descRange.location != NSNotFound && mediaRange.location != NSNotFound &&
                NSMaxRange(descRange) < mediaRange.location && !parsedText) {
                NSString *desc = [[string substringWithRange:
                    NSMakeRange(NSMaxRange(descRange), mediaRange.location - NSMaxRange(descRange))]
                    stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (desc.length > 0 && ![desc isEqualToString:@"Sight"]) parsedText = desc;
            }
            NSRegularExpression *urlRegex = [NSRegularExpression
                regularExpressionWithPattern:@"url\\[(https?://[^\\]]+)\\]" options:0 error:nil];
            NSArray<NSTextCheckingResult *> *matches =
                [urlRegex matchesInString:string options:0 range:NSMakeRange(0, string.length)];
            for (NSTextCheckingResult *match in matches) {
                NSString *urlString = [string substringWithRange:[match rangeAtIndex:1]];
                NSUInteger prefixStart = match.range.location > 240 ? match.range.location - 240 : 0;
                NSString *prefix = [string substringWithRange:
                    NSMakeRange(prefixStart, match.range.location - prefixStart)];
                // thumbUrl 是封面图，跳过；dataUrl 才是原图/视频
                NSRange thumbRange = [prefix rangeOfString:@"thumbUrl" options:NSBackwardsSearch];
                NSRange dataRange = [prefix rangeOfString:@"dataUrl" options:NSBackwardsSearch];
                if (thumbRange.location != NSNotFound &&
                    (dataRange.location == NSNotFound || thumbRange.location > dataRange.location)) {
                    continue;
                }
                BOOL isVideoMedia = NO;
                NSRange typeRange = [prefix rangeOfString:@"mediaType:" options:NSBackwardsSearch];
                if (typeRange.location != NSNotFound) {
                    NSString *tail = [prefix substringFromIndex:NSMaxRange(typeRange)];
                    isVideoMedia = tail.intValue == 5;
                }
                collectURLString(urlString, isVideoMedia);
            }
            return;
        }
        BOOL isVideo = NO;
        if (YSLooksLikeMediaURL(string, &isVideo)) {
            if (![seenURLs containsObject:string]) {
                [seenURLs addObject:string];
                NSURL *url = [NSURL URLWithString:string];
                if (url) {
                    if (isVideo) { if (!videoURL) videoURL = url; }
                    else if (images.count < 9) [images addObject:url];
                }
            }
        } else if (string.length >= 4 && string.length < 500 && ![string hasPrefix:@"http"] &&
                   ![string hasPrefix:@"{"] && ![string containsString:@"wxid_"] &&
                   ![string containsString:@"createTime:"] && ![string containsString:@"likeCount:"] &&
                   ![string containsString:@"idx:"]) {
            [textCandidates addObject:string];
        }
    };

    // 1) 界面层：标签文案 + 已显示大图 + 子视图本身作为模型根
    NSMutableArray<UIView *> *viewQueue = [NSMutableArray arrayWithObject:cell];
    NSUInteger viewCount = 0;
    while (viewQueue.count > 0 && viewCount < 300) {
        UIView *view = viewQueue.firstObject;
        [viewQueue removeObjectAtIndex:0];
        viewCount++;
        [roots addObject:view];
        if ([view isKindOfClass:[UILabel class]]) {
            NSString *text = ((UILabel *)view).text;
            // 文案标签通常占满大半行宽；作者名/时间/定位标签都比较窄，先按宽度过滤
            if (text.length >= 2 &&
                view.bounds.size.width >= cell.bounds.size.width * 0.45) {
                [labelCandidates addObject:text];
            }
        }
        if ([view isKindOfClass:[UIImageView class]]) {
            UIImage *image = ((UIImageView *)view).image;
            if (image && image.size.width >= 100 && image.size.height >= 100 &&
                view.bounds.size.width >= 80 && fallbackImages.count < 9) {
                [fallbackImages addObject:image];
            }
        }
        [viewQueue addObjectsFromArray:view.subviews];
    }

    // 2) 对象图：BFS 限深限量，只跟自定义类，属性走 KVC（@try 保护）
    NSMutableArray *queue = [NSMutableArray array];
    NSMutableArray<NSNumber *> *depths = [NSMutableArray array];
    for (id root in roots) { [queue addObject:root]; [depths addObject:@0]; }
    NSMutableSet *visited = [NSMutableSet set];
    NSUInteger scanned = 0;
    while (queue.count > 0 && scanned < 600) {
        id object = queue.firstObject;
        NSUInteger depth = depths.firstObject.unsignedIntegerValue;
        [queue removeObjectAtIndex:0];
        [depths removeObjectAtIndex:0];
        if (!object) continue;
        NSValue *key = [NSValue valueWithPointer:(__bridge void *)object];
        if ([visited containsObject:key]) continue;
        [visited addObject:key];
        scanned++;
        if (depth > 4) continue;

        if ([object isKindOfClass:[NSString class]]) { collectString(object); continue; }
        if ([object isKindOfClass:[NSURL class]]) { collectString([(NSURL *)object absoluteString]); continue; }
        if ([object isKindOfClass:[NSArray class]] || [object isKindOfClass:[NSSet class]]) {
            NSUInteger n = 0;
            for (id item in object) {
                if (n++ >= 30 || queue.count > 2000) break;
                [queue addObject:item]; [depths addObject:@(depth + 1)];
            }
            continue;
        }
        if ([object isKindOfClass:[NSDictionary class]]) {
            NSUInteger n = 0;
            for (id item in [(NSDictionary *)object allValues]) {
                if (n++ >= 30 || queue.count > 2000) break;
                [queue addObject:item]; [depths addObject:@(depth + 1)];
            }
            continue;
        }
        if ([object isKindOfClass:[NSData class]] || [object isKindOfClass:[NSNumber class]] ||
            [object isKindOfClass:[NSDate class]] || [object isKindOfClass:[UIImage class]] ||
            [object isKindOfClass:[NSValue class]]) {
            continue;
        }
        Class cls = [object class];
        if (YSIsSystemClass(cls)) continue;
        NSString *className = NSStringFromClass(cls);
        if (classNames.count < 10 && ![classNames containsObject:className]) {
            [classNames addObject:className];
        }
        // 只读声明属性，逐个 KVC，异常跳过；不碰裸 ivar（弱引用悬垂会闪退）
        Class walk = cls;
        while (walk && !YSIsSystemClass(walk)) {
            unsigned int count = 0;
            objc_property_t *props = class_copyPropertyList(walk, &count);
            for (unsigned int i = 0; i < count && queue.count <= 2000; i++) {
                const char *name = property_getName(props[i]);
                if (!name) continue;
                NSString *propName = [NSString stringWithUTF8String:name];
                if ([propName isEqualToString:@"superview"] || [propName isEqualToString:@"subviews"] ||
                    [propName isEqualToString:@"window"] || [propName isEqualToString:@"nextResponder"] ||
                    [propName isEqualToString:@"delegate"] || [propName isEqualToString:@"dataSource"]) {
                    continue;
                }
                const char *attrs = property_getAttributes(props[i]);
                if (!attrs || attrs[1] != '@') continue; // 只跟对象型属性
                id value = nil;
                @try { value = [object valueForKey:propName]; } @catch (__unused NSException *e) {}
                if (value) { [queue addObject:value]; [depths addObject:@(depth + 1)]; }
            }
            free(props);
            walk = class_getSuperclass(walk);
        }
    }

    // 文案优先级：模型 desc 解析 > 界面文案标签 > 其他字符串候选
    NSString *bestText = parsedText ?: @"";
    if (bestText.length == 0) {
        for (NSString *candidate in labelCandidates) {
            if ([candidate containsString:@"分钟前"] || [candidate containsString:@"小时前"] ||
                [candidate containsString:@"昨天"] || [candidate isEqualToString:@"赞"] ||
                [candidate isEqualToString:@"评论"] || [candidate containsString:@"wxid_"]) continue;
            if (candidate.length > bestText.length) bestText = candidate;
        }
    }
    if (bestText.length == 0) {
        for (NSString *candidate in textCandidates) {
            if ([candidate containsString:@"分钟前"] || [candidate containsString:@"小时前"]) continue;
            if (candidate.length > bestText.length) bestText = candidate;
        }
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
    if ([moment.text containsString:@"feedId:"]) moment.text = @""; // 模型 description 不是文案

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
