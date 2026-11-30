import Foundation
import PencilKit
#if os(iOS)
import UIKit
#endif

/// Mark Up on the live editor (2026-11-11): the app's side. On iPhone and iPad, Mark Up keeps the
/// note on screen as the editor shows it, read-only under a Pencil layer (`MarkupOverlayCanvas`);
/// its ink is kept on a markup package (`MarkupPackage.overlay`) so Claude, Share, Save PDF to…
/// and Highlights work as they did for the PDF copy. The Mac never enters the mode; it reads such
/// a package from its stored text and ink.
///
/// The markup is the note's (2026-11-13): saved as it is drawn (after each pause, with the note's
/// own save and on Done), opened with its ink whenever the note is marked up again, following the
/// note through renames and moves. Done hands its pen marks to Claude (2026-11-17,
/// `MarkupCarryAppModel`). Delete Markup removes it.
extension AppModel {
    /// Mark Up on the live editor is on.
    var isMarkingUp: Bool { markup.overlay != nil }

    /// The open note has a markup with marks on it (its Mark Up button says so).
    var openNoteHasMarkup: Bool {
        guard let path = openSheet?.path, let saved = markup.noteMarkup(for: path) else { return false }
        return saved.overlay?.groups.isEmpty == false
    }

    /// A waiting markup from the inbox: a live-editor markup reopens its note in Mark Up with its
    /// ink; a PDF (an imported document, an older note copy) opens in the annotator.
    func openMarkup(_ package: MarkupPackage) {
        #if os(macOS)
        // A document opens in the Mac's markup sheet once the inbox sheet has gone.
        if package.isDocument, markup.showInbox {
            markup.pendingOpen = package
            markup.showInbox = false
            return
        }
        #endif
        markup.showInbox = false
        guard package.isOverlay else { markup.selected = package; return }
        #if os(iOS)
        reopenMarkUp(package)
        #endif
    }

    /// The inbox's Apply with Claude: a live-editor markup's pictures are drawn now from what it
    /// stored; a scanned or older copy is read as before.
    func applyMarkup(_ package: MarkupPackage) {
        markup.showInbox = false
        guard package.isOverlay else { readMarkup(package); return }
        Task { await reviseStoredMarkUp(package) }
    }

    /// Revise with Claude on a live-editor markup's stored text and ink (the Mac's inbox, or an
    /// older copy in the inbox): its pictures, then the usual review.
    func reviseStoredMarkUp(_ package: MarkupPackage) async {
        do {
            let pictures = try await markup.overlayPictures(package)
            reviseMarkup(try markup.saveOverlay(package, pictures: pictures))
        } catch { report(error, title: "Couldn't Read Markup") }
    }

    /// Before another note opens (or the library closes) while marking up: the marks are saved
    /// to their note, then the mode ends.
    func endMarkUpBeforeLeavingNote() {
        #if os(iOS)
        guard isMarkingUp else { return }
        commitMarkUp()
        endMarkUp()
        #endif
    }

    /// The note's markup drawn read-only over it outside Mark Up (2026-11-17; Eddie: “when i press
    /// done the markups disappear and only show up when i go back into mark up mode”), in the open
    /// note's editor and the one beside it, on every platform (the Mac has no Mark Up mode).
    /// `force`: made again even when its markup is unchanged (the mode ending hands its ink back).
    func showNoteMarkupInk(force: Bool = false) {
        showMarkupInk(in: editor, path: isOpenSheetDownloading ? nil : openSheet?.path, force: force)
        showMarkupInk(in: besideEditor, path: besidePath, force: force)
    }

    private func showMarkupInk(in editor: EditorController, path: String?, force: Bool) {
        #if os(iOS)
        // Mark Up's canvas shows it; the mode hands it back when it ends (`endMarkUp`).
        if editor.markupOverlay != nil, !force { return }
        #endif
        guard let path, let package = markup.noteMarkup(for: path), let overlay = package.overlay,
              !overlay.groups.isEmpty else { return editor.setMarkupInk(nil, source: nil) }
        let source = MarkupInkSource(id: package.id, overlay: overlay, paragraphs: package.paragraphs)
        // Unchanged: left where typing has moved it.
        guard force || editor.markupInkSource != source else { return }
        let paragraphs = MarkupParagraph.numbered(MarginParagraphs.blocks(editor.text, path: path))
        editor.setMarkupInk(HandwritingInk.markup(overlay, stored: package.paragraphs, on: paragraphs), source: source)
    }

