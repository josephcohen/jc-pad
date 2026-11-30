import Darwin
import Foundation

/// A library PDF shows its saved marks wherever EC Pad shows it (2026-11-18; Eddie: “i just
/// annotated a pdf olto price and when i saved it it disappeared”: the ink was saved, but the
/// project's viewer he landed on after Done showed the file without it).
///
/// The marks are the file's markup (the newest waiting document made from it, the one the pen
/// opens) when it has saved ink. They are drawn over the markup's own copy of the pages, what the
/// ink was drawn on, by the composer Share and Save PDF to… use (`MarkupExport.annotatedPDFData`),
/// in memory and off the main actor. The file itself is never changed. Pure but for `data()`.
struct MarkedPDF: Equatable, Sendable {
    /// The file's markup.
    let package: MarkupPackage
    /// Its folder (`.ecpad/markup/<id>`).
    let folder: URL
    /// What the marked document is made from: the markup, its last save, its ink and PaperKit
    /// files and its files as last seen on disk (`stamp`). A preview builds again only when this changes.
    let key: String

    /// The files the marks are drawn from: each page's ink (`.drawing`) and, since the markup bar
    /// (build 169), its PaperKit marks (`.paper`: shapes, text, Number badges and strokes). A page
    /// with only shapes may have no strokes at all: either kind of file is marks.
    static func markFiles(_ package: MarkupPackage) -> [String] {
        package.drawingFiles.sorted() + (package.paperFiles ?? []).sorted()
    }

    /// The marks over the library file at `path`, from the markups as listed (`root` is
    /// `.ecpad/markup`, `stamps` each markup's `stamp`); nil (the file is shown alone) when it has
    /// no waiting document markup or that markup has no saved ink.
    static func marks(forFile path: String, packages: [MarkupPackage], root: URL,
                      stamps: [String: String] = [:]) -> MarkedPDF? {
        guard let package = MarkupStore.documentMarkup(packages, forFile: path), !markFiles(package).isEmpty else { return nil }
        let key = [package.id, "\(package.lastSaved.timeIntervalSinceReferenceDate)",
                   markFiles(package).joined(separator: ","), stamps[package.id] ?? ""].joined(separator: "|")
        return MarkedPDF(package: package, folder: MarkupStore.folder(id: package.id, in: root), key: key)
    }

    /// A document markup's files (its PDF, ink and PaperKit marks) as they are on disk: date, size
    /// and whether iCloud holds only a placeholder, one stat each, nothing read. Marks that arrive
    /// from another device after its sidecar change it, so they are made again (`MarkupController.reload`).
    static func stamp(_ package: MarkupPackage, in folder: URL) -> String {
        ([MarkupStore.pdfName] + markFiles(package)).map { name in
            var info = stat()
            let path = folder.appendingPathComponent(name).path
            guard stat(path, &info) == 0 else {
                return FileManager.default.fileExists(atPath: MaterializedFile.placeholderURL(for: URL(fileURLWithPath: path)).path) ? "icloud" : "-"
            }
            let dataless = MaterializedFile.isDataless(flags: info.st_flags) ? "d" : ""
            return "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec):\(info.st_size)\(dataless)"
        }.joined(separator: ",")
    }

    /// The marked PDF's bytes, or nil when they can't be made now: its PDF, an ink file or a
    /// PaperKit page still in iCloud (asked for, never waited on: the file is shown alone until it
    /// arrives), or unreadable. File, drawing and PaperKit rendering work: run it off the main
    /// actor (`build`, a detached task: `MarkupPaper.image` is nonisolated and PaperKit's `draw`
    /// is `nonisolated(nonsending)`, so both run on that task's executor). Stops between pages
    /// once cancelled.
    func data() async -> Data? {
        let files = [MarkupStore.pdfName] + Self.markFiles(package)
        guard !files.contains(where: { MaterializedFile.isPending(folder.appendingPathComponent($0)) }) else { return nil }
        return try? await MarkupExport.annotatedPDFData(for: package, in: folder)
    }

    /// While the annotator shows these marks (its full-screen cover on iPhone and iPad), the
    /// preview under it waits this long after a save before it builds, so a pause in drawing does
    /// not start a build the next stroke cancels; usually the marks are ready by Done.
    static let coveredDelay: Duration = .seconds(1)

    /// `data()` off the main actor; cancelling the caller stops it (between pages). `covered`:
    /// the annotator is open on these marks (`coveredDelay`, at a lower priority).
    static func build(_ marks: MarkedPDF, covered: Bool = false) async -> Data? {
        if covered {
            try? await Task.sleep(for: coveredDelay)
            guard !Task.isCancelled else { return nil }
        }
        let work = Task.detached(priority: covered ? .utility : .userInitiated) { await marks.data() }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }
}
