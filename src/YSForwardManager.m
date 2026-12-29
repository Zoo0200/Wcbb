#import "YSForwardManager.h"
#import "YSAdapter.h"
#import "YSPreferences.h"
#import "YSLog.h"
#import <objc/runtime.h>
#import <objc/message.h>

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

/// 找微信原生朋友圈发表页类：先适配表，再全类扫描按名字打分。
/// 命中 WCNewCommitViewController 后缓存，避免纯文案每次全类扫描造成卡顿。
static NSArray<Class> *YSComposeCandidateClasses(void) {
    static NSArray<Class> *cached = nil;
    @synchronized ([YSForwardManager class]) {
        if (cached.count > 0) return cached;
    }
    NSMutableArray<Class> *result = [NSMutableArray array];
    for (NSUInteger i = 0; i < YS_COUNT(YSAdapterComposeVCNames); i++) {
        Class cls = NSClassFromString(YSAdapterComposeVCNames[i]);
        if (cls && [cls isSubclassOfClass:[UIViewController class]] &&
            ![result containsObject:cls]) {
            [result addObject:cls];
        }
    }
    Class exact = NSClassFromString(@"WCNewCommitViewController");
    if (exact && [result containsObject:exact]) {
        @synchronized ([YSForwardManager class]) { cached = [result copy]; }
        return cached;
    }
    int total = objc_getClassList(NULL, 0);
    if (total <= 0) return result;
    Class *classes = (Class *)malloc(sizeof(Class) * total);
    total = objc_getClassList(classes, total);
    NSMutableArray<NSArray *> *scored = [NSMutableArray array];
    for (int i = 0; i < total; i++) {
        Class cls = classes[i];
        NSString *name = NSStringFromClass(cls);
        if (![name containsString:@"ViewController"]) continue;
        BOOL hit = [name containsString:@"NewCommit"] ||
                   [name containsString:@"Commit"] ||
                   [name containsString:@"SnsCompose"] ||
                   [name containsString:@"MomentCompose"] ||
                   [name containsString:@"SnsUpload"];
        if (!hit) continue;
        if ([name containsString:@"Setting"] || [name containsString:@"Comment"] ||
            [name containsString:@"Detail"] || [name containsString:@"List"]) continue;
        if (![cls isSubclassOfClass:[UIViewController class]]) continue;
        if ([result containsObject:cls]) continue;
        NSInteger score = 0;
        if ([name containsString:@"NewCommit"]) score += 100;
        if ([name hasPrefix:@"WC"]) score += 30;
        if ([name containsString:@"Sns"]) score += 20;
        if ([name containsString:@"Commit"]) score += 10;
        [scored addObject:@[@(score), cls]];
    }
    free(classes);
    [scored sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        return [b[0] compare:a[0]];
    }];
    for (NSArray *entry in scored) {
        if (result.count >= 5) break;
        [result addObject:entry[1]];
    }
    if (exact && [result containsObject:exact]) {
        @synchronized ([YSForwardManager class]) { cached = [result copy]; }
        return cached;
    }
    return result;
}

/// 类及其父类（到 UIViewController 为止）的属性名 -> 类型名
static NSDictionary<NSString *, NSString *> *YSPropertyTypes(Class cls) {
    NSMutableDictionary *types = [NSMutableDictionary dictionary];
    Class walk = cls;
    while (walk && walk != [UIViewController class] && walk != [NSObject class]) {
        unsigned int count = 0;
        objc_property_t *props = class_copyPropertyList(walk, &count);
        for (unsigned int i = 0; i < count; i++) {
            NSString *name = [NSString stringWithUTF8String:property_getName(props[i])];
            const char *attrs = property_getAttributes(props[i]);
            NSString *type = @"";
            if (attrs) {
                NSString *attrString = [NSString stringWithUTF8String:attrs];
                NSRange quote1 = [attrString rangeOfString:@"\""];
                if (quote1.location != NSNotFound) {
                    NSString *rest = [attrString substringFromIndex:quote1.location + 1];
                    NSRange quote2 = [rest rangeOfString:@"\""];
                    if (quote2.location != NSNotFound) {
                        type = [rest substringToIndex:quote2.location];
                    }
                }
            }
            if (!types[name]) types[name] = type;
        }
        free(props);
        walk = class_getSuperclass(walk);
    }
    return types;
}

static void YSFillComposeView(UIView *view, NSString *text, NSString *locationName,
                              NSUInteger depth) {
    if (!view || depth > 8) return;
    if ([view isKindOfClass:[UITextView class]]) {
        UITextView *textView = (UITextView *)view;
        if (text.length > 0 && textView.text.length == 0) {
            textView.text = text;
            UIResponder *responder = textView.nextResponder;
            while (responder) {
                if ([responder respondsToSelector:@selector(textViewDidChange:)]) {
                    [(id)responder textViewDidChange:textView];
                    break;
                }
                responder = responder.nextResponder;
            }
        }
    }
    if (locationName.length > 0 && [view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        if ([label.text isEqualToString:@"自选位置"] ||
            [label.text isEqualToString:@"所在位置"]) {
            label.text = locationName;
        }
    }
    for (UIView *subview in view.subviews) {
        YSFillComposeView(subview, text, locationName, depth + 1);
    }
}

/// 纯文案同步预填：发表页创建后、present 前先 loadViewIfNeeded，
/// 直接取其 textView 用 insertString:/setText: 填入，避免旧版 present 后
/// 等 0.4 秒才递归找输入框。present 完成时再调用一次只做校验/补填。
static BOOL YSPrefillComposeSynchronously(UIViewController *compose,
                                          NSString *text,
                                          NSString *locationName,
                                          NSString *phase,
                                          NSTimeInterval startTime) {
    if (!compose) return NO;
    NSTimeInterval begin = [NSDate timeIntervalSinceReferenceDate];
    NSString *method = @"none";
    id input = nil;
    BOOL filled = NO;
    @try {
        [compose loadViewIfNeeded];
        input = YSSafeValue(compose, @"textView");
        NSString *existing = nil;
        id existingValue = YSSafeValue(input, @"text");
        if ([existingValue isKindOfClass:[NSString class]]) {
            existing = existingValue;
        }
        if (text.length == 0) {
            method = @"empty";
            filled = YES;
        } else if ([existing isEqualToString:text]) {
            method = @"already";
            filled = YES;
        } else if (input && existing.length == 0 &&
                   [input respondsToSelector:@selector(insertString:)]) {
            ((void (*)(id, SEL, id))objc_msgSend)(
                input, @selector(insertString:), text);
            method = @"insertString";
        } else if (input && [input respondsToSelector:@selector(setText:)]) {
            ((void (*)(id, SEL, id))objc_msgSend)(
                input, @selector(setText:), text);
            method = @"setText";
        }
        id afterValue = YSSafeValue(input, @"text");
        filled = text.length == 0 ||
            ([afterValue isKindOfClass:[NSString class]] &&
             [(NSString *)afterValue isEqualToString:text]);
        if (filled && ![method isEqualToString:@"already"] &&
            [input isKindOfClass:[UITextView class]]) {
            UITextView *textView = (UITextView *)input;
            id delegate = textView.delegate;
            if ([delegate respondsToSelector:@selector(textViewDidChange:)]) {
                [(id)delegate textViewDidChange:textView];
            }
        }
        // 定位标签与文案兜底同步处理；文案已填时递归不会重复写入。
        YSFillComposeView(compose.view, filled ? nil : text, locationName, 0);
        if (!filled) {
            id retryValue = YSSafeValue(input, @"text");
            filled = [retryValue isKindOfClass:[NSString class]] &&
                [(NSString *)retryValue isEqualToString:text];
            if (filled) method = @"recursive";
        }
    } @catch (NSException *e) {
        YSLog(@"text prefill exception phase=%@ %@", phase, e.reason);
    }
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    YSLog(@"text prefill phase=%@ method=%@ ok=%d textLen=%lu input=%@ "
          @"costMs=%.1f elapsedMs=%.1f",
          phase, method, filled, (unsigned long)text.length,
          input ? NSStringFromClass([input class]) : @"(nil)",
          (now - begin) * 1000.0,
          startTime > 0 ? (now - startTime) * 1000.0 : 0);
    return filled;
}


/// 九宫格多行文案防遮挡：多图(>=4)且文案多行时，撑高文案框并把下方图片区下移，
/// 避免原生发表页按单行文案排版导致图片盖住文案。只动 frame，失败无副作用。
static void YSAdjustComposeLayout(UIView *root, NSUInteger imageCount, NSString *text) {
    if (!root || imageCount < 4 || text.length == 0) return;
    NSMutableArray<UITextView *> *textViews = [NSMutableArray array];
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    while (stack.count > 0) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([v isKindOfClass:[UITextView class]]) [textViews addObject:(UITextView *)v];
        [stack addObjectsFromArray:v.subviews];
    }
    UITextView *tv = nil;
    for (UITextView *candidate in textViews) {
        if (candidate.text.length > 0 &&
            (!tv || candidate.bounds.size.width > tv.bounds.size.width)) {
            tv = candidate;
        }
    }
    if (!tv || tv.bounds.size.width < 50) return;
    tv.scrollEnabled = YES;
    CGFloat width = tv.bounds.size.width;
    CGFloat fitted = [tv sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)].height;
    CGFloat target = MIN(MAX(fitted, tv.bounds.size.height), 220.0);
    CGFloat delta = target - tv.bounds.size.height;
    YSLog(@"compose layout adjust images=%lu textLen=%lu fitted=%.0f frameH=%.0f delta=%.0f",
          (unsigned long)imageCount, (unsigned long)text.length,
          fitted, tv.bounds.size.height, delta);
    if (delta <= 8) return;
    UIView *parent = tv.superview;
    if (!parent) return;
    CGFloat originalMaxY = CGRectGetMaxY(tv.frame);
    CGRect frame = tv.frame;
    frame.size.height = target;
    tv.frame = frame;
    for (UIView *sibling in parent.subviews) {
        if (sibling == tv || sibling.hidden) continue;
        if (CGRectGetMinY(sibling.frame) >= originalMaxY - 2) {
            CGRect f = sibling.frame;
            f.origin.y += delta;
            sibling.frame = f;
        }
    }
    UIView *ancestor = parent;
    while (ancestor) {
        if ([ancestor isKindOfClass:[UIScrollView class]]) {
            UIScrollView *scroll = (UIScrollView *)ancestor;
            CGSize size = scroll.contentSize;
            size.height += delta;
            scroll.contentSize = size;
            [scroll setContentOffset:CGPointMake(0, -scroll.adjustedContentInset.top)
                            animated:NO];
            break;
        }
        ancestor = ancestor.superview;
    }
}

