import Foundation
import Observation

@MainActor
@Observable
final class DatingExportController {
    private(set) var state = DatingExportState()
    private(set) var status = "Not connected"
    private(set) var error: String?
    private(set) var working = false
    private(set) var sourceStatus: DatingSourceStatus?
    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var stateURL: URL?
    @ObservationIgnored private var snapshot = LibrarySnapshot.empty
    @ObservationIgnored private var excluded: Set<String> = []
    /// Notes kept from Claude's reading (`NoteProvenance`: Claude's notes, highlights notes): never
    /// exported, even as an automatic source, and never recorded as imports (the flag can be undone).
    @ObservationIgnored private var neverExported: Set<String> = []
    /// Always-included notes (the journal, therapy-connected notes), no toggle: computed by the app
    /// from the journal designation and Granola connections on every `update`.
    private(set) var automatic: Set<String> = []
    @ObservationIgnored private var unlocked = false
    @ObservationIgnored private var metadataReady = false
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let location: (URL) -> URL
    @ObservationIgnored private let client: (String) throws -> any DatingIntakeTransport
    @ObservationIgnored private let readToken: (String) -> String?
    @ObservationIgnored private let saveToken: (String, String) -> Bool
    @ObservationIgnored private let debounce: Duration
    /// One pass this long after the last acknowledged one even when nothing changed, so a reset
    /// on the Personal OS side is healed while the app is open.
    @ObservationIgnored private let heal: Duration
    /// What a pass reads (`PassKey`): the last pass acknowledged, and the pass scheduled or
    /// running. A snapshot that leaves it unchanged schedules nothing (2026-11-14: a pass, with a
    /// manifest POST and a status GET, ran 3 s after every save and every rescan).
    @ObservationIgnored private var acknowledgedKey: PassKey?
    @ObservationIgnored private var scheduledKey: PassKey?
    /// Counts for tests: passes started, and state.json writes.
    @ObservationIgnored private(set) var passes = 0
    @ObservationIgnored private(set) var persists = 0

    /// What decides a pass's upload and manifest: each selected note's path, date and
    /// availability, whether the scan was complete, the selected documents missing from it, and
    /// the connection.
    struct PassKey: Equatable {
        struct Source: Equatable { var path: String; var mtime: Date; var available: Bool }
        var sources: [Source]
        var complete: Bool
        var missing: [String]
        var origin: String
        var stateID: String?
    }

    init(location: @escaping (URL) -> URL = DatingExportState.location,
         client: @escaping (String) throws -> any DatingIntakeTransport = { try DatingIntakeClient(origin: $0) },
         readToken: @escaping (String) -> String? = { KeychainItem(service: "com.eddie.ecpad.dating-intake", account: $0).read() },
         saveToken: @escaping (String, String) -> Bool = { KeychainItem(service: "com.eddie.ecpad.dating-intake", account: $0).save($1) },
         debounce: Duration = .seconds(3), heal: Duration = .seconds(3600)) {
        self.location = location; self.client = client; self.readToken = readToken; self.saveToken = saveToken; self.debounce = debounce
        self.heal = heal
    }

    private func passKey() -> PassKey {
        let present = Set(snapshot.sheets.map(\.path))
        let sources = snapshot.sheets.filter { isSelected($0.path) }.sorted { $0.path < $1.path }
            .map { PassKey.Source(path: $0.path, mtime: $0.mtime, available: $0.contentAvailable) }
        let missing = state.documents.filter { path, document in !document.withdrawn && isSelected(path) && !present.contains(path) }
            .keys.sorted()
        return PassKey(sources: sources, complete: snapshot.unreadableCount == 0 && snapshot.pendingDownloads == 0,
                       missing: missing, origin: state.origin, stateID: state.stateID)
    }

    var connected: Bool { state.stateID != nil }
    var selectedCount: Int { snapshot.sheets.filter { isSelected($0.path) }.count }
    /// The effective selection: the writer's notes and folders plus the automatic sources, minus exclusions.
    func isSelected(_ path: String) -> Bool {
        DatingExportState.eligible(path) && !excluded.contains(path) && !neverExported.contains(path)
            && (state.selected(path) || automatic.contains(path))
    }
    /// The automatic sources that exist in the library, in path order.
    var automaticSheets: [SheetMeta] { snapshot.sheets.filter { automatic.contains($0.path) && isSelected($0.path) }.sorted { $0.path < $1.path } }
    private func tokenAccount(origin: String) -> String { state.libraryID + ":" + GranolaLedger.hash(origin) }

