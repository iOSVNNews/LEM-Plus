// LEM Fun Pack: original Objective-C implementations of the more playful
// HushMessenger ideas that have a safe local iOS equivalent (bold/italic
// composer text, bigger/rainbow bubble text, confetti + haptics when a chat
// opens, quiet in-app banners, landscape, auto-save playing voice notes).
// Everything defaults off and honours Pause-all via MSGPPrefs.

#import <UIKit/UIKit.h>
#import "LEMStartupGuard.h"
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "MSGPPrefs.h"
#import "MSGPToast.h"

static NSString *const kBoldItalic = @"lem.fun.boldItalic";
static NSString *const kBigText = @"lem.fun.bigText";
static NSString *const kRainbowText = @"lem.fun.rainbowText";
static NSString *const kConfetti = @"lem.fun.confetti";
static NSString *const kHaptics = @"lem.fun.haptics";
static NSString *const kQuiet = @"lem.fun.quietBanners";
static NSString *const kLandscape = @"lem.fun.landscape";
static NSString *const kSaveVoice = @"lem.fun.saveVoice";

static BOOL LEMFunOn(NSString *key) { return [MSGPPrefs.shared boolForKey:key]; }

#pragma mark - Swizzle helpers

static NSMutableDictionary<NSString *, NSValue *> *gFunOriginals;
static NSMutableSet<NSString *> *gFunInstalled;

static NSString *LEMFunKey(Class cls, SEL sel) {
    return [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls),
            NSStringFromSelector(sel)];
}
static IMP LEMFunOriginal(id object, SEL sel) {
    Class cls = [object class];
    while (cls) {
        NSValue *value = gFunOriginals[LEMFunKey(cls, sel)];
        if (value) return (IMP)value.pointerValue;
        cls = class_getSuperclass(cls);
    }
    return NULL;
}
static void LEMFunInstall(Class cls, SEL sel, IMP replacement) {
    if (!cls || !sel || !replacement) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gFunOriginals = [NSMutableDictionary dictionary];
        gFunInstalled = [NSMutableSet set];
    });
    @synchronized (gFunInstalled) {
        NSString *key = LEMFunKey(cls, sel);
        if ([gFunInstalled containsObject:key]) return;
        Method method = class_getInstanceMethod(cls, sel);
        if (!method) return;
        IMP original = method_getImplementation(method);
        if (!class_addMethod(cls, sel, replacement,
                             method_getTypeEncoding(method))) {
            method_setImplementation(method, replacement);
        }
        gFunOriginals[key] = [NSValue valueWithPointer:(void *)original];
        [gFunInstalled addObject:key];
    }
}

#pragma mark - Bold / italic composer text (**bold**, *italic* -> Unicode)

