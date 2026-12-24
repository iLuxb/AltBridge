#import "ABMirror.h"
#import "ABTheme.h"
#import "ABComponents.h"

// 镜像列表数据源（与 docker 服务端 mirrors.mjs 同源）：
// 必须带浏览器 UA + Referer，否则拿到反爬加密响应体（服务端实测）。
static NSString *const ABMirrorSpeedsURL =
    @"https://git.hiwiki.org/data/mirror-speeds.json";
static NSString *const ABMirrorLifecycleURL =
    @"https://git.hiwiki.org/data/mirror-lifecycle.json";
static NSString *const ABMirrorUA =
    @"Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) "
    @"AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 "
    @"Mobile/15E148 Safari/604.1";
static NSString *const ABMirrorReferer = @"https://git.hiwiki.org/zh-CN/mirrors";
// 测速探活目标：官方源 JSON（raw 域名，走镜像的典型小文件）
static NSString *const ABMirrorProbeURL =
    @"https://raw.githubusercontent.com/iLuxb/Alxa/main/source.json";

static NSString *const kEnabled = @"ab.mirror.enabled";
static NSString *const kManualMode = @"ab.mirror.manualMode";
static NSString *const kManualPrefix = @"ab.mirror.manualPrefix";
static NSString *const kListCache = @"ab.mirror.listCache";
static NSString *const kProbeCache = @"ab.mirror.probeCache";
static NSTimeInterval const ABMirrorListTTL = 12 * 60 * 60;

static id ABMirrorJSONValue(id value) {
    return value == NSNull.null ? nil : value;
}
static NSString *ABMirrorString(id value) {
    return [value isKindOfClass:NSString.class] ? value : nil;
}
static NSNumber *ABMirrorNumber(id value) {
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}

@implementation ABMirror

+ (BOOL)enabled {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    // 默认开启：从未设置过视为开（自动选最快，用户不用操心）
    if (![defaults objectForKey:kEnabled]) return YES;
    return [defaults boolForKey:kEnabled];
}
+ (void)setEnabled:(BOOL)enabled {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kEnabled];
}
+ (BOOL)manualMode {
    return [NSUserDefaults.standardUserDefaults boolForKey:kManualMode];
}
+ (void)setManualMode:(BOOL)manualMode {
    [NSUserDefaults.standardUserDefaults setBool:manualMode forKey:kManualMode];
}
+ (NSString *)manualPrefix {
    return [self normalizedPrefix:
        [NSUserDefaults.standardUserDefaults stringForKey:kManualPrefix]];
}
+ (void)setManualPrefix:(NSString *)manualPrefix {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *normalized = [self normalizedPrefix:manualPrefix];
    if (normalized.length > 0) [defaults setObject:normalized forKey:kManualPrefix];
    else [defaults removeObjectForKey:kManualPrefix];
}

