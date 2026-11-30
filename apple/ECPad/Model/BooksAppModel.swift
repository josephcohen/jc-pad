import Foundation
import ImageIO
import PencilKit
import UniformTypeIdentifiers

/// Books in the app (2026-11-11): cards in a folder's list, the reader, importing an EPUB
/// (Import to Annotate…, Open In / Share), and their passages on the Highlights page.
extension AppModel {
    /// The books kept in `folder`, by name.
    func folderBooks(in folder: String) -> [Project.File] {
        snapshot.folderBooks.filter { ($0.path as NSString).deletingLastPathComponent == folder }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Opens the book at a library path in the reader (its saved place, or `anchor`).
    func openBook(_ path: String, at anchor: BookTextAnchor? = nil) {
        guard isUsable, let url = libraryFileURL(path) else { return }
        flushSave()
        Task { @MainActor in
            do { try await books.openBook(at: url, path: path, anchor: anchor) }
            catch { report(error, title: "Couldn't Open Book") }
        }
    }

    func closeBook() { books.closeReader() }

    /// An EPUB from outside the library (Files, Open In, Share): checked first (a copy-protected
    /// or damaged book is refused with its reason and nothing is copied), then copied into
    /// `Books/` and returned as a library path.
    func importBook(from url: URL) async throws -> String {
        guard isUsable, let store else { throw AnnotateImportError.noLibrary }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let book = try await Task.detached(priority: .userInitiated) { try EPUBParser.parse(url: url) }.value
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else {
            throw EPUBError.notAnEPUB
        }
        let name = BookStore.importName(title: book.title, fallback: url.deletingPathExtension().lastPathComponent)
        let path = try await Task.detached(priority: .userInitiated) { try store.importBook(from: url, name: name) }.value
        recordOwnWrite(path)
        await refresh()
        return path
    }

    /// Open In / Share an `.epub`: imported into `Books/` and opened (no project question).
    func receiveIncomingBook(_ url: URL, removeAfterCopy: Bool) {
        Task { @MainActor in
            do {
                let path = try await importBook(from: url)
                if removeAfterCopy { try? FileManager.default.removeItem(at: url) }
                openBook(path)
            } catch {
                report(error, title: "Couldn't Add Book")
            }
        }
    }

    // MARK: Highlights page

    /// A book's passage: the book is still in the library (where it was last opened from).
    func bookHighlightSourceExists(_ highlight: Highlight) -> Bool {
        guard let bookID = highlight.bookID else { return false }
        return bookPath(bookID: bookID, hint: highlight.bookPath) != nil
    }

    /// Where the book with `bookID` is now: its last path if a book is still there, else nil.
    func bookPath(bookID: String, hint: String?) -> String? {
        let paths = Set(snapshot.folderBooks.map(\.path))
        if let hint, paths.contains(hint) { return hint }
        if let path = books.state(bookID)?.path, paths.contains(path) { return path }
        return nil
    }

    func openBookHighlight(_ highlight: Highlight) {
        guard let bookID = highlight.bookID, let path = bookPath(bookID: bookID, hint: highlight.bookPath) else { return }
        openBook(path, at: highlight.anchor)
    }

    #if DEBUG
    /// UI tests (`-ecpad.bookTestFixture YES`): the sample book in `Books/`, written once.
    func seedTestBookIfAsked() {
        guard UserDefaults.standard.bool(forKey: "ecpad.bookTestFixture"), let library = libraryURL else { return }
        let folder = library.appendingPathComponent(BookStore.importFolder, isDirectory: true)
        let file = folder.appendingPathComponent("The Mill at Evening.epub")
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? EPUBFixture.epub3(chapters: 3).write(to: file)
        scheduleRefresh()
    }
    #endif
}

// MARK: Create Note from Highlights

extension AppModel {
    /// "Create Note from Highlights" (the reader's “…”): the book's highlights and margin notes
    /// in the book's one note (`writeBookNote`): in `Highlights/` the first time (`# Highlights:
    /// Title`, author, quotes with chapter and date, typed notes as paragraphs, handwriting as
    /// pictures beside the note), the note made earlier (at the root included) when there is one;
    /// then only what is new, appended at its end. Quotes already saved there automatically are
    /// not written again. The note's text is never rewritten; a note since moved to the Trash or
    /// deleted starts a new one. Returns the note's path and how many items were added.
    @discardableResult
    func saveBookNote(_ reader: BookReader) async throws -> (path: String, added: Int) {
        guard isUsable else { throw AnnotateImportError.noLibrary }
        await reader.flushMargin?()
        flushSave()
        guard let result = try writeBookNote(reader.state) else { throw BookNoteError.nothingToSave }
        reader.recordNote(BookNoteRecord(path: result.path, exported: result.ids))
        scheduleRefresh()
        return (result.path, result.added)
    }

    /// The book's note is still a live note (the scan may not have listed a note just made).
    func bookNoteExists(_ path: String) -> Bool {
        if snapshot.sheets.contains(where: { $0.path == path && !$0.isTrashed }) { return true }
        guard !path.hasPrefix(GroupID.trash + "/"), let url = libraryFileURL(path) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Handwriting as a picture: the ink on white (legible in either appearance), 2× its size.
    static func handwritingPNG(_ note: BookMarginNote) -> Data? {
        guard let data = note.drawing, let drawing = try? PKDrawing(data: data), !drawing.strokes.isEmpty else { return nil }
        let region = drawing.bounds.insetBy(dx: -8, dy: -8)
        let scale: CGFloat = 2
        guard let ink = MarkupExport.inkImage(drawing, region: region, scale: scale, dark: false),
              let context = CGContext(data: nil, width: ink.width, height: ink.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: ink.width, height: ink.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        context.draw(ink, in: bounds)
        guard let image = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// Opens the book's note (the reader closes first).
    func openBookNote(_ path: String) {
        closeBook()
        openFromDrawer(path)
        if usesPhoneStack { phoneShowDetail() }
    }
}

enum BookNoteError: LocalizedError {
    case nothingToSave
    var errorDescription: String? { "Highlight a passage or write in the margin first." }
}
