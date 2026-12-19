#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>
#import "MSGPPrefs.h"
#import "MSGPlus.h"


// Read-only discovery. No hooks into send/delete/sync, no message content,
// no account identifiers, no file access and no network traffic.
static void appendExactModelShape(NSMutableArray<NSString *> *lines){
    for(NSString *name in @[@"MSGTempMessageListItemModel",@"HCHKitMessagesViews.HCHKitUnsentMarkerView",@"MSGMessageTombstonesRendererThreadScopedPlugin",@"MSGMessageTombstonesSpectraRendererPlugin.MSGMessageRowTombstoneSpectraComponentProvider"]){
        Class c=NSClassFromString(name);if(!c)continue;
        [lines addObject:[NSString stringWithFormat:@"\nEXACT CLASS %@",name]];
        unsigned n=0;Method *methods=class_copyMethodList(c,&n);
        for(unsigned i=0;i<MIN(n,180);i++){Method m=methods[i];[lines addObject:[NSString stringWithFormat:@"- %@ | %s",NSStringFromSelector(method_getName(m)),method_getTypeEncoding(m)?:"?"]];}free(methods);
        unsigned p=0;objc_property_t *props=class_copyPropertyList(c,&p);
        for(unsigned j=0;j<MIN(p,100);j++){[lines addObject:[NSString stringWithFormat:@"P %s | %s",property_getName(props[j]),property_getAttributes(props[j])?:"?"]];}free(props);
    }
}
static NSString *recallInventory(void){
    // No objc_copyClassList(): realizing every class crashes Messenger 590
    // on iOS 16.3.1 (RTCAndSpark Swift metadata). Exact classes only.
    NSMutableArray<NSString *> *lines=[NSMutableArray arrayWithArray:@[@"LEM Anti-Unsend Lab",@"Chẩn đoán Giữ tin nhắn đã thu hồi (một cơ chế duy nhất)",@"Chỉ class/selector/type; không đọc nội dung tin nhắn.",[NSString stringWithFormat:@"Messenger %@ | %@",[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]?:@"?",NSProcessInfo.processInfo.operatingSystemVersionString]]];
    appendExactModelShape(lines);
    return [lines componentsJoinedByString:@"\n"];
}
void LEMRecallLab(UIViewController *vc){
    if(!vc.viewIfLoaded.window||vc.presentedViewController)return;
    UIAlertController *progress=[UIAlertController alertControllerWithTitle:@"Anti-Unsend Lab" message:@"Đang quét tên phương thức, không đọc tin nhắn." preferredStyle:UIAlertControllerStyleAlert];
    [vc presentViewController:progress animated:YES completion:^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            NSString *inventory=recallInventory();
            dispatch_async(dispatch_get_main_queue(),^{
                if(vc.presentedViewController!=progress)return;
                NSString *report=inventory;
                [progress dismissViewControllerAnimated:YES completion:^{
                    if(!vc.viewIfLoaded.window||vc.presentedViewController)return;
                    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Chẩn đoán thu hồi" message:@"Đã quét runtime. Bấm sao chép và gửi báo cáo. Báo cáo chỉ chứa tên class, chữ ký hàm và số đếm." preferredStyle:UIAlertControllerStyleAlert];
                    [a addAction:[UIAlertAction actionWithTitle:@"Sao chép báo cáo" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){UIPasteboard.generalPasteboard.string=report;}]];
                    [a addAction:[UIAlertAction actionWithTitle:@"Xuất TXT" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){
                        NSURL *url=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"LEM-RecallLab-%@.txt",NSUUID.UUID.UUIDString]]];
                        if(![report writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:nil])return;
                        UIActivityViewController *share=[[UIActivityViewController alloc]initWithActivityItems:@[url] applicationActivities:nil];
                        share.popoverPresentationController.sourceView=vc.view;share.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(vc.view.bounds),CGRectGetMidY(vc.view.bounds),1,1);
                        share.completionWithItemsHandler=^(UIActivityType type,BOOL done,NSArray *items,NSError *error){[NSFileManager.defaultManager removeItemAtURL:url error:nil];};
                        dispatch_async(dispatch_get_main_queue(),^{[vc presentViewController:share animated:YES completion:nil];});
                    }]];
                    [a addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];[vc presentViewController:a animated:YES completion:nil];
                }];
            });
        });
    }];
}
