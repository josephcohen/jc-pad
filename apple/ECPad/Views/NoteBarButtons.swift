import Foundation
import SwiftUI

enum EditorFocusTarget {
    static func location(lastCaret: Int?, visibleRange: NSRange, textLength: Int) -> Int {
        min(max(lastCaret ?? NSMaxRange(visibleRange), 0), textLength)
    }

    static func endsEditingOnDrag(isFirstResponder: Bool, velocityY: CGFloat) -> Bool {
        isFirstResponder && velocityY > 0
    }
}

/// Where the note bar's actions carry their names (2026-11-14, the owner on the iPad's bare icons:
/// "confusing as hell"): the iPad, and the iPhone Duo unfolded in portrait, where the bar is
/// horizontal. Not the iPhone stack (glyphs), nor a wide phone in landscape, where the folding
/// iPhone's bar goes vertical and draws each item's symbol. Pure.
enum NoteBarTitles {
    static func shown(pad: Bool, size: CGSize) -> Bool { pad || size.height >= size.width }
}

#if os(iOS)
extension EnvironmentValues {
    /// The note bar titles its actions (`NoteBarTitles`), set on the split's note bar.
    @Entry var noteBarTitled = false
}

/// A note-bar action's label: the glyph on the iPhone stack; title and symbol where the bar is
/// horizontal and wide (`noteBarTitled`); else a `Label` (its symbol for a vertical bar). The bar
/// draws any `Label` as its glyph alone, whatever its style, so the titled form is a plain row.
struct NoteBarLabel: View {
    @Environment(\.phoneLayout) private var phoneLayout
    @Environment(\.noteBarTitled) private var titled
    @Environment(\.theme) private var theme
    let title: String
    let symbol: String

    var body: some View {
        if phoneLayout {
            Image(systemName: symbol)
        } else if titled {
            HStack(spacing: theme.space3) {
                Image(systemName: symbol)
                Text(title)
            }
        } else {
            Label(title, systemImage: symbol)
        }
    }
}

/// Done: only while the note is being edited (the keyboard up in either note, or the Pencil's
/// tools shown); it puts them away. There is no Edit (2026-11-20, Eddie on a bar of six unlabeled
/// icons: “Too much shit?”): a tap on the text starts editing.
struct NoteDoneButton: View {
    @Environment(AppModel.self) private var model

    static let title = "Done"
    static let symbol = "checkmark"
    static let identifier = "note-done"

    var body: some View {
        Button {
            model.doneEditingNote()
        } label: {
            NoteBarLabel(title: Self.title, symbol: Self.symbol)
        }
        .accessibilityLabel(Self.title)
        .accessibilityIdentifier(Self.identifier)
    }
}

/// The open note's bar on iPhone, iPad and the Duo: Done while editing, then Mark Up, Claude and
/// “…”. Settings is the sidebar's foot and Import to Annotate the Markup screen's (2026-11-20).
struct NoteBarItems: ToolbarContent {
    let model: AppModel
    let placement: ToolbarItemPlacement
    var titled = false

    var body: some ToolbarContent {
        if model.anyEditorIsFirstResponder {
            ToolbarItem(placement: placement) { NoteDoneButton().environment(\.noteBarTitled, titled) }
        }
        ToolbarItem(placement: placement) { MarkUpToolbarButton().environment(\.noteBarTitled, titled) }
        ToolbarItem(placement: placement) { ClaudePanelButton().environment(\.noteBarTitled, titled) }
        ToolbarItem(placement: placement) { NoteMoreMenu() }
    }
}

extension AppModel {
    /// Where the note's trailing actions go: the bottom bar while the Pencil's floating tool picker
    /// covers the top bar (`ToolPickerPlacement`), else `placement`.
    func noteActionPlacement(_ placement: ToolbarItemPlacement) -> ToolbarItemPlacement {
        handwriting.pickerCoversTop ? .bottomBar : placement
    }
}

/// Mark Up: the open note under a Pencil layer, with its saved marks; on iOS the only place it is
/// offered (the “…” menu's Share has no second copy). Icon-only on the phone layout, titled on iPad
/// (`NoteBarLabel`). A note with marks shows the filled symbol and says so.
struct MarkUpToolbarButton: View {
    @Environment(AppModel.self) private var model

    static let title = "Mark Up"
    static let symbol = "pencil.tip.crop.circle"
    /// The open note has marks (`AppModel.openNoteHasMarkup`).
    static let markedSymbol = "pencil.tip.crop.circle.fill"
    static let markedValue = "Has marks"

    var body: some View {
        let marked = model.openNoteHasMarkup
        let symbol = marked ? Self.markedSymbol : Self.symbol
        Button {
            model.markUpCurrentNote()
        } label: {
            NoteBarLabel(title: Self.title, symbol: symbol)
        }
        .disabled(!model.canMarkUpCurrentNote)
        .accessibilityLabel(Self.title)
        .accessibilityValue(marked ? Self.markedValue : "")
        .accessibilityIdentifier(Self.title)
    }
}
#endif
