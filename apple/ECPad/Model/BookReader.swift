import CoreGraphics
import Foundation
import Observation

/// What lays a chapter out and answers the reader's script (`BookPage`: a WKWebView). A
/// protocol so the reader's logic can be driven by tests.
@MainActor
protocol BookPageDriver: AnyObject {
    /// Shows the spine item at `path` (a container path); true once it has loaded.
    func load(_ path: String) async -> Bool
    /// Runs `body` (a function body; `return` its result) in the reader's script world.
    func call(_ body: String, _ arguments: [String: Any]) async -> Any?
    /// The page's size in points.
    var pageSize: CGSize { get }
}

/// How a page looks: its padding, type and colors (from the theme and the appearance).
struct BookPageStyle: Equatable {
    var padX: CGFloat
    var padTop: CGFloat
    var padBottom: CGFloat
    var font: String
    var fontSize: CGFloat
    var lineHeight: CGFloat
    var foreground: String
    var background: String
    var highlight: String
    var selection: String

    func config(for size: CGSize) -> [String: Any] {
        ["width": Double(size.width), "height": Double(size.height), "padX": Double(padX), "padTop": Double(padTop),
         "padBottom": Double(padBottom), "font": font, "fontSize": Double(fontSize), "lineHeight": Double(lineHeight),
         "fg": foreground, "bg": background, "highlight": highlight, "selection": selection]
    }
}

/// One open book: which chapter and page shows, the reading position (saved as text, never as a
/// page), highlights and margin notes. Page geometry is asked of the driver every time; every
/// stored place is an anchor in the text, so the Duo folding, rotation or a text size only lays
/// the chapter out again and goes back to the same words.
@MainActor
@Observable
final class BookReader: Identifiable {
    enum Target: Equatable {
        case start, end
        case offset(Int)
        case fragment(String)
        case anchor(BookTextAnchor)
    }

    let id = UUID()
    let book: EPUBBook
    /// The unpacked copy the page serves.
    let folder: URL
    /// The library path it was opened from (follows a rename or move).
    var path: String { didSet { state.path = path } }
    private(set) var state: BookState
    private(set) var spine = 0
    private(set) var page = 0
    private(set) var pages = 1
    /// The chapter is laid out and showing.
    private(set) var ready = false
    private(set) var hasSelection = false
    /// The chapter's text as the script counts it (anchors are offsets into it).
    private(set) var chapterText = ""
    /// The first character on the page showing.
    private(set) var currentOffset = 0
    /// Highlights and margin notes, before the last change (Undo).
    private(set) var undoStack: [BookState] = []

    @ObservationIgnored weak var driver: BookPageDriver?
    /// Saves the state (`BooksController.save`); debounced here.
    @ObservationIgnored var onSave: (BookState) -> Void = { _ in }
    @ObservationIgnored private var style: BookPageStyle?
    @ObservationIgnored private var laidOutSize: CGSize = .zero
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var relayoutTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var initialTarget: (spine: Int, target: Target)?

    init(book: EPUBBook, folder: URL, path: String, state: BookState, opening anchor: BookTextAnchor? = nil) {
        self.book = book
        self.folder = folder
        self.path = path
        var state = state
        state.title = book.title
        state.author = book.author
        state.path = path
        self.state = state
        if let anchor, book.spine.indices.contains(anchor.spine) {
            initialTarget = (anchor.spine, .anchor(anchor))
        } else if let position = state.position, book.spine.indices.contains(position.spine) {
            initialTarget = (position.spine, .anchor(position.anchor))
        } else {
            initialTarget = (book.spine.firstIndex { $0.linear } ?? 0, .start)
        }
    }

    var chapterTitle: String? { book.chapterTitle(spine: spine) }
    var progress: Double { book.progress(spine: spine, fraction: pages > 1 ? Double(page) / Double(pages - 1) : 0) }
    var isAtStart: Bool { spine == 0 && page == 0 }
    var isAtEnd: Bool { spine >= book.spine.count - 1 && page >= pages - 1 }

    // MARK: Driving the page

