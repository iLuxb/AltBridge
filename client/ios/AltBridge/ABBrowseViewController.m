#import "ABBrowseViewController.h"
#import "ABAppDetailViewController.h"
#import "ABTheme.h"
#import "ABComponents.h"
#import "ABStore.h"
#import "ABLocalSource.h"
#import "ABLocalPublish.h"
#import "ABImageLoader.h"
#import "ABUpdateMonitor.h"
#import "ABDiscovery.h"
#import <SafariServices/SafariServices.h>
#import <CoreImage/CoreImage.h>

typedef NS_ENUM(NSInteger, ABSortMode) {
    ABSortModeDefault = 0,
    ABSortModeRecent,
    ABSortModeName,
    ABSortModeSize,
};

typedef NS_ENUM(NSInteger, ABStoreScope) {
    ABStoreScopeAll = 0,
    ABStoreScopeUpdates,   // 可更新筛选（监控可更新，不含本体；再点取消）
    ABStoreScopeFavorites, // 收藏筛选（再点取消）
    ABStoreScopeMySource,
    ABStoreScopeFeed, // 某个订阅的源，见 selectedFeedURL
};

@interface ABBrowseViewController () <UISearchResultsUpdating, UISearchBarDelegate>
@property (nonatomic, strong) NSArray<ABSourceApp *> *mySourceApps;
@property (nonatomic, strong) NSArray<ABSourceApp *> *subscribedApps;
@property (nonatomic, strong) NSArray<ABFeedGroup *> *feedGroups;
@property (nonatomic, assign) ABStoreScope scope;
@property (nonatomic, copy, nullable) NSString *selectedFeedURL;
@property (nonatomic, strong) NSArray<UIButton *> *scopeButtons;
/// 胶囊条目：{scope, title, feedURL?}，按钮 tag 即下标。
/// 可更新/收藏只在数量 >0 时出现，条目随数据重建。
@property (nonatomic, strong) NSArray<NSDictionary *> *scopeEntries;
/// 上次胶囊计数（可更新/收藏），回本页比对变化才重建筛选
@property (nonatomic, assign) NSInteger lastUpdateFilterCount;
@property (nonatomic, assign) NSInteger lastFavoriteCount;
@property (nonatomic, strong) NSArray<ABSourceApp *> *recentApps;
@property (nonatomic, strong) NSArray<ABSourceApp *> *visibleApps;
@property (nonatomic, assign) ABSortMode sortMode;
@property (nonatomic, strong, nullable) NSError *loadError;
@property (nonatomic, assign) BOOL loading;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, strong, nullable) NSTimer *searchDebounceTimer;
/// 应用对象 -> 具体来源名（我的源 / 订阅的源名），applyFilterAndSort 时重建
@property (nonatomic, strong) NSDictionary<NSValue *, NSString *> *sourceNameByApp;
/// 去重键 -> 该应用出现过的所有源名（跨源搜索按源名匹配用，含去重落选的源）
@property (nonatomic, strong) NSDictionary<NSString *, NSSet<NSString *> *> *sourceNamesByDedupKey;
@property (nonatomic, copy) NSArray<NSString *> *lastLocalRepos;
@property (nonatomic, copy) NSArray<NSString *> *lastLocalFeeds;
@property (nonatomic, copy) NSArray<NSString *> *lastDisabledFeeds;
/// 精选引用键快照（feedURL|identity），变化时回首页自动刷新
@property (nonatomic, copy) NSArray<NSString *> *lastCuratedKeys;
/// 胶囊小头像缓存：链接 -> 已裁圆的 20pt 图；加载中集合防重复请求
@property (nonatomic, strong) NSMutableDictionary<NSString *, UIImage *> *scopeIconCache;
@property (nonatomic, strong) NSMutableSet<NSString *> *scopeIconLoading;
/// 当前展示数据的时间（缓存时间/本次拉取完成时间），「更新于…」小字用
@property (nonatomic, strong, nullable) NSDate *lastDataDate;
/// 上次全部成功刷新的时间，回前台/回本页是否自动后台刷的门槛
@property (nonatomic, strong, nullable) NSDate *lastFullSuccessDate;
@property (nonatomic, assign) BOOL hasLoadedOnce;
/// 拉取代次：新拉取（如下拉强制刷新） supersede 旧拉取，
/// 旧回调（缓存先行或 final）直接丢弃，不覆盖新结果
@property (nonatomic, assign) NSUInteger loadToken;
@property (nonatomic, strong) UILabel *updatedLabel;
/// 「更新于」行右侧进度条：刷新时与「正在更新 x/y」文案一起出现
@property (nonatomic, strong) UIProgressView *updateProgressView;
@property (nonatomic, assign) BOOL showingUpdateProgress;
/// 手动刷新（下拉/右上角按钮）才显示进度条与按钮转圈；后台静默刷新不显示
@property (nonatomic, assign) BOOL manualRefreshing;
/// 最近一次发起拉取（自动或手动）的时间：回首页/回前台自动刷新按尝试
/// 时间节流，部分失败也不在 15 分钟内反复重拉
@property (nonatomic, strong, nullable) NSDate *lastRefreshAttemptDate;
@property (nonatomic, strong, nullable) NSTimer *updatedTimer;
/// GitHub 外部搜索结果（搜索页「GitHub 上发现」分区）
@property (nonatomic, strong) NSArray<NSDictionary *> *discoveryItems;
@property (nonatomic, copy, nullable) NSString *discoveryMessage;
@property (nonatomic, assign) BOOL discoveryLoading;
@property (nonatomic, copy, nullable) NSString *discoveryQuery;
@property (nonatomic, strong, nullable) NSTimer *discoveryTimer;
@property (nonatomic, assign) NSUInteger discoveryToken;
/// 可更新数量（首页左上角监控入口角标用）
@property (nonatomic, assign) NSInteger monitorUpdateCount;
/// 点取消后不闪现搜索历史（下次点进搜索框恢复）
@property (nonatomic, assign) BOOL searchCancelled;
@end

/// 排序选择持久化键（值 = ABSortMode）
static NSString *const ABStoreSortModeKey = @"ab.storeSortMode";

/// Dynamic Type 缩放字体：以文本样式为基准缩放指定字重，
/// 配合 adjustsFontForContentSizeCategory 在字号变化时自动更新。
static UIFont *ABScaledFont(UIFontTextStyle style, CGFloat baseSize, UIFontWeight weight) {
    // 胶囊/标题字号封顶（基准×1.25）：AX 大字号下不再把胶囊撑成四分之一屏宽、
    // 也不把并排按钮文字挤成竖排；正文仍走 preferredFont 全量缩放。
    return [[UIFontMetrics metricsForTextStyle:style]
        scaledFontForFont:[UIFont systemFontOfSize:baseSize weight:weight]
         maximumPointSize:baseSize * 1.25];
}


#pragma mark - 最近更新卡片

@interface ABRecentCardCell : UICollectionViewCell
@property (nonatomic, copy, nullable) void (^onGet)(void);
- (void)configureWithApp:(ABSourceApp *)app originText:(nullable NSString *)originText;
@end

@implementation ABRecentCardCell {
    UIImageView *_bgImageView;
    UIVisualEffectView *_bgBlurView;
    UIView *_bgVeilView;
    NSString *_bgIconURLString;
    UIImage *_bgIconImage;
    ABIconView *_iconView;
    UILabel *_nameLabel;
    UILabel *_subtitleLabel;
    UILabel *_versionLabel;
    UILabel *_metaLabel;
    ABIconView *_sourceIconView;
    UILabel *_sourceLabel;
    ABGetButton *_getButton;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    // 单层卡片：只有这一层 secondary 背景 + 细边框，不叠阴影、不叠外层底色
    self.backgroundColor = UIColor.clearColor;
    self.contentView.backgroundColor = UIColor.secondarySystemBackgroundColor;
    self.contentView.layer.cornerRadius = 18;
    self.contentView.layer.cornerCurve = kCACornerCurveContinuous;
    self.contentView.layer.borderWidth = 0.5;
    self.contentView.clipsToBounds = YES;
    [self updateBorderColor];

    // 扩展模糊背景：应用图标放大铺满 + 超薄材质模糊 + 轻遮罩。
    // 不能用 ThickMaterial：近乎不透明，深色下图标色被完全压没
    // （真机反馈几乎看不见）；超薄材质保留色彩渗透，遮罩只轻压
    // 保文字可读。图标未加载时中性底（secondary 背景）。
    _bgImageView = [UIImageView new];
    _bgImageView.contentMode = UIViewContentModeScaleAspectFill;
    _bgImageView.clipsToBounds = YES;
    _bgImageView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_bgImageView];
    _bgBlurView = [[UIVisualEffectView alloc] initWithEffect:
        [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial]];
    _bgBlurView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_bgBlurView];
    _bgVeilView = [UIView new];
    _bgVeilView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_bgVeilView];
    [self updateVeilColor];
    for (UIView *bg in @[_bgImageView, _bgBlurView, _bgVeilView]) {
        [NSLayoutConstraint activateConstraints:@[
            [bg.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [bg.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [bg.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [bg.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
        ]];
    }

    _iconView = [ABIconView new];
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    _nameLabel = [UILabel new];
    _nameLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    _nameLabel.adjustsFontForContentSizeCategory = YES;
    _nameLabel.numberOfLines = 2;
    _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _subtitleLabel = [UILabel new];
    _subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _subtitleLabel.textColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) { return [UIColor.labelColor colorWithAlphaComponent:(t.accessibilityContrast == UIAccessibilityContrastHigh ? 1.0 : 0.85)]; }];
    _subtitleLabel.adjustsFontForContentSizeCategory = YES;
    _subtitleLabel.numberOfLines = 2;
    _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _versionLabel = [UILabel new];
    _versionLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _versionLabel.textColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) { return [UIColor.labelColor colorWithAlphaComponent:(t.accessibilityContrast == UIAccessibilityContrastHigh ? 1.0 : 0.85)]; }]; // caption 对比度：不用 tertiary
    _versionLabel.adjustsFontForContentSizeCategory = YES;
    _versionLabel.numberOfLines = 1; // meta 单行，不换行挤压获取胶囊
    _versionLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    // 版本/时间/大小完整优先，放不下先截来源名（见 sourceLabel）
    [_versionLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                  forAxis:UILayoutConstraintAxisHorizontal];
    _metaLabel = [UILabel new];
    _metaLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _metaLabel.textColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) { return [UIColor.labelColor colorWithAlphaComponent:(t.accessibilityContrast == UIAccessibilityContrastHigh ? 1.0 : 0.85)]; }];
    _metaLabel.adjustsFontForContentSizeCategory = YES;
    _metaLabel.numberOfLines = 1;
    _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    // 信息完整不截断：时间/源名都保底，靠卡片加宽+大小移版本行腾空间
    [_metaLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                               forAxis:UILayoutConstraintAxisHorizontal];
    [_metaLabel setContentHuggingPriority:UILayoutPriorityRequired
                                  forAxis:UILayoutConstraintAxisHorizontal];
    _sourceIconView = [ABIconView new];
    _sourceIconView.circular = YES;
    [_sourceIconView.widthAnchor constraintEqualToConstant:14].active = YES;
    [_sourceIconView.heightAnchor constraintEqualToConstant:14].active = YES;
    [_sourceIconView setContentHuggingPriority:UILayoutPriorityRequired
                                       forAxis:UILayoutConstraintAxisHorizontal];
    [_sourceIconView setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                     forAxis:UILayoutConstraintAxisHorizontal];
    _sourceLabel = [UILabel new];
    _sourceLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _sourceLabel.textColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) { return [UIColor.labelColor colorWithAlphaComponent:(t.accessibilityContrast == UIAccessibilityContrastHigh ? 1.0 : 0.85)]; }];
    _sourceLabel.adjustsFontForContentSizeCategory = YES;
    _sourceLabel.numberOfLines = 1;
    _sourceLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_sourceLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                  forAxis:UILayoutConstraintAxisHorizontal];
    [_sourceLabel setContentHuggingPriority:UILayoutPriorityRequired
                                    forAxis:UILayoutConstraintAxisHorizontal];
    // 关键：所有子视图都必须关 autoresizing 转约束。2.0.4 前版本标签没关，
    // 其零 frame 生成的约束与新增的 textStack.bottom≤version.top 冲突，
    // 求解器把名称/副标题/版本/获取挤出卡片，只剩图标（真机已现）。
    _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _sourceIconView.translatesAutoresizingMaskIntoConstraints = NO;
    _sourceLabel.translatesAutoresizingMaskIntoConstraints = NO;

    UIButtonConfiguration *getConfig = [UIButtonConfiguration filledButtonConfiguration];
    getConfig.title = @"获取";
    getConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    getConfig.contentInsets = NSDirectionalEdgeInsetsMake(4, 10, 4, 10);
    // 热区 44、视觉胶囊约 28（大卡片按钮缩小一档）：背景上下内缩
    UIBackgroundConfiguration *getBackground = getConfig.background;
    getBackground.backgroundInsets = NSDirectionalEdgeInsetsMake(8, 0, 8, 0);
    getConfig.background = getBackground;
    // 卡片背景是彩色模糊，灰底蓝字对比度不够：实底蓝+白字
    getConfig.baseBackgroundColor = ABTheme.accentFilledBackgroundColor;
    getConfig.baseForegroundColor = UIColor.whiteColor;
    getConfig.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
            NSMutableDictionary *updated = [attrs mutableCopy];
            updated[NSFontAttributeName] =
                ABScaledFont(UIFontTextStyleSubheadline, 13, UIFontWeightBold);
            return updated;
        };
    __weak typeof(self) weakSelf = self;
    _getButton = [ABGetButton buttonWithConfiguration:getConfig
        primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            ABRecentCardCell *strongSelf = weakSelf;
            if (strongSelf->_getButton.isDownloading) {
                [ABIPAShare cancelDownloadForKey:strongSelf->_getButton.downloadKey];
            } else if (strongSelf.onGet) strongSelf.onGet();
        }]];
    _getButton.translatesAutoresizingMaskIntoConstraints = NO;
    _getButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    _getButton.titleLabel.numberOfLines = 1;
    [_getButton setContentHuggingPriority:UILayoutPriorityRequired
                                  forAxis:UILayoutConstraintAxisVertical];
    [_getButton setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                forAxis:UILayoutConstraintAxisVertical];

    // 确定性 stack 布局（不再用跨视图不等式约束拼卡片）：
    // 外层纵向 stack 四边钉死卡片内边距，上行图标+名称/副标题，
    // 下行版本信息+获取胶囊；弹性空间由 spacer 吸收，
    // 任何字号下四样内容都不会被挤出。
    UIStackView *textStack = [[UIStackView alloc]
        initWithArrangedSubviews:@[_nameLabel, _subtitleLabel]];
    textStack.axis = UILayoutConstraintAxisVertical;
    textStack.spacing = 2;
    textStack.alignment = UIStackViewAlignmentFill;
    [_nameLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                               forAxis:UILayoutConstraintAxisVertical];
    [_subtitleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh
                                                   forAxis:UILayoutConstraintAxisVertical];

    UIStackView *topRow = [[UIStackView alloc]
        initWithArrangedSubviews:@[_iconView, textStack]];
    topRow.axis = UILayoutConstraintAxisHorizontal;
    topRow.spacing = 12;
    topRow.alignment = UIStackViewAlignmentTop;

    UIView *spacer = [UIView new];
    spacer.translatesAutoresizingMaskIntoConstraints = NO;
    [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow
                              forAxis:UILayoutConstraintAxisVertical];
    [spacer setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                            forAxis:UILayoutConstraintAxisVertical];

    // 底部信息分两行占满左侧宽度：第一行版本，第二行时间·大小·来源，
    // 获取按钮在右不挤压信息（大字号下卡片高度自适应，见 updateCardSize）
    // 信息成组左对齐：源图标紧跟时间文字末尾（间距 6），尾部 spacer
    // 吸收多余宽度，避免图标孤悬卡片底部中间
    UIView *metaSpacer = [UIView new];
    metaSpacer.translatesAutoresizingMaskIntoConstraints = NO;
    [metaSpacer setContentHuggingPriority:UILayoutPriorityDefaultLow
                                  forAxis:UILayoutConstraintAxisHorizontal];
    [metaSpacer setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *metaRow = [[UIStackView alloc]
        initWithArrangedSubviews:@[_metaLabel, _sourceIconView, metaSpacer]];
    metaRow.axis = UILayoutConstraintAxisHorizontal;
    metaRow.spacing = 6;
    metaRow.alignment = UIStackViewAlignmentCenter;
    UIStackView *infoStack = [[UIStackView alloc]
        initWithArrangedSubviews:@[_versionLabel, metaRow]];
    infoStack.axis = UILayoutConstraintAxisVertical;
    infoStack.spacing = 1;
    infoStack.alignment = UIStackViewAlignmentFill;
    // 弹性 spacer 吸收多余宽度，防止获取胶囊被 stack 拉到上限宽
    UIView *bottomSpacer = [UIView new];
    bottomSpacer.translatesAutoresizingMaskIntoConstraints = NO;
    [bottomSpacer setContentHuggingPriority:UILayoutPriorityDefaultLow
                                   forAxis:UILayoutConstraintAxisHorizontal];
    [bottomSpacer setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                 forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *bottomRow = [[UIStackView alloc]
        initWithArrangedSubviews:@[infoStack, bottomSpacer, _getButton]];
    bottomRow.axis = UILayoutConstraintAxisHorizontal;
    bottomRow.spacing = 6;
    bottomRow.alignment = UIStackViewAlignmentCenter;
    [_versionLabel setContentHuggingPriority:UILayoutPriorityRequired
                                     forAxis:UILayoutConstraintAxisHorizontal];
    [_getButton setContentHuggingPriority:UILayoutPriorityRequired
                                  forAxis:UILayoutConstraintAxisHorizontal];
    [_getButton setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *outer = [[UIStackView alloc]
        initWithArrangedSubviews:@[topRow, spacer, bottomRow]];
    outer.axis = UILayoutConstraintAxisVertical;
    outer.spacing = 6;
    outer.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:outer];
    [NSLayoutConstraint activateConstraints:@[
        [outer.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
        [outer.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
        [outer.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:16],
        [outer.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
        [_iconView.widthAnchor constraintEqualToConstant:56],
        [_iconView.heightAnchor constraintEqualToConstant:56],
        [_getButton.widthAnchor constraintGreaterThanOrEqualToConstant:58],
        [_getButton.widthAnchor constraintLessThanOrEqualToConstant:82],
        [_getButton.heightAnchor constraintEqualToConstant:44],
    ]];
    return self;
}

/// 按压反馈：高亮时换填充色（原生 selection 式，无动画/缩放）
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    // 按压反馈走遮罩加深，不动模糊背景层
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    CGFloat alpha = highlighted ? 0.45 : (dark ? 0.35 : 0.55);
    _bgVeilView.backgroundColor = dark
        ? [UIColor.blackColor colorWithAlphaComponent:alpha]
        : [UIColor.whiteColor colorWithAlphaComponent:alpha];
}

/// 遮罩：系统底色半透明，深浅模式都压住模糊背景保文字对比度
- (void)updateVeilColor {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    // 降低透明度/高对比：不用彩色模糊底，实底保小字对比
    BOOL solid = UIAccessibilityIsReduceTransparencyEnabled() ||
        self.traitCollection.accessibilityContrast == UIAccessibilityContrastHigh;
    _bgImageView.hidden = solid;
    _bgBlurView.hidden = solid;
    _bgVeilView.backgroundColor = solid
        ? UIColor.secondarySystemBackgroundColor
        : (dark ? [UIColor.blackColor colorWithAlphaComponent:0.35]
                : [UIColor.whiteColor colorWithAlphaComponent:0.55]);
}

/// 边框色是动态色，CGColor 需按当前 trait 解析，深浅色切换时刷新
- (void)updateBorderColor {
    self.contentView.layer.borderColor =
        [UIColor.separatorColor resolvedColorWithTraitCollection:
            self.traitCollection].CGColor;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:
            previousTraitCollection] ||
        self.traitCollection.accessibilityContrast !=
            previousTraitCollection.accessibilityContrast) {
        [self updateBorderColor];
        [self updateVeilColor];
        if (_bgIconImage) {
            BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
            _bgImageView.image = [ABRecentCardCell blurredBackgroundForIcon:_bgIconImage
                                                                  urlString:_bgIconURLString
                                                                       dark:dark];
        }
    }
}


/// 图标预模糊背景：高斯模糊+增饱和去灰；深色压暗（白底图标也不会发白），
/// 浅色微提亮。结果按 URL+深浅缓存，滚动不重复计算。
+ (UIImage *)blurredBackgroundForIcon:(UIImage *)icon
                            urlString:(NSString *)urlString dark:(BOOL)dark {
    static NSCache<NSString *, UIImage *> *cache;
    static CIContext *context;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 64;
        context = [CIContext contextWithOptions:nil];
    });
    NSString *key = [NSString stringWithFormat:@"%@|%@", urlString ?: @"", dark ? @"d" : @"l"];
    UIImage *hit = [cache objectForKey:key];
    if (hit) return hit;
    CIImage *input = [CIImage imageWithCGImage:icon.CGImage];
    if (!input) return icon;
    // 先放大边缘避免模糊后四边透明发白
    CIImage *clamped = [input imageByClampingToExtent];
    CIFilter *blur = [CIFilter filterWithName:@"CIGaussianBlur"];
    [blur setValue:clamped forKey:kCIInputImageKey];
    [blur setValue:@(MAX(12.0, input.extent.size.width * 0.09)) forKey:kCIInputRadiusKey];
    CIFilter *color = [CIFilter filterWithName:@"CIColorControls"];
    [color setValue:blur.outputImage forKey:kCIInputImageKey];
    [color setValue:@1.75 forKey:kCIInputSaturationKey];
    [color setValue:dark ? @-0.32 : @0.04 forKey:kCIInputBrightnessKey];
    [color setValue:@1.06 forKey:kCIInputContrastKey];
    CGImageRef cg = [context createCGImage:color.outputImage fromRect:input.extent];
    if (!cg) return icon;
    UIImage *result = [UIImage imageWithCGImage:cg scale:icon.scale
                                   orientation:UIImageOrientationUp];
    CGImageRelease(cg);
    [cache setObject:result forKey:key];
    return result;
}

