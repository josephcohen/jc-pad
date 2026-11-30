import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct AIImage: Equatable, Sendable {
    var png: Data

    func downscaled(maxLongSide: CGFloat = 1600) -> AIImage {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
              max(width, height) > maxLongSide else { return self }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxLongSide),
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return self }
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return self }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { return self }
        return AIImage(png: data as Data)
    }
}

typealias AIImageStructuredRequest = (_ system: String, _ input: String, _ images: [AIImage], _ schema: [String: Any]?) async throws -> String
typealias AIImageStreamingRequest = (_ system: String, _ input: String, _ images: [AIImage], _ schema: [String: Any]?) -> AsyncThrowingStream<String, Error>

struct MarkupEdit: Codable, Equatable, Identifiable, Sendable {
    enum Action: String, Codable, Sendable { case replace, insertAfter = "insert_after", delete, comment }
    /// `transcribe` (2026-11-17): handwriting that is content for the note, typed out word for word
    /// and added after the paragraph it was written beside (`revised` is only the new words).
    enum Kind: String, Codable, CaseIterable, Sendable { case edit, elaborate, cut, move, transcribe, comment, suggestion }
    var paragraph: String
    var understoodMark: String
    var original: String
    var revised: String
    var kind: Kind
    var rationale: String
    private var legacyAction: Action?
    var id: String { "\(paragraph):\(kind.rawValue):\(original):\(revised):\(understoodMark)" }

    var action: Action {
        if let legacyAction { return legacyAction }
        switch kind {
        case .comment: return .comment
        // A cross-out over some words: the paragraph without them; the whole paragraph struck: gone.
        case .cut: return revised.isEmpty ? .delete : .replace
        // Handwriting typed out: new words after the paragraph, which stays as it is.
        case .transcribe: return .insertAfter
        default: return .replace
        }
    }
    var before: String { original }
    var after: String { revised }
    var note: String { understoodMark }
    var isSuggestion: Bool { kind == .suggestion }
    /// A revision change names its whole paragraph (`original`); a paper scan's edit names a span.
    var namesWholeParagraph: Bool { legacyAction == nil }
    var appliesToNote: Bool { kind != .comment && kind != .suggestion }

    init(paragraph: String, understoodMark: String, original: String, revised: String, kind: Kind, rationale: String) {
        self.paragraph = paragraph
        self.understoodMark = understoodMark
        self.original = original
        self.revised = revised
        self.kind = kind
        self.rationale = rationale
        legacyAction = nil
    }

    /// Paper scans still use the strict edit-extraction shape.
    init(paragraph: String, action: Action, before: String, after: String, note: String) {
        self.init(paragraph: paragraph, understoodMark: note, original: before, revised: after,
                  kind: action == .comment ? .comment : action == .delete ? .cut : .edit, rationale: "")
        legacyAction = action
    }

    enum CodingKeys: String, CodingKey {
        case paragraph, understoodMark = "understood_mark", original, revised, kind, rationale
        case action, before, after, note
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        paragraph = try values.decode(String.self, forKey: .paragraph)
        if let decodedKind = try values.decodeIfPresent(Kind.self, forKey: .kind) {
            kind = decodedKind
            understoodMark = try values.decode(String.self, forKey: .understoodMark)
            original = try values.decode(String.self, forKey: .original)
            revised = try values.decode(String.self, forKey: .revised)
            rationale = try values.decode(String.self, forKey: .rationale)
            legacyAction = nil
        } else {
            let legacy = try values.decode(Action.self, forKey: .action)
            legacyAction = legacy
            kind = legacy == .comment ? .comment : legacy == .delete ? .cut : .edit
            understoodMark = try values.decode(String.self, forKey: .note)
            original = try values.decode(String.self, forKey: .before)
            revised = try values.decode(String.self, forKey: .after)
            rationale = ""
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(paragraph, forKey: .paragraph)
        try values.encode(understoodMark, forKey: .understoodMark)
        try values.encode(original, forKey: .original)
        try values.encode(revised, forKey: .revised)
        try values.encode(kind, forKey: .kind)
        try values.encode(rationale, forKey: .rationale)
    }
}

struct MarkupRevision: Equatable, Sendable {
    var summary: String
    var changes: [MarkupEdit]
}

struct MarkupRevisionDelta: Sendable {
    var batchIndex: Int
    var summary: String?
    var changes: [MarkupEdit]
}

struct MarkupReader {
    enum Transport {
        case structured(AIImageStructuredRequest)
        case streaming(AIImageStreamingRequest)
    }

