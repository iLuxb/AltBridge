#import <UIKit/UIKit.h>
#import "ABModels.h"

NS_ASSUME_NONNULL_BEGIN

/// 入站通道轻版（借鉴 Getipa）：自有 URL Scheme、包装链接解包、
/// 剪贴板粘贴识别、网页嗅探 .ipa、单 IPA 直链跟踪。
/// 分享扩展暂不做：自签场景扩展常被签名工具剥离/改 bundle id 后失效，
/// 先用 URL Scheme + 粘贴识别覆盖同样的入口。
@interface ABInbound : NSObject
/// 处理 alxa://add?url=<编码后的链接> 及 altstore/sidestore/feather
/// 包装链接（若系统把它们路由到本应用）；返回是否已处理。
+ (BOOL)handleOpenURL:(NSURL *)url fromViewController:(nullable UIViewController *)presenter;
/// 任意文本（粘贴/链接）自动分类后弹确认：仓库/源/IPA 直链/网页嗅探。
+ (void)handleInput:(NSString *)input fromViewController:(nullable UIViewController *)presenter;
/// 读取剪贴板并识别（添加页「粘贴识别」入口）。
+ (void)handlePasteboardFromViewController:(nullable UIViewController *)presenter;
/// 已跟踪的单 IPA 直链合成应用（并入我的源展示，origin=SelfBuilt）。
+ (NSArray<ABSourceApp *> *)trackedIPAApps;
/// 后台检查直链指纹（ETag/大小）变化，节流 15 分钟；变化时更新记录并通知。
+ (void)checkTrackedIPAsIfNeeded;
@end

NS_ASSUME_NONNULL_END
