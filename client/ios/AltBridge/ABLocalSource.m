#import "ABInbound.h"
#import "ABLocalSource.h"
#import "ABStore.h"
#import "ABUpdateMonitor.h"
#import <math.h>
#import <WebKit/WebKit.h>

/// 旧版 UserDefaults 缓存键，仅用于迁移到文件缓存与 invalidateCache 清理
static NSString *const kLegacyCacheKey = @"ab.localCache3";
static NSString *const kLegacyCacheTimeKey = @"ab.localCacheTime";
NSTimeInterval const ABLocalSourceFreshInterval = 15 * 60; // 15 分钟新鲜窗

/// 请求代次：每次真正发起网络拉取、以及 invalidateCache 时递增。
/// 完成时若代次已不是最新，仍回调调用方，但不写缓存，避免旧请求晚到覆盖新缓存。
/// 在途拉取登记表 sPendingOps（元素为 NSMutableDictionary，含 force/completions/
/// generation 等）与拉取过程中的共享可变状态统一用
/// @synchronized(ABLocalSource.class) 一把锁保护。
static NSUInteger sGeneration = 0;
static NSMutableArray<NSMutableDictionary *> *sPendingOps = nil;
/// 最近一次真正发起网络拉取的时间与名单指纹。部分失败时缓存时间被拨旧、
/// lastFullSuccessDate 也不推进，若只按新鲜窗判断，每次切 tab 回首页都会
/// 重新后台拉取并显示进度。自动刷新改为按「尝试时间」节流：名单未变且
/// 15 分钟内已尝试过（无论成败），非 force 请求直接用缓存，不再发网络；
/// 手动下拉/按钮（force）与名单变化（invalidateCache 清节流）不受影响。
static NSDate *sLastNetworkAttemptDate = nil;
/// 订阅源实时叠加缓存：repo 小写 -> @{date, version(NSDictionary/NSNull)}
/// 15 分钟内不重复查同一仓库，失败也负缓存，避免限流时反复打接口
static NSMutableDictionary *sOverlayCache = nil;
static NSString *sLastNetworkFingerprint = nil;

@implementation ABFeedGroup
- (NSString *)displayName {
    return [ABStore.shared displayNameForFeed:self.url originalName:self.name];
}
- (BOOL)isOfficialSource {
    NSString *url = [ABStore normalizedFeedURL:self.url] ?: self.url;
    NSString *official =
        [ABStore normalizedFeedURL:ABAltBridgeOfficialSourceURLString] ?:
        ABAltBridgeOfficialSourceURLString;
    return url.length > 0 && [url isEqualToString:official];
}
- (NSString *)displayIconURL {
    // 官方源头像即 Alxa 图标（不依赖源里 iconURL 是否过期）
    if (self.isOfficialSource) return ABAltBridgeIconURLString;
    NSString *icon = [self.iconURL stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (icon.length > 0) return icon;
    // 回退首个应用图标；Alxa 在源里时永远第一（占原本位置）
    ABSourceApp *firstWithIcon = nil;
    for (ABSourceApp *app in self.apps ?: @[]) {
        NSString *appIcon = [app.iconURL stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (appIcon.length == 0) continue;
        if (app.isAltBridgeApp) return appIcon;
        if (!firstWithIcon) firstWithIcon = app;
    }
    return firstWithIcon.iconURL;
}
- (NSArray<ABSourceApp *> *)resolvedFeaturedApps {
    NSMutableArray<ABSourceApp *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *bundleID in self.featuredBundleIdentifiers ?: @[]) {
        NSString *key = bundleID.lowercaseString;
        if (key.length == 0 || [seen containsObject:key]) continue;
        for (ABSourceApp *app in self.apps ?: @[]) {
            if ([app.bundleIdentifier.lowercaseString isEqualToString:key]) {
                [seen addObject:key];
                [result addObject:app];
                break;
            }
        }
    }
    return result;
}
- (instancetype)copyWithApps:(NSArray<ABSourceApp *> *)apps {
    ABFeedGroup *copy = [ABFeedGroup new];
    copy.name = self.name;
    copy.url = self.url;
    copy.iconURL = self.iconURL;
    copy.subtitle = self.subtitle;
    copy.sourceDescription = self.sourceDescription;
    copy.website = self.website;
    copy.headerURL = self.headerURL;
    copy.tintColor = self.tintColor;
    copy.featuredBundleIdentifiers = self.featuredBundleIdentifiers;
    copy.apps = apps ?: @[];
    copy.news = self.news ?: @[];
    return copy;
}
@end

@implementation ABLocalSource

#pragma mark - 工具

+ (NSString *)stringValue:(id)value {
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class])
        return [(NSNumber *)value stringValue];
    return @""; // NSNull/数组/字典等降级为空串
}

/// 布尔字段防御：NSNull/字典调 boolValue 会崩，只认 NSNumber/字符串
+ (BOOL)boolValue:(id)value {
    if ([value isKindOfClass:NSNumber.class]) return [(NSNumber *)value boolValue];
    if ([value isKindOfClass:NSString.class]) return [(NSString *)value boolValue];
    return NO;
}

+ (NSError *)errorWithCode:(NSInteger)code message:(NSString *)message {
    return [NSError errorWithDomain:@"ABLocalSource" code:code
        userInfo:@{NSLocalizedDescriptionKey: message}];
}

/// 仓库/订阅源先经 ABStore 归一化（无效返回 nil 直接丢弃），再去重保序。
/// 仓库名大小写不敏感，按小写去重；订阅源 URL 路径大小写敏感，按原样去重。
+ (NSArray<NSString *> *)normalizedRepos {
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id raw in ABStore.shared.localRepos ?: @[]) {
        if (![raw isKindOfClass:NSString.class]) continue;
        NSString *repo = [ABStore normalizedRepo:raw];
        if (repo.length == 0) continue;
        NSString *key = repo.lowercaseString;
        if ([seen containsObject:key]) continue;
        [seen addObject:key];
        [result addObject:repo];
    }
    return result;
}

+ (NSArray<NSString *> *)normalizedFeeds {
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSSet *disabled = [NSSet setWithArray:ABStore.shared.disabledFeeds];
    for (id raw in ABStore.shared.localFeeds ?: @[]) {
        if (![raw isKindOfClass:NSString.class]) continue;
        NSString *feed = [ABStore normalizedFeedURL:raw];
        // 停用的源商店不显示也不拉取（订阅保留，源管理里可重新启用）
        if (feed.length == 0 || [seen containsObject:feed] ||
            [disabled containsObject:feed]) continue;
        [seen addObject:feed];
        [result addObject:feed];
    }
    return result;
}

#pragma mark - 源健康记录

/// 失败名单 -> {repo:<小写仓库>: 原因, feed:<源地址>: 原因}。
/// 名单格式「仓库 owner/repo：原因」「订阅源 <url>：原因」，只切第一个全角冒号。
+ (NSDictionary<NSString *, NSString *> *)failureReasonsByHealthKey:
    (NSArray<NSString *> *)failures {
    NSMutableDictionary *reasons = [NSMutableDictionary dictionary];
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
            : [[rest substringFromIndex:colon.location + 1]
                  stringByTrimmingCharactersInSet:
                      NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (reason.length == 0) reason = @"拉取失败";
        NSString *key = nil;
        if (isRepo) {
            NSString *repo = [ABStore normalizedRepo:name];
            if (repo.length > 0)
                key = [@"repo:" stringByAppendingString:repo];
        } else {
            NSString *feed = [ABStore normalizedFeedURL:name] ?: name;
            if (feed.length > 0)
                key = [@"feed:" stringByAppendingString:feed];
        }
        if (key.length > 0) reasons[key] = reason;
    }
    return reasons;
}

/// 一轮网络拉取完成：每个仓库/订阅源的成败、时间、应用数落盘，
/// 源管理据此显示上次同步/失败原因/应用数，重启后仍在。
/// 失败时不覆盖上次成功时间与应用数（行上能看到「上次成功…· N 个应用」）。
+ (void)recordHealthForRepos:(NSArray<NSString *> *)repos
                   repoSlots:(NSArray *)repoSlots
                       feeds:(NSArray<NSString *> *)feeds
                   feedDicts:(NSArray<NSDictionary *> *)feedDicts
                    failures:(NSArray<NSString *> *)failures
                          at:(NSDate *)date {
    NSDictionary *reasons = [self failureReasonsByHealthKey:failures];
    NSNumber *stamp = @(date.timeIntervalSince1970);
    NSMutableDictionary *updates = [NSMutableDictionary dictionary];
    [repos enumerateObjectsUsingBlock:^(NSString *repo, NSUInteger idx,
                                        BOOL *stop) {
        NSString *key = [@"repo:" stringByAppendingString:
            [ABStore normalizedRepo:repo] ?: repo.lowercaseString];
        NSString *reason = reasons[key];
        if (reason.length > 0) {
            updates[key] = @{@"attemptAt": stamp, @"failure": reason};
        } else {
            // 仓库成功即生成一个应用（无 Release 时为空壳应用，仍算同步成功）
            BOOL hasApp = idx < repoSlots.count &&
                [repoSlots[idx] isKindOfClass:NSDictionary.class];
            updates[key] = @{@"attemptAt": stamp, @"successAt": stamp,
                             @"appCount": hasApp ? @1 : @0,
                             @"failure": NSNull.null};
        }
    }];
    [feeds enumerateObjectsUsingBlock:^(NSString *feed, NSUInteger idx,
                                        BOOL *stop) {
        NSString *normalized = [ABStore normalizedFeedURL:feed] ?: feed;
        NSString *key = [@"feed:" stringByAppendingString:normalized];
        NSString *reason = reasons[key];
        if (reason.length > 0) {
            updates[key] = @{@"attemptAt": stamp, @"failure": reason};
        } else {
            NSUInteger count = 0;
            if (idx < feedDicts.count &&
                [feedDicts[idx][@"apps"] isKindOfClass:NSArray.class])
                count = [feedDicts[idx][@"apps"] count];
            updates[key] = @{@"attemptAt": stamp, @"successAt": stamp,
                             @"appCount": @(count),
                             @"failure": NSNull.null};
        }
    }];
    [ABStore.shared updateSourceHealth:updates];
}

/// 缓存命中时补种健康记录（升级后首次打开、或健康记录被清时）：
/// 缓存时间即上次全部成功时间，只填缺失/更旧的成功记录，
/// 不覆盖更新的失败记录（坏源标记不能被旧缓存洗掉）。
+ (void)seedHealthFromCacheRepoApps:(NSArray<ABSourceApp *> *)repoApps
                         feedGroups:(NSArray<ABFeedGroup *> *)feedGroups
                           cacheDate:(NSDate *)cacheDate {
    if (!cacheDate) return;
    NSNumber *stamp = @(cacheDate.timeIntervalSince1970);
    NSDictionary *existing = ABStore.shared.sourceHealth;
    NSMutableDictionary *updates = [NSMutableDictionary dictionary];
    void (^seed)(NSString *, NSUInteger) = ^(NSString *key, NSUInteger count) {
        NSDictionary *old = existing[key];
        NSNumber *oldAttempt = [old[@"attemptAt"] isKindOfClass:NSNumber.class]
            ? old[@"attemptAt"] : nil;
        NSNumber *oldSuccess = [old[@"successAt"] isKindOfClass:NSNumber.class]
            ? old[@"successAt"] : nil;
        // 已有更新的尝试（尤其失败）或不旧于缓存的成功记录：不补种
        if (oldAttempt && oldAttempt.doubleValue > stamp.doubleValue) return;
        if (oldSuccess && oldSuccess.doubleValue >= stamp.doubleValue &&
            old[@"appCount"]) return;
        NSMutableDictionary *update = [@{@"attemptAt": stamp,
                                         @"successAt": stamp,
                                         @"appCount": @(count)} mutableCopy];
        // 旧失败早于缓存时间说明之后已成功过，顺带清除坏源标记
        if (old[@"failure"]) update[@"failure"] = NSNull.null;
        updates[key] = update;
    };
    NSMutableSet<NSString *> *seenRepos = [NSMutableSet set];
    for (ABSourceApp *app in repoApps ?: @[]) {
        if (app.isCurated) continue;
        NSString *repo = [ABStore normalizedRepo:app.repositoryIdentifier];
        if (repo.length == 0 || [seenRepos containsObject:repo]) continue;
        [seenRepos addObject:repo];
        seed([@"repo:" stringByAppendingString:repo], 1);
    }
    for (ABFeedGroup *group in feedGroups ?: @[]) {
        NSString *feed = [ABStore normalizedFeedURL:group.url];
        if (feed.length == 0) continue;
        seed([@"feed:" stringByAppendingString:feed], group.apps.count);
    }
    [ABStore.shared updateSourceHealth:updates];
}

#pragma mark - 文件缓存