- (void)configureWithApp:(ABSourceApp *)app originText:(NSString *)originText {
    _nameLabel.text = app.name;
    // 与列表行/详情同一副标题、版本行逻辑（ABAppPresentation）
    _subtitleLabel.text = [ABAppPresentation displaySubtitleForApp:app];
    _subtitleLabel.hidden = _subtitleLabel.text.length == 0;
    // 第一行版本（+Beta/系统标注），第二行时间·大小，来源 chip 排末尾
    ABAppVersion *version = app.latestVersion;
    NSMutableArray<NSString *> *versionParts = [NSMutableArray array];
    if (version && ![version.displayVersion isEqualToString:@"—"])
        [versionParts addObject:[NSString stringWithFormat:@"v%@",
                                    version.displayVersion]];
    if (version.size > 0)
        [versionParts addObject:[ABAppPresentation compactBytesText:version.size]];
    if (version.isBeta) [versionParts addObject:@"Beta"];
    if (version.osAvailabilityText.length > 0)
        [versionParts addObject:version.osAvailabilityText];
    _versionLabel.text = [versionParts componentsJoinedByString:@" · "];
    _versionLabel.hidden = _versionLabel.text.length == 0;
    NSMutableArray<NSString *> *metaParts = [NSMutableArray array];
    if (version.date)
        [metaParts addObject:[ABAppPresentation compactRelativeDateTextForDate:version.date]];
    _metaLabel.text = [metaParts componentsJoinedByString:@" · "];
    _metaLabel.hidden = _metaLabel.text.length == 0;
    NSString *source = [originText isKindOfClass:NSString.class]
        ? [originText stringByTrimmingCharactersInSet:
              NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
    _sourceLabel.text = source;
    _sourceLabel.hidden = YES; // 只显示源头像，源名见无障碍标签
    NSURL *sourceIconURL = app.sourceIconURL.length > 0
        ? [NSURL URLWithString:app.sourceIconURL] : nil;
    _sourceIconView.hidden = source.length == 0;
    if (!_sourceIconView.hidden)
        [_sourceIconView setIconURL:sourceIconURL name:source tintHex:nil];
    _sourceIconView.accessibilityLabel =
        source.length > 0 ? [NSString stringWithFormat:@"来源 %@", source] : nil;
    NSMutableArray<NSString *> *accessibility =
        [NSMutableArray arrayWithObject:app.name ?: @""];
    if (_subtitleLabel.text.length > 0) [accessibility addObject:_subtitleLabel.text];
    if (_versionLabel.text.length > 0) [accessibility addObject:_versionLabel.text];
    if (_metaLabel.text.length > 0) [accessibility addObject:_metaLabel.text];
    if (source.length > 0)
        [accessibility addObject:[NSString stringWithFormat:@"来源 %@", source]];
    self.accessibilityLabel = [accessibility componentsJoinedByString:@"，"];
    _getButton.appName = app.name;
    _getButton.updateAvailable = [ABUpdateMonitor hasUpdateForApp:app];
    _getButton.downloadKey = app.latestVersion.downloadURL;
    _getButton.hidden = app.latestVersion.downloadURL.length == 0;
    NSURL *iconURL = app.iconURL.length > 0 ? [NSURL URLWithString:app.iconURL] : nil;
    [_iconView setIconURL:iconURL name:app.name tintHex:app.tintColor];
    // 模糊背景跟随图标：先同步取缓存（滚动不闪），没有再异步补；
    // 用 URL 串防 cell 复用串图。无图标时 tint 淡底/中性底。
    _bgIconURLString = app.iconURL;
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    UIImage *cachedIcon = iconURL
        ? [ABImageLoader cachedImageAtURL:iconURL targetPixelSize:240] : nil;
    _bgIconImage = cachedIcon;
    _bgImageView.image = cachedIcon
        ? [ABRecentCardCell blurredBackgroundForIcon:cachedIcon
                                             urlString:app.iconURL dark:dark] : nil;
    // 已预模糊+增饱和，不再叠系统材质（材质会把颜色洗成灰白）
    _bgBlurView.hidden = YES;
    self.contentView.backgroundColor = _bgImageView.image
        ? UIColor.secondarySystemBackgroundColor
        : (app.tintColor.length > 0
            ? [[ABTheme colorFromHex:app.tintColor
                            fallback:UIColor.secondarySystemBackgroundColor]
                  colorWithAlphaComponent:0.16]
            : UIColor.secondarySystemBackgroundColor);
    if (iconURL && !_bgImageView.image) {
        NSString *urlString = app.iconURL;
        __weak typeof(self) weakSelf = self;
        [ABImageLoader loadImageAtURL:iconURL targetPixelSize:240
                           completion:^(UIImage *image) {
            ABRecentCardCell *strongSelf = weakSelf;
            if (!image || !strongSelf ||
                ![strongSelf->_bgIconURLString isEqualToString:urlString])
                return;
            strongSelf->_bgIconImage = image;
            BOOL isDark = strongSelf.traitCollection.userInterfaceStyle
                == UIUserInterfaceStyleDark;
            strongSelf->_bgImageView.image =
                [ABRecentCardCell blurredBackgroundForIcon:image
                                                 urlString:urlString dark:isDark];
        }];
    }
}

@end

@interface ABRecentRowCell : UITableViewCell <UICollectionViewDataSource, UICollectionViewDelegate>
@property (nonatomic, strong) NSArray<ABSourceApp *> *apps;
@property (nonatomic, copy, nullable) void (^onSelect)(ABSourceApp *app);
@property (nonatomic, copy, nullable) void (^onGet)(ABSourceApp *app);
/// 「全部」视图给卡片标具体来源名；返回 nil = 不标
@property (nonatomic, copy, nullable) NSString *_Nullable (^originTextForApp)(ABSourceApp *app);
/// 长按卡片的 context menu（与列表行同一组获取动作）
@property (nonatomic, copy, nullable) UIMenu *_Nullable (^contextMenuForApp)(ABSourceApp *app);
@end

@implementation ABRecentRowCell {
    UICollectionView *_collectionView;
    NSLayoutConstraint *_collectionHeightConstraint;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    // 外层透明：页面背景统一透出，卡片只有自身一层 secondary 背景
    self.backgroundColor = UIColor.clearColor;
    self.contentView.backgroundColor = UIColor.clearColor;
    self.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);

    UILabel *title = [UILabel new];
    title.text = @"最近更新";
    title.font = ABScaledFont(UIFontTextStyleTitle3, 20, UIFontWeightBold);
    title.adjustsFontForContentSizeCategory = YES;
    title.numberOfLines = 0;
    title.translatesAutoresizingMaskIntoConstraints = NO;

    UICollectionViewFlowLayout *layout = [UICollectionViewFlowLayout new];
    layout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
    layout.itemSize = CGSizeMake(288, 150); // 基准尺寸，updateCardSize 按字号放大
    layout.minimumLineSpacing = 14;
    layout.sectionInset = UIEdgeInsetsMake(4, 16, 12, 16);
    _collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero
                                         collectionViewLayout:layout];
    _collectionView.backgroundColor = UIColor.clearColor;
    _collectionView.showsHorizontalScrollIndicator = NO;
    _collectionView.dataSource = self;
    _collectionView.delegate = self;
    _collectionView.translatesAutoresizingMaskIntoConstraints = NO;
    [_collectionView registerClass:ABRecentCardCell.class
        forCellWithReuseIdentifier:@"card"];

    [self.contentView addSubview:title];
    [self.contentView addSubview:_collectionView];
    [NSLayoutConstraint activateConstraints:@[
        [title.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
        [title.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
        [title.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:14],
        [_collectionView.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:6],
        [_collectionView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
        [_collectionView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
        [_collectionView.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
    ]];
    _collectionHeightConstraint =
        [_collectionView.heightAnchor constraintEqualToConstant:166];
    _collectionHeightConstraint.active = YES;
    [self updateCardSize];
    return self;
}

/// 卡片尺寸随 Dynamic Type 放大：AX 字号下名称/副标题/版本行换行不截断，
/// 宽度封顶避免整卡超出屏宽，高度按各行字号增量估算。
- (void)updateCardSize {
    CGFloat headline = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline].pointSize;
    CGFloat footnote = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote].pointSize;
    CGFloat caption = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1].pointSize;
    CGFloat extra = MAX(0, headline - 17) * 2.4
                  + MAX(0, footnote - 13) * 3.2
                  + MAX(0, caption - 12) * 1.6;
    CGFloat height = 166 + extra; // 底部信息两行
    CGFloat width = MIN(330, 288 + MAX(0, headline - 17) * 2);
    UICollectionViewFlowLayout *layout =
        (UICollectionViewFlowLayout *)_collectionView.collectionViewLayout;
    layout.itemSize = CGSizeMake(width, height);
    _collectionHeightConstraint.constant = height + 16; // sectionInset 上下
    [layout invalidateLayout];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory]) {
        [self updateCardSize];
    }
}

