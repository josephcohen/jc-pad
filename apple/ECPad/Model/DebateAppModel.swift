import Foundation

/// Selection-driven highlight action for the Debate transcript editor.
enum DebateHighlightAction: Equatable, Sendable {
    case none
    case highlight
    case remove(UUID)
}

/// Which surface DebatePane shows once a Conclusion Doc has been generated.
enum DebatePaneTab: String, CaseIterable, Identifiable, Sendable {
    case debate = "Debate"
    case conclusion = "Conclusion"
    var id: Self { self }
}

/// AppModel coordination for Debate (Fable 5.2 vs. Google Neon anchored on the open note).
/// Mirrors Analyze and Synthesize: gathers the open note (and optional project context) off the
/// main thread, streams through `LibraryAIController.noteDebate` into native `MarkdownEditor`s,
/// supports highlighting points across devices, generates a Conclusion Doc weighing those
/// highlights, and writes back via Add to Note (one undo step) or Keep as Note.
extension AppModel {
    /// What material a debate reads alongside the open note.
    enum DebateScope: String, Hashable, CaseIterable, Sendable {
        case note
        case project
    }

    var noteDebate: DebateController { libraryAI.noteDebate }

    /// The path currently targeted by the Debate UI: the open Project Debate Doc when previewing
    /// one, else the open note's path.
    var activeDebatePath: String? {
        if let preview = projectPreview, preview.type == .debate { return preview.target }
        return openSheet?.path
    }

    /// The project folder when the open detail is a Project Debate Doc.
    var openProjectDebateFolder: String? {
        guard let preview = projectPreview, preview.type == .debate else { return nil }
        return (preview.target as NSString).deletingLastPathComponent
    }

    /// The open note or Project Debate Doc has a debate running (locally or on another device) or saved in memory.
    var openNoteHasDebate: Bool {
        guard let path = activeDebatePath, noteDebate.sourcePath == path else { return false }
        return noteDebate.isActive || noteDebate.hasTurns
    }

    /// True while THIS device is actively running a debate on the active note or project.
    var isDebatingOpenNote: Bool {
        noteDebate.isWorking && noteDebate.sourcePath == activeDebatePath
    }

    /// True while THIS device is streaming a Conclusion Doc for the active note or project.
    var isGeneratingDebateConclusionOnOpenNote: Bool {
        noteDebate.isGeneratingConclusion && noteDebate.sourcePath == activeDebatePath
    }

    /// True while ANOTHER device is actively streaming a debate or conclusion for the active note or project.
    var isDebatingRemotelyOnOpenNote: Bool {
        (noteDebate.isRemoteWorking || noteDebate.isRemoteGeneratingConclusion) && noteDebate.sourcePath == activeDebatePath
    }

    /// True while either this device or another device is actively streaming the active debate or conclusion.
    var isDebateBusyOpenNote: Bool {
        isDebatingOpenNote || isGeneratingDebateConclusionOnOpenNote || isDebatingRemotelyOnOpenNote
    }

    /// The Debate surface shows the active note's or project's transcript (never another's).
    var showsDebateResult: Bool {
        noteDebate.sourcePath != nil && noteDebate.sourcePath == activeDebatePath && noteDebate.hasTurns
    }

    /// True when the active debate has a Conclusion Doc (streaming or finished).
    var showsDebateConclusion: Bool {
        noteDebate.sourcePath != nil && noteDebate.sourcePath == activeDebatePath
            && (noteDebate.hasConclusion || noteDebate.isGeneratingConclusion || noteDebate.isRemoteGeneratingConclusion)
    }

    /// Available scopes for the open note: always This note only, plus its project when inside one.
    var debateScopes: [DebateScope] {
        analysisProject != nil ? [.note, .project] : [.note]
    }

    /// Debate is available on any open, non-trashed note with words.
    var canDebateNote: Bool { canAnalyzeNote }

