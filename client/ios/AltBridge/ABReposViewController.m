#import <CoreImage/CoreImage.h>
#import "ABInbound.h"
#import "ABReposViewController.h"
#import "ABFormViewController.h"
#import "ABTheme.h"
#import "ABComponents.h"
#import "ABStore.h"
#import "ABLocalSource.h"
#import "ABAppDetailViewController.h"
#import "ABLocalPublish.h"
#import "ABMarkdown.h"

typedef NS_ENUM(NSInteger, ABSectionKind) {
    ABSectionMySources = 0, // 首页「我的源」：我的源大卡（造源）
    ABSectionSubscribed,    // 首页「订阅的源」：订阅的源紧凑行（逛源）
    ABSectionTools,         // 首页工具：导出（批量导入只在 + 菜单）
    ABSectionPublish,       // 我的源详情顶部：发布我的源入口
    ABSectionRepos,         // 我的源详情：收录的仓库列表
    ABSectionCurated,       // 我的源详情：精选自其他源（引用跟随原源更新）
};

/// 添加类型的选择页：卡片行列表
@interface ABAddChoiceViewController : UITableViewController
@property (nonatomic, copy) NSString *choiceTitle;
/// 每区 title / footer / choices（每项 title/subtitle/symbol/color/handler），
/// + 菜单与源管理两区对齐用
@property (nonatomic, strong, nullable) NSArray<NSDictionary *> *choiceSections;
@end

/// 订阅的源详情：源信息 + 应用预览 + 取消订阅
@interface ABFeedDetailViewController : UITableViewController
@property (nonatomic, copy) NSString *feedURL;
@property (nonatomic, copy) NSString *feedName;
/// 源 About 全字段（头图/副标题/描述/website/tint/精选）；无则详情页现拉
@property (nonatomic, strong, nullable) ABFeedGroup *group;
@property (nonatomic, copy, nullable) void (^onUnsubscribe)(void);
@end

/// UI 层字典/数组类型防御：外部/缓存字典值类型不对时按空处理
static NSString *ABReposString(id value) {
    return [value isKindOfClass:NSString.class] ? value : nil;
}
static NSDictionary *ABReposDict(id value) {
    return [value isKindOfClass:NSDictionary.class] ? value : @{};
}
static NSArray *ABReposArray(id value) {
    return [value isKindOfClass:NSArray.class] ? value : @[];
}

@interface ABReposViewController ()
/// 仓库 owner/repo（小写）-> 源里对应的应用（图标/名称/版本）
@property (nonatomic, strong, nullable) NSDictionary<NSString *, ABSourceApp *> *appsByRepo;
/// 最近一次拉取失败原因：小写仓库 -> 原因（行内显示，成功后清除）
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *repoFailures;
/// 最近一次拉取失败原因：归一化订阅的源地址 -> 原因
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *feedFailures;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *feedNames;
@property (nonatomic, strong) NSMutableSet<NSString *> *feedNameLoading;
@property (nonatomic, strong) NSArray<NSNumber *> *sectionKinds;
/// NO = 源管理首页（我的源 + 订阅的源）；YES = 我的源详情（只管仓库）
@property (nonatomic, assign) BOOL isDetail;
@property (nonatomic, assign) NSInteger repoAppCount;
/// 最近一次拉取解析出的精选应用（引用跟随/快照兜底后的结果）
@property (nonatomic, strong) NSArray<ABSourceApp *> *curatedApps;
@property (nonatomic, assign) BOOL repoAppsLoaded;
/// feed URL -> @{name, iconURL, count, apps}
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *feedMeta;
@property (nonatomic, assign) BOOL appearedOnce;
/// 拉取/保存代次：旧名单的拉取回调回来时直接丢弃，不覆盖新名单的数据
@property (nonatomic, assign) NSUInteger fetchGeneration;
@property (nonatomic, assign) BOOL hasCompletedLoad;
/// 最近一次删除/取消订阅的撤销快照（只保留最近一次，新的覆盖旧的）
@property (nonatomic, strong, nullable) NSDictionary *undoSnapshot;
@property (nonatomic, strong, nullable) UIView *undoBar;
@property (nonatomic, assign) NSUInteger undoToken;
/// 当前展示数据的时间（缓存时间/本次拉取完成时间），「更新于…」小字用
@property (nonatomic, strong, nullable) NSDate *lastDataDate;
/// 上次全部成功刷新的时间，回前台/回本页是否自动后台刷的门槛
@property (nonatomic, strong, nullable) NSDate *lastFullSuccessDate;
/// 最近一次发起拉取时间：自动刷新按尝试节流，部分失败不反复重拉
@property (nonatomic, strong, nullable) NSDate *lastRefreshAttemptDate;
@property (nonatomic, assign) BOOL isFetching;
@property (nonatomic, strong) UILabel *updatedLabel;
@property (nonatomic, strong) UIProgressView *refreshProgressView;
@property (nonatomic, assign) BOOL manualRefreshing;
@property (nonatomic, strong, nullable) NSTimer *updatedTimer;
/// 名单快照：回本页时名单已变（别页增删）则必须重拉，不受新鲜窗门槛限制
@property (nonatomic, copy, nullable) NSArray<NSString *> *lastLocalRepos;
@property (nonatomic, copy, nullable) NSArray<NSString *> *lastLocalFeeds;
@property (nonatomic, copy, nullable) NSArray<NSString *> *lastCuratedKeys;
- (instancetype)initWithDetailPage;
+ (NSString *)parseRepoInput:(NSString *)input;
/// 解析批量导入文本（去重），返回解析出的总项数
+ (NSInteger)parseImportText:(NSString *)text
                       repos:(NSMutableArray<NSString *> **)outRepos
                       feeds:(NSMutableArray<NSString *> **)outFeeds;
@end

@implementation ABReposViewController

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [ABTheme applyReadableWidthToTableView:self.tableView];
}

- (instancetype)init {
    // 内容列表与商店/详情同一语言：plain + systemBackground，
    // 分区标题是普通行随内容滚动（不吸顶），不再用 insetGrouped 灰卡
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _feedNames = [NSMutableDictionary dictionary];
        _feedNameLoading = [NSMutableSet set];
        _feedMeta = [NSMutableDictionary dictionary];
        _repoFailures = @{};
        _feedFailures = @{};
        _repoAppCount = -1;
        _curatedApps = @[];
        _sectionKinds = @[];
    }
    return self;
}

- (instancetype)initWithDetailPage {
    self = [self init];
    if (self) _isDetail = YES;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.isDetail ? @"我的源" : @"源管理";
    if (self.isDetail)
        self.navigationItem.largeTitleDisplayMode =
            UINavigationItemLargeTitleDisplayModeNever;
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorColor = UIColor.separatorColor;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72;
    [self.tableView registerClass:ABRepoCell.class forCellReuseIdentifier:@"repo"];
    [self.tableView registerClass:ABAppCell.class forCellReuseIdentifier:@"app"];

    UIBarButtonItem *add = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                             target:self action:@selector(addTapped)];
    self.navigationItem.rightBarButtonItems = @[add, self.editButtonItem];
    __weak typeof(self) weakSelf = self;
    [self ab_installHelpButtonWithTitle:weakSelf.isDetail ? @"我的源说明" : @"源管理说明"
                       sectionsProvider:^NSArray<NSDictionary *> *{
        return [weakSelf helpSections];
    }];

    UIRefreshControl *refresh = [UIRefreshControl new];
    [refresh addTarget:self action:@selector(pullToRefresh)
      forControlEvents:UIControlEventValueChanged];
    self.refreshControl = refresh;

    // 「更新于…」淡色小字：大标题下 tableHeaderView，随内容滚动不吸顶，
    // 高度恒定预留，数据时间到达时不跳版
    self.updatedLabel = [UILabel new];
    self.updatedLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    self.updatedLabel.adjustsFontForContentSizeCategory = YES;
    self.updatedLabel.textColor = ABTheme.secondaryTextColor;
    self.updatedLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.refreshProgressView = [[UIProgressView alloc]
        initWithProgressViewStyle:UIProgressViewStyleDefault];
        self.refreshProgressView.accessibilityLabel = @"刷新进度";
    
    self.refreshProgressView.progressTintColor = ABTheme.accentColor;
    self.refreshProgressView.hidden = YES;
    self.refreshProgressView.translatesAutoresizingMaskIntoConstraints = NO;
    [self updateUpdatedHeader];
    // 回前台自动后台刷新（距上次全部成功超过新鲜窗才刷，见 appDidBecomeActive）
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(appDidBecomeActive)
            name:UIApplicationDidBecomeActiveNotification object:nil];

    [self reloadData];
}

/// 「更新于…」header：宽度跟随表格，字号变化时重算高度
- (void)updateUpdatedHeader {
    if (!self.updatedLabel) return;
    CGFloat width = self.tableView.bounds.size.width;
    if (width <= 0) width = UIScreen.mainScreen.bounds.size.width;
    UIView *header = self.tableView.tableHeaderView;
    if (!header) {
        header = [UIView new];
        header.backgroundColor = UIColor.clearColor;
        [header addSubview:self.updatedLabel];
        [header addSubview:self.refreshProgressView];
        [NSLayoutConstraint activateConstraints:@[
            [self.updatedLabel.topAnchor constraintEqualToAnchor:header.topAnchor constant:4],
            [self.updatedLabel.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
            [self.updatedLabel.trailingAnchor constraintLessThanOrEqualToAnchor:header.trailingAnchor constant:-16],
            [self.refreshProgressView.topAnchor constraintEqualToAnchor:self.updatedLabel.bottomAnchor constant:6],
            [self.refreshProgressView.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
            [self.refreshProgressView.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16],
        ]];
    }
    CGFloat height = ceil([UIFont preferredFontForTextStyle:
        UIFontTextStyleCaption1
        compatibleWithTraitCollection:self.traitCollection].lineHeight) + 4
        + (self.manualRefreshing ? 12 : 0);
    header.frame = CGRectMake(0, 0, width, height);
    self.tableView.tableHeaderView = header;
}

- (void)updateUpdatedLabel {
    if (self.manualRefreshing) return; // 刷新中 header 显示进度文案
    self.updatedLabel.text = self.lastDataDate
        ? [NSString stringWithFormat:@"更新于%@",
              [ABTheme formatRelativeDate:self.lastDataDate]]
        : @"";
}

/// 数据是否已过新鲜窗（从未全部成功也算过期，需后台刷新重试）
- (BOOL)needsBackgroundRefresh {
    NSDate *recent = self.lastRefreshAttemptDate;
    if (self.lastFullSuccessDate &&
        (!recent || [self.lastFullSuccessDate compare:recent] == NSOrderedDescending))
        recent = self.lastFullSuccessDate;
    return !recent ||
        [NSDate.date timeIntervalSinceDate:recent] > ABLocalSourceFreshInterval;
}

/// 回前台：距上次全部成功刷新超过新鲜窗才自动后台刷新（先显现有数据，
/// 刷新后平滑更新）；在途拉取不重复发起
- (void)appDidBecomeActive {
    if (!self.isViewLoaded || self.isFetching) return;
    [self updateUpdatedLabel];
    if ([self needsBackgroundRefresh]) [self reloadData];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updateUpdatedLabel];
    // 在页时每分钟刷新「更新于…」文案，离开即停（见 viewWillDisappear）
    [self.updatedTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.updatedTimer = [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES
        block:^(NSTimer *timer) { [weakSelf updateUpdatedLabel]; }];
    // 回到本页时刷新计数与发布状态徽标；名单已变或数据已过新鲜窗才
    // 后台刷新（先显现有数据，SWR），新鲜期内只重排本页不重拉
    if (self.appearedOnce) {
        BOOL listChanged = self.lastLocalRepos &&
            (![ABStore.shared.localRepos isEqualToArray:self.lastLocalRepos] ||
             ![ABStore.shared.localFeeds isEqualToArray:self.lastLocalFeeds ?: @[]] ||
             ![[self curatedKeys] isEqualToArray:self.lastCuratedKeys ?: @[]]);
        if (listChanged || (!self.isFetching && [self needsBackgroundRefresh]))
            [self reloadData];
        else
            [self reloadTable];
    }
    self.appearedOnce = YES;
}

- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    // 旋转/分屏后「更新于…」header 宽度跟随表格
    UIView *header = self.tableView.tableHeaderView;
    CGFloat width = self.tableView.bounds.size.width;
    if (header && width > 0 && fabs(header.frame.size.width - width) > 0.5)
        [self updateUpdatedHeader];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    // AX 字号切换时「我的源」卡徽标排布变化，需要重建行
    if (self.isViewLoaded &&
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory]) {
        [self updateUpdatedHeader]; // 「更新于…」高度按新字号重算
        [self reloadTable];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.updatedTimer invalidate];
    self.updatedTimer = nil;
    // 真正离开本页（返回/关闭）时收起撤销条；切 tab 不收，回来还能撤销
    if (self.isMovingFromParentViewController || self.isBeingDismissed)
        [self dismissUndoBar];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_updatedTimer invalidate];
    [_undoBar removeFromSuperview];
}

#pragma mark - 数据

- (void)rebuildSections {
    if (self.isDetail) {
        NSMutableArray *kinds = [NSMutableArray arrayWithObjects:
            @(ABSectionPublish), @(ABSectionRepos), nil];
        // 精选分区有引用才出现，保持页面简洁
        if (ABStore.shared.curatedRefs.count > 0)
            [kinds addObject:@(ABSectionCurated)];
        self.sectionKinds = kinds;
    } else {
        self.sectionKinds = @[@(ABSectionMySources), @(ABSectionSubscribed),
                              @(ABSectionTools)];
    }
}

- (void)reloadTable {
    [self rebuildSections];
    // 后台刷新平滑更新：重载后恢复滚动位置（内容变短时钳制），
    // 不把用户正在看的位置弹回顶部
    CGPoint offset = self.tableView.contentOffset;
    [self.tableView reloadData];
    CGFloat minOffsetY = -self.tableView.adjustedContentInset.top;
    if (offset.y > minOffsetY + 0.5) {
        CGFloat maxOffsetY = MAX(minOffsetY,
            self.tableView.contentSize.height -
            self.tableView.bounds.size.height +
            self.tableView.adjustedContentInset.bottom);
        CGFloat offsetY = MIN(offset.y, maxOffsetY);
        if (fabs(offsetY - self.tableView.contentOffset.y) > 0.5)
            [self.tableView setContentOffset:CGPointMake(offset.x, offsetY)
                                    animated:NO];
    }
}

- (ABSectionKind)kindAtSection:(NSInteger)section {
    if (section < 0 || section >= (NSInteger)self.sectionKinds.count)
        return ABSectionTools;
    return (ABSectionKind)self.sectionKinds[section].integerValue;
}

/// 键统一小写仓库名，查找时也用小写（localRepos 本身已归一化小写）
+ (NSDictionary<NSString *, ABSourceApp *> *)appsByRepoFromApps:(NSArray<ABSourceApp *> *)apps {
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    for (ABSourceApp *app in apps) {
        if (app.isCurated) continue; // 精选应用不冒充仓库收录
        NSString *url = app.sourceURL ?: @"";
        NSRange range = [url rangeOfString:@"github.com/"
                                   options:NSCaseInsensitiveSearch];
        if (range.location == NSNotFound) continue;
        NSString *repo = [url substringFromIndex:range.location + range.length];
        repo = [repo componentsSeparatedByString:@"?"].firstObject;
        repo = [repo stringByTrimmingCharactersInSet:
                [NSCharacterSet characterSetWithCharactersInString:@"/"]];
        NSArray *parts = [repo componentsSeparatedByString:@"/"];
        if (parts.count >= 2) {
            NSString *key = [ABStore normalizedRepo:
                [NSString stringWithFormat:@"%@/%@", parts[0], parts[1]]];
            if (key.length > 0) map[key] = app;
        }
    }
    return map;
}

- (void)reloadData {
    [self reloadDataForce:NO];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    [ABPullRefreshGate trackScrollView:scrollView];
}

- (void)pullToRefresh {
    // 未拉满 110pt 先挂起不收菊花，松手时由 endDragging 判定
    if (![ABPullRefreshGate shouldTriggerNowForScrollView:self.tableView])
        return;
    [self doPullRefresh];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                  willDecelerate:(BOOL)decelerate {
    if ([ABPullRefreshGate endDraggingShouldTriggerForScrollView:scrollView]) {
        [self doPullRefresh];
    } else if (self.refreshControl.isRefreshing) {
        [self.refreshControl endRefreshing];
    }
}

- (void)doPullRefresh {
    [ABLocalSource invalidateCache];
    [self reloadDataForce:YES];
}

/// 行内重试：失效缓存后强制刷新本页（失败状态等结果回来再更新，不先闪掉）
- (void)retryFetch {
    [ABLocalSource invalidateCache];
    [self reloadDataForce:YES];
}

/// actionSheet 的 message 只放短句原因，长文案截断
+ (NSString *)shortReason:(NSString *)reason {
    if (reason.length <= 60) return reason;
    return [[reason substringToIndex:60] stringByAppendingString:@"…"];
}

- (NSArray<NSString *> *)curatedKeys {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSDictionary *ref in ABStore.shared.curatedRefs)
        [keys addObject:[NSString stringWithFormat:@"%@|%@",
            ref[@"feedURL"], ref[@"identity"]]];
    return keys;
}

- (void)reloadDataForce:(BOOL)force {
    // 先按已保存的清单呈现，再异步补应用计数与订阅的源信息。
    // 失败提示只在下拉强制刷新/首次加载时 toast，避免每次回本页都弹。
    self.lastLocalRepos = ABStore.shared.localRepos;
    self.lastLocalFeeds = ABStore.shared.localFeeds;
    self.lastCuratedKeys = [self curatedKeys];
    [self reloadTable];
    [self fetchFeedNamesForFeeds:ABStore.shared.localFeeds];
    [self fetchGroupedForce:force toastFailures:force || !self.hasCompletedLoad];
}

/// 失败名单 -> 短提示：只报数量 + 第一个名字
+ (NSString *)failureSummary:(NSArray<NSString *> *)failures {
    NSString *first = failures.firstObject ?: @"";
    for (NSString *prefix in @[@"仓库 ", @"订阅源 "]) {
        if ([first hasPrefix:prefix]) {
            first = [first substringFromIndex:prefix.length];
            break;
        }
    }
    first = [first componentsSeparatedByString:@"："].firstObject ?: first;
    NSURL *url = [NSURL URLWithString:first];
    if (url.host) first = url.host;
    if (first.length > 28) first = [[first substringToIndex:28] stringByAppendingString:@"…"];
    if (failures.count <= 1)
        return [NSString stringWithFormat:@"%@ 拉取失败", first];
    return [NSString stringWithFormat:@"%lu 个仓库/源拉取失败，如 %@",
            (unsigned long)failures.count, first];
}

/// 健康记录 -> 同步文案片段：「刚刚同步」「上次同步 5 分钟前」；
/// 从未成功同步返回「尚未同步成功」，无记录返回 nil（不编造）。
+ (NSString *)syncTextForHealth:(NSDictionary *)health {
    NSNumber *success = [health[@"successAt"] isKindOfClass:NSNumber.class]
        ? health[@"successAt"] : nil;
    if (!success)
        return health.count > 0 ? @"尚未同步成功" : nil;
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:success.doubleValue];
    if ([NSDate.date timeIntervalSinceDate:date] < 60) return @"刚刚同步";
    return [NSString stringWithFormat:@"上次同步%@",
        [ABTheme formatRelativeDate:date]];
}

