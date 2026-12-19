// LEM Hush port: original Objective-C implementation of the HushMessenger
// ideas that have a safe, local iOS equivalent. Android code is not copied;
// every feature is grouped in LEM Mod and defaults off.

#import <UIKit/UIKit.h>
#import "LEMStartupGuard.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "MSGPToast.h"

static NSString *const kHideRead = @"lem.hush.hideReadReceipts";
static NSString *const kAnonStories = @"lem.hush.anonymousStories";
static NSString *const kHideScreenshot = @"lem.hush.hideScreenshotNotice";
static NSString *const kHideTyping = @"lem.hush.hideTypingIndicator";
static NSString *const kHideMetaAI = @"lem.hush.hideMetaAI";
static NSString *const kHideAlsoMeta = @"lem.hush.hideAlsoFromMeta";
static NSString *const kHideClutter = @"lem.hush.hideClutter";
static NSString *const kHideBadges = @"lem.hush.hideTabBadges";
static NSString *const kHidePeople = @"lem.hush.hidePeopleTab";
static NSString *const kHideNotifications = @"lem.hush.hideNotificationsTab";
static NSString *const kSquareAvatars = @"lem.hush.squareAvatars";
static NSString *const kHiddenChats = @"lem.hush.hiddenChats";
static NSString *const kStoryReply = @"lem.hush.hideStoryReplyBar";
static NSString *const kStoryAdvance = @"lem.hush.noStoryAutoAdvance";
static NSString *const kStoryLoop = @"lem.hush.loopStories";
static NSString *const kSaveLongPress = @"lem.hush.saveMediaLongPress";
static NSString *const kHD = @"lem.hush.hdUpload";
static NSString *const kExternalLinks = @"lem.hush.externalLinks";
// Retired preference from the removed ask-before-call feature. It is only
// named here so old values are excluded from backup/restore; nothing reads
// it to alter Messenger's native call path.
static NSString *const kRetiredConfirmCall = @"lem.hush.confirmCall";

static BOOL LEMOn(NSString *key) { return [MSGPPrefs.shared boolForKey:key]; }

extern BOOL LEMProcessHasEntitlement(NSString *key);
extern NSString *LEMProcessEntitlementString(NSString *key);
extern BOOL LEMProcessHasOriginalEntitlements(void);

// Call guard: while Messenger's call UI is on screen, LEM's periodic view
// scanner stands down so nothing of ours walks the view tree or touches
// layout on the main thread during RTC setup. Detection is by the presented
// controller's class name only; no call class is hooked.
static BOOL LEMCallUIActive(void) {
    @try {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *window in [(UIWindowScene *)scene windows]) {
                UIViewController *vc = window.rootViewController;
                while (vc.presentedViewController) vc = vc.presentedViewController;
                NSString *name = NSStringFromClass(vc.class);
                if ([name containsString:@"RTC"] ||
                    [name containsString:@"CallViewController"] ||
                    [name containsString:@"CallingViewController"]) {
                    return YES;
                }
            }
        }
    } @catch (NSException *exception) {
        (void)exception;
    }
    return NO;
}

#pragma mark - Runtime swizzle helpers

static NSMutableDictionary<NSString *, NSValue *> *gOriginals;
static NSMutableSet<NSString *> *gInstalled;
static dispatch_queue_t gInstallQueue;

static NSString *LEMMethodKey(Class cls, SEL sel, BOOL isClass) {
    return [NSString stringWithFormat:@"%@|%@|%d", NSStringFromClass(cls),
            NSStringFromSelector(sel), isClass];
}

static IMP LEMOriginal(id object, SEL sel, BOOL isClass) {
    Class cls = isClass ? object_getClass(object) : [object class];
    // Walk up: a hook may be installed on the class that declares the method
    // while the receiver is a subclass. Synchronized with LEMInstall: a hook
    // can fire on another thread while a later image load installs more.
    @synchronized (gOriginals ?: [NSNull null]) {
        while (cls) {
            NSValue *value = gOriginals[LEMMethodKey(cls, sel, isClass)];
            if (value) return (IMP)value.pointerValue;
            cls = class_getSuperclass(cls);
        }
    }
    return NULL;
}

static void LEMInstall(Class cls, SEL sel, IMP replacement, BOOL isClass) {
    if (!cls || !sel || !replacement) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gOriginals = [NSMutableDictionary dictionary];
        gInstalled = [NSMutableSet set];
        gInstallQueue = dispatch_queue_create("lem.hush.install", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_sync(gInstallQueue, ^{
        NSString *key = LEMMethodKey(cls, sel, isClass);
        if ([gInstalled containsObject:key]) return;
        Method method = isClass ? class_getClassMethod(cls, sel)
                                : class_getInstanceMethod(cls, sel);
        if (!method) return;
        IMP original = method_getImplementation(method);
        const char *types = method_getTypeEncoding(method);
        Class target = isClass ? object_getClass(cls) : cls;
        // Record the original BEFORE swapping the IMP: the replacement can
        // fire on another thread the instant it is installed, and a missing
        // original would silently swallow that call (e.g. a call-button tap).
        @synchronized (gOriginals) {
            gOriginals[key] = [NSValue valueWithPointer:(void *)original];
        }
        [gInstalled addObject:key];
        if (!class_addMethod(target, sel, replacement, types)) {
            method_setImplementation(method, replacement);
        }
    });
}

#define LEM_CALL_VOID(object, sel) do { \
    IMP _imp = LEMOriginal((object), (sel), NO); \
    if (_imp) ((void (*)(id, SEL))_imp)((object), (sel)); \
} while (0)

