// LEM view-once: reopens the old upstream suppression paths selectively
// (the lean build dropped the whole Media module). Suppressing the
// "opened" report keeps a view-once photo reopenable; the rendered image
// is also handed to keep-unsent so a later unsend/multitask purge still
// leaves a real file in the backup vault. Original runtime-hook code;
// class/selector anchors verified in the decrypted Messenger IPA.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "fishhook/fishhook.h"


static NSString *const kViewOnce = @"lem.viewonce.unlimited";
static BOOL LEMViewOnceOn(void) {
    // MSGPPrefs already applies Pause-all and the startup-guard exemption.
    return [MSGPPrefs.shared boolForKey:kViewOnce];
}

static NSMutableDictionary<NSString *, NSValue *> *gVOOriginals;
static NSMutableSet<NSString *> *gVOInstalled;
static const void *kVOSeenKey = &kVOSeenKey;

static IMP VOOriginal(id object, SEL sel, BOOL isClass) {
    Class cls = isClass ? object_getClass(object) : [object class];
    @synchronized (gVOOriginals ?: [NSNull null]) {
        while (cls) {
            NSValue *v = gVOOriginals[[NSString stringWithFormat:@"%@|%@|%d",
                NSStringFromClass(cls), NSStringFromSelector(sel), isClass]];
            if (v) return (IMP)v.pointerValue;
            cls = class_getSuperclass(cls);
        }
    }
    return NULL;
}
static void VOInstall(Class cls, SEL sel, IMP replacement, BOOL isClass) {
    if (!cls || !sel || !replacement) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gVOOriginals = [NSMutableDictionary dictionary];
        gVOInstalled = [NSMutableSet set];
    });
    @synchronized (gVOInstalled) {
        NSString *key = [NSString stringWithFormat:@"%@|%@|%d",
            NSStringFromClass(cls), NSStringFromSelector(sel), isClass];
        if ([gVOInstalled containsObject:key]) return;
        Method m = isClass ? class_getClassMethod(cls, sel)
                           : class_getInstanceMethod(cls, sel);
        if (!m) return;
        IMP orig = method_getImplementation(m);
        @synchronized (gVOOriginals) {
            gVOOriginals[key] = [NSValue valueWithPointer:(void *)orig];
        }
        [gVOInstalled addObject:key];
        Class target = isClass ? object_getClass(cls) : cls;
        if (!class_addMethod(target, sel, replacement,
                             method_getTypeEncoding(m)))
            method_setImplementation(m, replacement);
        MSGPDiag(@"viewonce", @"[viewonce] hook installed %@ %@",
                 NSStringFromClass(cls), NSStringFromSelector(sel));
    }
}

// Largest real image currently rendered in the viewer (avatar/icon sized
// views excluded). This is the exact photo on screen, not a guess.
static UIImage *VOLargestImage(UIView *root) {
    UIImage *best = nil; CGFloat bestArea = 0;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    while (stack.count) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        if (!v || v.hidden || v.alpha < 0.05) continue;
        if ([v isKindOfClass:UIImageView.class]) {
            UIImage *img = [(UIImageView *)v image];
            CGRect f = [v convertRect:v.bounds toView:root];
            CGFloat area = f.size.width * f.size.height;
            if (img && f.size.width >= 120 && f.size.height >= 120 &&
                img.size.width * img.scale >= 240 &&
                img.size.height * img.scale >= 240 && area > bestArea) {
                bestArea = area; best = img;
            }
        }
        for (UIView *sub in v.subviews) [stack addObject:sub];
    }
    return best;
}
static void VOCaptureFromViewer(id vc) {
    if (!LEMViewOnceOn() || ![vc isKindOfClass:UIViewController.class]) return;
    __weak UIViewController *weakVC = vc;
    for (NSNumber *delay in @[@0.35, @1.2, @3.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                UIViewController *c = weakVC;
                if (!c.view.window) return;
                UIImage *img = VOLargestImage(c.view);
                if (img) {
                    MSGPDiag(@"viewonce",
                        @"[viewonce] captured rendered image %.0fx%.0f",
                        img.size.width * img.scale, img.size.height * img.scale);
                }
            });
    }
}

