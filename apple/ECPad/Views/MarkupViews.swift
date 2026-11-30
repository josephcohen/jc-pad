import PDFKit
import SwiftUI

struct MarkupPencilHint: View {
    @Environment(\.theme) private var theme
    /// An imported PDF: no Revise, the marks are the point.
    var document = false
    /// Mark Up on the note itself (the live editor).
    var note = false
    var body: some View {
        Text(document
             ? "Write on the pages with Apple Pencil. Done keeps your marks; Share sends the PDF with them. Highlighter marks also go to Highlights."
             : note
             ? "Write on the note with Apple Pencil — cross out, insert, circle, write “expand” or a thought in the margins. Done hands your pen marks to Claude, who carries them out in the note. Highlighter marks stay highlights."
             : "Write on the page — cross out, insert, circle, write “expand”. Revise with Claude then sends your marks to be applied to the note. Highlighter marks go to Highlights.")
            .font(theme.ui(theme.uiSizeSm))
            .foregroundStyle(theme.textMuted.color)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MarkupReadingStatus: View {
    @Environment(\.theme) private var theme
    var cancel: () -> Void = {}
    var body: some View {
        VStack(spacing: theme.space3) {
            ProgressView()
            Text("Opus is reading your marks…")
            Button("Cancel", action: cancel).buttonStyle(.plain)
        }
        .padding(theme.space5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: theme.glassBlockRadius))
    }
}

struct MarkupInboxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        NavigationStack {
            Group {
                #if os(iOS)
                // Import to Annotate's home since it left the top-right corner (2026-11-20): at the
                // top, also with nothing waiting (then it is the screen's only content).
                VStack(alignment: .leading, spacing: 0) {
                    MarkupImportToAnnotateButton()
                    if !model.markup.inboxPackages.isEmpty {
                        List(model.markup.inboxPackages) { package in MarkupInboxRow(package: package) }
                            .listStyle(.plain)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                #else
                if model.markup.inboxPackages.isEmpty {
                    ContentUnavailableView("No Markup Copies", systemImage: "pencil.and.outline",
                                           description: Text(Self.emptyDescription))
                } else {
                    List(model.markup.inboxPackages) { package in MarkupInboxRow(package: package) }
                        .listStyle(.plain)
                }
                #endif
            }
            .navigationTitle("Markup")
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    Button("Scan Markup") { model.markup.showInbox = false; model.markup.showScanner = true }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { model.markup.showInbox = false } }
                #else
                ToolbarItem { Button("Done") { model.markup.showInbox = false } }
                #endif
            }
        }
        .font(theme.ui(theme.uiSize))
        .frame(minWidth: 420, minHeight: 420)
    }

    #if os(macOS)
    static let emptyDescription = "Use a note's … menu to make one."
    #endif
}

#if os(iOS)
/// The Markup screen's labeled Import to Annotate (a PDF, a picture or a Notion page to write on
/// with Apple Pencil). The Markup sheet closes first; its dismissal presents the import sheet
/// (`AppModel.markupInboxDismissed`), so the two never stack.
private struct MarkupImportToAnnotateButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    static let identifier = "markup-import-to-annotate"

    var body: some View {
        Button {
            model.importToAnnotateFromMarkupInbox()
        } label: {
            Label("Import to Annotate", systemImage: "square.and.arrow.down")
                .font(theme.ui(theme.uiSize, .medium))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .disabled(!model.isUsable)
        .accessibilityHint("Opens a PDF, a picture or a Notion page to write on with Apple Pencil")
        .accessibilityIdentifier(Self.identifier)
        .padding(.horizontal, theme.space5)
        .padding(.vertical, theme.space4)
    }
}
#endif

/// One waiting copy: a note's (Open / Send Copy, Apply with Claude) or an imported document's
/// (Open on iPhone and iPad, Share with its ink; never Claude, there is no note to change). Both
/// offer Save PDF to… (the pages with their ink, into a folder or a project). A note marked up on
/// the live editor opens its note in Mark Up on iPhone and iPad; on the Mac its Share, Apply with
/// Claude and Save PDF to… are drawn from the text and ink it stored.
struct MarkupInboxRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let package: MarkupPackage
    @State private var saving: MarkupPackage?

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space2) {
            Text(verbatim: package.displayTitle)
                .font(theme.ui(theme.uiSize, .medium))
                .lineLimit(2)
            Text(verbatim: package.created.formatted(date: .abbreviated, time: .shortened))
                .font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
            MarkupSavedNotice(packageID: package.id)
            // One row when it fits; on an iPhone, Save PDF to… and Discard take a second line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: theme.space3) {
                    actions
                    saveButton
                    Spacer(minLength: theme.space3)
                    discardButton
                }
                VStack(alignment: .leading, spacing: theme.space2) {
                    HStack(spacing: theme.space3) { actions }
                    HStack(spacing: theme.space3) {
                        saveButton
                        Spacer(minLength: theme.space3)
                        discardButton
                    }
                }
            }
        }
        .padding(.vertical, theme.space2)
        .accessibilityElement(children: .contain)
        .sheet(item: $saving) { package in MarkupSavePDFSheet(package: package) }
    }

    @ViewBuilder private var actions: some View {
        #if os(iOS)
        Button("Open") { model.openMarkup(package) }
            .secondaryAction()
        #else
        // The Mac's markup mode (2026-11-18): an imported document opens with the markup bar.
        if package.isDocument && MacMarkUpButton.isAvailable {
            Button("Open") { model.openMarkup(package) }
                .secondaryAction()
                .accessibilityIdentifier("markup-inbox-open")
        }
        #endif
        if package.isDocument {
            if let item = model.markup.shareItem(package) {
                ShareLink(item: item, preview: SharePreview(package.displayTitle)) { Text("Share") }
                    .secondaryAction()
            }
        } else {
            #if os(macOS)
            if package.isOverlay, let item = model.markup.shareItem(package) {
                ShareLink(item: item, preview: SharePreview(package.displayTitle)) { Text("Share") }
                    .secondaryAction()
            } else if !package.isOverlay, let url = model.markup.pdfURL(package) {
                ShareLink(item: url) { Text("Send Copy") }.secondaryAction()
            }
            #endif
            Button("Apply with Claude") { model.applyMarkup(package) }
                .primaryAction(theme)
                .disabled(cannotApply || model.markup.isReading)
        }
    }

    /// Nothing for Claude to read yet: no ink on a live-editor markup, no pages on a copy.
    private var cannotApply: Bool {
        package.isOverlay ? (package.overlay?.groups.isEmpty ?? true) : model.markup.pageData(package).isEmpty
    }

    private var saveButton: some View {
        Button("Save PDF to…") { saving = package }
            .secondaryAction()
            .accessibilityIdentifier("markup-save-pdf")
    }

    private var discardButton: some View {
        Button("Discard", role: .destructive) { model.discardMarkup(package) }
            .buttonStyle(.plain).foregroundStyle(theme.textMuted.color)
    }
}

