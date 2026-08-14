// Offline tester: apply the same NSXMLDocument round-trip our hook does and
// print the first <p> so we can see whether word <span>s + spacing survive.
#import <Foundation/Foundation.h>

int main(int argc, char **argv) {
    @autoreleasepool {
        NSData *in = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]];
        NSError *err = nil;
        NSXMLDocument *doc = [[NSXMLDocument alloc] initWithData:in options:NSXMLNodePreserveWhitespace error:&err];
        if (!doc) { NSLog(@"parse fail %@", err); return 1; }
        NSArray *ps = [doc nodesForXPath:@"//*[local-name()='p']" error:&err];
        NSXMLElement *meta = [[doc nodesForXPath:@"//*[local-name()='iTunesMetadata']" error:&err] firstObject];
        NSString *ns = @"http://music.apple.com/lyric-ttml-internal";
        for (NSXMLElement *t in [meta nodesForXPath:@"*[local-name()='translations']" error:&err]) [t detach];
        NSXMLElement *translations = [[NSXMLElement alloc] initWithName:@"translations" URI:ns];
        NSXMLElement *tr = [[NSXMLElement alloc] initWithName:@"translation" URI:ns];
        [tr addAttribute:[NSXMLNode attributeWithName:@"type" stringValue:@"subtitle"]];
        [tr addAttribute:[NSXMLNode attributeWithName:@"xml:lang" stringValue:@"zh-Hans"]];
        NSInteger i = 0;
        for (NSXMLElement *p in ps) {
            i++;
            NSXMLNode *k = [p attributeForName:@"itunes:key"];
            NSString *key = k.stringValue.length ? k.stringValue : [NSString stringWithFormat:@"L%ld",(long)i];
            NSXMLElement *text = [[NSXMLElement alloc] initWithName:@"text" URI:ns];
            [text addAttribute:[NSXMLNode attributeWithName:@"for" stringValue:key]];
            [text setStringValue:[NSString stringWithFormat:@"译文%ld",(long)i]];
            [tr addChild:text];
        }
        [translations addChild:tr];
        [meta insertChild:translations atIndex:0];
        NSData *out = [doc XMLDataWithOptions:0];
        [out writeToFile:@"/tmp/transmusic_roundtrip.xml" atomically:YES];
        NSString *s = [[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding];
        NSRange r = [s rangeOfString:@"<p "];
        if (r.location != NSNotFound) {
            NSString *tail = [s substringFromIndex:r.location];
            NSRange e = [tail rangeOfString:@"</p>"];
            printf("FIRST <p> AFTER ROUND-TRIP:\n%s\n", [[tail substringToIndex:e.location+4] UTF8String]);
        }
    }
    return 0;
}