    /// The view's page is ready (or its size or style changed): lay out again, keeping the words.
    func attach(_ driver: BookPageDriver, style: BookPageStyle) {
        let newPage = self.driver !== driver
        self.driver = driver
        let styleChanged = self.style != style
        self.style = style
        if !started {
            started = true
            let initial = initialTarget ?? (0, .start)
            initialTarget = nil
            load(spine: initial.spine, target: initial.target)
        } else if newPage {
            // Another page view (the view tree rebuilt): the same chapter, at the same words.
            let keep = state.position.map { Target.anchor($0.anchor) } ?? .offset(currentOffset)
            load(spine: spine, target: keep)
        } else if styleChanged || driver.pageSize != laidOutSize {
            scheduleRelayout()
        }
    }

    /// The page changed size (fold, rotation, the margin shown or hidden).
    func pageSizeChanged() {
        guard started, driver?.pageSize != laidOutSize else { return }
        scheduleRelayout()
    }

    func load(spine index: Int, target: Target) {
        guard book.spine.indices.contains(index) else { return }
        loading?.cancel()
        relayoutTask?.cancel()
        let flush = flushMargin
        ready = false
        loading = Task { [weak self] in
            await flush?()
            guard let self, let driver = self.driver, !Task.isCancelled else { return }
            let loaded = await driver.load(self.book.spine[index].path)
            guard loaded, !Task.isCancelled else { return }
            self.spine = index
            self.page = 0
            var laidOut = await self.layout()
            if !laidOut, !Task.isCancelled, await driver.load(self.book.spine[index].path) { laidOut = await self.layout() }
            guard laidOut, !Task.isCancelled else { return }
            self.chapterText = (await driver.call("return ecpad.text()", [:]) as? String) ?? ""
            await self.go(to: target)
            await self.renderHighlights()

            self.ready = true
            await self.notePosition()
        }
    }

    /// Waits for the chapter showing to be laid out (tests).
    func waitUntilReady() async {
        while !ready { try? await Task.sleep(for: .milliseconds(20)) }
        await loading?.value
        await relayoutTask?.value
    }

    /// True when the page answered (a page whose script never answers is loaded again once).
    @discardableResult
    private func layout() async -> Bool {
        guard let driver, let style else { return false }
        let size = driver.pageSize
        // Not sized yet: laid out when it is (`pageSizeChanged`).
        guard size.width > 1, size.height > 1 else { return true }
        laidOutSize = size
        let result = await driver.call("return ecpad.layout(c)", ["c": style.config(for: size)]) as? [String: Any]
        pages = max(1, (result?["pages"] as? NSNumber)?.intValue ?? 1)
        return result != nil
    }

    /// WebKit's content process went away (memory pressure on a device): the same chapter again,
    /// at the same words.
    func pageProcessEnded() {
        guard started else { return }
        let keep = state.position.map { Target.anchor($0.anchor) } ?? .offset(currentOffset)
        load(spine: spine, target: keep)
    }

