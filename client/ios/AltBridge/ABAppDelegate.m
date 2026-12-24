#import "ABAppDelegate.h"
#import "ABTheme.h"
#import "ABComponents.h"

@implementation ABAppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    // 全局外观：品牌色 tint，导航栏/标签栏用系统材质（毛玻璃 + 分隔线）
    UIWindow.appearance.tintColor = ABTheme.accentColor;
    [ABIPAShare warmUpDownloads];

    // iOS 26+：不覆盖系统外观，导航栏/标签栏自动使用液态玻璃（Liquid Glass）
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26) {
        return YES;
    }
    UINavigationBarAppearance *navAppearance = [UINavigationBarAppearance new];
    [navAppearance configureWithDefaultBackground];
    UINavigationBar.appearance.standardAppearance = navAppearance;
    UINavigationBarAppearance *scrollEdge = [UINavigationBarAppearance new];
    [scrollEdge configureWithTransparentBackground];
    UINavigationBar.appearance.scrollEdgeAppearance = scrollEdge;
    // 原生吸顶语义：大标题折叠后用 standard 材质、贴边透明，
    // 横屏紧凑高度同理；不自绘吸顶条，画面稳定
    UINavigationBar.appearance.compactAppearance = navAppearance;
    UINavigationBar.appearance.compactScrollEdgeAppearance = scrollEdge;

    UITabBarAppearance *tabAppearance = [UITabBarAppearance new];
    [tabAppearance configureWithDefaultBackground];
    UITabBar.appearance.standardAppearance = tabAppearance;
    UITabBar.appearance.scrollEdgeAppearance = tabAppearance;
    return YES;
}

- (UISceneConfiguration *)application:(UIApplication *)application
    configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
                                   options:(UISceneConnectionOptions *)options {
    UISceneConfiguration *config = [[UISceneConfiguration alloc]
        initWithName:@"Default Configuration" sessionRole:connectingSceneSession.role];
    config.delegateClass = NSClassFromString(@"ABSceneDelegate");
    return config;
}

- (void)application:(UIApplication *)application
    handleEventsForBackgroundURLSession:(NSString *)identifier
                      completionHandler:(void (^)(void))completionHandler {
    [ABIPAShare handleBackgroundSessionEventsWithCompletion:completionHandler];
}

@end
