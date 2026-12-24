#import "ABDiscovery.h"
#import "ABTheme.h"
#import "ABComponents.h"
#import "ABStore.h"
#import "ABLocalSource.h"
#import <SafariServices/SafariServices.h>
#import <objc/runtime.h>

static NSString *const ABDiscoveryRecommendationsURL =
    @"https://raw.githubusercontent.com/iLuxb/Alxa/main/recommendations.json";
static NSString *const ABDiscoveryFeaturedSourcesURL =
    @"https://raw.githubusercontent.com/iLuxb/Alxa/main/featured-sources.json";
static NSTimeInterval const ABDiscoveryConfigFreshInterval = 24 * 3600;
static NSTimeInterval const ABDiscoveryVerifyCacheInterval = 7 * 24 * 3600;

static NSString *ABDiscoveryString(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}

@implementation ABDiscovery

#pragma mark - 内置 / 缓存

+ (NSArray<NSDictionary *> *)builtinFeaturedSources {
    return @[
        @{@"name": @"Alxa 官方源", @"desc": @"Alxa 官方应用源",
          @"url": ABOfficialSourceURL},
        @{@"name": @"AltStore 官方源", @"desc": @"AltStore / Delta 等官方应用",
          @"url": @"https://apps.altstore.io"},
        @{@"name": @"SideStore 官方源", @"desc": @"SideStore 官方应用",
          @"url": @"https://apps.sidestore.io"},
        @{@"name": @"Provenance", @"desc": @"多平台游戏模拟器",
          @"url": @"https://provenance-emu.com/apps.json"},
        @{@"name": @"OatmealDome", @"desc": @"DolphiniOS（GameCube / Wii 模拟器）",
          @"url": @"https://altstore.oatmealdome.me"},
        @{@"name": @"AltGallery", @"desc": @"GitHub 开源应用精选合集",
          @"url": @"https://raw.githubusercontent.com/bebound/AltGallery/refs/heads/master/all-apps.json"},
        @{@"name": @"UTM", @"desc": @"iOS 虚拟机（UTM / UTM SE）",
          @"url": @"https://alt.getutm.app"},
        @{@"name": @"SideStore 精选", @"desc": @"SideStore 团队精选应用",
          @"url": @"https://community-apps.sidestore.io/sidecommunity.json"},
        @{@"name": @"iSH", @"desc": @"iOS 上的 Linux Shell",
          @"url": @"https://ish.app/altstore.json"},
        @{@"name": @"Aidoku", @"desc": @"开源漫画阅读器",
          @"url": @"https://raw.githubusercontent.com/Aidoku/Aidoku/altstore/apps.json"},
    ];
}

+ (NSURL *)cacheFileURL {
    NSURL *support = [NSFileManager.defaultManager
        URLsForDirectory:NSApplicationSupportDirectory
               inDomains:NSUserDomainMask].firstObject;
    NSURL *dir = [support URLByAppendingPathComponent:@"AltBridge" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir
                           withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir URLByAppendingPathComponent:@"discovery-cache.json"];
}

/// 读缓存（同步小文件）；返回 {date, recommendations, featuredSources} 或 nil
+ (NSDictionary *)cachedConfig {
    NSData *data = [NSData dataWithContentsOfURL:[self cacheFileURL]];
    if (!data) return nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [json isKindOfClass:NSDictionary.class] ? json : nil;
}

/// 校验推荐源条目：name/url 必备、url 可归一化、去重
+ (NSArray<NSDictionary *> *)sanitizedSources:(id)value {
    if (![value isKindOfClass:NSArray.class]) return @[];
    NSMutableArray *result = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (id entry in (NSArray *)value) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSString *name = ABDiscoveryString(entry[@"name"]);
        NSString *url = ABDiscoveryString(entry[@"url"]);
        NSString *normalized = [ABStore normalizedFeedURL:url];
        if (name.length == 0 || normalized.length == 0 ||
            [seen containsObject:normalized]) continue;
        [seen addObject:normalized];
        [result addObject:@{@"name": name,
                            @"desc": ABDiscoveryString(entry[@"desc"]),
                            @"url": url}];
    }
    return result;
}

/// 校验热门条目：repo 须 owner/repo 形态，去重（小写）
+ (NSArray<NSDictionary *> *)sanitizedRecommendations:(id)value {
    if (![value isKindOfClass:NSArray.class]) return @[];
    NSMutableArray *result = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (id entry in (NSArray *)value) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSString *repo = [ABStore normalizedRepo:ABDiscoveryString(entry[@"repo"])];
        NSArray *parts = [repo componentsSeparatedByString:@"/"];
        if (parts.count != 2 || [parts[0] length] == 0 || [parts[1] length] == 0 ||
            [seen containsObject:repo]) continue;
        [seen addObject:repo];
        NSString *name = ABDiscoveryString(entry[@"name"]);
        [result addObject:@{@"repo": ABDiscoveryString(entry[@"repo"]),
                            @"name": name.length > 0 ? name : parts[1],
                            @"desc": ABDiscoveryString(entry[@"desc"]),
                            @"iconURL": ABDiscoveryString(entry[@"iconURL"])}];
    }
    return result;
}

