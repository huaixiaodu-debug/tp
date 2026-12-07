// Ninebot AutoCast Tweak v2.3.0
// v2.3.0: CAST-AFTER-UNLOCK mode (user request: no foreground popup, no lock
// screen games). Default behaviour: while LOCKED do nothing at all (every
// risky unlock path is now dormant, only reachable via 'try-unlock' option
// file). The instant the device is unlocked AND the dashboard Wi-Fi is up:
//   1) if the app process is already alive -> do nothing (in-app auto-cast
//      takes over; no foreground switch at all),
//   2) else try BACKGROUND launches via BSSystemService /
//      _launchApplicationWithIdentifier:suspended: (no UI), proving the
//      process spawned with proc-probe,
//   3) only if every background path fails fall back to the old foreground
//      launch (logged explicitly so field logs can tell paths apart).
// The tweak now ALSO injects into NinebotDash itself: app-side diagnostics
// log the app version, applicationState at launch, the delegate's cast-
// related selector names, and UserDefaults entries matching
// auto/cast/wifi/blue - which directly shows whether the in-app
// "detect dashboard Wi-Fi -> auto cast" toggle is ON or OFF.
// v2.2.0: DIAGNOSTIC build. proc-probe (process alive?) + bg-modes (target
// app UIBackgroundModes manifest) probes kept and reused here.
// v2.1.0: run-209 field log ended MID-SWEEP at "invoked attemptUnlockWithPasscode:"
// - that call (nil passcode) killed SpringBoard, which is why nothing launched
// at all afterwards. Hard bans: any selector containing "passcode" (case
// insensitive) or "mesa" is never invoked; sweep prefixes reduced to UI-level
// unlock entry points only. Also unlock is attempted ONCE per network episode;
// after a failure we stop touching the lock screen entirely and just retry the
// launch, which fires within seconds of a manual unlock.
// v2.0.9: run-208 field log delivered the full iOS16 SBLockScreenManager method
// map. Real unlock entry points (unlockUIFromSource:withOptions:,
// _finishUIUnlockFromSource:withOptions:, unlockWithRequest:completion:,
// startUIUnlockFromSource:withOptions:) were MISSED by the v2.0.8 sweep
// (prefix/arity filter too narrow). Also post-auth callbacks
// (coverSheetViewControllerHandleUnlockAttemptSucceeded:,
// biometricAuthenticationCoordinator:requestsUnlockWithIntent:) may drive the
// unlock flow by impersonating a completed authentication. v2.0.9 calls every
// one of those with NSInvocation driven by the method's actual type encoding
// (source ints get 4, object args get nil/options dicts, BOOL args get YES).
// False-success reporting fixed: a selector is credited only when it was
// actually invoked; unlock happening between attempts is logged as external.
// Retry-until-unlocked fallback confirmed working in the field (launch lands
// within seconds once the user unlocks by hand).
// v2.0.8: lock-state via SBLockScreenManager (CGSession export gone on iOS16);
// all lock-screen calls hopped to the SpringBoard main thread with timeout.
// v2.0.7: 192.168.1.x default-ON trigger subnet.
// v2.0.4: SSID option file. Legacy subnets 192.168.49.x / 192.168.169.x.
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
//   try-unlock         v2.3.0 DORMANT by default: re-enable the old aggressive
//                      auto-unlock sweep (use only if you really want the
//                      lock screen attacked; risky)
//   foreground         skip the background-launch attempts, always use the
//                      normal foreground launch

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
#import <sys/sysctl.h>

// libproc.h is NOT in the iPhoneOS SDK (run-22 compile error). The symbols
// live in libSystem, so declare just what we call; process state comes from
// public sysctl(KERN_PROC_PID) instead of proc_pidinfo's private struct.
extern int proc_listallpids(void *buffer, int buffersize);
extern int proc_pidpath(int pid, void *buffer, uint32_t size);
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
static NSString *const kTryUnlock = @"/var/mobile/Documents/NinebotAutoCast/try-unlock";
static NSString *const kForeground = @"/var/mobile/Documents/NinebotAutoCast/foreground";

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
static BOOL gTryUnlock = NO;       // v2.3.0: aggressive unlock now opt-IN only
static BOOL gForegroundOnly = NO;  // v2.3.0: skip background-launch attempts
static BOOL gLockWaitLogged = NO;  // log the "waiting for unlock" line once per episode
// v2.1.0: once an auto-unlock round fails for a given network key, stop
// banging on the lock screen (each round can flash passcode UI and, before
// the ban, crashed SpringBoard). Instead we just keep retrying the LAUNCH
// every few seconds, which fires the instant the user unlocks manually.
static NSString *gUnlockGaveUpKey = nil;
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

