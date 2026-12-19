#import <UIKit/UIKit.h>
#import "LEMStartupGuard.h"
#import <objc/runtime.h>
#import "MSGPPrefs.h"
#import "MSGPlus.h"

static NSString *const PS=@"lem.clean.suggestions",*const ST=@"lem.clean.storyTray",*const NT=@"lem.clean.notes";
static NSMutableSet<NSString *> *installed;
static NSHashTable<UIView *> *hiddenViews;
static char kCleanState;
static NSUInteger suggestionHooks=0;
static void installSuggestions(void){
    const char *classes[]={"MSGPeopleYouMayKnowInboxEligibility","MSGThreadListPeopleYouMayKnow.MSGThreadListPeopleYouMayKnowController","MSGThreadListPeopleYouMayKnowController","MSGPeopleYouMayKnowInboxUnitProvider_MSGInboxUnitViewRenderer","MSGPeopleYouMayKnowUtils"};
    const char *selectors[]={"shouldShowPeopleYouMayKnow","shouldShowThreadlistEndPYMK"};
    for(NSUInteger i=0;i<sizeof(classes)/sizeof(classes[0]);i++){
        Class c=objc_getClass(classes[i]);if(!c)continue;
        for(NSUInteger j=0;j<sizeof(selectors)/sizeof(selectors[0]);j++){
            SEL sel=sel_registerName(selectors[j]);Method m=class_getInstanceMethod(c,sel);
            NSString *key=[NSString stringWithFormat:@"%@.%@",NSStringFromClass(c),NSStringFromSelector(sel)];
            if(!m||[installed containsObject:key]||method_getNumberOfArguments(m)!=2)continue;
            char type[8]={0};method_getReturnType(m,type,sizeof(type));if(type[0]!='B'&&type[0]!='c')continue;
            IMP original=method_getImplementation(m);
            IMP replacement=imp_implementationWithBlock(^BOOL(id object){
                if([MSGPPrefs.shared boolForKey:PS])return NO;
                return ((BOOL(*)(id,SEL))original)(object,sel);
            });
            if(!class_addMethod(c,sel,replacement,method_getTypeEncoding(m)))class_replaceMethod(c,sel,replacement,method_getTypeEncoding(m));
            [installed addObject:key];suggestionHooks++;
        }
    }
}
static NSString *cleanKey(UIView *v){
    NSString *n=NSStringFromClass(v.class);
    if([n isEqualToString:@"MSGInboxTrayUnit.MSGInboxTrayCollectionView"]||[n isEqualToString:@"MSGInboxTrayCollectionView"])return ST;
    if([n hasSuffix:@"InboxTrayNoteBubbleView"]||[n hasSuffix:@"InboxTraySelfNoteBubbleView"]||[n hasSuffix:@"InboxTrayNoteTextView"])return NT;
    return nil;
}
static void restoreClean(UIView *v){
    NSArray *old=objc_getAssociatedObject(v,&kCleanState);if(!old)return;
    if(v.alpha<.001)v.alpha=[old[0] doubleValue];
    if(!v.userInteractionEnabled)v.userInteractionEnabled=[old[1] boolValue];
    objc_setAssociatedObject(v,&kCleanState,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void scan(UIView *v,NSUInteger depth,NSUInteger *budget){
    if(!v||!*budget||depth>26||v.hidden)return;(*budget)--;
    NSString *key=cleanKey(v);
    if(key){
        if([MSGPPrefs.shared boolForKey:key]){
            if(!objc_getAssociatedObject(v,&kCleanState)){
                objc_setAssociatedObject(v,&kCleanState,@[@(v.alpha),@(v.userInteractionEnabled)],OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                [hiddenViews addObject:v];
            }
            if(v.alpha>0)v.alpha=0;if(v.userInteractionEnabled)v.userInteractionEnabled=NO;
            return;
        }
        restoreClean(v);
    }
    if(v.alpha<.01||[v isKindOfClass:UIVisualEffectView.class])return;
    for(UIView *c in v.subviews)scan(c,depth+1,budget);
}
static void cleanRefresh(void){
    for(UIView *v in hiddenViews.allObjects){
        NSString *key=cleanKey(v);
        if(!key||![MSGPPrefs.shared boolForKey:key]){restoreClean(v);[hiddenViews removeObject:v];}
    }
    if(![MSGPPrefs.shared boolForKey:ST]&&![MSGPPrefs.shared boolForKey:NT])return;
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes){
        if(![scene isKindOfClass:UIWindowScene.class]||scene.activationState!=UISceneActivationStateForegroundActive)continue;
        for(UIWindow *w in ((UIWindowScene *)scene).windows){
            if(w.hidden||w.windowLevel!=UIWindowLevelNormal)continue;
            NSUInteger budget=4500;scan(w,0,&budget);
        }
    }
}
NSString *LEMCleanReport(void){
    return [NSString stringWithFormat:@"Clean: suggestions %@ | hooks %lu | Story %@ | Notes %@ | hidden %lu",[MSGPPrefs.shared boolForKey:PS]?@"ON":@"OFF",(unsigned long)suggestionHooks,[MSGPPrefs.shared boolForKey:ST]?@"ON":@"OFF",[MSGPPrefs.shared boolForKey:NT]?@"ON":@"OFF",(unsigned long)hiddenViews.count];
}
__attribute__((constructor)) static void LEMCleanBoot(void){ if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.facebook.Messenger"]) return; /* app-only: never run in appex/widget */

    dispatch_async(dispatch_get_main_queue(),^{
        installed=[NSMutableSet new];hiddenViews=[NSHashTable weakObjectsHashTable];installSuggestions();
        for(NSNumber *delay in @[@2,@8,@20])dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay.doubleValue*NSEC_PER_SEC)),dispatch_get_main_queue(),^{installSuggestions();});
        [NSNotificationCenter.defaultCenter addObserverForName:MSGPSettingsDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){cleanRefresh();}];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){installSuggestions();cleanRefresh();}];
        NSTimer *timer=[NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t){if(LEMStartupIsReady())cleanRefresh();}];[NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    });
}
