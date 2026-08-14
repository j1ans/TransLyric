// Development-only hook: dump every TTML blob that Music parses, so we can see
// the exact schema (timing attributes, roles, native translation markup).
// Swizzles -[MSVLyricsTTMLParser initWithTTMLData:].
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

static IMP g_origInitWithData = NULL;
static int g_counter = 0;

static id tm_initWithTTMLData(id self, SEL _cmd, id data) {
    @try {
        NSData *d = (NSData *)data;
        NSString *dir = @"/tmp/transmusic_ttml";
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *path = [NSString stringWithFormat:@"%@/ttml_%d_%ld.xml", dir, g_counter++, (long)[d length]];
        [d writeToFile:path atomically:YES];
        NSLog(@"[TransMusic][dump] wrote %lu bytes -> %@", (unsigned long)[d length], path);
    } @catch (NSException *e) {
        NSLog(@"[TransMusic][dump] exception: %@", e);
    }
    return ((id(*)(id, SEL, id))g_origInitWithData)(self, _cmd, data);
}

__attribute__((constructor))
static void tm_init(void) {
    NSLog(@"[TransMusic][dump] constructor");
    Class cls = objc_getClass("MSVLyricsTTMLParser");
    if (!cls) { NSLog(@"[TransMusic][dump] MSVLyricsTTMLParser not found"); return; }
    SEL sel = sel_registerName("initWithTTMLData:");
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) { NSLog(@"[TransMusic][dump] method not found"); return; }
    g_origInitWithData = method_getImplementation(m);
    method_setImplementation(m, (IMP)tm_initWithTTMLData);
    NSLog(@"[TransMusic][dump] hooked initWithTTMLData:");
}
