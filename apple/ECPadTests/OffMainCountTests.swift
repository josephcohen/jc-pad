import AppKit
import Observation
import XCTest

/// The word count and the outline of a long note are counted off the main thread (2026-11-14): at a
/// pause in typing, and right after the note opens (its text is on screen first). A value is
/// published only when it changed and only for the text that was counted.
@MainActor
final class OffMainCountTests: XCTestCase {
    private final class Flag: @unchecked Sendable { var raised = false }

    private var root: URL!
    private var window: NSWindow?

    override func tearDown() {
        window?.close()
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    /// A note over `liveStatsLimit` (counted at a pause on the Mac too), with three headings.
    private static let long: String = {
        let paragraph = String(repeating: "Words in a long note keep going here. ", count: 50)
        return "# Long\n\n" + (1...30).map { "## Part \($0)\n\n\(paragraph)\n" }.joined(separator: "\n")
    }()

    private func model(notes: [String: String]) async throws -> AppModel {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-offmain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (path, text) in notes { try Data(text.utf8).write(to: root.appendingPathComponent(path)) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        window.contentView = scroll
        self.window = window
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.count < notes.count { try await Task.sleep(for: .milliseconds(10)) }
        return model
    }

    func testALongNoteOpensBeforeItsCountsAndThenCountsThem() async throws {
        XCTAssertGreaterThan((Self.long as NSString).length, AppSettings.liveStatsLimit)
        let model = try await model(notes: ["short.md": "# Short\n\nA few words.\n", "long.md": Self.long])
        model.selectedSheet = "short.md"
        XCTAssertEqual(model.stats.words, MarkdownText.stats("# Short\n\nA few words.\n").words, "a short note is counted at once, as before")
        XCTAssertEqual(model.outline.map(\.title), ["Short"])

        model.selectedSheet = "long.md"
        XCTAssertEqual(model.editor.text, Self.long, "the text is loaded at once")
        XCTAssertNotEqual(model.stats, MarkdownText.stats(Self.long), "counted after the open, not before its first paint")
        for _ in 0..<200 where model.stats != MarkdownText.stats(Self.long) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.stats, MarkdownText.stats(Self.long))
        for _ in 0..<200 where model.outline != NoteOutline.headings(in: Self.long) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.outline, NoteOutline.headings(in: Self.long))
        XCTAssertEqual(model.outline.count, 31)
    }

    func testAPauseCountsOffTheMainThreadAndPublishesOnlyAChange() async throws {
        XCTAssertGreaterThan((Self.long as NSString).length, AppSettings.liveStatsLimit, "counted at a pause on the Mac too")
        let model = try await model(notes: ["long.md": Self.long])
        model.selectedSheet = "long.md"
        for _ in 0..<200 where model.stats != MarkdownText.stats(Self.long) { try await Task.sleep(for: .milliseconds(10)) }
        for _ in 0..<200 where model.outline.count != 31 { try await Task.sleep(for: .milliseconds(10)) }
        let words = model.stats.words
        let tv = try XCTUnwrap(model.editor.textView)

        // A word typed (no heading): the count follows after the pause, the outline is not touched.
        let outlineChanged = Flag()
        withObservationTracking { _ = model.outline } onChange: { outlineChanged.raised = true }
        let end = (model.editor.text as NSString).length
        tv.insertText(" more", replacementRange: NSRange(location: end, length: 0))
        XCTAssertEqual(model.stats.words, words, "not counted on the keystroke")
        for _ in 0..<100 where model.stats.words == words { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.stats.words, words + 1)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(outlineChanged.raised, "the same headings are not published again")

        // A heading typed: the outline follows.
        tv.insertText("\n\n## Added\n", replacementRange: NSRange(location: (model.editor.text as NSString).length, length: 0))
        for _ in 0..<100 where model.outline.count != 32 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.outline.last?.title, "Added")
        XCTAssertEqual(model.outline, NoteOutline.headings(in: model.editor.text))
    }
}
