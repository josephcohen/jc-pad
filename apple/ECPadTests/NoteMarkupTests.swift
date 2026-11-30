import Foundation
import XCTest

/// A note's markup (2026-11-13): Mark Up's ink is saved to its note as it is drawn and opened
/// with it again. These cover the parts shared by every platform: which package is a note's
/// markup (old Save for Later copies included, newest wins), the inbox, the 30-day cleanup
/// leaving it alone, Revise with Claude keeping it, following the note through renames, moves
/// and Empty Trash, and the save waiting for a pause in drawing. The mode itself is iOS only
/// (`PhoneMarkupOverlayTests`).
@MainActor
final class NoteMarkupTests: XCTestCase {
    private var library: URL!
    private var store: URL { MarkupStore.root(in: library) }
    private let created = Date(timeIntervalSince1970: 1_800_000_000)
    private let text = "# Field Notes\n\nThe first paragraph.\n\nThe second paragraph."

    override func setUp() {
        super.setUp()
        library = FileManager.default.temporaryDirectory.appendingPathComponent("ec-note-markup-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: library)
        super.tearDown()
    }

    /// A live-editor markup on `path` with one ink group (`days` after `created`, saved `saved`
    /// days after it, or never stamped like a build-150 Save for Later copy).
    private func markup(_ id: String, on path: String = "Ideas/field-notes.md", days: Double = 0,
                        saved: Double? = nil, state: MarkupState = .waiting) -> MarkupPackage {
        var package = MarkupPackage.overlay(id: id, notePath: path, text: text, created: created.addingTimeInterval(days * 86_400))
        package.state = state
        package.modified = saved.map { created.addingTimeInterval($0 * 86_400) }
        package.overlay = MarkupOverlay(width: 400, margin: 20, dark: false, tops: [0, 40, 80], groups: [
            MarkupInkGroup(paragraph: package.paragraphs[1].id, index: 1, character: 4, side: .text, x: 30, y: 44,
                           drawing: Data(id.utf8))
        ])
        return package
    }

    // MARK: Which package is the note's markup

    /// Several Save for Later copies on one note (made before markup saved itself, no `modified`):
    /// the newest is the note's markup; on another note, its own. Applied copies, PDF note
    /// copies and documents never are.
    func testTheNewestWaitingMarkupOnANoteIsItsMarkup() {
        let older = markup("aaa-older", days: 1)
        let newer = markup("bbb-newer", days: 3)
        let other = markup("ccc-other", on: "Other.md", days: 2)
        let applied = markup("ddd-applied", days: 9, state: .applied(created))
        var copy = MarkupPackage.make(id: "eee-copy", notePath: "Ideas/field-notes.md", text: text, created: created.addingTimeInterval(20 * 86_400))
        copy.state = .waiting
        let document = MarkupPackage.document(id: "fff-doc", title: "Reading", created: created.addingTimeInterval(30 * 86_400))

        let found = MarkupStore.noteMarkups([older, newer, other, applied, copy, document])
        XCTAssertEqual(found["Ideas/field-notes.md"]?.id, newer.id, "newest wins")
        XCTAssertEqual(found["Other.md"]?.id, other.id)
        XCTAssertEqual(found.count, 2, "only live-editor markups that wait, on a note")
    }

    /// The last save decides, not when it was made: an older copy opened and saved again (its
    /// `modified` stamped) becomes the note's markup. Equal dates fall to the later id.
    func testTheLastSaveDecidesAndTiesAreDeterministic() {
        let reopened = markup("aaa", days: 1, saved: 5)
        let newer = markup("bbb", days: 3)
        XCTAssertEqual(MarkupStore.noteMarkups([newer, reopened])["Ideas/field-notes.md"]?.id, "aaa")
        XCTAssertEqual(MarkupStore.noteMarkups([reopened, newer])["Ideas/field-notes.md"]?.id, "aaa", "order of listing doesn't matter")
        let twinA = markup("twin-a", days: 2), twinB = markup("twin-b", days: 2)
        XCTAssertEqual(MarkupStore.noteMarkups([twinB, twinA])["Ideas/field-notes.md"]?.id, "twin-b")
        XCTAssertEqual(MarkupStore.noteMarkups([twinA, twinB])["Ideas/field-notes.md"]?.id, "twin-b")
    }

    /// iPhone and iPad: a note's markup is opened from its note, so the inbox lists only what is
    /// left (an older copy on the same note stays recoverable there, as do documents and copies
    /// for print). The Mac, with no Mark Up mode, lists every waiting package.
    func testTheInboxLeavesOutEachNotesMarkupOnIOSOnly() {
        let older = markup("aaa-older", days: 1)
        let newer = markup("bbb-newer", days: 3)
        let document = MarkupPackage.document(id: "doc", title: "Reading", created: created)
        let applied = markup("applied", days: 4, state: .applied(created))
        let all = [newer, older, document, applied]
        XCTAssertEqual(MarkupStore.inbox(all, keepsNoteMarkups: false).map(\.id), [older.id, document.id])
        XCTAssertEqual(MarkupStore.inbox(all, keepsNoteMarkups: true).map(\.id), [newer.id, older.id, document.id])
        XCTAssertTrue(MarkupStore.inbox([newer], keepsNoteMarkups: false).isEmpty, "one markup per note: nothing waits")
        #if os(macOS)
        XCTAssertTrue(MarkupController.inboxKeepsNoteMarkups)
        #endif
    }

    // MARK: The file

    /// `modified` is one optional key: written when stamped, absent otherwise, so a build-150
    /// sidecar decodes unchanged and an older build reads the new one (it ignores the key).
    func testModifiedIsAnOptionalKeyAndOldSidecarsStillDecode() throws {
        let stamped = markup("stamped", saved: 2)
        try MarkupStore.write(stamped, in: store, coordinated: false)
        XCTAssertEqual(MarkupStore.load(id: stamped.id, in: store), stamped)
        let json = try String(contentsOf: MarkupStore.folder(id: stamped.id, in: store).appendingPathComponent(MarkupStore.sidecarName),
                              encoding: .utf8)
        XCTAssertTrue(json.contains("\"modified\":\""))

        let legacy = markup("legacy")
        try MarkupStore.write(legacy, in: store, coordinated: false)
        let legacyJSON = try String(contentsOf: MarkupStore.folder(id: legacy.id, in: store).appendingPathComponent(MarkupStore.sidecarName),
                                    encoding: .utf8)
        XCTAssertFalse(legacyJSON.contains("modified"), "nothing new in an unstamped package")
        XCTAssertEqual(MarkupStore.load(id: legacy.id, in: store)?.lastSaved, legacy.created)
    }

    // MARK: Lifecycle

    /// A note's markup waits forever: the cleanup that removes copies applied 30 days ago and
    /// discarded ones leaves it, however old. An overlay an earlier build applied still goes.
    func testTheThirtyDayCleanupLeavesANotesMarkup() throws {
        let kept = markup("kept", days: -400)
        let appliedLongAgo = markup("applied-old", days: -400, state: .applied(created.addingTimeInterval(-31 * 86_400)))
        var copy = MarkupPackage.make(id: "copy-old", notePath: "Ideas/field-notes.md", text: text, created: created)
        copy.state = .applied(created.addingTimeInterval(-31 * 86_400))
        let discarded = markup("discarded", state: .discarded)
        for package in [kept, appliedLongAgo, copy, discarded] { try MarkupStore.write(package, in: store, coordinated: false) }

        try MarkupStore.cleanup(in: store, now: created.addingTimeInterval(400 * 86_400), coordinated: false)
        XCTAssertEqual(MarkupStore.load(id: kept.id, in: store), kept, "the note's markup stays")
        XCTAssertNil(MarkupStore.load(id: appliedLongAgo.id, in: store))
        XCTAssertNil(MarkupStore.load(id: copy.id, in: store))
        XCTAssertNil(MarkupStore.load(id: discarded.id, in: store))
    }

    /// Revise with Claude's review decided on a note's markup: it stays waiting (still the note's
    /// markup, listed, never cleaned up); a copy for print is applied as before.
    func testFinishingAReviewKeepsTheNotesMarkupButAppliesACopy() async throws {
        let model = AppModel(lock: AppLock(enabled: false), preferenceMirror: nil, markupRevisionRequest: { nil })
        let live = markup("live")
        let copy = MarkupPackage.make(id: "copy", notePath: "Ideas/field-notes.md", text: text, created: created)
        try MarkupStore.write(live, in: store, coordinated: false)
        try MarkupStore.write(copy, in: store, coordinated: false)
        model.markup.open(library: library)
        await model.markup.waitForReload()

        for package in [live, copy] {
            let edit = MarkupEdit(paragraph: "¶2", understoodMark: "tighten", original: package.paragraphs[1].text,
                                  revised: "The opening paragraph.", kind: .edit, rationale: "Tighter.")
            model.markup.reviewPackage = package
            model.markup.replaceProposals([edit])
            model.markup.rejected = []
            model.rejectMarkupEdit(edit)
            XCTAssertEqual(model.markup.result, "Applied 0 of 1 changes")
            await model.markup.waitForReload()
        }
        XCTAssertEqual(MarkupStore.load(id: live.id, in: store)?.state, .waiting, "the note's markup stays")
        XCTAssertEqual(model.markup.noteMarkup(for: "Ideas/field-notes.md")?.id, live.id)
        guard case .applied = try XCTUnwrap(MarkupStore.load(id: copy.id, in: store)).state else {
            return XCTFail("a copy for print is applied")
        }
    }

    // MARK: Following the note

    /// Renamed (the first titled save too), moved with its folder, into the Trash and back: the
    /// markup names the new path on disk and in the list, so the note still finds it. A document
    /// and a markup on another note are untouched; Empty Trash removes a trashed note's markup.
    func testTheMarkupFollowsItsNoteAndGoesWithEmptyTrash() async throws {
        let controller = MarkupController()
        let live = markup("live", on: "Ideas/untitled.md")
        let other = markup("other", on: "Elsewhere.md")
        let document = MarkupPackage.document(id: "doc", title: "Reading", created: created)
        for package in [live, other, document] { try MarkupStore.write(package, in: store, coordinated: false) }
        controller.open(library: library)
        await controller.waitForReload()

        controller.remap(from: "Ideas/untitled.md", to: "Ideas/field-notes.md", descendants: false)
        XCTAssertEqual(MarkupStore.load(id: live.id, in: store)?.notePath, "Ideas/field-notes.md")
        XCTAssertEqual(controller.noteMarkup(for: "Ideas/field-notes.md")?.id, live.id)
        XCTAssertNil(controller.noteMarkup(for: "Ideas/untitled.md"))

        controller.remap(from: "Ideas", to: "Archive/Ideas", descendants: true)
        await controller.waitForReload()
        XCTAssertEqual(MarkupStore.load(id: live.id, in: store)?.notePath, "Archive/Ideas/field-notes.md")
        XCTAssertEqual(controller.noteMarkup(for: "Archive/Ideas/field-notes.md")?.overlay, live.overlay, "the ink came along")
        XCTAssertEqual(MarkupStore.load(id: other.id, in: store), other)
        XCTAssertEqual(MarkupStore.load(id: document.id, in: store), document)

        controller.remap(from: "Archive/Ideas/field-notes.md", to: ".trash/field-notes.md", descendants: false)
        controller.remap(from: ".trash/field-notes.md", to: "Archive/Ideas/field-notes.md", descendants: false)
        XCTAssertEqual(MarkupStore.load(id: live.id, in: store)?.notePath, "Archive/Ideas/field-notes.md", "restored with its note")
        controller.remap(from: "Archive/Ideas/field-notes.md", to: ".trash/field-notes.md", descendants: false)
        await controller.waitForReload()

        controller.removeNoteMarkups(for: [".trash/field-notes.md"])
        await controller.waitForReload()
        XCTAssertNil(MarkupStore.load(id: live.id, in: store), "Empty Trash: gone with its note")
        XCTAssertEqual(controller.packages.map(\.id).sorted(), [document.id, other.id].sorted())
    }

    // MARK: Saving as it is drawn

    /// Strokes in quick succession save once, after the pause; a pause cut short (Done, leaving)
    /// cancels the wait.
    func testTheSaveWaitsForAPauseInDrawing() async throws {
        let controller = MarkupController()
        var saves = 0
        for _ in 0..<5 {
            controller.scheduleAutosave { saves += 1 }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(controller.hasPendingAutosave)
        XCTAssertEqual(saves, 0, "still drawing")
        try await Task.sleep(for: MarkupController.autosaveDelay + .milliseconds(400))
        XCTAssertEqual(saves, 1, "one save after the pause")
        XCTAssertFalse(controller.hasPendingAutosave)

        controller.scheduleAutosave { saves += 1 }
        controller.cancelAutosave()
        try await Task.sleep(for: MarkupController.autosaveDelay + .milliseconds(400))
        XCTAssertEqual(saves, 1)
    }

    /// The pause's save writes the ink and stamps it without reading every package again; the
    /// note's markup is what was saved last.
    func testASaveStampsTheMarkupAndListsItInPlace() async throws {
        let loads = LoadCount()
        let controller = MarkupController { root in loads.add(); return MarkupStore.all(in: root) }
        controller.open(library: library)
        await controller.waitForReload()
        let before = loads.value
        var package = markup("drawn")
        package.modified = created.addingTimeInterval(86_400)
        let saved = try controller.saveOverlay(package, reloading: false)
        XCTAssertEqual(loads.value, before, "no reload")
        XCTAssertEqual(MarkupStore.load(id: saved.id, in: store), saved)
        XCTAssertEqual(controller.noteMarkup(for: package.notePath), saved)
        XCTAssertEqual(controller.latest(markup("drawn")), saved, "opened again: as stored now")
    }

    /// A pause's save while the list is being read (the read began before the save): the read
    /// that lands still lists the saved markup, so the note does not lose it until the next
    /// reload (its Mark Up would open a blank page and a second markup would hide the first).
    func testAReadUnderWayWhenTheInkIsSavedNeverDropsIt() async throws {
        let gate = LoadGate()
        let controller = MarkupController { root in
            let listed = MarkupStore.all(in: root)   // read before the save below
            gate.waitIfFirst()
            return listed
        }
        controller.open(library: library)
        try await Task.sleep(for: .milliseconds(100))
        let saved = try controller.saveOverlay(markup("drawn", saved: 1), reloading: false)
        gate.open()
        await controller.waitForReload()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(controller.noteMarkup(for: saved.notePath)?.id, saved.id, "still the note's markup")
        XCTAssertEqual(controller.packages.map(\.id), [saved.id])
    }

    /// Mark Up tapped before the library's first list is read (just after launch): the note's
    /// markup is read from disk, never taken as missing.
    func testBeforeTheFirstListTheNotesMarkupIsReadFromDisk() async throws {
        let older = markup("older", days: 0)
        let newest = markup("newest", days: 1, saved: 2)
        for package in [older, newest, markup("elsewhere", on: "Elsewhere.md")] {
            try MarkupStore.write(package, in: store, coordinated: false)
        }
        let gate = LoadGate()
        let controller = MarkupController { root in
            gate.waitIfFirst()
            return MarkupStore.all(in: root)
        }
        controller.open(library: library)
        XCTAssertFalse(controller.hasLoaded)
        XCTAssertNil(controller.noteMarkup(for: newest.notePath), "not listed yet")
        XCTAssertEqual(controller.storedNoteMarkup(for: newest.notePath)?.id, newest.id, "read from disk")
        gate.open()
        await controller.waitForReload()
        XCTAssertTrue(controller.hasLoaded)
        XCTAssertEqual(controller.storedNoteMarkup(for: newest.notePath)?.id, newest.id, "from the list")
    }
}

/// Holds a controller's first read of the packages until the test opens it (later reads run).
private final class LoadGate: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var calls = 0
    func waitIfFirst() {
        let first = lock.withLock { calls += 1; return calls == 1 }
        if first { _ = semaphore.wait(timeout: .now() + 10) }
    }
    func open() { semaphore.signal() }
}

/// How many times a controller read the packages (its loader runs off the main actor).
private final class LoadCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