#pragma mark - Privacy: read receipts

static const void *kLEMReadOriginalKey = &kLEMReadOriginalKey;
static void LEMApplyReadFlag(id controller) {
    Ivar ivar = class_getInstanceVariable([controller class], "_disableReadReceipts");
    if (!ivar) return;
    BOOL *flag = (BOOL *)((char *)(__bridge void *)controller + ivar_getOffset(ivar));
    NSNumber *original = objc_getAssociatedObject(controller, kLEMReadOriginalKey);
    if (!original) {
        original = @(*flag);
        objc_setAssociatedObject(controller, kLEMReadOriginalKey, original,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    *flag = original.boolValue || LEMOn(kHideRead);
}

static void LEMMessageListViewDidLoad(id self, SEL _cmd) {
    LEM_CALL_VOID(self, _cmd);
    LEMApplyReadFlag(self);
}
static void LEMMessageListViewWillAppear(id self, SEL _cmd, BOOL animated) {
    LEMApplyReadFlag(self);
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (imp) ((void (*)(id, SEL, BOOL))imp)(self, _cmd, animated);
    LEMApplyReadFlag(self);
}

#pragma mark - Privacy: stories

// Counts only, never story/bucket identifiers: the log has to prove the
// suppression fired on device without recording whose story was watched.
static NSUInteger gStorySuppressed;
static void LEMStoryNoteSuppressed(NSString *path) {
    gStorySuppressed++;
    MSGPDiag(@"story", @"anonymous suppressed %@ count=%lu",
             path, (unsigned long)gStorySuppressed);
}

static void LEMStorySendSeen(id self, SEL _cmd, id ids, id result, BOOL logs) {
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (!imp) return;
    BOOL anonymous = LEMOn(kAnonStories);
    if (anonymous) LEMStoryNoteSuppressed(@"sendSeen");
    // The funnel still runs with an empty dictionary so Messenger's own
    // per-bucket bookkeeping/completion path is not left waiting; there
    // is simply nothing in it to report as seen.
    id sent = anonymous ? @{} : ids;
    ((void (*)(id, SEL, id, id, BOOL))imp)(self, _cmd, sent, result, logs);
}
static void LEMStorySuppressVoid(id self, SEL _cmd) {
    if (LEMOn(kAnonStories)) {
        LEMStoryNoteSuppressed(NSStringFromSelector(_cmd));
        return;
    }
    LEM_CALL_VOID(self, _cmd);
}
static void LEMStorySuppressOne(id self, SEL _cmd, id arg) {
    if (LEMOn(kAnonStories)) {
        LEMStoryNoteSuppressed(NSStringFromSelector(_cmd));
        return;
    }
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (imp) ((void (*)(id, SEL, id))imp)(self, _cmd, arg);
}
static void LEMStorySuppressTwo(id self, SEL _cmd, id a, id b) {
    if (LEMOn(kAnonStories)) {
        LEMStoryNoteSuppressed(NSStringFromSelector(_cmd));
        return;
    }
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (imp) ((void (*)(id, SEL, id, id))imp)(self, _cmd, a, b);
}
static void LEMStorySuppressThree(id self, SEL _cmd, id a, id b, BOOL c) {
    if (LEMOn(kAnonStories)) {
        LEMStoryNoteSuppressed(NSStringFromSelector(_cmd));
        return;
    }
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (imp) ((void (*)(id, SEL, id, id, BOOL))imp)(self, _cmd, a, b, c);
}
static void LEMStoryReplyBar(id self, SEL _cmd) {
    if (LEMOn(kStoryReply)) return;
    LEM_CALL_VOID(self, _cmd);
}
static void LEMStoryMoveNext(id self, SEL _cmd, NSInteger category, BOOL fromTap) {
    if (!fromTap && LEMOn(kStoryAdvance)) return;
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (imp) ((void (*)(id, SEL, NSInteger, BOOL))imp)(self, _cmd, category, fromTap);
}
static void LEMStoryVideoEnded(id self, SEL _cmd, id note) {
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (imp) ((void (*)(id, SEL, id))imp)(self, _cmd, note);
    if (LEMOn(kStoryLoop) && [self respondsToSelector:@selector(startTimer)]) {
        ((void (*)(id, SEL))objc_msgSend)(self, @selector(startTimer));
    }
}

#pragma mark - Privacy: screenshot notice

static void LEMScreenshotSuppressOne(id self, SEL _cmd, id arg) {
    if (LEMOn(kHideScreenshot)) return;
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (imp) ((void (*)(id, SEL, id))imp)(self, _cmd, arg);
}
static void LEMCaptureSuppress(id self, SEL _cmd) {
    if (LEMOn(kHideScreenshot)) return;
    LEM_CALL_VOID(self, _cmd);
}
static id LEMAddScreenshotObserver(id self, SEL _cmd, NSNotificationName name,
                                   id object, NSOperationQueue *queue,
                                   void (^block)(NSNotification *)) {
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (!imp) return nil;
    void (^useBlock)(NSNotification *) = block;
    if ([name isEqualToString:UIApplicationUserDidTakeScreenshotNotification] && block) {
        useBlock = ^(NSNotification *note) {
            if (!LEMOn(kHideScreenshot)) block(note);
        };
    }
    return ((id (*)(id, SEL, NSNotificationName, id, NSOperationQueue *,
                    void (^)(NSNotification *)))imp)(self, _cmd, name, object, queue, useBlock);
}

#pragma mark - Interface cleanup

static const void *kLEMManagedHiddenKey = &kLEMManagedHiddenKey;
static const void *kLEMManagedAlphaKey = &kLEMManagedAlphaKey;
static const void *kLEMManagedRadiusKey = &kLEMManagedRadiusKey;

static void LEMSetManagedHidden(UIView *view, BOOL hidden) {
    if (hidden) {
        if (!objc_getAssociatedObject(view, kLEMManagedHiddenKey)) {
            objc_setAssociatedObject(view, kLEMManagedHiddenKey, @(view.hidden),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
    } else {
        NSNumber *original = objc_getAssociatedObject(view, kLEMManagedHiddenKey);
        if (original) {
            view.hidden = original.boolValue;
            objc_setAssociatedObject(view, kLEMManagedHiddenKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static NSString *LEMViewText(UIView *view) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (view.accessibilityLabel.length) [parts addObject:view.accessibilityLabel];
    if ([view isKindOfClass:UILabel.class] && [(UILabel *)view text].length) {
        [parts addObject:[(UILabel *)view text]];
    }
    if ([view isKindOfClass:UIButton.class]) {
        NSString *title = [(UIButton *)view titleForState:UIControlStateNormal];
        if (title.length) [parts addObject:title];
    }
    return [parts componentsJoinedByString:@"\n"];
}

static NSString *LEMTreeText(UIView *root, NSUInteger *budget) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count && *budget > 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        (*budget)--;
        NSString *text = LEMViewText(view);
        if (text.length) [parts addObject:text];
        [queue addObjectsFromArray:view.subviews];
    }
    return [parts componentsJoinedByString:@"\n"];
}

static NSString *LEMNormalized(NSString *text) {
    NSString *folded = [text stringByFoldingWithOptions:NSDiacriticInsensitiveSearch
                                                 locale:NSLocale.currentLocale];
    return folded.lowercaseString ?: @"";
}

static void LEMMetaAILayout(id self, SEL _cmd) {
    LEM_CALL_VOID(self, _cmd);
    LEMSetManagedHidden((UIView *)self, LEMOn(kHideMetaAI));
}

static void LEMMenuTableLayout(id self, SEL _cmd) {
    LEM_CALL_VOID(self, _cmd);
    UITableView *table = (UITableView *)self;
    BOOL hide = LEMOn(kHideAlsoMeta);
    CGFloat sectionTop = CGFLOAT_MAX;
    Class header = objc_getClass("MSGListSectionHeaderView");
    if (hide && header) {
        for (UITableViewCell *cell in table.visibleCells) {
            NSUInteger budget = 80;
            NSString *text = LEMNormalized(LEMTreeText(cell, &budget));
            BOOL isHeader = NO;
            NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:cell];
            while (queue.count) {
                UIView *view = queue.firstObject;
                [queue removeObjectAtIndex:0];
                if ([view isKindOfClass:header]) { isHeader = YES; break; }
                [queue addObjectsFromArray:view.subviews];
            }
            if (isHeader && ([text containsString:@"also from meta"] ||
                             [text containsString:@"cung tu meta"])) {
                sectionTop = MIN(sectionTop, CGRectGetMinY(cell.frame));
            }
        }
    }
    for (UITableViewCell *cell in table.visibleCells) {
        BOOL inSection = sectionTop != CGFLOAT_MAX &&
                         CGRectGetMinY(cell.frame) >= sectionTop;
        // Only restore cells we hid; never fight Messenger's own hidden state.
        if (inSection || objc_getAssociatedObject(cell, kLEMManagedHiddenKey)) {
            LEMSetManagedHidden(cell, inSection);
        }
    }
}

static void LEMTabBarLayout(id self, SEL _cmd) {
    LEM_CALL_VOID(self, _cmd);
    UIView *bar = (UIView *)self;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:bar.subviews];
    NSUInteger budget = 500;
    while (queue.count && budget-- > 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        [queue addObjectsFromArray:view.subviews];
        NSString *className = NSStringFromClass(view.class);
        if ([className localizedCaseInsensitiveContainsString:@"badge"]) {
            LEMSetManagedHidden(view, LEMOn(kHideBadges));
            continue;
        }
        NSString *label = LEMNormalized(view.accessibilityLabel ?: @"");
        BOOL people = [label isEqualToString:@"people"] ||
                      [label isEqualToString:@"moi nguoi"] ||
                      [label hasPrefix:@"people,"] || [label hasPrefix:@"moi nguoi,"];
        BOOL notifications = [label isEqualToString:@"notifications"] ||
                             [label isEqualToString:@"thong bao"] ||
                             [label hasPrefix:@"notifications,"] ||
                             [label hasPrefix:@"thong bao,"];
        if (!people && !notifications) continue;
        BOOL hide = (people && LEMOn(kHidePeople)) ||
                    (notifications && LEMOn(kHideNotifications));
        if (hide) {
            if (!objc_getAssociatedObject(view, kLEMManagedAlphaKey)) {
                objc_setAssociatedObject(view, kLEMManagedAlphaKey, @(view.alpha),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            view.alpha = 0;
            view.userInteractionEnabled = NO;
        } else {
            NSNumber *alpha = objc_getAssociatedObject(view, kLEMManagedAlphaKey);
            if (alpha) {
                view.alpha = alpha.doubleValue;
                view.userInteractionEnabled = YES;
                objc_setAssociatedObject(view, kLEMManagedAlphaKey, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }
}

#pragma mark - Periodic local scan (typing / clutter / hidden chats / avatars)

static BOOL LEMScanNeeded(void) {
    return LEMOn(kHideTyping) || LEMOn(kHideClutter) || LEMOn(kSquareAvatars) ||
           ([MSGPPrefs.shared stringForKey:kHiddenChats].length > 0);
}

static NSArray<NSString *> *LEMHiddenNames(void) {
    NSString *raw = [MSGPPrefs.shared stringForKey:kHiddenChats] ?: @"";
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *part in [raw componentsSeparatedByCharactersInSet:
                            [NSCharacterSet characterSetWithCharactersInString:@",\n;"]]) {
        NSString *name = LEMNormalized([part stringByTrimmingCharactersInSet:
                                        NSCharacterSet.whitespaceAndNewlineCharacterSet]);
        if (name.length) [names addObject:name];
    }
    return names;
}

static UIView *LEMCellAncestor(UIView *view) {
    UIView *current = view;
    while (current) {
        if ([current isKindOfClass:UITableViewCell.class] ||
            [current isKindOfClass:UICollectionViewCell.class]) return current;
        current = current.superview;
    }
    return nil;
}

static void LEMScanView(UIView *view, NSUInteger *budget, NSArray<NSString *> *names) {
    if (!view || *budget == 0) return;
    (*budget)--;
    @try {
        NSString *text = LEMNormalized(LEMViewText(view));
        if (text.length) {
            BOOL typing = [text containsString:@"dang nhap"] ||
                          [text containsString:@"is typing"] ||
                          [text containsString:@"typing..."];
            if (typing && view.bounds.size.height < 70) {
                LEMSetManagedHidden(view, LEMOn(kHideTyping));
            }
        }

        UIView *cell = LEMCellAncestor(view);
        if (cell == view && view.bounds.size.height >= 36 &&
            view.bounds.size.height <= 180) {
            NSUInteger textBudget = 120;
            NSString *cellText = LEMNormalized(LEMTreeText(view, &textBudget));
            NSString *firstLine = [cellText componentsSeparatedByString:@"\n"].firstObject ?: @"";
            BOOL clutter = NO;
            if (LEMOn(kHideClutter)) {
                for (NSString *phrase in @[@"people you may know", @"ban co the biet",
                                           @"goi y ket ban", @"suggested for you",
                                           @"goi y cho ban", @"meta ai",
                                           @"also from meta", @"cung tu meta"]) {
                    if ([firstLine hasPrefix:phrase] ||
                        [cellText isEqualToString:phrase]) { clutter = YES; break; }
                }
            }
            BOOL hiddenChat = NO;
            for (NSString *name in names) {
                if ([firstLine isEqualToString:name] ||
                    [firstLine hasPrefix:[name stringByAppendingString:@" "]]) {
                    hiddenChat = YES;
                    break;
                }
            }
            if (clutter || hiddenChat ||
                objc_getAssociatedObject(view, kLEMManagedHiddenKey)) {
                LEMSetManagedHidden(view, clutter || hiddenChat);
            }
        }

        if ([view isKindOfClass:UIImageView.class] && LEMCellAncestor(view)) {
            CGFloat w = view.bounds.size.width, h = view.bounds.size.height;
            if (w >= 32 && w <= 76 && fabs(w - h) < 3 && [(UIImageView *)view image]) {
                if (LEMOn(kSquareAvatars)) {
                    if (!objc_getAssociatedObject(view, kLEMManagedRadiusKey) &&
                        view.layer.cornerRadius > w * 0.32) {
                        objc_setAssociatedObject(view, kLEMManagedRadiusKey,
                                                 @(view.layer.cornerRadius),
                                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        view.layer.cornerRadius = 9;
                        view.clipsToBounds = YES;
                    }
                } else {
                    NSNumber *radius = objc_getAssociatedObject(view, kLEMManagedRadiusKey);
                    if (radius) {
                        view.layer.cornerRadius = radius.doubleValue;
                        objc_setAssociatedObject(view, kLEMManagedRadiusKey, nil,
                                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                }
            }
        }
    } @catch (NSException *exception) {
        (void)exception;
    }
    for (UIView *child in [view.subviews copy]) {
        LEMScanView(child, budget, names);
        if (*budget == 0) return;
    }
}

static void LEMScanTick(void) {
    if (LEMCallUIActive()) return;
    if (!LEMScanNeeded()) return;
    NSArray<NSString *> *names = LEMHiddenNames();
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
            [windows addObjectsFromArray:[(UIWindowScene *)scene windows]];
        }
    }
    if (!windows.count) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [windows addObjectsFromArray:UIApplication.sharedApplication.windows];
#pragma clang diagnostic pop
    }
    for (UIWindow *window in windows) {
        if (window.hidden || window.alpha < 0.05) continue;
        NSUInteger budget = 3500;
        LEMScanView(window, &budget, names);
    }
}

static void LEMStartScanner(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSTimer scheduledTimerWithTimeInterval:1.4 repeats:YES
                                              block:^(NSTimer *timer) {
                (void)timer;
                if (LEMStartupIsReady()) LEMScanTick();
            }];
        });
    });
}

#pragma mark - Media

static BOOL LEMHDEnabled(id self, SEL _cmd, id mailbox) {
    if (LEMOn(kHD)) return YES;
    IMP imp = LEMOriginal(self, _cmd, YES);
    return imp ? ((BOOL (*)(id, SEL, id))imp)(self, _cmd, mailbox) : NO;
}
static BOOL LEMHDTranscode(id self, SEL _cmd, id arg) {
    if (LEMOn(kHD)) return YES;
    IMP imp = LEMOriginal(self, _cmd, NO);
    return imp ? ((BOOL (*)(id, SEL, id))imp)(self, _cmd, arg) : NO;
}
static void LEMHDSet(id self, SEL _cmd, BOOL hd, BOOL viewOnce) {
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (imp) ((void (*)(id, SEL, BOOL, BOOL))imp)(self, _cmd, hd || LEMOn(kHD), viewOnce);
}

@interface LEMSaveTarget : NSObject
@property (nonatomic, weak) UIViewController *controller;
@end
@implementation LEMSaveTarget
- (void)handle:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan || !LEMOn(kSaveLongPress)) return;
    UIView *view = self.controller.view;
    if (!view || view.bounds.size.width < 10) return;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:view.bounds.size];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [view drawViewHierarchyInRect:view.bounds afterScreenUpdates:NO];
    }];
    if (image) {
        UIImageWriteToSavedPhotosAlbum(image, self,
            @selector(image:didFinishSavingWithError:contextInfo:), NULL);
    }
}
- (void)image:(UIImage *)image didFinishSavingWithError:(NSError *)error
  contextInfo:(void *)contextInfo {
    (void)image; (void)contextInfo;
    [MSGPToastManager.shared
        showMessage:error ? @"Lưu ảnh thất bại" : @"Đã lưu ảnh đang xem"
            success:error == nil];
}
@end

