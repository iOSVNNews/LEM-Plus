#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>
#import "MSGPPrefs.h"
#import "MSGPlus.h"
#import "MSGPTrace.h"

// Auto-reply (LEM): concept ported from HushMessenger (SysAdminDoc, GPL-3.0):
// up to 20 keyword rules (whole-word, case-insensitive; empty keywords match
// any message), per-chat cooldown, group chats opt-in, disappearing chats
// skipped, duplicate deliveries answered once, pending replies dropped when
// disabled or rules edited. Reimplemented originally in Objective-C for iOS;
// no Android code copied. iOS limit: Messenger must be foreground (suspended
// apps cannot send; queued replies run on reopen only if still fresh).
// replies once per chat per cooldown to a new incoming
// ordinary text message, after a delay, by filling the thread composer and
// tapping its send button. Works anywhere in the app: if the thread is not
// open it navigates to it (deep link, inbox-row tap fallback), sends, and
// taps Back to return. Never overwrites a draft, never replies to
// own/admin/ephemeral/attachment messages.
static NSString *const EnabledKey=@"lem.autoreply.enabled";
static NSString *const TextKey=@"lem.autoreply.text";
static NSString *const DelayKey=@"lem.autoreply.delay";
static NSString *const CooldownKey=@"lem.autoreply.cooldown";
static NSString *const RulesKey=@"lem.autoreply.rules";
static NSString *const GroupsKey=@"lem.autoreply.groups";
static NSString *const ContactKey=@"lem.autoreply.contactRules";
static NSString *const SchedKey=@"lem.autoreply.scheduleEnabled";
static NSString *const StartKey=@"lem.autoreply.startHour";
static NSString *const EndKey=@"lem.autoreply.endHour";
static NSString *const RandDelayKey=@"lem.autoreply.randomDelay";
static NSString *const AwayKey=@"lem.autoreply.onlyAway";
static NSString *const ScanKey=@"lem.autoreply.scanInbox";
static NSString *const OnlySelectedKey=@"lem.autoreply.onlySelected";
static NSString *const AllowKey=@"lem.autoreply.allowList";
static NSString *const BlockKey=@"lem.autoreply.blockList";
static NSString *const ScanCapKey=@"lem.autoreply.scanCap";
static NSString *const MaxUnreadKey=@"lem.autoreply.maxUnread";
static NSString *const PickKey=@"lem.autoreply.pick"; // Hush: "first" | "turns"
static NSString *const LEMAutoReplyMark=@"\u2063"; // Hush invisible mark: never answer another auto reply
static NSUInteger pendingCount; static NSUInteger generation;
static NSMutableDictionary<NSString *,NSNumber *> *seenMessages; // mid -> first-seen uptime (expires, repeats allowed later)
static NSMutableDictionary<NSNumber *,NSNumber *> *lastReplyAt;
static NSMutableDictionary<NSString *,NSNumber *> *turnTaken; // thread -> last rule index (Take turns)
static NSMutableDictionary<NSString *,NSMutableArray<NSNumber *> *> *sentTimes; // loop guard burst cap
static NSMutableDictionary<NSString *,NSArray *> *lastAnswered; // thread -> [folded body, uptime]
static NSTimeInterval armedAt;
static BOOL hookInstalled;
static _Thread_local BOOL readingText;


// Call guard: never walk the view tree, navigate, or send auto-replies while
// Messenger's call UI is presented; RTC setup owns the main thread then.
static BOOL callUIActive(void){
    @try{
        for(UIScene *scene in UIApplication.sharedApplication.connectedScenes){
            if(![scene isKindOfClass:UIWindowScene.class])continue;
            for(UIWindow *window in [(UIWindowScene *)scene windows]){
                UIViewController *vc=window.rootViewController;
                while(vc.presentedViewController)vc=vc.presentedViewController;
                NSString *name=NSStringFromClass(vc.class);
                if([name containsString:@"RTC"]||[name containsString:@"CallViewController"]||[name containsString:@"CallingViewController"])return YES;
            }
        }
    }@catch(__unused NSException *e){}
    return NO;
}
static BOOL typeIs(const char *t,char e){if(!t)return NO;while(*t&&strchr("rnNoORV",*t))t++;return *t==e;}
static BOOL getterOK(Class c,NSString *n,char kind){
    Method m=class_getInstanceMethod(c,NSSelectorFromString(n));
    if(!m||method_getNumberOfArguments(m)!=2)return NO;
    char t[64]={0};method_getReturnType(m,t,sizeof(t));return typeIs(t,kind);
}
static id readObj(id o,NSString *n){return ((id(*)(id,SEL))objc_msgSend)(o,NSSelectorFromString(n));}
static BOOL readBool(id o,NSString *n){return ((BOOL(*)(id,SEL))objc_msgSend)(o,NSSelectorFromString(n));}
static int readInt(id o,NSString *n){return ((int(*)(id,SEL))objc_msgSend)(o,NSSelectorFromString(n));}
static long long readLong(id o,NSString *n){return ((long long(*)(id,SEL))objc_msgSend)(o,NSSelectorFromString(n));}

