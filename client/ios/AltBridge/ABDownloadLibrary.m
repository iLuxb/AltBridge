#import "ABDownloadLibrary.h"
#import "ABComponents.h"
#import "ABTheme.h"
#import "ABMirror.h"
#import <CommonCrypto/CommonDigest.h>
#include <string.h>
#include <stdlib.h>

// MARK: - raw DEFLATE 解压（zip 条目用，无第三方依赖）
// AB_INFLATE_BEGIN
typedef struct {
    const unsigned char *data;
    size_t length;
    size_t pos;
    unsigned bitBuffer;
    int bitCount;
} ABBitReader;

static int ABReadBits(ABBitReader *r, int count) {
    while (r->bitCount < count) {
        if (r->pos >= r->length) return -1;
        r->bitBuffer |= (unsigned)r->data[r->pos++] << r->bitCount;
        r->bitCount += 8;
    }
    int value = (int)(r->bitBuffer & ((count == 32) ? 0xFFFFFFFFu : ((1u << count) - 1)));
    r->bitBuffer >>= count;
    r->bitCount -= count;
    return value;
}

typedef struct {
    int counts[16];
    int symbols[288];
} ABHuffman;

static int ABHuffmanBuild(ABHuffman *h, const unsigned char *lengths, int n) {
    memset(h->counts, 0, sizeof(h->counts));
    for (int i = 0; i < n; i++) h->counts[lengths[i]]++;
    if (h->counts[0] == n) return -1;
    int offs[16] = {0};
    for (int i = 1; i < 15; i++) offs[i + 1] = offs[i] + h->counts[i];
    for (int i = 0; i < n; i++)
        if (lengths[i] != 0) h->symbols[offs[lengths[i]]++] = i;
    return 0;
}

static int ABHuffmanDecode(ABBitReader *r, const ABHuffman *h) {
    int code = 0, first = 0, index = 0;
    for (int len = 1; len <= 15; len++) {
        int bit = ABReadBits(r, 1);
        if (bit < 0) return -1;
        code = (code << 1) | bit;
        int count = h->counts[len];
        if (code - first < count) return h->symbols[index + (code - first)];
        index += count;
        first = (first + count) << 1;
    }
    return -1;
}

/// 解压 raw deflate；outCapacity 为期望输出大小（zip 头声明），失败返回 NULL
static unsigned char *ABInflateRaw(const unsigned char *data, size_t length,
                                   size_t outCapacity, size_t *outLength) {
    static const int lengthBase[] = {3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,
        35,43,51,59,67,83,99,115,131,163,195,227,258};
    static const int lengthExtra[] = {0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,
        3,3,3,3,4,4,4,4,5,5,5,5,0};
    static const int distBase[] = {1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,
        257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577};
    static const int distExtra[] = {0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,
        7,7,8,8,9,9,10,10,11,11,12,12,13,13};
    unsigned char *out = malloc(outCapacity > 0 ? outCapacity : 1);
    if (!out) return NULL;
    size_t outPos = 0;
    ABBitReader r = {data, length, 0, 0, 0};
    int finalBlock = 0;
    while (!finalBlock) {
        finalBlock = ABReadBits(&r, 1);
        int type = ABReadBits(&r, 2);
        if (finalBlock < 0 || type < 0 || type == 3) { free(out); return NULL; }
        if (type == 0) { // stored
            r.bitBuffer = 0; r.bitCount = 0;
            if (r.pos + 4 > r.length) { free(out); return NULL; }
            unsigned len = r.data[r.pos] | (r.data[r.pos + 1] << 8);
            unsigned nlen = r.data[r.pos + 2] | (r.data[r.pos + 3] << 8);
            r.pos += 4;
            if ((len ^ 0xFFFF) != nlen || r.pos + len > r.length ||
                outPos + len > outCapacity) { free(out); return NULL; }
            memcpy(out + outPos, r.data + r.pos, len);
            r.pos += len; outPos += len;
            continue;
        }
        ABHuffman litHuff, distHuff;
        if (type == 1) { // fixed
            unsigned char litLengths[288], distLengths[32];
            for (int i = 0; i < 144; i++) litLengths[i] = 8;
            for (int i = 144; i < 256; i++) litLengths[i] = 9;
            for (int i = 256; i < 280; i++) litLengths[i] = 7;
            for (int i = 280; i < 288; i++) litLengths[i] = 8;
            for (int i = 0; i < 32; i++) distLengths[i] = 5;
            if (ABHuffmanBuild(&litHuff, litLengths, 288) != 0 ||
                ABHuffmanBuild(&distHuff, distLengths, 32) != 0) {
                free(out); return NULL;
            }
        } else { // dynamic
            int hlit = ABReadBits(&r, 5);
            int hdist = ABReadBits(&r, 5);
            int hclen = ABReadBits(&r, 4);
            if (hlit < 0 || hdist < 0 || hclen < 0) { free(out); return NULL; }
            hlit += 257; hdist += 1; hclen += 4;
            static const int order[] = {16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15};
            unsigned char codeLengths[19] = {0};
            for (int i = 0; i < hclen; i++) {
                int v = ABReadBits(&r, 3);
                if (v < 0) { free(out); return NULL; }
                codeLengths[order[i]] = (unsigned char)v;
            }
            ABHuffman codeHuff;
            if (ABHuffmanBuild(&codeHuff, codeLengths, 19) != 0) {
                free(out); return NULL;
            }
            unsigned char lengths[288 + 32] = {0};
            int total = hlit + hdist;
            int i = 0;
            while (i < total) {
                int symbol = ABHuffmanDecode(&r, &codeHuff);
                if (symbol < 0) { free(out); return NULL; }
                if (symbol < 16) {
                    lengths[i++] = (unsigned char)symbol;
                } else if (symbol == 16) {
                    if (i == 0) { free(out); return NULL; }
                    int repeat = ABReadBits(&r, 2);
                    if (repeat < 0) { free(out); return NULL; }
                    repeat += 3;
                    if (i + repeat > total) { free(out); return NULL; }
                    while (repeat-- > 0) { lengths[i] = lengths[i - 1]; i++; }
                } else {
                    int repeat = ABReadBits(&r, symbol == 17 ? 3 : 7);
                    if (repeat < 0) { free(out); return NULL; }
                    repeat += (symbol == 17 ? 3 : 11);
                    if (i + repeat > total) { free(out); return NULL; }
                    i += repeat; // lengths 已清零
                }
            }
            if (ABHuffmanBuild(&litHuff, lengths, hlit) != 0 ||
                ABHuffmanBuild(&distHuff, lengths + hlit, hdist) != 0) {
                free(out); return NULL;
            }
        }
        while (1) {
            int symbol = ABHuffmanDecode(&r, &litHuff);
            if (symbol < 0) { free(out); return NULL; }
            if (symbol == 256) break;
            if (symbol < 256) {
                if (outPos >= outCapacity) { free(out); return NULL; }
                out[outPos++] = (unsigned char)symbol;
            } else {
                int index = symbol - 257;
                if (index >= 29) { free(out); return NULL; }
                int len = lengthBase[index];
                if (lengthExtra[index] > 0) {
                    int extra = ABReadBits(&r, lengthExtra[index]);
                    if (extra < 0) { free(out); return NULL; }
                    len += extra;
                }
                int distSymbol = ABHuffmanDecode(&r, &distHuff);
                if (distSymbol < 0 || distSymbol >= 30) { free(out); return NULL; }
                int dist = distBase[distSymbol];
                if (distExtra[distSymbol] > 0) {
                    int extra = ABReadBits(&r, distExtra[distSymbol]);
                    if (extra < 0) { free(out); return NULL; }
                    dist += extra;
                }
                if ((size_t)dist > outPos || outPos + (size_t)len > outCapacity) {
                    free(out); return NULL;
                }
                for (int k = 0; k < len; k++) {
                    out[outPos] = out[outPos - dist];
                    outPos++;
                }
            }
        }
    }
    *outLength = outPos;
    return out;
}
// AB_INFLATE_END

