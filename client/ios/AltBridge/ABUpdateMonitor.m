#import "ABUpdateMonitor.h"
#import "ABLocalSource.h"
#import "ABTheme.h"
#import "ABAppDetailViewController.h"
#import "ABComponents.h"
#import "ABMirror.h"
#import "ABDownloadLibrary.h"
#import <UserNotifications/UserNotifications.h>

static NSString *const kRecordsKey = @"ab.updateMonitor";
static NSString *const kNotifiedKey = @"ab.updateMonitor.notified";

@implementation ABUpdateMonitor

/// Alxa 本体已装版本只认 Bundle 版本：获取记录记的是下载到的版本，
/// 装没装上无从得知，绝不能拿它当已装版本（装了新版仍提示可更新）。
+ (NSString *)selfVersion {
    NSString *version = [NSBundle.mainBundle
        objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    return [version isKindOfClass:NSString.class] ? version : @"";
}

+ (NSString *)identityForApp:(ABSourceApp *)app {
    if (![app isKindOfClass:ABSourceApp.class]) return nil;
    if (app.isAltBridgeApp) return @"app.altbridge.client";
    NSString *real = app.realBundleIdentifier.lowercaseString;
    if (real.length > 0) return real;
    NSString *repo = app.repositoryIdentifier.lowercaseString;
    if (repo.length > 0) return [@"repo:" stringByAppendingString:repo];
    NSString *name = [app.name.lowercaseString
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return name.length > 0 ? [@"name:" stringByAppendingString:name] : nil;
}

+ (NSString *)migratedIdentity:(NSString *)identity {
    NSString *result = identity;
    for (NSString *old in @[@"issuperman/altbridge", @"isupxb/altbridge",
                            @"iluxb/altbridge"]) {
        result = [result stringByReplacingOccurrencesOfString:old
                                                    withString:@"iluxb/alxa"];
    }
    // Alxa 本体旧记录（repo:旧名）并入本体标识
    if ([result isEqualToString:@"repo:iluxb/alxa"] ||
        [result isEqualToString:@"local.iluxb/alxa"] ||
        [result isEqualToString:@"local.iluxb/altbridge"])
        return @"app.altbridge.client";
    return result;
}

+ (NSMutableDictionary *)records {
    NSDictionary *stored = [NSUserDefaults.standardUserDefaults
        dictionaryForKey:kRecordsKey];
    NSMutableDictionary *records = [NSMutableDictionary dictionary];
    BOOL changed = NO;
    for (NSString *key in stored ?: @{}) {
        NSString *migrated = [self migratedIdentity:key.lowercaseString];
        if (![migrated isEqualToString:key]) changed = YES;
        NSDictionary *existing = records[migrated];
        NSDictionary *incoming = [stored[key] isKindOfClass:NSDictionary.class]
            ? stored[key] : nil;
        if (!incoming) continue;
        // 新旧并存保留 updatedAt 较新的一条
        if (!existing ||
            [incoming[@"updatedAt"] doubleValue] >=
                [existing[@"updatedAt"] doubleValue])
            records[migrated] = incoming;
    }
    // 本体记录启动即同步为 Bundle 版本（升级后旧记录自动纠正）
    NSDictionary *selfRecord = records[@"app.altbridge.client"];
    NSString *selfVersion = [self selfVersion];
    if (selfRecord && selfVersion.length > 0 &&
        ![selfRecord[@"installedVersion"] isEqualToString:selfVersion]) {
        NSMutableDictionary *fixed = [selfRecord mutableCopy];
        fixed[@"installedVersion"] = selfVersion;
        fixed[@"paused"] = @NO;
        records[@"app.altbridge.client"] = fixed;
        changed = YES;
    }
    if (changed) [self saveRecords:records];
    return records;
}

/// 通用仓库改名：监控记录 repo:旧名 → repo:新名（并存保留较新）
+ (void)noteRepoRenamedFrom:(NSString *)oldRepo to:(NSString *)newRepo {
    NSString *oldKey = [@"repo:" stringByAppendingString:oldRepo.lowercaseString ?: @""];
    NSString *newKey = [@"repo:" stringByAppendingString:newRepo.lowercaseString ?: @""];
    if (oldRepo.length == 0 || newRepo.length == 0 ||
        [oldKey isEqualToString:newKey]) return;
    NSMutableDictionary *records = [self records];
    NSDictionary *incoming = records[oldKey];
    if (!incoming) return;
    [records removeObjectForKey:oldKey];
    NSDictionary *existing = records[newKey];
    if (!existing ||
        [incoming[@"updatedAt"] doubleValue] >=
            [existing[@"updatedAt"] doubleValue])
        records[newKey] = incoming;
    [self saveRecords:records];
}

+ (void)saveRecords:(NSDictionary *)records {
    [NSUserDefaults.standardUserDefaults setObject:records forKey:kRecordsKey];
}

+ (NSDictionary *)recordForApp:(ABSourceApp *)app {
    NSString *identity = [self identityForApp:app];
    if (!identity) return nil;
    id record = [self records][identity];
    return [record isKindOfClass:NSDictionary.class] ? record : nil;
}

+ (NSString *)cleanVersion:(NSString *)version {
    NSString *value = [version isKindOfClass:NSString.class]
        ? [version stringByTrimmingCharactersInSet:
              NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
    return ABCleanVersionString(value);
}

+ (NSComparisonResult)compareVersion:(NSString *)a toVersion:(NSString *)b {
    NSArray<NSString *> *pa = [[self cleanVersion:a]
        componentsSeparatedByCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@".-_+ "]];
    NSArray<NSString *> *pb = [[self cleanVersion:b]
        componentsSeparatedByCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@".-_+ "]];
    NSUInteger count = MAX(pa.count, pb.count);
    for (NSUInteger i = 0; i < count; i++) {
        NSString *sa = i < pa.count ? pa[i] : @"0";
        NSString *sb = i < pb.count ? pb[i] : @"0";
        // 数字段按数值比，非数字段按字符串比
        NSScanner *scanA = [NSScanner scannerWithString:sa];
        NSScanner *scanB = [NSScanner scannerWithString:sb];
        long long na = 0, nb = 0;
        BOOL numA = [scanA scanLongLong:&na] && scanA.isAtEnd;
        BOOL numB = [scanB scanLongLong:&nb] && scanB.isAtEnd;
        if (numA && numB) {
            if (na != nb) return na > nb ? NSOrderedDescending : NSOrderedAscending;
        } else {
            NSComparisonResult r = [sa caseInsensitiveCompare:sb];
            if (r != NSOrderedSame) return r;
        }
    }
    return NSOrderedSame;
}

+ (void)requestNotificationAuthorizationIfNeeded {
    UNUserNotificationCenter *center =
        UNUserNotificationCenter.currentNotificationCenter;
    [center getNotificationSettingsWithCompletionHandler:
        ^(UNNotificationSettings *settings) {
        if (settings.authorizationStatus == UNAuthorizationStatusNotDetermined) {
            [center requestAuthorizationWithOptions:
                UNAuthorizationOptionAlert | UNAuthorizationOptionBadge |
                UNAuthorizationOptionSound
                completionHandler:^(BOOL granted, NSError *error) {}];
        }
    }];
}

+ (void)recordGetForApp:(ABSourceApp *)app version:(ABAppVersion *)version {
    NSString *identity = [self identityForApp:app];
    NSString *installed = app.isAltBridgeApp ? [self selfVersion]
        : [self cleanVersion:
            version.marketingVersion.length > 0
                ? version.marketingVersion : version.version];
    if (!identity || installed.length == 0) return;
    NSMutableDictionary *records = [self records];
    NSMutableDictionary *record = [records[identity] mutableCopy]
        ?: [NSMutableDictionary dictionary];
    record[@"name"] = app.name ?: @"";
    if (app.iconURL.length > 0) record[@"iconURL"] = app.iconURL;
    record[@"installedVersion"] = installed;
    record[@"paused"] = @NO;
    record[@"updatedAt"] = @([NSDate.date timeIntervalSince1970]);
    records[identity] = record;
    [self saveRecords:records];
    // 首次纳入监控时申请通知授权，之后有更新才能点名提醒
    [self requestNotificationAuthorizationIfNeeded];
}

+ (BOOL)isMonitoredApp:(ABSourceApp *)app {
    if (app.isAltBridgeApp) return YES;
    return [self recordForApp:app] != nil;
}

+ (BOOL)isPausedApp:(ABSourceApp *)app {
    if (app.isAltBridgeApp) return NO;
    return [[self recordForApp:app][@"paused"] boolValue];
}

+ (NSString *)installedVersionForApp:(ABSourceApp *)app {
    if (app.isAltBridgeApp) return [self selfVersion];
    NSString *value = [self recordForApp:app][@"installedVersion"];
    return [value isKindOfClass:NSString.class] && value.length > 0
        ? value : nil;
}

+ (BOOL)hasUpdateForApp:(ABSourceApp *)app {
    if ([self isPausedApp:app]) return NO;
    NSString *installed = [self installedVersionForApp:app];
    ABAppVersion *latest = app.latestVersion;
    NSString *latestVersion = [self cleanVersion:
        latest.marketingVersion.length > 0
            ? latest.marketingVersion : latest.version];
    if (installed.length == 0 || latestVersion.length == 0) return NO;
    // 本体已跳过的版本不算可更新：不计角标、不标更新（手动检查仍可装）
    if (app.isAltBridgeApp &&
        [self isSelfUpdateSkippedVersion:latestVersion]) return NO;
    return [self compareVersion:latestVersion toVersion:installed]
        == NSOrderedDescending;
}

+ (void)setInstalledVersion:(NSString *)version forApp:(ABSourceApp *)app {
    NSString *identity = [self identityForApp:app];
    NSString *cleaned = app.isAltBridgeApp ? [self selfVersion]
        : [self cleanVersion:version];
    if (!identity || cleaned.length == 0) return;
    NSMutableDictionary *records = [self records];
    NSMutableDictionary *record = [records[identity] mutableCopy]
        ?: [NSMutableDictionary dictionary];
    record[@"name"] = app.name ?: @"";
    if (app.iconURL.length > 0) record[@"iconURL"] = app.iconURL;
    record[@"installedVersion"] = cleaned;
    record[@"paused"] = @NO;
    record[@"updatedAt"] = @([NSDate.date timeIntervalSince1970]);
    records[identity] = record;
    [self saveRecords:records];
    [self requestNotificationAuthorizationIfNeeded];
}

+ (void)setPaused:(BOOL)paused forApp:(ABSourceApp *)app {
    NSString *identity = [self identityForApp:app];
    if (!identity || app.isAltBridgeApp) return;
    NSMutableDictionary *records = [self records];
    NSMutableDictionary *record = [records[identity] mutableCopy];
    if (!record) return;
    record[@"paused"] = @(paused);
    records[identity] = record;
    [self saveRecords:records];
}

+ (void)removeApp:(ABSourceApp *)app {
    NSString *identity = [self identityForApp:app];
    if (!identity || app.isAltBridgeApp) return;
    NSMutableDictionary *records = [self records];
    [records removeObjectForKey:identity];
    [self saveRecords:records];
}

+ (NSArray<ABSourceApp *> *)appsWithUpdates:(NSArray<ABSourceApp *> *)apps {
    NSMutableArray *result = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (ABSourceApp *app in apps) {
        // 本体不计入监控角标/通知：自更新由弹窗与「检查更新」负责
        if (app.isAltBridgeApp) continue;
        NSString *identity = [self identityForApp:app];
        if (!identity || [seen containsObject:identity]) continue;
        [seen addObject:identity];
        if ([self hasUpdateForApp:app]) [result addObject:app];
    }
    return result;
}

+ (NSInteger)updateCountInApps:(NSArray<ABSourceApp *> *)apps {
    return (NSInteger)[self appsWithUpdates:apps].count;
}

+ (void)syncDesktopBadgeCount:(NSInteger)count {
    // 桌面角标只由通知 content.badge 设置、从不清零会残留旧数
    // （如本体已更新、应用内 0 个可更新，桌面仍挂 1）：每次同步到
    // 与左上角/监控列表同一口径的计数，0 即清零。
    [UNUserNotificationCenter.currentNotificationCenter
        setBadgeCount:MAX(count, 0) withCompletionHandler:nil];
}

+ (void)syncDesktopBadgeWithCachedApps {
    NSArray<ABSourceApp *> *repoApps = nil;
    NSArray<ABFeedGroup *> *groups = nil;
    [ABLocalSource loadCachedSnapshotRepoApps:&repoApps
                                   feedGroups:&groups dataDate:nil];
    NSMutableArray *apps = [NSMutableArray arrayWithArray:repoApps ?: @[]];
    for (ABFeedGroup *group in groups ?: @[])
        [apps addObjectsFromArray:group.apps ?: @[]];
    [self syncDesktopBadgeCount:[self updateCountInApps:apps]];
}

+ (NSInteger)notifyUpdatesInApps:(NSArray<ABSourceApp *> *)apps {
    NSArray<ABSourceApp *> *updates = [self appsWithUpdates:apps];
    [self syncDesktopBadgeCount:(NSInteger)updates.count];
    if (updates.count == 0) return 0;
    // 同一应用同一版本只通知一次，避免每次刷新都弹
    NSMutableDictionary *notified = [[NSUserDefaults.standardUserDefaults
        dictionaryForKey:kNotifiedKey] mutableCopy]
        ?: [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *freshNames = [NSMutableArray array];
    for (ABSourceApp *app in updates) {
        NSString *identity = [self identityForApp:app];
        NSString *latest = [self cleanVersion:app.latestVersion.version];
        if (![notified[identity] isEqualToString:latest]) {
            notified[identity] = latest;
            [freshNames addObject:app.name ?: @""];
        }
    }
    if (freshNames.count == 0) return (NSInteger)updates.count;
    [NSUserDefaults.standardUserDefaults setObject:notified
                                            forKey:kNotifiedKey];
    UNUserNotificationCenter *center =
        UNUserNotificationCenter.currentNotificationCenter;
    [center getNotificationSettingsWithCompletionHandler:
        ^(UNNotificationSettings *settings) {
        if (settings.authorizationStatus != UNAuthorizationStatusAuthorized &&
            settings.authorizationStatus != UNAuthorizationStatusProvisional)
            return;
        UNMutableNotificationContent *content =
            [UNMutableNotificationContent new];
        content.title = @"有应用可更新";
        content.body = freshNames.count == 1
            ? [NSString stringWithFormat:@"%@ 有新版本", freshNames.firstObject]
            : [NSString stringWithFormat:@"%@ 等 %lu 个应用有新版本",
                  freshNames.firstObject, (unsigned long)freshNames.count];
        content.sound = UNNotificationSound.defaultSound;
        content.badge = @(updates.count);
        UNNotificationRequest *request = [UNNotificationRequest
            requestWithIdentifier:[NSString stringWithFormat:
                @"ab.update.%@", NSUUID.UUID.UUIDString]
            content:content trigger:nil];
        [center addNotificationRequest:request withCompletionHandler:nil];
    }];
    return (NSInteger)updates.count;
}

+ (void)notifyNewsInFeedGroups:(NSArray<ABFeedGroup *> *)feedGroups {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSArray *stored = [defaults arrayForKey:@"ab.newsNotified"];
    BOOL firstRun = stored == nil;
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id key in stored ?: @[])
        if ([key isKindOfClass:NSString.class]) [seen addObject:key];
    NSMutableArray<NSString *> *fresh = [NSMutableArray array];
    for (ABFeedGroup *group in feedGroups ?: @[]) {
        for (ABSourceNews *news in group.news ?: @[]) {
            if (!news.notify) continue;
            NSString *key = [NSString stringWithFormat:@"%@|%@",
                group.url ?: @"", news.dedupeKey];
            if ([seen containsObject:key]) continue;
            [seen addObject:key];
            if (!firstRun)
                [fresh addObject:[NSString stringWithFormat:@"%@：%@",
                    group.name ?: @"订阅的源", news.title ?: @""]];
        }
    }
    // 上限 500 条防无限增长（动态 identifier 一般稳定，够用）
    NSArray *all = seen.allObjects;
    if (all.count > 500)
        all = [all subarrayWithRange:NSMakeRange(all.count - 500, 500)];
    [defaults setObject:all forKey:@"ab.newsNotified"];
    if (fresh.count == 0) return;
    UNUserNotificationCenter *center =
        UNUserNotificationCenter.currentNotificationCenter;
    [center getNotificationSettingsWithCompletionHandler:
        ^(UNNotificationSettings *settings) {
        if (settings.authorizationStatus != UNAuthorizationStatusAuthorized &&
            settings.authorizationStatus != UNAuthorizationStatusProvisional)
            return;
        UNMutableNotificationContent *content =
            [UNMutableNotificationContent new];
        content.title = @"订阅的源有新动态";
        content.body = fresh.count == 1 ? fresh.firstObject
            : [NSString stringWithFormat:@"%@ 等 %lu 条新动态",
                  fresh.firstObject, (unsigned long)fresh.count];
        content.sound = UNNotificationSound.defaultSound;
        UNNotificationRequest *request = [UNNotificationRequest
            requestWithIdentifier:[NSString stringWithFormat:
                @"ab.news.%@", NSUUID.UUID.UUIDString]
            content:content trigger:nil];
        [center addNotificationRequest:request withCompletionHandler:nil];
    }];
}

+ (BOOL)isSelfUpdateSkippedVersion:(NSString *)version {
    NSString *skipped = [NSUserDefaults.standardUserDefaults
        stringForKey:@"ab.selfUpdateSkippedVersion"];
    return version.length > 0 && [skipped isEqualToString:version];
}

+ (void)skipSelfUpdateVersion:(NSString *)version {
    if (version.length == 0) return;
    [NSUserDefaults.standardUserDefaults setObject:version
        forKey:@"ab.selfUpdateSkippedVersion"];
    [self syncDesktopBadgeWithCachedApps];
}

+ (BOOL)isSelfUpdateDeferredVersion:(NSString *)version {
    if (version.length == 0) return NO;
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    NSString *deferred = [ud stringForKey:@"ab.selfUpdateDeferredVersion"];
    NSDate *until = [ud objectForKey:@"ab.selfUpdateDeferredUntil"];
    return [deferred isEqualToString:version] &&
        [until isKindOfClass:NSDate.class] &&
        [until timeIntervalSinceNow] > 0;
}

+ (void)deferSelfUpdateVersion:(NSString *)version {
    if (version.length == 0) return;
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    [ud setObject:version forKey:@"ab.selfUpdateDeferredVersion"];
    [ud setObject:[NSDate dateWithTimeIntervalSinceNow:6 * 60 * 60]
           forKey:@"ab.selfUpdateDeferredUntil"];
}

+ (NSString *)monitorIdentityForApp:(ABSourceApp *)app {
    return [self identityForApp:app];
}

+ (NSInteger)monitoredCount {
    NSMutableDictionary *records = [self records];
    [records removeObjectForKey:@"app.altbridge.client"];
    return (NSInteger)records.count; // 本体不列入监控
}

+ (void)setPaused:(BOOL)paused forIdentity:(NSString *)identity {
    if (identity.length == 0 ||
        [identity isEqualToString:@"app.altbridge.client"]) return;
    NSMutableDictionary *records = [self records];
    NSMutableDictionary *record = [records[identity] mutableCopy];
    if (!record) return;
    record[@"paused"] = @(paused);
    records[identity] = record;
    [self saveRecords:records];
}

+ (void)removeIdentity:(NSString *)identity {
    if (identity.length == 0 ||
        [identity isEqualToString:@"app.altbridge.client"]) return;
    NSMutableDictionary *records = [self records];
    [records removeObjectForKey:identity];
    [self saveRecords:records];
}

+ (NSDictionary *)allRecords {
    return [self records];
}

+ (void)restoreRecords:(NSDictionary *)records {
    if (![records isKindOfClass:NSDictionary.class]) return;
    NSMutableDictionary *clean = [NSMutableDictionary dictionary];
    for (id key in records) {
        id value = records[key];
        if ([key isKindOfClass:NSString.class] &&
            [value isKindOfClass:NSDictionary.class] &&
            [value[@"installedVersion"] isKindOfClass:NSString.class]) {
            clean[key] = value;
        }
    }
    [self saveRecords:clean];
    [self records]; // 本体记录同步为 Bundle 版本
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kNotifiedKey];
}

