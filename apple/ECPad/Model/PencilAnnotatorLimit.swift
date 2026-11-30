import Foundation

/// The Pencil annotator (documents before iOS 27, and every note copy) draws all of a document's
/// pages when it opens, so it keeps the page limit Mark Up used to have everywhere: a longer
/// document is not opened there, and says why (2026-11-24). The markup bar (iOS 27, macOS 27)
/// draws pages as they are shown and has no limit. Pure.
enum PencilAnnotatorLimit {
    /// The most pages the Pencil annotator opens: each is drawn at 1600 px up front.
    static let maxDocumentPages = 150
    static let tooLongMessage = "Marking up a PDF longer than \(maxDocumentPages) pages needs iOS 27."

    /// Why the Pencil annotator won't open this, or nil when it opens it. A note's copy is never
    /// refused (it is the note's own few pages).
    static func refusal(isDocument: Bool, pageCount: Int) -> String? {
        isDocument && pageCount > maxDocumentPages ? tooLongMessage : nil
    }
}
