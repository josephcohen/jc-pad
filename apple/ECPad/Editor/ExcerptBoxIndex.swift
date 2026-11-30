import Foundation

/// Where a note's excerpt boxes (`ExcerptBox`: a `> [!excerpt]` header line through the last `>`
/// line before the next header or unquoted line) are, kept by `MarkdownTextStorage` through every
/// edit, so neither a keystroke's highlight pass nor a draw searches the whole note for the marker.
///
/// Found from the characters alone, never from styling: a long note is styled in background chunks
/// after its first draw, and an answer that needed styled lines kept the first draw's boxes
/// (2026-11-12, build 146). A box in a fenced code block is still listed here; readers that care
/// ask the live `.mdBlock` attribute (`MarkdownLayoutManager.isCode`).
///
/// An edit changes only the lines it touches (`L`: its new characters' lines and the line right after
/// them). A box can change only when `L` reaches its lines or the line right after it (that line ends
/// its walk); those boxes are dropped and the region they and `L` cover is searched again for header
/// lines. Every other box only shifts. A box always
/// starts at a header and stops before the next one, so a box found again never reaches a kept one.
final class ExcerptBoxIndex {
    /// Sorted by location, disjoint. Each excludes its last line's `\n`.
    private(set) var boxes: [NSRange] = []

    /// Keep the boxes in step with one character replacement; `text` is already the new text.
    func didReplaceCharacters(in range: NSRange, replacementLength length: Int, text: NSString) {
        let delta = length - range.length
        // The new characters' lines, and the line holding the character right after them: an
        // inserted line break starts a new line there (which may be a header).
        let start = min(range.location, text.length)
        let lines = text.lineRange(for: NSRange(location: start, length: min(length + 1, text.length - start)))
        var region = lines
        var kept: [NSRange] = []
        kept.reserveCapacity(boxes.count)
        for box in boxes {
            let moved: NSRange
            var touched = false
            if NSMaxRange(box) < range.location {
                moved = box
            } else if box.location >= NSMaxRange(range) {
                moved = NSRange(location: box.location + delta, length: box.length)
            } else {
                // The edit replaced some of the box's characters: drop it, search its span again.
                let start = min(box.location, range.location)
                let end = max(range.location + length, NSMaxRange(box) + delta)
                moved = NSRange(location: start, length: max(0, end - start))
                touched = true
            }
            if !touched {
                // The edited lines reach the box, or the line after it.
                touched = lines.location <= NSMaxRange(moved) + 1 && NSMaxRange(lines) > moved.location
            }
            if touched {
                region = NSUnionRange(region, NSIntersectionRange(moved, NSRange(location: 0, length: text.length)))
            } else {
                kept.append(moved)
            }
        }
        region = text.lineRange(for: NSIntersectionRange(region, NSRange(location: 0, length: text.length)))
        let found = Self.scan(text, in: region)
        boxes = found.isEmpty ? kept
            : (kept.filter { box in !found.contains { NSIntersectionRange($0, box).length > 0 } } + found).sorted { $0.location < $1.location }
    }

    /// The boxes overlapping `range`, or holding its location (also at a box's very end, its
    /// last line's line break).
    func boxes(touching range: NSRange) -> [NSRange] {
        var index = firstIndex(endingAtOrAfter: range.location)
        var out: [NSRange] = []
        while index < boxes.count {
            let box = boxes[index]
            guard box.location < NSMaxRange(range) || box.location == range.location else { break }
            out.append(box)
            index += 1
        }
        return out
    }

    /// The box holding `index` (its last line's line break included).
    func box(containing index: Int) -> NSRange? {
        let i = firstIndex(endingAtOrAfter: index)
        guard i < boxes.count, boxes[i].location <= index else { return nil }
        return boxes[i]
    }

    /// The first box whose end (`NSMaxRange`, its line break's index) is at or after `location`.
    private func firstIndex(endingAtOrAfter location: Int) -> Int {
        var low = 0, high = boxes.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(boxes[mid]) < location { low = mid + 1 } else { high = mid }
        }
        return low
    }

    // MARK: Scanning (characters only)

    /// The boxes whose header line starts inside `region` (whole lines), each walked to its end.
    static func scan(_ text: NSString, in region: NSRange) -> [NSRange] {
        var out: [NSRange] = []
        var search = region
        while search.length > 0 {
            // `[` and `!` have no case: a literal search, then the header checked in place.
            let found = text.range(of: "[!", options: .literal, range: search)
            guard found.location != NSNotFound else { break }
            let line = text.lineRange(for: NSRange(location: found.location, length: 0))
            var next = NSMaxRange(found)
            if line.location >= region.location, isHeader(text, line: line) {
                let box = walk(text, from: line)
                out.append(box)
                next = max(next, NSMaxRange(box))
            } else {
                next = max(next, NSMaxRange(line))
            }
            guard next < NSMaxRange(search) else { break }
            search = NSRange(location: next, length: NSMaxRange(search) - next)
        }
        return out
    }

    /// The box whose header is `header` (a line range): through every following quoted line up to
    /// the next header (`ExcerptBox.range(containing:)` from its first line).
    static func walk(_ text: NSString, from header: NSRange) -> NSRange {
        var end = header
        while NSMaxRange(end) < text.length {
            let next = text.lineRange(for: NSRange(location: NSMaxRange(end), length: 0))
            guard quoted(text, line: next), !isHeader(text, line: next) else { break }
            end = next
        }
        var whole = NSUnionRange(header, end)
        if whole.length > 0, text.character(at: NSMaxRange(whole) - 1) == 10 { whole.length -= 1 }
        return whole
    }

    /// Up to three spaces or tabs, then `>` (`ExcerptBox`'s `^[ \t]{0,3}>`), and where it is.
    private static func quoteMark(_ text: NSString, line: NSRange) -> Int? {
        var i = line.location
        let end = NSMaxRange(line)
        var spaces = 0
        while i < end, spaces < 3 {
            let c = text.character(at: i)
            guard c == 0x20 || c == 0x09 else { break }
            i += 1
            spaces += 1
        }
        return i < end && text.character(at: i) == 0x3E ? i : nil
    }

    static func quoted(_ text: NSString, line: NSRange) -> Bool { quoteMark(text, line: line) != nil }

    private static let marker = Array("[!excerpt]".utf16)

    /// `ExcerptBox.isHeader` (`^[ \t]{0,3}>[ \t]?\[!excerpt\]`, any case), without a regex.
    static func isHeader(_ text: NSString, line: NSRange) -> Bool {
        guard var i = quoteMark(text, line: line) else { return false }
        let end = NSMaxRange(line)
        i += 1
        if i < end, text.character(at: i) == 0x20 || text.character(at: i) == 0x09, i + 1 < end, text.character(at: i + 1) == 0x5B { i += 1 }
        guard end - i >= marker.count else { return false }
        for (offset, want) in marker.enumerated() {
            var c = text.character(at: i + offset)
            if c >= 0x41, c <= 0x5A { c += 0x20 }
            if c != want { return false }
        }
        return true
    }
}
