// LEM Special Contacts: original Objective-C implementation inspired by
// HushMessenger's special-contact idea. It only records signals Messenger
// already renders on this device while the app is in the foreground.

#import <UIKit/UIKit.h>
#import "LEMStartupGuard.h"
#import <CommonCrypto/CommonDigest.h>
#import "MSGPPrefs.h"
#import "MSGPToast.h"
#import "MSGPTrace.h"

static NSString *const kSpecialEnabled = @"lem.special.enabled";
static NSString *const kSpecialNotify = @"lem.special.notify";
static NSString *const kSpecialNames = @"lem.special.names";
static NSString *const kSpecialTimeline = @"lem.special.timeline";
static NSString *const kSpecialState = @"lem.special.state.v1";

static BOOL LEMSpecialOn(void) {
    return [MSGPPrefs.shared boolForKey:kSpecialEnabled];
}

static NSString *LEMSpecialNormalized(NSString *text) {
    if (!text.length) return @"";
    NSString *folded = [text stringByFoldingWithOptions:NSDiacriticInsensitiveSearch
                                                 locale:NSLocale.currentLocale];
    folded = [folded stringByReplacingOccurrencesOfString:@"đ" withString:@"d"];
    folded = [folded stringByReplacingOccurrencesOfString:@"Đ" withString:@"d"];
    return [[folded lowercaseString]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
}

static NSArray<NSString *> *LEMSpecialDisplayNames(void) {
    NSString *raw = [MSGPPrefs.shared stringForKey:kSpecialNames] ?: @"";
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *part in [raw componentsSeparatedByCharactersInSet:
                            [NSCharacterSet characterSetWithCharactersInString:@",\n;"]]) {
        NSString *name = [part stringByTrimmingCharactersInSet:
                          NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *key = LEMSpecialNormalized(name);
        if (name.length && ![seen containsObject:key]) {
            [seen addObject:key];
            [names addObject:name];
        }
        if (names.count >= 20) break;
    }
    return names;
}

static NSUserDefaults *LEMSpecialDefaults(void) {
    return [[NSUserDefaults alloc] initWithSuiteName:@"com.shajon.msgplus"];
}

static NSMutableDictionary<NSString *, NSString *> *LEMSpecialState(void) {
    static NSMutableDictionary<NSString *, NSString *> *state;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        id saved = [LEMSpecialDefaults() objectForKey:kSpecialState];
        state = [saved isKindOfClass:NSDictionary.class]
            ? [saved mutableCopy] : [NSMutableDictionary dictionary];
    });
    return state;
}

static void LEMSpecialSaveState(void) {
    NSUserDefaults *defaults = LEMSpecialDefaults();
    [defaults setObject:LEMSpecialState() forKey:kSpecialState];
    [defaults synchronize];
}

static void LEMSpecialRecord(NSString *name, NSString *event, BOOL toast) {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"vi_VN"];
    formatter.dateFormat = @"dd/MM HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"%@ — %@: %@",
                      [formatter stringFromDate:NSDate.date], name, event];
    NSString *old = [MSGPPrefs.shared stringForKey:kSpecialTimeline] ?: @"";
    NSMutableArray<NSString *> *lines = old.length
        ? [[old componentsSeparatedByString:@"\n"] mutableCopy]
        : [NSMutableArray array];
    [lines addObject:line];
    while (lines.count > 500) [lines removeObjectAtIndex:0];
    [MSGPPrefs.shared setString:[lines componentsJoinedByString:@"\n"]
                         forKey:kSpecialTimeline];
    [MSGPPrefs.shared commit];
    MSGPLog(@"[special] %@", line);
    if (toast && [MSGPPrefs.shared boolForKey:kSpecialNotify] &&
        UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
        [MSGPToastManager.shared
            showMessage:[NSString stringWithFormat:@"⭐ %@: %@", name, event]
                success:YES];
    }
}

