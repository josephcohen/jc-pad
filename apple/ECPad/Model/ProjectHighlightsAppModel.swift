import Foundation

/// A project's highlights in the app (2026-11-12): the groups by item, the Highlights page
/// (`ProjectHighlightsPage`, `Projects/<name>/Highlights.md`: opened in the note editor like My
/// Doc, written through the note path), its backfill, and what the AI Doc reads of them.
extension AppModel {
    // MARK: Groups

    /// The project's highlights by item (`ProjectHighlights`); empty for none.
    /// `items`: the project's listed items when the caller has them already (the rail).
    func projectHighlightGroups(_ folder: String, items listed: [ProjectItem]? = nil) -> [ProjectHighlights.Group] {
        guard !highlights.items.isEmpty, project(folder) != nil else { return [] }
        return projectHighlightGroups(folder, of: highlights.items, items: listed)
    }

    func projectHighlightGroups(_ folder: String, of highlights: [Highlight], items listed: [ProjectItem]? = nil) -> [ProjectHighlights.Group] {
        let items = listed ?? projectListedItems(folder, hidesTrashed: true)
        let targetPaths = Set(items.map(\.target))
        // Match both PDFs annotated directly from the project (`sourceFile`) and annotated PDFs
        // exported into the project via Save PDF to… (`savedPDF`).
        var pdfFiles: [String: String] = [:]
        for package in markup.packages {
            if let source = package.sourceFile, !source.isEmpty, targetPaths.contains(source) {
                pdfFiles[package.id] = source
            } else if let pdf = package.savedPDF, pdf.kind == .project, targetPaths.contains(pdf.file) {
                pdfFiles[package.id] = pdf.file
            }
        }
        let sheets = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return ProjectHighlights.groups(items: items, highlights: highlights,
                                        savedPDFs: pdfFiles, noteText: { sheets[$0]?.content })
    }

    /// How many highlights the project's items have.
    func projectHighlightCount(_ folder: String) -> Int { ProjectHighlights.count(projectHighlightGroups(folder)) }

    // MARK: The page

    /// The project's Highlights page as the scan or the last save knows it (nil: none yet).
    func projectHighlightsPage(_ folder: String) -> SheetMeta? {
        snapshot.projectDocuments[ProjectHighlightsPage.path(folder)]
    }

    /// The Docs row and the rail's row: once the page exists or the project has a highlight.
    func showsProjectHighlights(_ folder: String, count: Int? = nil) -> Bool {
        projectHighlightsPage(folder) != nil || (count ?? projectHighlightCount(folder)) > 0
    }

    /// The open note is a project's Highlights page.
    var isProjectHighlightsPageOpen: Bool { openSheet.map { ProjectHighlightsPage.isPagePath($0.path) } ?? false }

    /// Makes sure `Projects/<name>/Highlights.md` exists (boxing legacy entries, backfilling, and
    /// appending any not-yet-recorded project highlights such as PDF highlights) and returns its path.
    private func ensureProjectHighlightsPage(_ folder: String) -> String? {
        guard isUsable, let project = project(folder), let store else { return nil }
        let path = ProjectHighlightsPage.path(folder)
        boxProjectHighlightsPage(folder)
        if projectHighlightsPage(folder) == nil {
            backfillProjectHighlights(folder)
            if projectHighlightsPage(folder) == nil, store.notePresence(path) == .absent {
                do {
                    var content: String?
                    _ = try store.updateFile(path) { current in
                        guard current == nil else { return nil }
                        content = ProjectHighlightsPage.initial(name: project.name)
                        return content
                    }
                    if let content { noteWrittenOutsideEditor(path, content: content) }
                } catch {
                    report(error, title: "Couldn't Make the Highlights Page")
                    return nil
                }
            }
        } else {
            // Catch up any project highlights never written to this page before (e.g. project PDFs
            // highlighted before `sourceFile` routing); `record.written` prevents re-adding deleted ones.
            let all = projectHighlightGroups(folder).flatMap(\.highlights)
            if !all.isEmpty {
                runProjectHighlightPages(additions: all, removals: [], backfilling: nil, attempt: 0)
            }
        }
        guard projectHighlightsPage(folder) != nil || store.notePresence(path) == .present else { return nil }
        return path
    }

