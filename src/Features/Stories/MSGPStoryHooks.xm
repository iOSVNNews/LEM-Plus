// Stories: watch without being seen, no reply bar, no auto-advance, and loop.
//
// Refusing to record a card does NOT stop the receipt: -startTimer fills the
// viewer's pending dictionary inline and only then calls the recorder, and
// -viewWillDisappear: drains it. So suppression sits on the senders, chiefly
// -_sendSeenStoryFeedEncodedIDs:perBucketResult:logsPersistExposure:.
//
// Removing the story tray is not possible here: it is drawn from Swift with no
// Objective-C seam to refuse.

#import "MSGPAlert.h"
#import "MSGPHeaders.h"
#import "MSGPPrefs.h"
#import "MSGPResources.h"
#import "MSGPToast.h"
#import "MSGPTrace.h"
#import "MSGPlus.h"

#import <objc/message.h>
#import <objc/runtime.h>

/// Raised around the one send the user asked for, so the suppression above lets
/// exactly that call through. Set and cleared on the main thread, either side of
/// a synchronous call.
static BOOL gAllowSeenPassthrough = NO;

#pragma mark - Watch anonymously

%group MSGPStorySeen

%hook LSStoryBucketViewController

/// The funnel: an empty dictionary leaves the per-bucket loop nothing to do.
- (void)_sendSeenStoryFeedEncodedIDs:(id)idsByBucketID
                     perBucketResult:(id)perBucketResult
                 logsPersistExposure:(BOOL)logsPersistExposure {
    if (gAllowSeenPassthrough || !MSGPEnabled(MSGPKeyWatchStoriesAnonymously)) {
        %orig;
        return;
    }
    %orig(@{}, perBucketResult, logsPersistExposure);
}

// The other drains, all void: the funnel above would catch them anyway.
- (void)_sendPendingSeenStories {
    if (!gAllowSeenPassthrough && MSGPEnabled(MSGPKeyWatchStoriesAnonymously)) return;
    %orig;
}

- (void)_sendPendingSeenStoriesUntilAcknowledged {
    if (!gAllowSeenPassthrough && MSGPEnabled(MSGPKeyWatchStoriesAnonymously)) return;
    %orig;
}

- (void)_sendSeenStoryFeedEncodedIDsUntilAcknowledged:(id)idsByBucketID {
    if (!gAllowSeenPassthrough && MSGPEnabled(MSGPKeyWatchStoriesAnonymously)) return;
    %orig;
}

- (void)_sendSeenFixesOwnerTestStoriesUntilAcknowledged {
    if (!gAllowSeenPassthrough && MSGPEnabled(MSGPKeyWatchStoriesAnonymously)) return;
    %orig;
}

%end

%end // MSGPStorySeen

%group MSGPStorySeenData

%hook MSGStoryBucketsDataManager

// The replay queue, and the local database write that keeps the ring unread.
// Both void, so both can simply not happen.
- (void)recordPendingSeenStoryIDs:(id)storyIDs bucketID:(id)bucketID isStoryPeekView:(BOOL)isPeek {
    if (!gAllowSeenPassthrough && MSGPEnabled(MSGPKeyWatchStoriesAnonymously)) return;
    %orig;
}

- (void)markStoriesAsSeenLocallyAndRetry:(id)stories bucketID:(id)bucketID isStoryPeekView:(BOOL)isPeek {
    if (!gAllowSeenPassthrough && MSGPEnabled(MSGPKeyWatchStoriesAnonymously)) return;
    %orig;
}

// The two network terminals are deliberately NOT touched: each takes a
// completion a caller waits on, and an empty list still fires the mutation and
// still enters the queue's bookkeeping. The recorders refuse first.

%end

%end // MSGPStorySeenData

#pragma mark - Seek bar

// Messenger lays the progress bar out from the overlay's container insets, not
// against the safe area, so on a device with no notch it lands at y=12 while the
// safe area starts at 20, inside the status bar, and in the strip the system
// takes its own pull-down gesture from. A floor, never a shift: where the bar is
// already clear, as it is on every device with a notch, nothing moves.
static const CGFloat kMSGPSeekBarGap = 6.0;