    func update(snapshot: LibrarySnapshot, library: URL?, unlocked: Bool, excluded: Set<String>, automatic: Set<String> = [],
                neverExported: Set<String> = []) {
        let library = library?.standardizedFileURL
        let moved = library != root
        if moved || !unlocked { cancel() }
        if moved {
            acknowledgedKey = nil
            root = library; stateURL = library.map(location); state = DatingExportState()
            sourceStatus = nil; error = nil; metadataReady = false
            if let stateURL {
                do { state = try DatingExportState.load(stateURL); metadataReady = true }
                catch { self.error = DatingIntakeError.storage.localizedDescription }
            }
        }
        let automatic = Set(automatic.filter(DatingExportState.eligible))
        if automatic != self.automatic { self.automatic = automatic }
        // An automatic source is never excluded, even if an earlier move recorded it as an import.
        self.snapshot = snapshot; self.unlocked = unlocked; self.excluded = excluded.union(state.excludedPaths).subtracting(self.automatic)
        self.neverExported = neverExported
        if !unlocked { status = "Waiting for EC Pad to unlock" }
        else if !connected { status = "Not connected" }
        else if state.paused { status = "Paused on this Mac" }
        guard unlocked else { return }
        // Nothing a pass reads changed: the pass waiting or running carries on, and with none,
        // the last acknowledged one stands (the hourly pass still heals a reset).
        let key = passKey()
        if work != nil, key == scheduledKey { return }
        if work == nil, key == acknowledgedKey { return }
        cancel()
        schedule(after: debounce, key: key)
    }

    func setSelected(_ path: String, folder: Bool, selected: Bool) {
        guard unlocked, metadataReady, DatingExportState.eligible(path) else { return }
        cancel()
        if folder {
            if selected { state.folders.insert(path) } else { state.folders.remove(path) }
        } else {
            if selected { state.notes.insert(path) } else { state.notes.remove(path) }
        }
        if persist() { schedule(after: debounce) }
    }
    func remap(from: String, to: String, descendants: Bool) {
        guard metadataReady else { return }
        cancel()
        // Automatic sources follow the move (the app recomputes them); they are not imports.
        let imports = excluded.union(snapshot.sheets.filter { $0.path.hasPrefix("Granola/") }.map(\.path)).subtracting(automatic)
        state.excludedPaths.formUnion(imports.filter { $0 == from || (descendants && $0.hasPrefix(from + "/")) })
        state.remap(from: from, to: to, descendants: descendants)
        // Avoid creating metadata merely by editing notes before setup.
        if connected || !state.notes.isEmpty || !state.folders.isEmpty || !state.documents.isEmpty || !state.excludedPaths.isEmpty { _ = persist() }
    }
    func migrateJournal(path: String, days: [String: String]) {
        guard metadataReady else { return }
        cancel()
        state.migrateJournal(path: path, days: days)
        _ = persist()
    }
    func duplicated(from: String, to: String) {
        // A copy of an automatic source is an ordinary note, kept out like a copy of an import.
        guard metadataReady, excluded.contains(from) || automatic.contains(from) || state.excludedPaths.contains(from) || from.hasPrefix("Granola/") else { return }
        cancel()
        state.excludedPaths.insert(to)
        _ = persist()
    }
    func setPaused(_ paused: Bool) {
        guard unlocked, metadataReady else { return }
        cancel(); state.paused = paused
        if persist() {
            status = paused ? "Paused on this Mac" : "Waiting to sync"
            if !paused { schedule(after: .zero) }
        }
    }
    func disconnect() {
        guard unlocked, metadataReady else { return }
        cancel()
        guard saveToken(tokenAccount(origin: state.origin), "") else { fail(DatingIntakeError.storage); return }
        state.stateID = nil; state.paused = true; sourceStatus = nil
        if persist() { status = "Disconnected on this Mac" }
    }

