#import "ABMarkdown.h"
#import "ABTheme.h"
#import <SafariServices/SafariServices.h>

#pragma mark - 字体变体

static UIFont *ABMDFont(UIFont *base, BOOL bold, BOOL italic, CGFloat scale) {
    CGFloat size = base.pointSize * scale;
    UIFontDescriptorSymbolicTraits traits = base.fontDescriptor.symbolicTraits;
    if (bold) traits |= UIFontDescriptorTraitBold;
    if (italic) traits |= UIFontDescriptorTraitItalic;
    UIFontDescriptor *desc = [base.fontDescriptor
        fontDescriptorWithSymbolicTraits:traits];
    if (!desc) {
        return bold ? [UIFont boldSystemFontOfSize:size]
                    : [UIFont systemFontOfSize:size];
    }
    return [UIFont fontWithDescriptor:desc size:size];
}

static UIFont *ABMDMonoFont(CGFloat size) {
    return [UIFont monospacedSystemFontOfSize:size weight:UIFontWeightRegular];
}

static NSMutableParagraphStyle *ABMDStyle(CGFloat, CGFloat, CGFloat);

/// 标题字号封顶：大 Dynamic Type 下不比正文大太多，避免更新说明标题占屏
static UIFont *ABMDHeadingFont(UIFont *base, NSInteger level) {
    CGFloat scales[] = {1.28, 1.18, 1.1, 1.04, 1.0, 0.95};
    CGFloat caps[] = {24, 22, 20, 19, 18, 17};
    CGFloat size = MIN(base.pointSize * scales[level - 1], caps[level - 1]);
    size = MAX(size, MIN(base.pointSize, caps[level - 1]));
    return ABMDFont(base, YES, NO, size / base.pointSize);
}

/// 分隔线：固定小字号 + 32 字符，任何屏宽/字号下只占一行，不折出残线
static NSAttributedString *ABMDRule(CGFloat before, CGFloat after) {
    NSDictionary *attrs = @{
        NSFontAttributeName: [UIFont systemFontOfSize:8],
        NSForegroundColorAttributeName: UIColor.separatorColor,
        NSParagraphStyleAttributeName: ABMDStyle(before, after, 0),
    };
    NSMutableString *rule = [NSMutableString string];
    for (int k = 0; k < 32; k++) [rule appendString:@"─"];
    return [[NSAttributedString alloc] initWithString:rule attributes:attrs];
}

static NSMutableParagraphStyle *ABMDStyle(CGFloat spacingBefore,
                                          CGFloat spacingAfter,
                                          CGFloat headIndent) {
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.lineSpacing = 2;
    style.paragraphSpacingBefore = spacingBefore;
    style.paragraphSpacing = spacingAfter;
    style.firstLineHeadIndent = headIndent;
    style.headIndent = headIndent;
    return style;
}

static NSDictionary *ABMDAttrs(UIFont *font, UIColor *color,
                               NSParagraphStyle *style) {
    NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
    attrs[NSFontAttributeName] = font;
    attrs[NSForegroundColorAttributeName] = color;
    if (style) attrs[NSParagraphStyleAttributeName] = style;
    return attrs;
}

static void ABMDAppend(NSMutableAttributedString *out, NSString *text,
                       NSDictionary *attrs) {
    if (text.length == 0) return;
    [out appendAttributedString:
        [[NSAttributedString alloc] initWithString:text attributes:attrs]];
}

/// 块之间用单个换行分隔，段距靠 paragraphSpacing 拉开。
static void ABMDAppendBlock(NSMutableAttributedString *out,
                            NSAttributedString *block) {
    if (block.length == 0) return;
    if (out.length > 0) {
        // 换行符带上前一块的段落样式，避免多出一行高
        NSDictionary *attrs = [out attributesAtIndex:out.length - 1
                                      effectiveRange:nil];
        [out appendAttributedString:
            [[NSAttributedString alloc] initWithString:@"\n" attributes:attrs]];
    }
    [out appendAttributedString:block];
}

#pragma mark - 行内解析

static void ABMDParseInline(NSString *s, NSDictionary *attrs,
                            NSMutableAttributedString *out);