@interface YSForwardComposeViewController : UIViewController <NSURLSessionDownloadDelegate>
@property (nonatomic, strong) YSMoment *moment;
@property (nonatomic, assign) BOOL directMode; // 点转发直接缓存进发表页，不出确认页
@property (nonatomic, weak) UIViewController *presenterOverride;
@property (nonatomic, assign) NSTimeInterval forwardStartTime;
- (BOOL)openNativeComposeWithFiles:(NSArray<NSString *> *)files;
@end

static YSForwardComposeViewController *YSActiveTextForward = nil;

@implementation YSForwardComposeViewController {
    UITextView *_textView;
    UILabel *_mediaLabel;
    UILabel *_progressLabel;
    UISwitch *_locationSwitch;
    UIActivityIndicatorView *_spinner;
    UIProgressView *_progressBar;
    NSURLSession *_session;
    NSArray<NSURL *> *_downloadURLs;
    NSMutableArray<NSString *> *_downloadedFiles;
    NSUInteger _downloadIndex;
    NSUInteger _variantIndex;
    BOOL _isVideoDownload;
    BOOL _didAutoPublish;
    BOOL _finished;
    NSMutableDictionary<NSNumber *, NSString *> *_concurrentSlots;
    NSUInteger _concurrentDone;
    NSUInteger _concurrentTotal;
    NSUInteger _nativePollCount;
    unsigned long long _nativeLastSize;
    NSUInteger _nativeStableCount;
    // 进度平滑：目标值由下载/缓存回调推进，显示值由定时器逼近+缓慢爬升，
    // 避免缓存命中瞬间跳满、并发下载完成前长时间停在 0%。
    double _progressTarget;
    double _progressShown;
    NSTimer *_progressTimer;
    BOOL _progressDeferredFinish;
    NSArray<NSString *> *_pendingFinishFiles;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"转发朋友圈";
    if (self.directMode) {
        self.view.backgroundColor = [UIColor clearColor];
        UIView *hud = [[UIView alloc] init];
        hud.backgroundColor = [UIColor whiteColor];
        hud.layer.cornerRadius = 22;
        hud.layer.shadowColor = [UIColor blackColor].CGColor;
        hud.layer.shadowOpacity = 0.15;
        hud.layer.shadowRadius = 12;
        hud.layer.shadowOffset = CGSizeMake(0, 4);
        hud.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:hud];
        UIImageView *bell = [[UIImageView alloc] initWithImage:
            [UIImage systemImageNamed:@"bell.fill"]];
        bell.tintColor = [UIColor blackColor];
        bell.translatesAutoresizingMaskIntoConstraints = NO;
        [hud addSubview:bell];
        _progressBar = [[UIProgressView alloc]
            initWithProgressViewStyle:UIProgressViewStyleDefault];
        _progressBar.progressTintColor = [UIColor systemGreenColor];
        _progressBar.trackTintColor = [UIColor colorWithWhite:0.9 alpha:1];
        _progressBar.translatesAutoresizingMaskIntoConstraints = NO;
        [hud addSubview:_progressBar];
        _progressLabel = [[UILabel alloc] init];
        _progressLabel.font = [UIFont systemFontOfSize:15];
        _progressLabel.textColor = [UIColor blackColor];
        _progressLabel.text = @"0%";
        _progressLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [hud addSubview:_progressLabel];
        [NSLayoutConstraint activateConstraints:@[
            [hud.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8],
            [hud.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
            [hud.widthAnchor constraintEqualToConstant:280],
            [hud.heightAnchor constraintEqualToConstant:44],
            [bell.leadingAnchor constraintEqualToAnchor:hud.leadingAnchor constant:16],
            [bell.centerYAnchor constraintEqualToAnchor:hud.centerYAnchor],
            [_progressBar.leadingAnchor constraintEqualToAnchor:bell.trailingAnchor constant:12],
            [_progressBar.centerYAnchor constraintEqualToAnchor:hud.centerYAnchor],
            [_progressLabel.leadingAnchor constraintEqualToAnchor:_progressBar.trailingAnchor constant:12],
            [_progressLabel.trailingAnchor constraintEqualToAnchor:hud.trailingAnchor constant:-16],
            [_progressLabel.centerYAnchor constraintEqualToAnchor:hud.centerYAnchor],
            [_progressLabel.widthAnchor constraintEqualToConstant:48],
        ]];
        return;
    }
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
        _mediaLabel.text = @"包含 1 个视频，发表时会下载后直接打开朋友圈发表页（不存相册）";
    } else {
        _mediaLabel.text = [NSString stringWithFormat:@"包含 %lu 张图片，发表时会下载后直接打开朋友圈发表页（不存相册）",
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

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.directMode && !_didAutoPublish) {
        _didAutoPublish = YES;
        [self publish];
    }
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSString *)finalText {
    if (_textView) return _textView.text ?: @"";
    return self.moment.text ?: @"";
}

- (BOOL)locationOn {
    if (_locationSwitch) return _locationSwitch.on;
    return YSPreferences.includeLocation && self.moment.locationName.length > 0;
}

/// 下载完成后直接进微信原生「分享到朋友圈」页，文案/媒体/定位都填好