// MARK: - zip 条目读取（只读中央目录，抽单个小文件）

static unsigned ABReadLE16(const unsigned char *p) {
    return p[0] | (p[1] << 8);
}
static unsigned ABReadLE32(const unsigned char *p) {
    return p[0] | (p[1] << 8) | (p[2] << 16) | ((unsigned)p[3] << 24);
}

/// zip 中央目录条目：name -> @{offset, method, compressedSize, size}
static NSDictionary<NSString *, NSDictionary *> *ABZipEntries(NSString *path) {
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return @{};
    unsigned long long fileSize = [handle seekToEndOfFile];
    unsigned long long tailSize = MIN(fileSize, 65557ULL);
    [handle seekToFileOffset:fileSize - tailSize];
    NSData *tail = [handle readDataOfLength:(NSUInteger)tailSize];
    const unsigned char *bytes = tail.bytes;
    NSInteger eocd = -1;
    for (NSInteger i = (NSInteger)tail.length - 22; i >= 0; i--) {
        if (bytes[i] == 'P' && bytes[i + 1] == 'K' &&
            bytes[i + 2] == 5 && bytes[i + 3] == 6) { eocd = i; break; }
    }
    if (eocd < 0) { [handle closeFile]; return @{}; }
    unsigned entryCount = ABReadLE16(bytes + eocd + 10);
    unsigned long long cdOffset = ABReadLE32(bytes + eocd + 16);
    unsigned long long cdSize = ABReadLE32(bytes + eocd + 12);
    if (cdOffset + cdSize > fileSize || cdSize > 64 * 1024 * 1024) {
        [handle closeFile];
        return @{};
    }
    [handle seekToFileOffset:cdOffset];
    NSData *cd = [handle readDataOfLength:(NSUInteger)cdSize];
    [handle closeFile];
    const unsigned char *p = cd.bytes;
    NSUInteger remaining = cd.length;
    NSMutableDictionary *entries = [NSMutableDictionary dictionary];
    for (unsigned i = 0; i < entryCount && remaining >= 46; i++) {
        if (!(p[0] == 'P' && p[1] == 'K' && p[2] == 1 && p[3] == 2)) break;
        unsigned method = ABReadLE16(p + 10);
        unsigned compressedSize = ABReadLE32(p + 20);
        unsigned size = ABReadLE32(p + 24);
        unsigned nameLength = ABReadLE16(p + 28);
        unsigned extraLength = ABReadLE16(p + 30);
        unsigned commentLength = ABReadLE16(p + 32);
        unsigned localOffset = ABReadLE32(p + 42);
        if (46 + nameLength + extraLength + commentLength > remaining) break;
        NSString *name = [[NSString alloc]
            initWithBytes:p + 46 length:nameLength
                 encoding:NSUTF8StringEncoding];
        if (name.length > 0 && compressedSize != 0xFFFFFFFF) {
            entries[name] = @{@"offset": @(localOffset), @"method": @(method),
                              @"compressedSize": @(compressedSize),
                              @"size": @(size)};
        }
        NSUInteger advance = 46 + nameLength + extraLength + commentLength;
        p += advance;
        remaining -= advance;
    }
    return entries;
}

/// 抽取单个条目（上限 32MB，Info.plist/图标足够）；失败 nil
static NSData *ABZipExtract(NSString *path, NSDictionary *entry) {
    unsigned long long offset = [entry[@"offset"] unsignedLongLongValue];
    unsigned method = [entry[@"method"] unsignedIntValue];
    unsigned compressedSize = [entry[@"compressedSize"] unsignedIntValue];
    unsigned size = [entry[@"size"] unsignedIntValue];
    if (size > 32 * 1024 * 1024 || compressedSize > 32 * 1024 * 1024) return nil;
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return nil;
    [handle seekToFileOffset:offset];
    NSData *header = [handle readDataOfLength:30];
    if (header.length < 30) { [handle closeFile]; return nil; }
    const unsigned char *h = header.bytes;
    if (!(h[0] == 'P' && h[1] == 'K' && h[2] == 3 && h[3] == 4)) {
        [handle closeFile];
        return nil;
    }
    unsigned nameLength = ABReadLE16(h + 26);
    unsigned extraLength = ABReadLE16(h + 28);
    [handle seekToFileOffset:offset + 30 + nameLength + extraLength];
    NSData *compressed = [handle readDataOfLength:compressedSize];
    [handle closeFile];
    if (compressed.length != compressedSize) return nil;
    if (method == 0) return compressed;
    if (method != 8) return nil;
    size_t outLength = 0;
    unsigned char *out = ABInflateRaw(compressed.bytes, compressed.length,
                                      size, &outLength);
    if (!out) return nil;
    NSData *result = [NSData dataWithBytes:out length:outLength];
    free(out);
    return result;
}

@implementation ABDownloadedIPA
@end

// MARK: - 下载库

static NSString *ABDownloadString(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return trimmed.length > 0 ? trimmed : nil;
}

