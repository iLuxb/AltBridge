#import "ABInbound.h"
#import "ABStore.h"
#import "ABLocalSource.h"
#import "ABComponents.h"
#import <UserNotifications/UserNotifications.h>

static NSString *const kTrackedIPAs = @"ab.trackedIPAs";
static NSDate *sLastTrackedCheck;

typedef NS_ENUM(NSInteger, ABInboundKind) {
    ABInboundKindUnknown, ABInboundKindRepo, ABInboundKindFeed,
    ABInboundKindIPA, ABInboundKindWebpage,
};

@implementation ABInbound

#pragma mark - 分类与解包

/// 包装链接解包：alxa://add?url=、altstore://source?url=、
/// sidestore://source?url=、feather://install?url= 等，取 url/source
/// 查询参数递归解包（最多 3 层，防循环）。
+ (NSString *)unwrap:(NSString *)input depth:(NSInteger)depth {
    NSString *value = [input stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (depth > 3) return value;
    NSURLComponents *c = [NSURLComponents componentsWithString:value];
    NSString *scheme = c.scheme.lowercaseString;
    if ([@[@"alxa", @"altbridge", @"altstore", @"sidestore", @"feather"]
            containsObject:scheme ?: @""]) {
        for (NSURLQueryItem *item in c.queryItems ?: @[]) {
            if ([@[@"url", @"source", @"repo"] containsObject:item.name.lowercaseString]
                && item.value.length > 0) {
                return [self unwrap:item.value depth:depth + 1];
            }
        }
        // alxa://add/github.com/owner/repo 形态：host+path 拼回
        if (c.host.length > 0 && ![c.host isEqualToString:@"add"]) {
            return [self unwrap:[NSString stringWithFormat:@"%@%@",
                c.host, c.path ?: @""] depth:depth + 1];
        }
    }
    return value;
}

+ (ABInboundKind)classify:(NSString *)value outValue:(NSString **)out {
    NSString *v = [self unwrap:value depth:0];
    if (v.length == 0) return ABInboundKindUnknown;
    NSURL *url = [NSURL URLWithString:v];
    NSString *scheme = url.scheme.lowercaseString;
    BOOL isHTTP = [@[@"http", @"https"] containsObject:scheme ?: @""];
    NSString *path = url.path.lowercaseString ?: @"";
    if (isHTTP && [path hasSuffix:@".ipa"]) {
        if (out) *out = v;
        return ABInboundKindIPA;
    }
    if (isHTTP && ([url.host.lowercaseString isEqualToString:@"github.com"] ||
                   [url.host.lowercaseString isEqualToString:@"www.github.com"])) {
        NSArray *seg = [url.path componentsSeparatedByString:@"/"];
        NSMutableArray *clean = [NSMutableArray array];
        for (NSString *s in seg) if (s.length) [clean addObject:s];
        if (clean.count >= 2) {
            if (out) *out = [NSString stringWithFormat:@"%@/%@", clean[0], clean[1]];
            return ABInboundKindRepo;
        }
        return ABInboundKindWebpage;
    }
    // 已知 forge / release 形态：codeberg.org 与 /releases 路径的 owner/repo
    if (isHTTP && ![path hasSuffix:@".json"]) {
        NSMutableArray *clean = [NSMutableArray array];
        for (NSString *s in [url.path componentsSeparatedByString:@"/"])
            if (s.length) [clean addObject:s];
        BOOL knownForge = [@[@"codeberg.org", @"gitea.com", @"git.sr.ht"]
            containsObject:url.host.lowercaseString ?: @""];
        BOOL releasePath = clean.count >= 3 &&
            ([[(NSString *)clean[2] lowercaseString] isEqualToString:@"releases"] ||
             [[(NSString *)clean[2] lowercaseString] isEqualToString:@"src"]);
        if ((knownForge && clean.count >= 2) || releasePath) {
            NSString *repo = clean[1];
            if ([repo.lowercaseString hasSuffix:@".git"])
                repo = [repo substringToIndex:repo.length - 4];
            if (out) *out = [NSString stringWithFormat:@"https://%@/%@/%@",
                url.host.lowercaseString, clean[0], repo];
            return ABInboundKindRepo;
        }
    }
    if (isHTTP) {
        // 源地址特征：.json 结尾或已知源域名；其余先当网页嗅探，
        // 嗅探时若内容本身是源 JSON 会再识别。
        static NSSet *feedHosts;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            feedHosts = [NSSet setWithArray:@[@"apps.altstore.io",
                @"apps.sidestore.io", @"repository.apptesters.org",
                @"altstore.oatmealdome.me", @"provenance-emu.com"]];
        });
        if ([path hasSuffix:@".json"] ||
            [feedHosts containsObject:url.host.lowercaseString ?: @""]) {
            if (out) *out = v;
            return ABInboundKindFeed;
        }
        if (out) *out = v;
        return ABInboundKindWebpage;
    }
    // 纯 owner/repo
    if ([v rangeOfString:@" "].location == NSNotFound &&
        [v componentsSeparatedByString:@"/"].count == 2) {
        NSString *repo = [ABStore normalizedRepo:v];
        if (repo && [repo containsString:@"/"]) {
            if (out) *out = repo;
            return ABInboundKindRepo;
        }
    }
    return ABInboundKindUnknown;
}

