#import <UIKit/UIKit.h>
#import "ABModels.h"

NS_ASSUME_NONNULL_BEGIN

@interface ABAppDetailViewController : UITableViewController
- (instancetype)initWithApp:(ABSourceApp *)app;
/// 具体来源名（商店传入，如订阅源名，优先显示）；nil/空白时信息条
/// 按 origin 显示我的源/订阅的源，origin 也未知时显示「—」
@property (nonatomic, copy, nullable) NSString *sourceName;
@end

NS_ASSUME_NONNULL_END
