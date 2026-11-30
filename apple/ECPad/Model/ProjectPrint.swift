import CoreGraphics
import Foundation
import OSLog
import PDFKit

/// Print all files in a project (`ProjectPrint`, 2026-11-30): collects a project's printable Docs
/// (My Doc, AI Doc, Highlights) and listed items (notes, Claude Code notes, meetings, voice notes,
/// journal passages, PDFs with saved Pencil annotations, pictures with saved annotations, and plain
/// text files) and combines the selected items off the main actor into a single print-ready PDF
/// where each file starts on a fresh page. Pure rendering & packet assembly; tested in `ProjectPrintTests`.
enum ProjectPrint {
    static let log = Logger(subsystem: "com.eddie.ecpad", category: "project-print")

    enum Kind: String, Equatable, Sendable {
        case doc, note, claudeCode, meeting, voice, passage, pdf, picture, textFile

        var symbol: String {
            switch self {
            case .doc: "doc.richtext"
            case .note: "doc.text"
            case .claudeCode: "terminal"
            case .meeting: "waveform"
            case .voice: "mic"
            case .passage: "book"
            case .pdf: "doc.fill"
            case .picture: "photo"
            case .textFile: "doc.plaintext"
            }
        }
    }

    enum Status: Equatable, Sendable {
        case ready
        case downloading
    }

    enum Payload: Sendable {
        case markdown(text: String, imageFolder: URL?, ink: [HandwritingInk.Source])
        case pdf(url: URL, marks: MarkedPDF?)
        case picture(url: URL, marks: MarkedPDF?)
        case plainText(url: URL)
    }

    struct Item: Identifiable, Sendable {
        let id: String
        let title: String
        let kind: Kind
        let subtitle: String
        var payload: Payload
        var status: Status
        /// Optional library note path whose saved handwriting/markup ink can be thawed asynchronously.
        let inkNotePath: String?

        var isReady: Bool { status == .ready }
    }

    enum SkipReason: Equatable, Sendable {
        case link
        case unsupportedFile
        case empty
        case missing
    }

    struct SkippedItem: Equatable, Sendable {
        let title: String
        let reason: SkipReason
    }

    struct BuildResult: Sendable {
        let pdf: Data
        let pageCount: Int
        let includedCount: Int
        let failedItems: [String]
    }

    enum PrintError: LocalizedError, Equatable {
        case nothingToPrint
        case allFailed([String])

        var errorDescription: String? {
            switch self {
            case .nothingToPrint:
                "Select at least one printable file to print."
            case .allFailed(let names):
                if names.count == 1, let first = names.first {
                    "EC Pad couldn't prepare “\(first)” for printing."
                } else {
                    "EC Pad couldn't prepare any of the selected files for printing."
                }
            }
        }
    }

    private static let plainTextExtensions: Set<String> = [
        "txt", "md", "markdown", "csv", "tsv", "json", "yaml", "yml", "xml", "log"
    ]

    /// Whether a copied project file with `path` can be read and rendered as plain UTF-8 text.
    static func isPlainTextFile(_ path: String) -> Bool {
        plainTextExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Quiet, human-readable summary of skipped items (nil when none).
    static func skippedSummary(_ skipped: [SkippedItem]) -> String? {
        guard !skipped.isEmpty else { return nil }
        let links = skipped.filter { $0.reason == .link }.count
        let unsupported = skipped.filter { $0.reason == .unsupportedFile }.count
        let missing = skipped.filter { $0.reason == .missing }.count
        let empty = skipped.filter { $0.reason == .empty }.count
        var parts: [String] = []
        if links > 0 { parts.append("\(links) \(links == 1 ? "web link" : "web links")") }
        if unsupported > 0 { parts.append("\(unsupported) unsupported \(unsupported == 1 ? "file" : "files")") }
        if missing > 0 { parts.append("\(missing) missing \(missing == 1 ? "item" : "items")") }
        if empty > 0 { parts.append("\(empty) empty \(empty == 1 ? "note" : "notes")") }
        guard !parts.isEmpty else { return nil }
        let joined: String
        if parts.count == 1 {
            joined = parts[0]
        } else {
            joined = parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        }
        let total = links + unsupported + missing + empty
        return "\(joined) \(total == 1 ? "isn't" : "aren't") printable."
    }

    /// Combines `items` in order into a single print-ready PDF, each item starting on a fresh page.
    /// Runs off the main actor; checks cancellation between items and calls `onProgress(done, total)`
    /// after each item completes. Individual unreadable/locked items are skipped and reported in
    /// `BuildResult.failedItems` so one bad file never blocks the rest of the project.
    nonisolated static func build(
        items: [Item],
        typography: TypographyPreferences,
        paper: NotePrint.Paper,
        onProgress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }
    ) async throws -> BuildResult {
        let ready = items.filter(\.isReady)
        guard !ready.isEmpty else { throw PrintError.nothingToPrint }

        let combined = PDFDocument()
        var included = 0
        var failed: [String] = []
        let total = ready.count

        for (index, item) in ready.enumerated() {
            try Task.checkCancellation()
            let pages: [PDFPage]?
            do {
                pages = try await renderPages(for: item, typography: typography, paper: paper)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log.error("ProjectPrint skipped item: \(error.localizedDescription, privacy: .public)")
                pages = nil
            }
            if let pages, !pages.isEmpty {
                for page in pages {
                    combined.insert(page, at: combined.pageCount)
                }
                included += 1
            } else {
                failed.append(item.title)
            }
            onProgress(index + 1, total)
        }

        try Task.checkCancellation()
        guard combined.pageCount > 0, let data = combined.dataRepresentation() else {
            throw PrintError.allFailed(failed)
        }
        return BuildResult(pdf: data, pageCount: combined.pageCount, includedCount: included, failedItems: failed)
    }

