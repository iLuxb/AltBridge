#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Alxa 品牌素材公开链接（官方源 / 我的源默认头像与源头图）。
/// 头图文件随仓库发布（source-header.png，3:2），链接与文件路径对应。
extern NSString *const ABAltBridgeIconURLString;
extern NSString *const ABAltBridgeHeaderURLString;
/// 官方源地址（内置推荐源第一位）；与 ABComponents 的 ABOfficialSourceURL 同值，
/// 模型层判定官方源时用，避免循环依赖。
extern NSString *const ABAltBridgeOfficialSourceURLString;
/// 版本号清洗：剥掉非数字前缀（v1.2 / ios-v2.6.0 / release-1.2 → 纯数字版），
/// 避免展示成 vios-v2.6.0；无数字或前缀不像版本标记时原样返回
NSString *ABCleanVersionString(NSString *_Nullable string);

/// 源里一个 App 的某个版本（versions[] 元素）
@interface ABAppVersion : NSObject
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *buildVersion;
/// 对外展示版本（marketingVersion）；缺失时展示回退 version/buildVersion
@property (nonatomic, copy, nullable) NSString *marketingVersion;
@property (nonatomic, strong, nullable) NSDate *date;
@property (nonatomic, copy, nullable) NSString *downloadURL;
@property (nonatomic, assign) long long size;
@property (nonatomic, copy, nullable) NSString *sha256;
@property (nonatomic, copy, nullable) NSString *minOSVersion;
@property (nonatomic, copy, nullable) NSString *maxOSVersion;
/// beta / prerelease 任一为真即测试版，展示徽标不丢
@property (nonatomic, assign) BOOL isBeta;
@property (nonatomic, copy, nullable) NSString *localizedDescription;
/// 该 Release 的全部 IPA 变体 [{name,downloadURL,size,sha256}]（仓库应用才有，
/// 资产变体锁定用；订阅源单资产为空）
@property (nonatomic, strong, nullable) NSArray<NSDictionary *> *assets;
+ (instancetype)versionWithDictionary:(NSDictionary *)dict;
/// 展示用版本号：marketingVersion 优先，其次 version（build 不同时附带）；
/// 去掉重复的 v 前缀；都缺失时为「—」，不编造
@property (nonatomic, readonly) NSString *displayVersion;
/// 规范化后的最低/最高系统版本纯数字（如 15.0）：去掉重复 iOS/≥ 等前缀并校验
/// 数字格式；原始值缺失或不是合法版本号时为 nil（展示层显示「—」）
@property (nonatomic, readonly, nullable) NSString *normalizedMinOSVersion;
@property (nonatomic, readonly, nullable) NSString *normalizedMaxOSVersion;
/// 系统要求文案：「需要 iOS x 或更高版本」「最高支持 iOS x」或两者合并；
/// 都缺失为 nil
@property (nonatomic, readonly, nullable) NSString *osRequirementText;
/// 与当前系统比对的可用性标注：低于 min 返回「需要 iOS x」，
/// 高于 max 返回「最高支持 iOS x」，兼容/未知返回 nil（不打扰）
@property (nonatomic, readonly, nullable) NSString *osAvailabilityText;
@end

/// 一张预览图：保留源里声明的宽高（布局先按比例占位，图片到达不跳动）
@interface ABScreenshot : NSObject
@property (nonatomic, copy) NSString *imageURL;
@property (nonatomic, assign) double width;
@property (nonatomic, assign) double height;
/// 宽高比（宽/高）；未声明宽高时为 0
@property (nonatomic, readonly) double aspectRatio;
@end

/// 源动态（news[] 元素，AltStore 源格式）：公告/更新推送。
/// appID 命中源内应用时点按跳详情；notify 为真且首次见到时发本地通知。
@interface ABSourceNews : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy, nullable) NSString *identifier;
@property (nonatomic, copy, nullable) NSString *caption;
@property (nonatomic, strong, nullable) NSDate *date;
@property (nonatomic, copy, nullable) NSString *tintColor;
@property (nonatomic, copy, nullable) NSString *imageURL;
@property (nonatomic, copy, nullable) NSString *url;
@property (nonatomic, copy, nullable) NSString *appID;
@property (nonatomic, assign) BOOL notify;
+ (nullable instancetype)newsWithDictionary:(NSDictionary *)dict;
/// 去重/通知标识：identifier 优先，其次标题+日期
@property (nonatomic, readonly) NSString *dedupeKey;
@end

/// 应用来源：我的源（收录仓库）/ 订阅的源（订阅的 AltStore 源）
typedef NS_ENUM(NSInteger, ABAppOrigin) {
    ABAppOriginUnknown = 0,
    ABAppOriginSelfBuilt,
    ABAppOriginThirdParty,
};

