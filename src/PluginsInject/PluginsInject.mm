// Constructor: install the SecItem* rebinds and warm what they consult.

#import <objc/runtime.h>

#import "Header.h"

NSString *bundleId;

// For when the keychain cannot answer, above all a locked device: iOS places an
// item with no explicit group in the first keychain-access-groups entry.
NSString *msgpAccessGroupFromEntitlements(void) {
	LSBundleProxy *bundleProxy = [objc_getClass("LSBundleProxy") bundleProxyForCurrentProcess];
	NSDictionary *entitlements = bundleProxy.entitlements;
	if (![entitlements isKindOfClass:NSDictionary.class]) {
		return nil;
	}

	id groups = entitlements[@"keychain-access-groups"];
	if ([groups isKindOfClass:NSArray.class]) {
		for (id group in (NSArray *)groups) {
			if (![group isKindOfClass:NSString.class] || ((NSString *)group).length == 0) {
				continue;
			}
			if ([(NSString *)group hasPrefix:@"com.apple."]) {
				continue;
			}
			// A wildcard ("<TeamID>.*") is not an access group: pinned to a
			// query it matches nothing, so writes land away from the reads and
			// the account signs out. iOS resolves it to the identifier below.
			if ([(NSString *)group containsString:@"*"]) {
				continue;
			}
			return (NSString *)group;
		}
	}

	id identifier = entitlements[@"application-identifier"];
	if ([identifier isKindOfClass:NSString.class] && ((NSString *)identifier).length > 0) {
		return (NSString *)identifier;
	}
	return nil;
}

__attribute__((constructor)) static void PluginsInjectInit() { if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.facebook.Messenger"]) return; /* app-only: never run in appex/widget */

	// Two load commands can be added independently: this runs twice per process.
	if (!msgpClaimProcessOnce("MSGPPluginsInjectInstalled")) {
		return;
	}

#if MSGP_NOTIFY_BRIDGE
	// Extensions only: the main binary gets all of this from the full tweak.
	if (!msgpIsAppExtensionProcess()) {
		return;
	}
#endif

	bundleId = [[NSBundle mainBundle] bundleIdentifier];

	// Settled before the rebinds: its XPC round trip to lsd must not start
	// inside a keychain call, and it decides whether this layer acts at all.
	__attribute__((unused)) BOOL original = msgpProcessHasOriginalEntitlements();

	// First: the probe needs the original SecItem* functions to exist.
	rebindSecFuncs();

	__attribute__((unused)) NSString *group = msgpResolvedAccessGroup();
	PILog(@"access group at launch: %@", group ?: @"(unresolved, will retry)");
}
