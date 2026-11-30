import Foundation
import PDFKit

/// The text of a file in a project, for Claude (the synthesis, the box, Draft with Claude): a PDF's
/// text through PDFKit, a CSV/TSV's first `maxRows` rows (and how many more there are), a
/// plain-text file as it is; capped at `maxCharacters`; nil for anything else (images, documents
/// EC Pad cannot read; an annotated PDF EC Pad exported). `cached` keeps extracted text in Application Support per file fingerprint.
enum ProjectFileText {
    static let maxCharacters = 40_000
    /// Rows of a table kept as material.
    static let maxRows = 50
    static let textExtensions: Set<String> = ["md", "markdown", "txt", "text", "csv", "json", "tsv"]

    static func isReadable(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ext == "pdf" || textExtensions.contains(ext)
    }

    static func text(of url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            guard !MaterializedFile.isPending(url), let document = PDFDocument(url: url) else { return nil }
            // An annotated PDF EC Pad saved (Save PDF to…, Share) is the writer's marked-up copy,
            // never Claude's material.
            guard !MarkupExport.isAnnotatedExport(document) else { return nil }
            var out = ""
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index)?.string else { continue }
                out += (out.isEmpty ? "" : "\n\n") + page
                if out.count >= maxCharacters { break }
            }
            return capped(out)
        }
        guard textExtensions.contains(ext), let data = try? MaterializedFile.read(url) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return capped(ext == "csv" || ext == "tsv" ? rows(text) : text)
    }

    /// A table's first `maxRows` rows (the header counts as one), then “(N more rows)”.
    static func rows(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count > maxRows else { return lines.joined(separator: "\n") }
        let rest = lines.count - maxRows
        return lines.prefix(maxRows).joined(separator: "\n") + "\n(\(rest) more \(rest == 1 ? "row" : "rows"))"
    }

    /// `url`'s text through a cache in `directory` keyed by `fingerprint` (path, size, date):
    /// read from there when present, else extracted once and written (best effort).
    static func cached(_ url: URL, fingerprint: String, in directory: URL?) -> String? {
        let file = directory?.appendingPathComponent(GranolaLedger.hash(fingerprint) + ".txt")
        if let file, let data = try? MaterializedFile.read(file) { return String(decoding: data, as: UTF8.self) }
        guard let text = text(of: url) else { return nil }
        if let file, let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: file, options: .atomic)
        }
        return text
    }

    private static func capped(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > maxCharacters ? String(trimmed.prefix(maxCharacters)) : trimmed
    }
}
