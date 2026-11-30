import Foundation

/// A file a note list shows among its notes, by date like a note (2026-11-18, Eddie: “any note
/// that I upload, including a PDF, should go to all”): in All, the PDFs, books and pictures with no
/// folder and every project's own files EC Pad shows (PDFs, pictures, Markdown and plain text);
/// in a folder's list, that folder's PDFs and books. Still not a note: not counted, searched, read
/// by Library AI or filed by Claude. Pure.
struct ListedFile: Identifiable, Equatable {
    enum Kind: Equatable {
        case pdf, picture, book, text

        /// The row's quiet kind label.
        var label: String {
            switch self {
            case .pdf: "PDF"
            case .picture: "Picture"
            case .book: "Book"
            case .text: "Text"
            }
        }
    }

    let file: Project.File
    let kind: Kind
    /// The project it belongs to (`Projects/<name>`); nil for a file in a folder or with none.
    let project: String?
    /// Where it sorts among the notes: when its project recorded adding it (a copy keeps the
    /// source's file dates, so a file just added would sort by its old date), else its file's date.
    let date: Date

    var id: String { "file/" + file.path }
    var path: String { file.path }
    var title: String { (file.name as NSString).deletingPathExtension }

    /// What EC Pad shows of a file named `name`; nil for any other file.
    static func kind(of name: String) -> Kind? {
        if BookStore.isBookFile(name) { return .book }
        switch AnnotatableFile.kind(of: name) {
        case .pdf: return .pdf
        case .picture: return .picture
        case nil: break
        }
        return ["md", "markdown", "txt"].contains((name as NSString).pathExtension.lowercased()) ? .text : nil
    }
}

enum ListedFiles {
    /// The files in `folders` (a folder's list: its own; All: the root and the Inbox folder, which
    /// have no folder), then in All (`projects` non-nil) every project's PDFs, pictures and text
    /// files. A no-folder picture a no-folder note shows (`![](name)`) belongs to that note and is
    /// left out. `added`: the Date Added a project recorded for a file. Newest first.
    static func make(_ snapshot: LibrarySnapshot, folders: [String], projects: [Project]?,
                     added: (_ folder: String, _ path: String) -> Date?) -> [ListedFile] {
        var out: [ListedFile] = []
        if !folders.isEmpty {
            let wanted = Set(folders)
            func inFolder(_ file: Project.File) -> Bool { wanted.contains((file.path as NSString).deletingLastPathComponent) }
            for file in snapshot.folderPDFs where inFolder(file) { out.append(loose(file, .pdf)) }
            for file in snapshot.folderBooks where inFolder(file) { out.append(loose(file, .book)) }
            let pictures = snapshot.noFolderPictures.filter(inFolder)
            if !pictures.isEmpty {
                let shown = picturesShownByNotes(snapshot.sheets.filter { wanted.contains($0.group) })
                for file in pictures where !shown.contains(file.path) { out.append(loose(file, .picture)) }
            }
        }
        for project in projects ?? [] {
            for file in project.files {
                guard let kind = ListedFile.kind(of: file.name), kind != .book else { continue }
                let date = added(project.folder, file.path) ?? file.modified ?? file.created ?? .distantPast
                out.append(ListedFile(file: file, kind: kind, project: project.folder, date: date))
            }
        }
        return out.sorted { $0.date != $1.date ? $0.date > $1.date : $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private static func loose(_ file: Project.File, _ kind: ListedFile.Kind) -> ListedFile {
        ListedFile(file: file, kind: kind, project: nil, date: file.modified ?? file.created ?? .distantPast)
    }

    /// The library paths of the pictures `notes` show from their own folder.
    private static func picturesShownByNotes(_ notes: [SheetMeta]) -> Set<String> {
        var paths = Set<String>()
        for note in notes where NoteImages.mayContainImage(note.content) {
            for name in NoteImages.referencedNames(in: note.content) {
                paths.insert(note.group.isEmpty ? name : note.group + "/" + name)
            }
        }
        return paths
    }
}
