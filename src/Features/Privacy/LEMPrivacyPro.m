#import <UIKit/UIKit.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdint.h>
#import "MSGPPrefs.h"
#import "MSGPlus.h"
static char kShield,kContext,kIndividualGesture;
static NSMutableSet<NSString *> *activeGlass;
static BOOL privacyReady;
static NSUserDefaults *D(void){return [NSUserDefaults standardUserDefaults];}
static NSString *const PL=@"lem.beta8.perChatLocks";
static BOOL installIMP(Class c,SEL sel,IMP imp,Method m){
 if(!c||!m||!imp)return NO;
 if(!class_addMethod(c,sel,imp,method_getTypeEncoding(m)))class_replaceMethod(c,sel,imp,method_getTypeEncoding(m));
 return YES;
}
static BOOL LEMSignature(id object, SEL selector, unsigned argc, char ret, const char *args) {
    if (!object || ![object respondsToSelector:selector]) return NO;
    Method method = class_getInstanceMethod(object_getClass(object), selector);
    if (!method || method_getNumberOfArguments(method) != argc + 2) return NO;
    char type[32] = {0};
    method_getReturnType(method, type, sizeof(type));
    if (type[0] != ret) return NO;
    for (unsigned i = 0; i < argc; i++) {
        method_getArgumentType(method, i+2, type, sizeof(type));
        if (type[0] != args[i]) return NO;
    }
    return YES;
}
static id LEMGet(id o, NSString *key) {
    SEL s = NSSelectorFromString(key);
    return LEMSignature(o,s,0,'@',"") ? ((id(*)(id,SEL))objc_msgSend)(o,s) : nil;
}
static BOOL LEMBool(id o, NSString *key, BOOL fallback) {
    SEL s=NSSelectorFromString(key);
    return LEMSignature(o,s,0,'B',"") ? ((BOOL(*)(id,SEL))objc_msgSend)(o,s) : fallback;
}
static int64_t LEMInt64(id o, NSString *key, int64_t fallback) {
    SEL s=NSSelectorFromString(key);
    return LEMSignature(o,s,0,'q',"") ? ((int64_t(*)(id,SEL))objc_msgSend)(o,s) : fallback;
}
static NSString *LEMID(id o) {
    NSString *s=[o isKindOfClass:NSString.class] ? o : ([o isKindOfClass:NSNumber.class] ? [o stringValue] : nil);
    if (!s.length || s.length>25 || [s isEqualToString:@"0"]) return nil;
    if ([s rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) return nil;
    return s;
}

static BOOL exactMethod(Method m,unsigned argc,char ret,const char *args){
 if(!m||method_getNumberOfArguments(m)!=argc+2)return NO;
 char type[32]={0};method_getReturnType(m,type,sizeof(type));if(type[0]!=ret)return NO;
 for(unsigned i=0;i<argc;i++){method_getArgumentType(m,i+2,type,sizeof(type));if(type[0]!=args[i])return NO;}
 return YES;
}
static NSString *numericGetter(id o,NSString *key){
 NSString *value=LEMID(LEMGet(o,key));if(value)return value;
 SEL sel=NSSelectorFromString(key);if(LEMSignature(o,sel,0,'q',"")){int64_t v=LEMInt64(o,key,0);if(v>0)return [NSString stringWithFormat:@"%lld",(long long)v];}
 if(LEMSignature(o,sel,0,'Q',"")){uint64_t v=((uint64_t(*)(id,SEL))objc_msgSend)(o,sel);if(v>0)return [NSString stringWithFormat:@"%llu",(unsigned long long)v];}return nil;
}

static NSInteger lockMailboxType(id o){
 SEL sel=NSSelectorFromString(@"mailboxType");
 if(LEMSignature(o,sel,0,'i',""))return ((int(*)(id,SEL))objc_msgSend)(o,sel);
 if(LEMSignature(o,sel,0,'I',""))return ((unsigned int(*)(id,SEL))objc_msgSend)(o,sel);
 if(LEMSignature(o,sel,0,'q',"")){int64_t n=((int64_t(*)(id,SEL))objc_msgSend)(o,sel);return n>=0&&n<=INT32_MAX?(NSInteger)n:-1;}
 if(LEMSignature(o,sel,0,'Q',"")){uint64_t n=((uint64_t(*)(id,SEL))objc_msgSend)(o,sel);return n<=INT32_MAX?(NSInteger)n:-1;}
 id v=LEMGet(o,@"mailboxType");if([v isKindOfClass:NSNumber.class]){long long n=[v longLongValue];if(n>=0&&n<=INT32_MAX)return (NSInteger)n;}return -1;
}
// Only the persisted threads-table key is the identity used in the saved lock list.
// The other query keys can describe an optimistic or cutover thread.
static NSString *individualIdentity(UIViewController *vc){
 @try{
 if(!vc)return nil;
 id query=LEMGet(vc,@"threadQueryKey");
 if(![query isKindOfClass:NSClassFromString(@"LSThreadQueryKey")])return nil;
 NSString *account=numericGetter(vc,@"longPressManagerViewerId");
 NSString *key=numericGetter(query,@"threadKeyOfThreadsTable");
 NSInteger box=lockMailboxType(query);
 if(!account||box<0){[activeGlass addObject:!account?@"lock:missingAccount":@"lock:missingMailbox"];return nil;}
 if(!key){
 // A persisted model is an alternative only when it agrees with the controller.
 id model=LEMGet(vc,@"threadModel");
 NSString *modelKey=[model isKindOfClass:NSClassFromString(@"MBQThreadModelModel")]?numericGetter(model,@"threadKey"):nil;
 NSString *controller=numericGetter(vc,@"longPressManagerThreadKey");
 if(!LEMBool(vc,@"isOptimisticThread",YES)&&modelKey&&[modelKey isEqual:controller]&&lockMailboxType(model)==box)key=modelKey;
 }
 if(!key&&!LEMBool(vc,@"isOptimisticThread",YES)){
 // Require two independent persisted signals; do not use a client PK or a display name.
 NSString *controller=numericGetter(vc,@"longPressManagerThreadKey");
 NSString *queryKey=numericGetter(query,@"threadKey");
 NSString *client=numericGetter(query,@"clientThreadPK");
 if(controller&&[controller isEqual:queryKey]&&(!client||![client isEqual:controller])){
 id model=LEMGet(vc,@"threadModel");
 if([model isKindOfClass:NSClassFromString(@"MBQThreadModelModel")]&&[numericGetter(model,@"threadKey") isEqual:controller]&&lockMailboxType(model)==box)key=controller;
 }
 }
 if(!key){[activeGlass addObject:@"lock:missingPersistedKey"];return nil;}
 [activeGlass addObject:@"lock:verifiedThreadKey"];
 return [NSString stringWithFormat:@"%@:%ld:%@",account,(long)box,key];
 }@catch(NSException *e){return nil;}
}
NSString *LEMVerifiedChatIdentity(UIViewController *vc){return individualIdentity(vc);}
extern void LEMChatWallpaperAttach(UIViewController *vc);
extern void LEMChatWallpaperApply(UIViewController *vc);
extern void LEMChatWallpaperRestore(UIViewController *vc);
extern void LEMChatHeaderApply(UIViewController *vc);
extern void LEMChatHeaderRestore(UIViewController *vc);
extern void LEMChatDebugApply(UIViewController *vc);
extern void LEMChatDebugRestore(UIViewController *vc);
static NSArray *individualLocks(void){return [D() arrayForKey:PL]?:@[];}
static BOOL lockCandidateMatches(NSArray *locks,NSString *account,NSInteger box,id query,UIViewController *vc){
 NSMutableArray *keys=[NSMutableArray new];
 for(NSString *selector in @[@"threadKeyOfThreadsTable",@"threadKey",@"threadKeyOrClientThreadPK",@"clientThreadPK"]){
 NSString *k=numericGetter(query,selector);if(k)[keys addObject:k];
 }
 NSString *controller=numericGetter(vc,@"longPressManagerThreadKey");if(controller)[keys addObject:controller];
 for(NSString *k in keys)if([locks containsObject:[NSString stringWithFormat:@"%@:%ld:%@",account,(long)box,k]])return YES;
 return NO;
}
static NSString *lastLockDecision=@"Chưa mở chat";
static NSInteger lockDecision(NSInteger state,NSString *why){lastLockDecision=why;return state;}
static NSInteger chatLockState(UIViewController *vc){
 // Lite: global locking deliberately disabled.
 NSArray *locks=individualLocks();if(!locks.count)return lockDecision(0,@"Danh sách khóa trống");
 NSString *key=individualIdentity(vc);
 if(key)return [locks containsObject:key]?lockDecision(2,@"ID có trong danh sách khóa"):lockDecision(0,@"ID không nằm trong danh sách khóa");
 @try{
 NSString *account=numericGetter(vc,@"longPressManagerViewerId");
 id q=LEMGet(vc,@"threadQueryKey");
 if(account){
 NSString *prefix=[account stringByAppendingString:@":"];BOOL scoped=NO;
 for(id value in locks){if([value isKindOfClass:NSString.class]&&[value hasPrefix:prefix]){scoped=YES;break;}}
 if(!scoped)return lockDecision(0,@"Tài khoản không có khóa riêng");
 }
 if(account&&[q isKindOfClass:NSClassFromString(@"LSThreadQueryKey")]){
 NSInteger box=lockMailboxType(q);
 if(box>=0){
 NSString *scope=[NSString stringWithFormat:@"%@:%ld:",account,(long)box];BOOL mailboxHasLock=NO;
 for(id value in locks)if([value isKindOfClass:NSString.class]&&[value hasPrefix:scope]){mailboxHasLock=YES;break;}
 if(!mailboxHasLock)return lockDecision(0,@"Hộp thư không có khóa riêng");
 }
 int64_t persisted=LEMInt64(q,@"threadKeyOfThreadsTable",INT64_MIN);
 int64_t client=LEMInt64(q,@"clientThreadPK",INT64_MIN);
 id model=LEMGet(vc,@"threadModel");
 BOOL modelKnown=LEMSignature(vc,NSSelectorFromString(@"threadModel"),0,'@',"");
 if(box>=0&&persisted==0&&modelKnown&&!model&&
 (LEMBool(vc,@"isOptimisticThread",NO)||client>0)&&!lockCandidateMatches(locks,account,box,q,vc)){
 return lockDecision(0,@"Chat mới chưa có khóa bảng dữ liệu");
 }
 }
 }@catch(NSException *e){}
 return lockDecision(1,@"ID chưa rõ • chỉ mở bằng xác thực thủ công");
}

static char kLockPending,kLockVisit,kLockAuthed;
static void changeIndividual(id owner,SEL cmd,UILongPressGestureRecognizer *g){
 if(g.state!=UIGestureRecognizerStateBegan||![MSGPPrefs.shared boolForKey:@"lem.privacy.chatGesture"])return;
 UIViewController *vc=owner;if(!vc.view.window||vc.presentedViewController||objc_getAssociatedObject(vc,&kShield))return;
 NSString *key=individualIdentity(vc);
 if(!key){UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Chưa xác minh được chat" message:@"Không khóa theo tên để tránh nhầm người. Gửi LEM Plus tương thích trong LEM Mod." preferredStyle:UIAlertControllerStyleAlert];[a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];[vc presentViewController:a animated:YES completion:nil];return;}
 BOOL locked=[individualLocks() containsObject:key];
 UIAlertController *a=[UIAlertController alertControllerWithTitle:locked?@"Bỏ khóa cuộc chat này?":@"Khóa cuộc chat này?" message:@"Face ID cục bộ thử nghiệm, chỉ áp dụng màn hình chat. Không che thông báo hoặc thiết bị khác." preferredStyle:UIAlertControllerStyleAlert];
 __weak UIViewController *w=vc;
 [a addAction:[UIAlertAction actionWithTitle:@"Xác nhận Face ID" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){
 LAContext *ctx=[LAContext new];if(![ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:nil]||ctx.biometryType!=LABiometryTypeFaceID)return;
 [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics localizedReason:@"Thay đổi khóa riêng cuộc trò chuyện" reply:^(BOOL ok,NSError *error){dispatch_async(dispatch_get_main_queue(),^{UIViewController *v=w;if(!ok||!v.view.window||![[individualIdentity(v) copy] isEqual:key])return;
 NSMutableArray *m=[individualLocks() mutableCopy];if(locked)[m removeObject:key];else if(![m containsObject:key])[m addObject:key];[D() setObject:m forKey:PL];UIAlertController *done=[UIAlertController alertControllerWithTitle:locked?@"Đã bỏ khóa":@"Đã bật khóa chat" message:locked?@"Đã xóa khóa của chat này và tắt chế độ khóa toàn bộ.":@"Chỉ chat này được thêm vào danh sách khóa. Chế độ khóa toàn bộ đã tắt." preferredStyle:UIAlertControllerStyleAlert];[done addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];if(!v.presentedViewController)[v presentViewController:done animated:YES completion:nil];});}];
 }]];
 [a addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];[vc presentViewController:a animated:YES completion:nil];
}
static void attachIndividual(UIViewController *vc){
 if(!vc.isViewLoaded)return;
 UIGestureRecognizer *existing=objc_getAssociatedObject(vc,&kIndividualGesture);if(existing){existing.enabled=[MSGPPrefs.shared boolForKey:@"lem.privacy.chatGesture"];return;}
 UILongPressGestureRecognizer *g=[[UILongPressGestureRecognizer alloc]initWithTarget:vc action:NSSelectorFromString(@"lemIndividualLock:")];g.numberOfTouchesRequired=2;g.minimumPressDuration=.85;g.cancelsTouchesInView=NO;g.enabled=[MSGPPrefs.shared boolForKey:@"lem.privacy.chatGesture"];[vc.view addGestureRecognizer:g];objc_setAssociatedObject(vc,&kIndividualGesture,g,1);
}
void LEMResetPrivacyLocks(UIViewController *vc){
 UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Xóa các khóa riêng?" message:@"Cần xác thực Face ID để xóa danh sách khóa riêng." preferredStyle:UIAlertControllerStyleAlert];
 [a addAction:[UIAlertAction actionWithTitle:@"Xác thực và xóa" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){LAContext *ctx=[LAContext new];if(![ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:nil]||ctx.biometryType!=LABiometryTypeFaceID)return;[ctx evaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics localizedReason:@"Xóa các khóa chat riêng" reply:^(BOOL ok,NSError *e){if(ok)dispatch_async(dispatch_get_main_queue(),^{[D() setObject:@[] forKey:PL];});}];}]];
 [a addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];[vc presentViewController:a animated:YES completion:nil];
}



