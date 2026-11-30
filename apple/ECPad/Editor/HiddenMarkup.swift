import Foundation

/// What a hidden markup run is, stored as `.mdHidden` by `MarkdownHighlighter.hide()`.
enum HiddenKind: String {
    /// Line prefix: heading `#`s, quote `>`, list marker, and whole hidden lines
    /// (`---` rules, code fences). The caret sits after it; backspace removes it.
    case prefix
    /// Opening half of an inline pair: `**`, `*`, `` ` ``, `~~`, `[`, `<`.
    case open
    /// Closing half: `**`, `*`, `` ` ``, `~~`, `](url)`, `>`.
    case close
    /// Anything else hidden (closing heading hashes).
    case other
    /// A collapsed "Supporting excerpts" block: the label's line end plus every
    /// folded quote and blank line between quotes. One caret step crosses it whole.
    case folded
    /// An image paragraph's whole `![alt](path)`, drawn as the picture: the caret rests before
    /// or after it, one arrow step crosses it, Backspace / Delete take it whole.
    case image
    /// A GFM pipe-table block drawn as a grid and edited cell by cell.
    case table
}

extension HiddenKind {
    /// A fold or an image: a block the caret crosses in one step and never enters.
    var isBlock: Bool { self == .folded || self == .image || self == .table }
}

struct HiddenRun: Equatable {
    let range: NSRange
    let kind: HiddenKind

    init(_ location: Int, _ length: Int, _ kind: HiddenKind) {
        range = NSRange(location: location, length: length)
        self.kind = kind
    }

    var start: Int { range.location }
    var end: Int { NSMaxRange(range) }
    func strictlyContains(_ i: Int) -> Bool { i > start && i < end }
}

/// Pure range logic that makes hidden markup behave like it isn't there:
/// caret steps cross one *visible* character, the caret never rests inside a
/// hidden run, and delete keys never eat markup by accident.
/// Every function is platform-free and unit-tested (`HiddenMarkupTests`).
enum HiddenMarkup {
    // MARK: Reading runs

    /// Hidden runs in the paragraphs around `range` (plus one character on each side).
    /// A folded run is reported whole, however many paragraphs it spans.
    static func runs(in text: NSAttributedString, string ns: NSString, near range: NSRange) -> [HiddenRun] {
        guard ns.length > 0 else { return [] }
        let lo = max(0, range.location - 1)
        let hi = min(ns.length, NSMaxRange(range) + 1)
        let area = ns.paragraphRange(for: NSRange(location: lo, length: hi - lo))
        let all = NSRange(location: 0, length: text.length)
        var result: [HiddenRun] = []
        text.enumerateAttribute(.mdHidden, in: area) { value, r, _ in
            guard let raw = value as? String, let kind = HiddenKind(rawValue: raw) else { return }
            if kind == .folded || kind == .table {
                var whole = NSRange(location: 0, length: 0)
                _ = text.attribute(.mdHidden, at: r.location, longestEffectiveRange: &whole, in: all)
                if let last = result.last, last.kind == kind, last.range == whole { return }
                result.append(HiddenRun(whole.location, whole.length, kind))
            } else {
                result.append(HiddenRun(r.location, r.length, kind))
            }
        }
        return result
    }

    static func run(containing i: Int, _ runs: [HiddenRun]) -> HiddenRun? {
        runs.first { i >= $0.start && i < $0.end }
    }

    static func run(endingAt i: Int, _ runs: [HiddenRun]) -> HiddenRun? {
        runs.first { $0.end == i && $0.range.length > 0 }
    }

    /// True when every character of `r` is hidden markup. A fold or an image counts as visible:
    /// selecting across it is a real change (one Shift-arrow selects the whole block).
    static func isHidden(_ r: NSRange, _ runs: [HiddenRun]) -> Bool {
        guard r.length > 0 else { return false }
        var i = r.location
        while i < NSMaxRange(r) {
            guard let run = run(containing: i, runs), !run.kind.isBlock else { return false }
            i = run.end
        }
        return true
    }

    /// True when the selection moved but only across hidden characters (nothing visibly changed).
    static func changedOnlyHidden(from old: NSRange, to new: NSRange, _ runs: [HiddenRun]) -> Bool {
        var diffs: [NSRange] = []
        if old.location != new.location {
            diffs.append(NSRange(location: min(old.location, new.location), length: abs(old.location - new.location)))
        }
        if NSMaxRange(old) != NSMaxRange(new) {
            diffs.append(NSRange(location: min(NSMaxRange(old), NSMaxRange(new)), length: abs(NSMaxRange(old) - NSMaxRange(new))))
        }
        return !diffs.isEmpty && diffs.allSatisfy { isHidden($0, runs) }
    }

    // MARK: Caret and selection

    /// One arrow-key step: cross hidden runs, then exactly one visible character.
    /// A fold or an image is itself the step: the caret lands right past it.
    static func step(from p: Int, forward: Bool, in text: NSString, _ runs: [HiddenRun]) -> Int {
        var i = p
        var crossedFold = false
        if forward {
            while let r = run(containing: i, runs) { crossedFold = crossedFold || r.kind.isBlock; i = r.end }
            if !crossedFold, i < text.length { i = NSMaxRange(text.rangeOfComposedCharacterSequence(at: i)) }
        } else {
            while let r = run(endingAt: i, runs), r.start < i { crossedFold = crossedFold || r.kind.isBlock; i = r.start }
            if !crossedFold, i > 0 { i = text.rangeOfComposedCharacterSequence(at: i - 1).location }
        }
        return i
    }

