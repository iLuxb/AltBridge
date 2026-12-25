#import "ABStore.h"
#import <Security/Security.h>

static NSString *const kKeychainService = @"app.altbridge.client";
static NSString *const kTokenAccount = @"github-token";
static NSString *const kPublishTokenAccount = @"publish-token";

@interface ABStore ()
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *feedRemarks;
@end

@implementation ABStore

/// 已知旧名别名（作者改过两次 GitHub 用户名）：本地名单里残留的
/// issuperman/altbridge、isupxb/altbridge 启动读名单时自动迁移到现名，
/// 免得每次刷新/发布都拿旧名请求（限额时先失败、整页报错）。
+ (NSString *)migratedAliasString:(NSString *)value {
    if (![value isKindOfClass:NSString.class]) return value;
    NSString *result = value;
    for (NSString *old in @[@"issuperman/altbridge", @"isupxb/altbridge",
                            @"iluxb/altbridge"]) {
        NSRange range;
        while ((range = [result rangeOfString:old
            options:NSCaseInsensitiveSearch]).location != NSNotFound) {
            result = [result stringByReplacingCharactersInRange:range
                                                     withString:@"iluxb/alxa"];
        }
    }
    return result;
}

/// 递归迁移字典/数组里的旧名子串（精选快照的 sourceURL/BundleID 等）
+ (id)migratedAliasObject:(id)value {
    if ([value isKindOfClass:NSString.class])
        return [self migratedAliasString:value];
    if ([value isKindOfClass:NSArray.class]) {
        NSMutableArray *out = [NSMutableArray array];
        for (id item in (NSArray *)value) [out addObject:[self migratedAliasObject:item]];
        return out;
    }
    if ([value isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        for (id key in (NSDictionary *)value)
            out[key] = [self migratedAliasObject:value[key]];
        return out;
    }
    return value;
}

+ (instancetype)shared {
    static ABStore *store;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ store = [ABStore new]; });
    return store;
}

#pragma mark - 归一化

+ (NSString *)normalizedRepo:(NSString *)repo {
    if (![repo isKindOfClass:NSString.class]) return nil;
    NSString *value = [repo stringByTrimmingCharactersInSet:
                       NSCharacterSet.whitespaceAndNewlineCharacterSet];
    while ([value hasSuffix:@"/"])
        value = [value substringToIndex:value.length - 1];
    value = [value stringByTrimmingCharactersInSet:
             NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    value = [self migratedAliasString:value];
    // 格式不对也原样（小写）返回，避免旧数据被 getter 静默删掉；空才返回 nil
    return value.length > 0 ? value : nil;
}

+ (NSString *)assetPatternForKey:(NSString *)key {
    if (key.length == 0) return nil;
    NSDictionary *all = [NSUserDefaults.standardUserDefaults
        dictionaryForKey:@"ab.assetPatterns"];
    id value = all[key.lowercaseString];
    return [value isKindOfClass:NSString.class] && [value length] > 0
        ? value : nil;
}
+ (void)setAssetPattern:(NSString *)pattern forKey:(NSString *)key {
    if (key.length == 0) return;
    NSMutableDictionary *all = [[NSUserDefaults.standardUserDefaults
        dictionaryForKey:@"ab.assetPatterns"] mutableCopy]
        ?: [NSMutableDictionary dictionary];
    if (pattern.length > 0) all[key.lowercaseString] = pattern;
    else [all removeObjectForKey:key.lowercaseString];
    [NSUserDefaults.standardUserDefaults setObject:all
                                            forKey:@"ab.assetPatterns"];
}
+ (NSString *)derivedAssetPatternForName:(NSString *)name {
    NSMutableString *out = [NSMutableString string];
    BOOL inDigits = NO;
    for (NSUInteger i = 0; i < name.length; i++) {
        unichar c = [name characterAtIndex:i];
        if (c >= '0' && c <= '9') {
            if (!inDigits) [out appendString:@"*"];
            inDigits = YES;
        } else {
            [out appendFormat:@"%C", c];
            inDigits = NO;
        }
    }
    return out;
}
+ (BOOL)assetPattern:(NSString *)pattern matchesName:(NSString *)name {
    if (pattern.length == 0 || name.length == 0) return NO;
    NSPredicate *pred = [NSPredicate predicateWithFormat:@"SELF LIKE[c] %@", pattern];
    return [pred evaluateWithObject:name];
}

+ (NSString *)normalizedFeedURL:(NSString *)url {
    if (![url isKindOfClass:NSString.class]) return nil;
    NSString *value = [url stringByTrimmingCharactersInSet:
                       NSCharacterSet.whitespaceAndNewlineCharacterSet];
    value = [self migratedAliasString:value]; // 旧名官方源地址一并迁移
    if (value.length == 0) return nil;
    NSURLComponents *components =
        [NSURLComponents componentsWithString:value];
    NSString *scheme = components.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] &&
        ![scheme isEqualToString:@"https"])
        return nil;
    if (components.host.length == 0) return nil;
    components.scheme = scheme;
    components.host = components.host.lowercaseString;
    NSInteger port = components.port.integerValue;
    if (([scheme isEqualToString:@"http"] && port == 80) ||
        ([scheme isEqualToString:@"https"] && port == 443))
        components.port = nil;
    // 用 percentEncodedPath 改尾斜杠，保留原有百分号编码与 path 大小写
    NSString *path = components.percentEncodedPath ?: @"";
    while ([path hasSuffix:@"/"])
        path = [path substringToIndex:path.length - 1];
    components.percentEncodedPath = path;
    components.fragment = nil; // fragment 不参与拉取，留着只会造成重复订阅
    // query 原样保留（percentEncodedQuery 不动）
    return components.URL.absoluteString;
}

