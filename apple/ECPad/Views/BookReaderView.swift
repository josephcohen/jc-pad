import SwiftUI

/// The book reader (2026-11-11): one page at a time between a quiet bar (Done, the title,
/// Contents, Text Size, the margin, Undo, “…”) and a footer (chapter, page, how far through).
/// Full screen on iPhone and iPad, a sheet on the Mac. The page is EC Pad's: the writer's font
/// (Helvetica Neue), monochrome, the app's appearance. Each part is its own view (a shallow
/// Debug stack on iOS).
struct BookReaderView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    let reader: BookReader
    @State private var page: BookPage?
    @State private var width: CGFloat = 0
    @State private var removing: BookHighlight?
    @State private var showsContents = false
    @State private var editing: BookMarginNote?
    @State private var notice: String?
    @AppStorage("ecpad.book.textSize") private var textSize: Double = 18
    /// The margin beside the page: shown by default at regular width, hidden on a phone's width.
    @AppStorage("ecpad.book.marginRegular") private var marginRegular = true
    @AppStorage("ecpad.book.marginCompact") private var marginCompact = false

    var body: some View {
        VStack(spacing: 0) {
            BookReaderBar(reader: reader, regular: isRegular, textSize: $textSize, showsContents: $showsContents,
                          marginShown: marginBinding, notice: $notice, onAddNote: addNote)
            BookReaderPages(reader: reader, page: page, style: style, regular: isRegular, marginShown: marginBinding.wrappedValue,
                            onTapHighlight: { removing = $0 }, onEditNote: { editing = $0 }, onAddNote: addNote)
            BookReaderFooter(reader: reader)
        }
        .overlay(alignment: .bottom) { BookReaderNotice(text: notice) }
        .task(id: notice) {
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            notice = nil
        }
        .background(theme.editorBg.color.ignoresSafeArea())
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear(perform: makePage)
        .sheet(isPresented: $showsContents) { BookContentsView(reader: reader, isPresented: $showsContents) }
        .sheet(item: $editing) { note in
            BookNoteEditor(note: note, save: { saveNote(note, text: $0) },
                           delete: { reader.removeMarginNote(note.id); editing = nil }, cancel: { editing = nil })
        }
        .confirmationDialog("Remove this highlight?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { highlight in
            Button("Remove Highlight", role: .destructive) { reader.removeHighlight(highlight.id) }
            Button("Cancel", role: .cancel) {}
        } message: { highlight in
            Text(verbatim: "“\(highlight.anchor.quote.prefix(140))”")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("book-reader")
    }

    /// Regular width (the Duo's inner display, an iPad, a wide Mac window): the margin shows.
    private var isRegular: Bool {
        #if os(iOS)
        sizeClass == .regular
        #else
        width >= theme.bookRegularMinWidth
        #endif
    }

    private var marginBinding: Binding<Bool> {
        isRegular ? $marginRegular : $marginCompact
    }

    /// Add Note (the margin's button, the selection's menu): a typed note at the selection's
    /// line, else the page's first line.
    private func addNote() {
        marginBinding.wrappedValue = true
        Task {
            guard let line = await reader.noteAnchor() else { return }
            let now = Date()
            editing = BookMarginNote(id: UUID().uuidString, anchor: line.anchor, chapter: reader.chapterTitle, text: "", drawing: nil,
                                     width: Double(isRegular ? theme.bookMarginWidth : theme.bookMarginWidthCompact), height: 0,
                                     created: now, modified: now)
        }
    }

    private func saveNote(_ note: BookMarginNote, text: String) {
        editing = nil
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let exists = reader.state.marginNotes.contains { $0.id == note.id }
        if trimmed.isEmpty {
            if exists { reader.removeMarginNote(note.id) }
            return
        }
        var updated = note
        updated.text = trimmed
        updated.modified = Date()
        if exists { reader.updateMarginNote(updated) } else { reader.setMarginNotes([updated], replacing: []) }
    }

    private func makePage() {
        guard page == nil else { return }
        let made = BookPage(folder: reader.folder, book: reader.book)
        made.reader = reader
        made.webView.onHighlight = { Task { await reader.highlightSelection() } }
        made.webView.onAddNote = { addNote() }
        made.onLink = { [weak reader] url in
            guard let reader, let path = BookSchemeHandler.path(of: url) else {
                if url.scheme == "https" || url.scheme == "http" { openURL(url) }
                return
            }
            let fragment = url.fragment
            if let index = reader.book.spine.firstIndex(where: { $0.path == path }) {
                reader.load(spine: index, target: fragment.map(BookReader.Target.fragment) ?? .start)
            }
        }
        page = made
    }

    private var style: BookPageStyle {
        let dark = colorScheme == .dark
        func css(_ color: ThemeColor) -> String { String(format: "#%06x", dark ? color.dark : color.light) }
        let size = min(max(CGFloat(textSize), theme.bookTextSizeMin), theme.bookTextSizeMax)
        return BookPageStyle(padX: isRegular ? theme.bookPagePadX : theme.bookPagePadXCompact,
                             padTop: theme.bookPagePadTop, padBottom: theme.bookPagePadBottom,
                             font: Self.cssFont(theme.typography.font), fontSize: size, lineHeight: theme.editorLineHeight,
                             foreground: css(theme.editorFg), background: css(theme.editorBg),
                             highlight: css(theme.mdHighlightBg), selection: css(theme.editorSelection))
    }

    /// The writer's editor font as a CSS family (Settings › Writing › Text). Pure.
    static func cssFont(_ font: TypographyPreferences.EditorFont) -> String {
        switch font {
        case .newYork: "ui-serif, Georgia, serif"
        case .sfPro: "system-ui, -apple-system, sans-serif"
        case .sfMono: "ui-monospace, Menlo, monospace"
        default: "\"\(font.family ?? "Helvetica Neue")\", \"Helvetica Neue\", Helvetica, sans-serif"
        }
    }
}

