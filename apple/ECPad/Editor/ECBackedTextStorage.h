#import <TargetConditionals.h>
#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#else
#import <UIKit/UIKit.h>
#endif

NS_ASSUME_NONNULL_BEGIN

/// The NSTextStorage primitives in Objective-C over a plain
/// NSMutableAttributedString. TextKit calls `attributesAtIndex:effectiveRange:`
/// thousands of times per keystroke; overridden in Swift, every call converted
/// the attribute dictionary to `[NSAttributedString.Key: Any]` and back, which
/// was most of the cost of typing. `MarkdownTextStorage` (Swift) subclasses this
/// and adds highlighting in `processEditing`.
@interface ECBackedTextStorage : NSTextStorage

/// The characters and attributes; the highlighter styles it directly.
@property (nonatomic, readonly) NSMutableAttributedString *backing;

- (instancetype)init NS_DESIGNATED_INITIALIZER;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

/// Bumped by every character edit that could add, remove or change a heading: one
/// replacing everything, inserting or deleting `#`, a backtick, a tilde or a line
/// break, or editing within a line that starts (after up to three spaces) with one of
/// those (headings and code fences). Cheap per keystroke: it scans only the edit and,
/// for edits inside one line, back to that line's start. Observers (the journal's
/// "today has a heading" cache) compare it instead of re-reading the note.
@property (nonatomic, readonly) NSUInteger headingEditCount;

/// Called after every character replacement, inside the editing bracket.
- (void)didReplaceCharactersInRange:(NSRange)range replacementLength:(NSInteger)length NS_SWIFT_NAME(didReplaceCharacters(in:replacementLength:));

@end

NS_ASSUME_NONNULL_END
