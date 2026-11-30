import Foundation
import OSLog

/// Claude files the notes he writes (2026-11-13, Eddie: “auto file - but if i create a note from
/// within a project, it should be added to that project … claude should be the one sorting the
/// files”; then “File old notes”), and sorts them into his folders (asked whether Claude should
/// also move notes between his folders: yes).
///
/// The rules, each one sentence he can predict: **when he edits a note no project lists and Claude
/// names exactly one project for it, the note is listed there; when it names none or two, nothing
/// happens.** And: **when Claude files a note that has no folder, it also moves it into the one
/// existing folder it is sure about; a note that is already in a folder is never moved.** The two
/// answers are independent (filed and not moved, moved and not filed, both, neither). Folders stay
/// his: Claude never makes, renames or deletes one.
///
/// It reuses the project question Claude was already asked (`ProjectSuggestionController`: 10 s
/// after his last saved edit, any note, old or new), now with the kind the note would be, which
/// picks its section, and, for a note in no folder (`GroupID.isNoFolder`), his folders
/// (`filingFolders`). Only his edits ask: opening a note, a rescan, another device's change and
/// the app's own writes (a sync updating a meeting, a transcript filled in, Add to…) do not; a
/// new note a sync brings in (a meeting) is asked about as it arrives. Notes he does not touch wait
/// for Sort with Claude. Never filed: a note kept from Claude (`isExcludedFromAI`), a trashed one,
/// one any project lists, one filed once or listed in a project before (`settled`, kept in the
/// library so it holds on every device: Undo is never undone by Claude), anything while Library AI
/// is off or has no key. Never moved: see `isNeverMoved` and `hasWorkInFlight`.
enum AutoFile {
    /// The one project Claude named, with the kind it gave; nil when it named none or two.
    static func pick(_ entry: ProjectSuggestionState.Entry) -> (folder: String, kind: ProjectKind?)? {
        guard entry.projects.count == 1, let folder = entry.projects.first else { return nil }
        return (folder, entry.kinds?[folder].flatMap(ProjectKind.init(rawValue:)))
    }

    /// The one folder Claude named for a note in no folder; nil when it named none or two (or none
    /// was offered).
    static func folder(_ entry: ProjectSuggestionState.Entry) -> String? {
        guard let folders = entry.folders, folders.count == 1 else { return nil }
        return folders.first
    }

    /// The section a filed note is listed in: the kind Claude gave, else a meeting's
    /// Conversations, else Thinking (as an accepted suggestion was).
    static func section(kind: ProjectKind?, key: String) -> ProjectFile.Section {
        if let kind { return ProjectFile.Section(kind: kind) }
        let (path, day) = JournalPassages.split(key)
        return day == nil && path.hasPrefix(GranolaSync.rootFolder + "/") ? .conversations : .thinking
    }
}

/// What Claude did to one note, for the line under it (“Filed in Deal · Moved to Work · Undo”)
/// until the owner leaves that note (a note filed while another was open shows it the next time it
/// opens), and for Undo, which reverses all of it in one step. `key` is the note's path now (or a
/// legacy journal's passage, `path#day`).
struct AutoFileNotice: Equatable, Sendable {
    var key: String
    /// The project it was listed in.
    var project: String? = nil
    /// Where the note was before Claude moved it, and the folder it moved into.
    var from: String? = nil
    var group: String? = nil

    /// What VoiceOver says for the filing line: “Claude filed this note in Work and moved it to Notes”.
    static func spoken(project: String?, folder: String?) -> String {
        "Claude " + [project.map { "filed this note in \($0)" }, folder.map { "moved it to \($0)" }].compactMap { $0 }.joined(separator: " and ")
    }
}

private let autoFileLog = Logger(subsystem: "com.jmc.jcpad", category: "auto-file")

extension AppModel {
    /// Library AI is on with a key: filing may ask Claude.
    var autoFilingAvailable: Bool { hasLibrary && libraryAI.enabled && !libraryAI.needsKey }

    /// Whether Claude may file the note (or legacy journal passage) at `key` now. Not before the
    /// library's record of settled notes has been read (`filingReady`): a note another device
    /// settled is never filed here. Never a Read Later article (its sync lists it in Read Later).
    func mayAutoFile(_ key: String) -> Bool {
        guard libraryAI.enabled, projectSuggestions.filingReady else { return false }
        let path = JournalPassages.split(key).path
        guard let sheet = snapshot.sheets.first(where: { $0.path == path }), !sheet.isTrashed,
              !pendingRemovals.contains(path), !isExcludedFromAI(path), !isReadLaterArticle(path),
              !projectSuggestions.isSettled(key), !projectListedPaths.contains(key) else { return false }
        return true
    }

