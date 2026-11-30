import AppKit
import XCTest

/// Holds every capture until the test releases it, newest or oldest first.
private actor CaptureTransportFixture: PersonalOSCaptureTransport {
    var waiting: [(text: String, resume: CheckedContinuation<Void, Never>)] = []
    var replyType: [String: String] = [:]
    func setType(_ type: String, for text: String) { replyType[text] = type }
    func capture(text: String, url: String?, token: String) async throws -> PersonalOSCaptureReply {
        await withCheckedContinuation { waiting.append((text, $0)) }
        return PersonalOSCaptureReply(ok: true, type: replyType[text] ?? "todo")
    }
    func check(token: String) async throws {}
    func release(_ text: String) {
        guard let index = waiting.firstIndex(where: { $0.text == text }) else { return }
        waiting.remove(at: index).resume.resume()
    }
    var count: Int { waiting.count }
}

@MainActor
final class PersonalOSCaptureTests: XCTestCase {
    private func client() throws -> PersonalOSCaptureClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        return try PersonalOSCaptureClient(origin: "https://personal.example", configuration: config)
    }

    private static func body(of request: URLRequest) -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private func defaults() -> UserDefaults {
        let name = "ecpad-capture-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func eventually(_ predicate: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Synthetic capture did not finish")
    }

    func testCaptureRequestShapeAndReply() async throws {
        MockGranolaProtocol.reset { _ in .init(json: #"{"ok":true,"type":"person","id":"synthetic"}"#) }
        let reply = try await client().capture(text: "Met Synthetic Person at the cafe", url: nil, token: "synthetic-token")
        XCTAssertEqual(reply.type, "person")
        let request = try XCTUnwrap(MockGranolaProtocol.requests.first)
        XCTAssertEqual(MockGranolaProtocol.requests.count, 1)
        XCTAssertEqual(request.url?.absoluteString, "https://personal.example/api/capture/smart/auto")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = Self.body(of: request)
        XCTAssertEqual(body["text"] as? String, "Met Synthetic Person at the cafe")
        XCTAssertNil(body["url"], "no url key when the note has no URL")

        MockGranolaProtocol.reset { _ in .init(json: #"{"ok":true,"type":"todo"}"#) }
        _ = try await client().capture(text: "Synthetic", url: "https://context.example", token: "t")
        XCTAssertEqual(Self.body(of: try XCTUnwrap(MockGranolaProtocol.requests.first))["url"] as? String, "https://context.example")
    }

    func testCheckUsesNoWriteEndpoint() async throws {
        MockGranolaProtocol.reset { _ in .init(json: #"{"configured":true}"#) }
        try await client().check(token: "synthetic-token")
        let request = try XCTUnwrap(MockGranolaProtocol.requests.first)
        XCTAssertEqual(request.url?.path, "/api/capture/call-sheet")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-token")
    }

    func testErrorsMapToShortMessages() async throws {
        let cases: [(Int, String, PersonalOSCaptureError)] = [
            (401, #"{"error":"unauthorized"}"#, .token),
            (502, #"{"error":"parse failed"}"#, .status(502)),
            (200, #"{"ok":false}"#, .response),
        ]
        for (status, json, expected) in cases {
            MockGranolaProtocol.reset { _ in .init(status: status, json: json) }
            do {
                _ = try await client().capture(text: "Synthetic", url: nil, token: "bad")
                XCTFail("expected \(expected)")
            } catch { XCTAssertEqual(error as? PersonalOSCaptureError, expected) }
        }
        XCTAssertEqual(PersonalOSCaptureError.token.localizedDescription, "Personal OS rejected the capture token.")
        XCTAssertEqual(PersonalOSCaptureError.status(502).localizedDescription, "Personal OS returned 502.")
        XCTAssertThrowsError(try PersonalOSCaptureClient(origin: "http://personal.example"))
        XCTAssertThrowsError(try PersonalOSCaptureClient(origin: "https://personal.example/path?key=1"))
    }

    /// The backend lives under a path (`https://<ref>.supabase.co/functions/v1/pos`): accepted,
    /// trailing slashes dropped, and every endpoint lands under it.
    func testOriginWithAPathIsAcceptedAndEndpointsLandUnderIt() async throws {
        let base = "https://abcdefgh.supabase.co/functions/v1/pos"
        XCTAssertEqual(try PersonalOSOrigin.validated(base).absoluteString, base)
        XCTAssertEqual(try PersonalOSOrigin.validated(" \(base)/ ").absoluteString, base, "a trailing slash is dropped")
        XCTAssertEqual(try PersonalOSOrigin.validated(base + "//").absoluteString, base)
        XCTAssertEqual(try PersonalOSOrigin.validated("https://personal.example/").absoluteString, "https://personal.example")
        XCTAssertEqual(try PersonalOSOrigin.validated("https://personal.example:8443").absoluteString, "https://personal.example:8443")
        XCTAssertEqual(try PersonalOSOrigin.validated(base).appendingPathComponent("api/reader").absoluteString,
                       "https://abcdefgh.supabase.co/functions/v1/pos/api/reader")
        XCTAssertEqual(try PersonalOSOrigin.validated(base + "/").appendingPathComponent("api/reader").absoluteString,
                       "https://abcdefgh.supabase.co/functions/v1/pos/api/reader")
        for bad in ["http://abcdefgh.supabase.co/functions/v1/pos", "https://user:secret@abcdefgh.supabase.co/functions/v1/pos",
                    "https://user@abcdefgh.supabase.co/pos", base + "?key=1", base + "#top", "https:///functions/v1/pos",
                    "abcdefgh.supabase.co/functions/v1/pos", "https://abcdefgh.supabase.co/functions//pos",
                    "https://abcdefgh.supabase.co/functions/../pos", "https://abcdefgh.supabase.co/./pos", ""] {
            XCTAssertThrowsError(try PersonalOSOrigin.validated(bad), bad) { XCTAssertEqual($0 as? PersonalOSCaptureError, .origin, bad) }
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGranolaProtocol.self]
        MockGranolaProtocol.reset { _ in .init(json: #"{"ok":true,"type":"capture","id":"synthetic"}"#) }
        let client = try PersonalOSCaptureClient(origin: base + "/", configuration: config)
        _ = try await client.capture(text: "Synthetic", url: nil, token: "synthetic-token")
        try await client.check(token: "synthetic-token")
        XCTAssertEqual(MockGranolaProtocol.requests.map { $0.url?.absoluteString ?? "" },
                       [base + "/api/capture/smart/auto", base + "/api/capture/call-sheet"])
    }

    /// The build's default origin (Info.plist `JCPadAPIBase`): used when valid, never the placeholder.
    func testBundledDefaultOrigin() {
        XCTAssertEqual(PersonalOSOrigin.bundled(["JCPadAPIBase": "https://abcdefgh.supabase.co/functions/v1/pos/"]),
                       "https://abcdefgh.supabase.co/functions/v1/pos")
        XCTAssertEqual(PersonalOSOrigin.bundled(["JCPadAPIBase": "https://REPLACE_WITH_REF.supabase.co/functions/v1/pos"]), "",
                       "the xcconfig placeholder is no origin")
        XCTAssertEqual(PersonalOSOrigin.bundled(["JCPadAPIBase": "http://abcdefgh.supabase.co/functions/v1/pos"]), "")
        XCTAssertEqual(PersonalOSOrigin.bundled(["JCPadAPIBase": ""]), "")
        XCTAssertEqual(PersonalOSOrigin.bundled([:]), "")
        XCTAssertEqual(PersonalOSOrigin.bundled(nil), "")
    }

    func testRedirectIsRefused() async throws {
        MockGranolaProtocol.reset { _ in .init(status: 307, json: "{}", headers: ["Location": "https://evil.example/collect"]) }
        do {
            _ = try await client().capture(text: "Synthetic", url: nil, token: "synthetic-token")
            XCTFail("redirect must not succeed")
        } catch { XCTAssertEqual(error as? PersonalOSCaptureError, .status(307)) }
        XCTAssertEqual(MockGranolaProtocol.requests.count, 1)
        XCTAssertEqual(MockGranolaProtocol.requests.first?.url?.host, "personal.example")
        // The session delegate itself refuses every redirect.
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let from = URL(string: "https://personal.example/api/capture/smart/auto")!
        var called = false
        DatingNoRedirects().urlSession(session, task: session.dataTask(with: from),
            willPerformHTTPRedirection: HTTPURLResponse(url: from, statusCode: 307, httpVersion: nil, headerFields: nil)!,
            newRequest: URLRequest(url: URL(string: "https://evil.example")!)) { request in
                called = true; XCTAssertNil(request)
            }
        XCTAssertTrue(called)
    }

    func testControllerReportsTypeAndIgnoresStaleReply() async throws {
        let transport = CaptureTransportFixture()
        await transport.setType("interaction", for: "first")
        let controller = PersonalOSCaptureController(client: { _ in transport }, readToken: { "synthetic-token" },
                                                     saveToken: { _ in true }, defaults: defaults())
        controller.fallbackOrigin = { "https://personal.example" }
        controller.send(text: "first", url: nil)
        try await eventually { await transport.count == 1 }
        controller.send(text: "second", url: nil)
        try await eventually { await transport.count == 2 }
        await transport.release("second")
        try await eventually { !controller.isWorking }
        XCTAssertEqual(controller.status, "Sent to Personal OS as a todo")
        await transport.release("first")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(controller.status, "Sent to Personal OS as a todo", "a stale reply never overwrites a newer send")

        controller.send(text: "first", url: nil)
        try await eventually { await transport.count == 1 }
        await transport.release("first")
        try await eventually { !controller.isWorking }
        XCTAssertEqual(controller.status, "Sent to Personal OS as an interaction")
    }

    func testControllerNeedsTokenAndCancelsOnLock() async throws {
        let transport = CaptureTransportFixture()
        var token: String?
        let controller = PersonalOSCaptureController(client: { _ in transport }, readToken: { token },
                                                     saveToken: { _ in true }, defaults: defaults())
        controller.fallbackOrigin = { "https://personal.example" }
        controller.send(text: "Synthetic", url: nil)
        XCTAssertEqual(controller.status, "Save a capture token in Settings first.")
        let pending = await transport.count
        XCTAssertEqual(pending, 0)
        token = "synthetic-token"
        controller.send(text: "Synthetic", url: nil)
        try await eventually { await transport.count == 1 }
        controller.cancel(clearStatus: true)
        await transport.release("Synthetic")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(controller.status)
        XCTAssertFalse(controller.isWorking)
    }

    func testOriginPrefersSavedThenTheBuildDefault() {
        let controller = PersonalOSCaptureController(client: { _ in CaptureTransportFixture() }, readToken: { nil },
                                                     saveToken: { _ in true }, defaults: defaults())
        controller.fallbackOrigin = { "https://default.example/functions/v1/pos" }
        XCTAssertEqual(controller.origin, "https://default.example/functions/v1/pos")
        XCTAssertNil(controller.setOrigin("http://insecure.example"))
        XCTAssertEqual(controller.origin, "https://default.example/functions/v1/pos")
        XCTAssertEqual(controller.setOrigin(" https://capture.example "), "https://capture.example")
        XCTAssertEqual(controller.origin, "https://capture.example")
        XCTAssertEqual(controller.setOrigin("https://abcdefgh.supabase.co/functions/v1/pos/"), "https://abcdefgh.supabase.co/functions/v1/pos")
        XCTAssertEqual(controller.origin, "https://abcdefgh.supabase.co/functions/v1/pos")
        XCTAssertEqual(PersonalOSCaptureController(client: { _ in CaptureTransportFixture() }, readToken: { nil },
                                                   saveToken: { _ in true }, defaults: defaults()).origin, PersonalOSOrigin.bundled(),
                       "nothing saved: the build's default, never a Dating pairing")
    }

    func testPicksSelectionOrCaretParagraph() {
        let text = "# Title\n\n  Call the synthetic dentist tomorrow  \nSecond line\n\nLast"
        let ns = text as NSString
        let selected = ns.range(of: "synthetic dentist")
        XCTAssertEqual(PersonalOSCaptureController.pickText(text, selection: selected), "synthetic dentist")
        let caret = NSRange(location: ns.range(of: "dentist").location, length: 0)
        XCTAssertEqual(PersonalOSCaptureController.pickText(text, selection: caret), "Call the synthetic dentist tomorrow")
        XCTAssertEqual(PersonalOSCaptureController.pickText(text, selection: NSRange(location: ns.length, length: 0)), "Last")
        XCTAssertEqual(PersonalOSCaptureController.pickText(text, selection: NSRange(location: 8, length: 0)), "")
        XCTAssertEqual(PersonalOSCaptureController.pickText("", selection: NSRange(location: 0, length: 0)), "")
    }

    func testAppModelSendsCaretParagraphAndRefusesLongTextWithoutChangingTheNote() async throws {
        let transport = CaptureTransportFixture()
        let capture = PersonalOSCaptureController(client: { _ in transport }, readToken: { "synthetic-token" },
                                                  saveToken: { _ in true }, defaults: defaults())
        capture.fallbackOrigin = { "https://personal.example" }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-capture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let note = "# Synthetic\n\nBuy synthetic milk\n\nOther paragraph\n"
        let long = String(repeating: "a", count: PersonalOSCaptureClient.maxCharacters + 1)
        try Data(note.utf8).write(to: root.appendingPathComponent("note.md"))
        try Data(long.utf8).write(to: root.appendingPathComponent("long.md"))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/connections.json") },
                             personalOSCapture: capture, pinsURL: { $0.appendingPathComponent("support/pins.json") })
        await model.openLibrary(root, persist: false)
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        defer { window.close() }

        model.selectedSheet = "note.md"
        model.editor.selection = NSRange(location: (note as NSString).range(of: "milk").location, length: 0)
        model.sendSelectionToPersonalOS()
        try await eventually { await transport.waiting.first?.text == "Buy synthetic milk" }
        await transport.release("Buy synthetic milk")
        try await eventually { !capture.isWorking }
        XCTAssertEqual(capture.status, "Sent to Personal OS as a todo")
        XCTAssertEqual(model.editor.text, note)

        // A send in flight disables ⌥⌘P and the button; a second press sends nothing more.
        // Its status shows in the footer too, and saving a token does not claim the send stopped.
        model.editor.selection = NSRange(location: (note as NSString).range(of: "Other").location, length: 0)
        XCTAssertTrue(model.canSendToPersonalOS)
        model.sendSelectionToPersonalOS()
        try await eventually { await transport.count == 1 }
        XCTAssertFalse(model.canSendToPersonalOS)
        XCTAssertEqual(model.journalStatus, "Sending to Personal OS…")
        model.sendSelectionToPersonalOS()
        try await Task.sleep(for: .milliseconds(30))
        let inFlight = await transport.count
        XCTAssertEqual(inFlight, 1)
        capture.saveToken("synthetic-new-token")
        XCTAssertEqual(capture.status, "Token saved; the send in progress will finish.")
        XCTAssertTrue(capture.isWorking)
        await transport.release("Other paragraph")
        try await eventually { !capture.isWorking }
        XCTAssertEqual(capture.status, "Sent to Personal OS as a todo")
        XCTAssertEqual(model.journalStatus, "Sent to Personal OS as a todo")
        XCTAssertTrue(model.canSendToPersonalOS)

        model.selectedSheet = "long.md"
        XCTAssertEqual(model.editor.text, long)
        model.sendSelectionToPersonalOS()
        XCTAssertEqual(capture.status, PersonalOSCaptureError.tooLong.localizedDescription)
        XCTAssertEqual(model.journalStatus, PersonalOSCaptureError.tooLong.localizedDescription)
        let pending = await transport.count
        XCTAssertEqual(pending, 0)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("long.md"), encoding: .utf8), long)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("note.md"), encoding: .utf8), note)
    }
}
