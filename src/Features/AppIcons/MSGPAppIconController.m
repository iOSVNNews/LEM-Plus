// Alternate app icon picker.
//
// Public API only: -[UIApplication setAlternateIconName:completionHandler:].
// iOS accepts a name only if the host app's Info.plist declares it under
// CFBundleIcons -> CFBundleAlternateIcons, so the tweak cannot register an icon
// at runtime: Messenger's own six are already declared, and the custom
// msgplus_* ones are added to that plist at injection time by build.py. A .deb
// install therefore shows Messenger's six and nothing more, by design.
//
// Everything inside this screen is hard-coded English: it is a list of proper
// names (Dreamy, Chill, Fab…) with one verb around them, and leaving it out of
// the catalog keeps the dead-string check honest.

#import "MSGPAppIconController.h"

#import "MSGPAlert.h"
#import "MSGPPrefs.h"
#import "MSGPResources.h"
#import "MSGPToast.h"
#import "MSGPlus.h"

#import <objc/runtime.h>

static NSString *const kName  = @"name";    // passed to UIKit; absent = default icon
static NSString *const kTitle = @"title";
static NSString *const kImage = @"image";   // preview file, in Messenger's own bundle

static NSString *const kCell = @"msgp.appicon.row";

static NSString *const kCustomPrefix = @"msgplus_";

#pragma mark - Suppressing UIKit's own icon-change alert

/// Armed only around our own -setAlternateIconName: call, and cleared by the
/// first alert that follows (or by the safety timer below), so no later alert of
/// Messenger's own is ever swallowed.
static BOOL gMSGPSuppressIconAlert = NO;

@implementation UIViewController (MSGPIconAlert)

+ (void)load {
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.facebook.Messenger"]) return;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method original = class_getInstanceMethod(
            self, @selector(presentViewController:animated:completion:));
        Method replacement = class_getInstanceMethod(
            self, @selector(msgp_presentViewController:animated:completion:));
        if (original && replacement) {
            method_exchangeImplementations(original, replacement);
        }
    });
}

- (void)msgp_presentViewController:(UIViewController *)viewControllerToPresent
                          animated:(BOOL)flag
                        completion:(void (^)(void))completion {
    if (gMSGPSuppressIconAlert &&
        [viewControllerToPresent isKindOfClass:UIAlertController.class]) {
        gMSGPSuppressIconAlert = NO;
        if (completion) completion();
        return;   // a toast confirms the change instead
    }
    // Not recursion: the implementations are exchanged, so this calls the original.
    [self msgp_presentViewController:viewControllerToPresent
                           animated:flag
                         completion:completion];
}

@end

#pragma mark - Cell

@interface MSGPAppIconCell : UITableViewCell
@end

@implementation MSGPAppIconCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:UITableViewCellStyleDefault
                     reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = MSGPCardColor();
        self.textLabel.font = MSGPFont(16, UIFontWeightRegular);
        self.textLabel.textColor = UIColor.labelColor;   // white under the dark override
        self.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    return self;
}

@end

#pragma mark - Controller

@interface MSGPAppIconController ()
@property (nonatomic, copy) NSArray<NSDictionary *> *icons;
/// Tracked here rather than read back from UIKit: -alternateIconName does not
/// reliably reflect the new value inside the completion handler.
@property (nonatomic, copy, nullable) NSString *selectedName;
@end

@implementation MSGPAppIconController

- (instancetype)init {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        NSMutableArray<NSDictionary *> *icons = [@[
            @{ kTitle : @"Mặc định",   kImage : @"AppIcon60x60" },
            @{ kName : @"AlternateAppIconDreamy",    kTitle : @"Dreamy",    kImage : @"AlternateAppIconDreamy" },
            @{ kName : @"AlternateAppIconChill",     kTitle : @"Chill",     kImage : @"AlternateAppIconChill" },
            @{ kName : @"AlternateAppIconFab",       kTitle : @"Fab",       kImage : @"AlternateAppIconFab" },
            @{ kName : @"AlternateAppIconFierce",    kTitle : @"Fierce",    kImage : @"AlternateAppIconFierce" },
            @{ kName : @"AlternateAppIconLovey",     kTitle : @"Lovey",     kImage : @"AlternateAppIconLovey" },
            @{ kName : @"AlternateAppIconVaporwave", kTitle : @"Vaporwave", kImage : @"AlternateAppIconVaporwave" },
        ] mutableCopy];

        // Discovered at runtime, so an injected icon appears only where the
        // build actually put one.
        [icons addObjectsFromArray:[self customIconEntries]];
        _icons = icons;
    }
    return self;
}

- (NSArray<NSDictionary *> *)customIconEntries {
    NSDictionary *bundleIcons = NSBundle.mainBundle.infoDictionary[@"CFBundleIcons"];
    NSDictionary *alternates = bundleIcons[@"CFBundleAlternateIcons"];
    if (![alternates isKindOfClass:NSDictionary.class]) return @[];

    NSSet<NSString *> *presets = [NSSet setWithArray:@[
        @"AlternateAppIconDreamy", @"AlternateAppIconChill",
        @"AlternateAppIconFab", @"AlternateAppIconFierce",
        @"AlternateAppIconLovey", @"AlternateAppIconVaporwave"]];
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    for (NSString *name in alternates) {
        if ([presets containsObject:name]) continue;
        [entries addObject:@{ kName : name, kImage : name,
                              kTitle : [self displayNameForIcon:name] }];
    }
    [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[kTitle] localizedCaseInsensitiveCompare:b[kTitle]];
    }];
    return entries;
}