static const void *kLEMSaveTargetKey = &kLEMSaveTargetKey;
static void LEMMediaViewDidAppear(id self, SEL _cmd, BOOL animated) {
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (imp) ((void (*)(id, SEL, BOOL))imp)(self, _cmd, animated);
    if (!LEMOn(kSaveLongPress)) return;
    UIViewController *controller = (UIViewController *)self;
    if (objc_getAssociatedObject(controller, kLEMSaveTargetKey)) return;
    LEMSaveTarget *target = [[LEMSaveTarget alloc] init];
    target.controller = controller;
    UILongPressGestureRecognizer *press =
        [[UILongPressGestureRecognizer alloc] initWithTarget:target
                                                      action:@selector(handle:)];
    press.minimumPressDuration = 0.8;
    press.cancelsTouchesInView = NO;
    [controller.view addGestureRecognizer:press];
    objc_setAssociatedObject(controller, kLEMSaveTargetKey, target,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - External links

static id LEMIvar(id object, const char *name) {
    Ivar ivar = object ? class_getInstanceVariable([object class], name) : NULL;
    return ivar ? object_getIvar(object, ivar) : nil;
}
static BOOL LEMIsMessengerSurface(NSURL *url) {
    NSString *host = url.host.lowercaseString ?: @"";
    BOOL facebook = [host isEqualToString:@"facebook.com"] ||
                    [host hasSuffix:@".facebook.com"] ||
                    [host isEqualToString:@"fb.com"] || [host hasSuffix:@".fb.com"];
    if (!facebook) return NO;
    NSArray<NSString *> *parts = url.pathComponents;
    NSString *first = parts.count > 1 ? parts[1].lowercaseString : @"";
    return [@[@"marketplace", @"help", @"privacy", @"legal", @"policies", @"terms",
              @"business", @"oauth_account_linking", @"settings", @"payments_terms"]
            containsObject:first];
}
static NSURL *LEMExternalURL(id browser) {
    if (!browser || !LEMOn(kExternalLinks)) return nil;
    NSURL *url = LEMIvar(browser, "_originalURL");
    if (![url isKindOfClass:NSURL.class] &&
        [browser respondsToSelector:@selector(currentURLForSwift)]) {
        url = ((id (*)(id, SEL))objc_msgSend)(browser, @selector(currentURLForSwift));
    }
    if (![url isKindOfClass:NSURL.class]) return nil;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return nil;
    if (LEMIsMessengerSurface(url)) return nil;
    return url;
}
static void LEMOpenExternal(NSURL *url) {
    // UIApplication's own IMP, bypassing Messenger's plugin override.
    IMP imp = class_getMethodImplementation(UIApplication.class,
        @selector(openURL:options:completionHandler:));
    if (!imp || !url) return;
    ((void (*)(id, SEL, NSURL *, NSDictionary *, void (^)(BOOL)))imp)(
        UIApplication.sharedApplication,
        @selector(openURL:options:completionHandler:), url, @{}, nil);
}
static id LEMBrowserWithin(UIViewController *presented) {
    Class web = objc_getClass("MSGWebViewController");
    if (!presented || !web) return nil;
    if ([presented isKindOfClass:web]) return presented;
    NSMutableArray<UIViewController *> *children = [NSMutableArray array];
    if ([presented isKindOfClass:UINavigationController.class]) {
        [children addObjectsFromArray:[(UINavigationController *)presented viewControllers]];
    }
    [children addObjectsFromArray:presented.childViewControllers];
    for (UIViewController *child in children) {
        if ([child isKindOfClass:web]) return child;
    }
    return nil;
}
static void LEMPresent(id self, SEL _cmd, UIViewController *vc, BOOL animated,
                       void (^completion)(void)) {
    NSURL *url = LEMExternalURL(LEMBrowserWithin(vc));
    if (url) {
        LEMOpenExternal(url);
        if (completion) completion();
        return;
    }
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (imp) ((void (*)(id, SEL, UIViewController *, BOOL, void (^)(void)))imp)(
        self, _cmd, vc, animated, completion);
}
static void LEMWebWillPresent(id self, SEL _cmd, BOOL reuse) {
    IMP imp = LEMOriginal(self, _cmd, NO);
    if (imp) ((void (*)(id, SEL, BOOL))imp)(self, _cmd, reuse);
    NSURL *url = LEMExternalURL(self);
    if (!url) return;
    LEMOpenExternal(url);
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *controller = (UIViewController *)self;
        if ([controller respondsToSelector:@selector(didPressCloseButton)]) {
            ((void (*)(id, SEL))objc_msgSend)(controller, @selector(didPressCloseButton));
        } else {
            [controller.presentingViewController dismissViewControllerAnimated:YES
                                                                      completion:nil];
        }
    });
}

