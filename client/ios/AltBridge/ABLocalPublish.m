#import "ABLocalPublish.h"
#import "ABComponents.h"
#import "ABFormViewController.h"
#import "ABLocalSource.h"
#import "ABModels.h"
#import "ABStore.h"
#import "ABTheme.h"
#import <CommonCrypto/CommonDigest.h>
#import <CoreImage/CoreImage.h>

// 发布配置存 UserDefaults；发布 Token 单独存钥匙串（ABStore.publishToken），不回显。
static NSString *const kName = @"ab.localPublish.name";
static NSString *const kIcon = @"ab.localPublish.iconURL";
static NSString *const kMode = @"ab.localPublish.mode";       // repo / gist
static NSString *const kRepo = @"ab.localPublish.repo";
static NSString *const kPath = @"ab.localPublish.path";
static NSString *const kBranch = @"ab.localPublish.branch";
static NSString *const kGistId = @"ab.localPublish.gistId";
static NSString *const kURL = @"ab.localPublish.url";
static NSString *const kLastAt = @"ab.localPublish.lastAt";
static NSString *const kLastError = @"ab.localPublish.lastError";
static NSString *const kLastHash = @"ab.localPublish.lastHash";
static NSString *const kLastTarget = @"ab.localPublish.lastTarget";
static NSString *const kIdentifier = @"ab.localPublish.identifier";
static NSString *const kLastRepos = @"ab.localPublish.lastReposFingerprint";
// 新版未发布指纹（含源名/图标/目标/模式）；kLastRepos 只留作旧版迁移比对
static NSString *const kLastFingerprint = @"ab.localPublish.lastFingerprint";
// 收录清单（source-config.json）同步状态：上次成功同步的内容哈希与失败原因。
// 清单同步失败不推翻已成功的源发布，靠这两项在状态区提示并可重试。
static NSString *const kLastConfigHash = @"ab.localPublish.lastConfigHash";
static NSString *const kLastConfigError = @"ab.localPublish.lastConfigError";

static NSString *ABTrim(id s) {
    if (![s isKindOfClass:NSString.class]) return @"";
    return [(NSString *)s stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
}

/// GitHub JSON 嵌套字段安全取值：任一层类型不对（NSNull/数组/数字）返回 nil
static NSString *ABGHString(NSDictionary *json, NSArray<NSString *> *keys) {
    id current = json;
    for (NSString *key in keys) {
        if (![current isKindOfClass:NSDictionary.class]) return nil;
        current = current[key];
    }
    return [current isKindOfClass:NSString.class] && [(NSString *)current length] > 0
        ? current : nil;
}

/// 读发布配置（类方法算指纹、实例方法读配置共用同一套默认值）
static NSString *ABPublishCfg(NSString *key, NSString *fallback) {
    NSString *v = [NSUserDefaults.standardUserDefaults stringForKey:key];
    return v.length > 0 ? v : fallback;
}

/// Alxa 永久下载链接（与 scripts/build-source.mjs 一致）：只保留
/// 最新一个 Release，版本化链接删版即 404，自身条目恒用 latest。
static NSString *const ABAltBridgeDownloadURLString =
    @"https://github.com/iLuxb/Alxa/releases/latest/download/Alxa.ipa";

/// 官方仓库旧地址归一：只修正 Alxa 官方仓库本身的旧写法
/// （issuperman/isupxb 时期的 Alxa 仓库），不碰旧用户名下
/// 其他仓库、更不碰发布者自己仓库的任何内容。
static NSString *ABNormalizeRenamedText(NSString *text) {
    if (text.length == 0) return text;
    NSString *result = text;
    NSArray<NSArray<NSString *> *> *pairs = @[
        @[@"raw.githubusercontent.com/issuperman/altbridge/",
          @"raw.githubusercontent.com/iLuxb/Alxa/"],
        @[@"raw.githubusercontent.com/isupxb/altbridge/",
          @"raw.githubusercontent.com/iLuxb/Alxa/"],
        @[@"issuperman/altbridge", @"iLuxb/Alxa"],
        @[@"isupxb/altbridge", @"iLuxb/Alxa"],
        @[@"raw.githubusercontent.com/iLuxb/AltBridge/",
          @"raw.githubusercontent.com/iLuxb/Alxa/"],
        @[@"iluxb/altbridge", @"iLuxb/Alxa"],
    ];
    for (NSArray<NSString *> *pair in pairs) {
        result = [result stringByReplacingOccurrencesOfString:pair[0]
            withString:pair[1]
            options:NSCaseInsensitiveSearch
            range:NSMakeRange(0, result.length)];
    }
    return result;
}

/// 是否 Alxa 官方条目：只认官方仓库标识或真实 Bundle ID。
/// 不能只凭名称——别人 fork 或同名应用叫 Alxa 时，
/// 条目必须保持发布者自己的开发者/图标/下载链接，不改成官方。
static BOOL ABIsAltBridgePublishApp(ABSourceApp *app) {
    return app.isAltBridgeApp ||
        [app.bundleIdentifier.lowercaseString
            isEqualToString:@"app.altbridge.client"];
}

/// 发布目标是否为 Alxa 官方仓库：置顶/精选第一等官方源规则
/// 只在发布官方源时生效；别人发布自己的源时排序完全按其收录走。
static BOOL ABIsOfficialPublishTarget(void) {
    if ([ABPublishCfg(kMode, @"repo") isEqualToString:@"gist"]) return NO;
    NSString *repo = [ABStore normalizedRepo:ABPublishCfg(kRepo, @"")]
        .lowercaseString;
    return [repo isEqualToString:@"iluxb/alxa"] ||
           [repo isEqualToString:@"iluxb/altbridge"] ||
           [repo isEqualToString:@"issuperman/altbridge"] ||
           [repo isEqualToString:@"isupxb/altbridge"];
}

@interface ABLocalPublishViewController ()
+ (NSString *)sha256Hex:(NSString *)text;
@property (nonatomic, strong, nullable) NSArray<ABSourceApp *> *apps;
/// 最近一次强制拉取的部分失败名单（「仓库 …：原因」/「订阅的源 …：原因」）
@property (nonatomic, strong) NSArray<NSString *> *failures;
@property (nonatomic, strong, nullable) NSError *loadError;
@property (nonatomic, assign) BOOL loading;
@property (nonatomic, assign) BOOL publishing;
@property (nonatomic, strong) NSArray<NSArray<NSDictionary *> *> *sections;
@property (nonatomic, strong) NSArray<NSString *> *titles;
@property (nonatomic, strong) UILabel *refreshLabel;
@property (nonatomic, strong) UIProgressView *refreshProgressView;
@end

@implementation ABLocalPublishViewController

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [ABTheme applyReadableWidthToTableView:self.tableView];
}

+ (nullable NSString *)publishedURL {
    NSString *url = [NSUserDefaults.standardUserDefaults stringForKey:kURL];
    return url.length > 0 ? url : nil;
}

+ (BOOL)hasPublished {
    return [NSUserDefaults.standardUserDefaults stringForKey:kURL].length > 0;
}

/// 收录清单指纹（旧版口径）：只看仓库列表本身，保留作旧记录迁移比对
+ (NSString *)reposFingerprint {
    NSArray<NSString *> *repos = [ABStore.shared.localRepos
        sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)];
    return [self sha256Hex:[repos componentsJoinedByString:@"\n"]];
}

/// 未发布指纹：收录仓库 + 源名 + 图标 URL + 模式 + 发布目标，任一变化都算未发布变更。
/// 版本更新/拉取结果变化不算（与旧口径一致）。各段带长度前缀，避免拼接歧义。
+ (NSString *)publishFingerprint {
    NSArray<NSString *> *repos = [ABStore.shared.localRepos
        sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)];
    NSString *mode = ABPublishCfg(kMode, @"repo");
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObjects:
        [repos componentsJoinedByString:@"\n"],
        ABPublishCfg(kName, @"我的源"),
        ABPublishCfg(kIcon, @""),
        mode, nil];
    // 精选引用变化算未发布变更；无精选时不加这一段，
    // 老用户指纹不变，不会误报未发布
    NSArray<NSDictionary *> *curated = ABStore.shared.curatedRefs;
    if (curated.count > 0) {
        NSMutableArray<NSString *> *keys = [NSMutableArray array];
        for (NSDictionary *ref in curated)
            [keys addObject:[NSString stringWithFormat:@"%@|%@",
                ref[@"feedURL"], ref[@"identity"]]];
        [keys sortUsingSelector:@selector(compare:)];
        [parts addObject:[@"curated:" stringByAppendingString:
            [keys componentsJoinedByString:@"\n"]]];
    }
    if ([mode isEqualToString:@"gist"]) {
        NSString *gid = ABPublishCfg(kGistId, @"");
        [parts addObject:gid.length ? gid : @"new"];
    } else {
        [parts addObject:ABPublishCfg(kRepo, @"")];
        [parts addObject:ABPublishCfg(kPath, @"source.json")];
        [parts addObject:ABPublishCfg(kBranch, @"main")];
    }
    NSMutableString *joined = [NSMutableString string];
    for (NSString *part in parts)
        [joined appendFormat:@"%lu:%@;", (unsigned long)part.length, part];
    return [self sha256Hex:joined];
}

/// 发布成功（或内容无变化跳过）后记录当前指纹，作为未发布变更的比对基准
+ (void)recordPublishedFingerprint {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:[self publishFingerprint] forKey:kLastFingerprint];
    [defaults setObject:[self reposFingerprint] forKey:kLastRepos];
}

/// 源元信息（生成源 JSON 与收录清单共用同一份，保证两处一致）：
/// name/identifier/subtitle/description/iconURL/headerURL/tintColor，
/// 仓库方式且已填仓库时另有 website（仓库主页）。identifier 未创建时
/// 不写入（生成源时由 identifier 方法先创建再取 meta，恒有值）。
/// identifier 恒有值：本地未创建时先创建落盘。仓库方式发布前还会
/// 先认领远程 source-config.json 已有 identifier（见
/// adoptRemoteConfigIdentifier），保证源与清单、与 Actions 重建一致，
/// 换设备/重装也不会换 identifier。
+ (NSString *)ensureIdentifier {
    NSString *saved = ABPublishCfg(kIdentifier, @"");
    if (saved.length > 0) return saved;
    NSString *created = [NSString stringWithFormat:@"app.alxa.local.%@",
        NSUUID.UUID.UUIDString.lowercaseString];
    [NSUserDefaults.standardUserDefaults setObject:created forKey:kIdentifier];
    [NSUserDefaults.standardUserDefaults synchronize];
    return created;
}

+ (NSDictionary *)sourceMetaDictionary {
    NSMutableDictionary *meta = [@{
        @"name": ABPublishCfg(kName, @"我的源"),
        @"subtitle": @"由 Alxa 生成发布",
        @"description": @"由 Alxa 生成发布：把收录仓库的 GitHub Release "
                        @"应用整理成 AltStore / SideStore 订阅源。",
        // 源图标默认 Alxa 图标公开链接（自定义图标优先）；
        // 商店我的源/官方源头像即此图，占原本位置
        @"iconURL": ABPublishCfg(kIcon, @"").length > 0
            ? ABPublishCfg(kIcon, @"") : ABAltBridgeIconURLString,
        @"headerURL": ABAltBridgeHeaderURLString,
        @"tintColor": @"1F6FEB",
    } mutableCopy];
    meta[@"identifier"] = [self ensureIdentifier];
    if (![ABPublishCfg(kMode, @"repo") isEqualToString:@"gist"]) {
        NSString *repo = [ABStore normalizedRepo:ABPublishCfg(kRepo, @"")]
            ?: ABTrim(ABPublishCfg(kRepo, @""));
        if ([repo.lowercaseString isEqualToString:@"iluxb/alxa"] ||
            [repo.lowercaseString isEqualToString:@"iluxb/altbridge"] ||
            [repo.lowercaseString isEqualToString:@"issuperman/altbridge"] ||
            [repo.lowercaseString isEqualToString:@"isupxb/altbridge"])
            repo = @"iLuxb/Alxa";
        if ([repo isEqualToString:@"iLuxb/Alxa"])
            meta[@"website"] = @"https://alxa-store.pages.dev";
        else if (repo.length > 0)
            meta[@"website"] = [@"https://github.com/" stringByAppendingString:repo];
    }
    return meta;
}