// Invoke a selector on the manager ON THE MAIN THREAD using NSInvocation,
// filling arguments from the method's real type encoding:
//   '@' object  -> optsDict for the *options: slot (arg index 3), nil else
//   'c' bool    -> YES (auth-callback impersonation wants a truthy flag)
//   'q'/'i'/... -> 4  (the "source:" enum; 4 = a benign unlock source)
// Returns YES when the selector existed and was invoked (so the caller can
// honestly attribute an unlock to the right call).
static BOOL callMgrSel(id mgr, NSString *sn, NSDictionary *optsDict) {
    SEL s = NSSelectorFromString(sn);
    if (![mgr respondsToSelector:s]) return NO;
    __block BOOL invoked = NO;
    acMainCall(^id{
        @try {
            NSMethodSignature *sig = [mgr methodSignatureForSelector:s];
            NSUInteger n = [sig numberOfArguments]; // self + _cmd + args
            if (n > 4) return nil;                  // keep to <=2 args
            NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
            [inv setTarget:mgr];
            [inv setSelector:s];
            for (NSUInteger i = 2; i < n; i++) {
                const char *t = [sig getArgumentTypeAtIndex:i];
                if (t[0] == '@') {
                    id v = (optsDict && i == 3) ? optsDict : nil;
                    [inv setArgument:&v atIndex:i];
                } else if (t[0] == 'c') {
                    char v = 1;
                    [inv setArgument:&v atIndex:i];
                } else if (t[0] == 'q' || t[0] == 'Q' || t[0] == 'l' || t[0] == 'L') {
                    long long v = 4;
                    [inv setArgument:&v atIndex:i];
                } else if (t[0] == 'i' || t[0] == 'I') {
                    int v = 4;
                    [inv setArgument:&v atIndex:i];
                } else {
                    void *z = NULL;
                    [inv setArgument:&z atIndex:i];
                }
            }
            [inv invoke];
            invoked = YES;
            aclog(@"unlock: invoked %@ (args=%lu)", sn, (unsigned long)(n - 2));
        } @catch (NSException *e) {
            aclog(@"unlock: %@ threw %@", sn, e.name);
        }
        return nil;
    });
    return invoked;
}

// Wait up to ~1.2s for the device to leave the locked state.
static BOOL waitUnlocked(int polls) {
    for (int t = 0; t < polls; t++) {
        usleep(300000);
        if (lockStateCode() != 1) return YES;
    }
    return NO;
}

