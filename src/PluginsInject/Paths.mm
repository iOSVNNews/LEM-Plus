// Containers: create one on demand, give a stand-in the directories a real one
// is born with, and answer what this process's signature actually grants.

#import <objc/runtime.h>

#import "Header.h"

// The process's OWN code-signing entitlements, read from the running binary.
// LSBundleProxy (a LaunchServices lookup) comes back empty in a push-woken
// notification extension, so the extension could not find the signer app group
// the main app resolved; the signature always carries it. SecTask is declared
// here because iOS ships the Security framework but not SecTask.h.
extern "C" {
	typedef struct __SecTask *MSGPSecTaskRef;
	MSGPSecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
	CFTypeRef SecTaskCopyValueForEntitlement(MSGPSecTaskRef task, CFStringRef entitlement,
	                                         CFErrorRef *error);
}

static NSDictionary *msgpProcessEntitlements(void);

static NSDictionary *msgpSelfEntitlements(void) {
	MSGPSecTaskRef task = SecTaskCreateFromSelf(NULL);
	if (!task) {
		return nil;
	}
	NSMutableDictionary *entitlements = [NSMutableDictionary dictionary];
	for (NSString *key in @[@"com.apple.security.application-groups", @"keychain-access-groups"]) {
		CFTypeRef value = SecTaskCopyValueForEntitlement(task, (__bridge CFStringRef)key, NULL);
		if (value) {
			entitlements[key] = (__bridge_transfer id)value;
		}
	}
	CFRelease(task);
	return entitlements.count ? entitlements : nil;
}

// A Meta-owned app group can never belong to a third-party signer, so one in
// the live entitlements means the original entitlements are intact.
static BOOL msgpIsMetaOwnedAppGroup(NSString *group) {
	return [group hasPrefix:@"group.com.facebook."] ||
	       [group hasPrefix:@"group.com.metaplatforms."];
}

BOOL createDirectoryIfNotExists(NSString *path) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	if ([fileManager fileExistsAtPath:path]) {
		return YES;
	}

	NSError *error = nil;
	[fileManager createDirectoryAtPath:path
	       withIntermediateDirectories:YES
	                        attributes:nil
	                             error:&error];

	if (error) {
		PILog(@"failed to create directory at path (%@): %@", path, error);
		return NO;
	}

	PILog(@"created directory at path: %@", path);
	return YES;
}

// A once-guard that holds across separate copies of this code in one process:
// the extension can end up with two images of the bridge dylib, each with its
// own statics, and exchanging the same method pair twice puts the originals
// back, silently turning the redirects off.
BOOL msgpClaimProcessOnce(const char *name) {
	if (objc_getClass(name)) {
		return NO;
	}
	Class claimed = objc_allocateClassPair([NSObject class], name, 0);
	if (!claimed) {
		return NO;
	}
	objc_registerClassPair(claimed);
	return YES;
}

// True in an app extension (the appex's Info.plist carries NSExtension). The
// bridge uses this to stay inert in the main app, where the full tweak already
// installs every one of these redirects.
BOOL msgpIsAppExtensionProcess(void) {
	static BOOL isExtension = NO;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		isExtension = NSBundle.mainBundle.infoDictionary[@"NSExtension"] != nil;
	});
	return isExtension;
}

// Library/Preferences: NSUserDefaults writes a suite beneath it and does not
// create it, so the suite reads back empty and loses every write.
// Library/Caches: a real group container has it, and code writing a temporary
// file there does not create it first.
BOOL prepareGroupContainer(NSURL *container) {
	if (!container) {
		return NO;
	}
	if (!createDirectoryIfNotExists(container.path)) {
		return NO;
	}

	NSURL *library = [container URLByAppendingPathComponent:@"Library" isDirectory:YES];
	BOOL ready = createDirectoryIfNotExists(
	    [library URLByAppendingPathComponent:@"Caches" isDirectory:YES].path);
	ready &= createDirectoryIfNotExists(
	    [library URLByAppendingPathComponent:@"Preferences" isDirectory:YES].path);
	return ready;
}

BOOL prepareDefaultsContainer(NSURL *container) {
	if (!container) {
		return NO;
	}

	NSURL *preferences = [[container URLByAppendingPathComponent:@"Library" isDirectory:YES]
	    URLByAppendingPathComponent:@"Preferences" isDirectory:YES];
	return createDirectoryIfNotExists(preferences.path);
}

