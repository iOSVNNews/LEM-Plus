// The floating tab bar's material.
//
// Messenger draws it in two layers: MDSFloatingContainerView carries a 1pt
// border and a 25.5pt radius, and a plain UIView inside it carries the fill,
// #333334 with a soft shadow. Both are left exactly as they are on the default
// setting; the other two replace only the fill and the border colour.
//
// Liquid glass is the real UIGlassEffect, reached through the runtime because
// this builds against an older SDK, and it is iOS 26 and later only. Below that
// there is no approximation worth drawing, so it falls back to the black
// treatment rather than to something that merely looks like frosted plastic.

#import "MSGPHeaders.h"
#import "MSGPPrefs.h"
#import "LEMRainbowGlass.h"
#import "MSGPResources.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <objc/message.h>
#import <objc/runtime.h>

static const CGFloat kMSGPTabBarRadius = 25.5;
static NSHashTable<UIView *> *gTabBars; // live bars, for instant border sync

/// A real glass effect, or nil where the OS has none.
static UIVisualEffect *MSGPGlassEffect(void) {
    Class glass = NSClassFromString(@"UIGlassEffect");
    if (!glass) return nil;

    // +effectWithStyle: takes an enum, so it cannot go through
    // -performSelector:; 1 is UIGlassEffectStyleClear. The tab bar always
    // uses Clear: Regular rendered as a dull grey slab over Messenger's
    // dark UI (device screenshot 2026-12-15), whatever the border preset.
    // A light dark tint keeps icons readable over scrolling content
    // without bringing the grey frost back.
    SEL withStyle = @selector(effectWithStyle:);
    UIVisualEffect *effect = nil;
    if ([glass respondsToSelector:withStyle]) {
        effect = ((id (*)(Class, SEL, NSInteger))objc_msgSend)(glass, withStyle, 1);
    } else {
        effect = [[glass alloc] init];
    }
    if (![effect isKindOfClass:UIVisualEffect.class]) return nil;
    SEL setTint = @selector(setTintColor:);
    if ([effect respondsToSelector:setTint]) {
        ((void (*)(id, SEL, id))objc_msgSend)(
            effect, setTint,
            [UIColor colorWithRed:0.05 green:0.05 blue:0.07 alpha:0.22]);
    }
    return effect;
}

/// Capsule corners. A glass view ignores layer.cornerRadius, so iOS 26 answers
/// for the shape with a corner configuration instead.
static void MSGPRoundAsCapsule(UIView *view) {
    Class corners = NSClassFromString(@"UICornerConfiguration");
    SEL capsule = @selector(capsuleConfiguration);
    SEL setConfig = @selector(setCornerConfiguration:);

    // Sent through objc_msgSend, not -performSelector:, which ARC refuses here
    // because it cannot see the ownership of an unknown selector's result.
    if (corners && [corners respondsToSelector:capsule] &&
        [view respondsToSelector:setConfig]) {
        id configuration = ((id (*)(Class, SEL))objc_msgSend)(corners, capsule);
        if (configuration) {
            ((void (*)(id, SEL, id))objc_msgSend)(view, setConfig, configuration);
            return;
        }
    }
    view.layer.cornerRadius = kMSGPTabBarRadius;
}

/// Old accounts do not all get the same tab-bar hierarchy: on some the
/// native fill is inset instead of exactly bar-sized, nested one level
/// deeper, or drawn as a plain layer, and the old exact-size lookup then
/// left that opaque fill sitting over our glass (only the rim showed).
/// Everything below therefore matches by coverage, not exact size, and
/// clears every large content-free backing layer, not just the first fill.
static char kMSGPTabBarDiagSig;
static char kMSGPTabBarGlassStyle;
static char kMSGPTabBarForcedFloating;

