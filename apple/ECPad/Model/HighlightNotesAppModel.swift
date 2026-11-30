import Foundation

/// Highlights saved as Markdown (2026-11-12): every highlight this device persists
/// (`HighlightStore.write`, reported by `HighlightsController` and `BooksController`) is appended
/// to its source's note in `Highlights/`, and a removed one's block is taken out while it is
/// still exactly what was written. The note first, the record second, so a crash between is
/// healed by the exact-block check, never read as the owner deleting the quote.
extension AppModel {
    // MARK: Kept out of Claude's reading

    /// Left out of everything that reads notes as the owner's thinking (`NoteProvenance`): notes
    /// Claude wrote, and highlights notes (other people's words) wherever they are. Text search,
    /// browsing and editing are unchanged; neither kind is marked as Claude's.
    func isExcludedFromAI(_ path: String) -> Bool {
        NoteProvenance.isExcludedFromAI(path, ledger: claudeNotes, highlightNotes: highlightNotes.trackedPaths)
    }

    /// A highlights note (in `Highlights/`, or one the record or a book's state knows elsewhere).
    func isHighlightNote(_ path: String) -> Bool {
        NoteProvenance.isHighlightNote(path, tracked: highlightNotes.trackedPaths)
    }

    /// Every path `isExcludedFromAI` holds now, for consumers that take a set.
    var aiExcludedPaths: Set<String> {
        var paths = claudeWrittenPaths.union(highlightNotes.trackedPaths)
        for sheet in snapshot.sheets where HighlightNotes.isInFolder(sheet.path) { paths.insert(sheet.path) }
        return paths
    }

    /// Books' states changed (their notes are tracked too).
    func bookStatesLoaded() {
        highlightNotes.setBookNotes(Set(books.states.values.compactMap { $0.note?.path }))
    }

    // MARK: Automatic

    /// Every write of a package's highlights on this device. Highlights that only arrived from
    /// another device are never in `added` (they were in the file before this write). Blocks
    /// are taken out only for explicit removals (`highlightTombstones`), never for a passage
    /// that is merely missing: a device holding a stale copy must not delete a saved quote.
    func highlightsWritten(_ writes: [HighlightWrite]) {
        // The projects' Highlights pages, whatever the folder setting (2026-11-12).
        projectHighlightsWritten(writes)
        guard highlightNotes.autoSave else { return }
        let work = HighlightNoteWork(
            additions: writes.flatMap(\.added),
            removals: writes.flatMap { write in
                // Only ids the record holds as written (tombstones stay, so one the cached record
                // doesn't know yet is looked at again on the next write).
                highlightTombstones(write.after).map { HighlightNotes.key(packageID: write.packageID, id: $0) }
                    .filter { key in highlightNotes.record.written[key].map { $0.removed != true } ?? false }
            })
        guard !work.isEmpty else { return }
        runHighlightNotes(work, attempt: 0)
    }

    /// A package's explicit removals: the file's `removed` (Remove Highlight on the Highlights
    /// page, `HighlightStore.remove`) and, for a book, its state's (tapped, undone, joined).
    /// Already-handled ids are skipped by the record.
    func highlightTombstones(_ file: HighlightFile) -> [String] {
        var ids = file.removed
        let prefix = BookStore.highlightPackageID("")
        if file.packageID.hasPrefix(prefix), let state = books.state(String(file.packageID.dropFirst(prefix.count))) {
            ids += state.removed.filter { !ids.contains($0) }
        }
        return ids
    }

    /// Highlights page › “…” › Save All to Highlights Folder: every highlight in the library not
    /// yet recorded, whatever the setting. Idempotent.
    @discardableResult
    func saveAllHighlightsToFolder() -> HighlightNoteOutcome {
        guard isUsable, let library = libraryURL else { return HighlightNoteOutcome() }
        flushSave()
        let all = HighlightStore.all(in: HighlightStore.root(in: library)).flatMap(\.highlights)
        let outcome = runHighlightNotes(HighlightNoteWork(additions: all), attempt: 0)
        highlightNotes.notice = Self.saveAllNotice(outcome)
        return outcome
    }

