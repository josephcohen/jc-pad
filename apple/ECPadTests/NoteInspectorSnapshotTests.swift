import AppKit
import SwiftUI
import XCTest

/// Synthetic notes only, rendered in a window that is never ordered onscreen.
@MainActor
final class NoteInspectorSnapshotTests: XCTestCase {
    func testNotePanelSnapshots() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-note-panel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sample = """
        # Session notes

        Notes I wrote before connecting Granola.

        ## 2.16.26
        ## Weekly **reflection**
        A synthetic transcript for visual checks.
        ### Next steps
        A short reminder.

        ## September 27, 2026
        ### A longer meeting title that wraps naturally
        More synthetic text.
        """
        try Data(sample.utf8).write(to: root.appendingPathComponent("sessions.md"))
        try Data("A note without headings.".utf8).write(to: root.appendingPathComponent("plain.md"))
        let granola = GranolaController(clientProvider: {
            XCTFail("Rendering the note panel must not request a Granola client")
            return nil
        }, ledgerURL: root.appendingPathComponent("test-ledger.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { $0.appendingPathComponent("test-connections.json") },
                             journalURL: { $0.appendingPathComponent("test-journal.json") })
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.count < 2 { spin(0.05) }
        XCTAssertEqual(model.snapshot.sheets.count, 2)
        model.selectedSheet = "sessions.md"
        for _ in 0..<50 where model.outline.isEmpty { spin(0.05) }
        XCTAssertEqual(model.outline.count, 6)

        for dark in [false, true] {
            model.notePanelTab = .contents
            try snapshot(model, dark: dark, name: "contents")
            try snapshot(model, dark: dark, name: "settings")
            model.setGranolaImportStyle(.summary)
            try snapshot(model, dark: dark, name: "summary-import-settings")
            model.setGranolaImportStyle(.transcript)
        }
        // Persist a synthetic connection directly so the preview cannot start sync.
        try model.noteConnections?.connect(path: "sessions.md", folderID: "fixture")
        model.setGranolaImportStyle(.summary)
        model.setCurrentNoteAsJournal(true)
        XCTAssertTrue(model.isCurrentNoteJournal)
        for dark in [false, true] { try snapshot(model, dark: dark, name: "backfill-settings") }
        model.setCurrentNoteAsJournal(false)
        try model.noteConnections?.disconnect(path: "sessions.md")
        model.selectedSheet = "plain.md"
        for _ in 0..<50 where !model.outline.isEmpty { spin(0.05) }
        XCTAssertTrue(model.outline.isEmpty)
        model.notePanelTab = .contents
        for dark in [false, true] { try snapshot(model, dark: dark, name: "empty") }
    }

    /// Note Settings › Granola for a Summary note after a backfill pass (mock Granola): the
    /// "Full transcripts" line under the connection. `note-panel-transcripts-settings-*.png`.
    func testTranscriptStatusSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-note-transcripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let note = TranscriptExclusionTests.withTranscripts()
        try Data(note.utf8).write(to: root.appendingPathComponent("therapy.md"))
        MockGranolaProtocol.reset { request in
            let path = request.url!.path
            if path == "/v1/notes" { return .init(json: #"{"notes":[],"hasMore":false}"#) }
            let id = path.split(separator: "/").last.map(String.init) ?? ""
            return .init(json: #"{"id":"\#(id)","web_url":"https://notes.granola.ai/d/\#(id)","folder_membership":[{"id":"fixture","name":"Therapy"}]}"#)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        let api = GranolaClient(apiKey: "test", session: URLSession(configuration: config))
        let granola = GranolaController(clientProvider: { api }, ledgerURL: root.appendingPathComponent("test-ledger.json"))
        let previous = (granola.allowedFolderIDs, granola.therapyFolderID)
        defer { granola.allowedFolderIDs = previous.0; granola.therapyFolderID = previous.1 }
        granola.allowedFolderIDs = []; granola.therapyFolderID = ""
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { $0.appendingPathComponent("test-connections.json") },
                             journalURL: { $0.appendingPathComponent("test-journal.json") })
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.isEmpty { spin(0.05) }
        model.selectedSheet = "therapy.md"
        let connections = try XCTUnwrap(model.noteConnections)
        let record = try connections.connect(path: "therapy.md", folderID: "fixture")
        try connections.setStyle(.summary, path: "therapy.md")
        try JSONSerialization.data(withJSONObject: ["created": true, "imported": ["aaa", "bbb", "ccc", "manual:https://notes.granola.ai/d/old"]])
            .write(to: connections.ledgerURL(for: record))
        await granola.sync(into: LibraryStore(root: root), connections: connections) { _ in }
        XCTAssertEqual(granola.transcriptStatuses["therapy.md"], "Full transcripts: 3 sessions added · 1 not available from Granola")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("therapy.md"), encoding: .utf8), note, "already there: nothing written")
        for dark in [false, true] { try snapshot(model, dark: dark, name: "transcripts-settings", height: 1300) }
    }

