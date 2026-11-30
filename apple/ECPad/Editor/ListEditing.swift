import Foundation

/// Pure list editing: Return continues or ends a list, Tab / Shift-Tab nest and
/// un-nest items. Returns `MarkdownFormat.Change`s (nil = let the text view do
/// its native thing). Indentation follows CommonMark: a child is indented to
/// its parent's content column ("- " = 2, "1. " = 3).
enum ListEditing {
    struct Item: Equatable {
        var indent: String
        /// "-", "*", "+", or nil for a numbered item.
        var bullet: String?
        var number: Int?
        /// "." or ")" for numbered items.
        var delimiter: String
        var spacing: String
        /// " " or "x" when the item is a task.
        var task: String?
        /// Length of the whole prefix (indent through the task box), in UTF-16 units.
        var prefixLength: Int

        var indentColumns: Int { indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }
        /// Column where the item's text starts (for nesting a child under it).
        var contentColumn: Int { indentColumns + ((bullet ?? "\(number ?? 1)\(delimiter)") as NSString).length + (spacing as NSString).length }

        /// The prefix for the next sibling: same marker, next number, open task.
        var nextPrefix: String {
            let marker = bullet ?? "\((number ?? 0) + 1)\(delimiter)"
            return indent + marker + spacing + (task != nil ? "[ ] " : "")
        }
    }