    /// The markup list changed: the shown ink follows on the next turn (a rename updates the list
    /// and the open note's path in one turn, in either order).
    func noteMarkupsChanged() {
        guard !noteMarkupInkPending else { return }
        noteMarkupInkPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.noteMarkupInkPending = false
            self.showNoteMarkupInk()
            self.reconcileMarkupHighlights()
        }
    }

    /// The note is saved (the app going inactive or to the background, another note opening)
    /// while marking up: marks still waiting for the pause in drawing are saved now, with their
    /// highlights (the app may not come back to reach Done: killed in the background).
    func flushMarkUp() {
        // A PDF or picture open in the annotator (on the Mac too, 2026-11-18): its marks too.
        markup.flushDocument?()
        #if os(iOS)
        guard isMarkingUp else { return }
        commitMarkUp()
        #endif
    }

    /// Markups whose ink was saved but whose highlights were never read (the app killed before
    /// Done, a markup from another device that was): read now from the stored text and ink, off
    /// the main actor, and recorded as Done records them (replacing; removed ones stay removed;
    /// the same passages make the same ids, so reading again adds nothing). One pass at a time.
    func reconcileMarkupHighlights() {
        guard !markupHighlightsReconciling, !markup.unhighlighted.isEmpty else { return }
        markupHighlightsReconciling = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.markupHighlightsReconciling = false }
            let theme = self.markup.renderTheme
            for package in self.markup.unhighlighted {
                self.markup.triedHighlights(package)
                let folder = self.markup.imageFolder(for: package)
                let found = await Task.detached(priority: .utility) {
                    MarkupOverlayRender.highlights(package, theme: theme, imageFolder: folder)
                }.value
                // Still the ink that was read, and not being marked up now.
                guard self.markup.packages.contains(where: { $0.id == package.id && $0.inkFingerprint == package.inkFingerprint }),
                      self.markup.overlay?.package.id != package.id else { continue }
                self.highlights.record(found, packageID: package.id, replacing: true)
                await self.highlights.waitForWrites()
                do { try self.markup.markHighlighted(package) }
                catch { MarkupController.log.error("markup highlights not stamped: \(error.localizedDescription, privacy: .public)") }
            }
        }
    }
}

#if os(iOS)
extension AppModel {
    /// Set once the first-use Pencil hint has been seen (shared with the PDF annotator).
    static let markupHintSeenKey = "ecpad.markupPencilHintSeen"

    /// Mark Up on the open note: the note's markup with its ink restored on its paragraphs, or
    /// (`saved`) an older copy reopened from the inbox; a new one when the note has none. Nothing
    /// is written on entering: the note keeps its file, date and edit state.
    func beginMarkUp(_ saved: MarkupPackage? = nil) {
        guard isUsable, markup.overlay == nil, let path = openSheet?.path, openSheet?.isTrashed == false,
              !isOpenSheetDownloading, editor.isEditable else { return }
        // Marking up again before Claude's answer lands: that read stops (the next Done sends
        // every mark again).
        markup.cancelCarries(forNote: path)
        flushSave()
        let text = editor.text
        let paragraphs = MarkupParagraph.numbered(MarginParagraphs.blocks(text, path: path))
        let existing = saved.map(markup.latest) ?? markup.storedNoteMarkup(for: path)
        var package = existing ?? .overlay(notePath: path, text: text)
        var groups = package.overlay?.groups ?? []
        // The note changed since it was saved: ink follows its paragraphs by their words.
        if let overlay = package.overlay, package.paragraphs != paragraphs {
            groups = MarkupInkAnchoring.rebase(overlay, from: package.paragraphs, to: paragraphs)
        }
        package.notePath = path
        package.noteText = text
        package.paragraphs = paragraphs
        markup.selected = nil
        let canvas = editor.beginMarkup(paragraphs: paragraphs, groups: groups)
        canvas.onChange = { [weak self] in self?.markUpInkChanged() }
        canvas.onPencil = { [weak self] in self?.markup.overlay?.sawPencil = true }
        canvas.onPickerCoversTop = { [weak self] covers in
            guard let self, self.markup.overlay?.pickerCoversTop != covers else { return }
            self.markup.overlay?.pickerCoversTop = covers
        }
        markup.overlay = MarkupOverlaySession(package: package, isSaved: existing != nil, savedGroups: groups,
                                              highlightedGroups: groups, hasInk: !groups.isEmpty)
        #if DEBUG
        // The Simulator has no Pencil: UI tests launch with `-ecpad.markupTestInk YES`.
        if existing == nil, UserDefaults.standard.bool(forKey: "ecpad.markupTestInk") {
            DispatchQueue.main.async { [weak canvas] in
                guard let canvas, let layout = canvas.layout else { return }
                canvas.replaceInk(MarkupInkAnchoring.sampleInk(paragraphs: paragraphs, layout: layout))
            }
        }
        #endif
    }

