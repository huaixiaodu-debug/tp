//
//  NinebotAutoCast daemon  v1.1.0
//
//  Purpose:
//    Runs as a root launch daemon. Polls the Wi-Fi interface (en0) IPv4 address.
//    When the device joins a Ninebot dashboard Wi-Fi network, it launches the
//    NinebotDash app via the SpringBoardServices private API. The app's own
//    Wi-Fi monitor then takes over and starts casting automatically.
//
//  Why a daemon instead of a tweak:
//    No tweak injection needed (works with Sileo alone, no ElleKit required).
//    Runs entirely from a self-contained .deb, survives app force-quits.
//
//  v1.1.0 changes (NinebotDash 1.6.6 adaptation):
//    - Dynamic bundle-id resolution: roothide's app patcher re-signs installed
//      apps with a per-install suffix (e.g. com.zyfzsi.ninebotdash.8fbaec11.
//      unsigned), so a hard-coded exact id silently fails after every IPA
//      reinstall. The daemon now scans /var/containers/Bundle/Application for
//      any bundle whose CFBundleIdentifier is `com.zyfzsi.ninebotdash` or starts
//      with that id followed by '.', and launches the best match.
//    - Failed launches no longer latch. The old build marked the Wi-Fi session
//      as handled *before* launching; one failed SBS call disabled auto-launch
//      for the entire session. Now the latch only engages on a *successful*
//      launch, retries with 5 s back-off, and re-scans the app list after a
//      failure (self-heals across reinstalls).
//    - Subnet table synced with the 1.6.6 app: ZEEHO 6.2" dashboard AP
//      (192.168.0.x) added to the ambiguous list next to 192.168.1.x.
//
//  Latching (de-dup) behaviour:
//    - Fires when a successful launch happens on entering a dashboard subnet.
//    - Does NOT re-fire while still on the same subnet (so a manual "stop
//      casting" or app kill is respected).
//    - Re-arms only after leaving the subnet (or losing Wi-Fi).
//
//  Subnet detection (mirrors the app's LocalNetworkAddress logic):
//    192.168.49.x   -> Wi-Fi Direct SoftAP / ZEEHO AE3 (unambiguous dashboard)
//    192.168.169.x  -> 4.3" dashboard AP (unambiguous dashboard)
//    192.168.1.x    -> 5"/7" dashboard default AP, but ALSO common home-router
//    192.168.0.x    -> ZEEHO 6.2" dashboard AP,  but ALSO common home-router
//                      ranges. Only used when --include-ambiguous is passed;
//                      the app itself confirms these via BLE, so the daemon
//                      skips them by default.
//
//  Debug: `ninebotautocast --resolve` prints the resolved bundle id (and every
//  candidate seen) to stdout and exits, for SSH-side diagnostics.
//
//  Build: theos (roothide / rootless / rootful), tool target.
//

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <ifaddrs.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <syslog.h>
#include <string.h>
#include <stdio.h>

#define BASE_BUNDLE_ID "com.zyfzsi.ninebotdash"
#define SBS_PATH "/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices"
#define APPS_ROOT  "/var/containers/Bundle/Application"

static BOOL gIncludeAmbiguous = NO;
static NSString *gLatchedKey = nil;          // subnet key with a confirmed launch
static NSString *gCachedBundleID = nil;      // last resolved real bundle id
static CFAbsoluteTime gNextRetryStamp = 0;   // back-off while failing

// Launch an app by bundle id through SpringBoardServices.
// Requires entitlement: com.apple.springboard.launchapplications
static BOOL launchApp(NSString *bundleID) {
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
    syslog(LOG_NOTICE, "launched %s, result=%d", [bundleID UTF8String], ret);
    return ret == 0;
}

// Score a candidate id: 0 = exact base id (preferred), 1 = suffixed variant
// (roothide-patched install). Higher is worse. NSNotFound = no match.
static NSInteger scoreBundleID(NSString *bid) {
    if (![bid isKindOfClass:[NSString class]] || bid.length == 0) return NSNotFound;
    NSString *base = @BASE_BUNDLE_ID;
    if ([bid isEqualToString:base]) return 0;
    if ([bid hasPrefix:[base stringByAppendingString:@"."]]) {
        // Accept .<hex>.unsigned, .esign, .patched, any per-install suffix.
        return 1;
    }
    return NSNotFound;
}

