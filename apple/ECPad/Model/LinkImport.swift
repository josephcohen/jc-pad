import Foundation
import OSLog
import UniformTypeIdentifiers

private let linkLog = Logger(subsystem: "com.eddie.ecpad", category: "link-import")

/// The Mac's way in for build 134's link import (2026-11-12): File › Import from Link… and a
/// Google Docs or Notion link dragged from a browser onto the sidebar or the note list. Both use
/// Import to Annotate's model code (`importGoogleDoc`, `importNotionPage`): the same note, title
/// and closing link, at the library root (no folder) unless the link was dropped on a folder; the note then opens. A
/// Slides deck (a PDF for Mark Up) imports on iPhone and iPad only.
extension AppModel {
    /// A pasted or dropped link becomes a note in `group` and opens; returns its path. A Slides
    /// deck or any other link throws what the sheet says.
    /// `project`: the project the list showed when the sheet opened (`newNoteProject`), which the
    /// note joins.
    @discardableResult
    func importLink(_ link: String, into group: String = GroupID.inbox, project: String? = nil) async throws -> String {
        switch AnnotateImport.linkKind(link) {
        case .googleDoc: return try await importGoogleDoc(link: link, into: group, project: project)
        case .notion: return try await importNotionPage(link: link, into: group, project: project)
        case .googleSlides: throw AnnotateImportError.slidesOnMac
        case .unsupported: throw AnnotateImportError.unsupportedMacLink
        }
    }

    /// A link dropped on the sidebar or the note list. Any link EC Pad doesn't import is left
    /// alone, with nothing said (returns false). While it downloads the sidebar says so
    /// (`linkImportStatus`); a failure is reported like any failed background action
    /// (`report`), in the sheet's words. The same link dropped again while it downloads is
    /// ignored, so one drop makes one note.
    @discardableResult
    func importDroppedLink(_ link: String, into group: String = GroupID.inbox) async -> Bool {
        let kind = AnnotateImport.linkKind(link)
        guard kind != .unsupported else {
            linkLog.notice("Dropped link ignored: not a Google Doc or Notion page.")
            return false
        }
        guard isUsable else { return false }
        guard !linkImportsInFlight.contains(link) else { return true }
        linkImportsInFlight.insert(link)
        linkImportStatus = AnnotateImportSheet.Work(link: kind)?.progress
        defer {
            linkImportsInFlight.remove(link)
            if linkImportsInFlight.isEmpty { linkImportStatus = nil }
        }
        do {
            try await importLink(link, into: group)
            linkLog.notice("Dropped link imported (\(String(describing: kind), privacy: .public)).")
        } catch {
            let failure = AnnotateImportError.from(error)
            linkLog.error("Dropped link failed (\(String(describing: kind), privacy: .public)): \(String(describing: failure), privacy: .public).")
            report(failure, title: AppCopy.linkImportFailedTitle)
        }
        return true
    }

    /// Where a link dropped on the note list goes: the folder it shows, else the root; nil while it
    /// shows a project, whose list keeps its own drops.
    var listLinkDropGroup: String? {
        switch listContent {
        case .project: nil
        case .home: GroupID.inbox
        case .notes: scope.folderPath ?? GroupID.inbox
        }
    }
}

/// Reading a dropped link off a drag's item providers (only inside `performDrop`).
@MainActor
enum LinkDropProvider {
    /// What a link drop asks for: a browser's URL item, or plain text that may be one link.
    static let types: [UTType] = [.url, .plainText]

    /// The drop's one web link (`AnnotateImport.droppedLink`), from the first provider that has
    /// one; nil when no provider does.
    static func link(from providers: [NSItemProvider]) async -> String? {
        for provider in providers {
            if let url = await url(from: provider), let link = AnnotateImport.droppedLink(url: url, text: nil) { return link }
            if let text = await text(from: provider), let link = AnnotateImport.droppedLink(url: nil, text: text) { return link }
        }
        return nil
    }

    /// A browser puts the link's text on the drag as `public.url`; anything else that conforms
    /// (an `NSURL` object) is read as one. A file's URL comes back too and is refused by the caller.
    private static func url(from provider: NSItemProvider) async -> URL? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) else { return nil }
        let data: Data? = await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.url.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
        if let data, let string = String(data: data, encoding: .utf8),
           let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme != nil {
            return url
        }
        guard provider.canLoadObject(ofClass: NSURL.self) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                continuation.resume(returning: (object as? NSURL).map { $0 as URL })
            }
        }
    }

    private static func text(from provider: NSItemProvider) async -> String? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
              !provider.hasItemConformingToTypeIdentifier(UTType.ecPadNote.identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.plainText.identifier) { data, _ in
                continuation.resume(returning: data.flatMap { String(data: $0, encoding: .utf8) })
            }
        }
    }
}
