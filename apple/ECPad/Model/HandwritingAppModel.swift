import Foundation

/// Apple Pencil handwriting (2026-11-13): the app's side. The open note's ink is read when it
/// opens (off the main actor; a file still in iCloud is asked for and shows when it arrives),
/// saved after each pause in writing and with each save of the note's text (its anchors' words),
/// follows the note through every rename, move, Trash and restore, and goes with Empty Trash. The
/// Mac shows it and never writes it. Nothing here is ever sent to Claude or written into a note.
extension AppModel {
    /// This device writes handwriting (iPhone and iPad: the Mac only shows it).
    static var writesHandwriting: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    /// The open note's handwriting: none shown while its file is read, then its ink (or an empty
    /// layer the Pencil starts on). A file that can't be read shows nothing and is never written.
    func loadOpenHandwriting() {
        handwriting.loadGeneration &+= 1
        let generation = handwriting.loadGeneration
        editor.setHandwriting(nil, editable: false)
        guard let sheet = openSheet, !isOpenSheetDownloading else { return }
        let path = sheet.path
        let editable = Self.writesHandwriting && !sheet.isTrashed && editor.isEditable
        Task { [weak self] in
            guard let self else { return }
            let read = await self.handwriting.read(path)
            guard self.handwriting.loadGeneration == generation, self.openSheet?.path == path, !self.isOpenSheetDownloading else { return }
            self.showHandwriting(read, path: path, editable: editable)
        }
    }

    private func showHandwriting(_ read: HandwritingRead, path: String, editable: Bool) {
        switch read {
        case .none:
            handwriting.setHasInk(path, false)
            editor.setHandwriting(editable ? HandwritingInk() : nil, editable: editable)
        case .ink(let file):
            handwriting.setHasInk(path, !file.groups.isEmpty)
            editor.setHandwriting(HandwritingInk.thaw(file.groups, text: editor.text), editable: editable)
        case .downloading:
            // Shown when it arrives (`handwritingAfterScan`); nothing is written meanwhile.
            handwriting.setHasInk(path, true)
            editor.setHandwriting(nil, editable: false)
        case .unreadable:
            handwriting.discardPending()
            editor.setHandwriting(nil, editable: false)
        }
    }

    /// The writer changed the open note's ink: saved after the pause.
    func handwritingInkChanged() {
        guard Self.writesHandwriting, let sheet = openSheet, !sheet.isTrashed, let layer = editor.handwriting else { return }
        handwriting.inkChanged(sheet.path, hasInk: layer.hasInk) { [weak self] in self?.flushHandwriting() }
    }

    /// Saves the open note's unsaved ink now (the pause ended, the note is left, the app goes to
    /// the background: `flushSave`).
    func flushHandwriting() {
        guard Self.writesHandwriting, let path = handwriting.dirtyPath else { return }
        guard path == openSheet?.path, let layer = editor.handwriting, layer.editable else { return handwriting.discardPending() }
        handwriting.save(path: path, text: editor.text, width: layer.columnWidth, sources: layer.sources)
        recordHandwritingHighlights(path: path, layer: layer)
    }

    /// Highlighter strokes in the handwriting (its tool picker offers the highlighter) are
    /// highlights like Mark Up's (2026-11-17, Eddie: “i want to make sure that highlights with
    /// apple pencil get saved to the highlights area”): read from the editor's layout when the
    /// ink is saved and recorded as Mark Up's Done records them (replacing: an erased stroke's
    /// passage goes; removed ones stay removed), in the note's own handwriting package. Only
    /// when they changed; ink with no highlighter stroke costs nothing.
    func recordHandwritingHighlights(path: String, layer: HandwritingLayer) {
        let packageID = handwritingHighlightsID(for: path)
        let marked = layer.ink.groups.contains { !HighlightStroke.markers(in: $0.drawing).isEmpty }
        guard marked || handwriting.recordedHighlights[path] != nil
                || highlights.items.contains(where: { $0.packageID == packageID }) else { return }
        var found: [Highlight] = []
        if marked, let layout = layer.layout {
            // Every group at its exact place (a copy: the canvas is left as it is).
            var ink = layer.ink
            ink.place(on: layout)
            let package = MarkupPackage.overlay(id: packageID, notePath: path, text: editor.text)
            found = OverlayHighlightExtractor.extract(package: package, ink: ink.placed, layout: layout, created: Date())
        }
        let ids = found.map(\.id)
        guard handwriting.recordedHighlights[path] != ids else { return }
        handwriting.recordedHighlights[path] = ids
        highlights.record(found, packageID: packageID, replacing: true)
    }

