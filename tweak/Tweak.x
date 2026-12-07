// Ninebot AutoCast Tweak v2.0.8
// v2.0.8: field log (tweak(1).log) showed the trigger chain WORKS on the real
// bike (dashboard Wi-Fi matched ip:192.168.1.2, launch via SBS ok) but the app
// never appeared while the phone was locked. Root cause: on iOS 16 the private
// export CGSessionCopyCurrentDictionary cannot be dlsym'd from this injection
// context ("symbol NOT resolved"), so screenIsLocked() silently assumed
// UNLOCKED and the whole wake+unlock path never ran. SBS reports "ok" but iOS
// refuses to foreground any app behind the lock screen. Fixes:
//   1. lock-state now comes primarily from SBLockScreenManager isFullyLocked /
//      isUILocked (we live inside SpringBoard, the class is always present);
//      CGSession dlsym is only a fallback;
//   2. every SBLockScreenManager call is hopped onto the SpringBoard MAIN
//      thread via a short-timeout dispatch (unlock UI must run on main;
//      worker only sleeps/polls);
//   3. unlock attempts retried up to 3 rounds with polling in between;
//   4. if the device is still locked, a "successful" launch is NOT latched -
//      it retries every few seconds, so the app appears the moment the user
//      unlocks manually (graceful degradation when unlock APIs fail).
// v2.0.7: 192.168.1.x default-ON trigger subnet; LSWorkspace class lookup
// without dead framework path; dynamic unlock sweep over every unlock-shaped
// selector the manager actually responds to.
// v2.0.4: SSID option file (SSID itself unreadable on iOS 16 - kept for
// future iOS versions). Legacy subnets 192.168.49.x / 192.168.169.x.
// v2.0.2: plain detached pthread loop (GCD timer never fired in SpringBoard
// ctor context); first tick logs unconditionally.
// ---------------------------------------------------------------------------
// Injected into SpringBoard itself. Logs to
// /var/mobile/Documents/NinebotAutoCast/tweak.log (plain mobile-user file,
// readable by Filza with NO root). File existence IS the health check.
//
// Manual test: create empty file "trigger" in that folder -> forces one full
// discover+launch attempt and logs return codes.
//
// Options (files in the same folder, content ignored):
//   strict-subnet      do NOT match 192.168.1.x (default ON)
//   include-ambiguous  also match 192.168.0.x
//   disable            stop doing anything (still logs one line per load)
//   no-unlock          never auto-unlock a locked screen before launching

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <ifaddrs.h>
#import <arpa/inet.h>
#import <syslog.h>
#import <unistd.h>
#import <pthread.h>
#import <dispatch/dispatch.h>
#import <SystemConfiguration/CaptiveNetwork.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/pwr_mgt/IOPMLib.h>

typedef CFDictionaryRef (*cgs_copy_session_fn)(void);

#define BASE_BUNDLE_ID "com.zyfzsi.ninebotdash"
#define SBS_PATH "/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices"
#define LS_PATH  "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/LaunchServices"
#define APPS_ROOT  "/var/containers/Bundle/Application"

static NSString *const kDir     = @"/var/mobile/Documents/NinebotAutoCast";
static NSString *const kLogPath = @"/var/mobile/Documents/NinebotAutoCast/tweak.log";
static NSString *const kTrigger = @"/var/mobile/Documents/NinebotAutoCast/trigger";
static NSString *const kAmbig   = @"/var/mobile/Documents/NinebotAutoCast/include-ambiguous";
static NSString *const kStrict  = @"/var/mobile/Documents/NinebotAutoCast/strict-subnet";
static NSString *const kDisable = @"/var/mobile/Documents/NinebotAutoCast/disable";
static NSString *const kSsid    = @"/var/mobile/Documents/NinebotAutoCast/ssid";
static NSString *const kNoUnlock = @"/var/mobile/Documents/NinebotAutoCast/no-unlock";

#define DEFAULT_SSID "DIRECT-9c4hZd233"

static const unsigned long long kLogMaxBytes = 256 * 1024;
static const unsigned long long kLogKeepBytes = 128 * 1024;

