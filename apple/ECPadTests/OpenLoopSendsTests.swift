import AppKit
import SwiftUI
import XCTest

/// Records every capture with its source link; holds each until released (or fails it).
private actor OpenLoopTransport: PersonalOSCaptureTransport {
    struct Sent: Equatable { let text: String; let url: String? }
    var sent: [Sent] = []
    var waiting: [CheckedContinuation<Bool, Never>] = []
    func capture(text: String, url: String?, token: String) async throws -> PersonalOSCaptureReply {
        sent.append(Sent(text: text, url: url))
        let ok = await withCheckedContinuation { waiting.append($0) }
        guard ok else { throw PersonalOSCaptureError.status(502) }
        return PersonalOSCaptureReply(ok: true, type: "todo")
    }
    func check(token: String) async throws {}
    func finish(_ ok: Bool = true) { if !waiting.isEmpty { waiting.removeFirst().resume(returning: ok) } }
    var count: Int { sent.count }
    var pending: Int { waiting.count }
}

/// Insights' Open loops → Personal OS smart capture (Mac, paired), with a mocked transport:
/// what is sent, Sent state remembered per library, no duplicates, errors shown in place.
@MainActor
final class OpenLoopSendsTests: XCTestCase {
    static let journal = """
    # Journal

    ## October 5, 2026

    Walked with Maya to the harbor. I will call the landlord about the lease.
    """
    static let loop = InsightItem(label: "Open loop", title: "Call the landlord",
                                  body: "You said you would call the landlord; it has not come up since.",
                                  quotes: [InsightQuote(chunkID: "c1", quote: "I will call the landlord about the lease.", day: "2026-10-05",
                                                        path: "Daily/journal.md", title: "Journal")])

    private func spin(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func eventually(_ predicate: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Synthetic capture did not finish")
    }

    func testCaptureTextQuotesWithWrittenDayNoteAndSource() {
        XCTAssertEqual(OpenLoopSends.captureText(Self.loop),
                       "Call the landlord\n“I will call the landlord about the lease.” (written \(WrittenDate.display("2026-10-05")) in Journal)")
        XCTAssertEqual(OpenLoopSends.sourceURL(Self.loop), "ecpad://note/Daily%2Fjournal.md")
        var long = Self.loop
        long.quotes = Array(repeating: InsightQuote(chunkID: "c", quote: String(repeating: "a", count: 700), day: "2026-10-05", path: "a.md", title: ""),
                            count: 30)
        XCTAssertEqual(OpenLoopSends.captureText(long).count, PersonalOSCaptureClient.maxCharacters)
        XCTAssertTrue(OpenLoopSends.captureText(long).contains("in Untitled)"))
    }

    func testSentIsRememberedByQuoteSoARewordedLoopStaysSent() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ec-open-loops-\(UUID().uuidString)/sent.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let sends = OpenLoopSends(url: url)
        XCTAssertFalse(sends.contains(Self.loop))
        try sends.markSent(Self.loop)
        var reworded = Self.loop
        reworded.title = "Ring the landlord"
        reworded.body = "Still open."
        XCTAssertTrue(OpenLoopSends(url: url).contains(reworded), "Kept on disk, matched by note + quote")
        var other = Self.loop
        other.quotes[0].quote = "Walked with Maya to the harbor."
        XCTAssertFalse(sends.contains(other))
        let stored = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(stored.contains("landlord"), "Only hashes are stored, never note text")
    }

    /// The model: hidden unpaired; paired, one send with the quote, date and source; Sent after;
    /// never sent twice; a failure shows under the loop and leaves it sendable.
    func testAppModelSendsAnOpenLoopOnceAndOnlyWhenPaired() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-open-loop-model-\(UUID().uuidString)")
        let library = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Daily"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try await seededModel(root: root, library: library)
        let transport = OpenLoopTransport()
        defer { model.libraryAI.cancel(); model.libraryAI.insights.cancel() }

        XCTAssertEqual(model.openLoops(in: "Daily/journal.md").map(\.title), ["Call the landlord"])
        XCTAssertEqual(model.openLoops(in: "other.md"), [])
        XCTAssertFalse(model.canSendOpenLoops, "Unpaired: no origin, no action")
        model.sendOpenLoop(Self.loop)
        let unpaired = await transport.count
        XCTAssertEqual(unpaired, 0)