static void auth(UIViewController *vc);
static void cover(UIViewController *vc);
static void authenticate(UIViewController *vc,BOOL manual);
static void retry(id vc,SEL s,id sender){cover(vc);authenticate(vc,YES);}
static NSString *lockSessionKey(UIViewController *vc){
 return individualIdentity(vc);
}
static void cover(UIViewController *vc){
 if(!vc.isViewLoaded)return;
 NSInteger state=chatLockState(vc);
 NSString *sessionKey=lockSessionKey(vc);
 NSString *passed=objc_getAssociatedObject(vc,&kLockAuthed);
 if(state==0||(state==2&&sessionKey&&[sessionKey isEqual:passed])){
 [objc_getAssociatedObject(vc,&kShield) removeFromSuperview];objc_setAssociatedObject(vc,&kShield,nil,1);objc_setAssociatedObject(vc,&kLockPending,nil,1);return;
 }
 UIView *v=vc.view;UIView *shield=objc_getAssociatedObject(vc,&kShield);
 if(!shield){
 shield=[[UIView alloc]initWithFrame:v.bounds];shield.backgroundColor=UIColor.systemBackgroundColor;shield.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;shield.accessibilityViewIsModal=YES;
 UIButton *button=[UIButton buttonWithType:UIButtonTypeSystem];button.tag=94221;button.titleLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];button.titleLabel.numberOfLines=0;button.titleLabel.textAlignment=NSTextAlignmentCenter;[button addTarget:vc action:NSSelectorFromString(@"lemRetryFaceID:") forControlEvents:UIControlEventTouchUpInside];button.translatesAutoresizingMaskIntoConstraints=NO;[shield addSubview:button];[NSLayoutConstraint activateConstraints:@[[button.centerXAnchor constraintEqualToAnchor:shield.centerXAnchor],[button.centerYAnchor constraintEqualToAnchor:shield.centerYAnchor],[button.leadingAnchor constraintGreaterThanOrEqualToAnchor:shield.leadingAnchor constant:20],[button.trailingAnchor constraintLessThanOrEqualToAnchor:shield.trailingAnchor constant:-20]]];
 objc_setAssociatedObject(vc,&kShield,shield,1);
 }
 UIButton *button=(UIButton *)[shield viewWithTag:94221];
 [button setTitle:state==1?@"Đang xác minh ID chat • chạm thử lại":@"Mở khóa bằng Face ID" forState:UIControlStateNormal];
 objc_setAssociatedObject(vc,&kLockPending,state==1?@YES:nil,1);
 if(shield.superview!=v)[v addSubview:shield];else [v bringSubviewToFront:shield];
}
static void authenticate(UIViewController *vc,BOOL manual){
 NSInteger state=chatLockState(vc);
 if(state==0||(!manual&&state==1)||!objc_getAssociatedObject(vc,&kShield)||objc_getAssociatedObject(vc,&kContext))return;
 NSString *identity=[lockSessionKey(vc) copy];
 if(!identity){
 // No stable query at all: no biometric grant can safely be tied to this chat.
 UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Chat chưa tải xong" message:@"Quay lại danh sách chat rồi mở lại. Chưa có khóa dữ liệu để xác minh." preferredStyle:UIAlertControllerStyleAlert];[a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];if(manual&&!vc.presentedViewController)[vc presentViewController:a animated:YES completion:nil];return;
 }
 LAContext *ctx=[LAContext new];NSError *err=nil;
 if(![ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:&err]||ctx.biometryType!=LABiometryTypeFaceID)return;
 NSNumber *visit=objc_getAssociatedObject(vc,&kLockVisit);if(!visit)return;
 objc_setAssociatedObject(vc,&kContext,ctx,1);__weak UIViewController *w=vc;
 [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics localizedReason:@"Mở màn hình trò chuyện" reply:^(BOOL ok,NSError *error){dispatch_async(dispatch_get_main_queue(),^{UIViewController *strong=w;if(!strong)return;
 if(objc_getAssociatedObject(strong,&kContext)!=ctx)return;objc_setAssociatedObject(strong,&kContext,nil,1);
 if(!ok||!strong.viewIfLoaded.window||![visit isEqual:objc_getAssociatedObject(strong,&kLockVisit)])return;
 NSString *current=lockSessionKey(strong);
 if(identity&&[identity isEqual:current])objc_setAssociatedObject(strong,&kLockAuthed,identity,1);

 cover(strong);
 });}];
}
static void auth(UIViewController *vc){authenticate(vc,NO);}
static void lockRefreshPending(UIViewController *vc,NSNumber *visit,NSUInteger left){
 if(!left||!vc.viewIfLoaded.window||![visit isEqual:objc_getAssociatedObject(vc,&kLockVisit)]||!objc_getAssociatedObject(vc,&kLockPending))return;
 cover(vc);if(!objc_getAssociatedObject(vc,&kLockPending)){auth(vc);return;}
 __weak UIViewController *w=vc;
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,250*NSEC_PER_MSEC),dispatch_get_main_queue(),^{lockRefreshPending(w,visit,left-1);});
}
static void lockResetVisit(UIViewController *vc){
 LAContext *ctx=objc_getAssociatedObject(vc,&kContext);objc_setAssociatedObject(vc,&kContext,nil,1);[ctx invalidate];
 NSUInteger n=[objc_getAssociatedObject(vc,&kLockVisit) unsignedIntegerValue]+1;
 objc_setAssociatedObject(vc,&kLockVisit,@(n),1);objc_setAssociatedObject(vc,&kLockAuthed,nil,1);
}
static BOOL chatHook(const char *name){
 Class c=objc_getClass(name);if(!c||![c isSubclassOfClass:UIViewController.class])return NO;
 class_addMethod(c,NSSelectorFromString(@"lemRetryFaceID:"),(IMP)retry,"v@:@");class_addMethod(c,NSSelectorFromString(@"lemIndividualLock:"),(IMP)changeIndividual,"v@:@");
 SEL disappear=@selector(viewWillDisappear:);Method dm=class_getInstanceMethod(c,disappear);if(dm){IMP old=method_getImplementation(dm);installIMP(c,disappear,imp_implementationWithBlock(^(UIViewController *vc,BOOL animated){
 BOOL leaving=vc.isMovingFromParentViewController||vc.isBeingDismissed||vc.navigationController.isBeingDismissed||(vc.navigationController&&vc.navigationController.topViewController!=vc);
 LEMChatHeaderRestore(vc);LEMChatDebugRestore(vc);
 if(leaving){lockResetVisit(vc);LEMChatWallpaperRestore(vc);}
 ((void(*)(id,SEL,BOOL))old)(vc,disappear,animated);
 }),dm);}
 SEL setThread=NSSelectorFromString(@"_setThreadWithQueryKey:dataSource:");Method qm=class_getInstanceMethod(c,setThread);
 if(exactMethod(qm,2,'v',"@@")){
 IMP old=method_getImplementation(qm);
 installIMP(c,setThread,imp_implementationWithBlock(^(UIViewController *vc,id key,id source){
 NSString *before=[individualIdentity(vc) copy];id prior=LEMGet(vc,@"threadQueryKey");
 ((void(*)(id,SEL,id,id))old)(vc,setThread,key,source);
 NSString *after=individualIdentity(vc);id current=LEMGet(vc,@"threadQueryKey");
 BOOL same=before&&after&&[before isEqual:after];
 if(!same&&(before||after||prior!=current))lockResetVisit(vc);
 if(!objc_getAssociatedObject(vc,&kLockVisit))lockResetVisit(vc);
 if(vc.viewIfLoaded.window){LEMChatWallpaperApply(vc);cover(vc);if(!objc_getAssociatedObject(vc,&kShield))LEMChatDebugApply(vc);else LEMChatDebugRestore(vc);auth(vc);lockRefreshPending(vc,objc_getAssociatedObject(vc,&kLockVisit),32);}
 }),qm);
 }
 SEL layout=@selector(viewDidLayoutSubviews);Method lm=class_getInstanceMethod(c,layout);if(lm){IMP oldLayout=method_getImplementation(lm);installIMP(c,layout,imp_implementationWithBlock(^(UIViewController *vc){((void(*)(id,SEL))oldLayout)(vc,layout);if(vc.viewIfLoaded.window){LEMChatWallpaperApply(vc);LEMChatHeaderApply(vc);if(!objc_getAssociatedObject(vc,&kShield))LEMChatDebugApply(vc);else LEMChatDebugRestore(vc);}}),lm);}
 SEL before=@selector(viewWillAppear:),after=@selector(viewDidAppear:);
 Method m=class_getInstanceMethod(c,before),n=class_getInstanceMethod(c,after);if(!m||!n)return NO;
 IMP prev=method_getImplementation(m),next=method_getImplementation(n);
 installIMP(c,before,imp_implementationWithBlock(^(UIViewController *vc,BOOL animated){
 if(!objc_getAssociatedObject(vc,&kLockVisit)||vc.isMovingToParentViewController)lockResetVisit(vc);
 ((void(*)(id,SEL,BOOL))prev)(vc,before,animated);cover(vc);}),m);
 return installIMP(c,after,imp_implementationWithBlock(^(UIViewController *vc,BOOL animated){((void(*)(id,SEL,BOOL))next)(vc,after,animated);attachIndividual(vc);LEMChatWallpaperAttach(vc);LEMChatWallpaperApply(vc);LEMChatHeaderApply(vc);cover(vc);if(!objc_getAssociatedObject(vc,&kShield))LEMChatDebugApply(vc);else LEMChatDebugRestore(vc);auth(vc);lockRefreshPending(vc,objc_getAssociatedObject(vc,&kLockVisit),32);}),n);
}

