import Foundation
import CoreML
import Observation
import os
import PDFKit
import Vision

/// Mark Up on the live editor (iPhone, iPad): the package the note's ink belongs to (the note's
/// markup, saved as it is drawn) and what the mode's bar and dialogs show. The ink itself lives
/// with the canvas (`MarkupOverlayCanvas`).
struct MarkupOverlaySession: Equatable {
    var package: MarkupPackage
    /// The package is on disk (the note had a markup, or this one has been saved).
    var isSaved: Bool
    /// The ink as last written (or as opened): a save writes only when it changed.
    var savedGroups: [MarkupInkGroup]
    /// The ink whose highlights were last recorded (opening, Done, leaving, Share, Save PDF to…;
    /// never each pause in drawing).
    var highlightedGroups: [MarkupInkGroup]
    var hasInk: Bool
    /// The first Pencil touch: from then on a finger scrolls (`PencilInputPolicy`).
    var sawPencil = false
    /// The floating tool picker sits over the top bar: the trailing actions go to the bottom bar.
    var pickerCoversTop = false
    /// Delete Markup asks first.
    var confirmsDelete = false
    /// Share is drawing the note's pictures.
    var isPreparing = false
    var savingPDF: MarkupPackage?
    var share: URL?
    var error: String?
}

/// A read of a note's pen marks that Mark Up's Done started (2026-11-17, `MarkupCarryAppModel`),
/// and what the note's footer line says about it.
struct MarkupCarry: Equatable {
    enum Phase: Equatable {
        case reading
        /// Finished while its note was not open: carried out when the note is next open (this
        /// launch; if the app quits first the marks are simply still unread).
        case landed(MarkupRevision)
        case done(MarkupCarryResult)
        case failed
        case needsKey
    }

    /// The markup as handed to Claude (its paragraphs are what the changes name).
    var package: MarkupPackage
    /// Its pen ink then (`MarkupPackage.penInkFingerprint`).
    var pen: String?
    var phase: Phase
    /// The editor's edit count when the line appeared: an edit after it takes the line away.
    var editCount = 0

    var line: MarkupCarryLine {
        switch phase {
        case .reading, .landed: .reading
        case .done(let result): result.line
        case .failed: .failed
        case .needsKey: .needsKey
        }
    }

    /// Claude is still at it (or its result waits for the note): edits and leaving keep it.
    var isPending: Bool {
        switch phase {
        case .reading, .landed: true
        default: false
        }
    }
}

/// What a carried-out read did: the review shows it (`MarkupController.showCarriedOut`); Undo puts
/// the text back and the markup as it was (`before`, nil when it was not rewritten).
struct MarkupCarryResult: Equatable {
    var revision: MarkupRevision
    var applied: Set<String>
    var conflicts: Set<String>
    var line: MarkupCarryLine
    var before: MarkupPackage?
}

@MainActor
@Observable
final class MarkupController {
    private(set) var packages: [MarkupPackage] = [] {
        didSet { onPackagesChanged?() }
    }
    /// The list changed (a save, a reload, a markup from another device): the open note's markup
    /// ink is shown again if its markup changed.
    @ObservationIgnored var onPackagesChanged: (() -> Void)?
    /// Mark Up on the live editor, while it is on (iPhone, iPad).
    var overlay: MarkupOverlaySession?
    /// The writer's typography: a live-editor markup's pictures and PDFs are drawn in it.
    var renderTheme = Theme.standard
    var selected: MarkupPackage?
    var reviewPackage: MarkupPackage?
    private(set) var proposals: [MarkupEdit] = []
    var summary = ""
    var conflicts: Set<String> = []
    var rejected: Set<String> = []
    var accepted: Set<String> = []
    var selectedSuggestions: Set<String> = []
    var editing: MarkupEdit?
    var isReading = false
    var needsClaudeKey = false
    var result: String?
    var error: String?
    var showInbox = false
    var showScanner = false
    var pendingScans: [Data] = []
    /// "Saved to Research" for a few seconds after Save PDF to… (`show`).
    private(set) var notice: MarkupNotice?
    /// Reads Mark Up's Done started, by markup id (`MarkupCarryAppModel`).
    var carries: [String: MarkupCarry] = [:]
    /// The review shows a read Done already carried out: applied cards say so, comments are answers.
    var reviewIsCarriedOut = false
    @ObservationIgnored var carryTasks: [String: Task<Void, Never>] = [:]

    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var readingTask: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadGeneration = 0
    @ObservationIgnored private let loadPackages: @Sendable (URL) -> [MarkupPackage]
    @ObservationIgnored private var proposalRedlines: [String: [MarkupRedline.Run]] = [:]
    @ObservationIgnored private var proposalArrival: [String: Int] = [:]
    @ObservationIgnored private var nextProposalArrival = 0
    @ObservationIgnored private var streamedSummaries: [Int: String] = [:]
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?

