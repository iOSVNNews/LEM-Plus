#import "MSGPNotificationDedup.h"

// A stub is ONLY Messenger's generic fallback body. An empty body is NOT
// a stub: image/voice/attachment notifications legitimately arrive with
// title + attachment and no body, and treating those as stubs deleted
// real notifications (user report 2026-12-14: notifications sometimes
// don't show).
BOOL MSGPNotificationIsStub(UNNotificationContent *content) {
    if (content.attachments.count) return NO;
    return [content.body isEqualToString:@"Sent a message."];
}

// Exact message identity from the payload. Collapse is allowed ONLY for
// the same message id: same thread/title is not enough, because the next
// message from the same person would evict the previous one's stub (and
// a stub-looking real notification would evict itself).
static NSString *MSGPMessageId(UNNotificationContent *content) {
    for (NSString *k in @[@"mid", @"oti", @"messageId", @"message_id"]) {
        id v = content.userInfo[k];
        if ([v isKindOfClass:NSString.class] && [v length]) return v;
        if ([v isKindOfClass:NSNumber.class]) return [v stringValue];
    }
    return nil;
}

void MSGPNotificationCollapse(UNUserNotificationCenter *center, UNNotificationContent *content,
                              NSString *identifier, void (^completion)(NSUInteger dropped)) {
    NSString *mid = MSGPMessageId(content);
    if (!mid.length) { // no exact identity: show both, never suppress
        if (completion) completion(0);
        return;
    }
    BOOL stub = MSGPNotificationIsStub(content);
    [center getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
        NSMutableArray<NSString *> *stale = [NSMutableArray array];
        for (UNNotification *note in delivered) {
            if ([note.request.identifier isEqualToString:identifier]) continue;
            if (![MSGPMessageId(note.request.content) isEqualToString:mid]) continue;
            BOOL otherStub = MSGPNotificationIsStub(note.request.content);
            if (!stub && otherStub) {
                [stale addObject:note.request.identifier];
            } else if (stub && !otherStub && ![stale containsObject:identifier]) {
                [stale addObject:identifier];
            }
        }
        if (stale.count) {
            [center removeDeliveredNotificationsWithIdentifiers:stale];
        }
        if (completion) {
            completion(stale.count);
        }
    }];
}
