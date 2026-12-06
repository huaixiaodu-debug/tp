//
//  NinebotAutoCast daemon  v1.2.0
//
//  Runs as a root launch daemon. Polls the Wi-Fi interface (en0) IPv4 address.
//  When the device joins a Ninebot dashboard Wi-Fi network, it launches the
//  NinebotDash app. The app's own Wi-Fi monitor then takes over and starts
//  casting automatically.
//
//  v1.2.0 (diagnostics + hardening build):
//    - Dual launch path: SpringBoardServices SBSLaunchApplicationWithIdentifier,
//      falling back to LSApplicationWorkspace -openApplicationWithBundleID:.
//    - Dual discovery path: filesystem scan of /var/containers/Bundle/Application
//      plus LSApplicationWorkspace -allApplications enumeration. Whichever finds
//      the app (including roothide suffixed ids like ...8fbaec11.unsigned) wins.
//    - Verbose syslog: resolved id, every launch attempt with return codes from
//      BOTH paths, and a throttled report of what en0 actually looks like when
//      no dashboard subnet matches (tells us the real subnet from SSH logs).
//    - `ninebotautocast --selftest`  : prints candidates from both discovery
//      paths, the resolved id, then ATTEMPTS a launch and prints both return
//      codes. Run over SSH to diagnose in one shot.
//    - `ninebotautocast --resolve`   : discovery only, no launch.
//
//  v1.1.0: dynamic bundle-id resolution (roothide per-install suffixes),
//  latch only on successful launch, 5 s retry back-off, ZEEHO 192.168.0.x.
//
//  Latching: engages only after a SUCCESSFUL launch for that Wi-Fi session key;
//  failures retry every 5 s and re-scan, so reinstalls self-heal.
//
//  Subnet detection (mirrors the app's LocalNetworkAddress logic):
//    192.168.49.x   -> SoftAP / ZEEHO AE3           (unambiguous)
//    192.168.169.x  -> 4.3" dashboard AP            (unambiguous)
//    192.168.1.x    -> 5"/7" AP but also home routers   \ only with
//    192.168.0.x    -> ZEEHO 6.2" AP but also home routers / --include-ambiguous
//
//  Build: theos (roothide / rootless / rootful), tool target.
//

#import <Foundation/Foundation.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <ifaddrs.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <syslog.h>
#include <string.h>
#include <stdio.h>
#include <unistd.h>
#include <stdarg.h>
#include <time.h>

// Route every syslog() call to BOTH os syslog and a tail-able file, so the
// whole diagnostic story is readable via `tail /var/log/ninebotautocast.log`
// over SSH (iOS unified log is much less convenient there).
static void aclogv(int prio, const char *fmt, ...);
#define syslog(prio, ...) aclogv((prio), __VA_ARGS__)

static void aclogv(int prio, const char *fmt, ...) {
    va_list ap;
    char buf[1200];
    va_start(ap, fmt);
    vsyslog(prio, fmt, ap);
    va_end(ap);
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    FILE *f = fopen("/var/log/ninebotautocast.log", "a");
    if (f) {
        time_t t = time(NULL);
        struct tm tmv;
        localtime_r(&t, &tmv);
        fprintf(f, "%04d-%02d-%02d %02d:%02d:%02d %s\n",
                tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
                tmv.tm_hour, tmv.tm_min, tmv.tm_sec, buf);
        fclose(f);
    }
}

#define AC_VERSION     "1.2.0"
#define BASE_BUNDLE_ID "com.zyfzsi.ninebotdash"
#define SBS_PATH "/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices"
#define LS_PATH  "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/LaunchServices"
#define APPS_ROOT  "/var/containers/Bundle/Application"

static BOOL gIncludeAmbiguous = NO;
static NSString *gLatchedKey = nil;        // subnet key with a confirmed launch
static NSString *gCachedBundleID = nil;    // resolved real bundle id
static CFAbsoluteTime gNextRetryStamp = 0; // back-off while failing
static CFAbsoluteTime gLastEn0Report = 0;  // throttle for "no match" logging