    func pair(origin: String, code: String) {
        guard unlocked, metadataReady, root != nil else { return }
        cancel()
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.range(of: "^[a-fA-F0-9]{32}$", options: .regularExpression) != nil else {
            error = "Paste the one-time pairing code from Personal OS Imports and sync."; return
        }
        let transport: any DatingIntakeTransport
        let normalizedOrigin: String
        do {
            normalizedOrigin = try DatingIntakeClient.validatedOrigin(origin).absoluteString
            transport = try client(normalizedOrigin)
        } catch { fail(error); return }
        guard persist() else { return }
        let captured = epoch, scope = state.libraryID
        working = true; error = nil; status = "Pairing…"
        work = Task { [weak self] in
            do {
                let reply = try await transport.pair(code: code, scope: scope)
                guard let self, self.current(captured) else { return }
                guard !reply.token.isEmpty, reply.token.utf8.count <= 4096, !reply.token.contains(where: \.isNewline), !reply.stateId.isEmpty else { throw DatingIntakeError.response }
                let oldAccount = self.tokenAccount(origin: self.state.origin)
                let newAccount = self.tokenAccount(origin: normalizedOrigin)
                guard self.saveToken(newAccount, reply.token) else { throw DatingIntakeError.storage }
                self.state.origin = normalizedOrigin
                self.state.stateID = reply.stateId; self.state.paused = false
                for path in self.state.documents.keys {
                    self.state.documents[path]?.acknowledgedSegments = []
                    self.state.documents[path]?.acknowledgedRevision = nil
                }
                guard self.persist() else { return }
                if oldAccount != newAccount { _ = self.saveToken(oldAccount, "") }
                self.working = false; self.status = "Connected"
                self.schedule(after: .zero)
            } catch {
                guard let self, self.current(captured) else { return }
                self.fail(error)
            }
        }
    }

    func syncNow() { cancel(); schedule(after: .zero) }
    func cancel() { epoch += 1; work?.cancel(); work = nil; working = false }
    private func current(_ captured: Int) -> Bool { epoch == captured && unlocked && !Task.isCancelled }
    private func persist() -> Bool {
        guard let stateURL, metadataReady else { return false }
        persists += 1
        do { try state.save(stateURL); return true }
        catch { metadataReady = false; fail(DatingIntakeError.storage); return false }
    }
    private func fail(_ error: Error) {
        working = false; status = "Needs attention"
        self.error = (error as? DatingIntakeError)?.localizedDescription ?? DatingIntakeError.transport.localizedDescription
    }

    /// A pass `delay` from now. `key`: what it is for (a snapshot with the same key leaves it be);
    /// nil for a pass asked for (Sync Now, a selection, pairing, resuming).
    private func schedule(after delay: Duration, key: PassKey? = nil) {
        #if os(macOS)
        scheduledKey = key
        guard connected, !state.paused, unlocked, metadataReady, let root else { return }
        let captured = epoch
        work = Task { [weak self] in
            var started: PassKey?
            do {
                try await Task.sleep(for: delay)
                guard let self, self.current(captured) else { return }
                guard let token = self.readToken(self.tokenAccount(origin: self.state.origin)) else { throw DatingIntakeError.authentication }
                let key = self.passKey()
                started = key
                self.scheduledKey = key
                self.passes += 1
                self.working = true; self.error = nil; self.status = "Checking selected journals…"
                let transport = try self.client(self.state.origin)
                try await self.export(root: root, transport: transport, token: token, captured: captured)
                guard self.current(captured) else { return }
                self.working = false
                self.acknowledgedKey = key
                self.work = nil
                // The hourly pass, whatever changes: a Personal OS reset is healed while the app is open.
                self.schedule(after: self.heal, key: key)
            } catch is CancellationError { }
            catch {
                guard let self, self.current(captured) else { return }
                self.work = nil
                self.fail(error)
                // No busy loop and no credential retries. Transient failures retry while unlocked.
                if case DatingIntakeError.transport = error { self.schedule(after: .seconds(60), key: started) }
            }
        }
        #else
        if connected { status = "Waiting for the Mac. iPhone changes join after files sync to it." }
        #endif
    }

