import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import CryptoKit
import Foundation
import ImageIO
import PDFKit

struct MarkupParagraph: Codable, Equatable, Sendable {
    var label: String
    var id: String
    var location: Int
    var length: Int
    var text: String

    var range: NSRange { NSRange(location: location, length: length) }

    static func numbered(_ paragraphs: [MarginParagraph]) -> [MarkupParagraph] {
        paragraphs.enumerated().map { index, paragraph in
            MarkupParagraph(label: "¶\(index + 1)", id: paragraph.id, location: paragraph.range.location,
                            length: paragraph.range.length, text: paragraph.text)
        }
    }
}

/// Where Save PDF to… last put this package's annotated PDF: a library folder ("" is the root) or a
/// project, and the file written there, so saving again replaces that file.
struct MarkupSavedPDF: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case folder, project }
    var kind: Kind
    /// The folder's path, or the project's folder (`Projects/<name>`).
    var target: String
    /// The library path of the PDF written there.
    var file: String
}

/// A note copy drawn like the editor (2026-11-10, `MarkupEditorPage`): its page geometry, the
/// appearance it was made in, and where each numbered paragraph landed (page space, y up), kept
/// so Highlights and the reader never lay the note out again. Nil on copies made before: those
/// keep their white Letter sheet (`MarkupDocument.render`), never re-rendered.
struct MarkupPageStyle: Codable, Equatable, Sendable {
    struct Placement: Codable, Equatable, Sendable {
        var label: String
        var page: Int
        var x: CGFloat
        var y: CGFloat
        var width: CGFloat
        var height: CGFloat
        var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    var dark: Bool
    var width: CGFloat
    var height: CGFloat
    var gutter: CGFloat
    var top: CGFloat
    var bottom: CGFloat
    var pageCount: Int
    var placements: [Placement]

    /// The text column, where Highlights read (never "¶N" in the gutter or the footer).
    var bodyColumn: CGRect {
        CGRect(x: gutter - 2, y: bottom, width: width - 2 * gutter + 4, height: height - top / 2 - bottom)
    }
}

enum MarkupState: Codable, Equatable, Sendable {
    case waiting
    case applied(Date)
    case discarded
}

/// Everything needed to interpret a marked-up copy even after the note changes. It is kept beside
/// the PDF, drawings and flattened page images, never in the Markdown file itself.
///
/// Two kinds share the folder layout: a numbered copy of a note (`kind == nil`, the original
/// shape) and an imported PDF to annotate (`kind == .document`: no note, no paragraphs, no Claude;
/// `title` names it). The new keys are optional and omitted when nil, so a note copy's JSON is
/// unchanged and an older build decodes a document (it ignores the unknown keys). `savedPDF`
/// (2026-11-10) is optional the same way: packages written before it decode with nil.
///
/// A third kind (2026-11-11), `.overlay`: a note marked up on the live editor, its ink in
/// `overlay` (anchored to `paragraphs`), no PDF. Builds before it can't decode that kind, so they
/// skip the package entirely (never list, open, rewrite or clean it up) instead of showing a copy
/// with no pages; a newer overlay `version` is skipped here the same way.
///
/// The markup bar (2026-11-18) adds `paperFiles`: each page's PaperKit marks (`page-N.paper`:
/// shapes, text, Number badges and strokes) beside its `.drawing` (strokes only, kept for every
/// stroke reader) and its flattened `.png`. A package with anything besides strokes is written as
/// `schema` 2 (`shapesSchema`): builds before the bar load only schema 1, so they skip it instead
/// of opening it and saving its strokes over the shapes. Pure ink stays schema 1 with no `.paper`.
struct MarkupPackage: Codable, Equatable, Sendable, Identifiable {
    static let schema = 1
    /// A package whose pages have shapes, text or badges (`paperFiles`).
    static let shapesSchema = 2
    /// What this build opens. Shapes need the markup bar (macOS/iOS 27): on an older system this
    /// build has only the Pencil pages, which would save a document's strokes over its shapes,
    /// so there it skips a schema-2 package exactly as a build before the bar does.
    static var supportedSchemas: ClosedRange<Int> {
        #if SDK27
        if #available(macOS 27, iOS 27, *) { return schema...shapesSchema }
        #endif
        return schema...schema
    }
    enum Kind: String, Codable, Sendable { case document, overlay }