/// 收录清单内容：源元信息 + repos（本地收录顺序，Alxa 在收录中时
/// 永远第一，与生成源排序一致）+ curated（精选引用 sourceURL +
/// bundleIdentifier，取快照原始 Bundle ID，无快照时用引用标识兜底）。
/// 发布到源文件同目录 source-config.json，换设备/重装可据此恢复收录。
+ (NSDictionary *)configDictionary {
    NSMutableArray<NSString *> *repos =
        [ABStore.shared.localRepos mutableCopy];
    // 旧用户名归一：issuperman/altbridge → iLuxb/Alxa，
    // 免得清单又把旧名写回去让 Actions 绕过永久链接修正
    for (NSUInteger i = 0; i < repos.count; i++) {
        NSString *lower = repos[i].lowercaseString;
        if ([lower isEqualToString:@"issuperman/altbridge"] ||
            [lower isEqualToString:@"isupxb/altbridge"] ||
            [lower isEqualToString:@"iluxb/alxa"] ||
            [lower isEqualToString:@"iluxb/altbridge"])
            repos[i] = @"iLuxb/Alxa";
    }
    // 清单置顶只限发布官方源；别人自己的源保持其收录顺序
    if (ABIsOfficialPublishTarget()) {
        for (NSUInteger i = 0; i < repos.count; i++) {
            if (([repos[i].lowercaseString isEqualToString:@"iluxb/alxa"] ||
             [repos[i].lowercaseString isEqualToString:@"iluxb/altbridge"])) {
                NSString *alxa = repos[i];
                [repos removeObjectAtIndex:i];
                [repos insertObject:alxa atIndex:0];
                break;
            }
        }
    }
    NSMutableArray<NSDictionary *> *curated = [NSMutableArray array];
    for (NSDictionary *ref in ABStore.shared.curatedRefs) {
        NSString *sourceURL = [ref[@"feedURL"] isKindOfClass:NSString.class]
            ? ref[@"feedURL"] : @"";
        NSString *bundleID = nil;
        NSDictionary *snapshot = [ref[@"snapshot"] isKindOfClass:NSDictionary.class]
            ? ref[@"snapshot"] : nil;
        if ([snapshot[@"bundleIdentifier"] isKindOfClass:NSString.class] &&
            [snapshot[@"bundleIdentifier"] length] > 0)
            bundleID = snapshot[@"bundleIdentifier"];
        else if ([ref[@"identity"] isKindOfClass:NSString.class])
            bundleID = ref[@"identity"];
        if (sourceURL.length == 0 || bundleID.length == 0) continue;
        [curated addObject:@{@"sourceURL": sourceURL,
                             @"bundleIdentifier": bundleID}];
    }
    NSMutableDictionary *config = [[self sourceMetaDictionary] mutableCopy];
    config[@"configVersion"] = @1;
    config[@"repos"] = repos;
    config[@"curated"] = curated;
    return config;
}

+ (nullable NSString *)configContent {
    NSData *data = [NSJSONSerialization
        dataWithJSONObject:[self configDictionary]
                   options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                     error:nil];
    if (!data) return nil;
    NSString *text = [[NSString alloc] initWithData:data
                                           encoding:NSUTF8StringEncoding];
    return [ABNormalizeRenamedText(text) stringByAppendingString:@"\n"];
}

+ (nullable NSString *)configHash {
    NSString *content = [self configContent];
    return content ? [self sha256Hex:content] : nil;
}

/// 收录清单是否未同步（仅仓库方式）：上次同步失败，或清单内容已与
/// 上次成功同步的不同（含仓库顺序变化，指纹按排序比对看不出来）。
/// 从未同步过（旧版本升级）不算未同步、不打扰，下次发布时自动补写。
+ (BOOL)hasConfigSyncPending {
    if ([ABPublishCfg(kMode, @"repo") isEqualToString:@"gist"]) return NO;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults stringForKey:kLastConfigError].length > 0) return YES;
    NSString *lastHash = [defaults stringForKey:kLastConfigHash];
    if (lastHash.length == 0) return NO;
    if (ABPublishCfg(kIdentifier, @"").length == 0) return NO;
    NSString *hash = [self configHash];
    return hash.length > 0 && ![hash isEqualToString:lastHash];
}

+ (BOOL)hasUnpublishedChanges {
    if (![self hasPublished]) return NO;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *last = [defaults stringForKey:kLastFingerprint];
    if (last.length > 0)
        return ![last isEqualToString:[self publishFingerprint]] ||
               [self hasConfigSyncPending];
    // 旧版本只记录了仓库指纹：仓库没变则把当前完整指纹补记为基准，不误报；
    // 仓库已变则确实有未发布变更。旧记录也没有则不打扰。
    NSString *legacy = [defaults stringForKey:kLastRepos];
    if (legacy.length == 0) return NO;
    if (![legacy isEqualToString:[self reposFingerprint]]) return YES;
    [self recordPublishedFingerprint];
    [defaults synchronize];
    return [self hasConfigSyncPending];
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"发布我的源";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    // insetGrouped：分区头不吸顶，卡片底色与设置/表单页统一
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    UIRefreshControl *refresh = [UIRefreshControl new];
    [refresh addTarget:self action:@selector(reloadAppsForce)
      forControlEvents:UIControlEventValueChanged];
    self.refreshControl = refresh;
    // 下拉刷新进度 header：触发后收起菊花，只留这里的文案+进度条
    self.refreshLabel = [UILabel new];
    self.refreshLabel.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    self.refreshLabel.adjustsFontForContentSizeCategory = YES;
    self.refreshLabel.textColor = ABTheme.secondaryTextColor;
    self.refreshLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.refreshProgressView = [[UIProgressView alloc]
        initWithProgressViewStyle:UIProgressViewStyleDefault];
        self.refreshProgressView.accessibilityLabel = @"刷新进度";
    
    self.refreshProgressView.progressTintColor = ABTheme.accentColor;
    self.refreshProgressView.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *refreshHeader = [UIView new];
    [refreshHeader addSubview:self.refreshLabel];
    [refreshHeader addSubview:self.refreshProgressView];
    [NSLayoutConstraint activateConstraints:@[
        [self.refreshLabel.topAnchor
            constraintEqualToAnchor:refreshHeader.topAnchor constant:4],
        [self.refreshLabel.leadingAnchor
            constraintEqualToAnchor:refreshHeader.leadingAnchor constant:20],
        [self.refreshProgressView.topAnchor
            constraintEqualToAnchor:self.refreshLabel.bottomAnchor constant:6],
        [self.refreshProgressView.leadingAnchor
            constraintEqualToAnchor:refreshHeader.leadingAnchor constant:20],
        [self.refreshProgressView.trailingAnchor
            constraintEqualToAnchor:refreshHeader.trailingAnchor constant:-20],
    ]];
    refreshHeader.frame = CGRectMake(0, 0,
        UIScreen.mainScreen.bounds.size.width, 0);
    refreshHeader.hidden = YES;
    self.tableView.tableHeaderView = refreshHeader;
    [self rebuild];
    __weak typeof(self) weakSelf = self;
    [self ab_installHelpButtonWithTitle:@"发布说明"
                       sectionsProvider:^NSArray<NSDictionary *> *{
        NSMutableArray *sections = [NSMutableArray array];
        for (NSArray *rows in weakSelf.sections) {
            if (![rows isKindOfClass:NSArray.class]) continue;
            for (NSDictionary *row in rows) {
                if (![row isKindOfClass:NSDictionary.class]) continue;
                NSString *message = row[@"infoMessage"];
                if (![message isKindOfClass:NSString.class] ||
                    message.length == 0) continue;
                NSMutableDictionary *section = [@{
                    @"title": row[@"infoTitle"] ?: @"",
                    @"message": message} mutableCopy];
                if ([row[@"infoLinkTitle"] isKindOfClass:NSString.class])
                    section[@"linkTitle"] = row[@"infoLinkTitle"];
                if ([row[@"infoLinkURL"] isKindOfClass:NSString.class])
                    section[@"linkURL"] = row[@"infoLinkURL"];
                [sections addObject:section];
            }
        }
        return sections;
    }];
    // 健康检查以强制拉取为准，不用缓存掩盖仓库拉取失败
    [self loadAppsForce:YES];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection.preferredContentSizeCategory !=
        self.traitCollection.preferredContentSizeCategory)
        [self.tableView reloadData]; // AX 字号下 value 行改副标题布局，见 cellForRow
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applyPublishingState];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // 真正离开本页（返回/被关闭）时恢复导航手势，避免锁住上一页；
    // 发布回调强引用 self，结果仍会落盘（见 publishNow/pushTo*）。
    if (!self.publishing || self.isMovingFromParentViewController ||
        self.isBeingDismissed)
        self.navigationController.interactivePopGestureRecognizer.enabled = YES;
}

/// 发布中锁定页面：禁止返回（按钮+手势）、禁止下拉刷新、禁止点任何行改配置
- (void)applyPublishingState {
    BOOL publishing = self.publishing;
    self.navigationItem.hidesBackButton = publishing;
    self.navigationController.interactivePopGestureRecognizer.enabled = !publishing;
    self.refreshControl.enabled = !publishing;
    if (publishing) [self.refreshControl endRefreshing];
    self.tableView.allowsSelection = !publishing;
}

- (void)setPublishing:(BOOL)publishing {
    if (_publishing == publishing) return;
    _publishing = publishing;
    if (self.isViewLoaded) [self applyPublishingState];
}

#pragma mark - 配置读写

- (NSString *)cfg:(NSString *)key fallback:(NSString *)fallback {
    return ABPublishCfg(key, fallback);
}
- (void)setCfg:(NSString *)key value:(NSString *)value {
    if (value.length > 0)
        [NSUserDefaults.standardUserDefaults setObject:value forKey:key];
    else
        [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
}
- (NSString *)sourceName { return [self cfg:kName fallback:@"我的源"]; }
- (NSString *)mode { return [self cfg:kMode fallback:@"repo"]; }
- (BOOL)isGist { return [[self mode] isEqualToString:@"gist"]; }
- (NSString *)repo { return [self cfg:kRepo fallback:@""]; }
- (NSString *)path { return [self cfg:kPath fallback:@"source.json"]; }
- (NSString *)branch { return [self cfg:kBranch fallback:@"main"]; }
- (NSString *)publishedURL { return [self cfg:kURL fallback:@""]; }

- (NSString *)targetFingerprint {
    if ([self isGist]) {
        NSString *gid = [self cfg:kGistId fallback:@""];
        return [NSString stringWithFormat:@"gist|%@", gid.length ? gid : @"new"];
    }
    return [NSString stringWithFormat:@"repo|%@|%@|%@",
            [self repo], [self branch], [self path]];
}

#pragma mark - 数据

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    [ABPullRefreshGate trackScrollView:scrollView];
}

- (void)reloadAppsForce {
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
    [self loadAppsForce:YES];
}