/// A review card's Accept, Edit and Reject. On iOS each is a bordered button at least 44 pt tall,
/// 12 pt apart, Accept first (2026-11-14: Edit and Reject were bare 17 pt words 8 pt apart beside a
/// 24 pt Accept); the Mac keeps its compact row (Accept bordered, Edit and Reject plain).
enum MarkupReviewAction {
    static let minHeight: CGFloat = 44

    static func spacing(_ theme: Theme) -> CGFloat {
        #if os(iOS)
        theme.space4
        #else
        theme.space3
        #endif
    }
}

extension View {
    @ViewBuilder
    func markupReviewAction(primary: Bool) -> some View {
        #if os(iOS)
        secondaryAction()
            .controlSize(.large)
            .frame(minHeight: MarkupReviewAction.minHeight)
        #else
        if primary { secondaryAction() } else { buttonStyle(.plain) }
        #endif
    }
}

struct MarkupReviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    var sidePanel = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: theme.space3) {
                    if model.markup.needsClaudeKey {
                        VStack(alignment: .leading, spacing: theme.space3) {
                            Text("Add your Claude key in Settings › Claude to revise with Opus")
                            #if os(macOS)
                            SettingsLink { Text("Configure Claude in Settings…") }
                                .simultaneousGesture(TapGesture().onEnded { selectClaudeSettings() })
                            #else
                            Button("Configure Claude in Settings…") { selectClaudeSettings(); model.showSettings = true }
                                .primaryAction(theme)
                            #endif
                        }
                        .padding(theme.space4)
                        .background(theme.rowHighlight.color, in: RoundedRectangle(cornerRadius: theme.glassBlockRadius))
                        .onAppear { selectClaudeSettings() }
                    } else if model.markup.isReading && model.markup.proposals.isEmpty {
                        MarkupReadingStatus { model.closeMarkupReview() }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, theme.space8)
                    } else if model.markup.proposals.isEmpty {
                        ContentUnavailableView("No Changes Found", systemImage: "checkmark",
                                               description: Text("Claude did not find a clear handwritten edit."))
                    }
                    if !model.markup.summary.isEmpty {
                        Text(verbatim: model.markup.summary)
                            .font(theme.ui(theme.uiSize))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(model.markup.proposals) { edit in card(edit) }
                    if let result = model.markup.result {
                        HStack(spacing: theme.space2) {
                            Text(verbatim: result)
                            Text("·").foregroundStyle(theme.textMuted.color)
                            Button("Undo") { model.undoManager?.undo() }.buttonStyle(.plain)
                        }
                        .font(theme.ui(theme.uiSizeSm))
                        .foregroundStyle(theme.textMuted.color)
                    }
                }
                .padding(theme.space5)
            }
            .navigationTitle("Markup")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        model.closeMarkupReview()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Accept All") { model.acceptAllMarkup() }
                        .disabled(model.markup.proposals.isEmpty)
                }
            }
        }
        .font(theme.ui(theme.uiSize))
        .frame(minWidth: minimumWidth, idealWidth: idealWidth, minHeight: 500)
        .background(theme.mainBg.color)
        .sheet(item: Binding(get: { model.markup.editing }, set: { model.markup.editing = $0 })) { edit in
            MarkupEditView(edit: edit)
        }
    }

    private var minimumWidth: CGFloat {
        #if os(macOS)
        sidePanel ? 320 : 520
        #else
        sidePanel ? 320 : 0
        #endif
    }

    private var idealWidth: CGFloat {
        #if os(macOS)
        sidePanel ? 360 : 620
        #else
        sidePanel ? 360 : 390
        #endif
    }

    private func selectClaudeSettings() {
        UserDefaults.standard.set(SettingsPane.claude.rawValue, forKey: SettingsPane.storageKey)
    }

    private func card(_ edit: MarkupEdit) -> some View {
        let conflict = model.markup.conflicts.contains(edit.id)
        let rejected = model.markup.rejected.contains(edit.id)
        let accepted = model.markup.accepted.contains(edit.id)
        // After Mark Up's Done (2026-11-17): what Claude carried out reads as applied, a change whose
        // paragraph changed meanwhile as not applied, a comment is its answer; nothing to accept again.
        let carriedOut = model.markup.reviewIsCarriedOut
        let settled = carriedOut && (accepted || edit.kind == .comment)
        return VStack(alignment: .leading, spacing: theme.space3) {
            HStack {
                Text(verbatim: edit.paragraph).font(theme.ui(theme.uiSizeSm, .semibold)).monospacedDigit()
                if edit.kind == .elaborate {
                    Text("Expanded").font(theme.ui(theme.uiSizeSm, .medium)).foregroundStyle(theme.textMuted.color)
                } else if edit.kind == .transcribe {
                    Text("Typed Out").font(theme.ui(theme.uiSizeSm, .medium)).foregroundStyle(theme.textMuted.color)
                } else if edit.isSuggestion {
                    Text("Suggestion").font(theme.ui(theme.uiSizeSm, .medium)).foregroundStyle(theme.textMuted.color)
                }
                Spacer()
                if conflict { Text(carriedOut ? "Not applied: its paragraph changed" : "Conflict").foregroundStyle(theme.textMuted.color) }
                if rejected { Text("Rejected").foregroundStyle(theme.textMuted.color) }
                if accepted { Text(carriedOut ? "Applied" : "Accepted").foregroundStyle(theme.textMuted.color) }
            }
            if edit.isSuggestion {
                Toggle("Use this suggestion", isOn: Binding(
                    get: { model.markup.selectedSuggestions.contains(edit.id) },
                    set: { selected in
                        if selected { model.markup.selectedSuggestions.insert(edit.id) }
                        else { model.markup.selectedSuggestions.remove(edit.id) }
                    }
                ))
            }
            Text(verbatim: "Your mark: \(edit.understoodMark)")
                .font(theme.ui(theme.uiSizeSm, .medium))
            if edit.kind == .comment {
                Text(verbatim: edit.rationale)
            } else {
                Text(redline(edit))
                    .font(theme.ui(theme.uiSize))
                    .fixedSize(horizontal: false, vertical: true)
                if !edit.rationale.isEmpty {
                    Text(verbatim: edit.rationale).font(theme.ui(theme.uiSizeSm)).foregroundStyle(theme.textMuted.color)
                }
            }
            if !settled {
                HStack(spacing: MarkupReviewAction.spacing(theme)) {
                    Button("Accept") {
                        guard let package = model.markup.reviewPackage else { return }
                        _ = model.acceptMarkupEdit(edit, package: package)
                    }.markupReviewAction(primary: true)
                        .disabled(conflict || rejected || accepted || (edit.isSuggestion && !model.markup.selectedSuggestions.contains(edit.id)))
                    Button("Edit") { model.markup.editing = edit }.markupReviewAction(primary: false).disabled(rejected || accepted)
                    Button("Reject") { model.rejectMarkupEdit(edit) }.markupReviewAction(primary: false).disabled(rejected || accepted)
                }
            }
        }
        .padding(theme.space4)
        .background(theme.rowHighlight.color, in: RoundedRectangle(cornerRadius: theme.glassBlockRadius))
        .accessibilityElement(children: .contain)
    }

    private func redline(_ edit: MarkupEdit) -> AttributedString {
        var result = AttributedString()
        var previous: MarkupRedline.Run.Kind?
        for run in model.markup.redlineRuns(for: edit) {
            if previous == .deleted, run.kind == .inserted,
               result.characters.last?.isWhitespace == false,
               run.text.first?.isWhitespace == false {
                result.append(AttributedString("\u{2009}"))
            }
            var value = AttributedString(run.text)
            switch run.kind {
            case .equal: break
            case .deleted:
                value.strikethroughStyle = .single
                value.foregroundColor = theme.textMuted.color
            case .inserted:
                value.backgroundColor = theme.markupInsertion.color
            }
            result.append(value)
            previous = run.kind
        }
        return result
    }
}

