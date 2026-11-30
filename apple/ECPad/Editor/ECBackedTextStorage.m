#import "ECBackedTextStorage.h"

static NSCharacterSet *ECStructureCharacters(void) {
    static NSCharacterSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ set = [NSCharacterSet characterSetWithCharactersInString:@"#`~\n\r"]; });
    return set;
}

static NSCharacterSet *ECLineBreaks(void) {
    static NSCharacterSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ set = [NSCharacterSet characterSetWithCharactersInString:@"\n\r"]; });
    return set;
}

/// True when replacing `range` of `text` with `str` could change which lines are headings.
static BOOL ECEditTouchesHeadings(NSString *text, NSRange range, NSString *str) {
    NSUInteger length = text.length;
    if (range.location == 0 && range.length == length) return YES;
    NSCharacterSet *structure = ECStructureCharacters();
    if (str.length > 0 && [str rangeOfCharacterFromSet:structure].location != NSNotFound) return YES;
    if (range.length > 0 && [text rangeOfCharacterFromSet:structure options:0 range:range].location != NSNotFound) return YES;
    // Within one line: does that line start with heading or fence markup?
    NSRange previous = [text rangeOfCharacterFromSet:ECLineBreaks() options:NSBackwardsSearch range:NSMakeRange(0, range.location)];
    NSUInteger index = previous.location == NSNotFound ? 0 : NSMaxRange(previous);
    for (NSUInteger spaces = 0; index < length && spaces <= 3; index++, spaces++) {
        unichar c = [text characterAtIndex:index];
        if (c == ' ') continue;
        return c == '#' || c == '`' || c == '~';
    }
    return NO;
}

@implementation ECBackedTextStorage {
    NSMutableAttributedString *_backing;
    NSUInteger _headingEditCount;
}

- (NSUInteger)headingEditCount { return _headingEditCount; }

- (instancetype)init {
    if ((self = [super init])) {
        _backing = [[NSMutableAttributedString alloc] init];
    }
    return self;
}

- (NSMutableAttributedString *)backing { return _backing; }

- (NSString *)string { return _backing.string; }

- (NSDictionary<NSAttributedStringKey, id> *)attributesAtIndex:(NSUInteger)location effectiveRange:(nullable NSRangePointer)range {
    return [_backing attributesAtIndex:location effectiveRange:range];
}

- (void)replaceCharactersInRange:(NSRange)range withString:(NSString *)str {
    if (ECEditTouchesHeadings(_backing.string, range, str)) _headingEditCount++;
    [self beginEditing];
    [_backing replaceCharactersInRange:range withString:str];
    [self didReplaceCharactersInRange:range replacementLength:(NSInteger)str.length];
    [self edited:NSTextStorageEditedCharacters range:range changeInLength:(NSInteger)str.length - (NSInteger)range.length];
    [self endEditing];
}

- (void)setAttributes:(nullable NSDictionary<NSAttributedStringKey, id> *)attrs range:(NSRange)range {
    [self beginEditing];
    [_backing setAttributes:attrs range:range];
    [self edited:NSTextStorageEditedAttributes range:range changeInLength:0];
    [self endEditing];
}

- (BOOL)fixesAttributesLazily { return YES; }

- (void)didReplaceCharactersInRange:(NSRange)range replacementLength:(NSInteger)length {}

@end