+ (NSString *)normalizedPrefix:(NSString *)prefix {
    if (![prefix isKindOfClass:NSString.class]) return nil;
    NSString *value = [prefix stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (value.length == 0) return nil;
    if (![value.lowercaseString hasPrefix:@"http://"] &&
        ![value.lowercaseString hasPrefix:@"https://"])
        value = [@"https://" stringByAppendingString:value];
    if (![value hasSuffix:@"/"]) value = [value stringByAppendingString:@"/"];
    NSURL *url = [NSURL URLWithString:value];
    return url.host.length > 0 ? value : nil;
}

+ (BOOL)isProxiableURLString:(NSString *)urlString {
    if (![urlString isKindOfClass:NSString.class]) return NO;
    NSString *host = [NSURL URLWithString:urlString].host.lowercaseString;
    return [host isEqualToString:@"github.com"] ||
           [host isEqualToString:@"www.github.com"] ||
           [host isEqualToString:@"raw.githubusercontent.com"];
}

+ (NSDictionary *)listCache {
    id cache = [NSUserDefaults.standardUserDefaults objectForKey:kListCache];
    return [cache isKindOfClass:NSDictionary.class] ? cache : nil;
}

+ (NSArray<NSDictionary *> *)cachedMirrors {
    id mirrors = [self listCache][@"mirrors"];
    if (![mirrors isKindOfClass:NSArray.class]) return @[];
    NSMutableArray *result = [NSMutableArray array];
    for (id item in mirrors)
        if ([item isKindOfClass:NSDictionary.class]) [result addObject:item];
    return result;
}

+ (NSDictionary<NSString *, NSNumber *> *)cachedProbeResults {
    id cache = [NSUserDefaults.standardUserDefaults objectForKey:kProbeCache];
    if (![cache isKindOfClass:NSDictionary.class]) return @{};
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (id key in cache) {
        NSNumber *ms = ABMirrorNumber(cache[key][@"ms"]);
        if ([key isKindOfClass:NSString.class] && ms) result[key] = ms;
    }
    return result;
}

+ (NSString *)currentPrefix {
    if (!self.enabled) return nil;
    if (self.manualMode) return self.manualPrefix;
    // 自动：本机测速最快的优先；没测过用列表延迟最优的；
    // 列表也没拉到时返回 nil（直连），后台静默拉一次列表备下次用
    NSDictionary<NSString *, NSNumber *> *probe = [self cachedProbeResults];
    NSString *best = nil;
    double bestMs = DBL_MAX;
    for (NSString *base in probe) {
        double ms = probe[base].doubleValue;
        if (ms > 0 && ms < bestMs) { bestMs = ms; best = base; }
    }
    if (best.length > 0) return [self normalizedPrefix:best];
    NSArray<NSDictionary *> *mirrors = [self cachedMirrors];
    if (mirrors.count > 0)
        return [self normalizedPrefix:ABMirrorString(mirrors.firstObject[@"base"])];
    [self fetchMirrorListForce:NO completion:^(NSArray *m, NSError *e) {}];
    return nil;
}

+ (NSString *)currentDisplayName {
    NSString *prefix = [self currentPrefix];
    return prefix.length > 0 ? [NSURL URLWithString:prefix].host : nil;
}

+ (NSString *)proxifiedURLString:(NSString *)urlString {
    if (![urlString isKindOfClass:NSString.class] || urlString.length == 0)
        return urlString ?: @"";
    NSString *prefix = [self currentPrefix];
    if (prefix.length == 0 || ![self isProxiableURLString:urlString] ||
        [urlString hasPrefix:prefix])
        return urlString;
    return [prefix stringByAppendingString:urlString];
}

#pragma mark - 列表拉取

+ (void)fetchJSON:(NSString *)urlString
       completion:(void (^)(id json, NSError *error))completion {
    NSMutableURLRequest *request = [NSMutableURLRequest
        requestWithURL:[NSURL URLWithString:urlString]
           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
       timeoutInterval:15];
    [request setValue:ABMirrorUA forHTTPHeaderField:@"User-Agent"];
    [request setValue:ABMirrorReferer forHTTPHeaderField:@"Referer"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error || data.length == 0) {
                completion(nil, error ?: [NSError errorWithDomain:@"ABMirror"
                    code:-1 userInfo:@{NSLocalizedDescriptionKey: @"拉取镜像列表失败"}]);
                return;
            }
            if ([response isKindOfClass:NSHTTPURLResponse.class]) {
                NSInteger status = [(NSHTTPURLResponse *)response statusCode];
                if (status < 200 || status >= 300) {
                    completion(nil, [NSError errorWithDomain:@"ABMirror" code:status
                        userInfo:@{NSLocalizedDescriptionKey:
                            [NSString stringWithFormat:@"拉取镜像列表失败（HTTP %ld）",
                                (long)status]}]);
                    return;
                }
            }
            NSError *jsonError = nil;
            id json = [NSJSONSerialization JSONObjectWithData:data options:0
                                                        error:&jsonError];
            completion(json, json ? nil : jsonError);
        });
    }] resume];
}

