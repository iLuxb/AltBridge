#import "ABTheme.h"
#import "ABImageLoader.h"

@implementation ABTheme

+ (BOOL)reduceMotion { return UIAccessibilityIsReduceMotionEnabled(); }

+ (void)crossfadeView:(UIView *)view changes:(void (^)(void))changes {
    if (!changes) return;
    if (!view || [self reduceMotion]) { changes(); return; }
    [UIView transitionWithView:view duration:0.2
        options:UIViewAnimationOptionTransitionCrossDissolve |
                UIViewAnimationOptionAllowUserInteraction
        animations:changes completion:nil];
}

+ (void)anchorPopover:(UIPopoverPresentationController *)popover sourceView:(UIView *)sourceView {
    if (!popover || !sourceView) return;
    popover.sourceView = sourceView;
    CGRect b = sourceView.bounds;
    popover.sourceRect = CGRectMake(CGRectGetMidX(b), CGRectGetMidY(b), 1, 1);
    popover.permittedArrowDirections = UIPopoverArrowDirectionAny;
}

+ (void)applyReadableWidthToTableView:(UITableView *)tableView {
    if (!tableView) return;
    CGFloat width = tableView.bounds.size.width;
    CGFloat extra = MAX(0, (width - 760) / 2);
    UIEdgeInsets inset = tableView.contentInset;
    if (fabs(inset.left - extra) > 0.5 || fabs(inset.right - extra) > 0.5) {
        inset.left = extra; inset.right = extra;
        tableView.contentInset = inset;
        tableView.scrollIndicatorInsets = inset;
    }
}

+ (UIColor *)accentColor {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        BOOL high = traits.accessibilityContrast == UIAccessibilityContrastHigh;
        if (traits.userInterfaceStyle == UIUserInterfaceStyleDark) {
            return high ? [UIColor colorWithRed:0.45 green:0.70 blue:1.00 alpha:1.0]
                        : [UIColor colorWithRed:0.30 green:0.60 blue:1.00 alpha:1.0];
        }
        return high ? [UIColor colorWithRed:0.02 green:0.32 blue:0.78 alpha:1.0]
                    : [UIColor colorWithRed:0.12 green:0.44 blue:0.92 alpha:1.0]; // #1F6FEB
    }];
}

+ (UIColor *)accentFilledBackgroundColor {
    // 白字压底：浅色 #1F6FEB 约 4.7:1；深色若用提亮的 accentColor 只有约 3:1，
    // 故深色填充底单独压深到 #0A5CDB（约 5.9:1），accentColor 本身仍供文字/图标用。
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleDark) {
            return [UIColor colorWithRed:0.04 green:0.36 blue:0.86 alpha:1.0]; // #0A5CDB
        }
        return [UIColor colorWithRed:0.12 green:0.44 blue:0.92 alpha:1.0]; // #1F6FEB
    }];
}

+ (UIColor *)accentOnFillColor {
    // 浅色 accentColor 压 secondarySystemFill 只有约 3.8:1，压深一档到 #0B57D0；
    // 深色提亮蓝压深灰填充约 5.3:1，原样保留。
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleDark) {
            return [UIColor colorWithRed:0.30 green:0.60 blue:1.00 alpha:1.0];
        }
        return [UIColor colorWithRed:0.04 green:0.34 blue:0.82 alpha:1.0]; // #0B57D0
    }];
}

+ (UIColor *)statusErrorColor {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:1.00 green:0.41 blue:0.38 alpha:1.0]  // #FF6961
            : [UIColor colorWithRed:0.84 green:0.00 blue:0.08 alpha:1.0]; // #D70015
    }];
}

+ (UIColor *)statusWarningColor {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:1.00 green:0.62 blue:0.04 alpha:1.0]  // #FF9F0A
            : [UIColor colorWithRed:0.70 green:0.31 blue:0.00 alpha:1.0]; // #B25000
    }];
}

+ (UIColor *)secondaryTextColor {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleDark)
            return [UIColor.secondaryLabelColor
                resolvedColorWithTraitCollection:traits];
        CGFloat alpha = traits.accessibilityContrast ==
            UIAccessibilityContrastHigh ? 0.85 : 0.72;
        return [UIColor.blackColor colorWithAlphaComponent:alpha];
    }];
}