    /// The Highlights row (Docs, the rail): the page in the note editor, made first when it isn't
    /// there yet (with what the project's items already have, the first time).
    func openProjectHighlightsPage(_ folder: String) {
        flushSave()
        guard let path = ensureProjectHighlightsPage(folder) else { return }
        projectReadAllFolder = nil
        detailPage = nil
        projectPreview = nil
        showsProject = nil
        selectedSheet = path
        if usesPhoneStack { phoneShowDetail() }
    }

    /// A project's Highlights page beside whatever is open (nothing open: it opens as usual, on the left).
    func openProjectHighlightsPageBeside(_ folder: String) {
        guard let path = ensureProjectHighlightsPage(folder) else { return }
        if openSheet == nil && projectPreview == nil { openProjectHighlightsPage(folder) } else { openBeside(path) }
    }

    /// Once per project (recorded): a page for the highlights its items had before this build.
    /// After that only what this device persists is written (`projectHighlightsWritten`).
    func backfillProjectHighlights(_ folder: String) {
        guard let library = libraryURL, project(folder) != nil,
              let record = try? HighlightNoteStore.load(in: library, relativePath: ProjectHighlightsPage.recordPath),
              !(record.backfilled ?? []).contains(folder) else { return }
        let all = projectHighlightGroups(folder).flatMap(\.highlights)
        runProjectHighlightPages(additions: all, removals: [], backfilling: folder, record: record, attempt: 0)
    }

    /// Every write of highlights on this device: their blocks onto the pages of the projects whose
    /// items they are on; explicit removals take their blocks out while untouched.
    func projectHighlightsWritten(_ writes: [HighlightWrite]) {
        let additions = writes.flatMap(\.added)
        let removals = writes.flatMap { write in highlightTombstones(write.after).map { HighlightNotes.key(packageID: write.packageID, id: $0) } }
        guard !additions.isEmpty || !removals.isEmpty else { return }
        runProjectHighlightPages(additions: additions, removals: removals, backfilling: nil, attempt: 0)
    }