@end
#pragma mark - 更新监控列表页

@interface ABMonitorItem : NSObject
@property (nonatomic, copy) NSString *identity;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) NSString *iconURL;
@property (nonatomic, copy, nullable) NSString *installedVersion;
@property (nonatomic, assign) BOOL paused;
@property (nonatomic, strong, nullable) ABSourceApp *app;
@property (nonatomic, readonly) BOOL isSelf;
@property (nonatomic, readonly, nullable) NSString *latestVersion;
@property (nonatomic, readonly) BOOL hasUpdate;
@end

@implementation ABMonitorItem
- (BOOL)isSelf { return [self.identity isEqualToString:@"app.altbridge.client"]; }
- (NSString *)latestVersion {
    ABAppVersion *latest = self.app.latestVersion;
    NSString *value = latest.marketingVersion.length > 0
        ? latest.marketingVersion : latest.version;
    NSString *cleaned = ABCleanVersionString(value ?: @"");
    return cleaned.length > 0 ? cleaned : nil;
}
- (BOOL)hasUpdate {
    if (self.paused || self.installedVersion.length == 0 ||
        self.latestVersion.length == 0) return NO;
    if (self.isSelf &&
        [ABUpdateMonitor isSelfUpdateSkippedVersion:self.latestVersion])
        return NO;
    return [ABUpdateMonitor compareVersion:self.latestVersion
                                toVersion:self.installedVersion]
        == NSOrderedDescending;
}
@end

