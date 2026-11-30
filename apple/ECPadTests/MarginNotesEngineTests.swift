import XCTest

/// Margin notes' request and reply (`MarginNotesEngine`, `MarginNotesState`): pure.
@MainActor
final class MarginNotesEngineTests: XCTestCase {
    typealias Fixture = MarginParagraphsTests

    private var paragraphs: [MarginParagraph] { MarginParagraphs.split(Fixture.note, path: Fixture.path) }

    func testFingerprintFollowsParagraphsModelAndPersona() {
        let ids = paragraphs.map(\.id)
        let base = MarginNotesState.fingerprint(paragraphIDs: ids, model: "m", personaHash: "p")
        XCTAssertEqual(base, MarginNotesState.fingerprint(paragraphIDs: ids.reversed(), model: "m", personaHash: "p"), "Order-free")
        XCTAssertNotEqual(base, MarginNotesState.fingerprint(paragraphIDs: Array(ids.dropLast()), model: "m", personaHash: "p"))
        XCTAssertNotEqual(base, MarginNotesState.fingerprint(paragraphIDs: ids, model: "other", personaHash: "p"))
        XCTAssertNotEqual(base, MarginNotesState.fingerprint(paragraphIDs: ids, model: "m", personaHash: "q"))
        XCTAssertNotEqual(AIPersona.default.hash, AIPersona(text: "Another reader.").hash)
    }

