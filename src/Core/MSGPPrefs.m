// Preference store implementation. Registers default values at launch and posts
// a change notification on commit.

#import "MSGPPrefs.h"
#import "LEMStartupGuard.h"

static NSString *const kSuiteName = @"com.shajon.msgplus";

@implementation MSGPPrefs {
    NSUserDefaults *_defaults;
}

+ (MSGPPrefs *)shared {
    static MSGPPrefs *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[self alloc] init]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        _defaults = [[NSUserDefaults alloc] initWithSuiteName:kSuiteName];
        // Ask-before-call was removed; clear any value left by older builds
        // so it cannot reappear through settings backup/restore.
        [_defaults removeObjectForKey:@"lem.hush.confirmCall"];
        [_defaults registerDefaults:[self.class defaultValues]];
    }
    return self;
}

+ (NSDictionary<NSString *, id> *)defaultValues {
    return @{
        @"lem.chat.nativeGlass" : @YES,
        @"lem.instant.hide" : @NO,
        @"lem.glass.pure" : @NO,
        @"lem.rainbow.enabled" : @YES,
        @"lem.rainbow.full" : @NO,
        @"lem.rainbow.neon" : @NO,
        @"lem.rainbow.search" : @YES,
        @"lem.rainbow.banner" : @YES,
        @"lem.rainbow.bannerGlass" : @YES,
        @"lem.rainbow.speed" : @0.40,
        @"lem.rainbow.intensity" : @0.55,
        @"lem.rainbow.transparency" : @0.85,
        @"lem.rainbow.preset" : @"rainbow",
        @"lem.rainbow.custom" : @"",
        @"lem.glass.chatHeader" : @YES,
        @"lem.glass.titleClarity" : @0.88,
        @"lem.glass.callsClarity" : @0.88,
        @"lem.glass.headerEdge" : @0.18,
        @"lem.glass.bubbleFill" : @0.56,
        @"lem.glass.inputFill" : @0.12,
        @"lem.glass.edge" : @0.0,
        @"lem.debug.multiple" : @NO,
        @"lem.debug.inChat" : @NO,
        @"lem.privacy.chatGesture" : @NO,
        @"lem.privacy.snapshot" : @NO,
        @"lem.privacy.notificationPreview" : @NO,
        @"lem.autoreply.enabled" : @NO,
        @"lem.autoreply.text" : @"",
        @"lem.autoreply.delay" : @0,
        @"lem.autoreply.cooldown" : @300,
        @"lem.autoreply.rules" : @"",
        @"lem.autoreply.groups" : @NO,
        @"lem.autoreply.scanInbox" : @YES,
        @"lem.autoreply.onlySelected" : @YES,
        @"lem.autoreply.allowList" : @"",
        @"lem.autoreply.blockList" : @"",
        @"lem.autoreply.scanCap" : @3,
        @"lem.autoreply.maxUnread" : @10,
        @"lem.autoreply.pick" : @"first",
        @"lem.glass.spring" : @NO,
        @"lem.wallpaper.zoom" : @0.0,
        @"lem.wallpaper.x" : @0.5,
        @"lem.wallpaper.y" : @0.5,
        @"lem.wallpaper.autoShade" : @NO,
        @"lem.wallpaper.enabled" : @NO,
        @"lem.wallpaper.chat" : @NO,
        @"lem.wallpaper.opacity" : @0.65,
        @"lem.wallpaper.blur" : @0.10,
        @"lem.wallpaper.dark" : @0.35,
        @"lem.hush.hideReadReceipts" : @NO,
        @"lem.hush.anonymousStories" : @NO,
        @"lem.hush.hideScreenshotNotice" : @NO,
        @"lem.hush.hideTypingIndicator" : @NO,
        @"lem.hush.hideMetaAI" : @NO,
        @"lem.hush.hideAlsoFromMeta" : @NO,
        @"lem.hush.hideClutter" : @NO,
        @"lem.hush.hideTabBadges" : @NO,
        @"lem.hush.hidePeopleTab" : @NO,
        @"lem.hush.hideNotificationsTab" : @NO,
        @"lem.hush.squareAvatars" : @NO,
        @"lem.hush.hiddenChats" : @"",
        @"lem.hush.hideStoryReplyBar" : @NO,
        @"lem.hush.noStoryAutoAdvance" : @NO,
        @"lem.hush.loopStories" : @NO,
        @"lem.hush.saveMediaLongPress" : @NO,
        @"lem.hush.hdUpload" : @NO,
        @"lem.hush.externalLinks" : @NO,
        @"lem.special.enabled" : @NO,
        @"lem.special.notify" : @YES,
        @"lem.special.names" : @"",
        @"lem.special.timeline" : @"",
        @"lem.viewonce.unlimited" : @YES,
        @"lem.pauseAll" : @NO,
        @"lem.antiUnsend" : @YES,
        @"lem.clean.suggestions" : @NO,
        @"lem.clean.storyTray" : @NO,
        @"lem.clean.notes" : @NO,
        @"lem.fun.boldItalic" : @NO,
        @"lem.fun.bigText" : @NO,
        @"lem.fun.rainbowText" : @NO,
        @"lem.fun.confetti" : @NO,
        @"lem.fun.haptics" : @NO,
        @"lem.fun.quietBanners" : @NO,
        @"lem.fun.landscape" : @NO,
        @"lem.fun.saveVoice" : @NO,
        @"lem.fun2.heartsTap" : @NO,
        @"lem.fun2.strikeUnderline" : @NO,
        @"lem.fun2.neonText" : @NO,
        @"lem.fun2.roundedFont" : @NO,
        @"lem.fun2.snow" : @NO,
        @"lem.fun2.charCounter" : @NO,
        @"lem.fun2.hideTabLabels" : @NO,
        @"lem.fun2.greeting" : @NO,
    };
}

