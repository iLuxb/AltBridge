#import "ABSettingsViewController.h"
#import "ABComponents.h"
#import "ABSceneDelegate.h"
#import "ABStore.h"
#import "ABTheme.h"
#import "ABMirror.h"
#import "ABConfigBackup.h"
#import "ABDownloadLibrary.h"
#import "ABUpdateMonitor.h"
#import "ABLocalSource.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <SafariServices/SafariServices.h>

/// 「我的」：简单设置 —— GitHub 拉取 Token、使用引导、关于。
/// 发布入口只在「源 → 我的源」详情，这里不放发布行，也不重复推荐源地址。
@interface ABSettingsViewController () <UIDocumentPickerDelegate>
@property (nonatomic, strong) NSArray<NSArray<NSDictionary *> *> *sections;
@property (nonatomic, strong) NSArray<NSString *> *sectionTitles;
@end

/// UI 层字典类型防御：值不是预期类型时按空处理，不崩不显示 (null)
static NSString *ABSettingsString(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}
static NSDictionary *ABSettingsRow(id value) {
    return [value isKindOfClass:NSDictionary.class] ? value : @{};
}

@implementation ABSettingsViewController

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [ABTheme applyReadableWidthToTableView:self.tableView];
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"我的";
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    // insetGrouped 卡片感与源页统一：分组底 + 次级分组卡片
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    [self rebuildSections];
    __weak typeof(self) weakSelf = self;
    [self ab_installHelpButtonWithTitle:@"我的说明"
                       sectionsProvider:^NSArray<NSDictionary *> *{
        NSMutableArray *sections = [NSMutableArray array];
        for (NSArray *rows in weakSelf.sections) {
            if (![rows isKindOfClass:NSArray.class]) continue;
            for (NSDictionary *row in rows) {
                if (![row isKindOfClass:NSDictionary.class]) continue;
                NSString *message = row[@"infoMessage"];
                if (![message isKindOfClass:NSString.class] ||
                    message.length == 0) continue;
                [sections addObject:@{@"title": row[@"infoTitle"] ?: @"",
                                       @"message": message}];
            }
        }
        return sections;
    }];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // 返回本页时刷新 Token 状态
    [self reloadData];
}

/// 只重读本地状态（发布状态、Token 是否已设置），不发网络请求
- (void)reloadData {
    [self rebuildSections];
    [self.tableView reloadData];
}

#pragma mark - 行模型