    static func saveAllNotice(_ outcome: HighlightNoteOutcome) -> String {
        if outcome.written > 0 {
            return "Saved \(outcome.written) highlight\(outcome.written == 1 ? "" : "s") to the Highlights folder."
        }
        if outcome.waiting > 0 { return "Some notes are still downloading from iCloud. JC Pad will try again." }
        if outcome.failed > 0 { return "Some highlights couldn't be saved." }
        return "Every highlight is already in the Highlights folder."
    }

    /// The highlights a project's Highlights page holds (on one of a project's items, any project):
    /// never also written to the Highlights folder.
    func projectHighlightKeys(_ highlights: [Highlight]) -> Set<String> {
        guard !highlights.isEmpty else { return [] }
        var keys = Set<String>()
        for project in snapshot.projects {
            for group in projectHighlightGroups(project.folder, of: highlights) { keys.formUnion(group.highlights.map(HighlightNotes.key)) }
        }
        return keys
    }

    /// One pass: removals, then additions by source (none on a project's items); the record is written last. What has to
    /// wait (the record or a note downloading, the open note busy) runs again later.
    @discardableResult
    func runHighlightNotes(_ work: HighlightNoteWork, attempt: Int) -> HighlightNoteOutcome {
        var outcome = HighlightNoteOutcome()
        let retry = { [weak self] (waiting: HighlightNoteWork) in
            self?.highlightNotes.retry(waiting, attempt: attempt) { work, attempt in self?.runHighlightNotes(work, attempt: attempt) }
        }
        guard let library = libraryURL, store != nil, !isOpeningLibrary else {
            outcome.waiting = work.additions.count + work.removals.count
            retry(work)
            return outcome
        }
        let original: HighlightNoteRecord
        do { original = try HighlightNoteStore.load(in: library) }
        catch {
            HighlightNotesController.log.notice("Highlights folder waits for its record: \(GranolaController.errorKind(error), privacy: .public).")
            outcome.waiting = work.additions.count + work.removals.count
            if (error as? SharedLibraryFileError) == .downloading { retry(work) }
            else { outcome.failed = outcome.waiting; outcome.waiting = 0 }
            return outcome
        }
        var record = original
        var waiting = HighlightNoteWork()
        // A highlight on one of a project's items goes onto that project's Highlights page only
        // (2026-11-13, Eddie: “why are they all separate notes here”); removals still take an
        // untouched block out of a folder note written before.
        let inProjects = projectHighlightKeys(work.additions)
        let additions = work.additions.filter { !inProjects.contains(HighlightNotes.key($0)) }

        for key in work.removals {
            switch removeHighlightBlock(key, record: &record) {
            case .done(let removed): if removed { outcome.removed += 1 }
            case .wait: waiting.removals.append(key); outcome.waiting += 1
            case .failed: outcome.failed += 1
            }
        }

        var order: [String] = []
        var bySource: [String: [Highlight]] = [:]
        for highlight in additions {
            let source = record.sourceKey(for: highlight)
            if bySource[source] == nil { order.append(source) }
            bySource[source, default: []].append(highlight)
        }
        for source in order {
            let highlights = HighlightNotes.ordered(bySource[source] ?? [])
            switch writeHighlights(highlights, source: source, record: &record) {
            case .done(let written, let found): outcome.written += written; outcome.found += found
            case .wait: waiting.additions += highlights; outcome.waiting += highlights.count
            case .failed: outcome.failed += highlights.count
            }
        }

        if record != original {
            do { try HighlightNoteStore.write(record, in: library) }
            catch {
                HighlightNotesController.log.error("Highlights folder record not written: \(GranolaController.errorKind(error), privacy: .public).")
                report(error, title: "Couldn't Save Highlights")
            }
            highlightNotes.set(record)
        }
        if outcome.written + outcome.removed + outcome.waiting + outcome.failed > 0 {
            HighlightNotesController.log.notice("Highlights folder: \(outcome.written, privacy: .public) written, \(outcome.found, privacy: .public) already there, \(outcome.removed, privacy: .public) removed, \(outcome.waiting, privacy: .public) waiting, \(outcome.failed, privacy: .public) failed (try \(attempt + 1, privacy: .public)).")
        }
        if !waiting.isEmpty { retry(waiting) }
        return outcome
    }

    private enum HighlightNoteStep {
        case done(written: Int, found: Int)
        case wait
        case failed
    }