#pragma mark - Settings actions: presets, hidden chats, backup

static NSArray<NSString *> *LEMHushKeys(void) {
    return @[kHideRead, kAnonStories, kHideScreenshot, kHideTyping, kHideMetaAI,
             kHideAlsoMeta, kHideClutter, kHideBadges, kHidePeople,
             kHideNotifications, kSquareAvatars, kStoryReply, kStoryAdvance,
             kStoryLoop, kSaveLongPress, kHD, kExternalLinks];
}
// Declutter keys owned by LEMClean, distinct from the Hush keys above
// (deep suggestions lem.clean.suggestions is not hideClutter). Presets
// must account for them or "tắt hết" would leave story/notes/deep on.
static NSArray<NSString *> *LEMCleanKeys(void) {
    return @[@"lem.clean.storyTray", @"lem.clean.notes",
             @"lem.clean.suggestions"];
}

void LEMHushPresets(UIViewController *vc, dispatch_block_t done) {
    UIAlertController *sheet =
        [UIAlertController alertControllerWithTitle:@"Bộ cài nhanh LEM"
                                            message:@"Chỉ đổi riêng tư + dọn giao diện. Không đụng kính, tin thu hồi, auto-reply, LEM vui hay Tạm tắt toàn bộ."
                                     preferredStyle:UIAlertControllerStyleActionSheet];
    void (^apply)(NSArray<NSString *> *, NSArray<NSString *> *) =
        ^(NSArray<NSString *> *onKeys, NSArray<NSString *> *scopeKeys) {
        for (NSString *key in scopeKeys) {
            [MSGPPrefs.shared setBool:[onKeys containsObject:key] forKey:key];
        }
        [MSGPPrefs.shared commit];
        LEMScanTick();
        if (done) done();
    };
    [sheet addAction:[UIAlertAction actionWithTitle:@"Yên tĩnh • ẩn Meta AI, gợi ý thường, badge"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        (void)a; apply(@[kHideMetaAI, kHideAlsoMeta, kHideClutter, kHideBadges],
                       LEMHushKeys());
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Riêng tư • ẩn đã xem, story, chụp màn hình"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        (void)a; apply(@[kHideRead, kAnonStories, kHideScreenshot, kHideTyping],
                       LEMHushKeys());
    }]];
    // Not a global "Mặc định": this only turns the privacy/declutter
    // scope (Hush + Clean, incl. story tray, notes, deep suggestions)
    // back off, which is those keys' default. Everything else is kept.
    [sheet addAction:[UIAlertAction actionWithTitle:@"Tắt hết riêng tư/gọn giao diện • gồm story, ghi chú, gợi ý sâu"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *a) {
        (void)a; apply(@[], [LEMHushKeys() arrayByAddingObjectsFromArray:LEMCleanKeys()]);
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Hủy"
                                              style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = vc.view;
    sheet.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMidY(vc.view.bounds), 0, 0);
    [vc presentViewController:sheet animated:YES completion:nil];
}

