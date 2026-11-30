import SwiftUI
import SelfDriveKit
#if os(macOS)
import AppKit
#endif

@main
struct ECPadApp: App {
    @State private var model = AppModel(aiActivation: LibraryAIActivation.fromProcess(), scopeDefaults: .standard)
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    var body: some Scene {
        #if os(macOS)
        Window("EC Pad", id: "main") { root }
            .windowStyle(.hiddenTitleBar)
            .windowToolbarStyle(.unifiedCompact)
            .defaultSize(width: Theme.standard.windowDefaultWidth, height: Theme.standard.windowDefaultHeight)
            .commands { AppCommands(model: model) }
        Window("Keyboard Shortcuts", id: KeyboardShortcutsView.windowID) {
            KeyboardShortcutsView().environment(\.theme, .standard)
        }
            .windowResizability(.contentSize)
            .restorationBehavior(.disabled)
        Settings {
            Group {
                if model.lock.isLocked { LockView() } else { SettingsView() }
            }
            .environment(model)
            .environment(\.theme, .standard)
            .onOpenURL { model.receiveIncomingFile($0) }
        }
            .windowResizability(.contentMinSize)
        #else
        WindowGroup {
            root.onOpenURL { model.receiveIncomingFile($0) }
        }
            .commands { AppCommands(model: model) }
        #endif
    }

    private var root: some View {
        ContentView()
            .environment(model)
            .environment(\.theme, .standard)
            .selfDriveEnabled(session: ECPadSelfDrive.shared, enableKeyboardShortcut: false)
            .task {
                #if os(macOS)
                appDelegate.model = model
                model.loginItem.applyDefault()
                #endif
                model.bootstrap()
                VoiceShortcutInbox.model = model  // a Shortcut that launched the app records now
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    // The Mac comes back (and rescans) once per activation, from didBecomeActive.
                    #if os(iOS)
                    model.sceneBecameActive()
                    #endif
                case .inactive: model.flushSave()
                case .background:
                    #if os(iOS)
                    model.sceneEnteredBackground()
                    #else
                    model.appWentAway()
                    #endif
                @unknown default: break
                }
            }
            #if os(macOS)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in model.appWentAway() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.appCameBack()
                Task { await model.refresh() }
            }
            #else
            // App-switcher snapshot: cover the window whenever the scene isn't active.
            .overlay {
                if scenePhase != .active && model.lock.isEnabled { PrivacyCover() }
            }
            #endif
    }
}