// Sweep every unlock-shaped selector with <=2 args (version-proof backstop).
static BOOL dynamicUnlockSweep(id mgr, NSSet<NSString *> *alreadyTried) {
    // v2.1.0: field log proved the old prefix "attemptUnlock" swept
    // attemptUnlockWithPasscode:, invoked it with a nil passcode and KILLED
    // SpringBoard (log ends mid-sweep, no respring-safe recovery). Sweep is
    // now whitelist-only for UI-level selectors; anything passcode/mesa or
    // request-object shaped is banned outright.
    NSArray<NSString *> *prefixes = @[
        @"_finishUIUnlock",
        @"unlockUIFromSource", @"startUIUnlockFromSource",
        @"_unlockUIFromSource",
        @"_transitionToUnlocked", @"lockScreenViewControllerRequestsUnlock",
    ];
    NSSet<NSString *> *blacklist = [NSSet setWithArray:@[
        @"unlockActionBlock", @"setUnlockActionBlock:", // getter/setter
        @"unlockWithRequest:completion:",               // needs a real object
        @"_unlockWithRequest:cancelPendingRequests:completion:",
    ]];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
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
            if ([blacklist containsObject:sn]) continue;
            // hard bans regardless of shape: passcode paths crash SB with a
            // bogus arg and can burn real passcode attempt counters.
            if ([sn rangeOfString:@"asscode" options:NSCaseInsensitiveSearch].location != NSNotFound) continue;
            if ([sn rangeOfString:@"mesa" options:NSCaseInsensitiveSearch].location != NSNotFound) continue;
            if ([alreadyTried containsObject:sn]) continue;
            NSInteger arity = (NSInteger)method_getNumberOfArguments(ms[i]) - 2;
            if (arity < 0 || arity > 2) continue;
            if ([candidates containsObject:sn]) continue;
            [candidates addObject:sn];
        }
        free(ms);
        c = class_getSuperclass(c);
    }
    aclog(@"unlock-sweep: %lu candidates: [%@]",
          (unsigned long)candidates.count, [candidates componentsJoinedByString:@" | "]);
    for (NSString *sn in candidates) {
        if (!callMgrSel(mgr, sn, nil)) continue;
        if (waitUnlocked(4)) {
            aclog(@"unlock-sweep: %@ UNLOCKED the device", sn);
            return YES;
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
    }

    // Exact iOS16 targets, ordered least -> most invasive. Two families:
    //  (a) auth-callback impersonation (tell the lock screen an authentication
    //      just succeeded - what the real Face ID pass calls next),
    //  (b) real unlock entry points with source/options encodings.
    NSDictionary *silentOpts = @{@"silent": @YES};
    NSMutableArray<NSString *> *calledList = [NSMutableArray array];
    NSArray<NSArray *> *attempts = @[
        @[@"coverSheetViewControllerHandleUnlockAttemptSucceeded:", NSNull.null],
        @[@"lockScreenViewControllerRequestsUnlock", NSNull.null],
        @[@"biometricAuthenticationCoordinator:requestsUnlockWithIntent:", NSNull.null],
        @[@"attemptUnlockWithMesa", NSNull.null],
        @[@"unlockUIFromSource:withOptions:", silentOpts],
        @[@"startUIUnlockFromSource:withOptions:", silentOpts],
        @[@"_finishUIUnlockFromSource:withOptions:", NSNull.null],
    ];
    for (NSArray *a in attempts) {
        NSString *sn = a[0];
        id opts = [a[1] isKindOfClass:[NSNull class]] ? nil : a[1];
        if (!callMgrSel(mgr, sn, opts)) continue;
        [calledList addObject:sn];
        if (waitUnlocked(4)) {
            aclog(@"unlock: %@ -> UNLOCKED", sn);
            return YES;
        }
    }

    // unlockWithRequest:completion: only when a request object can be built.
    id request = acMainCall(^id{
        Class reqCls = NSClassFromString(@"SBUnlockRequest");
        if (!reqCls) return nil;
        @try { return [[reqCls alloc] init]; } @catch (NSException *e) { return nil; }
    });
    if (request) {
        SEL s = NSSelectorFromString(@"unlockWithRequest:completion:");
        if ([mgr respondsToSelector:s]) {
            acMainCall(^id{
                @try {
                    void (*send2)(id, SEL, id, id) = (void (*)(id, SEL, id, id))objc_msgSend;
                    send2(mgr, s, request, nil);
                    aclog(@"unlock: invoked unlockWithRequest:completion:");
                } @catch (NSException *e) { aclog(@"unlock: unlockWithRequest threw %@", e.name); }
                return nil;
            });
            [calledList addObject:@"unlockWithRequest:completion:"];
            if (waitUnlocked(5)) {
                aclog(@"unlock: unlockWithRequest:completion: -> UNLOCKED");
                return YES;
            }
        }
    } else {
        aclog(@"unlock: no SBUnlockRequest class - skipping request-based unlock");
    }

    if (lockStateCode() != 1) {
        aclog(@"unlock: device unlocked externally during attempts (not credited to any selector)");
        return YES;
    }
    NSSet<NSString *> *tried = [NSSet setWithArray:calledList];
    return dynamicUnlockSweep(mgr, tried);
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

// ------------------------------------------------------- v2.2.0 diagnostics --
// Field history proves the app CAN stream to the dash with the phone locked
// and its UI never shown - i.e. the old working setup streamed from the
// background. These probes answer the two questions that decide the fix:
//   Q1 after a launch attempt behind the lock screen, is the app PROCESS alive
//      (running/suspended in background) or did iOS refuse to spawn it at all?
//   Q2 does the app declare background modes (bluetooth-central etc.) that
//      would let iOS wake it without any UI at all?

static BOOL procAliveFor(NSString *bid, pid_t *outPid, int *outPstat) {
    int n = proc_listallpids(NULL, 0);
    if (n <= 0) return NO;
    pid_t *pids = calloc((size_t)n, sizeof(pid_t));
    if (!pids) return NO;
    n = proc_listallpids(pids, n * (int)sizeof(pid_t));
    char path[4096];
    BOOL found = NO;
    for (int i = 0; i < n; i++) {
        if (pids[i] <= 0) continue;
        if (proc_pidpath(pids[i], path, sizeof(path)) <= 0) continue;
        if (!strstr(path, "DockableProcess") && strstr(path, [bid UTF8String])) {
            int st = -1;
            struct kinfo_proc kp;
            size_t len = sizeof(kp);
            int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pids[i] };
            if (sysctl(mib, 4, &kp, &len, NULL, 0) == 0 && len > 0)
                st = (int)kp.kp_proc.p_stat; // BSD: 1=SIDL 2=SRUN 3=SSLEEP 4=SSTOP 5=SZOMB
            if (outPid) *outPid = pids[i];
            if (outPstat) *outPstat = st;
            found = YES;
            break;
        }
    }
    free(pids);
    return found;
}