static BOOL LEMSpecialIsTyping(NSString *text) {
    return [text containsString:@"dang nhap"] ||
           [text containsString:@"is typing"] ||
           [text containsString:@"typing..."] ||
           [text containsString:@"dang soan"];
}

static BOOL LEMSpecialIsOnline(NSString *text) {
    return [text containsString:@"dang hoat dong"] ||
           [text containsString:@"active now"] ||
           [text containsString:@"hoat dong ngay bay gio"] ||
           [text isEqualToString:@"online"] ||
           [text containsString:@" dang online"];
}

static BOOL LEMSpecialIsLastActive(NSString *text) {
    return [text containsString:@"hoat dong "] &&
           ([text containsString:@" truoc"] || [text containsString:@" ago"]);
}

static BOOL LEMSpecialLooksLikeStatus(NSString *text) {
    return LEMSpecialIsTyping(text) || LEMSpecialIsOnline(text) ||
           LEMSpecialIsLastActive(text) ||
           [text containsString:@"active "] ||
           [text containsString:@"hoat dong"];
}

static NSString *LEMSpecialAvatarFingerprint(UIImage *image) {
    if (!image || image.size.width < 20 || image.size.height < 20) return nil;
    NSData *data = UIImageJPEGRepresentation(image, 0.55);
    if (data.length < 800) return nil; // likely a glyph/default placeholder
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:32];
    for (NSUInteger i = 0; i < 16; i++) [hex appendFormat:@"%02x", digest[i]];
    return [NSString stringWithFormat:@"%@-%lu", hex, (unsigned long)data.length];
}

@interface LEMSpecialObservation : NSObject
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *key;
@property (nonatomic, copy) NSString *status;       // online/offline/typing/nil
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, copy) NSString *avatar;
@property (nonatomic, copy) NSString *profileText;
@property (nonatomic) BOOL header;
@end
@implementation LEMSpecialObservation
@end

static UIView *LEMSpecialCellAncestor(UIView *view) {
    UIView *current = view;
    while (current) {
        if ([current isKindOfClass:UITableViewCell.class] ||
            [current isKindOfClass:UICollectionViewCell.class]) return current;
        current = current.superview;
    }
    return nil;
}