@interface ABUpdateMonitorViewController ()
@property (nonatomic, strong) NSArray<ABMonitorItem *> *items;
@property (nonatomic, strong) NSArray<NSArray<ABMonitorItem *> *> *sections;
@property (nonatomic, strong) NSArray<NSString *> *sectionTitles;
@property (nonatomic, strong) UIView *emptyView;
@property (nonatomic, strong) UILabel *summaryLabel;
@property (nonatomic, strong) UILabel *updatedLabel;
@property (nonatomic, strong) UIProgressView *progressView;
@property (nonatomic, assign) BOOL manualRefreshing;
@property (nonatomic, strong) UIButton *batchButton;
@property (nonatomic, strong) NSLayoutConstraint *batchHeightConstraint;
/// 批量更新状态：进行中禁用按钮防重复，队列逐个串行下载
@property (nonatomic, assign) BOOL batchUpdating;
@property (nonatomic, strong) NSMutableArray<ABSourceApp *> *batchQueue;
@property (nonatomic, assign) NSInteger batchTotal;
@property (nonatomic, assign) NSInteger batchDone;
@property (nonatomic, assign) NSInteger batchFailed;
@property (nonatomic, assign) NSInteger batchSkipped;
@property (nonatomic, assign) NSUInteger loadToken;
@property (nonatomic, strong, nullable) NSDate *lastDataDate;
@end

