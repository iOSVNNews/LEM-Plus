// Settings UI.
//
// A top-level menu of categories (each a row with a monochrome glyph, a title
// and a short summary) plus an info card (developer, links, versions). Tapping a
// category pushes a page holding only that category's switches: the iOS Settings
// pattern, short per screen rather than one long mixed list.
//
// The whole panel uses a fixed dark palette (MSGPPanelColor / MSGPCardColor),
// pinned regardless of the host app's dark / light setting.
//
// The category catalog is empty: this is the skeleton, and a feature adds its
// own category (or a row in an existing one) as it is added. The machinery below
// (the cell, the table base class, the row builders, the detail page) is
// complete and unchanged, so a feature only ever edits MSGPCategoryCatalog().
// .agents/features/settings-ui.md has the shipped catalog row-for-row.

#import "MSGPSettingsController.h"
#import "MSGPSearchBar.h"
#import "MSGPPrefs.h"
#import "LEMWallpaper.h"
#import "MSGPAppIconController.h"
extern void LEMRecallLab(UIViewController *vc);
extern void LEMAutoReplySettings(UIViewController *vc);
extern void LEMSpecialContactsSettings(UIViewController *vc);
extern UIViewController *LEMGlassSettings(void);
extern void LEMResetPrivacyLocks(UIViewController *vc);
extern void LEMHushPresets(UIViewController *vc, dispatch_block_t done);
extern void LEMHushHiddenChatsEditor(UIViewController *vc, dispatch_block_t done);
extern void LEMHushBackup(UIViewController *vc);
extern void LEMHushImport(UIViewController *vc, dispatch_block_t done);
#import "MSGPResources.h"
#import "MSGPAlert.h"
#import "MSGPSheet.h"
#import "MSGPToast.h"
#import "MSGPTrace.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>

// The tweak's version is injected from the control file at build time
// (-DMSGP_VERSION in the Makefile), so it is never hardcoded here.
#ifndef MSGP_VERSION
#define MSGP_VERSION @"-"
#endif

#pragma mark - Row / section model keys

static NSString *const kRowType     = @"type";
static NSString *const kRowKey      = @"key";      // pref key, action id, or link URL
static NSString *const kRowTitle    = @"title";
static NSString *const kRowDesc     = @"desc";
static NSString *const kRowIcon     = @"icon";
static NSString *const kRowValue    = @"value";    // trailing value text (info / action)
static NSString *const kRowLink     = @"link";     // tappable URL (info rows)
static NSString *const kRowDanger   = @"danger";
static NSString *const kRowCategory = @"category"; // detail sections for a menu row
static NSString *const kRowConfirm  = @"confirmOnEnable"; // {title,message,confirm} alert before a switch turns on
static NSString *const kRowDisabled = @"disabled";   // shown muted, and not tappable

static NSString *const kTypeSwitch   = @"switch";
static NSString *const kTypeAction   = @"action";
static NSString *const kTypeInfo     = @"info";
static NSString *const kTypeCategory = @"catnav";

static NSString *const kSecRows   = @"rows";
static NSString *const kSecFooter = @"footer";

static NSString *const kActionSuspend = @"suspend";
static NSString *const kActionWordmark = @"lemWordmark";
static NSString *const kActionLEMWallpaper = @"lemWallpaper";
static NSString *const kActionLEMAppIcon = @"lemAppIcon";
static NSString *const kActionLEMGlass = @"lemGlassPro";
static NSString *const kActionLEMPrivacyReset = @"lemPrivacyReset";
static NSString *const kActionLEMRecallLab = @"lemRecallLab";
static NSString *const kActionLEMAutoReply = @"lemAutoReply";
static NSString *const kActionLEMSpecialContacts = @"lemSpecialContacts";
static NSString *const kActionLEMHushPresets = @"lemHushPresets";
static NSString *const kActionLEMHushHiddenChats = @"lemHushHiddenChats";
static NSString *const kActionLEMHushBackup = @"lemHushBackup";
static NSString *const kActionLEMHushImport = @"lemHushImport";
static NSString *const kLEMWordmarkText = @"lem.customWordmark";
static NSString *const kLEMWordmarkColor = @"lem.customWordmarkColor";
static NSString *const kActionWordmarkColor = @"lemWordmarkColor";
static NSString *const kActionLogExport  = @"logExport";
static NSString *const kActionLogClear   = @"logClear";
static NSString *const kActionLEMSuggestionsLevel = @"lemSuggestionsLevel";

/// Associated-object key for a switch's confirm-on-enable payload.
static const void *kMSGPSwitchConfirmKey = &kMSGPSwitchConfirmKey;


static NSString *const kCellIdentifier = @"msgp.settings.row";

// The row follows contentView's own layout margins, the guide system cells lay
// out against, so it tracks whatever inset UIKit draws the card with. This is
// the hard floor for when those margins come back at zero.
static const CGFloat kContentFloor = 12.0;

#pragma mark - Icon loading

/// Monochrome bundled glyph / SF Symbol by default; the app logo is rendered in
/// its own colours instead of flattened to white.
static UIImage *MSGPSettingsIcon(NSString *name) {
    static NSSet *original;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ original = [NSSet setWithArray:@[@"logo", @"telegram"]]; });

    // The host app's own icon, as it stands on the home screen.
    if ([name isEqualToString:@"messenger"]) {
        NSArray *files = NSBundle.mainBundle.infoDictionary[@"CFBundleIcons"][@"CFBundlePrimaryIcon"][@"CFBundleIconFiles"];
        UIImage *icon = [UIImage imageNamed:files.lastObject ?: @"AppIcon60x60"];
        CGRect rect = CGRectMake(0, 0, 20, 20);
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:rect.size];
        return [[renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [[UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:4.5] addClip];
            [icon drawInRect:rect];
        }] imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    }
    if ([original containsObject:name]) {
        UIImage *img = [UIImage imageNamed:name
                                  inBundle:NSBundle.msgp_resourceBundle
             compatibleWithTraitCollection:nil];
        return [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    }
    UIImage *img = [UIImage msgp_imageNamed:name];
    if (!img) img = [UIImage msgp_symbolNamed:name size:20 weight:UIImageSymbolWeightRegular];
    return img;
}


#pragma mark - iOS 27 Liquid Glass backdrop

/// Aurora backdrop for the LEM settings menu: deep blue/violet/teal light
/// pooled behind translucent glass cards, so the material has something
/// colourful to refract (apple-design: translucency conveys hierarchy,
/// bigger surfaces read thicker, bright edge = light catching material).

/// Native Liquid Glass (iOS 26+ UIGlassEffect) with a material fallback.
/// Glass is used for the floating/navigation layer of this menu only:
/// hero card, nav bar, search capsule and icon tiles — never stacked
/// glass-on-glass, and content rows stay a plain translucent fill so
/// text keeps contrast over the aurora backdrop.
static UIVisualEffect *MSGPGlassEffect(BOOL interactive, UIColor *tint) {
    if (UIAccessibilityIsReduceTransparencyEnabled()) {
        return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark];
    }
    Class glass = NSClassFromString(@"UIGlassEffect");
    if (!glass) return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    SEL withStyle = @selector(effectWithStyle:);
    id effect = [glass respondsToSelector:withStyle]
        ? ((id (*)(Class, SEL, NSInteger))objc_msgSend)(glass, withStyle, 0)
        : [[glass alloc] init];
    if (![effect isKindOfClass:UIVisualEffect.class]) {
        return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    }
    if (tint && [effect respondsToSelector:@selector(setTintColor:)]) {
        ((void (*)(id, SEL, id))objc_msgSend)(effect, @selector(setTintColor:), tint);
    }
    if ([effect respondsToSelector:@selector(setInteractive:)]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, @selector(setInteractive:), interactive);
    }
    return effect;
}

static UIVisualEffectView *MSGPGlassView(CGFloat radius, BOOL interactive, UIColor *tint) {
    UIVisualEffectView *view = [[UIVisualEffectView alloc] initWithEffect:MSGPGlassEffect(interactive, tint)];
    view.layer.cornerRadius = radius;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.clipsToBounds = YES;
    view.layer.borderWidth = 0.5;
    view.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.20].CGColor;
    return view;
}

/// One restrained tint per glyph, iOS-Settings style, so categories are
/// recognisable by colour without painting the whole row.
static UIColor *MSGPGlassTintForIcon(NSString *icon) {
    static NSArray<UIColor *> *palette;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        palette = @[
            [UIColor colorWithRed:0.20 green:0.55 blue:1.00 alpha:0.30],
            [UIColor colorWithRed:0.62 green:0.35 blue:1.00 alpha:0.30],
            [UIColor colorWithRed:0.10 green:0.85 blue:0.75 alpha:0.28],
            [UIColor colorWithRed:1.00 green:0.45 blue:0.65 alpha:0.28],
            [UIColor colorWithRed:1.00 green:0.65 blue:0.25 alpha:0.28],
            [UIColor colorWithRed:0.35 green:0.90 blue:0.45 alpha:0.26],
        ];
    });
    if (!icon.length) return palette[0];
    return palette[icon.hash % palette.count];
}

