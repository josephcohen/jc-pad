import SwiftUI

enum GlobalSearch {
    /// ⌘K offers "Ask Library AI" (Mac) for question-like queries: 3+ words or a trailing "?",
    /// once Library AI is on and has analyzed at least one passage.
    static func offersAsk(query: String, aiReady: Bool) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard aiReady, query.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        return query.hasSuffix("?") || query.split(whereSeparator: \.isWhitespace).count >= 3
    }
}

/// ⌘K: search every note (Trash excluded). Empty query lists recent notes. Every hit is the shared
/// note card (`NoteCard`), under the tag chips when the hits carry two or more tags.
/// ↑ / ↓ move, Return opens, Esc closes. Mac: passages found by meaning in the Library AI
/// index follow under “By meaning” (dated, no request), and a question-like query ends with
/// an "Ask Library AI" row.
struct SearchPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.drawsGlass) private var drawsGlass
    @State private var query = ""
    @State private var highlighted = 0
    @State private var tag: String?
    /// The last finished search (2026-11-14: it runs off the main thread a moment after typing
    /// stops, `searchResultsInBackground`; its hits stay on screen until the next one lands).
    @State private var found: Found?
    @FocusState private var focused: Bool
    private let initialQuery: String

    private struct Found { let query: String; let hits: [SearchHit] }

    init(initialQuery: String = "") {
        self.initialQuery = initialQuery
        _query = State(initialValue: initialQuery)
    }

    private var showsRecent: Bool { query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var recent: [SearchHit] { model.visibleSheets.prefix(12).map { SearchHit(sheet: $0, snippet: $0.excerpt) } }

    private var results: [SearchHit] {
        if showsRecent { return recent }
        if let found, found.query == query { return found.hits }
        // A panel opened with a query shows its hits in its first frame.
        if found == nil, query == initialQuery { return model.searchResults(query) }
        // The previous hits (or the recent notes) until this query's land.
        return found?.hits ?? recent
    }

    /// The hits on screen are this query's (not the previous one's while it searches).
    private var resultsAreCurrent: Bool {
        showsRecent || found?.query == query || (found == nil && query == initialQuery)
    }

    /// Searches `query` off the main thread, about 60 ms after the last keystroke (the next one
    /// cancels it); a panel opened with a query searches at once.
    private func search() async {
        guard !showsRecent else { found = nil; return }
        if !(found == nil && query == initialQuery) {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
        }
        let query = query
        guard let hits = await model.searchResultsInBackground(query), !Task.isCancelled else { return }
        found = Found(query: query, hits: hits)
    }

    /// Mac: passages found by meaning in the Library AI index, under the text matches (those whose
    /// note is still in the library).
    private var meaning: [(hit: MeaningHit, sheet: SheetMeta)] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return [] }
        let hits = model.meaningHits(trimmed)
        guard !hits.isEmpty else { return [] }
        let sheets = Dictionary(model.visibleSheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return hits.compactMap { hit in sheets[hit.path].map { (hit, $0) } }
    }

    private var offersAsk: Bool {
        #if os(macOS)
        GlobalSearch.offersAsk(query: query, aiReady: model.libraryAI.canAsk)
        #else
        false
        #endif
    }

    var body: some View {
        let metadata = model.noteCardMetadata()
        let allHits = results
        let allMeanings = meaning
        let counts = ProjectTags.counts(tagLists: allHits.map { metadata[$0.sheet.path]?.tags ?? [] }
                                        + allMeanings.map { metadata[$0.sheet.path]?.tags ?? [] })
        let hits = allHits.filter { Self.has(tag, metadata[$0.sheet.path]) }
        let meanings = allMeanings.filter { Self.has(tag, metadata[$0.sheet.path]) }
        let asks = offersAsk
        let rowCount = hits.count + meanings.count + (asks ? 1 : 0)
        VStack(spacing: 0) {
            HStack(spacing: theme.space3) {
                Image(systemName: "magnifyingglass").foregroundStyle(theme.textMuted.color)
                TextField("Search notes", text: $query)
                    .textFieldStyle(.plain)
                    .font(theme.ui(theme.uiSizeTitle + 2))
                    .foregroundStyle(theme.textPrimary.color)
                    .focused($focused)
                    .onSubmit {
                        guard !resultsAreCurrent else { open(hits, meanings, at: highlighted); return }
                        // Return before this query's hits landed: search now, so it opens what the query finds.
                        let current = model.searchResults(query)
                        found = Found(query: query, hits: current)
                        open(current.filter { Self.has(tag, metadata[$0.sheet.path]) }, meanings, at: highlighted)
                    }
                    .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(rowCount - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                    .onChange(of: query) { highlighted = 0 }
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        #if os(iOS)
                        .frame(minWidth: theme.drawerRowHeightTouch, minHeight: theme.drawerRowHeightTouch)
                        .contentShape(Rectangle())
                        #endif
                }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.iconFg.color)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close")
            }
            .padding(.horizontal, theme.space5)
            .frame(minHeight: theme.drawerRowHeightTouch + theme.space3)

            SearchResultCards(
                hits: hits.map { hit in
                    Self.hitCard(hit, metadata: metadata[hit.sheet.path], claude: model.isClaudeWritten(hit.sheet.path),
                                 edited: model.isClaudeEdited(hit.sheet.path), recent: showsRecent)
                },
                meanings: meanings.map { value in
                    Self.meaningCard(value.hit, sheet: value.sheet, metadata: metadata[value.sheet.path])
                },
                ask: asks ? "Ask Library AI: “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”" : nil,
                recent: query.trimmingCharacters(in: .whitespaces).isEmpty,
                empty: !query.isEmpty && resultsAreCurrent && allHits.isEmpty && allMeanings.isEmpty ? "No notes match “\(query)”." : nil,
                counts: counts, total: allHits.count + allMeanings.count, tag: $tag, highlighted: $highlighted
            ) { open(hits, meanings, at: $0) }
        }
        // The sheet's own glass shows through; solid without glass.
        .background(drawsGlass ? Color.clear : theme.mainBg.color)
        #if os(macOS)
        .frame(width: theme.searchWidth, height: theme.searchHeight)
        #endif
        .onChange(of: tag) { highlighted = 0 }
        .task(id: query) { await search() }
        .onAppear { focused = true }
    }

    private static func has(_ tag: String?, _ metadata: NoteCardMetadata?) -> Bool {
        guard let tag else { return true }
        return metadata?.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } == true
    }

    /// A hit's card shows the words around the match (none for an empty note), without the note's
    /// own title in front, which the card's title already says. `recent` (the empty query's notes):
    /// the snippet is the cached excerpt, which already leaves the title out.
    static func hitCard(_ hit: SearchHit, metadata: NoteCardMetadata?, claude: Bool, edited: Bool = false, recent: Bool,
                        now: Date = Date(), calendar: Calendar = .current) -> NoteCardItem {
        let preview = recent ? NoteRowText.flat(hit.snippet) : NoteRowText.snippet(hit.snippet, title: NoteRowText.title(hit.sheet))
        return NoteCardItem.make(hit.sheet, id: "hit/" + hit.sheet.path, metadata: metadata, context: .search,
                                 claude: claude, edited: edited, preview: preview, now: now, calendar: calendar)
    }

    /// A meaning hit's card: its passage's summary, and the day the passage was written once, as
    /// the card's date (the note's edit time otherwise).
    static func meaningCard(_ hit: MeaningHit, sheet: SheetMeta, metadata: NoteCardMetadata?,
                            now: Date = Date(), calendar: Calendar = .current) -> NoteCardItem {
        NoteCardItem.make(sheet, id: "meaning/" + hit.id, metadata: metadata, context: .search,
                          title: hit.title.isEmpty ? nil : hit.title, preview: NoteRowText.flat(hit.summary),
                          date: hit.day.map(WrittenDate.display), now: now, calendar: calendar)
    }

    private func open(_ hits: [SearchHit], _ meanings: [(hit: MeaningHit, sheet: SheetMeta)], at i: Int) {
        if i == hits.count + meanings.count && offersAsk { model.askLibraryAI(query); return }
        if i >= hits.count, meanings.indices.contains(i - hits.count) {
            dismiss()
            let hit = meanings[i - hits.count].hit
            if ContextActions.optionHeld { model.openBeside(hit.path) }
            else { model.openMeaningHit(hit) }
            return
        }
        guard hits.indices.contains(i) else { return }
        dismiss()
        if ContextActions.optionHeld { model.openBeside(hits[i].sheet.path) }
        else { model.reveal(hits[i].sheet) }
    }
}

