#import <UIKit/UIKit.h>
#import "ABModels.h"
#import "ABTheme.h"

NS_ASSUME_NONNULL_BEGIN

/// Alxa 官方源地址（内置推荐源第一位）
extern NSString *const ABOfficialSourceURL;

/// 应用展示文案的唯一来源：列表行 / 最近更新卡片 / 详情 hero 共用，
/// 避免三处副标题、版本行各写一份逻辑。
@interface ABAppPresentation : NSObject
/// 统一副标题：真实功能副标题优先；「应用名…」「by 作者」「与开发者相同」
/// 这类冗余副标题回退开发者名；都没有返回 nil。
+ (nullable NSString *)displaySubtitleForApp:(ABSourceApp *)app;
/// 相对日期：未来日期显示「即将 · 日期」，不显示「刚刚」；过去走 ABTheme。
+ (NSString *)relativeDateTextForDate:(nullable NSDate *)date;
/// 紧凑相对时间（25分前/2小时前）：列表/卡片 meta 行用，保源名完整
+ (NSString *)compactRelativeDateTextForDate:(nullable NSDate *)date;
/// 紧凑大小（5.8MB/128MB，大数值省小数）：meta 行用
+ (nullable NSString *)compactBytesText:(long long)bytes;
/// 版本行：v版本 · 日期 · 来源（originText 非空时）· 大小，缺项自动省略。
+ (nullable NSString *)metaTextForApp:(ABSourceApp *)app
                           originText:(nullable NSString *)originText;
/// 通用来源名：我的源 / 订阅的源；origin 未知返回 nil。
+ (nullable NSString *)genericOriginTextForApp:(ABSourceApp *)app;
/// 详情来源显示名：具体源名优先（去空白、旧术语归一为我的源/订阅的源），
/// 无具体源名时按 origin 显示我的源/订阅的源，仍未知返回 nil（显示「—」）。
+ (nullable NSString *)displaySourceNameForApp:(ABSourceApp *)app
                                 preferredName:(nullable NSString *)preferredName;
/// sourceURL 是否为可打开的 http/https 链接（有 host）；无效不展示入口。
+ (BOOL)isValidSourceURLString:(nullable NSString *)urlString;
/// sourceURL 是否指向 GitHub 仓库（github.com/owner/repo 形态）。
+ (BOOL)isGitHubRepositoryURLString:(nullable NSString *)urlString;
/// 来源链接行/菜单文案：GitHub 仓库为「在 GitHub 查看仓库」，
/// 其余链接为「查看来源链接」，不把普通链接误标成 GitHub。
+ (NSString *)sourceLinkTitleForURLString:(nullable NSString *)urlString;
@end

/// 「获取」菜单的唯一来源：列表行 / 卡片 / 详情（及订阅源详情）共用，
/// 动作恒为导入 LCSign / 分享 IPA / 复制下载链接 / 在浏览器中打开。
@interface ABAppGetActions : NSObject
/// 立即把下载 URL 传给 LCSign 跳转（LCSign 自行下载，不先本地下载）
+ (void)importToLCSignApp:(ABSourceApp *)app
                  version:(ABAppVersion *)version
       fromViewController:(UIViewController *)viewController;
/// 点「获取」弹的 actionSheet（短文案，标题应用名、副标题版本·大小）。
+ (void)presentForApp:(ABSourceApp *)app
              version:(ABAppVersion *)version
   fromViewController:(UIViewController *)viewController;
/// 版本回退用：olderVersion=YES 时标题/副标题明确标注旧版与最新版，
/// 不把获取旧版误写成「更新到旧版」；动作与普通获取菜单一致。
+ (void)presentForApp:(ABSourceApp *)app
              version:(ABAppVersion *)version
         olderVersion:(BOOL)olderVersion
   fromViewController:(UIViewController *)viewController;
/// 长按 context menu / 按钮长按菜单用的同一组动作（带 SF Symbol）。
+ (NSArray<UIAction *> *)contextMenuActionsForApp:(ABSourceApp *)app
                                          version:(ABAppVersion *)version
                               fromViewController:(UIViewController *)viewController;
@end

