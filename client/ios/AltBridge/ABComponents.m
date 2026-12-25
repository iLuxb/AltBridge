#import "ABTheme.h"
#import "ABStore.h"
#import "ABLocalSource.h"
#import "ABMirror.h"
#import "ABUpdateMonitor.h"
#import "ABComponents.h"
#import "ABDiscovery.h"
#import "ABDownloadLibrary.h"
#import "ABMarkdown.h"
#import <SafariServices/SafariServices.h>
#import <objc/runtime.h>

NSString *const ABOfficialSourceURL =
    @"https://raw.githubusercontent.com/iLuxb/Alxa/main/source.json";

@implementation ABAppPresentation

+ (NSString *)displaySubtitleForApp:(ABSourceApp *)app {
    if (![app isKindOfClass:ABSourceApp.class]) return nil;
    NSString *rawSubtitle = [app.subtitle isKindOfClass:NSString.class]
        ? app.subtitle : @"";
    NSString *appName = [app.name isKindOfClass:NSString.class]
        ? [app.name stringByTrimmingCharactersInSet:
              NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
    NSString *subtitle = [rawSubtitle stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // 开发者走模型展示名（去空白、unknown 等占位值按缺失），
    // 与详情「开发者」行同一口径，不会出现一处有、一处是占位值。
    NSString *developer = app.displayDeveloperName ?: @"";
    // 冗余副标题（以应用名开头 / by 作者 / 与开发者或应用名相同，
    // 大小写不敏感）不算功能副标题，回退开发者名；开发者又与应用名
    // 相同则不重复显示。真实副标题原样保留。列表/卡片/详情都走这里。
    NSRange namePrefix = appName.length > 0
        ? [subtitle rangeOfString:appName
                          options:NSCaseInsensitiveSearch | NSAnchoredSearch]
        : NSMakeRange(NSNotFound, 0);
    NSRange byPrefix = [subtitle rangeOfString:@"by "
                                       options:NSCaseInsensitiveSearch | NSAnchoredSearch];
    BOOL redundant = subtitle.length == 0 ||
        namePrefix.location == 0 || byPrefix.location == 0 ||
        (developer.length > 0 &&
         [subtitle caseInsensitiveCompare:developer] == NSOrderedSame) ||
        (appName.length > 0 &&
         [subtitle caseInsensitiveCompare:appName] == NSOrderedSame);
    if (redundant) {
        if (developer.length == 0 ||
            (appName.length > 0 &&
             [developer caseInsensitiveCompare:appName] == NSOrderedSame)) {
            return nil;
        }
        return developer;
    }
    return subtitle;
}

+ (NSString *)relativeDateTextForDate:(NSDate *)date {
    if (!date) return @"—";
    if ([date timeIntervalSinceNow] > 0) {
        return [NSString stringWithFormat:@"即将 · %@", [ABTheme formatDate:date]];
    }
    return [ABTheme formatRelativeDate:date];
}

+ (NSString *)genericOriginTextForApp:(ABSourceApp *)app {
    switch (app.origin) {
        case ABAppOriginSelfBuilt: return @"我的源";
        case ABAppOriginThirdParty: return @"订阅的源";
        default: return nil;
    }
}

/// 旧术语归一：调用方若仍传入旧叫法，展示前一律换成现行术语，
/// 用户可见文案里不出现旧术语。具体源名（如订阅源名称）原样保留。
/// 旧词用 Unicode 转义书写，避免文案检索把匹配器本身误报为残留文案。
+ (nullable NSString *)normalizedSourceName:(nullable NSString *)name {
    if (![name isKindOfClass:NSString.class]) return nil;
    NSString *value = [name stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (value.length == 0) return nil;
    // 只归一泛称形态（旧词 + 可选「应用」+「源」，或旧词本身），
    // 具体源名里偶然含这些字不误伤、原样保留
    NSString *selfBuilt = @"\u81ea\u5efa";
    NSArray<NSString *> *subscribed = @[@"\u4e09\u65b9", @"\u5916\u90e8"];
    for (NSString *old in [@[selfBuilt] arrayByAddingObjectsFromArray:subscribed]) {
        if ([value isEqualToString:old] ||
            [value isEqualToString:[old stringByAppendingString:@"源"]] ||
            [value isEqualToString:[old stringByAppendingString:@"应用源"]]) {
            return [old isEqualToString:selfBuilt] ? @"我的源" : @"订阅的源";
        }
    }
    return value;
}

+ (NSString *)displaySourceNameForApp:(ABSourceApp *)app
                        preferredName:(NSString *)preferredName {
    return [self normalizedSourceName:preferredName]
        ?: [self genericOriginTextForApp:app];
}

+ (BOOL)isValidSourceURLString:(NSString *)urlString {
    if (![urlString isKindOfClass:NSString.class]) return NO;
    NSString *value = [urlString stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSURL *url = value.length > 0 ? [NSURL URLWithString:value] : nil;
    NSString *scheme = url.scheme.lowercaseString;
    return url.host.length > 0 &&
        ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]);
}

+ (BOOL)isGitHubRepositoryURLString:(NSString *)urlString {
    if (![self isValidSourceURLString:urlString]) return NO;
    NSURL *url = [NSURL URLWithString:[urlString
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet]];
    NSString *host = url.host.lowercaseString ?: @"";
    if (![host isEqualToString:@"github.com"] &&
        ![host isEqualToString:@"www.github.com"]) {
        return NO; // raw.githubusercontent.com / api.github.com 不是仓库页
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in [url.path componentsSeparatedByString:@"/"]) {
        if (part.length > 0) [parts addObject:part];
    }
    // github.com/owner/repo（可带后续路径）；只有 owner、或
    // search/explore 等站内页不是仓库
    static NSSet<NSString *> *reserved;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        reserved = [NSSet setWithObjects:@"search", @"explore", @"topics",
                    @"trending", @"collections", @"events", @"sponsors",
                    @"settings", @"notifications", @"login", @"join",
                    @"features", @"pricing", @"about", @"marketplace",
                    @"apps", @"orgs", @"users", nil];
    });
    return parts.count >= 2 &&
        ![reserved containsObject:parts.firstObject.lowercaseString];
}

+ (NSString *)sourceLinkTitleForURLString:(NSString *)urlString {
    return [self isGitHubRepositoryURLString:urlString]
        ? @"在 GitHub 查看仓库" : @"查看来源链接";
}

+ (NSString *)compactRelativeDateTextForDate:(NSDate *)date {
    NSString *text = [self relativeDateTextForDate:date];
    // 紧凑格式保源名完整：25 分钟前→25分前、2 小时前→2小时前
    text = [text stringByReplacingOccurrencesOfString:@" 分钟前" withString:@"分前"];
    text = [text stringByReplacingOccurrencesOfString:@" 小时前" withString:@"小时前"];
    text = [text stringByReplacingOccurrencesOfString:@" 天前" withString:@"天前"];
    return text;
}
+ (NSString *)compactBytesText:(long long)bytes {
    if (bytes <= 0) return nil;
    double value = bytes;
    NSArray<NSString *> *units = @[@"B", @"KB", @"MB", @"GB"];
    NSUInteger unit = 0;
    while (value >= 1024 && unit < units.count - 1) { value /= 1024; unit++; }
    // 大数值省小数（128.4MB→128MB），小数值保留一位（5.8MB）
    NSString *number = (unit == 0 || value >= 100)
        ? [NSString stringWithFormat:@"%.0f", value]
        : [NSString stringWithFormat:@"%.1f", value];
    if ([number hasSuffix:@".0"]) number = [number substringToIndex:number.length - 2];
    return [number stringByAppendingString:units[unit]];
}
+ (NSString *)metaTextForApp:(ABSourceApp *)app originText:(NSString *)originText {
    if (![app isKindOfClass:ABSourceApp.class]) return nil;
    if (![originText isKindOfClass:NSString.class]) originText = nil;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    ABAppVersion *version = app.latestVersion;
    if (version && ![version.displayVersion isEqualToString:@"—"]) {
        [parts addObject:[NSString stringWithFormat:@"v%@", version.displayVersion]];
    }
    // beta 标识不丢；系统不兼容时标注需要/最高支持（兼容不打扰）
    if (version.isBeta) [parts addObject:@"Beta"];
    NSString *availability = version.osAvailabilityText;
    if (availability.length > 0) [parts addObject:availability];
    if (version.date) {
        [parts addObject:[self compactRelativeDateTextForDate:version.date]];
    }
    // 来源排在大小前：行宽不够截断时先丢大小，不丢来源；
    // 来源名先归一（去空白、旧术语换现行术语）
    NSString *source = [self normalizedSourceName:originText];
    if (source.length > 0) [parts addObject:source];
    if (version.size > 0) [parts addObject:[self compactBytesText:version.size]];
    return parts.count > 0 ? [parts componentsJoinedByString:@" · "] : nil;
}

@end

@implementation ABAppGetActions

/// 实际下载地址：镜像开启且链接可代理时走镜像（菜单不堆选项，
/// 原有动作直接加速）；关闭/不可代理为直连原地址。
+ (NSString *)effectiveURLForVersion:(ABAppVersion *)version {
    return [ABMirror proxifiedURLString:version.downloadURL ?: @""];
}

+ (void)importToLCSignApp:(ABSourceApp *)app
                  version:(ABAppVersion *)version
       fromViewController:(UIViewController *)viewController {
    __weak UIViewController *weakVC = viewController;
    [ABLCSign presentImportChoiceFromViewController:viewController
                                        originalURL:version.downloadURL
                                               name:version.downloadURL.lastPathComponent
                                             sha256:version.sha256
                                           onImport:^{
        [ABUpdateMonitor recordGetForApp:app version:version];
    } completion:^(BOOL ok) {
        if (!ok)
            [ABToast show:@"没检测到 LCSign，请先安装 LCSign" inView:weakVC.view];
    }];
}

+ (void)openInBrowserVersion:(ABAppVersion *)version
          fromViewController:(UIViewController *)viewController {
    if (![version.downloadURL isKindOfClass:NSString.class]) return;
    NSURL *url = [NSURL URLWithString:[self effectiveURLForVersion:version]];
    if (!url) return;
    NSString *scheme = url.scheme.lowercaseString;
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        SFSafariViewController *safari =
            [[SFSafariViewController alloc] initWithURL:url];
        safari.preferredControlTintColor = ABTheme.accentColor;
        [viewController presentViewController:safari animated:YES completion:nil];
    } else {
        [UIApplication.sharedApplication openURL:url options:@{}
                               completionHandler:nil];
    }
}

+ (void)shareLocalItem:(ABDownloadedIPA *)item
    fromViewController:(UIViewController *)viewController {
    NSURL *fileURL = [NSURL fileURLWithPath:item.filePath];
    UIActivityViewController *share = [[UIActivityViewController alloc]
        initWithActivityItems:@[fileURL] applicationActivities:nil];
    share.popoverPresentationController.sourceView = viewController.view;
    share.popoverPresentationController.sourceRect = CGRectMake(
        CGRectGetMidX(viewController.view.bounds),
        CGRectGetMidY(viewController.view.bounds), 1, 1);
    [viewController presentViewController:share animated:YES completion:nil];
}

+ (void)presentForApp:(ABSourceApp *)app
              version:(ABAppVersion *)version
   fromViewController:(UIViewController *)viewController {
    [self presentForApp:app version:version olderVersion:NO
       fromViewController:viewController];
}

+ (void)presentForApp:(ABSourceApp *)app
              version:(ABAppVersion *)version
         olderVersion:(BOOL)olderVersion
   fromViewController:(UIViewController *)viewController {
    if (![version.downloadURL isKindOfClass:NSString.class] ||
        version.downloadURL.length == 0 || !viewController) return;
    // 版本/大小缺失就省略，不显示「v—」这类编造值
    NSMutableArray<NSString *> *messageParts = [NSMutableArray array];
    if (olderVersion) {
        NSString *latest = app.latestVersion.displayVersion;
        if (![latest isEqualToString:@"—"] &&
            ![latest isEqualToString:version.displayVersion])
            [messageParts addObject:
                [NSString stringWithFormat:@"最新 v%@", latest]];
    }
    if (![version.displayVersion isEqualToString:@"—"]) {
        [messageParts addObject:
            [NSString stringWithFormat:@"v%@", version.displayVersion]];
    }
    if (version.isBeta) [messageParts addObject:@"Beta"];
    if (version.osAvailabilityText.length > 0)
        [messageParts addObject:version.osAvailabilityText];
    if (version.size > 0) {
        [messageParts addObject:[ABTheme formatBytes:version.size]];
    }
    NSString *message = messageParts.count > 0
        ? [messageParts componentsJoinedByString:@" · "] : nil;
    __weak UIViewController *weakVC = viewController;
    ABDownloadedIPA *localItem =
        [ABDownloadLibrary itemForSourceURL:version.downloadURL];
    BOOL hasUpdate = [ABUpdateMonitor hasUpdateForApp:app];
    // 状态机：已下载（文件在本地）/ 更新（有新版）/ 获取
    // （没下过，或下过又删了本地文件，都显示获取并走获取菜单）
    NSString *sheetTitle = app.name;
    if (olderVersion && ![version.displayVersion isEqualToString:@"—"])
        sheetTitle = [NSString stringWithFormat:localItem
            ? @"已下载 v%@" : @"获取 v%@",
            version.displayVersion];
    else if (localItem && ![version.displayVersion isEqualToString:@"—"])
        sheetTitle = [NSString stringWithFormat:@"已下载 v%@",
            version.displayVersion];
    else if (hasUpdate && ![version.displayVersion isEqualToString:@"—"])
        sheetTitle = [NSString stringWithFormat:@"更新到 v%@",
            version.displayVersion];
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:sheetTitle
                         message:localItem || hasUpdate || olderVersion
                             ? [NSString stringWithFormat:@"%@%@",
                                   app.name ?: @"",
                                   message.length > 0
                                       ? [@" · " stringByAppendingString:message]
                                       : @""]
                             : message
                  preferredStyle:UIAlertControllerStyleActionSheet];
    if (localItem) {
        // 已下载到本地：只分享本地文件，不再传链接给 LCSign（Allen 规则）
        [sheet addAction:[UIAlertAction actionWithTitle:@"分享 IPA"
            style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                [self shareLocalItem:localItem fromViewController:weakVC];
            }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"重新下载"
            style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                // 覆盖本地文件：新文件入库成功后才删旧文件，
                // 下载失败旧文件还在
                [ABIPAShare downloadFrom:weakVC
                                     url:[self effectiveURLForVersion:version]
                             fallbackURL:version.downloadURL
                                    name:version.downloadURL.lastPathComponent
                                  sha256:version.sha256 appName:app.name
                                 version:version.displayVersion
                              completion:^(ABDownloadedIPA *item,
                                           NSString *error) {
                    if (item && ![item.filePath
                            isEqualToString:localItem.filePath])
                        [ABDownloadLibrary deleteItem:localItem];
                    else if (item)
                        [NSNotificationCenter.defaultCenter
                            postNotificationName:
                                ABDownloadLibraryDidChangeNotification
                                          object:nil];
                }];
            }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"删除本地文件"
            style:UIAlertActionStyleDestructive
            handler:^(UIAlertAction *action) {
                [ABDownloadLibrary deleteItem:localItem];
                [ABToast show:@"已删除本地文件" inView:weakVC.view];
            }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"取消"
            style:UIAlertActionStyleCancel handler:nil]];
        sheet.popoverPresentationController.sourceView = viewController.view;
        sheet.popoverPresentationController.sourceRect = CGRectMake(
            CGRectGetMidX(viewController.view.bounds),
            CGRectGetMidY(viewController.view.bounds), 1, 1);
        [viewController presentViewController:sheet animated:YES completion:nil];
        return;
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"导入 LCSign（传链接下载）"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self importToLCSignApp:app version:version fromViewController:weakVC];
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"分享 IPA"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [ABUpdateMonitor recordGetForApp:app version:version];
            [ABIPAShare downloadFrom:weakVC
                                 url:[self effectiveURLForVersion:version]
                         fallbackURL:version.downloadURL
                                name:version.downloadURL.lastPathComponent
                              sha256:version.sha256 appName:app.name
                             version:version.displayVersion
                   shareAfterDownload:YES];
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"下载到本地"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [ABUpdateMonitor recordGetForApp:app version:version];
            [ABIPAShare downloadFrom:weakVC
                                 url:[self effectiveURLForVersion:version]
                         fallbackURL:version.downloadURL
                                name:version.downloadURL.lastPathComponent
                              sha256:version.sha256 appName:app.name
                             version:version.displayVersion
                   shareAfterDownload:NO];
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"复制下载链接"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [ABUpdateMonitor recordGetForApp:app version:version];
            [weakVC ab_copyText:[self effectiveURLForVersion:version]
                          toast:@"下载链接已复制"];
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"在浏览器中打开"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [ABUpdateMonitor recordGetForApp:app version:version];
            [self openInBrowserVersion:version fromViewController:weakVC];
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = viewController.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(
        CGRectGetMidX(viewController.view.bounds),
        CGRectGetMidY(viewController.view.bounds), 1, 1);
    [viewController presentViewController:sheet animated:YES completion:nil];
}

