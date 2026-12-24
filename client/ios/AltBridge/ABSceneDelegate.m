#import "ABSceneDelegate.h"
#import "ABBrowseViewController.h"
#import "ABReposViewController.h"
#import "ABSettingsViewController.h"
#import "ABComponents.h"
#import "ABFormViewController.h"
#import "ABLocalSource.h"
#import "ABStore.h"
#import "ABTheme.h"
#import "ABInbound.h"
#import "ABUpdateMonitor.h"

// 引导完成标记：只有显式点「先逛逛 / 去我的源看看」才写。
// 误滑关闭不写，下次启动还会自动出现，不会永久错过。
static NSString *const kOnboardingCompleted = @"ab.onboardingCompleted";
// 旧版标记（展示前就写）：已有此标记的用户视为已看过，迁移为完成，不重复打扰；
// 仍可从「我的 → 使用引导」重看。
static NSString *const kOnboardingShownLegacy = @"ab.onboardingShown";

/// 使用引导：商店优先 —— ①订阅推荐源逛商店 ②添加仓库追更新
/// ③可选生成自己的源（发布入口只在「源 → 我的源」详情，引导只指路不直达发布页），
/// 末尾附免责声明。仅首次自动展示 / 从「我的 → 使用引导」重看，老用户不重复打扰。
/// ①②在引导之上叠层打开对应页面，关闭后回到引导，可继续下一步，
/// 不会点一步就把引导永久关掉。
@interface ABOnboardingViewController ()
@property (nonatomic, weak, nullable) UITabBarController *tabs;
@property (nonatomic, strong) NSMutableArray<UIButton *> *stepButtons;
@end

@implementation ABOnboardingViewController

+ (void)presentIfNeededFromViewController:(UIViewController *)presenter {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    if ([ud boolForKey:kOnboardingCompleted]) return;
    if ([ud boolForKey:kOnboardingShownLegacy]) {
        // 旧版用户已经看过（或误滑过）：不再自动弹，迁移为完成，
        // 想看随时从「我的 → 使用引导」重看。
        [ud setBool:YES forKey:kOnboardingCompleted];
        return;
    }
    [self presentFromViewController:presenter];
}

+ (void)presentFromViewController:(UIViewController *)presenter {
    UITabBarController *tabs = [presenter isKindOfClass:UITabBarController.class]
        ? (UITabBarController *)presenter : presenter.tabBarController;
    ABOnboardingViewController *vc = [ABOnboardingViewController new];
    vc.tabs = tabs;
    vc.sheetPresentationController.detents =
        @[UISheetPresentationControllerDetent.largeDetent];
    // 从标签栏呈现（重看时 presenter 在「我的」页里），保证第③步能切到「源」页
    [(tabs ?: presenter) presentViewController:vc animated:YES completion:nil];
}

- (void)markCompleted {
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:kOnboardingCompleted];
}

