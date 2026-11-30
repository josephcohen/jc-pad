import SwiftUI
import UniformTypeIdentifiers

/// The project page's one box (Mac, iPad): ask Claude about the project, paste a link, or add a
/// note or meeting. While typing, suggestions drop under it (`ProjectBox.suggestions`, at most
/// five; ↑/↓ and Return, or a click; the first is the default); a pasted link and Return adds it
/// at once; Esc clears (or stops an answer). The answer streams into a block under the box with
/// Keep as Note, Write It Up and Ask Again; follow-ups continue it, in memory only. Rendering
/// never reads credentials or starts a request.
struct ProjectBoxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String
    /// Offscreen previews can pin the suggestion list open.
    var previewOpen = false
    /// Bumped by the column on a click outside the box: the suggestions close and the field lets go.
    var dismissals = 0
    /// The answer shows right under the box (iPhone); else in the overview beside the list.
    var showsAnswer = true
    /// The box (field, and the suggestions while open) in `ProjectColumn.space`, for that test.
    var onFrame: (CGRect) -> Void = { _ in }
    @FocusState private var focused: Bool
    /// ↓ in an empty field lists Browse notes… / Browse meetings…; typing lists the rest.
    @State private var browsing = false
    @State private var fieldFrame: CGRect = .zero
    @State private var listHeight: CGFloat = 0
    @State private var highlighted = 0
    @State private var picker: Picker?
    /// The field's height (it grows with its text): the suggestions drop just under it.
    @State private var fieldHeight: CGFloat = 0
    #if os(iOS)
    /// The pasteboard holds a file or a PDF: only then is the system's Paste control in the box
    /// (with nothing to paste it drew a grey disc beside Send that did nothing, 2026-11-14).
    @State private var canPasteFiles = false

    /// Asked by type only, which never shows iOS's paste permission prompt.
    static func holdsFiles(_ pasteboard: UIPasteboard) -> Bool {
        pasteboard.contains(pasteboardTypes: [UTType.fileURL.identifier, UTType.pdf.identifier])
    }
    #endif

    private enum Picker: String, Identifiable {
        case notes, meetings
        var id: Self { self }
    }

    private var exchange: ReadingExchange { model.libraryAI.projectExchange }

    var body: some View {
        let suggestions = model.projectBoxSuggestions(folder)
        let open = (previewOpen || (focused && (browsing || !model.projectBoxText.isEmpty))) && !suggestions.isEmpty
        VStack(alignment: .leading, spacing: theme.space4) {
            field(suggestions)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldHeight = $0 }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ProjectColumn.space)) } action: {
                    fieldFrame = $0
                    reportFrame(open: open)
                }
                .overlay(alignment: .topLeading) {
                    if open {
                        list(suggestions)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                listHeight = $0
                                reportFrame(open: true)
                            }
                            .offset(y: fieldHeight + theme.space2)
                    }
                }
                .zIndex(1)
            if let error = model.dictation.error {
                Text(verbatim: error).font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
            }
            if model.isPreparingProjectAnswer {
                HStack(spacing: theme.space3) {
                    BusySpinner(label: "Reading linked pages")
                    Text("Reading the linked pages…").foregroundStyle(theme.textMuted.color)
                }
            }
            if showsAnswer {
                ProjectAnswerView(folder: folder)
                    .zIndex(0)
            }
        }
        .onChange(of: model.projectBoxText) { highlighted = 0; if model.projectBoxText.isEmpty { browsing = false } }
        .onChange(of: focused) { if !focused { browsing = false } }
        .onChange(of: open) { reportFrame(open: open) }
        .onChange(of: dismissals) {
            focused = false
            browsing = false
        }
        #if os(macOS)
        .popover(item: $picker, arrowEdge: .bottom) { picker in
            switch picker {
            case .notes: NotePicker(folder: folder, onPicked: { self.picker = nil })
            case .meetings: GranolaPicker { self.picker = nil }
            }
        }
        #endif
    }

    private func field(_ suggestions: [ProjectBoxSuggestion]) -> some View {
        @Bindable var model = model
        return HStack(alignment: .center, spacing: theme.space3) {
            TextField("Ask about \(model.projectName(folder))…", text: $model.projectBoxText, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { run(suggestions, highlighted) }
                .onKeyPress(.downArrow) {
                    if !browsing && model.projectBoxText.isEmpty { browsing = true; highlighted = 0; return .handled }
                    highlighted = min(highlighted + 1, max(suggestions.count - 1, 0))
                    return .handled
                }
                .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                .onKeyPress(.escape) { escape() }
                .disabled(!model.isUsable)
                .accessibilityLabel("Ask about \(model.projectName(folder))")
                #if os(macOS)
                .onPasteCommand(of: [.fileURL, .pdf]) { providers in
                    model.addFileProvidersToProject(folder: folder, providers: providers)
                }
                #endif
            DictationButton(target: .projectBox)
            #if os(iOS)
            if canPasteFiles {
                PasteButton(supportedContentTypes: [.fileURL, .pdf]) { providers in
                    model.addFileProvidersToProject(folder: folder, providers: providers)
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .tint(theme.accent.color)
                .accessibilityLabel("Paste Files")
            }
            #endif
            if exchange.isAnswering && exchange.path == folder {
                Button("Stop") { exchange.cancel() }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
                    .help("Stops Claude's answer (Esc)")
                    .accessibilityLabel("Stop Answer")
            } else {
                let canSend = !model.projectBoxText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button("Send") { run(suggestions, highlighted) }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle((canSend ? theme.textPrimary : theme.textMuted).color)
                    .disabled(!canSend)
                    .accessibilityLabel("Send to Claude")
            }
        }
        .font(theme.ui(theme.uiSize))
        .padding(.leading, theme.space4)
        .padding(.trailing, theme.space2)
        .frame(minHeight: theme.projectBoxHeight)
        .ecGlass(.control, in: theme.blockShape, interactive: false, solid: theme.fieldBg)
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        #if os(iOS)
        // Copied in this app, or in another before coming back (the scene turns active again).
        .onAppear { canPasteFiles = Self.holdsFiles(.general) }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
            canPasteFiles = Self.holdsFiles(.general)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            canPasteFiles = Self.holdsFiles(.general)
        }
        #endif
    }

    private func list(_ suggestions: [ProjectBoxSuggestion]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { i, suggestion in
                Button { run(suggestions, i) } label: {
                    HStack(spacing: theme.space3) {
                        Image(systemName: Self.symbol(suggestion.action))
                            .font(theme.glyph(theme.uiSize))
                            .foregroundStyle(theme.iconFg.color)
                            .frame(minWidth: theme.drawerIconSize)
                            .accessibilityHidden(true)
                        Text(verbatim: ClaudeText.displayQuotes(suggestion.title))
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: theme.space3)
                        if i == highlighted {
                            Text(verbatim: "↩").font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, theme.drawerRowPadX)
                    .frame(height: theme.drawerRowHeightForDevice)
                    .background {
                        if i == highlighted { RoundedRectangle(cornerRadius: theme.drawerRowRadius).fill(theme.rowHighlight.color) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { if $0 { highlighted = i } }
                .accessibilityAddTraits(i == highlighted ? .isSelected : [])
            }
        }
        .font(theme.ui(theme.uiSize))
        .padding(theme.drawerInset - theme.space2)
        .ecGlass(.panel, in: theme.blockShape, solid: theme.mainBg, floating: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggestions")
    }

    static func symbol(_ action: ProjectBoxSuggestion.Action) -> String {
        switch action {
        case .draft: "square.and.pencil"
        case .addLink: "link"
        case .addNote, .browseNotes: "doc.text"
        case .addMeeting, .browseMeetings: "waveform"
        case .ask: "text.bubble"
        }
    }

    private func run(_ suggestions: [ProjectBoxSuggestion], _ index: Int) {
        guard suggestions.indices.contains(index) else { return }
        switch suggestions[index].action {
        case .browseNotes:
            #if os(macOS)
            picker = .notes
            #else
            model.showNotePicker = true
            #endif
        case .browseMeetings:
            model.granolaPickerTarget = .project(folder)
            #if os(macOS)
            picker = .meetings
            #else
            model.showGranolaPicker = true
            #endif
        default:
            model.runProjectBox(suggestions[index], folder: folder)
        }
        highlighted = 0
    }

    private func escape() -> KeyPress.Result {
        if model.projectBoxEscape(folder: folder) { return .handled }
        guard browsing || focused else { return .ignored }
        browsing = false
        focused = false
        return .handled
    }

    /// The box's own area (the field, and the suggestions below it while they show).
    private func reportFrame(open: Bool) {
        var frame = fieldFrame
        if open { frame.size.height += theme.space2 + listHeight }
        onFrame(frame)
    }
}

/// The box's answer: Claude's block streaming in (Keep as Note, Write It Up, Ask Again) and the
/// line saying where a saved answer went. Under the box on the iPhone, in the overview elsewhere.
struct ProjectAnswerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let folder: String

    var body: some View {
        let exchange = model.libraryAI.projectExchange
        VStack(alignment: .leading, spacing: theme.space4) {
            if exchange.path == folder, exchange.question != nil || exchange.answer != nil || exchange.isAnswering {
                ClaudeAnswerBlock(exchange: exchange, onRetry: { model.askProjectAgain() }, waiting: "Answering from this project…") {
                    ClaudeAnswerActions(primary: "Keep as Note", primaryHelp: "Saves the answer as a note, listed in this project, marked as written by Claude",
                                        canPrimary: model.canSaveProjectAnswer, onPrimary: { model.saveProjectAnswerAsNote() },
                                        canDraft: model.canDraft, onDraft: { model.draftFromProjectAnswer() },
                                        onAgain: { model.askProjectAgain() })
                }
            }
            if let saved = model.savedProjectAnswer {
                Text(verbatim: "Saved as “\(saved)”, under Drafts.")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
            }
        }
        // The project's last answer comes back (after another project, or a relaunch).
        .onAppear { model.projectAnswersShown(folder) }
        .onChange(of: folder) { model.projectAnswersShown(folder) }
    }
}
