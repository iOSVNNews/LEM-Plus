#import "MSGPSearchBar.h"

#import "MSGPResources.h"

#import <objc/message.h>
#import <objc/runtime.h>

static const CGFloat kBarHeight = 52.0;
static const CGFloat kBarInset = 16.0;
static const CGFloat kBarGap = 10.0;

/// Real glass where the OS has it. Below iOS 26 the capsule is painted instead,
/// because a blur that only approximates the material reads as a mistake.
static UIVisualEffect *MSGPSearchGlass(void) {
    Class glass = NSClassFromString(@"UIGlassEffect");
    if (!glass) return nil;
    SEL withStyle = @selector(effectWithStyle:);
    UIVisualEffect *effect =
        [glass respondsToSelector:withStyle]
            ? ((id (*)(Class, SEL, NSInteger))objc_msgSend)(glass, withStyle, 0)
            : [[glass alloc] init];
    if (![effect isKindOfClass:UIVisualEffect.class]) return nil;
    if ([effect respondsToSelector:@selector(setTintColor:)]) {
        ((void (*)(id, SEL, id))objc_msgSend)(effect, @selector(setTintColor:),
            [UIColor colorWithRed:0.20 green:0.50 blue:1.0 alpha:0.12]);
    }
    if ([effect respondsToSelector:@selector(setInteractive:)]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, @selector(setInteractive:), YES);
    }
    return effect;
}

@implementation MSGPSearchBar {
    UITextField *_field;
}

+ (CGFloat)reservedHeight { return kBarHeight + kBarGap * 2; }

+ (instancetype)barInView:(UIView *)host placeholder:(NSString *)placeholder {
    MSGPSearchBar *bar = [[self alloc] initWithFrame:CGRectZero];
    [bar buildWithPlaceholder:placeholder];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [host addSubview:bar];

    // The keyboard guide carries the bar up with the keyboard and parks it on
    // the safe area when there is none, so no notification bookkeeping is needed.
    [NSLayoutConstraint activateConstraints:@[
        [bar.leadingAnchor constraintEqualToAnchor:host.leadingAnchor constant:kBarInset],
        [bar.trailingAnchor constraintEqualToAnchor:host.trailingAnchor constant:-kBarInset],
        [bar.heightAnchor constraintEqualToConstant:kBarHeight],
        [bar.bottomAnchor constraintEqualToAnchor:host.keyboardLayoutGuide.topAnchor
                                         constant:-kBarGap],
    ]];
    return bar;
}

- (void)buildWithPlaceholder:(NSString *)placeholder {
    self.layer.cornerRadius = kBarHeight / 2.0;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.clipsToBounds = NO;
    self.layer.shadowColor = UIColor.blackColor.CGColor;
    self.layer.shadowOpacity = 0.35;
    self.layer.shadowRadius = 18;
    self.layer.shadowOffset = CGSizeMake(0, 6);

    UIVisualEffect *glass = MSGPSearchGlass();
    UIView *content = self;
    if (glass) {
        UIVisualEffectView *effectView = [[UIVisualEffectView alloc] initWithEffect:glass];
        effectView.layer.cornerRadius = kBarHeight / 2.0;
        effectView.layer.cornerCurve = kCACornerCurveContinuous;
        effectView.clipsToBounds = YES;
        effectView.layer.borderWidth = 0.5;
        effectView.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.22].CGColor;
        effectView.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:effectView];
        [NSLayoutConstraint activateConstraints:@[
            [effectView.topAnchor constraintEqualToAnchor:self.topAnchor],
            [effectView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [effectView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [effectView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        ]];
        content = effectView.contentView;
    } else {
        self.backgroundColor = MSGPCardColor();
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
        self.clipsToBounds = YES;
    }

    UIImageView *icon = [[UIImageView alloc]
        initWithImage:[UIImage msgp_symbolNamed:@"magnifyingglass" size:16]];
    icon.tintColor = MSGPIconColor();
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:icon];

    _field = [[UITextField alloc] init];
    _field.font = MSGPFont(16, UIFontWeightRegular);
    _field.textColor = UIColor.whiteColor;
    _field.tintColor = MSGPTintColor();
    _field.clearButtonMode = UITextFieldViewModeWhileEditing;
    _field.returnKeyType = UIReturnKeySearch;
    _field.autocorrectionType = UITextAutocorrectionTypeNo;
    _field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _field.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:placeholder ?: @""
            attributes:@{ NSForegroundColorAttributeName : MSGPIconColor(),
                          NSFontAttributeName : MSGPFont(16, UIFontWeightRegular) }];
    _field.translatesAutoresizingMaskIntoConstraints = NO;
    [_field addTarget:self action:@selector(editingChanged)
     forControlEvents:UIControlEventEditingChanged | UIControlEventEditingDidEnd];
    [content addSubview:_field];

    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:18],
        [icon.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:18],
        [icon.heightAnchor constraintEqualToConstant:18],
        [_field.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:10],
        [_field.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16],
        [_field.topAnchor constraintEqualToAnchor:content.topAnchor],
        [_field.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
    ]];
}

- (void)editingChanged {
    if (!self.onChange) return;
    NSString *query = [_field.text
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    self.onChange(query ?: @"");
}

@end
