import Foundation

/// What “All” does with a file brought in from outside (Open In, Share, a drop on All;
/// 2026-11-18): Markdown or plain text becomes a note, a PDF or picture is kept as a file at the
/// root. Nil for a file EC Pad can't show (no “All” is offered for it); a book goes to Books.
enum AllUpload: Equatable {
    case note, file

    init?(name: String) {
        switch ListedFile.kind(of: name) {
        case .text: self = .note
        case .pdf, .picture: self = .file
        case .book, nil: return nil
        }
    }
}

/// Opening a file a note list shows among its notes (`ListedFile`, 2026-11-18), and bringing one
/// in to All.
extension AppModel {
    /// The item the detail shows for `file`: a project's file as its project lists it (the same
    /// preview, saved marks and pen); any other as a folder's PDF is shown.
    func listedFileItem(_ file: ListedFile) -> ProjectItem {
        if let folder = file.project, let item = projectItems(folder).first(where: { $0.target == file.path }) { return item }
        return folderPDFItem(file.file)
    }

    /// Opens `file` from the list: a book in the reader; anything else in the detail, as its
    /// project or folder shows it, the list staying where it is (the iPhone pushes it over the
    /// list, so Back returns there, not to the project).
    func openListedFile(_ file: ListedFile) {
        if file.kind == .book { openBook(file.path); return }
        openProjectItem(listedFileItem(file))
    }

    /// The detail shows `file` (its row is drawn selected).
    func isListedFileShown(_ file: ListedFile) -> Bool {
        file.kind == .book ? books.reader?.path == file.path : projectPreview?.target == file.path
    }

    /// Brings an outside file into All (`AllUpload`) and shows it: Markdown or plain text becomes a
    /// note at the root (its text as it is, named from the file name, `-2`… when taken) and opens;
    /// a PDF or picture is copied to the root (` 2`… when taken; `LibraryStore.copyFileToRoot`)
    /// and shown in the detail. The source is only read. Returns the new library path.
    @discardableResult
    func addFileToAll(_ url: URL) async throws -> String {
        guard isUsable, let store else { throw AnnotateImportError.noLibrary }
        guard let upload = AllUpload(name: url.lastPathComponent) else { throw ProjectFileCopyError.unreadable(url.lastPathComponent) }
        switch upload {
        case .note:
            let title = url.deletingPathExtension().lastPathComponent
            let path = try await Task.detached(priority: .userInitiated) { () throws -> String in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let text = String(decoding: try MaterializedFile.read(url), as: UTF8.self)
                return try store.createSheet(in: GroupID.inbox, content: text, title: title)
            }.value
            guard isUsable, self.store?.root == store.root else { throw AnnotateImportError.noLibrary }
            recordOwnWrite(path)
            openFromDrawer(path)
            Task { await refresh() }
            return path
        case .file:
            let copy = try await Task.detached(priority: .userInitiated) { try store.copyFileToRoot(url) }.value
            guard isUsable, self.store?.root == store.root else { throw AnnotateImportError.noLibrary }
            recordOwnWrite(copy.path)
            // Listed first, so the viewer finds it (`projectFileMetadata`).
            await refresh()
            let file = projectFileMetadata(copy.path) ?? Project.File(path: copy.path, size: 0, modified: Date())
            openFolderPDF(file)
            return copy.path
        }
    }

    /// Where a Finder file dropped on the Mac's sidebar background or note list goes: the root
    /// while the list shows All (or Home), as Open In's “All”; nil (refused) while it shows a
    /// folder or a project, whose own targets take files as before.
    var fileDropGroup: String? {
        switch listContent {
        case .home: GroupID.inbox
        case .notes where scope == .all: GroupID.inbox
        default: nil
        }
    }

    /// Finder files dropped while All is shown (`fileDropGroup`): each comes into All
    /// (`addFileToAll`), a book goes to Books; one EC Pad can't show is left out, and what didn't
    /// come in is said in one alert.
    func addDroppedFilesToAll(_ providers: [NSItemProvider]) async {
        let imported = await ProjectFileImport.load(providers)
        defer { ProjectFileImport.cleanUp(imported.files) }
        var failures = imported.failures.map(\.message)
        for file in imported.files {
            let name = file.url.lastPathComponent
            do {
                if BookStore.isBookFile(name) { openBook(try await importBook(from: file.url)) }
                else if AllUpload(name: name) != nil { try await addFileToAll(file.url) }
                else { failures.append("EC Pad can't show \(name).") }
            } catch { failures.append(error.localizedDescription) }
        }
        if !failures.isEmpty { report(LibraryError.io(failures.joined(separator: "\n")), title: "Couldn't Add Files") }
    }
}
