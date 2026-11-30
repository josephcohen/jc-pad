import Foundation
import PencilKit

/// Highlights in the app: the sidebar's row and page (`DetailPage.highlights`), opening a source,
/// removing one, and reading them from the annotator's saves.
extension AppModel {
    /// The sidebar's Highlights row: the page stands in for the note (Mac, iPad) or is pushed (iPhone).
    func openHighlights() {
        guard isUsable, !highlights.items.isEmpty else { return }
        flushSave()
        showDetailPage(.highlights)
    }

    /// Where a highlight came from: the note's title (its file name when it is gone) or the
    /// document's (a book's title).
    func highlightTitle(_ highlight: Highlight) -> String {
        if let path = highlight.notePath {
            if let sheet = snapshot.sheets.first(where: { $0.path == path }) ?? claudeCodeNote(path), !sheet.title.isEmpty { return sheet.title }
            return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        }
        return highlight.documentTitle ?? "Untitled PDF"
    }

    /// The note is in the library (not the Trash) or is a project's Claude Code note, or the
    /// imported PDF is still in the Markup inbox.
    func highlightSourceExists(_ highlight: Highlight) -> Bool {
        if highlight.isBook { return bookHighlightSourceExists(highlight) }
        if let path = highlight.notePath { return liveNote(path) != nil }
        return markup.packages.contains { $0.id == highlight.packageID }
    }

    /// A tap can open it: any note that exists, any book, or any PDF (on macOS and iOS).
    func canOpenHighlight(_ highlight: Highlight) -> Bool {
        if highlight.isBook { return isUsable && bookHighlightSourceExists(highlight) }
        #if os(macOS)
        if highlight.isDocument {
            guard isUsable, let package = markup.packages.first(where: { $0.id == highlight.packageID }) else { return false }
            if let source = package.sourceFile ?? package.savedPDF?.file, projectFileMetadata(source) != nil { return true }
            return MacMarkUpButton.isAvailable
        }
        #endif
        return isUsable && highlightSourceExists(highlight)
    }

    /// A note's highlight opens the note with the passage selected (its paragraph's start when
    /// the words changed, the top when the paragraph is gone too); a document's opens its PDF at
    /// that page/passage when it's a library file, else in the annotator.
    func openHighlight(_ highlight: Highlight) {
        guard isUsable else { return }
        if highlight.isBook { openBookHighlight(highlight); return }
        guard let path = highlight.notePath else {
            guard let package = markup.packages.first(where: { $0.id == highlight.packageID }) else { return }
            if let filePath = package.sourceFile ?? package.savedPDF?.file,
               openPDFFile(at: filePath, page: highlight.page, query: highlight.quote) {
                return
            }
            #if os(iOS)
            markup.selected = package
            #else
            if MacMarkUpButton.isAvailable { markup.selected = package }
            #endif
            return
        }
        guard let sheet = liveNote(path) else {
            errorTitle = "Note Not Found"
            errorMessage = "The note this passage came from was moved to the Trash or deleted."
            return
        }
        if ClaudeCodeNotes.isNotePath(path) { openNote(path) } else { reveal(sheet) }
        guard openSheet?.path == path else { return }
        if usesPhoneStack { phoneShowDetail() }
        let target = editor.noteHighlights[highlight.id].flatMap { $0.length > 0 ? $0 : nil }
            ?? Self.highlightRange(highlight, in: editor.text, path: path)
        editor.releaseTypewriter()
        editor.selection = target
        // A selection's highlight is drawn: scrolled into view, the caret at its start, so it shows.
        if highlight.isNoteSelection, target.length > 0 { editor.selection = NSRange(location: target.location, length: 0) }
        editor.focus()
    }