+ (UIColor *)colorFromHex:(NSString *)hex fallback:(UIColor *)fallback {
    if (![hex isKindOfClass:NSString.class] || hex.length == 0) return fallback;
    NSString *clean = [[hex stringByReplacingOccurrencesOfString:@"#" withString:@""]
                       stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (clean.length == 3) {
        clean = [NSString stringWithFormat:@"%c%c%c%c%c%c",
                 [clean characterAtIndex:0], [clean characterAtIndex:0],
                 [clean characterAtIndex:1], [clean characterAtIndex:1],
                 [clean characterAtIndex:2], [clean characterAtIndex:2]];
    }
    if (clean.length != 6) return fallback;
    if ([clean rangeOfCharacterFromSet:
            [NSCharacterSet characterSetWithCharactersInString:
                @"0123456789abcdefABCDEF"].invertedSet].location != NSNotFound) {
        return fallback;
    }
    unsigned int value = 0;
    if (![[NSScanner scannerWithString:clean] scanHexInt:&value]) return fallback;
    return [UIColor colorWithRed:((value >> 16) & 0xFF) / 255.0
                           green:((value >> 8) & 0xFF) / 255.0
                            blue:(value & 0xFF) / 255.0
                           alpha:1.0];
}

+ (NSString *)formatBytes:(long long)bytes {
    if (bytes <= 0) return @"—";
    return [NSByteCountFormatter stringFromByteCount:bytes countStyle:NSByteCountFormatterCountStyleFile];
}

+ (NSDateFormatter *)dateFormatter {
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        formatter.dateFormat = @"yyyy年M月d日";
    });
    return formatter;
}

+ (NSString *)formatDate:(NSDate *)date {
    if (!date) return @"—";
    return [[self dateFormatter] stringFromDate:date];
}

+ (NSString *)formatRelativeDate:(NSDate *)date {
    if (!date) return @"—";
    NSTimeInterval diff = -[date timeIntervalSinceNow];
    if (diff < 60) return @"刚刚";
    if (diff < 3600) return [NSString stringWithFormat:@"%ld 分钟前", (long)(diff / 60)];
    if (diff < 86400) return [NSString stringWithFormat:@"%ld 小时前", (long)(diff / 3600)];
    if (diff < 86400 * 30) return [NSString stringWithFormat:@"%ld 天前", (long)(diff / 86400)];
    return [self formatDate:date];
}

+ (NSDate *)parseISODate:(NSString *)string {
    if (![string isKindOfClass:NSString.class] || string.length == 0) return nil;
    static NSISO8601DateFormatter *withFraction;
    static NSISO8601DateFormatter *plain;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        withFraction = [NSISO8601DateFormatter new];
        withFraction.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
        plain = [NSISO8601DateFormatter new];
        plain.formatOptions = NSISO8601DateFormatWithInternetDateTime;
    });
    return [withFraction dateFromString:string] ?: [plain dateFromString:string];
}

+ (UIImage *)symbol:(NSString *)name pointSize:(CGFloat)size weight:(UIImageSymbolWeight)weight {
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:size weight:weight];
    return [UIImage systemImageNamed:name withConfiguration:config];
}

+ (void)successHaptic {
    UINotificationFeedbackGenerator *g = [UINotificationFeedbackGenerator new];
    [g prepare];
    [g notificationOccurred:UINotificationFeedbackTypeSuccess];
}
+ (void)errorHaptic {
    UINotificationFeedbackGenerator *g = [UINotificationFeedbackGenerator new];
    [g prepare];
    [g notificationOccurred:UINotificationFeedbackTypeError];
}
+ (void)selectionHaptic {
    UISelectionFeedbackGenerator *g = [UISelectionFeedbackGenerator new];
    [g prepare];
    [g selectionChanged];
}
+ (void)lightImpactHaptic {
    UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc]
        initWithStyle:UIImpactFeedbackStyleLight];
    [g prepare];
    [g impactOccurred];
}