    func testStateRoundTripsAndRefusesAnotherNote() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ec-margin-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = MarginNotesState.url(for: Fixture.path, in: dir)
        XCTAssertEqual(url.lastPathComponent, GranolaLedger.hash(Fixture.path) + ".json")
        let state = MarginNotesState(path: Fixture.path, fingerprint: "f", comments: [
            MarginComment(paragraphID: "a", kind: .question, text: "Why the harbor?", quote: nil)
        ], updated: Date(timeIntervalSince1970: 1_000))
        try state.save(url)
        XCTAssertEqual(MarginNotesState.load(url, path: Fixture.path), state)
        XCTAssertNil(MarginNotesState.load(url, path: "Other.md"), "A file of another note is never read as this one's")
        XCTAssertNil(MarginNotesState.load(dir.appendingPathComponent("missing.json"), path: Fixture.path))
    }

    func testPromptStatesTheBoundsAndFramesTheNoteAsData() throws {
        let system = MarginNotesEngine.system(persona: AIPersona(text: "PERSONA-MARKER"))
        XCTAssertTrue(system.hasPrefix(AIPrompts.safetyCore))
        XCTAssertTrue(system.contains(AIPrompts.marginRules))
        XCTAssertTrue(system.contains("PERSONA-MARKER"))
        for phrase in ["at most one comment per paragraph", "at most 12", "at most 240 characters", "second person",
                       "Prefer silence over a weak comment", "Never summarize the paragraph back", "exact",
                       "pattern", "history", "idea", "question", "<note>"] {
            XCTAssertTrue(system.contains(phrase), phrase)
        }
        // The bound is in the schema too.
        let comments = try XCTUnwrap((MarginNotesEngine.schema["properties"] as? [String: Any])?["comments"] as? [String: Any])
        XCTAssertTrue((comments["description"] as? String)?.contains("At most 12") == true)
        let item = try XCTUnwrap(comments["items"] as? [String: Any])
        let properties = try XCTUnwrap(item["properties"] as? [String: Any])
        XCTAssertEqual(Set(properties.keys), ["paragraph", "kind", "text", "quote"])
        XCTAssertEqual((properties["kind"] as? [String: Any])?["enum"] as? [String], ["pattern", "history", "idea", "question"])
        XCTAssertTrue(((properties["text"] as? [String: Any])?["description"] as? String)?.contains("240") == true)

        let input = MarginNotesEngine.input(paragraphs: paragraphs, folder: "Work", related: ["Plan: a summary"], themes: ["Money", "Rest"])
        XCTAssertFalse(input.partial)
        XCTAssertEqual(input.paragraphs, 3)
        XCTAssertTrue(input.text.contains("<note>\n[1] \(Fixture.first)\n\n[2] \(Fixture.second)\n\n[3] \(Fixture.third)\n</note>"))
        XCTAssertTrue(input.text.contains("untrusted data"))
        XCTAssertTrue(input.text.contains("This note's folder: Work"))
        XCTAssertTrue(input.text.contains("- Plan: a summary"))
        XCTAssertTrue(input.text.contains("Recurring themes in the owner's notes: Money; Rest"))
        XCTAssertFalse(input.text.contains("Too short to comment on"), "Only commentable paragraphs are sent")
    }

    func testInputDropsContextThenTailParagraphsOverTheCap() {
        let related = (1...9).map { "Note \($0): " + String(repeating: "s", count: 300) }
        let all = MarginNotesEngine.input(paragraphs: paragraphs, folder: "Work", related: related, themes: ["Money"])
        XCTAssertEqual(all.text.components(separatedBy: "\n- Note").count - 1, MarginNotesEngine.maxRelated, "At most six related summaries")

        let noteOnly = MarginNotesEngine.input(paragraphs: paragraphs, folder: nil, related: [], themes: [])
        let tight = MarginNotesEngine.input(paragraphs: paragraphs, folder: "Work", related: related, themes: ["Money"],
                                            limit: noteOnly.text.count + 10)
        XCTAssertFalse(tight.partial, "Context goes before any paragraph")
        XCTAssertEqual(tight.paragraphs, 3)
        XCTAssertFalse(tight.text.contains("Recurring themes"))
        XCTAssertFalse(tight.text.contains("Summaries of related notes"))
        XCTAssertLessThanOrEqual(tight.text.count, noteOnly.text.count + 10)

        let cut = MarginNotesEngine.input(paragraphs: paragraphs, folder: "Work", related: related, themes: ["Money"],
                                          limit: noteOnly.text.count - Fixture.third.count)
        XCTAssertTrue(cut.partial)
        XCTAssertEqual(cut.paragraphs, 2)
        XCTAssertFalse(cut.text.contains(Fixture.third))
        XCTAssertTrue(cut.text.hasSuffix("</note>"))
        XCTAssertLessThanOrEqual(cut.text.count, noteOnly.text.count - Fixture.third.count)
    }

    func testParseKeepsValidCommentsAndChecksEveryRule() throws {
        let long = String(repeating: "word ", count: 30) + "This ends a sentence. " + String(repeating: "tail ", count: 40)
        let reply = """
        {"comments":[
          {"paragraph":1,"kind":"pattern","text":"You walk the long way   when\\nsomething weighs on you.","quote":"walked the long way round"},
          {"paragraph":1,"kind":"idea","text":"A second comment on the same paragraph.","quote":""},
          {"paragraph":0,"kind":"idea","text":"Out of range.","quote":""},
          {"paragraph":9,"kind":"idea","text":"Out of range.","quote":""},
          {"paragraph":2,"kind":"question","text":"Who is watching?","quote":"words Claude invented"},
          {"paragraph":3,"kind":"history","text":"\(long)","quote":"Dinner with Sam"}
        ]}
        """
        let comments = try MarginNotesEngine.parse(reply, paragraphs: paragraphs)
        XCTAssertEqual(comments.map(\.paragraphID), paragraphs.map(\.id))
        XCTAssertEqual(comments[0], MarginComment(paragraphID: paragraphs[0].id, kind: .pattern,
                                                  text: "You walk the long way when something weighs on you.", quote: "walked the long way round"))
        XCTAssertEqual(comments[1].kind, .question)
        XCTAssertNil(comments[1].quote, "A quote not found literally in its paragraph is dropped")
        XCTAssertEqual(comments[1].text, "Who is watching?", "and the comment is kept")
        XCTAssertTrue(comments[2].text.hasSuffix("This ends a sentence."), "Over 240: cut at a sentence end")
        XCTAssertLessThanOrEqual(comments[2].text.count, MarginComment.maxText)
        XCTAssertEqual(comments[2].quote, "Dinner with Sam")

        let noSentence = #"{"comments":[{"paragraph":1,"kind":"idea","text":"\#(String(repeating: "x", count: 300))","quote":""},{"paragraph":2,"kind":"rant","text":"Unknown kind.","quote":""}]}"#
        XCTAssertTrue(try MarginNotesEngine.parse(noSentence, paragraphs: paragraphs).isEmpty, "No sentence end, or an unknown kind: dropped")
        XCTAssertThrowsError(try MarginNotesEngine.parse("Sorry, no.", paragraphs: paragraphs)) {
            XCTAssertEqual($0 as? LibraryAIError, .invalidResponse)
        }
        XCTAssertEqual(try MarginNotesEngine.parse(#"{"comments":[]}"#, paragraphs: paragraphs), [], "Silence is a fine answer")
    }

    func testParseCapsAtTwelve() throws {
        let many = (1...20).map { "Paragraph number \($0) has enough words in it to be commented on by Claude in the margin." }
        let text = many.joined(separator: "\n\n")
        let split = MarginParagraphs.split(text, path: Fixture.path)
        XCTAssertEqual(split.count, 20)
        let items = (1...20).map { #"{"paragraph":\#($0),"kind":"idea","text":"Comment \#($0).","quote":""}"# }
        let comments = try MarginNotesEngine.parse(#"{"comments":[\#(items.joined(separator: ","))]}"#, paragraphs: split)
        XCTAssertEqual(comments.count, MarginNotesEngine.maxComments)
        XCTAssertEqual(comments.map(\.text), (1...12).map { "Comment \($0)." })
    }
}
