import Foundation

/// Share Project…'s sheet: the package being built off the main actor, then ready to hand to the
/// system share UI, or why it couldn't be (shown as an alert over the sheet).
struct ProjectShareRequest: Identifiable, Equatable {
    enum State: Equatable {
        case preparing
        case ready(URL, ProjectShare.Summary)
        case failed(String)
    }
    let id = UUID()
    let folder: String
    let name: String
    var state: State = .preparing
}

/// A shared project opened here (Open With, AirDrop, Messages, Mail, a drop, Add Files…): read
/// and checked, nothing written until Add Project.
struct IncomingProjectPackage: Identifiable, Equatable {
    let id = UUID()
    /// The app's own copy in its temporary folder (removed after Add and Cancel).
    let copy: URL
    /// The iOS inbox copy the system handed over (removed after Add and Cancel); nil otherwise.
    let inboxCopy: URL?
    let incoming: ProjectShare.Incoming
    let archive: ZipArchive
    /// Add Project failed: the sheet's alert says so; OK closes it.
    var failure: String?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.failure == rhs.failure }
}

extension AppModel {
    // MARK: Sending

    /// What `folder` sends: every item its page shows as live, in `project.md`'s order, the files
    /// and Claude Code notes shown without a line, and My Doc; the rest is counted as left out.
    func projectSharePlan(_ folder: String) -> ProjectShare.Plan? {
        guard let project = project(folder) else { return nil }
        let items = projectItems(folder)
        let live = Dictionary(items.filter { $0.state == .live }.map { ($0.target, $0) }, uniquingKeysWith: { first, _ in first })
        let claude = claudeWrittenPaths
        var plan = ProjectShare.Plan(name: project.name, description: project.description, status: project.status, people: project.people)
        var listed = Set<String>()
        for entry in project.itemEntries {
            listed.insert(entry.target)
            guard let item = live[entry.target] else { plan.leftOut += 1; continue }
            let shared: ProjectShare.Plan.Item
            switch item.type {
            case .note, .meeting, .voice:
                shared = .note(.init(path: item.target, claudeMade: claude.contains(item.target)))
            case .passage:
                let (path, day) = JournalPassages.split(item.target)
                guard let day else { plan.leftOut += 1; continue }
                shared = .note(.init(path: path, day: day, claudeMade: claude.contains(path)))
            case .link: shared = .link(item.target)
            case .file: shared = .file(item.target)
            case .claudeCode: shared = .claudeCode(item.target)
            case .synthesis, .debate: continue
            }
            plan.entries.append(.init(section: entry.section, title: entry.title, detail: entry.detail, tags: entry.tagsOverride, item: shared))
        }
        for item in items where item.state == .live && !listed.contains(item.target) {
            if item.type == .file { plan.unlistedFiles.append(item.target) }
            if item.type == .claudeCode { plan.unlistedClaudeCode.append(item.target) }
        }
        let index = sheetIndex
        let myDoc = ProjectMasterDocs.myDocPath(project: project, livePaths: index.livePaths)
        if index.live[myDoc] != nil {
            plan.myDoc = myDoc == project.generatedMyDocPath ? .generated(myDoc)
                : .note(.init(path: myDoc, claudeMade: claude.contains(myDoc)))
        }
        return plan
    }