// Resolved on demand and cached only on success: a dispatch_once would pin an
// early failure, sending every later call to the private Documents fallback.
NSURL *getAppGroupPathIfExists() {
	static NSURL *cachedAppGroupPath = nil;
	static NSObject *resolutionLock = nil;
	static dispatch_once_t lockOnceToken;
	dispatch_once(&lockOnceToken, ^{
		resolutionLock = [NSObject new];
	});

	@synchronized (resolutionLock) {
		if (cachedAppGroupPath) {
			return cachedAppGroupPath;
		}

		// Falls back to the signature, so the list is available in the extension.
		NSDictionary *entitlements = msgpProcessEntitlements();
		if (![entitlements isKindOfClass:[NSDictionary class]]) {
			PILog(@"failed to retrieve entitlements");
			return nil;
		}

		NSArray *appGroups = entitlements[@"com.apple.security.application-groups"];
		if (![appGroups isKindOfClass:[NSArray class]] || appGroups.count == 0) {
			PILog(@"no app groups configured in entitlements");
			return nil;
		}

		// The choice must be deterministic, not "the first one": the app and the
		// notification extension resolve this independently and every redirected
		// container hangs off whatever is returned here, so two processes picking
		// different groups write the session where the other never looks. Nothing
		// promises the entitlement array arrives in the same order in both, so
		// filter, sort locale-independently, then take the first that resolves.
		NSMutableArray<NSString *> *candidates = [NSMutableArray array];
		for (id group in appGroups) {
			if (![group isKindOfClass:[NSString class]]) {
				continue;
			}
			if (msgpIsMetaOwnedAppGroup((NSString *)group)) {
				PILog(@"skipping Meta-owned app group: %@", group);
				continue;
			}
			[candidates addObject:(NSString *)group];
		}

		if (candidates.count == 0) {
			PILog(@"no third-party app group in entitlements - nothing to redirect to");
			return nil;
		}

		[candidates sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
			return [a compare:b options:NSLiteralSearch];
		}];

		// groupContainerURLs worked in the main app but is empty in the extension.
		// The native -containerURLForSecurityApplicationGroupIdentifier: is the
		// fallback: it resolves a container the process genuinely holds, and our
		// redirect leaves a held group alone (msgpShouldLeaveAppGroupAlone), so
		// the call returns the real OS container instead of recursing. Without it
		// the extension missed the signer container the main app uses, sending its
		// session read, dedup and trace to a private directory - the duplicate.
		LSBundleProxy *bundleProxy = [objc_getClass("LSBundleProxy") bundleProxyForCurrentProcess];
		NSDictionary *appGroupsPaths =
		    [bundleProxy.groupContainerURLs isKindOfClass:[NSDictionary class]]
		        ? bundleProxy.groupContainerURLs : nil;

		for (NSString *appGroupName in candidates) {
			NSURL *ourAppGroupURL = appGroupsPaths[appGroupName];
			if (!ourAppGroupURL) {
				ourAppGroupURL = [NSFileManager.defaultManager
				    containerURLForSecurityApplicationGroupIdentifier:appGroupName];
			}
			if (!ourAppGroupURL) {
				PILog(@"no path found for app group '%@' - trying the next", appGroupName);
				continue;
			}
			cachedAppGroupPath = ourAppGroupURL;
			PILog(@"app group '%@' -> %@", appGroupName, cachedAppGroupPath.path);
			break;
		}

		if (!cachedAppGroupPath) {
			PILog(@"none of the %lu app group candidates resolved to a container URL",
			      (unsigned long)candidates.count);
		}
		return cachedAppGroupPath;
	}
}

#pragma mark - What this signature actually grants

// Everything below answers one question: is the entitlement Messenger is
// asking about one this process really holds? On a re-signed build the answer
// is always no, so every lookup naming a Meta-owned group must be rewritten.
// Where the original entitlements are intact the answer is yes and rewriting
// is destructive: the app is sent to a container the notification extension
// (which carries no tweak there) never reads, so the session it needs is
// written to the wrong place and notifications go generic.
//
// getAppGroupPathIfExists cannot be the test: it deliberately skips
// Meta-owned groups, so on an original-entitlements install it returns nil
// and the caller falls through to the Documents fallback, the worst outcome.

// Cached only on success: LSBundleProxy is not always usable at the moment of
// the first call in a push-woken extension, and caching that miss would answer
// "holds nothing" for the life of the process, turning every redirect back on.
static NSDictionary *msgpProcessEntitlements(void) {
	static NSDictionary *cached = nil;
	static NSObject *lock = nil;
	static dispatch_once_t lockOnceToken;
	dispatch_once(&lockOnceToken, ^{
		lock = [NSObject new];
	});

	@synchronized (lock) {
		if (cached) {
			return cached;
		}
		LSBundleProxy *proxy = [objc_getClass("LSBundleProxy") bundleProxyForCurrentProcess];
		NSDictionary *entitlements = proxy.entitlements;
		if ([entitlements isKindOfClass:[NSDictionary class]] && entitlements.count > 0) {
			cached = entitlements;
		} else {
			// LSBundleProxy answered nothing (a notification extension): read our
			// own signature instead.
			cached = msgpSelfEntitlements();
		}
		return cached;
	}
}