    /// Factory for the Debate pane's read-only `MarkdownEditor` instances (same typography & padding as AnalysisPane).
    func makeDebateEditor(title: String, interactiveHighlights: Bool) -> EditorController {
        let controller = EditorController()
        controller.accessibilityTitle = title
        controller.marginsVisible = false
        controller.topPadding = Theme.standard.draftPaneEditorPadTop
        controller.sidePadding = Theme.standard.space5
        controller.staysAtStart = true
        if interactiveHighlights {
            controller.canRunSelectionCommand = { [weak self] command in
                self?.canRunDebateSelectionCommand(command) ?? false
            }
            controller.onSelectionCommand = { [weak self] command in
                self?.runDebateSelectionCommand(command)
            }
            controller.onSelectionChange = { [weak self] in
                self?.refreshDebateHighlightAction()
            }
        }
        return controller
    }

    /// Updates `debateEditor` with the current transcript and re-applies highlighted passage ranges.
    func showDebateStream() {
        let mine = noteDebate.sourcePath == activeDebatePath
        let text = mine ? noteDebate.displayMarkdown : ""
        let currentRun = mine ? noteDebate.run : nil
        let isProjectDoc = openProjectDebateFolder != nil
        debateEditor.sidePadding = isProjectDoc ? nil : Theme.standard.space5
        debateEditor.topPadding = isProjectDoc ? Theme.standard.space6 : Theme.standard.draftPaneEditorPadTop
        debateEditor.setTypography(typography)
        if debateEditor.text != text {
            if let currentRun, currentRun == debateShownRun, text.hasPrefix(debateEditor.text), !debateEditor.text.isEmpty {
                debateEditor.showStreamed(text)
            } else {
                debateEditor.load(text, editable: false)
                debateShownRun = currentRun
            }
        }
        pushDebateHighlights()
    }

    /// Updates `debateConclusionEditor` with the streaming or finished Conclusion Doc.
    func showDebateConclusionStream() {
        let mine = noteDebate.sourcePath == activeDebatePath
        let text = mine ? noteDebate.conclusion : ""
        let currentRun = mine ? noteDebate.run : nil
        let isProjectDoc = openProjectDebateFolder != nil
        debateConclusionEditor.sidePadding = isProjectDoc ? nil : Theme.standard.space5
        debateConclusionEditor.topPadding = isProjectDoc ? Theme.standard.space6 : Theme.standard.draftPaneEditorPadTop
        debateConclusionEditor.setTypography(typography)
        guard debateConclusionEditor.text != text else { return }
        if let currentRun, currentRun == debateConclusionShownRun, text.hasPrefix(debateConclusionEditor.text), !debateConclusionEditor.text.isEmpty {
            debateConclusionEditor.showStreamed(text)
        } else {
            debateConclusionEditor.load(text, editable: false)
            debateConclusionShownRun = currentRun
        }
    }

    /// Resolves stored `DebateHighlight`s against `debateEditor.text` and paints them behind glyphs.
    func pushDebateHighlights() {
        guard noteDebate.sourcePath == activeDebatePath else {
            debateEditor.setNoteHighlights([:])
            refreshDebateHighlightAction()
            return
        }
        let text = debateEditor.text
        var ranges: [String: NSRange] = [:]
        for item in noteDebate.highlights {
            if let range = item.resolve(in: text), range.length > 0 {
                ranges[item.id.uuidString] = range
            }
        }
        debateEditor.setNoteHighlights(ranges)
        refreshDebateHighlightAction()
    }

    func canRunDebateSelectionCommand(_ command: SelectionCommand) -> Bool {
        guard showsDebateResult else { return false }
        let selection = debateEditor.selection
        switch command {
        case .removeHighlight:
            return debateEditor.noteHighlight(for: selection) != nil
        case .highlight:
            guard selection.length > 0, debateEditor.noteHighlight(for: selection) == nil else { return false }
            return NoteHighlights.trimmed(selection, in: debateEditor.storage.nsString) != nil
        case .enhance, .ask, .comment, .addTo, .openLink:
            return false
        }
    }

    func runDebateSelectionCommand(_ command: SelectionCommand) {
        switch command {
        case .highlight: highlightDebateSelection()
        case .removeHighlight: removeDebateSelectionHighlight()
        default: break
        }
    }

    func refreshDebateHighlightAction() {
        guard showsDebateResult else {
            if debateHighlightAction != .none { debateHighlightAction = .none }
            return
        }
        let selection = debateEditor.selection
        let next: DebateHighlightAction
        if let idString = debateEditor.noteHighlight(for: selection), let id = UUID(uuidString: idString) {
            next = .remove(id)
        } else if selection.length > 0, NoteHighlights.trimmed(selection, in: debateEditor.storage.nsString) != nil {
            next = .highlight
        } else {
            next = .none
        }
        if debateHighlightAction != next { debateHighlightAction = next }
    }