static void LEMSpecialCollect(UIView *view, UIWindow *window,
                              NSMutableArray<NSDictionary *> *labels,
                              NSMutableArray<NSDictionary *> *images,
                              NSUInteger *budget, NSUInteger depth) {
    if (!view || *budget == 0 || depth > 28 || view.hidden || view.alpha < 0.05) return;
    (*budget)--;
    @try {
        CGRect frame = [view convertRect:view.bounds toView:window];
        NSString *text = nil;
        if ([view isKindOfClass:UILabel.class]) text = [(UILabel *)view text];
        if (!text.length && view.accessibilityLabel.length &&
            ([view isKindOfClass:UIButton.class] || view.accessibilityLabel.length <= 120)) {
            text = view.accessibilityLabel;
        }
        text = [text stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (text.length && text.length <= 240 && frame.size.width > 2 &&
            frame.size.height > 2 && CGRectIntersectsRect(frame, window.bounds)) {
            [labels addObject:@{@"text": text,
                                @"frame": [NSValue valueWithCGRect:frame],
                                @"cell": LEMSpecialCellAncestor(view) ?: [NSNull null]}];
        }
        if ([view isKindOfClass:UIImageView.class]) {
            UIImage *image = [(UIImageView *)view image];
            CGFloat w = frame.size.width, h = frame.size.height;
            if (image && w >= 28 && w <= 110 && h >= 28 && h <= 110 &&
                fabs(w - h) < 14 && CGRectIntersectsRect(frame, window.bounds)) {
                [images addObject:@{@"image": image,
                                    @"frame": [NSValue valueWithCGRect:frame],
                                    @"cell": LEMSpecialCellAncestor(view) ?: [NSNull null]}];
            }
        }
    } @catch (NSException *exception) {
        (void)exception;
    }
    for (UIView *child in [view.subviews copy]) {
        LEMSpecialCollect(child, window, labels, images, budget, depth + 1);
        if (*budget == 0) return;
    }
}

static NSString *LEMSpecialAvatarForGroup(id group, CGRect groupFrame,
                                          NSArray<NSDictionary *> *images) {
    NSString *best = nil;
    CGFloat bestArea = 0;
    for (NSDictionary *item in images) {
        id cell = item[@"cell"];
        CGRect frame = [item[@"frame"] CGRectValue];
        BOOL sameGroup = group && cell != [NSNull null] && cell == group;
        BOOL inHeader = !group && frame.origin.y < 190;
        if (!sameGroup && !inHeader) continue;
        if (group && !CGRectIntersectsRect(frame, groupFrame)) continue;
        CGFloat area = frame.size.width * frame.size.height;
        if (area <= bestArea) continue;
        NSString *fingerprint = LEMSpecialAvatarFingerprint(item[@"image"]);
        if (fingerprint) {
            best = fingerprint;
            bestArea = area;
        }
    }
    return best;
}

static void LEMSpecialApplyObservation(LEMSpecialObservation *obs) {
    NSMutableDictionary<NSString *, NSString *> *state = LEMSpecialState();
    BOOL changed = NO;

    if (obs.status.length) {
        NSString *presenceKey = [obs.key stringByAppendingString:@"|presence"];
        NSString *typingKey = [obs.key stringByAppendingString:@"|typing"];
        if ([obs.status isEqualToString:@"typing"]) {
            if (![state[typingKey] isEqualToString:@"1"]) {
                state[typingKey] = @"1";
                changed = YES;
                LEMSpecialRecord(obs.displayName, @"đang nhập tin nhắn", YES);
            }
        } else {
            if ([state[typingKey] isEqualToString:@"1"]) {
                state[typingKey] = @"0";
                changed = YES;
            }
            NSString *old = state[presenceKey];
            if (![old isEqualToString:obs.status]) {
                state[presenceKey] = obs.status;
                changed = YES;
                if (!old.length) {
                    LEMSpecialRecord(obs.displayName,
                        [obs.status isEqualToString:@"online"]
                            ? @"bắt đầu theo dõi • đang hoạt động"
                            : @"bắt đầu theo dõi • không còn hoạt động",
                        NO);
                } else {
                    LEMSpecialRecord(obs.displayName,
                        [obs.status isEqualToString:@"online"]
                            ? @"vừa online" : @"vừa offline / ngừng hoạt động",
                        YES);
                }
            }
        }
    }

    if (obs.avatar.length) {
        NSString *avatarKey = [obs.key stringByAppendingString:@"|avatar"];
        NSString *old = state[avatarKey];
        if (![old isEqualToString:obs.avatar]) {
            state[avatarKey] = obs.avatar;
            changed = YES;
            if (old.length) {
                LEMSpecialRecord(obs.displayName, @"đã đổi ảnh đại diện", YES);
            }
        }
    }

    if (obs.profileText.length) {
        NSString *profileKey = [obs.key stringByAppendingString:@"|profile"];
        NSString *old = state[profileKey];
        if (![old isEqualToString:obs.profileText]) {
            state[profileKey] = obs.profileText;
            changed = YES;
            if (old.length) {
                LEMSpecialRecord(obs.displayName,
                    [NSString stringWithFormat:@"đổi note / dòng phụ: “%@” → “%@”",
                     old, obs.profileText], YES);
            }
        }
    }
    if (changed) LEMSpecialSaveState();
}

static void LEMSpecialScanWindow(UIWindow *window,
                                 NSArray<NSString *> *displayNames) {
    NSMutableArray<NSDictionary *> *labels = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *images = [NSMutableArray array];
    NSUInteger budget = 6000;
    LEMSpecialCollect(window, window, labels, images, &budget, 0);
    if (!labels.count) return;

    // Never observe LEM's own settings/editor, where the typed names appear.
    for (NSDictionary *item in labels) {
        NSString *text = item[@"text"];
        if ([text isEqualToString:@"LEM Mod - Setting"] ||
            [text isEqualToString:@"Người quan trọng"] ||
            [text isEqualToString:@"Theo dõi người quan trọng"]) return;
    }

    NSMutableDictionary<NSString *, NSString *> *wanted = [NSMutableDictionary dictionary];
    for (NSString *name in displayNames) wanted[LEMSpecialNormalized(name)] = name;

    // Group labels by inbox/story cell; labels outside cells form the header
    // group only when they sit in the top band.
    NSMutableDictionary<NSValue *, NSMutableArray<NSDictionary *> *> *groups =
        [NSMutableDictionary dictionary];
    NSMutableArray<NSDictionary *> *headerLabels = [NSMutableArray array];
    for (NSDictionary *item in labels) {
        id cell = item[@"cell"];
        CGRect frame = [item[@"frame"] CGRectValue];
        if (cell != [NSNull null]) {
            NSValue *key = [NSValue valueWithPointer:(__bridge void *)cell];
            if (!groups[key]) groups[key] = [NSMutableArray array];
            [groups[key] addObject:item];
        } else if (frame.origin.y >= 35 && frame.origin.y < 190) {
            [headerLabels addObject:item];
        }
    }

    NSMutableArray<NSArray<NSDictionary *> *> *allGroups =
        [[groups allValues] mutableCopy];
    if (headerLabels.count) [allGroups addObject:headerLabels];

    for (NSArray<NSDictionary *> *group in allGroups) {
        NSArray<NSDictionary *> *sorted = [group sortedArrayUsingComparator:
            ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                CGRect fa = [a[@"frame"] CGRectValue];
                CGRect fb = [b[@"frame"] CGRectValue];
                if (fabs(fa.origin.y - fb.origin.y) > 4) {
                    return fa.origin.y < fb.origin.y
                        ? NSOrderedAscending : NSOrderedDescending;
                }
                return fa.origin.x < fb.origin.x
                    ? NSOrderedAscending : NSOrderedDescending;
            }];
        BOOL isHeader = group == headerLabels;
        id cell = sorted.firstObject[@"cell"];
        CGRect groupFrame = CGRectNull;
        if (!isHeader && cell != [NSNull null]) {
            UIView *cellView = (UIView *)cell;
            if (cellView.bounds.size.height > 210) continue; // message bubble cell
            groupFrame = [cellView convertRect:cellView.bounds toView:window];
        }

        NSString *matchedKey = nil;
        NSString *matchedName = nil;
        NSUInteger matchedIndex = NSNotFound;
        // Inbox: name is normally the first line. Story tray: note may precede
        // it. Header: name is among the first few labels. Never match deep in
        // a message preview.
        NSUInteger limit = MIN(sorted.count, isHeader ? 6 : 3);
        for (NSUInteger i = 0; i < limit; i++) {
            NSString *line = LEMSpecialNormalized(sorted[i][@"text"]);
            for (NSString *key in wanted) {
                if ([line isEqualToString:key] ||
                    [line hasPrefix:[key stringByAppendingString:@" "]] ||
                    [line hasPrefix:[key stringByAppendingString:@","]]) {
                    matchedKey = key;
                    matchedName = wanted[key];
                    matchedIndex = i;
                    break;
                }
            }
            if (matchedKey) break;
        }
        if (!matchedKey) continue;

        LEMSpecialObservation *obs = [[LEMSpecialObservation alloc] init];
        obs.key = matchedKey;
        obs.displayName = matchedName;
        obs.header = isHeader;

        NSMutableArray<NSString *> *profileParts = [NSMutableArray array];
        for (NSUInteger i = 0; i < sorted.count; i++) {
            NSString *raw = sorted[i][@"text"];
            NSString *line = LEMSpecialNormalized(raw);
            if (i == matchedIndex || [line isEqualToString:matchedKey]) continue;
            if (LEMSpecialIsTyping(line)) {
                obs.status = @"typing";
                obs.statusText = raw;
            } else if (LEMSpecialIsOnline(line)) {
                if (![obs.status isEqualToString:@"typing"]) obs.status = @"online";
                obs.statusText = raw;
            } else if (LEMSpecialIsLastActive(line)) {
                if (!obs.status.length) obs.status = @"offline";
                obs.statusText = raw;
            } else if (isHeader && raw.length <= 80 &&
                       ![line containsString:@"goi thoai"] &&
                       ![line containsString:@"goi video"] &&
                       ![line containsString:@"voice call"] &&
                       ![line containsString:@"video call"]) {
                [profileParts addObject:raw];
            }
        }
        // Story note: a short first line above the name in a narrow tray cell.
        if (!isHeader && matchedIndex > 0 && groupFrame.size.width < 130) {
            NSString *note = sorted[0][@"text"];
            if (note.length && note.length <= 80 &&
                !LEMSpecialLooksLikeStatus(LEMSpecialNormalized(note))) {
                [profileParts addObject:note];
            }
        }
        if (profileParts.count) {
            obs.profileText = [profileParts componentsJoinedByString:@" • "];
        }
        obs.avatar = LEMSpecialAvatarForGroup(isHeader ? nil : cell,
                                              groupFrame, images);
        LEMSpecialApplyObservation(obs);
    }
}