    /// The package a note's handwriting highlights are kept in: the one they are in (it follows
    /// the note through renames), else one named after the note's path.
    func handwritingHighlightsID(for path: String) -> String {
        let prefix = HandwritingStore.highlightsPrefix
        return highlights.items.first { $0.notePath == path && $0.packageID.hasPrefix(prefix) }?.packageID
            ?? prefix + String(HandwritingStore.fileName(for: path).prefix(16))
    }

    /// The open note's text was saved: its ink is saved with the words its anchors are on now
    /// (written only when that changed what the file holds).
    func handwritingNoteSaved(path: String) {
        guard Self.writesHandwriting, openSheet?.path == path, let layer = editor.handwriting, layer.editable,
              layer.hasInk || handwriting.paths.contains(path) else { return }
        handwriting.save(path: path, text: editor.text, width: layer.columnWidth, sources: layer.sources)
    }

    /// A note renamed or moved (a folder: every note known under it), into or out of the Trash
    /// too: its handwriting follows.
    func remapHandwriting(from: String, to: String, descendants: Bool) {
        guard descendants else { return handwriting.remap([(from: from, to: to)]) }
        let prefix = from + "/"
        let known = snapshot.sheets.map(\.path) + snapshot.trash.map(\.path) + Array(snapshot.projectDocuments.keys)
        handwriting.remap(Set(known).filter { $0.hasPrefix(prefix) }.sorted().map { (from: $0, to: to + $0.dropFirst(from.count)) })
    }

    /// After a scan: which notes have ink (for the lists), and the open note's ink again when
    /// another device changed it (or it finished downloading), unless this device's is unsaved.
    func handwritingAfterScan() {
        handwriting.refreshPaths(snapshot.sheets.map(\.path) + snapshot.trash.map(\.path) + Array(snapshot.projectDocuments.keys))
        guard let path = openSheet?.path, !isOpenSheetDownloading, handwriting.dirtyPath != path else { return }
        let generation = handwriting.loadGeneration
        Task { [weak self] in
            guard let self, await self.handwriting.changedElsewhere(path) else { return }
            guard self.handwriting.loadGeneration == generation, self.openSheet?.path == path,
                  self.handwriting.dirtyPath != path else { return }
            HandwritingController.log.notice("handwriting changed on another device; shown again")
            self.loadOpenHandwriting()
        }
    }

    /// The note open beside (Open Beside): its handwriting shown, read-only (the Pencil writes on
    /// the open note; ink on this one moves with its words while it is edited here, and is read
    /// back by its paragraphs' words when it is next opened).
    func loadBesideHandwriting() {
        guard let path = besidePath else { return }
        Task { [weak self] in
            guard let self else { return }
            let read = await self.handwriting.read(path)
            guard self.besidePath == path, case .ink(let file) = read else { return }
            self.besideEditor.setHandwriting(HandwritingInk.thaw(file.groups, text: self.besideEditor.text), editable: false)
        }
    }

    /// Whether the note at `path` has handwriting (a note that reads empty is not empty then).
    func hasHandwriting(_ path: String) -> Bool { handwriting.paths.contains(path) }

    #if os(iOS)
    /// Done while the Pencil's tools show: they go.
    func hideHandwritingTools() { editor.handwriting?.hideTools() }
    #endif
}
