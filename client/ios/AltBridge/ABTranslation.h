#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 一键翻译：点按直接出中文（译文/对照/原文切换）。
/// 系统 Translation 框架为 Swift-only 且无 ObjC 暴露，本机交叉编译
/// 无 Swift 工具链，无法桥接；改走免费在线翻译（Google gtx 端点
/// 优先、MyMemory 兜底），首次使用弹隐私提示征得同意，全部失败
/// 回退系统编辑菜单「翻译」。
@interface ABTranslation : NSObject
+ (BOOL)isAvailable;
+ (void)presentTranslationForText:(NSString *)text
                        title:(nullable NSString *)title
           fromViewController:(UIViewController *)viewController;
@end

NS_ASSUME_NONNULL_END