private struct MarkupEditView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @State var edit: MarkupEdit

    var body: some View {
        NavigationStack {
            Form {
                TextField("Replacement", text: $edit.revised, axis: .vertical).lineLimit(2...8)
                TextField("What the mark said", text: $edit.understoodMark, axis: .vertical).lineLimit(1...4)
            }
            .navigationTitle("Edit Change")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if model.markup.proposals.contains(where: { $0.id == model.markup.editing?.id }) {
                            model.markup.updateProposal(edit, replacing: model.markup.editing?.id ?? edit.id)
                        }
                        model.markup.editing = nil
                        dismiss()
                    }
                }
            }
        }
        .font(theme.ui(theme.uiSize))
        .frame(minWidth: 360, minHeight: 240)
    }
}

#if os(iOS)
import PencilKit
import VisionKit

/// The full-screen annotator: a PDF or a picture gets the markup bar (`PaperAnnotatorView`,
/// iOS 27, 2026-11-18); a note's paper copy, and every document before iOS 27, the Pencil pages.
struct MarkupAnnotatorView: View {
    let package: MarkupPackage

    var body: some View {
        #if SDK27
        if #available(iOS 27, *), package.isDocument {
            PaperAnnotatorView(package: package)
        } else {
            PencilAnnotatorView(package: package)
        }
        #else
        PencilAnnotatorView(package: package)
        #endif
    }
}

