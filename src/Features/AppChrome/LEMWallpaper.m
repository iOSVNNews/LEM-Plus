#import "LEMWallpaper.h"
#import "LEMStartupGuard.h"
#import "MSGPPrefs.h"
#import "MSGPlus.h"
#import <PhotosUI/PhotosUI.h>
#import <CoreImage/CoreImage.h>
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>

static NSString *const KOn=@"lem.wallpaper.enabled", *const KOpacity=@"lem.wallpaper.opacity", *const KBlur=@"lem.wallpaper.blur", *const KDark=@"lem.wallpaper.dark";
static NSString *const KZoom=@"lem.wallpaper.zoom",*const KX=@"lem.wallpaper.x",*const KY=@"lem.wallpaper.y",*const KAuto=@"lem.wallpaper.autoShade";
static char kFill,kWallpaper,kOldListFill;
static NSHashTable<UIView *> *roots,*wordmarks,*cleared;
static UIImage *cachedImage;
static CGFloat cachedBlur=-1;
static NSString *lastRoot=@"none";
static NSUInteger lastLists=0;
static BOOL updating=NO;
static NSMutableOrderedSet<NSString *> *listProbe,*fillProbe;
static NSHashTable<UIView *> *activeLists;
static NSTimer *wallpaperTimer;
static char kNeutralFill,kNeutralOpaque,kLayerFill,kLayerOpaque;
static NSHashTable<CALayer *> *clearedLayers;
static NSMutableOrderedSet<NSString *> *rowProbe;
static NSHashTable<UIView *> *renderedBackings;
static char kBackingAlpha;
static NSUInteger segmentedCount=0;

