import CoreGraphics
import Foundation
import PencilKit

/// Mark Up on a note's live editor (2026-11-11, Eddie: "is there another solution than converting
/// it to a pdf"): the ink of the Pencil layer over the text, kept on the note's markup package
/// (`MarkupPackage.overlay`, kind `.overlay`) instead of PDF pages. Ink is stored per paragraph,
/// so it follows the words when the text column changes width (the iPhone Duo folding, rotation,
/// a new text size). Versioned: a package from a newer overlay version is not opened here.
///
/// Column space throughout: the text container's coordinates (x from the column's leading edge,
/// y down from the first line), so margins are x < 0 and x > `width`.
struct MarkupOverlay: Codable, Equatable, Sendable {
    static let version = 1
    var version = Self.version
    /// The text column's width (points) when the ink was last anchored.
    var width: CGFloat
    /// The editor's side margin then (points): pictures and exports keep up to this much room.
    var margin: CGFloat
    /// The appearance the note was shown in (exports use it; Claude's pictures are always light).
    var dark: Bool
    /// Each package paragraph's top at `width`, parallel to `MarkupPackage.paragraphs`: ink whose
    /// paragraph is later gone keeps its place relative to the nearest paragraph left.
    var tops: [CGFloat]
    var groups: [MarkupInkGroup]
}

/// What a group of strokes is measured from horizontally: its anchor character (ink on the
/// words), or the column edge it is beside (ink in a margin keeps its distance from that edge).
enum MarkupInkSide: String, Codable, Sendable {
    case text, leading, trailing
}

/// Strokes that sit together on one paragraph, kept relative to an anchor: a character of that
/// paragraph whose line's top is the vertical origin, and horizontally that character (`.text`)
/// or the column edge (`.leading`, `.trailing`).
struct MarkupInkGroup: Codable, Equatable, Sendable {
    /// The paragraph's id (`MarkupParagraph.id`: its words, so an edit elsewhere keeps it).
    var paragraph: String
    /// Its place in the package's paragraphs then (two paragraphs with the same words).
    var index: Int
    /// The anchor character, UTF-16 from the paragraph's start.
    var character: Int
    var side: MarkupInkSide
    /// The anchor point when it was anchored (column space), for ink whose paragraph is gone.
    var x: CGFloat
    var y: CGFloat
    /// `PKDrawing` data, relative to the anchor point.
    var drawing: Data
    /// Handwriting (`HandwritingInk`, 2026-11-13) only: the keys of the paragraphs before and after
    /// it when it was saved, so a paragraph whose words changed is still found between them. Mark
    /// Up leaves them out (nil keys are not written: its packages read as before).
    var previous: String?
    var next: String?

    /// `paragraph` for ink on a note with no paragraphs: kept where it was written, from the
    /// column's top (`x`, `y` are its anchor point).
    static let noteTop = ""
    /// `paragraph` for handwriting below the note's last line: it follows the end of the text.
    static let noteEnd = "end"
}

/// The note's laid-out text as the ink sees it: the editor's own layout manager on screen, an
/// offscreen one for pictures and exports (`MarkupOverlayRender`). TextKit 1, column space.
struct MarkupInkLayout {
    let layout: NSLayoutManager
    let container: NSTextContainer

    var width: CGFloat { container.size.width }
    var length: Int { layout.textStorage?.length ?? 0 }

    /// Lays the whole note out, so every position is exact (non-contiguous layout estimates).
    func ensureLayout() { layout.ensureLayout(for: container) }

