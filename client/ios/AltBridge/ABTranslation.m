#import "ABTranslation.h"
#import "ABTheme.h"
#import "ABMirror.h"

/// 一键翻译实现说明（探索结论）：
/// - 系统 Translation 框架：TranslationSession 为 Swift 类，
///   swiftinterface 中无 @objc 暴露，ObjC 运行时反射拿不到；
///   Swift 桥接需 swiftc 交叉编译 + SwiftUI translationTask，
///   本机 Linux 无 Swift 工具链、SDK 只有 swiftmodule 无运行时
///   dylib，强行引入会让整个构建链不可靠，故不走这条。
/// - 在线免费端点：Google translate_a/single（client=gtx，
///   sl=auto→zh-CN，POST 避免 URL 长度限制）优先；
///   MyMemory（匿名额度有限）兜底。文本会发到第三方服务器，
///   首次使用弹隐私提示，用户同意后记住。
/// - 全部失败：回退旧方式（原文全选 + 系统编辑菜单「翻译」）。

static NSMutableDictionary<NSString *, NSString *> *ABTranslationCache(void) {
    static NSMutableDictionary *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });
    return cache;
}

@interface ABTranslationViewController : UIViewController
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy, nullable) NSString *translatedText;
@property (nonatomic, strong) UITextView *textView;
@property (nonatomic, strong) UISegmentedControl *segmented;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) NSLayoutConstraint *spinnerWidth;
@property (nonatomic, copy, nullable) NSString *preferredEndpoint;
@end

@implementation ABTranslationViewController

@synthesize preferredEndpoint = _preferredEndpoint;

// preferredEndpoint 被竞速的后台回调写入、被其他分块读取，
// 裸属性并发读写在 ARC 下可能读到正在释放的对象，统一加锁。
- (NSString *)preferredEndpoint {
    @synchronized (self) { return _preferredEndpoint; }
}
- (void)setPreferredEndpoint:(NSString *)preferredEndpoint {
    @synchronized (self) { _preferredEndpoint = [preferredEndpoint copy]; }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemDone
        target:self action:@selector(done)];

    self.segmented = [[UISegmentedControl alloc]
        initWithItems:@[@"译文", @"对照", @"原文"]];
    self.segmented.selectedSegmentIndex = 0;
    [self.segmented addTarget:self action:@selector(segmentChanged)
             forControlEvents:UIControlEventValueChanged];
    self.segmented.translatesAutoresizingMaskIntoConstraints = NO;
    [self.segmented.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [self.segmented setTitleTextAttributes:
        @{NSFontAttributeName: [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]}
        forState:UIControlStateNormal];
    [self.view addSubview:self.segmented];

    self.spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.spinner.hidesWhenStopped = YES;
    self.spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.spinner];

    self.statusLabel = [UILabel new];
    self.statusLabel.font =
        [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.statusLabel.textColor = ABTheme.secondaryTextColor;
    self.statusLabel.adjustsFontForContentSizeCategory = YES;
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.statusLabel];

    self.textView = [UITextView new];
    self.textView.editable = NO;
    self.textView.selectable = YES;
    self.textView.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    self.textView.adjustsFontForContentSizeCategory = YES;
    self.textView.backgroundColor = UIColor.systemBackgroundColor;
    self.textView.textContainerInset = UIEdgeInsetsMake(8, 16, 16, 16);
    self.textView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.textView];

    self.spinnerWidth =
        [self.spinner.widthAnchor constraintEqualToConstant:0];
    self.spinnerWidth.active = YES;
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.segmented.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [self.segmented.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.spinner.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [self.spinner.topAnchor constraintEqualToAnchor:self.segmented.bottomAnchor constant:8],
        [self.statusLabel.leadingAnchor constraintEqualToAnchor:self.spinner.trailingAnchor constant:8],
        [self.statusLabel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [self.statusLabel.centerYAnchor constraintEqualToAnchor:self.spinner.centerYAnchor],
        [self.statusLabel.topAnchor constraintGreaterThanOrEqualToAnchor:self.segmented.bottomAnchor constant:4],
        [self.textView.topAnchor constraintEqualToAnchor:self.statusLabel.bottomAnchor constant:4],
        [self.textView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.textView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.textView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    ]];
    [self refreshText];
    [self startTranslation];
}