+ (NSArray<NSDictionary *> *)featuredSources {
    NSArray *cached = [self sanitizedSources:[self cachedConfig][@"featuredSources"]];
    return cached.count > 0 ? cached : [self builtinFeaturedSources];
}

+ (NSArray<NSDictionary *> *)recommendations {
    return [self filteredBlocked:
        [self sanitizedRecommendations:[self cachedConfig][@"recommendations"]]];
}

#pragma mark - 屏蔽名单

+ (NSArray<NSString *> *)blockedRepos {
    NSArray *stored = [NSUserDefaults.standardUserDefaults
        arrayForKey:@"ab.discoveryBlocked"];
    NSMutableArray *result = [NSMutableArray array];
    for (id repo in stored ?: @[])
        if ([repo isKindOfClass:NSString.class] && [repo length] > 0)
            [result addObject:repo];
    return result;
}

+ (BOOL)isBlockedRepo:(NSString *)repo {
    NSString *key = [ABStore normalizedRepo:repo].lowercaseString;
    return key.length > 0 && [[self blockedRepos] containsObject:key];
}

+ (void)blockRepo:(NSString *)repo {
    NSString *key = [ABStore normalizedRepo:repo].lowercaseString;
    if (key.length == 0 || [self isBlockedRepo:repo]) return;
    NSMutableArray *blocked = [[self blockedRepos] mutableCopy];
    [blocked insertObject:key atIndex:0];
    [NSUserDefaults.standardUserDefaults setObject:blocked
        forKey:@"ab.discoveryBlocked"];
}

+ (void)unblockRepo:(NSString *)repo {
    NSString *key = [ABStore normalizedRepo:repo].lowercaseString;
    NSMutableArray *blocked = [[self blockedRepos] mutableCopy];
    [blocked removeObject:key];
    [NSUserDefaults.standardUserDefaults setObject:blocked
        forKey:@"ab.discoveryBlocked"];
}

/// 热门/搜索结果过滤屏蔽名单
+ (NSArray<NSDictionary *> *)filteredBlocked:(NSArray<NSDictionary *> *)items {
    NSSet *blocked = [NSSet setWithArray:[self blockedRepos]];
    if (blocked.count == 0) return items ?: @[];
    NSMutableArray *result = [NSMutableArray array];
    for (NSDictionary *item in items ?: @[]) {
        NSString *key = [ABStore normalizedRepo:item[@"repo"]].lowercaseString;
        if (key.length == 0 || ![blocked containsObject:key])
            [result addObject:item];
    }
    return result;
}

#pragma mark - 远程配置

+ (void)fetchRemoteConfigForce:(BOOL)force
                    completion:(void (^)(NSArray<NSDictionary *> *,
                                         NSArray<NSDictionary *> *,
                                         NSString *_Nullable))completion {
    NSDictionary *cached = [self cachedConfig];
    NSDate *date = [cached[@"date"] isKindOfClass:NSNumber.class]
        ? [NSDate dateWithTimeIntervalSince1970:[cached[@"date"] doubleValue]] : nil;
    if (!force && date &&
        [NSDate.date timeIntervalSinceDate:date] < ABDiscoveryConfigFreshInterval) {
        completion([self recommendations], [self featuredSources], nil);
        return;
    }
    dispatch_group_t group = dispatch_group_create();
    __block id recommendationsJSON = nil;
    __block id featuredJSON = nil;
    for (NSInteger i = 0; i < 2; i++) {
        dispatch_group_enter(group);
        NSString *urlString = i == 0 ? ABDiscoveryRecommendationsURL
                                     : ABDiscoveryFeaturedSourcesURL;
        NSURLRequest *request = [NSURLRequest
            requestWithURL:[NSURL URLWithString:urlString]
               cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
           timeoutInterval:10];
        [[NSURLSession.sharedSession dataTaskWithRequest:request
            completionHandler:^(NSData *data, NSURLResponse *response,
                                NSError *error) {
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
                ? [(NSHTTPURLResponse *)response statusCode] : 0;
            if (data && status >= 200 && status < 300) {
                id json = [NSJSONSerialization JSONObjectWithData:data
                                                          options:0 error:nil];
                if (i == 0) recommendationsJSON = json;
                else featuredJSON = json;
            }
            dispatch_group_leave(group);
        }] resume];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        NSArray *recs = [self sanitizedRecommendations:
            [recommendationsJSON isKindOfClass:NSDictionary.class]
                ? recommendationsJSON[@"apps"] : nil];
        NSArray *sources = [self sanitizedSources:
            [featuredJSON isKindOfClass:NSDictionary.class]
                ? featuredJSON[@"sources"] : nil];
        if (recs.count == 0 && sources.count == 0) {
            // 拉取失败：有缓存用缓存，没有回退内置；不报错打扰
            completion([self recommendations], [self featuredSources], nil);
            return;
        }
        // 一边成功一边失败时，失败边保留旧缓存，不被清空
        if (recs.count == 0) recs = [self recommendations];
        if (sources.count == 0) sources = [self featuredSources];
        NSDictionary *toCache = @{
            @"date": @([NSDate.date timeIntervalSince1970]),
            @"recommendations": recs,
            @"featuredSources": sources,
        };
        NSData *data = [NSJSONSerialization dataWithJSONObject:toCache
                                                       options:0 error:nil];
        [data writeToURL:[self cacheFileURL] atomically:YES];
        completion([self filteredBlocked:recs], sources, nil);
    });
}

