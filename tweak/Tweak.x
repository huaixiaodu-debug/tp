// Ninebot AutoCast Tweak v2.0.7
// v2.0.7: field data (tweak-3.log) proved SSID is UNREADABLE on iOS 16 from
// this injection context (every line ssid=<n/a>), so the exact-SSID primary
// rule never fires. The user's dashboard AP hands out 192.168.1.x (seen as
// en0=192.168.1.2 for ~50 min with no trigger). Therefore 192.168.1.x is now
// a DEFAULT-ON trigger subnet (user home Wi-Fi is 192.168.23.x, cellular is
// 10.x - no overlap). 'strict-subnet' file opts out. Also: LaunchServices
// fallback channel fixed (old LaunchServices.framework path does not exist
// on iOS 16 - class lookup now goes straight to the already-loaded class),
// and auto-unlock gained a dynamic sweep that calls every unlock-named
// selector the lock-screen manager actually responds to (<=1 object arg),
// instead of only the hardcoded guesses.
// v2.0.7: auto-unlock. When the trigger fires while the device is locked,
// wake the display (IOKit display assertion) and drive SBLockScreenManager's
// private unlock selectors from inside SpringBoard itself, then launch.
// First unlock attempt also DUMPS every unlock/passcode related method the
// manager responds to, so a failed build can be retargeted precisely from
// the log alone. Disable with an empty 'no-unlock' file in the same folder.
// v2.0.4: primary trigger = exact SSID match (default DIRECT-9c4hZd233, the
// user's dashboard AP at 192.168.1.1 - a subnet too common for IP matching).
// Put any other hotspot name into a file named 'ssid' (same folder) to retarget.
// Legacy IP-subnet rules (192.168.49.x / 192.168.169.x, optionally 1.x/0.x via
// include-ambiguous) still work as secondary triggers.
// v2.0.2: GCD dispatch timer replaced with a plain detached pthread loop -
// the v2.0.1 GCD timer demonstrably never fired inside SpringBoard (loaded
// line written, zero ticks in 12 min, trigger file ignored). First tick now
// logs unconditionally so worker liveness is never ambiguous.
// ---------------------------------------------------------------------------
// Injected into SpringBoard itself. Everything the old daemon did, but:
//   * launch is SpringBoard launching its own app (SBSLaunchApplication-
//     WithIdentifier called in-process) - no external-daemon entitlement
//     problems, no launchd load uncertainty on roothide;
//   * logs go to /var/mobile/Documents/NinebotAutoCast/tweak.log - plain
//     mobile-user files, readable by Filza with NO root and immune to the
//     roothide /var/log remap that hid the daemon's log;
//   * if injection works at all the log file appears within 2 seconds of
//     SpringBoard start - the file's existence IS the health check.
//
// Manual test WITHOUT the bike: create an empty file named "trigger" in
// /var/mobile/Documents/NinebotAutoCast/ with Filza -> forces one full
// discover+launch attempt and logs the return codes.
//
// Options (all are just files in the same folder, content ignored):
//   strict-subnet      do NOT match 192.168.1.x (default in v2.0.7 is ON)
//   include-ambiguous  also match 192.168.0.x (1.x is already default)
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
#import <SystemConfiguration/CaptiveNetwork.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/pwr_mgt/IOPMLib.h>

// CGSessionCopyCurrentDictionary is private: not in any SDK tbd, so it must
// be resolved at runtime via dlopen/dlsym (direct linkage fails at ld).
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

// rotation: trim to last 128 KB once past 256 KB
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
        [fh seekToEndOfFile];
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
        // never crash SpringBoard over logging
    }
    syslog(LOG_NOTICE, "NinebotAutoCastTweak: %s", body.UTF8String);
}

// ------------------------------------------------------------------- state --

static NSString *gLatchedKey = nil;
static NSString *gCachedBundleID = nil;
static CFAbsoluteTime gNextRetryStamp = 0;
static CFAbsoluteTime gLastEn0Report = 0;
static CFAbsoluteTime gLastHeartbeat = 0;
static BOOL gIncludeAmbiguous = NO;   // 192.168.0.x extra subnet (opt-in file)
static BOOL gStrictSubnet = NO;       // kills the default 192.168.1.x match
static BOOL gDisabled = NO;
static BOOL gNoAutoUnlock = NO;
static int gTickCount = 0;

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
    // iOS 16: the old LaunchServices.framework path is gone (dyld cache) -
    // the class is already loaded inside SpringBoard, so look it up first
    // and only poke at dylibs if that somehow fails.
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

// ------------------------------------------------------------ lock/unlock --

