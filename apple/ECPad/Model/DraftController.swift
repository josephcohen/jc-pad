import Foundation
import Observation
import OSLog

/// One drafting session (Draft with Claude): the source note, the brief, the drafts so far and
/// the document streaming in on the thinking model. `onDraft` hands each finished document to
/// the model, which shows it in the Draft pane and writes it to the draft file outside the library
/// (`DraftStore`; `session()` is what is kept beside it). A session restored after relaunch knows
/// its instructions and the latest draft only; its material is gathered again before the next revision.
@MainActor
@Observable
final class DraftController {
    private static let log = Logger(subsystem: "com.eddie.ecpad", category: "ai-draft")

    struct Turn: Equatable {
        /// The brief for the first draft, the revision instruction after.
        var instruction: String
        var draft: String
    }

    private(set) var sourcePath: String?
    /// What the material was: “Title” for one note, “Project” (N notes) for a folder.
    private(set) var materialLabel = ""
    /// What the pane says while Claude writes: what it is writing from (`materialLabel`).
    var writingLine: String { "Writing from " + (materialLabel.isEmpty ? "this note" : materialLabel) + "…" }
    /// The library folder the draft note goes to.
    private(set) var targetFolder = ""
    /// The project (top-level folder) the session reads, when it reads one.
    private(set) var projectPath: String?
    private(set) var brief = ""
    private(set) var turns: [Turn] = []
    private(set) var streamingText = ""
    private(set) var isWorking = false
    /// Linked web pages are being read before the first request (`AppModel.startDraft`).
    private(set) var isPreparing = false
    /// How many pages that is.
    private(set) var preparingPages = 0
    /// A fixed message (never provider text); nil after a success.
    private(set) var error: String?
    /// The session's id (`DraftStore.id`: its source note, or its project), once begun or restored.
    private(set) var sessionID: String?
    /// When the session began.
    private(set) var created: Date?
    /// Restored from disk: the material is read again before the next revision (`revise(_:material:)`).
    private(set) var needsMaterial = false
    /// Polish (the note's Claude button): Claude's reading of the note and the writer's answers;
    /// nil for a Draft with Claude session. Kept in the session file, never in the note.
    private(set) var polish: PolishSession?
    /// Polish, step 1: Claude is reading the note.
    private(set) var isReadingNote = false
    /// A Polish session (reading, answering, or drafting from the answers), with its own id.
    private(set) var isPolish = false
    /// This library's drafts folder (`DraftStore.directory`); nil without a library.
    @ObservationIgnored var root: () -> URL? = { nil }

    /// The thinking model's stream (nil without a key).
    @ObservationIgnored var streamProvider: () -> ChatEngine.Stream? = { nil }
    /// The thinking model's structured request (Polish's reading; nil without a key).
    @ObservationIgnored var structuredProvider: () -> AIStructuredRequest? = { nil }
    /// Polish's reading arrived, or an answer changed: the session file is written again.
    @ObservationIgnored var onPolishChanged: (() -> Void)?
    @ObservationIgnored var persona: () -> AIPersona = { .default }
    /// A finished document: the text, and whether it is the first of the session.
    @ObservationIgnored var onDraft: ((String, Bool) -> Void)?
    /// A document in progress ended without one (Stop, or an error): the pane shows the last kept draft again.
    @ObservationIgnored var onStopped: (() -> Void)?
    @ObservationIgnored private var material = ""
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    var latestDraft: String? { turns.last?.draft }
    /// The draft's file outside the library, once a document exists.
    var draftURL: URL? {
        guard let sessionID, !turns.isEmpty, let root = root() else { return nil }
        return DraftStore.draftURL(sessionID, in: root)
    }
    /// The session belongs to `path`: its source note, or its project's own file (`project.md`).
    func concerns(_ path: String) -> Bool {
        if path == sourcePath { return true }
        guard let projectPath else { return false }
        return path.hasPrefix(projectPath + "/")
    }

    /// What is kept beside the draft file (no material, no earlier drafts); nil before a document
    /// (or, for Polish, before Claude's questions).
    func session(now: Date = Date()) -> DraftSession? {
        guard let sessionID, let sourcePath, !turns.isEmpty || polish != nil else { return nil }
        return DraftSession(id: sessionID, sourcePath: sourcePath, projectPath: projectPath, materialLabel: materialLabel,
                            brief: brief, instructions: turns.map(\.instruction), created: created ?? now, updated: now, polish: polish)
    }

    /// A saved session (`DraftStore.load`): its instructions, `draft` as the latest document; the
    /// material is read again before the next revision.
    func restore(_ session: DraftSession, draft: String) {
        reset()
        sessionID = session.id
        sourcePath = session.sourcePath
        projectPath = session.projectPath
        // A project's draft is kept as a note in the Inbox that the project lists.
        targetFolder = session.projectPath != nil ? GroupID.inbox : (session.sourcePath as NSString).deletingLastPathComponent
        materialLabel = session.materialLabel
        brief = session.brief
        created = session.created
        polish = session.polish
        isPolish = session.polish != nil
        // A Polish session saved before its first document is back at its questions.
        let instructions = session.instructions.isEmpty && polish == nil ? [session.brief] : session.instructions
        turns = instructions.enumerated().map { Turn(instruction: $1, draft: $0 == instructions.count - 1 ? draft : "") }
        needsMaterial = true
    }

