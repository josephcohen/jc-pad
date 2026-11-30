import PencilKit
import SwiftUI
import UIKit
import XCTest
@testable import EC_Pad

/// Mark Up on the live editor (2026-11-11): the note's own text view, read-only under a Pencil
/// canvas that covers its whole scrollable content; ink saved to its note as it is drawn and
/// kept on its paragraphs through Done, marking up again and the iPhone Duo folding; a long note
/// scrolling with the canvas on. Real text views and PencilKit canvases in the host app; temp
/// libraries only.
@MainActor
final class PhoneMarkupOverlayTests: XCTestCase {
    private func settle(_ seconds: Double = 0.3) async throws { try await Task.sleep(for: .seconds(seconds)) }

    private func fileState(_ model: AppModel) throws -> (Date, String) {
        let url = try XCTUnwrap(model.libraryURL).appendingPathComponent("note.md")
        let date = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        return (date, try String(contentsOf: url, encoding: .utf8))
    }

    private func overlayCanvas(_ model: AppModel) throws -> MarkupOverlayCanvas {
        try XCTUnwrap(model.editor.markupOverlay, "Mark Up is on")
    }

    /// The mode writes nothing and changes nothing: the file, its date, the editor's text,
    /// caret and place on screen are as they were, and the editor is editable again after.
    func testMarkingUpLeavesTheNoteAndTheEditorAsTheyWere() async throws {
        let note = PhoneNotes.long()
        let editor = try await PhoneEditorHarness.withModel(note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let file = try fileState(model)
        editor.placeCaret((note as NSString).length / 2)
        editor.view.becomeFirstResponder()
        try await settle(0.6)
        XCTAssertTrue(editor.view.isFirstResponder)
        let offset = editor.view.contentOffset
        let selection = editor.view.selectedRange
        XCTAssertTrue(model.canMarkUpCurrentNote)

        model.markUpCurrentNote()
        editor.settle(0.3)
        XCTAssertTrue(model.isMarkingUp)
        let overlay = try overlayCanvas(model)
        XCTAssertFalse(editor.view.isFirstResponder, "the keyboard went")
        XCTAssertFalse(editor.view.isEditable)
        XCTAssertFalse(editor.view.isSelectable, "no caret or selection handles")
        XCTAssertFalse(model.canMarkUpCurrentNote)
        XCTAssertTrue(overlay.canvas.superview === editor.view, "inside the editor's scroll content")
        XCTAssertEqual(overlay.canvas.frame, editor.view.bounds, "over the whole viewport, margins included")
        XCTAssertEqual(overlay.canvas.contentOffset, editor.view.contentOffset)
        XCTAssertGreaterThanOrEqual(overlay.canvas.contentSize.height, editor.view.contentSize.height, "the whole note, below the last line too")
        XCTAssertEqual(editor.view.contentOffset.y, offset.y, accuracy: 1, "the text didn't move")
        XCTAssertEqual(model.editor.text, note)

        // Scrolling: the canvas stays over the viewport and shows the same content.
        editor.view.contentOffset.y += 600
        editor.settle()
        XCTAssertEqual(overlay.canvas.frame, editor.view.bounds)
        XCTAssertEqual(overlay.canvas.contentOffset, editor.view.contentOffset)
        // Above the content (a bar over the text, a bounce): the canvas keeps the same offset.
        editor.view.contentInset.top = 60
        editor.view.contentOffset.y = -60
        editor.settle(0.3)
        XCTAssertEqual(overlay.canvas.contentOffset.y, -60, "not pulled back to its top")
        editor.view.contentInset.top = 0
        editor.view.contentOffset = offset
        editor.settle()

        model.doneMarkUp()   // no marks: nothing is kept
        editor.settle(0.3)
        XCTAssertFalse(model.isMarkingUp)
        XCTAssertNil(overlay.canvas.superview)
        XCTAssertTrue(editor.view.isEditable, "editable again")
        XCTAssertTrue(editor.view.isSelectable)
        XCTAssertEqual(editor.view.selectedRange, selection, "the caret where it was")
        XCTAssertEqual(editor.view.contentOffset.y, offset.y, accuracy: 1, "the same place")
        let after = try fileState(model)
        XCTAssertEqual(after.0, file.0, "the file's date")
        XCTAssertEqual(after.1, file.1, "the file")
        let markupRoot = MarkupStore.root(in: try XCTUnwrap(model.libraryURL))
        XCTAssertTrue(((try? FileManager.default.contentsOfDirectory(atPath: markupRoot.path)) ?? []).isEmpty, "no markup kept")
        // Edit works again.
        model.editor.beginEditing()
        try await settle(0.3)
        XCTAssertTrue(editor.view.isFirstResponder)
    }

    /// The marks are the note's: saved after a pause in drawing without leaving the mode (no
    /// Save step), back where they were written when the note is marked up again, listed as the
    /// note's markup and not in the inbox, their highlights read at Done; the note itself is
    /// untouched. Claude's pictures come from the saved ink.
    func testMarksSaveAsTheyAreDrawnAndReopenOnTheirNote() async throws {
        let note = PhoneNotes.long()
        let editor = try await PhoneEditorHarness.withModel(note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let store = MarkupStore.root(in: try XCTUnwrap(model.libraryURL))
        XCTAssertFalse(model.openNoteHasMarkup)
        model.markUpCurrentNote()
        editor.settle(0.3)
        let overlay = try overlayCanvas(model)
        let layout = try XCTUnwrap(overlay.layout)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: layout))
        editor.settle()
        XCTAssertGreaterThanOrEqual(overlay.groups.count, 3)
        XCTAssertEqual(model.markup.overlay?.hasInk, true)
        XCTAssertTrue(model.markup.hasPendingAutosave, "waiting for the pause")
        let shown = overlay.canvas.drawing.bounds
        let groups = overlay.groups
        let id = try XCTUnwrap(model.markup.overlay?.package.id)
        XCTAssertNil(MarkupStore.load(id: id, in: store), "not before the pause")

        try await settle(1)
        XCTAssertTrue(model.isMarkingUp, "still marking up")
        XCTAssertFalse(model.markup.hasPendingAutosave)
        let autosaved = try XCTUnwrap(MarkupStore.load(id: id, in: store), "saved with no Save step")
        XCTAssertEqual(autosaved.overlay?.groups, groups)
        XCTAssertEqual(autosaved.notePath, "note.md")
        XCTAssertNotNil(autosaved.modified)
        XCTAssertEqual(model.markup.noteMarkup(for: "note.md")?.id, id)
        XCTAssertTrue(model.markup.inboxPackages.isEmpty, "the note's, not an inbox copy")
        XCTAssertFalse(model.highlights.items.contains { $0.packageID == id }, "highlights wait for Done")

        model.doneMarkUp()
        XCTAssertFalse(model.isMarkingUp)
        XCTAssertFalse(model.markup.showInbox, "nothing to choose on leaving")
        XCTAssertTrue(model.openNoteHasMarkup, "the note says it has marks")
        await model.highlights.waitForWrites()
        let highlight = try XCTUnwrap(model.highlights.items.first { $0.packageID == id }, "the highlighter stroke")
        XCTAssertEqual(highlight.notePath, "note.md")
        XCTAssertNotNil(highlight.paragraphID)
        XCTAssertTrue(note.contains(highlight.quote), "“\(highlight.quote)” is the note's words")
        XCTAssertEqual(try fileState(model).1, note, "the note itself is unchanged")
        let done = try XCTUnwrap(MarkupStore.load(id: id, in: store))

        model.markUpCurrentNote()
        editor.settle(0.3)
        let reopened = try overlayCanvas(model)
        XCTAssertEqual(model.markup.overlay?.package.id, id, "the same markup")
        XCTAssertEqual(reopened.groups, groups, "the ink is back")
        XCTAssertEqual(reopened.canvas.drawing.bounds.minX, shown.minX, accuracy: 1)
        XCTAssertEqual(reopened.canvas.drawing.bounds.minY, shown.minY, accuracy: 1, "where it was written")
        XCTAssertEqual(model.markup.overlay?.hasInk, true, "Revise with Claude is ready")

        // Revise with Claude's pictures, made from the same ink.
        let pictures = try await model.markup.overlayPictures(done)
        XCTAssertFalse(pictures.isEmpty)
        let first = try XCTUnwrap(UIImage(data: pictures[0]))
        XCTAssertEqual(max(first.size.width * first.scale, first.size.height * first.scale), 1600)
        attach(pictures[0], name: "overlay-claude-page-1")

        model.doneMarkUp()   // unchanged: nothing written
        XCTAssertFalse(model.isMarkingUp)
        XCTAssertEqual(MarkupStore.load(id: id, in: store), done)
        XCTAssertEqual(MarkupStore.all(in: store).count, 1, "one markup for the note")
    }

