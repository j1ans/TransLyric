// TransMusic — Apple Music (macOS) lyric-translation injector.
//
// Hooks -[MSVLyricsTTMLParser initWithTTMLData:], the point where Music hands
// raw TTML to its parser.  We parse the lines, ask the local sidecar daemon
// for a Chinese translation aligned to those line boundaries, splice the
// translation into the TTML using Apple's own native <translations> markup
// (verified to render automatically), and let the original parser proceed.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>

// ------------------------------------------------------------ config ------
static NSString *const kSidecarURL = @"http://127.0.0.1:58471/translate";
static const NSTimeInterval kSidecarTimeout = 9.0;
static NSString *const kNS = @"http://music.apple.com/lyric-ttml-internal";

static IMP g_orig = NULL;

// --------------------------------------------------- MediaRemote (now playing)
typedef void (*MRGetNowPlayingInfo_t)(dispatch_queue_t, void(^)(CFDictionaryRef));
static MRGetNowPlayingInfo_t MRGetNowPlayingInfo = NULL;
static CFStringRef kTitleKey, kArtistKey, kDurationKey;

static void loadMediaRemote(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
        if (!h) { NSLog(@"[TransMusic] MediaRemote dlopen failed"); return; }
        MRGetNowPlayingInfo = (MRGetNowPlayingInfo_t)dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
        CFStringRef *t = (CFStringRef*)dlsym(h, "kMRMediaRemoteNowPlayingInfoTitle");
        CFStringRef *a = (CFStringRef*)dlsym(h, "kMRMediaRemoteNowPlayingInfoArtist");
        CFStringRef *d = (CFStringRef*)dlsym(h, "kMRMediaRemoteNowPlayingInfoDuration");
        kTitleKey = t ? *t : NULL; kArtistKey = a ? *a : NULL; kDurationKey = d ? *d : NULL;
    });
}

static void nowPlaying(NSString **title, NSString **artist, double *duration) {
    *title = *artist = nil; *duration = 0;
    loadMediaRemote();
    if (!MRGetNowPlayingInfo) return;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    MRGetNowPlayingInfo(dispatch_get_global_queue(0, 0), ^(CFDictionaryRef info) {
        if (info) {
            NSDictionary *d = (__bridge NSDictionary *)info;
            if (kTitleKey)   *title = [d[(__bridge NSString*)kTitleKey] copy];
            if (kArtistKey)  *artist = [d[(__bridge NSString*)kArtistKey] copy];
            if (kDurationKey) *duration = [d[(__bridge NSString*)kDurationKey] doubleValue];
        }
        dispatch_semaphore_signal(sem);
    });
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)));
}

// ------------------------------------------------------- TTML helpers -----
static double parseTime(NSString *s) {
    // "33.323"  or  "1:01.094"  or  "4:37.363"  or "1:02:03.5"
    if (!s.length) return 0;
    NSArray *parts = [s componentsSeparatedByString:@":"];
    double v = 0;
    for (NSString *p in parts) v = v * 60.0 + [p doubleValue];
    return v;
}

// Simple in-process cache so repeated setTTML for the same track are cheap.
static NSMutableDictionary *g_cache; // "title|artist" -> translations dict
static NSObject *g_cacheLock;

static NSDictionary *askSidecar(NSString *title, NSString *artist, double duration,
                                NSString *xmlLang, NSArray *lines, BOOL *skip) {
    *skip = NO;
    NSDictionary *payload = @{
        @"title": title ?: @"", @"artist": artist ?: @"",
        @"xml_lang": xmlLang ?: @"", @"duration": @(duration), @"lines": lines,
    };
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kSidecarURL]];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = body;
    req.timeoutInterval = kSidecarTimeout;

    __block NSDictionary *result = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (data && !err)
                result = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            dispatch_semaphore_signal(sem);
        }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSidecarTimeout * NSEC_PER_SEC)));

    if (![result isKindOfClass:[NSDictionary class]]) return nil;
    if ([result[@"skip"] boolValue]) { *skip = YES; return nil; }
    NSDictionary *tr = result[@"translations"];
    return [tr isKindOfClass:[NSDictionary class]] ? tr : nil;
}