@implementation ABUpdateMonitorViewController

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [ABTheme applyReadableWidthToTableView:self.tableView];
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"更新监控";
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    // 与商店行同一语言：62pt 图标、分隔线对齐文字左缘（90）
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 90, 0, 0);
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 82;
    UIRefreshControl *refresh = [UIRefreshControl new];
    [refresh addTarget:self action:@selector(pullRefresh)
      forControlEvents:UIControlEventValueChanged];
    self.refreshControl = refresh;
    UIBarButtonItem *refreshButton = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                style:UIBarButtonItemStylePlain
               target:self action:@selector(refreshTapped)];
    refreshButton.accessibilityLabel = @"刷新";
    self.navigationItem.rightBarButtonItem = refreshButton;
    [self installHeader];
    [self installEmptyView];
    [self reloadWithApps:[self cachedApps]];
    [self fetchAppsForce:NO];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadWithApps:[self cachedApps]];
}

/// 列表头：汇总（N 个应用 · M 可更新）+ 更新于 + 下拉进度条，
/// 与商店「更新于」行同一口径，随内容滚动不吸顶
- (void)installHeader {
    UIView *header = [[UIView alloc] initWithFrame:
        CGRectMake(0, 0, self.view.bounds.size.width, 46)];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.summaryLabel = [UILabel new];
    self.summaryLabel.font = [UIFontMetrics.defaultMetrics scaledFontForFont:
        [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]
         maximumPointSize:19];
    self.summaryLabel.adjustsFontForContentSizeCategory = YES;
    self.summaryLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.updatedLabel = [UILabel new];
    self.updatedLabel.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.updatedLabel.textColor = ABTheme.secondaryTextColor;
    self.updatedLabel.adjustsFontForContentSizeCategory = YES;
    self.updatedLabel.textAlignment = NSTextAlignmentRight;
    self.updatedLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.updatedLabel setContentHuggingPriority:UILayoutPriorityRequired
                                        forAxis:UILayoutConstraintAxisHorizontal];
    self.progressView = [[UIProgressView alloc]
        initWithProgressViewStyle:UIProgressViewStyleDefault];
        self.progressView.accessibilityLabel = @"检查更新进度";
    
    self.progressView.progressTintColor = ABTheme.accentColor;
    self.progressView.hidden = YES;
    self.progressView.translatesAutoresizingMaskIntoConstraints = NO;
    // 全部更新：有可更新时出现在汇总下方（整宽胶囊，原生按钮），
    // 无可更新时收起不占位
    UIButtonConfiguration *batchConfig =
        [UIButtonConfiguration filledButtonConfiguration];
    batchConfig.title = @"全部更新";
    batchConfig.image = [UIImage systemImageNamed:
        @"arrow.triangle.2.circlepath"];
    batchConfig.imagePadding = 6;
    batchConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    batchConfig.baseBackgroundColor = ABTheme.accentFilledBackgroundColor;
    batchConfig.baseForegroundColor = UIColor.whiteColor;
    batchConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(
            NSDictionary<NSAttributedStringKey, id> *attrs) {
            NSMutableDictionary *updated = [attrs mutableCopy];
            updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                scaledFontForFont:[UIFont systemFontOfSize:15
                                                    weight:UIFontWeightSemibold]
                 maximumPointSize:18];
            return updated;
        };
    self.batchButton = [UIButton buttonWithConfiguration:batchConfig
                                           primaryAction:nil];
    self.batchButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.batchButton.hidden = YES;
    [self.batchButton addTarget:self action:@selector(batchUpdateTapped)
               forControlEvents:UIControlEventTouchUpInside];
    self.batchHeightConstraint =
        [self.batchButton.heightAnchor constraintEqualToConstant:0];
    [header addSubview:self.summaryLabel];
    [header addSubview:self.updatedLabel];
    [header addSubview:self.batchButton];
    [header addSubview:self.progressView];
    [NSLayoutConstraint activateConstraints:@[
        [self.summaryLabel.leadingAnchor
            constraintEqualToAnchor:header.leadingAnchor constant:16],
        [self.summaryLabel.topAnchor
            constraintEqualToAnchor:header.topAnchor constant:10],
        [self.updatedLabel.trailingAnchor
            constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [self.updatedLabel.centerYAnchor
            constraintEqualToAnchor:self.summaryLabel.centerYAnchor],
        [self.updatedLabel.leadingAnchor
            constraintGreaterThanOrEqualToAnchor:self.summaryLabel.trailingAnchor
                                        constant:8],
        [self.batchButton.leadingAnchor
            constraintEqualToAnchor:header.leadingAnchor constant:16],
        [self.batchButton.trailingAnchor
            constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [self.batchButton.topAnchor
            constraintEqualToAnchor:self.summaryLabel.bottomAnchor constant:10],
        self.batchHeightConstraint,
        [self.progressView.leadingAnchor
            constraintEqualToAnchor:header.leadingAnchor constant:16],
        [self.progressView.trailingAnchor
            constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [self.progressView.topAnchor
            constraintEqualToAnchor:self.batchButton.bottomAnchor constant:8],
    ]];
    self.tableView.tableHeaderView = header;
}

/// 可批量更新的应用：可更新且源里有下载链接（无链接的只能点详情看）
- (NSArray<ABSourceApp *> *)batchUpdatableApps {
    NSMutableArray<ABSourceApp *> *apps = [NSMutableArray array];
    for (ABMonitorItem *item in self.items)
        if (item.hasUpdate && item.app &&
            item.app.latestVersion.downloadURL.length > 0)
            [apps addObject:item.app];
    return apps;
}

- (void)updateSummary {
    NSInteger updates = 0;
    for (ABMonitorItem *item in self.items)
        if (item.hasUpdate) updates++;
    if (!self.manualRefreshing) { // 进度文案优先时不覆盖汇总行
        self.summaryLabel.text = updates > 0
            ? [NSString stringWithFormat:@"%lu 个应用 · %ld 个可更新",
                  (unsigned long)self.items.count, (long)updates]
            : [NSString stringWithFormat:@"%lu 个应用",
                  (unsigned long)self.items.count];
        self.updatedLabel.text = self.lastDataDate
            ? [NSString stringWithFormat:@"更新于%@",
                  [ABTheme formatRelativeDate:self.lastDataDate]] : nil;
    }
    // 全部更新按钮：批量进行中显示进度并禁用（防重复点按），
    // 无可下载更新时收起
    NSInteger batchCount = (NSInteger)[self batchUpdatableApps].count;
    BOOL showBatch = self.batchUpdating || batchCount > 0;
    self.batchButton.hidden = !showBatch;
    self.batchHeightConstraint.constant = showBatch ? 44 : 0;
    self.batchButton.enabled = !self.batchUpdating;
    UIButtonConfiguration *config = self.batchButton.configuration;
    config.title = self.batchUpdating
        ? [NSString stringWithFormat:@"正在更新 %ld/%ld…",
              (long)MIN(self.batchDone + self.batchFailed +
                        self.batchSkipped + 1, self.batchTotal),
              (long)self.batchTotal]
        : [NSString stringWithFormat:@"全部更新（%ld）", (long)batchCount];
    self.batchButton.configuration = config;
    // 列表头高度随按钮显隐/字号调整，重设 frame 才生效
    UIView *header = self.tableView.tableHeaderView;
    if (header) {
        [header layoutIfNeeded];
        CGFloat summaryHeight =
            ceil(self.summaryLabel.intrinsicContentSize.height);
        CGFloat height = 10 + summaryHeight +
            (showBatch ? 10 + 44 : 0) +
            (self.manualRefreshing ? 14 : 10);
        if (fabs(header.frame.size.height - height) > 0.5) {
            CGRect frame = header.frame;
            frame.size.height = height;
            header.frame = frame;
            self.tableView.tableHeaderView = header;
        }
    }
}

/// 全部更新：确认后逐个走现有下载流程（镜像加速/断点续传/落下载库），
/// 串行不并发；已在下载的跳过、本地已有最新版的直接记为已更新，
/// 成功才记已装版本，失败保留可更新状态可重试。
- (void)batchUpdateTapped {
    if (self.batchUpdating) return;
    NSArray<ABSourceApp *> *apps = [self batchUpdatableApps];
    if (apps.count == 0) return;
    long long totalSize = 0;
    BOOL unknownSize = NO;
    for (ABSourceApp *app in apps) {
        if (app.latestVersion.size > 0)
            totalSize += app.latestVersion.size;
        else unknownSize = YES;
    }
    NSString *sizeText = totalSize > 0
        ? [NSString stringWithFormat:@"，共%@%@",
              unknownSize ? @"约 " : @"",
              [ABTheme formatBytes:totalSize]] : @"";
    UIAlertController *confirm = [UIAlertController
        alertControllerWithTitle:[NSString stringWithFormat:
            @"全部更新 %lu 个应用？", (unsigned long)apps.count]
        message:[NSString stringWithFormat:
            @"将逐个下载到本地%@，完成后在「我的 → 已下载」"
            @"分享安装。", sizeText]
        preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:@"开始更新"
        style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) {
            [weakSelf startBatchUpdateWithApps:apps];
        }]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)startBatchUpdateWithApps:(NSArray<ABSourceApp *> *)apps {
    if (self.batchUpdating || apps.count == 0) return;
    self.batchUpdating = YES;
    self.batchQueue = [apps mutableCopy];
    self.batchTotal = (NSInteger)apps.count;
    self.batchDone = 0;
    self.batchFailed = 0;
    self.batchSkipped = 0;
    [self updateSummary];
    [self runNextBatchUpdate];
}

- (void)runNextBatchUpdate {
    if (self.batchQueue.count == 0) {
        self.batchUpdating = NO;
        [self reloadWithApps:[self cachedApps]];
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        if (self.batchDone > 0)
            [parts addObject:[NSString stringWithFormat:
                @"已下载 %ld 个", (long)self.batchDone]];
        if (self.batchSkipped > 0)
            [parts addObject:[NSString stringWithFormat:
                @"%ld 个正在下载已跳过", (long)self.batchSkipped]];
        if (self.batchFailed > 0)
            [parts addObject:[NSString stringWithFormat:
                @"%ld 个失败，可重试", (long)self.batchFailed]];
        [ABToast show:parts.count > 0
            ? [parts componentsJoinedByString:@"，"]
            : @"全部更新完成" inView:self.view];
        return;
    }
    ABSourceApp *app = self.batchQueue.firstObject;
    [self.batchQueue removeObjectAtIndex:0];
    ABAppVersion *version = app.latestVersion;
    __weak typeof(self) weakSelf = self;
    void (^advance)(void) = ^{
        [weakSelf updateSummary];
        [weakSelf runNextBatchUpdate];
    };
    // 本地已有该版本文件：不重复下载，直接记为已更新
    if ([ABDownloadLibrary itemForSourceURL:version.downloadURL]) {
        [ABUpdateMonitor recordGetForApp:app version:version];
        self.batchDone++;
        advance();
        return;
    }
    // 已在下载（单点更新/下载库续传中）：跳过防重复，完成后其
    // 原流程会记版本；这里不重复启动同一下载
    for (NSDictionary *record in [ABIPAShare incompleteDownloads]) {
        if ([record[@"running"] boolValue] &&
            [record[@"key"] isEqualToString:version.downloadURL]) {
            self.batchSkipped++;
            advance();
            return;
        }
    }
    [ABIPAShare downloadFrom:self
                         url:[ABMirror proxifiedURLString:
                                 version.downloadURL ?: @""]
                 fallbackURL:version.downloadURL
                        name:version.downloadURL.lastPathComponent
                      sha256:version.sha256
                     appName:app.name
                     version:version.displayVersion
                       quiet:YES
                  completion:^(ABDownloadedIPA *item,
                               NSString *errorMessage) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (item) {
                [ABUpdateMonitor recordGetForApp:app version:version];
                weakSelf.batchDone++;
                // 行状态即时更新（已更新的移出可更新区）
                [weakSelf reloadWithApps:[weakSelf cachedApps]];
            } else {
                weakSelf.batchFailed++;
            }
            advance();
        });
    }];
}