static void VOMarkOpened(id self, SEL _cmd, id message) {
    if (LEMViewOnceOn()) {
        objc_setAssociatedObject(self, kVOSeenKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        MSGPDiag(@"viewonce", @"[viewonce] suppressed markViewOnceMessageAsOpened");
        VOCaptureFromViewer(self);
        return;
    }
    IMP orig = VOOriginal(self, _cmd, NO);
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, message);
}
static void VOUpdateSeen(id self, SEL _cmd) {
    if (LEMViewOnceOn()) {
        MSGPDiag(@"viewonce", @"[viewonce] suppressed _updateSeenStatusStoreForCurrentMedia");
        VOCaptureFromViewer(self);
        return;
    }
    IMP orig = VOOriginal(self, _cmd, NO);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
}
static void VOMarkMediaSeen(id self, SEL _cmd, id mailbox, id mediaId) {
    if (LEMViewOnceOn()) {
        MSGPDiag(@"viewonce", @"[viewonce] suppressed _markMediaAsSeenForMailbox");
        return;
    }
    IMP orig = VOOriginal(self, _cmd, YES);
    if (orig) ((void (*)(id, SEL, id, id))orig)(self, _cmd, mailbox, mediaId);
}
static void VOViewDidAppear(id self, SEL _cmd, BOOL animated) {
    IMP orig = VOOriginal(self, _cmd, NO);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, animated);
    NSString *name = NSStringFromClass([self class]);
    BOOL ephemeral = [name containsString:@"Ephemeral"];
    BOOL marked = [objc_getAssociatedObject(self, kVOSeenKey) boolValue];
    if (ephemeral || marked) VOCaptureFromViewer(self);
}

// Convergence leaf in LightSpeedEngine: every mark-opened path ends here.
static uint64_t (*gVOOrigLeaf)(uint64_t, uint64_t, uint64_t, uint64_t);
static uint64_t VOLeaf(uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) {
    if (LEMViewOnceOn()) {
        MSGPDiag(@"viewonce", @"[viewonce] suppressed MCQTamClientVisualMessageOpened");
        return 0;
    }
    return gVOOrigLeaf ? gVOOrigLeaf(a0, a1, a2, a3) : 0;
}

void LEMInitViewOnce(void) {
    static dispatch_once_t leafOnce;
    dispatch_once(&leafOnce, ^{
        struct rebinding r = { "MCQTamClientVisualMessageOpened",
                               (void *)VOLeaf, (void **)&gVOOrigLeaf };
        rebind_symbols(&r, 1);
        MSGPDiag(@"viewonce", @"[viewonce] leaf rebind installed");
    });
    // Retried on every image load; each latch installs at most once and a
    // class that appears later (LightSpeed frameworks) is picked up then.
    VOInstall(objc_getClass("LSMediaViewController"),
              @selector(markViewOnceMessageAsOpened:), (IMP)VOMarkOpened, NO);
    VOInstall(objc_getClass("MSGEphemeralMediaViewController"),
              @selector(_updateSeenStatusStoreForCurrentMedia), (IMP)VOUpdateSeen, NO);
    VOInstall(objc_getClass("LSThreadMediaViewerBucketViewController"),
              @selector(_markMediaAsSeenForMailbox:mediaId:), (IMP)VOMarkMediaSeen, YES);
    VOInstall(objc_getClass("LSMediaViewController"),
              @selector(viewDidAppear:), (IMP)VOViewDidAppear, NO);
    VOInstall(objc_getClass("MSGEphemeralMediaViewController"),
              @selector(viewDidAppear:), (IMP)VOViewDidAppear, NO);
}