        model.personalOSCapture.fallbackOrigin = { "https://personal.example" }
        captureClient = { _ in transport }
        XCTAssertTrue(model.canSendOpenLoops)
        let item = try XCTUnwrap(model.openLoops(in: "Daily/journal.md").first)
        model.sendOpenLoop(item)
        try await eventually { await transport.pending == 1 }
        XCTAssertTrue(model.openLoopSending(item))
        model.sendOpenLoop(item)
        await transport.finish()
        try await eventually { !model.personalOSCapture.isWorking }
        let sent = await transport.sent
        XCTAssertEqual(sent, [.init(text: OpenLoopSends.captureText(item), url: "ecpad://note/Daily%2Fjournal.md")], "Sent once")
        XCTAssertTrue(model.openLoopSent(item))
        XCTAssertFalse(model.openLoopSending(item))
        XCTAssertNil(model.openLoopError(item))
        XCTAssertEqual(model.journalStatus, "Sent to Personal OS as a todo")
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent("Daily/journal.md"), encoding: .utf8), Self.journal, "The note is unchanged")

        model.sendOpenLoop(item)
        try await Task.sleep(for: .milliseconds(30))
        let again = await transport.count
        XCTAssertEqual(again, 1, "A sent loop is never sent again")
        // Reopening the library keeps it Sent.
        await model.openLibrary(library, persist: false)
        XCTAssertTrue(model.openLoopSent(item))

        // A failure: shown under that loop, which stays sendable; ⌥⌘P clears it.
        var other = item
        other.quotes[0].quote = "Walked with Maya to the harbor."
        model.sendOpenLoop(other)
        try await eventually { await transport.pending == 1 }
        await transport.finish(false)
        try await eventually { !model.personalOSCapture.isWorking }
        XCTAssertFalse(model.openLoopSent(other))
        XCTAssertEqual(model.openLoopError(other), "Personal OS returned 502.")
        XCTAssertNil(model.openLoopError(item))
    }

    func testOpenLoopSnapshots() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-open-loop-snap-\(UUID().uuidString)")
        let library = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Daily"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try await seededModel(root: root, library: library)
        defer { model.libraryAI.cancel(); model.libraryAI.insights.cancel() }
        let transport = OpenLoopTransport()
        model.personalOSCapture.fallbackOrigin = { "https://personal.example" }
        captureClient = { _ in transport }
        model.selectedSheet = "Daily/journal.md"
        let item = try XCTUnwrap(model.openLoops(in: "Daily/journal.md").first)
        // Open loops live on the Insights page only (the note panel's AI tab went away 2026-10-15).
        for dark in [false, true] {
            _ = try EditorSnapshotTests.write(XCTUnwrap(render(InsightItemView(item: item).padding(24).background(Theme.standard.mainBg.color).environment(model), size: NSSize(width: 560, height: 220), dark: dark)),
                                              name: "open-loop-send-\(dark ? "dark" : "light")")
        }
        model.sendOpenLoop(item)
        try await eventually { await transport.pending == 1 }
        await transport.finish()
        try await eventually { !model.personalOSCapture.isWorking }
        for dark in [false, true] {
            _ = try EditorSnapshotTests.write(XCTUnwrap(render(InsightItemView(item: item).padding(24).background(Theme.standard.mainBg.color).environment(model), size: NSSize(width: 560, height: 220), dark: dark)),
                                              name: "open-loop-sent-\(dark ? "dark" : "light")")
        }
    }

    // MARK: Fixture

    /// The capture transport the seeded model's controller uses (swapped once paired).
    private var captureClient: (String) throws -> any PersonalOSCaptureTransport = { _ in throw PersonalOSCaptureError.origin }

    private func seededModel(root: URL, library: URL) async throws -> AppModel {
        try Data(Self.journal.utf8).write(to: library.appendingPathComponent("Daily/journal.md"))
        let support = root.appendingPathComponent("support")
        let stateURL = support.appendingPathComponent("index.json")
        let chunks = AICorpus.chunks(from: try LibraryStore(root: library).scan().sheets)
        var cache = AIIndexState()
        cache.summaries = Dictionary(uniqueKeysWithValues: chunks.map { ($0.id, AIChunkSummary(id: $0.id, summary: "Synthetic.", evidence: [])) })
        cache.fingerprint = LibraryAIEngine.fingerprint(chunks)
        try cache.save(stateURL)
        try Data(#"{"enabled":true}"#.utf8).write(to: support.appendingPathComponent("settings.json"))
        var insights = InsightsState()
        insights.updated = Date(timeIntervalSince1970: 1_791_216_000)
        insights.recent = [Self.loop]
        try insights.save(support.appendingPathComponent("insights.json"))

        let name = "ec-open-loops-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in stateURL }, defaults: defaults)
        let capture = PersonalOSCaptureController(client: { [unowned self] in try self.captureClient($0) }, readToken: { "synthetic-token" },
                                                  saveToken: { _ in true }, defaults: defaults)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("connections.json") },
                             libraryAI: ai, personalOSCapture: capture,
                             pinsURL: { _ in support.appendingPathComponent("pins.json") },
                             journalURL: { _ in support.appendingPathComponent("journal.json") },
                             openLoopsURL: { _ in support.appendingPathComponent("open-loops.json") })
        capture.fallbackOrigin = { "" } // unpaired until a test pairs it (not the Dating pairing of this Mac)
        await model.openLibrary(library, persist: false)
        for _ in 0..<50 where model.snapshot.sheets.isEmpty { spin(0.05) }
        for _ in 0..<100 where model.libraryAI.insights.state.recent.isEmpty { spin(0.05) }
        return model
    }

    private func render<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        window.contentView = host
        spin(0.4)
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        window.close()
        return data
    }
}
