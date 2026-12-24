#import "ABImageLoader.h"
#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>

// 图片缓存策略：内存 NSCache + 磁盘 Caches/ABImageCache（SHA256 文件名，存原始数据）
// - 命中磁盘缓存立刻显示，不闪占位图；7 天内不重复请求
// - 超过 1 天后台静默刷新（stale-while-revalidate），新图回来再回调
// - 同 URL + 同目标尺寸并发请求合并；降采样到调用方目标像素
//   （图标默认 240px，截图按显示尺寸请求更大，避免发糊也避免全图进内存）
static const NSTimeInterval kABFreshInterval = 24 * 3600;
static const NSTimeInterval kABMaxAge = 7 * 24 * 3600;
static const CGFloat kABDefaultPixelSize = 240;

@implementation ABImageLoader

+ (NSCache<NSString *, UIImage *> *)cache {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 300;
        cache.totalCostLimit = 48 * 1024 * 1024;
    });
    return cache;
}

+ (NSURLSession *)session {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *config =
            [NSURLSessionConfiguration defaultSessionConfiguration];
        config.URLCache = [[NSURLCache alloc]
            initWithMemoryCapacity:8 * 1024 * 1024
                      diskCapacity:64 * 1024 * 1024
                          diskPath:@"ABURLCache"];
        config.requestCachePolicy = NSURLRequestUseProtocolCachePolicy;
        session = [NSURLSession sessionWithConfiguration:config];
    });
    return session;
}

+ (BOOL)isLoadableURL:(NSURL *)url {
    if (![url isKindOfClass:NSURL.class]) return NO;
    NSString *scheme = url.scheme.lowercaseString;
    return [scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"] ||
        [scheme isEqualToString:@"file"]; // 本地合成的 .icon 图标
}

+ (CGFloat)normalizedPixelSize:(CGFloat)targetPixelSize {
    if (!(targetPixelSize > 0)) return kABDefaultPixelSize;
    // 向上取整到 128 的倍数：相近尺寸共用一份内存缓存，又不明显发糊
    CGFloat bucket = ceil(targetPixelSize / 128.0) * 128.0;
    return MIN(MAX(bucket, 128), 4096);
}

+ (NSString *)cacheKeyForURL:(NSURL *)url pixelSize:(CGFloat)pixelSize {
    return [NSString stringWithFormat:@"%@|%ld", url.absoluteString, (long)pixelSize];
}

+ (NSString *)diskPathForURL:(NSURL *)url {
    static NSString *dir;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *caches = NSSearchPathForDirectoriesInDomains(
            NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        dir = [caches stringByAppendingPathComponent:@"ABImageCache"];
        [NSFileManager.defaultManager createDirectoryAtPath:dir
                                withIntermediateDirectories:YES
                                                 attributes:nil error:nil];
    });
    NSData *data = [url.absoluteString dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *name = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [name appendFormat:@"%02x", digest[i]];
    }
    return [dir stringByAppendingPathComponent:name];
}

/// 用 ImageIO 直接生成缩略图，不先把全图解码进内存。
+ (UIImage *)downsampledImageFromData:(NSData *)data maxPixelSize:(CGFloat)maxPixelSize {
    if (![data isKindOfClass:NSData.class] || data.length == 0) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSDictionary *options = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @(MAX(maxPixelSize, 1)),
        (id)kCGImageSourceShouldCacheImmediately: @YES,
    };
    CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(
        source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!thumbnail) return nil;
    UIImage *image = [UIImage imageWithCGImage:thumbnail];
    CGImageRelease(thumbnail);
    return image;
}

+ (void)storeInMemory:(UIImage *)image key:(NSString *)key {
    if (!image) return;
    [[self cache] setObject:image forKey:key
                        cost:(NSUInteger)(image.size.width * image.size.height * 4)];
}

+ (UIImage *)cachedImageAtURL:(NSURL *)url {
    return [self cachedImageAtURL:url targetPixelSize:0];
}