/// 健康记录 -> 应用数片段；无记录/未成功过返回 nil
+ (NSString *)appCountTextForHealth:(NSDictionary *)health {
    NSNumber *count = [health[@"appCount"] isKindOfClass:NSNumber.class]
        ? health[@"appCount"] : nil;
    return count ? [NSString stringWithFormat:@"%ld 个应用",
                       (long)count.integerValue] : nil;
}

/// 失败名单 -> 行内状态字典。名单格式「仓库 owner/repo：原因」「订阅源 <url>：原因」，
/// 原因本身可能带全角冒号，只切第一个。键归一化（仓库小写、源地址归一化）。
+ (void)parseFailures:(NSArray<NSString *> *)failures
         repoFailures:(NSDictionary<NSString *, NSString *> **)outRepoFailures
         feedFailures:(NSDictionary<NSString *, NSString *> **)outFeedFailures {
    NSMutableDictionary<NSString *, NSString *> *repoFailures =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *feedFailures =
        [NSMutableDictionary dictionary];
    for (NSString *failure in failures ?: @[]) {
        BOOL isRepo = [failure hasPrefix:@"仓库 "];
        BOOL isFeed = [failure hasPrefix:@"订阅源 "];
        if (!isRepo && !isFeed) continue;
        NSString *rest = [failure substringFromIndex:
            (isRepo ? @"仓库 " : @"订阅源 ").length];
        NSRange colon = [rest rangeOfString:@"："];
        NSString *name = colon.location == NSNotFound
            ? rest : [rest substringToIndex:colon.location];
        NSString *reason = colon.location == NSNotFound
            ? @"拉取失败"
            : [rest substringFromIndex:colon.location + 1];
        reason = [reason stringByTrimmingCharactersInSet:
                  NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (reason.length == 0) reason = @"拉取失败";
        if (isRepo) {
            NSString *key = [ABStore normalizedRepo:name];
            if (key.length > 0) repoFailures[key] = reason;
        } else {
            NSString *key = [ABStore normalizedFeedURL:name] ?: name;
            if (key.length > 0) feedFailures[key] = reason;
        }
    }
    if (outRepoFailures) *outRepoFailures = repoFailures;
    if (outFeedFailures) *outFeedFailures = feedFailures;
}

/// stale-while-revalidate 拉取：过期缓存先回调展示计数/源信息，
/// 后台刷新 final 再平滑更新（reloadTable 保滚动位置）；
/// 后台全部失败保留旧数据、只更新行内失败状态，不 toast 打扰
/// （强制刷新/首次加载仍 toast，见 toastFailures）。
- (void)fetchGroupedForce:(BOOL)force toastFailures:(BOOL)toastFailures {
    NSUInteger generation = ++self.fetchGeneration;
    BOOL firstLoadAtStart = !self.hasCompletedLoad;
    self.isFetching = YES;
    self.lastRefreshAttemptDate = NSDate.date;
    self.lastLocalRepos = ABStore.shared.localRepos;
    self.lastLocalFeeds = ABStore.shared.localFeeds;
    self.lastCuratedKeys = [self curatedKeys];
    if (force) {
        // 下拉触发后立刻收起菊花，只留 header 进度显示（与首页/监控页统一）
        self.manualRefreshing = YES;
        [self.refreshControl endRefreshing];
        self.refreshControl.attributedTitle = nil;
        self.updatedLabel.text = @"正在更新…";
        self.refreshProgressView.hidden = NO;
        [self.refreshProgressView setProgress:0 animated:NO];
        [self updateUpdatedHeader];
    }
    __weak typeof(self) weakSelf = self;
    [ABLocalSource fetchGroupedForceRefresh:force
        progress:^(NSInteger completed, NSInteger total) {
            if (!weakSelf || generation != weakSelf.fetchGeneration || !force)
                return;
            weakSelf.updatedLabel.text = total > 0
                ? [NSString stringWithFormat:@"正在更新 %ld/%ld",
                      (long)completed, (long)total] : @"正在更新…";
            [weakSelf.refreshProgressView
                setProgress:total > 0 ? (float)completed / (float)total : 0
                   animated:total > 0];
        }
        stateCompletion:^(NSArray<ABSourceApp *> *repoApps,
                     NSArray<ABFeedGroup *> *feedGroups,
                     NSArray<NSString *> *failures, NSError *error,
                     ABLocalSourceFetchState state, NSDate *dataDate,
                     BOOL isFinal, BOOL changed) {
        if (!weakSelf || generation != weakSelf.fetchGeneration) return; // 名单已变，旧结果丢弃
        if (isFinal) {
            weakSelf.isFetching = NO;
            weakSelf.manualRefreshing = NO;
            weakSelf.refreshProgressView.hidden = YES;
            [weakSelf.refreshControl endRefreshing];
            [weakSelf updateUpdatedHeader];
        }
        // 数据时间：缓存时间即上次全部成功时间；Fresh 为本次拉取完成时间，
        // 全部成功才推进 lastFullSuccessDate（回前台自动刷门槛）
        if (dataDate) weakSelf.lastDataDate = dataDate;
        if (state == ABLocalSourceFetchStateCached) {
            if (dataDate) weakSelf.lastFullSuccessDate = dataDate;
        } else if (state == ABLocalSourceFetchStateFresh &&
                   failures.count == 0 && !error && dataDate) {
            weakSelf.lastFullSuccessDate = dataDate;
        }
        [weakSelf updateUpdatedLabel];
        if (state == ABLocalSourceFetchStateFresh && !changed &&
            weakSelf.hasCompletedLoad) {
            // 后台刷新成功但数据无变化：只更新数据时间，不重载列表；
            // 旧行内失败状态若已恢复则清掉并重排一次
            if (failures.count == 0 &&
                (weakSelf.repoFailures.count > 0 ||
                 weakSelf.feedFailures.count > 0)) {
                weakSelf.repoFailures = @{};
                weakSelf.feedFailures = @{};
                [weakSelf reloadTable];
            }
            if (failures.count > 0 && toastFailures) {
                [ABToast show:[ABReposViewController failureSummary:failures]
                       inView:weakSelf.view];
            }
            return;
        }
        weakSelf.hasCompletedLoad = YES;
        // 行内失败状态以本次名单为准（全失败也更新，行上能看到原因）
        NSDictionary<NSString *, NSString *> *repoFailures = nil;
        NSDictionary<NSString *, NSString *> *feedFailures = nil;
        [ABReposViewController parseFailures:failures
                                repoFailures:&repoFailures
                                feedFailures:&feedFailures];
        weakSelf.repoFailures = repoFailures ?: @{};
        weakSelf.feedFailures = feedFailures ?: @{};
        if (error) {
            // 全失败（含后台刷新失败）：保留旧计数/源信息，只更新行内
            // 失败状态；toast 只在强制刷新/首次加载时弹
            if (toastFailures || firstLoadAtStart) {
                if (failures.count > 0) {
                    [ABToast show:[NSString stringWithFormat:@"刷新失败，%@，已保留原数据",
                                   [ABReposViewController failureSummary:failures]]
                           inView:weakSelf.view];
                } else {
                    [ABToast showError:error inView:weakSelf.view];
                }
            }
            [weakSelf reloadTable];
            return;
        }
        NSSet<NSString *> *failedRepos =
            [NSSet setWithArray:weakSelf.repoFailures.allKeys];
        NSSet<NSString *> *failedFeeds =
            [NSSet setWithArray:weakSelf.feedFailures.allKeys];
        NSMutableDictionary *appsByRepo =
            [[ABReposViewController appsByRepoFromApps:repoApps] mutableCopy];
        NSInteger preserved = 0;
        for (NSString *repo in failedRepos) {
            // 部分失败：失败仓库保留旧应用信息，行不消失/不归零
            if (!appsByRepo[repo] && weakSelf.appsByRepo[repo]) {
                appsByRepo[repo] = weakSelf.appsByRepo[repo];
                preserved++;
            }
        }
        weakSelf.appsByRepo = appsByRepo;
        weakSelf.curatedApps = [repoApps filteredArrayUsingPredicate:
            [NSPredicate predicateWithBlock:
                ^BOOL(ABSourceApp *app, NSDictionary *bindings) {
                    return app.isCurated;
                }]];
        weakSelf.repoAppCount = (NSInteger)repoApps.count + preserved;
        weakSelf.repoAppsLoaded = YES;
        for (ABFeedGroup *group in feedGroups) {
            if (group.url.length == 0) continue;
            // 键统一归一化地址，与 localFeeds/feedFailures 对齐
            NSString *feedKey = [ABStore normalizedFeedURL:group.url]
                ?: group.url;
            // 失败的源返回空组：保留旧名称/计数/应用预览，不覆盖
            if (group.apps.count == 0 && [failedFeeds containsObject:feedKey] &&
                [ABReposDict(weakSelf.feedMeta[feedKey])[@"count"] isKindOfClass:NSNumber.class] &&
                [ABReposDict(weakSelf.feedMeta[feedKey])[@"count"] integerValue] > 0) {
                continue;
            }
            if (group.name.length > 0) weakSelf.feedNames[feedKey] = group.name;
            NSMutableDictionary *meta = [NSMutableDictionary dictionary];
            if (group.name) meta[@"name"] = group.name;
            if (group.displayIconURL) meta[@"iconURL"] = group.displayIconURL;
            meta[@"count"] = @(group.apps.count);
            meta[@"apps"] = group.apps ?: @[];
            meta[@"group"] = group;
            weakSelf.feedMeta[feedKey] = meta;
        }
        [weakSelf reloadTable];
        if (failures.count > 0 && toastFailures) {
            [ABToast show:[ABReposViewController failureSummary:failures]
                   inView:weakSelf.view];
        }
    }];
}

/// 订阅的源名称：拉源 JSON 的 name，读不到保持域名显示
- (void)fetchFeedNamesForFeeds:(NSArray<NSString *> *)feeds {
    for (NSString *feed in feeds ?: @[]) {
        if (self.feedMeta[feed] || [self.feedNameLoading containsObject:feed])
            continue;
        NSURL *url = [NSURL URLWithString:feed];
        if (!url.host) continue;
        [self.feedNameLoading addObject:feed];
        __weak typeof(self) weakSelf = self;
        NSURLSessionDataTask *task = [NSURLSession.sharedSession
            dataTaskWithURL:url
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf.feedNameLoading removeObject:feed];
                if (!data) return;
                id json = [NSJSONSerialization JSONObjectWithData:data
                    options:0 error:nil];
                ABFeedGroup *group = [ABLocalSource feedGroupFromJSON:json
                                                                  url:feed];
                if (!group) return;
                NSMutableDictionary *meta = [NSMutableDictionary dictionary];
                if (group.name.length > 0) {
                    meta[@"name"] = group.name;
                    weakSelf.feedNames[feed] = group.name;
                }
                if (group.displayIconURL) meta[@"iconURL"] = group.displayIconURL;
                meta[@"count"] = @(group.apps.count);
                meta[@"apps"] = group.apps ?: @[];
                meta[@"group"] = group;
                BOOL changed = ![weakSelf.feedMeta[feed][@"count"]
                                   isEqual:meta[@"count"]] ||
                               ![weakSelf.feedMeta[feed][@"name"]
                                   isEqual:meta[@"name"] ?: @""];
                weakSelf.feedMeta[feed] = meta;
                if (changed) [weakSelf reloadTable];
            });
        }];
        [task resume];
    }
}

#pragma mark - 保存

- (NSMutableArray<NSString *> *)mutableRepos {
    return [ABStore.shared.localRepos mutableCopy];
}

- (NSMutableArray<NSString *> *)mutableFeeds {
    return [ABStore.shared.localFeeds mutableCopy];
}

- (void)saveRepos:(NSArray<NSString *> *)repos
            feeds:(NSArray<NSString *> *)feeds
            toast:(NSString *)toast {
    [self saveRepos:repos feeds:feeds toast:toast reload:YES];
}

- (void)saveRepos:(NSArray<NSString *> *)repos
            feeds:(NSArray<NSString *> *)feeds
            toast:(NSString *)toast
           reload:(BOOL)reload {
    ABStore.shared.localRepos = repos ?: @[];
    ABStore.shared.localFeeds = feeds ?: @[];
    [ABLocalSource invalidateCache];
    NSSet<NSString *> *currentFeeds = [NSSet setWithArray:ABStore.shared.localFeeds];
    for (NSString *feed in [self.feedMeta.allKeys copy]) {
        if (![currentFeeds containsObject:feed]) {
            [self.feedMeta removeObjectForKey:feed];
            [self.feedNames removeObjectForKey:feed];
        }
    }
    // 名单变了：已删除项的失败状态一并清掉，重新添加时不残留旧原因
    NSSet<NSString *> *currentRepos = [NSSet setWithArray:ABStore.shared.localRepos];
    NSMutableDictionary *repoFailures = [self.repoFailures mutableCopy];
    for (NSString *repo in [repoFailures.allKeys copy]) {
        if (![currentRepos containsObject:repo])
            [repoFailures removeObjectForKey:repo];
    }
    self.repoFailures = repoFailures;
    NSMutableDictionary *feedFailures = [self.feedFailures mutableCopy];
    for (NSString *feed in [feedFailures.allKeys copy]) {
        if (![currentFeeds containsObject:feed])
            [feedFailures removeObjectForKey:feed];
    }
    self.feedFailures = feedFailures;
    if (reload) {
        // 名单已保存：在飞的旧名单拉取结果作废，避免回来覆盖新数据
        self.fetchGeneration++;
        [self reloadTable];
        [self fetchFeedNamesForFeeds:ABStore.shared.localFeeds];
    }
    // 成功震动只跟真实变更的 toast 走：删除/取消订阅/排序传 nil 不震，
    // 导入 0 项在 performImport 提前返回、根本不到这里
    if (toast.length > 0) {
        [ABTheme successHaptic];
        [ABToast show:toast inView:self.view];
    }
}

#pragma mark - 添加流程