- (void)loadAppsForce:(BOOL)force {
    if (self.publishing) { [self.refreshControl endRefreshing]; return; }
    if (self.loading) { [self.refreshControl endRefreshing]; return; }
    self.loading = YES;
    // 下拉触发后立刻收起菊花，只留 header 进度显示（与首页/监控页统一）
    [self.refreshControl endRefreshing];
    self.refreshControl.attributedTitle = nil;
    self.tableView.tableHeaderView.hidden = NO;
    self.tableView.tableHeaderView.frame = CGRectMake(0, 0,
        self.tableView.bounds.size.width, 34);
    self.tableView.tableHeaderView = self.tableView.tableHeaderView;
    self.refreshLabel.text = @"正在更新…";
    [self.refreshProgressView setProgress:0 animated:NO];
    __weak typeof(self) weakSelf = self;
    [ABLocalSource fetchGroupedForceRefresh:force
        progress:^(NSInteger completed, NSInteger total) {
            if (!weakSelf) return;
            weakSelf.refreshLabel.text = total > 0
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
        if (!isFinal) return;
        weakSelf.loading = NO;
        [weakSelf.refreshControl endRefreshing];
        weakSelf.tableView.tableHeaderView.hidden = YES;
        weakSelf.tableView.tableHeaderView.frame = CGRectMake(0, 0,
            weakSelf.tableView.bounds.size.width, 0);
        weakSelf.tableView.tableHeaderView =
            weakSelf.tableView.tableHeaderView;
        // 发布进行中时，发布流程自己的强制拉取才是权威结果，旧请求不覆盖
        if (!weakSelf || weakSelf.publishing) return;
        if (error && failures.count == 0 && repoApps.count == 0) {
            weakSelf.loadError = error; // 无失败名单的整体错误，保留旧数据展示
        } else {
            weakSelf.loadError = nil;
            weakSelf.apps = repoApps;
            weakSelf.failures = failures ?: @[];
        }
        [weakSelf rebuild];
        [weakSelf.tableView reloadData];
    }];
}

/// 失败名单分类：仓库失败致命拦截发布，订阅的源失败只提示、不影响发布
- (NSArray<NSString *> *)repoFailures {
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *failure in self.failures)
        if ([failure hasPrefix:@"仓库"]) [result addObject:failure];
    return result;
}
- (NSArray<NSString *> *)feedFailures {
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *failure in self.failures)
        if (![failure hasPrefix:@"仓库"]) [result addObject:failure];
    return result;
}

#pragma mark - 源生成与健康检查

/// 健康报告：致命问题阻止发布（仓库拉取失败/无可发布应用），警告不阻止。
/// 空壳应用（无版本，或所有版本都无下载链接）不进发布 JSON，计入 excluded，
/// 每项为「应用名：原因」——原因取 emptyReason（如只有预发布版被默认过滤、
/// Release 里没有 IPA），没有时用「无可下载版本」。
/// count=可发布应用数，total=全部收录应用数（含空壳）。
- (NSDictionary *)health {
    NSArray<ABSourceApp *> *apps = self.apps ?: @[];
    NSInteger missingIcon = 0, missingDownload = 0, downloadable = 0;
    NSInteger undeclaredPermissions = 0;
    NSMutableArray<NSString *> *curatedUnavailable = [NSMutableArray array];
    NSMutableArray<NSString *> *excluded = [NSMutableArray array];
    // 排除原因汇总（保持首次出现顺序），供 fatal 文案说明
    NSMutableArray<NSString *> *reasonOrder = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *reasonCounts =
        [NSMutableDictionary dictionary];
    for (ABSourceApp *app in apps) {
        BOOL hasDownload = NO;
        NSInteger noDownload = 0;
        for (ABAppVersion *v in app.versions) {
            if (v.downloadURL.length > 0) hasDownload = YES;
            else noDownload++;
        }
        if (ABTrim(app.bundleIdentifier).length == 0 || !hasDownload) {
            // 缺 Bundle ID 的应用订阅端装不了，与无下载链接一样排除并说明
            NSString *reason = ABTrim(app.bundleIdentifier).length == 0
                ? @"缺少 Bundle ID" : ABTrim(app.emptyReason);
            if (reason.length == 0) reason = @"无可下载版本";
            [excluded addObject:[NSString stringWithFormat:@"%@：%@",
                app.name.length ? app.name : @"未命名应用", reason]];
            if (!reasonCounts[reason]) [reasonOrder addObject:reason];
            reasonCounts[reason] = @(reasonCounts[reason].integerValue + 1);
            continue;
        }
        downloadable++;
        if (app.isCurated && app.curatedUnavailable) {
            [curatedUnavailable addObject:[NSString stringWithFormat:@"%@（%@）",
                app.name.length ? app.name : @"未命名应用",
                app.curatedFeedName.length ? app.curatedFeedName : @"原源"]];
        }
        if (!app.hasDeclaredPermissions) undeclaredPermissions++;
        missingDownload += noDownload;
        // 本地图标识别不到时回退作者头像（github.com/<owner>.png），算未识别
        if (app.iconURL.length == 0 ||
            [app.iconURL hasPrefix:@"https://github.com/"])
            missingIcon++;
    }
    NSArray<NSString *> *repoFailures = [self repoFailures];
    NSString *fatal = nil;
    if (repoFailures.count > 0)
        fatal = [NSString stringWithFormat:
            @"以下仓库拉取失败，发布会缺应用，已阻止发布：\n%@",
            [repoFailures componentsJoinedByString:@"\n"]];
    else if (apps.count == 0)
        fatal = ABStore.shared.localRepos.count == 0 &&
                ABStore.shared.curatedRefs.count == 0
            ? @"还没有收录仓库，先到「源 → 我的源」添加仓库，或从订阅的源精选应用再发布"
            : @"收录的应用还没有可发布版本，检查仓库 Release 里是否有 IPA";
    else if (downloadable == 0 && excluded.count > 0) {
        // 全部被排除时说明原因：单一原因直接点明，多种原因按类计数汇总
        // （逐个应用的原因已在健康检查的排除行列出，这里不重复罗列）
        if (reasonOrder.count == 1) {
            fatal = [NSString stringWithFormat:
                @"收录的 %lu 个应用都无法发布：%@。请检查仓库 Release 或调整收录后重试",
                (unsigned long)excluded.count, reasonOrder.firstObject];
        } else {
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            for (NSString *reason in reasonOrder)
                [parts addObject:[NSString stringWithFormat:@"%@（%ld 个）",
                                  reason, (long)reasonCounts[reason].integerValue]];
            fatal = [NSString stringWithFormat:
                @"收录的 %lu 个应用都无法发布：%@。请检查仓库 Release 或调整收录后重试",
                (unsigned long)excluded.count,
                [parts componentsJoinedByString:@"、"]];
        }
    } else if (downloadable == 0)
        fatal = @"所有应用都没有可下载的版本，无法发布";
    return @{@"count": @(downloadable),
             @"total": @(apps.count),
             @"missingIcon": @(missingIcon),
             @"missingDownload": @(missingDownload),
             @"undeclaredPermissions": @(undeclaredPermissions),
             @"excluded": excluded,
             @"repoFailures": repoFailures,
             @"feedFailures": [self feedFailures],
             @"curatedUnavailable": curatedUnavailable,
             @"fatal": fatal ?: @""};
}

- (NSString *)identifier {
    return [ABLocalPublishViewController ensureIdentifier];
}

/// 生成标准 AltStore 源 JSON（只含公开字段，无内部字段/局域网地址）。
/// Alxa 在收录中时永远排第一（源头像回退首个应用即它、精选第一位）；
/// 其余按名称。版本生成时按日期新→旧（本地仓库口径）。
- (NSDictionary *)sourceDictionary {
    NSMutableArray *apps = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *appEntries = [NSMutableArray array];
    BOOL officialTarget = ABIsOfficialPublishTarget();
    NSArray<ABSourceApp *> *sorted = [self.apps sortedArrayWithOptions:NSSortStable
        usingComparator:^NSComparisonResult(ABSourceApp *a, ABSourceApp *b) {
            if (officialTarget) {
                BOOL aSelf = ABIsAltBridgePublishApp(a);
                BOOL bSelf = ABIsAltBridgePublishApp(b);
                if (aSelf != bSelf)
                    return aSelf ? NSOrderedAscending : NSOrderedDescending;
            }
            return [(a.name ?: @"") localizedCompare:(b.name ?: @"")];
        }];
    NSISO8601DateFormatter *iso = [NSISO8601DateFormatter new];
    for (ABSourceApp *app in sorted) {
        // 精选应用尊重原源顺序（第一个即最新版）；仓库应用按日期新→旧
        NSArray<ABAppVersion *> *orderedVersions = app.isCurated
            ? app.versions
            : [app.versions sortedArrayWithOptions:NSSortStable
                usingComparator:^NSComparisonResult(ABAppVersion *a,
                                                    ABAppVersion *b) {
                    if (a.date && b.date) return [b.date compare:a.date];
                    if (a.date) return NSOrderedAscending;
                    if (b.date) return NSOrderedDescending;
                    return NSOrderedSame;
                }];
        NSMutableArray *versions = [NSMutableArray array];
        for (ABAppVersion *v in orderedVersions) {
            if (v.downloadURL.length == 0) continue;
            NSMutableDictionary *vd = [NSMutableDictionary dictionary];
            vd[@"version"] = v.version ?: @"";
            if (v.buildVersion.length) vd[@"buildVersion"] = v.buildVersion;
            if (v.marketingVersion.length)
                vd[@"marketingVersion"] = v.marketingVersion;
            if (v.date) vd[@"date"] = [iso stringFromDate:v.date];
            BOOL isSelf = ABIsAltBridgePublishApp(app);
            // Alxa 自身与脚本一致：永久 latest 链接、无 sha256
            // （sha 随版本变，源滞后时与实际下载不符）
            vd[@"downloadURL"] = isSelf ? ABAltBridgeDownloadURLString
                                        : v.downloadURL;
            if (v.size > 0) vd[@"size"] = @(v.size);
            if (!isSelf && v.sha256.length) vd[@"sha256"] = v.sha256;
            if (v.normalizedMinOSVersion.length)
                vd[@"minOSVersion"] = v.normalizedMinOSVersion;
            else if (v.minOSVersion.length)
                vd[@"minOSVersion"] = v.minOSVersion;
            if (v.normalizedMaxOSVersion.length)
                vd[@"maxOSVersion"] = v.normalizedMaxOSVersion;
            else if (v.maxOSVersion.length)
                vd[@"maxOSVersion"] = v.maxOSVersion;
            if (v.localizedDescription.length)
                vd[@"localizedDescription"] = v.localizedDescription;
            [versions addObject:vd];
            // Alxa 只保留最新版条目（旧版 Release 已删，链接必 404）
            if (ABIsAltBridgePublishApp(app)) break;
        }
        // 空壳应用（无版本/带 emptyReason，或所有版本无下载链接）不进发布 JSON
        if (versions.count == 0) continue;
        if (ABTrim(app.bundleIdentifier).length == 0) continue;
        NSMutableDictionary *dict = [NSMutableDictionary dictionary];
        BOOL isSelf = ABIsAltBridgePublishApp(app);
        dict[@"name"] = app.name ?: @"";
        dict[@"bundleIdentifier"] = app.bundleIdentifier ?: @"";
        if (isSelf) dict[@"developerName"] = @"iLuxb";
        else if (app.developerName.length)
            dict[@"developerName"] = app.developerName;
        if (app.subtitle.length) dict[@"subtitle"] = app.subtitle;
        if (app.localizedDescription.length)
            dict[@"localizedDescription"] = app.localizedDescription;
        // 本地合成的 .icon 图标是 file://，订阅端用不了：改回作者头像，
        // Actions 重建时会合成并托管到仓库 icons/ 再替换
        if ([app.iconURL hasPrefix:@"file://"]) {
            NSString *owner = [app.sourceURL componentsSeparatedByString:@"/"].count > 3
                ? [app.sourceURL componentsSeparatedByString:@"/"][3] : @"";
            if (owner.length > 0)
                dict[@"iconURL"] = [NSString stringWithFormat:
                    @"https://github.com/%@.png?size=256", owner];
        } else if (app.iconURL.length) dict[@"iconURL"] = app.iconURL;
        if (isSelf) dict[@"iconURL"] = ABAltBridgeIconURLString;
        dict[@"tintColor"] = app.tintColor.length ? app.tintColor : @"1F6FEB";
        // 类别恒为 AltStore 八值小写枚举（developer 等）
        dict[@"category"] = app.publishCategory;
        // 截图双写：screenshots（带宽高）+ screenshotURLs（纯链接），兼容新旧客户端
        NSMutableArray *shotDicts = [NSMutableArray array];
        NSMutableArray *shotURLs = [NSMutableArray array];
        for (ABScreenshot *shot in app.screenshots ?: @[]) {
            if (shot.imageURL.length == 0 ||
                [shotURLs containsObject:shot.imageURL])
                continue;
            [shotURLs addObject:shot.imageURL];
            if (shot.width > 0 && shot.height > 0) {
                [shotDicts addObject:@{@"imageURL": shot.imageURL,
                    @"width": shot.width == (long long)shot.width
                        ? @((long long)shot.width) : @(shot.width),
                    @"height": shot.height == (long long)shot.height
                        ? @((long long)shot.height) : @(shot.height)}];
            } else {
                [shotDicts addObject:@{@"imageURL": shot.imageURL}];
            }
        }
        if (shotDicts.count) {
            dict[@"screenshots"] = shotDicts;
            dict[@"screenshotURLs"] = shotURLs;
        }
        // 权限：已声明原样保留；未声明写空结构（健康检查明示，见 health）
        dict[@"appPermissions"] = app.hasDeclaredPermissions
            ? app.appPermissions
            : @{@"entitlements": @[], @"privacy": @{}};
        if (isSelf)
            dict[@"sourceURL"] = @"https://github.com/iLuxb/Alxa";
        else if (app.sourceURL.length) dict[@"sourceURL"] = app.sourceURL;
        dict[@"versions"] = versions;
        [apps addObject:dict];
        [appEntries addObject:@{@"app": app, @"dict": dict}];
    }
    // 置顶兜底（仅官方源）：排序判定漏掉时按官方标识再找一次
    for (NSUInteger i = 1; officialTarget && i < apps.count; i++) {
        NSDictionary *dict = apps[i];
        NSString *bundleID = [dict[@"bundleIdentifier"] lowercaseString];
        NSString *sourceURL = [dict[@"sourceURL"] lowercaseString];
        if ([bundleID isEqualToString:@"app.altbridge.client"] ||
            [sourceURL hasSuffix:@"github.com/iluxb/alxa"] ||
            [sourceURL hasSuffix:@"github.com/iluxb/altbridge"] ||
            [sourceURL hasSuffix:@"github.com/issuperman/altbridge"] ||
            [sourceURL hasSuffix:@"github.com/isupxb/altbridge"]) {
            [apps removeObjectAtIndex:i];
            [apps insertObject:dict atIndex:0];
            NSDictionary *entry = appEntries[i];
            [appEntries removeObjectAtIndex:i];
            [appEntries insertObject:entry atIndex:0];
            break;
        }
    }
    // 精选：官方源 Alxa 第一位；自己的源纯按最近更新补至 5 个
    NSMutableArray<NSString *> *featured = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *byRecent = [appEntries mutableCopy];
    [byRecent sortWithOptions:NSSortStable
        usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            ABSourceApp *appA = a[@"app"], *appB = b[@"app"];
            BOOL aSelf = officialTarget && ABIsAltBridgePublishApp(appA);
            BOOL bSelf = officialTarget && ABIsAltBridgePublishApp(appB);
            if (aSelf != bSelf)
                return aSelf ? NSOrderedAscending : NSOrderedDescending;
            NSDate *dateA = appA.latestVersion.date ?: NSDate.distantPast;
            NSDate *dateB = appB.latestVersion.date ?: NSDate.distantPast;
            return [dateB compare:dateA];
        }];
    for (NSDictionary *entry in byRecent) {
        if (featured.count >= 5) break;
        NSString *bundleID = entry[@"dict"][@"bundleIdentifier"];
        if (bundleID.length > 0 && ![featured containsObject:bundleID])
            [featured addObject:bundleID];
    }
    // 元信息与收录清单共用 sourceMetaDictionary（先确保 identifier 已创建）
    [self identifier];
    NSMutableDictionary *source =
        [[ABLocalPublishViewController sourceMetaDictionary] mutableCopy];
    source[@"featuredApps"] = featured;
    source[@"news"] = @[];
    source[@"apps"] = apps;
    return source;
}

