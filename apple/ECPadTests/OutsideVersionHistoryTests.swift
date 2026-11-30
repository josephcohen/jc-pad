import AppKit
import XCTest

/// The rule for a version written elsewhere (Claude Code rewriting its note, another device, any
/// app) while the editor holds unsaved typing: the typing wins at the save, and the version on disk
/// is kept in the note's History first. Each editor judges “written elsewhere” against what IT last
/// read or wrote, so a rescan landing between the outside write and the save (the watcher rescans
/// ~250 ms after a write, autosave waits 600 ms) cannot hide it. Both editors, a Claude Code note
/// and a library note; no false versions from our own saves or a title rename, and one outside
/// version is kept once. Temp libraries only.
@MainActor
final class OutsideVersionHistoryTests: XCTestCase {
    private static let project = "Projects/Pricing"
    private static let claudeNote = project + "/Claude Code/olto.md"
    private static let claudeText = "# Olto at 3995\n\nMargin holds at the new price.\n"
    private static let libraryNote = "Work/plan.md"
    private static let libraryText = "# Plan\n\nMine.\n"
    private static let otherNote = "Work/other.md"
    private static let otherText = "# Other\n\nOther words.\n"
    private var roots: [URL] = []
    private var windows: [NSWindow] = []

    override func tearDown() {
        for window in windows { window.close() }
        windows = []
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    // MARK: The race: outside write, rescan, then the save

    func testTheLeftEditorKeepsAClaudeCodeRewriteThatARescanSawFirst() async throws {
        let (root, model) = try await library()
        try await openLeft(model, Self.claudeNote)
        try await assertOutsideVersionKept(root, model, side: .left, path: Self.claudeNote, original: Self.claudeText)
    }

    func testTheLeftEditorKeepsALibraryNoteVersionThatARescanSawFirst() async throws {
        let (root, model) = try await library()
        try await openLeft(model, Self.libraryNote)
        try await assertOutsideVersionKept(root, model, side: .left, path: Self.libraryNote, original: Self.libraryText)
    }

    func testTheBesideEditorKeepsAClaudeCodeRewriteThatARescanSawFirst() async throws {
        let (root, model) = try await library()
        try await openLeft(model, Self.libraryNote)
        openBeside(model, Self.claudeNote)
        try await assertOutsideVersionKept(root, model, side: .beside, path: Self.claudeNote, original: Self.claudeText)
        XCTAssertEqual(model.editor.text, Self.libraryText, "the left note is untouched")
    }

    func testTheBesideEditorKeepsALibraryNoteVersionThatARescanSawFirst() async throws {
        let (root, model) = try await library()
        try await openLeft(model, Self.claudeNote)
        openBeside(model, Self.otherNote)
        try await assertOutsideVersionKept(root, model, side: .beside, path: Self.otherNote, original: Self.otherText)
    }

    // MARK: No false versions, no duplicates

    /// Our own save, the rescan it may cause, then more typing and another save: nothing was
    /// written elsewhere, so History holds no outside version (either side).
    func testOwnSavesAndRescansNeverLookWrittenElsewhere() async throws {
        let (root, model) = try await library()
        try await openLeft(model, Self.claudeNote)
        openBeside(model, Self.otherNote)
        for side in [Side.left, .beside] {
            type(model, side, "First.\n")
            save(model, side)
            await model.refresh()
            type(model, side, "Second.\n")
            save(model, side)
            await model.refresh()
            save(model, side)
        }
        XCTAssertEqual(try read(root, Self.claudeNote), Self.claudeText + "First.\nSecond.\n")
        XCTAssertEqual(try read(root, Self.otherNote), Self.otherText + "First.\nSecond.\n")
        XCTAssertEqual(try outsideVersions(root, Self.claudeNote), [])
        XCTAssertEqual(try outsideVersions(root, Self.otherNote), [])
        XCTAssertNil(model.errorMessage)
    }

    /// One outside version, then two autosaves with a rescan between them: it is kept once, and
    /// the second save keeps nothing else.
    func testOneOutsideVersionIsKeptOnceAcrossAutosaves() async throws {
        let (root, model) = try await library()
        try await openLeft(model, Self.libraryNote)
        let history = NoteHistoryStore(library: root, deviceName: "test")
        type(model, .left, "One.\n")
        let outside = "# Plan\n\nWritten elsewhere.\n"
        try writeOutside(root, Self.libraryNote, outside)
        await model.refresh()
        model.flushSave()
        let afterFirst = try history.versionsAfterQueue(for: Self.libraryNote).count
        await model.refresh()
        type(model, .left, "Two.\n")
        model.flushSave()
        await model.refresh()
        XCTAssertEqual(try read(root, Self.libraryNote), Self.libraryText + "One.\nTwo.\n")
        XCTAssertEqual(try outsideVersions(root, Self.libraryNote), [outside], "kept exactly once")
        XCTAssertEqual(try history.versionsAfterQueue(for: Self.libraryNote).count, afterFirst, "the second save continues the edit session; nothing new from elsewhere")
    }

    /// An untitled note renamed by its first titled save, a rescan, then more typing: the rename
    /// is our own write, never a version from elsewhere; an outside write to the renamed file after
    /// that is still caught.
    func testATitleRenameIsNeverWrittenElsewhere() async throws {
        let (root, model) = try await library(extra: ["Work/untitled.md": "# "])
        try await openLeft(model, "Work/untitled.md")
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: "Launch plan\n\nBody.\n", selecting: NSRange(location: end, length: 0))
        model.flushSave()
        let renamed = "Work/launch-plan.md"
        XCTAssertEqual(model.openSheet?.path, renamed)
        await model.refresh()
        type(model, .left, "More.\n")
        model.flushSave()
        await model.refresh()
        XCTAssertEqual(try outsideVersions(root, renamed), [], "the rename is ours")

        type(model, .left, "Mine.\n")
        let outside = "# Launch plan\n\nRewritten elsewhere.\n"
        try writeOutside(root, renamed, outside)
        await model.refresh()
        model.flushSave()
        XCTAssertEqual(try read(root, renamed), "# Launch plan\n\nBody.\nMore.\nMine.\n")
        XCTAssertEqual(try outsideVersions(root, renamed), [outside])
    }

