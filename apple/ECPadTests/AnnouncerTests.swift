import XCTest

/// VoiceOver is told what happened (2026-11-14): Claude's answer arriving or failing, Claude
/// filing the open note, a save failing; never more than one announcement per 0.3 s.
@MainActor
final class AnnouncerTests: XCTestCase {
    private var heard: [(String, ContinuousClock.Instant)] = []
    private var saved: ((String) -> Void)?

    override func setUp() async throws {
        saved = Announcer.shared.post
        heard = []
        Announcer.shared.post = { [unowned self] in heard.append(($0, .now)) }
        try await Task.sleep(for: Announcer.spacing)   // nothing from an earlier test is still waiting
        heard = []
    }

    override func tearDown() async throws {
        try await Task.sleep(for: Announcer.spacing * 4)
        if let saved { Announcer.shared.post = saved }
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    func testAnnouncementsAreSpacedAndInOrder() async throws {
        let announcer = Announcer.shared
        announcer.announce("One")
        announcer.announce("Two")
        announcer.announce("Two")
        announcer.announce("Three")
        XCTAssertEqual(heard.map(\.0), ["One"], "the first at once")
        try await until { heard.count == 3 }
        XCTAssertEqual(heard.map(\.0), ["One", "Two", "Three"], "in order, a repeat said once")
        for (a, b) in zip(heard, heard.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b.1 - a.1, Announcer.spacing - .milliseconds(5))
        }
        announcer.announce("  ")
        try await Task.sleep(for: Announcer.spacing * 2)
        XCTAssertEqual(heard.count, 3, "nothing to say, nothing said")
    }

    func testClaudesAnswerAndItsFailureAreAnnounced() async throws {
        let exchange = ReadingExchange()
        let stream = DraftTests.FakeStream(["The answer."])
        exchange.streamProvider = { stream.stream }
        exchange.ask("What is this about?", path: "a.md")
        XCTAssertTrue(heard.isEmpty, "nothing while it answers")
        await exchange.finish()
        try await until { !heard.isEmpty }
        XCTAssertEqual(heard.map(\.0), ["Claude answered"])

        try await Task.sleep(for: Announcer.spacing)
        stream.replies = ["x"]
        stream.fail = URLError(.notConnectedToInternet)
        exchange.ask("And then?", path: "a.md")
        await exchange.finish()
        try await until { heard.count == 2 }
        XCTAssertEqual(heard.last?.0, exchange.error, "the error, as the block shows it")

        try await Task.sleep(for: Announcer.spacing)
        exchange.streamProvider = { nil }
        exchange.ask("No key?", path: "a.md")
        try await until { heard.count == 3 }
        XCTAssertEqual(heard.last?.0, exchange.error)
    }

    func testAFailedSaveIsAnnouncedOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-announce-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("note.md")
        try Data("# Note\n\nWords.\n".utf8).write(to: file)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        defer { model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        model.openFromDrawer("note.md")
        try await until { model.editor.text.contains("Words.") }
        try await Task.sleep(for: Announcer.spacing)
        heard = []
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        // Typed, as the writer types (a programmatic replace is not an edit to save).
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = model.editor.makeScrollView()
        let tv = try XCTUnwrap(model.editor.textView)
        model.editor.selection = NSRange(location: (model.editor.text as NSString).length, length: 0)
        tv.insertText(" More.", replacementRange: tv.selectedRange())
        XCTAssertEqual(model.saveState, .unsaved)
        model.flushSave()
        guard case .failed(let message) = model.saveState else { return XCTFail("the save failed (\(model.saveState))") }
        try await until { !heard.isEmpty }
        XCTAssertEqual(heard.map(\.0), ["Save failed. " + message])
        model.flushSave()
        try await Task.sleep(for: Announcer.spacing * 2)
        XCTAssertEqual(heard.count, 1, "the same failure again is not said again")
    }
}
