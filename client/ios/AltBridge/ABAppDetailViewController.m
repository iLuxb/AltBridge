#import "ABAppDetailViewController.h"
#import "ABTheme.h"
#import "ABComponents.h"
#import "ABDownloadLibrary.h"
#import "ABImageLoader.h"
#import "ABMarkdown.h"
#import "ABUpdateMonitor.h"
#import "ABTranslation.h"
#import "ABStore.h"
#import "ABLocalSource.h"
#import <SafariServices/SafariServices.h>

typedef NS_ENUM(NSInteger, ABDetailSection) {
    ABDetailSectionHero = 0,
    ABDetailSectionInfoStrip,
    ABDetailSectionAbout,
    ABDetailSectionScreenshots,
    ABDetailSectionVersions,
    ABDetailSectionPermissions,
    ABDetailSectionMonitor,
    ABDetailSectionInfo,
    ABDetailSectionCount,
};

@interface ABAppDetailViewController ()
@property (nonatomic, strong) ABSourceApp *app;
@property (nonatomic, assign) BOOL aboutExpanded;
@end

/// 单个版本的详情页：版本/日期/大小 + 更新说明全文 + 下载操作。
/// 长说明只进这里的原生列表，绝不进 actionSheet。
@interface ABVersionDetailViewController : UITableViewController
- (instancetype)initWithApp:(ABSourceApp *)app
                    version:(ABAppVersion *)version
                   isLatest:(BOOL)isLatest;
@end

#pragma mark - 截图专用视图

/// 截图视图（不用 ABIconView：那是方形图标语义，圆角会被其 layout 覆盖、
/// 占位是首字母）。高度固定 320 对齐成排，宽度按图片宽高比走：
/// 竖图窄、横图宽，不固定竖版裁切。加载失败显示中性占位 + 文案。
@interface ABSScreenshotView : UIControl
@property (nonatomic, copy, nullable) void (^onTap)(void);
- (void)configureWithURLString:(nullable NSString *)urlString;
/// 带源里声明宽高：图片到达前先按比例占位，不跳动
- (void)configureWithScreenshot:(ABScreenshot *)screenshot;
@end

@interface ABSScreenshotView ()
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) UIView *placeholderView;
@property (nonatomic, strong) UILabel *placeholderLabel;
@property (nonatomic, strong) NSLayoutConstraint *widthConstraint;
@property (nonatomic, strong) NSLayoutConstraint *imageHeightConstraint;
@property (nonatomic, strong, nullable) NSURL *requestedURL;
- (void)applyAspectRatio:(CGFloat)aspect;
@end

@implementation ABSScreenshotView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.accessibilityTraits = UIAccessibilityTraitButton;

    _imageView = [UIImageView new];
    _imageView.contentMode = UIViewContentModeScaleAspectFill;
    _imageView.clipsToBounds = YES;
    _imageView.layer.cornerRadius = 16;
    _imageView.layer.cornerCurve = kCACornerCurveContinuous;
    _imageView.layer.borderWidth = 0.5;
    _imageView.backgroundColor = UIColor.secondarySystemFillColor;
    _imageView.translatesAutoresizingMaskIntoConstraints = NO;
    [self updateBorderColor];
    [self addSubview:_imageView];

    _placeholderView = [UIView new];
    _placeholderView.backgroundColor = UIColor.secondarySystemFillColor;
    _placeholderView.layer.cornerRadius = 16;
    _placeholderView.layer.cornerCurve = kCACornerCurveContinuous;
    _placeholderView.clipsToBounds = YES;
    _placeholderView.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_placeholderView];

    UIImageView *icon = [[UIImageView alloc] initWithImage:
        [ABTheme symbol:@"photo" pointSize:28 weight:UIImageSymbolWeightLight]];
    icon.tintColor = ABTheme.secondaryTextColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    _placeholderLabel = [UILabel new];
    _placeholderLabel.text = @"预览图加载失败";
    _placeholderLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _placeholderLabel.adjustsFontForContentSizeCategory = YES;
    _placeholderLabel.textColor = ABTheme.secondaryTextColor;
    _placeholderLabel.textAlignment = NSTextAlignmentCenter;
    _placeholderLabel.numberOfLines = 0;
    _placeholderLabel.hidden = YES;
    _placeholderLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *placeholderStack = [[UIStackView alloc]
        initWithArrangedSubviews:@[icon, _placeholderLabel]];
    placeholderStack.axis = UILayoutConstraintAxisVertical;
    placeholderStack.alignment = UIStackViewAlignmentCenter;
    placeholderStack.spacing = 8;
    placeholderStack.translatesAutoresizingMaskIntoConstraints = NO;
    [_placeholderView addSubview:placeholderStack];

    _widthConstraint = [self.widthAnchor constraintEqualToConstant:180];
    _imageHeightConstraint =
        [_imageView.heightAnchor constraintEqualToConstant:320];
    [NSLayoutConstraint activateConstraints:@[
        [self.heightAnchor constraintEqualToConstant:320],
        _widthConstraint,
        [_imageView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_imageView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_imageView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        _imageHeightConstraint,
        [_placeholderView.leadingAnchor constraintEqualToAnchor:_imageView.leadingAnchor],
        [_placeholderView.trailingAnchor constraintEqualToAnchor:_imageView.trailingAnchor],
        [_placeholderView.topAnchor constraintEqualToAnchor:_imageView.topAnchor],
        [_placeholderView.bottomAnchor constraintEqualToAnchor:_imageView.bottomAnchor],
        [placeholderStack.centerXAnchor constraintEqualToAnchor:_placeholderView.centerXAnchor],
        [placeholderStack.centerYAnchor constraintEqualToAnchor:_placeholderView.centerYAnchor],
        [placeholderStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:_placeholderView.leadingAnchor constant:12],
        [placeholderStack.trailingAnchor constraintLessThanOrEqualToAnchor:_placeholderView.trailingAnchor constant:-12],
    ]];
    [self addTarget:self action:@selector(tapped)
        forControlEvents:UIControlEventTouchUpInside];
    return self;
}

- (void)updateBorderColor {
    UIColor *border = [UIColor.separatorColor colorWithAlphaComponent:0.6];
    self.imageView.layer.borderColor =
        [border resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:
            previousTraitCollection]) {
        [self updateBorderColor];
    }
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.85 : 1.0; // 按压反馈，无动画
}

- (void)tapped {
    if (self.onTap) self.onTap();
}

- (void)applyImage:(UIImage *)image {
    self.imageView.image = image;
    self.placeholderView.hidden = YES;
    CGFloat aspect = image.size.height > 0
        ? image.size.width / image.size.height : 0.5625;
    // 高上限 320、宽上限 320：宽度 = clamp(320×宽高比)，高度随宽高比回算
    [self applyAspectRatio:aspect];
}

- (void)applyFailure {
    self.imageView.image = nil;
    self.placeholderView.hidden = NO;
    self.placeholderLabel.hidden = NO;
}

- (void)applyAspectRatio:(CGFloat)aspect {
    if (aspect <= 0) return;
    CGFloat width = MIN(MAX(320 * aspect, 140), 320);
    self.widthConstraint.constant = width;
    self.imageHeightConstraint.constant = MIN(width / MAX(aspect, 0.01), 320);
}

- (void)configureWithScreenshot:(ABScreenshot *)screenshot {
    [self applyAspectRatio:(CGFloat)screenshot.aspectRatio];
    [self configureWithURLString:screenshot.imageURL];
}

- (void)configureWithURLString:(NSString *)urlString {
    NSURL *url = [urlString isKindOfClass:NSString.class] && urlString.length > 0
        ? [NSURL URLWithString:urlString] : nil;
    self.requestedURL = url;
    self.placeholderView.hidden = NO;
    self.placeholderLabel.hidden = YES;
    if (!url) {
        [self applyFailure];
        return;
    }
    // 显示最长边 320pt，按屏幕 scale 降采样（约 960px），不压到图标的 240px
    CGFloat pixelSize = 320 * MAX(self.traitCollection.displayScale, 2);
    UIImage *cached = [ABImageLoader cachedImageAtURL:url targetPixelSize:pixelSize];
    if (cached) [self applyImage:cached];
    __weak typeof(self) weakSelf = self;
    [ABImageLoader loadImageAtURL:url targetPixelSize:pixelSize
                       completion:^(UIImage *image) {
        if (![weakSelf.requestedURL isEqual:url]) return;
        if (image) [weakSelf applyImage:image];
        else if (!weakSelf.imageView.image) [weakSelf applyFailure];
    }];
}

@end

/// 截图全屏查看：原生分页滚动 + 双指/双击缩放 + 关闭按钮 + 页码。
@interface ABSScreenshotViewerViewController : UIViewController <UIScrollViewDelegate>
- (instancetype)initWithURLStrings:(NSArray<NSString *> *)urlStrings
                        startIndex:(NSInteger)startIndex;
@end

@interface ABSScreenshotViewerViewController ()
@property (nonatomic, copy) NSArray<NSString *> *urlStrings;
@property (nonatomic, assign) NSInteger startIndex;
@property (nonatomic, strong) UIScrollView *pagingScrollView;
@property (nonatomic, strong) UIPageControl *pageControl;
@property (nonatomic, strong) UILabel *pageLabel;
@property (nonatomic, strong) NSMutableArray<UIScrollView *> *pageScrollViews;
@property (nonatomic, strong) NSMutableArray<UIImageView *> *pageImageViews;
@property (nonatomic, assign) BOOL didInitialScroll;
@end

@implementation ABSScreenshotViewerViewController