    /// Toggles highlight for the current selection in `debateEditor` (right-click, edit menu, or button).
    func toggleDebateSelectionHighlight() {
        switch debateHighlightAction {
        case .highlight: highlightDebateSelection()
        case .remove: removeDebateSelectionHighlight()
        case .none: break
        }
    }

    func highlightDebateSelection() {
        guard showsDebateResult,
              let item = DebateEngine.highlight(for: debateEditor.selection, in: debateEditor.text) else { return }
        noteDebate.addHighlight(item)
        pushDebateHighlights()
        let end = NSMaxRange(debateEditor.selection)
        debateEditor.selection = NSRange(location: end, length: 0)
    }

    func removeDebateSelectionHighlight() {
        guard showsDebateResult,
              let idString = debateEditor.noteHighlight(for: debateEditor.selection),
              let id = UUID(uuidString: idString) else { return }
        noteDebate.removeHighlight(id: id)
        pushDebateHighlights()
    }

    /// Loads the active note's or Project Debate Doc's synced debate from `<library>/.ecpad/debates/`.
    func loadOpenDebate() {
        guard let path = activeDebatePath else { return }
        if openProjectDebateFolder == nil && isOpenSheetDownloading { return }
        Task { [weak self] in
            guard let self else { return }
            await self.noteDebate.loadSynced(path: path)
            guard self.activeDebatePath == path else { return }
            self.showDebateStream()
            self.showDebateConclusionStream()
            if self.openProjectDebateFolder == nil && self.isClaudePaneVisible && self.sideWritingMode == .reading
                && self.openNoteResultMode == nil && self.openNoteHasDebate {
                self.openClaudePane(.debate)
            }
        }
    }

    /// Checks whether another device updated the active debate file and reloads it live.
    func debateAfterRemoteChange() {
        guard let path = activeDebatePath, !noteDebate.isLocallyBusy else { return }
        if openProjectDebateFolder == nil && isOpenSheetDownloading { return }
        Task { [weak self] in
            guard let self else { return }
            await self.noteDebate.reloadIfChangedElsewhere(path: path)
            guard self.activeDebatePath == path else { return }
            self.showDebateStream()
            self.showDebateConclusionStream()
        }
    }

    /// Follows folder moves / renames / Trash for synced debate files.
    func remapDebate(from: String, to: String, descendants: Bool) {
        guard descendants else { return }
        let prefix = from + "/"
        let known = snapshot.sheets.map(\.path) + snapshot.trash.map(\.path) + Array(snapshot.projectDocuments.keys)
        let moves = Set(known).filter { $0.hasPrefix(prefix) }.sorted().map { (from: $0, to: to + $0.dropFirst(from.count)) }
        noteDebate.remapSynced(moves)
    }

    /// Removes synced debate files when Trash is emptied.
    func removeDebates(for paths: [String]) {
        noteDebate.removeSynced(paths)
    }

    /// Opens Debate for the open note: inside the Claude pane on macOS, full screen on iPhone/iPad.
    func openNoteDebate() {
        #if os(macOS)
        openClaudePane(.debate)
        #else
        guard openSheet != nil else { return }
        showPhoneDebate = true
        #endif
    }

    /// Starts a fresh 3-round debate between Fable 5.2 and Google Neon on the open note.
    func debateOpenNote(scope chosen: DebateScope, focus: String) {
        guard canDebateNote else { return }
        flushSave()
        guard let path = openSheet?.path else { return }
        let scope: DebateScope = (chosen == .project && analysisProject != nil) ? .project : .note
        let project = scope == .project ? analysisProject : nil
        let note = SessionAnalysisSession(title: draftSourceTitle, date: openSheetMeta?.mtime,
                                          text: NoteImages.promptText(editor.text))
        debateTab = .debate
        guard noteDebate.begin(path: path, project: project?.folder, focus: focus) else { return }
        showDebateStream()
        showDebateConclusionStream()
        noteDebate.send { [weak self] in
            await self?.buildDebateMaterial(path: path, note: note, project: project)
        }
    }