#pragma mark - 呈现

+ (UIViewController *)topPresenter:(UIViewController *)presenter {
    UIViewController *vc = presenter;
    if (!vc) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:UIWindowScene.class]) {
                vc = ((UIWindowScene *)scene).keyWindow.rootViewController;
                if (vc) break;
            }
        }
    }
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

+ (void)toast:(NSString *)text presenter:(UIViewController *)presenter {
    UIViewController *top = [self topPresenter:presenter];
    if (top.view) [ABToast show:text inView:top.view];
}

+ (BOOL)handleOpenURL:(NSURL *)url fromViewController:(UIViewController *)presenter {
    NSString *scheme = url.scheme.lowercaseString;
    if (![@[@"alxa", @"altbridge", @"altstore", @"sidestore", @"feather"]
            containsObject:scheme ?: @""]) return NO;
    // 等界面就绪再弹确认（冷启动时 root 还没挂好）
    dispatch_async(dispatch_get_main_queue(), ^{
        [self handleInput:url.absoluteString fromViewController:presenter];
    });
    return YES;
}

+ (void)handlePasteboardFromViewController:(UIViewController *)presenter {
    NSString *text = UIPasteboard.generalPasteboard.string;
    if (text.length == 0) {
        [self toast:@"剪贴板里没有链接" presenter:presenter];
        return;
    }
    [self handleInput:text fromViewController:presenter];
}

