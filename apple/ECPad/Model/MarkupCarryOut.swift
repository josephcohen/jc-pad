import CryptoKit
import Foundation
import PencilKit

/// Done in Mark Up hands the pen marks to Claude (2026-11-17; Eddie: “when i markup a note in
/// markdown, claude should implement my changes, for example if i cross something out or leave a
/// note”). The rule he can predict: Done hands your pen marks to Claude, who carries them out in the
/// note; highlights stay highlights; Undo puts it back.
///
/// The pure parts, tested on the Mac: which ink is pen ink and whether Claude has read it, which
/// changes apply themselves, which pen strokes go once their paragraph changed, and what the
/// footer's line says. The flow is `MarkupCarryAppModel.swift` (iPhone and iPad).
enum MarkupCarryOut {
    /// Highlighter strokes are highlights, never marks for Claude.
    static func isPen(_ stroke: PKStroke) -> Bool { stroke.ink.inkType != .marker }

    /// The pen ink of a markup as a fingerprint, nil without any. Each stroke counts by its ink and
    /// its shape (points from its own first point, whole points), never by where it sits: anchoring
    /// again (a new stroke joining its group, the note's text moving above it) leaves it the same,
    /// so only a pen stroke drawn, erased or reshaped asks Claude again. A highlighter stroke never
    /// changes it.
    static func penFingerprint(_ groups: [MarkupInkGroup]) -> String? {
        var strokes: [String] = []
        for group in groups {
            guard let drawing = try? PKDrawing(data: group.drawing) else { continue }
            for stroke in drawing.strokes where isPen(stroke) {
                let points = stroke.path.map { $0.location.applying(stroke.transform) }
                guard let first = points.first else { continue }
                var shape = stroke.ink.inkType.rawValue
                for point in points {
                    shape += String(format: "|%.0f,%.0f", point.x - first.x, point.y - first.y)
                }
                strokes.append(shape)
            }
        }
        guard !strokes.isEmpty else { return nil }
        var hash = SHA256()
        for shape in strokes.sorted() { hash.update(data: Data((shape + "\n").utf8)) }
        return hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The kinds carried out by themselves; a `suggestion` waits for the review, a `comment` (an
    /// answer, or what couldn't be read) is never inserted.
    static func appliesItself(_ edit: MarkupEdit) -> Bool {
        switch edit.kind {
        case .edit, .elaborate, .cut, .move, .transcribe: true
        case .comment, .suggestion: false
        }
    }

    /// The groups once Claude's changes are in the note: on each paragraph that received one
    /// (`changed`: its labels), the pen strokes go and highlighter strokes stay; a group with
    /// nothing left goes. Ink below the last line (`noteEnd`) goes with the last paragraph; ink on
    /// other paragraphs stays (it was not carried out). Pure.
    static func clearing(_ groups: [MarkupInkGroup], paragraphs: [MarkupParagraph], changed: Set<String>) -> [MarkupInkGroup] {
        let hit = Set(paragraphs.indices.filter { changed.contains(paragraphs[$0].label) })
        guard !hit.isEmpty else { return groups }
        return groups.compactMap { group in
            let index = group.paragraph == MarkupInkGroup.noteEnd
                ? paragraphs.indices.last
                : MarkupInkAnchoring.resolve(group, in: paragraphs)
            guard let index, hit.contains(index), let drawing = try? PKDrawing(data: group.drawing) else { return group }
            let kept = drawing.strokes.filter { !isPen($0) }
            guard kept.count != drawing.strokes.count else { return group }
            guard !kept.isEmpty else { return nil }
            var cleared = group
            cleared.drawing = PKDrawing(strokes: kept).dataRepresentation()
            return cleared
        }
    }
}

/// The note's footer line while Claude reads the marks and after (the word count's place, as
/// Claude's filing line): labeled text buttons, never a sheet or a panel of its own.
enum MarkupCarryLine: Equatable, Sendable {
    enum Action: String, Equatable, Sendable, Identifiable {
        case undo, review, tryAgain, settings
        var id: String { rawValue }
        var title: String {
            switch self {
            case .undo: "Undo"
            case .review: "Review"
            case .tryAgain: "Try Again"
            case .settings: "Settings"
            }
        }
    }

    case reading
    /// `changes` applied (> 0); `answers`: comment cards; `notApplied`: changes whose paragraph
    /// changed meanwhile.
    case made(changes: Int, answers: Int, notApplied: Int)
    /// Nothing applied because every change's paragraph changed meanwhile.
    case notApplied(changes: Int, answers: Int)
    /// Nothing to apply; `review`: there are answers or suggestions to see.
    case nothing(answers: Int, review: Bool)
    case failed
    case needsKey

    /// The line for a finished read.
    static func result(applied: Int, conflicts: Int, answers: Int, suggestions: Int) -> MarkupCarryLine {
        if applied > 0 { return .made(changes: applied, answers: answers, notApplied: conflicts) }
        if conflicts > 0 { return .notApplied(changes: conflicts, answers: answers) }
        return .nothing(answers: answers, review: answers + suggestions > 0)
    }

    var text: String {
        switch self {
        case .reading: return "Claude is reading your marks…"
        case .made(let changes, let answers, let notApplied):
            return (["Claude made \(Self.count(changes, "change"))"] + Self.details(answers: answers, notApplied: notApplied))
                .joined(separator: " · ")
        case .notApplied(let changes, let answers):
            return (["Claude couldn't apply \(Self.count(changes, "change"))"] + Self.details(answers: answers, notApplied: 0))
                .joined(separator: " · ")
        case .nothing(let answers, _):
            return (["Claude found nothing to change"] + Self.details(answers: answers, notApplied: 0)).joined(separator: " · ")
        case .failed: return "Couldn't read your marks"
        case .needsKey: return "Add a Claude key to carry out marks"
        }
    }

    var actions: [Action] {
        switch self {
        case .reading: []
        case .made: [.undo, .review]
        case .notApplied: [.review]
        case .nothing(_, let review): review ? [.review] : []
        case .failed: [.tryAgain]
        case .needsKey: [.settings]
        }
    }

    /// Nothing to tap: it goes by itself after a moment (`MarkupCarryOut.quietLineDuration`).
    var fades: Bool { self != .reading && actions.isEmpty }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    private static func details(answers: Int, notApplied: Int) -> [String] {
        (answers > 0 ? [count(answers, "answer")] : []) + (notApplied > 0 ? ["\(notApplied) not applied"] : [])
    }
}

extension MarkupCarryOut {
    /// How long a line with nothing to tap stays (“Claude found nothing to change”).
    static let quietLineDuration: Duration = .seconds(6)
}