/// 缓存读写与 JSON 解析统一走后台串行队列，避免与 invalidate/迁移互相踩踏；
/// 回调再切回主线程。
+ (dispatch_queue_t)cacheQueue {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("ab.localSource.cache", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

/// Application Support/Alxa/local-cache.json；缓存时间取文件修改时间，
/// 不再单独存 meta。目录不存在时返回路径但不创建（读不到即未命中）。
+ (NSURL *_Nullable)cacheFileURL {
    NSString *base = NSSearchPathForDirectoriesInDomains(
        NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    if (base.length == 0) return nil;
    NSString *dir = [base stringByAppendingPathComponent:@"AltBridge"];
    return [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"local-cache.json"]];
}

+ (BOOL)ensureCacheDirectoryForFileURL:(NSURL *)fileURL {
    return [NSFileManager.defaultManager
        createDirectoryAtURL:fileURL.URLByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
}

+ (BOOL)isUsableCacheDict:(id)dict {
    return [dict isKindOfClass:NSDictionary.class] &&
        ([dict[@"repoApps"] isKindOfClass:NSArray.class] ||
         [dict[@"feeds"] isKindOfClass:NSArray.class]);
}

/// 在后台队列读缓存：只要缓存可用就回调字典与缓存时间（文件修改时间 /
/// 旧缓存时间），不论是否过期——过期缓存由调用方先行展示再后台刷新
/// （stale-while-revalidate），新鲜与否按 ABLocalSourceFreshInterval 判断。
/// 文件缓存不存在时尝试迁移旧 UserDefaults 缓存：旧缓存可解析则用之，
/// 并写入文件（修改时间设为旧缓存时间以保留数据时间）后删除旧键；
/// 旧缓存损坏则只删旧键。generation 为发起读取时的代次，
/// 若期间已 invalidate 或有更新的网络拉取，迁移写入跳过，避免把旧缓存写回来。
+ (void)readCacheWithGeneration:(NSUInteger)generation
                     completion:(void (^)(NSDictionary *_Nullable dict,
                                          NSDate *_Nullable date))completion {
    dispatch_async([self cacheQueue], ^{
        NSURL *fileURL = [self cacheFileURL];
        NSFileManager *fm = NSFileManager.defaultManager;
        if (fileURL && [fm fileExistsAtPath:fileURL.path]) {
            NSDate *modified = [fm attributesOfItemAtPath:fileURL.path error:nil]
                [NSFileModificationDate];
            NSData *data = [NSData dataWithContentsOfURL:fileURL];
            id dict = data ? [NSJSONSerialization JSONObjectWithData:data
                options:0 error:nil] : nil;
            if (modified && [self isUsableCacheDict:dict]) {
                // 文件缓存已生效，旧键若残留一并清掉
                @synchronized (self) {
                    [NSUserDefaults.standardUserDefaults removeObjectForKey:kLegacyCacheKey];
                    [NSUserDefaults.standardUserDefaults removeObjectForKey:kLegacyCacheTimeKey];
                }
                completion(dict, modified);
                return;
            }
            // 损坏：视为未命中，文件留待下次成功拉取覆盖
            completion(nil, nil);
            return;
        }
        // 迁移旧 UserDefaults 缓存（过期也迁移：先显旧数据再后台刷新）
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSData *legacyData = [defaults dataForKey:kLegacyCacheKey];
        NSDate *legacyAt = [defaults objectForKey:kLegacyCacheTimeKey];
        if (!legacyData && !legacyAt) { completion(nil, nil); return; }
        id dict = nil;
        NSDate *date = nil;
        if (legacyData && [legacyAt isKindOfClass:NSDate.class]) {
            dict = [NSJSONSerialization JSONObjectWithData:legacyData options:0 error:nil];
            if ([self isUsableCacheDict:dict]) date = legacyAt;
            else dict = nil;
        }
        @synchronized (self) {
            if (generation == sGeneration) {
                if (dict && fileURL && [self ensureCacheDirectoryForFileURL:fileURL] &&
                    [legacyData writeToURL:fileURL atomically:YES]) {
                    // 修改时间回设为旧缓存时间，数据时间不因迁移而续期
                    [fm setAttributes:@{NSFileModificationDate: legacyAt}
                         ofItemAtPath:fileURL.path error:nil];
                }
                [defaults removeObjectForKey:kLegacyCacheKey];
                [defaults removeObjectForKey:kLegacyCacheTimeKey];
            }
        }
        completion(dict, date);
    });
}

/// 在后台队列写缓存：序列化后持锁校验代次并落盘，与 invalidateCache 的
/// 删文件同一把锁，避免旧请求在清除之后又把缓存写回来。写完（或跳过）后回调。
+ (void)writeCacheDict:(NSDictionary *)dict generation:(NSUInteger)generation
            completion:(void (^)(void))completion {
    dispatch_async([self cacheQueue], ^{
        NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:0 error:nil];
        NSURL *fileURL = [self cacheFileURL];
        if (data && fileURL) {
            @synchronized (self) {
                if (generation == sGeneration &&
                    [self ensureCacheDirectoryForFileURL:fileURL]) {
                    [data writeToURL:fileURL atomically:YES];
                }
            }
        }
        completion();
    });
}

/// 同上，另可把缓存时间拨旧（部分失败落盘时用：数据先存下供冷启动
/// 展示，但不算新鲜，下次进入仍后台重试失败项）。
+ (void)writeCacheDict:(NSDictionary *)dict generation:(NSUInteger)generation
             staleDate:(NSDate *_Nullable)staleDate
            completion:(void (^)(void))completion {
    dispatch_async([self cacheQueue], ^{
        NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:0 error:nil];
        NSURL *fileURL = [self cacheFileURL];
        if (data && fileURL) {
            @synchronized (self) {
                if (generation == sGeneration &&
                    [self ensureCacheDirectoryForFileURL:fileURL] &&
                    [data writeToURL:fileURL atomically:YES] && staleDate) {
                    [NSFileManager.defaultManager
                        setAttributes:@{NSFileModificationDate: staleDate}
                         ofItemAtPath:fileURL.path error:nil];
                }
            }
        }
        completion();
    });
}

+ (void)invalidateCache {
    // 只标记过期、不删缓存文件：递增代次并摘除在途登记（旧请求不写缓存、
    // 后续请求不加入旧在途），同时把缓存时间拨到新鲜窗之前，强制下次
    // 先显缓存再后台刷新。旧实现直接删文件，下拉刷新后若部分失败不写回、
    // 或刷新中途杀 App，下次冷启动就无缓存可显、整页「正在加载」。
    // 名单增删后的残留条目由 filteredCacheDict 按当前名单过滤，不会回显。
    @synchronized (self) {
        sGeneration++;
        [sPendingOps removeAllObjects];
        sLastNetworkAttemptDate = nil;
        sLastNetworkFingerprint = nil;
        NSDate *stale = [NSDate dateWithTimeIntervalSinceNow:
            -(ABLocalSourceFreshInterval + 60)];
        NSURL *fileURL = [self cacheFileURL];
        if (fileURL)
            [NSFileManager.defaultManager
                setAttributes:@{NSFileModificationDate: stale}
                 ofItemAtPath:fileURL.path error:nil];
        if ([NSUserDefaults.standardUserDefaults dataForKey:kLegacyCacheKey])
            [NSUserDefaults.standardUserDefaults setObject:stale
                                                    forKey:kLegacyCacheTimeKey];
    }
}

/// 缓存按当前名单过滤：已删除的仓库/订阅源条目不回显（invalidate 不再
/// 删文件后靠这一层兜底）；新添加的名单不在缓存里，刷新 final 后出现。
+ (NSDictionary *)filteredCacheDict:(NSDictionary *)dict
                              repos:(NSArray<NSString *> *)repos
                              feeds:(NSArray<NSString *> *)feeds {
    NSMutableSet<NSString *> *repoKeys = [NSMutableSet set];
    for (NSString *repo in repos) [repoKeys addObject:repo.lowercaseString];
    NSSet<NSString *> *feedSet = [NSSet setWithArray:feeds];
    NSMutableArray *repoApps = [NSMutableArray array];
    for (id app in [dict[@"repoApps"] isKindOfClass:NSArray.class]
             ? dict[@"repoApps"] : @[]) {
        if (![app isKindOfClass:NSDictionary.class]) continue;
        NSString *source = [self stringValue:app[@"sourceURL"]];
        NSRange range = [source rangeOfString:@"github.com/"];
        if (range.location != NSNotFound) {
            NSString *repo = [[source substringFromIndex:
                range.location + range.length]
                componentsSeparatedByString:@"?"].firstObject;
            repo = [repo stringByTrimmingCharactersInSet:
                [NSCharacterSet characterSetWithCharactersInString:@"/"]];
            NSArray *parts = [repo componentsSeparatedByString:@"/"];
            if (parts.count >= 2 &&
                ![repoKeys containsObject:
                    [NSString stringWithFormat:@"%@/%@",
                        parts[0], parts[1]].lowercaseString])
                continue; // 已删除的仓库
        }
        [repoApps addObject:app];
    }
    NSMutableArray *feedDicts = [NSMutableArray array];
    for (id feed in [dict[@"feeds"] isKindOfClass:NSArray.class]
             ? dict[@"feeds"] : @[]) {
        if (![feed isKindOfClass:NSDictionary.class]) continue;
        NSString *url = [self stringValue:feed[@"url"]];
        NSString *normalized = [ABStore normalizedFeedURL:url] ?: url;
        if (![feedSet containsObject:normalized]) continue; // 已取消订阅
        [feedDicts addObject:feed];
    }
    return @{@"repoApps": repoApps, @"feeds": feedDicts};
}

#pragma mark - 网络与错误区分

/// 响应头大小写不敏感取值
+ (NSString *_Nullable)headerValue:(NSString *)name
                         inHeaders:(NSDictionary *)headers {
    for (NSString *key in headers) {
        if ([key isKindOfClass:NSString.class] &&
            [key.lowercaseString isEqualToString:name]) {
            id value = headers[key];
            return [value isKindOfClass:NSString.class] ? value : [value description];
        }
    }
    return nil;
}

/// 错误信息里附带的服务端 message：取首行并截断，避免过长
+ (NSString *_Nullable)shortMessageFromBody:(NSData *_Nullable)data {
    if (!data) return nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSString *message = [json isKindOfClass:NSDictionary.class]
        ? [self stringValue:json[@"message"]] : @"";
    message = [message componentsSeparatedByCharactersInSet:
        NSCharacterSet.newlineCharacterSet].firstObject ?: @"";
    message = [message stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceCharacterSet];
    if (message.length == 0) return nil;
    if (message.length > 80) {
        message = [[message substringToIndex:80] stringByAppendingString:@"…"];
    }
    return message;
}

/// 按状态码/响应头/body 区分错误：限额（429、remaining=0、带 retry-after 的
/// 二级限额、message 明示 rate limit）提示恢复时间并建议填 Token；
/// 非限额 403 报真实原因；404 按 github 与否措辞。信息保持简短。
+ (NSError *)errorForStatusCode:(NSInteger)code headers:(NSDictionary *)headers
                           data:(NSData *_Nullable)data github:(BOOL)github
                       hasToken:(BOOL)hasToken {
    NSString *remaining = [self headerValue:@"x-ratelimit-remaining" inHeaders:headers];
    NSString *reset = [self headerValue:@"x-ratelimit-reset" inHeaders:headers];
    NSString *retryAfter = [self headerValue:@"retry-after" inHeaders:headers];
    NSString *message = [self shortMessageFromBody:data];
    BOOL rateLimited = code == 429 ||
        (code == 403 && ((remaining && remaining.integerValue == 0) ||
                         retryAfter.length > 0 ||
                         (github && [message.lowercaseString containsString:@"rate limit"])));
    if (rateLimited) {
        // 恢复时间优先 reset（epoch 秒），其次 retry-after（秒数）
        NSDate *recoverAt = nil;
        NSTimeInterval resetEpoch = reset.doubleValue;
        if (resetEpoch > NSDate.date.timeIntervalSince1970) {
            recoverAt = [NSDate dateWithTimeIntervalSince1970:resetEpoch];
        } else if (retryAfter.length > 0 &&
                   [NSCharacterSet.decimalDigitCharacterSet
                       characterIsMember:[retryAfter characterAtIndex:0]]) {
            recoverAt = [NSDate dateWithTimeIntervalSinceNow:retryAfter.doubleValue];
        }
        NSString *when = @"稍后再试";
        if (recoverAt) {
            NSDateFormatter *formatter = [NSDateFormatter new];
            formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            formatter.dateFormat = @"HH:mm"; // 本地时区，24 小时制
            when = [NSString stringWithFormat:@"约 %@ 恢复",
                [formatter stringFromDate:recoverAt]];
        }
        NSString *msg;
        if (github) {
            msg = [NSString stringWithFormat:@"GitHub 接口限额已用完，%@%@",
                when, hasToken ? @"" : @"，可在「我的」页填 Token 提升限额"];
        } else {
            msg = [NSString stringWithFormat:@"请求太频繁，%@", when];
        }
        return [self errorWithCode:code message:msg];
    }
    if (code == 404) {
        return [self errorWithCode:code message:github
            ? @"仓库不存在或为私有仓库" : @"地址不存在或已失效（404）"];
    }
    if (code == 403) {
        if (message) {
            return [self errorWithCode:code
                message:[NSString stringWithFormat:@"无权限：%@", message]];
        }
        return [self errorWithCode:code message:github
            ? @"无权限访问（可能为私有仓库或 Token 权限不足）" : @"无权限访问（403）"];
    }
    if (message) {
        return [self errorWithCode:code
            message:[NSString stringWithFormat:@"请求失败（%ld）：%@",
                (long)code, message]];
    }
    return [self errorWithCode:code
        message:[NSString stringWithFormat:@"请求失败（%ld）", (long)code]];
}

/// 专用会话：请求超时 10 秒、资源超时 20 秒、每主机并发上限 6，
/// 避免几十个仓库同时打爆连接互相拖慢
+ (NSURLSession *)networkSession {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *config =
            NSURLSessionConfiguration.defaultSessionConfiguration;
        config.timeoutIntervalForRequest = 10;
        config.timeoutIntervalForResource = 20;
        config.HTTPMaximumConnectionsPerHost = 6;
        session = [NSURLSession sessionWithConfiguration:config];
    });
    return session;
}

/// ETag 缓存（url -> {etag,data,at}）：内存 + 落盘
/// Application Support/Alxa/etag-cache.json（data 存 base64），
/// 冷启动也能发条件请求，未变化的仓库/源回 304 几乎不耗时。
/// 调用方持锁访问内存字典。
+ (NSURL *_Nullable)etagCacheFileURL {
    NSString *base = NSSearchPathForDirectoriesInDomains(
        NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    if (base.length == 0) return nil;
    NSString *dir = [base stringByAppendingPathComponent:@"AltBridge"];
    return [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"etag-cache.json"]];
}

+ (NSMutableDictionary *)etagCache {
    static NSMutableDictionary *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMutableDictionary dictionary];
        NSURL *fileURL = [self etagCacheFileURL];
        NSData *raw = fileURL ? [NSData dataWithContentsOfURL:fileURL] : nil;
        id dict = raw ? [NSJSONSerialization JSONObjectWithData:raw
            options:0 error:nil] : nil;
        if ([dict isKindOfClass:NSDictionary.class]) {
            for (NSString *key in (NSDictionary *)dict) {
                id entry = dict[key];
                if (![entry isKindOfClass:NSDictionary.class] ||
                    ![entry[@"etag"] isKindOfClass:NSString.class] ||
                    ![entry[@"data"] isKindOfClass:NSString.class]) continue;
                NSData *data = [[NSData alloc]
                    initWithBase64EncodedString:entry[@"data"] options:0];
                if (!data) continue;
                cache[key] = @{@"etag": entry[@"etag"], @"data": data,
                               @"at": [entry[@"at"] isKindOfClass:NSNumber.class]
                                   ? entry[@"at"] : @0};
            }
        }
    });
    return cache;
}

/// ETag 缓存落盘（防抖 2 秒合并一轮刷新的多次更新；总量封顶，
/// 超限按最近使用保留，单条过大的响应不入缓存见 getJSON）
+ (void)scheduleETagCacheSave {
    static BOOL scheduled = NO;
    @synchronized (self) {
        if (scheduled) return;
        scheduled = YES;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                   [self cacheQueue], ^{
        NSDictionary *snapshot = nil;
        @synchronized (self) {
            scheduled = NO;
            snapshot = [[self etagCache] copy];
        }
        // 按 at 倒序保留至多 200 条、原始数据总量至多 6MB
        NSArray *keys = [snapshot.allKeys sortedArrayUsingComparator:
            ^NSComparisonResult(NSString *a, NSString *b) {
                return [snapshot[b][@"at"] compare:snapshot[a][@"at"]];
            }];
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        NSUInteger total = 0;
        for (NSString *key in keys) {
            if (out.count >= 200) break;
            NSData *data = snapshot[key][@"data"];
            if (total + data.length > 6 * 1024 * 1024) continue;
            total += data.length;
            out[key] = @{@"etag": snapshot[key][@"etag"],
                         @"data": [data base64EncodedStringWithOptions:0],
                         @"at": snapshot[key][@"at"] ?: @0};
        }
        NSData *raw = [NSJSONSerialization dataWithJSONObject:out
                                                      options:0 error:nil];
        NSURL *fileURL = [self etagCacheFileURL];
        if (raw && fileURL && [self ensureCacheDirectoryForFileURL:fileURL])
            [raw writeToURL:fileURL atomically:YES];
    });
}

/// 从 api.github.com/repos/{owner}/{repo}/... 提取 owner/repo
+ (NSString *_Nullable)repoFromAPIURL:(NSURL *_Nullable)url {
    if (![url.host.lowercaseString isEqualToString:@"api.github.com"])
        return nil;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in [url.path componentsSeparatedByString:@"/"])
        if (part.length > 0) [parts addObject:part];
    if (parts.count < 3 || ![parts[0] isEqualToString:@"repos"]) return nil;
    return [NSString stringWithFormat:@"%@/%@", parts[1], parts[2]];
}

/// 通用仓库改名：NSURLSession 默认跟随 301，最终 URL 的 owner/repo
/// 与请求不一致即仓库已改名，回写本地名单/精选/监控/仓库信息缓存，
/// 之后请求直接用新名，不再靠重定向（也避免旧名先撞限额报错）。
+ (void)noteRedirectFromURL:(NSURL *)originalURL toURL:(NSURL *_Nullable)finalURL {
    NSString *oldRepo = [self repoFromAPIURL:originalURL];
    NSString *newRepo = [self repoFromAPIURL:finalURL];
    if (oldRepo.length == 0 || newRepo.length == 0 ||
        [oldRepo.lowercaseString isEqualToString:newRepo.lowercaseString])
        return;
    [ABStore.shared noteRepoRenamedFrom:oldRepo to:newRepo];
    [ABUpdateMonitor noteRepoRenamedFrom:oldRepo to:newRepo];
    @synchronized (self) {
        NSMutableDictionary *cache = [[NSUserDefaults.standardUserDefaults
            dictionaryForKey:@"ab.repoInfoCache"] mutableCopy];
        id entry = cache[oldRepo.lowercaseString];
        if (entry && !cache[newRepo.lowercaseString])
            cache[newRepo.lowercaseString] = entry;
        [cache removeObjectForKey:oldRepo.lowercaseString];
        if (cache) [NSUserDefaults.standardUserDefaults setObject:cache
                                                           forKey:@"ab.repoInfoCache"];
    }
}

