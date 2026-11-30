import SwiftUI

/// Kept independent of the native views so every reason to suppress the bar is testable.
struct SelectionBarVisibility {
    var selectionLength: Int
    var settled: Bool
    var dragging = false
    var focusMode = false
    var tableEditing = false
    var popoverOpen = false
    var systemMenuOpen = false

    var isVisible: Bool {
        selectionLength > 0 && settled && !dragging && !focusMode && !tableEditing && !popoverOpen && !systemMenuOpen
    }
}

enum SelectionBarPlacement {
    /// Text-view coordinates on both platforms are flipped (y grows down).
    static func frame(anchor: CGRect, viewport: CGRect, size: CGSize, gap: CGFloat) -> CGRect {
        let width = min(size.width, viewport.width)
        let x = min(max(viewport.minX, anchor.midX - width / 2), viewport.maxX - width)
        let above = anchor.minY - gap - size.height
        let y = above >= viewport.minY ? above : anchor.maxY + gap
        return CGRect(x: x, y: min(max(viewport.minY, y), viewport.maxY - size.height), width: width, height: size.height)
    }
}

enum SelectionBarAction {
    /// `highlight`: the note's stored Highlight, or Remove Highlight inside one (2026-11-12; never `==…==`).
    case comment, heading(Int), inline(String), list(MarkdownFormat.ListKind), link, highlight
}

struct SelectionBarState {
    var heading = 0
    var activeMarkers: Set<String> = []
    /// The selection is in a stored highlight (the Highlight button reads pressed: Remove Highlight).
    var highlighted = false

    init(heading: Int = 0, activeMarkers: Set<String> = [], highlighted: Bool = false) {
        self.heading = heading
        self.activeMarkers = activeMarkers
        self.highlighted = highlighted
    }

    init(text: NSString, selection: NSRange, highlighted: Bool = false) {
        heading = MarkdownFormat.headingLevel(in: text, selection: selection)
        activeMarkers = Set([MarkdownFormat.bold, MarkdownFormat.italic, MarkdownFormat.strike, MarkdownFormat.code].filter {
            MarkdownFormat.inlineActive($0, in: text, selection: selection)
        })
        self.highlighted = highlighted
    }
}

struct SelectionBar: View {
    @Environment(\.theme) private var theme
    let state: SelectionBarState
    let canComment: Bool
    let perform: (SelectionBarAction) -> Void

    var body: some View {
        // On a narrow phone the row scrolls horizontally, preserving readable controls.
        ScrollView(.horizontal) {
            HStack(spacing: theme.space1) {
                button("Comment", symbol: "text.bubble", action: .comment).disabled(!canComment)
                separator
                Menu {
                    Button("Text") { perform(.heading(0)) }
                    ForEach(1...3, id: \.self) { level in
                        Button("Heading \(level)") { perform(.heading(level)) }
                    }
                } label: {
                    HStack(spacing: theme.space1) {
                        Text(state.heading == 0 ? "Aa" : "Heading \(state.heading)")
                        Image(systemName: "chevron.down").font(theme.ui(theme.uiSizeXs))
                    }
                    .frame(width: theme.selectionBarStyleWidth, height: theme.selectionBarHeight)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Text style")
                .focusable(false)
                .accessibilityValue(state.heading == 0 ? "Text" : "Heading \(state.heading)")
                separator
                inline("Bold", symbol: "bold", marker: MarkdownFormat.bold)
                inline("Italic", symbol: "italic", marker: MarkdownFormat.italic)
                inline("Strikethrough", symbol: "strikethrough", marker: MarkdownFormat.strike)
                inline("Code", symbol: "curlybraces", marker: MarkdownFormat.code)
                separator
                button(state.highlighted ? "Remove Highlight" : "Highlight", symbol: "highlighter", action: .highlight,
                       selected: state.highlighted)
                separator
                Menu {
                    ForEach(MarkdownFormat.ListKind.allCases, id: \.self) { kind in
                        Button(kind.rawValue) { perform(.list(kind)) }
                    }
                } label: {
                    HStack(spacing: theme.space1) {
                        Image(systemName: "list.bullet")
                        Image(systemName: "chevron.down").font(theme.ui(theme.uiSizeXs))
                    }
                    .frame(width: theme.selectionBarListWidth, height: theme.selectionBarHeight)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("List style")
                .focusable(false)
                separator
                button("Link", symbol: "link", action: .link)
            }
            .padding(.horizontal, theme.space2)
        }
        .scrollIndicators(.hidden)
        .frame(height: theme.selectionBarHeight)
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.iconFg.color)
        .buttonStyle(.plain)
        .menuStyle(.borderlessButton)
        #if os(macOS)
        .menuIndicator(.hidden)
        #endif
        .ecGlass(.control, in: RoundedRectangle(cornerRadius: theme.drawerRowRadius), floating: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selection formatting toolbar")
    }

    private var separator: some View {
        Rectangle().fill(theme.mdHr.color)
            .frame(width: theme.selectionBarSeparatorWidth, height: theme.selectionBarSeparatorHeight)
            .accessibilityHidden(true)
    }

    private func inline(_ label: String, symbol: String, marker: String) -> some View {
        button(label, symbol: symbol, action: .inline(marker), selected: state.activeMarkers.contains(marker))
    }

    private func button(_ label: String, symbol: String, action: SelectionBarAction, selected: Bool = false) -> some View {
        Button { perform(action) } label: {
            Image(systemName: symbol)
                .frame(width: theme.selectionBarButtonWidth, height: theme.selectionBarHeight - theme.space2)
                .background {
                    if selected { RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.editorSelection.color) }
                }
                .contentShape(Rectangle())
        }
        .focusable(false)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(label)
    }
}