/// The search results: the chips, then a card per hit (“Recent” for an empty query), the meaning
/// hits under “By meaning”, and the Ask row. The highlighted card (↑/↓, hover) is drawn selected.
private struct SearchResultCards: View {
    @Environment(\.theme) private var theme
    let hits: [NoteCardItem]
    let meanings: [NoteCardItem]
    let ask: String?
    let recent: Bool
    let empty: String?
    let counts: [ProjectTags.Count]
    let total: Int
    @Binding var tag: String?
    @Binding var highlighted: Int
    let open: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                #if os(iOS)
                List { rows }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                #else
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: theme.space3) {
                        rows
                    }
                    .padding(.horizontal, theme.pageGutter)
                    .padding(.bottom, theme.space4)
                }
                #endif
            }
            .onChange(of: highlighted) { proxy.scrollTo(highlighted) }
        }
    }

    @ViewBuilder private var rows: some View {
        if counts.count >= 2 {
            NoteTagFilterChips(counts: counts, total: total, selected: tag) { tag = $0 }
                #if os(iOS)
                .listRowInsets(EdgeInsets(top: theme.space2, leading: theme.pageGutter,
                                          bottom: theme.space2, trailing: theme.pageGutter))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                #endif
        }
        if recent && !hits.isEmpty { NoteDateSectionHeader(title: "Recent") }
        ForEach(Array(hits.enumerated()), id: \.element.id) { i, item in card(item, at: i) }
        if let empty {
            Text(empty)
                .font(theme.ui(theme.uiSize))
                .foregroundStyle(theme.textMuted.color)
                .padding(theme.space5)
                #if os(iOS)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                #endif
        }
        if !meanings.isEmpty { NoteDateSectionHeader(title: "By meaning") }
        ForEach(Array(meanings.enumerated()), id: \.element.id) { j, item in card(item, at: hits.count + j) }
        if let ask {
            let i = hits.count + meanings.count
            SearchAskRow(title: ask, highlighted: highlighted == i)
                .id(i)
                .onTapGesture { open(i) }
                .onHover { if $0 { highlighted = i } }
        }
    }

    private func card(_ item: NoteCardItem, at i: Int) -> some View {
        NoteCardRow(item: item, selected: i == highlighted, onHover: { if $0 { highlighted = i } }) { open(i) }
            .id(i)
    }
}

/// “Ask Library AI: “…”” under the hits (Mac).
private struct SearchAskRow: View {
    @Environment(\.theme) private var theme
    let title: String
    let highlighted: Bool

    var body: some View {
        Text(title)
            .font(theme.ui(theme.uiSize, .medium))
            .foregroundStyle(theme.textPrimary.color)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, theme.drawerRowPadX)
            .padding(.vertical, theme.space3)
            .background {
                // The highlighted row: the drawer's selected-row glass (`rowHighlight` without glass).
                if highlighted {
                    Color.clear.ecGlass(.control, in: RoundedRectangle(cornerRadius: theme.drawerRowRadius), interactive: false)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(highlighted ? [.isButton, .isSelected] : .isButton)
    }
}

#if os(iOS)
import UIKit
import UniformTypeIdentifiers

/// UIDocumentPickerViewController for choosing a library folder (e.g. the Mac's
/// ~/Documents/Writing through iCloud Drive).
struct FolderPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onPick(url) }
        }
    }
}
#endif
