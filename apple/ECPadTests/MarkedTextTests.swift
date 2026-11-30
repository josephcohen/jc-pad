import AppKit
import XCTest

/// Marked text is shown, not written: the keyboard's gray inline prediction (iPhone, and macOS
/// inline predictions) and an input method's composition. On the iPhone (2026-10-31) every
/// prediction was reported as an edit and autosaved: typing "beauti" and pausing wrote
/// "beautif" to the note's file. The iPhone half is `ECPadPhoneTests/PhoneMarkedTextTests`.
@MainActor
final class MarkedTextTests: XCTestCase {
    private func editor() throws -> (EditorController, EditorTextView, NSWindow) {
        let controller = EditorController()
        let scroll = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        let view = try XCTUnwrap(controller.textView as? EditorTextView)
        window.makeFirstResponder(view)
        return (controller, view, window)
    }

    func testMarkedTextIsNotAnEditAndIsNotSaved() throws {
        let (controller, view, window) = try editor()
        defer { window.close() }
        controller.load("# Note\n\nThe weather is ", editable: true)
        var changes = 0
        controller.onChange = { changes += 1 }
        controller.selection = NSRange(location: controller.storage.length, length: 0)
        let none = NSRange(location: NSNotFound, length: 0)
        view.insertText("beauti", replacementRange: none)
        XCTAssertEqual(changes, 1)

        view.setMarkedText("ful", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(controller.text, "# Note\n\nThe weather is beautiful", "shown")
        XCTAssertEqual(changes, 1, "a prediction appearing is not the writer's edit")
        XCTAssertEqual(controller.committedText, "# Note\n\nThe weather is beauti", "what autosave writes")

        view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
        view.unmarkText()
        XCTAssertEqual(controller.committedText, "# Note\n\nThe weather is beauti")

        // Accepting it (or committing a composition) is an edit.
        view.setMarkedText("ful", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
        view.unmarkText()
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(controller.committedText, "# Note\n\nThe weather is beautiful")
        XCTAssertGreaterThan(changes, 1, "the committed text is reported")
    }

    /// Autosave while a prediction shows: the file and its first-save name hold what was typed.
    func testAutosaveWritesOnlyWhatWasTyped() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-marked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("untitled.md"))
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        await model.openLibrary(root, persist: false)
        model.selectedSheet = "untitled.md"
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { window.close() }
        let view = try XCTUnwrap(model.editor.textView as? EditorTextView)
        window.makeFirstResponder(view)
        let none = NSRange(location: NSNotFound, length: 0)
        model.editor.selection = NSRange(location: model.editor.storage.length, length: 0)
        view.insertText("# Meeting wi", replacementRange: none)
        view.setMarkedText("th", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
        model.flushSave()
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".md") }
        XCTAssertEqual(files, ["meeting-wi.md"], "named after the typed title, not the prediction")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("meeting-wi.md"), encoding: .utf8), "# Meeting wi")
        XCTAssertEqual(model.editor.text, "# Meeting with", "the prediction still shows")
    }
}