+ (void)handleInput:(NSString *)input fromViewController:(UIViewController *)presenter {
    // 多行文本里挑第一个像链接的行
    NSString *candidate = input;
    for (NSString *line in [input componentsSeparatedByCharactersInSet:
            NSCharacterSet.newlineCharacterSet]) {
        NSString *t = [line stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceCharacterSet];
        if ([t containsString:@"://"] || [t containsString:@"/"]) {
            candidate = t;
            break;
        }
    }
    NSString *value = nil;
    ABInboundKind kind = [self classify:candidate outValue:&value];
    UIViewController *top = [self topPresenter:presenter];
    if (kind == ABInboundKindUnknown || !top) {
        [self toast:@"认不出这个链接（支持仓库、源、IPA 直链、网页）"
          presenter:presenter];
        return;
    }
    NSString *title, *action;
    switch (kind) {
        case ABInboundKindRepo: title = @"添加仓库到我的源？"; action = @"添加仓库"; break;
        case ABInboundKindFeed: title = @"订阅这个源？"; action = @"订阅源"; break;
        case ABInboundKindIPA: title = @"跟踪这个 IPA 直链？"; action = @"开始跟踪"; break;
        default: title = @"嗅探这个网页？"; action = @"嗅探 IPA 链接"; break;
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:title message:value
        preferredStyle:UIAlertControllerStyleAlert];
    __weak UIViewController *weakTop = top;
    [alert addAction:[UIAlertAction actionWithTitle:action
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
        switch (kind) {
            case ABInboundKindRepo: [self addRepo:value presenter:weakTop]; break;
            case ABInboundKindFeed: [self addFeed:value presenter:weakTop]; break;
            case ABInboundKindIPA: [self trackIPA:value presenter:weakTop]; break;
            default: [self sniffWebpage:value presenter:weakTop]; break;
        }
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:alert animated:YES completion:nil];
}

#pragma mark - 动作

+ (void)addRepo:(NSString *)repo presenter:(UIViewController *)presenter {
    NSString *normalized = [ABStore normalizedRepo:repo];
    if ([ABStore.shared.localRepos containsObject:normalized]) {
        [self toast:@"这个仓库已经在列表里了" presenter:presenter];
        return;
    }
    [ABLocalSource validateRepo:normalized completion:^(NSError *error) {
        if (error) {
            [self toast:[NSString stringWithFormat:@"添加失败：%@",
                error.localizedDescription ?: @"请检查仓库地址和网络"]
              presenter:presenter];
            return;
        }
        NSMutableArray *repos = [ABStore.shared.localRepos mutableCopy];
        if (![repos containsObject:normalized]) {
            [repos addObject:normalized];
            ABStore.shared.localRepos = repos;
            [ABLocalSource invalidateCache];
        }
        [self toast:[NSString stringWithFormat:@"已添加 %@", normalized]
          presenter:presenter];
    }];
}

+ (void)addFeed:(NSString *)feed presenter:(UIViewController *)presenter {
    NSString *normalized = [ABStore normalizedFeedURL:feed];
    if (!normalized) {
        [self toast:@"这不是一个有效的源地址" presenter:presenter];
        return;
    }
    if ([ABStore.shared.localFeeds containsObject:normalized]) {
        [self toast:@"这个源已经订阅了" presenter:presenter];
        return;
    }
    [ABLocalSource validateFeed:normalized
        completion:^(NSString *name, NSInteger count, NSError *error) {
        if (error) {
            [self toast:[NSString stringWithFormat:@"添加失败：%@",
                error.localizedDescription ?: @"请检查源地址和网络"]
              presenter:presenter];
            return;
        }
        NSMutableArray *feeds = [ABStore.shared.localFeeds mutableCopy];
        if (![feeds containsObject:normalized]) {
            [feeds addObject:normalized];
            ABStore.shared.localFeeds = feeds;
            [ABLocalSource invalidateCache];
        }
        [self toast:name.length ? [NSString stringWithFormat:
            @"已添加 %@ · %ld 个应用", name, (long)count] : @"源已添加"
          presenter:presenter];
    }];
}

#pragma mark - 单 IPA 直链跟踪

+ (NSMutableArray<NSDictionary *> *)trackedRecords {
    NSArray *raw = [NSUserDefaults.standardUserDefaults arrayForKey:kTrackedIPAs];
    NSMutableArray *out = [NSMutableArray array];
    for (id item in raw ?: @[])
        if ([item isKindOfClass:NSDictionary.class]) [out addObject:item];
    return out;
}

+ (void)saveTrackedRecords:(NSArray<NSDictionary *> *)records {
    [NSUserDefaults.standardUserDefaults setObject:records forKey:kTrackedIPAs];
}

+ (NSString *)nameFromIPAURL:(NSString *)urlString {
    NSString *file = [NSURL URLWithString:urlString].lastPathComponent ?: @"IPA";
    NSString *name = [file stringByDeletingPathExtension];
    name = [name stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    return name.length ? name : @"IPA 直链";
}

+ (void)headIPA:(NSString *)urlString
     completion:(void (^)(NSString *etag, long long size))completion {
    NSMutableURLRequest *req = [NSMutableURLRequest
        requestWithURL:[NSURL URLWithString:urlString]];
    req.HTTPMethod = @"HEAD";
    req.timeoutInterval = 10;
    [[NSURLSession.sharedSession dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
        NSHTTPURLResponse *http = (NSHTTPURLResponse *)resp;
        NSString *etag = http.allHeaderFields[@"ETag"] ?: @"";
        long long size = http.expectedContentLength;
        if (size < 0)
            size = [http.allHeaderFields[@"Content-Length"] longLongValue];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(etag, MAX(size, 0));
        });
    }] resume];
}

+ (void)trackIPA:(NSString *)urlString presenter:(UIViewController *)presenter {
    NSMutableArray *records = [self trackedRecords];
    for (NSDictionary *r in records) {
        if ([r[@"url"] isEqualToString:urlString]) {
            [self toast:@"这个直链已经在跟踪了" presenter:presenter];
            return;
        }
    }
    [self headIPA:urlString completion:^(NSString *etag, long long size) {
        NSMutableArray *list = [self trackedRecords];
        [list addObject:@{@"url": urlString,
            @"name": [self nameFromIPAURL:urlString],
            @"etag": etag ?: @"", @"size": @(size),
            @"addedAt": @([NSDate.date timeIntervalSince1970])}];
        [self saveTrackedRecords:list];
        [ABLocalSource invalidateCache];
        [self toast:@"已开始跟踪，在商店「我的源」里查看" presenter:presenter];
    }];
}