static BOOL ordinaryIncoming(id m,Class c){
    for(NSString *f in @[@"isSentByViewer",@"hasAttachment",@"hasXmaAttachment",@"isAdminMessage",@"isFiltered",@"isPlaceholder",@"shouldHideMessageForViewer",@"isUnsent"])
        if(getterOK(c,f,'B')&&readBool(m,f))return NO;
    if(getterOK(c,@"messageVisibleTimespanSec",'i')&&readInt(m,@"messageVisibleTimespanSec")>0)return NO;
    if(getterOK(c,@"messageEphemeralStatus",'i')&&readInt(m,@"messageEphemeralStatus")!=0)return NO;
    if(getterOK(c,@"messageExpireTimestampMs",'q')&&readLong(m,@"messageExpireTimestampMs")>0)return NO;
    return YES;
}
// Freshness: prefer a real message timestamp when the model exposes one;
// otherwise only trust first-seen messages after a grace period following
// arming, so opening an old thread right after enabling cannot fire replies.
static BOOL isFresh(id m,Class c){
    for(NSString *n in @[@"timestampMs",@"messageTimestampMs",@"sentTimestampMs",@"creationTimestampMs",@"timestamp"]){
        if(!getterOK(c,n,'q'))continue;
        long long v=readLong(m,n);if(v<=0)continue;
        NSTimeInterval sec=v>1e11?v/1000.0:(NSTimeInterval)v;
        NSTimeInterval age=NSDate.date.timeIntervalSince1970-sec;
        return age>=-60&&age<=180;
    }
    return NSProcessInfo.processInfo.systemUptime-armedAt>15;
}
static void collectViews(UIView *v,NSMutableArray<UIView *> *out,NSUInteger depth,NSUInteger *budget){
    if(!NSThread.isMainThread)return; // UIKit hierarchy is main-thread only; model text can be read on lightspeed reader queue
    if(!v||!*budget||depth>22||v.hidden||v.alpha<.05)return;(*budget)--;
    [out addObject:v];
    for(UIView *s in v.subviews)collectViews(s,out,depth+1,budget);
}
static UIView *findComposer(UIWindow *win){
    NSMutableArray<UIView *> *all=[NSMutableArray new];NSUInteger budget=12000;
    collectViews(win,all,0,&budget);
    UIView *best=nil;NSMutableArray *cands=[NSMutableArray new];
    for(UIView *v in all){
        CGRect r=[v convertRect:v.bounds toView:win];
        if(r.size.width<100||r.size.height<18||r.size.height>140||r.origin.y<win.bounds.size.height*.5)continue;
        BOOL isText=[v isKindOfClass:UITextView.class]||[v isKindOfClass:UITextField.class];
        BOOL responds=[v respondsToSelector:@selector(text)]&&[v respondsToSelector:@selector(setText:)];
        NSString *n=NSStringFromClass(v.class);
        BOOL named=[n.lowercaseString containsString:@"composer"]||[n.lowercaseString containsString:@"input"]||[n.lowercaseString containsString:@"text"];
        if(!isText&&!(responds&&named))continue;
        if(cands.count<12)[cands addObject:[NSString stringWithFormat:@"%@ %.0fx%.0f@%.0f",n,r.size.width,r.size.height,r.origin.y]];
        if(!best||r.origin.y>[best convertRect:best.bounds toView:win].origin.y)best=v;
    }
    MSGPDiag(@"autoreply",@"composer scan win=%@ cands=%@ best=%@",NSStringFromClass(win.class),[cands componentsJoinedByString:@","],best?NSStringFromClass(best.class):@"none");
    return best;
}
static UIButton *findSendButton(UIWindow *win,UIView *composer){
    NSMutableArray<UIView *> *all=[NSMutableArray new];NSUInteger budget=12000;
    collectViews(win,all,0,&budget);
    CGRect cr=[composer convertRect:composer.bounds toView:win];
    UIButton *best=nil;CGFloat bestScore=1e9;
    for(UIView *v in all){
        if(![v isKindOfClass:UIControl.class])continue;
        UIButton *b=(UIButton *)v;if(!((UIControl *)v).enabled)continue;
        CGRect r=[b convertRect:b.bounds toView:win];
        if(r.size.width<24||r.size.width>90||r.size.height<24||r.size.height>90)continue;
        if(fabs(CGRectGetMidY(r)-CGRectGetMidY(cr))>60)continue;
        NSString *label=(b.accessibilityLabel?:@"").lowercaseString;
        NSString *cls=NSStringFromClass(b.class).lowercaseString;
        BOOL named=[label containsString:@"gửi"]||[label containsString:@"send"]||[cls containsString:@"send"];
        CGFloat score=fabs(CGRectGetMidY(r)-CGRectGetMidY(cr))+(named?0:1000)-CGRectGetMidX(r)*.01;
        if(score<bestScore){bestScore=score;best=b;}
    }
    return best;
}
static BOOL sendReply(NSString *reply){
    UIWindow *win=nil;UIView *composer=nil;
    NSMutableArray *wins=[NSMutableArray arrayWithArray:UIApplication.sharedApplication.windows];
    for(UIWindowScene *sc in UIApplication.sharedApplication.connectedScenes)if([sc isKindOfClass:UIWindowScene.class])[wins addObjectsFromArray:((UIWindowScene*)sc).windows];
    for(UIWindow *w in wins){UIView *c=findComposer(w);if(c){win=w;composer=c;break;}}
    if(!composer){MSGPDiag(@"autoreply",@"no composer on screen windows=%lu",(unsigned long)wins.count);return NO;}
    NSString *draft=nil;@try{id d=[composer valueForKey:@"text"];if([d isKindOfClass:NSString.class])draft=d;}@catch(__unused NSException *e){}
    if(draft.length){MSGPDiag(@"autoreply",@"draft present, skipped");return NO;}
    if([composer isKindOfClass:UITextView.class]){
        UITextView *tv=(UITextView *)composer;tv.text=reply;
        [tv.delegate textViewDidChange:tv];
        [[NSNotificationCenter defaultCenter]postNotificationName:UITextViewTextDidChangeNotification object:tv];
    }else if([composer isKindOfClass:UITextField.class]){
        UITextField *tf=(UITextField *)composer;tf.text=reply;
        [tf sendActionsForControlEvents:UIControlEventEditingChanged];
    }else{
        @try{[composer setValue:reply forKey:@"text"];}@catch(__unused NSException *e){}
        [composer becomeFirstResponder];
        [[NSNotificationCenter defaultCenter]postNotificationName:UITextViewTextDidChangeNotification object:composer];
    }
    // Let Messenger enable its send button, then tap it.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.35*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        UIButton *send=findSendButton(win,composer);
        MSGPDiag(@"autoreply",@"composer found, send control %@",send?@"found":@"missing");if(send)[(UIControl *)send sendActionsForControlEvents:UIControlEventTouchUpInside];
    });
    return YES;
}
static long long readId(id m,Class c,NSString *n){
 if(getterOK(c,n,'q'))return readLong(m,n);
 if(getterOK(c,n,'i'))return readInt(m,n);
 if(getterOK(c,n,'@')){id v=readObj(m,n);if([v isKindOfClass:NSNumber.class])return [v longLongValue];if([v isKindOfClass:NSString.class])return [v longLongValue];}
 return 0;
}

static BOOL composerOnScreen(void){
    NSMutableArray *wins=[NSMutableArray arrayWithArray:UIApplication.sharedApplication.windows];
    for(UIWindowScene *sc in UIApplication.sharedApplication.connectedScenes)if([sc isKindOfClass:UIWindowScene.class])[wins addObjectsFromArray:((UIWindowScene*)sc).windows];
    for(UIWindow *w in wins)if(findComposer(w))return YES;
    return NO;
}
static void tapBack(void){
    NSMutableArray *wins=[NSMutableArray arrayWithArray:UIApplication.sharedApplication.windows];
    for(UIWindowScene *sc in UIApplication.sharedApplication.connectedScenes)if([sc isKindOfClass:UIWindowScene.class])[wins addObjectsFromArray:((UIWindowScene*)sc).windows];
    for(UIWindow *win in wins){
        NSMutableArray<UIView *> *all=[NSMutableArray new];NSUInteger budget=12000;
        collectViews(win,all,0,&budget);
        UIControl *best=nil;
        for(UIView *v in all){
            if(![v isKindOfClass:UIControl.class]||!((UIControl*)v).enabled)continue;
            CGRect r=[v convertRect:v.bounds toView:win];
            if(r.origin.x>80||r.origin.y>160||r.size.width<20||r.size.width>110||r.size.height<20||r.size.height>80)continue;
            NSString *label=(v.accessibilityLabel?:@"").lowercaseString;
            if([label containsString:@"back"]||[label containsString:@"quay lại"]||!best)best=(UIControl*)v;
            if([label containsString:@"back"]||[label containsString:@"quay lại"])break;
        }
        if(best){MSGPDiag(@"autoreply",@"returning via back control");[best sendActionsForControlEvents:UIControlEventTouchUpInside];return;}
    }
    MSGPDiag(@"autoreply",@"back control not found");
}
static BOOL tapInboxRow(NSString *name){
    if(!name.length)return NO;
    NSMutableArray *wins=[NSMutableArray arrayWithArray:UIApplication.sharedApplication.windows];
    for(UIWindowScene *sc in UIApplication.sharedApplication.connectedScenes)if([sc isKindOfClass:UIWindowScene.class])[wins addObjectsFromArray:((UIWindowScene*)sc).windows];
    for(UIWindow *win in wins){
        NSMutableArray<UIView *> *all=[NSMutableArray new];NSUInteger budget=12000;
        collectViews(win,all,0,&budget);
        for(UIView *v in all){
            NSString *t=nil;@try{id x=[v valueForKey:@"text"];if([x isKindOfClass:NSString.class])t=x;}@catch(__unused NSException *e){}
            if(!t||![t.lowercaseString containsString:name.lowercaseString])continue;
            for(UIView *a=v;a;a=a.superview){
                if([a isKindOfClass:UITableViewCell.class]){
                    for(UIView *p=a.superview;p;p=p.superview)if([p isKindOfClass:UITableView.class]){
                        UITableView *tv=(UITableView*)p;NSIndexPath *ip=[tv indexPathForCell:(UITableViewCell*)a];
                        if(ip&&[tv.delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]){
                            MSGPDiag(@"autoreply",@"opening thread via inbox row");[tv.delegate tableView:tv didSelectRowAtIndexPath:ip];return YES;}
                    }
                }
                if([a isKindOfClass:UICollectionViewCell.class]){
                    for(UIView *p=a.superview;p;p=p.superview)if([p isKindOfClass:UICollectionView.class]){
                        UICollectionView *cv=(UICollectionView*)p;NSIndexPath *ip=[cv indexPathForCell:(UICollectionViewCell*)a];
                        if(ip&&[cv.delegate respondsToSelector:@selector(collectionView:didSelectItemAtIndexPath:)]){
                            MSGPDiag(@"autoreply",@"opening thread via inbox cell");[cv.delegate collectionView:cv didSelectItemAtIndexPath:ip];return YES;}
                    }
                }
                if([a isKindOfClass:UIControl.class]&&a!=v){[(UIControl*)a sendActionsForControlEvents:UIControlEventTouchUpInside];return YES;}
            }
        }
    }
    return NO;
}
// Send from anywhere in the app. If a composer is already on screen, send
// in place. Otherwise navigate to the thread, wait for its composer, send,
// then go back. Retries cover slow thread loading.
static void sendReplyAnywhere(NSString *reply,long long thread,NSString *senderName,int attempt,BOOL navigated){
    if(![MSGPPrefs.shared boolForKey:EnabledKey])return;
    if(composerOnScreen()){
        if(sendReply(reply)){
            if(navigated)dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{tapBack();});
            return;
        }
    }
    if(attempt>=8){MSGPDiag(@"autoreply",@"gave up: no composer after navigation attempts=%d",attempt);return;}
    if(attempt==0&&!navigated){
        BOOL opened=NO;
        if(thread>0){
            for(NSString *fmt in @[@"fb-messenger://user-thread/%lld",@"fb-messenger://thread/%lld"]){
                NSURL *u=[NSURL URLWithString:[NSString stringWithFormat:fmt,thread]];
                if(u&&[UIApplication.sharedApplication canOpenURL:u]){
                    MSGPDiag(@"autoreply",@"opening thread via deep link");
                    [UIApplication.sharedApplication openURL:u options:@{} completionHandler:nil];
                    opened=YES;break;
                }
            }
        }
        if(!opened)opened=tapInboxRow(senderName);
        navigated=opened;
        if(!opened)MSGPDiag(@"autoreply",@"could not navigate to thread=%lld",thread);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        sendReplyAnywhere(reply,thread,senderName,attempt+1,navigated);
    });
}