    var schema = Self.schema
    var id: String
    var notePath: String
    var noteText: String
    var paragraphs: [MarkupParagraph]
    var created: Date
    var state: MarkupState = .waiting
    var pageImages: [String] = []
    var drawingFiles: [String] = []
    /// Each page's PaperKit marks (`page-N.paper`, 2026-11-18; optional, omitted when nil: only
    /// a schema-2 package has them).
    var paperFiles: [String]?
    var typedComments: [String] = []
    var kind: Kind?
    var title: String?
    var sourceURL: String?
    var savedPDF: MarkupSavedPDF?
    /// A note copy drawn like the editor (nil: the original white sheet).
    var page: MarkupPageStyle?
    /// A note marked up on the live editor: its ink by paragraph (`kind == .overlay`).
    var overlay: MarkupOverlay?
    /// When a live-editor markup's ink was last saved (2026-11-13; optional, omitted when nil, so
    /// earlier builds decode it): the newest one is its note's markup (`MarkupStore.noteMarkups`).
    var modified: Date?
    /// The fingerprint (`inkFingerprint`) of the ink whose highlights were last read and recorded
    /// (2026-11-17; optional, omitted when nil). Different from the ink's: ink saved as it was
    /// drawn whose highlights were never read (the app killed before Done, another device's), read
    /// when the markup list is next read (`AppModel.reconcileMarkupHighlights`).
    var highlightedInk: String?

    /// A live-editor markup's ink, as a fingerprint (nil without ink): its groups' paragraphs,
    /// anchors and strokes.
    var inkFingerprint: String? {
        guard let groups = overlay?.groups else { return nil }
        var hash = SHA256()
        for group in groups {
            hash.update(data: Data("\(group.paragraph)|\(group.character)|\(group.side.rawValue)|".utf8))
            hash.update(data: group.drawing)
        }
        return hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// A document made from a library file (a project's PDF): its library path, so annotating that
    /// file again opens this markup with its ink instead of a new copy (2026-11-17; optional,
    /// omitted when nil).
    var sourceFile: String?

    /// Its ink's highlights have been read.
    var highlightsRead: Bool { highlightedInk != nil && highlightedInk == inkFingerprint }

    /// The fingerprint (`MarkupCarryOut.penFingerprint`) of the pen ink Claude read and carried out
    /// at Mark Up's Done, stamped with the pen ink left after its changes were applied (2026-11-17;
    /// optional, omitted when nil, so earlier builds decode the package; one that rewrites it drops
    /// the key, which only means the marks are read once more).
    var readInk: String?

    /// A live-editor markup's pen ink (every stroke but the highlighter's), as a fingerprint.
    var penInkFingerprint: String? { overlay.flatMap { MarkupCarryOut.penFingerprint($0.groups) } }

    /// It has pen ink Claude has not read: Done hands it to Claude.
    var needsReading: Bool {
        guard isOverlay, let pen = penInkFingerprint else { return false }
        return pen != readInk
    }

    static func newID() -> String { String(UUID().uuidString.lowercased().prefix(12)) }

    static func make(id: String = newID(), notePath: String,
                     text: String, created: Date = Date()) -> MarkupPackage {
        let paragraphs = MarkupParagraph.numbered(MarginParagraphs.blocks(text, path: notePath))
        return MarkupPackage(id: id, notePath: notePath, noteText: text, paragraphs: paragraphs, created: created)
    }

    /// An imported PDF: its pages are the document's own, kept as `markup.pdf`.
    static func document(id: String = newID(), title: String, sourceURL: String? = nil,
                         created: Date = Date()) -> MarkupPackage {
        MarkupPackage(id: id, notePath: "", noteText: "", paragraphs: [], created: created,
                      kind: .document, title: title, sourceURL: sourceURL)
    }

    /// Mark Up on the live editor (iPhone, iPad): a note's numbered paragraphs, no PDF yet. Its
    /// ink is added when it is saved.
    static func overlay(id: String = newID(), notePath: String, text: String, created: Date = Date()) -> MarkupPackage {
        var package = make(id: id, notePath: notePath, text: text, created: created)
        package.kind = .overlay
        return package
    }

    var isDocument: Bool { kind == .document }
    var isOverlay: Bool { kind == .overlay }
    var isWaiting: Bool { if case .waiting = state { true } else { false } }
    /// Which of two markups on one note is newer (its last save, else when it was made).
    var lastSaved: Date { modified ?? created }

    /// The inbox title: a document's own, else the note's file name.
    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        if isDocument { return "Untitled PDF" }
        return URL(fileURLWithPath: notePath).deletingPathExtension().lastPathComponent
    }
}

enum MarkupStore {
    static let relativeFolder = ".ecpad/markup"
    static let sidecarName = "markup.json"
    static let pdfName = "markup.pdf"

    static func root(in library: URL) -> URL {
        library.appendingPathComponent(relativeFolder, isDirectory: true)
    }

    static func folder(id: String, in root: URL) -> URL {
        root.appendingPathComponent(id, isDirectory: true)
    }

