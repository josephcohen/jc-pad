import Foundation
import UniformTypeIdentifiers

/// A file supplied by paste or another `NSItemProvider`. Data-only PDFs get a short-lived file so
/// every entry reaches the same project copy pipeline as a Finder drop or system file importer.
struct ProjectImportedFile: Equatable {
    let url: URL
    let removeAfterCopy: Bool
}

struct ProjectFileImportFailure: Equatable, Sendable {
    let message: String
}

struct ProjectFileImportBatch: Equatable {
    var files: [ProjectImportedFile] = []
    var failures: [ProjectFileImportFailure] = []
}

enum ProjectFileImport {
    private static let maximumBytes = 200 * 1_024 * 1_024

    /// Loads file URLs, data-only PDFs, and promised file representations. Provider-owned file
    /// representation URLs are copied during the callback because they may disappear afterward.
    static func load(_ providers: [NSItemProvider]) async -> ProjectFileImportBatch {
        var batch = ProjectFileImportBatch()
        for provider in providers {
            do {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    batch.files.append(ProjectImportedFile(url: try await fileURL(provider), removeAfterCopy: false))
                } else if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier),
                          let data = try? await data(provider, type: .pdf) {
                    batch.files.append(ProjectImportedFile(url: try temporaryPDF(data), removeAfterCopy: true))
                } else if let identifier = provider.registeredTypeIdentifiers.first(where: {
                    UTType($0)?.conforms(to: .item) == true
                }) {
                    batch.files.append(try await fileRepresentation(provider, identifier: identifier))
                } else {
                    throw ProjectFileCopyError.unreadable(provider.suggestedName ?? "dropped file")
                }
            } catch {
                let name = provider.suggestedName ?? "dropped file"
                let message = (error as? ProjectFileCopyError)?.errorDescription ?? "Couldn't read \(name)"
                batch.failures.append(ProjectFileImportFailure(message: message))
            }
        }
        return batch
    }

    static func cleanUp(_ files: [ProjectImportedFile]) {
        for file in files where file.removeAfterCopy {
            try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
        }
    }

    private static func fileURL(_ provider: NSItemProvider) async throws -> URL {
        let name = provider.suggestedName ?? "dropped file"
        if let object: URL = await withCheckedContinuation({ continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url)
            }
        }) { return object }
        let representation = try await data(provider, type: .fileURL)
        if let value = try? PropertyListSerialization.propertyList(from: representation, format: nil) as? String,
           let url = URL(string: value), url.isFileURL { return url }
        if let value = String(data: representation, encoding: .utf8),
           let url = URL(string: value), url.isFileURL { return url }
        throw ProjectFileCopyError.unreadable(name)
    }

    private static func data(_ provider: NSItemProvider, type: UTType) async throws -> Data {
        let name = provider.suggestedName ?? "dropped file"
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? ProjectFileCopyError.unreadable(name)) }
            }
        }
    }

    private static func temporaryPDF(_ data: Data) throws -> URL {
        guard data.count <= maximumBytes else { throw ProjectFileCopyError.tooLarge("Pasted PDF.pdf") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ec-pad-paste-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("Pasted PDF.pdf")
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func fileRepresentation(_ provider: NSItemProvider, identifier: String) async throws -> ProjectImportedFile {
        let suggestedName = provider.suggestedName
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: identifier) { source, error in
                guard let source else {
                    continuation.resume(throwing: error ?? ProjectFileCopyError.unreadable(suggestedName ?? "dropped file"))
                    return
                }
                do {
                    continuation.resume(returning: try captureFileRepresentation(source, suggestedName: suggestedName))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// `loadFileRepresentation` owns its URL only for the callback. Copy it before returning so
    /// delayed project work never reads a provider URL that has already been reclaimed.
    static func captureFileRepresentation(_ source: URL, suggestedName: String?) throws -> ProjectImportedFile {
        let proposed = suggestedName ?? source.lastPathComponent
        let name = (proposed as NSString).lastPathComponent.isEmpty ? "Dropped File" : (proposed as NSString).lastPathComponent
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw ProjectFileCopyError.unreadable(name)
        }
        let values = try source.resourceValues(forKeys: [.fileSizeKey])
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        guard let size = values.fileSize ?? (attributes?[.size] as? NSNumber)?.intValue else {
            throw ProjectFileCopyError.unreadable(name)
        }
        guard size <= maximumBytes else { throw ProjectFileCopyError.tooLarge(name) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ec-pad-provider-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(at: source, to: destination)
        return ProjectImportedFile(url: destination, removeAfterCopy: true)
    }
}
