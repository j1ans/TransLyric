#import <Foundation/Foundation.h>
#import "TLLyrics.h"

// Metadata uses iTunes Search API field names so storefront variants can be ranked together.
FOUNDATION_EXPORT TLLyricRender *TLTranslateLyrics(NSString *ttml, NSDictionary *metadata, NSDictionary *preferences,
                                                 BOOL legacyBacking);
