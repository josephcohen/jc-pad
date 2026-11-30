import CoreGraphics
import CryptoKit
import Foundation
import PencilKit

/// Apple Pencil handwriting on a note (2026-11-13; Eddie: "write a note like I can in the iOS notes
/// app using the Apple Pencil"). Ink only: never turned into text, never read by Claude, never in
/// the `.md` file. The Pencil on any note writes (iPhone, iPad); the Mac draws it read-only.
///
/// While the note is open the editor keeps each group of strokes on an anchor that moves with the
/// text: a character (shifted by every edit, as the note's highlights are), the end of the text
/// (ink written below the last line, so typing more pushes it down instead of running under it) or
/// the column's top (a note with no paragraphs yet). The strokes are relative to the anchor point
/// (`MarkupInkAnchoring`'s rules: on the words, from a character; in a margin, from that column
/// edge). Saved, each group is a `MarkupInkGroup` keyed by its paragraph's words and its
/// neighbours' (`HandwritingFile`), so it finds its paragraph again after edits made elsewhere.
struct HandwritingGroup: Equatable {
    enum Anchor: Equatable, Sendable {
        /// A character of the note's text (UTF-16).
        case character(Int)
        /// The bottom of the text (`MarkupInkLayout.endY`).
        case end
        /// The column's top.
        case top
    }

    var anchor: Anchor
    var side: MarkupInkSide
    /// The strokes, relative to the anchor point.
    var drawing: PKDrawing
    /// `drawing` as stored (`PKDrawing.dataRepresentation`), kept with it.
    var data: Data
    /// The anchor point where the group was last placed (column space).
    var origin: CGPoint

    init(anchor: Anchor, side: MarkupInkSide, drawing: PKDrawing, data: Data? = nil, origin: CGPoint) {
        self.anchor = anchor
        self.side = side
        self.drawing = drawing
        self.data = data ?? drawing.dataRepresentation()
        self.origin = origin
    }

    static func == (lhs: HandwritingGroup, rhs: HandwritingGroup) -> Bool {
        lhs.anchor == rhs.anchor && lhs.side == rhs.side && lhs.data == rhs.data && lhs.origin == rhs.origin
    }

    /// Measured from its column edge from now on, where it is now: a group whose character went
    /// (deleted, typed over) or whose paragraph is gone keeps its place across the line.
    mutating func measureFromEdge() {
        guard side == .text else { return }
        drawing = drawing.transformed(using: CGAffineTransform(translationX: origin.x, y: 0))
        data = drawing.dataRepresentation()
        side = .leading
        origin.x = 0
    }
}

/// A note's handwriting as the editor holds it (pure; tested on the Mac with the editor's TextKit
/// stack, `HandwritingTests`).
struct HandwritingInk: Equatable {
    var groups: [HandwritingGroup] = []

    var isEmpty: Bool { groups.isEmpty }

    /// The paragraphs handwriting anchors to: every block of the note (headings their own), keyed
    /// by its words alone (no path: a rename or move keeps every key).
    static func paragraphs(_ text: String) -> [MarkupParagraph] {
        MarkupParagraph.numbered(MarginParagraphs.blocks(text, path: ""))
    }

    // MARK: Anchoring what the Pencil wrote

    /// `drawing` (column space, on the layout as it is now) as groups: strokes below the last line
    /// follow the end of the text; the rest go to their paragraphs (`MarkupInkAnchoring.anchor`),
    /// or stay at their place from the column's top when the note has no paragraph.
    static func anchor(_ drawing: PKDrawing, paragraphs: [MarkupParagraph], layout: MarkupInkLayout) -> HandwritingInk {
        let strokes = drawing.strokes
        guard !strokes.isEmpty else { return HandwritingInk() }
        let end = layout.endY
        var below: [PKStroke] = []
        var rest: [PKStroke] = []
        for stroke in strokes {
            if stroke.renderBounds.midY > end { below.append(stroke) } else { rest.append(stroke) }
        }
        let anchored = MarkupInkAnchoring.anchor(PKDrawing(strokes: rest), paragraphs: paragraphs, layout: layout)
            + MarkupInkAnchoring.unanchored(below, width: layout.width, paragraph: MarkupInkGroup.noteEnd, y: end)
        return HandwritingInk(groups: anchored.compactMap { group in
            guard let ink = try? PKDrawing(data: group.drawing) else { return nil }
            let anchor: HandwritingGroup.Anchor
            switch group.paragraph {
            case MarkupInkGroup.noteEnd: anchor = .end
            case MarkupInkGroup.noteTop: anchor = .top
            default:
                guard paragraphs.indices.contains(group.index) else { return nil }
                anchor = .character(paragraphs[group.index].location + group.character)
            }
            return HandwritingGroup(anchor: anchor, side: group.side, drawing: ink, data: group.drawing,
                                    origin: CGPoint(x: group.x, y: group.y))
        })
    }