    /// Where a highlight is in the note now: its words (a selection's through its anchor), else its
    /// paragraph's start, else the top. Pure.
    static func highlightRange(_ highlight: Highlight, in text: String, path: String) -> NSRange {
        if highlight.anchor != nil, !highlight.isBook, let found = NoteHighlights.resolve(highlight, in: text) { return found }
        let source = text as NSString
        let found = source.range(of: highlight.quote, options: .literal)
        if found.location != NSNotFound { return found }
        // The PDF wraps lines with spaces; the note may break them differently.
        let words = highlight.quote.split(whereSeparator: \.isWhitespace).map {
            NSRegularExpression.escapedPattern(for: String($0))
        }
        if !words.isEmpty, let regex = try? NSRegularExpression(pattern: words.joined(separator: "\\s+")),
           let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: source.length)) {
            return match.range
        }
        if let id = highlight.paragraphID,
           let paragraph = MarginParagraphs.blocks(text, path: path).first(where: { $0.id == id }) {
            return NSRange(location: paragraph.range.location, length: 0)
        }
        return NSRange(location: 0, length: 0)
    }

    /// Remove Highlight (the Highlights page, the editor's menus). The last one gone while the
    /// page shows: back to Home.
    func removeHighlight(_ highlight: Highlight) {
        highlights.remove(highlight)
        if let bookID = highlight.bookID { books.removeHighlight(id: highlight.id, bookID: bookID) }
        pushNoteHighlights()
        leaveHighlightsIfEmpty()
    }

    func leaveHighlightsIfEmpty() {
        guard highlights.items.isEmpty, detailPage == .highlights else { return }
        showHome()
        if usesPhoneStack { phonePath = [] }
    }

    // MARK: A selection's highlight in the open note (2026-11-12, `NoteHighlights`)

    /// What Highlight does with the editor's selection now.
    enum SelectionHighlightAction: Equatable {
        case none, highlight
        /// The selection or caret is in this highlight: Remove Highlight.
        case remove(String)

        var removes: String? { if case .remove(let id) = self { id } else { nil } }
    }

    /// Highlight for a selection in the open note (any note, a project's Claude Code note too; a
    /// caret in a table or on a picture: that whole block), Remove Highlight inside one; nothing in
    /// Mark Up, in a page over the note, in the Trash, in a note still downloading, in a highlights
    /// note or on a project's Highlights page (its passages are already highlights: not offered).
    var selectionHighlightAction: SelectionHighlightAction {
        guard let sheet = selectionTarget, !sheet.isTrashed, editor.isEditable, !isHighlightsDocument(sheet.path) else { return .none }
        if let id = editor.noteHighlight(for: editor.selection) { return .remove(id) }
        return selectionHoldsContent ? .highlight : .none
    }

    /// The open note when its selection can be acted on (Highlight, Add to…): nil in Mark Up,
    /// under a page over the note (a detail page, the project, a preview, Read All) or while the
    /// note is still downloading.
    var selectionTarget: OpenSheet? {
        guard isUsable, let sheet = openSheet, !isOpenSheetDownloading, !isMarkingUp, detailPage == nil, showsProject == nil,
              projectPreview == nil, projectReadAllFolder == nil else { return nil }
        return sheet
    }

    /// The selection holds more than blanks, or the caret is in a table or on a picture (that
    /// whole block).
    var selectionHoldsContent: Bool {
        let selection = editor.selection
        return selection.length > 0 ? NoteHighlights.trimmed(selection, in: editor.storage.nsString) != nil : editor.caretInBlock
    }

    /// A note made of highlights: a Highlights-folder note or a project's Highlights page (its
    /// passages are already highlights, so Highlight and Add to its Highlights are not offered).
    func isHighlightsDocument(_ path: String) -> Bool {
        isHighlightNote(path) || ProjectHighlightsPage.isPagePath(path)
    }

    /// The menu bar's copy of `selectionHighlightAction`, set only when it changes.
    func refreshMenuHighlightAction() {
        #if os(macOS)
        let now = selectionHighlightAction
        if menuHighlightAction != now { menuHighlightAction = now }
        #endif
    }

    /// Edit › Highlight (⇧⌘H): Highlight, or Remove Highlight inside one.
    func toggleSelectionHighlight() {
        switch selectionHighlightAction {
        case .highlight: highlightSelection()
        case .remove: removeSelectionHighlight()
        case .none: break
        }
    }

    /// The selection becomes highlights in the store (never in the note's text): one per piece
    /// (prose, table rows, a picture: `SelectionPieces`), each joined with the note's highlights it
    /// overlaps or touches; they show at once, the caret after the last.
    func highlightSelection() {
        guard selectionHighlightAction == .highlight, let path = openSheet?.path else { return }
        var ranges = editor.noteHighlights
        let mine = highlights.items.filter { $0.isNoteSelection && $0.notePath == path }
        let existing = mine.compactMap { highlight in ranges[highlight.id].map { (highlight: highlight, range: $0) } }
        let markings = NoteHighlights.mark(editor.selection, in: editor.text, path: path, existing: existing,
                                           packageID: mine.first?.packageID ?? NoteHighlights.newPackageID(), now: Date())
        guard let last = markings.last else { return }
        for marking in markings {
            highlights.add(marking.highlight, joining: marking.joined)
            for joined in marking.joined { ranges[joined.id] = nil }
            ranges[marking.highlight.id] = marking.range
        }
        editor.setNoteHighlights(ranges)
        editor.selection = NSRange(location: NSMaxRange(last.range), length: 0)
    }

    /// Remove Highlight on the one the selection or caret is in (it never comes back).
    func removeSelectionHighlight() {
        guard let id = selectionHighlightAction.removes, let path = openSheet?.path,
              let highlight = highlights.items.first(where: { $0.id == id && $0.isNoteSelection && $0.notePath == path }) else { return }
        removeHighlight(highlight)
    }

    /// The open note's selection highlights to the editor: each where the editor kept it through
    /// typing, else where its anchor finds its words now (an orphan is not drawn).
    func pushNoteHighlights() {
        guard let path = openSheet?.path, !isOpenSheetDownloading else { editor.setNoteHighlights([:]); return }
        let drawn = editor.noteHighlights
        var ranges: [String: NSRange] = [:]
        var text: String?
        for highlight in highlights.items where highlight.isNoteSelection && highlight.notePath == path {
            if let range = drawn[highlight.id], range.length > 0 { ranges[highlight.id] = range; continue }
            if text == nil { text = editor.text }
            if let text, let range = NoteHighlights.resolve(highlight, in: text) { ranges[highlight.id] = range }
        }
        editor.setNoteHighlights(ranges)
        refreshMenuHighlightAction()
    }

    /// The open note was saved as `text`: highlights whose words were edited take the new words
    /// (quote, anchor, paragraph); one whose words are all gone stays as it was.
    func noteHighlightsSaved(path: String, text: String) {
        guard openSheet?.path == path, editor.markedRange == nil else { return }
        let drawn = editor.noteHighlights
        guard !drawn.isEmpty else { return }
        let mine = highlights.items.filter { $0.isNoteSelection && $0.notePath == path }
            .compactMap { highlight in drawn[highlight.id].map { (highlight: highlight, range: $0) } }
        highlights.update(NoteHighlights.reanchored(mine, in: text, path: path))
    }

    /// A selection's highlight whose words are no longer in its note: kept (never deleted), not
    /// drawn, marked on the Highlights pages, where Remove Highlight takes it away.
    func isOrphanedHighlight(_ highlight: Highlight) -> Bool {
        isOrphanedHighlight(highlight, sheets: nil)
    }

    func isOrphanedHighlight(_ highlight: Highlight, sheets: [String: SheetMeta]?) -> Bool {
        guard highlight.isNoteSelection, let path = highlight.notePath,
              let sheet = sheets?[path] ?? liveNote(path), sheet.contentAvailable else { return false }
        return highlights.isOrphan(highlight, in: sheet.content, stamp: sheet.mtime)
    }

    /// The annotator saved `package`'s ink (`drawings` by page, in Pencil page space): its
    /// highlighter strokes become highlights, read off the main actor.
    func captureHighlights(_ package: MarkupPackage, drawings: [Int: PKDrawing]) {
        guard let pdf = markup.pdfURL(package) else { return }
        let strokes = drawings.mapValues(HighlightStroke.markers(in:))
        highlights.capture(package, strokes: strokes, pdf: pdf)
    }
}