@interface MSGPGlassBackdropView : UIView
@end
@implementation MSGPGlassBackdropView
+ (Class)layerClass { return CAGradientLayer.class; }
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self=[super initWithFrame:frame])) {
        CAGradientLayer *g=(CAGradientLayer *)self.layer;
        g.colors=@[(id)[UIColor colorWithRed:0.03 green:0.05 blue:0.14 alpha:1].CGColor,
                   (id)[UIColor colorWithRed:0.08 green:0.06 blue:0.22 alpha:1].CGColor,
                   (id)[UIColor colorWithRed:0.02 green:0.10 blue:0.16 alpha:1].CGColor,
                   (id)[UIColor blackColor].CGColor];
        g.locations=@[@0,@0.38,@0.72,@1];
        g.startPoint=CGPointMake(0,0); g.endPoint=CGPointMake(1,1);
        // Soft colour pools (blurred by large corner radius + low alpha).
        NSArray *pools=@[@[[UIColor colorWithRed:0.15 green:0.45 blue:1 alpha:0.22],@(-70),@(-40),@260],
                         @[[UIColor colorWithRed:0.55 green:0.25 blue:1 alpha:0.18],@(190),@(120),@240],
                         @[[UIColor colorWithRed:0.05 green:0.85 blue:0.75 alpha:0.13],@(-90),@(430),@280]];
        for (NSArray *pool in pools) {
            UIView *orb=[[UIView alloc] initWithFrame:CGRectMake([pool[1] floatValue],[pool[2] floatValue],[pool[3] floatValue],[pool[3] floatValue])];
            orb.backgroundColor=pool[0]; orb.layer.cornerRadius=[pool[3] floatValue]/2;
            orb.userInteractionEnabled=NO; [self addSubview:orb];
        }
        UIVisualEffectView *frost=[[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
        frost.translatesAutoresizingMaskIntoConstraints=NO; frost.userInteractionEnabled=NO;
        [self addSubview:frost];
        [NSLayoutConstraint activateConstraints:@[
            [frost.topAnchor constraintEqualToAnchor:self.topAnchor],
            [frost.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [frost.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [frost.trailingAnchor constraintEqualToAnchor:self.trailingAnchor]]];
    }
    return self;
}
@end

#pragma mark - Cell

@interface MSGPSettingsCell : UITableViewCell
@property (nonatomic, strong) UIView *iconTile;
@property (nonatomic, strong) UIVisualEffectView *iconGlass;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *descLabel;
@property (nonatomic, strong) UIStackView *labelStack;
@property (nonatomic, strong) UIView *accessoryContainer;
@end

@implementation MSGPSettingsCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = [UIColor colorWithWhite:1 alpha:0.055];
        self.clipsToBounds = YES;
        self.contentView.clipsToBounds = NO;

        UIView *selected = [[UIView alloc] init];
        selected.backgroundColor = [UIColor colorWithWhite:1 alpha:0.16];
        self.selectedBackgroundView = selected;

        // Invisible slot that keeps the glyph aligned and the label indent
        // consistent; the glyph is monochrome, with no coloured tile.
        _iconTile = [[UIView alloc] init];
        _iconTile.backgroundColor = UIColor.clearColor;
        _iconTile.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_iconTile];
        _iconGlass = MSGPGlassView(11, NO, MSGPGlassTintForIcon(nil));
        _iconGlass.translatesAutoresizingMaskIntoConstraints = NO;
        _iconGlass.userInteractionEnabled = NO;
        [_iconTile addSubview:_iconGlass];
        [NSLayoutConstraint activateConstraints:@[
            [_iconGlass.topAnchor constraintEqualToAnchor:_iconTile.topAnchor],
            [_iconGlass.bottomAnchor constraintEqualToAnchor:_iconTile.bottomAnchor],
            [_iconGlass.leadingAnchor constraintEqualToAnchor:_iconTile.leadingAnchor],
            [_iconGlass.trailingAnchor constraintEqualToAnchor:_iconTile.trailingAnchor],
        ]];

        _iconView = [[UIImageView alloc] init];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.tintColor = MSGPIconColor();
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        [_iconTile addSubview:_iconView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = MSGPFont(16.5, UIFontWeightSemibold);
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.numberOfLines = 0;
        _titleLabel.lineBreakMode = NSLineBreakByWordWrapping;
        _titleLabel.allowsDefaultTighteningForTruncation = YES;
        [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                     forAxis:UILayoutConstraintAxisHorizontal];
        [_titleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow
                                       forAxis:UILayoutConstraintAxisHorizontal];

        _descLabel = [[UILabel alloc] init];
        _descLabel.font = MSGPFont(12.5, UIFontWeightRegular);
        _descLabel.textColor = [UIColor colorWithWhite:1 alpha:0.66];
        _descLabel.numberOfLines = 0;
        _descLabel.lineBreakMode = NSLineBreakByWordWrapping;
        [_descLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                    forAxis:UILayoutConstraintAxisHorizontal];
        [_descLabel setContentHuggingPriority:UILayoutPriorityDefaultLow
                                      forAxis:UILayoutConstraintAxisHorizontal];

        _labelStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _descLabel]];
        _labelStack.axis = UILayoutConstraintAxisVertical;
        _labelStack.alignment = UIStackViewAlignmentLeading;
        _labelStack.spacing = 1.5;
        _labelStack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_labelStack];

        _accessoryContainer = [[UIView alloc] init];
        _accessoryContainer.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_accessoryContainer];

        [_labelStack setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                     forAxis:UILayoutConstraintAxisHorizontal];
        [_accessoryContainer setContentHuggingPriority:UILayoutPriorityRequired
                                               forAxis:UILayoutConstraintAxisHorizontal];
        [_accessoryContainer setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                             forAxis:UILayoutConstraintAxisHorizontal];

        NSLayoutConstraint *centerY = [_labelStack.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor];
        centerY.priority = UILayoutPriorityDefaultHigh;

        NSLayoutConstraint *cvWidth = [self.contentView.widthAnchor constraintEqualToAnchor:self.widthAnchor];
        cvWidth.priority = UILayoutPriorityDefaultHigh;

        // Equal distances on both sides, from the same guide, so the icon and the
        // switch are always the same distance from the border as each other.
        // Breakable, so the floor below wins if the margins are ever zero.
        UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
        NSLayoutConstraint *iconLeadingToMargin =
            [_iconTile.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor];
        NSLayoutConstraint *accessoryTrailingToMargin =
            [_accessoryContainer.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor];
        iconLeadingToMargin.priority = UILayoutPriorityDefaultHigh;
        accessoryTrailingToMargin.priority = UILayoutPriorityDefaultHigh;

        [NSLayoutConstraint activateConstraints:@[
            cvWidth,

            iconLeadingToMargin,
            [_iconTile.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor
                                                                constant:kContentFloor],
            [_iconTile.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_iconTile.widthAnchor constraintEqualToConstant:34],
            [_iconTile.heightAnchor constraintEqualToConstant:34],

            [_iconView.centerXAnchor constraintEqualToAnchor:_iconTile.centerXAnchor],
            [_iconView.centerYAnchor constraintEqualToAnchor:_iconTile.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:20],
            [_iconView.heightAnchor constraintEqualToConstant:20],

            [_labelStack.leadingAnchor constraintEqualToAnchor:_iconTile.trailingAnchor constant:12],
            centerY,
            [_labelStack.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor
                                                               constant:9],
            [self.contentView.bottomAnchor constraintGreaterThanOrEqualToAnchor:_labelStack.bottomAnchor
                                                                       constant:9],
            [_labelStack.trailingAnchor constraintLessThanOrEqualToAnchor:_accessoryContainer.leadingAnchor
                                                                 constant:-10],

            accessoryTrailingToMargin,
            [_accessoryContainer.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor
                                                                        constant:-kContentFloor],
            [_accessoryContainer.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:58],
        ]];
    }
    return self;
}

- (void)layoutSubviews {
    CGFloat accessoryW = self.accessoryContainer.frame.size.width;
    if (accessoryW <= 0) accessoryW = 51.0;
    CGFloat textWidth = self.contentView.layoutMarginsGuide.layoutFrame.size.width
                        - 34 - 12 - 10 - accessoryW;
    if (textWidth > 0) {
        if (self.titleLabel.preferredMaxLayoutWidth != textWidth) {
            self.titleLabel.preferredMaxLayoutWidth = textWidth;
        }
        if (self.descLabel.preferredMaxLayoutWidth != textWidth) {
            self.descLabel.preferredMaxLayoutWidth = textWidth;
        }
    }
    [super layoutSubviews];
}

- (void)prepareForReuse {
    [super prepareForReuse];
    for (UIView *subview in self.accessoryContainer.subviews) [subview removeFromSuperview];
    for (NSLayoutConstraint *c in self.accessoryContainer.constraints.copy) {
        [self.accessoryContainer removeConstraint:c];
    }
    self.titleLabel.text = nil;
    self.titleLabel.textColor = UIColor.labelColor;
    self.descLabel.text = nil;
    self.descLabel.hidden = YES;
    self.iconView.image = nil;
    self.iconView.tintColor = MSGPIconColor();
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.contentView.transform = CGAffineTransformIdentity;
}

- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated {
    [super setHighlighted:highlighted animated:animated];
    if (UIAccessibilityIsReduceMotionEnabled()) return;
    // apple-design: feedback on touch-down, spring back, interruptible.
    [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.4
                        options:UIViewAnimationOptionBeginFromCurrentState|UIViewAnimationOptionAllowUserInteraction
                     animations:^{ self.contentView.transform = highlighted ? CGAffineTransformMakeScale(0.985,0.985) : CGAffineTransformIdentity; }
                     completion:nil];
}
@end

#pragma mark - Base table controller

