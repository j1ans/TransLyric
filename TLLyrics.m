#import "TLLyrics.h"
#import <libxml/parser.h>
#import <libxml/tree.h>
#import <math.h>

NSString *TLString(id value) {
    return [value isKindOfClass:NSString.class] ? value : nil;
}

NSString *TLNormalize(NSString *text) {
    NSLocale *locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    NSString *folded = [[text precomposedStringWithCompatibilityMapping]
        stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch
                            locale:locale];
    return [[folded componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet]
        componentsJoinedByString:@""] ?: @"";
}

NSArray *TLLyricLineKey(double time, NSString *text) {
    return @[@(llround(time * 1000)), TLNormalize(text)];
}

@implementation TLBackingCaption
@end

@implementation TLLyricRender
@end

@interface TLLine : NSObject
@property (nonatomic) double time;
@property (nonatomic) double endTime;
@property (nonatomic) NSUInteger index;
@property (nonatomic) BOOL skipTranslation;
@property (nonatomic) xmlNodePtr node;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *key;
@property (nonatomic, copy) NSString *translation;
@property (nonatomic, copy) NSString *translationKey;
@property (nonatomic) xmlNodePtr inlineTranslation;
@end
@implementation TLLine
@end

static NSString *TLXMLString(xmlChar *bytes) {
    NSString *text = bytes ? [NSString stringWithUTF8String:(const char *)bytes] : nil;
    xmlFree(bytes);
    return text;
}

static BOOL TLNodeIs(xmlNodePtr node, const char *name) {
    return node && node->type == XML_ELEMENT_NODE && xmlStrEqual(node->name, BAD_CAST name);
}

static NSString *TLRole(xmlNodePtr node) {
    return TLXMLString(xmlGetNsProp(node, BAD_CAST "role", BAD_CAST "http://www.w3.org/ns/ttml#metadata"));
}

static BOOL TLBackground(xmlNodePtr node) {
    return [TLRole(node) isEqualToString:@"x-bg"];
}

static xmlNsPtr TLAttributeNamespace(xmlNodePtr node, const char *name) {
    for (xmlAttrPtr attribute = node->properties; attribute; attribute = attribute->next) {
        if (xmlStrEqual(attribute->name, BAD_CAST name)) return attribute->ns;
    }
    return NULL;
}

static NSString *TLAttribute(xmlNodePtr node, const char *name) {
    for (xmlAttrPtr attribute = node->properties; attribute; attribute = attribute->next) {
        if (xmlStrEqual(attribute->name, BAD_CAST name)) {
            return TLXMLString(xmlNodeListGetString(node->doc, attribute->children, 1));
        }
    }
    return nil;
}

static NSString *TLContent(xmlNodePtr node) {
    NSMutableString *text = [NSMutableString string];
    for (xmlNodePtr child = node->children; child; child = child->next) {
        if (child->type == XML_TEXT_NODE || child->type == XML_CDATA_SECTION_NODE) {
            [text appendString:TLXMLString(xmlNodeGetContent(child)) ?: @""];
        } else if (child->type == XML_ELEMENT_NODE) {
            NSString *role = TLRole(child);
            if (role && [@[@"x-bg", @"x-translation", @"x-roman", @"x-transliteration"] containsObject:role]) continue;
            [text appendString:TLNodeIs(child, "br") ? @" " : TLContent(child)];
        }
    }
    return text;
}

static double TLTime(NSString *value) {
    if (!value.length) return NAN;
    NSArray<NSString *> *parts = [value componentsSeparatedByString:@":"];
    if (parts.count > 3) return NAN;
    if (parts.count == 1 && [value hasSuffix:@"ms"]) {
        return [[value substringToIndex:value.length - 2] doubleValue] / 1000;
    }
    if (parts.count == 1 && [value hasSuffix:@"s"]) parts = @[[value substringToIndex:value.length - 1]];
    double time = 0;
    for (NSString *part in parts) {
        NSScanner *scanner = [NSScanner scannerWithString:part];
        double amount;
        if (![scanner scanDouble:&amount] || !scanner.isAtEnd || amount < 0 || !isfinite(amount)) return NAN;
        time = time * 60 + amount;
    }
    return time;
}

static BOOL TLVocalization(NSString *text) {
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pattern = [NSRegularExpression regularExpressionWithPattern:
            @"^(?:o+h+|o{2,}|a+h+|ha+h?|u+h+|m{2,}|h+m+|yeah+|yea+h|wo+w|whoa+|woa+h|na+|la+|da+|doo+|[ラナルフウアオァォー]+)+$"
                                                            options:0 error:nil];
    });
    return [pattern firstMatchInString:text options:0 range:NSMakeRange(0, text.length)] != nil;
}