    /// The journal's Contents: every day expanded, chevrons on rows with children:
    /// `note-panel-contents-journal-{light,dark}.png`, then every day folded by Option-click.
    func testJournalOutlineSnapshots() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-note-panel-journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sample = """
        # Journal

        ### 3.20.26
        ### Dating Decision: a synthetic title
        Text.
        ### Community Relationship Patterns
        ### 3.16.26
        ### Work planning
        ### Weekend
        ### 3.9.26
        Text.
        ## Block
        ### Inside the block
        """
        try Data(sample.utf8).write(to: root.appendingPathComponent("journal.md"))
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("test-ledger.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { $0.appendingPathComponent("test-connections.json") },
                             journalURL: { $0.appendingPathComponent("test-journal.json") })
        await model.openLibrary(root, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.isEmpty { spin(0.05) }
        model.selectedSheet = "journal.md"
        for _ in 0..<50 where model.outline.isEmpty { spin(0.05) }
        model.setCurrentNoteAsJournal(true)
        XCTAssertTrue(model.isCurrentNoteJournal)
        XCTAssertEqual(model.outlineRows.map(\.entry.heading.title),
                       ["3.20.26", "Dating Decision: a synthetic title", "Community Relationship Patterns", "3.16.26",
                        "Work planning", "Weekend", "3.9.26", "Block", "Inside the block"])
        model.notePanelTab = .contents
        for dark in [false, true] { try snapshot(model, dark: dark, name: "contents-journal", height: 360) }
        model.setOutline(model.outlineRows[0].key, collapsed: true, siblings: true)
        XCTAssertEqual(model.outlineRows.map(\.entry.heading.title), ["3.20.26", "3.16.26", "3.9.26", "Block", "Inside the block"])
        for dark in [false, true] { try snapshot(model, dark: dark, name: "contents-journal-folded", height: 360) }
        model.setCurrentNoteAsJournal(false)
    }