+ (void)getJSON:(NSString *)urlString github:(BOOL)github
     completion:(void (^)(id _Nullable json, NSError *_Nullable error))completion {
    NSURL *url = [NSURL URLWithString:urlString ?: @""];
    if (!url) {
        completion(nil, [self errorWithCode:-5 message:@"地址无效"]);
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 10; // 单请求超时：慢源不拖住整轮刷新（默认 60 秒太久）
    [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [req setValue:@"Alxa-iOS" forHTTPHeaderField:@"User-Agent"];
    BOOL hasToken = github && ABStore.shared.githubToken.length > 0;
    if (hasToken) {
        [req setValue:[@"Bearer " stringByAppendingString:ABStore.shared.githubToken]
            forHTTPHeaderField:@"Authorization"];
    }
    // ETag 条件请求：缓存上次响应（落盘，冷启动有效），未变化时
    // 服务端回 304 省流量与解析；带 Token 与不带分开键，避免串数据
    NSString *etagKey = [NSString stringWithFormat:@"%@|%@",
        hasToken ? @"auth" : @"anon", urlString];
    NSDictionary *cachedEntry = nil;
    @synchronized (self) { cachedEntry = [self etagCache][etagKey]; }
    if (cachedEntry[@"etag"])
        [req setValue:cachedEntry[@"etag"] forHTTPHeaderField:@"If-None-Match"];
    [[self networkSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class]
                ? (NSHTTPURLResponse *)response : nil;
            NSInteger code = http.statusCode;
            if (github && response.URL)
                [self noteRedirectFromURL:url toURL:response.URL];
            if (code == 304 && cachedEntry[@"data"]) {
                id json = [NSJSONSerialization
                    JSONObjectWithData:cachedEntry[@"data"]
                    options:NSJSONReadingAllowFragments error:nil];
                completion(json, json ? nil
                    : [self errorWithCode:-1 message:@"返回数据无法解析"]);
                return;
            }
            if (error) {
                NSString *message = error.code == NSURLErrorTimedOut
                    ? @"请求超时" : (error.localizedDescription ?: @"请求失败");
                completion(nil, [self errorWithCode:code ?: error.code
                    message:message]);
                return;
            }
            if (code >= 200 && code < 300 && data) {
                NSString *etag = [self headerValue:@"etag"
                                        inHeaders:http.allHeaderFields ?: @{}];
                // 单条响应过大（如大源 JSON）不入缓存，避免落盘文件膨胀
                if (etag && data.length <= 1024 * 1024) {
                    @synchronized (self) {
                        [self etagCache][etagKey] =
                            @{@"etag": etag, @"data": data,
                              @"at": @(NSDate.date.timeIntervalSince1970)};
                    }
                    [self scheduleETagCacheSave];
                }
            }
            if (code != 0 && (code < 200 || code >= 300)) {
                completion(nil, [self errorForStatusCode:code
                    headers:http.allHeaderFields ?: @{} data:data
                    github:github hasToken:hasToken]);
                return;
            }
            id json = data ? [NSJSONSerialization JSONObjectWithData:data
                options:NSJSONReadingAllowFragments error:nil] : nil;
            completion(json, json ? nil
                : [self errorWithCode:-1 message:@"返回数据无法解析"]);
        }].resume;
}

#pragma mark - 仓库信息缓存

/// 仓库信息（名称/描述/默认分支/topics）极少变：缓存 7 天，
/// 刷新时只拉 Release 列表，每仓请求减半；缺失或过期才拉，
/// 拉到后回填。仓库被删/转私有由 Release 请求的失败照常报告。
+ (NSDictionary *_Nullable)cachedRepoInfo:(NSString *)repo {
    NSDictionary *cache = [NSUserDefaults.standardUserDefaults
        dictionaryForKey:@"ab.repoInfoCache"];
    NSDictionary *entry = cache[repo.lowercaseString];
    if (![entry isKindOfClass:NSDictionary.class] ||
        ![entry[@"at"] isKindOfClass:NSNumber.class] ||
        NSDate.date.timeIntervalSince1970 - [entry[@"at"] doubleValue] >= 7 * 86400)
        return nil;
    return entry;
}

+ (void)saveRepoInfo:(NSDictionary *)info forRepo:(NSString *)repo {
    if (![info isKindOfClass:NSDictionary.class] || repo.length == 0) return;
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"name", @"description", @"default_branch"]) {
        if ([info[key] isKindOfClass:NSString.class]) entry[key] = info[key];
    }
    NSMutableArray *topics = [NSMutableArray array];
    for (id topic in [info[@"topics"] isKindOfClass:NSArray.class]
             ? info[@"topics"] : @[]) {
        if ([topic isKindOfClass:NSString.class]) [topics addObject:topic];
    }
    entry[@"topics"] = topics;
    entry[@"at"] = @(NSDate.date.timeIntervalSince1970);
    @synchronized (self) {
        NSMutableDictionary *cache = [[NSUserDefaults.standardUserDefaults
            dictionaryForKey:@"ab.repoInfoCache"] mutableCopy]
            ?: [NSMutableDictionary dictionary];
        cache[repo.lowercaseString] = entry;
        [NSUserDefaults.standardUserDefaults setObject:cache
                                                forKey:@"ab.repoInfoCache"];
    }
}

#pragma mark - Forge（Codeberg/Gitea/Forgejo 自建）

/// 名单条目解析：GitHub 为 owner/repo；forge 为完整 https://host/owner/repo。
/// 返回 {owner, repo, apiBase, webBase, isGitHub}，解析不出 nil。
+ (NSDictionary *_Nullable)repoParts:(NSString *)entry {
    NSString *value = [entry stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([value containsString:@"://"]) {
        NSURL *url = [NSURL URLWithString:value];
        NSMutableArray *parts = [NSMutableArray array];
        for (NSString *part in [url.path componentsSeparatedByString:@"/"])
            if (part.length > 0) [parts addObject:part];
        if (!url.host || parts.count < 2) return nil;
        NSString *repo = parts[1];
        if ([repo.lowercaseString hasSuffix:@".git"])
            repo = [repo substringToIndex:repo.length - 4];
        NSString *base = [NSString stringWithFormat:@"%@://%@%@",
            url.scheme.lowercaseString, url.host.lowercaseString,
            url.port ? [NSString stringWithFormat:@":%@", url.port] : @""];
        BOOL isGitHub = [url.host.lowercaseString isEqualToString:@"github.com"] ||
                        [url.host.lowercaseString isEqualToString:@"www.github.com"];
        return @{@"owner": parts[0], @"repo": repo, @"isGitHub": @(isGitHub),
                 @"apiBase": isGitHub
                     ? [NSString stringWithFormat:@"https://api.github.com/repos/%@/%@", parts[0], repo]
                     : [NSString stringWithFormat:@"%@/api/v1/repos/%@/%@", base, parts[0], repo],
                 @"webBase": [NSString stringWithFormat:@"%@/%@/%@", base, parts[0], repo]};
    }
    NSArray *parts = [value componentsSeparatedByString:@"/"];
    if (parts.count != 2 || [parts[0] length] == 0 || [parts[1] length] == 0)
        return nil;
    return @{@"owner": parts[0], @"repo": parts[1], @"isGitHub": @YES,
             @"apiBase": [NSString stringWithFormat:
                 @"https://api.github.com/repos/%@", value],
             @"webBase": [NSString stringWithFormat:@"https://github.com/%@", value]};
}

#pragma mark - 验活

+ (void)validateRepo:(NSString *)repo
          completion:(void (^)(NSError *_Nullable))completion {
    if (!completion) return;
    NSString *normalized = [repo isKindOfClass:NSString.class]
        ? [ABStore normalizedRepo:repo] : nil;
    if (normalized.length == 0) {
        NSError *error = [self errorWithCode:-5
            message:@"仓库地址无效，请填写 owner/repo"];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(error); });
        return;
    }
    NSDictionary *parts = [self repoParts:normalized];
    if (!parts) {
        NSError *error = [self errorWithCode:-5
            message:@"仓库地址无效，请填写 owner/repo 或 forge 仓库地址"];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(error); });
        return;
    }
    [self getJSON:parts[@"apiBase"] github:[parts[@"isGitHub"] boolValue]
       completion:^(id json, NSError *error) {
        NSError *result = error;
        if (!result && ![json isKindOfClass:NSDictionary.class]) {
            result = [self errorWithCode:-1 message:@"返回数据无法解析"];
        }
        // 验活顺带回填仓库信息缓存，添加后首次刷新少一个请求
        if (!result) [self saveRepoInfo:json forRepo:normalized];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(result); });
    }];
}

+ (void)validateFeed:(NSString *)feed
          completion:(void (^)(NSString *_Nullable, NSInteger, NSError *_Nullable))completion {
    if (!completion) return;
    NSString *normalized = [feed isKindOfClass:NSString.class]
        ? [ABStore normalizedFeedURL:feed] : nil;
    if (normalized.length == 0) {
        NSError *error = [self errorWithCode:-5 message:@"订阅源地址无效"];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, 0, error); });
        return;
    }
    [self getJSON:normalized github:NO completion:^(id json, NSError *error) {
        NSString *name = nil;
        NSInteger appCount = 0;
        NSError *result = error;
        if (!result) {
            id apps = [json isKindOfClass:NSDictionary.class] ? json[@"apps"] : nil;
            if (![json isKindOfClass:NSDictionary.class] ||
                ![apps isKindOfClass:NSArray.class]) {
                result = [self errorWithCode:-4
                    message:@"不是有效的 AltStore 源（缺少 apps 列表）"];
            } else {
                name = [self feedNameForJSON:json feedURL:normalized];
                for (id app in apps) {
                    if ([app isKindOfClass:NSDictionary.class]) appCount++;
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(name, appCount, result);
        });
    }];
}

#pragma mark - 图标

/// 从图标文件名（小写 basename）解析像素尺寸，解析不到返回 0。
/// 支持 1024/512/256/180/167/152/120 等常见尺寸数字（含 1024x1024 写法），
/// 以及 @2x/@3x 按 pt 基数推算（如 83.5@2x=167、60@3x=180；
/// 无基数时按常见 60pt 推算）。
+ (NSInteger)iconPixelSizeForName:(NSString *)lowerName {
    for (NSNumber *scaleNum in @[@3, @2]) {
        NSInteger scale = scaleNum.integerValue;
        NSRange marker = [lowerName rangeOfString:
            [NSString stringWithFormat:@"@%ldx", (long)scale]];
        if (marker.location == NSNotFound) continue;
        NSString *prefix = [lowerName substringToIndex:marker.location];
        NSUInteger i = prefix.length;
        while (i > 0) {
            unichar c = [prefix characterAtIndex:i - 1];
            if ((c >= '0' && c <= '9') || c == '.') i--;
            else break;
        }
        double base = [prefix substringFromIndex:i].doubleValue;
        // 基数过小（如 icon2@3x 的 2）视为无基数，按 60pt 推算
        return (NSInteger)llround((base >= 20 ? base : 60) * scale);
    }
    static NSSet<NSNumber *> *knownSizes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        knownSizes = [NSSet setWithArray:
            @[@1024, @512, @256, @180, @167, @152, @120, @87, @80, @76, @60, @58, @40, @29, @20]];
    });
    NSInteger best = 0, current = -1;
    for (NSUInteger i = 0; i <= lowerName.length; i++) {
        unichar c = i < lowerName.length ? [lowerName characterAtIndex:i] : 0;
        if (c >= '0' && c <= '9') {
            current = (current < 0 ? 0 : current) * 10 + (c - '0');
        } else {
            if (current > 0 && [knownSizes containsObject:@(current)]) {
                best = MAX(best, current);
            }
            current = -1;
        }
    }
    return best;
}

/// 图标评分（与 docker 版 icon.mjs pickTreeIcon 对齐并补强，踩坑见
/// alxa-docker/docs/development-notes.md 图标策略）：
/// - 硬排除：.icon/Assets 图层、imageset、badge/screenshot、Pods/依赖/
///   appex·app·framework·bundle、Widget/Extension/Action 扩展、mac 端目录、
///   Design/icons（别的 App 的图标集）。软扣分曾让 AltServer 图标被选中，
///   排除项必须硬过滤（坑 4）。
/// - .icon（Icon Composer）存在时，仓库给的成品预览 PNG（docs/icon.png）
///   才是真图标，优先于 appiconset（helix 的 appiconset 只有灰色版）。
/// - 精确 AppIcon.appiconset > 其它 appiconset > 散装 icon-1024；
///   grey/gray 强扣分，备选图标集（AppIcon-A/-DarkOnly/FlatDark…）扣分，
///   dark/tinted 扣分、light 加分，复制文件「xxx 1.png」扣分。
/// 返回 -9999 表示硬排除。
+ (NSInteger)iconScoreForPath:(NSString *)lowerPath
                     fileSize:(NSInteger)fileSize
              hasIconComposer:(BOOL)hasIconComposer
                     repoName:(NSString *)repoName {
    NSString *name = lowerPath.lastPathComponent;
    NSArray<NSString *> *parts = [lowerPath componentsSeparatedByString:@"/"];
    // 硬排除
    if ([lowerPath containsString:@".icon/"]) return -9999; // 图层素材非成品
    if ([lowerPath containsString:@".imageset/"]) return -9999;
    if ([name containsString:@"badge"] || [name containsString:@"screenshot"])
        return -9999;
    static NSSet<NSString *> *badDirs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        badDirs = [NSSet setWithArray:@[@"pods", @"dependencies", @"base64",
            @"altserver", @"altbackup", @"altdaemon", @"altjit", @"alttests",
            @"fileicons", @"preview content"]];
    });
    for (NSString *part in parts) {
        if ([badDirs containsObject:part]) return -9999;
        if ([part hasSuffix:@".appex"] || [part hasSuffix:@".app"] ||
            [part hasSuffix:@".framework"] || [part hasSuffix:@".bundle"])
            return -9999;
        // 扩展 target（Widget/Extension/SaveAction…）的图标不是主 App 的
        if ([part hasSuffix:@"widget"] || [part hasSuffix:@"extension"] ||
            [part hasSuffix:@"saveaction"] || [part hasSuffix:@"actionextension"])
            return -9999;
    }
    if ([lowerPath containsString:@"design/icons/"]) return -9999;

    BOOL inAppIconSet = [lowerPath containsString:@".appiconset/"];
    NSString *setName = nil;
    for (NSString *part in parts) {
        if ([part hasSuffix:@".appiconset"]) setName = part;
    }
    BOOL isPreview = parts.count <= 3 &&
        ([name isEqualToString:@"icon.png"] || [name isEqualToString:@"icon.jpg"] ||
         [name hasPrefix:@"previewicon"] || [name hasPrefix:@"app-icon"] ||
         [name hasPrefix:@"app_icon"]);
    if (!inAppIconSet && !isPreview && ![name containsString:@"icon"]) return -9999;

    NSInteger score = 0;
    if (hasIconComposer && isPreview) score += 600; // 成品预览优先于灰/备选集
    else if ([setName isEqualToString:@"appicon.appiconset"]) score += 400;
    else if (inAppIconSet) score += 250;
    else if (isPreview) score += 180;
    else score += 120; // 散装 icon 文件
    if ([name containsString:@"appicon"] || [name containsString:@"icon-1024"] ||
        [name containsString:@"icon1024"])
        score += 40;
    // 备选/变体图标集：AppIcon-A、AppIcon-DarkOnly、AppIconFlatDark…
    if (setName && ![setName isEqualToString:@"appicon.appiconset"]) {
        if ([setName containsString:@"grey"] || [setName containsString:@"gray"])
            score -= 500;
        else if ([setName hasPrefix:@"appicon-"] ||
                 [setName hasPrefix:@"appiconflat"] ||
                 [setName containsString:@"alternate"] ||
                 [setName containsString:@"darkonly"] ||
                 [setName containsString:@"lightonly"])
            score -= 250;
    }
    if ([lowerPath containsString:@"grey"] || [lowerPath containsString:@"gray"])
        score -= 500;
    // mac 端 target（RelayMac/、macos/）图标不是 iOS App 的
    for (NSString *part in parts) {
        if ([part hasSuffix:@"mac"] || [part isEqualToString:@"macos"] ||
            [part containsString:@"macos"])
            score -= 250;
    }
    if ([name containsString:@"dark"] || [name containsString:@"tinted"] ||
        [name containsString:@"night"])
        score -= 200;
    if ([name containsString:@"light"] || [name containsString:@"primary"])
        score += 60;
    // 「xxx 1.png」macOS 复制文件多半是备份
    if ([name rangeOfString:@" [0-9]+\\.(png|jpe?g)$"
                    options:NSRegularExpressionSearch].location != NSNotFound)
        score -= 300;
    // 目录名与仓库同名者优先（主 target）
    NSString *repoLower = repoName.lowercaseString;
    if (repoLower.length > 0 && [parts containsObject:repoLower]) score += 80;
    score -= (NSInteger)(parts.count - 1) * 6; // 越浅越可能是主 target
    NSInteger size = [self iconPixelSizeForName:name];
    if (size >= 1024) score += 60;
    else if (size >= 512) score += 50;
    else if (size >= 256) score += 42;
    else if (size >= 180) score += 36;
    else if (size >= 120) score += 28;
    else if (size > 0) score += 14;
    else score += inAppIconSet ? 30 : 15;
    // 文件体积：100~300KB 够清晰又不拖慢，过小多半是占位/图层
    double kb = fileSize / 1024.0;
    if (kb > 0 && kb < 4) score -= 40;
    else if (kb >= 20 && kb <= 400) score += 10;
    return score;
}

