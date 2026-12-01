import SwiftUI
import UniformTypeIdentifiers

/// Root: sidebar, list and detail. The Mac draws its own title-bar row (sidebar + compose
/// beside the traffic lights); iPad uses a three-column split; iPhone a navigation stack.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The split's detail column (unmeasured: wide), for where the Markup review goes.
    @State private var detailWidth = CGFloat.infinity
    /// The whole split (unmeasured: wide), for whether the open columns sit beside the note or over it.
    @State private var splitWidth = CGFloat.infinity
    /// The split's height (unmeasured: tall), for whether its note bar is horizontal.
    @State private var splitHeight = CGFloat.infinity
    /// Bumped when the split changes its display mode by itself (`splitVisibility`).
    @State private var splitDrift = 0
    /// Where the split could not tile though the fit rule said it could (`SplitColumnsBridge.tileRefused`):
    /// at that width, with or without the list, the columns go over the note.
    @State private var splitTileRefused: (width: CGFloat, withList: Bool)?
    #endif
    @Environment(\.undoManager) private var undoManager
    @State private var promptText = ""

    // The body is split in three (shell, presentations, more presentations): one modifier chain this
    // long is more than Xcode 26's type checker finishes in time for iOS.
    var body: some View {
        @Bindable var model = model
        presentations
        .sheet(isPresented: $model.showGranolaPicker) {
            GranolaPicker()
        }
        .sheet(isPresented: $model.showProjectGranolaFolderPicker, onDismiss: {
            model.projectGranolaFolderPickerTarget = nil
        }) {
            if let folder = model.projectGranolaFolderPickerTarget {
                ProjectGranolaFolderPicker(folder: folder)
            }
        }
        .onChange(of: model.isUsable) {
            if !model.isUsable { dismissProjectGranolaFolderPicker() }
        }
        .onChange(of: model.libraryURL) { dismissProjectGranolaFolderPicker() }
        .sheet(isPresented: $model.showNotePicker) {
            NotePicker()
        }
        .sheet(item: $model.addToRequest) { request in
            AddToSheet(request: request)
        }
        .sheet(item: $model.speakerLabels, onDismiss: { model.closeLabelSpeakers() }) { session in
            LabelSpeakersSheet(session: session)
        }
        .overlay(alignment: .bottom) { AddToNotice() }
        #if os(macOS)
        .sheet(isPresented: $model.showMoveLibrarySheet) {
            CloudLibraryMigrationView()
        }
        .sheet(isPresented: $model.showLinkImport) {
            LinkImportSheet()
        }
        #endif
        .sheet(isPresented: $model.showIncomingProjectFile) {
            if let request = model.incomingProjectFile {
                IncomingProjectFileSheet(request: request)
                    .interactiveDismissDisabled()
            }
        }
        .onChange(of: model.isUsable) { model.incomingFileUsabilityChanged() }
        .sheet(item: $model.projectShare, onDismiss: { model.closeProjectShare() }) { request in
            ProjectShareSheet(model: model, request: request)
        }
        .sheet(item: $model.projectPrint, onDismiss: { model.didDismissProjectPrint() }) { request in
            ProjectPrintSheet(model: model, request: request)
        }
        .sheet(isPresented: $model.showIncomingProjectPackage) {
            if let request = model.incomingProjectPackage {
                IncomingProjectSheet(model: model, request: request)
                    .interactiveDismissDisabled()
            }
        }
        .fileImporter(isPresented: $model.showProjectFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) {
            model.finishProjectFileImport($0)
        }
        #if os(iOS)
        // The recording screen fills the iPhone: the words as they are spoken, one big button.
        .fullScreenCover(isPresented: $model.showVoiceMemo) {
            VoiceRecordingScreen()
        }
        #else
        .sheet(isPresented: $model.showVoiceMemo) {
            VoiceMemoSheet()
        }
        #endif
        #if os(iOS)
        .sheet(isPresented: $model.showSettings) {
            SettingsView()
        }
        #endif
        #if os(iOS)
        .sheet(isPresented: $model.showFolderPicker) {
            FolderPicker { url in model.useFolder(url) }
                .ignoresSafeArea()
        }
        // Bold Text: everything above, sheets included, draws its chrome one weight heavier.
        .modifier(LegibilityWeightTheme())
        #endif
    }

    private var shell: some View {
        Group {
            if model.lock.isLocked {
                LockView()
            } else if !model.hasLibrary {
                if model.isResolvingLibrary {
                    theme.mainBg.color.ignoresSafeArea()   // asking iCloud for the library
                } else {
                    ChooseLibraryView()
                }
            } else if isCompact {
                #if os(iOS)
                PhoneShell()
                #endif
            } else {
                #if os(macOS)
                MacShell()
                #else
                split
                #endif
            }
        }
        .tint(theme.accent.color)
        #if os(iOS)
        // An iPhone Duo folding or unfolding (or a resized iPad window) crosses the size class
        // mid-session: the writer's place moves to the other shell, without an animated push.
        .onChange(of: isCompact) { _, compact in
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if compact { model.layoutBecameCompact() } else { model.layoutBecameRegular() }
            }
        }
        #endif
        .alert(model.prompt?.title ?? "", isPresented: Binding(get: { model.prompt != nil }, set: { if !$0 { model.prompt = nil } }), presenting: model.prompt) { request in
            TextField(request.placeholder, text: $promptText)
            Button(request.confirm) { request.action(promptText.trimmingCharacters(in: .whitespacesAndNewlines)) }
            Button("Cancel", role: .cancel) { request.cancel() }
        }
        .onChange(of: model.prompt?.id) { promptText = model.prompt?.initial ?? "" }
        .onAppear { model.undoManager = undoManager }
        .onChange(of: undoManager) { model.undoManager = undoManager }
    }

    private var presentations: some View {
        @Bindable var model = model
        return shell
        .alert(AppCopy.emptyTrashTitle, isPresented: $model.confirmEmptyTrash) {
            Button(AppCopy.emptyTrashConfirm) { model.emptyTrash() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(AppCopy.emptyTrashMessage)
        }
        #if os(iOS)
        .modifier(OnDeviceLibraryAlerts())
        #endif
        // A background job's error waits for unlock: an alert must not show over the lock screen.
        .alert(model.errorTitle, isPresented: Binding(get: { model.errorMessage != nil && !model.lock.isLocked },
                                                      set: { if !$0 && !model.lock.isLocked { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: $model.showGlobalSearch) {
            SearchPanel()
        }
        .sheet(item: $model.noteSplitPreview) { _ in
            NoteSplitView()
        }
        .sheet(isPresented: $model.showNoteSettings) {
            NoteSettingsView()
        }
        #if os(iOS)
        .sheet(item: $model.exportShare) { share in ShareSheet(url: share.url) }
        .sheet(isPresented: $model.showHistorySheet) {
            NavigationStack(path: $model.phonePath) {
                NoteHistoryListView()
                    .navigationDestination(for: AppModel.PhoneRoute.self) { route in
                        if case .historyVersion(_) = route { NoteHistoryVersionView() }
                    }
            }
        }
        #endif
        .sheet(isPresented: $model.showNotionSend) {
            if let draft = model.notionDraft { NotionSendSheet(draft: draft, ledger: model.notionSent) }
        }
        .sheet(isPresented: Binding(get: { model.markup.showInbox }, set: { model.markup.showInbox = $0 }),
               onDismiss: { model.markupInboxDismissed() }) {
            MarkupInboxView()
        }
        #if os(macOS)
        // The Mac's markup mode (2026-11-18): a document opened from Mark Up, the inbox or a highlight.
        .sheet(item: Binding(get: { MacMarkUpButton.isAvailable ? model.markup.selected.flatMap { $0.isDocument ? $0 : nil } : nil },
                             set: { if $0 == nil { model.markup.selected = nil } })) { package in
            MacMarkupSheet(package: package)
        }
        #endif
        #if os(iOS)
        .sheet(isPresented: Binding(get: { reviewIsSheet && model.markup.reviewPackage != nil }, set: { if !$0 && reviewIsSheet { model.closeMarkupReview() } })) {
            MarkupReviewView()
        }
        .fullScreenCover(item: Binding(get: { model.markup.selected }, set: { model.markup.selected = $0 })) { package in
            MarkupAnnotatorView(package: package)
        }
        .modifier(MarkupOverlayPresentations())
        .sheet(isPresented: Binding(get: { model.markup.showScanner }, set: { model.markup.showScanner = $0 })) {
            MarkupScannerView()
                .ignoresSafeArea()
        }
        .sheet(isPresented: $model.showAnnotateImport, onDismiss: { model.annotateImportDismissed() }) {
            AnnotateImportSheet()
        }
        #endif
        .modifier(BookReaderPresentation())
    }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    #if os(iOS)
    /// The Markup review is a sheet on the phone and wherever the side panel would squeeze the note.
    private var reviewIsSheet: Bool { isCompact || !theme.markupReviewFitsBeside(detailWidth: detailWidth) }
    #endif

    private func dismissProjectGranolaFolderPicker() {
        model.showProjectGranolaFolderPicker = false
        model.projectGranolaFolderPickerTarget = nil
    }

    #if os(iOS)
    /// iPad: sidebar | list | detail, a three-column split. The system sidebar button stays hidden:
    /// ours is the only one, at the top leading corner whether the columns are open (the sidebar's
    /// bar) or away (the note's bar), left of compose as in a chat app's title bar.
    private var split: some View {
        splitColumns
            .onGeometryChange(for: CGSize.self) { $0.size } action: { splitWidth = $0.width; splitHeight = $0.height }
    }

    /// The note bar names Edit, Mark Up and Claude (the iPad; the Duo unfolded in portrait).
    private var noteBarTitled: Bool {
        NoteBarTitles.shown(pad: UIDevice.current.userInterfaceIdiom == .pad,
                            size: CGSize(width: splitWidth, height: splitHeight))
    }

    /// What `SplitColumnsBridge` asks of the split: the open columns beside the note or over it.
    private var splitColumnsPlan: SplitColumnsPlan? {
        let refused = splitTileRefused.map { $0.width == splitWidth && $0.withList == model.listColumnVisible } ?? false
        return SplitColumnsPlan.plan(open: model.columnVisibility != .detailOnly, withList: model.listColumnVisible,
                                     width: splitWidth, tileRefused: refused, theme: theme)
    }

    private func refuseSplitTile() {
        let withList = model.listColumnVisible
        guard splitTileRefused?.width != splitWidth || splitTileRefused?.withList != withList else { return }
        splitTileRefused = (splitWidth, withList)
    }

    /// The split's own behavior agrees with the plan (`SplitColumnsStyle`).
    private var splitColumnsStyle: SplitColumnsStyle { SplitColumnsStyle(overlay: splitColumnsPlan?.behavior == .overlay) }

    /// The split shows the model's drawer and never writes it back. Every way to show or hide the
    /// columns goes through the model (the sidebar button, ⌃⌘S, the swipes, a tap on the note,
    /// Focus, Mark Up); what the split reports on its own is a layout artifact: a split made to
    /// replace the other one (a sidebar note opening beside the sidebar) reported “detail only”
    /// from its first layout and closed the drawer (2026-11-14). Such a change puts the plan back.
    private var splitVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(get: { model.columnVisibility }, set: { reported in
            guard (reported != .detailOnly) != (model.columnVisibility != .detailOnly) else { return }
            splitDrift &+= 1
        })
    }

    @ViewBuilder private var splitColumns: some View {
        if model.listColumnVisible {
            NavigationSplitView(columnVisibility: splitVisibility) {
                splitSidebar
            } content: {
                ListColumn()
                    .disabled(model.isMarkingUp)
                    .navigationSplitViewColumnWidth(min: theme.listMinWidth, ideal: theme.listWidth, max: theme.listMaxWidth)
            } detail: {
                splitDetail
            }
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewStyle(splitColumnsStyle)
        } else {
            NavigationSplitView(columnVisibility: splitVisibility) {
                splitSidebar
            } detail: {
                splitDetail
            }
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewStyle(splitColumnsStyle)
        }
    }

    private var splitSidebar: some View {
        SidebarView()
            // On the sidebar column, where SwiftUI reads it: the split draws no sidebar button of
            // its own on a detail shown alone (ours is the only one, and none while marking up).
            .toolbar(removing: .sidebarToggle)
            // Marking up keeps the columns where they are (the note doesn't move) but out of reach.
            .disabled(model.isMarkingUp)
            .modifier(IPadPanelSwipeGesture(allowsLeft: true, allowsRight: false))
            .navigationSplitViewColumnWidth(min: theme.drawerMin, ideal: theme.sidebarWidth, max: theme.drawerMax)
            .toolbar {
                if !model.isMarkingUp {
                    ToolbarItem(placement: .topBarLeading) { SidebarButton() }
                    ToolbarItem(placement: .primaryAction) { ComposeButton() }
                }
            }
    }

    private var splitDetail: some View {
        IPadDetailColumn(reviewBeside: !reviewIsSheet)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
            .background {
                SplitColumnsBridge(plan: splitColumnsPlan, revision: splitDrift,
                                   dismiss: { model.setDrawer(open: false) },
                                   tileRefused: refuseSplitTile)
            }
            .modifier(IPadPanelSwipeGesture(allowsLeft: false, allowsRight: true))
            .toolbar {
                if model.isMarkingUp {
                    MarkupOverlayToolbar(model: model, showsTitle: true, verticalBar: !noteBarTitled && splitWidth > 0)
                } else if !model.isFocus && model.openSheet != nil && !model.showsPage && model.showsProject == nil && model.projectPreview == nil {
                    // Named as well as drawn where the bar is horizontal (`NoteBarTitles`).
                    NoteBarItems(model: model, placement: model.noteActionPlacement(.primaryAction), titled: noteBarTitled)
                }
                // The pen on a PDF or picture in the detail (`TopCornerItems`).
                TopCornerItems(model: model, placement: model.noteActionPlacement(.primaryAction), detail: true, titled: noteBarTitled)
                // `.topBarLeading`: in the detail column `.navigation` lands among the trailing items.
                if !model.sidebarVisible && !model.isFocus && !model.isMarkingUp {
                    ToolbarItem(placement: .topBarLeading) { SidebarButton() }
                    ToolbarItem(placement: .topBarLeading) { ComposeButton() }
                }
            }
    }
    #endif
}

#if os(iOS)
private struct OnDeviceLibraryAlerts: ViewModifier {
    @Environment(AppModel.self) private var model

    private var transferResultTitle: String {
        guard let result = model.onDeviceLibraryTransferResult else { return "" }
        let noun = result.noteCount == 1 ? "note" : "notes"
        return "Brought \(result.noteCount) \(noun) into \(result.folderName)"
    }

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .alert(model.onDeviceLibraryOfferTitle, isPresented: $model.showOnDeviceLibraryOffer) {
                Button("Bring Them") { model.bringOnDeviceLibraryIntoICloud() }
                    .keyboardShortcut(.defaultAction)
                Button("Not Now", role: .cancel) { model.deferOnDeviceLibraryTransferAndUseICloud() }
            }
            .alert(transferResultTitle,
                   isPresented: Binding(get: { model.onDeviceLibraryTransferResult != nil },
                                        set: { if !$0 { model.dismissOnDeviceLibraryTransferResult() } })) {
                Button("Open Folder") { model.openBroughtOnDeviceFolder() }
                Button("Done", role: .cancel) { model.dismissOnDeviceLibraryTransferResult() }
            }
            .alert(model.onDeviceLibraryDeleteTitle, isPresented: $model.confirmDeleteOnDeviceLibrary) {
                Button("Delete Them", role: .destructive) { model.deleteOnDeviceLibraryNotes() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(model.onDeviceLibraryDeleteMessage)
            }
    }
}
#endif

#if os(iOS)
private struct IPadPanelSwipeGesture: ViewModifier {
    @Environment(AppModel.self) private var model
    let allowsLeft: Bool
    let allowsRight: Bool

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 20).onEnded { value in
                guard !model.isMarkingUp, abs(value.translation.width) >= 60,
                      abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
                if allowsLeft, value.translation.width < 0 { model.setDrawer(open: false) }
                if allowsRight, value.translation.width > 0, value.startLocation.x <= 28 { model.setDrawer(open: true) }
            }, including: .gesture
        )
    }
}