+ (NSString *)parseRepoInput:(NSString *)input {
    NSString *value = [input stringByTrimmingCharactersInSet:
                       NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (value.length == 0) return nil;
    // git@host:owner/repo(.git)（GitHub 与 forge 通用）
    if ([value.lowercaseString hasPrefix:@"git@"] &&
        [value containsString:@":"]) {
        NSString *rest = [value substringFromIndex:4];
        NSArray *hp = [rest componentsSeparatedByString:@":"];
        if (hp.count == 2) {
            NSString *host = [(NSString *)hp[0] lowercaseString];
            NSString *path = hp[1];
            if ([host isEqualToString:@"github.com"]) value = path;
            else value = [NSString stringWithFormat:@"https://%@/%@", host, path];
        }
    }
    // ssh://git@host/owner/repo(.git)
    if ([value.lowercaseString hasPrefix:@"ssh://git@"]) {
        value = [@"https://" stringByAppendingString:
            [value substringFromIndex:@"ssh://git@".length]];
    }
    value = [value stringByReplacingOccurrencesOfString:@"git@github.com:" withString:@""];
    for (NSString *prefix in @[@"https://", @"http://", @"ssh://"]) {
        if ([value.lowercaseString hasPrefix:prefix]) {
            value = [value substringFromIndex:prefix.length];
            break;
        }
    }
    if ([value.lowercaseString hasPrefix:@"www.github.com/"]) {
        value = [value substringFromIndex:@"www.github.com/".length];
    } else if ([value.lowercaseString hasPrefix:@"github.com/"]) {
        value = [value substringFromIndex:@"github.com/".length];
    }
    value = [[value componentsSeparatedByString:@"?"].firstObject
             componentsSeparatedByString:@"#"].firstObject;
    // forge 完整地址：https://host/owner/repo[/releases|/src|...] -> 全 URL 入名单
    {
        NSArray *segs = [value componentsSeparatedByString:@"/"];
        NSMutableArray *cleanSegs = [NSMutableArray array];
        for (NSString *seg in segs) if (seg.length) [cleanSegs addObject:seg];
        if (cleanSegs.count >= 3 &&
            [cleanSegs[0] containsString:@"."] &&
            ![[(NSString *)cleanSegs[0] lowercaseString] isEqualToString:@"github.com"]) {
            NSString *host = [(NSString *)cleanSegs[0] lowercaseString];
            NSString *owner = cleanSegs[1];
            NSString *repo = cleanSegs[2];
            if ([repo.lowercaseString hasSuffix:@".git"])
                repo = [repo substringToIndex:repo.length - 4];
            NSCharacterSet *allowed2 = [NSCharacterSet characterSetWithCharactersInString:
                @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"];
            if ([owner rangeOfCharacterFromSet:allowed2.invertedSet].location == NSNotFound &&
                [repo rangeOfCharacterFromSet:allowed2.invertedSet].location == NSNotFound)
                return [NSString stringWithFormat:@"https://%@/%@/%@", host, owner, repo];
            return nil;
        }
    }
    NSArray<NSString *> *segments = [value componentsSeparatedByString:@"/"];
    NSMutableArray *clean = [NSMutableArray array];
    for (NSString *segment in segments) {
        if (segment.length > 0) [clean addObject:segment];
    }
    if (clean.count < 2) return nil;
    NSString *owner = clean[0];
    NSString *repo = clean[1];
    if ([repo.lowercaseString hasSuffix:@".git"]) {
        repo = [repo substringToIndex:repo.length - 4];
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"];
    if ([owner rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound ||
        [repo rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound) {
        return nil;
    }
    if ([owner containsString:@"."] &&
        ([owner hasSuffix:@".com"] || [owner hasSuffix:@".org"] ||
         [owner hasSuffix:@".net"] || [owner hasSuffix:@".io"])) {
        return nil;
    }
    return [NSString stringWithFormat:@"%@/%@", owner, repo];
}

- (void)presentAddFlow { [self addTapped]; }

- (void)addTapped {
    if (self.isDetail) {
        // 我的源详情只管仓库，+ 直接添加仓库；订阅的源在首页添加
        [self addRepoFrom:nil];
        return;
    }
    ABAddChoiceViewController *types = [self typeChoice];
    UINavigationController *nav = [[UINavigationController alloc]
        initWithRootViewController:types];
    [self presentSheetNav:nav];
}

- (void)presentSheetNav:(UINavigationController *)nav {
    if (nav.sheetPresentationController) {
        nav.sheetPresentationController.detents =
            @[UISheetPresentationControllerDetent.mediumDetent,
              UISheetPresentationControllerDetent.largeDetent];
        nav.sheetPresentationController.prefersGrabberVisible = YES;
    }
    [self presentViewController:nav animated:YES completion:nil];
}

- (ABAddChoiceViewController *)typeChoice {
    __weak typeof(self) weakSelf = self;
    ABAddChoiceViewController *types = [ABAddChoiceViewController new];
    types.choiceTitle = @"添加";
    __weak ABAddChoiceViewController *weakTypes = types;
    // 与源管理首页两区对齐：我的源区管仓库，订阅的源区管订阅；
    // 推荐源/批量导入只在这里出现，工具区与空状态不再重复放入口
    types.choiceSections = @[
        @{@"title": @"快速添加",
          @"footer": @"复制仓库、源、IPA 直链或网页地址后点这里，自动识别类型。也可打开 alxa://add?url=链接 直接添加。",
          @"choices": @[
              @{@"title": @"粘贴识别",
                @"subtitle": @"仓库 / 源 / IPA 直链 / 网页嗅探，自动分类确认",
                @"symbol": @"doc.on.clipboard",
                @"color": UIColor.systemGreenColor,
                @"handler": ^{ [ABInbound handlePasteboardFromViewController:weakSelf]; }},
          ]},
        @{@"title": @"我的源",
          @"footer": @"收录仓库生成你自己的源，可发布分享。",
          @"choices": @[
              @{@"title": @"添加仓库",
                @"subtitle": @"带 IPA 的 GitHub 仓库，Release 转成源里的应用",
                @"symbol": @"chevron.left.forwardslash.chevron.right",
                @"color": ABTheme.accentColor,
                @"handler": ^{ [weakSelf addRepoFrom:weakTypes]; }},
              @{@"title": @"批量导入",
                @"subtitle": @"一行一个，仓库和订阅的源可混写",
                @"symbol": @"square.and.arrow.down",
                @"color": UIColor.systemIndigoColor,
                @"handler": ^{ [weakSelf batchImportFrom:weakTypes]; }},
          ]},
        @{@"title": @"订阅的源",
          @"footer": @"别人做好的源，应用会合并进商店。",
          @"choices": @[
              @{@"title": @"添加源",
                @"subtitle": @"粘贴 AltStore / SideStore 源地址",
                @"symbol": @"link", @"color": UIColor.systemTealColor,
                @"handler": ^{ [weakSelf addFeedFrom:weakTypes]; }},
              @{@"title": @"推荐源",
                @"subtitle": @"常见可信源，勾选订阅",
                @"symbol": @"star", @"color": UIColor.systemOrangeColor,
                @"handler": ^{ [weakSelf recommendedFrom:weakTypes]; }},
          ]},
    ];
    return types;
}

/// 表单/导入页在选择 sheet 内 push，保存成功后整张 sheet 关闭
- (void)pushInSheet:(UIViewController *)vc from:(UIViewController *)from {
    if (from.navigationController) {
        [from.navigationController pushViewController:vc animated:YES];
    } else {
        UINavigationController *nav = [[UINavigationController alloc]
            initWithRootViewController:vc];
        [self presentSheetNav:nav];
    }
}

- (void)addRepoFrom:(UIViewController *)from {
    ABFormField *field = [ABFormField fieldWithKey:@"repo" title:@"仓库"];
    field.placeholder = @"owner/repo 或仓库地址";
    field.keyboardType = UIKeyboardTypeASCIICapable;
    field.footer = @"填带 IPA 的仓库（GitHub / Codeberg / Gitea / Forgejo 自建均可），把它的 Release 列进商店。可粘贴仓库主页、Release 或 git 地址。";
    ABFormViewController *form = [ABFormViewController new];
    form.formTitle = @"添加仓库";
    form.saveTitle = @"添加";
    form.fields = @[field];
    __weak typeof(self) weakSelf = self;
    __weak ABFormViewController *weakForm = form;
    form.onSave = ^BOOL(NSDictionary<NSString *, NSString *> *values) {
        NSString *repo = [ABStore normalizedRepo:
            [ABReposViewController parseRepoInput:ABReposString(values[@"repo"]) ?: @""]];
        if (!repo) {
            [ABToast show:@"认不出这个仓库，格式是 owner/repo" inView:weakForm.view];
            return NO;
        }
        if ([[weakSelf mutableRepos] containsObject:repo]) {
            [ABToast show:@"这个仓库已经在列表里了" inView:weakForm.view];
            return NO;
        }
        // 保存前先验活：验证期间表单锁定，失败留在表单报具体原因、不添加
        weakForm.saving = YES;
        [ABLocalSource validateRepo:repo completion:^(NSError *error) {
            // 回调在主线程（接口约定）
            weakForm.saving = NO;
            if (!weakForm || !weakSelf) return;
            if (error) {
                NSString *reason = error.localizedDescription.length > 0
                    ? error.localizedDescription : @"请检查仓库地址和网络";
                [ABToast show:[NSString stringWithFormat:@"添加失败：%@", reason]
                       inView:weakForm.view];
                return;
            }
            NSMutableArray *repos = [weakSelf mutableRepos];
            if ([repos containsObject:repo]) {
                [ABToast show:@"这个仓库已经在列表里了" inView:weakForm.view];
                return;
            }
            [repos addObject:repo];
            [weakSelf saveRepos:repos feeds:ABStore.shared.localFeeds
                          toast:[NSString stringWithFormat:@"已添加 %@", repo]];
            [weakForm dismissViewControllerAnimated:YES completion:nil];
        }];
        return NO; // 留在表单等验活，成功后手动关闭整张 sheet
    };
    [self pushInSheet:form from:from];
}

- (void)addFeedFrom:(UIViewController *)from {
    ABFormField *field = [ABFormField fieldWithKey:@"feed" title:@"源地址"];
    field.placeholder = @"https://…/apps.json";
    field.keyboardType = UIKeyboardTypeURL;
    field.footer = @"别人做好的 AltStore / SideStore 源地址（apps.json），应用会合并进商店。";
    ABFormViewController *form = [ABFormViewController new];
    form.formTitle = @"添加源";
    form.saveTitle = @"添加";
    form.fields = @[field];
    __weak typeof(self) weakSelf = self;
    __weak ABFormViewController *weakForm = form;
    form.onSave = ^BOOL(NSDictionary<NSString *, NSString *> *values) {
        NSString *url = [ABStore normalizedFeedURL:ABReposString(values[@"feed"]) ?: @""];
        if (!url) {
            [ABToast show:@"这不是一个有效的源地址" inView:weakForm.view];
            return NO;
        }
        if ([[weakSelf mutableFeeds] containsObject:url]) {
            [ABToast show:@"这个源已经订阅了" inView:weakForm.view];
            return NO;
        }
        // 保存前先验活：验证期间表单锁定，失败留在表单报具体原因、不添加
        weakForm.saving = YES;
        [ABLocalSource validateFeed:url
            completion:^(NSString *name, NSInteger count, NSError *error) {
            // 回调在主线程（接口约定）
            weakForm.saving = NO;
            if (!weakForm || !weakSelf) return;
            if (error) {
                NSString *reason = error.localizedDescription.length > 0
                    ? error.localizedDescription : @"请检查源地址和网络";
                [ABToast show:[NSString stringWithFormat:@"添加失败：%@", reason]
                       inView:weakForm.view];
                return;
            }
            NSMutableArray *feeds = [weakSelf mutableFeeds];
            if ([feeds containsObject:url]) {
                [ABToast show:@"这个源已经订阅了" inView:weakForm.view];
                return;
            }
            [feeds addObject:url];
            NSString *toast = name.length > 0
                ? [NSString stringWithFormat:@"已添加 %@ · %ld 个应用",
                   name, (long)count]
                : @"源已添加";
            [weakSelf saveRepos:ABStore.shared.localRepos feeds:feeds
                          toast:toast];
            [weakForm dismissViewControllerAnimated:YES completion:nil];
        }];
        return NO; // 留在表单等验活，成功后手动关闭整张 sheet
    };
    [self pushInSheet:form from:from];
}

- (void)recommendedFrom:(UIViewController *)from {
    ABRecommendedSourcesViewController *picker =
        [ABRecommendedSourcesViewController new];
    picker.existingFeeds = ABStore.shared.localFeeds;
    __weak typeof(self) weakSelf = self;
    picker.onSubscribeURLs = ^(NSArray<NSString *> *urls) {
        // 推荐源不逐个验活，但归一化去重照常生效
        NSMutableArray *feeds = [weakSelf mutableFeeds];
        NSInteger added = 0;
        for (NSString *url in urls) {
            NSString *normalized = [ABStore normalizedFeedURL:url];
            if (normalized.length > 0 && ![feeds containsObject:normalized]) {
                [feeds addObject:normalized];
                added++;
            }
        }
        if (added == 0) {
            [ABToast show:@"所选推荐源已在订阅列表中" inView:weakSelf.view];
            return;
        }
        // 先保存（同步落盘 + 作废旧拉取），再按新名单刷新列表
        [weakSelf saveRepos:ABStore.shared.localRepos feeds:feeds
                      toast:[NSString stringWithFormat:@"已订阅 %ld 个推荐源",
                             (long)added]];
        [weakSelf reloadData];
    };
    [self pushInSheet:picker from:from];
}

- (void)batchImportFrom:(UIViewController *)from {
    ABImportViewController *importer = [ABImportViewController new];
    __weak typeof(self) weakSelf = self;
    importer.onImport = ^(NSString *text, BOOL replace) {
        [weakSelf performImport:text replace:replace];
    };
    [self pushInSheet:importer from:from];
}

+ (NSInteger)parseImportText:(NSString *)text
                       repos:(NSMutableArray<NSString *> **)outRepos
                       feeds:(NSMutableArray<NSString *> **)outFeeds {
    NSMutableArray<NSString *> *repos = [NSMutableArray array];
    NSMutableArray<NSString *> *feeds = [NSMutableArray array];
    for (NSString *rawLine in [text componentsSeparatedByCharactersInSet:
             NSCharacterSet.newlineCharacterSet]) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@" \t-•*"]];
        if (line.length == 0 || [line hasPrefix:@"#"]) continue;
        NSRange dot = [line rangeOfString:@". "];
        if (dot.location != NSNotFound && dot.location <= 3)
            line = [line substringFromIndex:dot.location + 2];
        line = [line stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceCharacterSet];
        if (line.length == 0) continue;
        // 批量导入不逐个验活，但归一化去重生效（大小写/尾斜杠只算一项）
        NSString *feed = [ABStore normalizedFeedURL:line];
        NSString *host = [NSURL URLWithString:line].host.lowercaseString;
        BOOL githubURL = [host isEqualToString:@"github.com"] ||
                         [host isEqualToString:@"www.github.com"];
        BOOL knownForge = [@[@"codeberg.org", @"gitea.com", @"git.sr.ht"]
            containsObject:host ?: @""];
        BOOL forgeLike = knownForge ||
            [line.lowercaseString containsString:@"/releases"] ||
            [line.lowercaseString hasSuffix:@".git"] ||
            [line.lowercaseString hasPrefix:@"git@"];
        if (feed && !githubURL && !forgeLike) {
            // 非 GitHub 的 http(s) 地址默认是订阅的源；已知 forge/release 形态算仓库
            if (![feeds containsObject:feed]) [feeds addObject:feed];
            continue;
        }
        NSString *repo = [ABStore normalizedRepo:
            [ABReposViewController parseRepoInput:line]];
        if (repo && ![line containsString:@"apps.json"]) {
            if (![repos containsObject:repo]) [repos addObject:repo];
        } else if (feed) {
            if (![feeds containsObject:feed]) [feeds addObject:feed];
        }
    }
    if (outRepos) *outRepos = repos;
    if (outFeeds) *outFeeds = feeds;
    return (NSInteger)(repos.count + feeds.count);
}

- (void)performImport:(NSString *)text replace:(BOOL)replace {
    NSMutableArray<NSString *> *parsedRepos = nil;
    NSMutableArray<NSString *> *parsedFeeds = nil;
    NSInteger parsed = [ABReposViewController parseImportText:text
                                                        repos:&parsedRepos
                                                        feeds:&parsedFeeds];
    // 解析 0 项绝不保存：替换模式下更不能把现有列表清空，也不报成功
    if (parsed == 0) return;
    if (replace) {
        [self saveRepos:parsedRepos feeds:parsedFeeds
                  toast:[NSString stringWithFormat:@"导入完成：%lu 个仓库、%lu 个订阅的源",
                         (unsigned long)parsedRepos.count,
                         (unsigned long)parsedFeeds.count]];
        return;
    }
    // parsed 与现有名单都已归一化，重复判断直接比归一化结果
    NSMutableArray *repos = [self mutableRepos];
    NSMutableArray *feeds = [self mutableFeeds];
    NSInteger added = 0;
    for (NSString *repo in parsedRepos) {
        NSString *normalized = [ABStore normalizedRepo:repo];
        if (normalized.length > 0 && ![repos containsObject:normalized]) {
            [repos addObject:normalized];
            added++;
        }
    }
    for (NSString *feed in parsedFeeds) {
        NSString *normalized = [ABStore normalizedFeedURL:feed];
        if (normalized.length > 0 && ![feeds containsObject:normalized]) {
            [feeds addObject:normalized];
            added++;
        }
    }
    if (added == 0) return; // 全是已存在的，不保存不报成功（导入页已提前提示）
    [self saveRepos:repos feeds:feeds
              toast:[NSString stringWithFormat:@"导入完成，新增 %ld 项", (long)added]];
}

- (void)exportTapped {
    if (ABStore.shared.localRepos.count == 0 &&
        ABStore.shared.localFeeds.count == 0) {
        [ABToast show:@"还没有可导出的仓库或订阅的源" inView:self.view];
        return;
    }
    NSMutableArray *lines = [NSMutableArray arrayWithObject:@"# Alxa 导出"];
    [lines addObjectsFromArray:ABStore.shared.localRepos];
    [lines addObjectsFromArray:ABStore.shared.localFeeds];
    [self ab_copyText:[lines componentsJoinedByString:@"\n"]
                toast:@"已复制，粘贴到任意 Alxa 的批量导入即可"];
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    if (self.sectionKinds.count == 0) [self rebuildSections];
    return self.sectionKinds.count;
}

/// 每区首行是分区标题普通行（20pt 粗体、随滚动不吸顶，与商店/详情一致），
/// 数据行下标 = indexPath.row - 1
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch ([self kindAtSection:section]) {
        case ABSectionMySources: return 2;
        case ABSectionSubscribed:
            return MAX((NSInteger)ABStore.shared.localFeeds.count, 1) + 1;
        case ABSectionTools: return 2;
        case ABSectionPublish: return 2;
        case ABSectionRepos:
            return MAX((NSInteger)ABStore.shared.localRepos.count, 1) + 1;
        case ABSectionCurated:
            return (NSInteger)ABStore.shared.curatedRefs.count + 1;
    }
    return 0;
}

/// 本页全部说明汇总（右上角一个入口）；分区标题行不再挂 info
- (NSArray<NSDictionary *> *)helpSections {
    if (self.isDetail) {
        return @[
            @{@"title": @"发布",
              @"message": @"把收录的仓库生成你自己的源，可发布分享、导入其他客户端。"},
            @{@"title": @"收录的仓库",
              @"message": @"顺序就是应用在源里的显示顺序，点「编辑」可以拖动排序。"},
            @{@"title": @"精选自其他源",
              @"message": @"从订阅的源里添加的应用，引用跟随原源更新；原源不可用时用最后一次数据。左滑可移除。"},
        ];
    }
    return @[
        @{@"title": @"我的源",
          @"message": @"点一行管理收录的仓库，发布入口也在里面。"},
        @{@"title": @"订阅的源",
          @"message": @"别人做好的源，应用会合并进商店。每行显示应用数与上次同步时间，同步失败的源有红色标记和原因。点一行查看，左滑可停用/启用、备注或取消订阅；已停用的源图标去色并带「已停用」标识。"},
        @{@"title": @"工具",
          @"message": @"导出后可粘贴到任意 Alxa 的批量导入。"},
    ];
}

/// 分区标题行：与商店「全部应用」/详情分区标题同一规格
- (UITableViewCell *)sectionTitleCellForKind:(ABSectionKind)kind
                                     section:(NSInteger)section {
    NSString *title;
    switch (kind) {
        case ABSectionMySources:
            title = @"我的源";
            break;
        case ABSectionSubscribed: {
            NSUInteger count = ABStore.shared.localFeeds.count;
            title = count > 0
                ? [NSString stringWithFormat:@"订阅的源 · %lu", (unsigned long)count]
                : @"订阅的源";
            break;
        }
        case ABSectionTools:
            title = @"工具";
            break;
        case ABSectionPublish:
            title = @"发布";
            break;
        case ABSectionRepos:
            title = [NSString stringWithFormat:@"收录的仓库 · %lu",
                     (unsigned long)ABStore.shared.localRepos.count];
            break;
        case ABSectionCurated:
            title = [NSString stringWithFormat:@"精选自其他源 · %lu",
                     (unsigned long)ABStore.shared.curatedRefs.count];
            break;
    }
    return [self ab_sectionTitleCellWithTitle:title
                                   topPadding:section == 0 ? 8 : 20];
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return 0.01; // 无分区头（plain 分区头会吸顶），标题用普通行
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return 0.01;
}

- (void)tableView:(UITableView *)tableView
  willDisplayCell:(UITableViewCell *)cell
forRowAtIndexPath:(NSIndexPath *)indexPath {
    // 单层背景：行透明，页面 systemBackground 透出（与商店行一致）
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    ABSectionKind kind = [self kindAtSection:indexPath.section];
    if (indexPath.row == 0)
        return [self sectionTitleCellForKind:kind section:indexPath.section];
    NSInteger item = indexPath.row - 1;
    switch (kind) {
        case ABSectionRepos: {
            NSArray<NSString *> *repos = ABStore.shared.localRepos;
            if (repos.count == 0) {
                return [self placeholderCell:@"还没有收录仓库，点右上角 + 添加，开始造源"];
            }
            if (item < 0 || item >= (NSInteger)repos.count)
                return [UITableViewCell new];
            ABRepoCell *cell = [tableView dequeueReusableCellWithIdentifier:@"repo"
                                                               forIndexPath:indexPath];
            NSString *repo = repos[item];
            ABSourceApp *app = self.appsByRepo[repo.lowercaseString];
            // 健康记录持久化：本轮内存失败优先，其次上次同步落盘的失败，
            // 重启/缓存命中时坏源标记不消失
            NSDictionary *health = [ABStore.shared healthForRepo:repo];
            NSString *failure = self.repoFailures[repo.lowercaseString];
            if (failure.length == 0 &&
                [health[@"failure"] isKindOfClass:NSString.class])
                failure = health[@"failure"];
            // 状态优先级：拉取失败 > 空状态原因（暂无 Release 等）> 正常显示版本
            NSString *status = failure.length > 0
                ? [NSString stringWithFormat:@"同步失败：%@", failure]
                : (app.emptyReason.length > 0 ? app.emptyReason : nil);
            NSMutableArray *healthBits = [NSMutableArray array];
            NSString *syncText =
                [ABReposViewController syncTextForHealth:health];
            if (syncText.length > 0) [healthBits addObject:syncText];
            NSString *countText =
                [ABReposViewController appCountTextForHealth:health];
            if (countText.length > 0) [healthBits addObject:countText];
            [cell configureWithRepo:repo app:app status:status
                             health:healthBits.count > 0
                                 ? [healthBits componentsJoinedByString:@" · "]
                                 : nil
                       healthFailed:failure.length > 0];
            cell.showsReorderControl = YES;
            return cell;
        }
        case ABSectionCurated: {
            NSArray<NSDictionary *> *refs = ABStore.shared.curatedRefs;
            if (item < 0 || item >= (NSInteger)refs.count)
                return [UITableViewCell new];
            NSDictionary *ref = refs[item];
            ABSourceApp *app = [self curatedAppForRef:ref];
            ABAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app"
                                                              forIndexPath:indexPath];
            NSString *feedName = [ABStore.shared
                displayNameForFeed:app.curatedFeedURL ?: ref[@"feedURL"]
                      originalName:app.curatedFeedName ?: ref[@"feedName"]];
            // 原源不可用如实标注（数据来自最后快照），可用时标原源名
            NSString *origin = app.curatedUnavailable
                ? [NSString stringWithFormat:@"%@ · 原源不可用",
                   feedName.length > 0 ? feedName : @"原源"]
                : feedName;
            [cell configureWithApp:app originText:origin];
            __weak typeof(self) weakSelf = self;
            cell.onGet = ^{
                [ABAppGetActions presentForApp:app
                                       version:app.latestVersion
                            fromViewController:weakSelf];
            };
            return cell;
        }
        case ABSectionPublish: {
            return [ABCells valueCellWithTitle:@"发布我的源"
                                         value:[ABLocalPublishViewController hasUnpublishedChanges]
                                             ? @"有未发布变更"
                                             : ([ABLocalPublishViewController hasPublished]
                                                    ? @"已发布" : @"未发布")
                                        symbol:@"paperplane.fill"
                                         color:ABTheme.accentColor disclosure:YES];
        }
        case ABSectionTools:
            // 批量导入只在 + 菜单「我的源」区，工具区只留导出，避免重复入口
            return [ABCells valueCellWithTitle:@"导出仓库与订阅的源" value:nil
                                        symbol:@"tray.and.arrow.up"
                                         color:UIColor.systemIndigoColor disclosure:NO];
        case ABSectionMySources:
            return [self mySourceCardCell];
        case ABSectionSubscribed: {
            NSArray<NSString *> *feeds = ABStore.shared.localFeeds;
            if (feeds.count == 0) {
                return [self placeholderCell:
                    @"还没有订阅的源，点右上角 + 添加源或订阅推荐源"];
            }
            if (item < 0 || item >= (NSInteger)feeds.count)
                return [UITableViewCell new];
            return [self subscribedFeedCellForFeed:feeds[item]];
        }
    }
    return [UITableViewCell new];
}

