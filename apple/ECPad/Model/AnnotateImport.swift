import Foundation

/// Import to Annotate's errors, in the writer's words.
enum AnnotateImportError: LocalizedError, Equatable {
    case notNotionLink, noNotionToken, notionToken, notShared, emptyPage, noLibrary, offline
    /// Neither a Notion page, a Google Doc nor a Google Slides deck.
    case unsupportedLink
    /// A private deck (sign-in page, 401/403/404, not a PDF) or a published-to-the-web link.
    case slidesNotShared, slidesPublished, slidesFailed
    /// A private Doc (sign-in page, 401/403/404, HTML instead of Markdown), a published-to-the-web
    /// link, an export that failed, or a Doc with nothing in it.
    case docNotShared, docPublished, docFailed, emptyDoc
    /// The Mac's Import from Link: a Slides deck (its PDF flow is iPhone and iPad only), or a link
    /// that is neither a Google Doc nor a Notion page (the Mac has no PDF chooser to mention).
    case slidesOnMac, unsupportedMacLink
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notNotionLink: "That isn't a link to a Notion page. In Notion, use Share › Copy link."
        case .noNotionToken: "Add your Notion integration token in Settings › Notion first."
        case .notionToken: "Notion didn't accept the saved token. Check it in Settings › Notion."
        case .notShared: "Share this page with your JC Pad integration in Notion (••• › Connections)."
        case .emptyPage: "That Notion page has no text to annotate."
        case .noLibrary: "Open your library first."
        case .offline: "JC Pad couldn't connect. Check your internet connection and try again."
        case .unsupportedLink: "Paste a link to a Notion page, a Google Doc or a Google Slides deck, or choose a PDF."
        case .slidesNotShared:
            "JC Pad can't open that deck. In Google Slides, set Share to “Anyone with the link”, or use File › Download › PDF and choose the file here."
        case .slidesPublished:
            "That's a “Publish to the web” link. Open the deck in Google Slides and use Share › Copy link instead."
        case .slidesFailed: "Google Slides couldn't make a PDF of that deck. Try again in a moment."
        case .docNotShared:
            "JC Pad can't open that Doc. In Google Docs, set Share to “Anyone with the link”, then paste the link again."
        case .docPublished:
            "That's a “Publish to the web” link. Open the Doc in Google Docs and use Share › Copy link instead."
        case .docFailed: "Google Docs couldn't export that Doc. Try again in a moment."
        case .emptyDoc: "That Google Doc has no text to import."
        case .slidesOnMac: "Slides decks import on iPhone and iPad."
        case .unsupportedMacLink: "Paste a link to a Google Doc or a Notion page."
        case .failed(let message): message
        }
    }

    /// A Notion or network failure as the writer reads it.
    static func from(_ error: Error) -> AnnotateImportError {
        if let error = error as? AnnotateImportError { return error }
        switch error {
        case NotionError.token: return .notionToken
        case NotionError.access: return .notShared
        case is URLError: return .offline
        default: return .failed(error.localizedDescription)
        }
    }
}

/// What Import to Annotate opens after its sheet closes: the imported PDF in the annotator, or
/// Mark Up with Pencil on the Notion page's new note (now the open note).
enum AnnotateImportNext: Equatable {
    case document(MarkupPackage)
    case markUpOpenNote
    /// A Google Doc's new note, already open to read and edit: nothing more.
    case openNote
    /// An EPUB added to `Books/`: it opens in the reader.
    case book(String)
}

enum AnnotateImport {
    /// Where a pasted link goes: one field takes a Notion page, a Google Doc or a Google Slides deck.
    enum LinkKind: Equatable { case notion, googleDoc, googleSlides, unsupported }

    static func linkKind(_ link: String) -> LinkKind {
        if GoogleSlides.parse(link) != .other { return .googleSlides }
        if GoogleDocs.parse(link) != .other { return .googleDoc }
        if NotionClient.pageID(fromLink: link) != nil { return .notion }
        return .unsupported
    }

    /// The note a Notion page or a Google Doc becomes: its title as the heading, the page, then
    /// one line linking it ("From Notion:", "From Google Docs:").
    static func noteText(title: String, markdown: String, url: String, source: String = "Notion") -> String {
        let heading = noteTitle(title)
        let body = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["# \(heading)", body, "From \(source): [\(heading)](\(url))"]
            .filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n"
    }

    /// One line, never empty; Markdown link brackets would break the source line.
    static func noteTitle(_ title: String) -> String {
        let line = title.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
            .trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? "Untitled" : line
    }

    /// The one web link a drop carries (Mac sidebar and note list): its URL item when it is an
    /// http(s) link, never a file; else plain text that is exactly one http(s) link, surrounding
    /// whitespace allowed. Several links, a link inside other text, or another scheme: nil.
    static func droppedLink(url: URL?, text: String?) -> String? {
        if let url, !url.isFileURL, isWebLink(url.absoluteString) { return url.absoluteString }
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace), isWebLink(trimmed) else { return nil }
        return trimmed
    }

    /// A dropped link the Mac acts on: a Google Doc or a Notion page imports, a Slides deck says it
    /// imports on iPhone and iPad; any other link is left alone, with nothing said.
    static func takesDroppedLink(_ link: String) -> Bool { linkKind(link) != .unsupported }

    private static func isWebLink(_ text: String) -> Bool {
        guard let components = URLComponents(string: text),
              ["http", "https"].contains(components.scheme?.lowercased() ?? "") else { return false }
        return components.host?.isEmpty == false
    }
}