    private func export(root: URL, transport: any DatingIntakeTransport, token: String, captured: Int) async throws {
        let selected = snapshot.sheets.filter { isSelected($0.path) }.sorted { $0.path < $1.path }
        guard selected.count <= 10_000 else { throw DatingIntakeError.size }
        var completeScan = snapshot.unreadableCount == 0 && snapshot.pendingDownloads == 0
        let present = Set(snapshot.sheets.map(\.path))
        if state.documents.contains(where: { path, document in
            !document.withdrawn && isSelected(path) && !present.contains(path)
        }) { completeScan = false }
        var documents: [DatingManifest.Document] = []
        // Unknown missing paths (including external renames), unavailable files and scope removal
        // preserve prior evidence. Only a known in-app move to Trash permits withdrawal.
        var unavailable = Set(state.documents.values.filter { !$0.withdrawn }.map(\.id))
        for sheet in selected {
            guard current(captured) else { throw CancellationError() }
            guard sheet.contentAvailable else { completeScan = false; continue }
            let read = await Task.detached(priority: .utility) { Result { try LibraryStore(root: root).readDatingSource(sheet.path) } }.value
            guard current(captured) else { throw CancellationError() }
            guard case .success(let source) = read else { completeScan = false; continue }
            // Full transcripts in excerpts folds and Claude's session analysis never leave this Mac
            // (`AIMaterial`): Personal OS reads the owner's summaries and excerpts, and adding
            // either changes no revision.
            let text = AIMaterial.text(source)
            let segments = try DatingEnvelope.segments(text)
            let before = state.documents[sheet.path]
            var document = try state.prepare(path: sheet.path, text: text)
            // An unchanged note changes nothing to save (the pass saves once, with its manifest).
            if state.documents[sheet.path] != before { guard persist() else { throw DatingIntakeError.storage } }
            let title = DatingEnvelope.boundedTitle(MarkdownText.titleFor(text, filename: (sheet.path as NSString).lastPathComponent))
            for (index, segment) in segments.enumerated() where !document.acknowledgedSegments.contains(index) {
                let record = DatingEnvelope(externalId: document.id, documentVersion: document.version,
                    revision: document.revision, segmentIndex: index, segmentCount: segments.count,
                    text: segment, title: title)
                let reply = try await transport.record(record, token: token)
                guard current(captured) else { throw CancellationError() }
                guard reply.matches(record) else { throw DatingIntakeError.response }
                document.acknowledgedSegments.insert(index)
                if document.acknowledgedSegments.count == segments.count {
                    guard reply.complete else {
                        document.acknowledgedSegments = []; document.acknowledgedRevision = nil
                        state.documents[sheet.path] = document
                        guard persist() else { throw DatingIntakeError.storage }
                        throw DatingIntakeError.conflict
                    }
                    document.acknowledgedRevision = document.revision
                }
                state.documents[sheet.path] = document
                guard persist() else { throw DatingIntakeError.storage }
            }
            guard document.acknowledgedRevision == document.revision else { throw DatingIntakeError.response }
            documents.append(.init(externalId: document.id, documentVersion: document.version, revision: document.revision))
            unavailable.remove(document.id)
        }
        guard current(captured) else { throw CancellationError() }
        guard documents.count + unavailable.count <= 10_000, state.generation < Int(Int32.max) else { throw DatingIntakeError.size }
        state.generation += 1
        let manifest = DatingManifest(generation: state.generation, complete: completeScan,
            documents: documents, unavailableIds: unavailable.sorted())
        state.pendingManifest = manifest
        guard persist() else { throw DatingIntakeError.storage }
        let reply: DatingManifestReply
        do { reply = try await transport.manifest(manifest, token: token) }
        catch DatingIntakeError.conflict {
            guard current(captured) else { throw CancellationError() }
            // Expired server retry payloads can be reconstructed with the same revision/version.
            for path in state.documents.keys {
                state.documents[path]?.acknowledgedSegments = []
                state.documents[path]?.acknowledgedRevision = nil
            }
            guard persist() else { throw DatingIntakeError.storage }
            throw DatingIntakeError.conflict
        }
        guard current(captured) else { throw CancellationError() }
        guard reply.accepted, reply.generation == manifest.generation, reply.complete == manifest.complete else { throw DatingIntakeError.response }
        if reply.complete { state.acknowledgedGeneration = reply.generation }
        state.pendingManifest = nil
        guard persist() else { throw DatingIntakeError.storage }
        let health = try await transport.status(token: token)
        guard current(captured) else { throw CancellationError() }
        sourceStatus = health
        if !health.enabled { status = "Paused in Personal OS" }
        else if health.error != nil { status = "Needs attention in Personal OS" }
        else if !completeScan || !unavailable.isEmpty { status = "Uploaded available journals; prior evidence preserved for unavailable or deselected notes" }
        else if health.backlog > 0 { status = "Uploaded; \(health.backlog) passages waiting for review processing" }
        else { status = "Selected journals uploaded. Personal OS: \(health.status)" }
    }
}