/// 精选引用对应的应用：优先最近拉取解析结果（跟随最新/已标不可用），
/// 还没拉到时用引用里的快照，订阅状态判断不可用与否
- (ABSourceApp *)curatedAppForRef:(NSDictionary *)ref {
    for (ABSourceApp *app in self.curatedApps) {
        if ([app.curatedFeedURL isEqualToString:ref[@"feedURL"]] &&
            [app.curatedIdentity isEqualToString:ref[@"identity"]])
            return app;
    }
    ABSourceApp *app = [ABSourceApp appWithDictionary:
        [ref[@"snapshot"] isKindOfClass:NSDictionary.class]
            ? ref[@"snapshot"] : @{}];
    if (app.name.length == 0 || [app.name isEqualToString:@"未命名应用"]) {
        if ([ref[@"name"] isKindOfClass:NSString.class] &&
            [ref[@"name"] length] > 0)
            app.name = ref[@"name"];
    }
    app.origin = ABAppOriginSelfBuilt;
    app.isCurated = YES;
    app.curatedFeedURL = ref[@"feedURL"];
    app.curatedFeedName = ref[@"feedName"];
    app.feedURL = ref[@"feedURL"];
    app.feedName = ref[@"feedName"];
    // 原源已取消订阅 = 不可用；仍订阅但还没拉到结果时先不标
    app.curatedUnavailable =
        ![ABStore.shared.localFeeds containsObject:ref[@"feedURL"]];
    return app;
}

