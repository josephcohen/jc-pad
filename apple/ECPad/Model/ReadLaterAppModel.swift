import Foundation

/// What every device reads of the shared Read Later ledger: the Read Later project (nil before
/// the Mac made it, and after the owner deleted it) and where the imported articles are.
struct ReadLaterLedgerView: Equatable {
    var projectFolder: String?
    var articlePaths: Set<String> = []
}

/// What one pass over the Read Later project did (`AppModel.updateReadLaterProject`).
struct ReadLaterProjectReport: Equatable {
    var created = false
    var adopted = false
    /// The owner deleted it: nothing was listed.
    var removed = false
    /// Articles newly listed in `project.md`.
    var listed = 0
    /// Articles the project already listed (he added them himself), now recorded.
    var alreadyListed = 0
}

/// The Read Later project (2026-11-17, Eddie: “there should be a read later project”).
enum ReadLaterProject {
    static let name = "Read Later"
}

/// Read Later (2026-11-17): the articles saved to Read Later in Personal OS arrive as notes in
/// the top-level `Read Later/` folder (`ReadLaterSync`). The Mac imports; iCloud carries the notes
/// to the iPhone and iPad, where moves and trashes keep the shared ledger right. The notes are
/// ordinary notes: Highlight, margin comments and Mark Up work on them as on any other, and
/// nothing goes back to Personal OS.
extension AppModel {
    /// Articles in `Read Later/` (other people's words): kept out of what reads the library as
    /// the owner's thinking (Library AI's index and Insights, note activities, the dating export).
    /// Claude's help on the open note (margin notes, the Claude pane) still reads an article.
    var readLaterPaths: Set<String> {
        Set(snapshot.sheets.lazy.map(\.path).filter(ReadLaterNote.isInFolder))
    }