- (NSDictionary *)row:(NSString *)key
                title:(NSString *)title
                value:(NSString *)value
               symbol:(NSString *)symbol
                color:(UIColor *)color
           disclosure:(BOOL)disclosure {
    return @{@"key": key, @"title": title, @"value": value ?: @"",
             @"symbol": symbol, @"color": color, @"disclosure": @(disclosure)};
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

- (void)rebuildSections {
    NSMutableArray *sections = [NSMutableArray array];
    NSMutableArray *titles = [NSMutableArray array];

    // GitHub 拉取 Token（与发布 Token 是两个，说明里交叉讲清）
    [sections addObject:@[
        [self withInfo:[self row:@"localToken" title:@"GitHub 拉取 Token"
            value:ABStore.shared.githubToken.length > 0 ? @"已设置" : @"未设置 · 建议配置"
           symbol:@"key.viewfinder" color:UIColor.systemGrayColor disclosure:YES] // 拉取=只读钥匙，与发布 Token 的 key 区分
                 title:@"GitHub 拉取 Token"
               message:@"建议配置，只读权限即可。\n"
                       @"匿名 60 次/小时，填了 5000 次/小时；订阅源实时查最新版也会用接口额度，没填容易触顶。\n"
                       @"获取：点本行「打开获取页面」→ Generate new token（classic）→ 只勾 public_repo（或不勾任何权限）→ 生成后复制粘贴回来。\n"
                       @"发布 Token 是另一个（需写入权限），在「源 → 我的源 → 发布我的源」填写；只逛商店不用填。\n"
                       @"两者都存在钥匙串、互不影响，留空保存即清除（会先确认）。"],
    ]];
    [titles addObject:@"GitHub"];

    // 镜像加速：开关一处（设置页内），默认开+自动选最快
    NSString *mirrorValue = !ABMirror.enabled ? @"已关闭"
        : (ABMirror.currentDisplayName
            ? [NSString stringWithFormat:@"%@ · %@",
                  ABMirror.manualMode ? @"手动" : @"自动",
                  ABMirror.currentDisplayName]
            : @"自动");
    [sections addObject:@[
        [self withInfo:[self row:@"mirror" title:@"镜像加速"
            value:mirrorValue
           symbol:@"bolt.fill" color:UIColor.systemOrangeColor disclosure:YES]
                 title:@"镜像加速"
               message:@"下载 GitHub 上的 IPA 时经镜像站转发，默认开启并自动选最快，"
                       @"不用管它；下载失败会自动回退直连。\n"
                       @"只加速 github.com 与 raw 链接，GitHub API（带 Token）不走镜像。"],
    ]];
    // 已下载：本地下载库入口（数量 · 占用）
    NSInteger downloadCount = 0;
    long long downloadSize = 0;
    [ABDownloadLibrary count:&downloadCount totalSize:&downloadSize];
    NSMutableArray *downloadRows = [sections.lastObject mutableCopy];
    [downloadRows addObject:
        [self withInfo:[self row:@"downloads" title:@"已下载"
            value:downloadCount > 0
                ? [NSString stringWithFormat:@"%ld 个 · %@",
                      (long)downloadCount, [ABTheme formatBytes:downloadSize]]
                : @"空"
           symbol:@"arrow.down.circle.fill" color:UIColor.systemBlueColor
           disclosure:YES]
                 title:@"已下载"
               message:@"分享或下载到本地的 IPA 保存在这里，可查看真实名称/版本、"
                       @"通过系统分享交给自签工具、清理旧版本。"]];
    sections[sections.count - 1] = downloadRows;
    [titles addObject:@"下载"];

    // 更新监控列表入口（数量 · 可更新数，按缓存应用计算）
    NSArray<ABSourceApp *> *cachedRepoApps = nil;
    NSArray<ABFeedGroup *> *cachedGroups = nil;
    [ABLocalSource loadCachedSnapshotRepoApps:&cachedRepoApps
                                   feedGroups:&cachedGroups dataDate:nil];
    NSMutableArray<ABSourceApp *> *cachedApps =
        [NSMutableArray arrayWithArray:cachedRepoApps ?: @[]];
    for (ABFeedGroup *group in cachedGroups ?: @[])
        [cachedApps addObjectsFromArray:group.apps ?: @[]];
    NSInteger monitorCount = [ABUpdateMonitor monitoredCount];
    NSInteger updateCount = [ABUpdateMonitor updateCountInApps:cachedApps];
    [sections addObject:@[
        [self withInfo:[self row:@"updateMonitor" title:@"更新监控"
            value:updateCount > 0
                ? [NSString stringWithFormat:@"%ld 个 · %ld 可更新",
                      (long)monitorCount, (long)updateCount]
                : [NSString stringWithFormat:@"%ld 个", (long)monitorCount]
           symbol:@"bell.badge.fill" color:UIColor.systemRedColor disclosure:YES]
                 title:@"更新监控"
               message:@"获取、导入或下载过的应用自动加入监控，有新版本时"
                       @"列表标「可更新」并通知。点进可看全部监控应用、"
                       @"暂停或取消监控。"],
    ]];
    [titles addObject:@"更新"];

    // 数据：配置备份导出/导入（不含 Token）
    [sections addObject:@[
        [self withInfo:[self row:@"exportBackup" title:@"导出配置" value:nil
           symbol:@"tray.and.arrow.up" color:UIColor.systemBlueColor disclosure:YES]
                 title:@"导出配置"
               message:@"导出仓库、订阅源、精选、收藏、更新监控和设置到 JSON 文件，"
                       @"换机/重装后导入即可恢复。不含任何 Token。"],
        [self row:@"importBackup" title:@"导入配置" value:nil
           symbol:@"square.and.arrow.down" color:UIColor.systemGreenColor disclosure:YES],
    ]];
    [titles addObject:@"数据"];

    // 帮助
    [sections addObject:@[
        [self withInfo:[self row:@"onboarding" title:@"使用引导" value:nil
           symbol:@"sparkles" color:ABTheme.accentColor disclosure:YES]
                 title:@"使用引导"
               message:@"重看三步引导：订阅推荐源逛商店、添加仓库追更新、可选生成自己的源，末尾附免责声明。"],
    ]];
    [titles addObject:@"帮助"];

    // 关于
    NSString *version = [NSBundle.mainBundle
        objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"1.0";
    NSString *build = [NSBundle.mainBundle
        objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"1";
    [sections addObject:@[
        [self withInfo:[self row:@"about" title:@"Alxa"
            value:[NSString stringWithFormat:@"%@ (%@)", version, build]
           symbol:@"app.fill" color:UIColor.systemGrayColor disclosure:NO]
                 title:@"Alxa"
               message:@"商店为主：订阅推荐源逛商店、添加仓库追更新。\n"
                       @"生成/发布自己的源是辅助，入口在「源 → 我的源」。"],
        [self withInfo:[self row:@"checkUpdate" title:@"检查更新" value:nil
           symbol:@"arrow.triangle.2.circlepath" color:ABTheme.accentColor
           disclosure:YES]
                 title:@"检查更新"
               message:@"检查 Alxa 新版本，有新版弹窗可选：导入 LCSign（传链接，LCSign 自行下载），"
                       @"或下载到本地后分享给自签工具。"
                       @"手动检查不受「跳过此版本」影响。"],
        [self row:@"github" title:@"GitHub 仓库" value:nil
           symbol:@"chevron.left.forwardslash.chevron.right"
            color:UIColor.labelColor disclosure:YES],
        [self withInfo:[self row:@"docker" title:@"AltBridge-docker" value:nil
           symbol:@"shippingbox" color:UIColor.systemBlueColor disclosure:YES]
                 title:@"AltBridge-docker"
               message:@"并行项目：常开自动管理源，和手机端 Alxa 分开使用。"],
    ]];
    [titles addObject:@"关于"];

    self.sections = sections;
    self.sectionTitles = titles;
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)self.sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section < 0 || section >= (NSInteger)self.sections.count) return 0;
    id rows = self.sections[section];
    return [rows isKindOfClass:NSArray.class] ? (NSInteger)[rows count] : 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section < 0 || section >= (NSInteger)self.sectionTitles.count) return nil;
    NSString *title = ABSettingsString(self.sectionTitles[section]);
    return title.length > 0 ? title : nil;
}