- (NSArray<ABSourceApp *> *)cachedApps {
    NSArray<ABSourceApp *> *repoApps = nil;
    NSArray<ABFeedGroup *> *groups = nil;
    [ABLocalSource loadCachedSnapshotRepoApps:&repoApps
                                   feedGroups:&groups dataDate:nil];
    NSMutableArray *apps = [NSMutableArray arrayWithArray:repoApps ?: @[]];
    for (ABFeedGroup *group in groups ?: @[])
        [apps addObjectsFromArray:group.apps ?: @[]];
    return apps;
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    [ABPullRefreshGate trackScrollView:scrollView];
}

- (void)pullRefresh {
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
    [self fetchAppsForce:YES];
}

- (void)fetchAppsForce:(BOOL)force {
    NSUInteger token = ++self.loadToken;
    self.manualRefreshing = force;
    if (force) {
        // 下拉触发后立刻收起菊花，只留列表头进度条+文案（Allen 要求）
        [self.refreshControl endRefreshing];
        self.refreshControl.attributedTitle = nil;
        self.summaryLabel.text = @"正在更新…";
        self.updatedLabel.text = nil;
        self.progressView.hidden = NO;
        [self updateSummary]; // 列表头给进度条留高
        [self.progressView setProgress:0 animated:NO];
    }
    __weak typeof(self) weakSelf = self;
    [ABLocalSource fetchGroupedForceRefresh:force
        progress:^(NSInteger completed, NSInteger total) {
            if (!weakSelf || token != weakSelf.loadToken || !force) return;
            NSString *text = total > 0
                ? [NSString stringWithFormat:@"正在更新 %ld/%ld",
                      (long)completed, (long)total] : @"正在更新…";
            weakSelf.summaryLabel.text = text;
            weakSelf.progressView.hidden = NO;
            [weakSelf.progressView
                setProgress:total > 0
                    ? (float)completed / (float)total : 0
                   animated:total > 0];
        }
        stateCompletion:^(NSArray<ABSourceApp *> *repoApps,
                          NSArray<ABFeedGroup *> *feedGroups,
                          NSArray<NSString *> *failures,
                          NSError *error,
                          ABLocalSourceFetchState state,
                          NSDate *dataDate, BOOL isFinal, BOOL changed) {
        if (!weakSelf || token != weakSelf.loadToken) return;
        NSMutableArray *apps =
            [NSMutableArray arrayWithArray:repoApps ?: @[]];
        for (ABFeedGroup *group in feedGroups ?: @[])
            [apps addObjectsFromArray:group.apps ?: @[]];
        if (dataDate) weakSelf.lastDataDate = dataDate;
        if (apps.count > 0) [weakSelf reloadWithApps:apps];
        if (isFinal) {
            weakSelf.manualRefreshing = NO;
            weakSelf.progressView.hidden = YES;
            [weakSelf.refreshControl endRefreshing];
            weakSelf.refreshControl.attributedTitle = nil;
            [weakSelf updateSummary];
            if (force && failures.count > 0)
                [ABToast show:[NSString stringWithFormat:
                    @"%lu 项更新失败，已保留旧数据",
                    (unsigned long)failures.count] inView:weakSelf.view];
        }
    }];
}

