import AppKit
import XCTest

/// A project's Claude Code note in the note editor (2026-11-12: “make them editable … work with
/// the markup feature … cross something out”): it opens like a note, saves to its own file and
/// nothing else, follows the note rule for changes written elsewhere, stays out of the library,
/// and Mark Up's revision (a cross-out among the changes) applies to it as one undo step; beside
/// the open note (Open Beside) it is the same editable note. Temp libraries only; Claude's reply is
/// a canned stream (no network).
@MainActor
final class ClaudeCodeNoteEditingTests: XCTestCase {
    private static let project = "Projects/Pricing"
    private static let notes = project + "/Claude Code"
    private static let path = notes + "/olto.md"
    private static let original = "# Olto at 3995\n\nMargin holds at the new price, very comfortably.\n\nWrap attach rate rises to forty percent.\n"
    private var roots: [URL] = []
    private var windows: [NSWindow] = []

    override func tearDown() {
        for window in windows { window.close() }
        windows = []
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    func testTheDropBoxPathIsRecognised() {
        XCTAssertTrue(ClaudeCodeNotes.isNotePath("Projects/Pricing/Claude Code/olto.md"))
        XCTAssertFalse(ClaudeCodeNotes.isNotePath("Projects/Pricing/Claude Code/charts/olto.md"), "subfolders are not the drop box")
        XCTAssertFalse(ClaudeCodeNotes.isNotePath("Projects/Pricing/Claude Code/.olto.md"))
        XCTAssertFalse(ClaudeCodeNotes.isNotePath("Projects/Pricing/olto.md"))
        XCTAssertFalse(ClaudeCodeNotes.isNotePath("Work/Claude Code/olto.md"))
        XCTAssertFalse(ClaudeCodeNotes.isNotePath("Projects/Pricing/Claude Code/table.csv"))
    }

    /// Opened from the project, edited and saved: the same file changes and nothing else is
    /// written in the library; the card is retitled by the heading, the file keeps its name; it
    /// stays out of the library's notes, search and the AI index, and the AI Doc reads the edit.
    func testEditingAClaudeCodeNoteSavesItsOwnFileAndNothingElse() async throws {
        let (root, model) = try await openNote()
        let path = Self.path
        XCTAssertEqual(model.openSheet?.path, path)
        XCTAssertTrue(model.isClaudeCodeNoteOpen)
        XCTAssertNil(model.projectPreview, "in the note editor, not a preview")
        XCTAssertNil(model.openSheetMeta, "no library entry: Rename, Move, Pin and Duplicate stay off")
        XCTAssertEqual(model.openClaudeCodeNote?.title, "Olto at 3995")
        XCTAssertTrue(model.editor.isEditable)
        XCTAssertEqual(model.editor.text, Self.original)
        let item = try XCTUnwrap(model.projectItems(Self.project).first { $0.target == path })
        XCTAssertTrue(model.isProjectItemSelected(item))
        XCTAssertTrue(model.canMarkUpCurrentNote)
        let before = try files(root)

        let heading = (model.editor.text as NSString).range(of: "Olto at 3995")
        model.editor.replace(heading, with: "Olto at 4195", selecting: NSRange(location: heading.location, length: 0))
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: "\nMy own line.\n", selecting: NSRange(location: end, length: 0))
        model.flushSave()

        let expected = Self.original.replacingOccurrences(of: "3995", with: "4195") + "\nMy own line.\n"
        XCTAssertEqual(try read(root, path), expected)
        XCTAssertEqual(try files(root), before, "the same file, nothing else (no rename, no copy, no note)")
        XCTAssertEqual(model.openSheet?.path, path)
        XCTAssertEqual(model.saveState, .saved)
        XCTAssertTrue(model.ownWrites.explains([root.appendingPathComponent(path)]), "the watcher's echo is our own write")
        let versions = try NoteHistoryStore(library: root, deviceName: "test").versionsAfterQueue(for: path)
        XCTAssertEqual(versions.first?.reason, .edit, "history as for a note")

        try assertStillClaudes(model, path: path, title: "Olto at 4195", text: "My own line.")
        await model.refresh()
        try assertStillClaudes(model, path: path, title: "Olto at 4195", text: "My own line.")
        XCTAssertEqual(model.openSheet?.path, path, "a rescan keeps it open")
        XCTAssertEqual(model.editor.text, expected)
        XCTAssertNil(model.errorMessage)
    }