#pragma mark - GitHub 请求

+ (NSMutableURLRequest *)githubRequestWithURL:(NSURL *)url {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:10];
    [request setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"Alxa-iOS" forHTTPHeaderField:@"User-Agent"];
    NSString *token = ABStore.shared.githubToken;
    if (token.length > 0)
        [request setValue:[@"Bearer " stringByAppendingString:token]
       forHTTPHeaderField:@"Authorization"];
    return request;
}

/// 限流/错误文案：带恢复时间与填 Token 建议
+ (NSString *)githubErrorMessageForStatus:(NSInteger)status
                                  headers:(NSDictionary *)headers
                                     body:(NSData *)body {
    NSString *message = @"";
    id json = body ? [NSJSONSerialization JSONObjectWithData:body
                                                     options:0 error:nil] : nil;
    if ([json isKindOfClass:NSDictionary.class])
        message = ABDiscoveryString(json[@"message"]);
    BOOL rateLimited = status == 429 ||
        ((status == 403 || status == 422) &&
         ([message.lowercaseString containsString:@"rate limit"] ||
          [headers[@"x-ratelimit-remaining"] isEqualToString:@"0"]));
    if (rateLimited) {
        NSString *reset = headers[@"x-ratelimit-reset"];
        NSString *when = @"稍后";
        if (reset.length > 0) {
            NSDate *date = [NSDate dateWithTimeIntervalSince1970:reset.doubleValue];
            NSDateFormatter *formatter = [NSDateFormatter new];
            formatter.dateFormat = @"HH:mm";
            when = [formatter stringFromDate:date];
        }
        return [NSString stringWithFormat:
            @"GitHub 搜索限流，约 %@ 恢复；在「我的」填 GitHub Token 可提高额度", when];
    }
    if (status == 401 || status == 403)
        return @"GitHub 拒绝请求（Token 可能无效），检查「我的」里的 Token";
    return [NSString stringWithFormat:@"GitHub 搜索失败（HTTP %ld）", (long)status];
}

#pragma mark - 全局搜索（验证带 IPA）

+ (NSMutableDictionary *)verifyCache {
    NSDictionary *stored = [NSUserDefaults.standardUserDefaults
        dictionaryForKey:@"ab.discoveryVerifyCache"];
    return stored ? [stored mutableCopy] : [NSMutableDictionary dictionary];
}

+ (void)saveVerifyCache:(NSDictionary *)cache {
    // 上限 300 条，超了清最旧的（按 date 排序保留最新）
    NSMutableDictionary *trimmed = [cache mutableCopy];
    if (trimmed.count > 300) {
        NSArray *keys = [trimmed.allKeys sortedArrayUsingComparator:
            ^NSComparisonResult(NSString *a, NSString *b) {
                return [trimmed[b][@"date"] compare:trimmed[a][@"date"]];
            }];
        for (NSString *key in [keys subarrayWithRange:
                 NSMakeRange(300, keys.count - 300)])
            [trimmed removeObjectForKey:key];
    }
    [NSUserDefaults.standardUserDefaults setObject:trimmed
                                            forKey:@"ab.discoveryVerifyCache"];
}