+ (NSArray<UIAction *> *)contextMenuActionsForApp:(ABSourceApp *)app
                                          version:(ABAppVersion *)version
                               fromViewController:(UIViewController *)viewController {
    if (![version.downloadURL isKindOfClass:NSString.class] ||
        version.downloadURL.length == 0) return @[];
    __weak UIViewController *weakVC = viewController;
    ABDownloadedIPA *localItem =
        [ABDownloadLibrary itemForSourceURL:version.downloadURL];
    if (localItem) {
        return @[
            [UIAction actionWithTitle:@"分享 IPA"
                image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                identifier:nil handler:^(__kindof UIAction *action) {
                    [self shareLocalItem:localItem fromViewController:weakVC];
                }],
            [UIAction actionWithTitle:@"重新下载"
                image:[UIImage systemImageNamed:@"arrow.clockwise"]
                identifier:nil handler:^(__kindof UIAction *action) {
                    [ABIPAShare downloadFrom:weakVC
                                         url:[self effectiveURLForVersion:version]
                                 fallbackURL:version.downloadURL
                                        name:version.downloadURL.lastPathComponent
                                      sha256:version.sha256 appName:app.name
                                     version:version.displayVersion
                                  completion:^(ABDownloadedIPA *item,
                                               NSString *error) {
                        if (item && ![item.filePath
                                isEqualToString:localItem.filePath])
                            [ABDownloadLibrary deleteItem:localItem];
                    }];
                }],
            [UIAction actionWithTitle:@"删除本地文件"
                image:[UIImage systemImageNamed:@"trash"]
                identifier:nil handler:^(__kindof UIAction *action) {
                    [ABDownloadLibrary deleteItem:localItem];
                    [ABToast show:@"已删除本地文件" inView:weakVC.view];
                }],
        ];
    }
    return @[
        [UIAction actionWithTitle:@"导入 LCSign（传链接下载）"
            image:[UIImage systemImageNamed:@"square.and.arrow.down"]
            identifier:nil handler:^(__kindof UIAction *action) {
                [self importToLCSignApp:app version:version fromViewController:weakVC];
            }],
        [UIAction actionWithTitle:@"分享 IPA"
            image:[UIImage systemImageNamed:@"square.and.arrow.up"]
            identifier:nil handler:^(__kindof UIAction *action) {
                [ABUpdateMonitor recordGetForApp:app version:version];
                [ABIPAShare downloadFrom:weakVC
                                     url:[self effectiveURLForVersion:version]
                             fallbackURL:version.downloadURL
                                    name:version.downloadURL.lastPathComponent
                                  sha256:version.sha256 appName:app.name
                                 version:version.displayVersion
                       shareAfterDownload:YES];
            }],
        [UIAction actionWithTitle:@"下载到本地"
            image:[UIImage systemImageNamed:@"arrow.down.circle"]
            identifier:nil handler:^(__kindof UIAction *action) {
                [ABUpdateMonitor recordGetForApp:app version:version];
                [ABIPAShare downloadFrom:weakVC
                                     url:[self effectiveURLForVersion:version]
                             fallbackURL:version.downloadURL
                                    name:version.downloadURL.lastPathComponent
                                  sha256:version.sha256 appName:app.name
                                 version:version.displayVersion
                       shareAfterDownload:NO];
            }],
        [UIAction actionWithTitle:@"复制下载链接"
            image:[UIImage systemImageNamed:@"link"]
            identifier:nil handler:^(__kindof UIAction *action) {
                [ABUpdateMonitor recordGetForApp:app version:version];
                [weakVC ab_copyText:[self effectiveURLForVersion:version]
                          toast:@"下载链接已复制"];
            }],
        [UIAction actionWithTitle:@"在浏览器中打开"
            image:[UIImage systemImageNamed:@"safari"]
            identifier:nil handler:^(__kindof UIAction *action) {
                [ABUpdateMonitor recordGetForApp:app version:version];
                [self openInBrowserVersion:version fromViewController:weakVC];
            }],
    ];
}

@end

@implementation ABCuratedActions

+ (NSString *)feedURLForApp:(ABSourceApp *)app {
    return app.isCurated ? app.curatedFeedURL : app.feedURL;
}
+ (NSString *)feedNameForApp:(ABSourceApp *)app {
    return app.isCurated ? app.curatedFeedName : app.feedName;
}
/// 应用可识别的 GitHub 仓库（归一化 owner/repo）；识别不出返回 nil。
/// 来源：占位标识 local.owner/repo，或 sourceURL 的 github.com/owner/repo。
+ (NSString *)repositoryForApp:(ABSourceApp *)app {
    NSString *repo = [ABStore normalizedRepo:app.repositoryIdentifier];
    NSArray<NSString *> *parts = [repo componentsSeparatedByString:@"/"];
    if (parts.count != 2 || parts.firstObject.length == 0 ||
        parts.lastObject.length == 0 ||
        [repo rangeOfCharacterFromSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound)
        return nil;
    return repo;
}
+ (BOOL)isRepoCollectedApp:(ABSourceApp *)app {
    NSString *repo = [self repositoryForApp:app];
    return repo.length > 0 &&
        [ABStore.shared.localRepos containsObject:repo];
}
+ (BOOL)isCuratedRefApp:(ABSourceApp *)app {
    return [ABStore.shared isCuratedApp:app
                                feedURL:[self feedURLForApp:app]];
}
+ (BOOL)canCurateApp:(ABSourceApp *)app {
    return app && ([self feedURLForApp:app].length > 0 ||
                   [self repositoryForApp:app].length > 0);
}
+ (BOOL)shouldShowJoinActionForApp:(ABSourceApp *)app {
    // 按入口：从我的源进来（origin 为我的源，含仓库收录与精选引用）
    // 不展示加入/已加入；全部视图去重后我的源胜出，同样不展示。
    return [self canCurateApp:app] &&
        app.origin != ABAppOriginSelfBuilt;
}
+ (BOOL)isInMySourceApp:(ABSourceApp *)app {
    if (!app) return NO;
    return [self isRepoCollectedApp:app] || [self isCuratedRefApp:app];
}

/// 并发上限 4 验活一批仓库，逐个回调结果，全部完成后 done。
/// repos 与 apps 一一对应（apps 仅迁移/回退时用，可传同长数组）。
+ (void)validateRepos:(NSArray<NSString *> *)repos
             progress:(void (^)(NSUInteger index, NSError *error))progress
                 done:(void (^)(void))done {
    if (repos.count == 0) { if (done) done(); return; }
    __block NSUInteger next = 0, inflight = 0, finished = 0;
    __block void (^launch)(void);
    void (^launchBlock)(void) = ^{
        while (inflight < 4 && next < repos.count) {
            NSUInteger index = next++;
            inflight++;
            [ABLocalSource validateRepo:repos[index]
                             completion:^(NSError *error) {
                inflight--;
                finished++;
                if (progress) progress(index, error);
                if (finished >= repos.count) { if (done) done(); }
                else launch();
            }];
        }
    };
    launch = launchBlock;
    launch();
}

+ (void)addApps:(NSArray<ABSourceApp *> *)apps
        feedURL:(NSString *)feedURL
       feedName:(NSString *)feedName
     completion:(void (^)(NSInteger, NSInteger, NSInteger))completion {
    __block NSInteger repoCount = 0, curatedCount = 0, existingCount = 0;
    NSMutableArray<ABSourceApp *> *repoApps = [NSMutableArray array];
    NSMutableArray<NSString *> *repos = [NSMutableArray array];
    NSMutableSet<NSString *> *seenRepos = [NSMutableSet set];
    for (ABSourceApp *app in apps ?: @[]) {
        if ([self isInMySourceApp:app]) { existingCount++; continue; }
        NSString *repo = [self repositoryForApp:app];
        if (repo.length > 0) {
            if ([seenRepos containsObject:repo]) { existingCount++; continue; }
            [seenRepos addObject:repo];
            [repoApps addObject:app];
            [repos addObject:repo];
            continue;
        }
        // 无仓库：精选引用（原源地址以应用自带为准，批量时用传入的源）
        NSString *url = [self feedURLForApp:app].length > 0
            ? [self feedURLForApp:app] : feedURL;
        NSString *name = [self feedNameForApp:app].length > 0
            ? [self feedNameForApp:app] : feedName;
        if (url.length > 0 &&
            [ABStore.shared addCuratedApp:app feedURL:url feedName:name])
            curatedCount++;
        else
            existingCount++;
    }
    void (^finish)(void) = ^{
        if (repoCount + curatedCount > 0) [ABLocalSource invalidateCache];
        if (completion) completion(repoCount, curatedCount, existingCount);
    };
    if (repos.count == 0) { finish(); return; }
    [self validateRepos:repos progress:^(NSUInteger index, NSError *error) {
        ABSourceApp *app = repoApps[index];
        NSString *repo = repos[index];
        if (!error) {
            if ([ABStore.shared.localRepos containsObject:repo]) {
                existingCount++;
            } else {
                ABStore.shared.localRepos =
                    [ABStore.shared.localRepos arrayByAddingObject:repo];
                // 同应用若残留精选引用一并清掉，避免两种形态并存
                [ABStore.shared removeCuratedApp:app
                                         feedURL:[self feedURLForApp:app]];
                repoCount++;
            }
            return;
        }
        // 验活失败（仓库不存在/私有/限额）：回退精选引用，不丢应用
        NSString *url = [self feedURLForApp:app].length > 0
            ? [self feedURLForApp:app] : feedURL;
        NSString *name = [self feedNameForApp:app].length > 0
            ? [self feedNameForApp:app] : feedName;
        if (url.length > 0 &&
            [ABStore.shared addCuratedApp:app feedURL:url feedName:name])
            curatedCount++;
        else
            existingCount++;
    } done:finish];
}

+ (void)removeApp:(ABSourceApp *)app
    fromViewController:(UIViewController *)viewController
              onChange:(void (^)(void))onChange {
    __weak UIViewController *weakVC = viewController;
    // 移除对应形态：仓库收录与精选引用哪种在就移哪种，都在则都移
    BOOL changed = NO;
    if ([self isCuratedRefApp:app])
        changed = [ABStore.shared removeCuratedApp:app
                                           feedURL:[self feedURLForApp:app]] || changed;
    NSString *repo = [self repositoryForApp:app];
    if (repo.length > 0 &&
        [ABStore.shared.localRepos containsObject:repo]) {
        NSMutableArray<NSString *> *list =
            [ABStore.shared.localRepos mutableCopy];
        [list removeObject:repo];
        ABStore.shared.localRepos = list;
        changed = YES;
    }
    if (!changed) return;
    [ABLocalSource invalidateCache];
    [ABTheme successHaptic];
    if (weakVC) [ABToast show:@"已从我的源移除" inView:weakVC.view];
    if (onChange) onChange();
}

+ (void)toggleApp:(ABSourceApp *)app
    fromViewController:(UIViewController *)viewController
              onChange:(void (^)(void))onChange {
    if (![self canCurateApp:app]) return;
    __weak UIViewController *weakVC = viewController;
    if ([self isInMySourceApp:app]) {
        // 移除带确认：在其他源里点「已加入」是状态提示，误触不应
        // 直接删掉自己源里的应用；确认后才移除对应形态。
        if (weakVC) {
            UIAlertController *confirm = [UIAlertController
                alertControllerWithTitle:@"从我的源移除？"
                                 message:[NSString stringWithFormat:
                    @"「%@」将从我的源移除，已发布的源需重新发布后生效。",
                    app.name ?: @"该应用"]
                          preferredStyle:UIAlertControllerStyleAlert];
            [confirm addAction:[UIAlertAction actionWithTitle:@"取消"
                style:UIAlertActionStyleCancel handler:nil]];
            [confirm addAction:[UIAlertAction actionWithTitle:@"移除"
                style:UIAlertActionStyleDestructive
                handler:^(UIAlertAction *action) {
                    [self removeApp:app fromViewController:weakVC
                           onChange:onChange];
                }]];
            // 长按菜单触发时等菜单收起再弹，避免呈现冲突
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakVC presentViewController:confirm animated:YES
                                   completion:nil];
            });
            return;
        }
        [self removeApp:app fromViewController:nil onChange:onChange];
        return;
    }
    NSString *repo = [self repositoryForApp:app];
    [self addApps:@[app] feedURL:[self feedURLForApp:app]
         feedName:[self feedNameForApp:app]
       completion:^(NSInteger repoCount, NSInteger curatedCount,
                    NSInteger existingCount) {
        if (repoCount + curatedCount == 0) return;
        [ABTheme successHaptic];
        NSString *toast = repoCount > 0
            ? [NSString stringWithFormat:@"已添加仓库 %@ 到我的源", repo]
            : (repo.length > 0
                ? @"仓库验证未通过，已按精选引用添加到我的源"
                : @"已添加到我的源，跟随原源更新");
        if (weakVC) [ABToast show:toast inView:weakVC.view];
        if (onChange) onChange();
    }];
}

+ (void)migrateCuratedRefsInView:(UIView *)view {
    static BOOL running = NO;
    if (running) return;
    // 收集可识别仓库的精选引用：快照 sourceURL 或 identity 的 local.owner/repo
    NSMutableArray<NSDictionary *> *refs = [NSMutableArray array];
    NSMutableArray<NSString *> *repos = [NSMutableArray array];
    for (NSDictionary *ref in ABStore.shared.curatedRefs) {
        ABSourceApp *app = nil;
        if ([ref[@"snapshot"] isKindOfClass:NSDictionary.class])
            app = [ABSourceApp appWithDictionary:ref[@"snapshot"]];
        if (!app) app = [ABSourceApp new];
        if (app.bundleIdentifier.length == 0 &&
            [ref[@"identity"] isKindOfClass:NSString.class])
            app.bundleIdentifier = ref[@"identity"];
        NSString *repo = [self repositoryForApp:app];
        if (repo.length == 0) continue; // 不可识别，保留精选引用
        [refs addObject:ref];
        [repos addObject:repo];
    }
    if (refs.count == 0) return;
    running = YES;
    __block NSInteger migrated = 0;
    __weak UIView *weakView = view;
    [self validateRepos:repos progress:^(NSUInteger index, NSError *error) {
        if (error) return; // 验活失败保留引用，下次启动重试
        NSString *repo = repos[index];
        if (![ABStore.shared.localRepos containsObject:repo])
            ABStore.shared.localRepos =
                [ABStore.shared.localRepos arrayByAddingObject:repo];
        if ([ABStore.shared removeCuratedRef:refs[index]]) migrated++;
    } done:^{
        running = NO;
        if (migrated == 0) return;
        [ABLocalSource invalidateCache];
        if (weakView)
            [ABToast show:[NSString stringWithFormat:
                @"已将 %ld 个精选应用转为仓库收录", (long)migrated]
                   inView:weakView];
    }];
}

+ (UIAction *)menuActionForApp:(ABSourceApp *)app
            fromViewController:(UIViewController *)viewController
                      onChange:(void (^)(void))onChange {
    if (![self shouldShowJoinActionForApp:app]) return nil;
    BOOL joined = [self isInMySourceApp:app];
    __weak UIViewController *weakVC = viewController;
    UIAction *action = [UIAction
        actionWithTitle:joined ? @"已在我的源" : @"添加到我的源"
                  image:[UIImage systemImageNamed:
                      joined ? @"checkmark.circle.fill" : @"plus.circle"]
             identifier:nil
                handler:^(__kindof UIAction *action) {
                    [self toggleApp:app fromViewController:weakVC
                           onChange:onChange];
                }];
    action.state = joined ? UIMenuElementStateOn : UIMenuElementStateOff;
    return action;
}

@end

NSNotificationName const ABFeedRemarkDidChangeNotification =
    @"ABFeedRemarkDidChangeNotification";

@implementation ABFeedRemark
+ (void)editFeed:(NSString *)feedURL
    originalName:(NSString *)originalName
fromViewController:(UIViewController *)viewController
        onChange:(void (^)(void))onChange {
    NSString *remark = [ABStore.shared remarkForFeed:feedURL];
    NSString *original = originalName.length > 0 ? originalName : @"订阅的源";
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"备注名称"
                         message:[NSString stringWithFormat:
                             @"原名：%@\n有备注时显示备注，清空恢复原名。",
                             original]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = remark;
        field.placeholder = original;
        field.accessibilityLabel = @"备注名";
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.returnKeyType = UIReturnKeyDone;
    }];
    __weak UIAlertController *weakAlert = alert;
    void (^apply)(NSString *) = ^(NSString *value) {
        [ABStore.shared setRemark:value forFeed:feedURL];
        [NSNotificationCenter.defaultCenter
            postNotificationName:ABFeedRemarkDidChangeNotification
                          object:nil];
        if (onChange) onChange();
    };
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    if (remark.length > 0) {
        [alert addAction:[UIAlertAction actionWithTitle:@"清除备注"
            style:UIAlertActionStyleDestructive
          handler:^(UIAlertAction *action) { apply(nil); }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"保存"
        style:UIAlertActionStyleDefault
      handler:^(UIAlertAction *action) {
          apply(weakAlert.textFields.firstObject.text);
      }]];
    [viewController presentViewController:alert animated:YES completion:nil];
}
@end

NSNotificationName const ABFavoritesDidChangeNotification =
    @"ABFavoritesDidChangeNotification";
static NSString *const ABFavoritesKey = @"ab.favorites";

@implementation ABFavorites

/// 读收藏记录并清洗：只留结构完整的条目、按标识去重（保留先出现者，
/// 存储顺序即新→旧）。旧数据/备份导入的脏条目在这里兜底。
+ (NSMutableArray<NSDictionary *> *)records {
    NSArray *stored = [NSUserDefaults.standardUserDefaults
        arrayForKey:ABFavoritesKey];
    NSMutableArray<NSDictionary *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in stored ?: @[]) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *identity = item[@"identity"];
        if (![identity isKindOfClass:NSString.class] ||
            identity.length == 0 || [seen containsObject:identity])
            continue;
        [seen addObject:identity];
        [result addObject:item];
    }
    return result;
}

+ (void)saveRecords:(NSArray<NSDictionary *> *)records {
    [NSUserDefaults.standardUserDefaults setObject:records
                                            forKey:ABFavoritesKey];
    [NSNotificationCenter.defaultCenter
        postNotificationName:ABFavoritesDidChangeNotification object:nil];
}

+ (BOOL)isFavoriteApp:(ABSourceApp *)app {
    NSString *identity = [ABUpdateMonitor monitorIdentityForApp:app];
    if (identity.length == 0) return NO;
    for (NSDictionary *record in [self records])
        if ([record[@"identity"] isEqualToString:identity]) return YES;
    return NO;
}

+ (BOOL)toggleApp:(ABSourceApp *)app {
    NSString *identity = [ABUpdateMonitor monitorIdentityForApp:app];
    if (identity.length == 0) return NO;
    NSMutableArray<NSDictionary *> *records = [self records];
    for (NSDictionary *record in records) {
        if ([record[@"identity"] isEqualToString:identity]) {
            [records removeObject:record];
            [self saveRecords:records];
            return NO;
        }
    }
    // 新收藏置顶（商店「收藏」按此顺序）；快照保证源没了也能打开，
    // feedURL/feedName/origin 让快照详情的来源标注与收藏时一致
    NSMutableDictionary *record = [NSMutableDictionary dictionary];
    record[@"identity"] = identity;
    record[@"addedAt"] = @([NSDate.date timeIntervalSince1970]);
    record[@"snapshot"] = [app dictionaryRepresentation];
    NSString *feedURL = app.isCurated ? app.curatedFeedURL : app.feedURL;
    NSString *feedName = app.isCurated ? app.curatedFeedName : app.feedName;
    if (feedURL.length > 0) record[@"feedURL"] = feedURL;
    if (feedName.length > 0) record[@"feedName"] = feedName;
    record[@"origin"] = @(app.origin);
    [records insertObject:record atIndex:0];
    [self saveRecords:records];
    return YES;
}