+ (void)fetchMirrorListForce:(BOOL)force
                  completion:(void (^)(NSArray<NSDictionary *> *,
                                       NSError *))completion {
    NSDictionary *cache = [self listCache];
    NSTimeInterval fetchedAt = ABMirrorNumber(cache[@"fetchedAt"]).doubleValue;
    NSArray<NSDictionary *> *cached = [self cachedMirrors];
    if (!force && cached.count > 0 &&
        NSDate.date.timeIntervalSince1970 - fetchedAt < ABMirrorListTTL) {
        if (completion) completion(cached, nil);
        return;
    }
    [self fetchJSON:ABMirrorSpeedsURL completion:^(id speeds, NSError *error) {
        if (![speeds isKindOfClass:NSDictionary.class]) {
            // 拉取失败保留旧列表，不让镜像设置页变空
            if (completion) completion(cached, cached.count > 0 ? nil : error);
            return;
        }
        [self fetchJSON:ABMirrorLifecycleURL completion:^(id lifecycle,
                                                           NSError *lcError) {
            NSDictionary *offlineSince =
                [lifecycle[@"offlineSince"] isKindOfClass:NSDictionary.class]
                    ? lifecycle[@"offlineSince"] : @{};
            NSSet *retired = [lifecycle[@"retired"] isKindOfClass:NSArray.class]
                ? [NSSet setWithArray:lifecycle[@"retired"]] : [NSSet set];
            NSMutableArray<NSDictionary *> *mirrors = [NSMutableArray array];
            id rawMirrors = speeds[@"mirrors"];
            for (id item in [rawMirrors isKindOfClass:NSArray.class]
                                ? rawMirrors : @[]) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSString *key = ABMirrorString(item[@"key"]);
                NSString *base = [self normalizedPrefix:
                    ABMirrorString(item[@"base"]) ?:
                    (key.length > 0
                        ? [NSString stringWithFormat:@"https://%@/", key] : nil)];
                if (key.length == 0 || base.length == 0) continue;
                if ([retired containsObject:key] ||
                    ABMirrorString(offlineSince[key]).length > 0)
                    continue; // 下架/退役不展示
                NSMutableDictionary *mirror = [NSMutableDictionary dictionary];
                mirror[@"key"] = key;
                mirror[@"base"] = base;
                mirror[@"status"] = ABMirrorString(item[@"status"]) ?: @"";
                NSNumber *latency = ABMirrorNumber(ABMirrorJSONValue(item[@"latency"]));
                NSNumber *speed = ABMirrorNumber(ABMirrorJSONValue(item[@"speed"]));
                if (latency) mirror[@"latency"] = latency;
                if (speed) mirror[@"speed"] = speed;
                [mirrors addObject:mirror];
            }
            // 按数据源延迟排序（ok 优先），自动模式没测速时取第一个
            [mirrors sortUsingComparator:^NSComparisonResult(NSDictionary *a,
                                                             NSDictionary *b) {
                BOOL aOK = [a[@"status"] isEqualToString:@"ok"];
                BOOL bOK = [b[@"status"] isEqualToString:@"ok"];
                if (aOK != bOK) return aOK ? NSOrderedAscending : NSOrderedDescending;
                NSNumber *na = ABMirrorNumber(a[@"latency"]);
                double la = na ? na.doubleValue : DBL_MAX;
                NSNumber *nb = ABMirrorNumber(b[@"latency"]);
                double lb = nb ? nb.doubleValue : DBL_MAX;
                return la < lb ? NSOrderedAscending
                     : la > lb ? NSOrderedDescending : NSOrderedSame;
            }];
            if (mirrors.count > 0) {
                [NSUserDefaults.standardUserDefaults setObject:@{
                    @"fetchedAt": @(NSDate.date.timeIntervalSince1970),
                    @"mirrors": mirrors,
                } forKey:kListCache];
            }
            if (completion)
                completion(mirrors.count > 0 ? mirrors : cached,
                           mirrors.count > 0 || cached.count > 0 ? nil
                               : [NSError errorWithDomain:@"ABMirror" code:-2
                                   userInfo:@{NSLocalizedDescriptionKey:
                                       @"镜像列表为空"}]);
        }];
    }];
}