private struct IPadDetailColumn: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    /// The review fits beside the note (`Theme.markupReviewFitsBeside`); else `ContentView`'s sheet shows it.
    let reviewBeside: Bool

    var body: some View {
        let review = reviewBeside && model.markup.reviewPackage != nil
        // Open Beside: two equal columns, each with its title. A markup review beside the note
        // takes its place (as on the Mac) without closing it; Focus and Insights hide it.
        let beside = model.isBesidePaneVisible && !review
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if beside && detailShowsNote {
                    BesideHeader(title: model.openSheetMeta?.title ?? "")
                }
                DetailColumn()
            }
            .frame(maxWidth: .infinity)
            if beside {
                Rectangle().fill(theme.mdHr.color).frame(width: theme.glassBorderWidth)
                BesidePane()
                    .disabled(model.isMarkingUp)
                    .frame(maxWidth: .infinity)
            }
            if review {
                Rectangle().fill(theme.mdHr.color).frame(width: theme.glassBorderWidth)
                MarkupReviewView(sidePanel: true)
                    .frame(width: theme.markupReviewPanelWidth)
            }
        }
    }

    /// The detail is the open note (not Insights, a project page or one of its items, which carry their own titles).
    private var detailShowsNote: Bool {
        model.openSheet != nil && !model.showsPage && model.projectReadAllFolder == nil
            && model.projectPreview == nil && model.showsProject == nil
    }
}
#endif