    static func write(_ package: MarkupPackage, in root: URL, coordinated: Bool = true) throws {
        let folder = folder(id: package.id, in: root)
        try writeData(to: folder.appendingPathComponent(sidecarName), createDirectory: folder, coordinated: coordinated) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(package)
        }
        // A document's PDF is the imported file itself (`importPDF`); an editor-styled copy's was
        // drawn once when it was made (`writeNoteCopy`). Never render over either; a live-editor
        // markup has none (its pictures are made when asked for).
        guard !package.isDocument, !package.isOverlay, package.page == nil else { return }
        let pdf = try MarkupDocument.render(package)
        try writeData(to: folder.appendingPathComponent(pdfName), createDirectory: folder, coordinated: coordinated) { pdf }
    }

    /// Copies the PDF at `source` into a new document package under `root` (as `markup.pdf`, so the
    /// annotator renders it like a note copy). Locked, unreadable and empty PDFs are refused before
    /// anything is written; any length is taken (2026-11-24: pages are drawn as they are shown). Synchronous file work: call it off the main actor.
    static func importPDF(from source: URL, title: String, sourceURL: String? = nil, sourceFile: String? = nil,
                          in root: URL, id: String = MarkupPackage.newID(), created: Date = Date(),
                          coordinated: Bool = true) throws -> MarkupPackage {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data = try readSource(source, coordinated: coordinated)
        try validatePDF(data)
        return try writeDocument(pdf: data, title: title, source: source, sourceURL: sourceURL, sourceFile: sourceFile,
                                 in: root, id: id, created: created, coordinated: coordinated)
    }

    /// A picture (PNG, JPEG, HEIC, …) as a new document package: a one-page PDF of it
    /// (`PicturePDF`), stored like an imported PDF; the picture itself is only read (a coordinated
    /// read brings an iCloud copy down first). Synchronous file work: call it off the main actor.
    static func importPicture(from source: URL, title: String, sourceFile: String? = nil, in root: URL,
                              id: String = MarkupPackage.newID(), created: Date = Date(),
                              coordinated: Bool = true) throws -> MarkupPackage {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let pdf = try PicturePDF.pdfData(fromPicture: try readSource(source, coordinated: coordinated))
        try validatePDF(pdf)
        return try writeDocument(pdf: pdf, title: title, source: source, sourceURL: nil, sourceFile: sourceFile,
                                 in: root, id: id, created: created, coordinated: coordinated)
    }

    /// A document package for `pdf`: the PDF first (a sidecar is never listed without its pages),
    /// then the sidecar, titled `title` (else the source's name).
    private static func writeDocument(pdf: Data, title: String, source: URL, sourceURL: String?, sourceFile: String?,
                                      in root: URL, id: String, created: Date, coordinated: Bool) throws -> MarkupPackage {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var package = MarkupPackage.document(id: id, title: trimmed.isEmpty ? source.deletingPathExtension().lastPathComponent : trimmed,
                                             sourceURL: sourceURL, created: created)
        package.sourceFile = sourceFile
        let folder = folder(id: package.id, in: root)
        try writeData(to: folder.appendingPathComponent(pdfName), createDirectory: folder, coordinated: coordinated) { pdf }
        try update(package, in: root, coordinated: coordinated)
        return package
    }

    /// Throws the `MarkupError` an import would show for this PDF, or nothing when it can be annotated.
    static func validatePDF(_ data: Data) throws {
        try validate(PDFDocument(data: data))
    }

    static func validate(_ document: PDFDocument?) throws {
        guard let document else { throw MarkupError.unreadablePDF }
        guard !document.isLocked else { throw MarkupError.lockedPDF }
        guard document.pageCount > 0 else { throw MarkupError.emptyPDF }
    }