    /// Runs one more back-and-forth exchange (Fable 5.2 → Google Neon) with an optional writer steer.
    func continueDebateOnOpenNote(scope chosen: DebateScope, interjection: String) {
        guard canDebateNote, noteDebate.canContinue, let path = openSheet?.path, noteDebate.sourcePath == path else { return }
        flushSave()
        let scope: DebateScope = (chosen == .project && analysisProject != nil) ? .project : .note
        let project = scope == .project ? analysisProject : nil
        let note = SessionAnalysisSession(title: draftSourceTitle, date: openSheetMeta?.mtime,
                                          text: NoteImages.promptText(editor.text))
        debateTab = .debate
        _ = noteDebate.continueDebate(interjection: interjection) { [weak self] in
            await self?.buildDebateMaterial(path: path, note: note, project: project)
        }
    }

    /// Generates a decision-ready Conclusion Doc weighing the debate and any highlighted points.
    func generateDebateConclusion(scope chosen: DebateScope) {
        guard canDebateNote, noteDebate.canGenerateConclusion, let path = openSheet?.path, noteDebate.sourcePath == path else { return }
        flushSave()
        let scope: DebateScope = (chosen == .project && analysisProject != nil) ? .project : .note
        let project = scope == .project ? analysisProject : nil
        let note = SessionAnalysisSession(title: draftSourceTitle, date: openSheetMeta?.mtime,
                                          text: NoteImages.promptText(editor.text))
        if noteDebate.generateConclusion({ [weak self] in
            await self?.buildDebateMaterial(path: path, note: note, project: project)
        }) {
            debateTab = .conclusion
            showDebateConclusionStream()
        }
    }

    private func buildDebateMaterial(path: String, note: SessionAnalysisSession, project: Project?) async -> String? {
        let today = Date()
        guard let project else {
            return await Task.detached(priority: .userInitiated) {
                DebateEngine.material(note: note, today: today)
            }.value
        }
        let link = ProjectFile.destination(for: path, from: project.filePath)
        let items = projectSynthesisItems(project.folder).filter { $0.link != link }
        let myDoc = projectMyDoc(project.folder)?.path != path ? analysisMyDocText(project.folder) : nil
        let aiDoc = projectSynthesisText(project.folder)
        let name = project.name
        return await Task.detached(priority: .userInitiated) {
            DebateEngine.material(note: note, projectName: name, items: items, myDoc: myDoc, aiDoc: aiDoc, today: today)
        }.value
    }

    /// Add to Note: a finished debate on the open, writable note.
    var canAddDebateToNote: Bool {
        canFormat && showsProject == nil && noteDebate.finishedMarkdown != nil && noteDebate.sourcePath == openSheet?.path
    }

    /// Inserts `## Debate (Fable 5.2 & Google Neon)` into the open note (replacing an earlier debate
    /// section) as one undo step "Add Debate", then saves.
    func addDebateToNote() {
        guard canAddDebateToNote, let body = noteDebate.finishedMarkdown, snapshotBeforeClaudeEdit() else { return }
        let change = SessionAnalysisEngine.edit(body, in: editor.text, kind: .debate)
        editor.replace(change.range, with: change.text,
                       selecting: NSRange(location: change.range.location, length: 0),
                       undoName: "Add Debate")
        flushSave()
    }

    /// Keep as Note: a finished debate whose source note is still in the library.
    var canKeepDebate: Bool {
        guard isUsable, noteDebate.finishedMarkdown != nil, let source = noteDebate.sourcePath else { return false }
        return snapshot.sheets.contains { $0.path == source }
    }

    /// Saves the debate as `"Debate · <title>"` beside the source note, marked as AI-written, and opens it.
    func keepDebateAsNote() {
        guard canKeepDebate, let store, let source = noteDebate.sourcePath, let body = noteDebate.finishedMarkdown else { return }
        let sourceTitle = snapshot.sheets.first { $0.path == source }?.title ?? ""
        let title = "Debate · " + (sourceTitle.isEmpty ? "Untitled" : sourceTitle)
        do {
            let path = try keepClaudeNote("# \(title)\n\n\(body)\n", in: store, source: source,
                                          folder: (source as NSString).deletingLastPathComponent,
                                          project: noteDebate.projectFolder, title: title)
            noteDebate.forget()
            showsDraftPane = false
            if showPhoneDebate {
                showPhoneDebate = false
                showNotePanelSheet = false
            }
            open(path)
            Task { await refresh() }
        } catch {
            report(error, title: "Couldn't Keep Debate")
        }
    }

