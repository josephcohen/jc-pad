import SwiftUI

/// Add to…'s picker (2026-11-12, `AddToAppModel.swift`): the places that apply, in order (this
/// project's Highlights page, its My Doc, the note open beside, the last one added to, a new
/// note), then any note through the note picker. One tap adds; nothing else changes.
struct AddToSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let request: AddToRequest
    @State private var choosingNote = false

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            Text("Add to")
                .font(theme.ui(theme.uiSize, .semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, theme.space1)
            ForEach(request.destinations) { destination in
                AddToRow(title: destination.title, subtitle: destination.subtitle, symbol: symbol(destination.kind)) {
                    model.addSelection(request, to: destination)
                }
            }
            AddToRow(title: "Any Note…", subtitle: "Choose a note", symbol: "doc.text.magnifyingglass") { choosingNote = true }
                .accessibilityIdentifier("add-to-any-note")
            HStack {
                Spacer()
                Button("Cancel") { model.addToRequest = nil }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, theme.space2)
        }
        .font(theme.ui(theme.uiSize))
        .padding(theme.space5)
        .frame(minWidth: 320, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("add-to-sheet")
        .sheet(isPresented: $choosingNote) {
            NotePicker(folder: nil, title: "Add to Note", includesListed: true, onSelected: { path in
                model.addSelection(request, toNote: path)
            })
        }
    }

    private func symbol(_ kind: AddToDestination.Kind) -> String {
        switch kind {
        case .highlights: "highlighter"
        case .myDoc: "doc.text"
        case .beside: "rectangle.split.2x1"
        case .last: "clock.arrow.circlepath"
        case .newNote: "square.and.pencil"
        }
    }
}

private struct AddToRow: View {
    @Environment(\.theme) private var theme
    let title: String
    let subtitle: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.space3) {
                Image(systemName: symbol)
                    .foregroundStyle(theme.iconFg.color)
                    .frame(width: theme.drawerIconSize)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: title).foregroundStyle(theme.textPrimary.color)
                    Text(verbatim: subtitle).font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, theme.drawerRowPadX)
            .frame(maxWidth: .infinity, minHeight: theme.drawerRowHeightTouch, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(subtitle)")
    }
}

/// The quiet notice line over the note: Add to…'s “Added to …” and other confirmations (a few
/// seconds); while a new memo of the open note is being labelled, that status; and when Label New
/// Recordings Automatically found two voices but not his, “Two voices are in this recording.” with
/// Label Speakers… and a close button, kept until he acts or leaves the note (never timed).
struct AddToNotice: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if let notice = model.addToNotice {
            capsule(Text(verbatim: notice))
                .accessibilityIdentifier("add-to-notice")
                .allowsHitTesting(false)
        } else if model.autoLabelAskForOpenNote != nil {
            HStack(spacing: theme.space3) {
                Text(verbatim: AppModel.autoLabelAskLine)
                // The one action, drawn as a button so it reads as one.
                Button("Label Speakers…") { model.openAutoLabelAsk() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .font(theme.ui(theme.uiSizeSm, .semibold))
                    .accessibilityIdentifier("auto-label-ask")
                Button { model.dismissAutoLabelAsk() } label: {
                    Image(systemName: "xmark").font(theme.ui(theme.uiSizeSm))
                        .frame(minWidth: theme.minimumHitTarget, minHeight: theme.minimumHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .help("Close")
            }
            .modifier(Capsuled())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("auto-label-notice")
        } else if let status = model.autoLabelStatusForOpenNote {
            capsule(Text(verbatim: status))
                .accessibilityIdentifier("auto-label-status")
                .allowsHitTesting(false)
        }
    }

    private func capsule(_ text: Text) -> some View {
        text.modifier(Capsuled())
    }

    private struct Capsuled: ViewModifier {
        @Environment(\.theme) private var theme
        func body(content: Content) -> some View {
            content
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, theme.space4)
                .padding(.vertical, theme.space2)
                .ecGlass(.control, in: Capsule())
                .padding(.bottom, theme.space6)
        }
    }
}
