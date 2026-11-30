import Foundation
import OSLog

private let projectDocLog = Logger(subsystem: "com.eddie.ecpad", category: "link-import")

/// A link a project imports as a note instead of listing it: a Google Doc (2026-11-12) or a Notion
/// page (2026-11-13). Its page is never read as a web page (Google's “enable JavaScript” notice,
/// Notion's app shell), summarized or shown; it is imported through Import to Annotate's code.
enum ProjectImportLink: Equatable {
    case googleDoc, notion

    init?(_ link: String) {
        if GoogleWorkspaceLink(link) == .document { self = .googleDoc }
        else if NotionClient.pageID(fromLink: link) != nil { self = .notion }
        else { return nil }
    }

    /// What the project's status line and the link's card say while it imports.
    var progress: String { (self == .googleDoc ? AnnotateImportSheet.Work.googleDoc : .notion).progress }

    /// Why it stayed a link: the reasons its link item's description line keeps. Anything else is
    /// said once, on the project's status line.
    var reasons: [AnnotateImportError] {
        switch self {
        case .googleDoc: [.docNotShared, .docPublished, .docFailed, .emptyDoc, .offline]
        case .notion: [.noNotionToken, .notionToken, .notShared, .emptyPage, .offline]
        }
    }

    /// `text` is one of `reasons`, word for word (what the link item shows of its description;
    /// any other description there, such as a summary of the page's shell, is not shown).
    func isReason(_ text: String) -> Bool { reasons.contains { $0.errorDescription == text } }

    /// The link's card, when nothing is downloading and nothing failed.
    var cardLine: String {
        switch self {
        case .googleDoc: "This Google Doc can be imported as a note."
        case .notion: "This Notion page can be imported as a note."
        }
    }

    var importHelp: String {
        switch self {
        case .googleDoc: "Makes this Doc a note in the project, in place of the link"
        case .notion: "Makes this Notion page a note in the project, in place of the link"
        }
    }
}

/// A Google Doc or a Notion page given to a project: Add Link…, the box's “Add link”, a link
/// dropped on the project (Mac), and Import as Note on its link item already in a project. It is
/// imported through Import to Annotate's code (`writeGoogleDocNote`: Google's Markdown export,
/// link-shared Docs only; `writeNotionNote`: the Notion API with the token in Settings › Notion,
/// pages shared with that integration only; both one way), the note goes where a project's new
/// notes go (`projectNoteFolder`), it is listed like a new project note, and it opens as one does
/// on that device. A page that can't be imported stays a link item saying why, in the import's words.
extension AppModel {
    /// What an import into `folder` is known by while it runs: the Doc's or page's id, else the link.
    static func projectDocImportKey(folder: String, link: String) -> String {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .document(let id) = GoogleDocs.parse(trimmed) { return folder + "\u{1}" + id }
        if let id = NotionClient.pageID(fromLink: trimmed) { return folder + "\u{1}" + id }
        return folder + "\u{1}" + trimmed
    }

    /// The Doc or page at `link` is importing into `folder`.
    func isImportingProjectDoc(folder: String, link: String) -> Bool {
        projectDocImports.contains(Self.projectDocImportKey(folder: folder, link: link))
    }

    /// `addWebLink` for a Google Docs or Notion link: imported as a note listed in `folder`, then
    /// shown; while it imports the project's status line says so. The same Doc or page added again
    /// while it imports is ignored; added later, it is a fresh copy. If the import fails, the link is
    /// listed as before (never read as a page or summarized) with the reason as its description,
    /// and the status line says it; a link item for it already there is left as it is. Tests await
    /// `webTitleTask`.
    func addImportedLink(_ kind: ProjectImportLink, folder: String, url: String) {
        let key = Self.projectDocImportKey(folder: folder, link: url)
        guard isUsable, project(folder) != nil, projectDocImports.insert(key).inserted else { return }
        showProjectFileStatus(kind.progress, folder: folder, untilReplaced: true)
        webTitleTask = Task { [weak self] in
            guard let self else { return }
            defer { self.projectDocImports.remove(key) }
            // An earlier link item for this very address goes once the note is listed.
            let listed = self.project(folder)?.entries.contains { $0.type == .link && $0.target == url } == true
            do {
                let note = try await self.importIntoProject(kind, folder: folder, link: url, replacing: listed ? url : nil)
                self.showImportedProjectNote(note, folder: folder)
            } catch {
                let failure = AnnotateImportError.from(error)
                projectDocLog.error("A \(String(describing: kind), privacy: .public) link added to a project stayed a link: \(String(describing: failure), privacy: .public).")
                self.showProjectFileStatus(failure.localizedDescription, folder: folder)
                guard !listed, self.project(folder) != nil else { return }
                let reason = kind.reasons.contains(failure) ? failure.errorDescription : nil
                do {
                    try self.updateProjectFile(folder) { text, path in
                        let added = ProjectFile.adding(title: ProjectLinks.webTitle(url), target: url, section: .links, to: text, path: path)
                        guard let reason else { return added }
                        return ProjectFile.describing(target: url, detail: reason, in: added, path: path)
                    }
                } catch { self.report(error, title: "Couldn't Add to Project") }
            }
        }
    }

