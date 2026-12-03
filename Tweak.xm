#import <AVFoundation/AVPlayer.h>
#import <MediaPlayer/MediaPlayer.h>
#import <StoreKit/StoreKit.h>
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <notify.h>
#if defined(TL_ROOT_HIDE)
#include <roothide.h>
#elif defined(TL_ROOTLESS)
#include <rootless.h>
#endif
#import "TLProviders.h"

@interface MPStoreLyricsRequest : NSObject
- (id)song;
@end

@interface MSVLyricsTTMLParser : NSObject
- (void)setInputStream:(NSInputStream *)stream;
@end

@interface TLLegacyLyricView : UIControl
@end

typedef void (^TLLyricsCompletion)(id, NSError *);
typedef void (^TLRenderCompletion)(TLLyricRender *);

static NSString *const TLPrefDomain = @"com.akeboshi.translyricpref";
static NSCache<NSString *, NSDictionary *> *TLTrackMetadata;
static NSCache<NSArray *, TLLyricRender *> *TLRenderedLyrics;
static NSMutableDictionary<NSArray *, NSMutableArray<TLRenderCompletion> *> *TLPendingLyrics;
static NSOperationQueue *TLWorkQueue;
static char TLOriginalDataKey;
static NSString *TLDeviceStorefront;
static int TLRecordingEnabled;
static Class TLLegacyLyricViewClass;
static Ivar TLLegacyLine;
static Ivar TLLegacyLabel;
static Ivar TLLegacySelectedLabel;
static char TLLegacyCaptionKey;
static char TLStyledLabelKey;
static char TLStylingLabelKey;

static NSDictionary *TLPreferences(void) {
    NSString *path = @"/var/mobile/Library/Preferences/com.akeboshi.translyricpref.plist";
    NSDictionary *file = nil;
#if defined(TL_ROOT_HIDE)
    const char *jbPath = jbroot(path.fileSystemRepresentation);
    if (jbPath) file = [NSDictionary dictionaryWithContentsOfFile:@(jbPath)];
#elif defined(TL_ROOTLESS)
    file = [NSDictionary dictionaryWithContentsOfFile:ROOT_PATH_NS_VAR(path)];
#endif
    if (!file) file = [NSDictionary dictionaryWithContentsOfFile:path];
    if (file) return file;
    NSDictionary *domain = [NSUserDefaults.standardUserDefaults persistentDomainForName:TLPrefDomain];
    if (domain.count) return domain;
    NSMutableDictionary *settings = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"EnabledTweak", @"EnabledRecord", @"TransLyricSource"]) {
        id value = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)TLPrefDomain));
        if (value) settings[key] = value;
    }
    return settings;
}

static BOOL TLFlag(NSDictionary *preferences, NSString *key, BOOL defaultValue) {
    id value = preferences[key];
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : defaultValue;
}