    init(loadPackages: @escaping @Sendable (URL) -> [MarkupPackage] = { MarkupStore.all(in: $0) }) {
        self.loadPackages = loadPackages
    }

    /// The Mac lists each note's markup in the inbox (it has no Mark Up mode); iPhone and iPad
    /// open it from the note's Mark Up.
    static var inboxKeepsNoteMarkups: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// What the inbox lists and the sidebar's Markup row counts.
    var inboxPackages: [MarkupPackage] { MarkupStore.inbox(packages, keepsNoteMarkups: Self.inboxKeepsNoteMarkups) }

    var waitingCount: Int { inboxPackages.count }

    /// Live-editor markups whose saved ink's highlights were never read (not the one being marked
    /// up now: Done, leaving and the app going to the background read its own). Only waiting ones
    /// are listed (an applied copy never is), and each ink is read at most once a launch: one whose
    /// stamp can't be written (`markHighlighted` fails) or whose text gives nothing is not read
    /// again on every list change.
    var unhighlighted: [MarkupPackage] {
        packages.filter {
            $0.isOverlay && !$0.highlightsRead && $0.id != overlay?.package.id && highlightsTried[$0.id] != $0.inkFingerprint
        }
    }

    /// Ink whose highlights were read this launch (package id → ink fingerprint).
    @ObservationIgnored private var highlightsTried: [String: String] = [:]

    /// `package`'s ink is being read now (`unhighlighted` leaves it out from now on).
    func triedHighlights(_ package: MarkupPackage) {
        highlightsTried[package.id] = package.inkFingerprint
    }

    /// `package`'s highlights were recorded for its ink as saved then: stamped, unless its ink
    /// changed since (on disk too: another device may have saved it again).
    func markHighlighted(_ package: MarkupPackage) throws {
        guard let root, var stored = MarkupStore.load(id: package.id, in: root), stored.isWaiting,
              stored.inkFingerprint == package.inkFingerprint, !stored.highlightsRead else { return }
        stored.highlightedInk = stored.inkFingerprint
        try MarkupStore.update(stored, in: root)
        if let index = packages.firstIndex(where: { $0.id == stored.id }) { packages[index] = stored }
    }

    /// The markup of the library file at `path` (a project's PDF), as stored now: the newest
    /// waiting document made from it (read from disk before the first list is read).
    func documentMarkup(forFile path: String) -> MarkupPackage? {
        let listed = hasLoaded || root == nil ? packages : root.map { MarkupStore.all(in: $0) } ?? []
        return MarkupStore.documentMarkup(listed, forFile: path).map(latest)
    }

    /// The saved marks a preview of the library file at `path` shows over it (`MarkedPDF`): its
    /// markup as last listed, so nothing is read here; nil shows the file alone.
    func marks(forFile path: String) -> MarkedPDF? {
        root.flatMap { MarkedPDF.marks(forFile: path, packages: packages, root: $0, stamps: documentStamps) }
    }

    /// Each document markup's files on disk as last listed (`MarkedPDF.stamp`), by id: ink that
    /// arrives from another device after its sidecar (iCloud brings them one at a time) changes
    /// it, so the preview showing the marks makes them again.
    private(set) var documentStamps: [String: String] = [:]

    /// The open document's ink waiting for its pause is saved now (the annotator sets this while
    /// it is open; `AppModel.flushMarkUp`: the app going inactive or to the background).
    @ObservationIgnored var flushDocument: (() -> Void)?

    /// The open document's markup bar session (`MarkupPaperSession`, macOS/iOS 27), kept here so
    /// the annotator built again (the Duo folding or unfolding) picks up its marks, Undo and all.
    @ObservationIgnored var documentSession: AnyObject?

    /// A document opened from the inbox sheet, shown once that sheet has gone (the Mac can't put
    /// the markup sheet over a sheet that is closing).
    @ObservationIgnored var pendingOpen: MarkupPackage?

    func openAfterInbox() {
        guard let package = pendingOpen else { return }
        pendingOpen = nil
        selected = package
    }

    /// The note's markup (`MarkupStore.noteMarkups`), as last listed.
    func noteMarkup(for path: String) -> MarkupPackage? {
        MarkupStore.noteMarkups(packages.filter { $0.notePath == path })[path]
    }

    /// The list has been read once since the library opened.
    @ObservationIgnored private(set) var hasLoaded = false

    /// The note's markup for Mark Up to open, as stored now: before the library's first list has
    /// been read (Mark Up tapped just after launch) it is read from disk, so the note's saved ink
    /// is never shown as a blank page that a new markup would then hide.
    func storedNoteMarkup(for path: String) -> MarkupPackage? {
        guard !hasLoaded, let root else { return noteMarkup(for: path).map(latest) }
        return MarkupStore.noteMarkups(MarkupStore.all(in: root).filter { $0.notePath == path })[path]
    }

    // MARK: Saving as it is drawn

