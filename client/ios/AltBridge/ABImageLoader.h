#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface ABImageLoader : NSObject
/// 同步取缓存（内存→磁盘），有就立刻返回，避免图标闪占位图；没有返回 nil。
/// 旧接口按图标尺寸降采样（最长边 240px）。
+ (nullable UIImage *)cachedImageAtURL:(NSURL *)url;
/// 按目标像素降采样取缓存（截图等大图用，如 1024 / 2048）；<=0 等同旧接口。
+ (nullable UIImage *)cachedImageAtURL:(NSURL *)url targetPixelSize:(CGFloat)targetPixelSize;
/// 加载图标：先回缓存（若有），过期则后台刷新并再次回调新图。
/// 失败（网络错误 / 非 2xx / 非图片数据）回调 nil 或仍有效的旧缓存图，不写坏缓存。
+ (void)loadImageAtURL:(NSURL *)url completion:(void (^)(UIImage *_Nullable image))completion;
/// 同上，但按目标像素降采样，避免截图被压到图标尺寸发糊。
+ (void)loadImageAtURL:(NSURL *)url
       targetPixelSize:(CGFloat)targetPixelSize
            completion:(void (^)(UIImage *_Nullable image))completion;
/// 图标占位：品牌色渐变 + 首字母，字母黑/白按底色明暗选，保证对比度。
+ (UIImage *)placeholderImageForName:(NSString *)name tint:(UIColor *)tint;
/// 中性占位（截图加载失败等）：灰底 + photo 图标，不冒充应用首字母。
+ (UIImage *)neutralPlaceholderImage;
@end

NS_ASSUME_NONNULL_END