- (void)setApps:(NSArray<ABSourceApp *> *)apps {
    _apps = apps;
    [_collectionView reloadData];
    [_collectionView setContentOffset:CGPointZero animated:NO];
}

- (NSInteger)collectionView:(UICollectionView *)collectionView
     numberOfItemsInSection:(NSInteger)section {
    return self.apps.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    ABRecentCardCell *cell = [collectionView
        dequeueReusableCellWithReuseIdentifier:@"card" forIndexPath:indexPath];
    if (indexPath.item < 0 || indexPath.item >= (NSInteger)self.apps.count)
        return cell;
    ABSourceApp *app = self.apps[indexPath.item];
    [cell configureWithApp:app
                originText:self.originTextForApp ? self.originTextForApp(app) : nil];
    __weak typeof(self) weakSelf = self;
    cell.onGet = ^{ if (weakSelf.onGet) weakSelf.onGet(app); };
    return cell;
}

- (void)collectionView:(UICollectionView *)collectionView
    didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.item < 0 || indexPath.item >= (NSInteger)self.apps.count) return;
    if (self.onSelect) self.onSelect(self.apps[indexPath.item]);
}

- (UIContextMenuConfiguration *)collectionView:(UICollectionView *)collectionView
    contextMenuConfigurationForItemAtIndexPath:(NSIndexPath *)indexPath
                                         point:(CGPoint)point {
    if (indexPath.item < 0 || indexPath.item >= (NSInteger)self.apps.count)
        return nil;
    ABSourceApp *app = self.apps[indexPath.item];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
            return weakSelf.contextMenuForApp ? weakSelf.contextMenuForApp(app) : nil;
        }];
}

@end

#pragma mark - 去重与空壳过滤

/// 规范化名称：小写、去首尾空白、内部连续空白合并为单个空格
static NSString *ABNormalizedAppName(NSString *name) {
    NSArray<NSString *> *parts = [name componentsSeparatedByCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableArray<NSString *> *nonEmpty = [NSMutableArray array];
    for (NSString *part in parts) {
        if (part.length > 0) [nonEmpty addObject:part];
    }
    return [[nonEmpty componentsJoinedByString:@" "] lowercaseString];
}

/// 从 sourceURL 解析仓库键 owner/repo（小写）；解析不出返回 nil。
/// 认 github.com/owner/repo（可带 www./api. 前缀与后续路径、查询串、.git 后缀）。
static NSString *ABRepoKeyFromSourceURL(NSString *sourceURL) {
    NSString *lower = [sourceURL lowercaseString] ?: @"";
    NSRange range = [lower rangeOfString:@"github.com/"];
    if (range.location == NSNotFound) return nil;
    NSString *rest = [lower substringFromIndex:range.location + range.length];
    rest = [rest componentsSeparatedByString:@"?"].firstObject ?: @"";
    rest = [rest componentsSeparatedByString:@"#"].firstObject ?: @"";
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in [rest componentsSeparatedByString:@"/"]) {
        if (part.length > 0) [parts addObject:part];
    }
    // api.github.com/repos/owner/repo：跳过 repos 段
    if (parts.count >= 3 && [parts.firstObject isEqualToString:@"repos"]) {
        [parts removeObjectAtIndex:0];
    }
    if (parts.count < 2) return nil;
    NSString *repo = parts[1];
    if ([repo hasSuffix:@".git"]) repo = [repo substringToIndex:repo.length - 4];
    if (parts[0].length == 0 || repo.length == 0) return nil;
    return [NSString stringWithFormat:@"%@/%@", parts[0], repo];
}

/// 「全部」去重键，规则：
/// 1. 真实 BundleID（非空且不以 local. 开头）优先：id:<小写 BundleID>，
///    同一应用跨源 BundleID 相同即去重，不看名称。
/// 2. 假 BundleID local.*（我的源按仓库生成的占位 ID，不同仓库也可能同名）：
///    local:<规范化名称>|<sourceURL 解析的 owner/repo 小写>，同名不同仓库不合并；
///    sourceURL 解析不出仓库时退回用假 BundleID 本身区分，避免误合并。
/// 3. 无真实 ID 且非 local.*（BundleID 为空等）：name:<规范化名称> 兜底。
/// 4. 例外：名称为空/「未命名应用」且无真实 ID 时不去重，每条用对象唯一键独立保留
///    （无名应用之间无法判断是否同一应用，合并会吞掉条目）。
static NSString *ABAppDedupKey(ABSourceApp *app) {
    NSString *bundleID = [app.bundleIdentifier
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
        ?: @"";
    NSString *lowerBundleID = bundleID.lowercaseString;
    BOOL isLocal = [lowerBundleID hasPrefix:@"local."];
    if (bundleID.length > 0 && !isLocal) {
        return [NSString stringWithFormat:@"id:%@", lowerBundleID];
    }
    NSString *name = ABNormalizedAppName(app.name ?: @"");
    if (name.length == 0 || [name isEqualToString:@"未命名应用"]) {
        return [NSString stringWithFormat:@"unique:%p", (void *)app];
    }
    if (isLocal) {
        NSString *repo = ABRepoKeyFromSourceURL(app.sourceURL) ?: lowerBundleID;
        return [NSString stringWithFormat:@"local:%@|%@", name, repo];
    }
    return [NSString stringWithFormat:@"name:%@", name];
}

/// 过滤空壳应用（versions 为空，如仓库无 Release/IPA）：商店列表不展示。
static NSArray<ABSourceApp *> *ABAppsWithVersions(NSArray<ABSourceApp *> *apps) {
    return [apps filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
        ^BOOL(ABSourceApp *app, NSDictionary *bindings) {
            return app.versions.count > 0;
        }]];
}

/// 同上，但作用于订阅的源分组：复制分组再过滤，不改动拉取层缓存的原分组对象，
/// 这样源管理等其他页面仍能看到空壳应用及其 emptyReason；分组本身保留（标签不消失）。
static NSArray<ABFeedGroup *> *ABFeedGroupsWithVersions(NSArray<ABFeedGroup *> *groups) {
    NSMutableArray<ABFeedGroup *> *result = [NSMutableArray arrayWithCapacity:groups.count];
    for (ABFeedGroup *group in groups) {
        [result addObject:[group copyWithApps:
            ABAppsWithVersions(group.apps ?: @[])]];
    }
    return result;
}

@implementation ABBrowseViewController

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [ABTheme applyReadableWidthToTableView:self.tableView];
}

- (instancetype)init {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        // 恢复上次排序选择；没存过/值非法时默认名称 A→Z
        id stored = [NSUserDefaults.standardUserDefaults
            objectForKey:ABStoreSortModeKey];
        NSInteger mode = [stored isKindOfClass:NSNumber.class]
            ? [(NSNumber *)stored integerValue] : ABSortModeName;
        _sortMode = (mode >= ABSortModeDefault && mode <= ABSortModeSize)
            ? (ABSortMode)mode : ABSortModeName;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"商店";
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.visibleApps = @[];
    self.discoveryItems = @[];
    self.recentApps = @[];
    self.mySourceApps = @[];
    self.subscribedApps = @[];
    self.feedGroups = @[];
    self.scopeIconCache = [NSMutableDictionary dictionary];
    self.scopeIconLoading = [NSMutableSet set];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorColor = UIColor.separatorColor;
    // 无分区头：胶囊标签在 tableHeaderView 里随内容滚动，不吸顶
    // （plain 表格的分区头会吸顶，故不用 viewForHeaderInSection）
    self.tableView.sectionHeaderTopPadding = 0;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 86;
    // 「更新于…」淡色小字：胶囊标签区下方左对齐，随内容滚动不吸顶，
    // 高度恒定预留，数据时间到达时不跳版
    self.updatedLabel = [UILabel new];
    self.updatedLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    self.updatedLabel.adjustsFontForContentSizeCategory = YES;
    self.updatedLabel.textColor = ABTheme.secondaryTextColor;
    self.updatedLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.updatedLabel setContentHuggingPriority:UILayoutPriorityRequired
                                         forAxis:UILayoutConstraintAxisHorizontal];
    [self.updatedLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                       forAxis:UILayoutConstraintAxisHorizontal];
    self.updateProgressView = [[UIProgressView alloc]
        initWithProgressViewStyle:UIProgressViewStyleDefault];
        self.updateProgressView.accessibilityLabel = @"刷新进度";
    
    self.updateProgressView.hidden = YES;
    self.updateProgressView.translatesAutoresizingMaskIntoConstraints = NO;
    [self rebuildScopeButtons];
    // 回前台自动后台刷新（距上次全部成功超过新鲜窗才刷，见 appDidBecomeActive）
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(appDidBecomeActive)
            name:UIApplicationDidBecomeActiveNotification object:nil];
    // 详情/长按里收藏增删后，商店胶囊与收藏筛选同步
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(favoritesDidChange)
            name:ABFavoritesDidChangeNotification object:nil];
    // 源备注增删后，胶囊/来源显示名同步（不重新拉取）
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(feedRemarkDidChange)
            name:ABFeedRemarkDidChangeNotification object:nil];
    [self.tableView registerClass:ABAppCell.class forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:ABRecentRowCell.class forCellReuseIdentifier:@"recent"];

    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.searchBar.delegate = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.placeholder = @"搜索全部源，或在 GitHub 上发现";
    self.searchController.searchBar.autocapitalizationType =
        UITextAutocapitalizationTypeNone;
    self.searchController.searchBar.autocorrectionType =
        UITextAutocorrectionTypeNo;
    self.tableView.keyboardDismissMode =
        UIScrollViewKeyboardDismissModeInteractive;
    self.navigationItem.searchController = self.searchController;
    // 搜索栏始终显示（Allen 要求）：不随滚动隐藏，冷启动即见
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;

    UIRefreshControl *refresh = [UIRefreshControl new];
    [refresh addTarget:self action:@selector(pullToRefresh)
      forControlEvents:UIControlEventValueChanged];
    self.refreshControl = refresh;

    [self updateNavButtons];
    self.lastLocalRepos = ABStore.shared.localRepos;
    self.lastLocalFeeds = ABStore.shared.localFeeds;
    self.lastDisabledFeeds = ABStore.shared.disabledFeeds;
    self.lastCuratedKeys = [self curatedKeys];
    // 冷启动首帧同步显缓存：完整列表+全部源标签立即渲染，后台静默刷新；
    // 无缓存才落到整页「正在加载」。
    NSArray<ABSourceApp *> *snapApps = nil;
    NSArray<ABFeedGroup *> *snapGroups = nil;
    NSDate *snapDate = nil;
    if ([ABLocalSource loadCachedSnapshotRepoApps:&snapApps
                                      feedGroups:&snapGroups
                                        dataDate:&snapDate]) {
        self.mySourceApps = ABAppsWithVersions(snapApps ?: @[]);
        // 冷启动缓存里可能含已停用源，先过滤再渲染
        NSSet *disabledFeeds =
            [NSSet setWithArray:ABStore.shared.disabledFeeds];
        NSMutableArray *enabledGroups = [NSMutableArray array];
        for (ABFeedGroup *group in snapGroups ?: @[])
            if (![disabledFeeds containsObject:
                    [ABStore normalizedFeedURL:group.url] ?: @""])
                [enabledGroups addObject:group];
        self.feedGroups = ABFeedGroupsWithVersions(enabledGroups);
        NSMutableArray *feedApps = [NSMutableArray array];
        for (ABFeedGroup *group in self.feedGroups)
            [feedApps addObjectsFromArray:group.apps];
        self.subscribedApps = feedApps;
        self.lastDataDate = snapDate;
        self.lastFullSuccessDate = snapDate;
        self.hasLoadedOnce = YES;
        [self rebuildScopeButtons];
        [self applyFilterAndSort];
        [self updateUpdatedLabel];
    }
    [self reloadData];
    // 启动主动检查新版本（拉 GitHub 最新 Release，不靠商店缓存）
    [ABSelfUpdate checkAutomaticallyFromViewController:self];
}

- (NSArray<NSString *> *)curatedKeys {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSDictionary *ref in ABStore.shared.curatedRefs)
        [keys addObject:[NSString stringWithFormat:@"%@|%@",
            ref[@"feedURL"], ref[@"identity"]]];
    return keys;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updateUpdatedLabel];
    [self updateMonitorBadge];
    // 从详情/监控页回来：获取后可更新数、收藏数可能已变，
    // 胶囊计数与当前筛选跟着同步（无变化不重载列表）
    [self refreshScopeFiltersIfNeeded];
    // 在页时每分钟刷新「更新于…」文案，离开即停（见 viewWillDisappear）
    [self.updatedTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.updatedTimer = [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES
        block:^(NSTimer *timer) { [weakSelf updateUpdatedLabel]; }];
    // 在源页增删订阅的源/仓库（推荐源、批量导入、删除）后回首页自动刷新；
    // 精选引用增删（详情/源详情批量添加）同样刷新我的源标签。
    // 已有拉取在途也不等：新拉取 supersede 旧的（loadToken 丢弃旧回调）
    NSArray<NSString *> *repos = ABStore.shared.localRepos;
    NSArray<NSString *> *feeds = ABStore.shared.localFeeds;
    NSArray<NSString *> *disabled = ABStore.shared.disabledFeeds;
    NSArray<NSString *> *curated = [self curatedKeys];
    if (self.lastLocalRepos && self.lastLocalFeeds &&
        (![repos isEqualToArray:self.lastLocalRepos] ||
         ![feeds isEqualToArray:self.lastLocalFeeds] ||
         ![disabled isEqualToArray:self.lastDisabledFeeds ?: @[]] ||
         ![curated isEqualToArray:self.lastCuratedKeys ?: @[]])) {
        self.lastLocalRepos = repos;
        self.lastLocalFeeds = feeds;
        self.lastDisabledFeeds = disabled;
        self.lastCuratedKeys = curated;
        [ABLocalSource invalidateCache];
        [self reloadData];
        return;
    }
    // 进入页面：名单未变且 15 分钟内已尝试刷新（或数据仍新鲜）则不重拉，
    // 避免每次切 tab/从详情返回都触发刷新；超窗才后台静默刷新
    if (!self.loading && [self shouldAutoRefresh]) {
        [self reloadData];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.updatedTimer invalidate];
    self.updatedTimer = nil;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_updatedTimer invalidate];
    [_searchDebounceTimer invalidate];
}

/// 回前台：距上次全部成功刷新超过新鲜窗才自动后台刷新（先显现有数据，
/// 刷新后平滑更新）；在途拉取不重复发起
- (void)appDidBecomeActive {
    if (!self.isViewLoaded || self.loading) return;
    [self updateUpdatedLabel];
    if ([self shouldAutoRefresh]) {
        [self reloadData];
    }
}

/// 是否该自动后台刷新：无数据时允许（首次/全失败后回页面重试）；
/// 有数据时距上次尝试或上次全部成功任一在新鲜窗内都不刷——
/// 部分失败时 lastFullSuccessDate 不推进，只看它会每次回首页都重拉
- (BOOL)shouldAutoRefresh {
    if (self.mySourceApps.count == 0 && self.subscribedApps.count == 0)
        return YES;
    NSDate *recent = self.lastRefreshAttemptDate;
    if (self.lastFullSuccessDate &&
        (!recent || [self.lastFullSuccessDate compare:recent] == NSOrderedDescending))
        recent = self.lastFullSuccessDate;
    return !recent ||
        [NSDate.date timeIntervalSinceDate:recent] > ABLocalSourceFreshInterval;
}

- (void)updateUpdatedLabel {
    if (self.showingUpdateProgress) return; // 刷新中显示进度文案，不被定时器覆盖
    self.updatedLabel.text = self.lastDataDate
        ? [NSString stringWithFormat:@"更新于%@",
              [ABTheme formatRelativeDate:self.lastDataDate]]
        : @"";
}