static BOOL TLAdjacentEcho(NSString *text, double time, TLLine *previous) {
    if (!previous || previous.skipTranslation || !isfinite(previous.endTime) ||
        fabs(time - previous.endTime) > 0.2) return NO;
    NSArray<NSString *> *words = [[[text lowercaseString]
        componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    if (words.count < 4 || words.count % 2 != 0) return NO;
    // A repeated tail immediately after the preceding lyric is an echo of that lyric.
    NSUInteger midpoint = words.count / 2;
    NSString *first = TLNormalize([[words subarrayWithRange:NSMakeRange(0, midpoint)] componentsJoinedByString:@" "]);
    NSString *second = TLNormalize([[words subarrayWithRange:NSMakeRange(midpoint, midpoint)] componentsJoinedByString:@" "]);
    return first.length >= 5 && [first isEqualToString:second] &&
           previous.key.length > first.length && [previous.key hasSuffix:first];
}

static void TLCollect(xmlNodePtr node, NSMutableArray<TLLine *> *lines) {
    for (xmlNodePtr current = node; current && lines.count < 600; current = current->next) {
        if (TLNodeIs(current, "p")) {
            NSString *text = TLContent(current);
            NSString *key = TLNormalize(text);
            double time = TLTime(TLXMLString(xmlGetProp(current, BAD_CAST "begin")));
            if (!key.length || !isfinite(time)) continue;
            TLLine *line = [TLLine new];
            line.node = current;
            line.time = time;
            line.endTime = TLTime(TLXMLString(xmlGetProp(current, BAD_CAST "end")));
            line.index = lines.count;
            line.key = key;
            line.skipTranslation = TLVocalization(key) || TLAdjacentEcho(text, time, lines.lastObject);
            line.translationKey = TLAttribute(current, "key");
            [lines addObject:line];
        } else if (TLNodeIs(current, "body") || TLNodeIs(current, "div")) {
            TLCollect(current->children, lines);
        }
    }
}

static NSString *TLBaseLanguage(NSString *tag) {
    return [[tag.lowercaseString componentsSeparatedByString:@"-"] firstObject];
}

static NSInteger TLLanguagePriority(NSString *language, NSString *originalLanguage) {
    if (!language.length) return 1;
    NSString *base = TLBaseLanguage(language);
    if ([base isEqualToString:TLBaseLanguage(originalLanguage)]) return 0;
    if ([base isEqualToString:@"zh"]) {
        NSString *tag = language.lowercaseString;
        return [tag containsString:@"hant"] || [tag hasPrefix:@"zh-tw"] || [tag hasPrefix:@"zh-hk"] ? 80 : 100;
    }
    NSInteger priority = 60;
    for (NSString *preferred in NSLocale.preferredLanguages) {
        if ([base isEqualToString:TLBaseLanguage(preferred)]) return MAX(priority, 2);
        priority--;
    }
    return 0;
}

static void TLCollectNative(xmlNodePtr node, NSString *language, NSMutableDictionary *texts,
                            NSMutableDictionary *priorities) {
    for (xmlNodePtr current = node; current; current = current->next) {
        if (current->type != XML_ELEMENT_NODE) continue;
        if (TLNodeIs(current, "translation")) {
            NSString *tag = TLXMLString(xmlGetNsProp(current, BAD_CAST "lang", BAD_CAST XML_XML_NAMESPACE));
            NSInteger priority = TLLanguagePriority(tag, language);
            if (!priority) continue;
            for (xmlNodePtr entry = current->children; entry; entry = entry->next) {
                if (!TLNodeIs(entry, "text")) continue;
                NSString *key = TLAttribute(entry, "for");
                NSString *text = [TLContent(entry) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (key.length && text.length && priority > [priorities[key] integerValue]) {
                    texts[key] = text;
                    priorities[key] = @(priority);
                }
            }
        } else {
            TLCollectNative(current->children, language, texts, priorities);
        }
    }
}

static NSArray<TLLine *> *TLParseLRC(NSString *lrc) {
    if (!lrc.length || lrc.length > 200000) return @[];
    static NSRegularExpression *tags, *offsetTag, *entities, *furigana;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tags = [NSRegularExpression regularExpressionWithPattern:@"\\[(\\d{1,3}:\\d{2}(?:[.:]\\d{1,3})?)\\]" options:0 error:nil];
        offsetTag = [NSRegularExpression regularExpressionWithPattern:@"\\[offset:([+-]?\\d+)\\]" options:NSRegularExpressionCaseInsensitive error:nil];
        entities = [NSRegularExpression regularExpressionWithPattern:@"&#(x[0-9a-fA-F]+|[0-9]+);" options:0 error:nil];
        furigana = [NSRegularExpression regularExpressionWithPattern:
            @"(?<=\\p{Han})[（(][ぁ-ゖァ-ヺー]+[）)]" options:0 error:nil];
    });
    NSTextCheckingResult *offsetMatch = [offsetTag firstMatchInString:lrc options:0 range:NSMakeRange(0, lrc.length)];
    double offset = offsetMatch ? [[lrc substringWithRange:[offsetMatch rangeAtIndex:1]] doubleValue] / 1000 : 0;
    NSMutableArray<TLLine *> *lines = [NSMutableArray array];
    [lrc enumerateLinesUsingBlock:^(NSString *row, BOOL *stop) {
        NSUInteger end = 0;
        NSMutableArray<NSNumber *> *times = [NSMutableArray array];
        for (NSTextCheckingResult *match in [tags matchesInString:row options:0 range:NSMakeRange(0, row.length)]) {
            if (match.range.location != end) break;
            end = NSMaxRange(match.range);
            NSString *tag = [row substringWithRange:[match rangeAtIndex:1]];
            NSRange lastColon = [tag rangeOfString:@":" options:NSBackwardsSearch];
            if ([tag rangeOfString:@":"].location != lastColon.location) {
                tag = [tag stringByReplacingCharactersInRange:lastColon withString:@"."];
            }
            double seconds = TLTime(tag);
            if (isfinite(seconds)) [times addObject:@(seconds - offset)];
        }
        if (!times.count) return;
        NSMutableString *text = [[[row substringFromIndex:end]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] mutableCopy];
        NSDictionary *named = @{@"&apos;": @"'", @"&quot;": @"\"", @"&lt;": @"<", @"&gt;": @">", @"&nbsp;": @" "};
        for (NSString *entity in named) {
            [text replaceOccurrencesOfString:entity withString:named[entity] options:NSLiteralSearch range:NSMakeRange(0, text.length)];
        }
        for (NSTextCheckingResult *match in [[entities matchesInString:text options:0 range:NSMakeRange(0, text.length)]
                                              reverseObjectEnumerator]) {
            NSString *digits = [text substringWithRange:[match rangeAtIndex:1]];
            BOOL hex = [digits hasPrefix:@"x"];
            unsigned long value = strtoul((hex ? [digits substringFromIndex:1] : digits).UTF8String, NULL, hex ? 16 : 10);
            if (value < 0x20 || value > 0x10ffff || (value >= 0xd800 && value <= 0xdfff) || (value >= 0xfffe && value <= 0xffff)) continue;
            UTF32Char code = (UTF32Char)value;
            NSString *character = [[NSString alloc] initWithBytes:&code length:sizeof(code) encoding:NSUTF32LittleEndianStringEncoding];
            if (character) [text replaceCharactersInRange:match.range withString:character];
        }
        [text replaceOccurrencesOfString:@"&amp;" withString:@"&" options:NSLiteralSearch range:NSMakeRange(0, text.length)];
        NSString *withoutFurigana = [furigana stringByReplacingMatchesInString:text options:0
                                                                         range:NSMakeRange(0, text.length) withTemplate:@""];
        NSString *key = TLNormalize(withoutFurigana);
        if (!key.length || key.length > 512) return;
        for (NSNumber *time in times) {
            TLLine *line = [TLLine new];
            line.time = time.doubleValue;
            line.key = key;
            line.text = text;
            line.skipTranslation = TLVocalization(key);
            [lines addObject:line];
            if (lines.count == 600) { *stop = YES; break; }
        }
    }];
    [lines sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(TLLine *a, TLLine *b) {
        return [@(a.time) compare:@(b.time)];
    }];
    return lines;
}

static void TLPairTranslations(NSArray<TLLine *> *original, NSArray<TLLine *> *translations) {
    NSUInteger next = 0;
    for (NSUInteger i = 0; i < original.count && next < translations.count; i++) {
        TLLine *line = original[i];
        while (next + 1 < translations.count && translations[next + 1].time <= line.time) next++;
        NSUInteger closest = next;
        if (next + 1 < translations.count && fabs(translations[next + 1].time - line.time) < fabs(translations[next].time - line.time)) {
            closest++;
        }
        TLLine *candidate = translations[closest];
        double delta = fabs(candidate.time - line.time);
        if (delta > 0.65 || (i + 1 < original.count && fabs(candidate.time - original[i + 1].time) + 0.005 < delta)) continue;
        if (![candidate.key isEqualToString:line.key]) line.translation = candidate.text;
        next = closest + 1;
    }
}

static double TLOffset(NSArray<TLLine *> *apple, NSArray<TLLine *> *source) {
    NSMutableDictionary<NSString *, NSNumber *> *unique = [NSMutableDictionary dictionary];
    for (TLLine *line in source) {
        if (line.key.length >= 5) unique[line.key] = unique[line.key] ? @(NAN) : @(line.time);
    }
    NSMutableArray<NSNumber *> *offsets = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (TLLine *line in apple) {
        NSNumber *time = unique[line.key];
        if (time && isfinite(time.doubleValue) && ![seen containsObject:line.key]) {
            [seen addObject:line.key];
            double delta = line.time - time.doubleValue;
            if (fabs(delta) <= 30) [offsets addObject:@(delta)];
        }
    }
    [offsets sortUsingSelector:@selector(compare:)];
    return offsets.count >= 2 ? offsets[offsets.count / 2].doubleValue : 0;
}

static BOOL TLSimilar(NSString *a, NSString *b) {
    if ([a isEqualToString:b]) return YES;
    if (a.length < 10 || b.length < 10 || a.length > 256 || b.length > 256) return NO;
    NSUInteger allowed = MAX(a.length, b.length) / 7;
    if (MAX(a.length, b.length) - MIN(a.length, b.length) > allowed) return NO;
    uint16_t previous[257], current[257];
    for (NSUInteger j = 0; j <= b.length; j++) previous[j] = (uint16_t)j;
    for (NSUInteger i = 1; i <= a.length; i++) {
        current[0] = (uint16_t)i;
        unichar character = [a characterAtIndex:i - 1];
        for (NSUInteger j = 1; j <= b.length; j++) {
            uint16_t replacement = previous[j - 1] + (character != [b characterAtIndex:j - 1]);
            current[j] = MIN(MIN(previous[j], current[j - 1]) + 1, replacement);
        }
        memcpy(previous, current, (b.length + 1) * sizeof(uint16_t));
    }
    return previous[b.length] <= allowed;
}

static const NSUInteger TLGroupLimit = 4;

static NSArray<NSArray<NSString *> *> *TLGroupKeys(NSArray<TLLine *> *lines) {
    NSMutableArray *groups = [NSMutableArray arrayWithCapacity:lines.count];
    for (NSUInteger start = 0; start < lines.count; start++) {
        NSMutableArray *variants = [NSMutableArray arrayWithCapacity:TLGroupLimit];
        NSMutableString *joined = [NSMutableString string];
        for (NSUInteger count = 0; count < TLGroupLimit; count++) {
            NSUInteger index = start + count;
            if (index >= lines.count || fabs(lines[index].time - lines[start].time) > 16) {
                [variants addObject:@""];
            } else {
                [joined appendString:lines[index].key];
                [variants addObject:[joined copy]];
            }
        }
        [groups addObject:variants];
    }
    return groups;
}

static void TLAssignCaption(TLLine *line, NSString *text, BOOL exact,
                            NSMutableDictionary<NSNumber *, NSString *> *result, NSMutableIndexSet *direct) {
    NSString *key = TLNormalize(text);
    if (!key.length || TLSimilar(line.key, key)) return;
    result[@(line.index)] = text;
    if (exact) [direct addIndex:line.index];
}

static TLLine *TLContainingPhrase(TLLine *line, NSArray<TLLine *> *source, double time) {
    if (line.key.length < 5) return nil;
    TLLine *best = nil;
    double bestDistance = 5.0;
    for (NSUInteger i = 0; i < source.count; i++) {
        TLLine *candidate = source[i];
        if (!candidate.translation.length || candidate.key.length > line.key.length * 3 ||
            ![candidate.key containsString:line.key]) continue;
        double distance = fabs(candidate.time - time);
        if (i + 1 < source.count && time > source[i + 1].time + 0.75) continue;
        if (distance < bestDistance) {
            best = candidate;
            bestDistance = distance;
        }
    }
    return best;
}

static void TLAssignGroup(NSArray<TLLine *> *apple, NSUInteger i, NSUInteger aCount,
                          NSArray<TLLine *> *source, NSUInteger j, NSUInteger sCount,
                          NSMutableDictionary<NSNumber *, NSString *> *result, NSMutableIndexSet *direct) {
    if (aCount == 1 && sCount == 1) {
        TLAssignCaption(apple[i], source[j].translation, [apple[i].key isEqualToString:source[j].key], result, direct);
        return;
    }
    double totalApple = 0, totalSource = 0;
    for (NSUInteger a = 0; a < aCount; a++) totalApple += apple[i + a].key.length;
    for (NSUInteger s = 0; s < sCount; s++) totalSource += source[j + s].key.length;

    // Compare normalized phrase ranges. Give each available caption to the Apple fragment
    // it covers most closely, then reuse the whole phrase when it cannot be split safely.
    NSMutableArray<NSMutableOrderedSet<NSString *> *> *mapped = [NSMutableArray array];
    for (NSUInteger a = 0; a < aCount; a++) [mapped addObject:[NSMutableOrderedSet orderedSet]];
    NSString *nearest[4] = { nil };
    double nearestOverlap[4] = { 0 };
    double sourceStart = 0;
    for (NSUInteger s = 0; s < sCount; s++) {
        TLLine *entry = source[j + s];
        double sourceEnd = sourceStart + entry.key.length / totalSource;
        if (entry.translation.length) {
            double appleStart = 0, maxOverlap = 0;
            NSUInteger best = 0;
            for (NSUInteger a = 0; a < aCount; a++) {
                double appleEnd = appleStart + apple[i + a].key.length / totalApple;
                double overlap = MIN(appleEnd, sourceEnd) - MAX(appleStart, sourceStart);
                if (overlap > maxOverlap) {
                    maxOverlap = overlap;
                    best = a;
                }
                if (overlap > nearestOverlap[a]) {
                    nearestOverlap[a] = overlap;
                    nearest[a] = entry.translation;
                }
                appleStart = appleEnd;
            }
            [mapped[best] addObject:entry.translation];
        }
        sourceStart = sourceEnd;
    }
    for (NSUInteger a = 0; a < aCount; a++) {
        NSString *text = mapped[a].count ? [mapped[a].array componentsJoinedByString:@" "] : nearest[a];
        TLAssignCaption(apple[i + a], text, NO, result, direct);
    }
}

static xmlNodePtr TLBackingVocal(xmlNodePtr paragraph) {
    xmlNodePtr backing = NULL;
    for (xmlNodePtr child = paragraph->children, next = NULL; child; child = next) {
        next = child->next;
        if (!TLNodeIs(child, "span") || !TLBackground(child)) continue;
        // Music reads one backing-vocal container per row. Any later containers are treated as primary text.
        if (!backing) {
            backing = child;
            continue;
        }
        xmlAddChild(backing, xmlNewText(BAD_CAST "\u2028"));
        while (child->children) {
            xmlNodePtr vocal = child->children;
            xmlUnlinkNode(vocal);
            xmlAddChild(backing, vocal);
        }
        xmlUnlinkNode(child);
        xmlFreeNode(child);
    }
    return backing;
}

static void TLAddBackingCaption(xmlNodePtr paragraph, xmlNsPtr metadata, NSString *text) {
    xmlNodePtr backing = TLBackingVocal(paragraph);
    if (backing) {
        text = [@"\u2028" stringByAppendingString:text];
    } else {
        backing = xmlNewChild(paragraph, paragraph->ns, BAD_CAST "span", NULL);
        xmlSetNsProp(backing, metadata, BAD_CAST "role", BAD_CAST "x-bg");
        for (const char **name = (const char *[]){"begin", "end", NULL}; *name; name++) {
            xmlChar *time = xmlGetProp(paragraph, BAD_CAST *name);
            if (time) {
                xmlSetProp(backing, BAD_CAST *name, time);
                xmlFree(time);
            }
        }
    }
    // Music reads only child spans as backing text. Without word timing the caption has no karaoke sweep.
    xmlNodePtr caption = xmlNewChild(backing, paragraph->ns, BAD_CAST "span", NULL);
    xmlAddChild(caption, xmlNewText(BAD_CAST text.UTF8String));
}

static void TLAddInlineCaption(xmlNodePtr paragraph, NSString *text, BOOL translationFirst) {
    NSString *lineText = translationFirst ? [text stringByAppendingString:@"\u2028"]
                                           : [@"\u2028" stringByAppendingString:text];
    xmlNodePtr caption = xmlNewText(BAD_CAST lineText.UTF8String);
    if (translationFirst && paragraph->children) {
        xmlAddPrevSibling(paragraph->children, caption);
    } else {
        xmlAddChild(paragraph, caption);
    }
}

static void TLRemoveInlineTranslation(TLLine *line) {
    if (!line.inlineTranslation) return;
    xmlUnlinkNode(line.inlineTranslation);
    xmlFreeNode(line.inlineTranslation);
    line.inlineTranslation = NULL;
}

static NSString *TLSerialize(xmlDocPtr document) {
    xmlChar *bytes = NULL;
    int length = 0;
    xmlDocDumpMemoryEnc(document, &bytes, &length, "UTF-8");
    NSString *ttml = bytes && length > 0 ? [[NSString alloc] initWithBytes:bytes length:(NSUInteger)length
                                                                 encoding:NSUTF8StringEncoding] : nil;
    xmlFree(bytes);
    return ttml;
}

static void TLKeepLineHighlight(xmlNodePtr paragraph) {
    // The word renderer expects a primary word. Using the line start for both boundaries
    // keeps a line-timed original as a single highlight instead of inventing a word-by-word sweep.
    xmlChar *begin = xmlGetProp(paragraph, BAD_CAST "begin");
    if (!begin) return;
    for (xmlNodePtr child = paragraph->children, next = NULL; child; child = next) {
        next = child->next;
        if (child->type != XML_TEXT_NODE && child->type != XML_CDATA_SECTION_NODE) continue;
        NSString *part = TLXMLString(xmlNodeGetContent(child));
        if (![part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) continue;
        xmlNodePtr phrase = xmlNewNode(paragraph->ns, BAD_CAST "span");
        xmlSetProp(phrase, BAD_CAST "begin", begin);
        xmlSetProp(phrase, BAD_CAST "end", begin);
        xmlReplaceNode(child, phrase);
        xmlAddChild(phrase, child);
    }
    xmlFree(begin);
}

@interface TLLyricDocument ()
@property (nonatomic, copy) NSString *language;
@property (nonatomic, strong) NSArray<TLLine *> *lines;
@end

@implementation TLLyricDocument {
    xmlDocPtr _document;
}

- (instancetype)initWithTTML:(NSString *)ttml {
    self = [super init];
    NSData *bytes = [ttml dataUsingEncoding:NSUTF8StringEncoding];
    if (!self || !bytes.length || bytes.length > 1000000) return nil;
    _document = xmlReadMemory(bytes.bytes, (int)bytes.length, NULL, "UTF-8",
                              XML_PARSE_NONET | XML_PARSE_NOERROR | XML_PARSE_NOWARNING);
    if (!_document || _document->intSubset || _document->extSubset) return nil;
    xmlNodePtr root = xmlDocGetRootElement(_document);
    if (!TLNodeIs(root, "tt")) return nil;
    _language = TLXMLString(xmlNodeGetLang(root));
    NSMutableArray *lines = [NSMutableArray array];
    TLCollect(root->children, lines);
    _lines = [lines copy];
    return _lines.count ? self : nil;
}

- (void)dealloc {
    if (_document) xmlFreeDoc(_document);
}

- (NSUInteger)lineCount {
    return self.lines.count;
}

- (NSUInteger)translatableLineCount {
    NSUInteger count = 0;
    for (TLLine *line in self.lines) if (!line.skipTranslation) count++;
    return count;
}

- (NSDictionary<NSNumber *, NSString *> *)nativeTranslations {
    NSMutableDictionary *texts = [NSMutableDictionary dictionary];
    NSMutableDictionary *priorities = [NSMutableDictionary dictionary];
    xmlNodePtr root = xmlDocGetRootElement(_document);
    for (xmlNodePtr child = root->children; child; child = child->next) {
        if (TLNodeIs(child, "head")) TLCollectNative(child->children, self.language, texts, priorities);
    }
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    [self.lines enumerateObjectsUsingBlock:^(TLLine *line, NSUInteger index, BOOL *stop) {
        if (line.skipTranslation) return;
        NSString *text = line.translationKey.length ? texts[line.translationKey] : nil;
        NSInteger priority = line.translationKey.length ? [priorities[line.translationKey] integerValue] : 0;
        for (xmlNodePtr child = line.node->children; child; child = child->next) {
            if (!TLNodeIs(child, "span") || ![TLRole(child) isEqualToString:@"x-translation"]) continue;
            NSString *tag = TLXMLString(xmlGetNsProp(child, BAD_CAST "lang", BAD_CAST XML_XML_NAMESPACE));
            NSInteger inlinePriority = TLLanguagePriority(tag, self.language);
            NSString *inlineText = [TLContent(child) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (inlineText.length && inlinePriority > 0) {
                line.inlineTranslation = child;
                if (inlinePriority >= priority) {
                    text = inlineText;
                    priority = inlinePriority;
                }
            }
        }
        if (text.length && ![TLNormalize(text) isEqualToString:line.key]) result[@(index)] = text;
    }];
    return result;
}

- (NSDictionary<NSNumber *, NSString *> *)matchOriginal:(NSString *)original
                                            translation:(NSString *)translation
                                          directMatches:(NSIndexSet **)directMatches
                                          matchedLyrics:(NSIndexSet **)matchedLyrics {
    NSPredicate *singable = [NSPredicate predicateWithBlock:^BOOL(TLLine *line, NSDictionary *bindings) {
        return !line.skipTranslation;
    }];
    NSArray<TLLine *> *apple = [self.lines filteredArrayUsingPredicate:singable];
    NSArray<TLLine *> *source = [TLParseLRC(original) filteredArrayUsingPredicate:singable];
    NSArray<TLLine *> *translated = TLParseLRC(translation);
    if (directMatches) *directMatches = NSIndexSet.indexSet;
    if (matchedLyrics) *matchedLyrics = NSIndexSet.indexSet;
    if (!apple.count || !source.count || !translated.count) return @{};
    TLPairTranslations(source, translated);

    double offset = TLOffset(apple, source);
    NSArray *appleGroups = TLGroupKeys(apple), *sourceGroups = TLGroupKeys(source);
    NSUInteger rows = apple.count + 1, columns = source.count + 1;
    NSUInteger cells = rows * columns;
    NSMutableData *scores = [NSMutableData dataWithLength:cells * sizeof(float)];
    NSMutableData *steps = [NSMutableData dataWithLength:cells];
    float *score = scores.mutableBytes;
    uint8_t *step = steps.mutableBytes;

    // Match consecutive lyric fragments across providers while keeping the shared playback order.
    for (NSUInteger i = 1; i < rows; i++) {
        for (NSUInteger j = 1; j < columns; j++) {
            NSUInteger index = i * columns + j;
            if (score[index - 1] > score[index - columns]) {
                score[index] = score[index - 1];
                step[index] = 2;
            } else {
                score[index] = score[index - columns];
                step[index] = 1;
            }
            for (NSUInteger aCount = 1; aCount <= MIN(i, TLGroupLimit); aCount++) {
                NSUInteger aStart = i - aCount;
                NSString *aText = appleGroups[aStart][aCount - 1];
                if (!aText.length) continue;
                double elapsed = apple[aStart].time - offset;
                for (NSUInteger sCount = 1; sCount <= MIN(j, TLGroupLimit); sCount++) {
                    NSUInteger sStart = j - sCount;
                    double delta = fabs(elapsed - source[sStart].time);
                    if (delta > 6) continue;
                    NSString *sText = sourceGroups[sStart][sCount - 1];
                    if (!sText.length) continue;
                    BOOL exact = [aText isEqualToString:sText];
                    if (!exact && (delta > 3.5 || !TLSimilar(aText, sText))) continue;
                    float reward = (exact ? 4.5f : 3.4f) * MIN(aCount, sCount)
                                 + 1.7f * (MAX(aCount, sCount) - MIN(aCount, sCount))
                                 - 0.3f * delta;
                    float proposal = score[aStart * columns + sStart] + reward;
                    if (proposal > score[index]) {
                        score[index] = proposal;
                        step[index] = (uint8_t)((aCount << 4) | sCount);
                    }
                }
            }
        }
    }

    NSUInteger anchors = 0, i = apple.count, j = source.count;
    NSMutableDictionary<NSNumber *, NSString *> *result = [NSMutableDictionary dictionary];
    NSMutableIndexSet *direct = [NSMutableIndexSet indexSet];
    NSMutableIndexSet *matched = [NSMutableIndexSet indexSet];
    while (i && j) {
        uint8_t move = step[i * columns + j];
        if (move == 1) { i--; continue; }
        if (move == 2) { j--; continue; }
        NSUInteger aCount = move >> 4, sCount = move & 0xf;
        i -= aCount;
        j -= sCount;
        for (NSUInteger a = 0; a < aCount; a++) [matched addIndex:apple[i + a].index];
        TLAssignGroup(apple, i, aCount, source, j, sCount, result, direct);
        anchors += aCount;
    }

    NSUInteger minimum = MIN(apple.count, MAX((NSUInteger)3, (apple.count + 3) / 4));
    if (anchors < minimum) return @{};

    // A verified recording can use the same words from a different chorus or release.
    NSMutableDictionary<NSString *, NSMutableArray<TLLine *> *> *sourcesByKey = [NSMutableDictionary dictionary];
    for (TLLine *line in source) {
        if (!line.translation.length) continue;
        if (!sourcesByKey[line.key]) sourcesByKey[line.key] = [NSMutableArray array];
        [sourcesByKey[line.key] addObject:line];
    }
    for (TLLine *line in apple) {
        if ([direct containsIndex:line.index]) continue;
        TLLine *nearest = nil;
        for (TLLine *candidate in sourcesByKey[line.key]) {
            double distance = fabs(candidate.time - line.time + offset);
            if (!nearest || distance < fabs(nearest.time - line.time + offset)) nearest = candidate;
        }
        if (nearest) {
            [matched addIndex:line.index];
            TLAssignCaption(line, nearest.translation, YES, result, direct);
        }
        if (!result[@(line.index)]) {
            TLLine *phrase = TLContainingPhrase(line, source, line.time - offset);
            if (phrase) {
                [matched addIndex:line.index];
                TLAssignCaption(line, phrase.translation, NO, result, direct);
            }
        }
    }
    if (directMatches) *directMatches = [direct copy];
    if (matchedLyrics) *matchedLyrics = [matched copy];
    return result;
}

- (void)fillRepeatedLinesIn:(NSMutableDictionary<NSNumber *, NSString *> *)translations
              directMatches:(NSIndexSet *)directMatches {
    NSMutableDictionary<NSString *, NSMutableArray<TLLine *> *> *matched = [NSMutableDictionary dictionary];
    for (TLLine *line in self.lines) {
        if (line.skipTranslation || !translations[@(line.index)]) continue;
        if (!matched[line.key]) matched[line.key] = [NSMutableArray array];
        [matched[line.key] addObject:line];
    }
    for (TLLine *line in self.lines) {
        if (line.skipTranslation || translations[@(line.index)]) continue;
        TLLine *nearest = nil;
        for (TLLine *candidate in matched[line.key]) {
            BOOL isDirect = [directMatches containsIndex:candidate.index];
            BOOL nearestDirect = nearest && [directMatches containsIndex:nearest.index];
            if (!nearest || (isDirect && !nearestDirect) ||
                (isDirect == nearestDirect && fabs(candidate.time - line.time) < fabs(nearest.time - line.time))) {
                nearest = candidate;
            }
        }
        if (nearest) translations[@(line.index)] = translations[@(nearest.index)];
    }
}

- (NSString *)render:(NSDictionary<NSNumber *, NSString *> *)translations
          background:(BOOL)background translationFirst:(BOOL)translationFirst {
    if (!translations.count) return nil;
    xmlNodePtr root = xmlDocGetRootElement(_document);
    BOOL useBacking = background && !translationFirst;
    xmlNsPtr metadata = xmlSearchNsByHref(_document, root, BAD_CAST "http://www.w3.org/ns/ttml#metadata");
    if (!metadata && useBacking) {
        const xmlChar *prefix = BAD_CAST "ttm";
        if (xmlSearchNs(_document, root, prefix)) prefix = BAD_CAST "tlmeta";
        metadata = xmlNewNs(root, BAD_CAST "http://www.w3.org/ns/ttml#metadata", prefix);
    }
    __block BOOL added = NO;
    [translations enumerateKeysAndObjectsUsingBlock:^(NSNumber *index, NSString *text, BOOL *stop) {
        if (index.unsignedIntegerValue >= self.lines.count) return;
        TLLine *line = self.lines[index.unsignedIntegerValue];
        NSString *key = TLNormalize(text);
        if (line.skipTranslation || !key.length || TLSimilar(line.key, key)) return;
        xmlNodePtr paragraph = line.node;
        TLRemoveInlineTranslation(line);
        if (useBacking && metadata) {
            TLAddBackingCaption(paragraph, metadata, text);
        } else {
            TLAddInlineCaption(paragraph, text, translationFirst);
        }
        added = YES;
    }];
    if (!added) return nil;
    NSString *timing = TLAttribute(root, "timing");
    if (useBacking && metadata && ![timing.lowercaseString isEqualToString:@"word"]) {
        // iOS renders backing vocals inline for Line documents. The Word renderer has a dedicated row.
        xmlNsPtr timingNamespace = TLAttributeNamespace(root, "timing");
        if (!timing.length) {
            const xmlChar *uri = BAD_CAST "http://music.apple.com/lyric-ttml-internal";
            timingNamespace = xmlSearchNsByHref(_document, root, uri);
            if (!timingNamespace) {
                const xmlChar *prefix = xmlSearchNs(_document, root, BAD_CAST "itunes") ?
                    BAD_CAST "tlitunes" : BAD_CAST "itunes";
                timingNamespace = xmlNewNs(root, uri, prefix);
            }
        }
        xmlSetNsProp(root, timingNamespace, BAD_CAST "timing", BAD_CAST "Word");
        for (TLLine *line in self.lines) TLKeepLineHighlight(line.node);
    }
    return TLSerialize(_document);
}

- (TLLyricRender *)renderLegacy:(NSDictionary<NSNumber *, NSString *> *)translations
                     background:(BOOL)background translationFirst:(BOOL)translationFirst {
    BOOL styleTranslation = background && !translationFirst;
    BOOL changed = NO;
    NSMutableDictionary *captions = [NSMutableDictionary dictionary];
    for (TLLine *line in self.lines) {
        NSString *translation = translations[@(line.index)];
        NSString *key = TLNormalize(translation);
        if (line.skipTranslation || !key.length || TLSimilar(line.key, key)) translation = nil;

        // The legacy parser includes x-bg spans in the primary text. Keep them with the caption instead.
        NSMutableArray<NSString *> *vocals = [NSMutableArray array];
        for (xmlNodePtr child = line.node->children, next = NULL; child; child = next) {
            next = child->next;
            if (!TLNodeIs(child, "span") || !TLBackground(child)) continue;
            NSString *text = [TLContent(child) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (text.length) [vocals addObject:text];
            xmlUnlinkNode(child);
            xmlFreeNode(child);
            changed = YES;
        }
        if (translation) {
            if (line.inlineTranslation) {
                TLRemoveInlineTranslation(line);
                changed = YES;
            }
            if (!styleTranslation) {
                TLAddInlineCaption(line.node, translation, translationFirst);
                changed = YES;
            }
        }
        if (vocals.count || (styleTranslation && translation)) {
            TLBackingCaption *caption = [TLBackingCaption new];
            caption.vocals = vocals.count ? [vocals componentsJoinedByString:@"\n"] : nil;
            caption.translation = styleTranslation ? translation : nil;
            captions[TLLyricLineKey(line.time, TLContent(line.node))] = caption;
        }
    }
    if (!changed && !captions.count) return nil;
    TLLyricRender *render = [TLLyricRender new];
    render.ttml = changed ? TLSerialize(_document) : nil;
    if (changed && !render.ttml) return nil;
    render.backingCaptions = captions;
    return render;
}
@end