- (instancetype)initWithURLStrings:(NSArray<NSString *> *)urlStrings
                        startIndex:(NSInteger)startIndex {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        NSMutableArray<NSString *> *valid = [NSMutableArray array];
        for (id item in urlStrings) {
            if ([item isKindOfClass:NSString.class] && [item length] > 0) {
                [valid addObject:item];
            }
        }
        _urlStrings = [valid copy];
        _startIndex = MIN(MAX(startIndex, 0), MAX((NSInteger)valid.count - 1, 0));
        _pageScrollViews = [NSMutableArray array];
        _pageImageViews = [NSMutableArray array];
        self.modalPresentationStyle = UIModalPresentationFullScreen;
    }
    return self;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;

    _pagingScrollView = [UIScrollView new];
    _pagingScrollView.pagingEnabled = YES;
    _pagingScrollView.showsHorizontalScrollIndicator = NO;
    _pagingScrollView.delegate = self;
    _pagingScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_pagingScrollView];

    for (NSInteger i = 0; i < (NSInteger)self.urlStrings.count; i++) {
        UIScrollView *page = [UIScrollView new];
        page.minimumZoomScale = 1;
        page.maximumZoomScale = 4;
        page.showsHorizontalScrollIndicator = NO;
        page.showsVerticalScrollIndicator = NO;
        page.delegate = self;
        UIImageView *imageView = [UIImageView new];
        imageView.contentMode = UIViewContentModeScaleAspectFit;
        imageView.image = [ABImageLoader neutralPlaceholderImage];
        [page addSubview:imageView];
        UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc]
            initWithTarget:self action:@selector(handleDoubleTap:)];
        doubleTap.numberOfTapsRequired = 2;
        [page addGestureRecognizer:doubleTap];
        [_pagingScrollView addSubview:page];
        [_pageScrollViews addObject:page];
        [_pageImageViews addObject:imageView];

        NSURL *url = [NSURL URLWithString:self.urlStrings[i]];
        CGSize screenSize = UIScreen.mainScreen.bounds.size;
        CGFloat pixelSize = MAX(screenSize.width, screenSize.height) *
                            MAX(self.traitCollection.displayScale, 2);
        UIImage *cached = url
            ? [ABImageLoader cachedImageAtURL:url targetPixelSize:pixelSize] : nil;
        if (cached) imageView.image = cached;
        if (url) {
            __weak UIImageView *weakImageView = imageView;
            [ABImageLoader loadImageAtURL:url targetPixelSize:pixelSize
                               completion:^(UIImage *image) {
                if (image) weakImageView.image = image;
            }];
        }
    }

    UIButtonConfiguration *closeConfig =
        [UIButtonConfiguration plainButtonConfiguration];
    closeConfig.image = [ABTheme symbol:@"xmark.circle.fill"
                              pointSize:28 weight:UIImageSymbolWeightRegular];
    closeConfig.baseForegroundColor = UIColor.whiteColor;
    __weak typeof(self) weakSelf = self;
    UIButton *closeButton = [UIButton buttonWithConfiguration:closeConfig
        primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            [weakSelf dismissViewControllerAnimated:YES completion:nil];
        }]];
    closeButton.accessibilityLabel = @"关闭";
    closeButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:closeButton];

    _pageLabel = [UILabel new];
    _pageLabel.textColor = UIColor.whiteColor;
    _pageLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _pageLabel.adjustsFontForContentSizeCategory = YES;
    _pageLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_pageLabel];

    _pageControl = [UIPageControl new];
    _pageControl.numberOfPages = self.urlStrings.count;
    _pageControl.currentPage = self.startIndex;
    _pageControl.hidesForSinglePage = YES;
    _pageControl.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_pageControl];

    [NSLayoutConstraint activateConstraints:@[
        [_pagingScrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [_pagingScrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_pagingScrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_pagingScrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [closeButton.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:4],
        [closeButton.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8],
        [closeButton.widthAnchor constraintEqualToConstant:44],
        [closeButton.heightAnchor constraintEqualToConstant:44],
        [_pageLabel.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:14],
        [_pageLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_pageControl.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-8],
        [_pageControl.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
    ]];
    [self updatePageUI:self.startIndex];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize size = self.pagingScrollView.bounds.size;
    if (size.width == 0) return;
    self.pagingScrollView.contentSize =
        CGSizeMake(size.width * self.pageScrollViews.count, size.height);
    for (NSInteger i = 0; i < (NSInteger)self.pageScrollViews.count; i++) {
        UIScrollView *page = self.pageScrollViews[i];
        page.frame = CGRectMake(size.width * i, 0, size.width, size.height);
        if (page.zoomScale == 1) {
            self.pageImageViews[i].frame = page.bounds;
            page.contentSize = size;
        }
    }
    if (!self.didInitialScroll) {
        self.didInitialScroll = YES;
        self.pagingScrollView.contentOffset =
            CGPointMake(size.width * self.startIndex, 0);
    }
}

- (void)updatePageUI:(NSInteger)page {
    self.pageControl.currentPage = page;
    self.pageLabel.text = self.urlStrings.count > 0
        ? [NSString stringWithFormat:@"%ld / %lu", (long)page + 1,
           (unsigned long)self.urlStrings.count]
        : nil;
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != self.pagingScrollView) return;
    CGFloat width = scrollView.bounds.size.width;
    if (width == 0) return;
    NSInteger page = (NSInteger)lround(scrollView.contentOffset.x / width);
    page = MIN(MAX(page, 0), MAX((NSInteger)self.urlStrings.count - 1, 0));
    if (page != self.pageControl.currentPage) [self updatePageUI:page];
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    NSInteger index = [self.pageScrollViews indexOfObject:scrollView];
    return index == NSNotFound ? nil : self.pageImageViews[index];
}

- (void)handleDoubleTap:(UITapGestureRecognizer *)gesture {
    UIScrollView *page = (UIScrollView *)gesture.view;
    CGFloat target = page.zoomScale > 1 ? 1 : 2.5;
    [page setZoomScale:target animated:!UIAccessibilityIsReduceMotionEnabled()];
}

@end

@implementation ABAppDetailViewController

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [ABTheme applyReadableWidthToTableView:self.tableView];
}

- (instancetype)initWithApp:(ABSourceApp *)app {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) _app = app;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // 导航标题与 hero 大标题不重复：顶部只显示 hero 应用名，
    // 滚动越过 hero 后导航栏才出现应用名（App Store 式）。
    self.title = nil;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    // 单层干净背景：页面与所有行同为 systemBackground，分区标题是
    // 普通行（见 sectionTitleCell），不用 plain 分区头——plain 分区头
    // 默认吸顶，滚动时标题会钉在导航栏下；普通行随内容一起滚动。
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorColor = UIColor.separatorColor;

    [self updateNavMenu];
}

- (void)updateNavMenu {
    NSMutableArray *actions = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;
    UIAction *curatedAction = [ABCuratedActions menuActionForApp:self.app
        fromViewController:self onChange:^{
            [weakSelf updateNavMenu];
            [weakSelf.tableView reloadData];
        }];
    if (curatedAction) [actions addObject:curatedAction];
    NSString *sourceURL = [self validSourceURLString];
    if (sourceURL.length > 0) {
        // 文案按 URL 判断：GitHub 仓库才叫仓库，其余叫来源链接
        NSString *title = [ABAppPresentation
            isGitHubRepositoryURLString:sourceURL]
            ? @"查看 GitHub 仓库" : @"查看来源链接";
        [actions addObject:[UIAction actionWithTitle:title
                                               image:[UIImage systemImageNamed:@"chevron.left.forwardslash.chevron.right"]
                                          identifier:nil
                                             handler:^(__kindof UIAction *action) {
            [self openURLString:sourceURL];
        }]];
    }
    // 只有真实 Bundle ID 才提供复制；占位标识（local.owner/repo）
    // 不是真实 Bundle ID，改提供复制仓库标识，文案如实标注。
    NSString *realBundleID = self.app.realBundleIdentifier;
    if (realBundleID.length > 0) {
        [actions addObject:[UIAction actionWithTitle:@"复制 Bundle ID"
                                               image:[UIImage systemImageNamed:@"doc.on.doc"]
                                          identifier:nil
                                             handler:^(__kindof UIAction *action) {
            [self ab_copyText:realBundleID toast:@"Bundle ID 已复制"];
        }]];
    } else if (self.app.repositoryIdentifier.length > 0) {
        NSString *repository = self.app.repositoryIdentifier;
        [actions addObject:[UIAction actionWithTitle:@"复制仓库标识"
                                               image:[UIImage systemImageNamed:@"doc.on.doc"]
                                          identifier:nil
                                             handler:^(__kindof UIAction *action) {
            [self ab_copyText:repository toast:@"仓库标识已复制"];
        }]];
    }
    // 右上角：星标收藏（实心=已收藏）+ 更多操作菜单。
    // 星标放导航栏不挤 hero 操作行，大字号下也不溢出。
    NSMutableArray<UIBarButtonItem *> *rightItems = [NSMutableArray array];
    if (actions.count > 0) {
        UIBarButtonItem *more = [[UIBarButtonItem alloc]
            initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"]
                     menu:[UIMenu menuWithChildren:actions]];
        more.accessibilityLabel = @"更多操作";
        [rightItems addObject:more];
    }
    // 无稳定标识（无 Bundle ID/仓库/名称）的应用无法收藏，不放星标
    if ([ABUpdateMonitor monitorIdentityForApp:self.app].length > 0) {
    BOOL favorite = [ABFavorites isFavoriteApp:self.app];
    UIBarButtonItem *star = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:
            favorite ? @"star.fill" : @"star"]
                style:UIBarButtonItemStylePlain
               target:self action:@selector(toggleFavorite)];
    if (favorite) star.tintColor = ABTheme.accentColor;
    star.accessibilityLabel = favorite ? @"已收藏，点按取消收藏" : @"收藏";
    [rightItems addObject:star];
    }
    self.navigationItem.rightBarButtonItems = rightItems;
}

- (void)toggleFavorite {
    BOOL now = [ABFavorites toggleApp:self.app];
    [ABTheme selectionHaptic];
    [ABToast show:now ? @"已收藏，在商店「收藏」里查看" : @"已取消收藏"
           inView:self.view];
    // 星标状态替换交叉淡化（减弱动态时直接切换），画面不位移
    [ABTheme crossfadeView:self.navigationController.navigationBar
                   changes:^{ [self updateNavMenu]; }];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    // hero 图标高 100 + 上下边距，滚过约 96pt 后 hero 标题基本离屏
    CGFloat offset = scrollView.contentOffset.y + scrollView.adjustedContentInset.top;
    NSString *title = offset > 96 ? self.app.name : nil;
    if (![title isEqualToString:self.title]) self.title = title;
}

- (void)openURLString:(NSString *)string {
    if (![string isKindOfClass:NSString.class]) return;
    NSURL *url = [NSURL URLWithString:string];
    if (!url) return;
    NSString *scheme = url.scheme.lowercaseString;
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        SFSafariViewController *safari = [[SFSafariViewController alloc] initWithURL:url];
        safari.preferredControlTintColor = ABTheme.accentColor;
        [self presentViewController:safari animated:YES completion:nil];
    } else {
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    }
}

#pragma mark - 字段取值（准确性口径集中在这里）