+ (UIButtonConfiguration *)prominentButtonConfiguration {
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26) {
        return [UIButtonConfiguration performSelector:
            NSSelectorFromString(@"prominentGlassButtonConfiguration")];
    }
    return [UIButtonConfiguration filledButtonConfiguration];
}

+ (UIButtonConfiguration *)glassButtonConfiguration {
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26) {
        return [UIButtonConfiguration performSelector:
            NSSelectorFromString(@"glassButtonConfiguration")];
    }
    return [UIButtonConfiguration tintedButtonConfiguration];
}

@end

#pragma mark - Toast

/// 胶囊本体：边框色是 CGColor 不随 trait 自动更新，切换深浅时手动重设。
@interface ABToastPillView : UIVisualEffectView
@end
@implementation ABToastPillView
- (void)updateBorderColor {
    UIColor *border = [UIColor.separatorColor colorWithAlphaComponent:0.5];
    self.layer.borderColor = [border resolvedColorWithTraitCollection:
        self.traitCollection].CGColor;
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:
            previousTraitCollection]) {
        [self updateBorderColor];
    }
}
@end

@implementation ABToast

+ (NSMutableArray<NSDictionary *> *)queue {
    static NSMutableArray *queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = [NSMutableArray array]; });
    return queue;
}

+ (void)show:(NSString *)message inView:(UIView *)view {
    // 反馈与结果一致：失败类文案不用对勾图标，并配错误触觉；
    // 完成类配成功触觉；中性提示只轻触。避免「刷新失败」配对勾误导。
    NSArray<NSString *> *failWords = @[@"失败", @"无效", @"出错", @"异常",
        @"无法", @"不对", @"没检测到", @"未保存", @"请先", @"还没有可复制",
        @"认不出", @"已经在", @"未找到", @"没找到", @"先粘贴", @"不要用"];
    for (NSString *word in failWords) {
        if ([message containsString:word]) {
            [ABTheme errorHaptic];
            [self show:message symbol:@"exclamationmark.circle.fill" inView:view];
            return;
        }
    }
    // 成功触觉由动作处触发，这里不重复震
    [self show:message symbol:@"checkmark.circle.fill" inView:view];
}

+ (void)show:(NSString *)message symbol:(NSString *)symbol inView:(UIView *)view {
    if (![view isKindOfClass:UIView.class] ||
        ![message isKindOfClass:NSString.class] || message.length == 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableArray *queue = [self queue];
        // 队列不叠加：正在显示就排队；积压超过 3 条丢最旧的待显项，避免连环播报
        [queue addObject:@{@"message": message, @"symbol": symbol ?: @"",
                           @"view": view}];
        while (queue.count > 3) [queue removeObjectAtIndex:1];
        [self showNextIfIdle];
    });
}

+ (void)showNextIfIdle {
    NSMutableArray *queue = [self queue];
    if (queue.count == 0) return;
    // 用队列首项是否已标记 showing 判断空闲，避免额外状态
    NSDictionary *item = queue.firstObject;
    if ([item[@"showing"] boolValue]) return;
    NSMutableDictionary *current = [item mutableCopy];
    current[@"showing"] = @YES;
    queue[0] = current;
    [self presentMessage:current[@"message"] symbol:current[@"symbol"]
                  inView:current[@"view"]];
}