    /// One pass over the projects' pages: blocks for `additions` (each item's under its heading),
    /// then removals; the record is written last. What has to wait (a page downloading, the open
    /// page busy) runs again later. Returns how many blocks were written. `backfilling`: one
    /// project's backfill (only its page, recorded as backfilled); nil for every project's page.
    /// `record`: the record as the caller just loaded it (else it is loaded here).
    @discardableResult
    func runProjectHighlightPages(additions: [Highlight], removals: [String], backfilling folder: String?,
                                  record loaded: HighlightNoteRecord? = nil, attempt: Int) -> Int {
        guard let library = libraryURL, let store, !isOpeningLibrary else { return 0 }
        var record: HighlightNoteRecord
        do { record = try loaded ?? HighlightNoteStore.load(in: library, relativePath: ProjectHighlightsPage.recordPath) }
        catch {
            HighlightNotesController.log.notice("Highlights pages wait for their record: \(GranolaController.errorKind(error), privacy: .public).")
            if (error as? SharedLibraryFileError) == .downloading { retryProjectPages(additions, removals, folder, attempt) }
            return 0
        }
        let original = record
        var waiting: [Highlight] = []
        var waitingRemovals: [String] = []
        var written = 0
        for project in snapshot.projects where folder == nil || project.folder == folder {
            let page = ProjectHighlightsPage.path(project.folder)
            let groups = projectHighlightGroups(project.folder, of: additions)
            let entries = groups.flatMap { group in
                group.highlights.map { highlight in
                    ProjectHighlightsPage.Entry(key: ProjectHighlightsPage.key(folder: project.folder, highlight: highlight),
                                                target: group.item.target, title: group.item.title,
                                                block: ProjectHighlightsPage.block(highlight, itemTitle: group.item.title,
                                                                                   target: group.item.target, page: page))
                }
            }
            if !entries.isEmpty {
                boxLegacyBlocks(project.folder, record: &record)
                do {
                    let plan = try writeProjectHighlightsPage(page, name: project.name, entries: entries, consumed: Set(record.written.keys))
                    for entry in plan.written + plan.found {
                        record.written[entry.key] = HighlightNoteRecord.Entry(source: project.folder, note: page, block: entry.block)
                    }
                    written += plan.written.count
                } catch let error as HighlightNoteError where error == .noteBusy || error == .noteDownloading {
                    waiting += groups.flatMap(\.highlights)
                    continue
                } catch {
                    HighlightNotesController.log.error("Highlights page not written: \(GranolaController.errorKind(error), privacy: .public).")
                    continue
                }
            }
            if folder != nil { record.backfilled = (record.backfilled ?? []) + [project.folder] }
        }
        for removal in removals {
            for (key, entry) in record.written where key.hasSuffix("|" + removal) && entry.removed != true {
                switch store.notePresence(entry.note) {
                case .downloading:
                    waitingRemovals.append(removal)
                    continue
                case .absent: break
                case .present:
                    do {
                        _ = try editHighlightNote(entry.note, undoName: "Remove Highlight") { text in
                            guard let range = HighlightNotes.removal(of: entry.block, in: text) else { return ([], false) }
                            return ([(range: range, replacement: "")], true)
                        }
                    } catch let error as HighlightNoteError where error == .noteBusy || error == .noteDownloading {
                        waitingRemovals.append(removal)
                        continue
                    } catch {
                        HighlightNotesController.log.error("Highlights page block not removed: \(GranolaController.errorKind(error), privacy: .public).")
                    }
                }
                record.written[key]?.removed = true
            }
        }
        if record != original {
            do { try HighlightNoteStore.write(record, in: library, relativePath: ProjectHighlightsPage.recordPath) }
            catch { HighlightNotesController.log.error("Highlights pages record not written: \(GranolaController.errorKind(error), privacy: .public).") }
        }
        if written > 0 { HighlightNotesController.log.notice("Highlights pages: \(written, privacy: .public) written (try \(attempt + 1, privacy: .public)).") }
        if !waiting.isEmpty || !waitingRemovals.isEmpty { retryProjectPages(waiting, waitingRemovals, folder, attempt) }
        return written
    }

    private func retryProjectPages(_ additions: [Highlight], _ removals: [String], _ folder: String?, _ attempt: Int) {
        highlightNotes.retry(HighlightNoteWork(additions: additions, removals: removals), attempt: attempt) { [weak self] work, next in
            self?.runProjectHighlightPages(additions: work.additions, removals: work.removals, backfilling: folder, attempt: next)
        }
    }

    // MARK: The first format (build 145)

    /// Opening the page: its first-format blocks become boxes once (`boxLegacyBlocks`).
    func boxProjectHighlightsPage(_ folder: String) {
        guard let library = libraryURL, var record = try? HighlightNoteStore.load(in: library, relativePath: ProjectHighlightsPage.recordPath),
              !(record.boxed ?? []).contains(folder) else { return }
        let original = record
        boxLegacyBlocks(folder, record: &record)
        guard record != original else { return }
        do { try HighlightNoteStore.write(record, in: library, relativePath: ProjectHighlightsPage.recordPath) }
        catch { HighlightNotesController.log.error("Highlights pages record not written: \(GranolaController.errorKind(error), privacy: .public).") }
    }