/// 「我的源」行：与订阅的源行同一规格（48 图标/16 粗标题/Footnote 副标题），
/// 层级靠分区标题 + 未发布徽标区分，不再用大卡压过其他行
- (UITableViewCell *)mySourceCardCell {
    // 标题读发布设置里的自定义源名（与 ABLocalPublish 共用同一 key），无则「我的源」；
    // 分区头仍是「我的源」，一眼能分清这是造源区
    NSString *customName = [[NSUserDefaults.standardUserDefaults
        stringForKey:@"ab.localPublish.name"]
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *title = customName.length > 0 ? customName : @"我的源";
    NSUInteger repoCount = ABStore.shared.localRepos.count;
    NSUInteger curatedCount = ABStore.shared.curatedRefs.count;
    NSMutableArray *bits = [NSMutableArray arrayWithObject:
        [NSString stringWithFormat:@"%lu 个仓库", (unsigned long)repoCount]];
    if (curatedCount > 0)
        [bits addObject:[NSString stringWithFormat:@"%lu 个精选",
                         (unsigned long)curatedCount]];
    // 健康聚合（持久化记录）：失败仓库数 + 最近一次成功同步时间；
    // 应用数未拉到时用各仓库上次成功记录求和，重启后首帧也有数
    NSInteger failedRepos = 0;
    double latestSuccess = 0;
    NSInteger healthAppCount = 0;
    BOOL healthCountComplete = repoCount > 0;
    for (NSString *repo in ABStore.shared.localRepos) {
        NSDictionary *health = [ABStore.shared healthForRepo:repo];
        NSString *failure = self.repoFailures[repo.lowercaseString];
        if (failure.length == 0 &&
            [health[@"failure"] isKindOfClass:NSString.class])
            failure = health[@"failure"];
        if (failure.length > 0) failedRepos++;
        NSNumber *success = [health[@"successAt"]
            isKindOfClass:NSNumber.class] ? health[@"successAt"] : nil;
        if (success) latestSuccess = MAX(latestSuccess, success.doubleValue);
        NSNumber *count = [health[@"appCount"] isKindOfClass:NSNumber.class]
            ? health[@"appCount"] : nil;
        if (count) healthAppCount += count.integerValue;
        else healthCountComplete = NO;
    }
    if (self.repoAppsLoaded && self.repoAppCount >= 0 && repoCount > 0)
        [bits addObject:[NSString stringWithFormat:@"%ld 个应用",
                         (long)self.repoAppCount]];
    else if (healthCountComplete)
        [bits addObject:[NSString stringWithFormat:@"%ld 个应用",
                         (long)(healthAppCount + (NSInteger)curatedCount)]];
    NSString *subtitle = repoCount == 0 && curatedCount == 0
        ? @"还没有收录仓库，点右上角 + 开始造源"
        : [bits componentsJoinedByString:@" · "];
    BOOL mySourceFailed = failedRepos > 0;
    if (repoCount > 0 && mySourceFailed) {
        subtitle = [subtitle stringByAppendingFormat:
            @"\n%ld 个仓库同步失败，点进查看原因", (long)failedRepos];
    } else if (repoCount > 0 && latestSuccess > 0) {
        NSString *syncText = [ABReposViewController syncTextForHealth:
            @{@"successAt": @(latestSuccess)}];
        if (syncText.length > 0)
            subtitle = [subtitle stringByAppendingFormat:@" · %@", syncText];
    }

    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.separatorInset = UIEdgeInsetsMake(0, 76, 0, 0); // 与标题左边缘对齐
    UIView *bg = cell.contentView;

    ABIconView *icon = [ABIconView new];
    icon.circular = YES; // 源头像圆形，占原本 48 位置
    // 我的源头像即 Alxa 图标（自定义源图标优先，与发布生成一致）
    NSString *customIcon = [[NSUserDefaults.standardUserDefaults
        stringForKey:@"ab.localPublish.iconURL"]
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *myIcon = customIcon.length > 0 ? customIcon
                                             : ABAltBridgeIconURLString;
    [icon setIconURL:[NSURL URLWithString:myIcon] name:title tintHex:nil];
    icon.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = title;
    titleLabel.font = [UIFontMetrics.defaultMetrics
        scaledFontForFont:[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.numberOfLines = 0; // 长源名换行，不截断
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                forAxis:UILayoutConstraintAxisHorizontal];

    BOOL unpublished = [ABLocalPublishViewController hasUnpublishedChanges];
    // 徽标用胶囊按钮承载内边距：字号缩放、换行自适应，不定宽不定高；
    // 文字用 labelColor 保证对比度，橙色只作底色提示
    UIButtonConfiguration *badgeConfig =
        [UIButtonConfiguration filledButtonConfiguration];
    badgeConfig.title = @"有未发布变更";
    badgeConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    badgeConfig.contentInsets = NSDirectionalEdgeInsetsMake(4, 10, 4, 10);
    badgeConfig.baseBackgroundColor =
        [UIColor.systemOrangeColor colorWithAlphaComponent:0.2];
    badgeConfig.baseForegroundColor = UIColor.labelColor;
    badgeConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
            NSMutableDictionary *updated = [attrs mutableCopy];
            updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                scaledFontForFont:[UIFont systemFontOfSize:11
                                                    weight:UIFontWeightSemibold]
                 maximumPointSize:14]; // 封顶防挤压标题
            return updated;
        };
    UIButton *changeBadge = [UIButton buttonWithConfiguration:badgeConfig
                                                primaryAction:nil];
    changeBadge.userInteractionEnabled = NO;
    changeBadge.titleLabel.adjustsFontForContentSizeCategory = YES;
    changeBadge.titleLabel.numberOfLines = 1;
    changeBadge.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    changeBadge.titleLabel.textAlignment = NSTextAlignmentCenter;
    changeBadge.hidden = !unpublished;
    changeBadge.translatesAutoresizingMaskIntoConstraints = NO;
    [changeBadge setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                 forAxis:UILayoutConstraintAxisHorizontal];
    BOOL ax = self.traitCollection.preferredContentSizeCategory != nil &&
        UIContentSizeCategoryIsAccessibilityCategory(
            self.traitCollection.preferredContentSizeCategory);

    UILabel *subtitleLabel = [UILabel new];
    subtitleLabel.text = subtitle;
    subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    subtitleLabel.textColor = mySourceFailed
        ? ABTheme.statusErrorColor : ABTheme.secondaryTextColor;
    subtitleLabel.adjustsFontForContentSizeCategory = YES;
    subtitleLabel.numberOfLines = 0;
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *chevron = [[UIImageView alloc] initWithImage:
        [ABTheme symbol:@"chevron.right" pointSize:13
                 weight:UIImageSymbolWeightSemibold]];
    chevron.tintColor = ABTheme.secondaryTextColor;
    chevron.contentMode = UIViewContentModeCenter;
    chevron.translatesAutoresizingMaskIntoConstraints = NO;
    [chevron setContentCompressionResistancePriority:UILayoutPriorityRequired
                                             forAxis:UILayoutConstraintAxisHorizontal];
    [chevron setContentHuggingPriority:UILayoutPriorityRequired
                               forAxis:UILayoutConstraintAxisHorizontal];

    [bg addSubview:icon];
    [bg addSubview:titleLabel];
    [bg addSubview:changeBadge];
    [bg addSubview:subtitleLabel];
    [bg addSubview:chevron];
    // 边距 16 与商店行一致
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [icon.leadingAnchor constraintEqualToAnchor:bg.leadingAnchor constant:16],
        [icon.centerYAnchor constraintEqualToAnchor:bg.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:48],
        [icon.heightAnchor constraintEqualToConstant:48],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:bg.topAnchor constant:10],
        [icon.bottomAnchor constraintLessThanOrEqualToAnchor:bg.bottomAnchor constant:-10],
        [titleLabel.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
        [titleLabel.topAnchor constraintEqualToAnchor:bg.topAnchor constant:10],
        [subtitleLabel.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
        [subtitleLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:2],
        [chevron.trailingAnchor constraintEqualToAnchor:bg.trailingAnchor constant:-16],
        [chevron.centerYAnchor constraintEqualToAnchor:bg.centerYAnchor],
        [chevron.widthAnchor constraintEqualToConstant:14],
    ]];
    if (ax && unpublished) {
        [constraints addObject:
            [subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:chevron.leadingAnchor constant:-8]];
        // AX 字号：徽标移到副标题下方整行排布，标题不被挤压截断
        [constraints addObjectsFromArray:@[
            [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:chevron.leadingAnchor constant:-8],
            [changeBadge.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
            [changeBadge.topAnchor constraintEqualToAnchor:subtitleLabel.bottomAnchor constant:8],
            [changeBadge.trailingAnchor constraintLessThanOrEqualToAnchor:chevron.leadingAnchor constant:-8],
            [changeBadge.bottomAnchor constraintEqualToAnchor:bg.bottomAnchor constant:-10],
        ]];
    } else {
        // 徽标在标题行时副标题避开徽标，不被底色盖住
        [constraints addObject:unpublished
            ? [subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:changeBadge.leadingAnchor constant:-8]
            : [subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:chevron.leadingAnchor constant:-8]];
        [constraints addObjectsFromArray:@[
            [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:changeBadge.leadingAnchor constant:-8],
            [changeBadge.trailingAnchor constraintLessThanOrEqualToAnchor:chevron.leadingAnchor constant:-8],
            [changeBadge.centerYAnchor constraintEqualToAnchor:titleLabel.centerYAnchor],
            [changeBadge.topAnchor constraintGreaterThanOrEqualToAnchor:bg.topAnchor constant:8],
            [subtitleLabel.bottomAnchor constraintEqualToAnchor:bg.bottomAnchor constant:-10],
        ]];
        if (!unpublished) {
            [constraints addObject:
                [changeBadge.widthAnchor constraintEqualToConstant:0]];
        }
    }
    [NSLayoutConstraint activateConstraints:constraints];
    return cell;
}

/// 「订阅的源」行：与我的源/仓库行同一规格（48 图标/16 粗标题/Footnote 副标题）
- (UITableViewCell *)subscribedFeedCellForFeed:(NSString *)feed {
    NSDictionary *meta = ABReposDict(self.feedMeta[feed]);
    NSURL *url = [NSURL URLWithString:feed ?: @""];
    NSString *originalName = ABReposString(meta[@"name"])
        ?: ABReposString(self.feedNames[feed]) ?: (url.host ?: feed);
    NSString *remark = [ABStore.shared remarkForFeed:feed];
    NSString *title = remark ?: originalName;
    NSString *host = url.host ?: feed;
    // 健康记录持久化：本轮内存失败优先，其次落盘失败，重启后坏源仍明显
    NSDictionary *health = [ABStore.shared healthForFeed:feed];
    NSString *failure = self.feedFailures[feed];
    if (failure.length == 0 &&
        [health[@"failure"] isKindOfClass:NSString.class])
        failure = health[@"failure"];
    BOOL disabled = [ABStore.shared isFeedDisabled:feed];
    BOOL failed = failure.length > 0 && !disabled;
    // 应用数：本轮 meta 优先，未拉到用上次成功记录（重启首帧也有数）
    NSNumber *count = [meta[@"count"] isKindOfClass:NSNumber.class]
        ? meta[@"count"]
        : ([health[@"appCount"] isKindOfClass:NSNumber.class]
               ? health[@"appCount"] : nil);
    NSMutableArray *bits = [NSMutableArray array];
    // 有备注时副行保留原名，一眼知道备注的是哪个源
    if (remark.length > 0 && ![originalName isEqualToString:remark])
        [bits addObject:originalName];
    if (count) {
        [bits addObject:count.integerValue == 0 && !failed
            ? @"暂无应用"
            : [NSString stringWithFormat:@"%ld 个应用",
                  (long)count.integerValue]];
    }
    NSString *syncText = [ABReposViewController syncTextForHealth:health];
    if (syncText.length > 0) [bits addObject:syncText];
    else if (!disabled && !failed) [bits addObject:@"尚未同步"];
    if (host.length > 0) [bits addObject:host];
    NSString *subtitle = [bits componentsJoinedByString:@" · "];
    if (failed) {
        // 第一行失败原因（红色），第二行上次同步/应用数/域名
        subtitle = [NSString stringWithFormat:@"同步失败：%@\n%@",
            failure, subtitle];
    }

    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;

    ABIconView *icon = [ABIconView new];
    icon.circular = YES; // 源头像圆形，占原本 48 位置
    // 头像回退链已在 meta 写入时算好（iconURL→首个应用，官方源=Alxa）
    NSString *iconURL = ABReposString(meta[@"iconURL"]);
    if (iconURL.length == 0 &&
        [feed isEqualToString:ABAltBridgeOfficialSourceURLString])
        iconURL = ABAltBridgeIconURLString;
    [icon setIconURL:iconURL.length > 0 ? [NSURL URLWithString:iconURL] : nil
                name:title tintHex:nil];
    icon.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = title;
    titleLabel.font = [UIFontMetrics.defaultMetrics
        scaledFontForFont:[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.numberOfLines = 1; // 长备注名截断，不挤右侧胶囊/箭头
    titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                forAxis:UILayoutConstraintAxisHorizontal];
    [titleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow
                                  forAxis:UILayoutConstraintAxisHorizontal];

    UILabel *subtitleLabel = [UILabel new];
    subtitleLabel.text = subtitle;
    subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    subtitleLabel.textColor = failed && !disabled ? ABTheme.statusErrorColor
                                     : ABTheme.secondaryTextColor;
    if (disabled) {
        titleLabel.textColor = ABTheme.secondaryTextColor;
        icon.alpha = 0.5;
        // 图标去色：停用状态靠颜色/明暗标识，不用开关
        CIFilter *desat = [CIFilter filterWithName:@"CIColorControls"];
        [desat setValue:@0.0 forKey:kCIInputSaturationKey];
        icon.layer.filters = @[desat];
    }
    subtitleLabel.adjustsFontForContentSizeCategory = YES;
    // 最多两行（失败原因+信息行），超长截断，不挤箭头
    subtitleLabel.numberOfLines = 2;
    subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [subtitleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                   forAxis:UILayoutConstraintAxisHorizontal];
    [subtitleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow
                                     forAxis:UILayoutConstraintAxisHorizontal];

    UIImageView *chevron = [[UIImageView alloc] initWithImage:
        [ABTheme symbol:@"chevron.right" pointSize:13
                 weight:UIImageSymbolWeightSemibold]];
    chevron.tintColor = ABTheme.secondaryTextColor;
    chevron.contentMode = UIViewContentModeCenter;
    chevron.translatesAutoresizingMaskIntoConstraints = NO;
    [chevron setContentCompressionResistancePriority:UILayoutPriorityRequired
                                             forAxis:UILayoutConstraintAxisHorizontal];
    [chevron setContentHuggingPriority:UILayoutPriorityRequired
                               forAxis:UILayoutConstraintAxisHorizontal];

    // 已停用胶囊：只在停用时出现，启用无任何标识（启停走左滑/详情）
    UIButtonConfiguration *badgeConfig =
        [UIButtonConfiguration filledButtonConfiguration];
    badgeConfig.title = @"已停用";
    badgeConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    badgeConfig.contentInsets = NSDirectionalEdgeInsetsMake(3, 8, 3, 8);
    badgeConfig.baseBackgroundColor =
        [UIColor.systemGrayColor colorWithAlphaComponent:0.18];
    badgeConfig.baseForegroundColor = ABTheme.secondaryTextColor;
    badgeConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
            NSMutableDictionary *updated = [attrs mutableCopy];
            updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                scaledFontForFont:[UIFont systemFontOfSize:11
                                                    weight:UIFontWeightSemibold]
                 maximumPointSize:14];
            return updated;
        };
    UIButton *disabledBadge = [UIButton buttonWithConfiguration:badgeConfig
                                                  primaryAction:nil];
    disabledBadge.userInteractionEnabled = NO;
    disabledBadge.titleLabel.numberOfLines = 1;
    disabledBadge.hidden = !disabled;
    disabledBadge.translatesAutoresizingMaskIntoConstraints = NO;
    [disabledBadge setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                   forAxis:UILayoutConstraintAxisHorizontal];
    [disabledBadge setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisHorizontal];
    if (disabled) chevron.alpha = 0.6;

    // 坏源明显标识：头像右下角红色警告标记 + 红色失败原因行
    UIImageView *warningBadge = nil;
    if (failed) {
        UIImageSymbolConfiguration *palette =
            [UIImageSymbolConfiguration configurationWithPaletteColors:
                @[UIColor.whiteColor, UIColor.systemRedColor]];
        UIImageSymbolConfiguration *size =
            [UIImageSymbolConfiguration configurationWithPointSize:20
                weight:UIImageSymbolWeightSemibold];
        warningBadge = [[UIImageView alloc] initWithImage:
            [[UIImage systemImageNamed:@"exclamationmark.circle.fill"]
                imageByApplyingSymbolConfiguration:
                    [size configurationByApplyingConfiguration:palette]]];
        warningBadge.backgroundColor = UIColor.systemBackgroundColor;
        warningBadge.layer.cornerRadius = 11;
        warningBadge.clipsToBounds = YES;
        warningBadge.translatesAutoresizingMaskIntoConstraints = NO;
        warningBadge.isAccessibilityElement = NO;
    }
    cell.accessibilityLabel = [NSString stringWithFormat:@"%@%@，%@",
        title, disabled ? @"，已停用" : @"",
        [subtitle stringByReplacingOccurrencesOfString:@"\n"
                                                   withString:@"，"]];

    [cell.contentView addSubview:icon];
    if (warningBadge) [cell.contentView addSubview:warningBadge];
    [cell.contentView addSubview:titleLabel];
    [cell.contentView addSubview:subtitleLabel];
    [cell.contentView addSubview:disabledBadge];
    [cell.contentView addSubview:chevron];
    NSMutableArray<NSLayoutConstraint *> *feedConstraints =
        [NSMutableArray array];
    if (warningBadge) {
        [feedConstraints addObjectsFromArray:@[
            [warningBadge.widthAnchor constraintEqualToConstant:22],
            [warningBadge.heightAnchor constraintEqualToConstant:22],
            [warningBadge.trailingAnchor
                constraintEqualToAnchor:icon.trailingAnchor constant:3],
            [warningBadge.bottomAnchor
                constraintEqualToAnchor:icon.bottomAnchor constant:3],
        ]];
    }
    [NSLayoutConstraint activateConstraints:feedConstraints];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [icon.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:48],
        [icon.heightAnchor constraintEqualToConstant:48],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:cell.contentView.topAnchor constant:10],
        [icon.bottomAnchor constraintLessThanOrEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
        [titleLabel.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
        [titleLabel.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
        // 标题避开已停用胶囊（隐藏时宽 0），副标题避开箭头；长文本区内截断
        [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:disabledBadge.leadingAnchor constant:-8],
        [subtitleLabel.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
        [subtitleLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:2],
        [subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:chevron.leadingAnchor constant:-8],
        [subtitleLabel.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
        [chevron.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [chevron.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
        [chevron.widthAnchor constraintEqualToConstant:14],
        [chevron.heightAnchor constraintEqualToConstant:20],
        [disabledBadge.trailingAnchor constraintEqualToAnchor:chevron.leadingAnchor constant:-8],
        [disabledBadge.centerYAnchor constraintEqualToAnchor:titleLabel.centerYAnchor],
    ]];
    if (!disabled) {
        [disabledBadge.widthAnchor constraintEqualToConstant:0].active = YES;
    }
    cell.separatorInset = UIEdgeInsetsMake(0, 76, 0, 0); // 16+48+12，与标题左边缘对齐
    return cell;
}

- (UITableViewCell *)placeholderCell:(NSString *)text {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIListContentConfiguration *content = [UIListContentConfiguration cellConfiguration];
    content.text = text;
    content.textProperties.color = ABTheme.secondaryTextColor;
    content.textProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    content.textProperties.numberOfLines = 0;
    content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(10, 16, 10, 16);
    cell.contentConfiguration = content;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == 0) return; // 分区标题行
    NSInteger item = indexPath.row - 1;
    switch ([self kindAtSection:indexPath.section]) {
        case ABSectionPublish:
            [self.navigationController pushViewController:
                [ABLocalPublishViewController new] animated:YES];
            break;
        case ABSectionTools:
            [self exportTapped];
            break;
        case ABSectionMySources: {
            ABReposViewController *detail =
                [[ABReposViewController alloc] initWithDetailPage];
            [self.navigationController pushViewController:detail animated:YES];
            break;
        }
        case ABSectionSubscribed: {
            NSArray<NSString *> *feeds = ABStore.shared.localFeeds;
            if (item < 0 || item >= (NSInteger)feeds.count)
                break; // 空状态只指路 + 菜单，不重复放推荐源入口
            NSString *feed = feeds[item];
            NSDictionary *meta = ABReposDict(self.feedMeta[feed]);
            ABFeedDetailViewController *detail =
                [ABFeedDetailViewController new];
            detail.feedURL = feed;
            NSURL *url = [NSURL URLWithString:feed ?: @""];
            detail.feedName = ABReposString(meta[@"name"])
                ?: ABReposString(self.feedNames[feed]) ?: (url.host ?: feed);
            id group = meta[@"group"];
            detail.group = [group isKindOfClass:ABFeedGroup.class] ? group : nil;
            __weak typeof(self) weakSelf = self;
            detail.onUnsubscribe = ^{
                [weakSelf unsubscribeFeed:feed
                                     name:[weakSelf displayNameForFeed:feed]
                                indexPath:nil];
            };
            [self.navigationController pushViewController:detail animated:YES];
            break;
        }
        case ABSectionRepos: {
            NSArray<NSString *> *repos = ABStore.shared.localRepos;
            if (item >= 0 && item < (NSInteger)repos.count)
                [self showRepoActions:repos[item] indexPath:indexPath];
            break;
        }
        case ABSectionCurated: {
            NSArray<NSDictionary *> *refs = ABStore.shared.curatedRefs;
            if (item < 0 || item >= (NSInteger)refs.count) break;
            ABSourceApp *app = [self curatedAppForRef:refs[item]];
            ABAppDetailViewController *detail =
                [[ABAppDetailViewController alloc] initWithApp:app];
            detail.sourceName = app.curatedFeedName;
            [self.navigationController pushViewController:detail
                                                 animated:YES];
            break;
        }
    }
}

- (void)showRepoActions:(NSString *)repo indexPath:(NSIndexPath *)indexPath {
    // 失败/空状态原因只放 message 短句，不进标题、不放长文案
    NSString *failure = self.repoFailures[repo.lowercaseString];
    ABSourceApp *app = self.appsByRepo[repo.lowercaseString];
    NSString *reason = failure.length > 0
        ? [NSString stringWithFormat:@"拉取失败：%@", failure]
        : app.emptyReason;
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:repo
                         message:[ABReposViewController shortReason:reason]
                  preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"重试"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [weakSelf retryFetch];
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"复制仓库地址"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [weakSelf ab_copyText:[@"https://github.com/" stringByAppendingString:repo]
                            toast:@"仓库地址已复制"];
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"删除仓库"
        style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            [weakSelf deleteRepo:repo indexPath:nil];
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
    sheet.popoverPresentationController.sourceView = cell;
    sheet.popoverPresentationController.sourceRect = cell.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - 删除 / 取消订阅（可撤销）

- (NSString *)originalNameForFeed:(NSString *)feed {
    return ABReposString(ABReposDict(self.feedMeta[feed])[@"name"])
        ?: ABReposString(self.feedNames[feed])
        ?: ([NSURL URLWithString:feed ?: @""].host ?: feed);
}
- (NSString *)displayNameForFeed:(NSString *)feed {
    return [ABStore.shared displayNameForFeed:feed
                                 originalName:[self originalNameForFeed:feed]];
}

/// 删除前整份快照：名单顺序、源信息、失败状态、计数都原样恢复
- (NSDictionary *)captureUndoSnapshot {
    return @{
        @"repos": ABStore.shared.localRepos ?: @[],
        @"feeds": ABStore.shared.localFeeds ?: @[],
        @"feedMeta": [self.feedMeta copy] ?: @{},
        @"feedNames": [self.feedNames copy] ?: @{},
        @"repoFailures": self.repoFailures ?: @{},
        @"feedFailures": self.feedFailures ?: @{},
        @"appsByRepo": self.appsByRepo ?: @{},
        @"repoAppCount": @(self.repoAppCount),
        @"repoAppsLoaded": @(self.repoAppsLoaded),
        @"curatedRefs": ABStore.shared.curatedRefs ?: @[],
        @"curatedApps": self.curatedApps ?: @[],
    };
}

- (void)dismissUndoBar {
    self.undoToken++; // 作废待触发的自动消失计时
    [self.undoBar removeFromSuperview];
    self.undoBar = nil;
    self.undoSnapshot = nil;
}

/// 底部撤销条：原生厚材质胶囊 + 文案 +「撤销」，5 秒后自动消失。
/// 只保留最近一次删除，新的删除会顶掉旧的（旧的即成定局）。
- (void)showUndoBarWithMessage:(NSString *)message snapshot:(NSDictionary *)snapshot {
    [self dismissUndoBar];
    self.undoSnapshot = snapshot;
    NSUInteger token = ++self.undoToken;
    // 本页 view 就是 tableView，条挂导航视图才不会跟着列表滚动
    UIView *host = self.navigationController.view ?: self.view.window ?: self.view;

    UIVisualEffectView *bar = [[UIVisualEffectView alloc] initWithEffect:
        [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterial]];
    bar.layer.cornerRadius = 24;
    bar.layer.cornerCurve = kCACornerCurveContinuous;
    bar.clipsToBounds = YES;
    bar.layer.borderWidth = 0.5;
    bar.layer.borderColor = [UIColor.separatorColor colorWithAlphaComponent:0.5].CGColor;
    bar.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *label = [UILabel new];
    label.text = message;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    label.textColor = UIColor.labelColor;
    label.numberOfLines = 0;
    label.adjustsFontForContentSizeCategory = YES;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                           forAxis:UILayoutConstraintAxisHorizontal];

    UIButton *undo = [UIButton buttonWithType:UIButtonTypeSystem];
    [undo setTitle:@"撤销" forState:UIControlStateNormal];
    undo.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    undo.titleLabel.adjustsFontForContentSizeCategory = YES;
    undo.tintColor = ABTheme.accentColor;
    [undo addTarget:self action:@selector(performUndo)
        forControlEvents:UIControlEventTouchUpInside];
    undo.translatesAutoresizingMaskIntoConstraints = NO;
    [undo setContentCompressionResistancePriority:UILayoutPriorityRequired
                                          forAxis:UILayoutConstraintAxisHorizontal];

    [bar.contentView addSubview:label];
    [bar.contentView addSubview:undo];
    [host addSubview:bar];
    [NSLayoutConstraint activateConstraints:@[
        [bar.centerXAnchor constraintEqualToAnchor:host.centerXAnchor],
        [bar.bottomAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.bottomAnchor
                                         constant:-16],
        [bar.leadingAnchor constraintGreaterThanOrEqualToAnchor:host.leadingAnchor
                                                       constant:16],
        [bar.trailingAnchor constraintLessThanOrEqualToAnchor:host.trailingAnchor
                                                      constant:-16],
        [label.leadingAnchor constraintEqualToAnchor:bar.contentView.leadingAnchor
                                            constant:18],
        [label.topAnchor constraintEqualToAnchor:bar.contentView.topAnchor constant:13],
        [label.bottomAnchor constraintEqualToAnchor:bar.contentView.bottomAnchor
                                           constant:-13],
        [undo.leadingAnchor constraintEqualToAnchor:label.trailingAnchor constant:14],
        [undo.trailingAnchor constraintEqualToAnchor:bar.contentView.trailingAnchor
                                            constant:-18],
        [undo.centerYAnchor constraintEqualToAnchor:bar.contentView.centerYAnchor],
        [undo.heightAnchor constraintGreaterThanOrEqualToConstant:44],
        [undo.widthAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];
    self.undoBar = bar;
    // VoiceOver 播报且延长停留，避免不知道能撤销就消失
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
        [message stringByAppendingString:@"，可点按撤销"]);
    NSTimeInterval undoDuration = UIAccessibilityIsVoiceOverRunning() ? 10 : 5;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(undoDuration * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (token == weakSelf.undoToken) [weakSelf dismissUndoBar];
    });
}

- (void)performUndo {
    NSDictionary *snapshot = ABReposDict(self.undoSnapshot);
    if (snapshot.count == 0) return; // 无快照不恢复、不报成功震动
    [self dismissUndoBar];
    ABStore.shared.localRepos = ABReposArray(snapshot[@"repos"]);
    ABStore.shared.localFeeds = ABReposArray(snapshot[@"feeds"]);
    if ([snapshot[@"curatedRefs"] isKindOfClass:NSArray.class])
        ABStore.shared.curatedRefs = snapshot[@"curatedRefs"];
    if ([snapshot[@"curatedApps"] isKindOfClass:NSArray.class])
        self.curatedApps = snapshot[@"curatedApps"];
    [ABLocalSource invalidateCache];
    self.feedMeta = [ABReposDict(snapshot[@"feedMeta"]) mutableCopy];
    self.feedNames = [ABReposDict(snapshot[@"feedNames"]) mutableCopy];
    self.repoFailures = ABReposDict(snapshot[@"repoFailures"]);
    self.feedFailures = ABReposDict(snapshot[@"feedFailures"]);
    self.appsByRepo = ABReposDict(snapshot[@"appsByRepo"]);
    self.repoAppCount = [snapshot[@"repoAppCount"] respondsToSelector:@selector(integerValue)]
        ? [snapshot[@"repoAppCount"] integerValue] : -1;
    self.repoAppsLoaded = [snapshot[@"repoAppsLoaded"] respondsToSelector:@selector(boolValue)]
        && [snapshot[@"repoAppsLoaded"] boolValue];
    [self reloadTable];
    [self fetchFeedNamesForFeeds:ABStore.shared.localFeeds];
    [self fetchGroupedForce:NO toastFailures:NO];
    [ABTheme successHaptic];
    [ABToast show:@"已恢复" inView:self.view];
}

/// 移除精选引用（左滑/编辑删除），可撤销；已发布的源不受影响
- (void)removeCuratedRef:(NSDictionary *)ref
               indexPath:(nullable NSIndexPath *)indexPath {
    NSDictionary *snapshot = [self captureUndoSnapshot];
    if (![ABStore.shared removeCuratedRef:ref]) { [self reloadTable]; return; }
    [ABLocalSource invalidateCache];
    self.curatedApps = [self.curatedApps filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:
            ^BOOL(ABSourceApp *app, NSDictionary *bindings) {
                return !([app.curatedFeedURL isEqualToString:ref[@"feedURL"]] &&
                         [app.curatedIdentity isEqualToString:ref[@"identity"]]);
            }]];
    if (self.repoAppCount > 0) self.repoAppCount--;
    if (indexPath && ABStore.shared.curatedRefs.count > 0) {
        __weak typeof(self) weakSelf = self;
        [self.tableView performBatchUpdates:^{
            [weakSelf.tableView deleteRowsAtIndexPaths:@[indexPath]
                                      withRowAnimation:UITableViewRowAnimationAutomatic];
        } completion:^(BOOL finished) {
            [weakSelf reloadTable];
        }];
    } else {
        [self reloadTable];
    }
    [self fetchGroupedForce:NO toastFailures:NO];
    [self showUndoBarWithMessage:@"已移除精选应用，已发布的源不受影响"
                        snapshot:snapshot];
}

/// indexPath 非空 = 编辑模式删行（保留删行动画）；空 = 左滑/菜单/详情页直接删
- (void)deleteRepo:(NSString *)repo indexPath:(nullable NSIndexPath *)indexPath {
    NSMutableArray *repos = [self mutableRepos];
    if (![repos containsObject:repo]) { [self reloadTable]; return; }
    NSDictionary *snapshot = [self captureUndoSnapshot];
    [repos removeObject:repo];
    NSMutableDictionary *appsByRepo = [self.appsByRepo mutableCopy];
    BOOL hadApp = appsByRepo[repo.lowercaseString] != nil;
    [appsByRepo removeObjectForKey:repo.lowercaseString];
    self.appsByRepo = appsByRepo;
    if (hadApp && self.repoAppCount > 0) self.repoAppCount--;
    [self saveRepos:repos feeds:ABStore.shared.localFeeds
              toast:nil reload:indexPath == nil];
    if (indexPath) {
        if (repos.count == 0) {
            [self reloadTable]; // 删到 0 切占位行，不能 deleteRows
        } else {
            __weak typeof(self) weakSelf = self;
            [self.tableView performBatchUpdates:^{
                [weakSelf.tableView deleteRowsAtIndexPaths:@[indexPath]
                                          withRowAnimation:UITableViewRowAnimationAutomatic];
            } completion:^(BOOL finished) {
                [weakSelf reloadTable]; // 同步分区头计数
            }];
        }
    }
    [self fetchGroupedForce:NO toastFailures:NO];
    [self showUndoBarWithMessage:@"已删除仓库，已发布的源不受影响"
                        snapshot:snapshot];
}

- (void)unsubscribeFeed:(NSString *)feed
                   name:(nullable NSString *)name
              indexPath:(nullable NSIndexPath *)indexPath {
    NSMutableArray *feeds = [self mutableFeeds];
    if (![feeds containsObject:feed]) { [self reloadTable]; return; }
    NSDictionary *snapshot = [self captureUndoSnapshot];
    [feeds removeObject:feed];
    // saveRepos 会连带清掉这个源的信息/失败状态，撤销时靠快照原样恢复
    [self saveRepos:ABStore.shared.localRepos feeds:feeds
              toast:nil reload:indexPath == nil];
    if (indexPath) {
        if (feeds.count == 0) {
            [self reloadTable];
        } else {
            __weak typeof(self) weakSelf = self;
            [self.tableView performBatchUpdates:^{
                [weakSelf.tableView deleteRowsAtIndexPaths:@[indexPath]
                                          withRowAnimation:UITableViewRowAnimationAutomatic];
            } completion:^(BOOL finished) {
                [weakSelf reloadTable];
            }];
        }
    }
    [self fetchGroupedForce:NO toastFailures:NO];
    NSString *message = name.length > 0
        ? [NSString stringWithFormat:@"已取消订阅「%@」", name]
        : @"已取消订阅";
    [self showUndoBarWithMessage:message snapshot:snapshot];
}

#pragma mark - 编辑（排序 / 删除）

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row == 0) return NO; // 分区标题行
    switch ([self kindAtSection:indexPath.section]) {
        case ABSectionRepos:
            return ABStore.shared.localRepos.count > 0;
        case ABSectionSubscribed:
            return ABStore.shared.localFeeds.count > 0;
        case ABSectionCurated:
            return ABStore.shared.curatedRefs.count > 0;
        default:
            return NO;
    }
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView
           editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    return [self tableView:tableView canEditRowAtIndexPath:indexPath]
        ? UITableViewCellEditingStyleDelete : UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)tableView
    shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)indexPath {
    return [self tableView:tableView canEditRowAtIndexPath:indexPath];
}