/// Open With / Share always asks where the file belongs, even when a project is already selected:
/// All first (2026-11-18, for a file All can show), then the projects.
struct IncomingProjectFileSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let request: IncomingProjectFileRequest

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space5) {
            Text("Add \(request.url.lastPathComponent) to…")
                .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            if model.incomingProjectFileImportingID == request.id {
                ProgressView("Adding…")
                    .controlSize(.small)
                    .foregroundStyle(theme.textMuted.color)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // All Notes first (2026-11-18): an upload is a new note or a file among All Notes.
                    if model.incomingFileCanGoToAll(request) {
                        choice(SidebarView.allNotesTitle, icon: "tray.full") { Task { await model.addIncomingFileToAll(request) } }
                    }
                    ForEach(model.incomingProjectChoices) { project in
                        choice(project.name, icon: "square.stack") { Task { await model.addIncomingFile(request, to: project.folder) } }
                    }
                }
            }
            HStack {
                Button("Cancel") { model.dismissIncomingFile(request) }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSize, .medium))
                    .foregroundStyle(theme.textMuted.color)
                    .disabled(model.incomingProjectFileImportingID == request.id)
                Spacer()
                Button("New Project…") { model.newProjectForIncomingFile(request) }
                    .buttonStyle(.plain)
                    .font(theme.ui(theme.uiSize, .medium))
                    .foregroundStyle(theme.textPrimary.color)
                    .disabled(model.incomingProjectFileImportingID == request.id)
            }
        }
        .font(theme.ui(theme.uiSize))
        .padding(theme.space6)
        .frame(minWidth: 320, idealWidth: 390, minHeight: 300, idealHeight: 440)
        .background(theme.mainBg.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Choose a Project")
    }

    private func choice(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: theme.space3) {
                Image(systemName: icon)
                    .foregroundStyle(theme.iconFg.color)
                    .frame(minWidth: theme.drawerIconSize + theme.space2)   // one column for every glyph
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: theme.space3)
                Image(systemName: "chevron.right")
                    .font(theme.glyph(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textMuted.color)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, theme.drawerRowPadX)
            .rowFrame(height: theme.drawerRowHeightForDevice)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.incomingProjectFileImportingID == request.id)
        .accessibilityLabel("Add to \(title)")
    }
}

