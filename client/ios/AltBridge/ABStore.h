#import <Foundation/Foundation.h>
#import "ABModels.h"

NS_ASSUME_NONNULL_BEGIN

/// 本地存储：收录仓库/订阅源存 UserDefaults，Token 只存钥匙串。
/// localRepos/localFeeds 读写都做归一化去重（保持顺序），
/// 已有大小写/尾斜杠等重复数据在读取时自动合并并写回。
@interface ABStore : NSObject
+ (instancetype)shared;
/// 仓库名归一化：trim、去尾斜杠、lowercase。
/// 格式不是 owner/repo 时不丢数据，返回 trim+小写后的原样（仍可去重）；
/// 只有 nil/空串/纯空白返回 nil。格式校验由添加流程（parseRepoInput/验活）负责。
+ (nullable NSString *)normalizedRepo:(nullable NSString *)repo;
/// 订阅源地址归一化：scheme/host 小写、去默认端口（80/443）、
/// path 去尾斜杠、去掉 fragment，保留 path 大小写与 query。
/// 非 http/https、无 host 或解析不出返回 nil（这类旧数据读时会被丢弃）。
+ (nullable NSString *)normalizedFeedURL:(nullable NSString *)url;
/// 仓库改名回写：本地名单/精选引用里的旧 owner/repo 换成新名并去重
/// （API 301 重定向或 full_name 不一致时调用，通用改名处理）
- (void)noteRepoRenamedFrom:(NSString *)oldRepo to:(NSString *)newRepo;
@property (nonatomic, copy) NSArray<NSString *> *localRepos;
@property (nonatomic, copy) NSArray<NSString *> *localFeeds;
/// 已停用的订阅源（归一化地址集）：停用不删订阅，商店不显示/不拉取
@property (nonatomic, copy) NSArray<NSString *> *disabledFeeds;
- (BOOL)isFeedDisabled:(nullable NSString *)feed;
- (void)setFeed:(NSString *)feed disabled:(BOOL)disabled;
/// 订阅源备注名（归一化地址 -> 备注）：有备注全处显示备注，
/// 无备注显示源原名；备注只存本地，不进发布 JSON。取消订阅时清除。
- (nullable NSString *)remarkForFeed:(nullable NSString *)feed;
/// 设置/清除备注（nil/空白为清除，恢复原名显示）
- (void)setRemark:(nullable NSString *)remark forFeed:(NSString *)feed;
/// 显示名：备注优先，其次原名
- (nullable NSString *)displayNameForFeed:(nullable NSString *)feed
                             originalName:(nullable NSString *)originalName;
/// 源健康记录（持久化，杀进程/重启后源管理仍能看到上次同步状态）：
/// 键为 @"feed:<归一化源地址>" / @"repo:<归一化仓库>"，值为字典
/// {attemptAt: 上次尝试同步时间戳, successAt: 上次成功同步时间戳,
///  failure: 最近失败原因（成功后移除）, appCount: 上次成功时应用数}。
/// 只记录当前名单内的源；取消订阅/删仓库时对应记录一并清除，
/// 重新添加不残留旧的坏源标记。
@property (nonatomic, readonly) NSDictionary<NSString *, NSDictionary *> *sourceHealth;
- (nullable NSDictionary *)healthForFeed:(nullable NSString *)feed;
- (nullable NSDictionary *)healthForRepo:(nullable NSString *)repo;
/// 批量合并健康记录（一次刷新只写一次存储）：updates 键同上，
/// 值里 attemptAt 必填；successAt/appCount 有才覆盖旧值，
/// failure 为字符串记失败、为 NSNull 清除失败（本次成功）。
- (void)updateSourceHealth:(NSDictionary<NSString *, NSDictionary *> *)updates;
/// 精选引用（其他源应用加进我的源）：每项 {feedURL, identity, name,
/// feedName, snapshot}，引用跟随原源更新，snapshot 为最后一次完整数据兜底。
/// 读写归一化去重（feedURL 归一化 + identity 小写），保持添加顺序。
@property (nonatomic, copy) NSArray<NSDictionary *> *curatedRefs;
/// 某应用是否已精选（按原源地址 + 标识匹配）
- (BOOL)isCuratedApp:(ABSourceApp *)app feedURL:(nullable NSString *)feedURL;
/// 添加精选引用；已存在返回 NO。feedURL 无效返回 NO。
- (BOOL)addCuratedApp:(ABSourceApp *)app
              feedURL:(NSString *)feedURL
             feedName:(nullable NSString *)feedName;
/// 移除精选引用；不存在返回 NO
- (BOOL)removeCuratedApp:(ABSourceApp *)app feedURL:(nullable NSString *)feedURL;
- (BOOL)removeCuratedRef:(NSDictionary *)ref;
/// 资产变体锁定：键为仓库标识/bundleId 小写，值为 glob pattern
/// （数字段已换 *，如 App-*-unsigned.ipa）；nil 表示自动选择。
+ (nullable NSString *)assetPatternForKey:(nullable NSString *)key;
+ (void)setAssetPattern:(nullable NSString *)pattern forKey:(nullable NSString *)key;
/// 由资产名派生 pattern：连续数字段换成 *
+ (NSString *)derivedAssetPatternForName:(NSString *)name;
/// glob 匹配（* 通配，大小写不敏感）
+ (BOOL)assetPattern:(NSString *)pattern matchesName:(NSString *)name;
@property (nonatomic, copy, nullable) NSString *githubToken;
/// 发布 Token（独立于拉取用 Token），只存钥匙串
@property (nonatomic, copy, nullable) NSString *publishToken;
/// 保存/清除 GitHub Token（传 nil 或空串为清除），返回是否成功；失败时旧值保持不变
- (BOOL)saveGithubToken:(nullable NSString *)token;
/// 保存/清除发布 Token（传 nil 或空串为清除），返回是否成功；失败时旧值保持不变
- (BOOL)savePublishToken:(nullable NSString *)token;
@end

NS_ASSUME_NONNULL_END
