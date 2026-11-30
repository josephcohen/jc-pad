import Foundation

/// Add to… (2026-11-12; Eddie: "i should be able to highlight the whole chart and move it to a
/// highlights doc or another doc that i am working on", then "it shows up on a new note in like a
/// block box to show that it is a copy from another document"): a copy of the selection appended
/// to a document he picks, or a new note, as one excerpt box (`ExcerptBox`, whose `make` is the
/// format: the pieces as Markdown, paragraphs as written, a table's header and rows, a picture with
/// its path rewritten for the destination, then the source line `From [Source · ¶N · date](link)`
/// last). From inside a box it copies that box's content with its own source line (never a box
/// in a box). Through the note path: one undo step when the destination is open, else one
/// coordinated write with history; never a rewrite of the destination, never a change to the
/// source. Adding to the project's Highlights page is Highlight.
struct AddToRequest: Identifiable, Equatable {
    let id = UUID()
    /// The note the selection is in, its text then and the selection.
    var source: String
    var text: String
    var selection: NSRange
    var destinations: [AddToDestination]
}

/// One place Add to… offers, in the picker's order.
struct AddToDestination: Identifiable, Equatable {
    enum Kind: Equatable { case highlights, myDoc, beside, last, newNote }
    var kind: Kind
    var title: String
    var subtitle: String
    /// The document (nil for a project's Highlights page, which Highlight fills).
    var path: String?
    var id: String { title + "\u{1}" + (path ?? "") }
}

extension AppModel {
    static let addToLastKey = "ecpad.addTo.last"

    /// A selection (or a caret in a table or on a picture) in the open note to copy somewhere.
    var canAddSelection: Bool {
        selectionTarget != nil && editor.textView != nil && selectionHoldsContent
    }

    /// The picker's places for the open note, in this order where they apply: the Highlights page
    /// of the project the note belongs to (the list's project first), that project's My Doc, the
    /// note open beside, the last document added to, a new note; the note picker is the last choice (the sheet).
    func addToDestinations(for source: String) -> [AddToDestination] {
        var out: [AddToDestination] = []
        if let project = addToProject(for: source) {
            if !isHighlightsDocument(source) {
                out.append(AddToDestination(kind: .highlights, title: "Highlights", subtitle: project.name, path: nil))
            }
            if let myDoc = projectMyDoc(project.folder)?.path, myDoc != source {
                out.append(AddToDestination(kind: .myDoc, title: "My Doc", subtitle: project.name, path: myDoc))
            }
        }
        if let beside = besidePath, beside != source, !out.contains(where: { $0.path == beside }) {
            out.append(AddToDestination(kind: .beside, title: addToTitle(beside), subtitle: "Open beside", path: beside))
        }
        if let last = UserDefaults.standard.string(forKey: Self.addToLastKey), last != source,
           scannedNote(last) != nil, !out.contains(where: { $0.path == last }) {
            out.append(AddToDestination(kind: .last, title: addToTitle(last), subtitle: "Last added to", path: last))
        }
        let project = addToProject(for: source)
        out.append(AddToDestination(kind: .newNote, title: "New Note", subtitle: project.map { "In \($0.name)" } ?? "Not in a project", path: nil))
        return out
    }

    /// The project a source belongs to for Add to… (the list's project first): its Highlights
    /// page, its My Doc, where a new note is listed.
    func addToProject(for source: String) -> Project? {
        var listed = projects(containing: source) + snapshot.projects.filter { $0.claudeNotePaths.contains(source) }
        if case .project(let folder) = listContent, let index = listed.firstIndex(where: { $0.folder == folder }) {
            listed.insert(listed.remove(at: index), at: 0)
        }
        return listed.first
    }