- (BOOL)rawBoolForKey:(NSString *)key {
    return [_defaults boolForKey:key];
}
- (BOOL)boolForKey:(NSString *)key {
    // Pause-all reports every feature as off without losing the user's
    // choices. Its own switch stays readable so settings can change it.
    // Startup guard: until Messenger renders a real interface, only
    // keep-unsent capture and privacy suppression stay live. Visual and
    // scanner features report off so their timers cannot compete with a
    // struggling first launch, but a seen/read/typing signal must never
    // slip out merely because the interface has not crossed the guard's
    // view-count threshold yet.
    if (!LEMStartupIsReady() &&
        ![key isEqualToString:@"lem.hush.anonymousStories"] &&
        ![key isEqualToString:@"lem.hush.hideReadReceipts"] &&
        ![key isEqualToString:@"lem.hush.hideTypingIndicator"] &&
        ![key isEqualToString:@"lem.hush.hideScreenshotNotice"] &&
        ![key isEqualToString:@"lem.viewonce.unlimited"] &&
        ![key isEqualToString:@"lem.pauseAll"]) return NO;
    if (![key isEqualToString:@"lem.pauseAll"] && [_defaults boolForKey:@"lem.pauseAll"]) return NO;
    return [_defaults boolForKey:key];
}

- (void)setBool:(BOOL)value forKey:(NSString *)key {
    [_defaults setBool:value forKey:key];
}

- (double)doubleForKey:(NSString *)key {
    return [_defaults doubleForKey:key];
}

- (void)setDouble:(double)value forKey:(NSString *)key {
    [_defaults setDouble:value forKey:key];
}

- (NSString *)stringForKey:(NSString *)key {
    id value = [_defaults objectForKey:key];
    return [value isKindOfClass:NSString.class] ? value : nil;
}

- (void)setString:(NSString *)value forKey:(NSString *)key {
    if (value) {
        [_defaults setObject:value forKey:key];
    } else {
        [_defaults removeObjectForKey:key];
    }
}

- (void)commit {
    [_defaults synchronize];
    [NSNotificationCenter.defaultCenter
        postNotificationName:MSGPSettingsDidChangeNotification
                      object:nil];
}

- (void)resetToDefaults {
    [_defaults removePersistentDomainForName:kSuiteName];
    [_defaults registerDefaults:[self.class defaultValues]];
    [self commit];
}

@end
