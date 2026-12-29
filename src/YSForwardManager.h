#import <UIKit/UIKit.h>

/// 一条待转发的朋友圈动态（从微信内部模型里提取出的通用结构）
@interface YSMoment : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSArray<NSURL *> *imageURLs;
@property (nonatomic, strong) NSURL *videoURL;
@property (nonatomic, copy) NSString *locationName;
@property (nonatomic, copy) NSArray<UIImage *> *fallbackImages;
@property (nonatomic, strong) id dataItem;
@property (nonatomic, strong) id nativePresenter;
@property (nonatomic, strong) id locationInfo;
@property (nonatomic, copy) NSString *sightPath;
@property (nonatomic, assign) NSUInteger mediaCount;
@property (nonatomic, strong) id mediaItem;
@property (nonatomic, copy) NSArray<NSString *> *nativeImagePaths;
@property (nonatomic, assign) NSInteger momentType; // contentObj.type：1 图文，2 纯文案，15 视频
@end

@interface YSForwardManager : NSObject

/// 从朋友圈 cell 上提取动态内容；提取不到返回 nil
+ (YSMoment *)momentFromCell:(UITableViewCell *)cell;
+ (NSString *)lastDiagnostic;

/// 弹出转发确认页（文案可改、定位按开关处理、确认后走原生发表或保存到相册）
+ (void)presentForwardForMoment:(YSMoment *)moment fromViewController:(UIViewController *)presenter;

@end
