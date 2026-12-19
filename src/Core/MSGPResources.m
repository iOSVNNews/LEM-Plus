// Resource-bundle location and the image, tint, and font helper implementations.

#import "MSGPResources.h"
#import "MSGPPrefs.h"

#if __has_include(<rootless.h>)
#import <rootless.h>
#endif

static NSString *const kBundleName = @"MessengerPlus.bundle";

@implementation NSBundle (MSGPlus)

+ (NSBundle *)msgp_resourceBundle {
    static NSBundle *bundle;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray<NSString *> *candidates = [NSMutableArray array];

#if __has_include(<rootless.h>)
        // Rootless / roothide: the real path is prefixed at build time.
        [candidates addObject:ROOT_PATH_NS(@"/Library/Application Support/MessengerPlus.bundle")];
#endif
        [candidates addObject:@"/var/jb/Library/Application Support/MessengerPlus.bundle"];
        [candidates addObject:@"/Library/Application Support/MessengerPlus.bundle"];

        for (NSString *path in candidates) {
            if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
                bundle = [NSBundle bundleWithPath:path];
                if (bundle) break;
            }
        }

        if (!bundle) {
            // Embedded-in-IPA layout: the bundle sits next to the executable.
            NSString *embedded = [NSBundle.mainBundle.bundlePath
                stringByAppendingPathComponent:kBundleName];
            bundle = [NSBundle bundleWithPath:embedded];
        }

        if (!bundle) {
            MSGPLog(@"resource bundle not found - falling back to main bundle");
            bundle = NSBundle.mainBundle;
        }
    });
    return bundle;
}

@end

@implementation UIImage (MSGPlus)

+ (UIImage *)msgp_imageNamed:(NSString *)name {
    UIImage *image = [UIImage imageNamed:name
                                inBundle:NSBundle.msgp_resourceBundle
           compatibleWithTraitCollection:nil];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

+ (UIImage *)msgp_symbolNamed:(NSString *)name size:(CGFloat)size {
    return [self msgp_symbolNamed:name size:size weight:UIImageSymbolWeightRegular];
}

+ (UIImage *)msgp_symbolNamed:(NSString *)name
                          size:(CGFloat)size
                        weight:(UIImageSymbolWeight)weight {
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:size weight:weight];
    UIImage *image = [UIImage systemImageNamed:name withConfiguration:config];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

@end

UIColor *MSGPTintColor(void) {
    static UIColor *tint;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        tint = [UIColor colorWithRed:0.545 green:0.769 blue:0.988 alpha:1.0]; // #8BC4FC
    });
    return tint;
}

UIColor *MSGPPanelColor(void) { return UIColor.blackColor; }

UIColor *MSGPCardColor(void) {
    static UIColor *card;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        card = [UIColor colorWithRed:28.0/255.0 green:28.0/255.0 blue:30.0/255.0 alpha:1.0]; // #1C1C1E
    });
    return card;
}

UIColor *MSGPIconColor(void) { return UIColor.whiteColor; }

UIFont *MSGPFont(CGFloat size, UIFontWeight weight) {
    UIFont *base = [UIFont systemFontOfSize:size weight:weight];
    if (@available(iOS 13.0, *)) {
        UIFontDescriptor *rounded = [base.fontDescriptor
            fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded];
        if (rounded) return [UIFont fontWithDescriptor:rounded size:size];
    }
    return base;
}

#pragma mark - Localization

// Loads <lang>.lproj/Localizable.strings from the resource bundle for the
// language picked inside the tweak (not the system language) and caches the two
// dictionaries currently in play: the chosen language and Base (the fallback).

static NSDictionary<NSString *, NSString *> *MSGPStringsForLanguage(NSString *language) {
    static NSMutableDictionary<NSString *, NSDictionary *> *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ cache = [NSMutableDictionary dictionary]; });

    if (language.length == 0) language = @"Base";

    @synchronized(cache) {
        NSDictionary *strings = cache[language];
        if (strings) return strings;

        NSString *path = [NSBundle.msgp_resourceBundle pathForResource:@"Localizable"
                                                                ofType:@"strings"
                                                           inDirectory:nil
                                                       forLocalization:language];
        strings = path ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
        if (!strings) strings = @{};   // negative-cache so a missing file is not re-probed
        cache[language] = strings;
        return strings;
    }
}


