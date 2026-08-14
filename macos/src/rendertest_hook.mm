// Render-proof hook: rewrite real TTML to add itunes:key + a placeholder
// zh-Hans translation for every line, so we can visually confirm Apple Music
// renders injected native translations.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

static IMP g_orig = NULL;

static NSData *transformTTML(NSData *in) {
    NSError *err = nil;
    NSXMLDocument *doc = [[NSXMLDocument alloc] initWithData:in options:NSXMLNodePreserveWhitespace error:&err];
    if (!doc) { NSLog(@"[TransMusic][rt] xml parse fail: %@", err); return in; }

    NSArray *ps = [doc nodesForXPath:@"//*[local-name()='p']" error:&err];
    if (ps.count == 0) { NSLog(@"[TransMusic][rt] no <p>"); return in; }

    NSMutableArray<NSString*> *keys = [NSMutableArray array];
    NSMutableArray<NSString*> *trans = [NSMutableArray array];
    NSInteger i = 0;
    for (NSXMLElement *p in ps) {
        i++;
        NSString *key = nil;
        NSXMLNode *existing = [p attributeForName:@"itunes:key"];
        if (existing) key = existing.stringValue;
        if (!key.length) {
            key = [NSString stringWithFormat:@"L%ld", (long)i];
            NSXMLNode *a = [NSXMLNode attributeWithName:@"itunes:key" stringValue:key];
            [p addAttribute:a];
        }
        [keys addObject:key];
        [trans addObject:[NSString stringWithFormat:@"翻译测试%ld", (long)i]];
    }

    // locate iTunesMetadata element
    NSArray *metas = [doc nodesForXPath:@"//*[local-name()='iTunesMetadata']" error:&err];
    NSXMLElement *meta = metas.firstObject;
    if (!meta) { NSLog(@"[TransMusic][rt] no iTunesMetadata"); return in; }

    // remove existing <translations>
    NSArray *oldT = [meta nodesForXPath:@"*[local-name()='translations']" error:&err];
    for (NSXMLElement *t in oldT) [t detach];

    NSString *ns = @"http://music.apple.com/lyric-ttml-internal";
    NSXMLElement *translations = [[NSXMLElement alloc] initWithName:@"translations" URI:ns];
    NSXMLElement *translation = [[NSXMLElement alloc] initWithName:@"translation" URI:ns];
    [translation addAttribute:[NSXMLNode attributeWithName:@"type" stringValue:@"subtitle"]];
    [translation addAttribute:[NSXMLNode attributeWithName:@"xml:lang" stringValue:@"zh-Hans"]];
    for (NSInteger k = 0; k < keys.count; k++) {
        NSXMLElement *text = [[NSXMLElement alloc] initWithName:@"text" URI:ns];
        [text addAttribute:[NSXMLNode attributeWithName:@"for" stringValue:keys[k]]];
        [text setStringValue:trans[k]];
        [translation addChild:text];
    }
    [translations addChild:translation];
    // insert as first child of iTunesMetadata
    [meta insertChild:translations atIndex:0];

    NSData *out = [doc XMLDataWithOptions:0];
    NSString *dbg = @"/tmp/transmusic_rewritten.xml";
    [out writeToFile:dbg atomically:YES];
    NSLog(@"[TransMusic][rt] rewrote %lu lines -> %lu bytes (%@)", (unsigned long)keys.count, (unsigned long)out.length, dbg);
    return out;
}

static id tm_init(id self, SEL _cmd, id data) {
    NSData *mod = data;
    @try { mod = transformTTML((NSData *)data); }
    @catch (NSException *e) { NSLog(@"[TransMusic][rt] exc %@", e); mod = data; }
    return ((id(*)(id,SEL,id))g_orig)(self, _cmd, mod);
}

__attribute__((constructor))
static void ctor(void) {
    Class cls = objc_getClass("MSVLyricsTTMLParser");
    if (!cls) return;
    Method m = class_getInstanceMethod(cls, sel_registerName("initWithTTMLData:"));
    if (!m) return;
    g_orig = method_getImplementation(m);
    method_setImplementation(m, (IMP)tm_init);
    NSLog(@"[TransMusic][rt] hooked");
}
