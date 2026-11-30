import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Passages highlighted in notes (a selection, or the highlighter in Mark Up), PDFs and books,
/// newest source first: each source's title (tap: the note, or the PDF in the annotator on iPhone
/// and iPad), then its passages, each opening at its place. Mac and iPad show it in place of the
/// note; the iPhone pushes it. Each part is its own view so the iPad's detail keeps a shallow
/// Debug stack. (A project's highlights are its own editable page, `ProjectHighlightsPage`.)
struct HighlightsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BackToNoteButton()
                HighlightsPageHeader()
                ForEach(HighlightSource.group(model.highlights.items)) { source in
                    HighlightSourceSection(source: source)
                        .padding(.top, theme.insightsSectionGap)
                }
            }
            .frame(maxWidth: theme.insightsMeasure, alignment: .leading)
            .padding(.horizontal, theme.space6)
            .padding(.top, topInset)
            .padding(.bottom, theme.space8)
            .frame(maxWidth: .infinity)
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(theme.mainBg.color)
        .navigationTitle("Highlights")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Highlights")
        .accessibilityIdentifier("highlights-page")
    }

    private var topInset: CGFloat {
        #if os(macOS)
        theme.titleBarHeight + theme.space6
        #else
        theme.space5
        #endif
    }
}

/// One source's highlights: a note (every copy made of it) or one imported PDF. Pure.
struct HighlightSource: Identifiable, Equatable {
    var id: String
    var highlights: [Highlight]

    var first: Highlight { highlights[0] }

    /// Sources in the order their newest highlight comes (`items` is newest first); each keeps
    /// that order inside.
    static func group(_ items: [Highlight]) -> [HighlightSource] {
        var result: [HighlightSource] = []
        var index: [String: Int] = [:]
        for highlight in items {
            let key = highlight.notePath.map { "note:\($0)" } ?? "document:\(highlight.packageID)"
            if let at = index[key] { result[at].highlights.append(highlight) }
            else {
                index[key] = result.count
                result.append(HighlightSource(id: key, highlights: [highlight]))
            }
        }
        return result
    }

    /// Under a highlight whose words are no longer in its note.
    static let orphanNote = "No longer in the note"

    /// A passage's quiet line: the day it was marked, and the page of a PDF.
    static func footer(_ highlight: Highlight) -> String {
        let date = highlight.created.formatted(date: .abbreviated, time: .omitted)
        if highlight.isBook { return highlight.chapter.map { "\(date) · \($0)" } ?? date }
        return highlight.isDocument ? "\(date) · p. \(highlight.page + 1)" : date
    }
}

private struct HighlightsPageHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            HStack(alignment: .center, spacing: theme.space2) {
                Text("Highlights")
                    .font(theme.ui(theme.insightsDateSize, .bold))
                    .tracking(-0.45)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: theme.space2)
                HighlightsMoreMenu()
            }
            Text("Passages you highlighted in your notes, in Mark Up and in your books.")
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
            if let notice = model.highlightNotes.notice {
                Text(verbatim: notice)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .accessibilityIdentifier("highlights-notice")
            }
        }
    }
}

/// The page's “…”: Save All to Highlights Folder (every highlight not yet in its note there).
private struct HighlightsMoreMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        Menu {
            Button("Save All to Highlights Folder", systemImage: "folder.badge.plus") { model.saveAllHighlightsToFolder() }
                .accessibilityIdentifier("highlights-save-all")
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
        .disabled(!model.isUsable)
        .help("More")
        .accessibilityLabel("More")
        .accessibilityIdentifier("highlights-more")
    }
}

private struct HighlightSourceSection: View {
    @Environment(\.theme) private var theme
    let source: HighlightSource

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space5) {
            HighlightSourceHeader(highlight: source.first)
            ForEach(source.highlights) { highlight in
                HighlightQuoteRow(highlight: highlight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The source's title; a tap opens it. A source that is gone says so.
private struct HighlightSourceHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let highlight: Highlight

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space1) {
            HighlightTapTarget(enabled: model.canOpenHighlight(highlight),
                               hint: highlight.isBook ? "Opens the book" : highlight.isDocument ? "Opens the PDF" : "Opens the note") {
                model.openHighlight(highlight)
            } label: {
                Text(verbatim: model.highlightTitle(highlight))
                    .font(theme.ui(theme.insightsSectionSize, .medium))
            }
            .accessibilityAddTraits(.isHeader)
            Text(verbatim: subtitle)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
        }
    }

    private var subtitle: String {
        if !model.highlightSourceExists(highlight) { return "No longer in your library" }
        if highlight.isBook { return "Book" }
        return highlight.isDocument ? "PDF" : "Note"
    }
}

/// One passage as body text with a highlighter's gray behind it, and its date.
private struct HighlightQuoteRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let highlight: Highlight

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            HighlightTapTarget(enabled: model.canOpenHighlight(highlight), hint: "Opens this passage in its source") {
                model.openHighlight(highlight)
            } label: {
                Text(marked)
                    .font(theme.ui(theme.editorSize))
                    .lineSpacing(theme.space2)
            }
            Text(verbatim: footer)
                .font(theme.ui(theme.uiSizeSm))
                .foregroundStyle(theme.textMuted.color)
        }
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") { copy() }
            Button("Remove Highlight", systemImage: "trash", role: .destructive) { model.removeHighlight(highlight) }
        }
    }

    /// The date (and page); a selection's highlight whose words are gone from its note says so
    /// (it is kept until removed here).
    private var footer: String {
        let footer = HighlightSource.footer(highlight)
        return model.isOrphanedHighlight(highlight) ? footer + " · " + HighlightSource.orphanNote : footer
    }

    private var marked: AttributedString {
        // A table's rows as written; a picture by its title (2026-11-12, `HighlightContent`).
        var text = AttributedString(HighlightContent(highlight.quote).plain)
        text.backgroundColor = theme.mdHighlightBg.color
        return text
    }

    private func copy() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(highlight.quote, forType: .string)
        #else
        UIPasteboard.general.string = highlight.quote
        #endif
    }
}

/// A plain tap target, or the same content unstyled when there is nothing to open (no dimming).
private struct HighlightTapTarget<Label: View>: View {
    let enabled: Bool
    let hint: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        if enabled {
            Button(action: action) { content }
                .buttonStyle(.plain)
                .accessibilityHint(hint)
        } else {
            content
        }
    }

    private var content: some View {
        label()
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }
}