- (UIView *)cardWithSymbol:(NSString *)symbol color:(UIColor *)color
                     title:(NSString *)title message:(NSString *)message
               actionTitle:(NSString *)actionTitle step:(NSInteger)step {
    UIView *card = [UIView new];
    // 单层卡片：secondary 背景一层，不叠边框/阴影（引导页无吸顶元素）
    card.backgroundColor = UIColor.secondarySystemBackgroundColor;
    card.layer.cornerRadius = 18;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:symbol
            withConfiguration:[UIImageSymbolConfiguration
                configurationWithTextStyle:UIFontTextStyleTitle2
                                     scale:UIImageSymbolScaleMedium]]];
    icon.tintColor = color;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.adjustsImageSizeForAccessibilityContentSizeCategory = YES;
    UILabel *t = [UILabel new];
    t.translatesAutoresizingMaskIntoConstraints = NO;
    t.text = title;
    t.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    t.adjustsFontForContentSizeCategory = YES;
    t.numberOfLines = 0;
    UILabel *m = [UILabel new];
    m.translatesAutoresizingMaskIntoConstraints = NO;
    m.text = message;
    m.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    m.adjustsFontForContentSizeCategory = YES;
    m.textColor = ABTheme.secondaryTextColor;
    m.numberOfLines = 0;
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.configuration = [ABTheme glassButtonConfiguration];
    [btn setTitle:actionTitle forState:UIControlStateNormal];
    btn.titleLabel.adjustsFontForContentSizeCategory = YES;
    btn.titleLabel.numberOfLines = 0;
    btn.titleLabel.lineBreakMode = NSLineBreakByWordWrapping;
    btn.titleLabel.textAlignment = NSTextAlignmentCenter;
    [btn.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    btn.tag = step;
    [btn addTarget:self action:@selector(stepTapped:)
        forControlEvents:UIControlEventTouchUpInside];
    [self.stepButtons addObject:btn]; // 卡片按 ①②③ 顺序创建，下标即步序
    [icon setContentHuggingPriority:UILayoutPriorityRequired
                            forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[t, m]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, text]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 14;
    row.alignment = UIStackViewAlignmentTop;
    UIStackView *col = [[UIStackView alloc] initWithArrangedSubviews:@[row, btn]];
    col.axis = UILayoutConstraintAxisVertical;
    col.spacing = 12;
    col.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:col];
    [NSLayoutConstraint activateConstraints:@[
        [col.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
        [col.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [col.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [col.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16],
        [icon.widthAnchor constraintGreaterThanOrEqualToConstant:32],
        [icon.heightAnchor constraintGreaterThanOrEqualToConstant:32],
    ]];
    return card;
}

/// 免责声明卡：无按钮，简洁一段。只随引导出现（首次 / 重看），
/// 不另设弹窗、不新增标记，老用户不会被单独打扰。
- (UIView *)disclaimerCard {
    UIView *card = [UIView new];
    card.backgroundColor = UIColor.secondarySystemBackgroundColor;
    card.layer.cornerRadius = 18;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"shield.lefthalf.filled"
            withConfiguration:[UIImageSymbolConfiguration
                configurationWithTextStyle:UIFontTextStyleTitle2
                                     scale:UIImageSymbolScaleMedium]]];
    icon.tintColor = UIColor.systemGrayColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.adjustsImageSizeForAccessibilityContentSizeCategory = YES;
    UILabel *t = [UILabel new];
    t.translatesAutoresizingMaskIntoConstraints = NO;
    t.text = @"免责声明";
    t.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    t.adjustsFontForContentSizeCategory = YES;
    t.numberOfLines = 0;
    UILabel *m = [UILabel new];
    m.translatesAutoresizingMaskIntoConstraints = NO;
    m.text = @"第三方源与仓库的内容由其发布者负责，"
             @"Alxa 不托管 IPA，也不审核其安全性。"
             @"安装前请自行核实来源与版本，风险自担。";
    m.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    m.adjustsFontForContentSizeCategory = YES;
    m.textColor = ABTheme.secondaryTextColor;
    m.numberOfLines = 0;
    [icon setContentHuggingPriority:UILayoutPriorityRequired
                            forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[t, m]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, text]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 14;
    row.alignment = UIStackViewAlignmentTop;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
        [row.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [row.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16],
        [icon.widthAnchor constraintGreaterThanOrEqualToConstant:32],
        [icon.heightAnchor constraintGreaterThanOrEqualToConstant:32],
    ]];
    return card;
}

/// 回到引导时刷新前两步状态：已订阅/已添加过的，按钮文案明示，
/// 但仍可再点（再选推荐源 / 再添加仓库）。
- (void)refreshStepButtons {
    if (self.stepButtons.count < 3) return;
    NSArray<NSString *> *titles = @[
        ABStore.shared.localFeeds.count > 0 ? @"已订阅 · 再选推荐源" : @"选择推荐源",
        ABStore.shared.localRepos.count > 0 ? @"已添加 · 再添加仓库" : @"去添加仓库",
    ];
    for (NSInteger i = 0; i < 2 && i < (NSInteger)self.stepButtons.count; i++) {
        UIButtonConfiguration *config = self.stepButtons[i].configuration;
        if (!config) continue;
        config.title = titles[i];
        self.stepButtons[i].configuration = config;
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshStepButtons];
}

