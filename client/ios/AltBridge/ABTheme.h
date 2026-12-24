#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 全局视觉规范：语义色 + 品牌色 + 统一格式化。
/// 所有颜色都走 dynamic provider，深色模式自动适配。
@interface ABTheme : NSObject
/// 品牌蓝：作文字/图标色用（深色下提亮，保证在深底上可读）。
+ (UIColor *)accentColor;
/// 填充按钮底色：配白字深浅都达 4.5:1（深色下比 accentColor 深一档）。
+ (UIColor *)accentFilledBackgroundColor;
/// 浅色填充底（如 secondarySystemFill 胶囊）上的品牌文字色，深浅都达 4.5:1。
+ (UIColor *)accentOnFillColor;
/// 状态文字色（小字号也达标的红/橙，深浅各一档）。
+ (UIColor *)statusErrorColor;
+ (UIColor *)statusWarningColor;
/// 次级文字：secondaryLabel 浅色小字仅约3.4:1，此色浅色加深达4.5:1，深色沿用系统次级。
+ (UIColor *)secondaryTextColor;
+ (UIColor *)colorFromHex:(NSString *)hex fallback:(UIColor *)fallback;
+ (NSString *)formatBytes:(long long)bytes;
+ (NSString *)formatDate:(nullable NSDate *)date;
+ (NSString *)formatRelativeDate:(nullable NSDate *)date;
+ (nullable NSDate *)parseISODate:(nullable NSString *)string;
+ (UIImage *)symbol:(NSString *)name pointSize:(CGFloat)size weight:(UIImageSymbolWeight)weight;
+ (void)successHaptic;
+ (void)errorHaptic;
+ (void)selectionHaptic;
+ (void)lightImpactHaptic;
/// 克制原生微动画：尊重系统「减弱动态效果」，只做状态交叉淡化，不做入口/环境动画。
+ (BOOL)reduceMotion;
+ (void)crossfadeView:(UIView *)view changes:(void (^)(void))changes;
/// iPad popover 锚点：无具体按钮时锚到视图中心小矩形，防 regular 宽度下崩溃/漂移。
+ (void)anchorPopover:(nullable UIPopoverPresentationController *)popover sourceView:(UIView *)sourceView;
/// 宽屏限宽：regular 宽度下表格内容居中限 760pt，手机宽度不生效。
+ (void)applyReadableWidthToTableView:(UITableView *)tableView;
/// 原生液态玻璃按钮（iOS 26+），老系统回退 filled/tinted
+ (UIButtonConfiguration *)prominentButtonConfiguration;
+ (UIButtonConfiguration *)glassButtonConfiguration;
@end

/// 轻提示（底部胶囊），成功/失败都用它，不打断操作。
/// 多条排队依次显示不叠加；VoiceOver 同步播报。
@interface ABToast : NSObject
+ (void)show:(NSString *)message inView:(UIView *)view;
+ (void)showError:(NSError *)error inView:(UIView *)view;
@end

/// 空状态视图（图标 + 标题 + 说明 + 可选按钮），替代 iOS 17 的 UIContentUnavailableConfiguration。
@interface ABEmptyView : UIView
@property (nonatomic, copy, nullable) void (^actionHandler)(void);
- (instancetype)initWithSymbol:(NSString *)symbol
                         title:(NSString *)title
                       message:(NSString *)message
                   actionTitle:(nullable NSString *)actionTitle;
@end

/// 圆角图标视图：远程图没到之前显示首字母占位。
/// 默认圆角 = 短边 × 0.225；设 fixedCornerRadius >= 0 后不再被 layout 覆盖。
@interface ABIconView : UIImageView
@property (nonatomic, assign) CGFloat fixedCornerRadius; // 默认 -1 = 自动
/// 圆形头像（源头像用）：圆角 = 短边一半，位置/尺寸不变
@property (nonatomic, assign) BOOL circular;
/// 期望降采样像素（最长边）；0 = 按当前 bounds×scale 推算（至少 240）。
@property (nonatomic, assign) CGFloat preferredPixelSize;
- (void)setIconURL:(nullable NSURL *)url name:(NSString *)name tintHex:(nullable NSString *)tintHex;
@end

@interface UIViewController (ABHelpers)
/// 每页至多一个说明入口：导航栏右上小号 questionmark.circle
/// （15pt、tertiaryLabel 色、44 热区），点开说明 sheet 汇总本页全部字段说明。
/// sectionsProvider 在点按时调用（动态状态现取现显），每项字典键：
/// title / message / linkTitle（可选）/ linkURL（可选，NSString 或 NSURL）。
/// 已有右上按钮时追加在它们左侧，不覆盖。无说明的页面不要调用。
- (void)ab_installHelpButtonWithTitle:(NSString *)title
                     sectionsProvider:(NSArray<NSDictionary *> * (^)(void))provider;
/// 内容列表页分区标题行（与商店/详情同一语言）：20pt 粗体、左右 16、
/// 上 16 下 6、无分隔线、随内容滚动不吸顶。
/// topPadding 传 -1 用默认 16；首个分区紧跟大标题时可传较小值。
- (UITableViewCell *)ab_sectionTitleCellWithTitle:(NSString *)title
                                       topPadding:(CGFloat)topPadding;
- (void)ab_showError:(NSError *)error title:(NSString *)title;
- (void)ab_confirmTitle:(NSString *)title
                message:(nullable NSString *)message
            actionTitle:(NSString *)actionTitle
            destructive:(BOOL)destructive
                handler:(void (^)(void))handler;
- (void)ab_copyText:(NSString *)text toast:(NSString *)toast;
@end

NS_ASSUME_NONNULL_END