    // MARK: Following the text

    /// The characters at `range` became `length` new ones (the text is `total` long now): every
    /// anchor after them shifts; a group whose character went goes with the text that took its
    /// place (the end of the text when nothing did), measured from its column edge where it was.
    /// No layout here: it runs inside the storage's edit.
    mutating func shift(replacing range: NSRange, with length: Int, total: Int) {
        let delta = length - range.length
        for index in groups.indices {
            guard case .character(let character) = groups[index].anchor, character >= range.location else { continue }
            if character >= NSMaxRange(range) {
                groups[index].anchor = .character(character + delta)
                continue
            }
            groups[index].measureFromEdge()
            groups[index].anchor = range.location < total ? .character(range.location) : .end
        }
    }

    /// Where `group` goes on `layout` now (column space). `end` is the text's bottom, asked for
    /// only when a group needs it.
    static func origin(of group: HandwritingGroup, layout: MarkupInkLayout, end: () -> CGFloat) -> CGPoint {
        let edge: CGFloat = group.side == .trailing ? layout.width : 0
        switch group.anchor {
        case .top: return CGPoint(x: edge, y: 0)
        case .end: return CGPoint(x: edge, y: end())
        case .character(let character):
            guard layout.length > 0 else { return CGPoint(x: edge, y: 0) }
            return MarkupInkAnchoring.anchorPoint(side: group.side, character: min(max(character, 0), layout.length - 1), layout: layout)
        }
    }

    /// Every group put on `layout` as it is now (`moved`: one moved, the shown ink is redrawn).
    /// `limit`: the last character that can be on screen; a group anchored past it keeps its last
    /// place for now (`deferred`) and is placed when the text near it is shown, so typing at the
    /// top of a long note never lays out the rest of it for ink far below.
    @discardableResult
    mutating func place(on layout: MarkupInkLayout, through limit: Int? = nil) -> (moved: Bool, deferred: Bool) {
        guard !groups.isEmpty else { return (false, false) }
        let length = layout.length
        func due(_ group: HandwritingGroup) -> Bool {
            guard let limit else { return true }
            switch group.anchor {
            case .top: return true
            case .character(let character): return character <= limit
            case .end: return limit >= length - 1
            }
        }
        // Exact places: laid out from the start through the furthest anchor placed (the whole
        // note when ink follows its end); a non-contiguous layout only estimates the rest.
        var endY: CGFloat?
        let furthest = groups.compactMap { group -> Int? in
            if case .character(let character) = group.anchor, due(group) { return character }
            return nil
        }.max()
        if let furthest { layout.ensureLayout(through: furthest) }
        var moved = false, deferred = false
        for index in groups.indices {
            guard due(groups[index]) else { deferred = true; continue }
            let now = Self.origin(of: groups[index], layout: layout) {
                if let endY { return endY }
                let value = layout.endY
                endY = value
                return value
            }
            if now != groups[index].origin {
                groups[index].origin = now
                moved = true
            }
        }
        return (moved, deferred)
    }

    /// The groups as one drawing in column space, each at its last placed anchor point.
    var placed: PKDrawing {
        PKDrawing(strokes: groups.flatMap { group in
            group.drawing.transformed(using: CGAffineTransform(translationX: group.origin.x, y: group.origin.y)).strokes
        })
    }

    // MARK: Saving and reading back

