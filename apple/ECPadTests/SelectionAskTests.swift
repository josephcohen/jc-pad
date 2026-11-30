import AppKit
import SwiftUI
import XCTest

/// Edit › Ask About Selection: nothing until invoked, a popover anchored to the selection, and a
/// grounded answer from the open note only with the selection as its focus. Synthetic notes only;
/// the popover is never shown on screen (the editor sits in a borderless, never-ordered window).
@MainActor
final class SelectionAskTests: XCTestCase {
    private func spin(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    func testShortcut() {
        XCTAssertEqual(AppShortcut.askAboutSelection.display, "⇧⌘A")
        XCTAssertEqual(AppShortcut.askAboutSelection.menu, .edit)
        XCTAssertTrue(AppShortcut.askAboutSelection.macOnly)
        XCTAssertEqual(AppShortcut.insights.display, "⇧⌘I")
        XCTAssertEqual(AppShortcut.backToNote.display, "⌘[")
    }

    func testAskAboutSelectionAnswersFromTheNoteWithTheSelectionAsFocus() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-selection-ask-\(UUID().uuidString)")
        let support = root.appendingPathComponent("support")
        let library = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let note = "# Spring garden\n\n## October 4, 2026\n\nPlanting tomatoes in the raised beds. A long walk to the allotment helped me plan.\n"
        try Data(note.utf8).write(to: library.appendingPathComponent("garden.md"))
        try Data("# Budget\n\nRent and groceries.\n".utf8).write(to: library.appendingPathComponent("budget.md"))
        let sheets = try LibraryStore(root: library).scan().sheets
        let chunks = AICorpus.chunks(from: sheets)
        let state = AIIndexState(summaries: Dictionary(uniqueKeysWithValues: chunks.map { ($0.id, AIChunkSummary(id: $0.id, summary: "Synthetic.", evidence: [])) }),
                                 fingerprint: LibraryAIEngine.fingerprint(chunks))
        let cache = support.appendingPathComponent("index.json")
        try state.save(cache)
        try Data(#"{"enabled":true}"#.utf8).write(to: support.appendingPathComponent("settings.json"))
        let suite = "ec-selection-ask-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        struct Digest: Decodable { let id: String }
        var systems: [String] = []
        var sentPaths = Set<String>()
        let ai = LibraryAIController(requestProvider: {
            { system, input in
                systems.append(system)
                if system.contains("Select up to") {
                    let ids = try JSONDecoder().decode([Digest].self, from: Data(input.utf8)).map(\.id)
                    return String(decoding: try JSONEncoder().encode(["ids": ids]), as: UTF8.self)
                }
                let sources = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
                sentPaths.formUnion(sources.map(\.path))
                let chunk = try XCTUnwrap(sources.first)
                let insight = AIInsight(title: "Walking helped", body: "The walk helped you plan the beds.",
                                        evidence: [AIEvidence(chunkID: chunk.id, quote: "A long walk to the allotment helped me plan.")])
                return String(decoding: try JSONEncoder().encode(["insights": [insight]]), as: UTF8.self)
            }
        }, location: { _ in cache }, defaults: defaults)
        defer { ai.cancel() }
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("l.json")),
                             connectionURL: { _ in root.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in root.appendingPathComponent("p.json") }, journalURL: { _ in root.appendingPathComponent("j.json") })
        await model.openLibrary(library, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.count < 2 { try await Task.sleep(for: .milliseconds(50)) }
        model.selectedSheet = "garden.md"
        for _ in 0..<120 where ai.chunks.count < 2 { try await Task.sleep(for: .milliseconds(50)) }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        XCTAssertTrue(model.canAskAboutSelection)
        var presented: [NSViewController] = []
        model.presentSelectionPopover = { controller, _ in presented.append(controller); return true }

        // No selection: a hint, no request.
        model.editor.selection = NSRange(location: 0, length: 0)
        model.askAboutSelection()
        XCTAssertEqual(model.journalStatus, "Select text to ask about it.")
        XCTAssertNil(model.editor.selectionAnchorRect())

        let selected = (note as NSString).range(of: "Planting tomatoes in the raised beds.")
        model.editor.selection = selected
        let anchor = try XCTUnwrap(model.editor.selectionAnchorRect(), "The popover anchors to the selection")
        XCTAssertGreaterThan(anchor.width, 0)
        // Library AI's own background requests (margin notes) may already have gone out.
        let sentBefore = systems.count
        model.askAboutSelection()
        XCTAssertEqual(presented.count, 1, "One popover, at the selection")
        XCTAssertEqual(systems.count, sentBefore, "Opening the popover sends nothing")

        model.askAboutNote(SelectionAskView.defaultQuestion, focus: "Planting tomatoes in the raised beds.")
        for _ in 0..<100 where ai.isAskingNote { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(ai.noteAnswer.count, 1)
        XCTAssertEqual(sentPaths, ["garden.md"], "Only the open note's passages are sent")
        XCTAssertTrue(systems.contains { $0.contains("selected passage") && $0.contains("Planting tomatoes in the raised beds.") })
        let source = try XCTUnwrap(ai.source(for: ai.noteAnswer[0].evidence[0]))
        XCTAssertEqual(source.day(of: ai.noteAnswer[0].evidence[0].quote), "2026-10-04", "Answer quotes carry their written day")

        for dark in [false, true] {
            let host = NSHostingView(rootView: SelectionAskView(selection: "Planting tomatoes in the raised beds.")
                .environment(model).environment(\.theme, .standard).environment(\.solidGlass, true))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let snap = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            snap.isReleasedWhenClosed = false
            let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
            snap.appearance = appearance
            snap.contentView = host
            spin(0.3)
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
            snap.close()
            _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "selection-ask-\(dark ? "dark" : "light")")
        }
    }
}