/// Full-screen Pencil over each page. A note's copy ends in Revise with Claude (or Save for
/// Later); an imported document ends in Done, which keeps its ink (reopening restores it), and
/// Share, which sends one PDF with the ink on its pages. Documents never reach Claude.
struct PencilAnnotatorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let package: MarkupPackage
    @State private var pages: [UIImage] = []
    @State private var drawings: [PKDrawing] = []
    /// A document's ink as last saved: what Done and Share must write.
    @State private var savedDrawings: [PKDrawing] = []
    @State private var error: String?
    @State private var showCancelChoices = false
    @State private var share: AppModel.ExportShare?
    @State private var isSharing = false
    /// Save PDF to…'s picker, for the package as just saved.
    @State private var savingPDF: MarkupPackage?
    /// The first Pencil touch on any page this session: from then on a finger scrolls (`PencilInputPolicy`).
    @State private var sawPencil = false
    /// The floating tool picker sits over the top bar: the trailing actions go to the bottom bar.
    @State private var pickerCoversTop = false
    /// The screen's size: in landscape the folding iPhone's bar is vertical (`MarkupDonePlacement`).
    @State private var size: CGSize = .zero
    /// A document's ink is saved as it is drawn (2026-11-17; Eddie: “on my duo i dont see the
    /// markups saving on a pdf”): once drawing pauses (`MarkupController.autosaveDelay`), when the
    /// app leaves (`flushDocument`), on leaving the document and on Done.
    @State private var autosave: Task<Void, Never>?
    /// Ink saved by a pause whose highlights are not read yet (they are at Done, on leaving and
    /// when the app leaves, as a note's Mark Up reads its own).
    @State private var highlightsPending = false
    /// Why this document is not opened here (too long for drawing every page up front).
    @State private var refusal: String?
    @AppStorage("ecpad.markupPencilHintSeen") private var hintSeen = false

    var body: some View {
        NavigationStack {
            Group {
                if let refusal {
                    Text(refusal)
                        .font(theme.ui(theme.uiSize)).foregroundStyle(theme.textMuted.color)
                        .multilineTextAlignment(.center)
                        .padding(theme.space6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    MarkupAnnotatorPages(pages: pages, drawings: $drawings, showsHint: !hintSeen, document: package.isDocument,
                                         dark: package.page?.dark ?? false, naturalWidth: package.page?.width,
                                         sawPencil: sawPencil, onPencil: { sawPencil = true },
                                         onPickerCoversTop: { covers in if pickerCoversTop != covers { pickerCoversTop = covers } })
                }
            }
                .background(theme.drawerBg.color)
                .navigationTitle(package.isDocument ? package.displayTitle : "Markup")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if package.isDocument { documentToolbar } else { noteToolbar }
                }
                .overlay {
                    if model.markup.isReading {
                        MarkupReadingStatus { model.markup.cancelReading() }
                    }
                }
                .overlay(alignment: .top) { AnnotatorSavedNotice(packageID: package.id) }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onChange(of: drawings) { if package.isDocument { scheduleAutosave() } }
        .onAppear { if package.isDocument { model.markup.flushDocument = { flushDocument() } } }
        .onDisappear {
            // Left any way at all (Done, another screen taking over): nothing drawn is lost.
            guard package.isDocument else { return }
            flushDocument(closing: true)
            model.markup.flushDocument = nil
        }
        .task { await loadPages() }
        .onChange(of: model.markup.proposals.count) {
            if !model.markup.proposals.isEmpty { model.markup.selected = nil }
        }
        .onChange(of: model.markup.isReading) {
            if !model.markup.isReading && model.markup.reviewPackage != nil { model.markup.selected = nil }
        }
        .confirmationDialog(package.isDocument ? "Save your marks?" : "Keep these marks?",
                            isPresented: $showCancelChoices, titleVisibility: .visible) {
            if package.isDocument {
                Button("Save") { saveDocument(close: true) }
                Button("Discard Changes", role: .destructive) { model.markup.selected = nil }
            } else {
                Button("Save for Later") { save(revise: false) }
                Button("Discard Marks", role: .destructive) { model.discardMarkup(package) }
            }
            Button("Keep Editing", role: .cancel) { }
        } message: { Text(package.isDocument ? "You changed the marks on this PDF." : "You have marks on this copy.") }
        .alert("Couldn't Save Markup", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { }
        } message: { Text(error ?? "") }
        .sheet(item: $share) { share in ShareSheet(url: share.url) }
        .sheet(item: $savingPDF) { package in MarkupSavePDFSheet(package: package) }
    }

    @ToolbarContentBuilder private var noteToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
        ToolbarItem(placement: trailing(.primaryAction)) {
            Menu {
                Button("Save for Later") { save(revise: false) }
                Button("Save PDF to…") { saveNoteCopyPDF() }
            } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("More Actions")
                .accessibilityIdentifier("annotator-menu")
        }
        ToolbarItem(placement: trailing(.confirmationAction)) {
            Button("Revise with Claude") { save(revise: true) }.disabled(pages.isEmpty || model.markup.isReading)
        }
    }

    /// No Cancel: the ink is saved as it is drawn, so leaving discards nothing; Done leaves.
    @ToolbarContentBuilder private var documentToolbar: some ToolbarContent {
        // Share and Save PDF to… in one menu, as the note copy's: on the Duo's 466 pt outer display
        // four text items squeezed the title to “Re…” (2026-11-14).
        ToolbarItem(placement: trailing(.primaryAction)) {
            Menu {
                Button(isSharing ? "Preparing…" : "Share") { shareDocument() }
                    .disabled(pages.isEmpty || isSharing)
                Button("Save PDF to…") { if let saved = saveDocument(close: false) { savingPDF = saved } }
                    .disabled(pages.isEmpty || isSharing)
                    .accessibilityIdentifier("annotator-save-pdf")
            } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("More Actions")
                .accessibilityIdentifier("annotator-menu")
        }
        // Done: in the folding iPhone's vertical bar (landscape), the checkmark right under “…”
        // (2026-11-17, Eddie: “the done button should be in side bar under the three dots”).
        if MarkupDonePlacement.verticalBar(pad: UIDevice.current.userInterfaceIdiom == .pad, size: size) {
            ToolbarItem(placement: trailing(.primaryAction)) {
                Button { saveDocument(close: true) } label: { Label("Done", systemImage: MarkupDonePlacement.symbol) }
                    .disabled(pages.isEmpty && refusal == nil)
                    .accessibilityIdentifier("annotator-done")
            }
        } else {
            ToolbarItem(placement: trailing(.confirmationAction)) {
                Button("Done") { saveDocument(close: true) }.disabled(pages.isEmpty && refusal == nil)
                    .accessibilityIdentifier("annotator-done")
            }
        }
    }

    /// A trailing action's place: the top bar, or the bottom bar while the tool picker covers the top.
    private func trailing(_ placement: ToolbarItemPlacement) -> ToolbarItemPlacement {
        pickerCoversTop ? .bottomBar : placement
    }

    private func loadPages() async {
        guard let url = model.markup.pdfURL(package) else { return }
        // Every page is drawn below: a document longer than the limit is not opened here.
        let isDocument = package.isDocument
        let count = await Task.detached(priority: .userInitiated) {
            MaterializedFile.isPending(url) ? 0 : PDFDocument(url: url)?.pageCount ?? 0
        }.value
        if let refusal = PencilAnnotatorLimit.refusal(isDocument: isDocument, pageCount: count) {
            self.refusal = refusal
            return
        }
        let rendered = await MarkupPageRenderer.render(url)
        guard !Task.isCancelled else { return }
        pages = rendered.compactMap(UIImage.init(data:))
        // A document resumes with its saved ink. A note copy starts clean, as it always has (copies
        // saved by earlier builds stored ink in canvas points, which would land in the wrong place).
        let saved = package.isDocument ? model.markup.savedDrawings(package) : [:]
        drawings = pages.indices.map { index in saved[index].flatMap { try? PKDrawing(data: $0) } ?? PKDrawing() }
        savedDrawings = drawings
    }

    /// The ink by page index, in each page's Pencil space.
    private var inkByPage: [Int: PKDrawing] {
        Dictionary(uniqueKeysWithValues: drawings.enumerated().map { ($0.offset, $0.element) })
    }

    private var hasMarks: Bool {
        drawings.contains { !$0.strokes.isEmpty }
    }

    /// Pages whose ink differs from what is saved.
    private var changedPages: [Int] {
        drawings.indices.filter { !savedDrawings.indices.contains($0) || drawings[$0] != savedDrawings[$0] }
    }

    private func cancel() {
        hintSeen = true
        if package.isDocument {
            if changedPages.isEmpty { model.markup.selected = nil } else { showCancelChoices = true }
        } else if hasMarks { showCancelChoices = true }
        else { model.discardMarkup(package) }
    }

    /// The page with its ink: the drawing's data and the flattened PNG.
    private func flatten(_ index: Int) throws -> (drawing: Data, png: Data) {
        let page = pages[index], drawing = drawings[index]
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: page.size, format: format)
        let dark = package.page?.dark ?? false
        let image = renderer.image { rendering in
            let rect = CGRect(origin: .zero, size: page.size)
            page.draw(in: rect)
            // The ink as layers, highlights blended over the page's words (`MarkupInkLayers`).
            // Core Graphics draws an image y up: flip UIKit's y-down context first.
            let context = rendering.cgContext
            context.translateBy(x: 0, y: page.size.height)
            context.scaleBy(x: 1, y: -1)
            MarkupInkLayers.ink(drawing, size: page.size, dark: dark).draw(in: context, rect: rect, dark: dark)
        }
        guard let png = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
        return (drawing.dataRepresentation(), png)
    }

    private func save(revise: Bool) {
        hintSeen = true
        do {
            let flattened = try pages.indices.map(flatten)
            try model.markup.saveAnnotatedPages(flattened, for: package)
            guard let updated = model.markup.selected else { return }
            model.captureHighlights(updated, drawings: inkByPage)
            if revise { model.reviseMarkup(updated) }
            else { model.markup.selected = nil; model.markup.showInbox = true }
        } catch { self.error = error.localizedDescription }
    }

    /// Save PDF to… on a note's copy: its ink saved (as Save for Later does) without closing, then the picker.
    private func saveNoteCopyPDF() {
        hintSeen = true
        do {
            let flattened = try pages.indices.map(flatten)
            try model.markup.saveAnnotatedPages(flattened, for: model.markup.selected ?? package)
            guard let updated = model.markup.selected else { return }
            model.captureHighlights(updated, drawings: inkByPage)
            savingPDF = updated
        } catch { self.error = error.localizedDescription }
    }

    /// Drawing paused: the changed pages are saved after `autosaveDelay` (each change restarts it).
    private func scheduleAutosave() {
        autosave?.cancel()
        guard !changedPages.isEmpty, !pages.isEmpty else { return }
        autosave = Task { @MainActor in
            try? await Task.sleep(for: MarkupController.autosaveDelay)
            guard !Task.isCancelled else { return }
            autosave = nil
            saveDocument(close: false, highlights: false)
        }
    }

    /// The app leaving, the document closing: what is waiting for the pause is saved now, with
    /// its highlights.
    private func flushDocument(closing: Bool = false) {
        autosave?.cancel()
        autosave = nil
        guard !pages.isEmpty else { return }
        saveDocument(close: false, closing: closing)
    }

    /// Writes the changed pages' ink and flattened images; returns the package as saved.
    /// `highlights`: read them too (not at a pause in drawing, as a note's Mark Up).
    @discardableResult
    private func saveDocument(close: Bool, highlights: Bool = true, closing: Bool = false) -> MarkupPackage? {
        if highlights { hintSeen = true }
        // As saved so far (a closing save has no selection: the package as stored, with the pages
        // its pauses saved).
        let current = model.markup.selected.flatMap { $0.id == package.id ? $0 : nil } ?? model.markup.latest(package)
        do {
            let changed = changedPages
            if !changed.isEmpty {
                var pagesToSave: [Int: (drawing: Data, png: Data)] = [:]
                for index in changed { pagesToSave[index] = try flatten(index) }
                try model.markup.savePages(pagesToSave, for: current, select: !closing)
                savedDrawings = drawings
                highlightsPending = true
            }
            if highlights, highlightsPending {
                // Every page's ink: a document's highlights are what its ink shows now.
                model.captureHighlights(model.markup.latest(current), drawings: inkByPage)
                highlightsPending = false
            }
            if close { model.markup.selected = nil }
            return model.markup.selected ?? current
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    /// Saves, then shares one PDF of the document's pages with their ink.
    private func shareDocument() {
        guard let saved = saveDocument(close: false) else { return }
        isSharing = true
        let markup = model.markup
        Task {
            defer { isSharing = false }
            do { share = AppModel.ExportShare(url: try await Self.export(saved, markup: markup)) }
            catch { self.error = error.localizedDescription }
        }
    }

    private static func export(_ package: MarkupPackage, markup: MarkupController) async throws -> URL {
        guard let item = markup.shareItem(package) else { throw CocoaError(.fileNoSuchFile) }
        return try await Task.detached(priority: .userInitiated) {
            try await MarkupExport.annotatedPDF(for: item.package, in: item.folder)
        }.value
    }
}

/// "Saved to Research" over the pages' top for a few seconds after Save PDF to….
struct AnnotatorSavedNotice: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let packageID: String

    var body: some View {
        if model.markup.notice?.packageID == packageID {
            MarkupSavedNotice(packageID: packageID)
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, theme.space4)
                .padding(.vertical, theme.space2)
                .ecGlass(.control, in: Capsule())
                .padding(.top, theme.space3)
                .transition(.opacity)
        }
    }
}