+ (NSString *)rawURLForRepo:(NSString *)repo branch:(NSString *)branch
                       path:(NSString *)path {
    NSMutableArray<NSString *> *encoded = [NSMutableArray array];
    for (NSString *part in [path componentsSeparatedByString:@"/"]) {
        [encoded addObject:[part stringByAddingPercentEncodingWithAllowedCharacters:
            NSCharacterSet.URLPathAllowedCharacterSet] ?: part];
    }
    return [NSString stringWithFormat:@"https://raw.githubusercontent.com/%@/%@/%@",
        repo,
        [branch stringByAddingPercentEncodingWithAllowedCharacters:
            NSCharacterSet.URLPathAllowedCharacterSet],
        [encoded componentsJoinedByString:@"/"]];
}

/// Contents.json 声明优先于文件名猜测：选 idiom universal/iphone、
/// 无 appearance 或 light、size×scale 最大（1024 优先）的 filename。
+ (NSString *_Nullable)declaredIconFilenameInContents:(NSDictionary *)contents {
    NSArray *images = [contents[@"images"] isKindOfClass:NSArray.class]
        ? contents[@"images"] : nil;
    NSString *best = nil;
    double bestScore = -1;
    for (id item in images ?: @[]) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *filename = [self stringValue:item[@"filename"]];
        if (filename.length == 0) continue;
        NSString *idiom = [self stringValue:item[@"idiom"]].lowercaseString;
        if (idiom.length > 0 && ![idiom isEqualToString:@"universal"] &&
            ![idiom isEqualToString:@"iphone"] && ![idiom isEqualToString:@"ios-marketing"])
            continue;
        double score = 0;
        // appearances: [{appearance: luminosity, value: dark/tinted}]
        for (id ap in [item[@"appearances"] isKindOfClass:NSArray.class]
                 ? item[@"appearances"] : @[]) {
            NSString *value = [self stringValue:ap[@"value"]].lowercaseString;
            if ([value isEqualToString:@"dark"] || [value isEqualToString:@"tinted"])
                score -= 1000;
            else if ([value isEqualToString:@"light"]) score += 50;
        }
        NSString *sizeText = [self stringValue:item[@"size"]];
        double points = sizeText.doubleValue; // "1024x1024" / "60x60"
        NSString *scaleText = [self stringValue:item[@"scale"]];
        double scale = scaleText.doubleValue;
        if (scale <= 0) scale = 1;
        score += points * scale;
        if ([idiom isEqualToString:@"ios-marketing"]) score += 2000;
        if (score > bestScore) { bestScore = score; best = filename; }
    }
    return bestScore > -500 ? best : nil;
}

#pragma mark - .icon 合成

/// Icon Composer 颜色 "srgb:r,g,b,a" / "display-p3:…" / "extended-gray:v,a"
/// 转 CSS rgba()（display-p3 用 sRGB 近似，图标上看不出差别）。
+ (NSString *)cssColorFromIconColor:(NSString *)value {
    NSArray<NSString *> *halves = [value componentsSeparatedByString:@":"];
    if (halves.count < 2) return @"#000";
    NSMutableArray<NSNumber *> *nums = [NSMutableArray array];
    for (NSString *piece in [halves[1] componentsSeparatedByString:@","])
        [nums addObject:@(piece.doubleValue)];
    double r, g, b, a = 1;
    if ([halves[0] isEqualToString:@"extended-gray"] && nums.count >= 1) {
        r = g = b = nums[0].doubleValue;
        if (nums.count > 1) a = nums[1].doubleValue;
    } else if (nums.count >= 3) {
        r = nums[0].doubleValue; g = nums[1].doubleValue; b = nums[2].doubleValue;
        if (nums.count > 3) a = nums[3].doubleValue;
    } else return @"#000";
    return [NSString stringWithFormat:@"rgba(%d,%d,%d,%.3f)",
        (int)llround(MAX(0, MIN(1, r)) * 255),
        (int)llround(MAX(0, MIN(1, g)) * 255),
        (int)llround(MAX(0, MIN(1, b)) * 255), a];
}

/// 仓库只有 .icon 分层（HotCards 只有 SVG 图层、无成品 PNG）时，
/// 把背景渐变 + 图层拼成一张 SVG，WKWebView 渲染快照成 PNG 存本地，
/// 返回 file:// URL（图片加载器支持本地文件；发布时不写进源，见
/// ABLocalPublish 对 file:// 图标的兜底）。
+ (void)composeIconForRepo:(NSString *)repo branch:(NSString *)branch
                  iconDir:(NSString *)iconDir
               completion:(void (^)(NSString *_Nullable))completion {
    NSString *jsonURL = [self rawURLForRepo:repo branch:branch
                                       path:[iconDir stringByAppendingPathComponent:@"icon.json"]];
    [self getJSON:jsonURL github:NO completion:^(id json, NSError *error) {
        NSDictionary *iconJson = [json isKindOfClass:NSDictionary.class] ? json : nil;
        if (!iconJson) { completion(nil); return; }
        // 收集图层（groups 顺序即叠放顺序，后画在上）
        NSMutableArray<NSDictionary *> *layers = [NSMutableArray array];
        for (id group in [iconJson[@"groups"] isKindOfClass:NSArray.class]
                 ? iconJson[@"groups"] : @[]) {
            for (id layer in [group[@"layers"] isKindOfClass:NSArray.class]
                     ? group[@"layers"] : @[]) {
                if ([layer isKindOfClass:NSDictionary.class] &&
                    [self stringValue:layer[@"image-name"]].length > 0)
                    [layers addObject:layer];
            }
        }
        if (layers.count == 0) { completion(nil); return; }
        // Icon Composer groups 第一组在最上层，绘制时逆序（后画在上）
        layers = [[[layers reverseObjectEnumerator] allObjects] mutableCopy];
        // 并发取图层素材（SVG/PNG），转 data URI 内嵌
        NSMutableDictionary<NSString *, NSString *> *dataURIByName =
            [NSMutableDictionary dictionary];
        dispatch_group_t group = dispatch_group_create();
        for (NSDictionary *layer in layers) {
            NSString *name = [self stringValue:layer[@"image-name"]];
            if (dataURIByName[name]) continue;
            dataURIByName[name] = @""; // 占位防重复请求
            NSString *url = [self rawURLForRepo:repo branch:branch
                path:[NSString stringWithFormat:@"%@/Assets/%@", iconDir, name]];
            dispatch_group_enter(group);
            NSMutableURLRequest *req = [NSMutableURLRequest
                requestWithURL:[NSURL URLWithString:url]];
            req.timeoutInterval = 10;
            [req setValue:@"Alxa-iOS" forHTTPHeaderField:@"User-Agent"];
            if (ABStore.shared.githubToken.length > 0)
                [req setValue:[@"Bearer " stringByAppendingString:ABStore.shared.githubToken]
                    forHTTPHeaderField:@"Authorization"];
            [[self networkSession] dataTaskWithRequest:req
                completionHandler:^(NSData *data, NSURLResponse *response, NSError *err) {
                    NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class]
                        ? (NSHTTPURLResponse *)response : nil;
                    if (!err && http.statusCode >= 200 && http.statusCode < 300 &&
                        data.length > 0) {
                        NSString *mime = [name.lowercaseString hasSuffix:@".svg"]
                            ? @"image/svg+xml" : @"image/png";
                        NSString *uri = [NSString stringWithFormat:@"data:%@;base64,%@",
                            mime, [data base64EncodedStringWithOptions:0]];
                        @synchronized (dataURIByName) { dataURIByName[name] = uri; }
                    }
                    dispatch_group_leave(group);
                }].resume;
        }
        dispatch_group_notify(group, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            // 背景：linear-gradient / solid
            NSDictionary *fill = [iconJson[@"fill"] isKindOfClass:NSDictionary.class]
                ? iconJson[@"fill"] : @{};
            NSString *bg = @"";
            NSArray *gradient = [fill[@"linear-gradient"] isKindOfClass:NSArray.class]
                ? fill[@"linear-gradient"] : nil;
            if (gradient.count >= 2) {
                NSDictionary *orientation =
                    [fill[@"orientation"] isKindOfClass:NSDictionary.class]
                        ? fill[@"orientation"] : @{};
                double sx = [orientation[@"start"][@"x"] isKindOfClass:NSNumber.class]
                    ? [orientation[@"start"][@"x"] doubleValue] : 0.5;
                double sy = [orientation[@"start"][@"y"] isKindOfClass:NSNumber.class]
                    ? [orientation[@"start"][@"y"] doubleValue] : 0;
                double ex = [orientation[@"stop"][@"x"] isKindOfClass:NSNumber.class]
                    ? [orientation[@"stop"][@"x"] doubleValue] : 0.5;
                double ey = [orientation[@"stop"][@"y"] isKindOfClass:NSNumber.class]
                    ? [orientation[@"stop"][@"y"] doubleValue] : 1;
                NSMutableString *stops = [NSMutableString string];
                for (NSUInteger i = 0; i < gradient.count; i++) {
                    double offset = gradient.count > 1
                        ? (double)i / (gradient.count - 1) : 0;
                    [stops appendFormat:@"<stop offset=\"%.3f\" stop-color=\"%@\"/>",
                        offset, [self cssColorFromIconColor:
                            [self stringValue:gradient[i]]]];
                }
                bg = [NSString stringWithFormat:
                    @"<defs><linearGradient id=\"bg\" x1=\"%.3f\" y1=\"%.3f\" "
                     "x2=\"%.3f\" y2=\"%.3f\">%@</linearGradient></defs>"
                     "<rect width=\"1024\" height=\"1024\" fill=\"url(#bg)\"/>",
                    sx, sy, ex, ey, stops];
            } else if ([self stringValue:fill[@"solid"]].length > 0) {
                bg = [NSString stringWithFormat:
                    @"<rect width=\"1024\" height=\"1024\" fill=\"%@\"/>",
                    [self cssColorFromIconColor:[self stringValue:fill[@"solid"]]]];
            }
            NSMutableString *layerSVG = [NSMutableString string];
            BOOL anyLayer = NO;
            for (NSDictionary *layer in layers) {
                NSString *name = [self stringValue:layer[@"image-name"]];
                NSString *uri = dataURIByName[name];
                if (uri.length == 0) continue;
                anyLayer = YES;
                NSDictionary *pos = [layer[@"position"] isKindOfClass:NSDictionary.class]
                    ? layer[@"position"] : @{};
                double scale = [pos[@"scale"] isKindOfClass:NSNumber.class]
                    ? [pos[@"scale"] doubleValue] : 1;
                NSArray *tr = [pos[@"translation-in-points"] isKindOfClass:NSArray.class]
                    ? pos[@"translation-in-points"] : @[];
                double tx = tr.count > 0 ? [tr[0] doubleValue] : 0;
                double ty = tr.count > 1 ? [tr[1] doubleValue] : 0;
                double opacity = [layer[@"opacity"] isKindOfClass:NSNumber.class]
                    ? [layer[@"opacity"] doubleValue] : 1;
                [layerSVG appendFormat:
                    @"<g opacity=\"%.3f\" transform=\"translate(%.1f %.1f) "
                     "scale(%.4f) translate(-512 -512)\">"
                     "<image x=\"0\" y=\"0\" width=\"1024\" height=\"1024\" "
                     "href=\"%@\"/></g>",
                    opacity, 512 + tx, 512 + ty, scale, uri];
            }
            if (!anyLayer) { completion(nil); return; }
            NSString *svg = [NSString stringWithFormat:
                @"<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1024\" "
                 "height=\"1024\" viewBox=\"0 0 1024 1024\">%@%@</svg>",
                bg, layerSVG];
            NSString *html = [NSString stringWithFormat:
                @"<html><head><meta name=\"viewport\" content=\"width=512\">"
                 "<style>html,body{margin:0;padding:0}svg{display:block;"
                 "width:512px;height:512px}</style></head><body>%@</body></html>",
                svg];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self renderComposedIconHTML:html repo:repo completion:completion];
            });
        });
    }];
}

/// WKWebView 离屏渲染合成 SVG 并快照成 PNG，存 Application Support。
+ (void)renderComposedIconHTML:(NSString *)html repo:(NSString *)repo
                    completion:(void (^)(NSString *_Nullable))completion {
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    WKWebView *webView = [[WKWebView alloc]
        initWithFrame:CGRectMake(0, 0, 512, 512) configuration:config];
    webView.opaque = NO;
    webView.backgroundColor = UIColor.clearColor;
    // 持有到快照完成（静态集合防提前释放）
    static NSMutableSet *rendering;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ rendering = [NSMutableSet set]; });
    @synchronized (rendering) { [rendering addObject:webView]; }
    void (^finish)(NSString *) = ^(NSString *result) {
        @synchronized (rendering) { [rendering removeObject:webView]; }
        completion(result);
    };
    [webView loadHTMLString:html baseURL:nil];
    // data URI 图层无需网络，等一小段时间让 SVG 完成布局再快照
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        WKSnapshotConfiguration *snap = [WKSnapshotConfiguration new];
        snap.rect = CGRectMake(0, 0, 512, 512);
        [webView takeSnapshotWithConfiguration:snap
            completionHandler:^(UIImage *image, NSError *error) {
                NSData *png = image ? UIImagePNGRepresentation(image) : nil;
                if (png.length == 0) { finish(nil); return; }
                NSString *support = NSSearchPathForDirectoriesInDomains(
                    NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
                NSString *dir = [support stringByAppendingPathComponent:@"ComposedIcons"];
                [NSFileManager.defaultManager createDirectoryAtPath:dir
                    withIntermediateDirectories:YES attributes:nil error:nil];
                NSString *safe = [[repo.lowercaseString
                    componentsSeparatedByCharactersInSet:
                        [NSCharacterSet.alphanumericCharacterSet invertedSet]]
                    componentsJoinedByString:@"-"];
                NSString *path = [dir stringByAppendingPathComponent:
                    [safe stringByAppendingPathExtension:@"png"]];
                if (![png writeToFile:path atomically:YES]) { finish(nil); return; }
                finish([NSURL fileURLWithPath:path].absoluteString);
            }];
    });
}

