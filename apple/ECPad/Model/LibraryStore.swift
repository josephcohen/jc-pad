import Foundation
import Darwin
import os

enum ProjectFileCopyError: LocalizedError, Equatable {
    case unreadable(String)
    case tooLarge(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): "Couldn't read \(name)"
        case .tooLarge(let name): "\(name) is too large (200 MB limit)"
        }
    }
}

/// The file an import created. Its filesystem identity lets a failed batch roll back only the
/// exact file it wrote, never a different file that another process put at the same path later.
struct ProjectFileCopy: Sendable, Equatable {
    let path: String
    fileprivate let device: UInt64
    fileprivate let inode: UInt64
}

/// One library scan: its snapshot and, in memory only, the stat each note's metadata was read
/// with, so the next scan reuses the notes whose files are unchanged (`LibraryStore.scan(reusing:)`).
struct LibraryScan: Sendable {
    /// What identifies a file's bytes without reading them.
    struct Stamp: Equatable, Sendable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modified: timespec
        let created: timespec
        let dataless: Bool

        init(_ st: stat) {
            device = st.st_dev
            inode = st.st_ino
            size = st.st_size
            modified = st.st_mtimespec
            created = st.st_birthtimespec
            dataless = MaterializedFile.isDataless(flags: st.st_flags)
        }

        static func == (a: Stamp, b: Stamp) -> Bool {
            a.device == b.device && a.inode == b.inode && a.size == b.size && a.dataless == b.dataless
                && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
                && a.created.tv_sec == b.created.tv_sec && a.created.tv_nsec == b.created.tv_nsec
        }
    }

    var snapshot: LibrarySnapshot
    /// Library-relative path → the stat its metadata was read (or reused) with.
    var stamps: [String: Stamp] = [:]
    /// Notes whose metadata this scan built from the file (read, or found not downloaded).
    var notesRead = 0
}

/// The library on disk: a folder of groups (subfolders) and sheets (`.md` files).
///
/// Mirrors `src/lib/library.ts` exactly so the web and native apps can share one
/// folder: same title derivation, slug filenames, `untitled.md` renamed to the
/// slug on the first titled save, `.trash/` for deletions, dotfiles and
/// non-`.md` files ignored, and a path guard on every operation.
///
/// Every read and write goes through `NSFileCoordinator` (so iCloud Drive and
/// other coordinated writers never see a half-written file) and is bracketed by
/// `startAccessingSecurityScopedResource()` / `stop…`.
struct LibraryStore: Sendable {
    let root: URL
    private let accessRoot: URL
    private let isDataless: @Sendable (URL) -> Bool
    private let requestDownload: @Sendable (URL) -> Void

    init(root: URL, accessRoot: URL? = nil,
         isDataless: @escaping @Sendable (URL) -> Bool = { MaterializedFile.isDataless($0) },
         requestDownload: @escaping @Sendable (URL) -> Void = { MaterializedFile.requestDownload($0) }) {
        self.root = root.standardizedFileURL
        self.accessRoot = (accessRoot ?? root).standardizedFileURL
        self.isDataless = isDataless
        self.requestDownload = requestDownload
    }

    static let welcome = """
    # Welcome

    EC Pad is a quiet place to write.
    Every note is a plain Markdown file, and every folder is a real folder.

    """

    private var fm: FileManager { FileManager.default }
    private var trashURL: URL { root.appendingPathComponent(GroupID.trash, isDirectory: true) }

    // MARK: - Access + coordination

    /// Run `body` with the security scope open. Start/stop are reference counted, so nesting is fine.
    func withAccess<T>(_ body: () throws -> T) rethrows -> T {
        let started = accessRoot.startAccessingSecurityScopedResource()
        defer { if started { accessRoot.stopAccessingSecurityScopedResource() } }
        return try body()
    }