    /// The source or project moved (`from` → `to`, a folder's notes with `descendants`); true
    /// when the session followed, its id changing with it.
    @discardableResult
    func remap(from: String, to: String, descendants: Bool) -> Bool {
        func moved(_ path: String) -> String? {
            if path == from { return to }
            if descendants && path.hasPrefix(from + "/") { return to + path.dropFirst(from.count) }
            return nil
        }
        guard let sourcePath, !to.hasPrefix(GroupID.trash + "/") else { return false }
        let source = moved(sourcePath), project = projectPath.flatMap(moved)
        guard source != nil || project != nil else { return false }
        let newSource = source ?? sourcePath
        self.sourcePath = newSource
        projectPath = project ?? projectPath
        targetFolder = projectPath != nil ? GroupID.inbox : (newSource as NSString).deletingLastPathComponent
        sessionID = isPolish ? DraftStore.polishID(sourcePath: newSource) : DraftStore.id(sourcePath: newSource, projectPath: projectPath)
        return true
    }

    /// Forgets the session (another note's turn).
    func reset() {
        cancel()
        sourcePath = nil
        materialLabel = ""
        targetFolder = ""
        projectPath = nil
        brief = ""
        turns = []
        error = nil
        sessionID = nil
        created = nil
        needsMaterial = false
        material = ""
        polish = nil
        isPolish = false
    }

    /// The writer edited the latest draft (in the Draft pane): the next revision starts from their text.
    func amendLatestDraft(_ text: String) {
        guard !isWorking, let last = turns.indices.last, turns[last].draft != text else { return }
        turns[last].draft = text
    }

    /// Starts a session: the first document from `brief` and `material`; the draft goes to
    /// `targetFolder` (the source's folder unless given).
    func begin(sourcePath: String, material: String, brief: String, label: String = "", targetFolder: String? = nil, projectPath: String? = nil) {
        let brief = brief.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !brief.isEmpty, !isWorking else { return }
        reset()
        self.sourcePath = sourcePath
        self.material = material
        self.brief = brief
        self.materialLabel = label
        self.targetFolder = targetFolder ?? (sourcePath as NSString).deletingLastPathComponent
        self.projectPath = projectPath
        sessionID = DraftStore.id(sourcePath: sourcePath, projectPath: projectPath)
        created = Date()
        request(instruction: nil)
    }

    /// Open a finished Live Version in the ordinary Draft workflow. No request is made; its next
    /// revision gathers the source material again, like any restored draft.
    func adopt(sourcePath: String, text: String, label: String) {
        reset()
        self.sourcePath = sourcePath
        materialLabel = label
        targetFolder = (sourcePath as NSString).deletingLastPathComponent
        brief = "Live Version"
        turns = [Turn(instruction: "Live Version", draft: text)]
        sessionID = DraftStore.id(sourcePath: sourcePath, projectPath: nil)
        created = Date()
        needsMaterial = true
    }

    /// Another document, revised as `instruction` asks; `material` supplies what a restored
    /// session lacks (until then it does not revise).
    func revise(_ instruction: String, material: String? = nil) {
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty, !isWorking, !turns.isEmpty else { return }
        if let material {
            self.material = material
            needsMaterial = false
        }
        guard !needsMaterial else { return }
        request(instruction: instruction)
    }

    /// Marks the material as loading (`pages` web pages); the token stays valid until `cancel()`,
    /// `begin` or another preparation, so a late fetch never starts a stale draft.
    func beginPreparing(pages: Int) -> Int {
        cancel()
        error = nil
        isPreparing = true
        preparingPages = pages
        return generation
    }

    /// Still waiting for the material of the preparation that returned `token`.
    func isPreparing(_ token: Int) -> Bool { isPreparing && generation == token }

    /// Stops the document in progress (or its preparation); what had arrived is dropped.
    func cancel() {
        let wasWorking = isWorking
        generation += 1
        task?.cancel()
        task = nil
        isWorking = false
        isPreparing = false
        isReadingNote = false
        preparingPages = 0
        streamingText = ""
        if wasWorking { onStopped?() }
    }

    // MARK: Polish

