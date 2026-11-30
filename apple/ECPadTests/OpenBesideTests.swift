import AppKit
import SwiftUI
import XCTest

@MainActor
final class OpenBesideTests: XCTestCase {
    private func model(in root: URL) -> AppModel {
        let ai = LibraryAIController(requestProvider: { nil }, location: { $0.appendingPathComponent("support/index.json") })
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("support/granola.json"))
        return AppModel(lock: AppLock(enabled: false), granola: granola,
                        connectionURL: { $0.appendingPathComponent("support/connections.json") }, libraryAI: ai,
                        draftsURL: { $0.appendingPathComponent("support/drafts") })
    }

    private func library() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-open-beside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("# Left\n\nLeft words.".utf8).write(to: root.appendingPathComponent("left.md"))
        try Data("# Right\n\nRight words.".utf8).write(to: root.appendingPathComponent("right.md"))
        return root
    }

    private func open(_ model: AppModel, root: URL) async throws {
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.snapshot.sheets.count, 2)
        for _ in 0..<200 where model.openSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "left.md"
        XCTAssertEqual(model.openSheet?.path, "left.md")
    }

    private func requireCoordinatedLibrary() throws {
        if ProcessInfo.processInfo.environment["ECPAD_DIRECT_XCTEST"] == "1" {
            throw XCTSkip("Direct XCTest cannot obtain NSFileCoordinator sandbox extensions; normal xcodebuild runs this integration.")
        }
    }

    func testContextActionsArePlatformAndItemSpecific() {
        XCTAssertEqual(ContextActions.note(beside: true), [.openBeside, .liveVersion], "the Mac, wide iOS")
        XCTAssertEqual(ContextActions.note(beside: false), [.liveVersion], "iPhone (compact) never offers Open Beside")
        XCTAssertEqual(ContextActions.projectItem(.note, extension: "md", beside: true), [.openBeside, .liveVersion])
        XCTAssertEqual(ContextActions.projectItem(.file, extension: "pdf", beside: true), [.openBeside])
        XCTAssertEqual(ContextActions.projectItem(.file, extension: "pdf", beside: false), [])
        XCTAssertEqual(ContextActions.projectItem(.file, extension: "txt", beside: true), [])
        XCTAssertEqual(ContextActions.projectItem(.link, extension: "", beside: true), [])
        XCTAssertEqual(ContextActions.projectItem(.claudeCode, extension: "md", beside: true), [.openBeside], "editable beside, no Live")
        XCTAssertEqual(ContextActions.projectItem(.claudeCode, extension: "md", beside: false), [])
        XCTAssertTrue(EnvironmentValues().besideAvailable, "the Mac always fits two documents")
        XCTAssertFalse(AppShortcut.openBeside.macOnly, "⌥⌘O reaches iPad hardware keyboards")
    }

    func testOptionOpenBesideDoesNotReplaceTheLeftNoteOrAllowItBesideItself() async throws {
        try requireCoordinatedLibrary()
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = model(in: root)
        try await open(model, root: root)

        model.openFromDrawer("right.md", beside: true)
        XCTAssertEqual(model.openSheet?.path, "left.md")
        XCTAssertEqual(model.besidePath, "right.md")
        XCTAssertEqual(model.sideWritingMode, .beside)

        model.openBeside("left.md")
        XCTAssertEqual(model.besidePath, "right.md", "a note cannot be beside itself")
    }

    func testRightEditorHasIndependentUndoAndSavesLikeANote() async throws {
        try requireCoordinatedLibrary()
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = model(in: root)
        try await open(model, root: root)
        model.openBeside("right.md")

        // Editing is a text-view operation in the app. Keep the right editor hosted so its
        // delegate observes the replacement and schedules the independent save.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = model.besideEditor.makeScrollView()
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { window.close() }

        XCTAssertNotNil(model.besideEditor.ownUndoManager)
        XCTAssertFalse(model.besideEditor.ownUndoManager === model.editor.ownUndoManager)
        let end = (model.besideEditor.text as NSString).length
        model.besideEditor.replace(NSRange(location: end, length: 0), with: "\nSaved beside.",
                                   selecting: NSRange(location: end + 14, length: 0), undoName: "Type")
        model.flushBesideSave()

        let saved = try String(contentsOf: root.appendingPathComponent("right.md"), encoding: .utf8)
        XCTAssertTrue(saved.hasSuffix("Saved beside."))
    }

    func testSwapExchangesLeftAndRightAfterSavingBoth() async throws {
        try requireCoordinatedLibrary()
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = model(in: root)
        try await open(model, root: root)
        model.openBeside("right.md")

        model.swapBeside()

        XCTAssertEqual(model.openSheet?.path, "right.md")
        XCTAssertEqual(model.besidePath, "left.md")
        XCTAssertEqual(model.editor.text, "# Right\n\nRight words.")
        XCTAssertEqual(model.besideEditor.text, "# Left\n\nLeft words.")
    }

    /// The owner looked for Open Beside on a project page (2026-11-12): My Doc goes beside as an
    /// editable note; the AI Doc goes beside read-only, and leaves it when it opens on the left.
    func testProjectDocsOpenBeside() async throws {
        try requireCoordinatedLibrary()
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(root: root)
        let folder = try store.createProject(name: "Deal")
        _ = try store.ensureProjectMyDoc(folder: folder, name: "Deal")
        let ai = "# Deal · AI Doc\n\nClaude's read of the deal."
        try Data(ai.utf8).write(to: root.appendingPathComponent(folder).appendingPathComponent(ProjectMasterDocs.aiFileName))
        let model = model(in: root)
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.projectSynthesisText(folder) == nil || model.projectMyDoc(folder) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        for _ in 0..<200 where model.openSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "left.md"

        model.openProjectMyDocBeside(folder)
        XCTAssertEqual(model.besidePath, folder + "/My Doc.md", "My Doc beside the open note, editable")
        XCTAssertEqual(model.openSheet?.path, "left.md")
        XCTAssertTrue(model.besideEditor.isEditable)

        model.openProjectSynthesisBeside(folder)
        XCTAssertNil(model.besidePath)
        XCTAssertEqual(model.besideDocument?.target, ProjectMasterDocs.aiPath(folder))
        XCTAssertEqual(model.besideTitle, "AI Doc")
        XCTAssertEqual(model.besideDetail, "Written by Claude · read-only")
        XCTAssertFalse(model.besideEditor.isEditable, "Claude's document stays read-only")
        XCTAssertTrue(model.besideEditor.text.contains("Claude's read of the deal."))
        XCTAssertEqual(model.besideEditor.imageFolder?.standardizedFileURL.path,
                       root.appendingPathComponent(folder).standardizedFileURL.path, "its pictures resolve in its folder")
        XCTAssertTrue(model.isBesidePaneVisible)

        model.openProjectSynthesis(folder)
        XCTAssertNil(model.besideDocument, "the same document is never on both sides")
        XCTAssertFalse(model.isBesidePaneVisible)
    }

    /// Two Claude Code research notes side by side (2026-11-12, the owner's main case): one shows in
    /// the note editor, the other goes beside as an editable note (as it opens on the left) with
    /// its charts resolving in its own folder; the same note is never on both sides.
    func testClaudeCodeNotesOpenBesideEditable() async throws {
        try requireCoordinatedLibrary()
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = "Projects/Pricing"
        let notes = folder + "/Claude Code"
        try FileManager.default.createDirectory(at: root.appendingPathComponent(notes + "/charts"), withIntermediateDirectories: true)
        try Data(ProjectFile.initial(name: "Pricing").utf8).write(to: root.appendingPathComponent(ProjectFile.path(folder: folder)))
        try Data("# Olto at 3995\n\nMargin holds.".utf8).write(to: root.appendingPathComponent(notes + "/olto.md"))
        let margin = "# Margin at 3995\n\nWhy it holds.\n\n![Margin by price](charts/margin.png)\n"
        try Data(margin.utf8).write(to: root.appendingPathComponent(notes + "/margin.md"))
        let model = model(in: root)
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.projectItems(folder).filter({ $0.type == .claudeCode }).count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let items = model.projectItems(folder).filter { $0.type == .claudeCode }
        let olto = try XCTUnwrap(items.first { $0.target.hasSuffix("olto.md") })
        let marginItem = try XCTUnwrap(items.first { $0.target.hasSuffix("margin.md") })
        for _ in 0..<200 where model.openSheet == nil { try await Task.sleep(for: .milliseconds(10)) }

        // A Claude Code note opens in the note editor (editable, 2026-11-12), not as a preview.
        model.openProjectItem(olto)
        for _ in 0..<200 where model.openSheet?.path != olto.target { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.openSheet?.path, olto.target, "one research note in the detail")
        model.openBeside(olto.target)
        XCTAssertNil(model.besidePath, "never the same note on both sides")
        XCTAssertFalse(model.isBesidePaneVisible)

        model.openBeside(marginItem.target)
        XCTAssertEqual(model.besidePath, marginItem.target)
        XCTAssertNil(model.besideDocument, "a note beside, not Claude's read-only document")
        XCTAssertNil(model.besideDetail, "no read-only line")
        XCTAssertEqual(model.besideTitle, "Margin at 3995")
        XCTAssertTrue(model.besideEditor.isEditable)
        XCTAssertEqual(model.besideEditor.text, margin)
        let images = try XCTUnwrap(model.besideEditor.imageFolder)
        XCTAssertEqual(images.standardizedFileURL.path, root.appendingPathComponent(notes).standardizedFileURL.path,
                       "charts/… resolves in the note's own folder")
        XCTAssertTrue(model.isBesidePaneVisible)
    }

    func testOpenBesideShortcutIsUniqueAndNotReserved() {
        XCTAssertEqual(AppShortcut.openBeside.display, "⌥⌘O")
        let all = AppShortcut.allCases.map(\.display)
        XCTAssertEqual(Set(all).count, all.count)
        XCTAssertFalse(AppShortcut.reserved.contains { AppShortcut.display($0.key, $0.modifiers) == AppShortcut.openBeside.display })
    }

    func testOpenBesideDarkSnapshot() throws {
        let left = EditorController()
        left.load("# Left note\n\nThe source stays open and editable here.\n\n## What I am working through\n\nA calm split keeps both documents in view.", editable: true)
        let right = EditorController()
        right.load("# Right note\n\nThis second note has its own editor, selection and undo history.\n\n## Notes beside the draft\n\nChanges save back to this note without touching the left.", editable: true)

        let size = NSSize(width: 1280, height: 800)
        let split = HStack(spacing: 0) {
            MarkdownEditor(controller: left)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Theme.standard.mdHr.color.frame(width: Theme.standard.notePanelDividerWidth)
            BesideColumn(title: "Right note", showsSwap: true, swap: {}, close: {}) {
                MarkdownEditor(controller: right)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        let host = NSHostingController(rootView: split
            .environment(\.theme, .standard)
            .environment(\.solidGlass, true))
        host.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        window.appearance = appearance
        window.contentViewController = host
        window.setContentSize(size)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let frame = try XCTUnwrap(window.contentView?.superview)
        frame.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
            frame.cacheDisplay(in: frame.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "open-beside-dark")
    }
}