void LEMHushHiddenChatsEditor(UIViewController *vc, dispatch_block_t done) {
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Ẩn đoạn chat trên máy này"
                                            message:@"Ghi tên hiển thị, cách nhau bằng dấu phẩy. Chỉ ẩn ở inbox của máy anh, không xóa chat."
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"Ví dụ: Chiến, Linh";
        field.text = [MSGPPrefs.shared stringForKey:kHiddenChats];
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Lưu"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        (void)a;
        [MSGPPrefs.shared setString:weakAlert.textFields.firstObject.text ?: @""
                             forKey:kHiddenChats];
        [MSGPPrefs.shared commit];
        LEMScanTick();
        if (done) done();
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Hủy"
                                              style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:alert animated:YES completion:nil];
}

static NSDictionary *LEMLEMPrefsSnapshot(void) {
    NSUserDefaults *suite = [[NSUserDefaults alloc] initWithSuiteName:@"com.shajon.msgplus"];
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (NSString *key in suite.dictionaryRepresentation) {
        if (![key hasPrefix:@"lem."] || [key isEqualToString:kRetiredConfirmCall]) continue;
        id value = suite.dictionaryRepresentation[key];
        if ([value isKindOfClass:NSString.class] ||
            [value isKindOfClass:NSNumber.class]) out[key] = value;
    }
    return out;
}

