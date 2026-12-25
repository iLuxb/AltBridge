#import "ABModels.h"
#import "ABTheme.h"

NSString *const ABAltBridgeIconURLString =
    @"https://raw.githubusercontent.com/iLuxb/Alxa/main/client/ios/AltBridge/Assets.xcassets/AppIcon.appiconset/icon-light.png";
NSString *const ABAltBridgeHeaderURLString =
    @"https://raw.githubusercontent.com/iLuxb/Alxa/main/source-header.png";
NSString *const ABAltBridgeOfficialSourceURLString =
    @"https://raw.githubusercontent.com/iLuxb/Alxa/main/source.json";

/// 类型混淆防御：NSNull/数组/字典等一律降级为 nil，不崩
static NSString *ABString(id value) {
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class]) return [(NSNumber *)value stringValue];
    return nil;
}
static NSString *ABTrimmedString(id value) {
    NSString *string = ABString(value);
    string = [string stringByTrimmingCharactersInSet:
              NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return string.length > 0 ? string : nil;
}
static long long ABLongLong(id value) {
    long long result = 0;
    if ([value isKindOfClass:NSNumber.class]) result = [(NSNumber *)value longLongValue];
    else if ([value isKindOfClass:NSString.class]) result = [(NSString *)value longLongValue];
    return MAX(result, 0); // size 等字段负数无意义，钳到 0
}
static BOOL ABBool(id value) {
    if ([value isKindOfClass:NSNumber.class]) return [(NSNumber *)value boolValue];
    if ([value isKindOfClass:NSString.class]) {
        NSString *lower = ABTrimmedString(value).lowercaseString;
        return [lower isEqualToString:@"true"] || [lower isEqualToString:@"yes"] ||
               [lower isEqualToString:@"1"];
    }
    return NO;
}
static double ABDouble(id value) {
    double result = 0;
    if ([value isKindOfClass:NSNumber.class]) result = [(NSNumber *)value doubleValue];
    else if ([value isKindOfClass:NSString.class]) result = [(NSString *)value doubleValue];
    return result > 0 ? result : 0;
}
static NSDictionary *ABDict(id value) {
    return [value isKindOfClass:NSDictionary.class] ? value : @{};
}
/// unknown/none/— 这类占位文本不是真实字段值，展示时按缺失处理
static BOOL ABIsPlaceholderText(NSString *string) {
    NSString *lower = ABTrimmedString(string).lowercaseString;
    if (lower.length == 0) return YES;
    static NSSet<NSString *> *placeholders;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        placeholders = [NSSet setWithObjects:@"unknown", @"none", @"null",
                        @"n/a", @"na", @"-", @"—", @"未知", @"无", nil];
    });
    return [placeholders containsObject:lower];
}
/// 版本号清洗：剥掉非数字前缀。tag 常见形态 v1.2 / ios-v2.6.0 /
/// release-1.2 / ver_1.2 都只留数字段，避免展示成 vios-v2.6.0。
/// 前缀须以字母开头且以 -/_/v 收尾（或就是 v），beta2 这类不误剥。
NSString *ABCleanVersionString(NSString *string) {
    NSString *value = ABTrimmedString(string) ?: @"";
    NSRange digit = [value rangeOfCharacterFromSet:
        NSCharacterSet.decimalDigitCharacterSet];
    if (digit.location == NSNotFound || digit.location == 0) return value;
    NSString *prefix = [value substringToIndex:digit.location];
    NSString *lower = prefix.lowercaseString;
    BOOL looksLikeTagPrefix =
        [lower isEqualToString:@"v"] ||
        [lower hasSuffix:@"-v"] || [lower hasSuffix:@"_v"] ||
        [lower hasSuffix:@"-"] || [lower hasSuffix:@"_"];
    // 前缀只允许字母/数字/-/_，含其他字符说明不是 tag 前缀
    NSCharacterSet *allowed = [NSCharacterSet
        characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"];
    if (!looksLikeTagPrefix ||
        [prefix rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound)
        return value;
    return [value substringFromIndex:digit.location];
}
static NSString *ABStripVersionPrefix(NSString *string) {
    return ABCleanVersionString(string);
}

/// 日期解析：先走 ISO8601（带时区/小数秒），再兼容 date-only 与常见无时区格式。
/// date-only/无时区按本地时区解释，避免显示时差一天；纯数字按 epoch 秒/毫秒。
static NSDate *ABParseDate(id value) {
    if ([value isKindOfClass:NSDate.class]) return value;
    NSString *string = ABTrimmedString(value);
    if (!string) {
        if ([value isKindOfClass:NSNumber.class]) {
            double epoch = [(NSNumber *)value doubleValue];
            if (epoch > 1e12) epoch /= 1000; // 毫秒
            return epoch > 0 ? [NSDate dateWithTimeIntervalSince1970:epoch] : nil;
        }
        return nil;
    }
    NSDate *iso = [ABTheme parseISODate:string];
    if (iso) return iso;
    // 纯数字字符串：epoch 秒（10 位）/毫秒（13 位）
    if ([string rangeOfCharacterFromSet:
            NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound &&
        string.length >= 9) {
        double epoch = string.doubleValue;
        if (epoch > 1e12) epoch /= 1000;
        return [NSDate dateWithTimeIntervalSince1970:epoch];
    }
    static NSArray<NSString *> *formats;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formats = @[@"yyyy-MM-dd", @"yyyy/MM/dd", @"yyyy.MM.dd",
                    @"yyyy-MM-dd HH:mm:ss", @"yyyy-MM-dd HH:mm",
                    @"yyyy/MM/dd HH:mm:ss", @"yyyy/MM/dd HH:mm",
                    @"yyyy-MM-dd'T'HH:mm:ss", @"yyyy-MM-dd'T'HH:mm",
                    @"yyyy-MM-dd'T'HH:mm:ss.SSS",
                    @"yyyy-MM-dd HH:mm:ss Z", @"yyyy-MM-dd HH:mm:ssZ",
                    @"EEE, dd MMM yyyy HH:mm:ss Z",
                    @"EEE, dd MMM yyyy HH:mm:ss 'GMT'"];
    });
    for (NSString *format in formats) {
        NSDateFormatter *formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = format;
        formatter.lenient = NO;
        if ([format hasSuffix:@"'GMT'"])
            formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        NSDate *date = [formatter dateFromString:string];
        if (date) return date;
    }
    return nil;
}

@implementation ABSourceNews
+ (instancetype)newsWithDictionary:(NSDictionary *)dict {
    dict = ABDict(dict);
    NSString *title = ABTrimmedString(dict[@"title"]);
    NSString *caption = ABTrimmedString(dict[@"caption"]);
    if (title.length == 0 && caption.length == 0) return nil;
    ABSourceNews *news = [ABSourceNews new];
    news.title = title ?: caption;
    news.identifier = ABTrimmedString(dict[@"identifier"]);
    news.caption = title.length > 0 ? caption : nil;
    news.date = ABParseDate(dict[@"date"]);
    news.tintColor = ABTrimmedString(dict[@"tintColor"]);
    news.imageURL = ABTrimmedString(dict[@"imageURL"]);
    news.url = ABTrimmedString(dict[@"url"]);
    news.appID = ABTrimmedString(dict[@"appID"]);
    news.notify = ABBool(dict[@"notify"]);
    return news;
}
- (NSString *)dedupeKey {
    if (self.identifier.length > 0) return self.identifier;
    return [NSString stringWithFormat:@"%@|%.0f", self.title ?: @"",
            self.date.timeIntervalSince1970];
}
@end

@implementation ABAppVersion
+ (instancetype)versionWithDictionary:(NSDictionary *)dict {
    dict = ABDict(dict);
    ABAppVersion *version = [ABAppVersion new];
    version.version = ABTrimmedString(dict[@"version"]) ?: @"";
    version.buildVersion = ABTrimmedString(dict[@"buildVersion"]) ?: @"";
    version.date = ABParseDate(dict[@"date"]);
    version.downloadURL = ABTrimmedString(dict[@"downloadURL"]);
    version.size = ABLongLong(dict[@"size"]);
    version.sha256 = ABTrimmedString(dict[@"sha256"]);
    version.marketingVersion = ABTrimmedString(dict[@"marketingVersion"]);
    version.minOSVersion = ABTrimmedString(dict[@"minOSVersion"]);
    version.maxOSVersion = ABTrimmedString(dict[@"maxOSVersion"]);
    version.isBeta = ABBool(dict[@"beta"]) || ABBool(dict[@"prerelease"]) ||
                     ABBool(dict[@"isBeta"]);
    version.localizedDescription = ABTrimmedString(dict[@"localizedDescription"]);
    id rawAssets = dict[@"_assets"] ?: dict[@"assets"];
    if ([rawAssets isKindOfClass:NSArray.class]) {
        NSMutableArray *assets = [NSMutableArray array];
        for (id item in (NSArray *)rawAssets)
            if ([item isKindOfClass:NSDictionary.class]) [assets addObject:item];
        if (assets.count > 0) version.assets = assets;
    }
    return version;
}
- (NSString *)displayVersion {
    NSString *marketing = ABStripVersionPrefix(self.marketingVersion);
    if (marketing.length > 0) return marketing;
    NSString *version = ABStripVersionPrefix(self.version);
    NSString *build = ABStripVersionPrefix(self.buildVersion);
    if (version.length == 0) return build.length > 0 ? build : @"—";
    if (build.length > 0 && ![build isEqualToString:version]) {
        return [NSString stringWithFormat:@"%@ (%@)", version, build];
    }
    return version;
}
+ (NSString *)normalizedOSVersion:(NSString *)rawValue {
    NSString *value = ABTrimmedString(rawValue);
    if (!value) return nil;
    // 反复剥掉「iOS iOS 15.0」「需要 iOS ≥ 15.0 或更高版本」这类
    // 重复前缀/后缀，只留纯数字再校验；剥不干净就按缺失处理，不猜。
    NSArray<NSString *> *prefixes = @[@"需要", @"最低", @"最高支持", @"最高",
                                      @"requires", @"up to",
                                      @"iphone os", @"ios", @">=", @"≥", @">",
                                      @"<=", @"≤", @"<"];
    NSArray<NSString *> *suffixes = @[@"或更高版本", @"或更高", @"or later",
                                      @"or newer", @"以上", @"+",
                                      @"或更低版本", @"或更低", @"or earlier",
                                      @"or older", @"以下"];
    BOOL changed = YES;
    while (changed && value.length > 0) {
        changed = NO;
        value = [value stringByTrimmingCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@" \t:："]];
        for (NSString *prefix in prefixes) {
            if ([value.lowercaseString hasPrefix:prefix]) {
                value = [value substringFromIndex:prefix.length];
                changed = YES;
                break;
            }
        }
        if (changed) continue;
        for (NSString *suffix in suffixes) {
            if ([value.lowercaseString hasSuffix:suffix]) {
                value = [value substringToIndex:value.length - suffix.length];
                changed = YES;
                break;
            }
        }
    }
    value = ABTrimmedString(value);
    if (!value) return nil;
    NSRegularExpression *regex = [NSRegularExpression
        regularExpressionWithPattern:@"^[0-9]+(\\.[0-9]+){0,3}$"
                             options:0 error:nil];
    if ([regex numberOfMatchesInString:value options:0
                                   range:NSMakeRange(0, value.length)] == 0) {
        return nil;
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in [value componentsSeparatedByString:@"."]) {
        [parts addObject:[NSString stringWithFormat:@"%ld", (long)part.integerValue]];
    }
    NSInteger major = parts.firstObject.integerValue;
    if (major <= 0 || major > 99) return nil; // 不是可信的 iOS 版本号
    return [parts componentsJoinedByString:@"."];
}
- (NSString *)normalizedMinOSVersion {
    return [ABAppVersion normalizedOSVersion:self.minOSVersion];
}
- (NSString *)normalizedMaxOSVersion {
    return [ABAppVersion normalizedOSVersion:self.maxOSVersion];
}
- (NSString *)osRequirementText {
    NSString *minOS = self.normalizedMinOSVersion;
    NSString *maxOS = self.normalizedMaxOSVersion;
    if (minOS.length > 0 && maxOS.length > 0)
        return [NSString stringWithFormat:@"需要 iOS %@ – %@，最高支持 iOS %@",
                minOS, maxOS, maxOS];
    if (minOS.length > 0)
        return [NSString stringWithFormat:@"需要 iOS %@ 或更高版本", minOS];
    if (maxOS.length > 0)
        return [NSString stringWithFormat:@"最高支持 iOS %@", maxOS];
    return nil;
}
/// 版本号逐段数值比较（缺段按 0）：a<b 返回 -1，相等 0，a>b 返回 1
+ (NSInteger)compareOSVersion:(NSString *)a to:(NSString *)b {
    NSArray<NSString *> *pa = [a componentsSeparatedByString:@"."];
    NSArray<NSString *> *pb = [b componentsSeparatedByString:@"."];
    NSUInteger count = MAX(pa.count, pb.count);
    for (NSUInteger i = 0; i < count; i++) {
        NSInteger va = i < pa.count ? pa[i].integerValue : 0;
        NSInteger vb = i < pb.count ? pb[i].integerValue : 0;
        if (va != vb) return va < vb ? -1 : 1;
    }
    return 0;
}
- (NSString *)osAvailabilityText {
    NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
    NSString *current = os.patchVersion > 0
        ? [NSString stringWithFormat:@"%ld.%ld.%ld", (long)os.majorVersion,
           (long)os.minorVersion, (long)os.patchVersion]
        : [NSString stringWithFormat:@"%ld.%ld", (long)os.majorVersion,
           (long)os.minorVersion];
    NSString *minOS = self.normalizedMinOSVersion;
    if (minOS.length > 0 &&
        [ABAppVersion compareOSVersion:current to:minOS] < 0)
        return [NSString stringWithFormat:@"需要 iOS %@", minOS];
    NSString *maxOS = self.normalizedMaxOSVersion;
    if (maxOS.length > 0 &&
        [ABAppVersion compareOSVersion:current to:maxOS] > 0)
        return [NSString stringWithFormat:@"最高支持 iOS %@", maxOS];
    return nil;
}
@end