- (NSString *)sourceContent {
    NSData *data = [NSJSONSerialization
        dataWithJSONObject:[self sourceDictionary]
                   options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                     error:nil];
    if (!data) return nil;
    NSString *text = [[NSString alloc] initWithData:data
                                           encoding:NSUTF8StringEncoding];
    return [ABNormalizeRenamedText(text) stringByAppendingString:@"\n"];
}

+ (NSString *)sha256Hex:(NSString *)text {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++)
        [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

#pragma mark - 行模型

- (NSDictionary *)row:(NSString *)key title:(NSString *)title value:(NSString *)value
               symbol:(NSString *)symbol color:(UIColor *)color disclosure:(BOOL)disclosure {
    return @{@"key": key, @"title": title, @"value": value ?: @"",
             @"symbol": symbol, @"color": color, @"disclosure": @(disclosure)};
}
- (NSDictionary *)subRow:(NSString *)key title:(NSString *)title subtitle:(NSString *)subtitle
                  symbol:(NSString *)symbol color:(UIColor *)color {
    return @{@"key": key, @"title": title, @"subtitle": subtitle ?: @"",
             @"symbol": symbol, @"color": color};
}

/// 给行挂说明：页面只留字段本身，说明汇总进右上角一个入口
- (NSDictionary *)withInfo:(NSDictionary *)row
                     title:(NSString *)title
                   message:(NSString *)message {
    NSMutableDictionary *copy = [row mutableCopy];
    copy[@"infoTitle"] = title;
    copy[@"infoMessage"] = message;
    return copy;
}
- (NSDictionary *)withInfo:(NSDictionary *)row
                     title:(NSString *)title
                   message:(NSString *)message
                 linkTitle:(NSString *)linkTitle
                   linkURL:(NSString *)linkURL {
    NSMutableDictionary *copy = [[self withInfo:row title:title message:message] mutableCopy];
    copy[@"infoLinkTitle"] = linkTitle;
    copy[@"infoLinkURL"] = linkURL;
    return copy;
}

- (void)rebuild {
    NSMutableArray *sections = [NSMutableArray array];
    NSMutableArray *titles = [NSMutableArray array];
    NSDictionary *health = [self health];
    NSString *url = [self publishedURL];
    id lastAtValue = [NSUserDefaults.standardUserDefaults objectForKey:kLastAt];
    NSDate *lastAt = [lastAtValue isKindOfClass:NSDate.class] ? lastAtValue : nil;
    NSString *lastError = [self cfg:kLastError fallback:@""];

    // 状态
    NSMutableArray *status = [NSMutableArray array];
    [status addObject:[self withInfo:[self row:@"state" title:@"状态"
                          value:url.length ? @"已发布" : @"未发布"
                         symbol:url.length ? @"checkmark.circle.fill" : @"minus.circle"
                          color:url.length ? UIColor.systemGreenColor
                                           : ABTheme.secondaryTextColor
                     disclosure:NO]
                               title:@"发布我的源"
                             message:@"把收录仓库生成源发布到 GitHub，可导入 SideStore / AltStore 订阅；不发布不影响逛商店。\n"
                                     @"内容与上次相同会跳过，不产生空提交。"]];
    if ([ABLocalPublishViewController hasUnpublishedChanges])
        [status addObject:[self withInfo:[self row:@"unpublishedChanges"
                                             title:@"有未发布变更" value:nil
                                            symbol:@"exclamationmark.circle"
                                             color:UIColor.systemOrangeColor
                                        disclosure:NO]
                                   title:@"有未发布变更"
                                 message:@"收录、源信息或目标已变更，重新发布后订阅者才能看到。"]];
    if (lastAt)
        [status addObject:[self row:@"lastAt" title:@"上次发布"
                              value:[ABTheme formatRelativeDate:lastAt]
                             symbol:@"clock" color:UIColor.systemTealColor
                         disclosure:NO]];
    if (lastError.length > 0)
        [status addObject:[self subRow:@"lastError" title:@"上次错误"
                               subtitle:lastError
                                 symbol:@"exclamationmark.triangle.fill"
                                  color:UIColor.systemRedColor]];
    NSString *configError = [self cfg:kLastConfigError fallback:@""];
    if (configError.length > 0 && ![self isGist])
        [status addObject:[self withInfo:[self subRow:@"configError"
            title:@"收录清单未同步"
            subtitle:[NSString stringWithFormat:
                @"%@。源已发布不受影响，再次点「立即发布」即可重试同步清单。",
                configError]
            symbol:@"exclamationmark.triangle"
            color:UIColor.systemOrangeColor]
            title:@"收录清单未同步"
            message:@"仓库方式发布时会把收录清单同步到源文件同目录的 "
                    @"source-config.json，换设备/重装可据此恢复收录。"
                    @"清单同步失败不影响已发布的源，再次点「立即发布」重试即可。"]];
    [sections addObject:status];
    [titles addObject:@"状态"];

    // 立即发布
    [sections addObject:@[
        [self row:@"publishNow" title:self.publishing ? @"正在发布…" : @"立即发布"
            value:nil symbol:@"paperplane.fill" color:ABTheme.accentColor
       disclosure:NO],
    ]];
    [titles addObject:@""];

    // 源信息
    NSString *icon = [self cfg:kIcon fallback:@""];
    [sections addObject:@[
        [self withInfo:[self row:@"name" title:@"源名称" value:[self sourceName]
           symbol:@"tag.fill" color:UIColor.systemIndigoColor disclosure:YES]
                 title:@"源名称"
               message:@"显示在订阅者的 SideStore / AltStore 里。"],
        [self withInfo:[self row:@"icon" title:@"源图标"
            value:icon.length ? @"自定义链接" : @"默认 Alxa 图标"
           symbol:@"photo" color:UIColor.systemPinkColor disclosure:YES]
                 title:@"源图标"
               message:@"可填一张 https 图片链接；留空默认用 Alxa 图标，商店里我的源头像也是它。"],
    ]];
    [titles addObject:@"源信息"];

    // 健康检查
    NSMutableArray *healthRows = [NSMutableArray array];
    if (self.loading && !self.apps) {
        [healthRows addObject:[self row:@"healthLoading" title:@"正在检查…"
                                  value:nil symbol:@"stethoscope"
                                  color:ABTheme.secondaryTextColor disclosure:NO]];
    } else if (self.loadError) {
        [healthRows addObject:[self subRow:@"healthError" title:@"检查失败"
                                   subtitle:self.loadError.localizedDescription
                                     symbol:@"exclamationmark.triangle"
                                      color:UIColor.systemRedColor]];
    } else {
        // count=可发布，total=全部收录（含空壳）；有空壳时把总数也标出来，
        // 免得「将发布 N 个」和收录数对不上
        NSInteger publishable = [health[@"count"] integerValue];
        NSInteger total = [health[@"total"] integerValue];
        [healthRows addObject:[self withInfo:[self row:@"healthCount" title:@"将发布应用"
                                  value:total > publishable
                                      ? [NSString stringWithFormat:
                                         @"%ld 个（共收录 %ld 个）",
                                         (long)publishable, (long)total]
                                      : [NSString stringWithFormat:@"%ld 个",
                                         (long)publishable]
                                 symbol:@"square.grid.2x2"
                                  color:ABTheme.accentColor disclosure:NO]
                                       title:@"健康检查"
                                     message:@"下拉可重新检查。\n"
                                             @"仓库拉取失败会阻止发布；订阅的源拉取失败不影响。\n"
                                             @"无可下载版本等空壳应用会被排除，不进发布的源。"]];
        NSInteger missingIcon = [health[@"missingIcon"] integerValue];
        [healthRows addObject:[self withInfo:[self row:@"healthIcon" title:@"未识别图标"
                                  value:missingIcon ? [NSString stringWithFormat:
                                          @"%ld 个（用作者头像）", (long)missingIcon]
                                                    : @"无"
                                 symbol:@"app.dashed"
                                  color:missingIcon ? UIColor.systemOrangeColor
                                                    : UIColor.systemGreenColor
                             disclosure:NO]
                                       title:@"未识别图标"
                                     message:@"没识别到应用图标时，订阅端会用作者头像显示，不影响安装。"]];
        NSInteger missingDownload = [health[@"missingDownload"] integerValue];
        [healthRows addObject:[self withInfo:[self row:@"healthDownload" title:@"缺下载链接的版本"
                                  value:missingDownload
                                      ? [NSString stringWithFormat:@"%ld 个",
                                         (long)missingDownload] : @"无"
                                 symbol:@"arrow.down.circle"
                                  color:missingDownload ? UIColor.systemOrangeColor
                                                        : UIColor.systemGreenColor
                             disclosure:NO]
                                       title:@"缺下载链接的版本"
                                     message:@"这些版本不会进发布的源；只要应用还有可下载版本，仍会发布。"]];
        NSInteger undeclared = [health[@"undeclaredPermissions"] integerValue];
        [healthRows addObject:[self withInfo:[self row:@"healthPermissions"
            title:@"未声明权限"
            value:undeclared ? [NSString stringWithFormat:@"%ld 个应用",
                                (long)undeclared] : @"无"
            symbol:@"hand.raised"
            color:undeclared ? UIColor.systemOrangeColor
                             : UIColor.systemGreenColor
            disclosure:NO]
                                       title:@"未声明权限"
                                     message:@"这些应用没声明权限，发布时写入空的 appPermissions 结构，订阅端不会显示权限说明，不影响安装。"]];
        NSArray<NSString *> *excluded = health[@"excluded"];
        if (excluded.count > 0) {
            // 每项已是「应用名：原因」，逐行列出，最多 5 个，其余只报计数
            NSArray *shown = [excluded subarrayWithRange:
                NSMakeRange(0, MIN((NSUInteger)5, excluded.count))];
            NSString *list = [shown componentsJoinedByString:@"\n"];
            if (excluded.count > shown.count)
                list = [list stringByAppendingFormat:@"\n其余 %lu 个未显示",
                        (unsigned long)(excluded.count - shown.count)];
            [healthRows addObject:[self withInfo:[self subRow:@"healthExcluded"
                title:[NSString stringWithFormat:@"已排除 %lu 个应用",
                       (unsigned long)excluded.count]
                subtitle:list
                symbol:@"eye.slash"
                color:UIColor.systemOrangeColor]
                                           title:@"已排除的应用"
                                         message:@"这些应用不会出现在发布的源里。\n"
                                                 @"常见原因：只有预发布版被默认过滤、Release 里没有 IPA、缺少 Bundle ID。检查仓库 Release 或调整收录后下拉重新检查。"]];
        }
        NSArray<NSString *> *repoFailures = health[@"repoFailures"];
        if (repoFailures.count > 0)
            [healthRows addObject:[self subRow:@"healthRepoFailures"
                title:@"仓库拉取失败，无法发布"
                subtitle:[repoFailures componentsJoinedByString:@"\n"]
                symbol:@"xmark.octagon" color:UIColor.systemRedColor]];
        NSArray<NSString *> *feedFailures = health[@"feedFailures"];
        if (feedFailures.count > 0)
            [healthRows addObject:[self withInfo:[self subRow:@"healthFeedFailures"
                title:@"订阅的源拉取失败（不影响发布）"
                subtitle:[feedFailures componentsJoinedByString:@"\n"]
                symbol:@"wifi.exclamationmark"
                color:UIColor.systemOrangeColor]
                                           title:@"订阅的源拉取失败"
                                         message:@"订阅的源拉取失败不阻止发布；其中精选进我的源的应用会用最后一次数据发布，见上方提示。"]];
        NSArray<NSString *> *curatedUnavailable =
            health[@"curatedUnavailable"];
        if (curatedUnavailable.count > 0)
            [healthRows addObject:[self withInfo:[self subRow:@"healthCurated"
                title:@"精选应用原源不可用（用最后数据发布）"
                subtitle:[curatedUnavailable componentsJoinedByString:@"\n"]
                symbol:@"star.slash"
                color:UIColor.systemOrangeColor]
                                           title:@"精选应用原源不可用"
                                         message:@"这些精选应用的原源暂时拉不到或已取消订阅，发布时用最后一次数据；原源恢复后下拉重新检查即可跟随更新。"]];
        NSString *fatal = health[@"fatal"];
        // 仓库失败已在上面逐条列明，不再重复一条致命行
        if (fatal.length > 0 && repoFailures.count == 0)
            [healthRows addObject:[self subRow:@"healthFatal" title:@"无法发布"
                                       subtitle:fatal
                                         symbol:@"xmark.octagon"
                                          color:UIColor.systemRedColor]];
    }
    [sections addObject:healthRows];
    [titles addObject:@"健康检查"];

    // 发布设置
    NSMutableArray *settings = [NSMutableArray array];
    [settings addObject:[self withInfo:[self row:@"mode" title:@"发布方式"
                            value:[self isGist] ? @"Gist" : @"GitHub 仓库"
                           symbol:@"arrow.left.arrow.right" color:ABTheme.accentColor
                       disclosure:YES]
                                 title:@"发布方式"
                               message:@"GitHub 仓库：把源文件写进你自己的仓库，"
                                       @"并把收录清单同步到同目录 source-config.json。\n"
                                       @"Gist：没有仓库时用，首次发布自动创建；"
                                       @"Gist 方式不写收录清单。"]];
    if ([self isGist]) {
        NSString *gid = [self cfg:kGistId fallback:@""];
        [settings addObject:[self withInfo:[self row:@"gist" title:@"目标 Gist"
                                value:gid.length ? gid : @"首次发布自动创建"
                               symbol:@"doc.text" color:UIColor.systemPurpleColor
                           disclosure:NO]
                                     title:@"目标 Gist"
                                   message:@"首次发布自动创建，之后每次更新同一个 Gist，订阅地址不变。"]];
    } else {
        NSString *target = [self repo].length
            ? [NSString stringWithFormat:@"%@ · %@", [self repo], [self path]]
            : @"未填写";
        [settings addObject:[self withInfo:[self row:@"repo" title:@"目标仓库" value:target
                               symbol:@"folder" color:UIColor.systemIndigoColor
                           disclosure:YES]
                                     title:@"目标仓库"
                                   message:@"订阅地址是 raw.githubusercontent.com/<仓库>/<分支>/<路径>。"]];
    }
    [settings addObject:[self withInfo:[self row:@"token" title:@"发布 Token"
                            value:ABStore.shared.publishToken.length ? @"已设置" : @"未设置"
                           symbol:@"key" color:ABTheme.secondaryTextColor
                       disclosure:YES]
                                 title:@"发布 Token"
                               message:@"需写入权限，与拉取 Token 分开保存，只存钥匙串、不回显。\n"
                                       @"获取方法见右上角说明里的分步指引。"]];
    [sections addObject:settings];
    [titles addObject:@"发布设置"];

    // Token 指引：页面只留两行入口（点行直接打开获取页面），
    // 分步说明汇总进右上角说明（带打开页面链接）
    [sections addObject:@[
        [self withInfo:[self row:@"tokenRepo" title:@"获取 Token（仓库方式）" value:nil
           symbol:@"arrow.up.forward.square" color:ABTheme.accentColor
       disclosure:YES]
                 title:@"仓库方式 Token"
               message:@"1. 打开获取页面，登录 GitHub。\n"
                       @"2. 细粒度 Token：只授权目标仓库。\n"
                       @"3. Contents 选 Read and write，生成后复制。\n"
                       @"4. 回到本页点「发布 Token」粘贴。\n"
                       @"Token 只显示一次，别发给别人。"
             linkTitle:@"打开获取页面"
               linkURL:@"https://github.com/settings/personal-access-tokens/new"],
        [self withInfo:[self row:@"tokenGist" title:@"获取 Token（Gist 方式）" value:nil
           symbol:@"arrow.up.forward.square" color:ABTheme.accentColor
       disclosure:YES]
                 title:@"Gist 方式 Token"
               message:@"1. 打开获取页面，登录 GitHub。\n"
                       @"2. 经典 Token：只勾 gist 一项即可，没有仓库也能发布。\n"
                       @"3. 生成后复制，回到本页点「发布 Token」粘贴。\n"
                       @"Token 只显示一次，别发给别人。"
             linkTitle:@"打开获取页面"
               linkURL:@"https://github.com/settings/tokens/new"],
    ]];
    [titles addObject:@"Token 怎么获取"];

    // 分享（已发布才有地址/二维码；未发布显示引导）
    if (url.length > 0) {
        [sections addObject:@[
            @{@"key": @"qr", @"title": @"订阅二维码", @"subtitle": @"",
              @"symbol": @"qrcode", @"color": ABTheme.accentColor},
            [self subRow:@"copyURL" title:@"源地址" subtitle:url
                  symbol:@"link" color:ABTheme.accentColor],
            [self withInfo:[self row:@"share" title:@"分享我的源" value:nil
               symbol:@"square.and.arrow.up" color:ABTheme.accentColor
           disclosure:NO]
                     title:@"分享我的源"
                   message:@"点按上方源地址复制，粘贴到 SideStore / AltStore 即可订阅；也可以扫二维码订阅。"],
        ]];
        [titles addObject:@"分享"];
    } else {
        [sections addObject:@[
            [self subRow:@"guide" title:@"还没发布"
                 subtitle:@"发布后这里会出现源地址和二维码。"
                   symbol:@"square.and.arrow.up" color:ABTheme.secondaryTextColor],
        ]];
        [titles addObject:@"分享"];
    }

    self.sections = sections;
    self.titles = titles;
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)self.sections.count;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.sections[section].count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return self.titles[section];
}
// 说明汇总进右上角入口，分区不再放 footer 长文；insetGrouped 分区头不吸顶
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return self.titles[section].length > 0 ? UITableViewAutomaticDimension : 6;
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return 6;
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell
forRowAtIndexPath:(NSIndexPath *)indexPath {
    cell.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    cell.contentView.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
}