/// 可更新应用（监控可更新、不含本体、按监控标识去重）：
/// 胶囊计数与筛选列表同一口径，N 与点开看到的数量一致
- (NSArray<ABSourceApp *> *)updatableApps {
    NSMutableArray<ABSourceApp *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (ABSourceApp *app in [self allApps]) {
        if (app.isAltBridgeApp) continue; // 本体走自更新弹窗，不进筛选
        NSString *identity = [ABUpdateMonitor monitorIdentityForApp:app];
        if (identity.length == 0 || [seen containsObject:identity])
            continue;
        [seen addObject:identity];
        if ([ABUpdateMonitor hasUpdateForApp:app]) [result addObject:app];
    }
    return result;
}

/// 收藏应用（按收藏时间新→旧）：源里还有的用最新数据，
/// 源中已找不到的用收藏快照，不让收藏凭空消失
- (NSArray<ABSourceApp *> *)favoriteApps {
    NSMutableDictionary<NSString *, ABSourceApp *> *live =
        [NSMutableDictionary dictionary];
    for (ABSourceApp *app in [self allApps]) {
        NSString *identity = [ABUpdateMonitor monitorIdentityForApp:app];
        if (identity.length > 0 && !live[identity]) live[identity] = app;
    }
    NSMutableArray<ABSourceApp *> *result = [NSMutableArray array];
    for (NSString *identity in [ABFavorites orderedIdentities]) {
        ABSourceApp *app = live[identity] ?:
            [ABFavorites snapshotAppForIdentity:identity];
        if (app) [result addObject:app];
    }
    return result;
}

/// 胶囊头像链接：全部/可更新/收藏无头像；我的源恒 Alxa 图标
/// （自定义源图标优先）；订阅源走回退链（官方源即 Alxa 图标）
- (nullable NSString *)scopeIconURLForEntry:(NSDictionary *)entry {
    ABStoreScope scope = [entry[@"scope"] integerValue];
    if (scope == ABStoreScopeMySource) {
        NSString *custom = [[NSUserDefaults.standardUserDefaults
            stringForKey:@"ab.localPublish.iconURL"]
            stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet];
        return custom.length > 0 ? custom : ABAltBridgeIconURLString;
    }
    if (scope == ABStoreScopeFeed) {
        for (ABFeedGroup *group in self.feedGroups)
            if ([group.url isEqualToString:entry[@"feedURL"]])
                return group.displayIconURL;
    }
    return nil;
}

/// 头像裁成 20pt 圆形（胶囊内小图，精致不抢眼）
+ (UIImage *)circularScopeIcon:(UIImage *)image {
    CGFloat side = 20;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
        initWithSize:CGSizeMake(side, side)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, side, side)]
            addClip];
        // aspectFill 居中裁切
        CGFloat scale = MAX(side / MAX(image.size.width, 1),
                            side / MAX(image.size.height, 1));
        CGSize size = CGSizeMake(image.size.width * scale,
                                 image.size.height * scale);
        [image drawInRect:CGRectMake((side - size.width) / 2,
                                     (side - size.height) / 2,
                                     size.width, size.height)];
    }];
}

- (void)preloadScopeIcons {
    for (NSDictionary *entry in self.scopeEntries) {
        NSString *urlString = [self scopeIconURLForEntry:entry];
        if (urlString.length == 0 || self.scopeIconCache[urlString] ||
            [self.scopeIconLoading containsObject:urlString])
            continue;
        NSURL *url = [NSURL URLWithString:urlString];
        if (!url) continue;
        [self.scopeIconLoading addObject:urlString];
        __weak typeof(self) weakSelf = self;
        [ABImageLoader loadImageAtURL:url targetPixelSize:60
                           completion:^(UIImage *image) {
            [weakSelf.scopeIconLoading removeObject:urlString];
            if (!image) return;
            weakSelf.scopeIconCache[urlString] =
                [[ABBrowseViewController circularScopeIcon:image]
                    imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
            [weakSelf updateScopeButtons];
        }];
    }
}

- (void)rebuildScopeButtons {
    if (self.scope == ABStoreScopeFeed) {
        BOOL exists = NO;
        for (ABFeedGroup *group in self.feedGroups) {
            if ([group.url isEqualToString:self.selectedFeedURL]) exists = YES;
        }
        if (!exists) {
            self.scope = ABStoreScopeAll;
            self.selectedFeedURL = nil;
        }
    }
    NSInteger updateCount = (NSInteger)[self updatableApps].count;
    NSInteger favoriteCount = [ABFavorites count];
    self.lastUpdateFilterCount = updateCount;
    self.lastFavoriteCount = favoriteCount;
    // 筛选已空（更新都做完/收藏都取消）自动回全部，不留空列表
    if ((self.scope == ABStoreScopeUpdates && updateCount == 0) ||
        (self.scope == ABStoreScopeFavorites && favoriteCount == 0))
        self.scope = ABStoreScopeAll;
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    [entries addObject:@{@"scope": @(ABStoreScopeAll), @"title": @"全部"}];
    // 可更新 N / 收藏：数量为 0 不显示，胶囊行不堆空入口
    if (updateCount > 0)
        [entries addObject:@{@"scope": @(ABStoreScopeUpdates),
            @"title": [NSString stringWithFormat:@"可更新 %ld",
                          (long)updateCount]}];
    if (favoriteCount > 0)
        [entries addObject:@{@"scope": @(ABStoreScopeFavorites),
                             @"title": @"收藏"}];
    [entries addObject:@{@"scope": @(ABStoreScopeMySource),
                         @"title": @"我的源"}];
    for (ABFeedGroup *group in self.feedGroups)
        [entries addObject:@{@"scope": @(ABStoreScopeFeed),
            @"title": group.displayName.length > 0 ? group.displayName
                                                   : @"订阅的源",
            @"feedURL": group.url ?: @""}];
    self.scopeEntries = entries;
    NSMutableArray *buttons = [NSMutableArray array];
    for (NSInteger i = 0; i < (NSInteger)entries.count; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = i;
        // 定宽：按标题自适应，禁止被 stack 拉伸；超长源名截断
        [button setContentHuggingPriority:UILayoutPriorityRequired
                                  forAxis:UILayoutConstraintAxisHorizontal];
        [button setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                forAxis:UILayoutConstraintAxisHorizontal];
        button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        button.titleLabel.numberOfLines = 1;
        button.titleLabel.adjustsFontForContentSizeCategory = YES;
        // 长源名尽量完整显示（横向滚动），AX 字号下也不至于只剩两三个字
        [button.widthAnchor constraintLessThanOrEqualToConstant:280].active = YES;
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        [button addTarget:self action:@selector(scopeChanged:)
         forControlEvents:UIControlEventTouchUpInside];
        [buttons addObject:button];
    }
    self.scopeButtons = buttons;
    [self preloadScopeIcons];
    [self updateScopeButtons];
    if (self.isViewLoaded) [self updateScopeHeaderView];
}

/// 可更新/收藏计数变化时重建胶囊并刷新当前筛选（回本页、收藏变更、
/// 监控角标更新时调用）；计数未变且不在特殊筛选时不动列表
- (void)refreshScopeFiltersIfNeeded {
    if (!self.isViewLoaded || !self.hasLoadedOnce) return;
    NSInteger updateCount = (NSInteger)[self updatableApps].count;
    NSInteger favoriteCount = [ABFavorites count];
    BOOL special = self.scope == ABStoreScopeUpdates ||
                   self.scope == ABStoreScopeFavorites;
    if (!special && updateCount == self.lastUpdateFilterCount &&
        favoriteCount == self.lastFavoriteCount) return;
    [self rebuildScopeButtons];
    [self applyFilterAndSort];
    [self updateEmptyState];
}

- (void)favoritesDidChange {
    [self refreshScopeFiltersIfNeeded];
}

- (void)feedRemarkDidChange {
    [self rebuildSourceMaps];
    [self rebuildScopeButtons];
    [self.tableView reloadData];
}

/// 胶囊标签区放 tableHeaderView：随纵向滚动一起滚走，不吸顶。
/// 「更新于…」小字在胶囊下方同一 header 内，高度恒定预留不跳版。
/// 宽度/字号变化时重建（viewWillLayoutSubviews / traitCollectionDidChange）；
/// 重建时保留胶囊横向滚动位置，后台刷新不把已选标签滚出视野。
- (void)updateScopeHeaderView {
    CGFloat width = self.tableView.bounds.size.width;
    if (width <= 0) width = UIScreen.mainScreen.bounds.size.width;
    // 旧 header 里胶囊横滚位置，重建后恢复
    CGFloat capsuleOffsetX = 0;
    for (UIView *subview in self.tableView.tableHeaderView.subviews) {
        if ([subview isKindOfClass:UIScrollView.class])
            capsuleOffsetX = ((UIScrollView *)subview).contentOffset.x;
    }
    UIView *header = [UIView new];
    header.backgroundColor = UIColor.clearColor; // 与页面背景一致，不另铺一层
    UIScrollView *scroll = [UIScrollView new];
    scroll.showsHorizontalScrollIndicator = NO;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:scroll];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:self.scopeButtons];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.distribution = UIStackViewDistributionFill;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    if (!self.updatedLabel) { // 理论上 viewDidLoad 已建，防御重建时机
        self.updatedLabel = [UILabel new];
        self.updatedLabel.font =
            [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        self.updatedLabel.adjustsFontForContentSizeCategory = YES;
        self.updatedLabel.textColor = ABTheme.secondaryTextColor;
        self.updatedLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self updateUpdatedLabel];
    }
    [header addSubview:self.updatedLabel];
    if (!self.updateProgressView) {
        self.updateProgressView = [[UIProgressView alloc]
            initWithProgressViewStyle:UIProgressViewStyleDefault];
            self.updateProgressView.accessibilityLabel = @"刷新进度";
    
        self.updateProgressView.hidden = !self.showingUpdateProgress;
        self.updateProgressView.translatesAutoresizingMaskIntoConstraints = NO;
    }
    [header addSubview:self.updateProgressView];
    // 胶囊热区 44 + 上下各 8；AX 字号下按行高放大，不裁切
    CGFloat fontHeight = ceil(ABScaledFont(UIFontTextStyleSubheadline, 15,
                                           UIFontWeightSemibold).lineHeight);
    CGFloat capsuleHeight = MAX(44, fontHeight + 14) + 16;
    CGFloat labelHeight = ceil([UIFont preferredFontForTextStyle:
        UIFontTextStyleCaption1
        compatibleWithTraitCollection:self.traitCollection].lineHeight) + 6;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:header.topAnchor],
        [scroll.heightAnchor constraintEqualToConstant:capsuleHeight],
        [scroll.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:8],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-8],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16],
        [stack.heightAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.heightAnchor constant:-16],
        [self.updatedLabel.topAnchor constraintEqualToAnchor:scroll.bottomAnchor],
        [self.updatedLabel.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
        [self.updatedLabel.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-2],
        [self.updateProgressView.leadingAnchor
            constraintEqualToAnchor:self.updatedLabel.trailingAnchor constant:10],
        [self.updateProgressView.trailingAnchor
            constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [self.updateProgressView.centerYAnchor
            constraintEqualToAnchor:self.updatedLabel.centerYAnchor],
    ]];
    header.frame = CGRectMake(0, 0, width, capsuleHeight + labelHeight);
    self.tableView.tableHeaderView = header;
    if (capsuleOffsetX > 0) {
        [header layoutIfNeeded];
        CGFloat maxOffsetX = MAX(0, scroll.contentSize.width -
                                    scroll.bounds.size.width);
        scroll.contentOffset = CGPointMake(MIN(capsuleOffsetX, maxOffsetX), 0);
    }
}

- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    // 旋转/分屏后 tableHeaderView 宽度跟随表格（重设 frame 并重新赋值才生效）
    UIView *header = self.tableView.tableHeaderView;
    CGFloat width = self.tableView.bounds.size.width;
    if (header && width > 0 && fabs(header.frame.size.width - width) > 0.5) {
        CGRect frame = header.frame;
        frame.size.width = width;
        header.frame = frame;
        self.tableView.tableHeaderView = header;
    }
}

- (nullable ABFeedGroup *)selectedFeedGroup {
    if (self.scope != ABStoreScopeFeed) return nil;
    for (ABFeedGroup *group in self.feedGroups) {
        if ([group.url isEqualToString:self.selectedFeedURL]) return group;
    }
    return nil;
}

/// 监控按钮图：符号 + 红底白字角标绘成一张图（40×40，角标内缩
/// 不贴边，玻璃圆裁不到）。符号色随当前深浅色，切换时重建。
- (UIImage *)monitorButtonImage {
    CGFloat side = 40;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
        initWithSize:CGSizeMake(side, side)];
    NSInteger count = self.monitorUpdateCount;
    UIImage *image = [renderer imageWithActions:
        ^(UIGraphicsImageRendererContext *ctx) {
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration
            configurationWithPointSize:20 weight:UIImageSymbolWeightMedium];
        UIImage *symbol = [[UIImage systemImageNamed:
            @"arrow.triangle.2.circlepath" withConfiguration:config]
            imageWithTintColor:UIColor.labelColor
                 renderingMode:UIImageRenderingModeAlwaysOriginal];
        // 符号本身宽>高显扁：等比缩进正方形区域，正圆比例不拉伸
        CGFloat box = 23;
        CGFloat scale = MIN(box / symbol.size.width, box / symbol.size.height);
        CGSize drawn = CGSizeMake(symbol.size.width * scale,
                                  symbol.size.height * scale);
        [symbol drawInRect:CGRectMake((side - drawn.width) / 2,
                                      (side - drawn.height) / 2,
                                      drawn.width, drawn.height)];
        if (count <= 0) return;
        NSString *text = count > 99 ? @"99+" :
            [NSString stringWithFormat:@"%ld", (long)count];
        UIFont *font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
        NSDictionary *attrs = @{NSFontAttributeName: font,
                                NSForegroundColorAttributeName: UIColor.whiteColor};
        CGSize textSize = [text sizeWithAttributes:attrs];
        CGFloat badgeH = 16;
        CGFloat badgeW = MAX(badgeH, ceil(textSize.width) + 8);
        CGRect badgeRect = CGRectMake(side - badgeW - 3, 3, badgeW, badgeH);
        UIBezierPath *path = [UIBezierPath
            bezierPathWithRoundedRect:badgeRect cornerRadius:badgeH / 2];
        [ABTheme.statusErrorColor setFill]; // 压深红，白字对比达标
        [path fill];
        // 白描边与玻璃底/符号分开，深浅色都清晰
        path.lineWidth = 1.5;
        [UIColor.whiteColor setStroke];
        [path stroke];
        [text drawInRect:CGRectMake(
            badgeRect.origin.x + (badgeW - textSize.width) / 2,
            badgeRect.origin.y + (badgeH - textSize.height) / 2,
            textSize.width, textSize.height) withAttributes:attrs];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

- (void)updateNavButtons {
    __weak typeof(self) weakSelf = self;
    NSArray *sortActions = @[
        [self sortAction:@"源内顺序" mode:ABSortModeDefault],
        [self sortAction:@"最近更新（新→旧）" mode:ABSortModeRecent],
        [self sortAction:@"名称（A→Z）" mode:ABSortModeName],
        [self sortAction:@"大小（大→小）" mode:ABSortModeSize],
    ];
    UIMenu *sortMenu = [UIMenu menuWithTitle:@"排序" children:sortActions];
    UIBarButtonItem *sortButton = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"arrow.up.arrow.down"] menu:sortMenu];
    sortButton.accessibilityLabel = @"排序";

    // 右上角发现热门：图标按钮点按直达，不再套菜单（Allen 要求）；
    // 原菜单里的复制源地址/添加到 SideStore/AltStore 已移除
    // （源地址复制在源管理里仍有）
    UIBarButtonItem *discoveryButton = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"sparkles"]
                style:UIBarButtonItemStylePlain
               target:self action:@selector(openDiscovery)];
    discoveryButton.accessibilityLabel = @"发现热门";
    // 刷新按钮与排序/发现一组：刷新中换转圈并禁用，防重复触发
    UIBarButtonItem *refreshButton;
    if (self.loading && self.manualRefreshing) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        refreshButton = [[UIBarButtonItem alloc] initWithCustomView:spinner];
        refreshButton.enabled = NO;
    } else {
        refreshButton = [[UIBarButtonItem alloc]
            initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                    style:UIBarButtonItemStylePlain
                   target:self action:@selector(forceRefresh)];
        refreshButton.accessibilityLabel = @"刷新";
    }
    self.navigationItem.rightBarButtonItems = @[discoveryButton, sortButton, refreshButton];
    // 更新监控入口放首页左上角（Allen 要求）：图标 + 可更新角标；
    // 「我的」里入口保留作次级入口
    // 角标直接绘进按钮图片：iOS 26 玻璃导航栏会裁切并漂白自定义
    // 子视图（红角标变白色半圆、数字看不见），绘进图片则完整保留；
    // 角标内缩进玻璃圆内，深浅色都是红底白字
    UIButton *monitorButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [monitorButton setImage:[self monitorButtonImage]
                   forState:UIControlStateNormal];
    [monitorButton addTarget:self action:@selector(openUpdateMonitor)
            forControlEvents:UIControlEventTouchUpInside];
    monitorButton.translatesAutoresizingMaskIntoConstraints = NO;
    monitorButton.imageView.contentMode = UIViewContentModeScaleAspectFit;
    [NSLayoutConstraint activateConstraints:@[
        [monitorButton.widthAnchor constraintEqualToConstant:44],
        [monitorButton.heightAnchor constraintEqualToConstant:44],
        [monitorButton.widthAnchor constraintEqualToAnchor:monitorButton.heightAnchor],
    ]];
    monitorButton.accessibilityLabel = self.monitorUpdateCount > 0
        ? [NSString stringWithFormat:@"更新监控，%ld 个可更新",
              (long)self.monitorUpdateCount]
        : @"更新监控";
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithCustomView:monitorButton];
}