    /// Each note keeps its own marks: another note starts clean and gets its own markup; leaving
    /// a note while marking up (another note opens) saves its marks first, even mid-pause; the
    /// first note's marks are still its own.
    func testEachNoteKeepsItsOwnMarks() async throws {
        let note = PhoneNotes.long()
        let editor = try await PhoneEditorHarness.withModel(note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let library = try XCTUnwrap(model.libraryURL)
        let other = "# Second note\n\nA different paragraph, written on its own.\n"
        try Data(other.utf8).write(to: library.appendingPathComponent("second.md"))
        await model.refresh()

        model.markUpCurrentNote()
        editor.settle(0.3)
        var overlay = try overlayCanvas(model)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: try XCTUnwrap(overlay.layout)))
        editor.settle()
        let firstGroups = overlay.groups
        XCTAssertTrue(model.markup.hasPendingAutosave)
        model.selectedSheet = "second.md"   // another note opens mid-pause: the marks are saved first
        for _ in 0..<200 where model.editor.text != other { try await settle(0.01) }
        editor.settle(0.3)
        XCTAssertFalse(model.isMarkingUp)
        XCTAssertEqual(model.markup.noteMarkup(for: "note.md")?.overlay?.groups, firstGroups)
        XCTAssertFalse(model.openNoteHasMarkup, "the second note has none")