// An app group is held or it is not: the entitlement is a plain list of ids
// with no wildcard form.
BOOL msgpProcessHoldsAppGroup(NSString *group) {
	if (![group isKindOfClass:[NSString class]] || group.length == 0) {
		return NO;
	}

	NSArray *granted = msgpProcessEntitlements()[@"com.apple.security.application-groups"];
	if (![granted isKindOfClass:[NSArray class]]) {
		return NO;
	}

	for (id candidate in granted) {
		if ([candidate isKindOfClass:[NSString class]] &&
		    [(NSString *)candidate isEqualToString:group]) {
			return YES;
		}
	}
	return NO;
}

// Keychain groups have a wildcard form: a development profile grants
// "<TeamID>.*", covering every group with that prefix, which is how a merged
// entitlement makes Meta's own groups reachable. An exact match is not enough;
// pinning such a group elsewhere breaks a query that would have worked.
BOOL msgpProcessHoldsKeychainGroup(NSString *group) {
	if (![group isKindOfClass:[NSString class]] || group.length == 0) {
		return NO;
	}

	NSArray *granted = msgpProcessEntitlements()[@"keychain-access-groups"];
	if (![granted isKindOfClass:[NSArray class]]) {
		return NO;
	}

	for (id candidate in granted) {
		if (![candidate isKindOfClass:[NSString class]]) {
			continue;
		}
		NSString *entry = (NSString *)candidate;
		if ([entry isEqualToString:group] || [entry isEqualToString:@"*"]) {
			return YES;
		}
		if ([entry hasSuffix:@".*"]) {
			NSString *prefix = [entry substringToIndex:entry.length - 1];  // keep the dot
			if ([group hasPrefix:prefix]) {
				return YES;
			}
		}
	}
	return NO;
}

// True when this process runs on Messenger's own entitlements rather than a
// signer's. Any Meta-owned app group is the marker, since no third-party
// signature can carry one; testing for the set rather than one id means a
// renamed or added group cannot quietly disable the gate. A coarse check in
// front of the per-group ones, so such a process is never redirected over
// some other group it also holds.
BOOL msgpProcessHasOriginalEntitlements(void) {
	static BOOL original = NO;
	static BOOL settled = NO;
	static NSObject *lock = nil;
	static dispatch_once_t lockOnceToken;
	dispatch_once(&lockOnceToken, ^{
		lock = [NSObject new];
	});

	@synchronized (lock) {
		if (settled) {
			return original;
		}
		NSDictionary *entitlements = msgpProcessEntitlements();
		if (!entitlements) {
			return NO;  // unreadable for now; ask again rather than settle on a miss
		}

		NSArray *granted = entitlements[@"com.apple.security.application-groups"];
		if ([granted isKindOfClass:[NSArray class]]) {
			for (id candidate in granted) {
				if ([candidate isKindOfClass:[NSString class]] &&
				    msgpIsMetaOwnedAppGroup((NSString *)candidate)) {
					original = YES;
					break;
				}
			}
		}
		settled = YES;
		PILog(@"entitlements are %@", original ? @"Messenger's own (no redirects needed)"
		                                      : @"a signer's (redirects active)");
		return original;
	}
}

// The one call the redirects ask: leave this group's container alone?
BOOL msgpShouldLeaveAppGroupAlone(NSString *group) {
	return msgpProcessHasOriginalEntitlements() || msgpProcessHoldsAppGroup(group);
}

// C-linkage wrapper for plain ObjC callers (call diagnostics in LEMHushPort).
extern "C" BOOL LEMProcessHasEntitlement(NSString *key);
extern "C" NSString *LEMProcessEntitlementString(NSString *key);
extern "C" BOOL LEMProcessHasOriginalEntitlements(void);

// Whether this process's signature carries the entitlement at all.
BOOL msgpProcessHasEntitlement(NSString *key) {
	MSGPSecTaskRef task = SecTaskCreateFromSelf(NULL);
	if (!task) {
		return NO;
	}
	CFTypeRef value = SecTaskCopyValueForEntitlement(task, (__bridge CFStringRef)key, NULL);
	CFRelease(task);
	BOOL held = value && !CFEqual(value, kCFBooleanFalse);
	if (value) {
		CFRelease(value);
	}
	return held;
}

extern "C" BOOL LEMProcessHasEntitlement(NSString *key) {
	return msgpProcessHasEntitlement(key);
}


// String entitlement value (e.g. aps-environment development vs production):
// presence alone does not prove a production push/VoIP-capable signature.
extern "C" NSString *LEMProcessEntitlementString(NSString *key) {
	MSGPSecTaskRef task = SecTaskCreateFromSelf(NULL);
	if (!task) return nil;
	CFTypeRef value = SecTaskCopyValueForEntitlement(task, (__bridge CFStringRef)key, NULL);
	CFRelease(task);
	NSString *result = nil;
	if (value && CFGetTypeID(value) == CFStringGetTypeID())
		result = [(__bridge NSString *)value copy];
	if (value) CFRelease(value);
	return result;
}

extern "C" BOOL LEMProcessHasOriginalEntitlements(void) {
	return msgpProcessHasOriginalEntitlements();
}