    private enum HighlightRemovalStep {
        case done(removed: Bool)
        case wait
        case failed
    }

    /// Appends one source's highlights to its note (made the first time), skipping what the
    /// record (or a book's `BookState.note`) says was written and what is already there.
    private func writeHighlights(_ highlights: [Highlight], source: String, record: inout HighlightNoteRecord) -> HighlightNoteStep {
        guard let first = highlights.first else { return .done(written: 0, found: 0) }
        let bookID = first.bookID
        var consumed = Set(record.written.keys)
        if let bookID, let exported = books.state(bookID)?.note?.exported {
            consumed.formUnion(exported.map { HighlightNotes.key(packageID: first.packageID, id: $0) })
        }
        let entries = highlights.map { HighlightNoteEntry(key: HighlightNotes.key($0), block: HighlightNotes.block($0)) }
            .filter { !consumed.contains($0.key ?? "") }
        for highlight in highlights { record.packages[highlight.packageID] = source }
        guard !entries.isEmpty else { return .done(written: 0, found: 0) }
        let title = highlightNoteTitle(first, source: source, record: record)
        let author = bookID.flatMap { books.state($0)?.author } ?? ""
        let target = highlightNoteTarget(source: source, title: title, bookID: bookID, record: &record)
        guard case .note(let path, let create) = target else { return .wait }
        do {
            let plan = try writeHighlightEntries(path, create: create, title: title, author: author, entries: entries, consumed: consumed)
            recordWritten(plan, source: source, note: path, title: title, record: &record)
            if let bookID {
                books.recordNote(bookID: bookID, path: path, exported: (plan.written + plan.found).compactMap { $0.key.map(Self.highlightID) })
            }
            return .done(written: plan.written.count, found: plan.found.count)
        } catch let error as HighlightNoteError where error == .noteBusy || error == .noteDownloading {
            return .wait
        } catch {
            HighlightNotesController.log.error("Highlights note not written: \(GranolaController.errorKind(error), privacy: .public).")
            return .failed
        }
    }

    /// The highlight id of a record key (`<package>/<id>`).
    nonisolated static func highlightID(_ key: String) -> String {
        key.split(separator: "/", maxSplits: 1).last.map(String.init) ?? key
    }

    private func recordWritten(_ plan: HighlightNotes.Append, source: String, note: String, title: String,
                               record: inout HighlightNoteRecord) {
        record.sources[source] = HighlightNoteRecord.Source(note: note, title: title)
        for entry in plan.written + plan.found {
            guard let key = entry.key else { continue }
            record.written[key] = HighlightNoteRecord.Entry(source: source, note: note, block: entry.block)
        }
    }

    /// Takes a removed highlight's block out of its note when it is still byte for byte what
    /// was written and no other recorded highlight shares it; an edited block stays. The id
    /// stays consumed either way, so it never comes back.
    private func removeHighlightBlock(_ key: String, record: inout HighlightNoteRecord) -> HighlightRemovalStep {
        guard let store, let entry = record.written[key], entry.removed != true else { return .done(removed: false) }
        let block = Data(entry.block.utf8)
        let shared = record.written.contains { other in
            other.key != key && other.value.removed != true && other.value.note == entry.note && Data(other.value.block.utf8) == block
        }
        var removed = false
        if !shared {
            switch store.notePresence(entry.note) {
            case .downloading: return .wait
            case .absent: break   // the note is gone: nothing to take out
            case .present:
                do {
                    removed = try editHighlightNote(entry.note, undoName: "Remove Highlight") { text in
                        guard let range = HighlightNotes.removal(of: entry.block, in: text) else { return ([], false) }
                        return ([(range: range, replacement: "")], true)
                    }
                } catch let error as HighlightNoteError where error == .noteBusy || error == .noteDownloading {
                    return .wait
                } catch {
                    HighlightNotesController.log.error("Highlight block not removed: \(GranolaController.errorKind(error), privacy: .public).")
                    return .failed
                }
            }
        }
        record.written[key]?.removed = true
        return .done(removed: removed)
    }

    // MARK: Which note

    private enum HighlightNoteTarget {
        case note(String, create: Bool)
        case wait
    }

