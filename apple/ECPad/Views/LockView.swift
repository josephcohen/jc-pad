import SwiftUI

/// Shown while EC Pad is locked: the app name and one Unlock button on the
/// plain note surface, or (EC Pad password in force) a password field. No note
/// content, title or list is rendered behind it. The system prompt appears once on appear.
struct LockView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var password = ""
    @FocusState private var passwordFocused: Bool

    var body: some View {
        VStack(spacing: theme.space5) {
            Image(systemName: "lock")
                .font(.system(size: theme.lockGlyphSize, weight: .light))
                .foregroundStyle(theme.iconFg.color)
            Text("JC Pad")
                .font(theme.ui(theme.uiSizeTitle + 8, .medium))
                .foregroundStyle(theme.textPrimary.color)
            if model.lock.usesPassword {
                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.password)
                    .focused($passwordFocused)
                    .frame(width: theme.lockFieldWidth)
                    .onSubmit(submitPassword)
                    .disabled(model.lock.isAuthenticating)
                    .accessibilityLabel("JC Pad password")
                Button("Unlock", action: submitPassword)
                    .primaryAction(theme, large: true)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.lock.isAuthenticating || password.isEmpty)
            } else {
                Button("Unlock") { model.lock.unlock() }
                    .primaryAction(theme, large: true)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.lock.isAuthenticating)
            }
            if let message = model.lock.message {
                Text(message)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(theme.space7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.mainBg.color.ignoresSafeArea())
        .task {
            if model.lock.usesPassword { passwordFocused = true } else if autoPrompt { model.lock.unlock() }
        }
    }

    private func submitPassword() {
        let entered = password
        guard !entered.isEmpty else { return }
        Task {
            if await !model.lock.unlock(password: entered) {
                password = ""
                passwordFocused = true
            }
        }
    }

    @Environment(\.lockAutoPrompt) private var autoPrompt
}

extension EnvironmentValues {
    /// Off only in offscreen snapshot tests, so no system authentication sheet appears.
    @Entry var lockAutoPrompt = true
}

/// iOS app-switcher cover: the plain surface, nothing else.
struct PrivacyCover: View {
    @Environment(\.theme) private var theme

    var body: some View {
        theme.mainBg.color
            .ignoresSafeArea()
            .overlay {
                Text("JC Pad")
                    .font(theme.ui(theme.uiSizeTitle + 8, .medium))
                    .foregroundStyle(theme.textMuted.color)
            }
    }
}
