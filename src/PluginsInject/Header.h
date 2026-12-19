// Sideload compatibility layer. Re-signing strips the entitlements the app was
// built against, so its keychain and App-Group storage break; this restores
// both, and stands down where the real entitlements are intact, because there
// these same redirects are what break it.
//
// MSGPNotifyBridge/ builds Paths.mm, PluginsInject.mm and SecRebinds.xm into a
// second dylib for the notification extension and mirrors SideloadFix.xm's two
// redirects by hand. Both processes must build the same paths, or the session
// is written where the other never looks: change one, change the other.

#import <Foundation/Foundation.h>

#if DEBUG
#define PILog(fmt, ...) NSLog(@"[LEM Plus] " fmt, ##__VA_ARGS__)
#else
#define PILog(fmt, ...) do {} while (0)
#endif

extern NSString *bundleId;

/// Resolved lazily and retried until it succeeds; nil means unresolved, not final.
extern NSString *msgpResolvedAccessGroup(void);
extern NSString *msgpAccessGroupFromEntitlements(void);

extern void rebindSecFuncs();

extern BOOL msgpClaimProcessOnce(const char *name);
extern BOOL msgpIsAppExtensionProcess(void);
extern BOOL createDirectoryIfNotExists(NSString *path);
extern BOOL prepareGroupContainer(NSURL *container);
extern BOOL prepareDefaultsContainer(NSURL *container);
extern NSURL *getAppGroupPathIfExists();

extern BOOL msgpProcessHoldsAppGroup(NSString *group);
extern BOOL msgpProcessHoldsKeychainGroup(NSString *group);
extern BOOL msgpProcessHasOriginalEntitlements(void);
extern BOOL msgpProcessHasEntitlement(NSString *key);
extern BOOL msgpShouldLeaveAppGroupAlone(NSString *group);

@interface LSBundleProxy: NSObject
@property(nonatomic, assign, readonly) NSDictionary *entitlements;
@property(nonatomic, assign, readonly) NSDictionary *groupContainerURLs;
+ (instancetype)bundleProxyForCurrentProcess;
@end