- (void)done {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)segmentChanged {
    [self refreshText];
}

- (void)refreshText {
    switch (self.segmented.selectedSegmentIndex) {
        case 2:
            self.textView.text = self.text;
            break;
        case 1:
            self.textView.text = self.translatedText.length > 0
                ? [NSString stringWithFormat:@"%@\n\n—— 原文 ——\n\n%@",
                      self.translatedText, self.text]
                : self.text;
            break;
        default:
            self.textView.text = self.translatedText.length > 0
                ? self.translatedText : self.text;
            break;
    }
}

/// 中文占比高视为已是中文，不发请求
- (BOOL)isMostlyChinese {
    NSUInteger cjk = 0, letters = 0;
    for (NSUInteger i = 0; i < self.text.length; i++) {
        unichar c = [self.text characterAtIndex:i];
        if (c >= 0x4E00 && c <= 0x9FFF) { cjk++; letters++; }
        else if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) letters++;
    }
    return letters > 0 && (double)cjk / letters > 0.5;
}

/// 按段落分块（每块 ≤700 字），保持段落结构
- (NSArray<NSString *> *)chunks {
    NSMutableArray *chunks = [NSMutableArray array];
    NSMutableString *current = [NSMutableString string];
    for (NSString *paragraph in
         [self.text componentsSeparatedByString:@"\n"]) {
        if (current.length > 0 &&
            current.length + paragraph.length + 1 > 700) {
            [chunks addObject:[current copy]];
            [current setString:@""];
        }
        if (paragraph.length > 700) {
            // 超长段落硬切
            if (current.length > 0) {
                [chunks addObject:[current copy]];
                [current setString:@""];
            }
            NSUInteger offset = 0;
            while (offset < paragraph.length) {
                NSUInteger len = MIN((NSUInteger)700,
                                     paragraph.length - offset);
                if (offset + len < paragraph.length && len > 1) {
                    unichar last = [paragraph characterAtIndex:offset + len - 1];
                    if (last >= 0xD800 && last <= 0xDBFF) len--;
                }
                [chunks addObject:[paragraph substringWithRange:
                    NSMakeRange(offset, len)]];
                offset += len;
            }
            continue;
        }
        if (current.length > 0) [current appendString:@"\n"];
        [current appendString:paragraph];
    }
    if (current.length > 0) [chunks addObject:[current copy]];
    return chunks;
}


/// 译文可信度校验：端点错误页/升级提示（如 DeepL 旧接口返回的
/// 多语言「请升级」文案）不能当译文。黑名单 + 中文占比双判：
/// 原文以英文为主时，译文须含足够中文，否则视为端点失败，
/// 继续竞速其他端点。
- (BOOL)isPlausibleTranslation:(NSString *)translated
                     forChunk:(NSString *)chunk {
    if (translated.length == 0) return NO;
    if ([translated isEqualToString:chunk]) return NO;
    NSString *lower = translated.lowercaseString;
    for (NSString *bad in @[@"older version of deepl",
            @"please update to the latest version",
            @"mymemory warning", @"query length limit",
            @"too many requests", @"rate limit",
            @"invalid api key", @"quota exceeded"]) {
        if ([lower containsString:bad]) return NO;
    }
    NSUInteger cjk = 0, latin = 0, chunkLatin = 0;
    for (NSUInteger i = 0; i < translated.length; i++) {
        unichar c = [translated characterAtIndex:i];
        if (c >= 0x4E00 && c <= 0x9FFF) cjk++;
        else if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) latin++;
    }
    for (NSUInteger i = 0; i < chunk.length; i++) {
        unichar c = [chunk characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) chunkLatin++;
    }
    if (chunkLatin >= 20) {
        if (cjk < 2) return NO;
        if ((double)cjk / (cjk + latin) < 0.08) return NO;
    }
    return YES;
}

