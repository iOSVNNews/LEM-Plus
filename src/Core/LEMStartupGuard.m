// LEMStartupGuard.m — see LEMStartupGuard.h. In-memory only: nothing is
// persisted, so a hang/crash can never turn features off next launch.

#import "LEMStartupGuard.h"

#import <UIKit/UIKit.h>
#import <stdatomic.h>

// A real Messenger interface has far more views/controls than this; a
// white loading screen does not. If the app stays active past the timeout
// without reaching that point, non-essential features simply stay deferred
// for the rest of this launch (keep-unsent + privacy suppression stay live
// via MSGPPrefs) and the next launch starts completely fresh.
static const NSTimeInterval kStartupTimeout = 25;
static const NSUInteger kStartupMinViews = 48;
static const NSUInteger kStartupMinControls = 4;
NSString *const LEMStartupGuardDidChangeNotification =
    @"LEMStartupGuardDidChangeNotification";

static _Atomic(BOOL) gStartupReady = NO;
static _Atomic(NSUInteger) gStartupViews = 0;
static _Atomic(NSUInteger) gStartupControls = 0;
static NSTimeInterval gStartupActiveElapsed = 0;
static dispatch_once_t gBeginOnce;

static void LEMStartupCountViews(UIView *view, NSUInteger *views,
                                 NSUInteger *controls, NSUInteger *budget) {
    if (!view || *budget == 0 || view.hidden || view.alpha < 0.05) return;
    (*budget)--;
    (*views)++;
    if ([view isKindOfClass:UIControl.class] ||
        [view isKindOfClass:UILabel.class] ||
        [view isKindOfClass:UITableView.class] ||
        [view isKindOfClass:UICollectionView.class]) {
        (*controls)++;
    }
    for (UIView *subview in view.subviews) {
        LEMStartupCountViews(subview, views, controls, budget);
        if (*budget == 0) break;
    }
}

static BOOL LEMStartupInterfaceLooksReady(void) {
    NSUInteger views = 0, controls = 0, budget = 400;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden || window.alpha < 0.05 ||
                window.windowLevel != UIWindowLevelNormal) continue;
            LEMStartupCountViews(window, &views, &controls, &budget);
        }
    }
    atomic_store(&gStartupViews, views);
    atomic_store(&gStartupControls, controls);
    return views >= kStartupMinViews && controls >= kStartupMinControls;
}

static void LEMStartupPostChange(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:LEMStartupGuardDidChangeNotification object:nil];
    });
}

static void LEMStartupBegin(void) {
    dispatch_once(&gBeginOnce, ^{
        if (![NSBundle.mainBundle.bundleIdentifier
                isEqualToString:@"com.facebook.Messenger"]) {
            atomic_store(&gStartupReady, YES); // appex/widget: never guard
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            // A retained repeating timer, never a recursive weak block:
            // the 2026-12-16 launch crash was objc_loadWeakRetained on the
            // weak reference to this monitor's stack block. The timer is
            // static so it cannot die under its own callback, and it
            // invalidates itself as soon as the guard reaches a verdict.
            static NSTimer *monitorTimer;
            monitorTimer = [NSTimer timerWithTimeInterval:0.75
                                                  repeats:YES
                                                    block:^(NSTimer *timer) {
                if (atomic_load(&gStartupReady)) {
                    [timer invalidate];
                    monitorTimer = nil;
                    return;
                }
                if (UIApplication.sharedApplication.applicationState !=
                    UIApplicationStateActive) {
                    return;
                }
                if (LEMStartupInterfaceLooksReady()) {
                    [timer invalidate];
                    monitorTimer = nil;
                    if (!atomic_exchange(&gStartupReady, YES))
                        LEMStartupPostChange();
                    return;
                }
                gStartupActiveElapsed += 0.75;
                if (gStartupActiveElapsed >= kStartupTimeout) {
                    [timer invalidate];
                    monitorTimer = nil;
                    LEMStartupPostChange(); // deferred for this launch only
                }
            }];
            [NSRunLoop.mainRunLoop addTimer:monitorTimer
                                    forMode:NSRunLoopCommonModes];
            [monitorTimer fire];
        });
    });
}

BOOL LEMStartupIsReady(void) {
    LEMStartupBegin();
    return atomic_load(&gStartupReady);
}

NSString *LEMStartupReport(void) {
    LEMStartupBegin();
    return [NSString stringWithFormat:
        @"ready=%d views=%lu controls=%lu active=%.1fs",
        atomic_load(&gStartupReady),
        (unsigned long)atomic_load(&gStartupViews),
        (unsigned long)atomic_load(&gStartupControls),
        gStartupActiveElapsed];
}