    private func coordinate(reading url: URL, _ body: (URL) throws -> Void) throws {
        try requireDownloaded(url)
        var coordError: NSError?
        var inner: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordError) { u in
            do { try requireDownloaded(u); try body(u) } catch { inner = error }
        }
        if let e = coordError ?? inner { throw e }
    }

    private func coordinate(writing url: URL, options: NSFileCoordinator.WritingOptions = [], _ body: (URL) throws -> Void) throws {
        var coordError: NSError?
        var inner: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: options, error: &coordError) { u in
            do { try body(u) } catch { inner = error }
        }
        if let e = coordError ?? inner { throw e }
    }

    private func coordinatedMove(_ src: URL, to dst: URL) throws {
        var coordError: NSError?
        var inner: Error?
        let c = NSFileCoordinator(filePresenter: nil)
        c.coordinate(writingItemAt: src, options: .forMoving, writingItemAt: dst, options: .forReplacing, error: &coordError) { a, b in
            do {
                try fm.moveItem(at: a, to: b)
                c.item(at: a, didMoveTo: b)
            } catch { inner = error }
        }
        if let e = coordError ?? inner { throw e }
    }

    private func coordinatedWrite(_ content: String, to url: URL, createOnly: Bool = false) throws {
        try coordinate(writing: url, options: createOnly ? [] : .forReplacing) { u in
            if createOnly {
                try Data(content.utf8).write(to: u, options: [.withoutOverwriting])
            } else {
                try replaceKeepingCreationDate(Data(content.utf8), at: u)
            }
        }
    }

    /// An atomic write swaps a new file in, which is born at the save: put the old file's
    /// creation date back on it (inside the caller's coordination), so a note keeps the day it
    /// was first written however often it is saved. A missing or unreadable date is left alone.
    private func replaceKeepingCreationDate(_ data: Data, at url: URL) throws {
        let created = (try? fm.attributesOfItem(atPath: url.path))?[.creationDate] as? Date
        try data.write(to: url, options: [.atomic])
        if let created { try? fm.setAttributes([.creationDate: created], ofItemAtPath: url.path) }
    }

    // MARK: - Paths

    /// Resolve a library-relative path and refuse anything that escapes the library.
    /// This is the single gate every filesystem operation goes through.
    func resolveSafe(_ rel: String) throws -> URL {
        guard !rel.contains("\0"), !rel.hasPrefix("/") else { throw LibraryError.invalidPath }
        let url = (rel.isEmpty ? root : root.appendingPathComponent(rel)).standardizedFileURL
        let base = root.path
        guard url.path == base || url.path.hasPrefix(base + "/") else { throw LibraryError.outsideLibrary }
        return url
    }

    private func rel(_ url: URL) -> String {
        let p = url.standardizedFileURL.path
        return p == root.path ? "" : String(p.dropFirst(root.path.count + 1))
    }

    private func sheetURL(_ rel: String) throws -> URL {
        let url = try resolveSafe(rel)
        guard url.pathExtension.lowercased() == "md" else { throw LibraryError.notASheet }
        return url
    }

    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    private func isDirectory(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
    }

    private static func isHidden(_ name: String) -> Bool { name.hasPrefix(".") }
    private static func isSheet(_ name: String) -> Bool { !isHidden(name) && name.lowercased().hasSuffix(".md") }

    /// Pick a free name `<base><ext>`, `<base>-2<ext>`, ... in `dir`.
    private func uniqueURL(in dir: URL, base: String, ext: String = ".md", ignoring: URL? = nil) -> URL {
        var i = 1
        while true {
            let candidate = dir.appendingPathComponent("\(base)\(i == 1 ? "" : "-\(i)")\(ext)")
            if candidate.standardizedFileURL == ignoring?.standardizedFileURL || !exists(candidate) { return candidate }
            i += 1
        }
    }

    /// An attachment cannot impersonate EC Pad's generated project files or disappear as a
    /// dotfile. Characters that can terminate a Markdown label/destination or add a line are
    /// replaced; all other human-readable characters (including spaces and brackets) stay.
    static func safeProjectAttachmentName(_ name: String) -> String {
        let wasHidden = name.hasPrefix(".")
        let visible = String(name.drop(while: { $0 == "." }))
        let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "<>\\%"))
        let cleaned = String(visible.unicodeScalars.map { unsafe.contains($0) ? Character("-") : Character($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = cleaned.isEmpty ? "File" : cleaned
        let master = candidate.caseInsensitiveCompare(ProjectMasterDocs.myFileName) == .orderedSame
        return wasHidden || master || ProjectClaudeFile.isReserved(candidate) ? "Attached \(candidate)" : candidate
    }

    private func entries(_ dir: URL) -> [URL] {
        (try? list(dir)) ?? []
    }

    private func list(_ dir: URL) throws -> [URL] {
        try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey], options: [])
    }

    /// Library diagnostics: counts, timings and error codes only, never names or content.
    static let log = Logger(subsystem: "com.eddie.ecpad", category: "library")

    /// What one scan saw, for the log, and the notes it may reuse from the scan before.
    private struct ScanTally {
        var folders = 0
        var unreadableFolders = 0
        var unreadableNotes = 0
        var pendingDownloads = 0
        /// EC Pad's own files (and iCloud's copies of them) left out of `Projects/`'s folders.
        var ownFiles = 0
        var firstError: NSError?
        /// The scan before: each note's metadata and the stat it was read with.
        var previous: [String: SheetMeta] = [:]
        var previousStamps: [String: LibraryScan.Stamp] = [:]
        /// This scan's stats, and how many notes it built from their files.
        var stamps: [String: LibraryScan.Stamp] = [:]
        var notesRead = 0

        mutating func failed(_ error: Error, folder: Bool) {
            if folder { unreadableFolders += 1 } else { unreadableNotes += 1 }
            if firstError == nil { firstError = error as NSError }
        }
    }

    // MARK: - Seeding

    /// Seed `Welcome/Welcome.md` when the library folder is empty (ignoring dotfiles).
    func seedIfEmpty() throws {
        try withAccess {
            if !exists(root) { try fm.createDirectory(at: root, withIntermediateDirectories: true) }
            let visible = entries(root).filter { !Self.isHidden($0.lastPathComponent) }
            guard visible.isEmpty else { return }
            let dir = root.appendingPathComponent("Welcome", isDirectory: true)
            try coordinate(writing: dir) { u in try fm.createDirectory(at: u, withIntermediateDirectories: true) }
            try coordinatedWrite(Self.welcome, to: dir.appendingPathComponent("Welcome.md"), createOnly: true)
        }
    }

    // MARK: - Scan

    /// Read the whole library: group tree plus metadata for every sheet.
    /// Throws when the library folder itself can't be listed, so an unreadable
    /// library is never mistaken for an empty one.
    func scan() throws -> LibrarySnapshot { try scan(reusing: nil).snapshot }

    /// A scan that reuses `previous`'s metadata (the same strings) for every note whose file is
    /// unchanged since: same device and inode (an atomic replace makes a new one), size,
    /// modification and creation dates, and still downloaded. Every other note is read.
    func scan(reusing previous: LibraryScan?) throws -> LibraryScan {
        try withAccess {
            let start = DispatchTime.now().uptimeNanoseconds
            Self.log.info("scan start")
            var tally = ScanTally()
            if let previous {
                let old = previous.snapshot
                tally.previous = Dictionary((old.sheets + old.trash + old.returnedContainers + Array(old.projectDocuments.values)).map { ($0.path, $0) },
                                            uniquingKeysWith: { first, _ in first })
                tally.previousStamps = previous.stamps
            }
            do {
                _ = try list(root)
            } catch {
                let e = error as NSError
                Self.log.error("scan failed: library folder unreadable (\(e.domain, privacy: .public) \(e.code, privacy: .public))")
                throw error
            }
            var sheets: [SheetMeta] = []
            var folderPDFs: [Project.File] = []
            var folderBooks: [Project.File] = []
            var noFolderPictures: [Project.File] = []
            let tree = buildGroup(root, name: "Inbox", into: &sheets, pdfs: &folderPDFs, books: &folderBooks,
                                  pictures: &noFolderPictures, tally: &tally)
            scanProjectMyDocs(into: &sheets, tally: &tally)
            let nestedLibraryCandidate = nestedLibraryCandidate(in: tree)
            let unreadableCount = tally.unreadableFolders + tally.unreadableNotes
            let pendingDownloads = tally.pendingDownloads
            var trash: [SheetMeta] = []
            walkSheets(trashURL, into: &trash, tally: &tally)
            sheets.sort { $0.mtime > $1.mtime }
            trash.sort { $0.mtime > $1.mtime }
            let projects = scanProjects()
            // EC Pad's container note written again after the migration (and iCloud's copies of
            // it) is not a note: hidden like the one the migration trashed (the Mac folds it).
            let returned = ProjectMigration.returnedContainers(sheets, projects: projects)
            var root = tree
            if !returned.isEmpty {
                let hidden = Set(returned.map(\.path))
                sheets.removeAll { hidden.contains($0.path) }
                root = tree.removing(returned.map(\.group))
            }
            let copies = projects.filter { project in
                LibraryFiles.conflictOriginal(of: (project.folder as NSString).lastPathComponent)
                    .map { original in projects.contains { ($0.folder as NSString).lastPathComponent == original } } == true
            }.count
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let e = tally.firstError
            Self.log.info("""
                scan end: \(tally.folders, privacy: .public) folders, \(sheets.count, privacy: .public) notes, \
                \(trash.count, privacy: .public) trashed, \(tally.unreadableFolders, privacy: .public) unreadable folders, \
                \(tally.unreadableNotes, privacy: .public) unreadable notes, first error \(e?.domain ?? "-", privacy: .public) \
                \(e?.code ?? 0, privacy: .public), \(Int(ms), privacy: .public) ms, \(returned.count, privacy: .public) container notes \
                hidden, \(tally.ownFiles, privacy: .public) EC Pad files hidden, \(copies, privacy: .public) project folder copies, \
                \(tally.notesRead, privacy: .public) notes read
                """)
            var snapshot = LibrarySnapshot(root: root, sheets: sheets, trash: trash, unreadableCount: unreadableCount, pendingDownloads: pendingDownloads,
                                           projects: projects, nestedLibraryCandidate: nestedLibraryCandidate)
            snapshot.returnedContainers = returned
            snapshot.folderPDFs = folderPDFs
            snapshot.folderBooks = folderBooks
            snapshot.noFolderPictures = noFolderPictures
            for project in projects {
                // The AI Doc, the Highlights page (2026-11-12) and Claude Code's notes: EC Pad's
                // project documents, never among `sheets`.
                for path in [project.synthesisPath, ProjectHighlightsPage.path(project.folder)] + project.claudeNotePaths {
                    if let url = try? sheetURL(path), let document = try? meta(url, &tally) {
                        snapshot.projectDocuments[path] = document
                    } else if let pending = project.claudeNotes.first(where: { $0.path == path }) {
                        // Only iCloud's placeholder is here yet: the note is listed as downloading.
                        snapshot.projectDocuments[path] = SheetMeta(path: path, title: pending.name, excerpt: "",
                                                                    mtime: pending.modified ?? .distantPast,
                                                                    group: (path as NSString).deletingLastPathComponent,
                                                                    content: "", contentAvailable: false)
                    }
                }
            }
            return LibraryScan(snapshot: snapshot, stamps: tally.stamps, notesRead: tally.notesRead)
        }
    }

    /// A direct child that looks like the actual library. The current root must have neither of
    /// the library markers itself. When more than one child qualifies, prefer the one holding the
    /// most notes, then its name for a deterministic tie. Names and paths are never logged.
    private func nestedLibraryCandidate(in tree: GroupNode) -> String? {
        guard !isDirectory(root.appendingPathComponent(ProjectFile.folder, isDirectory: true)),
              !isDirectory(root.appendingPathComponent(SharedInsights.folderName, isDirectory: true)) else { return nil }
        let counts = Dictionary(tree.groups.map { (($0.path as NSString).lastPathComponent, $0.total) },
                                uniquingKeysWith: { Swift.max($0, $1) })
        let candidates = entries(root).compactMap { child -> (name: String, notes: Int)? in
            let name = child.lastPathComponent
            guard !Self.isHidden(name), isDirectory(child) else { return nil }
            let dotfolder = child.appendingPathComponent(SharedInsights.folderName, isDirectory: true)
            let projects = child.appendingPathComponent(ProjectFile.folder, isDirectory: true)
            let hasProject = isDirectory(projects) && entries(projects).contains { isDirectory($0) && isProjectDirectory($0) }
            guard isDirectory(dotfolder) || hasProject else { return nil }
            return (name, counts[name] ?? 0)
        }
        return candidates.sorted {
            if $0.notes != $1.notes { return $0.notes > $1.notes }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }.first?.name
    }

    /// `skippingProjects`: inside `Projects/`, a folder holding a `project.md` is a project, not a
    /// folder of notes (`scanProjects` reads it); anything else there stays an ordinary folder.
    /// `pdfs`: the PDFs a folder holds beside its notes (Save PDF to…), listed in that folder but
    /// never notes: not counted, searched or read by Library AI. `books`: its EPUB books (a `.epub`
    /// file, or an unzipped `.epub` folder, which is a book and never a folder of notes), the same.
    /// `pictures`: the pictures with no folder (the root's and the Inbox folder's, 2026-11-18: All
    /// lists them), never one a paste or drop saved for a note (`NoteImages.isPastedName`).
    private func buildGroup(_ dir: URL, name: String, into sheets: inout [SheetMeta], pdfs: inout [Project.File],
                            books: inout [Project.File], pictures: inout [Project.File], tally: inout ScanTally,
                            skippingProjects: Bool = false, inProjects: Bool = false) -> GroupNode {
        var groups: [GroupNode] = []
        var count = 0
        tally.folders += 1
        let urls: [URL]
        do { urls = try list(dir) } catch { tally.failed(error, folder: true); urls = [] }
        let atRoot = dir.standardizedFileURL == root
        let noFolder = atRoot || (GroupID.isNoFolder(name) && dir.deletingLastPathComponent().standardizedFileURL.path == root.path)
        for url in urls {
            let n = url.lastPathComponent
            if Self.isHidden(n) {
                if n.hasSuffix(".icloud") { tally.pendingDownloads += 1 }
                requestDownloadIfPlaceholder(url)
                continue
            }
            if BookStore.isBookFile(n) {
                if let book = folderFile(url) { books.append(book) }
                continue
            }
            if isDirectory(url) {
                if skippingProjects && isProjectDirectory(url) { continue }
                if atRoot && n == ProjectFile.folder {
                    // Only what is not a project: hidden altogether when it holds nothing else.
                    var rest = buildGroup(url, name: n, into: &sheets, pdfs: &pdfs, books: &books, pictures: &pictures,
                                          tally: &tally, skippingProjects: true, inProjects: true)
                    rest.groups.removeAll { $0.total == 0 }
                    if rest.sheetCount > 0 || !rest.groups.isEmpty { groups.append(rest) }
                    continue
                }
                groups.append(buildGroup(url, name: n, into: &sheets, pdfs: &pdfs, books: &books, pictures: &pictures,
                                         tally: &tally, inProjects: inProjects))
            } else if Self.isSheet(n) {
                // Under any `Projects/<name>/`, EC Pad's files and iCloud copies are never notes,
                // even when the opened library is the parent of the real library.
                if LibraryFiles.isOwnProjectPath(rel(url)) { tally.ownFiles += 1; continue }
                do {
                    sheets.append(try meta(url, &tally))
                    count += 1
                } catch { tally.failed(error, folder: false) }
            } else if n.lowercased().hasSuffix(".pdf") {
                if let pdf = folderFile(url) { pdfs.append(pdf) }
            } else if noFolder, !NoteImages.isPastedName(n), AnnotatableFile.kind(of: n) == .picture {
                if let picture = folderFile(url) { pictures.append(picture) }
            }
        }
        groups.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return GroupNode(name: name, path: rel(dir), sheetCount: count, groups: groups)
    }

    /// A PDF or book beside a folder's notes (`buildGroup`): its size, date and whether it is here.
    private func folderFile(_ url: URL) -> Project.File? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return Project.File(path: rel(url), size: Int(info.st_size), modified: Self.date(info.st_mtimespec),
                            contentAvailable: !MaterializedFile.isPending(url, isDataless: isDataless,
                                                                            requestDownload: requestDownload))
    }

    private func walkSheets(_ dir: URL, into out: inout [SheetMeta], tally: inout ScanTally) {
        guard exists(dir) else { return }
        let urls: [URL]
        do { urls = try list(dir) } catch { tally.failed(error, folder: true); return }
        for url in urls {
            let n = url.lastPathComponent
            if Self.isHidden(n) { continue }
            // A trashed project's `project.md` is not a note.
            if isDirectory(url) { if !isProjectDirectory(url) { walkSheets(url, into: &out, tally: &tally) } }
            else if Self.isSheet(n) {
                if LibraryFiles.isOwnProjectPath(rel(url)) { tally.ownFiles += 1; continue }
                do { out.append(try meta(url, &tally)) } catch { tally.failed(error, folder: false) }
            }
        }
    }

    // MARK: - Projects (`Projects/<name>/project.md`, ProjectFile.swift)

    private func isProjectDirectory(_ url: URL) -> Bool {
        let file = url.appendingPathComponent(ProjectFile.fileName)
        return exists(file) || exists(url.appendingPathComponent("." + ProjectFile.fileName + ".icloud"))
    }

    /// My Doc is searchable and indexed like every note, but its project folder never appears in
    /// the Folders tree. Add those notes directly to the flat sheet collection after that tree scan.
    private func scanProjectMyDocs(into sheets: inout [SheetMeta], tally: inout ScanTally) {
        let projects = root.appendingPathComponent(ProjectFile.folder, isDirectory: true)
        guard isDirectory(projects) else { return }
        for folder in entries(projects) where isDirectory(folder) && isProjectDirectory(folder) {
            let file = folder.appendingPathComponent(ProjectMasterDocs.myFileName)
            guard exists(file), !sheets.contains(where: { $0.path == rel(file) }) else { continue }
            do { sheets.append(try meta(file, &tally)) } catch { tally.failed(error, folder: false) }
        }
    }

    /// Every project: `project.md` read like the scan reads notes (uncoordinated, never forcing a
    /// download: a placeholder reads as a project with no entries until it arrives) and the files
    /// beside it (hidden files and folders aside). Sorted by name.
    private func scanProjects() -> [Project] {
        let dir = root.appendingPathComponent(ProjectFile.folder, isDirectory: true)
        guard isDirectory(dir) else { return [] }
        var out: [Project] = []
        for url in entries(dir) where !Self.isHidden(url.lastPathComponent) && isDirectory(url) && isProjectDirectory(url) {
            let file = url.appendingPathComponent(ProjectFile.fileName)
            var st = stat()
            var text = ""
            var modified: Date?
            if stat(file.path, &st) == 0 {
                modified = Self.date(st.st_mtimespec)
                if MaterializedFile.isDataless(flags: st.st_flags) { MaterializedFile.requestDownload(file) }
                else { text = (try? MaterializedFile.read(file)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
            } else {
                MaterializedFile.requestDownload(file)
            }
            var files: [Project.File] = []
            for item in entries(url) where !Self.isHidden(item.lastPathComponent) && !LibraryFiles.isOwnFile(item.lastPathComponent)
                && item.lastPathComponent.caseInsensitiveCompare(ProjectMasterDocs.myFileName) != .orderedSame && !isDirectory(item) {
                var info = stat()
                guard stat(item.path, &info) == 0 else { continue }
                files.append(Project.File(path: rel(item), size: Int(info.st_size), modified: Self.date(info.st_mtimespec),
                                          contentAvailable: !MaterializedFile.isPending(item, isDataless: isDataless, requestDownload: requestDownload),
                                          created: Self.date(info.st_birthtimespec)))
            }
            files.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            var synthesis: Date?
            var info = stat()
            if stat(url.appendingPathComponent(ProjectClaudeFile.synthesisFileName).path, &info) == 0 { synthesis = Self.date(info.st_mtimespec) }
            out.append(Project(folder: rel(url), text: text, files: files, claudeNotes: claudeCodeNotes(in: url),
                               modified: modified, synthesisModified: synthesis))
        }
        // By name; the same name (an iCloud copy of a project's folder) by folder, the copy second.
        return out.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.folder.localizedStandardCompare($1.folder) == .orderedAscending : order == .orderedAscending
        }
    }

    /// The Markdown files directly inside the project's `Claude Code/` folder (`ClaudeCodeNotes`);
    /// its subfolders and other files are not read. iCloud's `.<name>.md.icloud` placeholder lists
    /// the note as not downloaded yet (and asks for it).
    private func claudeCodeNotes(in project: URL) -> [Project.File] {
        let dir = project.appendingPathComponent(ClaudeCodeNotes.folderName, isDirectory: true)
        guard isDirectory(dir) else { return [] }
        var out: [String: Project.File] = [:]
        for item in entries(dir) {
            var info = stat()
            let name = item.lastPathComponent
            if let real = ClaudeCodeNotes.placeholderNote(name) {
                requestDownloadIfPlaceholder(item)
                let path = (rel(item) as NSString).deletingLastPathComponent + "/" + real
                guard out[path] == nil, stat(item.path, &info) == 0 else { continue }
                out[path] = Project.File(path: path, size: 0, modified: Self.date(info.st_mtimespec), contentAvailable: false)
            } else if ClaudeCodeNotes.isNote(name), !isDirectory(item), stat(item.path, &info) == 0 {
                out[rel(item)] = Project.File(path: rel(item), size: Int(info.st_size), modified: Self.date(info.st_mtimespec),
                                              contentAvailable: !MaterializedFile.isPending(item, isDataless: isDataless,
                                                                                            requestDownload: requestDownload))
            }
        }
        return out.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Makes `Projects/<name>/project.md` (`Projects/` too when missing; a taken name gets `-2`…)
    /// and returns the project's folder.
    func createProject(name: String) throws -> String {
        try withAccess {
            let parent = root.appendingPathComponent(ProjectFile.folder, isDirectory: true)
            if !exists(parent) { try coordinate(writing: parent) { u in try fm.createDirectory(at: u, withIntermediateDirectories: true) } }
            let url = uniqueURL(in: parent, base: try cleanName(name), ext: "")
            try coordinate(writing: url) { u in try fm.createDirectory(at: u, withIntermediateDirectories: false) }
            try coordinatedWrite(ProjectFile.initial(name: url.lastPathComponent), to: url.appendingPathComponent(ProjectFile.fileName), createOnly: true)
            try coordinatedWrite(ProjectClaudeFile.merged(nil, generated: ProjectClaudeFile.generated(name: url.lastPathComponent, description: "")),
                                 to: url.appendingPathComponent(ProjectClaudeFile.fileName), createOnly: true)
            return rel(url)
        }
    }

    /// Creates the writer's master doc on the project's first open. Existing text is never touched.
    @discardableResult
    func ensureProjectMyDoc(folder: String, name: String) throws -> URL? {
        try withAccess {
            let dir = try resolveSafe(folder)
            guard folder.hasPrefix(ProjectFile.folder + "/"), isProjectDirectory(dir) else { throw LibraryError.notFound("Project") }
            let file = dir.appendingPathComponent(ProjectMasterDocs.myFileName)
            guard !exists(file) else { return nil }
            try coordinatedWrite(ProjectMasterDocs.initialMyDoc(name: name), to: file, createOnly: true)
            return file
        }
    }

    /// One idempotent storage migration: Synthesis.md and its dated history become AI Doc.
    @discardableResult
    func migrateProjectMasterDocs() throws -> ProjectMasterDocs.Migration {
        try withAccess {
            let parent = root.appendingPathComponent(ProjectFile.folder, isDirectory: true)
            guard isDirectory(parent) else { return .init() }
            var report = ProjectMasterDocs.Migration()
            for folder in entries(parent) where isDirectory(folder) && isProjectDirectory(folder) {
                report.projects += 1
                let old = folder.appendingPathComponent(ProjectMasterDocs.legacyAIFileName)
                let new = folder.appendingPathComponent(ProjectMasterDocs.aiFileName)
                if exists(old), !MaterializedFile.isPending(old) {
                    if exists(new) { report.conflicts += 1 }
                    else { try coordinatedMove(old, to: new); report.documents += 1 }
                }
                let history = folder.appendingPathComponent(ProjectSynthesisHistory.folder, isDirectory: true)
                guard isDirectory(history) else { continue }
                for source in entries(history) where source.lastPathComponent.hasPrefix("Synthesis-") && source.pathExtension.lowercased() == "md" {
                    guard !MaterializedFile.isPending(source) else { continue }
                    let suffix = String(source.lastPathComponent.dropFirst("Synthesis-".count))
                    let target = history.appendingPathComponent("AI Doc-" + suffix)
                    if exists(target) { report.conflicts += 1 }
                    else { try coordinatedMove(source, to: target); report.history += 1 }
                }
            }
            ProjectMasterDocs.log.notice("Master-doc migration: \(report.projects, privacy: .public) projects, \(report.documents, privacy: .public) documents, \(report.history, privacy: .public) history files, \(report.conflicts, privacy: .public) conflicts.")
            return report
        }
    }

    /// Keeps the project's `CLAUDE.md` generated part as `generated` (the writer's own text around
    /// it stays); writes only when it changed. Returns the file's URL when it wrote.
    @discardableResult
    func syncProjectClaudeFile(_ folder: String, generated: String) throws -> URL? {
        try updateFile(folder + "/" + ProjectClaudeFile.fileName) { current in
            let next = ProjectClaudeFile.merged(current, generated: generated)
            return next == current ? nil : next
        }
    }

    /// Copies a file (a PDF dropped from the Finder, any file) beside the project's `project.md`
    /// under its own name (` 2`… when taken). `COPYFILE_EXCL` makes the final creation atomic:
    /// another writer wins a collision rather than ever having its file replaced or removed.
    func copyFile(_ source: URL, intoProject folder: String) throws -> ProjectFileCopy {
        try withAccess {
            let dir = try resolveSafe(folder)
            guard folder.hasPrefix(ProjectFile.folder + "/"), isDirectory(dir), isProjectDirectory(dir) else { throw LibraryError.notFound("Project") }
            return try copyIn(source, to: dir)
        }
    }

    /// Copies an outside file (Open In or Share's “All”, Import to Annotate, a drop on All) to the
    /// library root under its own name (` 2`… when taken), where All lists it (`ListedFiles`). The
    /// copy is dated now, so it lists as just added (a copy keeps its source's dates); the source
    /// is never changed.
    func copyFileToRoot(_ source: URL) throws -> ProjectFileCopy {
        try withAccess {
            let copy = try copyIn(source, to: root)
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: root.appendingPathComponent(copy.path).path)
            return copy
        }
    }

    /// `copyFile`'s copy into the folder `dir` (called inside `withAccess`).
    private func copyIn(_ source: URL, to dir: URL) throws -> ProjectFileCopy {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let name = source.lastPathComponent.isEmpty ? "File" : source.lastPathComponent
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &directory), !directory.boolValue
        else { throw ProjectFileCopyError.unreadable(name) }
        guard let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize
        else { throw ProjectFileCopyError.unreadable(name) }
        guard size <= 200 * 1_024 * 1_024 else { throw ProjectFileCopyError.tooLarge(name) }
        let safeName = Self.safeProjectAttachmentName(name)
        let safeURL = URL(fileURLWithPath: safeName)
        let ext = safeURL.pathExtension
        let base = safeURL.deletingPathExtension().lastPathComponent
        var number = 1
        while true {
            let suffix = number == 1 ? "" : " \(number)"
            let target = dir.appendingPathComponent(base + suffix + (ext.isEmpty ? "" : "." + ext))
            if exists(target) { number += 1; continue }
            var coordError: NSError?
            var inner: Error?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [.withoutChanges],
                                                             writingItemAt: target, options: [], error: &coordError) { from, to in
                if copyfile(from.path, to.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL)) != 0 {
                    inner = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            }
            if let error = coordError ?? inner {
                let ns = error as NSError
                let collision = (ns.domain == NSPOSIXErrorDomain && ns.code == Int(EEXIST)) ||
                    (ns.domain == NSCocoaErrorDomain && ns.code == CocoaError.Code.fileWriteFileExists.rawValue)
                if collision {
                    number += 1
                    continue
                }
                if let identity = Self.fileIdentity(target) {
                    let partial = ProjectFileCopy(path: rel(target), device: identity.device, inode: identity.inode)
                    try? removeCopiedProjectFile(partial)
                }
                throw error
            }
            guard let identity = Self.fileIdentity(target) else { throw ProjectFileCopyError.unreadable(name) }
            return ProjectFileCopy(path: rel(target), device: identity.device, inode: identity.inode)
        }
    }

    /// Save PDF to…: writes an annotated PDF into a library folder as `name` (` 2`… when an
    /// unrelated file has it), or over `replacing` (the file an earlier save of the same package
    /// wrote there) when that file is still in `folder`. A project's folder takes only the
    /// replacement; new files reach a project through `copyFile(_:intoProject:)`. Returns its path.
    func writeSavedPDF(_ data: Data, name: String, inFolder folder: String, replacing: String?) throws -> String {
        try withAccess {
            guard folder != GroupID.trash, !folder.hasPrefix(GroupID.trash + "/"),
                  !folder.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { throw LibraryError.invalidPath }
            let dir = try resolveSafe(folder)
            guard isDirectory(dir) else { throw LibraryError.notFound("Folder") }
            if let replacing, (replacing as NSString).deletingLastPathComponent == folder,
               replacing.lowercased().hasSuffix(".pdf"), !LibraryFiles.isOwnProjectPath(replacing) {
                let url = try resolveSafe(replacing)
                if exists(url), !isDirectory(url) {
                    try coordinate(writing: url, options: .forReplacing) { u in try replaceKeepingCreationDate(data, at: u) }
                    return rel(url)
                }
            }
            guard !isProjectDirectory(dir) else { throw LibraryError.cannotModify("a project's files") }
            let safe = URL(fileURLWithPath: Self.safeProjectAttachmentName(name))
            let ext = safe.pathExtension.isEmpty ? "pdf" : safe.pathExtension
            let base = safe.deletingPathExtension().lastPathComponent
            var number = 1
            while true {
                let target = dir.appendingPathComponent(base + (number == 1 ? "" : " \(number)") + "." + ext)
                if exists(target) { number += 1; continue }
                do {
                    try coordinate(writing: target) { u in try data.write(to: u, options: [.withoutOverwriting]) }
                    return rel(target)
                } catch let error as NSError where error.domain == NSCocoaErrorDomain
                            && error.code == CocoaError.Code.fileWriteFileExists.rawValue {
                    number += 1
                }
            }
        }
    }

    /// An imported EPUB copied into the library's `Books/` folder (made when missing) as `name`
    /// (`name 2.epub`… when taken); the same name with the same size is the same book, so its path
    /// is returned and nothing is copied. A book is never a note (`buildGroup` lists it apart).
    func importBook(from source: URL, name: String) throws -> String {
        try withAccess {
            let dir = root.appendingPathComponent(BookStore.importFolder, isDirectory: true)
            if !exists(dir) { try coordinate(writing: dir) { u in try fm.createDirectory(at: u, withIntermediateDirectories: true) } }
            let safe = URL(fileURLWithPath: Self.safeProjectAttachmentName(name))
            let base = safe.deletingPathExtension().lastPathComponent
            let size = (try? fm.attributesOfItem(atPath: source.path)[.size] as? Int) ?? -1
            var number = 1
            while true {
                let target = dir.appendingPathComponent(base + (number == 1 ? "" : " \(number)") + ".epub")
                if exists(target) {
                    if !isDirectory(target), (try? fm.attributesOfItem(atPath: target.path)[.size] as? Int) == size { return rel(target) }
                    number += 1
                    continue
                }
                try coordinate(writing: target) { u in try fm.copyItem(at: source, to: u) }
                return rel(target)
            }
        }
    }

    /// Best-effort compensation when the batch's single `project.md` write fails. The identity is
    /// checked inside file coordination so a later file at the same path is never the one removed.
    func removeCopiedProjectFile(_ copy: ProjectFileCopy) throws {
        try withAccess {
            // A project's copy, or one at the root (`copyFileToRoot`).
            guard copy.path.hasPrefix(ProjectFile.folder + "/") || !copy.path.contains("/") else { throw LibraryError.invalidPath }
            let url = try resolveSafe(copy.path)
            try coordinate(writing: url, options: .forDeleting) { coordinatedURL in
                guard let identity = Self.fileIdentity(coordinatedURL),
                      identity.device == copy.device, identity.inode == copy.inode else { return }
                try fm.removeItem(at: coordinatedURL)
            }
        }
    }

    // MARK: - Shared projects (2026-11-17, `ProjectShare`)

    /// Whether the file at `rel` (any kind) is still in iCloud; asks for it when it is.
    func isPendingFile(_ rel: String) -> Bool {
        withAccess {
            guard let url = try? resolveSafe(rel) else { return false }
            return MaterializedFile.isPending(url, isDataless: isDataless, requestDownload: requestDownload)
        }
    }

    /// Any library file's bytes, read under coordination; never a file still in iCloud.
    func readData(_ rel: String) throws -> Data {
        try withAccess {
            let url = try resolveSafe(rel)
            guard url != root, !isDirectory(url) else { throw LibraryError.notFound("File") }
            try requireDownloaded(url)
            guard exists(url) else { throw LibraryError.notFound("File") }
            var data = Data()
            try coordinate(reading: url) { u in data = try Data(contentsOf: u) }
            return data
        }
    }

    /// `data` as a new file `name` in `folder` (made when missing): ` 2`, ` 3`… before the
    /// extension when the name is taken (with `numbering` false, taken is an error). Never
    /// replaces a file, never in the Trash. `name` must already be safe (one path component).
    func writeNewFile(_ data: Data, named name: String, in folder: String, numbering: Bool = true) throws -> ProjectFileCopy {
        try withAccess {
            guard !name.isEmpty, !name.contains("/"), !name.hasPrefix("."), folder != GroupID.trash,
                  !folder.hasPrefix(GroupID.trash + "/") else { throw LibraryError.invalidPath }
            let dir = try resolveSafe(folder)
            if !exists(dir) { try coordinate(writing: dir) { u in try fm.createDirectory(at: u, withIntermediateDirectories: true) } }
            guard isDirectory(dir) else { throw LibraryError.notFound("Folder") }
            let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
            var number = 1
            while true {
                let target = dir.appendingPathComponent(base + (number == 1 ? "" : " \(number)") + (ext.isEmpty ? "" : "." + ext))
                if exists(target) {
                    guard numbering else { throw CocoaError(.fileWriteFileExists) }
                    number += 1
                    continue
                }
                do {
                    try coordinate(writing: target) { u in try data.write(to: u, options: [.withoutOverwriting]) }
                } catch let error as NSError where numbering && error.domain == NSCocoaErrorDomain
                            && error.code == CocoaError.Code.fileWriteFileExists.rawValue {
                    number += 1
                    continue
                }
                guard let identity = Self.fileIdentity(target) else { throw LibraryError.notFound("File") }
                return ProjectFileCopy(path: rel(target), device: identity.device, inode: identity.inode)
            }
        }
    }

    /// The file at `rel` as this moment's identity (a note just created), nil when it isn't there.
    func createdFile(_ rel: String) -> ProjectFileCopy? {
        withAccess {
            guard let url = try? resolveSafe(rel), let identity = Self.fileIdentity(url) else { return nil }
            return ProjectFileCopy(path: rel, device: identity.device, inode: identity.inode)
        }
    }

    /// Removes a file this app just created (an import rolled back), only while it is still that
    /// exact file; never in the Trash.
    func removeCreatedFile(_ copy: ProjectFileCopy) throws {
        try withAccess {
            guard !copy.path.hasPrefix(GroupID.trash + "/") else { throw LibraryError.invalidPath }
            let url = try resolveSafe(copy.path)
            guard url != root else { throw LibraryError.invalidPath }
            try coordinate(writing: url, options: .forDeleting) { coordinatedURL in
                guard let identity = Self.fileIdentity(coordinatedURL),
                      identity.device == copy.device, identity.inode == copy.inode else { return }
                try fm.removeItem(at: coordinatedURL)
            }
        }
    }

    /// Removes a project folder an import made moments ago and could not finish (`Projects/<name>`
    /// only, whatever is in it).
    func removeUnfinishedProject(_ folder: String) throws {
        try withAccess {
            let parts = folder.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == Substring(ProjectFile.folder), !parts[1].isEmpty, !parts[1].hasPrefix(".") else {
                throw LibraryError.invalidPath
            }
            let url = try resolveSafe(folder)
            guard isDirectory(url) else { return }
            try coordinate(writing: url, options: .forDeleting) { u in try fm.removeItem(at: u) }
        }
    }

    private static func fileIdentity(_ url: URL) -> (device: UInt64, inode: UInt64)? {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { return nil }
        return (UInt64(value.st_dev), UInt64(value.st_ino))
    }

    /// The absolute URL of any library path (a project's file), nil when it escapes the library.
    func anyURL(_ rel: String) -> URL? { try? resolveSafe(rel) }

    /// Writes the project's `AI Doc.md` (Claude's), first moving the version it replaces to
    /// `.history/AI Doc-<its date>.md` in the project folder and keeping at most
    /// `ProjectSynthesisHistory.keep` there. Returns every URL written or moved (own writes).
    @discardableResult
    func writeSynthesis(folder: String, text: String) throws -> [URL] {
        try withAccess {
            let dir = try resolveSafe(folder)
            guard folder.hasPrefix(ProjectFile.folder + "/"), isProjectDirectory(dir) else { throw LibraryError.notFound("Project") }
            let file = dir.appendingPathComponent(ProjectClaudeFile.synthesisFileName)
            var touched: [URL] = []
            if exists(file) {
                let history = dir.appendingPathComponent(ProjectSynthesisHistory.folder, isDirectory: true)
                if !exists(history) { try coordinate(writing: history) { u in try fm.createDirectory(at: u, withIntermediateDirectories: true) } }
                let written = ((try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date) ?? Date()
                let name = ProjectSynthesisHistory.name(for: written)
                let target = uniqueURL(in: history, base: (name as NSString).deletingPathExtension)
                try coordinatedMove(file, to: target)
                touched.append(target)
                for doomed in ProjectSynthesisHistory.pruned(entries(history).map(\.lastPathComponent)) {
                    try? coordinate(writing: history.appendingPathComponent(doomed)) { u in try fm.removeItem(at: u) }
                }
            }
            try coordinatedWrite(text, to: file)
            touched.append(file)
            return touched
        }
    }

    /// A project's `AI Doc.md` (nil when there is none).
    func synthesis(folder: String) -> String? {
        try? read(folder + "/" + ProjectClaudeFile.synthesisFileName).content
    }

    /// Cheap metadata check, also used before selecting a note from an older snapshot.
    func isPending(_ path: String) -> Bool {
        withAccess {
            guard let url = fileURL(path) else { return false }
            return MaterializedFile.isPending(url, isDataless: isDataless, requestDownload: requestDownload)
        }
    }

    func requestDownload(_ path: String) {
        if let url = fileURL(path) { requestDownload(url) }
    }

    private func requireDownloaded(_ url: URL) throws {
        if MaterializedFile.isPending(url, isDataless: isDataless, requestDownload: requestDownload) {
            throw LibraryError.notDownloaded
        }
    }

    /// iCloud Drive keeps not-yet-downloaded files as `.Name.md.icloud`; ask for the real file.
    private func requestDownloadIfPlaceholder(_ url: URL) {
        let n = url.lastPathComponent
        guard n.hasSuffix(".icloud") else { return }
        let real = String(n.dropFirst().dropLast(".icloud".count))
        guard Self.isSheet(real) || !real.contains(".") else { return }
        try? fm.startDownloadingUbiquitousItem(at: url.deletingLastPathComponent().appendingPathComponent(real))
    }

    enum NotePresence: Equatable { case present, downloading, absent }

    /// Whether the note at `rel` is in the library: on disk (a dataless iCloud file is pending), an old-style `.Name.md.icloud` placeholder (its download
    /// is requested), or gone. Names only; nothing is read.
    func notePresence(_ rel: String) -> NotePresence {
        withAccess {
            guard let url = try? sheetURL(rel) else { return .absent }
            if MaterializedFile.isPending(url, isDataless: isDataless, requestDownload: requestDownload) { return .downloading }
            if exists(url) { return .present }
            let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
            guard exists(placeholder) else { return .absent }
            requestDownloadIfPlaceholder(placeholder)
            return .downloading
        }
    }

    /// Scan metadata. Reads are NOT coordinated and never force a download: in
    /// iCloud Drive (including a synced ~/Documents) every coordinated read waits
    /// on the File Provider daemon, and while it is busy (a large upload) one
    /// scan of hundreds of notes could block indefinitely, leaving the drawer
    /// empty. A note iCloud hasn't downloaded shows its filename until it arrives.
    /// A note unchanged since the previous scan (`scan(reusing:)`) is not read again.
    private func meta(_ url: URL, _ tally: inout ScanTally) throws -> SheetMeta {
        // One local stat() for the date and the "not downloaded" (dataless) flag:
        // asking for resource values costs an IPC round trip per note in iCloud Drive.
        var st = stat()
        guard stat(url.path, &st) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        let r = rel(url)
        let stamp = LibraryScan.Stamp(st)
        tally.stamps[r] = stamp
        // A note that was not downloaded is looked at again (and asked for), never reused.
        if let old = tally.previous[r], old.contentAvailable, tally.previousStamps[r] == stamp,
           !stamp.dataless, !isDataless(url) {
            return old
        }
        tally.notesRead += 1
        // Same arithmetic as Foundation's contentModificationDate, so dates compare equal.
        let mtime = Self.date(st.st_mtimespec) ?? Date()
        let data = try MaterializedFile.readIfMaterialized(url, isDataless: isDataless, requestDownload: requestDownload)
        let content = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let group = (r as NSString).deletingLastPathComponent
        return SheetMeta(
            path: r,
            title: MarkdownText.titleFor(content, filename: url.lastPathComponent),
            excerpt: MarkdownText.excerpt(content),
            mtime: mtime,
            group: group,
            content: content,
            contentAvailable: data != nil,
            created: Self.date(st.st_birthtimespec)
        )
    }

    /// A stat time (nil when zero, an unknown birth time).
    static func date(_ time: timespec) -> Date? {
        guard time.tv_sec != 0 || time.tv_nsec != 0 else { return nil }
        return Date(timeIntervalSinceReferenceDate: (TimeInterval(time.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate)
                    + TimeInterval(time.tv_nsec) * 1e-9)
    }

    private func readFile(_ url: URL) throws -> (String, Date) {
        try requireDownloaded(url)
        var result: (String, Date)?
        try coordinate(reading: url) { u in
            let data = try MaterializedFile.read(u)
            let content = String(decoding: data, as: UTF8.self)
            let mtime = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            result = (content, mtime)
        }
        guard let result else { throw LibraryError.notFound("Sheet") }
        return result
    }

    /// One sheet's metadata from content the app already holds (after its own
    /// write): only the modification date is read from disk.
    func metadata(_ rel: String, content: String) -> SheetMeta? {
        withAccess {
            guard let url = try? sheetURL(rel), let mtime = OwnWriteLedger.modificationDate(url) else { return nil }
            return SheetMeta(
                path: rel,
                title: MarkdownText.titleFor(content, filename: url.lastPathComponent),
                excerpt: MarkdownText.excerpt(content),
                mtime: mtime,
                group: (rel as NSString).deletingLastPathComponent,
                content: content,
                created: Self.creationDate(url)
            )
        }
    }

    private static func creationDate(_ url: URL) -> Date? {
        var st = stat()
        return stat(url.path, &st) == 0 ? date(st.st_birthtimespec) : nil
    }

    /// Absolute URL of a library-relative sheet path (nil if it escapes the library).
    func fileURL(_ rel: String) -> URL? { try? sheetURL(rel) }

    // MARK: - Sheets

    func read(_ rel: String) throws -> (content: String, mtime: Date) {
        try withAccess {
            let url = try sheetURL(rel)
            try requireDownloaded(url)
            guard exists(url) else { throw LibraryError.notFound("Sheet") }
            let (c, m) = try readFile(url)
            return (c, m)
        }
    }

    /// A selected saved journal version, without forcing an iCloud placeholder download.
    /// Check again under coordination; symlinks must never widen the selected library scope.
    func readDatingSource(_ rel: String) throws -> String {
        try withAccess {
            let url = try sheetURL(rel)
            let resolved = url.resolvingSymlinksInPath()
            let expected = root.resolvingSymlinksInPath().appendingPathComponent(rel).standardizedFileURL
            guard resolved == expected, resolved.path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else { throw LibraryError.outsideLibrary }
            func available(_ url: URL) throws {
                var info = stat()
                guard stat(url.path, &info) == 0, !MaterializedFile.isDataless(flags: info.st_flags) else { throw LibraryError.io("Source unavailable") }
            }
            try available(url)
            var result: String?
            try coordinate(reading: url) { coordinated in
                try available(coordinated)
                let data = try MaterializedFile.read(coordinated)
                guard let text = String(data: data, encoding: .utf8) else { throw LibraryError.io("Source unavailable") }
                result = text
            }
            guard let result else { throw LibraryError.io("Source unavailable") }
            return result
        }
    }

    private func groupDir(_ group: String) throws -> URL {
        if group == GroupID.all || group == GroupID.trash { return root }
        let url = try resolveSafe(group)
        guard isDirectory(url) else { throw LibraryError.notFound("Group") }
        return url
    }

    /// Create a sheet; the filename is the slug of `title` / the content's title / "untitled".
    @discardableResult
    func createSheet(in group: String, content: String = "", title: String? = nil) throws -> String {
        try withAccess {
            let dir = try groupDir(group)
            let base = MarkdownText.slugify(title ?? MarkdownText.titleFromContent(content) ?? "untitled")
            let url = uniqueURL(in: dir, base: base)
            try coordinatedWrite(content, to: url, createOnly: true)
            return rel(url)
        }
    }

    /// Commits one split only after verifying every generated file and project replacement.
    /// Nothing after the final source check can fail except the ordinary recoverable Trash move.
    /// A day already in `existingDays` gets the entry appended; with `dailyDateStyle` (a journal
    /// split) so does a day note in the destination that daily mode would have named
    /// (`DailyJournalSettings.existingPath`). Every other entry is a new note named by its title.
    func splitSheet(_ sourcePath: String, plan: NoteSplitPlan, entryIDs: Set<String>, projectPaths: [String],
                    calendar: Calendar = .current, destinationGroup: String? = nil,
                    existingDays: [String: String] = [:], dailyDateStyle: NoteOutline.DateStyle? = nil) throws -> NoteSplitResult {
        let selected = plan.entries.filter { entryIDs.contains($0.id) }
        guard !selected.isEmpty else { throw NoteSplitError.noEntries }
        let sourceGroup = (sourcePath as NSString).deletingLastPathComponent
        var created: [NoteSplitResult.Created] = []
        var changes: [NoteSplitResult.ProjectChange] = []

        func currentData(_ rel: String) throws -> Data {
            let url = try sheetURL(rel)
            var result: Data?
            try coordinate(reading: url) { result = try MaterializedFile.read($0) }
            guard let result else { throw LibraryError.notFound("Note") }
            return result
        }
        func dayDate(_ day: String?) -> Date? {
            guard let day else { return nil }
            let pieces = day.split(separator: "-").compactMap { Int($0) }
            guard pieces.count == 3 else { return nil }
            var components = DateComponents(year: pieces[0], month: pieces[1], day: pieces[2], hour: 12)
            components.timeZone = calendar.timeZone
            return calendar.date(from: components)
        }
        func remove(_ rel: String, expected: Data) throws {
            let url = try sheetURL(rel)
            guard exists(url), try MaterializedFile.read(url) == expected else { throw NoteSplitError.undoConflict(url.lastPathComponent) }
            try coordinate(writing: url, options: .forDeleting) { try fm.removeItem(at: $0) }
        }

        return try withAccess {
            guard try currentData(sourcePath) == plan.sourceData else { throw NoteSplitError.sourceChanged }
            do {
                let outputGroup = destinationGroup ?? sourceGroup
                let dir = try groupDir(outputGroup)
                for entry in selected {
                    let existingPath: String?
                    if let day = entry.day {
                        let mapped = existingDays[day].flatMap { path -> String? in
                            guard !path.hasPrefix(GroupID.trash + "/"), let url = try? sheetURL(path), exists(url) else { return nil }
                            return path
                        }
                        existingPath = try mapped ?? dailyDateStyle.flatMap {
                            try DailyJournalSettings.existingPath(for: day, folder: outputGroup, dateStyle: $0, store: self)
                        }
                    } else { existingPath = nil }
                    if let day = entry.day, let existingPath, existingPath != sourcePath,
                       let existingURL = try? sheetURL(existingPath), exists(existingURL) {
                        let original = try currentData(existingPath)
                        let replacement: Data
                        if original == entry.exactData {
                            replacement = original
                        } else {
                            let old = String(decoding: original, as: UTF8.self)
                            let separator = old.hasSuffix("\n\n") ? "" : (old.hasSuffix("\n") ? "\n" : "\n\n")
                            replacement = original + Data(separator.utf8) + entry.exactData
                            try coordinate(writing: existingURL, options: .forReplacing) {
                                try replaceKeepingCreationDate(replacement, at: $0)
                            }
                        }
                        created.append(.init(path: existingPath, data: replacement, date: dayDate(day), originalData: original))
                        guard try MaterializedFile.read(existingURL) == replacement else {
                            throw NoteSplitError.verificationFailed(existingURL.lastPathComponent)
                        }
                        continue
                    }
                    let url = uniqueURL(in: dir, base: MarkdownText.slugify(entry.title))
                    try coordinate(writing: url) { try entry.exactData.write(to: $0, options: [.withoutOverwriting]) }
                    let date = dayDate(entry.day)
                    created.append(.init(path: rel(url), data: entry.exactData, date: date))
                    if let date { try fm.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: url.path) }
                    guard try MaterializedFile.read(url) == entry.exactData else { throw NoteSplitError.verificationFailed(url.lastPathComponent) }
                    if let date {
                        let attributes = try fm.attributesOfItem(atPath: url.path)
                        guard let made = attributes[.creationDate] as? Date,
                              WrittenDate.day(made, calendar.timeZone) == WrittenDate.day(date, calendar.timeZone)
                        else { throw NoteSplitError.verificationFailed(url.lastPathComponent + " date") }
                    }
                }

                let replacements = zip(selected, created).map { ($0.0.title, $0.1.path) }
                var dayReplacements: [String: (String, String)] = [:]
                for (entry, item) in zip(selected, created) {
                    if let day = entry.day { dayReplacements[day] = (entry.title, item.path) }
                }
                for projectPath in projectPaths {
                    let original = try currentData(projectPath)
                    guard let text = String(data: original, encoding: .utf8) else { throw LibraryError.io("Project unavailable") }
                    var next = ProjectFile.replacing(target: sourcePath, with: replacements, in: text, path: projectPath)
                    for (day, replacement) in dayReplacements {
                        next = ProjectFile.replacing(target: JournalPassages.target(path: sourcePath, day: day),
                                                     with: [replacement], in: next, path: projectPath)
                    }
                    guard next != text else { continue }
                    let replacement = Data(next.utf8)
                    let url = try sheetURL(projectPath)
                    try coordinate(writing: url, options: .forReplacing) { try replaceKeepingCreationDate(replacement, at: $0) }
                    guard try MaterializedFile.read(url) == replacement else { throw NoteSplitError.verificationFailed(url.lastPathComponent) }
                    changes.append(.init(path: projectPath, original: original, replacement: replacement))
                }

                guard try currentData(sourcePath) == plan.sourceData else { throw NoteSplitError.sourceChanged }
                let trashed = try trashSheet(sourcePath)
                return NoteSplitResult(sourcePath: sourcePath, sourceGroup: sourceGroup, sourceData: plan.sourceData,
                                       trashedPath: trashed, created: created, projects: changes)
            } catch {
                for change in changes.reversed() {
                    if let url = try? sheetURL(change.path), (try? MaterializedFile.read(url)) == change.replacement {
                        try? coordinatedWrite(String(decoding: change.original, as: UTF8.self), to: url)
                    }
                }
                for item in created.reversed() {
                    if let original = item.originalData, let url = try? sheetURL(item.path), (try? MaterializedFile.read(url)) == item.data {
                        try? coordinate(writing: url, options: .forReplacing) { try replaceKeepingCreationDate(original, at: $0) }
                    } else {
                        try? remove(item.path, expected: item.data)
                    }
                }
                throw error
            }
        }
    }

    /// Reverses a completed split. Generated notes modified since the split are never deleted.
    func undoSplit(_ result: NoteSplitResult) throws {
        try withAccess {
            for change in result.projects {
                let url = try sheetURL(change.path)
                guard exists(url), try MaterializedFile.read(url) == change.replacement else {
                    throw NoteSplitError.undoConflict(url.lastPathComponent)
                }
            }
            for item in result.created {
                let url = try sheetURL(item.path)
                guard exists(url), try MaterializedFile.read(url) == item.data else { throw NoteSplitError.undoConflict(url.lastPathComponent) }
            }
            let restored = try restoreSheet(result.trashedPath)
            let final: String
            if result.sourceGroup.isEmpty { final = restored }
            else { final = try moveSheet(restored, to: result.sourceGroup) }
            guard final == result.sourcePath else { throw NoteSplitError.undoConflict((final as NSString).lastPathComponent) }
            for change in result.projects {
                let url = try sheetURL(change.path)
                try coordinate(writing: url, options: .forReplacing) { try replaceKeepingCreationDate(change.original, at: $0) }
            }
            for item in result.created.reversed() {
                let url = try sheetURL(item.path)
                if let original = item.originalData {
                    try coordinate(writing: url, options: .forReplacing) { try replaceKeepingCreationDate(original, at: $0) }
                } else {
                    try coordinate(writing: url, options: .forDeleting) { try fm.removeItem(at: $0) }
                }
            }
        }
    }

    func duplicateSheet(_ rel: String) throws -> String {
        let (content, _) = try read(rel)
        let title = MarkdownText.titleFor(content, filename: (rel as NSString).lastPathComponent)
        let group = (rel as NSString).deletingLastPathComponent
        return try createSheet(in: group, content: content, title: "\(title) copy")
    }

    private static let untitled = try! NSRegularExpression(pattern: "^untitled(-\\d+)?$", options: .caseInsensitive)

    static func isUntitledName(_ base: String) -> Bool {
        untitled.firstMatch(in: base, range: NSRange(location: 0, length: (base as NSString).length)) != nil
    }

    /// Save content. A sheet still named `untitled*.md` is renamed to its title's
    /// slug once it has one (never a project's Claude Code note: its name is Claude Code's).
    /// Returns the (possibly new) relative path.
    func writeSheet(_ rel: String, content: String) throws -> String {
        try withAccess {
            var url = try sheetURL(rel)
            guard exists(url) else { throw LibraryError.notFound("Sheet") }
            try coordinatedWrite(content, to: url)
            let base = url.deletingPathExtension().lastPathComponent
            if Self.isUntitledName(base), !ClaudeCodeNotes.isNotePath(rel), let title = MarkdownText.titleFromContent(content), MarkdownText.slugify(title) != "untitled" {
                let next = uniqueURL(in: url.deletingLastPathComponent(), base: MarkdownText.slugify(title))
                try coordinatedMove(url, to: next)
                url = next
            }
            return self.rel(url)
        }
    }

    /// Rename: set the title heading in the content and rename the file to match.
    func renameSheet(_ rel: String, to newTitle: String) throws -> String {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard !title.isEmpty else { throw LibraryError.nameRequired }
        let (content, _) = try read(rel)
        return try withAccess {
            let url = try sheetURL(rel)
            let heading = try! NSRegularExpression(pattern: #"^(\s{0,3}#{1,6}\s+).+$"#, options: .anchorsMatchLines)
            let ns = content as NSString
            let next: String
            if let m = heading.firstMatch(in: content, range: NSRange(location: 0, length: ns.length)) {
                let prefix = ns.substring(with: m.range(at: 1))
                next = ns.replacingCharacters(in: m.range, with: prefix + title)
            } else {
                next = "# \(title)\n\n\(content)"
            }
            try coordinatedWrite(next, to: url)
            let target = uniqueURL(in: url.deletingLastPathComponent(), base: MarkdownText.slugify(title), ignoring: url)
            if target.standardizedFileURL != url.standardizedFileURL { try coordinatedMove(url, to: target) }
            return self.rel(target)
        }
    }

    /// Keep the read and conditional replacement inside one coordination scope.
    /// Returning nil leaves the file alone; a missing file is created without overwriting.
    func updateFile(_ rel: String, transform: (String?) throws -> String?) throws -> URL? {
        try withAccess {
            let url = try sheetURL(rel)
            try MaterializedFile.requireMaterialized(url)
            guard !rel.hasPrefix(GroupID.trash + "/") else { throw LibraryError.cannotModify("Trash") }
            var written: URL?
            try coordinate(writing: url) { coordinated in
                let present = exists(coordinated)
                let current = present ? try MaterializedFile.string(coordinated, encoding: .utf8) : nil
                guard let next = try transform(current) else { return }
                if present {
                    try replaceKeepingCreationDate(Data(next.utf8), at: coordinated)
                } else {
                    try Data(next.utf8).write(to: coordinated, options: [.withoutOverwriting])
                }
                written = url
            }
            return written
        }
    }

    /// Write a sheet at an exact path, creating its folders (sync writers; the path is guarded).
    func writeCreatingFolders(_ rel: String, content: String) throws -> URL {
        try withAccess {
            let url = try sheetURL(rel)
            guard !rel.hasPrefix(GroupID.trash + "/") else { throw LibraryError.cannotModify("Trash") }
            let dir = url.deletingLastPathComponent()
            if !exists(dir) {
                try coordinate(writing: dir) { u in try fm.createDirectory(at: u, withIntermediateDirectories: true) }
            }
            try coordinatedWrite(content, to: url)
            return url
        }
    }

    /// Deletes an exact generated project file through file coordination. Missing is unchanged.
    func deleteGeneratedProjectFile(_ rel: String) throws -> URL? {
        try withAccess {
            guard rel.hasPrefix(ProjectFile.folder + "/") else { throw LibraryError.invalidPath }
            let url = try resolveSafe(rel)
            guard exists(url) else { return nil }
            try coordinate(writing: url, options: .forDeleting) { try fm.removeItem(at: $0) }
            return url
        }
    }

    /// Replaces an importer-owned meeting at an exact readable path. The old generated file is
    /// moved only while its bytes still match the ledger; an owner-edited file is preserved and
    /// the meeting document is created beside it.
    func replaceOwnedMeeting(from oldPath: String, to newPath: String, expectedHash: String,
                             content: String) throws -> URL {
        try withAccess {
            let old = try sheetURL(oldPath)
            let target = try sheetURL(newPath)
            guard !newPath.hasPrefix(GroupID.trash + "/") else { throw LibraryError.cannotModify("Trash") }
            let directory = target.deletingLastPathComponent()
            if !exists(directory) {
                try coordinate(writing: directory) { url in try fm.createDirectory(at: url, withIntermediateDirectories: true) }
            }
            if old.standardizedFileURL != target.standardizedFileURL, exists(old), !exists(target),
               let current = try? MaterializedFile.string(old, encoding: .utf8), GranolaLedger.hash(current) == expectedHash {
                try coordinatedMove(old, to: target)
            }
            try coordinatedWrite(content, to: target, createOnly: !exists(target))
            return target
        }
    }

    /// Move a sheet into another group ("" = Inbox), keeping its filename when free. Its pasted
    /// images go with it (`imagesToMove`); `movedImage` hears each one (old, new URL).
    func moveSheet(_ rel: String, to group: String, movedImage: (URL, URL) -> Void = { _, _ in }) throws -> String {
        try withAccess {
            let url = try sheetURL(rel)
            guard exists(url) else { throw LibraryError.notFound("Sheet") }
            guard group != GroupID.trash, !rel.hasPrefix(GroupID.trash + "/") else { throw LibraryError.cannotModify("Trash") }
            let dir = try groupDir(group)
            let target = uniqueURL(in: dir, base: url.deletingPathExtension().lastPathComponent)
            let images = imagesToMove(with: url)
            try coordinatedMove(url, to: target)
            moveImages(images, to: dir, movedImage)
            return self.rel(target)
        }
    }

    /// Move a file or folder into `.trash` (never a permanent delete).
    private func moveToTrash(_ url: URL) throws -> String {
        if !exists(trashURL) { try fm.createDirectory(at: trashURL, withIntermediateDirectories: true) }
        let ext = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)"
        let target = uniqueURL(in: trashURL, base: url.deletingPathExtension().lastPathComponent, ext: ext)
        try coordinatedMove(url, to: target)
        return rel(target)
    }

    func trashSheet(_ rel: String, movedImage: (URL, URL) -> Void = { _, _ in }) throws -> String {
        try withAccess {
            let url = try sheetURL(rel)
            guard exists(url) else { throw LibraryError.notFound("Sheet") }
            guard !rel.hasPrefix(GroupID.trash + "/") else { throw LibraryError.cannotModify("a sheet already in Trash") }
            let images = imagesToMove(with: url)
            let trashed = try moveToTrash(url)
            moveImages(images, to: trashURL, movedImage)
            return trashed
        }
    }

    /// Moves a file beside a project's `project.md` (a PDF, an image, a table) to the Trash and
    /// returns its Trash path; never `project.md`, EC Pad's own files or a folder.
    func trashProjectFile(_ rel: String) throws -> String {
        try withAccess {
            guard rel.hasPrefix(ProjectFile.folder + "/"), !LibraryFiles.isOwnProjectPath(rel) else {
                throw LibraryError.invalidPath
            }
            let url = try resolveSafe(rel)
            guard exists(url), !isDirectory(url) else { throw LibraryError.notFound("File") }
            return try moveToTrash(url)
        }
    }

    /// A PDF, book or picture a folder keeps beside its notes (`trashFolderPDF`).
    private static func isFolderFile(_ rel: String) -> Bool {
        rel.lowercased().hasSuffix(".pdf") || BookStore.isBookFile(rel) || AnnotatableFile.kind(of: rel) == .picture
    }

    /// Moves a PDF kept in a library folder (Save PDF to…), a book or a picture with no folder to
    /// the Trash; returns its Trash path.
    func trashFolderPDF(_ rel: String) throws -> String {
        try withAccess {
            guard Self.isFolderFile(rel), !rel.hasPrefix(GroupID.trash + "/"),
                  !rel.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { throw LibraryError.invalidPath }
            let url = try resolveSafe(rel)
            guard exists(url), !isDirectory(url), !isProjectDirectory(url.deletingLastPathComponent()) else { throw LibraryError.notFound("File") }
            return try moveToTrash(url)
        }
    }

    /// Undo of `trashFolderPDF`: back to `original` (` -2` when taken) while its folder exists.
    func restoreFolderPDF(_ trashed: String, to original: String) throws -> String {
        try withAccess {
            guard trashed.hasPrefix(GroupID.trash + "/"), Self.isFolderFile(original) else {
                throw LibraryError.invalidPath
            }
            let source = try resolveSafe(trashed)
            let target = try resolveSafe(original)
            let folder = target.deletingLastPathComponent()
            guard exists(source), isDirectory(folder) else { throw LibraryError.notFound("File") }
            let destination = uniqueURL(in: folder, base: target.deletingPathExtension().lastPathComponent, ext: "." + target.pathExtension)
            try coordinatedMove(source, to: destination)
            return rel(destination)
        }
    }

    /// Puts a trashed project file back at `original` (`name-2.ext` when that is taken) and
    /// returns where it went.
    func restoreProjectFile(_ trashed: String, to original: String) throws -> String {
        try withAccess {
            guard trashed.hasPrefix(GroupID.trash + "/"), original.hasPrefix(ProjectFile.folder + "/") else { throw LibraryError.invalidPath }
            let source = try resolveSafe(trashed)
            let target = try resolveSafe(original)
            let folder = target.deletingLastPathComponent()
            guard exists(source), isDirectory(folder) else { throw LibraryError.notFound("File") }
            let ext = target.pathExtension.isEmpty ? "" : ".\(target.pathExtension)"
            let destination = uniqueURL(in: folder, base: target.deletingPathExtension().lastPathComponent, ext: ext)
            try coordinatedMove(source, to: destination)
            return rel(destination)
        }
    }

    /// Put a trashed sheet back into the Inbox (library root), with its pasted images.
    func restoreSheet(_ rel: String, movedImage: (URL, URL) -> Void = { _, _ in }) throws -> String {
        try withAccess {
            let url = try sheetURL(rel)
            guard rel.hasPrefix(GroupID.trash + "/"), exists(url) else { throw LibraryError.notFound("Trashed sheet") }
            let target = uniqueURL(in: root, base: url.deletingPathExtension().lastPathComponent)
            let images = imagesToMove(with: url)
            try coordinatedMove(url, to: target)
            moveImages(images, to: root, movedImage)
            return self.rel(target)
        }
    }

    // MARK: - Images (see NoteImages.swift)

    /// Save a pasted or dropped picture beside the note `rel` as
    /// `<note-stem>-image-<yyyyMMdd-HHmmss>[-n].<ext>` (coordinated, never overwriting) and return
    /// its URL. Refused for a note in Trash and for images over `NoteImages.maxBytes`.
    func writeImage(_ image: IncomingImage, besideNote rel: String, date: Date = Date()) throws -> URL {
        try withAccess {
            let note = try sheetURL(rel)
            guard !rel.hasPrefix(GroupID.trash + "/") else { throw LibraryError.cannotModify("Trash") }
            guard image.data.count <= NoteImages.maxBytes else { throw LibraryError.io(NoteImages.tooLargeMessage) }
            let dir = note.deletingLastPathComponent()
            let name = NoteImages.fileName(stem: note.deletingPathExtension().lastPathComponent, date: date, ext: image.ext) {
                exists(dir.appendingPathComponent($0))
            }
            let url = dir.appendingPathComponent(name)
            try coordinate(writing: url) { u in try image.data.write(to: u, options: [.withoutOverwriting]) }
            return url
        }
    }

    /// The pictures that travel with the note at `url`: files EC Pad saved for a paste or drop
    /// (`NoteImages.isPastedName`) that it links by bare name in its own folder and no other note
    /// in that folder links. Read before the note moves (uncoordinated, like the scan).
    private func imagesToMove(with url: URL) -> [URL] {
        guard let text = try? MaterializedFile.string(url, encoding: .utf8) else { return [] }
        let dir = url.deletingLastPathComponent()
        var images = NoteImages.referencedNames(in: text).filter(NoteImages.isPastedName).sorted()
            .map { dir.appendingPathComponent($0) }
            .filter { exists($0) && !isDirectory($0) }
        guard !images.isEmpty else { return [] }
        for other in entries(dir) where Self.isSheet(other.lastPathComponent) && other.standardizedFileURL != url.standardizedFileURL {
            guard let shared = try? MaterializedFile.string(other, encoding: .utf8) else { continue }
            let used = NoteImages.referencedNames(in: shared)
            images.removeAll { used.contains($0.lastPathComponent) }
            if images.isEmpty { break }
        }
        return images
    }

    /// Move each image into `dir` under its own name (the note links it by that name); one whose
    /// name is taken there stays put.
    private func moveImages(_ images: [URL], to dir: URL, _ moved: (URL, URL) -> Void) {
        for image in images {
            let target = dir.appendingPathComponent(image.lastPathComponent)
            guard target.standardizedFileURL != image.standardizedFileURL, !exists(target) else {
                Self.log.error("image move skipped: name taken in the destination")
                continue
            }
            do {
                try coordinatedMove(image, to: target)
                moved(image, target)
            } catch {
                let e = error as NSError
                Self.log.error("image move failed: \(e.domain, privacy: .public) \(e.code, privacy: .public)")
            }
        }
    }

    /// Copy the images `text` links by bare name from `folder` (outside the library: the Draft
    /// pane's) to sit beside the note `rel`, under the same names (a taken name is skipped).
    func copyImages(linkedIn text: String, from folder: URL, besideNote rel: String) throws -> [URL] {
        try withAccess {
            let dir = try sheetURL(rel).deletingLastPathComponent()
            var copied: [URL] = []
            for name in NoteImages.referencedNames(in: text).sorted() {
                let source = folder.appendingPathComponent(name)
                let target = dir.appendingPathComponent(name)
                guard exists(source), !exists(target) else { continue }
                try coordinate(writing: target) { u in try fm.copyItem(at: source, to: u) }
                copied.append(target)
            }
            return copied
        }
    }

    func emptyTrash() throws {
        try withAccess {
            for url in entries(trashURL) {
                try coordinate(writing: url, options: .forDeleting) { u in try fm.removeItem(at: u) }
            }
        }
    }

    // MARK: - Groups

    private func cleanName(_ name: String) throws -> String {
        var n = name.replacingOccurrences(of: #"[/\\:\u0000]"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while n.hasPrefix(".") { n.removeFirst() }
        guard !n.isEmpty else { throw LibraryError.nameRequired }
        return String(n.prefix(120))
    }

    private func groupURL(_ rel: String) throws -> URL {
        let url = try resolveSafe(rel)
        if url == root { throw LibraryError.cannotModify("the library root") }
        if url == trashURL.standardizedFileURL || url.path.hasPrefix(trashURL.standardizedFileURL.path + "/") {
            throw LibraryError.cannotModify("Trash")
        }
        return url
    }

    /// The folder at `rel`, made (with its parents) when it isn't there; one that is stays as it
    /// is (never a "-2" beside it, unlike `createGroup`).
    func ensureFolder(_ rel: String) throws {
        try withAccess {
            guard !rel.isEmpty else { return }
            let url = try resolveSafe(rel)
            guard !isDirectory(url) else { return }
            try coordinate(writing: url) { u in try fm.createDirectory(at: u, withIntermediateDirectories: true) }
        }
    }

    func createGroup(in parent: String, name: String) throws -> String {
        try withAccess {
            let dir = try groupDir(parent)
            let url = uniqueURL(in: dir, base: try cleanName(name), ext: "")
            try coordinate(writing: url) { u in try fm.createDirectory(at: u, withIntermediateDirectories: false) }
            return rel(url)
        }
    }

    func renameGroup(_ rel: String, to name: String) throws -> String {
        try withAccess {
            let url = try groupURL(rel)
            let target = uniqueURL(in: url.deletingLastPathComponent(), base: try cleanName(name), ext: "", ignoring: url)
            if target.standardizedFileURL != url { try coordinatedMove(url, to: target) }
            return self.rel(target)
        }
    }

    func duplicateGroup(_ rel: String) throws -> String {
        try withAccess {
            let url = try groupURL(rel)
            guard isDirectory(url) else { throw LibraryError.notFound("Group") }
            let target = uniqueURL(in: url.deletingLastPathComponent(), base: "\(url.lastPathComponent) copy", ext: "")
            var coordError: NSError?
            var inner: Error?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], writingItemAt: target, options: .forReplacing, error: &coordError) { a, b in
                do { try fm.copyItem(at: a, to: b) } catch { inner = error }
            }
            if let e = coordError ?? inner { throw e }
            return self.rel(target)
        }
    }

    func trashGroup(_ rel: String) throws -> String {
        try withAccess {
            let url = try groupURL(rel)
            guard isDirectory(url) else { throw LibraryError.notFound("Group") }
            return try moveToTrash(url)
        }
    }
}
