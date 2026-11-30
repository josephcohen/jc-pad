import Foundation
import XCTest
@testable import SelfDriveKit

/// Answers requests from a queue of (body, status) and records what was sent.
private final class FakeHTTP: SelfDriveHTTP, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [(String, Int)]
    private var sentRequests: [URLRequest] = []
    private var uploadedFiles: [URL] = []

    init(_ replies: [(String, Int)]) { self.replies = replies }

    var sent: [URLRequest] { lock.withLock { sentRequests } }
    var uploads: [URL] { lock.withLock { uploadedFiles } }

    private func next(_ request: URLRequest) -> (Data, Int) {
        lock.withLock {
            sentRequests.append(request)
            let (body, status) = replies.isEmpty ? ("{}", 500) : replies.removeFirst()
            return (Data(body.utf8), status)
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) { next(request) }

    func upload(_ request: URLRequest, fromFile file: URL) async throws -> (Data, Int) {
        lock.withLock { uploadedFiles.append(file) }
        return next(request)
    }
}

/// A backend that remembers what the session asked of it.
private final class FakeBackend: SelfDriveBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storedItems: [FeedbackItem]
    private var storedCreated: [NewFeedback] = []
    private var storedStatuses: [(String, FeedbackStatusChange)] = []
    var failing: SelfDriveError?

    init(items: [FeedbackItem] = []) { storedItems = items }

    var created: [NewFeedback] { lock.withLock { storedCreated } }
    var statuses: [(String, FeedbackStatusChange)] { lock.withLock { storedStatuses } }

    func listFeedback() async throws -> [FeedbackItem] {
        if let failing { throw failing }
        return lock.withLock { storedItems }
    }

    func createFeedback(_ new: NewFeedback) async throws -> String {
        if let failing { throw failing }
        lock.withLock { storedCreated.append(new) }
        return UUID().uuidString.lowercased()
    }

    func setStatus(id: String, to status: FeedbackStatusChange, resolution: String?) async throws {
        if let failing { throw failing }
        lock.withLock { storedStatuses.append((id, status)) }
    }

    func uploadVideo(at file: URL) async throws -> String { "video.mp4" }
}

final class SelfDriveClientTests: XCTestCase {
    private let endpoint = SelfDriveEndpoint(base: URL(string: "https://ref.supabase.co/functions/v1/pos")!, appKey: "k")

    func testListDecodesItems() async throws {
        let http = FakeHTTP([(FeedbackDecodingTests.listJSON, 200)])
        let items = try await SelfDriveClient(endpoint: endpoint, http: http).listFeedback()
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(http.sent.first?.url?.path, "/functions/v1/pos/api/feedback")
    }