NSNotificationName const ABDownloadLibraryDidChangeNotification =
    @"ABDownloadLibraryDidChangeNotification";

@implementation ABDownloadLibrary

+ (NSString *)libraryDirectory {
    NSString *documents = NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [documents stringByAppendingPathComponent:@"Downloads"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir
                            withIntermediateDirectories:YES
                                             attributes:nil error:nil];
    return dir;
}

+ (NSString *)metadataPath {
    return [[self libraryDirectory]
        stringByAppendingPathComponent:@".altbridge-downloads.json"];
}

+ (NSMutableDictionary *)loadMetadata {
    NSData *data = [NSData dataWithContentsOfFile:[self metadataPath]];
    id json = data ? [NSJSONSerialization JSONObjectWithData:data
                                                     options:0 error:nil] : nil;
    return [json isKindOfClass:NSDictionary.class]
        ? [json mutableCopy] : [NSMutableDictionary dictionary];
}

+ (void)saveMetadata:(NSDictionary *)metadata {
    NSData *data = [NSJSONSerialization dataWithJSONObject:metadata
                                                   options:0 error:nil];
    [data writeToFile:[self metadataPath] atomically:YES];
}

+ (NSArray<NSString *> *)ipaFileNames {
    NSArray<NSString *> *names = [NSFileManager.defaultManager
        contentsOfDirectoryAtPath:[self libraryDirectory] error:nil] ?: @[];
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *name in names)
        if ([name.lowercaseString hasSuffix:@".ipa"]) [result addObject:name];
    return result;
}

+ (void)count:(NSInteger *)count totalSize:(long long *)totalSize {
    NSInteger n = 0;
    long long total = 0;
    for (NSString *name in [self ipaFileNames]) {
        NSString *path = [[self libraryDirectory]
            stringByAppendingPathComponent:name];
        NSDictionary *attrs = [NSFileManager.defaultManager
            attributesOfItemAtPath:path error:nil];
        n++;
        total += [attrs[NSFileSize] longLongValue];
    }
    if (count) *count = n;
    if (totalSize) *totalSize = total;
}

+ (nullable NSString *)sha256OfFileAtPath:(NSString *)path {
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return nil;
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    while (YES) {
        @autoreleasepool {
            NSData *chunk = [handle readDataOfLength:1024 * 1024];
            if (chunk.length == 0) break;
            CC_SHA256_Update(&ctx, chunk.bytes, (CC_LONG)chunk.length);
        }
    }
    [handle closeFile];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++)
        [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

/// 解析 IPA 内真实信息写入条目与元数据 dict；解析不到保持原值
+ (void)parseIPAAtPath:(NSString *)path
                  item:(ABDownloadedIPA *)item
              metadata:(NSMutableDictionary *)meta {
    NSDictionary *entries = ABZipEntries(path);
    if (entries.count == 0) return;
    // 主 App 的 Info.plist：Payload/<App>.app/Info.plist，取最短路径
    NSString *plistName = nil;
    for (NSString *name in entries) {
        NSArray<NSString *> *parts = [name componentsSeparatedByString:@"/"];
        if (parts.count == 3 &&
            [parts[0] isEqualToString:@"Payload"] &&
            [parts[1].lowercaseString hasSuffix:@".app"] &&
            [parts[2] isEqualToString:@"Info.plist"]) {
            if (!plistName || name.length < plistName.length) plistName = name;
        }
    }
    if (!plistName) return;
    NSData *plistData = ABZipExtract(path, entries[plistName]);
    id plist = plistData ? [NSPropertyListSerialization
        propertyListWithData:plistData options:0 format:nil error:nil] : nil;
    if (![plist isKindOfClass:NSDictionary.class]) return;
    NSDictionary *info = plist;
    NSString *appDir = plistName.stringByDeletingLastPathComponent;
    NSString *displayName = ABDownloadString(info[@"CFBundleDisplayName"])
        ?: ABDownloadString(info[@"CFBundleName"]);
    if (displayName) { item.appName = displayName; meta[@"appName"] = displayName; }
    NSString *bundleID = ABDownloadString(info[@"CFBundleIdentifier"]);
    if (bundleID) { item.bundleIdentifier = bundleID; meta[@"bundleID"] = bundleID; }
    NSString *version = ABDownloadString(info[@"CFBundleShortVersionString"])
        ?: ABDownloadString(info[@"CFBundleVersion"]);
    if (version) { item.version = version; meta[@"version"] = version; }
    NSString *minOS = ABDownloadString(info[@"MinimumOSVersion"]);
    if (minOS) { item.minimumOSVersion = minOS; meta[@"minOS"] = minOS; }
    // 图标：CFBundleIcons 声明名优先，其次 AppIcon* 散装图，取最大文件
    NSMutableArray<NSString *> *iconBases = [NSMutableArray array];
    id icons = info[@"CFBundleIcons"];
    if ([icons isKindOfClass:NSDictionary.class]) {
        id primary = icons[@"CFBundlePrimaryIcon"];
        if ([primary isKindOfClass:NSDictionary.class]) {
            id files = primary[@"CFBundleIconFiles"];
            if ([files isKindOfClass:NSArray.class])
                for (id file in files) {
                    NSString *base = ABDownloadString(file);
                    if (base) [iconBases addObject:base.lastPathComponent];
                }
            NSString *iconName = ABDownloadString(primary[@"CFBundleIconName"]);
            if (iconName) [iconBases addObject:iconName];
        }
    }
    NSString *bestIcon = nil;
    unsigned bestSize = 0;
    for (NSString *name in entries) {
        if (![name hasPrefix:[appDir stringByAppendingString:@"/"]]) continue;
        NSString *file = name.lastPathComponent;
        if (![file.lowercaseString hasSuffix:@".png"]) continue;
        if ([name componentsSeparatedByString:@"/"].count != 3) continue;
        BOOL declared = NO;
        for (NSString *base in iconBases)
            if ([file hasPrefix:base]) { declared = YES; break; }
        BOOL loose = [file.lowercaseString hasPrefix:@"appicon"];
        if (!declared && !loose) continue;
        unsigned size = [entries[name][@"size"] unsignedIntValue];
        // 声明图标优先于散装猜测；同类取最大（通常分辨率最高）
        unsigned score = size + (declared ? 1u << 24 : 0);
        if (score > bestSize) { bestSize = score; bestIcon = name; }
    }
    if (bestIcon) {
        NSData *iconData = ABZipExtract(path, entries[bestIcon]);
        if (iconData.length > 0 &&
            [UIImage imageWithData:iconData]) {
            NSString *iconDir = [[self libraryDirectory]
                stringByAppendingPathComponent:@".icons"];
            [NSFileManager.defaultManager createDirectoryAtPath:iconDir
                                    withIntermediateDirectories:YES
                                                     attributes:nil error:nil];
            NSString *iconPath = [iconDir stringByAppendingPathComponent:
                [item.fileName.stringByDeletingPathExtension
                    stringByAppendingPathExtension:@"png"]];
            if ([iconData writeToFile:iconPath atomically:YES]) {
                item.iconPath = iconPath;
                meta[@"icon"] = iconPath.lastPathComponent;
            }
        }
    }
    meta[@"parsed"] = @YES;
}

+ (ABDownloadedIPA *)itemForFileName:(NSString *)fileName
                            metadata:(NSDictionary *)metadata {
    NSString *path = [[self libraryDirectory]
        stringByAppendingPathComponent:fileName];
    NSDictionary *attrs = [NSFileManager.defaultManager
        attributesOfItemAtPath:path error:nil];
    if (!attrs) return nil;
    NSDictionary *meta = [metadata[fileName]
        isKindOfClass:NSDictionary.class] ? metadata[fileName] : @{};
    ABDownloadedIPA *item = [ABDownloadedIPA new];
    item.fileName = fileName;
    item.filePath = path;
    item.size = [attrs[NSFileSize] longLongValue];
    double downloadedAt = [meta[@"downloadedAt"] doubleValue];
    item.downloadedAt = downloadedAt > 0
        ? [NSDate dateWithTimeIntervalSince1970:downloadedAt]
        : attrs[NSFileModificationDate];
    item.appName = ABDownloadString(meta[@"appName"]);
    item.bundleIdentifier = ABDownloadString(meta[@"bundleID"]);
    item.version = ABDownloadString(meta[@"version"]);
    item.minimumOSVersion = ABDownloadString(meta[@"minOS"]);
    item.sha256Verified = [meta[@"verified"] boolValue];
    item.sourceURL = ABDownloadString(meta[@"sourceURL"]);
    item.sha256 = ABDownloadString(meta[@"sha256"]);
    NSString *icon = ABDownloadString(meta[@"icon"]);
    if (icon) {
        NSString *iconPath = [[[self libraryDirectory]
            stringByAppendingPathComponent:@".icons"]
            stringByAppendingPathComponent:icon];
        if ([NSFileManager.defaultManager fileExistsAtPath:iconPath])
            item.iconPath = iconPath;
    }
    return item;
}

+ (void)loadItemsWithCompletion:(void (^)(NSArray<ABDownloadedIPA *> *))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableDictionary *metadata = [self loadMetadata];
        NSMutableArray<ABDownloadedIPA *> *items = [NSMutableArray array];
        BOOL metadataChanged = NO;
        for (NSString *fileName in [self ipaFileNames]) {
            ABDownloadedIPA *item = [self itemForFileName:fileName
                                                 metadata:metadata];
            if (!item) continue;
            NSDictionary *meta = metadata[fileName];
            if (![meta isKindOfClass:NSDictionary.class] ||
                ![meta[@"parsed"] boolValue]) {
                NSMutableDictionary *mutableMeta =
                    [meta isKindOfClass:NSDictionary.class]
                        ? [meta mutableCopy] : [NSMutableDictionary dictionary];
                [self parseIPAAtPath:item.filePath item:item
                            metadata:mutableMeta];
                metadata[fileName] = mutableMeta;
                metadataChanged = YES;
            }
            [items addObject:item];
        }
        // 元数据里已不存在的文件清掉
        NSSet *existing = [NSSet setWithArray:[self ipaFileNames]];
        for (NSString *key in metadata.allKeys)
            if (![existing containsObject:key]) {
                [metadata removeObjectForKey:key];
                metadataChanged = YES;
            }
        if (metadataChanged) [self saveMetadata:metadata];
        [items sortUsingComparator:^NSComparisonResult(ABDownloadedIPA *a,
                                                       ABDownloadedIPA *b) {
            return [b.downloadedAt compare:a.downloadedAt ?: NSDate.distantPast];
        }];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(items); });
    });
}

