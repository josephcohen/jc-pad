//
// EDITOR LOOK: every attribute the writing surface uses.
// The native counterpart of `src/components/editor/markdownStyle.ts`.
//
//  - Markup is HIDDEN everywhere (clear, zero-width): #, *, _, ~, >, backticks, fences, link brackets + URLs.
//    Never revealed on click: toggling widths reflows the line and reads as a jump.
//    List bullets / task boxes are hidden too and drawn by the layout manager; numbers stay (dimmed).
//  - H1/H2/H3 (H4-6 = body size) bold in `mdHeading`; the `#`s scale with the heading.
//  - ***bold italic*** / **bold** / *italic* / ~~strike~~ / `inline code` / [links](url) / <autolinks>.
//  - Blockquotes: indented, `mdQuoteFg`, with a left rule drawn by `MarkdownLayoutManager`.
//  - Lists: fixed gutter per level, a drawn bullet or task box, dimmed numbers, hanging indent.
//  - Thematic breaks (---, ***, ___): hidden, drawn as a hairline by the layout manager.
//  - Fenced code blocks: monospace on a rounded `mdCodeblockBg` panel (also drawn by the layout manager).
//  - A `**Supporting excerpts**` or meeting-note `**Full transcript**` line followed by quotes
//    folds them (collapsed on open; display only).
//  - A paragraph that is exactly one image (`![alt](path)`) hides it all and reserves the picture's
//    height (`EditorImages.block`); the layout manager draws the picture there.
//
// Values come from `Theme` (Theme.swift), its editor sizes, spacing and face from the
// writer's `TypographyPreferences` (a change swaps in a new highlighter:
// `MarkdownTextStorage.replaceHighlighter`). Colors are dynamic, so light/dark
// switches never need a re-highlight.
//
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension NSAttributedString.Key {
    /// Block background drawn by `MarkdownLayoutManager`: "code" or "quote".
    static let mdBlock = NSAttributedString.Key("ECPad.mdBlock")
    /// On every character of a line: true when a code fence is still open after this line.
    static let mdFenceOpen = NSAttributedString.Key("ECPad.mdFenceOpen")
    /// On every hidden markup character: its `HiddenKind` raw value (see HiddenMarkup.swift).
    static let mdHidden = NSAttributedString.Key("ECPad.mdHidden")
    /// On a hidden list prefix: the marker `MarkdownLayoutManager` draws in its place ("bullet", "task", "done").
    static let mdListMarker = NSAttributedString.Key("ECPad.mdListMarker")
    /// On a "Supporting excerpts" label line: `MarkdownHighlighter.Excerpts` state (the chevron and fold follow it).
    static let mdExcerpts = NSAttributedString.Key("ECPad.mdExcerpts")
    /// On `==text==`'s words: drawn as a highlight by `MarkdownLayoutManager` (never a background attribute).
    static let mdHighlight = NSAttributedString.Key("ECPad.mdHighlight")
    /// On `` `code` ``'s visible characters: drawn as a rounded pill by `MarkdownLayoutManager` (never `.backgroundColor`).
    static let mdInlineCode = NSAttributedString.Key("ECPad.mdInlineCode")
    /// On an excerpt box's line once its inset is applied (a restyle of the box never adds it twice).
    static let mdExcerptInset = NSAttributedString.Key("ECPad.mdExcerptInset")
}

final class MarkdownHighlighter {
    enum Block {
        static let code = "code"
        static let quote = "quote"
        static let rule = "rule"
    }

    enum ListMarker {
        static let bullet = "bullet"
        static let task = "task"
        static let done = "done"
    }

    /// A "Supporting excerpts" label's fold state (not persisted: every load starts collapsed).
    enum Excerpts {
        static let collapsed = "collapsed"
        static let expanded = "expanded"
    }

    /// Lines that start foldable source blocks (Claude summaries and meeting notes end with one).
    static let excerptsLabel = "**Supporting excerpts**"
    static let meetingTranscriptLabel = TranscriptFold.meetingLabel

    let theme: Theme
    /// Wide-pane optical margins: top-level list markers, fold chevrons and plain blockquote rules
    /// hang in the left margin so prose, headings, lists and quotes share one left spine.
    let opticalMargins: Bool
    /// Dark appearance active: opens prose tracking subtly to counter OLED halation on `#000000`.
    let isDark: Bool
    /// The note's pictures (sizes for image paragraphs); set by `MarkdownTextStorage`. Without
    /// it an image paragraph reserves a placeholder's height.
    var images: EditorImages?
    /// Pipe-table measurement, shared with the text storage so horizontal offsets survive redraws.
    var tables: EditorTables?
    /// The text storage's excerpt boxes (kept through every edit). Without it (a highlighter on
    /// its own text) the boxes touching a pass are found by searching the text.
    var excerptBoxes: ExcerptBoxIndex?
    /// The one table explicitly opened as raw Markdown until its caret leaves.
    var rawTableRange: NSRange?
    private let bodyFont: PlatformFont
    private let tabularBodyFont: PlatformFont
    private let codeBlockFont: PlatformFont
    private let colors: (fg: PlatformColor, markup: PlatformColor, heading: PlatformColor, strong: PlatformColor,
                         link: PlatformColor, linkUnderline: PlatformColor, url: PlatformColor, codeFg: PlatformColor, codeBg: PlatformColor,
                         quote: PlatformColor, hr: PlatformColor, listMarker: PlatformColor, taskDone: PlatformColor)
    private var fontCache: [String: PlatformFont] = [:]
    private lazy var hiddenFont: PlatformFont = PlatformFont.systemFont(ofSize: 0.01)
    private var headingFonts: [Int: PlatformFont] = [:]

    init(theme: Theme = .standard, opticalMargins: Bool = false, isDark: Bool = false) {
        self.theme = theme
        self.opticalMargins = opticalMargins
        self.isDark = isDark
        bodyFont = theme.editorFont(size: theme.editorSize)
        tabularBodyFont = Theme.tabularDigits(bodyFont)
        codeBlockFont = theme.codeFont(size: theme.editorSize * theme.codeSize)
        colors = (theme.editorFg.platform, theme.mdMarkup.platform, theme.mdHeading.platform, theme.mdStrong.platform,
                  theme.mdLink.platform, theme.mdLinkUnderline.platform, theme.mdUrl.platform, theme.mdCodeFg.platform, theme.mdCodeBg.platform,
                  theme.mdQuoteFg.platform, theme.mdHr.platform, theme.mdListMarker.platform, theme.mdTaskDoneFg.platform)
    }