/// 「添加到我的源」智能识别开关：详情按钮/长按菜单/批量添加共用同一逻辑。
/// 加入时自动分流：应用带 GitHub 仓库地址（sourceURL 为
/// github.com/owner/repo 或占位标识 local.owner/repo）→ 验活后转仓库
/// 收录（等同手动添加仓库）；验活失败回退精选引用不丢应用。
/// 无仓库、只有外部源 JSON → 精选引用跟随原源更新。
/// 已加入判断覆盖两种形态（仓库已收录或已精选都算已加入），
/// 移除时移除对应形态（两种都在则都移除）。
@interface ABCuratedActions : NSObject
/// 能否加入/移除：有原源地址（可精选）或有仓库地址（可转收录）
+ (BOOL)canCurateApp:(ABSourceApp *)app;
/// 是否展示加入/已加入动作（按入口）：应用实际来源为我的源时不展示
/// （详情只留获取、长按菜单不出现该项，移除去源管理做，避免重复
/// 信息与误触删除）；从其他源进来才展示（未加入显示加入、已加入
/// 显示已加入）。全部/搜索视图按应用实际来源（origin）判断。
+ (BOOL)shouldShowJoinActionForApp:(ABSourceApp *)app;
/// 是否已在我的源（仓库收录或精选引用任一形态）
+ (BOOL)isInMySourceApp:(ABSourceApp *)app;
/// 切换加入状态：智能分流添加/移除对应形态、失效缓存、toast 反馈；
/// onChange 在主线程回调（仓库验活为异步，回调在结果确定后）
+ (void)toggleApp:(ABSourceApp *)app
    fromViewController:(UIViewController *)viewController
              onChange:(nullable void (^)(void))onChange;
/// 批量加入（智能分流同上，仓库验活并发上限 4）；completion 主线程回调：
/// repoCount 转仓库收录数、curatedCount 精选引用数（含验活失败回退）、
/// existingCount 已存在跳过数。feedURL/feedName 为应用所属原源。
+ (void)addApps:(NSArray<ABSourceApp *> *)apps
        feedURL:(nullable NSString *)feedURL
       feedName:(nullable NSString *)feedName
     completion:(void (^)(NSInteger repoCount, NSInteger curatedCount,
                          NSInteger existingCount))completion;
/// 一次性自动迁移：现有精选引用中能识别仓库的（尤其引用官方源的）
/// 验活后转仓库收录并删精选引用，迁移成功 toast 告知数量；
/// 验活失败保留引用，下次启动重试。幂等：已迁移的不再出现。
+ (void)migrateCuratedRefsInView:(nullable UIView *)view;
/// 长按菜单动作（已添加显示「已在我的源」勾选态，点按移除带确认）；
/// 不可加入或应用实际来源为我的源时返回 nil
+ (nullable UIAction *)menuActionForApp:(ABSourceApp *)app
                     fromViewController:(UIViewController *)viewController
                               onChange:(nullable void (^)(void))onChange;
@end

/// 订阅源备注变更通知（商店胶囊/源管理据此刷新显示名）
extern NSNotificationName const ABFeedRemarkDidChangeNotification;

/// 订阅源备注名编辑：源管理左滑与源详情共用同一弹窗。
/// 有备注全处显示备注，无备注显示原名；清空恢复原名。
@interface ABFeedRemark : NSObject
+ (void)editFeed:(NSString *)feedURL
    originalName:(nullable NSString *)originalName
fromViewController:(UIViewController *)viewController
        onChange:(nullable void (^)(void))onChange;
@end

/// 收藏变更通知（商店胶囊/筛选据此刷新）
extern NSNotificationName const ABFavoritesDidChangeNotification;

/// 收藏：与更新监控同一标识口径（真实 Bundle ID / repo: / name:），
/// 本地持久化并存应用快照——源被取消订阅后收藏仍可打开。
/// 商店胶囊「收藏」筛选只在有收藏时出现，不新增页面。
@interface ABFavorites : NSObject
+ (BOOL)isFavoriteApp:(ABSourceApp *)app;
/// 切换收藏，返回切换后是否已收藏；无标识返回 NO 不写入
+ (BOOL)toggleApp:(ABSourceApp *)app;
+ (NSInteger)count;
/// 收藏标识（按收藏时间新→旧）
+ (NSArray<NSString *> *)orderedIdentities;
/// 快照还原的应用（源中已找不到时用）；无快照返回 nil
+ (nullable ABSourceApp *)snapshotAppForIdentity:(NSString *)identity;
/// 长按菜单动作（收藏/取消收藏，带星标）；无标识返回 nil。
/// onChange 在切换后主线程回调。
+ (nullable UIAction *)menuActionForApp:(ABSourceApp *)app
                     fromViewController:(UIViewController *)viewController
                               onChange:(nullable void (^)(void))onChange;