    static let maxPages = 8
    static let markupRules = """
    Read only the writer's visible handwritten markup: words, strikethroughs, carets and insertions,
    arrows, circled words, and margin comments. Never invent a change the marks do not show.
    Return replace, insert_after, delete, or comment edits tied to the printed paragraph label.
    `before` must be an exact span from that original paragraph; ambiguous marks become a comment
    whose note gives the uncertain reading. Return only the requested JSON.
    """
    static let schema = LibraryAIFormat.object([
        "edits": LibraryAIFormat.array(LibraryAIFormat.object([
            "paragraph": LibraryAIFormat.string(),
            "action": ["type": "string", "enum": ["replace", "insert_after", "delete", "comment"]],
            "before": LibraryAIFormat.string(),
            "after": LibraryAIFormat.string(),
            "note": LibraryAIFormat.string()
        ]))
    ])

    static let revisionRules = """
    Read every visible handwritten mark on the page images, including deletions, insertions, moves,
    circles, underlines, question marks, arrows, margin notes, and instructions such as “expand”,
    “say more”, “why?”, and “example”. A line struck through words (a strikethrough, cross-out or
    scribble) deletes exactly those words: kind `cut`, `revised` is the paragraph without them, or
    empty when the whole paragraph is struck through. Explain each mark in `understood_mark`, then revise every
    affected paragraph to carry it out. For elaborations, write in the writer's own voice and first person,
    using only facts in the full note or clearly implied by it. Never invent specifics; when
    a missing fact is necessary, write `[add: …]`. A question in a comment gets an answer in the
    rationale and is not inserted unless the mark explicitly asks for insertion.
    Handwriting that is content for the note (a sentence, a thought, a list item, a note written in a
    margin or a gap) and is neither an instruction about the text nor a question is typed out: kind
    `transcribe`, `original` is the paragraph it was written beside or under, `revised` is only the
    handwritten words, typed exactly as written, word for word, with no rewording, correction or
    completion. Never transcribe words the note's typed text already holds. Handwriting that is an
    instruction about the text (“expand”, “move up”, “shorter”) is carried out as an edit, elaboration,
    cut or move, never typed out. Highlighter strokes (broad translucent bands over words) are the
    writer's highlights, not instructions: ignore them. When a mark cannot be read with confidence, do
    not guess: return it as kind `comment` whose rationale says what could not be read. Add zero to three
    optional further improvements as kind `suggestion`; suggestions must come last. Return a concise
    two-to-four sentence summary and only the requested JSON.
    """
    static let revisionSchema = LibraryAIFormat.object([
        "summary": LibraryAIFormat.string(),
        "changes": LibraryAIFormat.array(LibraryAIFormat.object([
            "paragraph": LibraryAIFormat.string(),
            "understood_mark": LibraryAIFormat.string(),
            "original": LibraryAIFormat.string(),
            "revised": LibraryAIFormat.string(),
            "kind": ["type": "string", "enum": KindNames.all],
            "rationale": LibraryAIFormat.string()
        ]))
    ])

    private enum KindNames { static let all = MarkupEdit.Kind.allCases.map(\.rawValue) }

    var transport: Transport

    func read(_ package: MarkupPackage, pages: [AIImage]) async throws -> [MarkupEdit] {
        try await read(paragraphs: package.paragraphs, images: pages)
    }

    /// The numbered paragraphs in the printed PDF are the grounding map for every scanned page.
    func read(paragraphs: [MarkupParagraph], images: [AIImage]) async throws -> [MarkupEdit] {
        guard case .structured(let request) = transport else { throw LibraryAIError.invalidResponse }
        let input = paragraphs.map { paragraph in
            ChatContext.framed("paragraph", paragraph.text, attributes: ChatContext.attribute("id", paragraph.label))
        }.joined(separator: "\n\n")
        let reply = try await request(MarkupReader.markupRules, input,
                                      images.prefix(Self.maxPages).map { $0.downscaled() }, Self.schema)
        struct Response: Decodable { var edits: [MarkupEdit] }
        guard let data = reply.data(using: .utf8), let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            throw LibraryAIError.invalidResponse
        }
        let paragraphs = Dictionary(uniqueKeysWithValues: paragraphs.map { ($0.label, $0) })
        return decoded.edits.filter { edit in
            guard let paragraph = paragraphs[edit.paragraph] else { return false }
            if edit.action == .comment { return !edit.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return !edit.before.isEmpty && paragraph.text.range(of: edit.before, options: .literal) != nil
        }
    }

