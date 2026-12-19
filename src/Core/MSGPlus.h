// Preference and notification keys, the MSGPLog macro and the MSGP_ONCE
// deferred-install latch.

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <stdatomic.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Logging

#ifdef DEBUG
#define MSGPLog(fmt, ...) NSLog(@"[LEM Plus] " fmt, ##__VA_ARGS__)
#else
#define MSGPLog(fmt, ...) do {} while (0)
#endif

#pragma mark - Deferred hook installation

/// Installs a hook group once. Installers re-run per dyld image, on several
/// threads: a plain static BOOL let two of them %init one group and corrupt %orig.
#define MSGP_ONCE(name)                                                        \
    static _Atomic(BOOL) name = NO;                                            \
    for (BOOL name##_expected = NO;                                            \
         atomic_compare_exchange_strong(&name, &name##_expected, YES);)

#pragma mark - Notifications

/// Posted on any preference change, so live views re-read without a relaunch.
extern NSNotificationName const MSGPSettingsDidChangeNotification;

/// Carries @c MSGPTabBarFractionKey, 0 = fully visible. Nothing posts it yet.
extern NSNotificationName const MSGPTabBarVisibilityDidChangeNotification;
extern NSString *const MSGPTabBarFractionKey;

#pragma mark - Preference keys

// The string values deliberately differ from the constant names.

extern NSString *const MSGPKeyLanguage;
extern NSString *const MSGPKeySelectedAppIcon;  // In-tweak UI language ("" = English/Base, "fr", …)
// Written by the welcome screen's own switch, never by showing it.

#pragma mark - View tags
// An injected view is found again by tag, so layout cannot stack duplicates.

typedef NS_ENUM(NSInteger, MSGPViewTag) {
    MSGPTabBarItemTag = 0x6567902, // "msgp" in leetspeak-adjacent hex, just needs to be unique
    MSGPTabBarGlassTag = 0x6567904,
    MSGPMenuPlusRowTag = 0x6567905,
};

NS_ASSUME_NONNULL_END