/// 可打开的来源链接（http/https 且有 host）；无效/缺失返回 nil，
/// 详情页不展示点不开或误标的来源入口
- (nullable NSString *)validSourceURLString {
    NSString *url = [self.app.sourceURL
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return [ABAppPresentation isValidSourceURLString:url] ? url : nil;
}

/// 有效截图（http/https，保留声明宽高）；无效条目不占位、不进查看器
- (NSArray<ABScreenshot *> *)validScreenshots {
    NSMutableArray<ABScreenshot *> *shots = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (ABScreenshot *shot in self.app.screenshots ?: @[]) {
        if ([ABAppPresentation isValidSourceURLString:shot.imageURL] &&
            ![seen containsObject:shot.imageURL]) {
            [seen addObject:shot.imageURL];
            [shots addObject:shot];
        }
    }
    return shots;
}


/// 文案比较口径：去首尾空白、折叠连续空白，大小写不敏感。
/// 只用于判断 hero 副标题与「关于」是否同一句，不改展示原文。
- (NSString *)normalizedComparableText:(NSString *)text {
    if (![text isKindOfClass:NSString.class]) return @"";
    NSArray<NSString *> *parts = [text componentsSeparatedByCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (NSString *part in parts) if (part.length > 0) [words addObject:part];
    return [[words componentsJoinedByString:@" "] lowercaseString];
}

/// hero 只保留真正的短 subtitle：单段、长度适中，且不是开发者/类别
/// 本身。仓库应用常把整段 repo 描述同时写进 subtitle 与
/// localizedDescription（截图里占大半屏且与「关于」重复），这类长文
/// 不进 hero，完整描述只在「关于」出现一次。
- (nullable NSString *)shortHeroSubtitle {
    NSString *subtitle = [[ABAppPresentation displaySubtitleForApp:self.app]
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (subtitle.length == 0) return nil;
    if ([subtitle rangeOfCharacterFromSet:
            NSCharacterSet.newlineCharacterSet].location != NSNotFound)
        return nil;
    NSUInteger composedLength =
        [subtitle lengthOfBytesUsingEncoding:NSUTF32StringEncoding] / 4;
    if (composedLength > 64) return nil;
    NSString *normalized = [self normalizedComparableText:subtitle];
    NSString *developer = [self normalizedComparableText:
        self.app.displayDeveloperName];
    NSString *category = [self normalizedComparableText:
        self.app.displayCategory];
    if ((developer.length > 0 && [normalized isEqualToString:developer]) ||
        (category.length > 0 && [normalized isEqualToString:category]))
        return nil;
    return subtitle;
}

/// 无短 subtitle 时 hero 改显示「开发者 · 类别」；两者都缺失则不显示
/// 副标题行，绝不拿长描述凑数。
- (NSArray<NSString *> *)heroFallbackParts {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSString *developer = self.app.displayDeveloperName;
    NSString *category = self.app.displayCategory;
    if (developer.length > 0) [parts addObject:developer];
    if (category.length > 0 &&
        [self normalizedComparableText:category].length > 0 &&
        ![[self normalizedComparableText:category]
            isEqualToString:[self normalizedComparableText:developer]])
        [parts addObject:category];
    return parts;
}

- (nullable NSString *)heroSubtitleText {
    NSString *shortSubtitle = [self shortHeroSubtitle];
    if (shortSubtitle.length > 0) return shortSubtitle;
    NSArray<NSString *> *parts = [self heroFallbackParts];
    return parts.count > 0 ? [parts componentsJoinedByString:@" · "] : nil;
}

/// 「关于」实际展示文案：短 subtitle 已在 hero 显示且与描述完全相同
/// 时（如 AirBeep）不再重复一整个分区；长描述则只在这里完整显示。
- (NSString *)visibleAboutText {
    NSString *about = [self cleanedAboutText];
    NSString *shortSubtitle = [self shortHeroSubtitle];
    if (about.length > 0 && shortSubtitle.length > 0 &&
        [[self normalizedComparableText:about]
            isEqualToString:[self normalizedComparableText:shortSubtitle]])
        return @"";
    return about;
}

#pragma mark - Sections

- (BOOL)sectionVisible:(ABDetailSection)section {
    switch (section) {
        case ABDetailSectionHero: return YES;
        case ABDetailSectionInfoStrip: return [self infoStripItems].count > 0;
        // 「关于」只在有不重复的简介时显示；短 subtitle 已在 hero
        // 显示且与简介完全相同则整区省略，来源链接改到「信息」区末尾，
        // 不因去重丢掉入口。
        case ABDetailSectionAbout:
            return [self visibleAboutText].length > 0;
        case ABDetailSectionScreenshots:
            return [self validScreenshots].count > 0;
        case ABDetailSectionVersions: return self.app.versions.count > 0;
        // 权限与隐私：源里声明了 appPermissions 且能解析出条目才显示，
        // 未声明/空结构整区隐藏，不拿「未声明」占版面
        case ABDetailSectionPermissions:
            return [self permissionRows].count > 0;
        case ABDetailSectionMonitor: return YES;
        case ABDetailSectionInfo: return [self infoRows].count > 0;
        default: return NO;
    }
}

- (ABDetailSection)sectionAtIndex:(NSInteger)index {
    NSInteger current = -1;
    for (NSInteger section = 0; section < ABDetailSectionCount; section++) {
        if ([self sectionVisible:(ABDetailSection)section]) {
            current++;
            if (current == index) return (ABDetailSection)section;
        }
    }
    return ABDetailSectionHero;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    NSInteger count = 0;
    for (NSInteger section = 0; section < ABDetailSectionCount; section++) {
        if ([self sectionVisible:(ABDetailSection)section]) count++;
    }
    return count;
}

/// 分区标题文案；nil = 该分区无标题行（hero/信息条）
- (nullable NSString *)sectionTitle:(ABDetailSection)section {
    switch (section) {
        case ABDetailSectionAbout: return @"关于";
        case ABDetailSectionScreenshots: return @"预览";
        case ABDetailSectionVersions: return @"版本历史";
        case ABDetailSectionPermissions: return @"权限与隐私";
        case ABDetailSectionMonitor: return @"更新监控";
        case ABDetailSectionInfo: return @"信息";
        default: return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    ABDetailSection kind = [self sectionAtIndex:section];
    // 有标题的分区第一行是标题行（普通行，不吸顶，随内容滚动）
    NSInteger titleRows = [self sectionTitle:kind].length > 0 ? 1 : 0;
    switch (kind) {
        case ABDetailSectionAbout: {
            NSInteger rows = titleRows;
            if ([self visibleAboutText].length > 0) rows++;
            if ([self validSourceURLString].length > 0) rows++;
            return rows;
        }
        case ABDetailSectionVersions: return titleRows + self.app.versions.count;
        case ABDetailSectionPermissions:
            return titleRows + [self permissionRows].count;
        case ABDetailSectionMonitor: return titleRows + [self monitorRows].count;
        case ABDetailSectionInfo: return titleRows + [self infoRows].count;
        case ABDetailSectionScreenshots: return titleRows + 1;
        default: return 1;
    }
}

// 不实现 viewForHeader/titleForHeader：plain 样式分区头默认吸顶，
// 标题已改成普通行（sectionTitleCell），滚动时随内容走、不钉顶。

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if ([self sectionAtIndex:section] == ABDetailSectionPermissions) {
        return @"由源作者在源里声明，实际以安装后系统授权为准；重签可能改变部分权限。";
    }
    return nil;
}


/// 权限与隐私行：解析 appPermissions（entitlements + privacy），
/// 人话化标题 + 原始标识/用途说明作副文案。兼容源里两种写法：
/// entitlements 为字符串数组或 {name: ...} 对象数组；
/// privacy 为 {NSxxxUsageDescription: 用途} 字典或 {name, usageDescription} 数组。
/// 解析不出任何条目返回空数组，整区隐藏。
- (NSArray<NSDictionary *> *)permissionRows {
    NSDictionary *permissions = self.app.appPermissions;
    if (![permissions isKindOfClass:NSDictionary.class]) return @[];
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    // 隐私用途（NSxxxUsageDescription -> 相机/定位…，用途文案原样展示）
    id privacy = permissions[@"privacy"];
    NSMutableArray<NSArray<NSString *> *> *privacyPairs = [NSMutableArray array];
    if ([privacy isKindOfClass:NSDictionary.class]) {
        NSMutableArray<NSString *> *stringKeys = [NSMutableArray array];
        for (id key in [(NSDictionary *)privacy allKeys])
            if ([key isKindOfClass:NSString.class]) [stringKeys addObject:key];
        NSArray *keys = [stringKeys
            sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *key in keys) {
            id value = privacy[key];
            [privacyPairs addObject:@[key,
                [value isKindOfClass:NSString.class] ? value : @""]];
        }
    } else if ([privacy isKindOfClass:NSArray.class]) {
        for (id item in (NSArray *)privacy) {
            if ([item isKindOfClass:NSString.class]) {
                [privacyPairs addObject:@[item, @""]];
            } else if ([item isKindOfClass:NSDictionary.class]) {
                NSString *name = [item[@"name"] isKindOfClass:NSString.class]
                    ? item[@"name"] : nil;
                if (name.length == 0) continue;
                NSString *usage =
                    [item[@"usageDescription"] isKindOfClass:NSString.class]
                        ? item[@"usageDescription"] : @"";
                [privacyPairs addObject:@[name, usage]];
            }
        }
    }
    for (NSArray<NSString *> *pair in privacyPairs) {
        NSString *key = [pair[0] stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (key.length == 0 || [seen containsObject:key.lowercaseString])
            continue;
        [seen addObject:key.lowercaseString];
        NSString *usage = [pair[1] stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [rows addObject:@{
            @"title": [ABAppDetailViewController
                          humanizedPrivacyKey:key],
            @"value": usage.length > 0 ? usage : key,
        }];
    }

    // Entitlements（com.apple.developer.xxx -> 网络扩展/iCloud…）
    id entitlements = permissions[@"entitlements"];
    if ([entitlements isKindOfClass:NSArray.class]) {
        for (id item in (NSArray *)entitlements) {
            NSString *name = nil;
            if ([item isKindOfClass:NSString.class]) {
                name = item;
            } else if ([item isKindOfClass:NSDictionary.class]) {
                name = [item[@"name"] isKindOfClass:NSString.class]
                    ? item[@"name"] : nil;
            }
            name = [name stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (name.length == 0 ||
                [seen containsObject:name.lowercaseString])
                continue;
            [seen addObject:name.lowercaseString];
            BOOL isPrivate = [name hasPrefix:@"com.apple.private."] ||
                [name containsString:@".private."];
            [rows addObject:@{
                @"title": [ABAppDetailViewController
                              humanizedEntitlement:name],
                @"value": isPrivate
                    ? [NSString stringWithFormat:
                          @"私有权限，重签后可能失效 · %@", name]
                    : name,
                @"warning": @(isPrivate),
            }];
        }
    }
    return rows;
}

/// NSxxxUsageDescription -> 人话；未知键剥前缀后缀并拆驼峰，不编造含义
+ (NSString *)humanizedPrivacyKey:(NSString *)key {
    static NSDictionary<NSString *, NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @{
            @"NSCameraUsageDescription": @"相机",
            @"NSPhotoLibraryUsageDescription": @"相册",
            @"NSPhotoLibraryAddUsageDescription": @"保存到相册",
            @"NSMicrophoneUsageDescription": @"麦克风",
            @"NSLocationWhenInUseUsageDescription": @"定位（使用期间）",
            @"NSLocationAlwaysAndWhenInUseUsageDescription": @"定位（始终）",
            @"NSLocationAlwaysUsageDescription": @"定位（始终）",
            @"NSLocationUsageDescription": @"定位",
            @"NSContactsUsageDescription": @"通讯录",
            @"NSCalendarsUsageDescription": @"日历",
            @"NSCalendarsFullAccessUsageDescription": @"日历（完全访问）",
            @"NSCalendarsWriteOnlyAccessUsageDescription": @"日历（仅写入）",
            @"NSRemindersUsageDescription": @"提醒事项",
            @"NSRemindersFullAccessUsageDescription": @"提醒事项（完全访问）",
            @"NSMotionUsageDescription": @"运动与健身",
            @"NSHealthShareUsageDescription": @"健康数据（读取）",
            @"NSHealthUpdateUsageDescription": @"健康数据（写入）",
            @"NSHealthClinicalHealthRecordsShareUsageDescription": @"临床健康记录",
            @"NSBluetoothAlwaysUsageDescription": @"蓝牙",
            @"NSBluetoothPeripheralUsageDescription": @"蓝牙外设",
            @"NSLocalNetworkUsageDescription": @"本地网络",
            @"NSUserTrackingUsageDescription": @"跨 App 跟踪",
            @"NSSpeechRecognitionUsageDescription": @"语音识别",
            @"NSFaceIDUsageDescription": @"面容 ID",
            @"NSAppleMusicUsageDescription": @"音乐资料库",
            @"NSHomeKitUsageDescription": @"家庭（HomeKit）",
            @"NSSiriUsageDescription": @"Siri",
            @"NSFocusStatusUsageDescription": @"专注状态",
            @"NSNearbyInteractionUsageDescription": @"附近交互（UWB）",
            @"NSFallDetectionUsageDescription": @"跌倒检测",
            @"NSFileProviderDomainUsageDescription": @"文件提供者",
            @"NSDesktopFolderUsageDescription": @"桌面文件夹",
            @"NSDocumentsFolderUsageDescription": @"文稿文件夹",
            @"NSDownloadsFolderUsageDescription": @"下载文件夹",
            @"NSNetworkVolumesUsageDescription": @"网络卷",
            @"NSRemovableVolumesUsageDescription": @"可移动卷",
            @"NSSystemAdministrationUsageDescription": @"系统管理",
            @"NSAppleEventsUsageDescription": @"控制其他 App",
            @"NSVideoSubscriberAccountUsageDescription": @"视频订阅账户",
            @"NSAccessWalletUsageDescription": @"钱包",
            @"NSIdentityUsageDescription": @"身份验证",
            @"NSGameCenterFriendsUsageDescription": @"Game Center 好友",
            @"NSDriverKitUsageDescription": @"DriverKit 驱动",
            @"NSSystemExtensionUsageDescription": @"系统扩展",
            @"NSOSLogUsageDescription": @"系统日志",
            @"NSAlarmKitUsageDescription": @"闹钟",
        };
    });
    NSString *known = names[key];
    if (known.length > 0) return known;
    NSString *base = key;
    if ([base hasPrefix:@"NS"]) base = [base substringFromIndex:2];
    if ([base hasSuffix:@"UsageDescription"])
        base = [base substringToIndex:
            base.length - @"UsageDescription".length];
    return base.length > 0 ? base : key;
}

/// entitlement 标识 -> 人话；未知标识取末段拆连字符/驼峰展示，
/// 原始标识仍在副文案里，不丢信息
+ (NSString *)humanizedEntitlement:(NSString *)name {
    static NSDictionary<NSString *, NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @{
            @"com.apple.developer.networking.networkextension":
                @"网络扩展（VPN/隧道）",
            @"com.apple.developer.networking.vpn.api": @"VPN",
            @"com.apple.developer.networking.multicast": @"多播网络",
            @"com.apple.developer.networking.HotspotConfiguration":
                @"热点配置",
            @"com.apple.developer.networking.wifi-info": @"Wi-Fi 信息",
            @"com.apple.developer.networking.custom-protocol":
                @"自定义网络协议",
            @"com.apple.security.application-groups":
                @"应用组（共享数据）",
            @"com.apple.developer.icloud-container-identifiers": @"iCloud",
            @"com.apple.developer.icloud-services": @"iCloud 服务",
            @"com.apple.developer.ubiquity-container-identifiers": @"iCloud",
            @"com.apple.developer.ubiquity-kvstore-identifier":
                @"iCloud 键值存储",
            @"aps-environment": @"推送通知",
            @"com.apple.developer.associated-domains": @"关联域名",
            @"com.apple.developer.healthkit": @"健康（HealthKit）",
            @"com.apple.developer.healthkit.access": @"健康数据访问",
            @"com.apple.developer.homekit": @"家庭（HomeKit）",
            @"com.apple.developer.siri": @"Siri",
            @"com.apple.developer.in-app-payments": @"Apple Pay",
            @"com.apple.developer.pass-type-identifiers": @"钱包通行证",
            @"com.apple.developer.carplay-audio": @"CarPlay 音频",
            @"com.apple.developer.carplay-messaging": @"CarPlay 消息",
            @"com.apple.developer.carplay-maps": @"CarPlay 地图",
            @"com.apple.developer.usernotifications.time-sensitive":
                @"时效性通知",
            @"com.apple.developer.usernotifications.communication":
                @"通讯通知",
            @"com.apple.developer.devicecheck.appattest": @"App Attest",
            @"com.apple.developer.applesignin": @"通过 Apple 登录",
            @"com.apple.developer.authentication-services.autofill-credential-provider":
                @"自动填充凭据",
            @"com.apple.developer.nfc.readersession.formats": @"NFC 读取",
            @"com.apple.developer.contacts.notes": @"通讯录备注",
            @"com.apple.developer.weatherkit": @"天气（WeatherKit）",
            @"com.apple.developer.maps": @"地图（MapKit）",
            @"com.apple.developer.group-session": @"群组活动",
            @"com.apple.developer.family-controls": @"家长控制",
            @"com.apple.developer.device-information.user-assigned-device-name":
                @"设备名称",
            @"com.apple.developer.kernel.increased-memory-limit":
                @"更高内存上限",
            @"com.apple.developer.kernel.extended-virtual-addressing":
                @"扩展虚拟地址空间",
            @"com.apple.developer.increased-memory-limit": @"更高内存上限",
            @"get-task-allow": @"调试（get-task-allow）",
            @"com.apple.security.cs.allow-jit": @"JIT 编译",
            @"com.apple.security.cs.allow-unsigned-executable-memory":
                @"未签名可执行内存",
            @"com.apple.security.cs.disable-library-validation":
                @"关闭库校验",
            @"com.apple.security.app-sandbox": @"App 沙盒",
            @"com.apple.developer.default-data-protection": @"数据保护",
            @"com.apple.developer.data-protection": @"数据保护",
            @"com.apple.developer.networking.slicing.appcategory":
                @"网络切片",
            @"com.apple.developer.app-management": @"App 管理",
            @"com.apple.developer.classkit-environment": @"ClassKit",
            @"com.apple.developer.arkit": @"ARKit",
            @"com.apple.developer.background-modes": @"后台模式",
            @"com.apple.developer.live-activities": @"实时活动",
            @"com.apple.developer.push-to-talk": @"对讲机（Push to Talk）",
            @"com.apple.developer.sensitivecontentanalysis.client":
                @"敏感内容分析",
            @"com.apple.developer.shazamkit": @"ShazamKit",
            @"com.apple.developer.music": @"MusicKit",
            @"com.apple.developer.tvmusic": @"MusicKit",
            @"com.apple.developer.game-center": @"Game Center",
            @"com.apple.developer.storekit": @"StoreKit",
            @"com.apple.developer.in-app-purchase": @"App 内购买",
        };
    });
    NSString *known = names[name];
    if (known.length > 0) return known;
    // 前缀匹配：networkextension 的子类型、icloud 子项等归到大类
    if ([name hasPrefix:@"com.apple.developer.networking.networkextension"])
        return @"网络扩展（VPN/隧道）";
    if ([name hasPrefix:@"com.apple.developer.icloud"] ||
        [name hasPrefix:@"com.apple.developer.ubiquity"])
        return @"iCloud";
    if ([name hasPrefix:@"com.apple.developer.carplay"])
        return @"CarPlay";
    if ([name hasPrefix:@"com.apple.developer.nfc"])
        return @"NFC";
    if ([name hasPrefix:@"com.apple.private."] ||
        [name containsString:@".private."])
        return @"私有权限";
    NSString *last = [name componentsSeparatedByString:@"."].lastObject
        ?: name;
    last = [last stringByReplacingOccurrencesOfString:@"-"
                                           withString:@" "];
    return last.length > 0 ? last : name;
}

- (UITableViewCell *)permissionCellAtRow:(NSInteger)row {
    NSDictionary *info = [self permissionRows][row];
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.backgroundColor = UIColor.systemBackgroundColor;
    cell.contentView.backgroundColor = UIColor.systemBackgroundColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    UIListContentConfiguration *content =
        [UIListContentConfiguration subtitleCellConfiguration];
    content.text = info[@"title"];
    content.secondaryText = info[@"value"];
    content.textProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    content.secondaryTextProperties.color = [info[@"warning"] boolValue]
        ? ABTheme.statusWarningColor : ABTheme.secondaryTextColor;
    content.secondaryTextProperties.numberOfLines = 0;
    content.directionalLayoutMargins =
        NSDirectionalEdgeInsetsMake(9, 16, 9, 16);
    cell.contentConfiguration = content;
    return cell;
}

/// 更新监控行：已装版本（推断，可修正）/状态/暂停/取消。
/// Alxa 本体版本准确、不可取消。
- (NSArray<NSDictionary *> *)monitorRows {
    NSMutableArray *rows = [NSMutableArray array];
    NSString *installed = [ABUpdateMonitor installedVersionForApp:self.app];
    if (installed.length > 0) {
        [rows addObject:@{@"title": @"已装版本", @"value": installed,
                          @"key": @"installed"}];
        BOOL update = [ABUpdateMonitor hasUpdateForApp:self.app];
        BOOL paused = [ABUpdateMonitor isPausedApp:self.app];
        [rows addObject:@{@"title": @"状态",
            @"value": paused ? @"已暂停" : (update ? @"可更新" : @"已是最新"),
            @"key": @"status"}];
        if (!self.app.isAltBridgeApp) {
            [rows addObject:@{@"title": paused ? @"恢复监控" : @"暂停监控",
                              @"value": @"", @"key": @"pause", @"link": @YES}];
            [rows addObject:@{@"title": @"取消监控", @"value": @"",
                              @"key": @"remove", @"link": @YES}];
        }
    } else {
        [rows addObject:@{@"title": @"未监控", @"value": @"获取后自动纳入",
                          @"key": @"none"}];
        [rows addObject:@{@"title": @"手动添加监控", @"value": @"",
                          @"key": @"installed", @"link": @YES}];
    }
    return rows;
}

- (UITableViewCell *)monitorCellAtRow:(NSInteger)row {
    NSDictionary *info = [self monitorRows][row];
    UITableViewCell *cell = [UITableViewCell new];
    cell.backgroundColor = UIColor.systemBackgroundColor;
    cell.contentView.backgroundColor = UIColor.systemBackgroundColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    UIListContentConfiguration *content =
        [UIListContentConfiguration valueCellConfiguration];
    content.text = info[@"title"];
    content.secondaryText = info[@"value"];
    content.textProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    content.textProperties.numberOfLines = 0;
    if ([info[@"link"] boolValue])
        content.textProperties.color = ABTheme.accentColor;
    content.secondaryTextProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    content.secondaryTextProperties.color =
        [info[@"value"] isEqualToString:@"可更新"]
            ? ABTheme.accentColor : ABTheme.secondaryTextColor;
    content.secondaryTextProperties.numberOfLines = 0;
    content.directionalLayoutMargins =
        NSDirectionalEdgeInsetsMake(11, 16, 11, 16);
    cell.contentConfiguration = content;
    if ([info[@"key"] isEqualToString:@"installed"] &&
        !self.app.isAltBridgeApp)
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    else
        cell.selectionStyle = [info[@"link"] boolValue]
            ? UITableViewCellSelectionStyleDefault
            : UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)editInstalledVersion {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"已装版本"
            message:@"填你实际安装的版本号，更新提示以此为准。"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = [ABUpdateMonitor installedVersionForApp:self.app];
        field.placeholder = self.app.latestVersion.displayVersion;
        field.accessibilityLabel = @"已装版本号";
        field.keyboardType = UIKeyboardTypeASCIICapable;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.spellCheckingType = UITextSpellCheckingTypeNo;
        field.smartDashesType = UITextSmartDashesTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.returnKeyType = UIReturnKeyDone;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            NSString *value = [weakAlert.textFields.firstObject.text
                stringByTrimmingCharactersInSet:
                    NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (value.length > 0) {
                [ABUpdateMonitor setInstalledVersion:value
                                              forApp:weakSelf.app];
                [weakSelf.tableView reloadData];
            } else {
                [ABToast show:@"未保存：版本号不能为空，如需取消监控点铃铛"
                       inView:weakSelf.view];
            }
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    alert.preferredAction = alert.actions.firstObject;
    [self presentViewController:alert animated:YES completion:nil];
}

/// 安装包变体选择：自动 / 锁定某个变体（派生 pattern 存本地，刷新生效）
- (void)presentAssetSelection {
    ABAppVersion *version = self.app.latestVersion;
    NSString *patternKey = self.app.repositoryIdentifier ?: self.app.bundleIdentifier;
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:@"安装包选择"
        message:@"锁定后每次更新都选同类变体；匹配不到时自动回退。"
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"自动选择"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
            [ABStore setAssetPattern:nil forKey:patternKey];
            [ABLocalSource invalidateCache];
            [weakSelf.tableView reloadData];
        }]];
    for (NSDictionary *asset in version.assets ?: @[]) {
        NSString *name = asset[@"name"];
        if (![name isKindOfClass:NSString.class]) continue;
        [sheet addAction:[UIAlertAction actionWithTitle:name
            style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
                [ABStore setAssetPattern:
                    [ABStore derivedAssetPatternForName:name] forKey:patternKey];
                [ABLocalSource invalidateCache];
                [weakSelf.tableView reloadData];
            }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(
        CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}

/// 信息区（版本/大小/更新/来源在信息条，不在这里重复）：
/// 有值才显示、没值隐藏整行（Allen 2026-12-20），不显示「—」占位；
/// 开发者/类别已作为 hero 兜底副标题显示时不再重复。
/// 假 Bundle ID 不当真实字段：保留仓库标识行；连仓库标识都没有则隐藏。
- (NSArray<NSDictionary *> *)infoRows {
    NSMutableArray *rows = [NSMutableArray array];
    ABAppVersion *version = self.app.latestVersion;
    NSString *developer = self.app.displayDeveloperName;
    // hero 用「开发者 · 类别」兜底时，信息区不再重复这两项；
    // hero 是短 subtitle 时两项照常完整展示。
    NSArray<NSString *> *heroParts = [self shortHeroSubtitle].length > 0
        ? @[] : [self heroFallbackParts];
    BOOL developerInHero = developer.length > 0 &&
        [heroParts containsObject:developer];
    if (!developerInHero && developer.length > 0) {
        [rows addObject:@{@"title": @"开发者", @"value": developer}];
    }
    NSString *category = self.app.displayCategory;
    BOOL categoryInHero = category.length > 0 &&
        [heroParts containsObject:category];
    if (!categoryInHero && category.length > 0) {
        [rows addObject:@{@"title": @"类别", @"value": category}];
    }
    // min/maxOS 先规范化（去重复 iOS 前缀、校验数字），无效按缺失隐藏，
    // 绝不拼出「iOS iOS 15 或更高版本」或把垃圾值当系统要求
    if (version.osRequirementText.length > 0) {
        [rows addObject:@{@"title": @"需要 iOS",
                          @"value": version.osRequirementText}];
    }
    // 与当前系统不兼容才标注（需要 iOS x / 最高支持 iOS x），兼容不打扰
    if (version.osAvailabilityText.length > 0) {
        [rows addObject:@{@"title": @"系统兼容",
                          @"value": version.osAvailabilityText,
                          @"warning": @YES}];
    }
    if (version.isBeta) {
        [rows addObject:@{@"title": @"版本类型", @"value": @"Beta 测试版"}];
    }
    // 安装包选择：多变体或已锁定时显示，点按切换锁定
    NSString *patternKey = self.app.repositoryIdentifier ?: self.app.bundleIdentifier;
    NSString *pattern = [ABStore assetPatternForKey:patternKey];
    if (version.assets.count > 1 || pattern.length > 0) {
        NSString *value = pattern.length > 0
            ? [NSString stringWithFormat:@"已锁定 %@", pattern]
            : @"自动选择";
        [rows addObject:@{@"title": @"安装包选择", @"value": value,
                          @"assetSelect": @YES}];
    }
    NSString *realBundleID = self.app.realBundleIdentifier;
    NSString *bundleValue;
    if (realBundleID.length > 0) {
        bundleValue = realBundleID;
    } else if (self.app.repositoryIdentifier.length > 0) {
        bundleValue = [NSString stringWithFormat:@"未提供（仓库标识 %@）",
                       self.app.repositoryIdentifier];
    }
    if (bundleValue.length > 0) {
        [rows addObject:@{@"title": @"Bundle ID", @"value": bundleValue}];
    }
    // 「关于」因与 hero 短 subtitle 完全相同被省略时，来源链接
    // 挪到信息区末尾保留入口；有「关于」时链接仍在关于区。
    if ([self visibleAboutText].length == 0 &&
        [self validSourceURLString].length > 0) {
        [rows addObject:@{@"title": [ABAppPresentation
                              sourceLinkTitleForURLString:
                                  [self validSourceURLString]],
                          @"value": @"", @"link": @YES}];
    }
    return rows;
}

#pragma mark - Cells

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    ABDetailSection kind = [self sectionAtIndex:indexPath.section];
    NSString *title = [self sectionTitle:kind];
    if (title.length > 0 && indexPath.row == 0) {
        return [self sectionTitleCell:title];
    }
    // 标题行占一行，内容行号减一
    NSInteger row = indexPath.row - (title.length > 0 ? 1 : 0);
    switch (kind) {
        case ABDetailSectionHero: return [self heroCell];
        case ABDetailSectionInfoStrip: return [self infoStripCell];
        case ABDetailSectionAbout: {
            BOOL hasAbout = [self visibleAboutText].length > 0;
            if (hasAbout && row == 0) return [self aboutCell];
            return [self sourceLinkCell];
        }
        case ABDetailSectionScreenshots: return [self screenshotsCell];
        case ABDetailSectionVersions: return [self versionCellAtRow:row];
        case ABDetailSectionPermissions:
            return [self permissionCellAtRow:row];
        case ABDetailSectionMonitor: return [self monitorCellAtRow:row];
        case ABDetailSectionInfo:
            if ([[self infoRows][row][@"link"] boolValue])
                return [self sourceLinkCell];
            return [self infoCellAtRow:row];
        default: return [UITableViewCell new];
    }
}

/// 分区标题普通行：与页面同底色、无分隔线，滚动时随内容走（不吸顶）。
/// 视觉与原分区头一致（20pt 粗体、左右 16、上 16 下 6）。
- (UITableViewCell *)sectionTitleCell:(NSString *)title {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.backgroundColor = UIColor.systemBackgroundColor;
    cell.contentView.backgroundColor = UIColor.systemBackgroundColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
    UILabel *label = [UILabel new];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = title;
    label.font = [UIFontMetrics.defaultMetrics scaledFontForFont:
        [UIFont systemFontOfSize:20 weight:UIFontWeightBold]
         maximumPointSize:22]; // 大字号封顶，标题不压内容
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 0;
    label.accessibilityTraits |= UIAccessibilityTraitHeader;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [label.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:14],
        [label.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-4],
    ]];
    return cell;
}

