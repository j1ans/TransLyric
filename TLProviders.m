#import "TLProviders.h"
#import <os/log.h>

typedef NS_ENUM(NSUInteger, TLProvider) { TLNetease, TLQQ };

static NSDictionary *TLDictionary(id value) {
    return [value isKindOfClass:NSDictionary.class] ? value : @{};
}

static NSArray *TLArray(id value) {
    return [value isKindOfClass:NSArray.class] ? value : @[];
}

static NSString *TLID(id value) {
    return TLString(value) ?: ([value isKindOfClass:NSNumber.class] ? [value stringValue] : nil);
}

static NSInteger TLNumber(id value) {
    return [TLID(value) integerValue];
}

static NSURL *TLURL(NSString *location, NSDictionary<NSString *, NSString *> *query) {
    NSURLComponents *parts = [NSURLComponents componentsWithString:location];
    NSMutableArray *items = [NSMutableArray array];
    [query enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        if (value.length) [items addObject:[NSURLQueryItem queryItemWithName:key value:value]];
    }];
    parts.queryItems = items.count ? items : nil;
    return parts.URL;
}

static NSDictionary *TLRequest(NSURL *url, NSString *referer, NSData *body, NSString *contentType,
                               NSTimeInterval deadline) {
    NSTimeInterval remaining = deadline - NSProcessInfo.processInfo.systemUptime;
    if (!url || remaining <= 0) return @{};
    NSTimeInterval timeout = MIN(3.5, remaining);
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.HTTPCookieStorage = nil;
        config.timeoutIntervalForResource = 4;
        session = [NSURLSession sessionWithConfiguration:config];
    });
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:timeout];
    [request setValue:@"Mozilla/5.0" forHTTPHeaderField:@"User-Agent"];
    if (referer.length) [request setValue:referer forHTTPHeaderField:@"Referer"];
    if (body) {
        request.HTTPMethod = @"POST";
        request.HTTPBody = body;
        [request setValue:contentType forHTTPHeaderField:@"Content-Type"];
    }
    __block NSDictionary *answer = nil;
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request completionHandler:^(NSData *bytes, NSURLResponse *response, NSError *error) {
        NSInteger status = [(NSHTTPURLResponse *)response statusCode];
        if (!error && status >= 200 && status < 300 && bytes.length && bytes.length <= 2000000) {
            answer = TLDictionary([NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil]);
        }
        dispatch_semaphore_signal(finished);
    }];
    [task resume];
    if (dispatch_semaphore_wait(finished, dispatch_time(DISPATCH_TIME_NOW, timeout * NSEC_PER_SEC))) {
        [task cancel];
        return @{};
    }
    return answer ?: @{};
}