static BOOL LEMSpecialCallUIPresent(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in [(UIWindowScene *)scene windows]) {
            UIViewController *controller = window.rootViewController;
            while (controller) {
                NSString *name = NSStringFromClass(controller.class);
                if ([name containsString:@"RTC"] ||
                    [name containsString:@"CallViewController"] ||
                    [name containsString:@"CallingViewController"]) return YES;
                controller = controller.presentedViewController;
            }
        }
    }
    return NO;
}

static void LEMSpecialTick(void) {
    if (!LEMSpecialOn()) return;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    if (LEMSpecialCallUIPresent()) return;
    NSArray<NSString *> *names = LEMSpecialDisplayNames();
    if (!names.count) return;
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
            [windows addObjectsFromArray:[(UIWindowScene *)scene windows]];
        }
    }
    if (!windows.count) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [windows addObjectsFromArray:UIApplication.sharedApplication.windows];
#pragma clang diagnostic pop
    }
    for (UIWindow *window in windows) {
        if (window.hidden || window.alpha < 0.05) continue;
        if ([NSStringFromClass(window.class) containsString:@"Toast"]) continue;
        LEMSpecialScanWindow(window, names);
    }
}

void LEMInitSpecialContacts(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES
                                              block:^(NSTimer *timer) {
                (void)timer;
                if (LEMStartupIsReady()) LEMSpecialTick();
            }];
        });
    });
}