- (UITableViewCell *)heroCell {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.backgroundColor = UIColor.systemBackgroundColor;
    cell.contentView.backgroundColor = UIColor.systemBackgroundColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);

    ABIconView *icon = [ABIconView new];
    icon.preferredPixelSize = 100 * MAX(self.traitCollection.displayScale, 2);
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    // 图标链接无效（非 http/https）按无图标走首字母占位，不硬加载
    NSURL *iconURL = [ABAppPresentation isValidSourceURLString:self.app.iconURL]
        ? [NSURL URLWithString:[self.app.iconURL
              stringByTrimmingCharactersInSet:
                  NSCharacterSet.whitespaceAndNewlineCharacterSet]]
        : nil;
    [icon setIconURL:iconURL name:self.app.name tintHex:self.app.tintColor];

    UILabel *name = [UILabel new];
    name.translatesAutoresizingMaskIntoConstraints = NO;
    name.text = self.app.name;
    name.font = [UIFontMetrics.defaultMetrics scaledFontForFont:
        [UIFont systemFontOfSize:22 weight:UIFontWeightBold]];
    name.adjustsFontForContentSizeCategory = YES;
    name.numberOfLines = 0; // AX 下换行不截断

    UILabel *subtitle = [UILabel new];
    subtitle.translatesAutoresizingMaskIntoConstraints = NO;
    // hero 只显示短 subtitle；长描述/与关于重复的长文改开发者 · 类别，
    // 完整描述只在「关于」出现一次（列表行/卡片仍用统一副标题逻辑，
    // 各自限 2 行截断）。
    NSString *subtitleText = [self heroSubtitleText];
    // Beta / 系统不兼容在 hero 就标注，不用翻到信息区才发现
    NSMutableArray<NSString *> *badges = [NSMutableArray array];
    if (self.app.latestVersion.isBeta) [badges addObject:@"Beta"];
    if (self.app.latestVersion.osAvailabilityText.length > 0)
        [badges addObject:self.app.latestVersion.osAvailabilityText];
    if (badges.count > 0) {
        NSString *badgeText = [badges componentsJoinedByString:@" · "];
        subtitleText = subtitleText.length > 0
            ? [NSString stringWithFormat:@"%@ · %@", subtitleText, badgeText]
            : badgeText;
    }
    subtitle.text = subtitleText;
    subtitle.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    subtitle.textColor = ABTheme.secondaryTextColor;
    subtitle.adjustsFontForContentSizeCategory = YES;
    subtitle.numberOfLines = 2; // hero 副标题最多 2 行，尾部截断
    subtitle.lineBreakMode = NSLineBreakByTruncatingTail;
    subtitle.hidden = subtitleText.length == 0;

    UIButtonConfiguration *getConfig = [UIButtonConfiguration filledButtonConfiguration];
    getConfig.title = @"获取";
    getConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    getConfig.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
    // 热区 44、视觉胶囊保持约 36：背景上下各内缩 4
    UIBackgroundConfiguration *getBackground = getConfig.background;

    getBackground.backgroundInsets = NSDirectionalEdgeInsetsMake(6, 0, 6, 0);

    getConfig.background = getBackground;
    // 填充底配白字深浅都达标（深色不用提亮 accent 当底）
    getConfig.baseBackgroundColor = ABTheme.accentFilledBackgroundColor;
    getConfig.baseForegroundColor = UIColor.whiteColor;
    getConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
            NSMutableDictionary *updated = [attrs mutableCopy];
            updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                scaledFontForFont:[UIFont systemFontOfSize:15
                                                    weight:UIFontWeightBold]
                 maximumPointSize:16]; // 封顶：与加入我的源并排不互挤
            return updated;
        };
    __weak typeof(self) weakSelf = self;
    __block ABGetButton *getButtonRef = nil;
    ABGetButton *getButton = [ABGetButton buttonWithConfiguration:getConfig
        primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            if (getButtonRef.isDownloading) {
                [ABIPAShare cancelDownloadForKey:getButtonRef.downloadKey];
            } else {
                [weakSelf presentGetActions];
            }
        }]];
    getButtonRef = getButton;
    getButton.appName = self.app.name;
    BOOL hasUpdate = [ABUpdateMonitor hasUpdateForApp:self.app];
    getButton.updateAvailable = hasUpdate;
    getButton.downloadKey = self.app.latestVersion.downloadURL;
    getButton.hidden = self.app.latestVersion.downloadURL.length == 0;
    // 长按「获取」出与列表行长按同一组菜单；点按仍弹 actionSheet
    getButton.menu = [UIMenu menuWithTitle:self.app.name
        children:[ABAppGetActions contextMenuActionsForApp:self.app
                                                    version:self.app.latestVersion
                                         fromViewController:self]];
    getButton.translatesAutoresizingMaskIntoConstraints = NO;
    [getButton.heightAnchor constraintEqualToConstant:44].active = YES; // 热区44，背景内缩保视觉
    [getButton.widthAnchor constraintGreaterThanOrEqualToConstant:64].active = YES;
    getButton.titleLabel.numberOfLines = 1;
    getButton.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [getButton setContentHuggingPriority:UILayoutPriorityRequired
                                 forAxis:UILayoutConstraintAxisHorizontal];
    [getButton setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                forAxis:UILayoutConstraintAxisHorizontal];

    // 次级胶囊按入口：来源为我的源时不显示（只留获取，移除去源
    // 管理）；从其他源进来未加入显示加入我的源、已加入显示已加入
    // （点按移除带确认）。智能识别：有仓库转仓库收录、无仓库精选
    // 引用；已加入覆盖两种形态。
    UIButton *curateButton = nil;
    if ([ABCuratedActions shouldShowJoinActionForApp:self.app]) {
        BOOL curated = [ABCuratedActions isInMySourceApp:self.app];
        UIButtonConfiguration *curateConfig =
            [UIButtonConfiguration grayButtonConfiguration];
        curateConfig.title = curated ? @"已加入我的源" : @"加入我的源"; // 完整文案不歧义，靠缩小图标/按钮与收紧间距腾宽
        curateConfig.image = [UIImage systemImageNamed:
            curated ? @"checkmark" : @"plus"];
        curateConfig.imagePadding = 4;
        curateConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        curateConfig.contentInsets = NSDirectionalEdgeInsetsMake(6, 10, 6, 10);
        UIBackgroundConfiguration *curateBackground = curateConfig.background;
        curateBackground.backgroundInsets =
            NSDirectionalEdgeInsetsMake(6, 0, 6, 0);
        curateConfig.background = curateBackground;
        curateConfig.titleTextAttributesTransformer =
            ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
                NSMutableDictionary *updated = [attrs mutableCopy];
                updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                    scaledFontForFont:[UIFont systemFontOfSize:14
                                                        weight:UIFontWeightSemibold]
                     maximumPointSize:15]; // 封顶：完整文案单行不溢出
                return updated;
            };
        curateButton = [UIButton buttonWithConfiguration:curateConfig
            primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
                [ABCuratedActions toggleApp:weakSelf.app
                         fromViewController:weakSelf onChange:^{
                    [weakSelf updateNavMenu];
                    [weakSelf.tableView reloadData];
                }];
            }]];
        curateButton.translatesAutoresizingMaskIntoConstraints = NO;
        curateButton.titleLabel.numberOfLines = 1;
        curateButton.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        curateButton.titleLabel.numberOfLines = 1;
        curateButton.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [curateButton setContentHuggingPriority:UILayoutPriorityRequired
                                        forAxis:UILayoutConstraintAxisHorizontal];
        [curateButton setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                       forAxis:UILayoutConstraintAxisHorizontal];
        [curateButton.heightAnchor constraintEqualToConstant:44].active = YES;
        curateButton.accessibilityLabel = curated
            ? @"已在我的源，点按移除" : @"添加到我的源";
    }
    // 已装 → 最新：有新版时在按钮上方明示，不再点进来只看到「获取」困惑
    UILabel *updateLabel = [UILabel new];
    updateLabel.translatesAutoresizingMaskIntoConstraints = NO;
    NSString *installedVersion =
        [ABUpdateMonitor installedVersionForApp:self.app];
    if (hasUpdate && installedVersion.length > 0) {
        // 本地有旧版文件说「已下载」，只有监控记录说「已装」
        ABDownloadedIPA *localOld = [ABDownloadLibrary
            latestItemForBundleIdentifier:self.app.realBundleIdentifier
                                  appName:self.app.name];
        BOOL localIsOld = localOld.version.length > 0 &&
            ![ABDownloadLibrary itemForSourceURL:
                self.app.latestVersion.downloadURL];
        updateLabel.text = [NSString stringWithFormat:
            localIsOld ? @"已下载 v%@ → 最新 v%@"
                       : @"已装 v%@ → 最新 v%@",
            localIsOld ? localOld.version : installedVersion,
            self.app.latestVersion.displayVersion];
        updateLabel.font = [UIFont preferredFontForTextStyle:
            UIFontTextStyleSubheadline];
        updateLabel.textColor = ABTheme.accentColor;
        updateLabel.adjustsFontForContentSizeCategory = YES;
        updateLabel.numberOfLines = 0;
    } else {
        updateLabel.hidden = YES;
    }
    // 监控铃铛放顶部操作区（Allen：手动添加入口太深）：空心=未监控
    // 点按填已装版本加入，实心=已监控点按确认取消；本体恒监控不显示
    UIButton *bellButton = nil;
    if (!self.app.isAltBridgeApp) {
        BOOL monitored = installedVersion.length > 0;
        UIButtonConfiguration *bellConfig =
            [UIButtonConfiguration grayButtonConfiguration];
        bellConfig.image = [UIImage systemImageNamed:
            monitored ? @"bell.fill" : @"bell"];
        bellConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        bellConfig.contentInsets = NSDirectionalEdgeInsetsZero;
        UIBackgroundConfiguration *bellBackground = bellConfig.background;
        bellBackground.backgroundInsets =
            NSDirectionalEdgeInsetsMake(6, 6, 6, 6); // 44热区四边等缩6，视觉32正圆
        bellConfig.background = bellBackground;
        if (monitored)
            bellConfig.baseForegroundColor = ABTheme.accentColor;
        bellButton = [UIButton buttonWithConfiguration:bellConfig
            primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
                if ([ABUpdateMonitor installedVersionForApp:weakSelf.app].length == 0) {
                    [weakSelf editInstalledVersion];
                } else {
                    UIAlertController *confirm = [UIAlertController
                        alertControllerWithTitle:@"取消监控？"
                            message:@"取消后不再提示这个应用的更新。"
                        preferredStyle:UIAlertControllerStyleAlert];
                    [confirm addAction:[UIAlertAction
                        actionWithTitle:@"取消监控"
                            style:UIAlertActionStyleDestructive
                        handler:^(UIAlertAction *a) {
                            [ABUpdateMonitor removeApp:weakSelf.app];
                            [ABTheme crossfadeView:weakSelf.tableView
                                           changes:^{ [weakSelf.tableView reloadData]; }];
                        }]];
                    [confirm addAction:[UIAlertAction actionWithTitle:@"保留"
                        style:UIAlertActionStyleCancel handler:nil]];
                    [weakSelf presentViewController:confirm
                                           animated:YES completion:nil];
                }
            }]];
        bellButton.translatesAutoresizingMaskIntoConstraints = NO;
        [bellButton.heightAnchor constraintEqualToConstant:44].active = YES;
        [bellButton.widthAnchor constraintEqualToConstant:44].active = YES; // 与高相等，胶囊即正圆
        [bellButton setContentHuggingPriority:UILayoutPriorityRequired
                                      forAxis:UILayoutConstraintAxisHorizontal];
        [bellButton setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                    forAxis:UILayoutConstraintAxisHorizontal];
        bellButton.accessibilityLabel = monitored
            ? @"已加入更新监控，点按取消" : @"加入更新监控";
    }
    NSMutableArray *rowButtons = [NSMutableArray arrayWithObject:getButton];
    if (curateButton) [rowButtons addObject:curateButton];
    if (bellButton) [rowButtons addObject:bellButton];
    UIStackView *buttonRow = [[UIStackView alloc]
        initWithArrangedSubviews:rowButtons];
    BOOL axCategory = UIContentSizeCategoryIsAccessibilityCategory(
        self.traitCollection.preferredContentSizeCategory);
    buttonRow.axis = axCategory ? UILayoutConstraintAxisVertical
                                : UILayoutConstraintAxisHorizontal;
    buttonRow.alignment = axCategory ? UIStackViewAlignmentLeading
                                     : UIStackViewAlignmentCenter;
    buttonRow.spacing = 8;
    buttonRow.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[name, subtitle, updateLabel, buttonRow]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentLeading;
    stack.spacing = 5;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    [cell.contentView addSubview:icon];
    [cell.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [icon.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:16],
        [icon.bottomAnchor constraintLessThanOrEqualToAnchor:cell.contentView.bottomAnchor constant:-16],
        [icon.widthAnchor constraintEqualToConstant:
            UIContentSizeCategoryIsAccessibilityCategory(
                self.traitCollection.preferredContentSizeCategory) ? 76 : 84], // 图标收小给完整按钮文案腾宽
        [icon.heightAnchor constraintEqualToAnchor:icon.widthAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:16],
        [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-16],
    ]];
    return cell;
}