static BOOL markSeen(NSString *mid){
    if(!seenMessages)seenMessages=[NSMutableDictionary new];
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    @synchronized(seenMessages){
        NSNumber *t=seenMessages[mid];
        if(t&&now-t.doubleValue<120)return YES; // same delivery via model+notification
        seenMessages[mid]=@(now);
        if(seenMessages.count>1000){
            NSMutableArray *old=[NSMutableArray new];
            for(NSString *k in seenMessages)if(now-seenMessages[k].doubleValue>=120)[old addObject:k];
            [seenMessages removeObjectsForKeys:old];
            if(seenMessages.count>1000)[seenMessages removeAllObjects];
        }
    }
    return NO;
}
static BOOL cooldownBlocked(long long thread){
    double cooldown=MAX(0,MIN(86400,[MSGPPrefs.shared doubleForKey:CooldownKey]));
    if(cooldown<=0)return NO; // 0 = answer every message (testing)
    if(!lastReplyAt)lastReplyAt=[NSMutableDictionary new];
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    @synchronized(lastReplyAt){
        NSNumber *last=lastReplyAt[@(thread)];
        if(last&&now-last.doubleValue<cooldown){
            MSGPDiag(@"autoreply",@"cooldown blocked thread=%lld remaining=%.0fs",thread,cooldown-(now-last.doubleValue));
            return YES;
        }
        lastReplyAt[@(thread)]=@(now);
    }
    return NO;
}
static NSString *cleanName(NSString *name){
    if(!name.length)return nil;
    NSString *n=[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // Notification titles can be "Group • Sender" or "Sender: ..."; keep sender part.
    for(NSString *sep in @[@" • ",@" · ",@" | "]){NSRange r=[n rangeOfString:sep options:NSBackwardsSearch];if(r.location!=NSNotFound)n=[n substringFromIndex:r.location+sep.length];}
    if([n.lowercaseString isEqualToString:@"messenger"])return nil;
    return n.length?n:nil;
}
static NSString *senderNameFromModel(id m,Class c){
    for(NSString *f in @[@"senderName",@"authorName",@"participantName",@"senderDisplayName",@"authorDisplayName",@"displayName",@"name"]){
        if(getterOK(c,f,'@')){id v=readObj(m,f);if([v isKindOfClass:NSString.class]&&[v length])return cleanName(v);}
    }
    for(NSString *f in @[@"sender",@"author",@"participant",@"user",@"contact"]){
        if(!getterOK(c,f,'@'))continue;id o=readObj(m,f);if(!o||[o isKindOfClass:NSString.class])continue;
        Class oc=object_getClass(o);
        for(NSString *nf in @[@"displayName",@"fullName",@"name",@"firstName"]){
            if(getterOK(oc,nf,'@')){id v=readObj(o,nf);if([v isKindOfClass:NSString.class]&&[v length])return cleanName(v);}
        }
    }
    return nil;
}
static BOOL wholeWord(NSString *body,NSString *word){
    if(!word.length)return NO;
    NSString *pat=[NSString stringWithFormat:@"(?i)(?<![\\p{L}\\p{N}_])%@(?![\\p{L}\\p{N}_])",[NSRegularExpression escapedPatternForString:word]];
    NSRegularExpression *re=[NSRegularExpression regularExpressionWithPattern:pat options:0 error:nil];
    if(re&&[re firstMatchInString:body options:0 range:NSMakeRange(0,body.length)])return YES;
    // "gia" typed without accents should still match keyword "giá" and vice versa.
    NSString *fb=[body stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:NSLocale.currentLocale];
    NSString *fw=[word stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:NSLocale.currentLocale];
    if([fb isEqualToString:body]&&[fw isEqualToString:word])return NO;
    NSString *pat2=[NSString stringWithFormat:@"(?i)(?<![\\p{L}\\p{N}_])%@(?![\\p{L}\\p{N}_])",[NSRegularExpression escapedPatternForString:fw]];
    NSRegularExpression *re2=[NSRegularExpression regularExpressionWithPattern:pat2 options:0 error:nil];
    return re2&&[re2 firstMatchInString:fb options:0 range:NSMakeRange(0,fb.length)]!=nil;
}
// Rules format: "kw1, kw2 => reply; => catch-all reply" (max 20).
// Falls back to the single reply text when no rules are set.
static NSString *applyTemplate(NSString *chosen,NSString *body,NSString *senderName){
    // Random variants: separate alternatives with " || ".
    NSArray *vars=[chosen componentsSeparatedByString:@"||"];
    if(vars.count>1){NSMutableArray *ok=[NSMutableArray new];for(NSString *v in vars){NSString *t=[v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];if(t.length)[ok addObject:t];}if(ok.count)chosen=ok[arc4random_uniform((uint32_t)ok.count)];}
    NSString *name=cleanName(senderName);
    if(name.length)chosen=[chosen stringByReplacingOccurrencesOfString:@"{name}" withString:name];
    else{
        // Never leave "Chào , mình đây!" when the name is unknown.
        for(NSString *ph in @[@" {name},",@" {name}",@"{name}, ",@"{name} "])
            chosen=[chosen stringByReplacingOccurrencesOfString:ph withString:[ph hasSuffix:@","]?@",":@""];
        chosen=[chosen stringByReplacingOccurrencesOfString:@"{name}" withString:@""];
    }
    chosen=[chosen stringByReplacingOccurrencesOfString:@"{message}" withString:body?:@""];
    return [chosen stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}
// Hush editor model: ordered reply cards. Each card has trigger words
// (comma-separated, whole-word, case/accent-insensitive; empty = any message)
// and the reply to send. Stored in the legacy rules string for migration.
static NSArray<NSString *> *matchingReplies(NSString *rules,NSString *body,NSString *senderName){
    NSMutableArray *out=[NSMutableArray new];NSUInteger n=0;
    NSString *norm=[[rules stringByReplacingOccurrencesOfString:@"\n" withString:@";"]
                     stringByReplacingOccurrencesOfString:@"\u2192" withString:@"=>"];
    norm=[norm stringByReplacingOccurrencesOfString:@"->" withString:@"=>"];
    for(NSString *part in [norm componentsSeparatedByString:@";"]){
        if(++n>20)break;
        NSArray *kv=[part componentsSeparatedByString:@"=>"];
        if(kv.count<2)continue;
        NSString *kws=[kv[0] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString *rep=[[kv subarrayWithRange:NSMakeRange(1,kv.count-1)] componentsJoinedByString:@"=>"];
        rep=[rep stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if(!rep.length)continue;
        BOOL hit=!kws.length;
        if(!hit)for(NSString *w in [kws componentsSeparatedByString:@","]){
            NSString *word=[w stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if(wholeWord(body,word)){hit=YES;break;}
        }
        if(hit)[out addObject:applyTemplate(rep,body,senderName)];
    }
    return out;
}
static NSString *matchRules(NSString *rules,NSString *body,NSString *senderName){
    return matchingReplies(rules,body,senderName).firstObject;
}
static NSString *fold(NSString *x){return [[x?:@"" stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:NSLocale.currentLocale] lowercaseString];}
// Whitelist/blacklist by display name (folded, substring, comma/newline list).
// Default safe: only-selected ON with an empty allow list replies to nobody
// until the user picks people; block list always wins.
static NSArray<NSString *> *nameList(NSString *key){
    NSString *raw=[MSGPPrefs.shared stringForKey:key]; if(!raw.length)return @[];
    NSMutableArray *out=[NSMutableArray new];
    for(NSString *part in [raw componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@",;\n"]]){
        NSString *t=[part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(t.length)[out addObject:t];
    }
    return out;
}
static BOOL nameInList(NSString *name,NSArray<NSString *> *list){
    if(!name.length)return NO; NSString *fn=fold(name);
    for(NSString *e in list)if(e.length&&[fn containsString:fold(e)])return YES;
    return NO;
}
static BOOL personAllowed(NSString *name){
    if(nameInList(name,nameList(BlockKey))){MSGPDiag(@"autoreply",@"blocked person %@ (exclude list)",name?:@"?");return NO;}
    if([MSGPPrefs.shared boolForKey:OnlySelectedKey]){
        if(!nameInList(name,nameList(AllowKey))){MSGPDiag(@"autoreply",@"skipped %@ (not in selected people)",name?:@"?");return NO;}
    }
    return YES;
}
static BOOL inSchedule(void){
    if(![MSGPPrefs.shared boolForKey:SchedKey])return YES;
    NSInteger h=[NSCalendar.currentCalendar component:NSCalendarUnitHour fromDate:NSDate.date];
    NSInteger a=(NSInteger)[MSGPPrefs.shared doubleForKey:StartKey], b=(NSInteger)[MSGPPrefs.shared doubleForKey:EndKey];
    a=MAX(0,MIN(23,a)); b=MAX(0,MIN(24,b)); if(a==b)return YES;
    return a<b?(h>=a&&h<b):(h>=a||h<b); // overnight e.g. 22 -> 6
}
static NSString *matchReplyForThread(NSString *body,NSString *senderName,NSString *threadKey){
    if([body containsString:LEMAutoReplyMark])return nil; // another auto reply
    NSString *rules=[MSGPPrefs.shared stringForKey:RulesKey];
    NSString *fallback=[MSGPPrefs.shared stringForKey:TextKey];
    if(!rules.length&&[fallback containsString:@"=>"])rules=fallback;
    NSArray<NSString *> *hits=nil;
    if(rules.length)hits=matchingReplies(rules,body,senderName);
    else if(fallback.length)hits=@[applyTemplate(fallback,body,senderName)];
    if(!hits.count)return nil;
    // Never answer a message that is word-for-word one of our own replies.
    for(NSString *h in hits)if([fold(body) isEqualToString:fold(h)])return nil;
    NSString *chosen=hits.firstObject;
    if(hits.count>1&&[[MSGPPrefs.shared stringForKey:PickKey] isEqualToString:@"turns"]){
        if(!turnTaken)turnTaken=[NSMutableDictionary new];
        NSString *key=threadKey.length?threadKey:(senderName?:@"?");
        NSUInteger next=([turnTaken[key] unsignedIntegerValue]+1)%hits.count;
        // First time in a chat starts at the top, like Hush.
        if(!turnTaken[key])next=0;
        turnTaken[key]=@(next);chosen=hits[next];
    }
    if(chosen&&[chosen containsString:@"=>"]){
        MSGPDiag(@"autoreply",@"blocked sending rule syntax as reply");
        return nil;
    }
    return chosen;
}
// Hush loop guard: repeat of last answered message, or >5 answers/min/chat.
static BOOL loopGuardBlocked(NSString *threadKey,NSString *body){
    if([body containsString:LEMAutoReplyMark])return YES;
    NSString *key=threadKey.length?threadKey:@"?";
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if(!sentTimes)sentTimes=[NSMutableDictionary new];
    if(!lastAnswered)lastAnswered=[NSMutableDictionary new];
    @synchronized(sentTimes){
        NSMutableArray *times=sentTimes[key]?:[NSMutableArray new];
        while(times.count&&now-[times.firstObject doubleValue]>=60)[times removeObjectAtIndex:0];
        sentTimes[key]=times;
        if(times.count>=5){MSGPDiag(@"autoreply",@"loop guard: 5 answers this minute in chat");return YES;}
        NSArray *last=lastAnswered[key];
        if(last&&[last[0] isEqualToString:fold(body)]&&now-[last[1] doubleValue]<600){
            MSGPDiag(@"autoreply",@"loop guard: repeats last answered message");return YES;
        }
    }
    return NO;
}
static void noteAnswered(NSString *threadKey,NSString *body){
    NSString *key=threadKey.length?threadKey:@"?";
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if(!sentTimes)sentTimes=[NSMutableDictionary new];
    if(!lastAnswered)lastAnswered=[NSMutableDictionary new];
    @synchronized(sentTimes){
        NSMutableArray *times=sentTimes[key]?:[NSMutableArray new];
        [times addObject:@(now)];sentTimes[key]=times;
        if(body.length)lastAnswered[key]=@[fold(body),@(now)];
    }
}
static void logHistory(NSString *senderName,NSString *reply){
    @try{
        NSString *dir=NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES).firstObject;
        NSString *path=[dir stringByAppendingPathComponent:@"LEMAutoReplyHistory.txt"];
        NSDateFormatter *f=[NSDateFormatter new];f.dateFormat=@"yyyy-MM-dd HH:mm:ss";
        NSString *line=[NSString stringWithFormat:@"[%@] %@ → %@\n",[f stringFromDate:NSDate.date],senderName?:@"?",reply?:@""];
        NSString *old=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]?:@"";
        NSString *all=[old stringByAppendingString:line];
        if(all.length>65536)all=[all substringFromIndex:all.length-65536];
        [all writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }@catch(__unused NSException *e){}
}
static void queueReplyBody(NSString *reply,long long thread,NSString *senderName,NSString *body){
    if(pendingCount>=5){MSGPDiag(@"autoreply",@"pending queue full (5), dropped");return;}
    pendingCount++; NSUInteger gen=generation;
    double delay=MAX(0,MIN(120,[MSGPPrefs.shared doubleForKey:DelayKey])); // Hush: as soon as it can
    noteAnswered([NSString stringWithFormat:@"%lld",thread],body);
    logHistory(senderName,reply);
    if(![reply containsString:LEMAutoReplyMark])reply=[reply stringByAppendingString:LEMAutoReplyMark];
    MSGPDiag(@"autoreply",@"incoming candidate accepted, reply in %.0fs (anywhere)",delay);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        if(pendingCount)pendingCount--;
        if(gen!=generation||![MSGPPrefs.shared boolForKey:EnabledKey]){MSGPDiag(@"autoreply",@"pending reply dropped (disabled/edited)");return;}
        if(callUIActive()){MSGPDiag(@"autoreply",@"pending reply dropped (call active)");return;}
        if(reply.length)sendReplyAnywhere(reply,thread,senderName,0,NO);
    });
}
// Notification path: fires wherever the user is in the app (inbox, other
// tab, another chat) as soon as Messenger posts the incoming notification.
void LEMAutoReplyCaptureNotification(NSString *title,NSString *body,NSString *threadId,NSDictionary *userInfo){
    if(!NSThread.isMainThread){NSString *t=[title copy],*b=[body copy],*tid=[threadId copy];NSDictionary *ui=[userInfo copy];dispatch_async(dispatch_get_main_queue(),^{LEMAutoReplyCaptureNotification(t,b,tid,ui);});return;}
    if(![MSGPPrefs.shared boolForKey:EnabledKey])return;
    if(UIApplication.sharedApplication.applicationState!=UIApplicationStateActive)return;
    if(!inSchedule()){MSGPDiag(@"autoreply",@"outside schedule hours, skipped");return;}
    if([MSGPPrefs.shared boolForKey:AwayKey]&&composerOnScreen()){MSGPDiag(@"autoreply",@"only-away: user in chat, skipped");return;}
    if(!body.length||body.length>4096)return;
    BOOL isGroup=NO; for(NSString *k in @[@"isGroup",@"group",@"is_group"]){id v=userInfo[k]; if([v respondsToSelector:@selector(boolValue)]&&[v boolValue])isGroup=YES;}
    if(isGroup&&![MSGPPrefs.shared boolForKey:GroupsKey])return;
    if(!personAllowed(cleanName(title)))return;
    long long earlyThread=threadId.longLongValue;
    NSString *reply=matchReplyForThread(body,cleanName(title),[NSString stringWithFormat:@"%lld",earlyThread]);
    if(!reply.length||[body isEqualToString:reply])return;
    NSString *l=body.lowercaseString;
    for(NSString *bad in @[@"đã gửi một ảnh",@"đã gửi một video",@"đã gửi một nhãn dán",@"sent a photo",@"sent a video",@"sent a sticker",@"bạn có tin nhắn mới",@"you have a new message",@"đã xóa một tin nhắn",@"đã thu hồi"])
        if([l containsString:bad])return;
    long long thread=threadId.longLongValue;
    for(NSString *k in @[@"tid",@"thid",@"fuid"])if(!thread){id v=userInfo[k];
        if([v isKindOfClass:NSNumber.class])thread=[v longLongValue];
        else if([v isKindOfClass:NSString.class])thread=[v longLongValue];}
    NSString *mid=nil;for(NSString *k in @[@"mid",@"oti",@"message_id"]){id v=userInfo[k];
        if([v isKindOfClass:NSString.class]&&[v length]){mid=v;break;}}
    if(!mid.length)mid=[NSString stringWithFormat:@"n-%lld-%lu",thread,(unsigned long)[body hash]];
    if(markSeen(mid))return;
    if(loopGuardBlocked([NSString stringWithFormat:@"%lld",thread],body))return;
    if(cooldownBlocked(thread))return;
    queueReplyBody(reply,thread,cleanName(title),body);
}
static void considerMessage(id m,id value){
    if(!NSThread.isMainThread){id model=m;id text=[value isKindOfClass:NSString.class]?[value copy]:value;dispatch_async(dispatch_get_main_queue(),^{considerMessage(model,text);});return;}
    if(![MSGPPrefs.shared boolForKey:EnabledKey])return;
    if(UIApplication.sharedApplication.applicationState!=UIApplicationStateActive)return;
    if(!inSchedule())return;
    if([MSGPPrefs.shared boolForKey:AwayKey]&&composerOnScreen())return;
    if(![value isKindOfClass:NSString.class]||![value length]||[value length]>4096)return;
    @try{
        Class c=object_getClass(m);
        if(!ordinaryIncoming(m,c))return;
        long long thread=readId(m,c,@"threadKey"),sender=readId(m,c,@"senderId"),viewer=readId(m,c,@"viewerId");
        if(sender>0&&viewer>0&&sender==viewer)return;
        if(thread==0)thread=sender; // E2EE models may omit threadKey; sender still scopes cooldown
        id mid=getterOK(c,@"authoritativeMessageId",'@')?readObj(m,@"authoritativeMessageId"):nil;
        if(![mid isKindOfClass:NSString.class]||![mid length])mid=getterOK(c,@"messageId",'@')?readObj(m,@"messageId"):nil;
        if(![mid isKindOfClass:NSString.class]||![mid length]||[mid length]>256)mid=[NSString stringWithFormat:@"%lld-%lu",sender,(unsigned long)[value hash]];
        BOOL isGroup=NO; for(NSString *f in @[@"isGroupThread",@"isGroupChat",@"isGroup"]) if(getterOK(c,f,'B')&&readBool(m,f))isGroup=YES;
        if(isGroup&&![MSGPPrefs.shared boolForKey:GroupsKey])return;
        NSString *senderName=senderNameFromModel(m,c);
        if(!personAllowed(senderName))return;
        NSString *reply=matchReplyForThread(value,senderName,[NSString stringWithFormat:@"%lld",thread]);
        if(!reply.length||[value isEqualToString:reply])return;
        if(!isFresh(m,c))return;
        if(markSeen(mid))return;
        if(loopGuardBlocked([NSString stringWithFormat:@"%lld",thread],value))return;
        if(cooldownBlocked(thread))return;
        queueReplyBody(reply,thread,senderName,value);
    }@catch(__unused NSException *e){}
}
static void installHook(void){
    if(hookInstalled)return;
    Class c=NSClassFromString(@"MSGTempMessageListItemModel");
    if(!c||!getterOK(c,@"text",'@'))return;
    SEL sel=@selector(text);Method m=class_getInstanceMethod(c,sel);
    IMP previous=method_getImplementation(m);
    IMP replacement=imp_implementationWithBlock(^id(id obj){
        id value=((id(*)(id,SEL))previous)(obj,sel);
        if(!readingText){readingText=YES;@try{considerMessage(obj,value);}@finally{readingText=NO;}}
        return value;
    });
    if(!class_addMethod(c,sel,replacement,method_getTypeEncoding(m)))
        class_replaceMethod(c,sel,replacement,method_getTypeEncoding(m));
    hookInstalled=YES;
}


// --- Inbox scan: on entering app/inbox, reply once to each unread thread.
static NSMutableArray<NSDictionary *> *scanQueue;
static BOOL scanRunning;
static NSString *dedupePath(void){
    NSString *dir=NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES).firstObject;
    return [dir stringByAppendingPathComponent:@"LEMAutoReplyDone.json"];
}
static NSMutableDictionary *loadDone(void){
    NSData *d=[NSData dataWithContentsOfFile:dedupePath()];
    id o=d?[NSJSONSerialization JSONObjectWithData:d options:0 error:nil]:nil;
    return [o isKindOfClass:NSDictionary.class]?[o mutableCopy]:[NSMutableDictionary new];
}
static void saveDone(NSDictionary *done){
    NSData *d=[NSJSONSerialization dataWithJSONObject:done options:0 error:nil];
    [d writeToFile:dedupePath() atomically:YES];
}
static void cellTexts(UIView *v,NSMutableArray<NSString *> *out,BOOL *bold,BOOL *dot,NSUInteger depth){
    if(!v||depth>8||v.hidden)return;
    NSString *acc=v.accessibilityLabel;
    if(acc.length&&([acc.lowercaseString containsString:@"unread"]||[acc.lowercaseString containsString:@"chưa đọc"])) *bold=YES;
    if([v isKindOfClass:UILabel.class]){
        UILabel *l=(UILabel*)v;
        if(l.text.length)[out addObject:l.text];
        UIFontDescriptorSymbolicTraits tr=l.font.fontDescriptor.symbolicTraits;
        if(tr&UIFontDescriptorTraitBold) *bold=YES;
    }
    CGRect r=v.bounds;
    if(r.size.width>=6&&r.size.width<=14&&r.size.height>=6&&r.size.height<=14&&v.layer.cornerRadius>=3&&v.backgroundColor){
        CGFloat red=0,green=0,blue=0,alpha=0;
        if([v.backgroundColor getRed:&red green:&green blue:&blue alpha:&alpha]&&alpha>.5&&blue>.6&&red<.4) *dot=YES;
    }
    for(UIView *c in v.subviews)cellTexts(c,out,bold,dot,depth+1);
}
// Safety gates for inbox scan (screenshot: 179 / 59 unread threads were swept).
static NSInteger unreadCountIn(NSString *preview){
    NSRegularExpression *re=[NSRegularExpression regularExpressionWithPattern:@"([0-9]{1,4})\\s*(tin nhắn mới|tin nhan moi|new messages?|unread)" options:NSRegularExpressionCaseInsensitive error:nil];
    NSTextCheckingResult *m=[re firstMatchInString:preview options:0 range:NSMakeRange(0,preview.length)];
    return m?[preview substringWithRange:[m rangeAtIndex:1]].integerValue:-1;
}
static BOOL scanPreviewUnsafe(NSString *name,NSString *preview){
    NSString *ln=name.lowercaseString,*lp=preview.lowercaseString;
    for(NSString *bad in @[@"bạn mới trên facebook",@"new friend",@"meta ai",@"messenger",@"thông báo",@"notifications",
        @"đã gửi một nhãn dán",@"sent a sticker",@"đã gửi một ảnh gif",@"sent a gif",@"đã gửi một đoạn ghi âm",
        @"sent a voice",@"cuộc gọi",@"đã gọi",@"missed call",@"đã bày tỏ cảm xúc",@"reacted to",
        @"đã gửi một video",@"sent a video",@"đã gửi một tệp",@"sent an attachment",@"đã tạo nhóm",
        @"đã thêm",@"đã đổi tên",@"đã rời khỏi",@"security alert",@"cảnh báo bảo mật"])
        if([ln containsString:bad]||[lp containsString:bad])return YES;
    // Count-only preview ("179 tin nhắn mới") carries no real content to match:
    // never reply blind to it, whatever the count.
    if(unreadCountIn(preview)>=0){
        NSString *stripped=[[preview stringByReplacingOccurrencesOfString:@"tin nhắn mới" withString:@""]
            stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789+ "]];
        if(!stripped.length)return YES;
    }
    return NO;
}
static NSArray<NSDictionary *> *scanInboxCandidates(void){
    NSMutableArray *out=[NSMutableArray new];
    NSMutableArray *wins=[NSMutableArray arrayWithArray:UIApplication.sharedApplication.windows];
    for(UIWindowScene *sc in UIApplication.sharedApplication.connectedScenes)if([sc isKindOfClass:UIWindowScene.class])[wins addObjectsFromArray:((UIWindowScene*)sc).windows];
    NSMutableDictionary *done=loadDone();
    NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    for(UIWindow *win in wins){
        NSMutableArray<UIView *> *all=[NSMutableArray new];NSUInteger budget=12000;
        collectViews(win,all,0,&budget);
        for(UIView *v in all){
            if(![v isKindOfClass:UITableViewCell.class]&&![v isKindOfClass:UICollectionViewCell.class])continue;
            CGRect r=[v convertRect:v.bounds toView:win];
            if(r.size.height<44||r.size.height>130||r.size.width<win.bounds.size.width*.6)continue;
            NSMutableArray<NSString *> *texts=[NSMutableArray new];BOOL bold=NO,dot=NO;
            cellTexts(v,texts,&bold,&dot,0);
            if(texts.count<2||(!bold&&!dot))continue; // unread = bold and/or blue dot
            NSString *name=texts[0], *preview=texts[1];
            NSString *lp=preview.lowercaseString;
            if([lp hasPrefix:@"bạn:"]||[lp hasPrefix:@"you:"]||[lp containsString:@"đã gửi một ảnh"]||[lp containsString:@"sent a photo"]||[lp containsString:@"đã xóa một tin nhắn"])continue;
            NSInteger unread=unreadCountIn(preview);
            NSInteger maxUnread=(NSInteger)MAX(1,MIN(100,[MSGPPrefs.shared doubleForKey:MaxUnreadKey]?:10));
            if(unread>maxUnread){MSGPDiag(@"autoreply",@"inbox scan skip %@ unread=%ld > %ld (huge backlog)",name,(long)unread,(long)maxUnread);continue;}
            if(scanPreviewUnsafe(name,preview)){MSGPDiag(@"autoreply",@"inbox scan skip %@ (system/new-friend/count-only preview)",name);continue;}
            // Group preview "Sender: text" — strip sender for matching, keep name for tap.
            NSString *body=preview;
            NSRange colon=[preview rangeOfString:@": "];
            if(colon.location!=NSNotFound&&colon.location<40)body=[preview substringFromIndex:colon.location+2];
            NSString *key=name.lowercaseString; // per-person dedupe: a new preview must not re-arm a reply
            NSNumber *last=done[key];
            double cooldown=MAX(0,[MSGPPrefs.shared doubleForKey:CooldownKey]);
            if(last&&now-last.doubleValue<MAX(cooldown,3600))continue; // persistent dedupe
            if(!personAllowed(name))continue;
            if(loopGuardBlocked(key,body))continue;
            NSString *reply=matchReplyForThread(body,name,key);
            if(!reply.length)continue;
            BOOL dup=NO;for(NSDictionary *d in out)if([d[@"key"] isEqualToString:key])dup=YES;
            if(!dup)[out addObject:@{@"name":name,@"body":body,@"reply":reply,@"key":key}];
            if(out.count>=11)return out; // collect past the abort threshold only to detect a flood
        }
    }
    return out;
}
static void processScanQueue(void);
static void scanInbox(void){
    if(callUIActive())return;
    if(scanRunning)return;
    if(![MSGPPrefs.shared boolForKey:EnabledKey])return;
    if(![MSGPPrefs.shared boolForKey:ScanKey])return;
    if(UIApplication.sharedApplication.applicationState!=UIApplicationStateActive)return;
    if(!inSchedule())return;
    if(composerOnScreen())return; // only from inbox, not inside a chat
    NSArray *cands=scanInboxCandidates();
    NSInteger cap=(NSInteger)MAX(1,MIN(10,[MSGPPrefs.shared doubleForKey:ScanCapKey]?:3));
    MSGPDiag(@"autoreply",@"inbox scan candidates=%lu cap=%ld",(unsigned long)cands.count,(long)cap);
    if(!cands.count)return;
    if(cands.count>10){ // flooded inbox: replying to any of it looks like bulk spam
        MSGPDiag(@"autoreply",@"inbox scan ABORTED: %lu eligible threads > 10, refusing bulk sweep",(unsigned long)cands.count);
        return;
    }
    // Hourly ceiling across scan batches (persisted), so re-entering the app
    // repeatedly cannot drip-reply the whole inbox.
    NSMutableDictionary *done=loadDone();
    NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    NSMutableArray *times=[NSMutableArray new];
    for(NSNumber *t in done[@"__scanTimes"]?:@[])if(now-t.doubleValue<3600)[times addObject:t];
    if(times.count>=10){MSGPDiag(@"autoreply",@"inbox scan ABORTED: hourly cap 10 reached");return;}
    NSInteger allowed=MIN(cap,10-(NSInteger)times.count);
    if((NSInteger)cands.count>allowed)cands=[cands subarrayWithRange:NSMakeRange(0,allowed)];
    scanQueue=[cands mutableCopy];scanRunning=YES;
    processScanQueue();
}
static void processScanQueue(void){
    if(callUIActive()){dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(5.0*NSEC_PER_SEC)),dispatch_get_main_queue(),^{processScanQueue();});return;}
    if(!scanQueue.count){scanRunning=NO;MSGPDiag(@"autoreply",@"inbox scan done");return;}
    if(![MSGPPrefs.shared boolForKey:EnabledKey]){scanRunning=NO;[scanQueue removeAllObjects];return;}
    NSDictionary *item=scanQueue.firstObject;[scanQueue removeObjectAtIndex:0];
    NSString *name=item[@"name"],*reply=item[@"reply"],*key=item[@"key"];
    NSMutableDictionary *done=loadDone();done[key]=@(NSDate.date.timeIntervalSince1970);
    NSMutableArray *times=[NSMutableArray new];NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    for(NSNumber *t in done[@"__scanTimes"]?:@[])if(now-t.doubleValue<3600)[times addObject:t];
    [times addObject:@(now)];done[@"__scanTimes"]=times;saveDone(done);
    noteAnswered(key,item[@"body"]);
    logHistory(name,reply);
    if(![reply containsString:LEMAutoReplyMark])reply=[reply stringByAppendingString:LEMAutoReplyMark];
    double gap=6.0+arc4random_uniform(121)/10.0; // 6-18s human pace between threads
    MSGPDiag(@"autoreply",@"inbox scan replying to %@ in %.0fs",name,gap);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(gap*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
    if(![MSGPPrefs.shared boolForKey:EnabledKey]){scanRunning=NO;[scanQueue removeAllObjects];return;}
    if(!tapInboxRow(name)){
        MSGPDiag(@"autoreply",@"inbox scan row not found %@",name);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(5.0*NSEC_PER_SEC)),dispatch_get_main_queue(),^{processScanQueue();});
        return;
    }
    // Wait for composer, send, back, then next thread sequentially.
    __block int tries=0;
    // Strong recursive block, cleared at every terminal path. A weak
    // reference to a stack block is not a safe recursion mechanism: it
    // crashed Messenger at launch in the startup monitor (2026-12-16).
    __block void (^waitSend)(void);
    waitSend=^{
        if(composerOnScreen()){
            waitSend=nil;
            sendReply(reply);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.6*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                tapBack();
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.4*NSEC_PER_SEC)),dispatch_get_main_queue(),^{processScanQueue();});
            });
            return;
        }
        if(++tries>8){waitSend=nil;tapBack();dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{processScanQueue();});return;}
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.8*NSEC_PER_SEC)),dispatch_get_main_queue(),^{if(waitSend)waitSend();});
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.0*NSEC_PER_SEC)),dispatch_get_main_queue(),waitSend);
    });
}