static NSString *LEMUnicodeStyled(NSString *text, BOOL bold) {
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length * 2];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        uint32_t mapped = 0;
        if (bold) {
            if (c >= 'A' && c <= 'Z') mapped = 0x1D400 + (c - 'A');
            else if (c >= 'a' && c <= 'z') mapped = 0x1D41A + (c - 'a');
            else if (c >= '0' && c <= '9') mapped = 0x1D7CE + (c - '0');
        } else {
            if (c == 'h') { [out appendString:@"ℎ"]; continue; }
            if (c >= 'A' && c <= 'Z') mapped = 0x1D434 + (c - 'A');
            else if (c >= 'a' && c <= 'z') mapped = 0x1D44E + (c - 'a');
        }
        if (mapped) {
            uint32_t v = mapped - 0x10000;
            unichar pair[2] = {(unichar)(0xD800 + (v >> 10)),
                               (unichar)(0xDC00 + (v & 0x3FF))};
            [out appendString:[NSString stringWithCharacters:pair length:2]];
        } else {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

static BOOL LEMFunInMessengerChat(UIView *view) {
    UIResponder *responder = view;
    while (responder) {
        if ([responder isKindOfClass:UIViewController.class]) {
            NSString *name = NSStringFromClass(responder.class);
            return [name hasPrefix:@"MSG"] || [name hasPrefix:@"LS"] ||
                   [name containsString:@"MessageList"] ||
                   [name containsString:@"Composer"];
        }
        responder = responder.nextResponder;
    }
    return NO;
}

static BOOL gFunTransforming;
static void LEMFunTextChanged(NSNotification *note) {
    if (!LEMFunOn(kBoldItalic) || gFunTransforming) return;
    UITextView *textView = note.object;
    if (![textView isKindOfClass:UITextView.class] || !textView.isFirstResponder) return;
    if (!LEMFunInMessengerChat(textView)) return;
    NSString *text = textView.text ?: @"";
    // **bold** first, then *italic*; only closed pairs with real content.
    static NSRegularExpression *boldRe, *italicRe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        boldRe = [NSRegularExpression regularExpressionWithPattern:@"\\*\\*([^*\\n]+)\\*\\*"
                                                          options:0 error:nil];
        italicRe = [NSRegularExpression regularExpressionWithPattern:@"(?<!\\*)\\*([^*\\n]+)\\*(?!\\*)"
                                                            options:0 error:nil];
    });
    NSString *result = text;
    for (NSInteger pass = 0; pass < 2; pass++) {
        NSRegularExpression *re = pass == 0 ? boldRe : italicRe;
        NSTextCheckingResult *match =
            [re firstMatchInString:result options:0
                             range:NSMakeRange(0, result.length)];
        if (!match || match.numberOfRanges < 2) continue;
        NSString *inner = [result substringWithRange:[match rangeAtIndex:1]];
        if (!inner.length) continue;
        result = [result stringByReplacingCharactersInRange:match.range
                                                 withString:LEMUnicodeStyled(inner, pass == 0)];
    }
    if ([result isEqualToString:text]) return;
    NSRange selection = textView.selectedRange;
    gFunTransforming = YES;
    textView.text = result;
    NSUInteger location = MIN(selection.location, result.length);
    textView.selectedRange = NSMakeRange(location, 0);
    gFunTransforming = NO;
}

#pragma mark - Bigger / rainbow bubble text + quiet banners (scanner)

static const void *kFunOrigSizeKey = &kFunOrigSizeKey;
static const void *kFunOrigColorKey = &kFunOrigColorKey;
static const void *kFunHiddenKey = &kFunHiddenKey;

static BOOL LEMFunInCell(UIView *view) {
    UIView *current = view.superview;
    while (current) {
        if ([current isKindOfClass:UITableViewCell.class] ||
            [current isKindOfClass:UICollectionViewCell.class]) return YES;
        current = current.superview;
    }
    return NO;
}