/// 获取菜单与列表行/卡片共用 ABAppGetActions，不再各写一份
- (void)presentGetActions {
    [ABAppGetActions presentForApp:self.app
                           version:self.app.latestVersion
                fromViewController:self];
}

/// 信息条：有值才占一列，没值隐藏（与信息区同一口径）
- (NSArray *)infoStripItems {
    ABAppVersion *version = self.app.latestVersion;
    NSMutableArray *items = [NSMutableArray array];
    if (version && ![version.displayVersion isEqualToString:@"—"])
        [items addObject:@[@"版本",
            [NSString stringWithFormat:@"v%@", version.displayVersion]]];
    if (version.size > 0)
        [items addObject:@[@"大小", [ABTheme formatBytes:version.size]]];
    if (version.date)
        [items addObject:@[@"更新",
            [ABAppPresentation relativeDateTextForDate:version.date]]];
    NSString *source = [ABAppPresentation displaySourceNameForApp:self.app
                                                    preferredName:self.sourceName];
    if (source.length > 0) [items addObject:@[@"来源", source]];
    return items;
}

- (UITableViewCell *)infoStripCell {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.backgroundColor = UIColor.systemBackgroundColor;
    cell.contentView.backgroundColor = UIColor.systemBackgroundColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);

    NSArray *items = [self infoStripItems];
    // AX 字号下四列太挤，改 2×2；普通字号保持四列信息条
    BOOL axSize = UIContentSizeCategoryIsAccessibilityCategory(
        self.traitCollection.preferredContentSizeCategory);
    UIStackView *row = [UIStackView new];
    row.axis = UILayoutConstraintAxisVertical;
    row.spacing = 12;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    NSInteger columns = axSize ? 2 : MAX(1, MIN(4, (NSInteger)items.count));
    for (NSInteger r = 0; r * columns < (NSInteger)items.count; r++) {
        UIStackView *line = [UIStackView new];
        line.axis = UILayoutConstraintAxisHorizontal;
        line.distribution = UIStackViewDistributionFillEqually;
        for (NSInteger c = 0; c < columns; c++) {
            NSInteger i = r * columns + c;
            if (i >= (NSInteger)items.count) break;
            UILabel *caption = [UILabel new];
            caption.translatesAutoresizingMaskIntoConstraints = NO;
            caption.text = items[i][0];
            caption.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption2];
            caption.textColor = ABTheme.secondaryTextColor;
            caption.textAlignment = NSTextAlignmentCenter;
            caption.adjustsFontForContentSizeCategory = YES;
            caption.numberOfLines = 0;
            UILabel *value = [UILabel new];
            value.translatesAutoresizingMaskIntoConstraints = NO;
            value.text = items[i][1];
            value.font = [UIFontMetrics.defaultMetrics scaledFontForFont:
                [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]
                 maximumPointSize:17];
            value.textAlignment = NSTextAlignmentCenter;
            value.adjustsFontForContentSizeCategory = YES;
            value.numberOfLines = 0; // 长值换行，不缩字号不截断
            UIStackView *column = [[UIStackView alloc]
                initWithArrangedSubviews:@[caption, value]];
            column.axis = UILayoutConstraintAxisVertical;
            column.spacing = 2;
            if (c > 0) {
                UIView *divider = [UIView new];
                divider.backgroundColor = UIColor.separatorColor;
                divider.translatesAutoresizingMaskIntoConstraints = NO;
                [column addSubview:divider];
                [NSLayoutConstraint activateConstraints:@[
                    [divider.leadingAnchor constraintEqualToAnchor:column.leadingAnchor],
                    [divider.topAnchor constraintEqualToAnchor:column.topAnchor constant:2],
                    [divider.bottomAnchor constraintEqualToAnchor:column.bottomAnchor constant:-2],
                    [divider.widthAnchor constraintEqualToConstant:0.5],
                ]];
            }
            [line addArrangedSubview:column];
        }
        [row addArrangedSubview:line];
    }
    [cell.contentView addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:8],
        [row.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-8],
        [row.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
        [row.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
    ]];
    return cell;
}

