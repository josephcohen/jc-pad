import AppKit
import XCTest

/// Home's cards are memoized (`AppModel.homeCards`, 2026-11-14): a re-render reuses them, and
/// every input they read rebuilds them (a save, Claude's notes, the day); Home under a pushed
/// screen keeps the cards it last showed. Temp library only.
@MainActor
final class HomeCardsCacheTests: XCTestCase {
    private var root: URL!

    override func tearDown() {
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    func testAReRenderReusesTheCardsAndEveryInputRebuildsThem() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-home-cards-\(UUID().uuidString)")
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        for (index, name) in ["a", "b"].enumerated() {
            let url = library.appendingPathComponent("\(name).md")
            try Data("# Note \(name)\n\nWords.\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double(index - 10) * 60)], ofItemAtPath: url.path)
        }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") },
                             journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        // The editor's view, as on screen (typing marks the note unsaved through it).
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { window.close() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == 2 }

        XCTAssertEqual(model.homeCards().paths, ["b.md", "a.md"])
        let built = model.homeCardBuilds
        XCTAssertEqual(model.homeCards().paths, ["b.md", "a.md"])
        XCTAssertEqual(model.homeCardBuilds, built, "a re-render reuses the cards")

        // A save: the note moves up.
        model.openFromDrawer("a.md")
        try await until { model.openSheet?.path == "a.md" && !model.editor.text.isEmpty }
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: "More.", selecting: NSRange(location: end + 5, length: 0))
        // Covered (a note pushed over Home): the cards it showed, nothing rebuilt.
        model.flushSave()
        XCTAssertEqual(model.homeCards(covered: true).paths, ["b.md", "a.md"], "covered: as last shown")
        XCTAssertEqual(model.homeCardBuilds, built)
        XCTAssertEqual(model.homeCards().paths, ["a.md", "b.md"], "the save rebuilt them")
        XCTAssertEqual(model.homeCardBuilds, built + 1)

        // Claude's notes leave Home.
        model.markClaudeWritten("b.md", true)
        XCTAssertEqual(model.homeCards().paths, ["a.md"])
        XCTAssertEqual(model.homeCardBuilds, built + 2)

        // A new day: rebuilt (the sections and dates are the day's).
        let tomorrow = Date().addingTimeInterval(86_400)
        _ = model.homeCards(now: tomorrow)
        XCTAssertEqual(model.homeCardBuilds, built + 3)
        _ = model.homeCards(now: tomorrow)
        XCTAssertEqual(model.homeCardBuilds, built + 3)
    }
}