    /// Reopens a live-editor markup from the inbox: its note, in Mark Up, with its ink.
    func reopenMarkUp(_ package: MarkupPackage) {
        guard isUsable else { return }
        // A library note or a project's Claude Code note.
        guard liveNote(package.notePath) != nil else {
            errorTitle = "Note Not Found"
            errorMessage = "The note these marks are on was moved to the Trash or deleted."
            return
        }
        endMarkUpBeforeLeavingNote()
        if openSheet?.path != package.notePath { openNote(package.notePath) }
        guard openSheet?.path == package.notePath, !isOpenSheetDownloading else { return }
        if usesPhoneStack { phoneShowDetail() }
        beginMarkUp(package)
    }

    /// A stroke drawn, erased or undone: saved once drawing pauses.
    private func markUpInkChanged() {
        guard let canvas = editor.markupOverlay else { return }
        let hasInk = !canvas.groups.isEmpty
        if markup.overlay?.hasInk != hasInk { markup.overlay?.hasInk = hasInk }
        if hasInk { UserDefaults.standard.set(true, forKey: Self.markupHintSeenKey) }
        markup.scheduleAutosave { [weak self] in self?.autosaveMarkUp() }
    }

    /// The pause in drawing ended: the ink is written to the note's markup if it changed (no
    /// highlights yet: they are read at Done). Erasing every mark removes the markup.
    func autosaveMarkUp() {
        guard let session = markup.overlay, let canvas = editor.markupOverlay,
              canvas.groups != session.savedGroups else { return }
        do {
            if canvas.groups.isEmpty { removeMarkUpFile() }
            else { try writeMarkUp(canvas, reloading: false) }
        } catch { markup.overlay?.error = error.localizedDescription }
    }

    /// Writes the canvas's ink to the session's package (stamped now: it is the note's newest).
    @discardableResult
    private func writeMarkUp(_ canvas: MarkupOverlayCanvas, reloading: Bool) throws -> MarkupPackage {
        guard let session = markup.overlay else { throw CocoaError(.fileNoSuchFile) }
        var package = session.package
        package.state = .waiting
        package.modified = Date()
        package.overlay = MarkupOverlay(width: canvas.columnWidth, margin: canvas.margin, dark: showsDarkAppearance,
                                        tops: canvas.tops(), groups: canvas.groups)
        let saved = try markup.saveOverlay(package, reloading: reloading)
        markup.overlay?.package = saved
        markup.overlay?.isSaved = true
        markup.overlay?.savedGroups = canvas.groups
        return saved
    }

    /// No marks left: the note has no markup (its file goes; highlights read from it stay, as a
    /// copy's always have).
    private func removeMarkUpFile() {
        guard let session = markup.overlay else { return }
        if session.isSaved { discardMarkup(session.package) }
        markup.overlay?.isSaved = false
        markup.overlay?.savedGroups = []
    }

