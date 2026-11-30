import SwiftUI

/// A second note (a library note or a project's Claude Code note), a project PDF or the read-only
/// AI Doc, in the same right-hand slot as Draft/Polish/Live.
/// Notes remain independent documents: this pane owns its editor, undo stack and save debounce.
/// One view for the Mac (the side column of `MacShell`) and wide iOS (the iPad and the unfolded
/// iPhone Duo: the right half of the split's detail, `IPadDetailColumn`).
struct BesidePane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        // The read-only AI Doc follows its file (Claude wrote a new version).
        let shown = model.besideDocument.flatMap { model.snapshot.projectDocuments[$0.target]?.content }
        BesideColumn(title: model.besideTitle, detail: model.besideDetail, showsSwap: model.besidePath != nil,
                     swap: model.swapBeside,
                     find: model.besidePDF == nil ? nil : {
                         if model.besidePDFSearch.isPresented { model.besidePDFSearch.dismiss() }
                         else { model.besidePDFSearch.present() }
                     },
                     close: model.closeBeside) {
            if let item = model.besidePDF, let url = model.libraryFileURL(item.target) {
                PDFPreview(url: url, path: item.target, title: item.title, search: model.besidePDFSearch)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MarkdownEditor(controller: model.besideEditor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: shown) { model.reloadBesideDocument() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open Beside")
    }
}

/// The real Open Beside chrome, split out so its offscreen snapshot needs no library access.
struct BesideColumn<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    var detail: String?
    var showsSwap = false
    var swap: () -> Void = {}
    var find: (() -> Void)?
    var close: (() -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            BesideHeader(title: title, detail: detail, showsSwap: showsSwap, swap: swap, find: find, close: close)
            content()
        }
        .background(theme.mainBg.color)
    }
}

/// Open Beside's title row and rule: the document's title, then Swap (two notes only) and Close.
/// With no `close` it is the left note's matching row on iOS (no controls, the same height, so
/// both texts start level).
struct BesideHeader: View {
    @Environment(\.theme) private var theme
    let title: String
    /// Whose a read-only document is (“Written by Claude · read-only”), muted after the title.
    var detail: String?
    var showsSwap = false
    var swap: () -> Void = {}
    var find: (() -> Void)?
    var close: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.space3) {
                Text(verbatim: title.isEmpty ? "Untitled" : title)
                    .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(verbatim: detail)
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                        .lineLimit(1)
                }
                Spacer(minLength: theme.space3)
                if let close { controls(close) }
            }
            #if os(macOS)
            .padding(.leading, theme.space5)
            .padding(.trailing, theme.drawerInset)
            .padding(.vertical, theme.space4)
            #else
            .frame(minHeight: theme.besideHeaderHeight)
            .padding(.horizontal, theme.space5)
            .padding(.vertical, theme.space2)
            #endif
            theme.mdHr.color.frame(height: theme.notePanelDividerWidth)
        }
        .background(theme.mainBg.color)
    }

    @ViewBuilder
    private func controls(_ close: @escaping () -> Void) -> some View {
        #if os(macOS)
        if let find {
            TitleIcon(symbol: "magnifyingglass", label: "Find in PDF", help: "Find in PDF (⌘F)", action: find)
                .accessibilityIdentifier("beside-pdf-find")
        }
        if showsSwap {
            Button("Swap", action: swap)
                .buttonStyle(.plain)
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textMuted.color)
                .frame(height: theme.titleIconSize)
                .help("Exchange the left and right notes")
        }
        TitleIcon(symbol: "xmark", label: "Close Open Beside", help: "Close Open Beside", action: close)
        #else
        // iOS: labeled buttons, as the toolbar's Edit, Mark Up and Claude are.
        if let find {
            Button("Find", action: find)
                .secondaryAction()
                .accessibilityHint("Searches text inside this PDF")
                .accessibilityIdentifier("beside-pdf-find")
        }
        if showsSwap {
            Button("Swap", action: swap)
                .secondaryAction()
                .accessibilityHint("Exchanges the left and right notes")
        }
        Button("Close", action: close)
            .secondaryAction()
            .accessibilityHint("Closes the note beside")
        #endif
    }
}
