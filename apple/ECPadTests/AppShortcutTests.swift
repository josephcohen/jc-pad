import AppKit
import SwiftUI
import XCTest

/// The menu shortcut table (`AppShortcut`), the Empty Trash alert copy and Undo Move to Trash.
@MainActor
final class AppShortcutTests: XCTestCase {
    func testIPadNoteCardsExposeTheSharedSwipeActions() {
        XCTAssertEqual(NoteCardSwipeAction.actions(.note, edge: .leading).map(\.title), ["Add to Project"])
        XCTAssertEqual(NoteCardSwipeAction.actions(.note, edge: .trailing).map(\.title), ["Delete", "Move", "Pin"])
    }

    private func signature(_ key: KeyEquivalent, _ modifiers: EventModifiers) -> String {
        AppShortcut.display(key, modifiers)
    }

    func testShortcutsAreUniqueAndAvoidSystemShortcuts() {
        let ours = AppShortcut.allCases.map { signature($0.key, $0.modifiers) }
        XCTAssertEqual(Set(ours).count, ours.count, "Two commands share a shortcut: \(ours)")
        let reserved = Dictionary(AppShortcut.reserved.map { (signature($0.key, $0.modifiers), $0.owner) }, uniquingKeysWith: { a, _ in a })
        for shortcut in AppShortcut.allCases {
            XCTAssertNil(reserved[shortcut.display], "\(shortcut.title) (\(shortcut.display)) shadows \(reserved[shortcut.display] ?? "")")
        }
        // The three the HIG audit called out.
        for taken in ["⌘J", "⇧⌘G", "⌘W"] { XCTAssertNotNil(reserved[taken], taken) }
    }

    func testMovedShortcuts() {
        XCTAssertEqual(AppShortcut.todaysJournal.display, "⇧⌘J")
        XCTAssertEqual(AppShortcut.insertGranola.display, "⌃⌘G")
        XCTAssertEqual(AppShortcut.notePanel.display, "⌥⌘I")
        XCTAssertEqual(AppShortcut.liveVersion.display, "⌥⌘L")
        XCTAssertEqual(AppShortcut.liveVersion.menu, .view)
        XCTAssertEqual(AppShortcut.history.display, "⌥⌘Y")
        XCTAssertEqual(AppShortcut.history.menu, .file)
        XCTAssertEqual(AppShortcut.toggleFocus.display, "⇧⌘↩")
        XCTAssertEqual(AppShortcut.goToSidebar.display, "⌥⌘←")
        XCTAssertEqual(AppShortcut.sendToPersonalOS.menu, .file)
        XCTAssertEqual(AppShortcut.addFilesToProject.display, "⌥⌘A")
        XCTAssertEqual(AppShortcut.addFilesToProject.menu, .file)
        XCTAssertEqual(AppShortcut.toggleMasterDoc.display, "⌥⌘D")
        XCTAssertEqual(AppShortcut.toggleMasterDoc.menu, .view)
        XCTAssertTrue(AppShortcut.addFilesToProject.macOnly)
        XCTAssertFalse(AppShortcut.listed(mac: false).contains(.notePanel), "iOS has no note panel toggle")
        XCTAssertEqual(AppShortcut.listed(mac: true).count, AppShortcut.allCases.count)
    }

    func testMarginNotesShortcutAndSetting() throws {
        XCTAssertEqual(AppShortcut.marginNotes.display, "⌃⌘M")
        XCTAssertEqual(AppShortcut.marginNotes.menu, .view)
        XCTAssertFalse(AppShortcut.marginNotes.macOnly, "iPad and the unfolded Duo show the margin column too")
        XCTAssertTrue(AppShortcut.reserved.contains { $0.key == "m" && $0.modifiers == [.command, .option] },
                      "⌥⌘M is Window › Minimize All")
        let suite = "com.eddie.ecpad.tests.margins.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(AppModel.storedMarginsVisible(defaults), "On by default")
        defaults.set(false, forKey: AppModel.marginsVisibleKey)
        XCTAssertFalse(AppModel.storedMarginsVisible(defaults))
        defaults.set(true, forKey: AppModel.marginsVisibleKey)
        XCTAssertTrue(AppModel.storedMarginsVisible(defaults))
        XCTAssertEqual(AppModel.marginsVisibleKey, "ecpad.margins.visible")
    }