- (void)reloadWithApps:(NSArray<ABSourceApp *> *)apps {
    NSMutableDictionary<NSString *, ABSourceApp *> *byIdentity =
        [NSMutableDictionary dictionary];
    for (ABSourceApp *app in apps) {
        NSString *identity = [ABUpdateMonitor monitorIdentityForApp:app];
        if (identity.length > 0 && !byIdentity[identity])
            byIdentity[identity] = app;
    }
    NSMutableArray<ABMonitorItem *> *items = [NSMutableArray array];
    NSDictionary *records = [ABUpdateMonitor allRecords];
    for (NSString *identity in records) {
        // 本体移出监控列表（Allen 要求）：自更新走弹窗/检查更新
        if ([identity isEqualToString:@"app.altbridge.client"]) continue;
        NSDictionary *record = records[identity];
        if (![record isKindOfClass:NSDictionary.class]) continue;
        ABMonitorItem *item = [ABMonitorItem new];
        item.identity = identity;
        item.app = byIdentity[identity];
        item.name = item.app.name.length > 0 ? item.app.name
            : ([record[@"name"] isKindOfClass:NSString.class] &&
               [record[@"name"] length] > 0 ? record[@"name"] : identity);
        item.iconURL = item.app.iconURL.length > 0 ? item.app.iconURL
            : ([record[@"iconURL"] isKindOfClass:NSString.class]
               ? record[@"iconURL"] : nil);
        item.installedVersion = item.isSelf
            ? [ABUpdateMonitor selfVersion]
            : ([record[@"installedVersion"] isKindOfClass:NSString.class]
               ? record[@"installedVersion"] : nil);
        item.paused = [record[@"paused"] boolValue];
        [items addObject:item];
    }
    [items sortUsingComparator:^NSComparisonResult(ABMonitorItem *a,
                                                   ABMonitorItem *b) {
        if (a.hasUpdate != b.hasUpdate) return a.hasUpdate
            ? NSOrderedAscending : NSOrderedDescending;
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
    self.items = items;
    NSMutableArray<ABMonitorItem *> *updatable = [NSMutableArray array];
    NSMutableArray<ABMonitorItem *> *latest = [NSMutableArray array];
    for (ABMonitorItem *item in items)
        [item.hasUpdate ? updatable : latest addObject:item];
    NSMutableArray *sections = [NSMutableArray array];
    NSMutableArray *titles = [NSMutableArray array];
    if (updatable.count > 0) {
        [sections addObject:updatable]; [titles addObject:@"可更新"];
    }
    if (latest.count > 0) {
        [sections addObject:latest]; [titles addObject:@"已是最新"];
    }
    // 只有一区时不显示分区标题，避免与汇总重复
    self.sections = sections;
    self.sectionTitles = sections.count > 1 ? titles : @[];
    self.tableView.backgroundView = items.count == 0 ? self.emptyView : nil;
    self.tableView.tableHeaderView.hidden = items.count == 0;
    [self.tableView reloadData];
    [self updateSummary];
}

- (ABMonitorItem *)itemAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section >= (NSInteger)self.sections.count) return nil;
    NSArray<ABMonitorItem *> *rows = self.sections[indexPath.section];
    return indexPath.row < (NSInteger)rows.count ? rows[indexPath.row] : nil;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)self.sections.count;
}

- (NSString *)tableView:(UITableView *)tableView
titleForHeaderInSection:(NSInteger)section {
    return section < (NSInteger)self.sectionTitles.count
        ? self.sectionTitles[section] : nil;
}

- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    return section < (NSInteger)self.sections.count
        ? (NSInteger)self.sections[section].count : 0;
}

- (void)refreshTapped {
    [self fetchAppsForce:YES];
}

- (void)goToStore {
    [self.navigationController popToRootViewControllerAnimated:NO];
    self.tabBarController.selectedIndex = 0;
}