#pragma mark - Settings editor

@interface LEMSpecialContactsController : UIViewController <UITextViewDelegate>
@property (nonatomic, strong) UITextView *namesView;
@property (nonatomic, strong) UITextView *timelineView;
@end

@implementation LEMSpecialContactsController

- (UILabel *)label:(NSString *)text size:(CGFloat)size bold:(BOOL)bold {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.numberOfLines = 0;
    label.textColor = UIColor.whiteColor;
    label.font = bold ? [UIFont boldSystemFontOfSize:size]
                      : [UIFont systemFontOfSize:size];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    return label;
}

- (UITextView *)textViewEditable:(BOOL)editable {
    UITextView *view = [[UITextView alloc] init];
    view.editable = editable;
    view.backgroundColor = [UIColor colorWithWhite:0.13 alpha:1];
    view.textColor = UIColor.whiteColor;
    view.tintColor = UIColor.systemBlueColor;
    view.font = [UIFont systemFontOfSize:16];
    view.layer.cornerRadius = 14;
    view.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
    view.translatesAutoresizingMaskIntoConstraints = NO;
    return view;
}

- (UIButton *)button:(NSString *)title action:(SEL)action destructive:(BOOL)destructive {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:destructive ? UIColor.systemRedColor : UIColor.whiteColor
                 forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    button.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1];
    button.layer.cornerRadius = 14;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Người quan trọng";
    self.view.backgroundColor = UIColor.blackColor;

    UILabel *hint = [self label:@"Nhập đúng tên hiển thị, mỗi người một dòng (tối đa 20). "
                                  "LEM chỉ ghi online/offline, đang nhập, đổi avatar và note "
                                  "khi Messenger đang mở và tín hiệu đã hiện trên máy này. "
                                  "App bị treo/đóng hoặc người đó không hiện trong inbox/chat/story "
                                  "thì không theo dõi liên tục được."
                           size:14 bold:NO];
    hint.textColor = [UIColor colorWithWhite:0.72 alpha:1];
    UILabel *namesTitle = [self label:@"Người cần theo dõi" size:17 bold:YES];
    _namesView = [self textViewEditable:YES];
    _namesView.text = [MSGPPrefs.shared stringForKey:kSpecialNames] ?: @"";
    _namesView.delegate = self;

    UIButton *save = [self button:@"Lưu danh sách" action:@selector(save) destructive:NO];
    UILabel *timelineTitle = [self label:@"Lịch sử theo dõi" size:17 bold:YES];
    _timelineView = [self textViewEditable:NO];
    [self refreshTimeline];
    UIButton *clear = [self button:@"Xoá lịch sử" action:@selector(clear) destructive:YES];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:
                          @[hint, namesTitle, _namesView, save,
                            timelineTitle, _timelineView, clear]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];

    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:guide.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-16],
        [_namesView.heightAnchor constraintEqualToConstant:110],
        [save.heightAnchor constraintEqualToConstant:48],
        [clear.heightAnchor constraintEqualToConstant:48],
        [_timelineView.heightAnchor constraintGreaterThanOrEqualToConstant:180],
    ]];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(dismissKeyboard)];
    tap.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:tap];
}

