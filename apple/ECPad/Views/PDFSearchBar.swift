import SwiftUI

/// Floating Find-in-PDF bar used across `PDFPreview` (`DetailColumn`, `BesidePane`),
/// `PaperAnnotatorView` (iOS), and `MacMarkupView` (macOS). Monochrome Helvetica Neue over
/// Liquid Glass, using `Theme` tokens only. Keyboard-first (`Return` next, `⇧Return` previous,
/// `Esc` close) with ≥ 44 pt touch targets on iOS and ≥ 28 pt pointer targets on macOS.
struct PDFSearchBar: View {
    @Environment(\.theme) private var theme
    @Bindable var controller: PDFSearchController
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: theme.space2) {
            Image(systemName: "magnifyingglass")
                .font(theme.glyph(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textMuted.color)
                .accessibilityHidden(true)

            TextField("Find in PDF", text: Binding(
                get: { controller.query },
                set: { controller.setQuery($0) }
            ))
            .textFieldStyle(.plain)
            .font(theme.ui(theme.uiSize))
            .foregroundStyle(theme.textPrimary.color)
            .focused($fieldFocused)
            #if os(iOS)
            .submitLabel(.search)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            #endif
            .onSubmit {
                if controller.matchCount == 0 && !controller.trimmedQuery.isEmpty {
                    controller.setQuery(controller.query, immediate: true)
                } else {
                    controller.next()
                }
            }
            .onKeyPress(.escape) {
                controller.dismiss()
                return .handled
            }
            .onKeyPress(phases: .down) { press in
                if press.key == .return && press.modifiers.contains(.shift) {
                    controller.previous()
                    return .handled
                }
                return .ignored
            }
            .accessibilityLabel("Find in PDF")
            .accessibilityIdentifier("pdf-search-field")

            if !controller.query.isEmpty {
                Button {
                    controller.setQuery("", immediate: true)
                    fieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(theme.glyph(theme.uiSizeSm, .regular))
                        .foregroundStyle(theme.textMuted.color)
                        .frame(minWidth: controlHitSize, minHeight: controlHitSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Clear Search")
                .accessibilityLabel("Clear Search")
                .accessibilityIdentifier("pdf-search-clear")
            }

            if !controller.statusText.isEmpty {
                Text(verbatim: controller.statusText)
                    .font(theme.ui(theme.uiSizeSm).monospacedDigit())
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityIdentifier("pdf-search-count")
            }

            Divider()
                .frame(height: 16)
                .accessibilityHidden(true)

            Button { controller.previous() } label: {
                Image(systemName: "chevron.up")
                    .font(theme.glyph(theme.uiSizeSm, .medium))
                    .frame(minWidth: controlHitSize, minHeight: controlHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle((controller.matchCount > 0 ? theme.iconFg : theme.textMuted).color)
            .disabled(controller.matchCount == 0)
            .help("Previous Match (⇧⌘G)")
            .accessibilityLabel("Previous Match")
            .accessibilityIdentifier("pdf-search-previous")

            Button { controller.next() } label: {
                Image(systemName: "chevron.down")
                    .font(theme.glyph(theme.uiSizeSm, .medium))
                    .frame(minWidth: controlHitSize, minHeight: controlHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle((controller.matchCount > 0 ? theme.iconFg : theme.textMuted).color)
            .disabled(controller.matchCount == 0)
            .help("Next Match (⌘G)")
            .accessibilityLabel("Next Match")
            .accessibilityIdentifier("pdf-search-next")

            #if os(iOS)
            Button("Done") { controller.dismiss() }
                .buttonStyle(.plain)
                .font(theme.ui(theme.uiSize, .medium))
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, theme.space2)
                .frame(minHeight: controlHitSize)
                .contentShape(Rectangle())
                .accessibilityLabel("Close Find")
                .accessibilityIdentifier("pdf-search-close")
            #else
            Button { controller.dismiss() } label: {
                Image(systemName: "xmark")
                    .font(theme.glyph(theme.uiSizeSm, .medium))
                    .frame(minWidth: controlHitSize, minHeight: controlHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.iconFg.color)
            .help("Close Find (Esc)")
            .accessibilityLabel("Close Find")
            .accessibilityIdentifier("pdf-search-close")
            #endif
        }
        .padding(.leading, theme.space4)
        .padding(.trailing, theme.space2)
        .padding(.vertical, theme.space1)
        .frame(maxWidth: theme.pdfSearchBarMaxWidth)
        .ecGlass(.control, in: RoundedRectangle(cornerRadius: theme.drawerRowRadius), floating: true)
        .onAppear { fieldFocused = true }
        .onChange(of: controller.focusToken) { fieldFocused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find in PDF")
        .accessibilityIdentifier("pdf-search-bar")
    }

    private var controlHitSize: CGFloat {
        #if os(iOS)
        44
        #else
        28
        #endif
    }
}