    /// A source's title for its note's heading and file name: the note's title, the document's
    /// or the book's; the record's once known (the heading never changes under the owner).
    private func highlightNoteTitle(_ highlight: Highlight, source: String, record: HighlightNoteRecord) -> String {
        if let known = record.sources[source]?.title, !known.isEmpty { return known }
        if let bookID = highlight.bookID, let title = books.state(bookID)?.title, !title.isEmpty { return title }
        return highlightTitle(highlight)
    }

    /// The source's note: the record's (followed when it moved elsewhere, a new one when it was
    /// deleted or put in the Trash or a project), else a book's earlier note (at the root
    /// included), else `Highlights/<slug>.md` (`HighlightNotes.place`). Waits while iCloud is
    /// still bringing a candidate down or the scan and the disk disagree.
    private func highlightNoteTarget(source: String, title: String, bookID: String?, record: inout HighlightNoteRecord) -> HighlightNoteTarget {
        guard let store else { return .wait }
        func writable(_ path: String) -> Bool {
            !path.hasPrefix(GroupID.trash + "/") && !path.hasPrefix(ProjectFile.folder + "/") && path.hasSuffix(".md")
        }
        if let known = record.sources[source]?.note, writable(known) {
            switch store.notePresence(known) {
            case .present: return .note(known, create: false)
            case .downloading: return .wait
            case .absent:
                if snapshot.contains(known) { return .wait }   // the scan still lists it
                let relocation = NoteConnections.relocation(of: known, live: Set(snapshot.sheets.map(\.path)),
                                                            trash: Set(snapshot.trash.map(\.path)),
                                                            connected: record.notePaths.subtracting([known]))
                // Followed only to a note that still has its heading: never into an unrelated note of the same name.
                if case .moved(let to) = relocation, writable(to), highlightNoteOccupant(to, title: title) == .sameHeading {
                    record.remap(from: known, to: to, descendants: false)
                    HighlightNotesController.log.notice("Highlights note followed to where it was moved.")
                    return .note(to, create: false)
                }
                let kind = switch relocation { case .moved: "moved, heading changed"; case .trashed: "in the Trash"; case .missing: "missing" }
                HighlightNotesController.log.notice("Highlights note \(kind, privacy: .public): a new one is made.")
            }
        } else if record.sources[source] == nil, let bookID, let legacy = books.state(bookID)?.note?.path,
                  writable(legacy), bookNoteExists(legacy) {
            return .note(legacy, create: false)
        }
        let claimed = Set(record.sources.filter { $0.key != source }.map(\.value.note))
        switch HighlightNotes.place(title: title, claimed: claimed, occupant: { highlightNoteOccupant($0, title: title) }) {
        case .create(let path): return .note(path, create: true)
        case .adopt(let path): return .note(path, create: false)
        case .wait: return .wait
        }
    }

    private func highlightNoteOccupant(_ path: String, title: String) -> HighlightNotes.Occupant {
        guard let store else { return .downloading }
        switch store.notePresence(path) {
        case .absent: return snapshot.contains(path) ? .other : .free
        case .downloading: return .downloading
        case .present:
            do { return HighlightNotes.hasHeading(try store.read(path).content, title: title) ? .sameHeading : .other }
            catch {
                HighlightNotesController.log.notice("Highlights note not read: \(GranolaController.errorKind(error), privacy: .public).")
                return .other
            }
        }
    }

    // MARK: Writing a note

    /// Appends `entries` to the note at `path` (made with its heading and a book's author when
    /// `create`): one coordinated read-modify-write, or one undo step in the editor when it is
    /// open there. Returns what was written and what was already there.
    func writeHighlightEntries(_ path: String, create: Bool, title: String, author: String,
                               entries: [HighlightNoteEntry], consumed: Set<String>) throws -> HighlightNotes.Append {
        guard let store else { throw AnnotateImportError.noLibrary }
        guard create else {
            return try editHighlightNote(path, undoName: "Add Highlights") { text in
                let plan = HighlightNotes.append(to: text, entries: entries, consumed: consumed)
                let end = (text as NSString).length
                return (plan.addition.isEmpty ? [] : [(range: NSRange(location: end, length: 0), replacement: plan.addition)], plan)
            }
        }
        try store.ensureFolder((path as NSString).deletingLastPathComponent)
        var plan = HighlightNotes.Append(addition: "", written: [], found: [])
        var content: String?
        _ = try store.updateFile(path) { current in
            let base = current ?? HighlightNotes.newNote(title: title, author: author)
            plan = HighlightNotes.append(to: base, entries: entries, consumed: consumed)
            guard current == nil || !plan.addition.isEmpty else { return nil }
            content = base + plan.addition
            return content
        }
        if let content { noteWrittenOutsideEditor(path, content: content) }
        return plan
    }