    /// A Claude Code note named `untitled.md` keeps its name when its heading is typed (a note
    /// would be renamed to the title's slug).
    func testAnUntitledClaudeCodeNoteIsNeverRenamed() async throws {
        let (root, model) = try await openNote(file: "untitled.md", text: "Findings.\n")
        let path = Self.notes + "/untitled.md"
        model.editor.replace(NSRange(location: 0, length: 0), with: "# Price test\n\n", selecting: NSRange(location: 0, length: 0))
        model.flushSave()
        XCTAssertEqual(model.openSheet?.path, path)
        XCTAssertEqual(try read(root, path), "# Price test\n\nFindings.\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(Self.notes + "/price-test.md").path))
    }

    /// Claude Code rewrites the open note: with nothing unsaved the editor reloads it (history
    /// keeps it as from elsewhere); with typing not yet saved, the typing is saved as for any note
    /// and the version Claude Code wrote is kept in the note's history first, never lost.
    func testAnOutsideRewriteFollowsTheNoteRule() async throws {
        let (root, model) = try await openNote()
        let path = Self.path
        let history = NoteHistoryStore(library: root, deviceName: "test")

        let rewritten = "# Olto at 3995\n\nClaude Code's second pass.\n"
        try writeOutside(root, path, rewritten)
        await model.refresh()
        try await until { model.editor.text == rewritten }
        XCTAssertEqual(model.openSheet?.path, path)
        XCTAssertEqual(try history.versionsAfterQueue(for: path).first?.reason, .externalChange(NoteHistoryDevice.externalSource))
        XCTAssertEqual(try read(root, path), rewritten, "a reload writes nothing")

        // Typing, then Claude Code writes again before the save.
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: "Mine.\n", selecting: NSRange(location: end, length: 0))
        let third = "# Olto at 3995\n\nClaude Code's third pass.\n"
        try writeOutside(root, path, third)
        model.flushSave()
        XCTAssertEqual(try read(root, path), rewritten + "Mine.\n", "the typing is saved, as for a note")
        let versions = try history.versionsAfterQueue(for: path)
        let texts = try versions.compactMap { try history.content(path: path, versionID: $0.id) }
        XCTAssertTrue(texts.contains(third), "the version written elsewhere is in the history")
        XCTAssertTrue(texts.contains(rewritten + "Mine.\n"))
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path == path })
    }

    /// The Mac's Mark Up makes the numbered copy of a Claude Code note; Revise with Claude's
    /// review (a cross-out read as a `cut` of those words, and an `edit`) applies with Accept All
    /// to the note's text as one undo step and saves it to the file.
    func testARevisionWithACrossOutAppliesToTheClaudeCodeNote() async throws {
        var reply = ""
        let (root, model) = try await openNote(revision: {
            { _, _, _, _ in
                AsyncThrowingStream { continuation in
                    continuation.yield(reply)
                    continuation.finish()
                }
            }
        })
        let path = Self.path
        XCTAssertTrue(model.canMarkUpCurrentNote)
        model.markUpCurrentNote()   // the Mac: a numbered copy in the inbox
        XCTAssertNil(model.errorMessage)
        await model.markup.waitForReload()
        let copy = try XCTUnwrap(model.markup.packages.first { $0.notePath == path })
        XCTAssertEqual(model.markup.inboxPackages.map(\.id), [copy.id], "the copy waits in the inbox")
        XCTAssertEqual(model.markupPDFTitle(copy), "Olto at 3995", "named by its heading")
        XCTAssertEqual(model.markup.imageFolder(for: copy)?.standardizedFileURL.path,
                       root.appendingPathComponent(Self.notes).standardizedFileURL.path, "charts resolve from its folder")

        let struck = try XCTUnwrap(copy.paragraphs.first { $0.text.hasPrefix("Margin holds") })
        let edited = try XCTUnwrap(copy.paragraphs.first { $0.text.hasPrefix("Wrap attach") })
        func change(_ paragraph: MarkupParagraph, _ revised: String, _ kind: String, _ mark: String) -> [String: String] {
            ["paragraph": paragraph.label, "understood_mark": mark, "original": paragraph.text, "revised": revised,
             "kind": kind, "rationale": "As marked."]
        }
        let json = try JSONSerialization.data(withJSONObject: [
            "summary": "Cut the struck words and tightened the rate.",
            "changes": [change(struck, "Margin holds at the new price.", "cut", "“, very comfortably” is struck through"),
                        change(edited, "Wrap attach rate rises to 40%.", "edit", "“forty percent” → “40%”")],
        ], options: [.sortedKeys])
        reply = String(decoding: json, as: UTF8.self)

        var marked = copy
        marked.pageImages = ["page-1.png"]
        let store = MarkupStore.root(in: root)
        try MarkupStore.write(marked, in: store, coordinated: false)
        try TestImage.data(width: 400, height: 600).write(to: MarkupStore.folder(id: marked.id, in: store).appendingPathComponent("page-1.png"))
        model.reviseMarkup(marked)
        try await until { !model.markup.isReading }
        XCTAssertNil(model.markup.error)
        XCTAssertEqual(model.markup.proposals.map(\.kind), [.cut, .edit])
        XCTAssertEqual(model.markup.reviewPackage?.notePath, path)

        model.acceptAllMarkup()
        let expected = "# Olto at 3995\n\nMargin holds at the new price.\n\nWrap attach rate rises to 40%.\n"
        XCTAssertEqual(model.editor.text, expected, "only the struck words are cut")
        XCTAssertEqual(try read(root, path), expected, "saved to the note's file")
        XCTAssertEqual(model.openSheet?.path, path)
        XCTAssertEqual(model.markup.result, "Applied 2 of 2 changes")
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path == path })

        let undo = try XCTUnwrap(model.editor.textView?.undoManager)
        XCTAssertEqual(undo.undoActionName, "Apply Markup")
        undo.undo()
        XCTAssertEqual(model.editor.text, Self.original, "one undo step takes all of it back")
        model.flushSave()
        XCTAssertEqual(try read(root, path), Self.original)
    }

    /// `![Title](charts/name.png)` pictures still resolve from the note's folder in the editor.
    func testChartsResolveInTheNoteEditor() async throws {
        let (root, model) = try await openNote(text: "# Margin\n\n![Margin by price](charts/margin.png)\n", chart: true)
        let folder = try XCTUnwrap(model.editor.imageFolder)
        XCTAssertEqual(folder.standardizedFileURL.path, root.appendingPathComponent(Self.notes).standardizedFileURL.path)
        XCTAssertEqual(EditorImages.resolve("charts/margin.png", folder: folder)?.path,
                       root.appendingPathComponent(Self.notes + "/charts/margin.png").standardizedFileURL.path)
    }

    /// Deleting the open Claude Code note from its card: typing saved, the editor closed, the
    /// project shown, the file in the Trash.
    func testDeletingTheOpenNoteClosesItAndShowsTheProject() async throws {
        let (root, model) = try await openNote()
        let end = (model.editor.text as NSString).length
        model.editor.replace(NSRange(location: end, length: 0), with: "Last words.\n", selecting: NSRange(location: end, length: 0))
        model.trashProjectFile(folder: Self.project, target: Self.path)
        XCTAssertNil(model.openSheet)
        XCTAssertEqual(model.showsProject, Self.project)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(Self.path).path))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(".trash/olto.md"), encoding: .utf8), Self.original + "Last words.\n")
        XCTAssertNil(model.errorMessage)
    }

    // MARK: Open Beside

    private static let margin = notes + "/margin.md"
    private static let marginText = "# Margin at 3995\n\nWhy it holds.\n"

    /// Open Beside (2026-11-12: two research notes side by side): the note beside is edited like
    /// the left one and saved in place: the same file and nothing else, never renamed by its new
    /// heading, still Claude's material and never a note of the library.
    func testEditingAClaudeCodeNoteBesideSavesItInPlace() async throws {
        let (root, model) = try await openNote(others: ["untitled.md": "Findings.\n"])
        let path = Self.notes + "/untitled.md"
        hostBeside(model)
        model.openBeside(path)
        XCTAssertEqual(model.besidePath, path)
        XCTAssertEqual(model.openSheet?.path, Self.path, "the left note stays")
        XCTAssertNil(model.besideDocument)
        XCTAssertNil(model.besideDetail, "no read-only line")
        XCTAssertTrue(model.besideEditor.isEditable)
        XCTAssertEqual(model.besideEditor.imageFolder?.standardizedFileURL.path,
                       root.appendingPathComponent(Self.notes).standardizedFileURL.path, "charts resolve from its folder")
        let before = try files(root)

        model.besideEditor.replace(NSRange(location: 0, length: 0), with: "# Price test\n\n",
                                   selecting: NSRange(location: 0, length: 0), undoName: "Typing")
        model.flushBesideSave()
        XCTAssertEqual(try read(root, path), "# Price test\n\nFindings.\n")
        XCTAssertEqual(try files(root), before, "the same file, nothing else (no rename, no copy, no note)")
        XCTAssertEqual(model.besidePath, path)
        XCTAssertEqual(model.besideTitle, "Price test")
        XCTAssertTrue(model.ownWrites.explains([root.appendingPathComponent(path)]), "the watcher's echo is our own write")
        XCTAssertEqual(try read(root, Self.path), Self.original, "the left note is untouched")
        try assertStillClaudes(model, path: path, title: "Price test", text: "Findings.")
        await model.refresh()
        try assertStillClaudes(model, path: path, title: "Price test", text: "Findings.")
        XCTAssertEqual(model.besidePath, path, "a rescan keeps it beside")
        XCTAssertEqual(model.besideEditor.text, "# Price test\n\nFindings.\n")
        XCTAssertNil(model.errorMessage)
    }

    /// One note, one side: Open Beside (menu, Option-click, ⌥⌘O all reach `openBeside`) does
    /// nothing for the note on the left, and opening the note beside on the left closes the copy.
    func testAClaudeCodeNoteIsNeverOnBothSides() async throws {
        let (_, model) = try await openNote(others: ["margin.md": Self.marginText])
        model.openBeside(Self.path)
        XCTAssertNil(model.besidePath, "the left note is never also beside")
        XCTAssertFalse(model.isBesidePaneVisible)
        XCTAssertFalse(model.canOpenSelectedBeside, "⌥⌘O: the selected note is the open one")

        model.openBeside(Self.margin)
        XCTAssertEqual(model.besidePath, Self.margin)
        model.openBeside(Self.path)
        XCTAssertEqual(model.besidePath, Self.margin, "still the other note beside")

        model.openProjectItem(try XCTUnwrap(model.projectItems(Self.project).first { $0.target == Self.margin }))
        try await until { model.openSheet?.path == Self.margin }
        XCTAssertNil(model.besidePath, "opened on the left: the copy beside closes")
        XCTAssertFalse(model.isBesidePaneVisible)
        XCTAssertEqual(model.editor.text, Self.marginText)
    }

    /// Swap exchanges two Claude Code notes, and a Claude Code note with a note of the library,
    /// either way round; each side stays editable and the Claude Code note out of the library.
    func testSwapWithAClaudeCodeNoteOnEitherSide() async throws {
        let (_, model) = try await openNote(others: ["margin.md": Self.marginText])
        hostBeside(model)
        model.openBeside(Self.margin)

        model.swapBeside()
        XCTAssertEqual(model.openSheet?.path, Self.margin)
        XCTAssertEqual(model.besidePath, Self.path)
        XCTAssertEqual(model.editor.text, Self.marginText)
        XCTAssertEqual(model.besideEditor.text, Self.original)
        XCTAssertTrue(model.isClaudeCodeNoteOpen)
        XCTAssertTrue(model.besideEditor.isEditable)

        model.openBeside("Work/plan.md")
        XCTAssertEqual(model.besidePath, "Work/plan.md")
        model.swapBeside()
        XCTAssertEqual(model.openSheet?.path, "Work/plan.md", "a library note on the left")
        XCTAssertEqual(model.besidePath, Self.margin, "the Claude Code note beside")
        XCTAssertEqual(model.besideEditor.text, Self.marginText)
        XCTAssertTrue(model.besideEditor.isEditable)
        model.swapBeside()
        XCTAssertEqual(model.openSheet?.path, Self.margin)
        XCTAssertEqual(model.besidePath, "Work/plan.md")
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path == Self.margin })
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path == Self.path })
        XCTAssertNil(model.errorMessage)
    }

    /// Claude Code rewrites the note beside, by the left editor's rule: with nothing unsaved it
    /// reloads (history keeps it as from elsewhere); typing not yet saved is never reloaded over,
    /// it is saved, and the version written elsewhere is kept in the note's history first.
    func testAnOutsideRewriteOfTheNoteBesideFollowsTheNoteRule() async throws {
        let (root, model) = try await openNote(others: ["margin.md": Self.marginText])
        let path = Self.margin
        let history = NoteHistoryStore(library: root, deviceName: "test")
        hostBeside(model)
        model.openBeside(path)

        let rewritten = "# Margin at 3995\n\nClaude Code's second pass.\n"
        try writeOutside(root, path, rewritten)
        await model.refresh()
        try await until { model.besideEditor.text == rewritten }
        XCTAssertEqual(model.besidePath, path)
        XCTAssertEqual(try history.versionsAfterQueue(for: path).first?.reason, .externalChange(NoteHistoryDevice.externalSource))
        XCTAssertEqual(try read(root, path), rewritten, "a reload writes nothing")
        XCTAssertEqual(model.editor.text, Self.original, "the left note is untouched")

        let end = (model.besideEditor.text as NSString).length
        model.besideEditor.replace(NSRange(location: end, length: 0), with: "Mine.\n",
                                   selecting: NSRange(location: end + 6, length: 0), undoName: "Typing")
        let third = "# Margin at 3995\n\nClaude Code's third pass.\n"
        try writeOutside(root, path, third)
        model.flushBesideSave()
        XCTAssertEqual(try read(root, path), rewritten + "Mine.\n", "the typing is saved, as for a note")
        let texts = try history.versionsAfterQueue(for: path).compactMap { try history.content(path: path, versionID: $0.id) }
        XCTAssertTrue(texts.contains(third), "the version written elsewhere is in the history")

        // A rescan while typing is unsaved never reloads over it.
        let typed = rewritten + "Mine.\nAgain.\n"
        model.besideEditor.replace(NSRange(location: (model.besideEditor.text as NSString).length, length: 0), with: "Again.\n",
                                   selecting: NSRange(location: (typed as NSString).length, length: 0), undoName: "Typing")
        try writeOutside(root, path, "# Margin at 3995\n\nClaude Code's fourth pass.\n")
        await model.refresh()
        XCTAssertEqual(model.besideEditor.text, typed, "typing is never reloaded over")
        model.flushBesideSave()
        XCTAssertEqual(try read(root, path), typed)
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path == path })
        XCTAssertNil(model.errorMessage)
    }

    /// Deleting the note beside from its card: its typing saved, the pane closed, the file in the Trash.
    func testDeletingTheNoteBesideSavesAndClosesIt() async throws {
        let (root, model) = try await openNote(others: ["margin.md": Self.marginText])
        hostBeside(model)
        model.openBeside(Self.margin)
        let end = (model.besideEditor.text as NSString).length
        model.besideEditor.replace(NSRange(location: end, length: 0), with: "Last words.\n",
                                   selecting: NSRange(location: end + 12, length: 0), undoName: "Typing")
        model.trashProjectFile(folder: Self.project, target: Self.margin)
        XCTAssertNil(model.besidePath)
        XCTAssertFalse(model.isBesidePaneVisible)
        XCTAssertEqual(model.openSheet?.path, Self.path, "the left note stays")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(".trash/margin.md"), encoding: .utf8),
                       Self.marginText + "Last words.\n")
        XCTAssertNil(model.errorMessage)
    }

    // MARK: Helpers

    /// The beside editor in a window, so typing reaches its delegate and schedules its save.
    private func hostBeside(_ model: AppModel) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = model.besideEditor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
    }

    private func assertStillClaudes(_ model: AppModel, path: String, title: String, text: String,
                                    file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path == path }, "never a note of the library (lists, AI index)", file: file, line: line)
        XCTAssertTrue(model.searchResults(text).isEmpty, "never a search hit", file: file, line: line)
        XCTAssertTrue(model.isExcludedFromAI(path), "never read as the owner's", file: file, line: line)
        XCTAssertFalse(model.isClaudeWritten(path), "the ledger is untouched", file: file, line: line)
        let item = try XCTUnwrap(model.projectItems(Self.project).first { $0.target == path }, file: file, line: line)
        XCTAssertEqual(item.type, .claudeCode, file: file, line: line)
        XCTAssertEqual(item.title, title, "the card follows the heading", file: file, line: line)
        XCTAssertEqual(item.tags.first, ClaudeCodeNotes.source, file: file, line: line)
        let material = try XCTUnwrap(model.projectSynthesisItems(Self.project).first { $0.title == title }, file: file, line: line)
        XCTAssertEqual(material.type, ClaudeCodeNotes.synthesisType, file: file, line: line)
        XCTAssertEqual(material.text?.contains(text), true, "the AI Doc reads the edit", file: file, line: line)
    }

    /// A library with a note of the owner's and the project “Pricing” whose `Claude Code/` holds
    /// one note, opened from the project's list in a model with an offscreen editor.
    private func openNote(file: String = "olto.md", text: String? = nil, chart: Bool = false, others: [String: String] = [:],
                          revision: @escaping () -> AIImageStreamingRequest? = { nil }) async throws -> (URL, AppModel) {
        let text = text ?? Self.original
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ecpad-cc-edit-\(UUID().uuidString)", isDirectory: true)
        let support = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support")
        roots += [root, support]
        try write(root, "Work/plan.md", "# Plan\n\nMine.")
        try write(root, ProjectFile.path(folder: Self.project), ProjectFile.initial(name: "Pricing"))
        try write(root, Self.notes + "/" + file, text)
        for (name, other) in others { try write(root, Self.notes + "/" + name, other) }
        if chart {
            let url = root.appendingPathComponent(Self.notes + "/charts/margin.png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try TestImage.data(width: 800, height: 450).write(to: url)
        }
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
                             startsCloudOfferMonitor: false, preferenceMirror: nil, markupRevisionRequest: revision)
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        await model.openLibrary(root, persist: false)
        let path = Self.notes + "/" + file
        try await until {
            ([file] + others.keys).allSatisfy { name in
                model.projectItems(Self.project).contains { $0.target == Self.notes + "/" + name && $0.state == .live }
            }
        }
        model.undoManager = scroll.documentView?.undoManager
        model.openProjectItem(try XCTUnwrap(model.projectItems(Self.project).first { $0.target == path }))
        try await until { model.openSheet?.path == path && model.editor.text == text }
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

    /// Every file of the library but EC Pad's own state (`.ecpad/`: history, markup, records).
    private func files(_ root: URL) throws -> Set<String> {
        let base = root.standardizedFileURL.path + "/"
        var out: Set<String> = []
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        while let url = walker?.nextObject() as? URL {
            let rel = String(url.standardizedFileURL.path.dropFirst(base.count))
            if rel.hasPrefix(".ecpad") { walker?.skipDescendants(); continue }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            out.insert(rel)
        }
        return out
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for model state", file: file, line: line)
    }
}