    func testTextSizeShortcuts() {
        XCTAssertEqual(AppShortcut.biggerText.display, "⌘+")
        XCTAssertEqual(AppShortcut.smallerText.display, "⌘−")
        XCTAssertEqual(AppShortcut.actualSize.display, "⌘0")
        XCTAssertEqual(AppShortcut.paragraph.display, "⌥⌘0", "Paragraph keeps ⌥⌘0; plain ⌘0 is free")
        for s in [AppShortcut.biggerText, .smallerText, .actualSize] {
            XCTAssertEqual(s.menu, .view)
            XCTAssertFalse(s.macOnly, "iPad keyboards get them too")
        }
    }

    func testInsertTableShortcut() {
        XCTAssertEqual(AppShortcut.insertTable.display, "⌥⌘T")
        XCTAssertEqual(AppShortcut.insertTable.menu, .format)
        XCTAssertFalse(AppShortcut.insertTable.macOnly, "iPad keyboards get Insert Table")
    }

    func testEmptyTrashAlertCopy() {
        XCTAssertEqual(AppCopy.emptyTrashTitle, "Are you sure you want to permanently erase the items in the Trash?")
        XCTAssertEqual(AppCopy.emptyTrashMessage, "You can't undo this action.")
        XCTAssertEqual(AppCopy.emptyTrashConfirm, "Empty Trash")
        XCTAssertNotEqual(AppCopy.genericErrorTitle.lowercased(), "something went wrong")
    }

    func testMoveToTrashUndoRestores() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-trash-undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("# Plan\n\nSynthetic.".utf8).write(to: root.appendingPathComponent("Work/plan.md"))
        let ai = LibraryAIController(requestProvider: { nil }, location: { $0.appendingPathComponent("support/index.json") })
        defer { ai.cancel() }
        let granola = GranolaController(clientProvider: { nil }, ledgerURL: root.appendingPathComponent("support/granola.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
                             connectionURL: { $0.appendingPathComponent("support/connections.json") }, libraryAI: ai)
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "Work/plan.md"
        let sheet = try XCTUnwrap(model.openSheetMeta)
        XCTAssertEqual(sheet.title, "Plan")

        model.moveToTrash(sheet)
        for _ in 0..<200 where !undo.canUndo { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.snapshot.sheets.isEmpty)
        XCTAssertEqual(model.snapshot.trash.count, 1)
        XCTAssertNil(model.openSheet, "Trashing the open note closes it")
        XCTAssertEqual(undo.undoActionName, "Move to Trash")
        XCTAssertEqual(undo.undoMenuItemTitle, "Undo Move to Trash")

        undo.undo()
        for _ in 0..<200 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.snapshot.sheets.map(\.path), ["Work/plan.md"], "Undo puts the note back where it was")
        XCTAssertTrue(model.snapshot.trash.isEmpty)
        XCTAssertEqual(model.openSheet?.path, "Work/plan.md")
    }

    /// Help › EC Pad Keyboard Shortcuts, offscreen: `shortcuts-{light,dark}.png`.
    func testShortcutsWindowSnapshot() throws {
        for dark in [false, true] {
            let host = NSHostingView(rootView: KeyboardShortcutsView().environment(\.theme, .standard).environment(\.solidGlass, true))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            XCTAssertGreaterThan(host.frame.height, 300, "Every shortcut is listed")
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            window.appearance = appearance
            window.contentView = host
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
            window.close()
            _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "shortcuts-\(dark ? "dark" : "light")")
        }
    }
}
