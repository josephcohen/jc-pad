import Foundation

/// Small synced state files in `<library>/.ecpad/`. Reads never coordinate or block a scan;
/// writes coordinate with File Provider and replace atomically.
enum SharedLibraryFile {
    enum ReadResult {
        case available(Data)
        case downloading
        case missing
    }

    static func placeholderURL(for url: URL) -> URL {
        MaterializedFile.placeholderURL(for: url)
    }

    static func read(
        _ url: URL,
        isDataless: (URL) -> Bool = MaterializedFile.isDataless,
        requestDownload: (URL) -> Void = MaterializedFile.requestDownload
    ) -> ReadResult {
        do {
            guard let data = try MaterializedFile.readIfMaterialized(url, isDataless: isDataless,
                                                                   requestDownload: requestDownload) else { return .downloading }
            return .available(data)
        } catch { return .missing }
    }

    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do { try data.write(to: target, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
    }

    /// Removes a merged iCloud copy of a state file; a failure leaves it for the next scan.
    static func remove(_ url: URL) {
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { target in
            try? FileManager.default.removeItem(at: target)
        }
    }
}

enum SharedLibraryFileError: LocalizedError {
    case downloading

    var errorDescription: String? { "The shared library setting is still downloading from iCloud." }
}