// 说明汇总进右上角入口，分区不再放 footer 长文
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return [self tableView:tableView titleForHeaderInSection:section].length > 0
        ? UITableViewAutomaticDimension : 6;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return 6;
}

- (void)tableView:(UITableView *)tableView
  willDisplayCell:(UITableViewCell *)cell
forRowAtIndexPath:(NSIndexPath *)indexPath {
    cell.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    cell.contentView.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = @{};
    if (indexPath.section >= 0 &&
        indexPath.section < (NSInteger)self.sections.count &&
        indexPath.row >= 0 &&
        indexPath.row < (NSInteger)self.sections[indexPath.section].count) {
        row = ABSettingsRow(self.sections[indexPath.section][indexPath.row]);
    }
    id color = row[@"color"];
    UITableViewCell *cell = [ABCells valueCellWithTitle:ABSettingsString(row[@"title"])
                                                  value:ABSettingsString(row[@"value"])
                                                 symbol:ABSettingsString(row[@"symbol"])
                                                  color:[color isKindOfClass:UIColor.class]
                                                      ? color : UIColor.systemGrayColor
                                             disclosure:[row[@"disclosure"] respondsToSelector:@selector(boolValue)]
                                                      && [row[@"disclosure"] boolValue]];
    if ([row[@"key"] isEqualToString:@"about"])
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section < 0 ||
        indexPath.section >= (NSInteger)self.sections.count ||
        indexPath.row < 0 ||
        indexPath.row >= (NSInteger)self.sections[indexPath.section].count) return;
    NSString *key = ABSettingsString(
        ABSettingsRow(self.sections[indexPath.section][indexPath.row])[@"key"]);
    if ([key isEqualToString:@"localToken"]) {
        [self editLocalToken];
    } else if ([key isEqualToString:@"mirror"]) {
        [self.navigationController pushViewController:
            [ABMirrorSettingsViewController new] animated:YES];
    } else if ([key isEqualToString:@"updateMonitor"]) {
        [self.navigationController pushViewController:
            [ABUpdateMonitorViewController new] animated:YES];
    } else if ([key isEqualToString:@"downloads"]) {
        [self.navigationController pushViewController:
            [ABDownloadsViewController new] animated:YES];
    } else if ([key isEqualToString:@"exportBackup"]) {
        [self exportBackup];
    } else if ([key isEqualToString:@"importBackup"]) {
        [self importBackup];
    } else if ([key isEqualToString:@"checkUpdate"]) {
        [ABSelfUpdate checkManuallyFromViewController:self];
    } else if ([key isEqualToString:@"onboarding"]) {
        [ABOnboardingViewController presentFromViewController:self];
    } else if ([key isEqualToString:@"github"] || [key isEqualToString:@"docker"]) {
        NSString *url = [key isEqualToString:@"docker"]
            ? @"https://github.com/iLuxb/AltBridge-docker"
            : @"https://github.com/iLuxb/Alxa";
        SFSafariViewController *safari = [[SFSafariViewController alloc]
            initWithURL:[NSURL URLWithString:url]];
        safari.preferredControlTintColor = ABTheme.accentColor;
        [self presentViewController:safari animated:YES completion:nil];
    }
}