/// 全部收藏记录（备份导出用）/ 恢复（备份导入，整体替换）
+ (NSArray<NSDictionary *> *)allRecords;
+ (void)restoreRecords:(NSArray<NSDictionary *> *)records;
@end

/// App Store 式获取按钮：下载中变环形进度+中心停止方块，点按取消；
/// 状态按下载链接全局同步，列表/卡片/详情同一应用同时更新。
@interface ABGetButton : UIButton
@property (nonatomic, copy, nullable) NSString *downloadKey;
@property (nonatomic, copy, nullable) NSString *appName;
@property (nonatomic, readonly) BOOL isDownloading;
/// 已监控且有新版：按钮文案「获取」→「更新」，动线不再困惑
@property (nonatomic, assign) BOOL updateAvailable;
+ (instancetype)buttonWithConfiguration:(UIButtonConfiguration *)configuration
                          primaryAction:(nullable UIAction *)primaryAction;
@end

/// 应用列表行：图标 + 名称 + 副标题 + 版本/日期/来源/大小（两行紧凑呈现）
@interface ABAppCell : UITableViewCell
@property (nonatomic, copy, nullable) void (^onGet)(void);
- (void)configureWithApp:(ABSourceApp *)app;
/// showOrigin: 版本行标通用来源「我的源 / 订阅的源」
- (void)configureWithApp:(ABSourceApp *)app showOrigin:(BOOL)showOrigin;
/// originText: meta 行末尾标来源（源小头像 app.sourceIconURL + 源名）；
/// nil = 不标来源。meta 行放不下时优先截断来源名，
/// 版本/时间/大小与获取按钮完整不挤压。
- (void)configureWithApp:(ABSourceApp *)app originText:(nullable NSString *)originText;
@end

/// 仓库行：应用图标 + 名称 + 副标题 + 仓库/版本或状态行
@interface ABRepoCell : UITableViewCell
/// hidden 为旧签名兼容参数，已无隐藏徽标，传入值不影响呈现
- (void)configureWithRepo:(NSString *)repo hidden:(BOOL)hidden;
- (void)configureWithRepo:(NSString *)repo hidden:(BOOL)hidden app:(nullable ABSourceApp *)app;
/// status nil = 正常（显示仓库 · 版本）；非 nil 时状态文案替代版本行：
/// 以「拉取失败」开头显示红色，其余（如暂无 Release 原因）显示橙色。
- (void)configureWithRepo:(NSString *)repo
                      app:(nullable ABSourceApp *)app
                   status:(nullable NSString *)status;
/// health 为源健康文案（上次同步/应用数），显示在状态行下方一行；
/// healthFailed 时整行状态红色，坏源一眼可见。nil 时不占行。
- (void)configureWithRepo:(NSString *)repo
                      app:(nullable ABSourceApp *)app
                   status:(nullable NSString *)status
                   health:(nullable NSString *)health
             healthFailed:(BOOL)healthFailed;
@end

/// 带 SF Symbol 彩色底的设置行内容配置
@interface ABCells : NSObject
+ (UIListContentConfiguration *)contentWithTitle:(NSString *)title
                                       subtitle:(nullable NSString *)subtitle
                                         symbol:(NSString *)symbol
                                          color:(UIColor *)color;
+ (UITableViewCell *)valueCellWithTitle:(NSString *)title
                                  value:(nullable NSString *)value
                                 symbol:(NSString *)symbol
                                  color:(UIColor *)color
                             disclosure:(BOOL)disclosure;
@end