+ (void)presentMessage:(NSString *)message symbol:(NSString *)symbol inView:(UIView *)view {
    UIView *host = view.window ?: view;
    // VoiceOver 同步播报，不依赖胶囊是否被看到
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, message);
    // 顶部胶囊提示：图标 + 文字，iOS 26 用液态玻璃，老系统用厚材质
    UIVisualEffect *effect = nil;
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    if (glassClass) {
        effect = [[glassClass alloc] init];
    } else {
        effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterial];
    }
    ABToastPillView *pill = [[ABToastPillView alloc] initWithEffect:effect];
    if (UIAccessibilityIsReduceTransparencyEnabled()) {
        // 降低透明度时不用玻璃/模糊，实底保证文字对比
        pill.effect = nil;
        pill.backgroundColor = UIColor.secondarySystemBackgroundColor;
    }
    pill.layer.cornerRadius = 22;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    pill.clipsToBounds = YES;
    pill.layer.borderWidth = 0.5;
    [pill updateBorderColor];
    pill.alpha = 0;
    pill.isAccessibilityElement = NO;
    pill.userInteractionEnabled = NO; // 不挡导航栏点按
    pill.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *icon = [[UIImageView alloc] initWithImage:
        [ABTheme symbol:symbol pointSize:17 weight:UIImageSymbolWeightSemibold]];
    icon.tintColor = [symbol hasPrefix:@"exclamationmark"]
        ? ABTheme.statusErrorColor : ABTheme.accentColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *label = [UILabel new];
    label.text = message;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = UIColor.labelColor;
    label.numberOfLines = 0; // AX 字号下换行不截断
    label.translatesAutoresizingMaskIntoConstraints = NO;

    [pill.contentView addSubview:icon];
    [pill.contentView addSubview:label];
    [host addSubview:pill];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:pill.contentView.leadingAnchor constant:14],
        [icon.centerYAnchor constraintEqualToAnchor:pill.contentView.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:20],
        [icon.heightAnchor constraintEqualToConstant:20],
        [label.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:8],
        [label.trailingAnchor constraintEqualToAnchor:pill.contentView.trailingAnchor constant:-16],
        [label.topAnchor constraintEqualToAnchor:pill.contentView.topAnchor constant:11],
        [label.bottomAnchor constraintEqualToAnchor:pill.contentView.bottomAnchor constant:-11],
        [pill.centerXAnchor constraintEqualToAnchor:host.centerXAnchor],
        [pill.topAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.topAnchor constant:10],
        [pill.widthAnchor constraintLessThanOrEqualToAnchor:host.widthAnchor multiplier:0.9],
    ]];
    // 简单淡入淡出，不用弹簧/位移动画（画面保持稳定；减弱动态效果时直接显示）
    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    [UIView animateWithDuration:reduceMotion ? 0 : 0.2 animations:^{
        pill.alpha = 1;
    }];
    // 时长随字数缩放，长句读得完；VoiceOver 再放宽
    NSTimeInterval toastDuration = MAX(2.4, message.length * 0.12);
    if (UIAccessibilityIsVoiceOverRunning())
        toastDuration = MAX(4.0, toastDuration * 1.5);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(toastDuration * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:reduceMotion ? 0 : 0.2 animations:^{
            pill.alpha = 0;
        } completion:^(BOOL finished) {
            [pill removeFromSuperview];
            NSMutableArray *queue = [ABToast queue];
            if (queue.count > 0) [queue removeObjectAtIndex:0];
            [ABToast showNextIfIdle];
        }];
    });
}

+ (void)showError:(NSError *)error inView:(UIView *)view {
    [ABTheme errorHaptic];
    NSString *message = [error isKindOfClass:NSError.class]
        ? error.localizedDescription : nil;
    [self show:message.length > 0 ? message : @"出错了，请稍后再试"
        symbol:@"exclamationmark.circle.fill" inView:view];
}

@end

#pragma mark - Empty view

@interface ABEmptyView ()
@property (nonatomic, strong) UIButton *actionButton;
@end

@implementation ABEmptyView

