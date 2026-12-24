#import <Foundation/Foundation.h>
#import "ABModels.h"
NS_ASSUME_NONNULL_BEGIN
/// 一个订阅的源：源 JSON 的 About 字段 + 该源的应用（保持源内顺序）
@interface ABFeedGroup : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy, nullable) NSString *iconURL;
@property (nonatomic, copy, nullable) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *sourceDescription;
@property (nonatomic, copy, nullable) NSString *website;
@property (nonatomic, copy, nullable) NSString *headerURL;
@property (nonatomic, copy, nullable) NSString *tintColor;
/// featuredApps 原始顺序（Bundle ID 列表）
@property (nonatomic, strong) NSArray<NSString *> *featuredBundleIdentifiers;
@property (nonatomic, strong) NSArray<ABSourceApp *> *apps;
/// 源动态（news 解析后按日期新→旧，无日期保持源内顺序在后）
@property (nonatomic, strong) NSArray<ABSourceNews *> *news;
/// 是否 Alxa 官方源
@property (nonatomic, readonly) BOOL isOfficialSource;
/// 显示名：用户备注优先，无备注为源原名 name
@property (nonatomic, readonly, nullable) NSString *displayName;
/// 源头像回退链：官方源恒 Alxa 图标 → 源 iconURL →
/// Alxa 应用图标（在源里时永远优先）→ 首个有图标的应用。
/// 都没有返回 nil（展示层首字母占位）。
@property (nonatomic, readonly, nullable) NSString *displayIconURL;
/// featuredApps 按源内声明顺序解析出的应用（不存在的跳过、去重）
@property (nonatomic, readonly) NSArray<ABSourceApp *> *resolvedFeaturedApps;
/// 复制一份（应用列表可替换），About 字段全保留
- (instancetype)copyWithApps:(NSArray<ABSourceApp *> *)apps;
@end

/// stale-while-revalidate 新鲜窗：缓存数据时间距今在此时间内视为新鲜，
/// 直接用缓存不后台刷；超过则先显缓存、再后台网络刷新。页面回前台的
/// 自动刷新门槛与此一致，共用同一常量避免两处口径漂移。
extern NSTimeInterval const ABLocalSourceFreshInterval;

/// 带状态拉取的回调阶段
typedef NS_ENUM(NSInteger, ABLocalSourceFetchState) {
    /// 缓存数据（新鲜缓存时 isFinal=YES 且只有这一次回调；
    /// 过期缓存时 isFinal=NO，之后必有一次 final 回调）
    ABLocalSourceFetchStateCached = 0,
    /// 网络新数据（final；force/无缓存时只有这一次回调）
    ABLocalSourceFetchStateFresh,
    /// 后台刷新全部失败（final）：repoApps/feedGroups 是缓存数据重复，
    /// 调用方应保留现有界面不清空，只处理 failures/error 与数据时间
    ABLocalSourceFetchStateRevalidateFailed,
};

/// 本地模式：直连 GitHub Release + 订阅 AltStore 源，本地拼出应用列表。
/// 结果缓存到 Application Support/Alxa/local-cache.json，缓存时间取
/// 文件修改时间（只在全部成功时写入/续期）。读缓存/解析在后台队列，
/// 所有 completion 均在主线程回调。
/// 同一在途拉取会被合并共享：force 请求可加入在途 force 请求，
/// 非 force 请求可加入任意在途请求，多个 completion 一起回调；
/// 加入已先行回调过缓存的在途请求时，会先补发一次缓存回调。
@interface ABLocalSource : NSObject
/// 源 JSON -> ABFeedGroup（About 字段/精选/应用保序解析的唯一入口，
/// 商店拉取、源管理、推荐源、订阅详情共用）；json 非字典返回 nil
+ (nullable ABFeedGroup *)feedGroupFromJSON:(id)json url:(NSString *)url;
/// 按 feed 分组返回：我的源应用（收录仓库）+ 每个订阅源一组（顺序同订阅顺序，origin 已标记），
/// 并返回部分失败名单（全部成功/缓存命中时为空数组）。
/// 仓库失败格式「仓库 owner/repo：原因」，订阅源失败格式「订阅源 <url>：原因」。
/// 只要有任何失败就不写缓存（也不续期缓存时间）；全部失败且无应用时
/// error 非空，failures 仍传名单。仓库 Release 默认过滤 draft 与
/// prerelease；无可用版本（只有预发布版/正式版无 IPA/还没有 Release）
/// 时仍返回该应用（versions 为空、emptyReason 说明原因），不计入 failures。
/// 旧接口兼容语义：只回调一次 final 结果（过期缓存的先行回调不透传，
/// 等后台刷新完成才回调；后台全部失败时回调缓存数据 + failures/error）。
/// 发布等需要确定结果的调用方继续用这个接口，force 语义不变。
+ (void)fetchGroupedForceRefresh:(BOOL)force
                      completion:(void (^)(NSArray<ABSourceApp *> *repoApps,
                                           NSArray<ABFeedGroup *> *feedGroups,
                                           NSArray<NSString *> *failures,
                                           NSError *_Nullable error))completion;