        model.markUpCurrentNote()
        editor.settle(0.3)
        overlay = try overlayCanvas(model)
        XCTAssertTrue(overlay.groups.isEmpty, "a clean page")
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: try XCTUnwrap(overlay.layout)))
        editor.settle()
        model.doneMarkUp()
        let second = try XCTUnwrap(model.markup.noteMarkup(for: "second.md"))
        let first = try XCTUnwrap(model.markup.noteMarkup(for: "note.md"))
        XCTAssertNotEqual(second.id, first.id)
        XCTAssertEqual(first.overlay?.groups, firstGroups, "untouched by the second note's marks")

        model.selectedSheet = "note.md"
        for _ in 0..<200 where model.editor.text != note { try await settle(0.01) }
        editor.settle(0.3)
        XCTAssertTrue(model.openNoteHasMarkup)
        model.markUpCurrentNote()
        editor.settle(0.3)
        XCTAssertEqual(try overlayCanvas(model).groups, firstGroups, "its own marks back")
        model.doneMarkUp()
    }

    /// Erasing every mark removes the note's markup (after the pause, and at Done); Delete
    /// Markup asks first, then removes it and leaves the mode; the note's text is never touched.
    func testErasingEveryMarkOrDeleteMarkupRemovesIt() async throws {
        let note = PhoneNotes.long()
        let editor = try await PhoneEditorHarness.withModel(note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let store = MarkupStore.root(in: try XCTUnwrap(model.libraryURL))
        model.markUpCurrentNote()
        editor.settle(0.3)
        let overlay = try overlayCanvas(model)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: try XCTUnwrap(overlay.layout)))
        try await settle(1)
        let id = try XCTUnwrap(model.markup.overlay?.package.id)
        XCTAssertNotNil(MarkupStore.load(id: id, in: store))

        overlay.replaceInk(PKDrawing())   // the eraser over everything
        try await settle(1)
        XCTAssertNil(MarkupStore.load(id: id, in: store), "no marks: no markup")
        XCTAssertEqual(model.markup.overlay?.hasInk, false)
        model.doneMarkUp()
        XCTAssertFalse(model.openNoteHasMarkup)
        XCTAssertTrue(MarkupStore.all(in: store).isEmpty)

        model.markUpCurrentNote()
        editor.settle(0.3)
        let again = try overlayCanvas(model)
        again.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: again.paragraphs, layout: try XCTUnwrap(again.layout)))
        editor.settle()
        model.doneMarkUp()
        XCTAssertTrue(model.openNoteHasMarkup)
        model.markUpCurrentNote()
        editor.settle(0.3)
        model.markup.overlay?.confirmsDelete = true   // Delete Markup in “…”: it asks
        XCTAssertTrue(model.isMarkingUp, "asking changes nothing")
        model.deleteMarkUp()
        XCTAssertFalse(model.isMarkingUp)
        XCTAssertFalse(model.openNoteHasMarkup)
        XCTAssertTrue(MarkupStore.all(in: store).isEmpty, "gone from disk")
        XCTAssertEqual(try fileState(model).1, note)
    }

    /// The iPhone Duo folding and unfolding while marking up (the real shell swap: a new text
    /// view each time): the canvas moves to the new view, the ring stays round its word, margin
    /// ink stays beside its edge, and folding back returns everything where it was written.
    func testInkStaysOnItsWordsWhenTheDuoFoldsAndUnfolds() async throws {
        let note = PhoneNotes.long()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-overlay-fold-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(note.utf8).write(to: root.appendingPathComponent("note.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let host = UIHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard))
        func display(_ size: CGSize, _ sizeClass: UIUserInterfaceSizeClass) {
            window.frame = CGRect(origin: .zero, size: size)
            host.traitOverrides.horizontalSizeClass = sizeClass
            host.traitOverrides.verticalSizeClass = .regular
        }
        display(PhoneFoldEditorTests.outer, .compact)
        window.rootViewController = host
        window.makeKeyAndVisible()
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.editor.text != note { try await settle(0.01) }
        model.phoneShowDetail()
        try await settle(1)
        let phoneView = try XCTUnwrap(model.editor.textView)
        XCTAssertNotNil(phoneView.window)

        let columnsBefore = model.columnVisibility
        model.markUpCurrentNote()
        try await settle(0.5)
        let overlay = try overlayCanvas(model)
        let layout = try XCTUnwrap(overlay.layout)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: layout))
        try await settle(0.6)
        XCTAssertTrue(overlay.canvas.superview === phoneView)
        try attach(window, name: "overlay-duo-outer")

        /// The ring's word, the bracket's distance from the trailing edge, in column space.
        func measure() throws -> (word: Int, edge: CGFloat, ring: CGRect, width: CGFloat) {
            let layout = try XCTUnwrap(overlay.layout)
            let ink = overlay.columnInk
            let ring = ink.strokes.first { $0.ink.inkType == .pen }.map(\.renderBounds) ?? .null
            let bracket = ink.strokes.filter { $0.ink.inkType == .pen }.map(\.renderBounds).first { $0.minX > layout.width } ?? .null
            return (layout.character(nearest: CGPoint(x: ring.midX, y: ring.midY)), bracket.minX - layout.width, ring, layout.width)
        }
        let outer = try measure()

        display(PhoneFoldEditorTests.inner, .regular)
        try await settle(1.2)
        let splitView = try XCTUnwrap(model.editor.textView)
        XCTAssertFalse(splitView === phoneView, "the split made its own view")
        XCTAssertTrue(model.isMarkingUp, "still marking up")
        XCTAssertTrue(overlay.canvas.superview === splitView, "the canvas moved to it")
        XCTAssertFalse(splitView.isEditable)
        let inner = try measure()
        XCTAssertGreaterThan(inner.width, outer.width + 50, "the inner display's wider column (\(outer.width) → \(inner.width))")
        // The note alone at full width: no sidebar or list over it or beside it.
        let split = try XCTUnwrap(Self.find(UISplitViewController.self, in: host))
        XCTAssertFalse(split.isCollapsed)
        XCTAssertEqual(split.displayMode, .secondaryOnly, "sidebar and list are away")
        XCTAssertEqual(model.columnVisibility, .detailOnly)
        let usable = window.bounds.width - window.safeAreaInsets.left - window.safeAreaInsets.right
        XCTAssertGreaterThanOrEqual(overlay.canvas.frame.width, usable - 1, "the canvas spans the window (\(overlay.canvas.frame.width) of \(usable))")
        XCTAssertEqual(splitView.convert(splitView.bounds, to: window).minX, window.safeAreaInsets.left, accuracy: 1)
        XCTAssertEqual(split.displayModeButtonVisibility, .never, "no sidebar button of the split's own")
        // Neither the system's sidebar button nor a swipe's write brings the columns back.
        model.columnVisibility = .all
        model.toggleSidebar()
        try await settle(0.5)
        XCTAssertEqual(split.displayMode, .secondaryOnly)
        XCTAssertLessThan(abs(inner.word - outer.word), 4, "the ring is round the same word (\(outer.word) → \(inner.word))")
        XCTAssertEqual(inner.edge, outer.edge, accuracy: 0.5, "margin ink keeps its distance from the edge")
        // What is on screen is the placed ink (content space = column space + the insets).
        let shown = overlay.canvas.drawing.bounds
        let column = overlay.columnInk.bounds
        XCTAssertEqual(shown.minX - column.minX, splitView.textContainerInset.left, accuracy: 0.5)
        try attach(window, name: "overlay-duo-inner")

        display(PhoneFoldEditorTests.outer, .compact)
        try await settle(1.2)
        let phoneAgain = try XCTUnwrap(model.editor.textView)
        XCTAssertTrue(overlay.canvas.superview === phoneAgain)
        let back = try measure()
        XCTAssertEqual(back.ring.minX, outer.ring.minX, accuracy: 0.5, "folded back: where it was written")
        XCTAssertEqual(back.ring.minY, outer.ring.minY, accuracy: 0.5)

        // Unfolded again and ended there: the columns come back exactly as they were.
        display(PhoneFoldEditorTests.inner, .regular)
        try await settle(1.2)
        model.deleteMarkUp()
        try await settle(0.8)
        XCTAssertFalse(model.isMarkingUp)
        XCTAssertEqual(model.columnVisibility, columnsBefore, "the columns as they were")
        if columnsBefore == .all {
            XCTAssertNotEqual(try XCTUnwrap(Self.find(UISplitViewController.self, in: host)).displayMode, .secondaryOnly)
        }
        XCTAssertTrue(try XCTUnwrap(model.editor.textView).isEditable)
    }

    /// The owner's report (2026-11-16, iPhone Duo): “mark up not being saved”. Ink drawn in Mark
    /// Up is the note's without anything named Save or Done: drawn on the outer display and
    /// unfolded mid-pause (the shell swap, a new text view), drawn on the inner display and
    /// folded mid-pause, drawn again and the app leaving mid-pause (the scene going inactive on its
    /// way to the background: `flushSave`); then the app
    /// is gone (no Done) and a fresh launch on the same library opens Mark Up on that note with
    /// every mark where it was.
    func testDuoInkIsKeptThroughFoldsTheBackgroundAndARelaunchWithoutSaving() async throws {
        let note = PhoneNotes.long()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-overlay-keep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(note.utf8).write(to: root.appendingPathComponent("note.md"))
        let store = MarkupStore.root(in: root)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // Its launches remember the note they opened: the next test starts as it would have.
        let lastSheet = UserDefaults.standard.object(forKey: "ecpad.lastSheet")
        defer { UserDefaults.standard.set(lastSheet, forKey: "ecpad.lastSheet") }

        /// A launch: a new model and shell on the library, the Duo folded, the note on screen.
        func launch() async throws -> (AppModel, UIWindow, @MainActor (CGSize, UIUserInterfaceSizeClass) -> Void) {
            let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
            addTeardownBlock { @MainActor in model.libraryAI.cancel() }
            let window = UIWindow(windowScene: scene)
            let host = UIHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard))
            let display: @MainActor (CGSize, UIUserInterfaceSizeClass) -> Void = { size, sizeClass in
                window.frame = CGRect(origin: .zero, size: size)
                host.traitOverrides.horizontalSizeClass = sizeClass
                host.traitOverrides.verticalSizeClass = .regular
            }
            display(PhoneFoldEditorTests.outer, .compact)
            window.rootViewController = host
            window.makeKeyAndVisible()
            await model.openLibrary(root, persist: false)
            for _ in 0..<300 where model.editor.text != note { try await settle(0.01) }
            model.phoneShowDetail()
            try await settle(1)
            return (model, window, display)
        }
        /// The ink stored for the note now (no waiting for anything).
        func stored() -> [MarkupInkGroup]? {
            MarkupStore.noteMarkups(MarkupStore.all(in: store))["note.md"]?.overlay?.groups
        }
        /// More ink, on the `n`th paragraph from the end.
        func draw(_ overlay: MarkupOverlayCanvas, fromEnd n: Int) throws {
            let layout = try XCTUnwrap(overlay.layout)
            let paragraph = overlay.paragraphs[overlay.paragraphs.count - 1 - n]
            let added = MarkupInkAnchoring.sampleInk(paragraphs: [paragraph], layout: layout)
            overlay.replaceInk(PKDrawing(strokes: overlay.columnInk.strokes + added.strokes))
        }

        let (first, window, display) = try await launch()
        first.markUpCurrentNote()
        try await settle(0.5)
        let overlay = try overlayCanvas(first)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: try XCTUnwrap(overlay.layout)))
        XCTAssertTrue(first.markup.hasPendingAutosave, "mid-pause")

        // Unfolded mid-pause: the shell swaps; the marks are saved anyway.
        display(PhoneFoldEditorTests.inner, .regular)
        try await settle(1.2)
        XCTAssertTrue(first.isMarkingUp, "still marking up")
        XCTAssertTrue(overlay.canvas.window === window && overlay.canvas.superview is EditorTextView, "on the inner display's note")
        XCTAssertEqual(stored(), overlay.groups, "saved after unfolding, nothing tapped")

        // Drawn on the inner display, folded mid-pause.
        try draw(overlay, fromEnd: 0)
        let unfoldedInk = overlay.groups
        XCTAssertTrue(first.markup.hasPendingAutosave)
        display(PhoneFoldEditorTests.outer, .compact)
        try await settle(1.2)
        XCTAssertTrue(first.isMarkingUp)
        XCTAssertTrue(overlay.canvas.window === window && overlay.canvas.superview is EditorTextView, "on the outer display's note")
        XCTAssertEqual(stored(), unfoldedInk, "saved after folding, nothing tapped")

        // Drawn again, and the app leaves before the pause ends.
        try draw(overlay, fromEnd: 2)
        let lastInk = overlay.groups
        XCTAssertNotEqual(lastInk, unfoldedInk)
        XCTAssertTrue(first.markup.hasPendingAutosave)
        first.flushSave()   // the scene going inactive on its way to the background (`ECPadApp`)
        XCTAssertEqual(stored(), lastInk, "saved as the app left, before the pause ended")
        XCTAssertFalse(first.markup.hasPendingAutosave)

        // The app is gone (never Done); a fresh launch opens Mark Up on the note with its ink.
        window.isHidden = true
        let (second, again, _) = try await launch()
        second.markUpCurrentNote()
        try await settle(0.5)
        let reopened = try overlayCanvas(second)
        XCTAssertEqual(reopened.groups, lastInk, "every mark back after the relaunch")
        XCTAssertEqual(second.markup.overlay?.hasInk, true)
        await second.markup.waitForReload()
        XCTAssertEqual(MarkupStore.all(in: store).count, 1, "one markup for the note")
        try attach(again, name: "overlay-duo-relaunched")
        second.deleteMarkUp()
        // Both shells go (the first one's mode ends, writing nothing): a shell left alive in the
        // test host disturbs the next test's fold.
        first.endMarkUp()
        for shell in [window, again] {
            shell.isHidden = true
            shell.rootViewController = nil
        }
        try await settle(0.5)
    }

    private static func find<T: UIViewController>(_ type: T.Type, in controller: UIViewController) -> T? {
        if let match = controller as? T { return match }
        for child in controller.children { if let match = find(type, in: child) { return match } }
        return controller.presentedViewController.flatMap { find(type, in: $0) }
    }

    /// Marked up again on the Duo's outer display (the real shell, the note pushed): no banner
    /// above the editor any more, and the saved ink is still on its words.
    func testReopenedInkSitsOnItsWords() async throws {
        let note = "# Markup later\n\nWritten by the iPhone smoke test.\n"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-overlay-reopen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(note.utf8).write(to: root.appendingPathComponent("note.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let host = UIHostingController(rootView: ContentView().environment(model).environment(\.theme, .standard))
        window.frame = CGRect(origin: .zero, size: PhoneFoldEditorTests.outer)
        host.traitOverrides.horizontalSizeClass = .compact
        window.rootViewController = host
        window.makeKeyAndVisible()
        await model.openLibrary(root, persist: false)
        for _ in 0..<300 where model.editor.text != note { try await settle(0.01) }
        model.phoneShowDetail()
        try await settle(1)

        /// How far the ring's centre is from the middle of the line it was drawn round (points, content space).
        func offset() throws -> CGFloat {
            let overlay = try overlayCanvas(model)
            let view = try XCTUnwrap(model.editor.textView)
            let layout = try XCTUnwrap(overlay.layout)
            let paragraph = try XCTUnwrap(overlay.paragraphs.first { $0.text.contains("smoke") })
            let line = layout.usedLine(of: paragraph.location + 4)
            let ring = try XCTUnwrap(overlay.canvas.drawing.strokes.first { $0.ink.inkType == .pen }).renderBounds
            return ring.midY - (line.midY + view.textContainerInset.top)
        }
        model.markUpCurrentNote()
        try await settle(0.5)
        let overlay = try overlayCanvas(model)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: try XCTUnwrap(overlay.layout)))
        try await settle(0.3)
        XCTAssertEqual(try offset(), 0, accuracy: 1, "drawn round its words")
        try attach(window, name: "overlay-reopen-1-drawn")
        model.doneMarkUp()
        try await settle(1)
        await model.markup.waitForReload()
        XCTAssertFalse(model.markup.showInbox)
        XCTAssertTrue(model.openNoteHasMarkup)
        model.markUpCurrentNote()
        try await settle(1)
        XCTAssertEqual(try offset(), 0, accuracy: 1, "reopened: still round its words")
        try attach(window, name: "overlay-reopen-2-reopened")
        model.deleteMarkUp()
    }

    /// Save PDF to… and Share from the Mark Up menu (2026-11-11: a debug build crashed with
    /// “simultaneous accesses” to `MarkupController.overlay`, `saveMarkUpPDF` assigning into the
    /// session while `saveMarkUp` read it). Debug builds check exclusivity at run time: a
    /// read of `markup.overlay` inside a write to it traps here.
    func testSavePDFAndShareFromTheMenuSaveTheInkWithoutOverlappingAccess() async throws {
        let editor = try await PhoneEditorHarness.withModel(PhoneNotes.long())
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        model.markUpCurrentNote()
        editor.settle(0.3)
        let overlay = try overlayCanvas(model)
        overlay.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: overlay.paragraphs, layout: try XCTUnwrap(overlay.layout)))
        editor.settle()

        model.saveMarkUpPDF()
        let session = try XCTUnwrap(model.markup.overlay)
        XCTAssertNil(session.error)
        let saving = try XCTUnwrap(session.savingPDF, "the picker gets the saved package")
        XCTAssertTrue(session.isSaved)
        XCTAssertEqual(saving.overlay?.groups, overlay.groups)

        model.shareMarkUp()
        for _ in 0..<500 where model.markup.overlay?.share == nil && model.markup.overlay?.error == nil {
            try await settle(0.02)
        }
        XCTAssertNil(model.markup.overlay?.error)
        XCTAssertNotNil(model.markup.overlay?.share, "one PDF to share")
        XCTAssertEqual(model.markup.overlay?.isPreparing, false)
        model.deleteMarkUp()
    }

    /// A 10,000-word note: scrolling with the canvas on costs about what it costs without it on
    /// the main thread (the canvas is viewport-sized and only moves). Numbers are printed.
    func testALongNoteScrollsWithTheCanvasOn() async throws {
        var note = PhoneNotes.long()
        while note.split(whereSeparator: \.isWhitespace).count < 10_000 { note += "\n\n" + PhoneNotes.long() }
        let words = note.split(whereSeparator: \.isWhitespace).count
        let editor = try await PhoneEditorHarness.withModel(note)
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        editor.view.frame.size = CGSize(width: 440, height: 860)   // an iPhone 17 Pro Max's note
        editor.settle()

        func scrollPass() -> (mean: Double, worst: Double, height: CGFloat) {
            let view = editor.view
            let height = view.contentSize.height
            let steps = 240
            var times: [Double] = []
            for step in 0...steps {
                let start = ContinuousClock.now
                view.contentOffset.y = (height - view.bounds.height) * CGFloat(step) / CGFloat(steps)
                view.layoutIfNeeded()
                CATransaction.flush()
                times.append(Double((ContinuousClock.now - start) / .microseconds(1)) / 1000)
            }
            view.contentOffset.y = 0
            return (times.reduce(0, +) / Double(times.count), times.max() ?? 0, height)
        }
        editor.view.layoutManager.ensureLayout(for: editor.view.textContainer)
        _ = scrollPass()   // warm
        let plain = scrollPass()

        let entering = ContinuousClock.now
        model.markUpCurrentNote()
        let entered = Double((ContinuousClock.now - entering) / .microseconds(1)) / 1000
        editor.settle()
        let overlay = try overlayCanvas(model)
        // Ink all the way down: a ring and a margin mark every few paragraphs.
        let layout = try XCTUnwrap(overlay.layout)
        var strokes: [PKStroke] = []
        for paragraph in overlay.paragraphs.enumerated().filter({ $0.offset % 4 == 0 }).map(\.element) {
            strokes += MarkupInkAnchoring.sampleInk(paragraphs: [paragraph], layout: layout).strokes
        }
        let inking = ContinuousClock.now
        overlay.replaceInk(PKDrawing(strokes: strokes))
        let inked = Double((ContinuousClock.now - inking) / .microseconds(1)) / 1000
        editor.settle()
        _ = scrollPass()
        let marked = scrollPass()

        let saving = ContinuousClock.now
        let saved = try model.saveMarkUp()
        let save = Double((ContinuousClock.now - saving) / .microseconds(1)) / 1000
        let rendering = ContinuousClock.now
        let pictures = try await model.markup.overlayPictures(saved)
        let render = Double((ContinuousClock.now - rendering) / .microseconds(1)) / 1000
        print(String(format: "overlay-perf: %d words, %.0f pt tall, %d groups (%d strokes); scroll step without canvas mean %.2f ms worst %.2f ms, with canvas mean %.2f ms worst %.2f ms; enter %.0f ms, anchor all ink %.0f ms, save %.0f ms, %d pictures %.0f ms",
                     words, plain.height, overlay.groups.count, strokes.count, plain.mean, plain.worst, marked.mean, marked.worst,
                     entered, inked, save, pictures.count, render))
        XCTAssertGreaterThanOrEqual(words, 10_000)
        XCTAssertLessThan(marked.mean, 8.3, "a scroll step stays well inside a 120 Hz frame")
        XCTAssertLessThan(marked.mean, plain.mean + 2, "the canvas adds little")
        model.deleteMarkUp()
    }

    private func attach(_ png: Data, name: String) {
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }

    private func attach(_ window: UIWindow, name: String) throws {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        attach(try XCTUnwrap(image.pngData()), name: name)
    }
}