- (NSString *)cleanedAboutText {
    NSString *text = self.app.localizedDescription ?: @"";
    // 描述末尾若拼了「来源：<裸URL>」，去掉它，改用下面的可点行
    NSRegularExpression *regex = [NSRegularExpression
        regularExpressionWithPattern:@"\\s*来源[:：]\\s*https?://\\S+\\s*$"
                             options:0 error:nil];
    text = [regex stringByReplacingMatchesInString:text options:0
        range:NSMakeRange(0, text.length) withTemplate:@""];
    return [text stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

- (UITableViewCell *)aboutCell {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.backgroundColor = UIColor.systemBackgroundColor;
    cell.contentView.backgroundColor = UIColor.systemBackgroundColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    NSString *text = [self visibleAboutText];
    // 关于按 Markdown 渲染（标题/列表/链接等），可选中复制
    UIFont *aboutFont = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    ABMarkdownTextView *label = [[ABMarkdownTextView alloc]
        initWithMarkdown:text baseFont:aboutFont];
    if (!self.aboutExpanded) {
        // 折叠态约 3 行高，超出裁切；点「更多」展开全文
        label.clipsToBounds = YES;
        [label.heightAnchor constraintLessThanOrEqualToConstant:
            aboutFont.lineHeight * 3 + 12].active = YES;
    }
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[label]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [label.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
    // 动作行紧贴描述：更多在左、翻译靠右，同一行不再上下堆叠留空
    NSMutableArray<UIView *> *actionViews = [NSMutableArray array];
    if (text.length > 90) {
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        config.title = self.aboutExpanded ? @"收起" : @"更多";
        config.contentInsets = NSDirectionalEdgeInsetsZero;
        config.baseForegroundColor = ABTheme.accentColor;
        config.titleTextAttributesTransformer =
            ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
                NSMutableDictionary *updated = [attrs mutableCopy];
                updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                    scaledFontForFont:[UIFont systemFontOfSize:15
                                                        weight:UIFontWeightSemibold]];
                return updated;
            };
        __weak typeof(self) weakSelf = self;
        UIButton *more = [UIButton buttonWithConfiguration:config
            primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
                weakSelf.aboutExpanded = !weakSelf.aboutExpanded;
                [weakSelf.tableView reloadData];
            }]];
        more.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        [more.heightAnchor constraintEqualToConstant:44].active = YES;
        [more.widthAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        [actionViews addObject:more];
    }
    UIView *actionSpacer = [UIView new];
    [actionSpacer setContentHuggingPriority:UILayoutPriorityDefaultLow
                                    forAxis:UILayoutConstraintAxisHorizontal];
    [actionViews addObject:actionSpacer];
    if ([ABTranslation isAvailable] && text.length > 0) {
        UIButtonConfiguration *translateConfig =
            [UIButtonConfiguration plainButtonConfiguration];
        translateConfig.title = @"翻译";
        translateConfig.image = [UIImage systemImageNamed:@"translate"];
        translateConfig.imagePadding = 4;
        translateConfig.contentInsets = NSDirectionalEdgeInsetsZero;
        translateConfig.baseForegroundColor = ABTheme.accentColor;
        translateConfig.titleTextAttributesTransformer =
            ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
                NSMutableDictionary *updated = [attrs mutableCopy];
                updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                    scaledFontForFont:[UIFont systemFontOfSize:15
                                                        weight:UIFontWeightSemibold]
                     maximumPointSize:17];
                return updated;
            };
        __weak typeof(self) weakSelf = self;
        UIButton *translate = [UIButton buttonWithConfiguration:translateConfig
            primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
                [ABTranslation presentTranslationForText:text
                    title:@"关于" fromViewController:weakSelf];
            }]];
        translate.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
        [translate.heightAnchor constraintEqualToConstant:44].active = YES;
        [translate.widthAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        [actionViews addObject:translate];
    }
    if (actionViews.count > 1) {
        UIStackView *actionRow = [[UIStackView alloc]
            initWithArrangedSubviews:actionViews];
        actionRow.axis = UILayoutConstraintAxisHorizontal;
        actionRow.alignment = UIStackViewAlignmentCenter;
        actionRow.spacing = 8;
        [stack addArrangedSubview:actionRow];
    }
    [cell.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:6],
        [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-6],
        [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
    ]];
    return cell;
}