- (UIImage *)qrImageForString:(NSString *)string {
    CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [filter setValue:[string dataUsingEncoding:NSUTF8StringEncoding]
              forKey:@"inputMessage"];
    [filter setValue:@"M" forKey:@"inputCorrectionLevel"];
    CIImage *image = filter.outputImage;
    if (!image) return nil;
    CIImage *scaled = [image imageByApplyingTransform:
                       CGAffineTransformMakeScale(10, 10)];
    CIContext *context = [CIContext contextWithOptions:nil];
    CGImageRef cg = [context createCGImage:scaled fromRect:scaled.extent];
    if (!cg) return nil;
    UIImage *result = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return result;
}

- (UITableViewCell *)qrCell {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIImageView *qr = [[UIImageView alloc]
        initWithImage:[self qrImageForString:[self publishedURL]]];
    qr.contentMode = UIViewContentModeScaleAspectFit;
    qr.layer.magnificationFilter = kCAFilterNearest;
    qr.backgroundColor = UIColor.whiteColor;
    qr.layer.cornerRadius = 12;
    qr.clipsToBounds = YES;
    qr.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *label = [UILabel new];
    label.text = @"扫码订阅我的源";
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 0;
    label.textColor = ABTheme.secondaryTextColor;
    qr.isAccessibilityElement = YES;
    qr.accessibilityLabel = @"订阅二维码";
    label.textAlignment = NSTextAlignmentCenter;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:qr];
    [cell.contentView addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [qr.centerXAnchor constraintEqualToAnchor:cell.contentView.centerXAnchor],
        [qr.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:16],
        [qr.widthAnchor constraintEqualToConstant:168],
        [qr.heightAnchor constraintEqualToConstant:168],
        [label.topAnchor constraintEqualToAnchor:qr.bottomAnchor constant:8],
        [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor
                                             constant:16],
        [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor
                                              constant:-16],
        [label.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor
                                            constant:-16],
    ]];
    return cell;
}

