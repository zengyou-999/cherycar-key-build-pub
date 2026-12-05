//
//  IGKeyRuntime.m
//

#import "IGKeyRuntime.h"
#import <objc/message.h>

/// NSNull 在参数列表里表示 nil
static inline id IGUnwrap(id v) { return (v == [NSNull null]) ? nil : v; }

BOOL IGRtAvailable(void) {
    return NSClassFromString(@"IngeekSecureKeyKit") != Nil
        && NSClassFromString(@"IngeekDigitalKeyKit") != Nil
        && NSClassFromString(@"IngeekConfiguration") != Nil;
}

Class IGRtClass(NSString *className) {
    if (className.length == 0) return Nil;
    return NSClassFromString(className);
}

id IGRtNew(NSString *className) {
    Class cls = IGRtClass(className);
    if (!cls) return nil;
    id obj = [(id)cls alloc];
    if (![obj respondsToSelector:@selector(init)]) return obj;
    return [obj init];
}

id IGRtShared(NSString *className, NSString *sharedSel) {
    Class cls = IGRtClass(className);
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(sharedSel);
    if (![cls respondsToSelector:sel]) return nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    return [cls performSelector:sel];
#pragma clang diagnostic pop
}

BOOL IGRtResponds(id obj, NSString *selName) {
    return obj && [obj respondsToSelector:NSSelectorFromString(selName)];
}

#pragma mark - 核心：构造并触发 NSInvocation

static NSInvocation *_Nullable IGMakeInvocation(id obj, NSString *selName, NSArray *args) {
    if (!obj) return nil;
    SEL sel = NSSelectorFromString(selName);
    if (![obj respondsToSelector:sel]) return nil;

    NSMethodSignature *sig = [obj methodSignatureForSelector:sel];
    if (!sig) return nil;
    // 参数个数对不上就放弃，避免内存踩踏
    if ((NSUInteger)sig.numberOfArguments != args.count + 2) return nil;

    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = obj;
    inv.selector = sel;

    NSUInteger idx = 2;
    for (id a in args) {
        // ARC 下必须用 __unsafe_unretained 才能把 id 的地址交给 void *
        __unsafe_unretained id v = IGUnwrap(a);
        const char *type = [sig getArgumentTypeAtIndex:idx];
        if (type[0] == '@' || type[0] == '#') {
            [inv setArgument:&v atIndex:idx];
        } else if (type[0] == 'q' || type[0] == 'Q' || type[0] == 'l') {
            long long n = [v longLongValue];
            [inv setArgument:&n atIndex:idx];
        } else if (type[0] == 'i' || type[0] == 'I') {
            int n = [v intValue];
            [inv setArgument:&n atIndex:idx];
        } else if (type[0] == 'c' || type[0] == 'B') {
            BOOL n = [v boolValue];
            [inv setArgument:&n atIndex:idx];
        } else if (type[0] == 'd') {
            double n = [v doubleValue];
            [inv setArgument:&n atIndex:idx];
        } else {
            return nil;
        }
        idx++;
    }
    [inv retainArguments];
    return inv;
}

id IGRtCall(id obj, NSString *selName, NSArray *args) {
    NSInvocation *inv = IGMakeInvocation(obj, selName, args ?: @[]);
    if (!inv) return nil;
    [inv invoke];

    const char *ret = inv.methodSignature.methodReturnType;
    if (ret[0] == 'v') return nil;
    if (ret[0] == '@') {
        // 先取到 unsafe 引用，再立刻转成 strong，避免 invoke 返回后对象被 autoreleasepool 回收
        __unsafe_unretained id tmp = nil;
        [inv getReturnValue:&tmp];
        id out = tmp;
        return out;
    }
    return nil;
}

BOOL IGRtCallBool(id obj, NSString *selName, NSArray *args) {
    NSInvocation *inv = IGMakeInvocation(obj, selName, args ?: @[]);
    if (!inv) return NO;
    [inv invoke];
    const char *ret = inv.methodSignature.methodReturnType;
    if (ret[0] == 'B' || ret[0] == 'c') {
        BOOL out = NO;
        [inv getReturnValue:&out];
        return out;
    }
    return NO;
}

long long IGRtCallInt(id obj, NSString *selName, NSArray *args) {
    NSInvocation *inv = IGMakeInvocation(obj, selName, args ?: @[]);
    if (!inv) return 0;
    [inv invoke];
    const char *ret = inv.methodSignature.methodReturnType;
    if (ret[0] == 'q' || ret[0] == 'Q' || ret[0] == 'l') {
        long long out = 0;
        [inv getReturnValue:&out];
        return out;
    }
    if (ret[0] == 'i' || ret[0] == 'I') {
        int out = 0;
        [inv getReturnValue:&out];
        return out;
    }
    return 0;
}

void IGRtCallVoid(id obj, NSString *selName, NSArray *args) {
    NSInvocation *inv = IGMakeInvocation(obj, selName, args ?: @[]);
    if (!inv) return;
    [inv invoke];
}

void IGRtCallVoidInt(id obj, NSString *selName, long long intValue, NSArray *args) {
    if (!obj) return;
    SEL sel = NSSelectorFromString(selName);
    if (![obj respondsToSelector:sel]) return;
    NSMethodSignature *sig = [obj methodSignatureForSelector:sel];
    if (!sig || (NSUInteger)sig.numberOfArguments != args.count + 3) return;

    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = obj;
    inv.selector = sel;

    const char *t0 = [sig getArgumentTypeAtIndex:2];
    if (t0[0] == 'q' || t0[0] == 'Q' || t0[0] == 'l') {
        [inv setArgument:&intValue atIndex:2];
    } else if (t0[0] == 'i' || t0[0] == 'I') {
        int n = (int)intValue;
        [inv setArgument:&n atIndex:2];
    } else if (t0[0] == 'c' || t0[0] == 'B') {
        BOOL n = intValue != 0;
        [inv setArgument:&n atIndex:2];
    } else {
        return;
    }

    NSUInteger idx = 3;
    for (id a in args) {
        __unsafe_unretained id v = IGUnwrap(a);
        [inv setArgument:&v atIndex:idx];
        idx++;
    }
    [inv retainArguments];
    [inv invoke];
}

#pragma mark - KVC

BOOL IGRtSet(id obj, NSString *key, id value) {
    if (!obj || key.length == 0) return NO;
    @try {
        [obj setValue:IGUnwrap(value) forKey:key];
        return YES;
    } @catch (__unused NSException *e) {
        return NO;
    }
}

id IGRtGet(id obj, NSString *key) {
    if (!obj || key.length == 0) return nil;
    @try {
        return [obj valueForKey:key];
    } @catch (__unused NSException *e) {
        return nil;
    }
}