%group MSGPStorySeekBar

%hook LSStoryOverlayProgressIndicatorView

- (void)setFrame:(CGRect)frame {
    // Both the inset and the frame are in the superview's own space, so they
    // compare directly and no window is needed; there may not be one yet.
    CGFloat floorY = self.superview.safeAreaInsets.top + kMSGPSeekBarGap;
    if (frame.origin.y < floorY) frame.origin.y = floorY;
    %orig(frame);
}

%end

%end // MSGPStorySeekBar

#pragma mark - Reply bar

%group MSGPStoryChrome

%hook LSStoryBucketViewController

- (void)_addReplyBarViewController {
    if (MSGPEnabled(MSGPKeyHideReplyBar)) return;
    %orig;
}

%end

%end // MSGPStoryChrome

#pragma mark - Auto-advance

%group MSGPStoryAdvance

%hook LSStoryBucketViewControllerBase

/// One gate covers the photo timer and the end of a video alike; refusing only
/// the automatic case leaves tapping and swiping untouched.
- (void)_moveToNextStoryThreadWithMediaLoadCategory:(NSInteger)category
                                      isFromUserTap:(BOOL)isFromUserTap {
    if (!isFromUserTap && MSGPEnabled(MSGPKeyNoAutoAdvance)) return;
    %orig;
}

%end

%end // MSGPStoryAdvance

#pragma mark - Loop

%group MSGPStoryLoop

%hook LSStoryBucketViewControllerBase

- (void)videoDidPlayToEnd:(id)notification {
    %orig;
    if (MSGPEnabled(MSGPKeyLoopStories)) [self startTimer];
}

%end

%end // MSGPStoryLoop

#pragma mark - Mark as seen

// A button of our own in the story's header, one row under Messenger's close
// control, because a card refused at recording time has to be reportable some
// other way.
//
// Its place is taken from that control rather than from measured constants: a
// raw inset below the safe area does not hold across devices with and without a
// notch. Found by geometry and not by its label, which is translated.

static const void *kMSGPStoryTargetKey = &kMSGPStoryTargetKey;
static const void *kMSGPStoryTapKey = &kMSGPStoryTapKey;

// Against the safe area, not against Messenger's close control: that one is laid
// out by hand, so a row measured off its frame is unreliable. The safe-area
// inset absorbs the notch, and the header's trailing margin is a fixed inset on
// a fixed-size icon, so these numbers travel between devices: a 48pt box centred
// 47pt below the safe area and 28pt in from the trailing edge.
static const CGFloat kMSGPHeaderRowCentre = 47.0;
static const CGFloat kMSGPCentreFromRight = 28.0;
static const CGFloat kMSGPSeenRowGap = 54.0;
static const CGFloat kMSGPSeenButtonBox = 48.0;

@interface MSGPStoryTarget : NSObject
@property (nonatomic, weak) UIViewController *controller;
@end

@implementation MSGPStoryTarget

/// Sends the receipt for one card: the ids are given, never re-read. They are
/// taken at the press, not at the confirmation: the story plays on behind the
/// card, so re-reading there would mark whichever story had arrived by then.
- (void)markStoryAsSeen:(NSString *)feedEncodedID bucketID:(NSNumber *)bucketID {
    LSStoryBucketViewController *viewer = (LSStoryBucketViewController *)self.controller;
    SEL send = @selector(_sendSeenStoryFeedEncodedIDs:perBucketResult:logsPersistExposure:);
    if (!viewer || ![viewer respondsToSelector:send]) {
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.markSeenFailed") success:NO];
        return;
    }

    gAllowSeenPassthrough = YES;
    [viewer _sendSeenStoryFeedEncodedIDs:@{ bucketID : [NSSet setWithObject:feedEncodedID] }
                         perBucketResult:nil
                     logsPersistExposure:YES];
    gAllowSeenPassthrough = NO;

    MSGPDiag(@"story", @"marked one as seen");
    [MSGPToastManager.shared showMessage:MSGPL(@"toast.markedSeen") success:YES];
}

