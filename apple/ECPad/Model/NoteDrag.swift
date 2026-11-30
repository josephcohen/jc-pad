import CoreTransferable
import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// An EC Pad note drag carries its library-relative path.
    static let ecPadNote = UTType(exportedAs: "com.eddie.ecpad.note")
}

/// The app-private representation moves a note to a folder or lists it in a project. Its plain-text
/// fallback is the library-relative path, so AppKit can still identify the note if a drag crosses a
/// pasteboard without the typed representation. `project`: the project whose list it was dragged
/// from (a drop on another project moves it there).
struct NoteDragItem: Codable, Equatable, Hashable, Sendable, Transferable {
    let path: String
    let title: String
    var project: String? = nil

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .ecPadNote)
        ProxyRepresentation(exporting: \.path)
    }

    /// The one provider vended by every note row. Registering the private type explicitly keeps
    /// AppKit `DropDelegate` targets and SwiftUI drag sources on the same representation.
    func itemProvider() -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = title
        let data = try? JSONEncoder().encode(self)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.ecPadNote.identifier, visibility: .all) { completion in
            completion(data, data == nil ? CocoaError(.coderInvalidValue) : nil)
            return nil
        }
        provider.registerDataRepresentation(forTypeIdentifier: UTType.plainText.identifier, visibility: .all) { completion in
            completion(Data(path.utf8), nil)
            return nil
        }
        return provider
    }

    /// Decodes every EC Pad note provider in provider order. Invalid or unrelated providers are
    /// ignored so a multi-selection can still add its remaining notes.
    @MainActor
    static func load(from providers: [NSItemProvider]) async -> [NoteDragItem] {
        await withTaskGroup(of: (Int, NoteDragItem?).self) { group in
            for (index, provider) in providers.enumerated()
                where provider.hasItemConformingToTypeIdentifier(UTType.ecPadNote.identifier) {
                group.addTask { (index, await load(from: provider)) }
            }
            var loaded: [(Int, NoteDragItem)] = []
            for await (index, item) in group {
                if let item { loaded.append((index, item)) }
            }
            return loaded.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    @MainActor
    private static func load(from provider: NSItemProvider) async -> NoteDragItem? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.ecPadNote.identifier) { data, _ in
                continuation.resume(returning: data.flatMap { try? JSONDecoder().decode(NoteDragItem.self, from: $0) })
            }
        }
    }
}

/// Shared provider/decoder entry points for note and folder drops.
@MainActor
enum NoteDropProvider {
    static func items(from providers: [NSItemProvider]) async -> [NoteDragItem] {
        await NoteDragItem.load(from: providers)
    }

    struct Payload {
        var notes: [NoteDragItem] = []
        var externalFiles: [URL] = []
    }

    /// Resolve a real drag in representation priority order. Only live library notes become note
    /// items; only `public.file-url` values outside the library become project file imports.
    static func decode(_ providers: [NSItemProvider], model: AppModel) async -> Payload {
        let sheets = Dictionary(uniqueKeysWithValues: model.snapshot.sheets.map { ($0.path, $0) })
        let library = model.libraryURL?.resolvingSymlinksInPath().standardizedFileURL
        return await withTaskGroup(of: (Int, Payload).self) { group in
            for (index, provider) in providers.enumerated() {
                group.addTask {
                    (index, await resolve(provider, sheets: sheets, library: library))
                }
            }
            var ordered: [(Int, Payload)] = []
            for await result in group { ordered.append(result) }
            return ordered.sorted { $0.0 < $1.0 }.reduce(into: Payload()) { result, entry in
                result.notes += entry.1.notes
                result.externalFiles += entry.1.externalFiles
            }
        }
    }

    private static func resolve(_ provider: NSItemProvider, sheets: [String: SheetMeta], library: URL?) async -> Payload {
        if provider.hasItemConformingToTypeIdentifier(UTType.ecPadNote.identifier),
           let item = await NoteDragItem.load(from: [provider]).first {
            return Payload(notes: [item])
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let imported = (await ProjectFileImport.load([provider])).files.first {
            let url = imported.url
            if let library, let path = relativePath(of: url, in: library), let sheet = sheets[path] {
                return Payload(notes: [NoteDragItem(path: path, title: sheet.title)])
            }
            return Payload(externalFiles: [url])
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
           let text = await text(from: provider), let paths = notePaths(in: text, sheets: sheets) {
            return Payload(notes: paths.compactMap { path in
                sheets[path].map { NoteDragItem(path: path, title: $0.title) }
            })
        }
        return Payload()
    }

    private static func relativePath(of url: URL, in library: URL) -> String? {
        let file = url.resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(library.path + "/") else { return nil }
        return String(file.path.dropFirst(library.path.count + 1))
    }

    private static func notePaths(in text: String, sheets: [String: SheetMeta]) -> [String]? {
        let paths = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var path = String(line)
            if path.last == "\r" { path.removeLast() }
            return path
        }
        guard !paths.isEmpty, paths.allSatisfy({ !$0.isEmpty && sheets[$0] != nil }) else { return nil }
        return paths
    }

    private static func text(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.plainText.identifier) { data, _ in
                continuation.resume(returning: data.flatMap { String(data: $0, encoding: .utf8) })
            }
        }
    }

}


/// What dropping a note on a project does: lists it there, or moves it from the project it was
/// dragged from (Option held keeps it in both: `add`).
enum ProjectDrop: Equatable, Sendable {
    case add
    case move(from: String)
}
