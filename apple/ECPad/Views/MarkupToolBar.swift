import SwiftUI

/// The markup bar (2026-11-18, Eddie: “for marking up documents, i want them to be like clean
/// shot”): the same on the Mac, iPhone and iPad. Select · Box · Circle · Line · Arrow · Text ·
/// Number · Pen · Highlighter, a hairline, then Colour and Size (and Delete while marks are
/// selected). Every item is its symbol with its name under it; the chosen tool gets the selected
/// fill. Monochrome but for the colour swatch. On the Mac it runs across the top of the markup
/// view; on iPhone and iPad it is a glass strip that scrolls sideways when it does not fit,
/// keeping the chosen tool in view.
struct MarkupToolBar: View {
    @Environment(\.theme) private var theme
    let settings: MarkupToolSettings
    /// Marks are selected: Delete shows, and Colour and Size restyle them.
    var hasSelection = false
    var choose: (MarkupTool) -> Void = { _ in }
    var chooseColor: (MarkupColor) -> Void = { _ in }
    var chooseSize: (MarkupSize) -> Void = { _ in }
    var delete: () -> Void = {}
    /// The one selected mark is a text box: Edit Text shows.
    var editText: (() -> Void)?
    @State private var showsColors = false
    @State private var showsSizes = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: theme.markupToolGap) {
                    ForEach(MarkupTool.allCases, id: \.self) { tool in
                        item(tool.title, symbol: tool.symbol, selected: settings.tool == tool) { choose(tool) }
                            .id(tool)
                            .accessibilityIdentifier("markup-tool-\(tool.rawValue)")
                    }
                    Rectangle().fill(theme.mdHr.color)
                        .frame(width: theme.selectionBarSeparatorWidth, height: theme.markupToolBarHeight - theme.space4)
                        .padding(.horizontal, theme.space1)
                        .accessibilityHidden(true)
                    colorMenu
                    sizeMenu
                    if let editText {
                        item("Edit Text", symbol: "character.cursor.ibeam", selected: false, action: editText)
                            .accessibilityIdentifier("markup-tool-edit-text")
                    }
                    if hasSelection {
                        item("Delete", symbol: "trash", selected: false, action: delete)
                            .accessibilityIdentifier("markup-tool-delete")
                    }
                }
                .padding(.horizontal, theme.space2)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(settings.tool, anchor: .center) }
            .onChange(of: settings.tool) { _, tool in withAnimation { proxy.scrollTo(tool) } }
        }
        .frame(height: theme.markupToolBarHeight)
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Markup tools")
    }

    private func item(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            label(title) {
                Image(systemName: symbol).font(.system(size: theme.markupToolSymbolSize))
            }
            .background {
                if selected { RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.editorSelection.color) }
            }
        }
        .focusable(false)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(title)
    }

    private func label<Glyph: View>(_ title: String, @ViewBuilder glyph: () -> Glyph) -> some View {
        VStack(spacing: theme.space1) {
            glyph().frame(height: theme.markupToolSymbolSize + theme.space1)
            Text(verbatim: title)
                .font(theme.ui(theme.markupToolLabelSize))
                .lineLimit(1)
                .fixedSize()
        }
        .foregroundStyle(theme.iconFg.color)
        .frame(minWidth: theme.markupToolButtonWidth, minHeight: theme.markupToolBarHeight - theme.space2)
        .contentShape(Rectangle())
    }

    // Colour and Size open a small popover of labeled choices (a menu can't draw the swatch or
    // the bar's two-line label on the Mac).
    private var colorMenu: some View {
        Button { showsColors = true } label: { label("Colour") { swatch(settings.color) } }
            .focusable(false)
            .help("Colour")
            .accessibilityLabel("Colour")
            .accessibilityValue(settings.color.title)
            .accessibilityIdentifier("markup-tool-colour")
            .popover(isPresented: $showsColors) {
                choices(MarkupColor.allCases, selected: settings.color, title: \.title) { color in
                    swatch(color)
                } choose: { color in
                    chooseColor(color)
                    showsColors = false
                }
            }
    }

    private var sizeMenu: some View {
        Button { showsSizes = true } label: {
            label("Size") { Image(systemName: "lineweight").font(.system(size: theme.markupToolSymbolSize)) }
        }
        .focusable(false)
        .help("Size")
        .accessibilityLabel("Size")
        .accessibilityValue(settings.size.title)
        .accessibilityIdentifier("markup-tool-size")
        .popover(isPresented: $showsSizes) {
            choices(MarkupSize.allCases, selected: settings.size, title: \.title) { size in
                Capsule().fill(theme.iconFg.color)
                    .frame(width: theme.markupSwatchSize * 1.5, height: size.strokeWidth / Theme.markupStrokeWidths[2] * theme.markupSwatchSize / 2)
                    .frame(width: theme.markupSwatchSize * 1.5, height: theme.markupSwatchSize)
            } choose: { size in
                chooseSize(size)
                showsSizes = false
            }
        }
    }

    /// A popover's labeled rows, the current one checked.
    private func choices<Choice: Hashable, Mark: View>(_ all: [Choice], selected: Choice, title: KeyPath<Choice, String>,
                                                       @ViewBuilder mark: @escaping (Choice) -> Mark,
                                                       choose: @escaping (Choice) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(all, id: \.self) { choice in
                Button { choose(choice) } label: {
                    HStack(spacing: theme.space3) {
                        mark(choice)
                        Text(verbatim: choice[keyPath: title]).foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: theme.space4)
                        Image(systemName: "checkmark").opacity(choice == selected ? 1 : 0)
                            .foregroundStyle(theme.iconFg.color)
                            .accessibilityHidden(true)
                    }
                    .font(theme.ui(theme.uiSize))
                    .padding(.horizontal, theme.space4)
                    .frame(minHeight: theme.minimumHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice[keyPath: title])
                .accessibilityAddTraits(choice == selected ? [.isSelected] : [])
            }
        }
        .padding(.vertical, theme.space2)
        .frame(minWidth: theme.markupToolButtonWidth * 3)
        .presentationCompactAdaptation(.popover)
    }

    private func swatch(_ color: MarkupColor) -> some View {
        Circle()
            .fill(Color(MarkupPaperColor.platform(color.hex)))
            .overlay { Circle().strokeBorder(theme.mdHr.color, lineWidth: theme.glassBorderWidth) }
            .frame(width: theme.markupSwatchSize, height: theme.markupSwatchSize)
    }
}

/// A markup colour as the platform's colour (the swatch; PencilKit's ink).
enum MarkupPaperColor {
    static func platform(_ hex: UInt32) -> PlatformColor {
        PlatformColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                      blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}