#if os(macOS)
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var pendingURLs: [URL] = []
    weak var model: AppModel? {
        didSet {
            EditorScrollView.onSwipe = { [weak model] hide in model?.stepPanes(hide: hide) }
            if let model {
                pendingURLs.forEach(model.receiveIncomingFile)
                pendingURLs.removeAll()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        model?.flushSave()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let model { urls.forEach(model.receiveIncomingFile) }
        else { pendingURLs.append(contentsOf: urls) }
    }
}
#endif

/// Menu bar (macOS) and hardware-keyboard shortcuts (iPad). Every shortcut comes from
/// `AppShortcut`, which tests check against the system's own (Find, Close, text editing).
struct AppCommands: Commands {
    let model: AppModel
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Note") { model.newSheet() }
                .keyboardShortcut(AppShortcut.newNote)
                .disabled(!model.isUsable)
            Button("New Project…") { model.newProject() }
                .keyboardShortcut(AppShortcut.newProject)
                .disabled(!model.isUsable)
            Button("Today's Journal Entry") { model.openTodaysJournalEntry() }
                .keyboardShortcut(AppShortcut.todaysJournal)
                .disabled(!model.isUsable)
        }
        // After, not replacing: the standard group holds File › Close (⌘W).
        CommandGroup(after: .saveItem) {
            Button("Save") { model.flushSave() }
                .keyboardShortcut(AppShortcut.save)
                .disabled(model.lock.isLocked)
            #if os(macOS)
            Button("Import from Link…") { model.showLinkImport = true }
                .keyboardShortcut(AppShortcut.importFromLink)
                .disabled(!model.isUsable)
            Button("Add Files to Project…") {
                if let folder = model.activeProjectFolder { model.chooseFilesForProject(folder) }
            }
                .keyboardShortcut(AppShortcut.addFilesToProject)
                .disabled(model.activeProjectFolder == nil)
            #endif
            // Grouped (2026-11-14): save and bring in · the open note · Claude, voice and Personal OS
            // · where the library lives.
            Divider()
            noteCommands
            #if os(macOS)
            Divider()
            Button("Write It Up…") { model.toggleDraftPane() }
                .keyboardShortcut(AppShortcut.draftWithClaude)
                .disabled(!model.canDraft && !model.draftPaneVisible)
            Button("Record Voice Memo…") { model.openVoiceMemo() }
                .keyboardShortcut(AppShortcut.voiceMemo)
                .disabled(!model.isUsable)
            Button("Send to Personal OS") { model.sendSelectionToPersonalOS() }
                .keyboardShortcut(AppShortcut.sendToPersonalOS)
                .disabled(!model.canSendToPersonalOS)
            // A therapy session note: Claude's analysis written (again) into it.
            Button("Analyze Session with Claude") { model.analyzeSession() }
                .disabled(!model.canAnalyzeSession)
            Divider()
            Button("Move Library to iCloud…") { model.prepareMoveLibraryToICloud() }
                .disabled(model.lock.isLocked || model.libraryLocationKind != .folder)
            Button("Change Library Folder…") { model.chooseLibrary() }
                .disabled(model.lock.isLocked)
            #endif
        }
        // The note as the editor shows it, on paper (2026-11-17, `NotePrint`; 2026-11-28,
        // `NotePDFShare`); replaces the text view's own Print (dark, raw) and Page Setup (the
        // print panel picks the paper). iPhone and iPad: ⇧⌘P / ⌘P on a hardware keyboard.
        CommandGroup(replacing: .printItem) {
            Button("Share PDF…") { model.shareCurrentPDF() }
                .keyboardShortcut(AppShortcut.sharePDF)
                .disabled(!model.canSharePDF)
            Button("Print…") { model.printCurrentView() }
                .keyboardShortcut(AppShortcut.print)
                .disabled(!model.canPrintCurrentView)
        }
        CommandGroup(replacing: .sidebar) {
            Button(model.sidebarVisible ? "Hide Sidebar" : "Show Sidebar") { model.toggleSidebar() }
                .keyboardShortcut(AppShortcut.toggleSidebar)
                .disabled(!model.isUsable)
            Button(model.isFocus ? "Exit Focus" : "Enter Focus") { model.toggleFocus() }
                .keyboardShortcut(AppShortcut.toggleFocus)
                .disabled(!model.isUsable)
            #if os(macOS)
            Button(model.isNotePanelShown ? "Hide Note Panel" : "Show Note Panel") { model.toggleNotePanel() }
                .keyboardShortcut(AppShortcut.notePanel)
                .disabled(!model.canToggleNotePanel)
            Button("Claude") { model.showClaude() }
                .keyboardShortcut(AppShortcut.claude)
                .disabled(!model.canShowClaude)
            Button("Live Version") { model.openLiveVersion() }
                .keyboardShortcut(AppShortcut.liveVersion)
                .disabled(!model.canOpenLiveVersion)
            #endif
            // Mac: View menu; iPad and the unfolded Duo: ⌥⌘O on a hardware keyboard (never compact).
            Button("Open Beside") { model.openSelectedBeside() }
                .keyboardShortcut(AppShortcut.openBeside)
                .disabled(!model.canOpenSelectedBeside)
            // Mac: View menu; iPad and the Duo: ⌃⌘M on a hardware keyboard.
            Button(model.marginsVisible ? "Hide Margin Notes" : "Show Margin Notes") { model.toggleMarginNotes() }
                .keyboardShortcut(AppShortcut.marginNotes)
                .disabled(!model.isUsable || model.isFocus)
            #if os(macOS)
            Button("Switch My Doc and AI Doc") { model.toggleProjectMasterDoc() }
                .keyboardShortcut(AppShortcut.toggleMasterDoc)
                .disabled(!model.canToggleProjectMasterDoc)
            #endif
            Divider()
            Toggle("Typewriter Scrolling", isOn: Binding(get: { model.typewriterScrolling }, set: { model.typewriterScrolling = $0 }))
                .keyboardShortcut(AppShortcut.typewriter)
            Menu("Focus On") {
                Picker("Focus On", selection: Binding(get: { model.focusUnit }, set: { model.focusUnit = $0 })) {
                    ForEach(FocusUnit.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Button("Next Focus Unit") { model.cycleFocusUnit() }
                    .keyboardShortcut(AppShortcut.nextFocusUnit)
            }
            Divider()
            Button("Make Text Bigger") { model.makeTextBigger() }
                .keyboardShortcut(AppShortcut.biggerText)
                .disabled(!model.typography.canMakeBigger)
            Button("Make Text Smaller") { model.makeTextSmaller() }
                .keyboardShortcut(AppShortcut.smallerText)
                .disabled(!model.typography.canMakeSmaller)
            Button("Actual Size") { model.makeTextActualSize() }
                .keyboardShortcut(AppShortcut.actualSize)
                .disabled(model.typography.isActualSize)
            Divider()
            Button("Insights") { model.openInsights() }
                .keyboardShortcut(AppShortcut.insights)
                .disabled(!model.isUsable)
            Button("Back to Note") { model.backToNote() }
                .keyboardShortcut(AppShortcut.backToNote)
                .disabled(!(model.showsPage || model.showsProject != nil) || !model.canBackToNote)
            Divider()
            Button("Go to Sidebar") { model.focusDrawer() }
                .keyboardShortcut(AppShortcut.goToSidebar)
                .disabled(!model.isUsable)
            Button("Go to Note") { model.focusNote() }
                .keyboardShortcut(AppShortcut.goToNote)
                .disabled(model.openSheet == nil || model.lock.isLocked)
            Divider()
        }
        CommandGroup(after: .textEditing) {
            Button("Search Notes…") { model.openGlobalSearch() }
                .keyboardShortcut(AppShortcut.searchNotes)
                .disabled(!model.isUsable)
            #if os(macOS)
            Button("Enhance Selection…") { model.enhanceSelection() }
                .keyboardShortcut(AppShortcut.enhanceSelection)
                .disabled(!model.canEnhanceSelection)
            Button("Ask About Selection…") { model.askAboutSelection() }
                .keyboardShortcut(AppShortcut.askAboutSelection)
                .disabled(!model.canAskAboutSelection)
            Button("Comment…") { model.commentOnSelection() }
                .keyboardShortcut(AppShortcut.comment)
                .disabled(!model.canComment)
            // A selection's highlight in the open note (2026-11-12): Remove Highlight inside one.
            let highlight = model.menuHighlightAction
            Button(highlight.removes == nil ? "Highlight" : "Remove Highlight") { model.toggleSelectionHighlight() }
                .keyboardShortcut(AppShortcut.highlight)
                .disabled(highlight == .none)
            Button("Add to…") { model.beginAddTo() }
                .disabled(!model.isUsable || model.openSheet == nil)
            #endif
        }
        CommandMenu("Format") {
            Group {
                Button("Bold") { model.formatEditor.toggleInline(MarkdownFormat.bold) }
                    .keyboardShortcut(AppShortcut.bold)
                Button("Italic") { model.formatEditor.toggleInline(MarkdownFormat.italic) }
                    .keyboardShortcut(AppShortcut.italic)
                Button("Code") { model.formatEditor.toggleInline(MarkdownFormat.code) }
                    .keyboardShortcut(AppShortcut.code)
                Button("Link") { model.toggleLink() }
                    .keyboardShortcut(AppShortcut.link)
                Divider()
                Button("Heading 1") { model.formatEditor.setHeading(1) }
                    .keyboardShortcut(AppShortcut.heading1)
                Button("Heading 2") { model.formatEditor.setHeading(2) }
                    .keyboardShortcut(AppShortcut.heading2)
                Button("Heading 3") { model.formatEditor.setHeading(3) }
                    .keyboardShortcut(AppShortcut.heading3)
                Button("Paragraph") { model.formatEditor.setHeading(0) }
                    .keyboardShortcut(AppShortcut.paragraph)
                Divider()
                Button("Insert Table") { model.formatEditor.insertTable() }
                    .keyboardShortcut(AppShortcut.insertTable)
                #if os(macOS)
                Button("Insert Granola Meeting…") {
                    model.granolaPickerTarget = .caret
                    model.showGranolaPicker = true
                }
                    .keyboardShortcut(AppShortcut.insertGranola)
                #endif
            }
            .disabled(!model.canFormat)
        }
        TextEditingCommands()
        #if os(macOS)
        CommandGroup(replacing: .help) {
            Button("EC Pad Keyboard Shortcuts") { openWindow(id: KeyboardShortcutsView.windowID) }
            Button("Copy Version") { AppVersion.copy() }
            Divider()
            Button("Send Feedback…") {
                NotificationCenter.default.post(name: .selfDriveOpenFeedback, object: nil)
            }
            Button("Record Screen Feedback…") {
                NotificationCenter.default.post(name: .selfDriveStartRecording, object: nil)
            }
        }
        #endif
    }

    /// File menu commands for the open note, as in the drawer row's menu.
    @ViewBuilder private var noteCommands: some View {
        let sheet = model.isUsable ? model.openSheetMeta : nil
        let editable = sheet.map { !$0.isTrashed } ?? false
        Button("Rename…") { if let sheet { model.rename(sheet) } }
            .disabled(!editable)
        Button("Duplicate") { if let sheet { model.duplicate(sheet) } }
            .keyboardShortcut(AppShortcut.duplicate)
            .disabled(!editable)
        Button("Show History…") { model.openHistory() }
            .keyboardShortcut(AppShortcut.history)
            .disabled(sheet == nil && !(model.isUsable && model.isClaudeCodeNoteOpen))
        AddToProjectMenu(model: model, sheet: sheet).disabled(!editable)
        MoveNoteMenu(model: model, sheet: sheet).disabled(!editable)
        Button(sheet.map(model.isPinned) == true ? "Unpin Note" : "Pin Note") { if let sheet { model.togglePin(sheet) } }
            .disabled(!editable || model.notePins == nil)
        Button("Move to Trash") { if let sheet { model.moveToTrash(sheet) } }
            .disabled(!editable)
        // What the detail shows: the open note, a project's file or its AI Doc (`notionSendTarget`).
        Button("Send to Notion…") { model.sendToNotion() }
            .keyboardShortcut(AppShortcut.sendToNotion)
            .disabled(model.notionSendTarget == nil)
    }
}