// Messenger swizzles -[UIBarButtonItem hidesSharedBackground] to answer YES for
// every item, opting its own bars out of the iOS 26 glass platter. A subclass
// method wins over the swizzled base one, so our bar items opt back in.
@interface MSGPBarButtonItem : UIBarButtonItem
/// YES drops the glass capsule iOS 26 puts behind a bar item.
@property (nonatomic) BOOL msgpPlain;
@end

// -viewIsAppearing: is an iOS 17 selector the typecheck SDK predates.
@interface UIViewController (MSGPViewIsAppearing)
- (void)viewIsAppearing:(BOOL)animated;
@end

@implementation MSGPBarButtonItem
- (BOOL)hidesSharedBackground { return self.msgpPlain; }
@end

@interface MSGPTableController : UITableViewController
/// Rebuilt rather than just redrawn: a row that reads a preference is built by
/// the catalog, so a plain -reloadData would redraw the stale row. The base
/// class has no catalog of its own, so this redraws; the detail page overrides
/// it to rebuild its sections first.
- (void)reloadCurrentCategory;
- (UIView *)msgpHeroHeaderWithTitle:(NSString *)title subtitle:(NSString *)subtitle
                               icon:(NSString *)icon pill:(NSString *)pill
                             height:(CGFloat)height statusLabel:(UILabel * __strong *)statusOut;
@end

@implementation MSGPTableController

- (void)reloadCurrentCategory {
    [self.tableView reloadData];
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Pin a fixed dark appearance so the host app's theme can never shift it.
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = UIColor.blackColor;
    self.view.tintColor = MSGPTintColor();

    // In a UITableViewController self.view *is* the table, so the panel colour has
    // to live on the table itself; a clear table let the cards show for a frame
    // over whatever was behind during a push/present, which read as the background
    // arriving late. A backgroundView keeps the surface solid through overscroll.
    self.tableView.backgroundColor = UIColor.clearColor;
    self.tableView.backgroundView = [[MSGPGlassBackdropView alloc] initWithFrame:self.view.bounds];
    self.tableView.separatorColor = [UIColor colorWithWhite:1 alpha:0.10];
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 62, 0, 16);
    if (@available(iOS 15.0, *)) self.tableView.sectionHeaderTopPadding = 0;
    [self.tableView registerClass:MSGPSettingsCell.class forCellReuseIdentifier:kCellIdentifier];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 62;

    UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
    [appearance configureWithTransparentBackground];
    appearance.backgroundEffect = (UIBlurEffect *)MSGPGlassEffect(NO, [UIColor colorWithRed:0.15 green:0.40 blue:1.0 alpha:0.10]);
    appearance.backgroundColor = [UIColor colorWithWhite:0 alpha:0.10];
    appearance.shadowColor = UIColor.clearColor;
    appearance.titleTextAttributes = @{
        NSForegroundColorAttributeName : UIColor.whiteColor,
        NSFontAttributeName : MSGPFont(17, UIFontWeightSemibold),
    };
    self.navigationController.navigationBar.standardAppearance = appearance;
    self.navigationController.navigationBar.scrollEdgeAppearance = appearance;
    self.navigationController.navigationBar.compactAppearance = appearance;
    self.navigationController.navigationBar.tintColor = MSGPTintColor();
    // The back button a push shows is built from this item, so it is ours too.
    self.navigationItem.backBarButtonItem =
        [[MSGPBarButtonItem alloc] initWithTitle:@"" style:UIBarButtonItemStylePlain
                                          target:nil action:nil];

}


// Messenger swizzles -viewIsAppearing: to replace the system back button of
// every pushed controller with its own custom-view item, which has no glass.
// Taking that item off again restores the system one built from the item above.
- (void)viewIsAppearing:(BOOL)animated {
    [super viewIsAppearing:animated];
    UIView *custom = self.navigationItem.leftBarButtonItem.customView;
    if (custom && [NSStringFromClass(custom.class) hasPrefix:@"MSG"]) {
        self.navigationItem.leftBarButtonItem = nil;
    }
}


#pragma mark - Liquid Glass hero header

/// Glass hero card pinned above the list: glyph tile, title, summary and
/// a status/version pill. This is the one large glass surface of the menu;
/// rows below stay translucent fills so nothing stacks glass on glass.
- (UIView *)msgpHeroHeaderWithTitle:(NSString *)title
                           subtitle:(NSString *)subtitle
                               icon:(NSString *)icon
                               pill:(NSString *)pill
                             height:(CGFloat)height
                        statusLabel:(UILabel * __strong *)statusOut {
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, height)];
    header.backgroundColor = UIColor.clearColor;
    UIVisualEffectView *card = MSGPGlassView(28, NO,
        [UIColor colorWithRed:0.20 green:0.50 blue:1.0 alpha:0.14]);
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:card];
    UIView *content = card.contentView;

    UIView *tile = [[UIView alloc] init];
    tile.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:tile];
    UIVisualEffectView *tileGlass = MSGPGlassView(16, NO, MSGPGlassTintForIcon(icon));
    tileGlass.translatesAutoresizingMaskIntoConstraints = NO;
    tileGlass.userInteractionEnabled = NO;
    [tile addSubview:tileGlass];
    UIImageView *glyph = [[UIImageView alloc] initWithImage:MSGPSettingsIcon(icon)];
    glyph.contentMode = UIViewContentModeScaleAspectFit;
    glyph.tintColor = UIColor.whiteColor;
    glyph.translatesAutoresizingMaskIntoConstraints = NO;
    [tile addSubview:glyph];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = title;
    titleLabel.font = MSGPFont(height > 110 ? 27 : 22, UIFontWeightBold);
    titleLabel.textColor = UIColor.whiteColor;
    titleLabel.numberOfLines = 1;
    titleLabel.adjustsFontSizeToFitWidth = YES;
    titleLabel.minimumScaleFactor = 0.8;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:titleLabel];

    UILabel *subLabel = [[UILabel alloc] init];
    subLabel.text = subtitle;
    subLabel.font = MSGPFont(13.5, UIFontWeightRegular);
    subLabel.textColor = [UIColor colorWithWhite:1 alpha:0.72];
    subLabel.numberOfLines = 2;
    subLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:subLabel];

    UIVisualEffectView *pillView = MSGPGlassView(13, NO,
        [UIColor colorWithRed:0.10 green:0.85 blue:0.75 alpha:0.16]);
    pillView.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:pillView];
    UILabel *pillLabel = [[UILabel alloc] init];
    pillLabel.text = pill;
    pillLabel.font = MSGPFont(12, UIFontWeightSemibold);
    pillLabel.textColor = UIColor.whiteColor;
    pillLabel.textAlignment = NSTextAlignmentCenter;
    pillLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [pillView.contentView addSubview:pillLabel];
    if (statusOut) *statusOut = pillLabel;

    [NSLayoutConstraint activateConstraints:@[
        [card.topAnchor constraintEqualToAnchor:header.topAnchor constant:10],
        [card.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-6],
        [card.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:16],
        [card.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [tile.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:18],
        [tile.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [tile.widthAnchor constraintEqualToConstant:56],
        [tile.heightAnchor constraintEqualToConstant:56],
        [tileGlass.topAnchor constraintEqualToAnchor:tile.topAnchor],
        [tileGlass.bottomAnchor constraintEqualToAnchor:tile.bottomAnchor],
        [tileGlass.leadingAnchor constraintEqualToAnchor:tile.leadingAnchor],
        [tileGlass.trailingAnchor constraintEqualToAnchor:tile.trailingAnchor],
        [glyph.centerXAnchor constraintEqualToAnchor:tile.centerXAnchor],
        [glyph.centerYAnchor constraintEqualToAnchor:tile.centerYAnchor],
        [glyph.widthAnchor constraintEqualToConstant:30],
        [glyph.heightAnchor constraintEqualToConstant:30],
        [titleLabel.leadingAnchor constraintEqualToAnchor:tile.trailingAnchor constant:14],
        [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-16],
        [titleLabel.topAnchor constraintEqualToAnchor:content.topAnchor constant:height > 110 ? 20 : 16],
        [subLabel.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
        [subLabel.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-16],
        [subLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:3],
        [pillView.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
        [pillView.topAnchor constraintEqualToAnchor:subLabel.bottomAnchor constant:9],
        [pillView.heightAnchor constraintEqualToConstant:26],
        [pillLabel.leadingAnchor constraintEqualToAnchor:pillView.contentView.leadingAnchor constant:11],
        [pillLabel.trailingAnchor constraintEqualToAnchor:pillView.contentView.trailingAnchor constant:-11],
        [pillLabel.centerYAnchor constraintEqualToAnchor:pillView.contentView.centerYAnchor],
    ]];
    return header;
}

#pragma mark Spacing (tight, even gaps between cards)

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return section == 0 ? 6 : 18;
}
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    return [[UIView alloc] init];
}
- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    if ([view isKindOfClass:UITableViewHeaderFooterView.class]) {
        UILabel *label = ((UITableViewHeaderFooterView *)view).textLabel;
        label.font = MSGPFont(12.5, UIFontWeightRegular);
        label.textColor = [UIColor colorWithWhite:1 alpha:0.55];
    }
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    if ([self respondsToSelector:@selector(tableView:titleForFooterInSection:)]) {
        NSString *footer = [(id<UITableViewDataSource>)self tableView:tableView
                                             titleForFooterInSection:section];
        if (footer.length) return UITableViewAutomaticDimension;
    }
    return CGFLOAT_MIN;
}

