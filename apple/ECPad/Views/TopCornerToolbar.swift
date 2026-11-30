#if os(iOS)
import SwiftUI

/// The top-right corner's last item on iPhone, iPad and the Duo: the pen, whenever the detail
/// shows a PDF or a picture to draw on (2026-11-17, “also add the pen annotate icon”; a note's pen
/// is its own Mark Up, never a second one). 2026-11-20, Eddie on a note's bar of six unlabeled
/// icons (Edit, Mark Up, Claude, …, Import to Annotate, Settings): “Too much shit?”. Settings went
/// back to the sidebar's foot (as on the Mac), Import to Annotate to the Markup screen (the
/// sidebar's Markup row, always there on iOS), and Edit is gone (a tap on the text edits; Done
/// shows while editing, `NoteDoneButton`). With no note and no file, the trailing bar is empty
/// but for the screen's own actions (Home's Search, a list's New Note). Not while marking up
/// (Mark Up's own bar) or in Focus.
struct TopCornerItems: ToolbarContent {
    let model: AppModel
    /// The screen's trailing placement: the note's actions' (`noteActionPlacement`) where a note
    /// can be open, so the pen moves to the bottom bar with them while the Pencil's tool picker
    /// covers the top bar.
    let placement: ToolbarItemPlacement
    /// The detail's bar (the phone's pushed detail, the split's detail column): where a PDF or a
    /// picture can be on screen, so the pen can be.
    var detail = false
    /// The split's horizontal, wide bar titles the pen as it titles the note's Mark Up.
    var titled = false

    var body: some ToolbarContent {
        if model.showsTopCorner, detail, let file = model.penFile {
            if model.isViewingPDF {
                ToolbarItem(placement: placement) { PDFFindBarButton(model: model).environment(\.noteBarTitled, titled) }
            }
            ToolbarItem(placement: placement) { PenBarButton(model: model, file: file).environment(\.noteBarTitled, titled) }
        } else if model.showsTopCorner, detail, case .synthesis(let folder) = model.pdfShareTarget {
            ToolbarItem(placement: placement) { SharePDFBarButton(model: model, folder: folder).environment(\.noteBarTitled, titled) }
        }
    }
}

/// Share PDF on an open AI Doc (iPhone, iPad, Duo): the detail's trailing bar holds no note menu
/// while `SynthesisPreview` is shown, so Share PDF sits in the same top-right slot as a PDF's pen.
struct SharePDFBarButton: View {
    let model: AppModel
    let folder: String

    static let title = "Share PDF"
    static let symbol = "square.and.arrow.up"
    static let identifier = "top-bar-share-pdf"

    var body: some View {
        Button {
            model.shareProjectSynthesisPDF(folder)
        } label: {
            NoteBarLabel(title: Self.title, symbol: Self.symbol)
        }
        .disabled(!model.canShareProjectSynthesisPDF(folder) || model.pdfShare.isPreparing)
        .help(Self.title)
        .accessibilityLabel(Self.title)
        .accessibilityHint("Creates a PDF to share")
        .accessibilityIdentifier(Self.identifier)
    }
}

extension AppModel {
    /// The corner shows on every screen that has a bar, except while marking up and in Focus.
    var showsTopCorner: Bool { TopCorner.shows(markingUp: isMarkingUp, focus: isFocus) }
}

/// The corner's rule, pure.
enum TopCorner {
    static func shows(markingUp: Bool, focus: Bool) -> Bool { !markingUp && !focus }
}

/// The pen on a PDF or a picture (a project's or a folder's file in the detail): its markup with
/// its ink, else a copy to write on with Apple Pencil (a picture as a one-page PDF of it); the file
/// itself is never changed. Mark Up's own glyph and name, filled when the file has marks.
struct PenBarButton: View {
    let model: AppModel
    let file: ProjectItem

    static let identifier = "top-bar-mark-up"

    var body: some View {
        let marked = model.fileHasMarkup(file.target)
        Button {
            model.annotateProjectFile(file)
        } label: {
            NoteBarLabel(title: MarkUpToolbarButton.title, symbol: marked ? MarkUpToolbarButton.markedSymbol : MarkUpToolbarButton.symbol)
        }
        .disabled(!model.isUsable)
        .help(MarkUpToolbarButton.title)
        .accessibilityLabel(MarkUpToolbarButton.title)
        .accessibilityValue(marked ? MarkUpToolbarButton.markedValue : "")
        .accessibilityHint("Write on a copy with Apple Pencil")
        .accessibilityIdentifier(Self.identifier)
    }
}

/// Find within an open PDF (iPhone, iPad, Duo): sits beside Mark Up in the detail's top bar.
struct PDFFindBarButton: View {
    let model: AppModel

    static let title = "Find"
    static let symbol = "magnifyingglass"
    static let identifier = "top-bar-pdf-find"

    var body: some View {
        Button {
            if model.pdfSearch.isPresented { model.pdfSearch.dismiss() } else { model.pdfSearch.present() }
        } label: {
            NoteBarLabel(title: Self.title, symbol: Self.symbol)
        }
        .disabled(!model.isUsable)
        .help("Find in PDF")
        .accessibilityLabel("Find in PDF")
        .accessibilityHint("Searches text inside this PDF")
        .accessibilityIdentifier(Self.identifier)
    }
}

#endif