static void aclog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void aclog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *body = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);

    static NSDateFormatter *df = nil;
    if (!df) {
        df = [[NSDateFormatter alloc] init];
        df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    }
    NSString *line = [NSString stringWithFormat:@"[%@] %s\n",
                      [df stringFromDate:[NSDate date]], body.UTF8String];

    @try {
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:kLogPath];
        if (!fh) {
            [line writeToFile:kLogPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
            return;
        }
        if ([fh seekToEndOfFile] > kLogMaxBytes) {
            [fh closeFile];
            NSData *all = [NSData dataWithContentsOfFile:kLogPath];
            if (all.length > kLogKeepBytes) {
                NSData *tail = [all subdataWithRange:NSMakeRange(all.length - kLogKeepBytes, kLogKeepBytes)];
                [tail writeToFile:kLogPath atomically:YES];
            }
            fh = [NSFileHandle fileHandleForWritingAtPath:kLogPath];
            [fh seekToEndOfFile];
        }
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    } @catch (NSException *e) {
    }
    syslog(LOG_NOTICE, "NinebotAutoCastTweak: %s", body.UTF8String);
}

// ------------------------------------------------------------------- state --

static NSString *gLatchedKey = nil;
static NSString *gCachedBundleID = nil;
static CFAbsoluteTime gNextRetryStamp = 0;
static CFAbsoluteTime gLastEn0Report = 0;
static CFAbsoluteTime gLastHeartbeat = 0;
static BOOL gIncludeAmbiguous = NO;
static BOOL gStrictSubnet = NO;
static BOOL gDisabled = NO;
static BOOL gNoAutoUnlock = NO;
static int gTickCount = 0;

// --------------------------------------------------------------- main hop --
// Run a block synchronously on SpringBoard's MAIN thread with a timeout.
// All SBLockScreenManager interaction goes through here. The block must be
// short (a call, a query, a dump) - never sleep inside a block.
// Returns the block result, or nil on timeout / already-on-main failure.

static id acMainCall(id (^blk)(void)) {
    if ([NSThread isMainThread]) {
        @try { return blk(); } @catch (NSException *e) {
            aclog(@"main-call inline exception: %@", e.name);
            return nil;
        }
    }
    __block id result = nil;
    __block NSString *excName = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            result = blk();
        } @catch (NSException *e) {
            excName = e.name;
        }
        dispatch_semaphore_signal(sem);
    });
    long w = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW,
                                                        (int64_t)(4 * NSEC_PER_SEC)));
    if (w != 0) {
        aclog(@"main-call TIMEOUT (main thread busy >4s)");
        return nil;
    }
    if (excName) aclog(@"main-call exception: %@", excName);
    return result;
}

// ---------------------------------------------------------------- discovery --

static NSInteger scoreBundleID(NSString *bid) {
    if (![bid isKindOfClass:[NSString class]] || bid.length == 0) return NSNotFound;
    NSString *base = @BASE_BUNDLE_ID;
    if ([bid isEqualToString:base]) return 0;
    if ([bid hasPrefix:[base stringByAppendingString:@"."]]) return 1;
    return NSNotFound;
}

static NSString *scanFS(NSMutableArray<NSString *> *out) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *uuidDirs = [fm contentsOfDirectoryAtPath:@APPS_ROOT error:nil];
    if (!uuidDirs) {
        aclog(@"scanFS: cannot list %s", APPS_ROOT);
        if (out) [out addObject:@"<cannot read AppBundles root>"];
        return nil;
    }
    NSString *best = nil;
    NSInteger bestScore = NSNotFound;
    for (NSString *uuid in uuidDirs) {
        NSString *uuidPath = [@APPS_ROOT stringByAppendingPathComponent:uuid];
        NSArray<NSString *> *apps = [fm contentsOfDirectoryAtPath:uuidPath error:nil];
        for (NSString *app in apps) {
            if (![app.pathExtension isEqualToString:@"app"]) continue;
            NSString *plistPath = [[uuidPath stringByAppendingPathComponent:app]
                                   stringByAppendingPathComponent:@"Info.plist"];
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
            NSString *bid = info[(id)kCFBundleIdentifierKey];
            NSInteger score = scoreBundleID(bid);
            if (score == NSNotFound) continue;
            if (out) [out addObject:[NSString stringWithFormat:@"%@(score=%ld)", bid, (long)score]];
            if (score < bestScore) {
                bestScore = score;
                best = bid;
                if (score == 0) return best;
            }
        }
    }
    return best;
}

