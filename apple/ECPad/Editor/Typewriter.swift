import Foundation
import CoreGraphics

/// Where Typewriter Scrolling holds the caret line, as a fraction of the viewport height.
enum TypewriterPosition: String, CaseIterable, Identifiable {
    case middle, upperThird, lowerThird

    var id: String { rawValue }
    var label: String {
        switch self {
        case .middle: "Middle"
        case .upperThird: "Upper Third"
        case .lowerThird: "Lower Third"
        }
    }

    func fraction(_ theme: Theme) -> CGFloat {
        switch self {
        case .middle: theme.typewriterMiddle
        case .upperThird: theme.typewriterUpperThird
        case .lowerThird: theme.typewriterLowerThird
        }
    }
}

/// Focus highlighting: the unit around the caret that keeps full color; the rest dims.
enum FocusUnit: String, CaseIterable, Identifiable {
    case off, line, sentence, paragraph

    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: "Off"
        case .line: "Line"
        case .sentence: "Sentence"
        case .paragraph: "Paragraph"
        }
    }

    /// ⌃⌘P: Off -> Line -> Sentence -> Paragraph -> Off.
    var next: FocusUnit {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// The writer's Typewriter settings, handed to `EditorController` as one value.
struct TypewriterOptions: Equatable {
    var scrolling = false
    var position = TypewriterPosition.middle
    var focus = FocusUnit.off
}

/// Pure geometry and range math for Typewriter Scrolling and focus highlighting.
/// Platform-free and unit-tested (`TypewriterTests`); the text views only feed it
/// rects and ranges.
enum Typewriter {
    // MARK: Scrolling

    /// Scroll offset (the visible rect's top, in document coordinates) that puts the
    /// middle of `caretLine` at `fraction` of the viewport height, clamped so the
    /// view never scrolls before the document start (`minOffset`) or past its end.
    static func targetOffset(caretLine: CGRect, viewportHeight: CGFloat, fraction: CGFloat,
                             contentHeight: CGFloat, minOffset: CGFloat = 0, bottomInset: CGFloat = 0) -> CGFloat {
        let wanted = caretLine.midY - viewportHeight * fraction
        let maxOffset = max(minOffset, contentHeight + bottomInset - viewportHeight)
        return min(max(wanted, minOffset), maxOffset).rounded()
    }

    /// Top and bottom text insets that let the first and the last line reach the
    /// fixed position (never less than the normal `minimum` padding).
    static func insets(viewportHeight: CGFloat, fraction: CGFloat, lineHeight: CGFloat,
                       minimum: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
        let top = viewportHeight * fraction - lineHeight / 2
        let bottom = viewportHeight * (1 - fraction) - lineHeight / 2
        return (max(minimum, top.rounded()), max(minimum, bottom.rounded()))
    }

    // MARK: Focus ranges

    /// The character range that keeps full color for `unit` around `selection`.
    /// `lineFragment` is the caret's visual line (from the layout manager), used
    /// only by `.line`. Hidden markup touching either edge joins the range, so a
    /// unit never ends between a word and its closing `**`. Returns nil for `.off`.
    static func focusRange(_ unit: FocusUnit, in ns: NSString, selection: NSRange,
                           lineFragment: NSRange? = nil, hidden: [NSRange] = []) -> NSRange? {
        guard unit != .off else { return nil }
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        let start = min(selection.location, ns.length)
        let end = min(NSMaxRange(selection), ns.length)
        var range: NSRange
        switch unit {
        case .off:
            return nil
        case .line:
            range = lineFragment ?? ns.lineRange(for: NSRange(location: start, length: 0))
        case .paragraph:
            range = ns.paragraphRange(for: NSRange(location: start, length: end - start))
        case .sentence:
            range = sentence(in: ns, at: start)
            if end > start { range = NSUnionRange(range, sentence(in: ns, at: end)) }
        }
        return absorbHidden(trimNewline(range, ns), hidden)
    }

    /// The sentence holding `i`, searched within its paragraph. A caret after a
    /// sentence's trailing space belongs to the next sentence; a caret at the
    /// end of a paragraph belongs to the last one.
    static func sentence(in ns: NSString, at i: Int) -> NSRange {
        let para = trimNewline(ns.paragraphRange(for: NSRange(location: min(i, ns.length), length: 0)), ns)
        guard para.length > 0 else { return NSRange(location: para.location, length: 0) }
        var found: NSRange?
        var last: NSRange?
        ns.enumerateSubstrings(in: para, options: [.bySentences, .substringNotRequired]) { _, sub, enclosing, stop in
            last = sub
            if i >= enclosing.location && i < NSMaxRange(enclosing) {
                found = sub
                stop.pointee = true
            }
        }
        return found ?? last ?? para
    }

    /// Drop a trailing line terminator (it has no visible glyph).
    private static func trimNewline(_ r: NSRange, _ ns: NSString) -> NSRange {
        var r = r
        while r.length > 0, let scalar = UnicodeScalar(ns.character(at: NSMaxRange(r) - 1)),
              CharacterSet.newlines.contains(scalar) {
            r.length -= 1
        }
        return r
    }

    /// Grow `r` over hidden runs that touch its start or end.
    static func absorbHidden(_ r: NSRange, _ hidden: [NSRange]) -> NSRange {
        var lo = r.location
        var hi = NSMaxRange(r)
        var changed = true
        while changed {
            changed = false
            for h in hidden where h.length > 0 {
                if NSMaxRange(h) == lo || (h.location < lo && NSMaxRange(h) > lo) { lo = h.location; changed = true }
                if h.location == hi || (h.location < hi && NSMaxRange(h) > hi) { hi = NSMaxRange(h); changed = true }
            }
        }
        return NSRange(location: lo, length: hi - lo)
    }

    /// The parts of `whole` outside `focus`: what gets the dim color.
    static func dimmedRanges(whole: NSRange, focus: NSRange) -> [NSRange] {
        var out: [NSRange] = []
        let lo = max(whole.location, min(focus.location, NSMaxRange(whole)))
        let hi = min(NSMaxRange(whole), max(NSMaxRange(focus), lo))
        if lo > whole.location { out.append(NSRange(location: whole.location, length: lo - whole.location)) }
        if NSMaxRange(whole) > hi { out.append(NSRange(location: hi, length: NSMaxRange(whole) - hi)) }
        return out
    }
}
