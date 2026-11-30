import Foundation
import Observation

/// Live state for the **Print Project…** sheet (`ProjectPrintSheet`, 2026-11-30).
@MainActor
@Observable
final class ProjectPrintRequest: Identifiable {
    enum Phase: Equatable {
        case selecting
        case preparing(done: Int, total: Int)
        case failed(String)
    }

    let id = UUID()
    let folder: String
    let name: String
    var items: [ProjectPrint.Item]
    var selectedIDs: Set<String>
    var skipped: [ProjectPrint.SkippedItem]
    var phase: Phase = .selecting

    init(folder: String, name: String, items: [ProjectPrint.Item], skipped: [ProjectPrint.SkippedItem]) {
        self.folder = folder
        self.name = name
        self.items = items
        self.selectedIDs = Set(items.filter(\.isReady).map(\.id))
        self.skipped = skipped
    }

    var readyItems: [ProjectPrint.Item] { items.filter(\.isReady) }
    var selectedItems: [ProjectPrint.Item] { items.filter { $0.isReady && selectedIDs.contains($0.id) } }
    var isPreparing: Bool { if case .preparing = phase { true } else { false } }

    var allReadySelected: Bool {
        let ready = readyItems
        return !ready.isEmpty && ready.allSatisfy { selectedIDs.contains($0.id) }
    }

    var selectionSummary: String {
        let readyCount = readyItems.count
        let chosenCount = selectedItems.count
        if readyCount == 0 { return "No printable files in this project." }
        if chosenCount == readyCount {
            return "\(readyCount) \(readyCount == 1 ? "file" : "files") selected"
        }
        return "\(chosenCount) of \(readyCount) files selected"
    }

    var skippedSummary: String? { ProjectPrint.skippedSummary(skipped) }

    var failureMessage: String? {
        if case .failed(let message) = phase { return message }
        return nil
    }

    func toggle(_ id: String) {
        guard !isPreparing else { return }
        if selectedIDs.contains(id) { selectedIDs.remove(id) }
        else if items.contains(where: { $0.id == id && $0.isReady }) { selectedIDs.insert(id) }
    }

    func toggleAll() {
        guard !isPreparing else { return }
        if allReadySelected {
            selectedIDs.removeAll()
        } else {
            selectedIDs = Set(readyItems.map(\.id))
        }
    }
}

extension AppModel {
    // MARK: File › Print… (⌘P) across notes, PDFs, and projects

    /// Whether File › Print… (⌘P) can print what is currently shown: the open PDF, the visible
    /// project overview, the open note, or the active project.
    var canPrintCurrentView: Bool {
        if isViewingPDF { return true }
        if isUsable, !isMarkingUp, detailPage == nil, projectReadAllFolder == nil, projectPreview == nil,
           let folder = showsProject, project(folder) != nil { return true }
        if canPrintCurrentNote { return true }
        if isUsable, !isMarkingUp, let folder = activeProjectFolder, project(folder) != nil { return true }
        return false
    }

    /// Prints what is currently shown (File › Print… ⌘P): the open PDF (with saved Pencil
    /// annotations if any), the visible project overview (opens Print Project…), or the open note.
    func printCurrentView() {
        if isViewingPDF, let file = penFile {
            printPDFFile(file)
        } else if isUsable, !isMarkingUp, detailPage == nil, projectReadAllFolder == nil, projectPreview == nil,
                  let folder = showsProject, project(folder) != nil {
            openProjectPrint(folder)
        } else if canPrintCurrentNote {
            printCurrentNote()
        } else if isUsable, !isMarkingUp, let folder = activeProjectFolder, project(folder) != nil {
            openProjectPrint(folder)
        }
    }

    /// Prints a single viewed PDF (with its saved Pencil annotations if present) via `printing.printer`.
    func printPDFFile(_ file: ProjectItem) {
        guard isUsable, let url = libraryFileURL(file.target), !printing.isPreparing else { return }
        let title = file.title.isEmpty ? url.deletingPathExtension().lastPathComponent : file.title
        let marks = markup.marks(forFile: file.target)
        let item = ProjectPrint.Item(
            id: "pdf:\(file.target)",
            title: title,
            kind: .pdf,
            subtitle: "PDF",
            payload: .pdf(url: url, marks: marks),
            status: .ready,
            inkNotePath: nil
        )
        let paper = printing.paper()
        let typography = typography
        projectPrintTask?.cancel()
        projectPrintTask = Task { [weak self] in
            do {
                let result = try await ProjectPrint.build(items: [item], typography: typography, paper: paper)
                guard !Task.isCancelled, let self else { return }
                self.printing.printer.present(result.pdf, jobName: title)
            } catch is CancellationError {
                return
            } catch {
                self?.report(error, title: "Couldn't Print PDF")
            }
        }
    }