+ (NSInteger)count {
    return (NSInteger)[self records].count;
}

+ (NSArray<NSString *> *)orderedIdentities {
    NSMutableArray<NSString *> *identities = [NSMutableArray array];
    for (NSDictionary *record in [self records])
        [identities addObject:record[@"identity"]];
    return identities;
}

+ (ABSourceApp *)snapshotAppForIdentity:(NSString *)identity {
    for (NSDictionary *record in [self records]) {
        if (![record[@"identity"] isEqualToString:identity]) continue;
        NSDictionary *snapshot = record[@"snapshot"];
        if (![snapshot isKindOfClass:NSDictionary.class]) return nil;
        ABSourceApp *app = [ABSourceApp appWithDictionary:snapshot];
        if (app.name.length == 0) return nil;
        app.feedURL = [record[@"feedURL"] isKindOfClass:NSString.class]
            ? record[@"feedURL"] : nil;
        app.feedName = [record[@"feedName"] isKindOfClass:NSString.class]
            ? record[@"feedName"] : nil;
        app.origin = [record[@"origin"] integerValue];
        return app;
    }
    return nil;
}

+ (UIAction *)menuActionForApp:(ABSourceApp *)app
            fromViewController:(UIViewController *)viewController
                      onChange:(void (^)(void))onChange {
    if ([ABUpdateMonitor monitorIdentityForApp:app].length == 0)
        return nil;
    BOOL favorite = [self isFavoriteApp:app];
    UIAction *action = [UIAction
        actionWithTitle:favorite ? @"取消收藏" : @"收藏"
                  image:[UIImage systemImageNamed:
                      favorite ? @"star.fill" : @"star"]
             identifier:nil
                handler:^(__kindof UIAction *action) {
                    BOOL now = [self toggleApp:app];
                    [ABTheme selectionHaptic];
                    [ABToast show:now ? @"已收藏，在商店「收藏」里查看"
                                      : @"已取消收藏"
                           inView:viewController.view];
                    if (onChange) onChange();
                }];
    action.state = favorite ? UIMenuElementStateOn : UIMenuElementStateOff;
    return action;
}

+ (NSArray<NSDictionary *> *)allRecords {
    return [self records];
}

+ (void)restoreRecords:(NSArray<NSDictionary *> *)records {
    if (![records isKindOfClass:NSArray.class]) return;
    // 先写再读清洗（去重/丢脏条目），清洗结果回写
    [NSUserDefaults.standardUserDefaults setObject:records
                                            forKey:ABFavoritesKey];
    [self saveRecords:[self records]];
}

@end

static NSString *const ABDownloadStateDidChangeNotification =
    @"ABDownloadStateDidChangeNotification";
static NSMutableDictionary<NSString *, NSMutableDictionary *> *ABDownloadStates(void) {
    static NSMutableDictionary *states; static dispatch_once_t once;
    dispatch_once(&once, ^{ states = [NSMutableDictionary dictionary]; });
    return states;
}
static void ABDownloadStateChanged(NSString *key) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:ABDownloadStateDidChangeNotification
                          object:nil userInfo:key ? @{@"key": key} : nil];
    });
}

@interface ABGetButton ()
@property (nonatomic, strong) CAShapeLayer *trackLayer;
@property (nonatomic, strong) CAShapeLayer *progressLayer;
@property (nonatomic, strong) UIButtonConfiguration *idleConfiguration;
@property (nonatomic, assign) double downloadProgress;
@end

@implementation ABGetButton
+ (instancetype)buttonWithConfiguration:(UIButtonConfiguration *)configuration
                          primaryAction:(UIAction *)primaryAction {
    ABGetButton *button = [ABGetButton buttonWithType:UIButtonTypeCustom];
    button.idleConfiguration = configuration;
    button.configuration = configuration;
    if (primaryAction)
        [button addAction:primaryAction
          forControlEvents:UIControlEventPrimaryActionTriggered];
    button.trackLayer = [CAShapeLayer layer];
    button.trackLayer.fillColor = UIColor.clearColor.CGColor;
    button.trackLayer.strokeColor =
        [UIColor.tertiaryLabelColor colorWithAlphaComponent:0.35].CGColor;
    button.trackLayer.lineWidth = 2.5;
    button.trackLayer.hidden = YES;
    [button.layer addSublayer:button.trackLayer];
    button.progressLayer = [CAShapeLayer layer];
    button.progressLayer.fillColor = UIColor.clearColor.CGColor;
    button.progressLayer.strokeColor = ABTheme.accentColor.CGColor;
    button.progressLayer.lineWidth = 2.5;
    button.progressLayer.lineCap = kCALineCapRound;
    button.progressLayer.hidden = YES;
    [button.layer addSublayer:button.progressLayer];
    [NSNotificationCenter.defaultCenter addObserver:button
        selector:@selector(downloadStateChanged:)
            name:ABDownloadStateDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:button
        selector:@selector(downloadStateChanged:)
            name:ABDownloadLibraryDidChangeNotification object:nil];
    return button;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)setDownloadKey:(NSString *)downloadKey {
    _downloadKey = [downloadKey copy];
    [self refreshDownloadState];
}
- (void)setUpdateAvailable:(BOOL)updateAvailable {
    _updateAvailable = updateAvailable;
    if (self.idleConfiguration) {
        UIButtonConfiguration *config = [self.idleConfiguration copy];
        config.title = updateAvailable ? @"更新" : @"获取";
        self.idleConfiguration = config;
    }
    [self refreshDownloadState];
}
- (BOOL)isDownloading {
    return self.downloadKey.length > 0 &&
        ABDownloadStates()[self.downloadKey] != nil;
}
- (void)downloadStateChanged:(NSNotification *)note {
    NSString *key = note.userInfo[@"key"];
    if (key.length == 0 || [key isEqualToString:self.downloadKey])
        [self refreshDownloadState];
}
- (void)refreshDownloadState {
    NSDictionary *state = self.downloadKey.length > 0
        ? ABDownloadStates()[self.downloadKey] : nil;
    self.downloadProgress = [state[@"progress"] doubleValue];
    if (state) {
        UIButtonConfiguration *config =
            [UIButtonConfiguration plainButtonConfiguration];
        config.image = [UIImage systemImageNamed:@"stop.fill"
            withConfiguration:[UIImageSymbolConfiguration
                configurationWithPointSize:11 weight:UIImageSymbolWeightBold]];
        config.baseForegroundColor = ABTheme.accentColor;
        config.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
        self.configuration = config;
        self.trackLayer.hidden = NO;
        self.progressLayer.hidden = NO;
        self.accessibilityLabel = [NSString stringWithFormat:
            @"正在下载 %@，点按暂停", self.appName ?: @""];
        self.accessibilityValue = [NSString stringWithFormat:@"%ld%%",
            (long)lround(self.downloadProgress * 100)];
    } else {
        // 状态机：已下载（最新版文件在本地，淡色）/ 更新（有新版）/
        // 获取（没下过，或下过又删了本地文件）
        BOOL downloaded = [ABDownloadLibrary
            itemForSourceURL:self.downloadKey] != nil;
        UIButtonConfiguration *config = [self.idleConfiguration copy];
        config.title = downloaded ? @"已下载"
            : (self.updateAvailable ? @"更新" : @"获取");
        if (downloaded) {
            // 淡色：已完成的事不抢视觉，区别于获取/更新的强调色
            config.baseBackgroundColor = UIColor.secondarySystemFillColor;
            config.baseForegroundColor = ABTheme.secondaryTextColor;
        }
        if (downloaded) {
            // 四字文案收内边距，胶囊内单行完整不截断
            NSDirectionalEdgeInsets insets = config.contentInsets;
            insets.leading = MIN(insets.leading, 10);
            insets.trailing = MIN(insets.trailing, 10);
            config.contentInsets = insets;
        }
        self.configuration = config;
        self.trackLayer.hidden = YES;
        self.progressLayer.hidden = YES;
        self.accessibilityValue = nil;
        self.accessibilityLabel = self.appName.length > 0
            ? [NSString stringWithFormat:
                downloaded ? @"%@ 已下载，点按分享"
                    : (self.updateAvailable ? @"更新 %@" : @"获取 %@"),
                self.appName] : nil;
    }
    [self setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat diameter = 30;
    CGRect ring = CGRectMake((CGRectGetWidth(self.bounds) - diameter) / 2,
                             (CGRectGetHeight(self.bounds) - diameter) / 2,
                             diameter, diameter);
    UIBezierPath *path = [UIBezierPath bezierPathWithOvalInRect:
        CGRectInset(ring, 1.5, 1.5)];
    self.trackLayer.frame = self.bounds;
    self.trackLayer.path = path.CGPath;
    self.progressLayer.frame = self.bounds;
    CGFloat start = -M_PI_2;
    UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:
        CGPointMake(CGRectGetMidX(ring), CGRectGetMidY(ring))
        radius:diameter / 2 - 1.5 startAngle:start
        endAngle:start + MAX(self.downloadProgress, 0.02) * M_PI * 2
        clockwise:YES];
    self.progressLayer.path = arc.CGPath;
}
@end

@interface ABAppCell ()
@property (nonatomic, strong) ABIconView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UIStackView *metaRow;
@property (nonatomic, strong) ABIconView *sourceIconView;
@property (nonatomic, strong) UILabel *sourceLabel;
@property (nonatomic, strong) UILabel *updateBadge;
@property (nonatomic, strong) ABGetButton *getButton;
@end