void LEMHushBackup(UIViewController *vc) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:LEMLEMPrefsSnapshot()
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:nil];
    if (!data) return;
    NSURL *url = [NSURL fileURLWithPath:
        [NSTemporaryDirectory() stringByAppendingPathComponent:@"LEM-Mod-settings.json"]];
    if (![data writeToURL:url atomically:YES]) return;
    UIActivityViewController *share =
        [[UIActivityViewController alloc] initWithActivityItems:@[url]
                                          applicationActivities:nil];
    share.popoverPresentationController.sourceView = vc.view;
    share.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMidY(vc.view.bounds), 0, 0);
    [vc presentViewController:share animated:YES completion:nil];
}

void LEMHushImport(UIViewController *vc, dispatch_block_t done) {
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Khôi phục cài đặt LEM"
                                            message:@"Sao chép nội dung file LEM-Mod-settings.json rồi bấm Dán từ bộ nhớ tạm. Chỉ nhận khóa lem.*."
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Dán từ bộ nhớ tạm"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        (void)a;
        NSData *data = [UIPasteboard.generalPasteboard.string
                        dataUsingEncoding:NSUTF8StringEncoding];
        id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![parsed isKindOfClass:NSDictionary.class]) {
            [MSGPToastManager.shared showMessage:@"Nội dung khôi phục không hợp lệ"
                                         success:NO];
            return;
        }
        NSUInteger count = 0;
        for (NSString *key in (NSDictionary *)parsed) {
            if (![key hasPrefix:@"lem."] || [key isEqualToString:kRetiredConfirmCall]) continue;
            id value = parsed[key];
            if ([value isKindOfClass:NSNumber.class]) {
                [MSGPPrefs.shared setDouble:[value doubleValue] forKey:key];
                // Booleans round-trip as numbers; restore the common toggles too.
                if ([value doubleValue] == 0 || [value doubleValue] == 1) {
                    [MSGPPrefs.shared setBool:[value boolValue] forKey:key];
                }
                count++;
            } else if ([value isKindOfClass:NSString.class]) {
                [MSGPPrefs.shared setString:value forKey:key];
                count++;
            }
        }
        [MSGPPrefs.shared commit];
        [MSGPToastManager.shared
            showMessage:[NSString stringWithFormat:@"Đã khôi phục %lu mục",
                         (unsigned long)count] success:YES];
        if (done) done();
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Hủy"
                                              style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:alert animated:YES completion:nil];
}