/// 验单个仓库最新 Release 是否带 IPA；回调 verified item 或 nil
+ (void)verifyRepo:(NSDictionary *)candidate
        completion:(void (^)(NSDictionary *_Nullable))completion {
    NSString *repo = candidate[@"repo"];
    NSString *key = repo.lowercaseString;
    NSDictionary *cached = [self verifyCache][key];
    if ([cached[@"date"] isKindOfClass:NSNumber.class] &&
        [NSDate.date timeIntervalSince1970] - [cached[@"date"] doubleValue] <
            ABDiscoveryVerifyCacheInterval) {
        if (![cached[@"hasIPA"] boolValue]) { completion(nil); return; }
        NSMutableDictionary *item = [candidate mutableCopy];
        item[@"version"] = ABCleanVersionString(ABDiscoveryString(cached[@"version"]));
        item[@"size"] = cached[@"size"] ?: @0;
        completion(item);
        return;
    }
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:
        @"https://api.github.com/repos/%@/releases?per_page=5", repo]];
    [[NSURLSession.sharedSession
        dataTaskWithRequest:[self githubRequestWithURL:url]
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
        NSDictionary *verified = nil;
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? [(NSHTTPURLResponse *)response statusCode] : 0;
        if (data && status == 200) {
            id json = [NSJSONSerialization JSONObjectWithData:data
                                                      options:0 error:nil];
            if ([json isKindOfClass:NSArray.class]) {
                for (id release in (NSArray *)json) {
                    if (![release isKindOfClass:NSDictionary.class] ||
                        [release[@"draft"] boolValue]) continue;
                    for (id asset in ([release[@"assets"]
                            isKindOfClass:NSArray.class] ? release[@"assets"] : @[])) {
                        NSString *name = ABDiscoveryString(asset[@"name"]);
                        if ([name.lowercaseString hasSuffix:@".ipa"]) {
                            NSMutableDictionary *item = [candidate mutableCopy];
                            NSString *tag = ABDiscoveryString(release[@"tag_name"]);
                            item[@"version"] = ABCleanVersionString(tag);
                            item[@"size"] = [asset[@"size"]
                                isKindOfClass:NSNumber.class] ? asset[@"size"] : @0;
                            verified = item;
                            break;
                        }
                    }
                    if (verified) break;
                }
            }
            // 只缓存确定结论（200）；限流/网络失败不缓存，下次重试
            NSMutableDictionary *cache = [self verifyCache];
            cache[key] = @{@"hasIPA": @(verified != nil),
                           @"version": verified[@"version"] ?: @"",
                           @"size": verified[@"size"] ?: @0,
                           @"date": @([NSDate.date timeIntervalSince1970])};
            [self saveVerifyCache:cache];
        }
        completion(verified);
    }] resume];
}

+ (void)searchGitHub:(NSString *)query
          completion:(void (^)(NSArray<NSDictionary *> *,
                               NSString *_Nullable))completion {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length == 0) { completion(@[], nil); return; }
    // 限定名称/描述/主题匹配；不加语言限定，免得漏掉非 Swift 项目
    NSString *q = [NSString stringWithFormat:@"%@ in:name,description,topics",
                   trimmed];
    NSURLComponents *components = [NSURLComponents
        componentsWithString:@"https://api.github.com/search/repositories"];
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"q" value:q],
        [NSURLQueryItem queryItemWithName:@"per_page" value:@"20"],
    ];
    [[NSURLSession.sharedSession
        dataTaskWithRequest:[self githubRequestWithURL:components.URL]
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? [(NSHTTPURLResponse *)response statusCode] : 0;
        NSDictionary *headers = [response isKindOfClass:NSHTTPURLResponse.class]
            ? [(NSHTTPURLResponse *)response allHeaderFields] : @{};
        if (error || status != 200) {
            NSString *message = error
                ? @"网络连接失败，检查网络后重试"
                : [self githubErrorMessageForStatus:status headers:headers body:data];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@[], message);
            });
            return;
        }
        id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSArray *items = [json isKindOfClass:NSDictionary.class] &&
                [json[@"items"] isKindOfClass:NSArray.class] ? json[@"items"] : @[];
        // 候选上限 15：每个都要一次 Release 请求验 IPA，控制额度消耗
        NSMutableArray *candidates = [NSMutableArray array];
        for (id entry in items) {
            if (candidates.count >= 15) break;
            if (![entry isKindOfClass:NSDictionary.class] ||
                [entry[@"archived"] boolValue]) continue;
            NSString *repo = ABDiscoveryString(entry[@"full_name"]);
            if (repo.length == 0 || [self isBlockedRepo:repo]) continue;
            NSDictionary *owner = [entry[@"owner"]
                isKindOfClass:NSDictionary.class] ? entry[@"owner"] : @{};
            [candidates addObject:@{
                @"repo": repo,
                @"name": ABDiscoveryString(entry[@"name"]),
                @"desc": ABDiscoveryString(entry[@"description"]),
                @"iconURL": ABDiscoveryString(owner[@"avatar_url"]),
                @"stars": [entry[@"stargazers_count"]
                    isKindOfClass:NSNumber.class]
                    ? entry[@"stargazers_count"] : @0,
                @"language": ABDiscoveryString(entry[@"language"]),
            }];
        }
        if (candidates.count == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(@[], nil); });
            return;
        }
        dispatch_group_t group = dispatch_group_create();
        NSMutableArray *verified = [NSMutableArray array];
        NSLock *lock = [NSLock new];
        for (NSDictionary *candidate in candidates) {
            dispatch_group_enter(group);
            [self verifyRepo:candidate completion:^(NSDictionary *item) {
                if (item) {
                    [lock lock];
                    [verified addObject:item];
                    [lock unlock];
                }
                dispatch_group_leave(group);
            }];
        }
        dispatch_group_notify(group, dispatch_get_main_queue(), ^{
            // 保持搜索相关性顺序（候选原序），上限 10
            NSMutableArray *ordered = [NSMutableArray array];
            for (NSDictionary *candidate in candidates) {
                for (NSDictionary *item in verified) {
                    if ([item[@"repo"] isEqualToString:candidate[@"repo"]]) {
                        [ordered addObject:item];
                        break;
                    }
                }
                if (ordered.count >= 10) break;
            }
            completion(ordered, nil);
        });
    }] resume];
}