    /// Polish, step 1: a session on the note at `sourcePath` whose first request reads it (its
    /// `blocks` numbered, `linked` notes as context) on the thinking model and returns the read and
    /// 3–6 questions tied to blocks. `material` (the note and its linked notes, as a draft frames
    /// them) is kept for step 3. A reply that is not the JSON shape is retried once.
    func beginPolish(sourcePath: String, title: String, blocks: [MarginParagraph], linked: [DraftSource], material: String, label: String) {
        guard !isWorking else { return }
        reset()
        self.sourcePath = sourcePath
        self.material = material
        materialLabel = label
        targetFolder = (sourcePath as NSString).deletingLastPathComponent
        sessionID = DraftStore.polishID(sourcePath: sourcePath)
        isPolish = true
        created = Date()
        guard let send = structuredProvider() else {
            error = LibraryAIError.noKey.localizedDescription
            return
        }
        let system = PolishEngine.readingSystem(persona: persona())
        let input = PolishEngine.readingInput(title: title, blocks: blocks, linked: linked)
        let schema = PolishEngine.schema
        isReadingNote = true
        generation += 1
        let token = generation
        let started = ContinuousClock.now
        task = Task { [weak self] in
            do {
                var next: PolishSession
                do {
                    next = try PolishEngine.parse(try await send(system, input, schema), blocks: blocks)
                } catch let error as LibraryAIError where error.isUnusableReply {
                    guard let self, self.generation == token, !Task.isCancelled else { return }
                    Self.log.error("Polish reading unusable (\(error.code, privacy: .public)); retrying once.")
                    next = try PolishEngine.parse(try await send(system, input + LibraryAIEngine.correction, schema), blocks: blocks)
                }
                guard let self, self.generation == token, !Task.isCancelled else { return }
                self.polish = next
                self.isReadingNote = false
                let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
                Self.log.notice("Polish reading: \(next.questions.count, privacy: .public) questions, \(ms, privacy: .public) ms.")
                self.onPolishChanged?()
            } catch {
                guard let self, self.generation == token, !(error is CancellationError) else { return }
                self.isReadingNote = false
                let problem = error as? LibraryAIError
                self.error = problem.map { $0.isUnusableReply ? "Claude's reading could not be used. Try again." : $0.localizedDescription }
                    ?? "Claude could not be reached. Check your connection and try again."
                Self.log.error("Polish reading stopped: \(problem?.code ?? "connection", privacy: .public).")
            }
        }
    }

    /// The writer's answer to question `id` (kept as typed; trimmed when sent).
    func setAnswer(_ id: Int, _ answer: String) {
        guard let i = polish?.questions.firstIndex(where: { $0.id == id }), polish?.questions[i].answer != answer else { return }
        polish?.questions[i].answer = answer
        onPolishChanged?()
    }

    /// Skip (or bring back) question `id`: a skipped one is left out of the polish.
    func setSkipped(_ id: Int, _ skipped: Bool) {
        guard let i = polish?.questions.firstIndex(where: { $0.id == id }), polish?.questions[i].skipped != skipped else { return }
        polish?.questions[i].skipped = skipped
        onPolishChanged?()
    }

    /// Polish, step 3: the polished document from the note (`material`, read again by the caller),
    /// Claude's read and the answered questions; it streams in as a first draft, then revises as any.
    func writePolished(material: String) {
        guard polish != nil, turns.isEmpty, !isWorking, !isReadingNote else { return }
        self.material = material
        needsMaterial = false
        brief = PolishEngine.instruction
        request(instruction: nil)
    }

    /// Waits for the document in progress (tests).
    func finish() async { await task?.value }

    private func request(instruction: String?) {
        guard let stream = streamProvider() else {
            error = LibraryAIError.noKey.localizedDescription
            return
        }
        // A restored session has only its latest draft: Claude sees the brief, that draft and the new instruction.
        let drafts = turns.filter { !$0.draft.isEmpty }.map { ($0.instruction, $0.draft) }
        let opening = polish.map { PolishEngine.opening(material: material, session: $0) }
        let messages = DraftEngine.messages(brief: brief, material: material, drafts: drafts, instruction: instruction, opening: opening)
        let system = polish == nil ? DraftEngine.system(persona: persona()) : PolishEngine.system(persona: persona())
        error = nil
        streamingText = ""
        isPreparing = false
        preparingPages = 0
        isWorking = true
        generation += 1
        let token = generation
        let first = turns.isEmpty
        let started = ContinuousClock.now
        task = Task { [weak self] in
            // The pieces reach `streamingText` in batches (`StreamPacer`), the tail at the end.
            let pacer = StreamPacer { [weak self] batch in
                guard let self, self.generation == token else { return }
                self.streamingText += batch
            }
            do {
                for try await piece in stream(system, messages) {
                    guard let self, self.generation == token else { return }
                    pacer.add(piece)
                }
                pacer.flush()
                guard let self, self.generation == token, !Task.isCancelled else { return }
                let draft = self.streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !draft.isEmpty else { throw LibraryAIError.invalidResponse }
                self.turns.append(Turn(instruction: instruction ?? self.brief, draft: draft))
                self.streamingText = ""
                self.isWorking = false
                let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
                Self.log.notice("Draft \(self.turns.count, privacy: .public): \(draft.count, privacy: .public) characters, \(ms, privacy: .public) ms.")
                self.onDraft?(draft, first)
            } catch {
                guard let self, self.generation == token, !(error is CancellationError) else { return }
                self.streamingText = ""
                self.isWorking = false
                let problem = error as? LibraryAIError
                self.error = problem?.localizedDescription ?? "Claude could not be reached. Check your connection and try again."
                self.onStopped?()
                Self.log.error("Draft stopped: \(problem?.code ?? "connection", privacy: .public).")
            }
        }
    }
}