@implementation ABAppCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;

    _iconView = [ABIconView new];
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;

    _nameLabel = [UILabel new];
    _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _nameLabel.font = [UIFontMetrics.defaultMetrics
        scaledFontForFont:[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]];
    _nameLabel.adjustsFontForContentSizeCategory = YES;
    _nameLabel.numberOfLines = 2; // AX 下换行不截断

    _subtitleLabel = [UILabel new];
    _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _subtitleLabel.textColor = ABTheme.secondaryTextColor;
    _subtitleLabel.adjustsFontForContentSizeCategory = YES;
    _subtitleLabel.numberOfLines = 2;
    _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    _metaLabel = [UILabel new];
    _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _metaLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _metaLabel.textColor = ABTheme.secondaryTextColor;
    _metaLabel.adjustsFontForContentSizeCategory = YES;
    _metaLabel.numberOfLines = 1;
    _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    // 源名完整优先（真机曾被截成…/我…）：meta 已紧凑化
    // （25分前/5.8MB），极端放不下时先截 meta 尾部大小，不截源名
    [_metaLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                               forAxis:UILayoutConstraintAxisHorizontal];
    [_metaLabel setContentHuggingPriority:UILayoutPriorityRequired
                                  forAxis:UILayoutConstraintAxisHorizontal];

    // 来源标注：只显示小圆头像（Allen 要求），源名只进无障碍标签
    _sourceIconView = [ABIconView new];
    _sourceIconView.translatesAutoresizingMaskIntoConstraints = NO;
    _sourceIconView.circular = YES;
    [_sourceIconView.widthAnchor constraintEqualToConstant:14].active = YES;
    [_sourceIconView.heightAnchor constraintEqualToConstant:14].active = YES;
    [_sourceIconView setContentHuggingPriority:UILayoutPriorityRequired
                                       forAxis:UILayoutConstraintAxisHorizontal];
    [_sourceIconView setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                     forAxis:UILayoutConstraintAxisHorizontal];
    _sourceLabel = [UILabel new];
    _sourceLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _sourceLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _sourceLabel.textColor = ABTheme.secondaryTextColor;
    _sourceLabel.adjustsFontForContentSizeCategory = YES;
    _sourceLabel.numberOfLines = 1;
    _sourceLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_sourceLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                  forAxis:UILayoutConstraintAxisHorizontal];
    [_sourceLabel setContentHuggingPriority:UILayoutPriorityRequired
                                    forAxis:UILayoutConstraintAxisHorizontal];

    // 信息成组左对齐：源图标紧跟文字末尾（间距 6），尾部 spacer
    // 吸收多余宽度——否则 stack 拉满整行，图标被顶到最右、还留孤立分隔点
    UIView *metaSpacer = [UIView new];
    metaSpacer.translatesAutoresizingMaskIntoConstraints = NO;
    [metaSpacer setContentHuggingPriority:UILayoutPriorityDefaultLow
                                  forAxis:UILayoutConstraintAxisHorizontal];
    [metaSpacer setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                forAxis:UILayoutConstraintAxisHorizontal];
    _updateBadge = [UILabel new];
    _updateBadge.translatesAutoresizingMaskIntoConstraints = NO;
    _updateBadge.text = @"可更新";
    _updateBadge.font = [UIFontMetrics.defaultMetrics scaledFontForFont:
        [UIFont systemFontOfSize:11 weight:UIFontWeightBold]
         maximumPointSize:14];
    _updateBadge.adjustsFontForContentSizeCategory = YES;
    _updateBadge.textColor = UIColor.whiteColor;
    // 深色 accent 提亮后白字仅约 2.9:1，填充底深色压深版达标
    _updateBadge.backgroundColor = ABTheme.accentFilledBackgroundColor;
    _updateBadge.textAlignment = NSTextAlignmentCenter;
    _updateBadge.layer.cornerRadius = 8;
    _updateBadge.layer.masksToBounds = YES;
    _updateBadge.hidden = YES;
    [_updateBadge.widthAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [_updateBadge.heightAnchor constraintGreaterThanOrEqualToConstant:16].active = YES;
    [_updateBadge setContentHuggingPriority:UILayoutPriorityRequired
                                    forAxis:UILayoutConstraintAxisHorizontal];
    [_updateBadge setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                  forAxis:UILayoutConstraintAxisHorizontal];
    _metaRow = [[UIStackView alloc] initWithArrangedSubviews:
        @[_updateBadge, _metaLabel, _sourceIconView, metaSpacer]];
    _metaRow.axis = UILayoutConstraintAxisHorizontal;
    _metaRow.spacing = 6;
    _metaRow.alignment = UIStackViewAlignmentCenter;
    _metaRow.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[_nameLabel, _subtitleLabel, _metaRow]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 2;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    UIButtonConfiguration *getConfig = [UIButtonConfiguration filledButtonConfiguration];
    getConfig.title = @"获取";
    getConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    getConfig.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
    // 热区 44、视觉胶囊仍约 32：背景上下各内缩 6
    UIBackgroundConfiguration *getBackground = getConfig.background;

    getBackground.backgroundInsets = NSDirectionalEdgeInsetsMake(6, 0, 6, 0);

    getConfig.background = getBackground;
    getConfig.baseBackgroundColor = UIColor.secondarySystemFillColor;
    getConfig.baseForegroundColor = ABTheme.accentOnFillColor;
    getConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
            NSMutableDictionary *updated = [attrs mutableCopy];
            updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                scaledFontForFont:[UIFont systemFontOfSize:15
                                                    weight:UIFontWeightBold]
                 maximumPointSize:17]; // 封顶：AX 下胶囊不过宽
            return updated;
        };
    __weak typeof(self) weakSelf = self;
    _getButton = [ABGetButton buttonWithConfiguration:getConfig
        primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            if (weakSelf.getButton.isDownloading) {
                [ABIPAShare cancelDownloadForKey:weakSelf.getButton.downloadKey];
            } else if (weakSelf.onGet) weakSelf.onGet();
        }]];
    _getButton.translatesAutoresizingMaskIntoConstraints = NO;
    _getButton.titleLabel.numberOfLines = 1;
    _getButton.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_getButton setContentHuggingPriority:UILayoutPriorityRequired
                                  forAxis:UILayoutConstraintAxisHorizontal];
    [_getButton setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                forAxis:UILayoutConstraintAxisHorizontal];
    [self.contentView addSubview:_getButton];

    [self.contentView addSubview:_iconView];
    [self.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
        [_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        [_iconView.widthAnchor constraintEqualToConstant:62],
        [_iconView.heightAnchor constraintEqualToConstant:62],
        [_iconView.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:10],
        [_iconView.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-10],
        [stack.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:_getButton.leadingAnchor constant:-10],
        [_getButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
        [_getButton.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        [_getButton.widthAnchor constraintGreaterThanOrEqualToConstant:68],
        [_getButton.widthAnchor constraintLessThanOrEqualToConstant:92],
        [_getButton.heightAnchor constraintEqualToConstant:44],
        [stack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        [stack.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:10],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-10],
    ]];
    // 单层背景：行透明，页面底色透出（商店/订阅源详情同口径）
    self.backgroundColor = UIColor.clearColor;
    self.contentView.backgroundColor = UIColor.clearColor;
    self.separatorInset = UIEdgeInsetsMake(0, 90, 0, 0);
    return self;
}

- (void)configureWithApp:(ABSourceApp *)app {
    [self configureWithApp:app showOrigin:NO];
}

- (void)configureWithApp:(ABSourceApp *)app showOrigin:(BOOL)showOrigin {
    [self configureWithApp:app
                originText:showOrigin
                    ? [ABAppPresentation genericOriginTextForApp:app] : nil];
}

- (void)configureWithApp:(ABSourceApp *)app originText:(NSString *)originText {
    if (![app isKindOfClass:ABSourceApp.class]) return;
    self.nameLabel.text = app.name;
    self.getButton.appName = app.name;
    self.getButton.downloadKey = app.latestVersion.downloadURL;
    self.getButton.hidden = app.latestVersion.downloadURL.length == 0;
    // 副标题与版本行不互斥：名称下紧凑两行，第一行统一副标题
    // （与卡片/详情同一函数），第二行版本 · 日期 · 来源 · 大小。
    NSString *subtitle = [ABAppPresentation displaySubtitleForApp:app];
    // meta 只留版本/时间/大小（紧凑格式）；来源只显示头像排末尾，信息行更宽松
    NSString *meta = [ABAppPresentation metaTextForApp:app originText:nil];
    NSString *source = [originText isKindOfClass:NSString.class]
        ? [originText stringByTrimmingCharactersInSet:
              NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
    self.subtitleLabel.text = subtitle;
    self.subtitleLabel.hidden = subtitle.length == 0;
    self.metaLabel.text = meta;
    self.metaLabel.hidden = meta.length == 0;
    BOOL hasUpdate = [ABUpdateMonitor hasUpdateForApp:app];
    self.getButton.updateAvailable = hasUpdate;
    // 按钮已叫「更新」，不再叠「可更新」徽标重复提示
    self.updateBadge.hidden = YES;
    self.sourceLabel.text = source;
    self.sourceLabel.hidden = YES; // 只显示源头像，源名见无障碍标签
    NSURL *sourceIconURL = app.sourceIconURL.length > 0
        ? [NSURL URLWithString:app.sourceIconURL] : nil;
    self.sourceIconView.hidden = source.length == 0;
    if (!self.sourceIconView.hidden)
        [self.sourceIconView setIconURL:sourceIconURL name:source tintHex:nil];
    self.sourceIconView.accessibilityLabel =
        source.length > 0 ? [NSString stringWithFormat:@"来源 %@", source] : nil;
    self.metaRow.hidden = meta.length == 0 && source.length == 0;

    NSURL *iconURL = app.iconURL.length > 0 ? [NSURL URLWithString:app.iconURL] : nil;
    [self.iconView setIconURL:iconURL name:app.name tintHex:app.tintColor];
    NSMutableArray<NSString *> *accessibility =
        [NSMutableArray arrayWithObject:app.name ?: @""];
    if (subtitle.length > 0) [accessibility addObject:subtitle];
    if (hasUpdate) [accessibility addObject:@"可更新"];
    if (meta.length > 0) [accessibility addObject:meta];
    if (source.length > 0)
        [accessibility addObject:[NSString stringWithFormat:@"来源 %@", source]];
    self.accessibilityLabel = [accessibility componentsJoinedByString:@"，"];
}

@end

@interface ABRepoCell ()
@property (nonatomic, strong) ABIconView *iconView;
@property (nonatomic, strong) UILabel *repoLabel;
@property (nonatomic, strong) UILabel *ownerLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *healthLabel;
@end

@implementation ABRepoCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;

    _iconView = [ABIconView new];
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    // 圆角按短边比例自动（与商店 62pt 图标同一比例），不写死

    _repoLabel = [UILabel new];
    _repoLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _repoLabel.font = [UIFontMetrics.defaultMetrics
        scaledFontForFont:[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]];
    _repoLabel.adjustsFontForContentSizeCategory = YES;
    _repoLabel.numberOfLines = 2;

    _ownerLabel = [UILabel new];
    _ownerLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _ownerLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _ownerLabel.textColor = ABTheme.secondaryTextColor;
    _ownerLabel.adjustsFontForContentSizeCategory = YES;
    _ownerLabel.numberOfLines = 2;

    _metaLabel = [UILabel new];
    _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _metaLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _metaLabel.textColor = ABTheme.secondaryTextColor;
    _metaLabel.adjustsFontForContentSizeCategory = YES;
    _metaLabel.numberOfLines = 0; // 失败/空状态原因可能较长，AX 下换行不截断

    _healthLabel = [UILabel new];
    _healthLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _healthLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _healthLabel.textColor = ABTheme.secondaryTextColor;
    _healthLabel.adjustsFontForContentSizeCategory = YES;
    _healthLabel.numberOfLines = 0;
    _healthLabel.hidden = YES;

    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[_repoLabel, _ownerLabel, _metaLabel,
                                   _healthLabel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 2; // 与商店行三行间距一致
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    [self.contentView addSubview:_iconView];
    [self.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
        [_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        [_iconView.widthAnchor constraintEqualToConstant:48],
        [_iconView.heightAnchor constraintEqualToConstant:48],
        [_iconView.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:8],
        [_iconView.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-8],
        [stack.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:12],
        [stack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        [stack.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:10],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-10],
        [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
    ]];
    self.backgroundColor = UIColor.clearColor;
    self.contentView.backgroundColor = UIColor.clearColor;
    self.separatorInset = UIEdgeInsetsMake(0, 76, 0, 0); // 16 + 图标48 + 12，与文字对齐
    return self;
}

- (void)configureWithRepo:(NSString *)repo hidden:(BOOL)hidden {
    [self configureWithRepo:repo hidden:hidden app:nil];
}

- (void)configureWithRepo:(NSString *)repo hidden:(BOOL)hidden app:(ABSourceApp *)app {
    [self configureWithRepo:repo hidden:hidden app:app status:nil];
}

- (void)configureWithRepo:(NSString *)repo
                      app:(ABSourceApp *)app
                   status:(NSString *)status {
    [self configureWithRepo:repo app:app status:status
                     health:nil healthFailed:NO];
}

- (void)configureWithRepo:(NSString *)repo
                      app:(ABSourceApp *)app
                   status:(NSString *)status
                   health:(NSString *)health
             healthFailed:(BOOL)healthFailed {
    [self configureWithRepo:repo hidden:NO app:app status:status
                     health:health healthFailed:healthFailed];
}

- (void)configureWithRepo:(NSString *)repo
                   hidden:(BOOL)hidden
                      app:(ABSourceApp *)app
                   status:(NSString *)status {
    [self configureWithRepo:repo hidden:hidden app:app status:status
                     health:nil healthFailed:NO];
}

- (void)configureWithRepo:(NSString *)repo
                   hidden:(BOOL)hidden
                      app:(ABSourceApp *)app
                   status:(NSString *)status
                   health:(NSString *)health
             healthFailed:(BOOL)healthFailed {
    (void)hidden; // 隐藏徽标已下线，参数仅保留调用兼容，不再影响呈现
    if (![repo isKindOfClass:NSString.class]) repo = @"";
    if (![status isKindOfClass:NSString.class]) status = nil;
    if (![health isKindOfClass:NSString.class] || health.length == 0)
        health = nil;
    self.healthLabel.text = health;
    self.healthLabel.hidden = health.length == 0;
    self.healthLabel.textColor = healthFailed
        ? ABTheme.statusErrorColor : ABTheme.secondaryTextColor;
    NSArray<NSString *> *parts = [repo componentsSeparatedByString:@"/"];
    NSString *owner = parts.count > 0 ? parts[0] : repo;
    NSString *name = parts.count > 1 ? parts[1] : repo;
    // 状态行：失败红色、空状态原因橙色、正常次级灰（复用 cell 每次都要重置）
    self.metaLabel.textColor = status.length == 0
        ? ABTheme.secondaryTextColor
        : (([status hasPrefix:@"同步失败"] ||
            [status hasPrefix:@"拉取失败"]) ? ABTheme.statusErrorColor
                                           : ABTheme.statusWarningColor);
    if (app) {
        // 主：应用名；次：统一副标题（与列表/详情同一去重逻辑，不再
        // 原样用可能与开发者/应用名重复的 subtitle）；弱：仓库 · 版本
        self.repoLabel.text = app.name;
        NSString *sub = [ABAppPresentation displaySubtitleForApp:app];
        self.ownerLabel.text = sub;
        self.ownerLabel.hidden = sub.length == 0;
        if (status.length > 0) {
            self.metaLabel.text = status;
        } else {
            NSMutableArray *meta = [NSMutableArray array];
            if (repo.length > 0) [meta addObject:repo];
            // 版本缺失省略，不显示「v—」
            if (app.latestVersion &&
                ![app.latestVersion.displayVersion isEqualToString:@"—"]) {
                [meta addObject:[NSString stringWithFormat:@"v%@", app.latestVersion.displayVersion]];
            }
            self.metaLabel.text = [meta componentsJoinedByString:@"  ·  "];
        }
        self.metaLabel.hidden = NO;
        NSURL *icon = app.iconURL.length > 0 ? [NSURL URLWithString:app.iconURL] : nil;
        [self.iconView setIconURL:icon name:app.name tintHex:app.tintColor];
    } else {
        self.repoLabel.text = name;
        // repo 不是 owner/repo 形态时 owner 与 name 相同，不重复显示一行
        BOOL hasOwner = parts.count > 1 && owner.length > 0 &&
            ![owner isEqualToString:name];
        self.ownerLabel.text = hasOwner ? owner : nil;
        self.ownerLabel.hidden = !hasOwner;
        self.metaLabel.text = status.length > 0 ? status
            : @"源里暂未生成应用";
        self.metaLabel.hidden = NO;
        NSURL *avatar = [NSURL URLWithString:
            [NSString stringWithFormat:@"https://github.com/%@.png?size=96", owner]];
        [self.iconView setIconURL:avatar name:owner tintHex:nil];
    }
    self.repoLabel.textColor = UIColor.labelColor;
    NSMutableArray *accessibility = [NSMutableArray arrayWithObject:repo];
    if (status.length > 0) [accessibility addObject:status];
    if (health.length > 0) [accessibility addObject:health];
    self.accessibilityLabel = [accessibility componentsJoinedByString:@"，"];
}

@end

@implementation ABCells

/// 设置页那种彩色圆角底 + 白色 SF Symbol，自己画一张图最稳妥
+ (UIImage *)badgeImageWithSymbol:(NSString *)symbol color:(UIColor *)color {
    if (![symbol isKindOfClass:NSString.class] || symbol.length == 0)
        symbol = @"questionmark.circle";
    if (![color isKindOfClass:UIColor.class]) color = UIColor.systemGrayColor;
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    NSString *key = [NSString stringWithFormat:@"%@-%@", symbol, color];
    UIImage *cached = [cache objectForKey:key];
    if (cached) return cached;

    CGSize size = CGSizeMake(30, 30);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, 30, 30)
                                                        cornerRadius:7];
        [color setFill];
        [path fill];
        UIImage *glyph = [[ABTheme symbol:symbol pointSize:15 weight:UIImageSymbolWeightSemibold]
            imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
        CGSize glyphSize = glyph.size;
        [glyph drawInRect:CGRectMake((30 - glyphSize.width) / 2,
                                     (30 - glyphSize.height) / 2,
                                     glyphSize.width, glyphSize.height)];
    }];
    [cache setObject:image forKey:key];
    return image;
}

+ (UIListContentConfiguration *)contentWithTitle:(NSString *)title
                                       subtitle:(NSString *)subtitle
                                         symbol:(NSString *)symbol
                                          color:(UIColor *)color {
    UIListContentConfiguration *content = [UIListContentConfiguration cellConfiguration];
    content.text = [title isKindOfClass:NSString.class] ? title : @"";
    content.secondaryText = [subtitle isKindOfClass:NSString.class] ? subtitle : nil;
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.numberOfLines = 0;
    // 字号层级全 App 一套：标题 Body、副标题 Footnote，不靠系统默认猜
    content.textProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    content.secondaryTextProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    content.secondaryTextProperties.color = ABTheme.secondaryTextColor;
    content.image = [self badgeImageWithSymbol:symbol color:color];
    content.imageProperties.reservedLayoutSize = CGSizeMake(30, 30);
    content.imageProperties.maximumSize = CGSizeMake(30, 30);
    content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(8, 16, 8, 16);
    return content;
}

+ (UITableViewCell *)valueCellWithTitle:(NSString *)title
                                  value:(NSString *)value
                                 symbol:(NSString *)symbol
                                  color:(UIColor *)color
                             disclosure:(BOOL)disclosure {
    UITableViewCell *cell = [UITableViewCell new];
    UIListContentConfiguration *content =
        [self contentWithTitle:title subtitle:nil symbol:symbol color:color];
    cell.contentConfiguration = content;
    // 统一自绘 accessory：值 + 固定宽度箭头槽，所有行箭头右边缘/大小一致，不错位
    if (value.length > 0 || disclosure) {
        NSMutableArray<UIView *> *parts = [NSMutableArray array];
        if (value.length > 0) {
            UILabel *valueLabel = [UILabel new];
            valueLabel.text = value;
            valueLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            valueLabel.textColor = ABTheme.secondaryTextColor;
            valueLabel.adjustsFontForContentSizeCategory = YES;
            valueLabel.numberOfLines = 0; // 长值换行，不截断也不挤掉标题
            valueLabel.textAlignment = NSTextAlignmentRight;
            [valueLabel.widthAnchor constraintLessThanOrEqualToConstant:180].active = YES;
            [parts addObject:valueLabel];
        }
        if (disclosure) {
            UIImageView *chevron = [[UIImageView alloc] initWithImage:
                [ABTheme symbol:@"chevron.right" pointSize:13
                         weight:UIImageSymbolWeightSemibold]];
            chevron.tintColor = ABTheme.secondaryTextColor;
            chevron.contentMode = UIViewContentModeCenter;
            [chevron.widthAnchor constraintEqualToConstant:14].active = YES;
            [parts addObject:chevron];
        }
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:parts];
        stack.axis = UILayoutConstraintAxisHorizontal;
        stack.spacing = 6;
        stack.alignment = UIStackViewAlignmentCenter;
        CGSize fitting = [stack systemLayoutSizeFittingSize:
            UILayoutFittingCompressedSize];
        stack.frame = CGRectMake(0, 0, fitting.width, MAX(fitting.height, 30));
        cell.accessoryView = stack;
    }
    cell.accessoryType = UITableViewCellAccessoryNone;
    // 分隔线与标题左边缘对齐：16 边距 + 30 图标 + 12 图文间距
    cell.separatorInset = UIEdgeInsetsMake(0, 58, 0, 0);
    return cell;
}

@end

@implementation ABLCSign
+ (NSString *)encode:(NSString *)s {
    NSMutableCharacterSet *allowed = [NSMutableCharacterSet alphanumericCharacterSet];
    [allowed addCharactersInString:@"-._~"];
    return [s stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}
+ (BOOL)importURL:(NSString *)url name:(NSString *)name sha256:(NSString *)sha256 {
    if (![url isKindOfClass:NSString.class] || url.length == 0) return NO;
    if (![name isKindOfClass:NSString.class]) name = nil;
    if (![sha256 isKindOfClass:NSString.class]) sha256 = nil;
    NSString *fileName = name.length > 0 ? name : url.lastPathComponent;
    if (![fileName.lowercaseString hasSuffix:@".ipa"]) fileName = [fileName stringByAppendingString:@".ipa"];
    NSMutableString *link = [NSMutableString stringWithFormat:
        @"loadcontroller://import?url=%@&name=%@", [self encode:url], [self encode:fileName]];
    NSString *hex = [sha256 stringByReplacingOccurrencesOfString:@"sha256:" withString:@""];
    BOOL hexValid = hex.length == 64 &&
        [hex rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:
            @"0123456789abcdefABCDEF"].invertedSet].location == NSNotFound;
    if (hexValid) [link appendFormat:@"&sha256=%@", [self encode:hex.lowercaseString]];
    NSURL *target = [NSURL URLWithString:link];
    if (!target || ![UIApplication.sharedApplication canOpenURL:target]) return NO;
    [UIApplication.sharedApplication openURL:target options:@{} completionHandler:nil];
    return YES;
}
+ (void)presentImportChoiceFromViewController:(UIViewController *)viewController
                                  originalURL:(NSString *)originalURL
                                         name:(NSString *)name
                                       sha256:(NSString *)sha256
                                     onImport:(void (^)(void))onImport
                                   completion:(void (^)(BOOL ok))completion {
    // LCSign 拿到链接后自行下载、失败我们无从得知也没有回退，
    // 所以镜像可用时让用户选传哪条；镜像未开/链接不可代理时
    // 镜像地址与原始链接相同，直接导入不打扰。
    NSString *mirrorURL = [ABMirror proxifiedURLString:originalURL ?: @""];
    void (^doImport)(NSString *) = ^(NSString *url) {
        if (onImport) onImport();
        BOOL ok = [self importURL:url name:name sha256:sha256];
        if (completion) completion(ok);
    };
    if (!viewController || mirrorURL.length == 0 ||
        [mirrorURL isEqualToString:originalURL]) {
        doImport(originalURL);
        return;
    }
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:@"导入 LCSign"
                         message:@"选择传给 LCSign 的下载链接"
                  preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"使用镜像地址导入"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            doImport(mirrorURL);
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"使用原始链接导入"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            doImport(originalURL);
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = viewController.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(
        CGRectGetMidX(viewController.view.bounds),
        CGRectGetMidY(viewController.view.bounds), 1, 1);
    [viewController presentViewController:sheet animated:YES completion:nil];
}
@end

// MARK: - 断点续传下载管理（后台会话 + resumeData 持久化）
// 暂停/取消/失败保存 resumeData；杀进程后后台任务继续或凭记录续传；
// 未完成记录在下载库可见，可继续/删除。
@interface ABDownloadContext : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy, nullable) NSString *fallbackURL;
@property (nonatomic, copy) NSString *fileName;
@property (nonatomic, copy, nullable) NSString *sha256;
@property (nonatomic, copy, nullable) NSString *appName;
@property (nonatomic, copy, nullable) NSString *version;
@property (nonatomic, weak, nullable) UIViewController *viewController;
@property (nonatomic, assign) BOOL shareAfterDownload;
@property (nonatomic, assign) BOOL quiet;
@property (nonatomic, copy, nullable) void (^completion)(ABDownloadedIPA *_Nullable, NSString *_Nullable);
@property (nonatomic, strong, nullable) NSURLSessionDownloadTask *task;
@property (nonatomic, strong, nullable) NSURL *keptURL;
@property (nonatomic, assign) NSInteger httpStatus;
@property (nonatomic, assign) BOOL pausing;
@property (nonatomic, assign) BOOL suppressCompletion;
@property (nonatomic, assign) double lastSavedProgress;
@property (nonatomic, assign) int64_t lastBytes;
@property (nonatomic, assign) NSTimeInterval lastSpeedTime;
@property (nonatomic, assign) double speed; // bytes/s，平滑值
@property (nonatomic, assign) BOOL switching;
@end
@implementation ABDownloadContext
@end

@interface ABDownloadManager : NSObject <NSURLSessionDownloadDelegate>
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, ABDownloadContext *> *byTaskID;
@property (nonatomic, strong) NSMutableDictionary<NSString *, ABDownloadContext *> *byKey;
@property (nonatomic, copy, nullable) void (^backgroundCompletion)(void);
+ (instancetype)shared;
- (void)startContext:(ABDownloadContext *)context;
- (void)pauseKey:(NSString *)key;
- (NSArray<NSDictionary *> *)incompleteRecords;
- (void)resumeKey:(NSString *)key fromViewController:(UIViewController *)vc;
- (void)deleteKey:(NSString *)key;
- (BOOL)switchKey:(NSString *)key toPrefix:(NSString *)prefix;
@end

