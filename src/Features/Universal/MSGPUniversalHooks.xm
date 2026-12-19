// Universal: the toggles that take one of Meta's own surfaces out of the way,
// wherever in the app it sits.
//
// Meta AI is a floating button, not a tab, owned by a Swift class in
// LightSpeedCore that Messenger dlopens after launch, so the installer runs
// again on each image load until the class is there.

#import "MSGPlus.h"
#import "MSGPPrefs.h"
#import "MSGPHeaders.h"
#import "MSGPResources.h"
#import "MSGPSettingsController.h"
#import "MSGPTrace.h"

#import <objc/runtime.h>

#pragma mark - Menu entry row

/// Our own "Messenger Plus" row for Messenger's menu: a card styled like the
/// menu's native rows that opens the tweak's settings. Messenger builds its rows
/// from immutable models with no constructor, so this is an owned view placed in
/// the menu rather than an injected table row.
@interface MSGPMenuPlusRow : UIControl
@end

@implementation MSGPMenuPlusRow

- (instancetype)init {
    if ((self = [super init])) {
        self.backgroundColor = [UIColor colorWithRed:0.145 green:0.153 blue:0.157 alpha:1.0];
        self.layer.cornerRadius = 10.0;
        [self addTarget:self action:@selector(open)
       forControlEvents:UIControlEventTouchUpInside];

        UIImageView *icon = [[UIImageView alloc]
            initWithImage:[[UIImage imageNamed:@"logo"
                                     inBundle:NSBundle.msgp_resourceBundle
                compatibleWithTraitCollection:nil]
                imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal]];
        icon.contentMode = UIViewContentModeScaleAspectFit;
        icon.translatesAutoresizingMaskIntoConstraints = NO;
        icon.userInteractionEnabled = NO;
        [self addSubview:icon];

        UILabel *label = [[UILabel alloc] init];
        label.text = @"LEM Plus";
        label.textColor = UIColor.whiteColor;
        label.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightRegular];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.userInteractionEnabled = NO;
        [self addSubview:label];

        UIImageView *chevron = [[UIImageView alloc]
            initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
        chevron.tintColor = [UIColor colorWithWhite:1.0 alpha:0.3];
        chevron.contentMode = UIViewContentModeScaleAspectFit;
        chevron.translatesAutoresizingMaskIntoConstraints = NO;
        chevron.userInteractionEnabled = NO;
        [self addSubview:chevron];

        [NSLayoutConstraint activateConstraints:@[
            [icon.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:18],
            [icon.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [icon.widthAnchor constraintEqualToConstant:22],
            [icon.heightAnchor constraintEqualToConstant:22],
            [label.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:16],
            [label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [chevron.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16],
            [chevron.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
    }
    return self;
}

- (void)open {
    [MSGPSettingsController presentFromViewController:nil];
}

@end

/// First descendant of this class.
static UIView *MSGPFirstDescendantOfClass(UIView *root, Class wanted) {
    for (UIView *child in root.subviews) {
        if ([child isKindOfClass:wanted]) return child;
        UIView *found = MSGPFirstDescendantOfClass(child, wanted);
        if (found) return found;
    }
    return nil;
}

/// Every descendant's text, joined.
static NSString *MSGPDescendantText(UIView *root) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        [queue addObjectsFromArray:view.subviews];

        if ([view respondsToSelector:@selector(text)]) {
            NSString *text = [(UILabel *)view text];
            if (text.length) [parts addObject:text];
        }
    }
    return [parts componentsJoinedByString:@" "];
}

/// YES if any view in the tree carries this accessibility identifier.
static BOOL MSGPTreeHasA11yID(UIView *root, NSString *identifier) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([view.accessibilityIdentifier isEqualToString:identifier]) return YES;
        [queue addObjectsFromArray:view.subviews];
    }
    return NO;
}

/// Takes Messenger's own "Open in external browser" setting out of the Photos &
/// media screen while our links toggle owns that behaviour, so the two controls
/// never disagree. The whole section goes: its header is the nearest one above
/// the row, and since it is the last section the reclaimed space collapses to the
/// bottom with no gap, the same move as the cross-promotion section below.
static void MSGPHideNativeLinksSection(UITableView *table) {
    if (!MSGPEnabled(MSGPKeyLinksInSafari)) return;
    Class header = objc_getClass("MSGListSectionHeaderView");
    if (!header) return;

    UITableViewCell *row = nil;
    for (UITableViewCell *cell in table.visibleCells) {
        if (MSGPTreeHasA11yID(cell, @"settings-open-in-external-browser")) {
            row = cell;
            break;
        }
    }
    if (!row) return;

    CGFloat rowTop = CGRectGetMinY(row.frame);
    CGFloat headerTop = -CGFLOAT_MAX;
    for (UITableViewCell *cell in table.visibleCells) {
        CGFloat top = CGRectGetMinY(cell.frame);
        if (top < rowTop && top > headerTop && MSGPFirstDescendantOfClass(cell, header)) {
            headerTop = top;   // the nearest header above the row
        }
    }
    CGFloat sectionTop = (headerTop > -CGFLOAT_MAX) ? headerTop : rowTop;
    for (UITableViewCell *cell in table.visibleCells) {
        if (CGRectGetMinY(cell.frame) >= sectionTop) cell.hidden = YES;
    }
}

/// Takes the cross-promotion section out of the menu. It is built as ordinary
/// rows, not a real section (the heading is itself a cell), so the heading is
/// found by its text and everything below it hidden; being the last section,
/// that leaves no gap. By text because the item keys carry the same English
/// words ("msg_community_list_Facebook Reels"), so neither is more robust.
static void MSGPHideAlsoFromMeta(UITableView *table) {
    BOOL hide = MSGPEnabled(MSGPKeyHideAlsoFromMeta);
    Class header = objc_getClass("MSGListSectionHeaderView");
    if (!header) return;

    CGFloat sectionTop = CGFLOAT_MAX;
    if (hide) {
        for (UITableViewCell *cell in table.visibleCells) {
            UIView *heading = MSGPFirstDescendantOfClass(cell, header);
            if (!heading) continue;
            if ([MSGPDescendantText(heading) containsString:@"Also from Meta"]) {
                sectionTop = MIN(sectionTop, CGRectGetMinY(cell.frame));
            }
        }
    }

    // Every cell answered for on every pass: a reused one never keeps another
    // row's hidden flag, and the toggle brings the section straight back.
    for (UITableViewCell *cell in table.visibleCells) {
        cell.hidden = (CGRectGetMinY(cell.frame) >= sectionTop);
    }
}

/// The vertical span of the menu's "Also from Meta" section in the table's own
/// coordinates, or NO when this is not the menu (only it carries that section).
static BOOL MSGPAlsoFromMetaSpan(UITableView *table, CGFloat *top, CGFloat *bottom) {
    Class header = objc_getClass("MSGListSectionHeaderView");
    if (!header) return NO;

    CGFloat sectionTop = CGFLOAT_MAX;
    for (UITableViewCell *cell in table.visibleCells) {
        UIView *heading = MSGPFirstDescendantOfClass(cell, header);
        if (heading && [MSGPDescendantText(heading) containsString:@"Also from Meta"]) {
            sectionTop = MIN(sectionTop, CGRectGetMinY(cell.frame));
        }
    }
    if (sectionTop == CGFLOAT_MAX) return NO;

    CGFloat sectionBottom = sectionTop;   // last section: bottom is its lowest cell
    for (UITableViewCell *cell in table.visibleCells) {
        if (CGRectGetMinY(cell.frame) >= sectionTop) {
            sectionBottom = MAX(sectionBottom, CGRectGetMaxY(cell.frame));
        }
    }
    *top = sectionTop;
    *bottom = sectionBottom;
    return YES;
}

/// Drops our Messenger Plus row into the menu: in the reclaimed space when the
/// cross-promotion section is hidden, just below it when it is shown, both at
/// the foot of the menu, since that section is last, so neither one collides.
static void MSGPPlaceMenuPlusRow(UITableView *table) {
    CGFloat top = 0, bottom = 0;
    if (!MSGPAlsoFromMetaSpan(table, &top, &bottom)) return;

    MSGPMenuPlusRow *row = (MSGPMenuPlusRow *)[table viewWithTag:MSGPMenuPlusRowTag];
    if (![row isKindOfClass:MSGPMenuPlusRow.class]) {
        row = [[MSGPMenuPlusRow alloc] init];
        row.tag = MSGPMenuPlusRowTag;
        [table addSubview:row];
    }

    // A 16pt gap above, like the spacing between the menu's own cards. When the
    // cross-promotion section is hidden its header carried that gap as padding,
    // so anchor on the last real card above it instead of the header's own top.
    CGFloat anchorBottom;
    if (MSGPEnabled(MSGPKeyHideAlsoFromMeta)) {
        anchorBottom = -CGFLOAT_MAX;
        for (UITableViewCell *cell in table.visibleCells) {
            if (CGRectGetMaxY(cell.frame) <= top) {
                anchorBottom = MAX(anchorBottom, CGRectGetMaxY(cell.frame));
            }
        }
        if (anchorBottom == -CGFLOAT_MAX) anchorBottom = top;   // nothing above it
    } else {
        anchorBottom = bottom;
    }
    CGFloat y = anchorBottom + 16.0;
    row.frame = CGRectMake(16.0, y, table.bounds.size.width - 32.0, 52.0);
    [table bringSubviewToFront:row];

    // Let the table scroll far enough to reveal the row when it sits past content.
    CGFloat overflow = CGRectGetMaxY(row.frame) + 16.0 - table.contentSize.height;
    CGFloat want = overflow > 0 ? overflow : 0;
    if (fabs(table.contentInset.bottom - want) > 0.5) {
        UIEdgeInsets inset = table.contentInset;
        inset.bottom = want;
        table.contentInset = inset;
    }
}

%group MSGPUniversal

%hook _TtC12MSGMetaAIFAB12MSGMetaAIFAB

- (void)didMoveToWindow {
    %orig;
    if (MSGPEnabled(MSGPKeyHideMetaAI)) self.hidden = YES;
}

- (void)layoutSubviews {
    %orig;
    // Shown again as the list scrolls, so hiding once does not hold; reading
    // the preference here is what lets the toggle work with no restart.
    if (MSGPEnabled(MSGPKeyHideMetaAI)) self.hidden = YES;
}

%end

%hook MSGContentSizeIgnoringTableView

- (void)layoutSubviews {
    %orig;
    MSGP_GUARD(@"universal", MSGPHideAlsoFromMeta(self); MSGPHideNativeLinksSection(self);
               MSGPPlaceMenuPlusRow(self));
}

%end

%end // MSGPUniversal

void MSGPInitUniversalHooks(void) {
    if (objc_getClass("_TtC12MSGMetaAIFAB12MSGMetaAIFAB") &&
        objc_getClass("MSGContentSizeIgnoringTableView")) {
        MSGP_ONCE(gUniversal) {
            %init(MSGPUniversal);
            MSGPDiag(@"universal", @"Meta AI and cross-promotion hooks installed");
        }
    }
}