static cgs_copy_session_fn cgsSessionFn(void) {
    static cgs_copy_session_fn fn = NULL;
    static BOOL tried = NO;
    if (!tried) {
        tried = YES;
        void *h = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY);
        if (h) fn = (cgs_copy_session_fn)dlsym(h, "CGSessionCopyCurrentDictionary");
        if (!fn) aclog(@"lock-state: CGSessionCopyCurrentDictionary symbol NOT resolved");
    }
    return fn;
}

static BOOL screenIsLocked(void) {
    cgs_copy_session_fn fn = cgsSessionFn();
    if (!fn) return NO;
    CFDictionaryRef d = fn();
    if (!d) return NO;
    BOOL locked = NO;
    CFTypeRef v = CFDictionaryGetValue(d, CFSTR("CGSSessionScreenIsLocked"));
    if (v && CFGetTypeID(v) == CFNumberGetTypeID()) {
        int n = 0;
        CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &n);
        locked = (n != 0);
    }
    CFRelease(d);
    return locked;
}

// Acquiring a display-power assertion forces the screen to come on.
static void wakeDisplay(int holdMs) {
    IOPMAssertionID aid = 0;
    IOReturn r = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep,
                                             kIOPMAssertionLevelOn,
                                             CFSTR("NinebotAutoCast"), &aid);
    aclog(@"wake: display assertion rc=%d", (int)r);
    usleep((useconds_t)(holdMs * 1000));
    if (r == kIOReturnSuccess && aid) IOPMAssertionRelease(aid);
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

// Call every unlock-shaped selector the manager ACTUALLY responds to
// (version-proof: iOS 16 renamed half the iOS 13 API surface). Restricted to
// safe prefixes and <=1 extra argument; each call is followed by a lock-state
// re-check so we stop at the first one that works.
static BOOL dynamicUnlockSweep(id mgr) {
    NSArray<NSString *> *prefixes = @[
        @"attemptUnlock", @"_attemptUnlock", @"_unlock", @"unlock",
        @"_transitionToUnlocked", @"_revealBacklightDrawer",
    ];
    NSMutableArray<NSString *> *tried = [NSMutableArray array];
    Class c = object_getClass(mgr);
    while (c && c != [NSObject class]) {
        unsigned n = 0;
        Method *ms = class_copyMethodList(c, &n);
        for (unsigned i = 0; i < n; i++) {
            SEL s = method_getName(ms[i]);
            NSString *sn = NSStringFromSelector(s);
            BOOL wanted = NO;
            for (NSString *p in prefixes) {
                if ([sn hasPrefix:p]) { wanted = YES; break; }
            }
            if (!wanted) continue;
            unsigned argc = method_getNumberOfArguments(ms[i]); // self + _cmd + args
            if (argc > 3) continue;
            if ([tried containsObject:sn]) continue;
            [tried addObject:sn];
            @try {
                if (argc == 2) {
                    ((void (*)(id, SEL))objc_msgSend)(mgr, s);
                } else {
                    ((void (*)(id, SEL, id))objc_msgSend)(mgr, s, @"NinebotAutoCast");
                }
                aclog(@"unlock-sweep: called %@#%@ (%u args)", NSStringFromClass(c), sn, argc);
            } @catch (NSException *e) {
                aclog(@"unlock-sweep: %@ threw %@", sn, e.name);
            }
            usleep(500000);
            if (!screenIsLocked()) {
                aclog(@"unlock-sweep: %@ UNLOCKED the device", sn);
                return YES;
            }
        }
        free(ms);
        c = class_getSuperclass(c);
    }
    aclog(@"unlock-sweep: %lu candidates tried, device still locked", (unsigned long)tried.count);
    return NO;
}