@implementation ABDownloadManager
+ (instancetype)shared {
    static ABDownloadManager *manager; static dispatch_once_t once;
    dispatch_once(&once, ^{ manager = [ABDownloadManager new]; });
    return manager;
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _byTaskID = [NSMutableDictionary dictionary];
        _byKey = [NSMutableDictionary dictionary];
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration
            backgroundSessionConfigurationWithIdentifier:
                @"app.altbridge.client.downloads"];
        config.HTTPMaximumConnectionsPerHost = 1;
        config.timeoutIntervalForRequest = 30;
        config.sessionSendsLaunchEvents = YES;
        NSOperationQueue *queue = [NSOperationQueue new];
        queue.maxConcurrentOperationCount = 1;
        _session = [NSURLSession sessionWithConfiguration:config
                                                 delegate:self
                                            delegateQueue:queue];
        [self reattachTasks];
    }
    return self;
}
- (NSString *)resumeDirectory {
    NSString *base = NSSearchPathForDirectoriesInDomains(
        NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [base stringByAppendingPathComponent:@"ABResumeDownloads"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir
        withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}
- (NSString *)recordsPath {
    return [[self resumeDirectory]
        stringByAppendingPathComponent:@"records.json"];
}
- (NSMutableDictionary *)loadRecords {
    NSData *data = [NSData dataWithContentsOfFile:[self recordsPath]];
    id json = data ? [NSJSONSerialization JSONObjectWithData:data
        options:NSJSONReadingMutableContainers error:nil] : nil;
    return [json isKindOfClass:NSMutableDictionary.class]
        ? json : [NSMutableDictionary dictionary];
}
- (void)saveRecords:(NSDictionary *)records {
    NSData *data = [NSJSONSerialization dataWithJSONObject:records
        options:0 error:nil];
    [data writeToFile:[self recordsPath] atomically:YES];
}
- (NSString *)resumeDataPathForRecord:(NSDictionary *)record {
    NSString *rid = record[@"id"];
    if (![rid isKindOfClass:NSString.class] || rid.length == 0) return nil;
    return [[self resumeDirectory] stringByAppendingPathComponent:
        [rid stringByAppendingPathExtension:@"resume"]];
}
- (void)saveRecordForContext:(ABDownloadContext *)context
                    progress:(double)progress {
    NSMutableDictionary *records = [self loadRecords];
    NSMutableDictionary *record = [records[context.key] mutableCopy]
        ?: [NSMutableDictionary dictionary];
    if (!record[@"id"]) record[@"id"] = NSUUID.UUID.UUIDString;
    record[@"key"] = context.key;
    record[@"url"] = context.url;
    if (context.fallbackURL) record[@"fallbackURL"] = context.fallbackURL;
    else [record removeObjectForKey:@"fallbackURL"];
    record[@"fileName"] = context.fileName;
    if (context.sha256) record[@"sha256"] = context.sha256;
    if (context.appName) record[@"appName"] = context.appName;
    if (context.version) record[@"version"] = context.version;
    record[@"progress"] = @(MAX(0, MIN(1, progress)));
    if (context.task.countOfBytesReceived > 0)
        record[@"written"] = @(context.task.countOfBytesReceived);
    if (context.task.countOfBytesExpectedToReceive > 0)
        record[@"expected"] =
            @(context.task.countOfBytesExpectedToReceive);
    record[@"updatedAt"] = @(NSDate.date.timeIntervalSince1970);
    records[context.key] = record;
    [self saveRecords:records];
    context.lastSavedProgress = progress;
}
- (void)deleteRecordForKey:(NSString *)key {
    NSMutableDictionary *records = [self loadRecords];
    NSDictionary *record = records[key];
    NSString *path = [self resumeDataPathForRecord:record];
    if (path) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    [records removeObjectForKey:key];
    [self saveRecords:records];
}
- (void)reattachTasks {
    __weak typeof(self) weakSelf = self;
    [self.session getAllTasksWithCompletionHandler:
        ^(NSArray<__kindof NSURLSessionTask *> *tasks) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSDictionary *records = [weakSelf loadRecords];
            for (NSURLSessionTask *task in tasks) {
                if (![task isKindOfClass:NSURLSessionDownloadTask.class])
                    continue;
                NSString *key = task.taskDescription;
                NSDictionary *record = records[key];
                if (!record || weakSelf.byKey[key]) continue;
                ABDownloadContext *context = [ABDownloadContext new];
                context.key = key;
                context.url = record[@"url"];
                context.fallbackURL = record[@"fallbackURL"];
                context.fileName = record[@"fileName"] ?: @"app.ipa";
                context.sha256 = record[@"sha256"];
                context.appName = record[@"appName"];
                context.version = record[@"version"];
                context.quiet = YES;
                context.task = (NSURLSessionDownloadTask *)task;
                weakSelf.byKey[key] = context;
                weakSelf.byTaskID[@(task.taskIdentifier)] = context;
                double progress = task.countOfBytesExpectedToReceive > 0
                    ? (double)task.countOfBytesReceived /
                      (double)task.countOfBytesExpectedToReceive
                    : [record[@"progress"] doubleValue];
                ABDownloadStates()[key] =
                    [@{@"task": task, @"progress": @(progress)} mutableCopy];
                ABDownloadStateChanged(key);
            }
        });
    }];
}
- (void)startContext:(ABDownloadContext *)context {
    if (self.byKey[context.key]) return; // 已在下载
    NSDictionary *record = [self loadRecords][context.key];
    NSData *resumeData = nil;
    if ([record[@"url"] isEqualToString:context.url]) {
        NSString *path = [self resumeDataPathForRecord:record];
        if (path) resumeData = [NSData dataWithContentsOfFile:path];
    }
    NSURLSessionDownloadTask *task = resumeData.length > 0
        ? [self.session downloadTaskWithResumeData:resumeData]
        : [self.session downloadTaskWithURL:
              [NSURL URLWithString:context.url]];
    task.taskDescription = context.key;
    context.task = task;
    self.byKey[context.key] = context;
    self.byTaskID[@(task.taskIdentifier)] = context;
    double progress = [record[@"progress"] doubleValue];
    ABDownloadStates()[context.key] =
        [@{@"task": task, @"progress": @(resumeData ? progress : 0)}
            mutableCopy];
    [self saveRecordForContext:context
                      progress:resumeData ? progress : 0];
    ABDownloadStateChanged(context.key);
    [task resume];
}
- (void)finishContext:(ABDownloadContext *)context {
    [self.byKey removeObjectForKey:context.key];
    if (context.task)
        [self.byTaskID removeObjectForKey:@(context.task.taskIdentifier)];
    [ABDownloadStates() removeObjectForKey:context.key];
    ABDownloadStateChanged(context.key);
}
- (void)pauseKey:(NSString *)key {
    ABDownloadContext *context = self.byKey[key];
    if (!context) return;
    context.pausing = YES;
    __weak typeof(self) weakSelf = self;
    [context.task cancelByProducingResumeData:^(NSData *resumeData) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (resumeData.length > 0) {
                NSDictionary *record = [weakSelf loadRecords][key];
                NSString *path = [weakSelf resumeDataPathForRecord:record];
                if (path) [resumeData writeToFile:path atomically:YES];
            }
            [weakSelf finishContext:context];
            if (!context.suppressCompletion) {
                if (!context.quiet && context.viewController)
                    [ABToast show:@"已暂停，可在「我的 → 已下载」继续"
                           inView:context.viewController.view];
                if (context.completion)
                    context.completion(nil, @"已取消下载");
            }
        });
    }];
}
- (NSArray<NSDictionary *> *)incompleteRecords {
    NSMutableArray *result = [NSMutableArray array];
    NSDictionary *records = [self loadRecords];
    for (NSString *key in records) {
        NSMutableDictionary *record = [records[key] mutableCopy];
        if (![record isKindOfClass:NSMutableDictionary.class]) continue;
        NSDictionary *state = ABDownloadStates()[key];
        record[@"running"] = @(state != nil);
        if (state) {
            record[@"progress"] = state[@"progress"] ?: @0;
            record[@"written"] = state[@"written"] ?: @0;
            record[@"expected"] = state[@"expected"] ?: @0;
            record[@"speed"] = state[@"speed"] ?: @0;
        }
        // 原始链接（切换节点/判断可否走镜像用）：镜像下载时 fallback 即原始
        record[@"originalURL"] = record[@"fallbackURL"] ?: record[@"url"] ?: @"";
        [result addObject:record];
    }
    [result sortUsingComparator:^NSComparisonResult(
        NSDictionary *a, NSDictionary *b) {
        return [b[@"updatedAt"] compare:a[@"updatedAt"]];
    }];
    return result;
}
- (void)resumeKey:(NSString *)key fromViewController:(UIViewController *)vc {
    NSDictionary *record = [self loadRecords][key];
    if (!record || self.byKey[key]) return;
    ABDownloadContext *context = [ABDownloadContext new];
    context.key = key;
    context.url = record[@"url"];
    context.fallbackURL = record[@"fallbackURL"];
    context.fileName = record[@"fileName"] ?: @"app.ipa";
    context.sha256 = record[@"sha256"];
    context.appName = record[@"appName"];
    context.version = record[@"version"];
    context.viewController = vc;
    [self startContext:context];
}

/// 把 resumeData 里归档请求的 URL 换成新节点地址，Range 偏移
/// （已下载字节/临时文件）保持不变，续传不清零。解析失败返回原数据
/// （仍按旧节点续传，不丢进度）。
- (NSData *)resumeData:(NSData *)data retargetedToURL:(NSString *)urlString {
    if (data.length == 0 || urlString.length == 0) return data;
    id plist = [NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListMutableContainersAndLeaves
         format:nil error:nil];
    if (![plist isKindOfClass:NSMutableDictionary.class]) return data;
    BOOL changed = NO;
    for (NSString *key in @[@"NSURLSessionResumeCurrentRequest",
                            @"NSURLSessionResumeOriginalRequest"]) {
        id archived = plist[key];
        if (![archived isKindOfClass:NSData.class]) continue;
        NSURLRequest *request = nil;
        @try {
            request = [NSKeyedUnarchiver
                unarchivedObjectOfClass:NSURLRequest.class
                               fromData:archived error:nil];
        } @catch (NSException *e) { request = nil; }
        if (!request) continue;
        NSMutableURLRequest *mutable = [request mutableCopy];
        mutable.URL = [NSURL URLWithString:urlString];
        NSData *rearchived = [NSKeyedArchiver
            archivedDataWithRootObject:mutable
                requiringSecureCoding:NO error:nil];
        if (rearchived.length > 0) {
            plist[key] = rearchived;
            changed = YES;
        }
    }
    if (!changed) return data;
    NSData *result = [NSPropertyListSerialization
        dataWithPropertyList:plist
                      format:NSPropertyListBinaryFormat_v1_0
                     options:0 error:nil];
    return result.length > 0 ? result : data;
}

/// 切换加速节点：prefix 为 nil = 直连原始链接。
/// 运行中先暂停取 resumeData 改 URL 再续传；已暂停只改记录，
/// 下次继续时走新节点。原始链接非 GitHub 系返回 NO。
- (BOOL)switchKey:(NSString *)key toPrefix:(NSString *)prefix {
    NSDictionary *record = [self loadRecords][key];
    if (!record) return NO;
    NSString *original = record[@"fallbackURL"] ?: record[@"url"];
    if (![ABMirror isProxiableURLString:original]) return NO;
    NSString *newURL = prefix.length > 0
        ? [[ABMirror normalizedPrefix:prefix]
              stringByAppendingString:original]
        : original;
    if ([newURL isEqualToString:record[@"url"]]) return YES;
    ABDownloadContext *context = self.byKey[key];
    if (!context) {
        // 已暂停：改记录 + 改写已有 resumeData 的 URL
        NSMutableDictionary *records = [self loadRecords];
        NSMutableDictionary *updated = [records[key] mutableCopy];
        updated[@"url"] = newURL;
        if (prefix.length > 0) updated[@"fallbackURL"] = original;
        else [updated removeObjectForKey:@"fallbackURL"];
        records[key] = updated;
        [self saveRecords:records];
        NSString *path = [self resumeDataPathForRecord:updated];
        NSData *data = path ? [NSData dataWithContentsOfFile:path] : nil;
        if (data.length > 0)
            [[self resumeData:data retargetedToURL:newURL]
                writeToFile:path atomically:YES];
        ABDownloadStateChanged(key);
        return YES;
    }
    if (context.switching) return YES;
    context.switching = YES;
    context.pausing = YES;
    context.suppressCompletion = YES;
    __weak typeof(self) weakSelf = self;
    [context.task cancelByProducingResumeData:^(NSData *resumeData) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf finishContext:context];
            NSMutableDictionary *records = [weakSelf loadRecords];
            NSMutableDictionary *updated =
                [records[key] mutableCopy] ?: [NSMutableDictionary dictionary];
            updated[@"url"] = newURL;
            if (prefix.length > 0) updated[@"fallbackURL"] = original;
            else [updated removeObjectForKey:@"fallbackURL"];
            records[key] = updated;
            [weakSelf saveRecords:records];
            NSString *path = [weakSelf resumeDataPathForRecord:updated];
            if (path && resumeData.length > 0)
                [[weakSelf resumeData:resumeData retargetedToURL:newURL]
                    writeToFile:path atomically:YES];
            ABDownloadContext *next = [ABDownloadContext new];
            next.key = key;
            next.url = newURL;
            next.fallbackURL = prefix.length > 0 ? original : nil;
            next.fileName = context.fileName;
            next.sha256 = context.sha256;
            next.appName = context.appName;
            next.version = context.version;
            next.viewController = context.viewController;
            next.shareAfterDownload = context.shareAfterDownload;
            next.quiet = context.quiet;
            next.completion = context.completion;
            [weakSelf startContext:next];
            if (!next.quiet && next.viewController)
                [ABToast show:prefix.length > 0
                    ? @"已切换镜像节点，继续下载"
                    : @"已切换直连，继续下载"
                       inView:next.viewController.view];
        });
    }];
    return YES;
}
- (void)deleteKey:(NSString *)key {
    ABDownloadContext *context = self.byKey[key];
    if (context) {
        context.suppressCompletion = YES;
        context.pausing = YES;
        [context.task cancel];
        [self finishContext:context];
    }
    [self deleteRecordForKey:key];
    ABDownloadStateChanged(key);
}
#pragma mark NSURLSessionDownloadDelegate
- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)task
      didWriteData:(int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpected {
    ABDownloadContext *context = self.byTaskID[@(task.taskIdentifier)];
    if (!context) return;
    double progress = totalBytesExpected > 0
        ? (double)totalBytesWritten / (double)totalBytesExpected : 0;
    // 速度：1 秒窗口采样 + 指数平滑，避免数字乱跳
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (context.lastSpeedTime == 0) {
        context.lastSpeedTime = now;
        context.lastBytes = totalBytesWritten;
    } else if (now - context.lastSpeedTime >= 1.0) {
        double instant = (double)(totalBytesWritten - context.lastBytes) /
            (now - context.lastSpeedTime);
        context.speed = context.speed > 0
            ? context.speed * 0.6 + instant * 0.4 : instant;
        context.lastSpeedTime = now;
        context.lastBytes = totalBytesWritten;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableDictionary *state = ABDownloadStates()[context.key];
        if (state) {
            BOOL changed =
                fabs([state[@"progress"] doubleValue] - progress) > 0.003 ||
                [state[@"speed"] doubleValue] != context.speed;
            state[@"progress"] = @(progress);
            state[@"written"] = @(totalBytesWritten);
            state[@"expected"] = @(totalBytesExpected);
            state[@"speed"] = @(context.speed);
            if (changed) ABDownloadStateChanged(context.key);
        }
        if (fabs(progress - context.lastSavedProgress) > 0.05)
            [self saveRecordForContext:context progress:progress];
    });
}
- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)task
didFinishDownloadingToURL:(NSURL *)location {
    ABDownloadContext *context = self.byTaskID[@(task.taskIdentifier)];
    if (!context) return;
    if ([task.response isKindOfClass:NSHTTPURLResponse.class])
        context.httpStatus = [(NSHTTPURLResponse *)task.response statusCode];
    NSURL *kept = [NSURL fileURLWithPath:[NSTemporaryDirectory()
        stringByAppendingPathComponent:[NSString stringWithFormat:
            @"ab-dl-%@", NSUUID.UUID.UUIDString]]];
    if ([NSFileManager.defaultManager moveItemAtURL:location
                                              toURL:kept error:nil])
        context.keptURL = kept;
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    ABDownloadContext *context = self.byTaskID[@(task.taskIdentifier)];
    if (!context || context.pausing) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *failure = nil;
        ABDownloadedIPA *item = nil;
        BOOL cancelled = error.code == NSURLErrorCancelled;
        if (!error && context.httpStatus > 0 &&
            (context.httpStatus < 200 || context.httpStatus >= 300))
            failure = [NSString stringWithFormat:@"下载失败（HTTP %ld）",
                (long)context.httpStatus];
        if (!failure && (error || !context.keptURL))
            failure = cancelled ? @"已取消下载"
                : (error.localizedDescription ?: @"下载失败");
        if (!failure) {
            NSFileHandle *handle = [NSFileHandle
                fileHandleForReadingFromURL:context.keptURL error:nil];
            NSData *magic = [handle readDataOfLength:4];
            [handle closeFile];
            const unsigned char *bytes = magic.bytes;
            BOOL isZip = magic.length == 4 && bytes[0] == 'P' &&
                bytes[1] == 'K' &&
                ((bytes[2] == 3 && bytes[3] == 4) ||
                 (bytes[2] == 5 && bytes[3] == 6) ||
                 (bytes[2] == 7 && bytes[3] == 8));
            if (!isZip) failure = @"下载内容不是 IPA，已取消";
        }
        if (!failure) {
            NSError *storeError = nil;
            item = [ABDownloadLibrary
                storeDownloadedFileAtURL:context.keptURL
                                    name:context.fileName
                          expectedSHA256:context.sha256
                                 appName:context.appName
                                 version:context.version
                               sourceURL:context.fallbackURL ?: context.url
                                   error:&storeError];
            if (!item)
                failure = storeError.localizedDescription
                    ?: @"保存到下载库失败";
        }
        if (context.keptURL)
            [NSFileManager.defaultManager removeItemAtURL:context.keptURL
                                                    error:nil];
        // 失败保存 resumeData 供续传（镜像失败改直连时除外，换 URL 重下）
        NSData *resumeData = error.userInfo[
            NSURLSessionDownloadTaskResumeData];
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf finishContext:context];
            if (item) {
                [weakSelf deleteRecordForKey:context.key];
                UIViewController *vc = context.viewController;
                // IPA 预检：包内版本与标注不一致 / 解析不到 / 最低系统高于当前
                // 才弹窗，一致静默直通（与插件 1.4.23 同口径）
                NSMutableArray<NSString *> *warnings = [NSMutableArray array];
                NSString *expectedVer = ABCleanVersionString(context.version);
                NSString *actualVer = ABCleanVersionString(item.version);
                if (expectedVer.length > 0 && actualVer.length > 0 &&
                    ![expectedVer isEqualToString:actualVer])
                    [warnings addObject:[NSString stringWithFormat:
                        @"标注版本 v%@，包内实际 v%@", expectedVer, actualVer]];
                if (item.bundleIdentifier.length == 0)
                    [warnings addObject:@"无法解析包内信息，文件可能不完整"];
                if (item.minimumOSVersion.length > 0 &&
                    [item.minimumOSVersion compare:UIDevice.currentDevice.systemVersion
                        options:NSNumericSearch] == NSOrderedDescending)
                    [warnings addObject:[NSString stringWithFormat:
                        @"需要 iOS %@ 或更高版本（当前 %@）",
                        item.minimumOSVersion, UIDevice.currentDevice.systemVersion]];
                if (warnings.count > 0 && vc && !context.quiet) {
                    UIAlertController *alert = [UIAlertController
                        alertControllerWithTitle:@"安装前预检"
                        message:[warnings componentsJoinedByString:@"\n"]
                        preferredStyle:UIAlertControllerStyleAlert];
                    [alert addAction:[UIAlertAction actionWithTitle:@"仍要继续"
                        style:UIAlertActionStyleDefault
                        handler:^(UIAlertAction *_) {
                            if (context.completion) {
                                context.completion(item, nil); return;
                            }
                            if (!context.shareAfterDownload) {
                                [ABToast show:@"已下载到本地，可在「我的 → 已下载」查看"
                                        inView:vc.view];
                                return;
                            }
                            UIActivityViewController *share =
                                [[UIActivityViewController alloc]
                                    initWithActivityItems:
                                        @[[NSURL fileURLWithPath:item.filePath]]
                                    applicationActivities:nil];
                            share.popoverPresentationController.sourceView = vc.view;
                            share.popoverPresentationController.sourceRect = CGRectMake(
                                CGRectGetMidX(vc.view.bounds),
                                CGRectGetMidY(vc.view.bounds), 1, 1);
                            [vc presentViewController:share animated:YES completion:nil];
                        }]];
                    [alert addAction:[UIAlertAction actionWithTitle:@"取消并删除"
                        style:UIAlertActionStyleDestructive
                        handler:^(UIAlertAction *_) {
                            [ABDownloadLibrary deleteItem:item];
                            if (context.completion)
                                context.completion(nil, @"预检取消，已删除下载文件");
                        }]];
                    [vc presentViewController:alert animated:YES completion:nil];
                    return;
                }
                if (vc) [ABTheme successHaptic];
                if (context.completion) { context.completion(item, nil); return; }
                if (!vc) return;
                if (!context.shareAfterDownload) {
                    [ABToast show:item.sha256Verified
                        ? @"已下载到本地（SHA256 校验通过）"
                        : @"已下载到本地，可在「我的 → 已下载」查看"
                           inView:vc.view];
                    return;
                }
                UIActivityViewController *share =
                    [[UIActivityViewController alloc]
                        initWithActivityItems:
                            @[[NSURL fileURLWithPath:item.filePath]]
                        applicationActivities:nil];
                share.popoverPresentationController.sourceView = vc.view;
                share.popoverPresentationController.sourceRect = CGRectMake(
                    CGRectGetMidX(vc.view.bounds),
                    CGRectGetMidY(vc.view.bounds), 1, 1);
                [vc presentViewController:share animated:YES completion:nil];
                return;
            }
            if (!cancelled && context.fallbackURL.length > 0 &&
                context.viewController) {
                if (!context.quiet)
                    [ABToast show:@"镜像下载异常，改直连重试…"
                           inView:context.viewController.view];
                [weakSelf deleteRecordForKey:context.key];
                ABDownloadContext *retry = [ABDownloadContext new];
                retry.key = context.key;
                retry.url = context.fallbackURL;
                retry.fileName = context.fileName;
                retry.sha256 = context.sha256;
                retry.appName = context.appName;
                retry.version = context.version;
                retry.viewController = context.viewController;
                retry.shareAfterDownload = context.shareAfterDownload;
                retry.quiet = context.quiet;
                retry.completion = context.completion;
                [weakSelf startContext:retry];
                return;
            }
            if (resumeData.length > 0) {
                NSDictionary *record = [weakSelf loadRecords][context.key];
                NSString *path = [weakSelf resumeDataPathForRecord:record];
                if (path) [resumeData writeToFile:path atomically:YES];
            }
            if (!context.quiet && context.viewController)
                [ABToast show:cancelled
                    ? @"已暂停，可在「我的 → 已下载」继续"
                    : [NSString stringWithFormat:@"%@，可在「我的 → 已下载」继续",
                          failure ?: @"下载失败"]
                       inView:context.viewController.view];
            if (context.completion)
                context.completion(nil, failure ?: @"下载失败");
        });
    });
}
- (void)URLSessionDidFinishEventsForBackgroundURLSession:
        (NSURLSession *)session {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.backgroundCompletion) {
            void (^handler)(void) = self.backgroundCompletion;
            self.backgroundCompletion = nil;
            handler();
        }
    });
}
@end