- (void)stepTapped:(UIButton *)sender {
    if (sender.tag == 0) {
        // ① 推荐源选择叠在引导之上，订阅/取消后都回到引导继续下一步
        ABRecommendedSourcesViewController *picker =
            [ABRecommendedSourcesViewController new];
        UINavigationController *nav = [[UINavigationController alloc]
            initWithRootViewController:picker];
        [self presentViewController:nav animated:YES completion:nil];
    } else if (sender.tag == 1) {
        [self presentAddRepo];
    } else {
        // ③ 最后一步：指路到「源」页的「我的源」（发布入口只在那里），
        // 点到这里视为看完引导，标记完成。
        [self markCompleted];
        UITabBarController *tabs = self.tabs;
        [self dismissViewControllerAnimated:YES completion:^{
            if ([tabs isKindOfClass:UITabBarController.class] &&
                tabs.viewControllers.count > 1) tabs.selectedIndex = 1;
        }];
    }
}

/// ② 添加仓库：表单叠在引导之上，验活通过才写入，关闭后回到引导。
/// 校验口径与源管理添加仓库一致（owner/repo 或 GitHub 地址、验活、去重）。
- (void)presentAddRepo {
    ABFormField *field = [ABFormField fieldWithKey:@"repo" title:@"仓库"];
    field.placeholder = @"owner/repo 或 GitHub 地址";
    field.keyboardType = UIKeyboardTypeASCIICapable;
    field.footer = @"填带 IPA 的 GitHub 仓库，它的 Release 会列进商店，"
                   @"有新版本就能及时看到。也可以直接粘贴仓库主页地址。";
    ABFormViewController *form = [ABFormViewController new];
    form.formTitle = @"添加仓库";
    form.saveTitle = @"添加";
    form.fields = @[field];
    __weak typeof(self) weakSelf = self;
    __weak ABFormViewController *weakForm = form;
    form.onSave = ^BOOL(NSDictionary<NSString *, NSString *> *values) {
        id repoValue = [values isKindOfClass:NSDictionary.class]
            ? values[@"repo"] : nil;
        NSString *input = [repoValue isKindOfClass:NSString.class]
            ? [repoValue stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
        for (NSString *prefix in @[@"https://github.com/", @"http://github.com/",
                                   @"github.com/"])
            if ([input.lowercaseString hasPrefix:prefix])
                input = [input substringFromIndex:prefix.length];
        while ([input hasSuffix:@"/"]) input = [input substringToIndex:input.length - 1];
        if ([input hasSuffix:@".git"])
            input = [input substringToIndex:input.length - 4];
        NSString *repo = [ABStore normalizedRepo:input];
        NSArray<NSString *> *parts = [repo componentsSeparatedByString:@"/"];
        if (parts.count != 2 || parts.firstObject.length == 0 ||
            parts.lastObject.length == 0 ||
            [repo rangeOfCharacterFromSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) {
            [ABToast show:@"认不出这个仓库，格式是 owner/repo" inView:weakForm.view];
            return NO;
        }
        if ([ABStore.shared.localRepos containsObject:repo]) {
            [ABToast show:@"这个仓库已经在列表里了" inView:weakForm.view];
            return NO;
        }
        weakForm.saving = YES;
        [ABLocalSource validateRepo:repo completion:^(NSError *error) {
            weakForm.saving = NO;
            if (!weakForm) return;
            if (error) {
                NSString *reason = error.localizedDescription.length > 0
                    ? error.localizedDescription : @"请检查仓库地址和网络";
                [ABToast show:[NSString stringWithFormat:@"添加失败：%@", reason]
                       inView:weakForm.view];
                return;
            }
            if (![ABStore.shared.localRepos containsObject:repo]) {
                ABStore.shared.localRepos =
                    [ABStore.shared.localRepos arrayByAddingObject:repo];
                [ABLocalSource invalidateCache];
            }
            // 关闭表单回到引导，可继续第③步
            [weakForm dismissViewControllerAnimated:YES completion:^{
                [ABToast show:[NSString stringWithFormat:@"已添加 %@", repo]
                       inView:weakSelf.view];
            }];
        }];
        return NO; // 留在表单等验活，成功后手动关闭
    };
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

- (void)skipTapped {
    // 显式跳过才标记完成；误滑关闭不走这里，下次启动还会出现
    [self markCompleted];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.stepButtons = [NSMutableArray array];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    UILabel *title = [UILabel new];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.text = @"欢迎使用 Alxa";
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle1];
    title.adjustsFontForContentSizeCategory = YES;
    title.numberOfLines = 0;
    UILabel *sub = [UILabel new];
    sub.translatesAutoresizingMaskIntoConstraints = NO;
    sub.text = @"Alxa 是应用商店：订阅别人的源逛商店，"
               @"添加 GitHub 仓库追踪 Release 更新。"
               @"生成自己的源导入其他客户端是可选的辅助功能。";
    sub.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    sub.adjustsFontForContentSizeCategory = YES;
    sub.textColor = ABTheme.secondaryTextColor;
    sub.numberOfLines = 0;
    UIView *c1 = [self cardWithSymbol:@"bag" color:UIColor.systemOrangeColor
        title:@"① 订阅推荐源，逛商店"
        message:@"官方源和常用源一键订阅，合并成一个商店浏览、安装。做完回到这里继续下一步。"
        actionTitle:@"选择推荐源" step:0];
    UIView *c2 = [self cardWithSymbol:@"chevron.left.forwardslash.chevron.right"
        color:UIColor.systemBlueColor title:@"② 添加仓库，追更新"
        message:@"收录你关心的 GitHub 仓库，带 IPA 的 Release 会列进商店，"
                @"有新版本及时看到。"
        actionTitle:@"去添加仓库" step:1];
    // 生成源用 hammer（与源页「我的源」区一致）；paperplane 只留给发布入口
    UIView *c3 = [self cardWithSymbol:@"hammer.fill" color:UIColor.systemIndigoColor
        title:@"③ 可选：生成你自己的源"
        message:@"收录的仓库已组成「我的源」。需要时在「源 → 我的源」发布到自己的仓库或 Gist，"
                @"再导入其他客户端；不发布也不影响逛商店。"
        actionTitle:@"去我的源看看" step:2];
    UIView *disclaimer = [self disclaimerCard];
    UIButton *skip = [UIButton buttonWithType:UIButtonTypeSystem];
    [skip setTitle:@"先逛逛" forState:UIControlStateNormal];
    skip.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    skip.titleLabel.adjustsFontForContentSizeCategory = YES;
    skip.titleLabel.numberOfLines = 0;
    [skip.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [skip addTarget:self action:@selector(skipTapped)
        forControlEvents:UIControlEventTouchUpInside];
    UILabel *footnote = [UILabel new];
    footnote.translatesAutoresizingMaskIntoConstraints = NO;
    footnote.text = @"之后随时可在「我的 → 使用引导」重看。";
    footnote.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    footnote.adjustsFontForContentSizeCategory = YES;
    footnote.numberOfLines = 0;
    footnote.textColor = ABTheme.secondaryTextColor;
    footnote.textAlignment = NSTextAlignmentCenter;
    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[title, sub, c1, c2, c3, disclaimer, skip, footnote]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];
    [scroll addSubview:stack];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:g.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:28],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-20],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-28],
    ]];
}