/// 「立即发布」prominent 按钮行：状态区正下方，整行宽的原生 prominent 样式
- (UITableViewCell *)publishCell {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIButtonConfiguration *config = [ABTheme prominentButtonConfiguration];
    config.title = self.publishing ? @"正在发布…" : @"立即发布";
    config.image = [ABTheme symbol:@"paperplane.fill" pointSize:16
                             weight:UIImageSymbolWeightSemibold];
    config.imagePadding = 6;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
    button.enabled = !self.publishing;
    [button addTarget:self action:@selector(publishButtonTapped)
        forControlEvents:UIControlEventTouchUpInside];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [button.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor
                                             constant:16],
        [button.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor
                                              constant:-16],
        [button.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor
                                         constant:8],
        [button.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor
                                            constant:-8],
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:48],
    ]];
    return cell;
}

- (void)publishButtonTapped {
    if (self.publishing) return;
    [self publishNow];
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = self.sections[indexPath.section][indexPath.row];
    NSString *key = row[@"key"];
    if ([key isEqualToString:@"qr"]) return [self qrCell];
    if ([key isEqualToString:@"publishNow"]) return [self publishCell];
    // AX 字号或长 value 时改副标题布局：value 换行完整显示，不在 accessory 里截断
    BOOL accessibilitySize = UIContentSizeCategoryIsAccessibilityCategory(
        self.traitCollection.preferredContentSizeCategory);
    NSString *value = row[@"value"];
    BOOL valueAsSubtitle = !row[@"subtitle"] && value.length > 0 &&
        (accessibilitySize || value.length > 24);
    if (row[@"subtitle"] || valueAsSubtitle) {
        UITableViewCell *cell = [UITableViewCell new];
        UIListContentConfiguration *content =
            [ABCells contentWithTitle:row[@"title"]
                             subtitle:row[@"subtitle"] ?: value
                               symbol:row[@"symbol"] color:row[@"color"]];
        content.textProperties.numberOfLines = 0;
        content.textProperties.adjustsFontForContentSizeCategory = YES;
        content.secondaryTextProperties.numberOfLines = 0;
        content.secondaryTextProperties.adjustsFontForContentSizeCategory = YES;
        content.secondaryTextProperties.lineBreakMode = NSLineBreakByWordWrapping;
        if ([key isEqualToString:@"copyURL"]) {
            UIFont *mono = [UIFont monospacedSystemFontOfSize:13
                                                       weight:UIFontWeightRegular];
            content.secondaryTextProperties.font = [[UIFontMetrics
                metricsForTextStyle:UIFontTextStyleFootnote]
                scaledFontForFont:mono];
            content.secondaryTextProperties.lineBreakMode =
                NSLineBreakByCharWrapping; // 长 URL 逐字换行，不截断
            cell.accessibilityHint = @"点按复制源地址";
        }
        cell.contentConfiguration = content;
        if (valueAsSubtitle && [row[@"disclosure"] boolValue]) {
            UIImageView *chevron = [[UIImageView alloc] initWithImage:
                [ABTheme symbol:@"chevron.right" pointSize:13
                         weight:UIImageSymbolWeightSemibold]];
            chevron.tintColor = ABTheme.secondaryTextColor;
            chevron.isAccessibilityElement = NO;
            cell.accessoryView = chevron;
        }
        if (self.publishing) {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            if ([key isEqualToString:@"copyURL"]) cell.alpha = 0.6;
        }
        NSSet *subtitleTappable = [NSSet setWithArray:
            @[@"name", @"icon", @"mode", @"repo", @"token", @"share",
              @"tokenRepo", @"tokenGist"]];
        if ([key isEqualToString:@"copyURL"]) {
            UIImageView *copy = [[UIImageView alloc] initWithImage:
                [ABTheme symbol:@"doc.on.doc" pointSize:16
                         weight:UIImageSymbolWeightRegular]];
            copy.tintColor = ABTheme.accentColor;
            copy.isAccessibilityElement = NO;
            cell.accessoryView = copy;
        } else if (!valueAsSubtitle ||
                   ![subtitleTappable containsObject:key] || self.publishing) {
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        if (self.publishing && [subtitleTappable containsObject:key])
            cell.alpha = 0.6;
        [cell.contentView.heightAnchor
            constraintGreaterThanOrEqualToConstant:44].active = YES;
        return cell;
    }
    UITableViewCell *cell = [ABCells valueCellWithTitle:row[@"title"]
                                                  value:row[@"value"]
                                                 symbol:row[@"symbol"]
                                                  color:row[@"color"]
                                             disclosure:[row[@"disclosure"] boolValue]];
    NSSet *tappable = [NSSet setWithArray:@[@"name", @"icon", @"mode", @"repo",
                                            @"token", @"share",
                                            @"tokenRepo", @"tokenGist"]];
    if (![tappable containsObject:key] || self.publishing)
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    // 发布中相关行变灰，示意暂时不能改配置（allowsSelection 也已关闭）
    cell.alpha = (self.publishing && [tappable containsObject:key]) ? 0.6 : 1;
    [cell.contentView.heightAnchor
        constraintGreaterThanOrEqualToConstant:44].active = YES;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.publishing) {
        [ABToast show:@"正在发布，请等待完成" inView:self.view];
        return;
    }
    NSString *key = self.sections[indexPath.section][indexPath.row][@"key"];
    if ([key isEqualToString:@"copyURL"]) {
        if ([self publishedURL].length == 0) {
            [ABToast show:@"还没有可复制的源地址" inView:self.view];
            return;
        }
        UIPasteboard.generalPasteboard.string = [self publishedURL];
        [ABTheme successHaptic];
        [ABToast show:@"源地址已复制" inView:self.view];
    } else if ([key isEqualToString:@"share"]) {
        if ([self publishedURL].length == 0) {
            [ABToast show:@"发布后才能分享我的源" inView:self.view];
            return;
        }
        NSString *text = [NSString stringWithFormat:@"%@\n%@",
                          [self sourceName], [self publishedURL]];
        UIActivityViewController *share = [[UIActivityViewController alloc]
            initWithActivityItems:@[text] applicationActivities:nil];
        [ABTheme anchorPopover:share.popoverPresentationController sourceView:self.view];
        [self presentViewController:share animated:YES completion:nil];
    } else if ([key isEqualToString:@"name"] || [key isEqualToString:@"icon"]) {
        [self editSourceInfo];
    } else if ([key isEqualToString:@"mode"]) {
        [self editMode];
    } else if ([key isEqualToString:@"repo"]) {
        [self editRepo];
    } else if ([key isEqualToString:@"token"]) {
        [self editToken];
    } else if ([key isEqualToString:@"tokenRepo"]) {
        [UIApplication.sharedApplication
            openURL:[NSURL URLWithString:
                     @"https://github.com/settings/personal-access-tokens/new"]
            options:@{} completionHandler:nil];
    } else if ([key isEqualToString:@"tokenGist"]) {
        [UIApplication.sharedApplication
            openURL:[NSURL URLWithString:@"https://github.com/settings/tokens/new"]
            options:@{} completionHandler:nil];
    }
}

#pragma mark - 编辑

- (void)presentForm:(ABFormViewController *)form {
    UINavigationController *nav = [[UINavigationController alloc]
        initWithRootViewController:form];
    if (nav.sheetPresentationController) {
        nav.sheetPresentationController.detents =
            @[UISheetPresentationControllerDetent.mediumDetent,
              UISheetPresentationControllerDetent.largeDetent];
        nav.sheetPresentationController.prefersGrabberVisible = YES;
    }
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)refreshUI {
    [self rebuild];
    [self.tableView reloadData];
}

- (void)editSourceInfo {
    if (self.publishing) return;
    ABFormField *name = [ABFormField fieldWithKey:@"name" title:@"源名称"];
    name.value = [self sourceName];
    name.placeholder = @"我的源";
    name.autocapitalization = YES;
    name.footer = @"显示在订阅者的 SideStore / AltStore 里。";
    ABFormField *icon = [ABFormField fieldWithKey:@"icon" title:@"源图标链接"];
    icon.value = [self cfg:kIcon fallback:@""];
    icon.placeholder = @"https://…（可空）";
    icon.keyboardType = UIKeyboardTypeURL;
    icon.footer = @"可填一张 https 图片链接；留空则源里不带图标。";
    ABFormViewController *form = [ABFormViewController new];
    form.formTitle = @"源信息";
    form.fields = @[name, icon];
    __weak typeof(self) weakSelf = self;
    form.onSave = ^BOOL(NSDictionary<NSString *, NSString *> *values) {
        NSString *iconValue = ABTrim(values[@"icon"]);
        if (iconValue.length > 0 &&
            ![iconValue hasPrefix:@"https://"] && ![iconValue hasPrefix:@"http://"]) {
            [ABToast show:@"图标链接要以 http:// 或 https:// 开头"
                   inView:weakSelf.view];
            return NO;
        }
        [weakSelf setCfg:kName value:ABTrim(values[@"name"])];
        [weakSelf setCfg:kIcon value:iconValue];
        [weakSelf refreshUI];
        return YES;
    };
    [self presentForm:form];
}

- (void)editMode {
    if (self.publishing) return;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"发布方式" message:nil
                  preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"GitHub 仓库"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [weakSelf setCfg:kMode value:@"repo"];
            [weakSelf refreshUI];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Gist（没有仓库时用）"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [weakSelf setCfg:kMode value:@"gist"];
            [weakSelf refreshUI];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    [ABTheme anchorPopover:alert.popoverPresentationController sourceView:self.view];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)editRepo {
    if (self.publishing) return;
    ABFormField *repo = [ABFormField fieldWithKey:@"repo" title:@"仓库"];
    repo.value = [self repo];
    repo.keyboardType = UIKeyboardTypeASCIICapable;
    repo.placeholder = @"owner/repo";
    repo.footer = @"填 owner/repo，也可以直接粘贴仓库主页地址。";
    ABFormField *path = [ABFormField fieldWithKey:@"path" title:@"文件路径"];
    path.value = [self path];
    path.keyboardType = UIKeyboardTypeASCIICapable;
    path.placeholder = @"source.json";
    path.footer = @"源文件在仓库里的路径，一般填 source.json。";
    ABFormField *branch = [ABFormField fieldWithKey:@"branch" title:@"分支"];
    branch.value = [self branch];
    branch.keyboardType = UIKeyboardTypeASCIICapable;
    branch.placeholder = @"main";
    branch.footer = @"订阅地址是 raw.githubusercontent.com/<仓库>/<分支>/<路径>。";
    ABFormViewController *form = [ABFormViewController new];
    form.formTitle = @"目标仓库";
    form.fields = @[repo, path, branch];
    __weak typeof(self) weakSelf = self;
    form.onSave = ^BOOL(NSDictionary<NSString *, NSString *> *values) {
        NSString *repoValue = ABTrim(values[@"repo"]);
        repoValue = [repoValue stringByReplacingOccurrencesOfString:
                     @"https://github.com/" withString:@""];
        repoValue = [repoValue stringByReplacingOccurrencesOfString:
                     @"http://github.com/" withString:@""];
        while ([repoValue hasSuffix:@"/"])
            repoValue = [repoValue substringToIndex:repoValue.length - 1];
        if ([repoValue hasSuffix:@".git"])
            repoValue = [repoValue substringToIndex:repoValue.length - 4];
        NSArray *parts = [repoValue componentsSeparatedByString:@"/"];
        if (repoValue.length > 0 && parts.count != 2) {
            [ABToast show:@"仓库格式不对，应为 owner/repo" inView:weakSelf.view];
            return NO;
        }
        NSString *pathValue = ABTrim(values[@"path"]);
        while ([pathValue hasPrefix:@"/"])
            pathValue = [pathValue substringFromIndex:1];
        if ([pathValue containsString:@".."]) {
            [ABToast show:@"文件路径不要用 .." inView:weakSelf.view];
            return NO;
        }
        [weakSelf setCfg:kRepo value:repoValue];
        [weakSelf setCfg:kPath value:pathValue.length ? pathValue : @"source.json"];
        NSString *branchValue = ABTrim(values[@"branch"]);
        [weakSelf setCfg:kBranch value:branchValue.length ? branchValue : @"main"];
        [weakSelf refreshUI];
        return YES;
    };
    [self presentForm:form];
}