    /// Changes the note at `path` through the app's own note path: in the editor when it is
    /// open and editable (one undo step, saved at once with any unsaved typing), else one
    /// coordinated read-modify-write (own write recorded, history kept, the open note
    /// reloaded). `plan` gets the current text and returns the edits (UTF-16 ranges) and a value.
    func editHighlightNote<T>(_ path: String, undoName: String,
                              _ plan: (String) -> (edits: [(range: NSRange, replacement: String)], value: T)) throws -> T {
        guard let store else { throw AnnotateImportError.noLibrary }
        if openSheet?.path == path {
            if editor.textView != nil, canFormat, editor.isEditable, !isMarkingUp {
                let planned = plan(editor.text)
                guard !planned.edits.isEmpty else { return planned.value }
                guard editor.replaceQuietly(planned.edits, undoName: undoName) else { throw HighlightNoteError.noteBusy }
                flushSave()
                return planned.value
            }
            // Not on screen or not editable now: its unsaved typing is saved first, then the file.
            flushSave()
            guard saveState == .saved else { throw HighlightNoteError.noteBusy }
        }
        if besidePath == path {
            if besideEditor.textView != nil, besideEditor.isEditable {
                let planned = plan(besideEditor.text)
                guard !planned.edits.isEmpty else { return planned.value }
                guard besideEditor.replaceQuietly(planned.edits, undoName: undoName) else { throw HighlightNoteError.noteBusy }
                flushBesideSave()
                return planned.value
            }
            flushBesideSave()
            guard !besideDirty else { throw HighlightNoteError.noteBusy }
        }
        switch store.notePresence(path) {
        case .downloading: throw HighlightNoteError.noteDownloading
        case .absent: throw LibraryError.notFound("Note")
        case .present: break
        }
        var value: T?
        var written: String?
        _ = try store.updateFile(path) { current in
            guard let current else { return nil }
            let planned = plan(current)
            value = planned.value
            guard !planned.edits.isEmpty else { return nil }
            written = NoteOutline.applying(planned.edits, to: current)
            return written
        }
        if let written { noteWrittenOutsideEditor(path, content: written) }
        guard let value else { throw LibraryError.notFound("Note") }
        return value
    }

    // MARK: Moves

    /// A note renamed or moved by this device (`remapConnection`): the record follows, both a
    /// source note and a highlights note.
    func remapHighlightNotes(from: String, to: String, descendants: Bool) {
        guard let library = libraryURL else { return }
        do {
            let original = try HighlightNoteStore.load(in: library)
            var record = original
            record.remap(from: from, to: to, descendants: descendants)
            guard record != original else { return }
            try HighlightNoteStore.write(record, in: library)
            highlightNotes.set(record)
        } catch {
            // Paths it can't follow now are found again on the next write (relocation by name).
            HighlightNotesController.log.error("Highlights folder record not moved: \(GranolaController.errorKind(error), privacy: .public).")
        }
    }