- (void)confirmAndMarkAsSeen {
    LSStoryBucketViewController *viewer = (LSStoryBucketViewController *)self.controller;
    if (![viewer respondsToSelector:@selector(currentStoryModel)]) {
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.markSeenFailed") success:NO];
        return;
    }

    MSGStoryViewerStoryMetadata *card =
        [(LSStoryBucketViewControllerBase *)viewer currentStoryModel];
    NSString *feedEncodedID = [card.feedEncodedID copy];
    NSNumber *bucketID = card.bucketID;
    if (!feedEncodedID.length || !bucketID) {
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.markSeenFailed") success:NO];
        return;
    }

    __weak __typeof(self) weakSelf = self;
    [MSGPAlert showWithTitle:MSGPL(@"story.markseen.title")
                     message:MSGPL(@"story.markseen.message")
                 cancelTitle:MSGPL(@"common.cancel")
                confirmTitle:MSGPL(@"story.markseen.title")
                 destructive:NO
                   onConfirm:^{ [weakSelf markStoryAsSeen:feedEncodedID bucketID:bucketID]; }
                    onCancel:nil];
}

@end

/// Makes our tap beat the viewer's own, which recognise before a button's
/// touch-up and cancel the touch in the view. Every kind is made to wait: the
/// story is moved by a pan, a swipe and a long press, not by a tap.
static void MSGPYieldRecognizers(UIView *view, UIGestureRecognizer *ours) {
    for (UIGestureRecognizer *other in view.gestureRecognizers) {
        if (other != ours) [other requireGestureRecognizerToFail:ours];
    }
}

/// Up the ancestor chain, where the ones that matter live: the media viewer and
/// its collection view carry the pan, swipe and long-press that move the story,
/// and they sit above the controller's view, so a downward walk never reaches
/// them.
static void MSGPYieldAncestors(UIView *from, UIGestureRecognizer *ours) {
    for (UIView *view = from.superview; view; view = view.superview) {
        MSGPYieldRecognizers(view, ours);
    }
}

static void MSGPYieldToSeenButton(UIView *root, UIGestureRecognizer *ours) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        [queue addObjectsFromArray:view.subviews];
        MSGPYieldRecognizers(view, ours);
    }
}