+ (NSArray<ABSourceApp *> *)trackedIPAApps {
    NSMutableArray *apps = [NSMutableArray array];
    for (NSDictionary *r in [self trackedRecords]) {
        NSString *url = r[@"url"];
        if (![url isKindOfClass:NSString.class] || url.length == 0) continue;
        ABSourceApp *app = [ABSourceApp new];
        app.name = [r[@"name"] isKindOfClass:NSString.class]
            ? r[@"name"] : [self nameFromIPAURL:url];
        app.bundleIdentifier = [NSString stringWithFormat:@"local.ipa/%@",
            ([NSURL URLWithString:url].host ?: @"direct")];
        app.subtitle = @"IPA 直链跟踪";
        app.localizedDescription = [NSString stringWithFormat:
            @"单 IPA 直链跟踪，文件变化（ETag/大小）时提示更新。\n%@", url];
        app.sourceURL = url;
        app.origin = ABAppOriginSelfBuilt;
        ABAppVersion *v = [ABAppVersion new];
        double added = [r[@"addedAt"] doubleValue];
        double changed = [r[@"changedAt"] doubleValue];
        NSDate *date = [NSDate dateWithTimeIntervalSince1970:
            changed > 0 ? changed : added];
        v.version = [self versionFromName:app.name] ?: [self dateVersion:date];
        v.date = date;
        v.downloadURL = url;
        v.size = [r[@"size"] longLongValue];
        app.versions = @[v];
        [apps addObject:app];
    }
    return apps;
}

+ (NSString *)versionFromName:(NSString *)name {
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:@"[vV]?(\\d+\\.\\d+(?:\\.\\d+)?)"
        options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:name ?: @""
        options:0 range:NSMakeRange(0, name.length)];
    return m ? [name substringWithRange:[m rangeAtIndex:1]] : nil;
}

+ (NSString *)dateVersion:(NSDate *)date {
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy.MM.dd";
    return [f stringFromDate:date ?: NSDate.date];
}

+ (void)checkTrackedIPAsIfNeeded {
    NSArray *records = [self trackedRecords];
    if (records.count == 0) return;
    if (sLastTrackedCheck &&
        [NSDate.date timeIntervalSinceDate:sLastTrackedCheck] < 900) return;
    sLastTrackedCheck = NSDate.date;
    for (NSDictionary *record in records) {
        NSString *url = record[@"url"];
        [self headIPA:url completion:^(NSString *etag, long long size) {
            NSString *oldEtag = record[@"etag"] ?: @"";
            long long oldSize = [record[@"size"] longLongValue];
            BOOL changed = (etag.length && oldEtag.length &&
                            ![etag isEqualToString:oldEtag]) ||
                           (size > 0 && oldSize > 0 && size != oldSize);
            NSMutableArray *list = [self trackedRecords];
            for (NSUInteger i = 0; i < list.count; i++) {
                if (![list[i][@"url"] isEqualToString:url]) continue;
                NSMutableDictionary *r = [list[i] mutableCopy];
                if (etag.length) r[@"etag"] = etag;
                if (size > 0) r[@"size"] = @(size);
                if (changed)
                    r[@"changedAt"] = @([NSDate.date timeIntervalSince1970]);
                list[i] = r;
            }
            [self saveTrackedRecords:list];
            if (changed) {
                [ABLocalSource invalidateCache];
                [self notifyTrackedChanged:record[@"name"] ?: url];
            }
        }];
    }
}

+ (void)notifyTrackedChanged:(NSString *)name {
    UNUserNotificationCenter *center =
        UNUserNotificationCenter.currentNotificationCenter;
    [center getNotificationSettingsWithCompletionHandler:
        ^(UNNotificationSettings *settings) {
        if (settings.authorizationStatus != UNAuthorizationStatusAuthorized)
            return;
        UNMutableNotificationContent *content =
            [UNMutableNotificationContent new];
        content.title = @"IPA 直链有更新";
        content.body = [NSString stringWithFormat:
            @"%@ 的文件已变化，可在商店获取新版", name];
        UNNotificationRequest *req = [UNNotificationRequest
            requestWithIdentifier:[NSString stringWithFormat:@"ab.ipa.%@",
                @([NSDate.date timeIntervalSince1970])]
            content:content trigger:nil];
        [center addNotificationRequest:req withCompletionHandler:nil];
    }];
}

#pragma mark - 网页嗅探