#pragma mark - 本机测速

+ (void)probeMirrors:(NSArray<NSDictionary *> *)mirrors
          completion:(void (^)(NSArray<NSDictionary *> *))completion {
    // 只测前 12 个（列表已按延迟排好），并发 4，避免网络压力
    NSArray<NSDictionary *> *targets =
        [mirrors subarrayWithRange:NSMakeRange(0, MIN(mirrors.count, 12))];
    if (targets.count == 0) { if (completion) completion(@[]); return; }
    NSMutableArray<NSMutableDictionary *> *results = [NSMutableArray array];
    for (NSDictionary *mirror in targets)
        [results addObject:[mirror mutableCopy]];
    __block NSUInteger next = 0, inflight = 0, finished = 0;
    __block void (^launch)(void);
    void (^launchBlock)(void) = ^{
        while (inflight < 4 && next < targets.count) {
            NSUInteger index = next++;
            inflight++;
            NSString *base = ABMirrorString(targets[index][@"base"]);
            NSString *urlString = [base stringByAppendingString:ABMirrorProbeURL];
            NSMutableURLRequest *request = [NSMutableURLRequest
                requestWithURL:[NSURL URLWithString:urlString]
                   cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
               timeoutInterval:9];
            [request setValue:@"bytes=0-65535" forHTTPHeaderField:@"Range"];
            NSDate *start = NSDate.date;
            [[NSURLSession.sharedSession dataTaskWithRequest:request
                completionHandler:^(NSData *data, NSURLResponse *response,
                                    NSError *error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    NSInteger status = [response isKindOfClass:
                        NSHTTPURLResponse.class]
                        ? [(NSHTTPURLResponse *)response statusCode] : 0;
                    BOOL ok = !error && data.length > 0 &&
                        (status == 200 || status == 206);
                    double ms = [NSDate.date timeIntervalSinceDate:start] * 1000;
                    results[index][@"ms"] = ok ? @(ms) : NSNull.null;
                    inflight--;
                    finished++;
                    if (finished >= targets.count) {
                        // 缓存成功结果（自动模式据此选最快），失败不缓存
                        NSMutableDictionary *cache = [NSMutableDictionary dictionary];
                        for (NSDictionary *result in results) {
                            NSNumber *value = ABMirrorNumber(result[@"ms"]);
                            NSString *resultBase = ABMirrorString(result[@"base"]);
                            if (value && resultBase.length > 0)
                                cache[resultBase] = @{@"ms": value,
                                    @"checkedAt": @(NSDate.date.timeIntervalSince1970)};
                        }
                        if (cache.count > 0)
                            [NSUserDefaults.standardUserDefaults
                                setObject:cache forKey:kProbeCache];
                        [results sortUsingComparator:
                            ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                            NSNumber *ma = ABMirrorNumber(a[@"ms"]);
                            NSNumber *mb = ABMirrorNumber(b[@"ms"]);
                            if (!ma && !mb) return NSOrderedSame;
                            if (!ma) return NSOrderedDescending;
                            if (!mb) return NSOrderedAscending;
                            return ma.doubleValue < mb.doubleValue
                                ? NSOrderedAscending : NSOrderedDescending;
                        }];
                        if (completion) completion(results);
                    } else {
                        launch();
                    }
                });
            }] resume];
        }
    };
    launch = launchBlock;
    launch();
}

@end

#pragma mark - 设置页

@interface ABMirrorSettingsViewController ()
@property (nonatomic, strong) NSArray<NSDictionary *> *mirrors;
@property (nonatomic, assign) BOOL probing;
@property (nonatomic, strong, nullable) NSError *loadError;
@end

