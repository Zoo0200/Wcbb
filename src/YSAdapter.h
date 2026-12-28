// YSAdapter.h
// 微信 8.0.81 适配层：内部类名 / 属性名每个版本都可能变，
// 全部集中在这里。拿到该版本的 class-dump 头文件后，只改这个文件即可。
// 运行时按候选名逐个尝试，找不到就走通用提取逻辑，不会崩。

#import <Foundation/Foundation.h>

/// 朋友圈时间线控制器类名候选（命中任意一个就挂长按手势 + 设置按钮）
static NSString *const YSAdapterTimeLineVCNames[] = {
    @"WCTimeLineViewController",
    @"TimeLineViewController",
    @"WCSnsTimeLineViewController",
    @"MomentsViewController",
    // 子串匹配兜底：类名带这些词就当朋友圈页
    @"TimeLine",
    @"SnsTimeLine",
    @"Moment",
};

/// 微信设置页控制器类名候选（命中就加「转发设置」按钮）
static NSString *const YSAdapterSettingVCNames[] = {
    @"SettingViewController",
    @"WCSettingViewController",
    @"MMSettingViewController",
    @"Setting",
};

/// 从 cell 上取数据模型的 KVC key 候选
static NSString *const YSAdapterModelKeys[] = {
    @"dataItem", @"item", @"model", @"snsInfo", @"feedItem", @"timeLineItem",
};

/// 模型上取文案的 key 候选
static NSString *const YSAdapterTextKeys[] = {
    @"contentDesc", @"desc", @"text", @"content", @"title",
};

/// 模型上取媒体列表的 key 候选
static NSString *const YSAdapterMediaListKeys[] = {
    @"mediaList", @"mediaItems", @"images", @"imageList", @"medias",
};

/// 单个媒体上取地址的 key 候选（原图/视频优先，缩略图兜底）
static NSString *const YSAdapterMediaURLKeys[] = {
    @"dataUrl", @"url", @"mediaUrl", @"originUrl", @"thumbUrl", @"thumbURL",
};

/// 模型上取定位的 key 候选
static NSString *const YSAdapterLocationKeys[] = {
    @"locationInfo", @"location", @"poiInfo", @"poi", @"locationName",
};

/// 定位对象上取地名的 key 候选
static NSString *const YSAdapterLocationNameKeys[] = {
    @"poiName", @"name", @"locationName", @"address", @"desc",
};

/// 微信发表朋友圈控制器类名候选（能实例化就直接跳原生发表页）
static NSString *const YSAdapterComposeVCNames[] = {
    @"WCNewCommitViewController",
    @"WCSnsCommitViewController",
    @"NewCommitViewController",
    @"MMSnsCommitViewController",
};

#define YS_COUNT(arr) (sizeof(arr) / sizeof((arr)[0]))