    private static func readSource(_ url: URL, coordinated: Bool) throws -> Data {
        guard coordinated else { return try MaterializedFile.read(url) }
        var coordinationError: NSError?
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            // Coordination has brought an iCloud file down; read what it hands over.
            result = Result { try Data(contentsOf: readable) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    static func load(id: String, in root: URL,
                     isDataless: (URL) -> Bool = MaterializedFile.isDataless,
                     requestDownload: (URL) -> Void = MaterializedFile.requestDownload) -> MarkupPackage? {
        let url = folder(id: id, in: root).appendingPathComponent(sidecarName)
        guard let data = try? MaterializedFile.readIfMaterialized(url, isDataless: isDataless,
                                                                requestDownload: requestDownload) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let value = try? decoder.decode(MarkupPackage.self, from: data), MarkupPackage.supportedSchemas.contains(value.schema),
              (value.overlay?.version ?? 0) <= MarkupOverlay.version else { return nil }
        // Request every pending asset in one pass. Never expose a partly downloaded copy to
        // PDFKit/PencilKit or send Claude a subset of its pages.
        let assets = [pdfName] + value.pageImages + value.drawingFiles + (value.paperFiles ?? [])
        var pending = false
        for name in assets {
            if MaterializedFile.isPending(url.deletingLastPathComponent().appendingPathComponent(name),
                                          isDataless: isDataless, requestDownload: requestDownload) { pending = true }
        }
        guard !pending else { return nil }
        return value
    }

    static func all(in root: URL,
                    isDataless: (URL) -> Bool = MaterializedFile.isDataless,
                    requestDownload: (URL) -> Void = MaterializedFile.requestDownload) -> [MarkupPackage] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { load(id: $0.lastPathComponent, in: root, isDataless: isDataless,
                                        requestDownload: requestDownload) }.sorted { $0.created > $1.created }
    }

    static func discard(id: String, in root: URL, coordinated: Bool = true) throws {
        let target = folder(id: id, in: root)
        guard FileManager.default.fileExists(atPath: target.path) else { return }
        if coordinated { try coordinatedRemove(target) }
        else { try FileManager.default.removeItem(at: target) }
    }

    /// Discarded packages, and copies applied 30 days ago (a Mac or paper copy, or a live-editor
    /// markup an earlier build applied). A note's markup stays waiting (it is never marked
    /// applied, `AppModel.finishMarkupIfDecided`), so it is never cleaned up.
    static func cleanup(in root: URL, now: Date = Date(), coordinated: Bool = true) throws {
        for package in all(in: root) {
            let remove: Bool
            switch package.state {
            case .discarded: remove = true
            case .applied(let date): remove = now.timeIntervalSince(date) >= 30 * 86_400
            case .waiting: remove = false   // a note's markup, a copy or an imported document still to annotate
            }
            if remove { try discard(id: package.id, in: root, coordinated: coordinated) }
        }
    }

    // MARK: A note's markup (2026-11-13)

    /// Each note's markup: of the waiting live-editor markups on one note, the newest (its last
    /// save, then the later id). The rule reads Save for Later copies made before markup saved
    /// itself the same way, so nothing is rewritten: an older copy on the same note stays in the
    /// inbox until it is opened (and saved, so it is the newest) or discarded.
    static func noteMarkups(_ packages: [MarkupPackage]) -> [String: MarkupPackage] {
        var newest: [String: MarkupPackage] = [:]
        for package in packages where package.isOverlay && package.isWaiting && !package.notePath.isEmpty {
            if let current = newest[package.notePath],
               (current.lastSaved, current.id) >= (package.lastSaved, package.id) { continue }
            newest[package.notePath] = package
        }
        return newest
    }

    /// The markup of the library file at `path` (a project's PDF or picture): of the waiting
    /// documents made from it, the newest (its last save, then the later id). The pen opens it and
    /// the file's preview shows its ink (`MarkedPDF`).
    static func documentMarkup(_ packages: [MarkupPackage], forFile path: String) -> MarkupPackage? {
        packages.filter { $0.isDocument && $0.isWaiting && $0.sourceFile == path }
            .max { ($0.lastSaved, $0.id) < ($1.lastSaved, $1.id) }
    }

    /// The inbox: every waiting package, less each note's markup where the note's own Mark Up
    /// opens it (`keepsNoteMarkups` false: iPhone and iPad; the Mac has no Mark Up mode and lists
    /// them). Newest first, as loaded.
    static func inbox(_ packages: [MarkupPackage], keepsNoteMarkups: Bool) -> [MarkupPackage] {
        let waiting = packages.filter(\.isWaiting)
        guard !keepsNoteMarkups else { return waiting }
        let current = Set(noteMarkups(waiting).values.map(\.id))
        return waiting.filter { !current.contains($0.id) }
    }

    /// The package's note moved (`HighlightStore.remapped`: the note, or a folder above it): the
    /// sidecar names the new path. Returns nil when it is not on a note that moved.
    static func remapped(_ package: MarkupPackage, from: String, to: String, descendants: Bool) -> MarkupPackage? {
        if package.isDocument {
            // A project's PDF moved or renamed: its markup still opens from it.
            guard let file = package.sourceFile,
                  let moved = HighlightStore.remapped(file, from: from, to: to, descendants: descendants), moved != file else { return nil }
            var updated = package
            updated.sourceFile = moved
            return updated
        }
        guard !package.isDocument,
              let moved = HighlightStore.remapped(package.notePath, from: from, to: to, descendants: descendants),
              moved != package.notePath else { return nil }
        var updated = package
        updated.notePath = moved
        return updated
    }

    /// A note copy drawn like the editor: its PDF (drawn once, in the appearance it was made in)
    /// and its sidecar.
    static func writeNoteCopy(_ package: MarkupPackage, pdf: Data, in root: URL, coordinated: Bool = true) throws {
        let folder = folder(id: package.id, in: root)
        try writeData(to: folder.appendingPathComponent(pdfName), createDirectory: folder, coordinated: coordinated) { pdf }
        try update(package, in: root, coordinated: coordinated)
    }

    /// A flattened page: the image and the sidecar listing it. The PDF is left as it was made
    /// (an older copy's white sheet is never drawn again in another style).
    static func savePage(_ png: Data, page: Int, package: inout MarkupPackage, in root: URL) throws {
        let name = "page-\(page + 1).png"
        let folder = folder(id: package.id, in: root)
        try coordinatedWrite(to: folder.appendingPathComponent(name), createDirectory: folder) { png }
        if !package.pageImages.contains(name) { package.pageImages.append(name) }
        try update(package, in: root)
    }

    /// A live-editor markup: its sidecar (the ink is in it), and Revise with Claude's pictures
    /// when given (`page-N.png`, replacing the last set; the sidecar lists them for the reader).
    static func saveOverlay(_ package: inout MarkupPackage, pictures: [Data]? = nil, in root: URL) throws {
        let folder = folder(id: package.id, in: root)
        if let pictures {
            let names = pictures.indices.map { "page-\($0 + 1).png" }
            for (name, png) in zip(names, pictures) {
                try coordinatedWrite(to: folder.appendingPathComponent(name), createDirectory: folder) { png }
            }
            for stale in package.pageImages where !names.contains(stale) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(stale))
            }
            package.pageImages = names
        }
        try update(package, in: root)
    }

    static func saveAnnotation(_ data: Data, name: String, package: inout MarkupPackage, in root: URL) throws {
        let folder = folder(id: package.id, in: root)
        try coordinatedWrite(to: folder.appendingPathComponent(name), createDirectory: folder) { data }
        if name.hasSuffix(".drawing"), !package.drawingFiles.contains(name) { package.drawingFiles.append(name) }
        if name.hasSuffix(".paper"), !(package.paperFiles ?? []).contains(name) { package.paperFiles = (package.paperFiles ?? []) + [name] }
    }

    /// A package's pages lost their last shape: its `.paper` files go and it is plain ink again
    /// (schema 1, readable by every build; its `.drawing` files hold all its strokes).
    static func removePaper(_ package: inout MarkupPackage, in root: URL) {
        let folder = folder(id: package.id, in: root)
        for name in package.paperFiles ?? [] { try? coordinatedRemove(folder.appendingPathComponent(name)) }
        package.paperFiles = nil
        package.schema = MarkupPackage.schema
    }

    static func update(_ package: MarkupPackage, in root: URL, coordinated: Bool = true) throws {
        let folder = folder(id: package.id, in: root)
        try writeData(to: folder.appendingPathComponent(sidecarName), createDirectory: folder, coordinated: coordinated) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(package)
        }
    }

    /// Imports packages for copied notes (and every imported document, which belongs to no note),
    /// reusing identical packages and retaining conflicting copies under a new id. The caller
    /// supplies the library transfer's verified file copy.
    static func importPackages(from sourceRoot: URL, to destinationRoot: URL, notePaths: [String: String],
                               copyFile: (URL, URL, String) throws -> Void) throws {
        packageLoop: for package in MarkupStore.all(in: sourceRoot) {
            var imported = package
            if !package.isDocument {
                guard let importedPath = notePaths[package.notePath] else { continue }
                imported.notePath = importedPath
            }
            let sourceFolder = MarkupStore.folder(id: package.id, in: sourceRoot)
            var index = 1
            var folder: URL
            while true {
                imported.id = index == 1 ? package.id : "\(package.id) \(index)"
                folder = MarkupStore.folder(id: imported.id, in: destinationRoot)
                guard FileManager.default.fileExists(atPath: folder.path) else { break }
                if MarkupStore.load(id: imported.id, in: destinationRoot) == imported,
                   try markupAssetsMatch(sourceFolder: sourceFolder, destinationFolder: folder) {
                    continue packageLoop
                }
                index += 1
            }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: sourceFolder.path) else { continue }
            for name in names where name != MarkupStore.sidecarName {
                try copyFile(sourceFolder.appendingPathComponent(name), folder.appendingPathComponent(name),
                             "\(relativeFolder)/\(package.id)/\(name)")
            }
            try update(imported, in: destinationRoot, coordinated: false)
            guard load(id: imported.id, in: destinationRoot) == imported else {
                throw CloudLibraryMigration.Error.verificationFailed(
                    "\(MarkupStore.relativeFolder)/\(imported.id)/\(MarkupStore.sidecarName)")
            }
        }
    }

    private static func markupAssetsMatch(sourceFolder: URL, destinationFolder: URL) throws -> Bool {
        let fm = FileManager.default
        let sourceNames = try fm.contentsOfDirectory(atPath: sourceFolder.path).filter { $0 != MarkupStore.sidecarName }.sorted()
        let destinationNames = try fm.contentsOfDirectory(atPath: destinationFolder.path).filter { $0 != MarkupStore.sidecarName }.sorted()
        guard sourceNames == destinationNames else { return false }
        for name in sourceNames {
            if try CloudLibraryMigration.sha256(sourceFolder.appendingPathComponent(name))
                != CloudLibraryMigration.sha256(destinationFolder.appendingPathComponent(name)) { return false }
        }
        return true
    }

    private static func coordinatedWrite(to url: URL, createDirectory: URL, data: () throws -> Data) throws {
        try FileManager.default.createDirectory(at: createDirectory, withIntermediateDirectories: true)
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: createDirectory, options: .forMerging, error: &coordinationError) { folder in
            do { try data().write(to: folder.appendingPathComponent(url.lastPathComponent), options: .atomic) }
            catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
    }

    private static func writeData(to url: URL, createDirectory: URL, coordinated: Bool, data: () throws -> Data) throws {
        guard coordinated else {
            try FileManager.default.createDirectory(at: createDirectory, withIntermediateDirectories: true)
            try data().write(to: url, options: .atomic)
            return
        }
        try coordinatedWrite(to: url, createDirectory: createDirectory, data: data)
    }

    private static func coordinatedRemove(_ url: URL) throws {
        var coordinationError: NSError?
        var removeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { target in
            do { try FileManager.default.removeItem(at: target) } catch { removeError = error }
        }
        if let error = coordinationError ?? removeError { throw error }
    }
}