/// "msgplus_neon_glow" / "AlternateAppIconNeonGlow" → a readable title.
- (NSString *)displayNameForIcon:(NSString *)name {
    NSString *base = name;
    if ([base hasPrefix:kCustomPrefix]) {
        base = [base substringFromIndex:kCustomPrefix.length];
    } else if ([base hasPrefix:@"AlternateAppIcon"]) {
        base = [base substringFromIndex:@"AlternateAppIcon".length];
    }
    base = [base stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    base = [base stringByReplacingOccurrencesOfString:@"-" withString:@" "];
    NSString *title = base.localizedCapitalizedString;
    if ([title hasPrefix:@"Lem "]) title = [@"LEM" stringByAppendingString:[title substringFromIndex:3]];
    return title;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Biểu tượng Messenger";
    self.selectedName = [UIApplication.sharedApplication alternateIconName];

    // Same fixed dark panel as the rest of the tweak's screens, so the look
    // never shifts with Messenger's own theme.
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.tintColor = MSGPTintColor();
    self.tableView.backgroundColor = MSGPPanelColor();
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;

    [self.tableView registerClass:MSGPAppIconCell.class forCellReuseIdentifier:kCell];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(closeTapped)];
    [self applyNavigationChrome];
}

- (void)applyNavigationChrome {
    UINavigationBar *bar = self.navigationController.navigationBar;
    if (!bar) return;
    self.navigationController.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    bar.tintColor = MSGPTintColor();
    UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
    [appearance configureWithOpaqueBackground];
    appearance.backgroundColor = MSGPPanelColor();
    appearance.shadowColor = UIColor.clearColor;
    appearance.titleTextAttributes = @{
        NSForegroundColorAttributeName : MSGPIconColor(),
        NSFontAttributeName : MSGPFont(17, UIFontWeightSemibold),
    };
    bar.standardAppearance = appearance;
    bar.scrollEdgeAppearance = appearance;
    bar.compactAppearance = appearance;
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - Table

// One icon per section, so the inset-grouped style leaves a gap between cards.
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)self.icons.count;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return 1; }
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section { return 8.0; }
- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    return [[UIView alloc] init];
}
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return section == 0 ? 4.0 : CGFLOAT_MIN;
}
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    return [[UIView alloc] init];
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:kCell
                                                            forIndexPath:indexPath];
    NSDictionary *entry = self.icons[indexPath.section];
    cell.textLabel.text = entry[kTitle];

    // Messenger ships these previews as loose PNGs at its own bundle root, so
    // this is the main bundle, not the tweak's.
    cell.imageView.image = [UIImage imageNamed:entry[kImage]]
        ?: [UIImage imageNamed:@"AppIcon60x60"]
        ?: [UIImage systemImageNamed:@"app.badge.fill"];
    cell.imageView.layer.cornerRadius = 9.0;
    cell.imageView.layer.cornerCurve = kCACornerCurveContinuous;
    cell.imageView.clipsToBounds = YES;
    cell.imageView.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    cell.imageView.layer.borderColor =
        [UIColor.separatorColor colorWithAlphaComponent:0.5].CGColor;

    NSString *name = entry[kName];   // nil for the default row
    NSString *current = self.selectedName;
    BOOL selected = (name == nil) ? (current == nil) : [name isEqualToString:current];
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark
                                  : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];

    if (![UIApplication.sharedApplication supportsAlternateIcons]) {
        [self showError:MSGPL(@"appicon.error.unsupported")];
        return;
    }

    NSDictionary *entry = self.icons[indexPath.section];
    NSString *name = entry[kName];   // nil = default
    NSString *previous = self.selectedName;
    if (previous == name || [previous isEqualToString:name]) return;

    // Move the checkmark first; the change itself is confirmed by a toast.
    self.selectedName = name;
    [self.tableView reloadData];

    // Before the UIKit call, so the stickiness hook sees a choice that agrees
    // with it rather than redirecting our own change back.
    NSString *previousStored = [MSGPPrefs.shared stringForKey:MSGPKeySelectedAppIcon];
    [MSGPPrefs.shared setString:name forKey:MSGPKeySelectedAppIcon];   // nil removes the key
    [MSGPPrefs.shared commit];

    // UIKit presents its alert around (often just after) the completion, so the
    // flag stays armed until that alert arrives; the timer disarms it if none does.
    gMSGPSuppressIconAlert = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ gMSGPSuppressIconAlert = NO; });

    NSString *title = entry[kTitle];
    [UIApplication.sharedApplication setAlternateIconName:name
                                        completionHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error) {
                gMSGPSuppressIconAlert = NO;
                self.selectedName = previous;
                [MSGPPrefs.shared setString:previousStored forKey:MSGPKeySelectedAppIcon];
                [MSGPPrefs.shared commit];
                [self.tableView reloadData];
                [self showError:MSGPL(@"appicon.error.failed")];
            } else {
                [MSGPToastManager.shared
                    showMessage:[NSString stringWithFormat:@"Đã áp dụng biểu tượng %@", title]
                        success:YES];
            }
        });
    }];
}

- (void)showError:(NSString *)message {
    [MSGPAlert showWithTitle:MSGPL(@"row.appicon.title")
                     message:message
                 cancelTitle:nil
                confirmTitle:MSGPL(@"common.ok")
                 destructive:NO
                   onConfirm:nil
                    onCancel:nil];
}

@end