- (void)startTranslation {
    if ([self isMostlyChinese]) {
        self.statusLabel.text = @"原文已是中文";
        self.segmented.selectedSegmentIndex = 2;
        [self refreshText];
        return;
    }
    NSString *cacheKey = [NSString stringWithFormat:@"v2-%lu-%lu",
        (unsigned long)self.text.length, (unsigned long)self.text.hash];
    // 清掉旧版可能记住的 DeepL 端点与被污染的内存缓存
    if ([[NSUserDefaults.standardUserDefaults
            stringForKey:@"ab.translationEndpoint"]
            isEqualToString:@"deepl"])
        [NSUserDefaults.standardUserDefaults
            removeObjectForKey:@"ab.translationEndpoint"];
    NSString *cached = ABTranslationCache()[cacheKey];
    if (cached.length > 0 &&
        ![self isPlausibleTranslation:cached forChunk:self.text]) {
        [ABTranslationCache() removeObjectForKey:cacheKey];
        cached = nil;
    }
    if (cached.length > 0) {
        self.translatedText = cached;
        self.statusLabel.text = @"已翻译（缓存）";
        [self refreshText];
        return;
    }
    NSArray<NSString *> *chunks = [self chunks];
    if (chunks.count == 0) return;
    self.spinnerWidth.constant = 20;
    [self.spinner startAnimating];
    self.statusLabel.text = @"正在翻译…";
    NSMutableArray<NSString *> *results =
        [NSMutableArray arrayWithCapacity:chunks.count];
    for (NSUInteger i = 0; i < chunks.count; i++)
        [results addObject:@""];
    __block NSInteger remaining = (NSInteger)chunks.count;
    __block NSInteger failed = 0;
    __weak typeof(self) weakSelf = self;
    for (NSUInteger i = 0; i < chunks.count; i++) {
        [self translateChunk:chunks[i]
                  completion:^(NSString *translated) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (translated.length > 0) results[i] = translated;
                else { results[i] = chunks[i]; failed++; }
                remaining--;
                weakSelf.statusLabel.text = [NSString stringWithFormat:
                    @"正在翻译 %ld/%lu…",
                    (long)((NSInteger)chunks.count - remaining),
                    (unsigned long)chunks.count];
                if (remaining > 0) return;
                [weakSelf.spinner stopAnimating];
                weakSelf.spinnerWidth.constant = 0;
                if (failed == (NSInteger)chunks.count) {
                    weakSelf.statusLabel.text =
                        @"在线翻译失败，可点左上「系统翻译」，长按选中文本后在菜单里翻译";
                    weakSelf.navigationItem.leftBarButtonItem =
                        [[UIBarButtonItem alloc]
                            initWithTitle:@"系统翻译"
                            style:UIBarButtonItemStylePlain
                            target:weakSelf
                            action:@selector(systemTranslate)];
                    weakSelf.segmented.selectedSegmentIndex = 2;
                    [weakSelf refreshText];
                    return;
                }
                weakSelf.translatedText =
                    [results componentsJoinedByString:@"\n"];
                ABTranslationCache()[cacheKey] = weakSelf.translatedText;
                weakSelf.statusLabel.text = failed > 0
                    ? @"部分段落翻译失败，已保留原文"
                    : @"已翻译为中文";
                [weakSelf refreshText];
            });
        }];
    }
}