/// LCSign 一键导入（loadcontroller://import）
@interface ABLCSign : NSObject
/// url: IPA 直链；name: 保存文件名；sha256: 64 位 hex（可空，空则不带校验参数）
/// 返回 NO 表示没检测到 LCSign（调用方提示用户）
+ (BOOL)importURL:(NSString *)url name:(nullable NSString *)name sha256:(nullable NSString *)sha256;
/// 导入前选链接：镜像开启且链接可代理时弹选择（镜像地址/原始链接），
/// 否则直接用原始链接导入不弹。onImport 在真正导入前回调（记录获取等），
/// completion(ok) 仅在实际尝试导入后回调，用户取消选择不回调。
+ (void)presentImportChoiceFromViewController:(UIViewController *)viewController
                                  originalURL:(NSString *)originalURL
                                         name:(nullable NSString *)name
                                       sha256:(nullable NSString *)sha256
                                     onImport:(nullable void (^)(void))onImport
                                   completion:(void (^)(BOOL ok))completion;
@end

@class ABDownloadedIPA;

/// 下载 IPA 落入本地下载库（Documents/Downloads）后弹系统分享；
/// 库里已有同内容时直接分享库内文件，不重复下载。
@interface ABIPAShare : NSObject
/// 暂停指定下载（保存 resumeData，可断点续传）
+ (void)cancelDownloadForKey:(nullable NSString *)key;
/// 启动时预热后台下载会话（重连杀进程前未完成任务）
+ (void)warmUpDownloads;
+ (void)handleBackgroundSessionEventsWithCompletion:(void (^)(void))completion;
/// 未完成下载记录（暂停/失败/进行中）：key/appName/fileName/version/progress/running
+ (NSArray<NSDictionary *> *)incompleteDownloads;
+ (void)resumeDownloadForKey:(NSString *)key
          fromViewController:(UIViewController *)vc;
+ (void)deleteIncompleteDownloadForKey:(NSString *)key;
/// 批量操作未完成下载
+ (void)pauseAllDownloads;
+ (void)resumeAllDownloadsFromViewController:(UIViewController *)vc;
+ (void)deleteAllIncompleteDownloads;
/// 下载中/已暂停时切换加速节点（prefix=nil 为直连原始链接），
/// 以 resumeData 续传不清零；链接非 GitHub 系返回 NO
+ (BOOL)switchDownloadForKey:(NSString *)key
                    toPrefix:(nullable NSString *)prefix;
+ (void)shareFrom:(UIViewController *)vc url:(NSString *)url name:(nullable NSString *)name;
/// 镜像下载失败自动回退直连（fallbackURL 与 url 不同时生效）
+ (void)shareFrom:(UIViewController *)vc
              url:(NSString *)url
      fallbackURL:(nullable NSString *)fallbackURL
             name:(nullable NSString *)name;
/// 完整版：带 SHA256 校验（源里有 digest 时）与应用名/版本记录；
/// shareAfterDownload=NO 时只下载到本地不弹分享
+ (void)downloadFrom:(UIViewController *)vc
                 url:(NSString *)url
         fallbackURL:(nullable NSString *)fallbackURL
                name:(nullable NSString *)name
              sha256:(nullable NSString *)sha256
             appName:(nullable NSString *)appName
             version:(nullable NSString *)version
   shareAfterDownload:(BOOL)shareAfterDownload;
/// 下载落库后把结果交回调用方（自更新用：下载完自动弹分享/LCSign）；
/// completion 在主线程回调，成功 item 非空，失败 errorMessage 非空。
/// 镜像失败自动回退直连重试，completion 只回调最终结果一次。
+ (void)downloadFrom:(UIViewController *)vc
                 url:(NSString *)url
         fallbackURL:(nullable NSString *)fallbackURL
                name:(nullable NSString *)name
              sha256:(nullable NSString *)sha256
             appName:(nullable NSString *)appName
             version:(nullable NSString *)version
          completion:(void (^)(ABDownloadedIPA *_Nullable item,
                               NSString *_Nullable errorMessage))completion;