enum MarkupDocument {
    private static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let bodyX: CGFloat = 62
    private static let bodyWidth: CGFloat = 282
    private static let top: CGFloat = 62
    private static let bottom: CGFloat = 58
    private static let paragraphGap: CGFloat = 18

    /// Where a numbered paragraph sits: its page and its text frame (PDF points, y up).
    struct Placement {
        var page: Int
        var paragraph: MarkupParagraph
        var rect: CGRect
    }

    /// The body column a note copy's words are set in (Highlights read only these, never the
    /// "¶N" gutter at x 28 or the footer and QR code below `bottom`).
    static var bodyColumn: CGRect {
        CGRect(x: bodyX - 2, y: bottom, width: bodyWidth + 4, height: page.height - top / 2 - bottom)
    }

    /// The body column of `package`'s pages: an editor-styled copy's, else the white sheet's.
    static func bodyColumn(for package: MarkupPackage) -> CGRect {
        package.page?.bodyColumn ?? bodyColumn
    }

    /// The numbered paragraph at `point` on `page`: the one whose frame holds it, else the nearest above or below.
    static func paragraph(at point: CGPoint, page: Int, in placements: [Placement]) -> MarkupParagraph? {
        let onPage = placements.filter { $0.page == page }
        if let hit = onPage.first(where: { $0.rect.insetBy(dx: 0, dy: -paragraphGap / 2).contains(point) }) { return hit.paragraph }
        return onPage.min { abs($0.rect.midY - point.y) < abs($1.rect.midY - point.y) }?.paragraph
    }