static BOOL tryAutoUnlock(void) {
    Class cls = NSClassFromString(@"SBLockScreenManager");
    if (!cls) {
        aclog(@"unlock: SBLockScreenManager class NOT FOUND");
        return NO;
    }
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    if (![cls respondsToSelector:sharedSel]) sharedSel = NSSelectorFromString(@"sharedInstanceAndResetAutoLock");
    if (![cls respondsToSelector:sharedSel]) {
        aclog(@"unlock: no sharedInstance selector on SBLockScreenManager");
        return NO;
    }
    id mgr = ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
    if (!mgr) {
        aclog(@"unlock: manager instance is nil");
        return NO;
    }
    aclog(@"unlock: manager = %@", NSStringFromClass(object_getClass(mgr)));

    // One-time capability dump so a missed selector can be targeted next build.
    static BOOL dumped = NO;
    if (!dumped) {
        dumped = YES;
        aclog(@"unlock: methods*lock: [%@]",
              [methodsContaining(mgr, @"lock") componentsJoinedByString:@" | "]);
        aclog(@"unlock: methods*passcode: [%@]",
              [methodsContaining(mgr, @"passcode") componentsJoinedByString:@" | "]);
        aclog(@"unlock: methods*dismiss: [%@]",
              [methodsContaining(mgr, @"dismiss") componentsJoinedByString:@" | "]);
    }

    void (*send0)(id, SEL) = (void (*)(id, SEL))objc_msgSend;
    void (*send1)(id, SEL, id) = (void (*)(id, SEL, id))objc_msgSend;

    NSArray<NSString *> *zeroArg = @[
        @"attemptUnlock", @"_attemptUnlock", @"_unlockUIAndKeepBanners",
        @"_unlock", @"_unlockAndKeepBanners", @"dismissAndUnlock",
    ];
    for (NSString *sn in zeroArg) {
        SEL s = NSSelectorFromString(sn);
        if ([mgr respondsToSelector:s]) {
            @try {
                send0(mgr, s);
                aclog(@"unlock: sent %@ (zero-arg)", sn);
            } @catch (NSException *e) {
                aclog(@"unlock: %@ threw %@", sn, e.name);
            }
            if (!screenIsLocked()) return YES;
        }
    }
    NSArray<NSString *> *reasonArg = @[
        @"attemptUnlockWithReason:", @"_attemptUnlockWithReason:",
    ];
    for (NSString *sn in reasonArg) {
        SEL s = NSSelectorFromString(sn);
        if ([mgr respondsToSelector:s]) {
            @try {
                send1(mgr, s, @"NinebotAutoCast");
                aclog(@"unlock: sent %@ (reason arg)", sn);
            } @catch (NSException *e) {
                aclog(@"unlock: %@ threw %@", sn, e.name);
            }
            if (!screenIsLocked()) return YES;
        }
    }
    SEL compSel = NSSelectorFromString(@"attemptUnlockWithReason:completion:");
    if ([mgr respondsToSelector:compSel]) {
        void (*send2)(id, SEL, id, id) = (void (*)(id, SEL, id, id))objc_msgSend;
        @try {
            send2(mgr, compSel, @"NinebotAutoCast", nil);
            aclog(@"unlock: sent attemptUnlockWithReason:completion:");
        } @catch (NSException *e) {
            aclog(@"unlock: completion variant threw %@", e.name);
        }
        // completion is async - give it a beat, checked by caller too
        usleep(700000);
    }
    if (!screenIsLocked()) return YES;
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

static BOOL tryLaunch(NSString *bid, NSString *reason) {
    if (!gNoAutoUnlock && screenIsLocked()) {
        aclog(@"device locked - auto-unlock engaged (%@)", reason);
        wakeDisplay(700);
        BOOL unlocked = tryAutoUnlock();
        if (!unlocked) {
            usleep(800000);
            unlocked = !screenIsLocked();
        }
        aclog(@"auto-unlock result: %@ (%@)",
              unlocked ? @"UNLOCKED" : @"STILL LOCKED", reason);
        usleep(400000); // let the homescreen settle before foregrounding
    }
    int sbsCode = -999;
    BOOL ok = launchViaSBS(bid, &sbsCode);
    if (ok) {
        aclog(@"launch(%@) via SBS ok: %@", reason, bid);
        return YES;
    }
    int lsRes = launchViaLSWorkspace(bid);
    aclog(@"launch(%@) %@: SBS=%d, LSWorkspace=%d", reason, bid, sbsCode, lsRes);
    if (lsRes == 1) {
        aclog(@"launch(%@) via LSWorkspace ok: %@", reason, bid);
        return YES;
    }
    aclog(@"BOTH launch paths failed for %@ (SBS=%d LSWorkspace=%d)", bid, sbsCode, lsRes);
    return NO;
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

// Primary rule: connected to the exact dashboard SSID.
// Secondary rules: legacy Ninebot IP subnets (see dashboardWiFiKey).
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
        aclog(@"attempt(%@): no dashboard app found - check 'discovery:' lines above; log SSIDs seen on this device", reason);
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
            aclog(@"manual trigger: en0=%@, ssid=%@", en0IPv4List(), ssid ?: @"<unavailable>");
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
        aclog(@"Tweak v2.0.7 loaded into pid=%d uid=%d (ambiguous=%d disabled=%d) dir=%@",
              getpid(), getuid(), gIncludeAmbiguous, gDisabled, kDir);

        pthread_t th;
        int rc = pthread_create(&th, NULL, acWorker, NULL);
        aclog(@"worker pthread_create rc=%d", rc);
        if (rc == 0) pthread_detach(th);
    }
}
