import Foundation
import Observation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Share PDF… (2026-11-28): renders any note — ordinary notes, Claude Code research notes,
/// project Highlights pages, and project AI Docs — to a clean, light Letter/A4 PDF using the
/// editor's own TextKit renderer (`NotePrint.pdf`), writes it to a unique temporary file named
/// `<Title>.pdf`, and hands it to the system share sheet (macOS: `NSSharingServicePicker` with
/// AirDrop, Mail, Messages and Save PDF…; iOS: `UIActivityViewController`).
enum NotePDFShare {
    static let directoryName = "EC Pad Shared PDF"
    /// Sibling export folders older than this are pruned when a new PDF is written.
    static let staleAge: TimeInterval = 3600

    /// `<Title>.pdf`, sanitized for file paths; empty titles become `Untitled.pdf`.
    static func fileName(title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return MarkupExport.savedFileName(trimmed.isEmpty ? "Untitled" : trimmed)
    }

    /// Standard regional paper (Letter in US/CA/etc., A4 elsewhere) with clean margins.
    static func paper(region: String? = Locale.current.region?.identifier) -> NotePrint.Paper {
        NotePrint.Paper.usual(region: region)
    }

    /// Writes `pdf` to `<baseDirectory>/EC Pad Shared PDF/<UUID>/<Title>.pdf` and prunes stale
    /// sibling folders so AirDrop/Mail never race with a subsequent share.
    static func write(_ pdf: Data, title: String, in baseDirectory: URL = FileManager.default.temporaryDirectory,
                      now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        let root = baseDirectory.appendingPathComponent(directoryName, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        pruneStale(in: root, now: now, fileManager: fm)
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName(title: title))
        try pdf.write(to: url, options: .atomic)
        return url
    }

    private static func pruneStale(in root: URL, now: Date, fileManager: FileManager) {
        guard let entries = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                                 options: [.skipsHiddenFiles]) else { return }
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = values?.contentModificationDate, now.timeIntervalSince(modified) >= staleAge {
                try? fileManager.removeItem(at: entry)
            }
        }
    }
}

/// Hands a finished PDF file to the system share UI (`SystemNotePDFSharer`). Tests stand in a
/// recorder so no test opens a real share sheet or save panel.
@MainActor
protocol NotePDFSharing: AnyObject {
    func present(_ url: URL, title: String)
}

/// Share PDF…'s single-flight controller: generates the PDF off the main actor, writes it to a
/// clean temporary file, and hands the URL to `sharer`. A second share while one is preparing does
/// nothing.
@MainActor
@Observable
final class NotePDFShareController {
    private(set) var isPreparing = false
    @ObservationIgnored var sharer: NotePDFSharing
    @ObservationIgnored var paper: () -> NotePrint.Paper = { NotePDFShare.paper() }
    @ObservationIgnored var makePDF: @Sendable (NotePrint.Job) throws -> Data = { try NotePrint.pdf($0) }
    @ObservationIgnored var writePDF: @Sendable (Data, String) throws -> URL = { try NotePDFShare.write($0, title: $1) }
    @ObservationIgnored private var task: Task<Void, Never>?

    init(sharer: NotePDFSharing? = nil) {
        self.sharer = sharer ?? SystemNotePDFSharer()
    }

    /// Starts rendering and sharing `job`; returns false when a PDF share is already preparing.
    @discardableResult
    func start(_ job: NotePrint.Job, failed: @escaping @MainActor (Error) -> Void) -> Bool {
        start(load: { job }, failed: failed)
    }

    /// Loads `job` asynchronously on the main actor (e.g., thawing saved ink for a non-open note),
    /// renders and writes the PDF off the main actor, then presents it.
    @discardableResult
    func start(load: @escaping @MainActor () async -> NotePrint.Job?,
               failed: @escaping @MainActor (Error) -> Void) -> Bool {
        guard !isPreparing else { return false }
        isPreparing = true
        let make = makePDF
        let write = writePDF
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.isPreparing = false }
            guard let job = await load() else { return }
            let result = await Task.detached(priority: .userInitiated) {
                Result<URL, Error> {
                    let pdf = try make(job)
                    return try write(pdf, job.title)
                }
            }.value
            switch result {
            case .success(let url): self.sharer.present(url, title: job.title)
            case .failure(let error): failed(error)
            }
        }
        return true
    }

    /// Waits for the active PDF share job to finish (tests).
    func waitForJob() async { await task?.value }
}