    /// Where a selection may rest: never strictly inside a hidden run, and a caret
    /// never before a line prefix (it would type in front of the `#`).
    static func snap(_ new: NSRange, from old: NSRange, _ runs: [HiddenRun]) -> NSRange {
        if new.length == 0 {
            var p = new.location
            let forward = p > old.location || (p == old.location && old.length > 0 && p == NSMaxRange(old))
            for _ in 0..<8 {
                if let r = runs.first(where: { $0.strictlyContains(p) }) {
                    p = forward ? r.end : r.start
                } else if let r = runs.first(where: { $0.kind == .prefix && $0.start == p }) {
                    p = r.end
                } else {
                    break
                }
            }
            return NSRange(location: p, length: 0)
        }
        var lo = new.location
        var hi = NSMaxRange(new)
        if let r = runs.first(where: { $0.strictlyContains(lo) }) { lo = r.start }
        if let r = runs.first(where: { $0.strictlyContains(hi) }) { hi = r.end }
        return NSRange(location: lo, length: hi - lo)
    }

    // MARK: Deletion

    struct Edit: Equatable {
        /// Characters to delete (may be empty: nothing to delete, just move the caret).
        let delete: NSRange
        /// Caret after the deletion.
        let caret: Int
    }

    /// Backspace at caret `p`. Returns nil when the character before the caret is
    /// visible and plain native deletion is right.
    static func deleteBackward(at p: Int, in text: NSString, _ runs: [HiddenRun]) -> Edit? {
        var i = p
        while let r = run(endingAt: i, runs), r.start < i {
            // A key never deletes folded text: the caret jumps over the fold instead.
            if r.kind == .folded { return Edit(delete: NSRange(location: p, length: 0), caret: r.start) }
            // Right after an image: the image goes, as one character would.
            if r.kind == .image { return Edit(delete: r.range, caret: r.start) }
            // Backspace right after a line prefix removes the prefix: the heading,
            // quote or list item becomes a plain paragraph, visibly.
            if r.kind == .prefix { return Edit(delete: r.range, caret: p - r.range.length) }
            i = r.start
        }
        guard i != p else { return nil }
        guard i > 0 else { return Edit(delete: NSRange(location: p, length: 0), caret: p) }
        let target = expandPair(text.rangeOfComposedCharacterSequence(at: i - 1), in: text, runs)
        let caret = p - NSIntersectionRange(target, NSRange(location: 0, length: p)).length
        return Edit(delete: target, caret: caret)
    }

    /// Forward delete at caret `p`. Returns nil when native deletion is right.
    static func deleteForward(at p: Int, in text: NSString, _ runs: [HiddenRun]) -> Edit? {
        var i = p
        while let r = run(containing: i, runs) {
            if r.kind == .folded { return Edit(delete: NSRange(location: p, length: 0), caret: r.end) }
            if r.kind == .image { return Edit(delete: r.range, caret: min(p, r.start)) }
            i = r.end
        }
        guard i != p else { return nil }
        guard i < text.length else { return Edit(delete: NSRange(location: p, length: 0), caret: p) }
        let target = expandPair(text.rangeOfComposedCharacterSequence(at: i), in: text, runs)
        return Edit(delete: target, caret: min(p, target.location))
    }

    /// Deleting a selection: when it is exactly the content of a markup pair,
    /// take the pair with it (so `**word**` never leaves an orphan `****`); when it is exactly
    /// an image (a click selects one), take its line (`imageLine`).
    static func deleteSelection(_ sel: NSRange, in text: NSString, _ runs: [HiddenRun]) -> NSRange {
        guard sel.length > 0 else { return sel }
        if runs.contains(where: { $0.kind == .image && $0.range == sel }) { return imageLine(sel, in: text) }
        return expandPair(sel, in: text, runs)
    }

    /// An image's characters plus its line break, and one blank line beside it when there is one
    /// on each side, so deleting it leaves the paragraphs around it one blank line apart.
    static func imageLine(_ image: NSRange, in text: NSString) -> NSRange {
        func isBreak(_ i: Int) -> Bool { i >= 0 && i < text.length && text.character(at: i) == 0x0A }
        var r = image
        if isBreak(NSMaxRange(r)) {
            r.length += 1
            let blankBefore = r.location == 0 || (isBreak(r.location - 1) && (r.location == 1 || isBreak(r.location - 2)))
            if isBreak(NSMaxRange(r)), blankBefore { r.length += 1 }
        } else if isBreak(r.location - 1) {
            r = NSRange(location: r.location - 1, length: r.length + 1)
            if isBreak(r.location - 1) { r = NSRange(location: r.location - 1, length: r.length + 1) }
        }
        return r
    }

    /// If `r` is the whole visible content of an open/close pair, return the pair's full range.
    static func expandPair(_ r: NSRange, in text: NSString, _ runs: [HiddenRun]) -> NSRange {
        guard let open = runs.first(where: { $0.end == r.location && $0.kind == .open }),
              let close = runs.first(where: { $0.start == NSMaxRange(r) && $0.kind == .close }) else { return r }
        let o = text.substring(with: open.range)
        let c = text.substring(with: close.range)
        let matches = String(o.reversed()) == c
            || ((o == "[" || o == "![") && c.hasPrefix("]("))
            || (o == "<" && c == ">")
        guard matches else { return r }
        return NSRange(location: open.start, length: close.end - open.start)
    }
}