/// The page, centred at a readable width, with the writing margin beside it when shown.
private struct BookReaderPages: View {
    @Environment(\.theme) private var theme
    let reader: BookReader
    let page: BookPage?
    let style: BookPageStyle
    let regular: Bool
    let marginShown: Bool
    let onTapHighlight: (BookHighlight) -> Void
    let onEditNote: (BookMarginNote) -> Void
    let onAddNote: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            if let page {
                BookPageArea(reader: reader, page: page, style: style, onTapHighlight: onTapHighlight)
                    .frame(maxWidth: theme.bookPageMaxWidth)
                    .opacity(reader.ready ? 1 : 0)
            }
            if marginShown {
                BookMarginColumn(reader: reader, width: regular ? theme.bookMarginWidth : theme.bookMarginWidthCompact,
                                 onEdit: onEditNote, onAdd: onAddNote)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if !reader.ready { BusySpinner(label: "Opening the book") }
        }
    }
}

/// Done · title · Contents, Text Size, the margin, Undo, “…”; on a phone's width Text Size and
/// Undo move into “…” so the title keeps its room.
private struct BookReaderBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let reader: BookReader
    let regular: Bool
    @Binding var textSize: Double
    @Binding var showsContents: Bool
    @Binding var marginShown: Bool
    @Binding var notice: String?
    let onAddNote: () -> Void

    var body: some View {
        HStack(spacing: theme.space4) {
            Button("Done") { model.closeBook() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("book-done")
            Spacer(minLength: theme.space3)
            Text(verbatim: reader.book.title)
                .font(theme.ui(theme.uiSizeTitle, .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("book-title")
            Spacer(minLength: theme.space3)
            BookBarButton(title: "Contents", symbol: "list.bullet", identifier: "book-contents") { showsContents = true }
                .disabled(reader.book.contents.isEmpty)
            if regular { BookTextSizeMenu(textSize: $textSize) }
            BookBarButton(title: marginShown ? "Hide Margin" : "Show Margin", symbol: "sidebar.right",
                          identifier: "book-margin-toggle") { marginShown.toggle() }
            if regular {
                BookBarButton(title: "Undo", symbol: "arrow.uturn.backward", identifier: "book-undo") { reader.undo() }
                    .disabled(reader.undoStack.isEmpty)
                    .keyboardShortcut("z", modifiers: .command)
            }
            BookReaderMoreMenu(reader: reader, compact: !regular, textSize: $textSize, notice: $notice, onAddNote: onAddNote)
        }
        .padding(.horizontal, theme.space5)
        .frame(minHeight: theme.bookBarHeight)
    }
}

/// An icon-only bar button with its name for VoiceOver and a tooltip.
struct BookBarButton: View {
    @Environment(\.theme) private var theme
    let title: String
    let symbol: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(theme.glyph(theme.floatingIconSize, .regular))
                .foregroundStyle(theme.iconFg.color)
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(Rectangle())
                .touchTarget()
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

private struct BookTextSizeMenu: View {
    @Environment(\.theme) private var theme
    @Binding var textSize: Double

    var body: some View {
        Menu {
            Button("Larger Text", systemImage: "textformat.size.larger") { step(1) }
                .disabled(textSize >= Double(theme.bookTextSizeMax))
            Button("Smaller Text", systemImage: "textformat.size.smaller") { step(-1) }
                .disabled(textSize <= Double(theme.bookTextSizeMin))
            Button("Actual Size") { textSize = Double(theme.bookTextSize) }
        } label: {
            Image(systemName: "textformat.size")
                .font(theme.glyph(theme.floatingIconSize, .regular))
                .foregroundStyle(theme.iconFg.color)
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(Rectangle())
                .touchTarget()
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Text Size")
        .accessibilityLabel("Text Size")
        .accessibilityIdentifier("book-text-size")
    }

    private func step(_ delta: Double) {
        textSize = min(max(textSize + delta, Double(theme.bookTextSizeMin)), Double(theme.bookTextSizeMax))
    }
}

/// Chapter · page n of m · how far through the book; on the Mac, ← and → turn too.
private struct BookReaderFooter: View {
    @Environment(\.theme) private var theme
    let reader: BookReader

    var body: some View {
        HStack(spacing: theme.space4) {
            BookBarButton(title: "Previous Page", symbol: "chevron.left", identifier: "book-previous") { reader.previousPage() }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(reader.isAtStart || !reader.ready)
            Text(verbatim: reader.chapterTitle ?? "")
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: Self.pageText(page: reader.page, pages: reader.pages, progress: reader.progress))
                .monospacedDigit()
                .accessibilityValue(reader.ready ? "ready" : "opening")
                .accessibilityIdentifier("book-page-number")
            BookBarButton(title: "Next Page", symbol: "chevron.right", identifier: "book-next") { reader.nextPage() }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(reader.isAtEnd || !reader.ready)
        }
        .font(theme.ui(theme.uiSizeSm))
        .foregroundStyle(theme.textMuted.color)
        .padding(.horizontal, theme.space5)
        .frame(minHeight: theme.bookBarHeight)
    }

    /// “3 of 12 · 34%”. Pure.
    static func pageText(page: Int, pages: Int, progress: Double) -> String {
        "\(page + 1) of \(max(pages, 1)) · \(Int((progress * 100).rounded()))%"
    }
}

/// The book's contents; a row opens its chapter (or its place in one).
struct BookContentsView: View {
    @Environment(\.theme) private var theme
    let reader: BookReader
    @Binding var isPresented: Bool

    var body: some View {
        NavigationStack {
            List(reader.book.contents) { entry in
                Button {
                    reader.open(entry)
                    isPresented = false
                } label: {
                    HStack {
                        Text(verbatim: entry.title)
                            .font(theme.ui(theme.uiSize + 2, entry.spineIndex == reader.spine ? .semibold : .regular))
                            .padding(.leading, CGFloat(entry.level) * theme.space5)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(entry.spineIndex == nil)
                .accessibilityIdentifier("book-contents-row")
            }
            .navigationTitle("Contents")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { isPresented = false } }
            }
        }
        .tint(theme.accent.color)
        .frame(minWidth: 320, idealWidth: 380, minHeight: 360, idealHeight: 520)
    }
}

/// The reader over everything: full screen on iPhone and iPad, a sheet on the Mac.
struct BookReaderPresentation: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let binding = Binding(get: { model.books.reader }, set: { if $0 == nil { model.closeBook() } })
        #if os(iOS)
        content.fullScreenCover(item: binding) { reader in BookReaderView(reader: reader) }
        #else
        content.sheet(item: binding) { reader in
            BookReaderView(reader: reader)
                .frame(minWidth: theme.windowMinWidth, idealWidth: theme.windowDefaultWidth * 0.8,
                       minHeight: theme.windowMinHeight + 120, idealHeight: theme.windowDefaultHeight)
        }
        #endif
    }
}

/// “…”: Highlight (with a selection), Add Note, and the book's note: Create Note from Highlights
/// the first time, then Add New Highlights to Note and Open Note.
private struct BookReaderMoreMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let reader: BookReader
    let compact: Bool
    @Binding var textSize: Double
    @Binding var notice: String?
    let onAddNote: () -> Void

    var body: some View {
        let notePath = model.bookNotePath(reader.state)
        let hasNote = notePath != nil
        let hasItems = !reader.state.highlights.isEmpty || !reader.state.marginNotes.isEmpty
        Menu {
            if compact {
                Button("Undo", systemImage: "arrow.uturn.backward") { reader.undo() }
                    .disabled(reader.undoStack.isEmpty)
                    .accessibilityIdentifier("book-undo")
                Button("Larger Text", systemImage: "textformat.size.larger") {
                    textSize = min(textSize + 1, Double(theme.bookTextSizeMax))
                }
                Button("Smaller Text", systemImage: "textformat.size.smaller") {
                    textSize = max(textSize - 1, Double(theme.bookTextSizeMin))
                }
                Divider()
            }
            Button("Highlight", systemImage: "highlighter") { Task { await reader.highlightSelection() } }
                .disabled(!reader.hasSelection)
            Button("Add Note", systemImage: "text.bubble", action: onAddNote)
            Divider()
            Button(hasNote ? "Add New Highlights to Note" : "Create Note from Highlights", systemImage: "doc.badge.plus") { save() }
                .disabled(!hasItems)
                .accessibilityIdentifier("book-create-note")
            if let notePath {
                Button("Open Note", systemImage: "doc.text") { model.openBookNote(notePath) }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(theme.glyph(theme.floatingIconSize, .regular))
                .foregroundStyle(theme.iconFg.color)
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(Rectangle())
                .touchTarget()
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
        .accessibilityIdentifier("book-more")
    }

    private func save() {
        Task {
            do {
                let result = try await model.saveBookNote(reader)
                let title = model.snapshot.sheets.first { $0.path == result.path }?.title ?? reader.book.title
                notice = result.added == 0 ? "“\(title)” already has everything" : "Added \(result.added) to “\(title)”"
            } catch {
                notice = error.localizedDescription
            }
        }
    }
}

/// A quiet line over the footer for a few seconds (what Create Note from Highlights did).
private struct BookReaderNotice: View {
    @Environment(\.theme) private var theme
    let text: String?

    var body: some View {
        if let text {
            Text(verbatim: text)
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, theme.space5)
                .padding(.vertical, theme.space3)
                .ecGlass(.control, in: Capsule())
                .padding(.bottom, theme.bookBarHeight + theme.space3)
                .accessibilityIdentifier("book-notice")
        }
    }
}