- (void)tableView:(UITableView *)tableView
    commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
     forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) return;
    ABSectionKind kind = [self kindAtSection:indexPath.section];
    NSInteger item = indexPath.row - 1;
    if (kind == ABSectionRepos) {
        NSArray<NSString *> *repos = ABStore.shared.localRepos;
        if (item < 0 || item >= (NSInteger)repos.count) {
            [self reloadTable];
            return;
        }
        [self deleteRepo:repos[item] indexPath:indexPath];
    } else if (kind == ABSectionCurated) {
        NSArray<NSDictionary *> *refs = ABStore.shared.curatedRefs;
        if (item < 0 || item >= (NSInteger)refs.count) {
            [self reloadTable];
            return;
        }
        [self removeCuratedRef:refs[item] indexPath:indexPath];
    } else if (kind == ABSectionSubscribed) {
        NSArray<NSString *> *feeds = ABStore.shared.localFeeds;
        if (item < 0 || item >= (NSInteger)feeds.count) {
            [self reloadTable];
            return;
        }
        NSString *feed = feeds[item];
        [self unsubscribeFeed:feed name:[self displayNameForFeed:feed]
                    indexPath:indexPath];
    }
}

- (BOOL)tableView:(UITableView *)tableView canMoveRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row == 0) return NO; // 分区标题行
    if ([self kindAtSection:indexPath.section] != ABSectionRepos) return NO;
    return ABStore.shared.localRepos.count > 1;
}

- (NSIndexPath *)tableView:(UITableView *)tableView
    targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)sourceIndexPath
                         toProposedIndexPath:(NSIndexPath *)proposedDestinationIndexPath {
    // 只在本区内排序，且不能拖到分区标题行（row 0）之前
    if (proposedDestinationIndexPath.section != sourceIndexPath.section)
        return sourceIndexPath;
    NSInteger maxRow = (NSInteger)ABStore.shared.localRepos.count;
    NSInteger row = MIN(MAX(proposedDestinationIndexPath.row, 1), maxRow);
    return [NSIndexPath indexPathForRow:row
                              inSection:sourceIndexPath.section];
}

- (void)tableView:(UITableView *)tableView
    moveRowAtIndexPath:(NSIndexPath *)sourceIndexPath
           toIndexPath:(NSIndexPath *)destinationIndexPath {
    NSMutableArray *repos = [self mutableRepos];
    NSInteger from = sourceIndexPath.row - 1;
    NSInteger to = destinationIndexPath.row - 1;
    if (from < 0 || from >= (NSInteger)repos.count ||
        to < 0 || to >= (NSInteger)repos.count) return;
    NSString *repo = repos[from];
    [repos removeObjectAtIndex:from];
    [repos insertObject:repo atIndex:to];
    // 拖动中不重载表格，避免打断排序动画
    [self saveRepos:repos feeds:ABStore.shared.localFeeds toast:nil reload:NO];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    ABSectionKind kind = [self kindAtSection:indexPath.section];
    NSInteger item = indexPath.row - 1;
    __weak typeof(self) weakSelf = self;
    if (kind == ABSectionRepos && item >= 0 &&
        item < (NSInteger)ABStore.shared.localRepos.count) {
        NSString *repo = ABStore.shared.localRepos[item];
        UIContextualAction *delete = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleDestructive
                                title:@"删除"
                              handler:^(UIContextualAction *action, UIView *sourceView,
                                        void (^completion)(BOOL)) {
            completion(YES);
            [weakSelf deleteRepo:repo indexPath:nil];
        }];
        delete.image = [UIImage systemImageNamed:@"trash"];
        UISwipeActionsConfiguration *swipeConfig =
            [UISwipeActionsConfiguration configurationWithActions:@[delete]];
        // 破坏性操作不全滑直接执行，避免误滑删除
        swipeConfig.performsFirstActionWithFullSwipe = NO;
        return swipeConfig;
    }
    if (kind == ABSectionCurated) {
        NSArray<NSDictionary *> *refs = ABStore.shared.curatedRefs;
        if (item < 0 || item >= (NSInteger)refs.count) return nil;
        NSDictionary *ref = refs[item];
        UIContextualAction *delete = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleDestructive
                                title:@"移除"
                              handler:^(UIContextualAction *action, UIView *sourceView,
                                        void (^completion)(BOOL)) {
            completion(YES);
            [weakSelf removeCuratedRef:ref indexPath:nil];
        }];
        delete.image = [UIImage systemImageNamed:@"trash"];
        UISwipeActionsConfiguration *swipeConfig =
            [UISwipeActionsConfiguration configurationWithActions:@[delete]];
        // 破坏性操作不全滑直接执行，避免误滑删除
        swipeConfig.performsFirstActionWithFullSwipe = NO;
        return swipeConfig;
    }
    if (kind == ABSectionSubscribed) {
        NSArray<NSString *> *feeds = ABStore.shared.localFeeds;
        if (item < 0 || item >= (NSInteger)feeds.count)
            return nil;
        NSString *feed = feeds[item];
        UIContextualAction *delete = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleDestructive
                                title:@"取消订阅"
                              handler:^(UIContextualAction *action, UIView *sourceView,
                                        void (^completion)(BOOL)) {
            completion(YES);
            [weakSelf unsubscribeFeed:feed
                                 name:[weakSelf displayNameForFeed:feed]
                            indexPath:nil];
        }];
        delete.image = [UIImage systemImageNamed:@"trash"];
        BOOL feedDisabled = [ABStore.shared isFeedDisabled:feed];
        UIContextualAction *toggleAction = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleNormal
                                title:feedDisabled ? @"启用" : @"停用"
                              handler:^(UIContextualAction *action, UIView *sourceView,
                                        void (^completion)(BOOL)) {
            completion(YES);
            [ABStore.shared setFeed:feed disabled:!feedDisabled];
            [weakSelf reloadTable];
            [ABToast show:feedDisabled ? @"已启用，商店将显示此源"
                                       : @"已停用，商店不再显示此源"
                   inView:weakSelf.view];
        }];
        toggleAction.image = [UIImage systemImageNamed:
            feedDisabled ? @"eye" : @"eye.slash"];
        toggleAction.backgroundColor = feedDisabled
            ? UIColor.systemBlueColor : UIColor.systemOrangeColor;
        UIContextualAction *retry = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleNormal
                                title:@"重试"
                              handler:^(UIContextualAction *action, UIView *sourceView,
                                        void (^completion)(BOOL)) {
            completion(YES);
            [weakSelf retryFetch];
        }];
        retry.image = [UIImage systemImageNamed:@"arrow.clockwise"];
        retry.backgroundColor = UIColor.systemBlueColor;
        UIContextualAction *remarkAction = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleNormal
                                title:@"备注"
                              handler:^(UIContextualAction *action, UIView *sourceView,
                                        void (^completion)(BOOL)) {
            completion(YES);
            [ABFeedRemark editFeed:feed
                      originalName:[weakSelf originalNameForFeed:feed]
                fromViewController:weakSelf
                          onChange:^{ [weakSelf reloadTable]; }];
        }];
        remarkAction.image = [UIImage systemImageNamed:@"pencil"];
        remarkAction.backgroundColor = UIColor.systemIndigoColor;
        NSMutableArray *actions = [NSMutableArray arrayWithObjects:
            delete, toggleAction, remarkAction, nil];
        // 重试只在同步失败时出现，避免左滑一排按钮
        if (weakSelf.feedFailures[feed].length > 0)
            [actions addObject:retry];
        UISwipeActionsConfiguration *swipeConfig =
            [UISwipeActionsConfiguration configurationWithActions:actions];
        // 破坏性操作不全滑直接执行，避免误滑删除
        swipeConfig.performsFirstActionWithFullSwipe = NO;
        return swipeConfig;
    }
    return nil;
}

@end


#pragma mark - 订阅的源详情

@interface ABFeedDetailViewController () <UISearchResultsUpdating, UISearchBarDelegate>
@property (nonatomic, assign) BOOL loading;
/// 动态区展开全部（默认最新 3 条）
@property (nonatomic, assign) BOOL newsExpanded;
/// 源内分类筛选（nil = 全部）
@property (nonatomic, copy, nullable) NSString *selectedCategory;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, strong, nullable) NSError *loadError;
/// 批量添加模式：勾选应用后一键加进我的源（智能识别分流）
@property (nonatomic, assign) BOOL selecting;
@property (nonatomic, strong) NSMutableSet<NSString *> *selectedIdentities;
@property (nonatomic, strong, nullable) UIButton *selectCapsuleButton;
@property (nonatomic, strong, nullable) UIBarButtonItem *selectAllButton;
@property (nonatomic, strong, nullable) UIBarButtonItem *addSelectedButton;
@end

@implementation ABFeedDetailViewController

- (instancetype)init {
    // 与商店/详情同一语言：plain + systemBackground，标题普通行不吸顶
    return [super initWithStyle:UITableViewStylePlain];
}

- (NSArray<ABSourceApp *> *)allApps {
    return self.group.apps ?: @[];
}

/// 源内分类（按出现顺序去重；无类别记「未分类」）
- (NSArray<NSString *> *)categories {
    NSMutableArray *result = [NSMutableArray array];
    for (ABSourceApp *app in [self allApps]) {
        NSString *category = app.displayCategory ?: @"未分类";
        if (![result containsObject:category]) [result addObject:category];
    }
    return result;
}

- (BOOL)isFiltering {
    NSString *text = [self.searchController.searchBar.text
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return text.length > 0 || self.selectedCategory.length > 0;
}

/// 当前展示应用：分类 chips + 源内搜索共同过滤
- (NSArray<ABSourceApp *> *)apps {
    NSArray<ABSourceApp *> *apps = [self allApps];
    if (self.selectedCategory.length > 0) {
        NSString *selected = self.selectedCategory;
        apps = [apps filteredArrayUsingPredicate:
            [NSPredicate predicateWithBlock:
                ^BOOL(ABSourceApp *app, NSDictionary *bindings) {
                    return [(app.displayCategory ?: @"未分类")
                        isEqualToString:selected];
                }]];
    }
    NSString *text = [self.searchController.searchBar.text
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (text.length > 0) {
        NSArray<NSString *> *words = [text
            componentsSeparatedByCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet];
        apps = [apps filteredArrayUsingPredicate:
            [NSPredicate predicateWithBlock:
                ^BOOL(ABSourceApp *app, NSDictionary *bindings) {
                    NSMutableArray *fields = [NSMutableArray array];
                    for (NSString *field in @[app.name ?: @"",
                            app.subtitle ?: @"", app.developerName ?: @"",
                            app.bundleIdentifier ?: @"",
                            app.displayCategory ?: @""])
                        if (field.length > 0) [fields addObject:field];
                    for (NSString *word in words) {
                        if (word.length == 0) continue;
                        BOOL hit = NO;
                        for (NSString *field in fields)
                            if ([field localizedCaseInsensitiveContainsString:word])
                                { hit = YES; break; }
                        if (!hit) return NO;
                    }
                    return YES;
                }]];
    }
    return apps;
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self.tableView reloadData];
}

/// 显示名：备注优先，无备注原名（feedName 始终存原名）
- (NSString *)displayFeedName {
    return [ABStore.shared displayNameForFeed:self.feedURL
                                 originalName:self.feedName];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [self displayFeedName];
    self.navigationItem.largeTitleDisplayMode =
        UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorColor = UIColor.separatorColor;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72;
    [self.tableView registerClass:ABAppCell.class forCellReuseIdentifier:@"app"];
    self.selectedIdentities = [NSMutableSet set];
    // 源内搜索：只搜这个源的应用（名称/副标题/开发者/Bundle ID/类别）
    self.searchController = [[UISearchController alloc]
        initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.searchBar.delegate = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.placeholder = @"搜索这个源的应用";
    self.searchController.searchBar.autocapitalizationType =
        UITextAutocapitalizationTypeNone;
    self.searchController.searchBar.autocorrectionType =
        UITextAutocorrectionTypeNo;
    self.tableView.keyboardDismissMode =
        UIScrollViewKeyboardDismissModeInteractive;
    self.navigationItem.searchController = self.searchController;
    self.definesPresentationContext = YES;
    __weak typeof(self) weakSelf = self;
    // 入口做成灰底胶囊，比纯文字显眼；与详情「加入我的源」同规格
    UIButtonConfiguration *selectConfig =
        [UIButtonConfiguration grayButtonConfiguration];
    selectConfig.title = @"批量添加";
    selectConfig.image = [UIImage systemImageNamed:@"plus"];
    selectConfig.imagePadding = 4;
    selectConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    selectConfig.contentInsets = NSDirectionalEdgeInsetsMake(11, 12, 11, 12);
    { UIBackgroundConfiguration *bg = selectConfig.background;
      bg.backgroundInsets = NSDirectionalEdgeInsetsMake(5, 0, 5, 0);
      selectConfig.background = bg; } // 热区44视觉不变
    selectConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
            NSMutableDictionary *updated = [attrs mutableCopy];
            updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                scaledFontForFont:[UIFont systemFontOfSize:15
                                                    weight:UIFontWeightSemibold]
                 maximumPointSize:17];
            return updated;
        };
    self.selectCapsuleButton = [UIButton buttonWithConfiguration:selectConfig
        primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            [weakSelf toggleSelecting];
        }]];
    self.selectCapsuleButton.accessibilityLabel = @"批量添加到我的源";
    UIBarButtonItem *selectItem = [[UIBarButtonItem alloc]
        initWithCustomView:self.selectCapsuleButton];
    self.navigationItem.rightBarButtonItems = @[selectItem];
    [self ab_installHelpButtonWithTitle:@"订阅的源说明"
                       sectionsProvider:^NSArray<NSDictionary *> *{
        return @[
            @{@"title": @"源地址",
              @"message": @"点源地址行可复制，粘贴到其他客户端也能订阅同一个源。"},
            @{@"title": @"添加到我的源",
              @"message": @"点「批量添加」勾选（可全选），或在应用详情/长按菜单添加。带 GitHub 仓库的应用自动转仓库收录、从 Release 跟随更新；没有仓库的按精选引用跟随这个源更新。发布我的源时都会一并带上。"},
            @{@"title": @"动态与分类",
              @"message": @"源作者发布的公告在「动态」区，默认最新 3 条可展开；点带应用的动态跳到该应用。应用区上方分类标签与顶部搜索框只过滤这个源。"},
            @{@"title": @"取消订阅",
              @"message": @"取消后这个源的应用将不再合并进商店；已精选的应用保留最后一次数据。"},
        ];
    }];
    // About 字段缺失（旧数据只带了应用）时现拉一次补齐
    if (!self.group || (!self.group.headerURL && !self.group.subtitle &&
                        !self.group.sourceDescription && !self.group.website))
        [self loadApps];
}

#pragma mark - 批量添加（智能识别）

- (void)toggleSelecting {
    self.selecting = !self.selecting;
    [self.selectedIdentities removeAllObjects];
    UIButtonConfiguration *config = self.selectCapsuleButton.configuration;
    config.title = self.selecting ? @"取消" : @"批量添加";
    config.image = [UIImage systemImageNamed:
        self.selecting ? @"xmark" : @"plus"];
    self.selectCapsuleButton.configuration = config;
    [self updateAddSelectedButton];
    self.navigationController.toolbarHidden = !self.selecting;
    [self.tableView reloadData];
}

/// 可勾选的应用（已在我的源的两种形态都不可重复选）
- (NSArray<ABSourceApp *> *)selectableApps {
    NSMutableArray<ABSourceApp *> *apps = [NSMutableArray array];
    for (ABSourceApp *app in self.apps)
        if (![ABCuratedActions isInMySourceApp:app]) [apps addObject:app];
    return apps;
}

- (void)selectAllTapped {
    NSArray<ABSourceApp *> *selectable = [self selectableApps];
    if (self.selectedIdentities.count >= selectable.count &&
        selectable.count > 0) {
        [self.selectedIdentities removeAllObjects];
    } else {
        for (ABSourceApp *app in selectable)
            [self.selectedIdentities addObject:app.curatedIdentity];
    }
    [ABTheme selectionHaptic];
    [self updateAddSelectedButton];
    [self.tableView reloadData];
}

- (void)updateAddSelectedButton {
    NSString *title = self.selectedIdentities.count > 0
        ? [NSString stringWithFormat:@"添加到我的源 · %lu",
           (unsigned long)self.selectedIdentities.count]
        : @"添加到我的源";
    if (!self.addSelectedButton) {
        self.selectAllButton = [[UIBarButtonItem alloc]
            initWithTitle:@"全选" style:UIBarButtonItemStylePlain
                   target:self action:@selector(selectAllTapped)];
        self.addSelectedButton = [[UIBarButtonItem alloc]
            initWithTitle:title style:UIBarButtonItemStyleDone
                   target:self action:@selector(addSelectedTapped)];
        UIBarButtonItem *flex = [[UIBarButtonItem alloc]
            initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace
                                 target:nil action:nil];
        self.toolbarItems = @[self.selectAllButton, flex,
                              self.addSelectedButton];
    }
    NSArray<ABSourceApp *> *selectable = [self selectableApps];
    self.selectAllButton.title =
        (selectable.count > 0 &&
         self.selectedIdentities.count >= selectable.count)
            ? @"取消全选" : @"全选";
    self.selectAllButton.enabled = selectable.count > 0;
    self.addSelectedButton.title = title;
    self.addSelectedButton.enabled = self.selectedIdentities.count > 0;
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // 离开本页收起批量工具栏，不影响其他页面
    if (self.selecting) self.navigationController.toolbarHidden = YES;
}

- (void)addSelectedTapped {
    NSMutableArray<ABSourceApp *> *selected = [NSMutableArray array];
    for (ABSourceApp *app in self.apps)
        if ([self.selectedIdentities containsObject:app.curatedIdentity])
            [selected addObject:app];
    if (selected.count == 0) return;
    self.addSelectedButton.enabled = NO;
    self.addSelectedButton.title = @"添加中…";
    self.selectAllButton.enabled = NO;
    __weak typeof(self) weakSelf = self;
    [ABCuratedActions addApps:selected feedURL:self.feedURL
                     feedName:self.feedName
                   completion:^(NSInteger repoCount, NSInteger curatedCount,
                                NSInteger existingCount) {
        if (repoCount + curatedCount > 0) [ABTheme successHaptic];
        [ABToast show:[NSString stringWithFormat:
            @"已添加：%ld 个转仓库收录 · %ld 个精选引用 · %ld 个已存在",
            (long)repoCount, (long)curatedCount, (long)existingCount]
               inView:weakSelf.view];
        if (weakSelf.selecting) [weakSelf toggleSelecting];
    }];
}