- (UITableViewCell *)sourceLinkCell {
    UITableViewCell *cell = [UITableViewCell new];
    cell.backgroundColor = UIColor.systemBackgroundColor;
    cell.contentView.backgroundColor = UIColor.systemBackgroundColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    UIListContentConfiguration *content = [UIListContentConfiguration cellConfiguration];
    // 按 URL 判断文案：GitHub 仓库才写 GitHub，其余是来源链接
    content.text = [ABAppPresentation
        sourceLinkTitleForURLString:[self validSourceURLString]];
    content.textProperties.color = ABTheme.accentColor;
    content.textProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    content.textProperties.numberOfLines = 0;
    content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(11, 16, 11, 16);
    cell.contentConfiguration = content;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (UITableViewCell *)screenshotsCell {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.backgroundColor = UIColor.systemBackgroundColor;
    cell.contentView.backgroundColor = UIColor.systemBackgroundColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    UIScrollView *scrollView = [UIScrollView new];
    scrollView.showsHorizontalScrollIndicator = NO;
    scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:scrollView];

    UIStackView *stack = [UIStackView new];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scrollView addSubview:stack];

    NSArray<ABScreenshot *> *shots = [self validScreenshots];
    NSMutableArray<NSString *> *urls = [NSMutableArray array];
    for (ABScreenshot *shot in shots) [urls addObject:shot.imageURL];
    __weak typeof(self) weakSelf = self;
    for (NSInteger i = 0; i < (NSInteger)shots.count; i++) {
        ABSScreenshotView *shot = [ABSScreenshotView new];
        shot.accessibilityLabel = [NSString stringWithFormat:
            @"预览图 %ld，共 %lu 张，点按放大", (long)i + 1,
            (unsigned long)urls.count];
        shot.onTap = ^{
            ABSScreenshotViewerViewController *viewer =
                [[ABSScreenshotViewerViewController alloc]
                    initWithURLStrings:urls startIndex:i];
            [weakSelf presentViewController:viewer animated:YES completion:nil];
        };
        [shot configureWithScreenshot:shots[i]];
        [stack addArrangedSubview:shot];
    }
    [NSLayoutConstraint activateConstraints:@[
        [scrollView.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
        [scrollView.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
        [scrollView.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor],
        [scrollView.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.trailingAnchor constant:-16],
        // 关键：横滑区高度必须由 frameLayoutGuide 钉死（截图高 320）。
        // 只钉 contentLayoutGuide 时 scrollView 自身高度无来源，cell
        // 自适应行高算不出高度，整行被压塌、预览区看不见。
        [stack.heightAnchor constraintEqualToAnchor:scrollView.frameLayoutGuide.heightAnchor],
        [scrollView.heightAnchor constraintEqualToConstant:320],
    ]];
    return cell;
}

- (UITableViewCell *)versionCellAtRow:(NSInteger)row {
    ABAppVersion *version = self.app.versions[row];
    UITableViewCell *cell = [UITableViewCell new];
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.text = [NSString stringWithFormat:@"版本 %@", version.displayVersion];
    if (version.isBeta)
        content.text = [content.text stringByAppendingString:@"  ·  Beta"];
    if (row == 0) {
        // 最新版的日期/大小已在信息条，不在版本历史重复；点进去看更新说明
        content.text = [content.text stringByAppendingString:@"  ·  最新"];
        NSMutableArray *latestDetail = [NSMutableArray array];
        if (version.osAvailabilityText.length > 0)
            [latestDetail addObject:version.osAvailabilityText];
        content.secondaryText = latestDetail.count > 0
            ? [latestDetail componentsJoinedByString:@"  ·  "] : nil;
    } else {
        // 只显示版本号（Allen 要求去掉「旧版」字眼），最新行保留「最新」
        NSMutableArray *detail = [NSMutableArray array];
        if (version.osAvailabilityText.length > 0)
            [detail addObject:version.osAvailabilityText];
        if (version.date) {
            [detail addObject:[ABAppPresentation relativeDateTextForDate:version.date]];
        }
        if (version.size > 0) [detail addObject:[ABTheme formatBytes:version.size]];
        // 日期/大小都缺失时不留空副行
        content.secondaryText = detail.count > 0
            ? [detail componentsJoinedByString:@"  ·  "] : nil;
    }
    content.textProperties.font = [UIFontMetrics.defaultMetrics scaledFontForFont:
        [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]
         maximumPointSize:17];
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    content.secondaryTextProperties.color = ABTheme.secondaryTextColor;
    content.secondaryTextProperties.numberOfLines = 0;
    content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(7, 16, 7, 16);
    cell.backgroundColor = UIColor.systemBackgroundColor;
    cell.contentView.backgroundColor = UIColor.systemBackgroundColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    cell.contentConfiguration = content;
    if (row == 0 || version.downloadURL.length == 0) {
        // 最新版获取在顶部主按钮，行内不重复；点行看更新说明
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    // 每行可直接获取该版本（走现有获取菜单/下载环），点行仍进更新说明。
    // 按钮与 chevron 并排作 accessory，文案区自动避让不截断版本号。
    UIButtonConfiguration *getConfig =
        [UIButtonConfiguration filledButtonConfiguration];
    getConfig.title = @"获取";
    getConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    getConfig.contentInsets = NSDirectionalEdgeInsetsMake(3, 12, 3, 12);
    UIBackgroundConfiguration *getBackground = getConfig.background;
    getBackground.backgroundInsets = NSDirectionalEdgeInsetsMake(8, 0, 8, 0);
    getConfig.background = getBackground;
    getConfig.baseBackgroundColor = UIColor.secondarySystemFillColor;
    getConfig.baseForegroundColor = ABTheme.accentOnFillColor;
    getConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
            NSMutableDictionary *updated = [attrs mutableCopy];
            updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                scaledFontForFont:[UIFont systemFontOfSize:13
                                                    weight:UIFontWeightBold]
                 maximumPointSize:15];
            return updated;
        };
    __weak typeof(self) weakSelf = self;
    __block ABGetButton *getButtonRef = nil;
    ABGetButton *getButton = [ABGetButton buttonWithConfiguration:getConfig
        primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            if (getButtonRef.isDownloading) {
                [ABIPAShare cancelDownloadForKey:getButtonRef.downloadKey];
            } else {
                [ABAppGetActions presentForApp:weakSelf.app
                                       version:version
                                  olderVersion:row > 0
                            fromViewController:weakSelf];
            }
        }]];
    getButtonRef = getButton;
    getButton.appName = row > 0
        ? [NSString stringWithFormat:@"%@ v%@",
              self.app.name, version.displayVersion]
        : self.app.name;
    getButton.updateAvailable = NO; // 旧版/最新版行内都叫「获取」
    getButton.downloadKey = version.downloadURL;
    getButton.titleLabel.numberOfLines = 1;
    getButton.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [getButton setContentHuggingPriority:UILayoutPriorityRequired
                                 forAxis:UILayoutConstraintAxisHorizontal];
    [getButton setContentCompressionResistancePriority:
        UILayoutPriorityRequired
        forAxis:UILayoutConstraintAxisHorizontal];
    UIImageView *chevron = [[UIImageView alloc] initWithImage:
        [ABTheme symbol:@"chevron.right" pointSize:11
                 weight:UIImageSymbolWeightSemibold]];
    chevron.tintColor = ABTheme.secondaryTextColor;
    chevron.contentMode = UIViewContentModeCenter;
    UIStackView *accessory = [[UIStackView alloc]
        initWithArrangedSubviews:@[getButton, chevron]];
    accessory.axis = UILayoutConstraintAxisHorizontal;
    accessory.alignment = UIStackViewAlignmentCenter;
    accessory.spacing = 6;
    [getButton.heightAnchor constraintEqualToConstant:44].active = YES; // 热区44视觉约28
    [getButton.widthAnchor
        constraintGreaterThanOrEqualToConstant:56].active = YES;
    [getButton.widthAnchor
        constraintLessThanOrEqualToConstant:76].active = YES; // 已下载三字封顶字号也装得下
    [chevron.widthAnchor constraintEqualToConstant:12].active = YES;
    // 按内容压缩尺寸定宽，不给固定宽帧——否则 stack 会把按钮拉满整帧
    CGSize fit = [accessory systemLayoutSizeFittingSize:
        UILayoutFittingCompressedSize];
    accessory.frame = CGRectMake(0, 0, ceil(fit.width), 44);
    cell.accessoryView = accessory;
    return cell;
}