    private func scheduleRelayout() {
        guard ready else { return }
        relayoutTask?.cancel()
        let flush = flushMargin
        relayoutTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            await flush?()
            guard let self, !Task.isCancelled, self.ready else { return }
            let keep = self.currentOffset
            await self.layout()
            await self.go(to: .offset(keep))
            self.onPageChanged()
        }
    }

    private func go(to target: Target) async {
        guard let driver else { return }
        let shown: Any?
        switch target {
        case .start: shown = await driver.call("return ecpad.goToPage(0, false)", [:])
        case .end: shown = await driver.call("return ecpad.goToPage(n, false)", ["n": pages - 1])
        case .offset(let offset): shown = await driver.call("return ecpad.goToOffset(o)", ["o": offset])
        case .fragment(let id): shown = await driver.call("return ecpad.goToFragment(id)", ["id": id])
        case .anchor(let anchor):
            let range = BookAnchors.resolve(anchor, in: chapterText)
            shown = await driver.call("return ecpad.goToOffset(o)", ["o": range?.location ?? min(anchor.start, chapterText.utf16.count)])
        }
        page = (shown as? NSNumber)?.intValue ?? 0
    }

    // MARK: Turning pages

    func nextPage() {
        guard ready, !turning else { return }
        if page + 1 < pages { turn(to: page + 1) } else if spine + 1 < book.spine.count { load(spine: spine + 1, target: .start) }
    }

    func previousPage() {
        guard ready, !turning else { return }
        if page > 0 { turn(to: page - 1) } else if spine > 0 { load(spine: spine - 1, target: .end) }
    }

    /// Within the chapter: the margin's ink is kept first (it belongs to the page it was written on).
    private func turn(to target: Int) {
        guard let driver else { return }
        turning = true
        let flush = flushMargin
        Task {
            await flush?()
            page = target
            _ = await driver.call("return ecpad.goToPage(n, true)", ["n": target])
            turning = false
            await notePosition()
        }
    }

    @ObservationIgnored private var turning = false
    /// Keeps the margin's unsaved ink before the page changes (the margin sets it).
    @ObservationIgnored var flushMargin: (() async -> Void)?

    func open(_ entry: EPUBBook.ContentsEntry) {
        guard let index = entry.spineIndex else { return }
        load(spine: index, target: entry.fragment.map(Target.fragment) ?? .start)
    }

    func open(_ anchor: BookTextAnchor) {
        if anchor.spine == spine, ready {
            Task { await go(to: .anchor(anchor)); onPageChanged() }
        } else {
            load(spine: anchor.spine, target: .anchor(anchor))
        }
    }

    /// The page shown changed: note the position, and let the margin follow.
    private func onPageChanged() {
        Task { await notePosition() }
    }

    /// Remembers the first word on the page, and saves it shortly.
    private func notePosition() async {
        guard let driver else { return }
        let offset = (await driver.call("return ecpad.firstVisibleOffset()", [:]) as? NSNumber)?.intValue ?? 0
        currentOffset = offset
        let text = chapterText as NSString
        let lower = min(offset, text.length)
        let quote = text.substring(with: NSRange(location: lower, length: min(24, text.length - lower)))
        state.position = BookPosition(spine: spine, offset: offset, quote: quote)
        state.progress = progress
        state.opened = Date()
        positionRevision += 1
        scheduleSave()
    }

    /// Bumped whenever the page shown changes (the margin re-places its notes).
    private(set) var positionRevision = 0

    // MARK: Saving

    private func scheduleSave(after delay: Duration = .milliseconds(800)) {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.onSave(self.state)
        }
    }

    /// Saves now (closing the book, the app going to the background).
    func saveNow() {
        saveTask?.cancel()
        onSave(state)
    }

    /// The library's copy changed (another device, the Highlights page): take its highlights and
    /// notes, keep this device's place.
    func merge(_ stored: BookState) {
        guard stored.bookID == state.bookID else { return }
        var merged = state
        merged.highlights = stored.highlights
        merged.marginNotes = stored.marginNotes
        merged.removed = stored.removed
        merged.note = stored.note
        guard merged != state else { return }
        state = merged
        Task { await renderHighlights() }
    }

    // MARK: Highlights

    /// The highlights of the chapter showing, as offsets in its text now.
    var chapterHighlights: [(highlight: BookHighlight, range: NSRange)] {
        state.highlights.filter { $0.anchor.spine == spine }.compactMap { highlight in
            BookAnchors.resolve(highlight.anchor, in: chapterText).map { (highlight, $0) }
        }
    }

    func renderHighlights() async {
        guard let driver else { return }
        let list = chapterHighlights.map { ["start": $0.range.location, "end": NSMaxRange($0.range)] }
        _ = await driver.call("return ecpad.setHighlights(list)", ["list": list])
    }

    /// A Pencil stroke over the text (points in the page's coordinates): the words under it
    /// become a highlight. Returns it, or nil over blank paper.
    @discardableResult
    func highlightStroke(_ points: [CGPoint], band: CGFloat = 6) async -> BookHighlight? {
        guard ready, let driver, !points.isEmpty else { return nil }
        let list = points.map { ["x": Double($0.x), "y": Double($0.y)] }
        guard let range = await driver.call("return ecpad.rangeUnderStroke(points, band)",
                                            ["points": list, "band": Double(band)]) as? [String: Any],
              let start = (range["start"] as? NSNumber)?.intValue, let end = (range["end"] as? NSNumber)?.intValue else { return nil }
        return await addHighlight(start: start, end: end)
    }

    /// Highlight (the selection's menu, the bar's button): the selected words.
    @discardableResult
    func highlightSelection() async -> BookHighlight? {
        guard ready, let driver,
              let range = await driver.call("return ecpad.selection()", [:]) as? [String: Any],
              let start = (range["start"] as? NSNumber)?.intValue, let end = (range["end"] as? NSNumber)?.intValue else { return nil }
        _ = await driver.call("return ecpad.clearSelection()", [:])
        hasSelection = false
        return await addHighlight(start: start, end: end)
    }

    func selectionChanged(_ selected: Bool) { hasSelection = selected }

    /// A new highlight over `start..<end`, joined with any it overlaps or touches in this chapter.
    private func addHighlight(start: Int, end: Int) async -> BookHighlight? {
        let (lower, upper) = Self.trimmed(start, end, in: chapterText)
        guard upper > lower else { return nil }
        recordUndo()
        var low = lower, high = upper
        let overlapping = chapterHighlights.filter { $0.range.location <= upper && NSMaxRange($0.range) >= lower }
        for item in overlapping {
            low = min(low, item.range.location)
            high = max(high, NSMaxRange(item.range))
        }
        let anchor = BookTextAnchor.make(spine: spine, start: low, end: high, in: chapterText)
        let ids = Set(overlapping.map(\.highlight.id))
        let first = overlapping.map(\.highlight.created).min()
        state.highlights.removeAll { ids.contains($0.id) }
        // Joined into the new one: removed, so they never come back (and their saved quotes go).
        state.removed += ids.filter { !state.removed.contains($0) }.sorted()
        let created = first ?? Date()
        let highlight = BookHighlight(id: BookHighlight.makeID(bookID: state.bookID, anchor: anchor, created: created), anchor: anchor,
                                      chapter: chapterTitle, created: created)
        state.removed.removeAll { $0 == highlight.id }
        state.highlights.append(highlight)
        state.highlights.sort { ($0.anchor.spine, $0.anchor.start) < ($1.anchor.spine, $1.anchor.start) }
        await renderHighlights()
        scheduleSave(after: .milliseconds(200))
        return highlight
    }

    /// The highlight drawn under a point of the page, if any.
    func highlight(at point: CGPoint) async -> BookHighlight? {
        guard ready, let driver,
              let offset = (await driver.call("return ecpad.offsetAt(x, y)", ["x": Double(point.x), "y": Double(point.y)]) as? NSNumber)?.intValue
        else { return nil }
        return chapterHighlights.first { NSLocationInRange(offset, $0.range) }?.highlight
    }

    func removeHighlight(_ id: String) {
        guard state.highlights.contains(where: { $0.id == id }) else { return }
        recordUndo()
        state.highlights.removeAll { $0.id == id }
        if !state.removed.contains(id) { state.removed.append(id) }
        Task { await renderHighlights() }
        scheduleSave(after: .milliseconds(200))
    }

    // MARK: Undo

    private func recordUndo() {
        undoStack.append(state)
        if undoStack.count > 50 { undoStack.removeFirst() }
    }

    /// Takes back the last highlight or margin change (the place stays where it is).
    func undo() {
        guard var previous = undoStack.popLast() else { return }
        previous = Self.undone(state, to: previous)
        previous.position = state.position
        previous.progress = state.progress
        previous.opened = state.opened
        state = previous
        Task { await renderHighlights() }
        marginRevision += 1
        scheduleSave(after: .milliseconds(200))
    }

    // MARK: Margin notes

    /// Bumped when margin notes change (the margin draws them again).
    private(set) var marginRevision = 0

    /// Where a note goes on this page: its line's top (page points), or nil when its line is on
    /// another page or chapter.
    func marginPlacements() async -> [String: CGFloat] {
        guard ready, let driver else { return [:] }
        var result: [String: CGFloat] = [:]
        for note in state.marginNotes where note.anchor.spine == spine {
            guard let range = BookAnchors.resolve(note.anchor, in: chapterText),
                  let place = await driver.call("return ecpad.place(o)", ["o": range.location]) as? [String: Any],
                  (place["page"] as? NSNumber)?.intValue == page,
                  let top = (place["top"] as? NSNumber)?.doubleValue else { continue }
            result[note.id] = CGFloat(top)
        }
        return result
    }

    /// The line beside a height on this page: its anchor (its first characters) and its top.
    func line(at y: CGFloat) async -> (anchor: BookTextAnchor, top: CGFloat)? {
        guard ready, let driver,
              let line = await driver.call("return ecpad.lineAt(y)", ["y": Double(y)]) as? [String: Any],
              let offset = (line["offset"] as? NSNumber)?.intValue, let top = (line["top"] as? NSNumber)?.doubleValue else { return nil }
        let length = (chapterText as NSString).length
        let anchor = BookTextAnchor.make(spine: spine, start: offset, end: min(length, offset + 48), in: chapterText)
        return (anchor, CGFloat(top))
    }

    /// The anchor for a typed note: the selection's line, else the first line on the page.
    func noteAnchor() async -> (anchor: BookTextAnchor, top: CGFloat)? {
        guard ready, let driver else { return nil }
        if let range = await driver.call("return ecpad.selection()", [:]) as? [String: Any],
           let start = (range["start"] as? NSNumber)?.intValue,
           let line = await driver.call("return ecpad.lineStart(o)", ["o": start]) as? [String: Any],
           let offset = (line["offset"] as? NSNumber)?.intValue, let top = (line["top"] as? NSNumber)?.doubleValue {
            let length = (chapterText as NSString).length
            return (BookTextAnchor.make(spine: spine, start: offset, end: min(length, offset + 48), in: chapterText), CGFloat(top))
        }
        return await line(at: (style?.padTop ?? 16) + 8)
    }

    /// Adds or replaces margin notes (`replacing` the ids that were on this page).
    func setMarginNotes(_ notes: [BookMarginNote], replacing ids: Set<String>) {
        let before = Set(state.marginNotes.filter { ids.contains($0.id) })
        guard before != Set(notes) || notes.contains(where: { !ids.contains($0.id) }) else { return }
        recordUndo()
        state.marginNotes.removeAll { ids.contains($0.id) }
        state.marginNotes.append(contentsOf: notes)
        state.marginNotes.sort { ($0.anchor.spine, $0.anchor.start) < ($1.anchor.spine, $1.anchor.start) }
        marginRevision += 1
        scheduleSave(after: .milliseconds(300))
    }

    func updateMarginNote(_ note: BookMarginNote) {
        guard let index = state.marginNotes.firstIndex(where: { $0.id == note.id }), state.marginNotes[index] != note else { return }
        recordUndo()
        state.marginNotes[index] = note
        marginRevision += 1
        scheduleSave(after: .milliseconds(300))
    }

    func removeMarginNote(_ id: String) {
        guard state.marginNotes.contains(where: { $0.id == id }) else { return }
        recordUndo()
        state.marginNotes.removeAll { $0.id == id }
        marginRevision += 1
        scheduleSave(after: .milliseconds(300))
    }

    /// Create Note from Highlights wrote (or added to) the book's note.
    func recordNote(_ record: BookNoteRecord) {
        state.note = record
        saveNow()
    }

    /// The chapter's notes, in reading order (the compact margin's list).
    var chapterMarginNotes: [BookMarginNote] { state.marginNotes.filter { $0.anchor.spine == spine } }

    // MARK: Pure helpers

    /// `previous` as Undo puts it back, with every highlight the undo takes away added to its
    /// removed ids: an undone highlight is removed like a tapped one (its saved quote goes, it
    /// never returns), never just missing, which reads as a stale copy and is left alone. Pure.
    nonisolated static func undone(_ current: BookState, to previous: BookState) -> BookState {
        var result = previous
        let kept = Set(previous.highlights.map(\.id))
        for highlight in current.highlights where !kept.contains(highlight.id) && !result.removed.contains(highlight.id) {
            result.removed.append(highlight.id)
        }
        return result
    }

    /// `start..<end` without whitespace at either end (UTF-16 offsets). Pure.
    nonisolated static func trimmed(_ start: Int, _ end: Int, in text: String) -> (Int, Int) {
        trimmed(start, end, in: text as NSString)
    }

    /// The same in an `NSString` (an editor's storage, read without copying it).
    nonisolated static func trimmed(_ start: Int, _ end: Int, in characters: NSString) -> (Int, Int) {
        var lower = max(0, min(start, characters.length)), upper = max(lower, min(end, characters.length))
        let blank = CharacterSet.whitespacesAndNewlines
        while lower < upper, let scalar = UnicodeScalar(characters.character(at: lower)), blank.contains(scalar) { lower += 1 }
        while upper > lower, let scalar = UnicodeScalar(characters.character(at: upper - 1)), blank.contains(scalar) { upper -= 1 }
        return (lower, upper)
    }
}