    /// One run now (Sync Now: `explicit`, past any back-off), on the Mac, once the library's first
    /// scan is in. iPhone and iPad never import.
    func syncReadLater(explicit: Bool = false) {
        #if os(macOS)
        guard backgroundWorkAllowed, let store, readLater.scannedLibrary == store.root else { return }
        let root = store.root
        let paths = (live: Set(snapshot.sheets.map(\.path)), trash: Set(snapshot.trash.map(\.path)))
        let canUseLibrary: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.backgroundWorkAllowed && self.libraryURL?.standardizedFileURL == root
        }
        let didWrite: @MainActor (String) -> Void = { [weak self] path in self?.recordOwnWrite(path) }
        let finished: @MainActor () -> Void = { [weak self] in self?.scheduleRefresh() }
        let controller = readLater
        let before = controller.lastFinishedSync
        Task { [weak self] in
            await controller.sync(files: store, libraryPaths: paths, explicit: explicit, canUseLibrary: canUseLibrary,
                                  didWrite: didWrite, finished: finished)
            // After a run that finished (so never without a token, nor while Personal OS fails):
            // the run's new articles, and once the articles already imported, join the project.
            guard let self, controller.lastFinishedSync != before, canUseLibrary() else { return }
            self.updateReadLaterProject()
        }
        #endif
    }

    /// Coming back to the app runs unless a run finished in the last few minutes (as Granola).
    func syncReadLaterUnlessRecent(now: Date = Date()) {
        if let last = readLater.lastFinishedSync, now.timeIntervalSince(last) < AppSettings.granolaReturnSyncQuiet { return }
        syncReadLater()
    }

    /// A note or folder moved, renamed or trashed in EC Pad: its Read Later entry follows (every
    /// device, so an article trashed on the iPhone is never imported again by the Mac).
    func remapReadLater(from: String, to: String, descendants: Bool, in root: URL) {
        readLaterLedgerMemo = nil
        do { try ReadLaterLedger.update(for: root) { $0.remap(from: from, to: to, descendants: descendants) } }
        catch { ReadLaterSync.log.error("Read Later ledger did not follow a move: \(GranolaController.errorKind(error), privacy: .public).") }
    }

    // MARK: The Read Later project (2026-11-17)

    /// The ledger's project and articles (every device: auto-filing and the project AI ask it,
    /// note by note): looked at once per snapshot (one `stat`), read again only when the file
    /// changed. While iCloud is still downloading it: nothing.
    var readLaterLedgerView: ReadLaterLedgerView {
        guard let store else { return ReadLaterLedgerView() }
        let version = snapshotVersion
        if let memo = readLaterLedgerMemo, memo.version == version, memo.stamp.hasPrefix(store.root.path + "|") { return memo.view }
        return store.withAccess {
            let url = ReadLaterLedger.url(for: store.root)
            var info = stat()
            let stamp = stat(url.path, &info) == 0
                ? "\(store.root.path)|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)|\(info.st_size)|\(info.st_flags)"
                : "\(store.root.path)|none"
            if let memo = readLaterLedgerMemo, memo.stamp == stamp {
                readLaterLedgerMemo = (version, stamp, memo.view)
                return memo.view
            }
            guard let ledger = ReadLaterLedger.load(for: store.root) else { return ReadLaterLedgerView() }
            let project = ledger.project.flatMap { $0.isRemoved ? nil : $0.folder }
            let view = ReadLaterLedgerView(projectFolder: project, articlePaths: ledger.livePaths)
            readLaterLedgerMemo = (version, stamp, view)
            return view
        }
    }

    /// The Read Later project: the project AI and Claude's filing leave it alone.
    func isReadLaterProject(_ folder: String) -> Bool { readLaterLedgerView.projectFolder == folder }

    /// An imported article (in `Read Later/`, or one the ledger follows elsewhere): Claude never
    /// files it into a project.
    func isReadLaterArticle(_ path: String) -> Bool {
        ReadLaterNote.isInFolder(path) || readLaterLedgerView.articlePaths.contains(path)
    }

    /// After a finished Read Later run (Mac): the Read Later project exists, made once through the
    /// app's own New Project path (`LibraryStore.createProject`), or a project of that name adopted;
    /// every imported article not listed yet is listed in it (`updateProjectFile` with
    /// `ProjectFile.adding`, which touches only its own lines), oldest saved first. The shared
    /// ledger records the project and, per article, that it was listed: one he takes off the
    /// project is never listed again, and a second Mac on the library lists none twice. A project
    /// he deleted is not made again (logged once); articles keep arriving in `Read Later/`.
    @discardableResult
    func updateReadLaterProject(now: Date = Date()) -> ReadLaterProjectReport? {
        guard backgroundWorkAllowed, let store, !readLater.isSyncing else { return nil }
        let log = ReadLaterSync.log
        guard let ledger = store.readLaterLedger() else {
            log.notice("Read Later project waits: the shared ledger is still downloading.")
            return nil
        }
        var report = ReadLaterProjectReport()
        // What this pass writes to the ledger is read again at the next look.
        defer { readLaterLedgerMemo = nil }
        do {
            let folder: String
            if let record = ledger.project {
                switch readLaterProjectPresence(record.folder, in: store) {
                case .downloading:
                    return nil
                case .absent:
                    report.removed = true
                    guard !record.isRemoved else { return report }
                    try store.updateReadLaterLedger { $0.project?.removed = true }
                    log.notice("Read Later project was deleted: it is not made again; articles keep arriving in Read Later/.")
                    return report
                case .present:
                    if record.isRemoved {
                        try store.updateReadLaterLedger { $0.project?.removed = nil }
                        log.notice("Read Later project is back: articles are listed in it again.")
                    }
                    folder = record.folder
                }
            } else {
                // A project of that name already there (his own, or this Mac's whose record was
                // not saved) is adopted rather than made twice.
                let named = snapshot.projects.filter {
                    $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(ReadLaterProject.name) == .orderedSame
                }.map(\.folder).sorted()
                let standard = ProjectFile.folder + "/" + ReadLaterProject.name
                if let existing = named.first ?? (readLaterProjectPresence(standard, in: store) == .present ? standard : nil) {
                    folder = existing
                    report.adopted = true
                } else {
                    folder = try store.createProject(name: ReadLaterProject.name)
                    report.created = true
                    scheduleRefresh()
                }
                let shared = try store.updateReadLaterLedger { if $0.project == nil { $0.project = .init(folder: folder, createdAt: now) } }
                guard shared.project?.folder == folder else { return report }   // another Mac recorded its own first
                log.notice("Read Later project \(report.created ? "created" : "adopted", privacy: .public).")
            }

            // The articles not listed yet (written now, or imported before the project).
            guard let fresh = store.readLaterLedger() else { return report }
            let sheets = sheetsByPathForReadLater
            var items: [(id: String, path: String, title: String)] = []
            for (id, entry) in fresh.unlisted {
                // Downloading, or gone (the next run's reconcile follows or tombstones it): later.
                guard store.notePresence(entry.path) == .present else { continue }
                let title = sheets[entry.path].map(\.title).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (try? store.readIfPresent(entry.path)).map {
                        MarkdownText.titleFor($0, filename: (entry.path as NSString).lastPathComponent)
                    }
                    ?? ((entry.path as NSString).lastPathComponent as NSString).deletingPathExtension
                items.append((id, entry.path, title))
            }
            guard !items.isEmpty else { return report }
            var ran = false
            try updateProjectFile(folder, background: true) { text, path in
                ran = true
                let listed = Set(ProjectFile.parse(text, path: path).entries.map(\.target))
                report.alreadyListed = items.filter { listed.contains($0.path) }.count
                report.listed = items.count - report.alreadyListed
                return items.reduce(text) { current, item in
                    ProjectFile.adding(title: item.title, target: item.path,
                                       section: ProjectFile.Section.of(path: item.path, project: folder), to: current, path: path)
                }
            }
            guard ran else { return nil }   // background work stopped (locked) before the write
            let ids = Set(items.map(\.id))
            try store.updateReadLaterLedger { shared in
                for id in ids where shared.items[id] != nil { shared.items[id]?.listed = true }
            }
            // Listed in a project: Claude never files them anywhere else.
            projectSuggestions.settle(items.map(\.path))
            log.notice("Read Later project: \(report.listed, privacy: .public) articles listed, \(report.alreadyListed, privacy: .public) already there.")
            return report
        } catch SharedLibraryFileError.downloading {
            log.notice("Read Later project waits: iCloud is still downloading.")
            return nil
        } catch {
            log.error("Read Later project not updated: \(GranolaController.errorKind(error), privacy: .public).")
            return nil
        }
    }

    /// Notes by path for titles (the snapshot's).
    private var sheetsByPathForReadLater: [String: SheetMeta] {
        Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The project's `project.md` on disk: a folder outside `Projects/` (the Trash) is gone.
    private func readLaterProjectPresence(_ folder: String, in store: LibraryStore) -> LibraryStore.NotePresence {
        guard folder.hasPrefix(ProjectFile.folder + "/") else { return .absent }
        return store.notePresence(ProjectFile.path(folder: folder))
    }
}
