import Foundation

/// Where Save PDF to… puts a package's annotated PDF: a library folder ("" is the root, “No Folder”) or a project.
enum MarkupPDFDestination: Hashable, Identifiable, Sendable {
    case folder(String)
    case project(String)

    var id: String {
        switch self {
        case .folder(let path): "folder\u{1}" + path
        case .project(let folder): "project\u{1}" + folder
        }
    }

    init(_ saved: MarkupSavedPDF) {
        self = saved.kind == .folder ? .folder(saved.target) : .project(saved.target)
    }

    /// The saved record when `saved` is this destination's.
    func matches(_ saved: MarkupSavedPDF?) -> Bool {
        guard let saved else { return false }
        return MarkupPDFDestination(saved) == self
    }
}

/// "Saved to Research", shown for a few seconds beside the package it names (the annotator and
/// its inbox row), the way a project's file adds report in its status line.
struct MarkupNotice: Equatable {
    var packageID: String
    var text: String
}

extension AppModel {
    /// What a destination is called: a folder by its last component (“No Folder” for the root), a
    /// project by its name.
    func markupDestinationName(_ destination: MarkupPDFDestination) -> String {
        switch destination {
        case .folder(let path): GroupID.isNoFolder(path) ? GroupID.noFolderName : (path as NSString).lastPathComponent
        case .project(let folder): projectName(folder)
        }
    }

    /// The saved PDF's name: a document's title; a note copy's note title (its file name is a
    /// slug), else the file name.
    func markupPDFTitle(_ package: MarkupPackage) -> String {
        guard !package.isDocument else { return package.displayTitle }
        let title = scannedNote(package.notePath)?.title ?? ""
        return title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? package.displayTitle : title
    }

    /// The package's last destination, while it still exists.
    func lastMarkupDestination(_ package: MarkupPackage) -> MarkupPDFDestination? {
        guard let saved = package.savedPDF else { return nil }
        let destination = MarkupPDFDestination(saved)
        switch destination {
        case .folder(let path): return path.isEmpty || allFolders.contains { $0.path == path } ? destination : nil
        case .project(let folder): return project(folder) != nil ? destination : nil
        }
    }

    /// Save PDF to…: the package's pages with their saved ink as one PDF (the export Share uses),
    /// written as "<title>.pdf" into a folder or added to a project (`addFilesToProject`). Saving
    /// the same package to the same place again replaces the file it wrote there; an unrelated
    /// file of that name gets a numbered name. The caller saves the ink first. Remembers the
    /// destination on the package and returns the confirmation ("Saved to Research").
    @discardableResult
    func saveAnnotatedPDF(_ package: MarkupPackage, to destination: MarkupPDFDestination) async throws -> String {
        guard isUsable, let store else { throw AnnotateImportError.noLibrary }
        guard let item = markup.shareItem(package) else { throw CocoaError(.fileNoSuchFile) }
        let data = try await Task.detached(priority: .userInitiated) { try await item.pdfData() }.value
        guard isUsable, self.store?.root == store.root else { throw AnnotateImportError.noLibrary }
        let name = MarkupExport.savedFileName(markupPDFTitle(package))
        let previous = destination.matches(package.savedPDF) ? package.savedPDF?.file : nil
        let path: String
        switch destination {
        case .folder(let folder):
            path = try await Task.detached(priority: .userInitiated) {
                try store.writeSavedPDF(data, name: name, inFolder: folder, replacing: previous)
            }.value
        case .project(let folder):
            guard project(folder) != nil else { throw LibraryError.notFound("Project") }
            if let previous, project(folder)?.entries.contains(where: { $0.target == previous }) == true,
               let url = store.anyURL(previous), FileManager.default.fileExists(atPath: url.path) {
                // Already listed in the project: the file is replaced in place, its entry kept.
                path = try await Task.detached(priority: .userInitiated) {
                    try store.writeSavedPDF(data, name: name, inFolder: folder, replacing: previous)
                }.value
            } else {
                let staging = FileManager.default.temporaryDirectory
                    .appendingPathComponent("EC Pad Save \(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: staging) }
                let file = staging.appendingPathComponent(name)
                try data.write(to: file, options: .atomic)
                guard let added = await addFilesToProjectReturningPaths(folder: folder, urls: [file]).first else {
                    throw LibraryError.io(projectFileStatus[folder] ?? "Couldn't add the PDF to the project.")
                }
                path = added
            }
        }
        recordOwnWrite(path)
        let kind: MarkupSavedPDF.Kind
        let target: String
        switch destination {
        case .folder(let folder): kind = .folder; target = folder
        case .project(let folder): kind = .project; target = folder
        }
        try markup.recordSavedPDF(MarkupSavedPDF(kind: kind, target: target, file: path), for: package)
        scheduleRefresh()
        let text = "Saved to \(markupDestinationName(destination))"
        markup.show(MarkupNotice(packageID: package.id, text: text))
        return text
    }

    /// A PDF in a library folder (Save PDF to…) in the detail: the project file viewer (PDFKit,
    /// Annotate on iPhone and iPad).
    func openFolderPDF(_ file: Project.File) {
        openProjectItem(folderPDFItem(file))
    }

    /// A folder's PDF (or a picture with no folder) as the item the project file viewer shows.
    func folderPDFItem(_ file: Project.File) -> ProjectItem {
        let folder = (file.path as NSString).deletingLastPathComponent
        return ProjectItem(type: .file, title: (file.name as NSString).deletingPathExtension, target: file.path,
                           subtitle: ListedFile.kind(of: file.name)?.label ?? "PDF", date: file.modified,
                           kind: .research, folder: folder)
    }

    /// The PDFs kept in `folder` (Save PDF to…), by name.
    func folderPDFs(in folder: String) -> [Project.File] {
        snapshot.folderPDFs.filter { ($0.path as NSString).deletingLastPathComponent == folder }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
