import AppKit
import SwiftUI
import XCTest

/// ⌘K by meaning: local ranking over Library AI summaries and folders, no request.
@MainActor
final class MeaningSearchTests: XCTestCase {
    static let notes = [
        "Journal.md": "# Journal\n\n## 2026-10-03\n\nCouldn't sleep again. Lay awake replaying the meeting.\n\n## 2026-09-20\n\nSlept badly, woke at four.\n",
        "Garden.md": "# Garden\n\nTomatoes and compost in the raised beds.\n",
        "Money.md": "# Money\n\nRent went up; the budget is tight this month.\n",
        "Sleep log.md": "# Sleep log\n\nInsomnia notes: insomnia again on Sunday.\n",
    ]
    static let summaryText = [
        "Journal.md": "Insomnia and restless nights after a stressful meeting.",
        "Garden.md": "Planting tomatoes with compost in raised beds.",
        "Money.md": "Rising rent and a tight household budget.",
        "Sleep log.md": "A log of insomnia.",
    ]

    /// Passages as Library AI cuts them; the journal's two days are separate passages here.
    static let chunks: [AIChunk] = [
        AIChunk(id: "j1", path: "Journal.md", title: "Journal", location: 11,
                text: "## 2026-10-03\n\nCouldn't sleep again. Lay awake replaying the meeting.\n", writtenDay: "2026-10-03",
                dayRuns: [.init(offset: 0, day: "2026-10-03")]),
        AIChunk(id: "j2", path: "Journal.md", title: "Journal", location: 80, text: "## 2026-09-20\n\nSlept badly, woke at four.\n",
                writtenDay: "2026-09-20", dayRuns: [.init(offset: 0, day: "2026-09-20")]),
        AIChunk(id: "g", path: "Garden.md", title: "Garden", location: 0, text: notes["Garden.md"]!),
        AIChunk(id: "m", path: "Money.md", title: "Money", location: 0, text: notes["Money.md"]!),
        AIChunk(id: "s", path: "Sleep log.md", title: "Sleep log", location: 0, text: notes["Sleep log.md"]!),
    ]

    private func index(themes: [String: String] = [:]) -> (MeaningSearch.Index, [AIChunk]) {
        var summaries: [String: AIChunkSummary] = [:]
        for chunk in Self.chunks {
            let text = chunk.id == "j2" ? "Insomnia: an early waking at four." : Self.summaryText[chunk.path]!
            let evidence = chunk.id == "j1" ? [AIEvidence(chunkID: chunk.id, quote: "Lay awake replaying the meeting.")] : []
            summaries[chunk.id] = AIChunkSummary(id: chunk.id, summary: text, evidence: evidence)
        }
        let folders = [AIFolder(name: "Finances", explanation: "Money, bills and spending.", paths: ["Money.md"]),
                       AIFolder(name: "Home", explanation: "Garden and house.", paths: ["Garden.md"])]
        return (MeaningSearch.Index(chunks: Self.chunks, summaries: summaries, folders: folders, themes: themes), Self.chunks)
    }

    func testSummariesMatchByMeaningWithTheirWrittenDay() {
        let (index, _) = index()
        let hits = MeaningSearch.rank("insomnia", in: index)
        XCTAssertEqual(hits.map(\.path), ["Journal.md", "Journal.md"], "the note that says “insomnia” is left to the text results")
        XCTAssertEqual(hits.map(\.day), ["2026-10-03", "2026-09-20"], "newest first on a tie")
        XCTAssertEqual(hits.first?.anchor, "Lay awake replaying the meeting.", "opens at the summary's quote")
        XCTAssertEqual(hits.last?.anchor, "## 2026-09-20", "else the passage's first line, exact text")
    }

    func testFolderNamesAndPrefixesMatchAndHalfTheWordsAreNeeded() {
        let (index, _) = index()
        XCTAssertEqual(MeaningSearch.rank("spending", in: index).map(\.path), ["Money.md"], "its AI folder explains spending")
        XCTAssertEqual(MeaningSearch.rank("plant", in: index).map(\.path), ["Garden.md"], "plant matches the summary's planting")
        XCTAssertEqual(MeaningSearch.rank("restless household", in: index).map(\.path).sorted(), ["Journal.md", "Money.md"], "one of two words")
        XCTAssertEqual(MeaningSearch.rank("restless household garden", in: index), [], "two of three words needed")
        XCTAssertEqual(MeaningSearch.rank("the and", in: index), [], "stopwords only")
        XCTAssertEqual(MeaningSearch.rank("compost", in: index), [], "literal text matches are the text results")
    }

