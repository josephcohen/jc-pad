import AppKit
import SwiftUI
import XCTest

/// No Inbox as a place (2026-11-13, Eddie: “why do we even have an inbox. shouldnt that just be
/// all”): notes at the library root and in a top-level folder named Inbox have no folder. They are
/// in All and on Home; there is no Unfiled or Inbox row, the Inbox folder's own folders stand at the
/// top, Move to Folder › No Folder puts a note at the root, nothing moves on disk. Temp libraries only.
@MainActor
final class NoInboxTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-no-inbox-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private var library: URL { root.appendingPathComponent("library") }
    private var support: URL { root.appendingPathComponent("support") }

    static let notes = ["loose.md": "# Loose\n\nAt the root.", "Inbox/memo.md": "# Memo\n\nIn the Inbox folder.",
                        "Inbox/Trips/lisbon.md": "# Lisbon\n\nA folder inside Inbox.", "Personal/run.md": "# Run\n\nPersonal.",
                        "Work/plan.md": "# Plan\n\nWork.", "Archive/old.md": "# Old\n\nArchived."]

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    private func makeModel(scope: NoteScope? = nil) async throws -> AppModel {
        for (path, text) in Self.notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/plan.md", .notes)])
        let suite = "ec-no-inbox-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        scope?.save(defaults)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.support.appendingPathComponent("c.json") },
                             pinsURL: { _ in self.support.appendingPathComponent("p.json") },
                             journalURL: { _ in self.support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in self.support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in self.support.appendingPathComponent("drafts") }, scopeDefaults: defaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == Self.notes.count && model.project("Projects/Deal") != nil }
        return model
    }

    func testAllAndHomeHoldNotesWithNoFolderAndNoInboxRowExists() async throws {
        let model = try await makeModel()
        model.selectScope(.all)
        let all = Set(model.scopedSheets.map(\.path))
        XCTAssertTrue(all.isSuperset(of: ["loose.md", "Inbox/memo.md", "Inbox/Trips/lisbon.md"]), "\(all)")
        XCTAssertTrue(Set(model.homeRecentSheets.map(\.path)).isSuperset(of: ["loose.md", "Inbox/memo.md"]))

        // All Notes' folder filter (2026-11-20): the folders he made, the Inbox folder's own folder
        // at the top, no Inbox.
        XCTAssertEqual(model.folderFilterItems.map(\.path), ["Archive", "Personal", "Inbox/Trips", "Work"])
        XCTAssertEqual(model.folderFilterItems.map(\.name), ["Archive", "Personal", "Trips", "Work"])
        XCTAssertFalse(model.allFolders.contains { GroupID.isNoFolder($0.path) })
        model.selectScope(.folder("Inbox/Trips"))
        XCTAssertEqual(model.scopedSheets.map(\.path), ["Inbox/Trips/lisbon.md"])
        XCTAssertEqual(model.scopeTitle, "Trips")

        // Nothing on a card, a row or a project item names the Inbox.
        let memo = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Inbox/memo.md" })
        let loose = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "loose.md" })
        for sheet in [memo, loose] {
            XCTAssertNil(NoteRowText.folderLine(sheet, context: .allNotes))
            XCTAssertEqual(ProjectItems.folderName(sheet.group), "")
        }
        XCTAssertEqual(GroupID.displayPath("Inbox/Trips"), "Trips")
        XCTAssertEqual(GroupID.displayPath("Work/Clients"), "Work › Clients")
        XCTAssertEqual(GroupID.displayName(""), "No Folder")
        XCTAssertEqual(model.voiceDestinationName(.newNote("Inbox")), "New Note")
        XCTAssertFalse(model.voiceDestinations.map(\.label).contains { $0.contains("Unfiled") || $0.contains("Inbox") })
        XCTAssertEqual(model.markupDestinationName(.folder("")), "No Folder")
    }

    func testMoveToNoFolderPutsANoteAtTheRootAndNothingElseMoves() async throws {
        let model = try await makeModel()
        XCTAssertEqual(model.moveTargets.map(\.path), ["Archive", "Personal", "Inbox/Trips", "Work"], "no Inbox target")
        XCTAssertFalse(model.canMoveNote(path: "Inbox/memo.md", toFolder: GroupID.inbox), "already has no folder")
        XCTAssertFalse(model.canMoveNote(path: "loose.md", toFolder: GroupID.inbox))
        XCTAssertTrue(model.canMoveNote(path: "Personal/run.md", toFolder: GroupID.inbox))
        let run = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "Personal/run.md" })
        model.move(run, to: GroupID.inbox)
        try await until { model.snapshot.sheets.contains { $0.path == "run.md" } }
        for path in ["Inbox/memo.md", "Inbox/Trips/lisbon.md", "loose.md"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent(path).path), "\(path) stays where it is")
        }
    }

    func testNewNotesAreMadeWhereTheyWereAndASavedInboxScopeFallsBackToAll() async throws {
        let model = try await makeModel(scope: .folder("Inbox"))
        XCTAssertEqual(model.scope, .all, "the Inbox folder is no longer a place")
        XCTAssertEqual(model.homeNewNoteGroup, GroupID.inbox, "Home's New Note: the root, as before")
        XCTAssertEqual(model.projectNoteFolder, "Inbox", "a project's new notes: the Inbox folder, as before")
        XCTAssertEqual(model.scopeFileFolders, ["", "Inbox"], "All lists the PDFs and books that have no folder")

        // A scope saved by an earlier build (`.inbox`) decodes as nothing: All.
        let suite = "ec-no-inbox-old-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data(#"{"inbox":{}}"#.utf8), forKey: NoteScope.defaultsKey)
        XCTAssertEqual(NoteScope.load(defaults), .all)
    }

    /// The Mac sidebar and the iPhone drawer with All Notes selected, light and dark.
    func testSidebarSnapshots() async throws {
        let model = try await makeModel()
        model.selectScope(.all)
        for (phone, size) in [(false, NSSize(width: 260, height: 620)), (true, NSSize(width: 402, height: 700))] {
            for dark in [false, true] {
                let view = SidebarView(phone: phone).environment(model).environment(\.phoneLayout, phone)
                    .frame(width: size.width, height: size.height)
                let url = try EditorSnapshotTests.write(XCTUnwrap(Self.render(view, size: size, dark: dark)),
                                                        name: "no-inbox-sidebar-\(phone ? "phone" : "mac")-\(dark ? "dark" : "light")")
                print("snapshot: \(url.path)")
            }
        }
    }

    static func render<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentView = host
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }
}
