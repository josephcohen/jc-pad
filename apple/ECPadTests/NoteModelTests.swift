import AppKit
import XCTest

@MainActor
final class NoteModelTests: XCTestCase {
    private func library(_ content: String, path: String = "note.md") async throws -> (URL, AppModel, NSWindow) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-note-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: root.appendingPathComponent(path))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        await model.openLibrary(root, persist: false)
        model.selectedSheet = path
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        return (root, model, window)
    }

    func testHeadingNavigationReleasesTypewriterAndResolvesFreshDuplicateOffsets() async throws {
        let original = "# Title\n\n## Same\nText\n\n" + String(repeating: "A paragraph.\n\n", count: 100) + "## Same\nEnd.\n"
        let (root, model, window) = try await library(original)
        defer { window.close(); try? FileManager.default.removeItem(at: root) }
        let heading = try XCTUnwrap(model.outline.last)
        let prior = model.typewriterScrolling
        defer { model.typewriterScrolling = prior }
        model.typewriterScrolling = true
        model.editor.typewriterScrollDuration = 0
        // An in-memory edit, never sent to the desktop.
        model.editor.storage.replaceCharacters(in: NSRange(location: 9, length: 0), with: "Extra text.\n\n")
        model.editor.onChange?()
        model.navigate(to: heading)
        let expected = try XCTUnwrap(NoteOutline.headings(in: model.editor.text).last)
        XCTAssertEqual(model.editor.selection.location, expected.location)
        XCTAssertTrue(model.editor.typewriterReleased)
        XCTAssertGreaterThan(model.editor.textView?.enclosingScrollView?.contentView.bounds.minY ?? 0, 0)
    }

    func testMovedTherapyConnectionKeepsExclusiveLegacyHistory() async throws {
        let (root, model, window) = try await library("# Therapy Notes\n", path: TherapyNotesCollection.path)
        defer { window.close(); try? FileManager.default.removeItem(at: root) }
        model.connectCurrentNote(folderID: "") // Configure without network activity.
        let first = try XCTUnwrap(model.currentNoteConnection)
        XCTAssertTrue(first.usesTherapyLedger)
        try model.noteConnections?.remap(from: TherapyNotesCollection.path, to: "archive.md")
        model.connectCurrentNote(folderID: "")
        let second = try XCTUnwrap(model.currentNoteConnection)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertFalse(second.usesTherapyLedger)
    }

    func testUntitledSaveFollowsConnectionAndTrashDisconnectsIt() async throws {
        let (root, model, window) = try await library("", path: "untitled.md")
        defer { window.close(); try? FileManager.default.removeItem(at: root) }
        let connections = try XCTUnwrap(model.noteConnections)
        let original = try connections.connect(path: "untitled.md", folderID: "folder")
        model.editor.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "# Named note\nMy writing.")
        model.editor.onChange?()
        model.flushSave()
        XCTAssertEqual(model.openSheet?.path, "named-note.md")
        XCTAssertEqual(model.currentNoteConnection?.id, original.id)
        XCTAssertNil(connections.record(for: "untitled.md"))
        let sheet = try XCTUnwrap(LibraryStore(root: root).metadata("named-note.md", content: model.editor.text))
        model.trash(sheet)
        XCTAssertTrue(connections.active.isEmpty)
        let trashed = try XCTUnwrap(connections.records.first { $0.id == original.id })
        XCTAssertTrue(trashed.path.hasPrefix(GroupID.trash + "/"))
        let meta = try XCTUnwrap(LibraryStore(root: root).metadata(trashed.path, content: model.editor.text))
        model.restore(meta)
        let restored = try XCTUnwrap(connections.records.first { $0.id == original.id })
        XCTAssertFalse(restored.path.hasPrefix(GroupID.trash + "/"))
        XCTAssertEqual(restored.folderID, "", "Restoring must not silently reconnect")
    }
}