- (void)refreshTimeline {
    NSString *timeline = [MSGPPrefs.shared stringForKey:kSpecialTimeline] ?: @"";
    _timelineView.text = timeline.length ? timeline
        : @"Chưa có sự kiện nào. Bật “Theo dõi người quan trọng”, lưu tên rồi mở hộp thư hoặc đoạn chat của họ.";
    _timelineView.textColor = timeline.length ? UIColor.whiteColor
                                               : [UIColor colorWithWhite:0.65 alpha:1];
}

- (void)dismissKeyboard { [self.view endEditing:YES]; }

- (void)save {
    [self dismissKeyboard];
    [MSGPPrefs.shared setString:_namesView.text ?: @"" forKey:kSpecialNames];
    [MSGPPrefs.shared commit];
    NSUInteger count = LEMSpecialDisplayNames().count;
    [MSGPToastManager.shared
        showMessage:[NSString stringWithFormat:@"Đã lưu %lu người quan trọng",
                     (unsigned long)count]
            success:YES];
    // Observe immediately instead of waiting for the next timer tick.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ LEMSpecialTick(); });
}

- (void)clear {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"Xoá lịch sử theo dõi?"
                         message:@"Danh sách người quan trọng vẫn được giữ."
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Huỷ"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    __weak __typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Xoá"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        (void)action;
        [MSGPPrefs.shared setString:@"" forKey:kSpecialTimeline];
        [MSGPPrefs.shared commit];
        [LEMSpecialState() removeAllObjects];
        LEMSpecialSaveState();
        [weakSelf refreshTimeline];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshTimeline];
}

@end

void LEMSpecialContactsSettings(UIViewController *vc) {
    LEMSpecialContactsController *controller =
        [[LEMSpecialContactsController alloc] init];
    if (vc.navigationController) {
        [vc.navigationController pushViewController:controller animated:YES];
    } else {
        UINavigationController *nav =
            [[UINavigationController alloc] initWithRootViewController:controller];
        [vc presentViewController:nav animated:YES completion:nil];
    }
}