- (BOOL)openNativeComposeWithFiles:(NSArray<NSString *> *)files {
    NSString *text = [self finalText];
    NSString *locationName = ([self locationOn] &&
                              self.moment.locationName.length > 0)
        ? self.moment.locationName : nil;
    NSMutableArray<UIImage *> *images = [NSMutableArray array];
    NSString *videoPath = nil;
    for (NSString *path in files) {
        NSString *ext = path.pathExtension.lowercaseString;
        if ([@[@"mp4", @"mov", @"m4v"] containsObject:ext]) {
            videoPath = path;
        } else {
            UIImage *image = [UIImage imageWithContentsOfFile:path];
            if (image) [images addObject:image];
        }
    }
    YSLog(@"openCompose files=%lu images=%lu video=%@ textLen=%lu location=%@",
          (unsigned long)files.count, (unsigned long)images.count,
          videoPath ? @"yes" : @"no", (unsigned long)text.length,
          locationName ?: @"(none)");
    BOOL isPureText = files.count == 0 && !videoPath && images.count == 0;
    NSTimeInterval forwardStart = self.forwardStartTime > 0
        ? self.forwardStartTime : [NSDate timeIntervalSinceReferenceDate];
    for (Class cls in YSComposeCandidateClasses()) {
        UIViewController *compose = nil;
        // 注意：initWithImages:contacts: 期望的是微信图片模型而非 UIImage，
        // 传 UIImage 会崩 m_processState，改走本地路径方法
        if (videoPath && self.moment.mediaItem) {
            SEL fmtSel = NSSelectorFromString(@"getFormatVideoPath");
            if ([self.moment.mediaItem respondsToSelector:fmtSel]) {
                @try {
                    NSString *fmt = ((id (*)(id, SEL))objc_msgSend)(
                        self.moment.mediaItem, fmtSel);
                    YSLog(@"getFormatVideoPath=%@", fmt);
                    if (fmt.length > 0 &&
                        [NSFileManager.defaultManager fileExistsAtPath:fmt]) {
                        videoPath = fmt;
                    }
                } @catch (__unused NSException *e) {}
            }
        }
        if (videoPath) {
            NSString *docs = NSSearchPathForDirectoriesInDomains(
                NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
            // 清理一天前的旧视频副本，防 Documents 无限堆积
            NSFileManager *fm = NSFileManager.defaultManager;
            for (NSString *name in [fm contentsOfDirectoryAtPath:docs
                                                           error:nil]) {
                if (![name hasPrefix:@"ys_video_"]) continue;
                NSString *oldPath = [docs stringByAppendingPathComponent:name];
                NSDate *modified = [fm attributesOfItemAtPath:oldPath
                                                        error:nil]
                    [NSFileModificationDate];
                if (modified &&
                    [modified timeIntervalSinceNow] < -24 * 3600) {
                    [fm removeItemAtPath:oldPath error:nil];
                }
            }
            NSString *stable = [docs stringByAppendingPathComponent:
                [NSString stringWithFormat:@"ys_video_%@.mp4",
                    NSUUID.UUID.UUIDString]];
            if ([NSFileManager.defaultManager copyItemAtPath:videoPath
                                                      toPath:stable
                                                       error:nil]) {
                videoPath = stable;
            }
            Class draftClass = NSClassFromString(@"SightDraft");
            SEL initSightSel = NSSelectorFromString(@"initWithSightDraft:");
            if (draftClass && [cls instancesRespondToSelector:initSightSel]) {
                @try {
                    id draft = nil;
                    @try {
                        Class itemCls = NSClassFromString(@"SightDraftItem");
                        SEL subSel = NSSelectorFromString(
                            @"draftItemWithThumbImg:andPath:inSubScene:");
                        if ([itemCls respondsToSelector:subSel]) {
                            id item = ((id (*)(id, SEL, id, id, unsigned int))objc_msgSend)(
                                itemCls, subSel,
                                self.moment.fallbackImages.firstObject,
                                videoPath, 0);
                            if (item) {
                                draft = [[draftClass alloc] init];
                                SEL addSel = NSSelectorFromString(@"addItem:");
                                if ([draft respondsToSelector:addSel]) {
                                    ((void (*)(id, SEL, id))objc_msgSend)(
                                        draft, addSel, item);
                                } else {
                                    [draft setValue:[NSMutableArray arrayWithObject:item]
                                             forKey:@"itemAry"];
                                }
                                YSLog(@"draft inSubScene addItem ok");
                            }
                        }
                    } @catch (NSException *e) {
                        YSLog(@"inSubScene exception %@", e.reason);
                        draft = nil;
                    }
                    SEL urlFactory = NSSelectorFromString(@"draftWithVideoURL:");
                    SEL pathFactory = NSSelectorFromString(@"draftWithVideoPath:");
                    if ([draftClass respondsToSelector:urlFactory]) {
                        draft = ((id (*)(id, SEL, id))objc_msgSend)(
                            draftClass, urlFactory,
                            [NSURL fileURLWithPath:videoPath]);
                        YSLog(@"draftWithVideoURL draft=%@", draft);
                    }
                    if (!draft && [draftClass respondsToSelector:pathFactory]) {
                        draft = ((id (*)(id, SEL, id))objc_msgSend)(
                            draftClass, pathFactory, videoPath);
                        YSLog(@"draftWithVideoPath draft=%@", draft);
                    }
                    BOOL factoryDraft = draft != nil;
                    @try {
                        YSLog(@"draft itemAry=%@ draftItemVideoPath=%@",
                              [draft valueForKey:@"itemAry"],
                              [draft valueForKey:@"draftItemVideoPath"]);
                    } @catch (__unused NSException *e) {}
                    if (!draft) draft = [[draftClass alloc] init];
                    NSString *draftPath = videoPath ?: self.moment.sightPath;
                    if (draftPath) {
                        NSString *docs = NSSearchPathForDirectoriesInDomains(
                            NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
                        NSString *stable = [docs stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"ys_video_%@.mp4",
                                NSUUID.UUID.UUIDString]];
                        if ([NSFileManager.defaultManager copyItemAtPath:draftPath
                                                                  toPath:stable
                                                                   error:nil]) {
                            draftPath = stable;
                            videoPath = stable;
                        }
                    }
                    YSLog(@"draftPath=%@", draftPath);
                    [draft setValue:draftPath.lastPathComponent forKey:@"draftItemVideoPath"];
                    @try {
                        id firstItem = [[draft valueForKey:@"itemAry"] firstObject];
                        for (NSString *key in @[@"videoPath", @"moviePath",
                                                @"videoDraftPath"]) {
                            @try {
                                [firstItem setValue:draftPath.lastPathComponent
                                             forKey:key];
                            } @catch (__unused NSException *e) {}
                        }
                        if (self.moment.fallbackImages.firstObject) {
                            @try {
                                [firstItem setValue:self.moment.fallbackImages.firstObject
                                             forKey:@"thumbImg"];
                            } @catch (__unused NSException *e) {}
                        }
                        @try {
                            NSString *resolved = [firstItem valueForKey:@"videoPath"];
                            if (resolved.length > 0 &&
                                ![NSFileManager.defaultManager
                                    fileExistsAtPath:resolved]) {
                                [NSFileManager.defaultManager
                                    createDirectoryAtPath:resolved.stringByDeletingLastPathComponent
                                    withIntermediateDirectories:YES
                                    attributes:nil error:nil];
                                [NSFileManager.defaultManager copyItemAtPath:draftPath
                                                                      toPath:resolved
                                                                       error:nil];
                            }
                        } @catch (__unused NSException *e) {}
                        YSLog(@"draft item paths set %@ videoPath=%@ thumb=%@",
                              firstItem,
                              [firstItem valueForKey:@"videoPath"],
                              [firstItem valueForKey:@"thumbImg"]);
                    } @catch (__unused NSException *e) {}
                    if (!factoryDraft) {
                    @try { [draft setValue:[NSDate date] forKey:@"date"]; }
                    @catch (__unused NSException *e) {}
                    @try {
                        Class itemClass = NSClassFromString(@"SightDraftItem");
                        id item = nil;
                        SEL makeSel = NSSelectorFromString(
                            @"draftItemWithThumbImg:andPath:inMode:");
                        if ([itemClass respondsToSelector:makeSel]) {
                            item = ((id (*)(id, SEL, id, id, NSInteger))objc_msgSend)(
                                itemClass, makeSel,
                                self.moment.fallbackImages.firstObject,
                                draftPath, 1);
                        }
                        if (!item) {
                            item = [[itemClass alloc] init];
                            [item setValue:draftPath forKey:@"videoPath"];
                        }
                        YSLog(@"draftItem=%@", item);
                        @try {
                            UIImage *thumb = self.moment.fallbackImages.firstObject;
                            if (thumb) {
                                NSString *thumbPath = [NSTemporaryDirectory()
                                    stringByAppendingPathComponent:
                                        [NSString stringWithFormat:@"%@.jpg",
                                            NSUUID.UUID.UUIDString]];
                                [UIImageJPEGRepresentation(thumb, 0.9)
                                    writeToFile:thumbPath atomically:YES];
                                [item setValue:thumbPath forKey:@"thumbPath"];
                            }
                            [draft setValue:NSUUID.UUID.UUIDString forKey:@"draftID"];
                            [item setValue:draftPath forKey:@"videoDraftPath"];
                            [item setValue:@(15) forKey:@"duration"];
                        } @catch (__unused NSException *e) {}
                        [draft setValue:[NSMutableArray arrayWithObject:item]
                                 forKey:@"itemAry"];
                    } @catch (NSException *e) {
                        YSLog(@"sightDraftItem exception %@", e.reason);
                    }
                    @try { [draft setValue:videoPath forKey:@"mj_originVideoFilePath"]; }
                    @catch (__unused NSException *e) {}
                    }
                    // MMImage 路线已停用（变图片）
                    if (NO) @try {
                        Class mmImageCls = NSClassFromString(@"MMImage");
                        UIImage *thumb = self.moment.fallbackImages.firstObject;
                        if (mmImageCls && thumb) {
                            id mmImage = ((id (*)(id, SEL, id))objc_msgSend)(
                                [mmImageCls alloc],
                                NSSelectorFromString(@"initWithImage:"), thumb);
                            for (NSString *selName in @[@"setVideoPath:",
                                                        @"setLivePhotoVideoPath:"]) {
                                SEL setSel = NSSelectorFromString(selName);
                                if ([mmImage respondsToSelector:setSel]) {
                                    ((void (*)(id, SEL, id))objc_msgSend)(
                                        mmImage, setSel, videoPath);
                                    YSLog(@"MMImage %@", selName);
                                }
                            }
                            SEL imgSel = NSSelectorFromString(
                                @"initWithImages:contacts:");
                            if ([cls instancesRespondToSelector:imgSel]) {
                                compose = ((id (*)(id, SEL, id, id))objc_msgSend)(
                                    [cls alloc], imgSel, @[mmImage], nil);
                                YSLog(@"compose MMImage video ok=%d",
                                      compose != nil);
                                if (compose && draft) {
                                    @try {
                                        [compose setValue:draft
                                                   forKey:@"sightDraft"];
                                    } @catch (__unused NSException *e) {}
                                }
                            }
                        }
                    } @catch (NSException *e) {
                        YSLog(@"MMImage video exception %@", e.reason);
                        compose = nil;
                    }
                    SEL videoSel = NSSelectorFromString(@"initWithVideoPath:");
                    if (!compose && [cls instancesRespondToSelector:videoSel]) {
                        compose = ((id (*)(id, SEL, id))objc_msgSend)(
                            [cls alloc], videoSel, videoPath);
                        YSLog(@"compose initWithVideoPath ok=%d", compose != nil);
                    }
                    if (!compose) {
                        compose = ((id (*)(id, SEL, id))objc_msgSend)(
                            [cls alloc], initSightSel, draft);
                    }
                    @try {
                        Class taskCls = NSClassFromString(
                            @"WCSightVideoCompositeTask");
                        id task = [[taskCls alloc] init];
                        SEL setupSel = NSSelectorFromString(@"setupSightDraft:");
                        if ([task respondsToSelector:setupSel]) {
                            ((void (*)(id, SEL, id))objc_msgSend)(task, setupSel, draft);
                            YSLog(@"composite setupSightDraft called");
                        }
                        [task setValue:videoPath forKey:@"sightDraftVideoPath"];
                        [task setValue:draft forKey:@"completedSightDraft"];
                        @try { [task setValue:@YES forKey:@"isTaskCompleted"]; }
                        @catch (__unused NSException *e) {}
                        [draft setValue:task forKey:@"cachedSightCompositeTask"];
                    } @catch (NSException *e) {
                        YSLog(@"composite exception %@", e.reason);
                    }
                    for (NSString *selName in @[@"persistDraft", @"saveDraft"]) {
                        SEL sel = NSSelectorFromString(selName);
                        if ([draft respondsToSelector:sel]) {
                            @try {
                                ((void (*)(id, SEL))objc_msgSend)(draft, sel);
                                YSLog(@"draft %@", selName);
                            } @catch (__unused NSException *e) {}
                        }
                    }
                    YSLog(@"compose initWithSightDraft ok=%d", compose != nil);
                    if (compose) {
                        SEL sel = NSSelectorFromString(
                            @"ImageSelectorController:didSelectSightDraft:");
                        if ([compose respondsToSelector:sel]) {
                            @try {
                                ((void (*)(id, SEL, id, id))objc_msgSend)(
                                    compose, sel, nil, draft);
                                YSLog(@"didSelectSightDraft called");
                            } @catch (NSException *e) {
                                YSLog(@"didSelectSightDraft exception %@", e.reason);
                            }
                        }
                    }
                    @try {
                        SEL validSel = NSSelectorFromString(@"isSightResourceValid");
                        if ([draft respondsToSelector:validSel]) {
                            BOOL valid = ((BOOL (*)(id, SEL))objc_msgSend)(draft, validSel);
                            YSLog(@"sightResourceValid=%d", valid);
                        }
                        SEL submitSel = NSSelectorFromString(
                            @"submitTimelineVideoDraft:controller:item:");
                        YSLog(@"submit responds compose=%d facadeClass=%d",
                              [compose respondsToSelector:submitSel],
                              [NSClassFromString(@"WCFacade")
                                  instancesRespondToSelector:submitSel]);
                        SEL processSel = NSSelectorFromString(@"processSightDraft:");
                        if ([compose respondsToSelector:processSel]) {
                            ((void (*)(id, SEL, id))objc_msgSend)(compose, processSel, draft);
                            YSLog(@"processSightDraft called");
                        }
                    } @catch (NSException *e) {
                        YSLog(@"sight process exception %@", e.reason);
                    }
                } @catch (NSException *e) {
                    YSLog(@"initWithSightDraft exception %@", e.reason);
                    compose = nil;
                }
            }
        }
        if (!compose && !videoPath && images.count == 0) {
            SEL textSel = NSSelectorFromString(@"initWithTextType");
            if ([cls instancesRespondToSelector:textSel]) {
                @try {
                    compose = ((id (*)(id, SEL))objc_msgSend)([cls alloc], textSel);
                    YSLog(@"compose initWithTextType ok=%d", compose != nil);
                } @catch (__unused NSException *e) {}
            }
        }
        if (!compose) {
            @try { compose = [[cls alloc] init]; } @catch (__unused NSException *e) {}
        }
        if (!compose) continue;
        NSDictionary<NSString *, NSString *> *types = YSPropertyTypes(cls);
        for (NSString *prop in types) {
            NSString *type = types[prop];
            NSString *lower = prop.lowercaseString;
            @try {
                if ([type isEqualToString:@"NSString"]) {
                    if ([lower isEqualToString:@"text"] ||
                        [lower containsString:@"contentdesc"] ||
                        [lower isEqualToString:@"desc"] ||
                        [lower isEqualToString:@"content"]) {
                        [compose setValue:text forKey:prop];
                    } else if (locationName &&
                               ([lower containsString:@"locationname"] ||
                                [lower containsString:@"poiname"])) {
                        [compose setValue:locationName forKey:prop];
                    } else if (videoPath &&
                               ([lower containsString:@"videopath"] ||
                                [lower containsString:@"filepath"])) {
                        [compose setValue:videoPath forKey:prop];
                    }
                } else if ([type containsString:@"Array"] &&
                           ([lower containsString:@"image"] ||
                            [lower containsString:@"photo"] ||
                            [lower containsString:@"media"] ||
                            [lower containsString:@"asset"])) {
                    if (videoPath) {
                        [compose setValue:@[videoPath] forKey:prop];
                    }
                } else if (locationName &&
                           ([lower containsString:@"location"] ||
                            [lower containsString:@"poi"]) &&
                           ([type containsString:@"Location"] ||
                            [type containsString:@"POI"] ||
                            [type containsString:@"Poi"])) {
                    Class locClass = NSClassFromString(type);
                    if (locClass) {
                        id loc = [[locClass alloc] init];
                        NSDictionary *locTypes = YSPropertyTypes(locClass);
                        for (NSString *locProp in locTypes) {
                            NSString *locLower = locProp.lowercaseString;
                            if ([locTypes[locProp] isEqualToString:@"NSString"] &&
                                ([locLower containsString:@"name"] ||
                                 [locLower containsString:@"title"] ||
                                 [locLower containsString:@"address"])) {
                                @try { [loc setValue:locationName forKey:locProp]; }
                                @catch (__unused NSException *e) {}
                            }
                        }
                        [compose setValue:loc forKey:prop];
                    }
                }
            } @catch (__unused NSException *e) {}
        }
        if (files.count == 0) {
            @try { [compose setValue:@YES forKey:@"bHideAddView"]; }
            @catch (__unused NSException *e) {}
        }
        // postingDataItem(WCDataItem) 多半装媒体，poiInfo(WCLocationInfo) 装定位
        @try {
            id dataItem = self.moment.dataItem
                ?: [compose valueForKey:@"postingDataItem"];
            if (!dataItem) {
                Class itemClass = NSClassFromString(@"WCDataItem");
                if (itemClass) {
                    dataItem = [[itemClass alloc] init];
                    if (!videoPath) {
                        [compose setValue:dataItem forKey:@"postingDataItem"];
                    }
                }
            }
            if (dataItem) {
                NSDictionary *itemTypes = YSPropertyTypes([dataItem class]);
                for (NSString *prop in itemTypes) {
                    NSString *lower = prop.lowercaseString;
                    NSString *type = itemTypes[prop];
                    @try {
                        if ([type containsString:@"Array"] &&
                            ([lower containsString:@"media"] ||
                             [lower containsString:@"image"] ||
                             [lower containsString:@"photo"] ||
                             [lower containsString:@"asset"])) {
                            if (videoPath) {
                                [dataItem setValue:@[videoPath] forKey:prop];
                                YSLog(@"dataItem set %@ video", prop);
                            }
                        } else if ([type isEqualToString:@"NSString"] &&
                                   ([lower isEqualToString:@"contentdesc"] ||
                                    [lower isEqualToString:@"desc"] ||
                                    [lower isEqualToString:@"content"] ||
                                    [lower isEqualToString:@"text"]) &&
                                   text.length > 0) {
                            [dataItem setValue:text forKey:prop];
                        }
                    } @catch (__unused NSException *e) {}
                }
            }
        } @catch (__unused NSException *e) {}
        if (locationName) {
            @try {
                Class poiClass = NSClassFromString(@"WCLocationInfo");
                if (poiClass) {
                    id poi = [[poiClass alloc] init];
                    NSDictionary *poiTypes = YSPropertyTypes(poiClass);
                    for (NSString *prop in poiTypes) {
                        NSString *lower = prop.lowercaseString;
                        if ([poiTypes[prop] isEqualToString:@"NSString"] &&
                            ([lower containsString:@"name"] ||
                             [lower containsString:@"title"] ||
                             [lower containsString:@"address"])) {
                            @try { [poi setValue:locationName forKey:prop]; }
                            @catch (__unused NSException *e) {}
                        }
                    }
                    [compose setValue:(self.moment.locationInfo ?: poi)
                               forKey:@"poiInfo"];
                    [compose setValue:@YES forKey:@"bShowLocation"];
                    YSLog(@"poiInfo set %@", locationName);
                }
            } @catch (__unused NSException *e) {}
        }
        // 图文/视频/纯文案统一：present 前同步预填文案+定位+图片，
        // 不再等 present 后 0.4/1.0 秒；完成回调立即校验补填一次。
        NSMutableArray<NSString *> *imagePaths = [NSMutableArray array];
        for (NSString *path in files) {
            NSString *ext = path.pathExtension.lowercaseString;
            if (![@[@"mp4", @"mov", @"m4v"] containsObject:ext]) {
                [imagePaths addObject:path];
            }
        }
        __block BOOL imagesFilled = imagePaths.count == 0;
        void (^fillImages)(NSString *) = ^(NSString *phase) {
            if (imagePaths.count == 0) return;
            BOOL hasOverwrite = [compose respondsToSelector:
                NSSelectorFromString(@"overwriteImagesWithLocalPaths:")];
            if (imagesFilled && !hasOverwrite) return; // fill 型防重复追加
            for (NSString *selName in @[@"overwriteImagesWithLocalPaths:",
                                        @"fillImagesInNonPhotoPageWithLocalPaths:"]) {
                SEL sel = NSSelectorFromString(selName);
                if ([compose respondsToSelector:sel]) {
                    @try {
                        NSTimeInterval b = [NSDate timeIntervalSinceReferenceDate];
                        ((void (*)(id, SEL, id))objc_msgSend)(
                            compose, sel, imagePaths);
                        imagesFilled = YES;
                        YSLog(@"compose images phase=%@ %@ count=%lu costMs=%.1f "
                              @"elapsedMs=%.1f", phase, selName,
                              (unsigned long)imagePaths.count,
                              ([NSDate timeIntervalSinceReferenceDate] - b) * 1000.0,
                              ([NSDate timeIntervalSinceReferenceDate] - forwardStart) * 1000.0);
                        break;
                    } @catch (NSException *e) {
                        YSLog(@"compose %@ phase=%@ exception %@",
                              selName, phase, e.reason);
                    }
                }
            }
        };
        @try { [compose loadViewIfNeeded]; } @catch (__unused NSException *e) {}
        YSPrefillComposeSynchronously(compose, text, locationName,
                                      @"pre-present", forwardStart);
        fillImages(@"pre-present");
        YSAdjustComposeLayout(compose.view, imagePaths.count, text);
        UINavigationController *nav =
            [[UINavigationController alloc] initWithRootViewController:compose];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        UIViewController *presenter = self.presenterOverride ?:
            self.presentingViewController ?: self;
        void (^presentBlock)(void) = ^{
            [presenter presentViewController:nav animated:YES completion:^{
                YSPrefillComposeSynchronously(compose, text, locationName,
                                              @"present-completion",
                                              forwardStart);
                fillImages(@"present-completion");
                YSAdjustComposeLayout(compose.view, imagePaths.count, text);
                if (isPureText) YSActiveTextForward = nil;
            }];
        };
        if (!self.presenterOverride && presenter != self &&
            self.presentingViewController) {
            [self dismissViewControllerAnimated:NO completion:presentBlock];
        } else {
            presentBlock();
        }
        YSLog(@"opened native compose %@", NSStringFromClass(cls));
        return YES;
    }
    return NO;
}


#pragma mark - 并发多图 / 原生视频通道

/// 原生缓存图片路径（pathForData），存在且非空才算命中
- (NSArray<NSString *> *)nativeCachedImagePaths {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSString *path in self.moment.nativeImagePaths ?: @[]) {
        NSDictionary *attrs = [[NSFileManager defaultManager]
            attributesOfItemAtPath:path error:nil];
        if ([attrs[NSFileSize] unsignedLongLongValue] > 0) [paths addObject:path];
    }
    return paths;
}