- (instancetype)initWithSymbol:(NSString *)symbol
                         title:(NSString *)title
                       message:(NSString *)message
                   actionTitle:(NSString *)actionTitle {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;

    UIImageView *icon = [[UIImageView alloc] initWithImage:
        [ABTheme symbol:symbol pointSize:44 weight:UIImageSymbolWeightLight]];
    icon.tintColor = [ABTheme secondaryTextColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = title;
    titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle3];
    titleLabel.textColor = UIColor.labelColor;
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.numberOfLines = 0;
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *messageLabel = [UILabel new];
    messageLabel.text = message;
    messageLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    messageLabel.textColor = [ABTheme secondaryTextColor];
    messageLabel.textAlignment = NSTextAlignmentCenter;
    messageLabel.numberOfLines = 0;
    messageLabel.adjustsFontForContentSizeCategory = YES;
    messageLabel.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, titleLabel, messageLabel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 10;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [stack setCustomSpacing:16 afterView:icon];
    [self addSubview:stack];

    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [stack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor constant:-20],
        [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:32],
        [stack.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-32],
        [icon.heightAnchor constraintEqualToConstant:56],
    ]];

    if (actionTitle.length > 0) {
        UIButtonConfiguration *config = [UIButtonConfiguration filledButtonConfiguration];
        config.title = actionTitle;
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        config.contentInsets = NSDirectionalEdgeInsetsMake(10, 20, 10, 20);
        config.baseBackgroundColor = ABTheme.accentFilledBackgroundColor;
        config.baseForegroundColor = UIColor.whiteColor;
        config.titleTextAttributesTransformer =
            ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attrs) {
                NSMutableDictionary *updated = [attrs mutableCopy];
                updated[NSFontAttributeName] = [UIFontMetrics.defaultMetrics
                    scaledFontForFont:[UIFont systemFontOfSize:16
                                                        weight:UIFontWeightSemibold]
                     maximumPointSize:19];
                return updated;
            };
        self.actionButton = [UIButton buttonWithConfiguration:config primaryAction:nil];
        self.actionButton.translatesAutoresizingMaskIntoConstraints = NO;
        self.actionButton.titleLabel.numberOfLines = 1;
        self.actionButton.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.actionButton setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                           forAxis:UILayoutConstraintAxisHorizontal];
        [self.actionButton addTarget:self action:@selector(actionTapped)
                    forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:self.actionButton];
        [constraints addObjectsFromArray:@[
            [self.actionButton.topAnchor constraintEqualToAnchor:stack.bottomAnchor constant:20],
            [self.actionButton.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [self.actionButton.heightAnchor constraintGreaterThanOrEqualToConstant:44],
            [self.actionButton.widthAnchor constraintGreaterThanOrEqualToConstant:44],
        ]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
    return self;
}

- (void)actionTapped {
    if (self.actionHandler) self.actionHandler();
}

@end

#pragma mark - Icon view

@interface ABIconView ()
@property (nonatomic, strong, nullable) NSURL *requestedURL;
@end

@implementation ABIconView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _fixedCornerRadius = -1;
        self.contentMode = UIViewContentModeScaleAspectFill;
        self.clipsToBounds = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        // 统一衬底：极淡底 + 发丝边框。透明/白底图标与有底图标同框同形，
        // 深浅模式都协调；边框色动态解析，trait 变化时刷新。
        self.backgroundColor = UIColor.tertiarySystemFillColor;
        self.layer.borderWidth = 0.5;
        [self updateBorderColor];
        self.isAccessibilityElement = NO; // 装饰图，语义由所在行/卡片承担
    }
    return self;
}

- (void)updateBorderColor {
    self.layer.borderColor =
        [UIColor.separatorColor resolvedColorWithTraitCollection:
            self.traitCollection].CGColor;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:
            previousTraitCollection]) {
        [self updateBorderColor];
    }
}

- (void)setFixedCornerRadius:(CGFloat)fixedCornerRadius {
    _fixedCornerRadius = fixedCornerRadius;
    [self setNeedsLayout];
}

- (void)setCircular:(BOOL)circular {
    _circular = circular;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    // 调用方指定了固定圆角就尊重它，不再无条件覆盖（截图等非图标用途）
    CGFloat side = MIN(self.bounds.size.width, self.bounds.size.height);
    self.layer.cornerRadius = self.circular ? side * 0.5
        : (self.fixedCornerRadius >= 0 ? self.fixedCornerRadius : side * 0.225);
}