@implementation ABIPAShare
+ (void)warmUpDownloads { (void)[ABDownloadManager shared]; }
+ (void)handleBackgroundSessionEventsWithCompletion:(void (^)(void))completion {
    [ABDownloadManager shared].backgroundCompletion = completion;
}
+ (void)cancelDownloadForKey:(NSString *)key {
    if (key.length == 0) return;
    [[ABDownloadManager shared] pauseKey:key];
}
+ (NSArray<NSDictionary *> *)incompleteDownloads {
    return [[ABDownloadManager shared] incompleteRecords];
}
+ (void)resumeDownloadForKey:(NSString *)key
          fromViewController:(UIViewController *)vc {
    [[ABDownloadManager shared] resumeKey:key fromViewController:vc];
}
+ (void)deleteIncompleteDownloadForKey:(NSString *)key {
    [[ABDownloadManager shared] deleteKey:key];
}
+ (void)pauseAllDownloads {
    for (NSDictionary *record in [self incompleteDownloads])
        if ([record[@"running"] boolValue])
            [self cancelDownloadForKey:record[@"key"]];
}
+ (void)resumeAllDownloadsFromViewController:(UIViewController *)vc {
    for (NSDictionary *record in [self incompleteDownloads])
        if (![record[@"running"] boolValue])
            [self resumeDownloadForKey:record[@"key"]
                    fromViewController:vc];
}
+ (void)deleteAllIncompleteDownloads {
    for (NSDictionary *record in [self incompleteDownloads])
        [self deleteIncompleteDownloadForKey:record[@"key"]];
}
+ (BOOL)switchDownloadForKey:(NSString *)key
                    toPrefix:(NSString *)prefix {
    if (key.length == 0) return NO;
    return [[ABDownloadManager shared] switchKey:key toPrefix:prefix];
}


+ (void)shareFrom:(UIViewController *)vc url:(NSString *)url name:(NSString *)name {
    [self downloadFrom:vc url:url fallbackURL:nil name:name sha256:nil
               appName:nil version:nil shareAfterDownload:YES];
}

+ (void)shareFrom:(UIViewController *)vc
              url:(NSString *)url
      fallbackURL:(nullable NSString *)fallbackURL
             name:(nullable NSString *)name {
    [self downloadFrom:vc url:url fallbackURL:fallbackURL name:name sha256:nil
               appName:nil version:nil shareAfterDownload:YES];
}

+ (void)downloadFrom:(UIViewController *)vc
                 url:(NSString *)url
         fallbackURL:(nullable NSString *)fallbackURL
                name:(nullable NSString *)name
              sha256:(nullable NSString *)sha256
             appName:(nullable NSString *)appName
             version:(nullable NSString *)version
   shareAfterDownload:(BOOL)shareAfterDownload {
    [self downloadFrom:vc url:url fallbackURL:fallbackURL name:name
                sha256:sha256 appName:appName version:version
    shareAfterDownload:shareAfterDownload quiet:NO completion:nil];
}

+ (void)downloadFrom:(UIViewController *)vc
                 url:(NSString *)url
         fallbackURL:(nullable NSString *)fallbackURL
                name:(nullable NSString *)name
              sha256:(nullable NSString *)sha256
             appName:(nullable NSString *)appName
             version:(nullable NSString *)version
          completion:(void (^)(ABDownloadedIPA *_Nullable,
                               NSString *_Nullable))completion {
    [self downloadFrom:vc url:url fallbackURL:fallbackURL name:name
                sha256:sha256 appName:appName version:version
               quiet:NO completion:completion];
}

+ (void)downloadFrom:(UIViewController *)vc
                 url:(NSString *)url
         fallbackURL:(nullable NSString *)fallbackURL
                name:(nullable NSString *)name
              sha256:(nullable NSString *)sha256
             appName:(nullable NSString *)appName
             version:(nullable NSString *)version
               quiet:(BOOL)quiet
          completion:(void (^)(ABDownloadedIPA *_Nullable,
                               NSString *_Nullable))completion {
    [self downloadFrom:vc url:url fallbackURL:fallbackURL name:name
                sha256:sha256 appName:appName version:version
    shareAfterDownload:NO quiet:quiet completion:completion];
}

+ (void)downloadFrom:(UIViewController *)vc
                 url:(NSString *)url
         fallbackURL:(nullable NSString *)fallbackURL
                name:(nullable NSString *)name
              sha256:(nullable NSString *)sha256
             appName:(nullable NSString *)appName
             version:(nullable NSString *)version
   shareAfterDownload:(BOOL)shareAfterDownload
               quiet:(BOOL)quiet
          completion:(void (^)(ABDownloadedIPA *_Nullable,
                               NSString *_Nullable))completion {
    if (!vc || ![url isKindOfClass:NSString.class] || url.length == 0) {
        if (completion) completion(nil, @"下载链接无效");
        return;
    }
    if (![fallbackURL isKindOfClass:NSString.class] ||
        [fallbackURL isEqualToString:url])
        fallbackURL = nil;
    if (![name isKindOfClass:NSString.class]) name = nil;
    NSURL *u = [NSURL URLWithString:url];
    NSString *scheme = u.scheme.lowercaseString;
    if (!u || (![scheme isEqualToString:@"http"] &&
               ![scheme isEqualToString:@"https"])) {
        if (!quiet) [ABToast show:@"下载链接无效" inView:vc.view];
        if (completion) completion(nil, @"下载链接无效");
        return;
    }
    NSString *fileName = name.length > 0 ? name.lastPathComponent
                                         : u.lastPathComponent;
    if (fileName.length == 0) fileName = @"app";
    if (![fileName.lowercaseString hasSuffix:@".ipa"])
        fileName = [fileName stringByAppendingString:@".ipa"];
    ABDownloadContext *context = [ABDownloadContext new];
    context.key = fallbackURL.length > 0 ? fallbackURL : url;
    context.url = url;
    context.fallbackURL = fallbackURL;
    context.fileName = fileName;
    context.sha256 = sha256;
    context.appName = appName;
    context.version = version;
    context.viewController = vc;
    context.shareAfterDownload = shareAfterDownload;
    context.quiet = quiet;
    context.completion = completion;
    // 有未完成记录时自动断点续传（resumeData 在 startContext 内取）
    [[ABDownloadManager shared] startContext:context];
}

@end

/// 自更新专用弹窗：新版本号 + 更新内容（Release body，Markdown 渲染）
/// + 下载进度条全在一个 sheet 里；下载中弹窗可见、不可下滑关闭、
/// 可取消；导入 LCSign 在下载前即可选（传链接，LCSign 自行下载），
/// 与下载到本地后分享区分。
/// 不再走普通应用的获取流程（进度只在小按钮上、文件混进下载库找不到）。
typedef NS_ENUM(NSInteger, ABSelfUpdateState) {
    ABSelfUpdateStatePrompt,
    ABSelfUpdateStateDownloading,
    ABSelfUpdateStateDownloaded,
    ABSelfUpdateStateFailed,
};

@interface ABSelfUpdateViewController : UIViewController
@property (nonatomic, strong) ABSourceApp *app;
@property (nonatomic, copy) NSString *latestVersion;
@property (nonatomic, copy) NSString *currentVersion;
@property (nonatomic, assign) BOOL autoStart;
@property (nonatomic, assign) ABSelfUpdateState state;
@property (nonatomic, strong, nullable) ABDownloadedIPA *downloadedItem;
@property (nonatomic, copy, nullable) NSString *effectiveURL;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIProgressView *progressView;
@property (nonatomic, strong) UIButton *primaryButton;
@property (nonatomic, strong) UIButton *secondaryButton;
@property (nonatomic, strong) UIButton *tertiaryButton;
@property (nonatomic, strong) UIButton *quaternaryButton;
@property (nonatomic, strong) NSLayoutConstraint *secondaryHeightConstraint;
@property (nonatomic, strong) UIStackView *minorRow;
@end

