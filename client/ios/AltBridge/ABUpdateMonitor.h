#import <UIKit/UIKit.h>
#import "ABModels.h"

@class ABFeedGroup;
NS_ASSUME_NONNULL_BEGIN

/// 更新监控（借鉴 Getipa 的获取记录推断）：iOS 沙盒读不到已装应用版本，
/// 靠「获取/导入/分享」时记录的版本推断，详情页可手动修正。
/// Alxa 本体用自身版本号，准确不推断。
@interface ABUpdateMonitor : NSObject
/// 记录一次获取（导入 LCSign/分享 IPA/复制链接/浏览器打开都算），
/// 自动纳入监控并更新已装版本；首次记录时申请通知授权。
+ (void)recordGetForApp:(ABSourceApp *)app version:(ABAppVersion *)version;
/// 是否已在监控（Alxa 本体恒为 YES）
+ (BOOL)isMonitoredApp:(ABSourceApp *)app;
/// 是否已暂停（暂停不提示、不计角标）
+ (BOOL)isPausedApp:(ABSourceApp *)app;
/// 推断的已装版本；未监控返回 nil。Alxa 返回自身版本。
+ (nullable NSString *)installedVersionForApp:(ABSourceApp *)app;
/// 是否有可更新版本（未暂停且最新版 > 已装版）
+ (BOOL)hasUpdateForApp:(ABSourceApp *)app;
/// 手动修正已装版本（同时纳入监控、解除暂停）
+ (void)setInstalledVersion:(NSString *)version forApp:(ABSourceApp *)app;
+ (void)setPaused:(BOOL)paused forApp:(ABSourceApp *)app;
/// 取消监控（Alxa 本体不可取消）
+ (void)removeApp:(ABSourceApp *)app;
/// 一批应用里可更新数量（按应用去重）
+ (NSInteger)updateCountInApps:(NSArray<ABSourceApp *> *)apps;
/// 发现新更新时发本地通知点名（同一应用同一版本只通知一次）；
/// 未授权则静默跳过。返回可更新数量。
+ (NSInteger)notifyUpdatesInApps:(NSArray<ABSourceApp *> *)apps;
/// 桌面图标角标与应用内可更新数统一口径同步（0 即清零）；
/// 打开应用时按缓存快照先同步，刷新完成后再按最新数据同步。
+ (void)syncDesktopBadgeCount:(NSInteger)count;
+ (void)syncDesktopBadgeWithCachedApps;
/// 源动态通知：notify=true 且首次见到的动态发本地通知点名；
/// 首次运行只登记现有动态不通知（避免升级后历史公告刷屏）。
+ (void)notifyNewsInFeedGroups:(NSArray<ABFeedGroup *> *)feedGroups;
/// 自更新弹窗：该版本是否已被用户跳过 / 标记跳过此版本
+ (BOOL)isSelfUpdateSkippedVersion:(NSString *)version;
+ (void)skipSelfUpdateVersion:(NSString *)version;
/// 自更新弹窗点「稍后」：该版本进入冷却（6 小时），冷却内回前台/
/// 商店刷新都不再自动弹；新版本不受旧冷却影响，手动检查不受影响
+ (BOOL)isSelfUpdateDeferredVersion:(NSString *)version;
+ (void)deferSelfUpdateVersion:(NSString *)version;
/// 通用仓库改名回写监控记录
+ (void)noteRepoRenamedFrom:(NSString *)oldRepo to:(NSString *)newRepo;
/// 全部监控记录（备份导出用）
+ (NSDictionary *)allRecords;
/// 恢复监控记录（备份导入用，整体替换）
+ (void)restoreRecords:(NSDictionary *)records;
/// 监控标识（列表页匹配应用用）；无标识返回 nil
+ (nullable NSString *)monitorIdentityForApp:(ABSourceApp *)app;
/// 监控总数（含 Alxa 本体）
+ (NSInteger)monitoredCount;
+ (void)setPaused:(BOOL)paused forIdentity:(NSString *)identity;
+ (void)removeIdentity:(NSString *)identity;
/// 版本比较：a > b 返回 NSOrderedDescending（数字段逐段比，忽略 v 前缀）
+ (NSComparisonResult)compareVersion:(NSString *)a toVersion:(NSString *)b;
@end

/// 更新监控列表页（我的 → 更新监控）
@interface ABUpdateMonitorViewController : UITableViewController
@end

NS_ASSUME_NONNULL_END