    /// How long after the last stroke the ink is saved (handwriting's pause).
    static let autosaveDelay: Duration = .milliseconds(600)

    /// Runs `save` once drawing pauses for `autosaveDelay` (each call restarts the wait).
    func scheduleAutosave(_ save: @escaping @MainActor () -> Void) {
        autosaveTask?.cancel()
        autosaveTask = Task { @MainActor in
            try? await Task.sleep(for: Self.autosaveDelay)
            guard !Task.isCancelled else { return }
            self.autosaveTask = nil
            save()
        }
    }

    /// A save is waiting for the pause to end.
    var hasPendingAutosave: Bool { autosaveTask != nil }

    func cancelAutosave() {
        autosaveTask?.cancel()
        autosaveTask = nil
    }

    func replaceProposals(_ values: [MarkupEdit]) {
        let cached = proposalRedlines
        proposalArrival = [:]
        nextProposalArrival = 0
        for edit in values {
            proposalArrival[edit.id] = nextProposalArrival
            nextProposalArrival += 1
        }
        proposals = ordered(values)
        proposalRedlines = Dictionary(uniqueKeysWithValues: proposals.map { edit in
            (edit.id, cached[edit.id] ?? MarkupRedline.runs(for: edit))
        })
    }

    func appendProposals(_ additions: [MarkupEdit]) {
        var known = Set(proposals.map(\.id))
        let unique = additions.filter { known.insert($0.id).inserted }
        guard !unique.isEmpty else { return }
        for edit in unique {
            proposalArrival[edit.id] = nextProposalArrival
            nextProposalArrival += 1
            proposalRedlines[edit.id] = MarkupRedline.runs(for: edit)
        }
        proposals = ordered(proposals + unique)
    }

    func updateProposal(_ edit: MarkupEdit, replacing id: String) {
        guard let index = proposals.firstIndex(where: { $0.id == id }) else { return }
        proposals[index] = edit
        proposalRedlines[id] = nil
        proposalArrival[edit.id] = proposalArrival.removeValue(forKey: id)
        proposalRedlines[edit.id] = MarkupRedline.runs(for: edit)
        proposals = ordered(proposals)
    }

    func redlineRuns(for edit: MarkupEdit) -> [MarkupRedline.Run] {
        proposalRedlines[edit.id] ?? []
    }

    private func ordered(_ values: [MarkupEdit]) -> [MarkupEdit] {
        values.sorted { lhs, rhs in
            if lhs.isSuggestion != rhs.isSuggestion { return !lhs.isSuggestion }
            return proposalArrival[lhs.id, default: .max] < proposalArrival[rhs.id, default: .max]
        }
    }

    func open(library: URL?) {
        root = library.map(MarkupStore.root)
        packages = []
        documentStamps = [:]
        highlightsTried = [:]
        hasLoaded = false
        selected = nil
        overlay = nil
        cancelAutosave()
        for task in carryTasks.values { task.cancel() }
        carryTasks = [:]
        carries = [:]
        reload(cleanup: true)
    }

    /// A note's numbered copy. `editor`: drawn like the editor in that theme and appearance
    /// (`MarkupEditorPage`); nil draws the original white sheet.
    @discardableResult
    func create(notePath: String, text: String, editor: (theme: Theme, dark: Bool)? = nil) throws -> MarkupPackage {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        var package = MarkupPackage.make(notePath: notePath, text: text)
        if let editor {
            let rendered = try MarkupEditorPage.render(package, theme: editor.theme, dark: editor.dark)
            package.page = rendered.page
            try MarkupStore.writeNoteCopy(package, pdf: rendered.pdf, in: root)
        } else {
            try MarkupStore.write(package, in: root)
        }
        reload()
        selected = package
        return package
    }

    /// Import to Annotate: copies the PDF into a new document package (off the main actor) and
    /// lists it; the caller opens it (`selected`). The source file is never modified.
    func importPDF(from url: URL, title: String, sourceURL: String? = nil, sourceFile: String? = nil) async throws -> MarkupPackage {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        let package = try await Task.detached(priority: .userInitiated) {
            try MarkupStore.importPDF(from: url, title: title, sourceURL: sourceURL, sourceFile: sourceFile, in: root)
        }.value
        if let index = packages.firstIndex(where: { $0.id == package.id }) { packages[index] = package }
        else { packages.insert(package, at: 0) }
        reload()
        return package
    }

    /// A picture to annotate: a one-page PDF of it (`PicturePDF`) in a new document package, made
    /// off the main actor, then listed; the caller opens it. The picture is never modified.
    func importPicture(from url: URL, title: String, sourceFile: String? = nil) async throws -> MarkupPackage {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        let package = try await Task.detached(priority: .userInitiated) {
            try MarkupStore.importPicture(from: url, title: title, sourceFile: sourceFile, in: root)
        }.value
        reload()
        return package
    }