@implementation ABSelfUpdateViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    // 真模态（Allen 要求）：半透明遮罩 + 居中圆角卡片，
    // 点遮罩/弹窗外区域不关闭，必须选弹窗内操作（更新/稍后/跳过等）
    self.modalInPresentation = YES;
    self.view.backgroundColor = [UIColor.blackColor
        colorWithAlphaComponent:0.45];
    UIView *card = [UIView new];
    card.backgroundColor = UIColor.systemBackgroundColor;
    card.layer.cornerRadius = 24;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.clipsToBounds = YES;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:card];
    ABAppVersion *version = self.app.latestVersion;

    ABIconView *icon = [ABIconView new];
    NSString *iconURL = self.app.iconURL.length > 0
        ? self.app.iconURL : ABAltBridgeIconURLString;
    [icon setIconURL:[NSURL URLWithString:iconURL]
                name:@"Alxa" tintHex:self.app.tintColor];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [icon.widthAnchor constraintEqualToConstant:44].active = YES;
    [icon.heightAnchor constraintEqualToConstant:44].active = YES;

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = @"Alxa 有新版本";
    titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle3];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.numberOfLines = 0;
    titleLabel.textAlignment = NSTextAlignmentCenter;

    UILabel *versionLabel = [UILabel new];
    NSMutableString *versionText = [NSMutableString stringWithFormat:
        @"当前 %@  →  最新 %@", self.currentVersion, self.latestVersion];
    if (version.size > 0)
        [versionText appendFormat:@"  ·  %@", [ABTheme formatBytes:version.size]];
    versionLabel.text = versionText;
    versionLabel.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    versionLabel.textColor = ABTheme.secondaryTextColor;
    versionLabel.adjustsFontForContentSizeCategory = YES;
    versionLabel.numberOfLines = 0;
    versionLabel.textAlignment = NSTextAlignmentCenter;

    UILabel *notesTitle = [UILabel new];
    notesTitle.text = @"更新内容";
    notesTitle.font = [UIFontMetrics.defaultMetrics
        scaledFontForFont:[UIFont systemFontOfSize:15
                                            weight:UIFontWeightBold]];
    notesTitle.adjustsFontForContentSizeCategory = YES;
    notesTitle.numberOfLines = 0;

    NSString *notes = [version.localizedDescription
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (notes.length == 0)
        notes = [self.app.localizedDescription
            stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // Release body 常自带「## 更新内容」标题，与弹窗标题重复：剥掉首行
    // 同义标题及其后的分隔线，只留弹窗自己的标题
    {
        NSMutableArray<NSString *> *lines =
            [[notes componentsSeparatedByString:@"\n"] mutableCopy];
        while (lines.count > 0 &&
               [lines.firstObject stringByTrimmingCharactersInSet:
                   NSCharacterSet.whitespaceCharacterSet].length == 0)
            [lines removeObjectAtIndex:0];
        if (lines.count > 0) {
            NSString *first = [lines.firstObject
                stringByTrimmingCharactersInSet:
                    NSCharacterSet.whitespaceCharacterSet];
            NSString *heading = [first stringByTrimmingCharactersInSet:
                [NSCharacterSet characterSetWithCharactersInString:@"#* \t"]];
            if ([first hasPrefix:@"#"] &&
                ([heading isEqualToString:@"更新内容"] ||
                 [heading isEqualToString:@"更新说明"] ||
                 [heading.lowercaseString isEqualToString:@"what's new"] ||
                 [heading.lowercaseString isEqualToString:@"changelog"])) {
                [lines removeObjectAtIndex:0];
                while (lines.count > 0) {
                    NSString *next = [lines.firstObject
                        stringByTrimmingCharactersInSet:
                            NSCharacterSet.whitespaceCharacterSet];
                    if (next.length == 0 ||
                        [next isEqualToString:@"---"] ||
                        [next isEqualToString:@"***"] ||
                        [next isEqualToString:@"___"])
                        [lines removeObjectAtIndex:0];
                    else break;
                }
                notes = [[lines componentsJoinedByString:@"\n"]
                    stringByTrimmingCharactersInSet:
                        NSCharacterSet.whitespaceAndNewlineCharacterSet];
            }
        }
    }
    if (notes.length == 0) notes = @"本次更新未提供更新说明。";
    ABMarkdownTextView *notesView = [[ABMarkdownTextView alloc]
        initWithMarkdown:notes
                baseFont:[UIFont preferredFontForTextStyle:
                    UIFontTextStyleFootnote]];

    self.progressView = [[UIProgressView alloc]
        initWithProgressViewStyle:UIProgressViewStyleDefault];
        self.progressView.accessibilityLabel = @"下载进度";
    
    self.progressView.progressTintColor = ABTheme.accentColor;
    self.progressView.hidden = YES;
    self.progressView.translatesAutoresizingMaskIntoConstraints = NO;

    self.statusLabel = [UILabel new];
    self.statusLabel.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.statusLabel.textColor = ABTheme.secondaryTextColor;
    self.statusLabel.adjustsFontForContentSizeCategory = YES;
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.hidden = YES;

    UIStackView *headerStack = [[UIStackView alloc]
        initWithArrangedSubviews:@[icon, titleLabel, versionLabel]];
    headerStack.axis = UILayoutConstraintAxisVertical;
    headerStack.alignment = UIStackViewAlignmentCenter;
    headerStack.spacing = 4;

    // 图标/标题/版本号/更新内容标题固定，只有更新详情正文在
    // 固定上限高度内滚动（Allen 要求），按钮区同样固定
    headerStack.translatesAutoresizingMaskIntoConstraints = NO;
    notesTitle.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:headerStack];
    [card addSubview:notesTitle];
    UIScrollView *scrollView = [UIScrollView new];
    scrollView.alwaysBounceVertical = YES;
    scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    notesView.translatesAutoresizingMaskIntoConstraints = NO;
    [scrollView addSubview:notesView];
    [card addSubview:scrollView];
    UIStackView *statusStack = [[UIStackView alloc]
        initWithArrangedSubviews:@[self.progressView, self.statusLabel]];
    statusStack.axis = UILayoutConstraintAxisVertical;
    statusStack.spacing = 6;
    statusStack.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:statusStack];

    self.primaryButton = [self buttonWithTag:0];
    self.secondaryButton = [self buttonWithTag:1];
    self.tertiaryButton = [self buttonWithTag:2];
    self.quaternaryButton = [self buttonWithTag:3];
    // 「稍后 / 跳过此版本」是次要动作：左右并排一行小字，
    // 不再各占一整行把弹窗拉高（Allen 反馈）
    UIStackView *minorRow = [[UIStackView alloc]
        initWithArrangedSubviews:@[self.tertiaryButton,
                                   self.quaternaryButton]];
    minorRow.axis = UILayoutConstraintAxisHorizontal;
    minorRow.distribution = UIStackViewDistributionFillEqually;
    minorRow.alignment = UIStackViewAlignmentFill;
    minorRow.spacing = 8;
    self.minorRow = minorRow;
    UIStackView *buttonStack = [[UIStackView alloc]
        initWithArrangedSubviews:@[self.primaryButton, self.secondaryButton,
                                   minorRow]];
    buttonStack.axis = UILayoutConstraintAxisVertical;
    buttonStack.spacing = 6;
    [buttonStack setCustomSpacing:2 afterView:self.secondaryButton];
    buttonStack.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:buttonStack];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    NSLayoutConstraint *cardWidth = [card.widthAnchor
        constraintEqualToAnchor:safe.widthAnchor constant:-64];
    cardWidth.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
        cardWidth,
        [card.widthAnchor constraintLessThanOrEqualToConstant:400],
        [card.heightAnchor constraintLessThanOrEqualToAnchor:safe.heightAnchor
                                                  multiplier:0.78],
        [headerStack.topAnchor constraintEqualToAnchor:card.topAnchor
                                               constant:16],
        [headerStack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor
                                                   constant:18],
        [headerStack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor
                                                    constant:-18],
        [notesTitle.topAnchor constraintEqualToAnchor:headerStack.bottomAnchor
                                              constant:10],
        [notesTitle.leadingAnchor constraintEqualToAnchor:card.leadingAnchor
                                                  constant:18],
        [notesTitle.trailingAnchor constraintEqualToAnchor:card.trailingAnchor
                                                   constant:-18],
        [scrollView.topAnchor constraintEqualToAnchor:notesTitle.bottomAnchor
                                              constant:4],
        [scrollView.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [scrollView.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [scrollView.bottomAnchor constraintEqualToAnchor:statusStack.topAnchor
                                                 constant:-8],
        [notesView.topAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.topAnchor],
        [notesView.bottomAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.bottomAnchor
                                               constant:-4],
        [notesView.leadingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.leadingAnchor
                                                constant:18],
        [notesView.trailingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.trailingAnchor
                                                 constant:-18],
        [notesView.widthAnchor constraintEqualToAnchor:scrollView.frameLayoutGuide.widthAnchor
                                              constant:-36],
        [statusStack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor
                                                   constant:18],
        [statusStack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor
                                                    constant:-18],
        [statusStack.bottomAnchor constraintEqualToAnchor:buttonStack.topAnchor
                                                  constant:-10],
        [buttonStack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor
                                                  constant:18],
        [buttonStack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor
                                                   constant:-18],
        [buttonStack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor
                                                 constant:-12],
    ]];
    // 正文滚动区固定上限高度：短说明贴合内容不留空白，长说明
    // 在上限内滚动，图标/标题/按钮位置恒定不随滚动移动
    NSLayoutConstraint *scrollFit = [scrollView.heightAnchor
        constraintEqualToAnchor:notesView.heightAnchor constant:4];
    scrollFit.priority = UILayoutPriorityDefaultHigh;
    scrollFit.active = YES;
    [scrollView.heightAnchor constraintLessThanOrEqualToConstant:220].active = YES;

    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(downloadStateChanged:)
            name:ABDownloadStateDidChangeNotification object:nil];
    [self applyState:ABSelfUpdateStatePrompt];
    if (self.autoStart) [self startDownload];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (UIButton *)buttonWithTag:(NSInteger)tag {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.tag = tag;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    NSLayoutConstraint *height = [button.heightAnchor
        constraintGreaterThanOrEqualToConstant:44]; // 真模态误触代价高，全44
    height.active = YES;
    if (tag == 1) self.secondaryHeightConstraint = height;
    [button addTarget:self action:@selector(buttonTapped:)
        forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)configureButton:(UIButton *)button
                  title:(NSString *)title
                  style:(NSInteger)style { // 0 主按钮 1 次级 2 纯文字
    UIButtonConfiguration *config = nil;
    if (style == 0) {
        config = [UIButtonConfiguration filledButtonConfiguration];
        config.baseBackgroundColor = ABTheme.accentFilledBackgroundColor;
        config.baseForegroundColor = UIColor.whiteColor;
    } else if (style == 1) {
        config = [UIButtonConfiguration tintedButtonConfiguration];
        config.baseForegroundColor = ABTheme.accentColor;
    } else {
        config = [UIButtonConfiguration plainButtonConfiguration];
        config.baseForegroundColor = ABTheme.secondaryTextColor;
    }
    config.title = title;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    BOOL plain = style == 2;
    config.contentInsets = plain
        ? NSDirectionalEdgeInsetsMake(10, 12, 10, 12)
        : NSDirectionalEdgeInsetsMake(8, 16, 8, 16);
    config.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(
            NSDictionary<NSAttributedStringKey, id> *attrs) {
            NSMutableDictionary *updated = [attrs mutableCopy];
            updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                scaledFontForFont:[UIFont systemFontOfSize:plain ? 13 : 15
                    weight:plain ? UIFontWeightMedium
                                 : UIFontWeightSemibold]];
            return updated;
        };
    if (button == self.secondaryButton)
        self.secondaryHeightConstraint.constant = 44;
    button.configuration = config;
    button.hidden = title.length == 0;
    button.enabled = YES;
}

- (void)applyState:(ABSelfUpdateState)state {
    self.state = state;
    // 所有状态（含下载中）真模态：不许下滑/点外部关闭，
    // 必须选弹窗内操作；下载中取消也走弹窗内按钮
    self.modalInPresentation = YES;
    switch (state) {
        case ABSelfUpdateStatePrompt:
            self.progressView.hidden = YES;
            // LCSign 只能接收 URL 自行下载：下载前就可直接导入，
            // 与「先下载到本地再分享」区分清楚，不必等本地下完
            [self configureButton:self.primaryButton
                            title:@"导入 LCSign（传链接下载）" style:0];
            [self configureButton:self.secondaryButton
                            title:@"下载到本地后分享" style:1];
            [self configureButton:self.tertiaryButton
                            title:@"稍后" style:2];
            [self configureButton:self.quaternaryButton
                            title:@"跳过此版本" style:2];
            break;
        case ABSelfUpdateStateDownloading:
            self.progressView.hidden = NO;
            self.statusLabel.hidden = NO;
            [self configureButton:self.primaryButton
                            title:@"取消下载" style:1];
            self.primaryButton.configuration.baseForegroundColor =
                ABTheme.statusErrorColor;
            [self configureButton:self.secondaryButton
                            title:@"改用导入 LCSign（传链接）" style:1];
            [self configureButton:self.tertiaryButton title:nil style:2];
            [self configureButton:self.quaternaryButton title:nil style:2];
            break;
        case ABSelfUpdateStateDownloaded:
            self.progressView.hidden = YES;
            self.statusLabel.hidden = NO;
            // 已在 Alxa 内下载完成：只通过系统分享交给自签工具，
            // 不再显示导入 LCSign（那是下载前传链接的入口）
            self.statusLabel.text = self.downloadedItem.sha256Verified
                ? @"下载完成（SHA256 校验通过），通过系统分享完成更新"
                : @"下载完成，通过系统分享完成更新";
            [self configureButton:self.primaryButton
                            title:@"分享 IPA" style:0];
            [self configureButton:self.secondaryButton
                            title:@"稍后" style:2];
            [self configureButton:self.tertiaryButton title:nil style:2];
            [self configureButton:self.quaternaryButton title:nil style:2];
            break;
        case ABSelfUpdateStateFailed:
            self.progressView.hidden = YES;
            self.statusLabel.hidden = NO;
            [self configureButton:self.primaryButton
                            title:@"导入 LCSign（传链接下载）" style:0];
            [self configureButton:self.secondaryButton
                            title:@"重试本地下载" style:1];
            [self configureButton:self.tertiaryButton
                            title:@"稍后" style:2];
            [self configureButton:self.quaternaryButton title:nil style:2];
            break;
    }
    // 两个次要按钮都隐藏时整行收起，不留空隙
    self.minorRow.hidden =
        self.tertiaryButton.hidden && self.quaternaryButton.hidden;
}

- (void)buttonTapped:(UIButton *)button {
    switch (self.state) {
        case ABSelfUpdateStatePrompt:
            if (button.tag == 0) [self importToLCSign];
            else if (button.tag == 1) [self startDownload];
            else if (button.tag == 2) [self dismissDeferring];
            else {
                [ABUpdateMonitor skipSelfUpdateVersion:self.latestVersion];
                [self dismiss];
            }
            break;
        case ABSelfUpdateStateDownloading:
            if (button.tag == 0) {
                button.enabled = NO;
                self.statusLabel.text = @"正在取消…";
                [ABIPAShare cancelDownloadForKey:
                    self.app.latestVersion.downloadURL];
            } else if (button.tag == 1) {
                // 不等本地下载：选好链接真正导入时才取消本地下载，
                // 用户在选择弹窗点取消则下载不受影响
                [self importToLCSignCancellingDownload:YES];
            }
            break;
        case ABSelfUpdateStateDownloaded:
            if (button.tag == 0) [self shareIPA];
            else [self dismissDeferring];
            break;
        case ABSelfUpdateStateFailed:
            if (button.tag == 0) [self importToLCSign];
            else if (button.tag == 1) [self startDownload];
            else [self dismissDeferring];
            break;
    }
}

- (void)dismiss {
    [self dismissViewControllerAnimated:YES completion:nil];
}

/// 「稍后」关闭：该版本 6 小时内不再自动弹（手动检查仍可弹）
- (void)dismissDeferring {
    [ABUpdateMonitor deferSelfUpdateVersion:self.latestVersion];
    [self dismiss];
}

- (void)startDownload {
    ABAppVersion *version = self.app.latestVersion;
    if (version.downloadURL.length == 0) {
        self.statusLabel.text = @"新版本下载链接无效";
        [self applyState:ABSelfUpdateStateFailed];
        return;
    }
    [ABUpdateMonitor recordGetForApp:self.app version:version];
    self.effectiveURL = [ABMirror proxifiedURLString:version.downloadURL];
    self.progressView.progress = 0;
    self.statusLabel.text = @"正在下载… 0%";
    [self applyState:ABSelfUpdateStateDownloading];
    __weak typeof(self) weakSelf = self;
    [ABIPAShare downloadFrom:self
                         url:self.effectiveURL
                 fallbackURL:version.downloadURL
                        name:version.downloadURL.lastPathComponent
                      sha256:version.sha256
                     appName:self.app.name
                     version:version.displayVersion
                       quiet:YES
                  completion:^(ABDownloadedIPA *item, NSString *errorMessage) {
        if (!weakSelf) return;
        if (item) {
            weakSelf.downloadedItem = item;
            [ABTheme successHaptic];
            [weakSelf applyState:ABSelfUpdateStateDownloaded];
        } else if ([errorMessage isEqualToString:@"已取消下载"]) {
            weakSelf.statusLabel.hidden = NO;
            weakSelf.statusLabel.text = @"已取消下载，可重新下载";
            [weakSelf applyState:ABSelfUpdateStatePrompt];
            weakSelf.statusLabel.hidden = NO;
        } else {
            weakSelf.statusLabel.text =
                errorMessage.length > 0 ? errorMessage : @"下载失败";
            [weakSelf applyState:ABSelfUpdateStateFailed];
        }
    }];
}

- (void)downloadStateChanged:(NSNotification *)note {
    if (self.state != ABSelfUpdateStateDownloading) return;
    NSString *key = note.userInfo[@"key"];
    if (key.length > 0 &&
        ![key isEqualToString:self.app.latestVersion.downloadURL]) return;
    NSDictionary *state =
        ABDownloadStates()[self.app.latestVersion.downloadURL];
    if (!state) return;
    double fraction = [state[@"progress"] doubleValue];
    fraction = MAX(0, MIN(1, fraction));
    self.progressView.progress = (float)fraction;
    long long total = self.app.latestVersion.size;
    if (total > 0) {
        self.statusLabel.text = [NSString stringWithFormat:
            @"正在下载… %ld%% · 约 %@ / %@",
            (long)lround(fraction * 100),
            [ABTheme formatBytes:(long long)(fraction * total)],
            [ABTheme formatBytes:total]];
    } else {
        self.statusLabel.text = [NSString stringWithFormat:
            @"正在下载… %ld%%", (long)lround(fraction * 100)];
    }
}

- (void)importToLCSign {
    [self importToLCSignCancellingDownload:NO];
}

- (void)importToLCSignCancellingDownload:(BOOL)cancelDownload {
    ABAppVersion *version = self.app.latestVersion;
    __weak typeof(self) weakSelf = self;
    [ABLCSign presentImportChoiceFromViewController:self
                                        originalURL:version.downloadURL
                                               name:version.downloadURL.lastPathComponent
                                             sha256:version.sha256
                                           onImport:^{
        if (cancelDownload)
            [ABIPAShare cancelDownloadForKey:version.downloadURL];
        [ABUpdateMonitor recordGetForApp:weakSelf.app version:version];
    } completion:^(BOOL ok) {
        if (ok) [weakSelf dismiss];
        else
            [ABToast show:@"没检测到 LCSign，请先安装 LCSign，或下载到本地后分享"
                   inView:weakSelf.view];
    }];
}

- (void)shareIPA {
    if (self.downloadedItem.filePath.length == 0) return;
    UIActivityViewController *share = [[UIActivityViewController alloc]
        initWithActivityItems:
            @[[NSURL fileURLWithPath:self.downloadedItem.filePath]]
        applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.primaryButton;
    share.popoverPresentationController.sourceRect =
        self.primaryButton.bounds;
    [self presentViewController:share animated:YES completion:nil];
}

@end

@implementation ABSelfUpdate

+ (NSString *)currentVersion {
    return [NSBundle.mainBundle
        objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
}

+ (NSString *)latestVersionTextForApp:(ABSourceApp *)app {
    NSString *latest = app.latestVersion.marketingVersion.length > 0
        ? app.latestVersion.marketingVersion
        : app.latestVersion.version;
    latest = ABCleanVersionString(latest);
    return latest ?: @"";
}

/// 打开自更新专用弹窗：版本号 + 更新内容 + 下载进度 + 完成选方式。
+ (void)presentUpdateForApp:(ABSourceApp *)app
         fromViewController:(UIViewController *)viewController {
    [self presentUpdateForApp:app autoStart:NO automatic:NO
           fromViewController:viewController retries:6];
}

+ (void)presentAutomaticUpdateForApp:(ABSourceApp *)app
                  fromViewController:(UIViewController *)viewController {
    // 自动弹窗等宿主空闲久一点（首次引导可能停留较久），
    // 引导关掉后仍能弹；等待期间跳过/稍后会被下面的复查拦下
    [self presentUpdateForApp:app autoStart:NO automatic:YES
           fromViewController:viewController retries:40];
}

+ (void)downloadUpdateForApp:(ABSourceApp *)app
          fromViewController:(UIViewController *)viewController {
    [self presentUpdateForApp:app autoStart:YES automatic:NO
           fromViewController:viewController retries:6];
}

+ (void)presentUpdateForApp:(ABSourceApp *)app
                  autoStart:(BOOL)autoStart
                  automatic:(BOOL)automatic
         fromViewController:(UIViewController *)viewController
                    retries:(NSInteger)retries {
    // 自动弹窗呈现前复查：等待期间另一条路径已弹过且用户点了
    // 「稍后/跳过此版本」，这里直接放弃，不立刻重弹
    if (automatic) {
        NSString *latest = [self latestVersionTextForApp:app];
        if ([ABUpdateMonitor isSelfUpdateSkippedVersion:latest] ||
            [ABUpdateMonitor isSelfUpdateDeferredVersion:latest])
            return;
    }
    if (!viewController || app.latestVersion.downloadURL.length == 0) {
        if (viewController)
            [ABToast show:@"新版本下载链接无效" inView:viewController.view];
        return;
    }
    // 已有自更新弹窗在屏（回前台检查与商店刷新可能同时发现新版）：
    // 不叠第二层
    UIViewController *top =
        viewController.view.window.rootViewController;
    while (top.presentedViewController)
        top = top.presentedViewController;
    if ([top isKindOfClass:ABSelfUpdateViewController.class]) return;
    // 宿主正忙（引导/其他弹窗）或还没上屏时稍等重试，别把弹窗丢掉
    if (!viewController.view.window || viewController.presentedViewController) {
        if (retries <= 0) return;
        __weak UIViewController *weakVC = viewController;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (weakVC)
                [self presentUpdateForApp:app autoStart:autoStart
                                automatic:automatic
                       fromViewController:weakVC retries:retries - 1];
        });
        return;
    }
    ABSelfUpdateViewController *sheet = [ABSelfUpdateViewController new];
    sheet.app = app;
    sheet.latestVersion = [self latestVersionTextForApp:app];
    sheet.currentVersion = [self currentVersion];
    sheet.autoStart = autoStart;
    // 居中模态窗口：遮罩 + 居中卡片（见 viewDidLoad），不用底部 sheet
    sheet.modalInPresentation = YES;
    sheet.modalPresentationStyle = UIModalPresentationOverFullScreen;
    sheet.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    [viewController presentViewController:sheet animated:YES completion:nil];
}

