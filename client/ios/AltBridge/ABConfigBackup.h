#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 配置备份导出/导入：仓库/订阅源/精选/监控/设置，绝不含 Token。
@interface ABConfigBackup : NSObject
/// 当前配置序列化为 JSON 数据
+ (nullable NSData *)exportData;
/// 解析并校验备份数据；合法返回摘要字典（repos/feeds/curated/monitor
/// 数量），不合法返回 nil 并填 errorMessage
+ (nullable NSDictionary *)previewForData:(NSData *)data
                             errorMessage:(NSString *_Nullable *_Nullable)errorMessage;
/// 应用备份（整体替换对应配置）；调用前先 preview 确认
+ (BOOL)applyData:(NSData *)data;
@end

NS_ASSUME_NONNULL_END