    func reload(cleanup: Bool = false) {
        reloadTask?.cancel()
        reloadGeneration += 1
        let generation = reloadGeneration
        guard let root else { packages = []; return }
        let loadPackages = loadPackages
        reloadTask = Task { [weak self] in
            let (loaded, stamps) = await Task.detached(priority: .utility) {
                if cleanup { try? MarkupStore.cleanup(in: root) }
                let loaded = loadPackages(root).filter {
                    if case .waiting = $0.state { return true }
                    return false
                }
                let stamps = Dictionary(loaded.filter { $0.isDocument && !MarkedPDF.markFiles($0).isEmpty }.map {
                    ($0.id, MarkedPDF.stamp($0, in: MarkupStore.folder(id: $0.id, in: root)))
                }, uniquingKeysWith: { first, _ in first })
                return (loaded, stamps)
            }.value
            guard !Task.isCancelled, let self, self.root == root, self.reloadGeneration == generation else { return }
            self.reloadTask = nil
            self.hasLoaded = true
            if self.documentStamps != stamps { self.documentStamps = stamps }
            if self.packages != loaded { self.packages = loaded }
            if let selected = self.selected { self.selected = loaded.first { $0.id == selected.id } }
        }
    }

    func waitForReload() async { await reloadTask?.value }

    func pdfURL(_ package: MarkupPackage) -> URL? {
        root.map { MarkupStore.folder(id: package.id, in: $0).appendingPathComponent(MarkupStore.pdfName) }
    }

    func pageData(_ package: MarkupPackage) -> [Data] {
        pageURLs(package).compactMap { try? MaterializedFile.read($0) }
    }

    func pageURLs(_ package: MarkupPackage) -> [URL] {
        guard let root else { return [] }
        let folder = MarkupStore.folder(id: package.id, in: root)
        return package.pageImages.map { folder.appendingPathComponent($0) }
    }

    func saveAnnotatedPages(_ pages: [(drawing: Data, png: Data)], for package: MarkupPackage) throws {
        try savePages(Dictionary(uniqueKeysWithValues: pages.enumerated().map { ($0.offset, $0.element) }), for: package)
    }

    /// Saves ink and the flattened image of the pages given by index (a document saves only the
    /// pages whose ink changed; a note copy saves every page).
    func savePages(_ pages: [Int: (drawing: Data, png: Data)], for package: MarkupPackage, select: Bool = true) throws {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        var updated = package
        for index in pages.keys.sorted() {
            guard let page = pages[index] else { continue }
            try MarkupStore.saveAnnotation(page.drawing, name: MarkupExport.drawingName(page: index), package: &updated, in: root)
            try MarkupStore.savePage(page.png, page: index, package: &updated, in: root)
        }
        if updated.isDocument { updated.modified = Date() }
        try MarkupStore.update(updated, in: root)
        // The annotator's package as saved (`select` false: a save as it closes never opens it again).
        if select { selected = updated }
        if let index = packages.firstIndex(where: { $0.id == updated.id }) { packages[index] = updated }
        else { packages.insert(updated, at: 0) }
        reload()
    }

    /// The markup bar's save (2026-11-18): each changed page's strokes (`.drawing`), flattened
    /// image (`.png`) and, while the document has shapes, text or badges (`hasShapes`), its PaperKit
    /// marks (`.paper`, schema 2). With none left anywhere its `.paper` files go and it is plain
    /// ink again (schema 1). File work runs off the main actor; returns the package as saved.
    @discardableResult
    func savePaperPages(_ pages: [Int: MarkupPaperPageData], hasShapes: Bool, for package: MarkupPackage,
                        select: Bool = true) async throws -> MarkupPackage {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        let updated = try await Task.detached(priority: .userInitiated) {
            var updated = MarkupStore.load(id: package.id, in: root) ?? package
            // Schema 2 before any `.paper` is listed: an older build never sees one in a schema-1 sidecar.
            if hasShapes { updated.schema = MarkupPackage.shapesSchema }
            for index in pages.keys.sorted() {
                guard let page = pages[index] else { continue }
                try MarkupStore.saveAnnotation(page.drawing, name: MarkupExport.drawingName(page: index), package: &updated, in: root)
                if hasShapes, let paper = page.paper {
                    try MarkupStore.saveAnnotation(paper, name: MarkupExport.paperName(page: index), package: &updated, in: root)
                }
                try MarkupStore.savePage(page.png, page: index, package: &updated, in: root)
            }
            if !hasShapes, updated.paperFiles != nil {
                MarkupStore.removePaper(&updated, in: root)
            }
            updated.modified = Date()
            try MarkupStore.update(updated, in: root)
            return updated
        }.value
        if select { selected = updated }
        if let index = packages.firstIndex(where: { $0.id == updated.id }) { packages[index] = updated }
        reload()
        return updated
    }

    /// A document's saved PaperKit pages by page index.
    func savedPapers(_ package: MarkupPackage) -> [Int: Data] {
        guard let root else { return [:] }
        return MarkupExport.savedPapers(package, in: MarkupStore.folder(id: package.id, in: root))
    }