    /// Lays the note out from its start through `character`, so that line's place is exact.
    func ensureLayout(through character: Int) {
        guard length > 0 else { return }
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(max(character, 0) + 1, length)))
    }

    /// The bottom of the text: its last line, the empty line after a final newline included
    /// (lays the whole note out).
    var endY: CGFloat {
        ensureLayout()
        return layout.usedRect(for: container).maxY
    }

    private func glyph(of character: Int) -> Int? {
        guard length > 0 else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: min(max(character, 0), length - 1))
        return glyph < layout.numberOfGlyphs ? glyph : nil
    }

    /// The character whose glyph is nearest `point`.
    func character(nearest point: CGPoint) -> Int {
        guard length > 0 else { return 0 }
        let glyph = layout.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: nil)
        guard glyph < layout.numberOfGlyphs else { return length - 1 }
        return layout.characterIndexForGlyph(at: glyph)
    }

    /// The first character of the line at height `y`.
    func lineStart(atY y: CGFloat) -> Int {
        guard length > 0 else { return 0 }
        let glyph = layout.glyphIndex(for: CGPoint(x: 0, y: y), in: container, fractionOfDistanceThroughGlyph: nil)
        guard glyph < layout.numberOfGlyphs else { return length - 1 }
        var line = NSRange(location: 0, length: 0)
        layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        return layout.characterIndexForGlyph(at: line.location)
    }

    /// The line holding `character`.
    func line(of character: Int) -> CGRect {
        guard let glyph = glyph(of: character) else { return .zero }
        return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    }

    /// The part of `character`'s line its glyphs use (no space before the paragraph).
    func usedLine(of character: Int) -> CGRect {
        guard let glyph = glyph(of: character) else { return .zero }
        return layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
    }

    /// Where `character`'s glyph starts on its line.
    func x(of character: Int) -> CGFloat {
        guard let glyph = glyph(of: character) else { return 0 }
        return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + layout.location(forGlyphAt: glyph).x
    }

    /// From the top of a paragraph's first line to the bottom of its last.
    func span(of paragraph: MarkupParagraph) -> ClosedRange<CGFloat> {
        let top = line(of: paragraph.location).minY
        let bottom = line(of: paragraph.location + max(paragraph.length, 1) - 1).maxY
        return top...max(top, bottom)
    }

    /// The character under `point` on a line of text (nil over a margin, a blank or a line's end).
    func character(under point: CGPoint, band: CGFloat) -> Int? {
        guard length > 0, point.x >= 0, point.x <= width else { return nil }
        let glyph = layout.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: nil)
        guard glyph < layout.numberOfGlyphs else { return nil }
        let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        guard used.insetBy(dx: -2, dy: -band).contains(point) else { return nil }
        let box = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard point.x >= box.minX - 2, point.x <= box.maxX + 2 else { return nil }
        return layout.characterIndexForGlyph(at: glyph)
    }

    /// How many lines characters `a` through `b` take.
    func lineCount(from a: Int, to b: Int) -> Int {
        guard length > 0 else { return 0 }
        let start = min(max(a, 0), length - 1), end = min(max(b, start), length - 1)
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: start, length: end - start + 1), actualCharacterRange: nil)
        var count = 0
        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, _ in count += 1 }
        return count
    }
}

/// Ink ↔ paragraphs. Pure geometry over `MarkupInkLayout`, tested on the Mac with the editor's
/// TextKit stack (`MarkupOverlayTests`).
enum MarkupInkAnchoring {
    /// Strokes this close (points) on one paragraph and side are one group and move together.
    static let groupGap: CGFloat = 12

