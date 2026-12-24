#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface ABReposViewController : UITableViewController
- (void)reloadData;
/// 打开添加流程（直接选类型）；首次引导直达用
- (void)presentAddFlow;
@end

@interface ABImportViewController : UIViewController
@property (nonatomic, copy, nullable) void (^onImport)(NSString *text, BOOL replace);
@end

NS_ASSUME_NONNULL_END
