//
//  NinebotAutoCast daemon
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
//  Latching (de-dup) behaviour:
//    - Fires exactly once when entering a dashboard subnet.
//    - Does NOT re-fire while still on the same subnet (so a manual "stop
//      casting" or app kill is respected).
//    - Re-arms only after leaving the subnet (or losing Wi-Fi).
//
//  Subnet detection (matches the app's LocalNetworkAddress logic):
//    192.168.49.x   -> Wi-Fi Direct SoftAP (unambiguous dashboard)
//    192.168.169.x  -> 4.3" dashboard AP (unambiguous dashboard)
//    192.168.1.x    -> ambiguous (home routers); only used when --include-ambiguous is passed.
//                      Normally the app itself handles this case with BLE
//                      confirmation, so the daemon deliberately skips it by default.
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

#define TARGET_BUNDLE_ID "com.zyfzsi.ninebotdash"
#define SBS_PATH "/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices"

static BOOL gIncludeAmbiguous = NO;
static NSString *gLastMatchedKey = nil;

// Launch an app by bundle id through SpringBoardServices.
// Requires entitlement: com.apple.springboard.launchapplications
static BOOL launchApp(const char *bundleID) {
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
    CFStringRef bid = CFStringCreateWithCString(NULL, bundleID, kCFStringEncodingUTF8);
    int ret = openApp(bid, false);
    if (bid) CFRelease(bid);
    dlclose(handle);
    syslog(LOG_NOTICE, "launched %s, result=%d", bundleID, ret);
    return ret == 0;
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
        if (strncmp(ip, "192.168.49.", 11) == 0) match = YES;        // SoftAP
        else if (strncmp(ip, "192.168.169.", 12) == 0) match = YES;  // 4.3" AP
        else if (gIncludeAmbiguous && strncmp(ip, "192.168.1.", 10) == 0) match = YES;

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
        if (key) {
            if (![key isEqualToString:gLastMatchedKey]) {
                syslog(LOG_NOTICE, "dashboard Wi-Fi detected (%s), launching NinebotDash",
                       [key UTF8String]);
                gLastMatchedKey = [key copy];
                launchApp(TARGET_BUNDLE_ID);
            }
        } else {
            if (gLastMatchedKey) {
                syslog(LOG_NOTICE, "left dashboard Wi-Fi, latch re-armed");
                gLastMatchedKey = nil;
            }
        }
    }
}

int main(int argc, char *argv[]) {
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--include-ambiguous") == 0) gIncludeAmbiguous = YES;
    }

    openlog("NinebotAutoCast", LOG_PID | LOG_CONS, LOG_DAEMON);
    syslog(LOG_NOTICE, "daemon started (include-ambiguous=%d)", gIncludeAmbiguous ? 1 : 0);

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    CFRunLoopTimerContext ctx = {0, NULL, NULL, NULL, NULL};
    CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, now + 1.0, 2.0, 0, 0, &tick, &ctx);
    CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, kCFRunLoopDefaultMode);
    CFRunLoopRun();

    return 0;
}