static id lsWorkspace(void) {
    static id ws = nil;
    static BOOL tried = NO;
    if (tried) return ws;
    tried = YES;
    Class cls = NSClassFromString(@"LSApplicationWorkspace");
    if (!cls) {
        dlopen(LS_PATH, RTLD_LAZY);
        dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY);
        cls = NSClassFromString(@"LSApplicationWorkspace");
    }
    if (!cls) {
        aclog(@"LSApplicationWorkspace class not found");
        return nil;
    }
    id (*msg0)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    ws = msg0((id)cls, sel_registerName("defaultWorkspace"));
    return ws;
}

static NSString *scanWorkspace(NSMutableArray<NSString *> *out) {
    id ws = lsWorkspace();
    if (!ws) return nil;
    NSArray *(*allApps)(id, SEL) = (NSArray *(*)(id, SEL))objc_msgSend;
    NSArray *apps = allApps(ws, sel_registerName("allApplications"));
    if (![apps isKindOfClass:[NSArray class]]) {
        aclog(@"allApplications returned non-array");
        return nil;
    }
    NSString *(*strGet)(id, SEL) = (NSString *(*)(id, SEL))objc_msgSend;
    NSString *best = nil;
    NSInteger bestScore = NSNotFound;
    for (id proxy in apps) {
        NSString *bid = strGet(proxy, sel_registerName("bundleIdentifier"));
        NSInteger score = scoreBundleID(bid);
        if (score == NSNotFound) continue;
        if (out) [out addObject:[NSString stringWithFormat:@"%@(score=%ld)", bid, (long)score]];
        if (score < bestScore) {
            bestScore = score;
            best = bid;
            if (score == 0) return best;
        }
    }
    return best;
}

static NSString *resolvedBundleID(void) {
    if (gCachedBundleID) return gCachedBundleID;
    NSMutableArray<NSString *> *cands = [NSMutableArray array];
    NSString *best = scanFS(cands);
    if (!best) best = scanWorkspace(cands);
    aclog(@"discovery: [%@] -> resolved %@",
          cands.count ? [cands componentsJoinedByString:@", "] : @"no candidates",
          best ?: @"(none)");
    gCachedBundleID = best;
    return best;
}

// ------------------------------------------------------------ lock state ----
// Returns 1 locked, 0 unlocked, -1 unknown.
// Channel priority: SBLockScreenManager (always present inside SpringBoard),
// CGSessionCopyCurrentDictionary as fallback (its export is gone on iOS 16
// for this injection context, hence the demotion to fallback).

static NSInteger sbManagerLockState(void) {
    id r = acMainCall(^id{
        Class cls = NSClassFromString(@"SBLockScreenManager");
        if (!cls) return @(-1);
        SEL sh = NSSelectorFromString(@"sharedInstance");
        if (![cls respondsToSelector:sh]) sh = NSSelectorFromString(@"sharedInstanceAndResetAutoLock");
        if (![cls respondsToSelector:sh]) return @(-1);
        id mgr = ((id (*)(id, SEL))objc_msgSend)(cls, sh);
        if (!mgr) return @(-1);
        SEL s = NSSelectorFromString(@"isFullyLocked");
        if (![mgr respondsToSelector:s]) s = NSSelectorFromString(@"isUILocked");
        if (![mgr respondsToSelector:s]) s = NSSelectorFromString(@"isLocked");
        if (![mgr respondsToSelector:s]) return @(-1);
        BOOL (*f)(id, SEL) = (BOOL (*)(id, SEL))objc_msgSend;
        return @(f(mgr, s) ? 1 : 0);
    });
    if (![r isKindOfClass:[NSNumber class]]) return -1;
    return [r integerValue];
}

