#import <Foundation/Foundation.h>
#import <libxml/parser.h>
#import "../TLLyrics.h"

static NSString *TLFixture(NSString *timing, NSString *lines) {
    return [NSString stringWithFormat:
            @"<tt xmlns='http://www.w3.org/ns/ttml' xmlns:ttm='http://www.w3.org/ns/ttml#metadata' "
             "xmlns:itunes='http://music.apple.com/lyric-ttml-internal' itunes:timing='%@' xml:lang='en'>"
             "<body><div>%@</div></body></tt>", timing, lines];
}

static void TLTestAlignment(void) {
    NSString *input = TLFixture(@"Line",
        @"<p begin='5' end='8'>Meet me at the station before dawn</p>"
         "<p begin='8' end='11'>I will bring the lantern and wait for you</p>"
         "<p begin='11' end='12'>Na-na-na</p>"
         "<p begin='12' end='14'>The fog lifted</p>"
         "<p begin='14' end='17'>as we crossed the bridge</p>"
         "<p begin='17' end='20'>Meet me at the station before dawn</p>");
    TLLyricDocument *document = [[TLLyricDocument alloc] initWithTTML:input];
    NSString *original = @"[00:05.00]Meet me at the station"
                          "\n[00:06.50]before dawn I will bring the lantern"
                          "\n[00:09.00]and wait for you"
                          "\n[00:12.00]The fog lifted as we crossed the bridge"
                          "\n[00:17.00]Meet me at the station before dawn";
    NSString *translation = @"[00:05.00]在车站见面"
                             "\n[00:06.50]黎明前我会带来灯笼"
                             "\n[00:09.00]并等你"
                             "\n[00:12.00]我们过桥时雾散了"
                             "\n[00:17.00]黎明前在车站见我";
    NSIndexSet *direct, *matched;
    NSDictionary *captions = [document matchOriginal:original translation:translation directMatches:&direct matchedLyrics:&matched];
    NSCAssert(document.translatableLineCount == 5 && !captions[@2], @"A vocalization was counted as a translation.");
    NSCAssert(captions.count == 5 && matched.count == 5, @"Provider line boundaries dropped a matched phrase.");
    NSCAssert([captions[@3] isEqual:captions[@4]], @"A translated phrase was lost when Apple split it.");
    NSCAssert([direct containsIndex:5], @"An exact original line should retain its own translation.");
}

static void TLTestBackingVocals(void) {
    NSString *input = TLFixture(@"Word",
        @"<p begin='5' end='8'><span begin='5' end='8'>Original phrase</span>"
         "<span ttm:role='x-bg'><span begin='5' end='6'>First echo</span></span>"
         "<span ttm:role='x-bg'><span begin='6' end='7'>Second echo</span></span></p>");
    TLLyricDocument *document = [[TLLyricDocument alloc] initWithTTML:input];
    NSString *result = [document render:@{@0: @"中文译文"} background:YES translationFirst:NO];
    NSData *bytes = [result dataUsingEncoding:NSUTF8StringEncoding];
    xmlDocPtr doc = xmlReadMemory(bytes.bytes, (int)bytes.length, NULL, "UTF-8", XML_PARSE_NONET);
    NSCAssert(doc, @"Missing rendered TTML.");
    xmlNodePtr body = xmlDocGetRootElement(doc)->children;
    xmlNodePtr paragraph = body->children->children;
    xmlNodePtr original = paragraph->children;
    xmlNodePtr backing = original->next;
    NSCAssert(backing && !backing->next, @"A backing vocal spilled into the primary lyrics.");
    xmlChar *role = xmlGetNsProp(backing, BAD_CAST "role", BAD_CAST "http://www.w3.org/ns/ttml#metadata");
    NSCAssert(xmlStrEqual(role, BAD_CAST "x-bg"), @"Missing backing-vocal role.");
    xmlFree(role);
    xmlNodePtr caption = backing->last;
    NSCAssert(caption && !xmlHasProp(caption, BAD_CAST "begin") && !xmlHasProp(caption, BAD_CAST "end"),
              @"The translation acquired word timing.");
    xmlChar *text = xmlNodeGetContent(backing);
    NSString *backingText = [NSString stringWithUTF8String:(const char *)text];
    NSCAssert([backingText containsString:@"First echo"] && [backingText containsString:@"Second echo"] &&
              [backingText hasSuffix:@"\u2028中文译文"], @"Missing real backing vocals or a separate caption.");
    xmlFree(text);
    xmlFreeDoc(doc);
}

static void TLTestLegacyBackingVocals(void) {
    NSString *input = TLFixture(@"Line",
        @"<p begin='5' end='8'><span begin='5' end='6'>Original phrase</span>"
         "<span ttm:role='x-bg' begin='6' end='7'>First echo</span>"
         "<span ttm:role='x-bg' begin='7' end='8'>Second echo</span></p>"
         "<p begin='9' end='12'>Original phrase</p>"
         "<p begin='12' end='13'>Na-na-na</p>");
    TLLyricDocument *document = [[TLLyricDocument alloc] initWithTTML:input];
    TLLyricRender *render = [document renderLegacy:@{@0: @"第一句", @1: @"重复句", @2: @"语气词"}
                                       background:YES translationFirst:NO];
    TLBackingCaption *first = render.backingCaptions[TLLyricLineKey(5, @"Original phrase")];
    TLBackingCaption *repeated = render.backingCaptions[TLLyricLineKey(9, @"Original phrase")];
    NSCAssert(render.backingCaptions.count == 2, @"A vocalization acquired a caption.");
    NSCAssert([first.translation isEqualToString:@"第一句"] && [repeated.translation isEqualToString:@"重复句"],
              @"Repeated lines lost their own translations.");
    NSCAssert([first.vocals isEqualToString:@"First echo\nSecond echo"], @"The backing vocals were merged with a translation.");
    NSCAssert(![render.ttml containsString:@"x-bg"] && ![render.ttml containsString:@"第一句"],
              @"A backing vocal or caption leaked into the main lyric.");
    NSCAssert([render.ttml containsString:@"timing=\"Line\""] &&
              [render.ttml containsString:@"begin=\"5\" end=\"6\">Original phrase"],
              @"The primary lyric lost its timing.");

    document = [[TLLyricDocument alloc] initWithTTML:input];
    render = [document renderLegacy:@{@0: @"第一句"} background:YES translationFirst:YES];
    first = render.backingCaptions[TLLyricLineKey(5, @"第一句\u2028Original phrase")];
    NSCAssert([render.ttml containsString:@"第一句\u2028<span"] && first.vocals.length && !first.translation,
              @"Translation-first order dropped the backing vocals.");
}

int main(void) {
    @autoreleasepool {
        TLTestAlignment();
        TLTestBackingVocals();
        TLTestLegacyBackingVocals();
        puts("Lyric alignment and backing-vocal checks passed.");
    }
    return 0;
}
