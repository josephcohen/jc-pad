import SwiftUI

/// An explicit offer when the selected folder's direct child looks like the real library.
/// The Home screen can place this without owning any detection or persistence logic.
struct NestedLibraryBanner: View {
    @Environment(\.theme) private var theme
    let folder: String?
    let use: () -> Void

    init(folder: String?, use: @escaping () -> Void) {
        self.folder = folder
        self.use = use
    }

    @ViewBuilder
    var body: some View {
        if let folder {
            HStack(spacing: theme.space3) {
                Text("Your Mac's library is the “\(folder)” folder.")
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Use It", action: use)
                    .secondaryAction()
                    .controlSize(.small)
            }
            .font(theme.ui(theme.uiSizeSm))
            .foregroundStyle(theme.textPrimary.color)
            .padding(.horizontal, theme.space4)
            .padding(.vertical, theme.space3)
        }
    }
}

/// A saved picked folder remains authoritative, but an existing app-owned iCloud library is
/// offered without silently changing the writer's library.
struct CloudLibraryBanner: View {
    @Environment(\.theme) private var theme
    let visible: Bool
    let use: () -> Void

    @ViewBuilder var body: some View {
        if visible {
            HStack(spacing: theme.space3) {
                Text("Your JC Pad library is in iCloud.")
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Use It", action: use)
                    .secondaryAction()
                    .controlSize(.small)
            }
            .font(theme.ui(theme.uiSizeSm))
            .foregroundStyle(theme.textPrimary.color)
            .padding(.horizontal, theme.space4)
            .padding(.vertical, theme.space3)
        }
    }
}