/// 静默版（自更新专用弹窗用）：不弹 toast，进度/失败/取消全由
/// 调用方在弹窗内呈现；completion 只回调最终结果一次。
+ (void)downloadFrom:(UIViewController *)vc
                 url:(NSString *)url
         fallbackURL:(nullable NSString *)fallbackURL
                name:(nullable NSString *)name
              sha256:(nullable NSString *)sha256
             appName:(nullable NSString *)appName
             version:(nullable NSString *)version
               quiet:(BOOL)quiet
          completion:(void (^)(ABDownloadedIPA *_Nullable item,
                               NSString *_Nullable errorMessage))completion;
@end

/// Alxa 自更新闭环：专用弹窗显示新版本号 + 更新内容，
/// 弹窗内下载（进度条可见、可取消）→ 下载完在弹窗内选
/// 导入 LCSign / 分享 IPA / 稍后，不混入普通下载流程找不到。
/// 自动弹窗保留「跳过此版本」；手动检查不受跳过影响。
@interface ABSelfUpdate : NSObject
/// 手动检查（我的页入口）：拉官方源找 Alxa 条目比版本；
/// 有新版弹下载确认，已最新/失败 toast 告知。
+ (void)checkManuallyFromViewController:(UIViewController *)viewController;
/// 自动检查（冷启动 + 每次回前台）：主动拉 GitHub 最新 Release
/// （官方源 CDN 缓存/商店缓存都可能滞后，不能只靠它们判断），
/// 有新版且未跳过、未在「稍后」冷却内才直接弹居中弹窗；
/// 两次自动检查至少间隔 5 分钟，无新版/失败静默不打扰。
+ (void)checkAutomaticallyFromViewController:(UIViewController *)viewController;
/// 已知新版条目时打开自更新专用弹窗（版本号/更新内容/下载进度/
/// 完成选方式全在弹窗内）。
+ (void)presentUpdateForApp:(ABSourceApp *)app
         fromViewController:(UIViewController *)viewController;
/// 自动弹窗版（回前台检查/商店刷新发现新版）：呈现前再查一次
/// 跳过/稍后冷却，等待宿主空闲期间用户已点过「稍后」就不重弹；
/// 手动点更新/检查更新走上面的普通版，不受冷却影响。
+ (void)presentAutomaticUpdateForApp:(ABSourceApp *)app
                  fromViewController:(UIViewController *)viewController;
/// 打开专用弹窗并直接开始下载（兼容旧入口）。
+ (void)downloadUpdateForApp:(ABSourceApp *)app
          fromViewController:(UIViewController *)viewController;
@end

/// 内置推荐源选择（商店空状态 / 源管理入口）
@interface ABRecommendedSourcesViewController : UITableViewController
@property (nonatomic, copy, nullable) void (^onSubscribed)(void);
/// 已订阅的源地址（判断已订阅状态）；nil = 当前订阅列表
@property (nonatomic, copy, nullable) NSArray<NSString *> *existingFeeds;
/// 设置后订阅结果交回调用方写入，不再直接写存储
@property (nonatomic, copy, nullable) void (^onSubscribeURLs)(NSArray<NSString *> *urls);
/// 标题后缀；nil = 默认标题
@property (nonatomic, copy, nullable) NSString *titleSuffix;
@end

/// 下拉刷新防误触：系统 UIRefreshControl 约拉 60pt 就触发 valueChanged，
/// 且触发后本次下拉不再重复触发——旧门控在触发瞬间判定 110pt，
/// 慢拉时必然不够并收起菊花，之后拉再满也不刷新（首页下拉失效根因）。
/// 新门控：记录本次拖动的最大下拉距离；valueChanged 时已拉满 110pt
/// 立即刷新，未拉满先挂起不收菊花，松手时再判定：拉满才刷新，
/// 不够收起菊花当没发生。全页面一致。
@interface ABPullRefreshGate : NSObject
+ (void)trackScrollView:(UIScrollView *)scrollView;
/// valueChanged 时调用：已拉满返回 YES 并标记已触发；未拉满返回 NO 且保留记录等松手
+ (BOOL)shouldTriggerNowForScrollView:(UIScrollView *)scrollView;
/// scrollViewDidEndDragging 时调用：挂起状态下拉满返回 YES；其余 NO 并清状态
+ (BOOL)endDraggingShouldTriggerForScrollView:(UIScrollView *)scrollView;
@end

NS_ASSUME_NONNULL_END