static NSInteger cgsLockState(void) {
    static cgs_copy_session_fn fn = NULL;
    static BOOL tried = NO;
    if (!tried) {
        tried = YES;
        fn = (cgs_copy_session_fn)dlsym(RTLD_DEFAULT, "CGSessionCopyCurrentDictionary");
        if (!fn) {
            void *h = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY);
            if (h) fn = (cgs_copy_session_fn)dlsym(h, "CGSessionCopyCurrentDictionary");
        }
        if (!fn) aclog(@"lock-state fallback: CGSessionCopyCurrentDictionary still NOT resolved");
    }
    if (!fn) return -1;
    CFDictionaryRef d = fn();
    if (!d) return -1;
    NSInteger locked = -1;
    CFTypeRef v = CFDictionaryGetValue(d, CFSTR("CGSSessionScreenIsLocked"));
    if (v && CFGetTypeID(v) == CFNumberGetTypeID()) {
        int n = 0;
        CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &n);
        locked = (n != 0) ? 1 : 0;
    }
    CFRelease(d);
    return locked;
}

static int gLockChannel = 0; // 0=none yet, 1=SBM, 2=CGSession

static NSInteger lockStateCode(void) {
    NSInteger st = sbManagerLockState();
    if (st >= 0) {
        if (gLockChannel != 1) { gLockChannel = 1; aclog(@"lock-state channel: SBLockScreenManager"); }
        return st;
    }
    st = cgsLockState();
    if (st >= 0) {
        if (gLockChannel != 2) { gLockChannel = 2; aclog(@"lock-state channel: CGSession"); }
        return st;
    }
    return -1;
}

static BOOL screenIsLocked(void) { return lockStateCode() == 1; }

// Wake the display with a short assertion.
static void wakeDisplay(int holdMs) {
    IOPMAssertionID aid = 0;
    IOReturn r = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep,
                                             kIOPMAssertionLevelOn,
                                             CFSTR("NinebotAutoCast"), &aid);
    aclog(@"wake: display assertion rc=%d", (int)r);
    usleep((useconds_t)(holdMs * 1000));
    if (r == kIOReturnSuccess && aid) IOPMAssertionRelease(aid);
}

// ------------------------------------------------------------- unlocking ----

static id lockManager(void) {
    return acMainCall(^id{
        Class cls = NSClassFromString(@"SBLockScreenManager");
        if (!cls) return nil;
        SEL sh = NSSelectorFromString(@"sharedInstance");
        if (![cls respondsToSelector:sh]) sh = NSSelectorFromString(@"sharedInstanceAndResetAutoLock");
        if (![cls respondsToSelector:sh]) return nil;
        return ((id (*)(id, SEL))objc_msgSend)(cls, sh);
    });
}

static NSArray<NSString *> *methodsContaining(id obj, NSString *needle) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    @try {
        Class c = object_getClass(obj);
        while (c && c != [NSObject class]) {
            unsigned n = 0;
            Method *ms = class_copyMethodList(c, &n);
            for (unsigned i = 0; i < n; i++) {
                NSString *sn = NSStringFromSelector(method_getName(ms[i]));
                if ([sn rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound) {
                    [out addObject:[NSString stringWithFormat:@"%@#%@", NSStringFromClass(c), sn]];
                }
            }
            free(ms);
            c = class_getSuperclass(c);
        }
    } @catch (NSException *e) {
        [out addObject:[NSString stringWithFormat:@"<exception %@>", e.name]];
    }
    return out;
}

// Call one selector on the manager, ON THE MAIN THREAD. arity: 0, 1 (id arg)
// or 2 (special: _finishUnlockFromSource:withOptions: with (2, nil)).
static void callOnMgr(id mgr, NSString *sn, NSInteger arity, id arg1) {
    SEL s = NSSelectorFromString(sn);
    if (![mgr respondsToSelector:s]) return;
    acMainCall(^id{
        @try {
            if (arity == 0) {
                ((void (*)(id, SEL))objc_msgSend)(mgr, s);
            } else if (arity == 1) {
                ((void (*)(id, SEL, id))objc_msgSend)(mgr, s, arg1);
            } else if (arity == 2) {
                ((void (*)(id, SEL, long long, id))objc_msgSend)(mgr, s, 2LL, nil);
            }
            aclog(@"unlock: called %@ (arity %ld)", sn, (long)arity);
        } @catch (NSException *e) {
            aclog(@"unlock: %@ threw %@", sn, e.name);
        }
        return nil;
    });
}