    private func addToTitle(_ path: String) -> String {
        if let title = scannedNote(path)?.title, !title.isEmpty { return title }
        return ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// Add to…: the picker, for the selection as it is now.
    func beginAddTo() {
        guard canAddSelection, let path = openSheet?.path else { return }
        flushSave()
        addToRequest = AddToRequest(source: path, text: editor.text, selection: editor.selection, destinations: addToDestinations(for: path))
    }

    /// What Add to… appends to the document at `destination`: one excerpt box (`ExcerptBox.make`)
    /// with the pieces as Markdown (pictures' paths rewritten to resolve from it), then `From [Title ·
    /// ¶3 · date](link)` back to the passage (the Highlights page's link form). A selection inside
    /// a box gives that box's content, without its markers, with its own source line, the link
    /// rewritten for the destination: never a box in a box. Pure.
    static func addition(source: String, sourceTitle: String, text: String, selection: NSRange, destination: String,
                         date: Date, dateStyle: (Date) -> String = BookNoteExport.defaultDate) -> String? {
        let ns = text as NSString
        let pieces = SelectionPieces.pieces(selection, in: text)
        guard let first = pieces.first else { return nil }
        if let box = ExcerptBox.range(containing: first.range.location, in: ns),
           let header = ExcerptBox.source(ns.substring(with: box)) {
            let start = max(box.location, min(selection.location, first.range.location))
            let end = min(NSMaxRange(box), max(NSMaxRange(selection), NSMaxRange(pieces.last?.range ?? first.range)))
            let lines = ExcerptBox.unquoted(ns.substring(with: NSRange(location: start, length: max(0, end - start))))
                .components(separatedBy: "\n").filter { !ExcerptBox.isHeader("> " + $0) && !ExcerptBox.isSourceLine("> " + $0) }
                .map { line -> String in
                    guard let picture = NoteImages.parse(line) else { return line }
                    return SelectionPieces.markdown(picture: picture, destination: { PictureLinks.rewrite($0, from: source, to: destination) })
                }
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return ExcerptBox.make(label: header.label, link: rewriteLink(header.link, from: source, to: destination), body: body)
        }
        let body = pieces.map {
            SelectionPieces.markdown($0, in: text, destination: { PictureLinks.rewrite($0, from: source, to: destination) }, quotesParts: false)
        }.joined(separator: "\n\n")
        let paragraph = NoteHighlights.paragraph(at: first.range.location, in: text, path: source)?.label
        let label = ([sourceTitle, paragraph].compactMap { $0 }.filter { !$0.isEmpty } + [dateStyle(date)]).joined(separator: " · ")
        let words = TextFragment.words(ns.substring(with: first.range))
        return ExcerptBox.make(label: label, link: ProjectHighlightsPage.link(to: source, from: destination, words: words), body: body)
    }

    /// A relative link written in the note at `from`, as the note at `to` must write it (its text
    /// fragment kept). Web addresses stay. Pure.
    static func rewriteLink(_ link: String, from: String, to: String) -> String {
        var value = link
        if value.hasPrefix("<"), value.hasSuffix(">") { value = String(value.dropFirst().dropLast()) }
        let hash = value.firstIndex(of: "#")
        let path = String(value[..<(hash ?? value.endIndex)]), fragment = hash.map { String(value[$0...]) } ?? ""
        guard let target = NoteLinks.resolve(path.removingPercentEncoding ?? path, from: from) else { return link }
        let destination = ProjectFile.destination(for: target, from: to)
        if destination.hasPrefix("<"), destination.hasSuffix(">") { return String(destination.dropLast()) + fragment + ">" }
        return fragment.contains(" ") ? "<" + destination + fragment + ">" : destination + fragment
    }

    /// Appends the request's selection to `path` (or highlights it, for a Highlights page).
    func addSelection(_ request: AddToRequest, to destination: AddToDestination) {
        addToRequest = nil
        if destination.kind == .highlights {
            guard openSheet?.path == request.source else { return }
            editor.selection = request.selection
            highlightSelection()
            return
        }
        if destination.kind == .newNote { addSelectionToNewNote(request); return }
        guard let path = destination.path else { return }
        addSelection(request, toNote: path)
    }

    /// Any note from the note picker, or a place from the list.
    func addSelection(_ request: AddToRequest, toNote path: String) {
        addToRequest = nil
        guard path != request.source,
              let addition = Self.addition(source: request.source, sourceTitle: addToTitle(request.source), text: request.text,
                                           selection: request.selection, destination: path, date: Date()) else { return }
        func edits(_ text: String) -> [(range: NSRange, replacement: String)] {
            let lead = text.isEmpty || text.hasSuffix("\n\n") ? "" : text.hasSuffix("\n") ? "\n" : "\n\n"
            return [(range: NSRange(location: (text as NSString).length, length: 0), replacement: lead + addition)]
        }
        do {
            if path == besidePath {
                // The note open beside: one undo step in its own editor, saved at once.
                guard besideEditor.replaceQuietly(edits(besideEditor.text), undoName: "Add to Note") else { throw HighlightNoteError.noteBusy }
                flushBesideSave()
            } else {
                _ = try editHighlightNote(path, undoName: "Add to Note") { text in (edits(text), true) }
            }
            UserDefaults.standard.set(path, forKey: Self.addToLastKey)
        } catch {
            report(error, title: "Couldn't Add to the Note")
        }
    }

    /// New Note: a note holding the excerpt box under `# From <source title>`, made where a new
    /// note goes (the project's new-note folder, listed in it, when the source is a project's item;
    /// else at the root), opened beside where Open Beside is available, else a quiet “Added to …”.
    func addSelectionToNewNote(_ request: AddToRequest) {
        addToRequest = nil
        guard isUsable, let store else { return }
        let project = addToProject(for: request.source)
        let group = project == nil ? GroupID.inbox : projectNoteFolder
        let title = "From " + addToTitle(request.source)
        let guess = (group.isEmpty ? "" : group + "/") + MarkdownText.slugify(title) + ".md"
        guard let addition = Self.addition(source: request.source, sourceTitle: addToTitle(request.source), text: request.text,
                                           selection: request.selection, destination: guess, date: Date()) else { return }
        do {
            let path = try store.createSheet(in: group, content: "# \(title)\n\n" + addition)
            if let project { listInProject(project.folder, path: path, title: title) }
            UserDefaults.standard.set(path, forKey: Self.addToLastKey)
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.refresh()
                if self.canOpenBeside, self.besidePath == nil || self.besidePath != path { self.openBeside(path) }
                if self.besidePath != path { self.showAddToNotice("Added to “\(title)”") }
            }
        } catch {
            report(error, title: "Couldn't Make the Note")
        }
    }