- (void)loadApps {
    if (self.loading) return;
    NSURL *url = [NSURL URLWithString:self.feedURL ?: @""];
    if (!url) return;
    self.loading = YES;
    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [NSURLSession.sharedSession
        dataTaskWithURL:url
      completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.loading = NO;
            id json = data
                ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
                : nil;
            ABFeedGroup *group = [ABLocalSource feedGroupFromJSON:json
                                                              url:weakSelf.feedURL];
            if (!group) {
                if (!weakSelf.group) {
                    weakSelf.loadError = error ?: [NSError
                        errorWithDomain:@"ABFeed" code:-1
                        userInfo:@{NSLocalizedDescriptionKey: @"源数据读取失败"}];
                }
                [weakSelf.tableView reloadData];
                return;
            }
            weakSelf.group = group;
            weakSelf.feedName = group.name;
            weakSelf.title = [weakSelf displayFeedName];
            [weakSelf.tableView reloadData];
        });
    }];
    [task resume];
}

- (void)tableView:(UITableView *)tableView
  willDisplayCell:(UITableViewCell *)cell
forRowAtIndexPath:(NSIndexPath *)indexPath {
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
}

/// 分区：0 About / 4 动态（有才显示）/ 1 精选（有且未过滤才显示）/
/// 2 应用（分类 chips + 列表）/ 3 取消订阅
- (NSArray<NSNumber *> *)sectionKinds {
    NSMutableArray *kinds = [NSMutableArray arrayWithObject:@0];
    if (self.group.news.count > 0) [kinds addObject:@4];
    if (![self isFiltering] && self.group.resolvedFeaturedApps.count > 0)
        [kinds addObject:@1];
    [kinds addObjectsFromArray:@[@2, @3]];
    return kinds;
}

/// 动态区展示条数（折叠最新 3 条）
- (NSInteger)visibleNewsCount {
    NSInteger total = (NSInteger)self.group.news.count;
    return self.newsExpanded ? total : MIN((NSInteger)3, total);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)[self sectionKinds].count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch ([self sectionKinds][section].integerValue) {
        case 0: {
            // About 头图卡 + website（有才显示）+ 源地址 + 备注名称 + 启停
            NSInteger rows = 4;
            if ([ABAppPresentation isValidSourceURLString:self.group.website])
                rows++;
            return rows;
        }
        case 4: {
            // 标题 + 动态 + （超过 3 条时）展开/收起行
            NSInteger rows = 1 + [self visibleNewsCount];
            if (self.group.news.count > 3) rows++;
            return rows;
        }
        case 1: return (NSInteger)self.group.resolvedFeaturedApps.count + 1;
        case 2: {
            // 标题 + （分类 ≥2 时）chips 行 + 应用/空态
            NSInteger rows = 1 + MAX((NSInteger)self.apps.count, 1);
            if ([self categories].count >= 2) rows++;
            return rows;
        }
        default: return 1;
    }
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return 0.01;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return 0.01;
}

/// About 头图卡：headerURL 头图（3:2 圆角）优先；无头图用 tint 底 +
/// 圆形源头像居中。下接源名/subtitle/description/应用数，简洁不堆砌。
- (UITableViewCell *)aboutCell {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
    ABFeedGroup *group = self.group;
    UIColor *tint = [ABTheme colorFromHex:group.tintColor
                                 fallback:ABTheme.accentColor];

    UIView *banner = [UIView new];
    banner.translatesAutoresizingMaskIntoConstraints = NO;
    banner.layer.cornerRadius = 16;
    banner.layer.cornerCurve = kCACornerCurveContinuous;
    banner.clipsToBounds = YES;
    banner.backgroundColor = [tint colorWithAlphaComponent:0.16];

    NSString *header = [group.headerURL stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL hasHeader = [ABAppPresentation isValidSourceURLString:header];
    if (hasHeader) {
        ABIconView *headerView = [ABIconView new];
        headerView.fixedCornerRadius = 16;
        headerView.preferredPixelSize = 1200;
        [headerView setIconURL:[NSURL URLWithString:header]
                          name:group.name tintHex:group.tintColor];
        headerView.translatesAutoresizingMaskIntoConstraints = NO;
        [banner addSubview:headerView];
        [NSLayoutConstraint activateConstraints:@[
            [headerView.leadingAnchor constraintEqualToAnchor:banner.leadingAnchor],
            [headerView.trailingAnchor constraintEqualToAnchor:banner.trailingAnchor],
            [headerView.topAnchor constraintEqualToAnchor:banner.topAnchor],
            [headerView.bottomAnchor constraintEqualToAnchor:banner.bottomAnchor],
        ]];
    } else {
        ABIconView *icon = [ABIconView new];
        icon.circular = YES;
        NSString *iconURL = group.displayIconURL;
        [icon setIconURL:iconURL.length > 0 ? [NSURL URLWithString:iconURL] : nil
                    name:group.name ?: self.feedName tintHex:group.tintColor];
        icon.translatesAutoresizingMaskIntoConstraints = NO;
        [banner addSubview:icon];
        [NSLayoutConstraint activateConstraints:@[
            [icon.centerXAnchor constraintEqualToAnchor:banner.centerXAnchor],
            [icon.centerYAnchor constraintEqualToAnchor:banner.centerYAnchor],
            [icon.widthAnchor constraintEqualToConstant:72],
            [icon.heightAnchor constraintEqualToConstant:72],
        ]];
    }

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = [self displayFeedName];
    titleLabel.font = [UIFontMetrics.defaultMetrics
        scaledFontForFont:[UIFont systemFontOfSize:22 weight:UIFontWeightBold]];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.numberOfLines = 0;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *subtitleLabel = [UILabel new];
    NSString *subtitle = [group.subtitle stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    subtitleLabel.text = subtitle.length > 0 ? subtitle : @"订阅的源";
    subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    subtitleLabel.textColor = ABTheme.secondaryTextColor;
    subtitleLabel.adjustsFontForContentSizeCategory = YES;
    subtitleLabel.numberOfLines = 0;
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;

    // 源介绍按 Markdown 渲染，可选中复制、链接可点
    NSString *desc = [group.sourceDescription stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    ABMarkdownTextView *descriptionLabel = [[ABMarkdownTextView alloc]
        initWithMarkdown:desc
                baseFont:[UIFont preferredFontForTextStyle:
                    UIFontTextStyleSubheadline]];
    descriptionLabel.hidden = desc.length == 0;

    UILabel *countLabel = [UILabel new];
    // 应用数 + 健康状态（上次同步/失败原因，持久化记录）
    NSDictionary *health = [ABStore.shared healthForFeed:self.feedURL];
    NSString *healthFailure =
        [health[@"failure"] isKindOfClass:NSString.class]
            ? health[@"failure"] : nil;
    BOOL healthFailed = healthFailure.length > 0 &&
        ![ABStore.shared isFeedDisabled:self.feedURL];
    if (self.group) {
        NSMutableArray *bits = [NSMutableArray arrayWithObject:
            [NSString stringWithFormat:@"%lu 个应用",
                (unsigned long)[self allApps].count]];
        NSString *syncText = [ABReposViewController syncTextForHealth:health];
        if (syncText.length > 0) [bits addObject:syncText];
        countLabel.text = [bits componentsJoinedByString:@" · "];
        if (healthFailed)
            countLabel.text = [NSString stringWithFormat:
                @"同步失败：%@\n%@", healthFailure, countLabel.text];
    } else {
        countLabel.text = self.loading ? @"正在读取源数据…" : @"";
    }
    countLabel.hidden = countLabel.text.length == 0;
    countLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    countLabel.textColor = healthFailed ? ABTheme.statusErrorColor : tint;
    countLabel.adjustsFontForContentSizeCategory = YES;
    countLabel.numberOfLines = 0;
    countLabel.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:
        @[banner, titleLabel, subtitleLabel, descriptionLabel, countLabel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 6;
    [stack setCustomSpacing:14 afterView:banner];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
        [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
        // 头图 3:2；无头图时 banner 收成矮条，头像居中
        [banner.heightAnchor constraintEqualToAnchor:banner.widthAnchor
                                           multiplier:hasHeader ? (2.0 / 3.0) : 0.32],
    ]];
    return cell;
}

- (UITableViewCell *)linkCellWithTitle:(NSString *)title
                               subtitle:(NSString *)subtitle
                                 symbol:(NSString *)symbol
                                  color:(UIColor *)color {
    UITableViewCell *cell = [UITableViewCell new];
    UIListContentConfiguration *content = [ABCells
        contentWithTitle:title subtitle:subtitle symbol:symbol color:color];
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.numberOfLines = 0;
    content.secondaryTextProperties.lineBreakMode = NSLineBreakByCharWrapping;
    cell.contentConfiguration = content;
    cell.separatorInset = UIEdgeInsetsMake(0, 58, 0, 0);
    UIImageView *chevron = [[UIImageView alloc] initWithImage:
        [ABTheme symbol:@"chevron.right" pointSize:13
                 weight:UIImageSymbolWeightSemibold]];
    chevron.tintColor = ABTheme.secondaryTextColor;
    chevron.contentMode = UIViewContentModeCenter;
    chevron.frame = CGRectMake(0, 0, 14, 30);
    cell.accessoryView = chevron;
    return cell;
}

/// 应用区数据行偏移：标题行 + 分类 chips 行（分类 ≥2 时）
- (NSInteger)appRowOffset {
    return 1 + ([self categories].count >= 2 ? 1 : 0);
}

- (ABSourceApp *)appForNews:(ABSourceNews *)news {
    if (news.appID.length == 0) return nil;
    for (ABSourceApp *app in [self allApps])
        if ([app.bundleIdentifier.lowercaseString
                isEqualToString:news.appID.lowercaseString])
            return app;
    return nil;
}

/// 动态行：图（imageURL 或喇叭符号）+ 标题 + 摘要 + 日期/关联应用
- (UITableViewCell *)newsCellForNews:(ABSourceNews *)news {
    UITableViewCell *cell = [UITableViewCell new];
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 76, 0, 0);
    ABIconView *icon = [ABIconView new];
    NSString *image = [news.imageURL stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    [icon setIconURL:[ABAppPresentation isValidSourceURLString:image]
            ? [NSURL URLWithString:image] : nil
        name:news.title tintHex:news.tintColor ?: self.group.tintColor];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *titleLabel = [UILabel new];
    titleLabel.text = news.title;
    titleLabel.font = [[UIFontMetrics defaultMetrics]
        scaledFontForFont:[UIFont systemFontOfSize:16
                                            weight:UIFontWeightSemibold]];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.numberOfLines = 2;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *captionLabel = [UILabel new];
    captionLabel.text = news.caption;
    captionLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    captionLabel.textColor = ABTheme.secondaryTextColor;
    captionLabel.adjustsFontForContentSizeCategory = YES;
    captionLabel.numberOfLines = self.newsExpanded ? 0 : 2;
    captionLabel.hidden = news.caption.length == 0;
    captionLabel.translatesAutoresizingMaskIntoConstraints = NO;
    NSMutableArray *metaParts = [NSMutableArray array];
    NSString *dateText = [ABAppPresentation relativeDateTextForDate:news.date];
    if (dateText.length > 0) [metaParts addObject:dateText];
    ABSourceApp *related = [self appForNews:news];
    if (related) [metaParts addObject:related.name ?: @""];
    UILabel *metaLabel = [UILabel new];
    metaLabel.text = [metaParts componentsJoinedByString:@" · "];
    metaLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    metaLabel.textColor = ABTheme.secondaryTextColor;
    metaLabel.adjustsFontForContentSizeCategory = YES;
    metaLabel.numberOfLines = 1;
    metaLabel.hidden = metaLabel.text.length == 0;
    metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[titleLabel, captionLabel, metaLabel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 2;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:icon];
    [cell.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [icon.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
        [icon.widthAnchor constraintEqualToConstant:48],
        [icon.heightAnchor constraintEqualToConstant:48],
        [icon.bottomAnchor constraintLessThanOrEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
        [stack.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
        [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
    ]];
    return cell;
}

/// 分类 chips 行：全部 + 各分类，横滑胶囊（与商店胶囊同语言）
- (UITableViewCell *)categoryChipsCell {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
    UIScrollView *scroll = [UIScrollView new];
    scroll.showsHorizontalScrollIndicator = NO;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *stack = [UIStackView new];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    NSMutableArray<NSString *> *titles =
        [NSMutableArray arrayWithObject:@"全部"];
    [titles addObjectsFromArray:[self categories]];
    for (NSUInteger i = 0; i < titles.count; i++) {
        BOOL selected = i == 0 ? self.selectedCategory.length == 0
            : [titles[i] isEqualToString:self.selectedCategory];
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        UIButtonConfiguration *config =
            [UIButtonConfiguration filledButtonConfiguration];
        config.title = titles[i];
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        config.baseBackgroundColor = selected
            ? UIColor.labelColor : UIColor.secondarySystemFillColor;
        config.baseForegroundColor = selected
            ? UIColor.systemBackgroundColor : UIColor.labelColor;
        config.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
        config.titleTextAttributesTransformer =
            ^NSDictionary *(NSDictionary *attributes) {
                NSMutableDictionary *result = [attributes mutableCopy];
                result[NSFontAttributeName] = [[UIFontMetrics
                    metricsForTextStyle:UIFontTextStyleSubheadline]
                    scaledFontForFont:[UIFont systemFontOfSize:15
                        weight:UIFontWeightSemibold]
                     maximumPointSize:18];
                return result;
            };
        // 热区44视觉约32
        UIBackgroundConfiguration *bg = config.background;
        bg.backgroundInsets = NSDirectionalEdgeInsetsMake(6, 0, 6, 0);
        config.background = bg;
        button.configuration = config;
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        if (selected) button.accessibilityTraits |= UIAccessibilityTraitSelected;
        button.tag = (NSInteger)i;
        [button setContentHuggingPriority:UILayoutPriorityRequired
                                  forAxis:UILayoutConstraintAxisHorizontal];
        [button setContentCompressionResistancePriority:UILayoutPriorityRequired
                                               forAxis:UILayoutConstraintAxisHorizontal];
        [button addTarget:self action:@selector(categoryTapped:)
         forControlEvents:UIControlEventTouchUpInside];
        [stack addArrangedSubview:button];
    }
    [scroll addSubview:stack];
    [cell.contentView addSubview:scroll];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:4],
        [scroll.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [stack.heightAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.heightAnchor],
    ]];
    return cell;
}

- (void)categoryTapped:(UIButton *)button {
    NSArray<NSString *> *categories = [self categories];
    self.selectedCategory = button.tag == 0 ? nil
        : (button.tag - 1 < (NSInteger)categories.count
            ? categories[button.tag - 1] : nil);
    [ABTheme selectionHaptic];
    [self.tableView reloadData];
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSInteger kind = [self sectionKinds][indexPath.section].integerValue;
    if (kind == 0) {
        if (indexPath.row == 0) return [self aboutCell];
        BOOL hasWebsite =
            [ABAppPresentation isValidSourceURLString:self.group.website];
        if (hasWebsite && indexPath.row == 1) {
            return [self linkCellWithTitle:@"官方网站"
                                  subtitle:self.group.website
                                    symbol:@"safari"
                                     color:ABTheme.accentColor];
        }
        if (indexPath.row == (hasWebsite ? 2 : 1)) {
            return [self linkCellWithTitle:@"源地址" subtitle:self.feedURL
                                    symbol:@"link" color:UIColor.systemTealColor];
        }
        if (indexPath.row == (hasWebsite ? 3 : 2)) {
            NSString *remark = [ABStore.shared remarkForFeed:self.feedURL];
            return [self linkCellWithTitle:@"备注名称"
                                  subtitle:remark.length > 0 ? remark
                                      : @"未设置，显示原名"
                                    symbol:@"pencil"
                                     color:UIColor.systemIndigoColor];
        }
        BOOL feedDisabled = [ABStore.shared isFeedDisabled:self.feedURL];
        return [self linkCellWithTitle:feedDisabled ? @"启用此源" : @"停用此源"
                              subtitle:feedDisabled
                                  ? @"已停用，商店不显示此源"
                                  : @"商店中显示，点按停用"
                                symbol:feedDisabled ? @"eye" : @"eye.slash"
                                 color:feedDisabled
                                     ? UIColor.systemBlueColor
                                     : UIColor.systemOrangeColor];
    }
    if (kind == 4) {
        if (indexPath.row == 0)
            return [self ab_sectionTitleCellWithTitle:@"动态" topPadding:20];
        NSInteger item = indexPath.row - 1;
        if (item < [self visibleNewsCount])
            return [self newsCellForNews:self.group.news[item]];
        // 展开/收起行
        UITableViewCell *cell = [UITableViewCell new];
        cell.backgroundColor = UIColor.clearColor;
        cell.contentView.backgroundColor = UIColor.clearColor;
        UIListContentConfiguration *content =
            [UIListContentConfiguration cellConfiguration];
        content.text = self.newsExpanded ? @"收起动态"
            : [NSString stringWithFormat:@"展开全部 %lu 条动态",
                  (unsigned long)self.group.news.count];
        content.textProperties.font =
            [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        content.textProperties.color = ABTheme.accentColor;
        content.directionalLayoutMargins =
            NSDirectionalEdgeInsetsMake(10, 16, 10, 16);
        cell.contentConfiguration = content;
        cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
        return cell;
    }
    if (kind == 1 || kind == 2) {
        BOOL featured = kind == 1;
        NSArray<ABSourceApp *> *apps = featured
            ? self.group.resolvedFeaturedApps : self.apps;
        if (indexPath.row == 0) {
            NSString *title = featured ? @"精选"
                : (self.group
                    ? ([self isFiltering]
                        ? [NSString stringWithFormat:@"应用 · %lu/%lu",
                              (unsigned long)apps.count,
                              (unsigned long)[self allApps].count]
                        : [NSString stringWithFormat:@"应用 · %lu",
                              (unsigned long)apps.count])
                    : @"应用");
            return [self ab_sectionTitleCellWithTitle:title topPadding:20];
        }
        if (!featured && [self categories].count >= 2 &&
            indexPath.row == 1)
            return [self categoryChipsCell];
        NSInteger item = indexPath.row - (featured ? 1 : [self appRowOffset]);
        if (apps.count == 0) {
            UITableViewCell *cell = [UITableViewCell new];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UIListContentConfiguration *content =
                [UIListContentConfiguration cellConfiguration];
            content.text = self.loading ? @"正在读取源数据…"
                : (self.loadError ? self.loadError.localizedDescription
                    : ([self isFiltering] ? @"没有匹配的应用，换个分类或关键词"
                                          : @"这个源里还没有应用"));
            content.textProperties.color = self.loadError
                ? ABTheme.statusErrorColor : ABTheme.secondaryTextColor;
            content.textProperties.font =
                [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
            content.textProperties.numberOfLines = 0;
            content.directionalLayoutMargins =
                NSDirectionalEdgeInsetsMake(10, 16, 10, 16);
            cell.contentConfiguration = content;
            cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
            return cell;
        }
        if (item < 0 || item >= (NSInteger)apps.count)
            return [UITableViewCell new];
        ABAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app"
                                                          forIndexPath:indexPath];
        ABSourceApp *app = apps[item];
        [cell configureWithApp:app];
        __weak typeof(self) weakSelf = self;
        cell.onGet = ^{ [weakSelf presentGetActionsForApp:app]; };
        if (self.selecting) {
            BOOL already = [ABCuratedActions isInMySourceApp:app];
            BOOL selected = [self.selectedIdentities
                containsObject:app.curatedIdentity];
            NSString *symbol = already ? @"checkmark.circle.fill"
                : (selected ? @"checkmark.circle.fill" : @"circle");
            UIImageView *mark = [[UIImageView alloc] initWithImage:
                [ABTheme symbol:symbol pointSize:22
                         weight:UIImageSymbolWeightRegular]];
            mark.tintColor = already ? UIColor.tertiaryLabelColor
                : (selected ? ABTheme.accentColor
                            : ABTheme.secondaryTextColor);
            mark.contentMode = UIViewContentModeCenter;
            mark.frame = CGRectMake(0, 0, 30, 44);
            cell.accessoryView = mark;
            cell.accessibilityLabel = already
                ? [NSString stringWithFormat:@"%@，已在我的源", app.name]
                : (selected ? [NSString stringWithFormat:@"%@，已选中", app.name]
                            : app.name);
            if (selected && !already)
                cell.accessibilityTraits |= UIAccessibilityTraitSelected;
            else
                cell.accessibilityTraits &= ~UIAccessibilityTraitSelected;
        } else {
            cell.accessoryView = nil;
            cell.accessibilityLabel = nil;
        }
        return cell;
    }
    UITableViewCell *cell = [UITableViewCell new];
    UIListContentConfiguration *content = [UIListContentConfiguration cellConfiguration];
    content.text = @"取消订阅";
    content.textProperties.color = ABTheme.statusErrorColor;
    content.textProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    content.textProperties.numberOfLines = 0;
    content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(12, 16, 12, 16);
    cell.contentConfiguration = content;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    return cell;
}

/// 同商店的获取菜单：统一走 ABAppGetActions（导入 LCSign / 分享 IPA / 复制下载链接 / 在浏览器中打开）
- (void)presentGetActionsForApp:(ABSourceApp *)app {
    [ABAppGetActions presentForApp:app version:app.latestVersion fromViewController:self];
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    if (self.selecting) return nil;
    NSInteger kind = [self sectionKinds][indexPath.section].integerValue;
    if (kind != 1 && kind != 2) return nil;
    NSArray<ABSourceApp *> *apps = kind == 1
        ? self.group.resolvedFeaturedApps : self.apps;
    NSInteger item = indexPath.row - (kind == 1 ? 1 : [self appRowOffset]);
    if (item < 0 || item >= (NSInteger)apps.count) return nil;
    ABSourceApp *app = apps[item];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
            NSMutableArray<UIMenuElement *> *children =
                [NSMutableArray array];
            NSArray<UIAction *> *getActions = [ABAppGetActions
                contextMenuActionsForApp:app version:app.latestVersion
                      fromViewController:weakSelf];
            if (getActions.count > 0) {
                [children addObject:[UIMenu menuWithTitle:@""
                    image:nil identifier:nil
                    options:UIMenuOptionsDisplayInline
                    children:getActions]];
            }
            UIAction *curated = [ABCuratedActions menuActionForApp:app
                fromViewController:weakSelf onChange:^{
                    [weakSelf.tableView reloadData];
                }];
            if (curated) [children addObject:curated];
            UIAction *favorite = [ABFavorites menuActionForApp:app
                fromViewController:weakSelf onChange:nil];
            if (favorite) [children addObject:favorite];
            return [UIMenu menuWithTitle:app.name children:children];
        }];
}

- (void)pushDetailForApp:(ABSourceApp *)app {
    ABAppDetailViewController *detail = [[ABAppDetailViewController alloc]
        initWithApp:app];
    detail.sourceName = [self displayFeedName];
    [self.navigationController pushViewController:detail animated:YES];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger kind = [self sectionKinds][indexPath.section].integerValue;
    if (kind == 0) {
        BOOL hasWebsite =
            [ABAppPresentation isValidSourceURLString:self.group.website];
        if (hasWebsite && indexPath.row == 1) {
            NSURL *url = [NSURL URLWithString:self.group.website];
            if (url) [UIApplication.sharedApplication openURL:url options:@{}
                                            completionHandler:nil];
        } else if (indexPath.row == (hasWebsite ? 2 : 1)) {
            if (self.feedURL.length > 0) {
                [self ab_copyText:self.feedURL toast:@"源地址已复制"];
            } else {
                [ABToast show:@"这个源没有可复制的地址" inView:self.view];
            }
        } else if (indexPath.row == (hasWebsite ? 4 : 3)) {
            BOOL feedDisabled = [ABStore.shared isFeedDisabled:self.feedURL];
            [ABStore.shared setFeed:self.feedURL disabled:!feedDisabled];
            [self.tableView reloadData];
            [ABToast show:feedDisabled ? @"已启用，商店将显示此源"
                                       : @"已停用，商店不再显示此源"
                   inView:self.view];
        } else if (indexPath.row == (hasWebsite ? 3 : 2)) {
            __weak typeof(self) weakSelf = self;
            [ABFeedRemark editFeed:self.feedURL
                      originalName:self.feedName
                fromViewController:self
                          onChange:^{
                              weakSelf.title = [weakSelf displayFeedName];
                              [weakSelf.tableView reloadData];
                          }];
        }
    } else if (kind == 4) {
        if (indexPath.row == 0) return;
        NSInteger item = indexPath.row - 1;
        if (item >= [self visibleNewsCount]) {
            self.newsExpanded = !self.newsExpanded;
            [self.tableView reloadData];
            return;
        }
        ABSourceNews *news = self.group.news[item];
        ABSourceApp *related = [self appForNews:news];
        if (related) {
            [self pushDetailForApp:related];
        } else if ([ABAppPresentation isValidSourceURLString:news.url]) {
            NSURL *url = [NSURL URLWithString:news.url];
            if (url) [UIApplication.sharedApplication openURL:url options:@{}
                                            completionHandler:nil];
        } else if (!self.newsExpanded && self.group.news.count > 3) {
            self.newsExpanded = YES;
            [self.tableView reloadData];
        }
    } else if (kind == 1 || kind == 2) {
        NSArray<ABSourceApp *> *apps = kind == 1
            ? self.group.resolvedFeaturedApps : self.apps;
        NSInteger item = indexPath.row - (kind == 1 ? 1 : [self appRowOffset]);
        if (item < 0 || item >= (NSInteger)apps.count) return;
        ABSourceApp *app = apps[item];
        if (self.selecting) {
            // 已在我的源（仓库收录/精选引用）不可重复勾选
            if ([ABCuratedActions isInMySourceApp:app])
                return;
            if ([self.selectedIdentities containsObject:app.curatedIdentity])
                [self.selectedIdentities removeObject:app.curatedIdentity];
            else
                [self.selectedIdentities addObject:app.curatedIdentity];
            [ABTheme selectionHaptic];
            [self updateAddSelectedButton];
            [self.tableView reloadData];
            return;
        }
        [self pushDetailForApp:app];
    } else if (kind == 3) {
        __weak typeof(self) weakSelf = self;
        [self ab_confirmTitle:[NSString stringWithFormat:@"取消订阅 %@？", [self displayFeedName]]
                      message:nil actionTitle:@"取消订阅" destructive:YES handler:^{
            if (weakSelf.onUnsubscribe) weakSelf.onUnsubscribe();
            [weakSelf.navigationController popViewControllerAnimated:YES];
        }];
    }
}

@end

#pragma mark - 选择页

@implementation ABAddChoiceViewController

- (instancetype)init {
    // 与商店同一语言：plain + systemBackground，分区标题普通行不吸顶
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.choiceTitle;
    self.navigationItem.largeTitleDisplayMode =
        UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorColor = UIColor.separatorColor;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    if (self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
            initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                 target:self action:@selector(cancelTapped)];
    }
    // 有分区说明才放右上角入口；没有就不放
    BOOL hasHelp = NO;
    for (NSDictionary *section in [self sections]) {
        if ([section isKindOfClass:NSDictionary.class] &&
            ABReposString(section[@"footer"]).length > 0) hasHelp = YES;
    }
    if (hasHelp) {
        __weak typeof(self) weakSelf = self;
        [self ab_installHelpButtonWithTitle:@"说明"
                           sectionsProvider:^NSArray<NSDictionary *> *{
            NSMutableArray *sections = [NSMutableArray array];
            for (NSDictionary *section in [weakSelf sections]) {
                if (![section isKindOfClass:NSDictionary.class]) continue;
                NSString *footer = ABReposString(section[@"footer"]);
                if (footer.length == 0) continue;
                [sections addObject:@{@"title": ABReposString(section[@"title"]) ?: @"",
                                       @"message": footer}];
            }
            return sections;
        }];
    }
}

- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSArray<NSDictionary *> *)sections {
    return ABReposArray(self.choiceSections);
}

- (NSDictionary *)sectionAtIndex:(NSInteger)section {
    NSArray *sections = [self sections];
    if (section < 0 || section >= (NSInteger)sections.count) return @{};
    return ABReposDict(sections[section]);
}

- (NSDictionary *)choiceAtIndexPath:(NSIndexPath *)indexPath {
    // 每区首行分区标题，数据行下标 = row - 1
    NSArray *choices = ABReposArray([self sectionAtIndex:indexPath.section][@"choices"]);
    NSInteger item = indexPath.row - 1;
    if (item < 0 || item >= (NSInteger)choices.count)
        return @{};
    return ABReposDict(choices[item]);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return [self sections].count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)ABReposArray([self sectionAtIndex:section][@"choices"]).count + 1;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return 0.01;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return 0.01;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row == 0) {
        NSDictionary *section = [self sectionAtIndex:indexPath.section];
        NSString *title = ABReposString(section[@"title"]) ?: @"";
        return [self ab_sectionTitleCellWithTitle:title
                                       topPadding:indexPath.section == 0 ? 8 : 20];
    }
    NSDictionary *choice = [self choiceAtIndexPath:indexPath];
    UITableViewCell *cell = [UITableViewCell new];
    id color = choice[@"color"];
    UIListContentConfiguration *content = [ABCells
        contentWithTitle:ABReposString(choice[@"title"]) ?: @""
                subtitle:ABReposString(choice[@"subtitle"])
                  symbol:ABReposString(choice[@"symbol"]) ?: @""
                   color:[color isKindOfClass:UIColor.class]
                       ? color : UIColor.systemGrayColor];
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.numberOfLines = 0; // AX 下副标题换行
    cell.contentConfiguration = content;
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 58, 0, 0);
    UIImageView *chevron = [[UIImageView alloc] initWithImage:
        [ABTheme symbol:@"chevron.right" pointSize:13
                 weight:UIImageSymbolWeightSemibold]];
    chevron.tintColor = ABTheme.secondaryTextColor;
    chevron.contentMode = UIViewContentModeCenter;
    chevron.frame = CGRectMake(0, 0, 14, 30);
    cell.accessoryView = chevron;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == 0) return; // 分区标题行
    id handlerValue = [self choiceAtIndexPath:indexPath][@"handler"];
    void (^handler)(void) = [handlerValue isKindOfClass:NSClassFromString(@"NSBlock")]
        ? handlerValue : nil;
    if (handler) handler();
}