    /// After a scan: a highlights note the record names that left its path outside the app
    /// (Finder, an older build on another device) is found again by its file name and heading,
    /// so it stays kept from Claude and keeps getting its source's highlights. One in the Trash
    /// or gone stays as recorded (a new note is made at the next write). Reads and writes only
    /// when a recorded note is missing from the scan.
    func reconcileHighlightNotes() {
        guard let store, let library = libraryURL else { return }
        let live = Set(snapshot.sheets.map(\.path))
        guard highlightNotes.record.sources.values.contains(where: { !live.contains($0.note) && !$0.note.hasPrefix(GroupID.trash + "/") }) else { return }
        let original: HighlightNoteRecord
        do { original = try HighlightNoteStore.load(in: library) }
        catch {
            HighlightNotesController.log.notice("Highlights folder record not checked: \(GranolaController.errorKind(error), privacy: .public).")
            return
        }
        var record = original
        var followed = 0
        for source in original.sources.values where !live.contains(source.note) && !source.note.hasPrefix(GroupID.trash + "/") {
            guard store.notePresence(source.note) == .absent else { continue }   // downloading, or the scan is behind
            let relocation = NoteConnections.relocation(of: source.note, live: live, trash: Set(snapshot.trash.map(\.path)),
                                                        connected: record.notePaths.subtracting([source.note]))
            guard case .moved(let to) = relocation, highlightNoteOccupant(to, title: source.title) == .sameHeading else { continue }
            record.remap(from: source.note, to: to, descendants: false)
            followed += 1
        }
        guard record != original else { return }
        do {
            try HighlightNoteStore.write(record, in: library)
            highlightNotes.set(record)
            HighlightNotesController.log.notice("Highlights notes followed after a move outside EC Pad: \(followed, privacy: .public).")
        } catch {
            HighlightNotesController.log.error("Highlights folder record not written: \(GranolaController.errorKind(error), privacy: .public).")
        }
    }

    // MARK: Books

    /// The book's note: the record's, else the one “Create Note from Highlights” made before;
    /// nil when neither is a live note.
    func bookNotePath(_ state: BookState) -> String? {
        if let path = highlightNotes.record.sources[HighlightNotes.bookSourceKey(state.bookID)]?.note, bookNoteExists(path) { return path }
        if let path = state.note?.path, bookNoteExists(path) { return path }
        return nil
    }

    /// “Create Note from Highlights” / “Add New Highlights to Note” (the reader's “…”): the
    /// book's one note, in `Highlights/` (or the earlier one, at the root included), gets what is
    /// not in it yet: highlights neither recorded nor in `BookState.note`, typed margin notes
    /// as paragraphs, handwriting as pictures beside it. Both records are updated.
    func writeBookNote(_ state: BookState) throws -> (path: String, added: Int, ids: [String])? {
        guard let library = libraryURL, let store else { throw AnnotateImportError.noLibrary }
        var record = try HighlightNoteStore.load(in: library)
        let packageID = BookStore.highlightPackageID(state.bookID)
        let source = HighlightNotes.bookSourceKey(state.bookID)
        let exported = Set(state.note?.exported ?? [])
        let recorded = record.written.keys.filter { $0.hasPrefix(packageID + "/") }.map(Self.highlightID)
        let done = exported.union(recorded)
        var pendingState = state
        pendingState.note = BookNoteRecord(path: state.note?.path ?? "", exported: Array(done))
        let preview = BookNoteExport.pending(pendingState) { _ in "pending.png" }
        let title = record.sources[source]?.title ?? state.title
        guard case .note(let path, let create) = highlightNoteTarget(source: source, title: title, bookID: state.bookID, record: &record) else {
            throw HighlightNoteError.noteDownloading
        }
        if preview.isEmpty { return create ? nil : (path, 0, Array(done)) }
        if create { try store.ensureFolder((path as NSString).deletingLastPathComponent) }   // pictures go beside the note
        var pictures: [String: String] = [:]
        for note in state.marginNotes where note.hasInk && (note.text ?? "").isEmpty && !done.contains(note.id) {
            guard let png = Self.handwritingPNG(note) else { continue }
            let url = try store.writeImage(IncomingImage(data: png, ext: "png"), besideNote: path, date: note.modified)
            pictures[note.id] = url.lastPathComponent
        }
        let items = BookNoteExport.pending(pendingState) { pictures[$0.id] }
        let entries = items.map { item -> HighlightNoteEntry in
            if case .quote = item { return HighlightNoteEntry(key: HighlightNotes.key(packageID: packageID, id: item.id), block: BookNoteExport.block(item)) }
            return HighlightNoteEntry(key: nil, block: BookNoteExport.block(item))
        }
        let consumed = Set(record.written.keys).union(exported.map { HighlightNotes.key(packageID: packageID, id: $0) })
        let plan = try writeHighlightEntries(path, create: create, title: title, author: state.author, entries: entries, consumed: consumed)
        recordWritten(plan, source: source, note: path, title: title, record: &record)
        record.packages[packageID] = source
        try HighlightNoteStore.write(record, in: library)
        highlightNotes.set(record)
        let added = plan.written.count
        return (path, added, Array(done.union(items.map(\.id))).sorted())
    }
}