/// 仓库文件树里找应用图标，找不到返回 nil（调用方回退 owner 头像）。
/// 顺序：成品预览/appiconset（Contents.json 声明优先）→ 散装 →
/// 只有 .icon 分层时本地合成。tree 截断时仍用已返回部分。
+ (void)iconForRepo:(NSString *)repo branch:(NSString *)branch
         completion:(void (^)(NSString *_Nullable iconURL))completion {
    // 图标路径极少变：缓存 7 天跳过整仓文件树大请求（刷新最慢的一环）；
    // 找不到图标也缓存（空串），避免每轮重复扫树。
    // 缓存键升 v2：旧评分选错的图标（灰版/图层/扩展）立即失效重选。
    NSString *cacheKey = [NSString stringWithFormat:@"%@#%@", repo, branch];
    NSDictionary *iconCache = [NSUserDefaults.standardUserDefaults
        dictionaryForKey:@"ab.iconCache2"];
    NSDictionary *entry = iconCache[cacheKey];
    if ([entry isKindOfClass:NSDictionary.class] &&
        [entry[@"at"] isKindOfClass:NSNumber.class] &&
        NSDate.date.timeIntervalSince1970 - [entry[@"at"] doubleValue] < 7 * 86400) {
        NSString *cached = entry[@"url"];
        // 合成的本地文件可能已被系统清理，失效则重走解析
        if (cached.length == 0 ||
            ![cached hasPrefix:@"file://"] ||
            [NSFileManager.defaultManager fileExistsAtPath:
                [NSURL URLWithString:cached].path]) {
            completion(cached.length > 0 ? cached : nil);
            return;
        }
    }
    void (^storeAndFinish)(NSString *, BOOL) = ^(NSString *result, BOOL cacheable) {
        if (cacheable) {
            @synchronized (self) {
                NSMutableDictionary *cache = [[NSUserDefaults.standardUserDefaults
                    dictionaryForKey:@"ab.iconCache2"] mutableCopy]
                    ?: [NSMutableDictionary dictionary];
                cache[cacheKey] = @{@"url": result ?: @"",
                                    @"at": @(NSDate.date.timeIntervalSince1970)};
                [NSUserDefaults.standardUserDefaults setObject:cache
                                                        forKey:@"ab.iconCache2"];
            }
        }
        completion(result);
    };
    NSString *url = [NSString stringWithFormat:
        @"https://api.github.com/repos/%@/git/trees/%@?recursive=1", repo,
        [branch stringByAddingPercentEncodingWithAllowedCharacters:
            NSCharacterSet.URLPathAllowedCharacterSet]];
    [self getJSON:url github:YES completion:^(id json, NSError *error) {
        NSArray *tree = [json isKindOfClass:NSDictionary.class] &&
            [json[@"tree"] isKindOfClass:NSArray.class] ? json[@"tree"] : @[];
        if (error || tree.count == 0) { // 请求失败不缓存，下轮重试
            storeAndFinish(nil, NO);
            return;
        }
        NSString *repoName = [repo componentsSeparatedByString:@"/"].lastObject;
        BOOL hasIconComposer = NO;
        NSString *iconDir = nil;
        NSMutableSet<NSString *> *treePaths = [NSMutableSet set];
        for (id item in tree) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            NSString *path = [self stringValue:item[@"path"]];
            [treePaths addObject:path];
            if ([path.lowercaseString hasSuffix:@".icon/icon.json"]) {
                hasIconComposer = YES;
                iconDir = [path substringToIndex:path.length - @"/icon.json".length];
            }
        }
        NSString *best = nil;
        NSInteger bestScore = -9999;
        for (id item in tree) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            if (![[self stringValue:item[@"type"]] isEqualToString:@"blob"]) continue;
            NSString *path = [self stringValue:item[@"path"]];
            NSString *lower = path.lowercaseString;
            if (![lower hasSuffix:@".png"] && ![lower hasSuffix:@".jpg"] &&
                ![lower hasSuffix:@".jpeg"]) continue;
            NSInteger score = [self iconScoreForPath:lower
                fileSize:[item[@"size"] isKindOfClass:NSNumber.class]
                    ? [item[@"size"] integerValue] : 0
                hasIconComposer:hasIconComposer repoName:repoName];
            if (score > bestScore) { bestScore = score; best = path; }
        }
        // 有像样候选（非灰/备选硬扣后仍为正）直接用；
        // 最佳候选在 appiconset 内时，先读 Contents.json 声明再定文件。
        if (best && bestScore > 0) {
            NSRange setRange = [best.lowercaseString rangeOfString:@".appiconset/"];
            if (setRange.location == NSNotFound) {
                storeAndFinish([self rawURLForRepo:repo branch:branch path:best], YES);
                return;
            }
            NSString *setDir = [best substringToIndex:
                setRange.location + @".appiconset".length];
            NSString *contentsURL = [self rawURLForRepo:repo branch:branch
                path:[setDir stringByAppendingPathComponent:@"Contents.json"]];
            [self getJSON:contentsURL github:NO completion:^(id contents, NSError *err) {
                NSString *declared = [contents isKindOfClass:NSDictionary.class]
                    ? [self declaredIconFilenameInContents:contents] : nil;
                NSString *declaredPath = declared.length > 0
                    ? [setDir stringByAppendingPathComponent:declared] : nil;
                NSString *chosen = declaredPath &&
                    [treePaths containsObject:declaredPath] ? declaredPath : best;
                storeAndFinish([self rawURLForRepo:repo branch:branch path:chosen], YES);
            }];
            return;
        }
        // 没有成品图：只有 .icon 分层时本地合成（HotCards）
        if (hasIconComposer && iconDir.length > 0) {
            [self composeIconForRepo:repo branch:branch iconDir:iconDir
                completion:^(NSString *composed) {
                    // 合成失败不缓存空结果，下轮重试（网络抖动不该钉死头像 7 天）
                    storeAndFinish(composed, composed.length > 0);
                }];
            return;
        }
        storeAndFinish(nil, YES);
    }];
}

#pragma mark - 仓库应用

/// 名称归一化（小写、只留字母数字）后做包含匹配，
/// 使 Alxa / alt-bridge / Alt Bridge 这类写法互通
+ (NSString *)normalizedName:(NSString *)name {
    NSMutableString *result = [NSMutableString string];
    NSString *lower = name.lowercaseString ?: @"";
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        if ([NSCharacterSet.alphanumericCharacterSet characterIsMember:c]) {
            [result appendFormat:@"%C", c];
        }
    }
    return result;
}

/// 多个 .ipa 资产的选择规则：名称（去扩展名、归一化后）包含仓库名或
/// 应用名的优先；同优先级（都包含或都不包含）取体积最大者。
+ (NSDictionary *_Nullable)bestIPAAssetIn:(NSArray *)assets
                                  repoName:(NSString *)repoName
                                   appName:(NSString *)appName {
    return [self bestIPAAssetIn:assets repoName:repoName appName:appName
                    patternKey:nil];
}
+ (NSDictionary *_Nullable)bestIPAAssetIn:(NSArray *)assets
                                  repoName:(NSString *)repoName
                                   appName:(NSString *)appName
                               patternKey:(NSString *_Nullable)patternKey {
    if (![assets isKindOfClass:NSArray.class]) return nil;
    NSString *repoKey = [self normalizedName:repoName];
    NSString *appKey = [self normalizedName:appName];
    NSDictionary *best = nil;
    BOOL bestMatches = NO;
    long long bestSize = -1;
    for (id asset in assets) {
        if (![asset isKindOfClass:NSDictionary.class]) continue;
        NSString *name = [self stringValue:asset[@"name"]];
        if (![name.lowercaseString hasSuffix:@".ipa"]) continue;
        NSString *lowerName = name.lowercaseString;
        // 自动选择排除非真机变体（锁定 pattern 命中时不排除，用户说了算）
        NSString *pattern = patternKey.length > 0
            ? [ABStore assetPatternForKey:patternKey] : nil;
        BOOL patternHit = pattern.length > 0 &&
            [ABStore assetPattern:pattern matchesName:name];
        if (!patternHit) {
            BOOL excluded = NO;
            for (NSString *bad in @[@"simulator", @"visionos", @"tvos",
                                    @"watchos", @"macos", @"-mac.", @"_mac."])
                if ([lowerName containsString:bad]) { excluded = YES; break; }
            if (excluded) continue;
        }
        NSString *baseKey = [self normalizedName:name.stringByDeletingPathExtension];
        BOOL matches = patternHit ||
            (repoKey.length > 0 && [baseKey containsString:repoKey]) ||
            (appKey.length > 0 && [baseKey containsString:appKey]);
        // 锁定命中时只在命中集合里选（最短名优先，普通包通常最短）
        if (pattern.length > 0 && !patternHit && bestMatches) continue;
        long long size = ([asset[@"size"] isKindOfClass:NSNumber.class] ||
                          [asset[@"size"] isKindOfClass:NSString.class])
            ? [asset[@"size"] longLongValue] : 0;
        if (!best || (matches && !bestMatches) ||
            (matches == bestMatches && size > bestSize)) {
            best = asset; bestMatches = matches; bestSize = size;
        }
    }
    return best;
}

+ (void)appForRepo:(NSString *)repo
        completion:(void (^)(NSDictionary *_Nullable app, NSError *_Nullable error))completion {
    NSDictionary *repoParts = [self repoParts:repo] ?: @{};
    BOOL isGitHub = [repoParts[@"isGitHub"] boolValue];
    NSString *ownerRepo = [NSString stringWithFormat:@"%@/%@",
        repoParts[@"owner"] ?: @"", repoParts[@"repo"] ?: repo.lastPathComponent ?: @""];
    NSString *base = repoParts[@"apiBase"] ?:
        [@"https://api.github.com/repos/" stringByAppendingString:repo];
    // 仓库信息走 7 天缓存（见 cachedRepoInfo），命中时每仓只剩
    // Release 一个请求；未命中与 Release 并行拉，都回来再拼装
    NSDictionary *cachedInfo = [self cachedRepoInfo:repo];
    __block id infoResult = cachedInfo, releasesResult = nil;
    __block NSError *infoError = nil, *releasesError = nil;
    __block NSInteger pending = cachedInfo ? 1 : 2;
    void (^assemble)(void) = ^{
        id info = infoResult; NSError *error = infoError;
        id releases = releasesResult; NSError *err2 = releasesError;
        if (![info isKindOfClass:NSDictionary.class]) {
            completion(nil, error ?: [self errorWithCode:-1 message:@"返回数据无法解析"]);
            return;
        }
        if (![releases isKindOfClass:NSArray.class]) {
            completion(nil, err2 ?: [self errorWithCode:-1 message:@"返回数据无法解析"]);
            return;
        }
        {
            NSString *appName = [self stringValue:info[@"name"]];
            if (appName.length == 0) appName = ownerRepo.lastPathComponent ?: repo;
            NSMutableArray *versions = [NSMutableArray array];
            NSInteger formalCount = 0, prereleaseCount = 0;
            for (id rel in releases) {
                if (![rel isKindOfClass:NSDictionary.class]) continue;
                // 默认过滤 draft 与 prerelease，只收正式版
                if ([self boolValue:rel[@"draft"]]) continue;
                if ([self boolValue:rel[@"prerelease"]]) { prereleaseCount++; continue; }
                formalCount++;
                if (versions.count >= 10) continue;
                id assets = rel[@"assets"];
                NSDictionary *asset = [self
                    bestIPAAssetIn:[assets isKindOfClass:NSArray.class] ? assets : @[]
                    repoName:ownerRepo.lastPathComponent ?: @"" appName:appName
                    patternKey:ownerRepo];
                if (!asset) continue;
                NSString *tag = [self stringValue:rel[@"tag_name"]];
                NSString *ver = ABCleanVersionString(tag);
                NSMutableDictionary *v = [@{
                    @"version": ver.length ? ver : [self stringValue:asset[@"name"]],
                    @"date": [self stringValue:rel[@"published_at"]],
                    @"downloadURL": [self stringValue:asset[@"browser_download_url"]],
                    @"size": @(([asset[@"size"] isKindOfClass:NSNumber.class] ||
                                 [asset[@"size"] isKindOfClass:NSString.class])
                                ? MAX([asset[@"size"] longLongValue], 0) : 0),
                    @"localizedDescription": [self stringValue:rel[@"body"]],
                } mutableCopy];
                NSString *digest = [self stringValue:asset[@"digest"]];
                if ([digest hasPrefix:@"sha256:"]) v[@"sha256"] = [digest substringFromIndex:7];
                else if (digest.length == 64) v[@"sha256"] = digest.lowercaseString;
                // 全部 IPA 变体（资产锁定选择用）
                NSMutableArray *variants = [NSMutableArray array];
                for (id item in [assets isKindOfClass:NSArray.class] ? assets : @[]) {
                    if (![item isKindOfClass:NSDictionary.class]) continue;
                    NSString *an = [self stringValue:item[@"name"]];
                    if (![an.lowercaseString hasSuffix:@".ipa"]) continue;
                    NSMutableDictionary *vd = [@{
                        @"name": an,
                        @"downloadURL": [self stringValue:item[@"browser_download_url"]],
                        @"size": @(([item[@"size"] isKindOfClass:NSNumber.class] ||
                                     [item[@"size"] isKindOfClass:NSString.class])
                                    ? MAX([item[@"size"] longLongValue], 0) : 0),
                    } mutableCopy];
                    NSString *ad = [self stringValue:item[@"digest"]];
                    if ([ad hasPrefix:@"sha256:"]) vd[@"sha256"] = [ad substringFromIndex:7];
                    else if (ad.length == 64) vd[@"sha256"] = ad.lowercaseString;
                    [variants addObject:vd];
                }
                if (variants.count > 1) v[@"_assets"] = variants;
                [versions addObject:v];
            }
            // 无可用版本不再当失败：仍返回应用（versions 为空）并说明原因，
            // 仅有 draft 时按「还没有 Release」（未发布）处理
            NSString *emptyReason = nil;
            if (versions.count == 0) {
                if (formalCount > 0) emptyReason = @"Release 里没有 IPA";
                else if (prereleaseCount > 0) emptyReason = @"只有预发布版，已按默认过滤";
                else emptyReason = @"还没有 Release";
            }
            NSString *branch = [self stringValue:info[@"default_branch"]];
            if (branch.length == 0) branch = @"main";
            NSString *owner = repoParts[@"owner"] ?: @"";
            // 类别从仓库 topics 里挑第一个可映射的（发布时再归一八值枚举）
            NSString *category = nil;
            id topics = info[@"topics"];
            NSSet<NSString *> *knownTopics = [NSSet setWithArray:@[
                @"developer", @"developer-tools", @"entertainment", @"music",
                @"games", @"game", @"lifestyle", @"health", @"medical",
                @"shopping", @"travel", @"photo", @"photography", @"graphics",
                @"social", @"utilities", @"utility", @"productivity",
                @"navigation", @"weather", @"finance", @"education",
                @"reference", @"news", @"books"]];
            for (id topic in [topics isKindOfClass:NSArray.class] ? topics : @[]) {
                NSString *value = [[self stringValue:topic].lowercaseString
                    stringByReplacingOccurrencesOfString:@"-" withString:@" "];
                if ([knownTopics containsObject:[self stringValue:topic].lowercaseString] ||
                    [knownTopics containsObject:value]) {
                    category = value;
                    break;
                }
            }
            void (^finishApp)(NSString *) = ^(NSString *iconURL) {
                NSMutableDictionary *app = [@{
                    @"name": appName,
                    @"bundleIdentifier": [NSString stringWithFormat:@"local.%@", ownerRepo],
                    @"developerName": owner,
                    @"subtitle": [self stringValue:info[@"description"]],
                    @"localizedDescription": [self stringValue:info[@"description"]],
                    @"iconURL": iconURL ?: (isGitHub
                        ? [NSString stringWithFormat:
                            @"https://github.com/%@.png?size=256", owner]
                        : [self stringValue:info[@"owner"][@"avatar_url"]]),
                    @"sourceURL": repoParts[@"webBase"] ?:
                        [@"https://github.com/" stringByAppendingString:repo],
                    @"versions": versions,
                } mutableCopy];
                if (category) app[@"category"] = category;
                if (emptyReason) app[@"_emptyReason"] = emptyReason;
                completion(app, nil);
            };
            if (isGitHub) {
                [self iconForRepo:ownerRepo branch:branch
                       completion:^(NSString *iconURL) { finishApp(iconURL); }];
            } else {
                // forge 无文件树图标搜索：用 owner 头像（info.owner.avatar_url）
                finishApp(nil);
            }
        }
    };
    void (^step)(void) = ^{
        BOOL done = NO;
        @synchronized (self) { done = --pending == 0; }
        if (done) assemble();
    };
    if (!cachedInfo) {
        [self getJSON:base github:isGitHub completion:^(id json, NSError *error) {
            infoResult = json; infoError = error;
            if (!error) [self saveRepoInfo:json forRepo:repo];
            step();
        }];
    }
    // Release 小批量拉：每页 10 条，正式版 IPA 不足 10 个且本页
    // 拉满时再翻下一页（至多 5 页，与旧 per_page=50 覆盖一致）；
    // 多数仓库一页就够，响应体与解析都小得多。翻页失败但已有
    // 数据时用已有数据，不让整仓失败。
    NSMutableArray *collected = [NSMutableArray array];
    __block void (^fetchPage)(NSInteger) = nil;
    fetchPage = ^(NSInteger page) {
        NSString *url = [NSString stringWithFormat:
            isGitHub ? @"%@/releases?per_page=10&page=%ld"
                     : @"%@/releases?limit=10&page=%ld",
            base, (long)page];
        [self getJSON:url github:isGitHub completion:^(id json, NSError *error) {
            if (![json isKindOfClass:NSArray.class]) {
                if (collected.count > 0) {
                    releasesResult = [collected copy];
                } else {
                    releasesError = error;
                }
                fetchPage = nil;
                step();
                return;
            }
            [collected addObjectsFromArray:json];
            NSInteger eligible = 0;
            for (id rel in collected) {
                if (![rel isKindOfClass:NSDictionary.class] ||
                    [self boolValue:rel[@"draft"]] ||
                    [self boolValue:rel[@"prerelease"]]) continue;
                id assets = rel[@"assets"];
                for (id asset in [assets isKindOfClass:NSArray.class]
                         ? assets : @[]) {
                    if ([asset isKindOfClass:NSDictionary.class] &&
                        [[self stringValue:asset[@"name"]].lowercaseString
                            hasSuffix:@".ipa"]) { eligible++; break; }
                }
            }
            if (eligible < 10 && [(NSArray *)json count] == 10 && page < 5) {
                fetchPage(page + 1);
            } else {
                releasesResult = [collected copy];
                fetchPage = nil;
                step();
            }
        }];
    };
    fetchPage(1);
}