@end

@interface ABSceneDelegate ()
@property (nonatomic, strong) UITabBarController *tabs;
@end

@implementation ABSceneDelegate

- (UINavigationController *)navWithRoot:(UIViewController *)root
                                  title:(NSString *)title
                                 symbol:(NSString *)symbol
                         selectedSymbol:(NSString *)selectedSymbol {
    UINavigationController *nav = [[UINavigationController alloc]
        initWithRootViewController:root];
    nav.tabBarItem = [[UITabBarItem alloc] initWithTitle:title
        image:[UIImage systemImageNamed:symbol]
        selectedImage:[UIImage systemImageNamed:selectedSymbol]];
    return nav;
}

- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)connectionOptions {
    UIWindowScene *windowScene = (UIWindowScene *)scene;
    self.window = [[UIWindow alloc] initWithWindowScene:windowScene];

    UITabBarController *tabs = [UITabBarController new];
    self.tabs = tabs;
    [self rebuildTabs];
    // iOS 26 液态玻璃：滚动时标签栏自动收缩（老 SDK 编译，用 selector 守卫调用）
    if ([tabs respondsToSelector:NSSelectorFromString(@"setTabBarMinimizeBehavior:")]) {
        NSMethodSignature *sig = [tabs methodSignatureForSelector:
            NSSelectorFromString(@"setTabBarMinimizeBehavior:")];
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
        inv.target = tabs;
        inv.selector = NSSelectorFromString(@"setTabBarMinimizeBehavior:");
        NSInteger behavior = 1; // UITabBarMinimizeBehaviorNever
        [inv setArgument:&behavior atIndex:2];
        [inv invoke];
    }
    self.window.rootViewController = tabs;

    [self.window makeKeyAndVisible];
    // 精选引用自动迁移：能识别仓库的转仓库收录（幂等，失败下次重试）
    [ABCuratedActions migrateCuratedRefsInView:tabs.view];
    // 未完成引导才自动展示；误滑关闭不标记，下次启动还会出现。
    // 不设 tab 角标催任何事（发布是辅助功能）。
    [ABOnboardingViewController presentIfNeededFromViewController:tabs];
    // 冷启动经 alxa://add?url= 打开：界面就绪后弹添加确认
    for (UIOpenURLContext *ctx in connectionOptions.URLContexts) {
        if ([ABInbound handleOpenURL:ctx.URL fromViewController:tabs]) break;
    }
}

