import Foundation
import Darwin

/// Local-only reads. Evicted files are pending, never empty or missing.
enum MaterializedFile {
    private static let datalessFlag: UInt32 = 0x4000_0000 // SF_DATALESS (sys/stat.h)

    static func isDataless(flags: UInt32) -> Bool { flags & datalessFlag != 0 }

    static func isDataless(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && isDataless(flags: info.st_flags)
    }

    static func placeholderURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
    }

    static func requestDownload(_ url: URL) {
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
    }

    static func readIfMaterialized(
        _ url: URL,
        isDataless: (URL) -> Bool = MaterializedFile.isDataless,
        requestDownload: (URL) -> Void = MaterializedFile.requestDownload
    ) throws -> Data? {
        guard !isPending(url, isDataless: isDataless, requestDownload: requestDownload) else { return nil }
        return try Data(contentsOf: url)
    }

    /// Check before *entering* file coordination or handing a URL to an image/PDF decoder:
    /// those APIs may hydrate the file before the caller's read closure runs.
    static func isPending(
        _ url: URL,
        isDataless: (URL) -> Bool = MaterializedFile.isDataless,
        requestDownload: (URL) -> Void = MaterializedFile.requestDownload
    ) -> Bool {
        let fm = FileManager.default
        let pending = isDataless(url) || (!fm.fileExists(atPath: url.path)
            && fm.fileExists(atPath: placeholderURL(for: url).path))
        if pending { requestDownload(url) }
        return pending
    }

    static func requireMaterialized(_ url: URL) throws {
        if isPending(url) { throw SharedLibraryFileError.downloading }
    }

    /// Throwing adapter for read/modify/write callers: pending data must never become an
    /// empty document that can overwrite the remote version.
    static func read(_ url: URL) throws -> Data {
        guard let data = try readIfMaterialized(url) else { throw SharedLibraryFileError.downloading }
        return data
    }

    static func string(_ url: URL, encoding: String.Encoding = .utf8) throws -> String {
        guard let text = String(data: try read(url), encoding: encoding) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return text
    }
}