+ (UIImage *)cachedImageAtURL:(NSURL *)url targetPixelSize:(CGFloat)targetPixelSize {
    if (![url isKindOfClass:NSURL.class]) return nil;
    CGFloat pixelSize = [self normalizedPixelSize:targetPixelSize];
    NSString *key = [self cacheKeyForURL:url pixelSize:pixelSize];
    UIImage *mem = [[self cache] objectForKey:key];
    if (mem) return mem;
    NSData *data = [NSData dataWithContentsOfFile:[self diskPathForURL:url]];
    UIImage *image = [self downsampledImageFromData:data maxPixelSize:pixelSize];
    [self storeInMemory:image key:key];
    return image;
}

+ (NSMutableDictionary<NSString *, NSMutableArray *> *)inflight {
    static NSMutableDictionary *dict;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ dict = [NSMutableDictionary dictionary]; });
    return dict;
}

+ (void)loadImageAtURL:(NSURL *)url completion:(void (^)(UIImage *))completion {
    [self loadImageAtURL:url targetPixelSize:0 completion:completion];
}

+ (void)loadImageAtURL:(NSURL *)url
       targetPixelSize:(CGFloat)targetPixelSize
            completion:(void (^)(UIImage *))completion {
    if (!completion) return;
    if (![self isLoadableURL:url]) { completion(nil); return; }
    if ([url.scheme.lowercaseString isEqualToString:@"file"]) {
        NSData *data = [NSData dataWithContentsOfURL:url];
        completion([self downsampledImageFromData:data
            maxPixelSize:[self normalizedPixelSize:targetPixelSize]]);
        return;
    }
    CGFloat pixelSize = [self normalizedPixelSize:targetPixelSize];
    NSString *key = [self cacheKeyForURL:url pixelSize:pixelSize];
    UIImage *cached = [self cachedImageAtURL:url targetPixelSize:pixelSize];
    NSString *path = [self diskPathForURL:url];
    NSDictionary *attrs = [NSFileManager.defaultManager
        attributesOfItemAtPath:path error:nil];
    NSTimeInterval age = attrs
        ? -[attrs.fileModificationDate timeIntervalSinceNow] : DBL_MAX;
    if (cached && age < kABFreshInterval) {
        completion(cached);
        return;
    }
    if (cached && age < kABMaxAge) {
        completion(cached); // 先显示旧图，下面后台刷新
    }
    @synchronized (self) {
        NSMutableArray *waiters = [self inflight][key];
        if (waiters) {
            [waiters addObject:[completion copy]];
            return;
        }
        [self inflight][key] = [NSMutableArray arrayWithObject:[completion copy]];
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 20;
    request.cachePolicy = NSURLRequestReloadRevalidatingCacheData;
    [request setValue:@"Alxa-iOS/1.0" forHTTPHeaderField:@"User-Agent"];
    [[[self session] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            UIImage *image = nil;
            // 非 2xx（404 的 HTML 错误页等）不解码、不写缓存
            BOOL httpOK = YES;
            if ([response isKindOfClass:NSHTTPURLResponse.class]) {
                NSInteger status = [(NSHTTPURLResponse *)response statusCode];
                httpOK = status >= 200 && status < 300;
            }
            if (!error && httpOK && data.length > 0) {
                image = [self downsampledImageFromData:data maxPixelSize:pixelSize];
            }
            if (image) {
                [self storeInMemory:image key:key];
                [data writeToFile:path atomically:YES];
            } else if (cached) {
                // 刷新失败保留旧图，只更新时间避免频繁重试
                [NSFileManager.defaultManager setAttributes:
                    @{NSFileModificationDate: NSDate.date}
                    ofItemAtPath:path error:nil];
            }
            NSArray *waiters;
            @synchronized (self) {
                waiters = [self inflight][key];
                [[self inflight] removeObjectForKey:key];
            }
            UIImage *result = image ?: cached;
            dispatch_async(dispatch_get_main_queue(), ^{
                for (void (^cb)(UIImage *) in waiters) cb(result);
            });
        }] resume];
}