+ (ABDownloadedIPA *)storeDownloadedFileAtURL:(NSURL *)location
                                         name:(NSString *)name
                               expectedSHA256:(NSString *)expectedSHA256
                                      appName:(NSString *)appName
                                      version:(NSString *)version
                                    sourceURL:(NSString *)sourceURL
                                        error:(NSError **)error {
    NSString *fileName = ABDownloadString(name).lastPathComponent;
    if (fileName.length == 0) fileName = location.lastPathComponent;
    if (![fileName.lowercaseString hasSuffix:@".ipa"])
        fileName = [fileName stringByAppendingString:@".ipa"];
    NSString *actualSHA256 = [self sha256OfFileAtPath:location.path];
    NSString *expected = ABDownloadString(expectedSHA256);
    expected = [expected stringByReplacingOccurrencesOfString:@"sha256:"
                                                    withString:@""].lowercaseString;
    BOOL verified = NO;
    if (expected.length == 64) {
        if (![actualSHA256 isEqualToString:expected]) {
            if (error) *error = [NSError errorWithDomain:@"ABDownloadLibrary"
                code:-2 userInfo:@{NSLocalizedDescriptionKey:
                    @"SHA256 校验不通过，文件可能损坏或被篡改，已丢弃"}];
            return nil;
        }
        verified = YES;
    }
    NSString *dir = [self libraryDirectory];
    NSString *destPath = [dir stringByAppendingPathComponent:fileName];
    // 同名已存在：内容相同直接替换（刷新时间），不同则另存 -2/-3 不覆盖旧版
    if ([NSFileManager.defaultManager fileExistsAtPath:destPath]) {
        NSString *existingSHA = [self sha256OfFileAtPath:destPath];
        if (![existingSHA isEqualToString:actualSHA256]) {
            NSString *base = fileName.stringByDeletingPathExtension;
            for (NSInteger i = 2; ; i++) {
                NSString *candidate = [NSString stringWithFormat:
                    @"%@-%ld.ipa", base, (long)i];
                NSString *candidatePath =
                    [dir stringByAppendingPathComponent:candidate];
                if (![NSFileManager.defaultManager
                        fileExistsAtPath:candidatePath]) {
                    fileName = candidate;
                    destPath = candidatePath;
                    break;
                }
                if ([[self sha256OfFileAtPath:candidatePath]
                        isEqualToString:actualSHA256]) {
                    fileName = candidate;
                    destPath = candidatePath;
                    break;
                }
            }
        }
    }
    [NSFileManager.defaultManager removeItemAtPath:destPath error:nil];
    NSError *moveError = nil;
    if (![NSFileManager.defaultManager moveItemAtURL:location
        toURL:[NSURL fileURLWithPath:destPath] error:&moveError]) {
        // 跨卷移动失败时复制
        if (![NSFileManager.defaultManager copyItemAtURL:location
            toURL:[NSURL fileURLWithPath:destPath] error:&moveError]) {
            if (error) *error = moveError;
            return nil;
        }
    }
    NSMutableDictionary *metadata = [self loadMetadata];
    NSMutableDictionary *meta = [NSMutableDictionary dictionary];
    meta[@"downloadedAt"] = @([NSDate date].timeIntervalSince1970);
    if (actualSHA256) meta[@"sha256"] = actualSHA256;
    meta[@"verified"] = @(verified);
    if (ABDownloadString(appName)) meta[@"appName"] = appName;
    if (ABDownloadString(version)) meta[@"version"] = version;
    if (ABDownloadString(sourceURL)) meta[@"sourceURL"] = sourceURL;
    ABDownloadedIPA *item = [ABDownloadedIPA new];
    item.fileName = fileName;
    item.filePath = destPath;
    item.appName = ABDownloadString(appName);
    item.version = ABDownloadString(version);
    item.sourceURL = ABDownloadString(sourceURL);
    item.sha256 = actualSHA256;
    item.sha256Verified = verified;
    item.downloadedAt = [NSDate date];
    NSDictionary *attrs = [NSFileManager.defaultManager
        attributesOfItemAtPath:destPath error:nil];
    item.size = [attrs[NSFileSize] longLongValue];
    [self parseIPAAtPath:destPath item:item metadata:meta];
    metadata[fileName] = meta;
    [self saveMetadata:metadata];
    if (ABDownloadString(sourceURL)) [self recordDownloadedSourceURL:sourceURL];
    return item;
}