    func revise(_ package: MarkupPackage, pages: [AIImage], onChange: @escaping @MainActor (MarkupRevisionDelta) -> Void = { _ in }) async throws -> MarkupRevision {
        try await revise(package, sources: pages.map(PageSource.image), onChange: onChange)
    }

    func revise(_ package: MarkupPackage, pageURLs: [URL], onChange: @escaping @MainActor (MarkupRevisionDelta) -> Void = { _ in }) async throws -> MarkupRevision {
        try await revise(package, sources: pageURLs.map(PageSource.file), onChange: onChange)
    }

    private enum PageSource: Sendable {
        case image(AIImage)
        case file(URL)
    }

    private struct BatchResult: Sendable {
        var index: Int
        var summary: String
        var changes: [MarkupEdit]
    }

    private func revise(_ package: MarkupPackage, sources: [PageSource],
                        onChange: @escaping @MainActor (MarkupRevisionDelta) -> Void) async throws -> MarkupRevision {
        guard case .streaming(let stream) = transport else { throw LibraryAIError.invalidResponse }
        let input = package.paragraphs.map {
            ChatContext.framed("paragraph", $0.text, attributes: ChatContext.attribute("id", $0.label))
        }.joined(separator: "\n\n")
        let batches = stride(from: 0, to: sources.count, by: Self.maxPages).enumerated().map { index, start in
            (index, Array(sources[start..<min(start + Self.maxPages, sources.count)]))
        }
        var results: [BatchResult?] = Array(repeating: nil, count: batches.count)
        try await withThrowingTaskGroup(of: BatchResult.self) { group in
            var next = 0
            func addNext() {
                guard next < batches.count else { return }
                let batch = batches[next]
                next += 1
                group.addTask {
                    let images = try await Self.load(batch.1)
                    var parser = MarkupRevisionStreamParser()
                    var changes: [MarkupEdit] = []
                    var sentSummary = false
                    for try await piece in stream(Self.revisionRules, input, images, Self.revisionSchema) {
                        let grounded = Self.grounded(parser.feed(piece), in: package.paragraphs)
                        changes.append(contentsOf: grounded)
                        let hasSummary = !parser.summary.isEmpty && !sentSummary
                        if hasSummary || !grounded.isEmpty {
                            await onChange(MarkupRevisionDelta(batchIndex: batch.0,
                                                               summary: hasSummary ? parser.summary : nil,
                                                               changes: grounded))
                            sentSummary = sentSummary || hasSummary
                        }
                    }
                    return BatchResult(index: batch.0, summary: parser.summary, changes: changes)
                }
            }
            for _ in 0..<min(3, batches.count) { addNext() }
            while let result = try await group.next() {
                results[result.index] = result
                addNext()
            }
        }
        let completed = results.compactMap { $0 }
        var emitted = Set<String>()
        let all = completed.flatMap(\.changes).filter { emitted.insert($0.id).inserted }
        let summaries = completed.map(\.summary).filter { !$0.isEmpty }
        guard !summaries.isEmpty || !all.isEmpty else { throw LibraryAIError.invalidResponse }
        return MarkupRevision(summary: summaries.joined(separator: " "), changes: all)
    }

    private static func load(_ sources: [PageSource]) async throws -> [AIImage] {
        try await Task.detached(priority: .userInitiated) {
            try sources.map { source in
                let image: AIImage
                switch source {
                case .image(let value): image = value
                case .file(let url): image = AIImage(png: try MaterializedFile.read(url))
                }
                return image.downscaled(maxLongSide: 1_600)
            }
        }.value
    }

    static func grounded(_ edits: [MarkupEdit], in paragraphs: [MarkupParagraph]) -> [MarkupEdit] {
        let byLabel = Dictionary(uniqueKeysWithValues: paragraphs.map { ($0.label, $0.text) })
        let typed = Set(paragraphs.map { MarginParagraphs.normalized($0.text) })
        return edits.filter { edit in
            guard let text = byLabel[edit.paragraph], !edit.understoodMark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if edit.kind == .comment { return !edit.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !edit.original.isEmpty, text == edit.original else { return false }
            if edit.kind == .transcribe {
                // Words to add, never a paragraph the note already holds.
                let words = edit.revised.trimmingCharacters(in: .whitespacesAndNewlines)
                return !words.isEmpty && !typed.contains(MarginParagraphs.normalized(words))
            }
            return edit.kind == .cut || !edit.revised.isEmpty
        }
    }
}

/// Pulls complete change objects from a partial JSON stream. Bad bytes between objects are ignored;
/// a completed, valid card is emitted once and is never lost when a later chunk is malformed.
struct MarkupRevisionStreamParser {
    private(set) var summary = ""
    private(set) var changes: [MarkupEdit] = []
    private var header = ""
    private var foundChanges = false
    private var decoder = IncrementalJSONObjectDecoder<MarkupEdit>()
    private var emitted = Set<String>()