static void probeTargetProcess(NSString *bid) {
    pid_t pid = 0; int st = -1;
    if (procAliveFor(bid, &pid, &st))
        aclog(@"proc-probe: FOUND pid=%d pstat=%d", pid, st);
    else
        aclog(@"proc-probe: target app process NOT running");
}

// ------------------------------------------------- v2.3.0 background launch --
// Launch WITHOUT foregrounding: the app should run its launch sequence in the
// background (didFinishLaunching etc.) while its scene never appears. Which
// private API survived into iOS 16 is decided at runtime; we dump the BSS
// method map once and try candidates in least-intrusive order, then prove
// with procAliveFor whether a process actually spawned.

static id bsSystemService(void) {
    static id svc = nil;
    static BOOL tried = NO;
    if (tried) return svc;
    tried = YES;
    dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_LAZY);
    Class cls = NSClassFromString(@"BSSystemService");
    if (!cls) {
        aclog(@"bg-launch: BSSystemService class missing");
        return nil;
    }
    SEL sh = sel_registerName("sharedService");
    if (![cls respondsToSelector:sh]) {
        aclog(@"bg-launch: BSSystemService has no +sharedService");
        return nil;
    }
    svc = ((id (*)(id, SEL))objc_msgSend)(cls, sh);
    return svc;
}