    /// The paragraph a stroke belongs to: the one whose lines it overlaps most, else the
    /// vertically nearest (a margin doodle between paragraphs goes to the nearer one).
    static func paragraphIndex(for bounds: CGRect, in paragraphs: [MarkupParagraph], layout: MarkupInkLayout,
                               spans: inout [Int: ClosedRange<CGFloat>]) -> Int {
        let character = layout.character(nearest: CGPoint(x: min(max(bounds.midX, 0), layout.width), y: bounds.midY))
        var low = 0, high = paragraphs.count - 1, found = -1
        while low <= high {
            let mid = (low + high) / 2
            if paragraphs[mid].location <= character { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        let candidates = Set([found - 1, found, found + 1, found + 2].map { min(max($0, 0), paragraphs.count - 1) }).sorted()
        func span(_ index: Int) -> ClosedRange<CGFloat> {
            if let known = spans[index] { return known }
            let value = layout.span(of: paragraphs[index])
            spans[index] = value
            return value
        }
        var best = candidates[0], bestOverlap = -CGFloat.infinity, bestDistance = CGFloat.infinity
        for index in candidates {
            let extent = span(index)
            let overlap = min(bounds.maxY, extent.upperBound) - max(bounds.minY, extent.lowerBound)
            let distance = overlap > 0 ? 0 : min(abs(bounds.minY - extent.upperBound), abs(bounds.maxY - extent.lowerBound))
            if overlap > bestOverlap + 0.5 || (overlap <= 0 && bestOverlap <= 0 && distance < bestDistance) {
                best = index
                bestOverlap = overlap
                bestDistance = distance
            }
        }
        return best
    }

    /// The drawing (column space) as groups anchored to `paragraphs`.
    static func anchor(_ drawing: PKDrawing, paragraphs: [MarkupParagraph], layout: MarkupInkLayout) -> [MarkupInkGroup] {
        let strokes = drawing.strokes
        guard !strokes.isEmpty else { return [] }
        // A note with no paragraphs (empty, or only a title's `# `): the ink stays where it was
        // written, measured from the column's top (it was dropped before 2026-11-13).
        guard !paragraphs.isEmpty, layout.length > 0 else { return unanchored(strokes, width: layout.width) }
        var spans: [Int: ClosedRange<CGFloat>] = [:]
        let bounds = strokes.map(\.renderBounds)
        let keys: [(paragraph: Int, side: MarkupInkSide)] = bounds.map { box in
            let side: MarkupInkSide = box.midX < 0 ? .leading : box.midX > layout.width ? .trailing : .text
            return (paragraphIndex(for: box, in: paragraphs, layout: layout, spans: &spans), side)
        }
        // Strokes of one paragraph and side that touch (within `groupGap`) form one group.
        var parent = Array(strokes.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        let grown = bounds.map { $0.insetBy(dx: -groupGap / 2, dy: -groupGap / 2) }
        for i in strokes.indices {
            for j in (i + 1)..<strokes.count where keys[i].paragraph == keys[j].paragraph && keys[i].side == keys[j].side
                && grown[i].intersects(grown[j]) {
                let a = root(i), b = root(j)
                if a != b { parent[b] = a }
            }
        }
        var order: [Int] = []
        var members: [Int: [Int]] = [:]
        for i in strokes.indices {
            let r = root(i)
            if members[r] == nil { order.append(r) }
            members[r, default: []].append(i)
        }
        return order.map { r in
            let indices = members[r] ?? []
            let box = indices.map { bounds[$0] }.reduce(CGRect.null) { $0.union($1) }
            let (index, side) = keys[r]
            let paragraph = paragraphs[index]
            let first = paragraph.location, last = paragraph.location + max(paragraph.length, 1) - 1
            let character: Int
            switch side {
            case .text:
                character = min(max(layout.character(nearest: CGPoint(x: box.midX, y: box.midY)), first), last)
            case .leading, .trailing:
                let extent = spans[index] ?? layout.span(of: paragraph)
                character = min(max(layout.lineStart(atY: min(max(box.minY, extent.lowerBound), extent.upperBound - 0.5)), first), last)
            }
            let origin = anchorPoint(side: side, character: character, layout: layout)
            let local = PKDrawing(strokes: indices.map { strokes[$0] })
                .transformed(using: CGAffineTransform(translationX: -origin.x, y: -origin.y))
            return MarkupInkGroup(paragraph: paragraph.id, index: index, character: character - first, side: side,
                                  x: origin.x, y: origin.y, drawing: local.dataRepresentation())
        }
    }

    /// Strokes with no paragraph to hold them, one group per side, each from its column edge at
    /// the top (`MarkupInkGroup.noteTop`).
    static func unanchored(_ strokes: [PKStroke], width: CGFloat, paragraph: String = MarkupInkGroup.noteTop,
                           y: CGFloat = 0) -> [MarkupInkGroup] {
        var sides: [MarkupInkSide: [PKStroke]] = [:]
        var order: [MarkupInkSide] = []
        for stroke in strokes {
            let side: MarkupInkSide = stroke.renderBounds.midX > width ? .trailing : .leading
            if sides[side] == nil { order.append(side) }
            sides[side, default: []].append(stroke)
        }
        return order.map { side in
            let origin = CGPoint(x: side == .trailing ? width : 0, y: y)
            let local = PKDrawing(strokes: sides[side] ?? []).transformed(using: CGAffineTransform(translationX: -origin.x, y: -origin.y))
            return MarkupInkGroup(paragraph: paragraph, index: -1, character: 0, side: side, x: origin.x, y: origin.y,
                                  drawing: local.dataRepresentation())
        }
    }

    /// The anchor point of a group on `character` (column space).
    static func anchorPoint(side: MarkupInkSide, character: Int, layout: MarkupInkLayout) -> CGPoint {
        let top = layout.line(of: character).minY
        switch side {
        case .text: return CGPoint(x: layout.x(of: character), y: top)
        case .leading: return CGPoint(x: 0, y: top)
        case .trailing: return CGPoint(x: layout.width, y: top)
        }
    }

    /// Which of `paragraphs` a group is on: its id, the nearest to where it was when two share
    /// the words.
    static func resolve(_ group: MarkupInkGroup, in paragraphs: [MarkupParagraph]) -> Int? {
        paragraphs.indices.filter { paragraphs[$0].id == group.paragraph }.min { abs($0 - group.index) < abs($1 - group.index) }
    }

    /// Where a group goes now: its anchor in today's layout (its last point when its paragraph is not found).
    static func origin(of group: MarkupInkGroup, in paragraphs: [MarkupParagraph], layout: MarkupInkLayout) -> CGPoint {
        guard let index = resolve(group, in: paragraphs) else { return CGPoint(x: group.x, y: group.y) }
        let paragraph = paragraphs[index]
        let character = paragraph.location + min(group.character, max(paragraph.length - 1, 0))
        return anchorPoint(side: group.side, character: character, layout: layout)
    }

    /// The groups as one drawing in column space, each on its paragraph as laid out now.
    static func place(_ groups: [MarkupInkGroup], paragraphs: [MarkupParagraph], layout: MarkupInkLayout) -> PKDrawing {
        var strokes: [PKStroke] = []
        for group in groups {
            guard let ink = try? PKDrawing(data: group.drawing) else { continue }
            let origin = origin(of: group, in: paragraphs, layout: layout)
            strokes += ink.transformed(using: CGAffineTransform(translationX: origin.x, y: origin.y)).strokes
        }
        return PKDrawing(strokes: strokes)
    }

    /// Old paragraph index → new, in order, by their words (a paragraph whose words changed, or
    /// that was deleted, has none). Pure.
    static func match(_ old: [MarkupParagraph], to new: [MarkupParagraph]) -> [Int?] {
        // By normalized words, not ids: an id also hashes the note's path, which a rename changes.
        matchKeys(old.map { MarginParagraphs.normalized($0.text) }, to: new.map { MarginParagraphs.normalized($0.text) })
    }

    /// Old key index → new, in order (each old key takes the first equal new key after the last
    /// match; none when it is gone). Pure.
    static func matchKeys(_ old: [String], to new: [String]) -> [Int?] {
        var next = 0
        return old.map { wanted in
            guard next < new.count, let found = new[next...].firstIndex(of: wanted) else { return nil }
            next = found + 1
            return found
        }
    }

    /// The groups of a saved overlay for the note's text now (its words changed since): a group
    /// on a paragraph still there stays on it; a group whose paragraph is gone keeps its place
    /// relative to the nearest paragraph left (by the tops stored when it was saved). Pure.
    static func rebase(_ overlay: MarkupOverlay, from old: [MarkupParagraph], to new: [MarkupParagraph]) -> [MarkupInkGroup] {
        let map = match(old, to: new)
        let survivors = old.indices.filter { map[$0] != nil }
        let hasTops = overlay.tops.count == old.count
        return overlay.groups.compactMap { group in
            var moved = group
            if let at = resolve(group, in: old), let now = map[at] {
                // The paragraph's id now: an id hashes the note's path too, so after a rename the
                // old one names no paragraph and the group would sit at its stored point.
                moved.paragraph = new[now].id
                moved.index = now
                return moved
            }
            guard !survivors.isEmpty else { return group }
            let was = resolve(group, in: old) ?? group.index
            let nearest = survivors.min { lhs, rhs in
                hasTops ? abs(overlay.tops[lhs] - group.y) < abs(overlay.tops[rhs] - group.y) : abs(lhs - was) < abs(rhs - was)
            } ?? survivors[0]
            guard let now = map[nearest], let ink = try? PKDrawing(data: group.drawing) else { return group }
            // Re-anchored on that paragraph's first character: its line top is the stored top;
            // ink on the words keeps its distance from the column's edge.
            let dx = group.side == .text ? group.x : 0
            let dy = hasTops ? group.y - overlay.tops[nearest] : 0
            moved.paragraph = new[now].id
            moved.index = now
            moved.character = 0
            moved.side = group.side == .trailing ? .trailing : .leading
            moved.drawing = ink.transformed(using: CGAffineTransform(translationX: dx, y: dy)).dataRepresentation()
            return moved
        }
    }

    /// Each paragraph's top now (`MarkupOverlay.tops`).
    static func tops(_ paragraphs: [MarkupParagraph], layout: MarkupInkLayout) -> [CGFloat] {
        paragraphs.map { layout.line(of: $0.location).minY }
    }
}

#if DEBUG
extension MarkupInkAnchoring {
    /// Ink for tests and the UI tests' launch argument (the Simulator has no Pencil), on the first
    /// paragraph of six words or more: a pen ring round its first words, a mark in each margin
    /// beside it, and a highlighter stroke along its first line. Column space.
    static func sampleInk(paragraphs: [MarkupParagraph], layout: MarkupInkLayout) -> PKDrawing {
        guard let paragraph = paragraphs.first(where: { $0.text.split(separator: " ").count >= 6 }) ?? paragraphs.first else {
            return PKDrawing()
        }
        let line = layout.usedLine(of: paragraph.location + min(4, max(paragraph.length - 1, 0)))
        func stroke(_ points: [CGPoint], ink: PKInk, width: CGFloat) -> PKStroke {
            let path = points.enumerated().map { index, point in
                PKStrokePoint(location: point, timeOffset: Double(index) * 0.02, size: CGSize(width: width, height: width),
                              opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            return PKStroke(ink: ink, path: PKStrokePath(controlPoints: path, creationDate: Date()))
        }
        let pen = PKInk(.pen, color: PlatformColor.black)
        let ring = (0...28).map { step -> CGPoint in
            let angle = Double(step) / 28 * 2 * .pi
            return CGPoint(x: 52 + 58 * cos(angle), y: line.midY + line.height * 0.8 * sin(angle))
        }
        let width = layout.width
        let trailing = [CGPoint(x: width + 5, y: line.minY), CGPoint(x: width + 14, y: line.minY),
                        CGPoint(x: width + 14, y: line.maxY + 24), CGPoint(x: width + 5, y: line.maxY + 24)]
        let leading = [CGPoint(x: -14, y: line.midY - 6), CGPoint(x: -5, y: line.midY + 6),
                       CGPoint(x: -14, y: line.midY + 6), CGPoint(x: -5, y: line.midY - 6)]
        let marker = [CGPoint(x: 2, y: line.midY), CGPoint(x: min(width * 0.6, 220), y: line.midY)]
        return PKDrawing(strokes: [stroke(ring, ink: pen, width: 3), stroke(trailing, ink: pen, width: 3),
                                   stroke(leading, ink: pen, width: 3),
                                   stroke(marker, ink: PKInk(.marker, color: PlatformColor.systemYellow), width: 16)])
    }
}
#endif