- (void)openDiscovery {
    [self.navigationController pushViewController:
        [ABDiscoveryViewController new] animated:YES];
}

- (void)openUpdateMonitor {
    [self.navigationController pushViewController:
        [ABUpdateMonitorViewController new] animated:YES];
}

- (UIAction *)sortAction:(NSString *)title mode:(ABSortMode)mode {
    __weak typeof(self) weakSelf = self;
    UIAction *action = [UIAction actionWithTitle:title image:nil identifier:nil
        handler:^(__kindof UIAction *action) {
            weakSelf.sortMode = mode;
            [NSUserDefaults.standardUserDefaults setInteger:mode
                                                     forKey:ABStoreSortModeKey];
            [weakSelf applyFilterAndSort];
            [weakSelf updateNavButtons];
        }];
    action.state = self.sortMode == mode ? UIMenuElementStateOn : UIMenuElementStateOff;
    return action;
}

#pragma mark - Loading

- (void)scopeChanged:(UIButton *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.scopeEntries.count)
        return;
    NSDictionary *entry = self.scopeEntries[sender.tag];
    ABStoreScope newScope = [entry[@"scope"] integerValue];
    NSString *newFeedURL = newScope == ABStoreScopeFeed
        ? entry[@"feedURL"] : nil;
    BOOL same = self.scope == newScope &&
        (newFeedURL == self.selectedFeedURL ||
         [newFeedURL isEqualToString:self.selectedFeedURL]);
    if (same) {
        // 可更新/收藏是筛选开关：再点一次取消，回全部；
        // 普通源标签重复点按不动
        if (newScope != ABStoreScopeUpdates &&
            newScope != ABStoreScopeFavorites) return;
        newScope = ABStoreScopeAll;
        newFeedURL = nil;
    }
    self.scope = newScope;
    self.selectedFeedURL = newFeedURL;
    [ABTheme selectionHaptic];
    [self updateScopeButtons];
    [self applyFilterAndSort];
    [self updateEmptyState];
}

- (void)updateScopeButtons {
    for (UIButton *button in self.scopeButtons) {
        NSDictionary *entry = button.tag >= 0 &&
            button.tag < (NSInteger)self.scopeEntries.count
            ? self.scopeEntries[button.tag] : nil;
        ABStoreScope entryScope = [entry[@"scope"] integerValue];
        BOOL selected = entryScope == self.scope &&
            (entryScope != ABStoreScopeFeed ||
             [entry[@"feedURL"] isEqualToString:self.selectedFeedURL]);
        UIButtonConfiguration *config = [UIButtonConfiguration filledButtonConfiguration];
        config.title = entry[@"title"] ?: @"";
        // 可更新/收藏带小图标，与源标签区分（原生 SF Symbol）
        if (entryScope == ABStoreScopeUpdates)
            config.image = [UIImage systemImageNamed:
                @"arrow.triangle.2.circlepath"];
        else if (entryScope == ABStoreScopeFavorites)
            config.image = [UIImage systemImageNamed:
                selected ? @"star.fill" : @"star"];
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        NSString *iconURL = [self scopeIconURLForEntry:entry];
        UIImage *icon = iconURL.length > 0 ? self.scopeIconCache[iconURL] : nil;
        if (icon) config.image = icon;
        config.imagePlacement = NSDirectionalRectEdgeLeading;
        config.imagePadding = config.image ? 6 : 0;
        config.preferredSymbolConfigurationForImage =
            [UIImageSymbolConfiguration configurationWithPointSize:13
                weight:UIImageSymbolWeightSemibold];
        // 头像已在缓存时设 AlwaysOriginal，不被胶囊前景色染色
        config.contentInsets = NSDirectionalEdgeInsetsMake(
            7, config.image ? 10 : 16, 7, 16);
        // 热区 44（按钮高度约束），视觉胶囊保持约 36
        UIBackgroundConfiguration *background = config.background;
        background.backgroundInsets = NSDirectionalEdgeInsetsMake(4, 0, 4, 0);
        config.background = background;
        config.baseBackgroundColor = selected
            ? UIColor.labelColor : UIColor.secondarySystemFillColor;
        config.baseForegroundColor = selected
            ? UIColor.systemBackgroundColor : UIColor.labelColor;
        config.titleTextAttributesTransformer =
            ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
                NSMutableDictionary *updated = [attrs mutableCopy];
                updated[NSFontAttributeName] =
                    ABScaledFont(UIFontTextStyleSubheadline, 15, UIFontWeightSemibold);
                return updated;
            };
        button.configuration = config;
        button.accessibilityLabel = entryScope == ABStoreScopeUpdates
            ? [NSString stringWithFormat:@"%@，%@",
                  entry[@"title"], selected ? @"已选中，再点取消筛选"
                                            : @"只看可更新应用"]
            : entry[@"title"];
        // 选中不只靠黑底：VoiceOver 播报选中态
        if (selected) button.accessibilityTraits |= UIAccessibilityTraitSelected;
        else button.accessibilityTraits &= ~UIAccessibilityTraitSelected;
    }
}

- (NSArray<ABSourceApp *> *)allApps {
    // 全部 = 我的源 + 订阅的源去重，去重键规则见 ABAppDedupKey（真实 BundleID 优先，
    // local.* 按规范化名称+仓库，无 ID 按规范化名称，无名无 ID 不去重）。
    // 同键保留 latestVersion 日期新者（无日期视为最早）；同日期保留先出现者，
    // 我的源在前故同日期时我的源优先。胜出者占先出现者的位置，顺序稳定。
    NSMutableDictionary<NSString *, ABSourceApp *> *byKey = [NSMutableDictionary dictionary];
    NSMutableArray<ABSourceApp *> *result = [NSMutableArray array];
    for (ABSourceApp *app in [self.mySourceApps arrayByAddingObjectsFromArray:self.subscribedApps]) {
        NSString *key = ABAppDedupKey(app);
        ABSourceApp *existing = byKey[key];
        if (!existing) {
            byKey[key] = app;
            [result addObject:app];
        } else {
            NSDate *newDate = app.latestVersion.date ?: NSDate.distantPast;
            NSDate *oldDate = existing.latestVersion.date ?: NSDate.distantPast;
            if ([newDate compare:oldDate] == NSOrderedDescending) {
                [result replaceObjectAtIndex:[result indexOfObject:existing] withObject:app];
                byKey[key] = app;
            }
        }
    }
    return result;
}

/// 失败名单 -> 短提示：只报数量 + 第一个名字，避免长 URL/原因塞进 toast
+ (NSString *)failureSummary:(NSArray<NSString *> *)failures {
    NSString *first = failures.firstObject ?: @"";
    for (NSString *prefix in @[@"仓库 ", @"订阅源 "]) {
        if ([first hasPrefix:prefix]) {
            first = [first substringFromIndex:prefix.length];
            break;
        }
    }
    first = [first componentsSeparatedByString:@"："].firstObject ?: first;
    NSURL *url = [NSURL URLWithString:first];
    if (url.host) first = url.host;
    if (first.length > 28) first = [[first substringToIndex:28] stringByAppendingString:@"…"];
    if (failures.count <= 1)
        return [NSString stringWithFormat:@"%@ 拉取失败", first];
    return [NSString stringWithFormat:@"%lu 个仓库/源拉取失败，如 %@",
            (unsigned long)failures.count, first];
}

/// 更新监控角标：商店 tab 显示可更新数量，有新更新发本地通知点名
- (void)updateMonitorBadge {
    NSMutableArray *apps = [NSMutableArray arrayWithArray:self.mySourceApps ?: @[]];
    [apps addObjectsFromArray:self.subscribedApps ?: @[]];
    NSInteger count = [ABUpdateMonitor notifyUpdatesInApps:apps];
    [ABUpdateMonitor notifyNewsInFeedGroups:self.feedGroups ?: @[]];
    // 角标只放首页左上角监控入口，tab 上不再重复
    self.navigationController.tabBarItem.badgeValue = nil;
    if (count != self.monitorUpdateCount) {
        self.monitorUpdateCount = count;
        [self updateNavButtons];
    }
    [self refreshScopeFiltersIfNeeded]; // 可更新胶囊 N 同步
    // 商店刷新发现本体有新版（按钮变「更新」）时直接弹自更新弹窗，
    // 不等用户自己点；跳过/稍后冷却与已在屏弹窗在里面统一拦截
    NSMutableArray *all = [NSMutableArray arrayWithArray:self.mySourceApps ?: @[]];
    [all addObjectsFromArray:self.subscribedApps ?: @[]];
    [self promptSelfUpdateIfNeededInApps:all];
}

/// 自更新弹窗：源里 Alxa 最新版 > 本机版本时打开专用弹窗
/// （版本号/更新内容/下载进度/完成选方式）。跳过此版本永不自动弹，
/// 点过「稍后」的版本冷却 6 小时；只在商店页在屏时弹（其他页由
/// 回前台自动检查负责），弹窗已在屏时 ABSelfUpdate 内部拦截不叠层。
- (void)promptSelfUpdateIfNeededInApps:(NSArray<ABSourceApp *> *)apps {
    if (!self.view.window || self.presentedViewController ||
        self.navigationController.topViewController != self ||
        self.tabBarController.selectedViewController !=
            self.navigationController) return;
    ABSourceApp *selfApp = nil;
    for (ABSourceApp *app in apps) {
        if (app.isAltBridgeApp) { selfApp = app; break; }
    }
    if (!selfApp || ![ABUpdateMonitor hasUpdateForApp:selfApp]) return;
    NSString *latest = selfApp.latestVersion.marketingVersion.length > 0
        ? selfApp.latestVersion.marketingVersion
        : selfApp.latestVersion.version;
    latest = ABCleanVersionString(latest);
    if (latest.length == 0 ||
        [ABUpdateMonitor isSelfUpdateSkippedVersion:latest] ||
        [ABUpdateMonitor isSelfUpdateDeferredVersion:latest]) return;
    [ABSelfUpdate presentAutomaticUpdateForApp:selfApp
                        fromViewController:self];
}

- (void)reloadData {
    [self reloadDataForce:NO];
}