// Returns YES when some background-launch selector existed and was invoked.
// Does NOT prove the app came up - caller verifies with procAliveFor.
static BOOL tryBackgroundLaunch(NSString *bid) {
    __block BOOL invoked = NO;
    acMainCall(^id{
        @try {
            id svc = bsSystemService();
            static BOOL dumped = NO;
            if (!dumped && svc) {
                dumped = YES;
                aclog(@"bg-launch: BSS launch methods: [%@]",
                      [methodsContaining(svc, @"launch") componentsJoinedByString:@" | "]);
            }
            if (svc) {
                SEL s1 = sel_registerName("launchApplicationWithIdentifier:options:suspended:");
                if ([svc respondsToSelector:s1]) {
                    unsigned opts = 0;
                    BOOL susp = YES;
                    ((void (*)(id, SEL, id, unsigned, BOOL))objc_msgSend)(svc, s1, bid, opts, susp);
                    aclog(@"bg-launch: invoked BSS …Identifier:options:suspended: (YES) on %@", bid);
                    invoked = YES;
                } else {
                    SEL s2 = sel_registerName("launchApplicationWithIdentifier:options:");
                    if ([svc respondsToSelector:s2]) {
                        unsigned opts = 0;
                        ((void (*)(id, SEL, id, unsigned))objc_msgSend)(svc, s2, bid, opts);
                        aclog(@"bg-launch: invoked BSS …Identifier:options: on %@", bid);
                        invoked = YES;
                    }
                }
            }
            if (!invoked) {
                id app = ((id (*)(id, SEL))objc_msgSend)(
                    NSClassFromString(@"UIApplication"), sel_registerName("sharedApplication"));
                SEL s3 = sel_registerName("_launchApplicationWithIdentifier:suspended:");
                if (app && [app respondsToSelector:s3]) {
                    BOOL susp = YES;
                    ((void (*)(id, SEL, id, BOOL))objc_msgSend)(app, s3, bid, susp);
                    aclog(@"bg-launch: invoked UIApplication _launchApplicationWithIdentifier:suspended:");
                    invoked = YES;
                }
            }
            if (!invoked) aclog(@"bg-launch: NO background-launch selector available on this iOS");
        } @catch (NSException *e) {
            aclog(@"bg-launch exception: %@", e.name);
        }
        return nil;
    });
    return invoked;
}

// ------------------------------------------------------ v2.3.0 app-side ------
// Injected INTO NinebotDash (plist filter). Pure read-only diagnostics that
// answer the two remaining unknowns:
//   A) did the app come up in the BACKGROUND (applicationState) at all?
//   B) is the in-app "detect dashboard Wi-Fi -> auto cast" toggle ON?
//      -> dump UserDefaults keys matching auto/cast/wifi/blue/bt
//   C) which delegate selectors implement casting (for a future auto-start).

static BOOL inTargetApp(void) {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    return bid && scoreBundleID(bid) != NSNotFound;
}

static void appSideDiagnostics(void) {
    @autoreleasepool {
        @try {
            NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
            aclog(@"app-side: NinebotDash %@ loaded, bundle=%@",
                  ver ?: @"?", [[NSBundle mainBundle] bundleIdentifier]);

            Class ua = NSClassFromString(@"UIApplication");
            id app = ua ? ((id (*)(id, SEL))objc_msgSend)(ua, sel_registerName("sharedApplication")) : nil;
            NSInteger state = -1;
            if (app && [app respondsToSelector:@selector(applicationState)])
                state = ((NSInteger (*)(id, SEL))objc_msgSend)(app, sel_registerName("applicationState"));
            // 0=active 1=inactive 2=background
            aclog(@"app-side: applicationState=%ld %@", (long)state,
                  state == 2 ? @"(BACKGROUND - tweak bg-launch works!)" :
                  state == 0 ? @"(ACTIVE - app was foregrounded)" : @"(inactive)");

            // UserDefaults: look for the auto-cast toggle
            NSDictionary *d = [[NSUserDefaults standardUserDefaults] dictionaryRepresentation];
            NSPredicate *p = [NSPredicate predicateWithBlock:^BOOL(NSString *k, NSDictionary *b) {
                (void)b;
                NSString *lk = k.lowercaseString;
                return ([lk rangeOfString:@"auto"].location != NSNotFound &&
                        ([lk rangeOfString:@"cast"].location != NSNotFound ||
                         [lk rangeOfString:@"wifi"].location != NSNotFound ||
                         [lk rangeOfString:@"connect"].location != NSNotFound)) ||
                       [lk rangeOfString:@"cast"].location != NSNotFound ||
                       [lk rangeOfString:@"projection"].location != NSNotFound ||
                       ([lk rangeOfString:@"blue"].location != NSNotFound &&
                        [lk rangeOfString:@"start"].location != NSNotFound);
            }];
            NSArray *keys = [[d allKeys] filteredArrayUsingPredicate:p];
            aclog(@"app-side: defaults hits: %@", keys.count ? keys : @"NONE (auto-cast toggle likely never enabled)");
            int shown = 0;
            for (NSString *k in keys) {
                if (shown++ > 40) break;
                id v = d[k];
                NSString *vs = [v description] ?: @"(nil)";
                if (vs.length > 120) vs = [vs substringToIndex:120];
                aclog(@"  defaults[%@] = %@", k, vs);
            }

            // delegate cast-related selectors (for v2.3.1 auto-start hook)
            id delegate = nil;
            if (app && [app respondsToSelector:@selector(delegate)])
                delegate = ((id (*)(id, SEL))objc_msgSend)(app, sel_registerName("delegate"));
            if (delegate) {
                aclog(@"app-side: delegate = %@", NSStringFromClass(object_getClass(delegate)));
            for (NSString *needle in @[ @"cast", @"stream" ]) {
                    NSArray *ms = methodsContaining(delegate, needle);
                    if (ms.count)
                        aclog(@"app-side: delegate<%@>: [%@]", needle,
                              [ms componentsJoinedByString:@" | "]);
                }
            }
        } @catch (NSException *e) {
            aclog(@"app-side diagnostics threw %@", e.name);
        }
    }
}