/// 上一个弹窗消失后再弹下一个，避免呈现冲突；页面已不在窗口上则不弹（不保存，安全默认）
- (void)presentAfterDismissal:(void (^)(void))present {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (weakSelf.view.window) present();
    });
}

/// 真正保存/清除发布 Token：以钥匙串写入结果为准，失败明确报错、不假成功
- (void)savePublishTokenValue:(nullable NSString *)value {
    if ([ABStore.shared savePublishToken:value]) {
        [ABToast show:value.length ? @"Token 已保存" : @"Token 已清除"
               inView:self.view];
    } else {
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:value.length ? @"Token 保存失败" : @"Token 清除失败"
                             message:@"钥匙串写入失败，原来的 Token 保持不变。"
                                     @"请重试；若反复失败，重启应用后再试。"
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好"
            style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    }
    [self refreshUI];
}

- (void)editToken {
    if (self.publishing) return;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"发布 Token"
                         message:@"只用于写入仓库 / Gist，不会回显。留空保存则清除（会先确认）。"
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = [self isGist] ? @"ghp_…" : @"github_pat_…";
        field.accessibilityLabel = @"GitHub Token";
        field.secureTextEntry = YES;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.spellCheckingType = UITextSpellCheckingTypeNo;
        field.smartQuotesType = UITextSmartQuotesTypeNo;
        field.smartDashesType = UITextSmartDashesTypeNo;
        field.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.returnKeyType = UIReturnKeyDone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            NSString *value = ABTrim(weakAlert.textFields.firstObject.text);
            if (value.length == 0) {
                // 留空保存 = 清除：没设置过就不用确认，设置过先确认再清
                if (ABStore.shared.publishToken.length == 0) {
                    [ABToast show:@"Token 本来就未设置" inView:weakSelf.view];
                    return;
                }
                [weakSelf presentAfterDismissal:^{
                    [weakSelf ab_confirmTitle:@"清除发布 Token？"
                                      message:@"清除后将无法发布我的源，直到重新填写。"
                                  actionTitle:@"清除" destructive:YES
                                      handler:^{ [weakSelf savePublishTokenValue:nil]; }];
                }];
                return;
            }
            // 基本格式校验：含空格/换行或明显过短，多半是复制错了，不保存
            NSString *problem = nil;
            if ([value rangeOfCharacterFromSet:
                    NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound)
                problem = @"Token 里含有空格或换行，看起来复制错了。"
                          @"请去掉空格后重新填写，本次未保存。";
            else if (value.length < 20)
                problem = @"Token 太短，看起来不完整。"
                          @"请确认复制完整后重新填写，本次未保存。";
            if (problem) {
                [weakSelf presentAfterDismissal:^{
                    UIAlertController *error = [UIAlertController
                        alertControllerWithTitle:@"Token 格式不对" message:problem
                                  preferredStyle:UIAlertControllerStyleAlert];
                    [error addAction:[UIAlertAction actionWithTitle:@"重新填写"
                        style:UIAlertActionStyleDefault
                        handler:^(UIAlertAction *a) {
                            [weakSelf presentAfterDismissal:^{ [weakSelf editToken]; }];
                        }]];
                    [error addAction:[UIAlertAction actionWithTitle:@"取消"
                        style:UIAlertActionStyleCancel handler:nil]];
                    [weakSelf presentViewController:error animated:YES completion:nil];
                }];
                return;
            }
            // 前缀只作软提示：经典 Token 等其他格式确认后仍可保存，不硬拒
            if (![value hasPrefix:@"github_pat_"] && ![value hasPrefix:@"ghp_"]) {
                [weakSelf presentAfterDismissal:^{
                    [weakSelf ab_confirmTitle:@"确认保存这个 Token？"
                                      message:@"它不以 github_pat_ 或 ghp_ 开头。"
                                              @"经典 Token 或其他格式也可以保存，请确认复制无误。"
                                  actionTitle:@"仍要保存" destructive:NO
                                      handler:^{ [weakSelf savePublishTokenValue:value]; }];
                }];
                return;
            }
            [weakSelf savePublishTokenValue:value];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - 发布

/// 只查发布配置（Token/目标），不看健康状态
- (NSString *)validateConfig {
    if (ABStore.shared.publishToken.length == 0) return @"还没有填写发布 Token";
    if (![self isGist] && [self repo].length == 0)
        return @"还没有填写发布仓库（owner/repo）";
    // 收录清单固定写源文件同目录 source-config.json，源文件不能同名，
    // 否则清单会覆盖源文件
    if (![self isGist] &&
        [[self path].lastPathComponent.lowercaseString
            isEqualToString:@"source-config.json"])
        return @"源文件路径不能叫 source-config.json（那是收录清单文件名），"
               @"请换个路径如 source.json";
    return nil;
}

/// 收录清单在仓库里的路径：与源文件同目录，文件名固定 source-config.json
- (NSString *)configPath {
    NSString *dir = [[self path] stringByDeletingLastPathComponent];
    dir = [dir stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@"/"]];
    return dir.length > 0
        ? [dir stringByAppendingPathComponent:@"source-config.json"]
        : @"source-config.json";
}

/// 配置 + 健康检查（含仓库拉取失败致命拦截），发布动作必须走这里，不能绕过
- (NSString *)validate {
    NSString *invalid = [self validateConfig];
    if (invalid) return invalid;
    NSString *fatal = [self health][@"fatal"];
    if (fatal.length > 0) return fatal;
    return nil;
}

- (void)publishNow {
    if (self.publishing) return;
    // 先查配置；健康检查等强制拉取回来后以最新结果为准（旧的失败状态不挡重试，
    // 新的仓库失败也一定在这里被拦下，发布动作绕不过去）
    NSString *invalid = [self validateConfig];
    if (invalid) {
        [ABToast show:invalid inView:self.view];
        return;
    }
    self.publishing = YES; // 锁定返回与配置行，见 applyPublishingState
    [self refreshUI];
    [ABToast show:@"正在生成并发布我的源…" inView:self.view];
    // 回调强引用 self：即使页面被以其他方式关掉，结果也落盘，不依赖页面存活
    [ABLocalSource fetchGroupedForceRefresh:YES
        completion:^(NSArray<ABSourceApp *> *repoApps,
                     NSArray<ABFeedGroup *> *feedGroups,
                     NSArray<NSString *> *failures, NSError *error) {
        if (error && failures.count == 0 && repoApps.count == 0) {
            [self finishWithError:error.localizedDescription];
            return;
        }
        self.apps = repoApps;
        self.failures = failures ?: @[];
        self.loadError = nil;
        NSString *invalidNow = [self validate];
        if (invalidNow) {
            [self finishWithError:invalidNow presentAlert:YES];
            return;
        }
        // 仓库方式先认领远程清单 identifier 再生成，保证源/清单/
        // Actions 重建三处 identifier 一致（换设备不换标识）
        [self adoptRemoteConfigIdentifier:^(NSString *adoptError) {
            if (adoptError) {
                [self finishWithError:adoptError];
                return;
            }
            [self generateAndPush];
        }];
    }];
}

/// 认领远程 source-config.json 已有 identifier（仓库方式）：远程有
/// 就以远程为准写回本地；远程无清单（404）或无 identifier 时保留
/// 本地（ensureIdentifier 兜底创建）。读取失败（非 404）阻止发布，
/// 免得把清单 identifier 覆盖成另一个。Gist 方式无清单，直接放行。
- (void)adoptRemoteConfigIdentifier:
    (void (^)(NSString *_Nullable errorMessage))completion {
    if ([self isGist]) { completion(nil); return; }
    NSString *api = [NSString stringWithFormat:
        @"https://api.github.com/repos/%@/contents/%@?ref=%@",
        [self repo], [self encodePath:[self configPath]],
        [[self branch] stringByAddingPercentEncodingWithAllowedCharacters:
         NSCharacterSet.URLQueryAllowedCharacterSet]];
    [self ghRequest:@"GET" url:api body:nil
         completion:^(NSInteger status, NSDictionary *json) {
        if (status == 404) { completion(nil); return; }
        if (status < 200 || status >= 300) {
            completion([self ghError:@"读取收录清单" status:status json:json]);
            return;
        }
        NSString *existing = ABGHString(json, @[@"content"]);
        NSData *data = existing.length > 0
            ? [[NSData alloc] initWithBase64EncodedString:existing
                options:NSDataBase64DecodingIgnoreUnknownCharacters]
            : nil;
        id config = data
            ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
            : nil;
        NSString *remoteID = [config isKindOfClass:NSDictionary.class]
            ? ABGHString(config, @[@"identifier"]) : nil;
        if (remoteID.length > 0 &&
            ![remoteID isEqualToString:[self cfg:kIdentifier fallback:@""]]) {
            [self setCfg:kIdentifier value:remoteID];
            [NSUserDefaults.standardUserDefaults synchronize];
        }
        completion(nil);
    }];
}

/// 生成源 JSON 并推送（identifier 认领完成后调用）
- (void)generateAndPush {
        NSString *content = [self sourceContent];
        if (!content) {
            [self finishWithError:@"源 JSON 生成失败"];
            return;
        }
        NSString *hash = [ABLocalPublishViewController sha256Hex:content];
        NSString *target = [self targetFingerprint];
        if ([hash isEqualToString:[self cfg:kLastHash fallback:@""]] &&
            [target isEqualToString:[self cfg:kLastTarget fallback:@""]] &&
            [self publishedURL].length > 0) {
            // 源内容无变化：仓库方式下若收录清单还没同步（上次失败/内容
            // 已变/旧版本从未写过），只补写清单，不重写源文件
            if (![self isGist] && [self configNeedsSync]) {
                [self syncConfigOnly];
                return;
            }
            self.publishing = NO;
            [ABLocalPublishViewController recordPublishedFingerprint];
            [self setCfg:kLastError value:nil];
            [NSUserDefaults.standardUserDefaults synchronize];
            [self refreshUI];
            if (self.view.window)
                [ABToast show:@"内容和上次发布相同，无需发布" inView:self.view];
            return;
        }
        if ([self isGist]) [self pushToGist:content hash:hash];
        else [self pushToRepo:content hash:hash];
}

/// 收录清单是否需要同步（仓库方式）：从未同步过、上次失败或内容已变
- (BOOL)configNeedsSync {
    if ([self isGist]) return NO;
    NSString *hash = [ABLocalPublishViewController configHash];
    if (hash.length == 0) return NO;
    return ![hash isEqualToString:[self cfg:kLastConfigHash fallback:@""]] ||
           [self cfg:kLastConfigError fallback:@""].length > 0;
}

/// 源无变化时单独补写收录清单（发布锁保持，回调强引用 self）
- (void)syncConfigOnly {
    NSString *content = [ABLocalPublishViewController configContent];
    NSString *hash = content
        ? [ABLocalPublishViewController sha256Hex:content] : nil;
    if (!content) {
        self.publishing = NO;
        [self setCfg:kLastConfigError value:@"收录清单生成失败"];
        [NSUserDefaults.standardUserDefaults synchronize];
        [self refreshUI];
        if (self.view.window)
            [ABToast show:@"收录清单生成失败，可再次点「立即发布」重试"
                   inView:self.view];
        return;
    }
    [self putRepoFileAtPath:[self configPath] content:content
                    message:@"source-config: update"
                 readAction:@"读取收录清单" writeAction:@"同步收录清单"
                 completion:^(BOOL success, NSString *errorMessage) {
        self.publishing = NO;
        [ABLocalPublishViewController recordPublishedFingerprint];
        if (success) {
            [self setCfg:kLastConfigHash value:hash];
            [self setCfg:kLastConfigError value:nil];
            [self setCfg:kLastError value:nil];
            [NSUserDefaults.standardUserDefaults setObject:NSDate.date
                                                    forKey:kLastAt];
        } else {
            [self setCfg:kLastConfigError value:errorMessage];
        }
        [NSUserDefaults.standardUserDefaults synchronize];
        [self refreshUI];
        if (!self.view.window) return;
        if (success) {
            [ABTheme successHaptic];
            [ABToast show:@"收录清单已同步到 source-config.json"
                   inView:self.view];
        } else {
            [ABToast show:@"收录清单同步失败，源已发布不受影响，"
                          @"可再次点「立即发布」重试" inView:self.view];
        }
    }];
}

- (void)finishWithError:(NSString *)message {
    [self finishWithError:message presentAlert:NO];
}

- (void)finishWithError:(NSString *)message presentAlert:(BOOL)presentAlert {
    self.publishing = NO;
    [self setCfg:kLastError value:message];
    [NSUserDefaults.standardUserDefaults setObject:NSDate.date forKey:kLastAt];
    [NSUserDefaults.standardUserDefaults synchronize];
    [self refreshUI];
    if (!self.view.window) return; // 页面已不在，错误已落盘，状态区可见
    if (presentAlert) {
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"无法发布" message:message
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好"
            style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    } else {
        [ABToast show:message inView:self.view];
    }
}

- (void)finishWithURL:(NSString *)url gistId:(NSString *)gistId hash:(NSString *)hash {
    [self finishWithURL:url gistId:gistId hash:hash configError:nil];
}

/// 源发布成功收尾。configError 非空表示收录清单同步失败：源发布仍然
/// 成功落盘（不推翻），失败原因记状态区，toast 如实提示可重试。
- (void)finishWithURL:(NSString *)url gistId:(NSString *)gistId
                 hash:(NSString *)hash
          configError:(nullable NSString *)configError {
    self.publishing = NO;
    if (gistId.length > 0) [self setCfg:kGistId value:gistId];
    [self setCfg:kURL value:url];
    [self setCfg:kLastError value:nil];
    [self setCfg:kLastHash value:hash];
    [self setCfg:kLastTarget value:[self targetFingerprint]];
    if (configError.length > 0)
        [self setCfg:kLastConfigError value:configError];
    // 指纹在 gistId 等目标落盘之后再记，基准与刚发布的目标一致
    [ABLocalPublishViewController recordPublishedFingerprint];
    [NSUserDefaults.standardUserDefaults setObject:NSDate.date forKey:kLastAt];
    [NSUserDefaults.standardUserDefaults synchronize];
    [self refreshUI];
    if (!self.view.window) return; // 页面已不在，结果已落盘
    [ABTheme successHaptic];
    if (configError.length > 0) {
        [ABToast show:@"我的源已发布，但收录清单同步失败，"
                      @"可再次点「立即发布」重试" inView:self.view];
    } else {
        [ABToast show:[self feedFailures].count > 0
            ? @"我的源已发布（订阅的源拉取失败不影响发布）"
            : @"我的源已发布，可以分享了" inView:self.view];
    }
}

- (void)ghRequest:(NSString *)method url:(NSString *)urlString
             body:(NSDictionary *)body
       completion:(void (^)(NSInteger status, NSDictionary *json))completion {
    NSURL *url = [NSURL URLWithString:urlString ?: @""];
    if (!url) { completion(0, @{@"message": @"地址无效"}); return; }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = method;
    req.timeoutInterval = 20;
    [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [req setValue:[@"Bearer " stringByAppendingString:
                   ABStore.shared.publishToken ?: @""]
        forHTTPHeaderField:@"Authorization"];
    [req setValue:@"2022-11-28" forHTTPHeaderField:@"X-GitHub-Api-Version"];
    [req setValue:@"Alxa-iOS" forHTTPHeaderField:@"User-Agent"];
    if (body) {
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body
                                                        options:0 error:nil];
    }
    [[NSURLSession.sharedSession dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
                ? [(NSHTTPURLResponse *)response statusCode] : 0;
            id json = data ? [NSJSONSerialization JSONObjectWithData:data
                                                             options:0 error:nil]
                           : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (error) completion(0, @{@"message": error.localizedDescription});
                else completion(status,
                    [json isKindOfClass:NSDictionary.class] ? json : @{});
            });
        }] resume];
}

