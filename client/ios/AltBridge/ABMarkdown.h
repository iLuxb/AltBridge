#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 原生 Markdown 渲染：更新说明/关于/源介绍里的 ##、**、- 等标记
/// 不再裸露，渲染成带层级的富文本（标题分级、粗斜体、列表、链接、
/// 代码、引用、分隔线、表格、图片占位链接）。无第三方依赖。
@interface ABMarkdown : NSObject
/// baseFont 传 preferredFont（Dynamic Type 基准），标题按比例放大。
+ (NSAttributedString *)attributedStringFromMarkdown:(nullable NSString *)markdown
                                            baseFont:(UIFont *)baseFont;
@end

/// 承载 Markdown 富文本的只读文本视图：可选中复制、链接点按在
/// 应用内 Safari 打开、不自滚动（高度由内容撑开，放进 cell 用）。
@interface ABMarkdownTextView : UITextView
- (instancetype)initWithMarkdown:(nullable NSString *)markdown
                        baseFont:(UIFont *)baseFont;
@end

NS_ASSUME_NONNULL_END