/// stale-while-revalidate 接口（商店/源管理用）：
/// - force=YES：跳缓存拉网络，只回调一次 Fresh（final）。
/// - force=NO 且缓存新鲜（ABLocalSourceFreshInterval 内）：只回调一次
///   Cached（final），不发网络请求。
/// - force=NO 且缓存过期：先立即回调 Cached（isFinal=NO），再后台刷新，
///   必有第二次 final 回调：成功为 Fresh（数据与缓存相同也回调，
///   changed=NO，调用方可只更新数据时间不重载列表；缓存时间续期），
///   部分失败为 Fresh + failures（不写缓存），全部失败为
///   RevalidateFailed（数据为缓存重复，不清空、缓存保留）。
/// - force=NO 且无缓存：拉网络，只回调一次 Fresh（final）。
/// dataDate 为这批数据的时间：Cached/RevalidateFailed 是缓存时间，
/// Fresh 是本次拉取完成时间；全部失败且无缓存时为 nil。
/// changed 表示 Fresh 数据与缓存相比是否有变化（无缓存/force 为 YES，
/// Cached/RevalidateFailed 为 NO）。回调均在主线程。
/// 同上，另带进度回调（主线程）：completed/total 为已完成/总任务数
/// （每仓库、每订阅源各算一个），下拉刷新显示「正在更新 x/y」用。
+ (void)fetchGroupedForceRefresh:(BOOL)force
                        progress:(nullable void (^)(NSInteger completed,
                                                     NSInteger total))progress
                 stateCompletion:(void (^)(NSArray<ABSourceApp *> *repoApps,
                                           NSArray<ABFeedGroup *> *feedGroups,
                                           NSArray<NSString *> *failures,
                                           NSError *_Nullable error,
                                           ABLocalSourceFetchState state,
                                           NSDate *_Nullable dataDate,
                                           BOOL isFinal,
                                           BOOL changed))completion;
+ (void)fetchGroupedForceRefresh:(BOOL)force
                 stateCompletion:(void (^)(NSArray<ABSourceApp *> *repoApps,
                                           NSArray<ABFeedGroup *> *feedGroups,
                                           NSArray<NSString *> *failures,
                                           NSError *_Nullable error,
                                           ABLocalSourceFetchState state,
                                           NSDate *_Nullable dataDate,
                                           BOOL isFinal,
                                           BOOL changed))completion;
/// 冷启动同步快照：同步读缓存文件组装模型，商店页首帧立即渲染；
/// 无可用缓存返回 NO。缓存跨 App 版本保留（Application Support）。
+ (BOOL)loadCachedSnapshotRepoApps:(NSArray<ABSourceApp *> *_Nullable *_Nullable)outRepoApps
                        feedGroups:(NSArray<ABFeedGroup *> *_Nullable *_Nullable)outFeedGroups
                          dataDate:(NSDate *_Nullable *_Nullable)outDate;
/// 标记缓存过期（不删文件）并使在途拉取失效：下次拉取先显缓存
/// 再后台刷新；名单残留条目按当前名单过滤，不回显已删仓库/源。
+ (void)invalidateCache;

/// 验活仓库：GET 仓库信息，成功 error 为 nil，失败透传区分后的错误
/// （限额/无权限/不存在或私有等）。回调主线程。
+ (void)validateRepo:(NSString *)repo
          completion:(void (^)(NSError *_Nullable error))completion;
/// 验活订阅源：GET 源 JSON，必须是字典且 apps 为数组，否则报不是有效源；
/// 成功回源名称与应用数。回调主线程。
+ (void)validateFeed:(NSString *)feed
          completion:(void (^)(NSString *_Nullable name, NSInteger appCount,
                               NSError *_Nullable error))completion;
@end
NS_ASSUME_NONNULL_END