    /// A file iCloud has evicted (dataless) under unsaved typing: its date moved but its text
    /// cannot be read without a download, so nothing is kept as written elsewhere.
    func testAnEvictedFileIsNeverAVersionFromElsewhere() async throws {
        let evicted = Evicted()
        let (root, model) = try await library(isDataless: { evicted.contains($0) })
        try await openLeft(model, Self.libraryNote)
        type(model, .left, "Mine.\n")
        let url = root.appendingPathComponent(Self.libraryNote)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        evicted.set(url)
        await model.refresh()
        model.flushSave()
        evicted.set(nil)
        XCTAssertEqual(try read(root, Self.libraryNote), Self.libraryText + "Mine.\n")
        XCTAssertEqual(try outsideVersions(root, Self.libraryNote), [])
    }

    /// The app's own timing, no explicit rescan: the watcher rescans after the outside write and
    /// the autosave fires 600 ms after the last keystroke. On the base this lost the outside
    /// version whenever the write landed more than ~300 ms before the save.
    func testTheAutosaveKeepsAnOutsideWriteTheWatcherSawFirst() async throws {
        let (root, model) = try await library()
        try await openLeft(model, Self.libraryNote)
        type(model, .left, "Mine.\n")
        let outside = "# Plan\n\nWritten elsewhere while typing.\n"
        try writeOutside(root, Self.libraryNote, outside)
        try await until { (try? self.read(root, Self.libraryNote)) == Self.libraryText + "Mine.\n" }
        XCTAssertEqual(try outsideVersions(root, Self.libraryNote), [outside])
    }

    // MARK: Helpers

    private final class Evicted: @unchecked Sendable {
        private let lock = NSLock()
        private var url: URL?
        func set(_ url: URL?) { lock.withLock { self.url = url?.standardizedFileURL } }
        func contains(_ url: URL) -> Bool { lock.withLock { self.url?.path == url.standardizedFileURL.path } }
    }

    private enum Side { case left, beside }

    /// Typing not yet saved → a write elsewhere → a rescan (as the watcher does within ~250 ms)
    /// → the save: the file holds the typing; History holds the outside version, once.
    private func assertOutsideVersionKept(_ root: URL, _ model: AppModel, side: Side, path: String, original: String,
                                          file: StaticString = #filePath, line: UInt = #line) async throws {
        type(model, side, "Mine.\n")
        let outside = original.replacingOccurrences(of: "\n\n", with: "\n\nWritten elsewhere. ")
        try writeOutside(root, path, outside)
        await model.refresh()
        XCTAssertEqual(text(model, side), original + "Mine.\n", "typing is never reloaded over", file: file, line: line)
        save(model, side)
        XCTAssertEqual(try read(root, path), original + "Mine.\n", "the typing wins", file: file, line: line)
        XCTAssertEqual(try outsideVersions(root, path), [outside], "the version written elsewhere is in History", file: file, line: line)
        save(model, side)
        await model.refresh()
        XCTAssertEqual(try outsideVersions(root, path), [outside], "once", file: file, line: line)
        XCTAssertNil(model.errorMessage, file: file, line: line)
    }

