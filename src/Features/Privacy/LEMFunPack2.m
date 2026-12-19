// LEM Fun Pack 2: second bundle of playful, local-only extras (double-tap
// floating hearts, strikethrough/underline composer text, neon glow and
// rounded bubble font, falling snow overlay, composer character counter,
// hiding tab-bar labels, time-of-day greeting toast). Everything defaults
// off and honours Pause-all via MSGPPrefs. Original Objective-C.

#import <UIKit/UIKit.h>
#import "LEMStartupGuard.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "MSGPPrefs.h"
#import "MSGPToast.h"

static NSString *const kHearts = @"lem.fun2.heartsTap";
static NSString *const kStrike = @"lem.fun2.strikeUnderline";
static NSString *const kNeon = @"lem.fun2.neonText";
static NSString *const kRounded = @"lem.fun2.roundedFont";
static NSString *const kSnow = @"lem.fun2.snow";
static NSString *const kCounter = @"lem.fun2.charCounter";
static NSString *const kHideTabLabels = @"lem.fun2.hideTabLabels";
static NSString *const kGreeting = @"lem.fun2.greeting";

static BOOL LEMFun2On(NSString *key) { return [MSGPPrefs.shared boolForKey:key]; }

#pragma mark - Swizzle helper (chains onto any existing hook)

static NSMutableDictionary<NSString *, NSValue *> *gFun2Originals;
static NSMutableSet<NSString *> *gFun2Installed;

static NSString *LEMFun2Key(Class cls, SEL sel) {
    return [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls),
            NSStringFromSelector(sel)];
}
static IMP LEMFun2Original(id object, SEL sel) {
    Class cls = [object class];
    while (cls) {
        NSValue *value = gFun2Originals[LEMFun2Key(cls, sel)];
        if (value) return (IMP)value.pointerValue;
        cls = class_getSuperclass(cls);
    }
    return NULL;
}
static void LEMFun2Install(Class cls, SEL sel, IMP replacement) {
    if (!cls || !sel || !replacement) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gFun2Originals = [NSMutableDictionary dictionary];
        gFun2Installed = [NSMutableSet set];
    });
    @synchronized (gFun2Installed) {
        NSString *key = LEMFun2Key(cls, sel);
        if ([gFun2Installed containsObject:key]) return;
        Method method = class_getInstanceMethod(cls, sel);
        if (!method) return;
        IMP original = method_getImplementation(method);
        if (!class_addMethod(cls, sel, replacement,
                             method_getTypeEncoding(method))) {
            method_setImplementation(method, replacement);
        }
        gFun2Originals[key] = [NSValue valueWithPointer:(void *)original];
        [gFun2Installed addObject:key];
    }
}

static UIWindow *LEMFun2KeyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in [(UIWindowScene *)scene windows]) {
            if (window.isKeyWindow) return window;
        }
        UIWindow *first = [(UIWindowScene *)scene windows].firstObject;
        if (first) return first;
    }
    return nil;
}