    /// Add Conclusion to Note: a finished Conclusion Doc on the open, writable note.
    var canAddDebateConclusionToNote: Bool {
        canFormat && showsProject == nil && noteDebate.finishedConclusion != nil && noteDebate.sourcePath == openSheet?.path
    }

    /// Inserts `## Conclusion (Debate)` into the open note as one undo step "Add Conclusion", then saves.
    func addDebateConclusionToNote() {
        guard canAddDebateConclusionToNote, let body = noteDebate.finishedConclusion, snapshotBeforeClaudeEdit() else { return }
        let change = SessionAnalysisEngine.edit(body, in: editor.text, kind: .debateConclusion)
        editor.replace(change.range, with: change.text,
                       selecting: NSRange(location: change.range.location, length: 0),
                       undoName: "Add Conclusion")
        flushSave()
    }

    /// Keep Conclusion Doc as Note: creates `"Conclusion · <title>"` beside the source note and opens it.
    var canKeepDebateConclusion: Bool {
        guard isUsable, noteDebate.finishedConclusion != nil, let source = noteDebate.sourcePath else { return false }
        return snapshot.sheets.contains { $0.path == source }
    }

    func keepDebateConclusionAsNote() {
        guard canKeepDebateConclusion, let store, let source = noteDebate.sourcePath, let body = noteDebate.finishedConclusion else { return }
        let sourceTitle = snapshot.sheets.first { $0.path == source }?.title ?? ""
        let title = "Conclusion · " + (sourceTitle.isEmpty ? "Untitled" : sourceTitle)
        do {
            let path = try keepClaudeNote("# \(title)\n\n\(body)\n", in: store, source: source,
                                          folder: (source as NSString).deletingLastPathComponent,
                                          project: noteDebate.projectFolder, title: title)
            showsDraftPane = false
            if showPhoneDebate {
                showPhoneDebate = false
                showNotePanelSheet = false
            }
            open(path)
            Task { await refresh() }
        } catch {
            report(error, title: "Couldn't Save Conclusion Doc")
        }
    }

    // MARK: Project Debate Doc (Docs row alongside My Doc, AI Doc, Highlights)

    /// Opens the project's dedicated Debate Doc full width in the detail column (Mac, iPad, iPhone).
    func openProjectDebate(_ folder: String) {
        guard isUsable, let project = project(folder) else { return }
        projectReadAllFolder = nil
        flushSave()
        detailPage = nil
        showsProject = nil
        debateTab = .debate
        let path = ProjectMasterDocs.debatePath(folder)
        projectPreview = ProjectItem(type: .debate, title: "Debate", target: path, subtitle: project.name)
        noteDebate.noteOpened(path: path)
        showDebateStream()
        showDebateConclusionStream()
        loadOpenDebate()
        if usesPhoneStack { phoneShowDetail() }
    }

    /// True when the project has material Fable 5.2 and Google Neon can debate (AI Doc, My Doc, or items).
    func canDebateProject(_ folder: String) -> Bool {
        guard isUsable, project(folder) != nil else { return false }
        if projectSynthesisText(folder) != nil { return true }
        if let myDoc = analysisMyDocText(folder), !myDoc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return !projectSynthesisItems(folder).isEmpty
    }

    /// Starts a 3-round Fable 5.2 vs. Google Neon debate across the whole project (AI Doc, My Doc,
    /// highlights, and project items).
    func debateProject(_ folder: String, focus: String) {
        guard canDebateProject(folder), let project = project(folder) else { return }
        flushSave()
        let path = ProjectMasterDocs.debatePath(folder)
        debateTab = .debate
        guard noteDebate.begin(path: path, project: folder, focus: focus) else { return }
        showDebateStream()
        showDebateConclusionStream()
        noteDebate.send { [weak self] in
            await self?.buildProjectDebateMaterial(project: project)
        }
    }