/// 多图并发下载：限并发 4，按原序回填槽位，进度按完成数；单图内依次试后缀变体
- (void)downloadImagesConcurrently:(NSArray<NSURL *> *)urls {
    _concurrentSlots = [NSMutableDictionary dictionary];
    _concurrentDone = 0;
    _concurrentTotal = urls.count;
    [self updateProgress:0];
    YSLog(@"concurrent image download start count=%lu", (unsigned long)urls.count);
    NSOperationQueue *queue = [[NSOperationQueue alloc] init];
    queue.maxConcurrentOperationCount = 4;
    NSURLSession *session = [NSURLSession
        sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration]];
    __weak typeof(self) weakSelf = self;
    for (NSUInteger idx = 0; idx < urls.count; idx++) {
        NSURL *base = urls[idx];
        [queue addOperationWithBlock:^{
            NSString *saved = nil;
            NSMutableArray<NSString *> *candidates =
                [NSMutableArray arrayWithObject:base.absoluteString];
            NSRange slash = [base.absoluteString
                rangeOfString:@"/" options:NSBackwardsSearch];
            if (slash.location != NSNotFound) {
                NSString *trimmed = [base.absoluteString
                    substringToIndex:slash.location];
                for (NSString *suffix in @[@"/0", @"/2000", @"/132"]) {
                    [candidates addObject:[trimmed stringByAppendingString:suffix]];
                }
            }
            for (NSString *candidate in candidates) {
                NSURL *url = [NSURL URLWithString:candidate];
                if (!url) continue;
                NSMutableURLRequest *request =
                    [NSMutableURLRequest requestWithURL:url];
                [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 MicroMessenger/8.0.81"
                    forHTTPHeaderField:@"User-Agent"];
                dispatch_semaphore_t sema = dispatch_semaphore_create(0);
                __block NSData *resultData = nil;
                __block BOOL abandoned = NO;
                NSObject *resultLock = [[NSObject alloc] init];
                NSURLSessionDataTask *task = [session
                    dataTaskWithRequest:request
                      completionHandler:^(NSData *data, NSURLResponse *response,
                                          NSError *error) {
                          @synchronized (resultLock) {
                              if (!abandoned && !error && data.length > 0)
                                  resultData = data;
                          }
                          dispatch_semaphore_signal(sema);
                      }];
                [task resume];
                long waitResult = dispatch_semaphore_wait(sema, dispatch_time(
                    DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_SEC)));
                if (waitResult != 0) {
                    // 超时后取消任务，迟到回调不再写 resultData（防竞态）
                    @synchronized (resultLock) { abandoned = YES; }
                    [task cancel];
                }
                if (resultData.length > 0) {
                    NSString *ext = base.pathExtension.lowercaseString;
                    if (![@[@"jpg", @"jpeg", @"png", @"gif", @"webp"]
                            containsObject:ext]) ext = @"jpg";
                    NSString *path = [NSTemporaryDirectory()
                        stringByAppendingPathComponent:[NSString stringWithFormat:
                            @"%@.%@", NSUUID.UUID.UUIDString, ext]];
                    if ([resultData writeToFile:path atomically:YES]) saved = path;
                    YSLog(@"concurrent image %lu bytes=%lu",
                          (unsigned long)idx, (unsigned long)resultData.length);
                    break;
                }
            }
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (strongSelf->_finished) return;
                if (saved) strongSelf->_concurrentSlots[@(idx)] = saved;
                strongSelf->_concurrentDone++;
                [strongSelf updateProgress:strongSelf->_concurrentTotal > 0
                    ? (double)strongSelf->_concurrentDone /
                          (double)strongSelf->_concurrentTotal : 1.0];
                if (strongSelf->_concurrentDone >= strongSelf->_concurrentTotal) {
                    NSMutableArray<NSString *> *files = [NSMutableArray array];
                    for (NSUInteger i = 0; i < strongSelf->_concurrentTotal; i++) {
                        NSString *path = strongSelf->_concurrentSlots[@(i)];
                        if (path) [files addObject:path];
                    }
                    YSLog(@"concurrent image download done ok=%lu/%lu",
                          (unsigned long)files.count,
                          (unsigned long)strongSelf->_concurrentTotal);
                    [session finishTasksAndInvalidate];
                    [strongSelf finishWithFiles:files];
                }
            });
        }];
    }
}