    private static let pattern = try! NSRegularExpression(
        pattern: #"^([ \t]*)(?:([-+*])|(\d{1,9})([.)]))([ \t]+)(?:\[([ xX])\][ \t]+)?"#)
    private static let hr = try! NSRegularExpression(pattern: #"^\s{0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)

    static func parse(_ line: String) -> Item? {
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard hr.firstMatch(in: line, range: full) == nil,
              let m = pattern.firstMatch(in: line, range: full) else { return nil }
        func group(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
        return Item(indent: group(1) ?? "", bullet: group(2), number: group(3).flatMap { Int($0) },
                    delimiter: group(4) ?? "", spacing: group(5) ?? " ", task: group(6),
                    prefixLength: m.range.length)
    }

    /// The line containing `location`, without its line break.
    static func lineRange(at location: Int, in text: NSString) -> NSRange {
        var r = text.paragraphRange(for: NSRange(location: location, length: 0))
        while r.length > 0, [0x0A, 0x0D].contains(text.character(at: NSMaxRange(r) - 1)) { r.length -= 1 }
        return r
    }

    // MARK: Return

    static func newline(in text: NSString, selection sel: NSRange) -> MarkdownFormat.Change? {
        guard sel.length == 0 else { return nil }
        let line = lineRange(at: sel.location, in: text)
        guard let item = parse(text.substring(with: line)) else { return nil }
        let contentStart = line.location + item.prefixLength
        guard sel.location >= contentStart else { return nil }

        let content = text.substring(with: NSRange(location: contentStart, length: NSMaxRange(line) - contentStart))
        if content.trimmingCharacters(in: .whitespaces).isEmpty {
            // Return on an empty item: a nested one steps out a level, a top-level one ends the list.
            if item.indentColumns > 0, let out = indent(in: text, selection: sel, outdent: true) { return out }
            return MarkdownFormat.Change(range: line, replacement: "", selection: NSRange(location: line.location, length: 0))
        }
        let insert = "\n" + item.nextPrefix
        return MarkdownFormat.Change(range: sel, replacement: insert,
                                     selection: NSRange(location: sel.location + (insert as NSString).length, length: 0))
    }

    // MARK: Backspace

    /// Backspace right after a numbered item's marker (`12. `) removes the marker, as it removes a
    /// bullet's hidden one: the line becomes a plain paragraph in one stroke, never "12.Featured".
    /// Nil elsewhere (bullets and tasks are hidden markup: `HiddenMarkup.deleteBackward`).
    static func backspace(in text: NSString, selection sel: NSRange) -> MarkdownFormat.Change? {
        guard sel.length == 0 else { return nil }
        let line = lineRange(at: sel.location, in: text)
        guard let item = parse(text.substring(with: line)), item.number != nil,
              sel.location == line.location + item.prefixLength else { return nil }
        return MarkdownFormat.Change(range: NSRange(location: line.location, length: item.prefixLength), replacement: "",
                                     selection: NSRange(location: line.location, length: 0))
    }

    // MARK: Tab / Shift-Tab

    /// Indent (or outdent) the list items touched by the selection. Nil when the
    /// selection's first line isn't a list item, so Tab keeps its usual meaning.
    static func indent(in text: NSString, selection sel: NSRange, outdent: Bool) -> MarkdownFormat.Change? {
        let first = lineRange(at: sel.location, in: text)
        guard let item = parse(text.substring(with: first)) else { return nil }

        let target: Int
        if outdent {
            // Back to the indent of the nearest item above that sits further out.
            guard item.indentColumns > 0 else { return noChange(sel) }
            target = previousItems(before: first.location, in: text).first { $0.indentColumns < item.indentColumns }?.indentColumns ?? 0
        } else {
            // Under the nearest sibling above: indent to its content column.
            guard let sibling = previousItems(before: first.location, in: text).first(where: { $0.indentColumns <= item.indentColumns }),
                  sibling.indentColumns == item.indentColumns else { return noChange(sel) }
            target = sibling.contentColumn
        }
        let delta = target - item.indentColumns

        // Apply the same shift to every list line in the selection, then renumber the whole
        // list: a nested run starts at 1, siblings after the moved items close the gap.
        let block = text.paragraphRange(for: sel)
        let region = listRegion(around: block, in: text)
        var lines: [(location: Int, raw: String, new: String)] = []
        var loc = region.location
        while loc < NSMaxRange(region) {
            let para = text.paragraphRange(for: NSRange(location: loc, length: 0))
            let raw = text.substring(with: para)
            var newLine = raw
            if para.location >= block.location, para.location < NSMaxRange(block), let it = parse(raw) {
                let cols = max(0, it.indentColumns + delta)
                newLine = String(repeating: " ", count: cols) + (raw as NSString).substring(from: (it.indent as NSString).length)
            }
            lines.append((para.location, raw, newLine))
            loc = NSMaxRange(para)
        }
        let renumbered = renumber(lines.map(\.new))
        var preShift = 0, firstShift = 0, totalShift = 0
        for (line, new) in zip(lines, renumbered) {
            let shift = (new as NSString).length - (line.raw as NSString).length
            if line.location < first.location { preShift += shift }
            if line.location == first.location { firstShift = shift }
            if line.location >= block.location, line.location < NSMaxRange(block) { totalShift += shift }
        }
        let start = max(first.location + preShift, sel.location + preShift + firstShift)
        let end = sel.length == 0 ? start : max(start, NSMaxRange(sel) + preShift + totalShift)
        return MarkdownFormat.Change(range: region, replacement: renumbered.joined(),
                                     selection: NSRange(location: start, length: end - start))
    }

    /// The list `block` sits in: from its first item to its last, blank lines (loose lists) included.
    private static func listRegion(around block: NSRange, in text: NSString) -> NSRange {
        var start = block.location
        var loc = start
        while loc > 0 {
            let line = lineRange(at: loc - 1, in: text)
            let raw = text.substring(with: line)
            loc = line.location
            if raw.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            guard parse(raw) != nil else { break }
            start = line.location
        }
        var end = NSMaxRange(block)
        loc = end
        while loc < text.length {
            let para = text.paragraphRange(for: NSRange(location: loc, length: 0))
            let raw = text.substring(with: lineRange(at: loc, in: text))
            loc = NSMaxRange(para)
            if raw.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            guard parse(raw) != nil else { break }
            end = loc
        }
        return NSRange(location: start, length: end - start)
    }

    /// Numbered items counted per nesting level: the list keeps its own first number, a nested run
    /// starts at 1 and a run continues after a deeper one ends. Bullets and other lines are untouched.
    static func renumber(_ lines: [String]) -> [String] {
        var levels: [(columns: Int, count: Int)] = []
        var seenFirst = false
        return lines.map { line in
            guard let item = parse(line) else { return line }
            while let top = levels.last, top.columns > item.indentColumns { levels.removeLast() }
            let continues = levels.last?.columns == item.indentColumns
            defer { seenFirst = true }
            guard let number = item.number else {
                if !continues { levels.append((item.indentColumns, 0)) }
                return line
            }
            let next: Int
            if continues {
                next = levels[levels.count - 1].count + 1
                levels[levels.count - 1].count = next
            } else {
                next = seenFirst ? 1 : number
                levels.append((item.indentColumns, next))
            }
            guard next != number else { return line }
            let ns = line as NSString
            let indentLength = (item.indent as NSString).length
            let digits = (String(number) as NSString).length
            return ns.replacingCharacters(in: NSRange(location: indentLength, length: digits), with: String(next))
        }
    }

    private static func noChange(_ sel: NSRange) -> MarkdownFormat.Change {
        MarkdownFormat.Change(range: NSRange(location: sel.location, length: 0), replacement: "", selection: sel)
    }

    /// List items above `location`, nearest first, stopping at the first line that isn't one.
    private static func previousItems(before location: Int, in text: NSString) -> [Item] {
        var items: [Item] = []
        var loc = location
        while loc > 0, items.count < 200 {
            let line = lineRange(at: loc - 1, in: text)
            let raw = text.substring(with: line)
            loc = line.location
            if raw.trimmingCharacters(in: .whitespaces).isEmpty { continue }  // loose lists
            guard let it = parse(raw) else { break }
            items.append(it)
        }
        return items
    }
}
