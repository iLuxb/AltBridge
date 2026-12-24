#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// GitHub 镜像加速（移植 AltBridge-docker 的 proxy/mirrors 逻辑）。
/// 操作尽量简单：默认开启、自动选最快，开关只有「我的 → 镜像加速」一处；
/// 获取菜单不堆选项——开启时原有动作（导入 LCSign / 分享 IPA /
/// 复制链接 / 浏览器打开）直接走镜像，分享失败自动回退直连。
/// 只代理 github.com / www.github.com / raw.githubusercontent.com，
/// api.github.com 不走镜像（带 Token，防泄露给第三方）。
@interface ABMirror : NSObject
/// 是否开启（默认开启，自动选最快）
@property (class, nonatomic, assign) BOOL enabled;
/// 是否手动指定（NO = 自动选最快，默认）
@property (class, nonatomic, assign) BOOL manualMode;
/// 手动选择/自定义的前缀（归一化后存储）
@property (class, nonatomic, copy, nullable) NSString *manualPrefix;
/// 当前生效前缀（归一化，带结尾斜杠）；关闭或无可用镜像返回 nil
+ (nullable NSString *)currentPrefix;
/// 当前生效镜像的展示名（域名）；无返回 nil
+ (nullable NSString *)currentDisplayName;
/// 该链接能否走镜像（GitHub 系域名）
+ (BOOL)isProxiableURLString:(nullable NSString *)urlString;
/// 套当前镜像前缀；关闭/不可代理原样返回
+ (NSString *)proxifiedURLString:(NSString *)urlString;
/// 前缀归一化：允许只填域名，自动补 https:// 和结尾斜杠；空返回 nil
+ (nullable NSString *)normalizedPrefix:(nullable NSString *)prefix;
/// 镜像列表（缓存优先）：每项 {key, base, latency, speed, status}，
/// 已过滤下架/退役，按本站测速延迟排序。completion 主线程。
+ (void)fetchMirrorListForce:(BOOL)force
                  completion:(void (^)(NSArray<NSDictionary *> *mirrors,
                                       NSError *_Nullable error))completion;
/// 本机测速：对列表前若干镜像并发探活（Range 取小文件），
/// 结果缓存并排序回调（快→慢，失败垫底）。completion 主线程，
/// 每项在原字典上加 ms（NSNumber，失败为 NSNull）。
+ (void)probeMirrors:(NSArray<NSDictionary *> *)mirrors
          completion:(void (^)(NSArray<NSDictionary *> *results))completion;
/// 上次本机测速结果（base -> ms），无记录返回空字典
+ (NSDictionary<NSString *, NSNumber *> *)cachedProbeResults;
@end

/// 「我的 → 镜像加速」设置页：开关一处 + 自动/手动 + 测速 + 自定义
@interface ABMirrorSettingsViewController : UITableViewController
@end

NS_ASSUME_NONNULL_END