static BOOL LEMFun2InMessengerChat(UIView *view) {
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

#pragma mark - Floating hearts on double-tap in chat

@interface LEMFun2HeartTarget : NSObject
- (void)doubleTapped:(UITapGestureRecognizer *)gesture;
@end
@implementation LEMFun2HeartTarget
- (void)doubleTapped:(UITapGestureRecognizer *)gesture {
    if (!LEMFun2On(kHearts)) return;
    UIView *host = gesture.view;
    if (!host) return;
    CGPoint point = [gesture locationInView:host];
    NSArray<NSString *> *glyphs = @[@"❤️", @"💖", @"💜", @"🩷", @"✨"];
    for (NSInteger i = 0; i < 9; i++) {
        UILabel *heart = [[UILabel alloc] init];
        heart.text = glyphs[arc4random_uniform((uint32_t)glyphs.count)];
        heart.font = [UIFont systemFontOfSize:18 + arc4random_uniform(16)];
        [heart sizeToFit];
        CGFloat jitterX = (CGFloat)arc4random_uniform(71) - 35;
        heart.center = CGPointMake(point.x + jitterX, point.y);
        heart.alpha = 0;
        heart.userInteractionEnabled = NO;
        [host addSubview:heart];
        CGFloat rise = 120 + arc4random_uniform(90);
        NSTimeInterval delay = i * 0.05;
        [UIView animateWithDuration:0.18 delay:delay
                            options:UIViewAnimationOptionCurveEaseOut
                         animations:^{ heart.alpha = 1; } completion:nil];
        [UIView animateWithDuration:1.15 delay:delay
                            options:UIViewAnimationOptionCurveEaseOut
                         animations:^{
                             heart.center = CGPointMake(heart.center.x +
                                 ((CGFloat)arc4random_uniform(61) - 30),
                                 heart.center.y - rise);
                             heart.transform = CGAffineTransformMakeScale(1.35, 1.35);
                             heart.alpha = 0;
                         } completion:^(BOOL finished) {
                             [heart removeFromSuperview];
                         }];
    }
}
@end

static const void *kFun2GestureKey = &kFun2GestureKey;
static LEMFun2HeartTarget *gFun2HeartTarget;

static BOOL gFun2Greeted;
static void LEMFun2ChatDidAppear(id self, SEL _cmd, BOOL animated) {
    IMP imp = LEMFun2Original(self, _cmd);
    if (imp) ((void (*)(id, SEL, BOOL))imp)(self, _cmd, animated);
    UIView *view = [(UIViewController *)self view];
    if (view && !objc_getAssociatedObject(view, kFun2GestureKey)) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ gFun2HeartTarget = [LEMFun2HeartTarget new]; });
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
            initWithTarget:gFun2HeartTarget
                    action:@selector(doubleTapped:)];
        tap.numberOfTapsRequired = 2;
        tap.cancelsTouchesInView = NO;
        [view addGestureRecognizer:tap];
        objc_setAssociatedObject(view, kFun2GestureKey, tap,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (LEMFun2On(kGreeting) && !gFun2Greeted) {
        gFun2Greeted = YES;
        NSInteger hour = [NSCalendar.currentCalendar
            component:NSCalendarUnitHour fromDate:NSDate.date];
        NSString *text = hour < 11 ? @"Chào buổi sáng anh ☀️"
                       : hour < 14 ? @"Chào buổi trưa anh 🍜"
                       : hour < 18 ? @"Chào buổi chiều anh 🌤️"
                       : hour < 23 ? @"Chào buổi tối anh 🌙"
                                   : @"Khuya rồi, nghỉ sớm nhé anh 🌙";
        [MSGPToastManager.shared showMessage:text success:YES];
    }
}

#pragma mark - Strikethrough / underline composer text + character counter

static NSString *LEMFun2Combining(NSString *text, unichar mark) {
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length * 2];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        [out appendFormat:@"%C", c];
        if (c != ' ' && c != '\n') [out appendFormat:@"%C", mark];
    }
    return out;
}

static UILabel *gFun2CounterLabel;
static void LEMFun2UpdateCounter(UITextView *textView) {
    if (!LEMFun2On(kCounter) || !textView.text.length) {
        gFun2CounterLabel.hidden = YES;
        return;
    }
    UIWindow *window = LEMFun2KeyWindow();
    if (!window) return;
    if (!gFun2CounterLabel) {
        gFun2CounterLabel = [[UILabel alloc] init];
        gFun2CounterLabel.font = [UIFont systemFontOfSize:12
                                                   weight:UIFontWeightSemibold];
        gFun2CounterLabel.textColor = UIColor.whiteColor;
        gFun2CounterLabel.backgroundColor =
            [UIColor.blackColor colorWithAlphaComponent:0.55];
        gFun2CounterLabel.layer.cornerRadius = 10;
        gFun2CounterLabel.layer.masksToBounds = YES;
        gFun2CounterLabel.textAlignment = NSTextAlignmentCenter;
        gFun2CounterLabel.userInteractionEnabled = NO;
    }
    if (gFun2CounterLabel.superview != window) {
        [gFun2CounterLabel removeFromSuperview];
        [window addSubview:gFun2CounterLabel];
    }
    NSUInteger words = [[textView.text
        componentsSeparatedByCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet]
        filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"length > 0"]].count;
    gFun2CounterLabel.text = [NSString stringWithFormat:@"  %lu ký tự • %lu từ  ",
        (unsigned long)textView.text.length, (unsigned long)words];
    [gFun2CounterLabel sizeToFit];
    CGSize size = gFun2CounterLabel.bounds.size;
    gFun2CounterLabel.frame = CGRectMake(
        window.bounds.size.width - size.width - 14,
        window.bounds.size.height - 178, size.width, 22);
    gFun2CounterLabel.hidden = NO;
    [window bringSubviewToFront:gFun2CounterLabel];
}