/// 视频本地路径候选：getFormatVideoPath / pathForSightData / sightPath
- (NSString *)localVideoPathIfReady {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    id mediaItem = self.moment.mediaItem;
    for (NSString *selName in @[@"getFormatVideoPath", @"pathForSightData"]) {
        SEL sel = NSSelectorFromString(selName);
        if (mediaItem && [mediaItem respondsToSelector:sel]) {
            @try {
                id value = ((id (*)(id, SEL))objc_msgSend)(mediaItem, sel);
                if ([value isKindOfClass:[NSString class]] &&
                    [(NSString *)value length] > 0) {
                    [candidates addObject:value];
                }
            } @catch (__unused NSException *e) {}
        }
    }
    if (self.moment.sightPath.length > 0) [candidates addObject:self.moment.sightPath];
    for (NSString *path in candidates) {
        NSDictionary *attrs = [[NSFileManager defaultManager]
            attributesOfItemAtPath:path error:nil];
        if ([attrs[NSFileSize] unsignedLongLongValue] > 0) return path;
    }
    return nil;
}

- (id)nativeServiceForClassName:(NSString *)className {
    Class cls = NSClassFromString(className);
    if (!cls) return nil;
    @try {
        Class ctxCls = NSClassFromString(@"MMContext");
        for (NSString *entry in @[@"currentContext", @"activeUserContext"]) {
            SEL entrySel = NSSelectorFromString(entry);
            if ([ctxCls respondsToSelector:entrySel]) {
                id ctx = ((id (*)(id, SEL))objc_msgSend)(ctxCls, entrySel);
                SEL svcSel = NSSelectorFromString(@"getService:");
                if (ctx && [ctx respondsToSelector:svcSel]) {
                    id svc = ((id (*)(id, SEL, id))objc_msgSend)(ctx, svcSel, cls);
                    if (svc) return svc;
                }
            }
        }
        for (NSString *selName in @[@"sharedInstance", @"sharedMgr",
                                    @"defaultManager", @"instance"]) {
            SEL sel = NSSelectorFromString(selName);
            if ([cls respondsToSelector:sel]) {
                id svc = ((id (*)(id, SEL))objc_msgSend)(cls, sel);
                if (svc) return svc;
            }
        }
    } @catch (__unused NSException *e) {}
    return nil;
}

/// 未缓存视频直连原生高速通道：触发原生下载后轮询本地路径，失败回退 URL 下载
- (BOOL)tryNativeVideoChannelWithFallbackURLs:(NSArray<NSURL *> *)urls {
    NSString *ready = [self localVideoPathIfReady];
    if (ready) {
        YSLog(@"native video cached path=%@", ready);
        [self updateProgress:1.0];
        [self finishWithFiles:@[ready]];
        return YES;
    }
    BOOL triggered = NO;
    id mediaItem = self.moment.mediaItem;
    for (NSString *selName in @[@"startDownload", @"downloadSight",
                                @"startDownloadSight", @"downloadMedia",
                                @"startDownloadMedia", @"download"]) {
        SEL sel = NSSelectorFromString(selName);
        if (mediaItem && [mediaItem respondsToSelector:sel]) {
            @try {
                ((void (*)(id, SEL))objc_msgSend)(mediaItem, sel);
                YSLog(@"native video trigger mediaItem %@", selName);
                triggered = YES;
                break;
            } @catch (NSException *e) {
                YSLog(@"native video trigger %@ exception %@", selName, e.reason);
            }
        }
    }
    if (!triggered && mediaItem) {
        for (NSString *clsName in @[@"WCDownloadMgr", @"WCMediaDownloadMgr",
                                    @"MMDownloadMgr", @"SightDownloadMgr",
                                    @"WCVideoDownloadMgr"]) {
            id mgr = [self nativeServiceForClassName:clsName];
            if (!mgr) continue;
            for (NSString *selName in @[@"downloadMediaItem:",
                                        @"startDownloadMediaItem:",
                                        @"downloadSightWithMediaItem:",
                                        @"addDownloadTaskWithMediaItem:",
                                        @"downloadWithMediaItem:"]) {
                SEL sel = NSSelectorFromString(selName);
                if ([mgr respondsToSelector:sel]) {
                    @try {
                        ((void (*)(id, SEL, id))objc_msgSend)(mgr, sel, mediaItem);
                        YSLog(@"native video trigger %@ %@", clsName, selName);
                        triggered = YES;
                        break;
                    } @catch (NSException *e) {
                        YSLog(@"native video trigger %@ %@ exception %@",
                              clsName, selName, e.reason);
                    }
                }
            }
            if (triggered) break;
        }
    }
    if (!triggered) {
        YSLog(@"native video channel unavailable, fallback url download");
        return NO;
    }
    _nativePollCount = 0;
    _nativeLastSize = 0;
    _nativeStableCount = 0;
    [self pollNativeVideoWithFallbackURLs:urls];
    return YES;
}

- (void)pollNativeVideoWithFallbackURLs:(NSArray<NSURL *> *)urls {
    if (_finished) return;
    _nativePollCount++;
    NSString *path = [self localVideoPathIfReady];
    unsigned long long size = 0;
    if (path) {
        size = [[[NSFileManager defaultManager]
            attributesOfItemAtPath:path error:nil][NSFileSize]
            unsignedLongLongValue];
    }
    if (size > 0 && size == _nativeLastSize) {
        _nativeStableCount++;
    } else {
        _nativeStableCount = 0;
    }
    _nativeLastSize = size;
    [self updateProgress:MIN(0.9, 0.1 + _nativePollCount * 0.02)];
    if (path && _nativeStableCount >= 2) {
        YSLog(@"native video ready path=%@ bytes=%llu polls=%lu",
              path, size, (unsigned long)_nativePollCount);
        [self updateProgress:1.0];
        [self finishWithFiles:@[path]];
        return;
    }
    if (_nativePollCount >= 66) { // 约 20 秒超时回退
        YSLog(@"native video poll timeout, fallback url download");
        _downloadURLs = urls;
        _downloadedFiles = [NSMutableArray array];
        _downloadIndex = 0;
        _variantIndex = 0;
        _isVideoDownload = YES;
        _session = [NSURLSession sessionWithConfiguration:
                        [NSURLSessionConfiguration defaultSessionConfiguration]
                                                 delegate:self
                                            delegateQueue:[NSOperationQueue mainQueue]];
        [self startNextDownload];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf pollNativeVideoWithFallbackURLs:urls];
    });
}

- (void)publish {
    if (self.moment.mediaCount > 0 &&
        self.moment.imageURLs.count > self.moment.mediaCount) {
        self.moment.imageURLs = [self.moment.imageURLs subarrayWithRange:
            NSMakeRange(0, self.moment.mediaCount)];
    }
    // 先下载媒体（带进度），下完直接进微信原生发表页，不存相册
    YSLog(@"forward progress start direct=%d", self.directMode);
    [self updateProgress:0.02];
    [_spinner startAnimating];
    self.navigationItem.rightBarButtonItem.enabled = NO;

    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    NSMutableArray *rawURLs = [NSMutableArray arrayWithArray:self.moment.imageURLs ?: @[]];
    BOOL isVideo = self.moment.videoURL != nil;
    if (isVideo) [rawURLs addObject:self.moment.videoURL];
    for (id raw in rawURLs) {
        NSString *str = [raw isKindOfClass:[NSURL class]] ? [raw absoluteString]
                      : [raw isKindOfClass:[NSString class]] ? raw : nil;
        if (!str.length) continue;
        if ([str hasPrefix:@"http://"]) {
            str = [@"https://" stringByAppendingString:[str substringFromIndex:7]];
        }
        NSURL *url = [NSURL URLWithString:str];
        if (url) [urls addObject:url];
    }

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
        [self finishWithFiles:files];
        return;
    }
    if (isVideo) {
        if ([self tryNativeVideoChannelWithFallbackURLs:urls]) return;
    } else {
        NSArray<NSString *> *nativePaths = [self nativeCachedImagePaths];
        NSUInteger want = self.moment.mediaCount > 0
            ? self.moment.mediaCount : urls.count;
        if (nativePaths.count >= want && want > 0) {
            YSLog(@"native cached images hit %lu/%lu",
                  (unsigned long)nativePaths.count, (unsigned long)want);
            [self updateProgress:1.0];
            [self finishWithFiles:[nativePaths subarrayWithRange:
                NSMakeRange(0, want)]];
            return;
        }
        if (urls.count > 1) {
            [self downloadImagesConcurrently:urls];
            return;
        }
    }
    // 单图/视频回退：逐个下载并显示进度百分比
    _downloadURLs = urls;
    _downloadedFiles = [NSMutableArray array];
    _downloadIndex = 0;
    _variantIndex = 0;
    _isVideoDownload = isVideo;
    _session = [NSURLSession sessionWithConfiguration:
                    [NSURLSessionConfiguration defaultSessionConfiguration]
                                             delegate:self
                                        delegateQueue:[NSOperationQueue mainQueue]];
    [self updateProgress:0];
    [self startNextDownload];
}

- (void)renderProgress {
    _progressLabel.hidden = NO;
    _progressBar.progress = (float)_progressShown;
    _progressLabel.text = [NSString stringWithFormat:@"%d%%",
                           (int)lround(_progressShown * 100)];
}