#pragma mark - 一键加入 / 订阅

+ (BOOL)isRepoInMySource:(NSString *)repo {
    NSString *normalized = [ABStore normalizedRepo:repo];
    return normalized.length > 0 &&
        [ABStore.shared.localRepos containsObject:normalized];
}

+ (BOOL)addRepoToMySource:(NSString *)repo {
    NSString *normalized = [ABStore normalizedRepo:repo];
    if (normalized.length == 0 || [self isRepoInMySource:repo]) return NO;
    NSMutableArray *repos = [ABStore.shared.localRepos mutableCopy];
    [repos addObject:normalized];
    ABStore.shared.localRepos = repos;
    [ABLocalSource invalidateCache];
    return YES;
}

+ (BOOL)isSourceSubscribed:(NSString *)url {
    NSString *normalized = [ABStore normalizedFeedURL:url];
    return normalized.length > 0 &&
        [ABStore.shared.localFeeds containsObject:normalized];
}

+ (BOOL)subscribeSourceURL:(NSString *)url {
    NSString *normalized = [ABStore normalizedFeedURL:url];
    if (normalized.length == 0 || [self isSourceSubscribed:url]) return NO;
    NSMutableArray *feeds = [ABStore.shared.localFeeds mutableCopy];
    [feeds addObject:normalized];
    ABStore.shared.localFeeds = feeds;
    [ABLocalSource invalidateCache];
    return YES;
}

@end

#pragma mark - 发现页

@interface ABDiscoveryViewController ()
@property (nonatomic, strong) NSArray<NSDictionary *> *pool;
@property (nonatomic, strong) NSArray<NSDictionary *> *batch;
@property (nonatomic, strong) NSMutableSet<NSString *> *shownRepos;
@property (nonatomic, strong) NSArray<NSDictionary *> *sources;
@property (nonatomic, assign) BOOL loadingRemote;
@end

@implementation ABDiscoveryViewController

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [ABTheme applyReadableWidthToTableView:self.tableView];
}

- (instancetype)init {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _pool = @[];
        _batch = @[];
        _shownRepos = [NSMutableSet set];
        _sources = [ABDiscovery featuredSources];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"发现";
    self.navigationItem.largeTitleDisplayMode =
        UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorColor = UIColor.separatorColor;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72;
    [self ab_installHelpButtonWithTitle:@"发现说明" sectionsProvider:^NSArray<NSDictionary *> *{
        return @[@{@"title": @"发现",
                    @"message": @"热门精选来自 Alxa 远程推荐清单，点「换一批」看下一组；加入后仓库进「我的源」，跟随 GitHub Release 更新。在商店搜索框输入关键词，还能搜到 GitHub 上带 IPA 的项目。不想看的项目长按或左滑屏蔽，已屏蔽区可取消。"}];
    }];
    self.pool = [ABDiscovery recommendations];
    [self nextBatch];
    self.loadingRemote = YES;
    __weak typeof(self) weakSelf = self;
    [ABDiscovery fetchRemoteConfigForce:NO
        completion:^(NSArray<NSDictionary *> *recommendations,
                     NSArray<NSDictionary *> *featuredSources,
                     NSString *errorMessage) {
        weakSelf.loadingRemote = NO;
        weakSelf.sources = featuredSources;
        if (recommendations.count > 0 &&
            ![recommendations isEqualToArray:weakSelf.pool]) {
            weakSelf.pool = recommendations;
            [weakSelf.shownRepos removeAllObjects];
            [weakSelf nextBatch];
        }
        [weakSelf.tableView reloadData];
    }];
}