#pragma mark - 模型拼装

+ (NSString *)feedNameForJSON:(id)json feedURL:(NSString *)feed {
    NSString *name = [json isKindOfClass:NSDictionary.class]
        ? [self stringValue:json[@"name"]] : @"";
    if (name.length > 0) return name;
    return [NSURL URLWithString:feed].host ?: feed;
}

+ (NSArray<ABSourceApp *> *)appsFromDicts:(NSArray *)dicts origin:(ABAppOrigin)origin {
    NSMutableArray *apps = [NSMutableArray array];
    // 我的源头像：自定义源图标优先，否则 Alxa 图标（与胶囊同口径）
    NSString *mySourceIcon = nil;
    if (origin == ABAppOriginSelfBuilt) {
        NSString *custom = [[NSUserDefaults.standardUserDefaults
            stringForKey:@"ab.localPublish.iconURL"]
            stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet];
        mySourceIcon = custom.length > 0 ? custom : ABAltBridgeIconURLString;
    }
    for (NSDictionary *dict in [dicts isKindOfClass:NSArray.class] ? dicts : @[]) {
        if (![dict isKindOfClass:NSDictionary.class]) continue;
        ABSourceApp *app = [ABSourceApp appWithDictionary:dict];
        app.origin = origin;
        if (mySourceIcon.length > 0) app.sourceIconURL = mySourceIcon;
        [apps addObject:app];
    }
    return apps;
}

+ (NSArray<ABFeedGroup *> *)groupsFromDicts:(NSArray *)dicts {
    NSMutableArray *groups = [NSMutableArray array];
    for (NSDictionary *dict in [dicts isKindOfClass:NSArray.class] ? dicts : @[]) {
        if (![dict isKindOfClass:NSDictionary.class]) continue;
        ABFeedGroup *group = [ABFeedGroup new];
        group.url = [self stringValue:dict[@"url"]];
        NSString *groupName = [self stringValue:dict[@"name"]];
        group.name = groupName.length > 0
            ? groupName : [self feedNameForJSON:nil feedURL:group.url];
        group.iconURL = [dict[@"iconURL"] isKindOfClass:NSString.class]
            ? dict[@"iconURL"] : nil;
        group.subtitle = [dict[@"subtitle"] isKindOfClass:NSString.class]
            ? dict[@"subtitle"] : nil;
        group.sourceDescription =
            [dict[@"description"] isKindOfClass:NSString.class]
                ? dict[@"description"] : nil;
        group.website = [dict[@"website"] isKindOfClass:NSString.class]
            ? dict[@"website"] : nil;
        group.headerURL = [dict[@"headerURL"] isKindOfClass:NSString.class]
            ? dict[@"headerURL"] : nil;
        group.tintColor = [dict[@"tintColor"] isKindOfClass:NSString.class]
            ? dict[@"tintColor"] : nil;
        NSMutableArray<NSString *> *featured = [NSMutableArray array];
        id rawFeatured = dict[@"featuredApps"];
        if ([rawFeatured isKindOfClass:NSArray.class]) {
            for (id item in (NSArray *)rawFeatured) {
                NSString *bundleID = nil;
                if ([item isKindOfClass:NSString.class]) bundleID = item;
                else if ([item isKindOfClass:NSDictionary.class] &&
                         [item[@"bundleIdentifier"] isKindOfClass:NSString.class])
                    bundleID = item[@"bundleIdentifier"];
                bundleID = [bundleID stringByTrimmingCharactersInSet:
                    NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (bundleID.length > 0) [featured addObject:bundleID];
            }
        }
        group.featuredBundleIdentifiers = featured;
        NSMutableArray<ABSourceNews *> *newsItems = [NSMutableArray array];
        NSMutableSet<NSString *> *seenNews = [NSMutableSet set];
        id rawNews = dict[@"news"];
        for (id item in [rawNews isKindOfClass:NSArray.class] ? rawNews : @[]) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            ABSourceNews *news = [ABSourceNews newsWithDictionary:item];
            if (!news || [seenNews containsObject:news.dedupeKey]) continue;
            [seenNews addObject:news.dedupeKey];
            [newsItems addObject:news];
        }
        // 日期新→旧；无日期的保持源内相对顺序排在有日期之后
        group.news = [newsItems sortedArrayWithOptions:NSSortStable
            usingComparator:^NSComparisonResult(ABSourceNews *a, ABSourceNews *b) {
                if (a.date && b.date) return [b.date compare:a.date];
                if (a.date) return NSOrderedAscending;
                if (b.date) return NSOrderedDescending;
                return NSOrderedSame;
            }];
        group.apps = [self appsFromDicts:dict[@"apps"] origin:ABAppOriginThirdParty];
        NSString *sourceIcon = group.displayIconURL;
        for (ABSourceApp *app in group.apps) {
            app.feedURL = group.url;
            app.feedName = group.name;
            app.sourceIconURL = sourceIcon;
        }
        [groups addObject:group];
    }
    return groups;
}