static void logTargetBackgroundModes(NSString *bid) {
    static BOOL logged = NO;
    if (logged) return;
    logged = YES;
    @try {
        id ws = lsWorkspace();
        if (!ws) return;
        SEL s = sel_registerName("installedApplications");
        if (![ws respondsToSelector:s]) {
            s = sel_registerName("allApplications");
            if (![ws respondsToSelector:s]) return;
        }
        id (*listApps)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        NSArray *apps = listApps(ws, s);
        id (*getBid)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        id (*getPath)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        for (id app in apps) {
            NSString *abid = nil;
            @try { abid = getBid(app, sel_registerName("bundleIdentifier")); } @catch (NSException *e) {}
            if (![abid isEqualToString:bid]) continue;
            NSString *apath = nil;
            @try { apath = getPath(app, sel_registerName("path")); } @catch (NSException *e) {}
            if (!apath.length) apath = @"/Applications";
            NSString *plistPath = [apath stringByAppendingPathComponent:@"Info.plist"];
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
            if (!info) { aclog(@"bg-modes: no Info.plist at %@", plistPath); return; }
            id modes = info[@"UIBackgroundModes"];
            aclog(@"bg-modes: %@ -> %@", bid, modes ?: @"NONE (app cannot be woken/kept alive in background by iOS)");
            if (info[@"NSBluetoothAlwaysUsageDescription"]) aclog(@"bg-modes: declares bluetooth usage string");
            id vs = info[@"CFBundleShortVersionString"];
            if (vs) aclog(@"bg-modes: app version %@", vs);
            return;
        }
        aclog(@"bg-modes: app not found in installedApplications list");
    } @catch (NSException *e) {
        aclog(@"bg-modes probe threw %@", e.name);
    }
}