    /// Import as Note (a Doc's or Notion page's link item): it becomes a note listed in the project
    /// and the link item goes, in one write of `project.md` (the note's last line keeps the link);
    /// the note then opens. Nil when it was imported (or is already importing); else why not, and
    /// nothing in the project changed.
    @discardableResult
    func importLinkItemAsNote(_ item: ProjectItem) async -> AnnotateImportError? {
        guard item.type == .link, let kind = ProjectImportLink(item.target) else { return .unsupportedLink }
        guard let folder = projectListingLink(item.target) else { return nil }
        let key = Self.projectDocImportKey(folder: folder, link: item.target)
        guard isUsable, projectDocImports.insert(key).inserted else { return nil }
        defer { projectDocImports.remove(key) }
        showProjectFileStatus(kind.progress, folder: folder, untilReplaced: true)
        do {
            let note = try await importIntoProject(kind, folder: folder, link: item.target, replacing: item.target)
            showImportedProjectNote(note, folder: folder)
            return nil
        } catch {
            let failure = AnnotateImportError.from(error)
            projectDocLog.error("Import as Note failed: \(String(describing: failure), privacy: .public).")
            showProjectFileStatus(failure.localizedDescription, folder: folder)
            return failure
        }
    }

    /// The project a link item belongs to: the one shown when it lists `link`, else the first that does.
    func projectListingLink(_ link: String) -> String? {
        func lists(_ project: Project) -> Bool { project.entries.contains { $0.type == .link && $0.target == link } }
        if let shown = scope.projectPath, let project = project(shown), lists(project) { return shown }
        return snapshot.projects.first(where: lists)?.folder
    }

    /// The Doc or page as a new note in `projectNoteFolder`, listed in `folder` under its default
    /// kind in one write that also takes the link item `replacing` off.
    private func importIntoProject(_ kind: ProjectImportLink, folder: String, link: String,
                                   replacing: String?) async throws -> (path: String, title: String) {
        let note: (path: String, title: String)
        switch kind {
        case .googleDoc: note = try await writeGoogleDocNote(link: link, into: projectNoteFolder)
        case .notion: note = try await writeNotionNote(link: link, into: projectNoteFolder)
        }
        do {
            try updateProjectFile(folder) { text, path in
                let rest = replacing.map { ProjectFile.removing(target: $0, from: text, path: path) } ?? text
                return ProjectFile.adding(title: note.title, target: note.path,
                                          section: .of(path: note.path, project: folder), to: rest, path: path)
            }
            // Made in the project: never filed elsewhere.
            projectSuggestions.settle(note.path)
        } catch { report(error, title: "Couldn't Add to Project") }
        projectDocLog.notice("A \(String(describing: kind), privacy: .public) link was imported into a project.")
        return note
    }

    /// The new note opens like a new project note: the project stays the list, the note beside it
    /// (the iPhone pushes it).
    private func showImportedProjectNote(_ note: (path: String, title: String), folder: String) {
        showProjectFileStatus("Added \(note.title)", folder: folder)
        if scope != .project(folder) { openProject(folder) }
        selectedSheet = note.path
        if usesPhoneStack { phoneShowDetail() }
        Task { await refresh() }
    }
}
