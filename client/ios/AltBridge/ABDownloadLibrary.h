#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 本地下载库里的一份 IPA（Documents/Downloads）。
/// 名称/版本/BundleID/最低系统/图标优先解析 IPA 内 Info.plist 的真实值，
/// 解析不到才回退下载时记录的应用名/版本。
@interface ABDownloadedIPA : NSObject
@property (nonatomic, copy) NSString *fileName;
@property (nonatomic, copy) NSString *filePath;
@property (nonatomic, assign) long long size;
@property (nonatomic, strong, nullable) NSDate *downloadedAt;
@property (nonatomic, copy, nullable) NSString *appName;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *version;
@property (nonatomic, copy, nullable) NSString *minimumOSVersion;
@property (nonatomic, copy, nullable) NSString *iconPath;
/// 下载时源里带 digest 且校验通过
@property (nonatomic, assign) BOOL sha256Verified;
/// 原下载直链（从库导入 LCSign 时用；本地文件 LCSign 无法直接读）
@property (nonatomic, copy, nullable) NSString *sourceURL;
@property (nonatomic, copy, nullable) NSString *sha256;
@end

extern NSNotificationName const ABDownloadLibraryDidChangeNotification;

/// 本地下载库：分享/下载的 IPA 落库保存，可校验、解析、清理。
@interface ABDownloadLibrary : NSObject
/// Documents/Downloads（不存在则创建）
+ (NSString *)libraryDirectory;
/// 库内 IPA 数量与总大小（只扫目录，不解析，供设置页角标文案）
+ (void)count:(nullable NSInteger *)count totalSize:(nullable long long *)totalSize;
/// 后台加载全部条目（新→旧），缺失的真实信息顺带解析并缓存
+ (void)loadItemsWithCompletion:(void (^)(NSArray<ABDownloadedIPA *> *items))completion;
/// 把下载好的临时文件校验后移入库。expectedSHA256 非空时必须匹配，
/// 不匹配返回 nil 并填 error（文件不入库）。成功返回条目。
/// 本方法做文件 IO 与哈希，须在后台队列调用。
+ (nullable ABDownloadedIPA *)storeDownloadedFileAtURL:(NSURL *)location
                                                  name:(nullable NSString *)name
                                        expectedSHA256:(nullable NSString *)expectedSHA256
                                               appName:(nullable NSString *)appName
                                               version:(nullable NSString *)version
                                             sourceURL:(nullable NSString *)sourceURL
                                                 error:(NSError **)error;
/// 按原下载直链查库内文件（最新版已下载判定用）；无则 nil
+ (nullable ABDownloadedIPA *)itemForSourceURL:(nullable NSString *)sourceURL;
/// 是否曾经把该直链下载到本地（文件删了也记得，供「重新获取」判定；
/// 库里现存文件也算，顺带补记历史）
+ (BOOL)hasDownloadedSourceURL:(nullable NSString *)sourceURL;
/// 该应用在本地库里最新的一份（按 BundleID/应用名匹配，供详情
/// 「已下载 vX → 最新 vY」文案）；无则 nil
+ (nullable ABDownloadedIPA *)latestItemForBundleIdentifier:(nullable NSString *)bundleIdentifier
                                                    appName:(nullable NSString *)appName;
+ (BOOL)deleteItem:(ABDownloadedIPA *)item;
/// 清理旧版本：同一 BundleID（无则同应用名）只留最新一份，返回删除数
+ (NSInteger)cleanOldVersionsOfItems:(NSArray<ABDownloadedIPA *> *)items;
+ (NSInteger)deleteAllItems:(NSArray<ABDownloadedIPA *> *)items;
@end

/// 已下载列表页（我的 → 下载 → 已下载）
@interface ABDownloadsViewController : UITableViewController
@end

NS_ASSUME_NONNULL_END