// v2.3.0 cast-after-unlock. Returns YES only when the episode may be
// considered DONE (latched). Locked -> wait (unless 'try-unlock' opt-in).
// Unlocked: already-alive short-circuit, then background launch, then (only
// on total failure) the old foreground launch.
static BOOL tryLaunch(NSString *bid, NSString *reason) {
    NSInteger st = lockStateCode();
    BOOL wasLocked = (st == 1);
    if (st < 0) aclog(@"lock-state UNKNOWN - assuming unlocked (%@)", reason);

    if (wasLocked) {
        if (!gTryUnlock) {
            if (!gLockWaitLogged) {
                aclog(@"cast-after-unlock: locked (%@) - waiting, fires within ~5s of manual unlock", reason);
                gLockWaitLogged = YES;
            }
            return NO;
        }
        BOOL gaveUp = (gUnlockGaveUpKey && [gUnlockGaveUpKey isEqualToString:reason]);
        if (gaveUp) return NO; // silent wait, do not touch the lock screen
        aclog(@"try-unlock mode: aggressive auto-unlock engaged (%@) - as requested", reason);
        wakeDisplay(900);
        BOOL unlockedOk = tryAutoUnlockOnce();
        if (!unlockedOk) {
            for (int t = 0; t < 10 && !unlockedOk; t++) {
                usleep(500000);
                unlockedOk = (lockStateCode() == 0);
            }
        }
        aclog(@"auto-unlock result: %@", unlockedOk ? @"UNLOCKED" : @"STILL LOCKED");
        if (!unlockedOk) {
            gUnlockGaveUpKey = [reason copy];
            aclog(@"auto-unlock gave up for %@ - waiting for manual unlock", reason);
            return NO;
        }
        wakeDisplay(300);
        usleep(400000); // let homescreen settle
    }
    gLockWaitLogged = NO;

    // Already running? Then the in-app auto-cast must take it from here -
    // launching again would yank the UI to the foreground, exactly what the
    // user does NOT want.
    pid_t apid = 0; int apstat = -1;
    if (procAliveFor(bid, &apid, &apstat)) {
        aclog(@"app already alive (pid=%d pstat=%d) - skipping launch, relying on in-app auto-cast",
              apid, apstat);
        return YES;
    }

    if (!gForegroundOnly) {
        if (tryBackgroundLaunch(bid)) {
            usleep(3000000); // 3s for the process to spawn
            if (procAliveFor(bid, &apid, &apstat)) {
                aclog(@"BACKGROUND launch ok: pid=%d pstat=%d (no foreground UI)", apid, apstat);
                logTargetBackgroundModes(bid);
                return YES;
            }
            aclog(@"background launch invoked but NO process after 3s - falling back");
        }
    }

    int sbsCode = -999;
    BOOL ok = launchViaSBS(bid, &sbsCode);
    if (ok) aclog(@"FOREGROUND fallback via SBS ok: %@", bid);
    else {
        int lsRes = launchViaLSWorkspace(bid);
        aclog(@"launch %@: SBS=%d, LSWorkspace=%d", bid, sbsCode, lsRes);
        ok = (lsRes == 1);
        if (ok) aclog(@"FOREGROUND fallback via LSWorkspace ok: %@", bid);
        else aclog(@"ALL launch paths failed for %@ (SBS=%d LSWorkspace=%d)", bid, sbsCode, lsRes);
    }
    if (ok) usleep(1500000);
    probeTargetProcess(bid);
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
        gTryUnlock = [[NSFileManager defaultManager] fileExistsAtPath:kTryUnlock];
        gForegroundOnly = [[NSFileManager defaultManager] fileExistsAtPath:kForeground];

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
            if (gLatchedKey || gUnlockGaveUpKey || gLockWaitLogged) {
                aclog(@"left dashboard Wi-Fi, latch re-armed");
                gLatchedKey = nil;
                gUnlockGaveUpKey = nil;
                gLockWaitLogged = NO;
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
            gNextRetryStamp = now + 3.0; // cast-after-unlock: react fast to unlock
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
        if (inTargetApp()) {
            // App-side: read-only diagnostics only, no worker, no launching.
            aclog(@"app-side: tweak loaded into NinebotDash pid=%d", getpid());
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                           dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                appSideDiagnostics();
            });
            return;
        }

        NSError *err = nil;
        [[NSFileManager defaultManager] createDirectoryAtPath:kDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:&err];
        gIncludeAmbiguous = [[NSFileManager defaultManager] fileExistsAtPath:kAmbig];
        gDisabled = [[NSFileManager defaultManager] fileExistsAtPath:kDisable];
        gTryUnlock = [[NSFileManager defaultManager] fileExistsAtPath:kTryUnlock];
        gForegroundOnly = [[NSFileManager defaultManager] fileExistsAtPath:kForeground];
        aclog(@"Tweak v2.3.0 loaded into pid=%d uid=%d mode=%@ dir=%@",
              getpid(), getuid(),
              gTryUnlock ? @"CAST-AFTER-UNLOCK + try-unlock" :
              gForegroundOnly ? @"FOREGROUND-ONLY" : @"CAST-AFTER-UNLOCK (bg-launch first)",
              kDir);

        pthread_t th;
        int rc = pthread_create(&th, NULL, acWorker, NULL);
        aclog(@"worker pthread_create rc=%d", rc);
        if (rc == 0) pthread_detach(th);
    }
}