- (void)progressTick {
    if (_progressShown < _progressTarget) {
        double step = _progressTarget >= 1.0
            ? MAX(0.05, (1.0 - _progressShown) * 0.35)
            : MAX(0.008, (_progressTarget - _progressShown) * 0.3);
        _progressShown = MIN(_progressTarget, _progressShown + step);
    } else if (_progressTarget < 1.0 && !_finished) {
        // 等待下载期间缓慢爬升（上限 92%），进度条不长时间停住
        double cap = MIN(0.92, _progressTarget + 0.18);
        if (_progressShown < cap) {
            _progressShown = MIN(cap, _progressShown +
                                 MAX(0.0015, (cap - _progressShown) * 0.02));
        }
    }
    [self renderProgress];
    if (_progressShown >= 1.0) {
        [_progressTimer invalidate];
        _progressTimer = nil;
    }
}

- (void)startProgressTimer {
    if (_progressTimer) return;
    _progressTimer = [NSTimer timerWithTimeInterval:0.04
                                             target:self
                                           selector:@selector(progressTick)
                                           userInfo:nil
                                            repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_progressTimer
                              forMode:NSRunLoopCommonModes];
}

- (void)updateProgress:(double)fraction {
    if (fraction < 0) fraction = 0;
    if (fraction > 1) fraction = 1;
    dispatch_async(dispatch_get_main_queue(), ^{
        // 只进不退，避免变体重试/轮询让进度倒退
        self->_progressTarget = MAX(self->_progressTarget, fraction);
        [self startProgressTimer];
        [self progressTick];
    });
}

- (void)startNextDownload {
    if (_downloadIndex >= _downloadURLs.count) {
        [_session finishTasksAndInvalidate];
        _session = nil;
        [self updateProgress:1.0];
        [self finishWithFiles:_downloadedFiles];
        return;
    }
    NSURL *base = _downloadURLs[_downloadIndex];
    NSString *str = base.absoluteString;
    NSArray<NSString *> *suffixes = @[@"/0", @"/2000", @"/132"];
    if (_variantIndex > 0 && !_isVideoDownload) {
        NSRange slash = [str rangeOfString:@"/" options:NSBackwardsSearch];
        NSString *trimmed = slash.location != NSNotFound
            ? [str substringToIndex:slash.location] : str;
        if (_variantIndex - 1 < suffixes.count) {
            str = [trimmed stringByAppendingString:suffixes[_variantIndex - 1]];
        }
    }
    NSURL *url = [NSURL URLWithString:str] ?: base;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 MicroMessenger/8.0.81"
        forHTTPHeaderField:@"User-Agent"];
    NSURLSessionDownloadTask *task =
        [_session downloadTaskWithRequest:request];
    [task resume];
}

- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
      didWriteData:(int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    // 服务器不给总长（chunked）时按已下字节估算，避免进度停在 0
    double fileFraction = totalBytesExpectedToWrite > 0
        ? (double)totalBytesWritten / (double)totalBytesExpectedToWrite
        : MIN(0.9, (double)totalBytesWritten /
                       ((double)totalBytesWritten + 300000.0));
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
    NSString *ext = sourceURL.pathExtension.lowercaseString;
    if (![@[@"jpg", @"jpeg", @"png", @"gif", @"webp", @"mp4", @"mov", @"m4v"]
            containsObject:ext]) {
        ext = _isVideoDownload ? @"mp4" : @"jpg";
    }
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"%@.%@", NSUUID.UUID.UUIDString, ext]];
    NSError *error = nil;
    if ([[NSFileManager defaultManager] moveItemAtURL:location
                                                toURL:[NSURL fileURLWithPath:path]
                                                error:&error]) {
        NSNumber *size = [[NSFileManager defaultManager]
            attributesOfItemAtPath:path error:nil][NSFileSize];
        YSLog(@"downloaded %@ bytes=%@", downloadTask.originalRequest.URL.absoluteString, size);
        if (size.unsignedLongLongValue == 0 && _variantIndex < 3 && !_isVideoDownload) {
            _variantIndex++;
            dispatch_async(dispatch_get_main_queue(), ^{
                [self startNextDownload];
            });
            return;
        }
        if (size.unsignedLongLongValue > 0) [_downloadedFiles addObject:path];
    }
    _variantIndex = 0;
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
    YSLog(@"download error %@", error.localizedDescription);
    if (_variantIndex < 3 && !_isVideoDownload) {
        _variantIndex++;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self startNextDownload];
        });
        return;
    }
    _variantIndex = 0;
    _downloadIndex++;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self startNextDownload];
    });
}

- (void)finishWithFiles:(NSArray<NSString *> *)files {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self finishWithFiles:files];
        });
        return;
    }
    if (_finished) return;
    // 缓存命中时进度还没走完就进发表页，用户看不到进度走动：
    // 先快速走满到 100%，短暂延迟再真正打开发表页。
    if (self.directMode && !_progressDeferredFinish &&
        _progressShown < 0.99) {
        _progressDeferredFinish = YES;
        _pendingFinishFiles = files;
        [self updateProgress:1.0];
        YSLog(@"forward progress finish deferred shown=%.2f",
              _progressShown);
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(0.32 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf->_finished) return;
            strongSelf->_progressShown = 1.0;
            [strongSelf renderProgress];
            [strongSelf finishWithFiles:strongSelf->_pendingFinishFiles];
        });
        return;
    }
    _finished = YES;
    [_progressTimer invalidate];
    _progressTimer = nil;
    YSLog(@"forward progress finish shown=%.2f files=%lu",
          _progressShown, (unsigned long)files.count);
    [_spinner stopAnimating];
    NSArray<UIImage *> *fallback = self.moment.fallbackImages;
    if (self.moment.mediaCount > 0 &&
        fallback.count > self.moment.mediaCount) {
        fallback = [fallback subarrayWithRange:
            NSMakeRange(0, self.moment.mediaCount)];
    }
    if (fallback.count > files.count) {
        NSMutableArray<NSString *> *fallbackFiles = [NSMutableArray array];
        for (UIImage *image in fallback) {
            NSData *data = UIImageJPEGRepresentation(image, 0.95);
            if (!data) continue;
            NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%@.jpg", NSUUID.UUID.UUIDString]];
            if ([data writeToFile:path atomically:YES]) {
                [fallbackFiles addObject:path];
            }
        }
        YSLog(@"download failed, fallback interface images=%lu",
              (unsigned long)fallbackFiles.count);
        files = fallbackFiles;
    }
    if ([self openNativeComposeWithFiles:files]) return;
    [self presentShareForFiles:files];
}

- (void)presentShareForFiles:(NSArray<NSString *> *)files {
    [_spinner stopAnimating];
    self.navigationItem.rightBarButtonItem.enabled = YES;
    if (files.count == 0) {
        UIAlertController *alert =
            [UIAlertController alertControllerWithTitle:@"媒体下载失败"
                                                message:@"媒体没下载下来，换一条动态再试试。"
                                         preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf2 = self;
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) { [weakSelf2 close]; }]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    // 下载后不存相册：直接打开系统分享，媒体文件+文案一起带上
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *path in files) {
        [items addObject:[NSURL fileURLWithPath:path]];
    }
    NSString *text = [self finalText];
    if (text.length > 0) [items addObject:text];
    UIActivityViewController *share =
        [[UIActivityViewController alloc] initWithActivityItems:items
                                          applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    share.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    __weak typeof(self) weakSelf = self;
    share.completionWithItemsHandler = ^(UIActivityType activityType, BOOL completed,
                                         NSArray *returnedItems, NSError *activityError) {
        if (completed) [weakSelf close];
    };
    [self presentViewController:share animated:YES completion:nil];
}

@end


#pragma mark - 深度扫描兜底（8.0.81 内部结构未知时）

static NSString *YSLastDiagnostic = nil;