    /// Save PDF to…'s destination on the package (its sidecar), so the next save offers it and
    /// replaces the file it wrote. The package as listed now (ink saved since) is the one updated.
    func recordSavedPDF(_ saved: MarkupSavedPDF, for package: MarkupPackage) throws {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        var updated = MarkupStore.load(id: package.id, in: root) ?? package
        updated.savedPDF = saved
        try MarkupStore.update(updated, in: root)
        if selected?.id == package.id { selected = updated }
        if let index = packages.firstIndex(where: { $0.id == package.id }) { packages[index] = updated }
        reload()
    }

    /// The library file an imported document was kept as (Import to Annotate, 2026-11-18): from
    /// now on the markup is that file's (`documentMarkup(forFile:)`, the pen, `marks(forFile:)`).
    @discardableResult
    func recordSourceFile(_ path: String, for package: MarkupPackage) throws -> MarkupPackage {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        var updated = MarkupStore.load(id: package.id, in: root) ?? package
        updated.sourceFile = path
        try MarkupStore.update(updated, in: root)
        if let index = packages.firstIndex(where: { $0.id == package.id }) { packages[index] = updated }
        reload()
        return updated
    }

    /// Shows `notice` for eight seconds.
    func show(_ notice: MarkupNotice) {
        self.notice = notice
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    /// A document's saved ink by page index, so annotating picks up where it stopped.
    func savedDrawings(_ package: MarkupPackage) -> [Int: Data] {
        guard let root else { return [:] }
        return MarkupExport.savedDrawings(package, in: MarkupStore.folder(id: package.id, in: root))
    }

    /// The inbox's Share: the document with its saved ink, exported when a share target asks.
    func shareItem(_ package: MarkupPackage) -> AnnotatedPDFItem? {
        root.map { AnnotatedPDFItem(package: package, folder: MarkupStore.folder(id: package.id, in: $0),
                                    theme: renderTheme, imageFolder: imageFolder(for: package)) }
    }

    /// The document with its saved ink, as one PDF in a temporary folder (Share).
    func annotatedPDF(_ package: MarkupPackage) async throws -> URL {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        return try await MarkupExport.annotatedPDF(for: package, in: MarkupStore.folder(id: package.id, in: root),
                                             theme: renderTheme, imageFolder: imageFolder(for: package))
    }

    /// The folder a note's pictures resolve against (its own), for a live-editor markup's pages.
    func imageFolder(for package: MarkupPackage) -> URL? {
        guard !package.isDocument, let root else { return nil }
        // `.ecpad/markup` sits in the library's root.
        let library = root.deletingLastPathComponent().deletingLastPathComponent()
        return library.appendingPathComponent(package.notePath).deletingLastPathComponent()
    }

    /// Saves a live-editor markup (its ink is on the package; whoever changed the ink stamps
    /// `modified`) and, for Revise with Claude, its pictures; lists it. Returns the package as
    /// saved. `reloading` false (a pause in drawing): the list is updated in place, without
    /// reading every package again, unless a read is already under way: it may have read the
    /// folder before this save and would land a list without it, so it reads again.
    @discardableResult
    func saveOverlay(_ package: MarkupPackage, pictures: [Data]? = nil, reloading: Bool = true) throws -> MarkupPackage {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        var updated = package
        try MarkupStore.saveOverlay(&updated, pictures: pictures, in: root)
        if let index = packages.firstIndex(where: { $0.id == updated.id }) { packages[index] = updated }
        else { packages.insert(updated, at: 0) }
        if reloading || reloadTask != nil { reload() }
        return updated
    }

    /// The live-editor markup as stored now (another device may have saved it since the list was
    /// read), else as listed.
    func latest(_ package: MarkupPackage) -> MarkupPackage {
        guard let root, let stored = MarkupStore.load(id: package.id, in: root), stored.isWaiting else { return package }
        return stored
    }

    /// A note renamed or moved (a folder: every note under it), into or out of the Trash too: its
    /// markups and copies name the new path (the open Mark Up's package as well). Only packages
    /// listed now are rewritten, here on the main actor so no later save of the same package can
    /// land first; one still downloading keeps the old path.
    func remap(from: String, to: String, descendants: Bool) {
        if let session = overlay?.package,
           let moved = MarkupStore.remapped(session, from: from, to: to, descendants: descendants) {
            overlay?.package = moved
        }
        for (id, carry) in carries {
            guard let moved = MarkupStore.remapped(carry.package, from: from, to: to, descendants: descendants) else { continue }
            carries[id]?.package = moved
        }
        guard let root else { return }
        var changed = false
        for (index, package) in packages.enumerated() {
            guard let moved = MarkupStore.remapped(package, from: from, to: to, descendants: descendants) else { continue }
            let stored = MarkupStore.load(id: package.id, in: root)
                .flatMap { MarkupStore.remapped($0, from: from, to: to, descendants: descendants) } ?? moved
            do {
                try MarkupStore.update(stored, in: root)
                packages[index] = stored
                changed = true
            } catch {
                Self.log.error("markup didn't follow its note: \(error.localizedDescription, privacy: .public)")
            }
        }
        if changed { reload() }
    }

    /// Notes deleted for good (Empty Trash): their markups go (copies made for print stay in the
    /// inbox, as before).
    func removeNoteMarkups(for notePaths: [String]) {
        let removed = Set(notePaths)
        guard let root, !removed.isEmpty else { return }
        let gone = packages.filter { $0.isOverlay && removed.contains($0.notePath) }
        guard !gone.isEmpty else { return }
        for package in gone { try? MarkupStore.discard(id: package.id, in: root) }
        packages.removeAll { $0.isOverlay && removed.contains($0.notePath) }
        reload()
    }

    static let log = Logger(subsystem: "com.eddie.ecpad", category: "markup")

    /// Revise with Claude's page images of a live-editor markup, drawn now from its stored text
    /// and ink (off the main actor).
    func overlayPictures(_ package: MarkupPackage) async throws -> [Data] {
        guard let overlay = package.overlay else { throw MarkupError.unreadablePDF }
        let theme = renderTheme, folder = imageFolder(for: package)
        let text = package.noteText, paragraphs = package.paragraphs
        return await Task.detached(priority: .userInitiated) {
            MarkupOverlayRender.pictures(text: text, paragraphs: paragraphs, overlay: overlay, theme: theme, imageFolder: folder)
        }.value
    }

    func importScans(_ pages: [Data], fallback: MarkupPackage? = nil) throws -> MarkupPackage {
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        let id = pages.lazy.compactMap(MarkupScanner.detectID).first
        guard var package = id.flatMap({ scannedID in packages.first { $0.id == scannedID } }) ?? fallback else {
            throw MarkupError.copyNotFound
        }
        for (index, png) in pages.enumerated() { try MarkupStore.savePage(png, page: index, package: &package, in: root) }
        try MarkupStore.update(package, in: root)
        selected = package
        reload()
        return package
    }

    func read(_ package: MarkupPackage, request: @escaping AIImageStructuredRequest, persona: AIPersona) async {
        let images = pageData(package).map(AIImage.init(png:))
        guard !images.isEmpty else { error = "Add Pencil markup or scan the marked pages first."; return }
        await read(package, images: images, request: request, persona: persona)
    }

    func revise(_ package: MarkupPackage, request: @escaping AIImageStreamingRequest, persona: AIPersona,
                onReady: @escaping @MainActor () -> Void) {
        readingTask?.cancel()
        let pageURLs = pageURLs(package)
        guard !pageURLs.isEmpty else { error = "Add Pencil markup or scan the marked pages first."; return }
        isReading = true
        needsClaudeKey = false
        error = nil
        result = nil
        summary = ""
        streamedSummaries = [:]
        replaceProposals([])
        reviewPackage = package
        reviewIsCarriedOut = false
        selected = nil
        onReady()
        let routed = Self.routed(request, persona: persona)
        readingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let revision = try await MarkupReader(transport: .streaming(routed)).revise(package, pageURLs: pageURLs) { delta in
                    if let summary = delta.summary {
                        self.streamedSummaries[delta.batchIndex] = summary
                        self.summary = self.streamedSummaries.keys.sorted().compactMap { self.streamedSummaries[$0] }.joined(separator: " ")
                    }
                    self.appendProposals(delta.changes)
                }
                guard !Task.isCancelled else { return }
                summary = revision.summary
                replaceProposals(revision.changes)
                conflicts = []
                rejected = []
                accepted = []
                selectedSuggestions = []
                isReading = false
            } catch is CancellationError {
                isReading = false
            } catch {
                self.error = error.localizedDescription
                isReading = false
            }
        }
    }

    func cancelReading() {
        readingTask?.cancel()
        readingTask = nil
        isReading = false
    }

    /// The revision request with the safety core and how to read the writer's notes.
    static func routed(_ request: @escaping AIImageStreamingRequest, persona: AIPersona) -> AIImageStreamingRequest {
        { system, input, images, schema in
            let composed = [AIPrompts.safetyCore, system, "How to read these notes:\n" + persona.effectiveText]
                .joined(separator: "\n\n")
            return request(composed, input, images, schema)
        }
    }

    // MARK: Done hands the marks to Claude (2026-11-17)

    /// The read Done started for the note at `path`, if any.
    func carry(forNote path: String) -> (id: String, carry: MarkupCarry)? {
        carries.first { $0.value.package.notePath == path }.map { ($0.key, $0.value) }
    }

    /// Reads of the note's marks stop and their lines go (Mark Up entered on it again).
    func cancelCarries(forNote path: String) {
        for (id, carry) in carries where carry.package.notePath == path { cancelCarry(id) }
    }

    func cancelCarry(_ id: String) {
        carryTasks.removeValue(forKey: id)?.cancel()
        carries[id] = nil
    }

    /// Claude reads the markup's pictures (drawn now from its stored text and ink, never written
    /// to disk) with the revision request Revise with Claude used: the whole stream, then its changes.
    func carryRead(_ package: MarkupPackage, request: @escaping AIImageStreamingRequest, persona: AIPersona) async throws -> MarkupRevision {
        let pages = try await overlayPictures(package).map(AIImage.init(png:))
        guard !pages.isEmpty else { throw LibraryAIError.invalidResponse }
        try Task.checkCancellation()
        return try await MarkupReader(transport: .streaming(Self.routed(request, persona: persona))).revise(package, pages: pages)
    }

    /// Claude's changes are in the note: the pen strokes on the paragraphs they changed go
    /// (`MarkupCarryOut.clearing`; highlighter strokes and other paragraphs' marks stay; no ink
    /// left removes the markup) and, with `stamp`, the pen ink left is recorded as read. Nothing is
    /// written when the markup changed since it was handed to Claude (another device): its marks
    /// are read again at the next Done. Returns the markup as it was, when it was rewritten (Undo).
    func carriedOut(_ sent: MarkupPackage, pen: String?, changed: Set<String>, stamp: Bool) throws -> MarkupPackage? {
        guard let root, let stored = MarkupStore.load(id: sent.id, in: root), stored.isWaiting, stored.isOverlay,
              stored.paragraphs == sent.paragraphs, stored.penInkFingerprint == pen, let overlay = stored.overlay else { return nil }
        var updated = stored
        let groups = MarkupCarryOut.clearing(overlay.groups, paragraphs: stored.paragraphs, changed: changed)
        if groups != overlay.groups {
            guard !groups.isEmpty else {
                try discard(stored)
                return stored
            }
            updated.overlay?.groups = groups
            updated.modified = Date()
            // Only pen strokes went: the highlights read for it stand.
            if stored.highlightsRead { updated.highlightedInk = updated.inkFingerprint }
        }
        if stamp { updated.readInk = updated.penInkFingerprint }
        guard updated != stored else { return nil }
        try saveOverlay(updated, reloading: false)
        return stored
    }

    /// Undo: the markup as it was before its carried-out marks were cleared (unread again).
    func restoreCarried(_ before: MarkupPackage) throws {
        try saveOverlay(before, reloading: false)
    }

    /// Review after Done: the read's cards, those carried out as applied and those whose paragraph
    /// changed as not applied; suggestions can still be checked and accepted.
    func showCarriedOut(_ result: MarkupCarryResult, package: MarkupPackage) {
        cancelReading()
        replaceProposals(result.revision.changes)
        summary = result.revision.summary
        accepted = result.applied
        conflicts = result.conflicts
        rejected = []
        selectedSuggestions = []
        needsClaudeKey = false
        error = nil
        self.result = nil
        reviewIsCarriedOut = true
        selected = nil
        reviewPackage = package
    }

    private func read(_ package: MarkupPackage, images: [AIImage],
                      request: @escaping AIImageStructuredRequest, persona: AIPersona) async {
        isReading = true
        error = nil
        defer { isReading = false }
        do {
            let routed: AIImageStructuredRequest = { _, input, images, schema in
                try await request(AIPrompts.system(role: .markup, persona: persona), input, images, schema)
            }
            var found = try await MarkupReader(transport: .structured(routed)).read(package, pages: images)
            found += package.typedComments.enumerated().map { index, comment in
                MarkupEdit(paragraph: package.paragraphs.indices.contains(index) ? package.paragraphs[index].label : package.paragraphs.first?.label ?? "¶1",
                           action: .comment, before: "", after: "", note: comment)
            }
            replaceProposals(found)
            reviewIsCarriedOut = false
            reviewPackage = package
            conflicts = []
            rejected = []
            accepted = []
        } catch {
            self.error = error.localizedDescription
        }
    }

    func markApplied(_ package: MarkupPackage, at date: Date = Date()) throws {
        guard let root else { return }
        var updated = package
        updated.state = .applied(date)
        try MarkupStore.update(updated, in: root)
        reload()
    }

    func discard(_ package: MarkupPackage) throws {
        guard let root else { return }
        try MarkupStore.discard(id: package.id, in: root)
        // Gone from the list now, not when the reload lands (a note's Mark Up says it has none).
        packages.removeAll { $0.id == package.id }
        if selected?.id == package.id { selected = nil }
        if reviewPackage?.id == package.id { reviewPackage = nil; replaceProposals([]); summary = "" }
        reload()
    }
}