static NSURL *imageURL(void) {
    NSURL *base=[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *dir=[base URLByAppendingPathComponent:@"LEMMod" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir URLByAppendingPathComponent:@"inbox.jpg"];
}
static double amount(NSString *key){return MAX(0,MIN(1,[MSGPPrefs.shared doubleForKey:key]));}
static void fitWallpaper(UIImageView *v,UIView *host){
    if(!v||!host)return;
    CGFloat scale=1+amount(KZoom);CGSize size=host.bounds.size;
    v.transform=CGAffineTransformIdentity;
    v.bounds=(CGRect){CGPointZero,CGSizeMake(size.width*scale,size.height*scale)};
    v.center=CGPointMake(size.width*.5+(amount(KX)-.5)*size.width*(scale-1),size.height*.5+(amount(KY)-.5)*size.height*(scale-1));
}
static CGFloat effectiveShade(UIView *v){return [MSGPPrefs.shared boolForKey:KAuto]&&v.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark?MAX(amount(KDark),.26):amount(KDark);}
// Settings preview follows the saved choice even while Pause-all masks runtime.
static CGFloat previewShade(UIView *v){return [MSGPPrefs.shared rawBoolForKey:KAuto]&&v.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark?MAX(amount(KDark),.26):amount(KDark);}
static void restore(UIView *v,char *key){
    id old=objc_getAssociatedObject(v,key);
    if(!old)return;
    if([v.backgroundColor isEqual:UIColor.clearColor])v.backgroundColor=old==NSNull.null?nil:old;
    objc_setAssociatedObject(v,key,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void clear(UIView *v,char *key){
    if(!objc_getAssociatedObject(v,key))objc_setAssociatedObject(v,key,v.backgroundColor?:NSNull.null,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if(![v.backgroundColor isEqual:UIColor.clearColor])v.backgroundColor=UIColor.clearColor;
    [cleared addObject:v];
}
static void restoreNeutral(UIView *v){
    id old=objc_getAssociatedObject(v,&kNeutralFill);
    if(old&&[v.backgroundColor isEqual:UIColor.clearColor])v.backgroundColor=old==NSNull.null?nil:old;
    NSNumber *opaque=objc_getAssociatedObject(v,&kNeutralOpaque);
    if(opaque&&!v.opaque)v.opaque=opaque.boolValue;
    objc_setAssociatedObject(v,&kNeutralFill,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(v,&kNeutralOpaque,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void restoreRendered(UIView *v){
    NSNumber *old=objc_getAssociatedObject(v,&kBackingAlpha);
    if(old){if(v.alpha<.001)v.alpha=old.doubleValue;objc_setAssociatedObject(v,&kBackingAlpha,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);}
}
static void restoreAll(void){
    for(UIView *v in renderedBackings.allObjects)restoreRendered(v);
    [renderedBackings removeAllObjects];segmentedCount=0;
    [wallpaperTimer invalidate];wallpaperTimer=nil;
    [activeLists removeAllObjects];
    for(CALayer *l in clearedLayers.allObjects){
        id old=objc_getAssociatedObject(l,&kLayerFill);
        if(old&&(!l.backgroundColor||CGColorGetAlpha(l.backgroundColor)<.01))l.backgroundColor=old==NSNull.null?NULL:(__bridge CGColorRef)old;
        NSNumber *opaque=objc_getAssociatedObject(l,&kLayerOpaque);if(opaque&&!l.opaque)l.opaque=opaque.boolValue;
        objc_setAssociatedObject(l,&kLayerFill,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);objc_setAssociatedObject(l,&kLayerOpaque,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [clearedLayers removeAllObjects];
    for(UIView *v in roots.allObjects){
        [objc_getAssociatedObject(v,&kWallpaper) removeFromSuperview];
        objc_setAssociatedObject(v,&kWallpaper,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        restore(v,&kFill);
    }
    for(UIView *v in cleared.allObjects){restoreNeutral(v);restore(v,&kFill);restore(v,&kOldListFill);}
    [roots removeAllObjects];[cleared removeAllObjects];lastRoot=@"none";lastLists=0;
}
static UIImage *processedImage(void){
    CGFloat blur=amount(KBlur);
    if(cachedImage && fabs(cachedBlur-blur)<.001)return cachedImage;
    UIImage *img=[UIImage imageWithContentsOfFile:imageURL().path];
    if(!img)return nil;
    cachedBlur=blur;
    if(blur>.001 && img.CGImage){
        CIImage *input=[CIImage imageWithCGImage:img.CGImage];
        CIFilter *filter=[CIFilter filterWithName:@"CIGaussianBlur"];
        [filter setValue:[input imageByClampingToExtent] forKey:kCIInputImageKey];
        [filter setValue:@(blur*24) forKey:kCIInputRadiusKey];
        CIImage *result=[filter.outputImage imageByCroppingToRect:input.extent];
        static CIContext *ctx;static dispatch_once_t once;
        dispatch_once(&once,^{ctx=[CIContext contextWithOptions:nil];});
        CGImageRef cg=result?[ctx createCGImage:result fromRect:input.extent]:NULL;
        if(cg){img=[UIImage imageWithCGImage:cg];CGImageRelease(cg);}
    }
    cachedImage=img;return img;
}
static BOOL inboxClass(NSString *n){
    n=n.lowercaseString;
    return [n containsString:@"threadlist"]||[n containsString:@"inbox"]||[n containsString:@"chatlist"]||[n containsString:@"threadrow"]||[n containsString:@"threadcell"]||[n containsString:@"conversationrow"]||[n containsString:@"conversationcell"];
}
static BOOL containsInboxRows(UIView *v,NSUInteger depth,NSUInteger *budget){
    if(!*budget||depth>7||v.hidden)return NO;
    (*budget)--;
    if(inboxClass(NSStringFromClass(v.class)))return YES;
    for(UIView *sub in v.subviews)if(containsInboxRows(sub,depth+1,budget))return YES;
    return NO;
}
static BOOL inboxList(UIView *v,UIView *root){
    if(![v isKindOfClass:UIScrollView.class])return NO;
    CGRect r=[v convertRect:v.bounds toView:root];
    if(listProbe.count<18&&r.size.width>=root.bounds.size.width*.60&&r.size.height>=100){
        [listProbe addObject:[NSString stringWithFormat:@"%@ %.0fx%.0f parent:%@ root:%@",NSStringFromClass(v.class),r.size.width,r.size.height,NSStringFromClass(v.superview.class),NSStringFromClass(root.class)]];
    }
    if(r.size.width<root.bounds.size.width*.78 || r.size.height<root.bounds.size.height*.34)return NO;
    for(UIView *p=v;p;p=p.superview){
        if(inboxClass(NSStringFromClass(p.class)))return YES;
        if(p==root)break;
    }
    NSUInteger budget=500;
    return containsInboxRows(v,0,&budget);
}
static void findLists(UIView *root,UIView *v,NSMutableArray<UIView *> *lists,NSUInteger depth,NSUInteger *budget){
    if(!*budget||depth>16||v.hidden||v.alpha<.01||[v isKindOfClass:UIVisualEffectView.class])return;
    (*budget)--;
    if(inboxList(v,root)){[lists addObject:v];return;}
    for(UIView *c in v.subviews)findLists(root,c,lists,depth+1,budget);
}
// Clear only neutral backing surfaces spanning most of the inbox width.
// Do not modify labels, image views, controls, selection states or glass.
static BOOL neutralColor(UIColor *color){
    CGFloat r=0,g=0,b=0,a=0,white=0;
    if(!color)return NO;
    if(![color getRed:&r green:&g blue:&b alpha:&a]){
        if(![color getWhite:&white alpha:&a])return NO;
        r=g=b=white;
    }
    CGFloat hi=MAX(r,MAX(g,b)),lo=MIN(r,MIN(g,b));
    return a>.50 && hi-lo<.09 && (hi>.86||hi<.18);
}
static BOOL neutralBacking(UIView *v){return neutralColor([v.backgroundColor resolvedColorWithTraitCollection:v.traitCollection]);}
static void clearBackingLayer(CALayer *layer,CGFloat minWidth,NSUInteger depth,NSUInteger *budget){
    if(!layer||!*budget||depth>5||layer.hidden||layer.opacity<.01)return;(*budget)--;
    if([layer.delegate isKindOfClass:UIView.class]||[layer isKindOfClass:CATextLayer.class])return;
    if(layer.bounds.size.width>=minWidth&&layer.bounds.size.height>=24&&layer.backgroundColor&&neutralColor([UIColor colorWithCGColor:layer.backgroundColor])){
        if(!objc_getAssociatedObject(layer,&kLayerFill)){
            objc_setAssociatedObject(layer,&kLayerFill,(__bridge id)layer.backgroundColor,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(layer,&kLayerOpaque,@(layer.opaque),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        layer.backgroundColor=UIColor.clearColor.CGColor;layer.opaque=NO;[clearedLayers addObject:layer];
    }
    for(CALayer *child in layer.sublayers)clearBackingLayer(child,minWidth,depth+1,budget);
}
// Explicit leaf backing from device diagnostics. Never hide the containing row.
static BOOL isRowBacking(UIView *v,UIView *list){
    if(![NSStringFromClass(v.class) isEqualToString:@"MDSBackgroundView"]||v.subviews.count)return NO;
    CGRect f=[v convertRect:v.bounds toView:list];
    if(f.size.width<list.bounds.size.width*.85||f.size.height<30||f.size.height>200)return NO;
    for(UIView *p=v.superview;p&&p!=list;p=p.superview){
        if([p isKindOfClass:UITableViewCell.class])return f.size.height<=p.bounds.size.height+2;
        if([p isKindOfClass:UIControl.class])return NO;
    }
    return NO;
}
static void suppressBacking(UIView *v){
    if(!objc_getAssociatedObject(v,&kBackingAlpha)){
        objc_setAssociatedObject(v,&kBackingAlpha,@(v.alpha),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [renderedBackings addObject:v];
    }
    if(v.alpha>.001)v.alpha=0;
}
static void clearSegmented(UIView *v){
    if(![NSStringFromClass(v.class) isEqualToString:@"MDSSegmentedControl"])return;
    clear(v,&kOldListFill);
    for(UIView *child in v.subviews){
        if([child isKindOfClass:UICollectionView.class]){
            UICollectionView *cv=(id)child;clear(cv,&kOldListFill);
            if(cv.backgroundView)clear(cv.backgroundView,&kOldListFill);
            for(UIView *b in cv.subviews){
                if([b isKindOfClass:UICollectionViewCell.class]||[b isKindOfClass:UIControl.class]||b.subviews.count)continue;
                if(b.bounds.size.width>=cv.bounds.size.width*.9&&b.bounds.size.height>=cv.bounds.size.height*.8&&[NSStringFromClass(b.class) isEqualToString:@"MDSBackgroundView"])suppressBacking(b);
            }
        }else if(child.subviews.count==0&&[NSStringFromClass(child.class) isEqualToString:@"MDSBackgroundView"]&&child.bounds.size.width>=v.bounds.size.width*.9)suppressBacking(child);
    }
    segmentedCount++;
}
static void clearNeutral(UIView *v,UIView *list,NSUInteger depth,NSUInteger *budget){
    if(!v||!*budget||depth>24||v.hidden)return;
    (*budget)--;
    if(isRowBacking(v,list)){suppressBacking(v);return;}
    if(v.alpha<.01)return;
    clearSegmented(v);
    if([v isKindOfClass:UILabel.class]||[v isKindOfClass:UIControl.class]||[v isKindOfClass:UIVisualEffectView.class]||[v isKindOfClass:UITextView.class]||[v isKindOfClass:UITextField.class])return;
    NSString *name=NSStringFromClass(v.class),*n=name.lowercaseString;
    if([n containsString:@"avatar"]||[n containsString:@"badge"]||[n containsString:@"reaction"]||[n containsString:@"separator"]||[n containsString:@"highlight"]||[n containsString:@"selected"]||[n containsString:@"glass"])return;
    CGRect f=[v convertRect:v.bounds toView:list];
    BOOL wide=f.size.width>=list.bounds.size.width*.72&&f.size.height>=24;
    BOOL strip=f.size.width>=list.bounds.size.width*.60&&f.size.height>=24&&f.size.height<=48;
    if((wide||strip)&&neutralBacking(v)){
        if(!objc_getAssociatedObject(v,&kNeutralFill)){
            objc_setAssociatedObject(v,&kNeutralFill,v.backgroundColor?:NSNull.null,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if(!objc_getAssociatedObject(v,&kNeutralOpaque))objc_setAssociatedObject(v,&kNeutralOpaque,@(v.opaque),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        v.backgroundColor=UIColor.clearColor;v.opaque=NO;
        [cleared addObject:v];
        if(fillProbe.count<24)[fillProbe addObject:[NSString stringWithFormat:@"%@ %.0fx%.0f",name,f.size.width,f.size.height]];
    }
    if(wide||strip){
        if(v.opaque&&! [v isKindOfClass:UIImageView.class]){
            if(!objc_getAssociatedObject(v,&kNeutralOpaque))objc_setAssociatedObject(v,&kNeutralOpaque,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            v.opaque=NO;[cleared addObject:v];
        }
        NSUInteger layerBudget=80;for(CALayer *layer in v.layer.sublayers)clearBackingLayer(layer,list.bounds.size.width*.60,0,&layerBudget);
        if(rowProbe.count<40){
            [rowProbe addObject:[NSString stringWithFormat:@"%@ %.0fx%.0f | fill %d opaque %d contents %d layers %lu",name,f.size.width,f.size.height,neutralBacking(v),v.opaque,v.layer.contents!=nil,(unsigned long)v.layer.sublayers.count]];
        }
    }
    for(UIView *child in v.subviews)clearNeutral(child,list,depth+1,budget);
}
static void clearList(UIView *list,UIView *root){
    for(UIView *p=list;p && p!=root;p=p.superview)clear(p,&kOldListFill);
    if([list isKindOfClass:UITableView.class]){
        UITableView *t=(id)list;
        if(t.backgroundView)clear(t.backgroundView,&kOldListFill);
        for(UITableViewCell *cell in t.visibleCells){clear(cell,&kOldListFill);clear(cell.contentView,&kOldListFill);if(cell.backgroundView)clear(cell.backgroundView,&kOldListFill);}
    }else if([list isKindOfClass:UICollectionView.class]){
        UICollectionView *c=(id)list;
        if(c.backgroundView)clear(c.backgroundView,&kOldListFill);
        for(UICollectionViewCell *cell in c.visibleCells){clear(cell,&kOldListFill);clear(cell.contentView,&kOldListFill);if(cell.backgroundView)clear(cell.backgroundView,&kOldListFill);}
    }
    NSUInteger budget=5500;
    clearNeutral(list,list,0,&budget);
    if([list isKindOfClass:UITableView.class]){
        for(UITableViewCell *cell in ((UITableView *)list).visibleCells){NSUInteger rowBudget=600;clearNeutral(cell,list,0,&rowBudget);}
    }
}
static void updateListSurfaces(void){
    if(updating||![MSGPPrefs.shared boolForKey:KOn])return;
    segmentedCount=0;
    for(UIView *v in renderedBackings.allObjects){
        BOOL inside=NO;for(UIView *list in activeLists.allObjects)if([v isDescendantOfView:list]){inside=YES;break;}
        if(!inside){restoreRendered(v);[renderedBackings removeObject:v];}
    }
    for(UIView *root in roots.allObjects){
        if(!root.window||root.hidden)continue;
        UIView *container=objc_getAssociatedObject(root,&kWallpaper);
        fitWallpaper((UIImageView *)[container viewWithTag:1],container);[container viewWithTag:2].alpha=effectiveShade(container);
        for(UIView *list in activeLists.allObjects){
            if(list.window&&[list isDescendantOfView:root])clearList(list,root);
        }
    }
}
void LEMApplyInboxWallpaper(UIView *wordmark){
    if(!NSThread.isMainThread||!wordmarks||updating)return;
    if(wordmark.window)[wordmarks addObject:wordmark];
    if(![MSGPPrefs.shared boolForKey:KOn]||!wordmark.window||wordmark.hidden){restoreAll();return;}
    UIImage *img=processedImage();if(!img){restoreAll();return;}
    UIView *root=nil;NSMutableArray<UIView *> *lists=nil;
    [listProbe removeAllObjects];
    for(UIView *p=wordmark.superview;p&&p!=wordmark.window;p=p.superview){
        if(p.bounds.size.width<wordmark.window.bounds.size.width*.85||p.bounds.size.height<wordmark.window.bounds.size.height*.60)continue;
        NSMutableArray *hits=[NSMutableArray array];NSUInteger budget=1800;findLists(p,p,hits,0,&budget);
        if(hits.count){root=p;lists=hits;break;}
    }
    if(!root){restoreAll();lastRoot=@"inbox list not recognized";return;}
    updating=YES;
    for(UIView *old in roots.allObjects)if(old!=root){restoreAll();break;}
    UIView *container=objc_getAssociatedObject(root,&kWallpaper);
    if(!container){
        container=[[UIView alloc]initWithFrame:root.bounds];container.userInteractionEnabled=NO;container.accessibilityElementsHidden=YES;
        container.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        container.clipsToBounds=YES;
        UIImageView *image=[[UIImageView alloc]initWithFrame:container.bounds];image.tag=1;image.contentMode=UIViewContentModeScaleAspectFill;image.clipsToBounds=YES;
        image.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        [container addSubview:image];
        UIView *shade=[[UIView alloc]initWithFrame:container.bounds];shade.tag=2;shade.autoresizingMask=image.autoresizingMask;shade.backgroundColor=UIColor.blackColor;
        [container addSubview:shade];
        objc_setAssociatedObject(root,&kWallpaper,container,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [root insertSubview:container atIndex:0];[roots addObject:root];
    }
    container.frame=root.bounds;container.backgroundColor=UIColor.systemBackgroundColor;
    UIImageView *image=(id)[container viewWithTag:1];image.image=img;image.alpha=amount(KOpacity);fitWallpaper(image,container);
    [container viewWithTag:2].alpha=effectiveShade(container);
    clear(root,&kFill);
    // Only clear the known inbox list and the path from header to its container.
    for(UIView *p=wordmark.superview;p&&p!=root;p=p.superview)clear(p,&kOldListFill);
    [activeLists removeAllObjects];
    [fillProbe removeAllObjects];[rowProbe removeAllObjects];segmentedCount=0;
    for(UIView *list in lists){[activeLists addObject:list];clearList(list,root);}
    if(!wallpaperTimer){
        wallpaperTimer=[NSTimer timerWithTimeInterval:.75 repeats:YES block:^(NSTimer *timer){if(LEMStartupIsReady())updateListSurfaces();}];
        [NSRunLoop.mainRunLoop addTimer:wallpaperTimer forMode:NSRunLoopCommonModes];
    }
    lastRoot=NSStringFromClass(root.class);lastLists=lists.count;
    updating=NO;
}
NSString *LEMWallpaperReport(void){
    return [NSString stringWithFormat:@"Ảnh nền: %@ | ảnh %@ | opacity %.0f%% | blur %.0f%% | tối %.0f%%\nInbox host: %@ | danh sách %lu | view nền %lu\nInbox probes: %@\nWallpaper cleared: %lu | %@\nBacking layers: %lu | rendered hidden %lu | segmented %lu\nRow probes: %@",
       [MSGPPrefs.shared boolForKey:KOn]?@"ON":@"OFF",[NSFileManager.defaultManager fileExistsAtPath:imageURL().path]?@"có":@"không",amount(KOpacity)*100,amount(KBlur)*100,amount(KDark)*100,lastRoot,(unsigned long)lastLists,(unsigned long)roots.count,[[listProbe array] componentsJoinedByString:@" | "],(unsigned long)cleared.count,[[fillProbe array] componentsJoinedByString:@" | "],(unsigned long)clearedLayers.count,(unsigned long)renderedBackings.count,(unsigned long)segmentedCount,[[rowProbe array] componentsJoinedByString:@" | "]];
}
static void refresh(void){
    for(UIView *w in wordmarks.allObjects)if(w.window){LEMApplyInboxWallpaper(w);return;}
    restoreAll();
}
__attribute__((constructor)) static void boot(void){ if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.facebook.Messenger"]) return; /* app-only: never run in appex/widget */

    dispatch_async(dispatch_get_main_queue(), ^{
        roots=[NSHashTable weakObjectsHashTable];wordmarks=[NSHashTable weakObjectsHashTable];cleared=[NSHashTable weakObjectsHashTable];listProbe=[NSMutableOrderedSet new];fillProbe=[NSMutableOrderedSet new];activeLists=[NSHashTable weakObjectsHashTable];clearedLayers=[NSHashTable weakObjectsHashTable];rowProbe=[NSMutableOrderedSet new];renderedBackings=[NSHashTable weakObjectsHashTable];
        [NSNotificationCenter.defaultCenter addObserverForName:MSGPSettingsDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){refresh();}];
    });
}

@interface LEMWallpaperController : UIViewController <PHPickerViewControllerDelegate>
@property(nonatomic,strong) UIImageView *preview;
@property(nonatomic,strong) UIView *shade;
@property(nonatomic,strong) UISwitch *toggle;
@property(nonatomic,strong) UIStackView *stack;
@end
@implementation LEMWallpaperController
- (void)viewDidLoad{
    [super viewDidLoad];self.title=@"Ảnh nền Messenger";self.view.backgroundColor=UIColor.systemBackgroundColor;
    UIScrollView *scroll=[UIScrollView new];scroll.translatesAutoresizingMaskIntoConstraints=NO;[self.view addSubview:scroll];
    self.stack=[[UIStackView alloc]init];self.stack.axis=UILayoutConstraintAxisVertical;self.stack.spacing=14;self.stack.translatesAutoresizingMaskIntoConstraints=NO;[scroll addSubview:self.stack];
    UILayoutGuide *safe=self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],[scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],[scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],[scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
       [self.stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:18],[self.stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-18],[self.stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:20],[self.stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-20],[self.stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-40]]];
    UILabel *title=[UILabel new];title.text=@"Bật ảnh nền riêng";title.font=[UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    self.toggle=[UISwitch new];self.toggle.on=[MSGPPrefs.shared rawBoolForKey:KOn];[self.toggle addTarget:self action:@selector(toggleChanged:) forControlEvents:UIControlEventValueChanged];
    UIStackView *row=[[UIStackView alloc]initWithArrangedSubviews:@[title,self.toggle]];row.axis=UILayoutConstraintAxisHorizontal;row.alignment=UIStackViewAlignmentCenter;[self.stack addArrangedSubview:row];
    UIView *frame=[UIView new];frame.backgroundColor=UIColor.systemBackgroundColor;frame.layer.cornerRadius=20;frame.clipsToBounds=YES;[frame.heightAnchor constraintEqualToConstant:260].active=YES;
    self.preview=[[UIImageView alloc]init];self.preview.contentMode=UIViewContentModeScaleAspectFill;self.preview.clipsToBounds=YES;self.preview.translatesAutoresizingMaskIntoConstraints=YES;self.preview.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;[frame addSubview:self.preview];
    self.shade=[UIView new];self.shade.backgroundColor=UIColor.blackColor;self.shade.userInteractionEnabled=NO;self.shade.translatesAutoresizingMaskIntoConstraints=NO;[frame addSubview:self.shade];
    for(UIView *v in @[self.shade])[NSLayoutConstraint activateConstraints:@[[v.topAnchor constraintEqualToAnchor:frame.topAnchor],[v.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor],[v.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor],[v.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor]]];
    [self.stack addArrangedSubview:frame];
    [self addButton:@"Chọn ảnh từ thư viện" action:@selector(choose)];
    [self addSlider:@"Độ hiển thị ảnh" key:KOpacity tag:1];[self addSlider:@"Độ làm mờ" key:KBlur tag:2];[self addSlider:@"Độ tối ảnh nền" key:KDark tag:3];
    [self addSlider:@"Thu phóng ảnh" key:KZoom tag:4];[self addSlider:@"Vị trí ngang" key:KX tag:5];[self addSlider:@"Vị trí dọc" key:KY tag:6];
    UISwitch *autoShade=[UISwitch new];autoShade.on=[MSGPPrefs.shared rawBoolForKey:KAuto];[autoShade addTarget:self action:@selector(autoShadeChanged:) forControlEvents:UIControlEventValueChanged];
    UILabel *autoLabel=[UILabel new];autoLabel.text=@"Tự làm tối khi bật Dark Mode";autoLabel.numberOfLines=0;
    UIStackView *autoRow=[[UIStackView alloc]initWithArrangedSubviews:@[autoLabel,autoShade]];autoRow.alignment=UIStackViewAlignmentCenter;autoRow.spacing=8;[self.stack addArrangedSubview:autoRow];
    [self addButton:@"Xóa ảnh và trở về nền gốc" action:@selector(resetImage)];
    UILabel *foot=[UILabel new];foot.text=@"Ảnh chỉ lưu trong ứng dụng trên máy. Bản thử nghiệm áp dụng cho danh sách tin nhắn, không thay ảnh nền từng cuộc chat.";foot.numberOfLines=0;foot.textColor=UIColor.secondaryLabelColor;foot.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];[self.stack addArrangedSubview:foot];
    [self updatePreview];
}
- (void)addButton:(NSString *)title action:(SEL)action{
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];[b setTitle:title forState:UIControlStateNormal];[b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];[b.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES;[self.stack addArrangedSubview:b];
}
- (void)addSlider:(NSString *)title key:(NSString *)key tag:(NSInteger)tag{
    UILabel *l=[UILabel new];l.text=title;[self.stack addArrangedSubview:l];
    UISlider *s=[UISlider new];s.minimumValue=0;s.maximumValue=1;s.value=amount(key);s.tag=tag;
    [s addTarget:self action:@selector(sliderPreview:) forControlEvents:UIControlEventValueChanged];
    [s addTarget:self action:@selector(sliderCommit:) forControlEvents:UIControlEventTouchUpInside|UIControlEventTouchUpOutside|UIControlEventTouchCancel];
    [self.stack addArrangedSubview:s];
}
- (NSString *)keyForSlider:(UISlider *)s{return s.tag==1?KOpacity:s.tag==2?KBlur:s.tag==3?KDark:s.tag==4?KZoom:s.tag==5?KX:KY;}
- (void)autoShadeChanged:(UISwitch *)s{[MSGPPrefs.shared setBool:s.on forKey:KAuto];[MSGPPrefs.shared commit];[self updatePreview];}
- (void)viewDidLayoutSubviews{[super viewDidLayoutSubviews];fitWallpaper(self.preview,self.preview.superview);}
- (void)sliderPreview:(UISlider *)s{[MSGPPrefs.shared setDouble:s.value forKey:[self keyForSlider:s]];self.preview.alpha=amount(KOpacity);self.shade.alpha=previewShade(self.shade);fitWallpaper(self.preview,self.preview.superview);}
- (void)sliderCommit:(UISlider *)s{[self sliderPreview:s];[MSGPPrefs.shared commit];[self updatePreview];}
- (void)toggleChanged:(UISwitch *)s{[MSGPPrefs.shared setBool:s.on forKey:KOn];[MSGPPrefs.shared commit];}
- (void)updatePreview{self.preview.image=processedImage();self.preview.alpha=amount(KOpacity);self.shade.alpha=previewShade(self.shade);fitWallpaper(self.preview,self.preview.superview);}
- (void)choose{
    PHPickerConfiguration *cfg=[[PHPickerConfiguration alloc]init];cfg.filter=PHPickerFilter.imagesFilter;cfg.selectionLimit=1;
    PHPickerViewController *picker=[[PHPickerViewController alloc]initWithConfiguration:cfg];picker.delegate=self;[self presentViewController:picker animated:YES completion:nil];
}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results{
    [picker dismissViewControllerAnimated:YES completion:nil];NSItemProvider *provider=results.firstObject.itemProvider;
    if(![provider canLoadObjectOfClass:UIImage.class])return;
    [provider loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> object,NSError *error){
        if(![object isKindOfClass:UIImage.class])return;
        UIImage *img=(UIImage *)object;CGFloat longest=MAX(img.size.width,img.size.height);if(longest<=0)return;
        CGFloat scale=MIN(1,1440.0/longest);CGSize size=CGSizeMake(MAX(1,img.size.width*scale),MAX(1,img.size.height*scale));
        UIGraphicsImageRendererFormat *fmt=[UIGraphicsImageRendererFormat defaultFormat];fmt.scale=1;fmt.opaque=YES;
        UIImage *normalized=[[[UIGraphicsImageRenderer alloc]initWithSize:size format:fmt] imageWithActions:^(UIGraphicsImageRendererContext *ctx){[img drawInRect:(CGRect){CGPointZero,size}];}];
        NSData *data=UIImageJPEGRepresentation(normalized,.87);if(!data||![data writeToURL:imageURL() atomically:YES])return;
        dispatch_async(dispatch_get_main_queue(), ^{cachedImage=nil;cachedBlur=-1;[MSGPPrefs.shared setBool:YES forKey:KOn];[MSGPPrefs.shared commit];self.toggle.on=YES;[self updatePreview];});
    }];
}
- (void)resetImage{
    [NSFileManager.defaultManager removeItemAtURL:imageURL() error:nil];cachedImage=nil;cachedBlur=-1;
    [MSGPPrefs.shared setBool:NO forKey:KOn];[MSGPPrefs.shared commit];self.toggle.on=NO;[self updatePreview];
}
@end
UIViewController *LEMWallpaperSettings(void){return [LEMWallpaperController new];}
