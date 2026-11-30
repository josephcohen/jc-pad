import OSLog
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The note panel's tabs: Contents and Reading (Mac); Contents and Margin Notes (iOS). The old "AI"
/// tab is gone (2026-10-15); the Chat tab became Claude (`ClaudeReadingView`), then Reading
/// (2026-11-02: only the ✦ Claude pane is called Claude); `claude` and `margins` keep their raw
/// values so a stored choice still decodes.
enum NotePanelTab: String, CaseIterable { case contents = "Contents", claude = "Chat", margins = "AI" }

enum ClaudePaneMode: String, CaseIterable, Identifiable {
    /// `reading` is the pane's home: Claude's read of the note, its questions and the one field.
    case reading = "Claude", polish = "Polish", draft = "Draft", analysis = "Analysis", synthesis = "Synthesis", debate = "Debate", live = "Live", margins = "Margin Notes"
    var id: Self { self }
}

enum SaveState: Equatable {
    case saved, unsaved, saving, failed(String)

    var label: String {
        switch self {
        case .saved: "Saved"
        case .unsaved: "Edited"
        case .saving: "Saving…"
        case .failed: "Save failed"
        }
    }
}

struct OpenSheet: Equatable {
    var path: String
    var isTrashed: Bool { path.hasPrefix(GroupID.trash + "/") }
}

/// A text prompt (new group, rename). Presented as an alert by ContentView.
struct PromptRequest: Identifiable {
    let id = UUID()
    var title: String
    var initial: String = ""
    var placeholder: String = "Name"
    var confirm: String
    var cancel: () -> Void = {}
    var action: (String) -> Void
}

/// A file handed to EC Pad by Open With / Share. iOS owns an inbox copy that is removed only
/// after the project has its copy; a Mac source is never removed.
struct IncomingProjectFileRequest: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let removeAfterCopy: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }
}

private enum ProjectFileCopyAttempt: Sendable {
    case copied(ProjectFileCopy)
    case failed(String)
}

/// App state and the save pipeline. Views read it from the environment.
@MainActor
@Observable
final class AppModel {
    nonisolated static var defaultAutomaticCloudLibrarySource: URL? {
        #if os(iOS)
        LibraryLocation.appDocuments
        #else
        nil
        #endif
    }
    nonisolated static var defaultOnDeviceLibraryURL: URL? {
        #if os(iOS)
        LibraryLocation.appDocuments
        #else
        nil
        #endif
    }
    let markup = MarkupController()
    let highlights = HighlightsController()
    /// EPUB books: their reading state and the reader (`BooksController`, 2026-11-11).
    let books = BooksController()
    /// Highlights saved as Markdown in `Highlights/` (2026-11-12): the setting, the record, retries.
    let highlightNotes = HighlightNotesController()
    /// Apple Pencil handwriting on notes (2026-11-13, `HandwritingAppModel.swift`).
    let handwriting = HandwritingController()
    /// Print… (2026-11-17, `NotePrintAppModel.swift`).
    let printing = NotePrintController()
    /// Share PDF… (2026-11-28, `NotePDFShare.swift`).
    let pdfShare = NotePDFShareController()
    @ObservationIgnored var markupRevisionRequest: () -> AIImageStreamingRequest?
    /// The note's markup ink is shown again on the next turn (`noteMarkupsChanged`).
    @ObservationIgnored var noteMarkupInkPending = false
    /// Saved markups' highlights are being read (`reconcileMarkupHighlights`).
    @ObservationIgnored var markupHighlightsReconciling = false
    #if os(iOS)
    private(set) var editorIsFirstResponder = false
    /// The Open Beside note has the keyboard (wide iOS): the toolbar's Done ends its editing.
    private(set) var besideEditorIsFirstResponder = false
    #endif
    /// What Send to Notion sends (`NotionSender`): `path` is the library path the sent page is
    /// remembered under (`NotionSentLedger`, “Update the page sent before”).
    struct NotionDraft: Equatable {
        enum Body: Equatable {
            /// A note or the AI Doc; `folder` holds its local images.
            case markdown(String, folder: URL?)
            /// A whole file in the library (`name`: its file name, with the extension).
            case file(URL, name: String)
        }
        var path: String
        var title: String
        var body: Body
    }
    var showNotionSend = false
    private(set) var notionDraft: NotionDraft?
    @ObservationIgnored private(set) var notionSent = NotionSentLedger(url: NotionSentLedger.defaultURL)
    /// Import to Annotate (iOS sheet: a PDF, or a Notion, Google Docs or Slides link, `AnnotateImport.swift`).
    var showAnnotateImport = false
    /// The Markup sheet's Import to Annotate waits for that sheet to close (`markupInboxDismissed`).
    @ObservationIgnored var importAfterMarkupInbox = false
    /// What opens once the Import to Annotate sheet has gone (`annotateImportDismissed`).
    @ObservationIgnored var annotateImportNext: AnnotateImportNext?
    /// The Notion client Import to Annotate reads with: the saved token's, nil without one (tests inject).
    @ObservationIgnored var notionImportClient: () -> NotionClient? = {
        KeychainItem.notionToken.read().map { NotionClient(token: $0) }
    }
    /// How Import to Annotate downloads a Google Slides deck's PDF export (tests inject).
    @ObservationIgnored var slidesTransport: GoogleSlides.Transport = GoogleSlides.urlSession
    /// How Import to Annotate downloads a Google Doc's Markdown export (tests inject).
    @ObservationIgnored var docsTransport: GoogleSlides.Transport = GoogleSlides.urlSession
    /// File › Import from Link… (the Mac's sheet, `LinkImport.swift`).
    var showLinkImport = false
    /// A dropped link being imported (Mac): “Downloading the Doc…” under Settings in the sidebar.
    var linkImportStatus: String?
    /// Dropped links being imported, so a second drop of the same link while the first downloads
    /// makes no second note.
    @ObservationIgnored var linkImportsInFlight: Set<String> = []

    /// The note Send to Notion sends: the open library note unless it is in the Trash, else the
    /// open project's Claude Code note (it has no library `SheetMeta`, 2026-11-17).
    nonisolated static func notionNote(sheet: SheetMeta?, claudeCode: SheetMeta?) -> SheetMeta? {
        if let sheet { return sheet.isTrashed ? nil : sheet }
        return claudeCode.flatMap { $0.isTrashed ? nil : $0 }
    }

    /// `notionNote` for what the editor has open.
    var openNotionNote: SheetMeta? { isUsable ? Self.notionNote(sheet: openSheetMeta, claudeCode: openClaudeCodeNote) : nil }

    func sendCurrentNoteToNotion() {
        guard let sheet = openNotionNote else { return }
        flushSave()
        notionDraft = NotionDraft(path: sheet.path, title: sheet.title,
                                  body: .markdown(editor.text, folder: libraryURL?.appendingPathComponent((sheet.path as NSString).deletingLastPathComponent)))
        showNotionSend = true
    }

    /// What File › Send to Notion… (⇧⌘N) sends: what the detail shows. A project's file or AI Doc
    /// being viewed, else the open note; nil (the item off) for a link, a meeting or nothing.
    enum NotionSendTarget: Equatable {
        case note
        case file(ProjectItem)
        case synthesis(folder: String)
    }

    var notionSendTarget: NotionSendTarget? {
        guard isUsable else { return nil }
        if detailPage == nil, projectReadAllFolder == nil, let item = projectPreview {
            switch item.type {
            case .file where item.state == .live && projectFileMetadata(item.target) != nil:
                return .file(item)
            case .synthesis:
                guard let folder = snapshot.projects.first(where: { $0.synthesisPath == item.target })?.folder,
                      projectSynthesisText(folder) != nil else { return nil }
                return .synthesis(folder: folder)
            default:
                return nil
            }
        }
        return openNotionNote == nil ? nil : .note
    }

    /// File › Send to Notion…: the sheet for `notionSendTarget`.
    func sendToNotion() {
        switch notionSendTarget {
        case .note: sendCurrentNoteToNotion()
        case .file(let item): sendProjectFileToNotion(item)
        case .synthesis(let folder): sendProjectSynthesisToNotion(folder)
        case nil: break
        }
    }

    /// A project's file (or a folder's PDF) as a Notion page holding the file itself, titled by its
    /// name without the extension and remembered under its library path.
    func sendProjectFileToNotion(_ item: ProjectItem) {
        guard isUsable, item.type == .file, item.state == .live, projectFileMetadata(item.target) != nil,
              let url = libraryFileURL(item.target) else { return }
        let name = (item.target as NSString).lastPathComponent
        notionDraft = NotionDraft(path: item.target, title: (name as NSString).deletingPathExtension, body: .file(url, name: name))
        showNotionSend = true
    }

    /// Export the open note as its ordinary Markdown file.
    func exportCurrentNote() {
        guard isUsable, let sheet = openSheetMeta, !sheet.isTrashed else { return }
        flushSave()
        let name = ((sheet.path as NSString).lastPathComponent as NSString).deletingPathExtension + ".md"
        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(editor.text.utf8).write(to: url, options: .atomic) }
        catch { report(error, title: "Couldn't Export Note") }
        #else
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("EC Pad Note Export", isDirectory: true)
        let url = directory.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(editor.text.utf8).write(to: url, options: .atomic)
            exportShare = ExportShare(url: url)
        } catch { report(error, title: "Couldn't Export Note") }
        #endif
    }

    func sendProjectSynthesisToNotion(_ folder: String) {
        guard isUsable, let project = project(folder), let text = projectSynthesisText(folder) else { return }
        notionDraft = NotionDraft(path: project.synthesisPath, title: project.name + " · AI Doc",
                                  body: .markdown(text, folder: libraryURL?.appendingPathComponent(folder)))
        showNotionSend = true
    }
    // MARK: Library
    enum LibraryLocationKind: Equatable { case iCloud, folder }
    private(set) var libraryURL: URL? {
        // A library (re)opening has not been read yet (`hasScannedLibrary`).
        didSet { if hasScannedLibrary { hasScannedLibrary = false } }
    }
    /// The open library's first scan has published: before it, an empty list means “not read yet”,
    /// not “no notes” (Home's “Your writing will appear here” waits for it, 2026-11-14).
    private(set) var hasScannedLibrary = false
    private(set) var libraryLocationKind: LibraryLocationKind?
    private(set) var cloudDocumentsURL: URL?
    private(set) var showCloudLibraryBanner = false
    /// iCloud Drive is off or signed out: "Turn on iCloud Drive to sync EC Pad".
    private(set) var cloudLibraryUnavailable = false
    /// Launch is still asking iCloud for the library (no folder prompt flashes meanwhile).
    private(set) var isResolvingLibrary = false
    /// Files of the iCloud library not yet current on this device (the sidebar footer line).
    private(set) var cloudDownloadsPending = 0
    @ObservationIgnored private var cloudDownloads: CloudLibraryDownloads?
    var showMoveLibrarySheet = false
    private(set) var moveLibrarySummary: CloudLibraryMigration.Summary?
    private(set) var moveLibraryDestinationHasLibrary = false
    private(set) var moveLibraryProgress: CloudLibraryMigration.Progress?
    private(set) var moveLibraryOldPath: String?
    private(set) var isMovingLibrary = false
    var showOnDeviceLibraryOffer = false
    var confirmDeleteOnDeviceLibrary = false
    private(set) var onDeviceLibraryNoteCount = 0
    private(set) var onDeviceLibraryTransferResult: OnDeviceLibraryTransfer.Result?
    private(set) var isTransferringOnDeviceLibrary = false
    @ObservationIgnored private var libraryAccessURL: URL?
    @ObservationIgnored private var librarySubpath: String?
    @ObservationIgnored private let saveLibraryLocation: (URL, String?) throws -> Void
    @ObservationIgnored private let restoreLibraryLocation: () -> LibraryLocation.Saved?
    @ObservationIgnored private let clearLibraryLocation: () -> Void
    /// `Application Support/EC Pad`, whose library-keyed state follows a verified move (nil in tests).
    @ObservationIgnored private let libraryStateRoot: URL?
    @ObservationIgnored private let cloudLibrary: CloudLibrary
    @ObservationIgnored private let automaticCloudLibrarySource: URL?
    @ObservationIgnored private let onDeviceLibraryURL: URL?
    @ObservationIgnored private let onDeviceName: String
    @ObservationIgnored private let restoreICloudLibrarySelection: () -> Bool
    /// The iCloud library's Documents folder as last resolved (`cloudDocumentsKey`), so launch
    /// opens it without waiting for iCloud; whether this Mac or iPhone is signed in to iCloud.
    @ObservationIgnored private let rememberedCloudDocuments: () -> URL?
    @ObservationIgnored private let rememberCloudDocuments: (URL?) -> Void
    @ObservationIgnored private let cloudSignedIn: () -> Bool
    /// UserDefaults: the path of the iCloud library's Documents folder last resolved (2026-11-14).
    nonisolated static let cloudDocumentsKey = "ecpad.iCloudDocumentsPath"
    @ObservationIgnored private let saveICloudLibrarySelection: (Bool) -> Void
    @ObservationIgnored private let startsCloudOfferMonitor: Bool
    @ObservationIgnored private var cloudOfferMonitor: (any CloudLibraryOfferMonitoring)?
    @ObservationIgnored private var cloudOfferRecheckTask: Task<Void, Never>?
    @ObservationIgnored private let makeCloudOfferMonitor: (URL, @escaping () -> Void) -> any CloudLibraryOfferMonitoring
    @ObservationIgnored private let migrateLibrary: @Sendable (URL, URL, @escaping @Sendable (CloudLibraryMigration.Progress) -> Void) async throws -> CloudLibraryMigration.Summary
    @ObservationIgnored private var preferenceMirror: AppPreferenceMirror?
    @ObservationIgnored private let makeNoteHistory: (URL, URL) -> NoteHistoryStore
    @ObservationIgnored private(set) var store: LibraryStore?
    @ObservationIgnored private let makeLibraryStore: (URL, URL) -> LibraryStore
    @ObservationIgnored private let readSheet: (LibraryStore, String) throws -> String
    @ObservationIgnored private(set) var noteHistory: NoteHistoryStore?
    @ObservationIgnored private var watcher: LibraryWatcher?
    @ObservationIgnored private(set) var ownWrites = OwnWriteLedger()
    private(set) var snapshot = LibrarySnapshot.empty {
        didSet {
            snapshotVersion &+= 1
            if snapshot.sheets != oldValue.sheets || snapshot.trash != oldValue.trash || snapshot.projectDocuments != oldValue.projectDocuments {
                noteSnapshotVersion &+= 1
            }
            updateLibraryAI(); updateDatingExport(); updateEditorTitle(); projectMaterialChanged(from: oldValue)
        }
    }
    /// Paths hidden while an app-initiated Trash move awaits its confirming rescan. This includes
    /// the live source and, after the move, its remapped Trash destination used by project items.
    private(set) var pendingRemovals: Set<String> = []
    /// Bumped on every snapshot change (keys the drawer's memoized sections).
    @ObservationIgnored private(set) var snapshotVersion = 0
    /// Note lists are not invalidated by project-only bookkeeping writes.
    @ObservationIgnored private var noteSnapshotVersion = 0
    /// Observable retry identity for previews whose bytes may arrive without a new mtime.
    private(set) var libraryContentRevision = 0
    private(set) var isBootstrapped = false
    /// The one system importer shared by the project's menus and the Mac File menu.
    var showProjectFileImporter = false
    private(set) var projectFileImporterFolder: String?
    private(set) var incomingProjectFiles: [IncomingProjectFileRequest] = []
    var incomingProjectFile: IncomingProjectFileRequest? { incomingProjectFiles.first }
    var showIncomingProjectFile = false
    private(set) var incomingProjectFileImportingID: UUID?
    /// Share Project… (2026-11-17, `ProjectShareAppModel.swift`): the sheet's package being built or ready.
    var projectShare: ProjectShareRequest?
    @ObservationIgnored var projectShareTask: Task<Void, Never>?
    /// Print Project… (2026-11-30, `ProjectPrintAppModel.swift`): active print packet sheet.
    var projectPrint: ProjectPrintRequest?
    @ObservationIgnored var projectPrintTask: Task<Void, Never>?
    @ObservationIgnored var projectPrintSheetMounted = false
    @ObservationIgnored var pendingProjectPrintPresentation: (@MainActor () -> Void)?
    /// Shared projects opened here, read and waiting for Add Project (the first is the sheet's).
    var incomingProjectPackages: [IncomingProjectPackage] = []
    var showIncomingProjectPackage = false
    var incomingProjectPackageAddingID: UUID?
    /// One quiet result line per project after adding files (and while a Google Doc downloads into it).
    private(set) var projectFileStatus: [String: String] = [:]
    @ObservationIgnored private var projectFileStatusTasks: [String: Task<Void, Never>] = [:]
    /// Google Docs downloading into a project (`ProjectGoogleDoc.swift`, by `projectDocImportKey`):
    /// one link makes one note, and a Doc's link card shows the download.
    var projectDocImports: Set<String> = []

    var activeProjectFolder: String? {
        if let folder = showsProject, project(folder) != nil { return folder }
        if let folder = scope.projectPath, project(folder) != nil { return folder }
        return nil
    }

    func chooseFilesForProject(_ folder: String) {
        guard isUsable, project(folder) != nil else { return }
        projectFileImporterFolder = folder
        showProjectFileImporter = true
    }

    func finishProjectFileImport(_ result: Result<[URL], Error>) {
        defer {
            showProjectFileImporter = false
            projectFileImporterFolder = nil
        }
        guard let folder = projectFileImporterFolder else { return }
        switch result {
        case .success(let urls):
            Task { await addFilesToProject(folder: folder, urls: urls) }
        case .failure(let error):
            let ns = error as NSError
            if ns.domain != NSCocoaErrorDomain || ns.code != CocoaError.Code.userCancelled.rawValue {
                report(error, title: "Couldn't Add Files to Project")
            }
        }
    }

    func addFileProvidersToProject(folder: String, providers: [NSItemProvider]) {
        Task { @MainActor in
            let imported = await ProjectFileImport.load(providers)
            defer { ProjectFileImport.cleanUp(imported.files) }
            await addFilesToProject(folder: folder, urls: imported.files.map(\.url),
                                    priorFailures: imported.failures.map(\.message))
        }
    }

    func receiveIncomingFile(_ url: URL) {
        #if os(iOS)
        receiveIncomingFile(url, removeAfterCopy: true)
        #else
        receiveIncomingFile(url, removeAfterCopy: false)
        #endif
    }

    func receiveIncomingFile(_ url: URL, removeAfterCopy: Bool) {
        guard url.isFileURL else { return }
        // A shared project asks to be added as a new project (2026-11-17), never attached as a file.
        if ProjectShare.isPackage(url.lastPathComponent) {
            receiveProjectPackage(url, inboxCopy: removeAfterCopy && Self.isOwnedInboxCopy(url) ? url : nil)
            return
        }
        // A book goes to the library's Books folder and opens in the reader (2026-11-11).
        if BookStore.isBookFile(url.lastPathComponent) {
            receiveIncomingBook(url, removeAfterCopy: removeAfterCopy && Self.isOwnedInboxCopy(url))
            return
        }
        let standardized = url.standardizedFileURL
        if incomingProjectFiles.contains(where: { $0.url.standardizedFileURL == standardized }) { return }
        let ownedInboxCopy = removeAfterCopy && Self.isOwnedInboxCopy(url)
        incomingProjectFiles.append(IncomingProjectFileRequest(url: url, removeAfterCopy: ownedInboxCopy))
        presentNextIncomingFileIfPossible()
    }

    /// Only an iOS document-import copy beneath this app's resolved Documents/Inbox is ours to
    /// remove. Resolving symlinks prevents an Inbox symlink from turning an outside file into one.
    static func isOwnedInboxCopy(_ url: URL, documentsURL: URL) -> Bool {
        guard url.isFileURL else { return false }
        let inbox = documentsURL.appendingPathComponent("Inbox", isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let candidate = url.resolvingSymlinksInPath().standardizedFileURL
        return candidate.path.hasPrefix(inbox.path + "/")
    }

    static func isOwnedInboxCopy(_ url: URL) -> Bool {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
        return isOwnedInboxCopy(url, documentsURL: documents)
    }

    func incomingFileUsabilityChanged() {
        if isUsable { presentNextIncomingFileIfPossible() }
        else { showIncomingProjectFile = false }
        presentIncomingProjectIfPossible()
    }

    /// Cancel: the request goes, and so does iOS's Inbox copy of it (2026-11-18: it was left in
    /// Documents/Inbox; the file stays wherever it was shared from). Only a resolved Inbox copy
    /// is ever removed (`isOwnedInboxCopy`).
    func dismissIncomingFile(_ request: IncomingProjectFileRequest) {
        guard incomingProjectFile?.id == request.id else { return }
        incomingProjectFiles.removeFirst()
        if request.removeAfterCopy, Self.isOwnedInboxCopy(request.url) {
            try? FileManager.default.removeItem(at: request.url)
        }
        advanceIncomingFileSheet()
    }

    private func presentNextIncomingFileIfPossible() {
        showIncomingProjectFile = isUsable && incomingProjectFile != nil
    }

    private func advanceIncomingFileSheet() {
        showIncomingProjectFile = false
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.presentNextIncomingFileIfPossible()
        }
    }

    /// The Open In sheet's project order: the project touched most recently comes first.
    var incomingProjectChoices: [Project] {
        projects.sorted { lhs, rhs in
            let left = projectUpdated(lhs.folder) ?? .distantPast
            let right = projectUpdated(rhs.folder) ?? .distantPast
            if left != right { return left > right }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// The sheet offers “All” first (2026-11-18) for a file All can show (`AllUpload`).
    func incomingFileCanGoToAll(_ request: IncomingProjectFileRequest) -> Bool {
        AllUpload(name: request.url.lastPathComponent) != nil
    }

    /// Open In / Share's “All”: the file is brought into All (`addFileToAll`) and shown; iOS's
    /// Inbox copy is removed once it is in, as after a project's.
    @discardableResult
    func addIncomingFileToAll(_ request: IncomingProjectFileRequest) async -> Bool {
        guard incomingProjectFile?.id == request.id, incomingProjectFileImportingID == nil else { return false }
        incomingProjectFileImportingID = request.id
        defer { incomingProjectFileImportingID = nil }
        do { try await addFileToAll(request.url) } catch {
            report(error, title: "Couldn't Add File")
            return false
        }
        guard incomingProjectFile?.id == request.id else { return false }
        incomingProjectFiles.removeFirst()
        if request.removeAfterCopy, Self.isOwnedInboxCopy(request.url) {
            try? FileManager.default.removeItem(at: request.url)
        }
        advanceIncomingFileSheet()
        return true
    }

    @discardableResult
    func addIncomingFile(_ request: IncomingProjectFileRequest, to folder: String) async -> Bool {
        guard incomingProjectFile?.id == request.id, incomingProjectFileImportingID == nil else { return false }
        incomingProjectFileImportingID = request.id
        defer { incomingProjectFileImportingID = nil }
        let added = await addFilesToProject(folder: folder, urls: [request.url])
        guard added == 1, incomingProjectFile?.id == request.id else { return false }
        incomingProjectFiles.removeFirst()
        // Recheck immediately before deletion: an outside file is never removed, even if a stale
        // request or future caller incorrectly labels it as an Inbox copy.
        if request.removeAfterCopy, Self.isOwnedInboxCopy(request.url) {
            try? FileManager.default.removeItem(at: request.url)
        }
        advanceIncomingFileSheet()
        return true
    }

    func newProjectForIncomingFile(_ request: IncomingProjectFileRequest) {
        guard isUsable, incomingProjectFile?.id == request.id, let store else { return }
        showIncomingProjectFile = false
        prompt = PromptRequest(title: "New Project", placeholder: "Project name", confirm: "Create", cancel: { [weak self] in
            self?.presentNextIncomingFileIfPossible()
        }) { [weak self] name in
            guard let self else { return }
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty else {
                self.presentNextIncomingFileIfPossible()
                return
            }
            do {
                let folder = try store.createProject(name: name)
                Task { @MainActor in
                    await self.refresh()
                    guard await self.addIncomingFile(request, to: folder) else {
                        self.presentNextIncomingFileIfPossible()
                        return
                    }
                    self.openProject(folder)
                    if self.usesPhoneStack { self.phoneShowList() }
                }
            } catch {
                self.report(error, title: "Couldn't Create Project")
                self.presentNextIncomingFileIfPossible()
            }
        }
    }

    // MARK: Pinned notes
    private(set) var notePins: NotePins?
    @ObservationIgnored private let pinsURL: (URL) -> URL
    /// Insights' Open loops already sent to Personal OS (per library, outside the notes).
    private(set) var openLoopSends: OpenLoopSends?
    @ObservationIgnored private let openLoopsURL: (URL) -> URL
    /// The open loop sent last (`InsightItem.id`), until another send starts: its row shows the
    /// capture's progress and any error, since the Insights page has no footer.
    private(set) var openLoopAttempt: String?

    var pinnedSheets: [SheetMeta] {
        let byPath = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        return (notePins?.paths ?? []).compactMap { byPath[$0] }.filter { scopeContains($0.path) }
    }

    func isPinned(_ sheet: SheetMeta) -> Bool { notePins?.contains(sheet.path) == true }

    func togglePin(_ sheet: SheetMeta) {
        guard isUsable, !sheet.isTrashed, snapshot.contains(sheet.path) else { return }
        do { try notePins?.toggle(sheet.path) } catch { report(error, title: "Couldn't Pin Note") }
    }

    // MARK: Claude-written notes (2026-10-15)
    /// The notes Claude wrote (`ClaudeNoteLedger`, shared by the library); nil before a library opens.
    private(set) var claudeNotes: ClaudeNoteLedger?
    /// Pre-sync per-device compatibility mirror, also home to project suggestions.
    @ObservationIgnored private let claudeNotesURL: (URL) -> URL
    @ObservationIgnored private let sharedClaudeNotesURL: (URL) -> URL

    /// Claude wrote the note at `path` (a kept draft, or marked so): tagged in the drawer and left
    /// out of everything that reads notes as the owner's thinking (`isExcludedFromAI`, which also
    /// holds highlights notes, never tagged as Claude's).
    func isClaudeWritten(_ path: String) -> Bool { claudeNotes?.contains(path) == true }

    /// Notes a voice memo made (`.project`, `.newNote`): the owner's own, listed with the mic glyph.
    private(set) var voiceNotes: NotePathLedger?
    @ObservationIgnored private let voiceNotesURL: (URL) -> URL
    @ObservationIgnored private let splitSuggestionsURLForLibrary: (URL) -> URL
    var voiceNotePaths: Set<String> { voiceNotes?.paths ?? [] }

    /// Every path the ledger holds (live and trashed).
    var claudeWrittenPaths: Set<String> { claudeNotes?.paths ?? [] }

    /// “Written by Claude” (the note's “…” and Note Settings): marks the note as Claude's, or makes
    /// it the owner's (read from then on). No confirmation.
    func markClaudeWritten(_ path: String, _ written: Bool) {
        guard let claudeNotes, isClaudeWritten(path) != written else { return }
        do { try claudeNotes.set(path, written: written) } catch { report(error, title: "Couldn't Update Note"); return }
        // His own note now: no longer “edited by you” (a Claude Code note stays Claude's regardless).
        if !written, isClaudeEdited(path), !ClaudeCodeNotes.isNotePath(path) {
            do { try claudeEdits?.set(path, written: false) } catch { report(error, title: "Couldn't Update Note") }
        }
        claudeWrittenChanged(path)
    }

    // MARK: Claude's notes the owner edited (2026-11-17)
    /// Claude's notes the owner has changed in the editor since (`claude-notes-edited.json` beside
    /// Claude's shared ledger, synced the same way); nil before a library opens. Marked only by
    /// `noteSavedFromEditor`; follows every path change Claude's ledger follows; cleared when a
    /// note stops being Claude's and by Empty Trash. Library AI never reads it: an edited Claude
    /// note is still Claude's there (`NoteProvenance.isExcludedFromAI`).
    private(set) var claudeEdits: NotePathLedger?

    /// The owner edited this Claude note in the editor (the blue card, “edited by you”).
    func isClaudeEdited(_ path: String) -> Bool { claudeEdits?.contains(path) == true }

    /// Every path the edited ledger holds (live and trashed).
    var claudeEditedPaths: Set<String> { claudeEdits?.paths ?? [] }

    /// The open note's toggle.
    var isCurrentNoteClaudeWritten: Bool { openSheet.map { isClaudeWritten($0.path) } ?? false }

    func setCurrentNoteClaudeWritten(_ written: Bool) {
        guard isUsable, let path = openSheet?.path else { return }
        markClaudeWritten(path, written)
    }

    /// The flag changed: the same follow-ups as a note arriving in or leaving `Granola/` (the
    /// index and exports re-read the library; the open note's margin notes and reading follow).
    private func claudeWrittenChanged(_ path: String) {
        relatedCache = nil
        updateLibraryAI()
        updateDatingExport()
        guard path == openSheet?.path else { return }
        margins.settingsChanged()
        libraryAI.reading.settingsChanged()
        marginCommentsChanged(path)
    }

    /// The highlights notes the record tracks changed (another device moved one, a book's note
    /// was made): the same follow-ups for every note the change concerns.
    func highlightNotePathsChanged() {
        relatedCache = nil
        updateLibraryAI()
        updateDatingExport()
        guard let path = openSheet?.path, isExcludedFromAI(path) else { return }
        margins.settingsChanged()
        libraryAI.reading.settingsChanged()
        marginCommentsChanged(path)
    }


    // MARK: Journal
    private(set) var journalNote: JournalNote?
    /// Per-device preferences and the pre-sync compatibility mirror.
    @ObservationIgnored private let journalURL: (URL) -> URL
    @ObservationIgnored private let sharedSettingsURL: (URL) -> URL
    /// A short hint in the footer (⌘J with no journal yet, Personal OS sends); clears itself.
    private(set) var journalStatus: String?
    @ObservationIgnored private var journalStatusTask: Task<Void, Never>?

    /// The journal's path; a trashed journal counts as none until it is restored.
    var journalPath: String? {
        guard journalNote?.isDaily != true else { return nil }
        guard let path = journalNote?.path, !path.hasPrefix(GroupID.trash + "/") else { return nil }
        return path
    }

    var hasJournal: Bool { journalPath != nil || journalNote?.isDaily == true }

    func isJournal(_ sheet: SheetMeta) -> Bool { isJournalPath(sheet.path) }

    func isJournalPath(_ path: String) -> Bool {
        journalPath == path || journalNote?.path == path || journalNote?.dailyPaths.contains(path) == true || journalNote?.legacyPaths.contains(path) == true
    }

    var isCurrentNoteJournal: Bool { openSheet.map { isJournalPath($0.path) } ?? false }

    /// Note Settings toggle. Turning it on moves the designation here from any other note.
    func setCurrentNoteAsJournal(_ on: Bool) {
        guard isUsable, let sheet = openSheet, !sheet.isTrashed, let journalNote else { return }
        do {
            if on, !isJournalPath(sheet.path) { try journalNote.set(path: sheet.path) }
            else if !on, isJournalPath(sheet.path) { try journalNote.clear() }
            journalStatus = nil
            connectionNotices[sheet.path] = nil
            updateDatingExport()
        } catch { report(error, title: "Couldn't Update Journal") }
    }

    /// Journal entry points always open or create one ordinary note for the requested day.
    // MARK: Journal maintenance at launch (2026-10-25)

    /// Once per library open, after the first full scan (Mac): every entry takes the journal's
    /// title style, and therapy sessions leave the journal for their own meeting notes. Both are
    /// idempotent; a library with notes still downloading is tried again on the next scan.
    @ObservationIgnored private var journalMaintenanceDone: URL?
    @ObservationIgnored private var journalMaintenanceRetry: Task<Void, Never>?
    @ObservationIgnored private var journalMaintenanceAttempts = 0
    private func runJournalMaintenanceIfNeeded() {
        #if os(macOS)
        guard let store, journalMaintenanceDone != store.root else { return }
        let waiting = [isUsable ? nil : "not usable", backgroundWorkAllowed ? nil : "background work off",
                       journalNote?.daily == nil ? "no daily journal" : nil, granola.hasLoadedState ? nil : "Granola state not loaded",
                       snapshot.sheets.contains(where: { isDailyJournalEntry($0.path) && !$0.contentAvailable }) ? "an entry is still downloading" : nil]
            .compactMap { $0 }
        guard waiting.isEmpty else {
            LibraryStore.log.notice("Journal maintenance waiting: \(waiting.joined(separator: ", "), privacy: .public).")
            // The open's last flags clear a moment later: try again, a few times.
            if journalMaintenanceAttempts < 20 {
                journalMaintenanceAttempts += 1
                journalMaintenanceRetry?.cancel()
                journalMaintenanceRetry = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    self?.runJournalMaintenanceIfNeeded()
                }
            }
            return
        }
        journalMaintenanceRetry?.cancel()
        journalMaintenanceAttempts = 0
        journalMaintenanceDone = store.root
        let style = journalDominantTitleStyle()
        let titles = unifyJournalTitles(style: style)
        let therapy = separateTherapyFromJournal()
        LibraryStore.log.notice("Journal maintenance (\(style.rawValue, privacy: .public)): \(titles.retitled, privacy: .public) of \(titles.entries, privacy: .public) entries retitled; therapy: \(therapy.sessions, privacy: .public) sessions, \(therapy.notesWritten, privacy: .public) meeting notes written, \(therapy.entriesTrimmed, privacy: .public) entries trimmed, \(therapy.notesTrashed, privacy: .public) notes trashed, \(therapy.connectionsClosed, privacy: .public) connections closed.")
        #endif
    }

    /// The style most of the entries' date titles are written in (ISO, the file-name default,
    /// left out), else the journal's own; the style every entry then takes.
    func journalDominantTitleStyle() -> NoteOutline.DateStyle {
        guard let daily = journalNote?.daily else { return .iso }
        var counts: [NoteOutline.DateStyle: Int] = [:]
        for sheet in snapshot.sheets where isDailyJournalEntry(sheet.path) && sheet.contentAvailable {
            guard let style = NoteOutline.dateHeading(sheet.title)?.style, style != .iso else { continue }
            counts[style, default: 0] += 1
        }
        return counts.max { $0.value < $1.value }?.key ?? daily.dateStyle
    }

    struct TherapySeparationReport: Equatable {
        var sessions = 0, notesWritten = 0, entriesTrimmed = 0, notesTrashed = 0, connectionsClosed = 0
    }

    /// Build 111 wrote `<day>-<title>-2.md` beside the folder sync's `<day>-<title>.md` for the
    /// same session (the link's id is not the ledger's note id). Such a duplicate, known only by
    /// the entry this step adopted, goes to the Trash; its project rows and ledger entry move to
    /// the sync's note.
    private func repairDuplicateTherapyNotes() {
        guard let store else { return }
        let live = Set(snapshot.sheets.map(\.path))
        var dropped = Set<String>()
        for (id, entry) in granola.ledger.entries where entry.edited && entry.webURL != nil && entry.path.hasPrefix(TherapySeparation.folder + "/") {
            guard let match = entry.path.range(of: #"-\d+\.md$"#, options: .regularExpression) else { continue }
            let original = String(entry.path[..<match.lowerBound]) + ".md"
            guard live.contains(original), live.contains(entry.path), let sheet = snapshot.sheets.first(where: { $0.path == entry.path }) else { continue }
            remapProjects(from: entry.path, to: original, descendants: false)
            trash(sheet)
            dropped.insert(id)
            LibraryStore.log.notice("Therapy duplicate trashed: \(entry.path, privacy: .public) (the sync's note stays).")
        }
        _ = store
        do { try granola.drop(entryIDs: dropped) } catch { report(error, title: "Couldn't Update Granola Ledger") }
    }

    /// Therapy sessions out of the journal: every "Open in Granola" section of a journal day note
    /// or of a therapy collection note whose meeting the therapy ledgers know becomes (unless the
    /// Granola folder sync already wrote it) a meeting note under `Granola/Therapy`, joins the
    /// Granola ledger as edited, and is listed in the Therapy project; the section leaves its
    /// note, a note left with nothing but its date title goes to the Trash (and leaves every
    /// project), the collection notes go to the Trash, and their connections close. Through the
    /// store, like every edit; the open note reloads.
    @discardableResult
    func separateTherapyFromJournal() -> TherapySeparationReport {
        var summary = TherapySeparationReport()
        guard isUsable, let store, let journal = journalNote, journal.daily != nil else { return summary }
        flushSave()
        repairDuplicateTherapyNotes()
        // Which meetings are therapy: the legacy collection's ledger and every therapy connection's.
        var therapyIDs = (try? TherapyNotesCollection(store: store, ledgerURL: TherapyNotesCollection.ledgerURL(for: store.root)).importedIDs()) ?? []
        var collections: [String] = snapshot.sheets.map(\.path).filter { ($0 as NSString).lastPathComponent == TherapyNotesCollection.path }
        var therapyRecords: [NoteConnection] = []
        for record in noteConnections?.records ?? [] where record.archived != true && !record.folderID.isEmpty && granola.isTherapy(record)
            && !record.path.hasPrefix(GroupID.trash + "/") && !record.path.hasPrefix(GranolaSync.rootFolder + "/") {
            therapyRecords.append(record)
            if !collections.contains(record.path) { collections.append(record.path) }
            if let connections = noteConnections {
                therapyIDs.formUnion((try? TherapyNotesCollection(store: store, ledgerURL: connections.ledgerURL(for: record)).importedIDs()) ?? [])
            }
        }
        for (id, entry) in granola.ledger.entries where entry.path.hasPrefix(TherapySeparation.folder + "/") { therapyIDs.insert(id) }
        let live = Set(snapshot.sheets.map(\.path))
        let sheets = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        // A Granola section in a note the Therapy project lists is therapy too (the ledgers may
        // predate a reinstall).
        let therapyProject = snapshot.projects.first { $0.name.caseInsensitiveCompare("Therapy") == .orderedSame }
        // Sessions by meeting, the fullest text kept; the sections each source loses.
        var sessions: [String: TherapySeparation.Session] = [:]
        var removals: [String: [TherapySeparation.Session]] = [:]
        var foreign = 0
        let sources = snapshot.sheets.filter { isDailyJournalEntry($0.path) }.map(\.path) + collections
        for path in sources {
            guard let sheet = sheets[path], sheet.contentAvailable else { continue }
            let found = collections.contains(path)
                ? TherapySeparation.sessions(inCollection: sheet.content)
                : TherapySeparation.sessions(inDayNote: sheet.content, day: JournalEntryTitles.day(of: path, days: journal.daily?.days ?? [:]) ?? "")
            let listed = therapyProject?.contains(path) == true || collections.contains(path)
            foreign += found.filter { !therapyIDs.contains($0.id) && !listed }.count
            for session in found where (therapyIDs.contains(session.id) || listed) && !session.day.isEmpty {
                removals[path, default: []].append(session)
                // The collection's text is the session alone; among day notes the fullest wins.
                let better = sessions[session.id].map { kept in
                    session.fromCollection ? !kept.fromCollection || session.body.count > kept.body.count
                        : !kept.fromCollection && session.body.count > kept.body.count
                } ?? true
                if better { sessions[session.id] = session }
            }
        }
        LibraryStore.log.notice("Therapy separation: \(therapyIDs.count, privacy: .public) known meetings, \(sources.count, privacy: .public) sources (\(collections.count, privacy: .public) collections, \(therapyRecords.count, privacy: .public) connections), \(sessions.count, privacy: .public) therapy sessions, \(foreign, privacy: .public) other Granola sections left alone.")
        guard !sessions.isEmpty || !collections.isEmpty else { return summary }
        summary.sessions = sessions.count
        // Meeting notes for sessions the folder sync has not written. The sync's note for the same
        // day and title is that session (its ledger key is Granola's note id, not the link's).
        var adopted: [String: GranolaLedger.Entry] = [:]
        var targets: [String] = []
        for (id, session) in sessions.sorted(by: { $0.value.day < $1.value.day }) {
            if let entry = granola.ledger.entries[id], live.contains(entry.path) { targets.append(entry.path); continue }
            let path = TherapySeparation.path(for: session)
            if live.contains(path) || (try? store.readIfPresent(path)) != nil { targets.append(path); continue }
            let content = TherapySeparation.meetingNote(session)
            do {
                let url = try store.writeFile(path, content: content)
                ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
                adopted[id] = GranolaLedger.Entry(path: path, hash: GranolaLedger.hash(content), title: session.title,
                                                  date: WrittenDate.parse(session.day).map { $0.addingTimeInterval(43_200) } ?? Date(),
                                                  updatedAt: nil, edited: true, importStyle: .summary, webURL: session.url)
                targets.append(path)
                summary.notesWritten += 1
            } catch { report(error, title: "Couldn't Write Therapy Note") }
        }
        do { try granola.adopt(entries: adopted) } catch { report(error, title: "Couldn't Update Granola Ledger") }
        // The journal keeps only the writing; collections go whole.
        var trashed: [String] = []
        for (path, lost) in removals.sorted(by: { $0.key < $1.key }) {
            guard let sheet = sheets[path] else { continue }
            if collections.contains(path) { continue }
            let canonical = Dictionary(sessions.values.filter(\.fromCollection).map { ($0.id, $0.body) }, uniquingKeysWith: { a, _ in a })
            let remaining = TherapySeparation.removing(lost, from: sheet.content, canonical: canonical)
            if TherapySeparation.isEmptyEntry(remaining) {
                trashed.append(path)
            } else {
                do {
                    if let url = try store.updateFile(path, transform: { current in current.map { text in
                        let now = TherapySeparation.sessions(inDayNote: text, day: lost[0].day).filter { s in lost.contains { $0.id == s.id } }
                        return TherapySeparation.removing(now, from: text, canonical: canonical)
                    } }) {
                        ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
                        summary.entriesTrimmed += 1
                    }
                } catch { report(error, title: "Couldn't Update Journal Entry") }
            }
        }
        for path in collections where sheets[path] != nil && (removals[path]?.isEmpty == false || TherapySeparation.sessions(inCollection: sheets[path]!.content).allSatisfy { therapyIDs.contains($0.id) }) {
            trashed.append(path)
        }
        // Projects: the Therapy project lists the meeting notes; nothing lists a trashed note.
        if let therapyProject {
            for target in Array(Set(targets)).sorted() where !therapyProject.contains(target) {
                listInProject(therapyProject.folder, path: target, title: sessions.values.first { TherapySeparation.path(for: $0) == target || granola.ledger.entries[$0.id]?.path == target }?.title ?? "")
            }
            for path in Set(removals.keys).union(collections) where project(therapyProject.folder)?.contains(path) == true && !trashed.contains(path) {
                removeFromProject(folder: therapyProject.folder, target: path)
            }
        }
        for path in trashed {
            for project in snapshot.projects where project.contains(path) { removeFromProject(folder: project.folder, target: path) }
        }
        for record in therapyRecords {
            do { try noteConnections?.disconnect(path: record.path); summary.connectionsClosed += 1 }
            catch { report(error, title: "Couldn't Close Connection") }
        }
        for path in trashed {
            guard let sheet = sheets[path] else { continue }
            trash(sheet)
            summary.notesTrashed += 1
        }
        reconcileOpenSheet()
        scheduleRefresh()
        return summary
    }

    // MARK: One title style for the journal (2026-10-25)
    /// A daily journal entry: a note the journal recorded for a day, or a dated note
    /// (`yyyy-MM-dd…`) in the journal's folder (entries other devices or imports put there).
    func isDailyJournalEntry(_ path: String) -> Bool {
        guard let daily = journalNote?.daily, !path.hasPrefix(GroupID.trash + "/") else { return false }
        if daily.days.values.contains(path) { return true }
        return (path as NSString).deletingLastPathComponent == daily.folder && NoteDates.named(path: path) != nil
    }
    var isCurrentDailyEntry: Bool { openSheet.map { isDailyJournalEntry($0.path) } ?? false }

    /// The style of the open entry's date title, when it has one (the style the owner types).
    var currentEntryDateStyle: NoteOutline.DateStyle? {
        guard isCurrentDailyEntry, let title = MarkdownText.titleFromContent(editor.text) else { return nil }
        return NoteOutline.dateHeading(title)?.style
    }

    /// Every entry of the daily journal retitled in `style` (default: the open entry's own style,
    /// else the journal's), and the journal set to write new entries that way. Through the store,
    /// like every edit; the open note reloads. Nothing without a daily journal.
    @discardableResult
    func unifyJournalTitles(style chosen: NoteOutline.DateStyle? = nil) -> JournalEntryTitles.Result {
        guard isUsable, let store, let journal = journalNote, let daily = journal.daily else { return JournalEntryTitles.Result() }
        let style = chosen ?? currentEntryDateStyle ?? daily.dateStyle
        flushSave()
        var paths = Set(daily.days.values.filter { !$0.hasPrefix(GroupID.trash + "/") })
        for sheet in snapshot.sheets where isDailyJournalEntry(sheet.path) { paths.insert(sheet.path) }
        var result = JournalEntryTitles.Result()
        for path in paths.sorted() {
            guard let day = JournalEntryTitles.day(of: path, days: daily.days) else { continue }
            result.entries += 1
            do {
                let written = try store.updateFile(path) { current in
                    guard let current else { return nil }
                    return JournalEntryTitles.retitled(current, day: day, style: style)
                }
                if let written {
                    ownWrites.recordWrite(written, mtime: OwnWriteLedger.modificationDate(written))
                    result.retitled += 1
                }
            } catch { report(error, title: "Couldn't Retitle Entry") }
        }
        if style != daily.dateStyle {
            do { try journal.makeDaily(folder: daily.folder, dateStyle: style, days: daily.days, sources: daily.sources) }
            catch { report(error, title: "Couldn't Save Journal Style") }
        }
        reconcileOpenSheet()
        scheduleRefresh()
        return result
    }

    func openTodaysJournalEntry(now: Date = Date()) {
        guard isUsable else { return }
        guard hasJournal else {
            if openSheet != nil && !(openSheet?.isTrashed ?? true) { showNoteSettings = true }
            showJournalStatus("No journal yet. Open a note and turn on “Use this note as my journal” in Note Settings… (the … menu at the top right).")
            return
        }
        do {
            flushSave()
            guard !dirty else { return }
            let path = try ensureDailyJournalPath(for: now)
            directSidebarNotePath = nil
            showsHome = false
            detailPage = nil
            showsProject = nil
            projectPreview = nil
            journalSelected = true
            if !scopeContains(path) { scope = .all }
            if openSheet?.path != path { selectedSheet = path }
            guard openSheet?.path == path else { return }
            editor.releaseTypewriter()
            editor.selection = NSRange(location: (editor.text as NSString).length, length: 0)
            editor.focus()
        } catch { report(error, title: "Couldn't Open Journal") }
    }

    /// `clears: false` keeps a progress line (e.g. "Sending…") until the next status replaces it.
    private func showJournalStatus(_ message: String, clears: Bool = true) {
        journalStatus = message
        journalStatusTask?.cancel()
        guard clears else { return }
        journalStatusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.journalStatus = nil
        }
    }

    // MARK: Selection
    /// The drawer's one named note scope, persisted across launches.
    var scope: NoteScope = .all {
        didSet {
            guard scope != oldValue else { return }
            if let scopeDefaults { scope.save(scopeDefaults) }
            recentsCache = nil
            if scope != .all {
                notInProjectOnly = false
                if sortRun?.finished == true { sortRun = nil }
            }
        }
    }
    /// All's one filter (2026-11-13, what the Inbox was for): only the notes no project lists
    /// (`NotInProjectAppModel.swift`). Off whenever the list leaves All or All is chosen again.
    var notInProjectOnly = false
    @ObservationIgnored private let scopeDefaults: UserDefaults?
    /// Home occupies the list column while the open note remains in detail.
    private(set) var showsHome = true
    /// Pinned / Last 7 Days notes chosen in the sidebar bypass the middle list on Mac and iPad.
    /// The remembered scope and `listWidth` stay untouched until another destination opens it.
    private(set) var directSidebarNotePath: String?
    /// A full page that stands in for the note (Mac, iPad) or is pushed (iPhone): Insights or
    /// Highlights. Opening a note leaves it.
    enum DetailPage: Equatable { case insights, highlights }
    var detailPage: DetailPage?
    /// Add to…'s picker while it is open (2026-11-12, `AddToAppModel.swift`), and its quiet “Added to …”
    /// (also Format Voice Note's line).
    var addToRequest: AddToRequest?
    var addToNotice: String?
    /// Format Voice Note is waiting for Claude (`VoiceFormatAppModel.swift`); the open note's voice
    /// memo as last looked for, by text edit.
    var isFormattingVoiceNote = false
    @ObservationIgnored var voiceMemoCache: (key: VoiceMemoKey, memo: VoiceNoteEngine.Memo?)?
    /// Label Speakers' sheet while it is open (`SpeakerLabelsAppModel.swift`), the passes it runs
    /// (fakes in tests), where this device keeps its recordings, and their listing of a moment ago.
    var speakerLabels: SpeakerLabelSession?
    @ObservationIgnored var speakerLabelEngine = SpeakerLabelEngine.live
    @ObservationIgnored lazy var voiceRecordingsDirectory: () -> URL? = { [weak self] in self?.libraryURL.map(VoiceMemoStore.directory(for:)) }
    @ObservationIgnored var keptRecordingsCache: (at: Date, list: [KeptRecording])?
    /// Where this device keeps the remembered voices (`Voiceprint.swift`; a temp folder in tests),
    /// and those stored for the open library, in Settings' order (Settings › Remembered Voices).
    @ObservationIgnored var voiceprintDirectory: () -> URL = { VoiceprintStore.directory() }
    var rememberedVoices: [RememberedVoice] = []
    /// Label New Recordings Automatically (`AutoLabelAppModel.swift`): where this device keeps the
    /// waiting jobs (a temp folder in tests), the job running now and its task, the memo he is asked
    /// about (two voices, his not recognized) with the voices found for it, and each recording's
    /// line for the recording screen (by file name).
    @ObservationIgnored var autoLabelDirectory: () -> URL = { AutoLabelStore.directory() }
    var autoLabelRunning: AutoLabelJob?
    @ObservationIgnored var autoLabelTask: Task<Void, Never>?
    /// Jobs that failed or found no network in this activation: tried again at the next one.
    @ObservationIgnored var autoLabelLater: Set<UUID> = []
    var autoLabelAsk: AutoLabelAsk?
    @ObservationIgnored var autoLabelFound: [String: SpeakerLabelEngine.Result] = [:]
    var autoLabelLines: [String: String] = [:]
    /// The note the last voice memo for the journal went into (the day's note), for its job.
    @ObservationIgnored var lastJournalImportPath: String?
    /// iOS: the system task that lets a job finish after EC Pad leaves the screen (nil on the Mac).
    @ObservationIgnored var autoLabelKeepAlive: AutoLabelKeepingAlive?
    /// Each project's sort and its items' Date Added (`ProjectOrderAppModel.swift`); `projectOrderLoaded`
    /// once this library's record was read (nothing is recorded before).
    var projectOrder = ProjectOrderRecord()
    @ObservationIgnored var projectOrderLoaded = false
    /// The Date Added an item gets until it is recorded; moved only when recording, so the lists
    /// stay equal between renders.
    @ObservationIgnored var projectOrderNow = Date()
    #if os(macOS)
    /// Edit › Highlight's title and state, kept with the selection (`refreshMenuHighlightAction`;
    /// the editor's selection itself is not observed).
    var menuHighlightAction: SelectionHighlightAction = .none
    #endif
    /// A page covers the note (its controls, panes and the floating mic step aside).
    var showsPage: Bool { detailPage != nil }
    var showsInsights: Bool { detailPage == .insights }
    /// A project's page (its top-level folder path) stands in for the note (Mac, iPad); opening a
    /// note, Insights or ⌘[ leaves it. The iPhone never sets it (a project row only filters there).
    var showsProject: String?
    let libraryAI: LibraryAIController
    let datingExport: DatingExportController
    let personalOSCapture: PersonalOSCaptureController
    let personalOSActivities: PersonalOSActivitiesController
    /// Personal OS Read Later → `Read Later/` notes (Mac sync; `ReadLaterAppModel.swift`).
    let readLater: ReadLaterController
    /// The shared Read Later ledger's project and articles (`readLaterLedgerView`): looked at
    /// once per snapshot, read again only when its file changed.
    @ObservationIgnored var readLaterLedgerMemo: (version: Int, stamp: String, view: ReadLaterLedgerView)?
    /// Backend captures → `Captures/` notes (Mac sync; `CaptureInboxAppModel.swift`).
    let captureInbox: CaptureInboxController
    @ObservationIgnored private let aiActivation: LibraryAIActivation?

    /// Granola-connected notes and Granola imports stay out of the dating export, except its
    /// automatic sources (`datingAutomaticPaths`).
    var datingExcludedPaths: Set<String> {
        Set((noteConnections?.records ?? []).filter { $0.hasConnectedFolder != false || $0.usesTherapyLedger }.map(\.path))
            .union(granola.ledger.entries.values.map(\.path))
            .subtracting(datingAutomaticPaths)
    }

    /// Notes the dating board always reads, with no toggle: the journal and every note connected
    /// to a therapy Granola folder (the therapy ledger, the therapy folder or a folder named like
    /// "Therapy"). Follows moves and designation changes because it is computed from them.
    var datingAutomaticPaths: Set<String> {
        var paths = Set<String>()
        if let journalPath { paths.insert(journalPath) }
        paths.formUnion(journalNote?.dailyPaths ?? [])
        paths.formUnion(journalNote?.legacyPaths ?? [])
        for record in noteConnections?.records ?? [] where record.archived != true && granola.isTherapy(record) {
            paths.insert(record.path)
        }
        return paths.filter { DatingExportState.eligible($0) && !$0.hasPrefix(GroupID.trash + "/") }
    }

    /// JC Pad: the dating export and note activities (EC Pad's own Personal OS workflows) never
    /// start, so nothing hands them the library or schedules a pass.
    private func updateDatingExport() {}

    /// Library AI reads the owner's notes only: Claude-written ones and highlights notes never
    /// reach the index (nor Insights, which reads it).
    /// The projects a snapshot change touched get their AI Doc, kinds and tags looked at again;
    /// a change no project lists (an autosave outside every project) touches none.
    private func projectMaterialChanged(from old: LibrarySnapshot) {
        let change = ProjectMaterialChange.between(old, snapshot)
        guard !change.isEmpty else { return }
        libraryAI.projectSynthesis.materialChanged(change)
        libraryAI.projectKinds.materialChanged(change)
        libraryAI.projectTags.materialChanged(change)
    }

    /// Every note by path, built once per snapshot (the project controllers read it per project).
    private var sheetsByPath: [String: SheetMeta] {
        if let memo = sheetsByPathMemo, memo.version == snapshotVersion { return memo.sheets }
        let sheets = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        sheetsByPathMemo = (snapshotVersion, sheets)
        return sheets
    }
    @ObservationIgnored private var sheetsByPathMemo: (version: Int, sheets: [String: SheetMeta])?
    /// Projects whose material was built for the AI Doc, kinds or tags (tests count them).
    @ObservationIgnored private(set) var projectMaterialBuilds = 0

    private func updateLibraryAI() {
        let excluded = aiExcludedPaths.union(readLaterPaths)
        libraryAI.update(sheets: excluded.isEmpty ? snapshot.sheets : snapshot.sheets.filter { !excluded.contains($0.path) }, library: libraryURL,
            unlocked: backgroundWorkAllowed, unreadableCount: snapshot.unreadableCount, pendingDownloads: snapshot.pendingDownloads)
        if aiActivation?.apply(ready: isUsable, configure: { key in
            libraryAI.configure(key: key, model: libraryAI.modelName)
            return libraryAI.error == nil
        }, enable: {
            libraryAI.setEnabled(true)
            return libraryAI.enabled
        }) == true { openInsights() }
    }

    /// Library AI on with analyzed folders: the drawer lists those virtual folders.
    var showsAIFolders: Bool {
        libraryAI.enabled && !libraryAI.folders.isEmpty
    }

    /// A saved scope whose folder is gone falls back to All Notes.
    private func validateScope() {
        // Judged against the library only once it has been scanned: the saved index is read off
        // the main actor while it opens, and its arrival must not drop a restored project scope.
        guard lastScan != nil else { return }
        switch scope {
        case .all:
            break
        case .folder(let path):
            // A folder that is gone, or the Inbox folder (no longer a place, 2026-11-13).
            if GroupID.isNoFolder(path) || !allFolders.contains(where: { $0.path == path }) { scope = .all }
        case .project(let path):
            if project(path) == nil { scope = .all }
        case .aiFolder(let id):
            if !showsAIFolders || libraryAI.paths(forFolder: id) == nil { scope = .all }
        }
    }

    /// AI folders are views: selecting one filters the drawer and never touches files.
    func selectAIFolder(_ id: String) {
        selectScope(.aiFolder(id))
    }

    /// A Library row selects its scope. Leaving a project scope hides its page; the open note stays.
    func selectScope(_ next: NoteScope) {
        directSidebarNotePath = nil
        showsHome = false
        if showsProject != next.projectPath { closeProject() }
        projectPreview = nil
        journalSelected = false
        scope = next
    }

    func showHome() {
        flushSave()
        directSidebarNotePath = nil
        detailPage = nil
        showsProject = nil
        projectPreview = nil
        journalSelected = false
        showsHome = true
    }

    // MARK: Three columns (2026-10-16): sidebar · list · detail

    /// The Journal row was the way in: it, not the list's scope, is the sidebar's selected row
    /// while the journal stays open (one row is selected at a time).
    private(set) var journalSelected = false

    /// The sidebar's one selected row.
    enum SidebarSelection: Equatable { case home, insights, highlights, journal, scope(NoteScope), note(String), showAll }

    var sidebarSelection: SidebarSelection {
        if showsHome { return .home }
        if let detailPage { return detailPage == .insights ? .insights : .highlights }
        if journalSelected && isCurrentNoteJournal { return .journal }
        if let directSidebarNotePath { return .note(directSidebarNotePath) }
        return .scope(scope)
    }

    enum ListContent: Equatable { case home, notes, project(String) }

    var listContent: ListContent {
        if showsHome { return .home }
        if let folder = scope.projectPath, project(folder) != nil { return .project(folder) }
        return .notes
    }

    /// The iPhone always navigates by stack; only regular-width Mac/iPad layouts suppress the list.
    var listColumnVisible: Bool { usesPhoneStack || directSidebarNotePath == nil }

    func restoreListColumn() { directSidebarNotePath = nil }

    func openGlobalSearch() {
        restoreListColumn()
        showGlobalSearch = true
    }

    /// Where an opened PDF should jump once loaded (from Highlights or a Highlights link).
    struct PDFNavigationTarget: Equatable {
        var path: String
        var page: Int?
        var query: String?
    }

    /// Find-in-PDF state for the detail viewer (`ProjectItemPreview`) and Open Beside (`BesidePane`).
    let pdfSearch = PDFSearchController()
    let besidePDFSearch = PDFSearchController()
    /// Pending page/passage jump for the next PDF loaded in `PDFPreview`.
    var pendingPDFNavigation: PDFNavigationTarget?

    /// True when the detail pane is showing a PDF file (not a picture, link, note, or page).
    var isViewingPDF: Bool {
        guard let file = penFile else { return false }
        return (file.target as NSString).pathExtension.lowercased() == "pdf"
    }

    /// A project's link or file shown in the detail (a link's preview card, a PDF, Quick Look);
    /// nil when the detail is the note or the project's overview.
    var projectPreview: ProjectItem? {
        // The same document is never on both sides: shown on the left, it leaves Open Beside.
        didSet {
            if projectPreview?.target != oldValue?.target { pdfSearch.reset() }
            if let target = projectPreview?.target, target == besideDocument?.target { closeBeside() }
        }
    }
    /// Mac-only paired master-doc presentation; My Doc remains the open editable note.
    var masterDocsSideBySideFolder: String?

    /// The list column's width (Mac), dragged within `listMinWidth`…`listMaxWidth`; persisted.
    var listWidth: CGFloat = AppModel.storedListWidth(.standard) {
        didSet {
            let clamped = Self.clampListWidth(listWidth)
            if clamped != listWidth { listWidth = clamped; return }
            UserDefaults.standard.set(Double(listWidth), forKey: Self.listWidthKey)
        }
    }
    static let listWidthKey = "ecpad.listWidth"

    static func clampListWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, Theme.standard.listMinWidth), Theme.standard.listMaxWidth)
    }

    static func storedListWidth(_ defaults: UserDefaults) -> CGFloat {
        clampListWidth((defaults.object(forKey: listWidthKey) as? Double).map { CGFloat($0) } ?? Theme.standard.listWidth)
    }

    /// The Mac Claude reading/margins inspector's width, dragged within
    /// `claudeInspectorMinWidth`…`claudeInspectorMaxWidth`; persisted.
    var claudeInspectorWidth: CGFloat = AppModel.storedClaudeInspectorWidth(.standard) {
        didSet {
            let clamped = Self.clampClaudeInspectorWidth(claudeInspectorWidth)
            if clamped != claudeInspectorWidth { claudeInspectorWidth = clamped; return }
            UserDefaults.standard.set(Double(claudeInspectorWidth), forKey: Self.claudeInspectorWidthKey)
        }
    }
    static let claudeInspectorWidthKey = "ecpad.claudeInspectorWidth"

    static func clampClaudeInspectorWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, Theme.standard.claudeInspectorMinWidth), Theme.standard.claudeInspectorMaxWidth)
    }

    static func storedClaudeInspectorWidth(_ defaults: UserDefaults) -> CGFloat {
        clampClaudeInspectorWidth((defaults.object(forKey: claudeInspectorWidthKey) as? Double).map { CGFloat($0) }
                                  ?? Theme.standard.claudeInspectorWidth)
    }

    /// Whether the Mac side column is showing a compact Claude inspector (reading / margins) rather
    /// than a full two-document split (Write It Up, Analysis, Debate, Live, Beside, History, Markup).
    var isCompactClaudeInspector: Bool {
        draftPaneVisible && (sideWritingMode == .reading || sideWritingMode == .margins)
    }

    /// The sidebar's folded groups (Projects, Pinned, Recent), remembered per group; tests that
    /// pass `scopeDefaults` keep them there.
    @ObservationIgnored let sidebarFolds: SidebarFolds

    /// The folders shown open in the sidebar's tree (by path); persisted.
    var expandedFolders: Set<String> = Set(UserDefaults.standard.stringArray(forKey: AppModel.expandedFoldersKey) ?? []) {
        didSet { UserDefaults.standard.set(expandedFolders.sorted(), forKey: Self.expandedFoldersKey) }
    }
    static let expandedFoldersKey = "ecpad.sidebar.expandedFolders"

    func toggleFolder(_ path: String) {
        if expandedFolders.contains(path) { expandedFolders.remove(path) } else { expandedFolders.insert(path) }
    }

    /// The sidebar's folder rows: the tree, each folder's children only while it is open. The
    /// Inbox folder is not a place (2026-11-13): its notes have no folder, and its own folders
    /// stand at the top (`folderTree`).
    func visibleFolderRows() -> [(folder: GroupNode, depth: Int)] {
        var rows: [(GroupNode, Int)] = []
        func walk(_ nodes: [GroupNode], _ depth: Int) {
            for node in nodes {
                rows.append((node, depth))
                if expandedFolders.contains(node.path) { walk(node.groups, depth + 1) }
            }
        }
        walk(folderTree, 0)
        return rows
    }

    /// The top-level folders the owner sees: every one but the Inbox folder, whose subfolders take
    /// its place, by name.
    var folderTree: [GroupNode] {
        let top = snapshot.root.groups
        guard top.contains(where: { GroupID.isNoFolder($0.path) }) else { return top }
        return top.flatMap { GroupID.isNoFolder($0.path) ? $0.groups : [$0] }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Library AI's themes in the sidebar: a group collapsed until the writer opens it; persisted.
    var themesExpanded = UserDefaults.standard.bool(forKey: AppModel.themesExpandedKey) {
        didSet { UserDefaults.standard.set(themesExpanded, forKey: Self.themesExpandedKey) }
    }
    static let themesExpandedKey = "ecpad.sidebar.themesExpanded"

    /// The three columns, for keyboard focus: Tab moves sidebar → list → note.
    enum Column: Equatable { case sidebar, list, note }

    /// Where Tab goes from `column`: the next one, the note only when one is open (else back to the sidebar).
    static func nextColumn(after column: Column, hasNote: Bool) -> Column {
        switch column {
        case .sidebar: .list
        case .list: hasNote ? .note : .sidebar
        case .note: .sidebar
        }
    }

    /// Where Shift-Tab goes from `column`.
    static func previousColumn(before column: Column) -> Column {
        switch column {
        case .sidebar: .note
        case .list: .sidebar
        case .note: .list
        }
    }

    /// Bumped to put the keyboard in the list column.
    var listFocusRequest = 0

    /// Keyboard focus to `column` (Tab, Return in the sidebar, Go to Sidebar).
    func focusColumn(_ column: Column) {
        switch column {
        case .sidebar: focusDrawer()
        case .list:
            restoreListColumn()
            setDrawer(open: true)
            listFocusRequest += 1
        case .note:
            if openSheet != nil && !showsPage && showsProject == nil && projectPreview == nil { editor.focus() }
        }
    }

    // MARK: iPhone: Home with the library's list and detail pushed above it

    /// A screen pushed over the sidebar on the iPhone.
    enum PhoneRoute: Hashable { case list, detail, recording, history, historyVersion(String) }

    /// The iPhone's stack above the sidebar: the list, then the detail (the note, Insights, a
    /// project's link or file). Every cold launch opens at the root, where Projects and Folders
    /// are (2026-10-17: opening on the last note hid them two unlabeled Backs away); the last note
    /// is loaded but not pushed. A note opened afterwards (a row, search, a Shortcut, the mic)
    /// pushes over it; coming back from the background keeps the stack.
    var phonePath: [PhoneRoute] = [] {
        didSet {
            // Back from the detail: Insights or a preview it showed is closed.
            if oldValue.contains(.detail) && !phonePath.contains(.detail) {
                if detailPage != nil { detailPage = nil }
                projectPreview = nil
                // Saved as the note leaves, not 600 ms into the pop: the list is in its new order
                // on the pop's first frame instead of re-sorting under the writer's eyes (2026-11-14).
                if dirty { flushSave() }
            }
        }
    }

    /// The iPhone shell is the navigation stack (set by `PhoneShell`, and by the size class when
    /// the scene crosses it: `layoutBecameCompact` / `layoutBecameRegular`): opening a note shows it.
    @ObservationIgnored var usesPhoneStack = false

    /// The list column for the sidebar's choice (a folder, a project, All Notes, a theme).
    func phoneShowList() { phonePath = [.list] }

    /// The detail on top (a note opened from the list, search, a link; Insights; the journal):
    /// over the list when it came from there, else straight over the sidebar.
    func phoneShowDetail() {
        guard phonePath.last != .detail else { return }
        phonePath.append(.detail)
    }

    /// The iPhone's sidebar choice: a scope pushes its list; Insights, Highlights and the journal push the detail.
    func phoneChose(_ row: SidebarSelection) {
        switch row {
        case .home:
            showHome()
            phonePath = []
        case .scope: phoneShowList()
        case .note: phoneShowDetail()
        case .showAll: phoneShowList()
        case .insights, .highlights, .journal: phonePath = [.detail]
        }
    }

    /// The detail is on screen (the floating mic shows only there).
    var phoneShowsDetail: Bool { phonePath.last == .detail }

    // MARK: iPhone Duo: the shell follows the size class

    /// What the iPhone's stack shows when the layout turns compact mid-session (closing an iPhone
    /// Duo, a narrow iPad window): the detail that was on screen stays on top, over its list when
    /// a scope chose it (Insights, the journal, a sidebar note, Home's note go straight over Home,
    /// as `phoneChose`); a list alone stays the list; otherwise Home. Not a cold launch, which
    /// always opens at Home. Pure.
    static func phoneRoutes(forLayoutBecomingCompact selection: SidebarSelection, detailShowing: Bool) -> [PhoneRoute] {
        let overList: Bool
        if case .scope = selection { overList = true } else { overList = selection == .showAll }
        switch (detailShowing, overList) {
        case (true, true): return [.list, .detail]
        case (true, false): return [.detail]
        case (false, true): return [.list]
        case (false, false): return []
        }
    }

    /// The regular-width detail holds something to read: the note, Insights, a project's item,
    /// its Read All or its overview.
    var detailShowsContent: Bool {
        openSheet != nil || showsPage || projectPreview != nil || projectReadAllFolder != nil || showsProject != nil
    }

    /// The scene became compact (`ContentView`): `PhoneShell` replaces the split. Its stack is
    /// rebuilt from what the split showed; the history sheet becomes the pushed history, and a
    /// recording cover stays above the shell (`dismissVoiceMemo` closes either form).
    func layoutBecameCompact() {
        usesPhoneStack = true
        // Open Beside stays open but off screen until the scene is wide again: its edits are on disk first.
        flushBesideSave()
        var routes = Self.phoneRoutes(forLayoutBecomingCompact: sidebarSelection, detailShowing: detailShowsContent)
        if showHistorySheet {
            let versions = phonePath.filter { if case .historyVersion = $0 { true } else { false } }
            showHistorySheet = false
            routes += [.history] + versions
        }
        phonePath = routes
    }

    /// The scene became regular (`ContentView`): the split replaces `PhoneShell`, and opening a
    /// note no longer pushes. A pushed recording becomes the full-screen cover, pushed history the sheet.
    func layoutBecameRegular() {
        usesPhoneStack = false
        if phonePath.last == .recording {
            phonePath.removeLast()
            showVoiceMemo = true
        }
        if let history = phonePath.firstIndex(of: .history) {
            phonePath = Array(phonePath[phonePath.index(after: history)...])
            showHistorySheet = true
        }
    }

    /// Capture on Home never inherits the loaded note, journal or project context.
    var homeNewNoteGroup: String { GroupID.inbox }
    var homeVoiceDestination: VoiceDestination { .newNote(GroupID.inbox) }

    /// A fresh note is pushed directly over Home with the editor focused.
    func newSheetFromHome() {
        phonePath = []
        newSheet(in: homeNewNoteGroup)
    }

    /// Recording from Home always creates a new note at the root (no folder, no project).
    func recordVoiceMemoFromHome() {
        phonePath = []
        guard prepareVoiceMemo(to: homeVoiceDestination) else { return }
        phonePath = [.recording]
        guard voice.stage == .idle else { return }
        Task { await voice.start() }
    }

    /// Home ignores the selected scope and keeps one newest-first, capped list.
    var homeRecentSheets: [SheetMeta] {
        PhoneHomeRecents.make(visibleSheets, claudeWritten: claudeWrittenPaths)
    }

    /// Home's cards, memoized like `noteCards`: rebuilt only when the notes, Claude's notes, the
    /// card facts, handwriting or the day changed, so a re-render doesn't re-filter, re-sort and
    /// re-card the library (2026-11-14). `covered`: the iPhone's Home under a pushed screen keeps
    /// the cards it last showed without observing the library, so nothing under an open note
    /// re-runs on an autosave; the pop (a `phonePath` change) brings the current ones.
    func homeCards(covered: Bool = false, now: Date = Date()) -> NoteCardList {
        if covered, let cached = homeCardsCache { return cached.cards }
        let metadata = noteCardMetadata()
        // `snapshot` read here so a view showing the cards observes it (the version is not observed).
        let key = HomeCardsKey(snapshot: noteSnapshotVersion, notes: snapshot.sheets.count, pending: pendingRemovals,
                               claude: claudeWrittenPaths, metadata: noteCardMetadataBuilds,
                               handwriting: handwriting.revision, day: Calendar.current.startOfDay(for: now))
        if let cached = homeCardsCache, cached.key == key { return cached.cards }
        homeCardBuilds &+= 1
        let cards = NoteCardList.make(sheets: PhoneHomeRecents.make(visibleSheets, claudeWritten: key.claude, now: now),
                                      metadata: metadata, context: .home, handwritten: handwriting.paths, now: now)
        homeCardsCache = (key, cards)
        return cards
    }

    private struct HomeCardsKey: Equatable {
        let snapshot: Int; let notes: Int; let pending: Set<String>; let claude: Set<String>
        let metadata: Int; let handwriting: Int; let day: Date
    }
    @ObservationIgnored private var homeCardsCache: (key: HomeCardsKey, cards: NoteCardList)?
    /// Times Home's cards were built (tests prove a re-render reuses them).
    @ObservationIgnored private(set) var homeCardBuilds = 0

    /// A project's item from its list: a note (also one in the Trash) opens beside the list, the
    /// project staying selected; a link or file shows its preview in the detail.
    func openProjectItem(_ item: ProjectItem) {
        guard isUsable else { return }
        projectReadAllFolder = nil
        journalSelected = false
        detailPage = nil
        switch item.type {
        case .meeting:
            // A pending link shows its card while this device brings the meeting in (when it has
            // the key and has not given up on the link); a known meeting is made on demand.
            if GranolaMeetingLink.isMeeting(item.target), granola.meetingID(for: item.target) == nil {
                flushSave()
                showsProject = nil
                projectPreview = item
                if usesPhoneStack { phoneShowDetail() }
                guard !granola.unfindableMeetingLinks.contains(item.target) else { return }
                let folder = projects(containing: item.target).first?.folder
                Task { [weak self] in
                    await self?.resolveMeetingLink(item.target, title: item.title, date: item.date,
                                                   addTo: folder, openWhenReady: true)
                }
                return
            }
            if let id = granola.meetingID(for: item.target), granola.ledger.entries[id]?.isMeetingNote != true {
                if GranolaNoteID.isWellFormed(id) {
                    Task { [weak self] in await self?.materializeMeeting(id: id, addTo: nil, openWhenReady: true) }
                    return
                }
                // Granola can't send it: the note opens as it is, and the import (which asks
                // nothing) adopts it when it already has its summary, else says why.
                Task { [weak self] in await self?.materializeMeeting(id: id, addTo: nil, openWhenReady: false) }
            }
            if item.state == .missing {
                flushSave()
                showsProject = nil
                projectPreview = item
                if usesPhoneStack { phoneShowDetail() }
                return
            }
            projectPreview = nil
            showsProject = nil
            selectedSheet = item.target
        case .note, .voice, .passage:
            guard item.state != .missing else { return }
            projectPreview = nil
            showsProject = nil
            let (path, day) = JournalPassages.split(item.target)
            selectedSheet = path
            if openSheet?.path == path { showsProject = nil }
            // A journal passage opens at its day.
            if let day, openSheet?.path == path {
                let headings = NoteOutline.headings(in: editor.text)
                if let found = JournalLayout.scan(headings).days.first(where: { $0.day == day }) {
                    updateOutline()
                    navigate(to: headings[found.index])
                }
            }
        case .claudeCode:
            // Claude Code's note opens in the note editor like a note (2026-11-12), editable and
            // with Mark Up, while staying out of the library (`ClaudeCodeNotesAppModel.swift`).
            guard item.state != .missing else { return }
            projectPreview = nil
            showsProject = nil
            selectedSheet = item.target
        case .link, .file, .synthesis:
            flushSave()
            showsProject = nil
            projectPreview = item
        case .debate:
            openProjectDebate((item.target as NSString).deletingLastPathComponent)
            return
        }
        if usesPhoneStack { phoneShowDetail() }
    }

    /// The detail shows `item` (the list highlights it).
    func isProjectItemSelected(_ item: ProjectItem) -> Bool {
        if let projectPreview { return projectPreview.id == item.id }
        return (item.isNote || item.type == .claudeCode) && showsProject == nil && !showsPage && openSheet?.path == item.target
    }

    /// Esc in the drawer: select the explicit All Notes row.
    @discardableResult
    func selectAllNotes() -> Bool {
        guard scope != .all else { return false }
        selectScope(.all)
        return true
    }

    /// The drawer's Insights row.
    func openInsights() {
        guard isUsable else { return }
        flushSave()
        showDetailPage(.insights)
    }

    /// Insights or Highlights in place of the note (pushed on the iPhone by `phoneChose`).
    func showDetailPage(_ page: DetailPage) {
        projectReadAllFolder = nil
        directSidebarNotePath = nil
        showsHome = false
        showsProject = nil
        projectPreview = nil
        detailPage = page
    }

    /// Back to the note (⌘[, the iPhone's Back, or opening any note): leaves Insights or a project page.
    func closeInsights() {
        projectReadAllFolder = nil
        detailPage = nil
        showsProject = nil
        projectPreview = nil
        widenScopeForOpenNote()
    }

    /// The drawer never names a scope that hides the open note (the journal from a project, Back to
    /// note from a project page): the scope widens to All Notes.
    func widenScopeForOpenNote() {
        if let path = openSheet?.path, !scopeContains(path) { scope = .all }
    }

    /// Page-level and command Back affordances exist only when there is a note to return to.
    var canBackToNote: Bool { openSheet != nil && !lock.isLocked }

    /// The one Back to Note action used by ⌘[ and both full-page destinations.
    func backToNote() {
        guard canBackToNote else { return }
        closeInsights()
    }

    /// A drawer note row: opens it (and leaves Insights or a project page, even for the open note).
    func openFromDrawer(_ path: String, beside: Bool = false) {
        if beside { openBeside(path); return }
        directSidebarNotePath = nil
        projectReadAllFolder = nil
        detailPage = nil
        showsProject = nil
        projectPreview = nil
        journalSelected = false
        if !scopeContains(path) { scope = .all }
        selectedSheet = path
    }

    /// A note in the Projects sidebar opens directly beside the sidebar on Mac and iPad, without
    /// changing the list scope. The iPhone passes `direct: false` and keeps its existing push flow.
    func openProjectSidebarNote(_ path: String, direct: Bool = true) {
        guard isUsable, let sheet = snapshot.sheets.first(where: { $0.path == path }) else { return }
        projectReadAllFolder = nil
        showsHome = false
        detailPage = nil
        showsProject = nil
        projectPreview = nil
        journalSelected = false
        directSidebarNotePath = direct ? path : nil
        if !direct { scope = sheet.group.isEmpty ? .all : .folder(sheet.group) }
        selectedSheet = path
    }

    /// “Show All” belongs to the Projects space: only the middle column changes.
    func showAllFromProjectsSidebar() {
        guard isUsable else { return }
        directSidebarNotePath = nil
        projectReadAllFolder = nil
        showsHome = false
        detailPage = nil
        showsProject = nil
        projectPreview = nil
        journalSelected = false
        scope = .all
        notInProjectOnly = false
    }

    /// An Insights quote: its passage selected in its note. Uses the Library AI passage when it is
    /// loaded (exact place); otherwise the quote's first occurrence in the note (iOS, changed index).
    /// A quote's surroundings for the source preview, from the note as it is now (the editor's
    /// text when it is open); nil when the note is gone, not downloaded, or no longer holds the quote.
    func insightContext(_ quote: InsightQuote) -> PassageContext? {
        let text: String
        if openSheet?.path == quote.path {
            text = editor.text
        } else {
            guard let sheet = snapshot.sheets.first(where: { $0.path == quote.path }), sheet.contentAvailable else { return nil }
            text = sheet.content
        }
        return Insights.context(of: quote.quote, in: text)
    }

    func openInsightQuote(_ quote: InsightQuote) {
        guard isUsable else { return }
        if let source = libraryAI.source(for: quote.evidence), source.path == quote.path {
            openAISource(quote.evidence)
            return
        }
        guard let sheet = snapshot.sheets.first(where: { $0.path == quote.path }) else {
            errorTitle = "Source Changed"
            errorMessage = "This note was moved or deleted. Refresh Insights to update it."
            return
        }
        reveal(sheet)
        guard openSheet?.path == quote.path else { return }
        let found = (editor.text as NSString).range(of: quote.quote, options: .literal)
        guard found.location != NSNotFound else {
            errorTitle = "Source Changed"
            errorMessage = "This passage changed. Refresh Insights to update it."
            return
        }
        editor.releaseTypewriter()
        editor.selection = found
        editor.focus()
    }

    func openAISource(_ evidence: AIEvidence) {
        guard isUsable, let source = libraryAI.source(for: evidence),
              let sheet = snapshot.sheets.first(where: { $0.path == source.path }) else { return }
        if !scopeContains(source.path) { scope = .all }
        reveal(sheet)
        guard openSheet?.path == source.path else { return }
        var current = sheet
        current.content = editor.text
        guard AICorpus.chunks(from: [current]).contains(where: { $0.id == source.id }),
              let localRange = AICorpus.locate(quote: evidence.quote, in: source.text, near: 0) else {
            errorTitle = "Source Changed"
            errorMessage = "This source changed. Refresh Library AI to update the connection."
            return
        }
        editor.releaseTypewriter()
        editor.selection = NSRange(location: source.location + localRange.location, length: localRange.length)
        editor.focus()
    }
    /// The sheet list's selection. Setting it opens that sheet (after flushing the current one).
    var selectedSheet: String? {
        didSet {
            guard selectedSheet != oldValue else { return }
            if selectedSheet != openSheet?.path, live.isOpen {
                saveLiveFile()
                live.close()
                showsDraftPane = false
                phoneShowsLiveVersion = false
            }
            if selectedSheet == besidePath { closeBeside() }
            if let path = selectedSheet, path != openSheet?.path { phoneShowsLiveVersion = false }
            if let path = selectedSheet, path != openSheet?.path { open(path) } else if selectedSheet == nil { flushSave() }
        }
    }
    private(set) var openSheet: OpenSheet? {
        didSet {
            if openSheet == nil { isOpenSheetDownloading = false }
            if openSheet == nil, oldValue != nil {
                libraryAI.reading.noteClosed(); libraryAI.exchange.reset()
                threads.open(nil)
                editor.setMarginThreads([:])
            }
        }
    }

    /// A selected iCloud placeholder stays selected and read-only until the download rescan.
    private(set) var isOpenSheetDownloading = false
    @ObservationIgnored private var pendingSheetWasRestored = false

    // MARK: UI state
    /// The drawer (sidebar) is shown. Persisted; `-ecpad.drawerOpen YES` at launch forces it.
    var drawerOpen: Bool = UserDefaults.standard.object(forKey: AppModel.drawerKey) == nil || UserDefaults.standard.bool(forKey: AppModel.drawerKey) {
        didSet { UserDefaults.standard.set(drawerOpen, forKey: Self.drawerKey); alignEditorTop() }
    }
    /// Focus: drawer, title-bar icons and word count all hidden; Esc leaves. Persisted.
    var isFocus: Bool = UserDefaults.standard.bool(forKey: AppModel.focusKey) {
        didSet {
            UserDefaults.standard.set(isFocus, forKey: Self.focusKey)
            editor.selectionBarFocusMode = isFocus
            pushMarginNotes()
            alignEditorTop()
        }
    }

    /// Mac: beside the sidebar and list the note's first line starts level with the list's title
    /// (2026-10-17, Eddie: “spacing is weird”: a 96 pt empty band sat above it); the note alone
    /// (⌃⌘S, Focus) keeps `editorPadTop`. `MacShell` applies it when it appears.
    func alignEditorTop() {
        #if os(macOS)
        editor.firstLineTop = sidebarVisible ? Theme.standard.editorPadTopBesideList : nil
        #endif
    }
    /// Bumped to ask the drawer to take keyboard focus.
    var drawerFocusRequest = 0
    private(set) var saveState: SaveState = .saved {
        didSet {
            // A failed save turns the footer red; VoiceOver hears it once, not again on every retry
            // that fails the same way, until a save succeeds.
            switch saveState {
            case .failed(let message) where message != announcedSaveFailure:
                announcedSaveFailure = message
                Announcer.shared.announce("Save failed. " + message)
            case .saved: announcedSaveFailure = nil
            default: break
            }
        }
    }
    @ObservationIgnored private var announcedSaveFailure: String?
    private(set) var stats = TextStats.zero {
        didSet { scheduleSplitSuggestion() }
    }
    var prompt: PromptRequest?
    var confirmEmptyTrash = false
    var showGlobalSearch = false
    var errorMessage: String?
    /// The error alert's title: what failed ("Couldn't Save Note"), never a generic apology.
    var errorTitle = AppCopy.genericErrorTitle
    var noteSplitPreview: NoteSplitPreview?
    private(set) var noteSplitSuggestionState = NoteSplitSuggestionState()
    private(set) var splitSuggestionEntryCount: Int?
    @ObservationIgnored private var noteSplitSuggestionURL: URL?
    @ObservationIgnored private var splitSuggestionTask: Task<Void, Never>?
    /// The note `splitSuggestionEntryCount` belongs to, and the word count it was last answered for.
    @ObservationIgnored private var splitSuggestionPath: String?
    @ObservationIgnored private var splitSuggestionAnsweredWords: Int?
    @ObservationIgnored private var splitContentRevision = 0
    @ObservationIgnored private var journalSplitConnectionUndo: [String: String] = [:]
    @ObservationIgnored private var journalSplitUndo: [String: JournalDesignation] = [:]
    var projectReadAllFolder: String?
    private var projectReadAllOrderRevision = 0
    /// The window's undo manager (set by the root view), for Undo Move to Trash.
    @ObservationIgnored weak var undoManager: UndoManager?

    /// ⌘K's "Ask Library AI" row: close search, then open Insights on a library conversation
    /// (the latest one when it is recent, else a new one) and send it the question.
    func askLibraryAI(_ query: String) {
        let question = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isUsable, !question.isEmpty else { return }
        showGlobalSearch = false
        ask(question, opening: ConversationSeed())
    }

    var showFolderPicker = false
    var themeMode: ThemeMode = ThemeMode(rawValue: UserDefaults.standard.string(forKey: "ecpad.theme") ?? "") ?? .system {
        didSet {
            UserDefaults.standard.set(themeMode.rawValue, forKey: "ecpad.theme")
            themeMode.apply()
        }
    }

    // MARK: Typewriter (View > Typewriter Scrolling, View > Focus On, Settings > Writing)
    var typewriterScrolling: Bool = UserDefaults.standard.bool(forKey: AppModel.typewriterKey) {
        didSet { UserDefaults.standard.set(typewriterScrolling, forKey: Self.typewriterKey); pushTypewriter() }
    }
    var typewriterPosition: TypewriterPosition =
        TypewriterPosition(rawValue: UserDefaults.standard.string(forKey: AppModel.typewriterPositionKey) ?? "") ?? .middle {
        didSet { UserDefaults.standard.set(typewriterPosition.rawValue, forKey: Self.typewriterPositionKey); pushTypewriter() }
    }
    var focusUnit: FocusUnit = FocusUnit(rawValue: UserDefaults.standard.string(forKey: AppModel.focusUnitKey) ?? "") ?? .off {
        didSet { UserDefaults.standard.set(focusUnit.rawValue, forKey: Self.focusUnitKey); pushTypewriter() }
    }

    /// ⌃⌘P: Off -> Line -> Sentence -> Paragraph -> Off.
    func cycleFocusUnit() { focusUnit = focusUnit.next }

    private func pushTypewriter() {
        editor.typewriter = TypewriterOptions(scrolling: typewriterScrolling, position: typewriterPosition, focus: focusUnit)
    }

    // MARK: Text (Settings › Writing › Text; View › Make Text Bigger / Smaller / Actual Size)
    /// The writer's font, size and spacing: app-wide in UserDefaults, applied to the open note at once.
    var typography = TypographyPreferences.load() {
        didSet {
            let clamped = typography.clamped()
            if clamped != typography { typography = clamped }
            guard typography != oldValue else { return }
            typography.save()
            markup.renderTheme = Theme.standard.with(typography)
            editor.setTypography(typography)
            draftEditor.setTypography(typography)
            historyEditor.setTypography(typography)
            besideEditor.setTypography(typography)
        }
    }

    /// ⌘+ / ⌘−: one point bigger or smaller, within 13–24 pt.
    func makeTextBigger() { typography = typography.resized(by: 1) }
    func makeTextSmaller() { typography = typography.resized(by: -1) }
    /// ⌘0: back to the default size; the other text preferences stay.
    func makeTextActualSize() { typography = typography.actualSize() }

    // MARK: Transcript summaries
    let transcriptSummary = TranscriptSummaryController()

    func summarizeTranscripts(style: TranscriptSummaryStyle = .general) {
        #if os(macOS)
        guard canFormat, isUsable, !transcriptSummary.isWorking else { return }
        flushSave()
        guard !dirty, saveState == .saved, let store, let path = openSheet?.path else {
            transcriptSummary.fail("Save this note before summarizing.")
            return
        }
        let before = editor.text
        guard !TranscriptSections.pending(in: before).isEmpty else {
            transcriptSummary.fail("No new content to summarize. Existing summaries are kept.")
            return
        }
        guard let request = libraryAI.requestForNoteSummary() else {
            transcriptSummary.fail("Add your Claude API key in Library AI settings first.")
            return
        }
        let modelName = libraryAI.modelName
        transcriptSummary.start(text: before, style: style, request: request, isCurrent: { [weak self] in
            guard let self else { return false }
            return self.isUsable && self.libraryURL?.standardizedFileURL == store.root && self.openSheet?.path == path &&
                self.editor.text == before && !self.dirty && self.libraryAI.modelName == modelName
        }, commit: { [weak self] next in
            guard let self else { throw CancellationError() }
            let written = try store.updateFile(path) { current in
                guard current == before else { throw TranscriptSummaryError.changedSource }
                return next
            }
            self.editor.reloadKeepingSelection(next)
            self.marginTextReloaded(path: path, text: next)
            self.lastSynced = SyncedFile(text: next, mtime: written.flatMap(OwnWriteLedger.modificationDate))
            self.dirty = false
            self.saveState = .saved
            self.updateOutline()
            self.stats = MarkdownText.stats(next)
            if let written { self.ownWrites.recordWrite(written, mtime: OwnWriteLedger.modificationDate(written)) }
            if let meta = store.metadata(path, content: next), self.snapshot.upsert(meta, replacing: path) {} else { self.scheduleRefresh() }
        })
        #endif
    }

    // MARK: Note AI

    /// Notes like the open one, from Library AI's passage summaries (no request). The term index is
    /// built once per index revision and the ranking memoized per note, so typing does not re-rank;
    /// while a saved edit of the open note is re-read, the last list stays.
    func relatedNotes() -> [RelatedNote] {
        guard let path = openSheet?.path, !(openSheet?.isTrashed ?? true), !isExcludedFromAI(path) else { return [] }
        let key = RelatedKey(path: path, revision: libraryAI.revision)
        if let cached = relatedCache, cached.key == key { return cached.notes }
        if let cached = relatedCache, cached.key.path == path, !libraryAI.chunks.contains(where: { $0.path == path }) { return cached.notes }
        let notes = RelatedNotes.rank(for: path, in: currentRelatedIndex(), folders: libraryAI.folders)
        relatedCache = (key, notes)
        return notes
    }
    /// The term index of Library AI's passages, built once per index revision.
    private func currentRelatedIndex() -> RelatedNotes.Index {
        if let built = relatedIndex, built.revision == libraryAI.revision { return built.index }
        let index = RelatedNotes.Index(chunks: libraryAI.chunks, summaries: libraryAI.state.summaries)
        relatedIndex = (libraryAI.revision, index)
        return index
    }
    private struct RelatedKey: Equatable { let path: String; let revision: Int }
    @ObservationIgnored private var relatedCache: (key: RelatedKey, notes: [RelatedNote])?
    @ObservationIgnored private var relatedIndex: (revision: Int, index: RelatedNotes.Index)?

    /// ⌘K by meaning (Mac): passages whose summary or AI folder matches `query`, from the Library AI
    /// index already on this Mac (no request). The word index is built once per index revision.
    func meaningHits(_ query: String) -> [MeaningHit] {
        #if os(macOS)
        guard isUsable, libraryAI.enabled, !libraryAI.state.summaries.isEmpty else { return [] }
        let key = MeaningKey(revision: libraryAI.revision, themes: libraryAI.insights.state.themeTaxonomy, themed: libraryAI.insights.state.passageThemes.count)
        let index: MeaningSearch.Index
        if let built = meaningIndex, built.key == key { index = built.index } else {
            index = MeaningSearch.Index(chunks: libraryAI.chunks, summaries: libraryAI.state.summaries, folders: libraryAI.folders,
                                        themes: libraryAI.insights.state.passageThemes)
            meaningIndex = (key, index)
        }
        return MeaningSearch.rank(query, in: index)
        #else
        return []
        #endif
    }
    private struct MeaningKey: Equatable { let revision: Int; let themes: String?; let themed: Int }
    @ObservationIgnored private var meaningIndex: (key: MeaningKey, index: MeaningSearch.Index)?

    /// A ⌘K meaning result: its passage selected in its note.
    func openMeaningHit(_ hit: MeaningHit) {
        openAISource(AIEvidence(chunkID: hit.chunkID, quote: hit.anchor))
    }

    func openRelated(_ path: String) {
        guard isUsable, let sheet = snapshot.sheets.first(where: { $0.path == path }) else { return }
        reveal(sheet)
    }

    /// Ask About Selection: one answer quoting the open note, about `focus` (the selected passage).
    func askAboutNote(_ question: String, focus: String) {
        #if os(macOS)
        guard isUsable else { return }
        flushSave()
        guard let path = openSheet?.path else { return }
        // The editor's flushed text, so the answer reflects what was just written.
        libraryAI.askNote(path: path, question: question, text: editor.text, focus: focus)
        #endif
    }

    /// A pending project meeting link: resolved to its Granola meeting, then made into a note
    /// (`materializeMeeting`), on whichever device has the key.
    private func resolveMeetingLink(_ address: String, title: String, date: Date?, addTo folder: String?,
                                    openWhenReady: Bool, resolver: GranolaMeetingLinkResolver? = nil) async {
        guard isUsable, let root = store?.root,
              let entry = await granola.resolveMeetingLink(address, title: title, date: date, resolver: resolver),
              isUsable, store?.root == root, let id = granola.meetingID(for: entry.path) else { return }
        await materializeMeeting(id: id, addTo: folder, openWhenReady: openWhenReady)
    }

    #if os(macOS)
    /// Shows the Ask / Enhance Selection popover (tests capture it instead of showing a window).
    @ObservationIgnored lazy var presentSelectionPopover: (NSViewController, NSPopover.Behavior) -> Bool = { [unowned self] in
        editor.showSelectionPopover($0, behavior: $1)
    }
    /// Closes it (tests stand in for the popover).
    @ObservationIgnored lazy var dismissSelectionPopover: () -> Void = { [unowned self] in
        editor.closeSelectionPopover()
    }
    #endif

    /// Edit › Ask About Selection: a popover at the selection, answered from this note only.
    var canAskAboutSelection: Bool {
        #if os(macOS)
        isUsable && openSheet != nil && !showsPage && showsProject == nil && libraryAI.enabled
        #else
        false
        #endif
    }

    func askAboutSelection() {
        #if os(macOS)
        guard canAskAboutSelection else { return }
        let range = editor.selection
        let text = editor.text as NSString
        guard range.length > 0, NSMaxRange(range) <= text.length else {
            showJournalStatus("Select text to ask about it.")
            return
        }
        let selection = text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selection.isEmpty else { showJournalStatus("Select text to ask about it."); return }
        libraryAI.cancelNoteAsk()
        let view = SelectionAskView(selection: String(selection.prefix(4000))).environment(self).environment(\.theme, .standard)
        if !presentSelectionPopover(NSHostingController(rootView: view), .transient) {
            showJournalStatus("Scroll the selection into view to ask about it.")
        }
        #endif
    }

    // MARK: Enhance Selection (Edit › Enhance Selection…, ⇧⌘E, right-click; Mac)
    /// The rewrite of the selected passage, streaming into the selection popover.
    @ObservationIgnored let enhance = EnhanceController()

    /// The passage being enhanced: where it was, its exact text, the note it is in, and that note as Claude reads it.
    struct EnhanceTarget: Equatable {
        var path: String
        var range: NSRange
        var text: String
        var note: String
    }
    @ObservationIgnored private(set) var enhanceTarget: EnhanceTarget?

    /// Ask's conditions, on a note that can be written.
    var canEnhanceSelection: Bool { canAskAboutSelection && canFormat }

    /// The selected passage (whole paragraphs, ≤ `EnhanceEngine.maxSelection`) in a popover where
    /// Claude rewrites it. Nothing is sent until an instruction is chosen, nothing written until
    /// Replace or Insert Below.
    func enhanceSelection() {
        #if os(macOS)
        guard canEnhanceSelection, let path = openSheet?.path else { return }
        let text = editor.text as NSString
        guard let range = EnhanceEngine.passage(in: text, selection: editor.selection) else {
            showJournalStatus("Select text to enhance it.")
            return
        }
        enhance.reset()
        let passage = text.substring(with: range)
        enhanceTarget = EnhanceTarget(path: path, range: range, text: passage, note: EnhanceEngine.noteContext(editor.text, passage: range))
        let host = NSHostingController(rootView: SelectionEnhanceView(selection: passage).environment(self).environment(\.theme, .standard))
        host.sizingOptions = .preferredContentSize
        if !presentSelectionPopover(host, .semitransient) {
            enhanceTarget = nil
            showJournalStatus("Scroll the selection into view to enhance it.")
        }
        #endif
    }

    /// The popover's Enhance and presets: the passage rewritten as `instruction` asks (empty: the default).
    func startEnhancement(_ instruction: String) {
        guard isUsable, let target = enhanceTarget else { return }
        enhance.begin(note: target.note, selection: target.text, instruction: instruction)
    }

    /// Replace or Insert Below: the rewrite goes into the note as one undo step named “Enhance”,
    /// where the passage is now (found again if the text moved; refused if it is gone).
    func applyEnhancement(_ mode: EnhanceApply) {
        #if os(macOS)
        guard canFormat, let target = enhanceTarget, let result = enhance.result else { return }
        guard openSheet?.path == target.path,
              let range = EnhanceEngine.locate(target.text, at: target.range, in: editor.text as NSString) else {
            enhance.error = "The passage changed while Claude was writing. Copy the result instead."
            return
        }
        guard snapshotBeforeClaudeEdit() else { return }
        let length = (result as NSString).length
        switch mode {
        case .replace:
            editor.replace(range, with: result, selecting: NSRange(location: range.location, length: length), undoName: "Enhance")
        case .below:
            let end = NSMaxRange(range)
            editor.replace(NSRange(location: end, length: 0), with: "\n\n" + result,
                           selecting: NSRange(location: end + 2, length: length), undoName: "Enhance")
        }
        enhanceTarget = nil
        dismissSelectionPopover()
        flushSave()
        #endif
    }

    /// The popover closed (Esc, a click in the note, Replace): any rewrite in progress stops.
    func selectionPopoverClosed() {
        enhance.cancel()
    }

    // MARK: Personal OS capture

    /// ⌥⌘P and the AI tab button: off while a send is in flight, so one capture is never sent twice.
    var canSendToPersonalOS: Bool {
        #if os(macOS)
        isUsable && openSheet != nil && !personalOSCapture.isWorking
        #else
        false
        #endif
    }

    /// ⌥⌘P: the selection, or the caret's paragraph, goes to Personal OS smart capture. The note is unchanged.
    /// Its status shows in the footer as well as the AI tab.
    func sendSelectionToPersonalOS() {
        #if os(macOS)
        guard canSendToPersonalOS else { return }
        openLoopAttempt = nil
        let text = PersonalOSCaptureController.pickText(editor.text, selection: editor.selection)
        let refusal = text.isEmpty ? PersonalOSCaptureError.empty : text.count > PersonalOSCaptureClient.maxCharacters ? PersonalOSCaptureError.tooLong : nil
        if let refusal {
            personalOSCapture.fail(refusal.localizedDescription)
            showJournalStatus(refusal.localizedDescription)
            return
        }
        personalOSCapture.send(text: text, url: nil)
        #endif
    }

    // MARK: Open loops → Personal OS

    /// Mac, paired with Personal OS (an origin saved or from the Dating pairing): open loops get a
    /// quiet Send to Personal OS. The token is read only when one is sent.
    var canSendOpenLoops: Bool {
        #if os(macOS)
        !personalOSCapture.origin.isEmpty && openLoopSends != nil
        #else
        false
        #endif
    }

    /// The Insights page's Open loops whose quotes sit in the note at `path` (the note panel's AI tab).
    func openLoops(in path: String?) -> [InsightItem] {
        guard let path, !isExcludedFromAI(path) else { return [] }
        return libraryAI.insights.state.recent.filter { $0.label == Self.openLoopLabel && $0.quotes.contains { $0.path == path } }
    }
    static let openLoopLabel = "Open loop"

    func openLoopSent(_ item: InsightItem) -> Bool { openLoopSends?.contains(item) ?? false }
    func openLoopSending(_ item: InsightItem) -> Bool { openLoopAttempt == item.id && personalOSCapture.isWorking }
    /// Why the last send of `item` failed (shown under it until another send starts).
    func openLoopError(_ item: InsightItem) -> String? {
        guard openLoopAttempt == item.id, !personalOSCapture.isWorking, !openLoopSent(item) else { return nil }
        return personalOSCapture.status
    }

    /// Sends one open loop (its title, dated quotes and an `ecpad://note/` source) to smart capture,
    /// and remembers it once Personal OS has filed it; the status shows in the footer.
    func sendOpenLoop(_ item: InsightItem) {
        #if os(macOS)
        guard canSendOpenLoops, isUsable, !personalOSCapture.isWorking, !openLoopSent(item), let sends = openLoopSends,
              item.quotes.contains(where: { !isExcludedFromAI($0.path) }) else { return }
        openLoopAttempt = item.id
        personalOSCapture.send(text: OpenLoopSends.captureText(item), url: OpenLoopSends.sourceURL(item)) { [weak self] _ in
            do { try sends.markSent(item) } catch { self?.report(error, title: "Couldn't Remember the Sent Open Loop") }
        }
        #endif
    }

    // MARK: Note inspector
    var notePanelVisible = UserDefaults.standard.object(forKey: "ecpad.notePanelVisible") as? Bool ?? true {
        didSet { UserDefaults.standard.set(notePanelVisible, forKey: "ecpad.notePanelVisible") }
    }
    var notePanelTab: NotePanelTab = .contents { didSet { marginDemandChanged() } }
    var showNotePanelSheet = false { didSet { marginDemandChanged() } }

    // MARK: Margin notes (View › Show Margin Notes, ⌃⌘M)
    /// Claude's comments beside the text (Mac; iOS where the note's pane is wide enough). Persisted; on by default.
    var marginsVisible = AppModel.storedMarginsVisible(.standard) {
        didSet { UserDefaults.standard.set(marginsVisible, forKey: Self.marginsVisibleKey); pushMarginNotes() }
    }
    /// The open note's margin notes (`showMarginNotes`); never another note's.
    private(set) var marginNotes: [MarginNote] = []
    @ObservationIgnored private var marginNotesPath: String?

    static let marginsVisibleKey = "ecpad.margins.visible"

    static func storedMarginsVisible(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: marginsVisibleKey) as? Bool ?? true
    }

    func toggleMarginNotes() { marginsVisible.toggle() }

    /// Comments for the note at `path`, shown beside it while it is open (ignored for any other note).
    func showMarginNotes(_ notes: [MarginNote], for path: String) {
        guard path == openSheet?.path else { return }
        marginNotesPath = path
        marginNotes = notes
        pushMarginNotes()
    }

    /// Mac: the width a legacy vertical scroller takes from the note's editor (Show scroll bars:
    /// Always, or a mouse attached), so the footer centres on the editor's own width
    /// (`EditorController.onScrollerWidthChange`). 0 with overlay scrollers and on iOS.
    var editorScrollerWidth: CGFloat = 0

    /// The margin column is in use, not in Focus: margin notes (the toggle on, Library AI on) or,
    /// on the Mac, a conversation in the margin. The text column makes room for it
    /// (`Theme.editorColumnLeft`); comments arriving never move the text.
    var marginColumn: Bool {
        #if os(macOS)
        !isFocus && (marginNotesShown || !threads.visible.isEmpty)
        #else
        // iOS: Claude's notes only (conversations stay in the Claude sheet). Mark Up leaves the
        // column where it is; the notes stop drawing (`EditorController.layoutMarginNotes`).
        !isFocus && marginNotesShown
        #endif
    }

    /// Claude's margin notes show: the toggle on and Library AI on.
    var marginNotesShown: Bool { marginsVisible && libraryAI.enabled }

    #if os(iOS)
    /// iOS asks Claude about the open note only where its margin notes can be seen: the margin
    /// column beside it now (`marginColumn` with a pane wide enough, `EditorController.marginRoom`)
    /// or the Claude sheet's Margin Notes list. The Mac always asks (`MarginNotesController.wanted`).
    var marginNotesWanted: Bool {
        (marginColumn && editor.marginRoom) || (showNotePanelSheet && notePanelTab == .margins)
    }
    @ObservationIgnored private var marginNotesWere = false
    #endif

    /// iOS: the open note's notes just became visible, so it is asked about when stale.
    private func marginDemandChanged() {
        #if os(iOS)
        let now = marginNotesWanted
        guard now != marginNotesWere else { return }
        marginNotesWere = now
        if now { margins.wantedChanged() }
        #endif
    }

    /// The editor's margin: the open note's notes (minus those a conversation grew from) and conversations.
    private func pushMarginNotes() {
        var notes = marginNotesShown && marginNotesPath != nil && marginNotesPath == openSheet?.path ? marginNotes : []
        let seeds = Set((threads.threads + [threads.pending].compactMap { $0 }).compactMap(\.seed))
        if !seeds.isEmpty { notes.removeAll { seeds.contains(MarginNoteHides.key(paragraphID: $0.id, text: $0.comment)) } }
        editor.setMarginNotes(notes, visible: marginColumn)
        let open = Set(threads.visible.map(\.id))
        let ranges = threads.anchors.filter { open.contains($0.key) }
        let focused = threads.focusedID.flatMap { id -> NSRange? in
            guard let block = ranges[id], let quote = threads.thread(id)?.quote, !quote.isEmpty else { return nil }
            let source = editor.text as NSString
            guard NSMaxRange(block) <= source.length else { return nil }
            let found = source.range(of: quote, options: [], range: block)
            return found.location == NSNotFound ? block : found
        }
        editor.setMarginThreads(ranges, focusedID: threads.focusedID, underline: focused)
        marginDemandChanged()
    }

    // MARK: Conversations in the margin (Edit › Comment… ⌥⌘M, right-click, a margin note's click)

    /// The open note's conversations with Claude, kept outside the note (`MarginThreadStore`).
    @ObservationIgnored let threads = MarginThreadsController()

    /// Comment…: a writable note is open.
    var canComment: Bool { canFormat && isUsable }

    /// Comment…: a conversation about the selection (else the caret's block), its card open beside it.
    func commentOnSelection() {
        guard canComment, let path = openSheet?.path else { return }
        let text = editor.text
        let ns = text as NSString
        let selection = editor.selection
        let blocks = MarginParagraphs.blocks(text, path: path)
        guard let block = blocks.first(where: { NSLocationInRange(selection.location, $0.range) || NSMaxRange($0.range) == selection.location })
                ?? blocks.first(where: { NSIntersectionRange($0.range, selection).length > 0 }) else { return }
        let quote = selection.length > 0 && NSMaxRange(selection) <= ns.length ? ns.substring(with: selection) : block.text
        guard threads.start(paragraphID: block.id, quote: quote) != nil else { return }
        placeMarginThreads()
        #if os(iOS)
        notePanelTab = .margins
        showNotePanelSheet = true
        #endif
    }

    /// A margin note was clicked (or Reply in the iPhone list): its conversation, Claude's comment
    /// as the first turn, opens beside its paragraph.
    func replyToMarginNote(_ seed: MarginConversation) {
        guard isUsable, openSheet != nil else { return }
        threads.start(paragraphID: seed.paragraphID, quote: seed.paragraph, seedComment: seed.comment,
                      seedKey: MarginNoteHides.key(paragraphID: seed.paragraphID, text: seed.comment))
        placeMarginThreads()
        #if os(iOS)
        // iOS: conversations live in the Claude sheet (a box's Reply opens it there).
        notePanelTab = .margins
        showNotePanelSheet = true
        #endif
    }

    /// iPhone's list: Reply on one of Claude's margin notes opens its conversation there.
    func replyToMarginComment(_ comment: MarginComment) {
        guard let path = openSheet?.path,
              let block = MarginParagraphs.split(editor.text, path: path).first(where: { $0.id == comment.paragraphID }) else { return }
        replyToMarginNote(MarginConversation(paragraphID: block.id, range: block.range, paragraph: block.text, comment: comment.text))
    }

    /// Each conversation on its block as the open note reads now (the editor's ranges, followed
    /// through edits, first): edited blocks keep theirs, deleted ones become Detached.
    func placeMarginThreads(live: Bool = true) {
        guard openSheet != nil else { return }
        threads.anchor(text: editor.text, live: live ? editor.threadRanges : [:])
        pushMarginNotes()
    }

    /// What Claude reads beside the passage: the open note as it is now and, with Library AI on,
    /// related notes' summaries.
    private func threadContext(_ path: String) -> MarginThreadEngine.Context? {
        guard path == openSheet?.path else { return nil }
        let text = NoteImages.promptText(editor.text)
        let related = libraryAI.enabled ? marginContext(for: path).related : []
        return MarginThreadEngine.Context(title: MarkdownText.titleFor(text, filename: (path as NSString).lastPathComponent), note: text, related: related)
    }

    /// Claude's margin notes (`MarginNotesController`, owned by Library AI).
    var margins: MarginNotesController { libraryAI.margins }

    /// The open note's comments changed: placed on the paragraphs they are about, as the text reads now.
    private func marginCommentsChanged(_ path: String) {
        guard path == openSheet?.path else { return }
        showMarginNotes(Self.marginNotes(margins.visibleComments(path), text: editor.text, path: path), for: path)
    }

    /// The × on a margin box (or Hide in the iOS list): that comment is never shown again.
    func hideMarginNote(paragraphID: String, text: String) {
        guard let path = openSheet?.path else { return }
        do { try margins.hide(paragraphID: paragraphID, text: text, path: path) } catch { report(error, title: "Couldn't Hide Margin Note") }
    }

    /// Comments on the open note the owner hid.
    var hiddenMarginNoteCount: Int { openSheet.map { margins.hiddenComments($0.path).count } ?? 0 }

    /// Note Settings › Show Hidden Margin Notes.
    func restoreHiddenMarginNotes() {
        guard let path = openSheet?.path else { return }
        do { try margins.restoreHidden(path: path) } catch { report(error, title: "Couldn't Show Margin Notes") }
    }

    /// One note per comment whose paragraph is still in `text` (an edited paragraph has a new id).
    static func marginNotes(_ comments: [MarginComment], text: String, path: String) -> [MarginNote] {
        guard !comments.isEmpty else { return [] }
        let byParagraph = Dictionary(comments.map { ($0.paragraphID, $0.text) }, uniquingKeysWith: { first, _ in first })
        return MarginParagraphs.split(text, path: path).compactMap { paragraph in
            byParagraph[paragraph.id].map { MarginNote(id: paragraph.id, range: paragraph.range, comment: $0) }
        }
    }

    /// The open note's text was replaced from disk: its notes follow the new text, which is asked about when stale.
    private func marginTextReloaded(path: String, text: String) {
        placeMarginThreads(live: false)
        marginCommentsChanged(path)
        margins.noteSaved(path: path, text: text)
        libraryAI.reading.noteSaved(path: path, text: text)
    }

    /// What a margin request says about the library around `path`: its AI folder, the passage
    /// summaries of up to six related notes (never their text) and the Insights theme names.
    private func marginContext(for path: String) -> MarginNotesController.Context {
        let folders = libraryAI.folders
        let related = RelatedNotes.rank(for: path, in: currentRelatedIndex(), folders: folders, limit: MarginNotesEngine.maxRelated)
        let wanted = Set(related.map(\.path))
        var summaries: [String: String] = [:]
        for chunk in libraryAI.chunks where wanted.contains(chunk.path) && summaries[chunk.path] == nil {
            if let summary = libraryAI.state.summaries[chunk.id]?.summary { summaries[chunk.path] = summary }
        }
        return MarginNotesController.Context(
            folder: folders.first { $0.paths.contains(path) }?.name,
            related: related.compactMap { note in summaries[note.path].map { "\(note.title): \($0)" } },
            themes: libraryAI.insights.state.themes.map(\.name))
    }

    // MARK: Claude's reading (the note panel's Claude tab, Mac)

    /// What Claude's reading of `path` reads: its title and text without transcripts, and the
    /// candidates it may connect to: the related notes the index knows (Library AI on, passages
    /// analyzed; up to 8 with their summaries, the first 5 with the beginning of their text too),
    /// then the notes it links to (`DraftEngine.linkedPaths`, up to 5, with their text).
    func readingContext(path: String, text: String) -> ReadingController.Context {
        let sheets = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let title = sheets[path]?.title ?? MarkdownText.titleFor(text, filename: (path as NSString).lastPathComponent)
        func candidate(_ sheet: SheetMeta, summary: String?, withText: Bool) -> ReadingCandidate {
            let body = NoteImages.promptText(AIMaterial.text(sheet.content))
            return ReadingCandidate(path: sheet.path, title: sheet.title.isEmpty ? (sheet.path as NSString).lastPathComponent : sheet.title,
                                    summary: summary, excerpt: withText ? String(body.prefix(ReadingEngine.excerptCharacters)) : nil,
                                    digest: GranolaLedger.hash(sheet.content))
        }
        var candidates: [ReadingCandidate] = []
        // The project's other notes first, newest first, with the start of their text (quotes must be exact).
        if readingUsesProject, let project = projectFolder(of: path) {
            let siblings = projectNotes(in: project.folder)
                .filter { $0.path != path && $0.contentAvailable && !$0.isTrashed && !isExcludedFromAI($0.path) }
                .sorted { $0.mtime > $1.mtime }
            candidates += siblings.prefix(ReadingEngine.maxProject).map { candidate($0, summary: nil, withText: true) }
        }
        if libraryAI.enabled, !libraryAI.state.summaries.isEmpty {
            let related = RelatedNotes.rank(for: path, in: currentRelatedIndex(), folders: libraryAI.folders, limit: ReadingEngine.maxRelated)
            let wanted = Set(related.map(\.path))
            var summaries: [String: [String]] = [:]
            for chunk in libraryAI.chunks.sorted(by: { $0.location < $1.location }) where wanted.contains(chunk.path) {
                if let summary = libraryAI.state.summaries[chunk.id]?.summary { summaries[chunk.path, default: []].append(summary) }
            }
            let inProject = Set(candidates.map(\.path))
            for (rank, note) in related.enumerated() {
                guard !inProject.contains(note.path), let sheet = sheets[note.path], sheet.contentAvailable, !sheet.isTrashed else { continue }
                let summary = summaries[note.path].map { ChatContext.capped($0, total: ReadingEngine.maxSummary).joined(separator: " ") }
                candidates.append(candidate(sheet, summary: summary, withText: rank < ReadingEngine.maxRelatedWithText))
            }
        }
        let known = Set(candidates.map(\.path))
        let linked = DraftEngine.linkedPaths(in: text, from: path, library: Set(sheets.keys)).compactMap { linkedPath -> SheetMeta? in
            guard !known.contains(linkedPath), !isExcludedFromAI(linkedPath), let sheet = sheets[linkedPath], sheet.contentAvailable,
                  !sheet.isTrashed else { return nil }
            return sheet
        }
        candidates += linked.prefix(ReadingEngine.maxLinked).map { candidate($0, summary: nil, withText: true) }
        return ReadingController.Context(title: title.isEmpty ? "Untitled" : title, text: NoteImages.promptText(AIMaterial.text(text)),
                                         candidates: candidates)
    }

    /// A note's whole saved text without transcripts, images as `[image]`, read through the store
    /// (a reading's quote is checked against it: the text Claude was sent).
    func storedText(_ path: String) -> String? {
        guard let content = try? store?.read(path).content else { return nil }
        return NoteImages.promptText(AIMaterial.text(content))
    }

    /// The Claude tab's field (kept here so a question can be put in it).
    var claudeField = ""
    /// The field should take keyboard focus (the Claude tab clears it once focused).
    var focusClaudeField = false

    /// The Claude tab appeared (true) or went away: the reading is made only while it shows.
    func claudePaneShown(_ shown: Bool) {
        libraryAI.reading.setShown(shown)
    }

    /// View › Claude (⌃⌘A): the note panel on the Claude tab, the field focused.
    var canShowClaude: Bool {
        #if os(macOS)
        isUsable && openSheet != nil && !isFocus && !showsPage && showsProject == nil
        #else
        false
        #endif
    }

    func showClaude() {
        guard canShowClaude else { return }
        openClaudePane(.reading)
        focusClaudeField = true
    }

    /// A question of the reading was clicked: its answer field opens under it (one at a time; a
    /// second click closes it). The answer being written is kept here so dictation can reach it.
    func pickClaudeQuestion(_ question: String) {
        if answeringQuestion == question { answeringQuestion = nil; return }
        answeringQuestion = question
        questionAnswer = ""
    }

    /// The reading's question being answered, and the answer so far.
    var answeringQuestion: String?
    var questionAnswer = ""
    /// Questions answered into the note since its reading was made (shown checked until the next reading).
    private(set) var answeredQuestions: Set<String> = []

    /// The writer's answer can go into the open note: writable, and something was written.
    var canAnswerQuestion: Bool {
        canFormat && answeringQuestion != nil && !questionAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The question (bold) and the writer's answer under it, appended to the open note as one undo
    /// step “Answer Question”. The note is the writer's thinking: the answer is theirs, in their words.
    func answerQuestionIntoNote() {
        guard canAnswerQuestion, let question = answeringQuestion else { return }
        let text = editor.text as NSString
        let block = Self.answeredQuestionBlock(question: question, answer: questionAnswer)
        let insertion = ReadingExchange.insertion(block, in: text, at: text.length)
        editor.replace(NSRange(location: text.length, length: 0), with: insertion.text,
                       selecting: NSRange(location: text.length + insertion.caret, length: 0), undoName: "Answer Question")
        answeredQuestions.insert(question)
        answeringQuestion = nil
        questionAnswer = ""
        flushSave()
    }

    /// `**Question**`, a blank line, the answer. Asterisks in the question are dropped so the bold holds.
    static func answeredQuestionBlock(question: String, answer: String) -> String {
        let q = ClaudeText.displayQuotes(question).replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return "**\(q)**\n\n" + answer.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Another note opened: the answer in progress and the checks belong to the note left.
    func resetQuestionAnswers() {
        answeringQuestion = nil
        questionAnswer = ""
        answeredQuestions = []
    }

    /// The reading also weighs the other notes of the open note's project (on by default; the
    /// pane's “Reading with …” line switches it). Kept per device.
    var readingUsesProject: Bool = UserDefaults.standard.object(forKey: "ecpad.reading.project") as? Bool ?? true {
        didSet {
            guard readingUsesProject != oldValue else { return }
            UserDefaults.standard.set(readingUsesProject, forKey: "ecpad.reading.project")
            libraryAI.reading.settingsChanged()
        }
    }

    /// Asks or tells Claude `text` about the open note; the field empties.
    func askClaude(_ text: String) {
        guard isUsable, let path = openSheet?.path, !libraryAI.exchange.isAnswering,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        flushSave()
        libraryAI.exchange.ask(text, path: path)
        claudeField = ""
    }

    /// Ask Again: the block's question once more.
    func askClaudeAgain() {
        guard isUsable, libraryAI.exchange.path == openSheet?.path else { return }
        flushSave()
        libraryAI.exchange.askAgain()
    }

    /// A margin note was clicked: the Claude tab shows its comment as the answer block, the field
    /// focused; the paragraph and the comment open the exchange.
    func discussMarginNote(_ seed: MarginConversation) {
        #if os(macOS)
        guard isUsable, let path = openSheet?.path else { return }
        libraryAI.exchange.start(path: path, seed: ReadingExchange.Seed(passage: seed.paragraph, comment: seed.comment))
        openClaudePane(.reading)
        focusClaudeField = true
        #endif
    }

    /// The Claude pane's home shows the answer block: the open note's exchange has a question, an
    /// answer (also one brought back after a relaunch, finished or stopped) or one on its way.
    var showsClaudeAnswerBlock: Bool {
        let exchange = libraryAI.exchange
        guard let path = openSheet?.path, exchange.path == path else { return false }
        return exchange.question != nil || exchange.answer != nil || exchange.isAnswering
    }

    /// Add to Note: the open note is the one asked about, writable, and there is a finished answer to a question.
    var canAddClaudeAnswer: Bool {
        let exchange = libraryAI.exchange
        return canFormat && exchange.path == openSheet?.path && exchange.question != nil && exchange.answer != nil && !exchange.isAnswering
    }

    /// Add to Note: the answer at the note's caret (after a selection), with a blank line before
    /// and after as needed, as one undo step “Add from Claude”.
    func addClaudeAnswerToNote() {
        guard canAddClaudeAnswer, let answer = libraryAI.exchange.answer else { return }
        guard snapshotBeforeClaudeEdit() else { return }
        let text = editor.text as NSString
        let location = min(NSMaxRange(editor.selection), text.length)
        let insertion = ReadingExchange.insertion(answer, in: text, at: location)
        editor.replace(NSRange(location: location, length: 0), with: insertion.text,
                       selecting: NSRange(location: location + insertion.caret, length: 0), undoName: "Add from Claude")
        flushSave()
    }

    /// Write It Up (the answer block): the Draft pane opens with the block's question as the brief and starts at once.
    func draftFromClaudeAnswer() {
        guard canDraft, let question = libraryAI.exchange.question else { return }
        openDraftPane()
        guard draftPaneVisible else { return }
        startDraft(brief: question)
    }

    /// A connection was clicked (or an `ecpad://note/` link in an answer): that note opens.
    func openConnection(_ path: String) { openRelated(path) }

    /// Whether `path` is a live note of the library (a connection to a vanished note is not shown).
    func noteExists(_ path: String) -> Bool {
        snapshot.sheets.contains { $0.path == path && !$0.isTrashed }
    }

    /// A note's title for the panel: its sheet's, else its file name.
    func noteTitle(_ path: String) -> String {
        let title = snapshot.sheets.first { $0.path == path }?.title ?? ""
        return title.isEmpty ? ((path as NSString).lastPathComponent as NSString).deletingPathExtension : title
    }

    /// What Claude sees when asked about the note at `path`: its text (the editor's, flushed,
    /// when open) without transcripts, its passage summaries and related notes when the index has
    /// them, the notes it links to with their text, and a margin note's paragraph and comment.
    func claudeContext(path: String, seed: ReadingExchange.Seed?) -> ChatContext {
        let text = openSheet?.path == path ? editor.text : (snapshot.sheets.first { $0.path == path }?.content ?? "")
        let sheets = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let title = sheets[path]?.title ?? MarkdownText.titleFor(text, filename: (path as NSString).lastPathComponent)
        var summaries: [String] = []
        var related: [String] = []
        if libraryAI.enabled, !libraryAI.state.summaries.isEmpty {
            summaries = libraryAI.chunks.filter { $0.path == path }.sorted { $0.location < $1.location }
                .compactMap { libraryAI.state.summaries[$0.id]?.summary }
            related = RelatedNotes.rank(for: path, in: currentRelatedIndex(), folders: libraryAI.folders)
                .map { "\($0.title) (\($0.path)) — \($0.reason)" }
        }
        let linked = DraftEngine.linkedPaths(in: text, from: path, library: Set(sheets.keys)).compactMap { linkedPath -> NoteContext.Linked? in
            guard !isExcludedFromAI(linkedPath), let sheet = sheets[linkedPath], sheet.contentAvailable, !sheet.isTrashed else { return nil }
            return NoteContext.Linked(path: linkedPath, title: noteTitle(linkedPath), text: NoteImages.promptText(AIMaterial.text(sheet.content)))
        }
        let context = NoteContext(title: title.isEmpty ? "Untitled" : title, text: NoteImages.promptText(AIMaterial.text(text)),
                                  seedPassage: seed?.passage, seedComment: seed?.comment,
                                  summaries: summaries, related: related, linked: linked)
        Self.chatLog.info("Claude context: \(context.text.count, privacy: .public) characters, \(summaries.count, privacy: .public) summaries, \(related.count, privacy: .public) related, \(linked.count, privacy: .public) linked, seed=\(seed != nil, privacy: .public).")
        return .note(context)
    }

    // MARK: Conversations (Mac)

    /// Conversations with Claude about the library (`ConversationsController`, owned by Library AI).
    var conversations: ConversationsController { libraryAI.conversations }
    /// The Insights chat's composer should take keyboard focus (the Chat view clears it once focused).
    var focusChatComposer = false

    /// Opens the library conversation for `seed` (the latest when recent, else a new one opened
    /// by the seed's words) on Insights; the composer takes focus.
    @discardableResult
    func openConversation(seed: ConversationSeed) -> Conversation? {
        #if os(macOS)
        guard isUsable else { return nil }
        let conversation = conversations.open(seed: seed)
        openInsights()
        focusChatComposer = true
        return conversation
        #else
        return nil
        #endif
    }

    /// A question from outside the Chat view (⌘K's Ask): the reply in progress
    /// stops, the conversation for `seed` opens and the question is sent.
    private func ask(_ question: String, opening seed: ConversationSeed) {
        conversations.cancelChat()
        guard openConversation(seed: seed) != nil else { return }
        conversations.send(question)
    }

    /// The Insights chat composer's message: into the conversation shown, else a new one.
    func sendChat(_ text: String) {
        guard isUsable else { return }
        if conversations.activeConversation == nil { conversations.startConversation(seed: ConversationSeed()) }
        conversations.send(text)
    }

    /// From Claude's Discuss: a library conversation opened by the item (its kind, title, body and quote).
    func discuss(_ note: ClaudeNote) {
        var opening = "\(note.kind.label): \(note.title)\n\n\(note.body)"
        if let quote = note.quote { opening += "\n\n“\(quote.quote)” (\(quote.title), \(WrittenDate.display(quote.day)))" }
        openConversation(seed: ConversationSeed(opening: opening))
    }

    /// For You Today's Discuss (Mac): a library conversation opened by the pick.
    func discuss(_ pick: DailyPick) {
        var opening = "\(pick.kind.label): \(pick.title)\n\n\(pick.body)"
        if let quote = pick.quote { opening += "\n\n“\(quote.quote)” (\(quote.title), \(WrittenDate.display(quote.day)))" }
        openConversation(seed: ConversationSeed(opening: opening))
    }

    /// For You Today's Start Note: a new note in the Inbox titled by the pick, with why it was
    /// suggested and the passage that prompted it, opened for writing.
    func startNote(from pick: DailyPick) {
        guard isUsable, let store else { return }
        flushSave()
        guard !dirty, !besideDirty else { return }
        do {
            let path = try store.createSheet(in: projectNoteFolder, content: Self.noteContent(for: pick))
            open(path, focus: true)
            Task { await refresh() }
        } catch { report(error, title: "Couldn't Create Note") }
    }

    /// `# <title>`, the pick's reason as a quote block, then the passage that prompted it, then a
    /// blank line for writing.
    static func noteContent(for pick: DailyPick) -> String {
        var text = "# \(pick.title)\n\n> \(pick.body)\n"
        if let quote = pick.quote {
            text += ">\n> From “\(quote.title)”, \(WrittenDate.display(quote.day)): “\(quote.quote)”\n"
        }
        return text + "\n"
    }

    /// What Claude sees in a library conversation besides its messages: the Insights page as
    /// text, and the passages the reading model chooses for the writer's latest message.
    func chatContext(for conversation: Conversation, isCurrent: () -> Bool) async throws -> ChatContext {
        let insights = LibraryContext.insightsText(libraryAI.insights.state, fromClaude: libraryAI.insights.fromClaude)
        let question = conversation.messages.last { $0.role == .user }?.text ?? ""
        var sources: [AIChunk] = []
        if !question.isEmpty, libraryAI.analyzedPassages > 0 {
            guard let request = libraryAI.structuredClient() else { throw LibraryAIError.noKey }
            let started = ContinuousClock.now
            sources = try await LibraryAIEngine(structured: request).selectSources(question: String(question.prefix(12000)), chunks: libraryAI.chunks,
                                                                                   summaries: libraryAI.state.summaries, isCurrent: isCurrent)
            let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
            Self.chatLog.info("Chat context (library): \(sources.count, privacy: .public) passages selected in \(ms, privacy: .public) ms, \(insights.count, privacy: .public) Insights characters.")
        }
        return .library(LibraryContext(insights: insights, sources: sources.map { ($0.path, $0.writtenDay, $0.text) }))
    }
    private static let chatLog = Logger(subsystem: "com.jmc.jcpad", category: "ai-chat")
    /// The Note Settings… sheet for the open note (journal, Granola, date tools).
    var showNoteSettings = false

    func openNoteSettings() {
        guard isUsable, openSheet != nil else { return }
        flushSave()
        showNoteSettings = true
    }
    private(set) var outline: [NoteHeading] = []
    private(set) var noteConnections: NoteConnections?
    private(set) var noteConnectionError: String?
    @ObservationIgnored private var outlineTask: Task<Void, Never>?
    @ObservationIgnored private let connectionURL: (URL) -> URL
    @ObservationIgnored private let loadConnectionRecords: @Sendable (URL) throws -> [NoteConnection]
    @ObservationIgnored private var connectionLoadTask: Task<Void, Never>?
    @ObservationIgnored private var libraryGeneration = 0
    private(set) var isOpeningLibrary = false

    var currentNoteConnection: NoteConnection? {
        openSheet.flatMap { noteConnections?.record(for: $0.path) }
    }

    var granolaImportStyle: GranolaImportStyle { currentNoteConnection?.style ?? .transcript }

    func setGranolaImportStyle(_ style: GranolaImportStyle) {
        #if os(macOS)
        if let connection = currentNoteConnection, connection.style == style { return }
        guard canFormat, isUsable, let path = openSheet?.path, let noteConnections else { return }
        do {
            try noteConnections.setStyle(style, path: path,
                usesTherapyLedger: path == TherapyNotesCollection.path && !noteConnections.records.contains(where: \.usesTherapyLedger),
                legacyFolderID: path == TherapyNotesCollection.path ? granola.therapyFolderID : "")
            noteConnectionError = nil
            connectionNotices[path] = nil
            granola.clearNoteStatus(path: path)
        } catch { noteConnectionError = error.localizedDescription }
        #endif
    }

    /// A one-time line under the folder picker (e.g. the Journal folder defaults), by note path.
    private(set) var connectionNotices: [String: String] = [:]

    func connectCurrentNote(folderID: String) {
        #if os(macOS)
        if let connection = currentNoteConnection, connection.folderID == folderID { return }
        guard canFormat, let path = openSheet?.path, let noteConnections else { return }
        do {
            let usesTherapyLedger = path == TherapyNotesCollection.path && !noteConnections.records.contains(where: \.usesTherapyLedger)
            // A folder named like "Journal" defaults a connection that has never had a
            // style chosen: the note becomes the journal if there is none, and it gets the
            // Journal entry style only when a Claude key is saved (otherwise it stays Transcript).
            let defaultsToJournal = noteConnections.record(for: path)?.importStyle == nil
                && granola.folders.first(where: { $0.id == folderID })?.isJournal == true
            _ = try noteConnections.connect(path: path, folderID: folderID, usesTherapyLedger: usesTherapyLedger)
            connectionNotices[path] = nil
            if defaultsToJournal {
                let canSummarize = libraryAI.requestForNoteSummary() != nil
                if canSummarize { try noteConnections.setStyle(.journal, path: path, usesTherapyLedger: usesTherapyLedger) }
                var notice = canSummarize ? "Journal folder: Journal entry style set for this note."
                    : "Journal folder: add a Claude key in Settings to get journal entries instead of transcripts."
                if !hasJournal, let journalNote {
                    try journalNote.set(path: path)
                    journalStatus = nil
                    if canSummarize { notice = "Journal folder: Journal entry style and ⇧⌘J journal set for this note." }
                }
                connectionNotices[path] = notice
            }
            noteConnectionError = nil
            granola.clearNoteStatus(path: path)
            updateDatingExport()
            if !folderID.isEmpty { syncGranola(onlyNotePath: path) }
        } catch { noteConnectionError = error.localizedDescription }
        #endif
    }

    func disconnectCurrentNote() { connectCurrentNote(folderID: "") }

    /// “Edited by you” follows a note wherever Claude's ledger follows it (and a Claude Code note
    /// to the Trash and back, which no other record follows).
    private func remapClaudeEdits(from: String, to: String, descendants: Bool = false) {
        do { try claudeEdits?.remap(from: from, to: to, descendants: descendants) }
        catch { report(error, title: "Couldn't Update Claude's Notes") }
    }

    private func remapConnection(from: String, to: String, descendants: Bool = false, title: String? = nil,
                                 includingProjects: Bool = true) {
        // Before `project.md` follows, so the new path is never dated as a new item.
        if includingProjects { remapProjectOrder(from: from, to: to, descendants: descendants) }
        if includingProjects { remapProjects(from: from, to: to, descendants: descendants, title: title) }
        projectSuggestions.remap(from: from, to: to, descendants: descendants)
        remapAutoFileNotices(from: from, to: to, descendants: descendants)
        libraryAI.projectKinds.remap(from: from, to: to, descendants: descendants)
        libraryAI.projectTags.remap(from: from, to: to, descendants: descendants)
        datingExport.remap(from: from, to: to, descendants: descendants)
        remapDraft(from: from, to: to, descendants: descendants)
        // The Claude pane's work follows a note (its answers, its analysis) or a project (the box's answers).
        if !descendants {
            libraryAI.exchange.noteMoved(from: from, to: to)
            libraryAI.noteAnalysis.noteMoved(from: from, to: to)
            libraryAI.noteSynthesis.noteMoved(from: from, to: to)
            libraryAI.noteDebate.noteMoved(from: from, to: to)
        }
        libraryAI.projectExchange.noteMoved(from: from, to: to)
        threads.remap(from: from, to: to, descendants: descendants)
        do { try notePins?.remap(from: from, to: to, descendants: descendants) }
        catch { notePins = nil; report(error, title: "Couldn't Update Pins") }
        do { try journalNote?.remap(from: from, to: to, descendants: descendants) }
        catch { journalNote = nil; report(error, title: "Couldn't Update Journal") }
        // Kept on failure: dropping the ledger would hand Claude's notes to the index as the owner's.
        do { try claudeNotes?.remap(from: from, to: to, descendants: descendants) }
        catch { report(error, title: "Couldn't Update Claude's Notes") }
        remapClaudeEdits(from: from, to: to, descendants: descendants)
        try? voiceNotes?.remap(from: from, to: to, descendants: descendants)
        highlights.remap(from: from, to: to, descendants: descendants)
        remapHandwriting(from: from, to: to, descendants: descendants)
        remapDebate(from: from, to: to, descendants: descendants)
        markup.remap(from: from, to: to, descendants: descendants)
        books.remap(from: from, to: to, descendants: descendants)
        remapHighlightNotes(from: from, to: to, descendants: descendants)
        if let url = noteSplitSuggestionURL {
            try? noteSplitSuggestionState.remap(from: from, to: to, descendants: descendants, savingTo: url)
        }
        do { try noteConnections?.remap(from: from, to: to, descendants: descendants) }
        catch {
            // Do not keep syncing stale paths after a metadata persistence failure.
            noteConnections = nil
            noteConnectionError = "Connection settings could not follow this move: \(error.localizedDescription)"
        }
        do { try notionSent.remap(from: from, to: to, descendants: descendants) }
        catch { report(error, title: "Couldn't Update Notion History") }
        do { try NoteHistoryQueue.shared.sync { try noteHistory?.remap(from: from, to: to, descendants: descendants) } }
        catch { report(error, title: "Couldn't Update Note History") }
        if let root = store?.root {
            // Shared by every device: a moved meeting note is adopted where it is, not made again.
            try? SharedMeetingIndex.update(for: root) { $0.remap(from: from, to: to, descendants: descendants) }
            // The same for Read Later articles: a moved or trashed article is never imported again.
            remapReadLater(from: from, to: to, descendants: descendants, in: root)
        }
    }

    private func suspendConnection(path: String, descendants: Bool = false) {
        do { try noteConnections?.suspend(path: path, descendants: descendants) }
        catch { noteConnections = nil; noteConnectionError = error.localizedDescription }
    }

    /// The Contents outline's collapse choices (key → collapsed) per note path, for this session
    /// only: never written to the file or to disk (`OutlineTree`).
    private(set) var outlineOverrides: [String: [String: Bool]] = [:]

    /// The open note's visible Contents rows: every section expanded until the writer folds one.
    var outlineRows: [OutlineTree.Row] {
        let entries = NoteOutline.panelEntries(for: outline)
        let overrides = openSheet.flatMap { outlineOverrides[$0.path] } ?? [:]
        return OutlineTree.rows(entries, collapsed: OutlineTree.collapsed(overrides: overrides))
    }

    /// Collapses or expands one Contents row, or with `siblings` (Option-click) every row beside it.
    func setOutline(_ key: String, collapsed: Bool, siblings: Bool = false) {
        guard let path = openSheet?.path else { return }
        let keys = siblings ? OutlineTree.siblings(of: key, in: NoteOutline.panelEntries(for: outline)) : [key]
        for key in keys { outlineOverrides[path, default: [:]][key] = collapsed }
    }

    private func updateOutlineSoon() {
        outlineTask?.cancel()
        outlineTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            await self.findOutline()
        }
    }

    /// The open note's headings, found off the main thread from a copy of its text; published only
    /// if the text is still the one read and the headings changed (2026-11-14).
    private func findOutline() async {
        let text = editor.text
        let edits = editor.storage.characterEditCount
        let headings = await Task.detached(priority: .userInitiated) { NoteOutline.headings(in: text) }.value
        guard !Task.isCancelled, editor.storage.characterEditCount == edits, headings != outline else { return }
        outline = headings
    }

    private func updateOutline() {
        outlineTask?.cancel()
        outline = NoteOutline.headings(in: editor.text)
    }

    func navigate(to heading: NoteHeading) {
        guard isUsable else { return }
        let old = outline
        let position = old.firstIndex(of: heading) ?? 0
        let occurrence = old.prefix(position).filter { $0.title == heading.title && $0.level == heading.level }.count
        updateOutline()
        let matches = outline.filter { $0.title == heading.title && $0.level == heading.level }
        guard matches.indices.contains(occurrence) else { return }
        editor.releaseTypewriter()
        editor.selection = NSRange(location: matches[occurrence].location, length: 0)
        editor.focus()
    }

    // MARK: Lock
    /// Touch ID / Face ID lock. While locked no note content, title or list is rendered.
    let lock: AppLock

    /// Commands that show or change notes are available only with a library and unlocked.
    var isUsable: Bool { hasLibrary && !isOpeningLibrary && !lock.isLocked }

    /// The Mac keeps its background jobs (Granola and therapy sync, the Personal OS export and
    /// activities, Library AI and Insights, journal titles) running and on schedule while the App
    /// Lock is engaged: the lock hides the window, it does not stop sync. iOS runs them only unlocked.
    static let backgroundWorkIgnoresLock: Bool = {
        #if os(macOS)
        true
        #else
        false
        #endif
    }()

    /// Background jobs may run now (each still needs its library, settings and credentials).
    var backgroundWorkAllowed: Bool { !isOpeningLibrary && (Self.backgroundWorkIgnoresLock || !lock.isLocked) }

    /// App left the foreground: save now, start the away clock.
    func appWentAway() {
        flushSave()
        if live.isOpen, live.pauseReason == nil { live.pause(.inactive) }
        lock.wentAway()
        isInForeground = false
        #if os(iOS)
        // iOS's audio background mode keeps capture alive; live speech catches up from the file.
        voice.applicationDidEnterBackground()
        #endif
    }

    /// Whether the iPhone's scene reached the background since it was last active (true until the
    /// first activation).
    @ObservationIgnored private var sceneWasInBackground = true

    /// The scene is active again (iPhone; the Mac rescans once per app activation). Only the
    /// first activation and a return from the background rescan: Control Center, Notification
    /// Center and the Face ID prompt leave the scene inactive for a moment, nothing on disk moved
    /// for them, and the watcher and iCloud updates cover what changes meanwhile.
    func sceneBecameActive() {
        appCameBack()
        homeAfterAwayIfDue()
        guard sceneWasInBackground else { return }
        sceneWasInBackground = false
        Task { await refresh() }
    }

    /// The scene reached the background (iPhone).
    func sceneEnteredBackground() {
        sceneWasInBackground = true
        backgroundedAt = clock()
        appWentAway()
        // A labelling job carries on only under the system's continued-processing task.
        if autoLabelKeepAlive?.isRunning != true { interruptAutoLabel() }
    }

    /// When the scene last reached the background (`homeAfterAwayIfDue`); nil once back.
    @ObservationIgnored var backgroundedAt: Date?
    /// Back after a long absence while locked: Home is shown once the lock opens.
    @ObservationIgnored var homeAfterAwayPending = false
    /// The time now (tests move it instead of sleeping).
    @ObservationIgnored var clock: () -> Date = { Date() }
    /// Coming back after a long absence shows Home: the iPhone (the Duo folded or unfolded), not
    /// the iPad or the Mac. Tests on the Mac set it to drive the model as an iPhone.
    @ObservationIgnored var returnsHomeAfterAway: Bool = {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }()

    /// App is back: re-lock after a long absence (closing any sheets that show content and
    /// stopping what the writer started); background jobs carry on (`backgroundWorkAllowed`).
    func appCameBack() {
        // A key changed on another device meanwhile is read afresh.
        KeychainItem.forgetCachedValues()
        if lock.cameBack() {
            granola.cancelMeetingWork()
            flushSave()
            if live.isOpen { live.pause(.locked) }
            showGlobalSearch = false
            showGranolaPicker = false
            showNotePicker = false
            showsProject = nil
            showNoteSettings = false
            showsDraftPane = false
            closeVoiceMemoForLock()
            transcriptSummary.cancel(clearStatus: true)
            personalOSCapture.cancel(clearStatus: true)
            libraryAI.cancelNoteAsk()
            #if os(macOS)
            dismissSelectionPopover()
            #endif
            enhance.reset()
            enhanceTarget = nil
            updateLibraryAI()
            updateDatingExport()
            prompt = nil
        } else if live.pauseReason == .inactive {
            live.resume()
        }
        isInForeground = true
        #if os(iOS)
        voice.applicationWillEnterForeground()
        #endif
        syncGranolaUnlessRecent()
        syncReadLaterUnlessRecent()
        syncCaptureInboxUnlessRecent()
        startPendingVoiceShortcut()
        retryAutoLabelJobs()
        // A new day while the app stayed open: today's Insights picks (Mac; once a day).
        libraryAI.insights.runIfDue()
        #if os(macOS)
        runJournalMaintenanceIfNeeded()
        #endif
    }

    #if os(macOS)
    /// Settings › Writing › Open at Login; the app applies its first-run default at launch.
    @ObservationIgnored var loginItem: LoginItem
    #endif

    // MARK: Granola (Mac syncs; iOS just sees the files)
    let granola: GranolaController
    let projectGranolaFolders = ProjectGranolaFolderSync()
    var showProjectGranolaFolderPicker = false
    var projectGranolaFolderPickerTarget: String?
    var showGranolaPicker = false
    /// Where the Granola picker's meeting goes: a link at the caret (Format › Insert Granola
    /// Meeting…) or a project's material (the project page's Add › Granola Meeting…).
    enum GranolaPickerTarget: Equatable { case caret, project(String) }
    var granolaPickerTarget = GranolaPickerTarget.caret
    var showSettings = false  // iOS sheet; the Mac uses the Settings scene
    /// The note being dragged (from a list, a project or search), so targets can say what a drop
    /// would do before it lands.
    var draggedNote: NoteDragItem?
    var draggedNotePath: String? { draggedNote?.path }

    func backfillCurrentNote() {
        guard canFormat, isUsable, let connection = currentNoteConnection, !connection.folderID.isEmpty else { return }
        flushSave()
        syncGranola(onlyNotePath: connection.path)
    }

    /// Menu-free entry for Granola transcripts the API cannot list: pasted text
    /// goes into the connected note in date order, in the note's import style.
    var showTranscriptImport = false

    func importTranscriptIntoCurrentNote(title: String, date: Date, sourceURL: String?, transcript: String) {
        #if os(macOS)
        guard canFormat, isUsable, let connection = currentNoteConnection, !connection.folderID.isEmpty,
              let store, let capturedConnections = noteConnections else { return }
        flushSave()
        let hooks = granolaHooks(store: store, connections: capturedConnections)
        let journal = isJournalPath(connection.path) ? connection.path : journalPath
        Task {
            await granola.importTranscript(into: store, connections: capturedConnections, path: connection.path,
                title: title, date: date, sourceURL: sourceURL, transcript: transcript, journalPath: journal,
                dailyJournalPath: { date in
                    guard hooks.canUseLibrary() else { throw CancellationError() }
                    return try self.ensureDailyJournalPath(for: date)
                },
                summaryRequest: hooks.summaryRequest, canUseLibrary: hooks.canUseLibrary,
                canAppendNote: hooks.canAppendNote, expectedNoteContent: hooks.expectedNoteContent,
                didWriteContent: hooks.didWriteContent,
                didWrite: hooks.didWrite)
        }
        #endif
    }

    /// One-time reorder of the connected note's date sections (text inside is unchanged).
    func reorderCurrentNote(newestFirst: Bool) {
        #if os(macOS)
        guard canFormat, isUsable, !isCurrentNoteJournal, let connection = currentNoteConnection,
              !connection.folderID.isEmpty,
              let store, let capturedConnections = noteConnections else { return }
        flushSave()
        let hooks = granolaHooks(store: store, connections: capturedConnections)
        Task {
            await granola.reorderNote(into: store, connections: capturedConnections, path: connection.path,
                newestFirst: newestFirst, journalPath: journalPath, canUseLibrary: hooks.canUseLibrary, canAppendNote: hooks.canAppendNote,
                expectedNoteContent: hooks.expectedNoteContent, didWriteContent: hooks.didWriteContent, didWrite: hooks.didWrite)
        }
        #endif
    }

    /// Coming back to the app syncs Granola unless a sync finished in the last few minutes: each
    /// ⌘-Tab listed every connected folder over the network. The timer keeps the cadence.
    private func syncGranolaUnlessRecent(now: Date = Date()) {
        if let last = granola.lastFinishedSync, now.timeIntervalSince(last) < AppSettings.granolaReturnSyncQuiet { return }
        syncGranola()
    }

    func syncGranola(onlyNotePath: String? = nil) {
        #if os(macOS)
        guard backgroundWorkAllowed, let store else { return }
        let capturedConnections = noteConnections
        let hooks = granolaHooks(store: store, connections: capturedConnections)
        let canAppendTherapy: () -> Bool = { [weak self] in self?.openSheet?.path != TherapyNotesCollection.path }
        let applyInEditor: (String, String, [(range: NSRange, replacement: String)]) -> Bool? = { [weak self] path, current, edits in
            self?.applyTranscripts(path: path, current: current, edits: edits)
        }
        let journal = journalPath
        let dailyPaths = (journalNote?.dailyPaths ?? []).union(journalNote?.legacyPaths ?? [])
        Task {
            await granola.sync(into: store, canUseLibrary: hooks.canUseLibrary, canAppendTherapy: canAppendTherapy,
                               connections: capturedConnections, onlyNotePath: onlyNotePath, journalPath: journal, dailyJournalPaths: dailyPaths,
                               dailyJournalPath: { date in
                                   guard hooks.canUseLibrary() else { throw CancellationError() }
                                   return try self.ensureDailyJournalPath(for: date)
                               },
                               summaryRequest: hooks.summaryRequest,
                               canAppendNote: hooks.canAppendNote, expectedNoteContent: hooks.expectedNoteContent,
                               applyInEditor: applyInEditor,
                               libraryPaths: {
                                   // The last scan of this library, to agree with the disk before a
                                   // connection whose note left its path is followed or paused.
                                   guard self.store?.root == store.root else { return ([], []) }
                                   return (Set(self.snapshot.sheets.map(\.path)), Set(self.snapshot.trash.map(\.path)))
                               },
                               didWriteContent: hooks.didWriteContent,
                               didWrite: hooks.didWrite)
            if onlyNotePath == nil {
                syncProjectGranolaFolders()
                await importPendingMeetings()
            }
        }
        #else
        // iPhone and iPad never sync folders or connected notes (the Mac writes those), but they
        // bring in project meetings themselves with the synced key.
        guard onlyNotePath == nil else { return }
        Task {
            syncProjectGranolaFolders()
            await importPendingMeetings()
        }
        #endif
    }

    /// The transcript backfill's edits for the open note: one quiet undo step, saved right after. Nil (the file is written and
    /// the editor reloads) when the note is not open or the app is locked; false when the editor's
    /// text is not what is on disk.
    private func applyTranscripts(path: String, current: String, edits: [(range: NSRange, replacement: String)]) -> Bool? {
        guard openSheet?.path == path, !lock.isLocked else { return nil }
        let undoName = "Add Full Transcripts"
        guard editor.text == current, editor.isEditable, editor.replaceQuietly(edits, undoName: undoName) else { return false }
        // Not inside the coordinated write that is asking: right after it.
        Task { @MainActor [weak self] in self?.flushSave() }
        return true
    }

    #if os(macOS)
    /// From launch, locked or not: Granola syncs now and every `AppSettings.granolaSyncInterval`.
    func startBackgroundSync() {
        syncGranola()
        granola.startTimer { [weak self] in self?.syncGranola() }
        readLater.startTimer { [weak self] in self?.syncReadLater() }
        captureInbox.startTimer { [weak self] in self?.syncCaptureInbox() }
    }

    #endif

    /// The editor-side guards every Granola write shares: same library and
    /// connections, the open note saved and idle, and own-write bookkeeping.
    private func granolaHooks(store: LibraryStore, connections capturedConnections: NoteConnections?) -> (
        canUseLibrary: () -> Bool, summaryRequest: () -> AIRequest?, canAppendNote: (String) -> Bool,
        expectedNoteContent: (String) -> String?, didWriteContent: (String, String) -> Void, didWrite: ([URL]) -> Void) {
        // The notes the library had when this work began: what it writes to one of them is the
        // app's change, never asked about; a note it makes is (`suggestArrivals`).
        let known = Set(snapshot.sheets.map(\.path))
        return (canUseLibrary: { [weak self] in
            guard let self else { return false }
            return self.backgroundWorkAllowed && self.libraryURL?.standardizedFileURL == store.root && self.noteConnections === capturedConnections
        }, summaryRequest: { [weak self] in
            self?.libraryAI.requestForNoteSummary()
        }, canAppendNote: { [weak self] path in
            guard let self, self.noteConnections === capturedConnections else { return false }
            return self.openSheet?.path != path || (!self.dirty && self.saveState == .saved && !self.transcriptSummary.isWorking)
        }, expectedNoteContent: { [weak self] path in
            guard let self, self.openSheet?.path == path else { return nil }
            return self.lastSynced.text
        }, didWriteContent: { [weak self] path, content in
            guard let self, self.store?.root == store.root, self.noteConnections === capturedConnections,
                  let meta = store.metadata(path, content: content), self.snapshot.upsert(meta, replacing: path) else { return }
            // The writer already holds these bytes. Publish them before didWrite reconciles the
            // editor, and discard any scan that started before this write rather than restoring it.
            self.refreshGeneration += 1
            self.libraryContentRevision &+= 1
        }, didWrite: { [weak self] urls in
            guard let self, self.libraryURL?.standardizedFileURL == store.root else { return }
            for url in urls { self.ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url)) }
            self.suggestArrivals(urls, store: store, known: known)
            // Each append reports synchronously, before any further network await.
            self.reconcileOpenSheet()
            self.scheduleRefresh()  // show the new / updated meetings
        })
    }

    // MARK: Voice memo (File › Record Voice Memo…, ⌃⌘R; the title-row mic on the Mac; the iPhone's floating mic, drawer mic and Shortcuts)
    /// Record (the words appear live, transcribed on this device), then the words go where the
    /// sheet says: the journal as today's entry (Claude's), the end of a note, or a new note of the owner's.
    @ObservationIgnored private(set) var voice: VoiceMemoController!
    var showVoiceMemo = false
    /// The relock closed the recording screen over a memo still recording or being written: it
    /// comes back with the unlock (`reopenVoiceMemoAfterUnlock`).
    @ObservationIgnored private(set) var voiceMemoReturnsAtUnlock = false
    /// The note the last memo went into (the sheet's Open), nil before one.
    private(set) var lastVoiceMemoPath: String?
    /// A Shortcut asked to record (`RecordVoiceMemoIntent`); it starts once the app is unlocked and in front.
    private(set) var voiceShortcutPending = false
    /// The app is in front (`appCameBack` / `appWentAway`).
    private(set) var isInForeground = true

    /// Unlocked with a library (Claude is checked when the memo is written).
    var canRecordVoiceMemo: Bool { isUsable }

    /// The sheet, its destination `destination` or defaulted by context (a finished memo is cleared first).
    func openVoiceMemo(to destination: VoiceDestination? = nil) {
        guard prepareVoiceMemo(to: destination) else { return }
        showVoiceMemo = true
    }

    /// The Mac records from its sheet (Record is the next click); the iPhone and iPad's screen opens recording.
    nonisolated static var projectVoiceMemoStartsAtOnce: Bool {
        #if os(macOS)
        false
        #else
        true
        #endif
    }

    /// The project's “+” › Record Voice Memo: the words become a new note of the owner's that
    /// `folder` lists, whatever is open or selected behind the project page.
    func recordProjectVoiceMemo(_ folder: String) {
        guard project(folder) != nil else { return }
        if Self.projectVoiceMemoStartsAtOnce { recordVoiceMemo(to: .project(folder)) } else { openVoiceMemo(to: .project(folder)) }
    }

    /// One tap, recording (the iPhone's floating mic and drawer mic, a Shortcut): the recording
    /// screen, already recording into `destination` (nil: the default by context). A memo still
    /// recording or being written is shown instead.
    func recordVoiceMemo(to destination: VoiceDestination? = nil) {
        guard prepareVoiceMemo(to: destination) else { return }
        showVoiceMemo = true
        guard voice.stage == .idle else { return }
        Task { await voice.start() }
    }

    /// Configures a fresh recording without choosing its presentation (cover everywhere else;
    /// Home's zooming navigation destination). A busy memo keeps its existing destination.
    private func prepareVoiceMemo(to destination: VoiceDestination?) -> Bool {
        guard isUsable else { return false }
        if !voice.isBusy && voice.stage != .recording {
            voice.reset()
            voice.destination = destination ?? defaultVoiceDestination
            voice.format = suggestedVoiceFormat(for: voice.destination)
        }
        return true
    }

    /// The Format menu's choice for a recording into `destination`: Therapy Notes for a project the
    /// app considers therapy (`isTherapyProject`), without changing what is remembered; else the
    /// format this device last picked.
    func suggestedVoiceFormat(for destination: VoiceDestination) -> VoiceFormat {
        if case .project(let folder) = destination, let project = project(folder), isTherapyProject(project) { return .therapy }
        return voice.rememberedFormat
    }

    /// The destination menus: where the words go; the format follows a therapy project until one
    /// is picked for this recording.
    func chooseVoiceDestination(_ destination: VoiceDestination) {
        voice.destination = destination
        if !voice.formatChosen { voice.format = suggestedVoiceFormat(for: destination) }
    }

    /// The relock: the recording screen shows the words, so it never stays over the lock screen;
    /// a recording keeps running behind the lock and its screen returns with the unlock
    /// (2026-11-28, Eddie: “EC pad recorder is not working when I lock my phone”: back after
    /// 5 minutes away, the screen had closed with nothing saying the recording went on).
    private func closeVoiceMemoForLock() {
        guard showVoiceMemo else { return }
        showVoiceMemo = false
        guard voice.isRecording || voice.isBusy else { return }
        voiceMemoReturnsAtUnlock = true
        VoiceMemoController.log.notice("Voice: the app locked during a memo; its screen returns at the unlock.")
    }

    /// The unlock after `closeVoiceMemoForLock`: the memo's screen again, recording, writing or
    /// showing where the words went.
    func reopenVoiceMemoAfterUnlock() {
        guard voiceMemoReturnsAtUnlock, !lock.isLocked else { return }
        voiceMemoReturnsAtUnlock = false
        guard voice.stage != .idle else { return }
        showVoiceMemo = true
    }

    /// Closes either presentation of the phone recorder.
    func dismissVoiceMemo() {
        showVoiceMemo = false
        if phonePath.last == .recording { phonePath.removeLast() }
    }

    /// Shortcuts, Spotlight, the Action Button: the journal when designated, else a new note (at the root).
    var shortcutVoiceDestination: VoiceDestination { hasJournal ? .journal : .newNote(GroupID.inbox) }

    /// `RecordVoiceMemoIntent`: recording starts now, or once the app is unlocked and in front
    /// (never behind the lock screen, never unseen in the background).
    func recordVoiceMemoFromShortcut() {
        voiceShortcutPending = true
        startPendingVoiceShortcut()
    }

    /// Starts a waiting Shortcut's recording when it may.
    func startPendingVoiceShortcut() {
        guard voiceShortcutPending, isUsable, isInForeground else { return }
        voiceShortcutPending = false
        VoiceMemoController.log.notice("Voice: started from a Shortcut.")
        recordVoiceMemo(to: shortcutVoiceDestination)
    }

    /// Where the iPhone's floating mic sits now (`FloatingMic.placement`).
    func floatingMicPlacement(keyboardUp: Bool, drawerVisible: Bool, noteAtRestAtEnd: Bool = true) -> FloatingMic.Placement? {
        FloatingMic.placement(usable: isUsable, noteOpen: openSheet != nil, noteAtRestAtEnd: noteAtRestAtEnd,
                              keyboardUp: keyboardUp, drawerVisible: drawerVisible,
                              covered: showVoiceMemo || showsPage || isFocus || isMarkingUp)
    }

    /// The sheet's default destination (`VoiceDestination.defaultFor`).
    var defaultVoiceDestination: VoiceDestination {
        if let project = showsProject ?? (openSheet == nil ? newNoteProject : nil) { return .project(project) }
        if let sheet = openSheet, !sheet.isTrashed { return isJournalPath(sheet.path) ? .journal : .note(sheet.path) }
        return hasJournal ? .journal : .newNote(GroupID.inbox)
    }

    /// The sheet's menu: the journal (when designated), the open note, every project, a new note.
    var voiceDestinations: [(destination: VoiceDestination, label: String)] {
        var out: [(VoiceDestination, String)] = []
        if hasJournal { out.append((.journal, "Journal, as today's entry")) }
        if let path = openSheet?.path, !(openSheet?.isTrashed ?? true), !isJournalPath(path) {
            out.append((.note(path), "This note “\(noteTitle(path))”"))
        }
        if case .note(let path) = voice.destination, !out.contains(where: { $0.0 == .note(path) }) {
            out.append((.note(path), "“\(noteTitle(path))”"))
        }
        out += projects.map { (.project($0.folder), "New note in “\($0.name)”") }
        out.append((.newNote(GroupID.inbox), "New note"))
        return out
    }

    /// A destination's short name (“Save to: Journal”, “Saving to New Note…”).
    func voiceDestinationName(_ destination: VoiceDestination) -> String {
        switch destination {
        case .journal: "Journal"
        case .note(let path): noteTitle(path)
        case .project(let folder): project(folder)?.name ?? (folder as NSString).lastPathComponent
        case .newNote(let folder): GroupID.isNoFolder(folder) ? "New Note" : (folder as NSString).lastPathComponent
        }
    }

    /// Writes a memo's words to `destination` as `format` (the recording's Format menu; Tidied Words
    /// when not given; a memo under `VoiceFormat.minimumWords` words is always Tidied Words, and a
    /// preset that fails falls back to Tidied Words, then the raw words: `formattedNewVoiceMemo`);
    /// returns the sheet's line. The journal ignores `format`: it writes a journal entry.
    /// `recording`: the kept recording, for Label New Recordings Automatically: once the memo is
    /// written (and never before, so writing it never waits on the voice passes) it is queued
    /// (`queueAutoLabel`) with the format it was actually written in.
    func writeVoiceMemo(transcript: String, date: Date, destination: VoiceDestination, format: VoiceFormat = .tidied,
                        recording: URL? = nil) async throws -> String {
        switch destination {
        case .journal:
            let line = try await importVoiceMemo(transcript: transcript, date: date)
            lastVoiceMemoPath = journalNote?.isDaily == true ? journalNote?.dailyPath(for: GranolaSync.day(date, .current)) : journalPath
            if let recording, let path = lastJournalImportPath, line != "Already in your journal." {
                queueAutoLabel(path: path, recording: recording, format: .journal, heading: GranolaController.voiceMemoTitle(date))
            }
            return line
        case .note(let path):
            guard snapshot.contains(path) else { throw LibraryError.notFound("Note") }
            // Under `### Voice memo · time`: no title to ask for.
            let formatted = await formattedNewVoiceMemo(transcript, format: format, wantsTitle: false)
            try appendVoiceMemo(to: path, heading: GranolaController.voiceMemoTitle(date),
                                body: VoiceNoteEngine.body(words: formatted.text, transcript: transcript))
            lastVoiceMemoPath = path
            if let recording { queueAutoLabel(path: path, recording: recording, format: formatted.format, heading: GranolaController.voiceMemoTitle(date)) }
            return "Added to “\(noteTitle(path))”."
        case .project(let folder), .newNote(let folder):
            guard let store, isUsable else { throw CancellationError() }
            let formatted = await formattedNewVoiceMemo(transcript, format: format, wantsTitle: true)
            let title = formatted.title ?? VoiceNoteEngine.fallbackTitle(date)
            let content = VoiceNoteEngine.note(title: title, body: VoiceNoteEngine.body(words: formatted.text, transcript: transcript))
            // A project's memo is a note in the Inbox that the project lists.
            let project = destination == .project(folder) ? self.project(folder) : nil
            let path = try store.createSheet(in: project == nil ? folder : projectNoteFolder, content: content)
            // The owner's note (never marked as Claude's); the ledger lets the project show it as a voice note.
            do { try voiceNotes?.set(path, written: true) } catch { VoiceMemoController.log.error("Voice: the voice-notes ledger could not be saved.") }
            lastVoiceMemoPath = path
            // A project's memo is its own Thinking item.
            if let project { listInProject(project.folder, path: path, title: title, section: .thinking) } else { suggestProjects(path: path, text: content) }
            await refresh()
            if let recording { queueAutoLabel(path: path, recording: recording, format: formatted.format) }
            if let project { return "Saved as “\(title)” in \(project.name)." }
            guard !GroupID.isNoFolder(folder) else { return "Saved as “\(title)”." }
            return "Saved as “\(title)” in \((folder as NSString).lastPathComponent)."
        }
    }

    /// The words lightly cleaned and a title, on the reading model; the raw words (no title) without
    /// a key or when no reply can be trusted. A long memo is cleaned in parts (`VoiceNoteEngine.parts`,
    /// at most `maxConcurrentParts` requests at once), joined in order by a blank line; a part whose
    /// reply fails or cannot be trusted keeps its raw words; the title is the earliest part's.
    /// `cleaned` of `parts` were cleaned (0: the raw words).
    func cleanedVoiceMemo(_ transcript: String) async -> (title: String?, text: String, cleaned: Int, parts: Int) {
        let raw = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = VoiceNoteEngine.parts(raw)
        guard !parts.isEmpty, let send = libraryAI.structuredClient(role: .reading) else {
            VoiceMemoController.log.notice("Voice: kept the raw words.")
            return (nil, raw, 0, parts.count)
        }
        let cleaned = await withTaskGroup(of: (Int, (title: String?, text: String)?).self) { group in
            var next = 0
            func launch() {
                guard next < parts.count else { return }
                let index = next
                next += 1
                group.addTask { @MainActor in (index, await Self.cleanedVoicePart(parts[index], index: index, of: parts.count, send: send)) }
            }
            for _ in 0..<VoiceNoteEngine.maxConcurrentParts { launch() }
            var replies = [(title: String?, text: String)?](repeating: nil, count: parts.count)
            for await (index, reply) in group {
                replies[index] = reply
                launch()
            }
            return replies
        }
        let count = cleaned.compactMap { $0 }.count
        guard count > 0 else {
            VoiceMemoController.log.notice("Voice: kept the raw words.")
            return (nil, raw, 0, parts.count)
        }
        VoiceMemoController.log.notice("Voice: cleaned \(count, privacy: .public) of \(parts.count, privacy: .public) parts.")
        let text = zip(parts, cleaned).map { part, reply in reply?.text ?? part }.joined(separator: "\n\n")
        return (cleaned.lazy.compactMap { $0?.title }.first, text, count, parts.count)
    }

    /// One part of a memo cleaned, or nil (its failure logged by kind and code, never its words).
    private static func cleanedVoicePart(_ part: String, index: Int, of count: Int,
                                         send: AIStructuredRequest) async -> (title: String?, text: String)? {
        do {
            let reply = try await send(VoiceNoteEngine.system, VoiceNoteEngine.input(part, part: index + 1, of: count), VoiceNoteEngine.schema)
            if let cleaned = VoiceNoteEngine.parse(reply, transcript: part) { return cleaned }
            VoiceMemoController.log.error("Voice: part \(index + 1, privacy: .public) of \(count, privacy: .public) not trusted: the reply strayed from the words or was not valid.")
        } catch {
            VoiceMemoController.log.error("Voice: part \(index + 1, privacy: .public) of \(count, privacy: .public) failed: \(voiceFailureKind(error), privacy: .public), code \((error as NSError).code, privacy: .public).")
        }
        return nil
    }

    /// `### heading` and `body` at the end of the note at `path`: one “Voice Memo” undo step when
    /// it is open in the editor, else one coordinated write (own-write recorded).
    private func appendVoiceMemo(to path: String, heading: String, body: String) throws {
        if openSheet?.path == path, canFormat {
            let text = editor.text
            let appendix = VoiceNoteEngine.appendix(to: text, heading: heading, body: body)
            let end = (text as NSString).length
            editor.replace(NSRange(location: end, length: 0), with: appendix,
                           selecting: NSRange(location: end + (appendix as NSString).length, length: 0), undoName: "Voice Memo")
            flushSave()
            return
        }
        guard let store, isUsable else { throw CancellationError() }
        guard let url = try store.updateFile(path, transform: { text in
            guard let text else { return nil }
            return text + VoiceNoteEngine.appendix(to: text, heading: heading, body: body)
        }) else { throw LibraryError.notFound("Note") }
        ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
        reconcileOpenSheet()
        scheduleRefresh()
    }

    /// The memo's transcript into the journal, through the Granola import path (`.journal` style).
    func importVoiceMemo(transcript: String, date: Date) async throws -> String {
        guard let store else { throw VoiceMemoError.noJournal }
        let journal = try ensureDailyJournalPath(for: date)
        lastJournalImportPath = journal
        flushSave()
        let hooks = granolaHooks(store: store, connections: noteConnections)
        let line = try await granola.importVoiceMemo(into: store, journalPath: journal, date: date, transcript: transcript,
            summaryRequest: hooks.summaryRequest, canUseLibrary: hooks.canUseLibrary, canAppendNote: hooks.canAppendNote,
            expectedNoteContent: hooks.expectedNoteContent, didWriteContent: hooks.didWriteContent, didWrite: hooks.didWrite)
        // His own words, dictated: asked about like his typing (an existing day included).
        if let text = try? store.readIfPresent(journal) { suggestProjects(path: journal, text: text) }
        reconcileOpenSheet()
        scheduleRefresh()
        return line
    }

    /// Returns today's daily note, creating one ordinary Markdown file in the configured folder
    /// when needed. The shared setting records the exact path chosen by normal slug collision rules.
    private func ensureDailyJournalPath(for date: Date) throws -> String {
        guard let store, let journalNote, hasJournal else { throw VoiceMemoError.noJournal }
        let known = journalNote.dailyPaths
        let path = try journalNote.ensureDailyPath(for: date, store: store)
        if let url = store.fileURL(path) { ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url)) }
        var title = ""
        if let content = try store.readIfPresent(path), let meta = store.metadata(path, content: content) {
            _ = snapshot.upsert(meta, replacing: path)
            title = meta.title
        }
        if !known.contains(path) { listNewJournalDay(path, title: title) }
        return path
    }

    /// A new journal day is listed in whichever project lists the previous day (Eddie 2026-11-13:
    /// his phone's memo into the Journal never reached "2026 Journal", and he wanted no convoluted
    /// rule). The previous day is the latest earlier daily entry; the new row goes in that row's
    /// section under the note's title. Only when a day's entry is made, never back-filled, so a day
    /// taken off a project stays off. Every way an entry is made comes through here.
    private func listNewJournalDay(_ path: String, title: String) {
        guard let days = journalNote?.daily?.days, let day = JournalEntryTitles.day(of: path, days: days) else { return }
        let entries = Set(days.values).union(snapshot.sheets.map(\.path)).filter { $0 != path && isDailyJournalEntry($0) }
        let earlier = entries.compactMap { other -> (day: String, path: String)? in
            guard let otherDay = JournalEntryTitles.day(of: other, days: days), otherDay < day else { return nil }
            return (otherDay, other)
        }
        guard let previous = earlier.map(\.day).max() else { return }
        let previousPaths = Set(earlier.filter { $0.day == previous }.map(\.path))
        for project in snapshot.projects {
            guard let row = project.entries.first(where: { $0.type != .link && previousPaths.contains($0.target) }) else { continue }
            listInProject(project.folder, path: path, title: title, section: row.section, background: true)
        }
    }

    // MARK: Write It Up (File › Write It Up…, ⇧⌘D; Mac)
    /// The drafting session: the open note's (or project's) material goes to the thinking model and
    /// the document comes back into the Draft pane beside the note. The draft lives outside the
    /// library (`DraftStore`) until Keep as Note makes it a Claude-written note; revisions replace
    /// it as one undo step in the pane.
    @ObservationIgnored let draft = DraftController()
    /// Live Version shares the Draft column's editor and width, but has its own scheduler and
    /// DraftStore identity. It never writes generated text into the source note.
    @ObservationIgnored let live = LiveVersionController(model: LiveModel.load())
    enum SideWritingMode { case reading, draft, analysis, debate, live, margins, history, beside, markup }
    private(set) var sideWritingMode: SideWritingMode = .reading
    /// Which of the pane's two items the Analysis page shows (`.analysis` side mode): Analyze or Synthesize.
    private(set) var analysisMode: NoteAnalysisMode = .analyze
    var claudePaneMode: ClaudePaneMode {
        switch sideWritingMode {
        case .reading: .reading
        case .live: .live
        case .margins: .margins
        case .analysis: analysisMode == .analyze ? .analysis : .synthesis
        case .debate: .debate
        case .draft: draft.isPolish ? .polish : .draft
        case .history, .beside, .markup: .reading
        }
    }
    /// The Draft pane shows to the right of the note (Mac; hidden in Focus and Insights: `draftPaneVisible`).
    var showsDraftPane = false
    /// iPhone's Note | Live page selection. The floating mic reads this and stays on Note only.
    var phoneShowsLiveVersion = false
    var showHistorySheet = false
    private(set) var historyVersions: [NoteHistoryVersion] = []
    private(set) var historyDeltas: [String: String] = [:]
    var selectedHistoryID: String? {
        didSet { loadSelectedHistory() }
    }
    private(set) var selectedHistoryText = ""
    var historyShowsChanges = true
    @ObservationIgnored let historyEditor = EditorController()
    /// The Draft pane's editor, backed by the draft file (`flushDraftSave`), with its own undo history.
    @ObservationIgnored let draftEditor = EditorController()
    /// Open Beside has a completely separate editor and undo stack from the left note.
    @ObservationIgnored let besideEditor = EditorController()
    private(set) var besidePath: String?
    private(set) var besidePDF: ProjectItem? {
        didSet { if besidePDF?.target != oldValue?.target { besidePDFSearch.reset() } }
    }
    /// The project's AI Doc, read-only in the beside editor.
    private(set) var besideDocument: ProjectItem?
    @ObservationIgnored private(set) var besideDirty = false { didSet { if !besideDirty { besideTypedSinceSave = false } } }
    /// The beside note's unsaved changes include the writer's own edit (`typedSinceSave`).
    @ObservationIgnored private var besideTypedSinceSave = false
    /// The beside note's file as last read or written (the left editor's `lastSynced`).
    @ObservationIgnored private var besideSynced = SyncedFile()
    @ObservationIgnored private var besideSaveTask: Task<Void, Never>?
    /// The pane's word count.
    private(set) var draftStats = TextStats.zero
    @ObservationIgnored private var draftDirty = false
    @ObservationIgnored private var draftSaveTask: Task<Void, Never>?
    @ObservationIgnored private let draftsURL: (URL) -> URL
    /// This library's drafts folder (`DraftStore.directory`; outside the library), nil without one.
    var draftsRoot: URL? { libraryURL.map(draftsURL) }

    /// The pane is on screen: asked for, and neither Focus nor Insights hides it.
    var draftPaneVisible: Bool { showsDraftPane && !isFocus && !showsPage }
    var isLivePaneVisible: Bool { draftPaneVisible && sideWritingMode == .live }
    var isHistoryPaneVisible: Bool { draftPaneVisible && sideWritingMode == .history }
    var isBesidePaneVisible: Bool { draftPaneVisible && sideWritingMode == .beside }
    var besideTitle: String {
        if let besidePDF { return besidePDF.title }
        if let besideDocument { return besideDocument.title }
        guard let path = besidePath else { return "" }
        return scannedNote(path)?.title ?? (path as NSString).deletingPathExtension
    }

    /// Unlocked, with a writable note open or a project page shown (the key is checked when a draft starts).
    var canDraft: Bool { isUsable && (canFormat || showsProject != nil) }
    /// The linked pages being read before a project draft starts (tests await it).
    @ObservationIgnored private(set) var draftPreparation: Task<Void, Never>?

    #if os(macOS)
    /// Claude's read of a markup opens beside the note, like the other side panes.
    func showMarkupReview() {
        if live.isOpen { saveLiveFile(); live.pause(.user) }
        if sideWritingMode == .beside { flushBesideSave() }
        if sideWritingMode == .draft { flushDraftSave() }
        sideWritingMode = .markup
        showsDraftPane = true
    }
    #endif

    // MARK: Document history

    func openHistory() {
        guard isUsable, openSheet != nil else { return }
        flushSave()
        reloadHistory()
        #if os(macOS)
        if live.isOpen { saveLiveFile(); live.pause(.user) }
        sideWritingMode = .history
        showsDraftPane = true
        #else
        if usesPhoneStack {
            if phonePath.last != .history { phonePath.append(.history) }
        } else {
            phonePath = []
            showHistorySheet = true
        }
        #endif
    }

    func closeHistory() {
        #if os(macOS)
        showsDraftPane = false
        #else
        if let route = phonePath.last {
            switch route {
            case .history, .historyVersion(_): phonePath.removeLast()
            default: break
            }
        }
        #endif
    }

    func selectHistoryVersion(_ id: String, pushOnPhone: Bool = false) {
        selectedHistoryID = id
        #if os(iOS)
        if pushOnPhone { phonePath.append(.historyVersion(id)) }
        #endif
    }

    func stepHistory(_ offset: Int) {
        guard !historyVersions.isEmpty else { return }
        let current = historyVersions.firstIndex { $0.id == selectedHistoryID } ?? 0
        selectedHistoryID = historyVersions[min(max(current + offset, 0), historyVersions.count - 1)].id
    }

    var selectedHistoryVersion: NoteHistoryVersion? {
        historyVersions.first { $0.id == selectedHistoryID }
    }

    var selectedHistoryDiff: NoteHistoryDiff {
        NoteHistoryDiff.make(version: selectedHistoryText, current: editor.text)
    }

    func copyHistoryVersion() {
        guard selectedHistoryVersion != nil else { return }
        AppVersion.copy(selectedHistoryText)
    }

    func restoreHistoryVersion() {
        guard canFormat, let path = openSheet?.path, selectedHistoryVersion != nil else { return }
        guard recordHistory(path: path, text: editor.text, reason: .beforeRestore) else { return }
        editor.replace(NSRange(location: 0, length: editor.storage.length), with: selectedHistoryText,
                       selecting: NSRange(location: 0, length: 0), undoName: "Restore Version")
        flushSave()
        reloadHistory(selectingNewest: false)
    }

    func openHistoryVersionAsNewNote() {
        guard let store, let version = selectedHistoryVersion else { return }
        let title = openSheetMeta?.title ?? MarkdownText.titleFromContent(editor.text) ?? "Untitled"
        let content = NoteHistoryDocument.openAsNewContent(version: selectedHistoryText, currentTitle: title, date: version.timestamp)
        let project = openSheet.flatMap { copyProject(of: $0.path) }
        do {
            let path = try store.createSheet(in: GroupID.inbox, content: content)
            // Opened from a project's note while the project is the list: the version joins it too.
            if let project { listInProject(project, path: path, title: MarkdownText.titleFromContent(content) ?? "") }
            showsDraftPane = false
            open(path)
            Task { await refresh() }
        } catch { report(error, title: "Couldn't Open Version as Note") }
    }

    func nameHistoryVersion() {
        guard let version = selectedHistoryVersion else { return }
        prompt = PromptRequest(title: "Name This Version", initial: version.label ?? "", placeholder: "Version name", confirm: "Name") { [weak self] label in
            guard let self, let path = self.openSheet?.path else { return }
            do {
                try NoteHistoryQueue.shared.sync { try self.noteHistory?.name(path: path, versionID: version.id, label: label) }
                self.reloadHistory(selectingNewest: false)
            } catch { self.report(error, title: "Couldn't Name Version") }
        }
    }

    /// The open note's text kept in its History (“Before Claude edit”) before Claude changes it.
    func snapshotBeforeClaudeEdit() -> Bool {
        guard let path = openSheet?.path else { return false }
        return recordHistory(path: path, text: editor.text, reason: .beforeClaudeEdit)
    }

    /// A version now (before a restore or a Claude edit, one written elsewhere), after the versions
    /// queued before it (`NoteHistoryQueue`).
    @discardableResult
    func recordHistory(path: String, text: String, reason: NoteHistoryReason) -> Bool {
        do {
            _ = try NoteHistoryQueue.shared.sync { try noteHistory?.snapshot(path: path, text: text, reason: reason) }
            if openSheet?.path == path && isHistoryPaneVisible { reloadHistory(selectingNewest: false) }
            return true
        } catch {
            report(error, title: "Couldn't Save Note History")
            return false
        }
    }

    /// An autosave's version, written off the main thread in save order (2026-11-14: the hash, the
    /// word count and two coordinated writes of the whole note ran on main at every typing pause).
    /// The History pane, if it shows this note, reloads once it is written.
    private func recordHistoryInBackground(path: String, text: String) {
        guard let history = noteHistory else { return }
        NoteHistoryQueue.shared.async { [weak self] in
            do {
                _ = try history.snapshot(path: path, text: text, reason: .edit)
                Task { @MainActor [weak self] in
                    guard let self, self.openSheet?.path == path, self.isHistoryPaneVisible else { return }
                    self.reloadHistory(selectingNewest: false)
                }
            } catch {
                let failure = error as NSError
                Task { @MainActor [weak self] in self?.report(failure, title: "Couldn't Save Note History") }
            }
        }
    }

    private func reloadHistory(selectingNewest: Bool = true) {
        guard let path = openSheet?.path else {
            historyVersions = []; historyDeltas = [:]; selectedHistoryID = nil; selectedHistoryText = ""; return
        }
        do {
            let history = noteHistory
            let (versions, texts) = try NoteHistoryQueue.shared.sync { () throws -> ([NoteHistoryVersion], [String: String]) in
                let versions = try history?.versions(for: path) ?? []
                var texts: [String: String] = [:]
                for version in versions { texts[version.id] = try history?.content(path: path, versionID: version.id) }
                return (versions, texts)
            }
            historyVersions = versions
            var deltas: [String: String] = [:]
            for version in versions {
                if let text = texts[version.id] {
                    deltas[version.id] = NoteHistoryDiff.make(version: text, current: editor.text).summary
                }
            }
            historyDeltas = deltas
            if selectingNewest || !historyVersions.contains(where: { $0.id == selectedHistoryID }) {
                selectedHistoryID = historyVersions.first?.id
            } else {
                loadSelectedHistory()
            }
        } catch { report(error, title: "Couldn't Read Note History") }
    }

    private func loadSelectedHistory() {
        guard let path = openSheet?.path, let id = selectedHistoryID else { selectedHistoryText = ""; return }
        do {
            selectedHistoryText = try NoteHistoryQueue.shared.sync { try noteHistory?.content(path: path, versionID: id) } ?? ""
            historyEditor.load(selectedHistoryText, editable: false)
        }
        catch { selectedHistoryText = ""; report(error, title: "Couldn't Read Note History") }
    }

    /// What a draft reads: the open note (and the notes it links to), or every note of a project
    /// (its folder path) with everything those notes link to.
    enum DraftScope: Hashable { case note, project(String) }

    // MARK: Projects (2026-10-16): `Projects/<name>/project.md` collects notes from any folder
    /// Every project (the scan reads `Projects/`), by name. A note lives in one folder and can be
    /// in any number of projects: `project.md` links it (`ProjectFile`), nothing is written into notes.
    var projects: [Project] { snapshot.projects }

    func project(_ folder: String) -> Project? { snapshot.projects.first { $0.folder == folder } }

    /// The name a project's rows and titles show (`Project.displayName`: an iCloud copy of a
    /// project's folder, `IM 2026 Thinking 2`, shows its folder's name beside the original).
    func projectName(_ folder: String) -> String { Project.displayName(folder: folder, among: snapshot.projects) }

    /// The sidebar's order (Mac, iPhone and iPad): projects on hold and done at the bottom, the most
    /// recently edited first within each (`ProjectStatus.sorted`, `Project.lastEdited`).
    var sidebarProjects: [Project] {
        let index = sheetIndex
        return ProjectStatus.sorted(snapshot.projects) { projectLastEdited($0, index: index) }
    }

    /// Library-wide note rows below the projects. Unlike the middle list, these never inherit its scope.
    func projectSidebarNotes(now: Date = Date()) -> SidebarProjectNotes {
        sidebarNotesBuilds &+= 1
        return SidebarProjectNotes.make(sheets: visibleSheets, pinnedPaths: notePins?.paths ?? [],
                                 claudeWritten: claudeWrittenPaths, now: now)
    }

    /// `projectSidebarNotes` builds (tests: once per sidebar pass).
    @ObservationIgnored private(set) var sidebarNotesBuilds = 0

    /// Status ▸: `Status: …` under the project's title (nil removes it).
    func setProjectStatus(_ folder: String, status: ProjectStatus?) {
        do {
            try updateProjectFile(folder) { text, _ in ProjectFile.settingStatus(status, in: text) }
        } catch { report(error, title: "Couldn't Change Status") }
    }

    /// The projects that list the note (or meeting) at `path`, by name.
    func projects(containing path: String) -> [Project] { snapshot.projects.filter { $0.contains(path) } }

    /// The project a draft or a new note belongs to by default: the first one listing `path`.
    func projectFolder(of path: String) -> Project? { projects(containing: path).first }

    /// The live notes and meetings `folder` lists (subfolders of their own folders do not matter),
    /// oldest edit first, so the material reads in order. Trashed and missing entries are left out.
    func projectNotes(in folder: String) -> [SheetMeta] {
        guard let project = project(folder) else { return [] }
        let byPath = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return project.memberPaths.compactMap { byPath[$0] }.sorted { $0.mtime < $1.mtime }
    }

    /// A project row (Mac): its overview in place of the note, the list showing the project.
    func openProject(_ path: String) {
        guard isUsable else { return }
        projectReadAllFolder = nil
        flushSave()
        directSidebarNotePath = nil
        if let project = project(path) {
            do {
                let resolved = ProjectMasterDocs.myDocPath(project: project, livePaths: sheetIndex.livePaths)
                if resolved == ProjectMasterDocs.generatedPath(path),
                   let url = try store?.ensureProjectMyDoc(folder: path, name: project.name) {
                    ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
                    let content = ProjectMasterDocs.initialMyDoc(name: project.name)
                    if let meta = store?.metadata(ProjectMasterDocs.generatedPath(path), content: content) {
                        snapshot.sheets.append(meta)
                        snapshot.sheets.sort { $0.mtime > $1.mtime }
                    } else { scheduleRefresh() }
                }
            } catch { report(error, title: "Couldn't Create My Doc") }
        }
        showsHome = false
        backfillProjectHighlights(path)
        if scope != .project(path) { projectKindFilter = nil; projectTagFilter = nil; projectPersonFilter = nil }
        detailPage = nil
        projectPreview = nil
        journalSelected = false
        showsProject = path
        scope = .project(path)
    }

    func closeProject() {
        showsProject = nil
    }

    /// Linked pages are read through this (a fake in tests).
    @ObservationIgnored var webFetcher: any WebFetching = URLSessionWebFetcher()
    /// The page-title lookup after Add › Link…, or a Google Doc's import (tests await it).
    @ObservationIgnored var webTitleTask: Task<Void, Never>?
    /// Add › Note…: picks a note from elsewhere in the library for the shown project.
    var showNotePicker = false
    nonisolated private static let projectLog = Logger(subsystem: "com.jmc.jcpad", category: "projects")

    /// The note (or meeting) at `path` is listed by `folder`.
    func isInProject(_ path: String, _ folder: String) -> Bool { project(folder)?.contains(path) ?? false }

    /// A live note that `folder` does not list yet.
    func canAddToProject(path: String, folder: String) -> Bool {
        guard project(folder) != nil, let sheet = snapshot.sheets.first(where: { $0.path == path }), !sheet.isTrashed else { return false }
        return !isInProject(path, folder)
    }

    /// Lists the note (a meeting under Meetings) at `path` in `folder`'s `project.md` (once). The
    /// note itself is not touched.
    func addNoteToProject(folder: String, notePath: String) {
        guard let sheet = snapshot.sheets.first(where: { $0.path == notePath }), !isInProject(notePath, folder) else { return }
        listInProject(folder, path: notePath, title: sheet.title)
    }

    /// Therapy's imported sessions remain a complete collection, including arrivals after the
    /// one-time journal migration. Only the project's index changes; notes are never rewritten.
    func linkTherapyImportsToProject() {
        guard backgroundWorkAllowed, granola.hasLoadedState else { return }
        let matches = snapshot.projects.filter {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("Therapy") == .orderedSame
        }
        guard matches.count == 1, let therapy = matches.first else { return }
        guard !ProjectGranolaFolder.hasSetting(in: therapy.text) else { return }
        let live = Set(visibleSheets.map(\.path))
        let missing = granola.ledger.entries.values.filter {
            !$0.tombstone && $0.path.hasPrefix(TherapySeparation.folder + "/")
                && live.contains($0.path) && !therapy.contains($0.path)
        }.sorted { $0.date == $1.date ? $0.path < $1.path : $0.date < $1.date }
        guard !missing.isEmpty else { return }
        do {
            try updateProjectFile(therapy.folder, background: true) { text, path in
                missing.reduce(text) { current, entry in
                    let title = entry.title.isEmpty ? ((entry.path as NSString).lastPathComponent as NSString).deletingPathExtension : entry.title
                    return ProjectFile.adding(title: title, target: entry.path, section: .meetings, to: current, path: path)
                }
            }
            queueArrivedTherapySessions(in: [therapy.folder])
        } catch SharedLibraryFileError.downloading {
            // Housekeeping, not an action: the scan after iCloud delivers `project.md` links them.
            Self.projectLog.notice("Therapy project waits for iCloud: \(missing.count, privacy: .public) sessions to link.")
        } catch { report(error, title: "Couldn't Update Therapy Project") }
    }

    /// Every Keep as Note (a draft, the phone's write-up, an analysis, a live version, a project
    /// answer): `content` becomes a note where `KeptNote.place` says (beside its source, or, for a
    /// source inside a project's own folder or a project's work, in the Inbox listed in that
    /// project), recorded as Claude-written before the library lists it. Returns its path.
    func keepClaudeNote(_ content: String, in store: LibraryStore, source: String, folder: String,
                                project: String?, title: String) throws -> String {
        let place = KeptNote.place(source: source, folder: folder, project: project.flatMap { self.project($0)?.folder },
                                   projects: snapshot.projects.map(\.folder))
        let path = try store.createSheet(in: place.folder, content: content)
        markClaudeWritten(path, true)
        if let project = place.project { listInProject(project, path: path, title: title) }
        return path
    }

    /// Lists `path` in `folder` under `title` (a note just made, not yet in the snapshot, included).
    /// `background`: background work may write it too (a Granola sync while the Mac is locked).
    func listInProject(_ folder: String, path notePath: String, title: String, section chosen: ProjectFile.Section? = nil,
                       background: Bool = false) {
        let title = title.isEmpty ? ((notePath as NSString).lastPathComponent as NSString).deletingPathExtension : title
        let section = chosen ?? ProjectFile.Section.of(path: notePath, project: folder)
        do {
            try updateProjectFile(folder, background: background) { text, path in
                ProjectFile.adding(title: title, target: notePath, section: section, to: text, path: path)
            }
            // Listed in a project (made there, added, filed): Claude never files it anywhere else.
            projectSuggestions.settle(notePath)
        } catch { report(error, title: "Couldn't Add to Project") }
    }

    /// Takes the note (or link, or file entry) `target` off `folder`'s list. A file copied into the
    /// project stays on disk (only its entry goes); notes are never touched.
    func removeFromProject(folder: String, target: String) {
        var meetingIDs = Set(granola.ledger.entries.filter { $0.value.allPaths.contains(target) }.map(\.key))
        if project(folder)?.granolaFolder?.enabled == true, let root = store?.root,
           let shared = SharedMeetingIndex.load(for: root) {
            meetingIDs.formUnion(shared.meetings.filter { $0.value == target }.map(\.key))
        }
        do {
            try updateProjectFile(folder) { text, path in
                var next = ProjectFile.removing(target: target, from: text, path: path)
                if var source = ProjectGranolaFolder.read(from: next), source.enabled {
                    source.handledNoteIDs.formUnion(meetingIDs)
                    source.removedPaths.insert(target)
                    next = try ProjectGranolaFolder.setting(source, in: next)
                }
                return next
            }
        } catch { report(error, title: "Couldn't Remove from Project") }
    }

    /// Add to Project ▸ (a checkmark per project): adds the note, or takes it off.
    func toggleProject(folder: String, notePath: String) {
        if isInProject(notePath, folder) { removeFromProject(folder: folder, target: notePath) }
        else { addNoteToProject(folder: folder, notePath: notePath) }
    }

    /// A note dragged from one project's list onto another project: listed there, and taken off
    /// `from` unless `keepBoth` (Option held).
    func moveBetweenProjects(path: String, from: String, to: String, keepBoth: Bool) {
        guard from != to, project(to) != nil else { return }
        addNoteToProject(folder: to, notePath: path)
        guard isInProject(path, to), !keepBoth else { return }
        removeFromProject(folder: from, target: path)
    }

    /// A project Note picker row is the action: add once and close its sheet immediately.
    func pickNoteForProject(folder: String, notePath: String) {
        showNotePicker = false
        addNoteToProject(folder: folder, notePath: notePath)
    }

    // MARK: Claude files new notes (2026-10-16 suggestions; filing 2026-11-13, `AutoFileAppModel.swift`)

    /// Claude's answers about where a new or edited note belongs (`ProjectSuggestionController`).
    let projectSuggestions: ProjectSuggestionController
    /// “Filed in <Project> · Undo”, by note path (`AutoFileNotice`).
    var autoFileNotices: [String: AutoFileNotice] = [:]
    /// Sort with Claude's run (`SortWithClaude.swift`), shown in Not in a project until Done or Undo.
    var sortRun: SortRun?
    @ObservationIgnored var sortTask: Task<Void, Never>?

    /// What the suggestion request says about each project: its name, description and a few titles it holds.
    private func suggestionCandidates() -> [(folder: String, candidate: ProjectSuggestEngine.Candidate)] {
        // Claude never files a note into the Read Later project (the sync lists its articles).
        let readLater = readLaterLedgerView.projectFolder
        return snapshot.projects.filter { $0.folder != readLater }.map { project in
            let titles = projectNotes(in: project.folder).filter { !isHighlightNote($0.path) }
                .suffix(ProjectSuggestEngine.maxTitlesPerProject).map { $0.title.isEmpty ? "Untitled" : $0.title }
            return (project.folder, ProjectSuggestEngine.Candidate(name: project.name, description: project.description, titles: titles))
        }
    }

    /// What Claude reads of a note to place it: its Library AI summaries when the index has them,
    /// else its text without transcripts (images as `[image]`); a journal passage (`path#day`)
    /// is its day's text, titled “Journal · Oct 16 …”.
    private func suggestionText(path: String, text: String) -> (title: String, text: String)? {
        if let day = JournalPassages.split(path).day {
            let title = JournalPassages.passage(in: text, day: day)?.title ?? JournalPassages.title(day: day)
            return (title, NoteImages.promptText(AIMaterial.text(text)))
        }
        let title = MarkdownText.titleFor(text, filename: (path as NSString).lastPathComponent)
        if libraryAI.enabled {
            let summaries = libraryAI.chunks.filter { $0.path == path }.sorted { $0.location < $1.location }
                .compactMap { libraryAI.state.summaries[$0.id]?.summary }
            if !summaries.isEmpty { return (title, summaries.joined(separator: "\n")) }
        }
        return (title, NoteImages.promptText(AIMaterial.text(text)))
    }

    /// Something new or edited, asked about as it arrives (and filed when Claude is sure,
    /// `AutoFile`): a note or meeting as a whole; the journal by its recent days (today's and
    /// yesterday's passages), never whole.
    func suggestProjects(path: String, text: String) {
        guard path == journalPath || journalNote?.legacyPaths.contains(path) == true else {
            projectSuggestions.noteSaved(path: path, text: text)
            return
        }
        for day in JournalPassages.recentDays(in: text) {
            guard let passage = JournalPassages.passage(in: text, day: day) else { continue }
            projectSuggestions.noteSaved(path: JournalPassages.target(path: path, day: day), text: passage.text)
        }
    }

    /// Files a sync wrote (Granola meetings, connected notes, journal entries): a note the library
    /// did not have (`known`, when the work began: a meeting brought in, a journal day made for it)
    /// is asked about like a new note, as before; a note it rewrote or appended to (a meeting's
    /// later update, a transcript filled in, a meeting added to a connected note or a day) is the
    /// app's change, not his, and is left alone.
    func suggestArrivals(_ urls: [URL]) {
        guard let store else { return }
        suggestArrivals(urls, store: store, known: Set(snapshot.sheets.map(\.path)))
    }

    private func suggestArrivals(_ urls: [URL], store: LibraryStore, known: Set<String>) {
        let root = store.root.standardizedFileURL.path
        for url in urls {
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(root + "/"), url.pathExtension.lowercased() == "md" else { continue }
            let path = String(full.dropFirst(root.count + 1))
            guard !known.contains(path), !path.hasPrefix(GroupID.trash + "/"), !path.hasPrefix(ProjectFile.folder + "/"),
                  let text = try? store.read(path).content else { continue }
            suggestProjects(path: path, text: text)
        }
    }

    // MARK: Drag and drop (2026-10-16)

    /// What dropping `item` on `folder` would do: list it (`add`), move it from the project it came
    /// from (`move`; `keepBoth`, Option held, makes it `add`), or nothing (already there, gone).
    func projectDropOperation(_ item: NoteDragItem, onto folder: String, keepBoth: Bool) -> ProjectDrop? {
        guard canAddToProject(path: item.path, folder: folder) else { return nil }
        if let from = item.project, from != folder, !keepBoth, isInProject(item.path, from) { return .move(from: from) }
        return .add
    }

    /// Notes dropped on a project (its sidebar row or its list): each listed, or moved from the
    /// project it was dragged from. True when any did something.
    @discardableResult
    func dropOnProject(_ items: [NoteDragItem], folder: String, keepBoth: Bool) -> Bool {
        var done = false
        for item in items {
            switch projectDropOperation(item, onto: folder, keepBoth: keepBoth) {
            case .add?: addNoteToProject(folder: folder, notePath: item.path)
            case .move(let from)?: moveBetweenProjects(path: item.path, from: from, to: folder, keepBoth: false)
            case nil: continue
            }
            done = true
        }
        return done
    }

    /// A live note that is not in `group` already.
    func canMoveNote(path: String, toFolder group: String) -> Bool {
        guard let sheet = snapshot.sheets.first(where: { $0.path == path }), !sheet.isTrashed else { return false }
        // “No Folder” is the root; a note already without a folder (the Inbox folder too) stays.
        if group.isEmpty { return !GroupID.isNoFolder(sheet.group) }
        return sheet.group != group && allFolders.contains { $0.path == group }
    }

    /// Notes dropped on a folder in the sidebar: their files move there.
    @discardableResult
    func dropOnFolder(_ items: [NoteDragItem], group: String) -> Bool {
        var done = false
        for item in items where canMoveNote(path: item.path, toFolder: group) {
            guard let sheet = snapshot.sheets.first(where: { $0.path == item.path }) else { continue }
            move(sheet, to: group)
            done = true
        }
        return done
    }

    /// Add › Granola Meeting…: a synced meeting's note (once).
    func addMeetingToProject(folder: String, entry: GranolaLedger.Entry) {
        if let id = granola.meetingID(for: entry.path) {
            // Return must add a visible project row synchronously. The materializer later moves
            // the note and rewrites this entry under Conversations when the transcript is ready.
            addNoteToProject(folder: folder, notePath: entry.path)
            Task { [weak self] in await self?.materializeMeeting(id: id, addTo: folder, openWhenReady: false) }
            return
        }
        addNoteToProject(folder: folder, notePath: entry.path)
    }

    /// The sole browser escape hatch for a meeting. Normal opens never call this injected opener.
    func openMeetingInGranola(_ item: ProjectItem) {
        guard item.type == .meeting, let url = granola.granolaURL(for: item.target) else { return }
        _ = externalURLOpener(url)
    }

    /// The open meeting note's status line: Granola's import, else Claude's session analysis.
    var meetingNoteStatus: String? {
        openSheet.flatMap { granola.meetingStatus(for: $0.path) ?? libraryAI.sessionAnalysis.statuses[$0.path] }
    }
    var canRetryMeetingNote: Bool { meetingNoteStatus?.contains("Try Again") == true && openSheet != nil }

    func retryMeetingNote() {
        guard let path = openSheet?.path else { return }
        if granola.meetingStatus(for: path)?.contains("Try Again") == true, let id = granola.meetingID(for: path) {
            Task { [weak self] in await self?.materializeMeeting(id: id, addTo: nil, openWhenReady: true) }
        } else if libraryAI.sessionAnalysis.statuses[path] == SessionAnalysisController.failedStatus {
            analyzeSession()
        }
    }

    /// The pending card's Try Again: a link that gave up is looked for again now.
    func retryMeetingLink(_ item: ProjectItem) {
        guard item.type == .meeting, GranolaMeetingLink.isMeeting(item.target) else { return }
        granola.retryMeetingLink(item.target)
        let folder = projects(containing: item.target).first?.folder
        Task { [weak self] in
            await self?.resolveMeetingLink(item.target, title: item.title, date: item.date, addTo: folder, openWhenReady: false)
        }
    }

    /// The pending card's Copy Link.
    func copyMeetingLink(_ item: ProjectItem) {
        guard let url = granola.granolaURL(for: item.target) else { return }
        AppVersion.copy(url.absoluteString)
    }

    enum MeetingImportResult {
        case ready(GranolaLedger.Entry)
        case failed
    }

    @discardableResult
    func materializeMeeting(id: String, addTo folder: String?, openWhenReady: Bool,
                            background: Bool = false, canContinue: @escaping () -> Bool = { true }) async -> MeetingImportResult {
        let allowed = { [weak self] in
            guard let self else { return false }
            return (background ? self.backgroundWorkAllowed && self.hasLibrary : self.isUsable) && canContinue()
        }
        guard allowed(), let store, let entry = granola.ledger.entries[id] else { return .failed }
        let root = store.root
        let result = await granola.materializeMeeting(
            id: id, into: store, request: libraryAI.requestForNoteSummary(),
            cleanupRequest: libraryAI.requestForTranscriptCleanup(),
            canUseLibrary: { [weak self] in
                guard let self else { return false }
                guard allowed() && self.store?.root == root else { return false }
                let paths = self.granola.ledger.entries[id]?.allPaths ?? entry.allPaths
                return self.openSheet.map { !paths.contains($0.path) } != false
                    || (!self.dirty && self.saveState == .saved && !self.transcriptSummary.isWorking)
            },
            didWrite: { [weak self] urls in
                guard let self, self.store?.root == root else { return }
                for url in urls { self.ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url)) }
                self.reconcileOpenSheet()
            }
        )
        guard let result, allowed(), self.store?.root == root else { return .failed }
        finishMeetingNote(id: id, entry: result.entry, addTo: folder, openWhenReady: openWhenReady, background: background)
        return .ready(result.entry)
    }

    private func finishMeetingNote(id: String, entry: GranolaLedger.Entry, addTo folder: String?, openWhenReady: Bool, background: Bool = false) {
        var folders = Set(snapshot.projects.filter { project in
            project.entries.contains { entry.allPaths.contains($0.target) }
        }.map(\.folder))
        if let folder {
            folders.insert(folder)
            // Brought in from a project's +: it is that project's, never filed elsewhere.
            projectSuggestions.settle(entry.path)
        }
        for projectFolder in folders {
            do {
                try updateProjectFile(projectFolder, background: background) { text, path in
                    MeetingProjectEntry.rewriting(granolaID: id, oldPaths: entry.allPaths, newPath: entry.path,
                                                  title: entry.title, in: text, projectPath: path)
                }
            } catch { report(error, title: "Couldn't Update Project") }
        }
        scheduleRefresh()
        if openWhenReady { selectedSheet = entry.path }
    }

    /// One pass over the pending project meeting links (and known meetings not yet made into
    /// notes), on the Mac and on iPhone/iPad: at most five per pass, oldest project activity first,
    /// each link only while it is due (`MeetingLinkAttempts`), each meeting only while
    /// `GranolaController.isMeetingBackfillDue`. After a library scan and each sync.
    func importPendingMeetings() async {
        guard !importingPendingMeetings, isUsable, backgroundWorkAllowed else { return }
        importingPendingMeetings = true
        defer { importingPendingMeetings = false }
        let projects = snapshot.projects.sorted { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) }
        let links = projects.flatMap { project in
            project.entries.filter { GranolaMeetingLink.isMeeting($0.target) && granola.meetingID(for: $0.target) == nil }
        }
        if !links.isEmpty { granola.refreshKeyState() }
        guard granola.hasKey else { return }
        let resolver = granola.meetingLinkResolver()
        var resolvedLinks = Set<String>()
        var linkCount = 0
        for entry in links where linkCount < 5 && granola.isMeetingLinkDue(entry.target)
            && resolvedLinks.insert(entry.target).inserted {
            guard isUsable else { return }
            await resolveMeetingLink(entry.target, title: entry.title, date: nil, addTo: nil, openWhenReady: false,
                                     resolver: resolver)
            linkCount += 1
        }
        let activities = snapshot.projects.map { project in
            MeetingBackfill.ProjectActivity(
                folder: project.folder, modified: project.modified ?? .distantPast,
                meetingIDs: project.entries.compactMap { granola.meetingID(for: $0.target) }
            )
        }
        let materialized = granola.materializedMeetingIDs
        // Ids Granola can't serve take none of the five places (they would answer 400 on every
        // pass and hold them); a failed import waits for the next launch.
        let due = MeetingBackfill.due(activities, materialized: materialized, limit: 5 - linkCount,
                                      isDue: granola.isMeetingBackfillDue)
        for id in due {
            guard isUsable else { granola.cancelMeetingWork(); return }
            guard let entry = granola.ledger.entries[id], !entry.isMeetingNote else { continue }
            await materializeMeeting(id: id, addTo: nil, openWhenReady: false)
        }
        // Each pending unservable id runs once per launch, outside the limit. It asks Granola
        // nothing: a note that already has its summary is adopted, any other gets the plain status.
        let pending = Set(activities.flatMap(\.meetingIDs)).subtracting(materialized).sorted()
        for id in pending where !GranolaNoteID.isWellFormed(id) {
            guard isUsable, backgroundWorkAllowed else { granola.cancelMeetingWork(); return }
            guard let entry = granola.ledger.entries[id], !entry.isMeetingNote,
                  granola.claimUnservableBackfill(id) else { continue }
            await materializeMeeting(id: id, addTo: nil, openWhenReady: false)
        }
    }

    @ObservationIgnored private var importingPendingMeetings = false
    @ObservationIgnored private var lastGranolaKeyCheck: Date?

    /// After a scan (rescans are frequent): start a pass when a project lists a meeting link that
    /// is due and this device has a key, looked for at most every five minutes while there is none.
    private func importPendingMeetingsIfDue() {
        guard !importingPendingMeetings, isUsable, backgroundWorkAllowed,
              snapshot.projects.contains(where: { project in
                  project.entries.contains {
                      GranolaMeetingLink.isMeeting($0.target) && granola.meetingID(for: $0.target) == nil
                          && granola.isMeetingLinkDue($0.target)
                  }
              }) else { return }
        if !granola.hasKey {
            guard lastGranolaKeyCheck.map({ Date().timeIntervalSince($0) >= 300 }) ?? true else { return }
            lastGranolaKeyCheck = Date()
            granola.refreshKeyState()
            guard granola.hasKey else { return }
        }
        Task { await importPendingMeetings() }
    }

    /// Files dropped, pasted or picked for a project: copied off the main actor beside `project.md`,
    /// then all listed in one project.md write under their default kinds. If that one index write
    /// fails, exact-identity receipts roll this invocation's copies back. Returns how many stuck.
    @discardableResult
    func addFilesToProject(folder: String, urls: [URL], priorFailures: [String] = []) async -> Int {
        await addFilesToProjectReturningPaths(folder: folder, urls: urls, priorFailures: priorFailures).count
    }

    /// `addFilesToProject`, returning the library paths of the files that stuck (Save PDF to…
    /// remembers where its PDF went).
    func addFilesToProjectReturningPaths(folder: String, urls: [URL], priorFailures: [String] = []) async -> [String] {
        guard isUsable, let store, project(folder) != nil else { return [] }
        // A shared project dropped, pasted or picked here asks to be added as a new project
        // (read now: a drop's copy goes when this returns); it is never attached as a file.
        let packages = urls.filter { ProjectShare.isPackage($0.lastPathComponent) }
        if !packages.isEmpty {
            for url in packages { await readProjectPackage(url, inboxCopy: nil) }
            let rest = urls.filter { !ProjectShare.isPackage($0.lastPathComponent) }
            guard !rest.isEmpty || !priorFailures.isEmpty else { return [] }
            return await addFilesToProjectReturningPaths(folder: folder, urls: rest, priorFailures: priorFailures)
        }
        guard !urls.isEmpty || !priorFailures.isEmpty else { return [] }
        showProjectFileStatus("Adding…", folder: folder)
        let attempts = await Task.detached(priority: .userInitiated) {
            urls.map { url -> ProjectFileCopyAttempt in
                do { return .copied(try store.copyFile(url, intoProject: folder)) }
                catch {
                    return .failed((error as? ProjectFileCopyError)?.errorDescription ?? "Couldn't read \(url.lastPathComponent)")
                }
            }
        }.value
        let copies = attempts.compactMap { attempt -> ProjectFileCopy? in
            guard case .copied(let copy) = attempt else { return nil }
            return copy
        }
        var failures = priorFailures
        failures += attempts.compactMap { attempt -> String? in
            guard case .failed(let message) = attempt else { return nil }
            return message
        }
        var added = 0
        guard isUsable, self.store?.root == store.root, project(folder) != nil else {
            await Task.detached(priority: .utility) {
                for copy in copies { try? store.removeCopiedProjectFile(copy) }
            }.value
            return []
        }
        if !copies.isEmpty {
            do {
                try updateProjectFile(folder) { text, file in
                    copies.reduce(text) { current, copy in
                        let path = copy.path
                        let kind = ProjectKind.default(type: .file, target: path, claudeWritten: false)
                        return ProjectFile.adding(title: (path as NSString).lastPathComponent, target: path,
                                                  section: ProjectFile.Section(kind: kind), to: current, path: file)
                    }
                }
                for copy in copies {
                    if let url = store.anyURL(copy.path) { ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url)) }
                }
                added = copies.count
                scheduleRefresh()
            } catch {
                await Task.detached(priority: .utility) {
                    for copy in copies { try? store.removeCopiedProjectFile(copy) }
                }.value
                failures.append("Couldn't update the project")
            }
        }
        if added > 0, !failures.isEmpty {
            showProjectFileStatus("Added \(added) \(added == 1 ? "file" : "files") · \(failures.count) couldn't be added", folder: folder)
        } else if let failure = failures.first, failures.count == 1 {
            showProjectFileStatus(failure, folder: folder)
        } else if !failures.isEmpty {
            showProjectFileStatus("Couldn't add \(failures.count) files", folder: folder)
        } else if copies.count == 1 {
            showProjectFileStatus("Added \((copies[0].path as NSString).lastPathComponent)", folder: folder)
        } else if !copies.isEmpty {
            showProjectFileStatus("Added \(copies.count) files", folder: folder)
        }
        Self.projectLog.notice("Files added to a project: \(added, privacy: .public).")
        return added > 0 ? copies.map(\.path) : []
    }

    /// The project's quiet status line for 8 s; `untilReplaced` (a download's progress) keeps it
    /// until the next message.
    func showProjectFileStatus(_ message: String, folder: String, untilReplaced: Bool = false) {
        projectFileStatus[folder] = message
        projectFileStatusTasks[folder]?.cancel()
        projectFileStatusTasks[folder] = nil
        guard !untilReplaced else { return }
        projectFileStatusTasks[folder] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.projectFileStatus[folder] = nil
            self?.projectFileStatusTasks[folder] = nil
        }
    }

    /// Add › Link… (also the box's “Add link” and a link dropped on a project): an http(s) page,
    /// labelled by its host and path, then by the page's own title once it loads (any failure
    /// leaves the first label). A Google Doc or a Notion page is imported as a note instead
    /// (`addImportedLink`); a Sheets or Slides link stays a link that is never read as a page.
    func addWebLink(folder: String, urlString: String) {
        guard let url = ProjectLinks.webURL(urlString) else {
            errorTitle = "Couldn't Add Link"
            errorMessage = "Enter a web address that starts with https://."
            return
        }
        if let kind = ProjectImportLink(url) {
            addImportedLink(kind, folder: folder, url: url)
            return
        }
        let google = GoogleWorkspaceLink(url)
        guard project(folder)?.entries.contains(where: { $0.target == url }) == false else { return }
        let first = ProjectLinks.webTitle(url)
        if GranolaMeetingLink.isMeeting(url) {
            do {
                try updateProjectFile(folder) { text, path in
                    ProjectFile.adding(title: first, target: url, section: .conversations, to: text, path: path)
                }
            } catch { report(error, title: "Couldn't Add to Project"); return }
            webTitleTask = Task { [weak self] in
                await self?.resolveMeetingLink(url, title: first, date: nil, addTo: folder, openWhenReady: false)
            }
            return
        }
        do {
            try updateProjectFile(folder) { text, path in ProjectFile.adding(title: first, target: url, section: .links, to: text, path: path) }
        } catch { report(error, title: "Couldn't Add to Project"); return }
        // Google's editor page is only its “enable JavaScript” notice: no title, no summary.
        guard google == nil, let parsed = URL(string: url) else { return }
        let fetcher = webFetcher
        webTitleTask = Task { [weak self] in
            guard let page = try? await fetcher.page(parsed) else { return }
            guard let self else { return }
            if let raw = page.title {
                let title = String(raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ").prefix(200))
                if !title.isEmpty {
                    try? self.updateProjectFile(folder) { text, path in
                        // Only while the entry still has the label it was given.
                        guard ProjectFile.parse(text, path: path).entries.first(where: { $0.target == url })?.title == first else { return text }
                        return ProjectFile.relabelling(target: url, title: title, in: text, path: path)
                    }
                }
            }
            await self.enrichLink(folder: folder, url: url, page: page)
        }
    }

    /// The link's 2–3 sentence summary from its page (reading model), written into `project.md`
    /// as its description line, once (a description already there, by hand or before, stays).
    private func enrichLink(folder: String, url: String, page: WebPage) async {
        guard !page.text.isEmpty, let send = libraryAI.structuredClient(role: .reading) else { return }
        webPageCache[url] = page
        guard let reply = try? await send(LinkSummaryEngine.system, LinkSummaryEngine.input(url: url, title: page.title, text: page.text),
                                          LinkSummaryEngine.schema),
              let summary = LinkSummaryEngine.parse(reply), isUsable else {
            Self.projectLog.notice("A link was added without a summary.")
            return
        }
        try? updateProjectFile(folder) { text, path in
            guard let entry = ProjectFile.parse(text, path: path).entries.first(where: { $0.target == url }), entry.detail.isEmpty else { return text }
            return ProjectFile.describing(target: url, detail: summary, in: text, path: path)
        }
    }

    /// Add Files… (the project's “+”): the one system importer (`chooseFilesForProject`).
    func requestAddFiles(toProject folder: String) { chooseFilesForProject(folder) }

    /// New Text Note (the project's “+”): a new note listed in `folder`, opened.
    func newProjectNote(_ folder: String) {
        guard isUsable, project(folder) != nil else { return }
        if listContent != .project(folder) { openProject(folder) }
        newSheet(in: nil, project: folder)
    }

    /// Add › Link…
    func promptForProjectLink(folder: String) {
        guard isUsable else { return }
        prompt = PromptRequest(title: "Add Link", placeholder: "https://…", confirm: "Add") { [weak self] text in
            self?.addWebLink(folder: folder, urlString: text)
        }
    }

    /// One coordinated read-modify-write of `folder`'s `project.md` (`transform` gets its text and
    /// path; returning the same text writes nothing), recorded as our own write; the project in the
    /// snapshot follows at once.
    func updateProjectFile(_ folder: String, background: Bool = false, transform: (String, String) throws -> String) throws {
        guard (background ? backgroundWorkAllowed : isUsable), let store else { return }
        let path = ProjectFile.path(folder: folder)
        var written: String?
        guard let url = try store.updateFile(path, transform: { current in
            guard let current else { throw LibraryError.notFound("Project") }
            let next = try transform(current, path)
            guard next != current else { return nil }
            written = next
            return next
        }), let written else { return }
        ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
        projectWrites[folder] = (written, .now)
        if let index = snapshot.projects.firstIndex(where: { $0.folder == folder }) {
            let before = snapshot.projects[index]
            snapshot.projects[index] = before.with(text: written)
            if snapshot.projects[index].claudeFile != before.claudeFile { syncClaudeFile(snapshot.projects[index]) }
            // An item added now is dated now, before the next one is.
            recordProjectAdditions(only: folder)
        } else {
            scheduleRefresh()
        }
    }

    /// `project.md` texts written since a scan may have started: a scan that read the file before
    /// the write must not put the older list back (`refresh`).
    @ObservationIgnored private var projectWrites: [String: (text: String, at: ContinuousClock.Instant)] = [:]

    /// A scan's projects with any write made after `started` laid over them.
    private func projectsWithWrites(_ scanned: [Project], scanStarted started: ContinuousClock.Instant) -> [Project] {
        projectWrites = projectWrites.filter { $0.value.at > started }
        guard !projectWrites.isEmpty else { return scanned }
        return scanned.map { project in projectWrites[project.folder].map { project.with(text: $0.text) } ?? project }
    }

    /// The project's `CLAUDE.md` follows its name and description (only the generated part, only when it changed).
    private func syncClaudeFile(_ project: Project) {
        do {
            if let url = try store?.syncProjectClaudeFile(project.folder, generated: project.claudeFile) {
                ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
            }
        } catch { Self.projectLog.error("CLAUDE.md could not be updated.") }
    }

    /// Notes moved, renamed, trashed or restored (`from` → `to`, a folder's notes with
    /// `descendants`): every project listing them follows, so their links stay valid. A trashed
    /// note stays listed (as In Trash) until it is restored or Trash is emptied.
    private func remapProjects(from: String, to: String, descendants: Bool, title: String? = nil) {
        for project in snapshot.projects where project.chosenMyDocPath == from ||
            (descendants && project.chosenMyDocPath?.hasPrefix(from + "/") == true) ||
            project.granolaFolder?.removedPaths.contains(where: { $0 == from || (descendants && $0.hasPrefix(from + "/")) }) == true || project.entries.contains(where: {
                $0.type != .link && ($0.target == from || $0.target.hasPrefix(from + "#") || (descendants && $0.target.hasPrefix(from + "/")))
            }) {
            do {
                try updateProjectFile(project.folder) { text, path in
                    let moved = ProjectFile.remapping(from: from, to: to, descendants: descendants, in: text, path: path)
                    // A renamed note's label follows its new title.
                    guard let title, !title.isEmpty else { return moved }
                    return ProjectFile.relabelling(target: to, title: title, in: moved, path: path)
                }
                if project.chosenMyDocPath == from, to.hasPrefix(GroupID.trash + "/"),
                   let url = try store?.ensureProjectMyDoc(folder: project.folder, name: project.name) {
                    ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
                }
            } catch { report(error, title: "Couldn't Update Project") }
        }
    }

    /// Empty Trash: entries of notes that were in the Trash go.
    private func dropTrashedProjectEntries() {
        for project in snapshot.projects where project.entries.contains(where: { $0.target.hasPrefix(GroupID.trash + "/") }) {
            try? updateProjectFile(project.folder) { text, path in ProjectFile.droppingTrashed(in: text, path: path) }
        }
    }

    /// File › New Project… (⌥⌘N), the sidebar's “+”: `Projects/<name>/project.md`, selected once made.
    /// `adding` (a note's Add to Project ▸ New Project…) is listed in it right away.
    func newProject(adding notePath: String? = nil) {
        guard isUsable else { return }
        prompt = PromptRequest(title: "New Project", placeholder: "Project name", confirm: "Create") { [weak self] name in
            guard let self, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            self.perform(title: "Couldn't Create Project") { store in try store.createProject(name: name) } then: { folder in
                if let notePath { self.addNoteToProject(folder: folder, notePath: notePath) }
                if notePath == nil {
                    self.openProject(folder)
                    if self.usesPhoneStack { self.phoneShowList() }
                }
            }
        }
    }

    /// Rename… on a project: its folder and its title.
    func renameProject(_ project: Project) {
        prompt = PromptRequest(title: "Rename Project", initial: project.name, placeholder: "Project name", confirm: "Rename") { [weak self] name in
            guard let self, !name.trimmingCharacters(in: .whitespaces).isEmpty, name != project.name else { return }
            self.perform(title: "Couldn't Rename Project") { store -> String in
                let folder = try store.renameGroup(project.folder, to: name)
                let title = (folder as NSString).lastPathComponent
                var renamed: String?
                if let url = try store.updateFile(ProjectFile.path(folder: folder), transform: { text in
                    renamed = text.map { ProjectFile.renamed(title, in: $0) }
                    return renamed
                }) {
                    self.ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
                }
                if let renamed, let url = try store.syncProjectClaudeFile(folder, generated: Project(folder: folder, text: renamed).claudeFile) {
                    self.ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
                }
                return folder
            } didPerform: { folder in
                self.projectGranolaFolders.cancel(project.folder)
                self.remapConnection(from: project.folder, to: folder, descendants: true)
            } then: { folder in
                if self.scope == .project(project.folder) { self.scope = .project(folder) }
                if self.showsProject == project.folder { self.showsProject = folder }
            }
        }
    }

    /// Move to Trash on a project: its folder (`project.md` and its files) goes to the Trash; the
    /// notes it lists stay where they are.
    func trashProject(_ project: Project) {
        perform(title: "Couldn't Move to Trash") { store in try store.trashGroup(project.folder) } didPerform: { _ in
            self.projectGranolaFolders.cancel(project.folder)
        } then: { _ in
            if self.showsProject == project.folder { self.closeProject() }
            if self.scope == .project(project.folder) { self.scope = .all }
        }
    }

    /// A library file's URL (a project's PDF), nil when it escapes the library.
    func libraryFileURL(_ path: String) -> URL? { store?.anyURL(path) }

    /// A library file EC Pad itself just wrote (a saved PDF), so its change isn't read as another device's.
    func recordOwnWrite(_ path: String) {
        guard let url = store?.anyURL(path) else { return }
        ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
    }

    /// A note EC Pad changed on disk outside the editor (highlights saved into it): its bytes are
    /// listed at once (a scan that started before is dropped, never restored over them), the write
    /// is our own, its history keeps the version as an edit would, and the open note reloads.
    func noteWrittenOutsideEditor(_ path: String, content: String) {
        guard let store else { return }
        if let meta = store.metadata(path, content: content), snapshot.upsert(meta, replacing: path) {
            refreshGeneration += 1
            libraryContentRevision &+= 1
        } else {
            scheduleRefresh()
        }
        recordOwnWrite(path)
        recordHistory(path: path, text: content, reason: .edit)
        reconcileOpenSheet()
    }

    /// A project's file, a PDF kept in a library folder (Save PDF to…), or a picture with no folder.
    func projectFileMetadata(_ path: String) -> Project.File? {
        snapshot.projects.lazy.flatMap(\.files).first { $0.path == path }
            ?? snapshot.folderPDFs.first { $0.path == path }
            ?? snapshot.noFolderPictures.first { $0.path == path }
    }

    #if os(macOS)
    /// The migration ran (or found its marker) for the open library.
    @ObservationIgnored private var projectMigrationChecked = false

    /// The library's migration marker, beside its Claude-written ledger (Application Support).
    private var projectMigrationURL: URL? {
        libraryURL.map { claudeNotesURL($0).deletingLastPathComponent().appendingPathComponent(ProjectMigration.markerName) }
    }

    /// Once per library (Mac), after its first scan: each top-level folder EC Pad used as a project
    /// (its container note with `## Material`) also becomes `Projects/<name>/project.md`, listing
    /// the folder's notes and the Material items; the container note goes to the Trash; the folder
    /// and its notes stay as they are. A saved project draft follows. Counts are logged; a marker
    /// keeps it from running again.
    func migrateProjectFolders() {
        guard !projectMigrationChecked, hasLibrary, let store, let marker = projectMigrationURL else { return }
        projectMigrationChecked = true
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        let plans = ProjectMigration.plans(snapshot)
        // Nothing to migrate (no container note): no marker either; the check is a look at the snapshot.
        guard !plans.isEmpty else { return }
        var made = 0, listed = 0, trashed = 0, failed = 0
        for plan in plans {
            let name = (plan.folder as NSString).lastPathComponent
            do {
                let folder: String
                if let existing = snapshot.projects.first(where: { $0.name == name }) { folder = existing.folder } else {
                    folder = try store.createProject(name: name)
                    made += 1
                }
                let path = ProjectFile.path(folder: folder)
                var written: String?
                if let url = try store.updateFile(path, transform: { current in
                    let next = ProjectMigration.projectText(plan, name: name, existing: current, path: path)
                    written = next
                    return next == current ? nil : next
                }) { ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url)) }
                if let written, let url = try store.syncProjectClaudeFile(folder, generated: Project(folder: folder, text: written).claudeFile) {
                    ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
                }
                listed += plan.items.count
                migrateDraftSession(from: plan.folder, container: plan.container, to: folder)
                if openSheet?.path == plan.container { flushSave(); closeSheet() }
                let trashedPath = try store.trashSheet(plan.container, movedImage: recordImageMove)
                remapConnection(from: plan.container, to: trashedPath)
                suspendConnection(path: trashedPath)
                trashed += 1
            } catch {
                failed += 1
                let e = error as NSError
                ProjectMigration.log.error("Project migration: a folder failed (\(e.domain, privacy: .public) \(e.code, privacy: .public)).")
            }
        }
        if failed == 0 {
            let record = ["projects": made, "listed": listed, "trashed": trashed]
            do {
                try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]).write(to: marker, options: .atomic)
            } catch { ProjectMigration.log.error("Project migration: the marker could not be written.") }
        }
        ProjectMigration.log.notice("Project migration: \(plans.count, privacy: .public) folders, \(made, privacy: .public) projects made, \(listed, privacy: .public) items listed, \(trashed, privacy: .public) container notes trashed, \(failed, privacy: .public) failed.")
        scheduleRefresh()
    }

    /// Container notes that could not be folded this session (not retried on every scan).
    @ObservationIgnored private var foldFailures = Set<String>()

    /// EC Pad's container note came back in a migrated folder (the iPhone's build 75 saved it again,
    /// or iCloud kept a copy of it; the scan already hides it): its Material is listed in the
    /// project of the folder's name (idempotent: `ProjectFile.adding` skips listed targets) and the
    /// note goes to the Trash again. Mac only, after the migration; counts logged.
    func foldReturnedContainers() {
        guard hasLibrary, let store else { return }
        let returned = snapshot.returnedContainers.filter { !foldFailures.contains($0.path) }
        guard !returned.isEmpty else { return }
        var listed = 0, trashed = 0, failed = 0
        for container in returned {
            // The project made from this folder (not an iCloud copy of it with the same title).
            guard let project = snapshot.projects.first(where: { ($0.folder as NSString).lastPathComponent == container.group })
                    ?? snapshot.projects.first(where: { $0.name == container.group }) else { continue }
            do {
                let path = project.filePath
                let items = ProjectMigration.materialItems(path: container.path, text: container.content, folder: container.group, sheets: snapshot.sheets)
                let plan = ProjectMigration.Plan(folder: container.group, container: container.path, items: items)
                if let url = try store.updateFile(path, transform: { current in
                    let next = ProjectMigration.projectText(plan, name: project.name, existing: current, path: path)
                    if next != current { listed += ProjectFile.parse(next, path: path).entries.count - ProjectFile.parse(current ?? "", path: path).entries.count }
                    return next == current ? nil : next
                }) { ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url)) }
                if openSheet?.path == container.path { flushSave(); closeSheet() }
                let trashedPath = try store.trashSheet(container.path, movedImage: recordImageMove)
                remapConnection(from: container.path, to: trashedPath)
                suspendConnection(path: trashedPath)
                trashed += 1
            } catch {
                failed += 1
                foldFailures.insert(container.path)
                let e = error as NSError
                ProjectMigration.log.error("Returned container: a note failed (\(e.domain, privacy: .public) \(e.code, privacy: .public)).")
            }
        }
        ProjectMigration.log.notice("Returned containers: \(returned.count, privacy: .public) found, \(listed, privacy: .public) items listed, \(trashed, privacy: .public) trashed, \(failed, privacy: .public) failed.")
        if trashed > 0 { scheduleRefresh() }
    }

    /// A saved draft of the old folder project (keyed on the folder) is kept under the new project.
    private func migrateDraftSession(from old: String, container: String, to folder: String) {
        guard let root = draftsRoot else { return }
        let oldID = DraftStore.id(sourcePath: "", projectPath: old)
        guard let saved = DraftStore.load(oldID, in: root) else { return }
        var session = saved.session
        session.projectPath = folder
        if session.sourcePath == container || !(snapshot.sheets.contains { $0.path == session.sourcePath }) {
            session.sourcePath = ProjectFile.path(folder: folder)
        }
        session.id = DraftStore.id(sourcePath: session.sourcePath, projectPath: folder)
        do {
            try DraftStore.save(session, text: saved.text, in: root)
            DraftStore.remove(oldID, in: root)
        } catch { ProjectMigration.log.error("Project migration: a saved draft could not be moved.") }
    }
    #endif

    /// Where Move to Folder can put a note: every folder the owner sees (“No Folder” first is the menu's).
    var moveTargets: [GroupNode] { allFolders }

    /// Shows the Draft pane for the shown project page, else the open note; a session about another
    /// note or project is put away (its draft stays on disk) and this one's saved draft, if any,
    /// comes back: the note's own, else its project's. The pane's editor reloads from the draft file.
    func openDraftPane() {
        guard canDraft, let path = showsProject.map(ProjectFile.path(folder:)) ?? openSheet?.path else { return }
        if live.isOpen { saveLiveFile(); live.close() }
        if sideWritingMode == .beside { flushBesideSave() }
        sideWritingMode = .draft
        let ofProject = draft.projectPath.map { showsProject == $0 || isInProject(path, $0) } ?? false
        if draft.isPolish || (!draft.concerns(path) && !ofProject) {
            flushDraftSave()
            draft.reset()
            restoreDraftSession(for: path)
        }
        reloadDraftEditor()
        showsDraftPane = true
    }

    /// The saved draft for `path` (a note, or the project page's `project.md`): the note's own
    /// session, else its project's. Reopening it keeps it from being pruned.
    private func restoreDraftSession(for path: String) {
        guard let root = draftsRoot else { return }
        var ids: [String] = []
        if showsProject == nil { ids.append(DraftStore.id(sourcePath: path, projectPath: nil)) }
        if let project = showsProject ?? projectFolder(of: path)?.folder { ids.append(DraftStore.id(sourcePath: path, projectPath: project)) }
        for id in ids {
            guard let saved = DraftStore.load(id, in: root) else { continue }
            draft.restore(saved.session, draft: saved.text)
            saveDraftFile(saved.text)
            return
        }
    }

    // MARK: Polish (the note's Claude button; Mac)

    /// The note's “Claude” button: the Draft pane on Polish. Claude (the thinking model) reads the
    /// note and the notes it links to and asks 3–6 questions; the writer answers (or skips) them,
    /// then “Write the polished version” streams the document into the pane like a draft. A Polish
    /// session this note already has (in the pane, or saved) comes back as it was.
    func polishWithClaude() {
        guard canDraft, showsProject == nil, let path = openSheet?.path else { return }
        if live.isOpen { saveLiveFile(); live.close() }
        if sideWritingMode == .beside { flushBesideSave() }
        sideWritingMode = .draft
        flushSave()
        if !(draft.isPolish && draft.sourcePath == path) {
            flushDraftSave()
            draft.reset()
            if let root = draftsRoot, let saved = DraftStore.load(DraftStore.polishID(sourcePath: path), in: root) {
                draft.restore(saved.session, draft: saved.text)
            }
        }
        reloadDraftEditor()
        showsDraftPane = true
        guard draftPaneVisible, !draft.isPolish else { return }
        startPolish(path)
    }

    /// The Claude button works: a writable note is open (not a project page) and nothing is being drafted.
    var canPolish: Bool { canDraft && showsProject == nil && openSheet != nil && !draft.isWorking && !draft.isPreparing }
    var canOpenClaudePane: Bool { isUsable && openSheet != nil && showsProject == nil && !isFocus && !showsPage }

    /// The controller of the page's mode (Analyze or Synthesize).
    var noteWork: NoteAnalysisController { libraryAI.noteWork(analysisMode) }

    /// The open note's result of `mode` is running or holds text.
    func openNoteHas(_ mode: NoteAnalysisMode) -> Bool {
        let work = libraryAI.noteWork(mode)
        guard let path = openSheet?.path, work.sourcePath == path else { return false }
        return work.isWorking || !work.text.isEmpty
    }

    /// The open note's analysis or synthesis is running or holds text (the ✦ Claude button brings it back).
    var openNoteHasAnalysis: Bool { openNoteResultMode != nil }

    /// The result the pane comes back to: the page's mode when the open note has one, else the other.
    var openNoteResultMode: NoteAnalysisMode? {
        let other: NoteAnalysisMode = analysisMode == .analyze ? .synthesize : .analyze
        return [analysisMode, other].first(where: openNoteHas)
    }

    /// The Analysis page shows the open note's result of its mode (streaming, finished, stopped, or
    /// brought back after a relaunch); another note's stays in memory and is not shown here.
    var showsAnalysisResult: Bool {
        let analysis = noteWork
        return analysis.sourcePath != nil && analysis.sourcePath == openSheet?.path && analysis.hasText
    }

    /// Opens the page of `mode` (the home's Analyze and Synthesize): the Mac's pane, or the
    /// full-screen page over the Claude tab on iPhone and iPad.
    func openNoteAnalysis(_ mode: NoteAnalysisMode) {
        #if os(macOS)
        openClaudePane(mode == .analyze ? .analysis : .synthesis)
        #else
        guard openSheet != nil else { return }
        analysisMode = mode
        showPhoneAnalysis = true
        #endif
    }

    /// iPhone and iPad: the Analysis or Synthesis page shows full screen over the note's Claude sheet.
    var showPhoneAnalysis = false
    /// iPhone and iPad: Debate shows full screen over the note's Claude sheet.
    var showPhoneDebate = false
    /// Selection-driven Highlight / Remove Highlight state inside the Debate transcript editor.
    var debateHighlightAction: DebateHighlightAction = .none
    /// Which view DebatePane is showing (Debate transcript vs. generated Conclusion Doc).
    var debateTab: DebatePaneTab = .debate
    @ObservationIgnored lazy var debateEditor: EditorController = makeDebateEditor(title: "Debate", interactiveHighlights: true)
    @ObservationIgnored lazy var debateConclusionEditor: EditorController = makeDebateEditor(title: "Conclusion Doc", interactiveHighlights: false)
    @ObservationIgnored var debateShownRun: Int?
    @ObservationIgnored var debateConclusionShownRun: Int?

    /// The ✦ Claude control opens the pane on its home (Claude's read of the note; no request beyond
    /// that reading), or on the open note's analysis, synthesis, or debate while it runs or holds
    /// text; a mode opens that workflow in the same pane, with “‹ Claude” back to the home.
    func openClaudePane(_ mode: ClaudePaneMode? = nil) {
        var requested = mode ?? .reading
        if mode == nil {
            if let result = openNoteResultMode {
                requested = result == .analyze ? .analysis : .synthesis
            } else if openNoteHasDebate {
                requested = .debate
            }
        }
        // The pane covers the note panel without turning it off: closing the pane brings it back.
        switch requested {
        case .polish:
            polishWithClaude()
        case .draft:
            openDraftPane()
        case .live:
            openLiveVersion()
        case .margins, .analysis, .synthesis, .debate, .reading:
            guard canOpenClaudePane else { return }
            if sideWritingMode == .beside { flushBesideSave() }
            if sideWritingMode == .live { saveLiveFile(); live.pause(.user) }
            if sideWritingMode == .draft { flushDraftSave() }
            if requested == .analysis { analysisMode = .analyze }
            if requested == .synthesis { analysisMode = .synthesize }
            sideWritingMode = switch requested {
            case .analysis, .synthesis: .analysis
            case .debate: .debate
            case .margins: .margins
            default: .reading
            }
            showsDraftPane = true
        }
    }

    /// Asks Claude to read the note again (a new Polish session; the old questions go).
    func startPolish(_ path: String) {
        guard canDraft, let text = openSheet?.path == path ? editor.text : (try? store?.read(path))?.content,
              let note = noteDraftMaterial(path) else { return }
        draftEditorLoad("", editable: false)
        let blocks = MarginParagraphs.blocks(NoteImages.promptText(text), path: path)
        draft.beginPolish(sourcePath: path, title: note.title, blocks: blocks, linked: note.linked, material: note.material,
                          label: "“\(note.title.isEmpty ? "Untitled" : note.title)”")
    }

    /// Polish, step 3: the note as it reads now, Claude's read and the answers go to the thinking model.
    func writePolishedVersion() {
        guard canDraft, draft.isPolish, let path = draft.sourcePath, let note = noteDraftMaterial(path) else { return }
        flushSave()
        polishSaveTask?.cancel()
        draftEditorLoad("", editable: false)
        draft.writePolished(material: note.material)
    }

    /// Polish's reading arrived or an answer changed: the session file follows after a pause.
    private func polishChanged() {
        polishSaveTask?.cancel()
        polishSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            self.saveDraftFile(self.draft.turns.isEmpty ? "" : self.draftEditor.text)
        }
    }

    /// Writes Polish's answers now (closing the pane, quitting, another note).
    func flushPolishSave() {
        guard let task = polishSaveTask else { return }
        task.cancel()
        polishSaveTask = nil
        if draft.isPolish { saveDraftFile(draft.turns.isEmpty ? "" : draftEditor.text) }
    }

    @ObservationIgnored private var polishSaveTask: Task<Void, Never>?

    /// The Claude pane (Polish · Draft · Analysis · Live · Margin Notes) is on screen, not Open
    /// Beside, History or a markup review in the same column.
    var isClaudePaneVisible: Bool { draftPaneVisible && [.reading, .draft, .analysis, .debate, .live, .margins].contains(sideWritingMode) }

    /// The ✦ Claude button: opens the Claude pane, or closes it (as its ×) when it shows.
    func toggleClaudePane() {
        if isClaudePaneVisible { closeDraftPane() } else { openClaudePane() }
    }

    /// The note panel (Contents · Reading) is on screen (Mac): asked for, a note in the detail, and
    /// no side pane covering it.
    var isNotePanelShown: Bool {
        notePanelVisible && !draftPaneVisible && !isFocus && openSheet != nil && !showsPage && showsProject == nil && projectPreview == nil
    }

    /// View › Show/Hide Note Panel (⌥⌘I) and the note's “…” can act.
    var canToggleNotePanel: Bool { isUsable && openSheet != nil && !isFocus }

    /// View › Show/Hide Note Panel (⌥⌘I), the note's “…”: hides the panel when it shows; else shows
    /// it, putting away the side pane that covers it.
    func toggleNotePanel() {
        guard canToggleNotePanel else { return }
        if isNotePanelShown { notePanelVisible = false; return }
        if draftPaneVisible { closeDraftPane() }
        notePanelVisible = true
    }

    /// ⇧⌘D, File › Write It Up…, the note's “…”: shows the pane, or closes it when it shows.
    func toggleDraftPane() {
        if draftPaneVisible { closeDraftPane() } else { openDraftPane() }
    }

    /// The pane's ×: saved, hidden; the draft stays (on disk) for the next ⇧⌘D.
    func closeDraftPane() {
        flushDraftSave()
        if sideWritingMode == .live {
            saveLiveFile()
            live.pause(.user)
        }
        if sideWritingMode == .beside { flushBesideSave() }
        showsDraftPane = false
    }

    // MARK: Open Beside

    /// Opens a second editable note in the shared right-hand pane: a library note, a project's
    /// Claude Code note, or a project's Highlights page (saved in place like the left editor's).
    /// Draft, Polish and Live are only put away: their controllers/session files remain available when reopened.
    func openBeside(_ path: String) {
        guard isUsable, canOpenBeside, path != openSheet?.path,
              liveNote(path) != nil || projectPageDocument(path) != nil, let store else { return }
        flushBesideSave()
        if sideWritingMode == .draft { flushDraftSave() }
        if live.isOpen { saveLiveFile(); live.close() }
        do {
            let (content, mtime) = try store.read(path)
            besidePath = path
            besidePDF = nil
            besideDocument = nil
            besideDirty = false
            besideSynced = SyncedFile(text: content, mtime: mtime)
            besideEditor.imageFolder = store.fileURL(path)?.deletingLastPathComponent()
            besideEditor.load(content, editable: true)
            loadBesideHandwriting()
            showNoteMarkupInk()
            sideWritingMode = .beside
            showsDraftPane = true
            besideOpened()
        } catch { report(error, title: "Couldn't Open Note Beside") }
    }

    /// Two notes side by side need a wide window: the Mac always, iOS at regular width (iPad, the
    /// iPhone Duo unfolded). The iPhone's stack (the Duo folded) never offers it.
    var canOpenBeside: Bool {
        #if os(macOS)
        true
        #else
        !usesPhoneStack
        #endif
    }

    /// iOS: the sidebar and list step aside so the two documents share the detail's width (the
    /// sidebar button brings them back), and the phone's Note | Live page goes with Live.
    private func besideOpened() {
        #if os(iOS)
        phoneShowsLiveVersion = false
        setDrawer(open: false)
        #endif
    }

    /// Project PDFs are the one non-note artifact allowed in Open Beside; links and other files
    /// retain their ordinary preview behavior and never acquire note menu actions.
    func openBesidePDF(_ item: ProjectItem) {
        guard item.type == .file, item.state == .live,
              (item.target as NSString).pathExtension.lowercased() == "pdf",
              canOpenBeside, libraryFileURL(item.target) != nil else { return }
        flushBesideSave()
        if sideWritingMode == .draft { flushDraftSave() }
        if live.isOpen { saveLiveFile(); live.close() }
        besidePath = nil
        besidePDF = item
        besideDocument = nil
        besideEditor.load("", editable: false)
        sideWritingMode = .beside
        showsDraftPane = true
        besideOpened()
    }

    func closeBeside() {
        flushBesideSave()
        besidePath = nil
        besidePDF = nil
        besideDocument = nil
        besideEditor.load("", editable: false)
        if sideWritingMode == .beside { showsDraftPane = false }
    }

    /// Exchange the two note documents without copying text between editors.
    func swapBeside() {
        guard let left = openSheet?.path, let right = besidePath, left != right else { return }
        flushSave()
        flushBesideSave()
        besidePath = nil
        besidePDF = nil
        besideDocument = nil
        showsDraftPane = false
        selectedSheet = right
        openBeside(left)
    }

    /// Opens the project's AI Doc read-only beside the left document (its text is the scan's); its
    /// pictures resolve against its own folder. Never the document already shown on the left.
    func openBesideDocument(_ item: ProjectItem) {
        guard isUsable, canOpenBeside, item.type == .synthesis, projectPreview?.target != item.target,
              let text = besideDocumentText(item), let store else { return }
        flushBesideSave()
        if sideWritingMode == .draft { flushDraftSave() }
        if live.isOpen { saveLiveFile(); live.close() }
        besidePath = nil
        besidePDF = nil
        besideDocument = item
        besideDirty = false
        besideEditor.imageFolder = store.fileURL(item.target)?.deletingLastPathComponent()
        besideEditor.load(text, editable: false)
        sideWritingMode = .beside
        showsDraftPane = true
        besideOpened()
    }

    /// What the beside editor shows for a project document (nil: not read yet or still in iCloud).
    private func besideDocumentText(_ item: ProjectItem) -> String? {
        guard let note = snapshot.projectDocuments[item.target], note.contentAvailable else { return nil }
        return ClaudeText.displayQuotes(note.content)
    }

    /// A read-only document beside changed on disk (Claude wrote a new version): the editor follows.
    func reloadBesideDocument() {
        guard let item = besideDocument, let text = besideDocumentText(item), besideEditor.text != text else { return }
        besideEditor.load(text, editable: false)
    }

    /// The muted line after the beside title: whose the read-only AI Doc is.
    var besideDetail: String? { besideDocument == nil ? nil : "Written by Claude · read-only" }

    /// A project's My Doc beside whatever is open (nothing open: it opens as usual, on the left).
    func openProjectMyDocBeside(_ folder: String) {
        guard let doc = projectMyDoc(folder) else { return }
        if openSheet == nil && projectPreview == nil { openProjectMyDoc(folder) } else { openBeside(doc.path) }
    }

    /// The project's AI Doc beside whatever is open (nothing open: it opens as usual, on the left).
    func openProjectSynthesisBeside(_ folder: String) {
        guard let project = project(folder), project.hasSynthesis else { return }
        if openSheet == nil && projectPreview == nil { openProjectSynthesis(folder); return }
        openBesideDocument(ProjectItem(type: .synthesis, title: "AI Doc", target: project.synthesisPath, subtitle: project.name))
    }

    /// ⌥⌘O acts on the selected note, or on the selected project PDF.
    func openSelectedBeside() {
        if let item = projectPreview, item.type == .file,
           (item.target as NSString).pathExtension.lowercased() == "pdf" { openBesidePDF(item) }
        else if let path = selectedSheet { openBeside(path) }
    }

    var canOpenSelectedBeside: Bool {
        guard canOpenBeside else { return false }
        if let item = projectPreview {
            return item.type == .file && (item.target as NSString).pathExtension.lowercased() == "pdf"
        }
        return selectedSheet.map { $0 != openSheet?.path } ?? false
    }

    /// A context-menu Live action first makes that note the left document, then opens Live.
    func openLiveVersion(for path: String) {
        guard snapshot.sheets.contains(where: { $0.path == path && !$0.isTrashed }) else { return }
        openFromDrawer(path)
        openLiveVersion()
    }

    /// View › Live Version, the note's menu and the Claude split control: show the stored version
    /// immediately, then start a fresh request for the saved/current note.
    func openLiveVersion() {
        guard canFormat, showsProject == nil, let path = openSheet?.path else { return }
        if live.sourcePath == path, showsDraftPane {
            sideWritingMode = .live
            #if os(iOS)
            phoneShowsLiveVersion = true
            #endif
            return
        }
        flushSave()
        if sideWritingMode == .draft { flushDraftSave() }
        sideWritingMode = .live
        let stored = draftsRoot.flatMap { DraftStore.loadLive(DraftStore.liveID(sourcePath: path), in: $0) }
        live.open(path: path, note: editor.text, stored: stored)
        showsDraftPane = true
        #if os(iOS)
        phoneShowsLiveVersion = true
        #endif
    }

    var canOpenLiveVersion: Bool { canFormat && showsProject == nil && openSheet != nil }

    func pauseOrResumeLiveVersion() {
        if live.pauseReason == nil { live.pause(.user) } else { live.resume() }
    }

    func discardLiveVersion() {
        guard let path = live.sourcePath else { return }
        if let root = draftsRoot { DraftStore.remove(DraftStore.liveID(sourcePath: path), in: root) }
        live.close()
        showsDraftPane = false
        phoneShowsLiveVersion = false
        draftEditorLoad("", editable: false)
    }

    func copyLiveVersion() {
        guard !live.displayedText.isEmpty else { return }
        AppVersion.copy(live.displayedText)
    }

    /// Keep as Note follows Draft's Claude-written ledger path (`keepClaudeNote`); the source note is untouched.
    func keepLiveVersionAsNote() {
        guard isUsable, let store, let source = live.sourcePath,
              !live.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            let path = try keepClaudeNote(live.text, in: store, source: source,
                                          folder: (source as NSString).deletingLastPathComponent, project: nil,
                                          title: MarkdownText.titleFromContent(live.text) ?? "")
            copyDraftImages(live.text, toNote: path)
            discardLiveVersion()
            open(path)
            Task { await refresh() }
        } catch { report(error, title: "Couldn't Keep Live Version") }
    }

    /// Move the generated text into the ordinary editable Draft workflow without changing the note.
    func openLiveVersionInDraft() {
        guard let path = live.sourcePath, !live.text.isEmpty else { return }
        let text = live.text
        saveLiveFile()
        live.pause(.user)
        sideWritingMode = .draft
        draft.adopt(sourcePath: path, text: text, label: "“\(draftSourceTitle)”")
        draftEditorLoad(text, editable: true)
        saveDraftFile(text)
        showsDraftPane = true
    }

    private func saveLiveFile() {
        // Starts count even before the first successful response, so persist an empty document too.
        guard let root = draftsRoot, let session = live.storedSession() else { return }
        do { try DraftStore.saveLive(session, text: live.text, in: root) }
        catch { report(error, title: "Couldn't Save Live Version") }
    }

    private func placeLiveVersion(_ text: String, changed: [NSRange], streaming: Bool) {
        guard sideWritingMode == .live else { return }
        // A stream that only grew adds its new end; the reader's place and selection stay.
        if streaming, draftEditorAppend(text) { return }
        // Loading is deliberately read-only; Markdown markup stays hidden exactly as in a note.
        let viewport = streaming ? draftEditor.viewportAnchor() : nil
        draftEditorLoad(text, editable: false)
        if let viewport { draftEditor.restoreViewportAnchor(viewport) }
        if !streaming, !changed.isEmpty {
            draftEditor.flash(ranges: changed, color: Theme.standard.liveChanged, duration: 2)
            draftEditor.scroll(to: LiveScroll.targetLocation(source: editor.text, caret: editor.selection.location, live: text))
        }
    }

    /// The open note's title (the sheet names what a note-scoped draft reads).
    var draftSourceTitle: String {
        let path = draft.sourcePath ?? openSheet?.path
        guard let path else { return "" }
        let title = snapshot.sheets.first { $0.path == path }?.title ?? MarkdownText.titleFor(editor.text, filename: (path as NSString).lastPathComponent)
        return title.isEmpty ? "Untitled" : title
    }

    /// The project a draft can read: the shown project's, else the first one listing the open note.
    var draftProject: Project? {
        if let folder = showsProject { return project(folder) }
        return openSheet.flatMap { projectFolder(of: $0.path) }
    }

    /// The pane's subtitle for a project: “Deal” (3 notes, 1 file, 2 links). Notes Claude wrote are not material.
    func draftProjectLabel(_ folder: String) -> String {
        let notes = projectNotes(in: folder).filter { !isExcludedFromAI($0.path) }.count
        let entries = project(folder)?.entries ?? []
        let files = entries.filter { $0.type == .file }.count, links = entries.filter { $0.type == .link }.count
        func count(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        var parts = [count(notes, "note")]
        if files > 0 { parts.append(count(files, "file")) }
        if links > 0 { parts.append(count(links, "link")) }
        return "“\(project(folder)?.name ?? (folder as NSString).lastPathComponent)” (\(parts.joined(separator: ", ")))"
    }

    /// iPhone and iPad: Write It Up shows as a full-screen page over the note's Claude sheet.
    var showPhoneWriteUp = false

    /// Write It Up on iPhone and iPad: this note's draft session (a saved one comes back), on its page.
    func openPhoneWriteUp() {
        openDraftPane()
        guard showsDraftPane else { return }
        showPhoneWriteUp = true
    }

    /// The page's Close: the draft is saved for next time (as the Mac pane's ×).
    func closePhoneWriteUp() {
        closeDraftPane()
        showPhoneWriteUp = false
    }

    /// The page's Keep as Note: the draft becomes a note and opens; the page and the sheet go.
    func keepPhoneWriteUp() {
        guard canKeepDraft else { return }
        keepDraftAsNote()
        showPhoneWriteUp = false
        showNotePanelSheet = false
    }

    /// “Write it up” with nothing typed: the note as a clean document.
    static let writeUpBrief = "A clear, well-organized version of this note in my own voice. Keep every idea; add nothing I did not say."

    /// Starts the session with `brief`: the open note's saved text and the notes it links to, or
    /// (`.project`) everything the project lists; a kept project draft goes to the Inbox, listed in it.
    func startDraft(brief: String, scope: DraftScope = .note) {
        guard canDraft else { return }
        flushSave()
        draftEditorLoad("", editable: false)
        if case .project(let folder) = scope {
            startProjectDraft(brief: brief, folder: folder)
            return
        }
        guard let path = openSheet?.path, let note = noteDraftMaterial(path) else { return }
        draft.begin(sourcePath: path, material: note.material, brief: brief, label: "“\(note.title.isEmpty ? "Untitled" : note.title)”")
    }

    /// A note's material: its saved text (the editor's when it is open) and the library notes it
    /// links to, except notes Claude wrote. The note itself may be Claude's (drafting its own text again).
    private func noteDraftMaterial(_ path: String) -> (material: String, title: String, linked: [DraftSource])? {
        guard let text = openSheet?.path == path ? editor.text : (try? store?.read(path))?.content else { return nil }
        let title = MarkdownText.titleFor(text, filename: (path as NSString).lastPathComponent)
        let library = Set(snapshot.sheets.map(\.path))
        let linked = DraftEngine.linkedPaths(in: text, from: path, library: library).compactMap { linkedPath -> DraftSource? in
            guard !isExcludedFromAI(linkedPath), let sheet = snapshot.sheets.first(where: { $0.path == linkedPath }), sheet.contentAvailable else { return nil }
            return DraftSource(title: sheet.title.isEmpty ? (linkedPath as NSString).lastPathComponent : sheet.title,
                               text: NoteImages.promptText(sheet.content))
        }
        return (DraftEngine.material(note: NoteImages.promptText(text), title: title, linked: linked), title, linked)
    }

    /// A project draft: what it lists, the linked web pages read first (concurrently; one that
    /// fails is skipped and logged by host only).
    private func startProjectDraft(brief: String, folder: String) {
        guard !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !draft.isWorking else { return }
        // The open note when the project lists it, else `project.md`, so the session follows the project.
        let openPath = openSheet?.path
        let sourcePath = openPath.flatMap { isInProject($0, folder) ? $0 : nil } ?? ProjectFile.path(folder: folder)
        gatherProjectMaterial(folder) { [weak self] material, label in
            self?.draft.begin(sourcePath: sourcePath, material: material, brief: brief, label: label, targetFolder: GroupID.inbox, projectPath: folder)
        }
    }

    /// What a project gives Claude: the notes and meetings it lists (the open one's editor text),
    /// its files' text where readable (`ProjectFileText`: PDFs, text files; capped) and its web
    /// links. Notes Claude wrote are left out: they are not the owner's material.
    private func projectSources(_ folder: String) -> (notes: [DraftSource], files: [DraftSource], web: [ProjectWebLink]) {
        guard let project = project(folder) else { return ([], [], []) }
        let openPath = openSheet?.path
        let openText = editor.text
        let notes = projectNotes(in: folder).filter { $0.contentAvailable && !isExcludedFromAI($0.path) }.map { sheet in
            DraftSource(title: sheet.title.isEmpty ? (sheet.path as NSString).lastPathComponent : sheet.title,
                        text: NoteImages.promptText(sheet.path == openPath ? openText : sheet.content))
        }
        var files: [DraftSource] = []
        for entry in project.entries where entry.type == .file {
            guard let text = projectFileText(entry.target), !text.isEmpty else { continue }
            files.append(DraftSource(title: (entry.target as NSString).lastPathComponent, text: text))
        }
        let web = project.entries.filter { $0.type == .link && !GranolaMeetingLink.isMeeting($0.target) }
            .map { ProjectWebLink(url: $0.target, title: $0.title) }
        return (notes, files, web)
    }

    /// A file's text for Claude (`ProjectFileText`), cached by path, size and date: in memory and,
    /// extracted text, in Application Support (`Intelligence/<key>/projects/text/`).
    private func projectFileText(_ path: String) -> String? {
        guard let url = store?.anyURL(path) else { return nil }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let key = "\(path)|\(values?.fileSize ?? -1)|\(values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)"
        if let cached = fileTextCache[key] { return cached.isEmpty ? nil : cached }
        guard ProjectFileText.isReadable(url.lastPathComponent) else { fileTextCache[key] = ""; return nil }
        let directory = libraryAI.projectsDirectory?.appendingPathComponent("text", isDirectory: true)
        let text = store?.withAccess { ProjectFileText.cached(url, fingerprint: key, in: directory) }
        fileTextCache[key] = text ?? ""
        return text
    }
    @ObservationIgnored private var fileTextCache: [String: String] = [:]

    /// What the project box's answers read.
    func projectMaterial(_ folder: String) -> ProjectMaterial? {
        guard let project = project(folder) else { return nil }
        let sources = projectSources(folder)
        return ProjectMaterial(title: project.name, notes: sources.notes + sources.files, webLinks: sources.web)
    }

    /// Linked pages read this session, by address (the summary and the box reuse them; a draft reads afresh).
    @ObservationIgnored private var webPageCache: [String: WebPage] = [:]

    /// Reads `links` concurrently (from `webPageCache` when `cached`); one that fails is skipped
    /// and logged by host only. In order.
    func projectPages(_ links: [ProjectWebLink], cached: Bool = true) async -> [DraftPage] {
        let fetcher = webFetcher
        let known = cached ? webPageCache : [:]
        let fetched = await withTaskGroup(of: (Int, WebPage?).self) { group in
            for (index, link) in links.enumerated() {
                group.addTask {
                    // A meeting is not a page; a Google Docs, Sheets or Slides page is only Google's
                    // “enable JavaScript” notice, a Notion page only Notion's app shell.
                    guard !GranolaMeetingLink.isMeeting(link.url), GoogleWorkspaceLink(link.url) == nil,
                          NotionClient.pageID(fromLink: link.url) == nil else { return (index, nil) }
                    if let page = known[link.url] { return (index, page) }
                    guard let url = URL(string: link.url) else { return (index, nil) }
                    do { return (index, try await fetcher.page(url)) } catch {
                        Self.projectLog.notice("Skipped a linked page from \(url.host ?? "?", privacy: .public).")
                        return (index, nil)
                    }
                }
            }
            var pages = [WebPage?](repeating: nil, count: links.count)
            for await (index, page) in group { pages[index] = page }
            return pages
        }
        return zip(links, fetched).compactMap { link, page -> DraftPage? in
            guard let page, !page.text.isEmpty else { return nil }
            webPageCache[link.url] = page
            return DraftPage(url: link.url, title: page.title ?? link.title, text: page.text)
        }
    }

    /// A project's material (its notes, the notes and meetings they link to, then the linked web
    /// pages, fetched first) and its label, handed to `deliver` unless the preparation was stopped.
    private func gatherProjectMaterial(_ folder: String, then deliver: @escaping (_ material: String, _ label: String) -> Void) {
        let sources = projectSources(folder)
        let notes = sources.notes + sources.files
        let label = draftProjectLabel(folder)
        guard !sources.web.isEmpty else { deliver(DraftEngine.material(notes: notes), label); return }
        let token = draft.beginPreparing(pages: sources.web.count)
        let web = sources.web
        draftPreparation = Task { [weak self] in
            guard let pages = await self?.projectPages(web, cached: false) else { return }
            guard let self, self.draft.isPreparing(token) else { return }
            deliver(DraftEngine.material(notes: notes, pages: pages), label)
        }
    }

    // MARK: The project box (2026-10-16): ask Claude about the project, or add a link, note or meeting

    /// The box's text (kept here so dictation can fill it).
    var projectBoxText = ""
    /// Dictation into the box and the Claude tab's field (on the device, live).
    let dictation: DictationController
    /// The linked pages are being read before an answer.
    private(set) var isPreparingProjectAnswer = false
    /// The answer's material being gathered (tests await it).
    @ObservationIgnored private(set) var projectAskTask: Task<Void, Never>?
    /// What the box's answers read: the project and its material, gathered when a question is asked.
    @ObservationIgnored private var projectAskContext = ProjectContext(title: "", material: "")
    /// The project `projectAskContext` was gathered for (nil: none yet this session).
    @ObservationIgnored private var projectAskFolder: String?
    /// The title of the note the last answer was saved as (the box says so), until the next question.
    private(set) var savedProjectAnswer: String?

    /// What the typed text can do on `folder`'s page (`ProjectBox.suggestions`).
    func projectBoxSuggestions(_ folder: String) -> [ProjectBoxSuggestion] {
        let linked = Set(project(folder)?.entries.map(\.target) ?? [])
        let meetings = granola.ledger.linkable.map { ProjectBox.Meeting(path: $0.entry.path, title: $0.entry.title, date: $0.entry.date) }
        #if os(macOS)
        let canDraft = self.canDraft
        #else
        let canDraft = false
        #endif
        return ProjectBox.suggestions(for: projectBoxText, notes: snapshot.sheets, meetings: meetings, folder: folder,
                                      linked: linked, canDraft: canDraft)
    }

    /// A suggestion was chosen (Return or a click): it runs and the box empties. The pickers are the view's.
    func runProjectBox(_ suggestion: ProjectBoxSuggestion, folder: String) {
        guard isUsable else { return }
        switch suggestion.action {
        case .addLink(let url): addWebLink(folder: folder, urlString: url)
        case .addNote(let path): addNoteToProject(folder: folder, notePath: path)
        case .addMeeting(let path):
            guard let entry = granola.ledger.linkable.first(where: { $0.entry.path == path })?.entry else { return }
            addMeetingToProject(folder: folder, entry: entry)
        case .ask(let text):
            // The answer shows in the overview beside the list (under the box on the iPhone).
            projectPreview = nil
            if showsProject != folder && scope == .project(folder) { showsProject = folder }
            askProject(text, folder: folder)
        case .draft(let brief): draftFromBox(brief, folder: folder)
        case .browseNotes, .browseMeetings: return
        }
        projectBoxText = ""
    }

    /// Esc in the box: stops an answer in progress, else clears the text. False when there was nothing to do.
    @discardableResult
    func projectBoxEscape(folder: String) -> Bool {
        if dictation.isListening(.projectBox) {
            Task { await dictation.cancel() }
            return true
        }
        let exchange = libraryAI.projectExchange
        if exchange.isAnswering && exchange.path == folder {
            exchange.cancel()
            return true
        }
        guard !projectBoxText.isEmpty else { return false }
        projectBoxText = ""
        return true
    }

    /// Asks Claude about the project (the thinking model, persona voice): the material as Draft
    /// with Claude reads it, linked pages read first (reused this session), then the answer streams
    /// into the block under the box. A follow-up continues the exchange, kept per project
    /// (`ReadingExchange.store`).
    func askProject(_ text: String, folder: String) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isUsable, !question.isEmpty, !libraryAI.projectExchange.isAnswering else { return }
        withProjectAskMaterial(folder) { [weak self] in self?.libraryAI.projectExchange.ask(question, path: folder) }
    }

    /// Ask Again: the block's question once more, with the material it was asked with (gathered
    /// again when the answer came back from an earlier session, `projectAskFolder`).
    func askProjectAgain() {
        guard isUsable, let folder = libraryAI.projectExchange.path, folder == showsProject || folder == scope.projectPath,
              !libraryAI.projectExchange.isAnswering else { return }
        guard projectAskFolder != folder else {
            savedProjectAnswer = nil
            libraryAI.projectExchange.askAgain()
            return
        }
        withProjectAskMaterial(folder) { [weak self] in self?.libraryAI.projectExchange.askAgain() }
    }

    /// The project's material, its linked pages read first, becomes what the box's answers read
    /// (`projectAskContext`); then `ask`.
    private func withProjectAskMaterial(_ folder: String, then ask: @escaping @MainActor () -> Void) {
        guard let material = projectMaterial(folder) else { return }
        flushSave()
        savedProjectAnswer = nil
        projectAskTask?.cancel()
        isPreparingProjectAnswer = !material.webLinks.isEmpty
        projectAskTask = Task { [weak self] in
            let pages = await self?.projectPages(material.webLinks) ?? []
            guard let self, !Task.isCancelled else { return }
            self.isPreparingProjectAnswer = false
            self.projectAskContext = ProjectContext(title: material.title, material: DraftEngine.material(notes: material.notes, pages: pages))
            self.projectAskFolder = folder
            ask()
        }
    }

    /// A project's answers are on screen (its page, the iPhone's box): its saved answer comes back.
    func projectAnswersShown(_ folder: String) {
        libraryAI.projectExchange.show(path: folder)
    }

    /// The box's answer is finished and belongs to the page shown.
    var canSaveProjectAnswer: Bool {
        let exchange = libraryAI.projectExchange
        guard let folder = exchange.path, folder == showsProject || folder == scope.projectPath else { return false }
        return isUsable && project(folder) != nil && exchange.question != nil && exchange.answer != nil && !exchange.isAnswering
    }

    /// Keep as Note: a new note in the project, titled by the question, holding the answer, marked
    /// as written by Claude (so it is listed under Drafts and read as Claude's, not the owner's).
    func saveProjectAnswerAsNote() {
        guard canSaveProjectAnswer, let store, let folder = libraryAI.projectExchange.path,
              let question = libraryAI.projectExchange.question, let answer = libraryAI.projectExchange.answer else { return }
        let title = ReadingEngine.clipped(ReadingEngine.flat(question), to: 80)
        do {
            _ = try keepClaudeNote("# \(title)\n\n\(answer.trimmingCharacters(in: .whitespacesAndNewlines))\n", in: store,
                                   source: ProjectFile.path(folder: folder), folder: GroupID.inbox, project: folder, title: title)
            savedProjectAnswer = title
            Task { await refresh() }
        } catch { report(error, title: "Couldn't Save Answer") }
    }

    /// Write It Up from the box's answer: the Draft pane on the project, the question as the brief.
    func draftFromProjectAnswer() {
        guard let folder = libraryAI.projectExchange.path, let question = libraryAI.projectExchange.question else { return }
        draftFromBox(question, folder: folder)
    }

    /// “Draft: …” in the box: a fresh Draft pane on the project with `brief`, started at once.
    func draftFromBox(_ brief: String, folder: String) {
        newProjectDraft(folder)
        guard draftPaneVisible else { return }
        startDraft(brief: brief, scope: .project(folder))
    }

    /// The Draft pane on `folder` with an empty brief, focused (the project's saved draft stays on
    /// disk until a new document replaces it).
    func newProjectDraft(_ folder: String) {
        guard canDraft, showsProject == folder || scope.projectPath == folder else { return }
        flushDraftSave()
        draft.reset()
        draftEditorLoad("", editable: false)
        showsDraftPane = true
        focusDraftBrief &+= 1
    }

    /// Bumped to put the keyboard in the Draft pane's brief (the pane may already be showing).
    var focusDraftBrief = 0

    // MARK: The project page's Drafts and Material (2026-10-16)

    /// The project's list (`ProjectItems`): notes from any folder, meetings, links, files and voice
    /// notes, in the project's order (`projectSort`); the notes Claude wrote are its Drafts instead.
    /// Memoized per project (2026-11-14): the catalog, every sidebar row, the project page and its
    /// cards ask for it on each redraw, and an autosave built every project's list several times.
    /// The key holds every value the build reads (`ProjectItemsKey`), read again on each call, so a
    /// change to any of them rebuilds the list and a view keeps observing all of them.
    func projectItems(_ folder: String) -> [ProjectItem] { projectItems(folder, memoized: true) }

    #if DEBUG
    /// Tests: the list built afresh, to compare with the memoized one after each kind of change.
    func projectItemsUncached(_ folder: String) -> [ProjectItem] { projectItems(folder, memoized: false) }
    #endif

    private func projectItems(_ folder: String, memoized: Bool) -> [ProjectItem] {
        guard let project = project(folder) else { return [] }
        let index = sheetIndex
        let visible = pendingRemovals.isEmpty ? index.live : index.live.filter { !pendingRemovals.contains($0.key) }
        let resolvedMyDoc = ProjectMasterDocs.myDocPath(project: project, livePaths: index.livePaths)
        let meetingDates = granolaMeetingDates
        let claude = claudeWrittenPaths, voice = voiceNotePaths, kinds = libraryAI.projectKinds.kinds
        let unfindable = granola.unfindableMeetingLinks
        let documents = snapshot.projectDocuments
        let targets = project.entries.map(\.target) + project.files.map(\.path) + project.claudeNotes.map(\.path)
        let added = projectOrder.added(folder)
        let key = ProjectItemsKey(
            project: project,
            targets: targets.map { target in
                let path = JournalPassages.split(target).path
                return ProjectItemsKey.Target(
                    sheet: visible[target], trashed: index.trash[target], document: documents[target],
                    passageSheet: path == target ? nil : visible[path], passageTrashed: path == target ? nil : index.trash[path],
                    claude: claude.contains(target), voice: voice.contains(target), kind: kinds[target],
                    tags: libraryAI.projectTags.tags(folder: folder, target: target), meeting: meetingDates[target],
                    unfindable: unfindable.contains(target), pending: pendingRemovals.contains(path))
            },
            hasKey: granola.hasKey, sort: projectOrder.sort(folder), added: added,
            // Read only for an item with no recorded Date Added (`ProjectItems.addedDates`).
            now: added.map { added in targets.contains { added[$0] == nil } } ?? true ? projectOrderNow : nil,
            myDoc: resolvedMyDoc, timeZone: TimeZone.current)
        if memoized, let cached = projectItemsCache[folder], cached.key == key { return cached.items }
        if memoized { projectItemsBuilds &+= 1 }
        var library = ProjectItems.Library(sheets: visible, trash: index.trash,
                                           claudeWritten: claude, voiceNotes: voice, meetingDates: meetingDates,
                                           kinds: kinds,
                                           contentTags: Dictionary((project.entries.map(\.target) + project.claudeNotes.map(\.path)).map {
                                               ($0, libraryAI.projectTags.tags(folder: folder, target: $0))
                                           }, uniquingKeysWith: { first, _ in first }),
                                           documents: documents)
        library.hasGranolaKey = key.hasKey
        library.unfindableMeetings = unfindable
        library.sort = key.sort
        library.added = key.added
        library.now = projectOrderNow
        let masters = Set([ProjectMasterDocs.aiPath(folder)] + (resolvedMyDoc == project.generatedMyDocPath ? [resolvedMyDoc] : []))
        let items = ProjectItems.items(project, library: library).filter {
            !masters.contains($0.target) && !pendingRemovals.contains(JournalPassages.split($0.target).path)
        }
        guard memoized else { return items }
        if projectItemsCache.count > snapshot.projects.count + 8 {
            let live = Set(snapshot.projects.map(\.folder))
            projectItemsCache = projectItemsCache.filter { live.contains($0.key) }
        }
        projectItemsCache[folder] = (key, items)
        return items
    }

    /// Everything `projectItems` reads for one project: the project itself and, for each target it
    /// could list (its entries, the files beside it, Claude Code's notes), the library's facts about
    /// that target. Equal keys build equal lists.
    private struct ProjectItemsKey: Equatable {
        struct Target: Equatable {
            /// The note (live and not awaiting removal), its Trash copy, a Claude Code document.
            var sheet: SheetMeta?, trashed: SheetMeta?, document: SheetMeta?
            /// A journal passage's note (`<journal>#<day>` reads `<journal>`).
            var passageSheet: SheetMeta?, passageTrashed: SheetMeta?
            var claude: Bool, voice: Bool
            var kind: ProjectKind?
            var tags: [String]
            var meeting: Date?
            var unfindable: Bool
            /// Its note awaits an app-initiated Trash move (`pendingRemovals`).
            var pending: Bool
        }
        let project: Project
        let targets: [Target]
        let hasKey: Bool
        let sort: ProjectItemSort
        let added: [String: Date]?
        /// `projectOrderNow` while an item has no recorded Date Added; nil when every one has.
        let now: Date?
        /// The project's resolved My Doc (`ProjectMasterDocs.myDocPath`).
        let myDoc: String
        /// A day-named note's date is that day in this time zone (`NoteDates.named`).
        let timeZone: TimeZone
    }
    @ObservationIgnored private var projectItemsCache: [String: (key: ProjectItemsKey, items: [ProjectItem])] = [:]

    /// `projectItems` builds (tests: one per project per library change, never per redraw).
    @ObservationIgnored private(set) var projectItemsBuilds = 0

    /// Granola meeting dates by note path, or by link while the meeting is being brought in (a
    /// resolved link still being made into a note keeps its address as a legacy path); worked out
    /// once per ledger.
    private var granolaMeetingDates: [String: Date] {
        let ledger = granola.ledger
        if let cached = meetingDatesCache, cached.ledger == ledger { return cached.dates }
        var dates: [String: Date] = [:]
        for item in ledger.linkable {
            for path in item.entry.allPaths { dates[path] = item.entry.date }
        }
        meetingDatesCache = (ledger, dates)
        return dates
    }
    @ObservationIgnored private var meetingDatesCache: (ledger: GranolaLedger, dates: [String: Date])?

    /// The library's notes by path (live, the first of a path; Trash) and the live paths, built
    /// once per note change (`noteSnapshotVersion`) instead of per project, row and card. Reading
    /// it observes `snapshot`, like the lists it replaces.
    struct SheetIndex {
        let live: [String: SheetMeta]
        let trash: [String: SheetMeta]
        let livePaths: Set<String>
    }
    var sheetIndex: SheetIndex {
        let snapshot = snapshot
        if let cached = sheetIndexCache, cached.version == noteSnapshotVersion { return cached.index }
        let live = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let index = SheetIndex(live: live, trash: Dictionary(snapshot.trash.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first }),
                               livePaths: Set(live.keys))
        sheetIndexCache = (noteSnapshotVersion, index)
        return index
    }
    @ObservationIgnored private var sheetIndexCache: (version: Int, index: SheetIndex)?

    /// A sidebar project row's count: the project's listed items (matching the project column's header).
    func projectItemCount(_ folder: String) -> Int {
        #if os(iOS)
        projectListedItems(folder, hidesTrashed: true).count
        #else
        projectListedItems(folder, hidesTrashed: false).count
        #endif
    }

    /// The Items the project's page lists, in its order (`ProjectItems.listed`): the project
    /// column, its overview and the project rail show the same set.
    func projectListedItems(_ folder: String, hidesTrashed: Bool) -> [ProjectItem] {
        ProjectItems.listed(projectItems(folder), hidesTrashed: hidesTrashed, myDocPath: projectMyDoc(folder)?.path,
                            aiDocPath: ProjectMasterDocs.aiPath(folder), claudeWritten: isClaudeWritten)
    }

    /// Claude-written ledger notes live under Drafts only. Tags still describe their provenance,
    /// but never turn them into ordinary item cards.
    func projectSections(_ folder: String) -> (items: [ProjectItem], drafts: [ProjectItem]) {
        let all = projectItems(folder)
        return (all.filter { !isClaudeWritten($0.target) }, all.filter { isClaudeWritten($0.target) })
    }

    /// When the project was last edited (`Project.lastEdited`: its notes, files, Claude Code notes,
    /// My Doc and `project.md`); nil when none is known. The project page's “Updated” line, the
    /// sidebar's order and the Open In sheet's.
    func projectUpdated(_ folder: String) -> Date? {
        guard let project = project(folder) else { return nil }
        return projectLastEdited(project, index: sheetIndex)
    }

    /// `Project.lastEdited` from the scan's dates (`sheetIndex`, memoized per snapshot): no disk reads.
    private func projectLastEdited(_ project: Project, index: SheetIndex) -> Date? {
        project.lastEdited(listed: project.memberPaths.compactMap { index.live[$0]?.mtime },
                           myDoc: index.live[ProjectMasterDocs.myDocPath(project: project, livePaths: index.livePaths)])
    }

    /// The Drafts section's rows: the Draft pane's session on this project and the notes Claude wrote in it.
    struct ProjectDrafts {
        struct Session: Equatable {
            /// “Draft · <first instruction>”.
            var title: String
            /// “N words · <date>”.
            var detail: String
        }
        var session: Session?
        var notes: [SheetMeta]
    }
    private var savedProjectDrafts: [String: (session: DraftSession, text: String)] = [:]
    @ObservationIgnored private var draftCacheRevision = 0

    /// The project's draft session (the live one when the pane holds it, else the one saved on
    /// disk) and its Claude-written notes, newest first.
    func projectDrafts(_ folder: String, now: Date = Date()) -> ProjectDrafts {
        let notes = projectNotes(in: folder).filter { isClaudeWritten($0.path) }.sorted { $0.mtime > $1.mtime }
        var row: (instruction: String, text: String, date: Date)?
        if draft.projectPath == folder, let first = draft.turns.first, let latest = draft.latestDraft {
            let date = savedProjectDrafts[folder]?.session.updated ?? now
            row = (first.instruction, draftPaneVisible ? draftEditor.text : latest, date)
        } else if let saved = savedProjectDrafts[folder] {
            row = (saved.session.instructions.first ?? saved.session.brief, saved.text, saved.session.updated)
        }
        let session = row.map { row -> ProjectDrafts.Session in
            let words = MarkdownText.stats(row.text).words
            let instruction = ReadingEngine.clipped(ReadingEngine.flat(row.instruction), to: 80)
            return ProjectDrafts.Session(title: "Draft · " + instruction,
                                         detail: "\(words) \(words == 1 ? "word" : "words") · " + NoteDates.short(row.date, now: now, calendar: .current))
        }
        return ProjectDrafts(session: session, notes: notes)
    }

    /// The Drafts row of the saved session: the Draft pane on it.
    func openProjectDraft(_ folder: String) {
        guard showsProject == folder else { return }
        openDraftPane()
    }

    // MARK: Item kinds (2026-10-16): Thinking · Conversations · Research · Data · Drafts

    /// The list's kind filter (nil: All); back to All when another project shows.
    var projectKindFilter: ProjectKind?

    /// What Claude classifies, per project: live items the writer gave no kind, not Claude's
    /// (their excerpt: a note's text without transcripts, a link's title, address and summary,
    /// a file's text).
    func projectKindCandidates(_ change: ProjectMaterialChange = .everything) -> [[ProjectKindEngine.Candidate]] {
        let sheets = sheetsByPath
        let readLater = readLaterLedgerView.projectFolder
        return snapshot.projects.filter { change.contains($0.folder) && $0.folder != readLater }.map { project in
            projectMaterialBuilds += 1
            return projectItems(project.folder).compactMap { item -> ProjectKindEngine.Candidate? in
                guard item.state == .live, !item.kindChosen, item.kind != .drafts, item.type != .debate,
                      !isHighlightNote(JournalPassages.split(item.target).path) else { return nil }
                let excerpt: String
                switch item.type {
                case .note, .meeting, .voice, .passage: excerpt = noteItemText(item.target, sheets: sheets) ?? ""
                case .link: excerpt = [item.title, item.target, item.detail].filter { !$0.isEmpty }.joined(separator: "\n")
                case .file, .synthesis: excerpt = projectFileText(item.target) ?? ""
                case .debate: excerpt = ""
                case .claudeCode: excerpt = claudeCodeNoteText(item.target) ?? ""
                }
                return ProjectKindEngine.Candidate(target: item.target, type: Self.synthesisType(item), title: item.title,
                                                   excerpt: String(excerpt.prefix(ProjectKindEngine.maxExcerpt)))
            }
        }
    }

    // MARK: Item tags (2026-10-18): provenance + Claude + mine

    /// The project list's one selected tag (nil: All); people remain a separate filter.
    var projectTagFilter: String?

    /// One batched request per project for live items whose writer has not touched their tags.
    func projectTagCandidates(_ change: ProjectMaterialChange = .everything) -> [ProjectTagEngine.Project] {
        let sheets = sheetsByPath
        let readLater = readLaterLedgerView.projectFolder
        return snapshot.projects.filter { change.contains($0.folder) && $0.folder != readLater }.map { project in
            projectMaterialBuilds += 1
            let current = projectItems(project.folder)
            let vocabulary = ProjectTags.normalized(project.entries.flatMap { $0.tagsOverride ?? [] } + current.flatMap {
                libraryAI.projectTags.tags(folder: project.folder, target: $0.target)
            })
            let candidates = current.compactMap { item -> ProjectTagEngine.Candidate? in
                guard item.state == .live, !item.tagsChosen, item.type != .synthesis, item.type != .debate,
                      !isHighlightNote(JournalPassages.split(item.target).path) else { return nil }
                let excerpt: String
                switch item.type {
                case .note, .meeting, .voice, .passage: excerpt = noteItemText(item.target, sheets: sheets) ?? ""
                case .link: excerpt = [item.title, item.target, item.detail].filter { !$0.isEmpty }.joined(separator: "\n")
                case .file, .synthesis: excerpt = projectFileText(item.target) ?? ""
                case .debate: excerpt = ""
                case .claudeCode: excerpt = claudeCodeNoteText(item.target) ?? ""
                }
                return ProjectTagEngine.Candidate(target: item.target, type: Self.synthesisType(item), title: item.title,
                                                  excerpt: String(excerpt.prefix(ProjectTagEngine.maxExcerpt)))
            }
            return ProjectTagEngine.Project(folder: project.folder, vocabulary: vocabulary, items: candidates)
        }
    }

    /// Writes the complete writer-confirmed set; nil resets the item to automatic.
    func setProjectItemTags(folder: String, target: String, tags: [String]?) {
        do { try updateProjectFile(folder) { text, path in ProjectFile.settingTags(tags, target: target, in: text, path: path) } }
        catch { report(error, title: "Couldn't Change Tags") }
    }

    func toggleProjectItemTag(folder: String, item: ProjectItem, tag: String) {
        var tags = item.tags
        if let index = tags.firstIndex(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { tags.remove(at: index) }
        else if tags.count < ProjectTags.maxPerItem, let clean = ProjectTags.normalized(tag) { tags.append(clean) }
        setProjectItemTags(folder: folder, target: item.target, tags: tags)
    }

    func newProjectItemTag(folder: String, item: ProjectItem) {
        prompt = PromptRequest(title: "New Tag", placeholder: "Tag", confirm: "Add") { [weak self] value in
            guard let self, let tag = ProjectTags.normalized(value) else { return }
            self.toggleProjectItemTag(folder: folder, item: item, tag: tag)
        }
    }

    /// A tag-chip rename confirms the renamed set on every matching item in one project write.
    func renameProjectTag(folder: String, tag: String) {
        prompt = PromptRequest(title: "Rename Tag", initial: tag, placeholder: "Tag", confirm: "Rename") { [weak self] value in
            guard let self, let renamed = ProjectTags.normalized(value), renamed.caseInsensitiveCompare(tag) != .orderedSame else { return }
            let affected = self.projectItems(folder).filter { $0.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }
            do {
                try self.updateProjectFile(folder) { text, path in
                    affected.reduce(text) { result, item in
                        let tags = item.tags.map { $0.caseInsensitiveCompare(tag) == .orderedSame ? renamed : $0 }
                        return ProjectFile.settingTags(tags, target: item.target, in: result, path: path)
                    }
                }
                if self.projectTagFilter?.caseInsensitiveCompare(tag) == .orderedSame { self.projectTagFilter = renamed }
            } catch { self.report(error, title: "Couldn't Rename Tag") }
        }
    }

    /// Kind ▸ on an item: the writer's choice, stored as its section in `project.md` (nil: back
    /// to Automatic, its section by type).
    func setProjectItemKind(folder: String, target: String, kind: ProjectKind?) {
        do {
            try updateProjectFile(folder) { text, path in ProjectFile.settingKind(kind, target: target, in: text, path: path) }
        } catch { report(error, title: "Couldn't Change Kind") }
    }

    /// The project's items under the list's filters (a kind, a person).
    func filteredProjectItems(_ folder: String) -> [ProjectItem] {
        var items = ProjectTags.filtered(projectItems(folder), tag: projectTagFilter)
        if let kind = projectKindFilter { items = items.filter { $0.kind == kind } }
        if let person = projectPersonFilter {
            let mentions = projectMentions(folder)
            items = items.filter { mentions[$0.target]?.contains(person) == true }
        }
        return items
    }

    // MARK: People (2026-10-16): attendees and the people Claude finds, in project.md

    /// The list's person filter (a name from `## People`); cleared with the project.
    var projectPersonFilter: String?

    /// The text an item can be searched for names in (notes and meetings with transcripts left
    /// out, a link's title and summary, a file's text).
    private func mentionText(_ item: ProjectItem, sheets: [String: SheetMeta]) -> String {
        switch item.type {
        case .note, .meeting, .voice, .passage: return noteItemText(item.target, sheets: sheets) ?? item.title
        case .link: return item.title + "\n" + item.detail
        case .file, .synthesis: return item.title + "\n" + (projectFileText(item.target) ?? "")
        case .debate: return item.title
        case .claudeCode: return item.title + "\n" + (claudeCodeNoteText(item.target) ?? "")
        }
    }

    /// The project's people each item mentions, by target (names in `## People` order).
    func projectMentions(_ folder: String) -> [String: [String]] {
        projectMentions(folder, items: projectItems(folder))
    }

    /// Memoized per item (`MentionCache`): an item's text is read and scanned again only when its
    /// stamp changes, so a list redraw after a `project.md` write (a drop, a status) scans nothing.
    func projectMentions(_ folder: String, items: [ProjectItem]) -> [String: [String]] {
        guard let project = project(folder) else { return [:] }
        let names = ProjectPeople.visible(project.people).map(\.name)
        guard !names.isEmpty else { return [:] }
        var cache = mentionCache[folder].flatMap { $0.people == names ? $0 : nil }
            ?? MentionCache(people: names, matcher: ProjectPeople.Matcher(names))
        let sheets = sheetIndex.live
        var out: [String: [String]] = [:]
        for item in items {
            let stamp = mentionStamp(item, project: project, sheets: sheets)
            let found: [String]
            if let cached = cache.items[item.target], cached.stamp == stamp {
                found = cached.names
            } else {
                found = cache.matcher.names(in: mentionText(item, sheets: sheets))
                cache.items[item.target] = (stamp, found)
                mentionScans &+= 1
            }
            if !found.isEmpty { out[item.target] = found }
        }
        mentionCache[folder] = cache
        return out
    }

    /// A project's mentions so far: its people's matcher and, by target, each item's names with the
    /// stamp they were found under.
    private struct MentionCache {
        let people: [String]
        let matcher: ProjectPeople.Matcher
        var items: [String: (stamp: MentionStamp, names: [String])] = [:]
    }

    /// What an item's mention text comes from, never the text itself read from disk: a note's (or
    /// journal day's) file date, size and availability plus the editor's text while it is open; a
    /// link's title and summary; a file's (or Claude Code note's, or AI Doc's) date, size and availability.
    private struct MentionStamp: Equatable {
        var type: ProjectItem.ItemType
        var title: String
        var detail = ""
        var modified: Date?
        var size = -1
        var available = true
        var live: String?
    }

    private func mentionStamp(_ item: ProjectItem, project: Project, sheets: [String: SheetMeta]) -> MentionStamp {
        var stamp = MentionStamp(type: item.type, title: item.title)
        switch item.type {
        case .note, .meeting, .voice, .passage:
            let path = JournalPassages.split(item.target).path
            guard let sheet = sheets[path] else { break }
            stamp.modified = sheet.mtime
            stamp.size = sheet.content.utf8.count
            stamp.available = sheet.contentAvailable
            if path == openSheet?.path { stamp.live = editor.text }
        case .link:
            stamp.detail = item.detail
        case .file:
            guard let file = project.files.first(where: { $0.path == item.target }) else { break }
            stamp.modified = file.modified
            stamp.size = file.size
            stamp.available = file.contentAvailable
        case .synthesis:
            stamp.modified = project.synthesisModified
        case .debate:
            break
        case .claudeCode:
            guard let copy = snapshot.projectDocuments[item.target] else { break }
            stamp.modified = copy.mtime
            stamp.size = copy.content.utf8.count
            stamp.available = copy.contentAvailable
        }
        return stamp
    }

    @ObservationIgnored private var mentionCache: [String: MentionCache] = [:]
    /// Item texts scanned for names (tests: a redraw after an unrelated write scans none).
    @ObservationIgnored private(set) var mentionScans = 0

    /// The attendees of the project's meetings (“In <meeting>” as the reason), in order, once each.
    func projectAttendees(_ folder: String) -> [ProjectPerson] {
        let sheets = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var out: [ProjectPerson] = []
        for item in projectItems(folder) where item.type == .meeting && item.state == .live {
            for name in ProjectPeople.attendees(inMeeting: sheets[item.target]?.content ?? "")
            where !ProjectPeople.isOwner(name) && !out.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                out.append(ProjectPerson(name: name, reason: "In “\(item.title)”"))
            }
        }
        return out
    }

    /// After a synthesis: the attendees and the people Claude finds in the same material (one
    /// structured reading request; none without a key) join `## People` (the ones listed stay
    /// first, at most twelve).
    func refreshProjectPeople(_ folder: String, input: ProjectSynthesisController.Input) async {
        guard project(folder) != nil else { return }
        let attendees = projectAttendees(folder)
        var found: [ProjectPerson] = []
        if let send = libraryAI.structuredClient(role: .reading) {
            let corpus = ProjectSynthesisEngine.corpus(input.items).text
            do {
                found = try ProjectPeople.parse(try await send(ProjectPeople.system,
                                                               ProjectPeople.input(name: input.name, attendees: attendees.map(\.name), corpus: corpus),
                                                               ProjectPeople.schema), material: corpus)
            } catch { Self.projectLog.error("Project people failed: \(String(describing: type(of: error)), privacy: .public).") }
        }
        guard libraryAI.isUnlocked, let current = project(folder) else { return }
        let people = ProjectPeople.merged(ProjectPeople.merged(current.people, attendees), found)
        guard people != current.people else { return }
        do {
            try updateProjectFile(folder) { text, _ in ProjectFile.settingPeople(people, in: text) }
            Self.projectLog.notice("Project people: \(people.count, privacy: .public).")
        } catch { report(error, title: "Couldn't Update Project") }
    }


    // MARK: Hand-offs (2026-10-16): Open in Claude Code (Mac), Export for Claude…

    /// The project's export, oldest item first: every live item's text and where it came from.
    func projectExportItems(_ folder: String) -> [ProjectExport.Item] {
        let sheets = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let myDocPath = projectMyDoc(folder)?.path
        let items = projectItems(folder).filter { $0.state == .live && $0.target != myDocPath }
        let ordered = items.enumerated().sorted { a, b in
            switch (a.element.date, b.element.date) {
            case let (x?, y?): x != y ? x < y : a.offset < b.offset
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): a.offset < b.offset
            }
        }.map(\.element)
        return ordered.map { item in
            var text: String?
            switch item.type {
            case .note, .meeting, .voice, .passage: text = noteItemText(item.target, sheets: sheets)
            case .file, .synthesis: text = projectFileText(item.target)
            case .debate: text = nil
            case .claudeCode: text = claudeCodeNoteText(item.target)
            case .link:
                text = [item.detail, webPageCache[item.target]?.text ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
            }
            let source = item.type == .file ? (item.target as NSString).lastPathComponent : item.target
            return ProjectExport.Item(title: item.title, kind: item.kind.title, type: Self.synthesisType(item), date: item.date,
                                      source: source, text: text)
        }
    }

    /// `<Project> for Claude.md`'s text.
    func projectExportMarkdown(_ folder: String) -> String? {
        guard let project = project(folder) else { return nil }
        let claude = (try? store?.read(folder + "/" + ProjectClaudeFile.fileName).content) ?? project.claudeFile
        return ProjectExport.markdown(name: project.name, claude: claude, synthesis: projectSynthesisText(folder),
                                      myDoc: projectMyDoc(folder)?.content, items: projectExportItems(folder))
    }

    /// Export for Claude…: the Markdown file and the project's files into `destination`.
    @discardableResult
    func exportForClaude(_ folder: String, to destination: URL) throws -> [URL] {
        guard let project = project(folder), let markdown = projectExportMarkdown(folder), let store else { throw LibraryError.notFound("Project") }
        flushSave()
        let files = project.files.compactMap { store.anyURL($0.path) }
        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
        let written = try store.withAccess { try ProjectExport.write(to: destination, name: project.name, markdown: markdown, files: files) }
        Self.projectLog.notice("Exported a project for Claude: \(written.count, privacy: .public) files.")
        return written
    }

    #if os(macOS)
    /// Runs the launcher script in Knife Terminal or opens Claude Code's link (a fake in tests).
    @ObservationIgnored var claudeCodeLauncher: any ClaudeCodeLaunching = SystemClaudeCodeLauncher()
    /// The launcher script inside the app (`Contents/Resources`; tests point it at the built app's copy).
    @ObservationIgnored var claudeCodeScript: URL? = Bundle.main.url(forResource: ClaudeCodeHandoff.scriptName, withExtension: "command")
    /// The private named pasteboard carrying the request to the script (tests replace it with a
    /// unique name). It must stay `<bundle id>.claude-code`: the script computes that from `Info.plist`.
    @ObservationIgnored var claudeCodePasteboardName = ClaudeCodeHandoff.pasteboardName(bundleID: Bundle.main.bundleIdentifier ?? "com.jmc.jcpad")
    /// Puts text on the clipboard (a fake in tests: they never touch the real one).
    @ObservationIgnored var copyToClipboard: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Open in Claude Code. With Knife Terminal installed: the project and library paths go on a
    /// private named pasteboard (`<bundle id>.claude-code`, never `NSPasteboard.general`, so the
    /// clipboard stays untouched and macOS App Data Protection doesn't block Knife from reading a
    /// container file) and Knife is asked to open the bundled script, which runs
    /// `claude --add-dir <library>` in the project; returns the script. Otherwise (no Knife, no
    /// script, or the request could not be staged): the project's `.claude/settings.local.json`
    /// lists the library root so the whole library stays readable (a failure there is logged;
    /// Claude Code then asks before reading outside the project) and Claude Code's own link opens
    /// a terminal window with Claude Code in the project folder (`ClaudeCodeHandoff.link`); when
    /// nothing handles the link yet, the command goes on the clipboard and an alert says what to
    /// do. Returns what was opened (nil when nothing was).
    @discardableResult
    func openInClaudeCode(_ folder: String) -> URL? {
        guard isUsable, project(folder) != nil, let library = libraryURL, let store, let projectURL = store.anyURL(folder) else { return nil }
        flushSave()
        if let script = openInKnifeTerminal(project: projectURL, library: library) { return script }
        let settings = projectURL.appendingPathComponent(ClaudeCodeHandoff.settingsPath)
        do {
            try store.withAccess {
                // A copy still downloading is never read as empty and overwritten.
                try MaterializedFile.requireMaterialized(settings)
                let existing = FileManager.default.fileExists(atPath: settings.path) ? try Data(contentsOf: settings) : nil
                guard let data = ClaudeCodeHandoff.settings(adding: library, to: existing) else { return }
                try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: settings, options: .atomic)
            }
        } catch {
            Self.projectLog.error("Couldn't add the library to Claude Code's settings: \(String(describing: type(of: error)), privacy: .public).")
        }
        let link = ClaudeCodeHandoff.link(project: projectURL)
        guard claudeCodeLauncher.open(link) else {
            copyToClipboard(ClaudeCodeHandoff.command(project: projectURL, library: library))
            errorTitle = "Claude Code Isn't Ready"
            errorMessage = "Run claude in Terminal once and send a message, then try again. Until then, the command for this project is on the clipboard."
            return nil
        }
        Self.projectLog.notice("Opened a project in Claude Code.")
        return link
    }

    /// Knife Terminal's way: the request staged on a private named pasteboard, then the bundled
    /// script handed to Knife. Nil when Knife or the script is missing or the request could not be
    /// staged (nothing is asked of Knife then, and no request is left behind).
    private func openInKnifeTerminal(project: URL, library: URL) -> URL? {
        guard claudeCodeLauncher.knifeTerminalInstalled, let script = claudeCodeScript,
              let request = ClaudeCodeHandoff.request(project: project, library: library) else { return nil }
        let board = NSPasteboard(name: .init(claudeCodePasteboardName))
        board.clearContents()
        guard board.setString(request, forType: .string) else {
            Self.projectLog.error("Couldn't stage the Claude Code request on the pasteboard.")
            return nil
        }
        guard claudeCodeLauncher.runInKnifeTerminal(script) else {
            board.clearContents()
            return nil
        }
        Self.projectLog.notice("Opened a project in Claude Code in Knife Terminal.")
        return script
    }

    /// Export for Claude… (Mac): a folder panel, then the export into it.
    func chooseExportForClaude(_ folder: String) {
        guard isUsable, let project = project(folder) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export"
        panel.message = "Choose a folder for “\(ProjectExport.fileName(project: project.name))” and the project's files."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let written = try exportForClaude(folder, to: url)
            if let first = written.first { NSWorkspace.shared.activateFileViewerSelecting([first]) }
        } catch { report(error, title: "Couldn't Export for Claude") }
    }
    #else
    /// The export's Markdown file waiting for the share sheet (iOS).
    struct ExportShare: Identifiable { let url: URL; var id: String { url.path } }
    var exportShare: ExportShare?

    /// Export for Claude… (iOS): the Markdown file in the share sheet.
    func shareExportForClaude(_ folder: String) {
        guard isUsable, let project = project(folder), let markdown = projectExportMarkdown(folder) else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("EC Pad Export", isDirectory: true)
        let file = directory.appendingPathComponent(ProjectExport.fileName(project: project.name))
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(markdown.utf8).write(to: file, options: .atomic)
            exportShare = ExportShare(url: file)
        } catch { report(error, title: "Couldn't Export for Claude") }
    }
    #endif

    // MARK: Therapy session analysis (2026-11-02)

    /// A project of therapy sessions: named “Therapy”, or linked to a Granola folder named like it.
    func isTherapyProject(_ project: Project) -> Bool {
        project.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("Therapy") == .orderedSame
            || project.granolaFolder.map { GranolaFolder(id: $0.folderID, name: $0.name).isTherapy } == true
    }

    /// `path` is a therapy session: a note under `Granola/Therapy`, or a meeting a therapy project lists.
    func isTherapySession(_ path: String) -> Bool {
        if path.hasPrefix(TherapySeparation.folder + "/") { return true }
        return snapshot.projects.contains { project in
            isTherapyProject(project) && project.entries.contains { $0.target == path && ($0.type == .meeting || $0.section == .meetings) }
        }
    }

    /// The project whose earlier sessions, My Doc and AI Doc an analysis of `path` reads: a therapy
    /// project listing it, else the one therapy project for a note under `Granola/Therapy`.
    func therapySessionProject(_ path: String) -> String? {
        let therapy = snapshot.projects.filter(isTherapyProject)
        if let listing = therapy.first(where: { $0.contains(path) }) { return listing.folder }
        return path.hasPrefix(TherapySeparation.folder + "/") && therapy.count == 1 ? therapy[0].folder : nil
    }

    /// When a session took place: the date its file name starts with, else Granola's (the ledger).
    func sessionDate(_ path: String) -> Date? {
        NoteDates.named(path: path) ?? granola.meetingEntry(for: path).map(\.date).flatMap { $0 == .distantPast ? nil : $0 }
    }

    /// The therapy sessions in `folders` (every project when nil) dated within the arrival window
    /// that have no analysis yet are queued for one (`SessionAnalysisController.enqueue`: automatic,
    /// Mac only, once per session), then the waiting ones are retried. After each Granola folder pass
    /// and the Therapy project's catch-up; a newly linked folder's history is older than the window.
    func queueArrivedTherapySessions(in folders: [String]? = nil, now: Date = Date()) {
        guard backgroundWorkAllowed, hasLibrary, let store else { return }
        let analysis = libraryAI.sessionAnalysis
        let sheets = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        for project in snapshot.projects where folders?.contains(project.folder) ?? true {
            let therapy = isTherapyProject(project)
            for entry in project.entries where entry.type == .meeting
                && (therapy || entry.target.hasPrefix(TherapySeparation.folder + "/")) {
                guard !analysis.isDone(entry.target), !isExcludedFromAI(entry.target), let date = sessionDate(entry.target),
                      SessionAnalysisController.isRecent(date, now: now) else { continue }
                // A note this pass brought in is on disk before the rescan lists it.
                let content: String?
                if let sheet = sheets[entry.target] { content = sheet.contentAvailable ? sheet.content : nil }
                else { content = try? store.readIfPresent(entry.target) }
                guard let content, !SessionAnalysisEngine.hasAnalysis(content) else { continue }
                analysis.enqueue(path: entry.target, project: project.folder)
            }
        }
        analysis.retryPending()
    }

    /// What an analysis of the session at `path` reads: the note as it is on disk, the project's
    /// earlier sessions (its meetings dated up to this one, Claude's notes left out), its My Doc and
    /// AI Doc. Nil while the open note has unsaved edits or the file cannot be read.
    func sessionAnalysisInput(_ path: String, project folder: String?) -> SessionAnalysisController.Input? {
        guard hasLibrary, let store else { return nil }
        if openSheet?.path == path, dirty || saveState != .saved || transcriptSummary.isWorking { return nil }
        guard let text = try? store.readIfPresent(path) else { return nil }
        let sheets = Dictionary(snapshot.sheets.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        func title(_ path: String, _ text: String) -> String {
            let title = sheets[path]?.title ?? ""
            return title.isEmpty ? MarkdownText.titleFor(text, filename: (path as NSString).lastPathComponent) : title
        }
        let date = sessionDate(path) ?? sheets[path]?.created
        let folder = folder ?? therapySessionProject(path)
        let others = folder.flatMap(project).map { project in project.entries.filter { $0.type == .meeting }.map(\.target) }
            ?? sheets.keys.filter { $0.hasPrefix(TherapySeparation.folder + "/") }
        var earlier: [SessionAnalysisSession] = []
        for other in Set(others) where other != path && !isExcludedFromAI(other) {
            guard let sheet = sheets[other], sheet.contentAvailable, let day = sessionDate(other) ?? sheet.created,
                  date.map({ day <= $0 }) ?? true else { continue }
            earlier.append(SessionAnalysisSession(title: title(other, sheet.content), date: day, text: NoteImages.promptText(sheet.content)))
        }
        earlier.sort { ($0.date ?? .distantPast, $0.title) < ($1.date ?? .distantPast, $1.title) }
        return SessionAnalysisController.Input(
            session: SessionAnalysisSession(title: title(path, text), date: date, text: NoteImages.promptText(text)),
            earlier: earlier, myDoc: folder.flatMap(analysisMyDocText), aiDoc: folder.flatMap(projectSynthesisText),
            sourceHash: GranolaLedger.hash(text), hasAnalysis: SessionAnalysisEngine.hasAnalysis(text))
    }

    /// The project's My Doc as an analysis reads it; nil when it is still the untouched heading.
    func analysisMyDocText(_ folder: String) -> String? {
        guard let project = project(folder), let sheet = projectMyDoc(folder),
              !ProjectMasterDocs.isInitialMyDoc(sheet.content, name: project.name) else { return nil }
        return projectMyDocItem(folder)?.text
    }

    /// Puts Claude's analysis into the session note at `path` (replacing an earlier one) in one
    /// coordinated read-compare-write: refused when the file changed since Claude read it
    /// (`sourceHash`) or while the open note has unsaved edits. The note stays the owner's: it is
    /// never marked Claude-written.
    func writeSessionAnalysis(_ path: String, analysis: String, sourceHash: String) throws {
        guard hasLibrary, let store else { throw CancellationError() }
        if openSheet?.path == path, dirty || saveState != .saved || transcriptSummary.isWorking {
            throw TranscriptSummaryError.changedSource
        }
        var written: String?
        guard let url = try store.updateFile(path, transform: { current in
            guard let current, GranolaLedger.hash(current) == sourceHash else { throw TranscriptSummaryError.changedSource }
            let next = SessionAnalysisEngine.inserting(analysis, into: current)
            guard next != current else { return nil }
            written = next
            return next
        }), let written else { return }
        ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
        if let meta = store.metadata(path, content: written), snapshot.upsert(meta, replacing: path) {
            // Publish the bytes now and drop any scan that started before this write.
            refreshGeneration += 1
            libraryContentRevision &+= 1
        }
        reconcileOpenSheet()
        scheduleRefresh()
    }

    // MARK: Analysis with Claude (the Claude pane's Analysis tab, Mac)

    /// The project the open note is analyzed against: a therapy session's, else the first listing it.
    var analysisProject: Project? {
        guard let path = openSheet?.path else { return nil }
        return therapySessionProject(path).flatMap(project) ?? projectFolder(of: path)
    }

    /// The page's material: the note's project, notes related to it (Synthesize), every other
    /// note, or the note alone (Analyze).
    enum AnalysisScope: Hashable { case project, related, library, note }

    /// What each mode can read: Analyze takes the note apart against its project, all notes or
    /// nothing; Synthesize puts it together with its project, related notes or all notes.
    func analysisScopes(_ mode: NoteAnalysisMode) -> [AnalysisScope] {
        let project: [AnalysisScope] = analysisProject == nil ? [] : [.project]
        return mode == .analyze ? project + [.library, .note] : project + [.related, .library]
    }

    /// The scope each mode starts on: Analyze this note alone (a therapy session its project: the
    /// earlier sessions are what its analysis is for); Synthesize the project, else related notes.
    func defaultAnalysisScope(_ mode: NoteAnalysisMode) -> AnalysisScope {
        switch mode {
        case .analyze:
            guard let path = openSheet?.path, isTherapySession(path), analysisProject != nil else { return .note }
            return .project
        case .synthesize:
            return analysisProject == nil ? .related : .project
        }
    }

    /// Synthesize's related notes at most.
    static let maxAnalysisRelatedNotes = 8

    /// The notes related to the open one, closest first: the reading's connections (Claude found a
    /// quote in each), then Library AI's related notes; live notes Claude may read, at most
    /// `maxAnalysisRelatedNotes`. No request.
    func analysisRelatedPaths() -> [String] {
        guard let path = openSheet?.path else { return [] }
        let connections = libraryAI.reading.reading(for: path)?.connections.map(\.path) ?? []
        var seen: Set<String> = [path], out: [String] = []
        for candidate in connections + relatedNotes().map(\.path) where !seen.contains(candidate) {
            seen.insert(candidate)
            guard noteExists(candidate), !isExcludedFromAI(candidate), !pendingRemovals.contains(candidate) else { continue }
            out.append(candidate)
            if out.count == Self.maxAnalysisRelatedNotes { break }
        }
        return out
    }

    /// The note's text has keyboard focus (Mac): the Analysis page's ⌘↩ and Esc leave the keys to it.
    private(set) var noteEditorFocused = false

    /// The open note's own result of the page's mode is running (Stop and the spinner show only
    /// for it; another note's in flight, or the other mode's, leaves this page as it is).
    var isAnalyzingOpenNote: Bool {
        let work = noteWork
        return work.isWorking && work.sourcePath != nil && work.sourcePath == openSheet?.path
    }

    /// Analyze (or Synthesize): a writable note is open and its own result of the page's mode is
    /// not running. It always works on the open note; starting it stops another note's.
    var canAnalyzeNote: Bool { canFormat && showsProject == nil && openSheet != nil && !isAnalyzingOpenNote }

    /// A note the All-notes analysis leaves out: the open one, Claude's, and any not on screen yet.
    private func excludedFromLibraryAnalysis(_ path: String) -> Bool {
        path == openSheet?.path || isExcludedFromAI(path) || pendingRemovals.contains(path)
    }

    /// How many notes All notes reads (the picker's count).
    var analysisLibraryCount: Int {
        analysisLibraryCountReads += 1
        return snapshot.sheets.filter { !$0.isTrashed && $0.contentAvailable && !excludedFromLibraryAnalysis($0.path) }.count
    }

    /// Times the count was worked out (tests: never once per streamed piece).
    @ObservationIgnored private(set) var analysisLibraryCountReads = 0

    /// The All-notes material: every other live note, newest first, each with its Library AI
    /// summary (its passages' summaries in order) when the index has one, else its opening.
    func analysisLibraryNotes() -> [SessionAnalysisEngine.LibraryNote] { analysisLibraryMaterial().notes() }

    /// What the All-notes material is made from, taken on the main thread: the sheets, the ones
    /// left out, and the summaries. `notes()` (the openings) can run anywhere.
    struct AnalysisLibraryMaterial: Sendable {
        var sheets: [SheetMeta]
        var excluded: Set<String>
        var summaries: [String: [(location: Int, summary: String)]]

        func notes() -> [SessionAnalysisEngine.LibraryNote] {
            SessionAnalysisEngine.libraryNotes(sheets, excluding: excluded.contains) { path in
                summaries[path].map { $0.sorted { $0.location < $1.location }.map(\.summary).joined(separator: " ") }
            }
        }
    }

    func analysisLibraryMaterial() -> AnalysisLibraryMaterial {
        var summaries: [String: [(location: Int, summary: String)]] = [:]
        if libraryAI.enabled {
            for chunk in libraryAI.chunks {
                if let summary = libraryAI.state.summaries[chunk.id]?.summary { summaries[chunk.path, default: []].append((chunk.location, summary)) }
            }
        }
        let sheets = snapshot.sheets
        let excluded = Set(sheets.lazy.map(\.path).filter(excludedFromLibraryAnalysis))
        return AnalysisLibraryMaterial(sheets: sheets, excluded: excluded, summaries: summaries)
    }

    /// Analyze or Synthesize (⌘↩), as the page's mode says. Analyze: the open note against
    /// everything in its project, every other note, or on its own, with the owner's focus last,
    /// streamed into the pane. A therapy session read against its project or alone reads as one
    /// (earlier sessions); any other note (and a session against all notes) against its project's
    /// other items, My Doc and AI Doc, or the library. Synthesize: `synthesizeOpenNote`. The page
    /// shows Claude working at once; the material is gathered after that, the input built off the
    /// main thread from what was taken on it. A scope the mode does not offer is its default.
    func analyzeOpenNote(scope chosen: AnalysisScope, focus: String) {
        guard canAnalyzeNote else { return }
        flushSave()
        guard let path = openSheet?.path else { return }
        let mode = analysisMode
        let scope = analysisScopes(mode).contains(chosen) ? chosen : defaultAnalysisScope(mode)
        let focus = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = scope == .project ? analysisProject : nil
        if scope == .project && project == nil { return }
        // The note as it is now (the open note may change while the material is gathered).
        let note = SessionAnalysisSession(title: draftSourceTitle, date: openSheetMeta?.mtime, text: NoteImages.promptText(editor.text))
        if mode == .synthesize {
            synthesizeOpenNote(path, note: note, scope: scope, project: project, focus: focus)
            return
        }
        let session = isTherapySession(path) && scope != .library
        let sessionProject = project?.folder ?? analysisProject?.folder
        let analysis = libraryAI.noteAnalysis
        guard analysis.begin(path: path, kind: session ? .session : .note, project: project?.folder) else { return }
        analysis.send { [weak self] in
            guard let self else { return nil }
            let today = Date()
            if session {
                guard let material = self.sessionAnalysisInput(path, project: sessionProject) else { return nil }
                let whole = project != nil
                let (current, earlier) = (material.session, whole ? material.earlier : [])
                let (myDoc, aiDoc) = (whole ? material.myDoc : nil, whole ? material.aiDoc : nil)
                return await Task.detached(priority: .userInitiated) {
                    SessionAnalysisEngine.sessionParts(session: current, earlier: earlier, myDoc: myDoc, aiDoc: aiDoc, focus: focus, today: today)
                }.value
            }
            switch scope {
            case .project:
                guard let project else { return nil }
                let link = ProjectFile.destination(for: path, from: project.filePath)
                let items = self.projectSynthesisItems(project.folder).filter { $0.link != link }
                let myDoc = self.projectMyDoc(project.folder)?.path != path ? self.analysisMyDocText(project.folder) : nil
                let aiDoc = self.projectSynthesisText(project.folder)
                let name = project.name
                return await Task.detached(priority: .userInitiated) {
                    SessionAnalysisEngine.noteParts(note: note, scope: .project(name), items: items, myDoc: myDoc, aiDoc: aiDoc,
                                                    focus: focus, today: today)
                }.value
            case .library:
                let material = self.analysisLibraryMaterial()
                return await Task.detached(priority: .userInitiated) {
                    SessionAnalysisEngine.noteParts(note: note, scope: .library, library: material.notes(), focus: focus, today: today)
                }.value
            case .note, .related:
                return SessionAnalysisEngine.noteParts(note: note, scope: .alone, focus: focus, today: today)
            }
        }
    }

    /// Synthesize: the open note put together with its project's other items (My Doc and the AI
    /// Doc as context), the notes related to it, or every other note, each cited by a link from the
    /// note (so a synthesis added to the note, or kept beside it, links to its sources), with the
    /// owner's focus last. The cited notes' text is kept for checking the quotes at the end.
    private func synthesizeOpenNote(_ path: String, note: SessionAnalysisSession, scope: AnalysisScope, project: Project?, focus: String) {
        let work = libraryAI.noteSynthesis
        guard work.begin(path: path, kind: .synthesis, project: project?.folder) else { return }
        let run = work.run
        let noteLink = ProjectFile.destination(for: path, from: path)
        let noteText = editor.text
        work.send { [weak self, weak work] in
            guard let self, let work else { return nil }
            let today = Date()
            func cite(_ item: ProjectSynthesisItem, from file: String) -> ProjectSynthesisItem {
                guard let target = ProjectFile.target(of: item.link, from: file) else { return item }
                var relinked = item
                relinked.link = ProjectFile.destination(for: target, from: path)
                return relinked
            }
            var sources = [noteLink: noteText]
            let parts: NoteAnalysisController.Input
            switch scope {
            case .project:
                guard let project else { return nil }
                let own = ProjectFile.destination(for: path, from: project.filePath)
                let items = self.projectSynthesisItems(project.folder).filter { $0.link != own }.map { cite($0, from: project.filePath) }
                let myDoc = self.projectMyDoc(project.folder)?.path != path ? self.analysisMyDocText(project.folder) : nil
                let aiDoc = self.projectSynthesisText(project.folder)
                for item in items { if let text = item.text { sources[item.link] = text } }
                let name = project.name
                parts = await Task.detached(priority: .userInitiated) {
                    SessionAnalysisEngine.noteParts(note: note, scope: .project(name), items: items, myDoc: myDoc, aiDoc: aiDoc,
                                                    focus: focus, today: today, kind: .synthesis, link: noteLink)
                }.value
            case .related:
                let sheets = self.sheetsByPath
                let items = self.analysisRelatedPaths().compactMap { related -> ProjectSynthesisItem? in
                    guard let sheet = sheets[related] else { return nil }
                    return ProjectSynthesisItem(title: self.noteTitle(related), link: ProjectFile.destination(for: related, from: path),
                                                kind: "Related", type: "note", date: NoteDates.date(for: sheet),
                                                text: self.noteItemText(related, sheets: sheets))
                }
                for item in items { if let text = item.text { sources[item.link] = text } }
                parts = await Task.detached(priority: .userInitiated) {
                    SessionAnalysisEngine.noteParts(note: note, scope: .related, items: items, focus: focus, today: today,
                                                    kind: .synthesis, link: noteLink)
                }.value
            case .library, .note:
                let material = self.analysisLibraryMaterial()
                let built = await Task.detached(priority: .userInitiated) { () -> (parts: NoteAnalysisController.Input, sources: [String: String]) in
                    let contents = Dictionary(material.sheets.map { ($0.path, $0.content) }, uniquingKeysWith: { a, _ in a })
                    var cited: [String: String] = [:]
                    let notes = material.notes().map { libraryNote -> SessionAnalysisEngine.LibraryNote in
                        var relinked = libraryNote
                        relinked.path = ProjectFile.destination(for: libraryNote.path, from: path)
                        cited[relinked.path] = contents[libraryNote.path]
                        return relinked
                    }
                    return (SessionAnalysisEngine.noteParts(note: note, scope: .library, library: notes, focus: focus, today: today,
                                                            kind: .synthesis, link: noteLink), cited)
                }.value
                sources.merge(built.sources) { mine, _ in mine }
                parts = built.parts
            }
            work.setQuoteSources(sources, run: run)
            return parts
        }
    }

    /// The pane's read-only view of the analysis (the writer's typography), set up like the Write
    /// It Up editor: it starts just under the pane's controls, with no margin-note column.
    @ObservationIgnored lazy var analysisEditor: EditorController = {
        let editor = EditorController()
        editor.accessibilityTitle = "Analysis"
        editor.marginsVisible = false
        editor.topPadding = Theme.standard.draftPaneEditorPadTop
        editor.sidePadding = Theme.standard.space5
        editor.staysAtStart = true
        return editor
    }()

    /// The page's result for the open note (empty for another note's): a run's first text loads
    /// from the top; after that it only grows (just the new end is added) and, once finished, shows
    /// as it will be kept (cleaned), the reader's place and selection kept throughout. Switching
    /// between Analyze and Synthesize loads the other's from the top.
    func showAnalysisStream() {
        let analysis = noteWork
        let mine = analysis.sourcePath == openSheet?.path
        let text = mine ? analysis.displayText : ""
        let run = mine ? ShownRun(mode: analysisMode, run: analysis.textRun) : nil
        analysisEditor.setTypography(typography)
        if analysisEditor.accessibilityTitle != analysisMode.title { analysisEditor.accessibilityTitle = analysisMode.title }
        guard analysisEditor.text != text else { return }
        if let run, run == analysisShownRun {
            analysisEditor.showStreamed(text)
        } else {
            analysisEditor.load(text, editable: false)
            analysisShownRun = run
        }
    }

    private struct ShownRun: Equatable { let mode: NoteAnalysisMode; let run: Int }
    /// The run (and mode) the pane's editor holds (nil: none, or another note's empty page).
    @ObservationIgnored private var analysisShownRun: ShownRun?

    /// Add to Note: a finished result of the page's mode for the open, writable note.
    var canAddAnalysisToNote: Bool {
        canFormat && showsProject == nil && noteWork.analysis != nil && noteWork.sourcePath == openSheet?.path
    }

    /// Add to Note: the result becomes the note's `## Session analysis (Claude)` (a therapy
    /// session), `## Analysis (Claude)` or `## Synthesis (Claude)` section, an earlier one of the
    /// same kind replaced, as one undo step “Add Analysis” / “Add Synthesis”, then saved. The note
    /// stays the owner's.
    func addAnalysisToNote() {
        let work = noteWork
        guard canAddAnalysisToNote, let analysis = work.analysis, snapshotBeforeClaudeEdit() else { return }
        let change = SessionAnalysisEngine.edit(analysis, in: editor.text, kind: work.kind)
        editor.replace(change.range, with: change.text, selecting: NSRange(location: change.range.location, length: 0),
                       undoName: "Add " + work.mode.title)
        flushSave()
    }

    /// Keep as Note: a finished result whose note is still in the library.
    var canKeepAnalysis: Bool {
        let work = noteWork
        guard isUsable, work.analysis != nil, let source = work.sourcePath else { return false }
        return snapshot.sheets.contains { $0.path == source }
    }

    /// Keep as Note: the result becomes “Analysis · <title>” or “Synthesis · <title>” beside its
    /// note (`keepClaudeNote`), recorded as Claude-written before the library lists it (listed in
    /// the project it was read against) and opened; the pane hides and the result is forgotten
    /// (its saved record too).
    func keepAnalysisAsNote() {
        let analysis = noteWork
        guard canKeepAnalysis, let store, let source = analysis.sourcePath, let body = analysis.analysis else { return }
        let sourceTitle = snapshot.sheets.first { $0.path == source }?.title ?? ""
        let title = analysis.mode.title + " · " + (sourceTitle.isEmpty ? "Untitled" : sourceTitle)
        do {
            let path = try keepClaudeNote("# \(title)\n\n\(body)\n", in: store, source: source,
                                          folder: (source as NSString).deletingLastPathComponent,
                                          project: analysis.projectFolder, title: title)
            analysis.forget()
            showsDraftPane = false
            // iPhone and iPad: the page and the note's sheet go, as Write It Up's Keep as Note does.
            if showPhoneAnalysis {
                showPhoneAnalysis = false
                showNotePanelSheet = false
            }
            open(path)
            Task { await refresh() }
        } catch { report(error, title: "Couldn't Keep " + analysis.mode.title) }
    }

    /// Analyze Session with Claude: the open note is a therapy session not being analyzed now.
    var canAnalyzeSession: Bool {
        guard isUsable, let sheet = openSheetMeta, !sheet.isTrashed else { return false }
        return libraryAI.sessionAnalysis.working != sheet.path && isTherapySession(sheet.path)
    }

    /// Analyze Session with Claude (Mac menu; the status line's Try Again): the open session now,
    /// replacing its analysis. Saves first, so Claude reads what is on screen.
    func analyzeSession() {
        guard canAnalyzeSession else { return }
        flushSave()
        guard let path = openSheet?.path else { return }
        libraryAI.sessionAnalysis.analyze(path: path, project: therapySessionProject(path))
    }

    // MARK: The project's living synthesis (2026-10-16)

    /// The text Claude reads of a note or meeting: the editor's when it is open, without folded
    /// transcripts or Claude's own session analysis (`AIMaterial`), images as `[image]`.
    private func synthesisText(_ sheet: SheetMeta) -> String {
        let text = sheet.path == openSheet?.path ? editor.text : sheet.content
        return NoteImages.promptText(AIMaterial.text(text))
    }

    /// A note's (or meeting's) text for Claude, or one journal day's for a passage target.
    func noteItemText(_ target: String, sheets: [String: SheetMeta]) -> String? {
        let (path, day) = JournalPassages.split(target)
        guard let sheet = sheets[path] else { return nil }
        let text = synthesisText(sheet)
        guard let day else { return text }
        return JournalPassages.passage(in: text, day: day)?.text
    }

    /// Every live item of the project as the synthesis reads it, oldest first (undated last):
    /// notes, voice notes and meetings with their text, files with theirs (PDFs, text), links with
    /// their address (the page is read just before a request). Notes Claude wrote are not material.
    func projectSynthesisItems(_ folder: String) -> [ProjectSynthesisItem] {
        guard let project = project(folder) else { return [] }
        let sheets = sheetsByPath
        let myDocPath = projectMyDoc(folder)?.path
        let items = projectItems(folder).filter {
            // A Claude Code note is never read as the owner's but is the project's research.
            $0.state == .live && $0.target != myDocPath && $0.type != .synthesis && ($0.type == .claudeCode || !isExcludedFromAI($0.target))
        }
        let ordered = items.enumerated().sorted { a, b in
            switch (a.element.date, b.element.date) {
            case let (x?, y?): x != y ? x < y : a.offset < b.offset
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): a.offset < b.offset
            }
        }.map(\.element)
        return ordered.map { item in
            let link = ProjectFile.destination(for: item.target, from: project.filePath)
            var out = ProjectSynthesisItem(title: item.title, link: link, kind: item.kind.title, type: Self.synthesisType(item),
                                           date: item.date, text: nil, tags: item.tags)
            switch item.type {
            case .note, .meeting, .voice, .passage: out.text = noteItemText(item.target, sheets: sheets)
            case .file, .synthesis: out.text = projectFileText(item.target)
            case .debate: out.text = nil
            case .claudeCode: out.text = claudeCodeNoteText(item.target)
            case .link: out.url = item.target; out.text = item.detail.isEmpty ? nil : "Summary: " + item.detail
            }
            return out
        }
    }

    /// What an item is, in the synthesis's material.
    static func synthesisType(_ item: ProjectItem) -> String {
        switch item.type {
        case .note: "note"
        case .passage: "journal passage"
        case .voice: "voice note"
        case .meeting: "meeting"
        case .claudeCode: ClaudeCodeNotes.synthesisType
        case .link: "link"
        case .debate: "debate"
        case .file, .synthesis: (item.target as NSString).pathExtension.lowercased() == "pdf" ? "PDF" : "file"
        }
    }

    /// What `ProjectSynthesisController` reads of `folder`.
    func projectSynthesisInput(_ folder: String) -> ProjectSynthesisController.Input? {
        guard let project = project(folder) else { return nil }
        projectMaterialBuilds += 1
        return ProjectSynthesisController.Input(name: project.name, description: project.description, status: project.status?.title,
                                                people: ProjectPeople.visible(project.people).map { $0.reason.isEmpty ? $0.name : "\($0.name) (\($0.reason))" },
                                                items: projectSynthesisItems(folder), myDoc: projectMyDocItem(folder),
                                                highlights: projectSynthesisHighlights(folder),
                                                highlightNotes: projectHighlightsPageNotes(folder))
    }

    /// My Doc stays in the flat note/search/index collection, but no folder or artifact list.
    func projectMyDoc(_ folder: String) -> SheetMeta? {
        guard let project = project(folder) else { return nil }
        let index = sheetIndex
        return index.live[ProjectMasterDocs.myDocPath(project: project, livePaths: index.livePaths)]
    }

    private func projectMyDocItem(_ folder: String) -> ProjectSynthesisItem? {
        guard let sheet = projectMyDoc(folder), !isExcludedFromAI(sheet.path) else { return nil }
        let text = sheet.path == openSheet?.path ? editor.text : sheet.content
        let link = ProjectFile.destination(for: sheet.path, from: ProjectFile.path(folder: folder))
        return ProjectSynthesisItem(title: "My Doc", link: link, kind: "Thinking",
                                    type: "writer's master doc", date: sheet.mtime,
                                    text: NoteImages.promptText(AIMaterial.text(text)))
    }

    /// Opens the writer-owned master doc in the ordinary editable note editor.
    func openProjectMyDoc(_ folder: String) {
        guard isUsable, let sheet = projectMyDoc(folder) else { return }
        projectReadAllFolder = nil
        projectPreview = nil
        showsProject = nil
        detailPage = nil
        selectedSheet = sheet.path
        if usesPhoneStack { phoneShowDetail() }
    }

    func projectFolderForMyDoc(_ path: String) -> String? {
        let live = Set(snapshot.sheets.map(\.path))
        return snapshot.projects.first { ProjectMasterDocs.myDocPath(project: $0, livePaths: live) == path }?.folder
    }

    /// Makes an existing note the project's My Doc. Only `project.md` changes; the note bytes do not.
    func useAsProjectMyDoc(_ notePath: String, folder: String) {
        guard let project = project(folder), let chosenSheet = snapshot.sheets.first(where: { $0.path == notePath }) else { return }
        let generated = ProjectMasterDocs.generatedPath(folder)
        if notePath == generated { useNewProjectMyDoc(folder); return }
        let generatedSheet = snapshot.sheets.first { $0.path == generated }
        // A My Doc with handwriting on it is not untouched, whatever its text says.
        let untouched = generatedSheet.map { ProjectMasterDocs.isInitialMyDoc($0.content, name: project.name) } == true
            && !hasHandwriting(generated)
        do {
            try updateProjectFile(folder) { text, path in
                var next = ProjectFile.settingMyDoc(notePath, in: text, path: path)
                next = ProjectFile.adding(title: chosenSheet.title, target: notePath, section: .notes, to: next, path: path)
                if let generatedSheet, !untouched {
                    next = ProjectFile.adding(title: generatedSheet.title, target: generated, section: .notes, to: next, path: path)
                }
                return next
            }
            if untouched, let store { _ = try store.trashSheet(generated) }
            Task { await self.refresh() }
        } catch { report(error, title: "Couldn't Choose My Doc") }
    }

    func useNewProjectMyDoc(_ folder: String) {
        guard let project = project(folder) else { return }
        do {
            try updateProjectFile(folder) { text, path in ProjectFile.settingMyDoc(nil, in: text, path: path) }
            if let url = try store?.ensureProjectMyDoc(folder: folder, name: project.name) {
                ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
            }
            Task { await self.refresh() }
        } catch { report(error, title: "Couldn't Create My Doc") }
    }

    func openProjectMasterDocsBeside(_ folder: String) {
        guard projectSynthesisText(folder) != nil else { return }
        masterDocsSideBySideFolder = folder
        openProjectMyDoc(folder)
    }

    func closeProjectMasterDocsBeside() {
        masterDocsSideBySideFolder = nil
        editor.onViewportChange = nil
        synthesisEditor.onViewportChange = nil
    }

    func configureProjectMasterDocScrollSync(_ folder: String) {
        guard let ai = projectSynthesisText(folder) else { return }
        showSynthesisInEditor(ClaudeText.displayQuotes(ai))
        editor.onViewportChange = { [weak self] in
            guard let self, let anchor = self.editor.viewportAnchor() else { return }
            let index = ProjectMasterDocs.syncedIndex(from: self.editor.text, index: anchor.index, to: self.synthesisEditor.text)
            self.synthesisEditor.restoreViewportAnchor((index, anchor.offset))
        }
        synthesisEditor.onViewportChange = { [weak self] in
            guard let self, let anchor = self.synthesisEditor.viewportAnchor() else { return }
            let index = ProjectMasterDocs.syncedIndex(from: self.synthesisEditor.text, index: anchor.index, to: self.editor.text)
            self.editor.restoreViewportAnchor((index, anchor.offset))
        }
    }

    var canToggleProjectMasterDoc: Bool {
        guard let folder = activeProjectFolder, let project = project(folder) else { return false }
        return openSheet?.path == projectMyDoc(folder)?.path || projectPreview?.target == project.synthesisPath
    }

    /// ⌥⌘D moves between the writer's and Claude's master docs without changing the project scope.
    func toggleProjectMasterDoc() {
        guard let folder = activeProjectFolder, let project = project(folder) else { return }
        if projectPreview?.target == project.synthesisPath { openProjectMyDoc(folder) }
        else if openSheet?.path == projectMyDoc(folder)?.path { openProjectSynthesis(folder) }
    }

    /// The input with each link's page read (reused this session; a page that fails keeps its address only).
    func projectSynthesisWithPages(_ input: ProjectSynthesisController.Input) async -> ProjectSynthesisController.Input {
        let links = input.items.compactMap { item in item.url.map { ProjectWebLink(url: $0, title: item.title) } }
        guard !links.isEmpty else { return input }
        let pages = Dictionary(await projectPages(links).map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        var next = input
        for index in next.items.indices {
            guard let url = next.items[index].url else { continue }
            let known = next.items[index].text.map { $0 + "\n\n" } ?? ""
            next.items[index].text = known + "URL: " + url + (pages[url].map { "\n\n" + $0.text } ?? "")
        }
        return next
    }

    /// Writes `folder`'s `AI Doc.md` (the replaced version into `.history/`), marks it as
    /// Claude's and keeps `CLAUDE.md` current with its date.
    func writeProjectSynthesis(_ folder: String, text: String) throws {
        guard hasLibrary, let store, project(folder) != nil else { throw CancellationError() }
        for url in try store.writeSynthesis(folder: folder, text: text) {
            ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
        }
        let path = folder + "/" + ProjectClaudeFile.synthesisFileName
        if let claudeNotes, !claudeNotes.contains(path) {
            do { try claudeNotes.set(path, written: true) } catch { Self.projectLog.error("AI Doc could not be marked as Claude's.") }
        }
        if let index = snapshot.projects.firstIndex(where: { $0.folder == folder }) {
            snapshot.projects[index].synthesisModified = Date()
            if let meta = store.metadata(path, content: text) { snapshot.projectDocuments[path] = meta }
            syncClaudeFile(snapshot.projects[index])
        }
    }

    /// Body-time accessor: only bytes published by the background scan or our own write.
    func projectSynthesisText(_ folder: String) -> String? {
        guard let project = project(folder), project.hasSynthesis,
              let document = snapshot.projectDocuments[project.synthesisPath], document.contentAvailable else { return nil }
        return document.content
    }

    /// Open as Note's read-only editor (its own `EditorController`, the writer's typography).
    @ObservationIgnored lazy var synthesisEditor: EditorController = {
        let editor = EditorController()
        editor.tableLeadingReserve = detailTableReserve
        madeSynthesisEditor = true
        return editor
    }()
    @ObservationIgnored private var madeSynthesisEditor = false

    /// The detail's left margin a wide table keeps clear, in the detail's coordinates: the project
    /// rail's (`ProjectRail.reserve`) while `projectRailShown` is on screen, else 0. `DetailColumn`
    /// sets it from the same answer it draws the rail with; the editors that can sit beside the
    /// rail (the note, a Claude Code note, the AI Doc) follow it.
    @ObservationIgnored var detailTableReserve: CGFloat = 0 {
        didSet {
            guard detailTableReserve != oldValue else { return }
            editor.tableLeadingReserve = detailTableReserve
            if madeSynthesisEditor { synthesisEditor.tableLeadingReserve = detailTableReserve }
        }
    }

    /// Shows `text` read-only in `synthesisEditor` (only when it differs from what it shows).
    func showSynthesisInEditor(_ text: String) {
        synthesisEditor.setTypography(typography)
        guard synthesisEditor.text != text else { return }
        synthesisEditor.load(text, editable: false)
    }

    /// A Claude Code note as the scan (or the editor's last save) read it (nil: not found).
    func claudeCodeNote(_ path: String) -> SheetMeta? {
        ClaudeCodeNotes.isNotePath(path) ? snapshot.projectDocuments[path] : nil
    }

    /// A Claude Code note's text for Claude, as a note's is sent: each picture paragraph `[image]`.
    func claudeCodeNoteText(_ path: String) -> String? {
        guard let note = snapshot.projectDocuments[path], note.contentAvailable else { return nil }
        return NoteImages.promptText(AIMaterial.text(note.content))
    }

    /// Update: the synthesis of `folder` now.
    func updateProjectSynthesis(_ folder: String) {
        guard isUsable, project(folder) != nil else { return }
        flushSave()
        libraryAI.projectSynthesis.update(folder)
    }

    /// Open as Note: the synthesis full height in the detail, read-only.
    func openProjectSynthesis(_ folder: String) {
        guard isUsable, let project = project(folder), project.hasSynthesis else { return }
        projectReadAllFolder = nil
        flushSave()
        detailPage = nil
        showsProject = nil
        projectPreview = ProjectItem(type: .synthesis, title: "AI Doc", target: project.synthesisPath, subtitle: project.name)
        if usesPhoneStack { phoneShowDetail() }
    }

    /// A citation in the synthesis (a link relative to the project folder, or a web address):
    /// its item opens as it would from the list; anything else is left to the system.
    /// Returns false when the link is not one of the project's.
    @discardableResult
    func openSynthesisLink(_ destination: String, folder: String) -> Bool {
        guard let project = project(folder) else { return false }
        let raw = destination.hasPrefix("<") && destination.hasSuffix(">") ? String(destination.dropFirst().dropLast()) : destination
        guard let target = ProjectFile.target(of: raw, from: project.filePath) else { return false }
        guard let item = projectItems(folder).first(where: { $0.target == target }) else { return false }
        if item.type == .link { return false }
        openProjectItem(item)
        return true
    }

    /// The next revision: the pane's text (the writer's edits included) is saved and becomes the
    /// latest draft Claude revises; the pane is read-only until the document is back. A session
    /// restored after relaunch reads its material again first.
    func reviseDraft(_ instruction: String) {
        flushDraftSave()
        if draft.draftURL != nil, !draftEditor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft.amendLatestDraft(draftEditor.text)
        }
        let revise: (String?) -> Void = { [weak self] material in
            guard let self else { return }
            self.draft.revise(instruction, material: material)
            if self.draft.isWorking { self.draftEditor.isEditable = false }
        }
        guard draft.needsMaterial else { revise(nil); return }
        if let project = draft.projectPath {
            gatherProjectMaterial(project) { material, _ in revise(material) }
        } else {
            revise(draft.sourcePath.flatMap { noteDraftMaterial($0) }?.material ?? "")
        }
    }

    /// A finished document: shown in the pane (the first time) or replacing the pane's text as one
    /// undo step (back to the draft as it was, the writer's edits included), and written to the
    /// draft file outside the library. Nothing is written to the library.
    private func placeDraft(_ text: String, first: Bool) {
        guard draft.sourcePath != nil else { return }
        if first {
            // The document as it streamed in, now editable: the reader's place and selection stay.
            draftEditor.imageFolder = draft.draftURL?.deletingLastPathComponent()
            draftEditor.showStreamed(text)
            draftEditor.isEditable = true
            draftStats = MarkdownText.stats(text)
        } else {
            let viewport = draftEditor.viewportAnchor()
            let kept = draft.turns.dropLast().last?.draft ?? ""
            draftEditor.load(kept, editable: true)
            draftEditor.replace(NSRange(location: 0, length: draftEditor.storage.length), with: text, selecting: NSRange(location: 0, length: 0))
            // No text view (the pane is closed): the text goes in as is.
            if draftEditor.text != text { draftEditor.load(text, editable: true) }
            draftStats = MarkdownText.stats(text)
            // The revision replaced the document it streamed into: the reader stays where they were.
            if let viewport { draftEditor.restoreViewportAnchor(viewport) }
        }
        draftSaveTask?.cancel()
        draftDirty = false
        saveDraftFile(text)
    }

    /// The draft as text in the pane (Keep as Note and Insert at Caret act on it).
    private var draftText: String { draftEditor.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Keep as Note: a draft is on disk, Claude is not writing, the pane has text.
    var canKeepDraft: Bool { isUsable && draft.draftURL != nil && !draft.isWorking && !draft.isPreparing && !draftText.isEmpty }

    /// The pane's Keep as Note (and the phone's write-up page): the draft becomes a note where
    /// `keepClaudeNote` puts it (a project's draft: the Inbox, listed in the project; else beside
    /// the source), recorded as Claude-written before the library lists it, and opens in the
    /// editor; the draft and its session are deleted and the pane hides.
    func keepDraftAsNote() {
        guard canKeepDraft, let store else { return }
        draftSaveTask?.cancel()
        do {
            let path = try keepClaudeNote(draftEditor.text, in: store, source: draft.sourcePath ?? "",
                                          folder: draft.targetFolder, project: draft.projectPath,
                                          title: MarkdownText.titleFromContent(draftEditor.text) ?? "")
            copyDraftImages(draftEditor.text, toNote: path)
            removeDraftFiles()
            showsDraftPane = false
            draftEditorLoad("", editable: false)
            open(path)
            Task { await refresh() }
        } catch { report(error, title: "Couldn't Keep Draft") }
    }

    /// Insert at Caret: a draft and the note itself on the note side (not a project page), writable.
    var canInsertDraft: Bool { canFormat && showsProject == nil && draft.draftURL != nil && !draft.isWorking && !draftText.isEmpty }

    /// The pane's Insert at Caret: the draft into the open note at the caret (after a selection),
    /// a blank line before and after as needed, as one undo step “Insert Draft”. The draft stays.
    func insertDraftAtCaret() {
        guard canInsertDraft else { return }
        guard snapshotBeforeClaudeEdit() else { return }
        if let path = openSheet?.path { copyDraftImages(draftText, toNote: path) }
        let text = editor.text as NSString
        let location = min(NSMaxRange(editor.selection), text.length)
        let insertion = ReadingExchange.insertion(draftText, in: text, at: location)
        editor.replace(NSRange(location: location, length: 0), with: insertion.text,
                       selecting: NSRange(location: location + insertion.caret, length: 0), undoName: "Insert Draft")
        flushSave()
    }

    /// The pane's Discard Draft: the draft and its session are deleted, no confirmation (the text is
    /// Claude's, in the pane until now); the pane stays, empty, for a new brief.
    func discardDraft() {
        removeDraftFiles()
        draftEditorLoad("", editable: false)
    }

    /// Deletes the session's draft folder and forgets the session.
    private func removeDraftFiles() {
        polishSaveTask?.cancel()
        polishSaveTask = nil
        if let id = draft.sessionID, let root = draftsRoot { DraftStore.remove(id, in: root) }
        if let folder = draft.projectPath { savedProjectDrafts[folder] = nil; draftCacheRevision &+= 1 }
        draft.reset()
        draftSaveTask?.cancel()
        draftDirty = false
    }

    /// Writes `text` and the session beside it (outside the library).
    private func saveDraftFile(_ text: String) {
        guard let root = draftsRoot, let session = draft.session() else { return }
        do {
            try DraftStore.save(session, text: text, in: root)
            if let folder = session.projectPath { savedProjectDrafts[folder] = (session, text); draftCacheRevision &+= 1 }
        } catch { report(error, title: "Couldn't Save Draft") }
    }

    /// Shows `text` in the pane's editor (no undo history, no save) with its word count.
    private func draftEditorLoad(_ text: String, editable: Bool) {
        draftEditor.imageFolder = draft.draftURL?.deletingLastPathComponent()
        draftEditor.load(text, editable: editable)
        draftStats = MarkdownText.stats(text)
    }

    /// The pane's editor as the session stands: the document streaming in (read-only), else the
    /// draft file, else empty.
    private func reloadDraftEditor() {
        draftSaveTask?.cancel()
        draftDirty = false
        if draft.isWorking {
            draftEditorLoad(draft.streamingText, editable: false)
        } else if let url = draft.draftURL, let text = try? MaterializedFile.string(url, encoding: .utf8) {
            draftEditorLoad(text, editable: true)
        } else {
            draftEditorLoad("", editable: false)
        }
    }

    /// The document so far, in the pane's editor while Claude writes (the pane calls this as it arrives).
    func showDraftStream() {
        guard draft.isWorking, !draft.streamingText.isEmpty, !draftEditorAppend(draft.streamingText) else { return }
        draftEditorLoad(draft.streamingText, editable: false)
    }

    /// A reply streaming into the pane's read-only editor grew: only its new end is added (the
    /// reader's scroll position and selection stay). False when it must be loaded instead.
    private func draftEditorAppend(_ text: String) -> Bool {
        guard draftEditor.appendStreamed(text) else { return false }
        draftStats = MarkdownText.stats(text)
        return true
    }

    /// Stop or an error: the pane goes back to the last kept draft, editable when there is one.
    private func restoreDraftEditor() {
        draftEditorLoad(draft.latestDraft ?? "", editable: draft.latestDraft != nil)
    }

    /// The writer typed in the pane: saved after the same 600 ms pause as the note.
    private func draftTextDidChange() {
        draftDirty = true
        draftStats = MarkdownText.stats(draftEditor.text)
        draftSaveTask?.cancel()
        draftSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flushDraftSave()
        }
    }

    /// Writes the pane's unsaved text to the draft file now (also from every `flushSave`).
    func flushDraftSave() {
        flushPolishSave()
        draftSaveTask?.cancel()
        draftSaveTask = nil
        guard draftDirty, draft.draftURL != nil else { return }
        draftDirty = false
        saveDraftFile(draftEditor.committedText)
    }

    private func besideTextDidChange() {
        guard besidePath != nil else { return }
        besideDirty = true
        if !besideEditor.isQuietEdit { besideTypedSinceSave = true }
        besideSaveTask?.cancel()
        besideSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flushBesideSave()
        }
    }

    /// The right note uses the same coordinated library writer, rename convention, outside-version
    /// rule and snapshot update as the left note (a Claude Code note among the project's documents,
    /// never renamed), but tracks its own dirty state and debounce.
    func flushBesideSave() {
        besideSaveTask?.cancel()
        besideSaveTask = nil
        guard besideDirty, let path = besidePath, let store else { return }
        let content = besideEditor.committedText
        do {
            try requireNoteConnections()
            keepVersionWrittenElsewhere(path, synced: besideSynced, store: store)
            let newPath = try store.writeSheet(path, content: content)
            let meta = store.metadata(newPath, content: content)
            let typed = besideTypedSinceSave
            let before = besideSynced.text
            besideDirty = false
            besideSynced = SyncedFile(text: content, mtime: meta?.mtime)
            if newPath != path {
                remapConnection(from: path, to: newPath, title: MarkdownText.titleFromContent(content))
                besidePath = newPath
            }
            noteSavedFromEditor(path: newPath, before: before, after: content)
            let isProjectDoc = ClaudeCodeNotes.isNotePath(newPath) || ProjectHighlightsPage.isPagePath(newPath)
            if typed, !isProjectDoc { suggestProjects(path: newPath, text: content) }
            if let meta,
               isProjectDoc ? snapshot.upsertProjectDocument(meta) : snapshot.upsert(meta, replacing: path),
               let url = store.fileURL(newPath) {
                ownWrites.recordWrite(url, mtime: meta.mtime)
                if newPath != path, let old = store.fileURL(path) { ownWrites.recordRemoval(old) }
            } else { scheduleRefresh() }
        } catch { report(error, title: "Couldn't Save Note") }
    }

    /// The draft's source or project moved: the session (and its folder) follows.
    private func remapDraft(from: String, to: String, descendants: Bool) {
        guard let oldID = draft.sessionID, draft.remap(from: from, to: to, descendants: descendants),
              let newID = draft.sessionID, newID != oldID, let root = draftsRoot else { return }
        let old = DraftStore.folder(oldID, in: root), new = DraftStore.folder(newID, in: root)
        guard FileManager.default.fileExists(atPath: old.path) else { return }
        try? FileManager.default.removeItem(at: new)
        do {
            try FileManager.default.moveItem(at: old, to: new)
            if let text = draft.latestDraft { saveDraftFile(draftDirty ? draftEditor.text : text) }
        } catch { report(error, title: "Couldn't Save Draft") }
    }

    /// A meeting picked from the Granola list by its API id: a note already in the library is
    /// linked or added at once; any other is brought in by the meeting import (no link to
    /// resolve), then added to the project, or linked at the caret of the note that was open.
    /// The returned task includes that final link, which happens after the ledger publishes.
    @discardableResult
    func pickGranolaMeeting(id: String) -> Task<Void, Never>? {
        showGranolaPicker = false
        let target = granolaPickerTarget
        if let entry = granola.ledger.entries[id], GranolaMeetingBrowser.isInLibrary(entry) {
            return pickedGranolaMeeting(entry)
        }
        guard GranolaNoteID.isWellFormed(id) else {   // Get Note would answer 400: nothing is asked
            errorTitle = "Couldn't Bring In the Meeting"
            errorMessage = GranolaNoteID.unservableStatus + "."
            return nil
        }
        let notePath = openSheet?.path
        return Task { [weak self] in
            guard let self, self.isUsable else { return }
            guard await self.granola.meetingEntry(forNoteID: id) != nil else {
                self.errorTitle = "Couldn't Bring In the Meeting"
                self.errorMessage = self.granola.hasKey ? "Granola didn't return this meeting. Try again in a moment."
                                                        : GranolaMeetingLink.noKeySubtitle + "."
                return
            }
            switch target {
            case .project(let folder):
                await self.materializeMeeting(id: id, addTo: folder, openWhenReady: false)
            case .caret:
                if case .ready(let entry) = await self.materializeMeeting(id: id, addTo: nil, openWhenReady: false),
                   self.openSheet?.path == notePath {
                    self.insertGranolaLink(title: entry.title, path: entry.path)
                }
            }
        }
    }

    /// The Granola picker's choice, to the caret or the project it was opened for.
    @discardableResult
    func pickedGranolaMeeting(_ entry: GranolaLedger.Entry) -> Task<Void, Never>? {
        showGranolaPicker = false
        switch granolaPickerTarget {
        case .caret:
            insertGranolaLink(title: entry.title, path: entry.path)
            if let id = granola.meetingID(for: entry.path) {
                return Task { [weak self] in
                    _ = await self?.materializeMeeting(id: id, addTo: nil, openWhenReady: false)
                }
            }
        case .project(let folder): addMeetingToProject(folder: folder, entry: entry)
        }
        return nil
    }

    /// Format > Insert Granola Meeting…: a link to a synced meeting at the caret.
    func insertGranolaLink(title: String, path: String) {
        guard canFormat, let from = openSheet?.path else { return }
        let dest = GranolaSync.relativeLink(from: from, to: path)
        let label = title.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        editor.insertAtCaret("[\(label)](\(dest))")
    }

    // MARK: Editor + saving
    @ObservationIgnored let editor = EditorController()
    @ObservationIgnored private var dirty = false { didSet { if !dirty { typedSinceSave = false } } }
    /// The unsaved changes include the writer's own edit (typing, pasting, a command he ran on the
    /// text), not only the app's quiet ones (a transcript filled in, Add to…): only then does the
    /// save ask Claude where the note belongs (`suggestProjects`).
    @ObservationIgnored private var typedSinceSave = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var statsTask: Task<Void, Never>?

    /// The word count follows typing: at once for ordinary notes, after a short
    /// pause for long ones (counting 650 KB costs ~5 ms, too much per keystroke).
    private func updateStatsSoon() {
        statsTask?.cancel()
        #if os(macOS)
        let ns = editor.storage.nsString
        guard ns.length > AppSettings.liveStatsLimit else {
            stats = MarkdownText.stats(ns as String)
            return
        }
        #endif
        // iPhone / iPad: the count over the whole note waits for a pause in typing, like a long
        // note's on the Mac; per keystroke it was most of `textDidChange` (typing audit, 2026-10-31).
        statsTask = Task { [weak self] in
            try? await Task.sleep(for: AppSettings.statsIdleDelay)
            guard !Task.isCancelled, let self else { return }
            await self.countStats()
        }
    }

    /// A note just opened: its outline and word count. A long note's (over `liveStatsLimit`, the
    /// size whose count is too slow per keystroke) are counted off the main thread right after, so
    /// its text paints first (2026-11-14: both ran over the whole note before the first paint); a
    /// shorter note's at once, as before. Until then the bar keeps the last note's numbers.
    private func countOpenedNote(_ content: String) {
        guard (content as NSString).length > AppSettings.liveStatsLimit else {
            updateOutline()
            stats = MarkdownText.stats(content)
            return
        }
        splitSuggestionFollowsOpenNote()
        statsTask?.cancel()
        outlineTask?.cancel()
        outlineTask = Task { [weak self] in await self?.findOutline() }
        statsTask = Task { [weak self] in await self?.countStats(always: true) }
    }

    /// The open note's word count, counted off the main thread from a copy of its text (2026-11-14:
    /// ~5 ms per 650 KB on main at every pause). Published only if the text is still the one counted
    /// and the count changed (`always`: even when equal, so a note just opened is asked about).
    private func countStats(always: Bool = false) async {
        let text = editor.text
        let edits = editor.storage.characterEditCount
        let counted = await Task.detached(priority: .userInitiated) { MarkdownText.stats(text) }.value
        guard !Task.isCancelled, editor.storage.characterEditCount == edits, always || counted != stats else { return }
        stats = counted
    }
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var pendingRestore = false
    /// One alert per run of failed scans, not one per refresh.
    @ObservationIgnored private var scanFailureReported = false
    /// What one editor last read from or wrote to its note's file: the text and the file's date
    /// then (nil when not known). The save judges “written elsewhere” against this, never the
    /// library scan's date, which a rescan moves (`keepVersionWrittenElsewhere`).
    struct SyncedFile: Equatable {
        var text = ""
        var mtime: Date?
    }
    /// The left editor's file as last read or written, to tell our writes from external ones.
    @ObservationIgnored private var lastSynced = SyncedFile()
    /// Browser opening (a meeting in Granola, a web link in a note) is injected so tests can prove
    /// a meeting-document open never escapes.
    @ObservationIgnored let externalURLOpener: (URL) -> Bool

    private static let lastSheetKey = "ecpad.lastSheet"
    static let drawerKey = "ecpad.drawerOpen"
    static let focusKey = "ecpad.focus"
    static let typewriterKey = "ecpad.typewriter"
    static let typewriterPositionKey = "ecpad.typewriterPosition"
    static let focusUnitKey = "ecpad.focusOn"

    init(lock: AppLock? = nil, granola: GranolaController? = nil, voice: VoiceMemoController? = nil,
         dictation: DictationTranscribing? = nil,
         connectionURL: @escaping (URL) -> URL = NoteConnections.url,
         loadConnectionRecords: @escaping @Sendable (URL) throws -> [NoteConnection] = { try NoteConnections.loadRecords($0) },
         libraryAI: LibraryAIController? = nil, aiActivation: LibraryAIActivation? = nil,
         datingExport: DatingExportController? = nil,
         personalOSCapture: PersonalOSCaptureController? = nil,
         personalOSActivities: PersonalOSActivitiesController? = nil,
         readLater: ReadLaterController? = nil,
         captureInbox: CaptureInboxController? = nil,
         pinsURL: @escaping (URL) -> URL = NotePins.url,
         journalURL: @escaping (URL) -> URL = JournalNote.url,
         sharedSettingsURL: @escaping (URL) -> URL = SharedLibrarySettings.url,
         openLoopsURL: @escaping (URL) -> URL = OpenLoopSends.url,
         claudeNotesURL: @escaping (URL) -> URL = ClaudeNoteLedger.legacyURL,
         sharedClaudeNotesURL: @escaping (URL) -> URL = ClaudeNoteLedger.url,
         voiceNotesURL: ((URL) -> URL)? = nil,
         splitSuggestionsURL: ((URL) -> URL)? = nil,
         draftsURL: @escaping (URL) -> URL = DraftStore.directory,
         projectSuggestions: ProjectSuggestionController? = nil,
         scopeDefaults: UserDefaults? = nil,
         historyStore: @escaping (URL, URL) -> NoteHistoryStore = {
             NoteHistoryStore(library: $0, accessRoot: $1, deviceName: NoteHistoryDevice.name)
         },
         saveLibraryLocation: @escaping (URL, String?) throws -> Void = { try LibraryLocation.save($0, subpath: $1) },
         restoreLibraryLocation: @escaping () -> LibraryLocation.Saved? = { LibraryLocation.resolveSavedLocation() },
         clearLibraryLocation: @escaping () -> Void = { LibraryLocation.clear() },
         libraryStateRoot: URL? = KeychainItem.isTestHost ? nil : LibraryStateCopy.defaultRoot,
         cloudLibrary: CloudLibrary? = nil,
         automaticCloudLibrarySource: URL? = AppModel.defaultAutomaticCloudLibrarySource,
         onDeviceLibraryURL: URL? = AppModel.defaultOnDeviceLibraryURL,
         onDeviceName: String? = nil,
         restoreICloudLibrarySelection: @escaping () -> Bool = {
             #if os(iOS)
             !KeychainItem.isTestHost && UserDefaults.standard.bool(forKey: "ECPadUsesICloudLibrary")
             #else
             false
             #endif
         },
         rememberedCloudDocuments: @escaping () -> URL? = {
             guard !KeychainItem.isTestHost, let path = UserDefaults.standard.string(forKey: AppModel.cloudDocumentsKey) else { return nil }
             return URL(fileURLWithPath: path, isDirectory: true)
         },
         rememberCloudDocuments: @escaping (URL?) -> Void = { url in
             guard !KeychainItem.isTestHost else { return }
             if let url { UserDefaults.standard.set(url.path, forKey: AppModel.cloudDocumentsKey) }
             else { UserDefaults.standard.removeObject(forKey: AppModel.cloudDocumentsKey) }
         },
         cloudSignedIn: @escaping () -> Bool = { FileManager.default.ubiquityIdentityToken != nil },
         saveICloudLibrarySelection: @escaping (Bool) -> Void = {
             #if os(iOS)
             if !KeychainItem.isTestHost { UserDefaults.standard.set($0, forKey: "ECPadUsesICloudLibrary") }
             #endif
         },
         startsCloudOfferMonitor: Bool = !KeychainItem.isTestHost,
         cloudOfferMonitor: ((URL, @escaping () -> Void) -> any CloudLibraryOfferMonitoring)? = nil,
         migrateLibrary: @escaping @Sendable (URL, URL, @escaping @Sendable (CloudLibraryMigration.Progress) -> Void) async throws -> CloudLibraryMigration.Summary = {
             source, destination, progress in
             try await CloudLibraryMigration.copy(from: source, to: destination, progress: progress)
         },
         makeLibraryStore: @escaping (URL, URL) -> LibraryStore = { LibraryStore(root: $0, accessRoot: $1) },
         readSheet: @escaping (LibraryStore, String) throws -> String = { try $0.read($1).content },
         // A default argument is evaluated before the stored properties' initial values, so
         // iCloud's preferences are in UserDefaults before `themeMode`, `typography`… read them.
         preferenceMirror: AppPreferenceMirror? = AppPreferenceMirror.started(),
         externalURLOpener: ((URL) -> Bool)? = nil,
         markupRevisionRequest: @escaping () -> AIImageStreamingRequest? = { AIRouter().visionStream(for: .markupRevision) }) {
        let preferences = preferenceMirror
        self.makeLibraryStore = makeLibraryStore
        self.readSheet = readSheet
        self.projectSuggestions = projectSuggestions ?? ProjectSuggestionController()
        self.lock = lock ?? AppLock()
        self.dictation = DictationController(transcriber: dictation ?? LiveDictation())
        #if os(macOS)
        self.loginItem = LoginItem()
        #endif
        self.granola = granola ?? GranolaController(deferLoading: true)
        self.libraryAI = libraryAI ?? LibraryAIController()
        self.datingExport = datingExport ?? DatingExportController()
        self.personalOSCapture = personalOSCapture ?? PersonalOSCaptureController()
        self.personalOSActivities = personalOSActivities ?? PersonalOSActivitiesController()
        self.readLater = readLater ?? ReadLaterController()
        self.captureInbox = captureInbox ?? CaptureInboxController()
        self.aiActivation = aiActivation
        self.pinsURL = pinsURL
        self.journalURL = journalURL
        self.sharedSettingsURL = sharedSettingsURL
        self.openLoopsURL = openLoopsURL
        self.claudeNotesURL = claudeNotesURL
        self.sharedClaudeNotesURL = sharedClaudeNotesURL
        // Beside the Claude-written ledger unless given (tests keep both in their temp folder).
        self.voiceNotesURL = voiceNotesURL ?? { claudeNotesURL($0).deletingLastPathComponent().appendingPathComponent(NotePathLedger.voiceFileName) }
        self.splitSuggestionsURLForLibrary = splitSuggestionsURL ?? {
            claudeNotesURL($0).deletingLastPathComponent().appendingPathComponent(NoteSplitSuggestionState.fileName)
        }
        self.draftsURL = draftsURL
        self.scopeDefaults = scopeDefaults
        self.sidebarFolds = SidebarFolds(defaults: scopeDefaults ?? .standard)
        self.makeNoteHistory = historyStore
        self.saveLibraryLocation = saveLibraryLocation
        self.restoreLibraryLocation = restoreLibraryLocation
        self.clearLibraryLocation = clearLibraryLocation
        self.libraryStateRoot = libraryStateRoot
        // Tests never ask the system for the real iCloud container.
        self.cloudLibrary = cloudLibrary ?? (KeychainItem.isTestHost ? CloudLibrary(containerURL: { nil }) : CloudLibrary())
        self.automaticCloudLibrarySource = automaticCloudLibrarySource
        self.onDeviceLibraryURL = onDeviceLibraryURL
        #if os(iOS)
        self.onDeviceName = onDeviceName ?? (UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")
        #else
        self.onDeviceName = onDeviceName ?? "Device"
        #endif
        self.restoreICloudLibrarySelection = restoreICloudLibrarySelection
        self.rememberedCloudDocuments = rememberedCloudDocuments
        self.rememberCloudDocuments = rememberCloudDocuments
        self.cloudSignedIn = cloudSignedIn
        self.saveICloudLibrarySelection = saveICloudLibrarySelection
        self.startsCloudOfferMonitor = startsCloudOfferMonitor
        self.makeCloudOfferMonitor = cloudOfferMonitor ?? {
            CloudLibraryDownloads(root: $0, scan: { _ in [] }, request: { _ in }, onRemoteChange: $1)
        }
        self.migrateLibrary = migrateLibrary
        self.preferenceMirror = preferences
        self.externalURLOpener = externalURLOpener ?? { url in
            #if os(macOS)
            return NSWorkspace.shared.open(url)
            #else
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            return true
            #endif
        }
        self.markupRevisionRequest = markupRevisionRequest
        self.scope = scopeDefaults.map(NoteScope.load) ?? .all
        // The Projects | Folders switcher is gone (2026-11-20): its remembered space with it.
        scopeDefaults?.removeObject(forKey: Self.retiredSidebarSpaceKey)
        self.connectionURL = connectionURL
        self.loadConnectionRecords = loadConnectionRecords
        let capture = self.personalOSCapture, ai = self.libraryAI
        self.personalOSActivities.origin = { capture.origin }
        let activitiesController = self.personalOSActivities, readLaterController = self.readLater
        let inboxController = self.captureInbox
        readLaterController.origin = { capture.origin }
        inboxController.origin = { capture.origin }
        capture.onSettingsChange = { [weak activitiesController, weak readLaterController, weak inboxController] in
            activitiesController?.settingsChanged()
            readLaterController?.settingsChanged()
            inboxController?.settingsChanged()
        }
        #if os(macOS)
        // The iPhone's copy of Insights carries each person's Personal OS name and link.
        let activities = self.personalOSActivities, insights = self.libraryAI.insights
        insights.personalOSLinks = { [weak activities] in activities?.links(for: $0) }
        activities.onDirectoryChange = { [weak insights] in insights?.shareLinks() }
        #endif
        if self.personalOSActivities.request == nil { self.personalOSActivities.request = { ai.requestForNoteTitle() } }
        self.personalOSCapture.onSendStatus = { [weak self] message in
            guard let self else { return }
            self.showJournalStatus(message, clears: !self.personalOSCapture.isWorking)
        }
        editor.onChange = { [weak self] in self?.textDidChange() }
        editor.onHandwritingChange = { [weak self] in self?.handwritingInkChanged() }
        markup.onPackagesChanged = { [weak self] in self?.noteMarkupsChanged() }
        if let systemSharer = pdfShare.sharer as? SystemNotePDFSharer {
            systemSharer.onSaveError = { [weak self] error in self?.report(error, title: "Couldn't Save PDF") }
            #if os(iOS)
            systemSharer.presentURL = { [weak self] url in self?.exportShare = ExportShare(url: url) }
            #endif
        }
        #if os(iOS)
        editor.onHandwritingToolsShown = { [weak self] shown in
            guard let self, self.handwriting.toolsShown != shown else { return }
            self.handwriting.toolsShown = shown
        }
        editor.onHandwritingPickerCoversTop = { [weak self] covers in
            guard let self, self.handwriting.pickerCoversTop != covers else { return }
            self.handwriting.pickerCoversTop = covers
        }
        editor.onFirstResponderChange = { [weak self] in self?.editorIsFirstResponder = $0 }
        besideEditor.onFirstResponderChange = { [weak self] in self?.besideEditorIsFirstResponder = $0 }
        #endif
        editor.saveImages = { [weak self] images in self?.saveNoteImages(images) }
        draftEditor.saveImages = { [weak self] images in self?.saveDraftImages(images) }
        besideEditor.saveImages = { [weak self] images in self?.saveBesideImages(images) }
        self.libraryAI.onChange = { [weak self] in
            guard let self else { return }
            // Opening a library clears the AI controller before the first scan. Do not let that
            // transient empty state discard a persisted scope; the completed scan validates it.
            if self.snapshotVersion > 0 { self.validateScope() }
            self.pushMarginNotes()
        }
        self.libraryAI.margins.onChange = { [weak self] path in self?.marginCommentsChanged(path) }
        self.libraryAI.margins.context = { [weak self] path in self?.marginContext(for: path) ?? .init() }
        self.libraryAI.margins.excluded = { [weak self] path in self?.isExcludedFromAI(path) ?? false }
        #if os(macOS)
        editor.onScrollerWidthChange = { [weak self] width in self?.editorScrollerWidth = width }
        #endif
        #if os(iOS)
        // The Simulator has no key: UI tests launch with `-ecpad.marginTestNotes YES`.
        if UserDefaults.standard.bool(forKey: "ecpad.marginTestNotes") { self.libraryAI.useLocalMarginReplies() }
        self.libraryAI.margins.wanted = { [weak self] _ in self?.marginNotesWanted ?? false }
        editor.onMarginRoomChange = { [weak self] in self?.pushMarginNotes() }
        #endif
        self.libraryAI.reading.excluded = { [weak self] path in self?.isExcludedFromAI(path) ?? false }
        editor.onOpenConversation = { [weak self] seed in self?.replyToMarginNote(seed) }
        threads.streamProvider = { [weak self] in
            self?.libraryAI.streamClient(role: .thinking, maxTokens: MarginThreadEngine.maxTokens)
        }
        threads.persona = { [weak self] in self?.libraryAI.persona ?? .default }
        threads.context = { [weak self] path in self?.threadContext(path) }
        threads.onChange = { [weak self] in self?.pushMarginNotes() }
        threads.directoryProvider = { [weak self] in self?.libraryAI.threadsDirectory }
        #if os(macOS)
        editor.onTextClick = { [weak self] in
            guard let self, self.threads.focusedID != nil else { return }
            self.threads.collapse()
        }
        #endif
        self.libraryAI.exchange.context = { [weak self] path, seed in
            self?.claudeContext(path: path, seed: seed) ?? .note(NoteContext(title: "", text: ""))
        }
        self.libraryAI.reading.context = { [weak self] path, text in
            self?.readingContext(path: path, text: text) ?? ReadingController.Context(title: "", text: text)
        }
        self.libraryAI.reading.noteText = { [weak self] path in self?.storedText(path) }
        let synthesis = self.libraryAI.projectSynthesis
        // Never the Read Later project (hundreds of other people's articles): no automatic AI Doc.
        synthesis.folders = { [weak self] in
            guard let self else { return [] }
            let readLater = self.readLaterLedgerView.projectFolder
            return self.snapshot.projects.map(\.folder).filter { $0 != readLater }
        }
        synthesis.input = { [weak self] folder in self?.projectSynthesisInput(folder) }
        synthesis.withPages = { [weak self] input in await self?.projectSynthesisWithPages(input) ?? input }
        synthesis.write = { [weak self] folder, text in try self?.writeProjectSynthesis(folder, text: text) }
        self.libraryAI.projectKinds.candidates = { [weak self] change in self?.projectKindCandidates(change) ?? [] }
        self.libraryAI.projectTags.projects = { [weak self] change in self?.projectTagCandidates(change) ?? [] }
        // Claude's kinds and tags are part of what an AI Doc reads: the projects listing them are looked at again.
        self.libraryAI.projectKinds.onClassified = { [weak self] targets in
            guard let self else { return }
            let paths = Set(targets.map { JournalPassages.split($0).path })
            let folders = ProjectMaterialChange.touched(previous: self.snapshot.projects, projects: self.snapshot.projects, paths: paths)
            if !folders.isEmpty { synthesis.materialChanged(.folders(folders)) }
        }
        self.libraryAI.projectTags.onTagged = { folder in synthesis.materialChanged(.folders([folder])) }
        synthesis.afterSynthesis = { [weak self] folder, input in await self?.refreshProjectPeople(folder, input: input) }
        let sessions = self.libraryAI.sessionAnalysis
        sessions.input = { [weak self] path, project in self?.sessionAnalysisInput(path, project: project) }
        sessions.write = { [weak self] path, analysis, hash in
            guard let self else { throw CancellationError() }
            try self.writeSessionAnalysis(path, analysis: analysis, sourceHash: hash)
        }
        self.projectSuggestions.projects = { [weak self] in self?.suggestionCandidates() ?? [] }
        self.projectSuggestions.noteText = { [weak self] path, text in self?.suggestionText(path: path, text: text) }
        self.projectSuggestions.excluded = { [weak self] path in self?.isExcludedFromAI(path) ?? true }
        self.projectSuggestions.request = { [weak self] in self?.libraryAI.structuredClient(role: .reading) }
        self.projectSuggestions.model = { [weak self] in self?.libraryAI.modelName ?? AIModels.standard.reading }
        // Filing asks only with Library AI on (and a key: `request`), and only about notes it could file.
        self.projectSuggestions.allowed = { [weak self] in self.map { $0.hasLibrary && $0.backgroundWorkAllowed && $0.libraryAI.enabled } ?? false }
        self.projectSuggestions.wanted = { [weak self] path in self?.mayAutoFile(path) ?? false }
        self.projectSuggestions.answered = { [weak self] path, entry in self?.autoFileAnswered(path, entry: entry) }
        self.projectSuggestions.folders = { [weak self] path in self?.filingFolders(for: path) ?? [] }
        self.dictation.read = { [weak self] target in
            guard let self else { return "" }
            switch target {
            case .projectBox: return self.projectBoxText
            case .claudeField: return self.claudeField
            case .questionAnswer: return self.questionAnswer
            case .polishAnswer(let id): return self.draft.polish?.questions.first { $0.id == id }?.answer ?? ""
            case .thread(let id): return self.threads.fields[id] ?? ""
            }
        }
        self.dictation.write = { [weak self] target, text in
            switch target {
            case .projectBox: self?.projectBoxText = text
            case .claudeField: self?.claudeField = text
            case .questionAnswer: self?.questionAnswer = text
            case .polishAnswer(let id): self?.draft.setAnswer(id, text)
            case .thread(let id): self?.threads.fields[id] = text
            }
        }
        self.libraryAI.projectExchange.context = { [weak self] _, _ in .project(self?.projectAskContext ?? ProjectContext(title: "", material: "")) }
        editor.onHideMarginNote = { [weak self] id, text in self?.hideMarginNote(paragraphID: id, text: text) }
        enhance.streamProvider = { [weak self] in
            self?.libraryAI.streamClient(role: .thinking, maxTokens: EnhanceEngine.maxTokens)
        }
        enhance.persona = { [weak self] in self?.libraryAI.persona ?? .default }
        #if os(macOS)
        editor.selectionPopoverClosed = { [weak self] in self?.selectionPopoverClosed() }
        #endif
        editor.selectionBarFocusMode = isFocus
        editor.onSelectionCommand = { [weak self] command in
            switch command {
            case .enhance: self?.enhanceSelection()
            case .ask: self?.askAboutSelection()
            case .comment: self?.commentOnSelection()
            case .highlight: self?.highlightSelection()
            case .removeHighlight: self?.removeSelectionHighlight()
            case .addTo: self?.beginAddTo()
            case .openLink: self?.openLinkAtSelection()
            }
        }
        #if os(macOS)
        editor.onSelectionChange = { [weak self] in self?.refreshMenuHighlightAction() }
        #endif
        editor.canRunSelectionCommand = { [weak self] command in
            guard let self else { return false }
            switch command {
            case .enhance: return self.canEnhanceSelection
            case .ask: return self.canAskAboutSelection
            case .comment: return self.canComment
            case .highlight: return self.selectionHighlightAction == .highlight
            case .removeHighlight: return self.selectionHighlightAction.removes != nil
            case .addTo: return self.canAddSelection
            case .openLink: return self.linkAtSelection != nil
            }
        }
        draft.streamProvider = { [weak self] in
            self?.libraryAI.streamClient(role: .thinking, maxTokens: DraftEngine.maxTokens)
        }
        draft.persona = { [weak self] in self?.libraryAI.persona ?? .default }
        draft.onDraft = { [weak self] text, first in self?.placeDraft(text, first: first) }
        draft.onStopped = { [weak self] in self?.restoreDraftEditor() }
        draft.root = { [weak self] in self?.draftsRoot }
        draft.structuredProvider = { [weak self] in self?.libraryAI.structuredClient(role: .thinking) }
        draft.onPolishChanged = { [weak self] in self?.polishChanged() }
        live.streamProvider = { [weak self] model in self?.libraryAI.liveClient(model: model.rawValue) }
        live.persona = { [weak self] in self?.libraryAI.persona ?? .default }
        live.onText = { [weak self] text, changed, streaming in self?.placeLiveVersion(text, changed: changed, streaming: streaming) }
        live.onPersist = { [weak self] in self?.saveLiveFile() }
        draftEditor.accessibilityTitle = "Draft"
        draftEditor.marginsVisible = false
        draftEditor.topPadding = Theme.standard.draftPaneEditorPadTop
        // Write It Up and Live: the text, the pane's controls and its footer share one left edge.
        draftEditor.sidePadding = Theme.standard.space5
        draftEditor.staysAtStart = true
        draftEditor.onChange = { [weak self] in self?.draftTextDidChange() }
        besideEditor.onChange = { [weak self] in self?.besideTextDidChange() }
        // The right note's undo is its own on every platform (on iOS a text view otherwise shares
        // the window's stack with the left note).
        besideEditor.ownUndoManager = UndoManager()
        #if os(macOS)
        draftEditor.ownUndoManager = UndoManager()
        #endif
        self.voice = voice ?? VoiceMemoController(recorder: FallbackVoiceRecorder(), transcriber: SpeechVoiceTranscriber(),
                                                   directory: { [weak self] in self?.libraryURL.map(VoiceMemoStore.directory(for:)) })
        self.voice.onTranscript = { [weak self] text, date, recording, destination in
            guard let self else { throw CancellationError() }
            // The format is read with the destination, when the words are ready.
            return try await self.writeVoiceMemo(transcript: text, date: date, destination: destination, format: self.voice.format,
                                                 recording: recording)
        }
        // Label New Recordings Automatically never runs while a recording is being made.
        self.voice.onStageChange = { [weak self] stage in self?.voiceStageChanged(stage) }
        #if os(iOS)
        let keepAlive = ContinuedLabelling()
        keepAlive.onExpire = { [weak self] in self?.interruptAutoLabel() }
        self.autoLabelKeepAlive = keepAlive
        #endif
        self.libraryAI.conversations.context = { [weak self] conversation, isCurrent in
            guard let self else { throw CancellationError() }
            return try await self.chatContext(for: conversation, isCurrent: isCurrent)
        }
        #if os(macOS)
        self.libraryAI.insights.onDiscuss = { [weak self] note in self?.discuss(note) }
        #endif
        self.granola.onFoldersLoaded = { [weak self] in self?.updateDatingExport() }
        editor.onEscape = { [weak self] in self?.exitFocus() ?? false }
        #if os(macOS)
        editor.onFocusChange = { [weak self] focused in
            if self?.noteEditorFocused != focused { self?.noteEditorFocused = focused }
        }
        #endif
        pushTypewriter()
        pushMarginNotes()
        markup.renderTheme = Theme.standard.with(typography)
        editor.setTypography(typography)
        draftEditor.setTypography(typography)
        historyEditor.setTypography(typography)
        besideEditor.setTypography(typography)
        self.lock.onUnlock = { [weak self] in
            guard let self else { return }
            #if os(macOS)
            // A background write made while locked is already in the editor; this catches any other.
            self.reconcileOpenSheet()
            #endif
            // Library AI and the exports run only unlocked on iOS (the one-time Claude setup handoff
            // waits for unlock on the Mac): told here, not by a rescan after Face ID.
            self.updateLibraryAI()
            self.updateDatingExport()
            self.reopenVoiceMemoAfterUnlock()  // a memo the relock hid comes back
            self.startPendingVoiceShortcut()  // a Shortcut's recording waits for unlock
            self.showHomeAfterAwayIfPending()  // and so does Home after a long absence
        }
        preferences?.onExternalChange = { [weak self] _ in KeychainItem.forgetCachedValues(); self?.reloadAppPreferences() }
    }

    /// Another device changed an app-wide preference (`AppPreferenceMirror`).
    private func reloadAppPreferences() {
        themeMode = ThemeMode(rawValue: UserDefaults.standard.string(forKey: "ecpad.theme") ?? "") ?? .system
        typography = TypographyPreferences.load()
        typewriterScrolling = UserDefaults.standard.bool(forKey: Self.typewriterKey)
        typewriterPosition = TypewriterPosition(rawValue: UserDefaults.standard.string(forKey: Self.typewriterPositionKey) ?? "") ?? .middle
        focusUnit = FocusUnit(rawValue: UserDefaults.standard.string(forKey: Self.focusUnitKey) ?? "") ?? .off
        libraryAI.reloadAppPreferences()
    }

    var hasLibrary: Bool { libraryURL != nil }
    var nestedLibraryCandidate: String? { snapshot.nestedLibraryCandidate }

    // MARK: - Library lifecycle

    func bootstrap() {
        guard !isBootstrapped else { return }
        isBootstrapped = true
        #if DEBUG
        ExceptionTrace.install()
        #endif
        themeMode.apply()
        // Pending meeting cards say whether this device can bring them in: the key is read off
        // the main actor, then the state is set from memory.
        Task { [weak self] in
            await KeychainItem.warm([.granolaKey])
            self?.granola.refreshKeyState()
        }
        defer {
            #if os(macOS)
            startBackgroundSync()
            #endif
            lock.unlockedWithoutPrompt()
        }
        if let saved = restoreLibraryLocation() {
            // A picked folder stays the library (no silent switching); an iCloud library is offered.
            Task {
                await openLibrary(saved.url, accessURL: saved.accessURL, subpath: saved.subpath, persist: false, kind: .folder)
                await offerCloudLibrary()
            }
            return
        }
        // The folder iCloud gave last time opens at once while iCloud is asked again in the
        // background (the window stayed blank for the whole lookup); a different answer opens
        // that one, and none is handled as a launch without iCloud.
        var isDirectory: ObjCBool = false
        if let remembered = rememberedCloudDocuments(), cloudSignedIn(),
           FileManager.default.fileExists(atPath: remembered.path, isDirectory: &isDirectory), isDirectory.boolValue {
            Task {
                async let documents = resolveCloudDocuments()
                await openFromCloudDocuments(remembered)
                await confirmCloudDocuments(await documents, opened: remembered)
            }
            return
        }
        isResolvingLibrary = true
        Task {
            let documents = await resolveCloudDocuments()
            isResolvingLibrary = false
            await openFromCloudDocuments(documents)
        }
    }

    /// iCloud's Documents folder now (nil: iCloud Drive is off or signed out), remembered for the next launch.
    private func resolveCloudDocuments() async -> URL? {
        let resolving = ContinuousClock.now
        let documents = await cloudLibrary.resolve()
        LibraryStore.log.notice("launch: iCloud container resolved in \(Self.ms(resolving, .now), privacy: .public) ms, available \(documents != nil, privacy: .public)")
        rememberCloudDocuments(documents)
        return documents
    }

    /// iCloud answered after the remembered folder opened: the same folder changes nothing;
    /// another one (or none) replaces the library opened from it, as a launch with that answer
    /// would have opened (none: "iCloud unavailable", the folder picker on the Mac, the notes on
    /// this iPhone).
    private func confirmCloudDocuments(_ documents: URL?, opened remembered: URL) async {
        let same = documents?.standardizedFileURL.path == remembered.standardizedFileURL.path
        cloudDocumentsURL = documents
        cloudLibraryUnavailable = documents == nil
        guard !same, libraryURL?.standardizedFileURL.path == remembered.standardizedFileURL.path else { return }
        LibraryStore.log.notice("launch: iCloud's folder differs from the one remembered; opening iCloud's answer")
        await openFromCloudDocuments(documents, replacing: true)
    }

    /// Opens the library a launch opens for iCloud's answer `documents` (`replacing`: even with a
    /// library open, the one the remembered folder opened).
    private func openFromCloudDocuments(_ documents: URL?, replacing: Bool = false) async {
        cloudDocumentsURL = documents
        cloudLibraryUnavailable = documents == nil
        guard replacing || !hasLibrary else { return }   // a folder was chosen meanwhile
        if let documents, restoreICloudLibrarySelection() {
            await openCloudLibrary(documents)
            await refreshOnDeviceLibraryStatus()
            return
        }
        #if os(iOS)
        // Notes kept On My iPhone (no bookmark) stay there; iCloud is offered, never forced.
        let onDevice = onDeviceLibraryURL ?? LibraryLocation.appDocuments
        var keepOnDevice = documents == nil
        if !keepOnDevice {
            keepOnDevice = (try? await OnDeviceLibraryTransfer.hasNotesDetached(in: onDevice)) ?? false
        }
        if keepOnDevice {
            await openLibrary(onDevice, accessURL: onDevice, subpath: nil, persist: false, kind: .folder)
            if documents != nil { await offerCloudLibrary() }
            return
        }
        #endif
        if let documents {
            await openLibrary(documents, accessURL: documents, subpath: nil, persist: false, kind: .iCloud)
        } else {
            #if os(macOS)
            // First launch without iCloud Drive: ask for the folder (after the window is up).
            if !KeychainItem.isTestHost { chooseLibrary() }
            #endif
        }
    }

    /// With a folder library, shows "Your EC Pad library is in iCloud." when the iCloud library
    /// already holds notes (`CloudLibraryBanner`).
    func recheckCloudLibraryOffer() async { await offerCloudLibrary() }

    private func offerCloudLibrary() async {
        let documents = await cloudLibrary.resolve()
        cloudDocumentsURL = documents
        cloudLibraryUnavailable = documents == nil
        guard let documents else {
            showCloudLibraryBanner = false
            cloudOfferMonitor?.stop()
            cloudOfferMonitor = nil
            return
        }
        if libraryLocationKind == .folder {
            if cloudOfferMonitor == nil {
                cloudOfferMonitor = makeCloudOfferMonitor(documents) { [weak self] in
                    self?.scheduleCloudOfferRecheck()
                }
                if startsCloudOfferMonitor { cloudOfferMonitor?.start() }
            }
        } else {
            cloudOfferMonitor?.stop()
            cloudOfferMonitor = nil
        }
        let holds = await CloudLibrary.holdsLibraryDetached(documents)
        guard holds, libraryLocationKind == .folder else { showCloudLibraryBanner = false; return }
        if let source = automaticCloudLibrarySource,
           libraryURL?.standardizedFileURL == source.standardizedFileURL {
            if onDeviceLibraryURL?.standardizedFileURL == source.standardizedFileURL {
                let count = (try? await OnDeviceLibraryTransfer.summaryDetached(of: source).noteCount) ?? 0
                onDeviceLibraryNoteCount = count
                if count > 0 {
                    showCloudLibraryBanner = false
                    showOnDeviceLibraryOffer = true
                } else {
                    await openCloudLibrary(documents)
                }
            } else if await Task.detached(priority: .userInitiated,
                                          operation: { CloudLibrary.isUntouchedSeed(source) }).value {
                await openCloudLibrary(documents)
            } else {
                showCloudLibraryBanner = true
            }
        } else {
            showCloudLibraryBanner = true
        }
    }

    private func scheduleCloudOfferRecheck() {
        cloudOfferRecheckTask?.cancel()
        cloudOfferRecheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            await self.offerCloudLibrary()
        }
    }

    /// Switch to EC Pad's iCloud library (the banner's Use It, Settings, the iPhone menu).
    func useICloudLibrary() {
        Task {
            var documents = cloudDocumentsURL
            if documents == nil { documents = await cloudLibrary.resolve() }
            cloudDocumentsURL = documents
            cloudLibraryUnavailable = documents == nil
            guard let documents else { return }
            if await offerOnDeviceTransferBeforeSwitch() { return }
            await openCloudLibrary(documents)
            await refreshOnDeviceLibraryStatus()
        }
    }

    /// All routes that leave the app-owned iOS folder pass here. A real local note turns the
    /// would-be switch into an explicit copy offer; a picked Files folder remains unchanged.
    private func offerOnDeviceTransferBeforeSwitch() async -> Bool {
        guard let source = onDeviceLibraryURL,
              libraryURL?.standardizedFileURL == source.standardizedFileURL else { return false }
        do {
            let summary = try await OnDeviceLibraryTransfer.summaryDetached(of: source)
            onDeviceLibraryNoteCount = summary.noteCount
            guard summary.noteCount > 0 else { return false }
            showOnDeviceLibraryOffer = true
            return true
        } catch {
            report(error, title: "Couldn't Read On-Device Notes")
            return true
        }
    }

    var onDeviceLibraryOfferTitle: String {
        "Bring \(onDeviceLibraryNoteCount) \(onDeviceLibraryNoteCount == 1 ? "note" : "notes") from On My \(onDeviceName) into iCloud?"
    }

    var onDeviceLibraryStatusText: String {
        "On My \(onDeviceName) still holds \(onDeviceLibraryNoteCount) \(onDeviceLibraryNoteCount == 1 ? "note" : "notes")"
    }

    var onDeviceLibraryDeleteTitle: String { "Delete notes from On My \(onDeviceName)?" }

    var onDeviceLibraryDeleteMessage: String {
        "The notes will move to the On My \(onDeviceName) Trash and stay recoverable there."
    }

    var showsOnDeviceLibraryRecovery: Bool {
        libraryLocationKind == .iCloud && onDeviceLibraryNoteCount > 0
    }

    func refreshOnDeviceLibraryStatus() async {
        guard let source = onDeviceLibraryURL else { onDeviceLibraryNoteCount = 0; return }
        guard FileManager.default.fileExists(atPath: source.path) else { onDeviceLibraryNoteCount = 0; return }
        do { onDeviceLibraryNoteCount = try await OnDeviceLibraryTransfer.summaryDetached(of: source).noteCount }
        catch { /* A transient file-provider read must not hide a previously verified recovery row. */ }
    }

    private func resolveCloudLibraryForTransfer() async -> URL? {
        var documents = cloudDocumentsURL
        if documents == nil { documents = await cloudLibrary.resolve() }
        cloudDocumentsURL = documents
        if documents == nil {
            cloudLibraryUnavailable = true
            errorTitle = "iCloud Drive Is Off"
            errorMessage = "Turn on iCloud Drive to sync JC Pad."
        }
        return documents
    }

    func bringOnDeviceLibraryIntoICloud() {
        guard !isTransferringOnDeviceLibrary, let source = onDeviceLibraryURL else { return }
        showOnDeviceLibraryOffer = false
        isTransferringOnDeviceLibrary = true
        flushSave()
        Task {
            defer { isTransferringOnDeviceLibrary = false }
            guard let documents = await resolveCloudLibraryForTransfer() else { return }
            do {
                let result = try await OnDeviceLibraryTransfer.copy(from: source, to: documents, deviceName: onDeviceName)
                onDeviceLibraryTransferResult = result
                onDeviceLibraryNoteCount = result.noteCount
                await openCloudLibrary(documents)
            } catch {
                report(error, title: "Couldn't Bring On-Device Notes")
            }
        }
    }

    /// The writer chose iCloud but deferred the copy. Keep the local notes intact and surface the
    /// recovery row in Settings so Bring Them remains a one-tap option later.
    func deferOnDeviceLibraryTransferAndUseICloud() {
        showOnDeviceLibraryOffer = false
        Task {
            guard let documents = await resolveCloudLibraryForTransfer() else { return }
            await openCloudLibrary(documents)
            await refreshOnDeviceLibraryStatus()
        }
    }

    func openBroughtOnDeviceFolder() {
        guard let folder = onDeviceLibraryTransferResult?.folderName else { return }
        onDeviceLibraryTransferResult = nil
        selectScope(.folder(folder))
    }

    func dismissOnDeviceLibraryTransferResult() { onDeviceLibraryTransferResult = nil }

    func requestDeleteOnDeviceLibrary() { confirmDeleteOnDeviceLibrary = true }

    func deleteOnDeviceLibraryNotes() {
        guard confirmDeleteOnDeviceLibrary, let source = onDeviceLibraryURL else { return }
        confirmDeleteOnDeviceLibrary = false
        do {
            try OnDeviceLibraryTransfer.moveNotesToTrash(in: source)
            onDeviceLibraryNoteCount = try OnDeviceLibraryTransfer.summary(of: source).noteCount
        } catch {
            report(error, title: "Couldn't Move On-Device Notes to Trash")
        }
    }

    private func openCloudLibrary(_ documents: URL) async {
        cloudOfferMonitor?.stop()
        cloudOfferMonitor = nil
        clearLibraryLocation()
        saveICloudLibrarySelection(true)
        showCloudLibraryBanner = false
        await openLibrary(documents, accessURL: documents, subpath: nil, persist: false, kind: .iCloud)
    }

    #if os(macOS)
    /// NSOpenPanel pre-navigated to ~/Documents/Writing (the web app's default library).
    func chooseLibrary() {
        flushSave()
        let suggested = LibraryLocation.suggestedFolder
        // Best effort: the sandbox may refuse until the user grants the folder, which the panel does.
        try? FileManager.default.createDirectory(at: suggested, withIntermediateDirectories: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.fileExists(atPath: suggested.path) ? suggested : suggested.deletingLastPathComponent()
        panel.prompt = "Use as Library"
        panel.message = "Choose the folder that holds your sheets. The web app uses ~/Documents/Writing."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await openLibrary(url, persist: true)
            await offerCloudLibrary()
        }
    }
    #endif

    /// Switch to `url`, awaiting off-main ledger loads before returning. `persist` remembers its
    /// security-scoped bookmark. Pending downloads remain unavailable and retry on refresh.
    func openLibrary(_ url: URL, persist: Bool) async {
        await openLibrary(url, accessURL: url, subpath: nil, persist: persist, kind: .folder)
    }

    private func openLibrary(_ url: URL, accessURL: URL, subpath: String?, persist: Bool, kind: LibraryLocationKind) async {
        // Save with the old library's ledgers still installed (including an untitled rename).
        flushSave()
        guard !dirty, !besideDirty else { return }
        let openStarted = ContinuousClock.now
        restoredBeforeScan = nil
        libraryGeneration += 1
        let generation = libraryGeneration
        isOpeningLibrary = true
        refreshGeneration += 1
        lastScan = nil
        connectionLoadTask?.cancel()
        connectionLoadTask = nil
        noteConnections = nil
        noteConnectionError = nil
        granola.cancelMeetingWork()
        transcriptSummary.cancel(clearStatus: true)
        personalOSCapture.cancel(clearStatus: true)
        pendingRemovals.removeAll()
        watcher?.stop()
        cloudDownloads?.stop()
        cloudDownloads = nil
        cloudDownloadsPending = 0
        if let old = libraryAccessURL { old.stopAccessingSecurityScopedResource() }

        // Held for the session so the watcher keeps working; per-operation access is nested inside.
        let scoped = accessURL.startAccessingSecurityScopedResource()
        LibraryStore.log.info("open library: persist \(persist, privacy: .public), security scope started \(scoped, privacy: .public)")
        // Keep the caller's URL as the session identity. Standardizing an existing directory adds
        // a trailing slash, so callers opening a URL explicitly could no longer compare it to the
        // value they supplied. The store and security-scope URLs stay standardized internally.
        libraryURL = url
        libraryLocationKind = kind
        #if os(iOS)
        editor.endMarkup()
        #endif
        markup.open(library: url)
        handwriting.onError = { [weak self] in self?.report($0, title: "Couldn't Save Handwriting") }
        handwriting.open(library: url)
        highlights.onError = { [weak self] in self?.report($0, title: "Couldn't Save Highlights") }
        highlights.onItemsChanged = { [weak self] in self?.pushNoteHighlights(); self?.leaveHighlightsIfEmpty() }
        highlights.onWritten = { [weak self] in self?.highlightsWritten($0) }
        highlightNotes.onTrackedChanged = { [weak self] in self?.highlightNotePathsChanged() }
        highlightNotes.open(library: url)
        highlights.open(library: url)
        books.onError = { [weak self] in self?.report($0, title: "Couldn't Save Your Place in the Book") }
        books.onHighlightsChanged = { [weak self] in self?.highlights.reload() }
        books.onHighlightsWritten = { [weak self] in self?.highlightsWritten($0) }
        books.onStatesLoaded = { [weak self] in self?.bookStatesLoaded() }
        books.open(library: url)
        #if DEBUG
        seedTestBookIfAsked()
        #endif
        libraryAccessURL = accessURL.standardizedFileURL
        librarySubpath = subpath
        libraryAI.update(sheets: [], library: url, unlocked: false)
        let store = makeLibraryStore(url, accessURL)
        self.store = store
        noteHistory = makeNoteHistory(url, accessURL)
        historyVersions = []
        selectedHistoryID = nil
        selectedHistoryText = ""
        do { notePins = try NotePins(url: pinsURL(url)) }
        catch { notePins = nil; report(error, title: "Couldn't Read Pins") }
        openLoopSends = OpenLoopSends(url: openLoopsURL(url))
        openLoopAttempt = nil
        claudeNotes = ClaudeNoteLedger(url: sharedClaudeNotesURL(url), merging: claudeNotesURL(url), deferLoading: true)
        claudeEdits = NotePathLedger(sharedURL: NotePathLedger.editedURL(besideShared: sharedClaudeNotesURL(url)), deferLoading: true)
        projectSuggestions.load(directory: claudeNotesURL(url).deletingLastPathComponent(), shared: FilingRecord.url(for: url))
        #if os(macOS)
        projectMigrationChecked = false
        #endif
        voiceNotes = NotePathLedger(url: voiceNotesURL(url), deferLoading: true)
        noteSplitSuggestionURL = splitSuggestionsURLForLibrary(url)
        noteSplitSuggestionState = NoteSplitSuggestionState.load(noteSplitSuggestionURL!)
        journalSplitUndo.removeAll()
        webPageCache = [:]
        mentionCache = [:]
        savedProjectDrafts = [:]
        draftCacheRevision &+= 1
        // Another library's draft session is put away (its draft stays in that library's folder).
        draft.reset()
        showsDraftPane = false
        draftSaveTask?.cancel()
        draftDirty = false
        draftEditorLoad("", editable: false)
        besideSaveTask?.cancel()
        besideDirty = false
        besidePath = nil
        besidePDF = nil
        besideDocument = nil
        besideEditor.load("", editable: false)
        let draftsDirectory = draftsURL(url)
        Task.detached(priority: .utility) { DraftStore.prune(draftsDirectory) }
        do { journalNote = try JournalNote(url: journalURL(url), sharedURL: sharedSettingsURL(url), deferLoading: true) }
        catch { journalNote = nil; report(error, title: "Couldn't Read Journal") }
        loadNoteConnections()
        if persist {
            do { try saveLibraryLocation(accessURL, subpath) } catch { report(error, title: "Couldn't Remember Library") }
        }
        // The iCloud library is never seeded: on a new device it is empty only until iCloud
        // lists the other devices' notes, and a welcome note would land on every device.
        if kind == .folder {
            do { try store.seedIfEmpty() } catch { report(error, title: "Couldn't Set Up Library") }
        }
        Task.detached(priority: .utility) { _ = try? store.migrateProjectMasterDocs() }

        openSheet = nil
        selectedSheet = nil
        snapshot = .empty
        projectOrder = ProjectOrderRecord()
        projectOrderLoaded = false
        scope = scopeDefaults.map(NoteScope.load) ?? .all
        showsHome = true
        detailPage = nil
        showsProject = nil
        editor.load("", editable: false)
        updateOutline()

        let watcher = LibraryWatcher(url: url) { [weak self] urls in
            Task { @MainActor in self?.watcherDidChange(urls) }
        }
        watcher.start()
        self.watcher = watcher
        if kind == .iCloud { startCloudDownloads(url) }

        LibraryStore.log.notice("launch: open library synchronous part \(Self.ms(openStarted, .now), privacy: .public) ms")
        // File reads stay on detached tasks. Opening completes only after their results have
        // published; callers can immediately configure, save or move a connected note.
        await connectionLoadTask?.value
        await claudeNotes?.waitForLoad()
        await claudeEdits?.waitForLoad()
        await voiceNotes?.waitForLoad()
        _ = await granola.loadPersistedState()
        await libraryAI.waitForStateLoad()
        guard generation == libraryGeneration else { return }
        isOpeningLibrary = false
        // The first scan ran while the library still counted as opening: the once-per-open
        // journal maintenance waits for this moment.
        runJournalMaintenanceIfNeeded()

        // Restored by whichever refresh lands first (a scene-activation refresh can supersede this one).
        pendingRestore = true
        // The last note opens now, read off the main actor; the first scan (seconds on the iCloud
        // library) lists the rest, and its restore still falls back to the newest note when the
        // last one is gone.
        Task { [weak self] in await self?.openLastSheetBeforeScan(store, generation: generation) }
        await refresh()
        // Memos queued before a quit, a crash or the app leaving the screen are labelled now.
        retryAutoLabelJobs()
    }

    /// The last note read ahead of the first scan (`openLastSheetBeforeScan`), handed to `open`
    /// once, in place of a read on the main actor.
    @ObservationIgnored private var prefetchedLastSheet: SheetMeta?
    /// The note `openLastSheetBeforeScan` opened (the scan's restore keeps it).
    @ObservationIgnored private var restoredBeforeScan: String?

    private func takePrefetchedLastSheet(_ path: String) -> SheetMeta? {
        guard let note = prefetchedLastSheet, note.path == path else { return nil }
        prefetchedLastSheet = nil
        return note
    }

    /// At launch, once the ledgers are in: the last note, if it is still there, opens before the
    /// first scan publishes (the editor said "No note open" for the whole scan). Its bytes are read
    /// off the main actor; one iCloud has not downloaded shows the "In iCloud" placeholder, as when
    /// opened from the list. Nothing happens when it is gone (the scan opens the newest) or when a
    /// note was opened or the scan restored one meanwhile.
    private func openLastSheetBeforeScan(_ store: LibraryStore, generation: Int) async {
        guard let last = UserDefaults.standard.string(forKey: Self.lastSheetKey) else { return }
        enum Found: Sendable { case note(String, Date), downloading, absent }
        let found = await Task.detached(priority: .userInitiated) { () -> Found in
            switch store.notePresence(last) {
            case .absent: return .absent
            case .downloading: return .downloading
            case .present:
                do { let (text, mtime) = try store.read(last); return .note(text, mtime) }
                catch LibraryError.notDownloaded { return .downloading }
                catch { return .absent }
            }
        }.value
        guard generation == libraryGeneration, pendingRestore, !isOpeningLibrary, openSheet == nil, selectedSheet == nil,
              self.store?.root == store.root else { return }
        switch found {
        case .absent: return
        case .downloading: break
        case .note(let text, let mtime):
            prefetchedLastSheet = SheetMeta(path: last, title: "", excerpt: "", mtime: mtime,
                                            group: (last as NSString).deletingLastPathComponent, content: text)
        }
        restoringLastSheet = true
        defer { restoringLastSheet = false; prefetchedLastSheet = nil }
        selectedSheet = last
        if openSheet?.path == last { restoredBeforeScan = last }
    }

    /// Re-root at the detected direct child while retaining the picked parent's security scope.
    /// This is always an explicit action: a scan only offers the candidate.
    func useNestedLibrary() {
        guard let folder = nestedLibraryCandidate, let current = libraryURL,
              let access = libraryAccessURL else { return }
        let subpath = [librarySubpath, folder].compactMap { $0 }.joined(separator: "/")
        snapshot.nestedLibraryCandidate = nil
        Task {
            await openLibrary(current.appendingPathComponent(folder, isDirectory: true), accessURL: access,
                              subpath: subpath, persist: true, kind: .folder)
        }
    }

    #if os(iOS)
    /// Use a folder picked in Files / iCloud Drive and remember it.
    func useFolder(_ url: URL) {
        saveICloudLibrarySelection(false)
        Task {
            await openLibrary(url, persist: true)
            await offerCloudLibrary()
        }
    }

    /// Back to the app's own Documents folder ("On My iPhone").
    func useAppDocuments() {
        clearLibraryLocation()
        saveICloudLibrarySelection(false)
        Task { await openLibrary(onDeviceLibraryURL ?? LibraryLocation.appDocuments, persist: false) }
    }

    var isUsingAppDocuments: Bool {
        libraryURL?.standardizedFileURL == (onDeviceLibraryURL ?? LibraryLocation.appDocuments).standardizedFileURL
    }
    #endif

    /// Settings › General: where the library lives.
    var libraryLocationLabel: String {
        if libraryLocationKind == .iCloud { return "iCloud Drive › JC Pad" }
        #if os(iOS)
        if isUsingAppDocuments { return "On My iPhone › JC Pad" }
        #endif
        return libraryURL.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "No library"
    }

    /// Keeps every file of the iCloud library on this device, refreshing the library when the
    /// metadata query sees another device's change or a file finishes downloading.
    private func startCloudDownloads(_ root: URL) {
        let downloads = CloudLibraryDownloads(
            root: root,
            onPendingChange: { [weak self] count in self?.cloudDownloadsPending = count },
            onRemoteChange: { [weak self] in self?.scheduleRefresh(priority: .utility) },
            onMetadataUpdate: { [weak self] in self?.cloudMetadataDidUpdate($0) })
        cloudDownloads = downloads
        downloads.start(observeMetadata: !KeychainItem.isTestHost)
    }

    #if os(macOS)
    /// File › Move Library to iCloud… and Settings › General: counts the current folder library
    /// and shows the confirmation sheet (or, when iCloud already holds a library, offers it).
    func prepareMoveLibraryToICloud() {
        guard libraryLocationKind == .folder, !isMovingLibrary, let source = libraryURL else { return }
        Task {
            var resolved = cloudDocumentsURL
            if resolved == nil { resolved = await cloudLibrary.resolve() }
            cloudDocumentsURL = resolved
            cloudLibraryUnavailable = resolved == nil
            guard let destination = resolved else {
                errorTitle = "iCloud Drive Is Off"
                errorMessage = "Turn on iCloud Drive to sync JC Pad."
                return
            }
            moveLibraryDestinationHasLibrary = await CloudLibrary.holdsLibraryDetached(destination)
            do { moveLibrarySummary = try await CloudLibraryMigration.summaryDetached(of: source) }
            catch { report(error, title: "Couldn't Read Library"); return }
            moveLibraryProgress = nil
            moveLibraryOldPath = nil
            showMoveLibrarySheet = true
        }
    }

    /// Copies, verifies, then switches. The old folder is never modified; on failure the partial
    /// copy is removed (`CloudLibraryMigration`) and the old library stays open.
    func confirmMoveLibraryToICloud() {
        guard !isMovingLibrary, let source = libraryURL, let destination = cloudDocumentsURL else { return }
        isMovingLibrary = true
        moveLibraryProgress = .init(copiedFiles: 0, totalFiles: moveLibrarySummary?.fileCount ?? 0)
        flushSave()
        let migrate = migrateLibrary
        let stateRoot = libraryStateRoot
        Task {
            defer { isMovingLibrary = false }
            if await CloudLibrary.holdsLibraryDetached(destination) {
                moveLibraryDestinationHasLibrary = true
                return
            }
            do {
                _ = try await migrate(source, destination) { progress in
                    Task { @MainActor in self.moveLibraryProgress = progress }
                }
            } catch {
                showMoveLibrarySheet = false   // the error alert is not shown over a sheet
                report(error, title: "Couldn't Copy Library")
                return
            }
            if let stateRoot {
                let oldKey = LibraryLocation.storageKey(for: source), newKey = LibraryLocation.storageKey(for: destination)
                await Task.detached(priority: .userInitiated) {
                    LibraryStateCopy.copy(from: oldKey, to: newKey, in: stateRoot)
                }.value
            }
            moveLibraryOldPath = (source.path as NSString).abbreviatingWithTildeInPath
            await openCloudLibrary(destination)
        }
    }
    #endif

    /// The launch's restore of the last note is running (the iPhone does not push it).
    @ObservationIgnored private var restoringLastSheet = false

    private func restoreLastSheet() {
        restoringLastSheet = true
        defer { restoringLastSheet = false }
        let last = UserDefaults.standard.string(forKey: Self.lastSheetKey)
        selectedSheet = Self.restoredSheetPath(last: last, snapshot: snapshot)
    }

    static func restoredSheetPath(last: String?, snapshot: LibrarySnapshot) -> String? {
        if let last, snapshot.contains(last) || (ClaudeCodeNotes.isNotePath(last) && snapshot.projectDocuments[last] != nil) { return last }
        return snapshot.sheets.first?.path
    }

    // MARK: - Refresh

    private func loadNoteConnections() {
        guard connectionLoadTask == nil, noteConnections == nil, let library = libraryURL else { return }
        let url = connectionURL(library), generation = libraryGeneration
        let loadConnectionRecords = loadConnectionRecords
        connectionLoadTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { Result { try loadConnectionRecords(url) } }.value
            guard !Task.isCancelled, let self, self.libraryGeneration == generation else { return }
            self.connectionLoadTask = nil
            switch result {
            case .success(let records):
                self.noteConnections = NoteConnections(url: url, records: records)
                self.noteConnectionError = nil
            case .failure(is SharedLibraryFileError): break // Retry on the next library/download scan.
            case .failure(let error):
                self.noteConnectionError = "Note connections could not be read. \(error.localizedDescription)"
            }
        }
    }

    /// One library scan runs at a time (`refresh`). A pass covers every request made before it
    /// began; a request while one runs only asks for one more pass after it.
    private struct ScanPass {
        let id: Int
        let root: URL
        let task: Task<Void, Never>
    }
    @ObservationIgnored private var scanPass: ScanPass?
    @ObservationIgnored private var scanPassIDs = 0
    /// Requests handed out, and the newest one a finished pass began after.
    @ObservationIgnored private var scanRequests = 0
    @ObservationIgnored private var scanServed = 0
    /// The highest priority asked for since the running pass began: the next pass runs at it.
    @ObservationIgnored private var scanPriority: TaskPriority?
    /// Scans started, for the tests.
    @ObservationIgnored private(set) var scansStarted = 0
    /// The library scan itself (tests hold and count it), reusing the notes the last one read.
    @ObservationIgnored var scanLibrary: @Sendable (LibraryStore, LibraryScan?) throws -> LibraryScan = { try $0.scan(reusing: $1) }
    /// This library's last scan as it read the disk (never the in-memory edits made since), so the
    /// next scan reads only the notes whose files changed.
    @ObservationIgnored private var lastScan: LibraryScan?

    /// Re-scan the library off the main thread and reconcile the open sheet. Single-flight: a call
    /// while a scan runs asks for one more scan after it (any number of calls, one more scan), and
    /// every call returns only once a scan that began after it has published, so the caller's own
    /// write is listed.
    func refresh() async { await refresh(priority: .userInitiated) }

    /// `priority`: `.utility` for a scan nobody asked for (file events, iCloud updates); one the
    /// person waits on (launch, an action, pull to refresh, coming back) stays `.userInitiated`.
    func refresh(priority: TaskPriority) async {
        guard let store else { return }
        scanRequests += 1
        let ticket = scanRequests
        scanPriority = Self.higher(scanPriority, priority)
        // A pass over another library (one opened since) is not waited for.
        if scanPass?.root != store.root { startScanPass(store) }
        while scanServed < ticket, let pass = scanPass { await pass.task.value }
    }

    private func startScanPass(_ store: LibraryStore) {
        scanPassIDs += 1
        let id = scanPassIDs, covers = scanRequests
        let priority = scanPriority ?? .userInitiated
        scanPriority = nil
        // At that priority (a pass created from the main thread would raise its scan); whoever
        // waits on it at a higher one raises it.
        let task = Task(priority: priority) { [weak self] in
            guard let self else { return }
            let published = await self.scanAndPublish(store, priority: priority)
            guard self.scanPass?.id == id else { return }  // a newer library's pass took over
            if published { self.scanServed = max(self.scanServed, covers) }
            self.scanPass = nil
            // Exactly one more pass for everything asked meanwhile (or for a result a write dropped).
            if self.scanServed < self.scanRequests, let store = self.store { self.startScanPass(store) }
        }
        scanPass = ScanPass(id: id, root: store.root, task: task)
    }

    /// One pass: scan, publish, then the per-scan reloads. False when a write landed during the
    /// scan and its result was dropped (the pass is run again).
    private func scanAndPublish(_ store: LibraryStore, priority: TaskPriority) async -> Bool {
        scansStarted += 1
        // Writes that list their own bytes at once (`upsert`) bump this: an older scan is dropped.
        let generation = refreshGeneration
        let inputsBefore = exportInputs
        let syncedAtStart = lastSynced, besideSyncedAtStart = besideSynced
        let openedAtStart = openSheet?.path, besideAtStart = besidePath
        let started = ContinuousClock.now
        let sharedNotes = sharedClaudeNotesURL(store.root), settings = sharedSettingsURL(store.root)
        let sharedEdits = NotePathLedger.editedURL(besideShared: sharedNotes)
        let filing = FilingRecord.url(for: store.root)
        let scanLibrary = scanLibrary, previous = lastScan
        let (scanned, notesRead, editsRead, settingsRead, filingRead) = await Task.detached(priority: priority) {
            (Result { try scanLibrary(store, previous) }, SharedLibraryFile.read(sharedNotes), SharedLibraryFile.read(sharedEdits),
             SharedLibraryFile.read(settings), FilingRecord.read(filing))
        }.value
        if case .success(let s) = scanned {
            let superseded = generation != refreshGeneration
            LibraryStore.log.notice("rescan: \(s.snapshot.sheets.count, privacy: .public) notes, \(Self.ms(started, .now), privacy: .public) ms, \(s.notesRead, privacy: .public) read\(superseded ? ", superseded" : "", privacy: .public)")
        }
        // Another library opened meanwhile: its own pass lists it.
        guard store.root == self.store?.root else { return true }
        if case .success(let s) = scanned { lastScan = s }
        let result = scanned.map(\.snapshot)
        guard generation == refreshGeneration else {
            LibraryStore.log.debug("scan result superseded")
            return false
        }
        var snap: LibrarySnapshot
        switch result {
        case .success(let s):
            snap = s
            snap.projects = projectsWithWrites(s.projects, scanStarted: started)
            scanFailureReported = false
        case .failure(let error):
            // Keep what we had: an unreadable library must never look like an empty one.
            if !scanFailureReported {
                scanFailureReported = true
                errorTitle = "Couldn't Read Library"
                errorMessage = "JC Pad can't read the library folder (\(error.localizedDescription)). Choose it again with File > Change Library Folder…"
            }
            return true
        }
        // Do not create `.ecpad` in a mistakenly picked parent: that marker would make the next
        // scan suppress the nested-library offer. The re-rooted library migrates on its own scan.
        // Publish immediately; auxiliary ledgers and journal migration are not a first-frame gate.
        // A scan that found the library as it is listed publishes nothing: no snapshot fan-out
        // (Library AI, exports, project material, every list) and no new preview revision. The
        // rest of the pass still runs: the records below are other devices' changes a rescan
        // reads, and none of them is in the snapshot.
        // A library's first scan always publishes (it hands the open library to Library AI and
        // the exports even when it holds nothing yet).
        if previous == nil || snap != snapshot {
            snapshot = snap
            libraryContentRevision &+= 1
        }
        if !hasScannedLibrary { hasScannedLibrary = true }
        LaunchClock.reached(.firstScanPublished, detail: ", \(snap.sheets.count) notes")
        pendingRemovals.formIntersection(Set(snap.sheets.map(\.path)))
        validateScope()
        // A save/open during the scan is newer than its bytes. Never roll it back on publish.
        if openedAtStart == openSheet?.path, syncedAtStart == lastSynced { reconcileOpenSheet() }
        if besideAtStart == besidePath, besideSyncedAtStart == besideSynced { reconcileBesideNote() }
        if pendingRestore {
            pendingRestore = false
            // The note opened before this scan stays when the scan lists it (whatever another
            // window or model wrote as the last note since).
            let early = restoredBeforeScan
            restoredBeforeScan = nil
            if early == nil || openSheet?.path != early || !snapshot.contains(early!) { restoreLastSheet() }
        }
        markup.reload()
        highlights.reload()
        handwritingAfterScan()
        debateAfterRemoteChange()
        books.reload()
        highlightNotes.reload()
        reconcileHighlightNotes()
        if snap.nestedLibraryCandidate == nil {
            loadProjectOrder()
            recordProjectAdditions()
        }
        if snap.nestedLibraryCandidate == nil {
            await claudeNotes?.waitForLoad()
            await claudeEdits?.waitForLoad()
            await voiceNotes?.waitForLoad()
            do { try await journalNote?.loadIfNeeded() }
            catch { report(error, title: "Couldn't Read Journal") }
            guard generation == refreshGeneration, store.root == self.store?.root else { return true }
            do { try claudeNotes?.refreshSharedIfAvailable(read: notesRead) }
            catch { report(error, title: "Couldn't Read Claude Note Marks") }
            do { try claudeEdits?.refreshSharedIfAvailable(read: editsRead) }
            catch { report(error, title: "Couldn't Read Claude Note Marks") }
            // What Claude's filing is done with, as every device left it (an Undo holds everywhere).
            projectSuggestions.refreshFiling(filingRead)
            do { try journalNote?.refreshSharedIfAvailable(read: settingsRead) }
            catch { report(error, title: "Couldn't Read Journal") }
        }
        loadNoteConnections()
        await connectionLoadTask?.value
        _ = await granola.loadPersistedState()
        guard generation == refreshGeneration, store.root == self.store?.root else { return true }
        if let root = draftsRoot {
            let folders = snap.projects.map(\.folder), revision = draftCacheRevision
            let saved = await Task.detached(priority: .utility) {
                var drafts: [String: (session: DraftSession, text: String)] = [:]
                for folder in folders {
                    drafts[folder] = DraftStore.load(DraftStore.id(sourcePath: "", projectPath: folder), in: root)
                }
                return drafts
            }.value
            guard generation == refreshGeneration, store.root == self.store?.root else { return true }
            if revision == draftCacheRevision { savedProjectDrafts = saved }
        }
        #if os(macOS)
        migrateProjectFolders()
        foldReturnedContainers()
        runJournalMaintenanceIfNeeded()
        if readLater.libraryScanned(store.root) { syncReadLater() }
        if captureInbox.libraryScanned(store.root) { syncCaptureInbox() }
        #endif
        linkTherapyImportsToProject()
        syncProjectGranolaFolders()
        importPendingMeetingsIfDue()
        // Records this pass read (another device's Claude-written marks, journal, connections)
        // change what Library AI and the exports read even when no note changed.
        let inputs = exportInputs
        if inputs != inputsBefore {
            if inputs.aiExcluded != inputsBefore.aiExcluded { updateLibraryAI() }
            updateDatingExport()
        }
        return true
    }

    /// What Library AI and the dating export read besides the snapshot.
    private struct ExportInputs: Equatable {
        var aiExcluded: Set<String>
        var datingExcluded: Set<String>
        var datingAutomatic: Set<String>
        var connectionsReadable: Bool
    }

    private var exportInputs: ExportInputs {
        ExportInputs(aiExcluded: aiExcludedPaths.union(readLaterPaths), datingExcluded: datingExcludedPaths, datingAutomatic: datingAutomaticPaths,
                     connectionsReadable: noteConnectionError == nil)
    }

    /// What an iCloud metadata update lists, for the decision and the log (counts only).
    struct CloudMetadataTally: Equatable {
        var changed = 0, added = 0, removed = 0
        /// Note history and dotfiles (`CloudLibraryDownloads.isNoise`).
        var ignored = 0
        /// Our own writes as we left them (`OwnWriteLedger.explains`).
        var own = 0
        /// Anything else: another device's change, or a file we did not record writing.
        var others = 0
        /// An update that lists nothing cannot be judged, so it rescans as before.
        var rescans: Bool { others > 0 || changed + added + removed == 0 }
    }

    /// Sorts an update's items. Each is judged by the own-write ledger against the date this
    /// device left on the file, so another device's edit of a note we saved is never an echo.
    static func tally(_ update: CloudLibraryDownloads.MetadataUpdate, explains: ([URL]) -> Bool) -> CloudMetadataTally {
        var tally = CloudMetadataTally(changed: update.changed.count, added: update.added.count, removed: update.removed.count)
        for url in update.all {
            if CloudLibraryDownloads.isNoise(url) { tally.ignored += 1 }
            else if explains([url]) { tally.own += 1 }
            else { tally.others += 1 }
        }
        return tally
    }

    /// iCloud metadata updates: rescan unless every item is note history, iCloud's own dotfiles
    /// or an echo of our own write (each autosave's upload). A file that finished downloading is
    /// reported apart (`CloudLibraryDownloads.apply`) and always rescans.
    func cloudMetadataDidUpdate(_ update: CloudLibraryDownloads.MetadataUpdate) {
        if update.all.contains(where: DebateStore.isDebateURL) {
            debateAfterRemoteChange()
        }
        let tally = Self.tally(update) { ownWrites.explains($0) }
        let counts = "\(tally.changed) changed, \(tally.added) added, \(tally.removed) removed, \(tally.ignored) ignored, \(tally.own) own"
        guard tally.rescans else {
            LibraryStore.log.info("metadata update, no rescan: \(counts, privacy: .public)")
            return
        }
        LibraryStore.log.notice("metadata rescan: \(counts, privacy: .public), \(tally.others, privacy: .public) other")
        metadataRescans += 1
        scheduleRefresh(priority: .utility)
    }

    /// Rescans iCloud metadata updates asked for (tests).
    @ObservationIgnored private(set) var metadataRescans = 0

    /// File events: rescan unless they are only echoes of our own saves.
    private func watcherDidChange(_ urls: [URL]?) {
        if let urls, urls.allSatisfy(LibraryWatcher.ignores) { return }
        if let urls, ownWrites.explains(urls.filter { !LibraryWatcher.ignores($0) }) { return }
        scheduleRefresh(priority: .utility)
    }

    @ObservationIgnored private var scheduledPriority: TaskPriority?

    /// Coalesce bursts of file events into one refresh (at the highest priority asked for).
    func scheduleRefresh(priority: TaskPriority = .userInitiated) {
        refreshTask?.cancel()
        let merged = Self.higher(scheduledPriority, priority)
        scheduledPriority = merged
        refreshTask = Task(priority: merged) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            scheduledPriority = nil
            await refresh(priority: merged)
        }
    }

    private static func higher(_ a: TaskPriority?, _ b: TaskPriority) -> TaskPriority {
        guard let a else { return b }
        return a.rawValue >= b.rawValue ? a : b
    }

    /// Pick up external edits to the open sheet (when we have no unsaved changes of our own).
    func reconcileOpenSheet() {
        // Marking up holds the text still; `endMarkUp` refreshes once it ends.
        guard let sheet = openSheet, let store, !dirty, !isMarkingUp else { return }
        // A scan that started before the sheet was created doesn't list it yet: only
        // a file that is really gone closes it.
        guard scannedNote(sheet.path) != nil || store.fileURL(sheet.path).map({ FileManager.default.fileExists(atPath: $0.path) }) == true else {
            // Renamed, moved or deleted elsewhere.
            openSheet = nil
            selectedSheet = nil
            editor.load("", editable: false)
            updateOutline()
            return
        }
        guard let scanned = scannedNote(sheet.path) else { return }
        guard scanned.contentAvailable else { return }
        if isOpenSheetDownloading {
            let restoring = restoringLastSheet
            restoringLastSheet = pendingSheetWasRestored
            defer { restoringLastSheet = restoring }
            open(sheet.path)
            return
        }
        let content = scanned.content
        guard content != lastSynced.text else { return }
        recordHistory(path: sheet.path, text: content, reason: .externalChange(NoteHistoryDevice.externalSource))
        lastSynced = SyncedFile(text: content, mtime: scanned.mtime)
        editor.reloadKeepingSelection(content)
        marginTextReloaded(path: sheet.path, text: content)
        pushNoteHighlights()
        updateOutline()
        stats = MarkdownText.stats(content)
    }

    /// The note beside by the same rule: an outside edit reloads it when nothing is unsaved (the
    /// history keeps it as from elsewhere); unsaved typing wins at its save, the outside version
    /// kept first (`flushBesideSave`). A file gone from its place closes it.
    private func reconcileBesideNote() {
        guard let path = besidePath, let store, !besideDirty else { return }
        guard let scanned = scannedNote(path) else {
            if store.fileURL(path).map({ FileManager.default.fileExists(atPath: $0.path) }) != true { closeBeside() }
            return
        }
        guard scanned.contentAvailable, scanned.content != besideSynced.text else { return }
        recordHistory(path: path, text: scanned.content, reason: .externalChange(NoteHistoryDevice.externalSource))
        besideSynced = SyncedFile(text: scanned.content, mtime: scanned.mtime)
        besideEditor.reloadKeepingSelection(scanned.content)
    }

    // MARK: - Sheets

    func prepareSplit(_ sheet: SheetMeta) {
        guard !sheet.isTrashed, let store else { return }
        if openSheet?.path == sheet.path { flushSave() }
        let current: String
        if openSheet?.path == sheet.path { current = editor.text }
        else {
            do { current = try store.read(sheet.path).content }
            catch { report(error, title: "Couldn't Read Note"); return }
        }
        let plan = NoteSplitPlan.make(data: Data(current.utf8), isJournal: isJournal(sheet))
        noteSplitPreview = NoteSplitPreview(sourcePath: sheet.path, sourceTitle: sheet.title, plan: plan,
                                            selected: Set(plan?.entries.map(\.id) ?? []))
    }

    /// Debounces the open note's conservative split analysis and parses copied bytes off-main.
    /// While a new answer is worked out for the same note the banner keeps the current one: it is
    /// cleared only when another note opens or the note stops qualifying (2026-11-14: it was cleared
    /// first, so above a qualifying journal it vanished on every keystroke and came back at every
    /// pause, moving the text). A word count already answered for this note is not asked again.
    private func scheduleSplitSuggestion() {
        splitSuggestionFollowsOpenNote()
        guard stats.words >= NoteSplitSuggestion.minimumWords,
              let sheet = openSheetMeta, !sheet.isTrashed,
              !noteSplitSuggestionState.dismissed.contains(sheet.path),
              !noteSplitSuggestionState.generated.contains(sheet.path),
              !isClaudeWritten(sheet.path),
              ![ProjectMasterDocs.myFileName, ProjectMasterDocs.aiFileName, ProjectMasterDocs.legacyAIFileName]
                .contains((sheet.path as NSString).lastPathComponent) else {
            splitSuggestionTask?.cancel()
            splitSuggestionAnsweredWords = nil
            if splitSuggestionEntryCount != nil { splitSuggestionEntryCount = nil }
            return
        }
        let words = stats.words
        guard splitSuggestionAnsweredWords != words else { return }
        splitSuggestionTask?.cancel()
        let text = openSheet?.path == sheet.path ? editor.text : sheet.content
        let path = sheet.path
        let revision = splitContentRevision
        splitSuggestionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let count = await Task.detached(priority: .utility) {
                NoteSplitSuggestion.entryCount(data: Data(text.utf8), wordCount: words)
            }.value
            guard !Task.isCancelled, let self, self.openSheet?.path == path,
                  self.splitContentRevision == revision else { return }
            self.splitSuggestionAnsweredWords = words
            if self.splitSuggestionEntryCount != count { self.splitSuggestionEntryCount = count }
        }
    }

    /// The banner's count belongs to one note: another note opening clears it at once.
    private func splitSuggestionFollowsOpenNote() {
        let current = openSheetMeta?.path
        guard current != splitSuggestionPath else { return }
        splitSuggestionTask?.cancel()
        splitSuggestionPath = current
        splitSuggestionAnsweredWords = nil
        if splitSuggestionEntryCount != nil { splitSuggestionEntryCount = nil }
    }

    func dismissSplitSuggestion() {
        guard let path = openSheet?.path, let url = noteSplitSuggestionURL else { return }
        do { try noteSplitSuggestionState.dismiss(path, savingTo: url); splitSuggestionEntryCount = nil }
        catch { report(error, title: "Couldn't Dismiss Suggestion") }
    }

    func openSplitSuggestion() {
        guard let sheet = openSheetMeta else { return }
        prepareSplit(sheet)
    }

    func setSplitEntry(_ id: String, selected: Bool) {
        guard var preview = noteSplitPreview else { return }
        if selected { preview.selected.insert(id) } else { preview.selected.remove(id) }
        noteSplitPreview = preview
    }

    func confirmSplit() {
        guard let preview = noteSplitPreview, let plan = preview.plan, !preview.selected.isEmpty, let store else { return }
        flushSave()
        guard !dirty else { return }
        let projectPaths = snapshot.projects.filter { project in
            project.entries.contains { JournalPassages.split($0.target).path == preview.sourcePath }
        }.map(\.filePath)
        let journalSplit = splitJoinsJournal(preview.sourcePath)
            ? JournalSplitCoordinator.prepare(journal: journalNote, sourcePath: preview.sourcePath, plan: plan) : nil
        do {
            let result = try store.splitSheet(preview.sourcePath, plan: plan, entryIDs: preview.selected,
                                              projectPaths: projectPaths, destinationGroup: journalSplit?.folder,
                                              existingDays: journalSplit?.existingDays ?? [:],
                                              dailyDateStyle: journalSplit?.dateStyle)
            var connectionAnchor: String?
            if journalSplit != nil, noteConnections?.record(for: result.sourcePath) != nil {
                do {
                    guard let anchor = result.created.first(where: { noteConnections?.record(for: $0.path) == nil })?.path else {
                        throw LibraryError.io("Each destination already has a connection. Disconnect one before splitting this journal.")
                    }
                    try noteConnections?.remap(from: result.sourcePath, to: anchor)
                    connectionAnchor = anchor
                } catch {
                    try? store.undoSplit(result)
                    throw error
                }
            }
            noteSplitPreview = nil
            for item in result.created {
                if let url = store.fileURL(item.path) { ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url)) }
            }
            if let journalSplit, let journalNote {
                let days: [String: String]
                do {
                    days = try JournalSplitCoordinator.commit(journalSplit, result: result, plan: plan,
                        selected: preview.selected, journal: journalNote, store: store)
                } catch {
                    if let connectionAnchor { try? noteConnections?.remap(from: connectionAnchor, to: result.sourcePath) }
                    throw error
                }
                journalSplitUndo[result.trashedPath] = journalSplit.before
                projectSuggestions.migrateJournal(path: result.sourcePath, days: days)
                migrateJournalDerivedState(from: result.sourcePath, days: days)
            }
            if let url = noteSplitSuggestionURL {
                try? noteSplitSuggestionState.markGenerated(result.created.map(\.path), savingTo: url)
            }
            for change in result.projects {
                if let url = store.fileURL(change.path) { ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url)) }
                let folder = (change.path as NSString).deletingLastPathComponent
                projectWrites[folder] = (String(decoding: change.replacement, as: UTF8.self), .now)
            }
            if let old = store.fileURL(result.sourcePath) { ownWrites.recordRemoval(old) }
            if let trash = store.fileURL(result.trashedPath) { ownWrites.recordWrite(trash, mtime: OwnWriteLedger.modificationDate(trash)) }
            if let connectionAnchor { journalSplitConnectionUndo[result.trashedPath] = connectionAnchor }
            remapConnection(from: result.sourcePath, to: result.trashedPath, includingProjects: false)
            if connectionAnchor == nil { suspendConnection(path: result.trashedPath) }
            if openSheet?.path == result.sourcePath { closeSheet() }
            if let undo = undoManager {
                undo.registerUndo(withTarget: self) { model in model.undoSplit(result) }
                undo.setActionName("Split into Notes")
            }
            Task { await refresh() }
        } catch { report(error, title: "Couldn't Split Note") }
    }


    var splitPreviewMakesDailyJournal: Bool {
        guard let preview = noteSplitPreview else { return false }
        return preview.plan?.splitsByDate == true && splitJoinsJournal(preview.sourcePath)
    }

    /// Whether a split by date writes the journal's day notes (daily folder, existing days reused,
    /// the designation switched to daily): the journal's own note, a daily note or an unsplit
    /// earlier journal; in daily mode also any other dated note that is not a therapy or
    /// meeting collection. Other dated notes split into day-named notes beside the source.
    private func splitJoinsJournal(_ path: String) -> Bool {
        guard let journalNote, hasJournal else { return false }
        if isJournalPath(path) { return true }
        guard journalNote.isDaily, path != TherapyNotesCollection.path else { return false }
        if let record = noteConnections?.record(for: path), record.archived != true, record.style != .journal { return false }
        return true
    }

    var splitPreviewDestinationName: String {
        let folder = journalNote?.dailyFolder ?? noteSplitPreview.map { ($0.sourcePath as NSString).deletingLastPathComponent } ?? ""
        return GroupID.displayPath(folder) ?? GroupID.noFolderName
    }

    private func migrateJournalDerivedState(from path: String, days: [String: String]) {
        libraryAI.insights.migrateJournal(path: path, days: days)
        datingExport.migrateJournal(path: path, days: days)
    }

    private func undoSplit(_ result: NoteSplitResult) {
        guard let store else { return }
        do {
            try store.undoSplit(result)
            if let before = journalSplitUndo.removeValue(forKey: result.trashedPath), let journalNote {
                try JournalSplitCoordinator.restore(before, journal: journalNote)
            }
            if let url = noteSplitSuggestionURL {
                try? noteSplitSuggestionState.unmarkGenerated(result.created.map(\.path), savingTo: url)
            }
            if let anchor = journalSplitConnectionUndo.removeValue(forKey: result.trashedPath) {
                try noteConnections?.remap(from: anchor, to: result.sourcePath)
            }
            remapConnection(from: result.trashedPath, to: result.sourcePath, includingProjects: false)
            Task {
                await refresh()
                self.selectedSheet = result.sourcePath
                self.open(result.sourcePath)
            }
        } catch { report(error, title: "Couldn't Undo Split") }
    }

    func projectReadAll(_ folder: String) -> ProjectReadAllDocument {
        ProjectReadAllDocument.make(items: projectItems(folder), sheets: snapshot.sheets,
                                    oldestFirst: projectReadAllOldest(folder))
    }

    func projectReadAllOldest(_ folder: String) -> Bool {
        _ = projectReadAllOrderRevision
        guard let libraryURL else { return false }
        return UserDefaults.standard.bool(forKey: ProjectReadAllPreference.key(library: libraryURL, project: folder))
    }

    func setProjectReadAllOldest(_ oldest: Bool, folder: String) {
        guard let libraryURL else { return }
        UserDefaults.standard.set(oldest, forKey: ProjectReadAllPreference.key(library: libraryURL, project: folder))
        projectReadAllOrderRevision &+= 1
    }

    func openProjectReadAll(_ folder: String) {
        projectReadAllFolder = folder
        projectPreview = nil
        showsProject = nil
    }

    /// The list column's notes for the current scope (`NoteList`): Pinned, the date sections
    /// without them, Claude's notes apart at the bottom (outside a project). Every note once
    /// (2026-10-17: a pinned note was listed twice, both rows drawn selected). Memoized per
    /// snapshot, scope, pins, Claude's ledger and day, so re-renders don't regroup 465 notes.
    func noteList(now: Date = Date()) -> NoteList {
        let members: Set<String>?
        switch scope {
        case .project(let folder): members = Set(project(folder)?.memberPaths ?? [])
        case .aiFolder(let id): members = libraryAI.paths(forFolder: id)
        // Not in a project: the listed paths, so a note listed or taken off redraws the list.
        case .all where notInProjectActive: members = projectListedPaths
        default: members = nil
        }
        let key = RecentsKey(snapshot: noteSnapshotVersion, scope: scope, day: Calendar.current.startOfDay(for: now),
                             members: members,
                             pins: notePins?.paths ?? [], claude: claudeWrittenPaths, pending: pendingRemovals)
        if let cached = recentsCache, cached.key == key { return cached.list }
        let list = NoteList.make(scopedSheets, pinned: key.pins, claudeWritten: key.claude, separatesClaude: scope.projectPath == nil, now: now)
        recentsCache = (key, list)
        return list
    }

    /// Every note's card facts (kind, project tags, people; `NoteCardCatalog`), memoized per
    /// snapshot, projects, Claude's tags and kinds and the voice ledger, so a list never scans the
    /// projects (or reads a Claude Code note) while it draws.
    ///
    /// Keyed on what the catalog reads of the notes (`CardNotes`: which notes exist, and the notes
    /// projects list), not on every note's text (2026-11-14): an autosave of a note no project
    /// lists keeps the catalog; one of a listed note patches that note's facts (`NoteCardCatalog.patch`).
    func noteCardMetadata() -> [String: NoteCardMetadata] {
        let key = NoteCardKey(notes: cardNotes, projects: projects.map(NoteCardProjectStamp.init), tags: libraryAI.projectTags.revision,
                              kinds: libraryAI.projectKinds.kinds, voice: voiceNotePaths, claude: claudeWrittenPaths, pending: pendingRemovals)
        guard let cached = noteCardCache else { return buildNoteCardMetadata(key) }
        if cached.key == key { return cached.metadata }
        // Only listed notes' texts changed: patch those notes' facts.
        guard key.sameExceptListedTexts(as: cached.key) else { return buildNoteCardMetadata(key) }
        let changed = Set(key.notes.listed.keys).union(cached.key.notes.listed.keys).filter { key.notes.listed[$0] != cached.key.notes.listed[$0] }
        var metadata = cached.metadata
        NoteCardCatalog.patch(&metadata, paths: changed, model: self)
        noteCardMetadataPatches &+= 1
        noteCardCache = (key, metadata)
        return metadata
    }

    private func buildNoteCardMetadata(_ key: NoteCardKey) -> [String: NoteCardMetadata] {
        noteCardMetadataBuilds &+= 1
        let metadata = NoteCardCatalog.make(visibleSheets + snapshot.trash, model: self)
        noteCardCache = (key, metadata)
        return metadata
    }

    /// What the card catalog reads of the notes: the paths it has a card for (live and Trash; the
    /// pending removals are in `NoteCardKey`) and every note a project lists (a listed note's tags
    /// and people follow its text). Worked out once per snapshot change.
    struct CardNotes: Equatable {
        let live: Set<String>
        let trash: Set<String>
        let listed: [String: SheetMeta]
    }
    private var cardNotes: CardNotes {
        let snapshot = snapshot
        if let cached = cardNotesCache, cached.version == snapshotVersion { return cached.notes }
        let index = sheetIndex
        var listed: [String: SheetMeta] = [:]
        for project in snapshot.projects {
            for entry in project.entries {
                for path in Set([entry.target, JournalPassages.split(entry.target).path]) {
                    if let sheet = index.live[path] ?? index.trash[path] { listed[path] = sheet }
                }
            }
        }
        let notes = CardNotes(live: index.livePaths, trash: Set(index.trash.keys), listed: listed)
        cardNotesCache = (snapshotVersion, notes)
        return notes
    }
    @ObservationIgnored private var cardNotesCache: (version: Int, notes: CardNotes)?
    /// Catalog patches (one listed note's text changed) instead of builds (tests).
    @ObservationIgnored private(set) var noteCardMetadataPatches = 0

    /// The list column's cards (`NoteCardList`): Pinned and the date sections, and Claude's notes
    /// apart, filtered by `tag`. Memoized like `noteList`, so ↑/↓ and selection redraws reuse them.
    func noteCards(tag: String?, now: Date = Date()) -> (cards: NoteCardList, claude: NoteCardList) {
        let list = noteList(now: now)
        let metadata = noteCardMetadata()
        let files = listedFiles
        let key = NoteCardsKey(recents: recentsCache?.key, cards: noteCardCache?.key, tag: tag, handwriting: handwriting.revision,
                               edited: claudeEditedPaths, files: listedFilesCache?.version)
        if let cached = noteCardsCache, cached.key == key { return cached.value }
        noteCardListBuilds &+= 1
        let context: NoteRowText.Context = scope == .all ? .allNotes : .folder
        let cards = NoteCardList.make(pinned: list.pinned, sheets: list.sections.flatMap(\.sheets), files: files, metadata: metadata,
                                      context: context, copies: list.copies, claudeWritten: claudeWrittenPaths,
                                      claudeEdited: key.edited, tag: tag,
                                      handwritten: handwriting.paths, now: now, cache: noteCardItems)
        let claude = list.claude.isEmpty ? NoteCardList.empty
            : NoteCardList.make(sheets: list.claude, grouped: false, metadata: metadata, context: context,
                                copies: list.copies, claudeWritten: claudeWrittenPaths, claudeEdited: key.edited, stripsAITag: true, tag: tag,
                                idPrefix: "claude/", handwritten: handwriting.paths, now: now, cache: noteCardItems)
        noteCardItems.finish()
        noteCardsCache = (key, (cards, claude))
        return (cards, claude)
    }

    /// `edited`: a Claude note he edits turns blue at once (its card is made again, the rest reused).
    private struct NoteCardsKey: Equatable {
        let recents: RecentsKey?; let cards: NoteCardKey?; let tag: String?; let handwriting: Int; let edited: Set<String>
        /// `listedFiles`' version (it changes only when the files do).
        let files: Int?
    }
    @ObservationIgnored private var noteCardsCache: (key: NoteCardsKey, value: (cards: NoteCardList, claude: NoteCardList))?
    /// The list column's card lists built (`noteCards` cache misses).
    @ObservationIgnored private(set) var noteCardListBuilds = 0
    /// The list's cards, reused card by card between builds: an autosave remakes one card.
    @ObservationIgnored private(set) var noteCardItems = NoteCardItemCache()

    private struct NoteCardKey: Equatable {
        let notes: CardNotes; let projects: [NoteCardProjectStamp]; let tags: Int; let kinds: [String: ProjectKind]
        let voice: Set<String>; let claude: Set<String>; let pending: Set<String>

        /// Equal but for the listed notes' texts (the same notes are listed).
        func sameExceptListedTexts(as other: NoteCardKey) -> Bool {
            notes.live == other.notes.live && notes.trash == other.notes.trash && Set(notes.listed.keys) == Set(other.notes.listed.keys)
                && projects == other.projects && tags == other.tags && kinds == other.kinds && voice == other.voice
                && claude == other.claude && pending == other.pending
        }
    }
    @ObservationIgnored private var noteCardCache: (key: NoteCardKey, metadata: [String: NoteCardMetadata])?
    @ObservationIgnored private(set) var noteCardMetadataBuilds = 0

    /// The list's dated sections (pinned notes and Claude's are listed apart, `noteList`).
    func recentSections(now: Date = Date()) -> [Recents.Section] { noteList(now: now).sections }

    /// The “Written by Claude” section is open (collapsed at launch).
    var claudeSectionOpen = false

    private struct RecentsKey: Equatable {
        let snapshot: Int; let scope: NoteScope; let day: Date
        let members: Set<String>?
        let pins: [String]
        let claude: Set<String>; let pending: Set<String>
    }
    @ObservationIgnored private var recentsCache: (key: RecentsKey, list: NoteList)?

    /// Notes in the current named scope, newest first like the snapshot. All Notes leaves out the
    /// Highlights folder's notes (2026-11-13, Eddie: “i dont want to see that in all notes tho”):
    /// the folder itself and search still show them.
    var scopedSheets: [SheetMeta] {
        switch scope {
        case .all:
            let all = visibleSheets.filter { !HighlightNotes.isInFolder($0.path) }
            return notInProjectActive ? Self.notInProject(all, listed: projectListedPaths) : all
        case .folder(let path):
            return visibleSheets.filter { $0.group == path || $0.group.hasPrefix(path + "/") }
        case .project(let folder):
            let members = Set(project(folder)?.memberPaths ?? [])
            return visibleSheets.filter { members.contains($0.path) }
        case .aiFolder(let id):
            guard let paths = libraryAI.paths(forFolder: id) else { return [] }
            return visibleSheets.filter { paths.contains($0.path) }
        }
    }

    /// The folders whose PDFs and books follow the list's notes: a folder's own; in All, the ones
    /// with no folder (the root's and the Inbox folder's: there is no Unfiled list, 2026-11-13).
    var scopeFileFolders: [String] {
        switch scope {
        case .folder(let path): [path]
        case .all where !notInProjectActive: [GroupID.inbox] + snapshot.root.groups.filter { GroupID.isNoFolder($0.path) }.map(\.path)
        default: []
        }
    }

    /// The files the list shows among its notes (`ListedFiles`, 2026-11-18): in All, the ones with
    /// no folder and every project's; in a folder's list, its own (`scopeFileFolders`). Memoized
    /// per snapshot, scope and the projects' Date Added: no disk reads, nothing per render.
    var listedFiles: [ListedFile] {
        let snapshot = snapshot   // read on every call, so a view drawing them observes the library
        let showsProjects = scope == .all && !notInProjectActive
        let key = ListedFilesKey(snapshot: snapshotVersion, folders: scopeFileFolders, projects: showsProjects,
                                 order: showsProjects ? projectOrder : nil)
        if let cached = listedFilesCache, cached.key == key { return cached.files }
        let order = projectOrder
        let files = ListedFiles.make(snapshot, folders: key.folders, projects: showsProjects ? snapshot.projects : nil,
                                     added: { order.added($0)?[$1] })
        // A note's autosave makes a new snapshot but the same files: the cards keep them.
        let version = listedFilesCache.map { $0.files == files ? $0.version : $0.version &+ 1 } ?? 0
        listedFilesCache = (key, files, version)
        return files
    }

    private struct ListedFilesKey: Equatable {
        let snapshot: Int; let folders: [String]; let projects: Bool; let order: ProjectOrderRecord?
    }
    @ObservationIgnored private var listedFilesCache: (key: ListedFilesKey, files: [ListedFile], version: Int)?

    /// Notes available to UI lists while an app-initiated Trash move awaits its confirming scan.
    var visibleSheets: [SheetMeta] {
        guard !pendingRemovals.isEmpty else { return snapshot.sheets }
        return snapshot.sheets.filter { !pendingRemovals.contains($0.path) }
    }

    /// Text search uses the same visibility contract as Home, the sidebar, and note cards.
    func searchResults(_ query: String, limit: Int = 50) -> [SearchHit] {
        var visible = snapshot
        visible.sheets = visibleSheets
        return visible.search(query, limit: limit)
    }

    /// `searchResults` off the main thread (⌘K as you type, 2026-11-14): the notes are taken
    /// here, the search runs detached and stops early once the calling task is cancelled (the
    /// next keystroke). Nil when cancelled.
    func searchResultsInBackground(_ query: String, limit: Int = 50) async -> [SearchHit]? {
        let sheets = visibleSheets
        let search = Task.detached(priority: .userInitiated) { () -> [SearchHit] in
            var visible = LibrarySnapshot.empty
            visible.sheets = sheets
            return visible.search(query, limit: limit, shouldStop: { Task.isCancelled })
        }
        let hits = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        return Task.isCancelled ? nil : hits
    }

    func scopeContains(_ path: String) -> Bool {
        if scopedSheets.contains(where: { $0.path == path }) { return true }
        if case .project(let folder) = scope, let project = project(folder) {
            return projectMyDoc(folder)?.path == path
                || ProjectHighlightsPage.path(folder) == path
                || project.claudeNotes.contains { $0.path == path }
        }
        return false
    }

    var scopeTitle: String {
        switch scope {
        case .all:
            notInProjectActive ? NotInProject.title : "All Notes"
        case .folder(let path):
            (path as NSString).lastPathComponent
        case .project(let path):
            projectName(path)
        case .aiFolder(let id):
            if id == AIFolder.unsortedID { AIFolder.unsortedName }
            else { libraryAI.folders.first(where: { $0.id == id })?.name ?? "All Notes" }
        }
    }

    func open(_ path: String, focus: Bool = false) {
        guard !isOpeningLibrary, let store else { return }
        if let leaving = openSheet?.path, leaving != path {
            autoFileNotices[leaving] = nil
            markupCarryLeft(leaving)
        }
        if markup.overlay?.package.notePath != path { endMarkUpBeforeLeavingNote() }
        detailPage = nil
        showsProject = nil
        projectPreview = nil
        transcriptSummary.cancel(clearStatus: true)
        libraryAI.cancelNoteAsk()
        let started = ContinuousClock.now
        flushSave()
        guard !dirty, !besideDirty else { selectedSheet = openSheet?.path; return }
        let saved = ContinuousClock.now
        let scanned = scannedNote(path) ?? takePrefetchedLastSheet(path)
        if scanned?.contentAvailable == false || store.isPending(path) {
            store.requestDownload(path)
            showPendingSheet(path)
            return
        }
        do {
            let content = try scanned?.content ?? readSheet(store, path)
            let read = ContinuousClock.now
            let sheet = OpenSheet(path: path)
            openSheet = sheet
            isOpenSheetDownloading = false
            lastSynced = SyncedFile(text: content, mtime: scanned?.mtime)
            dirty = false
            editor.imageFolder = store.fileURL(path)?.deletingLastPathComponent()
            editor.load(content, editable: !sheet.isTrashed)
            let loaded = ContinuousClock.now
            LaunchClock.reached(.firstNoteShown)
            // Where an open spends its time (ms and size only); the coordinated read and the
            // previous note's save are the parts that depend on the disk and iCloud.
            LibraryStore.log.notice("open note: save \(Self.ms(started, saved), privacy: .public) ms, read \(Self.ms(saved, read), privacy: .public) ms, load \(Self.ms(read, loaded), privacy: .public) ms, \((content as NSString).length, privacy: .public) chars")
            if marginNotesPath != path { marginNotesPath = nil; marginNotes = [] }
            if usesPhoneStack && !restoringLastSheet { phoneShowDetail() }
            pushMarginNotes()
            pushNoteHighlights()
            loadOpenHandwriting()
            showNoteMarkupInk()
            if !sheet.isTrashed { margins.noteOpened(path: path, text: content) }
            threads.open(path)
            placeMarginThreads(live: false)
            resetQuestionAnswers()
            libraryAI.reading.noteOpened(path: path, text: content)
            libraryAI.exchange.noteOpened(path: path)
            libraryAI.noteAnalysis.noteOpened(path: path)
            libraryAI.noteSynthesis.noteOpened(path: path)
            libraryAI.noteDebate.noteOpened(path: path)
            loadOpenDebate()
            // A note with an analysis, synthesis, or debate opens the pane on it, as ✦ Claude does:
            // one on its home switches to it (a saved result is never left behind the home's items).
            if isClaudePaneVisible && sideWritingMode == .reading {
                if let result = openNoteResultMode {
                    analysisMode = result
                    sideWritingMode = .analysis
                } else if openNoteHasDebate {
                    sideWritingMode = .debate
                }
            }
            updateEditorTitle()
            countOpenedNote(content)
            saveState = .saved
            if isHistoryPaneVisible { reloadHistory() }
            if selectedSheet != path { selectedSheet = path }
            UserDefaults.standard.set(path, forKey: Self.lastSheetKey)
            if focus { editor.focus() }
            // Claude finished reading this note's marks while it was elsewhere: carried out now.
            applyLandedMarkupCarry()
        } catch LibraryError.notDownloaded {
            showPendingSheet(path)
        } catch SharedLibraryFileError.downloading {
            showPendingSheet(path)
        } catch {
            report(error, title: "Couldn't Open Note")
            selectedSheet = openSheet?.path
        }
    }

    private func showPendingSheet(_ path: String) {
        openSheet = OpenSheet(path: path)
        isOpenSheetDownloading = true
        pendingSheetWasRestored = restoringLastSheet
        lastSynced = SyncedFile()
        dirty = false
        editor.imageFolder = nil
        editor.load("", editable: false)
        marginNotesPath = nil
        marginNotes = []
        pushMarginNotes()
        threads.open(nil)
        editor.setMarginThreads([:])
        libraryAI.reading.noteClosed()
        libraryAI.exchange.reset()
        stats = .zero
        saveState = .saved
        updateEditorTitle()
        updateOutline()
        if selectedSheet != path { selectedSheet = path }
        if usesPhoneStack && !restoringLastSheet { phoneShowDetail() }
        UserDefaults.standard.set(path, forKey: Self.lastSheetKey)
    }

    #if DEBUG
    /// Offscreen snapshots of the sidebar's foot while iCloud files are arriving (no iCloud in tests).
    func setOffscreenCloudDownloadsPending(_ count: Int) {
        cloudDownloadsPending = count
    }

    /// Offscreen snapshot fallback when raw XCTest cannot vend NSFileCoordinator services. It
    /// loads only supplied synthetic text and performs no file or preference write.
    func loadOffscreenPreviewSheet(path: String, text: String) {
        let sheet = OpenSheet(path: path)
        openSheet = sheet
        lastSynced = SyncedFile(text: text)
        dirty = false
        editor.load(text, editable: true)
        selectedSheet = path // `openSheet` already matches, so the observer performs no read.
        stats = MarkdownText.stats(text)
        updateOutline()
        updateEditorTitle()
    }
    #endif

    /// Open a sheet from search. The folder filter widens to All notes if it would hide it.
    func reveal(_ sheet: SheetMeta) {
        detailPage = nil
        showsProject = nil
        if !scopeContains(sheet.path) { scope = .all }
        selectedSheet = sheet.path
        editor.focus()
    }

    private func textDidChange() {
        guard let sheet = openSheet, !sheet.isTrashed, !isOpenSheetDownloading else { return }
        // A quiet programmatic edit (a journal title) is saved like any other, but it is
        // not the writer typing: no idle restart, no cancelled summary.
        if !editor.isQuietEdit {
            transcriptSummary.cancel()
            if live.sourcePath == sheet.path { live.sourceChanged(editor.text) }
        }
        dirty = true
        if !editor.isQuietEdit { typedSinceSave = true }
        markupCarryNoteEdited()
        saveState = .unsaved
        splitContentRevision &+= 1
        updateStatsSoon()
        updateOutlineSoon()
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flushSave()
        }
    }

    /// Write pending changes now, synchronously. Called before switching sheets,
    /// on Cmd+S, when the app goes inactive, and by the 600ms debounce.
    func flushSave() {
        flushHandwriting()
        flushMarkUp()
        flushDraftSave()
        flushBesideSave()
        saveTask?.cancel()
        saveTask = nil
        guard dirty, let sheet = openSheet, !sheet.isTrashed, let store else { return }
        // Never the keyboard's gray prediction (or an unfinished composition) shown at the caret.
        let content = editor.committedText
        saveState = .saving
        let started = ContinuousClock.now
        do {
            try requireNoteConnections()
            keepVersionWrittenElsewhere(sheet.path, synced: lastSynced, store: store)
            let checked = ContinuousClock.now
            let newPath = try store.writeSheet(sheet.path, content: content)
            let meta = store.metadata(newPath, content: content)
            let written = ContinuousClock.now
            let typed = typedSinceSave
            let before = lastSynced.text
            dirty = false
            lastSynced = SyncedFile(text: content, mtime: meta?.mtime)
            saveState = .saved
            if newPath != sheet.path {
                // First titled save renamed untitled.md to its slug.
                remapConnection(from: sheet.path, to: newPath, title: MarkdownText.titleFromContent(content))
                openSheet = OpenSheet(path: newPath)
                selectedSheet = newPath
                UserDefaults.standard.set(newPath, forKey: Self.lastSheetKey)
            }
            noteSavedFromEditor(path: newPath, before: before, after: content)
            recordHistoryInBackground(path: newPath, text: content)
            let queued = ContinuousClock.now
            margins.noteSaved(path: newPath, text: content)
            libraryAI.reading.noteSaved(path: newPath, text: content)
            if typed { suggestProjects(path: newPath, text: content) }
            placeMarginThreads()
            noteHighlightsSaved(path: newPath, text: content)
            handwritingNoteSaved(path: newPath)
            let noted = ContinuousClock.now
            // Update just this sheet's metadata (a Claude Code note's among the project's documents,
            // never the library's notes); a full rescan is for activation and outside changes.
            if let meta,
               ClaudeCodeNotes.isNotePath(newPath) ? snapshot.upsertProjectDocument(meta) : snapshot.upsert(meta, replacing: sheet.path),
               let url = store.fileURL(newPath) {
                ownWrites.recordWrite(url, mtime: meta.mtime)
                if newPath != sheet.path, let old = store.fileURL(sheet.path) { ownWrites.recordRemoval(old) }
            } else {
                scheduleRefresh()
            }
            let done = ContinuousClock.now
            // Where an autosave spends the main thread (ms and size only): the note's own coordinated
            // write is the part that waits on the disk and iCloud.
            LibraryStore.log.notice("save note: check \(Self.msFine(started, checked), privacy: .public) ms, write \(Self.msFine(checked, written), privacy: .public) ms, history-enqueue \(Self.msFine(written, queued), privacy: .public) ms, other \(Self.msFine(queued, noted), privacy: .public) ms, upsert \(Self.msFine(noted, done), privacy: .public) ms, total \(Self.msFine(started, done), privacy: .public) ms, \((content as NSString).length, privacy: .public) chars")
        } catch {
            saveState = .failed(error.localizedDescription)
            report(error, title: "Couldn't Save Note")
        }
    }

    /// Before unsaved typing is written: a version saved elsewhere since the editor last read or
    /// wrote the file (Claude Code rewriting its note, another device) goes into the note's history,
    /// so the typing wins as before but neither is lost. `synced`: that editor's own last read or
    /// write (either side's), never the scan's date, which a rescan between the outside write and
    /// this save would have moved. One stat per save; the file is read only when its date is not
    /// the one the editor saw (or that date is unknown), and kept only when its text differs.
    private func keepVersionWrittenElsewhere(_ path: String, synced: SyncedFile, store: LibraryStore) {
        guard let url = store.fileURL(path), let mtime = OwnWriteLedger.modificationDate(url), mtime != synced.mtime,
              let disk = try? store.read(path).content, disk != synced.text else { return }
        recordHistory(path: path, text: disk, reason: .externalChange(NoteHistoryDevice.externalSource))
    }

    /// The one place an edit marks a Claude note “edited by you” (2026-11-17): an editor's save
    /// (the note's or Open Beside's; typing, Pencil to text, or any editor command he runs,
    /// Claude's suggestions he accepts included) whose text differs from what that editor last
    /// read or wrote (`before`), on a note that is Claude's now (the ledger, or a Claude Code
    /// note). Never the AI Doc (read-only, regenerated). Claude's own writes never come here:
    /// Keep as Note, a saved answer and the AI Doc write their files directly, and Claude Code
    /// or another device writing the file reaches the editor as a reload, which is not a save.
    private func noteSavedFromEditor(path: String, before: String, after: String) {
        guard let claudeEdits, before != after, !isClaudeEdited(path),
              project((path as NSString).deletingLastPathComponent)?.synthesisPath != path,
              isClaudeWritten(path) || ClaudeCodeNotes.isNotePath(path) else { return }
        do { try claudeEdits.set(path, written: true) } catch { report(error, title: "Couldn't Update Note") }
    }

    /// What a new note holds: an empty title heading (standard Markdown; `untitled.md` until it has a title).
    static let newNoteContent = "# "

    static func ms(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> Int { Int((to - from) / .milliseconds(1)) }
    /// Milliseconds to a tenth, for the save log line.
    static func msFine(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> String { String(format: "%.1f", (to - from) / .milliseconds(1)) }

    /// Where a new note's file goes: `group` when given, else the root (a project lists its new
    /// notes; their files go to `projectNoteFolder`).
    func newSheetGroup(in group: String? = nil) -> String {
        group ?? GroupID.inbox
    }

    /// The project a note made now joins (2026-11-13, Eddie: “if i create a note from within a
    /// project, it should be added to that project”): the project the user is currently in — its
    /// overview, Read All, AI Doc, project list (or rail), project-owned document (My Doc,
    /// Highlights, Claude Code note), or a single-project note opened directly from the sidebar;
    /// nil on Home, All, a folder or a theme. Every way of making a note asks this one question,
    /// and the note is listed through `listInProject`, which also tells Claude never to file it elsewhere.
    var newNoteProject: String? {
        guard !showsHome else { return nil }
        if let folder = showsProject, project(folder) != nil { return folder }
        if let folder = projectReadAllFolder, project(folder) != nil { return folder }
        if projectPreview?.type == .synthesis, let target = projectPreview?.target,
           let folder = snapshot.projects.first(where: { $0.synthesisPath == target })?.folder {
            return folder
        }
        if directSidebarNotePath == nil, case .project(let folder) = listContent { return folder }
        if let openPath = openSheet?.path {
            if let folder = projectFolderForMyDoc(openPath), project(folder) != nil { return folder }
            if let folder = ProjectHighlightsPage.folder(of: openPath), project(folder) != nil { return folder }
            if let folder = snapshot.projects.first(where: { openPath.hasPrefix($0.folder + "/" + ClaudeCodeNotes.folderName + "/") })?.folder {
                return folder
            }
            if directSidebarNotePath != nil {
                let owners = projects(containing: openPath)
                if owners.count == 1 { return owners[0].folder }
            }
        }
        return nil
    }

    /// Where a project's new notes and voice notes go: the library's own top-level “Inbox” folder
    /// when it has one, else its root (either way, no folder).
    var projectNoteFolder: String {
        snapshot.root.groups.first { GroupID.isNoFolder($0.path) }?.path ?? GroupID.inbox
    }

    func newSheet(in group: String? = nil, project explicitProject: String? = nil) {
        guard isUsable, let store else { return }
        flushSave()
        guard !dirty, !besideDirty else { return }
        let current = scope
        let resolvedExplicit = explicitProject.flatMap { self.project($0) != nil ? $0 : nil }
        let project = resolvedExplicit ?? (group == nil ? newNoteProject : nil)
        let target = project != nil ? projectNoteFolder : newSheetGroup(in: group)
        do {
            // A title heading from the first keystroke: the caret lands after the hidden `# `.
            let started = ContinuousClock.now
            let path = try store.createSheet(in: target, content: Self.newNoteContent)
            LibraryStore.log.notice("new note: create \(Self.ms(started, .now), privacy: .public) ms")
            if current.aiFolderID != nil { scope = .all } // New notes are Unsorted until analyzed; show them.
            // New Note while a project is shown: in `projectNoteFolder`, listed in the project.
            if let project {
                if let meta = store.metadata(path, content: Self.newNoteContent) {
                    snapshot.sheets.removeAll { $0.path == meta.path }
                    snapshot.sheets.insert(meta, at: snapshot.sheets.firstIndex { $0.mtime <= meta.mtime } ?? snapshot.sheets.count)
                    if let url = store.fileURL(path) { ownWrites.recordWrite(url, mtime: meta.mtime) }
                }
                listInProject(project, path: path, title: "")
            }
            // Open right away; the drawer catches up when the rescan lands.
            open(path, focus: true)
            Task { await refresh() }
        } catch { report(error, title: "Couldn't Create Note") }
    }

    func duplicate(_ sheet: SheetMeta) {
        // A copy made from a project's list joins that project (it lists the original).
        let project = copyProject(of: sheet.path)
        perform(title: "Couldn't Duplicate Note") { store in try store.duplicateSheet(sheet.path) } didPerform: { path in
            self.datingExport.duplicated(from: sheet.path, to: path)
            // A copy of Claude's text is still Claude's.
            if self.isClaudeWritten(sheet.path) { self.markClaudeWritten(path, true) }
            // And his edits to it stay his.
            if self.isClaudeWritten(path), self.isClaudeEdited(sheet.path) {
                do { try self.claudeEdits?.set(path, written: true) } catch { self.report(error, title: "Couldn't Update Note") }
            }
            if let project { self.listInProject(project, path: path, title: sheet.title.isEmpty ? "" : sheet.title + " copy") }
        } then: { self.selectedSheet = $0 }
    }

    /// The project a copy of the note at `source` joins: the one the list shows, when it lists the
    /// original (`newNoteProject`).
    func copyProject(of source: String) -> String? {
        guard let folder = newNoteProject, isInProject(source, folder) else { return nil }
        return folder
    }

    func rename(_ sheet: SheetMeta) {
        prompt = PromptRequest(title: "Rename Note", initial: sheet.title, placeholder: "Title", confirm: "Rename") { [weak self] title in
            guard let self, !title.isEmpty, title != sheet.title else { return }
            let wasOpen = self.openSheet?.path == sheet.path
            self.flushSave()
            self.perform(title: "Couldn't Rename Note") { store in try store.renameSheet(sheet.path, to: title) } didPerform: { path in
                self.remapConnection(from: sheet.path, to: path, title: title)
            } then: { path in
                if wasOpen { self.open(path) }
            }
        }
    }

    /// Move to Folder, a drop on a folder, No Folder: the owner's own move (the app's moves use
    /// `relocateNote` or the store directly). Marks the note so Claude never moves it again.
    func move(_ sheet: SheetMeta, to group: String) {
        guard group != sheet.group else { return }
        let wasOpen = openSheet?.path == sheet.path
        if wasOpen { flushSave() }
        perform(title: "Couldn't Move Note") { store in
            try store.moveSheet(sheet.path, to: group, movedImage: recordImageMove)
        } didPerform: { path in
            self.remapConnection(from: sheet.path, to: path)
            // His own move (Move to Folder, a drag, No Folder): Claude never moves it again.
            self.projectSuggestions.markOwnerMoved(path)
        } then: { path in
            if wasOpen { self.open(path) }
        }
    }

    /// Claude's move and its Undo (`AutoFileAppModel.swift`): the same move as Move to Folder
    /// (`moveSheet`, pictures beside the note included, then everything that follows a move,
    /// `remapConnection`), done at once, with no reopen. A note open here or beside stays open and
    /// editable at its new path: its editor, undo, unsaved state and the stamp of its last read or
    /// write (`lastSynced`; a move keeps the file's date) are untouched, as when the first titled
    /// save renames a note. Nil (reported) when the move fails.
    func relocateNote(_ path: String, to group: String) -> String? {
        guard let store else { return nil }
        let wasOpen = openSheet?.path == path, wasBeside = besidePath == path
        let newPath: String
        do {
            try requireNoteConnections()
            newPath = try store.moveSheet(path, to: group, movedImage: recordImageMove)
        } catch {
            report(error, title: "Couldn't Move Note")
            return nil
        }
        if let old = store.fileURL(path) { ownWrites.recordRemoval(old) }
        if let url = store.fileURL(newPath) { ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url)) }
        remapConnection(from: path, to: newPath)
        if wasOpen {
            // The path first, so selecting it is not a new note to open.
            openSheet = OpenSheet(path: newPath)
            selectedSheet = newPath
            UserDefaults.standard.set(newPath, forKey: Self.lastSheetKey)
        }
        if wasBeside { besidePath = newPath }
        // The list shows it where it is now; a scan begun before the move must not put it back.
        if let index = snapshot.sheets.firstIndex(where: { $0.path == path }),
           let meta = store.metadata(newPath, content: snapshot.sheets[index].content) {
            snapshot.sheets[index] = meta
            refreshGeneration += 1
            libraryContentRevision &+= 1
        }
        scheduleRefresh()
        return newPath
    }

    /// The open note can't be moved now: still downloading, unsaved edits or a save that has not
    /// finished, a transcript summary being written into it, or a mark-up open over it.
    var isNoteBusy: Bool { dirty || saveState != .saved || isOpenSheetDownloading || transcriptSummary.isWorking || isMarkingUp }

    /// The note open beside has unsaved edits.
    var besideHasUnsavedEdits: Bool { besideDirty }

    /// A pasted image that moved with its note: the watcher's echo is ours.
    private func recordImageMove(_ from: URL, _ to: URL) {
        ownWrites.recordRemoval(from)
        ownWrites.recordWrite(to, mtime: OwnWriteLedger.modificationDate(to))
    }

    // MARK: - Images (NoteImages.swift)

    /// Pasted or dropped pictures for the open note: each saved beside it (`writeImage`, recorded
    /// as our own write) and its file name returned for the editor's `![](name)` lines. Nil (nothing
    /// inserted) for a note in Trash or read-only, and when one is over 20 MB (a footer message).
    private func saveNoteImages(_ images: [IncomingImage]) -> [String]? {
        guard isUsable, let store, let sheet = openSheet, !sheet.isTrashed else { return nil }
        guard let prepared = NoteImages.prepared(images) else { showJournalStatus(NoteImages.tooLargeMessage); return nil }
        var names: [String] = []
        for image in prepared {
            do {
                let url = try store.writeImage(image, besideNote: sheet.path)
                ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
                names.append(url.lastPathComponent)
            } catch {
                report(error, title: "Couldn't Add Image")
                break
            }
        }
        return names
    }

    /// Pictures pasted into the Draft pane: saved beside the draft file (outside the library).
    private func saveDraftImages(_ images: [IncomingImage]) -> [String]? {
        guard isUsable, let folder = draft.draftURL?.deletingLastPathComponent() else { return nil }
        guard let prepared = NoteImages.prepared(images) else { showJournalStatus(NoteImages.tooLargeMessage); return nil }
        do {
            return try prepared.map { try NoteImages.write($0, in: folder, stem: "draft").lastPathComponent }
        } catch {
            report(error, title: "Couldn't Add Image")
            return nil
        }
    }

    /// Pictures pasted into the right note are ordinary note images beside that note.
    private func saveBesideImages(_ images: [IncomingImage]) -> [String]? {
        guard isUsable, let store, let path = besidePath else { return nil }
        guard let prepared = NoteImages.prepared(images) else { showJournalStatus(NoteImages.tooLargeMessage); return nil }
        var names: [String] = []
        for image in prepared {
            do {
                let url = try store.writeImage(image, besideNote: path)
                ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
                names.append(url.lastPathComponent)
            } catch {
                report(error, title: "Couldn't Add Image")
                break
            }
        }
        return names
    }

    /// The Draft pane's pictures `text` links, copied beside the note at `path` (Keep as Note,
    /// Insert at Caret), so its links resolve there.
    private func copyDraftImages(_ text: String, toNote path: String) {
        guard let store, let folder = draft.draftURL?.deletingLastPathComponent(), NoteImages.mayContainImage(text) else { return }
        do {
            for url in try store.copyImages(linkedIn: text, from: folder, besideNote: path) {
                ownWrites.recordWrite(url, mtime: OwnWriteLedger.modificationDate(url))
            }
        } catch { report(error, title: "Couldn't Copy Images") }
    }

    /// Every folder the owner sees (not the Inbox folder; its own folders are), for "Move to
    /// Folder" after its “No Folder”.
    var allFolders: [GroupNode] {
        var out: [GroupNode] = []
        func walk(_ nodes: [GroupNode]) { for n in nodes { out.append(n); walk(n.groups) } }
        walk(folderTree)
        return out
    }

    func trash(_ sheet: SheetMeta, then done: @escaping (String) -> Void = { _ in }) {
        guard store != nil else { return }
        if openSheet?.path == sheet.path { flushSave() }
        pendingRemovals.insert(sheet.path)
        perform(title: "Couldn't Move to Trash") { store in
            try store.trashSheet(sheet.path, movedImage: recordImageMove)
        } didPerform: { trashedPath in
            // Project links are remapped synchronously; hide their Trash destination too until
            // the rescan can publish matching Trash metadata instead of a transient missing row.
            self.pendingRemovals.insert(trashedPath)
            self.remapConnection(from: sheet.path, to: trashedPath)
            self.suspendConnection(path: trashedPath)
        } didFail: { _ in
            self.pendingRemovals.remove(sheet.path)
        } then: { trashedPath in
            // Closing the note clears the editor's undo history, so register after it.
            if self.openSheet?.path == sheet.path { self.closeSheet() }
            done(trashedPath)
        }
    }

    /// File › Move to Trash and the row menus: trash `sheet`, registering "Undo Move to Trash",
    /// which restores it to where it was.
    func moveToTrash(_ sheet: SheetMeta) {
        guard !sheet.isTrashed else { return }
        trash(sheet) { [weak self] trashedPath in
            guard let self, let undo = self.undoManager else { return }
            undo.beginUndoGrouping()
            undo.registerUndo(withTarget: self) { model in
                model.pendingRemovals.remove(sheet.path)
                model.restore(path: trashedPath, toGroup: sheet.group)
            }
            undo.setActionName("Move to Trash")
            undo.endUndoGrouping()
        }
    }

    /// A project's copied file (a PDF, an image, a table) to the Trash: its row leaves the page at
    /// once (`pendingRemovals`) and its entry leaves `project.md`; “Undo Move to Trash” puts the
    /// file back and lists it again where it was.
    func trashProjectFile(folder: String, target: String) {
        let entry = project(folder)?.entries.first { $0.target == target }
        // A Claude Code note open in the editor: its typing saved first, then the project shows.
        if openSheet?.path == target {
            endMarkUpBeforeLeavingNote()
            flushSave()
            closeSheet()
            showsProject = folder
        }
        if besidePath == target { closeBeside() }
        pendingRemovals.insert(target)
        perform(title: "Couldn't Move to Trash") { store in
            try store.trashProjectFile(target)
        } didPerform: { trashedPath in
            self.remapClaudeEdits(from: target, to: trashedPath)
            if entry != nil { self.removeFromProject(folder: folder, target: target) }
            if self.projectPreview?.target == target { self.projectPreview = nil; self.showsProject = folder }
        } didFail: { _ in
            self.pendingRemovals.remove(target)
        } then: { [weak self] trashedPath in
            guard let self, let undo = self.undoManager else { return }
            undo.beginUndoGrouping()
            undo.registerUndo(withTarget: self) { model in
                model.restoreProjectFile(trashedPath, to: target, folder: folder, entry: entry)
            }
            undo.setActionName("Move to Trash")
            undo.endUndoGrouping()
        }
    }

    /// A PDF kept in a folder (Save PDF to…) to the Trash, with Undo.
    func trashFolderPDF(_ path: String) {
        perform(title: "Couldn't Move to Trash") { store in
            try store.trashFolderPDF(path)
        } didPerform: { _ in
            if self.projectPreview?.target == path { self.projectPreview = nil }
        } then: { [weak self] trashedPath in
            guard let self, let undo = self.undoManager else { return }
            undo.registerUndo(withTarget: self) { model in
                model.perform(title: "Couldn't Restore File") { store in try store.restoreFolderPDF(trashedPath, to: path) } then: { _ in }
            }
            undo.setActionName("Move to Trash")
        }
    }

    private func restoreProjectFile(_ trashedPath: String, to target: String, folder: String, entry: ProjectFile.Entry?) {
        perform(title: "Couldn't Restore File") { store in
            try store.restoreProjectFile(trashedPath, to: target)
        } didPerform: { path in
            self.remapClaudeEdits(from: trashedPath, to: path)
            if let entry { self.listInProject(folder, path: path, title: entry.title, section: entry.section) }
        } then: { _ in }
    }

    func restore(_ sheet: SheetMeta) { restore(path: sheet.path) }

    /// Restore a trashed note: to the Inbox (as the web app does), or back to `group` (Undo
    /// Move to Trash) while that folder still exists.
    func restore(path trashedPath: String, toGroup group: String = "") {
        perform(title: "Couldn't Restore Note") { store in
            let path = try store.restoreSheet(trashedPath, movedImage: recordImageMove)
            guard !group.isEmpty, let moved = try? store.moveSheet(path, to: group, movedImage: recordImageMove) else { return path }
            return moved
        } didPerform: { path in
            self.remapConnection(from: trashedPath, to: path)
        } then: { path in
            self.scope = .all
            self.selectedSheet = path
            if self.openSheet?.path != path { self.open(path) }
        }
    }

    func emptyTrash() {
        if openSheet?.isTrashed == true { closeSheet() }
        let trashed = snapshot.trash.map(\.path)
        perform(title: "Couldn't Empty Trash") { store in try store.emptyTrash() } didPerform: { _ in
            self.handwriting.remove(trashed)
            self.removeDebates(for: trashed)
            self.markup.removeNoteMarkups(for: trashed)
            do { try self.notePins?.clearTrash() } catch { self.notePins = nil; self.report(error, title: "Couldn't Update Pins") }
            do { try self.journalNote?.clearTrash() } catch { self.journalNote = nil; self.report(error, title: "Couldn't Update Journal") }
            do { try self.claudeNotes?.clearTrash() } catch { self.report(error, title: "Couldn't Update Claude's Notes") }
            do { try self.claudeEdits?.clearTrash() } catch { self.report(error, title: "Couldn't Update Claude's Notes") }
            try? self.voiceNotes?.clearTrash()
            self.dropTrashedProjectEntries()
            self.projectSuggestions.clearTrash()
            do { try NoteHistoryQueue.shared.sync { try self.noteHistory?.clearTrash() } }
            catch { self.report(error, title: "Couldn't Update Note History") }
        } then: { _ in }
    }

    private func closeSheet() {
        // Marking up the note that closes (moved away, trashed elsewhere): its marks are saved first.
        endMarkUpBeforeLeavingNote()
        transcriptSummary.cancel(clearStatus: true)
        libraryAI.cancelNoteAsk()
        openSheet = nil
        selectedSheet = nil
        dirty = false
        editor.load("", editable: false)
        updateEditorTitle()
        updateOutline()
        stats = .zero
    }

    // MARK: - Groups

    func newGroup(in parent: String? = nil) {
        let parent = parent ?? GroupID.inbox
        let title = parent.isEmpty ? "New Folder" : "New Folder in “\(GroupID.displayName(parent))”"
        prompt = PromptRequest(title: title, placeholder: "Folder name", confirm: "Create") { [weak self] name in
            guard let self, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            self.perform(title: "Couldn't Create Folder") { store in try store.createGroup(in: parent, name: name) } then: { _ in }
        }
    }

    func rename(group: GroupNode) {
        prompt = PromptRequest(title: "Rename Folder", initial: group.name, placeholder: "Folder name", confirm: "Rename") { [weak self] name in
            guard let self, !name.isEmpty, name != group.name else { return }
            self.flushSave()
            let openPath = self.openSheet?.path
            self.perform(title: "Couldn't Rename Folder") { store in try store.renameGroup(group.path, to: name) } didPerform: { newPath in
                self.remapConnection(from: group.path, to: newPath, descendants: true)
            } then: { newPath in
                if let p = openPath, p.hasPrefix(group.path + "/") {
                    self.open(newPath + p.dropFirst(group.path.count))
                }
            }
        }
    }

    func duplicate(group: GroupNode) {
        perform(title: "Couldn't Duplicate Folder") { store in try store.duplicateGroup(group.path) } then: { _ in }
    }

    func trash(group: GroupNode) {
        flushSave()
        let openInside = openSheet.map { $0.path.hasPrefix(group.path + "/") } ?? false
        perform(title: "Couldn't Move to Trash") { store in try store.trashGroup(group.path) } didPerform: { trashedPath in
            self.remapConnection(from: group.path, to: trashedPath, descendants: true)
            self.suspendConnection(path: trashedPath, descendants: true)
        } then: { _ in
            if openInside { self.closeSheet() }
        }
    }

    // MARK: - Format menu

    var canFormat: Bool { !isOpeningLibrary && !lock.isLocked && (openSheet.map { !$0.isTrashed } ?? false) }

    /// Cmd+K: unlink when inside a link; otherwise link the selection to the
    /// URL on the clipboard (Mac), or ask for one.
    func toggleLink() {
        let editor = formatEditor
        guard canFormat, editor.canFormat else { return }
        if editor.unlink() { return }
        #if os(macOS)
        if let s = NSPasteboard.general.string(forType: .string), MarkdownFormat.looksLikeURL(s) {
            editor.link(s.trimmingCharacters(in: .whitespacesAndNewlines))
            return
        }
        #endif
        prompt = PromptRequest(title: "Link", placeholder: "https://", confirm: "Add Link") { url in
            guard !url.isEmpty else { return }
            editor.link(url)
            editor.focus()
        }
    }

    /// The editor the Format menu acts on: the Draft pane's while its text has keyboard focus, else the note's.
    var formatEditor: EditorController {
        #if os(macOS)
        if let tv = draftEditor.textView, tv.window != nil, tv.window?.firstResponder === tv { return draftEditor }
        #endif
        return editor
    }

    // MARK: - Drawer + Focus

    /// NavigationSplitView's view of the drawer (Mac / iPad). The system sidebar
    /// button and ⌃⌘S write through here. Marking up shows the note alone, full width (both
    /// margins to write in), and nothing brings the columns back until it ends; the drawer's
    /// own setting is untouched, so they come back exactly as they were.
    var columnVisibility: NavigationSplitViewVisibility {
        get { drawerOpen && !isFocus && !isMarkingUp ? .all : .detailOnly }
        set {
            guard !isMarkingUp else { return }
            let open = newValue != .detailOnly
            guard open != (drawerOpen && !isFocus) else { return }
            drawerOpen = open
            if open { isFocus = false }
        }
    }

    var sidebarVisible: Bool { drawerOpen && !isFocus }

    /// The drawer / Focus slide: none with Reduce Motion.
    private var drawerAnimation: Animation? {
        Motion.animation(.easeInOut(duration: Theme.standard.drawerAnimation), reduced: Motion.systemReduced)
    }

    func toggleSidebar() {
        guard !isMarkingUp else { return }
        withAnimation(drawerAnimation) {
            if isFocus { isFocus = false; drawerOpen = true } else { drawerOpen.toggle() }
        }
    }

    func setDrawer(open: Bool) {
        guard !isMarkingUp, open != drawerOpen || (open && isFocus) else { return }
        withAnimation(drawerAnimation) {
            drawerOpen = open
            if open { isFocus = false }
        }
    }

    func toggleFocus() {
        withAnimation(drawerAnimation) { isFocus.toggle() }
    }

    /// Esc: leave Focus. Returns false when not in Focus, so Esc does its usual thing.
    @discardableResult
    func exitFocus() -> Bool {
        guard isFocus else { return false }
        toggleFocus()
        return true
    }

    /// Trackpad swipe: fingers left hides the drawer, right shows it.
    func stepPanes(hide: Bool) {
        if hide { if isFocus { return } else { setDrawer(open: false) } } else { setDrawer(open: true) }
    }

    func focusDrawer() {
        setDrawer(open: true)
        drawerFocusRequest += 1
    }

    func focusNote() {
        guard openSheet != nil else { return }
        editor.focus()
    }

    /// A failed/pending connection read must not turn a connected note into an ordinary one.
    /// Downloads retry the load on refresh; the writer can then retry without lost metadata.
    private func requireNoteConnections() throws {
        guard !isOpeningLibrary, noteConnections != nil else {
            throw NSError(domain: "ECPad.Library", code: 1, userInfo: [NSLocalizedDescriptionKey:
                noteConnectionError ?? "Note connections are still loading. Try again when the library is ready."])
        }
    }

    // MARK: - Helpers

    /// Run a file operation, report failures, refresh, then continue with the result.
    private func perform<T>(title: String = AppCopy.genericErrorTitle, _ op: (LibraryStore) throws -> T,
                            didPerform: (T) -> Void = { _ in }, didFail: (Error) -> Void = { _ in },
                            then: @escaping (T) -> Void) {
        guard let store else { return }
        do {
            try requireNoteConnections()
            let result = try op(store)
            didPerform(result) // Invalidate captured connection paths before any await.
            Task {
                await refresh()
                then(result)
            }
        } catch { didFail(error); report(error, title: title) }
    }

    /// VoiceOver names the editor after the open note.
    private func updateEditorTitle() {
        editor.accessibilityTitle = (openSheetMeta ?? openClaudeCodeNote).map { $0.title.isEmpty ? "Untitled" : $0.title } ?? "Note"
    }

    /// The open note's library entry (title, folder), or nil.
    var openSheetMeta: SheetMeta? {
        guard let path = openSheet?.path else { return nil }
        return (openSheet?.isTrashed == true ? snapshot.trash : snapshot.sheets).first { $0.path == path }
    }

    func report(_ error: Error, title: String = AppCopy.genericErrorTitle) {
        errorTitle = title
        errorMessage = error.localizedDescription
    }
}