// --- Settings UI: HushMessenger-style reply cards. One card per reply:
// trigger words on top (blank = any message), reply below, remove button.
// No "=>" syntax to learn. Wait + pick rows mirror Hush; the two safety
// rows (only-selected people, inbox scan) are LEM's iOS guardrails.
@interface LEMAutoReplyCard : UIView
@property UITextField *whenField;
@property UITextView *replyView;
@property UILabel *titleLabel,*errorLabel;
@property UIButton *removeButton;
@end
@implementation LEMAutoReplyCard
@end

@interface LEMAutoReplySettingsVC : UIViewController <UITextFieldDelegate,UITextViewDelegate>
@property UIStackView *cardsStack;
@property UILabel *countLabel,*previewLabel;
@property UIButton *addButton;
@property UISwitch *groupsSwitch,*onlySwitch,*scanSwitch;
@property UISegmentedControl *waitSeg,*pickSeg;
@property UITextView *allowView;
@property UITextField *testField;
@end
@implementation LEMAutoReplySettingsVC
static UILabel *lemLabel(NSString *t,CGFloat size,BOOL bold){
    UILabel *l=[UILabel new];l.text=t;l.numberOfLines=0;
    l.font=bold?[UIFont boldSystemFontOfSize:size]:[UIFont systemFontOfSize:size];
    l.textColor=bold?UIColor.labelColor:UIColor.secondaryLabelColor;return l;
}
static UITextField *lemField(NSString *ph){
    UITextField *f=[UITextField new];f.placeholder=ph;
    f.borderStyle=UITextBorderStyleRoundedRect;f.clearButtonMode=UITextFieldViewModeWhileEditing;
    f.autocapitalizationType=UITextAutocapitalizationTypeNone;f.autocorrectionType=UITextAutocorrectionTypeNo;
    [f.heightAnchor constraintEqualToConstant:44].active=YES;return f;
}
static UITextView *lemTextView(CGFloat h){
    UITextView *v=[UITextView new];
    v.font=[UIFont systemFontOfSize:16];
    v.layer.borderWidth=1;v.layer.cornerRadius=8;
    v.layer.borderColor=UIColor.separatorColor.CGColor;
    v.autocapitalizationType=UITextAutocapitalizationTypeSentences;
    [v.heightAnchor constraintEqualToConstant:h].active=YES;return v;
}
- (NSArray<LEMAutoReplyCard *> *)cards{
    NSMutableArray *out=[NSMutableArray new];
    for(UIView *v in self.cardsStack.arrangedSubviews)if([v isKindOfClass:LEMAutoReplyCard.class])[out addObject:v];
    return out;
}
- (void)refreshCount{
    NSArray *cards=[self cards];
    self.countLabel.text=[NSString stringWithFormat:@"%lu/20 câu trả lời",(unsigned long)cards.count];
    self.addButton.enabled=cards.count<20;
    [cards enumerateObjectsUsingBlock:^(LEMAutoReplyCard *c,NSUInteger i,BOOL *stop){
        c.titleLabel.text=[NSString stringWithFormat:@"Câu trả lời %lu",(unsigned long)i+1];
    }];
}
- (LEMAutoReplyCard *)makeCardWhen:(NSString *)when reply:(NSString *)reply{
    LEMAutoReplyCard *card=[LEMAutoReplyCard new];
    card.backgroundColor=UIColor.secondarySystemBackgroundColor;
    card.layer.cornerRadius=12;
    UIStackView *col=[UIStackView new];col.axis=UILayoutConstraintAxisVertical;col.spacing=6;
    col.translatesAutoresizingMaskIntoConstraints=NO;[card addSubview:col];
    [NSLayoutConstraint activateConstraints:@[
        [col.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [col.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
        [col.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
        [col.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12]]];
    UIStackView *head=[UIStackView new];head.axis=UILayoutConstraintAxisHorizontal;head.spacing=8;
    card.titleLabel=lemLabel(@"Câu trả lời",15,YES);
    card.removeButton=[UIButton buttonWithType:UIButtonTypeSystem];
    [card.removeButton setTitle:@"Xoá" forState:UIControlStateNormal];
    [card.removeButton setTitleColor:UIColor.systemRedColor forState:UIControlStateNormal];
    [card.removeButton addTarget:self action:@selector(removeCard:) forControlEvents:UIControlEventTouchUpInside];
    [head addArrangedSubview:card.titleLabel];[head addArrangedSubview:card.removeButton];
    [col addArrangedSubview:head];
    [col addArrangedSubview:lemLabel(@"Từ khoá (không bắt buộc)",13,YES)];
    card.whenField=lemField(@"chào, hi");
    card.whenField.text=when?:@"";card.whenField.delegate=self;
    [card.whenField addTarget:self action:@selector(updatePreview) forControlEvents:UIControlEventEditingChanged];
    [col addArrangedSubview:card.whenField];
    [col addArrangedSubview:lemLabel(@"Ngăn cách bằng dấu phẩy. Để trống = trả lời mọi tin nhắn.",12,NO)];
    [col addArrangedSubview:lemLabel(@"Gửi câu này",13,YES)];
    card.replyView=lemTextView(64);
    card.replyView.text=reply?:@"";card.replyView.delegate=self;
    [col addArrangedSubview:card.replyView];
    card.errorLabel=lemLabel(@"Viết câu trả lời ở đây, hoặc xoá thẻ này trước khi lưu.",12,NO);
    card.errorLabel.textColor=UIColor.systemRedColor;card.errorLabel.hidden=YES;
    [col addArrangedSubview:card.errorLabel];
    return card;
}
- (void)removeCard:(UIButton *)sender{
    for(UIView *v=sender;v;v=v.superview)if([v isKindOfClass:LEMAutoReplyCard.class]){
        [self.cardsStack removeArrangedSubview:v];[v removeFromSuperview];break;
    }
    if(![self cards].count)[self.cardsStack addArrangedSubview:[self makeCardWhen:@"" reply:@""]];
    [self refreshCount];[self updatePreview];
}
- (void)addCard{
    if([self cards].count>=20)return;
    LEMAutoReplyCard *card=[self makeCardWhen:@"" reply:@""];
    [self.cardsStack addArrangedSubview:card];
    [self refreshCount];
    [card.whenField becomeFirstResponder];
}
- (void)addRow:(UIStackView *)stack title:(NSString *)title hint:(NSString *)hint view:(UIView *)view{
    [stack addArrangedSubview:lemLabel(title,16,YES)];
    if(hint.length)[stack addArrangedSubview:lemLabel(hint,12,NO)];
    [stack addArrangedSubview:view];
}
- (void)viewDidLoad{
    [super viewDidLoad];
    self.title=@"Câu trả lời tự động";
    self.view.backgroundColor=UIColor.systemBackgroundColor;
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc]initWithTitle:@"Huỷ" style:UIBarButtonItemStylePlain target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc]initWithTitle:@"Lưu" style:UIBarButtonItemStyleDone target:self action:@selector(save)];
    UIScrollView *scroll=[UIScrollView new];scroll.translatesAutoresizingMaskIntoConstraints=NO;
    scroll.keyboardDismissMode=UIScrollViewKeyboardDismissModeInteractive;
    [self.view addSubview:scroll];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]]];
    UIStackView *stack=[UIStackView new];stack.axis=UILayoutConstraintAxisVertical;stack.spacing=10;
    stack.translatesAutoresizingMaskIntoConstraints=NO;[scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scroll.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:-24],
        [stack.widthAnchor constraintEqualToAnchor:scroll.widthAnchor constant:-32]]];

    if([MSGPPrefs.shared rawBoolForKey:@"lem.pauseAll"])
        [stack addArrangedSubview:lemLabel(@"Đang Tạm tắt toàn bộ LEM: các lựa chọn dưới đây vẫn được giữ nguyên, tắt Tạm tắt để chạy lại.",13,NO)];
    else if(![MSGPPrefs.shared rawBoolForKey:EnabledKey])
        [stack addArrangedSubview:lemLabel(@"Tự động trả lời đang tắt. Lưu câu ở đây, rồi bật công tắc ở cài đặt LEM.",13,NO)];
    [stack addArrangedSubview:lemLabel(@"Câu trả lời được thử từ trên xuống. Câu khớp đầu tiên sẽ được gửi. Chỉ chạy khi Messenger đang mở.",13,NO)];

    UIStackView *head=[UIStackView new];head.axis=UILayoutConstraintAxisHorizontal;head.spacing=8;
    self.countLabel=lemLabel(@"",13,YES);
    self.addButton=[UIButton buttonWithType:UIButtonTypeSystem];
    [self.addButton setTitle:@"+ Thêm câu trả lời" forState:UIControlStateNormal];
    [self.addButton addTarget:self action:@selector(addCard) forControlEvents:UIControlEventTouchUpInside];
    [head addArrangedSubview:self.countLabel];[head addArrangedSubview:self.addButton];
    [stack addArrangedSubview:head];

    self.cardsStack=[UIStackView new];self.cardsStack.axis=UILayoutConstraintAxisVertical;self.cardsStack.spacing=12;
    [stack addArrangedSubview:self.cardsStack];

    // Load existing setup into cards (migrates the old "=>" text automatically).
    NSString *rules=[MSGPPrefs.shared stringForKey:RulesKey];
    NSString *fallback=[MSGPPrefs.shared stringForKey:TextKey];
    if(!rules.length&&[fallback containsString:@"=>"])rules=fallback;
    NSMutableArray<NSArray *> *loaded=[NSMutableArray new];
    if(rules.length){
        NSString *norm=[[rules stringByReplacingOccurrencesOfString:@"\n" withString:@";"]
                         stringByReplacingOccurrencesOfString:@"\u2192" withString:@"=>"];
        for(NSString *part in [norm componentsSeparatedByString:@";"]){
            NSArray *kv=[part componentsSeparatedByString:@"=>"];
            if(kv.count<2)continue;
            NSString *when=[kv[0] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            NSString *rep=[[kv subarrayWithRange:NSMakeRange(1,kv.count-1)] componentsJoinedByString:@"=>"];
            rep=[rep stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            // Old "a || b" variants become separate cards (use Luân phiên).
            for(NSString *v in [rep componentsSeparatedByString:@"||"]){
                NSString *t=[v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if(t.length&&loaded.count<20)[loaded addObject:@[when,t]];
            }
        }
    }
    if(!loaded.count&&fallback.length&&![fallback containsString:@"=>"])
        [loaded addObject:@[@"",fallback]];
    if(!loaded.count)[loaded addObject:@[@"",@""]];
    for(NSArray *pair in loaded)
        [self.cardsStack addArrangedSubview:[self makeCardWhen:pair[0] reply:pair[1]]];
    [self refreshCount];

    self.groupsSwitch=[UISwitch new];self.groupsSwitch.on=[MSGPPrefs.shared rawBoolForKey:GroupsKey];
    [self addRow:stack title:@"Trả lời cả trong nhóm" hint:@"Tắt = chỉ trả lời chat riêng." view:self.groupsSwitch];

    self.waitSeg=[[UISegmentedControl alloc]initWithItems:@[@"Mọi tin",@"1 phút",@"5 phút",@"15 phút",@"1 giờ"]];
    double cd=[MSGPPrefs.shared doubleForKey:CooldownKey];
    self.waitSeg.selectedSegmentIndex=cd<=0?0:cd<=90?1:cd<=450?2:cd<=1350?3:4;
    [self addRow:stack title:@"Mỗi chat bao lâu được trả lời một lần"
        hint:@"Mặc định 5 phút như Hush, tránh trả lời dồn dập." view:self.waitSeg];

    self.pickSeg=[[UISegmentedControl alloc]initWithItems:@[@"Câu khớp đầu tiên",@"Luân phiên"]];
    self.pickSeg.selectedSegmentIndex=[[MSGPPrefs.shared stringForKey:PickKey] isEqualToString:@"turns"]?1:0;
    [self addRow:stack title:@"Khi nhiều câu cùng khớp"
        hint:@"Luân phiên: mỗi lần gửi câu khớp tiếp theo, không lặp một câu mãi." view:self.pickSeg];

    self.onlySwitch=[UISwitch new];self.onlySwitch.on=[MSGPPrefs.shared rawBoolForKey:OnlySelectedKey];
    [self addRow:stack title:@"Chỉ trả lời người được chọn"
        hint:@"Bật cho an toàn: chỉ rep người ghi ở dưới. Tắt = rep mọi người." view:self.onlySwitch];
    self.allowView=lemTextView(76);
    self.allowView.autocapitalizationType=UITextAutocapitalizationTypeWords;
    self.allowView.text=[[MSGPPrefs.shared stringForKey:AllowKey] stringByReplacingOccurrencesOfString:@", " withString:@"\n"];
    [self addRow:stack title:@"Người được trả lời"
        hint:@"Mỗi dòng một tên, ví dụ: Trịnh Chiến. Ghi một phần tên cũng được." view:self.allowView];

    self.scanSwitch=[UISwitch new];self.scanSwitch.on=[MSGPPrefs.shared rawBoolForKey:ScanKey];
    [self addRow:stack title:@"Quét hộp thư khi vào app"
        hint:@"Vào Messenger là rep các đoạn chưa đọc của người được chọn, tối đa 3 đoạn/lượt, cách nhau 6-18 giây." view:self.scanSwitch];

    self.testField=lemField(@"Gõ thử tin họ nhắn: chào");
    self.testField.delegate=self;
    [self.testField addTarget:self action:@selector(updatePreview) forControlEvents:UIControlEventEditingChanged];
    [self addRow:stack title:@"Thử trước" hint:@"{name} = tên người gửi, {message} = tin họ nhắn." view:self.testField];
    self.previewLabel=lemLabel(@"",15,YES);
    self.previewLabel.backgroundColor=UIColor.secondarySystemBackgroundColor;
    self.previewLabel.layer.cornerRadius=8;self.previewLabel.clipsToBounds=YES;
    [stack addArrangedSubview:self.previewLabel];
    [self updatePreview];
}
- (NSString *)draftRules{
    NSMutableArray *parts=[NSMutableArray new];
    for(LEMAutoReplyCard *c in [self cards]){
        NSString *when=[c.whenField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString *rep=[c.replyView.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        rep=[rep stringByReplacingOccurrencesOfString:@";" withString:@","];
        if(rep.length)[parts addObject:[NSString stringWithFormat:@"%@ => %@",when,rep]];
    }
    return [parts componentsJoinedByString:@"; "];
}
- (void)updatePreview{
    NSString *body=self.testField.text.length?self.testField.text:@"chào";
    NSString *reply=matchRules([self draftRules],body,@"Chiến");
    self.previewLabel.text=[NSString stringWithFormat:@"  Họ nhắn “%@”  →  Tự gửi: %@",
        body,reply.length?reply:@"(không trả lời — chưa khớp câu nào)"];
}
- (void)textViewDidChange:(UITextView *)tv{[self updatePreview];}
- (void)cancel{[self dismissViewControllerAnimated:YES completion:nil];}
- (void)save{
    LEMAutoReplyCard *firstInvalid=nil;
    for(LEMAutoReplyCard *c in [self cards]){
        NSString *when=[c.whenField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString *rep=[c.replyView.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        BOOL invalid=when.length&&!rep.length;
        c.errorLabel.hidden=!invalid;
        c.replyView.layer.borderColor=(invalid?UIColor.systemRedColor:UIColor.separatorColor).CGColor;
        if(invalid&&!firstInvalid)firstInvalid=c;
    }
    if(firstInvalid){[firstInvalid.replyView becomeFirstResponder];return;}
    NSString *rules=[self draftRules];
    [MSGPPrefs.shared setString:rules forKey:RulesKey];
    [MSGPPrefs.shared setString:@"" forKey:TextKey];
    [MSGPPrefs.shared setBool:self.groupsSwitch.on forKey:GroupsKey];
    double waits[]={0,60,300,900,3600};
    [MSGPPrefs.shared setDouble:waits[MAX(0,MIN(4,self.waitSeg.selectedSegmentIndex))] forKey:CooldownKey];
    [MSGPPrefs.shared setString:self.pickSeg.selectedSegmentIndex==1?@"turns":@"first" forKey:PickKey];
    [MSGPPrefs.shared setBool:self.onlySwitch.on forKey:OnlySelectedKey];
    NSString *allow=[self.allowView.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    [MSGPPrefs.shared setString:[allow stringByReplacingOccurrencesOfString:@"\n" withString:@", "] forKey:AllowKey];
    [MSGPPrefs.shared setBool:self.scanSwitch.on forKey:ScanKey];
    // Hush has no hidden extras: clear the old advanced fields so nothing
    // invisible changes behaviour behind the simple cards.
    [MSGPPrefs.shared setString:@"" forKey:ContactKey];
    [MSGPPrefs.shared setString:@"" forKey:BlockKey];
    [MSGPPrefs.shared setBool:NO forKey:SchedKey];
    [MSGPPrefs.shared setBool:NO forKey:AwayKey];
    [MSGPPrefs.shared setDouble:0 forKey:DelayKey];
    [MSGPPrefs.shared setDouble:0 forKey:RandDelayKey];
    generation++;pendingCount=0;
    if(lastReplyAt)@synchronized(lastReplyAt){[lastReplyAt removeAllObjects];}
    if(turnTaken)@synchronized(turnTaken){[turnTaken removeAllObjects];}
    [MSGPPrefs.shared commit];
    [self dismissViewControllerAnimated:YES completion:nil];
}
@end
void LEMAutoReplySettings(UIViewController *vc){
    UINavigationController *nav=[[UINavigationController alloc]initWithRootViewController:[LEMAutoReplySettingsVC new]];
    [vc presentViewController:nav animated:YES completion:nil];
}
__attribute__((constructor)) static void autoReplyBoot(void){ if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.facebook.Messenger"]) return; /* app-only: never run in appex/widget */

    dispatch_async(dispatch_get_main_queue(),^{
        seenMessages=[NSMutableDictionary new];lastReplyAt=[NSMutableDictionary new];
        armedAt=NSProcessInfo.processInfo.systemUptime;
        installHook();
        MSGPDiag(@"autoreply",@"boot enabled=%d hook=%d",[MSGPPrefs.shared boolForKey:EnabledKey],hookInstalled);
        for(NSNumber *d in @[@1,@4,@12,@30])
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(d.doubleValue*NSEC_PER_SEC)),dispatch_get_main_queue(),^{installHook();});
        for(NSNumber *d in @[@3,@6,@12])
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(d.doubleValue*NSEC_PER_SEC)),dispatch_get_main_queue(),^{scanInbox();});
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            for(NSNumber *d in @[@2,@5,@10])
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(d.doubleValue*NSEC_PER_SEC)),dispatch_get_main_queue(),^{scanInbox();});
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:MSGPSettingsDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            if(![MSGPPrefs.shared boolForKey:EnabledKey]){generation++;pendingCount=0;}
            installHook();MSGPDiag(@"autoreply",@"settings changed enabled=%d hook=%d",[MSGPPrefs.shared boolForKey:EnabledKey],hookInstalled);
        }];
    });
}