static BOOL YSIsSystemClass(Class cls) {
    NSString *name = NSStringFromClass(cls);
    return [name hasPrefix:@"NS"] || [name hasPrefix:@"UI"] || [name hasPrefix:@"CA"] ||
           [name hasPrefix:@"_"] || [name isEqualToString:@"NSObject"];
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
static BOOL YSIsIdentifierLike(NSString *string) {
    if (string.length < 30) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"];
    return [string rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

static YSMoment *YSDeepScanMoment(UITableViewCell *cell) {
    NSMutableArray<NSString *> *textCandidates = [NSMutableArray array];
    NSMutableArray<NSString *> *labelCandidates = [NSMutableArray array];
    NSMutableArray<NSURL *> *images = [NSMutableArray array];
    NSMutableSet<NSString *> *seenURLs = [NSMutableSet set];
    __block NSURL *videoURL = nil;
    __block NSString *parsedText = nil;
    __block NSString *parsedLocation = nil;
    NSMutableArray<UIImage *> *fallbackImages = [NSMutableArray array];
    __block BOOL hasMediaView = NO;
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
            if (!parsedLocation) {
                NSRegularExpression *locRegex = [NSRegularExpression
                    regularExpressionWithPattern:@"(?:poiName|locationName|poi|location)[:=]([^,}]+)"
                                         options:0 error:nil];
                NSTextCheckingResult *locMatch = [locRegex firstMatchInString:string
                    options:0 range:NSMakeRange(0, string.length)];
                if (locMatch) {
                    NSString *loc = [[string substringWithRange:[locMatch rangeAtIndex:1]]
                        stringByTrimmingCharactersInSet:
                            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (loc.length >= 2 && loc.length <= 60 &&
                        ![loc hasPrefix:@"{"] && ![loc containsString:@"http"]) {
                        parsedLocation = loc;
                    }
                }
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
                   ![string containsString:@"idx:"] && ![string hasPrefix:@"<"] &&
                   ![string containsString:@"baseClass"] && ![string containsString:@"; frame"] &&
                   ![string containsString:@"sessionid"] &&
                   ![string containsString:@"emoticon_"] &&
                   ![string containsString:@"url["] &&
                   ![string containsString:@"media:("] &&
                   ![string containsString:@"desc:,"] &&
                   ![string containsString:@"title:,"] &&
                   ![string containsString:@"type["] &&
                   ![string containsString:@"://"] &&
                   ![string containsString:@"ViewController"] &&
                   ![string hasPrefix:@"/var/"] &&
                   ![string hasPrefix:@"gh_"] &&
                   ![string hasPrefix:@"v2_"] &&
                   ![string containsString:@"[ftyp:"] &&
                   ![string containsString:@"[moov:"] &&
                   !(string.length >= 20 &&
                     [string rangeOfString:@" "].location == NSNotFound &&
                     [string rangeOfCharacterFromSet:
                         [[NSCharacterSet characterSetWithCharactersInString:
                             @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/="]
                             invertedSet]].location == NSNotFound) &&
                   ![string isEqualToString:@"(null)"] &&
                   !([string hasPrefix:@"20"] && [string containsString:@"-"] &&
                     [string containsString:@":"]) &&
                   !([string hasPrefix:@"wx"] && string.length >= 16 &&
                     string.length <= 22 &&
                     [string rangeOfCharacterFromSet:
                         [[NSCharacterSet alphanumericCharacterSet] invertedSet]].location == NSNotFound) &&
                   ![string containsString:@"Containers/Data"] &&
                   [string rangeOfCharacterFromSet:
                       [[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location != NSNotFound &&
                   [[string componentsSeparatedByString:@"|"] count] <= 2 &&
                   !YSIsIdentifierLike(string)) {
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
                ![text hasPrefix:@"20"] &&
                view.bounds.size.width >= cell.bounds.size.width * 0.45) {
                [labelCandidates addObject:text];
            }
        }
        UIImage *viewImage = nil;
        if ([view isKindOfClass:[UIImageView class]]) {
            viewImage = ((UIImageView *)view).image;
        } else if ([view respondsToSelector:@selector(image)]) {
            @try {
                id img = [view valueForKey:@"image"];
                if ([img isKindOfClass:[UIImage class]]) viewImage = img;
            } @catch (__unused NSException *e) {}
        }
        NSString *viewClassName = NSStringFromClass([view class]);
        if (!view.hidden && view.alpha > 0.1 && view.bounds.size.height > 10 &&
            ([viewClassName containsString:@"ImageGrid"] ||
             [viewClassName containsString:@"TemplateGrid"] ||
             [viewClassName containsString:@"TemplateVideo"] ||
             [viewClassName containsString:@"NodeVideo"])) {
            hasMediaView = YES;
        }
        if ([viewClassName containsString:@"RichText"]) {
            @try {
                id t = [view valueForKey:@"text"];
                if ([t isKindOfClass:[NSString class]] &&
                    ((NSString *)t).length >= 2 && ((NSString *)t).length < 500) {
                    [labelCandidates addObject:t];
                }
            } @catch (__unused NSException *e) {}
        }
        if (!viewImage && view.layer.contents &&
            ([viewClassName containsString:@"Image"] ||
             [viewClassName containsString:@"Photo"] ||
             [viewClassName containsString:@"Media"]) &&
            CFGetTypeID((__bridge CFTypeRef)view.layer.contents) == CGImageGetTypeID()) {
            viewImage = [UIImage imageWithCGImage:
                (__bridge CGImageRef)view.layer.contents];
        }
        if (viewImage && viewImage.size.width >= 80 && viewImage.size.height >= 80 &&
            view.bounds.size.width >= 60 && fallbackImages.count < 9 &&
            ![fallbackImages containsObject:viewImage]) {
            BOOL duplicate = NO;
            NSData *thumbA = nil;
            for (UIImage *existing in fallbackImages) {
                if (!thumbA) {
                    UIGraphicsBeginImageContext(CGSizeMake(16, 16));
                    [viewImage drawInRect:CGRectMake(0, 0, 16, 16)];
                    thumbA = UIImagePNGRepresentation(
                        UIGraphicsGetImageFromCurrentImageContext());
                    UIGraphicsEndImageContext();
                }
                UIGraphicsBeginImageContext(CGSizeMake(16, 16));
                [existing drawInRect:CGRectMake(0, 0, 16, 16)];
                NSData *thumbB = UIImagePNGRepresentation(
                    UIGraphicsGetImageFromCurrentImageContext());
                UIGraphicsEndImageContext();
                if ([thumbA isEqualToData:thumbB]) { duplicate = YES; break; }
            }
            if (!duplicate) [fallbackImages addObject:viewImage];
        }
        if ([viewClassName containsString:@"ImageGrid"]) {
            for (UIView *sub in view.subviews) {
                if (sub.bounds.size.width < 60 || fallbackImages.count >= 9) continue;
                UIGraphicsBeginImageContextWithOptions(sub.bounds.size, NO, 2.0);
                [sub drawViewHierarchyInRect:sub.bounds afterScreenUpdates:NO];
                UIImage *snap = UIGraphicsGetImageFromCurrentImageContext();
                UIGraphicsEndImageContext();
                if (snap) [fallbackImages addObject:snap];
            }
        }
        [viewQueue addObjectsFromArray:view.subviews];
    }

    // 2) 对象图：BFS 限深限量，只跟自定义类，属性走 KVC（@try 保护）
    NSMutableArray *queue = [NSMutableArray array];
    NSMutableArray<NSNumber *> *depths = [NSMutableArray array];
    for (id root in roots) { [queue addObject:root]; [depths addObject:@0]; }
    NSMutableSet *visited = [NSMutableSet set];
    __block id capturedDataItem = nil;
    __block id capturedPresenter = nil;
    NSUInteger scanned = 0;
    while (queue.count > 0 && scanned < 600) {
        id object = queue.firstObject;
        if (!capturedDataItem &&
            [NSStringFromClass([object class]) isEqualToString:@"WCDataItem"]) {
            capturedDataItem = object;
        }
        if (!capturedPresenter &&
            ([object respondsToSelector:
                NSSelectorFromString(@"presentImageCommitViewController:wcDataItem:")] ||
             [object respondsToSelector:NSSelectorFromString(
                @"presentVideoCommitViewController:backgroundView:wcDataItem:")])) {
            capturedPresenter = object;
            YSLog(@"native presenter found %@", NSStringFromClass([object class]));
        }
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
        if ([object isKindOfClass:[UIViewController class]]) continue;
        if ([object isKindOfClass:[UITableViewCell class]] && object != cell) continue;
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
                    [propName isEqualToString:@"delegate"] || [propName isEqualToString:@"dataSource"] ||
                    [propName isEqualToString:@"tableView"] || [propName isEqualToString:@"collectionView"] ||
                    [propName isEqualToString:@"viewController"] || [propName isEqualToString:@"controller"] ||
                    [propName isEqualToString:@"parentViewController"] || [propName isEqualToString:@"owner"]) {
                    continue;
                }
                const char *attrs = property_getAttributes(props[i]);
                if (!attrs || attrs[1] != '@') continue; // 只跟对象型属性
                id value = nil;
                @try { value = [object valueForKey:propName]; } @catch (__unused NSException *e) {}
                if (!parsedLocation && [value isKindOfClass:[NSString class]]) {
                    NSString *lowerProp = propName.lowercaseString;
                    NSString *strValue = (NSString *)value;
                    if (([lowerProp containsString:@"poiname"] ||
                         [lowerProp containsString:@"locationname"] ||
                         [lowerProp isEqualToString:@"poi"]) &&
                        strValue.length >= 2 && strValue.length <= 60) {
                        parsedLocation = strValue;
                    }
                }
                if (value) { [queue addObject:value]; [depths addObject:@(depth + 1)]; }
            }
            free(props);
            walk = class_getSuperclass(walk);
        }
    }

    // 文案优先级：模型 desc 解析 > 界面文案标签 > 其他字符串候选
    NSString *bestText = parsedText ?: @"";
    if ([bestText hasPrefix:@"<"] || [bestText containsString:@"baseClass"] ||
        [bestText containsString:@"sessionid"] || [bestText containsString:@"url["] ||
        [bestText containsString:@"://"] ||
        [bestText containsString:@"ViewController"] ||
        [[bestText componentsSeparatedByString:@"|"] count] > 2 ||
        YSIsIdentifierLike(bestText)) {
        bestText = @"";
    }
    {   // 界面可见文案最可靠，优先于模型解析
        NSString *labelBest = @"";
        for (NSString *candidate in labelCandidates) {
            if ([candidate hasPrefix:@"<"] || [candidate containsString:@"baseClass"] ||
                YSIsIdentifierLike(candidate) ||
                [candidate containsString:@"分钟前"] || [candidate containsString:@"小时前"] ||
                [candidate containsString:@"昨天"] || [candidate isEqualToString:@"赞"] ||
                [candidate isEqualToString:@"评论"] || [candidate containsString:@"wxid_"] ||
                [candidate containsString:@"·"]) continue;
            if (candidate.length > labelBest.length) labelBest = candidate;
        }
        if (labelBest.length > 0) bestText = labelBest;
    }
    if (bestText.length == 0) {
        for (NSString *candidate in textCandidates) {
            if ([candidate containsString:@"分钟前"] || [candidate containsString:@"小时前"]) continue;
            if (candidate.length > bestText.length) bestText = candidate;
        }
    }

    if (!parsedLocation) {
        for (NSString *candidate in labelCandidates) {
            if ([candidate containsString:@"·"] && candidate.length >= 3 &&
                candidate.length <= 40 &&
                ![candidate containsString:@"分钟"] &&
                ![candidate containsString:@"小时"]) {
                parsedLocation = candidate;
                break;
            }
        }
    }
    YSLastDiagnostic = [NSString stringWithFormat:@"cell=%@ 扫描=%lu 文案=%lu字 图片URL=%lu 视频=%@ 界面图=%lu 类=%@",
                        NSStringFromClass([cell class]), (unsigned long)scanned,
                        (unsigned long)bestText.length, (unsigned long)images.count,
                        videoURL ? @"有" : @"无", (unsigned long)fallbackImages.count,
                        [classNames componentsJoinedByString:@","]];
    YSLog(@"%@", YSLastDiagnostic);
    YSLog(@"extract text=%@ imageURLs=%@ videoURL=%@ location=%@",
          [bestText substringToIndex:MIN(bestText.length, 60)],
          images, videoURL ?: @"(none)", parsedLocation ?: @"(none)");

    if (bestText.length == 0 && images.count == 0 && !videoURL && fallbackImages.count == 0) {
        return nil;
    }
    YSMoment *moment = [[YSMoment alloc] init];
    moment.text = bestText;
    NSMutableArray *deduped = [NSMutableArray array];
    NSMutableDictionary *byKey = [NSMutableDictionary dictionary];
    for (id rawURL in images) {
        NSString *url = [rawURL isKindOfClass:[NSURL class]]
            ? ((NSURL *)rawURL).absoluteString : rawURL;
        if (![url isKindOfClass:[NSString class]]) continue;
        NSString *key = [url stringByDeletingLastPathComponent];
        NSString *existing = byKey[key];
        if (!existing) {
            byKey[key] = url;
            [deduped addObject:url];
        } else if ([existing hasSuffix:@"/2000"] && [url hasSuffix:@"/0"]) {
            [deduped replaceObjectAtIndex:[deduped indexOfObject:existing]
                                withObject:url];
            byKey[key] = url;
        }
    }
    if (deduped.count > 0 && fallbackImages.count > deduped.count) {
        fallbackImages = [[fallbackImages subarrayWithRange:
            NSMakeRange(0, deduped.count)] mutableCopy];
    }
    if (!hasMediaView) {
        deduped = [NSMutableArray array];
        videoURL = nil;
        fallbackImages = [NSMutableArray array];
    }
    moment.imageURLs = deduped;
    moment.videoURL = videoURL;
    moment.fallbackImages = fallbackImages;
    moment.locationName = parsedLocation;
    moment.dataItem = capturedDataItem;
    moment.nativePresenter = capturedPresenter;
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
    NSMutableArray *deduped = [NSMutableArray array];
    NSMutableDictionary *byKey = [NSMutableDictionary dictionary];
    for (id rawURL in images) {
        NSString *url = [rawURL isKindOfClass:[NSURL class]]
            ? ((NSURL *)rawURL).absoluteString : rawURL;
        if (![url isKindOfClass:[NSString class]]) continue;
        NSString *key = [url stringByDeletingLastPathComponent];
        NSString *existing = byKey[key];
        if (!existing) {
            byKey[key] = url;
            [deduped addObject:url];
        } else if ([existing hasSuffix:@"/2000"] && [url hasSuffix:@"/0"]) {
            [deduped replaceObjectAtIndex:[deduped indexOfObject:existing]
                                withObject:url];
            byKey[key] = url;
        }
    }
    moment.imageURLs = deduped;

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
    NSTimeInterval forwardStart = [NSDate timeIntervalSinceReferenceDate];
    if (moment.dataItem) {
        @try {
            id contentObj = [moment.dataItem valueForKey:@"contentObj"];
            NSString *nativeDesc = [moment.dataItem valueForKey:@"contentDesc"];
            if ([nativeDesc isKindOfClass:[NSString class]]) {
                moment.text = nativeDesc;
            }
            moment.locationInfo = [moment.dataItem valueForKey:@"locationInfo"];
            YSLog(@"dataItem contentDesc=%@ contentObj=%@ locationInfo=%@",
                  [moment.dataItem valueForKey:@"contentDesc"],
                  contentObj ? NSStringFromClass([contentObj class]) : @"(nil)",
                  [moment.dataItem valueForKey:@"locationInfo"]);
            if (contentObj) {
            }
            SEL wrapsSel = NSSelectorFromString(@"getMediaWraps");
            if ([moment.dataItem respondsToSelector:wrapsSel]) {
                id wraps = ((id (*)(id, SEL))objc_msgSend)(moment.dataItem, wrapsSel);
                YSLog(@"mediaWraps=%@", wraps);
                if ([wraps isKindOfClass:[NSArray class]]) {
                    moment.mediaCount = ((NSArray *)wraps).count;
                }
                // 收集全部媒体的原生缓存路径，多图优先直用免下载
                if ([wraps isKindOfClass:[NSArray class]]) {
                    NSMutableArray<NSString *> *nativePaths =
                        [NSMutableArray array];
                    for (id wrap in (NSArray *)wraps) {
                        @try {
                            id item = [wrap valueForKey:@"mediaItem"];
                            SEL dataSel = NSSelectorFromString(@"pathForData");
                            if (item && [item respondsToSelector:dataSel]) {
                                id path = ((id (*)(id, SEL))objc_msgSend)(
                                    item, dataSel);
                                if ([path isKindOfClass:[NSString class]] &&
                                    [(NSString *)path length] > 0) {
                                    [nativePaths addObject:path];
                                }
                            }
                        } @catch (__unused NSException *e) {}
                    }
                    if (nativePaths.count > 0) {
                        moment.nativeImagePaths = nativePaths;
                        YSLog(@"nativeImagePaths count=%lu",
                              (unsigned long)nativePaths.count);
                    }
                }
                id firstWrap = [wraps isKindOfClass:[NSArray class]]
                    ? ((NSArray *)wraps).firstObject : nil;
                if (firstWrap) {
                    @try {
                        id mediaItem = [firstWrap valueForKey:@"mediaItem"];
                        moment.mediaItem = mediaItem;
                        if (mediaItem) {
                            SEL pathSel = NSSelectorFromString(@"pathForSightData");
                            if ([mediaItem respondsToSelector:pathSel]) {
                                id sightPath = ((id (*)(id, SEL))objc_msgSend)(
                                    mediaItem, pathSel);
                                YSLog(@"sightPath=%@ exists=%d", sightPath,
                                      [sightPath isKindOfClass:[NSString class]] &&
                                      [[NSFileManager defaultManager]
                                          fileExistsAtPath:sightPath]);
                                if ([sightPath isKindOfClass:[NSString class]]) {
                                    moment.sightPath = sightPath;
                                }
                            }
                        }
                    } @catch (__unused NSException *e) {}
                }
            }
        } @catch (NSException *e) {
            YSLog(@"dataItem inspect exception %@", e.reason);
        }
    }
    if (moment.dataItem) {
        @try {
            id contentObj = [moment.dataItem valueForKey:@"contentObj"];
            NSInteger type = [[contentObj valueForKey:@"type"] integerValue];
            moment.momentType = type;
            NSString *contentCls = contentObj
                ? NSStringFromClass([contentObj class]) : @"(nil)";
            BOOL looksFinder = [contentCls containsString:@"Finder"] ||
                [moment.text hasPrefix:@"v2_"];
            YSLog(@"moment type=%ld contentObj=%@ finder=%d",
                  (long)type, contentCls, looksFinder);
            // 视频号/链接/音乐/小程序等非图文/纯文/视频类型走原生转发页
            if ((type != 1 && type != 2 && type != 15 && type > 0) ||
                (looksFinder && type != 1 && type != 15)) {
                Class fwdCls = NSClassFromString(@"WCForwardViewController");
                SEL initSel = NSSelectorFromString(@"initWithDataItem:");
                if ([fwdCls instancesRespondToSelector:initSel]) {
                    id fwd = ((id (*)(id, SEL, id))objc_msgSend)(
                        [fwdCls alloc], initSel, moment.dataItem);
                    if ([fwd isKindOfClass:[UIViewController class]]) {
                        UINavigationController *nav =
                            [[UINavigationController alloc]
                                initWithRootViewController:fwd];
                        nav.modalPresentationStyle =
                            UIModalPresentationFullScreen;
                        [presenter presentViewController:nav
                                                animated:YES
                                              completion:nil];
                        YSLog(@"forward VC presented type=%ld finder=%d", (long)type, looksFinder);
                        return;
                    }
                }
            }
        } @catch (NSException *e) {
            YSLog(@"forward VC exception %@", e.reason);
        }
        BOOL isPureText = moment.momentType == 2 ||
            (moment.text.length > 0 && !moment.videoURL &&
             moment.imageURLs.count == 0 && moment.mediaCount == 0 &&
             moment.fallbackImages.count == 0);
        if (isPureText) {
            YSForwardComposeViewController *textForward =
                [[YSForwardComposeViewController alloc] init];
            textForward.moment = moment;
            textForward.directMode = YES;
            textForward.presenterOverride = presenter;
            textForward.forwardStartTime = forwardStart;
            YSActiveTextForward = textForward;
            YSLog(@"text forward direct start type=%ld textLen=%lu",
                  (long)moment.momentType, (unsigned long)moment.text.length);
            if ([textForward openNativeComposeWithFiles:@[]]) return;
            YSActiveTextForward = nil;
            YSLog(@"text forward direct failed, fallback directMode");
        }
        SEL imageSel = NSSelectorFromString(@"presentImageCommitViewController:wcDataItem:");
        SEL videoSel = NSSelectorFromString(
            @"presentVideoCommitViewController:backgroundView:wcDataItem:");
        id facade = nil;
        @try { facade = [presenter valueForKey:@"facade"]; }
        @catch (__unused NSException *e) {}
        if (!facade) {
            Class facadeClass = NSClassFromString(@"WCFacade");
            for (NSString *selName in @[@"sharedInstance", @"sharedFacade",
                                        @"defaultFacade", @"instance"]) {
                SEL sel = NSSelectorFromString(selName);
                if ([facadeClass respondsToSelector:sel]) {
                    @try {
                        facade = ((id (*)(id, SEL))objc_msgSend)(facadeClass, sel);
                    } @catch (__unused NSException *e) {}
                    if (facade) break;
                }
            }
        }
        YSLog(@"native present check image=%d video=%d facade=%@ fImage=%d fVideo=%d",
              [presenter respondsToSelector:imageSel],
              [presenter respondsToSelector:videoSel],
              facade ? NSStringFromClass([facade class]) : @"(nil)",
              [facade respondsToSelector:imageSel],
              [facade respondsToSelector:videoSel]);
        if (moment.nativePresenter) {
            presenter = moment.nativePresenter;
        } else if (facade && ([facade respondsToSelector:imageSel] ||
                       [facade respondsToSelector:videoSel])) {
            presenter = facade;
        }
        @try {
            if (moment.videoURL && [presenter respondsToSelector:videoSel]) {
                ((void (*)(id, SEL, id, id, id))objc_msgSend)(
                    presenter, videoSel, presenter, nil, moment.dataItem);
                return;
            }
            if ([presenter respondsToSelector:imageSel]) {
                ((void (*)(id, SEL, id, id))objc_msgSend)(
                    presenter, imageSel, presenter, moment.dataItem);
                return;
            }
        } @catch (NSException *e) {
            YSLog(@"native present exception %@", e.reason);
        }
    }
    BOOL isPureText = moment.momentType == 2 ||
        (moment.text.length > 0 && !moment.videoURL &&
         moment.imageURLs.count == 0 && moment.mediaCount == 0 &&
         moment.fallbackImages.count == 0);
    if (isPureText) {
        YSForwardComposeViewController *textForward =
            [[YSForwardComposeViewController alloc] init];
        textForward.moment = moment;
        textForward.directMode = YES;
        textForward.presenterOverride = presenter;
        textForward.forwardStartTime = forwardStart;
        YSActiveTextForward = textForward;
        YSLog(@"text forward direct start type=%ld textLen=%lu",
              (long)moment.momentType, (unsigned long)moment.text.length);
        if ([textForward openNativeComposeWithFiles:@[]]) return;
        YSActiveTextForward = nil;
        YSLog(@"text forward direct failed, fallback directMode");
    }
    YSForwardComposeViewController *compose = [[YSForwardComposeViewController alloc] init];
    compose.moment = moment;
    compose.directMode = YES;
    compose.forwardStartTime = forwardStart;
    compose.modalPresentationStyle = UIModalPresentationOverFullScreen;
    compose.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    [presenter presentViewController:compose animated:YES completion:nil];
}

@end
