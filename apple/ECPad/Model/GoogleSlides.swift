import Foundation

/// A Google Slides deck from its link, for Import to Annotate. There is no Google sign-in: the
/// deck is fetched through Google's PDF export, which answers only for a deck shared as "Anyone
/// with the link" (a private deck gets a sign-in page, a 401/403 or a 404 instead of a PDF).
enum GoogleSlides {
    /// What a pasted link is.
    enum Link: Equatable {
        /// An editor, viewer or present link: the deck's id.
        case deck(String)
        /// A "Publish to the web" link (`/d/e/<published id>/pub`): it has no PDF export.
        case published
        /// Not a Google Slides link.
        case other
    }

    /// The deck behind `link`: `https://docs.google.com/presentation/d/<ID>/edit#slide=id.p`,
    /// `/view`, `/pub`, `/present`, with or without `u/0/`, a query or a fragment, or no scheme.
    static func parse(_ link: String) -> Link {
        guard let id = fileID(link, product: "presentation") else { return .other }
        if id == "e" { return .published }
        return isFileID(id) ? .deck(id) : .other
    }

    /// The path component after `/<product>/d/` (or `/<product>/u/N/d/`) of a docs.google.com
    /// link (Slides `presentation`, Docs `document`); "e" for a "Publish to the web" link.
    static func fileID(_ link: String, product: String) -> String? {
        var text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host?.lowercased(),
              host == "docs.google.com" || host == "www.docs.google.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let start = parts.firstIndex(of: product) else { return nil }
        var index = start + 1
        // `/<product>/u/0/d/<ID>`: the signed-in account's slot.
        if parts.indices.contains(index + 1), parts[index] == "u" { index += 2 }
        guard parts.indices.contains(index), parts[index] == "d", parts.indices.contains(index + 1) else { return nil }
        return parts[index + 1]
    }

    /// Google's file ids: letters, digits, `-` and `_`, long (44 for a native deck or Doc, 33 for
    /// a converted .pptx).
    static func isFileID(_ id: String) -> Bool {
        id.count >= 20 && id.count <= 128 && id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_"
        }
    }

    /// The deck as one PDF (verified 2026-11-10: a 307 to googleusercontent.com, then
    /// `application/pdf` with a Content-Disposition filename).
    static func exportURL(deckID: String) -> URL {
        URL(string: "https://docs.google.com/presentation/d/\(deckID)/export/pdf")!
    }

    /// The deck's title from the export's Content-Disposition, without `.pdf` (and a converted
    /// deck's `.pptx`); "Google Slides" without one.
    static func title(contentDisposition: String?) -> String {
        let fallback = "Google Slides"
        guard var title = fileName(contentDisposition: contentDisposition) else { return fallback }
        for suffix in [".pdf", ".pptx", ".ppt"] where title.lowercased().hasSuffix(suffix) {
            title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        return title.isEmpty ? fallback : title
    }

    /// The file name in a Content-Disposition header (`filename*=UTF-8''…` first, else
    /// `filename="…"`), trimmed; nil without one.
    static func fileName(contentDisposition: String?) -> String? {
        guard let header = contentDisposition else { return nil }
        var name: String?
        for part in header.components(separatedBy: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            let lower = part.lowercased()
            if lower.hasPrefix("filename*=") {
                var value = String(part.dropFirst("filename*=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if let quote = value.range(of: "''") { value = String(value[quote.upperBound...]) }
                if let decoded = value.removingPercentEncoding, !decoded.isEmpty { name = decoded; break }
            } else if lower.hasPrefix("filename="), name == nil {
                name = String(part.dropFirst("filename=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return name?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the export answered: a file on disk (the caller removes it) and the final response
    /// (after redirects).
    struct Download: Sendable {
        var file: URL
        var status: Int
        /// Where the redirects ended: accounts.google.com means a sign-in page.
        var finalURL: URL?
        var contentType: String?
        var contentDisposition: String?
    }

    typealias Transport = @Sendable (URL) async throws -> Download

    /// URLSession's download into a temporary file.
    static let urlSession: Transport = { url in
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let (file, response) = try await URLSession.shared.download(for: request)
        let http = response as? HTTPURLResponse
        return Download(file: file, status: http?.statusCode ?? 0, finalURL: response.url,
                        contentType: http?.value(forHTTPHeaderField: "Content-Type"),
                        contentDisposition: http?.value(forHTTPHeaderField: "Content-Disposition"))
    }

    /// The export's PDF and its title, or the error the writer reads. Only a real PDF (200, not
    /// a sign-in page, starting with `%PDF`) is accepted, whatever the content type says.
    static func check(_ download: Download) throws -> String {
        if let host = download.finalURL?.host?.lowercased(), host.hasPrefix("accounts.") { throw AnnotateImportError.slidesNotShared }
        switch download.status {
        case 200: break
        case 401, 403, 404: throw AnnotateImportError.slidesNotShared
        default: throw AnnotateImportError.slidesFailed
        }
        guard isPDF(download.file) else { throw AnnotateImportError.slidesNotShared }
        return title(contentDisposition: download.contentDisposition)
    }

    static func isPDF(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data("%PDF".utf8)
    }
}
