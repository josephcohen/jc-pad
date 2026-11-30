import Foundation
import Observation

/// Margin comments the owner hid, by key only (a hash of the paragraph id and the comment's
/// text, never the text), beside the margins cache: `<Intelligence>/<library key>/margins-hidden.json`.
/// A hidden comment stays in the note's saved state (so no request is repeated); it is just
/// not shown. A different comment on the same paragraph shows again; Note Settings restores a note's.
@MainActor
@Observable
final class MarginNoteHides {
    nonisolated static let fileName = "margins-hidden.json"
    private(set) var keys: Set<String>
    @ObservationIgnored private let url: URL

    /// The file beside the margins directory.
    nonisolated static func url(besideMargins directory: URL) -> URL {
        directory.deletingLastPathComponent().appendingPathComponent(fileName)
    }

    init(url: URL) {
        self.url = url
        keys = Set((try? JSONDecoder().decode([String].self, from: MaterializedFile.read(url))) ?? [])
    }

    nonisolated static func key(paragraphID: String, text: String) -> String {
        GranolaLedger.hash(paragraphID + "\u{0}" + text)
    }

    func isHidden(_ comment: MarginComment) -> Bool { keys.contains(Self.key(paragraphID: comment.paragraphID, text: comment.text)) }

    /// `comments` without the hidden ones.
    func visible(_ comments: [MarginComment]) -> [MarginComment] { comments.filter { !isHidden($0) } }

    /// The hidden ones among `comments`.
    func hidden(in comments: [MarginComment]) -> [MarginComment] { comments.filter(isHidden) }

    /// Hides at once, then records the key (sorted keys, atomic). A failed write still hides it
    /// until the library is loaded again.
    func hide(paragraphID: String, text: String) throws {
        guard keys.insert(Self.key(paragraphID: paragraphID, text: text)).inserted else { return }
        try save()
    }

    /// Shows `comments` again.
    func unhide(_ comments: [MarginComment]) throws {
        let before = keys.count
        for comment in comments { keys.remove(Self.key(paragraphID: comment.paragraphID, text: comment.text)) }
        guard keys.count != before else { return }
        try save()
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(keys.sorted()).write(to: url, options: .atomic)
    }
}
