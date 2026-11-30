#import <TargetConditionals.h>
#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#else
#import <UIKit/UIKit.h>
#endif

NS_ASSUME_NONNULL_BEGIN

/// Glyph properties for a folded excerpts block (`MarkdownLayoutManager`'s glyph delegate):
/// every glyph of a character whose `key` attribute equals `value` (the highlighter's
/// `.mdHidden` = "folded") becomes NSGlyphPropertyNull, so TextKit neither typesets nor draws
/// it; control glyphs (line breaks) keep their properties, so each folded line stays a line
/// (`foldedLineHeight` tall). A 70k-character transcript then costs almost no layout. In
/// Objective-C because it runs once per generated glyph, which unoptimized Swift makes slow.
/// Writes `count` properties to `out` and returns YES only when some glyph changed.
BOOL ECFoldedGlyphProperties(NSAttributedString *text, NSString *key, NSString *value,
                             const NSGlyphProperty *props, const NSInteger *characterIndexes,
                             NSInteger count, NSGlyphProperty *out);

NS_ASSUME_NONNULL_END