@end

#pragma mark - 批量导入

@interface ABImportViewController ()
@property (nonatomic, strong) UITextView *textView;
@property (nonatomic, strong) UISwitch *replaceSwitch;
@end

@implementation ABImportViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"批量导入";
    self.navigationItem.largeTitleDisplayMode =
        UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    if (self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                          target:self action:@selector(cancelTapped)];
    }
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"导入" style:UIBarButtonItemStyleDone
                                        target:self action:@selector(importTapped)];

    // 整页可滚动：AX 字号下提示/示例/替换开关不被挤出屏幕
    UIScrollView *scroll = [UIScrollView new];
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    UILabel *hint = [UILabel new];
    hint.text = @"一行一个，仓库和订阅的源可以混着写，带项目符号、编号、注释都行：";
    hint.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    hint.textColor = ABTheme.secondaryTextColor;
    hint.numberOfLines = 0;
    hint.adjustsFontForContentSizeCategory = YES;
    hint.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:hint];

    self.textView = [UITextView new];
    self.textView.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:15
                                                       weight:UIFontWeightRegular]];
    self.textView.adjustsFontForContentSizeCategory = YES;
    self.textView.backgroundColor = UIColor.secondarySystemBackgroundColor;
    self.textView.layer.cornerRadius = 16;
    self.textView.layer.cornerCurve = kCACornerCurveContinuous;
    self.textView.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
    self.textView.autocorrectionType = UITextAutocorrectionTypeNo;
    self.textView.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.textView.text = @"";
    self.textView.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:self.textView];

    UILabel *example = [UILabel new];
    example.text = @"示例：\n"
                    @"# 我的源\n"
                    @"- SideStore/SideStore\n"
                    @"1. https://github.com/LiveContainer/LiveContainer\n"
                    @"https://example.com/apps.json";
    example.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote]
        scaledFontForFont:[UIFont monospacedSystemFontOfSize:13
                                                       weight:UIFontWeightRegular]];
    example.adjustsFontForContentSizeCategory = YES;
    example.textColor = ABTheme.secondaryTextColor; // caption 对比度：不用 tertiary
    example.numberOfLines = 0;
    example.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:example];

    UILabel *replaceLabel = [UILabel new];
    replaceLabel.text = @"替换现有列表（而不是追加）";
    replaceLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    replaceLabel.adjustsFontForContentSizeCategory = YES;
    replaceLabel.numberOfLines = 0;
    replaceLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:replaceLabel];

    self.replaceSwitch = [UISwitch new];
    self.replaceSwitch.onTintColor = ABTheme.accentColor;
    self.replaceSwitch.accessibilityLabel = @"替换现有列表";
    self.replaceSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:self.replaceSwitch];

    // 开关本体高 31：整行（含标签）可点切换，热区高度 ≥44
    UIButton *replaceRow = [UIButton buttonWithType:UIButtonTypeCustom];
    replaceRow.isAccessibilityElement = NO; // 状态由开关本身播报
    [replaceRow addTarget:self action:@selector(replaceRowTapped)
         forControlEvents:UIControlEventTouchUpInside];
    replaceRow.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:replaceRow];

    UILayoutGuide *content = scroll.contentLayoutGuide;
    UILayoutGuide *frame = scroll.frameLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [content.widthAnchor constraintEqualToAnchor:frame.widthAnchor],
        [hint.topAnchor constraintEqualToAnchor:content.topAnchor constant:16],
        [hint.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor constant:16],
        [hint.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor constant:-16],
        [self.textView.topAnchor constraintEqualToAnchor:hint.bottomAnchor constant:12],
        [self.textView.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor constant:16],
        [self.textView.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor constant:-16],
        [self.textView.heightAnchor constraintGreaterThanOrEqualToConstant:220],
        [example.topAnchor constraintEqualToAnchor:self.textView.bottomAnchor constant:12],
        [example.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor constant:16],
        [example.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor constant:-16],
        [replaceLabel.topAnchor constraintEqualToAnchor:example.bottomAnchor constant:24],
        [replaceLabel.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor constant:16],
        [replaceLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.replaceSwitch.leadingAnchor constant:-12],
        [replaceLabel.heightAnchor constraintGreaterThanOrEqualToConstant:44],
        [self.replaceSwitch.centerYAnchor constraintEqualToAnchor:replaceLabel.centerYAnchor],
        [self.replaceSwitch.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor constant:-16],
        [replaceRow.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor constant:16],
        [replaceRow.trailingAnchor constraintEqualToAnchor:self.replaceSwitch.leadingAnchor constant:-12],
        [replaceRow.topAnchor constraintEqualToAnchor:replaceLabel.topAnchor],
        [replaceRow.bottomAnchor constraintEqualToAnchor:replaceLabel.bottomAnchor],
        [replaceLabel.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-24],
    ]];
}

- (void)replaceRowTapped {
    [self.replaceSwitch setOn:!self.replaceSwitch.isOn animated:YES];
    [ABTheme selectionHaptic];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self.textView becomeFirstResponder];
}

- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)importTapped {
    NSString *text = [self.textView.text stringByTrimmingCharactersInSet:
                      NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (text.length == 0) {
        [ABToast show:@"先粘贴要导入的内容" inView:self.view];
        return;
    }
    NSMutableArray<NSString *> *parsedRepos = nil;
    NSMutableArray<NSString *> *parsedFeeds = nil;
    NSInteger parsed = [ABReposViewController parseImportText:text
                                                        repos:&parsedRepos
                                                        feeds:&parsedFeeds];
    if (parsed == 0) {
        // 0 项禁止导入：不关闭、不清空现有列表、不报成功，留在本页改格式
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"没认出可导入的内容"
                             message:@"一行一个：仓库写 owner/repo 或 GitHub 地址，"
                                      "订阅的源写完整的源地址（https://…/apps.json）。"
                                      "现有列表未做任何变更。"
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好"
            style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    BOOL replace = self.replaceSwitch.isOn;
    NSUInteger existingRepos = ABStore.shared.localRepos.count;
    NSUInteger existingFeeds = ABStore.shared.localFeeds.count;
    NSString *title;
    NSString *message;
    if (replace) {
        title = @"替换现有列表？";
        message = [NSString stringWithFormat:
            @"将删除现有 %lu 个仓库、%lu 个订阅的源，"
            "替换为 %lu 个仓库、%lu 个订阅的源。此操作不可撤销。",
            (unsigned long)existingRepos, (unsigned long)existingFeeds,
            (unsigned long)parsedRepos.count, (unsigned long)parsedFeeds.count];
    } else {
        NSUInteger newRepos = 0;
        NSUInteger newFeeds = 0;
        for (NSString *repo in parsedRepos) {
            if (![ABStore.shared.localRepos containsObject:repo]) newRepos++;
        }
        for (NSString *feed in parsedFeeds) {
            if (![ABStore.shared.localFeeds containsObject:feed]) newFeeds++;
        }
        if (newRepos + newFeeds == 0) {
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:@"这些都已在列表中"
                                 message:[NSString stringWithFormat:
                                     @"解析出 %lu 个仓库、%lu 个订阅的源，"
                                     "但都已经存在，未做任何变更。",
                                     (unsigned long)parsedRepos.count,
                                     (unsigned long)parsedFeeds.count]
                          preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好"
                style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:alert animated:YES completion:nil];
            return;
        }
        title = @"导入到现有列表？";
        message = [NSString stringWithFormat:
            @"将新增 %lu 个仓库、%lu 个订阅的源（已存在的自动跳过）。",
            (unsigned long)newRepos, (unsigned long)newFeeds];
    }
    __weak typeof(self) weakSelf = self;
    [self ab_confirmTitle:title message:message
              actionTitle:replace ? @"替换导入" : @"导入"
              destructive:replace handler:^{
        // 先保存（onImport 同步落盘），保存完成后再关闭 sheet，
        // 避免源页 viewWillAppear 用旧名单拉取；取消则什么都不做
        if (weakSelf.onImport) weakSelf.onImport(text, replace);
        [weakSelf dismissViewControllerAnimated:YES completion:nil];
    }];
}

@end