/// 单块翻译多端点竞速，首个成功胜出并记住，后续块优先该端点。
/// 背景：translate.googleapis.com 在国内常不可达，MyMemory 匿名
/// 额度按 IP 共享易耗尽且单次限约 500 字节（旧版块 1200 字时
/// 兜底从未真正执行）。现候选：Google 双域名、多个
/// LibreTranslate 公共实例、MyMemory（自动切 ≤400 字小块），
/// 另试镜像前缀通道（部分 GitHub 镜像为通用代理）。
- (void)translateChunk:(NSString *)chunk
            completion:(void (^)(NSString *_Nullable))completion {
    if ([chunk stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet].length == 0) {
        completion(chunk);
        return;
    }
    NSArray<NSString *> *all = @[@"googleapis", @"googlecn",
        @"libre-argos", @"libre-terraprint", @"libre-vern", @"mymemory",
        @"mirror-google"];
    NSString *preferred = self.preferredEndpoint ?:
        [NSUserDefaults.standardUserDefaults
            stringForKey:@"ab.translationEndpoint"];
    if (preferred.length > 0 && [all containsObject:preferred]) {
        __weak typeof(self) weakSelf = self;
        [self translateChunk:chunk endpoint:preferred
                  completion:^(NSString *translated) {
            if (translated.length > 0) { completion(translated); return; }
            weakSelf.preferredEndpoint = nil;
            [weakSelf raceChunk:chunk endpoints:all completion:completion];
        }];
        return;
    }
    [self raceChunk:chunk endpoints:all completion:completion];
}

- (void)raceChunk:(NSString *)chunk
        endpoints:(NSArray<NSString *> *)endpoints
       completion:(void (^)(NSString *_Nullable))completion {
    NSLock *lock = [NSLock new];
    __block BOOL finished = NO;
    __block NSInteger remaining = (NSInteger)endpoints.count;
    NSMutableArray<NSURLSessionTask *> *tasks = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;
    for (NSString *endpoint in endpoints) {
        [lock lock];
        BOOL alreadyFinished = finished;
        [lock unlock];
        if (alreadyFinished) break;
        NSURLSessionTask *task = [self translateChunk:chunk
            endpoint:endpoint
            completion:^(NSString *translated) {
                NSString *winner = nil;
                BOOL allFailed = NO;
                NSArray<NSURLSessionTask *> *toCancel = nil;
                [lock lock];
                if (!finished) {
                    if (translated.length > 0) {
                        finished = YES;
                        winner = translated;
                        toCancel = [tasks copy];
                    } else if (--remaining == 0) {
                        finished = YES;
                        allFailed = YES;
                    }
                }
                [lock unlock];
                // completion 在锁外调用：它会触发界面更新/后续请求，
                // 在锁内调用容易与取消任务的回调互相等待。
                if (winner) {
                    weakSelf.preferredEndpoint = endpoint;
                    [NSUserDefaults.standardUserDefaults
                        setObject:endpoint
                           forKey:@"ab.translationEndpoint"];
                    for (NSURLSessionTask *other in toCancel)
                        [other cancel];
                    completion(winner);
                } else if (allFailed) {
                    completion(nil);
                }
            }];
        if (task) {
            [lock lock];
            [tasks addObject:task];
            BOOL done = finished;
            [lock unlock];
            if (done) [task cancel];
        }
    }
}

