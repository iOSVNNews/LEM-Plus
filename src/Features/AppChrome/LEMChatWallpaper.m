#import <UIKit/UIKit.h>
#import <PhotosUI/PhotosUI.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
extern NSString *LEMVerifiedChatIdentity(UIViewController *vc);
static char kState,kGesture,kPicker;
static NSString *const ChatOn=@"lem.wallpaper.chat";
static NSString *status=@"Chưa mở chat";
static NSString *lastLoggedStatus;
static void logStatus(NSString *value){status=value;if(![lastLoggedStatus isEqual:value]){lastLoggedStatus=[value copy];MSGPDiag(@"chatwallpaper",@"%@",value);}}
@interface LEMChatWallpaperState : NSObject
@property(nonatomic,copy) NSString *identity;
@property(nonatomic,strong) UIImageView *image;
@property(nonatomic,strong) NSMapTable<UIView *,id> *fills;
@property(nonatomic,weak) UIScrollView *list;
@property(nonatomic,strong) UIButton *button;
@property(nonatomic) NSTimeInterval lastCheck;
@property(nonatomic) NSUInteger listRetries;
@end
@implementation LEMChatWallpaperState
@end
@interface LEMChatWallpaperGestureTarget : NSObject
+ (instancetype)shared;
- (void)buttonTapped:(UIButton *)button;
- (void)showMenuForVC:(UIViewController *)vc;
@end
static NSURL *chatImageURL(NSString *identity){
    NSData *bytes=[identity dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(bytes.bytes,(CC_LONG)bytes.length,digest);
    NSMutableString *name=[NSMutableString new];for(NSUInteger i=0;i<sizeof(digest);i++)[name appendFormat:@"%02x",digest[i]];
    NSURL *base=[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *dir=[base URLByAppendingPathComponent:@"LEMMod/chat-wallpapers" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [dir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    return [dir URLByAppendingPathComponent:[name stringByAppendingString:@".jpg"]];
}
static BOOL chatMarker(UIView *v,NSUInteger depth,NSUInteger *budget){
    if(!v||!*budget||depth>12)return NO;(*budget)--;
    NSString *n=NSStringFromClass(v.class);
    if([n isEqualToString:@"MSGMessageBubbleView"]||[n hasSuffix:@".HCHKitBubbleView"]||[n hasSuffix:@"BubbleView"]||[n containsString:@"HCHKitUserBubbleGradientView"])return YES;
    for(UIView *c in v.subviews)if(chatMarker(c,depth+1,budget))return YES;
    return NO;
}
// Prefer a dominant scroll view that actually contains a message bubble.
// An empty/new or still-loading chat has no bubble yet, which used to
// leave the wallpaper unapplied until some later layout pass happened
// to retry; remember the largest dominant vertical scroll view as a
// fallback so the image still lands behind the (empty) list.
static UIScrollView *chatList(UIView *v,UIView *root,NSUInteger depth,NSUInteger *budget,UIScrollView **fallback){
    if(!v||!*budget||depth>20||v.hidden||v.alpha<.01||[v isKindOfClass:UIVisualEffectView.class])return nil;(*budget)--;
    if([v isKindOfClass:UIScrollView.class]&&v.bounds.size.width>=root.bounds.size.width*.85&&v.bounds.size.height>=root.bounds.size.height*.45){
        NSUInteger b=2500;if(chatMarker(v,0,&b))return (UIScrollView *)v;
        UIScrollView *sv=(UIScrollView *)v;
        BOOL horizontal=sv.contentSize.width>sv.bounds.size.width*1.5&&sv.contentSize.height<=sv.bounds.size.height+1;
        if(!horizontal&&(!*fallback||v.bounds.size.width*v.bounds.size.height>(*fallback).bounds.size.width*(*fallback).bounds.size.height))*fallback=sv;
    }
    for(UIView *c in v.subviews){UIScrollView *found=chatList(c,root,depth+1,budget,fallback);if(found)return found;}
    return nil;
}
static void clearFill(UIView *v,LEMChatWallpaperState *state){
    if(!v)return;
    UIColor *color=v.backgroundColor;
    if(color&&CGColorGetAlpha(color.CGColor)>.01){
        if(![state.fills objectForKey:v])[state.fills setObject:color forKey:v];
        v.backgroundColor=UIColor.clearColor;
    }
}
void LEMChatWallpaperRestore(UIViewController *vc){
    LEMChatWallpaperState *s=objc_getAssociatedObject(vc,&kState);if(!s)return;
    [s.image removeFromSuperview];[s.button removeFromSuperview];
    for(UIView *v in s.fills.keyEnumerator){UIColor *old=[s.fills objectForKey:v];if([v.backgroundColor isEqual:UIColor.clearColor])v.backgroundColor=old;}
    objc_setAssociatedObject(vc,&kState,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
void LEMChatWallpaperApply(UIViewController *vc){
    if(!NSThread.isMainThread||!vc.viewIfLoaded.window)return;
    BOOL enabled=[MSGPPrefs.shared boolForKey:ChatOn];
    UIGestureRecognizer *g=objc_getAssociatedObject(vc,&kGesture);g.enabled=enabled;
    LEMChatWallpaperState *s=objc_getAssociatedObject(vc,&kState);
    if(!enabled){if(s)LEMChatWallpaperRestore(vc);logStatus(@"OFF");return;}
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
    if(s&&now-s.lastCheck<.4)return;
    NSString *identity=LEMVerifiedChatIdentity(vc);
    if(!identity){LEMChatWallpaperRestore(vc);logStatus(@"unverified-chat");return;}
    if(s&&![s.identity isEqual:identity]){LEMChatWallpaperRestore(vc);s=nil;}
    if(!s){
        s=[LEMChatWallpaperState new];s.identity=identity;s.fills=[NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(vc,&kState,s,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIImage *img=[UIImage imageWithContentsOfFile:chatImageURL(identity).path];
        if(img){
            s.image=[[UIImageView alloc]initWithImage:img];s.image.contentMode=UIViewContentModeScaleAspectFill;s.image.clipsToBounds=YES;s.image.userInteractionEnabled=NO;s.image.accessibilityElementsHidden=YES;UIView *shade=[[UIView alloc]initWithFrame:s.image.bounds];shade.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;shade.backgroundColor=[UIColor.blackColor colorWithAlphaComponent:.22];shade.userInteractionEnabled=NO;[s.image addSubview:shade];
        }
    }
    s.lastCheck=now;
    if(!s.button){
        s.button=[UIButton buttonWithType:UIButtonTypeSystem];
        [s.button setTitle:@"Ảnh nền LEM" forState:UIControlStateNormal];
        s.button.titleLabel.font=[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        [s.button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        s.button.backgroundColor=[UIColor.blackColor colorWithAlphaComponent:.55];
        s.button.layer.cornerRadius=14;s.button.clipsToBounds=YES;
        s.button.accessibilityLabel=@"Chọn ảnh nền riêng chỉ trên máy này";
        [s.button addTarget:[LEMChatWallpaperGestureTarget shared] action:@selector(buttonTapped:) forControlEvents:UIControlEventTouchUpInside];
    }
    if(s.button.superview!=vc.view)[vc.view addSubview:s.button];
    CGFloat bw=104,bh=30;CGFloat top=MAX(vc.view.safeAreaInsets.top+58,vc.view.bounds.size.height-vc.view.safeAreaInsets.bottom-118);
    s.button.frame=CGRectMake(MAX(8,vc.view.bounds.size.width-bw-10),top,bw,bh);
    [vc.view bringSubviewToFront:s.button];
    if(!s.image){logStatus(@"no-image-for-chat local-only");return;}
    UIView *root=vc.view;UIScrollView *list=s.list;BOOL usedFallback=NO;
    if(!list||![list isDescendantOfView:root]){
        NSUInteger budget=3500;UIScrollView *fallback=nil;
        list=chatList(root,root,0,&budget,&fallback);
        if(!list){list=fallback;usedFallback=list!=nil;}
        s.list=list;
    }
    if(!list){
        logStatus(@"message-list-not-found");
        // Layout may have run before the list existed and then gone
        // quiet; retry a few times instead of staying unapplied.
        if(s.listRetries<8){
            s.listRetries++;
            __weak UIViewController *weakVC=vc;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.6*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                UIViewController *strongVC=weakVC;
                if(strongVC)LEMChatWallpaperApply(strongVC);
            });
        }
        return;
    }
    s.listRetries=0;
    UIView *host=list.superview?:root;
    s.image.frame=[host convertRect:root.bounds fromView:root];
    s.image.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    if(s.image.superview!=host)[host insertSubview:s.image belowSubview:list];
    else [host insertSubview:s.image belowSubview:list];
    clearFill(root,s);
    for(UIView *v=list;v&&v!=root;v=v.superview)clearFill(v,s);
    [root bringSubviewToFront:s.button];
    if([list isKindOfClass:UITableView.class])clearFill(((UITableView *)list).backgroundView,s);
    else if([list isKindOfClass:UICollectionView.class])clearFill(((UICollectionView *)list).backgroundView,s);
    logStatus([NSString stringWithFormat:@"applied local-only list=%@%@",NSStringFromClass(list.class),usedFallback?@" fallback-no-bubble":@""]);
}
@interface LEMChatWallpaperPicker : NSObject <PHPickerViewControllerDelegate>
@property(nonatomic,weak) UIViewController *owner;
@property(nonatomic,copy) NSString *identity;
@end
@implementation LEMChatWallpaperPicker
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results{
    [picker dismissViewControllerAnimated:YES completion:nil];
    NSItemProvider *provider=results.firstObject.itemProvider;
    if(![provider canLoadObjectOfClass:UIImage.class])return;
    [provider loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> object,NSError *error){
        if(![object isKindOfClass:UIImage.class])return;
        UIImage *img=(UIImage *)object;CGFloat longest=MAX(img.size.width,img.size.height);if(longest<=0)return;
        CGFloat ratio=MIN(1,1440.0/longest);CGSize size=CGSizeMake(MAX(1,img.size.width*ratio),MAX(1,img.size.height*ratio));
        UIGraphicsImageRendererFormat *fmt=[UIGraphicsImageRendererFormat defaultFormat];fmt.scale=1;fmt.opaque=YES;
        UIImage *normalized=[[[UIGraphicsImageRenderer alloc]initWithSize:size format:fmt] imageWithActions:^(UIGraphicsImageRendererContext *ctx){[img drawInRect:(CGRect){CGPointZero,size}];}];
        NSData *data=UIImageJPEGRepresentation(normalized,.88);
        if(!data||![data writeToURL:chatImageURL(self.identity) atomically:YES])return;
        dispatch_async(dispatch_get_main_queue(),^{
            UIViewController *vc=self.owner;if(vc&&[LEMVerifiedChatIdentity(vc) isEqual:self.identity]){LEMChatWallpaperRestore(vc);LEMChatWallpaperApply(vc);}
        });
    }];
}
@end
@implementation LEMChatWallpaperGestureTarget
+ (instancetype)shared{static LEMChatWallpaperGestureTarget *t;static dispatch_once_t once;dispatch_once(&once,^{t=[self new];});return t;}
- (void)buttonTapped:(UIButton *)button{
    UIResponder *responder=button;
    while(responder&&![responder isKindOfClass:UIViewController.class])responder=responder.nextResponder;
    [self showMenuForVC:(UIViewController *)responder];
}
- (void)choose:(UILongPressGestureRecognizer *)g{
    if(g.state!=UIGestureRecognizerStateBegan||![MSGPPrefs.shared boolForKey:ChatOn])return;
    UIResponder *responder=g.view;
    while(responder&&![responder isKindOfClass:UIViewController.class])responder=responder.nextResponder;
    [self showMenuForVC:(UIViewController *)responder];
}
- (void)showMenuForVC:(UIViewController *)vc{
    if(!vc||vc.presentedViewController||![MSGPPrefs.shared boolForKey:ChatOn])return;
    NSString *identity=LEMVerifiedChatIdentity(vc);
    if(!identity){
        UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"Wallpaper Pro" message:@"Chưa xác minh được cuộc trò chuyện." preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];[vc presentViewController:alert animated:YES completion:nil];return;
    }
    UIAlertController *menu=[UIAlertController alertControllerWithTitle:@"Ảnh nền chat này" message:@"Chỉ mình anh thấy trên máy này. Không đổi chủ đề Facebook, người kia không thấy và không nhận thông báo." preferredStyle:UIAlertControllerStyleAlert];
    __weak UIViewController *weakVC=vc;
    [menu addAction:[UIAlertAction actionWithTitle:@"Chọn ảnh" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        UIViewController *owner=weakVC;if(!owner)return;
        LEMChatWallpaperPicker *delegate=[LEMChatWallpaperPicker new];delegate.owner=owner;delegate.identity=identity;
        objc_setAssociatedObject(owner,&kPicker,delegate,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        PHPickerConfiguration *cfg=[[PHPickerConfiguration alloc]init];cfg.filter=PHPickerFilter.imagesFilter;cfg.selectionLimit=1;
        PHPickerViewController *picker=[[PHPickerViewController alloc]initWithConfiguration:cfg];picker.delegate=delegate;
        dispatch_async(dispatch_get_main_queue(),^{[owner presentViewController:picker animated:YES completion:nil];});
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Xóa ảnh riêng" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        [NSFileManager.defaultManager removeItemAtURL:chatImageURL(identity) error:nil];LEMChatWallpaperRestore(weakVC);LEMChatWallpaperApply(weakVC);
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];[vc presentViewController:menu animated:YES completion:nil];
}
@end
void LEMChatWallpaperAttach(UIViewController *vc){
    if(!vc.isViewLoaded)return;
    UILongPressGestureRecognizer *g=objc_getAssociatedObject(vc,&kGesture);
    if(!g){g=[[UILongPressGestureRecognizer alloc]initWithTarget:[LEMChatWallpaperGestureTarget shared] action:@selector(choose:)];g.numberOfTouchesRequired=3;g.minimumPressDuration=.7;g.cancelsTouchesInView=NO;
        [vc.view addGestureRecognizer:g];objc_setAssociatedObject(vc,&kGesture,g,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    g.enabled=[MSGPPrefs.shared boolForKey:ChatOn];
}
NSString *LEMChatWallpaperReport(void){return [NSString stringWithFormat:@"Wallpaper chat: %@ | %@",[MSGPPrefs.shared boolForKey:ChatOn]?@"ON":@"OFF",status];}