#pragma mark - 动作

/// 上一个弹窗消失后再弹下一个，避免呈现冲突；页面已不在窗口上则不弹（不保存，安全默认）
- (void)presentAfterDismissal:(void (^)(void))present {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (weakSelf.view.window) present();
    });
}

/// 真正保存/清除拉取 Token：以钥匙串写入结果为准，失败明确报错、不假成功
- (void)saveGithubTokenValue:(nullable NSString *)value {
    if ([ABStore.shared saveGithubToken:value]) {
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
    [self reloadData];
}


- (void)exportBackup {
    NSData *data = [ABConfigBackup exportData];
    if (!data) {
        [ABToast show:@"导出失败，请重试" inView:self.view];
        return;
    }
    NSString *path = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"Alxa-backup.json"];
    [data writeToFile:path atomically:YES];
    UIActivityViewController *share = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]]
        applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    share.popoverPresentationController.sourceRect = CGRectMake(
        CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    [self presentViewController:share animated:YES completion:nil];
}

- (void)importBackup {
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc]
            initForOpeningContentTypes:@[UTTypeJSON, UTTypeData]
            asCopy:YES];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSData *data = urls.firstObject
        ? [NSData dataWithContentsOfURL:urls.firstObject] : nil;
    NSString *errorMessage = nil;
    NSDictionary *preview = [ABConfigBackup previewForData:data
                                              errorMessage:&errorMessage];
    if (!preview) {
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"无法导入"
            message:errorMessage ?: @"备份文件无效。"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好"
            style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    NSString *message = [NSString stringWithFormat:
        @"将用备份替换当前配置：%ld 个仓库、%ld 个订阅源、"
        @"%ld 个精选、%ld 个收藏、%ld 条更新监控。Token 不受影响。\n当前配置将被覆盖，无法撤销，建议先导出备份。",
        (long)[preview[@"repos"] integerValue],
        (long)[preview[@"feeds"] integerValue],
        (long)[preview[@"curated"] integerValue],
        (long)[preview[@"favorites"] integerValue],
        (long)[preview[@"monitor"] integerValue]];
    __weak typeof(self) weakSelf = self;
    [self ab_confirmTitle:@"导入配置？" message:message
              actionTitle:@"导入" destructive:YES handler:^{
        if ([ABConfigBackup applyData:data]) {
            [ABToast show:@"配置已导入" inView:weakSelf.view];
            [weakSelf reloadData];
        } else {
            [ABToast show:@"导入失败，当前配置未改变，请确认备份文件后重试" inView:weakSelf.view];
        }
    }];
}

- (void)editLocalToken {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"GitHub 拉取 Token"
                         message:@"可选，只读即可（匿名 60 次/小时，填了 5000 次/小时）。"
                                 @"与发布 Token 不同，发布用的在发布页填写。"
                                 @"留空保存即清除（会先确认）。"
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"ghp_… / github_pat_…";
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
    [alert addAction:[UIAlertAction actionWithTitle:@"打开获取页面"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [[UIApplication sharedApplication] openURL:
                [NSURL URLWithString:@"https://github.com/settings/tokens"]
                options:@{} completionHandler:nil];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"保存"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            NSString *value = [weakAlert.textFields.firstObject.text
                stringByTrimmingCharactersInSet:
                    NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
            if (value.length == 0) {
                // 留空保存 = 清除：没设置过就不用确认，设置过先确认再清
                if (ABStore.shared.githubToken.length == 0) {
                    [ABToast show:@"Token 本来就未设置" inView:weakSelf.view];
                    return;
                }
                [weakSelf presentAfterDismissal:^{
                    [weakSelf ab_confirmTitle:@"清除 GitHub 拉取 Token？"
                                      message:@"清除后拉取回到匿名限额 60 次/小时。"
                                  actionTitle:@"清除" destructive:YES
                                      handler:^{ [weakSelf saveGithubTokenValue:nil]; }];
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
                            [weakSelf presentAfterDismissal:^{ [weakSelf editLocalToken]; }];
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
                                      handler:^{ [weakSelf saveGithubTokenValue:value]; }];
                }];
                return;
            }
            [weakSelf saveGithubTokenValue:value];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