// ---------------------------------------------------------------- discovery --

// 0 = exact base id, 1 = roothide-suffixed variant, NSNotFound = no match.
static NSInteger scoreBundleID(NSString *bid) {
    if (![bid isKindOfClass:[NSString class]] || bid.length == 0) return NSNotFound;
    NSString *base = @BASE_BUNDLE_ID;
    if ([bid isEqualToString:base]) return 0;
    if ([bid hasPrefix:[base stringByAppendingString:@"."]]) return 1;
    return NSNotFound;
}

// Filesystem scan. Appends "bid(score=N)" of every match to out.
static NSString *scanFS(NSMutableArray<NSString *> *out) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *uuidDirs = [fm contentsOfDirectoryAtPath:@APPS_ROOT error:nil];
    if (!uuidDirs) {
        syslog(LOG_ERR, "scanFS: cannot list %s (AppBundles entitlement dropped by re-sign?)", APPS_ROOT);
        if (out) [out addObject:@"<cannot read /var/containers/Bundle/Application>"];
        return nil;
    }
    NSString *best = nil;
    NSInteger bestScore = NSNotFound;
    for (NSString *uuid in uuidDirs) {
        NSString *uuidPath = [@APPS_ROOT stringByAppendingPathComponent:uuid];
        NSArray<NSString *> *apps = [fm contentsOfDirectoryAtPath:uuidPath error:nil];
        for (NSString *app in apps) {
            if (![app.pathExtension isEqualToString:@"app"]) continue;
            NSString *appPath = [uuidPath stringByAppendingPathComponent:app];
            NSString *plistPath = [appPath stringByAppendingPathComponent:@"Info.plist"];
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
            NSString *bid = info[@"CFBundleIdentifier"];
            NSInteger score = scoreBundleID(bid);
            if (score == NSNotFound) continue;
            if (out) [out addObject:[NSString stringWithFormat:@"%@(score=%ld)", bid, (long)score]];
            if (score < bestScore) {
                bestScore = score;
                best = bid;
                if (score == 0) return best;  // exact id wins outright
            }
        }
    }
    return best;
}

// LSApplicationWorkspace handle (dlopen + defaultWorkspace).
static id lsWorkspace(void) {
    static id ws = nil;
    static BOOL tried = NO;
    if (tried) return ws;
    tried = YES;
    if (!dlopen(LS_PATH, RTLD_LAZY)) {
        syslog(LOG_ERR, "dlopen LaunchServices failed: %s", dlerror());
        return nil;
    }
    Class cls = NSClassFromString(@"LSApplicationWorkspace");
    if (!cls) {
        syslog(LOG_ERR, "LSApplicationWorkspace class not found");
        return nil;
    }
    id (*msg0)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    ws = msg0((id)cls, sel_registerName("defaultWorkspace"));
    return ws;
}