/// 空状态：居中铃铛 + 说明 + 去商店按钮（不再贴在列表里像一行应用）
- (void)installEmptyView {
    UIView *empty = [UIView new];
    UIImageView *bell = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"bell"
            withConfiguration:[UIImageSymbolConfiguration
                configurationWithPointSize:44
                                    weight:UIImageSymbolWeightLight]]];
    bell.tintColor = UIColor.tertiaryLabelColor;
    bell.contentMode = UIViewContentModeScaleAspectFit;
    UILabel *title = [UILabel new];
    title.text = @"还没有监控应用";
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    title.textAlignment = NSTextAlignmentCenter;
    UILabel *detail = [UILabel new];
    detail.text = @"在商店获取、导入或下载应用后会自动加入监控；"
                  @"也可以在应用详情顶部点铃铛手动加入。";
    detail.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    detail.textColor = ABTheme.secondaryTextColor;
    detail.textAlignment = NSTextAlignmentCenter;
    detail.numberOfLines = 0;
    UIButtonConfiguration *config =
        [UIButtonConfiguration filledButtonConfiguration];
    config.title = @"去商店逛逛";
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.contentInsets = NSDirectionalEdgeInsetsMake(10, 22, 10, 22);
    config.baseBackgroundColor = ABTheme.accentFilledBackgroundColor;
    UIButton *button = [UIButton buttonWithConfiguration:config
                                           primaryAction:nil];
    [button addTarget:self action:@selector(goToStore)
     forControlEvents:UIControlEventTouchUpInside];
    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[bell, title, detail, button]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    for (UIView *view in @[bell, title, detail, button])
        view.translatesAutoresizingMaskIntoConstraints = NO;
    [empty addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.centerXAnchor constraintEqualToAnchor:empty.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:empty.centerYAnchor
                                            constant:-40],
        [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:empty.leadingAnchor constant:40],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:empty.trailingAnchor constant:-40],
        [detail.widthAnchor constraintLessThanOrEqualToConstant:320],
    ]];
    self.emptyView = empty;
}

