#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 发布我的源：把收录生成源 JSON，发布到 GitHub 仓库 / Gist 后分享订阅。
@interface ABLocalPublishViewController : UITableViewController
/// 是否已发布过（入口行状态文案用）
+ (BOOL)hasPublished;
/// 已发布且收录清单/源名/图标/发布目标/模式与上次发布时不同
/// （未配置/未发布返回 NO，不打扰）。源管理徽标与发布页状态区共用此判断。
+ (BOOL)hasUnpublishedChanges;
/// 当前未发布指纹：收录仓库 + 源名 + 图标 URL + 发布模式与目标
/// （仓库/path/branch 或 gist）。发布成功后记录此值，之后任一变化即报未发布变更。
+ (NSString *)publishFingerprint;
/// 已发布的源地址，未发布为 nil
+ (nullable NSString *)publishedURL;
@end

NS_ASSUME_NONNULL_END