    func testJournalPassagesUseTheirOwnThemeAndNotesAreCapped() {
        let (_, chunks) = index()
        let older = chunks.first { $0.id == "j2" }!
        let (themed, _) = index(themes: [older.id: "Finances"])
        XCTAssertEqual(MeaningSearch.rank("bills", in: themed).map(\.chunkID), [older.id, "m"], "the journal day sorted into Finances, then Money's own folder")
        XCTAssertEqual(MeaningSearch.rank("insomnia", in: themed, limit: 1).count, 1)
    }

    /// Search cards say a thing once (2026-11-14): a text hit's preview drops the note's own title
    /// in front; a meaning hit's written day is its card's date, not the start of its preview.
    func testSearchCardsSayTheTitleAndTheDayOnce() {
        let content = Self.notes["Sleep log.md"]!
        let sheet = SheetMeta(path: "Sleep log.md", title: "Sleep log", excerpt: "Insomnia notes: insomnia again on Sunday.",
                              mtime: Date(timeIntervalSince1970: 1_792_000_000), group: "", content: content)
        var snapshot = LibrarySnapshot.empty
        snapshot.sheets = [sheet]
        guard let hit = snapshot.search("insomnia").first else { return XCTFail("no hit") }
        XCTAssertTrue(hit.snippet.hasPrefix("Sleep log"), "the raw snippet starts at the top of the note")
        XCTAssertEqual(SearchPanel.hitCard(hit, metadata: nil, claude: false, recent: false).preview,
                       "Insomnia notes: insomnia again on Sunday.")
        XCTAssertEqual(NoteRowText.snippet("Sleep logging habits", title: "Sleep log"), "Sleep logging habits", "whole words only")
        XCTAssertEqual(NoteRowText.snippet("…the sleep log said", title: "Sleep log"), "…the sleep log said")
        let meaning = MeaningHit(chunkID: "j1", path: "Sleep log.md", title: "Sleep log", day: "2026-10-03",
                                 summary: "Insomnia and restless nights.", anchor: "")
        let card = SearchPanel.meaningCard(meaning, sheet: sheet, metadata: nil)
        XCTAssertEqual(card.preview, "Insomnia and restless nights.")
        XCTAssertEqual(card.date, WrittenDate.display("2026-10-03"))
    }

    /// ⌘K offscreen, light and dark: a text match, then “By meaning” with dated passages.
    func testSearchPanelSnapshots() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-meaning-\(UUID().uuidString)")
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, text) in Self.notes { try Data(text.utf8).write(to: library.appendingPathComponent(path)) }
        let chunks = AICorpus.chunks(from: try LibraryStore(root: library).scan().sheets)
        var state = AIIndexState()
        state.summaries = Dictionary(uniqueKeysWithValues: chunks.map { chunk in
            (chunk.id, AIChunkSummary(id: chunk.id, summary: Self.summaryText[chunk.path]!, evidence: []))
        })
        state.fingerprint = LibraryAIEngine.fingerprint(chunks)
        try state.save(support.appendingPathComponent("index.json"))
        try Data(#"{"enabled":true}"#.utf8).write(to: support.appendingPathComponent("settings.json"))
        let suite = "ec-meaning-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ai = LibraryAIController(requestProvider: { XCTFail("⌘K by meaning must not request"); return nil },
                                     location: { _ in support.appendingPathComponent("index.json") }, defaults: defaults)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             openLoopsURL: { _ in support.appendingPathComponent("o.json") })
        defer { ai.cancel() }
        await model.openLibrary(library, persist: false)
        for _ in 0..<100 where ai.chunks.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(model.meaningHits("insomnia").map(\.path), ["Journal.md"], "Sleep log says it: a text result")
        XCTAssertEqual(model.meaningHits("insomnia").first?.day, "2026-10-03", "the passage's written day, not the file's")

        for dark in [false, true] {
            let host = NSHostingView(rootView: SearchPanelPreview(query: "insomnia").environment(model).environment(\.theme, .standard).environment(\.solidGlass, true))
            host.frame = NSRect(x: 0, y: 0, width: Theme.standard.searchWidth, height: Theme.standard.searchHeight)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            window.appearance = appearance
            window.contentView = host
            try? await Task.sleep(for: .milliseconds(400))
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
            window.close()
            _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "search-meaning-\(dark ? "dark" : "light")")
        }

        // Opening a result selects its passage in its note.
        let hit = try XCTUnwrap(model.meaningHits("insomnia").first)
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        model.openMeaningHit(hit)
        XCTAssertEqual(model.openSheet?.path, "Journal.md")
        XCTAssertEqual((model.editor.text as NSString).substring(with: model.editor.selection), hit.anchor)
    }
}

/// The ⌘K panel with a query typed (the panel keeps its query private).
private struct SearchPanelPreview: View {
    let query: String
    var body: some View { SearchPanel(initialQuery: query) }
}