    /// A quiet confirmation for a few seconds (the note is not opened).
    func showAddToNotice(_ text: String) {
        addToNotice = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if self?.addToNotice == text { self?.addToNotice = nil }
        }
    }

    // MARK: Open Link

    /// The link at the caret (or the selection's start) in the open note.
    var linkAtSelection: String? {
        guard isUsable, openSheet != nil, editor.textView != nil else { return nil }
        let selection = editor.selection
        return NoteLinks.destination(at: selection.location, in: editor.storage.nsString)
    }

    func openLinkAtSelection() {
        guard let destination = linkAtSelection, let from = openSheet?.path else { return }
        openNoteLink(destination, from: from)
    }

    /// Follows a link written in the note at `from`: a web address in the browser; a note (a
    /// Claude Code note, a project's Highlights page) in the editor, at its text fragment's words
    /// (`#:~:text=`) when it has one; a project's file as its item. Anything else is left alone.
    func openNoteLink(_ destination: String, from: String) {
        let (raw, words) = TextFragment.split(destination)
        if let url = ProjectLinks.webURL(raw).flatMap(URL.init(string:)) {
            _ = externalURLOpener(url)
            return
        }
        guard let target = NoteLinks.resolve(raw, from: from) else { return }
        if scannedNote(target) != nil || ProjectHighlightsPage.isPagePath(target) {
            openNote(target)
            guard openSheet?.path == target else { return }
            if usesPhoneStack { phoneShowDetail() }
            guard let words, let found = TextFragment.find(words, in: editor.text) else { return }
            editor.releaseTypewriter()
            editor.selection = found
            // On a highlight: the caret at its start, so the highlight shows.
            if editor.noteHighlight(for: NSRange(location: found.location, length: 0)) != nil {
                editor.selection = NSRange(location: found.location, length: 0)
            }
            editor.focus()
            return
        }
        for project in snapshot.projects {
            if let item = projectItems(project.folder).first(where: { $0.target == target }) {
                if target.lowercased().hasSuffix(".pdf") {
                    pendingPDFNavigation = PDFNavigationTarget(path: target, page: nil, query: words)
                }
                openProjectItem(item)
                return
            }
        }
    }
}