NSString *LEMHushReport(void) {
    NSMutableArray<NSString *> *on = [NSMutableArray array];
    for (NSString *key in [LEMHushKeys() arrayByAddingObjectsFromArray:LEMCleanKeys()])
        if (LEMOn(key)) [on addObject:key];
    return [NSString stringWithFormat:@"LEM: %@",
            on.count ? [on componentsJoinedByString:@", "] : @"tắt hết"];
}

#pragma mark - Install

void LEMInitHushPort(void) {
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.facebook.Messenger"]) return;
    LEMStartScanner();

    Class messageList = objc_getClass("MSGMessageListViewController");
    LEMInstall(messageList, @selector(viewDidLoad), (IMP)LEMMessageListViewDidLoad, NO);
    LEMInstall(messageList, @selector(viewWillAppear:),
               (IMP)LEMMessageListViewWillAppear, NO);
    LEMInstall(messageList, @selector(_handleUserDidTakeScreenshot:),
               (IMP)LEMScreenshotSuppressOne, NO);

    Class story = objc_getClass("LSStoryBucketViewController");
    LEMInstall(story, @selector(_recordPendingSeenStoryWithFeedEncodedID:bucketID:),
               (IMP)LEMStorySuppressTwo, NO);
    LEMInstall(story, @selector(_sendSeenStoryFeedEncodedIDs:perBucketResult:logsPersistExposure:),
               (IMP)LEMStorySendSeen, NO);
    LEMInstall(story, @selector(_sendPendingSeenStories), (IMP)LEMStorySuppressVoid, NO);
    LEMInstall(story, @selector(_sendPendingSeenStoriesUntilAcknowledged),
               (IMP)LEMStorySuppressVoid, NO);
    LEMInstall(story, @selector(_sendSeenStoryFeedEncodedIDsUntilAcknowledged:),
               (IMP)LEMStorySuppressOne, NO);
    LEMInstall(story, @selector(_sendSeenFixesOwnerTestStoriesUntilAcknowledged),
               (IMP)LEMStorySuppressVoid, NO);
    LEMInstall(story, @selector(_addReplyBarViewController), (IMP)LEMStoryReplyBar, NO);
    LEMInstall(story, @selector(viewDidAppear:), (IMP)LEMMediaViewDidAppear, NO);

    Class storyData = objc_getClass("MSGStoryBucketsDataManager");
    LEMInstall(storyData, @selector(recordPendingSeenStoryIDs:bucketID:isStoryPeekView:),
               (IMP)LEMStorySuppressThree, NO);
    LEMInstall(storyData, @selector(markStoriesAsSeenLocallyAndRetry:bucketID:isStoryPeekView:),
               (IMP)LEMStorySuppressThree, NO);

    // One line once both story classes exist, so a device log separates
    // "hook never installed" from "installed but Messenger used another
    // path". Init reruns on every image load; the latch keeps it to one.
    static BOOL storyHooksLogged;
    if (!storyHooksLogged && story && storyData) {
        storyHooksLogged = YES;
        MSGPDiag(@"story",
                 @"anonymous hooks installed viewer=%d data=%d enabled=%d",
                 [story instancesRespondToSelector:
                     @selector(_sendSeenStoryFeedEncodedIDs:perBucketResult:logsPersistExposure:)],
                 [storyData instancesRespondToSelector:
                     @selector(recordPendingSeenStoryIDs:bucketID:isStoryPeekView:)],
                 LEMOn(kAnonStories));
    }

    Class storyBase = objc_getClass("LSStoryBucketViewControllerBase");
    LEMInstall(storyBase, @selector(_moveToNextStoryThreadWithMediaLoadCategory:isFromUserTap:),
               (IMP)LEMStoryMoveNext, NO);
    LEMInstall(storyBase, @selector(videoDidPlayToEnd:), (IMP)LEMStoryVideoEnded, NO);

    LEMInstall(NSNotificationCenter.class,
               @selector(addObserverForName:object:queue:usingBlock:),
               (IMP)LEMAddScreenshotObserver, NO);
    LEMInstall(objc_getClass("MSGEphemeralMediaViewController"),
               @selector(_didCaptureContent), (IMP)LEMCaptureSuppress, NO);
    LEMInstall(objc_getClass("LSMediaViewerViewController"),
               @selector(_didCaptureContent), (IMP)LEMCaptureSuppress, NO);

    Class metaAI = objc_getClass("_TtC12MSGMetaAIFAB12MSGMetaAIFAB");
    LEMInstall(metaAI, @selector(didMoveToWindow), (IMP)LEMMetaAILayout, NO);
    LEMInstall(metaAI, @selector(layoutSubviews), (IMP)LEMMetaAILayout, NO);
    LEMInstall(objc_getClass("MSGContentSizeIgnoringTableView"),
               @selector(layoutSubviews), (IMP)LEMMenuTableLayout, NO);
    LEMInstall(objc_getClass("_TtC15MDSModernTabBar15MDSModernTabBar"),
               @selector(layoutSubviews), (IMP)LEMTabBarLayout, NO);

    LEMInstall(objc_getClass("_TtC21MSGStickyHDPreference21MSGStickyHDPreference"),
               @selector(isEnabledWithMailbox:), (IMP)LEMHDEnabled, YES);
    LEMInstall(objc_getClass("LSVisualComposerViewController"),
               @selector(_shouldTranscodeInHd:), (IMP)LEMHDTranscode, NO);
    LEMInstall(objc_getClass("MSGMediaEditorViewController"),
               @selector(setTranscodeInHD:viewOnce:), (IMP)LEMHDSet, NO);
    LEMInstall(objc_getClass("LSMediaViewController"),
               @selector(viewDidAppear:), (IMP)LEMMediaViewDidAppear, NO);

    LEMInstall(UIViewController.class,
               @selector(presentViewController:animated:completion:),
               (IMP)LEMPresent, NO);
    LEMInstall(objc_getClass("MSGWebViewController"),
               @selector(willPresentWithIsReuse:), (IMP)LEMWebWillPresent, NO);
    // No call-button hook is installed: voice/video calls stay entirely on
    // Messenger's native path. This diagnostic contains no contact data.
    static BOOL callPathLogged;
    if (!callPathLogged) {
        callPathLogged = YES;
        // Signing/entitlement snapshot for stuck-"Đang gọi" diagnosis: a
        // re-signed IPA whose profile lacks aps/app-groups/keychain groups
        // or whose Info.plist lost the voip/audio background modes can ring
        // forever in Messenger itself; no tweak hook can grant those back.
        NSArray<NSString *> *modes =
            NSBundle.mainBundle.infoDictionary[@"UIBackgroundModes"];
        MSGPDiag(@"calls",
                 @"native call path untouched aps=%d apsEnv=%@ bundle=%@ "
                 @"originalEntitlements=%d appGroups=%d "
                 @"keychainGroups=%d bgVoip=%d bgAudio=%d scannerPausedInCall=1",
                 LEMProcessHasEntitlement(@"aps-environment"),
                 LEMProcessEntitlementString(@"aps-environment") ?: @"none",
                 NSBundle.mainBundle.bundleIdentifier ?: @"unknown",
                 LEMProcessHasOriginalEntitlements(),
                 LEMProcessHasEntitlement(
                     @"com.apple.security.application-groups"),
                 LEMProcessHasEntitlement(@"keychain-access-groups"),
                 [modes containsObject:@"voip"],
                 [modes containsObject:@"audio"]);
    }
}