/// 归一化 + 去重（保持首次出现顺序）；归一化为 nil 的项丢弃
+ (NSArray<NSString *> *)normalizedList:(NSArray *)list
                                   feed:(BOOL)feed {
    if (![list isKindOfClass:NSArray.class]) return @[]; // NSNull/字典等降级为空
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in list ?: @[]) {
        NSString *normalized = feed ? [self normalizedFeedURL:item]
                                    : [self normalizedRepo:item];
        if (normalized.length == 0 || [seen containsObject:normalized])
            continue;
        [seen addObject:normalized];
        [result addObject:normalized];
    }
    return result;
}

- (NSArray<NSString *> *)storedListForKey:(NSString *)key feed:(BOOL)feed {
    NSArray *stored =
        [NSUserDefaults.standardUserDefaults arrayForKey:key] ?: @[];
    NSArray<NSString *> *normalized =
        [ABStore normalizedList:stored feed:feed];
    // 旧数据有大小写/尾斜杠重复时，读取即合并并写回，之后不再重复处理
    if (![normalized isEqualToArray:stored])
        [NSUserDefaults.standardUserDefaults setObject:normalized
                                                forKey:key];
    return normalized;
}

- (NSArray<NSString *> *)localRepos {
    return [self storedListForKey:@"ab.localRepos" feed:NO];
}
- (void)setLocalRepos:(NSArray<NSString *> *)localRepos {
    [NSUserDefaults.standardUserDefaults
        setObject:[ABStore normalizedList:localRepos feed:NO]
           forKey:@"ab.localRepos"];
    [self pruneSourceHealth];
}
- (NSArray<NSString *> *)localFeeds {
    return [self storedListForKey:@"ab.localFeeds" feed:YES];
}
- (void)setLocalFeeds:(NSArray<NSString *> *)localFeeds {
    [NSUserDefaults.standardUserDefaults
        setObject:[ABStore normalizedList:localFeeds feed:YES]
           forKey:@"ab.localFeeds"];
    // 取消订阅的源同步清掉停用标记，重新订阅时默认启用
    NSSet *current = [NSSet setWithArray:self.localFeeds];
    NSMutableArray *disabled = [NSMutableArray array];
    for (NSString *feed in self.disabledFeeds)
        if ([current containsObject:feed]) [disabled addObject:feed];
    if (disabled.count != self.disabledFeeds.count)
        self.disabledFeeds = disabled;
    // 取消订阅的源同步清备注，重新订阅显示原名
    NSMutableDictionary *remarks = [self.feedRemarks mutableCopy];
    for (NSString *feed in [remarks.allKeys copy])
        if (![current containsObject:feed]) [remarks removeObjectForKey:feed];
    if (remarks.count != self.feedRemarks.count) self.feedRemarks = remarks;
    [self pruneSourceHealth];
}
- (NSArray<NSString *> *)disabledFeeds {
    return [self storedListForKey:@"ab.disabledFeeds" feed:YES];
}
- (void)setDisabledFeeds:(NSArray<NSString *> *)disabledFeeds {
    [NSUserDefaults.standardUserDefaults
        setObject:[ABStore normalizedList:disabledFeeds feed:YES]
           forKey:@"ab.disabledFeeds"];
}
- (BOOL)isFeedDisabled:(NSString *)feed {
    NSString *normalized = [ABStore normalizedFeedURL:feed];
    return normalized.length > 0 &&
        [self.disabledFeeds containsObject:normalized];
}
- (void)setFeed:(NSString *)feed disabled:(BOOL)disabled {
    NSString *normalized = [ABStore normalizedFeedURL:feed];
    if (normalized.length == 0) return;
    NSMutableArray *list = [self.disabledFeeds mutableCopy];
    if (disabled) {
        if (![list containsObject:normalized]) [list addObject:normalized];
    } else {
        [list removeObject:normalized];
    }
    self.disabledFeeds = list;
}