/// 拉最新版条目：优先 GitHub Releases API（发版即准，无 CDN 滞后）；
/// 失败/限额回退官方源并加时间戳绕 raw CDN 5 分钟缓存。
/// 旧逻辑只拉官方源且不绕缓存，刚发版时源/CDN 还停在旧版，
/// 就会误报「已是最新」；自动检查旧逻辑只看商店缓存数据，
/// 缓存没刷新/没订阅官方源时根本不触发。
+ (void)fetchLatestSelfApp:(void (^)(ABSourceApp *_Nullable))completion {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:
            @"https://api.github.com/repos/iLuxb/Alxa/releases/latest"]];
    request.timeoutInterval = 15;
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [request setValue:@"Alxa-iOS" forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"application/vnd.github+json"
        forHTTPHeaderField:@"Accept"];
    NSString *token = ABStore.shared.githubToken;
    if (token.length > 0)
        [request setValue:[@"Bearer " stringByAppendingString:token]
            forHTTPHeaderField:@"Authorization"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
        ABSourceApp *app = nil;
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? [(NSHTTPURLResponse *)response statusCode] : 0;
        if (data && !error && status == 200) {
            id json = [NSJSONSerialization JSONObjectWithData:data
                                                      options:0 error:nil];
            if ([json isKindOfClass:NSDictionary.class] &&
                ![json[@"draft"] boolValue] &&
                ![json[@"prerelease"] boolValue]) {
                NSString *tag = [json[@"tag_name"]
                    isKindOfClass:NSString.class] ? json[@"tag_name"] : @"";
                NSDictionary *asset = nil;
                for (id item in ([json[@"assets"]
                        isKindOfClass:NSArray.class] ? json[@"assets"] : @[])) {
                    if (![item isKindOfClass:NSDictionary.class]) continue;
                    if ([item[@"name"] isEqualToString:@"Alxa.ipa"] ||
                        [item[@"name"] hasSuffix:@".ipa"]) { asset = item; break; }
                }
                NSString *download = [asset[@"browser_download_url"]
                    isKindOfClass:NSString.class]
                    ? asset[@"browser_download_url"] : nil;
                if (tag.length > 0 && download.length > 0) {
                    NSString *digest = [asset[@"digest"]
                        isKindOfClass:NSString.class] ? asset[@"digest"] : nil;
                    if ([digest hasPrefix:@"sha256:"])
                        digest = [digest substringFromIndex:7];
                    app = [ABSourceApp appWithDictionary:@{
                        @"name": @"Alxa",
                        @"bundleIdentifier": @"app.altbridge.client",
                        @"developerName": @"iLuxb",
                        @"versions": @[@{
                            @"version": ABCleanVersionString(tag) ?: tag,
                            @"date": json[@"published_at"] ?: @"",
                            @"downloadURL": download,
                            @"size": asset[@"size"] ?: @0,
                            @"sha256": digest ?: @"",
                            @"localizedDescription": json[@"body"] ?: @"",
                        }],
                    }];
                }
            }
        }
        if (app) { completion(app); return; }
        [self fetchLatestSelfAppFromOfficialSource:completion];
    }] resume];
}

+ (void)fetchLatestSelfAppFromOfficialSource:
        (void (^)(ABSourceApp *_Nullable))completion {
    NSString *busted = [NSString stringWithFormat:@"%@?t=%lld",
        ABOfficialSourceURL,
        (long long)NSDate.date.timeIntervalSince1970];
    NSMutableURLRequest *request = [NSMutableURLRequest
        requestWithURL:[NSURL URLWithString:busted]];
    request.timeoutInterval = 15;
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [request setValue:@"Alxa-iOS" forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"no-cache" forHTTPHeaderField:@"Cache-Control"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
        ABSourceApp *selfApp = nil;
        if (data && !error) {
            id json = [NSJSONSerialization JSONObjectWithData:data
                                                      options:0 error:nil];
            id apps = [json isKindOfClass:NSDictionary.class]
                ? json[@"apps"] : nil;
            if ([apps isKindOfClass:NSArray.class]) {
                for (id dict in apps) {
                    if (![dict isKindOfClass:NSDictionary.class]) continue;
                    ABSourceApp *app = [ABSourceApp appWithDictionary:dict];
                    if (app.isAltBridgeApp) { selfApp = app; break; }
                }
            }
        }
        completion(selfApp);
    }] resume];
}

+ (void)presentUpdateAlertForApp:(ABSourceApp *)selfApp
                        latest:(NSString *)latest
                       automatic:(BOOL)automatic
            fromViewController:(UIViewController *)viewController {
    (void)latest; // 版本号由弹窗从条目现取，与更新内容同源
    if (automatic)
        [self presentAutomaticUpdateForApp:selfApp
                        fromViewController:viewController];
    else
        [self presentUpdateForApp:selfApp fromViewController:viewController];
}

/// 自动检查：冷启动与每次从后台切回前台都可调用（Allen 要求：
/// 切回来发现本体有新版就直接弹居中弹窗，不只把按钮变「更新」）。
/// 防打扰：两次自动检查至少间隔 5 分钟（频繁切后台不反复请求），
/// 在途不重复；跳过此版本永不自动弹，点过「稍后」的版本冷却
/// 6 小时；无新版/失败静默。手动检查不受节流/跳过/冷却影响。
+ (void)checkAutomaticallyFromViewController:
        (UIViewController *)viewController {
    static BOOL checking = NO;
    static NSDate *lastCheckDate = nil;
    if (checking || !viewController) return;
    if (lastCheckDate &&
        [NSDate.date timeIntervalSinceDate:lastCheckDate] < 5 * 60)
        return;
    checking = YES;
    lastCheckDate = NSDate.date;
    __weak UIViewController *weakVC = viewController;
    [self fetchLatestSelfApp:^(ABSourceApp *selfApp) {
        checking = NO;
        if (!selfApp) return;
        NSString *latest = [self latestVersionTextForApp:selfApp];
        if (latest.length == 0 ||
            [ABUpdateMonitor compareVersion:latest
                                  toVersion:[self currentVersion]]
                != NSOrderedDescending ||
            [ABUpdateMonitor isSelfUpdateSkippedVersion:latest] ||
            [ABUpdateMonitor isSelfUpdateDeferredVersion:latest])
            return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakVC)
                [self presentUpdateAlertForApp:selfApp latest:latest
                                     automatic:YES
                            fromViewController:weakVC];
        });
    }];
}

/// 手动检查：不受「跳过此版本」影响，想更新随时能更新。
+ (void)checkManuallyFromViewController:(UIViewController *)viewController {
    if (!viewController) return;
    static BOOL checking = NO;
    if (checking) return;
    checking = YES;
    [ABToast show:@"正在检查更新…" inView:viewController.view];
    __weak UIViewController *weakVC = viewController;
    [self fetchLatestSelfApp:^(ABSourceApp *selfApp) {
        dispatch_async(dispatch_get_main_queue(), ^{
            checking = NO;
            if (!weakVC) return;
            if (!selfApp || selfApp.latestVersion.downloadURL.length == 0) {
                [ABToast show:@"检查更新失败，请稍后重试"
                       inView:weakVC.view];
                return;
            }
            NSString *current = [self currentVersion];
            NSString *latest = [self latestVersionTextForApp:selfApp];
            if (latest.length == 0 ||
                [ABUpdateMonitor compareVersion:latest
                                      toVersion:current]
                    != NSOrderedDescending) {
                [ABToast show:[NSString stringWithFormat:
                    @"已是最新版本 %@", current] inView:weakVC.view];
                return;
            }
            [self presentUpdateAlertForApp:selfApp latest:latest
                                 automatic:NO
                        fromViewController:weakVC];
        });
    }];
}

@end

@implementation ABRecommendedSourcesViewController {
    NSMutableSet<NSString *> *_selected;
    /// 源地址 -> 头像链接（拉源 JSON 走回退链得到；官方源恒 Alxa 图标）
    NSMutableDictionary<NSString *, NSString *> *_iconURLs;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [ABTheme applyReadableWidthToTableView:self.tableView];
}

+ (NSArray<NSDictionary *> *)sources {
    // 远程 featured-sources.json 缓存优先，失败/无缓存回退内置
    return [ABDiscovery featuredSources];
}

- (instancetype)init {
    // 内容列表与商店同一语言：plain + systemBackground，分区标题用普通行不吸顶
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _selected = [NSMutableSet set];
        _iconURLs = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.titleSuffix.length > 0
        ? [@"推荐源" stringByAppendingString:self.titleSuffix] : @"推荐源";
    self.navigationItem.largeTitleDisplayMode =
        UINavigationItemLargeTitleDisplayModeNever;
    if (self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
            initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                 target:self action:@selector(cancelTapped)];
    }
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"订阅" style:UIBarButtonItemStyleDone
               target:self action:@selector(subscribeTapped)];
    [self updateSubscribeButton];
    [self ab_installHelpButtonWithTitle:@"推荐源说明" sectionsProvider:^NSArray<NSDictionary *> *{
        return @[@{@"title": @"推荐源",
                    @"message": @"勾选后订阅，应用会合并进商店列表，可在「源管理」页随时取消订阅。"}];
    }];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorColor = UIColor.separatorColor;
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    [self loadSourceIcons];
    // 拉远程推荐源（24 小时新鲜窗），到了刷新列表与头像
    __weak typeof(self) weakSelf = self;
    [ABDiscovery fetchRemoteConfigForce:NO
        completion:^(NSArray<NSDictionary *> *recommendations,
                     NSArray<NSDictionary *> *featuredSources,
                     NSString *errorMessage) {
        if (!weakSelf.isViewLoaded) return;
        [weakSelf.tableView reloadData];
        [weakSelf loadSourceIcons];
    }];
}

/// 拉每个推荐源的 JSON 取头像（iconURL → 首个应用图标回退链）；
/// 失败保持首字母占位，不阻塞勾选。官方源直接用 Alxa 图标。
- (void)loadSourceIcons {
    __weak typeof(self) weakSelf = self;
    for (NSDictionary *source in [self.class sources]) {
        NSString *urlString = source[@"url"];
        if ([urlString isEqualToString:ABOfficialSourceURL]) {
            _iconURLs[urlString] = ABAltBridgeIconURLString;
            continue;
        }
        NSURL *url = [NSURL URLWithString:urlString];
        if (!url) continue;
        [[NSURLSession.sharedSession dataTaskWithURL:url
            completionHandler:^(NSData *data, NSURLResponse *response,
                                NSError *error) {
            if (!data) return;
            id json = [NSJSONSerialization JSONObjectWithData:data
                                                      options:0 error:nil];
            ABFeedGroup *group = [ABLocalSource feedGroupFromJSON:json
                                                              url:urlString];
            NSString *icon = group.displayIconURL;
            if (icon.length == 0) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) return;
                strongSelf->_iconURLs[urlString] = icon;
                if (strongSelf.isViewLoaded) [strongSelf.tableView reloadData];
            });
        }] resume];
    }
}

/// 订阅按钮带上新勾选数量，如「订阅 2 个源」；没勾选时禁用
- (void)updateSubscribeButton {
    NSUInteger count = _selected.count;
    self.navigationItem.rightBarButtonItem.title = count > 0
        ? [NSString stringWithFormat:@"订阅 %lu 个源", (unsigned long)count]
        : @"订阅";
    self.navigationItem.rightBarButtonItem.enabled = count > 0;
}

- (void)cancelTapped { [self dismissViewControllerAnimated:YES completion:nil]; }

/// 已订阅名单归一化后比较：大小写/尾斜杠差异不算两个源
- (NSArray<NSString *> *)subscribedFeeds {
    NSMutableArray<NSString *> *normalized = [NSMutableArray array];
    for (NSString *feed in self.existingFeeds ?: ABStore.shared.localFeeds) {
        NSString *value = [ABStore normalizedFeedURL:feed];
        if (value.length > 0 && ![normalized containsObject:value])
            [normalized addObject:value];
    }
    return normalized;
}

- (BOOL)isSubscribedFeed:(NSString *)url {
    NSString *normalized = [ABStore normalizedFeedURL:url];
    return normalized.length > 0 &&
        [[self subscribedFeeds] containsObject:normalized];
}

- (void)subscribeTapped {
    // 按推荐列表顺序收集新勾选，加入订阅列表的顺序稳定可预期
    NSMutableArray<NSString *> *urls = [NSMutableArray array];
    for (NSDictionary *source in [self.class sources]) {
        if (![_selected containsObject:source[@"url"]]) continue;
        NSString *normalized = [ABStore normalizedFeedURL:source[@"url"]];
        if (normalized.length > 0 && ![urls containsObject:normalized])
            [urls addObject:normalized];
    }
    if (self.onSubscribeURLs) {
        [ABTheme successHaptic];
        __weak typeof(self) weakSelf = self;
        [self dismissViewControllerAnimated:YES completion:^{
            weakSelf.onSubscribeURLs(urls);
            if (weakSelf.onSubscribed) weakSelf.onSubscribed();
        }];
        return;
    }
    NSMutableArray *feeds = [ABStore.shared.localFeeds mutableCopy];
    for (NSString *url in urls) {
        if (![feeds containsObject:url]) [feeds addObject:url];
    }
    ABStore.shared.localFeeds = feeds;
    [ABLocalSource invalidateCache];
    [ABTheme successHaptic];
    __weak typeof(self) weakSelf = self;
    [self dismissViewControllerAnimated:YES completion:^{
        if (weakSelf.onSubscribed) weakSelf.onSubscribed();
    }];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [self.class sources].count + 1; // 首行分区标题（普通行，不吸顶）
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
        return [self ab_sectionTitleCellWithTitle:@"常见可信源" topPadding:8];
    }
    NSDictionary *source = [self.class sources][indexPath.row - 1];
    BOOL subscribed = [self isSubscribedFeed:source[@"url"]];
    BOOL selected = [_selected containsObject:source[@"url"]];
    UITableViewCell *cell = [UITableViewCell new];
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 68, 0, 0);
    cell.tintColor = ABTheme.accentColor;
    // 圆形小源头像（40pt）占行首位置，精致不抢眼；无图首字母占位
    ABIconView *icon = [ABIconView new];
    icon.circular = YES;
    NSString *iconURL = _iconURLs[source[@"url"]];
    [icon setIconURL:iconURL.length > 0 ? [NSURL URLWithString:iconURL] : nil
                name:source[@"name"] tintHex:nil];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *titleLabel = [UILabel new];
    titleLabel.text = source[@"name"];
    titleLabel.font = [UIFontMetrics.defaultMetrics
        scaledFontForFont:[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.numberOfLines = 0;
    titleLabel.textColor = subscribed ? ABTheme.secondaryTextColor
                                      : UIColor.labelColor;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *subtitleLabel = [UILabel new];
    subtitleLabel.text = subscribed
        ? [source[@"desc"] stringByAppendingString:@" · 已订阅"]
        : source[@"desc"];
    subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    subtitleLabel.textColor = ABTheme.secondaryTextColor;
    subtitleLabel.adjustsFontForContentSizeCategory = YES;
    subtitleLabel.numberOfLines = 0;
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *textStack = [[UIStackView alloc]
        initWithArrangedSubviews:@[titleLabel, subtitleLabel]];
    textStack.axis = UILayoutConstraintAxisVertical;
    textStack.spacing = 2;
    textStack.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:icon];
    [cell.contentView addSubview:textStack];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [icon.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:40],
        [icon.heightAnchor constraintEqualToConstant:40],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:cell.contentView.topAnchor constant:10],
        [icon.bottomAnchor constraintLessThanOrEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
        [textStack.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
        [textStack.trailingAnchor constraintLessThanOrEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [textStack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
        [textStack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
    ]];
    if (subscribed) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UILabel *badge = [UILabel new];
        badge.text = @"已订阅";
        badge.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption2];
        badge.textColor = ABTheme.secondaryTextColor;
        badge.backgroundColor = UIColor.secondarySystemFillColor;
        badge.layer.cornerRadius = 8;
        badge.layer.cornerCurve = kCACornerCurveContinuous;
        badge.clipsToBounds = YES;
        badge.textAlignment = NSTextAlignmentCenter;
        badge.numberOfLines = 0;
        badge.adjustsFontForContentSizeCategory = YES;
        [badge sizeToFit];
        badge.frame = CGRectMake(0, 0, badge.frame.size.width + 16,
                                 MAX(badge.frame.size.height + 6, 22));
        cell.accessoryView = badge;
    } else {
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark
                                      : UITableViewCellAccessoryNone;
    }
    cell.accessibilityTraits = (selected || subscribed)
        ? (cell.accessibilityTraits | UIAccessibilityTraitSelected)
        : (cell.accessibilityTraits & ~UIAccessibilityTraitSelected);
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == 0) return; // 分区标题行
    NSString *url = [self.class sources][indexPath.row - 1][@"url"];
    if ([self isSubscribedFeed:url]) return;
    if ([_selected containsObject:url]) [_selected removeObject:url];
    else [_selected addObject:url];
    [self updateSubscribeButton];
    [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
}

@end

@implementation ABPullRefreshGate
+ (void)trackScrollView:(UIScrollView *)scrollView {
    if (!scrollView.isDragging) return;
    CGFloat pull = -(scrollView.contentOffset.y +
                     scrollView.adjustedContentInset.top);
    NSNumber *maxPull = objc_getAssociatedObject(scrollView,
                                                 @selector(trackScrollView:));
    objc_setAssociatedObject(scrollView, @selector(trackScrollView:),
                             @(MAX(MAX(pull, 0), maxPull.doubleValue)),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
+ (BOOL)shouldTriggerNowForScrollView:(UIScrollView *)scrollView {
    NSNumber *pull = objc_getAssociatedObject(scrollView,
                                              @selector(trackScrollView:));
    if (pull.doubleValue < 110) return NO; // 挂起：不收菊花，等松手判定
    objc_setAssociatedObject(scrollView, @selector(trackScrollView:), nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(scrollView,
                             @selector(endDraggingShouldTriggerForScrollView:),
                             @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}
+ (BOOL)endDraggingShouldTriggerForScrollView:(UIScrollView *)scrollView {
    NSNumber *fired = objc_getAssociatedObject(
        scrollView, @selector(endDraggingShouldTriggerForScrollView:));
    NSNumber *pull = objc_getAssociatedObject(scrollView,
                                              @selector(trackScrollView:));
    objc_setAssociatedObject(scrollView, @selector(trackScrollView:), nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(scrollView,
                             @selector(endDraggingShouldTriggerForScrollView:),
                             nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (fired.boolValue) return NO; // 本次拖动已刷新过
    return pull.doubleValue >= 110;
}
@end