/// 换一批：从池里随机抽 6 个没展示过的；抽完一轮重新洗牌
- (void)nextBatch {
    NSMutableArray *remaining = [NSMutableArray array];
    for (NSDictionary *item in self.pool) {
        if (![self.shownRepos containsObject:
                [item[@"repo"] lowercaseString]])
            [remaining addObject:item];
    }
    if (remaining.count == 0 && self.pool.count > 0) {
        [self.shownRepos removeAllObjects];
        remaining = [self.pool mutableCopy];
    }
    // Fisher-Yates 洗牌
    for (NSInteger i = (NSInteger)remaining.count - 1; i > 0; i--) {
        [remaining exchangeObjectAtIndex:i
                       withObjectAtIndex:arc4random_uniform((uint32_t)i + 1)];
    }
    self.batch = [remaining subarrayWithRange:
        NSMakeRange(0, MIN((NSUInteger)6, remaining.count))];
    for (NSDictionary *item in self.batch)
        [self.shownRepos addObject:[item[@"repo"] lowercaseString]];
}

- (void)shuffleTapped {
    [ABTheme selectionHaptic];
    [self nextBatch];
    [self.tableView reloadData];
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    // 已屏蔽区有才显示（可取消屏蔽，屏蔽不是单行道）
    return [ABDiscovery blockedRepos].count > 0 ? 3 : 2;
}

- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    if (section == 0)
        return 1 + (self.batch.count > 0 ? (NSInteger)self.batch.count : 1);
    if (section == 2)
        return 1 + (NSInteger)[ABDiscovery blockedRepos].count;
    return 1 + (NSInteger)self.sources.count;
}

- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section { return 0.01; }
- (CGFloat)tableView:(UITableView *)tableView
    heightForFooterInSection:(NSInteger)section { return 0.01; }

