import XCTest

/// Dictation into the project box and the Claude tab's field with a fake transcriber: words fill
/// the field as they come (after what was typed), stop keeps them and Return asks, a pause stops
/// it, Esc puts the field back.
@MainActor
final class DictationTests: XCTestCase {
    /// Hands each `say` to the field as heard so far; `stop` returns the final words.
    final class FakeDictation: DictationTranscribing {
        var onText: (@MainActor (String) -> Void)?
        var starts = 0
        var stops = 0
        var final: String?
        var heard = ""
        func start(onText: @escaping @MainActor (String) -> Void) async throws {
            starts += 1
            self.onText = onText
        }
        func say(_ words: String) {
            heard = heard.isEmpty ? words : heard + " " + words
            onText?(heard)
        }
        func stop() async -> String {
            stops += 1
            onText = nil
            return final ?? heard
        }
    }

    func testDictatingIntoTheControllerFieldsAndSilence() async throws {
        let fake = FakeDictation()
        let controller = DictationController(transcriber: fake, silence: .milliseconds(150))
        var fields: [DictationController.Target: String] = [.projectBox: "About pricing:", .claudeField: ""]
        controller.read = { fields[$0] ?? "" }
        controller.write = { fields[$0] = $1 }

        await controller.toggle(.projectBox)
        XCTAssertTrue(controller.isListening(.projectBox))
        fake.say("what does")
        XCTAssertEqual(fields[.projectBox], "About pricing: what does", "after what was typed, as it comes")
        fake.say("the buyer want")
        XCTAssertEqual(fields[.projectBox], "About pricing: what does the buyer want")
        fake.final = "what does the buyer want?"
        await controller.toggle(.projectBox)
        XCTAssertFalse(controller.isListening(.projectBox))
        XCTAssertEqual(fields[.projectBox], "About pricing: what does the buyer want?", "the final words stay")

        // A pause stops it.
        fake.final = nil
        fake.heard = ""
        await controller.toggle(.claudeField)
        fake.say("hello")
        await controller.finishWatching()
        XCTAssertNil(controller.target, "two seconds (here 150 ms) of silence stop")
        XCTAssertEqual(fields[.claudeField], "hello")

        // Esc puts the field back.
        fake.heard = ""
        await controller.toggle(.claudeField)
        fake.say("never mind")
        XCTAssertEqual(fields[.claudeField], "hello never mind")
        await controller.cancel()
        XCTAssertEqual(fields[.claudeField], "hello")
        XCTAssertEqual(fake.stops, 3)
        XCTAssertEqual(DictationController.joined("", "a"), "a")
    }

    func testDictationIntoTheProjectBoxThenReturnAsks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-dictation-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Deal"), withIntermediateDirectories: true)
        try Data("# Numbers\n\nRevenue 10m.".utf8).write(to: library.appendingPathComponent("Deal/numbers.md"))
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Deal/numbers.md", .notes)])
        let fake = FakeDictation()
        let model = AppModel(lock: AppLock(enabled: false), granola: GranolaController(clientProvider: { nil }, ledgerURL: support.appendingPathComponent("g.json")),
                             dictation: fake, connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        defer { model.libraryAI.cancel(); model.libraryAI.projectExchange.cancel() }
        let stream = DraftTests.FakeStream(["Revenue is 10m."])
        model.libraryAI.projectExchange.streamProvider = { stream.stream }
        await model.openLibrary(library, persist: false)
        for _ in 0..<300 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.openProject(ProjectPageTests.deal)

        await model.dictation.toggle(.projectBox)
        fake.say("what is the revenue")
        XCTAssertEqual(model.projectBoxText, "what is the revenue")
        XCTAssertTrue(model.projectBoxEscape(folder: ProjectPageTests.deal), "Esc while listening cancels")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.projectBoxText, "")
        fake.heard = ""
        await model.dictation.toggle(.projectBox)
        fake.say("what is the revenue")
        await model.dictation.toggle(.projectBox)
        let first = try XCTUnwrap(model.projectBoxSuggestions(ProjectPageTests.deal).first)
        XCTAssertEqual(first.action, .ask("what is the revenue"), "then it is typed text: Return asks")
        model.runProjectBox(first, folder: ProjectPageTests.deal)
        await model.projectAskTask?.value
        await model.libraryAI.projectExchange.finish()
        XCTAssertEqual(model.libraryAI.projectExchange.answer, "Revenue is 10m.")
        XCTAssertTrue(stream.systems.first?.contains("Revenue 10m.") == true)
    }
}