    // MARK: Print Project…

    /// Opens the Print Project… sheet for `folder` with every printable Doc and Item pre-selected.
    func openProjectPrint(_ folder: String) {
        guard isUsable, project(folder) != nil else { return }
        flushSave()
        let request = makeProjectPrintRequest(folder)
        projectPrintTask?.cancel()
        projectPrintTask = nil
        projectPrint = request
    }

    func closeProjectPrint() {
        pendingProjectPrintPresentation = nil
        projectPrintTask?.cancel()
        projectPrintTask = nil
        projectPrint = nil
    }

    /// Invoked by SwiftUI's `.sheet(..., onDismiss:)` once `ProjectPrintSheet` has finished
    /// dismissing, so `NSPrintOperation` / `UIPrintInteractionController` / `ShareSheet` never
    /// race with the sheet's dismissal animation.
    func didDismissProjectPrint() {
        projectPrintSheetMounted = false
        if let present = pendingProjectPrintPresentation {
            pendingProjectPrintPresentation = nil
            Task { @MainActor in present() }
        } else {
            closeProjectPrint()
        }
    }

    /// Collects all printable Docs and live Items of `folder` in project order (pure snapshot read).
    func makeProjectPrintRequest(_ folder: String) -> ProjectPrintRequest {
        let name = projectName(folder)
        let projectURL = libraryURL?.appendingPathComponent(folder, isDirectory: true)
        var items: [ProjectPrint.Item] = []
        var skipped: [ProjectPrint.SkippedItem] = []
        var seenNotePaths = Set<String>()

        func liveNoteText(_ path: String, fallback: String) -> String {
            if openSheet?.path == path { return editor.text }
            if besidePath == path { return besideEditor.text }
            return fallback
        }

        func liveNoteInk(_ path: String) -> [HandwritingInk.Source] {
            if openSheet?.path == path {
                return (editor.handwriting?.sources ?? []) + (editor.markupInk?.sources ?? [])
            }
            return []
        }

        // 1. Docs: My Doc, AI Doc, Highlights (in the project's Docs order).
        if let myDoc = projectMyDoc(folder) {
            seenNotePaths.insert(myDoc.path)
            let title = myDoc.title.isEmpty ? "My Doc" : myDoc.title
            if !myDoc.contentAvailable {
                if let url = libraryFileURL(myDoc.path) { MaterializedFile.requestDownload(url) }
                items.append(ProjectPrint.Item(
                    id: "doc:myDoc", title: title, kind: .doc, subtitle: "My Doc",
                    payload: .markdown(text: "", imageFolder: nil, ink: []),
                    status: .downloading, inkNotePath: myDoc.path
                ))
            } else {
                let text = liveNoteText(myDoc.path, fallback: myDoc.content)
                let ink = liveNoteInk(myDoc.path)
                let hasInk = !ink.isEmpty || handwriting.paths.contains(myDoc.path)
                    || markup.noteMarkup(for: myDoc.path)?.overlay?.groups.isEmpty == false
                if text.contains(where: { !$0.isWhitespace }) || hasInk {
                    let imgFolder = libraryURL?.appendingPathComponent((myDoc.path as NSString).deletingLastPathComponent)
                    items.append(ProjectPrint.Item(
                        id: "doc:myDoc", title: title, kind: .doc, subtitle: "My Doc",
                        payload: .markdown(text: text, imageFolder: imgFolder, ink: ink),
                        status: .ready, inkNotePath: openSheet?.path == myDoc.path ? nil : myDoc.path
                    ))
                } else {
                    skipped.append(.init(title: title, reason: .empty))
                }
            }
        }

        if let rawAI = projectSynthesisText(folder), rawAI.contains(where: { !$0.isWhitespace }) {
            let text = ClaudeText.displayQuotes(rawAI)
            items.append(ProjectPrint.Item(
                id: "doc:aiDoc", title: "\(name) · AI Doc", kind: .doc, subtitle: "AI Doc",
                payload: .markdown(text: text, imageFolder: projectURL, ink: []),
                status: .ready, inkNotePath: nil
            ))
        }

        if let highlightsDoc = projectHighlightsPage(folder) {
            seenNotePaths.insert(highlightsDoc.path)
            let title = highlightsDoc.title.isEmpty ? "\(name) · Highlights" : highlightsDoc.title
            if !highlightsDoc.contentAvailable {
                if let url = libraryFileURL(highlightsDoc.path) { MaterializedFile.requestDownload(url) }
                items.append(ProjectPrint.Item(
                    id: "doc:highlights", title: title, kind: .doc, subtitle: "Highlights",
                    payload: .markdown(text: "", imageFolder: nil, ink: []),
                    status: .downloading, inkNotePath: nil
                ))
            } else {
                let text = liveNoteText(highlightsDoc.path, fallback: highlightsDoc.content)
                if text.contains(where: { !$0.isWhitespace }) {
                    items.append(ProjectPrint.Item(
                        id: "doc:highlights", title: title, kind: .doc, subtitle: "Highlights",
                        payload: .markdown(text: text, imageFolder: projectURL, ink: []),
                        status: .ready, inkNotePath: nil
                    ))
                }
            }
        }

        // 2. Listed Items in the project's exact sort order.
        let listed = projectListedItems(folder, hidesTrashed: true)
        var journalCache: [String: JournalPassages.Days] = [:]

        for item in listed {
            guard item.state == .live else {
                skipped.append(.init(title: item.title, reason: .missing))
                continue
            }
            switch item.type {
            case .note, .meeting, .voice, .claudeCode:
                if seenNotePaths.contains(item.target) { continue }
                seenNotePaths.insert(item.target)
                let meta = item.type == .claudeCode
                    ? claudeCodeNote(item.target)
                    : snapshot.sheets.first(where: { $0.path == item.target })
                guard let meta else {
                    skipped.append(.init(title: item.title, reason: .missing))
                    continue
                }
                let kind: ProjectPrint.Kind = switch item.type {
                case .claudeCode: .claudeCode
                case .meeting: .meeting
                case .voice: .voice
                default: .note
                }
                let subtitle: String = switch item.type {
                case .claudeCode: "Claude Code"
                case .meeting: "Meeting"
                case .voice: "Voice note"
                default: "Note"
                }
                let title = meta.title.isEmpty ? item.title : meta.title
                if !meta.contentAvailable {
                    if let url = libraryFileURL(meta.path) { MaterializedFile.requestDownload(url) }
                    items.append(ProjectPrint.Item(
                        id: "item:\(item.target)", title: title, kind: kind, subtitle: subtitle,
                        payload: .markdown(text: "", imageFolder: nil, ink: []),
                        status: .downloading, inkNotePath: meta.path
                    ))
                    continue
                }
                let text = liveNoteText(meta.path, fallback: meta.content)
                let ink = liveNoteInk(meta.path)
                let hasInk = !ink.isEmpty || handwriting.paths.contains(meta.path)
                    || markup.noteMarkup(for: meta.path)?.overlay?.groups.isEmpty == false
                guard text.contains(where: { !$0.isWhitespace }) || hasInk else {
                    skipped.append(.init(title: title, reason: .empty))
                    continue
                }
                let imgFolder = libraryURL?.appendingPathComponent((meta.path as NSString).deletingLastPathComponent)
                items.append(ProjectPrint.Item(
                    id: "item:\(item.target)", title: title, kind: kind, subtitle: subtitle,
                    payload: .markdown(text: text, imageFolder: imgFolder, ink: ink),
                    status: .ready, inkNotePath: openSheet?.path == meta.path ? nil : meta.path
                ))

            case .passage:
                let (path, day) = JournalPassages.split(item.target)
                guard let day, let sheet = snapshot.sheets.first(where: { $0.path == path }) else {
                    skipped.append(.init(title: item.title, reason: .missing))
                    continue
                }
                if !sheet.contentAvailable {
                    if let url = libraryFileURL(path) { MaterializedFile.requestDownload(url) }
                    items.append(ProjectPrint.Item(
                        id: "item:\(item.target)", title: item.title, kind: .passage, subtitle: "Journal",
                        payload: .markdown(text: "", imageFolder: nil, ink: []),
                        status: .downloading, inkNotePath: nil
                    ))
                    continue
                }
                let days = journalCache[path] ?? JournalPassages.Days(liveNoteText(path, fallback: sheet.content))
                journalCache[path] = days
                guard let passage = days.text(of: day), passage.contains(where: { !$0.isWhitespace }) else {
                    skipped.append(.init(title: item.title, reason: .empty))
                    continue
                }
                let imgFolder = libraryURL?.appendingPathComponent((path as NSString).deletingLastPathComponent)
                items.append(ProjectPrint.Item(
                    id: "item:\(item.target)", title: item.title, kind: .passage, subtitle: "Journal",
                    payload: .markdown(text: "# \(item.title)\n\n\(passage)", imageFolder: imgFolder, ink: []),
                    status: .ready, inkNotePath: nil
                ))

            case .file:
                guard let url = libraryFileURL(item.target), let meta = projectFileMetadata(item.target) else {
                    skipped.append(.init(title: item.title, reason: .missing))
                    continue
                }
                let annotatable = AnnotatableFile.kind(of: item.target)
                let isText = ProjectPrint.isPlainTextFile(item.target)
                guard annotatable != nil || isText else {
                    skipped.append(.init(title: item.title, reason: .unsupportedFile))
                    continue
                }
                let status: ProjectPrint.Status = meta.contentAvailable ? .ready : .downloading
                if status == .downloading { MaterializedFile.requestDownload(url) }
                let marks = markup.marks(forFile: item.target)
                switch annotatable {
                case .pdf:
                    items.append(ProjectPrint.Item(
                        id: "item:\(item.target)", title: item.title, kind: .pdf,
                        subtitle: marks == nil ? "PDF" : "PDF · Marked",
                        payload: .pdf(url: url, marks: marks), status: status, inkNotePath: nil
                    ))
                case .picture:
                    items.append(ProjectPrint.Item(
                        id: "item:\(item.target)", title: item.title, kind: .picture,
                        subtitle: marks == nil ? "Image" : "Image · Marked",
                        payload: .picture(url: url, marks: marks), status: status, inkNotePath: nil
                    ))
                case nil:
                    items.append(ProjectPrint.Item(
                        id: "item:\(item.target)", title: item.title, kind: .textFile, subtitle: "Text",
                        payload: .plainText(url: url), status: status, inkNotePath: nil
                    ))
                }

            case .link:
                skipped.append(.init(title: item.title, reason: .link))

            case .synthesis, .debate:
                break
            }
        }

        return ProjectPrintRequest(folder: folder, name: name, items: items, skipped: skipped)
    }

