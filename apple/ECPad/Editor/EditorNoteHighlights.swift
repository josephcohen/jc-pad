import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A note's selection highlights in the editor (2026-11-12, `NoteHighlights`): the app hands the
/// open note's highlights here by id with where their words are; the storage keeps each on its
/// words through typing (`MarkdownTextStorage.noteHighlights`) and the layout manager draws them
/// behind the glyphs. Nothing here writes to the text, its attributes or its layout.
extension EditorController {
    /// The open note's highlights by id, where their words are now.
    var noteHighlights: [String: NSRange] { storage.noteHighlights }

    /// Draw `ranges` (by highlight id); the passages that appear, move or go are redrawn. Never
    /// called while the storage is editing (the 2026-10-05 lesson: no layout-manager calls in
    /// `processEditing`).
    func setNoteHighlights(_ ranges: [String: NSRange]) {
        let old = storage.noteHighlights
        guard ranges != old else { return }
        storage.noteHighlights = ranges
        let whole = NSRange(location: 0, length: storage.length)
        let changed = Set(old.keys).union(ranges.keys).flatMap { id -> [NSRange] in
            old[id] == ranges[id] ? [] : [old[id], ranges[id]].compactMap { $0 }
        }
        for manager in storage.layoutManagers {
            for range in changed {
                let clipped = NSIntersectionRange(range, whole)
                if clipped.length > 0 { manager.invalidateDisplay(forCharacterRange: clipped) }
            }
        }
        for range in changed { redrawTables(in: range) }
    }

    /// The tables `range` touches are drawn again across their whole grid (a selection or a
    /// highlight on them is painted past the text column, which the layout manager's own
    /// invalidation does not reach on the Mac).
    func redrawTables(in range: NSRange) {
        guard let manager = markdownLayout, let view = textView else { return }
        for table in manager.wholeTables(in: NSRange(location: range.location, length: max(range.length, 1))) {
            manager.invalidateDisplay(forCharacterRange: table)
            #if os(macOS)
            guard let block = storage.attribute(.mdTable, at: table.location, effectiveRange: nil) as? TableBlock,
                  let rect = manager.tableRect(for: table, block: block) else { continue }
            view.setNeedsDisplay(rect.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y).insetBy(dx: -2, dy: -2))
            #else
            _ = view
            #endif
        }
    }

    /// The highlight the selection is in (`NoteHighlights.containing`), if any.
    func noteHighlight(for selection: NSRange) -> String? {
        NoteHighlights.containing(selection, ranges: storage.noteHighlights, text: storage.nsString)
    }
}

extension EditorController {
    /// The caret is in a table or on a picture (Highlight takes that whole block; 2026-11-12).
    var caretInBlock: Bool {
        let caret = selection
        guard caret.length == 0 else { return false }
        return markdownLayout?.tableRange(at: caret.location) != nil || markdownLayout?.imageRange(at: caret.location) != nil
            || (caret.location > 0 && (markdownLayout?.tableRange(at: caret.location - 1) != nil
                                       || markdownLayout?.imageRange(at: caret.location - 1) != nil))
    }
}

// MARK: Copy and paste of tables and pictures (2026-11-12)

extension EditorController {
    /// The pasteboard type that carries the copied note's folder (a file path).
    static let sourceFolderType = "com.eddie.ecpad.source-folder"

    /// What Copy puts on the pasteboard for the selection: whole Markdown blocks when it touches a
    /// table or a picture (`SelectionPieces`); nil for prose alone (the text view copies it).
    func copiedMarkdown() -> String? {
        let selection = self.selection
        guard selection.length > 0 else { return nil }
        let text = self.text
        let pieces = SelectionPieces.pieces(selection, in: text)
        guard pieces.contains(where: { $0.kind != .prose }) else { return nil }
        let markdown = SelectionPieces.markdown(pieces, in: text)
        return markdown.isEmpty ? nil : markdown
    }

    /// Text pasted from another note: its pictures' paths rewritten to resolve from this note's
    /// folder; nil when there is nothing to rewrite (the paste goes on as before).
    func pastedMarkdown(_ text: String, from folder: String?) -> String? {
        guard let folder, let here = imageFolder?.path, folder != here, NoteImages.mayContainImage(text) else { return nil }
        var lines = text.components(separatedBy: "\n")
        var changed = false
        for (index, line) in lines.enumerated() {
            guard let image = NoteImages.parse(line), !image.source.contains("://"), !image.source.hasPrefix("/") else { continue }
            let absolute = URL(fileURLWithPath: folder).appendingPathComponent(image.source.removingPercentEncoding ?? image.source).standardizedFileURL.path
            lines[index] = "![\(image.alt)](\(GranolaSync.relativeLink(fromFolder: here, to: absolute)))"
            changed = true
        }
        return changed ? lines.joined(separator: "\n") : nil
    }
}

extension EditorController {
    /// What a block's own menu (a table's) acts on: the selection when it takes in the block
    /// (prose around it included), else the whole block (a caret at its start).
    func selectionForBlockMenu(_ block: NSRange) -> NSRange {
        let current = selection
        return NSIntersectionRange(current, block).length > 0 || (current.length > 0 && NSLocationInRange(block.location, current))
            ? current : NSRange(location: block.location, length: 0)
    }
}