// Enumerate unlock-shaped selectors (fast, off-main safe), then call each on
// main with a poll in between. Version-proof against iOS selector churn.
static BOOL dynamicUnlockSweep(id mgr) {
    NSArray<NSString *> *prefixes = @[
        @"attemptUnlock", @"_attemptUnlock", @"_unlock", @"unlock",
        @"_transitionToUnlocked", @"_revealBacklightDrawer", @"_finishUnlock",
    ];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSMutableArray<NSNumber *> *arities = [NSMutableArray array];
    Class c = object_getClass(mgr);
    while (c && c != [NSObject class]) {
        unsigned n = 0;
        Method *ms = class_copyMethodList(c, &n);
        for (unsigned i = 0; i < n; i++) {
            SEL sel = method_getName(ms[i]);
            NSString *sn = NSStringFromSelector(sel);
            BOOL wanted = NO;
            for (NSString *p in prefixes) {
                if ([sn hasPrefix:p]) { wanted = YES; break; }
            }
            if (!wanted) continue;
            unsigned argc = method_getNumberOfArguments(ms[i]); // self+_cmd+args
            NSInteger arity = (NSInteger)argc - 2;
            if (arity < 0 || arity > 1) continue; // sweep stays <=1 arg; the
            if ([candidates containsObject:sn]) continue;
            [candidates addObject:sn];
            [arities addObject:@(arity)];
        }
        free(ms);
        c = class_getSuperclass(c);
    }
    aclog(@"unlock-sweep: %lu candidates: [%@]",
          (unsigned long)candidates.count, [candidates componentsJoinedByString:@" | "]);
    for (NSUInteger i = 0; i < candidates.count; i++) {
        NSString *sn = candidates[i];
        NSInteger arity = [arities[i] integerValue];
        callOnMgr(mgr, sn, arity, @"NinebotAutoCast");
        for (int t = 0; t < 4; t++) {
            usleep(300000);
            if (lockStateCode() != 1) {
                aclog(@"unlock-sweep: %@ UNLOCKED the device", sn);
                return YES;
            }
        }
    }
    aclog(@"unlock-sweep: %lu candidates tried, still locked", (unsigned long)candidates.count);
    return NO;
}

static BOOL tryAutoUnlockOnce(void) {
    id mgr = lockManager();
    if (!mgr) {
        aclog(@"unlock: SBLockScreenManager instance unavailable");
        return NO;
    }
    aclog(@"unlock: manager = %@", NSStringFromClass(object_getClass(mgr)));

    static BOOL dumped = NO;
    if (!dumped) {
        dumped = YES;
        aclog(@"unlock: methods*lock: [%@]",
              [methodsContaining(mgr, @"lock") componentsJoinedByString:@" | "]);
        aclog(@"unlock: methods*passcode: [%@]",
              [methodsContaining(mgr, @"passcode") componentsJoinedByString:@" | "]);
        aclog(@"unlock: methods*dismiss: [%@]",
              [methodsContaining(mgr, @"dismiss") componentsJoinedByString:@" | "]);
        id ps = acMainCall(^id{
            SEL s = NSSelectorFromString(@"passcodeState");
            if (![mgr respondsToSelector:s]) return nil;
            long (*f)(id, SEL) = (long (*)(id, SEL))objc_msgSend;
            return @(f(mgr, s));
        });
        if (ps) aclog(@"unlock: passcodeState=%@ (0=none 1=? 2=enabled - whatever iOS means)", ps);
    }

    // Targeted guesses first (cheap, version-shaped names), then sweep.
    NSArray<NSArray *> *attempts = @[
        @[@"attemptUnlock", @0, NSNull.null],
        @[@"_attemptUnlock", @0, NSNull.null],
        @[@"_unlock", @0, NSNull.null],
        @[@"_unlockUIAndKeepBanners", @0, NSNull.null],
        @[@"_unlockAndKeepBanners", @0, NSNull.null],
        @[@"dismissAndUnlock", @0, NSNull.null],
        @[@"unlockUserInterface", @0, NSNull.null],
        @[@"attemptUnlockWithReason:", @1, @"NinebotAutoCast"],
        @[@"_attemptUnlockWithReason:", @1, @"NinebotAutoCast"],
        @[@"_attemptUnlockWithPasscode:", @1, @""],
        @[@"_finishUnlockFromSource:withOptions:", @2, NSNull.null],
    ];
    for (NSArray *a in attempts) {
        callOnMgr(mgr, a[0], [a[1] integerValue],
                  [a[2] isKindOfClass:[NSNull class]] ? nil : a[2]);
        for (int t = 0; t < 4; t++) {
            usleep(300000);
            if (lockStateCode() != 1) {
                aclog(@"unlock: %@ succeeded", a[0]);
                return YES;
            }
        }
    }
    SEL compSel = NSSelectorFromString(@"attemptUnlockWithReason:completion:");
    if ([mgr respondsToSelector:compSel]) {
        acMainCall(^id{
            @try {
                void (*send2)(id, SEL, id, id) = (void (*)(id, SEL, id, id))objc_msgSend;
                send2(mgr, compSel, @"NinebotAutoCast", nil);
                aclog(@"unlock: called attemptUnlockWithReason:completion:");
            } @catch (NSException *e) { aclog(@"unlock: completion variant threw %@", e.name); }
            return nil;
        });
        usleep(800000);
        if (lockStateCode() != 1) return YES;
    }
    return dynamicUnlockSweep(mgr);
}