static BOOL gFun2Transforming;
static void LEMFun2TextChanged(NSNotification *note) {
    UITextView *textView = note.object;
    if (![textView isKindOfClass:UITextView.class] ||
        !textView.isFirstResponder) return;
    if (!LEMFun2InMessengerChat(textView)) return;
    LEMFun2UpdateCounter(textView);
    if (!LEMFun2On(kStrike) || gFun2Transforming) return;
    NSString *text = textView.text ?: @"";
    static NSRegularExpression *strikeRe, *underRe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        strikeRe = [NSRegularExpression
            regularExpressionWithPattern:@"~~([^~\\n]+)~~" options:0 error:nil];
        underRe = [NSRegularExpression
            regularExpressionWithPattern:@"__([^_\\n]+)__" options:0 error:nil];
    });
    NSString *result = text;
    for (NSInteger pass = 0; pass < 2; pass++) {
        NSRegularExpression *re = pass == 0 ? strikeRe : underRe;
        NSTextCheckingResult *match =
            [re firstMatchInString:result options:0
                             range:NSMakeRange(0, result.length)];
        if (!match || match.numberOfRanges < 2) continue;
        NSString *inner = [result substringWithRange:[match rangeAtIndex:1]];
        if (!inner.length) continue;
        result = [result stringByReplacingCharactersInRange:match.range
            withString:LEMFun2Combining(inner, pass == 0 ? 0x0336 : 0x0332)];
    }
    if ([result isEqualToString:text]) return;
    NSRange selection = textView.selectedRange;
    gFun2Transforming = YES;
    textView.text = result;
    textView.selectedRange =
        NSMakeRange(MIN(selection.location, result.length), 0);
    gFun2Transforming = NO;
    LEMFun2UpdateCounter(textView);
}

#pragma mark - Neon glow / rounded font / snow / tab labels (scanner)

static const void *kFun2OrigFontKey = &kFun2OrigFontKey;
static const void *kFun2OrigShadowKey = &kFun2OrigShadowKey;
static const void *kFun2OrigTabTitleKey = &kFun2OrigTabTitleKey;

static BOOL LEMFun2InCell(UIView *view) {
    UIView *current = view.superview;
    while (current) {
        if ([current isKindOfClass:UITableViewCell.class] ||
            [current isKindOfClass:UICollectionViewCell.class]) return YES;
        current = current.superview;
    }
    return NO;
}