    func didReplaceCharacters(in range: NSRange, replacementLength: Int) {
        guard let raw = rawTableRange else { return }
        let delta = replacementLength - range.length
        if NSMaxRange(range) <= raw.location {
            rawTableRange = NSRange(location: raw.location + delta, length: raw.length)
        } else if range.location < NSMaxRange(raw) {
            rawTableRange = NSRange(location: raw.location, length: max(0, raw.length + delta))
        }
    }

    /// Attributes for plain body text (also the text view's typing attributes).
    var baseAttributes: [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: colors.fg,
                                                    .paragraphStyle: bodyParagraph, .ligature: 1]
        let track = theme.proseTracking(dark: isDark, font: bodyFont)
        if track != 0 { attrs[.tracking] = track }
        return attrs
    }

    /// Selection can inherit the preceding heading's typing attributes even though the
    /// empty paragraph has already been highlighted as body. Its first character is body
    /// text too; do not carry a heading font or its space above into the insertion.
    /// Fenced code and folded paragraphs keep their own treatment.
    func bodyTypingAttributes(at index: Int, in text: NSAttributedString, string source: NSString) -> [NSAttributedString.Key: Any]? {
        guard index >= 0, index <= text.length else { return nil }
        let paragraph = source.paragraphRange(for: NSRange(location: index, length: 0))
        guard source.substring(with: paragraph).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if paragraph.length > 0 {
            guard text.attribute(.mdBlock, at: paragraph.location, effectiveRange: nil) == nil,
                  text.attribute(.mdHidden, at: paragraph.location, effectiveRange: nil) == nil else { return nil }
        } else if index > 0, text.attribute(.mdFenceOpen, at: index - 1, effectiveRange: nil) as? Bool == true {
            return nil
        }
        return baseAttributes
    }

    /// Right after a heading's hidden `# ` prefix, typing is in the heading's font. The text views
    /// copy their typing attributes from the character before the caret, here the hidden prefix
    /// (a clear 0.01 pt font); at the end of a note no visible character is left to size the caret
    /// from, so it shrank to a dot (iPhone) or body height (Mac) until the first letter arrived.
    func headingTypingAttributes(at index: Int, in text: NSAttributedString, string source: NSString) -> [NSAttributedString.Key: Any]? {
        guard index > 0, index <= text.length,
              text.attribute(.mdHidden, at: index - 1, effectiveRange: nil) as? String == HiddenKind.prefix.rawValue,
              text.attribute(.mdBlock, at: index - 1, effectiveRange: nil) == nil else { return nil }
        let start = source.paragraphRange(for: NSRange(location: index - 1, length: 0)).location
        let line = source.substring(with: NSRange(location: start, length: index - start))
        guard Self.firstNonSpace(line) == "#", let m = Self.match(Self.heading, line),
              NSMaxRange(m.range) == (line as NSString).length else { return nil }
        let level = m.range(at: 1).length
        let font = headingFont(level)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colors.heading,
                                                    .paragraphStyle: headingParagraph(level), .ligature: 1]
        let track = theme.headingTracking(level, font: font, dark: isDark)
        if track != 0 { attrs[.tracking] = track }
        return attrs
    }
    /// Built once: every line starts from these.
    private lazy var baseAttributesCached = baseAttributes

    // MARK: - Paragraph styles

    private static func naturalLineHeight(_ font: PlatformFont) -> CGFloat {
        #if os(macOS)
        font.ascender - font.descender + font.leading
        #else
        font.lineHeight
        #endif
    }

    /// The height TextKit gives a line of `font` without its leading, measured once per font by
    /// laying out one character (`defaultLineHeight(for:)` rounds up and ascender − descender +
    /// leading counts leading the editor's lines drop; either would grow lines with text). Set as
    /// the paragraph's minimum, a line whose every glyph is hidden (an empty `- ` item or `# `
    /// title: 0.01 pt glyphs) keeps the height its text would have (within the font's leading,
    /// under a point) instead of collapsing to a few points with the bullet or the caret squashed
    /// into them; lines with text are exactly as tall as before.
    private static func layoutLineHeight(_ font: PlatformFont) -> CGFloat {
        let key = "\(font.fontName)|\(font.pointSize)"
        if let h = lineHeights[key] { return h }
        let storage = NSTextStorage(string: "X", attributes: [.font: font])
        let manager = NSLayoutManager()
        manager.usesFontLeading = false
        let container = NSTextContainer(size: CGSize(width: 1000, height: 1000))
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let h = manager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil).height
        lineHeights[key] = h
        return h
    }
    nonisolated(unsafe) private static var lineHeights: [String: CGFloat] = [:]

    /// Paragraph style giving `font` a CSS-like line-height of `multiple`.
    private func paragraph(_ font: PlatformFont, lineHeight multiple: CGFloat, configure: (NSMutableParagraphStyle) -> Void = { _ in }) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = max(0, font.pointSize * multiple - Self.naturalLineHeight(font))
        p.minimumLineHeight = Self.layoutLineHeight(font)
        p.lineBreakStrategy = [.pushOut]
        configure(p)
        return p
    }

    /// Space after a written paragraph (body, list item, quote): the writer's paragraph spacing.
    private var spaceAfter: CGFloat { (bodyFont.pointSize * theme.editorParagraphSpacing).rounded() }

    private lazy var bodyParagraph = paragraph(bodyFont, lineHeight: theme.editorLineHeight) { [spaceAfter] in $0.paragraphSpacing = spaceAfter }
    /// A blank line: a body line without the paragraph spacing (the same style when that is 0).
    private lazy var blankParagraph = spaceAfter > 0 ? paragraph(bodyFont, lineHeight: theme.editorLineHeight) : bodyParagraph
    /// A blank line right after another blank line (every blank line with Blank Line Height
    /// Half): shorter, so runs of blank lines don't balloon.
    private lazy var blankRunParagraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        let h = (bodyFont.pointSize * theme.editorLineHeight * theme.blankRunScale).rounded()
        p.minimumLineHeight = h
        p.maximumLineHeight = h
        return p
    }()
    /// A folded excerpts line: every glyph is hidden, so the line collapses to `foldedLineHeight`.
    private lazy var foldedParagraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = theme.foldedLineHeight
        p.maximumLineHeight = theme.foldedLineHeight
        return p
    }()
    /// The label line: indented one list gutter (or flush when optical margins hang the chevron).
    private var excerptsLabelParagraph: NSParagraphStyle {
        let gutter = opticalMargins ? 0 : bodyFont.pointSize * theme.listIndent
        return listParagraph(first: gutter, head: gutter, spacing: spaceAfter)
    }
    /// An excerpt box's “From …” line: the UI font, small (it reads as the box's caption).
    private lazy var excerptSourceFont: PlatformFont = theme.uiPlatformFont(theme.uiSizeSm)

    /// The excerpt boxes (`ExcerptBox`) touching `styled`: the storage's (`excerptBoxes`), or, on a
    /// text of its own, the box holding its start and those whose marker lies inside it.
    private func excerptBoxes(touching styled: NSRange, in ns: NSString) -> [NSRange] {
        if let excerptBoxes { return excerptBoxes.boxes(touching: styled) }
        guard ns.range(of: ExcerptBox.marker, options: [.literal, .caseInsensitive]).location != NSNotFound else { return [] }
        var boxes: [NSRange] = []
        if let box = ExcerptBox.range(containing: styled.location, in: ns) { boxes.append(box) }
        var search = styled
        while search.length > 0 {
            let found = ns.range(of: ExcerptBox.marker, options: [.literal, .caseInsensitive], range: search)
            guard found.location != NSNotFound else { break }
            if let box = ExcerptBox.range(containing: found.location, in: ns), !boxes.contains(box) { boxes.append(box) }
            search = NSRange(location: NSMaxRange(found), length: NSMaxRange(search) - NSMaxRange(found))
        }
        return boxes
    }

    /// `boxes`, each restyled as one callout: every line inset by `excerptPad` both sides, so
    /// prose, the `From …` line, tables and pictures (`imageParagraph`'s `MarkdownLayoutManager.imageRect`)
    /// share one inner edge; a quote line's own indent (room for the rule a box does not draw) is
    /// replaced, not added to. The `From …` line comes last, small and muted with the box's bottom
    /// padding. Returns the range now styled.
    private func styleExcerptBoxes(_ text: NSMutableAttributedString, _ ns: NSString, boxes: [NSRange], styled: NSRange) -> NSRange {
        var result = styled
        let pad = theme.excerptPad
        for box in boxes where text.attribute(.mdBlock, at: box.location, effectiveRange: nil) as? String == Block.quote {
            var location = box.location
            while location < NSMaxRange(box) {
                let paragraph = NSIntersectionRange(ns.paragraphRange(for: NSRange(location: location, length: 0)), box)
                guard paragraph.length > 0 else { break }
                location = NSMaxRange(ns.paragraphRange(for: NSRange(location: location, length: 0)))
                guard text.attribute(.mdImage, at: paragraph.location, effectiveRange: nil) == nil,
                      let current = text.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle,
                      let style = current.mutableCopy() as? NSMutableParagraphStyle else { continue }
                if text.attribute(.mdExcerptInset, at: paragraph.location, effectiveRange: nil) == nil {
                    let own = style.headIndent == quoteIndent && style.firstLineHeadIndent == quoteIndent ? quoteIndent : 0
                    style.headIndent += pad - own
                    style.firstLineHeadIndent += pad - own
                }
                style.tailIndent = -pad
                let line = ns.substring(with: paragraph)
                if ExcerptBox.isSourceLine(line) {
                    style.paragraphSpacing = pad
                    ns.enumerateSubstrings(in: paragraph, options: .byComposedCharacterSequences) { _, range, _, _ in
                        guard text.attribute(.mdHidden, at: range.location, effectiveRange: nil) == nil else { return }
                        text.addAttribute(.font, value: self.excerptSourceFont, range: range)
                    }
                }
                let full = ns.paragraphRange(for: NSRange(location: paragraph.location, length: 0))
                text.addAttributes([.paragraphStyle: style, .mdExcerptInset: true], range: full)
                // The content in the note's own ink (a plain quote's is muted); the source line stays muted.
                if !ExcerptBox.isSourceLine(line) {
                    text.enumerateAttribute(.foregroundColor, in: paragraph, options: []) { value, range, _ in
                        if (value as? PlatformColor) == self.colors.quote { text.addAttribute(.foregroundColor, value: self.colors.fg, range: range) }
                    }
                }
            }
            result = NSUnionRange(result, box)
        }
        return result
    }
    /// A quoted line's indent: room for the rule beside it (0 when optical margins hang the rule).
    private var quoteIndent: CGFloat { opticalMargins ? 0 : theme.space5 + theme.quoteRuleWidth }
    private lazy var quoteParagraph = paragraph(bodyFont, lineHeight: theme.editorLineHeight) { [quoteIndent, spaceAfter] p in
        p.firstLineHeadIndent = quoteIndent
        p.headIndent = quoteIndent
        p.paragraphSpacing = spaceAfter
    }
    private lazy var codeParagraph = paragraph(codeBlockFont, lineHeight: theme.codeLineHeight) { [theme] p in
        p.lineBreakStrategy = []
        p.firstLineHeadIndent = theme.space4
        p.headIndent = theme.space4
        p.tailIndent = -theme.space4
    }
    private var headingParagraphs: [Int: NSParagraphStyle] = [:]
    private var listParagraphs: [String: NSParagraphStyle] = [:]
    private var imageParagraphs: [CGFloat: NSParagraphStyle] = [:]
    private var tableParagraphs: [CGFloat: NSParagraphStyle] = [:]

    /// An image paragraph: exactly as tall as the picture plus `editorImageSpacing` above and below.
    private func imageParagraph(_ pictureHeight: CGFloat) -> NSParagraphStyle {
        let h = pictureHeight.rounded() + 2 * theme.editorImageSpacing
        if let p = imageParagraphs[h] { return p }
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = h
        p.maximumLineHeight = h
        imageParagraphs[h] = p
        return p
    }

    private func tableParagraph(_ tableHeight: CGFloat) -> NSParagraphStyle {
        let height = tableHeight.rounded(.up) + 2 * theme.tableSpacing
        if let paragraph = tableParagraphs[height] { return paragraph }
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = height
        paragraph.maximumLineHeight = height
        tableParagraphs[height] = paragraph
        return paragraph
    }

    private func headingFont(_ level: Int) -> PlatformFont {
        if let f = headingFonts[level] { return f }
        let scale = [1: theme.h1Size, 2: theme.h2Size, 3: theme.h3Size][level] ?? theme.h4Size
        let f = withTraits(theme.editorFont(size: theme.editorSize * scale), bold: true, italic: false)
        headingFonts[level] = f
        return f
    }

    private func headingParagraph(_ level: Int) -> NSParagraphStyle {
        if let p = headingParagraphs[level] { return p }
        let font = headingFont(level)
        let p = paragraph(font, lineHeight: theme.headingLineHeight) { [theme] p in
            p.paragraphSpacingBefore = font.pointSize * theme.headingSpaceBefore
            p.paragraphSpacing = font.pointSize * theme.headingSpaceAfter
        }
        headingParagraphs[level] = p
        return p
    }

    /// Minimum vertical rhythm after each list item so consecutive multi-line bullets don't collide.
    private var listSpaceAfter: CGFloat { max(spaceAfter, (bodyFont.pointSize * theme.listItemSpacing).rounded()) }

    /// List item: wrapped lines hang at `head`; the first line starts at `first`.
    private func listParagraph(first: CGFloat, head: CGFloat, spacing: CGFloat? = nil) -> NSParagraphStyle {
        let after = spacing ?? listSpaceAfter
        let key = "\(first.rounded())|\(head.rounded())|\(after)"
        if let p = listParagraphs[key] { return p }
        let p = paragraph(bodyFont, lineHeight: theme.editorLineHeight) {
            $0.firstLineHeadIndent = first.rounded()
            $0.headIndent = head.rounded()
            $0.paragraphSpacing = after
        }
        listParagraphs[key] = p
        return p
    }

    // MARK: - Font traits

    private func withTraits(_ font: PlatformFont, bold: Bool, italic: Bool) -> PlatformFont {
        let key = "\(font.fontName)|\(font.pointSize)|\(bold)|\(italic)"
        if let f = fontCache[key] { return f }
        var result = font
        #if os(macOS)
        if bold { result = NSFontManager.shared.convert(result, toHaveTrait: .boldFontMask) }
        if italic { result = NSFontManager.shared.convert(result, toHaveTrait: .italicFontMask) }
        // System designs (New York, SF Pro, SF Mono) the font manager can't convert: ask the descriptor.
        var missing = NSFontDescriptor.SymbolicTraits()
        if bold && !result.fontDescriptor.symbolicTraits.contains(.bold) { missing.insert(.bold) }
        if italic && !result.fontDescriptor.symbolicTraits.contains(.italic) { missing.insert(.italic) }
        if !missing.isEmpty {
            let d = result.fontDescriptor.withSymbolicTraits(result.fontDescriptor.symbolicTraits.union(missing))
            result = NSFont(descriptor: d, size: font.pointSize) ?? result
        }
        #else
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if let d = font.fontDescriptor.withSymbolicTraits(traits) { result = UIFont(descriptor: d, size: font.pointSize) }
        #endif
        fontCache[key] = result
        return result
    }

    private func addTraits(_ text: NSMutableAttributedString, _ range: NSRange, bold: Bool = false, italic: Bool = false) {
        text.enumerateAttribute(.font, in: range) { value, r, _ in
            guard let font = value as? PlatformFont else { return }
            text.addAttribute(.font, value: withTraits(font, bold: bold, italic: italic), range: r)
        }
    }

    // MARK: - Patterns

    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    /// Characters every inline pattern needs at least one of.
    private static let inlineMarkers = CharacterSet(charactersIn: "`[<*_~=")
    private static let fence = re(#"^\s{0,3}(```|~~~)"#)
    private static let hr = re(#"^\s{0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
    /// A heading needs the space after its `#`s: a bare `#` or `##` (mid-typing, or an empty
    /// heading) stays visible text, so nothing typed vanishes and the line doesn't resize per `#`.
    private static let heading = re(#"^\s{0,3}(#{1,6})[ \t]+"#)
    private static let closingHashes = re(#"[ \t]+#+[ \t]*$"#)
    private static let quote = re(#"^\s{0,3}(?:>[ \t]?)+"#)
    private static let list = re(#"^([ \t]*)(?:([-+*])|(\d{1,9}[.)]))[ \t]+(?:\[([ xX])\][ \t]+)?"#)
    private static let codeSpan = re(#"(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    private static let link = re(#"(!?)(\[)([^\]\n]*)(\]\()([^)\n]*)(\))"#)
    private static let autolink = re(#"(<)(https?://[^>\s]+)(>)"#)
    private static let boldItalic = re(#"(\*\*\*|___)(?=\S)(.+?)(?<=\S)\1"#)
    private static let bold = re(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private static let italicStar = re(#"(?<![*\w])(\*)(?![\s*])(.+?)(?<![\s*])(\*)(?![*\w])"#)
    private static let italicUnderscore = re(#"(?<![_\w])(_)(?![\s_])(.+?)(?<![\s_])(_)(?![_\w])"#)
    private static let strike = re(#"(~~)(?=\S)(.+?)(?<=\S)(~~)"#)
    private static let highlight = re(#"(==)(?=\S)(.+?)(?<=\S)(==)"#)

    private static func match(_ r: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        r.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }

    // MARK: - Highlighting

    /// Re-style the paragraphs touched by `range`, continuing past it only while the
    /// code-fence state keeps changing. Returns the range that was restyled.
    func highlight(_ text: NSMutableAttributedString, around range: NSRange) -> NSRange {
        let ns = text.mutableString
        let len = ns.length
        guard len > 0 else { return NSRange(location: 0, length: 0) }
        var work = NSIntersectionRange(range, NSRange(location: 0, length: len))
        if let tables {
            work = tables.rangeForRescan(around: work)
            for table in tables.blocks(intersecting: work, touching: true) {
                work = NSUnionRange(work, table.range)
            }
        }
        let startLoc = min(work.location, len)
        var start = ns.paragraphRange(for: NSRange(location: startLoc == len ? len - 1 : startLoc, length: 0)).location
        // Folding looks ahead: blank lines and an excerpts label above the edit depend on it.
        start = foldDependencyStart(ns, before: start)
        let endLoc = min(NSMaxRange(work), len)
        var limit = NSMaxRange(ns.paragraphRange(for: NSRange(location: endLoc == len ? len - 1 : endLoc, length: 0)))
        // One more line: whether it is a "second blank line" depends on the edited one.
        if limit < len { limit = NSMaxRange(ns.paragraphRange(for: NSRange(location: limit, length: 0))) }

        var inFence = start > 0 ? (text.attribute(.mdFenceOpen, at: start - 1, effectiveRange: nil) as? Bool ?? false) : false
        var inFold = start > 0 && Self.isFolded(text, at: start - 1)
        var loc = start
        while loc < len {
            let para = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            let oldAfter = text.attribute(.mdFenceOpen, at: para.location, effectiveRange: nil) as? Bool
            let oldFold = Self.isFolded(text, at: NSMaxRange(para) - 1)
            (inFence, inFold) = styleLine(text, ns, para, inFence: inFence, inFold: inFold)
            loc = NSMaxRange(para)
            // Stop once past the edit and the fence and fold states agree with what follows
            // (text not styled yet reads as "no fence open", "not folded"; the background pass styles it).
            if loc >= limit && (oldAfter ?? false) == inFence && oldFold == inFold { break }
        }
        var styled = NSRange(location: start, length: loc - start)
        let parsed: [MarkdownTable]
        if ns.range(of: "|", options: .literal, range: styled).location == NSNotFound {
            parsed = []
        } else {
            var scan = tableScanRange(ns, around: styled)
            // A known table the scan reaches into or touches is parsed whole: the line right above
            // or below a table re-parsed only its edge (its first two lines became a table of their
            // own, or the table left the index while its rows kept their attributes).
            for table in tables?.blocks(intersecting: scan, touching: true) ?? [] { scan = NSUnionRange(scan, table.range) }
            let scanRanges = tableScanRanges(text, ns, within: scan)
            parsed = tables?.rescan(ns, ranges: scanRanges, wanted: styled)
                ?? scanRanges.flatMap { MarkdownTables.blocks(in: ns, range: $0) }
        }
        for table in parsed
        where rawTableRange.map({ NSIntersectionRange($0, table.range).length == 0 }) != false {
            let inBox = (excerptBoxes.map { $0.box(containing: table.range.location) } ?? ExcerptBox.range(containing: table.range.location, in: ns)) != nil
            let block = (tables ?? EditorTables()).block(for: table, theme: theme, inBox: inBox)
            styleTable(text, table: table, block: block)
            styled = NSUnionRange(styled, table.range)
        }
        let boxes = excerptBoxes(touching: styled, in: ns)
        if !boxes.isEmpty { styled = styleExcerptBoxes(text, ns, boxes: boxes, styled: styled) }
        return styled
    }

    /// Include the preceding header candidate and one following body row. Known tables already
    /// widened `styled` above, so editing one reparses its complete source rather than the note.
    private func tableScanRange(_ ns: NSString, around styled: NSRange) -> NSRange {
        var start = styled.location
        if start > 0 { start = ns.paragraphRange(for: NSRange(location: start - 1, length: 0)).location }
        var end = min(ns.length, NSMaxRange(styled))
        if end < ns.length { end = NSMaxRange(ns.paragraphRange(for: NSRange(location: end, length: 0))) }
        return NSRange(location: start, length: end - start)
    }

    /// Table parsing never sees folded transcript or fenced-code paragraphs. Pipe characters in
    /// a 3 MB folded transcript therefore cost only the existing line styling pass.
    private func tableScanRanges(_ text: NSAttributedString, _ ns: NSString, within range: NSRange) -> [NSRange] {
        guard range.length > 0,
              ns.range(of: "|", options: .literal, range: range).location != NSNotFound else { return [] }
        var result: [NSRange] = []
        var current: NSRange?
        var location = range.location
        while location < NSMaxRange(range) {
            let paragraph = NSIntersectionRange(ns.paragraphRange(for: NSRange(location: location, length: 0)), range)
            guard paragraph.length > 0 else { break }
            let hidden = text.attribute(.mdHidden, at: paragraph.location, effectiveRange: nil) as? String
            let block = text.attribute(.mdBlock, at: paragraph.location, effectiveRange: nil) as? String
            let excluded = hidden == HiddenKind.folded.rawValue || block == Block.code
            if excluded {
                if let current { result.append(current) }
                current = nil
            } else if let open = current {
                current = NSUnionRange(open, paragraph)
            } else {
                current = paragraph
            }
            location = NSMaxRange(paragraph)
        }
        if let current { result.append(current) }
        return result.filter { ns.range(of: "|", options: .literal, range: $0).location != NSNotFound }
    }

    private func styleTable(_ text: NSMutableAttributedString, table: MarkdownTable, block: TableBlock) {
        let ns = text.mutableString
        var location = table.range.location
        var first = true
        while location < NSMaxRange(table.range) {
            let paragraph = NSIntersectionRange(
                ns.paragraphRange(for: NSRange(location: location, length: 0)),
                table.range
            )
            guard paragraph.length > 0 else { break }
            text.addAttribute(.paragraphStyle, value: first ? tableParagraph(block.size.height) : foldedParagraph,
                              range: paragraph)
            first = false
            location = NSMaxRange(paragraph)
        }
        text.addAttributes([.font: hiddenFont, .foregroundColor: PlatformColor.clear,
                            .mdHidden: HiddenKind.table.rawValue, .mdTable: block], range: table.range)
        text.removeAttribute(.backgroundColor, range: table.range)
        text.removeAttribute(.mdHighlight, range: table.range)
        text.removeAttribute(.mdInlineCode, range: table.range)
        text.removeAttribute(.underlineStyle, range: table.range)
        text.removeAttribute(.underlineColor, range: table.range)
        text.removeAttribute(.tracking, range: table.range)
    }

    /// Style one line; returns the fence and fold states after it.
    private func styleLine(_ text: NSMutableAttributedString, _ ns: NSMutableString, _ para: NSRange,
                           inFence: Bool, inFold: Bool) -> (fence: Bool, fold: Bool) {
        let content = Self.content(ns, para)
        let line = ns.substring(with: content)
        let after: Bool
        var fold = false
        let lead = Self.firstNonSpace(line)
        let isFence = (lead == "`" || lead == "~") && Self.match(Self.fence, line) != nil
        // Read before the reset below: a label keeps its expanded state across restyles.
        let excerpts = text.attribute(.mdExcerpts, at: para.location, effectiveRange: nil) as? String

        if isFence || inFence {
            text.setAttributes([.font: codeBlockFont, .foregroundColor: isFence ? colors.markup : colors.codeFg,
                                .paragraphStyle: codeParagraph, .mdBlock: Block.code, .ligature: 0], range: para)
            if isFence { hide(text, content, .prefix) }
            after = isFence ? !inFence : true
        } else if lead == "*", Self.isExcerptsLabel(line), quoteFollows(ns, after: para) {
            text.setAttributes(baseAttributesCached, range: para)
            styleMarkdownLine(text, line, lead: lead, paragraph: para)
            let state = excerpts ?? Excerpts.collapsed
            text.addAttribute(.paragraphStyle, value: excerptsLabelParagraph, range: para)
            text.addAttribute(.mdExcerpts, value: state, range: content)
            if state == Excerpts.collapsed {
                hide(text, NSRange(location: NSMaxRange(content), length: NSMaxRange(para) - NSMaxRange(content)), .folded)
                fold = true
            }
            after = false
        } else if inFold, lead == nil ? quoteFollows(ns, after: para) : (lead == ">" && Self.match(Self.quote, line) != nil) {
            text.setAttributes([.font: hiddenFont, .foregroundColor: PlatformColor.clear, .paragraphStyle: foldedParagraph,
                                .mdHidden: HiddenKind.folded.rawValue], range: para)
            fold = true
            after = false
        } else {
            text.setAttributes(baseAttributesCached, range: para)
            if lead == nil {
                if theme.halvesEveryBlankLine || isBlankLine(ns, before: para.location, in: text) {
                    text.addAttribute(.paragraphStyle, value: blankRunParagraph, range: para)
                } else if blankParagraph !== bodyParagraph {
                    text.addAttribute(.paragraphStyle, value: blankParagraph, range: para)
                }
            } else {
                styleMarkdownLine(text, line, lead: lead, paragraph: para)
            }
            after = false
        }
        text.addAttribute(.mdFenceOpen, value: after, range: para)
        return (after, fold)
    }

    /// `para` without its line terminator.
    private static func content(_ ns: NSString, _ para: NSRange) -> NSRange {
        var content = para
        while content.length > 0, let c = UnicodeScalar(ns.character(at: NSMaxRange(content) - 1)), c == "\n" || c == "\r" {
            content.length -= 1
        }
        return content
    }

    // MARK: Excerpts folding

    private static func isExcerptsLabel(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed == excerptsLabel || trimmed == meetingTranscriptLabel
    }

    private static func isFolded(_ text: NSAttributedString, at i: Int) -> Bool {
        guard i >= 0, i < text.length else { return false }
        return text.attribute(.mdHidden, at: i, effectiveRange: nil) as? String == HiddenKind.folded.rawValue
    }

    /// Paragraphs a fold may look ahead across (blank lines between a label or quote and the next quote).
    private static let foldLookahead = 32

    /// True when the first non-blank line after `para` is a blockquote (within `foldLookahead` lines).
    private func quoteFollows(_ ns: NSString, after para: NSRange) -> Bool {
        var loc = NSMaxRange(para)
        for _ in 0..<Self.foldLookahead {
            guard loc < ns.length else { return false }
            let next = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            let line = ns.substring(with: Self.content(ns, next))
            if let lead = Self.firstNonSpace(line) { return lead == ">" && Self.match(Self.quote, line) != nil }
            loc = NSMaxRange(next)
        }
        return false
    }

    /// The first paragraph whose styling can depend on the paragraph at `start`:
    /// blank lines just above it and an excerpts label above those.
    private func foldDependencyStart(_ ns: NSString, before start: Int) -> Int {
        var s = start
        for _ in 0..<Self.foldLookahead {
            guard s > 0 else { return s }
            let prev = ns.paragraphRange(for: NSRange(location: s - 1, length: 0))
            let line = ns.substring(with: Self.content(ns, prev))
            if Self.firstNonSpace(line) == nil { s = prev.location; continue }
            return Self.isExcerptsLabel(line) ? prev.location : s
        }
        return s
    }

    /// True when the line before `location` is blank prose (not a line inside a code block).
    private func isBlankLine(_ ns: NSMutableString, before location: Int, in text: NSMutableAttributedString) -> Bool {
        guard location > 0 else { return false }
        let prev = ns.paragraphRange(for: NSRange(location: location - 1, length: 0))
        guard text.attribute(.mdBlock, at: prev.location, effectiveRange: nil) == nil else { return false }
        return Self.firstNonSpace(ns.substring(with: prev).trimmingCharacters(in: .newlines)) == nil
    }

    /// The first character that isn't a space or tab (block constructs start there).
    private static func firstNonSpace(_ line: String) -> Character? {
        let ns = line as NSString
        let r = ns.rangeOfCharacter(from: notSpaceOrTab)
        return r.location == NSNotFound ? nil : Character(ns.substring(with: r))
    }
    private static let notSpaceOrTab = CharacterSet(charactersIn: " \t").inverted

    private func styleMarkdownLine(_ text: NSMutableAttributedString, _ line: String, lead: Character?, paragraph: NSRange) {
        let offset = paragraph.location
        let length = (line as NSString).length
        func abs(_ r: NSRange) -> NSRange { NSRange(location: r.location + offset, length: r.length) }
        let whole = NSRange(location: offset, length: length)

        // Block patterns only run when the first character could start one (most lines are prose).
        let maybeRule = lead == "-" || lead == "*" || lead == "_"
        let maybeList = lead == "-" || lead == "+" || lead == "*" || lead?.isASCII == true && lead?.isNumber == true
        if lead == "!" || lead == ">", let image = NoteImages.parse(line) {
            // The picture: all of `![alt](path)` hides, the paragraph reserves the drawn height.
            // In a blockquote (an excerpt box) too, the quote's block carried through it.
            // In a quote (an excerpt box) the picture sits inside the box's padding on both sides.
            let inset = lead == ">" ? theme.excerptPad : 0
            let block = images?.block(for: image, inset: inset) ?? ImageBlock(kind: .missing, source: image.source, alt: image.alt, url: nil,
                                                                                size: CGSize(width: theme.editorMeasure - 2 * inset, height: theme.editorImagePlaceholderHeight))
            text.addAttributes([.paragraphStyle: imageParagraph(block.size.height), .mdImage: block], range: whole)
            if lead == ">" { text.addAttribute(.mdBlock, value: Block.quote, range: whole) }
            hide(text, whole, .image)
            return
        }
        if maybeRule, Self.match(Self.hr, line) != nil {
            // Thematic break: the characters hide, the layout manager draws a hairline.
            hide(text, whole, .prefix)
            text.addAttribute(.mdBlock, value: Block.rule, range: whole)
            return
        }

        var inlineStart = 0
        var inlineEnd = length
        var baseFont = bodyFont

        if lead == "#", let m = Self.match(Self.heading, line) {
            let level = m.range(at: 1).length
            baseFont = headingFont(level)
            // Paragraph attributes include this heading's terminator, but never the next
            // paragraph's newline. Empty paragraphs are reset to body in `styleLine`.
            var attrs: [NSAttributedString.Key: Any] = [.font: baseFont, .foregroundColor: colors.heading,
                                                        .paragraphStyle: headingParagraph(level), .ligature: 1]
            let track = theme.headingTracking(level, font: baseFont, dark: isDark)
            if track != 0 { attrs[.tracking] = track }
            else { text.removeAttribute(.tracking, range: paragraph) }
            text.addAttributes(attrs, range: paragraph)
            hide(text, abs(m.range), .prefix)
            inlineStart = NSMaxRange(m.range)
            if let close = Self.match(Self.closingHashes, line), close.range.location >= inlineStart {
                hide(text, abs(close.range), .other)
                inlineEnd = close.range.location
            }
        } else if lead == ">", let m = Self.match(Self.quote, line) {
            text.addAttributes([.foregroundColor: colors.quote, .paragraphStyle: quoteParagraph, .mdBlock: Block.quote], range: whole)
            hide(text, abs(m.range), .prefix)
            inlineStart = NSMaxRange(m.range)
            let rest = (line as NSString).substring(from: inlineStart)
            if ExcerptBox.isHeader(line) {
                // An excerpt box's first line (`ExcerptBox`): all hidden, the box's top padding.
                hide(text, abs(NSRange(location: inlineStart, length: inlineEnd - inlineStart)), .other)
                inlineStart = inlineEnd
            } else if let item = Self.match(Self.list, rest) {
                // A list inside a quote (an excerpt box's bullets, nested ones too): drawn as a list.
                styleListItem(text, rest as NSString, item, whole: whole, at: offset + inlineStart, allowOutdent: false)
                text.addAttribute(.foregroundColor, value: colors.quote, range: abs(NSRange(location: inlineStart, length: inlineEnd - inlineStart)))
                inlineStart += NSMaxRange(item.range)
            }
        } else if maybeList, let m = Self.match(Self.list, line) {
            styleListItem(text, line as NSString, m, whole: whole, at: offset, allowOutdent: true)
            inlineStart = NSMaxRange(m.range)
        }

        guard inlineEnd > inlineStart else { return }
        styleInline(text, (line as NSString).substring(with: NSRange(location: inlineStart, length: inlineEnd - inlineStart)),
                    at: offset + inlineStart, baseFont: baseFont)
    }

    /// Lists: every level hangs on a fixed gutter (`listIndent` em per level).
    /// Bullet and task prefixes are hidden and drawn as a dot / box by the layout
    /// manager; numbers stay as dimmed text, right-aligned in the gutter.
    private func styleListItem(_ text: NSMutableAttributedString, _ line: NSString, _ m: NSTextCheckingResult,
                               whole: NSRange, at offset: Int, allowOutdent: Bool) {
        func abs(_ r: NSRange) -> NSRange { NSRange(location: r.location + offset, length: r.length) }
        let lead = line.substring(with: m.range(at: 1))
        let columns = lead.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let gutter = bodyFont.pointSize * theme.listIndent
        let level = min(columns / 2, 8)
        let outdent = allowOutdent && opticalMargins
        let base = CGFloat(level) * gutter
        let head = outdent ? base : base + gutter

        if m.range(at: 3).length > 0 {
            // Numbered: leading indentation hidden, the number dimmed in tabular digits and
            // right-aligned in the gutter (or flush on the left spine at level 0 with optical margins).
            let number = line.substring(with: NSRange(location: m.range(at: 3).location,
                                                      length: NSMaxRange(m.range) - m.range(at: 3).location))
            let width = (number as NSString).size(withAttributes: [.font: tabularBodyFont]).width
            let itemGutter = max(gutter, width + bodyFont.pointSize * 0.25)
            let first: CGFloat
            let itemHead: CGFloat
            if outdent, level == 0 {
                first = 0
                itemHead = itemGutter
            } else {
                let nestedBase = outdent ? CGFloat(max(0, level - 1)) * gutter : base
                itemHead = nestedBase + itemGutter
                first = max(nestedBase, itemHead - width)
            }
            text.addAttribute(.paragraphStyle, value: listParagraph(first: first, head: itemHead), range: whole)
            text.addAttributes([.font: tabularBodyFont, .foregroundColor: colors.listMarker], range: abs(m.range(at: 3)))
            hide(text, abs(m.range(at: 1)), .prefix)
            return
        }

        let box = m.range(at: 4)
        let marker = box.length == 0 ? ListMarker.bullet : (line.substring(with: box) == " " ? ListMarker.task : ListMarker.done)
        text.addAttribute(.paragraphStyle, value: listParagraph(first: head, head: head), range: whole)
        hide(text, abs(m.range), .prefix)
        text.addAttribute(.mdListMarker, value: marker, range: abs(m.range))
        if marker == ListMarker.done {
            text.addAttribute(.foregroundColor, value: colors.taskDone, range: abs(NSRange(location: NSMaxRange(m.range), length: line.length - NSMaxRange(m.range))))
        }
    }

    private func styleInline(_ text: NSMutableAttributedString, _ s: String, at offset: Int, baseFont: PlatformFont) {
        let full = NSRange(location: 0, length: (s as NSString).length)
        func abs(_ r: NSRange) -> NSRange { NSRange(location: r.location + offset, length: r.length) }

        // Plain prose (most lines) has no inline markers: skip every pattern.
        guard (s as NSString).rangeOfCharacter(from: Self.inlineMarkers).location != NSNotFound else { return }

        // Code spans first; nothing else is styled inside them.
        var protected: [NSRange] = []
        let codeSpans = Self.codeSpan.matches(in: s, range: full)
        let codeFont = codeSpans.isEmpty ? baseFont : theme.inlineCodeFont(matching: baseFont)
        for m in codeSpans {
            protected.append(m.range)
            text.addAttributes([.font: codeFont, .foregroundColor: colors.codeFg, .ligature: 0], range: abs(m.range))
            text.removeAttribute(.tracking, range: abs(m.range))
            let tick = m.range(at: 1).length
            let inner = NSRange(location: m.range.location + tick, length: max(0, m.range.length - 2 * tick))
            if inner.length > 0 { text.addAttribute(.mdInlineCode, value: true, range: abs(inner)) }
            hide(text, abs(NSRange(location: m.range.location, length: tick)), .open)
            hide(text, abs(NSRange(location: NSMaxRange(m.range) - tick, length: tick)), .close)
        }
        func free(_ r: NSRange) -> Bool { !protected.contains { NSIntersectionRange($0, r).length > 0 } }

        for m in Self.link.matches(in: s, range: full) where free(m.range) {
            text.addAttributes([.foregroundColor: colors.link, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                .underlineColor: colors.linkUnderline],
                               range: abs(m.range(at: 3)))
            text.addAttribute(.foregroundColor, value: colors.url, range: abs(m.range(at: 5)))
            for g in [1, 2, 4, 5, 6] where m.range(at: g).length > 0 { hide(text, abs(m.range(at: g)), g < 3 ? .open : .close) }
            protected.append(m.range(at: 5))
        }
        for m in Self.autolink.matches(in: s, range: full) where free(m.range) {
            text.addAttributes([.foregroundColor: colors.link, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                .underlineColor: colors.linkUnderline],
                               range: abs(m.range(at: 2)))
            hide(text, abs(m.range(at: 1)), .open)
            hide(text, abs(m.range(at: 3)), .close)
            protected.append(m.range)
        }
        for m in Self.highlight.matches(in: s, range: full) where free(m.range) {
            // Drawn by the layout manager with every other highlight (`highlightRects`): one shape, the bullet included.
            text.addAttribute(.mdHighlight, value: true, range: abs(m.range(at: 2)))
            hide(text, abs(m.range(at: 1)), .open)
            hide(text, abs(m.range(at: 3)), .close)
        }
        for m in Self.boldItalic.matches(in: s, range: full) where free(m.range) {
            addTraits(text, abs(m.range), bold: true, italic: true)
            text.addAttribute(.foregroundColor, value: colors.strong, range: abs(m.range(at: 2)))
            hide(text, abs(NSRange(location: m.range.location, length: 3)), .open)
            hide(text, abs(NSRange(location: NSMaxRange(m.range) - 3, length: 3)), .close)
            protected.append(m.range)
        }
        for m in Self.bold.matches(in: s, range: full) where free(m.range) {
            addTraits(text, abs(m.range), bold: true)
            text.addAttribute(.foregroundColor, value: colors.strong, range: abs(m.range(at: 2)))
            let n = m.range(at: 1).length
            hide(text, abs(NSRange(location: m.range.location, length: n)), .open)
            hide(text, abs(NSRange(location: NSMaxRange(m.range) - n, length: n)), .close)
        }
        for r in [Self.italicStar, Self.italicUnderscore] {
            for m in r.matches(in: s, range: full) where free(m.range) {
                addTraits(text, abs(m.range), italic: true)
                hide(text, abs(m.range(at: 1)), .open)
                hide(text, abs(m.range(at: 3)), .close)
            }
        }
        for m in Self.strike.matches(in: s, range: full) where free(m.range) {
            text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: abs(m.range(at: 2)))
            hide(text, abs(m.range(at: 1)), .open)
            hide(text, abs(m.range(at: 3)), .close)
        }
    }

    /// Markup characters: invisible and zero-width, tagged with their `kind` so
    /// caret movement and deletion can treat each hidden run as one unit.
    private func hide(_ text: NSMutableAttributedString, _ range: NSRange, _ kind: HiddenKind) {
        guard range.length > 0 else { return }
        text.addAttributes([.foregroundColor: PlatformColor.clear, .font: hiddenFont, .mdHidden: kind.rawValue], range: range)
        text.removeAttribute(.backgroundColor, range: range)
        text.removeAttribute(.mdHighlight, range: range)
        text.removeAttribute(.mdInlineCode, range: range)
        text.removeAttribute(.underlineStyle, range: range)
        text.removeAttribute(.underlineColor, range: range)
        text.removeAttribute(.tracking, range: range)
    }
}