- (void)setIconURL:(NSURL *)url name:(NSString *)name tintHex:(NSString *)tintHex {
    if (![url isKindOfClass:NSURL.class]) url = nil;
    if (![name isKindOfClass:NSString.class]) name = @"";
    UIColor *tint = [ABTheme colorFromHex:tintHex fallback:ABTheme.accentColor];
    // 按显示尺寸降采样：hero 大图标不再被压到 240px；bounds 未定时至少 240
    CGFloat pixelSize = self.preferredPixelSize;
    if (!(pixelSize > 0)) {
        CGFloat side = MAX(self.bounds.size.width, self.bounds.size.height);
        pixelSize = MAX(side * self.traitCollection.displayScale, 240);
    }
    UIImage *cached = url
        ? [ABImageLoader cachedImageAtURL:url targetPixelSize:pixelSize] : nil;
    self.image = cached ?: [ABImageLoader placeholderImageForName:name tint:tint];
    self.requestedURL = url;
    if (!url) return;
    __weak typeof(self) weakSelf = self;
    [ABImageLoader loadImageAtURL:url targetPixelSize:pixelSize
                       completion:^(UIImage *image) {
        // 单元格复用后旧请求回来不能盖掉新图标
        if (image && [weakSelf.requestedURL isEqual:url]) weakSelf.image = image;
    }];
}

@end

#pragma mark - View controller helpers

/// 说明 sheet：分组标题 + 短文，可带一个链接行。insetGrouped 与设置页同语言。
@interface ABHelpViewController : UITableViewController
@property (nonatomic, copy) NSArray<NSDictionary *> *helpSections;
@end

@implementation ABHelpViewController

- (instancetype)initWithTitle:(NSString *)title
                     sections:(NSArray<NSDictionary *> *)sections {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        self.title = title.length > 0 ? title : @"说明";
        _helpSections = [sections copy] ?: @[];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                             target:self action:@selector(closeTapped)];
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSDictionary *)sectionAtIndex:(NSInteger)section {
    if (section < 0 || section >= (NSInteger)self.helpSections.count) return @{};
    id value = self.helpSections[section];
    return [value isKindOfClass:NSDictionary.class] ? value : @{};
}

- (NSString *)stringInSection:(NSInteger)section key:(NSString *)key {
    id value = [self sectionAtIndex:section][key];
    return [value isKindOfClass:NSString.class] ? value : @"";
}

- (NSURL *)linkURLInSection:(NSInteger)section {
    id value = [self sectionAtIndex:section][@"linkURL"];
    if ([value isKindOfClass:NSURL.class]) return value;
    if ([value isKindOfClass:NSString.class] && [value length] > 0)
        return [NSURL URLWithString:value];
    return nil;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)self.helpSections.count;
}

- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    BOOL hasLink = [self stringInSection:section key:@"linkTitle"].length > 0 &&
                   [self linkURLInSection:section] != nil;
    return hasLink ? 2 : 1;
}

- (NSString *)tableView:(UITableView *)tableView
titleForHeaderInSection:(NSInteger)section {
    NSString *title = [self stringInSection:section key:@"title"];
    return title.length > 0 ? title : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [UITableViewCell new];
    cell.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    cell.contentView.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    UIListContentConfiguration *content =
        [UIListContentConfiguration cellConfiguration];
    content.directionalLayoutMargins =
        NSDirectionalEdgeInsetsMake(12, 16, 12, 16);
    if (indexPath.row == 0) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        content.text = [self stringInSection:indexPath.section key:@"message"];
        content.textProperties.font =
            [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        content.textProperties.color = [ABTheme secondaryTextColor];
        content.textProperties.numberOfLines = 0;
    } else {
        content.text = [self stringInSection:indexPath.section key:@"linkTitle"];
        content.textProperties.font =
            [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        content.textProperties.color = ABTheme.accentColor;
        content.textProperties.numberOfLines = 0;
        UIImageView *chevron = [[UIImageView alloc] initWithImage:
            [ABTheme symbol:@"arrow.up.forward" pointSize:12
                     weight:UIImageSymbolWeightSemibold]];
        chevron.tintColor = UIColor.tertiaryLabelColor;
        chevron.contentMode = UIViewContentModeCenter;
        chevron.frame = CGRectMake(0, 0, 14, 30);
        cell.accessoryView = chevron;
    }
    cell.contentConfiguration = content;
    return cell;
}

- (void)tableView:(UITableView *)tableView
didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row != 1) return;
    NSURL *url = [self linkURLInSection:indexPath.section];
    if (url) [UIApplication.sharedApplication openURL:url options:@{}
                                    completionHandler:nil];
}

@end

@implementation UIViewController (ABHelpers)