/// 下载历史（直链集合，删文件不删历史）：「下过删了→重新获取」判定
+ (void)recordDownloadedSourceURL:(NSString *)sourceURL {
    if (sourceURL.length == 0) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableArray *history =
        [[defaults arrayForKey:@"ab.downloadHistoryURLs"] mutableCopy]
            ?: [NSMutableArray array];
    if ([history containsObject:sourceURL]) return;
    [history addObject:sourceURL];
    // 只留最近 500 条，防无限膨胀
    while (history.count > 500) [history removeObjectAtIndex:0];
    [defaults setObject:history forKey:@"ab.downloadHistoryURLs"];
}

+ (BOOL)hasDownloadedSourceURL:(NSString *)sourceURL {
    if (sourceURL.length == 0) return NO;
    NSArray *history = [NSUserDefaults.standardUserDefaults
        arrayForKey:@"ab.downloadHistoryURLs"];
    if ([history containsObject:sourceURL]) return YES;
    // 历史功能上线前下载的：库里还有文件就算下过，顺带补记，
    // 之后删掉也能判定「重新获取」
    if ([self itemForSourceURL:sourceURL]) {
        [self recordDownloadedSourceURL:sourceURL];
        return YES;
    }
    return NO;
}

+ (nullable ABDownloadedIPA *)latestItemForBundleIdentifier:(NSString *)bundleIdentifier
                                                    appName:(NSString *)appName {
    NSDictionary *metadata = [self loadMetadata];
    ABDownloadedIPA *best = nil;
    for (NSString *fileName in metadata) {
        NSDictionary *meta = metadata[fileName];
        if (![meta isKindOfClass:NSDictionary.class]) continue;
        BOOL match = (bundleIdentifier.length > 0 &&
            [ABDownloadString(meta[@"bundleID"]) isEqualToString:bundleIdentifier]) ||
            (appName.length > 0 &&
             [ABDownloadString(meta[@"appName"]) isEqualToString:appName]);
        if (!match) continue;
        ABDownloadedIPA *item = [self itemForFileName:fileName
                                             metadata:metadata];
        if (!item) continue;
        if (!best || [item.downloadedAt compare:best.downloadedAt]
                == NSOrderedDescending)
            best = item;
    }
    return best;
}

+ (nullable ABDownloadedIPA *)itemForSourceURL:(nullable NSString *)sourceURL {
    if (sourceURL.length == 0) return nil;
    // 元数据按文件修改时间缓存，列表滚动反复查不重复读盘
    static NSDictionary *cachedMetadata;
    static NSDate *cachedDate;
    NSString *path = [self metadataPath];
    NSDate *modified = [NSFileManager.defaultManager
        attributesOfItemAtPath:path error:nil][NSFileModificationDate];
    NSDictionary *metadata;
    @synchronized (self) {
        if (!cachedMetadata || ![modified isEqualToDate:cachedDate]) {
            cachedMetadata = [self loadMetadata];
            cachedDate = modified;
        }
        metadata = cachedMetadata;
    }
    for (NSString *fileName in metadata) {
        NSDictionary *meta = metadata[fileName];
        if (![meta isKindOfClass:NSDictionary.class]) continue;
        if (![ABDownloadString(meta[@"sourceURL"]) isEqualToString:sourceURL])
            continue;
        NSString *filePath = [[self libraryDirectory]
            stringByAppendingPathComponent:fileName];
        if (![NSFileManager.defaultManager fileExistsAtPath:filePath])
            continue;
        ABDownloadedIPA *item = [ABDownloadedIPA new];
        item.fileName = fileName;
        item.filePath = filePath;
        item.appName = ABDownloadString(meta[@"appName"]);
        item.version = ABDownloadString(meta[@"version"]);
        item.sourceURL = sourceURL;
        return item;
    }
    return nil;
}

+ (BOOL)deleteItem:(ABDownloadedIPA *)item {
    // 删文件不删下载历史：按钮据此显示「重新获取」而非「获取」
    if (item.sourceURL.length > 0)
        [self recordDownloadedSourceURL:item.sourceURL];
    BOOL ok = [NSFileManager.defaultManager
        removeItemAtPath:item.filePath error:nil];
    if (item.iconPath)
        [NSFileManager.defaultManager removeItemAtPath:item.iconPath error:nil];
    NSMutableDictionary *metadata = [self loadMetadata];
    [metadata removeObjectForKey:item.fileName];
    [self saveMetadata:metadata];
    [NSNotificationCenter.defaultCenter
        postNotificationName:ABDownloadLibraryDidChangeNotification object:nil];
    return ok;
}

