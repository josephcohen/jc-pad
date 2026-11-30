#if os(iOS)
import SwiftUI

/// Mark Up on the live editor's bar (iPhone, iPad): Done, the title and “…” (Save PDF to…, Share,
/// Delete Markup), in place of the note's own toolbar. The marks are the note's, saved as they are
/// drawn, so leaving discards nothing; Done hands the pen marks to Claude (2026-11-17: the bar's
/// Revise with Claude went, a text item the Duo's vertical bar could not draw). While the floating tool picker
/// sits over the top bar the trailing actions move to the bottom bar (`ToolPickerPlacement`); the
/// iPhone Duo's narrow vertical bar folds them into the system More.
struct MarkupOverlayToolbar: ToolbarContent {
    let model: AppModel
    /// The split's detail (iPad, the Duo's inner display) draws no navigation title in its bar:
    /// "Mark Up" goes in the middle itself. The phone's stack shows its navigation title.
    var showsTitle = false
    /// The bar is the folding iPhone's vertical one (landscape, `MarkupDonePlacement`): Done is the
    /// checkmark right under “…” there (2026-11-17, Eddie: “the done button should be in side bar
    /// under the three dots”); a text item leading had no place in it.
    var verticalBar = false

    var body: some ToolbarContent {
        if !verticalBar {
            ToolbarItem(placement: .cancellationAction) { MarkupOverlayDoneButton(model: model, glyph: false) }
        }
        if showsTitle {
            ToolbarItem(placement: .principal) { MarkupOverlayTitle() }
        }
        ToolbarItem(placement: trailing(.primaryAction)) { MarkupOverlayMenu(model: model) }
        if verticalBar {
            ToolbarItem(placement: trailing(.primaryAction)) { MarkupOverlayDoneButton(model: model, glyph: true) }
        }
    }

    private func trailing(_ placement: ToolbarItemPlacement) -> ToolbarItemPlacement {
        model.markup.overlay?.pickerCoversTop == true ? .bottomBar : placement
    }
}

private struct MarkupOverlayTitle: View {
    @Environment(\.theme) private var theme

    var body: some View {
        Text(MarkUpToolbarButton.title)
            .font(theme.ui(theme.uiSize, .semibold))
            .foregroundStyle(theme.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("markup-title")
    }
}

/// Done: the marks are already saved to the note; the mode ends and Claude carries out the pen marks.
private struct MarkupOverlayDoneButton: View {
    let model: AppModel
    /// In the vertical bar: the checkmark (the bar draws a `Label`'s symbol), named “Done”.
    let glyph: Bool

    var body: some View {
        Button { model.doneMarkUp() } label: {
            if glyph { Label("Done", systemImage: MarkupDonePlacement.symbol) } else { Text("Done") }
        }
        .accessibilityIdentifier("markup-done")
    }
}

/// Where Mark Up's Done goes (2026-11-17): the folding iPhone's vertical bar in landscape draws
/// only items with a symbol, so Done, a text item, had no place there; it is the checkmark right
/// under “…” in that bar. Elsewhere (a horizontal bar) it keeps its place. Pure.
enum MarkupDonePlacement {
    static let symbol = "checkmark"

    /// The bar is vertical: a phone wider than tall (the rule `NoteBarTitles` follows).
    static func verticalBar(pad: Bool, size: CGSize) -> Bool {
        size.width > 0 && !NoteBarTitles.shown(pad: pad, size: size)
    }
}

/// Save PDF to… and Share export the note with its marks; Delete Markup (asked first) removes
/// the marks from the note.
private struct MarkupOverlayMenu: View {
    let model: AppModel

    var body: some View {
        Menu {
            Button("Save PDF to…") { model.saveMarkUpPDF() }
                .accessibilityIdentifier("markup-save-pdf-to")
            Button("Share") { model.shareMarkUp() }
                .accessibilityIdentifier("markup-share")
            Divider()
            Button("Delete Markup", role: .destructive) { model.markup.overlay?.confirmsDelete = true }
                .accessibilityIdentifier("markup-delete")
                .disabled(model.markup.overlay?.isSaved != true && model.markup.overlay?.hasInk != true)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("More Actions")
        .accessibilityIdentifier("markup-menu")
        .disabled(model.markup.overlay?.isPreparing == true)
        .confirmationDialog("Delete the marks on this note?", isPresented: confirmsDelete, titleVisibility: .visible) {
            Button("Delete Markup", role: .destructive) { model.deleteMarkUp() }
            Button("Keep Marks", role: .cancel) { model.markUpSheetClosed() }
        } message: {
            Text("The note's text stays as it is.")
        }
    }

    private var confirmsDelete: Binding<Bool> {
        Binding(get: { model.markup.overlay?.confirmsDelete == true },
                set: { if !$0 { model.markup.overlay?.confirmsDelete = false } })
    }
}

/// Over the note while marking up (never moving it): the first-use Pencil hint, then "Saved to …"
/// after Save PDF to….
struct MarkupOverlayNotices: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @AppStorage(AppModel.markupHintSeenKey) private var hintSeen = false

    var body: some View {
        VStack(spacing: theme.space3) {
            if !hintSeen {
                MarkupPencilHint(note: true)
                    .padding(theme.space4)
                    .frame(maxWidth: theme.markupReviewPanelWidth + theme.space8)
                    .ecGlass(.control, in: RoundedRectangle(cornerRadius: theme.glassBlockRadius))
                    .onTapGesture { hintSeen = true }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Dismisses the hint")
                    .accessibilityIdentifier("markup-pencil-hint")
            }
            if let id = model.markup.overlay?.package.id { AnnotatorSavedNotice(packageID: id) }
        }
        .padding(.top, theme.space3)
        .padding(.horizontal, theme.space4)
    }
}

/// The mode's sheets and errors, presented from the root: Save PDF to…'s picker, Share's sheet.
struct MarkupOverlayPresentations: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { model.markup.overlay?.savingPDF }, set: { model.markup.overlay?.savingPDF = $0 }),
                   onDismiss: { model.markUpSheetClosed() }) { package in
                MarkupSavePDFSheet(package: package)
            }
            .sheet(item: Binding(get: { model.markup.overlay?.share.map(AppModel.ExportShare.init(url:)) },
                                 set: { if $0 == nil { model.markup.overlay?.share = nil } }),
                   onDismiss: { model.markUpSheetClosed() }) { share in
                ShareSheet(url: share.url)
            }
            .alert("Couldn't Save Markup", isPresented: Binding(get: { model.markup.overlay?.error != nil },
                                                               set: { if !$0 { model.markup.overlay?.error = nil } })) {
                Button("OK", role: .cancel) { model.markUpSheetClosed() }
            } message: {
                Text(model.markup.overlay?.error ?? "")
            }
    }
}
#endif