static void LEMFunScanView(UIView *view, NSUInteger *budget, CGFloat hue) {
    if (!view || *budget == 0) return;
    (*budget)--;
    @try {
        if (LEMFunOn(kQuiet)) {
            NSString *name = NSStringFromClass(view.class);
            if (([name containsString:@"Banner"] ||
                 [name containsString:@"InAppNotification"]) &&
                view.bounds.size.height > 0 && view.bounds.size.height < 160 &&
                view.superview) {
                if (!objc_getAssociatedObject(view, kFunHiddenKey)) {
                    objc_setAssociatedObject(view, kFunHiddenKey, @(view.hidden),
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                view.hidden = YES;
            }
        } else {
            NSNumber *hidden = objc_getAssociatedObject(view, kFunHiddenKey);
            if (hidden) {
                view.hidden = hidden.boolValue;
                objc_setAssociatedObject(view, kFunHiddenKey, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }

        if ([view isKindOfClass:UILabel.class] && LEMFunInCell(view)) {
            UILabel *label = (UILabel *)view;
            if (label.text.length && label.bounds.size.height < 400) {
                NSNumber *origSize = objc_getAssociatedObject(label, kFunOrigSizeKey);
                if (LEMFunOn(kBigText)) {
                    if (!origSize) {
                        origSize = @(label.font.pointSize);
                        objc_setAssociatedObject(label, kFunOrigSizeKey, origSize,
                                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    CGFloat target = origSize.doubleValue * 1.18;
                    if (fabs(label.font.pointSize - target) > 0.5) {
                        label.font = [label.font fontWithSize:target];
                    }
                } else if (origSize) {
                    label.font = [label.font fontWithSize:origSize.doubleValue];
                    objc_setAssociatedObject(label, kFunOrigSizeKey, nil,
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }

                if (LEMFunOn(kRainbowText)) {
                    if (!objc_getAssociatedObject(label, kFunOrigColorKey) &&
                        label.textColor) {
                        objc_setAssociatedObject(label, kFunOrigColorKey,
                                                 label.textColor,
                                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    label.textColor = [UIColor colorWithHue:hue
                                                 saturation:0.75
                                                 brightness:0.95 alpha:1];
                } else {
                    UIColor *orig = objc_getAssociatedObject(label, kFunOrigColorKey);
                    if (orig) {
                        label.textColor = orig;
                        objc_setAssociatedObject(label, kFunOrigColorKey, nil,
                                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                }
            }
        }
    } @catch (NSException *exception) {
        (void)exception;
    }
    for (UIView *child in [view.subviews copy]) {
        LEMFunScanView(child, budget, hue);
        if (*budget == 0) return;
    }
}

static BOOL LEMFunScanNeeded(void) {
    return LEMFunOn(kBigText) || LEMFunOn(kRainbowText) || LEMFunOn(kQuiet);
}

static void LEMFunScanTick(void) {
    if (!LEMFunScanNeeded()) return;
    CGFloat hue = fmod(CACurrentMediaTime() * 0.08, 1.0);
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in [(UIWindowScene *)scene windows]) {
            NSUInteger budget = 2500;
            LEMFunScanView(window, &budget, hue);
        }
    }
}

#pragma mark - Confetti + haptics when a chat opens

static void LEMFunConfetti(UIView *host) {
    if (!host || host.bounds.size.width < 50) return;
    CAEmitterLayer *emitter = [CAEmitterLayer layer];
    emitter.frame = host.bounds;
    emitter.emitterPosition = CGPointMake(host.bounds.size.width / 2, -10);
    emitter.emitterSize = CGSizeMake(host.bounds.size.width, 1);
    emitter.emitterShape = kCAEmitterLayerLine;
    NSMutableArray *cells = [NSMutableArray array];
    NSArray<UIColor *> *colors = @[UIColor.systemPinkColor, UIColor.systemYellowColor,
                                   UIColor.systemTealColor, UIColor.systemPurpleColor,
                                   UIColor.systemGreenColor];
    for (UIColor *color in colors) {
        CAEmitterCell *cell = [CAEmitterCell emitterCell];
        cell.birthRate = 14;
        cell.lifetime = 2.2;
        cell.velocity = 260;
        cell.velocityRange = 90;
        cell.emissionLongitude = M_PI; // downward in layer coords after flip below
        cell.emissionRange = 0.5;
        cell.spinRange = 6;
        cell.scale = 0.55;
        cell.scaleRange = 0.25;
        cell.color = color.CGColor;
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(10, 6), NO, 0);
        [color setFill];
        UIRectFill(CGRectMake(0, 0, 10, 6));
        cell.contents = (__bridge id)UIGraphicsGetImageFromCurrentImageContext().CGImage;
        UIGraphicsEndImageContext();
        [cells addObject:cell];
    }
    emitter.emitterCells = cells;
    emitter.zPosition = 999;
    [host.layer addSublayer:emitter];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ emitter.birthRate = 0; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [emitter removeFromSuperlayer]; });
}

static void LEMFunChatDidAppear(id self, SEL _cmd, BOOL animated) {
    IMP imp = LEMFunOriginal(self, _cmd);
    if (imp) ((void (*)(id, SEL, BOOL))imp)(self, _cmd, animated);
    if (LEMFunOn(kHaptics)) {
        UIImpactFeedbackGenerator *gen =
            [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [gen prepare];
        [gen impactOccurred];
    }
    if (LEMFunOn(kConfetti)) {
        UIView *view = [(UIViewController *)self view];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ LEMFunConfetti(view); });
    }
}

#pragma mark - Landscape

static UIInterfaceOrientationMask LEMFunOrientations(id self, SEL _cmd) {
    // Crash 2026-12-14 22:02: hooking both UIViewController and
    // UINavigationController made the original nav implementation ask its
    // top view controller, which re-entered this hook, which called the
    // nav original again -> unbounded recursion -> stack guard SIGSEGV at
    // launch. Only UIViewController is hooked now (the nav original
    // forwards to its top VC, so landscape still applies), and this
    // thread-local guard breaks any remaining re-entry cycle.
    static _Thread_local BOOL inOrientations;
    if (inOrientations) {
        return LEMFunOn(kLandscape)
            ? (UIInterfaceOrientationMaskPortrait |
               UIInterfaceOrientationMaskLandscape)
            : UIInterfaceOrientationMaskPortrait;
    }
    inOrientations = YES;
    IMP imp = LEMFunOriginal(self, _cmd);
    UIInterfaceOrientationMask mask = imp
        ? ((UIInterfaceOrientationMask (*)(id, SEL))imp)(self, _cmd)
        : UIInterfaceOrientationMaskPortrait;
    inOrientations = NO;
    if (LEMFunOn(kLandscape)) mask |= UIInterfaceOrientationMaskLandscape;
    return mask;
}

#pragma mark - Auto-save playing voice notes

static NSMutableSet<NSString *> *gFunSavedVoice;
static void LEMFunSaveVoiceURL(NSURL *url) {
    if (!url) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gFunSavedVoice = [NSMutableSet set]; });
    NSString *key = url.absoluteString;
    @synchronized (gFunSavedVoice) {
        if ([gFunSavedVoice containsObject:key]) return;
        [gFunSavedVoice addObject:key];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSData *data = nil;
        if (url.isFileURL) {
            data = [NSData dataWithContentsOfURL:url];
        } else if ([url.scheme hasPrefix:@"http"]) {
            data = [NSData dataWithContentsOfURL:url];
        }
        if (!data.length || data.length > 30 * 1024 * 1024) return;
        NSString *docs = NSSearchPathForDirectoriesInDomains(
            NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *dir = [docs stringByAppendingPathComponent:@"LEM-Voice"];
        [NSFileManager.defaultManager createDirectoryAtPath:dir
                                withIntermediateDirectories:YES
                                                 attributes:nil error:nil];
        NSString *ext = url.pathExtension.length ? url.pathExtension : @"m4a";
        NSString *name = [NSString stringWithFormat:@"voice-%@.%@",
            @((long long)NSDate.date.timeIntervalSince1970), ext];
        if ([data writeToFile:[dir stringByAppendingPathComponent:name]
                   atomically:YES]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [MSGPToastManager.shared
                    showMessage:@"Đã lưu voice vào Documents/LEM-Voice"
                        success:YES];
            });
        }
    });
}

static void LEMFunPlayerPlay(id self, SEL _cmd) {
    IMP imp = LEMFunOriginal(self, _cmd);
    if (imp) ((void (*)(id, SEL))imp)(self, _cmd);
    if (!LEMFunOn(kSaveVoice)) return;
    @try {
        AVPlayer *player = (AVPlayer *)self;
        AVPlayerItem *item = player.currentItem;
        if (!item) return;
        // Voice notes are audio-only; skip anything with a video track.
        if ([item.asset tracksWithMediaType:AVMediaTypeVideo].count) return;
        if (![item.asset tracksWithMediaType:AVMediaTypeAudio].count) return;
        CMTime duration = item.duration;
        double seconds = CMTimeGetSeconds(duration);
        if (isfinite(seconds) && (seconds < 0.5 || seconds > 900)) return;
        if ([item.asset isKindOfClass:AVURLAsset.class]) {
            LEMFunSaveVoiceURL([(AVURLAsset *)item.asset URL]);
        }
    } @catch (NSException *exception) {
        (void)exception;
    }
}

#pragma mark - Install

void LEMInitFunPack(void) {
    if (![NSBundle.mainBundle.bundleIdentifier
            isEqualToString:@"com.facebook.Messenger"]) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter
            addObserverForName:UITextViewTextDidChangeNotification
                        object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
                        LEMFunTextChanged(note);
                    }];
        [NSTimer scheduledTimerWithTimeInterval:1.2 repeats:YES
                                          block:^(NSTimer *timer) {
                                              if (LEMStartupIsReady()) LEMFunScanTick();
                                          }];
    });
    LEMFunInstall(objc_getClass("MSGMessageListViewController"),
                  @selector(viewDidAppear:), (IMP)LEMFunChatDidAppear);
    // Do NOT also hook UINavigationController: its original forwards to
    // the top view controller, so hooking both recurses (see above).
    LEMFunInstall(UIViewController.class,
                  @selector(supportedInterfaceOrientations),
                  (IMP)LEMFunOrientations);
    LEMFunInstall(AVPlayer.class, @selector(play), (IMP)LEMFunPlayerPlay);
}