    /// Runs one more steered exchange on the open Project Debate Doc.
    func continueProjectDebate(_ folder: String, interjection: String) {
        guard canDebateProject(folder), let project = project(folder), noteDebate.canContinue,
              noteDebate.sourcePath == ProjectMasterDocs.debatePath(folder) else { return }
        flushSave()
        debateTab = .debate
        _ = noteDebate.continueDebate(interjection: interjection) { [weak self] in
            await self?.buildProjectDebateMaterial(project: project)
        }
    }

    /// Generates a Conclusion Doc for the Project Debate Doc, weighing any highlighted points.
    func generateProjectDebateConclusion(_ folder: String) {
        guard canDebateProject(folder), let project = project(folder), noteDebate.canGenerateConclusion,
              noteDebate.sourcePath == ProjectMasterDocs.debatePath(folder) else { return }
        flushSave()
        if noteDebate.generateConclusion({ [weak self] in
            await self?.buildProjectDebateMaterial(project: project)
        }) {
            debateTab = .conclusion
            showDebateConclusionStream()
        }
    }

    private func buildProjectDebateMaterial(project: Project) async -> String? {
        let today = Date()
        let aiDoc = projectSynthesisText(project.folder)
        let myDoc = analysisMyDocText(project.folder)
        let items = projectSynthesisItems(project.folder)
        let highlightQuotes = projectHighlightGroups(project.folder)
            .flatMap { group in group.highlights.map { "\"\($0.quote)\" (\(group.item.title))" } }
        let name = project.name
        return await Task.detached(priority: .userInitiated) {
            DebateEngine.projectMaterial(projectName: name, aiDoc: aiDoc, myDoc: myDoc,
                                         items: items, highlights: highlightQuotes, today: today)
        }.value
    }

    /// Saves the project debate transcript as `"Debate · <Project>"` inside the project and opens it.
    func keepProjectDebateAsNote(_ folder: String) {
        guard isUsable, let store, let project = project(folder),
              let body = noteDebate.finishedMarkdown,
              noteDebate.sourcePath == ProjectMasterDocs.debatePath(folder) else { return }
        let title = "Debate · \(project.name)"
        do {
            let path = try keepClaudeNote("# \(title)\n\n\(body)\n", in: store, source: project.filePath,
                                          folder: project.folder, project: project.folder, title: title)
            open(path)
            Task { await refresh() }
        } catch {
            report(error, title: "Couldn't Save Project Debate")
        }
    }

    /// Saves the project debate's Conclusion Doc as `"Conclusion · <Project>"` inside the project and opens it.
    func keepProjectDebateConclusionAsNote(_ folder: String) {
        guard isUsable, let store, let project = project(folder),
              let body = noteDebate.finishedConclusion,
              noteDebate.sourcePath == ProjectMasterDocs.debatePath(folder) else { return }
        let title = "Conclusion · \(project.name)"
        do {
            let path = try keepClaudeNote("# \(title)\n\n\(body)\n", in: store, source: project.filePath,
                                          folder: project.folder, project: project.folder, title: title)
            open(path)
            Task { await refresh() }
        } catch {
            report(error, title: "Couldn't Save Conclusion Doc")
        }
    }

    /// Lightweight O(1) preview info for the project's Debate row under Docs (never reads disk in body).
    func projectDebateRowInfo(_ folder: String) -> (preview: String, badge: String?) {
        let path = ProjectMasterDocs.debatePath(folder)
        if noteDebate.sourcePath == path, noteDebate.hasTurns {
            if let conclusion = noteDebate.finishedConclusion {
                return (ProjectMasterDocs.preview(conclusion, empty: "Conclusion ready."), "Conclusion")
            }
            let stats = DebateEngine.stats(turns: noteDebate.completedTurns)
            let previewSource = noteDebate.completedTurns.last?.text ?? noteDebate.turns.last?.text ?? ""
            let preview = ProjectMasterDocs.preview(previewSource, empty: "Fable 5.2 & Google Neon debating…")
            let badge = stats.rounds > 0 ? "\(stats.rounds) \(stats.rounds == 1 ? "round" : "rounds")" : nil
            return (preview, badge)
        }
        return ("Fable 5.2 & Google Neon debate this project…", nil)
    }
}