    /// Share Project…: the sheet opens at once and the package is built off the main actor from
    /// what is saved (the open notes are saved first).
    func shareProject(_ folder: String) {
        guard isUsable, let store, let project = project(folder) else { return }
        flushSave()
        flushBesideSave()
        guard let plan = projectSharePlan(folder) else { return }
        let request = ProjectShareRequest(folder: folder, name: project.name)
        projectShare = request
        projectShareTask?.cancel()
        let app = ProjectShare.appBuild
        projectShareTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<(URL, ProjectShare.Summary), Error> in
                Result { let url = try ProjectShare.outgoingURL(name: plan.name); return (url, try ProjectShare.write(plan, store: store, to: url, app: app)) }
            }.value
            guard let self, !Task.isCancelled, self.projectShare?.id == request.id else { return }
            switch result {
            case .success(let (url, summary)):
                self.projectShare?.state = .ready(url, summary)
                ProjectShare.log.notice("Share Project built a package: \(summary.counts.notes, privacy: .public) notes, \(summary.counts.links, privacy: .public) links, \(summary.counts.files, privacy: .public) files, \(summary.pictures, privacy: .public) pictures, \(summary.leftOut, privacy: .public) left out.")
            case .failure(let error):
                ProjectShare.log.error("Share Project failed: \(ProjectShare.errorKind(error), privacy: .public).")
                self.projectShare?.state = .failed(Self.projectShareMessage(error))
            }
        }
    }

    /// The alert's words for a package that couldn't be built.
    static func projectShareMessage(_ error: Error) -> String {
        switch error as? ProjectShare.Failure {
        case .downloading(let count)?:
            "\(count) \(count == 1 ? "item is" : "items are") still downloading from iCloud. Try again in a moment."
        case .tooLarge?:
            "This project is too large to share as one file: over 1 GB in all, or a file over 256 MB."
        default:
            "The project couldn't be packed: \(error.localizedDescription)"
        }
    }

    /// Cancel (or the share sheet closed): the package built for it goes.
    func closeProjectShare() {
        projectShareTask?.cancel()
        projectShareTask = nil
        if case .ready(let url, _)? = projectShare?.state { removeTemporary(url.deletingLastPathComponent()) }
        projectShare = nil
    }

    // MARK: Receiving

    var incomingProjectPackage: IncomingProjectPackage? { incomingProjectPackages.first }

    /// A shared project handed to the app: read off the main actor, then “Add “<name>”?”.
    func receiveProjectPackage(_ url: URL, inboxCopy: URL?) {
        Task { @MainActor [weak self] in await self?.readProjectPackage(url, inboxCopy: inboxCopy) }
    }

    /// Copies the package (at once, under its security scope) and reads it as untrusted input;
    /// one alert when it can't be read, nothing written to the library either way.
    @discardableResult
    func readProjectPackage(_ url: URL, inboxCopy: URL?) async -> Bool {
        let result = await Task.detached(priority: .userInitiated) { () -> Result<(URL, ProjectShare.Incoming, ZipArchive), Error> in
            let copy: URL
            do { copy = try ProjectShare.copyIncoming(url) } catch { return .failure(error) }
            do {
                let (incoming, archive) = try ProjectShare.read(copy)
                return .success((copy, incoming, archive))
            } catch {
                do { try FileManager.default.removeItem(at: copy.deletingLastPathComponent()) } catch {
                    ProjectShare.log.error("Couldn't remove a shared project's copy: \(ProjectShare.errorKind(error), privacy: .public).")
                }
                return .failure(error)
            }
        }.value
        switch result {
        case .failure(let error):
            ProjectShare.log.error("A shared project couldn't be read: \(ProjectShare.errorKind(error), privacy: .public).")
            if let inboxCopy { removeInboxCopy(inboxCopy) }
            errorTitle = "Couldn't Open Shared Project"
            if case .newerFormat? = error as? ProjectShare.Failure {
                errorMessage = "This project was shared from a newer JC Pad. Update JC Pad, then open it again."
            } else {
                errorMessage = "This project couldn't be read. Ask for it to be shared again."
            }
            return false
        case .success(let (copy, incoming, archive)):
            incomingProjectPackages.append(IncomingProjectPackage(copy: copy, inboxCopy: inboxCopy, incoming: incoming, archive: archive))
            ProjectShare.log.notice("A shared project was read: \(incoming.counts.notes, privacy: .public) notes, \(incoming.counts.links, privacy: .public) links, \(incoming.counts.files, privacy: .public) files.")
            presentIncomingProjectIfPossible()
            return true
        }
    }

    func presentIncomingProjectIfPossible() {
        showIncomingProjectPackage = isUsable && incomingProjectPackage != nil
    }

    /// Add Project: a new project (the library's unique-name rule), its notes where a project's new
    /// notes go, its files and Claude Code notes in its folder, `project.md` rebuilt from what the
    /// package's says, Claude's notes marked Claude's; then it opens. Any failure removes what was
    /// made. Returns the new project's folder.
    @discardableResult
    func addIncomingProject(_ request: IncomingProjectPackage) async -> String? {
        guard isUsable, let store, incomingProjectPackage?.id == request.id, incomingProjectPackageAddingID == nil else { return nil }
        incomingProjectPackageAddingID = request.id
        defer { incomingProjectPackageAddingID = nil }
        let noteFolder = projectNoteFolder
        let folder: String
        do { folder = try store.createProject(name: request.incoming.name) } catch {
            return failIncomingProject(request, error)
        }
        let incoming = request.incoming, archive = request.archive
        let result = await Task.detached(priority: .userInitiated) {
            Result { try ProjectShare.install(incoming, from: archive, store: store, project: folder, noteFolder: noteFolder) }
        }.value
        let installed: ProjectShare.Installed
        switch result {
        case .success(let done): installed = done
        case .failure(let error):
            await removeUnfinishedProject(folder, created: [], store: store)
            return failIncomingProject(request, error)
        }
        await refresh()
        do {
            guard isUsable else { throw LibraryError.cannotModify("a locked library") }
            try updateProjectFile(folder) { current, path in
                ProjectShare.projectText(incoming, installed: installed, current: current, path: path)
            }
        } catch {
            await removeUnfinishedProject(folder, created: installed.created, store: store)
            return failIncomingProject(request, error)
        }
        for path in installed.claudeMade { markClaudeWritten(path, true) }
        ProjectShare.log.notice("A shared project was added: \(installed.paths.count, privacy: .public) files, \(installed.claudeMade.count, privacy: .public) Claude notes.")
        finishIncomingProject(request)
        openProject(folder)
        if usesPhoneStack { phoneShowList() }
        return folder
    }

    /// Cancel: nothing was written; the copies go.
    func cancelIncomingProject(_ request: IncomingProjectPackage) {
        guard incomingProjectPackageAddingID == nil, incomingProjectPackages.contains(where: { $0.id == request.id }) else { return }
        finishIncomingProject(request)
    }

    private func failIncomingProject(_ request: IncomingProjectPackage, _ error: Error) -> String? {
        ProjectShare.log.error("A shared project couldn't be added: \(ProjectShare.errorKind(error), privacy: .public).")
        if let index = incomingProjectPackages.firstIndex(where: { $0.id == request.id }) {
            let reason = (error as? LocalizedError)?.errorDescription.map { ": " + $0 } ?? ""
            incomingProjectPackages[index].failure = "Nothing was added to your library\(reason)."
        }
        return nil
    }

    private func removeUnfinishedProject(_ folder: String, created: [ProjectFileCopy], store: LibraryStore) async {
        await Task.detached(priority: .userInitiated) {
            ProjectShare.undo(created, store: store)
            do { try store.removeUnfinishedProject(folder) } catch {
                ProjectShare.log.error("Couldn't remove an unfinished shared project: \(ProjectShare.errorKind(error), privacy: .public).")
            }
        }.value
        await refresh()
    }

    private func finishIncomingProject(_ request: IncomingProjectPackage) {
        incomingProjectPackages.removeAll { $0.id == request.id }
        removeTemporary(request.copy.deletingLastPathComponent())
        if let inbox = request.inboxCopy { removeInboxCopy(inbox) }
        showIncomingProjectPackage = false
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.presentIncomingProjectIfPossible()
        }
    }

    /// An iOS inbox copy is removed only while it is still under this app's Documents/Inbox.
    private func removeInboxCopy(_ url: URL) {
        guard Self.isOwnedInboxCopy(url) else { return }
        removeTemporary(url)
    }

    private func removeTemporary(_ url: URL) {
        do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {
        } catch {
            ProjectShare.log.error("Couldn't remove a shared project's temporary file: \(ProjectShare.errorKind(error), privacy: .public).")
        }
    }
}
