import Foundation
import OSLog

/// Sort with Claude (2026-11-13): in “Not in a project”, one labeled button runs the same filing
/// as an edited note gets (`AutoFile`: exactly one project named → listed there; a note in no
/// folder and exactly one folder named → moved there) over the notes shown, the ones he has not
/// touched included, `AutoFile.batch` at a time, with progress in the list's muted status line,
/// Stop, and Undo per note (the line under it) or one Undo for the run. It runs only when pressed;
/// nothing sorts the backlog on its own. The same exclusions hold.
extension AutoFile {
    /// Notes asked about at once by Sort with Claude.
    static let batch = 4
}

/// Sort with Claude over “Not in a project”: how far it got, what it filed or moved (one Undo for
/// the run), stopped or finished, and whether Claude answered at all.
struct SortRun: Equatable {
    var total: Int
    var done = 0
    var filed: [AutoFileNotice] = []
    var unanswered = 0
    var finished = false
    var stopped = false

    /// The status line, in the list's muted style.
    var status: String {
        if !finished { return "Sorting with Claude · \(done) of \(total)" }
        if filed.isEmpty && unanswered == done && done > 0 { return "Claude didn't answer. Check Settings › Claude." }
        let projects = filed.filter { $0.project != nil }.count, folders = filed.filter { $0.group != nil }.count
        func notes(_ count: Int) -> String { "\(count) \(count == 1 ? "note" : "notes")" }
        let text = switch (projects, folders) {
        case (0, 0): "Nothing filed"
        case (_, 0): "Filed " + notes(projects)
        case (0, _): "Moved " + notes(folders)
        default: "Filed " + notes(projects) + " · Moved \(folders)"
        }
        return stopped ? "Stopped · " + text : text
    }
}

private let sortLog = Logger(subsystem: "com.eddie.ecpad", category: "auto-file")

extension AppModel {
    /// What Sort with Claude would file: the notes Not in a project shows that Claude may file.
    var sortCandidates: [SheetMeta] {
        notInProjectSheets.filter { $0.contentAvailable && mayAutoFile($0.path) }
    }

    /// The button shows in Not in a project while no run is shown, Library AI can ask, and some
    /// note could be filed.
    var canSortWithClaude: Bool {
        notInProjectActive && autoFilingAvailable && sortRun == nil && !sortCandidates.isEmpty
    }

    /// Done on a finished run's line: the line goes, the button comes back.
    func dismissSortRun() {
        guard sortRun?.finished == true else { return }
        sortRun = nil
    }

    /// Sort with Claude: the same filing over the notes Not in a project shows, `AutoFile.batch`
    /// at a time, until done or stopped. Only when pressed; notes he does not edit are never
    /// sorted on their own.
    func sortWithClaude() {
        guard sortRun == nil, autoFilingAvailable else { return }
        projectSuggestions.refreshFilingNow()
        let notes = sortCandidates
        guard !notes.isEmpty else { return }
        sortRun = SortRun(total: notes.count)
        sortLog.notice("Sort with Claude: \(notes.count, privacy: .public) notes.")
        let batches = stride(from: 0, to: notes.count, by: AutoFile.batch).map { Array(notes[$0..<min($0 + AutoFile.batch, notes.count)]) }
        sortTask = Task { [weak self] in
            for batch in batches {
                guard let model = self, !Task.isCancelled else { break }
                let answers = await withTaskGroup(of: (String, ProjectSuggestionState.Entry?).self) { group in
                    for sheet in batch {
                        group.addTask { @MainActor in (sheet.path, await model.projectSuggestions.entry(path: sheet.path, text: sheet.content)) }
                    }
                    var out: [(String, ProjectSuggestionState.Entry?)] = []
                    for await answer in group { out.append(answer) }
                    return out
                }
                guard !Task.isCancelled else { break }
                model.projectSuggestions.refreshFilingNow()
                for (path, entry) in answers {
                    if let entry {
                        if model.mayAutoFile(path), let notice = model.autoFile(path, entry: entry) {
                            model.sortRun?.filed.append(notice)
                        }
                    } else {
                        model.sortRun?.unanswered += 1
                    }
                    model.sortRun?.done += 1
                }
            }
            guard let model = self, model.sortRun?.finished == false else { return }
            model.sortRun?.finished = true
            sortLog.notice("Sort with Claude finished: \(model.sortRun?.filed.count ?? 0, privacy: .public) filed.")
        }
    }

    /// Stop: what is filed stays (one Undo for the run).
    func stopSorting() {
        sortTask?.cancel()
        sortTask = nil
        guard sortRun?.finished == false else { return }
        sortRun?.finished = true
        sortRun?.stopped = true
        sortLog.notice("Sort with Claude stopped.")
    }

    /// The run's Undo: every note it filed comes off its project, every note it moved goes back,
    /// and each stays settled.
    func undoSortRun() {
        guard let run = sortRun, run.finished else { return }
        for notice in run.filed { undoAutoFile(notice) }
        sortRun = nil
    }

    /// Waits for the run (tests).
    func finishSorting() async { await sortTask?.value }
}