/// 返回可取消的任务（MyMemory 分小块串行时返回首个任务，竞速
/// 胜出后其余小块靠 finished 标记自然放弃，不再发新请求由
/// 调用方 completion 已触发保证界面不等待）。
- (NSURLSessionTask *)translateChunk:(NSString *)chunk
                            endpoint:(NSString *)endpoint
                          completion:(void (^)(NSString *_Nullable))completion {
    if ([endpoint isEqualToString:@"mymemory"]) {
        [self translateChunkWithMyMemory:chunk completion:completion];
        return nil;
    }
    NSURL *url = nil;
    NSMutableURLRequest *request = nil;
    NSString *escaped = [chunk stringByAddingPercentEncodingWithAllowedCharacters:
        [NSCharacterSet characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"]];
    if ([endpoint hasPrefix:@"google"] ||
        [endpoint isEqualToString:@"mirror-google"]) {
        NSString *base = [endpoint isEqualToString:@"googlecn"]
            ? @"https://translate.google.cn/translate_a/single"
            : @"https://translate.googleapis.com/translate_a/single";
        NSString *full = [base stringByAppendingString:
            @"?client=gtx&sl=auto&tl=zh-CN&dt=t"];
        if ([endpoint isEqualToString:@"mirror-google"]) {
            NSString *prefix = [ABMirror currentPrefix];
            if (prefix.length == 0) { completion(nil); return nil; }
            full = [prefix stringByAppendingString:full];
        }
        url = [NSURL URLWithString:full];
        request = [NSMutableURLRequest requestWithURL:url
            cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
            timeoutInterval:10];
        request.HTTPMethod = @"POST";
        [request setValue:@"application/x-www-form-urlencoded"
            forHTTPHeaderField:@"Content-Type"];
        if (escaped.length == 0) { completion(nil); return nil; }
        request.HTTPBody = [[NSString stringWithFormat:@"q=%@", escaped]
            dataUsingEncoding:NSUTF8StringEncoding];
    } else { // LibreTranslate 公共实例
        NSString *host = [endpoint isEqualToString:@"libre-terraprint"]
            ? @"translate.terraprint.co"
            : ([endpoint isEqualToString:@"libre-vern"]
                ? @"lt.vern.cc" : @"translate.argosopentech.com");
        url = [NSURL URLWithString:
            [NSString stringWithFormat:@"https://%@/translate", host]];
        request = [NSMutableURLRequest requestWithURL:url
            cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
            timeoutInterval:10];
        request.HTTPMethod = @"POST";
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:
            @{@"q": chunk, @"source": @"auto", @"target": @"zh",
              @"format": @"text"} options:0 error:nil];
        if (request.HTTPBody.length == 0) { completion(nil); return nil; }
    }
    [request setValue:@"Mozilla/5.0" forHTTPHeaderField:@"User-Agent"];
    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession]
        dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
            NSString *translated = nil;
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
                ? [(NSHTTPURLResponse *)response statusCode] : 0;
            if (data && status == 200) {
                id json = [NSJSONSerialization JSONObjectWithData:data
                                                          options:0 error:nil];
                if ([endpoint hasPrefix:@"google"] ||
                    [endpoint isEqualToString:@"mirror-google"]) {
                    if ([json isKindOfClass:NSArray.class] &&
                        [json count] > 0 &&
                        [json[0] isKindOfClass:NSArray.class]) {
                        NSMutableString *joined = [NSMutableString string];
                        for (id segment in (NSArray *)json[0]) {
                            if ([segment isKindOfClass:NSArray.class] &&
                                [segment count] > 0 &&
                                [segment[0] isKindOfClass:NSString.class])
                                [joined appendString:segment[0]];
                        }
                        if (joined.length > 0) translated = joined;
                    }
                } else {
                    id text = [json isKindOfClass:NSDictionary.class]
                        ? json[@"translatedText"] : nil;
                    if ([text isKindOfClass:NSString.class] &&
                        [text length] > 0)
                        translated = text;
                }
            }
            // 译文与原文相同/错误页/无中文视为失败（端点没真翻译）
            if (![weakSelf isPlausibleTranslation:translated
                                        forChunk:chunk])
                translated = nil;
            completion(translated);
        }];
    [task resume];
    return task;
}

