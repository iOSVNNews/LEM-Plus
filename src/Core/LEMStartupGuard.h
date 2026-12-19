// LEMStartupGuard — anti-spinner guard only:
// non-essential LEM scanners/timers are deferred until Messenger renders
// a real interface, then everything runs normally. A startup hang never
// disables features on the next launch and there is no user switch.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// YES once Messenger has rendered a real interface (not just a spinner).
/// Non-essential LEM scanners/timers stay deferred until this is YES.
BOOL LEMStartupIsReady(void);

/// One-line startup-guard diagnostics: ready/views/controls/active.
NSString *LEMStartupReport(void);

extern NSString *const LEMStartupGuardDidChangeNotification;

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
