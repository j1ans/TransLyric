#import <AVFoundation/AVPlayer.h>
#import <MediaPlayer/MediaPlayer.h>
#import <StoreKit/StoreKit.h>
#import <Foundation/Foundation.h>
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

static NSString *const TLPrefDomain = @"com.akeboshi.translyricpref";
static NSCache<NSString *, NSDictionary *> *TLTrackMetadata;
static NSCache<NSArray *, NSString *> *TLRenderedLyrics;
static NSOperationQueue *TLWorkQueue;
static char TLOriginalDataKey;
static NSString *TLDeviceStorefront;
static int TLRecordingEnabled;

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
    for (NSString *key in @[@"EnabledTweak", @"EnabledRecord", @"TransLyricShow", @"TransLyricOrder", @"TransLyricSource"]) {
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
        [ttml rangeOfString:@"translation" options:NSCaseInsensitiveSearch].location == NSNotFound) {
        %orig;
        return;
    }
    NSArray *key = @[ttml, metadata, preferences];
    NSString *cached = [TLRenderedLyrics objectForKey:key];
    if (cached) {
        NSData *updated = [cached dataUsingEncoding:NSUTF8StringEncoding];
        self.inputStream = [NSInputStream inputStreamWithData:updated];
        %orig;
        return;
    }

    // Music already uses this asynchronous parser. Deliver its normal callback after local matching.
    if (TLWorkQueue.operationCount >= 4) {
        %orig;
        return;
    }
    MSVLyricsTTMLParser *parser = self;
    void (^callback)(id, NSError *) = [completion copy];
    [TLWorkQueue addOperationWithBlock:^{
        NSString *rendered = TLTranslateLyrics(ttml, metadata, preferences);
        if (rendered) [TLRenderedLyrics setObject:rendered forKey:key];
        dispatch_async(dispatch_get_main_queue(), ^{
            NSData *updated = [rendered dataUsingEncoding:NSUTF8StringEncoding];
            if (updated && [TLPreferences() isEqualToDictionary:preferences]) {
                parser.inputStream = [NSInputStream inputStreamWithData:updated];
            }
            %orig(callback);
        });
    }];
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
    TLTrackMetadata = [NSCache new];
    TLTrackMetadata.countLimit = 24;
    TLRenderedLyrics = [NSCache new];
    TLRenderedLyrics.countLimit = 24;
    TLWorkQueue = [NSOperationQueue new];
    TLWorkQueue.maxConcurrentOperationCount = 3;
    TLWorkQueue.qualityOfService = NSQualityOfServiceUserInitiated;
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
