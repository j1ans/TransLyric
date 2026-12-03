#import <Foundation/Foundation.h>

FOUNDATION_EXPORT NSString *TLNormalize(NSString *text);
FOUNDATION_EXPORT NSString *TLString(id value);
FOUNDATION_EXPORT NSArray *TLLyricLineKey(double time, NSString *text);

@interface TLBackingCaption : NSObject
@property (nonatomic, copy) NSString *vocals;
@property (nonatomic, copy) NSString *translation;
@end

@interface TLLyricRender : NSObject
@property (nonatomic, copy) NSString *ttml;
@property (nonatomic, copy) NSDictionary<NSArray *, TLBackingCaption *> *backingCaptions;
@end

@interface TLLyricDocument : NSObject
@property (nonatomic, readonly) NSString *language;
@property (nonatomic, readonly) NSUInteger lineCount;
@property (nonatomic, readonly) NSUInteger translatableLineCount;
- (NSDictionary<NSNumber *, NSString *> *)nativeTranslations;
- (instancetype)initWithTTML:(NSString *)ttml;
- (NSDictionary<NSNumber *, NSString *> *)matchOriginal:(NSString *)original
                                            translation:(NSString *)translation
                                          directMatches:(NSIndexSet **)directMatches
                                          matchedLyrics:(NSIndexSet **)matchedLyrics;
- (void)fillRepeatedLinesIn:(NSMutableDictionary<NSNumber *, NSString *> *)translations
              directMatches:(NSIndexSet *)directMatches;
- (NSString *)render:(NSDictionary<NSNumber *, NSString *> *)translations
          background:(BOOL)background translationFirst:(BOOL)translationFirst;
- (TLLyricRender *)renderLegacy:(NSDictionary<NSNumber *, NSString *> *)translations
                     background:(BOOL)background translationFirst:(BOOL)translationFirst;
@end