- (void)ab_installHelpButtonWithTitle:(NSString *)title
                     sectionsProvider:(NSArray<NSDictionary *> * (^)(void))provider {
    if (!provider) return;
    NSString *helpTitle = [title isKindOfClass:NSString.class] && title.length > 0
        ? [title copy] : @"说明";
    UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
    config.image = [ABTheme symbol:@"questionmark.circle" pointSize:15
                            weight:UIImageSymbolWeightRegular];
    config.baseForegroundColor = [ABTheme secondaryTextColor]; // tertiary 仅约1.7:1，图标需3:1
    config.contentInsets = NSDirectionalEdgeInsetsZero;
    __weak typeof(self) weakSelf = self;
    UIButton *button = [UIButton buttonWithConfiguration:config
        primaryAction:[UIAction actionWithHandler:^(UIAction *action) {
            NSArray *sections = provider();
            if (![sections isKindOfClass:NSArray.class] ||
                sections.count == 0) return;
            ABHelpViewController *help = [[ABHelpViewController alloc]
                initWithTitle:helpTitle sections:sections];
            UINavigationController *nav = [[UINavigationController alloc]
                initWithRootViewController:help];
            nav.modalPresentationStyle = UIModalPresentationPageSheet;
            if (nav.sheetPresentationController) {
                nav.sheetPresentationController.detents = @[
                    UISheetPresentationControllerDetent.mediumDetent,
                    UISheetPresentationControllerDetent.largeDetent];
                nav.sheetPresentationController.prefersGrabberVisible = YES;
            }
            [weakSelf presentViewController:nav animated:YES completion:nil];
        }]];
    button.accessibilityLabel = helpTitle;
    button.accessibilityHint = @"点按查看本页说明";
    // 视觉 15pt 小图标，热区 44×44
    [button.widthAnchor constraintEqualToConstant:44].active = YES;
    [button.heightAnchor constraintEqualToConstant:44].active = YES;
    button.frame = CGRectMake(0, 0, 44, 44);
    UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithCustomView:button];
    NSMutableArray *items = [self.navigationItem.rightBarButtonItems mutableCopy]
        ?: [NSMutableArray array];
    [items addObject:item]; // 已有按钮在右，说明入口靠左，不抢主操作
    self.navigationItem.rightBarButtonItems = items;
}

- (UITableViewCell *)ab_sectionTitleCellWithTitle:(NSString *)title
                                       topPadding:(CGFloat)topPadding {
    UITableViewCell *cell = [UITableViewCell new];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    // 单层背景：行透明，页面 systemBackground 透出
    cell.backgroundColor = UIColor.clearColor;
    cell.contentView.backgroundColor = UIColor.clearColor;
    cell.separatorInset = UIEdgeInsetsMake(0, 10000, 0, 0);
    UILabel *label = [UILabel new];
    label.text = [title isKindOfClass:NSString.class] ? title : @"";
    label.font = [UIFontMetrics.defaultMetrics scaledFontForFont:
        [UIFont systemFontOfSize:20 weight:UIFontWeightBold]];
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 0; // 长标题/AX 字号换行，不截断
    label.accessibilityTraits |= UIAccessibilityTraitHeader;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:label];
    CGFloat top = topPadding >= 0 ? topPadding : 16;
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [label.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:top],
        [label.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-6],
    ]];
    return cell;
}

- (void)ab_showError:(NSError *)error title:(NSString *)title {
    [ABTheme errorHaptic];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
        message:([error isKindOfClass:NSError.class]
            ? error.localizedDescription : nil) ?: @"请稍后再试"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)ab_confirmTitle:(NSString *)title
                message:(NSString *)message
            actionTitle:(NSString *)actionTitle
            destructive:(BOOL)destructive
                handler:(void (^)(void))handler {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:actionTitle
        style:destructive ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) { if (handler) handler(); }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)ab_copyText:(NSString *)text toast:(NSString *)toast {
    if (![text isKindOfClass:NSString.class] || text.length == 0) return;
    UIPasteboard.generalPasteboard.string = text;
    [ABTheme successHaptic];
    [ABToast show:toast ?: @"已复制" inView:self.view];
}

@end