- (NSString *)statusTextForItem:(ABMonitorItem *)item {
    if (item.paused) return @"已暂停";
    if (item.hasUpdate) return @"可更新";
    if (item.isSelf && item.latestVersion.length > 0 &&
        [ABUpdateMonitor isSelfUpdateSkippedVersion:item.latestVersion])
        return @"已跳过此版本";
    if (item.latestVersion.length > 0) return @"已是最新";
    return @"源中未找到";
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    ABMonitorItem *item = [self itemAtIndexPath:indexPath];
    static NSString *reuse = @"ABMonitorCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuse];
    ABIconView *icon = nil;
    UILabel *nameLabel = nil, *metaLabel = nil, *statusLabel = nil;
    UIView *statusPill = nil;
    ABGetButton *updateButton = nil;
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                      reuseIdentifier:reuse];
        cell.backgroundColor = UIColor.clearColor;
        cell.contentView.backgroundColor = UIColor.clearColor;
        icon = [ABIconView new];
        icon.tag = 1;
        icon.translatesAutoresizingMaskIntoConstraints = NO;
        nameLabel = [UILabel new]; nameLabel.tag = 2;
        metaLabel = [UILabel new]; metaLabel.tag = 3;
        statusPill = [UIView new]; statusPill.tag = 4;
        statusLabel = [UILabel new]; statusLabel.tag = 5;
        for (UILabel *label in @[nameLabel, metaLabel, statusLabel]) {
            label.translatesAutoresizingMaskIntoConstraints = NO;
            label.adjustsFontForContentSizeCategory = YES;
            label.numberOfLines = 1;
            label.lineBreakMode = NSLineBreakByTruncatingTail;
        }
        nameLabel.font = [UIFontMetrics.defaultMetrics
            scaledFontForFont:[UIFont systemFontOfSize:16
                                                weight:UIFontWeightSemibold]
             maximumPointSize:20];
        metaLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        metaLabel.textColor = ABTheme.secondaryTextColor;
        // 状态胶囊（与商店「获取」胶囊同一语言）：固定内边距、圆角全圆
        statusPill.layer.cornerRadius = 15;
        statusPill.layer.cornerCurve = kCACornerCurveContinuous;
        statusPill.translatesAutoresizingMaskIntoConstraints = NO;
        statusLabel.font = [UIFontMetrics.defaultMetrics
            scaledFontForFont:[UIFont systemFontOfSize:13
                                                weight:UIFontWeightBold]
             maximumPointSize:16];
        statusLabel.textAlignment = NSTextAlignmentCenter;
        [statusPill addSubview:statusLabel];
        [statusPill setContentHuggingPriority:UILayoutPriorityRequired
                                      forAxis:UILayoutConstraintAxisHorizontal];
        [statusPill setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                   forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *textStack = [[UIStackView alloc]
            initWithArrangedSubviews:@[nameLabel, metaLabel]];
        textStack.axis = UILayoutConstraintAxisVertical;
        textStack.spacing = 3;
        textStack.translatesAutoresizingMaskIntoConstraints = NO;
        // 行内「更新」按钮：可更新时替代状态胶囊，点按直接出获取菜单，
        // 不用先点进详情再找「获取」（Allen 反馈动线困惑）
        UIButtonConfiguration *updateConfig =
            [UIButtonConfiguration filledButtonConfiguration];
        updateConfig.title = @"更新";
        updateConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        updateConfig.contentInsets = NSDirectionalEdgeInsetsMake(6, 16, 6, 16);
        UIBackgroundConfiguration *updateBackground = updateConfig.background;
        updateBackground.backgroundInsets =
            NSDirectionalEdgeInsetsMake(7, 0, 7, 0);
        updateConfig.background = updateBackground;
        updateConfig.baseBackgroundColor = ABTheme.accentFilledBackgroundColor;
        updateConfig.baseForegroundColor = UIColor.whiteColor;
        updateConfig.titleTextAttributesTransformer =
            ^NSDictionary<NSAttributedStringKey, id> *(
                NSDictionary<NSAttributedStringKey, id> *attrs) {
                NSMutableDictionary *updated = [attrs mutableCopy];
                updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                    scaledFontForFont:[UIFont systemFontOfSize:15
                                                        weight:UIFontWeightBold]
                     maximumPointSize:17];
                return updated;
            };
        updateButton = [ABGetButton buttonWithConfiguration:updateConfig
                                              primaryAction:nil];
        updateButton.tag = 6;
        updateButton.translatesAutoresizingMaskIntoConstraints = NO;
        [updateButton addTarget:self action:@selector(monitorUpdateTapped:)
               forControlEvents:UIControlEventTouchUpInside];
        [updateButton setContentHuggingPriority:UILayoutPriorityRequired
                                        forAxis:UILayoutConstraintAxisHorizontal];
        [updateButton setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                      forAxis:UILayoutConstraintAxisHorizontal];
        [cell.contentView addSubview:icon];
        [cell.contentView addSubview:textStack];
        [cell.contentView addSubview:statusPill];
        [cell.contentView addSubview:updateButton];
        [NSLayoutConstraint activateConstraints:@[
            [icon.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [icon.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            [icon.widthAnchor constraintEqualToConstant:62],
            [icon.heightAnchor constraintEqualToConstant:62],
            [icon.topAnchor constraintGreaterThanOrEqualToAnchor:cell.contentView.topAnchor constant:10],
            [icon.bottomAnchor constraintLessThanOrEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
            [textStack.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
            [textStack.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            [textStack.topAnchor constraintGreaterThanOrEqualToAnchor:cell.contentView.topAnchor constant:10],
            [textStack.bottomAnchor constraintLessThanOrEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
            [statusPill.leadingAnchor constraintGreaterThanOrEqualToAnchor:textStack.trailingAnchor constant:10],
            [statusPill.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [statusPill.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            [statusPill.heightAnchor constraintEqualToConstant:30],
            [statusPill.widthAnchor constraintGreaterThanOrEqualToConstant:64],
            [statusLabel.leadingAnchor constraintEqualToAnchor:statusPill.leadingAnchor constant:10],
            [statusLabel.trailingAnchor constraintEqualToAnchor:statusPill.trailingAnchor constant:-10],
            [statusLabel.centerYAnchor constraintEqualToAnchor:statusPill.centerYAnchor],
            [updateButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:textStack.trailingAnchor constant:10],
            [updateButton.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [updateButton.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            [updateButton.heightAnchor constraintEqualToConstant:44],
            [updateButton.widthAnchor constraintGreaterThanOrEqualToConstant:68],
        ]];
    } else {
        icon = [cell.contentView viewWithTag:1];
        nameLabel = [cell.contentView viewWithTag:2];
        metaLabel = [cell.contentView viewWithTag:3];
        statusPill = [cell.contentView viewWithTag:4];
        statusLabel = [cell.contentView viewWithTag:5];
        updateButton = [cell.contentView viewWithTag:6];
    }
    [icon setIconURL:item.iconURL.length > 0
        ? [NSURL URLWithString:item.iconURL] : nil
                name:item.name tintHex:item.app.tintColor];
    nameLabel.text = item.name;
    NSString *installed = item.installedVersion.length > 0
        ? [@"v" stringByAppendingString:item.installedVersion] : @"未知版本";
    // 版本信息去重：已是最新只显示一个版本号，不再「已装 vX → 最新 vX」
    if (item.latestVersion.length == 0) {
        metaLabel.text = [NSString stringWithFormat:@"已装 %@", installed];
    } else if ([ABUpdateMonitor compareVersion:item.latestVersion
                                   toVersion:item.installedVersion ?: @""]
               == NSOrderedSame) {
        metaLabel.text = installed;
    } else {
        metaLabel.text = [NSString stringWithFormat:@"已装 %@ → 最新 v%@",
            installed, item.latestVersion];
    }
    statusLabel.text = [self statusTextForItem:item];
    if (item.hasUpdate) {
        statusPill.backgroundColor = ABTheme.accentFilledBackgroundColor;
        statusLabel.textColor = UIColor.whiteColor;
    } else if (item.paused) {
        statusPill.backgroundColor =
            [UIColor.systemOrangeColor colorWithAlphaComponent:0.18];
        statusLabel.textColor = ABTheme.statusWarningColor;
    } else {
        statusPill.backgroundColor = UIColor.secondarySystemFillColor;
        statusLabel.textColor = ABTheme.secondaryTextColor;
    }
    BOOL showUpdate = item.hasUpdate && item.app &&
        item.app.latestVersion.downloadURL.length > 0;
    updateButton.hidden = !showUpdate;
    statusPill.hidden = showUpdate;
    if (showUpdate) {
        updateButton.appName = item.name;
        updateButton.updateAvailable = YES;
        updateButton.downloadKey = item.app.latestVersion.downloadURL;
    }
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessibilityLabel = [NSString stringWithFormat:@"%@，%@，%@",
        item.name, metaLabel.text, statusLabel.text];
    return cell;
}

- (void)monitorUpdateTapped:(ABGetButton *)button {
    if (button.isDownloading) {
        [ABIPAShare cancelDownloadForKey:button.downloadKey];
        return;
    }
    UIView *view = button;
    while (view && ![view isKindOfClass:UITableViewCell.class])
        view = view.superview;
    NSIndexPath *indexPath = view
        ? [self.tableView indexPathForCell:(UITableViewCell *)view] : nil;
    ABMonitorItem *item = indexPath ? [self itemAtIndexPath:indexPath] : nil;
    if (!item) return;
    if (!item.app) return;
    if (item.isSelf) {
        [ABSelfUpdate presentUpdateForApp:item.app fromViewController:self];
    } else {
        [ABAppGetActions presentForApp:item.app
                               version:item.app.latestVersion
                    fromViewController:self];
    }
}

- (void)tableView:(UITableView *)tableView
didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    ABMonitorItem *item = [self itemAtIndexPath:indexPath];
    if (!item) return;
    if (!item.app) {
        [ABToast show:@"当前源中未找到这个应用" inView:self.view];
        return;
    }
    [self.navigationController pushViewController:
        [[ABAppDetailViewController alloc] initWithApp:item.app]
                                         animated:YES];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    ABMonitorItem *item = [self itemAtIndexPath:indexPath];
    if (!item) return nil;
    if (item.isSelf) return nil;
    __weak typeof(self) weakSelf = self;
    UIContextualAction *pause = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleNormal
        title:item.paused ? @"恢复" : @"暂停"
        handler:^(UIContextualAction *action, UIView *sourceView,
                  void (^done)(BOOL)) {
            [ABUpdateMonitor setPaused:!item.paused
                           forIdentity:item.identity];
            [weakSelf reloadWithApps:[weakSelf cachedApps]];
            done(YES);
        }];
    pause.backgroundColor = UIColor.systemOrangeColor;
    UIContextualAction *remove = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
        title:@"取消监控"
        handler:^(UIContextualAction *action, UIView *sourceView,
                  void (^done)(BOOL)) {
            [ABUpdateMonitor removeIdentity:item.identity];
            [weakSelf reloadWithApps:[weakSelf cachedApps]];
            done(YES);
        }];
    UISwipeActionsConfiguration *swipeConfig =
            [UISwipeActionsConfiguration configurationWithActions:@[remove, pause]];
        // 破坏性操作不全滑直接执行，避免误滑删除
        swipeConfig.performsFirstActionWithFullSwipe = NO;
        return swipeConfig;
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                    point:(CGPoint)point {
    ABMonitorItem *item = [self itemAtIndexPath:indexPath];
    if (!item) return nil;
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
            NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
            if (item.app) {
                [actions addObject:[UIAction actionWithTitle:@"查看详情"
                    image:[UIImage systemImageNamed:@"chevron.right"]
                    identifier:nil handler:^(UIAction *action) {
                        [weakSelf.navigationController pushViewController:
                            [[ABAppDetailViewController alloc]
                                initWithApp:item.app] animated:YES];
                    }]];
            }
            if (item.app) {
                UIAction *favorite = [ABFavorites menuActionForApp:item.app
                    fromViewController:weakSelf onChange:nil];
                if (favorite) [actions addObject:favorite];
            }
            if (!item.isSelf) {
                [actions addObject:[UIAction
                    actionWithTitle:item.paused ? @"恢复监控" : @"暂停监控"
                    image:[UIImage systemImageNamed:
                        item.paused ? @"play.circle" : @"pause.circle"]
                    identifier:nil handler:^(UIAction *action) {
                        [ABUpdateMonitor setPaused:!item.paused
                                       forIdentity:item.identity];
                        [weakSelf reloadWithApps:[weakSelf cachedApps]];
                    }]];
                UIAction *remove = [UIAction actionWithTitle:@"取消监控"
                    image:[UIImage systemImageNamed:@"bell.slash"]
                    identifier:nil handler:^(UIAction *action) {
                        [ABUpdateMonitor removeIdentity:item.identity];
                        [weakSelf reloadWithApps:[weakSelf cachedApps]];
                    }];
                remove.attributes = UIMenuElementAttributesDestructive;
                [actions addObject:remove];
            }
            return [UIMenu menuWithTitle:item.name children:actions];
        }];
}

@end