// ---------------------------------------------------------------- launching --

static BOOL launchViaSBS(NSString *bundleID, int *sbsCode) {
    *sbsCode = -999;
    void *handle = dlopen(SBS_PATH, RTLD_LAZY);
    if (!handle) {
        aclog(@"dlopen SpringBoardServices failed: %s", dlerror());
        return NO;
    }
    int (*openApp)(CFStringRef, Boolean) =
        (int (*)(CFStringRef, Boolean))dlsym(handle, "SBSLaunchApplicationWithIdentifier");
    if (!openApp) {
        aclog(@"dlsym SBSLaunchApplicationWithIdentifier failed");
        dlclose(handle);
        return NO;
    }
    CFStringRef bid = (__bridge CFStringRef)bundleID;
    int ret = openApp(bid, false);
    dlclose(handle);
    *sbsCode = ret;
    return ret == 0;
}

static int launchViaLSWorkspace(NSString *bundleID) {
    id ws = lsWorkspace();
    if (!ws) return -1;
    BOOL (*open1)(id, SEL, id) = (BOOL (*)(id, SEL, id))objc_msgSend;
    return open1(ws, sel_registerName("openApplicationWithBundleID:"), bundleID) ? 1 : 0;
}

// Returns YES only when the launch may be considered DONE (latched).
// While locked and unlock failed, a nominal "ok" is NOT enough: iOS will not
// foreground anything behind the lock screen, so we keep retrying instead.
static BOOL tryLaunch(NSString *bid, NSString *reason) {
    NSInteger st = lockStateCode();
    BOOL wasLocked = (st == 1);
    if (st < 0) aclog(@"lock-state UNKNOWN - assuming unlocked (%@)", reason);

    BOOL unlockedOk = !wasLocked;
    if (wasLocked && !gNoAutoUnlock) {
        aclog(@"device locked - auto-unlock engaged (%@)", reason);
        wakeDisplay(900);
        for (int round = 0; round < 2 && !unlockedOk; round++) {
            unlockedOk = tryAutoUnlockOnce();
            if (!unlockedOk) {
                for (int t = 0; t < 8 && !unlockedOk; t++) {
                    usleep(500000);
                    unlockedOk = (lockStateCode() == 0);
                }
            }
        }
        aclog(@"auto-unlock result: %@", unlockedOk ? @"UNLOCKED" : @"STILL LOCKED");
        if (unlockedOk) {
            wakeDisplay(300);
            usleep(400000); // let homescreen settle
        }
    } else if (wasLocked && gNoAutoUnlock) {
        aclog(@"device locked, auto-unlock disabled (%@)", reason);
    }

    int sbsCode = -999;
    BOOL ok = launchViaSBS(bid, &sbsCode);
    if (ok) aclog(@"launch(%@) via SBS ok: %@", reason, bid);
    else {
        int lsRes = launchViaLSWorkspace(bid);
        aclog(@"launch(%@) %@: SBS=%d, LSWorkspace=%d", reason, bid, sbsCode, lsRes);
        ok = (lsRes == 1);
        if (ok) aclog(@"launch(%@) via LSWorkspace ok: %@", reason, bid);
        else aclog(@"BOTH launch paths failed for %@ (SBS=%d LSWorkspace=%d)", bid, sbsCode, lsRes);
    }

    if (ok && wasLocked && !unlockedOk) {
        aclog(@"locked: launch reported ok but UI cannot foreground behind lock - will retry");
        return NO;
    }
    return ok;
}

