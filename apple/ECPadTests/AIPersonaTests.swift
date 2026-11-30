import XCTest

/// The persona: defaults, the cap, the hash, persistence, and the controller saving it.
@MainActor
final class AIPersonaTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suite = "ec-ai-persona-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testEmptyOrWhitespaceIsTheDefault() {
        XCTAssertTrue(AIPersona.default.text.hasPrefix("Read my notes as a thoughtful interlocutor, not an assistant."))
        XCTAssertTrue(AIPersona.default.text.hasSuffix("Be concise; go deep only where it earns the space."))
        XCTAssertTrue(AIPersona.default.text.contains("Cite my own words back to me in “quotes” so I can check you."))
        for text in ["", "   ", "\n\t \n"] {
            let persona = AIPersona(text: text)
            XCTAssertEqual(persona.effectiveText, AIPersona.default.text)
            XCTAssertTrue(persona.isDefault)
            XCTAssertEqual(persona.hash, AIPersona.default.hash)
        }
        XCTAssertEqual(AIPersona(text: "  Be brief.\n").effectiveText, "Be brief.")
        XCTAssertFalse(AIPersona(text: "Be brief.").isDefault)
    }

    func testTextIsClippedToTheCap() {
        XCTAssertEqual(AIPersona.maxCharacters, 4000)
        let long = AIPersona(text: String(repeating: "a", count: 5000))
        XCTAssertEqual(long.effectiveText.count, 4000)
        XCTAssertEqual(long.hash, AIPersona(text: String(repeating: "a", count: 4000)).hash)
    }

    func testHashIsStableAndFollowsTheText() {
        let hash = AIPersona(text: "Be brief.").hash
        XCTAssertEqual(hash.count, 16)
        XCTAssertTrue(hash.allSatisfy(\.isHexDigit))
        XCTAssertEqual(hash, AIPersona(text: "Be brief.").hash)
        XCTAssertEqual(hash, AIPersona(text: " Be brief. \n").hash, "The hash is of the effective text")
        XCTAssertNotEqual(hash, AIPersona(text: "Be briefer.").hash)
        XCTAssertNotEqual(hash, AIPersona.default.hash)
        XCTAssertEqual(hash, String(GranolaLedger.hash("Be brief.").prefix(16)))
    }

    func testRoundTripAndTheDefaultRemovesTheKey() {
        XCTAssertEqual(AIPersona.load(defaults: defaults), .default, "Nothing saved reads as the default")
        AIPersona(text: " Look for what recurs. ").save(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: AIPersona.key), "Look for what recurs.")
        XCTAssertEqual(AIPersona.load(defaults: defaults), AIPersona(text: "Look for what recurs."))
        AIPersona.default.save(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: AIPersona.key))
        AIPersona(text: "Something").save(defaults: defaults)
        AIPersona(text: "  ").save(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: AIPersona.key), "Saving empty removes the key")
    }

    func testControllerLoadsAndPersistsThePersona() throws {
        defaults.set("Look for what recurs.", forKey: AIPersona.key)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-ai-persona-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let ai = LibraryAIController(requestProvider: { nil }, location: { _ in root.appendingPathComponent("index.json") }, defaults: defaults)
        XCTAssertEqual(ai.persona.text, "Look for what recurs.")
        ai.setPersona(AIPersona(text: "  Name the assumptions.\n"))
        XCTAssertEqual(ai.persona, AIPersona(text: "Name the assumptions."))
        XCTAssertEqual(defaults.string(forKey: AIPersona.key), "Name the assumptions.")
        ai.setPersona(AIPersona(text: ""))
        XCTAssertTrue(ai.persona.isDefault)
        XCTAssertEqual(ai.persona.text, AIPersona.default.text)
        XCTAssertNil(defaults.object(forKey: AIPersona.key))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "The persona is never written beside the index")
    }
}