+ (NSInteger)cleanOldVersionsOfItems:(NSArray<ABDownloadedIPA *> *)items {
    // 同一应用（BundleID 优先，无则应用名）只留最新下载的一份
    NSMutableDictionary<NSString *, ABDownloadedIPA *> *newest =
        [NSMutableDictionary dictionary];
    for (ABDownloadedIPA *item in items) {
        NSString *key = item.bundleIdentifier ?: item.appName;
        if (key.length == 0) continue;
        ABDownloadedIPA *kept = newest[key];
        if (!kept ||
            [item.downloadedAt compare:kept.downloadedAt] == NSOrderedDescending)
            newest[key] = item;
    }
    NSInteger deleted = 0;
    for (ABDownloadedIPA *item in items) {
        NSString *key = item.bundleIdentifier ?: item.appName;
        if (key.length == 0) continue;
        if (newest[key] != item && [self deleteItem:item]) deleted++;
    }
    return deleted;
}

+ (NSInteger)deleteAllItems:(NSArray<ABDownloadedIPA *> *)items {
    NSInteger deleted = 0;
    for (ABDownloadedIPA *item in items)
        if ([self deleteItem:item]) deleted++;
    return deleted;
}

@end

// MARK: - 已下载列表页

@interface ABDownloadsViewController ()
@property (nonatomic, strong) NSArray<ABDownloadedIPA *> *items;
@property (nonatomic, strong) NSArray<NSDictionary *> *incomplete;
@end

@implementation ABDownloadsViewController

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [ABTheme applyReadableWidthToTableView:self.tableView];
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"已下载";
    self.navigationItem.largeTitleDisplayMode =
        UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView.separatorColor = UIColor.separatorColor;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72;
    UIBarButtonItem *menu = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"]
                 menu:[self cleanupMenu]];
    menu.accessibilityLabel = @"下载库操作";
    self.navigationItem.rightBarButtonItem = menu;
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(reload)
            name:@"ABDownloadStateDidChangeNotification" object:nil];
    [self reload];
}

- (UIMenu *)cleanupMenu {
    __weak typeof(self) weakSelf = self;
    UIDeferredMenuElement *batch = [UIDeferredMenuElement
        elementWithUncachedProvider:
            ^(void (^completion)(NSArray<UIMenuElement *> *)) {
        NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
        NSArray *incomplete = [ABIPAShare incompleteDownloads];
        BOOL anyRunning = NO, anyPaused = NO;
        for (NSDictionary *record in incomplete) {
            if ([record[@"running"] boolValue]) anyRunning = YES;
            else anyPaused = YES;
        }
        if (anyRunning)
            [items addObject:[UIAction actionWithTitle:@"全部暂停"
                image:[UIImage systemImageNamed:@"pause.circle"]
                identifier:nil handler:^(__kindof UIAction *action) {
                    [ABIPAShare pauseAllDownloads];
                }]];
        if (anyPaused)
            [items addObject:[UIAction actionWithTitle:@"全部继续"
                image:[UIImage systemImageNamed:@"play.circle"]
                identifier:nil handler:^(__kindof UIAction *action) {
                    [ABIPAShare resumeAllDownloadsFromViewController:weakSelf];
                }]];
        if (incomplete.count > 0) {
            UIAction *cancelAll = [UIAction
                actionWithTitle:@"全部取消未完成下载"
                image:[UIImage systemImageNamed:@"xmark.circle"]
                identifier:nil handler:^(__kindof UIAction *action) {
                    [weakSelf ab_confirmTitle:@"全部取消未完成下载？"
                        message:[NSString stringWithFormat:
                            @"将取消 %lu 个未完成下载，已下载部分会被删除，无法恢复。",
                            (unsigned long)weakSelf.incomplete.count]
                        actionTitle:@"全部取消" destructive:YES handler:^{
                            [ABIPAShare deleteAllIncompleteDownloads];
                            [weakSelf reload];
                        }];
                }];
            cancelAll.attributes = UIMenuElementAttributesDestructive;
            [items addObject:cancelAll];
        }
        completion(items);
    }];
    UIAction *cleanOld = [UIAction actionWithTitle:@"清理旧版本"
        image:[UIImage systemImageNamed:@"clock.arrow.circlepath"]
        identifier:nil handler:^(__kindof UIAction *action) {
            [weakSelf cleanOldVersions];
        }];
    cleanOld.attributes = UIMenuElementAttributesDestructive;
    UIAction *deleteAll = [UIAction actionWithTitle:@"全部删除"
        image:[UIImage systemImageNamed:@"trash"] identifier:nil
        handler:^(__kindof UIAction *action) { [weakSelf deleteAll]; }];
    deleteAll.attributes = UIMenuElementAttributesDestructive;
    return [UIMenu menuWithTitle:@""
                        children:@[batch, cleanOld, deleteAll]];
}

- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reload];
}
- (void)reload {
    self.incomplete = [ABIPAShare incompleteDownloads];
    __weak typeof(self) weakSelf = self;
    [ABDownloadLibrary loadItemsWithCompletion:^(NSArray<ABDownloadedIPA *> *items) {
        weakSelf.items = items;
        [weakSelf.tableView reloadData];
        [weakSelf updateHeader];
    }];
}

- (void)updateHeader {
    if (self.items.count == 0 && self.incomplete.count == 0) {
        ABEmptyView *empty = [[ABEmptyView alloc]
            initWithSymbol:@"arrow.down.circle"
                     title:@"还没有下载的 IPA"
                   message:@"在商店点「获取」，选择下载到本地后会出现在这里。"
               actionTitle:@"去商店逛逛"];
        __weak typeof(self) weakSelf = self;
        empty.actionHandler = ^{
            [ABTheme selectionHaptic];
            weakSelf.tabBarController.selectedIndex = 0;
            [weakSelf.navigationController popToRootViewControllerAnimated:YES];
        };
        self.tableView.backgroundView = empty;
        self.tableView.tableHeaderView = nil;
        return;
    }
    self.tableView.backgroundView = nil;
    long long total = 0;
    for (ABDownloadedIPA *item in self.items) total += item.size;
    UILabel *header = [[UILabel alloc] initWithFrame:CGRectMake(
        16, 0, self.tableView.bounds.size.width - 32, 36)];
    header.text = [NSString stringWithFormat:@"%lu 个 IPA · 共 %@",
        (unsigned long)self.items.count, [ABTheme formatBytes:total]];
    header.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    header.textColor = ABTheme.secondaryTextColor;
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(
        0, 0, self.tableView.bounds.size.width, 36)];
    [wrap addSubview:header];
    self.tableView.tableHeaderView = wrap;
}

