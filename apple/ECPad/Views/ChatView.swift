#if os(macOS)
import SwiftUI

/// The Insights page's conversation with Claude about the library (Mac): the recent
/// conversations, the one shown flowing in the page, its reply streaming in, and the composer:
/// Return sends (Option-Return for a new line), ⌘↩ too; Esc stops a reply or clears the draft.
/// A conversation is deleted from its row's menu. Rendering never reads credentials or starts a
/// request. (The note panel has the Claude tab instead, `ClaudeReadingView`.)
struct ChatView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var draft = ""
    @State private var showsAll = false
    @FocusState private var composerFocused: Bool

    static let visibleRows = 5

    private var chats: ConversationsController { model.conversations }
    private var active: Conversation? { chats.activeConversation }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space5) {
            recents
            messages
            composer
        }
        .onAppear(perform: takeFocusIfAsked)
        .onChange(of: model.focusChatComposer) { takeFocusIfAsked() }
    }

    private func takeFocusIfAsked() {
        guard model.focusChatComposer else { return }
        composerFocused = true
        model.focusChatComposer = false
    }

    // MARK: Recent conversations

    @ViewBuilder
    private var recents: some View {
        let list = chats.conversations
        let rows = VStack(alignment: .leading, spacing: theme.space1) {
            ForEach(list.prefix(showsAll ? list.count : Self.visibleRows)) { conversation in
                ConversationRow(conversation: conversation, current: conversation.id == active?.id) {
                    chats.select(conversation)
                    composerFocused = true
                } onDelete: {
                    chats.deleteConversation(conversation)
                }
            }
        }
        VStack(alignment: .leading, spacing: theme.space2) {
            if showsAll {
                ScrollView { rows }.frame(maxHeight: theme.chatListHeight)
            } else {
                rows
            }
            if list.count > Self.visibleRows || !(active?.messages.isEmpty ?? true) {
                HStack(spacing: theme.space4) {
                    if list.count > Self.visibleRows {
                        Button(showsAll ? "Show Less" : "Show More (\(list.count - Self.visibleRows))") { showsAll.toggle() }
                    }
                    Spacer(minLength: 0)
                    if !(active?.messages.isEmpty ?? true) {
                        Button("New") {
                            chats.startConversation(seed: ConversationSeed())
                            draft = ""
                            composerFocused = true
                        }
                        .help("Starts a new conversation")
                        .accessibilityLabel("New Conversation")
                    }
                }
                .buttonStyle(.plain)
                .font(theme.ui(theme.uiSizeSm, .medium))
                .foregroundStyle(theme.textMuted.color)
                .padding(.horizontal, theme.drawerRowPadX)
            }
        }
    }

    // MARK: Messages

    private var messages: some View {
        VStack(alignment: .leading, spacing: theme.space4) {
            ForEach(active?.messages ?? []) { message in
                MessageView(role: message.role, text: message.text)
            }
            if chats.isChatting {
                VStack(alignment: .leading, spacing: theme.space2) {
                    if !chats.streamingText.isEmpty {
                        Text(verbatim: ClaudeText.displayQuotes(chats.streamingText))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    BusySpinner(label: "Claude is replying")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            if let error = chats.chatError {
                Text(verbatim: error)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Composer

    private var composer: some View {
        HStack(alignment: .bottom, spacing: theme.space3) {
            TextField("Talk about your notes", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.plain)
                .focused($composerFocused)
                .onSubmit(send)
                .onKeyPress(.escape) { escape() }
                .accessibilityLabel("Message to Claude about your notes")
            if chats.isChatting {
                Button("Stop") { chats.cancelChat() }
                    .help("Stops Claude's reply (Esc)")
                    .accessibilityLabel("Stop Reply")
            } else {
                Button("Send", action: send)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .help("Sends your message (Return or ⌘↩)")
                    .accessibilityLabel("Send Message")
            }
        }
        .buttonStyle(.plain)
        .padding(theme.space4)
        .ecGlass(.control, in: theme.blockShape, interactive: false, solid: theme.fieldBg)
    }

    private var canSend: Bool {
        model.isUsable && !chats.isChatting && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        model.sendChat(draft)
        draft = ""
    }

    /// Esc: stops the reply in progress, else clears the draft.
    private func escape() -> KeyPress.Result {
        if chats.isChatting {
            chats.cancelChat()
            return .handled
        }
        guard !draft.isEmpty else { return .ignored }
        draft = ""
        return .handled
    }
}
/// One message: the writer's on the quiet field fill, Claude's as plain text.
private struct MessageView: View {
    @Environment(\.theme) private var theme
    let role: ChatMessage.Role
    let text: String

    var body: some View {
        let shown = role == .user ? text : ClaudeText.displayQuotes(text)
        Group {
            if role == .user {
                Text(verbatim: shown)
                    .padding(.horizontal, theme.space4)
                    .padding(.vertical, theme.space3)
                    .ecGlass(.panel, in: theme.blockShape, solid: theme.fieldBg)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, theme.space6)
            } else {
                Text(verbatim: shown)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .accessibilityElement(children: .combine)
        .accessibilityLabel((role == .user ? "You: " : "Claude: ") + shown)
    }
}

/// A recent conversation: its title and when it was last updated; the shown one highlighted.
private struct ConversationRow: View {
    @Environment(\.theme) private var theme
    let conversation: Conversation
    let current: Bool
    let action: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        let shownTitle = conversation.messages.first?.role == .assistant
            ? ClaudeText.displayQuotes(conversation.title) : conversation.title
        Button(action: action) {
            HStack(spacing: theme.space3) {
                Text(verbatim: shownTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: theme.space2)
                Text(verbatim: Self.when(conversation.updated))
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(1)
            }
            .padding(.horizontal, theme.drawerRowPadX)
            .frame(maxWidth: .infinity, minHeight: theme.outlineRowHeight, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                if current || hovering {
                    RoundedRectangle(cornerRadius: theme.drawerRowRadius).fill((current ? theme.rowHighlight : theme.rowHover).color)
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Delete Conversation", action: onDelete)
        }
        .accessibilityLabel("\(shownTitle), \(Self.when(conversation.updated))")
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityHint("Show this conversation")
        .accessibilityAction(named: "Delete Conversation", onDelete)
    }

    /// "5 min. ago", "yesterday".
    static func when(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }
}
#endif
