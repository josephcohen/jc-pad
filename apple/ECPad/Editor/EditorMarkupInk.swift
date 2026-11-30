import Foundation

/// What a note's markup ink in the editor was made from: the markup package and what it stored.
/// The app makes the shown ink again only when this changes, so a list reload that changes
/// nothing leaves the ink where typing has moved it.
struct MarkupInkSource: Equatable {
    var id: String
    var overlay: MarkupOverlay
    var paragraphs: [MarkupParagraph]
}

/// A note's markup outside Mark Up (2026-11-17; Eddie, on the iPhone Duo with build 159: “when i
/// press done the markups disappear and only show up when i go back into mark up mode”): its ink
/// drawn read-only over the note, where Mark Up draws it, by a second `HandwritingLayer` that
/// never takes the Pencil or a touch. It follows the text like handwriting (edits, width, insets,
/// text size, the Duo folding) and is hidden while Mark Up's own canvas shows the same ink.
extension EditorController {
    /// Shows `ink` as the note's markup (nil: none).
    func setMarkupInk(_ ink: HandwritingInk?, source: MarkupInkSource?) {
        markupInkSource = ink == nil ? nil : source
        guard let ink, !ink.isEmpty else {
            guard let layer = markupInk else { return }
            layer.detach()
            markupInk = nil
            return
        }
        if let layer = markupInk {
            layer.replace(ink)
            return
        }
        let layer = HandwritingLayer(controller: self, ink: ink, editable: false, identifier: "markup-ink")
        #if os(iOS)
        // Made while marking up: Mark Up's canvas shows this ink until the mode ends.
        if markupOverlay != nil { layer.isShown = false }
        markupInk = layer
        if let tv = textView as? EditorTextView { layer.follow(tv) }
        #else
        markupInk = layer
        if let tv = textView { layer.follow(tv) }
        #endif
    }
}
