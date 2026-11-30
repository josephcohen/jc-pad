import AppKit
import OSLog
import XCTest

/// One `library` log line per autosave (2026-11-14), so the installed app shows what the note's
/// own (still synchronous) write costs on iCloud: numbers only, never the note's text or title.
@MainActor
final class SaveLogTests: XCTestCase {
    func testEachSaveLogsItsTimingsAsNumbersOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-savelog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let secret = "# Private Title\n\nPrivate words."
        try Data(secret.utf8).write(to: root.appendingPathComponent("private.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        window.contentView = scroll
        defer { window.close() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "private.md"
        let since = Date()
        let tv = try XCTUnwrap(model.editor.textView)
        tv.insertText(" More.", replacementRange: NSRange(location: (model.editor.text as NSString).length, length: 0))
        model.flushSave()
        XCTAssertEqual(model.saveState, .saved)

        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let lines = try store.getEntries(at: store.position(date: since.addingTimeInterval(-1)))
            .compactMap { $0 as? OSLogEntryLog }
            .filter { $0.subsystem == "com.eddie.ecpad" && $0.category == "library" && $0.composedMessage.hasPrefix("save note:") }
            .map(\.composedMessage)
        let line = try XCTUnwrap(lines.last, "one line per save")
        let numbers = #"^save note: check \d+\.\d ms, write \d+\.\d ms, history-enqueue \d+\.\d ms, other \d+\.\d ms, upsert \d+\.\d ms, total \d+\.\d ms, \d+ chars$"#
        XCTAssertNotNil(line.range(of: numbers, options: .regularExpression), line)
        XCTAssertTrue(line.hasSuffix(" \((model.editor.text as NSString).length) chars"))
        XCTAssertFalse(line.contains("Private"))
    }
}
