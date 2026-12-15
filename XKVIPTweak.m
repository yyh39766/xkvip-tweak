//
//  XKVIPTweak.m
//  小星空 3.2.0 (com.orderorigins.LittleStarrySky) VIP 字段注入插件
//  适用于 TrollStore / TrollFools —— 无越狱、无 Substrate 依赖
//
//  原理：
//   +load 时用 method_exchangeImplementations 交换 NSJSONSerialization 的
//   +JSONObjectWithData:options:error:，对解析结果做「深可变拷贝 + 递归改写」
//  后返回。App 用 SwiftyJSON/ObjectMapper，底层都走这个 API。
//
//  编译：见同目录 Makefile（需 macOS + iPhoneOS SDK）
//  注入：TrollStore 装 App → TrollFools 选 App → 注入 libXKVIPTweak.dylib
//

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <stdarg.h>

#pragma mark - 配置：要强制的字段值

static NSDictionary<NSString *, NSNumber *> *XKForceNumbers(void) {
    static NSDictionary *d;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        d = @{
            @"vipStatus":          @2,   // VIPStatus: none=0 / vip=1 / svip=2
            @"vipStatusPublish":   @2,
            @"vipType":            @2,
            @"vipLevel":           @99,
            @"vipGrade":           @99,
            @"level":              @99,
            @"growthValue":        @999999,
            @"nextLevel":          @999999,
            @"receiveCount":       @999999,
            @"sendCount":          @999999,
            @"callBackCount":      @999999
        };
    });
    return d;
}

static NSDictionary<NSString *, NSNumber *> *XKForceBools(void) {
    static NSDictionary *d;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        d = @{
            @"isVip":               @YES,
            @"isSvip":              @YES,
            @"meIsVipOrSvip":       @YES,
            @"normalVipTurnOn":     @YES,
            @"svipTurnOn":          @YES,
            @"vip_sign_turned_on":  @YES,
            @"svip_sign_turned_on": @YES,
            @"vipReadyForOnline":   @YES,
            @"isLoaded":            @YES
        };
    });
    return d;
}

static NSDictionary<NSString *, NSString *> *XKForceStrings(void) {
    static NSDictionary *d;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        d = @{
            @"vipStatus":  @"svip",
            @"vipType":    @"svip",
            @"identify":   @"svip",
            @"paymentType":@"svip"
        };
    });
    return d;
}

#pragma mark - 日志

static void XKLog(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSLog(@"[XKVIP] %@", msg);
}

#pragma mark - 递归深拷贝 + 改写（返回新对象，不修改原对象）

// 返回改写后的对象；changed 指示是否命中任一字段
static id XKPatchObject(id obj, NSUInteger depth, BOOL *changed) {
    if (depth > 12) return obj;          // 防循环/过深

    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)obj;
        NSMutableDictionary *out = [NSMutableDictionary dictionaryWithCapacity:dict.count];

        for (NSString *key in dict) {
            id val = [dict objectForKey:key];
            id newVal = val;

            NSNumber *num = XKForceNumbers()[key];
            NSNumber *bol = XKForceBools()[key];
            NSString *str = XKForceStrings()[key];

            if (num && [val isKindOfClass:[NSNumber class]]) {
                newVal = num;
                *changed = YES;
                XKLog(@"patch %@ = %@ (was %@)", key, num, val);
            } else if (bol && [val isKindOfClass:[NSNumber class]]) {
                newVal = bol;
                *changed = YES;
                XKLog(@"patch %@ = YES", key);
            } else if (str && [val isKindOfClass:[NSString class]]) {
                newVal = str;
                *changed = YES;
                XKLog(@"patch %@ = %@ (was %@)", key, str, val);
            } else if ([val isKindOfClass:[NSDictionary class]] ||
                       [val isKindOfClass:[NSArray class]]) {
                BOOL subChanged = NO;
                newVal = XKPatchObject(val, depth + 1, &subChanged);
                if (subChanged) *changed = YES;
            }
            [out setObject:newVal forKey:key];
        }
        return out;
    }

    if ([obj isKindOfClass:[NSArray class]]) {
        NSArray *arr = (NSArray *)obj;
        NSMutableArray *out = [NSMutableArray arrayWithCapacity:arr.count];
        for (id item in arr) {
            BOOL subChanged = NO;
            id newItem = XKPatchObject(item, depth + 1, &subChanged);
            [out addObject:newItem];
            if (subChanged) *changed = YES;
        }
        return out;
    }

    return obj;
}

#pragma mark - Swizzle

@interface NSJSONSerialization (XKVIP)
+ (id)xk_JSONObjectWithData:(NSData *)data options:(NSJSONReadingOptions)opt error:(NSError **)error;
@end

@implementation NSJSONSerialization (XKVIP)

+ (id)xk_JSONObjectWithData:(NSData *)data options:(NSJSONReadingOptions)opt error:(NSError **)error {
    // 交换后，这里调到的是原始 IMP
    id result = [self xk_JSONObjectWithData:data options:opt error:error];
    if (!result) return result;

    NSString *raw = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!raw) return result;
    if ([raw rangeOfString:@"vip" options:NSCaseInsensitiveSearch].location == NSNotFound &&
        [raw rangeOfString:@"level" options:NSCaseInsensitiveSearch].location == NSNotFound) {
        return result;   // 快速跳过无关响应
    }

    NSUInteger limit = MIN((NSUInteger)600, raw.length);
    XKLog(@"resp %@", [raw substringToIndex:limit]);

    BOOL changed = NO;
    id patched = XKPatchObject(result, 0, &changed);
    if (changed) {
        XKLog(@"PATCHED");
        return patched;
    }
    return result;
}

@end

#pragma mark - 安装 hook

static void XKInstallHooks(void) {
    Class cls = [NSJSONSerialization class];
    SEL orig = @selector(JSONObjectWithData:options:error:);
    SEL swiz = @selector(xk_JSONObjectWithData:options:error:);
    Method mOrig = class_getClassMethod(cls, orig);
    Method mSwiz = class_getClassMethod(cls, swiz);
    if (!mOrig || !mSwiz) {
        XKLog(@"method not found!");
        return;
    }
    method_exchangeImplementations(mOrig, mSwiz);
    XKLog(@"hook installed");
}

__attribute__((constructor))
static void xk_tweak_init(void) {
    XKLog(@"loaded (bundle=%@)", [[NSBundle mainBundle] bundleIdentifier]);
    // 只作用于目标 App，避免注入到其他进程时误伤
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
    if ([bid rangeOfString:@"LittleStarrySky"].location != NSNotFound) {
        XKInstallHooks();
    } else {
        XKLog(@"skip: not target app");
    }
}