#pragma mark - 订阅源备注名

- (NSDictionary<NSString *, NSString *> *)feedRemarks {
    id stored = [NSUserDefaults.standardUserDefaults
        dictionaryForKey:@"ab.feedRemarks"];
    if (![stored isKindOfClass:NSDictionary.class]) return @{};
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (id key in (NSDictionary *)stored) {
        NSString *feed = [ABStore normalizedFeedURL:key];
        NSString *remark = [stored[key] isKindOfClass:NSString.class]
            ? [stored[key] stringByTrimmingCharactersInSet:
                  NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
        if (feed.length > 0 && remark.length > 0) result[feed] = remark;
    }
    return result;
}
- (void)setFeedRemarks:(NSDictionary<NSString *, NSString *> *)remarks {
    [NSUserDefaults.standardUserDefaults setObject:remarks ?: @{}
                                            forKey:@"ab.feedRemarks"];
}
- (NSString *)remarkForFeed:(NSString *)feed {
    NSString *normalized = [ABStore normalizedFeedURL:feed];
    return normalized.length > 0 ? self.feedRemarks[normalized] : nil;
}
- (void)setRemark:(NSString *)remark forFeed:(NSString *)feed {
    NSString *normalized = [ABStore normalizedFeedURL:feed];
    if (normalized.length == 0) return;
    NSString *trimmed = [remark stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableDictionary *remarks = [self.feedRemarks mutableCopy];
    if (trimmed.length > 0) remarks[normalized] = trimmed;
    else [remarks removeObjectForKey:normalized];
    self.feedRemarks = remarks;
}
- (NSString *)displayNameForFeed:(NSString *)feed
                    originalName:(NSString *)originalName {
    return [self remarkForFeed:feed] ?: originalName;
}

#pragma mark - 源健康记录

static NSString *const kSourceHealthKey = @"ab.sourceHealth.v1";

/// 健康记录字段类型防御：时间戳/应用数只认 NSNumber，失败原因只认非空字符串
+ (NSDictionary *)sanitizedHealthRecord:(id)value {
    if (![value isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *record = [NSMutableDictionary dictionary];
    for (NSString *field in @[@"attemptAt", @"successAt", @"appCount"]) {
        if ([value[field] isKindOfClass:NSNumber.class])
            record[field] = value[field];
    }
    NSString *failure = [value[@"failure"] isKindOfClass:NSString.class]
        ? [value[@"failure"] stringByTrimmingCharactersInSet:
              NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
    if (failure.length > 0) record[@"failure"] = failure;
    return record.count > 0 ? record : nil;
}

- (NSDictionary<NSString *, NSDictionary *> *)sourceHealth {
    id stored = [NSUserDefaults.standardUserDefaults
        dictionaryForKey:kSourceHealthKey];
    if (![stored isKindOfClass:NSDictionary.class]) return @{};
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (id key in (NSDictionary *)stored) {
        if (![key isKindOfClass:NSString.class]) continue;
        NSDictionary *record = [ABStore sanitizedHealthRecord:stored[key]];
        if (record) result[key] = record;
    }
    return result;
}

- (NSDictionary *)healthForFeed:(NSString *)feed {
    NSString *normalized = [ABStore normalizedFeedURL:feed];
    return normalized.length > 0
        ? self.sourceHealth[[@"feed:" stringByAppendingString:normalized]]
        : nil;
}

- (NSDictionary *)healthForRepo:(NSString *)repo {
    NSString *normalized = [ABStore normalizedRepo:repo];
    return normalized.length > 0
        ? self.sourceHealth[[@"repo:" stringByAppendingString:normalized]]
        : nil;
}

/// 名单变更后清掉已删源/仓库的健康记录（重新添加不残留旧坏源标记）
- (void)pruneSourceHealth {
    NSDictionary *health = self.sourceHealth;
    if (health.count == 0) return;
    NSMutableSet<NSString *> *valid = [NSMutableSet set];
    for (NSString *feed in self.localFeeds)
        [valid addObject:[@"feed:" stringByAppendingString:feed]];
    for (NSString *repo in self.localRepos)
        [valid addObject:[@"repo:" stringByAppendingString:repo]];
    NSMutableDictionary *kept = [NSMutableDictionary dictionary];
    for (NSString *key in health)
        if ([valid containsObject:key]) kept[key] = health[key];
    if (kept.count != health.count)
        [NSUserDefaults.standardUserDefaults setObject:kept
                                                forKey:kSourceHealthKey];
}

- (void)updateSourceHealth:(NSDictionary<NSString *, NSDictionary *> *)updates {
    if (updates.count == 0) return;
    // 只记录当前名单内的源：刷新途中被删的源不把记录写回来
    NSMutableSet<NSString *> *valid = [NSMutableSet set];
    for (NSString *feed in self.localFeeds)
        [valid addObject:[@"feed:" stringByAppendingString:feed]];
    for (NSString *repo in self.localRepos)
        [valid addObject:[@"repo:" stringByAppendingString:repo]];
    NSMutableDictionary *health = [self.sourceHealth mutableCopy];
    BOOL changed = NO;
    for (NSString *key in updates) {
        if (![valid containsObject:key]) continue;
        NSDictionary *update = updates[key];
        if (![update isKindOfClass:NSDictionary.class]) continue;
        NSMutableDictionary *record =
            [health[key] mutableCopy] ?: [NSMutableDictionary dictionary];
        // attemptAt 只进不退：旧一轮刷新晚回来不覆盖新记录
        NSNumber *attempt = [update[@"attemptAt"] isKindOfClass:NSNumber.class]
            ? update[@"attemptAt"] : nil;
        NSNumber *oldAttempt = record[@"attemptAt"];
        if (attempt && oldAttempt &&
            attempt.doubleValue < oldAttempt.doubleValue)
            continue;
        if (attempt) record[@"attemptAt"] = attempt;
        if ([update[@"successAt"] isKindOfClass:NSNumber.class])
            record[@"successAt"] = update[@"successAt"];
        if ([update[@"appCount"] isKindOfClass:NSNumber.class])
            record[@"appCount"] = update[@"appCount"];
        id failure = update[@"failure"];
        if (failure == NSNull.null) {
            [record removeObjectForKey:@"failure"];
        } else if ([failure isKindOfClass:NSString.class] &&
                   [failure length] > 0) {
            record[@"failure"] = failure;
        }
        NSDictionary *sanitized = [ABStore sanitizedHealthRecord:record];
        if (sanitized && ![sanitized isEqualToDictionary:health[key] ?: @{}]) {
            health[key] = sanitized;
            changed = YES;
        }
    }
    if (changed)
        [NSUserDefaults.standardUserDefaults setObject:health
                                                forKey:kSourceHealthKey];
}
#pragma mark - 精选引用

static NSString *const kCuratedRefsKey = @"ab.curatedRefs";

/// 精选引用归一化：feedURL 归一化、identity 小写、字段类型防御、去重保序
+ (NSArray<NSDictionary *> *)normalizedCuratedRefs:(NSArray *)list {
    if (![list isKindOfClass:NSArray.class]) return @[];
    NSMutableArray<NSDictionary *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in list) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *feedURL = [self normalizedFeedURL:item[@"feedURL"]];
        NSString *identity = [item[@"identity"] isKindOfClass:NSString.class]
            ? [self migratedAliasString:[item[@"identity"]
                  stringByTrimmingCharactersInSet:
                  NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString]
            : @"";
        if (feedURL.length == 0 || identity.length == 0) continue;
        NSString *key = [NSString stringWithFormat:@"%@\n%@", feedURL, identity];
        if ([seen containsObject:key]) continue;
        [seen addObject:key];
        NSMutableDictionary *ref = [@{@"feedURL": feedURL,
                                      @"identity": identity} mutableCopy];
        for (NSString *field in @[@"name", @"feedName"]) {
            if ([item[field] isKindOfClass:NSString.class] &&
                [item[field] length] > 0)
                ref[field] = item[field];
        }
        if ([item[@"snapshot"] isKindOfClass:NSDictionary.class])
            ref[@"snapshot"] = [self migratedAliasObject:item[@"snapshot"]];
        [result addObject:ref];
    }
    return result;
}

- (NSArray<NSDictionary *> *)curatedRefs {
    NSArray *stored =
        [NSUserDefaults.standardUserDefaults arrayForKey:kCuratedRefsKey] ?: @[];
    NSArray<NSDictionary *> *normalized =
        [ABStore normalizedCuratedRefs:stored];
    if (![normalized isEqualToArray:stored])
        [NSUserDefaults.standardUserDefaults setObject:normalized
                                                forKey:kCuratedRefsKey];
    return normalized;
}
- (void)setCuratedRefs:(NSArray<NSDictionary *> *)curatedRefs {
    [NSUserDefaults.standardUserDefaults
        setObject:[ABStore normalizedCuratedRefs:curatedRefs]
           forKey:kCuratedRefsKey];
}

- (nullable NSDictionary *)curatedRefForIdentity:(NSString *)identity
                                         feedURL:(NSString *)feedURL {
    NSString *normalizedFeed = [ABStore normalizedFeedURL:feedURL];
    if (normalizedFeed.length == 0 || identity.length == 0) return nil;
    for (NSDictionary *ref in self.curatedRefs) {
        if ([ref[@"feedURL"] isEqualToString:normalizedFeed] &&
            [ref[@"identity"] isEqualToString:identity.lowercaseString])
            return ref;
    }
    return nil;
}

- (BOOL)isCuratedApp:(ABSourceApp *)app feedURL:(NSString *)feedURL {
    if (!app) return NO;
    NSString *url = feedURL.length > 0 ? feedURL
        : (app.isCurated ? app.curatedFeedURL : app.feedURL);
    return [self curatedRefForIdentity:app.curatedIdentity
                               feedURL:url] != nil;
}

- (BOOL)addCuratedApp:(ABSourceApp *)app
              feedURL:(NSString *)feedURL
             feedName:(NSString *)feedName {
    NSString *normalizedFeed = [ABStore normalizedFeedURL:feedURL];
    if (!app || normalizedFeed.length == 0) return NO;
    if ([self curatedRefForIdentity:app.curatedIdentity
                            feedURL:normalizedFeed])
        return NO;
    NSMutableDictionary *ref = [@{
        @"feedURL": normalizedFeed,
        @"identity": app.curatedIdentity,
        @"name": app.name ?: @"",
        @"snapshot": [app dictionaryRepresentation],
    } mutableCopy];
    if (feedName.length > 0) ref[@"feedName"] = feedName;
    self.curatedRefs = [self.curatedRefs arrayByAddingObject:ref];
    return YES;
}

- (BOOL)removeCuratedRef:(NSDictionary *)ref {
    NSString *feedURL = [ABStore normalizedFeedURL:ref[@"feedURL"]];
    NSString *identity = [ref[@"identity"] isKindOfClass:NSString.class]
        ? [ref[@"identity"] lowercaseString] : @"";
    if (feedURL.length == 0 || identity.length == 0) return NO;
    NSMutableArray<NSDictionary *> *refs = [self.curatedRefs mutableCopy];
    NSUInteger before = refs.count;
    [refs filterUsingPredicate:[NSPredicate predicateWithBlock:
        ^BOOL(NSDictionary *item, NSDictionary *bindings) {
            return !([item[@"feedURL"] isEqualToString:feedURL] &&
                     [item[@"identity"] isEqualToString:identity]);
        }]];
    if (refs.count == before) return NO;
    self.curatedRefs = refs;
    return YES;
}

- (BOOL)removeCuratedApp:(ABSourceApp *)app feedURL:(NSString *)feedURL {
    if (!app) return NO;
    NSString *url = feedURL.length > 0 ? feedURL
        : (app.isCurated ? app.curatedFeedURL : app.feedURL);
    return [self removeCuratedRef:@{@"feedURL": url ?: @"",
                                    @"identity": app.curatedIdentity}];
}

- (void)noteRepoRenamedFrom:(NSString *)oldRepo to:(NSString *)newRepo {
    NSString *oldNorm = [ABStore normalizedRepo:oldRepo];
    NSString *newNorm = [ABStore normalizedRepo:newRepo];
    if (oldNorm.length == 0 || newNorm.length == 0 ||
        [oldNorm isEqualToString:newNorm]) return;
    // 健康记录跟随改名搬家，不因 setter 清理丢失同步历史
    NSDictionary *oldHealth = [self healthForRepo:oldNorm];
    if (oldHealth && ![self healthForRepo:newNorm]) {
        NSMutableDictionary *health = [self.sourceHealth mutableCopy];
        health[[@"repo:" stringByAppendingString:newNorm]] = oldHealth;
        [health removeObjectForKey:
            [@"repo:" stringByAppendingString:oldNorm]];
        [NSUserDefaults.standardUserDefaults setObject:health
                                                forKey:kSourceHealthKey];
    }
    NSArray<NSString *> *repos = self.localRepos;
    if ([repos containsObject:oldNorm]) {
        NSMutableArray<NSString *> *updated = [NSMutableArray array];
        for (NSString *repo in repos)
            [updated addObject:[repo isEqualToString:oldNorm] ? newNorm : repo];
        self.localRepos = updated; // setter 归一化去重（新旧并存时合并）
    }
    // 精选引用 identity/快照里的旧仓库标识同步换新
    NSMutableArray<NSDictionary *> *refs = [NSMutableArray array];
    BOOL refsChanged = NO;
    for (NSDictionary *ref in self.curatedRefs) {
        NSMutableDictionary *copy = [ref mutableCopy];
        NSString *identity = copy[@"identity"];
        if ([identity containsString:oldNorm]) {
            copy[@"identity"] = [identity stringByReplacingOccurrencesOfString:oldNorm
                                                                     withString:newNorm];
            refsChanged = YES;
        }
        if ([copy[@"snapshot"] isKindOfClass:NSDictionary.class]) {
            NSString *json = [[NSString alloc] initWithData:
                [NSJSONSerialization dataWithJSONObject:copy[@"snapshot"]
                    options:0 error:nil] ?: [NSData data]
                encoding:NSUTF8StringEncoding] ?: @"";
            if ([json.lowercaseString containsString:oldNorm]) {
                // 快照字段多为 URL/标识，按大小写不敏感替换旧 owner/repo
                NSMutableDictionary *snap = [copy[@"snapshot"] mutableCopy];
                for (NSString *field in @[@"bundleIdentifier", @"sourceURL",
                                          @"developerName", @"iconURL"]) {
                    NSString *v = snap[field];
                    if (![v isKindOfClass:NSString.class]) continue;
                    NSRange r = [v rangeOfString:oldNorm
                                         options:NSCaseInsensitiveSearch];
                    while (r.location != NSNotFound) {
                        v = [v stringByReplacingCharactersInRange:r
                                                       withString:newNorm];
                        r = [v rangeOfString:oldNorm
                                     options:NSCaseInsensitiveSearch];
                    }
                    snap[field] = v;
                }
                copy[@"snapshot"] = snap;
                refsChanged = YES;
            }
        }
        [refs addObject:copy];
    }
    if (refsChanged) self.curatedRefs = refs;
}

- (NSString *)tokenForAccount:(NSString *)account {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: account,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status != errSecSuccess || !result) {
        if (result) CFRelease(result);
        return nil;
    }
    NSData *data = (__bridge_transfer NSData *)result;
    if (![data isKindOfClass:NSData.class]) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

/// 保存/清除 Token。先 SecItemUpdate、不存在再 SecItemAdd，成功才算完成，
/// 不再先删后加——写失败时旧值保持不变。清除时本就不存在也算成功。
- (BOOL)saveToken:(NSString *)token account:(NSString *)account {
    if (token && ![token isKindOfClass:NSString.class]) return NO;
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: account,
    };
    if (token.length == 0) {
        OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
        return status == errSecSuccess || status == errSecItemNotFound;
    }
    NSData *data = [token dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return NO;
    NSDictionary *update = @{(__bridge id)kSecValueData: data};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query,
                                    (__bridge CFDictionaryRef)update);
    if (status == errSecSuccess) return YES;
    if (status != errSecItemNotFound) return NO;
    NSMutableDictionary *item = [query mutableCopy];
    item[(__bridge id)kSecValueData] = data;
    item[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    if (status == errSecSuccess) return YES;
    if (status == errSecDuplicateItem) {
        // 并发下刚被别处写入，改走更新
        return SecItemUpdate((__bridge CFDictionaryRef)query,
                             (__bridge CFDictionaryRef)update) == errSecSuccess;
    }
    return NO;
}

- (NSString *)githubToken {
    return [self tokenForAccount:kTokenAccount];
}
- (BOOL)saveGithubToken:(NSString *)token {
    return [self saveToken:token account:kTokenAccount];
}
- (void)setGithubToken:(NSString *)githubToken {
    [self saveGithubToken:githubToken];
}

- (NSString *)publishToken {
    return [self tokenForAccount:kPublishTokenAccount];
}
- (BOOL)savePublishToken:(NSString *)token {
    return [self saveToken:token account:kPublishTokenAccount];
}
- (void)setPublishToken:(NSString *)publishToken {
    [self savePublishToken:publishToken];
}

@end