    /// Once per project (recorded in `boxed`): each block the record holds for the page that is
    /// still there byte for byte in build 145's format becomes its excerpt box, in place, and the
    /// record holds the box; an edited block stays as it is. Waits (not recorded) while the page is
    /// downloading or busy in the editor.
    func boxLegacyBlocks(_ folder: String, record: inout HighlightNoteRecord) {
        guard let store, !(record.boxed ?? []).contains(folder) else { return }
        let page = ProjectHighlightsPage.path(folder)
        let blocks = record.written.filter { $0.value.note == page && $0.value.removed != true
            && ProjectHighlightsPage.boxed(legacy: $0.value.block) != nil }.mapValues(\.block)
        if !blocks.isEmpty, store.notePresence(page) != .absent {
            do {
                let converted = try editHighlightNote(page, undoName: "Update Highlights") { text in
                    let migration = ProjectHighlightsPage.migration(text: text, blocks: blocks)
                    return (migration.edits, migration.converted)
                }
                for (key, box) in converted { record.written[key]?.block = box }
                HighlightNotesController.log.notice("Highlights page: \(converted.count, privacy: .public) of \(blocks.count, privacy: .public) first-format blocks boxed.")
            } catch {
                HighlightNotesController.log.notice("Highlights page boxing waits: \(GranolaController.errorKind(error), privacy: .public).")
                return
            }
        }
        record.boxed = (record.boxed ?? []) + [folder]
    }

    /// Puts `entries` on the page through the note path: one undo step in the editor when it is
    /// open there, else one coordinated read-modify-write (made with its title the first time).
    private func writeProjectHighlightsPage(_ page: String, name: String, entries: [ProjectHighlightsPage.Entry],
                                            consumed: Set<String>) throws -> ProjectHighlightsPage.Plan {
        guard let store else { throw AnnotateImportError.noLibrary }
        switch store.notePresence(page) {
        case .downloading: throw HighlightNoteError.noteDownloading
        case .present:
            return try editHighlightNote(page, undoName: "Add Highlights") { text in
                let plan = ProjectHighlightsPage.plan(text: text, page: page, entries: entries, consumed: consumed)
                return (plan.edits, plan)
            }
        case .absent:
            var plan = ProjectHighlightsPage.Plan()
            var content: String?
            _ = try store.updateFile(page) { current in
                let base = current ?? ProjectHighlightsPage.initial(name: name)
                plan = ProjectHighlightsPage.plan(text: base, page: page, entries: entries, consumed: consumed)
                guard current == nil || !plan.edits.isEmpty else { return nil }
                content = NoteOutline.applying(plan.edits, to: base)
                return content
            }
            if let content { noteWrittenOutsideEditor(page, content: content) }
            return plan
        }
    }

    // MARK: The AI Doc

    /// The highlights the project's AI Doc weighs (the one AI request that reads any): this
    /// project's, from the items its synthesis reads, newest first, each cited by its item's
    /// title and link (a table as its rows, a picture by its title and file name); one whose words
    /// are gone from its note is left out.
    func projectSynthesisHighlights(_ folder: String) -> [ProjectSynthesisHighlight] {
        guard let project = project(folder) else { return [] }
        let myDocPath = projectMyDoc(folder)?.path
        let sheets = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let found = projectHighlightGroups(folder).filter { group in
            let item = group.item
            return item.target != myDocPath && (item.type == .claudeCode || !isExcludedFromAI(item.target))
        }.flatMap { group in
            group.highlights.filter { !isOrphanedHighlight($0, sheets: sheets) }.map { highlight in
                ProjectSynthesisHighlight(quote: HighlightContent(highlight.quote).promptText, title: group.item.title,
                                          link: ProjectFile.destination(for: group.item.target, from: project.filePath),
                                          type: Self.synthesisType(group.item), date: highlight.created)
            }
        }
        return found.enumerated().sorted { a, b in
            a.element.date != b.element.date ? a.element.date > b.element.date : a.offset < b.offset
        }.map(\.element)
    }

    /// What the owner typed on the project's Highlights page (the quotes and their lines left out:
    /// those come from the store), for the AI Doc; nil when nothing.
    func projectHighlightsPageNotes(_ folder: String) -> String? {
        guard let page = projectHighlightsPage(folder), page.contentAvailable else { return nil }
        let text = page.path == openSheet?.path ? editor.text : page.content
        let notes = ProjectHighlightsPage.ownersText(text)
        return notes.isEmpty ? nil : notes
    }
}
