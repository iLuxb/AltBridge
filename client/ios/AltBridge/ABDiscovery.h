#import <UIKit/UIKit.h>
NS_ASSUME_NONNULL_BEGIN
/// 发现层：远程推荐（recommendations.json / featured-sources.json，
/// 放 Alxa 仓库，改 JSON 即更新不用发版）+ GitHub 全局搜索
/// （只显示验证过 Release 带 IPA 的项目）。
/// 远程配置拉取后缓存到 Application Support（24 小时新鲜窗），
/// 失败/无缓存回退内置推荐源，热门池为空时发现页只显示推荐源。
@interface ABDiscovery : NSObject
/// 内置推荐源（远程 featured-sources 的回退，官方源第一）
+ (NSArray<NSDictionary *> *)builtinFeaturedSources;
/// 当前推荐源：远程缓存优先（校验通过才用），否则内置
+ (NSArray<NSDictionary *> *)featuredSources;
/// 当前热门精选池（远程缓存；无缓存为空数组）
+ (NSArray<NSDictionary *> *)recommendations;
/// 拉远程配置（新鲜窗内直接回调缓存；force 跳过）。
/// completion 主线程：recommendations/featuredSources 为最新可用数据
/// （拉取失败时为缓存或内置回退），errorMessage 仅在无任何可用
/// 远程数据且拉取失败时非空。
+ (void)fetchRemoteConfigForce:(BOOL)force
                    completion:(void (^)(NSArray<NSDictionary *> *recommendations,
                                         NSArray<NSDictionary *> *featuredSources,
                                         NSString *_Nullable errorMessage))completion;
/// GitHub 全局搜索：候选逐个验 Release 是否带 .ipa 资产，
/// 只回验证通过的（上限 10）。验证结果缓存 7 天省额度。
/// completion 主线程；限流/失败时 items 为空、errorMessage 说明
/// 恢复时间与填 Token 建议。
+ (void)searchGitHub:(NSString *)query
          completion:(void (^)(NSArray<NSDictionary *> *items,
                               NSString *_Nullable errorMessage))completion;
/// 一键加入我的源（仓库收录）：已加入返回 NO；成功失效缓存
+ (BOOL)addRepoToMySource:(NSString *)repo;
+ (BOOL)isRepoInMySource:(NSString *)repo;
/// 发现屏蔽名单：屏蔽的仓库不再出现在热门精选与 GitHub 搜索结果
+ (NSArray<NSString *> *)blockedRepos;
+ (BOOL)isBlockedRepo:(NSString *)repo;
+ (void)blockRepo:(NSString *)repo;
+ (void)unblockRepo:(NSString *)repo;
/// 一键订阅源：已订阅返回 NO；成功失效缓存
+ (BOOL)subscribeSourceURL:(NSString *)url;
+ (BOOL)isSourceSubscribed:(NSString *)url;
@end

/// 发现页：热门精选（换一批不重复）+ 推荐源（远程/内置），
/// 结果一键加入我的源 / 订阅。商店「…」菜单入口。
@interface ABDiscoveryViewController : UITableViewController
@end
NS_ASSUME_NONNULL_END