- (void)translateChunkWithMyMemory:(NSString *)chunk
                        completion:(void (^)(NSString *_Nullable))completion {
    // 匿名单次约 500 字节：切 ≤400 字小块串行翻译再拼回（不切代理对）
    NSMutableArray<NSString *> *pieces = [NSMutableArray array];
    NSUInteger offset = 0;
    while (offset < chunk.length) {
        NSUInteger len = MIN((NSUInteger)400, chunk.length - offset);
        if (offset + len < chunk.length && len > 1) {
            unichar last = [chunk characterAtIndex:offset + len - 1];
            if (last >= 0xD800 && last <= 0xDBFF) len--;
        }
        [pieces addObject:[chunk substringWithRange:
            NSMakeRange(offset, len)]];
        offset += len;
    }
    NSMutableArray<NSString *> *results = [NSMutableArray array];
    __block NSUInteger index = 0;
    __weak typeof(self) weakSelf = self;
    // 递归 block 必须强引用自己：旧版用 __weak 引用，方法一返回
    // block 就被释放，首片翻译成功回调里调用它直接闪退。
    // 结束时把 next 置 nil 断开自引用环，不泄漏。
    __block void (^next)(void) = nil;
    next = ^{
        if (index >= pieces.count) {
            NSString *joined = [results componentsJoinedByString:@""];
            completion(joined.length > 0 ? joined : nil);
            next = nil; // 最后断开自引用，之后不再访问捕获变量
            return;
        }
        NSString *piece = pieces[index++];
        NSURLComponents *components = [NSURLComponents componentsWithString:
            @"https://api.mymemory.translated.net/get"];
        components.queryItems = @[
            [NSURLQueryItem queryItemWithName:@"q" value:piece],
            [NSURLQueryItem queryItemWithName:@"langpair" value:@"en|zh-CN"],
        ];
        if (!components.URL) { completion(nil); next = nil; return; }
        NSURLRequest *request = [NSURLRequest requestWithURL:components.URL
            cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
            timeoutInterval:10];
        [[NSURLSession.sharedSession dataTaskWithRequest:request
            completionHandler:^(NSData *data, NSURLResponse *response,
                                NSError *error) {
            NSString *translated = nil;
            if (data && !error) {
                id json = [NSJSONSerialization JSONObjectWithData:data
                                                          options:0 error:nil];
                // responseData 可能是 NSNull/字符串（限额等错误响应），
                // 直接下标取值会抛未识别选择子异常闪退，必须先判类型
                id responseData = [json isKindOfClass:NSDictionary.class]
                    ? json[@"responseData"] : nil;
                id text = [responseData isKindOfClass:NSDictionary.class]
                    ? responseData[@"translatedText"] : nil;
                if ([text isKindOfClass:NSString.class] &&
                    [weakSelf isPlausibleTranslation:text forChunk:piece])
                    translated = text;
            }
            if (translated.length == 0) {
                completion(nil);
                next = nil;
                return;
            }
            [results addObject:translated];
            if (next) next();
        }] resume];
    };
    next();
}

/// 回退：不自动全选（截图里整段蓝选很乱）；提示长按选中后
/// 在系统编辑菜单里点「翻译」。
- (void)systemTranslate {
    self.segmented.selectedSegmentIndex = 2;
    [self refreshText];
    self.statusLabel.text =
        @"长按选中要翻译的文字，在弹出菜单里点「翻译」";
    [self.textView becomeFirstResponder];
}

@end

@implementation ABTranslation

+ (BOOL)isAvailable {
    // 在线翻译不依赖系统版本；iOS 16+ 均可一键翻译
    return YES;
}

+ (void)presentTranslationForText:(NSString *)text
                        title:(nullable NSString *)title
           fromViewController:(UIViewController *)viewController {
    if (text.length == 0 || !viewController) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (![defaults boolForKey:@"ab.translationConsent"]) {
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"在线翻译"
            message:@"一键翻译会把这段文本发送到在线翻译服务"
                    @"（Google 等）处理。只翻译更新说明、应用介绍等"
                    @"公开文本，不涉及你的账号与 Token。是否继续？"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"继续翻译"
            style:UIAlertActionStyleDefault
            handler:^(UIAlertAction *action) {
                [defaults setBool:YES forKey:@"ab.translationConsent"];
                [self presentSheetForText:text title:title
                       fromViewController:viewController];
            }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消"
            style:UIAlertActionStyleCancel handler:nil]];
        [viewController presentViewController:alert animated:YES
                                   completion:nil];
        return;
    }
    [self presentSheetForText:text title:title
           fromViewController:viewController];
}

+ (void)presentSheetForText:(NSString *)text
                      title:(nullable NSString *)title
         fromViewController:(UIViewController *)viewController {
    ABTranslationViewController *vc = [ABTranslationViewController new];
    vc.text = text;
    vc.title = title.length > 0 ? title : @"翻译";
    UINavigationController *nav =
        [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    if (nav.sheetPresentationController) {
        nav.sheetPresentationController.detents = @[
            UISheetPresentationControllerDetent.mediumDetent,
            UISheetPresentationControllerDetent.largeDetent];
    }
    [viewController presentViewController:nav animated:YES completion:nil];
}

@end