/// 分区标题行：热门精选带「换一批」按钮，推荐源纯标题
- (UITableViewCell *)headerCellForSection:(NSInteger)section {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
    UILabel *title = [UILabel new];
    title.text = section == 0 ? @"热门精选"
        : section == 2 ? @"已屏蔽" : @"推荐源";
    title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle3]
        scaledFontForFont:[UIFont systemFontOfSize:20 weight:UIFontWeightBold]
         maximumPointSize:25];
    title.adjustsFontForContentSizeCategory = YES;
    title.numberOfLines = 0;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:title];
    NSMutableArray *constraints = [NSMutableArray arrayWithArray:@[
        [title.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [title.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor
                                        constant:section == 0 ? 8 : 16],
        [title.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-6],
    ]];
    if (section == 0 && self.pool.count > 6) {
        UIButton *shuffle = [UIButton buttonWithType:UIButtonTypeSystem];
        UIButtonConfiguration *config =
            [UIButtonConfiguration plainButtonConfiguration];
        config.title = @"换一批";
        config.image = [UIImage systemImageNamed:@"shuffle"]; // 换一批≠更新/刷新
        config.imagePadding = 4;
        config.baseForegroundColor = ABTheme.accentColor;
        config.titleTextAttributesTransformer =
            ^NSDictionary *(NSDictionary *attributes) {
                NSMutableDictionary *result = [attributes mutableCopy];
                result[NSFontAttributeName] =
                    [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
                return result;
            };
        shuffle.configuration = config;
        shuffle.translatesAutoresizingMaskIntoConstraints = NO;
        [shuffle.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        [shuffle.widthAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        [shuffle addTarget:self action:@selector(shuffleTapped)
          forControlEvents:UIControlEventTouchUpInside];
        [cell.contentView addSubview:shuffle];
        [constraints addObjectsFromArray:@[
            [shuffle.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-8],
            [shuffle.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
            [title.trailingAnchor constraintLessThanOrEqualToAnchor:shuffle.leadingAnchor constant:-8],
        ]];
    } else {
        [constraints addObject:
            [title.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
    return cell;
}

/// 通用发现行：图标 + 名称 + 描述 + meta，右侧胶囊按钮
- (UITableViewCell *)itemCellWithName:(NSString *)name
                                 desc:(NSString *)desc
                                 meta:(NSString *)meta
                              iconURL:(NSString *)iconURL
                            circular:(BOOL)circular
                          buttonTitle:(NSString *)buttonTitle
                              enabled:(BOOL)enabled
                               action:(void (^)(void))action {
    UITableViewCell *cell = [UITableViewCell new];
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 76, 0, 0);
    ABIconView *icon = [ABIconView new];
    icon.circular = circular;
    [icon setIconURL:iconURL.length > 0 ? [NSURL URLWithString:iconURL] : nil
                name:name tintHex:nil];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *titleLabel = [UILabel new];
    titleLabel.text = name;
    titleLabel.font = [[UIFontMetrics defaultMetrics]
        scaledFontForFont:[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.numberOfLines = 1;
    titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *subtitleLabel = [UILabel new];
    subtitleLabel.text = desc.length > 0 ? desc : meta;
    subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    subtitleLabel.textColor = ABTheme.secondaryTextColor;
    subtitleLabel.adjustsFontForContentSizeCategory = YES;
    subtitleLabel.numberOfLines = 2;
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *metaLabel = [UILabel new];
    metaLabel.text = desc.length > 0 ? meta : @"";
    metaLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    metaLabel.textColor = ABTheme.secondaryTextColor;
    metaLabel.adjustsFontForContentSizeCategory = YES;
    metaLabel.numberOfLines = 1;
    metaLabel.hidden = metaLabel.text.length == 0;
    metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *textStack = [[UIStackView alloc]
        initWithArrangedSubviews:@[titleLabel, subtitleLabel, metaLabel]];
    textStack.axis = UILayoutConstraintAxisVertical;
    textStack.spacing = 2;
    textStack.translatesAutoresizingMaskIntoConstraints = NO;
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *config =
        [UIButtonConfiguration filledButtonConfiguration];
    config.title = buttonTitle;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.baseBackgroundColor = enabled ? ABTheme.accentFilledBackgroundColor
                                         : UIColor.secondarySystemFillColor;
    config.baseForegroundColor = enabled ? UIColor.whiteColor
                                         : ABTheme.secondaryTextColor;
    config.contentInsets = NSDirectionalEdgeInsetsMake(5, 14, 5, 14);
    { UIBackgroundConfiguration *bg = config.background;
      bg.backgroundInsets = NSDirectionalEdgeInsetsMake(7, 0, 7, 0);
      config.background = bg; } // 热区44视觉约30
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
    button.configuration = config;
    button.enabled = enabled;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [button setContentHuggingPriority:UILayoutPriorityRequired
                              forAxis:UILayoutConstraintAxisHorizontal];
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired
                                           forAxis:UILayoutConstraintAxisHorizontal];
    // 用关联对象存回调，按钮点按时取
    objc_setAssociatedObject(button, @selector(itemCellWithName:desc:meta:iconURL:circular:buttonTitle:enabled:action:),
                             action, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [button addTarget:self action:@selector(itemButtonTapped:)
     forControlEvents:UIControlEventTouchUpInside];
    [cell.contentView addSubview:icon];
    [cell.contentView addSubview:textStack];
    [cell.contentView addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [icon.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:48],
        [icon.heightAnchor constraintEqualToConstant:48],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:cell.contentView.topAnchor constant:10],
        [icon.bottomAnchor constraintLessThanOrEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
        [textStack.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
        [textStack.trailingAnchor constraintEqualToAnchor:button.leadingAnchor constant:-12],
        [textStack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
        [textStack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
        [button.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [button.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
    ]];
    return cell;
}

- (void)itemButtonTapped:(UIButton *)button {
    void (^action)(void) = objc_getAssociatedObject(button,
        @selector(itemCellWithName:desc:meta:iconURL:circular:buttonTitle:enabled:action:));
    if (action) action();
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row == 0) return [self headerCellForSection:indexPath.section];
    __weak typeof(self) weakSelf = self;
    if (indexPath.section == 0) {
        if (self.batch.count == 0) {
            UITableViewCell *cell = [UITableViewCell new];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.backgroundColor = UIColor.clearColor;
            cell.contentView.backgroundColor = UIColor.clearColor;
            cell.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
            UIListContentConfiguration *content =
                [UIListContentConfiguration cellConfiguration];
            content.text = self.loadingRemote ? @"正在加载热门精选…"
                                              : @"热门精选暂时不可用，检查网络后重试";
            content.textProperties.font =
                [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
            content.textProperties.color = ABTheme.secondaryTextColor;
            content.directionalLayoutMargins =
                NSDirectionalEdgeInsetsMake(8, 16, 8, 16);
            cell.contentConfiguration = content;
            return cell;
        }
        NSDictionary *item = self.batch[indexPath.row - 1];
        BOOL joined = [ABDiscovery isRepoInMySource:item[@"repo"]];
        return [self itemCellWithName:item[@"name"]
                                 desc:item[@"desc"]
                                 meta:item[@"repo"]
                              iconURL:item[@"iconURL"]
                             circular:NO
                          buttonTitle:joined ? @"已加入" : @"加入"
                              enabled:!joined
                               action:^{
            if ([ABDiscovery addRepoToMySource:item[@"repo"]]) {
                [ABTheme successHaptic];
                [ABToast show:[NSString stringWithFormat:
                    @"已加入我的源：%@", item[@"name"]] inView:weakSelf.view];
                [weakSelf.tableView reloadData];
            }
        }];
    }
    if (indexPath.section == 2) {
        NSString *repo = [ABDiscovery blockedRepos][indexPath.row - 1];
        return [self itemCellWithName:repo
                                 desc:@"已屏蔽，不再出现在发现与搜索结果"
                                 meta:@""
                              iconURL:@""
                             circular:NO
                          buttonTitle:@"取消屏蔽"
                              enabled:YES
                               action:^{
            [ABDiscovery unblockRepo:repo];
            weakSelf.pool = [ABDiscovery recommendations];
            [weakSelf.shownRepos removeAllObjects];
            [weakSelf nextBatch];
            [weakSelf.tableView reloadData];
        }];
    }
    NSDictionary *source = self.sources[indexPath.row - 1];
    BOOL subscribed = [ABDiscovery isSourceSubscribed:source[@"url"]];
    NSString *iconURL = [source[@"url"] isEqualToString:ABOfficialSourceURL]
        ? ABAltBridgeIconURLString : @"";
    return [self itemCellWithName:source[@"name"]
                             desc:source[@"desc"]
                             meta:@""
                          iconURL:iconURL
                         circular:YES
                      buttonTitle:subscribed ? @"已订阅" : @"订阅"
                          enabled:!subscribed
                           action:^{
        if ([ABDiscovery subscribeSourceURL:source[@"url"]]) {
            [ABTheme successHaptic];
            [ABToast show:[NSString stringWithFormat:
                @"已订阅：%@", source[@"name"]] inView:weakSelf.view];
            [weakSelf.tableView reloadData];
        }
    }];
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == 0) return;
    // 点行看仓库（热门）/ 源地址不打开，订阅走按钮
    if (indexPath.section == 0 && self.batch.count > 0) {
        NSDictionary *item = self.batch[indexPath.row - 1];
        NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:
            @"https://github.com/%@", item[@"repo"]]];
        SFSafariViewController *safari =
            [[SFSafariViewController alloc] initWithURL:url];
        [self presentViewController:safari animated:YES completion:nil];
    }
}

/// 屏蔽一个热门项目：进屏蔽名单、从池与当前批移除（已屏蔽区可取消）
- (void)blockItemAtRow:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)self.batch.count) return;
    NSDictionary *item = self.batch[row];
    [ABDiscovery blockRepo:item[@"repo"]];
    [ABToast show:[NSString stringWithFormat:@"已屏蔽：%@",
        item[@"name"] ?: item[@"repo"]] inView:self.view];
    self.pool = [ABDiscovery recommendations];
    NSMutableArray *batch = [self.batch mutableCopy];
    [batch removeObjectAtIndex:row];
    self.batch = batch;
    if (self.batch.count == 0) [self nextBatch];
    [self.tableView reloadData];
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    if (indexPath.section != 0 || indexPath.row == 0 ||
        self.batch.count == 0) return nil;
    NSDictionary *item = self.batch[indexPath.row - 1];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
            UIAction *block = [UIAction
                actionWithTitle:@"屏蔽此项目"
                image:[UIImage systemImageNamed:@"hand.raised"]
                identifier:nil
                handler:^(__kindof UIAction *action) {
                    [weakSelf blockItemAtRow:indexPath.row - 1];
                }];
            block.attributes = UIMenuElementAttributesDestructive;
            return [UIMenu menuWithTitle:item[@"name"] ?: @""
                                children:@[block]];
        }];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != 0 || indexPath.row == 0 ||
        self.batch.count == 0) return nil;
    __weak typeof(self) weakSelf = self;
    UIContextualAction *block = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
        title:@"屏蔽"
        handler:^(UIContextualAction *action, UIView *sourceView,
                  void (^completion)(BOOL)) {
            [weakSelf blockItemAtRow:indexPath.row - 1];
            completion(YES);
        }];
    UISwipeActionsConfiguration *swipeConfig =
            [UISwipeActionsConfiguration configurationWithActions:@[block]];
        // 破坏性操作不全滑直接执行，避免误滑删除
        swipeConfig.performsFirstActionWithFullSwipe = NO;
        return swipeConfig;
}

@end