/// Show / hide the drawer (sidebar.left), mirroring View > Hide Sidebar (⌃⌘S).
struct SidebarButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.toggleSidebar() } label: {
            Label(model.sidebarVisible ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left")
        }
        .help(model.sidebarVisible ? "Hide Sidebar (⌃⌘S)" : "Show Sidebar (⌃⌘S)")
    }
}

/// "New Note" (square.and.pencil), as in the title bar of a chat app.
struct ComposeButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.newSheet() } label: {
            Label("New Note", systemImage: "square.and.pencil")
        }
        .help("New Note (⌘N)")
        .disabled(!model.hasLibrary)
    }
}

/// Shown on macOS until a library folder is chosen.
struct ChooseLibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: theme.space5) {
            Text("JC Pad")
                .font(theme.ui(22, .medium))
                .foregroundStyle(theme.textPrimary.color)
            Text("Choose the folder that holds your notes.\nEvery note is a Markdown file; every folder is a folder.")
                .font(theme.ui(theme.uiSize))
                .foregroundStyle(theme.textMuted.color)
                .multilineTextAlignment(.center)
            #if os(macOS)
            Button("Choose Folder…") { model.chooseLibrary() }
                .primaryAction(theme, large: true)
            #else
            Button("Choose Folder…") { model.showFolderPicker = true }
                .primaryAction(theme, large: true)
            #endif
            if model.cloudLibraryUnavailable {
                Text("Turn on iCloud Drive to sync JC Pad")
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.mainBg.color)
    }
}