    private func type(_ model: AppModel, _ side: Side, _ words: String) {
        let editor = side == .left ? model.editor : model.besideEditor
        let end = (editor.text as NSString).length
        editor.replace(NSRange(location: end, length: 0), with: words,
                       selecting: NSRange(location: end + (words as NSString).length, length: 0), undoName: "Typing")
    }

    private func save(_ model: AppModel, _ side: Side) {
        side == .left ? model.flushSave() : model.flushBesideSave()
    }

    private func text(_ model: AppModel, _ side: Side) -> String {
        side == .left ? model.editor.text : model.besideEditor.text
    }

    /// The texts History keeps as written elsewhere, oldest first.
    private func outsideVersions(_ root: URL, _ path: String) throws -> [String] {
        let history = NoteHistoryStore(library: root, deviceName: "test")
        return try history.versionsAfterQueue(for: path)
            .filter { $0.reason == .externalChange(NoteHistoryDevice.externalSource) }
            .sorted { $0.timestamp < $1.timestamp }
            .compactMap { try history.content(path: path, versionID: $0.id) }
    }

    private func openLeft(_ model: AppModel, _ path: String) async throws {
        if ClaudeCodeNotes.isNotePath(path) {
            try await until { model.projectItems(Self.project).contains { $0.target == path && $0.state == .live } }
            model.openProjectItem(try XCTUnwrap(model.projectItems(Self.project).first { $0.target == path }))
        } else {
            try await until { model.snapshot.sheets.contains { $0.path == path } }
            model.selectedSheet = path
        }
        try await until { model.openSheet?.path == path && !model.editor.text.isEmpty }
    }

    /// The beside editor in a window, so typing reaches its delegate.
    private func openBeside(_ model: AppModel, _ path: String) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = model.besideEditor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        model.openBeside(path)
        XCTAssertEqual(model.besidePath, path)
    }

    /// Two library notes and the project “Pricing” with one Claude Code note, in a model whose
    /// left editor is hosted offscreen.
    private func library(extra: [String: String] = [:], isDataless: @escaping @Sendable (URL) -> Bool = { MaterializedFile.isDataless($0) }) async throws -> (URL, AppModel) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ecpad-outside-\(UUID().uuidString)", isDirectory: true)
        let support = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support")
        roots += [root, support]
        try write(root, Self.libraryNote, Self.libraryText)
        try write(root, Self.otherNote, Self.otherText)
        try write(root, ProjectFile.path(folder: Self.project), ProjectFile.initial(name: "Pricing"))
        try write(root, Self.claudeNote, Self.claudeText)
        for (path, text) in extra { try write(root, path, text) }
        let model = AppModel(lock: AppLock(enabled: false),
                             connectionURL: { _ in support.appendingPathComponent("connections.json") },
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             sharedSettingsURL: { root in root.appendingPathComponent(".ecpad/settings.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             sharedClaudeNotesURL: { root in root.appendingPathComponent(".ecpad/claude-notes.json") },
                             voiceNotesURL: { _ in support.appendingPathComponent("voice-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") },
                             saveLibraryLocation: { _, _ in }, restoreLibraryLocation: { nil }, clearLibraryLocation: {},
                             libraryStateRoot: nil, cloudLibrary: nil, automaticCloudLibrarySource: nil,
                             startsCloudOfferMonitor: false,
                             makeLibraryStore: { LibraryStore(root: $0, accessRoot: $1, isDataless: isDataless, requestDownload: { _ in }) },
                             preferenceMirror: nil)
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        await model.openLibrary(root, persist: false)
        model.undoManager = scroll.documentView?.undoManager
        return (root, model)
    }

    @discardableResult
    private func write(_ root: URL, _ path: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Claude Code (or iCloud) writing the file: plain bytes, a later date.
    private func writeOutside(_ root: URL, _ path: String, _ text: String) throws {
        let url = try write(root, path, text)
        let later = (OwnWriteLedger.modificationDate(url) ?? Date()).addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: url.path)
    }

    private func read(_ root: URL, _ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for model state", file: file, line: line)
    }
}