/// stale-while-revalidate 拉取：过期缓存先回调展示（loading 保持），
/// 后台刷新 final 再平滑更新；下拉/菜单强制刷新 supersede 在途拉取。
/// 后台刷新失败/部分失败不 toast 打扰（保留旧列表、行内无提示），
/// 只在强制刷新或首次加载时 toast；搜索词/选中胶囊/滚动位置全程保留。
- (void)reloadDataForce:(BOOL)force {
    NSUInteger token = ++self.loadToken;
    BOOL hadLoadedAtStart = self.hasLoadedOnce;
    BOOL shouldToast = force || !hadLoadedAtStart;
    self.loading = YES;
    self.manualRefreshing = force;
    self.lastRefreshAttemptDate = NSDate.date;
    [self updateNavButtons]; // 手动刷新时按钮转圈禁用，后台静默不转
    if (self.mySourceApps.count == 0 && self.subscribedApps.count == 0) [self updateEmptyState];
    __weak typeof(self) weakSelf = self;
    if (force) {
        // 下拉触发后立刻收起菊花，只留列表头进度显示（Allen 要求，与监控页统一）
        [self.refreshControl endRefreshing];
        self.refreshControl.attributedTitle = nil;
        [self showUpdateProgressCompleted:0 total:0];
    }
    [ABLocalSource fetchGroupedForceRefresh:force
        progress:^(NSInteger completed, NSInteger total) {
            if (!weakSelf || token != weakSelf.loadToken) return;
            if (!force) return; // 后台静默刷新不显示进度条
            [weakSelf showUpdateProgressCompleted:completed total:total];
        }
        stateCompletion:^(NSArray<ABSourceApp *> *repoApps,
                     NSArray<ABFeedGroup *> *feedGroups,
                     NSArray<NSString *> *failures, NSError *error,
                     ABLocalSourceFetchState state, NSDate *dataDate,
                     BOOL isFinal, BOOL changed) {
        if (!weakSelf || token != weakSelf.loadToken) return; // 已被新拉取 supersede
        if (isFinal) {
            weakSelf.loading = NO;
            weakSelf.manualRefreshing = NO;
            [weakSelf.refreshControl endRefreshing];
            weakSelf.refreshControl.attributedTitle = nil;
            weakSelf.showingUpdateProgress = NO;
            weakSelf.updateProgressView.hidden = YES;
            [weakSelf updateNavButtons]; // 转圈换回刷新按钮
            [weakSelf updateUpdatedLabel];
        }
        // 拉取期间在源页改过名单：本次结果已过期，丢弃并按新名单重拉，
        // 不能把已删除的源/仓库又显示回来
        NSArray<NSString *> *repos = ABStore.shared.localRepos;
        NSArray<NSString *> *feeds = ABStore.shared.localFeeds;
        NSArray<NSString *> *curated = [weakSelf curatedKeys];
        if (weakSelf.lastLocalRepos && weakSelf.lastLocalFeeds &&
            (![repos isEqualToArray:weakSelf.lastLocalRepos] ||
             ![feeds isEqualToArray:weakSelf.lastLocalFeeds] ||
             ![curated isEqualToArray:weakSelf.lastCuratedKeys ?: @[]])) {
            weakSelf.lastLocalRepos = repos;
            weakSelf.lastLocalFeeds = feeds;
            weakSelf.lastCuratedKeys = curated;
            [ABLocalSource invalidateCache];
            [weakSelf reloadData];
            return;
        }
        // 数据时间：缓存时间即上次全部成功时间；Fresh 为本次拉取完成时间，
        // 全部成功才推进 lastFullSuccessDate（回前台自动刷门槛）
        if (dataDate) weakSelf.lastDataDate = dataDate;
        if (state == ABLocalSourceFetchStateCached) {
            if (dataDate) weakSelf.lastFullSuccessDate = dataDate;
        } else if (state == ABLocalSourceFetchStateFresh &&
                   failures.count == 0 && !error && dataDate) {
            weakSelf.lastFullSuccessDate = dataDate;
        }
        [weakSelf updateUpdatedLabel];
        if (state == ABLocalSourceFetchStateRevalidateFailed) {
            // 后台刷新全部失败：保留现有列表/胶囊/滚动/搜索词，不清空不 toast；
            // 本来就没数据时才落到加载失败空状态（可点重试）
            if (weakSelf.mySourceApps.count == 0 &&
                weakSelf.subscribedApps.count == 0) {
                weakSelf.loadError = error;
                [weakSelf updateEmptyState];
            }
            return;
        }
        if (state == ABLocalSourceFetchStateFresh && !changed &&
            weakSelf.hasLoadedOnce) {
            // 后台刷新成功但数据无变化：只更新数据时间，不重载列表，
            // 滚动位置/胶囊/搜索词原样不动
            if (failures.count == 0) weakSelf.loadError = nil;
            weakSelf.hasLoadedOnce = YES;
            [weakSelf updateEmptyState];
            if (failures.count > 0 && shouldToast) {
                [ABToast show:[ABBrowseViewController failureSummary:failures]
                       inView:weakSelf.view];
            }
            return;
        }
        // 平滑更新：记录当前滚动位置，应用新数据后恢复（内容变短时钳制）
        CGPoint scrollOffset = weakSelf.tableView.contentOffset;
        NSUInteger newFeedAppCount = 0;
        for (ABFeedGroup *group in feedGroups) newFeedAppCount += group.apps.count;
        BOOL hasOldData = weakSelf.mySourceApps.count > 0 ||
                          weakSelf.subscribedApps.count > 0 ||
                          weakSelf.feedGroups.count > 0;
        BOOL allFailed = error != nil ||
            (failures.count > 0 && repoApps.count == 0 && newFeedAppCount == 0);
        if (allFailed && hasOldData) {
            // 全失败：保留旧列表/胶囊标签/选中源/滚动位置，只 toast，不重载表格。
            // 例外：用户刚删掉的仓库/源要从旧列表剔除，不能把已删的显示回来。
            NSSet<NSString *> *currentFeeds = [NSSet setWithArray:feeds];
            NSSet<NSString *> *currentRepos = [NSSet setWithArray:repos];
            NSArray<ABFeedGroup *> *keptGroups =
                [weakSelf.feedGroups filteredArrayUsingPredicate:
                    [NSPredicate predicateWithBlock:
                        ^BOOL(ABFeedGroup *group, NSDictionary *bindings) {
                            return [currentFeeds containsObject:group.url];
                        }]];
            NSArray<ABSourceApp *> *keptSelfApps =
                [weakSelf.mySourceApps filteredArrayUsingPredicate:
                    [NSPredicate predicateWithBlock:
                        ^BOOL(ABSourceApp *app, NSDictionary *bindings) {
                            NSString *source = app.sourceURL ?: @"";
                            NSRange range = [source rangeOfString:@"github.com/"];
                            if (range.location == NSNotFound) return YES;
                            NSString *repo = [[source substringFromIndex:
                                range.location + range.length]
                                componentsSeparatedByString:@"?"].firstObject;
                            repo = [repo stringByTrimmingCharactersInSet:
                                [NSCharacterSet characterSetWithCharactersInString:@"/"]];
                            NSArray *parts = [repo componentsSeparatedByString:@"/"];
                            if (parts.count < 2) return YES;
                            return [currentRepos containsObject:
                                [NSString stringWithFormat:@"%@/%@", parts[0], parts[1]]];
                        }]];
            if (keptGroups.count != weakSelf.feedGroups.count ||
                keptSelfApps.count != weakSelf.mySourceApps.count) {
                weakSelf.feedGroups = keptGroups;
                weakSelf.mySourceApps = keptSelfApps;
                NSMutableArray *feedApps = [NSMutableArray array];
                for (ABFeedGroup *group in keptGroups)
                    [feedApps addObjectsFromArray:group.apps];
                weakSelf.subscribedApps = feedApps;
                [weakSelf rebuildScopeButtons];
                [weakSelf applyFilterAndSort];
                [weakSelf updateEmptyState];
            }
            if (shouldToast) {
                if (failures.count > 0) {
                    [ABToast show:[NSString stringWithFormat:@"刷新失败，%@，已保留原列表",
                                   [ABBrowseViewController failureSummary:failures]]
                           inView:weakSelf.view];
                } else if (error) {
                    [ABToast showError:error inView:weakSelf.view];
                }
            }
            return;
        }
        if (failures.count > 0) {
            // 部分失败：失败的仓库/源保留旧应用与旧源名，不让标签消失或变空
            NSMutableSet<NSString *> *failedRepos = [NSMutableSet set];
            NSMutableSet<NSString *> *failedFeeds = [NSMutableSet set];
            for (NSString *failure in failures) {
                NSString *name = [[failure componentsSeparatedByString:@"："].firstObject
                    stringByTrimmingCharactersInSet:
                        NSCharacterSet.whitespaceCharacterSet];
                if ([name hasPrefix:@"仓库 "])
                    [failedRepos addObject:[name substringFromIndex:@"仓库 ".length]];
                else if ([name hasPrefix:@"订阅源 "])
                    [failedFeeds addObject:[name substringFromIndex:@"订阅源 ".length]];
            }
            NSMutableArray *mergedRepoApps = [repoApps mutableCopy];
            for (ABSourceApp *oldApp in weakSelf.mySourceApps) {
                NSString *source = oldApp.sourceURL ?: @"";
                NSRange range = [source rangeOfString:@"github.com/"];
                if (range.location == NSNotFound) continue;
                NSString *repo = [[source substringFromIndex:range.location + range.length]
                    componentsSeparatedByString:@"?"].firstObject;
                repo = [repo stringByTrimmingCharactersInSet:
                    [NSCharacterSet characterSetWithCharactersInString:@"/"]];
                NSArray *parts = [repo componentsSeparatedByString:@"/"];
                if (parts.count < 2) continue;
                repo = [NSString stringWithFormat:@"%@/%@", parts[0], parts[1]];
                if (![failedRepos containsObject:repo]) continue;
                BOOL present = NO;
                for (ABSourceApp *app in mergedRepoApps) {
                    if ([app.sourceURL isEqualToString:oldApp.sourceURL]) present = YES;
                }
                if (!present) [mergedRepoApps addObject:oldApp];
            }
            repoApps = mergedRepoApps;
            NSMutableArray *mergedGroups = [NSMutableArray array];
            for (ABFeedGroup *__strong group in feedGroups) {
                if (group.apps.count == 0 && [failedFeeds containsObject:group.url]) {
                    for (ABFeedGroup *oldGroup in weakSelf.feedGroups) {
                        if ([oldGroup.url isEqualToString:group.url] &&
                            oldGroup.apps.count > 0) {
                            group = oldGroup;
                            break;
                        }
                    }
                }
                [mergedGroups addObject:group];
            }
            feedGroups = mergedGroups;
        }
        // 空壳过滤只在这一处赋值时做：mySourceApps/subscribedApps/feedGroups 存的恒为
        // 有版本的应用，下游全部去重、最近更新、标签计数都不会出现空壳；
        // 上面的全失败/部分失败保留旧数据逻辑用的是过滤前的新数据与已过滤的
        // 旧数据（旧数据也经此赋值），行为不变。分组复制后过滤，不污染缓存。
        weakSelf.mySourceApps = ABAppsWithVersions(repoApps ?: @[]);
        weakSelf.feedGroups = ABFeedGroupsWithVersions(feedGroups ?: @[]);
        NSMutableArray *feedApps = [NSMutableArray array];
        for (ABFeedGroup *group in weakSelf.feedGroups)
            [feedApps addObjectsFromArray:group.apps];
        weakSelf.subscribedApps = feedApps;
        [weakSelf rebuildScopeButtons];
        weakSelf.loadError = (error && weakSelf.mySourceApps.count == 0 &&
                              feedApps.count == 0) ? error : nil;
        // 选中胶囊由 scope/selectedFeedURL 保留（rebuildScopeButtons 只在
        // 源已不存在时回落「全部」），搜索词不触碰；滚动位置恢复到更新前
        [weakSelf applyFilterAndSort];
        [weakSelf updateEmptyState];
        if (isFinal) [weakSelf updateMonitorBadge];
        if (hadLoadedAtStart || state == ABLocalSourceFetchStateCached) {
            CGFloat maxOffsetY = MAX(-weakSelf.tableView.adjustedContentInset.top,
                weakSelf.tableView.contentSize.height -
                weakSelf.tableView.bounds.size.height +
                weakSelf.tableView.adjustedContentInset.bottom);
            CGFloat offsetY = MIN(MAX(scrollOffset.y,
                -weakSelf.tableView.adjustedContentInset.top), maxOffsetY);
            if (fabs(offsetY - weakSelf.tableView.contentOffset.y) > 0.5)
                [weakSelf.tableView setContentOffset:
                    CGPointMake(scrollOffset.x, offsetY) animated:NO];
        }
        weakSelf.hasLoadedOnce = YES; // 缓存先行展示也算已加载，final 无变化可跳过重载
        if (!shouldToast) return;
        if (failures.count > 0) {
            [ABToast show:[ABBrowseViewController failureSummary:failures]
                   inView:weakSelf.view];
        } else if (error && !weakSelf.loadError) {
            [ABToast showError:error inView:weakSelf.view];
        }
    }];
}

/// 「更新于」行切进度态：文案「正在更新 x/y」+ 右侧进度条
- (void)showUpdateProgressCompleted:(NSInteger)completed total:(NSInteger)total {
    self.showingUpdateProgress = YES;
    self.updatedLabel.text = total > 0
        ? [NSString stringWithFormat:@"正在更新 %ld/%ld",
              (long)completed, (long)total]
        : @"正在更新…";
    self.updateProgressView.hidden = NO;
    [self.updateProgressView
        setProgress:total > 0 ? (float)completed / (float)total : 0
           animated:total > 0];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    [ABPullRefreshGate trackScrollView:scrollView];
}