/// 相对亮度（WCAG），动态色先按当前 trait 解析。
+ (CGFloat)relativeLuminanceOfColor:(UIColor *)color {
    UIColor *resolved = [color resolvedColorWithTraitCollection:
        UITraitCollection.currentTraitCollection];
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (![resolved getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat white = 0;
        if ([resolved getWhite:&white alpha:&a]) r = g = b = white;
    }
    // 半透明底色按与白色混合估算（占位图多叠在浅色填充上）
    if (a < 1) {
        r = r * a + (1 - a);
        g = g * a + (1 - a);
        b = b * a + (1 - a);
    }
    CGFloat (^linear)(CGFloat) = ^CGFloat(CGFloat c) {
        return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4);
    };
    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b);
}

+ (UIImage *)placeholderImageForName:(NSString *)name tint:(UIColor *)tint {
    static NSCache<NSString *, UIImage *> *placeholders;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ placeholders = [NSCache new]; });
    if (![tint isKindOfClass:UIColor.class]) tint = UIColor.systemBlueColor;
    if (![name isKindOfClass:NSString.class]) name = @"";

    NSString *letter = @"?";
    NSString *trimmed = [name stringByTrimmingCharactersInSet:
                         NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (trimmed.length > 0) {
        NSRange range = [trimmed rangeOfComposedCharacterSequenceAtIndex:0];
        letter = [[trimmed substringWithRange:range] uppercaseString];
    }
    // 底色亮（如黄色 tint）用黑字、暗用白字，按对比度高者选
    CGFloat luminance = [self relativeLuminanceOfColor:tint];
    CGFloat whiteContrast = 1.05 / (luminance + 0.05);
    CGFloat blackContrast = (luminance + 0.05) / 0.05;
    UIColor *letterColor = blackContrast > whiteContrast
        ? UIColor.blackColor : UIColor.whiteColor;
    NSString *key = [NSString stringWithFormat:@"%@-%@-%@",
                     letter, tint, letterColor];
    UIImage *cached = [placeholders objectForKey:key];
    if (cached) return cached;

    CGSize size = CGSizeMake(120, 120);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef ctx = context.CGContext;
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        UIColor *lighter = [tint colorWithAlphaComponent:0.75];
        NSArray *colors = @[(__bridge id)lighter.CGColor, (__bridge id)tint.CGColor];
        CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, NULL);
        CGContextDrawLinearGradient(ctx, gradient, CGPointZero,
                                    CGPointMake(size.width, size.height), 0);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);

        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont systemFontOfSize:54 weight:UIFontWeightSemibold],
            NSForegroundColorAttributeName: letterColor,
        };
        CGSize textSize = [letter sizeWithAttributes:attrs];
        [letter drawAtPoint:CGPointMake((size.width - textSize.width) / 2,
                                        (size.height - textSize.height) / 2)
             withAttributes:attrs];
    }];
    [placeholders setObject:image forKey:key];
    return image;
}

+ (UIImage *)neutralPlaceholderImage {
    static UIImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGSize size = CGSizeMake(240, 240);
        UIGraphicsImageRenderer *renderer =
            [[UIGraphicsImageRenderer alloc] initWithSize:size];
        image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            // 中性灰底 + photo 图标，深浅模式都成立，不冒充应用图标
            [UIColor.systemGray5Color setFill];
            UIRectFill(CGRectMake(0, 0, size.width, size.height));
            UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration
                configurationWithPointSize:56 weight:UIImageSymbolWeightLight];
            UIImage *glyph = [[UIImage systemImageNamed:@"photo"
                                      withConfiguration:config]
                imageWithTintColor:UIColor.systemGrayColor
                     renderingMode:UIImageRenderingModeAlwaysOriginal];
            CGSize glyphSize = glyph.size;
            [glyph drawInRect:CGRectMake((size.width - glyphSize.width) / 2,
                                         (size.height - glyphSize.height) / 2,
                                         glyphSize.width, glyphSize.height)];
        }];
    });
    return image;
}

@end
