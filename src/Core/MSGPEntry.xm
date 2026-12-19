// Single constructor. A group installs only once its target class exists, so a
// missing target degrades one feature rather than the tweak.

#import "MSGPlus.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "LEMStartupGuard.h"
#import "MSGPSettingsController.h"

#import <mach-o/dyld.h>

extern void MSGPInitChromeHooks(void);
extern void MSGPInitTabBarHooks(void);
extern void MSGPInitNotificationHooks(void);
extern void MSGPInitAppIconHooks(void);
extern "C" void LEMInitHushPort(void);
extern "C" void LEMInitFunPack(void);
extern "C" void LEMInitFunPack2(void);
extern "C" void LEMInitSpecialContacts(void);
extern "C" void LEMInitViewOnce(void);

/// Safe to call repeatedly: every group latches itself with MSGP_ONCE.
static void MSGPInstallHooks(void) {
    MSGPInitChromeHooks();
    MSGPInitTabBarHooks();
    MSGPInitNotificationHooks();
    MSGPInitAppIconHooks();
    LEMInitHushPort();
    LEMInitFunPack();
    LEMInitFunPack2();
    LEMInitSpecialContacts();
    LEMInitViewOnce();
}

/// Called for every image already loaded, then for each new one: a one-shot
/// %ctor would see only a fraction of the app's classes.
static void MSGPImageDidLoad(const struct mach_header *header, intptr_t slide) {
    MSGPInstallHooks();
}

%ctor {
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.facebook.Messenger"]) return;
    @autoreleasepool {
        // No bundle id is hardcoded, so a re-signed IPA still activates.
        (void)MSGPPrefs.shared;

        // Before any hook, so nothing a hook logs is wiped a moment later.
        MSGPLogClearIfDue();
        MSGPDiag(@"boot", @"v%@ on %@ into %@", MSGP_VERSION,
                 MSGPDeviceDisplayName(), NSBundle.mainBundle.bundleIdentifier);

        // What is available now, then again as each framework arrives.
        MSGPInstallHooks();
        MSGPDiag(@"startup", @"guard armed %@", LEMStartupReport());
        [NSNotificationCenter.defaultCenter
            addObserverForName:LEMStartupGuardDidChangeNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
                        MSGPDiag(@"startup", @"%@", LEMStartupReport());
                    }];
        _dyld_register_func_for_add_image(&MSGPImageDidLoad);

        MSGPLog(@"loaded into %@", NSBundle.mainBundle.bundleIdentifier);
    }
}