// Workspace enumeration. Appends matches to out.
static NSString *scanWorkspace(NSMutableArray<NSString *> *out) {
    id ws = lsWorkspace();
    if (!ws) return nil;
    NSArray *(*allApps)(id, SEL) = (NSArray *(*)(id, SEL))objc_msgSend;
    NSArray *apps = allApps(ws, sel_registerName("allApplications"));
    if (![apps isKindOfClass:[NSArray class]]) {
        syslog(LOG_ERR, "allApplications returned non-array");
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
    syslog(LOG_NOTICE, "discovery: [%s] -> resolved %s",
           cands.count ? [[cands componentsJoinedByString:@", "] UTF8String] : "no candidates",
           best ? [best UTF8String] : "(none)");
    gCachedBundleID = best;
    return best;
}

// ---------------------------------------------------------------- launching --

// SBS path. Returns YES on result==0; *sbsCode gets the raw return.
static BOOL launchViaSBS(NSString *bundleID, int *sbsCode) {
    *sbsCode = -999;
    void *handle = dlopen(SBS_PATH, RTLD_LAZY);
    if (!handle) {
        syslog(LOG_ERR, "dlopen SpringBoardServices failed: %s", dlerror());
        return NO;
    }
    int (*openApp)(CFStringRef, Boolean) =
        (int (*)(CFStringRef, Boolean))dlsym(handle, "SBSLaunchApplicationWithIdentifier");
    if (!openApp) {
        syslog(LOG_ERR, "dlsym SBSLaunchApplicationWithIdentifier failed");
        dlclose(handle);
        return NO;
    }
    CFStringRef bid = (__bridge CFStringRef)bundleID;
    int ret = openApp(bid, false);
    dlclose(handle);
    *sbsCode = ret;
    return ret == 0;
}

// LSApplicationWorkspace path. Tri-state: 1 yes, 0 refused, -1 unavailable.
static int launchViaLSWorkspace(NSString *bundleID) {
    id ws = lsWorkspace();
    if (!ws) return -1;
    BOOL (*open1)(id, SEL, id) = (BOOL (*)(id, SEL, id))objc_msgSend;
    return open1(ws, sel_registerName("openApplicationWithBundleID:"), bundleID) ? 1 : 0;
}

// Try both paths, log everything.
static BOOL tryLaunch(NSString *bid, const char *reason) {
    int sbsCode = -999;
    BOOL ok = launchViaSBS(bid, &sbsCode);
    if (ok) {
        syslog(LOG_NOTICE, "launch(%s) via SBS ok: %s", reason, [bid UTF8String]);
        return YES;
    }
    int lsRes = launchViaLSWorkspace(bid);
    syslog(LOG_NOTICE, "launch(%s) %s: SBS=%d, LSWorkspace=%d",
           reason, [bid UTF8String], sbsCode, lsRes);
    if (lsRes == 1) {
        syslog(LOG_NOTICE, "launch(%s) via LSWorkspace ok: %s", reason, [bid UTF8String]);
        return YES;
    }
    if (lsRes == 0)
        syslog(LOG_ERR, "both launch paths refused %s — id registered but SpringBoard refuses (entitlement/re-sign issue)", [bid UTF8String]);
    else
        syslog(LOG_ERR, "SBS refused %s (code %d), LSWorkspace unavailable", [bid UTF8String], sbsCode);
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

static NSString *dashboardWiFiKey(void) {
    struct ifaddrs *ifaddr = NULL;
    if (getifaddrs(&ifaddr) == -1) return nil;
    NSString *result = nil;
    for (struct ifaddrs *ifa = ifaddr; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr) continue;
        if (strcmp(ifa->ifa_name, "en0") != 0) continue;
        if (ifa->ifa_addr->sa_family != AF_INET) continue;
        struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
        char ip[INET_ADDRSTRLEN] = {0};
        inet_ntop(AF_INET, &sin->sin_addr, ip, sizeof(ip));
        BOOL match = NO;
        if (strncmp(ip, "192.168.49.", 11) == 0) match = YES;
        else if (strncmp(ip, "192.168.169.", 12) == 0) match = YES;
        else if (gIncludeAmbiguous && strncmp(ip, "192.168.1.", 10) == 0) match = YES;
        else if (gIncludeAmbiguous && strncmp(ip, "192.168.0.", 10) == 0) match = YES;
        if (match) { result = [NSString stringWithUTF8String:ip]; break; }
    }
    freeifaddrs(ifaddr);
    return result;
}

// -------------------------------------------------------------------- loop --

static void tick(CFRunLoopTimerRef timer, void *info) {
    @autoreleasepool {
        NSString *key = dashboardWiFiKey();
        if (!key) {
            if (gLatchedKey) {
                syslog(LOG_NOTICE, "left dashboard Wi-Fi, latch re-armed");
                gLatchedKey = nil;
                gNextRetryStamp = 0;
            }
            // Throttled: what does en0 actually look like? Straight answer to
            // "wrong subnet?" from the log alone.
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (now - gLastEn0Report > 60.0) {
                NSString *ips = en0IPv4List();
                if (![ips isEqualToString:@"<none>"]) {
                    syslog(LOG_NOTICE, "on Wi-Fi but no dashboard-subnet match; en0: %s", [ips UTF8String]);
                    gLastEn0Report = now;
                }
            }
            return;
        }
        if ([key isEqualToString:gLatchedKey]) return;

        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now < gNextRetryStamp) return;

        NSString *bid = resolvedBundleID();
        if (!bid) {
            gNextRetryStamp = now + 10.0;
            return;
        }
        if (tryLaunch(bid, [key UTF8String])) {
            gLatchedKey = [key copy];
            gNextRetryStamp = 0;
        } else {
            gCachedBundleID = nil;   // re-discover next attempt
            gNextRetryStamp = now + 5.0;
        }
    }
}

