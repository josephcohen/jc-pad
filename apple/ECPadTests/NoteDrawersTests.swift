import AppKit
import SwiftUI
import XCTest

/// The Mac's two right-hand drawers made unambiguous (Eddie, 2026-11-02: "not clear how to open
/// up that side drawer, there are two"): the ✦ Claude button toggles the Claude pane and reads as
/// pressed while it shows; closing the pane brings back a note panel that was showing; Show/Hide
/// Note Panel (View menu and the note's “…”) puts the pane away; only the pane is called Claude
/// (the panel's tab is Reading, its stored key unchanged). Title-row renders with the pane closed
/// and open. Synthetic notes in a temp library.
@MainActor
final class NoteDrawersTests: XCTestCase {
    private var roots: [URL] = []
    private var savedPanel: Any?

    override func setUp() {
        super.setUp()
        savedPanel = UserDefaults.standard.object(forKey: "ecpad.notePanelVisible")
    }

    override func tearDown() {
        UserDefaults.standard.set(savedPanel, forKey: "ecpad.notePanelVisible")
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    private func fixture() async throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-note-drawers-\(UUID().uuidString)")
        roots.append(root)
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        for (path, text) in ["note.md": "# Note\n\n## Plan\n\nA synthetic note with a heading.\n", "other.md": "# Other\n\nA second note.\n"] {
            try Data(text.utf8).write(to: library.appendingPathComponent(path))
        }
        let model = meetingAppModel(support: support, granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")))
        await model.openLibrary(library, persist: false)
        for _ in 0..<600 where model.snapshot.sheets.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "note.md"
        return model
    }

    func testTheClaudeButtonTogglesThePaneAndTheNotePanelComesBack() async throws {
        let model = try await fixture()
        model.notePanelVisible = true
        XCTAssertTrue(model.isNotePanelShown)
        XCTAssertFalse(model.isClaudePaneVisible)

        model.toggleClaudePane()
        XCTAssertTrue(model.isClaudePaneVisible)
        XCTAssertFalse(model.isNotePanelShown, "the pane takes that side")
        XCTAssertTrue(model.notePanelVisible, "covered, not turned off")
        model.toggleClaudePane()
        XCTAssertFalse(model.isClaudePaneVisible, "a second click closes it, as its ×")
        XCTAssertTrue(model.isNotePanelShown, "the panel that was showing comes back")

        model.openClaudePane(.analysis)
        model.closeDraftPane()
        XCTAssertTrue(model.isNotePanelShown, "the × restores it too")

        model.notePanelVisible = false
        model.toggleClaudePane()
        model.toggleClaudePane()
        XCTAssertFalse(model.isNotePanelShown, "a hidden panel stays hidden")

        model.openBeside("other.md")
        XCTAssertTrue(model.draftPaneVisible)
        XCTAssertFalse(model.isClaudePaneVisible, "Open Beside is not the Claude pane")
        model.toggleClaudePane()
        XCTAssertTrue(model.isClaudePaneVisible, "so the button opens Claude there instead of closing the column")
    }

    func testShowNotePanelPutsTheClaudePaneAway() async throws {
        let model = try await fixture()
        model.notePanelVisible = false
        model.openClaudePane(.draft)
        XCTAssertTrue(model.canToggleNotePanel)
        model.toggleNotePanel()
        XCTAssertFalse(model.draftPaneVisible)
        XCTAssertTrue(model.isNotePanelShown)
        model.toggleNotePanel()
        XCTAssertFalse(model.isNotePanelShown)
        XCTAssertFalse(model.notePanelVisible)
        let focus = UserDefaults.standard.object(forKey: AppModel.focusKey)
        defer { UserDefaults.standard.set(focus, forKey: AppModel.focusKey) }
        model.isFocus = true
        XCTAssertFalse(model.canToggleNotePanel, "Focus hides both drawers")
        model.isFocus = false
    }

    func testOnlyThePaneIsCalledClaude() {
        XCTAssertEqual(NotePanelTab.claude.rawValue, "Chat", "the stored tab key is kept")
        XCTAssertEqual(AppShortcut.claude.title, "Claude", "View › Claude (⌃⌘A) opens the pane on its home")
        XCTAssertEqual(AppShortcut.claude.display, "⌃⌘A")
        XCTAssertEqual(AppShortcut.notePanel.display, "⌥⌘I")
    }

    func testTitleRowSnapshotsWithThePaneClosedAndOpen() async throws {
        let model = try await fixture()
        model.notePanelVisible = true
        let theme = Theme.standard
        let row = HStack(spacing: 0) {
            Spacer(minLength: 0)
            MacNoteControls()
        }
        .background(theme.mainBg.color)
        .environment(model)
        let size = NSSize(width: 360, height: theme.titleBarHeight * 2)
        for open in [false, true] {
            if open { model.openClaudePane(.analysis) } else { model.closeDraftPane() }
            XCTAssertEqual(model.isClaudePaneVisible, open)
            for dark in [false, true] {
                let strip = try XCTUnwrap(GlassSnapshot.render(row, size: size, dark: dark, solid: true))
                print("snapshot: \(try EditorSnapshotTests.write(strip, name: "title-row-claude-\(open ? "open" : "closed")-\(dark ? "dark" : "light")").path)")
            }
            let window = try XCTUnwrap(DraftTests.renderWindow(model, dark: false))
            print("snapshot: \(try EditorSnapshotTests.write(window, name: "drawers-claude-\(open ? "open" : "closed")").path)")
        }
    }
}
