#import "ABConfigBackup.h"
#import "ABStore.h"
#import "ABUpdateMonitor.h"
#import "ABComponents.h"
#import "ABLocalSource.h"

/// 可备份的设置键（白名单）：镜像/排序/发布目标等非敏感项，
/// Token 在钥匙串里，结构上就不进备份。
static NSArray<NSString *> *ABBackupSettingKeys(void) {
    return @[@"ab.mirror.enabled", @"ab.mirror.manualMode",
             @"ab.mirror.manualPrefix", @"ab.storeSortMode",
             @"ab.localPublish.mode", @"ab.localPublish.repo",
             @"ab.localPublish.path", @"ab.localPublish.branch",
             @"ab.localPublish.name", @"ab.localPublish.iconURL",
             @"ab.localPublish.identifier"];
}

@implementation ABConfigBackup

+ (NSData *)exportData {
    NSMutableDictionary *settings = [NSMutableDictionary dictionary];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    for (NSString *key in ABBackupSettingKeys()) {
        id value = [defaults objectForKey:key];
        if (value) settings[key] = value;
    }
    NSDictionary *backup = @{
        @"app": @"Alxa",
        @"backupVersion": @1,
        @"exportedAt": @([NSDate.date timeIntervalSince1970]),
        @"repos": ABStore.shared.localRepos ?: @[],
        @"feeds": ABStore.shared.localFeeds ?: @[],
        @"curatedRefs": ABStore.shared.curatedRefs ?: @[],
        @"updateMonitor": [ABUpdateMonitor allRecords] ?: @{},
        @"favorites": [ABFavorites allRecords] ?: @[],
        @"settings": settings,
    };
    return [NSJSONSerialization dataWithJSONObject:backup
        options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
        error:nil];
}

+ (NSDictionary *)parsedBackup:(NSData *)data
                  errorMessage:(NSString **)errorMessage {
    if (data.length == 0 || data.length > 10 * 1024 * 1024) {
        if (errorMessage) *errorMessage = @"文件为空或过大，不是有效的备份。";
        return nil;
    }
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![object isKindOfClass:NSDictionary.class] ||
        (![object[@"app"] isEqualToString:@"Alxa"] &&
         ![object[@"app"] isEqualToString:@"AltBridge"])) {
        if (errorMessage) *errorMessage = @"这不是 Alxa 导出的备份文件。";
        return nil;
    }
    for (NSString *key in @[@"repos", @"feeds", @"curatedRefs",
                            @"favorites"]) {
        if (object[key] && ![object[key] isKindOfClass:NSArray.class]) {
            if (errorMessage) *errorMessage = @"备份内容损坏，无法导入。";
            return nil;
        }
    }
    if (object[@"updateMonitor"] &&
        ![object[@"updateMonitor"] isKindOfClass:NSDictionary.class]) {
        if (errorMessage) *errorMessage = @"备份内容损坏，无法导入。";
        return nil;
    }
    return object;
}

+ (NSDictionary *)previewForData:(NSData *)data
                    errorMessage:(NSString **)errorMessage {
    NSDictionary *backup = [self parsedBackup:data errorMessage:errorMessage];
    if (!backup) return nil;
    return @{
        @"repos": @([backup[@"repos"] count]),
        @"feeds": @([backup[@"feeds"] count]),
        @"curated": @([backup[@"curatedRefs"] count]),
        @"monitor": @([backup[@"updateMonitor"] count]),
        @"favorites": @([backup[@"favorites"] count]),
    };
}

+ (BOOL)applyData:(NSData *)data {
    NSDictionary *backup = [self parsedBackup:data errorMessage:nil];
    if (!backup) return NO;
    // 仓库/源走 ABStore 归一化去重写入
    NSMutableArray *repos = [NSMutableArray array];
    for (id repo in backup[@"repos"] ?: @[])
        if ([repo isKindOfClass:NSString.class]) [repos addObject:repo];
    ABStore.shared.localRepos = repos;
    NSMutableArray *feeds = [NSMutableArray array];
    for (id feed in backup[@"feeds"] ?: @[])
        if ([feed isKindOfClass:NSString.class]) [feeds addObject:feed];
    ABStore.shared.localFeeds = feeds;
    NSMutableArray *curated = [NSMutableArray array];
    for (id ref in backup[@"curatedRefs"] ?: @[])
        if ([ref isKindOfClass:NSDictionary.class]) [curated addObject:ref];
    ABStore.shared.curatedRefs = curated;
    if ([backup[@"updateMonitor"] isKindOfClass:NSDictionary.class])
        [ABUpdateMonitor restoreRecords:backup[@"updateMonitor"]];
    // 旧备份无 favorites 键时保留现有收藏，不清空
    if ([backup[@"favorites"] isKindOfClass:NSArray.class])
        [ABFavorites restoreRecords:backup[@"favorites"]];
    NSDictionary *settings = backup[@"settings"];
    if ([settings isKindOfClass:NSDictionary.class]) {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        for (NSString *key in ABBackupSettingKeys()) {
            id value = settings[key];
            if ([value isKindOfClass:NSString.class] ||
                [value isKindOfClass:NSNumber.class]) {
                [defaults setObject:value forKey:key];
            }
        }
    }
    [ABLocalSource invalidateCache];
    return YES;
}

@end