/// Some accounts are still served the old full-bleed rectangular tab bar
/// (square corners, edge to edge, safe-area strip underneath) instead of
/// the floating capsule. Glass alone cannot fix that shape: the bar itself
/// has to be pulled in. Detect full-bleed (the modern capsule already sits
/// inset, so it is left untouched), then inset by constraints where the
/// bar is constraint-driven and by frame where it is not. Absolute target
/// values make re-applying on every layout idempotent, and a parent that
/// resets the frame to full-bleed simply gets inset again.
static BOOL MSGPForceFloatingTabBar(UIView *bar) {
    UIView *parent = bar.superview;
    if (!parent || CGRectIsEmpty(bar.frame)) return NO;
    BOOL alreadyForced =
        [objc_getAssociatedObject(bar, &kMSGPTabBarForcedFloating) boolValue];
    BOOL fullBleed = bar.frame.origin.x <= 3.0 &&
                     bar.frame.size.width >= parent.bounds.size.width - 6.0;
    if (!fullBleed && !alreadyForced) return NO;
    if (!fullBleed) return YES; // already inset; nothing to redo

    // Constraint-driven bars: move the pins themselves, otherwise the next
    // parent layout pass would stretch the bar back to the edges.
    NSMutableArray<NSLayoutConstraint *> *constraints =
        [parent.constraints mutableCopy];
    [constraints addObjectsFromArray:bar.constraints];
    for (NSLayoutConstraint *c in constraints) {
        BOOL barFirst = (c.firstItem == bar);
        BOOL barSecond = (c.secondItem == bar);
        if (!barFirst && !barSecond) continue;
        NSLayoutAttribute attr = barFirst ? c.firstAttribute : c.secondAttribute;
        switch (attr) {
            case NSLayoutAttributeLeading:
            case NSLayoutAttributeLeft:
                if (barFirst && c.constant < 12.0) c.constant = 12.0;
                if (barSecond && c.constant > -12.0) c.constant = -12.0;
                break;
            case NSLayoutAttributeTrailing:
            case NSLayoutAttributeRight:
                if (barFirst && c.constant > -12.0) c.constant = -12.0;
                if (barSecond && c.constant < 12.0) c.constant = 12.0;
                break;
            case NSLayoutAttributeBottom:
                if (barFirst && c.constant > -8.0) c.constant = -8.0;
                if (barSecond && c.constant < 8.0) c.constant = 8.0;
                break;
            case NSLayoutAttributeHeight:
                if (barFirst && !c.secondItem && c.constant > 68.0)
                    c.constant = 64.0;
                break;
            default:
                break;
        }
    }

    // Frame-driven bars (and the immediate visual for constraint bars
    // before their next layout pass): inset 12pt a side, lift 8pt off the
    // bottom, and drop the safe-area strip from the height.
    CGRect frame = bar.frame;
    CGFloat targetHeight = frame.size.height > 68.0 ? 64.0 : frame.size.height;
    frame.origin.y += (frame.size.height - targetHeight) - 8.0;
    frame.origin.x = 12.0;
    frame.size.width = parent.bounds.size.width - 24.0;
    frame.size.height = targetHeight;
    bar.frame = frame;
    objc_setAssociatedObject(bar, &kMSGPTabBarForcedFloating, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

static void MSGPRoundTabBarShape(UIView *view) {
    CGFloat radius = MIN(32.0, view.bounds.size.height * 0.5);
    view.layer.cornerRadius = radius;
    view.layer.masksToBounds = YES;
    view.clipsToBounds = YES;
}

static BOOL MSGPViewHasContent(UIView *view, NSUInteger depth) {
    if ([view isKindOfClass:UILabel.class] ||
        [view isKindOfClass:UIImageView.class] ||
        [view isKindOfClass:UIControl.class]) return YES;
    if (depth >= 6) return NO;
    for (UIView *child in view.subviews) {
        if (child.tag == MSGPTabBarGlassTag) continue;
        if (MSGPViewHasContent(child, depth + 1)) return YES;
    }
    return NO;
}

static BOOL MSGPViewCoversBar(UIView *view, CGSize barSize) {
    if (barSize.width <= 0 || barSize.height <= 0) return NO;
    return view.bounds.size.width >= barSize.width * 0.82 &&
           view.bounds.size.height >= barSize.height * 0.68;
}

/// Hide (or restore) every large backing view under host that carries no
/// icon/label/button. Wrappers that do carry content are walked into, so a
/// fill nested beside the buttons is still found.
static NSUInteger MSGPSetTabBarFillsHidden(UIView *host, CGSize barSize,
                                           BOOL hidden, NSUInteger depth) {
    NSUInteger count = 0;
    for (UIView *child in [host.subviews copy]) {
        if (child.tag == MSGPTabBarGlassTag) continue;
        if (MSGPViewCoversBar(child, barSize) && !MSGPViewHasContent(child, 0)) {
            if (child.hidden != hidden) child.hidden = hidden;
            count++;
        } else if (depth < 4) {
            count += MSGPSetTabBarFillsHidden(child, barSize, hidden, depth + 1);
        }
    }
    return count;
}

/// Same for plain CALayers Messenger sometimes draws the fill with: a large
/// opaque direct sublayer that is not a content view's layer.
static NSUInteger MSGPSetTabBarFillLayersHidden(UIView *host, CGSize barSize,
                                                BOOL hidden) {
    NSUInteger count = 0;
    for (CALayer *layer in [host.layer.sublayers copy]) {
        CGRect frame = layer.frame;
        if (frame.size.width < barSize.width * 0.82 ||
            frame.size.height < barSize.height * 0.68) continue;
        id delegate = layer.delegate;
        if ([delegate isKindOfClass:UIView.class] &&
            (((UIView *)delegate).tag == MSGPTabBarGlassTag ||
             MSGPViewHasContent((UIView *)delegate, 0))) continue;
        CGColorRef bg = layer.backgroundColor;
        if (!bg || CGColorGetAlpha(bg) <= 0.05) continue;
        if (layer.hidden != hidden) layer.hidden = hidden;
        count++;
    }
    return count;
}

static char kMSGPTabBarHighlight;
static char kMSGPTabBarHighlightInner;
static char kMSGPTabBarHighlightSig;

/// Border highlight that cannot sink: the shared rainbow rim lives inside
/// the glass view's contentView, where a low intensity slider (or a
/// content stack above it) made it invisible on device — capsule present,
/// no synced border at all. This overlay sits on top of the host layer,
/// follows the same palette/phase clock as every other surface, and has
/// a visibility floor for the tab bar only. With the border toggle off it
/// degrades to the native-looking white glass edge.
static void MSGPApplyTabBarHighlight(UIView *host, UIView *glass) {
    if (!host || CGRectIsEmpty(glass.frame)) return;
    BOOL borderOn = [MSGPPrefs.shared boolForKey:@"lem.rainbow.enabled"];
    CAGradientLayer *rim = objc_getAssociatedObject(host, &kMSGPTabBarHighlight);
    CAShapeLayer *inner = objc_getAssociatedObject(host, &kMSGPTabBarHighlightInner);
    if (!rim) {
        rim = [CAGradientLayer layer];
        rim.name = @"LEM.TabBar.Highlight";
        rim.startPoint = CGPointMake(0, 0.1);
        rim.endPoint = CGPointMake(1, 0.9);
        rim.mask = [CAShapeLayer layer];
        rim.zPosition = 1000;
        objc_setAssociatedObject(host, &kMSGPTabBarHighlight, rim,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!inner) {
        inner = [CAShapeLayer layer];
        inner.name = @"LEM.TabBar.InnerHighlight";
        inner.fillColor = UIColor.clearColor.CGColor;
        inner.strokeColor =
            [UIColor colorWithWhite:1.0 alpha:0.38].CGColor;
        inner.lineWidth = 0.8;
        inner.zPosition = 1001;
        objc_setAssociatedObject(host, &kMSGPTabBarHighlightInner, inner,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSString *sig = [NSString stringWithFormat:@"%@|%.0fx%.0f",
                     LEMRainbowSignature(), glass.frame.size.width,
                     glass.frame.size.height];
    BOOL sigChanged =
        ![sig isEqualToString:objc_getAssociatedObject(host, &kMSGPTabBarHighlightSig)];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (rim.superlayer != host.layer) [host.layer addSublayer:rim];
    if (inner.superlayer != host.layer) [host.layer addSublayer:inner];
    rim.frame = glass.frame;
    rim.opacity = borderOn ? (float)MAX(0.92, LEMRainbowRimOpacity()) : 0.35f;
    CGFloat width = borderOn ? MAX(1.6, LEMRainbowRimWidth()) : 1.0;
    CGFloat radius = glass.frame.size.height * 0.5;
    CAShapeLayer *mask = (CAShapeLayer *)rim.mask;
    mask.frame = rim.bounds;
    CGRect strokeRect = CGRectInset(rim.bounds, width * 0.5, width * 0.5);
    mask.path = [UIBezierPath bezierPathWithRoundedRect:strokeRect
                                           cornerRadius:MAX(0, radius - width * 0.5)].CGPath;
    mask.lineWidth = width;
    mask.strokeColor = UIColor.whiteColor.CGColor;
    mask.fillColor = UIColor.clearColor.CGColor;
    inner.frame = glass.frame;
    CGRect innerRect = CGRectInset(inner.bounds, 1.7, 1.7);
    inner.path = [UIBezierPath bezierPathWithRoundedRect:innerRect
                                            cornerRadius:MAX(0, radius - 1.7)].CGPath;
    if (sigChanged) {
        objc_setAssociatedObject(host, &kMSGPTabBarHighlightSig, sig,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [rim removeAnimationForKey:@"LEM.TabBar.Flow"];
        if (borderOn) {
            rim.colors = LEMRainbowColors(0);
            CGFloat speed = MAX(0.25, LEMRainbowValue(@"lem.rainbow.speed"));
            if (!UIAccessibilityIsReduceMotionEnabled()) {
                CFTimeInterval duration = 18.0 - 14.0 * speed;
                NSMutableArray *frames = [NSMutableArray array];
                NSUInteger stops = LEMRainbowPaletteColors().count;
                for (NSUInteger i = 0; i <= stops; i++)
                    [frames addObject:LEMRainbowColors(i)];
                CAKeyframeAnimation *flow =
                    [CAKeyframeAnimation animationWithKeyPath:@"colors"];
                flow.values = frames;
                flow.duration = duration;
                flow.repeatCount = HUGE_VALF;
                flow.calculationMode = kCAAnimationLinear;
                // Same shared epoch as LEMRainbowGlass: tab border stays
                // in phase with composer/search/header rims.
                CFTimeInterval now = CACurrentMediaTime();
                CFTimeInterval epoch = now - fmod(now, duration);
                flow.beginTime = [rim convertTime:epoch fromLayer:nil];
                flow.fillMode = kCAFillModeBackwards;
                [rim addAnimation:flow forKey:@"LEM.TabBar.Flow"];
            }
        } else {
            rim.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.9].CGColor,
                           (id)[UIColor colorWithWhite:0.75 alpha:0.9].CGColor];
        }
    }
    [CATransaction commit];
}

static void MSGPRemoveTabBarHighlight(UIView *host) {
    const void *keys[2] = {&kMSGPTabBarHighlight, &kMSGPTabBarHighlightInner};
    for (int i = 0; i < 2; i++) {
        const void *key = keys[i];
        CALayer *layer = objc_getAssociatedObject(host, key);
        [layer removeAllAnimations];
        [layer removeFromSuperlayer];
        objc_setAssociatedObject(host, key, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    objc_setAssociatedObject(host, &kMSGPTabBarHighlightSig, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void MSGPApplyTabBarStyle(UIView *bar) {
    if (!gTabBars) gTabBars = [NSHashTable weakObjectsHashTable];
    [gTabBars addObject:bar];
    if (CGRectIsEmpty(bar.bounds)) return;
    BOOL forcedFloating = MSGPForceFloatingTabBar(bar);
    if (forcedFloating) MSGPRoundTabBarShape(bar);
    if ([bar isKindOfClass:UITabBar.class]) {
        UITabBar *tabBar = (UITabBar *)bar;
        tabBar.backgroundImage = [UIImage new];
        tabBar.shadowImage = [UIImage new];
        tabBar.barTintColor = UIColor.clearColor;
        tabBar.translucent = YES;
    }

    // Container: the largest bar-covering direct subview. Some account
    // variants have none (buttons sit directly on the bar); then the bar
    // itself is the host instead of giving up entirely.
    UIView *container = nil;
    CGFloat bestArea = 0;
    for (UIView *view in bar.subviews) {
        if (view.tag == MSGPTabBarGlassTag) continue;
        if (!MSGPViewCoversBar(view, bar.bounds.size)) continue;
        CGFloat area = view.bounds.size.width * view.bounds.size.height;
        if (area > bestArea) { bestArea = area; container = view; }
    }
    if (!container) container = bar;
    UIView *host = [container isKindOfClass:UIVisualEffectView.class]
                       ? ((UIVisualEffectView *)container).contentView : container;

    UIVisualEffectView *glass =
        (UIVisualEffectView *)[host viewWithTag:MSGPTabBarGlassTag];
    if (glass && glass.superview != host) {
        [glass removeFromSuperview];
        glass = nil;
    }

    UIVisualEffect *effect = MSGPGlassEffect();
    if (effect) {
        // A native effect container would keep its own dark backdrop under
        // ours; drop it and clear every opaque backing so the glass is
        // what actually shows, on every account hierarchy.
        if ([container isKindOfClass:UIVisualEffectView.class] &&
            container != bar) {
            ((UIVisualEffectView *)container).effect = nil;
        }
        for (UIView *view in @[bar, container, host]) {
            if (forcedFloating) MSGPRoundTabBarShape(view);
            view.backgroundColor = UIColor.clearColor;
            view.layer.backgroundColor = UIColor.clearColor.CGColor;
            view.layer.borderWidth = 0.0;
            view.opaque = NO;
        }
        NSUInteger fills = MSGPSetTabBarFillsHidden(host, bar.bounds.size, YES, 0);
        if (host != bar) {
            fills += MSGPSetTabBarFillLayersHidden(bar, bar.bounds.size, YES);
            fills += MSGPSetTabBarFillLayersHidden(container, bar.bounds.size, YES);
        }
        fills += MSGPSetTabBarFillLayersHidden(host, bar.bounds.size, YES);

        if (!glass) {
            glass = [[UIVisualEffectView alloc] initWithEffect:effect];
            glass.tag = MSGPTabBarGlassTag;
            glass.userInteractionEnabled = NO;
            MSGPRoundAsCapsule(glass);
            [host insertSubview:glass atIndex:0];
            // Marker 2 = Clear glass + dark tint (polish 2026-12-15);
            // older markers force one effect refresh on upgrade.
            objc_setAssociatedObject(glass, &kMSGPTabBarGlassStyle, @2,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else {
            // Refresh the effect only when its style actually changed;
            // resetting it every layout would flicker the backdrop.
            NSInteger style = 2;
            NSNumber *applied =
                objc_getAssociatedObject(glass, &kMSGPTabBarGlassStyle);
            if (!applied || applied.integerValue != style) {
                glass.effect = effect;
                objc_setAssociatedObject(glass, &kMSGPTabBarGlassStyle,
                                         @(style),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if ([host.subviews indexOfObject:glass] != 0) {
                [host insertSubview:glass atIndex:0];
            }
        }
        glass.hidden = NO;
        glass.alpha = 1.0;
        glass.frame = host.bounds;
        glass.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        glass.contentView.backgroundColor = UIColor.clearColor;
        LEMRainbowApply(glass, glass.bounds.size.height * .5);
        MSGPApplyTabBarHighlight(host, glass);

        NSString *sig = [NSString stringWithFormat:@"%@|%@|%@|%.0fx%.0f|fills=%lu|forced=%d|clear=1",
            NSStringFromClass(bar.class), NSStringFromClass(container.class),
            NSStringFromClass(host.class), bar.bounds.size.width,
            bar.bounds.size.height, (unsigned long)fills, forcedFloating];
        if (![sig isEqualToString:objc_getAssociatedObject(bar, &kMSGPTabBarDiagSig)]) {
            objc_setAssociatedObject(bar, &kMSGPTabBarDiagSig, sig,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            MSGPDiag(@"tabbar", @"glass applied %@", sig);
        }
        return;
    }

    // Black fill, with the bar's default grey as its border.
    MSGPRemoveTabBarHighlight(host);
    [glass removeFromSuperview];
    MSGPSetTabBarFillsHidden(host, bar.bounds.size, NO, 0);
    MSGPSetTabBarFillLayersHidden(host, bar.bounds.size, NO);
    if (forcedFloating) {
        MSGPRoundTabBarShape(container);
        MSGPRoundTabBarShape(host);
    }
    container.backgroundColor = UIColor.blackColor;
    container.layer.borderWidth = 1.0;
    container.layer.borderColor =
        [UIColor colorWithRed:0.2 green:0.2 blue:0.204 alpha:1.0].CGColor;
}

/// The old-UI variant may be a plain UITabBar rather than the modern Swift
/// bar. Only touch one that is unmistakably Messenger's main tab bar:
/// bottom-anchored, wide, at least four items, one of them Meta AI / Chats.
static BOOL MSGPIsMessengerMainTabBar(UITabBar *bar) {
    if (!bar.window || bar.items.count < 4) return NO;
    if (bar.frame.size.width < 300.0) return NO;
    if (CGRectGetMaxY(bar.frame) < bar.window.bounds.size.height - 140.0)
        return NO;
    for (UITabBarItem *item in bar.items) {
        NSString *title = item.title ?: @"";
        if ([title containsString:@"Meta AI"] ||
            [title isEqualToString:@"Chats"] ||
            [title containsString:@"Đoạn chat"]) return YES;
    }
    return NO;
}

%group MSGPTabBar

%hook _TtC15MDSModernTabBar15MDSModernTabBar

- (void)layoutSubviews {
    %orig;
    MSGP_GUARD(@"tabbar", MSGPApplyTabBarStyle(self));
}

// Account switches can hand us a rebuilt bar that only lays out once it is
// already on screen; re-apply as soon as it joins a window too.
- (void)didMoveToWindow {
    %orig;
    if (self.window) MSGP_GUARD(@"tabbar", MSGPApplyTabBarStyle(self));
}

%end

%hook UITabBar

- (void)layoutSubviews {
    %orig;
    if (MSGPIsMessengerMainTabBar(self))
        MSGP_GUARD(@"tabbar", MSGPApplyTabBarStyle(self));
}

- (void)didMoveToWindow {
    %orig;
    if (self.window && MSGPIsMessengerMainTabBar(self))
        MSGP_GUARD(@"tabbar", MSGPApplyTabBarStyle(self));
}

%end

%end // MSGPTabBar

void MSGPInitTabBarHooks(void) {
    if (objc_getClass("_TtC15MDSModernTabBar15MDSModernTabBar") ||
        objc_getClass("UITabBar")) {
        MSGP_ONCE(gTabBar) {
            %init(MSGPTabBar);
            // Border colour/preset changes re-style the bar immediately,
            // in sync with search/header/bubbles/composer/banner.
            [NSNotificationCenter.defaultCenter addObserverForName:MSGPSettingsDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                for (UIView *bar in gTabBars.allObjects) if (bar.window) MSGPApplyTabBarStyle(bar);
            }];
            MSGPDiag(@"tabbar", @"style hook installed, glass %@",
                     MSGPGlassEffect() ? @"available" : @"unavailable on this iOS");
        }
    }
}
