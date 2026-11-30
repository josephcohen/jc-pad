import SwiftUI

/// Help › EC Pad Keyboard Shortcuts: a small window listing `AppShortcut`, grouped by menu.
struct KeyboardShortcutsView: View {
    static let windowID = "shortcuts"
    @Environment(\.theme) private var theme

    var body: some View {
        #if os(macOS)
        let mac = true
        #else
        let mac = false
        #endif
        let shortcuts = AppShortcut.listed(mac: mac)
        VStack(alignment: .leading, spacing: theme.space5) {
            ForEach(AppShortcut.Menu.allCases, id: \.self) { menu in
                let rows = shortcuts.filter { $0.menu == menu }
                if !rows.isEmpty {
                    VStack(alignment: .leading, spacing: theme.space2) {
                        SectionTitle(menu.rawValue, size: theme.uiSize)
                        ForEach(rows) { shortcut in
                            HStack {
                                Text(shortcut.title)
                                Spacer(minLength: theme.space5)
                                Text(shortcut.display)
                                    .foregroundStyle(theme.textMuted.color)
                                    .monospacedDigit()
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
        .font(theme.ui(theme.uiSize))
        .foregroundStyle(theme.textPrimary.color)
        .padding(theme.space6)
        .frame(width: theme.shortcutsWidth, alignment: .leading)
        .background(theme.mainBg.color)
    }
}

/// A section title in panels and workspaces: medium weight, a header to VoiceOver.
struct SectionTitle: View {
    @Environment(\.theme) private var theme
    let text: String
    var size: CGFloat?

    init(_ text: String, size: CGFloat? = nil) {
        self.text = text
        self.size = size
    }

    /// Section titles are headings, so the VoiceOver rotor can jump between them.
    static let traits: AccessibilityTraits = .isHeader

    var body: some View {
        Text(text)
            .font(theme.ui(size ?? theme.uiSizeTitle, .medium))
            .accessibilityAddTraits(Self.traits)
    }
}
