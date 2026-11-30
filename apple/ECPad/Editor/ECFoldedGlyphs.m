#import "ECFoldedGlyphs.h"

BOOL ECFoldedGlyphProperties(NSAttributedString *text, NSString *key, NSString *value,
                             const NSGlyphProperty *props, const NSInteger *characterIndexes,
                             NSInteger count, NSGlyphProperty *out) {
    if (count <= 0) return NO;
    NSInteger first = characterIndexes[0];
    NSInteger last = characterIndexes[count - 1];
    if (first < 0 || last < first || (NSUInteger)last >= text.length) return NO;
    NSRange query = NSMakeRange((NSUInteger)first, (NSUInteger)(last - first + 1));
    NSRange effective = NSMakeRange(0, 0);
    id firstAttribute = [text attribute:key atIndex:(NSUInteger)first longestEffectiveRange:&effective inRange:query];
    if (effective.location == query.location && effective.length == query.length) {
        if (![firstAttribute isKindOfClass:[NSString class]] ||
            ![(NSString *)firstAttribute isEqualToString:value]) return NO;
        memcpy(out, props, sizeof(NSGlyphProperty) * (size_t)count);
        BOOL changed = NO;
        for (NSInteger glyph = 0; glyph < count; glyph++) {
            if ((props[glyph] & NSGlyphPropertyControlCharacter) == 0) {
                out[glyph] = NSGlyphPropertyNull;
                changed = YES;
            }
        }
        return changed;
    }
    __block BOOL changed = NO;
    __block NSInteger glyph = 0;
    BOOL __block copied = NO;
    [text enumerateAttribute:key inRange:query options:0
                  usingBlock:^(id _Nullable attribute, NSRange range, BOOL *stop) {
        if (![attribute isKindOfClass:[NSString class]] || ![(NSString *)attribute isEqualToString:value]) return;
        if (!copied) { memcpy(out, props, sizeof(NSGlyphProperty) * (size_t)count); copied = YES; }
        NSInteger start = (NSInteger)range.location;
        NSInteger end = (NSInteger)NSMaxRange(range);
        while (glyph < count && characterIndexes[glyph] < start) glyph++;
        for (; glyph < count && characterIndexes[glyph] < end; glyph++) {
            if ((props[glyph] & NSGlyphPropertyControlCharacter) == 0) {
                out[glyph] = NSGlyphPropertyNull;
                changed = YES;
            }
        }
        if (glyph >= count) *stop = YES;
    }];
    return changed;
}