    /// Renders all selected items of `request` into one combined PDF off the main actor, then hands
    /// it to `printing.printer` (native macOS Print sheet / iOS AirPrint sheet).
    func startProjectPrint(_ request: ProjectPrintRequest) {
        runProjectPrint(request, shareInstead: false)
    }

    /// Renders all selected items of `request` into one combined PDF and hands it to the Share/Save
    /// PDF picker (`pdfShare.sharer`).
    func exportProjectPrintPDF(_ request: ProjectPrintRequest) {
        runProjectPrint(request, shareInstead: true)
    }

    private func runProjectPrint(_ request: ProjectPrintRequest, shareInstead: Bool) {
        let chosen = request.selectedItems
        guard !chosen.isEmpty, !request.isPreparing else { return }
        request.phase = .preparing(done: 0, total: chosen.count)
        let paper = shareInstead ? pdfShare.paper() : printing.paper()
        let typography = typography
        projectPrintTask?.cancel()
        projectPrintTask = Task { [weak self] in
            guard let self else { return }
            // Thaw saved handwriting/markup ink for any closed notes before dispatching off-main.
            var resolved = chosen
            for index in resolved.indices {
                guard !Task.isCancelled else { return }
                guard let path = resolved[index].inkNotePath,
                      case .markdown(let text, let imageFolder, _) = resolved[index].payload else { continue }
                let ink = await self.storedNoteInk(path: path, text: text)
                if !ink.isEmpty {
                    resolved[index].payload = .markdown(text: text, imageFolder: imageFolder, ink: ink)
                }
            }
            guard !Task.isCancelled else { return }
            let itemsToBuild = resolved
            let worker = Task.detached(priority: .userInitiated) {
                do {
                    let built = try await ProjectPrint.build(items: itemsToBuild, typography: typography, paper: paper) { done, total in
                        Task { @MainActor in
                            request.phase = .preparing(done: done, total: total)
                        }
                    }
                    return Result<ProjectPrint.BuildResult, Error>.success(built)
                } catch {
                    return Result<ProjectPrint.BuildResult, Error>.failure(error)
                }
            }
            let buildResult = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, self.projectPrint?.id == request.id else { return }
            switch buildResult {
            case .success(let built):
                var writtenURL: URL?
                if shareInstead {
                    do {
                        writtenURL = try self.pdfShare.writePDF(built.pdf, request.name)
                    } catch {
                        request.phase = .failed(error.localizedDescription)
                        return
                    }
                }
                let present: @MainActor () -> Void = { [weak self] in
                    guard let self else { return }
                    if shareInstead {
                        if let url = writtenURL {
                            self.pdfShare.sharer.present(url, title: request.name)
                        }
                    } else {
                        self.printing.printer.present(built.pdf, jobName: request.name)
                    }
                    if !built.failedItems.isEmpty {
                        let list = built.failedItems.prefix(3).joined(separator: ", ")
                        self.errorTitle = "Some Files Were Skipped"
                        self.errorMessage = "Printed \(built.includedCount) files. Couldn't read: \(list)."
                    }
                }
                self.projectPrintTask = nil
                if self.projectPrintSheetMounted {
                    self.pendingProjectPrintPresentation = present
                    self.projectPrint = nil
                } else {
                    self.projectPrint = nil
                    present()
                }
            case .failure(is CancellationError):
                request.phase = .selecting
            case .failure(let error):
                request.phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Waits for an in-flight project print job (tests).
    func waitForProjectPrint() async { await projectPrintTask?.value }
}