    /// The AI tab with a seeded, complete Library AI analysis (no analysis request), related notes,
    /// and a summary status (questions about the note moved to the Chat tab).
    func testNotePanelAITabSnapshots() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-note-panel-ai-\(UUID().uuidString)")
        let support = root.appendingPathComponent("support")
        let library = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let notes = [
            "garden.md": "# Spring garden\n\nPlanting tomatoes and compost in the raised beds. A long walk to the allotment helped me plan.\n",
            "beds.md": "# Raised beds\n\nRaised beds need compost before the tomatoes go in.\n",
            "soil.md": "# Soil test\n\nThe soil needs compost and lime.\n",
            "budget.md": "# Household budget\n\nGroceries, rent and the electricity bill.\n",
        ]
        for (path, text) in notes { try Data(text.utf8).write(to: library.appendingPathComponent(path)) }
        let sheets = notes.map { SheetMeta(path: $0.key, title: "", excerpt: "", mtime: .distantPast, group: "", content: $0.value) }
        let chunks = AICorpus.chunks(from: sheets)
        let summaryText = ["garden.md": "Planning tomatoes, compost and raised beds in the spring garden.",
                           "beds.md": "Raised beds and compost before planting tomatoes.",
                           "soil.md": "Soil needs compost and lime.",
                           "budget.md": "Household budget: groceries, rent and electricity."]
        let summaries = Dictionary(uniqueKeysWithValues: chunks.map { ($0.id, AIChunkSummary(id: $0.id, summary: summaryText[$0.path]!, evidence: [])) })
        let state = AIIndexState(summaries: summaries,
            folders: [AIFolder(name: "Home", explanation: "Home and garden.", paths: ["garden.md", "budget.md"])],
            fingerprint: LibraryAIEngine.fingerprint(chunks))
        let cache = support.appendingPathComponent("index.json")
        try state.save(cache)
        try Data(#"{"enabled":true}"#.utf8).write(to: support.appendingPathComponent("settings.json"))
        let suite = "ec-note-panel-ai-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        struct Digest: Decodable { let id: String }
        let ai = LibraryAIController(requestProvider: {
            { system, input in
                if system.contains("Select up to") {
                    let ids = try JSONDecoder().decode([Digest].self, from: Data(input.utf8)).map(\.id)
                    return String(decoding: try JSONEncoder().encode(["ids": ids]), as: UTF8.self)
                }
                // Opening the note asks for its margin notes (none here).
                if system.contains(AIPrompts.marginRules) { return #"{"comments":[]}"# }
                XCTAssertTrue(system.contains("Question:"), "Only the note question may send a request")
                let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
                let insight = AIInsight(title: "Walking helped me plan", body: "The walk to the allotment helped me plan the beds.",
                                        evidence: [AIEvidence(chunkID: chunk.id, quote: "A long walk to the allotment helped me plan.")])
                return String(decoding: try JSONEncoder().encode(["insights": [insight]]), as: UTF8.self)
            }
        }, location: { _ in cache }, defaults: defaults)
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("test-ledger.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { _ in root.appendingPathComponent("test-connections.json") }, libraryAI: ai,
                             pinsURL: { _ in root.appendingPathComponent("pins.json") })
        await model.openLibrary(library, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.count < 4 { try await Task.sleep(for: .milliseconds(50)) }
        model.selectedSheet = "garden.md"
        for _ in 0..<120 where ai.chunks.count < 4 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(ai.enabled)
        XCTAssertEqual(ai.chunks.count, 4)
        let related = model.relatedNotes()
        XCTAssertEqual(related.first?.path, "beds.md")
        XCTAssertTrue(related.contains { $0.reason == "Same folder · Home" })
        XCTAssertTrue(model.relatedNotes() == related)
        // The panel's AI tab (Summarize, Related notes) went away 2026-10-15; the model code stays.
    }

    /// The one primary action per section (ink fill) beside an ordinary bordered button,
    /// enabled and disabled, small: `note-panel-buttons-{light,dark}.png`.
    func testPrimaryActionSnapshots() throws {
        let theme = Theme.standard
        for dark in [false, true] {
            let view = VStack(alignment: .leading, spacing: theme.space3) {
                HStack {
                    Button("Summarize") {}.primaryAction(theme)
                    Button("Send to Personal OS") {}
                }
                HStack {
                    Button("Ask") {}.primaryAction(theme).disabled(true)
                    Button("Refresh") {}.disabled(true)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .font(theme.ui(theme.uiSize))
            .padding(theme.space5)
            .frame(width: theme.notePanelWidth, alignment: .leading)
            .background(theme.mainBg.color)
            .environment(\.solidGlass, true)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: theme.notePanelWidth, height: 100)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
            window.appearance = appearance
            window.contentView = host
            spin(0.3)
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
            _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "note-panel-buttons-\(dark ? "dark" : "light")")
        }
    }

    /// `*settings` names render the Note Settings… sheet; the rest the note panel.
    private func snapshot(_ model: AppModel, dark: Bool, name: String, height: CGFloat? = nil) throws {
        let settings = name.hasSuffix("settings")
        let root = settings ? AnyView(NoteSettingsView(height: name == "backfill-settings" ? 1300 : (settings ? height : nil))) : AnyView(NoteInspector())
        let host = NSHostingView(rootView: root.environment(model).environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(x: 0, y: 0, width: settings ? Theme.standard.settingsWidth : Theme.standard.notePanelWidth,
                            height: height ?? (name == "backfill-settings" ? 1300 : settings ? Theme.standard.noteSettingsHeight : 720))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        window.appearance = appearance
        window.contentView = host
        spin(0.3)
        host.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "note-panel-\(name)-\(dark ? "dark" : "light")")
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
}