- (void)pullToRefresh {
    // 未拉满 110pt 先挂起不收菊花，松手时由 endDragging 判定
    if (![ABPullRefreshGate shouldTriggerNowForScrollView:self.tableView])
        return;
    [self doPullRefresh];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                  willDecelerate:(BOOL)decelerate {
    if ([ABPullRefreshGate endDraggingShouldTriggerForScrollView:scrollView]) {
        [self doPullRefresh];
    } else if (self.refreshControl.isRefreshing) {
        [self.refreshControl endRefreshing];
    }
}

- (void)doPullRefresh {
    // 不清缓存：force 拉取先行回调缓存保持列表可操作，进度文案照常，
    // final 平滑更新；失败保留旧列表与缓存。
    [self reloadDataForce:YES];
}

- (void)forceRefresh {
    [self reloadDataForce:YES];
}

- (void)presentRecommendedSources {
    ABRecommendedSourcesViewController *picker = [ABRecommendedSourcesViewController new];
    __weak typeof(self) weakSelf = self;
    picker.onSubscribed = ^{ [weakSelf reloadData]; };
    UINavigationController *nav = [[UINavigationController alloc]
        initWithRootViewController:picker];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)updateEmptyState {
    if ([self showingSearchHistory]) {
        self.tableView.backgroundView = nil;
        return;
    }
    if (self.visibleApps.count > 0 || [self discoveryRowCount] > 0) {
        self.tableView.backgroundView = nil;
        return;
    }
    ABEmptyView *empty;
    __weak typeof(self) weakSelf = self;
    BOOL searching = self.searchController.searchBar.text.length > 0;
    if (searching) {
        empty = [[ABEmptyView alloc] initWithSymbol:@"magnifyingglass"
            title:@"全部源中没有匹配的应用"
            message:@"已在全部源中搜索，换个关键词试试。" actionTitle:@"清除搜索"];
        empty.actionHandler = ^{
            weakSelf.searchController.searchBar.text = @"";
            weakSelf.searchController.active = NO;
            [weakSelf applyFilterAndSort];
            [weakSelf updateEmptyState];
        };
    } else if (self.loading && self.mySourceApps.count == 0 && self.subscribedApps.count == 0) {
        empty = [[ABEmptyView alloc] initWithSymbol:@"hourglass"
            title:@"正在加载" message:@"正在读取我的源和订阅的源…" actionTitle:nil];
    } else if (self.loadError) {
        empty = [[ABEmptyView alloc] initWithSymbol:@"wifi.exclamationmark"
            title:@"加载失败" message:self.loadError.localizedDescription
            actionTitle:@"重试"];
        empty.actionHandler = ^{ [weakSelf forceRefresh]; };
    } else if (self.scope == ABStoreScopeUpdates) {
        empty = [[ABEmptyView alloc] initWithSymbol:
            @"arrow.triangle.2.circlepath"
            title:@"没有可更新的应用"
            message:@"监控的应用有新版本时会出现在这里。"
            actionTitle:@"查看全部"];
        empty.actionHandler = ^{
            weakSelf.scope = ABStoreScopeAll;
            [weakSelf rebuildScopeButtons];
            [weakSelf applyFilterAndSort];
            [weakSelf updateEmptyState];
        };
    } else if (self.scope == ABStoreScopeFavorites) {
        empty = [[ABEmptyView alloc] initWithSymbol:@"star"
            title:@"还没有收藏"
            message:@"长按应用或在详情右上角点星标收藏。"
            actionTitle:@"查看全部"];
        empty.actionHandler = ^{
            weakSelf.scope = ABStoreScopeAll;
            [weakSelf rebuildScopeButtons];
            [weakSelf applyFilterAndSort];
            [weakSelf updateEmptyState];
        };
    } else if (self.scope == ABStoreScopeFeed) {
        ABFeedGroup *group = [self selectedFeedGroup];
        empty = [[ABEmptyView alloc] initWithSymbol:@"link"
            title:[NSString stringWithFormat:@"%@ 还没有应用", group.displayName ?: @"这个源"]
            message:@"这个源暂时没有可用的应用，或上次拉取失败，下拉刷新试试。"
            actionTitle:@"选择推荐源"];
        empty.actionHandler = ^{ [weakSelf presentRecommendedSources]; };
    } else if (self.scope == ABStoreScopeMySource) {
        empty = [[ABEmptyView alloc] initWithSymbol:@"chevron.left.forwardslash.chevron.right"
            title:@"你的源还是空的"
            message:@"到「源管理」页添加 GitHub 仓库，造你的第一个源；造好后可直接发布到自己的仓库分享。"
            actionTitle:@"选择推荐源"];
        empty.actionHandler = ^{ [weakSelf presentRecommendedSources]; };
    } else {
        empty = [[ABEmptyView alloc] initWithSymbol:@"bag"
            title:@"商店还是空的"
            message:@"订阅推荐源开始逛，或到「源管理」页添加仓库造你自己的源。"
            actionTitle:@"选择推荐源"];
        empty.actionHandler = ^{ [weakSelf presentRecommendedSources]; };
    }
    self.tableView.backgroundView = empty;
}

#pragma mark - Filter & sort

- (BOOL)isSearching {
    return [self.searchController.searchBar.text
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0;
}

/// 重建来源映射：对象->具体来源名（行/卡片/详情标注），
/// 去重键->全部源名（搜索按源名匹配时，去重落选的源也能命中）。
- (void)rebuildSourceMaps {
    NSMutableDictionary<NSValue *, NSString *> *byApp = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *byKey =
        [NSMutableDictionary dictionary];
    void (^add)(ABSourceApp *, NSString *, NSArray<NSString *> *) =
        ^(ABSourceApp *app, NSString *displayName, NSArray<NSString *> *searchNames) {
            byApp[[NSValue valueWithPointer:(__bridge void *)app]] = displayName;
            NSString *key = ABAppDedupKey(app);
            NSMutableSet<NSString *> *names = byKey[key];
            if (!names) {
                names = [NSMutableSet set];
                byKey[key] = names;
            }
            [names addObjectsFromArray:searchNames];
        };
    for (ABSourceApp *app in self.mySourceApps) {
        if (app.isCurated && app.curatedFeedName.length > 0) {
            // 精选应用标注原源显示名（备注优先），搜索备注/原名都认
            NSString *curatedName = [ABStore.shared
                displayNameForFeed:app.curatedFeedURL
                      originalName:app.curatedFeedName];
            add(app, curatedName,
                @[@"我的源", curatedName, app.curatedFeedName, @"精选自其他源"]);
        } else {
            add(app, @"我的源", @[@"我的源"]);
        }
    }
    for (ABFeedGroup *group in self.feedGroups) {
        NSString *name = group.displayName.length > 0 ? group.displayName
                                                      : @"订阅的源";
        // 搜索备注与原名都认
        NSMutableArray *searchNames = [NSMutableArray arrayWithObjects:
            name, @"订阅的源", nil];
        if (group.name.length > 0 && ![group.name isEqualToString:name])
            [searchNames addObject:group.name];
        if (group.url.length > 0) [searchNames addObject:group.url];
        for (ABSourceApp *app in group.apps) add(app, name, searchNames);
    }
    self.sourceNameByApp = byApp;
    self.sourceNamesByDedupKey = byKey;
}

- (nullable NSString *)sourceDisplayNameForApp:(ABSourceApp *)app {
    return self.sourceNameByApp[[NSValue valueWithPointer:(__bridge void *)app]]
        ?: [ABAppPresentation genericOriginTextForApp:app];
}

/// 单个搜索词是否命中：名称/副标题/开发者/类别/源名/Bundle ID 任一包含即可
- (BOOL)app:(ABSourceApp *)app matchesToken:(NSString *)token {
    NSMutableArray<NSString *> *fields = [NSMutableArray array];
    for (NSString *field in @[app.name ?: @"", app.subtitle ?: @"",
                              [ABAppPresentation displaySubtitleForApp:app] ?: @"",
                              app.developerName ?: @"", app.category ?: @"",
                              app.bundleIdentifier ?: @"", app.sourceURL ?: @""]) {
        if (field.length > 0) [fields addObject:field];
    }
    NSSet<NSString *> *sourceNames =
        self.sourceNamesByDedupKey[ABAppDedupKey(app)];
    if (sourceNames) [fields addObjectsFromArray:sourceNames.allObjects];
    for (NSString *field in fields) {
        if ([field localizedCaseInsensitiveContainsString:token]) return YES;
    }
    return NO;
}

#pragma mark - 搜索历史

- (NSArray<NSString *> *)searchHistory {
    NSArray *stored = [NSUserDefaults.standardUserDefaults
        arrayForKey:@"ab.searchHistory"];
    NSMutableArray *result = [NSMutableArray array];
    for (id term in stored ?: @[])
        if ([term isKindOfClass:NSString.class] && [term length] > 0)
            [result addObject:term];
    return result;
}

/// 记录搜索词：去重前置、上限 10 条。点键盘搜索或点中结果时记录，
/// 不记录打字中间态。
- (void)recordSearchHistory {
    NSString *term = [self.searchController.searchBar.text
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (term.length < 2) return;
    NSMutableArray *history = [[self searchHistory] mutableCopy];
    [history removeObject:term];
    [history insertObject:term atIndex:0];
    if (history.count > 10)
        [history removeObjectsInRange:NSMakeRange(10, history.count - 10)];
    [NSUserDefaults.standardUserDefaults setObject:history
        forKey:@"ab.searchHistory"];
}

- (BOOL)showingSearchHistory {
    return self.searchController.isActive && !self.searchCancelled &&
        ![self isSearching] && [self searchHistory].count > 0;
}

- (void)searchBarTextDidBeginEditing:(UISearchBar *)searchBar {
    self.searchCancelled = NO;
    [self.tableView reloadData];
    [self updateEmptyState];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    self.searchCancelled = YES;
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [self recordSearchHistory];
    [searchBar resignFirstResponder]; // 键盘收起，结果完整露出
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self.searchDebounceTimer invalidate];
    self.searchDebounceTimer = nil;
    if (![self isSearching]) {
        // 清空/取消搜索立即恢复当前标签，不等防抖；外部搜索一并取消
        [self.discoveryTimer invalidate];
        self.discoveryTimer = nil;
        self.discoveryToken++;
        self.discoveryLoading = NO;
        self.discoveryItems = @[];
        self.discoveryMessage = nil;
        self.discoveryQuery = nil;
        [self applyFilterAndSort];
        [self updateEmptyState];
        return;
    }
    [self scheduleDiscoverySearch];
    // 输入防抖约 200ms：连续打字只在停顿后过滤一次
    __weak typeof(self) weakSelf = self;
    self.searchDebounceTimer = [NSTimer
        scheduledTimerWithTimeInterval:0.2 repeats:NO
        block:^(NSTimer *timer) {
            weakSelf.searchDebounceTimer = nil;
            [weakSelf applyFilterAndSort];
            [weakSelf updateEmptyState];
        }];
}

/// GitHub 外部搜索：停顿 0.8 秒才发（搜索 API 额度紧），
/// 至少 2 个字符；结果只含验证过带 IPA 的项目
- (void)scheduleDiscoverySearch {
    [self.discoveryTimer invalidate];
    NSString *query = [self.searchController.searchBar.text
        stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (query.length < 2) {
        self.discoveryItems = @[];
        self.discoveryMessage = nil;
        self.discoveryLoading = NO;
        self.discoveryQuery = nil;
        return;
    }
    if ([query isEqualToString:self.discoveryQuery] &&
        (self.discoveryLoading || self.discoveryItems.count > 0 ||
         self.discoveryMessage.length > 0)) return;
    // 换了关键词：旧外部结果先清掉，不与新词混显
    self.discoveryItems = @[];
    self.discoveryMessage = nil;
    self.discoveryQuery = nil;
    self.discoveryLoading = NO;
    __weak typeof(self) weakSelf = self;
    self.discoveryTimer = [NSTimer scheduledTimerWithTimeInterval:0.8
        repeats:NO block:^(NSTimer *timer) {
            weakSelf.discoveryTimer = nil;
            [weakSelf runDiscoverySearch:query];
        }];
}

- (void)runDiscoverySearch:(NSString *)query {
    NSUInteger token = ++self.discoveryToken;
    self.discoveryQuery = query;
    self.discoveryLoading = YES;
    self.discoveryMessage = nil;
    [self.tableView reloadData];
    [self updateEmptyState];
    __weak typeof(self) weakSelf = self;
    [ABDiscovery searchGitHub:query
        completion:^(NSArray<NSDictionary *> *items, NSString *errorMessage) {
            if (token != weakSelf.discoveryToken) return;
            weakSelf.discoveryLoading = NO;
            weakSelf.discoveryItems = items;
            weakSelf.discoveryMessage = errorMessage;
            if ([weakSelf isSearching]) {
                [weakSelf.tableView reloadData];
                [weakSelf updateEmptyState];
            }
        }];
}

/// 外部分区行数：标题行 + 状态/结果行（搜索时才有）
- (NSInteger)discoveryRowCount {
    if (![self isSearching]) return 0;
    if (self.discoveryLoading) return 2;
    if (self.discoveryMessage.length > 0) return 2;
    if (self.discoveryItems.count > 0)
        return 1 + (NSInteger)self.discoveryItems.count;
    // 已搜过且无结果也给一行说明，避免用户以为没搜外部
    if (self.discoveryQuery.length > 0) return 2;
    return 0;
}

- (void)applyFilterAndSort {
    [self rebuildSourceMaps];
    NSArray<ABSourceApp *> *scopeApps;
    switch (self.scope) {
        case ABStoreScopeUpdates: scopeApps = [self updatableApps]; break;
        case ABStoreScopeFavorites: scopeApps = [self favoriteApps]; break;
        case ABStoreScopeMySource: scopeApps = self.mySourceApps; break;
        case ABStoreScopeFeed: scopeApps = [self selectedFeedGroup].apps ?: @[]; break;
        default: scopeApps = [self allApps]; break;
    }
    // 最近更新：当前视图应用总数 ≤8 时整区隐藏（列表本身已够短）；
    // 只收 30 天内已发生的更新（未来日期不算最近更新），最多 8 张卡。
    // 可更新/收藏是筛选视图，不混最近更新卡片
    if (scopeApps.count <= 8 || self.scope == ABStoreScopeUpdates ||
        self.scope == ABStoreScopeFavorites) {
        self.recentApps = @[];
    } else {
        NSDate *now = NSDate.date;
        NSDate *cutoff = [now dateByAddingTimeInterval:-30 * 86400];
        NSArray<ABSourceApp *> *recent = [scopeApps filteredArrayUsingPredicate:
            [NSPredicate predicateWithBlock:
                ^BOOL(ABSourceApp *app, NSDictionary *bindings) {
                    NSDate *date = app.latestVersion.date;
                    return date && [date compare:cutoff] != NSOrderedAscending &&
                           [date compare:now] != NSOrderedDescending;
                }]];
        recent = [recent sortedArrayUsingComparator:
            ^NSComparisonResult(ABSourceApp *a, ABSourceApp *b) {
                return [b.latestVersion.date compare:a.latestVersion.date];
            }];
        self.recentApps = [recent subarrayWithRange:
            NSMakeRange(0, MIN((NSUInteger)8, recent.count))];
    }
    NSArray<ABSourceApp *> *apps = scopeApps;
    if ([self isSearching]) {
        // 搜索跨全部源（我的源+全部订阅的源去重后），不只当前标签；
        // 多词分词 AND：每个词都要命中（可分别命中不同字段）。
        NSArray<NSString *> *tokens = [self.searchController.searchBar.text
            componentsSeparatedByCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSMutableArray<NSString *> *words = [NSMutableArray array];
        for (NSString *token in tokens) {
            if (token.length > 0) [words addObject:token];
        }
        __weak typeof(self) weakSelf = self;
        apps = [[self allApps] filteredArrayUsingPredicate:
            [NSPredicate predicateWithBlock:
                ^BOOL(ABSourceApp *app, NSDictionary *bindings) {
                    for (NSString *word in words) {
                        if (![weakSelf app:app matchesToken:word]) return NO;
                    }
                    return YES;
                }]];
    }
    switch (self.sortMode) {
        case ABSortModeRecent:
            apps = [apps sortedArrayUsingComparator:^NSComparisonResult(ABSourceApp *a, ABSourceApp *b) {
                // 未来日期不排最前（还没更新），按无日期处理；同日按名称
                NSDate *now = NSDate.date;
                NSDate *dateA = a.latestVersion.date;
                NSDate *dateB = b.latestVersion.date;
                if ([dateA compare:now] == NSOrderedDescending) dateA = nil;
                if ([dateB compare:now] == NSOrderedDescending) dateB = nil;
                NSComparisonResult result =
                    [(dateB ?: NSDate.distantPast) compare:(dateA ?: NSDate.distantPast)];
                return result != NSOrderedSame ? result
                    : [a.name localizedStandardCompare:b.name];
            }];
            break;
        case ABSortModeName:
            apps = [apps sortedArrayUsingComparator:^NSComparisonResult(ABSourceApp *a, ABSourceApp *b) {
                return [a.name localizedStandardCompare:b.name];
            }];
            break;
        case ABSortModeSize:
            apps = [apps sortedArrayUsingComparator:^NSComparisonResult(ABSourceApp *a, ABSourceApp *b) {
                if (a.latestVersion.size != b.latestVersion.size) {
                    return a.latestVersion.size > b.latestVersion.size
                        ? NSOrderedAscending : NSOrderedDescending;
                }
                return [a.name localizedStandardCompare:b.name];
            }];
            break;
        case ABSortModeDefault:
            break;
    }
    self.visibleApps = apps;
    [self.tableView reloadData];
}

#pragma mark - Table

- (BOOL)showsRecent {
    return self.recentApps.count > 0 && ![self isSearching];
}

- (NSInteger)appRowOffset {
    return ([self showsRecent] ? 1 : 0) + (self.visibleApps.count > 0 ? 1 : 0);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

// 无分区头（不吸顶）：胶囊在 tableHeaderView、最近更新与分区标题都是普通行，
// 全部随内容滚动。

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (self.isViewLoaded &&
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory]) {
        [self updateScopeHeaderView]; // 胶囊区高度按新字号重算
        [self.tableView reloadData]; // 卡片尺寸按新字号重算
    }
    if (self.isViewLoaded &&
        previousTraitCollection.userInterfaceStyle !=
            self.traitCollection.userInterfaceStyle) {
        [self updateNavButtons]; // 监控按钮图符号色随深浅色重绘
    }
}

- (void)tableView:(UITableView *)tableView
  willDisplayCell:(UITableViewCell *)cell
forRowAtIndexPath:(NSIndexPath *)indexPath {
    // 单层背景：行透明、页面背景透出，不叠 cell+contentView 两层同色底
    // （最近更新卡片自身的 secondary 背景不受影响）
    if ([cell isKindOfClass:ABRecentRowCell.class]) return;
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if ([self showingSearchHistory])
        return 1 + (NSInteger)[self searchHistory].count + 1;
    return [self appRowOffset] + (NSInteger)self.visibleApps.count +
        [self discoveryRowCount];
}

/// 搜索历史行：0 标题 / 中间历史词 / 末行清除
- (UITableViewCell *)searchHistoryCellForRow:(NSInteger)row {
    NSArray<NSString *> *history = [self searchHistory];
    UITableViewCell *cell = [UITableViewCell new];
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
    if (row == 0) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
        UILabel *title = [UILabel new];
        title.text = @"最近搜索";
        title.font = ABScaledFont(UIFontTextStyleTitle3, 20, UIFontWeightBold);
        title.adjustsFontForContentSizeCategory = YES;
        title.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:title];
        [NSLayoutConstraint activateConstraints:@[
            [title.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [title.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [title.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:16],
            [title.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-6],
        ]];
        return cell;
    }
    BOOL clearRow = row == (NSInteger)history.count + 1;
    UIListContentConfiguration *content =
        [UIListContentConfiguration cellConfiguration];
    content.text = clearRow ? @"清除搜索历史" : history[row - 1];
    content.textProperties.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    content.textProperties.color = clearRow
        ? ABTheme.statusErrorColor : UIColor.labelColor;
    content.image = [UIImage systemImageNamed:
        clearRow ? @"trash" : @"clock.arrow.circlepath"];
    content.imageProperties.tintColor = ABTheme.secondaryTextColor;
    content.directionalLayoutMargins =
        NSDirectionalEdgeInsetsMake(10, 16, 10, 16);
    cell.contentConfiguration = content;
    cell.separatorInset = UIEdgeInsetsMake(0, 58, 0, 0);
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    __weak typeof(self) weakSelf = self;
    if ([self showingSearchHistory])
        return [self searchHistoryCellForRow:indexPath.row];
    if ([self showsRecent] && indexPath.row == 0) {
        ABRecentRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"recent"
                                                                forIndexPath:indexPath];
        cell.onSelect = ^(ABSourceApp *app) {
            [weakSelf pushDetailForApp:app];
        };
        cell.onGet = ^(ABSourceApp *app) {
            [weakSelf presentGetActionsForApp:app];
        };
        // 「全部」视图卡片标具体来源名；我的源视图只给精选应用标原源名
        BOOL showOrigin = self.scope == ABStoreScopeAll ||
            self.scope == ABStoreScopeUpdates ||
            self.scope == ABStoreScopeFavorites;
        BOOL myScope = self.scope == ABStoreScopeMySource;
        cell.originTextForApp = ^NSString *(ABSourceApp *app) {
            if (showOrigin) return [weakSelf sourceDisplayNameForApp:app];
            if (myScope && app.isCurated)
                return [weakSelf sourceDisplayNameForApp:app];
            return nil;
        };
        cell.contextMenuForApp = ^UIMenu *(ABSourceApp *app) {
            return [weakSelf contextMenuForApp:app];
        };
        cell.apps = self.recentApps; // 回调都设好后再触发卡片刷新
        return cell;
    }
    if (indexPath.row == [self appRowOffset] - 1 && self.visibleApps.count > 0) {
        UITableViewCell *cell = [UITableViewCell new];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.backgroundColor = UIColor.clearColor;
        cell.contentView.backgroundColor = UIColor.clearColor;
        cell.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
        UILabel *title = [UILabel new];
        // 搜索时明示范围：跨全部源，不只当前标签
        title.text = [self isSearching]
            ? [NSString stringWithFormat:@"全部源中搜索 · %lu",
               (unsigned long)self.visibleApps.count]
            : self.scope == ABStoreScopeUpdates
                ? [NSString stringWithFormat:@"可更新 · %lu",
                      (unsigned long)self.visibleApps.count]
            : self.scope == ABStoreScopeFavorites ? @"收藏"
            : self.scope == ABStoreScopeMySource ? @"我的源"
            : self.scope == ABStoreScopeFeed ? ([self selectedFeedGroup].displayName ?: @"订阅的源")
            : @"全部应用";
        title.font = ABScaledFont(UIFontTextStyleTitle3, 20, UIFontWeightBold);
        title.adjustsFontForContentSizeCategory = YES;
        title.numberOfLines = 0; // 长源名换行，不截断
        title.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:title];
        [NSLayoutConstraint activateConstraints:@[
            [title.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [title.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [title.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:16],
            [title.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-6],
        ]];
        return cell;
    }
    NSInteger discoveryIndex = indexPath.row - [self appRowOffset] -
        (NSInteger)self.visibleApps.count;
    if (discoveryIndex >= 0 && [self discoveryRowCount] > 0) {
        return [self discoveryCellForRow:discoveryIndex];
    }
    ABAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app"
                                                      forIndexPath:indexPath];
    NSInteger appIndex = indexPath.row - [self appRowOffset];
    if (appIndex < 0 || appIndex >= (NSInteger)self.visibleApps.count)
        return cell;
    ABSourceApp *app = self.visibleApps[appIndex];
    // 「全部」/搜索标具体来源；我的源视图只给精选应用标原源名，
    // 仓库应用不重复标；订阅源单源视图不标
    BOOL showOrigin = self.scope == ABStoreScopeAll ||
        self.scope == ABStoreScopeUpdates ||
        self.scope == ABStoreScopeFavorites || [self isSearching] ||
        (self.scope == ABStoreScopeMySource && app.isCurated);
    [cell configureWithApp:app
                originText:showOrigin ? [self sourceDisplayNameForApp:app] : nil];
    cell.onGet = ^{ [weakSelf presentGetActionsForApp:app]; };
    return cell;
}


/// 「GitHub 上发现」分区行：0=标题，其余状态行或结果行
- (UITableViewCell *)discoveryCellForRow:(NSInteger)row {
    if (row == 0) {
        UITableViewCell *cell = [UITableViewCell new];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.backgroundColor = UIColor.clearColor;
        cell.contentView.backgroundColor = UIColor.clearColor;
        cell.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
        UILabel *title = [UILabel new];
        title.text = @"GitHub 上发现";
        title.font = ABScaledFont(UIFontTextStyleTitle3, 20, UIFontWeightBold);
        title.adjustsFontForContentSizeCategory = YES;
        title.numberOfLines = 0;
        title.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *note = [UILabel new];
        note.text = @"只显示验证过带 IPA 的项目";
        note.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        note.textColor = ABTheme.secondaryTextColor;
        note.adjustsFontForContentSizeCategory = YES;
        note.numberOfLines = 0;
        note.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:title];
        [cell.contentView addSubview:note];
        [NSLayoutConstraint activateConstraints:@[
            [title.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [title.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [title.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:20],
            [note.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [note.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [note.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:2],
            [note.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-6],
        ]];
        return cell;
    }
    if (self.discoveryLoading || self.discoveryMessage.length > 0 ||
        self.discoveryItems.count == 0) {
        UITableViewCell *cell = [UITableViewCell new];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.backgroundColor = UIColor.clearColor;
        cell.contentView.backgroundColor = UIColor.clearColor;
        cell.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
        UIListContentConfiguration *content =
            [UIListContentConfiguration cellConfiguration];
        content.text = self.discoveryLoading ? @"正在 GitHub 搜索并验证 IPA…"
            : self.discoveryMessage.length > 0 ? self.discoveryMessage
            : @"GitHub 上没有找到带 IPA 的项目";
        content.textProperties.font =
            [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        content.textProperties.color = ABTheme.secondaryTextColor;
        content.directionalLayoutMargins =
            NSDirectionalEdgeInsetsMake(8, 16, 8, 16);
        cell.contentConfiguration = content;
        if (self.discoveryLoading) {
            UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
                initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [spinner startAnimating];
            cell.accessoryView = spinner;
        }
        return cell;
    }
    NSDictionary *item = self.discoveryItems[row - 1];
    UITableViewCell *cell = [UITableViewCell new];
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 76, 0, 0);
    ABIconView *icon = [ABIconView new];
    NSString *iconURL = item[@"iconURL"];
    [icon setIconURL:iconURL.length > 0 ? [NSURL URLWithString:iconURL] : nil
                name:item[@"name"] tintHex:nil];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *titleLabel = [UILabel new];
    titleLabel.text = item[@"name"];
    titleLabel.font = [[UIFontMetrics defaultMetrics]
        scaledFontForFont:[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.numberOfLines = 1;
    titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    NSMutableArray *metaParts = [NSMutableArray array];
    if ([item[@"stars"] integerValue] > 0)
        [metaParts addObject:[NSString stringWithFormat:@"★ %ld",
            (long)[item[@"stars"] integerValue]]];
    if ([item[@"language"] length] > 0) [metaParts addObject:item[@"language"]];
    if ([item[@"version"] length] > 0)
        [metaParts addObject:[@"v" stringByAppendingString:item[@"version"]]];
    if ([item[@"size"] longLongValue] > 0)
        [metaParts addObject:[ABTheme formatBytes:[item[@"size"] longLongValue]]];
    UILabel *subtitleLabel = [UILabel new];
    subtitleLabel.text = [item[@"desc"] length] > 0 ? item[@"desc"]
        : item[@"repo"];
    subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    subtitleLabel.textColor = ABTheme.secondaryTextColor;
    subtitleLabel.adjustsFontForContentSizeCategory = YES;
    subtitleLabel.numberOfLines = 2;
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *metaLabel = [UILabel new];
    metaLabel.text = [metaParts componentsJoinedByString:@" · "];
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
    BOOL joined = [ABDiscovery isRepoInMySource:item[@"repo"]];
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *config =
        [UIButtonConfiguration filledButtonConfiguration];
    config.title = joined ? @"已加入" : @"加入";
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.baseBackgroundColor = joined ? UIColor.secondarySystemFillColor
                                        : ABTheme.accentFilledBackgroundColor;
    config.baseForegroundColor = joined ? ABTheme.secondaryTextColor
                                        : UIColor.whiteColor;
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
    button.enabled = !joined;
    button.tag = row - 1;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [button setContentHuggingPriority:UILayoutPriorityRequired
                              forAxis:UILayoutConstraintAxisHorizontal];
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired
                                           forAxis:UILayoutConstraintAxisHorizontal];
    [button addTarget:self action:@selector(discoveryJoinTapped:)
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

- (void)discoveryJoinTapped:(UIButton *)button {
    if (button.tag < 0 || button.tag >= (NSInteger)self.discoveryItems.count)
        return;
    NSDictionary *item = self.discoveryItems[button.tag];
    if ([ABDiscovery addRepoToMySource:item[@"repo"]]) {
        [ABTheme successHaptic];
        [ABToast show:[NSString stringWithFormat:@"已加入我的源：%@",
            item[@"name"]] inView:self.view];
        self.lastLocalRepos = ABStore.shared.localRepos;
        [self.tableView reloadData];
    }
}

- (void)pushDetailForApp:(ABSourceApp *)app {
    ABAppDetailViewController *detail =
        [[ABAppDetailViewController alloc] initWithApp:app];
    detail.sourceName = [self sourceDisplayNameForApp:app];
    [self.navigationController pushViewController:detail animated:YES];
}

/// 获取菜单与卡片/详情共用 ABAppGetActions，不再各写一份
- (void)presentGetActionsForApp:(ABSourceApp *)app {
    [ABAppGetActions presentForApp:app
                           version:app.latestVersion
                fromViewController:self];
}

/// 长按菜单：获取动作（导入 LCSign/分享 IPA/复制链接/浏览器打开）
/// 与点「获取」同一组，另加复制来源仓库。
- (UIMenu *)contextMenuForApp:(ABSourceApp *)app {
    NSMutableArray<UIMenuElement *> *children = [NSMutableArray array];
    NSArray<UIAction *> *getActions = [ABAppGetActions
        contextMenuActionsForApp:app
                         version:app.latestVersion
              fromViewController:self];
    if (getActions.count > 0) {
        [children addObject:[UIMenu menuWithTitle:@""
                                            image:nil
                                       identifier:nil
                                          options:UIMenuOptionsDisplayInline
                                         children:getActions]];
    }
    __weak typeof(self) weakSelf = self;
    UIAction *curatedAction = [ABCuratedActions menuActionForApp:app
        fromViewController:self onChange:^{
            weakSelf.lastCuratedKeys = [weakSelf curatedKeys];
            [weakSelf reloadData];
        }];
    if (curatedAction) [children addObject:curatedAction];
    UIAction *favoriteAction = [ABFavorites menuActionForApp:app
        fromViewController:self onChange:^{
            [weakSelf refreshScopeFiltersIfNeeded];
        }];
    if (favoriteAction) [children addObject:favoriteAction];
    if (app.sourceURL.length > 0) {
        [children addObject:[UIAction actionWithTitle:@"复制来源仓库"
            image:[UIImage systemImageNamed:@"chevron.left.forwardslash.chevron.right"]
            identifier:nil
            handler:^(__kindof UIAction *action) {
                [weakSelf ab_copyText:app.sourceURL toast:@"来源仓库已复制"];
            }]];
    }
    return [UIMenu menuWithTitle:app.name children:children];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self showingSearchHistory]) {
        NSArray<NSString *> *history = [self searchHistory];
        if (indexPath.row == 0) return;
        if (indexPath.row == (NSInteger)history.count + 1) {
            [NSUserDefaults.standardUserDefaults
                removeObjectForKey:@"ab.searchHistory"];
            [self.tableView reloadData];
            [self updateEmptyState];
            return;
        }
        self.searchController.searchBar.text = history[indexPath.row - 1];
        [self.searchController.searchBar resignFirstResponder];
        [self updateSearchResultsForSearchController:self.searchController];
        return;
    }
    if ([self isSearching]) [self recordSearchHistory];
    NSInteger appIndex = indexPath.row - [self appRowOffset];
    if (appIndex >= 0 && appIndex < (NSInteger)self.visibleApps.count) {
        [self pushDetailForApp:self.visibleApps[appIndex]];
        return;
    }
    // 外部结果行点按看仓库
    NSInteger discoveryIndex = appIndex - (NSInteger)self.visibleApps.count;
    if (discoveryIndex >= 1 &&
        discoveryIndex - 1 < (NSInteger)self.discoveryItems.count &&
        !self.discoveryLoading) {
        NSDictionary *item = self.discoveryItems[discoveryIndex - 1];
        NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:
            @"https://github.com/%@", item[@"repo"]]];
        SFSafariViewController *safari =
            [[SFSafariViewController alloc] initWithURL:url];
        [self presentViewController:safari animated:YES completion:nil];
    }
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (![self showingSearchHistory] || indexPath.row == 0 ||
        indexPath.row > (NSInteger)[self searchHistory].count) return nil;
    __weak typeof(self) weakSelf = self;
    UIContextualAction *delete = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
        title:@"删除"
        handler:^(UIContextualAction *action, UIView *sourceView,
                  void (^completion)(BOOL)) {
            NSMutableArray *history = [[weakSelf searchHistory] mutableCopy];
            if (indexPath.row - 1 < (NSInteger)history.count)
                [history removeObjectAtIndex:indexPath.row - 1];
            [NSUserDefaults.standardUserDefaults setObject:history
                forKey:@"ab.searchHistory"];
            [weakSelf.tableView reloadData];
            [weakSelf updateEmptyState];
            completion(YES);
        }];
    UISwipeActionsConfiguration *swipeConfig =
            [UISwipeActionsConfiguration configurationWithActions:@[delete]];
        // 破坏性操作不全滑直接执行，避免误滑删除
        swipeConfig.performsFirstActionWithFullSwipe = NO;
        return swipeConfig;
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    if ([self showingSearchHistory]) return nil;
    NSInteger appIndex = indexPath.row - [self appRowOffset];
    // GitHub 发现行长按可屏蔽（与发现页同一屏蔽名单）
    NSInteger discoveryIndex = appIndex - (NSInteger)self.visibleApps.count;
    if (discoveryIndex >= 1 &&
        discoveryIndex - 1 < (NSInteger)self.discoveryItems.count &&
        !self.discoveryLoading) {
        NSDictionary *item = self.discoveryItems[discoveryIndex - 1];
        __weak typeof(self) weakSelf = self;
        return [UIContextMenuConfiguration configurationWithIdentifier:nil
            previewProvider:nil
            actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
                UIAction *block = [UIAction
                    actionWithTitle:@"屏蔽此项目"
                    image:[UIImage systemImageNamed:@"hand.raised"]
                    identifier:nil
                    handler:^(__kindof UIAction *action) {
                        [ABDiscovery blockRepo:item[@"repo"]];
                        NSMutableArray *items =
                            [weakSelf.discoveryItems mutableCopy];
                        [items removeObject:item];
                        weakSelf.discoveryItems = items;
                        [ABToast show:[NSString stringWithFormat:
                            @"已屏蔽：%@", item[@"name"] ?: item[@"repo"]]
                            inView:weakSelf.view];
                        [weakSelf.tableView reloadData];
                    }];
                block.attributes = UIMenuElementAttributesDestructive;
                return [UIMenu menuWithTitle:item[@"name"] ?: @""
                                    children:@[block]];
            }];
    }
    if (appIndex < 0 || appIndex >= (NSInteger)self.visibleApps.count)
        return nil;
    ABSourceApp *app = self.visibleApps[appIndex];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
            return [weakSelf contextMenuForApp:app];
        }];
}

@end
