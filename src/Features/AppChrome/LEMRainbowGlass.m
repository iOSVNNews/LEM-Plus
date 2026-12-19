#import "LEMRainbowGlass.h"
#import "MSGPPrefs.h"
#import "MSGPlus.h"
#import "MSGPTrace.h"
#import <objc/runtime.h>
#import <math.h>

CGFloat LEMRainbowValue(NSString *key) {
    return MAX(0.0,MIN(1.0,[MSGPPrefs.shared doubleForKey:key]));
}
static UIColor *LEMRainbowHexColor(NSString *token) {
    NSString *t=[[token stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if(t.length==3){
        t=[NSString stringWithFormat:@"%C%C%C%C%C%C",[t characterAtIndex:0],[t characterAtIndex:0],[t characterAtIndex:1],[t characterAtIndex:1],[t characterAtIndex:2],[t characterAtIndex:2]];
    }
    if(t.length!=6)return nil;
    unsigned int v=0; NSScanner *sc=[NSScanner scannerWithString:t];
    if(![sc scanHexInt:&v]||!sc.isAtEnd)return nil;
    return [UIColor colorWithRed:((v>>16)&255)/255.0 green:((v>>8)&255)/255.0 blue:(v&255)/255.0 alpha:1];
}
NSArray<UIColor *> *LEMRainbowPaletteColors(void) {
    NSString *preset=[MSGPPrefs.shared stringForKey:@"lem.rainbow.preset"] ?: @"rainbow";
    if([preset isEqualToString:@"custom"]){
        NSString *raw=[MSGPPrefs.shared stringForKey:@"lem.rainbow.custom"] ?: @"";
        NSMutableArray<UIColor *> *custom=[NSMutableArray new];
        for(NSString *tok in [raw componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@",; \n\t"]]){
            UIColor *c=LEMRainbowHexColor(tok); if(c)[custom addObject:c];
            if(custom.count>=8)break;
        }
        if(custom.count==1){
            CGFloat r=0,g=0,b=0,a=0; [custom[0] getRed:&r green:&g blue:&b alpha:&a];
            [custom addObject:[UIColor colorWithRed:r+(1-r)*.45 green:g+(1-g)*.45 blue:b+(1-b)*.45 alpha:1]];
        }
        if(custom.count>=2)return custom;
        preset=@"rainbow";
    }
    NSDictionary<NSString *,NSArray<NSString *> *> *presets=@{
        @"rainbow":@[@"#FF385C",@"#FF9433",@"#FFDB52",@"#42F287",@"#40C7FF",@"#5E66FF",@"#D959FF"],
        @"sunset":@[@"#FF5E3A",@"#FF2E63",@"#FF9A3D",@"#FFD23F",@"#B83AFF"],
        @"ocean":@[@"#00C9FF",@"#0072FF",@"#00E5C0",@"#5E66FF",@"#00B4DB"],
        @"mint":@[@"#42F287",@"#00E5C0",@"#A8FF3E",@"#2EE6A8",@"#7CFFCB"],
        @"purplepink":@[@"#B83AFF",@"#FF2E9E",@"#7C4DFF",@"#FF6EC7",@"#5E66FF"],
        @"gold":@[@"#FFD23F",@"#FF9A3D",@"#FFF3B0",@"#E8A020",@"#FFC94D"],
        @"ice":@[@"#B0F0FF",@"#FFFFFF",@"#7CD4FF",@"#D6F5FF",@"#40C7FF"],
        @"mono":@[@"#FFFFFF",@"#C7C7CC",@"#8E8E93",@"#E5E5EA"]};
    NSArray<NSString *> *hexes=presets[preset] ?: presets[@"rainbow"];
    NSMutableArray<UIColor *> *out=[NSMutableArray new];
    for(NSString *h in hexes){UIColor *c=LEMRainbowHexColor(h); if(c)[out addObject:c];}
    return out;
}
NSString *LEMRainbowSignature(void) {
    return [NSString stringWithFormat:@"%d|%@|%@|%d|%d|%.2f|%.2f|%.2f",
        [MSGPPrefs.shared boolForKey:@"lem.rainbow.enabled"],
        [MSGPPrefs.shared stringForKey:@"lem.rainbow.preset"]?:@"rainbow",
        [MSGPPrefs.shared stringForKey:@"lem.rainbow.custom"]?:@"",
        [MSGPPrefs.shared boolForKey:@"lem.rainbow.neon"],
        [MSGPPrefs.shared boolForKey:@"lem.rainbow.full"],
        LEMRainbowValue(@"lem.rainbow.speed"),LEMRainbowValue(@"lem.rainbow.intensity"),
        LEMRainbowValue(@"lem.rainbow.transparency")];
}
CGFloat LEMRainbowRimWidth(void){
    CGFloat strength=LEMRainbowValue(@"lem.rainbow.intensity");
    return [MSGPPrefs.shared boolForKey:@"lem.rainbow.neon"]?1.0+strength*1.15:.55+strength*.65;
}
CGFloat LEMRainbowRimOpacity(void){
    CGFloat strength=LEMRainbowValue(@"lem.rainbow.intensity");
    return [MSGPPrefs.shared boolForKey:@"lem.rainbow.neon"]?MIN(1,strength*1.45):strength;
}
NSArray *LEMRainbowColors(NSUInteger phase) {
    NSArray<UIColor *> *palette=LEMRainbowPaletteColors();
    NSUInteger n=MAX((NSUInteger)2,palette.count);
    NSMutableArray *result=[NSMutableArray arrayWithCapacity:n];
    for(NSUInteger i=0;i<n;i++){
        UIColor *color=palette[(i+phase)%n];
        if(i==(n-phase%n)%n){
            CGFloat r=0,g=0,b=0,alpha=0;
            if([color getRed:&r green:&g blue:&b alpha:&alpha])
                color=[UIColor colorWithRed:r+(1-r)*.38 green:g+(1-g)*.38 blue:b+(1-b)*.38 alpha:1];
        }
        [result addObject:(__bridge id)color.CGColor];
    }
    return result;
}

// ---- Shared surface registry: every rim in the app, one clock ----
static char kRim,kRimSig,kRimRect,kRimRadius;
static NSHashTable<UIView *> *lemSurfaces;
static BOOL lemObserverInstalled;
static BOOL lemSyncing;

static void lemEnsureRegistry(void){
    if(!lemSurfaces)lemSurfaces=[NSHashTable weakObjectsHashTable];
    if(!lemObserverInstalled){
        lemObserverInstalled=YES;
        [NSNotificationCenter.defaultCenter addObserverForName:MSGPSettingsDidChangeNotification
            object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(NSNotification *n){ LEMRainbowSyncAll(); }];
    }
}
void LEMRainbowRemove(UIView *glass){
    if(!glass)return;
    CAGradientLayer *rim=objc_getAssociatedObject(glass,&kRim);
    [rim removeAllAnimations];[rim removeFromSuperlayer];
    objc_setAssociatedObject(glass,&kRim,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(glass,&kRimSig,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [lemSurfaces removeObject:glass];
}
static void lemDraw(UIView *glass,CGRect rect,CGFloat radius,BOOL force){
    if(!glass||!NSThread.isMainThread)return;
    lemEnsureRegistry();
    objc_setAssociatedObject(glass,&kRimRect,[NSValue valueWithCGRect:rect],OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(glass,&kRimRadius,@(radius),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [lemSurfaces addObject:glass];
    CAGradientLayer *rim=objc_getAssociatedObject(glass,&kRim);
    CGFloat strength=LEMRainbowValue(@"lem.rainbow.intensity");
    if(![MSGPPrefs.shared boolForKey:@"lem.rainbow.enabled"]||strength<=.001||CGRectIsEmpty(rect)){
        [rim removeAllAnimations];[rim removeFromSuperlayer];
        objc_setAssociatedObject(glass,&kRim,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(glass,&kRimSig,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    CGFloat speed=LEMRainbowValue(@"lem.rainbow.speed");
    BOOL full=[MSGPPrefs.shared boolForKey:@"lem.rainbow.full"];
    CGFloat transparency=LEMRainbowValue(@"lem.rainbow.transparency");
    if(!rim){
        rim=[CAGradientLayer layer];rim.name=@"LEM.Rainbow.Rim";
        rim.startPoint=CGPointMake(0,.15);rim.endPoint=CGPointMake(1,.85);
        rim.mask=[CAShapeLayer layer];rim.zPosition=100;
        objc_setAssociatedObject(glass,&kRim,rim,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSString *sig=LEMRainbowSignature();
    BOOL sigChanged=force||![sig isEqualToString:objc_getAssociatedObject(glass,&kRimSig)];
    [CATransaction begin];[CATransaction setDisableActions:YES];
    // UIVisualEffectView renders its backdrop above sublayers added directly
    // to its own layer, which hid the rim on bubbles/composer/header/tab bar
    // while the plain-UIView settings preview still showed it. The rim must
    // live in contentView, the only layer guaranteed above the backdrop.
    UIView *rimHost=[glass isKindOfClass:UIVisualEffectView.class]
        ? ((UIVisualEffectView *)glass).contentView : glass;
    if(rim.superlayer!=rimHost.layer)[rimHost.layer addSublayer:rim];
    rim.frame=rect;rim.opacity=(float)LEMRainbowRimOpacity();
    CGFloat width=LEMRainbowRimWidth();
    CGRect b=CGRectInset(rim.bounds,width*.5,width*.5);
    CAShapeLayer *mask=(CAShapeLayer *)rim.mask;mask.frame=rim.bounds;
    CGFloat r=MAX(0,MIN(radius-width*.5,MIN(b.size.width,b.size.height)*.5));
    mask.path=[UIBezierPath bezierPathWithRoundedRect:b cornerRadius:r].CGPath;
    mask.lineWidth=width;mask.strokeColor=UIColor.whiteColor.CGColor;
    mask.fillColor=[UIColor.whiteColor colorWithAlphaComponent:full?(1-transparency)*.38:0].CGColor;
    if(sigChanged){
        rim.colors=LEMRainbowColors(0);
        [rim removeAnimationForKey:@"LEM.Rainbow.Flow"];
        objc_setAssociatedObject(glass,&kRimSig,sig,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [CATransaction commit];
    if(speed<=.001||UIAccessibilityIsReduceMotionEnabled()){
        [rim removeAnimationForKey:@"LEM.Rainbow.Flow"];
        rim.colors=LEMRainbowColors(0);
        return;
    }
    CFTimeInterval duration=18.0-14.0*speed;
    CAAnimation *existing=[rim animationForKey:@"LEM.Rainbow.Flow"];
    if(existing&&!sigChanged&&fabs(existing.duration-duration)<.01)return;
    NSMutableArray *frames=[NSMutableArray array];
    NSUInteger stops=LEMRainbowPaletteColors().count;
    for(NSUInteger i=0;i<=stops;i++)[frames addObject:LEMRainbowColors(i)];
    CAKeyframeAnimation *flow=[CAKeyframeAnimation animationWithKeyPath:@"colors"];
    flow.values=frames;flow.duration=duration;flow.repeatCount=HUGE_VALF;
    flow.calculationMode=kCAAnimationLinear;
    // One shared epoch for every surface: phase is a pure function of the
    // media clock, so a rim created later lands on the same colour step as
    // rims created earlier (search bar == tab bar == bubbles).
    CFTimeInterval now=CACurrentMediaTime();
    CFTimeInterval epoch=now-fmod(now,duration);
    flow.beginTime=[rim convertTime:epoch fromLayer:nil];
    flow.fillMode=kCAFillModeBackwards;
    [rim addAnimation:flow forKey:@"LEM.Rainbow.Flow"];
}
void LEMRainbowApplyRect(UIView *glass,CGRect rect,CGFloat radius){
    lemDraw(glass,rect,radius,NO);
}
void LEMRainbowApply(UIView *glass,CGFloat radius){
    if(!glass)return;
    lemDraw(glass,glass.bounds,radius,NO);
}
void LEMRainbowSyncAll(void){
    if(!NSThread.isMainThread||lemSyncing)return;
    lemEnsureRegistry();
    lemSyncing=YES;
    NSArray<UIView *> *surfaces=lemSurfaces.allObjects;
    NSUInteger drawn=0;
    for(UIView *glass in surfaces){
        NSValue *rectValue=objc_getAssociatedObject(glass,&kRimRect);
        NSNumber *radiusValue=objc_getAssociatedObject(glass,&kRimRadius);
        CGRect rect=rectValue?rectValue.CGRectValue:glass.bounds;
        // Full-bounds surfaces follow their current bounds; capsule-rect
        // surfaces (search) keep their stored rect until their owner redraws.
        if(CGRectEqualToRect(rect,glass.bounds)||CGRectIsEmpty(rect))rect=glass.bounds;
        if(CGRectIsEmpty(rect))continue;
        lemDraw(glass,rect,radiusValue?radiusValue.doubleValue:rect.size.height*.5,YES);
        drawn++;
    }
    lemSyncing=NO;
    MSGPDiag(@"glass",@"sync preset=%@ enabled=%d surfaces=%lu",
        [MSGPPrefs.shared stringForKey:@"lem.rainbow.preset"]?:@"rainbow",
        [MSGPPrefs.shared boolForKey:@"lem.rainbow.enabled"],(unsigned long)drawn);
}