#pragma mark Cell configuration (shared)

- (void)configureCell:(MSGPSettingsCell *)cell withRow:(NSDictionary *)row {
    BOOL disabled = [row[kRowDisabled] boolValue];

    cell.titleLabel.text = row[kRowTitle];
    cell.titleLabel.textColor = disabled ? UIColor.tertiaryLabelColor
                              : [row[kRowDanger] boolValue] ? UIColor.systemRedColor
                                                            : UIColor.labelColor;
    NSString *desc = row[kRowDesc];
    cell.descLabel.text = desc;
    cell.descLabel.hidden = (desc.length == 0);

    cell.iconView.image = MSGPSettingsIcon(row[kRowIcon]);
    cell.iconView.tintColor = MSGPIconColor();
    cell.iconGlass.effect = MSGPGlassEffect(NO, MSGPGlassTintForIcon(row[kRowIcon]));

    NSString *type = row[kRowType];

    if ([type isEqualToString:kTypeSwitch]) {
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.onTintColor = MSGPTintColor();
        toggle.on = [MSGPPrefs.shared rawBoolForKey:row[kRowKey]];
        [toggle setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [toggle setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        objc_setAssociatedObject(toggle, @selector(tag), row[kRowKey],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (row[kRowConfirm]) {
            objc_setAssociatedObject(toggle, kMSGPSwitchConfirmKey, row[kRowConfirm],
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [toggle addTarget:self action:@selector(msgpToggleSwitch:)
         forControlEvents:UIControlEventValueChanged];
        [self setAccessory:toggle inCell:cell];

    } else if ([type isEqualToString:kTypeInfo]) {
        NSString *link = row[kRowLink];
        UILabel *value = [[UILabel alloc] init];
        value.text = row[kRowValue];
        value.font = MSGPFont(15, link.length ? UIFontWeightMedium : UIFontWeightRegular);
        value.textColor = link.length ? MSGPTintColor() : UIColor.labelColor;
        value.textAlignment = NSTextAlignmentRight;
        [self setAccessory:value inCell:cell];
        cell.selectionStyle = link.length ? UITableViewCellSelectionStyleDefault
                                          : UITableViewCellSelectionStyleNone;

    } else {   // action / category: value and/or chevron
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        NSMutableArray<UIView *> *pieces = [NSMutableArray array];
        NSString *value = row[kRowValue];
        if (value.length) {
            UILabel *valueLabel = [[UILabel alloc] init];
            valueLabel.font = MSGPFont(15, UIFontWeightRegular);
            valueLabel.textColor = UIColor.secondaryLabelColor;
            valueLabel.text = value;
            [pieces addObject:valueLabel];
        }
        BOOL showChevron = [type isEqualToString:kTypeCategory] ||
                           row[kRowCategory] != nil ||
                           [row[kRowKey] isEqualToString:kActionWordmark] ||
                           [row[kRowKey] isEqualToString:kActionWordmarkColor] ||
                           [row[kRowKey] isEqualToString:kActionLEMWallpaper];
        if (showChevron) {
            UIImageView *chevron = [[UIImageView alloc] initWithImage:
                [UIImage msgp_symbolNamed:@"chevron.right"
                                     size:13 weight:UIImageSymbolWeightSemibold]];
            chevron.tintColor = UIColor.tertiaryLabelColor;
            [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [chevron setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [pieces addObject:chevron];
        }
        if (pieces.count) {
            UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:pieces];
            stack.axis = UILayoutConstraintAxisHorizontal;
            stack.alignment = UIStackViewAlignmentCenter;
            stack.spacing = 7;
            [stack setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [stack setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [self setAccessory:stack inCell:cell];
        }
    }

    // The colours are what stop the user reaching for it; the flag below is
    // what actually stops the touch. Cells are reused, so the enabled case
    // resets every one of these explicitly.
    cell.contentView.alpha = disabled ? 0.4 : 1.0;
    cell.userInteractionEnabled = !disabled;
    if (disabled) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.iconView.tintColor = UIColor.tertiaryLabelColor;
    }
}

- (void)setAccessory:(UIView *)view inCell:(MSGPSettingsCell *)cell {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.accessoryContainer addSubview:view];
    [NSLayoutConstraint activateConstraints:@[
        [view.leadingAnchor constraintEqualToAnchor:cell.accessoryContainer.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:cell.accessoryContainer.trailingAnchor],
        [view.centerYAnchor constraintEqualToAnchor:cell.accessoryContainer.centerYAnchor],
        [view.topAnchor constraintGreaterThanOrEqualToAnchor:cell.accessoryContainer.topAnchor],
        [view.bottomAnchor constraintLessThanOrEqualToAnchor:cell.accessoryContainer.bottomAnchor],
    ]];
    // The switch sizes the container, never a constant: iOS 26 made UISwitch
    // wider than the 51x31 it had been for years, so a fixed width is a
    // conflicting required constraint and the solver picks which one loses.
    if ([view isKindOfClass:UISwitch.class]) {
        [NSLayoutConstraint activateConstraints:@[
            [view.topAnchor constraintEqualToAnchor:cell.accessoryContainer.topAnchor],
            [view.bottomAnchor constraintEqualToAnchor:cell.accessoryContainer.bottomAnchor],
        ]];
    }
}

// Write the recorded diagnostic log to a text file and hand it to the share
// sheet, so a bug report can carry it.
- (void)exportLogs {
    if (MSGPLogLineCount() == 0) {
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.logEmpty") success:NO];
        return;
    }
    NSURL *file = MSGPLogWriteExportFile();
    if (!file) {
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.logEmpty") success:NO];
        return;
    }
    UIActivityViewController *share =
        [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    share.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 0, 0);
    [self presentViewController:share animated:YES completion:nil];
}

- (void)msgpToggleSwitch:(UISwitch *)sender {
    NSString *key = objc_getAssociatedObject(sender, @selector(tag));
    if (!key) return;

    NSDictionary *confirm = objc_getAssociatedObject(sender, kMSGPSwitchConfirmKey);
    if (sender.isOn && confirm) {
        // Snapped back first, so cancelling (or dismissing the card) leaves
        // both the switch and the stored preference exactly as they were.
        [sender setOn:NO animated:NO];
        [MSGPAlert showWithTitle:confirm[kRowTitle]
                         message:confirm[@"message"]
                     cancelTitle:MSGPL(@"common.cancel")
                    confirmTitle:confirm[@"confirm"]
                     destructive:YES
                       onConfirm:^{
            [sender setOn:YES animated:YES];
            [MSGPPrefs.shared setBool:YES forKey:key];
            [MSGPPrefs.shared commit];
        }
                        onCancel:nil];
        return;
    }

    [MSGPPrefs.shared setBool:sender.isOn forKey:key];
    [MSGPPrefs.shared commit];
}

@end

#pragma mark - Row builders (shared helpers)

static NSDictionary *MSGPSwitchRow(NSString *key, NSString *title, NSString *desc, NSString *icon) {
    NSMutableDictionary *row = [@{ kRowType : kTypeSwitch, kRowKey : key,
                                   kRowTitle : title, kRowIcon : icon } mutableCopy];
    if (desc.length) row[kRowDesc] = desc;
    return row;
}
static NSDictionary *MSGPActionRow(NSString *action, NSString *title, NSString *desc,
                                   NSString *icon, BOOL danger) {
    NSMutableDictionary *row = [@{ kRowType : kTypeAction, kRowKey : action,
                                   kRowTitle : title, kRowIcon : icon } mutableCopy];
    if (desc.length) row[kRowDesc] = desc;
    if (danger) row[kRowDanger] = @YES;
    return row;
}
static NSDictionary *MSGPInfoRow(NSString *title, NSString *value, NSString *icon, NSString *link) {
    NSMutableDictionary *row = [@{ kRowType : kTypeInfo, kRowTitle : title,
                                   kRowValue : value, kRowIcon : icon } mutableCopy];
    if (link.length) row[kRowLink] = link;
    return row;
}
static NSDictionary *MSGPSection(NSString *footer, NSArray *rows) {
    NSMutableDictionary *s = [@{ kSecRows : rows } mutableCopy];
    if (footer.length) s[kSecFooter] = footer;
    return s;
}

#pragma mark - Category definitions

/// The categories as written: each has a title, summary, menu glyph, and the
/// grouped sections shown on its own page. Read through MSGPCategories(), which
/// decides the order they are shown in.
static NSArray<NSDictionary *> *MSGPCategoryCatalog(void) {
    return @[
        @{ kRowTitle : @"LEM Mod", kRowDesc : @"Liquid Glass, tên, màu, ảnh nền và chẩn đoán",
           kRowIcon : @"sparkles", kRowCategory : @[
            MSGPSection(nil, @[
                MSGPSwitchRow(@"lem.pauseAll", @"Tạm tắt toàn bộ LEM", @"Bật khi test lỗi; tắt đi mọi tính năng trở lại như cũ", @"pause.circle"),
            ]),
            MSGPSection(@"Kính Apple cho giao diện chat, không phủ thêm tab bar hoặc tìm kiếm.", @[
                MSGPSwitchRow(@"lem.chat.nativeGlass", @"Liquid Glass 2.0", @"Ô nhập, bong bóng, header và menu nhấn giữ", @"sparkles"),
                MSGPSwitchRow(@"lem.glass.chatHeader", @"Kính tên và nút gọi", @"Hai cụm bo tròn ngang trong chat", @"capsule"),
                MSGPSwitchRow(@"lem.rainbow.bannerGlass", @"Kính nền thông báo", @"Tắt để chỉ dùng viền; giữ chữ và thao tác gốc", @"drop"),
                MSGPSwitchRow(@"lem.glass.pure", @"Pure Glass", @"Giảm lớp màu của kính chat", @"drop"),
                MSGPSwitchRow(@"lem.glass.spring", @"Đàn hồi kính khi chạm", @"Hiệu ứng thử nghiệm; tắt nếu ảnh hưởng thao tác", @"waveform.path"),
                MSGPSwitchRow(@"lem.rainbow.enabled", @"Viền kính", @"Bật hoặc tắt viền màu cho tất cả Liquid Glass", @"capsule"),
                MSGPActionRow(kActionLEMGlass, @"Tùy chỉnh kính", @"Màu viền kính, độ trong và tốc độ", @"slider.horizontal.3", NO),
            ]),
            MSGPSection(nil, @[
                MSGPActionRow(kActionWordmark, @"Đổi chữ Messenger", @"Tùy chỉnh chữ ở đầu danh sách tin nhắn", @"textformat", NO),
                MSGPActionRow(kActionWordmarkColor, @"Màu chữ Messenger", @"Chọn màu hoặc nhập HEX", @"paintpalette", NO),
                MSGPActionRow(kActionLEMWallpaper, @"Wallpaper Pro", @"Ảnh nền inbox, thu phóng và vị trí", @"photo.on.rectangle", NO),
                MSGPSwitchRow(@"lem.wallpaper.chat", @"Ảnh nền riêng từng chat", @"Bật rồi bấm nút Ảnh nền LEM trong chat; chỉ mình anh thấy, người kia không thấy", @"photo"),
                MSGPActionRow(kActionLEMAppIcon, @"Biểu tượng Messenger", @"Mặc định, Dreamy, Chill, Fab… và 13 logo LEM khi inject IPA", @"app.badge.fill", NO),
            ]),
            MSGPSection(@"Privacy Pro • khóa cục bộ thử nghiệm, không bảo vệ thông báo hay thiết bị khác.", @[
                MSGPSwitchRow(@"lem.privacy.chatGesture", @"Thiết lập khóa Face ID từng chat", @"Giữ hai ngón tay trong chat để thêm hoặc bỏ khóa", @"faceid"),
                MSGPSwitchRow(@"lem.privacy.snapshot", @"Che nội dung đa nhiệm", @"Che màn hình khi rời ứng dụng", @"lock.shield"),
                MSGPSwitchRow(@"lem.privacy.notificationPreview", @"Ẩn xem trước thông báo cục bộ", @"Không áp dụng thông báo do extension hoặc máy chủ tạo", @"bell.slash"),
                MSGPActionRow(kActionLEMPrivacyReset, @"Xóa danh sách khóa chat", @"Cần xác thực Face ID", @"lock.open", NO),
                MSGPSwitchRow(@"lem.autoreply.enabled", @"Tự động trả lời", @"Trả lời theo từ khóa khi Messenger đang mở", @"arrowshape.turn.up.left"),
                MSGPSwitchRow(@"lem.autoreply.groups", @"Trả lời cả trong nhóm", @"Mặc định tắt, chỉ trả lời chat riêng", @"person.3"),
                MSGPActionRow(kActionLEMAutoReply, @"Chỉnh câu trả lời", @"Từ khoá → câu gửi, tối đa 20 câu • bấm để chỉnh", @"text.bubble", NO),
            ]),
            MSGPSection(@"Tin nhắn thu hồi • chặn tombstone ở database LightSpeed, Messenger tự hiện tin/ảnh gốc + [Đã thu hồi]. Cần mở lại app sau khi bật/tắt.", @[
                MSGPSwitchRow(@"lem.antiUnsend", @"Chống thu hồi tin nhắn", @"Giữ chữ, ảnh, sticker, voice gốc trong chat khi bên kia thu hồi", @"shield.lefthalf.filled"),
                MSGPActionRow(kActionLEMRecallLab, @"Anti-Unsend Lab", @"Chẩn đoán hook chống thu hồi", @"arrow.uturn.backward.circle", NO),
            ]),
            MSGPSection(@"Người quan trọng • chỉ ghi tín hiệu Messenger đã hiện trên máy này khi app đang mở; app bị treo/đóng hoặc người đó không hiện trong inbox/chat/story thì không theo dõi liên tục được.", @[
                MSGPSwitchRow(@"lem.special.enabled", @"Theo dõi người quan trọng", @"Ghi online/offline, đang nhập, đổi avatar và note khi tín hiệu hiện trên máy", @"star.circle"),
                MSGPSwitchRow(@"lem.special.notify", @"Báo khi người quan trọng thay đổi", @"Hiện banner trong Messenger; không gửi thông báo hệ thống khi app đóng", @"bell.badge"),
                MSGPActionRow(kActionLEMSpecialContacts, @"Người quan trọng & lịch sử", @"Nhập tối đa 20 tên hiển thị và xem tối đa 500 sự kiện trên máy", @"person.crop.circle.badge.checkmark", NO),
            ]),
            MSGPSection(@"LEM • riêng tư, mặc định tắt hết. Chỉ áp dụng trên máy này.", @[
                MSGPSwitchRow(@"lem.hush.hideReadReceipts", @"Ẩn đã xem", @"Mở chat không gửi trạng thái đã đọc", @"eye.slash"),
                MSGPSwitchRow(@"lem.hush.anonymousStories", @"Xem story ẩn danh", @"Không gửi dấu đã xem story", @"person.crop.circle.badge.questionmark"),
                MSGPSwitchRow(@"lem.hush.hideScreenshotNotice", @"Ẩn thông báo chụp màn hình", @"Không báo trong chat khi anh chụp màn hình", @"camera.viewfinder"),
                MSGPSwitchRow(@"lem.hush.hideTypingIndicator", @"Ẩn dòng đang nhập", @"Ẩn chỉ báo đang nhập trên máy anh", @"ellipsis.bubble"),
            ]),
            MSGPSection(@"LEM • dọn giao diện, mặc định tắt hết.", @[
                MSGPSwitchRow(@"lem.hush.hideMetaAI", @"Ẩn nút Meta AI", @"Ẩn nút Meta AI nổi", @"sparkles"),
                MSGPSwitchRow(@"lem.hush.hideAlsoFromMeta", @"Ẩn mục Also from Meta", @"Gọn menu Messenger", @"rectangle.stack.badge.minus"),
                MSGPSwitchRow(@"lem.hush.hideClutter", @"Ẩn gợi ý kết bạn / quảng bá", @"Ẩn hàng gợi ý rõ ràng ở danh sách", @"line.3.horizontal.decrease.circle"),
                MSGPSwitchRow(@"lem.hush.hideTabBadges", @"Ẩn badge tab", @"Ẩn chấm số trên thanh tab", @"app.badge"),
                MSGPSwitchRow(@"lem.hush.hidePeopleTab", @"Ẩn nút People", @"Ẩn nút Mọi người trên thanh tab", @"person.2.slash"),
                MSGPSwitchRow(@"lem.hush.hideNotificationsTab", @"Ẩn nút Thông báo", @"Ẩn nút Thông báo trên thanh tab", @"bell.slash"),
                MSGPSwitchRow(@"lem.clean.storyTray", @"Ẩn hàng story", @"Ẩn khay story ở đầu danh sách chat", @"rectangle.stack.badge.minus"),
                MSGPSwitchRow(@"lem.clean.notes", @"Ẩn bong bóng ghi chú", @"Ẩn note trên hàng story", @"note.text"),
                MSGPSwitchRow(@"lem.clean.suggestions", @"Ẩn gợi ý kết bạn (sâu)", @"Chặn gợi ý People You May Know ở tầng dữ liệu", @"person.badge.minus"),
                MSGPSwitchRow(@"lem.hush.squareAvatars", @"Avatar bo vuông", @"Avatar trong danh sách bo góc nhẹ thay vì tròn", @"square.crop.circle"),
                MSGPActionRow(kActionLEMHushHiddenChats, @"Ẩn đoạn chat chọn sẵn", @"Ẩn theo tên ở inbox, chỉ trên máy này", @"eye.slash.circle", NO),
            ]),
            MSGPSection(@"LEM • story, media và liên kết.", @[
                MSGPSwitchRow(@"lem.viewonce.unlimited", @"Xem ảnh 1 lần nhiều lần", @"Mặc định bật; mở lại ảnh xem 1 lần nhiều lần ngay trong chat", @"eye.circle"),
                MSGPSwitchRow(@"lem.hush.hideStoryReplyBar", @"Ẩn thanh trả lời story", @"Xem story gọn hơn", @"rectangle.slash"),
                MSGPSwitchRow(@"lem.hush.noStoryAutoAdvance", @"Không tự chuyển story", @"Chỉ chuyển khi anh chạm hoặc vuốt", @"hand.tap"),
                MSGPSwitchRow(@"lem.hush.loopStories", @"Lặp video story", @"Video story phát lại khi hết", @"repeat"),
                MSGPSwitchRow(@"lem.hush.saveMediaLongPress", @"Nhấn giữ lưu ảnh đang xem", @"Nhấn giữ 0,8 giây trong story / ảnh để lưu vào Ảnh", @"square.and.arrow.down"),
                MSGPSwitchRow(@"lem.hush.hdUpload", @"Gửi ảnh / video HD", @"Ưu tiên chất lượng cao khi Messenger hỗ trợ", @"photo.badge.checkmark"),
                MSGPSwitchRow(@"lem.hush.externalLinks", @"Mở link ngoài Messenger", @"Link web mở bằng trình duyệt mặc định", @"safari"),
            ]),
            MSGPSection(@"LEM • bộ cài nhanh và sao lưu cài đặt.", @[
                MSGPActionRow(kActionLEMHushPresets, @"Bộ cài nhanh LEM", @"Yên tĩnh, Riêng tư hoặc tắt hết mục riêng tư/gọn giao diện", @"slider.horizontal.3", NO),
                MSGPActionRow(kActionLEMHushBackup, @"Sao lưu cài đặt LEM", @"Xuất file JSON để lưu hoặc chia sẻ", @"square.and.arrow.up.on.square", NO),
                MSGPActionRow(kActionLEMHushImport, @"Khôi phục cài đặt LEM", @"Dán nội dung JSON đã sao lưu", @"square.and.arrow.down.on.square", NO),
            ]),
            MSGPSection(@"LEM • vui — mặc định tắt hết.", @[
                MSGPSwitchRow(@"lem.fun.boldItalic", @"Chữ đậm / nghiêng", @"**đậm**  *nghiêng*", @"bold"),
                MSGPSwitchRow(@"lem.fun2.strikeUnderline", @"Gạch ngang / gạch chân", @"~~gạch~~  __chân__", @"strikethrough"),
                MSGPSwitchRow(@"lem.fun.bigText", @"Chữ bong bóng to hơn", @"", @"textformat.size.larger"),
                MSGPSwitchRow(@"lem.fun.rainbowText", @"Chữ cầu vồng", @"", @"rainbow"),
                MSGPSwitchRow(@"lem.fun2.neonText", @"Chữ neon phát sáng", @"", @"bolt.fill"),
                MSGPSwitchRow(@"lem.fun2.roundedFont", @"Font tròn", @"", @"textformat"),
                MSGPSwitchRow(@"lem.fun.confetti", @"Pháo giấy khi mở chat", @"", @"party.popper"),
                MSGPSwitchRow(@"lem.fun2.heartsTap", @"Chạm đúp thả tim bay", @"", @"heart.fill"),
                MSGPSwitchRow(@"lem.fun2.snow", @"Tuyết rơi", @"", @"snowflake"),
                MSGPSwitchRow(@"lem.fun.haptics", @"Rung nhẹ khi mở chat", @"", @"iphone.radiowaves.left.and.right"),
                MSGPSwitchRow(@"lem.fun2.greeting", @"Lời chào theo giờ", @"", @"sun.max.fill"),
                MSGPSwitchRow(@"lem.fun2.charCounter", @"Đếm ký tự khi soạn", @"", @"number"),
                MSGPSwitchRow(@"lem.fun.quietBanners", @"Yên tĩnh: ẩn banner trong app", @"Không chặn push hệ thống", @"bell.slash"),
                MSGPSwitchRow(@"lem.fun.landscape", @"Xoay ngang Messenger", @"", @"rotate.right"),
                MSGPSwitchRow(@"lem.fun2.hideTabLabels", @"Ẩn nhãn thanh tab", @"", @"tag.slash"),
                MSGPSwitchRow(@"lem.fun.saveVoice", @"Tự lưu voice đang phát", @"Documents/LEM-Voice", @"waveform.badge.plus"),
            ]),
            MSGPSection(nil, @[
                MSGPSwitchRow(@"lem.instant.hide", @"Ẩn Ảnh tức thì", @"Ẩn ngay khi nút xuất hiện, không hiện chớp", @"eye.slash"),
            ]),
        ]},
        @{ kRowTitle : MSGPL(@"cat.logs.title"), kRowDesc : MSGPL(@"cat.logs.summary"),
           kRowIcon : @"ladybug.fill", kRowCategory : @[
            MSGPSection(nil, @[
                MSGPInfoRow(MSGPL(@"logs.recordedlines"),
                            [NSString stringWithFormat:@"%lu", (unsigned long)MSGPLogLineCount()],
                            @"doc.text", nil),
            ]),
            MSGPSection(nil, @[
                MSGPActionRow(kActionLogExport, MSGPL(@"row.logexport.title"),
                              MSGPL(@"row.logexport.desc"), @"square.and.arrow.up", NO),
                MSGPActionRow(kActionLogClear, MSGPL(@"row.logclear.title"),
                              MSGPL(@"row.logclear.desc"), @"trash.fill", NO),
            ]),
        ]},
    ];
}

/// The categories in the order the menu shows them: alphabetical by the title
/// the user is actually reading. -localizedStandardCompare: treats case, accents
/// and digits the way the current language expects, so the order is decided after
/// the strings are resolved. Nothing depends on the position: a pushed page is
/// matched back to its category by glyph, never by index.
static NSArray<NSDictionary *> *MSGPCategories(void) {
    return [MSGPCategoryCatalog() sortedArrayUsingComparator:
        ^NSComparisonResult(NSDictionary *first, NSDictionary *second) {
        BOOL a=[first[kRowTitle] isEqualToString:@"LEM Mod"], b=[second[kRowTitle] isEqualToString:@"LEM Mod"];
        if(a!=b)return a?NSOrderedAscending:NSOrderedDescending;
        return [(NSString *)first[kRowTitle] localizedStandardCompare:second[kRowTitle]];
    }];
}

#pragma mark - Compact menu (73 flat rows -> 11 main rows, no feature removed)

static NSArray *LEMRowsWithKeys(NSArray *sections, NSArray<NSString *> *keys) {
    NSMutableArray *out=[NSMutableArray array];
    for (NSString *key in keys) for (NSDictionary *sec in sections)
        for (NSDictionary *row in sec[kSecRows])
            if ([row[kRowKey] isEqualToString:key]) [out addObject:row];
    return out;
}
static NSDictionary *LEMCompactCategory(NSString *title, NSString *desc, NSString *icon, NSArray *sections) {
    return @{kRowTitle:title, kRowDesc:desc, kRowIcon:icon, kRowCategory:sections};
}
static NSArray<NSDictionary *> *LEMCompactCategories(void) {
    NSArray *cats=MSGPCategoryCatalog();
    NSArray *lem=nil, *logs=nil;
    for (NSDictionary *c in cats) {
        if ([c[kRowTitle] isEqualToString:@"LEM Mod"]) lem=c[kRowCategory]; else logs=c[kRowCategory];
    }
    if (lem.count<12) return @[];
    // Saved choices, not the Pause-all-masked runtime values: this row is
    // a settings display, so it must not read "Tắt" while paused.
    BOOL clutter=[MSGPPrefs.shared rawBoolForKey:@"lem.hush.hideClutter"];
    BOOL deep=[MSGPPrefs.shared rawBoolForKey:@"lem.clean.suggestions"];
    NSString *level=deep?@"Sâu":(clutter?@"Thường":@"Tắt");
    NSMutableArray *declutter=[NSMutableArray array];
    for (NSDictionary *row in lem[7][kSecRows]) {
        NSString *k=row[kRowKey];
        if ([k isEqualToString:@"lem.hush.hideClutter"]) {
            [declutter addObject:MSGPActionRow(kActionLEMSuggestionsLevel,@"Ẩn gợi ý kết bạn",
                [NSString stringWithFormat:@"Mức hiện tại: %@ • Tắt / Thường / Sâu",level],
                @"line.3.horizontal.decrease.circle",NO)];
        } else if (![k isEqualToString:@"lem.clean.suggestions"]) [declutter addObject:row];
    }
    [declutter addObjectsFromArray:lem[11][kSecRows]];
    NSMutableArray *data=[NSMutableArray arrayWithArray:lem[9][kSecRows]];
    [data addObjectsFromArray:LEMRowsWithKeys(lem,@[kActionLEMRecallLab])];
    NSMutableArray *dataSections=[NSMutableArray arrayWithObject:MSGPSection(@"Bộ cài nhanh, sao lưu và chẩn đoán.",data)];
    if (logs) [dataSections addObjectsFromArray:logs];
    [dataSections addObject:MSGPSection(nil,@[MSGPActionRow(kActionSuspend,MSGPL(@"row.suspend.title"),MSGPL(@"row.suspend.desc"),@"power",NO)])];
    return @[
      LEMCompactCategory(@"Liquid Glass",@"Kính chat, viền và tùy chỉnh",@"sparkles",@[lem[1]]),
      LEMCompactCategory(@"Giao diện",@"Chữ, ảnh nền, biểu tượng",@"paintpalette",@[lem[2]]),
      LEMCompactCategory(@"Tin nhắn thu hồi",@"Chặn tombstone ở database, hiện tin/ảnh gốc",@"arrow.uturn.backward.circle",
        @[MSGPSection(lem[4][kSecFooter],LEMRowsWithKeys(lem,@[@"lem.antiUnsend",kActionLEMRecallLab]))]),
      LEMCompactCategory(@"Tự trả lời",@"Trả lời theo từ khóa",@"text.bubble",
        @[MSGPSection(nil,LEMRowsWithKeys(lem,@[@"lem.autoreply.enabled",@"lem.autoreply.groups",kActionLEMAutoReply]))]),
      LEMCompactCategory(@"Người quan trọng",@"Theo dõi + lịch sử",@"star.circle",@[lem[5]]),
      LEMCompactCategory(@"Riêng tư",@"Đã xem, story, Face ID…",@"lock.shield",
        @[MSGPSection(lem[3][kSecFooter],LEMRowsWithKeys(lem,@[@"lem.privacy.chatGesture",@"lem.privacy.snapshot",@"lem.privacy.notificationPreview",kActionLEMPrivacyReset])),lem[6]]),
      LEMCompactCategory(@"Dọn giao diện",@"Meta AI, gợi ý, tab…",@"line.3.horizontal.decrease.circle",
        @[MSGPSection(lem[7][kSecFooter],declutter)]),
      LEMCompactCategory(@"Story & media",@"HD, lưu ảnh, mở link",@"play.rectangle",@[lem[8]]),
      LEMCompactCategory(@"LEM vui",@"16 hiệu ứng",@"party.popper",@[lem[10]]),
      LEMCompactCategory(@"Dữ liệu & chẩn đoán",@"Preset, backup, log, Lab",@"ladybug.fill",dataSections),
    ];
}
static NSDictionary *LEMPauseSection(void) {
    for (NSDictionary *c in MSGPCategoryCatalog())
        if ([c[kRowTitle] isEqualToString:@"LEM Mod"]) return c[kRowCategory][0];
    return MSGPSection(nil,@[]);
}

#pragma mark - Category detail page

@interface MSGPSettingsDetailController : MSGPTableController {
@protected
    NSDictionary *_category;
    NSArray<NSDictionary *> *_sections;
}
- (instancetype)initWithCategory:(NSDictionary *)category;
@end

@implementation MSGPSettingsDetailController

- (instancetype)initWithCategory:(NSDictionary *)category {
    if ((self = [super init])) {
        _category = category;
        _sections = category[kRowCategory];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _category[kRowTitle];
    if (![self isKindOfClass:NSClassFromString(@"MSGPSettingsMenuController")]) {
        self.tableView.tableHeaderView = [self msgpHeroHeaderWithTitle:_category[kRowTitle]
            subtitle:_category[kRowDesc] icon:_category[kRowIcon]
            pill:@"LEM Mod" height:118 statusLabel:NULL];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && header.frame.size.width != self.tableView.bounds.size.width) {
        CGRect frame = header.frame;
        frame.size.width = self.tableView.bounds.size.width;
        header.frame = frame;
        self.tableView.tableHeaderView = header;
    }
}

- (NSArray<NSDictionary *> *)rowsInSection:(NSInteger)section {
    return _sections[section][kSecRows];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return (NSInteger)_sections.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[self rowsInSection:section].count;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return _sections[section][kSecFooter];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    MSGPSettingsCell *cell = [tableView dequeueReusableCellWithIdentifier:kCellIdentifier forIndexPath:indexPath];
    [self configureCell:cell withRow:[self rowsInSection:indexPath.section][indexPath.row]];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = [self rowsInSection:indexPath.section][indexPath.row];
    if (![row[kRowType] isEqualToString:kTypeAction]) return;
    // userInteractionEnabled already stops a tap; this is the guard for anything
    // that reaches the delegate another way, such as an accessibility action.
    if ([row[kRowDisabled] boolValue]) return;
    NSString *action = row[kRowKey];

    if ([action isEqualToString:kActionSuspend]) {
        UIApplication *app = UIApplication.sharedApplication;
        if ([app respondsToSelector:@selector(suspend)]) [app performSelector:@selector(suspend)];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ exit(0); });
    } else if ([action isEqualToString:kActionLEMSuggestionsLevel]) {
        UIAlertController *sheet=[UIAlertController alertControllerWithTitle:@"Ẩn gợi ý kết bạn"
            message:@"Thường ẩn hàng gợi ý ở danh sách. Sâu chặn thêm ở tầng dữ liệu."
            preferredStyle:UIAlertControllerStyleActionSheet];
        __weak __typeof(self) weakSelf=self;
        NSArray *levels=@[@[@"Tắt",@NO,@NO],@[@"Thường",@YES,@NO],@[@"Sâu",@YES,@YES]];
        for (NSArray *lv in levels) [sheet addAction:[UIAlertAction actionWithTitle:lv[0]
            style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                [MSGPPrefs.shared setBool:[lv[1] boolValue] forKey:@"lem.hush.hideClutter"];
                [MSGPPrefs.shared setBool:[lv[2] boolValue] forKey:@"lem.clean.suggestions"];
                [MSGPPrefs.shared commit]; [weakSelf reloadCurrentCategory];
            }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
        sheet.popoverPresentationController.sourceView=self.view;
        sheet.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(self.view.bounds),CGRectGetMidY(self.view.bounds),0,0);
        [self presentViewController:sheet animated:YES completion:nil];
    } else if ([action isEqualToString:kActionLEMGlass]) {
        [self.navigationController pushViewController:LEMGlassSettings() animated:YES];
    } else if ([action isEqualToString:kActionLEMAutoReply]) {
        LEMAutoReplySettings(self);
    } else if ([action isEqualToString:kActionLEMSpecialContacts]) {
        LEMSpecialContactsSettings(self);
    } else if ([action isEqualToString:kActionLEMRecallLab]) {
        LEMRecallLab(self);
    } else if ([action isEqualToString:kActionLEMPrivacyReset]) {
        LEMResetPrivacyLocks(self);
    } else if ([action isEqualToString:kActionLEMHushPresets]) {
        __weak __typeof(self) weakSelf = self;
        LEMHushPresets(self, ^{ [weakSelf reloadCurrentCategory]; });
    } else if ([action isEqualToString:kActionLEMHushHiddenChats]) {
        __weak __typeof(self) weakSelf = self;
        LEMHushHiddenChatsEditor(self, ^{ [weakSelf reloadCurrentCategory]; });
    } else if ([action isEqualToString:kActionLEMHushBackup]) {
        LEMHushBackup(self);
    } else if ([action isEqualToString:kActionLEMHushImport]) {
        __weak __typeof(self) weakSelf = self;
        LEMHushImport(self, ^{ [weakSelf reloadCurrentCategory]; });
    } else if ([action isEqualToString:kActionLEMAppIcon]) {
        [self.navigationController pushViewController:[[MSGPAppIconController alloc] init] animated:YES];
    } else if ([action isEqualToString:kActionLEMWallpaper]) {
        [self.navigationController pushViewController:LEMWallpaperSettings() animated:YES];
    } else if ([action isEqualToString:kActionWordmarkColor]) {
        [self presentLEMWordmarkColorPicker];
    } else if ([action isEqualToString:kActionWordmark]) {
        [self presentLEMWordmarkEditor];
    } else if ([action isEqualToString:kActionLogExport]) {
        [self exportLogs];
    } else if ([action isEqualToString:kActionLogClear]) {
        MSGPLogClear();
        // Rebuild the page so the recorded-line count drops to 0 at once, rather
        // than showing the pre-clear count until the user leaves and comes back.
        [self reloadCurrentCategory];
        [MSGPToastManager.shared showMessage:MSGPL(@"toast.logCleared") success:YES];
    }
}

- (void)reloadCurrentCategory {
    NSString *icon = _category[kRowIcon];
    for (NSDictionary *category in LEMCompactCategories()) {
        if ([category[kRowIcon] isEqualToString:icon]) {
            _category = category;
            _sections = category[kRowCategory];
            break;
        }
    }
    self.title = _category[kRowTitle];
    [self.tableView reloadData];
}

// Re-localize when returning from a pushed page (e.g. the language picker).
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadCurrentCategory];
}

- (void)presentLEMWordmarkHexEditor {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Màu HEX"
        message:@"Nhập mã 6 ký tự, ví dụ #C7A054." preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"#C7A054";
        field.text = [MSGPPrefs.shared stringForKey:kLEMWordmarkColor];
        field.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    __weak UIAlertController *weakAlert = alert;
    __weak __typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Lưu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *hex = [weakAlert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if ([hex hasPrefix:@"#"]) hex = [hex substringFromIndex:1];
        if (hex.length != 6 || [hex rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet]].location != NSNotFound) {
            dispatch_async(dispatch_get_main_queue(), ^{
                UIAlertController *error = [UIAlertController alertControllerWithTitle:@"Mã màu không hợp lệ" message:@"Hãy nhập 6 ký tự HEX." preferredStyle:UIAlertControllerStyleAlert];
                [error addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [weakSelf presentViewController:error animated:YES completion:nil];
            });
            return;
        }
        [MSGPPrefs.shared setString:[@"#" stringByAppendingString:hex.uppercaseString] forKey:kLEMWordmarkColor];
        [MSGPPrefs.shared commit];
        [weakSelf reloadCurrentCategory];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)presentLEMWordmarkColorPicker {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Màu chữ Messenger" message:@"Chỉ thay đổi chữ ở đầu danh sách chat." preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *presets = @[@[@"Mặc định theo hệ thống", @""], @[@"Xanh Messenger", @"#168AFF"], @[@"Hồng Sakura", @"#FFB7D5"], @[@"Tím pastel", @"#C4A5FF"], @[@"Vàng champagne", @"#E2C89A"], @[@"Xanh ngọc", @"#75E6D1"], @[@"Trắng bạc", @"#E6E9EF"]];
    __weak __typeof(self) weakSelf = self;
    for (NSArray *preset in presets) {
        [sheet addAction:[UIAlertAction actionWithTitle:preset[0] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            NSString *hex = preset[1];
            [MSGPPrefs.shared setString:hex.length ? hex : nil forKey:kLEMWordmarkColor];
            [MSGPPrefs.shared commit];
            [weakSelf reloadCurrentCategory];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"Nhập mã HEX…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf presentLEMWordmarkHexEditor]; });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 0, 0);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)presentLEMWordmarkEditor {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Đổi chữ Messenger"
        message:@"Nhập tên của anh, tối đa 24 ký tự. Để trống để dùng logo gốc."
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"messenger";
        field.text = [MSGPPrefs.shared stringForKey:kLEMWordmarkText];
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak UIAlertController *weakAlert = alert;
    __weak __typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Lưu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *value = [weakAlert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (value.length > 24) {
            NSUInteger end = [value rangeOfComposedCharacterSequenceAtIndex:23].location;
            value = [value substringToIndex:end];
        }
        [MSGPPrefs.shared setString:value.length ? value : nil forKey:kLEMWordmarkText];
        [MSGPPrefs.shared commit];
        [weakSelf reloadCurrentCategory];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Khôi phục chữ gốc" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [MSGPPrefs.shared setString:nil forKey:kLEMWordmarkText];
        [MSGPPrefs.shared setString:nil forKey:kLEMWordmarkColor];
        [MSGPPrefs.shared commit];
        [weakSelf reloadCurrentCategory];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

#pragma mark - Top-level menu

@interface MSGPSettingsMenuController : MSGPSettingsDetailController
@end

@implementation MSGPSettingsMenuController {
    NSString *_query;                               // live search text, empty when idle
    MSGPSearchBar *_search;                         // floats over the list, not inside it
    UIView *_hero;                                  // Liquid Glass hero card
    UILabel *_heroStatus;                           // pill inside the hero
}

// The top level IS the LEM Mod page: it starts from that category so every
// LEM action/switch handler is inherited, then -rebuild flattens its sections
// onto this screen and appends Logs + Close. No nested "LEM Mod" row.
- (instancetype)init {
    NSDictionary *lem = nil;
    for (NSDictionary *category in MSGPCategories()) {
        if ([category[kRowTitle] isEqualToString:@"LEM Mod"]) { lem = category; break; }
    }
    return [super initWithCategory:lem];
}

- (void)reloadCurrentCategory {
    [self rebuild];
    [self.tableView reloadData];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = MSGPL(@"nav.settings");
    self.navigationItem.leftBarButtonItem =
        [[MSGPBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"chevron.left"]
                                           style:UIBarButtonItemStylePlain
                                          target:self action:@selector(dismissSettings)];
    self.navigationItem.leftBarButtonItem.tintColor = MSGPTintColor();
    // The root of a full-screen modal has nothing to pop, so the system back
    // swipe does nothing here; a left-edge pan dismisses it instead.
    UIScreenEdgePanGestureRecognizer *edge = [[UIScreenEdgePanGestureRecognizer alloc]
        initWithTarget:self action:@selector(edgeSwipeBack:)];
    edge.edges = UIRectEdgeLeft;
    [self.view addGestureRecognizer:edge];

    UIEdgeInsets insets = self.tableView.contentInset;
    insets.bottom += MSGPSearchBar.reservedHeight;
    self.tableView.contentInset = insets;
    self.tableView.verticalScrollIndicatorInsets = insets;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;

    _hero = [self msgpHeroHeaderWithTitle:@"LEM Mod"
        subtitle:@"Liquid Glass • Messenger"
        icon:@"sparkles"
        pill:[NSString stringWithFormat:@"v%@ • Đang hoạt động", MSGP_VERSION]
        height:142 statusLabel:&_heroStatus];
    [self rebuild];
}

/// The bar belongs to the navigation view, not to this screen: a table
/// controller's own view is the table, where a pinned subview is content and
/// scrolls away with it. Installed once the navigation stack exists.
- (void)installSearchBar {
    if (_search) return;
    UIView *host = self.navigationController.view ?: self.view;
    __weak __typeof(self) weakSelf = self;
    _search = [MSGPSearchBar barInView:host placeholder:MSGPL(@"search.placeholder")];
    _search.onChange = ^(NSString *query) { [weakSelf searchFor:query]; };
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    _search.hidden = YES;
}

- (void)dealloc {
    [_search removeFromSuperview];
}

- (void)searchFor:(NSString *)query {
    if ([query isEqualToString:_query ?: @""]) return;
    _query = query;
    [self rebuild];
    [self.tableView reloadData];
    if (self.tableView.numberOfSections) {
        [self.tableView scrollRectToVisible:CGRectMake(0, 0, 1, 1) animated:NO];
    }
}

/// Every row of every category whose title or description carries the query,
/// each tagged with the page it came from so a tap can land there.
- (void)rebuildSearchResults {
    NSStringCompareOptions options = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
    NSMutableArray *results = [NSMutableArray array];

    for (NSDictionary *row in LEMPauseSection()[kSecRows]) {
        if ([row[kRowTitle] rangeOfString:_query options:options].location != NSNotFound ||
            [row[kRowDesc] rangeOfString:_query options:options].location != NSNotFound)
            [results addObject:row];
    }
    for (NSDictionary *category in LEMCompactCategories()) {
        NSString *name = category[kRowTitle];
        if (
            [name rangeOfString:_query options:options].location != NSNotFound) {
            [results addObject:@{
                kRowType : kTypeCategory,
                kRowTitle : name,
                kRowDesc : category[kRowDesc] ?: @"",
                kRowIcon : category[kRowIcon] ?: @"gear",
                kRowCategory : category[kRowCategory],
            }];
        }
        for (NSDictionary *section in category[kRowCategory]) {
            for (NSDictionary *row in section[kSecRows]) {
                NSString *title = row[kRowTitle];
                NSString *desc = row[kRowDesc];
                BOOL hit = (title.length &&
                            [title rangeOfString:_query options:options].location != NSNotFound) ||
                           (desc.length &&
                            [desc rangeOfString:_query options:options].location != NSNotFound);
                if (!hit) continue;
                [results addObject:row];
            }
        }
    }

    _sections = @[ MSGPSection(nil, results.count ? results
                    : @[ MSGPInfoRow(MSGPL(@"search.empty"), @"", @"magnifyingglass", nil) ]) ];
}

- (void)edgeSwipeBack:(UIScreenEdgePanGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateEnded &&
        [gesture translationInView:self.view].x > 60) {
        [self dismissSettings];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self installSearchBar];
    _search.hidden = NO;
    [self rebuild];
    [self.tableView reloadData];
}

- (void)rebuild {
    if (_query.length) {
        self.tableView.tableHeaderView = nil;
        [self rebuildSearchResults];
        return;
    }
    if (_hero) {
        BOOL paused = [MSGPPrefs.shared rawBoolForKey:@"lem.pauseAll"];
        _heroStatus.text = [NSString stringWithFormat:@"v%@ • %@",
            MSGP_VERSION, paused ? @"Tạm tắt toàn bộ" : @"Đang hoạt động"];
        if (self.tableView.tableHeaderView != _hero) self.tableView.tableHeaderView = _hero;
    }
    NSMutableArray<NSDictionary *> *sections = [NSMutableArray array];
    [sections addObject:LEMPauseSection()];
    NSMutableArray *categoryRows = [NSMutableArray array];
    for (NSDictionary *category in LEMCompactCategories()) {
        [categoryRows addObject:@{
            kRowType : kTypeCategory,
            kRowTitle : category[kRowTitle],
            kRowDesc : category[kRowDesc],
            kRowIcon : category[kRowIcon],
            kRowCategory : category[kRowCategory],
        }];
    }
    [sections addObject:MSGPSection(nil, categoryRows)];
    _sections = sections;
}

- (void)dismissSettings {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = _sections[indexPath.section][kSecRows][indexPath.row];

    if ([row[kRowType] isEqualToString:kTypeCategory]) {
        [self.navigationController pushViewController:
            [[MSGPSettingsDetailController alloc] initWithCategory:row] animated:YES];
        return;
    }
    if ([row[kRowKey] isEqualToString:kActionSuspend]) {
        [self suspendApp];
        return;
    }
    NSString *link = row[kRowLink];
    if (link.length) {
        NSURL *url = [NSURL URLWithString:link];
        if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        return;
    }
    // LEM Mod rows live here now, so their actions run through the inherited
    // detail handler against this same screen.
    [super tableView:tableView didSelectRowAtIndexPath:indexPath];
}

/// Force-closes Messenger: suspends it to the background (so it animates away
/// like a normal home-button exit), then terminates the process. Reopening gives
/// a clean, fresh launch that applies any options which only take effect at start.
- (void)suspendApp {
    UIApplication *app = UIApplication.sharedApplication;
    if ([app respondsToSelector:@selector(suspend)]) {
        [app performSelector:@selector(suspend)];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ exit(0); });
}

@end

#pragma mark - Public entry

@implementation MSGPSettingsController

+ (void)presentFromViewController:(UIViewController *)viewController {
    UIViewController *host = viewController ?: [MSGPSheetPresenter topViewController];
    while (host.presentedViewController) host = host.presentedViewController;
    if (!host) return;

    MSGPSettingsMenuController *menu = [[MSGPSettingsMenuController alloc] init];
    UINavigationController *navigation =
        [[UINavigationController alloc] initWithRootViewController:menu];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    navigation.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    // Paint the container black up front so the panel slides in already-dark.
    navigation.view.backgroundColor = MSGPPanelColor();
    [host presentViewController:navigation animated:YES completion:nil];
}

@end