    /// What a save needs of a group (taken on the main actor, frozen off it).
    struct Source: Equatable, Sendable {
        var anchor: HandwritingGroup.Anchor
        var side: MarkupInkSide
        var origin: CGPoint
        var data: Data
    }

    var sources: [Source] { groups.map { Source(anchor: $0.anchor, side: $0.side, origin: $0.origin, data: $0.data) } }

    /// The groups as stored for `text`: each on its paragraph's key with its character from the
    /// paragraph's start and the keys of the paragraphs either side. Pure (runs off the main actor).
    static func freeze(_ sources: [Source], text: String) -> [MarkupInkGroup] {
        let blocks = paragraphs(text)
        return sources.map { source in
            var group = MarkupInkGroup(paragraph: MarkupInkGroup.noteTop, index: -1, character: 0, side: source.side,
                                       x: source.origin.x, y: source.origin.y, drawing: source.data)
            switch source.anchor {
            case .top: break
            case .end: group.paragraph = MarkupInkGroup.noteEnd
            case .character(let character):
                guard !blocks.isEmpty else {
                    // No paragraph left to hold it (only a title's `#`, a code block): kept where it
                    // is, from the column's top.
                    let ink = (try? PKDrawing(data: source.data)) ?? PKDrawing()
                    let absolute = ink.transformed(using: CGAffineTransform(translationX: source.origin.x, y: source.origin.y))
                    group.side = .leading
                    group.x = 0
                    group.y = 0
                    group.drawing = absolute.dataRepresentation()
                    return group
                }
                let at = blocks.lastIndex { $0.location <= character } ?? 0
                group.paragraph = blocks[at].id
                group.index = at
                group.character = character - blocks[at].location
                group.previous = at > 0 ? blocks[at - 1].id : nil
                group.next = at + 1 < blocks.count ? blocks[at + 1].id : nil
            }
            return group
        }
    }

    /// Stored groups on `text` as it reads now: a group's paragraph by its words (the nearest
    /// to where it was when two share them), else the paragraph between its old neighbours (its
    /// words were edited), else the text that took its place (its paragraph is gone; measured from
    /// the column edge), else the end of the text. Pure.
    static func thaw(_ stored: [MarkupInkGroup], text: String) -> HandwritingInk {
        let blocks = paragraphs(text)
        let length = (text as NSString).length
        return HandwritingInk(groups: stored.compactMap { group in
            guard let ink = try? PKDrawing(data: group.drawing) else { return nil }
            var live = HandwritingGroup(anchor: .top, side: group.side, drawing: ink, data: group.drawing,
                                        origin: CGPoint(x: group.x, y: group.y))
            switch group.paragraph {
            case MarkupInkGroup.noteEnd: live.anchor = .end
            case MarkupInkGroup.noteTop: live.anchor = .top
            default:
                if let found = paragraph(of: group, in: blocks) {
                    let (at, exact) = found
                    let block = blocks[at]
                    // Its own words: the same offset (a place in the blank after it too); an edited
                    // paragraph: no further than its last character.
                    let offset = exact ? group.character : min(group.character, max(block.length - 1, 0))
                    live.anchor = .character(min(max(block.location + offset, 0), max(length - 1, 0)))
                } else if let at = successor(of: group, in: blocks) {
                    live.measureFromEdge()
                    live.anchor = .character(blocks[at].location)
                } else {
                    live.measureFromEdge()
                    live.anchor = .end
                }
            }
            return live
        })
    }

    // MARK: A note's markup, shown outside Mark Up