/// The annotator's scrolling pages, each with its Pencil canvas (its own view: a shallow body).
private struct MarkupAnnotatorPages: View {
    @Environment(\.theme) private var theme
    let pages: [UIImage]
    @Binding var drawings: [PKDrawing]
    let showsHint: Bool
    let document: Bool
    /// A note copy drawn on the editor's dark page: ink shows as on a dark canvas.
    let dark: Bool
    /// An editor page's own width in points: shown no wider, so its text is the editor's size.
    let naturalWidth: CGFloat?
    let sawPencil: Bool
    let onPencil: () -> Void
    let onPickerCoversTop: (Bool) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: theme.space5) {
                if showsHint {
                    MarkupPencilHint(document: document)
                }
                ForEach(pages.indices, id: \.self) { index in
                    if drawings.indices.contains(index) {
                        ZStack {
                            Image(uiImage: pages[index]).resizable().scaledToFit()
                            PencilCanvas(drawing: $drawings[index], pageSize: pages[index].size, dark: dark,
                                         sawPencil: sawPencil, onPencil: onPencil, onPickerCoversTop: onPickerCoversTop)
                        }
                        .aspectRatio(pages[index].size.width / pages[index].size.height, contentMode: .fit)
                        // A note's editor page is never enlarged (its text stays the editor's size); an
                        // older Letter-sheet copy keeps its cap; a PDF uses the width.
                        .frame(maxWidth: document ? .infinity : (naturalWidth ?? theme.markupPageDisplayMax))
                        // The page casts the shadow, not the ink on it.
                        .background { (dark ? theme.editorBg.color : Color.white).shadow(color: Color.black.opacity(0.12), radius: 4, y: 2) }
                        .accessibilityLabel("Page \(index + 1)")
                    }
                }
            }
            .padding(theme.space4)
        }
    }
}