// --------------------------------------------------------------- detection --

static NSString *en0IPv4List(void) {
    struct ifaddrs *ifaddr = NULL;
    if (getifaddrs(&ifaddr) == -1) return @"<getifaddrs failed>";
    NSMutableArray<NSString *> *ips = [NSMutableArray array];
    for (struct ifaddrs *ifa = ifaddr; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr || strcmp(ifa->ifa_name, "en0") != 0) continue;
        if (ifa->ifa_addr->sa_family != AF_INET) continue;
        struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
        char ip[INET_ADDRSTRLEN] = {0};
        inet_ntop(AF_INET, &sin->sin_addr, ip, sizeof(ip));
        [ips addObject:[NSString stringWithUTF8String:ip]];
    }
    freeifaddrs(ifaddr);
    return ips.count ? [ips componentsJoinedByString:@", "] : @"<none>";
}

static NSString *currentSSID(void) {
    @autoreleasepool {
        CFArrayRef interfaces = CNCopySupportedInterfaces();
        if (!interfaces) return nil;
        NSString *ssid = nil;
        CFIndex n = CFArrayGetCount(interfaces);
        for (CFIndex i = 0; i < n && !ssid; i++) {
            CFStringRef iface = (CFStringRef)CFArrayGetValueAtIndex(interfaces, i);
            CFDictionaryRef info = CNCopyCurrentNetworkInfo(iface);
            if (!info) continue;
            ssid = (__bridge_transfer NSString *)CFDictionaryGetValue(info, kCNNetworkInfoKeySSID);
            if (ssid) ssid = [ssid copy];
            CFRelease(info);
        }
        CFRelease(interfaces);
        return ssid;
    }
}

static NSString *dashboardWiFiKey(void) {
    struct ifaddrs *ifaddr = NULL;
    if (getifaddrs(&ifaddr) == -1) return nil;
    NSString *result = nil;
    for (struct ifaddrs *ifa = ifaddr; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr || strcmp(ifa->ifa_name, "en0") != 0) continue;
        if (ifa->ifa_addr->sa_family != AF_INET) continue;
        struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
        char ip[INET_ADDRSTRLEN] = {0};
        inet_ntop(AF_INET, &sin->sin_addr, ip, sizeof(ip));
        BOOL match = NO;
        if (strncmp(ip, "192.168.49.", 11) == 0) match = YES;
        else if (strncmp(ip, "192.168.169.", 12) == 0) match = YES;
        else if (!gStrictSubnet && strncmp(ip, "192.168.1.", 10) == 0) match = YES;
        else if (gIncludeAmbiguous && strncmp(ip, "192.168.0.", 10) == 0) match = YES;
        if (match) { result = [NSString stringWithUTF8String:ip]; break; }
    }
    freeifaddrs(ifaddr);
    return result;
}