static NSMapTable<UIWindow *,UIView *> *snapshotCovers;
static void snapshotRemove(void){
    for(UIView *v in snapshotCovers.objectEnumerator)[v removeFromSuperview];
    [snapshotCovers removeAllObjects];
}
static void snapshotCover(void){
    if(![MSGPPrefs.shared boolForKey:@"lem.privacy.snapshot"])return;
    for(UIScene *s in UIApplication.sharedApplication.connectedScenes){
        if(![s isKindOfClass:UIWindowScene.class])continue;
        for(UIWindow *w in ((UIWindowScene *)s).windows){
            if(w.hidden||w.windowLevel!=UIWindowLevelNormal||[snapshotCovers objectForKey:w])continue;
            UIView *v=[[UIView alloc]initWithFrame:w.bounds];v.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;v.backgroundColor=UIColor.systemBackgroundColor;
            UILabel *label=[[UILabel alloc]initWithFrame:v.bounds];label.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;label.text=@"Messenger • Riêng tư";label.textAlignment=NSTextAlignmentCenter;label.font=[UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];label.textColor=UIColor.secondaryLabelColor;[v addSubview:label];
            [w addSubview:v];[snapshotCovers setObject:v forKey:w];
        }
    }
}
NSString *LEMPrivacyReport(void){
 return [NSString stringWithFormat:@"Privacy Pro: chat hook %@ | locks %lu | %@ | snapshot %@",privacyReady?@"YES":@"NO",(unsigned long)individualLocks().count,lastLockDecision,[MSGPPrefs.shared boolForKey:@"lem.privacy.snapshot"]?@"ON":@"OFF"];
}
static void privacyInstall(void){
 if(privacyReady)return;
 privacyReady=chatHook("MSGThreadViewController");if(!privacyReady)privacyReady=chatHook("HCHKitChatScreen.HCHKitChatViewController");
}
__attribute__((constructor)) static void LEMPrivacyBoot(void){ if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.facebook.Messenger"]) return; /* app-only: never run in appex/widget */

 dispatch_async(dispatch_get_main_queue(),^{
    activeGlass=[NSMutableSet new];snapshotCovers=[NSMapTable weakToStrongObjectsMapTable];
    privacyInstall();
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){snapshotRemove();privacyInstall();}];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){snapshotCover();}];
    for(NSNumber *delay in @[@2,@8,@20])dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay.doubleValue*NSEC_PER_SEC)),dispatch_get_main_queue(),^{privacyInstall();});
 });
}