    /// A note's markup (Mark Up's groups, saved on `stored`) as ink on the note's paragraphs now
    /// (`paragraphs`, numbered as Mark Up numbers them): each group on the character Mark Up
    /// places it on (`MarkupInkAnchoring.origin`), after the same re-anchoring by words Mark Up
    /// does on opening (`rebase`), so it shows where Mark Up shows it and then follows typing like
    /// handwriting. A group Mark Up can't put on a paragraph keeps its stored place. Pure.
    static func markup(_ overlay: MarkupOverlay, stored: [MarkupParagraph], on paragraphs: [MarkupParagraph]) -> HandwritingInk {
        let groups = stored == paragraphs ? overlay.groups : MarkupInkAnchoring.rebase(overlay, from: stored, to: paragraphs)
        return HandwritingInk(groups: groups.compactMap { group in
            guard let ink = try? PKDrawing(data: group.drawing) else { return nil }
            guard let at = MarkupInkAnchoring.resolve(group, in: paragraphs) else {
                // Where Mark Up draws it: its stored anchor point, measured from the column's top.
                let absolute = ink.transformed(using: CGAffineTransform(translationX: group.x, y: group.y))
                return HandwritingGroup(anchor: .top, side: .leading, drawing: absolute, origin: .zero)
            }
            let paragraph = paragraphs[at]
            let character = paragraph.location + min(group.character, max(paragraph.length - 1, 0))
            return HandwritingGroup(anchor: .character(character), side: group.side, drawing: ink, data: group.drawing,
                                    origin: CGPoint(x: group.x, y: group.y))
        })
    }

    /// The paragraph `group` was saved on: by its key (nearest to its old index), else the one
    /// between its old neighbours. `exact`: found by its own words.
    static func paragraph(of group: MarkupInkGroup, in blocks: [MarkupParagraph]) -> (Int, exact: Bool)? {
        func nearest(_ indices: [Int]) -> Int? { indices.min { abs($0 - group.index) < abs($1 - group.index) } }
        if let at = nearest(blocks.indices.filter({ blocks[$0].id == group.paragraph })) { return (at, true) }
        let between = blocks.indices.filter { at in
            (at > 0 ? blocks[at - 1].id == group.previous : group.previous == nil)
                && (at + 1 < blocks.count ? blocks[at + 1].id == group.next : group.next == nil)
        }
        return nearest(between).map { ($0, false) }
    }

    /// Where ink whose paragraph is gone goes: the paragraph after its old previous one (what took
    /// its place), else its old next one, else the paragraph now at its old index.
    static func successor(of group: MarkupInkGroup, in blocks: [MarkupParagraph]) -> Int? {
        guard !blocks.isEmpty else { return nil }
        func nearest(_ key: String?) -> Int? {
            guard let key else { return nil }
            return blocks.indices.filter { blocks[$0].id == key }.min { abs($0 - group.index) < abs($1 - group.index) }
        }
        if let before = nearest(group.previous) { return min(before + 1, blocks.count - 1) }
        if let after = nearest(group.next) { return after }
        return min(max(group.index, 0), blocks.count - 1)
    }
}

// MARK: - The file

/// One note's handwriting: `<library>/.ecpad/handwriting/<key>.json`, where the key is the first
/// 32 hex digits of the SHA-256 of the note's library path (Unicode NFC), so opening a note reads
/// one file and a rename moves one. Versioned: a file from a newer schema, or one that can't be
/// decoded, is never read as empty and never written over. Nothing is ever written into the note.
struct HandwritingFile: Codable, Equatable, Sendable {
    static let schema = 1
    var schema = Self.schema
    /// The note's library path when this was written (the file is found by the path's key).
    var note: String
    var modified: Date
    /// The column width the ink was last anchored at (points; informational).
    var width: CGFloat
    var groups: [MarkupInkGroup]
}

/// What reading a note's handwriting found.
enum HandwritingRead: Equatable, Sendable {
    /// No handwriting yet.
    case none
    /// In iCloud, not on this device yet (a download was asked for).
    case downloading
    case ink(HandwritingFile)
    /// Damaged, or from a newer EC Pad: left alone (never written over).
    case unreadable
}

/// A file's state as this device last read or wrote it: another device's change is one this
/// device did not see (the 2026-11-12 lesson: judged against the looker's own stamp).
enum HandwritingStamp: Equatable, Sendable {
    case none
    case pending
    case file(Date, Int)
}

enum HandwritingStore {
    static let relativeFolder = ".ecpad/handwriting"
    /// The highlights package of a note's handwriting highlighter strokes (`.ecpad/highlights/`).
    static let highlightsPrefix = "handwriting-"

    static func root(in library: URL) -> URL {
        library.appendingPathComponent(relativeFolder, isDirectory: true)
    }