static id TLObjectProperty(id object, NSString *key) {
    SEL selector = NSSelectorFromString(key);
    if (![object respondsToSelector:selector]) return nil;
    @try {
        return ((id (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (NSException *exception) {
        // MediaPlayer model objects may leave properties outside the request's property set unloaded.
        return nil;
    }
}

static NSNumber *TLScalarProperty(id object, NSString *key) {
    SEL selector = NSSelectorFromString(key);
    if (![object respondsToSelector:selector]) return nil;
    const char *type = [[object methodSignatureForSelector:selector] methodReturnType];
    @try {
        if (type && !strcmp(type, @encode(double))) {
            double value = ((double (*)(id, SEL))objc_msgSend)(object, selector);
            return value > 0 && isfinite(value) ? @(value) : nil;
        }
        if (type && (!strcmp(type, @encode(NSInteger)) || !strcmp(type, @encode(long long)))) {
            long long value = ((long long (*)(id, SEL))objc_msgSend)(object, selector);
            return value > 0 ? @(value) : nil;
        }
    } @catch (NSException *exception) {
        return nil;
    }
    return nil;
}

static TLLyricsCompletion TLUseRender(MSVLyricsTTMLParser *parser, TLLyricRender *render, TLLyricsCompletion completion) {
    NSData *updated = [render.ttml dataUsingEncoding:NSUTF8StringEncoding];
    if (updated) parser.inputStream = [NSInputStream inputStreamWithData:updated];
    if (!render.backingCaptions.count) return completion;
    return ^(id result, NSError *error) {
        if (!error) {
            for (id line in TLObjectProperty(result, @"lyricsLines")) {
                SEL start = NSSelectorFromString(@"startTime");
                const char *type = [[line methodSignatureForSelector:start] methodReturnType];
                if (!type || strcmp(type, @encode(double))) continue;
                double time = ((double (*)(id, SEL))objc_msgSend)(line, start);
                if (!isfinite(time) || time < 0) continue;
                id text = TLObjectProperty(line, @"lyricsText");
                NSString *primary = TLString(TLObjectProperty(text, @"string")) ?: TLString(text);
                if (!primary.length) continue;
                TLBackingCaption *caption = render.backingCaptions[TLLyricLineKey(time, primary)];
                if (caption) objc_setAssociatedObject(line, &TLLegacyCaptionKey, caption, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        completion(result, error);
    };
}

static void TLPrepareLyrics(NSArray *key, NSString *ttml, NSDictionary *metadata, NSDictionary *preferences,
                            TLRenderCompletion completion) {
    TLLyricRender *cached;
    @synchronized (TLRenderedLyrics) {
        cached = [TLRenderedLyrics objectForKey:key];
        if (!cached) {
            NSMutableArray *pending = TLPendingLyrics[key];
            if (pending) {
                [pending addObject:[completion copy]];
                return;
            }
            TLPendingLyrics[key] = [NSMutableArray arrayWithObject:[completion copy]];
        }
    }
    if (cached) {
        completion(cached);
        return;
    }
    [TLWorkQueue addOperationWithBlock:^{
        TLLyricRender *render = TLTranslateLyrics(ttml, metadata, preferences, TLLegacyLine != NULL);
        NSArray<TLRenderCompletion> *callbacks;
        @synchronized (TLRenderedLyrics) {
            if (render) [TLRenderedLyrics setObject:render forKey:key];
            callbacks = TLPendingLyrics[key];
            [TLPendingLyrics removeObjectForKey:key];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            for (TLRenderCompletion callback in callbacks) callback(render);
        });
    }];
}

static void TLStyleLegacyLabel(UILabel *label, TLBackingCaption *caption) {
    if (!label || !caption || objc_getAssociatedObject(label, &TLStylingLabelKey)) return;
    NSAttributedString *original = label.attributedText;
    NSString *previous = objc_getAssociatedObject(label, &TLStyledLabelKey);
    if (!original.length && label.text.length) original = [[NSAttributedString alloc] initWithString:label.text];
    if (!original.length) return;
    if ([original.string isEqualToString:previous]) {
        NSUInteger suffixLength = caption.vocals.length + caption.translation.length +
            (caption.vocals.length ? 1 : 0) + (caption.translation.length ? 1 : 0);
        if (suffixLength >= original.length) return;
        UIFont *mainFont = [original attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] ?: label.font;
        UIFont *captionFont = [original attribute:NSFontAttributeName atIndex:original.length - 1 effectiveRange:NULL];
        CGFloat captionScale = caption.translation.length ? 0.52 : 0.65;
        if (captionFont.pointSize == ceil(mainFont.pointSize * captionScale)) return;
        // Changes to UILabel's default style can replace the attributes on every run at once.
        original = [original attributedSubstringFromRange:NSMakeRange(0, original.length - suffixLength)];
    }
    NSDictionary *attributes = [original attributesAtIndex:original.length - 1 effectiveRange:NULL];
    UIFont *font = attributes[NSFontAttributeName] ?: label.font;
    UIColor *color = attributes[NSForegroundColorAttributeName] ?: label.textColor;
    NSMutableParagraphStyle *paragraph = [attributes[NSParagraphStyleAttributeName] mutableCopy] ?: [NSMutableParagraphStyle new];
    paragraph.alignment = label.textAlignment;
    paragraph.paragraphSpacingBefore = 4;

    NSMutableAttributedString *styled = [original mutableCopy];
    if (caption.vocals.length) {
        UIFont *vocalFont = [font fontWithSize:ceil(font.pointSize * 0.65)];
        [styled appendAttributedString:[[NSAttributedString alloc]
            initWithString:[@"\n" stringByAppendingString:caption.vocals]
            attributes:@{NSFontAttributeName: vocalFont, NSForegroundColorAttributeName: color,
                         NSParagraphStyleAttributeName: paragraph}]];
    }
    if (caption.translation.length) {
        UIFont *captionFont = [UIFont systemFontOfSize:ceil(font.pointSize * 0.52) weight:UIFontWeightSemibold];
        [styled appendAttributedString:[[NSAttributedString alloc]
            initWithString:[@"\n" stringByAppendingString:caption.translation]
            attributes:@{NSFontAttributeName: captionFont, NSForegroundColorAttributeName: color,
                         NSParagraphStyleAttributeName: paragraph}]];
    }
    objc_setAssociatedObject(label, &TLStylingLabelKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    label.attributedText = styled;
    objc_setAssociatedObject(label, &TLStyledLabelKey, styled.string, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(label, &TLStylingLabelKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static TLBackingCaption *TLLegacyCaptionForRow(UIView *view) {
    id line = object_getIvar(view, TLLegacyLine);
    return objc_getAssociatedObject(line, &TLLegacyCaptionKey);
}

static void TLStyleLegacyRow(TLLegacyLyricView *view) {
    TLBackingCaption *caption = TLLegacyCaptionForRow(view);
    if (!caption) return;
    TLStyleLegacyLabel(object_getIvar(view, TLLegacyLabel), caption);
    TLStyleLegacyLabel(object_getIvar(view, TLLegacySelectedLabel), caption);
}

static void TLRefreshLegacyLabel(UILabel *label) {
    UIView *row = label.superview.superview;
    if (row.class == TLLegacyLyricViewClass) {
        TLStyleLegacyLabel(label, TLLegacyCaptionForRow(row));
    }
}

%group TLLegacyLyrics

%hook TLLegacyLyricView

- (CGSize)sizeThatFits:(CGSize)size {
    TLStyleLegacyRow(self);
    return %orig;
}

- (void)layoutSubviews {
    %orig;
    TLStyleLegacyRow(self);
}

%end

%hook UILabel

- (void)didMoveToSuperview {
    %orig;
    // Music sets up a new selected label before adding it to the row.
    TLRefreshLegacyLabel(self);
}

- (void)setText:(NSString *)text {
    %orig;
    TLRefreshLegacyLabel(self);
}

- (void)setAttributedText:(NSAttributedString *)text {
    %orig;
    TLRefreshLegacyLabel(self);
}

- (void)setFont:(UIFont *)font {
    %orig;
    TLRefreshLegacyLabel(self);
}

- (void)setTextColor:(UIColor *)color {
    %orig;
    TLRefreshLegacyLabel(self);
}

%end

%end

static NSNumber *TLCatalogID(id model) {
    id identifiers = TLObjectProperty(model, @"identifiers");
    for (NSString *key in @[@"storeAdamID", @"subscriptionAdamID", @"purchasedAdamID"]) {
        NSNumber *identifier = TLScalarProperty(identifiers, key);
        if (identifier) return identifier;
    }
    return nil;
}

static NSDictionary *TLMetadataForSong(id song) {
    id artist = TLObjectProperty(song, @"artist");
    id album = TLObjectProperty(song, @"album");
    NSNumber *duration = TLScalarProperty(song, @"duration");
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    [result setValue:TLCatalogID(song) forKey:@"trackId"];
    @synchronized (TLTrackMetadata) { [result setValue:TLDeviceStorefront forKey:@"storefront"]; }
    [result setValue:TLCatalogID(album) forKey:@"collectionId"];
    [result setValue:TLString(TLObjectProperty(song, @"title")) forKey:@"trackName"];
    [result setValue:TLString(TLObjectProperty(artist, @"name")) forKey:@"artistName"];
    [result setValue:TLString(TLObjectProperty(album, @"title")) forKey:@"collectionName"];
    [result setValue:TLScalarProperty(song, @"trackNumber") forKey:@"trackNumber"];
    [result setValue:TLScalarProperty(song, @"discNumber") forKey:@"discNumber"];
    if (duration) result[@"trackTimeMillis"] = @(llround(duration.doubleValue * 1000));
    return result;
}

static NSDictionary *TLNowPlayingMetadata(void) {
    NSDictionary *info = MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo;
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    @synchronized (TLTrackMetadata) { [result setValue:TLDeviceStorefront forKey:@"storefront"]; }
    [result setValue:TLString(info[MPMediaItemPropertyTitle]) forKey:@"trackName"];
    [result setValue:TLString(info[MPMediaItemPropertyArtist]) forKey:@"artistName"];
    [result setValue:TLString(info[MPMediaItemPropertyAlbumTitle]) forKey:@"collectionName"];
    [result setValue:info[MPNowPlayingInfoPropertyExternalContentIdentifier] forKey:@"trackId"];
    [result setValue:info[MPMediaItemPropertyAlbumTrackNumber] forKey:@"trackNumber"];
    [result setValue:info[MPMediaItemPropertyDiscNumber] forKey:@"discNumber"];
    NSNumber *duration = info[MPMediaItemPropertyPlaybackDuration];
    if ([duration isKindOfClass:NSNumber.class]) result[@"trackTimeMillis"] = @(llround(duration.doubleValue * 1000));
    return result;
}

%hook MPStoreLyricsRequest

- (id)newOperationWithResponseHandler:(void (^)(id, NSError *))handler {
    if (!handler) return %orig;
    NSDictionary *requestMetadata = TLMetadataForSong(self.song);
    return %orig(^(id response, NSError *error) {
        if (response && !error) {
            id lyrics = TLObjectProperty(response, @"lyrics");
            NSString *ttml = TLString(TLObjectProperty(lyrics ?: response, @"TTML"));
            if (ttml.length && ttml.length <= 1000000) {
                NSMutableDictionary *metadata = [requestMetadata mutableCopy];
                [metadata addEntriesFromDictionary:TLMetadataForSong(response)];
                if (metadata[@"trackId"] || metadata[@"trackName"]) [TLTrackMetadata setObject:[metadata copy] forKey:ttml];
            }
        }
        handler(response, error);
    });
}

%end

%hook MSVLyricsTTMLParser

- (id)initWithTTMLData:(NSData *)data {
    id parser = %orig;
    if (parser && data.length && data.length <= 1000000) {
        objc_setAssociatedObject(parser, &TLOriginalDataKey, data, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    return parser;
}

- (void)parseWithCompletion:(void (^)(id, NSError *))completion {
    NSDictionary *preferences = TLPreferences();
    NSData *data = objc_getAssociatedObject(self, &TLOriginalDataKey);
    if (!TLFlag(preferences, @"EnabledTweak", YES) || !completion || !data.length || data.length > 1000000) {
        %orig;
        return;
    }
    NSString *ttml = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!ttml.length) {
        %orig;
        return;
    }

    NSDictionary *metadata = [TLTrackMetadata objectForKey:ttml];
    if (!metadata.count) metadata = TLNowPlayingMetadata();
    if (!metadata[@"trackName"] && !metadata[@"trackId"] &&
        [ttml rangeOfString:@"translation" options:NSCaseInsensitiveSearch].location == NSNotFound &&
        !(TLLegacyLine && [ttml containsString:@"x-bg"])) {
        %orig;
        return;
    }
    // Music can request the same lyrics again while the providers are still responding.
    // Keep each parser waiting for that lookup so it presents the complete lyric on its first pass.
    NSArray *key = @[ttml, metadata, preferences];
    MSVLyricsTTMLParser *parser = self;
    TLLyricsCompletion callback = [completion copy];
    TLPrepareLyrics(key, ttml, metadata, preferences, ^(TLLyricRender *rendered) {
        TLLyricRender *activeRender = [TLPreferences() isEqualToDictionary:preferences] ? rendered : nil;
        %orig(TLUseRender(parser, activeRender, callback));
    });
}

%end

%hook AVPlayer

- (BOOL)isMuted {
    return __atomic_load_n(&TLRecordingEnabled, __ATOMIC_RELAXED) ? NO : %orig;
}

- (void)setMuted:(BOOL)muted {
    %orig(__atomic_load_n(&TLRecordingEnabled, __ATOMIC_RELAXED) ? NO : muted);
}

%end

%ctor {
    NSProcessInfo *process = NSProcessInfo.processInfo;
    if (![process isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){13, 0, 0}] ||
        [process isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){17, 3, 2}]) return;

    TLTrackMetadata = [NSCache new];
    TLTrackMetadata.countLimit = 24;
    TLRenderedLyrics = [NSCache new];
    TLRenderedLyrics.countLimit = 24;
    TLPendingLyrics = [NSMutableDictionary dictionary];
    TLWorkQueue = [NSOperationQueue new];
    TLWorkQueue.maxConcurrentOperationCount = 3;
    TLWorkQueue.qualityOfService = NSQualityOfServiceUserInitiated;
    if (@available(iOS 16.2, *)) {
        // Music provides a native backing-vocal renderer.
    } else {
        Class legacy = NSClassFromString(@"MusicApplication.SyncedLyricsLineView");
        TLLegacyLabel = class_getInstanceVariable(legacy, "label");
        TLLegacySelectedLabel = class_getInstanceVariable(legacy, "selectedLabel");
        if (TLLegacyLabel && TLLegacySelectedLabel) TLLegacyLine = class_getInstanceVariable(legacy, "line");
        if (TLLegacyLine) {
            TLLegacyLyricViewClass = legacy;
            %init(TLLegacyLyrics, TLLegacyLyricView = legacy);
        }
    }
    %init;
    __atomic_store_n(&TLRecordingEnabled, TLFlag(TLPreferences(), @"EnabledRecord", NO), __ATOMIC_RELAXED);
    int token;
    notify_register_dispatch("com.akeboshi.translyricpref.changed", &token, dispatch_get_main_queue(), ^(int unused) {
        CFPreferencesAppSynchronize((__bridge CFStringRef)TLPrefDomain);
        __atomic_store_n(&TLRecordingEnabled, TLFlag(TLPreferences(), @"EnabledRecord", NO), __ATOMIC_RELAXED);
    });
    dispatch_async(dispatch_get_main_queue(), ^{
        // StoreKit exposes a three-letter region. The catalog lookup uses a two-letter storefront.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        NSString *region = SKPaymentQueue.defaultQueue.storefront.countryCode;
#pragma clang diagnostic pop
        if (!region.length) return;
        NSDictionary *regions = @{
            @"USA": @"us", @"JPN": @"jp", @"KOR": @"kr", @"CHN": @"cn", @"TWN": @"tw",
            @"HKG": @"hk", @"SGP": @"sg", @"GBR": @"gb", @"AUS": @"au", @"CAN": @"ca",
            @"IDN": @"id", @"IND": @"in", @"MYS": @"my", @"THA": @"th", @"VNM": @"vn",
            @"DEU": @"de", @"FRA": @"fr", @"ITA": @"it", @"ESP": @"es", @"BRA": @"br",
            @"MEX": @"mx", @"NLD": @"nl", @"PHL": @"ph", @"NZL": @"nz", @"SWE": @"se"
        };
        @synchronized (TLTrackMetadata) {
            TLDeviceStorefront = region.length == 2 ? region.lowercaseString : regions[region.uppercaseString];
        }
    });
    os_log_info(OS_LOG_DEFAULT, "TransLyric loaded");
}