    static func render(_ package: MarkupPackage) throws -> Data {
        let placements = layout(package)
        let pageCount = max(1, (placements.map(\.page).max() ?? 0) + 1)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw CocoaError(.fileWriteUnknown) }
        for pageIndex in 0..<pageCount {
            var media = page
            context.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: &media, length: MemoryLayout<CGRect>.size)] as CFDictionary)
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(page)
            for placement in placements where placement.page == pageIndex {
                draw(placement.paragraph, in: placement.rect, context: context)
            }
            drawFooter(id: package.id, page: pageIndex + 1, count: pageCount, context: context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    static func layout(_ package: MarkupPackage) -> [Placement] {
        if let page = package.page {
            // Where the editor-styled copy put each paragraph, as stored when it was drawn.
            let byLabel = Dictionary(package.paragraphs.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
            return page.placements.compactMap { stored in
                byLabel[stored.label].map { Placement(page: stored.page, paragraph: $0, rect: stored.rect) }
            }
        }
        var result: [Placement] = []
        var pageIndex = 0
        var y = page.height - top
        for paragraph in package.paragraphs {
            let attributed = attributedText(paragraph.text)
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            var fit = CFRange()
            let suggested = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(), nil,
                CGSize(width: bodyWidth, height: .greatestFiniteMagnitude), &fit)
            let height = max(24, ceil(suggested.height) + 4)
            if y - height < bottom {
                pageIndex += 1
                y = page.height - top
            }
            result.append(Placement(page: pageIndex, paragraph: paragraph,
                                    rect: CGRect(x: bodyX, y: y - height, width: bodyWidth, height: height)))
            y -= height + paragraphGap
        }
        return result
    }

    private static func attributedText(_ text: String) -> CFAttributedString {
        let font = CTFontCreateWithName("Helvetica Neue" as CFString, 12, nil)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 6
        style.paragraphSpacing = 4
        return NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: CGColor(gray: 0.12, alpha: 1),
            .paragraphStyle: style
        ]) as CFAttributedString
    }

    private static func draw(_ paragraph: MarkupParagraph, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.textMatrix = .identity
        let label = NSAttributedString(string: paragraph.label, attributes: [
            .font: CTFontCreateWithName("Helvetica Neue" as CFString, 8.5, nil),
            .foregroundColor: CGColor(gray: 0.42, alpha: 1)
        ])
        let labelLine = CTLineCreateWithAttributedString(label)
        context.textPosition = CGPoint(x: 28, y: rect.maxY - 12)
        CTLineDraw(labelLine, context)
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(attributedText(paragraph.text)),
                                              CFRange(), CGPath(rect: rect, transform: nil), nil)
        CTFrameDraw(frame, context)
        context.restoreGState()
    }

    private static func drawFooter(id: String, page index: Int, count: Int, context: CGContext) {
        let footer = NSAttributedString(string: "JC Pad markup · \(id) · page \(index)/\(count)", attributes: [
            .font: CTFontCreateWithName("Helvetica Neue" as CFString, 8.5, nil),
            .foregroundColor: CGColor(gray: 0.42, alpha: 1)
        ])
        context.textPosition = CGPoint(x: bodyX, y: 28)
        CTLineDraw(CTLineCreateWithAttributedString(footer), context)
        guard let qr = coreImageQRCode(id) ?? QRCode.encode(id) else { return }
        drawQRCode(qr, in: CGRect(x: page.width - 80, y: 10, width: 64, height: 64), context: context)
    }

    /// The copy's id as a QR code in `rect` (white tile, black modules), for Scan Markup.
    static func drawQRCode(id: String, in rect: CGRect, context: CGContext) {
        guard let qr = coreImageQRCode(id) ?? QRCode.encode(id) else { return }
        drawQRCode(qr, in: rect, context: context)
    }

    private static func coreImageQRCode(_ id: String) -> QRCode? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(id.utf8)
        generator.correctionLevel = "L"
        guard let output = generator.outputImage else { return nil }
        let color = CIFilter.falseColor()
        color.inputImage = output
        color.color0 = CIColor(red: 0, green: 0, blue: 0)
        color.color1 = CIColor(red: 1, green: 1, blue: 1)
        guard let image = color.outputImage else { return nil }
        let bounds = image.extent.integral
        let size = Int(bounds.width)
        guard size > 0, Int(bounds.height) == size else { return nil }
        var pixels = [UInt8](repeating: 127, count: size * size * 4)
        CIContext().render(image, toBitmap: &pixels, rowBytes: size * 4, bounds: bounds,
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let modules = stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] < 128 }
        guard modules.contains(true), modules.contains(false) else { return nil }
        return QRCode(size: size, modules: modules)
    }

    private static func drawQRCode(_ qr: QRCode, in rect: CGRect, context: CGContext) {
        let quiet = 4
        let module = min(rect.width, rect.height) / CGFloat(qr.size + quiet * 2)
        let origin = CGPoint(x: rect.minX + CGFloat(quiet) * module, y: rect.minY + CGFloat(quiet) * module)
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(rect)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for y in 0..<qr.size {
            for x in 0..<qr.size {
                guard qr.modules[y * qr.size + x] else { continue }
                context.fill(CGRect(x: origin.x + CGFloat(x) * module,
                                    y: origin.y + CGFloat(qr.size - y - 1) * module,
                                    width: module + 0.02, height: module + 0.02))
            }
        }
    }
}