    /// The note's file name: its path's key (NFC first, so a name iCloud or a filesystem
    /// decomposed keeps its file).
    static func fileName(for path: String) -> String {
        let digest = SHA256.hash(data: Data(path.precomposedStringWithCanonicalMapping.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    static func url(for path: String, in root: URL) -> URL {
        root.appendingPathComponent(fileName(for: path))
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private struct SchemaProbe: Decodable { var schema: Int }

    /// The note's handwriting. Never hydrates a file still in iCloud (it asks for it and says so);
    /// call off the main actor.
    static func read(path: String, in root: URL,
                     isDataless: (URL) -> Bool = MaterializedFile.isDataless,
                     requestDownload: (URL) -> Void = MaterializedFile.requestDownload) -> HandwritingRead {
        let url = url(for: path, in: root)
        if MaterializedFile.isPending(url, isDataless: isDataless, requestDownload: requestDownload) { return .downloading }
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        return decode(data)
    }

    static func decode(_ data: Data) -> HandwritingRead {
        guard let probe = try? decoder.decode(SchemaProbe.self, from: data), probe.schema == HandwritingFile.schema,
              let file = try? decoder.decode(HandwritingFile.self, from: data) else { return .unreadable }
        return .ink(file)
    }

    static func encode(_ file: HandwritingFile) throws -> Data { try encoder.encode(file) }

    /// Writes `file` for its note (coordinated, atomic); ink all erased removes the file.
    static func write(_ file: HandwritingFile, in root: URL) throws {
        guard !file.groups.isEmpty else { return try remove(path: file.note, in: root) }
        try SharedLibraryFile.write(encode(file), to: url(for: file.note, in: root))
    }

    /// Removes the note's file (or its iCloud placeholder), if any.
    static func remove(path: String, in root: URL) throws {
        let url = url(for: path, in: root)
        for target in [url, MaterializedFile.placeholderURL(for: url)] where FileManager.default.fileExists(atPath: target.path) {
            var coordination: NSError?
            var failure: Error?
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: .forDeleting, error: &coordination) { found in
                do { try FileManager.default.removeItem(at: found) } catch { failure = error }
            }
            if let error = coordination ?? failure { throw error }
        }
    }

    /// The note at `from` is now at `to`: its file follows (one still in iCloud too, by its
    /// placeholder). A stale file at the destination is replaced. False when there was none.
    @discardableResult
    static func move(from: String, to: String, in root: URL) throws -> Bool {
        guard from != to else { return false }
        let source = url(for: from, in: root), destination = url(for: to, in: root)
        let fm = FileManager.default
        let pair: (URL, URL)
        if fm.fileExists(atPath: source.path) {
            pair = (source, destination)
        } else if fm.fileExists(atPath: MaterializedFile.placeholderURL(for: source).path) {
            pair = (MaterializedFile.placeholderURL(for: source), MaterializedFile.placeholderURL(for: destination))
        } else {
            return false
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try remove(path: to, in: root)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordination: NSError?
        var failure: Error?
        coordinator.coordinate(writingItemAt: pair.0, options: .forMoving, writingItemAt: pair.1, options: .forReplacing,
                               error: &coordination) { old, new in
            do {
                try fm.moveItem(at: old, to: new)
                coordinator.item(at: old, didMoveTo: new)
            } catch { failure = error }
        }
        if let error = coordination ?? failure { throw error }
        return true
    }

    /// The file's state now (its date and size; `pending` while it is still in iCloud).
    static func stamp(path: String, in root: URL) -> HandwritingStamp {
        let url = url(for: path, in: root)
        if let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
           let date = values.contentModificationDate {
            return MaterializedFile.isDataless(url) ? .pending : .file(date, values.fileSize ?? 0)
        }
        return FileManager.default.fileExists(atPath: MaterializedFile.placeholderURL(for: url).path) ? .pending : .none
    }

    /// Which of `paths` have handwriting (a file, or one still in iCloud). One directory listing.
    static func paths(withInk paths: [String], in root: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        guard !names.isEmpty else { return [] }
        let files = Set(names.map { name in
            name.hasPrefix(".") && name.hasSuffix(".icloud") ? String(name.dropFirst().dropLast(".icloud".count)) : name
        })
        return Set(paths.filter { files.contains(fileName(for: $0)) })
    }
}