- (void)cleanOldVersions {
    __weak typeof(self) weakSelf = self;
    [self ab_confirmTitle:@"清理旧版本？"
        message:@"每个应用只保留最新下载的版本，其余旧版本 IPA 将被删除，无法恢复。"
        actionTitle:@"清理" destructive:YES handler:^{
            [weakSelf performCleanOldVersions];
        }];
}

- (void)performCleanOldVersions {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSInteger deleted =
            [ABDownloadLibrary cleanOldVersionsOfItems:weakSelf.items];
        dispatch_async(dispatch_get_main_queue(), ^{
            [ABToast show:deleted > 0
                ? [NSString stringWithFormat:@"已清理 %ld 个旧版本", (long)deleted]
                : @"没有可清理的旧版本" inView:weakSelf.view];
            [weakSelf reload];
        });
    });
}

- (void)deleteAll {
    if (self.items.count == 0) return;
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"全部删除？"
        message:[NSString stringWithFormat:@"将删除已下载的 %lu 个 IPA，无法恢复。",
            (unsigned long)self.items.count]
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
        style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"全部删除"
        style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *action) {
            dispatch_async(dispatch_get_global_queue(
                QOS_CLASS_USER_INITIATED, 0), ^{
                [ABDownloadLibrary deleteAllItems:weakSelf.items];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weakSelf reload];
                });
            });
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)presentNodeSwitchForRecord:(NSDictionary *)record {
    __weak typeof(self) weakSelf = self;
    [ABMirror fetchMirrorListForce:NO
        completion:^(NSArray<NSDictionary *> *mirrors, NSError *error) {
        UIAlertController *sheet = [UIAlertController
            alertControllerWithTitle:@"切换加速节点"
            message:@"已下载部分保留，换节点继续下载"
            preferredStyle:UIAlertControllerStyleActionSheet];
        [sheet addAction:[UIAlertAction actionWithTitle:@"直连（原始链接）"
            style:UIAlertActionStyleDefault
            handler:^(UIAlertAction *action) {
                [ABIPAShare switchDownloadForKey:record[@"key"]
                                        toPrefix:nil];
                [weakSelf reload];
            }]];
        NSInteger shown = 0;
        for (NSDictionary *mirror in mirrors) {
            if (shown++ >= 8) break;
            NSString *base = mirror[@"base"];
            NSString *host = [NSURL URLWithString:base].host ?: base;
            [sheet addAction:[UIAlertAction
                actionWithTitle:[NSString stringWithFormat:@"镜像 %@", host]
                style:UIAlertActionStyleDefault
                handler:^(UIAlertAction *action) {
                    [ABIPAShare switchDownloadForKey:record[@"key"]
                                            toPrefix:base];
                    [weakSelf reload];
                }]];
        }
        [sheet addAction:[UIAlertAction actionWithTitle:@"取消"
            style:UIAlertActionStyleCancel handler:nil]];
        sheet.popoverPresentationController.sourceView = weakSelf.view;
        sheet.popoverPresentationController.sourceRect = CGRectMake(
            CGRectGetMidX(weakSelf.view.bounds),
            CGRectGetMidY(weakSelf.view.bounds), 1, 1);
        [weakSelf presentViewController:sheet animated:YES completion:nil];
    }];
}