static void MSGPInstallSeenButton(UIViewController *controller) {
    if (!MSGPEnabled(MSGPKeyWatchStoriesAnonymously)) return;
    if (!controller.isViewLoaded) return;

    // The controller's own view: full-screen, so the row is always inside its
    // bounds and therefore always hit-tested. A short header strip is not:
    // -hitTest: drops a point outside the superview's bounds before any subview
    // sees it, which leaves a button inside the strip visible but untappable.
    UIView *host = controller.view;
    if (!host) return;

    // Already there: put it back on top rather than leaving it. Messenger adds
    // its media, touch and overlay views to this same view as the page is set
    // up, each of them full-screen, and every one of those lands in front of
    // ours, leaving the button present but covered. Only reordered when something
    // really did get added, so this cannot feed the layout pass that called us.
    UIView *existing = [host viewWithTag:MSGPStoryButtonTag];
    if (existing) {
        if (host.subviews.lastObject != existing) [host bringSubviewToFront:existing];
        // The only way late-added recognizers are caught; the chain is short.
        UIGestureRecognizer *tap = objc_getAssociatedObject(controller, kMSGPStoryTapKey);
        if (tap) MSGPYieldAncestors(existing, tap);
        return;
    }

    MSGPStoryTarget *target = [[MSGPStoryTarget alloc] init];
    target.controller = controller;
    objc_setAssociatedObject(controller, kMSGPStoryTargetKey, target,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.tag = MSGPStoryButtonTag;
    button.tintColor = UIColor.whiteColor;
    [button setImage:[UIImage msgp_imageNamed:@"eye"] forState:UIControlStateNormal];
    button.imageView.contentMode = UIViewContentModeScaleAspectFit;
    // Box matches the control above it, glyph stays at the header's 22pt.
    button.contentEdgeInsets = UIEdgeInsetsMake(13, 13, 13, 13);
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.5;
    button.layer.shadowOffset = CGSizeMake(0, 1);
    button.layer.shadowRadius = 3.0;
    [button addTarget:target
               action:@selector(confirmAndMarkAsSeen)
     forControlEvents:UIControlEventTouchUpInside];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [host addSubview:button];
    [host bringSubviewToFront:button];

    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:target
                                                action:@selector(confirmAndMarkAsSeen)];
    [button addGestureRecognizer:tap];
    objc_setAssociatedObject(controller, kMSGPStoryTapKey, tap,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    MSGPYieldToSeenButton(host, tap);
    MSGPYieldAncestors(button, tap);

    [NSLayoutConstraint activateConstraints:@[
        [button.centerXAnchor
            constraintEqualToAnchor:host.safeAreaLayoutGuide.trailingAnchor
                           constant:-kMSGPCentreFromRight],
        [button.centerYAnchor
            constraintEqualToAnchor:host.safeAreaLayoutGuide.topAnchor
                           constant:kMSGPHeaderRowCentre + kMSGPSeenRowGap],
        [button.widthAnchor constraintEqualToConstant:kMSGPSeenButtonBox],
        [button.heightAnchor constraintEqualToConstant:kMSGPSeenButtonBox],
    ]];
    MSGPDiag(@"story", @"mark-as-seen button installed");
}

%group MSGPStorySeenButton

%hook LSStoryBucketViewController

- (void)didFinishUpdatingOverlayViews {
    %orig;
    MSGP_GUARD(@"stories", MSGPInstallSeenButton(self));
}

%end

// Every layout pass, for every page the pager prepares. The callback above fires
// once, and a page built off-screen can miss it, so it alone leaves the button
// on some stories and not others.
%hook LSStoryBucketViewControllerBase

- (void)viewWillLayoutSubviews {
    %orig;
    MSGP_GUARD(@"stories", MSGPInstallSeenButton(self));
}

%end

%end // MSGPStorySeenButton

void MSGPInitStoryHooks(void) {
    // Gated on the selector too: hooking one a class has lost installs an
    // override nothing calls.
    Class viewer = objc_getClass("LSStoryBucketViewController");
    Class base   = objc_getClass("LSStoryBucketViewControllerBase");
    Class data   = objc_getClass("MSGStoryBucketsDataManager");

    if (viewer && [viewer instancesRespondToSelector:
            @selector(_sendSeenStoryFeedEncodedIDs:perBucketResult:logsPersistExposure:)]) {
        MSGP_ONCE(gStorySeen) {
            %init(MSGPStorySeen);
            MSGPDiag(@"story", @"seen-receipt senders suppressed");
        }
    }
    if (data && [data instancesRespondToSelector:
            @selector(recordPendingSeenStoryIDs:bucketID:isStoryPeekView:)]) {
        MSGP_ONCE(gStorySeenData) {
            %init(MSGPStorySeenData);
            MSGPDiag(@"story", @"seen-receipt recorders refused");
        }
    }
    if (objc_getClass("LSStoryOverlayProgressIndicatorView")) {
        MSGP_ONCE(gStorySeekBar) { %init(MSGPStorySeekBar); }
    }
    if (viewer && [viewer instancesRespondToSelector:@selector(_addReplyBarViewController)]) {
        MSGP_ONCE(gStoryChrome) { %init(MSGPStoryChrome); }
    }
    if (base && [base instancesRespondToSelector:
            @selector(_moveToNextStoryThreadWithMediaLoadCategory:isFromUserTap:)]) {
        MSGP_ONCE(gStoryAdvance) { %init(MSGPStoryAdvance); }
    }
    if (base && [base instancesRespondToSelector:@selector(videoDidPlayToEnd:)]) {
        MSGP_ONCE(gStoryLoop) { %init(MSGPStoryLoop); }
    }
    if (viewer && base && [viewer instancesRespondToSelector:@selector(didFinishUpdatingOverlayViews)] &&
        [base instancesRespondToSelector:@selector(viewWillLayoutSubviews)] &&
        [viewer instancesRespondToSelector:
            @selector(_sendSeenStoryFeedEncodedIDs:perBucketResult:logsPersistExposure:)]) {
        MSGP_ONCE(gStorySeenButton) { %init(MSGPStorySeenButton); }
    }
}