- (NSString *)ghError:(NSString *)action status:(NSInteger)status
                 json:(NSDictionary *)json {
    NSString *detail = [json[@"message"] isKindOfClass:NSString.class]
        ? json[@"message"] : @"";
    NSString *hint = @"";
    if (status == 401) hint = @"（Token 无效或已过期）";
    else if (status == 403) hint = @"（Token 权限不足或触发限额）";
    else if (status == 404 && ![self isGist])
        hint = @"（仓库/分支不存在，或 Token 对该仓库没有 Contents 读写权限）";
    else if (status == 422) hint = @"（分支不存在或文件状态冲突，稍后重试）";
    return [NSString stringWithFormat:@"%@失败：GitHub %ld%@%@",
            action, (long)status,
            detail.length ? [@" " stringByAppendingString:detail] : @"", hint];
}

- (NSString *)encodePath:(NSString *)path {
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *seg in [path componentsSeparatedByString:@"/"])
        [parts addObject:[seg stringByAddingPercentEncodingWithAllowedCharacters:
                          NSCharacterSet.URLPathAllowedCharacterSet]];
    return [parts componentsJoinedByString:@"/"];
}

// 以下推送回调都强引用 self：发布结果落盘不依赖页面存活（页面同时已被锁定，见 applyPublishingState）

/// Contents API 写仓库文件（同仓库同分支）：先 GET 现有 sha 与内容，
/// 内容已相同则跳过 PUT 不产生空提交；404 视为新文件直接 PUT。
/// completion 主线程，失败带可直接展示的原因。
- (void)putRepoFileAtPath:(NSString *)path content:(NSString *)content
                  message:(NSString *)message
               readAction:(NSString *)readAction
              writeAction:(NSString *)writeAction
               completion:(void (^)(BOOL success,
                                    NSString *_Nullable errorMessage))completion {
    NSString *api = [NSString stringWithFormat:
        @"https://api.github.com/repos/%@/contents/%@",
        [self repo], [self encodePath:path]];
    NSString *getURL = [NSString stringWithFormat:@"%@?ref=%@", api,
        [[self branch] stringByAddingPercentEncodingWithAllowedCharacters:
         NSCharacterSet.URLQueryAllowedCharacterSet]];
    [self ghRequest:@"GET" url:getURL body:nil
         completion:^(NSInteger status, NSDictionary *json) {
        NSString *sha = nil;
        if (status >= 200 && status < 300) {
            sha = ABGHString(json, @[@"sha"]);
            // 远端内容已与要写的一致：视为已同步，不产生空提交
            // （大文件 GET 不返回 content 时跳过比对，照常 PUT）
            NSString *existing = ABGHString(json, @[@"content"]);
            if (existing.length > 0) {
                NSData *data = [[NSData alloc]
                    initWithBase64EncodedString:existing
                    options:NSDataBase64DecodingIgnoreUnknownCharacters];
                NSString *existingText = data
                    ? [[NSString alloc] initWithData:data
                                            encoding:NSUTF8StringEncoding]
                    : nil;
                if ([existingText isEqualToString:content]) {
                    completion(YES, nil);
                    return;
                }
            }
        } else if (status != 404) {
            completion(NO, [self ghError:readAction status:status json:json]);
            return;
        }
        NSMutableDictionary *body = [@{
            @"message": message,
            @"content": [[content dataUsingEncoding:NSUTF8StringEncoding]
                         base64EncodedStringWithOptions:0],
            @"branch": [self branch],
        } mutableCopy];
        if (sha.length > 0) body[@"sha"] = sha;
        [self ghRequest:@"PUT" url:api body:body
                 completion:^(NSInteger putStatus, NSDictionary *putJson) {
            if (putStatus >= 200 && putStatus < 300) {
                completion(YES, nil);
            } else {
                completion(NO, [self ghError:writeAction
                                      status:putStatus json:putJson]);
            }
        }];
    }];
}

/// 仓库方式发布：先写源文件，成功后再把收录清单写到同目录
/// source-config.json（同仓库同分支）。清单写失败不推翻已成功的
/// 源发布，状态区/toast 如实提示可重试（见 finishWithURL:configError:）。
- (void)pushToRepo:(NSString *)content hash:(NSString *)hash {
    [self putRepoFileAtPath:[self path] content:content
                    message:@"source: update"
                 readAction:@"读取发布文件" writeAction:@"发布到仓库"
                 completion:^(BOOL success, NSString *errorMessage) {
        if (!success) {
            [self finishWithError:errorMessage];
            return;
        }
        NSString *url = [NSString stringWithFormat:
            @"https://raw.githubusercontent.com/%@/%@/%@",
            [self repo],
            [self encodePath:[self branch]],
            [self encodePath:[self path]]];
        NSString *configContent =
            [ABLocalPublishViewController configContent];
        if (!configContent) {
            [self finishWithURL:url gistId:nil hash:hash
                    configError:@"收录清单生成失败"];
            return;
        }
        NSString *configHash =
            [ABLocalPublishViewController sha256Hex:configContent];
        [self putRepoFileAtPath:[self configPath] content:configContent
                        message:@"source-config: update"
                     readAction:@"读取收录清单"
                    writeAction:@"同步收录清单"
                     completion:^(BOOL configSuccess,
                                  NSString *configError) {
            if (configSuccess) {
                [self setCfg:kLastConfigHash value:configHash];
                [self setCfg:kLastConfigError value:nil];
                [self finishWithURL:url gistId:nil hash:hash];
            } else {
                [self finishWithURL:url gistId:nil hash:hash
                        configError:configError ?: @"收录清单同步失败"];
            }
        }];
    }];
}

- (void)pushToGist:(NSString *)content hash:(NSString *)hash {
    NSDictionary *body = @{@"files": @{@"source.json": @{@"content": content}}};
    NSString *gistId = [self cfg:kGistId fallback:@""];
    void (^create)(void) = ^{
        NSMutableDictionary *createBody = [body mutableCopy];
        createBody[@"description"] = @"Alxa source";
        createBody[@"public"] = @YES;
        [self ghRequest:@"POST" url:@"https://api.github.com/gists"
                       body:createBody
                 completion:^(NSInteger status, NSDictionary *json) {
            NSString *newId = ABGHString(json, @[@"id"]);
            NSString *url = ABGHString(json, @[@"files", @"source.json", @"raw_url"]);
            if (status >= 200 && status < 300 && newId.length > 0) {
                // 创建成功立即落盘 gistId 再做后续：之后任何失败/退出，
                // 下次发布都更新这个 Gist，不会重复创建孤儿 Gist
                [self setCfg:kGistId value:newId];
                [NSUserDefaults.standardUserDefaults synchronize];
                if (url.length > 0) {
                    [self finishWithURL:url gistId:newId hash:hash];
                } else {
                    [self finishWithError:@"Gist 已创建但未返回订阅地址，"
                                          @"已保存 Gist ID，请再次发布更新"];
                }
            } else {
                [self finishWithError:
                    [self ghError:@"创建 Gist" status:status json:json]];
            }
        }];
    };
    if (gistId.length == 0) { create(); return; }
    NSString *api = [NSString stringWithFormat:@"https://api.github.com/gists/%@",
        [gistId stringByAddingPercentEncodingWithAllowedCharacters:
         NSCharacterSet.URLPathAllowedCharacterSet]];
    [self ghRequest:@"PATCH" url:api body:body
         completion:^(NSInteger status, NSDictionary *json) {
        if (status >= 200 && status < 300) {
            NSString *url = ABGHString(json, @[@"files", @"source.json", @"raw_url"]);
            NSString *finalURL = url.length ? url : [self publishedURL];
            if (finalURL.length > 0) {
                [self finishWithURL:finalURL gistId:gistId hash:hash];
            } else {
                [self finishWithError:@"Gist 已更新但未返回订阅地址，"
                                      @"已保存 Gist ID，请再次发布更新"];
            }
        } else if (status == 404) {
            create(); // gist 被删了，重新创建一个（成功后立即覆盖落盘新 ID）
        } else {
            [self finishWithError:
                [self ghError:@"更新 Gist" status:status json:json]];
        }
    }];
}

@end