private enum MarkupPageRenderer {
    /// Each page drawn exactly at its Pencil page size (`MarkupExport.pixelSize`, scale 1), the
    /// space its ink is stored in.
    static func render(_ url: URL) async -> [Data] {
        await Task.detached(priority: .userInitiated) {
            guard !MaterializedFile.isPending(url), let document = PDFDocument(url: url) else { return [] }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return (0..<document.pageCount).compactMap { index in
                guard let page = document.page(at: index) else { return nil }
                let size = MarkupExport.pixelSize(forPoints: MarkupExport.displaySize(of: page))
                guard size.width > 0 else { return nil }
                let thumbnail = page.thumbnail(of: size, for: .mediaBox)
                return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
                    UIColor.white.setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                    thumbnail.draw(in: CGRect(origin: .zero, size: size))
                }
            }
        }.value
    }
}

/// One page's Pencil canvas. `drawing` is in the page's Pencil space (`pageSize`, the rendered
/// page image's pixels); the canvas shows it scaled to however wide the page is drawn, and
/// converts back as you write, so saved ink and flattened pages line up with the page at any width.
private struct PencilCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    let pageSize: CGSize
    let dark: Bool
    let sawPencil: Bool
    let onPencil: () -> Void
    let onPickerCoversTop: (Bool) -> Void

    private var style: UIUserInterfaceStyle { dark ? .dark : .light }

    private var policy: PKCanvasViewDrawingPolicy {
        switch PencilInputPolicy.make(isPad: UIDevice.current.userInterfaceIdiom == .pad, sawPencil: sawPencil) {
        case .anyInput: .anyInput
        case .pencilOnly: .pencilOnly
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> PencilCanvasView {
        let canvas = PencilCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        // Ink follows the page, not the app: on a white sheet or a light page it stays as chosen;
        // on a dark editor page PencilKit shows black ink white (and flattening does the same).
        canvas.overrideUserInterfaceStyle = style
        canvas.drawingPolicy = policy
        canvas.delegate = context.coordinator
        canvas.addGestureRecognizer(PencilTouchDetector { [weak coordinator = context.coordinator] in
            coordinator?.parent.onPencil()
        })
        canvas.didLayout = { [weak coordinator = context.coordinator] view in
            coordinator?.show(in: view)
            coordinator?.guardScroll(above: view)
        }
        DispatchQueue.main.async {
            let picker = PKToolPicker()
            picker.colorUserInterfaceStyle = style
            picker.setVisible(true, forFirstResponder: canvas)
            picker.addObserver(canvas)
            picker.addObserver(context.coordinator)
            context.coordinator.canvas = canvas
            context.coordinator.picker = picker
            canvas.becomeFirstResponder()
        }
        return canvas
    }
    func updateUIView(_ view: PencilCanvasView, context: Context) {
        context.coordinator.parent = self
        if view.drawingPolicy != policy { view.drawingPolicy = policy }
        context.coordinator.show(in: view)
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate, PKToolPickerObserver {
        var parent: PencilCanvas
        var picker: PKToolPicker?
        weak var canvas: PKCanvasView?

        /// Where the floating palette is: over the top bar or not (`ToolPickerPlacement`).
        func toolPickerFramesObscuredDidChange(_ toolPicker: PKToolPicker) { reportPlacement(toolPicker) }
        func toolPickerVisibilityDidChange(_ toolPicker: PKToolPicker) { reportPlacement(toolPicker) }

        private func reportPlacement(_ toolPicker: PKToolPicker) {
            guard let canvas, let window = canvas.window, toolPicker.isVisible else { return }
            let obscured = toolPicker.frameObscured(in: canvas)
            let inWindow = obscured.isNull ? obscured : canvas.convert(obscured, to: window)
            let barBottom = window.safeAreaInsets.top + 64
            parent.onPickerCoversTop(ToolPickerPlacement.coversTopBar(obscured: inWindow, window: window.bounds, barBottom: barBottom))
        }
        /// The page-space drawing and width the canvas shows now; a change from outside or a new
        /// width (the Duo folding, rotation) redraws it.
        private var shown: PKDrawing?
        private var shownWidth: CGFloat = 0
        /// What this coordinator last put on the canvas (canvas points): its echo is not a stroke,
        /// whether PencilKit reports it while it is being set or later.
        private var placed: PKDrawing?
        private var placing = false
        init(_ parent: PencilCanvas) { self.parent = parent }

        func show(in view: PKCanvasView) {
            // Setting the drawing lays the canvas out, which calls back here: one placement at a time.
            guard !placing else { return }
            let width = view.bounds.width
            guard width > 0, parent.pageSize.width > 0 else { return }
            guard parent.drawing != shown || width != shownWidth else { return }
            shown = parent.drawing
            shownWidth = width
            placing = true
            view.drawing = MarkupExport.canvasDrawing(parent.drawing, canvasWidth: width, pageWidth: parent.pageSize.width)
            placing = false
            placed = view.drawing
        }

        /// One palm guard on the pages' scroll view, added by whichever canvas finds it first.
        private var guarded = false
        func guardScroll(above view: UIView) {
            guard !guarded else { return }
            var ancestor = view.superview
            while let candidate = ancestor, !(candidate is UIScrollView) { ancestor = candidate.superview }
            guard let scroll = ancestor as? UIScrollView else { return }
            guarded = true
            PalmGuardRecognizer.install(on: scroll)
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            let width = canvasView.bounds.width
            if placing { return }
            if let placed, canvasView.drawing == placed { return }
            placed = nil   // the writer moved on: even an undo back to it is a change
            guard width > 0, parent.pageSize.width > 0 else { return }
            let page = MarkupExport.pageDrawing(canvasView.drawing, canvasWidth: width, pageWidth: parent.pageSize.width)
            shown = page
            shownWidth = width
            parent.drawing = page
        }
    }
}

/// Keeps a resting hand from scrolling the pages (`PalmScrollGuard`). It sits on the pages'
/// scroll view, sees every touch there (finger and Pencil) and never recognizes: it only turns
/// the scroll view's own pan (and, while the Pencil is down, pinch) off and on. A brief, small
/// palm nudge right before the Pencil touches is rolled back (`PalmScrollGuard.shouldUndoNudge`);
/// an intentional scroll, a sustained hold, or a two-finger pinch is never snapped back.
final class PalmGuardRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private weak var scroll: UIScrollView?
    private var rule = PalmScrollGuard()
    private var fingers: Set<UITouch> = []
    private var pencils: Set<UITouch> = []
    private var offsetAtFingerDown: CGPoint?
    private var fingerDownAt: TimeInterval?
    private var graceEnd: DispatchWorkItem?

    static func install(on scroll: UIScrollView) {
        guard !(scroll.gestureRecognizers ?? []).contains(where: { $0 is PalmGuardRecognizer }) else { return }
        let palmGuard = PalmGuardRecognizer(scroll: scroll)
        scroll.addGestureRecognizer(palmGuard)
        let hover = UIHoverGestureRecognizer(target: palmGuard, action: #selector(hovered(_:)))
        hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        hover.delegate = palmGuard
        scroll.addGestureRecognizer(hover)
    }

    /// Takes the guard (and its hover watcher) off `scroll` and lets it scroll and zoom again.
    static func uninstall(from scroll: UIScrollView) {
        for recognizer in scroll.gestureRecognizers ?? [] where recognizer is PalmGuardRecognizer
            || (recognizer is UIHoverGestureRecognizer && recognizer.delegate is PalmGuardRecognizer) {
            scroll.removeGestureRecognizer(recognizer)
        }
        scroll.panGestureRecognizer.isEnabled = true
        scroll.pinchGestureRecognizer?.isEnabled = true
    }

    private init(scroll: UIScrollView) {
        self.scroll = scroll
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Drops touches that UIKit already ended or cancelled without routing back here, so a stale
    /// finger entry can never freeze `offsetAtFingerDown` and cause a later jump.
    private func pruneEndedTouches() {
        fingers = fingers.filter { $0.phase != .ended && $0.phase != .cancelled }
        pencils = pencils.filter { $0.phase != .ended && $0.phase != .cancelled }
        if pencils.isEmpty { rule.pencilDown = false }
        if fingers.isEmpty {
            rule.palmDown = false
            offsetAtFingerDown = nil
            fingerDownAt = nil
        }
    }

    private func apply() {
        guard let scroll else { return }
        let t = now
        let panAllowed = !rule.blocksScroll(at: t, fingerCount: fingers.count, isZooming: scroll.isZooming, isDragging: scroll.isDragging)
        if scroll.panGestureRecognizer.isEnabled != panAllowed { scroll.panGestureRecognizer.isEnabled = panAllowed }
        let pinchAllowed = !rule.blocksPinch(at: t)
        if let pinch = scroll.pinchGestureRecognizer, pinch.isEnabled != pinchAllowed { pinch.isEnabled = pinchAllowed }
    }

    /// Undoes only a brief, small palm nudge right before the Pencil (or the palm's full width)
    /// arrived; never snaps back after a real scroll, a sustained hold, or during a pinch-zoom.
    private func undoPalmScroll() {
        guard let scroll, let offset = offsetAtFingerDown, let downAt = fingerDownAt else { return }
        offsetAtFingerDown = nil
        fingerDownAt = nil
        guard PalmScrollGuard.shouldUndoNudge(from: offset, to: scroll.contentOffset, elapsed: now - downAt,
                                              zooming: scroll.isZooming || fingers.count >= 2) else { return }
        let inset = scroll.adjustedContentInset
        let minX = -inset.left
        let minY = -inset.top
        let maxX = max(minX, scroll.contentSize.width + inset.right - scroll.bounds.width)
        let maxY = max(minY, scroll.contentSize.height + inset.bottom - scroll.bounds.height)
        let clamped = CGPoint(x: min(max(offset.x, minX), maxX), y: min(max(offset.y, minY), maxY))
        if scroll.contentOffset != clamped { scroll.setContentOffset(clamped, animated: false) }
    }

    @objc private func hovered(_ hover: UIHoverGestureRecognizer) {
        rule.hovering = hover.state == .began || hover.state == .changed
        if !rule.hovering && !rule.pencilDown { lifted() }
        apply()
    }

    private func lifted() {
        rule.pencilLifted = now
        graceEnd?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.apply() }
        graceEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + PalmScrollGuard.grace + 0.02, execute: work)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        pruneEndedTouches()
        for touch in touches {
            if touch.type == .pencil {
                pencils.insert(touch)
                rule.pencilDown = true
                if !fingers.isEmpty { apply(); undoPalmScroll() }
            } else {
                if fingers.isEmpty, !rule.blocksScroll(at: now),
                   let scroll, !scroll.isZooming, !scroll.isDecelerating {
                    offsetAtFingerDown = scroll.contentOffset
                    fingerDownAt = now
                }
                fingers.insert(touch)
                if fingers.count >= 2 {
                    // Two fingers on screen: intentional pinch-zoom or pan, never a palm nudge.
                    rule.palmDown = false
                    offsetAtFingerDown = nil
                    fingerDownAt = nil
                } else {
                    notePalm(touch)
                }
            }
        }
        apply()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        pruneEndedTouches()
        if fingers.count < 2, !(scroll?.isZooming ?? false) {
            for touch in touches where touch.type != .pencil { notePalm(touch) }
        }
        apply()
    }

    private func notePalm(_ touch: UITouch) {
        guard !rule.palmDown, fingers.count < 2, !(scroll?.isZooming ?? false),
              PalmScrollGuard.isPalm(radius: touch.majorRadius) else { return }
        rule.palmDown = true
        apply()
        undoPalmScroll()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { end(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { end(touches) }

    private func end(_ touches: Set<UITouch>) {
        let hadPencil = !pencils.isEmpty
        pencils.subtract(touches)
        fingers.subtract(touches)
        if hadPencil && pencils.isEmpty {
            rule.pencilDown = false
            lifted()
        }
        if fingers.isEmpty {
            rule.palmDown = false
            offsetAtFingerDown = nil
            fingerDownAt = nil
        }
        apply()
        if fingers.isEmpty && pencils.isEmpty { state = .failed }
    }

    override func reset() {
        super.reset()
        fingers.removeAll()
        pencils.removeAll()
        rule.pencilDown = false
        rule.palmDown = false
        offsetAtFingerDown = nil
        fingerDownAt = nil
        apply()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Reports the first Apple Pencil touch once its stroke ends (so the policy never changes under
/// that stroke) and never recognizes: drawing and scrolling are untouched. It sees Pencil touches only.
final class PencilTouchDetector: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let onPencil: () -> Void
    private var reported = false
    private var touching = false

    init(onPencil: @escaping () -> Void) {
        self.onPencil = onPencil
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if reported { state = .failed; return }
        touching = touches.contains { $0.type == .pencil }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish() }

    private func finish() {
        if touching && !reported {
            reported = true
            onPencil()
        }
        touching = false
        state = .failed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

private final class PencilCanvasView: PKCanvasView {
    var didLayout: ((PencilCanvasView) -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        didLayout?(self)
    }
}

struct MarkupScannerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if model.markup.pendingScans.isEmpty {
            DocumentCamera { pages in
                do {
                    _ = try model.markup.importScans(pages)
                    model.markup.showScanner = false
                } catch {
                    model.markup.pendingScans = pages
                }
            } cancel: { model.markup.showScanner = false }
        } else {
            NavigationStack {
                // Scans match printed note copies only: an imported PDF has no note to revise, and
                // a live-editor markup was never printed.
                List(model.markup.packages.filter { !$0.isDocument && !$0.isOverlay }) { package in
                    Button(package.displayTitle) {
                        do {
                            _ = try model.markup.importScans(model.markup.pendingScans, fallback: package)
                            model.markup.pendingScans = []
                            model.markup.showScanner = false
                        } catch { model.report(error, title: "Couldn't Match Markup") }
                    }
                }
                .navigationTitle("Choose the Note")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.markup.pendingScans = []; model.markup.showScanner = false } } }
            }
            .font(theme.ui(theme.uiSize))
        }
    }
}

private struct DocumentCamera: UIViewControllerRepresentable {
    var completion: ([Data]) -> Void
    var cancel: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController(); controller.delegate = context.coordinator; return controller
    }
    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) { }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: DocumentCamera
        init(parent: DocumentCamera) { self.parent = parent }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            parent.completion((0..<scan.pageCount).compactMap { scan.imageOfPage(at: $0).pngData() })
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { parent.cancel() }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { parent.cancel() }
    }
}
#endif