static NSData *transform(NSData *in) {
    NSError *err = nil;
    NSXMLDocument *doc = [[NSXMLDocument alloc] initWithData:in options:NSXMLNodePreserveWhitespace error:&err];
    if (!doc) return in;

    // xml:lang from <tt>
    NSString *xmlLang = @"";
    NSXMLElement *root = doc.rootElement;
    NSXMLNode *langAttr = [root attributeForName:@"xml:lang"];
    if (langAttr) xmlLang = langAttr.stringValue;

    // If the catalog TTML already ships a translation, leave it untouched.
    NSArray *existingTrans = [doc nodesForXPath:
        @"//*[local-name()='translations']/*[local-name()='translation']/*[local-name()='text']"
        error:&err];
    if (existingTrans.count > 0) {
        NSLog(@"[TransMusic] catalog already has %lu translation lines — skip",
              (unsigned long)existingTrans.count);
        return in;
    }

    NSArray *ps = [doc nodesForXPath:@"//*[local-name()='p']" error:&err];
    if (ps.count == 0) return in;

    // Build line list (assign keys, keep existing itunes:key if present).
    NSMutableArray *lines = [NSMutableArray array];
    NSMutableArray<NSString*> *keys = [NSMutableArray array];
    NSInteger i = 0;
    for (NSXMLElement *p in ps) {
        i++;
        NSXMLNode *k = [p attributeForName:@"itunes:key"];
        NSString *key = k.stringValue.length ? k.stringValue : [NSString stringWithFormat:@"L%ld", (long)i];
        if (!k) [p addAttribute:[NSXMLNode attributeWithName:@"itunes:key" stringValue:key]];
        [keys addObject:key];
        double b = parseTime([p attributeForName:@"begin"].stringValue);
        double e = parseTime([p attributeForName:@"end"].stringValue);
        [lines addObject:@{@"key": key, @"begin": @(b), @"end": @(e),
                           @"text": (p.stringValue ?: @"")}];
    }

    NSString *title, *artist; double dur;
    nowPlaying(&title, &artist, &dur);
    if (!title.length) return in; // no track info -> leave untouched

    NSString *cacheK = [NSString stringWithFormat:@"%@|%@", title, artist ?: @""];
    NSDictionary *tmap = nil; BOOL skip = NO;
    // Music parses each song's TTML more than once (mini-player + full view).
    // Serialize on the cache so the 2nd parse reuses the 1st result instead of
    // firing a duplicate sidecar request.
    @synchronized (g_cacheLock) {
        tmap = g_cache[cacheK];
        if (!tmap) {
            tmap = askSidecar(title, artist, dur, xmlLang, lines, &skip);
            if (tmap) g_cache[cacheK] = tmap;
            else if (skip) g_cache[cacheK] = @{};  // remember "skip" too
        }
    }
    if (tmap.count == 0) skip = YES;
    if (skip || tmap.count == 0) {
        NSLog(@"[TransMusic] '%@ / %@' skip=%d matched=%lu", title, artist, skip, (unsigned long)tmap.count);
        return in;
    }

    // Inject native <translations> under iTunesMetadata.
    NSXMLElement *meta = [[doc nodesForXPath:@"//*[local-name()='iTunesMetadata']" error:&err] firstObject];
    if (!meta) return in;
    for (NSXMLElement *t in [meta nodesForXPath:@"*[local-name()='translations']" error:&err]) [t detach];

    NSXMLElement *translations = [[NSXMLElement alloc] initWithName:@"translations" URI:kNS];
    NSXMLElement *translation = [[NSXMLElement alloc] initWithName:@"translation" URI:kNS];
    [translation addAttribute:[NSXMLNode attributeWithName:@"type" stringValue:@"subtitle"]];
    [translation addAttribute:[NSXMLNode attributeWithName:@"xml:lang" stringValue:@"zh-Hans"]];
    NSInteger n = 0;
    for (NSString *key in keys) {
        NSString *tx = tmap[key];
        if (!tx.length) continue;
        NSXMLElement *text = [[NSXMLElement alloc] initWithName:@"text" URI:kNS];
        [text addAttribute:[NSXMLNode attributeWithName:@"for" stringValue:key]];
        [text setStringValue:tx];
        [translation addChild:text];
        n++;
    }
    if (n == 0) return in;
    [translations addChild:translation];
    [meta insertChild:translations atIndex:0];

    NSLog(@"[TransMusic] '%@ / %@' injected %ld/%lu lines", title, artist, (long)n, (unsigned long)keys.count);
    return [doc XMLDataWithOptions:0];
}

static id tm_init(id self, SEL _cmd, id data) {
    NSData *mod = data;
    @try { mod = transform((NSData *)data); }
    @catch (NSException *e) { NSLog(@"[TransMusic] exc %@", e); mod = data; }
    return ((id(*)(id,SEL,id))g_orig)(self, _cmd, mod);
}

__attribute__((constructor))
static void ctor(void) {
    g_cache = [NSMutableDictionary dictionary];
    g_cacheLock = [NSObject new];
    Class cls = objc_getClass("MSVLyricsTTMLParser");
    if (!cls) { NSLog(@"[TransMusic] MSVLyricsTTMLParser missing"); return; }
    Method m = class_getInstanceMethod(cls, sel_registerName("initWithTTMLData:"));
    if (!m) { NSLog(@"[TransMusic] initWithTTMLData: missing"); return; }
    g_orig = method_getImplementation(m);
    method_setImplementation(m, (IMP)tm_init);
    NSLog(@"[TransMusic] hook installed");
}
