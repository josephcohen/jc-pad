import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Settings › Writing › Text: the editor's face, size and spacing (`TypographyPreferences`),
/// applied to the open note as they change, with a live preview drawn by the real
/// highlighter and layout manager. Mac and iOS share it.
struct TextSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    static let footer = "Applies to every note. Menus and the sidebar stay in Helvetica Neue."

    /// The faces this device has, plus the saved one should it be missing (it falls back to Helvetica Neue).
    private var fonts: [TypographyPreferences.EditorFont] {
        let available = Theme.availableEditorFonts
        return available.contains(model.typography.font) ? available : available + [model.typography.font]
    }

    var body: some View {
        let prefs = Binding(get: { model.typography }, set: { model.typography = $0 })
        Section {
            Picker("Font", selection: prefs.font) {
                ForEach(fonts) { Text($0.label).tag($0) }
            }
            LabeledContent("Size") {
                HStack(spacing: theme.space4) {
                    Slider(value: prefs.size, in: TypographyPreferences.sizeRange, step: 1)
                        .accessibilityLabel("Size")
                    Text("\(Int(model.typography.size)) pt")
                        .monospacedDigit()
                        .foregroundStyle(theme.textMuted.color)
                        .frame(minWidth: theme.space8, alignment: .trailing)
                    Stepper("Size", value: prefs.size, in: TypographyPreferences.sizeRange, step: 1)
                        .labelsHidden()
                }
            }
            LabeledContent("Line spacing") {
                VStack(spacing: theme.space1) {
                    Slider(value: prefs.lineSpacing, in: TypographyPreferences.lineSpacingRange,
                           step: TypographyPreferences.lineSpacingStep)
                        .accessibilityLabel("Line spacing")
                        .accessibilityValue(String(format: "%.2f", model.typography.lineSpacing))
                    SliderStops(stops: TypographyPreferences.lineSpacingStops,
                                range: TypographyPreferences.lineSpacingRange) { prefs.wrappedValue.lineSpacing = $0 }
                }
            }
            Picker("Paragraph spacing", selection: prefs.paragraphSpacing) {
                ForEach(TypographyPreferences.ParagraphSpacing.allCases) { Text($0.label).tag($0) }
            }
            Picker("Blank line height", selection: prefs.blankLine) {
                ForEach(TypographyPreferences.BlankLineHeight.allCases) { Text($0.label).tag($0) }
            }
            Picker("Line width", selection: prefs.lineWidth) {
                ForEach(TypographyPreferences.LineWidth.allCases) { Text($0.label).tag($0) }
            }
            Picker("Heading size", selection: prefs.headingSize) {
                ForEach(TypographyPreferences.HeadingSize.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Smart punctuation", isOn: prefs.smartPunctuation)
            Toggle("Optical margins", isOn: prefs.opticalMargins)
            TypographyPreview(theme: Theme.standard.with(model.typography))
                .accessibilityLabel("Preview")
            Button("Reset to Defaults") { model.typography = .default }
                .disabled(model.typography == .default)
        } header: {
            Text("Text")
        } footer: {
            Text(Self.footer)
                .foregroundStyle(theme.textMuted.color)
        }
    }
}

/// Clickable labels under a slider at their values' places (the first leading-aligned,
/// the last trailing-aligned, the rest in proportion between).
struct SliderStops: View {
    @Environment(\.theme) private var theme
    let stops: [(label: String, value: CGFloat)]
    let range: ClosedRange<CGFloat>
    let select: (CGFloat) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ForEach(stops.indices, id: \.self) { i in
                    let stop = stops[i]
                    let f = (stop.value - range.lowerBound) / (range.upperBound - range.lowerBound)
                    Button(stop.label) { select(stop.value) }
                        .buttonStyle(.plain)
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                        .fixedSize()
                        .alignmentGuide(.leading) { d in d.width * f - geo.size.width * f }
                }
            }
        }
        .frame(height: theme.uiSizeSm + theme.space3)
    }
}

/// A short sample (heading, body, list item, quote) set by the real editor stack.
struct TypographyPreview: View {
    let theme: Theme

    static let sample = """
    ## A heading
    Body text in the face, size and spacing you chose. It runs long enough to wrap onto a second line.
    - A list item
    > A quote, set off by its rule.
    """

    var body: some View {
        PreviewText(theme: theme)
            .padding(.vertical, theme.space3)
    }
}

/// The preview's text view: `MarkdownTextStorage` + `MarkdownLayoutManager`, read-only, as tall as its text.
private final class PreviewStack {
    let storage: MarkdownTextStorage
    let layout: MarkdownLayoutManager
    let container: NSTextContainer
    var typography: TypographyPreferences

    init(theme: Theme) {
        storage = MarkdownTextStorage(highlighter: MarkdownHighlighter(theme: theme))
        layout = MarkdownLayoutManager(theme: theme)
        container = NSTextContainer(size: CGSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        typography = theme.typography
        storage.load(TypographyPreview.sample)
    }

    func update(_ theme: Theme) {
        guard theme.typography != typography else { return }
        typography = theme.typography
        layout.theme = theme
        storage.replaceHighlighter(MarkdownHighlighter(theme: theme))
    }

    /// The text's height at `width`.
    func height(width: CGFloat) -> CGFloat {
        let old = container.size
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let h = layout.usedRect(for: container).height
        container.size = old
        return ceil(h)
    }

    static func width(_ proposal: ProposedViewSize) -> CGFloat {
        guard let w = proposal.width, w.isFinite, w > 0 else { return 400 }
        return w
    }
}

#if os(macOS)
private struct PreviewText: NSViewRepresentable {
    let theme: Theme

    func makeCoordinator() -> PreviewStack { PreviewStack(theme: theme) }

    func makeNSView(context: Context) -> NSTextView {
        let tv = NSTextView(frame: .zero, textContainer: context.coordinator.container)
        tv.isEditable = false
        tv.isSelectable = false
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        return tv
    }

    func updateNSView(_ tv: NSTextView, context: Context) {
        context.coordinator.update(theme)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        let width = PreviewStack.width(proposal)
        return CGSize(width: width, height: context.coordinator.height(width: width))
    }
}
#else
private struct PreviewText: UIViewRepresentable {
    let theme: Theme

    func makeCoordinator() -> PreviewStack { PreviewStack(theme: theme) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView(frame: .zero, textContainer: context.coordinator.container)
        tv.isEditable = false
        tv.isSelectable = false
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.update(theme)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = PreviewStack.width(proposal)
        return CGSize(width: width, height: context.coordinator.height(width: width))
    }
}
#endif