@implementation ABMirrorSettingsViewController

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [ABTheme applyReadableWidthToTableView:self.tableView];
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"镜像加速";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.mirrors = @[];
    __weak typeof(self) weakSelf = self;
    [self ab_installHelpButtonWithTitle:@"镜像加速说明"
                       sectionsProvider:^NSArray<NSDictionary *> *{
        return @[@{@"title": @"镜像加速",
                   @"message": @"下载 GitHub 上的 IPA 时经镜像站转发，"
                               @"国内网络通常更快。默认开启并自动选最快，"
                               @"不用管它；下载失败会自动回退直连。\n"
                               @"只加速 github.com 与 raw 链接，"
                               @"GitHub API（带 Token）不走镜像。"}];
    }];
    [ABMirror fetchMirrorListForce:NO
                        completion:^(NSArray<NSDictionary *> *mirrors,
                                     NSError *error) {
        weakSelf.mirrors = mirrors;
        weakSelf.loadError = error;
        [weakSelf.tableView reloadData];
        // 开着且自动模式：进来顺手测一次速，保证选的是本机最快
        if (ABMirror.enabled && !ABMirror.manualMode && mirrors.count > 0)
            [weakSelf runProbe];
    }];
}

- (void)runProbe {
    if (self.probing || self.mirrors.count == 0) return;
    self.probing = YES;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [ABMirror probeMirrors:self.mirrors
                completion:^(NSArray<NSDictionary *> *results) {
        weakSelf.probing = NO;
        // 测过的排前面（快→慢），没测的保持原序跟在后面
        NSMutableSet<NSString *> *probed = [NSMutableSet set];
        for (NSDictionary *result in results)
            if (ABMirrorString(result[@"base"]))
                [probed addObject:result[@"base"]];
        NSMutableArray *merged = [NSMutableArray arrayWithArray:results];
        for (NSDictionary *mirror in weakSelf.mirrors)
            if (![probed containsObject:mirror[@"base"] ?: @""])
                [merged addObject:mirror];
        weakSelf.mirrors = merged;
        [weakSelf.tableView reloadData];
    }];
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3; // 开关与模式 / 镜像列表 / 自定义
}

- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return ABMirror.enabled ? 3 : 1; // 开关 / 模式 / 当前
        case 1: return ABMirror.enabled
            ? MAX((NSInteger)self.mirrors.count, 1) + 1 : 0; // 测速行 + 列表
        default: return ABMirror.enabled ? 1 : 0;
    }
}

- (NSString *)tableView:(UITableView *)tableView
titleForHeaderInSection:(NSInteger)section {
    if (!ABMirror.enabled) return section == 0 ? @"镜像加速" : nil;
    return @[@"镜像加速", @"镜像列表", @"自定义"][section];
}

- (CGFloat)tableView:(UITableView *)tableView
heightForHeaderInSection:(NSInteger)section {
    return [self tableView:tableView titleForHeaderInSection:section].length > 0
        ? UITableViewAutomaticDimension : 6;
}
- (CGFloat)tableView:(UITableView *)tableView
heightForFooterInSection:(NSInteger)section { return 6; }

- (void)tableView:(UITableView *)tableView
  willDisplayCell:(UITableViewCell *)cell
forRowAtIndexPath:(NSIndexPath *)indexPath {
    cell.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    cell.contentView.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
}

- (UITableViewCell *)switchCell {
    UITableViewCell *cell = [UITableViewCell new];
    UIListContentConfiguration *content =
        [UIListContentConfiguration cellConfiguration];
    content.text = @"镜像加速";
    content.secondaryText = ABMirror.enabled
        ? (ABMirror.manualMode ? @"手动指定镜像"
                               : @"自动选最快")
        : @"关闭后全部直连下载";
    content.textProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    content.secondaryTextProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    content.secondaryTextProperties.color = ABTheme.secondaryTextColor;
    content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(8, 16, 8, 16);
    cell.contentConfiguration = content;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UISwitch *toggle = [UISwitch new];
    toggle.on = ABMirror.enabled;
    toggle.accessibilityLabel = @"镜像加速";
    __weak typeof(self) weakSelf = self;
    [toggle addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
        ABMirror.enabled = toggle.on;
        [weakSelf.tableView reloadData];
        if (toggle.on && !ABMirror.manualMode && weakSelf.mirrors.count > 0)
            [weakSelf runProbe];
    }] forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = toggle;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    return cell;
}