/// A compact Version 1-L byte-mode encoder. Markup IDs are twelve ASCII characters, comfortably
/// below that symbol's 17-byte capacity. Keeping the matrix generation local avoids depending on
/// Core Image or a network service when a document is printed.
private struct QRCode {
    let size: Int
    let modules: [Bool]

    static func encode(_ value: String) -> QRCode? {
        let payload = Array(value.utf8)
        guard payload.count <= 17 else { return nil }
        var bits: [Bool] = []
        append(0b0100, count: 4, to: &bits)
        append(payload.count, count: 8, to: &bits)
        payload.forEach { append(Int($0), count: 8, to: &bits) }
        bits += Array(repeating: false, count: min(4, 152 - bits.count))
        while !bits.count.isMultiple(of: 8) { bits.append(false) }
        var data = stride(from: 0, to: bits.count, by: 8).map { offset -> UInt8 in
            bits[offset..<offset + 8].reduce(0) { ($0 << 1) | ($1 ? 1 : 0) }
        }
        var pad: UInt8 = 0xEC
        while data.count < 19 { data.append(pad); pad = pad == 0xEC ? 0x11 : 0xEC }
        let codewords = data + remainder(data, degree: 7)

        let size = 21
        var matrix = [Bool?](repeating: nil, count: size * size)
        func index(_ row: Int, _ column: Int) -> Int { row * size + column }
        func set(_ row: Int, _ column: Int, _ value: Bool) {
            guard row >= 0, column >= 0, row < size, column < size else { return }
            matrix[index(row, column)] = value
        }
        func finder(_ row: Int, _ column: Int) {
            for y in -1...7 { for x in -1...7 {
                let black = y >= 0 && y <= 6 && x >= 0 && x <= 6 &&
                    (y == 0 || y == 6 || x == 0 || x == 6 || (y >= 2 && y <= 4 && x >= 2 && x <= 4))
                set(row + y, column + x, black)
            } }
        }
        finder(0, 0); finder(0, size - 7); finder(size - 7, 0)
        for i in 8..<(size - 8) { set(6, i, i.isMultiple(of: 2)); set(i, 6, i.isMultiple(of: 2)) }

        // L error correction with mask 0 has the BCH-protected format value 0x77C4.
        let format = 0x77C4
        for i in 0..<6 { set(i, 8, ((format >> i) & 1) != 0) }
        set(7, 8, ((format >> 6) & 1) != 0)
        set(8, 8, ((format >> 7) & 1) != 0)
        set(8, 7, ((format >> 8) & 1) != 0)
        for i in 9..<15 { set(8, 14 - i, ((format >> i) & 1) != 0) }
        for i in 0..<8 { set(8, size - 1 - i, ((format >> i) & 1) != 0) }
        for i in 8..<15 { set(size - 15 + i, 8, ((format >> i) & 1) != 0) }
        set(size - 8, 8, true)

        var stream: [Bool] = []
        for byte in codewords {
            for shift in (0..<8).reversed() { stream.append(((byte >> shift) & 1) != 0) }
        }
        var bitIndex = 0
        var right = size - 1
        while right >= 1 {
            if right == 6 { right -= 1 }
            for vertical in 0..<size {
                let upward = ((right + 1) & 2) == 0
                let row = upward ? size - 1 - vertical : vertical
                for offset in 0..<2 {
                    let column = right - offset
                    guard matrix[index(row, column)] == nil else { continue }
                    let bit = bitIndex < stream.count ? stream[bitIndex] : false
                    matrix[index(row, column)] = bit != ((row + column).isMultiple(of: 2))
                    bitIndex += 1
                }
            }
            right -= 2
        }
        return QRCode(size: size, modules: matrix.map { $0 ?? false })
    }

    private static func append(_ value: Int, count: Int, to bits: inout [Bool]) {
        for shift in (0..<count).reversed() { bits.append(((value >> shift) & 1) != 0) }
    }

    private static func remainder(_ data: [UInt8], degree: Int) -> [UInt8] {
        var divisor = [UInt8](repeating: 0, count: degree)
        divisor[degree - 1] = 1
        var root: UInt8 = 1
        for _ in 0..<degree {
            for index in 0..<degree {
                divisor[index] = multiply(divisor[index], root)
                if index + 1 < degree { divisor[index] ^= divisor[index + 1] }
            }
            root = multiply(root, 0x02)
        }
        var result = [UInt8](repeating: 0, count: degree)
        for byte in data {
            let factor = byte ^ result[0]
            result.removeFirst(); result.append(0)
            for index in result.indices { result[index] ^= multiply(divisor[index], factor) }
        }
        return result
    }

    private static func multiply(_ x: UInt8, _ y: UInt8) -> UInt8 {
        var result = 0
        for index in 0..<8 where ((y >> index) & 1) != 0 {
            var value = Int(x)
            for _ in 0..<index { value = (value << 1) ^ ((value >> 7) * 0x11D) }
            result ^= value
        }
        return UInt8(result)
    }
}