    mutating func feed(_ chunk: String) -> [MarkupEdit] {
        var source = chunk
        if !foundChanges {
            header += chunk
            if summary.isEmpty { summary = Self.stringValue(named: "summary", in: header) ?? "" }
            guard let marker = header.range(of: "\"changes\"") else { return [] }
            source = String(header[marker.upperBound...])
            header = ""
            foundChanges = true
        }
        var additions: [MarkupEdit] = []
        for edit in decoder.feed(source) where emitted.insert(edit.id).inserted {
            changes.append(edit)
            additions.append(edit)
        }
        return additions
    }

    private static func stringValue(named name: String, in source: String) -> String? {
        guard let key = source.range(of: "\"\(name)\"") else { return nil }
        let tail = source[key.upperBound...]
        guard let colon = tail.firstIndex(of: ":") else { return nil }
        let value = tail[tail.index(after: colon)...].drop(while: { $0.isWhitespace })
        guard value.first == "\"" else { return nil }
        var escaped = false
        var index = value.index(after: value.startIndex)
        while index < value.endIndex {
            let character = value[index]
            if character == "\"" && !escaped {
                let literal = String(value[...index])
                return (try? JSONDecoder().decode(String.self, from: Data(literal.utf8)))
            }
            escaped = character == "\\" && !escaped
            if character != "\\" { escaped = false }
            index = value.index(after: index)
        }
        return nil
    }

}

enum MarkupRedline {
    struct Run: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case equal, deleted, inserted }
        var text: String
        var kind: Kind
    }

    /// What a review card shows: the paragraph's redline, or for handwriting typed out only the
    /// new words (the paragraph it follows is unchanged).
    static func runs(for edit: MarkupEdit) -> [Run] {
        guard edit.kind == .transcribe else { return diff(original: edit.original, revised: edit.revised) }
        return [Run(text: edit.revised.trimmingCharacters(in: .whitespacesAndNewlines), kind: .inserted)]
    }