enum MarkupError: LocalizedError, Equatable {
    case copyNotFound
    case unreadablePDF, lockedPDF, emptyPDF
    case unreadablePicture
    var errorDescription: String? {
        switch self {
        case .copyNotFound: "The QR code did not match a markup copy. Choose the note it belongs to."
        case .unreadablePDF: "That file isn't a PDF EC Pad can open."
        case .lockedPDF: "That PDF is password-protected. Unlock it in another app, then import it again."
        case .emptyPDF: "That PDF has no pages."
        case .unreadablePicture: "That picture isn't one EC Pad can open."
        }
    }
}

enum MarkupScanner {
    static func detectID(_ png: Data) -> String? {
        guard let image = CGImageSourceCreateWithData(png as CFData, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }) else { return nil }
        return detectID(image)
    }

    static func detectID(_ image: CGImage) -> String? {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        if let devices = try? request.supportedComputeStageDevices {
            for (stage, options) in devices {
                if let cpu = options.first(where: { if case .cpu = $0 { return true }; return false }) {
                    request.setComputeDevice(cpu, for: stage)
                }
            }
        }
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return request.results?.compactMap(\.payloadStringValue).first ?? decodeGeneratedQR(image)
    }

    /// Vision is the production scanner (and handles perspective). This small fallback decodes
    /// EC Pad's own axis-aligned Version-1 symbols when Vision hardware is unavailable, including
    /// in sandboxed unit-test hosts.
    private static func decodeGeneratedQR(_ image: CGImage) -> String? {
        let width = image.width
        let height = image.height
        var gray = [UInt8](repeating: 255, count: width * height)
        guard let context = CGContext(data: &gray, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in (width * 3 / 5)..<width where gray[y * width + x] < 80 {
                minX = min(minX, x); minY = min(minY, y)
                maxX = max(maxX, x); maxY = max(maxY, y)
            }
        }
        guard maxX > minX, maxY > minY else { return nil }
        let pitchX = CGFloat(maxX - minX + 1) / 21
        let pitchY = CGFloat(maxY - minY + 1) / 21
        guard abs(pitchX - pitchY) < max(pitchX, pitchY) * 0.2, pitchX >= 1 else { return nil }
        var sampled = [Bool](repeating: false, count: 21 * 21)
        for row in 0..<21 { for column in 0..<21 {
            let x = min(width - 1, minX + Int((CGFloat(column) + 0.5) * pitchX))
            let y = min(height - 1, minY + Int((CGFloat(row) + 0.5) * pitchY))
            sampled[row * 21 + column] = gray[y * width + x] < 128
        } }
        for verticalFlip in [false, true] {
            for horizontalFlip in [false, true] {
                var oriented = [Bool](repeating: false, count: sampled.count)
                for row in 0..<21 { for column in 0..<21 {
                    let sourceRow = verticalFlip ? 20 - row : row
                    let sourceColumn = horizontalFlip ? 20 - column : column
                    oriented[row * 21 + column] = sampled[sourceRow * 21 + sourceColumn]
                } }
                if let value = decodeVersionOne(oriented) { return value }
            }
        }
        return nil
    }

    private static func decodeVersionOne(_ modules: [Bool]) -> String? {
        let size = 21
        var function = [Bool](repeating: false, count: size * size)
        func mark(_ row: Int, _ column: Int) {
            guard row >= 0, column >= 0, row < size, column < size else { return }
            function[row * size + column] = true
        }
        func finder(_ row: Int, _ column: Int) {
            for y in -1...7 { for x in -1...7 { mark(row + y, column + x) } }
        }
        finder(0, 0); finder(0, size - 7); finder(size - 7, 0)
        for index in 8..<(size - 8) { mark(6, index); mark(index, 6) }
        for index in 0..<6 { mark(index, 8) }
        mark(7, 8); mark(8, 8); mark(8, 7)
        for index in 9..<15 { mark(8, 14 - index) }
        for index in 0..<8 { mark(8, size - 1 - index) }
        for index in 8..<15 { mark(size - 15 + index, 8) }
        mark(size - 8, 8)

        var stream: [Bool] = []
        var right = size - 1
        while right >= 1 {
            if right == 6 { right -= 1 }
            for vertical in 0..<size {
                let upward = ((right + 1) & 2) == 0
                let row = upward ? size - 1 - vertical : vertical
                for offset in 0..<2 {
                    let column = right - offset
                    guard !function[row * size + column] else { continue }
                    stream.append(modules[row * size + column] != ((row + column).isMultiple(of: 2)))
                }
            }
            right -= 2
        }
        func integer(at offset: Int, count: Int) -> Int {
            stream[offset..<offset + count].reduce(0) { ($0 << 1) | ($1 ? 1 : 0) }
        }
        guard stream.count >= 12, integer(at: 0, count: 4) == 0b0100 else { return nil }
        let count = integer(at: 4, count: 8)
        guard count <= 17, stream.count >= 12 + count * 8 else { return nil }
        let bytes = (0..<count).map { UInt8(integer(at: 12 + $0 * 8, count: 8)) }
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return nil }
        return String(bytes: bytes, encoding: .utf8)
    }
}