static NSString *desiredSSIDName(void) {
    NSString *want = [NSString stringWithContentsOfFile:kSsid
                                               encoding:NSUTF8StringEncoding
                                                  error:nil];
    if (want) {
        want = [want stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    if (want.length == 0) want = @DEFAULT_SSID;
    return want;
}

static NSString *targetNetworkKey(void) {
    NSString *ssid = currentSSID();
    if (ssid.length &&
        [ssid caseInsensitiveCompare:desiredSSIDName()] == NSOrderedSame) {
        return [@"ssid:" stringByAppendingString:ssid];
    }
    NSString *ipKey = dashboardWiFiKey();
    if (ipKey) return [@"ip:" stringByAppendingString:ipKey];
    return nil;
}

// -------------------------------------------------------------------- tick --

static void runAttempt(NSString *reason) {
    NSString *bid = resolvedBundleID();
    if (!bid) {
        aclog(@"attempt(%@): no dashboard app found - check 'discovery:' lines above", reason);
        return;
    }
    (void)tryLaunch(bid, reason);
}

static void doTick(void) {
    @autoreleasepool {
        gTickCount++;
        if (gTickCount == 1) {
            aclog(@"tick #1 fired - worker thread alive; en0=%@", en0IPv4List());
        }
        if (gDisabled) {
            gDisabled = [[NSFileManager defaultManager] fileExistsAtPath:kDisable];
            if (!gDisabled) aclog(@"'disable' file removed - re-enabled");
            return;
        }
        gIncludeAmbiguous = [[NSFileManager defaultManager] fileExistsAtPath:kAmbig];
        gStrictSubnet = [[NSFileManager defaultManager] fileExistsAtPath:kStrict];
        gNoAutoUnlock = [[NSFileManager defaultManager] fileExistsAtPath:kNoUnlock];

        NSFileManager *fm = [NSFileManager defaultManager];
        BOOL triggerNow = [fm fileExistsAtPath:kTrigger];
        if (triggerNow) {
            [fm removeItemAtPath:kTrigger error:nil];
            aclog(@"trigger file detected - forcing launch attempt");
            NSString *ssid = currentSSID();
            aclog(@"manual trigger: en0=%@, ssid=%@, lockState=%ld",
                  en0IPv4List(), ssid ?: @"<unavailable>", (long)lockStateCode());
            gCachedBundleID = nil;
            runAttempt(@"manual-trigger");
            return;
        }

        NSString *key = targetNetworkKey();
        if (!key) {
            if (gLatchedKey) {
                aclog(@"left dashboard Wi-Fi, latch re-armed");
                gLatchedKey = nil;
                gNextRetryStamp = 0;
            }
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (now - gLastHeartbeat > 300.0) {
                gLastHeartbeat = now;
                NSString *ips = en0IPv4List();
                if (![ips isEqualToString:@"<none>"])
                    aclog(@"hb: alive; en0=%@", ips);
            }
            if (now - gLastEn0Report > 60.0) {
                NSString *ips = en0IPv4List();
                if (![ips isEqualToString:@"<none>"] && ![ips containsString:@"169.254"]) {
                    NSString *ssid = currentSSID();
                    aclog(@"no dashboard-subnet match; en0=%@ ssid=%@", ips, ssid ?: @"<n/a>");
                    gLastEn0Report = now;
                }
            }
            return;
        }
        if ([key isEqualToString:gLatchedKey]) return;

        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now < gNextRetryStamp) return;

        NSString *ssid = currentSSID();
        aclog(@"dashboard Wi-Fi matched (%@, ssid=%@)", key, ssid ?: @"<n/a>");
        NSString *bid = resolvedBundleID();
        if (!bid) {
            gNextRetryStamp = now + 10.0;
            return;
        }
        if (tryLaunch(bid, key)) {
            gLatchedKey = [key copy];
            gNextRetryStamp = 0;
        } else {
            gCachedBundleID = nil;
            gNextRetryStamp = now + 5.0;
        }
    }
}

// ------------------------------------------------------------------- load ---

static void *acWorker(void *arg) {
    (void)arg;
    for (;;) {
        @autoreleasepool {
            @try {
                doTick();
            } @catch (NSException *e) {
                aclog(@"tick exception: %@ - %@", e.name, e.reason);
            }
        }
        sleep(2);
    }
    return NULL;
}

%ctor {
    @autoreleasepool {
        NSError *err = nil;
        [[NSFileManager defaultManager] createDirectoryAtPath:kDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:&err];
        gIncludeAmbiguous = [[NSFileManager defaultManager] fileExistsAtPath:kAmbig];
        gDisabled = [[NSFileManager defaultManager] fileExistsAtPath:kDisable];
        aclog(@"Tweak v2.0.8 loaded into pid=%d uid=%d (ambiguous=%d disabled=%d) dir=%@",
              getpid(), getuid(), gIncludeAmbiguous, gDisabled, kDir);

        pthread_t th;
        int rc = pthread_create(&th, NULL, acWorker, NULL);
        aclog(@"worker pthread_create rc=%d", rc);
        if (rc == 0) pthread_detach(th);
    }
}