    func testCreateReturnsTheId() async throws {
        let http = FakeHTTP([(#"{"id":"0b9d6f0e-6c1a-4c55-9a52-2b1f3f6f0a11"}"#, 201)])
        let id = try await SelfDriveClient(endpoint: endpoint, http: http)
            .createFeedback(NewFeedback(text: "Hi", platform: "ios", appVersion: "1.0 (1)"))
        XCTAssertEqual(id, "0b9d6f0e-6c1a-4c55-9a52-2b1f3f6f0a11")
    }

    func testStatusCodesMapToErrors() async {
        let cases: [(Int, SelfDriveError)] = [(401, .unauthorized), (403, .unauthorized), (429, .rateLimited), (500, .status(500))]
        for (status, expected) in cases {
            let http = FakeHTTP([(#"{"error":"nope"}"#, status)])
            do {
                _ = try await SelfDriveClient(endpoint: endpoint, http: http).listFeedback()
                XCTFail("Expected \(expected)")
            } catch {
                XCTAssertEqual(error as? SelfDriveError, expected)
            }
        }
    }

    func testABadBodyIsABadResponse() async {
        let http = FakeHTTP([("not json", 200)])
        do {
            _ = try await SelfDriveClient(endpoint: endpoint, http: http).listFeedback()
            XCTFail("Expected a bad response")
        } catch {
            XCTAssertEqual(error as? SelfDriveError, .badResponse)
        }
    }

    func testUploadAsksForASignedURLThenPuts() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("selfdrive-test-\(UUID().uuidString).mp4")
        try Data([0, 1, 2, 3]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let media = #"{"path":"f00d.mp4","uploadUrl":"https://ref.supabase.co/storage/v1/object/upload/sign/feedback-media/f00d.mp4?token=t","token":"t"}"#
        let http = FakeHTTP([(media, 200), ("{}", 200)])
        let path = try await SelfDriveClient(endpoint: endpoint, http: http).uploadVideo(at: file)
        XCTAssertEqual(path, "f00d.mp4")
        XCTAssertEqual(http.sent.count, 2)
        XCTAssertEqual(http.sent[0].url?.path, "/functions/v1/pos/api/feedback/media")
        XCTAssertEqual(http.sent[0].httpMethod, "POST")
        XCTAssertEqual(http.sent[1].httpMethod, "PUT")
        XCTAssertEqual(http.sent[1].url?.query, "token=t")
        XCTAssertNil(http.sent[1].value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(http.uploads, [file])
    }

    func testAFailedPutIsAnError() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("selfdrive-test-\(UUID().uuidString).mp4")
        try Data([0]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let media = #"{"path":"f00d.mp4","uploadUrl":"https://ref.supabase.co/u?token=t"}"#
        let http = FakeHTTP([(media, 200), ("{}", 413)])
        do {
            _ = try await SelfDriveClient(endpoint: endpoint, http: http).uploadVideo(at: file)
            XCTFail("Expected a failure")
        } catch {
            XCTAssertEqual(error as? SelfDriveError, .status(413))
        }
    }
}

@MainActor
final class SelfDriveSessionTests: XCTestCase {
    private let question = FeedbackItem(id: "0b9d6f0e-6c1a-4c55-9a52-2b1f3f6f0a11", text: "Make it wider", status: "needs_input",
                                        resolution: "Which side?", createdAt: Date(timeIntervalSince1970: 1_793_000_000))

    private func makeSession(_ backend: FakeBackend?, builds: [ChangelogBuild] = []) -> SelfDriveSession {
        SelfDriveSession(projectSlug: "test", builds: builds, runningBuild: 5, platform: "ios", appVersion: "1.0 (5)",
                         backend: {
                             guard let backend else { throw SelfDriveError.notConfigured(.missingKey) }
                             return backend
                         })
    }

    func testLoadFillsTheSections() async {
        let backend = FakeBackend(items: [question])
        let session = makeSession(backend, builds: [ChangelogBuild(build: 6, date: "2026-12-02", items: ["Not yet"]),
                                                ChangelogBuild(build: 5, date: "2026-12-01", items: ["Now"])])
        await session.load()
        XCTAssertTrue(session.hasLoaded)
        XCTAssertNil(session.error)
        XCTAssertEqual(session.sections.needsAnswer.map(\.id), [question.id])
        // Build 6 is newer than the running build (5), so it is not shown.
        XCTAssertEqual(session.sections.done.map(\.id), ["build-5"])
        XCTAssertEqual(session.connection, .ready)
    }

    func testSendPostsTheDraftAndClearsIt() async {
        let backend = FakeBackend()
        let session = makeSession(backend)
        XCTAssertFalse(session.canSend)
        session.draft = "  Bigger buttons  "
        XCTAssertTrue(session.canSend)
        let sent = await session.send()
        XCTAssertTrue(sent)
        XCTAssertEqual(session.draft, "")
        XCTAssertEqual(backend.created, [NewFeedback(text: "Bigger buttons", platform: "ios", appVersion: "1.0 (5)")])
    }

    func testAFailedSendKeepsTheDraft() async {
        let backend = FakeBackend()
        backend.failing = .unauthorized
        let session = makeSession(backend)
        session.draft = "Bigger buttons"
        let sent = await session.send()
        XCTAssertFalse(sent)
        XCTAssertEqual(session.draft, "Bigger buttons")
        XCTAssertTrue(session.error?.contains("app key") ?? false)
    }

    func testAnswerRepliesToTheQuestion() async {
        let backend = FakeBackend(items: [question])
        let session = makeSession(backend)
        session.answers[question.id] = " The left one "
        let answered = await session.answer(question)
        XCTAssertTrue(answered)
        XCTAssertNil(session.answers[question.id])
        XCTAssertEqual(backend.created.first?.text, "The left one")
        XCTAssertEqual(backend.created.first?.replyTo, question.id)
    }

    func testAnEmptyAnswerSendsNothing() async {
        let backend = FakeBackend(items: [question])
        let session = makeSession(backend)
        session.answers[question.id] = "   "
        let answered = await session.answer(question)
        XCTAssertFalse(answered)
        XCTAssertTrue(backend.created.isEmpty)
    }

    func testSetStatus() async {
        let backend = FakeBackend(items: [question])
        let session = makeSession(backend)
        await session.setStatus(question, .wontDo)
        XCTAssertEqual(backend.statuses.map { $0.0 }, [question.id])
        XCTAssertEqual(backend.statuses.map { $0.1 }, [.wontDo])
    }

    func testWithoutAKeyItSaysWhereToAddIt() async {
        let session = makeSession(nil)
        session.refreshConnection()
        XCTAssertEqual(session.connection, .needsSetup(.missingKey))
        XCTAssertEqual(session.setupProblem, .missingKey)
        XCTAssertTrue(session.connectionSummary.contains("Personal OS"))
        session.draft = "Hello"
        let sent = await session.send()
        XCTAssertFalse(sent)
        XCTAssertEqual(session.error, SelfDriveSetupProblem.missingKey.message)
        XCTAssertTrue(session.error?.contains("Settings") ?? false)
    }

    func testOpeningPresentsTheSheets() {
        let session = makeSession(FakeBackend())
        session.openFeedback()
        XCTAssertTrue(session.showFeedback)
        session.openChangelog()
        XCTAssertTrue(session.showChangelog)
    }

    func testRecordingIsNeverStartedInTests() {
        let session = makeSession(FakeBackend())
        session.startRecording()
        XCTAssertFalse(session.isRecording)
    }
}