+ (void)sniffWebpage:(NSString *)urlString presenter:(UIViewController *)presenter {
    [self toast:@"正在嗅探网页…" presenter:presenter];
    NSMutableURLRequest *req = [NSMutableURLRequest
        requestWithURL:[NSURL URLWithString:urlString]];
    req.timeoutInterval = 15;
    [req setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)"
        forHTTPHeaderField:@"User-Agent"];
    [[NSURLSession.sharedSession dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
        NSString *html = data ? [[NSString alloc] initWithData:data
            encoding:NSUTF8StringEncoding] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error || html.length == 0) {
                [self toast:@"网页打不开，嗅探失败" presenter:presenter];
                return;
            }
            // 内容本身是源 JSON
            id json = [NSJSONSerialization JSONObjectWithData:data
                options:0 error:nil];
            if ([json isKindOfClass:NSDictionary.class] &&
                [json[@"apps"] isKindOfClass:NSArray.class]) {
                // classify 会当网页，改为直接走订阅确认
                [self confirmFeed:urlString presenter:presenter];
                return;
            }
            NSArray<NSString *> *links =
                [self sniffLinksInHTML:html baseURL:resp.URL];
            if (links.count == 0) {
                [self toast:@"网页里没找到 IPA 或源链接" presenter:presenter];
                return;
            }
            [self presentSniffResults:links presenter:presenter];
        });
    }] resume];
}

+ (void)confirmFeed:(NSString *)urlString presenter:(UIViewController *)presenter {
    UIViewController *top = [self topPresenter:presenter];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"这是源地址，订阅？" message:urlString
        preferredStyle:UIAlertControllerStyleAlert];
    __weak UIViewController *weakTop = top;
    [alert addAction:[UIAlertAction actionWithTitle:@"订阅源"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
        [self addFeed:urlString presenter:weakTop];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:alert animated:YES completion:nil];
}

+ (NSArray<NSString *> *)sniffLinksInHTML:(NSString *)html baseURL:(NSURL *)base {
    NSMutableOrderedSet<NSString *> *found = [NSMutableOrderedSet orderedSet];
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:
            @"https?://[^\\s\"'<>]+?\\.(?:ipa|json)(?:\\?[^\\s\"'<>]*)?"
        options:NSRegularExpressionCaseInsensitive error:nil];
    for (NSTextCheckingResult *m in [re matchesInString:html options:0
            range:NSMakeRange(0, html.length)]) {
        NSString *link = [html substringWithRange:m.range];
        // .json 只收像源的（apps/source 命名），避免收一堆配置
        if ([link.lowercaseString containsString:@".json"] &&
            ![link.lowercaseString containsString:@"app"] &&
            ![link.lowercaseString containsString:@"source"]) continue;
        [found addObject:link];
        if (found.count >= 20) break;
    }
    // 相对链接 href="...ipa"
    NSRegularExpression *rel = [NSRegularExpression
        regularExpressionWithPattern:@"href\\s*=\\s*[\"']([^\"']+\\.ipa[^\"']*)[\"']"
        options:NSRegularExpressionCaseInsensitive error:nil];
    for (NSTextCheckingResult *m in [rel matchesInString:html options:0
            range:NSMakeRange(0, html.length)]) {
        NSString *href = [html substringWithRange:[m rangeAtIndex:1]];
        NSURL *abs = [NSURL URLWithString:href relativeToURL:base];
        if (abs.absoluteString) [found addObject:abs.absoluteString];
        if (found.count >= 20) break;
    }
    return found.array;
}

+ (void)presentSniffResults:(NSArray<NSString *> *)links
                  presenter:(UIViewController *)presenter {
    UIViewController *top = [self topPresenter:presenter];
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:@"嗅探到这些链接"
        message:@"点选后确认添加/跟踪"
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak UIViewController *weakTop = top;
    for (NSString *link in links) {
        NSString *label = [NSURL URLWithString:link].lastPathComponent ?: link;
        if ([link.lowercaseString containsString:@".json"])
            label = [NSString stringWithFormat:@"源 · %@", label];
        [sheet addAction:[UIAlertAction actionWithTitle:label
            style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
            if ([link.lowercaseString containsString:@".json"])
                [self confirmFeed:link presenter:weakTop];
            else
                [self handleInput:link fromViewController:weakTop];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = top.view;
    sheet.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(top.view.bounds),
                   CGRectGetMidY(top.view.bounds), 1, 1);
    [top presentViewController:sheet animated:YES completion:nil];
}

@end