- (void)shareItem:(ABDownloadedIPA *)item {
    UIActivityViewController *share = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:item.filePath]]
        applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    share.popoverPresentationController.sourceRect = CGRectMake(
        CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    [self presentViewController:share animated:YES completion:nil];
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.incomplete.count > 0 ? 2 : 1;
}
- (NSString *)tableView:(UITableView *)tableView
    titleForHeaderInSection:(NSInteger)section {
    if (self.incomplete.count > 0)
        return section == 0 ? @"未完成下载（可断点续传）" : @"已下载";
    return nil;
}
- (BOOL)isIncompleteSection:(NSInteger)section {
    return self.incomplete.count > 0 && section == 0;
}
- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    return [self isIncompleteSection:section]
        ? (NSInteger)self.incomplete.count : (NSInteger)self.items.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView
        dequeueReusableCellWithIdentifier:@"download"];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleSubtitle
          reuseIdentifier:@"download"];
        cell.separatorInset = UIEdgeInsetsMake(0, 76, 0, 0);
    }
    if ([self isIncompleteSection:indexPath.section]) {
        NSDictionary *record = self.incomplete[indexPath.row];
        UIListContentConfiguration *content =
            [UIListContentConfiguration subtitleCellConfiguration];
        NSString *name = [record[@"appName"] length] > 0
            ? record[@"appName"]
            : [record[@"fileName"] stringByDeletingPathExtension];
        content.text = name;
        content.textProperties.font = [UIFontMetrics.defaultMetrics scaledFontForFont:
            [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]];
        long percent = lround([record[@"progress"] doubleValue] * 100);
        NSMutableArray *parts = [NSMutableArray array];
        if ([record[@"version"] length] > 0)
            [parts addObject:[NSString stringWithFormat:@"v%@",
                record[@"version"]]];
        long long written = [record[@"written"] longLongValue];
        long long expected = [record[@"expected"] longLongValue];
        if (expected > 0)
            [parts addObject:[NSString stringWithFormat:@"%@ / %@",
                [ABTheme formatBytes:written],
                [ABTheme formatBytes:expected]]];
        if ([record[@"running"] boolValue]) {
            double speed = [record[@"speed"] doubleValue];
            [parts addObject:speed > 1024
                ? [NSString stringWithFormat:@"正在下载 %ld%% · %@/s",
                      percent, [ABTheme formatBytes:(long long)speed]]
                : [NSString stringWithFormat:@"正在下载 %ld%%", percent]];
        } else {
            [parts addObject:[NSString stringWithFormat:
                @"已暂停 %ld%% · 点按继续", percent]];
        }
        content.secondaryText = [parts componentsJoinedByString:@" · "];
        content.secondaryTextProperties.color = ABTheme.secondaryTextColor;
        content.image = [UIImage systemImageNamed:
            [record[@"running"] boolValue]
                ? @"arrow.down.circle.fill" : @"pause.circle.fill"];
        content.imageProperties.tintColor = [UIColor systemBlueColor];
        content.imageProperties.maximumSize = CGSizeMake(48, 48);
        content.imageProperties.reservedLayoutSize = CGSizeMake(48, 48);
        cell.contentConfiguration = content;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    ABDownloadedIPA *item = self.items[indexPath.row];
    UIListContentConfiguration *content =
        [UIListContentConfiguration subtitleCellConfiguration];
    content.text = item.appName ?: item.fileName.stringByDeletingPathExtension;
    content.textProperties.font = [UIFontMetrics.defaultMetrics scaledFontForFont:
        [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (item.version.length > 0)
        [parts addObject:[NSString stringWithFormat:@"v%@", item.version]];
    [parts addObject:[ABTheme formatBytes:item.size]];
    if (item.downloadedAt)
        [parts addObject:[ABTheme formatRelativeDate:item.downloadedAt]];
    if (item.minimumOSVersion.length > 0)
        [parts addObject:[NSString stringWithFormat:
            @"iOS %@+", item.minimumOSVersion]];
    if (item.sha256Verified) [parts addObject:@"已校验"];
    content.secondaryText = [parts componentsJoinedByString:@" · "];
    content.secondaryTextProperties.color = ABTheme.secondaryTextColor;
    content.imageProperties.maximumSize = CGSizeMake(48, 48);
    content.imageProperties.reservedLayoutSize = CGSizeMake(48, 48);
    content.imageProperties.cornerRadius = 48 * 0.225;
    UIImage *icon = item.iconPath
        ? [UIImage imageWithContentsOfFile:item.iconPath] : nil;
    content.image = icon ?: [UIImage systemImageNamed:@"app.fill"];
    if (!icon) content.imageProperties.tintColor = UIColor.tertiaryLabelColor;
    cell.contentConfiguration = content;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView
didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self isIncompleteSection:indexPath.section]) {
        NSDictionary *record = self.incomplete[indexPath.row];
        if ([record[@"running"] boolValue])
            [ABIPAShare cancelDownloadForKey:record[@"key"]];
        else
            [ABIPAShare resumeDownloadForKey:record[@"key"]
                          fromViewController:self];
        return;
    }
    [self shareItem:self.items[indexPath.row]];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if ([self isIncompleteSection:indexPath.section]) {
        NSDictionary *record = self.incomplete[indexPath.row];
        __weak typeof(self) weakSelf = self;
        UIContextualAction *delete = [UIContextualAction
            contextualActionWithStyle:UIContextualActionStyleDestructive
            title:@"删除" handler:^(UIContextualAction *action, UIView *view,
                                    void (^completion)(BOOL)) {
                [ABIPAShare deleteIncompleteDownloadForKey:record[@"key"]];
                [weakSelf reload];
                completion(YES);
            }];
        UISwipeActionsConfiguration *swipeConfig =
            [UISwipeActionsConfiguration configurationWithActions:@[delete]];
        // 破坏性操作不全滑直接执行，避免误滑删除
        swipeConfig.performsFirstActionWithFullSwipe = NO;
        return swipeConfig;
    }
    ABDownloadedIPA *item = self.items[indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *delete = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
        title:@"删除" handler:^(UIContextualAction *action, UIView *view,
                                void (^completion)(BOOL)) {
            dispatch_async(dispatch_get_global_queue(
                QOS_CLASS_USER_INITIATED, 0), ^{
                [ABDownloadLibrary deleteItem:item];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weakSelf reload];
                    completion(YES);
                });
            });
        }];
    UISwipeActionsConfiguration *swipeConfig =
            [UISwipeActionsConfiguration configurationWithActions:@[delete]];
        // 破坏性操作不全滑直接执行，避免误滑删除
        swipeConfig.performsFirstActionWithFullSwipe = NO;
        return swipeConfig;
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    if ([self isIncompleteSection:indexPath.section]) {
        NSDictionary *record = self.incomplete[indexPath.row];
        __weak typeof(self) weakSelf = self;
        return [UIContextMenuConfiguration configurationWithIdentifier:nil
            previewProvider:nil
            actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
                NSMutableArray<UIMenuElement *> *actions =
                    [NSMutableArray array];
                BOOL running = [record[@"running"] boolValue];
                [actions addObject:[UIAction
                    actionWithTitle:running ? @"暂停" : @"继续下载"
                    image:[UIImage systemImageNamed:running
                        ? @"pause.circle" : @"play.circle"]
                    identifier:nil handler:^(__kindof UIAction *action) {
                        if (running)
                            [ABIPAShare cancelDownloadForKey:record[@"key"]];
                        else
                            [ABIPAShare resumeDownloadForKey:record[@"key"]
                                          fromViewController:weakSelf];
                    }]];
                if ([ABMirror isProxiableURLString:record[@"originalURL"]])
                    [actions addObject:[UIAction
                        actionWithTitle:@"切换加速节点"
                        image:[UIImage systemImageNamed:@"arrow.triangle.swap"]
                        identifier:nil handler:^(__kindof UIAction *action) {
                            [weakSelf presentNodeSwitchForRecord:record];
                        }]];
                UIAction *delete = [UIAction actionWithTitle:@"删除"
                    image:[UIImage systemImageNamed:@"trash"] identifier:nil
                    handler:^(__kindof UIAction *action) {
                        [ABIPAShare
                            deleteIncompleteDownloadForKey:record[@"key"]];
                        [weakSelf reload];
                    }];
                delete.attributes = UIMenuElementAttributesDestructive;
                [actions addObject:delete];
                return [UIMenu menuWithTitle:record[@"fileName"] ?: @""
                                   children:actions];
            }];
    }
    ABDownloadedIPA *item = self.items[indexPath.row];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
            NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
            [actions addObject:[UIAction actionWithTitle:@"分享 IPA"
                image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                identifier:nil handler:^(__kindof UIAction *action) {
                    [weakSelf shareItem:item];
                }]];
            // 本地已下载文件只通过系统分享操作，不再提供导入 LCSign
            // （LCSign 传链接入口在获取/详情等下载前位置）
            UIAction *delete = [UIAction actionWithTitle:@"删除"
                image:[UIImage systemImageNamed:@"trash"] identifier:nil
                handler:^(__kindof UIAction *action) {
                    dispatch_async(dispatch_get_global_queue(
                        QOS_CLASS_USER_INITIATED, 0), ^{
                        [ABDownloadLibrary deleteItem:item];
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [weakSelf reload];
                        });
                    });
                }];
            delete.attributes = UIMenuElementAttributesDestructive;
            [actions addObject:delete];
            return [UIMenu menuWithTitle:item.fileName children:actions];
        }];
}

@end