+ (ABFeedGroup *)feedGroupFromJSON:(id)json url:(NSString *)url {
    if (![json isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    dict[@"url"] = url ?: @"";
    dict[@"name"] = [self feedNameForJSON:json feedURL:url ?: @""];
    for (NSString *key in @[@"iconURL", @"subtitle", @"description",
                             @"website", @"headerURL", @"tintColor"]) {
        if ([json[key] isKindOfClass:NSString.class]) dict[key] = json[key];
    }
    if ([json[@"featuredApps"] isKindOfClass:NSArray.class])
        dict[@"featuredApps"] = json[@"featuredApps"];
    if ([json[@"news"] isKindOfClass:NSArray.class])
        dict[@"news"] = json[@"news"];
    NSMutableArray *apps = [NSMutableArray array];
    id rawApps = json[@"apps"];
    for (id app in [rawApps isKindOfClass:NSArray.class] ? rawApps : @[]) {
        if ([app isKindOfClass:NSDictionary.class]) [apps addObject:app];
    }
    dict[@"apps"] = apps;
    return [self groupsFromDicts:@[dict]].firstObject;
}

/// feedDicts（缓存/拉取中间形态）写入源 About 字段，与 groupsFromDicts 对应
+ (void)applySourceMetaFromJSON:(NSDictionary *)json
                     toFeedDict:(NSMutableDictionary *)feedDict {
    feedDict[@"name"] = [self feedNameForJSON:json feedURL:feedDict[@"url"]];
    for (NSString *key in @[@"iconURL", @"subtitle", @"description",
                             @"website", @"headerURL", @"tintColor"]) {
        if ([json[key] isKindOfClass:NSString.class])
            feedDict[key] = json[key];
        else
            [feedDict removeObjectForKey:key];
    }
    if ([json[@"featuredApps"] isKindOfClass:NSArray.class])
        feedDict[@"featuredApps"] = json[@"featuredApps"];
    else
        [feedDict removeObjectForKey:@"featuredApps"];
    if ([json[@"news"] isKindOfClass:NSArray.class])
        feedDict[@"news"] = json[@"news"];
    else
        [feedDict removeObjectForKey:@"news"];
}

#pragma mark - 精选引用解析

/// 精选引用跟随更新：原源在本次拉取结果里且应用还在 → 用原源最新数据，
/// 并把快照更新为最新（下次原源失效时兜底）；原源取消订阅/拉取失败/
/// 应用已下架 → 用最后快照并标 curatedUnavailable。
/// 与仓库收录同真实 Bundle ID 时仓库优先，精选不重复出现；
/// 精选之间同 Bundle ID/同标识也只留先添加的。
/// 返回 仓库应用 + 精选应用（origin 均为我的源，精选带原源标注）。
+ (NSArray<ABSourceApp *> *)appsByResolvingCuratedWithRepoApps:
        (NSArray<ABSourceApp *> *)repoApps
    feedGroups:(NSArray<ABFeedGroup *> *)feedGroups {
    NSArray<NSDictionary *> *refs = ABStore.shared.curatedRefs;
    if (refs.count == 0) return repoApps ?: @[];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (ABSourceApp *app in repoApps ?: @[]) {
        NSString *real = app.realBundleIdentifier.lowercaseString;
        if (real.length > 0) [seen addObject:real];
    }
    // 原源地址 -> 该源应用（按精选标识索引）
    NSMutableDictionary<NSString *, NSDictionary<NSString *, ABSourceApp *> *>
        *appsByFeed = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *nameByFeed =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *iconByFeed =
        [NSMutableDictionary dictionary];
    for (ABFeedGroup *group in feedGroups ?: @[]) {
        NSString *feedURL = [ABStore normalizedFeedURL:group.url] ?: group.url;
        if (feedURL.length == 0) continue;
        NSMutableDictionary<NSString *, ABSourceApp *> *byIdentity =
            [NSMutableDictionary dictionary];
        for (ABSourceApp *app in group.apps ?: @[]) {
            if (!byIdentity[app.curatedIdentity])
                byIdentity[app.curatedIdentity] = app;
        }
        appsByFeed[feedURL] = byIdentity;
        if (group.name.length > 0) nameByFeed[feedURL] = group.name;
        if (group.displayIconURL.length > 0)
            iconByFeed[feedURL] = group.displayIconURL;
    }
    NSMutableArray<ABSourceApp *> *result =
        [NSMutableArray arrayWithArray:repoApps ?: @[]];
    NSMutableArray<NSDictionary *> *updatedRefs = nil;
    for (NSDictionary *ref in refs) {
        NSString *feedURL = ref[@"feedURL"];
        NSString *identity = ref[@"identity"];
        ABSourceApp *fresh = appsByFeed[feedURL][identity];
        ABSourceApp *app;
        BOOL unavailable = NO;
        if (fresh) {
            // 复制一份再标精选，不污染订阅源分组里的同一对象
            app = [ABSourceApp appWithDictionary:
                       [fresh dictionaryRepresentation]];
            app.feedURL = fresh.feedURL;
            app.feedName = fresh.feedName;
            // 快照跟随更新（有变化才写存储，避免每次刷新都写）
            NSDictionary *snapshot = [fresh dictionaryRepresentation];
            NSString *feedName = nameByFeed[feedURL] ?: ref[@"feedName"];
            if (![snapshot isEqualToDictionary:ref[@"snapshot"]] ||
                ![feedName isEqualToString:ref[@"feedName"] ?: @""]) {
                if (!updatedRefs) updatedRefs = [refs mutableCopy];
                NSMutableDictionary *updated = [ref mutableCopy];
                updated[@"snapshot"] = snapshot;
                updated[@"name"] = fresh.name ?: @"";
                if (feedName.length > 0) updated[@"feedName"] = feedName;
                NSUInteger index = [updatedRefs indexOfObject:ref];
                if (index != NSNotFound) updatedRefs[index] = updated;
            }
        } else if ([ref[@"snapshot"] isKindOfClass:NSDictionary.class]) {
            app = [ABSourceApp appWithDictionary:ref[@"snapshot"]];
            unavailable = YES;
        } else {
            continue; // 无快照又拉不到：不编造应用，引用保留待原源恢复
        }
        NSString *real = app.realBundleIdentifier.lowercaseString;
        NSString *dedupeKey = real.length > 0 ? real : app.curatedIdentity;
        if ([seen containsObject:dedupeKey]) continue;
        [seen addObject:dedupeKey];
        app.origin = ABAppOriginSelfBuilt;
        app.isCurated = YES;
        app.curatedFeedURL = feedURL;
        app.curatedFeedName = nameByFeed[feedURL] ?: ref[@"feedName"];
        app.curatedUnavailable = unavailable;
        // 来源标注头像走原源（精选标原源名，头像也应是原源的）
        app.sourceIconURL = iconByFeed[feedURL] ?: fresh.sourceIconURL;
        if (!app.feedURL) app.feedURL = feedURL;
        if (!app.feedName) app.feedName = app.curatedFeedName;
        [result addObject:app];
    }
    if (updatedRefs) ABStore.shared.curatedRefs = updatedRefs;
    return result;
}

#pragma mark - 拉取（请求合并）

/// 调用方须持锁。force 请求只能加入在途 force 请求；
/// 非 force 请求可加入任意在途请求（优先 force，数据更新）。
+ (NSMutableDictionary *_Nullable)joinableOpForForce:(BOOL)force {
    NSMutableDictionary *fallback = nil;
    for (NSMutableDictionary *op in sPendingOps) {
        if ([op[@"force"] boolValue]) return op;
        if (!force && !fallback) fallback = op;
    }
    return fallback;
}

/// 调用方须持锁。按指针判等，避免字典内容相等误判
+ (BOOL)isOpRegistered:(NSMutableDictionary *)op {
    for (NSMutableDictionary *pending in sPendingOps) {
        if (pending == op) return YES;
    }
    return NO;
}

/// 向 op 的全部 completion 派发一次回调（主线程）。
/// isFinal=YES 时摘除登记并标记完成（只派发一次 final）；
/// isFinal=NO 是过期缓存的先行回调，op 继续在途等 final。
/// 缓存先行回调同时存进 op，之后加入同一在途请求的调用方先补发缓存。
/// 入队在锁内完成：保证后加入者的缓存补发与 final 的先后顺序不颠倒
/// （dispatch_async 只入队不执行，锁内调用不会死锁）。
+ (void)deliverOp:(NSMutableDictionary *)op
         repoApps:(NSArray<ABSourceApp *> *)repoApps
       feedGroups:(NSArray<ABFeedGroup *> *)feedGroups
         failures:(NSArray<NSString *> *)failures
            error:(NSError *_Nullable)error
            state:(ABLocalSourceFetchState)state
         dataDate:(NSDate *_Nullable)dataDate
          isFinal:(BOOL)isFinal
          changed:(BOOL)changed {
    // 单 IPA 直链跟踪并入我的源（不进缓存，名单变化即时生效）
    [ABInbound checkTrackedIPAsIfNeeded];
    NSArray<ABSourceApp *> *tracked = [ABInbound trackedIPAApps];
    if (tracked.count > 0) {
        NSMutableArray *merged = [NSMutableArray arrayWithArray:repoApps ?: @[]];
        NSMutableSet *urls = [NSMutableSet set];
        for (ABSourceApp *app in merged)
            if (app.latestVersion.downloadURL)
                [urls addObject:app.latestVersion.downloadURL];
        for (ABSourceApp *app in tracked)
            if (![urls containsObject:app.latestVersion.downloadURL ?: @""])
                [merged addObject:app];
        repoApps = merged;
    }
    @synchronized (self) {
        if ([op[@"finished"] boolValue]) return;
        if (state == ABLocalSourceFetchStateCached && !isFinal) {
            op[@"cachedRepoApps"] = repoApps ?: @[];
            op[@"cachedFeedGroups"] = feedGroups ?: @[];
            if (dataDate) op[@"cachedDataDate"] = dataDate;
        }
        NSArray *completions = [op[@"completions"] copy];
        if (isFinal) {
            op[@"finished"] = @YES;
            for (NSUInteger i = 0; i < sPendingOps.count; i++) {
                if (sPendingOps[i] == op) { [sPendingOps removeObjectAtIndex:i]; break; }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            for (id block in completions) {
                void (^completion)(NSArray<ABSourceApp *> *, NSArray<ABFeedGroup *> *,
                                   NSArray<NSString *> *, NSError *,
                                   ABLocalSourceFetchState, NSDate *, BOOL, BOOL) = block;
                completion(repoApps, feedGroups, failures, error,
                           state, dataDate, isFinal, changed);
            }
        });
    }
}

/// 名单指纹：仓库+订阅源+精选引用，任一变化都视为新名单
+ (NSString *)listFingerprintForRepos:(NSArray<NSString *> *)repos
                                feeds:(NSArray<NSString *> *)feeds {
    NSMutableArray<NSString *> *curated = [NSMutableArray array];
    for (NSDictionary *ref in ABStore.shared.curatedRefs)
        [curated addObject:[NSString stringWithFormat:@"%@|%@",
            ref[@"feedURL"], ref[@"identity"]]];
    return [@[repos ?: @[], feeds ?: @[], curated] description];
}

/// 自动刷新节流：名单未变且 15 分钟内已发起过网络拉取则不再重复拉
+ (BOOL)autoRefreshThrottledForRepos:(NSArray<NSString *> *)repos
                               feeds:(NSArray<NSString *> *)feeds {
    @synchronized (self) {
        return sLastNetworkAttemptDate &&
            [NSDate.date timeIntervalSinceDate:sLastNetworkAttemptDate] <
                ABLocalSourceFreshInterval &&
            [[self listFingerprintForRepos:repos feeds:feeds]
                isEqualToString:sLastNetworkFingerprint ?: @""];
    }
}

/// 冷启动同步快照：主线程直接读缓存文件并组装模型，供商店页 viewDidLoad
/// 首帧立即渲染完整列表与全部源标签，不等后台队列读缓存/网络回来。
/// 无可用缓存返回 NO（调用方才显示整页加载）。缓存文件在 Application
/// Support，升级 App 不失效；名单过滤与异步路径一致。
+ (BOOL)loadCachedSnapshotRepoApps:(NSArray<ABSourceApp *> *_Nullable *_Nullable)outRepoApps
                        feedGroups:(NSArray<ABFeedGroup *> *_Nullable *_Nullable)outFeedGroups
                          dataDate:(NSDate *_Nullable *_Nullable)outDate {
    NSURL *fileURL = [self cacheFileURL];
    if (!fileURL) return NO;
    NSDate *modified = [NSFileManager.defaultManager
        attributesOfItemAtPath:fileURL.path error:nil][NSFileModificationDate];
    NSData *data = [NSData dataWithContentsOfURL:fileURL];
    id dict = data ? [NSJSONSerialization JSONObjectWithData:data
        options:0 error:nil] : nil;
    if (!modified || ![self isUsableCacheDict:dict]) return NO;
    NSDictionary *filtered = [self filteredCacheDict:dict
        repos:[self normalizedRepos] feeds:[self normalizedFeeds]];
    NSArray<ABFeedGroup *> *groups = [self groupsFromDicts:filtered[@"feeds"]];
    NSArray<ABSourceApp *> *repoApps =
        [self appsByResolvingCuratedWithRepoApps:
            [self appsFromDicts:filtered[@"repoApps"]
                         origin:ABAppOriginSelfBuilt]
            feedGroups:groups];
    if (repoApps.count == 0 && groups.count == 0) return NO;
    if (outRepoApps) *outRepoApps = repoApps;
    if (outFeedGroups) *outFeedGroups = groups;
    if (outDate) *outDate = modified;
    return YES;
}

/// 旧接口：只透传 final 一次（发布等调用方语义不变，force 跳缓存）
+ (void)fetchGroupedForceRefresh:(BOOL)force
                      completion:(void (^)(NSArray<ABSourceApp *> *,
                                           NSArray<ABFeedGroup *> *,
                                           NSArray<NSString *> *,
                                           NSError *))completion {
    if (!completion) return;
    [self fetchGroupedForceRefresh:force
        stateCompletion:^(NSArray<ABSourceApp *> *repoApps,
                          NSArray<ABFeedGroup *> *feedGroups,
                          NSArray<NSString *> *failures, NSError *error,
                          ABLocalSourceFetchState state, NSDate *dataDate,
                          BOOL isFinal, BOOL changed) {
        if (!isFinal) return; // 过期缓存先行回调不透传，等 final
        completion(repoApps, feedGroups, failures, error);
    }];
}

+ (void)fetchGroupedForceRefresh:(BOOL)force
                 stateCompletion:(void (^)(NSArray<ABSourceApp *> *,
                                           NSArray<ABFeedGroup *> *,
                                           NSArray<NSString *> *,
                                           NSError *,
                                           ABLocalSourceFetchState,
                                           NSDate *,
                                           BOOL, BOOL))completion {
    [self fetchGroupedForceRefresh:force progress:nil stateCompletion:completion];
}

+ (void)fetchGroupedForceRefresh:(BOOL)force
                        progress:(void (^)(NSInteger, NSInteger))progress
                 stateCompletion:(void (^)(NSArray<ABSourceApp *> *,
                                           NSArray<ABFeedGroup *> *,
                                           NSArray<NSString *> *,
                                           NSError *,
                                           ABLocalSourceFetchState,
                                           NSDate *,
                                           BOOL, BOOL))completion {
    if (!completion) return;
    // 请求合并：多页面同时调用时共享同一在途拉取，completion 一起回调。
    // 加入已先行回调过缓存的在途请求时，先给新加入者补发一次缓存回调，
    // 它同样能先显缓存再等 final，不必等网络回来才有数据。
    NSMutableDictionary *op;
    BOOL isNew = NO;
    NSArray<ABSourceApp *> *joinCachedApps = nil;
    NSArray<ABFeedGroup *> *joinCachedGroups = nil;
    NSDate *joinCachedDate = nil;
    @synchronized (self) {
        if (!sPendingOps) sPendingOps = [NSMutableArray array];
        op = [self joinableOpForForce:force];
        if (op) {
            [op[@"completions"] addObject:[completion copy]];
            if (progress) [op[@"progressBlocks"] addObject:[progress copy]];
            if (op[@"cachedRepoApps"]) {
                joinCachedApps = op[@"cachedRepoApps"];
                joinCachedGroups = op[@"cachedFeedGroups"];
                joinCachedDate = op[@"cachedDataDate"];
                // 锁内入队，保证补发排在 final 之前（见 deliverOp）
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(joinCachedApps, joinCachedGroups, @[], nil,
                               ABLocalSourceFetchStateCached, joinCachedDate,
                               NO, NO);
                });
            }
        } else {
            op = [@{@"force": @(force),
                    @"completions": [NSMutableArray arrayWithObject:[completion copy]],
                    @"progressBlocks": [NSMutableArray arrayWithArray:
                        progress ? @[[progress copy]] : @[]],
                    @"finished": @NO} mutableCopy];
            [sPendingOps addObject:op];
            isNew = YES;
        }
    }
    if (!isNew) return;
    NSArray<NSString *> *repos = [self normalizedRepos];
    NSArray<NSString *> *feeds = [self normalizedFeeds];
    // force（下拉刷新）同样先读缓存先行展示、列表不清空，再拉网络；
    // 旧实现 force 跳缓存且调用方先删缓存，刷新期间/失败后无数据可显。
    NSUInteger generation;
    @synchronized (self) { generation = sGeneration; }
    [self readCacheWithGeneration:generation
        completion:^(NSDictionary *dict, NSDate *cacheDate) {
        if (!dict) {
            [self startNetworkForOp:op repos:repos feeds:feeds
                         cachedDict:nil cachedDate:nil
                     cachedRepoApps:nil cachedFeedGroups:nil];
            return;
        }
        // 缓存解析与模型拼装在后台队列完成，deliverOp 切主线程回调；
        // 精选引用在组装时解析（跟随缓存里的原源数据/快照兜底）。
        // 先按当前名单过滤，已删仓库/源不回显。
        NSDictionary *filtered = [self filteredCacheDict:dict
                                                   repos:repos feeds:feeds];
        NSArray<ABFeedGroup *> *groups = [self groupsFromDicts:filtered[@"feeds"]];
        NSArray<ABSourceApp *> *repoApps =
            [self appsByResolvingCuratedWithRepoApps:
                [self appsFromDicts:filtered[@"repoApps"]
                             origin:ABAppOriginSelfBuilt]
                feedGroups:groups];
        // 缓存时间即上次成功同步时间，补种健康记录供源管理展示
        [self seedHealthFromCacheRepoApps:repoApps feedGroups:groups
                                cacheDate:cacheDate];
        BOOL fresh = !force && cacheDate &&
            ([NSDate.date timeIntervalSinceDate:cacheDate] <
                ABLocalSourceFreshInterval ||
             [self autoRefreshThrottledForRepos:repos feeds:feeds]);
        if (fresh) {
            // 15 分钟内视为新鲜：只回调缓存，不后台刷
            [self deliverOp:op repoApps:repoApps feedGroups:groups
                   failures:@[] error:nil
                      state:ABLocalSourceFetchStateCached
                   dataDate:cacheDate isFinal:YES changed:NO];
        } else {
            // 过期缓存：先立即回调缓存展示，再后台刷新等 final
            [self deliverOp:op repoApps:repoApps feedGroups:groups
                   failures:@[] error:nil
                      state:ABLocalSourceFetchStateCached
                   dataDate:cacheDate isFinal:NO changed:NO];
            [self startNetworkForOp:op repos:repos feeds:feeds
                         cachedDict:filtered cachedDate:cacheDate
                     cachedRepoApps:repoApps cachedFeedGroups:groups];
        }
    }];
}

/// 网络拉取。cachedDict/cachedDate/cachedRepoApps/cachedFeedGroups 为
/// 过期缓存先行回调时的数据（force/无缓存为 nil）：全部失败时用它重复
/// 回调保留旧数据，成功时与它比对算 changed。

#pragma mark - 订阅源实时叠加

/// 订阅源应用能识别 GitHub 仓库时直查最新 Release，源内版本旧了就
/// 把新版叠加到 versions 头部（方案A：不等源文件重建）。
/// 本地已收录的仓库跳过（本身就是直查）；同仓去重、并发上限 4、
/// 单轮至多 60 仓（官方源优先）；结果/失败都缓存 15 分钟；
/// 任何失败回退源数据，不计入 failures、不拖慢主刷新结论。
+ (void)overlayLatestReleasesOnFeedDicts:(NSArray *)feedDicts
                                   repos:(NSArray<NSString *> *)repos
                              completion:(void (^)(NSArray *))completion {
    NSMutableSet<NSString *> *localRepos = [NSMutableSet set];
    for (NSString *repo in repos) [localRepos addObject:repo.lowercaseString];
    // 收集目标：repo -> [{feed:下标, app:下标, name}]
    NSMutableDictionary<NSString *, NSMutableArray *> *targets =
        [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *orderedRepos = [NSMutableArray array];
    // 官方源排前面，限额紧张时先保官方源新鲜
    NSMutableArray<NSNumber *> *feedOrder = [NSMutableArray array];
    [feedDicts enumerateObjectsUsingBlock:^(NSDictionary *fd, NSUInteger i, BOOL *stop) {
        NSString *url = [ABStore normalizedFeedURL:[self stringValue:fd[@"url"]]] ?: @"";
        BOOL official = [url isEqualToString:
            [ABStore normalizedFeedURL:ABAltBridgeOfficialSourceURLString] ?: @""];
        if (official) [feedOrder insertObject:@(i) atIndex:0];
        else [feedOrder addObject:@(i)];
    }];
    for (NSNumber *feedNum in feedOrder) {
        NSUInteger fi = feedNum.unsignedIntegerValue;
        id apps = feedDicts[fi][@"apps"];
        if (![apps isKindOfClass:NSArray.class]) continue;
        [apps enumerateObjectsUsingBlock:^(id raw, NSUInteger ai, BOOL *stop) {
            if (![raw isKindOfClass:NSDictionary.class]) return;
            ABSourceApp *app = [ABSourceApp appWithDictionary:raw];
            NSString *repo = app.repositoryIdentifier;
            if (repo.length == 0) return;
            NSString *key = repo.lowercaseString;
            if ([localRepos containsObject:key]) return;
            if (!targets[key]) {
                // 匿名限额只有 60 次/小时：未填 Token 时叠加至多查 20 仓，
                // 给正常刷新留额度；填了 Token（5000/小时）放宽到 60
                NSUInteger overlayCap =
                    ABStore.shared.githubToken.length > 0 ? 60 : 20;
                if (orderedRepos.count >= overlayCap) return;
                targets[key] = [NSMutableArray array];
                [orderedRepos addObject:key];
            }
            [targets[key] addObject:@{@"feed": @(fi), @"app": @(ai),
                                      @"repo": repo,
                                      @"name": app.name ?: @""}];
        }];
    }
    if (orderedRepos.count == 0) { completion(feedDicts); return; }

    // 可变副本：只复制要改的层级（feed dict / apps 数组 / app dict）
    NSMutableArray *result = [NSMutableArray array];
    for (NSDictionary *fd in feedDicts) {
        NSMutableDictionary *copy = [fd mutableCopy];
        id apps = fd[@"apps"];
        copy[@"apps"] = [apps isKindOfClass:NSArray.class]
            ? [apps mutableCopy] : [NSMutableArray array];
        [result addObject:copy];
    }
    void (^applyVersion)(NSString *, NSDictionary *) =
        ^(NSString *key, NSDictionary *version) {
        if (!version) return;
        for (NSDictionary *t in targets[key]) {
            NSMutableArray *apps = result[[t[@"feed"] unsignedIntegerValue]][@"apps"];
            NSUInteger ai = [t[@"app"] unsignedIntegerValue];
            if (ai >= apps.count) continue;
            NSDictionary *raw = apps[ai];
            if (![raw isKindOfClass:NSDictionary.class]) continue;
            id rawVersions = raw[@"versions"];
            NSArray *versions = [rawVersions isKindOfClass:NSArray.class]
                ? rawVersions : @[];
            NSString *current = @"";
            if (versions.count > 0 &&
                [versions.firstObject isKindOfClass:NSDictionary.class]) {
                current = [self stringValue:versions.firstObject[@"marketingVersion"]];
                if (current.length == 0)
                    current = [self stringValue:versions.firstObject[@"version"]];
            }
            // 只叠加更新的版本；同版/更旧不动源数据
            if (current.length > 0 &&
                [ABUpdateMonitor compareVersion:version[@"version"]
                                      toVersion:current] != NSOrderedDescending)
                continue;
            NSMutableDictionary *appCopy = [raw mutableCopy];
            NSMutableArray *newVersions = [NSMutableArray arrayWithObject:version];
            for (id v in versions) {
                if ([v isKindOfClass:NSDictionary.class] &&
                    [[self stringValue:v[@"version"]] isEqualToString:version[@"version"]])
                    continue;
                [newVersions addObject:v];
            }
            appCopy[@"versions"] = newVersions;
            [appCopy removeObjectForKey:@"_emptyReason"];
            apps[ai] = appCopy;
        }
    };

    dispatch_group_t group = dispatch_group_create();
    dispatch_semaphore_t slots = dispatch_semaphore_create(4);
    for (NSString *key in orderedRepos) {
        NSDictionary *cached = nil;
        @synchronized (self) {
            if (!sOverlayCache) sOverlayCache = [NSMutableDictionary dictionary];
            cached = sOverlayCache[key];
        }
        if (cached &&
            [NSDate.date timeIntervalSinceDate:cached[@"date"]] < 15 * 60) {
            id v = cached[@"version"];
            if ([v isKindOfClass:NSDictionary.class]) applyVersion(key, v);
            continue;
        }
        NSString *repo = targets[key].firstObject[@"repo"];
        NSString *appName = targets[key].firstObject[@"name"];
        dispatch_group_enter(group);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            dispatch_semaphore_wait(slots, DISPATCH_TIME_FOREVER);
            NSString *url = [NSString stringWithFormat:
                @"https://api.github.com/repos/%@/releases/latest", repo];
            [self getJSON:url github:YES completion:^(id json, NSError *error) {
                NSDictionary *version = nil;
                if ([json isKindOfClass:NSDictionary.class] &&
                    ![self boolValue:json[@"draft"]] &&
                    ![self boolValue:json[@"prerelease"]]) {
                    id assets = json[@"assets"];
                    NSDictionary *asset = [self
                        bestIPAAssetIn:[assets isKindOfClass:NSArray.class]
                            ? assets : @[]
                        repoName:repo.lastPathComponent ?: @"" appName:appName];
                    if (asset) {
                        NSString *ver = ABCleanVersionString(
                            [self stringValue:json[@"tag_name"]]);
                        NSMutableDictionary *v = [@{
                            @"version": ver.length ? ver
                                : [self stringValue:asset[@"name"]],
                            @"date": [self stringValue:json[@"published_at"]],
                            @"downloadURL": [self stringValue:
                                asset[@"browser_download_url"]],
                            @"size": @(([asset[@"size"] isKindOfClass:NSNumber.class] ||
                                         [asset[@"size"] isKindOfClass:NSString.class])
                                        ? MAX([asset[@"size"] longLongValue], 0) : 0),
                            @"localizedDescription":
                                [self stringValue:json[@"body"]],
                        } mutableCopy];
                        NSString *digest = [self stringValue:asset[@"digest"]];
                        if ([digest hasPrefix:@"sha256:"])
                            v[@"sha256"] = [digest substringFromIndex:7];
                        version = v;
                    }
                }
                @synchronized (self) {
                    sOverlayCache[key] = @{@"date": NSDate.date,
                        @"version": version ?: NSNull.null};
                }
                if (version) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        applyVersion(key, version);
                        dispatch_semaphore_signal(slots);
                        dispatch_group_leave(group);
                    });
                } else {
                    dispatch_semaphore_signal(slots);
                    dispatch_group_leave(group);
                }
            }];
        });
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        completion(result);
    });
}