// Embedded Vietnamese fallback: when the tweak is injected into an IPA the
// MessengerPlus.bundle (and its .strings) often does not travel with the
// dylib, which made raw keys like "nav.settings" show in Settings. These
// strings live in the binary so the UI is never key-only.
static NSDictionary<NSString *, NSString *> *MSGPEmbeddedVietnamese(void) {
    static NSDictionary *strings;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        strings = @{
        @"appicon.error.failed": @"Không thể thay đổi biểu tượng Messenger.",
        @"appicon.error.unsupported": @"Messenger này không cho phép thay đổi biểu tượng.",
        @"cat.logs.summary": @"Nhật ký và chẩn đoán LEM Plus",
        @"cat.logs.title": @"Nhật ký LEM Plus",
        @"common.cancel": @"Huỷ",
        @"common.ok": @"OK",
        @"logs.recordedlines": @"Dòng nhật ký LEM Plus",
        @"nav.settings": @"LEM Mod - Setting",
        @"reset.confirm": @"Đặt lại",
        @"reset.message": @"Mọi tuỳ chọn sẽ về mặc định. Không thể hoàn tác.",
        @"reset.title": @"Đặt lại toàn bộ cài đặt",
        @"row.appicon.title": @"Biểu tượng Messenger",
        @"row.language.title": @"Ngôn ngữ",
        @"row.logclear.desc": @"Xoá nhật ký chẩn đoán LEM Plus đã ghi.",
        @"row.logclear.title": @"Xoá nhật ký",
        @"row.logexport.desc": @"Chia sẻ nhật ký chẩn đoán LEM Plus dạng tệp văn bản.",
        @"row.logexport.title": @"Xuất nhật ký",
        @"row.suspend.desc": @"Đóng hẳn Messenger; mở lại để áp dụng thay đổi.",
        @"row.suspend.title": @"Đóng ứng dụng",
        @"search.empty": @"Không tìm thấy cài đặt",
        @"search.placeholder": @"Tìm kiếm cài đặt",
        @"story.markseen.message": @"Gửi xác nhận đã xem story này ngay?",
        @"story.markseen.title": @"Đánh dấu đã xem",
        @"toast.logCleared": @"Đã xoá nhật ký.",
        @"toast.logEmpty": @"Chưa có nhật ký nào.",
        @"toast.markSeenFailed": @"Không thể đánh dấu đã xem story này",
        @"toast.markedSeen": @"Đã đánh dấu đã xem",
        @"toast.mediaSaveFailed": @"Không thể lưu media này",
        @"toast.mediaSaved": @"Đã lưu vào Ảnh",
        @"toast.mediaSaving": @"Đang lưu vào Ảnh…",
        @"toast.settingsReset": @"Đã đặt lại cài đặt",
        @"update.failed": @"Không thể kiểm tra cập nhật.",
        @"update.github": @"Tải từ GitHub",
        @"update.later": @"Để sau",
        @"update.nochangelog": @"Không có ghi chú thay đổi cho bản này.",
        @"update.subtitle": @"Đã có phiên bản %@.",
        @"update.telegram": @"Tải từ Telegram",
        @"update.title": @"Có bản cập nhật",
        @"update.uptodate": @"Anh đang dùng bản mới nhất.",
        @"update.whatsnew": @"Có gì mới"
        };
    });
    return strings;
}

NSString *MSGPLocalizedString(NSString *key) {
    if (key.length == 0) return key;
    NSString *language = [MSGPPrefs.shared stringForKey:MSGPKeyLanguage];

    NSString *value = MSGPStringsForLanguage(language)[key];
    if (value) return value;

    if (language.length == 0 || [language hasPrefix:@"vi"]) {
        value = MSGPEmbeddedVietnamese()[key];
        if (value) return value;
    }

    value = MSGPStringsForLanguage(@"Base")[key];
    if (value) return value;

    // Bundle missing (IPA injection) or key absent: Vietnamese in-binary.
    value = MSGPEmbeddedVietnamese()[key];
    return value ?: key;
}