static NSDictionary *TLQQRequest(NSString *module, NSString *method, NSDictionary *parameters, NSTimeInterval end) {
    NSDictionary *payload = @{
        @"comm": @{@"ct": @20, @"cv": @1859, @"uin": @"0", @"format": @"json", @"platform": @"yqq"},
        @"req_1": @{@"module": module, @"method": method, @"param": parameters}
    };
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    NSString *endpoint = @"https://u.y.qq.com/cgi-bin/musicu.fcg";
    NSURL *url = TLURL(endpoint, nil);
    if ([module isEqualToString:@"music.search.SearchCgiService"]) {
        NSString *json = body ? [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] : nil;
        if (!json.length) return @{};
        NSURLComponents *search = [NSURLComponents componentsWithURL:TLURL(endpoint, @{@"data": json})
                                             resolvingAgainstBaseURL:NO];
        search.percentEncodedQuery = [search.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
        url = search.URL;
        body = nil;
    }
    NSDictionary *result = TLRequest(url, @"https://y.qq.com/", body, @"application/json", end);
    return TLDictionary(TLDictionary(result[@"req_1"])[@"data"]);
}

static NSArray *TLSearch(TLProvider provider, NSString *query, BOOL album, NSTimeInterval end) {
    if (!query.length) return @[];
    if (provider == TLQQ) {
        NSDictionary *result = TLQQRequest(@"music.search.SearchCgiService", @"DoSearchForQQMusicDesktop",
                                           @{@"query": query, @"page_num": @1, @"num_per_page": @10, @"search_type": album ? @2 : @0}, end);
        NSString *kind = album ? @"album" : @"song";
        NSArray *rows = TLArray(TLDictionary(TLDictionary(result[@"body"])[kind])[@"list"]);
        if (rows.count) return rows;
        NSURL *suggestions = TLURL(@"https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg",
                                   @{@"key": query, @"format": @"json", @"platform": @"yqq", @"is_xml": @"0"});
        NSDictionary *reply = TLRequest(suggestions, @"https://y.qq.com/", nil, nil, end);
        return TLArray(TLDictionary(TLDictionary(reply[@"data"])[kind])[@"itemlist"]);
    }
    NSURL *form = TLURL(@"https://music.163.com/api/cloudsearch/pc",
                        @{@"s": query, @"type": album ? @"10" : @"1", @"limit": @"10", @"offset": @"0"});
    NSString *encoded = [NSURLComponents componentsWithURL:form resolvingAgainstBaseURL:NO].percentEncodedQuery;
    // A literal plus in a song name must survive application/x-www-form-urlencoded decoding.
    NSData *body = [[encoded stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"] dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *result = TLRequest(TLURL(@"https://music.163.com/api/cloudsearch/pc", nil),
                                     @"https://music.163.com/", body, @"application/x-www-form-urlencoded", end);
    return TLArray(TLDictionary(result[@"result"])[album ? @"albums" : @"songs"]);
}

static NSArray *TLAlbumTracks(TLProvider provider, NSDictionary *album, NSTimeInterval end) {
    if (provider == TLQQ) {
        NSString *mid = TLID(album[@"mid"]) ?: TLID(album[@"albummid"]) ?: TLID(album[@"albumMID"]);
        if (!mid.length) return @[];
        NSDictionary *data = TLQQRequest(@"music.musichallAlbum.AlbumSongList", @"GetAlbumSongList",
                                         @{@"albumMid": mid, @"begin": @0, @"num": @100, @"order": @2}, end);
        NSMutableArray *tracks = [NSMutableArray array];
        for (id item in TLArray(data[@"songList"])) {
            NSDictionary *row = TLDictionary(item);
            NSDictionary *song = TLDictionary(row[@"songInfo"]);
            if (song.count) [tracks addObject:song];
            else if (row.count) [tracks addObject:row];
        }
        return tracks;
    }
    NSString *albumID = TLID(album[@"id"]);
    if (albumID.longLongValue <= 0) return @[];
    NSString *path = [NSString stringWithFormat:@"https://music.163.com/api/v1/album/%lld", albumID.longLongValue];
    NSDictionary *result = TLRequest(TLURL(path, nil), @"https://music.163.com/", nil, nil, end);
    NSArray *tracks = TLArray(result[@"songs"]);
    return tracks.count ? tracks : TLArray(TLDictionary(result[@"album"])[@"songs"]);
}

static NSString *TLQQLyricText(id field) {
    NSString *value = TLString(field);
    if (!value.length || [value hasPrefix:@"["]) return value ?: @"";
    NSData *decoded = [[NSData alloc] initWithBase64EncodedString:value options:0];
    return (decoded ? [[NSString alloc] initWithData:decoded encoding:NSUTF8StringEncoding] : nil) ?: @"";
}

static NSDictionary *TLLRC(TLProvider provider, NSString *identifier, NSTimeInterval end) {
    if (provider == TLQQ) {
        NSDictionary *data = TLQQRequest(@"music.musichallSong.PlayLyricInfo", @"GetPlayLyricInfo",
                                         @{@"songMid": identifier, @"type": @1, @"crypt": @0,
                                           @"lrc_t": @0, @"trans": @1, @"trans_t": @0}, end);
        return @{@"original": TLQQLyricText(data[@"lyric"]), @"translation": TLQQLyricText(data[@"trans"])};
    }
    NSURL *url = TLURL(@"https://music.163.com/api/song/lyric",
                       @{@"id": identifier, @"os": @"pc", @"lv": @"-1", @"tv": @"-1"});
    NSDictionary *data = TLRequest(url, @"https://music.163.com/", nil, nil, end);
    return @{@"original": TLString(TLDictionary(data[@"lrc"])[@"lyric"]) ?: @"",
             @"translation": TLString(TLDictionary(data[@"tlyric"])[@"lyric"]) ?: @""};
}

static NSArray<NSString *> *TLStorefronts(NSString *language) {
    NSArray *tags = [[language lowercaseString] componentsSeparatedByString:@"-"] ?: @[];
    NSString *base = tags.firstObject ?: @"";
    NSDictionary *byLanguage = @{
        @"en": @"us", @"ja": @"jp", @"ko": @"kr", @"es": @"es", @"pt": @"br", @"de": @"de",
        @"fr": @"fr", @"it": @"it", @"ru": @"ru", @"uk": @"ua", @"hi": @"in", @"pa": @"in",
        @"ta": @"in", @"te": @"in", @"bn": @"in", @"ar": @"sa", @"tr": @"tr", @"th": @"th",
        @"vi": @"vn", @"id": @"id", @"ms": @"my", @"nl": @"nl", @"sv": @"se", @"pl": @"pl",
        @"he": @"il", @"tl": @"ph", @"fil": @"ph", @"el": @"gr", @"cs": @"cz", @"da": @"dk",
        @"no": @"no", @"nb": @"no", @"fi": @"fi", @"hu": @"hu", @"ro": @"ro", @"sw": @"ke"
    };
    NSMutableOrderedSet *countries = [NSMutableOrderedSet orderedSet];
    for (NSString *tag in tags.count > 1 ? [tags subarrayWithRange:NSMakeRange(1, tags.count - 1)] : @[]) {
        if (tag.length == 2 && [tag rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet.invertedSet].location == NSNotFound) {
            [countries addObject:tag];
            break;
        }
    }
    [countries addObject:byLanguage[base] ?: @"us"];
    [countries addObject:@"us"];
    return countries.array;
}

static NSString *TLUnhighlight(NSString *name) {
    return [[name stringByReplacingOccurrencesOfString:@"<em>" withString:@""]
             stringByReplacingOccurrencesOfString:@"</em>" withString:@""];
}

static BOOL TLNamesMatch(NSString *first, NSString *second) {
    NSString *a = TLNormalize(TLUnhighlight(first)), *b = TLNormalize(TLUnhighlight(second));
    return a.length && [a isEqualToString:b];
}

static NSString *TLSearchTerm(NSString *name, NSString *artist) {
    if (!name.length) return nil;
    return artist.length ? [NSString stringWithFormat:@"%@ %@", name, artist] : name;
}

static NSDictionary *TLCatalogSong(NSString *country, NSString *identifier, NSTimeInterval end) {
    if (!identifier.length || identifier.longLongValue <= 0) return nil;
    NSURL *url = TLURL(@"https://itunes.apple.com/lookup", @{@"id": identifier, @"country": country, @"entity": @"song"});
    for (id item in TLArray(TLRequest(url, nil, nil, nil, end)[@"results"])) {
        NSDictionary *row = TLDictionary(item);
        if ([TLID(row[@"trackId"]) isEqualToString:identifier] && TLString(row[@"trackName"]).length) return row;
    }
    return nil;
}

static BOOL TLAlbumNamesMatch(NSString *one, NSString *two) {
    NSString *first = TLNormalize(one), *second = TLNormalize(two);
    return first.length && second.length && ([first isEqualToString:second] ||
        (MIN(first.length, second.length) >= 8 && ([first containsString:second] || [second containsString:first])));
}

static NSArray<NSDictionary *> *TLArtistTracks(NSDictionary *reference, NSString *country, NSTimeInterval end) {
    NSString *artistID = TLID(reference[@"artistId"]);
    NSInteger duration = TLNumber(reference[@"trackTimeMillis"]);
    if (!artistID.length || duration <= 0) return @[];
    NSURL *url = TLURL(@"https://itunes.apple.com/lookup",
                       @{@"id": artistID, @"country": country, @"entity": @"song", @"limit": @"60"});
    NSArray *rows = TLArray(TLRequest(url, nil, nil, nil, end)[@"results"]);
    NSMutableArray<NSDictionary *> *matches = [NSMutableArray array];
    NSMutableDictionary *scores = [NSMutableDictionary dictionary];
    for (id item in rows) {
        NSDictionary *song = TLDictionary(item);
        NSString *title = TLString(song[@"trackName"]);
        if (!title.length || ![TLID(song[@"artistId"]) isEqualToString:artistID]) continue;
        NSInteger delta = labs(TLNumber(song[@"trackTimeMillis"]) - duration);
        if (delta > 3500) continue;
        BOOL albumMatch = TLAlbumNamesMatch(TLString(song[@"collectionName"]), TLString(reference[@"collectionName"]));
        BOOL indexMatch = TLNumber(reference[@"trackNumber"]) > 0 &&
            TLNumber(reference[@"trackNumber"]) == TLNumber(song[@"trackNumber"]);
        NSString *identifier = TLID(song[@"trackId"]);
        if (!identifier.length) continue;
        scores[identifier] = @(100 - delta / 55 + (albumMatch ? 50 : 0) + (indexMatch ? 30 : 0));
        [matches addObject:song];
    }
    [matches sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [scores[TLID(b[@"trackId"])] compare:scores[TLID(a[@"trackId"])]];
    }];
    // These are regional variants. Source lyric alignment must still confirm the recording.
    NSMutableArray *variants = [NSMutableArray array];
    NSMutableSet *titles = [NSMutableSet set];
    for (NSDictionary *song in matches) {
        NSString *title = TLNormalize(TLString(song[@"trackName"]));
        if (!title.length || [titles containsObject:title]) continue;
        [titles addObject:title];
        [variants addObject:song];
        if (variants.count >= 3) break;
    }
    return variants;
}

static NSArray<NSDictionary *> *TLMetadata(NSDictionary *local, NSString *language, NSTimeInterval end) {
    NSMutableArray *variants = [NSMutableArray array];
    NSString *identifier = TLID(local[@"trackId"]);
    NSMutableOrderedSet *countries = [NSMutableOrderedSet orderedSetWithArray:TLStorefronts(language)];
    NSString *target = countries.firstObject;
    NSString *storefront = TLString(local[@"storefront"]);
    if (storefront.length == 2) [countries addObject:storefront.lowercaseString];
    [countries addObject:@"jp"];

    NSDictionary *regionalReference = nil;
    for (NSString *country in countries) {
        NSDictionary *row = TLCatalogSong(country, identifier, end);
        if (!row.count) continue;
        if ([country isEqualToString:target]) {
            [variants addObject:row];
            if (countries.count > 1 && ![country isEqualToString:@"us"]) {
                NSDictionary *english = TLCatalogSong(@"us", identifier, end);
                if (english.count) [variants addObject:english];
            }
        } else {
            regionalReference = row;
        }
        break;
    }
    if (regionalReference && !variants.count) {
        [variants addObjectsFromArray:TLArtistTracks(regionalReference, target, end)];
        [variants addObject:regionalReference];
    }
    NSString *collectionID = TLID(local[@"collectionId"]);
    if (!variants.count && collectionID.longLongValue > 0) {
        NSInteger duration = TLNumber(local[@"trackTimeMillis"]), track = TLNumber(local[@"trackNumber"]);
        NSInteger disc = TLNumber(local[@"discNumber"]);
        if (track > 0) {
            NSURL *url = TLURL(@"https://itunes.apple.com/lookup",
                               @{@"id": collectionID, @"country": target, @"entity": @"song"});
            for (id item in TLArray(TLRequest(url, nil, nil, nil, end)[@"results"])) {
                NSDictionary *row = TLDictionary(item);
                if (TLNumber(row[@"trackNumber"]) != track || (disc && TLNumber(row[@"discNumber"]) != disc)) continue;
                if (duration && labs(TLNumber(row[@"trackTimeMillis"]) - duration) > 5000) continue;
                [variants addObject:row];
                break;
            }
        }
    }
    [variants addObject:local];
    return variants;
}

static NSInteger TLTrackScore(NSDictionary *song, TLProvider provider, NSArray<NSDictionary *> *metadata, BOOL albumFallback) {
    NSString *title = TLString(song[@"name"]) ?: TLString(song[@"title"]) ?: TLString(song[@"songname"]);
    NSDictionary *album = TLDictionary(song[provider == TLQQ ? @"album" : @"al"] ?: song[@"album"]);
    NSArray *artists = TLArray(song[provider == TLQQ ? @"singer" : @"ar"] ?: song[@"artists"]);
    NSInteger duration = provider == TLQQ ? 1000 * TLNumber(song[@"interval"]) : TLNumber(song[@"dt"] ?: song[@"duration"]);
    NSInteger track = TLNumber(song[provider == TLQQ ? @"index_album" : @"no"]);
    NSInteger disc = TLNumber(song[provider == TLQQ ? @"index_cd" : @"cd"]);
    NSInteger highest = 0;
    for (NSDictionary *variant in metadata) {
        NSInteger score = TLNamesMatch(title, TLString(variant[@"trackName"])) ? 60 : 0;
        if (TLNamesMatch(TLString(album[@"name"]), TLString(variant[@"collectionName"]))) score += 15;
        for (id artist in artists) {
            if (TLNamesMatch(TLString(TLDictionary(artist)[@"name"]), TLString(variant[@"artistName"]))) {
                score += 30;
                break;
            }
        }
        NSInteger appleDuration = TLNumber(variant[@"trackTimeMillis"]);
        if (duration > 0 && appleDuration > 0) {
            NSInteger delta = labs(appleDuration - duration);
            score += delta <= 3500 ? 35 : delta <= 8000 ? 15 : -35;
        }
        if (albumFallback && track > 0 && track == TLNumber(variant[@"trackNumber"]) &&
            (!disc || !TLNumber(variant[@"discNumber"]) || disc == TLNumber(variant[@"discNumber"]))) score += 30;
        highest = MAX(highest, score);
    }
    return highest;
}

static void TLMergeMatches(NSMutableDictionary *combined, NSMutableIndexSet *direct, NSDictionary *matches,
                           NSIndexSet *candidateDirect) {
    [matches enumerateKeysAndObjectsUsingBlock:^(NSNumber *index, NSString *caption, BOOL *stop) {
        NSUInteger row = index.unsignedIntegerValue;
        BOOL exact = [candidateDirect containsIndex:row];
        if (!combined[index] || (exact && ![direct containsIndex:row])) {
            combined[index] = caption;
            if (exact) [direct addIndex:row];
        }
    }];
}

@interface TLProviderMatch : NSObject
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSString *> *captions;
@property (nonatomic, strong) NSMutableIndexSet *direct;
@property (nonatomic) NSUInteger originalMatches;
@property (nonatomic) NSUInteger baselineCaptions;
@end

@implementation TLProviderMatch
- (instancetype)init {
    self = [super init];
    if (self) {
        _captions = [NSMutableDictionary dictionary];
        _direct = [NSMutableIndexSet indexSet];
    }
    return self;
}
@end

static void TLTryTracks(NSArray *tracks, TLProvider provider, NSArray *metadata, TLLyricDocument *document,
                        BOOL album, NSMutableSet *seen, TLProviderMatch *best, NSTimeInterval end) {
    NSArray *ranked = [tracks sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(id a, id b) {
        NSInteger first = TLTrackScore(TLDictionary(a), provider, metadata, album);
        NSInteger second = TLTrackScore(TLDictionary(b), provider, metadata, album);
        return [@(second) compare:@(first)];
    }];
    NSUInteger tried = 0;
    for (id item in ranked) {
        if (tried == 6 || best.direct.count >= document.translatableLineCount || NSProcessInfo.processInfo.systemUptime >= end) break;
        NSDictionary *row = TLDictionary(item);
        NSString *identifier = TLID(provider == TLQQ ? row[@"mid"] ?: row[@"songmid"] : row[@"id"]);
        if (!identifier.length || [seen containsObject:identifier]) continue;
        [seen addObject:identifier];
        tried++;
        NSDictionary *lyrics = TLLRC(provider, identifier, end);
        NSIndexSet *candidateDirect = nil, *matchedLyrics = nil;
        NSDictionary *matches = [document matchOriginal:lyrics[@"original"] translation:lyrics[@"translation"]
                                          directMatches:&candidateDirect matchedLyrics:&matchedLyrics];
        if (!matches.count) continue;
        if (matchedLyrics.count > best.originalMatches ||
            (matchedLyrics.count == best.originalMatches && matches.count > best.baselineCaptions)) {
            NSMutableDictionary *captions = [matches mutableCopy];
            NSMutableIndexSet *direct = [candidateDirect mutableCopy];
            TLMergeMatches(captions, direct, best.captions, best.direct);
            best.captions = captions;
            best.direct = direct;
            best.originalMatches = matchedLyrics.count;
            best.baselineCaptions = matches.count;
        } else {
            TLMergeMatches(best.captions, best.direct, matches, candidateDirect);
        }
    }
}

static TLProviderMatch *TLFindProvider(TLProvider provider, NSArray<NSDictionary *> *metadata,
                                       TLLyricDocument *document, NSTimeInterval end) {
    TLProviderMatch *best = [TLProviderMatch new];
    NSMutableSet *seen = [NSMutableSet set];
    NSMutableSet *queries = [NSMutableSet set];
    // Preserve time for album matching even when multiple tracks share a similar title.
    NSTimeInterval trackDeadline = MIN(end, NSProcessInfo.processInfo.systemUptime + 5);
    for (NSDictionary *variant in metadata) {
        NSString *title = TLString(variant[@"trackName"]), *artist = TLString(variant[@"artistName"]);
        NSString *term = TLSearchTerm(title, artist);
        if (!term.length || [queries containsObject:term]) continue;
        [queries addObject:term];
        TLTryTracks(TLSearch(provider, term, NO, trackDeadline), provider, metadata, document,
                    NO, seen, best, trackDeadline);
        if (best.direct.count >= document.translatableLineCount || NSProcessInfo.processInfo.systemUptime >= trackDeadline) break;
    }
    [queries removeAllObjects];
    for (NSDictionary *variant in metadata) {
        if (best.captions.count >= document.translatableLineCount || NSProcessInfo.processInfo.systemUptime >= end) break;
        NSString *album = TLString(variant[@"collectionName"]), *artist = TLString(variant[@"artistName"]);
        NSString *term = TLSearchTerm(album, artist);
        if (!term.length || [queries containsObject:term]) continue;
        [queries addObject:term];
        NSArray *albums = TLSearch(provider, term, YES, end);
        if (!albums.count && artist.length) albums = TLSearch(provider, album, YES, end);
        NSUInteger tried = 0;
        for (id item in albums) {
            if (tried++ >= 2 || NSProcessInfo.processInfo.systemUptime >= end) break;
            TLTryTracks(TLAlbumTracks(provider, TLDictionary(item), end), provider, metadata, document,
                        YES, seen, best, end);
            if (best.captions.count >= document.translatableLineCount) break;
        }
    }
    return best;
}

TLLyricRender *TLTranslateLyrics(NSString *ttml, NSDictionary *local, NSDictionary *preferences,
                               BOOL legacyBacking) {
    TLLyricDocument *document = [[TLLyricDocument alloc] initWithTTML:ttml];
    if (!document) return nil;
    BOOL background = ![preferences[@"TransLyricShow"] isEqual:@"line"];
    BOOL translationFirst = [preferences[@"TransLyricOrder"] isEqual:@"translation"];
    NSString *language = [document.language.lowercaseString componentsSeparatedByString:@"-"].firstObject;
    if ([language isEqualToString:@"zh"] || [language isEqualToString:@"yue"]) {
        return legacyBacking ? [document renderLegacy:@{} background:background translationFirst:translationFirst] : nil;
    }
    NSDictionary *native = [document nativeTranslations];
#if TARGET_OS_IOS
    if (@available(iOS 26.0, *)) {
        if (native.count) return nil;
    }
#endif
    NSMutableDictionary *combined = [native mutableCopy];
    NSMutableIndexSet *direct = [NSMutableIndexSet indexSet];
    for (NSNumber *index in native) [direct addIndex:index.unsignedIntegerValue];
    NSUInteger eligible = document.translatableLineCount;
    if (native.count < eligible && (TLString(local[@"trackName"]).length || TLID(local[@"trackId"]).length)) {
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        NSArray *metadata = TLMetadata(local, document.language, now + 4.5);
        NSTimeInterval end = NSProcessInfo.processInfo.systemUptime + 8;
        TLProvider preferred = [preferences[@"TransLyricSource"] isEqual:@"qq"] ? TLQQ : TLNetease;
        __block TLProviderMatch *other;
        dispatch_group_t group = dispatch_group_create();
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            other = TLFindProvider(preferred == TLQQ ? TLNetease : TLQQ, metadata, document, end);
        });
        TLProviderMatch *primary = TLFindProvider(preferred, metadata, document, end);
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        if (other.originalMatches > primary.originalMatches) {
            TLProviderMatch *swap = primary;
            primary = other;
            other = swap;
        }
        TLMergeMatches(combined, direct, primary.captions, primary.direct);
        [other.captions enumerateKeysAndObjectsUsingBlock:^(NSNumber *index, NSString *caption, BOOL *stop) {
            if (combined[index]) return;
            combined[index] = caption;
            if ([other.direct containsIndex:index.unsignedIntegerValue]) [direct addIndex:index.unsignedIntegerValue];
        }];
    }
    [document fillRepeatedLinesIn:combined directMatches:direct];
    os_log_debug(OS_LOG_DEFAULT, "TransLyric matched %lu of %lu translatable Apple Music lines",
                 (unsigned long)combined.count, (unsigned long)eligible);
    if (legacyBacking) {
        return [document renderLegacy:combined background:background translationFirst:translationFirst];
    }
    BOOL nativeBacking = background;
#if TARGET_OS_IOS
    if (@available(iOS 16.2, *)) {
        nativeBacking = background;
    } else {
        nativeBacking = NO;
    }
#endif
    NSString *updated = [document render:combined background:nativeBacking translationFirst:translationFirst];
    if (!updated) return nil;
    TLLyricRender *render = [TLLyricRender new];
    render.ttml = updated;
    return render;
}