    static func diff(original: String, revised: String) -> [Run] {
        let left = tokens(original), right = tokens(revised)
        var lengths = Array(repeating: Array(repeating: 0, count: right.count + 1), count: left.count + 1)
        if !left.isEmpty, !right.isEmpty {
            for i in stride(from: left.count - 1, through: 0, by: -1) {
                for j in stride(from: right.count - 1, through: 0, by: -1) {
                    lengths[i][j] = left[i] == right[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
                }
            }
        }
        var raw: [Run] = [], i = 0, j = 0
        while i < left.count || j < right.count {
            if i < left.count, j < right.count, left[i] == right[j] { raw.append(.init(text: left[i], kind: .equal)); i += 1; j += 1 }
            else if i < left.count, (j == right.count || lengths[i + 1][j] >= lengths[i][j + 1]) { raw.append(.init(text: left[i], kind: .deleted)); i += 1 }
            else { raw.append(.init(text: right[j], kind: .inserted)); j += 1 }
        }
        return raw.reduce(into: []) { result, run in
            if result.last?.kind == run.kind { result[result.count - 1].text += run.text } else { result.append(run) }
        }
    }

    private static func tokens(_ value: String) -> [String] {
        let expression = try! NSRegularExpression(pattern: #"[\p{L}\p{N}_]+\s*|[^\s\p{L}\p{N}_]+\s*|\s+"#)
        let range = NSRange(location: 0, length: (value as NSString).length)
        return expression.matches(in: value, range: range).map { (value as NSString).substring(with: $0.range) }
    }
}

struct MarkupChange: Equatable, Sendable {
    var range: NSRange
    var replacement: String
    var edit: MarkupEdit
}

struct MarkupPlan: Equatable, Sendable {
    var changes: [MarkupChange]
    var conflicts: [MarkupEdit]
}

enum MarkupApply {
    /// The undo step a markup's changes make in the note (Accept, Accept All, Mark Up's Done).
    static let undoName = "Apply Markup"

    static func plan(_ edits: [MarkupEdit], package: MarkupPackage, currentText: String,
                     selectedSuggestions: Set<String> = []) -> MarkupPlan {
        let source = currentText as NSString
        let paragraphs = Dictionary(uniqueKeysWithValues: package.paragraphs.map { ($0.label, $0) })
        var changes: [MarkupChange] = []
        var conflicts: [MarkupEdit] = []
        for edit in edits where edit.kind != .comment && (!edit.isSuggestion || selectedSuggestions.contains(edit.id)) {
            guard let paragraph = paragraphs[edit.paragraph], !edit.before.isEmpty else { conflicts.append(edit); continue }
            let radius = 2_000
            let start = max(0, min(source.length, paragraph.location - radius))
            let end = max(start, min(source.length, paragraph.location + paragraph.length + radius))
            let search = NSRange(location: start, length: end - start)
            let found = edit.namesWholeParagraph
                ? wholeParagraph(edit.before, in: source, within: search)
                : source.range(of: edit.before, options: .literal, range: search)
            guard found.location != NSNotFound else { conflicts.append(edit); continue }
            let range: NSRange, replacement: String
            switch edit.action {
            case .replace: (range, replacement) = (found, edit.revised)
            // New words at the end of the span, which is left as it is: an edit of the same
            // paragraph and a second passage after it never overlap it.
            case .insertAfter:
                let words = edit.kind == .transcribe ? edit.revised.trimmingCharacters(in: .whitespacesAndNewlines) : edit.revised
                (range, replacement) = (NSRange(location: NSMaxRange(found), length: 0), "\n\n" + words)
            case .delete: (range, replacement) = (found, "")
            case .comment: continue
            }
            changes.append(MarkupChange(range: range, replacement: replacement, edit: edit))
        }
        // In the text's order; at one place, in Claude's order (stable).
        let ordered = changes.enumerated().sorted {
            ($0.element.range.location, $0.offset) < ($1.element.range.location, $1.offset)
        }.map(\.element)
        for pair in zip(ordered, ordered.dropFirst()) where NSMaxRange(pair.0.range) > pair.1.range.location {
            conflicts.append(pair.1.edit)
        }
        let conflictIDs = Set(conflicts.map(\.id))
        return MarkupPlan(changes: ordered.filter { !conflictIDs.contains($0.edit.id) }, conflicts: conflicts)
    }

    /// `paragraph` where it is a whole paragraph of `source` (from a line's start to a line's
    /// end): a paragraph that grew or shrank since Claude read it is not found, so a change to it
    /// is a conflict, never applied inside the new words.
    private static func wholeParagraph(_ paragraph: String, in source: NSString, within search: NSRange) -> NSRange {
        var window = search
        while window.length > 0 {
            let found = source.range(of: paragraph, options: .literal, range: window)
            guard found.location != NSNotFound else { break }
            let startsLine = found.location == 0 || source.character(at: found.location - 1) == 0x0A
            let endsLine = NSMaxRange(found) == source.length || [0x0A, 0x0D].contains(source.character(at: NSMaxRange(found)))
            if startsLine && endsLine { return found }
            window = NSRange(location: found.location + 1, length: NSMaxRange(window) - found.location - 1)
        }
        return NSRange(location: NSNotFound, length: 0)
    }

    /// `changes` in a plan's order (ascending, non-overlapping), applied from the end.
    static func applying(_ changes: [MarkupChange], to text: String) -> String {
        let result = NSMutableString(string: text)
        for change in changes.reversed() {
            guard NSMaxRange(change.range) <= result.length else { continue }
            result.replaceCharacters(in: change.range, with: change.replacement)
        }
        return result as String
    }

    /// The plan's changes in the editor as one undo step, “Apply Markup”: only the changed spans
    /// are replaced, so the caret, the selection and the text on screen stay where they were as far
    /// as the changes allow (before 2026-11-17 the whole text was replaced and the caret went to
    /// the end). False when nothing was applied.
    @MainActor
    @discardableResult
    static func applyAll(_ plan: MarkupPlan, to editor: EditorController) -> Bool {
        guard !plan.changes.isEmpty else { return false }
        return editor.replaceQuietly(plan.changes.map { ($0.range, $0.replacement) }, undoName: undoName)
    }

    @MainActor
    static func addComments(_ edits: [MarkupEdit], package: MarkupPackage, to controller: MarginThreadsController) {
        let paragraphs = Dictionary(uniqueKeysWithValues: package.paragraphs.map { ($0.label, $0) })
        for edit in edits where edit.action == .comment {
            guard let paragraph = paragraphs[edit.paragraph] else { continue }
            controller.addLocalComment(paragraphID: paragraph.id, quote: paragraph.text, text: edit.note)
        }
    }
}
