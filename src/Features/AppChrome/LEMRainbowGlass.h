// LEM Rainbow Glass: ONE shared rim engine for every Liquid Glass surface.
// Implementation lives in LEMRainbowGlass.m (single translation unit) so the
// surface registry, associated-object keys and animation clock are shared by
// chat bubbles, composer, header pills, menus, banner, AI search bar and
// tab bar. The old header-only version gave each .m file its own static
// keys/registry, so surfaces could keep different colours/phases.
#pragma once
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#ifdef __cplusplus
extern "C" {
#endif

CGFloat LEMRainbowValue(NSString *key);
NSArray<UIColor *> *LEMRainbowPaletteColors(void);
NSString *LEMRainbowSignature(void);
CGFloat LEMRainbowRimWidth(void);
CGFloat LEMRainbowRimOpacity(void);
NSArray *LEMRainbowColors(NSUInteger phase);
// Draw/refresh the rim on a glass view (full bounds) and register it for
// instant re-sync on any border-colour/settings change.
void LEMRainbowApply(UIView *glass, CGFloat radius);
// Same, for a capsule rect inside the host (AI search bar).
void LEMRainbowApplyRect(UIView *glass, CGRect rect, CGFloat radius);
void LEMRainbowRemove(UIView *glass);
// Force every registered surface to redraw with the current palette/phase.
void LEMRainbowSyncAll(void);
#ifdef __cplusplus
}
#endif