    // MARK: Folders (2026-11-13)

    /// Folders the app keeps (they hold what it writes or finds by path): Granola's sync folders,
    /// Highlights, Read Later, Captures, projects, the journal's day folder. Never a destination.
    private var appFolders: [String] {
        [GranolaSync.rootFolder, HighlightNotes.folder, ReadLaterNote.folder, CaptureNote.folder, ProjectFile.folder, GroupID.trash]
            + [journalNote?.dailyFolder].compactMap { $0 }
    }

    /// The folders Claude may choose: every folder he made, at any depth (the hidden Inbox's own
    /// folders shown without “Inbox › ”; Archive-like folders too, they are his), never the
    /// Inbox itself or the app's (`appFolders`). Each with the name Claude is sent: its path as
    /// shown (“Research › 2026”), or the library path when two would read the same.
    var filingFolderChoices: [(path: String, name: String)] {
        let app = appFolders.filter { !$0.isEmpty }
        let paths = allFolders.map(\.path).filter { path in
            !GroupID.isNoFolder(path) && !path.hasPrefix(".") && !app.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        let shown = paths.map { GroupID.displayPath($0) ?? $0 }
        return zip(paths, shown).map { path, name in
            (path, shown.filter { $0.caseInsensitiveCompare(name) == .orderedSame }.count > 1 ? path : name)
        }
    }

    /// The folders offered for the note at `path`: none when it has a folder or is never moved.
    func filingFolders(for path: String) -> [(path: String, name: String)] {
        isNeverMoved(path) ? [] : filingFolderChoices
    }

    /// Notes Claude never moves, whatever it answers: one already in a folder (any folder but the
    /// root or the hidden Inbox), one he once moved himself (`ownerMoved`, shared by every
    /// device), trashed or being removed, kept from Claude (its own notes,
    /// highlights, Claude Code notes), the journal and anything it finds by path (the designated
    /// note, its day notes and legacy sources, any day-named note), a note Granola writes into by
    /// path (a connected note, Therapy notes, a meeting note its ledger names), and one with a
    /// mark-up package waiting to come back to it. Paths in the app's other records (pins,
    /// history, margin threads, project lists, the Claude-written and voice ledgers, highlights,
    /// handwriting, books, drafts, Notion and the shared meeting index) follow the move instead
    /// (`remapConnection`).
    func isNeverMoved(_ path: String) -> Bool {
        guard !path.contains("#"), let sheet = snapshot.sheets.first(where: { $0.path == path }) else { return true }
        return sheet.isTrashed || pendingRemovals.contains(path) || !GroupID.isNoFolder(sheet.group)
            || projectSuggestions.isOwnerMoved(path)
            || isExcludedFromAI(path)
            || isJournalPath(path) || isDailyJournalEntry(path) || NoteDates.named(path: path) != nil
            || noteConnections?.record(for: path) != nil || path == TherapyNotesCollection.path
            || granola.ledger.entries.values.contains { $0.allPaths.contains(path) }
            || markup.packages.contains { !$0.isDocument && $0.notePath == path }
    }

    /// Work that holds the note at its path right now, so it is not moved this time (its save asks
    /// again): still downloading, unsaved edits in flight (here or beside), Live Version open on
    /// it, a transcript summary being written into it, or a mark-up open over it.
    func hasWorkInFlight(_ path: String) -> Bool {
        guard let sheet = snapshot.sheets.first(where: { $0.path == path }), sheet.contentAvailable else { return true }
        if openSheet?.path == path, isNoteBusy { return true }
        if besidePath == path, besideHasUnsavedEdits { return true }
        return live.isOpen && live.sourcePath == path
    }

    /// A fresh answer about a saved note: filed (and moved) when Claude is sure.
    func autoFileAnswered(_ key: String, entry: ProjectSuggestionState.Entry) {
        guard mayAutoFile(key) else { return }
        autoFile(key, entry: entry)
    }

    /// Does what Claude was sure about, both independent: moves a note in no folder into the one
    /// folder it named (the app's move, `relocateNote`; the open note stays open), and lists it in
    /// the one project it named, in the section of the kind it gave (`listInProject`, which settles
    /// it), then puts the line under it. Nil when it did neither: Claude unsure of both, the
    /// project gone or once dismissed for this note, the folder gone, or a move held by work in
    /// flight (then nothing is done now; the save in flight asks again).
    @discardableResult
    func autoFile(_ key: String, entry: ProjectSuggestionState.Entry) -> AutoFileNotice? {
        let (path, day) = JournalPassages.split(key)
        guard let sheet = snapshot.sheets.first(where: { $0.path == path }) else { return nil }
        let filing = AutoFile.pick(entry).flatMap { pick in
            project(pick.folder) != nil && !isReadLaterProject(pick.folder)
                && !projectSuggestions.isDismissed(path: key, project: pick.folder) ? pick : nil
        }
        let destination = day == nil ? AutoFile.folder(entry).flatMap { folder in
            filingFolders(for: path).contains { $0.path == folder } ? folder : nil
        } : nil
        guard filing != nil || destination != nil else { return nil }
        if destination != nil, hasWorkInFlight(path) {
            autoFileLog.notice("A move waits: the note is busy.")
            return nil
        }
        var notice = AutoFileNotice(key: key)
        if let destination, let moved = relocateNote(path, to: destination) {
            notice.key = moved
            notice.from = path
            notice.group = destination
            autoFileLog.notice("Moved a note into a folder.")
        }
        if let (folder, kind) = filing {
            let title = day.map { JournalPassages.passage(in: sheet.content, day: $0)?.title ?? JournalPassages.title(day: $0) } ?? sheet.title
            listInProject(folder, path: notice.key, title: title, section: AutoFile.section(kind: kind, key: notice.key))
            if isInProject(notice.key, folder) {
                notice.project = folder
                autoFileLog.notice("Filed a note in a project (\(kind?.rawValue ?? "default", privacy: .public)).")
            }
        }
        guard notice.project != nil || notice.group != nil else { return nil }
        let notePath = JournalPassages.split(notice.key).path
        autoFileNotices[notePath] = notice
        // The filing line appears under the open note: VoiceOver hears it, as the line reads it.
        if notePath == openSheet?.path {
            Announcer.shared.announce(AutoFileNotice.spoken(project: notice.project.flatMap { self.project($0)?.name },
                                                            folder: notice.group.map { GroupID.displayPath($0) ?? $0 }))
        }
        return notice
    }

    /// Undo, one step for all of it: off the project, back where it was, and settled, so Claude
    /// never files or moves it again.
    func undoAutoFile(_ notice: AutoFileNotice) {
        // The line goes first: the move back below remaps the notices it would leave.
        autoFileNotices = autoFileNotices.filter { $0.value != notice }
        sortRun?.filed.removeAll { $0 == notice }
        var key = notice.key
        if let project = notice.project { removeFromProject(folder: project, target: key) }
        if let from = notice.from, notice.group != nil, !key.hasPrefix(GroupID.trash + "/") {
            if openSheet?.path == key { flushSave() }
            if besidePath == key { flushBesideSave() }
            let back = (from as NSString).deletingLastPathComponent
            if let moved = relocateNote(key, to: back) { key = moved }
        }
        projectSuggestions.settle(key)
        autoFileLog.notice("A filing was undone.")
    }

    /// The line under the note at `path`, while what Claude did stands: the project it is still
    /// listed in and the folder it still sits in (nil when that part no longer holds).
    func autoFileNotice(for path: String) -> (notice: AutoFileNotice, project: Project?, folder: String?)? {
        guard let notice = autoFileNotices[path] else { return nil }
        let project = notice.project.flatMap { folder in isInProject(notice.key, folder) ? self.project(folder) : nil }
        let stillThere = notice.group.flatMap { group in
            snapshot.sheets.first { $0.path == notice.key }?.group == group ? GroupID.displayPath(group) ?? group : nil
        }
        guard project != nil || stillThere != nil else { return nil }
        return (notice, project, stillThere)
    }

    /// Claude's notices follow a note moved or renamed by anything else.
    func remapAutoFileNotices(from: String, to: String, descendants: Bool) {
        func moved(_ path: String) -> String {
            if path == from { return to }
            if (descendants && path.hasPrefix(from + "/")) || path.hasPrefix(from + "#") { return to + path.dropFirst(from.count) }
            return path
        }
        guard autoFileNotices.values.contains(where: { moved($0.key) != $0.key }) else { return }
        var next: [String: AutoFileNotice] = [:]
        for notice in autoFileNotices.values {
            var notice = notice
            notice.key = moved(notice.key)
            next[JournalPassages.split(notice.key).path] = notice
        }
        autoFileNotices = next
        if var run = sortRun {
            run.filed = run.filed.map { var notice = $0; notice.key = moved(notice.key); return notice }
            sortRun = run
        }
    }
}