+ (void)startNetworkForOp:(NSMutableDictionary *)op
                    repos:(NSArray<NSString *> *)repos
                    feeds:(NSArray<NSString *> *)feeds
               cachedDict:(NSDictionary *_Nullable)cachedDict
               cachedDate:(NSDate *_Nullable)cachedDate
           cachedRepoApps:(NSArray<ABSourceApp *> *_Nullable)cachedRepoApps
         cachedFeedGroups:(NSArray<ABFeedGroup *> *_Nullable)cachedFeedGroups {
    // 真正发起网络拉取：递增并捕获代次，完成时据此决定能否写缓存。
    // 若已被 invalidate 摘除登记（旧在途），仍为原调用方拉取，
    // 但不递增代次、不写缓存，以免盖掉新请求的缓存。
    NSUInteger generation = 0;
    BOOL canWriteCache = NO;
    @synchronized (self) {
        sLastNetworkAttemptDate = NSDate.date;
        sLastNetworkFingerprint =
            [self listFingerprintForRepos:repos feeds:feeds];
        if ([self isOpRegistered:op]) {
            generation = ++sGeneration;
            canWriteCache = YES;
        }
    }
    if (repos.count == 0 && feeds.count == 0) {
        // 无仓库无订阅时精选引用仍用快照呈现（原源已取消订阅）；
        // 写空缓存覆盖旧数据，避免已删名单的应用下次启动又从缓存回来
        NSArray<ABSourceApp *> *repoApps =
            [self appsByResolvingCuratedWithRepoApps:@[] feedGroups:@[]];
        NSDictionary *emptyDict = @{@"repoApps": @[], @"feeds": @[]};
        BOOL changed = cachedDict && ![emptyDict isEqualToDictionary:cachedDict];
        void (^deliver)(void) = ^{
            [self deliverOp:op repoApps:repoApps feedGroups:@[]
                   failures:@[] error:nil
                      state:ABLocalSourceFetchStateFresh
                   dataDate:NSDate.date isFinal:YES changed:changed];
        };
        if (canWriteCache)
            [self writeCacheDict:emptyDict generation:generation
                      completion:deliver];
        else deliver();
        return;
    }
    // 按仓库顺序占位，返回顺序与配置顺序一致（失败留空位）
    NSMutableArray *repoSlots = [NSMutableArray array];
    for (NSUInteger i = 0; i < repos.count; i++) [repoSlots addObject:NSNull.null];
    // 按订阅顺序占位，单个 feed 拉取失败也保留一组（空应用），标签不消失
    NSMutableArray *feedDicts = [NSMutableArray array];
    for (NSString *feed in feeds) {
        [feedDicts addObject:[@{@"url": feed,
                                @"name": [self feedNameForJSON:nil feedURL:feed],
                                @"apps": @[]} mutableCopy]];
    }
    NSMutableArray<NSString *> *failures = [NSMutableArray array];
    dispatch_group_t group = dispatch_group_create();
    // 并发上限 8：任务在后台队列排队等槽位，避免几十请求同时挤连接；
    // 每完成一个报进度，慢源只占自己槽位不阻塞其他
    dispatch_semaphore_t slots = dispatch_semaphore_create(8);
    NSInteger totalTasks = repos.count + feeds.count;
    __block NSInteger doneTasks = 0;
    void (^reportProgress)(void) = ^{
        NSInteger done;
        NSArray *blocks;
        @synchronized (self) {
            done = ++doneTasks;
            blocks = [op[@"progressBlocks"] copy];
        }
        if (blocks.count == 0) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            for (id block in blocks) {
                void (^progress)(NSInteger, NSInteger) = block;
                progress(done, totalTasks);
            }
        });
    };
    [repos enumerateObjectsUsingBlock:^(NSString *repo, NSUInteger idx, BOOL *stop) {
        dispatch_group_enter(group);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            dispatch_semaphore_wait(slots, DISPATCH_TIME_FOREVER);
            [self appForRepo:repo completion:^(NSDictionary *app, NSError *error) {
                @synchronized (self) {
                    if (app) repoSlots[idx] = app;
                    else [failures addObject:[NSString stringWithFormat:@"仓库 %@：%@",
                        repo, error.localizedDescription ?: @"返回数据无法解析"]];
                }
                dispatch_semaphore_signal(slots);
                reportProgress();
                dispatch_group_leave(group);
            }];
        });
    }];
    [feeds enumerateObjectsUsingBlock:^(NSString *feed, NSUInteger idx, BOOL *stop) {
        dispatch_group_enter(group);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            dispatch_semaphore_wait(slots, DISPATCH_TIME_FOREVER);
            [self getJSON:feed github:NO completion:^(id json, NSError *error) {
            @synchronized (self) {
                id rawApps = [json isKindOfClass:NSDictionary.class] ? json[@"apps"] : nil;
                if ([json isKindOfClass:NSDictionary.class] &&
                    (!rawApps || [rawApps isKindOfClass:NSArray.class])) {
                    NSMutableArray *apps = [NSMutableArray array];
                    for (NSDictionary *app in rawApps ?: @[]) {
                        if ([app isKindOfClass:NSDictionary.class]) [apps addObject:app];
                    }
                    feedDicts[idx][@"apps"] = apps;
                    [self applySourceMetaFromJSON:json
                                       toFeedDict:feedDicts[idx]];
                } else {
                    [failures addObject:[NSString stringWithFormat:@"订阅源 %@：%@",
                        feed, error.localizedDescription ?: @"返回数据无法解析"]];
                }
            }
            dispatch_semaphore_signal(slots);
            reportProgress();
            dispatch_group_leave(group);
            }];
        });
    }];
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        NSMutableArray *repoAppsSnapshot = [NSMutableArray array];
        NSArray *feedDictsSnapshot;
        NSArray<NSString *> *failuresSnapshot;
        @synchronized (self) {
            for (id slot in repoSlots) {
                if ([slot isKindOfClass:NSDictionary.class]) {
                    [repoAppsSnapshot addObject:slot];
                }
            }
            feedDictsSnapshot = [feedDicts copy];
            failuresSnapshot = [failures copy];
        }
        // 健康记录先落盘再回调，源管理 final 重排时读到的就是本轮结果；
        // 全部失败也记录（坏源标记与失败原因靠它持久化）
        [self recordHealthForRepos:repos repoSlots:repoSlots
                             feeds:feeds feedDicts:feedDictsSnapshot
                          failures:failuresSnapshot at:NSDate.date];
        [self overlayLatestReleasesOnFeedDicts:feedDictsSnapshot
                                         repos:repos
                                    completion:^(NSArray *overlaidFeedDicts) {
        NSArray *feedDictsSnapshot = overlaidFeedDicts;
        NSUInteger feedAppCount = 0;
        for (NSDictionary *dict in feedDictsSnapshot) feedAppCount += [dict[@"apps"] count];
        NSArray<ABFeedGroup *> *feedGroups = [self groupsFromDicts:feedDictsSnapshot];
        // 精选引用在此解析：原源最新数据跟随，失效用快照（不计失败）
        NSArray<ABSourceApp *> *repoApps =
            [self appsByResolvingCuratedWithRepoApps:
                [self appsFromDicts:repoAppsSnapshot origin:ABAppOriginSelfBuilt]
                feedGroups:feedGroups];
        NSDate *fetchedAt = NSDate.date;
        if (repoApps.count == 0 && feedAppCount == 0 && failuresSnapshot.count > 0) {
            NSError *error = [self errorWithCode:-3
                                         message:failuresSnapshot.firstObject];
            if (cachedDict) {
                // 后台刷新全部失败：重复回调缓存数据保留旧列表，
                // 不写/不续期缓存，下次进入或回前台再重试
                [self deliverOp:op repoApps:cachedRepoApps ?: @[]
                       feedGroups:cachedFeedGroups ?: @[]
                         failures:failuresSnapshot error:error
                            state:ABLocalSourceFetchStateRevalidateFailed
                         dataDate:cachedDate isFinal:YES changed:NO];
            } else {
                [self deliverOp:op repoApps:@[] feedGroups:@[]
                       failures:failuresSnapshot error:error
                            state:ABLocalSourceFetchStateFresh
                         dataDate:nil isFinal:YES changed:YES];
            }
            return;
        }
        NSDictionary *dict = @{@"repoApps": repoAppsSnapshot,
                               @"feeds": feedDictsSnapshot};
        BOOL changed = !cachedDict || ![dict isEqualToDictionary:cachedDict];
        void (^deliverFresh)(void) = ^{
            [self deliverOp:op repoApps:repoApps feedGroups:feedGroups
                   failures:failuresSnapshot error:nil
                      state:ABLocalSourceFetchStateFresh
                   dataDate:fetchedAt isFinal:YES changed:changed];
        };
        if (!canWriteCache) { deliverFresh(); return; }
        if (failuresSnapshot.count == 0) {
            // 全部成功：写缓存续期（数据无变化也写，新鲜窗重新起算）。
            // 写缓存放后台队列，写完再回调，避免立刻重拉读到旧缓存。
            [self writeCacheDict:dict generation:generation
                      completion:deliverFresh];
            return;
        }
        // 部分失败：成功项与缓存里失败项的旧条目合并落盘，缓存时间拨旧
        // （不算新鲜，下次进入仍重试失败项），但冷启动能先显完整列表。
        // 旧实现部分失败完全不写缓存，配合删缓存的 invalidate，
        // 一次下拉失败就让下次冷启动整页加载。
        NSMutableSet<NSString *> *failedRepos = [NSMutableSet set];
        NSMutableSet<NSString *> *failedFeeds = [NSMutableSet set];
        for (NSString *failure in failuresSnapshot) {
            NSString *name = [[failure componentsSeparatedByString:@"："]
                .firstObject stringByTrimmingCharactersInSet:
                    NSCharacterSet.whitespaceCharacterSet];
            if ([name hasPrefix:@"仓库 "])
                [failedRepos addObject:
                    [[name substringFromIndex:@"仓库 ".length] lowercaseString]];
            else if ([name hasPrefix:@"订阅源 "])
                [failedFeeds addObject:[name substringFromIndex:@"订阅源 ".length]];
        }
        NSMutableArray *mergedRepoApps = [repoAppsSnapshot mutableCopy];
        for (id app in [cachedDict[@"repoApps"] isKindOfClass:NSArray.class]
                 ? cachedDict[@"repoApps"] : @[]) {
            if (![app isKindOfClass:NSDictionary.class]) continue;
            NSString *source = [self stringValue:app[@"sourceURL"]];
            NSRange range = [source rangeOfString:@"github.com/"];
            if (range.location == NSNotFound) continue;
            NSString *repo = [[source substringFromIndex:
                range.location + range.length]
                componentsSeparatedByString:@"?"].firstObject;
            repo = [repo stringByTrimmingCharactersInSet:
                [NSCharacterSet characterSetWithCharactersInString:@"/"]];
            NSArray *parts = [repo componentsSeparatedByString:@"/"];
            if (parts.count < 2) continue;
            repo = [NSString stringWithFormat:@"%@/%@", parts[0], parts[1]];
            if ([failedRepos containsObject:repo.lowercaseString])
                [mergedRepoApps addObject:app];
        }
        NSMutableArray *mergedFeeds = [NSMutableArray array];
        for (NSDictionary *feedDict in feedDictsSnapshot) {
            NSString *url = feedDict[@"url"] ?: @"";
            NSDictionary *kept = feedDict;
            if ([failedFeeds containsObject:url]) {
                for (id old in [cachedDict[@"feeds"] isKindOfClass:NSArray.class]
                         ? cachedDict[@"feeds"] : @[]) {
                    if ([old isKindOfClass:NSDictionary.class] &&
                        [[self stringValue:old[@"url"]] isEqualToString:url] &&
                        [old[@"apps"] count] > 0) { kept = old; break; }
                }
            }
            [mergedFeeds addObject:kept];
        }
        NSDictionary *merged = @{@"repoApps": mergedRepoApps,
                                 @"feeds": mergedFeeds};
        NSDate *stale = [NSDate dateWithTimeIntervalSinceNow:
            -(ABLocalSourceFreshInterval + 60)];
        [self writeCacheDict:merged generation:generation staleDate:stale
                  completion:deliverFresh];
        }];
    });
}

@end