    nonisolated private static func renderPages(
        for item: Item,
        typography: TypographyPreferences,
        paper: NotePrint.Paper
    ) async throws -> [PDFPage] {
        let pdfData: Data?
        switch item.payload {
        case .markdown(let text, let imageFolder, let ink):
            let job = NotePrint.Job(title: item.title, text: text, typography: typography,
                                    imageFolder: imageFolder, ink: ink, paper: paper)
            pdfData = try NotePrint.pdf(job)

        case .pdf(let url, let marks):
            if let marks, let annotated = await marks.data() {
                pdfData = annotated
            } else {
                pdfData = try MaterializedFile.read(url)
            }

        case .picture(let url, let marks):
            if let marks, let annotated = await marks.data() {
                pdfData = annotated
            } else {
                let raw = try MaterializedFile.read(url)
                let singlePage = try PicturePDF.pdfData(fromPicture: raw)
                pdfData = fittedOnPaper(singlePage, paper: paper) ?? singlePage
            }

        case .plainText(let url):
            let raw = try MaterializedFile.read(url)
            let body = String(decoding: raw, as: UTF8.self)
            guard body.contains(where: { !$0.isWhitespace }) else { return [] }
            let ext = url.pathExtension.lowercased()
            let markdown: String
            if ext == "md" || ext == "markdown" {
                markdown = body
            } else {
                markdown = "# \(item.title)\n\n```\n\(body)\n```\n"
            }
            let job = NotePrint.Job(title: item.title, text: markdown, typography: typography,
                                    imageFolder: url.deletingLastPathComponent(), ink: [], paper: paper)
            pdfData = try NotePrint.pdf(job)
        }

        guard let pdfData, let doc = PDFDocument(data: pdfData), !doc.isLocked, doc.pageCount > 0 else {
            return []
        }
        return (0..<doc.pageCount).compactMap { doc.page(at: $0) }
    }

    /// Places a single-page picture PDF centered within `paper`'s printable area so high-resolution
    /// photos match the rest of the printed project's page size cleanly.
    nonisolated private static func fittedOnPaper(_ picturePDF: Data, paper: NotePrint.Paper) -> Data? {
        guard let sourceDoc = PDFDocument(data: picturePDF), let page = sourceDoc.page(at: 0) else { return nil }
        let picSize = MarkupExport.displaySize(of: page)
        guard picSize.width > 0, picSize.height > 0 else { return nil }
        let margin: CGFloat = 36
        let printable = CGRect(x: margin, y: margin,
                               width: max(paper.size.width - margin * 2, 72),
                               height: max(paper.size.height - margin * 2, 72))
        let scale = min(printable.width / picSize.width, printable.height / picSize.height)
        let drawSize = CGSize(width: picSize.width * scale, height: picSize.height * scale)
        let drawRect = CGRect(
            x: printable.minX + (printable.width - drawSize.width) / 2,
            y: printable.minY + (printable.height - drawSize.height) / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        let out = NSMutableData()
        var media = CGRect(origin: .zero, size: paper.size)
        guard let consumer = CGDataConsumer(data: out as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &media, nil) else { return nil }
        ctx.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: &media, length: MemoryLayout<CGRect>.size)] as CFDictionary)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(media)
        ctx.saveGState()
        ctx.translateBy(x: drawRect.minX, y: drawRect.minY)
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        ctx.restoreGState()
        ctx.endPDFPage()
        ctx.closePDF()
        return out as Data
    }
}