// Scan installed app bundles for the best match. Requires the
// com.apple.private.security.storage.AppBundles entitlement (present).
// Returns nil when nothing matches.
static NSString *scanForBundleID(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *uuidDirs =
        [fm contentsOfDirectoryAtPath:@APPS_ROOT error:nil];
    NSString *best = nil;
    NSInteger bestScore = NSNotFound;
    NSMutableArray<NSString *> *seen = [NSMutableArray array];

    for (NSString *uuid in uuidDirs) {
        NSString *uuidPath = [@APPS_ROOT stringByAppendingPathComponent:uuid];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:uuidPath isDirectory:&isDir] || !isDir) continue;
        NSArray<NSString *> *apps = [fm contentsOfDirectoryAtPath:uuidPath error:nil];
        for (NSString *app in apps) {
            if (![app.pathExtension isEqualToString:@"app"]) continue;
            NSString *appPath = [uuidPath stringByAppendingPathComponent:app];
            NSString *plistPath = [appPath stringByAppendingPathComponent:@"Info.plist"];
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plistPath];
            NSString *bid = info[@"CFBundleIdentifier"];
            NSInteger score = scoreBundleID(bid);
            if (score != NSNotFound) [seen addObject:[NSString stringWithFormat:@"%@(score=%ld)", bid, (long)score]];
            if (score != NSNotFound && score < bestScore) {
                bestScore = score;
                best = bid;
                if (score == 0) break;  // exact base id is the best possible
            }
        }
        if (bestScore == 0) break;
    }

    if (seen.count > 0) {
        syslog(LOG_NOTICE, "scan saw candidates: %s",
               [[seen componentsJoinedByString:@", "] UTF8String]);
    }
    return best;
}

// Resolve the real installed bundle id: prefer exact base id if it launches,
// otherwise scan. Result is cached until a launch fails or the process restarts.
static NSString *resolvedBundleID(void) {
    if (gCachedBundleID) return gCachedBundleID;
    gCachedBundleID = scanForBundleID();
    if (gCachedBundleID) {
        syslog(LOG_NOTICE, "resolved target bundle id: %s", [gCachedBundleID UTF8String]);
    } else {
        syslog(LOG_ERR, "no installed bundle matching %s found", BASE_BUNDLE_ID);
    }
    return gCachedBundleID;
}

// Returns the matching dashboard Wi-Fi IP as a session key, or nil when not on
// a dashboard subnet. Reads en0 (the Wi-Fi interface on iPhone).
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
        if (strncmp(ip, "192.168.49.", 11) == 0) match = YES;        // SoftAP / ZEEHO AE3
        else if (strncmp(ip, "192.168.169.", 12) == 0) match = YES;  // 4.3" AP
        else if (gIncludeAmbiguous && strncmp(ip, "192.168.1.", 10) == 0) match = YES; // 5"/7" AP or home router
        else if (gIncludeAmbiguous && strncmp(ip, "192.168.0.", 10) == 0) match = YES; // ZEEHO 6.2" AP or home router

        if (match) {
            result = [NSString stringWithUTF8String:ip];
            break;
        }
    }
    freeifaddrs(ifaddr);
    return result;
}

static void tick(CFRunLoopTimerRef timer, void *info) {
    @autoreleasepool {
        NSString *key = dashboardWiFiKey();
        if (!key) {
            if (gLatchedKey) {
                syslog(LOG_NOTICE, "left dashboard Wi-Fi, latch re-armed");
                gLatchedKey = nil;
                gNextRetryStamp = 0;
            }
            return;
        }
        if ([key isEqualToString:gLatchedKey]) return;  // already launched this session

        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now < gNextRetryStamp) return;

        NSString *bid = resolvedBundleID();
        if (!bid) {
            gNextRetryStamp = now + 10.0;
            return;
        }
        if (launchApp(bid)) {
            syslog(LOG_NOTICE, "dashboard Wi-Fi %s -> %s launched, latched",
                   [key UTF8String], [bid UTF8String]);
            gLatchedKey = [key copy];
            gNextRetryStamp = 0;
        } else {
            // Launch failed: re-scan next time (roothide suffix may have changed
            // after a reinstall) and retry after a short back-off.
            syslog(LOG_ERR, "launch of %s failed on %s, will retry",
                   [bid UTF8String], [key UTF8String]);
            gCachedBundleID = nil;
            gNextRetryStamp = now + 5.0;
        }
    }
}

int main(int argc, char *argv[]) {
    BOOL resolveOnly = NO;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--include-ambiguous") == 0) gIncludeAmbiguous = YES;
        else if (strcmp(argv[i], "--resolve") == 0) resolveOnly = YES;
    }

    if (resolveOnly) {
        @autoreleasepool {
            NSString *bid = scanForBundleID();
            printf("resolved: %s\n", bid ? [bid UTF8String] : "(none)");
            if (bid) return 0;
        }
        return 1;
    }

    openlog("NinebotAutoCast", LOG_PID | LOG_CONS, LOG_DAEMON);
    syslog(LOG_NOTICE, "daemon v1.1.0 started (include-ambiguous=%d)", gIncludeAmbiguous ? 1 : 0);

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    CFRunLoopTimerContext ctx = {0, NULL, NULL, NULL, NULL};
    CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, now + 1.0, 2.0, 0, 0, &tick, &ctx);
    CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, kCFRunLoopDefaultMode);
    CFRunLoopRun();

    return 0;
}
