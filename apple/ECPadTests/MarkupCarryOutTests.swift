import AppKit
import PencilKit
import XCTest

/// Done in Mark Up hands the pen marks to Claude (2026-11-17), the pure parts: which ink is pen
/// ink and whether Claude has read it (the package's optional `readInk`), which pen strokes go once
/// their paragraph changed, and what the footer's line says.
final class MarkupCarryOutTests: XCTestCase {
    private let note = "# Plan\n\nFirst paragraph with enough words to mark.\n\nSecond paragraph, also marked.\n\nLast paragraph."

    private func stroke(_ points: [CGPoint], marker: Bool = false) -> PKStroke {
        let path = points.enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.02, size: CGSize(width: marker ? 16 : 3, height: marker ? 16 : 3),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let ink = marker ? PKInk(.marker, color: .systemYellow) : PKInk(.pen, color: .black)
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: path, creationDate: Date(timeIntervalSince1970: 0)))
    }

    private var ring: PKStroke { stroke((0...12).map { CGPoint(x: 20 + 18 * cos(Double($0) / 2), y: 10 + 8 * sin(Double($0) / 2)) }) }
    private var line: PKStroke { stroke([CGPoint(x: 0, y: 30), CGPoint(x: 120, y: 30)]) }
    private var band: PKStroke { stroke([CGPoint(x: 0, y: 8), CGPoint(x: 160, y: 8)], marker: true) }

    private func group(_ paragraph: MarkupParagraph?, index: Int, _ strokes: [PKStroke], at x: CGFloat = 0, _ y: CGFloat = 0,
                       end: Bool = false) -> MarkupInkGroup {
        MarkupInkGroup(paragraph: end ? MarkupInkGroup.noteEnd : paragraph?.id ?? "", index: index, character: 0, side: .text,
                       x: x, y: y, drawing: PKDrawing(strokes: strokes).dataRepresentation())
    }

    private func strokes(_ group: MarkupInkGroup) throws -> [PKStroke] { try PKDrawing(data: group.drawing).strokes }

    /// Pen ink is everything but the highlighter; its fingerprint ignores where the strokes sit (a
    /// group anchored again, the text moving), changes with a pen stroke drawn or erased, and never
    /// with a highlighter stroke.
    func testThePenInkFingerprintCountsOnlyPenStrokesByTheirShape() throws {
        let package = MarkupPackage.overlay(id: "p", notePath: "plan.md", text: note)
        let first = package.paragraphs[1]
        let pen = MarkupCarryOut.penFingerprint([group(first, index: 1, [ring, band])])
        XCTAssertNotNil(pen)
        XCTAssertNil(MarkupCarryOut.penFingerprint([group(first, index: 1, [band])]), "a highlighter stroke is not pen ink")
        XCTAssertNil(MarkupCarryOut.penFingerprint([]))

        // The same strokes anchored elsewhere (moved by the anchor, split into two groups).
        let moved = PKDrawing(strokes: [ring]).transformed(using: CGAffineTransform(translationX: -37.25, y: 112.5))
        var regrouped = group(first, index: 1, [], at: 37.25, -112.5)
        regrouped.drawing = moved.dataRepresentation()
        XCTAssertEqual(MarkupCarryOut.penFingerprint([regrouped, group(first, index: 1, [band])]), pen, "where it sits doesn't count")
        XCTAssertEqual(MarkupCarryOut.penFingerprint([group(first, index: 1, [ring]), group(first, index: 1, [band, band])]), pen,
                       "a highlighter stroke added changes nothing")
        XCTAssertNotEqual(MarkupCarryOut.penFingerprint([group(first, index: 1, [ring, line, band])]), pen, "a pen stroke drawn")
        XCTAssertNotEqual(MarkupCarryOut.penFingerprint([group(first, index: 1, [line])]), pen, "a pen stroke erased")
    }

    /// The package needs reading while it has pen ink Claude has not read: the stamp is that pen
    /// ink's fingerprint; ink changed since, or no stamp, reads again; highlighter-only ink never.
    func testAMarkupNeedsReadingUntilItsPenInkIsStamped() throws {
        var package = MarkupPackage.overlay(id: "p", notePath: "plan.md", text: note)
        let first = package.paragraphs[1]
        XCTAssertFalse(package.needsReading, "no ink")
        package.overlay = MarkupOverlay(width: 300, margin: 40, dark: false, tops: [0, 30, 60, 90],
                                        groups: [group(first, index: 1, [band])])
        XCTAssertFalse(package.needsReading, "only a highlight")
        package.overlay?.groups.append(group(first, index: 1, [ring]))
        XCTAssertTrue(package.needsReading, "pen ink, never read")
        package.readInk = package.penInkFingerprint
        XCTAssertFalse(package.needsReading, "read")
        package.overlay?.groups.append(group(first, index: 1, [band]))
        XCTAssertFalse(package.needsReading, "a highlight added since")
        package.overlay?.groups.append(group(first, index: 1, [line]))
        XCTAssertTrue(package.needsReading, "a pen mark added since")
        var copy = MarkupPackage.make(id: "c", notePath: "plan.md", text: note)
        copy.overlay = package.overlay
        XCTAssertFalse(copy.needsReading, "only a live-editor markup")
    }

    /// `readInk` is an optional key: written only when set, and a package written before it (or
    /// by an earlier build) decodes with none.
    func testReadInkIsAnOptionalKey() throws {
        var package = MarkupPackage.overlay(id: "p", notePath: "plan.md", text: note, created: Date(timeIntervalSince1970: 0))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let without = try encoder.encode(package)
        XCTAssertFalse(String(decoding: without, as: UTF8.self).contains("readInk"), "not written when nil")
        XCTAssertNil(try decoder.decode(MarkupPackage.self, from: without).readInk)
        package.readInk = "abc"
        let with = try encoder.encode(package)
        XCTAssertEqual(try decoder.decode(MarkupPackage.self, from: with).readInk, "abc")
        XCTAssertEqual(try decoder.decode(MarkupPackage.self, from: with), package)
    }

    /// Once Claude's changes are in: the changed paragraph's pen strokes go and its highlighter
    /// stroke stays; another paragraph's mark stays; ink below the last line goes with the last
    /// paragraph; a group left with nothing goes.
    func testPenMarksGoWithTheirChangedParagraphOnly() throws {
        let package = MarkupPackage.overlay(id: "p", notePath: "plan.md", text: note)
        let paragraphs = package.paragraphs
        XCTAssertEqual(paragraphs.count, 4)
        let changedMixed = group(paragraphs[1], index: 1, [ring, band])
        let changedPenOnly = group(paragraphs[1], index: 1, [line])
        let other = group(paragraphs[2], index: 2, [ring])
        let below = group(nil, index: -1, [line], end: true)
        let groups = [changedMixed, changedPenOnly, other, below]

        let cleared = MarkupCarryOut.clearing(groups, paragraphs: paragraphs, changed: [paragraphs[1].label])
        XCTAssertEqual(cleared.count, 3)
        XCTAssertEqual(try strokes(cleared[0]).map(\.ink.inkType), [.marker], "the highlight stays")
        XCTAssertEqual(cleared[0].paragraph, changedMixed.paragraph)
        XCTAssertEqual(cleared[1], other, "another paragraph's mark stays")
        XCTAssertEqual(cleared[2], below, "below the last line: the last paragraph's, unchanged")

        let last = MarkupCarryOut.clearing(groups, paragraphs: paragraphs, changed: [paragraphs[3].label])
        XCTAssertEqual(last, [changedMixed, changedPenOnly, other], "ink below the last line goes with the last paragraph")
        XCTAssertEqual(MarkupCarryOut.clearing(groups, paragraphs: paragraphs, changed: []), groups, "nothing changed, nothing goes")
    }

    /// Only edits, expansions, cuts, moves and typed-out handwriting apply themselves.
    func testWhatAppliesItself() {
        func edit(_ kind: MarkupEdit.Kind) -> MarkupEdit {
            MarkupEdit(paragraph: "¶1", understoodMark: "m", original: "a", revised: "b", kind: kind, rationale: "r")
        }
        XCTAssertEqual(MarkupEdit.Kind.allCases.filter { MarkupCarryOut.appliesItself(edit($0)) },
                       [.edit, .elaborate, .cut, .move, .transcribe])
    }

    /// The footer's words and buttons.
    func testTheFooterLineSaysWhatClaudeDid() {
        XCTAssertEqual(MarkupCarryLine.reading.text, "Claude is reading your marks…")
        XCTAssertEqual(MarkupCarryLine.reading.actions, [])
        let three = MarkupCarryLine.result(applied: 3, conflicts: 0, answers: 0, suggestions: 2)
        XCTAssertEqual(three.text, "Claude made 3 changes")
        XCTAssertEqual(three.actions, [.undo, .review])
        XCTAssertEqual(MarkupCarryLine.result(applied: 1, conflicts: 0, answers: 1, suggestions: 0).text, "Claude made 1 change · 1 answer")
        XCTAssertEqual(MarkupCarryLine.result(applied: 2, conflicts: 1, answers: 2, suggestions: 0).text,
                       "Claude made 2 changes · 2 answers · 1 not applied")
        let stale = MarkupCarryLine.result(applied: 0, conflicts: 2, answers: 0, suggestions: 0)
        XCTAssertEqual(stale.text, "Claude couldn't apply 2 changes")
        XCTAssertEqual(stale.actions, [.review])
        let quiet = MarkupCarryLine.result(applied: 0, conflicts: 0, answers: 0, suggestions: 0)
        XCTAssertEqual(quiet.text, "Claude found nothing to change")
        XCTAssertEqual(quiet.actions, [], "nothing to see")
        XCTAssertTrue(quiet.fades)
        let answered = MarkupCarryLine.result(applied: 0, conflicts: 0, answers: 1, suggestions: 0)
        XCTAssertEqual(answered.text, "Claude found nothing to change · 1 answer")
        XCTAssertEqual(answered.actions, [.review])
        XCTAssertEqual(MarkupCarryLine.result(applied: 0, conflicts: 0, answers: 0, suggestions: 1).actions, [.review])
        XCTAssertFalse(answered.fades)
        XCTAssertEqual(MarkupCarryLine.failed.text, "Couldn't read your marks")
        XCTAssertEqual(MarkupCarryLine.failed.actions.map(\.title), ["Try Again"])
        XCTAssertEqual(MarkupCarryLine.needsKey.text, "Add a Claude key to carry out marks")
        XCTAssertEqual(MarkupCarryLine.needsKey.actions.map(\.title), ["Settings"])
    }
}
