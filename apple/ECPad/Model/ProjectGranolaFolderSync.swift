import Foundation
import Observation
import OSLog

/// One guarded job per project. Refreshes can be frequent; API polls share Granola's cadence.
@MainActor
@Observable
final class ProjectGranolaFolderSync {
    private static let apiLog = Logger(subsystem: "com.eddie.ecpad", category: "granola-api")
    private(set) var statuses: [String: String] = [:]
    @ObservationIgnored private var jobs: [String: Job] = [:]
    @ObservationIgnored private var attempts: [String: (root: URL, revision: String, at: Date)] = [:]

    private struct Job {
        var token: UUID
        var root: URL
        var revision: String
        var task: Task<Void, Never>
    }

    func isSyncing(_ folder: String) -> Bool { jobs[folder] != nil }

    /// The status after a pass whose only shortfall is listing entries Get Note can't serve and
    /// search couldn't match. Other failed imports keep "Some notes couldn't be added".
    nonisolated static func unreadableStatus(_ count: Int) -> String {
        "\(count) note\(count == 1 ? "" : "s") in this folder can't be read through Granola's API"
    }

    func cancel(_ folder: String) {
        jobs.removeValue(forKey: folder)?.task.cancel()
        attempts[folder] = nil
        statuses[folder] = nil
    }

    func cancelAll() {
        for job in jobs.values { job.task.cancel() }
        jobs = [:]; attempts = [:]; statuses = [:]
    }

    @discardableResult
    func start(_ model: AppModel, force: Bool, only: String?, now: Date = Date()) -> [Task<Void, Never>] {
        guard model.backgroundWorkAllowed, model.hasLibrary, let root = model.store?.root else { return [] }
        for (folder, job) in jobs where job.root != root || model.project(folder)?.granolaFolder?.enabled != true
            || model.project(folder)?.granolaFolder?.revision != job.revision {
            cancel(folder)
        }
        var started: [Task<Void, Never>] = []
        for project in model.projects where only == nil || project.folder == only {
            guard let source = project.granolaFolder, source.enabled else { continue }
            let folder = project.folder
            if let job = jobs[folder] { started.append(job.task); continue }
            if !force, let previous = attempts[folder], previous.root == root, previous.revision == source.revision,
               now.timeIntervalSince(previous.at) < AppSettings.granolaSyncInterval { continue }
            attempts[folder] = (root, source.revision, now)
            let token = UUID()
            let task = Task { [weak self, weak model] in
                guard let self, let model else { return }
                await self.run(model, folder: folder, source: source, root: root, token: token)
            }
            jobs[folder] = Job(token: token, root: root, revision: source.revision, task: task)
            started.append(task)
        }
        return started
    }

    private func run(_ model: AppModel, folder: String, source: ProjectGranolaFolder, root: URL, token: UUID) async {
        let current = { [weak self, weak model] in
            guard let self, let model, !Task.isCancelled, self.jobs[folder]?.token == token,
                  model.backgroundWorkAllowed, model.store?.root == root,
                  let live = model.project(folder)?.granolaFolder else { return false }
            return live.enabled && live.folderID == source.folderID && live.revision == source.revision
        }
        defer {
            if jobs[folder]?.token == token {
                if !current() { statuses[folder] = nil; attempts[folder] = nil }
                jobs[folder] = nil
            }
        }
        guard current() else { return }
        statuses[folder] = "Adding Granola notes…"
        do {
            let lease = try await model.granola.beginProjectFolderSync(canUseLibrary: current)
            defer { model.granola.endProjectFolderSync(lease) }
            guard await model.granola.loadPersistedState(), current() else { return }
            model.granola.refreshKeyState()
            let listed = try await model.granola.notes(inFolder: source.folderID)
            guard current() else { return }
            // Get Note answers 400 for an id outside the spec's `not_` shape, so such an entry
            // never reaches it. One search per pass may match it to a servable id; unmatched, it
            // stays unhandled, so a later Granola fix still imports it.
            let handled = model.project(folder)?.granolaFolder?.handledNoteIDs ?? []
            let unservable = listed.filter { !GranolaNoteID.isWellFormed($0.id) && !handled.contains($0.id) }
            for entry in unservable { Self.apiLog.notice("\(entry.unservableDescription, privacy: .public)") }
            let resolved = await model.granola.resolveFolderEntries(unservable, folderID: source.folderID)
            guard current() else { return }
            var notes: [(note: GranolaNoteSummary, alias: String?)] = listed.filter { GranolaNoteID.isWellFormed($0.id) }.map { ($0, nil) }
            notes += resolved.map { ($0.resolved, $0.entry.id) }
            var failed = false, downloading = false
            for (note, alias) in notes {
                guard current() else { return }
                if model.project(folder)?.granolaFolder?.handledNoteIDs.contains(note.id) == true {
                    if let alias { try model.recordProjectGranolaNote(note.id, alias: alias, entry: nil, folder: folder, source: source, canContinue: current) }
                    continue
                }
                let shared = await Task.detached(priority: .utility) { SharedMeetingIndex.load(for: root) }.value
                guard current() else { return }
                switch await model.projectGranolaEntry(note, shared: shared, canContinue: current) {
                case .ready(let entry):
                    guard current() else { return }
                    try model.recordProjectGranolaNote(note.id, alias: alias, entry: entry, folder: folder, source: source, canContinue: current)
                case .skipped:
                    guard current() else { return }
                    try model.recordProjectGranolaNote(note.id, alias: alias, entry: nil, folder: folder, source: source, canContinue: current)
                case .downloading: downloading = true
                case .failed: failed = true
                }
            }
            guard current() else { return }
            // New therapy sessions get Claude's analysis; earlier failures are retried.
            model.queueArrivedTherapySessions(in: [folder])
            let unresolved = unservable.count - resolved.count
            statuses[folder] = failed ? "Some notes couldn't be added. Try Sync Now."
                : unresolved > 0 ? Self.unreadableStatus(unresolved)
                : downloading ? "Waiting for iCloud downloads…" : nil
        } catch is CancellationError {
            if jobs[folder]?.token == token { statuses[folder] = nil }
        } catch {
            guard current() else { return }
            statuses[folder] = error.localizedDescription
        }
    }
}