/// Platform share UI for a rendered note PDF.
/// - macOS: `NSSharingServicePicker` (AirDrop, Mail, Messages, Notes…) plus a `Save PDF…` item
///   that writes to any user-chosen folder via `NSSavePanel`.
/// - iOS: hands the URL to `presentURL` (wired to `AppModel.exportShare` -> `ShareSheet`).
@MainActor
final class SystemNotePDFSharer: NSObject, NotePDFSharing {
    var onSaveError: ((Error) -> Void)?
    #if os(iOS)
    var presentURL: ((URL) -> Void)?
    #endif

    func present(_ url: URL, title: String) {
        #if os(macOS)
        guard let window = NSApp.mainWindow ?? NSApp.keyWindow, let view = window.contentView else {
            savePDF(url)
            return
        }
        let picker = NSSharingServicePicker(items: [url])
        picker.delegate = self
        let mouse = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let anchor: NSRect
        if view.bounds.insetBy(dx: 16, dy: 16).contains(mouse) {
            anchor = NSRect(x: mouse.x, y: mouse.y, width: 1, height: 1)
        } else {
            anchor = NSRect(x: view.bounds.maxX - 120, y: view.bounds.maxY - Theme.standard.titleBarHeight, width: 1, height: 1)
        }
        picker.show(relativeTo: anchor, of: view, preferredEdge: .minY)
        #else
        presentURL?(url)
        #endif
    }

    #if os(macOS)
    private func savePDF(_ sourceURL: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = sourceURL.lastPathComponent
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            let data = try Data(contentsOf: sourceURL)
            try data.write(to: destination, options: .atomic)
        } catch {
            onSaveError?(error)
        }
    }
    #endif
}

#if os(macOS)
extension SystemNotePDFSharer: NSSharingServicePickerDelegate {
    nonisolated func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker,
                                          sharingServicesForItems items: [Any],
                                          proposedSharingServices proposedServices: [NSSharingService]) -> [NSSharingService] {
        guard let url = items.first as? URL else { return proposedServices }
        let image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "Save PDF") ?? NSImage()
        let save = NSSharingService(title: "Save PDF…", image: image, alternateImage: nil) { [weak self] in
            Task { @MainActor [weak self] in self?.savePDF(url) }
        }
        return proposedServices + [save]
    }
}
#endif

extension AppModel {
    /// What File › Share PDF… (⇧⌘P) shares: what the detail shows — the open AI Doc, or the open
    /// note (ordinary library note, Claude Code research note, or project Highlights page).
    enum PDFShareTarget: Equatable {
        case openNote
        case synthesis(folder: String)
    }

    var pdfShareTarget: PDFShareTarget? {
        guard isUsable, !isMarkingUp else { return nil }
        if detailPage == nil, projectReadAllFolder == nil, let item = projectPreview {
            if item.type == .synthesis,
               let folder = snapshot.projects.first(where: { $0.synthesisPath == item.target })?.folder,
               canShareProjectSynthesisPDF(folder) {
                return .synthesis(folder: folder)
            }
            return nil
        }
        return canShareCurrentNotePDF ? .openNote : nil
    }

    var canSharePDF: Bool { pdfShareTarget != nil && !pdfShare.isPreparing }

    /// The open note has words or Pencil ink, is downloaded, and Mark Up is off.
    var canShareCurrentNotePDF: Bool {
        guard isUsable, openSheet != nil, !isOpenSheetDownloading, !isMarkingUp else { return false }
        if stats.chars > 0, editor.text.contains(where: { !$0.isWhitespace }) { return true }
        return !(editor.handwriting?.sources ?? []).isEmpty || !(editor.markupInk?.sources ?? []).isEmpty
    }

    /// Shares whatever the detail shows (File › Share PDF… ⇧⌘P).
    func shareCurrentPDF() {
        switch pdfShareTarget {
        case .openNote: shareCurrentNotePDF()
        case .synthesis(let folder): shareProjectSynthesisPDF(folder)
        case nil: break
        }
    }

    /// Shares the open note (library note, Claude Code research note, or project Highlights page)
    /// as a clean PDF.
    func shareCurrentNotePDF() {
        guard canShareCurrentNotePDF, let job = currentNotePDFJob() else { return }
        pdfShare.start(job) { [weak self] error in self?.report(error, title: "Couldn't Share PDF") }
    }

    /// Whether a library note (open or closed) can be shared as a PDF right now.
    func canShareNotePDF(_ sheet: SheetMeta) -> Bool {
        if sheet.path == openSheet?.path { return canShareCurrentNotePDF }
        guard isUsable, sheet.contentAvailable else { return false }
        return sheet.content.contains(where: { !$0.isWhitespace })
            || handwriting.paths.contains(sheet.path)
            || markup.noteMarkup(for: sheet.path)?.overlay?.groups.isEmpty == false
    }

