import AppKit
import SwiftUI
import XCTest

/// “Not in a project” on All (2026-11-13): the notes no project lists, one labeled filter, hidden
/// when it would not narrow the list. Temp libraries only.
@MainActor
final class NotInProjectTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-not-in-project-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private var library: URL { root.appendingPathComponent("library") }
    private var support: URL { root.appendingPathComponent("support") }

    static let notes = ["pricing.md": "# Pricing\n\nOne price, no tiers.", "Inbox/call.md": "# Call with Ana\n\nShe liked the plain files.",
                        "garden.md": "# Garden\n\nTomatoes in May.", "Work/plan.md": "# Plan\n\nShip the editor."]

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func makeModel(projects: Bool = true) async throws -> AppModel {
        for (path, text) in Self.notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        if projects {
            try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/plan.md", .notes), ("pricing.md", .thinking)])
        }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.support.appendingPathComponent("c.json") },
                             pinsURL: { _ in self.support.appendingPathComponent("p.json") },
                             journalURL: { _ in self.support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in self.support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in self.support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == Self.notes.count && model.projects.count == (projects ? 1 : 0) }
        return model
    }

    func testTheFilterShowsTheNotesNoProjectListsAndHidesWhenEveryNoteIsInOne() async throws {
        let model = try await makeModel()
        model.selectScope(.all)
        XCTAssertTrue(model.showsNotInProjectFilter)
        XCTAssertEqual(Set(model.notInProjectSheets.map(\.path)), ["Inbox/call.md", "garden.md"])
        XCTAssertEqual(model.scopedSheets.count, 4, "off: every note")

        model.setNotInProjectOnly(true)
        XCTAssertTrue(model.notInProjectActive)
        XCTAssertEqual(Set(model.scopedSheets.map(\.path)), ["Inbox/call.md", "garden.md"])
        XCTAssertEqual(Set(model.noteList().order(claudeOpen: true)), ["Inbox/call.md", "garden.md"])
        XCTAssertEqual(model.scopeTitle, "Not in a project")
        XCTAssertEqual(model.scopeFileFolders, [], "files are not notes: none while it filters")

        // A note listed somewhere leaves the list at once.
        model.listInProject("Projects/Deal", path: "garden.md", title: "Garden")
        try await until { model.isInProject("garden.md", "Projects/Deal") }
        XCTAssertEqual(model.scopedSheets.map(\.path), ["Inbox/call.md"])
        XCTAssertEqual(model.noteList().order(claudeOpen: true), ["Inbox/call.md"])

        // Every note in a project: the control hides and All shows every note.
        model.listInProject("Projects/Deal", path: "Inbox/call.md", title: "Call with Ana")
        try await until { model.isInProject("Inbox/call.md", "Projects/Deal") }
        XCTAssertFalse(model.showsNotInProjectFilter)
        XCTAssertFalse(model.notInProjectActive)
        XCTAssertEqual(model.scopedSheets.count, 4)
        XCTAssertEqual(model.scopeTitle, "All Notes")
    }

    func testLeavingAllOrChoosingAllAgainTurnsItOff() async throws {
        let model = try await makeModel()
        model.selectScope(.all)
        model.setNotInProjectOnly(true)
        model.selectScope(.folder("Work"))
        XCTAssertFalse(model.notInProjectOnly)
        model.selectScope(.all)
        model.setNotInProjectOnly(true)
        model.showAllFromProjectsSidebar()
        XCTAssertFalse(model.notInProjectActive, "the All row is every note")
        // Only on All.
        model.selectScope(.folder("Work"))
        model.setNotInProjectOnly(true)
        XCTAssertFalse(model.notInProjectOnly)
    }

    func testWithoutProjectsThereIsNoFilter() async throws {
        let model = try await makeModel(projects: false)
        model.selectScope(.all)
        XCTAssertEqual(model.notInProjectSheets.count, 4)
        XCTAssertFalse(model.showsNotInProjectFilter, "it would not narrow All")
    }

    /// The All list with the filter off and on, Mac column and iPhone list.
    func testAllListSnapshots() async throws {
        let model = try await makeModel()
        model.selectScope(.all)
        for on in [false, true] {
            model.setNotInProjectOnly(on)
            let state = on ? "on" : "off"
            for dark in [false, true] {
                let mac = NSSize(width: 320, height: 520)
                try write(NoInboxTests.render(NotesListView().environment(model).frame(width: mac.width, height: mac.height),
                                              size: mac, dark: dark), "not-in-project-mac-\(state)-\(dark ? "dark" : "light")")
            }
            let phone = NSSize(width: 402, height: 640)
            try write(NoInboxTests.render(NotesListView().environment(model).environment(\.phoneLayout, true)
                .frame(width: phone.width, height: phone.height), size: phone, dark: false), "not-in-project-phone-\(state)-light")
        }
    }

    private func write(_ data: Data?, _ name: String) throws {
        print("snapshot: \(try EditorSnapshotTests.write(XCTUnwrap(data), name: name).path)")
    }
}
