import Foundation

/// VoiceOver in the editor: hidden Markdown (`#`, `**`, list markers…) is never spoken, and
/// the Headings rotor steps through the note's ATX headings. Pure and unit-tested; the text
/// views call it from their accessibility accessors (`EditorController+Accessibility`).
enum EditorAccessibility {
    /// Ranges of hidden markup inside `range`. Folded excerpts are not markup: they are the
    /// writer's words collapsed on screen, so they stay readable.
    static func hiddenRanges(in text: NSAttributedString, range: NSRange) -> [NSRange] {
        var out: [NSRange] = []
        guard range.length > 0, NSMaxRange(range) <= text.length else { return out }
        text.enumerateAttribute(.mdHidden, in: range) { value, r, _ in
            guard let raw = value as? String, let kind = HiddenKind(rawValue: raw), kind != .folded else { return }
            out.append(r)
        }
        return out
    }

    /// Hidden markup inside `range` with what VoiceOver says in its place: nothing, for a
    /// picture "Image, <alt or file name>" (`ImageBlock.spokenLabel`), and for a task's hidden
    /// `- [ ]` / `- [x]` its state, the only place the drawn box's state is said.
    static func hiddenParts(in text: NSAttributedString, range: NSRange) -> [(range: NSRange, spoken: String)] {
        hiddenRanges(in: text, range: range).map { r in
            let block = text.attribute(.mdImage, at: r.location, effectiveRange: nil) as? ImageBlock
            let table = text.attribute(.mdTable, at: r.location, effectiveRange: nil) as? TableBlock
            return (r, table?.spokenLabel ?? block?.spokenLabel ?? taskState(in: text, r) ?? "")
        }
    }

    static let taskChecked = "checkbox, checked, "
    static let taskNotChecked = "checkbox, not checked, "

    /// What a task marker hidden in `r` says (nil: no task marker there).
    private static func taskState(in text: NSAttributedString, _ r: NSRange) -> String? {
        var spoken: String?
        text.enumerateAttribute(.mdListMarker, in: r) { value, _, stop in
            switch value as? String {
            case MarkdownHighlighter.ListMarker.task: spoken = taskNotChecked
            case MarkdownHighlighter.ListMarker.done: spoken = taskChecked
            default: return
            }
            stop.pointee = true
        }
        return spoken
    }

    /// `range` of `text` as VoiceOver should speak it.
    static func spoken(_ text: NSAttributedString, range: NSRange) -> String {
        guard NSMaxRange(range) <= text.length else { return "" }
        let out = NSMutableString(string: (text.string as NSString).substring(with: range))
        for hidden in hiddenParts(in: text, range: range).reversed() {
            out.replaceCharacters(in: NSRange(location: hidden.range.location - range.location, length: hidden.range.length), with: hidden.spoken)
        }
        return out as String
    }

    /// The text view's own accessibility string for `range` (same length), with the characters
    /// hidden in `storage` removed. Returns `accessible` unchanged when the lengths disagree.
    static func spoken(_ accessible: NSAttributedString, storage: NSAttributedString, range: NSRange) -> NSAttributedString {
        guard accessible.length == range.length, NSMaxRange(range) <= storage.length else { return accessible }
        let out = NSMutableAttributedString(attributedString: accessible)
        for hidden in hiddenParts(in: storage, range: range).reversed() {
            out.replaceCharacters(in: NSRange(location: hidden.range.location - range.location, length: hidden.range.length), with: hidden.spoken)
        }
        return out
    }

    /// The heading the rotor lands on from the one at `current` (nil: from the caret's side of
    /// the note, i.e. the first going forward, the last going back).
    static func heading(from current: Int?, forward: Bool, in locations: [Int]) -> Int? {
        guard let current else { return forward ? locations.first : locations.last }
        return forward ? locations.first { $0 > current } : locations.last { $0 < current }
    }

    /// A heading's line (from its start, newline excluded), for the rotor's target range.
    static func headingLine(at location: Int, in string: NSString) -> NSRange {
        guard string.length > 0 else { return NSRange(location: 0, length: 0) }
        let para = string.paragraphRange(for: NSRange(location: min(location, string.length - 1), length: 0))
        var end = NSMaxRange(para)
        while end > para.location, [10, 13, 0x2028, 0x2029].contains(string.character(at: end - 1)) { end -= 1 }
        return NSRange(location: para.location, length: end - para.location)
    }

    /// The Indent / Outdent custom actions offered at `selection` (iOS): the moves its list item
    /// can make, exactly as a swipe or Tab / Shift-Tab would make them. None off a list.
    static func listActions(in text: NSString, selection: NSRange) -> [ListSwipe.Direction] {
        guard NSMaxRange(selection) <= text.length else { return [] }
        let line = ListEditing.lineRange(at: selection.location, in: text)
        return [ListSwipe.Direction.indent, .outdent].filter {
            ListSwipe.change(in: text, line: line, selection: selection, direction: $0) != nil
        }
    }

    /// Heading locations of `text` (after each ATX marker), in order.
    static func headingLocations(in text: String) -> [Int] {
        NoteOutline.headings(in: text).map(\.location)
    }
}