- (UITableViewCell *)infoCellAtRow:(NSInteger)row {
    NSDictionary *info = [self infoRows][row];
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UIListContentConfiguration *content = [UIListContentConfiguration valueCellConfiguration];
    content.text = info[@"title"];
    content.secondaryText = info[@"value"];
    content.textProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    content.textProperties.numberOfLines = 0;
    content.secondaryTextProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    content.secondaryTextProperties.color = [info[@"warning"] boolValue]
        ? ABTheme.statusWarningColor : ABTheme.secondaryTextColor;
    content.secondaryTextProperties.numberOfLines = 0; // 长值（如 Bundle ID）换行
    content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(11, 16, 11, 16);
    cell.backgroundColor = UIColor.systemBackgroundColor;
    cell.contentView.backgroundColor = UIColor.systemBackgroundColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    cell.contentConfiguration = content;
    return cell;
}

#pragma mark - Selection

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    ABDetailSection section = [self sectionAtIndex:indexPath.section];
    // 标题行（普通行）不可点；内容行号减一
    if ([self sectionTitle:section].length > 0 && indexPath.row == 0) return;
    NSInteger row = indexPath.row -
        ([self sectionTitle:section].length > 0 ? 1 : 0);
    if (section == ABDetailSectionAbout) {
        BOOL hasAbout = [self visibleAboutText].length > 0;
        // 来源链接行是「关于」最后一行（有简介时 row==1，无简介时 row==0）
        if ([self validSourceURLString].length > 0 &&
            row == (hasAbout ? 1 : 0)) {
            [self openURLString:[self validSourceURLString]];
        }
        return;
    }
    if (section == ABDetailSectionInfo && row >= 0 &&
        row < (NSInteger)[self infoRows].count &&
        [[self infoRows][row][@"assetSelect"] boolValue]) {
        [self presentAssetSelection];
        return;
    }
    if (section == ABDetailSectionMonitor && row >= 0 &&
        row < (NSInteger)[self monitorRows].count) {
        NSString *key = [self monitorRows][row][@"key"];
        if ([key isEqualToString:@"installed"] &&
            !self.app.isAltBridgeApp) {
            [self editInstalledVersion];
        } else if ([key isEqualToString:@"pause"]) {
            [ABUpdateMonitor setPaused:![ABUpdateMonitor isPausedApp:self.app]
                                forApp:self.app];
            [self.tableView reloadData];
        } else if ([key isEqualToString:@"remove"]) {
            [ABUpdateMonitor removeApp:self.app];
            [self.tableView reloadData];
        }
        return;
    }
    if (section == ABDetailSectionInfo && row >= 0 &&
        row < (NSInteger)[self infoRows].count &&
        [[self infoRows][row][@"link"] boolValue]) {
        [self openURLString:[self validSourceURLString]];
        return;
    }
    if (section == ABDetailSectionVersions &&
        row >= 0 && row < (NSInteger)self.app.versions.count) {
        ABVersionDetailViewController *detail = [[ABVersionDetailViewController alloc]
            initWithApp:self.app
                version:self.app.versions[row]
               isLatest:row == 0];
        [self.navigationController pushViewController:detail animated:YES];
    }
}

@end

#pragma mark - 版本详情

@interface ABVersionDetailViewController ()
@property (nonatomic, strong) ABSourceApp *app;
@property (nonatomic, strong) ABAppVersion *version;
@property (nonatomic, assign) BOOL isLatest;
@end

@implementation ABVersionDetailViewController

- (instancetype)initWithApp:(ABSourceApp *)app
                    version:(ABAppVersion *)version
                   isLatest:(BOOL)isLatest {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _app = app;
        _version = version;
        _isLatest = isLatest;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // 导航显示应用名；版本号只在下方信息行出现一次
    self.title = self.app.name;
    self.navigationItem.largeTitleDisplayMode =
        UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
}

/// 分区：0 信息 / 1 更新说明（有才显示）/ 2 操作（有才显示）
- (NSArray<NSNumber *> *)sectionKinds {
    NSMutableArray *kinds = [NSMutableArray array];
    if ([self infoRows].count > 0) [kinds addObject:@0];
    if (self.version.localizedDescription.length > 0) [kinds addObject:@1];
    if ([self actionTitles].count > 0) [kinds addObject:@2];
    return kinds;
}

/// 与详情信息区同一口径：有值才显示、没值隐藏整行；
/// minOS 规范化后才拼「iOS x 或更高版本」
- (NSArray<NSDictionary *> *)infoRows {
    NSMutableArray *rows = [NSMutableArray array];
    if (![self.version.displayVersion isEqualToString:@"—"]) {
        [rows addObject:@{@"title": @"版本", @"value": (self.isLatest
            ? [NSString stringWithFormat:@"%@ · 最新", self.version.displayVersion]
            : self.version.displayVersion)}];
    }
    if (self.version.date) {
        [rows addObject:@{@"title": @"发布日期",
                          @"value": [ABTheme formatDate:self.version.date]}];
    }
    if (self.version.size > 0) {
        [rows addObject:@{@"title": @"大小",
                          @"value": [ABTheme formatBytes:self.version.size]}];
    }
    if (self.version.osRequirementText.length > 0) {
        [rows addObject:@{@"title": @"需要 iOS",
                          @"value": self.version.osRequirementText}];
    }
    if (self.version.osAvailabilityText.length > 0) {
        [rows addObject:@{@"title": @"系统兼容",
                          @"value": self.version.osAvailabilityText,
                          @"warning": @YES}];
    }
    if (self.version.isBeta) {
        [rows addObject:@{@"title": @"版本类型", @"value": @"Beta 测试版"}];
    }
    // marketingVersion 与 version 不同时把原始版本号也列明，不丢信息
    NSString *marketing = [self.version.marketingVersion
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (marketing.length > 0 && self.version.version.length > 0 &&
        ![marketing isEqualToString:self.version.version]) {
        [rows insertObject:@{@"title": @"内部版本",
                             @"value": self.version.version}
                   atIndex:MIN((NSInteger)1, (NSInteger)rows.count)];
    }
    return rows;
}

- (NSArray<NSString *> *)actionTitles {
    NSMutableArray *titles = [NSMutableArray array];
    if (self.version.downloadURL.length > 0) {
        // 与获取菜单同一组动作
        [titles addObjectsFromArray:@[@"导入 LCSign（传链接下载）", @"分享 IPA",
                                      @"下载到本地",
                                      @"复制下载链接", @"在浏览器中打开"]];
    }
    if (self.version.sha256.length > 0) [titles addObject:@"复制 SHA256"];
    if ([ABTranslation isAvailable] &&
        self.version.localizedDescription.length > 0)
        [titles addObject:@"翻译更新说明"];
    return titles;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return [self sectionKinds].count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch ([self sectionKinds][section].integerValue) {
        case 0: return [self infoRows].count;
        case 1: return 1;
        default: return [self actionTitles].count;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch ([self sectionKinds][section].integerValue) {
        case 1: return @"更新说明";
        case 2: return @"操作";
        default: return nil;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [UITableViewCell new];
    cell.backgroundColor = UIColor.systemBackgroundColor;
    cell.contentView.backgroundColor = UIColor.systemBackgroundColor;
    switch ([self sectionKinds][indexPath.section].integerValue) {
        case 0: {
            NSDictionary *info = [self infoRows][indexPath.row];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UIListContentConfiguration *content =
                [UIListContentConfiguration valueCellConfiguration];
            content.text = info[@"title"];
            content.secondaryText = info[@"value"];
            content.textProperties.font =
                [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
            content.textProperties.numberOfLines = 0;
            content.secondaryTextProperties.font =
                [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
            content.secondaryTextProperties.color = [info[@"warning"] boolValue]
                ? ABTheme.statusWarningColor : ABTheme.secondaryTextColor;
            content.secondaryTextProperties.numberOfLines = 0;
            content.directionalLayoutMargins =
                NSDirectionalEdgeInsetsMake(11, 16, 11, 16);
            cell.contentConfiguration = content;
            break;
        }
        case 1: {
            // 更新说明全文：Markdown 渲染（GitHub 风格），可选中复制
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            ABMarkdownTextView *textView = [[ABMarkdownTextView alloc]
                initWithMarkdown:self.version.localizedDescription
                        baseFont:[UIFont preferredFontForTextStyle:
                            UIFontTextStyleBody]];
            [cell.contentView addSubview:textView];
            [NSLayoutConstraint activateConstraints:@[
                [textView.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
                [textView.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
                [textView.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
                [textView.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            ]];
            break;
        }
        default: {
            UIListContentConfiguration *content =
                [UIListContentConfiguration cellConfiguration];
            content.text = [self actionTitles][indexPath.row];
            content.textProperties.color = ABTheme.accentColor;
            content.textProperties.font =
                [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
            content.textProperties.numberOfLines = 0;
            content.directionalLayoutMargins =
                NSDirectionalEdgeInsetsMake(11, 16, 11, 16);
            cell.contentConfiguration = content;
            break;
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self sectionKinds][indexPath.section].integerValue != 2) return;
    NSString *title = [self actionTitles][indexPath.row];
    ABAppVersion *version = self.version;
    if ([title isEqualToString:@"翻译更新说明"]) {
        [ABTranslation presentTranslationForText:version.localizedDescription
            title:@"更新说明" fromViewController:self];
        return;
    }
    if ([title isEqualToString:@"导入 LCSign（传链接下载）"] ||
        [title isEqualToString:@"分享 IPA"] ||
        [title isEqualToString:@"下载到本地"] ||
        [title isEqualToString:@"复制下载链接"] ||
        [title isEqualToString:@"在浏览器中打开"]) {
        [ABUpdateMonitor recordGetForApp:self.app version:version];
    }
    if ([title isEqualToString:@"导入 LCSign（传链接下载）"]) {
        // 立即传 URL 跳转，LCSign 自行下载，不先本地下载
        [ABAppGetActions importToLCSignApp:self.app version:version
                        fromViewController:self];
    } else if ([title isEqualToString:@"分享 IPA"]) {
        [ABIPAShare shareFrom:self url:version.downloadURL
                         name:version.downloadURL.lastPathComponent];
    } else if ([title isEqualToString:@"下载到本地"]) {
        [ABIPAShare downloadFrom:self url:version.downloadURL
                     fallbackURL:nil
                            name:version.downloadURL.lastPathComponent
                          sha256:version.sha256 appName:self.app.name
                         version:version.displayVersion
               shareAfterDownload:NO];
    } else if ([title isEqualToString:@"复制下载链接"]) {
        [self ab_copyText:version.downloadURL toast:@"下载链接已复制"];
    } else if ([title isEqualToString:@"在浏览器中打开"]) {
        NSURL *url = [NSURL URLWithString:version.downloadURL];
        NSString *scheme = url.scheme.lowercaseString;
        if (url && ([scheme isEqualToString:@"http"] ||
                    [scheme isEqualToString:@"https"])) {
            SFSafariViewController *safari =
                [[SFSafariViewController alloc] initWithURL:url];
            safari.preferredControlTintColor = ABTheme.accentColor;
            [self presentViewController:safari animated:YES completion:nil];
        } else if (url) {
            [UIApplication.sharedApplication openURL:url options:@{}
                                   completionHandler:nil];
        }
    } else if ([title isEqualToString:@"复制 SHA256"]) {
        [self ab_copyText:version.sha256 toast:@"SHA256 已复制"];
    }
}

@end