/// 源里的一个 App（apps[] 元素，AltStore 源格式）
@interface ABSourceApp : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *developerName;
@property (nonatomic, copy, nullable) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *localizedDescription;
@property (nonatomic, copy, nullable) NSString *iconURL;
@property (nonatomic, copy, nullable) NSString *tintColor;
/// 原始类别（发布 JSON 原样输出，不本地化）
@property (nonatomic, copy, nullable) NSString *category;
/// 类别中文显示名：常见 AltStore 英文类别译为中文，未知类别原样，
/// 空/unknown 等占位值为 nil（展示层显示「—」，不把占位值当类别）
@property (nonatomic, readonly, nullable) NSString *displayCategory;
/// 发布用类别：归一为 AltStore 八值小写枚举
/// （developer/entertainment/games/lifestyle/other/photo/social/utilities）
@property (nonatomic, readonly) NSString *publishCategory;
/// 开发者展示名：去空白；空/unknown 等占位值为 nil
@property (nonatomic, readonly, nullable) NSString *displayDeveloperName;
/// 真实 Bundle ID：占位标识（local.owner/repo 等含斜杠、非真实 ID）、
/// 空或含非法字符时为 nil，绝不把占位标识当真实 Bundle ID 展示/复制
@property (nonatomic, readonly, nullable) NSString *realBundleIdentifier;
/// bundleIdentifier 是否为按仓库生成的占位标识（local.* 或含斜杠）
@property (nonatomic, readonly) BOOL hasPlaceholderBundleIdentifier;
/// 仓库标识 owner/repo：优先从占位标识解析，其次从 GitHub 仓库
/// sourceURL 解析；解析不出为 nil
@property (nonatomic, readonly, nullable) NSString *repositoryIdentifier;
/// 是否为 Alxa 本体（收录 iLuxb/Alxa 或真实 Bundle ID 命中）：
/// 我的源生成排序/精选置顶、源头像回退都以它为准
@property (nonatomic, readonly) BOOL isAltBridgeApp;
@property (nonatomic, copy, nullable) NSString *sourceURL;
/// 无可用版本时的原因（源 JSON 的 _emptyReason，如仓库无 Release/IPA）；有版本时通常为 nil
@property (nonatomic, copy, nullable) NSString *emptyReason;
/// appPermissions 原始结构（entitlements/privacy）；未声明为 nil
@property (nonatomic, copy, nullable) NSDictionary *appPermissions;
/// 是否声明了权限（entitlements 或 privacy 非空）；空结构算未声明
@property (nonatomic, readonly) BOOL hasDeclaredPermissions;
/// 保持源内顺序：订阅源以源作者排的顺序为准，第一个即最新版，不按日期重排。
/// 本地仓库生成的版本在生成时已是新→旧（见 ABLocalPublish 发布排序）。
@property (nonatomic, strong) NSArray<ABAppVersion *> *versions;
/// 预览图（screenshots 三形态与 screenshotURLs 合并去重，保留宽高）
@property (nonatomic, strong) NSArray<ABScreenshot *> *screenshots;
/// 兼容旧调用方的纯链接列表（由 screenshots 派生）
@property (nonatomic, readonly) NSArray<NSString *> *screenshotURLs;
@property (nonatomic, assign) ABAppOrigin origin;
/// 所属订阅源地址/源名（订阅源应用才有；添加精选引用以此为准）
@property (nonatomic, copy, nullable) NSString *feedURL;
@property (nonatomic, copy, nullable) NSString *feedName;
/// 来源标注用的源头像链接（列表行 meta 行末尾小圆图）：
/// 订阅源走源头像回退链、精选走原源头像、我的源仓库应用为
/// 自定义源图标或 Alxa 图标。仅展示，不进发布 JSON。
@property (nonatomic, copy, nullable) NSString *sourceIconURL;
/// 是否为「精选自其他源」引用解析出的应用（已并入我的源）
@property (nonatomic, assign) BOOL isCurated;
/// 精选引用的原源地址/源名（isCurated 时有值，来源标注用原源名）
@property (nonatomic, copy, nullable) NSString *curatedFeedURL;
@property (nonatomic, copy, nullable) NSString *curatedFeedName;
/// 原源不可用（取消订阅/拉取失败/应用已下架），当前数据来自最后快照
@property (nonatomic, assign) BOOL curatedUnavailable;
/// 精选引用标识：真实 Bundle ID 优先，其次原始 bundleIdentifier，
/// 都没有用归一化名称兜底（name:xxx）
@property (nonatomic, readonly) NSString *curatedIdentity;
/// 完整字段序列化（快照存储/发布合并共用口径：图标/截图双写/版本/权限）
- (NSDictionary *)dictionaryRepresentation;
+ (instancetype)appWithDictionary:(NSDictionary *)dict;
@property (nonatomic, readonly, nullable) ABAppVersion *latestVersion;
@end


NS_ASSUME_NONNULL_END