extension AppModel {
    /// A Notion page (from a pasted link) becomes a note at the root, opened; the caller then starts
    /// Mark Up with Pencil on it (`markUpCurrentNote`), so Revise with Claude works on it.
    /// `group`: the root, or the folder a link was dropped on (Mac). `project`: the project the
    /// list shows (`newNoteProject`): the note goes where its new notes go and is listed in it.
    /// Returns the new note's path.
    @discardableResult
    func importNotionPage(link: String, into group: String = GroupID.inbox, project: String? = nil) async throws -> String {
        let note = try await writeNotionNote(link: link, into: project == nil ? group : projectNoteFolder)
        let path = note.path
        if let project, self.project(project) != nil { listInProject(project, path: path, title: note.title) }
        openFromDrawer(path)
        Task { await refresh() }
        return path
    }

    /// The read and the note behind `importNotionPage`, without opening it (a project's Notion
    /// page, `ProjectLinkImport.swift`, lists the note before it shows it): the new note's path and title.
    func writeNotionNote(link: String, into group: String) async throws -> (path: String, title: String) {
        guard let id = NotionClient.pageID(fromLink: link) else { throw AnnotateImportError.notNotionLink }
        guard let client = notionImportClient() else { throw AnnotateImportError.noNotionToken }
        guard isUsable, store != nil else { throw AnnotateImportError.noLibrary }
        let page: NotionPageExport
        do { page = try await client.pageMarkdown(id: id) } catch { throw AnnotateImportError.from(error) }
        guard !page.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AnnotateImportError.emptyPage
        }
        // The Mac's sheet was cancelled while Notion answered: no note.
        try Task.checkCancellation()
        // The library may have closed or locked while Notion answered.
        guard isUsable, let store else { throw AnnotateImportError.noLibrary }
        let title = AnnotateImport.noteTitle(page.title)
        let content = AnnotateImport.noteText(title: title, markdown: page.markdown, url: page.url)
        return (try store.createSheet(in: group, content: content, title: title), title)
    }

    /// A Google Doc shared by link becomes a note at the root, opened to read and edit: a one-way
    /// copy of its Markdown export (`GoogleDocs`), titled from the Doc, ending with a link to it.
    /// The temporary download is removed whatever happens. `group`: the root, or the folder a link
    /// was dropped on (Mac). `project`: as `importNotionPage`'s. Returns the new note's path.
    @discardableResult
    func importGoogleDoc(link: String, into group: String = GroupID.inbox, project: String? = nil) async throws -> String {
        let note = try await writeGoogleDocNote(link: link, into: project == nil ? group : projectNoteFolder)
        let path = note.path
        if let project, self.project(project) != nil { listInProject(project, path: path, title: note.title) }
        openFromDrawer(path)
        Task { await refresh() }
        return path
    }

    /// The download and the note behind `importGoogleDoc`, without opening it (a project's Doc,
    /// `ProjectGoogleDoc.swift`, lists the note before it shows it): the new note's path and title.
    func writeGoogleDocNote(link: String, into group: String) async throws -> (path: String, title: String) {
        let documentID: String
        switch GoogleDocs.parse(link) {
        case .document(let id): documentID = id
        case .published: throw AnnotateImportError.docPublished
        case .other: throw AnnotateImportError.unsupportedLink
        }
        guard isUsable, store != nil else { throw AnnotateImportError.noLibrary }
        let download: GoogleSlides.Download
        do { download = try await docsTransport(GoogleDocs.exportURL(documentID: documentID)) }
        catch { throw AnnotateImportError.from(error) }
        defer { try? FileManager.default.removeItem(at: download.file) }
        // Reading and cleaning a Doc with images (megabytes of base64) stays off the main actor.
        let note = try await Task.detached(priority: .userInitiated) {
            let export = try GoogleDocs.check(download)
            return GoogleDocs.note(markdown: export.markdown, name: export.name)
        }.value
        guard !note.body.isEmpty else { throw AnnotateImportError.emptyDoc }
        // The Mac's sheet was cancelled while Google answered: no note.
        try Task.checkCancellation()
        // The library may have closed or locked while Google answered.
        guard isUsable, let store else { throw AnnotateImportError.noLibrary }
        let title = AnnotateImport.noteTitle(note.title)
        let content = AnnotateImport.noteText(title: title, markdown: note.body,
                                              url: GoogleDocs.editLink(documentID: documentID), source: "Google Docs")
        return (try store.createSheet(in: group, content: content, title: title), title)
    }

    /// A PDF or a picture chosen in Import to Annotate becomes a document package (a picture as a
    /// one-page PDF of it, `PicturePDF`); the caller opens it (`markup.selected`). The file is also
    /// kept in the library (2026-11-18, `keepFileToAnnotate`) and the markup becomes that file's:
    /// All lists it, it shows with its marks, and its pen reopens this markup. The chosen file
    /// itself is never changed.
    func importPDFToAnnotate(from url: URL, title: String? = nil) async throws -> MarkupPackage {
        guard isUsable else { throw AnnotateImportError.noLibrary }
        let name = title ?? url.deletingPathExtension().lastPathComponent
        // The package first: it reads and checks the file, so nothing unreadable is kept.
        let package = AnnotatableFile.kind(of: url.lastPathComponent) == .picture
            ? try await markup.importPicture(from: url, title: name)
            : try await markup.importPDF(from: url, title: name)
        guard let kept = await keepFileToAnnotate(url) else { return package }
        do { return try markup.recordSourceFile(kept, for: package) } catch {
            LibraryStore.log.error("import to annotate: the markup was not tied to its file: \(error.localizedDescription, privacy: .public)")
            return package
        }
    }

    /// Where Import to Annotate keeps its file: in the project the list shows, as that project's
    /// file (the rule a new note follows, `newNoteProject`), else at the root. Nil when it could
    /// not be copied (over 200 MB, say): the file is still annotated, as before, without a copy.
    private func keepFileToAnnotate(_ url: URL) async -> String? {
        if let folder = newNoteProject { return await addFilesToProjectReturningPaths(folder: folder, urls: [url]).first }
        guard let store else { return nil }
        do {
            let copy = try await Task.detached(priority: .userInitiated) { try store.copyFileToRoot(url) }.value
            guard self.store?.root == store.root else { return nil }
            recordOwnWrite(copy.path)
            scheduleRefresh()
            return copy.path
        } catch {
            LibraryStore.log.error("import to annotate: the file was not kept: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// A Google Slides deck shared by link becomes a document package (its PDF export), titled
    /// from the export's file name; the pasted link is kept as its source. The temporary download
    /// is removed whatever happens.
    func importGoogleSlides(link: String) async throws -> MarkupPackage {
        let deckID: String
        switch GoogleSlides.parse(link) {
        case .deck(let id): deckID = id
        case .published: throw AnnotateImportError.slidesPublished
        case .other: throw AnnotateImportError.unsupportedLink
        }
        guard isUsable else { throw AnnotateImportError.noLibrary }
        let download: GoogleSlides.Download
        do { download = try await slidesTransport(GoogleSlides.exportURL(deckID: deckID)) }
        catch { throw AnnotateImportError.from(error) }
        defer { try? FileManager.default.removeItem(at: download.file) }
        let title = try GoogleSlides.check(download)
        // The library may have closed or locked while Google answered.
        guard isUsable else { throw AnnotateImportError.noLibrary }
        return try await markup.importPDF(from: download.file, title: title,
                                          sourceURL: link.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The sheet closes first; what it imported opens once it has gone, since the annotator's
    /// full-screen cover can't present over a sheet that is still on screen.
    func finishAnnotateImport(_ next: AnnotateImportNext) {
        annotateImportNext = next
        showAnnotateImport = false
    }

    /// The sheet's onDismiss.
    func annotateImportDismissed() {
        guard let next = annotateImportNext else { return }
        annotateImportNext = nil
        switch next {
        case .document(let package): markup.selected = package
        case .markUpOpenNote: markUpCurrentNote()
        case .openNote: break
        case .book(let path): openBook(path)
        }
    }

    /// A project's (or a folder's) PDF or picture: the pen opens its markup with its ink (one per
    /// file, 2026-11-17: each Annotate used to import a new, blank copy), else imports a copy (a
    /// picture as a one-page PDF of it, 2026-11-17) and opens it. The file is never changed.
    func annotateProjectFile(_ item: ProjectItem) {
        if let existing = markup.documentMarkup(forFile: item.target) { markup.selected = existing; return }
        guard let kind = AnnotatableFile.kind(of: item.target), let url = libraryFileURL(item.target) else { return }
        Task {
            do {
                guard isUsable else { throw AnnotateImportError.noLibrary }
                switch kind {
                case .pdf: markup.selected = try await markup.importPDF(from: url, title: item.title, sourceFile: item.target)
                case .picture: markup.selected = try await markup.importPicture(from: url, title: item.title, sourceFile: item.target)
                }
            } catch { report(error, title: kind == .pdf ? "Couldn't Annotate PDF" : "Couldn't Annotate Picture") }
        }
    }

    /// The PDF or picture the screen shows, which the top-right corner's pen draws on
    /// (`AnnotatableFile.penFile`); nil on a note (its own Mark Up) and wherever nothing is drawable.
    var penFile: ProjectItem? {
        let file = projectPreview.flatMap { projectFileMetadata($0.target) }
        return AnnotatableFile.penFile(preview: projectPreview, coveredByPage: detailPage != nil || projectReadAllFolder != nil,
                                       listed: file != nil, downloaded: file?.contentAvailable != false)
    }

    /// The file at `path` has a markup (its pen shows it filled), as last listed.
    func fileHasMarkup(_ path: String) -> Bool {
        markup.packages.contains { $0.isDocument && $0.sourceFile == path }
    }
}
