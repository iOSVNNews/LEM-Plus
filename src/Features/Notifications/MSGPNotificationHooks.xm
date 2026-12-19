// Main-app half of the duplicate-notification fix; see MSGPNotificationDedup.h.
// The app posts the real text of a synced message through addNotificationRequest:,
// which is the moment to evict the extension's stubs for that thread.

#import "MSGPlus.h"
#import "MSGPPrefs.h"
#import "MSGPTrace.h"
#import "MSGPNotificationDedup.h"

extern "C" void LEMAutoReplyCaptureNotification(NSString *title, NSString *body,
                                                NSString *threadId, NSDictionary *userInfo);

%group MSGPNotificationDedup

%hook UNUserNotificationCenter

- (void)addNotificationRequest:(UNNotificationRequest *)request
         withCompletionHandler:(void (^)(NSError *error))completionHandler {
    UNNotificationContent *posted = request.content;
    LEMAutoReplyCaptureNotification(posted.title, posted.body,
                                    posted.threadIdentifier, posted.userInfo);
    if ([MSGPPrefs.shared boolForKey:@"lem.privacy.notificationPreview"]) {
        UNMutableNotificationContent *content = [posted mutableCopy];
        content.title = @"Messenger";
        content.subtitle = @"";
        content.body = @"Bạn có thông báo mới";
        UNNotificationRequest *masked = [UNNotificationRequest requestWithIdentifier:request.identifier content:content trigger:request.trigger];
        %orig(masked, completionHandler);
    } else {
        %orig;
    }
    MSGPDiag(@"notify", @"app posted id=%@ thread=%@ body=%lu keys=%@", request.identifier,
             posted.threadIdentifier, (unsigned long)posted.body.length,
             [posted.userInfo.allKeys componentsJoinedByString:@","]);
    MSGPNotificationCollapse(self, posted, request.identifier, ^(NSUInteger dropped) {
        if (dropped) {
            MSGPDiag(@"notify", @"dropped %lu stub(s) for %@", (unsigned long)dropped,
                     posted.threadIdentifier.length ? posted.threadIdentifier : posted.title);
        }
    });
}

%end

%end // MSGPNotificationDedup

void MSGPInitNotificationHooks(void) {
    // UNUserNotificationCenter is an Apple class, always present: no host gate.
    MSGP_ONCE(gNotificationDedup) { %init(MSGPNotificationDedup); }
}
