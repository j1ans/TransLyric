#import <Foundation/Foundation.h>
#import <objc/runtime.h>

static void dumpIvarsProps(FILE *f, const char *clsname) {
    Class c = objc_getClass(clsname);
    if (!c) { fprintf(f, "CLASS %s: NOT LOADED\n\n", clsname); return; }
    fprintf(f, "==== %s (super=%s) ====\n", clsname, class_getName(class_getSuperclass(c)));
    unsigned int n=0; objc_property_t *ps = class_copyPropertyList(c,&n);
    for (unsigned i=0;i<n;i++) fprintf(f, "  @prop %s : %s\n", property_getName(ps[i]), property_getAttributes(ps[i]));
    free(ps);
    unsigned int ni=0; Ivar *iv = class_copyIvarList(c,&ni);
    for (unsigned i=0;i<ni;i++) fprintf(f, "  ivar %s : %s\n", ivar_getName(iv[i]), ivar_getTypeEncoding(iv[i]));
    free(iv);
    unsigned int nm=0; Method *ms = class_copyMethodList(c,&nm);
    for (unsigned i=0;i<nm;i++) fprintf(f, "  -[%s %s]\n", clsname, sel_getName(method_getName(ms[i])));
    free(ms);
    fprintf(f, "\n");
}

__attribute__((constructor))
static void tm_init(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(3*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        FILE *f = fopen("/tmp/transmusic_introspect.log","w");
        const char *classes[] = {"MSVLyricsTTMLParser","MSVLyricsSongInfo","MSVLyricsLine",
            "MSVLyricsSection","MSVLyricsWord","MSVLyricsTextElement","MSVLyricsElement",
            "MSVLyricsTranslation","MSVLyricsTranslationText","MSVLyricsTransliteration",
            "MSVLyricsTransliterationText","MSVLyricsXMLElement", NULL};
        for (int i=0; classes[i]; i++) dumpIvarsProps(f, classes[i]);

        // Now: feed our sample TTML with a candidate <translations> block and see if it parses.
        NSData *sample = [NSData dataWithContentsOfFile:@"/tmp/transmusic_sample.xml"];
        if (sample) {
            Class P = objc_getClass("MSVLyricsTTMLParser");
            id parser = [[P alloc] performSelector:@selector(initWithTTMLData:) withObject:sample];
            fprintf(f, "==== parse candidate ====\nparser=%p\n", parser);
            // try parseWithError:
            @try {
                NSError *err=nil;
                SEL s = @selector(parseWithError:);
                if ([parser respondsToSelector:s]) {
                    NSMethodSignature *sig=[parser methodSignatureForSelector:s];
                    NSInvocation *inv=[NSInvocation invocationWithMethodSignature:sig];
                    [inv setSelector:s]; [inv setTarget:parser];
                    NSError *__autoreleasing e=nil; NSError *__autoreleasing *ep=&e; [inv setArgument:&ep atIndex:2];
                    [inv invoke];
                    BOOL ok=NO; [inv getReturnValue:&ok];
                    fprintf(f,"parseWithError ok=%d err=%s\n", ok, e?[[e description] UTF8String]:"nil");
                }
                id lines = [parser performSelector:@selector(lyricLines)];
                fprintf(f, "lyricLines count=%lu\n", (unsigned long)[lines count]);
                id info = [parser performSelector:@selector(lyricsInfo)];
                fprintf(f, "lyricsInfo=%s\n", [[info description] UTF8String]);
                // dump first line's translation-related props
                if ([lines count]>0) {
                    id ln=[lines objectAtIndex:0];
                    fprintf(f,"line0=%s\n", [[ln description] UTF8String]);
                }
            } @catch(NSException *e){ fprintf(f,"parse exc: %s\n",[[e description]UTF8String]); }
        } else {
            fprintf(f, "no sample file at /tmp/transmusic_sample.xml\n");
        }
        fclose(f);
        NSLog(@"[TransMusic][introspect] done");
    });
}
