import SwiftUI

/// Where the iPhone's floating mic sits (pure, tested): centred at the bottom over the empty
/// state, at the bottom trailing corner over an open note; hidden while the keyboard is up, while
/// the drawer is open or sliding, while the recording screen, Insights or Focus shows, and while
/// the app is locked or has no library.
enum FloatingMic {
    enum Placement: Equatable { case center, trailing }

    static func placement(usable: Bool, noteOpen: Bool, noteAtRestAtEnd: Bool,
                          keyboardUp: Bool, drawerVisible: Bool, covered: Bool) -> Placement? {
        guard usable, !keyboardUp, !drawerVisible, !covered else { return nil }
        guard !noteOpen || noteAtRestAtEnd else { return nil }
        return noteOpen ? .trailing : .center
    }

    static func isAtEnd(offsetY: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat,
                        topInset: CGFloat, bottomInset: CGFloat) -> Bool {
        let minimum = -topInset
        let maximum = max(minimum, contentHeight + bottomInset - viewportHeight)
        return maximum - offsetY <= 1
    }
}

/// The iPhone's one-tap mic: a 64 pt glass circle. A tap opens the recording screen already
/// recording (the destination by context); touch and hold offers the destinations first.
struct FloatingMicButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        Menu {
            Section("Record to") {
                ForEach(model.voiceDestinations, id: \.destination) { option in
                    Button(option.label) { model.recordVoiceMemo(to: option.destination) }
                }
            }
        } label: {
            Image(systemName: "mic.fill")
                .font(.system(size: theme.voiceFloatingGlyphSize, weight: .medium))
                .foregroundStyle(theme.textPrimary.color)
                .frame(width: theme.voiceFloatingMicSize, height: theme.voiceFloatingMicSize)
                .ecGlass(.control, in: Circle())
                .contentShape(Circle())
        } primaryAction: {
            model.recordVoiceMemo()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        #if os(macOS)
        .menuIndicator(.hidden)
        #endif
        .fixedSize()
        .accessibilityLabel("Record Voice Memo")
        .accessibilityHint("Starts recording at once. Touch and hold to choose where it is saved.")
    }
}

/// The floating mic placed over the iPhone's note (`FloatingMic.Placement`), above the bottom
/// safe area (and the word count footer over a note). Touches pass through everywhere else.
struct FloatingMicLayer: View {
    @Environment(\.theme) private var theme
    let placement: FloatingMic.Placement

    var body: some View {
        FloatingMicButton()
            .padding(.trailing, placement == .trailing ? theme.space5 : 0)
            .padding(.bottom, placement == .trailing ? theme.statusbarHeight + theme.space4 : theme.space7)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: placement == .trailing ? .bottomTrailing : .bottom)
    }
}