extension AppModel {
    func requestLinkGranolaFolder(_ folder: String) {
        guard isUsable, project(folder) != nil else { return }
        projectGranolaFolderPickerTarget = folder
        showProjectGranolaFolderPicker = true
    }

    @discardableResult
    func linkProjectToGranolaFolder(_ folder: String, source: GranolaFolder) -> Task<Void, Never>? {
        guard isUsable, project(folder) != nil, !source.id.isEmpty else { return nil }
        do {
            try updateProjectFile(folder) { text, _ in
                var connection = ProjectGranolaFolder.read(from: text).flatMap { $0.folderID == source.id ? $0 : nil }
                    ?? ProjectGranolaFolder(folderID: source.id, name: source.name)
                connection.name = source.name
                connection.enabled = true
                connection.revision = UUID().uuidString
                return try ProjectGranolaFolder.setting(connection, in: text)
            }
            projectGranolaFolders.cancel(folder)
            return syncProjectGranolaFolders(force: true, only: folder).first
        } catch { report(error, title: "Couldn't Link Granola Folder"); return nil }
    }

    func unlinkProjectGranolaFolder(_ folder: String) {
        guard isUsable else { return }
        do {
            try updateProjectFile(folder) { text, _ in
                guard var connection = ProjectGranolaFolder.read(from: text) else { return text }
                connection.enabled = false
                connection.revision = UUID().uuidString
                return try ProjectGranolaFolder.setting(connection, in: text)
            }
            projectGranolaFolders.cancel(folder)
        } catch { report(error, title: "Couldn't Unlink Granola Folder") }
    }

    @discardableResult
    func syncProjectGranolaFolders(force: Bool = false, only folder: String? = nil) -> [Task<Void, Never>] {
        projectGranolaFolders.start(self, force: force, only: folder)
    }

    enum ProjectGranolaEntry {
        case ready(GranolaLedger.Entry), skipped, downloading, failed
    }

    /// Existing notes are linked as they are, including ones imported on another device.
    func projectGranolaEntry(_ note: GranolaNoteSummary, shared: SharedMeetingIndex?,
                             canContinue: @escaping () -> Bool) async -> ProjectGranolaEntry {
        guard canContinue(), let store else { return .failed }
        let known = granola.ledger.entries[note.id]
        if known?.tombstone == true || known?.path.hasPrefix(GroupID.trash + "/") == true { return .skipped }
        // A move updates shared identity before this device's ledger. The old filename can
        // even have been reused for an unrelated note, so consult the shared path first.
        guard let shared else { return .downloading }
        if let path = shared.meetings[note.id] {
            if path.hasPrefix(GroupID.trash + "/") { return .skipped }
            switch store.notePresence(path) {
            case .present:
                do { return .ready(try granola.adoptExistingFolderMeeting(note, path: path)) }
                catch { return .failed }
            case .downloading: return .downloading
            case .absent: return .failed
            }
        }
        if let known, known.isMeetingNote || !known.hash.isEmpty {
            switch store.notePresence(known.path) {
            case .present: return .ready(known)
            case .downloading: return .downloading
            case .absent: return .failed
            }
        }
        guard await granola.meetingEntry(forNoteID: note.id) != nil, canContinue() else { return .failed }
        switch await materializeMeeting(id: note.id, addTo: nil, openWhenReady: false, background: true, canContinue: canContinue) {
        case .ready(let entry): return .ready(entry)
        case .failed: return .failed
        }
    }

    /// One coordinated write merges source history and its entry into the latest index. A user
    /// removing that entry afterwards leaves its handled ID, so the next poll cannot put it back.
    /// `alias` is the listing's own id of an entry resolved through search: both become handled,
    /// and the entry is added only when `id` was not handled before.
    func recordProjectGranolaNote(_ id: String, alias: String? = nil, entry: GranolaLedger.Entry?, folder: String,
                                  source: ProjectGranolaFolder, canContinue: () -> Bool) throws {
        guard canContinue() else { return }
        let ids = Set([id] + [alias].compactMap { $0 })
        try updateProjectFile(folder, background: true) { text, path in
            guard canContinue(), var live = ProjectGranolaFolder.read(from: text), live.enabled,
                  live.folderID == source.folderID, live.revision == source.revision,
                  !ids.isSubset(of: live.handledNoteIDs) else { return text }
            let isNew = !live.handledNoteIDs.contains(id)
            live.handledNoteIDs.formUnion(ids)
            var next = text
            if isNew, let entry, live.removedPaths.isDisjoint(with: entry.allPaths.union(entry.webURL.map { [$0] } ?? [])),
               !ProjectFile.parse(text, path: path).entries.contains(where: { entry.allPaths.contains($0.target) }) {
                next = ProjectFile.adding(title: entry.title, target: entry.path, section: .meetings, to: next, path: path)
            }
            return try ProjectGranolaFolder.setting(live, in: next)
        }
    }
}