// ------------------------------------------------------------------- main ---

static int runSelftest(BOOL doLaunch) {
    @autoreleasepool {
        NSMutableArray<NSString *> *cands = [NSMutableArray array];
        NSString *fs = scanFS(cands);
        printf("FS scan candidates: %s\n", cands.count ? [[cands componentsJoinedByString:@", "] UTF8String] : "(none)");
        printf("FS best: %s\n", fs ? [fs UTF8String] : "(none)");
        NSMutableArray<NSString *> *cands2 = [NSMutableArray array];
        NSString *ws = scanWorkspace(cands2);
        printf("Workspace scan candidates: %s\n", cands2.count ? [[cands2 componentsJoinedByString:@", "] UTF8String] : "(none)");
        printf("Workspace best: %s\n", ws ? [ws UTF8String] : "(none)");
        NSString *bid = fs ? fs : ws;
        printf("resolved: %s\n", bid ? [bid UTF8String] : "(none)");
        printf("en0 IPv4: %s\n", [[en0IPv4List() copy] UTF8String]);
        if (!bid) return 1;
        if (!doLaunch) return 0;
        openlog("NinebotAutoCast", LOG_PID | LOG_CONS, LOG_DAEMON);
        int sbsCode = -999;
        BOOL ok = launchViaSBS(bid, &sbsCode);
        int lsRes = ok ? 0 : launchViaLSWorkspace(bid);
        printf("launch attempt: SBS=%d, LSWorkspace=%d -> %s\n",
               sbsCode, lsRes, (ok || lsRes == 1) ? "SUCCESS" : "FAILED");
        printf("meaning: SBS=0 success; SBS!=0 refused/unknown; LSWorkspace=1 success, 0 refused, -1 unavailable\n");
        return (ok || lsRes == 1) ? 0 : 1;
    }
}

int main(int argc, char *argv[]) {
    BOOL resolveOnly = NO, selftest = NO;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--include-ambiguous") == 0) gIncludeAmbiguous = YES;
        else if (strcmp(argv[i], "--resolve") == 0) resolveOnly = YES;
        else if (strcmp(argv[i], "--selftest") == 0) selftest = YES;
    }

    if (resolveOnly || selftest) return runSelftest(selftest);

    openlog("NinebotAutoCast", LOG_PID | LOG_CONS, LOG_DAEMON);
    syslog(LOG_NOTICE, "daemon v%s started (include-ambiguous=%d, pid=%d)",
           AC_VERSION, gIncludeAmbiguous ? 1 : 0, getpid());

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    CFRunLoopTimerContext ctx = {0, NULL, NULL, NULL, NULL};
    CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, now + 1.0, 2.0, 0, 0, &tick, &ctx);
    CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, kCFRunLoopDefaultMode);
    CFRunLoopRun();
    return 0;
}
