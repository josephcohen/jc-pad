import Foundation

/// The open note's Apple Pencil handwriting in the editor (2026-11-13, `HandwritingLayer`): the
/// app hands the note's ink here once its file is read; the layer keeps it on its words.
extension EditorController {
    /// Shows `ink` as the open note's handwriting (nil: none, while its file is read or when it
    /// can't be). `editable`: the Pencil writes on it (iPhone/iPad, a note not in the Trash).
    func setHandwriting(_ ink: HandwritingInk?, editable: Bool) {
        guard let ink else {
            guard let layer = handwriting else { return }
            layer.detach()
            handwriting = nil
            #if os(iOS)
            onHandwritingToolsShown?(false)
            onHandwritingPickerCoversTop?(false)
            #endif
            return
        }
        if let layer = handwriting {
            layer.editable = editable
            layer.replace(ink)
            return
        }
        let layer = HandwritingLayer(controller: self, ink: ink, editable: editable)
        layer.onChange = { [weak self] in self?.onHandwritingChange?() }
        #if os(iOS)
        layer.onToolsShown = { [weak self] in self?.onHandwritingToolsShown?($0) }
        layer.onPickerCoversTop = { [weak self] in self?.onHandwritingPickerCoversTop?($0) }
        // Read while marking up: Mark Up keeps the Pencil until it ends.
        if markupOverlay != nil { layer.suspend() }
        handwriting = layer
        if let tv = textView as? EditorTextView { layer.follow(tv) }
        #else
        handwriting = layer
        if let tv = textView { layer.follow(tv) }
        #endif
    }
}