    /// Shares any library note as a PDF (uses the live editor if it is open, otherwise reads its
    /// stored text and saved ink without switching the open note).
    func shareNotePDF(_ sheet: SheetMeta) {
        if sheet.path == openSheet?.path { shareCurrentNotePDF(); return }
        guard canShareNotePDF(sheet) else { return }
        let title = sheet.title.isEmpty ? "Untitled" : sheet.title
        shareStoredNotePDF(path: sheet.path, title: title, text: sheet.content)
    }

    /// Whether a Claude Code research note or project Highlights page can be shared as a PDF.
    func canShareProjectDocumentPDF(_ path: String) -> Bool {
        if path == openSheet?.path { return canShareCurrentNotePDF }
        guard isUsable, let note = claudeCodeNote(path) ?? projectPageDocument(path), note.contentAvailable else { return false }
        return note.content.contains(where: { !$0.isWhitespace })
            || handwriting.paths.contains(path)
            || markup.noteMarkup(for: path)?.overlay?.groups.isEmpty == false
    }

    /// Shares a project's Claude Code research note or Highlights page as a PDF without switching
    /// the open note.
    func shareProjectDocumentPDF(_ path: String) {
        if path == openSheet?.path { shareCurrentNotePDF(); return }
        guard isUsable, let note = claudeCodeNote(path) ?? projectPageDocument(path),
              canShareProjectDocumentPDF(path) else { return }
        let title = note.title.isEmpty ? "Untitled" : note.title
        shareStoredNotePDF(path: path, title: title, text: note.content)
    }

    /// Whether a project's AI Doc has content to share as a PDF.
    func canShareProjectSynthesisPDF(_ folder: String) -> Bool {
        guard isUsable, project(folder) != nil, let text = projectSynthesisText(folder) else { return false }
        return text.contains(where: { !$0.isWhitespace })
    }

    /// Shares a project's AI Doc (`AI Doc.md`) as a clean PDF.
    func shareProjectSynthesisPDF(_ folder: String) {
        guard isUsable, let project = project(folder), let raw = projectSynthesisText(folder),
              raw.contains(where: { !$0.isWhitespace }) else { return }
        let text = ClaudeText.displayQuotes(raw)
        let job = NotePrint.Job(title: project.name + " · AI Doc", text: text, typography: typography,
                                imageFolder: libraryURL?.appendingPathComponent(folder), ink: [], paper: pdfShare.paper())
        pdfShare.start(job) { [weak self] error in self?.report(error, title: "Couldn't Share PDF") }
    }

    /// The open note packaged for Share PDF… (live text, typography, pictures folder, ink, standard paper).
    func currentNotePDFJob() -> NotePrint.Job? {
        let text = editor.text
        let ink = (editor.handwriting?.sources ?? []) + (editor.markupInk?.sources ?? [])
        guard text.contains(where: { !$0.isWhitespace }) || !ink.isEmpty else { return nil }
        return NotePrint.Job(title: currentNoteTitle(), text: text, typography: typography,
                             imageFolder: editor.imageFolder, ink: ink, paper: pdfShare.paper())
    }

    private func shareStoredNotePDF(path: String, title: String, text: String) {
        let folder = libraryURL?.appendingPathComponent((path as NSString).deletingLastPathComponent)
        let typography = typography
        let paper = pdfShare.paper()
        pdfShare.start(load: { [weak self] in
            guard let self else { return nil }
            let ink = await self.storedNoteInk(path: path, text: text)
            guard text.contains(where: { !$0.isWhitespace }) || !ink.isEmpty else { return nil }
            return NotePrint.Job(title: title, text: text, typography: typography, imageFolder: folder, ink: ink, paper: paper)
        }, failed: { [weak self] error in
            self?.report(error, title: "Couldn't Share PDF")
        })
    }

    /// Saved handwriting and markup ink for a non-open note, thawed against `text`.
    func storedNoteInk(path: String, text: String) async -> [HandwritingInk.Source] {
        var sources: [HandwritingInk.Source] = []
        if case .ink(let file) = await handwriting.read(path), !file.groups.isEmpty {
            sources.append(contentsOf: HandwritingInk.thaw(file.groups, text: text).sources)
        }
        if let package = markup.noteMarkup(for: path), let overlay = package.overlay, !overlay.groups.isEmpty {
            let paragraphs = HandwritingInk.paragraphs(text)
            sources.append(contentsOf: HandwritingInk.markup(overlay, stored: package.paragraphs, on: paragraphs).sources)
        }
        return sources
    }
}