static void LEMFun2ScanView(UIView *view, NSUInteger *budget, CGFloat hue) {
    if (!view || *budget == 0) return;
    (*budget)--;
    @try {
        if ([view isKindOfClass:UITabBar.class]) {
            for (UITabBarItem *item in [(UITabBar *)view items]) {
                if (LEMFun2On(kHideTabLabels)) {
                    if (item.title.length &&
                        !objc_getAssociatedObject(item, kFun2OrigTabTitleKey)) {
                        objc_setAssociatedObject(item, kFun2OrigTabTitleKey,
                            item.title, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    if (item.title) item.title = nil;
                } else {
                    NSString *orig =
                        objc_getAssociatedObject(item, kFun2OrigTabTitleKey);
                    if (orig && !item.title) item.title = orig;
                    if (orig) objc_setAssociatedObject(item,
                        kFun2OrigTabTitleKey, nil,
                        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
            }
        }
        if ([view isKindOfClass:UILabel.class] && LEMFun2InCell(view)) {
            UILabel *label = (UILabel *)view;
            if (label.text.length && label.bounds.size.height < 400) {
                // Neon glow
                if (LEMFun2On(kNeon)) {
                    if (!objc_getAssociatedObject(label, kFun2OrigShadowKey)) {
                        objc_setAssociatedObject(label, kFun2OrigShadowKey, @{
                            @"opacity": @(label.layer.shadowOpacity),
                            @"radius": @(label.layer.shadowRadius),
                        }, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    label.layer.shadowColor = [UIColor colorWithHue:hue
                        saturation:0.9 brightness:1 alpha:1].CGColor;
                    label.layer.shadowRadius = 7;
                    label.layer.shadowOpacity = 0.95;
                    label.layer.shadowOffset = CGSizeZero;
                    label.layer.masksToBounds = NO;
                } else {
                    NSDictionary *orig =
                        objc_getAssociatedObject(label, kFun2OrigShadowKey);
                    if (orig) {
                        label.layer.shadowOpacity =
                            [orig[@"opacity"] floatValue];
                        label.layer.shadowRadius =
                            [orig[@"radius"] doubleValue];
                        objc_setAssociatedObject(label, kFun2OrigShadowKey, nil,
                                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                }
                // Rounded font
                if (LEMFun2On(kRounded)) {
                    if (!objc_getAssociatedObject(label, kFun2OrigFontKey)) {
                        objc_setAssociatedObject(label, kFun2OrigFontKey,
                            label.font, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    UIFontDescriptor *descriptor = [[UIFont
                        systemFontOfSize:label.font.pointSize
                                  weight:UIFontWeightRegular].fontDescriptor
                        fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded];
                    if (descriptor) {
                        UIFont *rounded = [UIFont fontWithDescriptor:descriptor
                                                                size:label.font.pointSize];
                        if (rounded &&
                            ![label.font.fontName isEqualToString:rounded.fontName]) {
                            label.font = rounded;
                        }
                    }
                } else {
                    UIFont *orig =
                        objc_getAssociatedObject(label, kFun2OrigFontKey);
                    if (orig) {
                        label.font = orig;
                        objc_setAssociatedObject(label, kFun2OrigFontKey, nil,
                                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                }
            }
        }
    } @catch (NSException *exception) {
        (void)exception;
    }
    for (UIView *child in [view.subviews copy]) {
        LEMFun2ScanView(child, budget, hue);
        if (*budget == 0) return;
    }
}

static CAEmitterLayer *gFun2Snow;
static void LEMFun2UpdateSnow(void) {
    UIWindow *window = LEMFun2KeyWindow();
    if (!LEMFun2On(kSnow) || !window) {
        [gFun2Snow removeFromSuperlayer];
        gFun2Snow = nil;
        return;
    }
    if (!gFun2Snow) {
        gFun2Snow = [CAEmitterLayer layer];
        gFun2Snow.emitterShape = kCAEmitterLayerLine;
        CAEmitterCell *cell = [CAEmitterCell emitterCell];
        cell.birthRate = 16;
        cell.lifetime = 7;
        cell.velocity = 55;
        cell.velocityRange = 25;
        cell.emissionLongitude = M_PI;
        cell.emissionRange = 0.35;
        cell.scale = 0.5;
        cell.scaleRange = 0.3;
        cell.alphaSpeed = -0.08;
        cell.color = [UIColor.whiteColor colorWithAlphaComponent:0.9].CGColor;
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(8, 8), NO, 0);
        [UIColor.whiteColor setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 8, 8)] fill];
        cell.contents =
            (__bridge id)UIGraphicsGetImageFromCurrentImageContext().CGImage;
        UIGraphicsEndImageContext();
        gFun2Snow.emitterCells = @[cell];
        gFun2Snow.zPosition = 998;
    }
    if (gFun2Snow.superlayer != window.layer) {
        [gFun2Snow removeFromSuperlayer];
        [window.layer addSublayer:gFun2Snow];
    }
    gFun2Snow.frame = window.bounds;
    gFun2Snow.emitterPosition =
        CGPointMake(window.bounds.size.width / 2, -12);
    gFun2Snow.emitterSize = CGSizeMake(window.bounds.size.width, 1);
}

static void LEMFun2ScanTick(void) {
    LEMFun2UpdateSnow();
    if (!LEMFun2On(kNeon) && !LEMFun2On(kRounded) &&
        !LEMFun2On(kHideTabLabels)) return;
    CGFloat hue = fmod(CACurrentMediaTime() * 0.06, 1.0);
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in [(UIWindowScene *)scene windows]) {
            NSUInteger budget = 2500;
            LEMFun2ScanView(window, &budget, hue);
        }
    }
}

#pragma mark - Install

void LEMInitFunPack2(void) {
    if (![NSBundle.mainBundle.bundleIdentifier
            isEqualToString:@"com.facebook.Messenger"]) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter
            addObserverForName:UITextViewTextDidChangeNotification
                        object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
                        LEMFun2TextChanged(note);
                    }];
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIKeyboardWillHideNotification
                        object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
                        (void)note;
                        gFun2CounterLabel.hidden = YES;
                    }];
        [NSTimer scheduledTimerWithTimeInterval:1.2 repeats:YES
                                          block:^(NSTimer *timer) {
                                              if (LEMStartupIsReady()) LEMFun2ScanTick();
                                          }];
    });
    LEMFun2Install(objc_getClass("MSGMessageListViewController"),
                   @selector(viewDidAppear:), (IMP)LEMFun2ChatDidAppear);
}
