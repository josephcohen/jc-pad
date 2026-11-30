import SwiftUI

/// A conversation with Claude in the margin, beside the block it is about (Mac: a card in the
/// margin column, `MarginOverlay`; iPhone: the note panel's list). Collapsed, a one-line marker:
/// the first words and how many turns. Open: the passage, the turns (Claude's words in the margin
/// orange, the writer's in ink; past four, the older ones fold to “N earlier”), Claude's reply
/// streaming in, and a quiet composer. Rendering never reads credentials or starts a request.
struct MarginThreadCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: String
    var width: CGFloat?
    /// iPhone's list: always open, no collapse.
    var alwaysOpen = false
    @State private var showsEarlier = false
    @State private var confirmsDelete = false
    @FocusState private var fieldFocused: Bool

    /// Turns shown before the older ones fold away.
    static let shownTurns = 4
    static let quoteLimit = 60

    private var threads: MarginThreadsController { model.threads }

    var body: some View {
        Group {
            if let thread = threads.thread(id) {
                if alwaysOpen || threads.focusedID == id { open(thread) } else { marker(thread) }
            }
        }
        .font(theme.ui(theme.marginNoteSize))
        .frame(width: width, alignment: .leading)
    }

    /// The collapsed card: the first words and the number of turns.
    private func marker(_ thread: MarginThread) -> some View {
        let preview = thread.turns.first?.author == .claude ? ClaudeText.displayQuotes(thread.preview) : thread.preview
        return Button { threads.expand(id) } label: {
            HStack(spacing: theme.space2) {
                Capsule()
                    .fill(theme.marginNoteFg.color)
                    .frame(width: theme.marginThreadRuleWidth, height: theme.space5)
                Text(verbatim: preview)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: theme.space2)
                Text(verbatim: "\(thread.turns.count)")
                    .foregroundStyle(theme.textMuted.color)
                    .monospacedDigit()
            }
            .padding(.horizontal, theme.marginNotePad)
            .padding(.vertical, theme.space2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.marginThreadSurface.color, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open this conversation")
        .accessibilityLabel("Conversation, \(thread.turns.count) \(thread.turns.count == 1 ? "turn" : "turns"): \(preview)")
    }

    private func open(_ thread: MarginThread) -> some View {
        let folded = showsEarlier ? 0 : max(0, thread.turns.count - Self.shownTurns)
        return VStack(alignment: .leading, spacing: theme.space3) {
            header(thread)
            if folded > 0 {
                Button("\(folded) earlier") { showsEarlier = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.textMuted.color)
            }
            ForEach(Array(thread.turns.enumerated().dropFirst(folded)), id: \.offset) { index, turn in
                let changed = index == folded || thread.turns[index - 1].author != turn.author
                turnView(turn.text, claude: turn.author == .claude, labeled: changed)
            }
            if let reply = threads.streaming[id] {
                if reply.isEmpty {
                    BusySpinner(label: "Claude is replying")
                } else {
                    streamingTurn(reply, labeled: thread.turns.last?.author != .claude)
                }
            }
            if let error = threads.errors[id] {
                Text(verbatim: error)
                    .foregroundStyle(theme.textMuted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            field(thread)
        }
        .padding(theme.marginNotePad)
        .padding(.leading, theme.marginThreadRuleWidth)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.marginThreadSurface.color, in: RoundedRectangle(cornerRadius: theme.marginThreadRadius, style: .continuous))
        .overlay(alignment: .leading) {
            Capsule()
                .fill(theme.marginNoteFg.color)
                .frame(width: theme.marginThreadRuleWidth)
                .padding(.vertical, theme.space3)
        }
        .shadow(color: theme.marginThreadShadow.color, radius: theme.marginThreadShadowRadius, y: theme.marginThreadShadowY)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Conversation in the margin")
        .confirmationDialog("Delete this conversation?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Conversation", role: .destructive) { threads.delete(id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the conversation from the note.")
        }
        .onAppear { if threads.pending?.id == id { fieldFocused = true } }
    }

    private func header(_ thread: MarginThread) -> some View {
        let available = width ?? theme.marginThreadWidth
        let quoteLimit = min(Self.quoteLimit, max(18, Int(available / 7) - 8))
        return HStack(alignment: .center, spacing: theme.space2) {
            Text(verbatim: Self.quotePreview(thread.quote, limit: quoteLimit))
                .italic()
                .foregroundStyle(theme.textMuted.color)
                .lineLimit(1)
                .accessibilityLabel("About: \(thread.quote)")
            Spacer(minLength: 0)
            Menu {
                if threads.pending?.id != id {
                    Button(thread.resolved ? "Reopen" : "Resolve") { threads.setResolved(id, !thread.resolved) }
                }
                Button("Delete…", role: .destructive) { confirmsDelete = true }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: theme.marginNoteHideSize, height: theme.marginNoteHideSize)
                    .touchTarget(widthInLayout: true)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .help("Conversation actions")
            if !alwaysOpen {
                Button { threads.collapse() } label: {
                    Image(systemName: "xmark")
                        .font(theme.glyph(theme.marginThreadLabelSize, .semibold))
                        .frame(minWidth: theme.marginNoteHideSize, minHeight: theme.marginNoteHideSize)
                        .touchTarget(widthInLayout: true)
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.iconFg.color)
                .help("Close (Esc)")
                .accessibilityLabel("Close Conversation")
            }
        }
    }

    static func quotePreview(_ quote: String, limit: Int = quoteLimit) -> String {
        let line = quote.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.count > limit else { return "“\(line)”" }
        var words: [Substring] = []
        for word in line.split(separator: " ") {
            let candidate = (words + [word]).joined(separator: " ")
            if candidate.count + 1 > limit { break }
            words.append(word)
        }
        return "“\(words.joined(separator: " "))…”"
    }

    /// Claude's words on the margin orange, the writer's in ink.
    private func turnView(_ text: String, claude: Bool, labeled: Bool) -> some View {
        let shown = claude ? ClaudeText.displayQuotes(text) : text
        return VStack(alignment: .leading, spacing: theme.space1) {
            if labeled { speakerLabel(claude: claude) }
            Text(verbatim: shown)
                .foregroundStyle((claude ? theme.marginNoteFg : theme.textPrimary).color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel((claude ? "Claude: " : "You: ") + shown)
    }

    private func speakerLabel(claude: Bool) -> some View {
        Text(claude ? "Claude" : "You")
            .font(theme.ui(theme.marginThreadLabelSize, .medium))
            .foregroundStyle(theme.textMuted.color)
    }

    private func streamingTurn(_ text: String, labeled: Bool) -> some View {
        VStack(alignment: .leading, spacing: theme.space1) {
            if labeled { speakerLabel(claude: true) }
            HStack(alignment: .lastTextBaseline, spacing: theme.space1) {
                Text(verbatim: ClaudeText.displayQuotes(text))
                    .foregroundStyle(theme.marginNoteFg.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                StreamingCaret()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Claude: \(text)")
    }

    /// The writer's next comment: Return sends; the mic dictates into it.
    private func field(_ thread: MarginThread) -> some View {
        let text = Binding(get: { threads.fields[id] ?? "" }, set: { threads.fields[id] = $0 })
        let canSend = model.isUsable && !threads.replying.contains(id) && !(threads.fields[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let send = {
            guard canSend else { return }
            threads.send(id, text: threads.fields[id] ?? "")
        }
        return HStack(alignment: .bottom, spacing: theme.space1) {
            TextField("Comment or ask Claude…", text: text, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .focused($fieldFocused)
                .onSubmit(send)
                .onKeyPress(keys: [.return], phases: .down) { press in
                    guard !press.modifiers.contains(.shift) else { return .ignored }
                    send()
                    return .handled
                }
                .onKeyPress(.escape) { threads.collapse(); return .handled }
                .disabled(threads.replying.contains(id) || !model.isUsable)
                .accessibilityLabel("Comment or ask Claude")
            DictationButton(target: .thread(id))
            if canSend {
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: theme.marginNoteSize, weight: .bold))
                        .foregroundStyle(theme.marginThreadSendFg.color)
                        .frame(width: theme.marginThreadSendSize, height: theme.marginThreadSendSize)
                        .background(theme.marginThreadSendBg.color, in: Circle())
                        .touchTarget()
                }
                .buttonStyle(.plain)
                .help("Send (Return)")
                .accessibilityLabel("Send to Claude")
            }
        }
        .padding(theme.space2)
        // Concentric inside the card: its 12 pt corner less its 8 pt padding.
        .background(theme.marginThreadFieldBg.color, in: RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous))
    }
}

private struct StreamingCaret: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @State private var bright = false

    var body: some View {
        Capsule()
            .fill(theme.marginNoteFg.color)
            .frame(width: theme.marginThreadRuleWidth, height: theme.marginNoteSize)
            .opacity(reduceMotion ? 0.65 : (bright ? 1 : 0.25))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.65).repeatForever(autoreverses: true)) { bright = true }
            }
    }
}

#if os(macOS)
import AppKit

/// A conversation card in the Mac's margin column: SwiftUI in the editor's overlay, its width
/// set by the overlay's layout, and a new layout whenever its content changes size.
final class MarginThreadCardHost: NSHostingView<AnyView>, MarginCard {
    private let make: (CGFloat) -> AnyView
    private var width: CGFloat = -1
    /// The content's size changed (a reply streaming in, a card opening).
    var onResize: (() -> Void)?

    init(make: @escaping (CGFloat) -> AnyView) {
        self.make = make
        super.init(rootView: make(Theme.standard.marginThreadWidth))
    }

    required init(rootView: AnyView) {
        make = { _ in rootView }
        super.init(rootView: rootView)
    }

    required init?(coder: NSCoder) { nil }

    func fittedHeight(width: CGFloat) -> CGFloat {
        if width != self.width {
            self.width = width
            rootView = make(width)
        }
        return fittingSize.height
    }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onResize?()
    }
}

extension MarginThreadCard {
    /// Gives `model`'s note editor its conversation cards (the note pane does this once).
    @MainActor
    static func install(in model: AppModel, theme: Theme) {
        let editor = model.editor
        editor.makeThreadCard = { [weak model, weak editor] id in
            let host = MarginThreadCardHost { width in
                guard let model else { return AnyView(EmptyView()) }
                return AnyView(MarginThreadCard(id: id, width: width).environment(model).environment(\.theme, theme))
            }
            host.onResize = { [weak editor] in editor?.scheduleMarginLayout() }
            return host
        }
    }
}
#endif

/// Note Settings › Comments: the note's conversations that are not beside the text. Detached ones
/// (their block was deleted) with Delete; resolved ones behind Show Resolved, with Reopen and Delete.
/// Nothing when the note has neither.
struct NoteCommentsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var showsResolved = false

    var body: some View {
        let threads = model.threads
        if !threads.detached.isEmpty || !threads.resolved.isEmpty {
            VStack(alignment: .leading, spacing: theme.space3) {
                SectionTitle("Comments")
                    .padding(.top, theme.space6 - theme.space5)
                ForEach(threads.detached) { thread in
                    row(thread, status: "Detached: its paragraph was deleted.") {
                        Button("Delete") { threads.delete(thread.id) }
                    }
                }
                if !threads.resolved.isEmpty {
                    Toggle("Show Resolved (\(threads.resolved.count))", isOn: $showsResolved)
                    if showsResolved {
                        ForEach(threads.resolved) { thread in
                            row(thread, status: "Resolved.") {
                                Button("Reopen") {
                                    threads.setResolved(thread.id, false)
                                    model.placeMarginThreads()
                                }
                                Button("Delete") { threads.delete(thread.id) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func row<Actions: View>(_ thread: MarginThread, status: String, @ViewBuilder actions: () -> Actions) -> some View {
        let preview = thread.turns.first?.author == .claude ? ClaudeText.displayQuotes(thread.preview) : thread.preview
        return VStack(alignment: .leading, spacing: theme.space1) {
            Text(verbatim: "“" + preview + "” · \(thread.turns.count) \(thread.turns.count == 1 ? "turn" : "turns")")
                .lineLimit(2)
            HStack(spacing: theme.space3) {
                Text(status).foregroundStyle(theme.textMuted.color)
                actions()
            }
        }
        .accessibilityElement(children: .contain)
    }
}