- (void)sceneDidBecomeActive:(UIScene *)scene {
    // 打开应用即把桌面角标同步到应用内可见可更新数（缓存口径，
    // 刷新完成后商店页再按最新数据同步），残留旧角标立即清掉
    [ABUpdateMonitor syncDesktopBadgeWithCachedApps];
    // 从后台切回（冷启动也走这里）：检测本体新版，有新版直接弹
    // 居中自更新弹窗；在哪个标签页/详情页都一样，节流与
    // 跳过/稍后冷却在 ABSelfUpdate 内统一处理
    if (self.tabs)
        [ABSelfUpdate checkAutomaticallyFromViewController:self.tabs];
}

- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts {
    for (UIOpenURLContext *ctx in URLContexts) {
        if ([ABInbound handleOpenURL:ctx.URL fromViewController:self.tabs]) break;
    }
}

/// 固定三个标签页：商店 / 源 / 我的。
- (void)rebuildTabs {
    if (self.tabs.viewControllers.count > 0) return;
    self.tabs.viewControllers = @[
        [self navWithRoot:[ABBrowseViewController new]
            title:@"商店" symbol:@"bag" selectedSymbol:@"bag.fill"],
        [self navWithRoot:[ABReposViewController new]
            title:@"源" symbol:@"rectangle.stack"
            selectedSymbol:@"rectangle.stack.fill"],
        [self navWithRoot:[ABSettingsViewController new]
            title:@"我的" symbol:@"person.crop.circle"
            selectedSymbol:@"person.crop.circle.fill"],
    ];
    self.tabs.selectedIndex = 0; // 冷启动默认商店
}

@end