static BOOL ABMDIsPunctuation(unichar c) {
    return [[NSCharacterSet punctuationCharacterSet] characterIsMember:c] ||
           [[NSCharacterSet symbolCharacterSet] characterIsMember:c];
}

/// 解析 [text](url "title") 形态，start 指向 '['；成功返回结束位置
/// （')' 之后），失败返回 NSNotFound。text/url 通过出参返回。
static NSUInteger ABMDParseLinkTarget(NSString *s, NSUInteger start,
                                      NSString **outText, NSString **outURL) {
    NSUInteger n = s.length;
    NSInteger depth = 0;
    NSUInteger closeBracket = NSNotFound;
    for (NSUInteger i = start; i < n; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '\\') { i++; continue; }
        if (c == '[') depth++;
        else if (c == ']') {
            depth--;
            if (depth == 0) { closeBracket = i; break; }
        }
    }
    if (closeBracket == NSNotFound || closeBracket + 1 >= n ||
        [s characterAtIndex:closeBracket + 1] != '(')
        return NSNotFound;
    NSUInteger urlStart = closeBracket + 2;
    NSInteger parenDepth = 1;
    NSUInteger closeParen = NSNotFound;
    for (NSUInteger i = urlStart; i < n; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '\\') { i++; continue; }
        if (c == '(') parenDepth++;
        else if (c == ')') {
            parenDepth--;
            if (parenDepth == 0) { closeParen = i; break; }
        }
    }
    if (closeParen == NSNotFound) return NSNotFound;
    NSString *inside = [s substringWithRange:
        NSMakeRange(urlStart, closeParen - urlStart)];
    inside = [inside stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // 去掉可选的 "title" / 'title'
    NSRegularExpression *titleRe = [NSRegularExpression
        regularExpressionWithPattern:@"\\s+[\"'][^\"']*[\"']\\s*$"
                             options:0 error:nil];
    inside = [titleRe stringByReplacingMatchesInString:inside options:0
        range:NSMakeRange(0, inside.length) withTemplate:@""];
    if ([inside hasPrefix:@"<"] && [inside hasSuffix:@">"] &&
        inside.length > 2)
        inside = [inside substringWithRange:NSMakeRange(1, inside.length - 2)];
    *outText = [s substringWithRange:
        NSMakeRange(start + 1, closeBracket - start - 1)];
    *outURL = [inside stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return closeParen + 1;
}

static BOOL ABMDValidLinkURL(NSString *url) {
    NSString *lower = url.lowercaseString;
    return [lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"] ||
           [lower hasPrefix:@"mailto:"];
}

static NSDictionary *ABMDLinkAttrs(NSDictionary *attrs, NSString *url) {
    NSMutableDictionary *link = [attrs mutableCopy];
    link[NSForegroundColorAttributeName] = ABTheme.accentColor;
    link[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
    NSURL *parsed = [NSURL URLWithString:url];
    if (parsed) link[NSLinkAttributeName] = parsed;
    return link;
}

static void ABMDParseInline(NSString *s, NSDictionary *attrs,
                            NSMutableAttributedString *out) {
    UIFont *baseFont = attrs[NSFontAttributeName];
    NSUInteger n = s.length;
    NSUInteger i = 0;
    NSMutableString *plain = [NSMutableString string];
    void (^flush)(void) = ^{
        if (plain.length > 0) {
            ABMDAppend(out, plain, attrs);
            [plain setString:@""];
        }
    };
    while (i < n) {
        unichar c = [s characterAtIndex:i];
        NSString *rest = [s substringFromIndex:i];

        // 转义
        if (c == '\\' && i + 1 < n &&
            ABMDIsPunctuation([s characterAtIndex:i + 1])) {
            [plain appendFormat:@"%C", [s characterAtIndex:i + 1]];
            i += 2;
            continue;
        }
        // 行内代码 `code` / ``code``
        if (c == '`') {
            NSUInteger ticks = 0;
            while (i + ticks < n && [s characterAtIndex:i + ticks] == '`')
                ticks++;
            NSString *fence = [s substringWithRange:NSMakeRange(i, ticks)];
            NSRange close = [s rangeOfString:fence options:0
                range:NSMakeRange(i + ticks, n - i - ticks)];
            if (close.location != NSNotFound && close.location > i + ticks &&
                close.location - i - ticks <= 80) {
                flush();
                NSString *code = [s substringWithRange:
                    NSMakeRange(i + ticks, close.location - i - ticks)];
                NSMutableDictionary *codeAttrs = [attrs mutableCopy];
                codeAttrs[NSFontAttributeName] =
                    ABMDMonoFont(baseFont.pointSize * 0.9);
                // GitHub 行内代码：淡灰底
                codeAttrs[NSBackgroundColorAttributeName] =
                    UIColor.tertiarySystemFillColor;
                ABMDAppend(out, [NSString stringWithFormat:@" %@ ", code],
                           codeAttrs);
                i = close.location + ticks;
                continue;
            }
            [plain appendString:fence];
            i += ticks;
            continue;
        }
        // 图片 ![alt](url)：占位文案 + 可点链接（不内嵌加载）
        if (c == '!' && i + 1 < n && [s characterAtIndex:i + 1] == '[') {
            NSString *alt = nil, *url = nil;
            NSUInteger end = ABMDParseLinkTarget(s, i + 1, &alt, &url);
            if (end != NSNotFound) {
                flush();
                NSString *label = alt.length > 0
                    ? [NSString stringWithFormat:@"[图片：%@]", alt]
                    : @"[图片]";
                NSDictionary *use = ABMDValidLinkURL(url)
                    ? ABMDLinkAttrs(attrs, url) : attrs;
                ABMDAppend(out, label, use);
                i = end;
                continue;
            }
        }
        // 链接 [text](url)
        if (c == '[') {
            NSString *text = nil, *url = nil;
            NSUInteger end = ABMDParseLinkTarget(s, i, &text, &url);
            if (end != NSNotFound) {
                flush();
                NSDictionary *use = ABMDValidLinkURL(url)
                    ? ABMDLinkAttrs(attrs, url) : attrs;
                if (text.length > 0) ABMDParseInline(text, use, out);
                else ABMDAppend(out, url, use);
                i = end;
                continue;
            }
        }
        // 自动链接 <https://…> / <a@b.c>，其余 HTML 标签剥掉
        if (c == '<') {
            NSRange close = [s rangeOfString:@">" options:0
                range:NSMakeRange(i, MIN(n - i, (NSUInteger)512))];
            if (close.location != NSNotFound) {
                NSString *inside = [s substringWithRange:
                    NSMakeRange(i + 1, close.location - i - 1)];
                NSString *trimmed = [inside stringByTrimmingCharactersInSet:
                    NSCharacterSet.whitespaceCharacterSet];
                if (ABMDValidLinkURL(trimmed) ||
                    ([trimmed containsString:@"@"] &&
                     ![trimmed containsString:@" "])) {
                    flush();
                    NSString *url = [trimmed containsString:@"@"] &&
                            !ABMDValidLinkURL(trimmed)
                        ? [@"mailto:" stringByAppendingString:trimmed]
                        : trimmed;
                    ABMDAppend(out, trimmed, ABMDLinkAttrs(attrs, url));
                    i = close.location + 1;
                    continue;
                }
                // <br> 换行，其余标签（b/i/code/a…）只剥标签留文字
                NSString *tag = trimmed.lowercaseString;
                if ([tag isEqualToString:@"br"] ||
                    [tag isEqualToString:@"br/"] ||
                    [tag isEqualToString:@"br /"]) {
                    flush();
                    ABMDAppend(out, @"\n", attrs);
                }
                i = close.location + 1;
                continue;
            }
        }
        // 裸链接
        if (([rest hasPrefix:@"http://"] || [rest hasPrefix:@"https://"] ||
             [rest hasPrefix:@"www."]) &&
            (i == 0 || [[NSCharacterSet whitespaceAndNewlineCharacterSet]
                            characterIsMember:[s characterAtIndex:i - 1]])) {
            NSUInteger j = i;
            while (j < n) {
                unichar ch = [s characterAtIndex:j];
                if ([[NSCharacterSet whitespaceAndNewlineCharacterSet]
                        characterIsMember:ch] || ch == '<' || ch == '"')
                    break;
                j++;
            }
            NSString *url = [s substringWithRange:NSMakeRange(i, j - i)];
            // 尾部标点不属于链接
            while (url.length > 0 &&
                   [@").,;:!?，。；：！？" containsString:
                       [url substringFromIndex:url.length - 1]])
                url = [url substringToIndex:url.length - 1];
            if (url.length > 8) {
                flush();
                NSString *href = [url hasPrefix:@"www."]
                    ? [@"https://" stringByAppendingString:url] : url;
                ABMDAppend(out, url, ABMDLinkAttrs(attrs, href));
                i += url.length;
                continue;
            }
        }
        // 粗斜体 / 粗体 / 删除线 / 高亮
        struct { NSString *mark; BOOL bold; BOOL italic; BOOL strike; }
        marks[] = {
            {@"***", YES, YES, NO}, {@"___", YES, YES, NO},
            {@"**", YES, NO, NO}, {@"__", YES, NO, NO},
            {@"~~", NO, NO, YES},
        };
        BOOL handled = NO;
        for (int m = 0; m < 5; m++) {
            NSString *mark = marks[m].mark;
            if (![rest hasPrefix:mark]) continue;
            // __ 词内不触发（snake_case）
            if ([mark hasPrefix:@"_"] && i > 0 &&
                [[NSCharacterSet alphanumericCharacterSet]
                    characterIsMember:[s characterAtIndex:i - 1]])
                continue;
            NSUInteger contentStart = i + mark.length;
            if (contentStart >= n) continue;
            NSRange close = [s rangeOfString:mark options:0
                range:NSMakeRange(contentStart, n - contentStart)];
            if (close.location == NSNotFound ||
                close.location == contentStart)
                continue;
            flush();
            NSMutableDictionary *inner = [attrs mutableCopy];
            if (marks[m].bold || marks[m].italic) {
                BOOL wasBold = (baseFont.fontDescriptor.symbolicTraits &
                                UIFontDescriptorTraitBold) != 0;
                BOOL wasItalic = (baseFont.fontDescriptor.symbolicTraits &
                                  UIFontDescriptorTraitItalic) != 0;
                inner[NSFontAttributeName] = ABMDFont(baseFont,
                    wasBold || marks[m].bold,
                    wasItalic || marks[m].italic, 1.0);
            }
            if (marks[m].strike)
                inner[NSStrikethroughStyleAttributeName] =
                    @(NSUnderlineStyleSingle);
            ABMDParseInline([s substringWithRange:
                NSMakeRange(contentStart, close.location - contentStart)],
                inner, out);
            i = close.location + mark.length;
            handled = YES;
            break;
        }
        if (handled) continue;
        // 斜体 *text* / _text_
        if (c == '*' || c == '_') {
            BOOL intraword = c == '_' && i > 0 && i + 1 < n &&
                [[NSCharacterSet alphanumericCharacterSet]
                    characterIsMember:[s characterAtIndex:i - 1]] &&
                [[NSCharacterSet alphanumericCharacterSet]
                    characterIsMember:[s characterAtIndex:i + 1]];
            if (!intraword && i + 1 < n) {
                NSString *mark = [s substringWithRange:NSMakeRange(i, 1)];
                NSRange close = [s rangeOfString:mark options:0
                    range:NSMakeRange(i + 1, n - i - 1)];
                if (close.location != NSNotFound &&
                    close.location > i + 1 &&
                    ![[s substringWithRange:
                        NSMakeRange(i + 1, close.location - i - 1)]
                        containsString:@"\n"]) {
                    flush();
                    NSMutableDictionary *inner = [attrs mutableCopy];
                    BOOL wasBold = (baseFont.fontDescriptor.symbolicTraits &
                                    UIFontDescriptorTraitBold) != 0;
                    inner[NSFontAttributeName] =
                        ABMDFont(baseFont, wasBold, YES, 1.0);
                    ABMDParseInline([s substringWithRange:
                        NSMakeRange(i + 1, close.location - i - 1)],
                        inner, out);
                    i = close.location + 1;
                    continue;
                }
            }
        }
        // HTML 实体（常见几个）
        if (c == '&') {
            NSDictionary *entities = @{
                @"&amp;": @"&", @"&lt;": @"<", @"&gt;": @">",
                @"&quot;": @"\"", @"&#39;": @"'", @"&apos;": @"'",
                @"&nbsp;": @" ",
            };
            BOOL matched = NO;
            for (NSString *entity in entities) {
                if ([rest hasPrefix:entity]) {
                    [plain appendString:entities[entity]];
                    i += entity.length;
                    matched = YES;
                    break;
                }
            }
            if (matched) continue;
        }
        [plain appendFormat:@"%C", c];
        i++;
    }
    flush();
}

static NSAttributedString *ABMDInlineString(NSString *text,
                                            NSDictionary *attrs) {
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    ABMDParseInline(text ?: @"", attrs, out);
    return out;
}

#pragma mark - 块级解析

static NSString *ABMDTrim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static BOOL ABMDMatch(NSString *pattern, NSString *line,
                      NSArray<NSString *> **groups) {
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:pattern options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:line options:0
        range:NSMakeRange(0, line.length)];
    if (!m) return NO;
    if (groups) {
        NSMutableArray *found = [NSMutableArray array];
        for (NSUInteger g = 1; g < m.numberOfRanges; g++) {
            NSRange r = [m rangeAtIndex:g];
            [found addObject:r.location == NSNotFound
                ? @"" : [line substringWithRange:r]];
        }
        *groups = found;
    }
    return YES;
}

@implementation ABMarkdown

+ (NSAttributedString *)attributedStringFromMarkdown:(NSString *)markdown
                                            baseFont:(UIFont *)baseFont {
    NSString *source = markdown ?: @"";
    source = [source stringByReplacingOccurrencesOfString:@"\r\n"
                                                withString:@"\n"];
    source = [source stringByReplacingOccurrencesOfString:@"\r"
                                                withString:@"\n"];
    // HTML 注释整段去掉
    NSRegularExpression *commentRe = [NSRegularExpression
        regularExpressionWithPattern:@"<!--.*?-->"
            options:NSRegularExpressionDotMatchesLineSeparators error:nil];
    source = [commentRe stringByReplacingMatchesInString:source options:0
        range:NSMakeRange(0, source.length) withTemplate:@""];

    NSArray<NSString *> *lines = [source componentsSeparatedByString:@"\n"];
    NSMutableAttributedString *result = [NSMutableAttributedString new];
    NSMutableArray<NSString *> *paragraph = [NSMutableArray array];
    UIColor *label = UIColor.labelColor;
    UIColor *secondary = ABTheme.secondaryTextColor;

    void (^flushParagraph)(void) = ^{
        if (paragraph.count == 0) return;
        NSString *text = ABMDTrim([paragraph componentsJoinedByString:@" "]);
        [paragraph removeAllObjects];
        if (text.length == 0) return;
        NSDictionary *attrs = ABMDAttrs(baseFont, label,
            ABMDStyle(0, baseFont.pointSize * 0.35, 0));
        ABMDAppendBlock(result, ABMDInlineString(text, attrs));
    };

    NSUInteger idx = 0;
    while (idx < lines.count) {
        NSString *line = lines[idx];
        NSString *trimmed = ABMDTrim(line);
        NSArray<NSString *> *groups = nil;

        // 空行：段落结束
        if (trimmed.length == 0) {
            flushParagraph();
            idx++;
            continue;
        }
        // 围栏代码块
        if (ABMDMatch(@"^\\s{0,3}(```+|~~~+)", line, &groups)) {
            flushParagraph();
            NSString *fence = [groups[0] substringToIndex:3];
            NSMutableArray<NSString *> *code = [NSMutableArray array];
            idx++;
            while (idx < lines.count &&
                   ![ABMDTrim(lines[idx]) hasPrefix:fence]) {
                [code addObject:lines[idx]];
                idx++;
            }
            idx++; // 跳过结束围栏（越界也无妨）
            // 去掉首尾空行，避免空灰块
            while (code.count > 0 && ABMDTrim(code.firstObject).length == 0)
                [code removeObjectAtIndex:0];
            while (code.count > 0 && ABMDTrim(code.lastObject).length == 0)
                [code removeLastObject];
            if (code.count == 0) continue;
            // 作者把中文更新说明误包进 ```js 围栏（如 APP 3.2.6）：
            // 内容以中文散文为主、几乎无代码符号时，按普通 Markdown 渲染，
            // 不整段灰底。真代码（含 {};= 等）不受影响。
            {
                NSString *joined = [code componentsJoinedByString:@"\n"];
                NSUInteger cjk = 0, codeChars = 0;
                for (NSUInteger k = 0; k < joined.length; k++) {
                    unichar ch = [joined characterAtIndex:k];
                    if (ch >= 0x4E00 && ch <= 0x9FFF) cjk++;
                    else if ([@"{}();=<>[]|&" containsString:
                                 [NSString stringWithFormat:@"%C", ch]])
                        codeChars++;
                }
                if (cjk >= 8 && codeChars * 8 < cjk) {
                    ABMDAppendBlock(result, [self
                        attributedStringFromMarkdown:joined
                                            baseFont:baseFont]);
                    continue;
                }
            }
            // GitHub 代码块：灰底。逐行加底色，行首尾补空格让底色成块
            NSMutableAttributedString *block = [NSMutableAttributedString new];
            NSDictionary *codeAttrs = @{
                NSFontAttributeName: ABMDMonoFont(baseFont.pointSize * 0.88),
                NSForegroundColorAttributeName: label,
                NSBackgroundColorAttributeName:
                    UIColor.secondarySystemFillColor,
                NSParagraphStyleAttributeName:
                    ABMDStyle(0, 0, 8),
            };
            for (NSUInteger k = 0; k < code.count; k++) {
                if (k > 0) ABMDAppend(block, @"\n", codeAttrs);
                if (ABMDTrim(code[k]).length == 0) continue; // 空行不加灰底
                ABMDAppend(block,
                    [NSString stringWithFormat:@" %@ ", code[k]], codeAttrs);
            }
            if (block.length > 0) {
                NSMutableParagraphStyle *style = ABMDStyle(
                    baseFont.pointSize * 0.3, baseFont.pointSize * 0.7, 8);
                [block addAttribute:NSParagraphStyleAttributeName value:style
                    range:NSMakeRange(0, block.length)];
                ABMDAppendBlock(result, block);
            }
            continue;
        }
        // 标题（ATX）
        if (ABMDMatch(@"^\\s{0,3}(#{1,6})\\s+(.*?)\\s*#*\\s*$", line, &groups)) {
            flushParagraph();
            NSInteger level = (NSInteger)groups[0].length;
            UIFont *font = ABMDHeadingFont(baseFont, level);
            NSDictionary *attrs = ABMDAttrs(font, label, ABMDStyle(
                result.length == 0 ? 0
                    : (level <= 2 ? baseFont.pointSize * 0.55
                                  : baseFont.pointSize * 0.45),
                baseFont.pointSize * 0.25, 0));
            // 标题下不再加分隔线：源里常紧跟 ---，叠加成双线/残线
            ABMDAppendBlock(result, ABMDInlineString(groups[1], attrs));
            idx++;
            continue;
        }
        // Setext 标题（下一行 === / ---）
        if (paragraph.count == 0 && idx + 1 < lines.count &&
            ABMDMatch(@"^\\s{0,3}(=+|-+)\\s*$", lines[idx + 1], &groups) &&
            ![trimmed hasPrefix:@"-"] && ![trimmed hasPrefix:@"|"]) {
            NSInteger level = [groups[0] hasPrefix:@"="] ? 1 : 2;
            UIFont *font = ABMDHeadingFont(baseFont, level);
            NSDictionary *attrs = ABMDAttrs(font, label, ABMDStyle(
                result.length == 0 ? 0 : baseFont.pointSize * 0.55,
                baseFont.pointSize * 0.25, 0));
            ABMDAppendBlock(result, ABMDInlineString(trimmed, attrs));
            idx += 2;
            continue;
        }
        // 分隔线
        if (ABMDMatch(@"^\\s{0,3}([-*_])(\\s*\\1){2,}\\s*$", line, nil)) {
            flushParagraph();
            // 首尾分隔线无意义（标题后/文末），跳过避免残线
            if (result.length > 0)
                ABMDAppendBlock(result, ABMDRule(2, 6));
            idx++;
            continue;
        }
        // 表格：表头行 + 分隔行 + 数据行，等宽 + 边框字符
        if ([trimmed containsString:@"|"] && idx + 1 < lines.count &&
            ABMDMatch(@"^\\s*\\|?[\\s:|-]+\\|?\\s*$", lines[idx + 1], nil) &&
            [lines[idx + 1] containsString:@"-"]) {
            flushParagraph();
            NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
            while (idx < lines.count &&
                   [ABMDTrim(lines[idx]) containsString:@"|"]) {
                if (rows.count == 1 && idx > 0 &&
                    ABMDMatch(@"^\\s*\\|?[\\s:|-]+\\|?\\s*$", lines[idx], nil)) {
                    idx++; // 分隔行不进数据
                    continue;
                }
                NSString *rowLine = ABMDTrim(lines[idx]);
                if ([rowLine hasPrefix:@"|"])
                    rowLine = [rowLine substringFromIndex:1];
                if ([rowLine hasSuffix:@"|"])
                    rowLine = [rowLine substringToIndex:rowLine.length - 1];
                NSMutableArray *cells = [NSMutableArray array];
                for (NSString *cell in
                     [rowLine componentsSeparatedByString:@"|"])
                    [cells addObject:ABMDTrim(cell)];
                [rows addObject:cells];
                idx++;
            }
            NSMutableAttributedString *block = [NSMutableAttributedString new];
            NSDictionary *headAttrs = @{
                NSFontAttributeName: ABMDFont(baseFont, YES, NO, 0.95),
                NSForegroundColorAttributeName: label,
                NSParagraphStyleAttributeName: ABMDStyle(0, 2, 0),
            };
            NSDictionary *cellAttrs = ABMDAttrs(
                ABMDFont(baseFont, NO, NO, 0.95), label, ABMDStyle(0, 2, 0));
            NSDictionary *ruleAttrs = @{
                NSFontAttributeName: [UIFont systemFontOfSize:8],
                NSForegroundColorAttributeName: UIColor.separatorColor,
                NSParagraphStyleAttributeName: ABMDStyle(0, 4, 0),
            };
            for (NSUInteger r = 0; r < rows.count; r++) {
                if (r > 0) ABMDAppend(block, @"\n", cellAttrs);
                ABMDAppend(block, [rows[r] componentsJoinedByString:@"  │  "],
                           r == 0 ? headAttrs : cellAttrs);
                if (r == 0 && rows.count > 1) {
                    ABMDAppend(block, @"\n", ruleAttrs);
                    NSMutableString *rule = [NSMutableString string];
                    for (int k = 0; k < 32; k++) [rule appendString:@"─"];
                    ABMDAppend(block, rule, ruleAttrs);
                }
            }
            ABMDAppendBlock(result, block);
            continue;
        }
        // 引用：连续 > 行合并，左侧竖线 + 次级色（GitHub 风格）
        if (ABMDMatch(@"^\\s{0,3}>\\s?(.*)$", line, nil)) {
            flushParagraph();
            NSMutableArray<NSString *> *quoted = [NSMutableArray array];
            while (idx < lines.count &&
                   ABMDMatch(@"^\\s{0,3}>\\s?(.*)$", lines[idx], &groups)) {
                [quoted addObject:groups[0]];
                idx++;
            }
            NSString *text = ABMDTrim([quoted componentsJoinedByString:@" "]);
            if (text.length > 0) {
                NSMutableParagraphStyle *style = ABMDStyle(
                    baseFont.pointSize * 0.2, baseFont.pointSize * 0.7, 14);
                style.firstLineHeadIndent = 0;
                style.tabStops = @[[[NSTextTab alloc]
                    initWithTextAlignment:NSTextAlignmentLeft location:14
                                  options:@{}]];
                NSDictionary *attrs = ABMDAttrs(baseFont, secondary, style);
                NSMutableAttributedString *block = [NSMutableAttributedString new];
                NSDictionary *barAttrs = @{
                    NSFontAttributeName: ABMDFont(baseFont, YES, NO, 1.0),
                    NSForegroundColorAttributeName: UIColor.separatorColor,
                    NSParagraphStyleAttributeName: style,
                };
                ABMDAppend(block, @"┃\t", barAttrs);
                [block appendAttributedString:ABMDInlineString(text, attrs)];
                ABMDAppendBlock(result, block);
            }
            continue;
        }
        // 列表项（含任务列表、嵌套缩进、续行合并）
        if (ABMDMatch(@"^(\\s*)([-*+]|\\d{1,9}[.)])\\s+(.*)$", line, &groups)) {
            flushParagraph();
            NSString *indentText = groups[0];
            NSString *marker = groups[1];
            NSMutableString *itemText = [groups[2] mutableCopy];
            idx++;
            // 续行：缩进的非空行并入本项
            while (idx < lines.count) {
                NSString *next = lines[idx];
                if (ABMDTrim(next).length == 0) break;
                if (ABMDMatch(@"^(\\s*)([-*+]|\\d{1,9}[.)])\\s+.*$", next, nil))
                    break;
                if ([next hasPrefix:@"  "] || [next hasPrefix:@"\t"]) {
                    [itemText appendFormat:@" %@", ABMDTrim(next)];
                    idx++;
                } else break;
            }
            NSInteger level = (NSInteger)(indentText.length / 2);
            CGFloat indent = level * 18;
            NSString *bullet;
            BOOL ordered = [[NSCharacterSet decimalDigitCharacterSet]
                characterIsMember:[marker characterAtIndex:0]];
            if (ordered) {
                bullet = [marker hasSuffix:@")"]
                    ? [marker stringByReplacingOccurrencesOfString:@")"
                                                        withString:@"."]
                    : marker;
            } else {
                bullet = level == 0 ? @"•" : (level == 1 ? @"◦" : @"▪");
            }
            // 任务列表 - [ ] / - [x]
            NSArray<NSString *> *task = nil;
            if (ABMDMatch(@"^\\[( |x|X)\\]\\s+(.*)$", itemText, &task)) {
                bullet = [task[0] isEqualToString:@" "] ? @"☐" : @"☑";
                itemText = [task[1] mutableCopy];
            }
            NSMutableParagraphStyle *style = ABMDStyle(
                0, baseFont.pointSize * 0.22, indent + 20);
            style.firstLineHeadIndent = indent;
            style.tabStops = @[[[NSTextTab alloc]
                initWithTextAlignment:NSTextAlignmentLeft
                             location:indent + 20 options:@{}]];
            NSDictionary *attrs = ABMDAttrs(baseFont, label, style);
            NSMutableAttributedString *block = [NSMutableAttributedString new];
            ABMDAppend(block,
                [NSString stringWithFormat:@"%@\t", bullet], attrs);
            [block appendAttributedString:
                ABMDInlineString(ABMDTrim(itemText), attrs)];
            ABMDAppendBlock(result, block);
            continue;
        }
        // 普通段落行
        [paragraph addObject:trimmed];
        idx++;
    }
    flushParagraph();
    return result;
}

@end

#pragma mark - ABMarkdownTextView

@interface ABMarkdownTextView () <UITextViewDelegate>
@end

@implementation ABMarkdownTextView

- (instancetype)initWithMarkdown:(NSString *)markdown
                        baseFont:(UIFont *)baseFont {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.editable = NO;
        self.selectable = YES;
        self.scrollEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        self.textContainerInset = UIEdgeInsetsZero;
        self.textContainer.lineFragmentPadding = 0;
        self.adjustsFontForContentSizeCategory = YES;
        self.linkTextAttributes = @{
            NSForegroundColorAttributeName: ABTheme.accentColor,
            NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
        };
        self.attributedText = [ABMarkdown
            attributedStringFromMarkdown:markdown baseFont:baseFont];
        self.delegate = self;
        self.translatesAutoresizingMaskIntoConstraints = NO;
    }
    return self;
}

- (BOOL)textView:(UITextView *)textView
    shouldInteractWithURL:(NSURL *)URL
                  inRange:(NSRange)characterRange
              interaction:(UITextItemInteraction)interaction {
    NSString *scheme = URL.scheme.lowercaseString;
    if ([scheme isEqualToString:@"http"] ||
        [scheme isEqualToString:@"https"]) {
        UIViewController *top = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                if (window.isKeyWindow) top = window.rootViewController;
            }
        }
        while (top.presentedViewController)
            top = top.presentedViewController;
        if (top) {
            SFSafariViewController *safari =
                [[SFSafariViewController alloc] initWithURL:URL];
            safari.preferredControlTintColor = ABTheme.accentColor;
            [top presentViewController:safari animated:YES completion:nil];
            return NO;
        }
    }
    return YES;
}

@end