    /// The ink saved to the note's markup and its highlights read from the editor's layout.
    /// Returns the package as saved.
    @discardableResult
    func saveMarkUp() throws -> MarkupPackage {
        markup.cancelAutosave()
        guard markup.overlay != nil, let canvas = editor.markupOverlay else { throw CocoaError(.fileNoSuchFile) }
        let saved = try writeMarkUp(canvas, reloading: true)
        if let layout = canvas.layout {
            let found = OverlayHighlightExtractor.extract(package: saved, ink: canvas.columnInk, layout: layout, created: Date())
            // The ink reopens with the markup: its highlights are what it shows now.
            highlights.record(found, packageID: saved.id, replacing: true)
            // Stamped once they are written (the app may be suspended first: then they are read
            // again from the saved ink on the next launch).
            Task { [weak self] in
                await self?.highlights.waitForWrites()
                try? self?.markup.markHighlighted(saved)
            }
        }
        markup.overlay?.highlightedGroups = canvas.groups
        return saved
    }

    /// Done and leaving the note: what changed since the last save is saved with its highlights;
    /// no marks left removes the markup (and the highlights it had recorded).
    func commitMarkUp() {
        markup.cancelAutosave()
        guard let session = markup.overlay, let canvas = editor.markupOverlay else { return }
        guard !canvas.groups.isEmpty else {
            if !session.highlightedGroups.isEmpty { highlights.record([], packageID: session.package.id, replacing: true) }
            removeMarkUpFile()
            return
        }
        guard canvas.groups != session.savedGroups || canvas.groups != session.highlightedGroups else { return }
        do { try saveMarkUp() }
        catch { report(error, title: "Couldn't Save Markup") }
    }

    /// Done: the marks are already the note's (saved as drawn); the mode ends, and pen marks Claude
    /// has not read go to Claude, who carries them out in the note (`carryOutMarks`).
    func doneMarkUp() {
        let path = markup.overlay?.package.notePath
        commitMarkUp()
        endMarkUp()
        if let path { carryOutMarks(onNote: path) }
    }

    /// Delete Markup (after its confirmation): the note's markup goes, and the mode ends.
    func deleteMarkUp() {
        markup.cancelAutosave()
        guard let session = markup.overlay else { return }
        if session.isSaved { discardMarkup(session.package) }
        endMarkUp()
    }

    /// Save PDF to…: the ink saved without leaving, then the picker.
    func saveMarkUpPDF() {
        do {
            // Saved first: assigning into `markup.overlay` while `saveMarkUp` reads it is an
            // overlapping access.
            let saved = try saveMarkUp()
            markup.overlay?.savingPDF = saved
        } catch { markup.overlay?.error = error.localizedDescription }
    }

    /// Share: the ink saved, then one PDF of the note with it (no labels, as shown on screen).
    func shareMarkUp() {
        guard markup.overlay?.isPreparing == false else { return }
        do {
            let saved = try saveMarkUp()
            guard let item = markup.shareItem(saved) else { return }
            markup.overlay?.isPreparing = true
            Task {
                do {
                    let url = try await Task.detached(priority: .userInitiated) {
                        try await MarkupExport.annotatedPDF(for: item.package, in: item.folder, theme: item.theme,
                                                      imageFolder: item.imageFolder)
                    }.value
                    markup.overlay?.share = url
                } catch { markup.overlay?.error = error.localizedDescription }
                markup.overlay?.isPreparing = false
            }
        } catch { markup.overlay?.error = error.localizedDescription }
    }

    /// The mode ends: the editor is editable again, where it was; changes from elsewhere held
    /// back while marking up are picked up.
    func endMarkUp() {
        markup.cancelAutosave()
        UserDefaults.standard.set(true, forKey: Self.markupHintSeenKey)
        // Its ink stays on the note: handed to the read-only layer, shown as the canvas goes.
        showNoteMarkupInk(force: true)
        editor.endMarkup()
        markup.overlay = nil
        scheduleRefresh()
    }

    /// After a sheet over the mode (Save PDF to…, Share) closes: the canvas takes the Pencil again.
    func markUpSheetClosed() {
        editor.markupOverlay?.refocus()
    }
}
#endif
