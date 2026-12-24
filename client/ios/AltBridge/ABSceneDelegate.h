#import <UIKit/UIKit.h>

@interface ABSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

/// 使用引导：商店优先三步（订阅推荐源 → 添加仓库追更新 → 可选生成自己的源），末尾附免责声明。
/// 每步在引导之上叠层打开，关闭后回到引导继续下一步；
/// 只有点「先逛逛 / 去我的源看看」才算完成并标记，误滑关闭下次启动还会出现，
/// 任何时候也能从「我的 → 使用引导」重看。
@interface ABOnboardingViewController : UIViewController
/// 首次启动自动展示（未完成过才展示；旧版已展示过的用户不重复打扰）
+ (void)presentIfNeededFromViewController:(UIViewController *)presenter;
/// 主动重看（「我的」页入口），不看完成标记
+ (void)presentFromViewController:(UIViewController *)presenter;
@end