- (UITableViewCell *)modeCell {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UISegmentedControl *segment = [[UISegmentedControl alloc]
        initWithItems:@[@"自动选最快", @"手动选择"]];
    segment.selectedSegmentIndex = ABMirror.manualMode ? 1 : 0;
    segment.translatesAutoresizingMaskIntoConstraints = NO;
    __weak typeof(self) weakSelf = self;
    [segment addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
        ABMirror.manualMode = segment.selectedSegmentIndex == 1;
        if (!ABMirror.manualMode) [weakSelf runProbe];
        [weakSelf.tableView reloadData];
    }] forControlEvents:UIControlEventValueChanged];
    [cell.contentView addSubview:segment];
    [NSLayoutConstraint activateConstraints:@[
        [segment.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [segment.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [segment.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
        [segment.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
        [segment.heightAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        if (indexPath.row == 0) return [self switchCell];
        if (indexPath.row == 1) return [self modeCell];
        NSString *current = ABMirror.currentDisplayName;
        return [ABCells valueCellWithTitle:@"当前镜像"
                                     value:current ?: @"直连（未选到可用镜像）"
                                    symbol:@"bolt.fill"
                                     color:UIColor.systemOrangeColor
                                disclosure:NO];
    }
    if (indexPath.section == 2) {
        NSString *custom = ABMirror.manualMode ? ABMirror.manualPrefix : nil;
        return [ABCells valueCellWithTitle:@"自定义镜像前缀"
                                     value:custom.length > 0
                                         ? [NSURL URLWithString:custom].host : nil
                                    symbol:@"link"
                                     color:UIColor.systemGrayColor
                                disclosure:YES];
    }
    // 镜像列表：首行测速，其余逐个镜像
    if (indexPath.row == 0) {
        UITableViewCell *cell = [ABCells valueCellWithTitle:
            self.probing ? @"正在测速…" : @"重新测速"
            value:self.probing ? nil : @"按本机速度排序"
            symbol:@"gauge.with.dots.needle.33percent"
            color:ABTheme.accentColor disclosure:NO];
        if (self.probing) {
            UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
                initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [spinner startAnimating];
            cell.accessoryView = spinner;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        return cell;
    }
    NSInteger index = indexPath.row - 1;
    if (self.mirrors.count == 0) {
        UITableViewCell *cell = [UITableViewCell new];
        UIListContentConfiguration *content =
            [UIListContentConfiguration cellConfiguration];
        content.text = self.loadError ? @"镜像列表拉取失败，点重新测速重试"
                                      : @"正在拉取镜像列表…";
        content.textProperties.font =
            [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        content.textProperties.color = ABTheme.secondaryTextColor;
        content.directionalLayoutMargins =
            NSDirectionalEdgeInsetsMake(10, 16, 10, 16);
        cell.contentConfiguration = content;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    NSDictionary *mirror = self.mirrors[index];
    NSString *base = ABMirrorString(mirror[@"base"]) ?: @"";
    NSNumber *ms = ABMirrorNumber(mirror[@"ms"]) ?:
        ABMirror.cachedProbeResults[base];
    NSString *value = ms ? [NSString stringWithFormat:@"%ld ms",
                               (long)llround(ms.doubleValue)]
        : (ABMirrorNumber(mirror[@"latency"])
            ? [NSString stringWithFormat:@"约 %ld ms",
                  (long)llround(ABMirrorNumber(mirror[@"latency"]).doubleValue)]
            : nil);
    UITableViewCell *cell = [ABCells valueCellWithTitle:
        ABMirrorString(mirror[@"key"]) ?: base
        value:value symbol:@"server.rack"
        color:UIColor.systemGrayColor disclosure:NO];
    BOOL selected = ABMirror.manualMode &&
        [ABMirror.manualPrefix isEqualToString:base];
    BOOL isCurrent = [ABMirror.currentPrefix isEqualToString:base];
    if (selected || (!ABMirror.manualMode && isCurrent)) {
        UIImageView *check = [[UIImageView alloc] initWithImage:
            [ABTheme symbol:@"checkmark" pointSize:15
                     weight:UIImageSymbolWeightSemibold]];
        check.tintColor = ABTheme.accentColor;
        // 值 + 对勾并排：复用 accessoryView 时把原值标签一并带上
        if (value.length > 0) {
            UILabel *valueLabel = [UILabel new];
            valueLabel.text = value;
            valueLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            valueLabel.textColor = ABTheme.secondaryTextColor;
            UIStackView *stack = [[UIStackView alloc]
                initWithArrangedSubviews:@[valueLabel, check]];
            stack.axis = UILayoutConstraintAxisHorizontal;
            stack.spacing = 6;
            stack.alignment = UIStackViewAlignmentCenter;
            CGSize fitting = [stack systemLayoutSizeFittingSize:
                UILayoutFittingCompressedSize];
            stack.frame = CGRectMake(0, 0, fitting.width, MAX(fitting.height, 30));
            cell.accessoryView = stack;
        } else {
            cell.accessoryView = check;
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView
didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!ABMirror.enabled) return;
    if (indexPath.section == 1 && indexPath.row == 0) {
        __weak typeof(self) weakSelf = self;
        [ABMirror fetchMirrorListForce:YES
                            completion:^(NSArray<NSDictionary *> *mirrors,
                                         NSError *error) {
            weakSelf.mirrors = mirrors;
            weakSelf.loadError = error;
            [weakSelf.tableView reloadData];
            [weakSelf runProbe];
        }];
        return;
    }
    if (indexPath.section == 1 && indexPath.row >= 1 &&
        indexPath.row - 1 < (NSInteger)self.mirrors.count) {
        // 点选即手动指定该镜像
        NSDictionary *mirror = self.mirrors[indexPath.row - 1];
        ABMirror.manualPrefix = ABMirrorString(mirror[@"base"]);
        ABMirror.manualMode = YES;
        [ABTheme selectionHaptic];
        [self.tableView reloadData];
        return;
    }
    if (indexPath.section == 2) {
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"自定义镜像前缀"
                             message:@"填镜像站域名即可，如 gh-proxy.com。"
                                     @"保存后切换为手动指定。"
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
            field.placeholder = @"gh-proxy.com";
            field.accessibilityLabel = @"镜像域名";
            field.text = ABMirror.manualPrefix ?: @"";
            field.autocapitalizationType = UITextAutocapitalizationTypeNone;
            field.autocorrectionType = UITextAutocorrectionTypeNo;
            field.spellCheckingType = UITextSpellCheckingTypeNo;
            field.smartQuotesType = UITextSmartQuotesTypeNo;
            field.smartDashesType = UITextSmartDashesTypeNo;
            field.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
            field.clearButtonMode = UITextFieldViewModeWhileEditing;
            field.returnKeyType = UIReturnKeyDone;
            field.keyboardType = UIKeyboardTypeURL;
        }];
        __weak typeof(self) weakSelf = self;
        __weak UIAlertController *weakAlert = alert;
        [alert addAction:[UIAlertAction actionWithTitle:@"保存"
            style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                NSString *value = weakAlert.textFields.firstObject.text;
                if ([ABMirror normalizedPrefix:value].length == 0) {
                    [ABToast show:@"前缀无效，未保存" inView:weakSelf.view];
                    return;
                }
                ABMirror.manualPrefix = value;
                ABMirror.manualMode = YES;
                [weakSelf.tableView reloadData];
            }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消"
            style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    }
}

@end
