// App chrome: the settings entry point and the launch bootstrap.
//
// A long-press on the Messenger wordmark above the chat list opens settings.
// The wordmark is the hook target because it is name-stable and laid out as
// soon as the chat list appears, unlike the thread-list controller, whose name
// is Swift-mangled and moves between builds. Anything that needs Messenger's
// own UI to exist first belongs in the MSGP_ONCE(gBootstrapped) block below:
// the %ctor has no window yet.

#import "MSGPlus.h"
#import "MSGPPrefs.h"
#import "LEMWallpaper.h"
#import "MSGPHeaders.h"
#import "MSGPSettingsController.h"
#import "MSGPTrace.h"

#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>

extern "C" void LEMApplyInboxHeaderGlass(UIView *wordmark);
extern "C" void LEMInstantRefreshFromInbox(UIView *wordmark);

static const void *kMSGPWordmarkGestureKey = &kMSGPWordmarkGestureKey;


// Replace only the inbox wordmark's artwork; preserve its frame and hit area.
static NSString *const kLEMWordmarkText = @"lem.customWordmark";
static NSString *const kLEMWordmarkColor = @"lem.customWordmarkColor";

static UIColor *LEMWordmarkColor(UIView *view) {
    NSString *hex = [MSGPPrefs.shared stringForKey:kLEMWordmarkColor];
    if ([hex hasPrefix:@"#"]) hex = [hex substringFromIndex:1];
    unsigned int rgb = 0;
    if (hex.length == 6) {
        NSScanner *scanner = [NSScanner scannerWithString:hex];
        scanner.charactersToBeSkipped = nil;
        if ([scanner scanHexInt:&rgb] && scanner.isAtEnd &&
            [hex rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet]].location == NSNotFound) {
            return [UIColor colorWithRed:((rgb >> 16) & 255)/255.0
                 green:((rgb >> 8) & 255)/255.0 blue:(rgb & 255)/255.0 alpha:1];
        }
    }
    return [UIColor.labelColor resolvedColorWithTraitCollection:view.traitCollection];
}

static char kLEMWordmarkLabel, kLEMWordmarkMask, kLEMOriginalMask;
static NSHashTable<UIView *> *LEMWordmarks;

static void LEMRestoreWordmark(UIView *view) {
    UILabel *label = objc_getAssociatedObject(view, &kLEMWordmarkLabel);
    [label removeFromSuperview];
    CALayer *mask = objc_getAssociatedObject(view, &kLEMWordmarkMask);
    if (mask && view.layer.mask == mask) {
        id original = objc_getAssociatedObject(view, &kLEMOriginalMask);
        view.layer.mask = original == NSNull.null ? nil : original;
    }
    objc_setAssociatedObject(view, &kLEMWordmarkLabel, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kLEMWordmarkMask, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, &kLEMOriginalMask, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LEMUpdateWordmark(UIView *view) {
    if (!NSThread.isMainThread) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LEMWordmarks = [NSHashTable weakObjectsHashTable];
        [NSNotificationCenter.defaultCenter addObserverForName:MSGPSettingsDidChangeNotification
          object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            for (UIView *wordmark in LEMWordmarks.allObjects) LEMUpdateWordmark(wordmark);
        }];
    });
    [LEMWordmarks addObject:view];
    NSString *title = [[MSGPPrefs.shared stringForKey:kLEMWordmarkText]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!title.length && [MSGPPrefs.shared stringForKey:kLEMWordmarkColor].length) title = @"messenger";
    if (!title.length || !view.superview || !view.window || view.hidden ||
        view.bounds.size.width < 20 || view.bounds.size.height < 12) {
        LEMRestoreWordmark(view); return;
    }
    UIView *parent = view.superview;
    UILabel *label = objc_getAssociatedObject(view, &kLEMWordmarkLabel);
    if (label && label.superview != parent) { LEMRestoreWordmark(view); label = nil; }
    if (!label) {
        label = [[UILabel alloc] initWithFrame:CGRectZero];
        label.userInteractionEnabled = NO;
        label.isAccessibilityElement = NO;
        label.numberOfLines = 1;
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = .45;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        label.textAlignment = NSTextAlignmentLeft;
        [parent insertSubview:label aboveSubview:view];
        objc_setAssociatedObject(view, &kLEMWordmarkLabel, label, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CALayer *mask = objc_getAssociatedObject(view, &kLEMWordmarkMask);
    if (!mask || view.layer.mask != mask) {
        objc_setAssociatedObject(view, &kLEMOriginalMask, view.layer.mask ?: (id)NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        mask = [CALayer layer];
        mask.backgroundColor = UIColor.clearColor.CGColor;
        objc_setAssociatedObject(view, &kLEMWordmarkMask, mask, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        view.layer.mask = mask;
    }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    mask.frame = view.bounds;
    label.frame = [view convertRect:view.bounds toView:parent];
    label.text = title;
    label.font = [UIFont systemFontOfSize:MIN(32,MAX(18,view.bounds.size.height*.84)) weight:UIFontWeightHeavy];
    label.textColor = LEMWordmarkColor(view);
    label.alpha = view.alpha;
    [CATransaction commit];
}

#pragma mark - Settings gesture

@interface MSGPSettingsGesture : UILongPressGestureRecognizer
@end
@implementation MSGPSettingsGesture
@end

@interface MSGPSettingsTarget : NSObject
@end

@implementation MSGPSettingsTarget

+ (instancetype)shared {
    static MSGPSettingsTarget *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[self alloc] init]; });
    return shared;
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateBegan) return;

    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc]
        initWithStyle:UIImpactFeedbackStyleMedium];
    [feedback impactOccurred];

    [MSGPSettingsController presentFromViewController:nil];
}

@end

#pragma mark - Settings entry point + launch bootstrap

%group MSGPChrome

%hook MSGMessengerWordmarkView

- (void)layoutSubviews {
    %orig;
    LEMApplyInboxWallpaper(self);
    LEMApplyInboxHeaderGlass(self);
    LEMInstantRefreshFromInbox(self);
    LEMUpdateWordmark(self);

    MSGP_GUARD(@"chrome",
        self.userInteractionEnabled = YES;
        if (!objc_getAssociatedObject(self, kMSGPWordmarkGestureKey)) {
            MSGPSettingsGesture *gesture =
                [[MSGPSettingsGesture alloc] initWithTarget:MSGPSettingsTarget.shared
                                                     action:@selector(handleLongPress:)];
            gesture.minimumPressDuration = 0.5;
            gesture.cancelsTouchesInView = NO;
            [self addGestureRecognizer:gesture];
            objc_setAssociatedObject(self, kMSGPWordmarkGestureKey, gesture,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }

    );
}

- (void)didMoveToSuperview {
    %orig;
    LEMUpdateWordmark(self);
}

- (void)didMoveToWindow {
    %orig;
    LEMUpdateWordmark(self);
}

%end

%end // MSGPChrome

void MSGPInitChromeHooks(void) {
    if (objc_getClass("MSGMessengerWordmarkView")) {
        MSGP_ONCE(gChrome) { %init(MSGPChrome); }
    }
}