@implementation ABScreenshot
- (double)aspectRatio {
    return self.width > 0 && self.height > 0 ? self.width / self.height : 0;
}
@end

@implementation ABSourceApp
+ (instancetype)appWithDictionary:(NSDictionary *)dict {
    dict = ABDict(dict);
    ABSourceApp *app = [ABSourceApp new];
    app.name = ABTrimmedString(dict[@"name"]) ?: @"未命名应用";
    app.bundleIdentifier = ABTrimmedString(dict[@"bundleIdentifier"]) ?: @"";
    app.developerName = ABTrimmedString(dict[@"developerName"]);
    app.subtitle = ABTrimmedString(dict[@"subtitle"]);
    app.localizedDescription = ABTrimmedString(dict[@"localizedDescription"]);
    app.iconURL = ABTrimmedString(dict[@"iconURL"]);
    app.tintColor = ABTrimmedString(dict[@"tintColor"]);
    app.category = ABTrimmedString(dict[@"category"]);
    app.sourceURL = ABTrimmedString(dict[@"sourceURL"]);
    app.emptyReason = ABTrimmedString(dict[@"_emptyReason"]);
    if ([dict[@"appPermissions"] isKindOfClass:NSDictionary.class])
        app.appPermissions = dict[@"appPermissions"];
    NSMutableArray *versions = [NSMutableArray array];
    if ([dict[@"versions"] isKindOfClass:NSArray.class]) {
        for (id item in (NSArray *)dict[@"versions"]) {
            if ([item isKindOfClass:NSDictionary.class]) {
                [versions addObject:[ABAppVersion versionWithDictionary:item]];
            }
        }
    }
    // 老格式源没有 versions[]，顶层字段就是最新版
    if (versions.count == 0 && ABTrimmedString(dict[@"version"])) {
        ABAppVersion *version = [ABAppVersion new];
        version.version = ABTrimmedString(dict[@"version"]) ?: @"";
        version.buildVersion = ABTrimmedString(dict[@"buildVersion"]) ?: @"";
        version.date = ABParseDate(dict[@"versionDate"] ?: dict[@"date"]);
        version.downloadURL = ABTrimmedString(dict[@"downloadURL"]);
        version.size = ABLongLong(dict[@"size"]);
        version.marketingVersion = ABTrimmedString(dict[@"marketingVersion"]);
        version.minOSVersion = ABTrimmedString(dict[@"minOSVersion"]);
        version.maxOSVersion = ABTrimmedString(dict[@"maxOSVersion"]);
        version.isBeta = ABBool(dict[@"beta"]) || ABBool(dict[@"prerelease"]);
        [versions addObject:version];
    }
    // 尊重源内顺序：订阅源作者把最新版放第一位，不按日期重排
    // （日期可能缺失/是补发旧版，源内顺序才是作者意图）。
    // 本地仓库生成时版本已按 Release 新→旧拼好，保序即新→旧。
    app.versions = versions;
    // 预览图三形态合并：screenshots（字符串数组 / {imageURL,width,height} 数组 /
    // {iphone:[], ipad:[]}）与 screenshotURLs（同形态）合并，按链接去重，
    // 带宽高的条目优先保留尺寸（先到占位、后到带尺寸则补齐）。
    NSMutableArray<ABScreenshot *> *screenshots = [NSMutableArray array];
    NSMutableDictionary<NSString *, ABScreenshot *> *shotByURL =
        [NSMutableDictionary dictionary];
    void (^addShot)(id) = ^(id item) {
        NSString *url = ABTrimmedString(item);
        double width = 0, height = 0;
        if (!url && [item isKindOfClass:NSDictionary.class]) {
            url = ABTrimmedString(item[@"imageURL"]) ?:
                  ABTrimmedString(item[@"url"]);
            width = ABDouble(item[@"width"]);
            height = ABDouble(item[@"height"]);
        }
        if (url.length == 0) return;
        ABScreenshot *existing = shotByURL[url];
        if (existing) {
            if (existing.width <= 0 && width > 0) existing.width = width;
            if (existing.height <= 0 && height > 0) existing.height = height;
            return;
        }
        ABScreenshot *shot = [ABScreenshot new];
        shot.imageURL = url;
        shot.width = width;
        shot.height = height;
        shotByURL[url] = shot;
        [screenshots addObject:shot];
    };
    void (^addShots)(id) = ^(id value) {
        if ([value isKindOfClass:NSArray.class]) {
            for (id item in (NSArray *)value) addShot(item);
        } else if ([value isKindOfClass:NSDictionary.class]) {
            // {iphone:[...], ipad:[...]}：iPhone 在前，iPad 补充去重
            for (NSString *key in @[@"iphone", @"ipad"]) {
                id list = value[key];
                if ([list isKindOfClass:NSArray.class]) {
                    for (id item in (NSArray *)list) addShot(item);
                } else if (list) {
                    addShot(list);
                }
            }
            // 单个 {imageURL,...} 字典也认
            if (value[@"imageURL"] || value[@"url"]) addShot(value);
        } else if (value) {
            addShot(value);
        }
    };
    addShots(dict[@"screenshots"]);
    addShots(dict[@"screenshotURLs"]);
    app.screenshots = screenshots;
    return app;
}
- (NSString *)displayDeveloperName {
    NSString *developer = ABTrimmedString(self.developerName);
    return ABIsPlaceholderText(developer) ? nil : developer;
}
- (BOOL)hasPlaceholderBundleIdentifier {
    NSString *bundleID = ABTrimmedString(self.bundleIdentifier);
    if (!bundleID) return NO;
    // 我的源按仓库生成的 local.owner/repo；含斜杠的任何值都不可能是
    // 真实 Bundle ID（真实 ID 只含字母/数字/连字符/点/下划线）
    return [bundleID.lowercaseString hasPrefix:@"local."] ||
           [bundleID containsString:@"/"];
}
- (NSString *)realBundleIdentifier {
    NSString *bundleID = ABTrimmedString(self.bundleIdentifier);
    if (!bundleID || self.hasPlaceholderBundleIdentifier) return nil;
    NSCharacterSet *allowed = [NSCharacterSet
        characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._"];
    if ([bundleID rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound ||
        [bundleID hasPrefix:@"."] || [bundleID hasSuffix:@"."] ||
        [bundleID containsString:@".."]) {
        return nil;
    }
    return bundleID;
}
- (NSString *)repositoryIdentifier {
    // 1) 占位标识 local.owner/repo 直接取 owner/repo（保留原大小写）
    NSString *bundleID = ABTrimmedString(self.bundleIdentifier) ?: @"";
    if ([bundleID.lowercaseString hasPrefix:@"local."]) {
        NSString *rest = [bundleID substringFromIndex:@"local.".length];
        NSArray<NSString *> *parts = [rest componentsSeparatedByString:@"/"];
        if (parts.count == 2 && ABTrimmedString(parts[0]) &&
            ABTrimmedString(parts[1]) &&
            [rest rangeOfCharacterFromSet:
                NSCharacterSet.whitespaceCharacterSet].location == NSNotFound) {
            return rest;
        }
    }
    // 2) sourceURL 是 GitHub 仓库地址时取 owner/repo（认 www./api. 前缀、
    //    后续路径与 .git 后缀；api 形态跳过 repos 段）
    NSString *sourceURL = ABTrimmedString(self.sourceURL);
    NSURL *url = sourceURL ? [NSURL URLWithString:sourceURL] : nil;
    NSString *host = url.host.lowercaseString ?: @"";
    if (![host isEqualToString:@"github.com"] &&
        ![host isEqualToString:@"www.github.com"] &&
        ![host isEqualToString:@"api.github.com"]) {
        return nil;
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in [url.path componentsSeparatedByString:@"/"]) {
        if (part.length > 0) [parts addObject:part];
    }
    if (parts.count >= 3 && [parts.firstObject isEqualToString:@"repos"]) {
        [parts removeObjectAtIndex:0];
    }
    if (parts.count < 2) return nil;
    NSString *repo = parts[1];
    if ([repo.lowercaseString hasSuffix:@".git"]) {
        repo = [repo substringToIndex:repo.length - 4];
    }
    if (parts[0].length == 0 || repo.length == 0) return nil;
    return [NSString stringWithFormat:@"%@/%@", parts[0], repo];
}
- (NSString *)displayCategory {
    NSString *category = ABTrimmedString(self.category);
    if (!category || ABIsPlaceholderText(category)) return nil;
    static NSDictionary<NSString *, NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @{
            @"developer": @"开发工具", @"developer tools": @"开发工具",
            @"education": @"教育", @"entertainment": @"娱乐",
            @"finance": @"财务", @"games": @"游戏", @"game": @"游戏",
            @"graphics": @"图形与设计", @"graphics & design": @"图形与设计",
            @"health": @"健康健美", @"health & fitness": @"健康健美",
            @"lifestyle": @"生活", @"medical": @"医疗", @"music": @"音乐",
            @"navigation": @"导航", @"news": @"新闻",
            @"photo-video": @"摄影与录像", @"photo": @"摄影与录像", @"photos": @"摄影与录像",
            @"photo & video": @"摄影与录像", @"photography": @"摄影与录像",
            @"productivity": @"效率", @"reference": @"参考",
            @"shopping": @"购物", @"social": @"社交",
            @"social networking": @"社交", @"sports": @"体育",
            @"travel": @"旅游", @"utilities": @"工具", @"utility": @"工具",
            @"weather": @"天气", @"other": @"其他", @"others": @"其他",
            @"books": @"图书", @"business": @"商务",
            @"food & drink": @"美食佳饮", @"kids": @"儿童",
            @"magazines & newspapers": @"报刊杂志", @"stickers": @"贴纸",
        };
    });
    return names[category.lowercaseString] ?: category; // 未知原样显示
}
- (ABAppVersion *)latestVersion {
    // versions 保持源内顺序，第一个即源作者定的最新版
    return self.versions.firstObject;
}
- (NSArray<NSString *> *)screenshotURLs {
    NSMutableArray<NSString *> *urls = [NSMutableArray array];
    for (ABScreenshot *shot in self.screenshots ?: @[]) {
        if (shot.imageURL.length > 0) [urls addObject:shot.imageURL];
    }
    return urls;
}
- (BOOL)isAltBridgeApp {
    if ([self.realBundleIdentifier.lowercaseString
            isEqualToString:@"app.altbridge.client"])
        return YES;
    NSString *repo = self.repositoryIdentifier.lowercaseString;
    return [repo isEqualToString:@"iluxb/alxa"] ||
           [repo isEqualToString:@"iluxb/altbridge"] ||
           [repo isEqualToString:@"issuperman/altbridge"] ||
           [repo isEqualToString:@"isupxb/altbridge"];
}
- (BOOL)hasDeclaredPermissions {
    NSDictionary *permissions = self.appPermissions;
    if (![permissions isKindOfClass:NSDictionary.class]) return NO;
    id entitlements = permissions[@"entitlements"];
    if ([entitlements isKindOfClass:NSArray.class] &&
        [(NSArray *)entitlements count] > 0)
        return YES;
    id privacy = permissions[@"privacy"];
    if ([privacy isKindOfClass:NSDictionary.class] &&
        [(NSDictionary *)privacy count] > 0)
        return YES;
    return NO;
}
- (NSString *)curatedIdentity {
    NSString *real = self.realBundleIdentifier;
    if (real.length > 0) return real.lowercaseString;
    NSString *bundleID = ABTrimmedString(self.bundleIdentifier);
    if (bundleID.length > 0) return bundleID.lowercaseString;
    // 无 Bundle ID：归一化名称兜底（小写、只留字母数字）
    NSMutableString *key = [NSMutableString string];
    NSString *lower = (self.name ?: @"").lowercaseString;
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        if ([NSCharacterSet.alphanumericCharacterSet characterIsMember:c])
            [key appendFormat:@"%C", c];
    }
    return [@"name:" stringByAppendingString:key];
}
- (NSDictionary *)dictionaryRepresentation {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    dict[@"name"] = self.name ?: @"";
    dict[@"bundleIdentifier"] = self.bundleIdentifier ?: @"";
    if (self.developerName.length) dict[@"developerName"] = self.developerName;
    if (self.subtitle.length) dict[@"subtitle"] = self.subtitle;
    if (self.localizedDescription.length)
        dict[@"localizedDescription"] = self.localizedDescription;
    if (self.iconURL.length) dict[@"iconURL"] = self.iconURL;
    if (self.tintColor.length) dict[@"tintColor"] = self.tintColor;
    if (self.category.length) dict[@"category"] = self.category;
    if (self.sourceURL.length) dict[@"sourceURL"] = self.sourceURL;
    if (self.appPermissions) dict[@"appPermissions"] = self.appPermissions;
    NSMutableArray *shotDicts = [NSMutableArray array];
    NSMutableArray *shotURLs = [NSMutableArray array];
    for (ABScreenshot *shot in self.screenshots ?: @[]) {
        if (shot.imageURL.length == 0 ||
            [shotURLs containsObject:shot.imageURL]) continue;
        [shotURLs addObject:shot.imageURL];
        NSMutableDictionary *sd = [@{@"imageURL": shot.imageURL} mutableCopy];
        if (shot.width > 0)
            sd[@"width"] = shot.width == (long long)shot.width
                ? @((long long)shot.width) : @(shot.width);
        if (shot.height > 0)
            sd[@"height"] = shot.height == (long long)shot.height
                ? @((long long)shot.height) : @(shot.height);
        [shotDicts addObject:sd];
    }
    if (shotDicts.count) {
        dict[@"screenshots"] = shotDicts;
        dict[@"screenshotURLs"] = shotURLs;
    }
    NSISO8601DateFormatter *iso = [NSISO8601DateFormatter new];
    NSMutableArray *versions = [NSMutableArray array];
    for (ABAppVersion *v in self.versions ?: @[]) {
        NSMutableDictionary *vd = [NSMutableDictionary dictionary];
        vd[@"version"] = v.version ?: @"";
        if (v.buildVersion.length) vd[@"buildVersion"] = v.buildVersion;
        if (v.marketingVersion.length)
            vd[@"marketingVersion"] = v.marketingVersion;
        if (v.date) vd[@"date"] = [iso stringFromDate:v.date];
        if (v.downloadURL.length) vd[@"downloadURL"] = v.downloadURL;
        if (v.size > 0) vd[@"size"] = @(v.size);
        if (v.sha256.length) vd[@"sha256"] = v.sha256;
        if (v.minOSVersion.length) vd[@"minOSVersion"] = v.minOSVersion;
        if (v.maxOSVersion.length) vd[@"maxOSVersion"] = v.maxOSVersion;
        if (v.isBeta) vd[@"beta"] = @YES;
        if (v.localizedDescription.length)
            vd[@"localizedDescription"] = v.localizedDescription;
        [versions addObject:vd];
    }
    dict[@"versions"] = versions;
    return dict;
}
- (NSString *)publishCategory {
    // AltStore 八值小写枚举；常见类别映射到最接近的一值，未知/缺失归 other，
    // Alxa 本体恒 developer。绝不输出 Developer 这类大写或枚举外的值。
    if (self.isAltBridgeApp) return @"developer";
    NSString *category = ABTrimmedString(self.category).lowercaseString;
    static NSDictionary<NSString *, NSString *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            @"developer": @"developer", @"developer tools": @"developer",
            @"entertainment": @"entertainment", @"music": @"entertainment",
            @"kids": @"entertainment", @"sports": @"entertainment",
            @"games": @"games", @"game": @"games",
            @"lifestyle": @"lifestyle", @"health": @"lifestyle",
            @"health & fitness": @"lifestyle", @"medical": @"lifestyle",
            @"shopping": @"lifestyle", @"travel": @"lifestyle",
            @"food & drink": @"lifestyle",
            @"photo-video": @"photo-video", @"photo": @"photo-video", @"photos": @"photo-video",
            @"photo & video": @"photo-video", @"photography": @"photo-video",
            @"graphics": @"photo-video", @"graphics & design": @"photo-video",
            @"social": @"social", @"social networking": @"social",
            @"utilities": @"utilities", @"utility": @"utilities",
            @"productivity": @"utilities", @"navigation": @"utilities",
            @"weather": @"utilities", @"business": @"utilities",
            @"finance": @"utilities",
            @"other": @"other", @"others": @"other",
            @"education": @"other", @"reference": @"other",
            @"news": @"other", @"books": @"other",
            @"magazines & newspapers": @"other", @"stickers": @"other",
        };
    });
    return map[category] ?: @"other";
}
@end


