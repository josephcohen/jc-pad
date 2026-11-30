import XCTest

/// 2026-11-14: the “AI summary of …” disclosure that makes a project note an “AI recap” is
/// worked out once per note text (`SheetMeta.hasAIDisclosure`), not per `projectItems` call, and a
/// byte check skips the line split for the notes that cannot have it. Same answers as before.
final class AIDisclosureFlagTests: XCTestCase {
    /// The rule as it was before 2026-11-14 (every line split and lowercased), as the reference.
    private func reference(_ content: String) -> Bool {
        content.components(separatedBy: .newlines).contains { line in
            line.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("ai summary of ")
        }
    }

    private let cases = [
        "", "AI summary of the call", "ai summary of x", "  AI Summary Of the meeting", "\tAI SUMMARY OF notes",
        "Notes\n\nAI summary of Tuesday, made with Claude.", "Notes\r\nai summary of it", "x\u{2028}AI summary of y",
        "AI summary of", "AI summary ofx", "xAI summary of y", "The AI summary of the call is below.",
        "\u{00A0}AI summary of the call", "AI\u{00A0}summary of the call", "AI summary of\u{00A0}x",
        "ＡＩ summary of it", "Aİ summary of it", "aı summary of it", "AI ſummary of it", "AI summary of\u{0301}x",
        "A\u{0301}I summary of it", "\u{0301}AI summary of it", "> AI summary of quoted", "- AI summary of a list",
        "ai summai summary of x", "ai summary oai summary of y", "AI summary of 👍🏽 call", "Café\nAI summary of café",
        String(repeating: "lorem ipsum ", count: 2_000) + "\nAI summary of the end", "AI summary of " + String(repeating: "é", count: 50),
        "NUL\u{0}\nAI summary of after it", "\u{0}", "AI sum\u{0}mary of",
    ]

    func testFlagAgreesWithTheReferenceRule() {
        for text in cases {
            XCTAssertEqual(ProjectTags.hasAIDisclosure(text), reference(text), text.debugDescription)
            if reference(text) { XCTAssertTrue(ProjectTags.mayHaveAIDisclosure(text), "the byte check is necessary: \(text.debugDescription)") }
            XCTAssertEqual(SheetMeta(path: "n.md", title: "", excerpt: "", mtime: .distantPast, group: "", content: text).hasAIDisclosure,
                           reference(text), text.debugDescription)
        }
        XCTAssertTrue(ProjectTags.hasAIDisclosure(NSString(string: "bridged\nAI summary of it") as String), "a bridged string")
    }

    /// Random text from the characters that matter: the phrase's letters in both cases, look-alikes
    /// (`İ`, `ı`, `ſ`, Kelvin `K`, fullwidth `Ａ`), every kind of space and line break, combining marks.
    func testFlagAgreesWithTheReferenceRuleOnRandomText() {
        let pieces = ["a", "A", "i", "I", "İ", "ı", " ", " ", " ", "s", "S", "ſ", "u", "m", "M", "r", "y", "o", "O", "f", "F",
                      "\u{212A}", "Ａ", "\u{00A0}", "\t", "\n", "\r\n", "\r", "\u{2028}", "\u{0301}", "é", "👍🏽",
                      "ai summary of ", "AI Summary Of ", "ai summary of", "summary of ", "x", "\u{0}"]
        var state: UInt64 = 0x5EED
        func next(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
        var positives = 0
        for _ in 0..<20_000 {
            let text = (0..<(1 + next(24))).map { _ in pieces[next(pieces.count)] }.joined()
            let expected = reference(text)
            positives += expected ? 1 : 0
            XCTAssertEqual(ProjectTags.hasAIDisclosure(text), expected, text.debugDescription)
        }
        XCTAssertGreaterThan(positives, 100, "the corpus exercises both answers")
    }

    func testFlagFollowsTheText() {
        var meta = SheetMeta(path: "n.md", title: "", excerpt: "", mtime: .distantPast, group: "", content: "Mine.")
        XCTAssertFalse(meta.hasAIDisclosure)
        meta.content = "Notes\nAI summary of the call"
        XCTAssertTrue(meta.hasAIDisclosure, "a changed text is worked out again")
        meta.content = "Mine again."
        XCTAssertFalse(meta.hasAIDisclosure)
    }

    func testProjectItemsTagTheNoteFromItsFlag() {
        let folder = "Projects/Deal", path = ProjectFile.path(folder: folder)
        let text = ProjectFile.adding(title: "Memo", target: "memo.md", section: .notes, to: ProjectFile.initial(name: "Deal"), path: path)
        let project = Project(folder: folder, text: text)
        func tags(_ content: String) -> [String] {
            let sheet = SheetMeta(path: "memo.md", title: "Memo", excerpt: "", mtime: .distantPast, group: "", content: content)
            return ProjectItems.items(project, library: .init(sheets: [sheet.path: sheet])).first?.tags ?? []
        }
        XCTAssertEqual(tags("# Memo\n\nMine."), ["Raw thoughts"])
        XCTAssertEqual(tags("# Memo\n\nAI summary of the call."), ["AI recap"])
        XCTAssertEqual(ProjectTags.source(type: .meeting, target: "Granola/m.md", claudeWritten: false, aiDisclosure: true), "Granola",
                       "a meeting stays a meeting")
    }

    /// The byte check against the full rule on the benchmark's 465 notes (printed, not asserted).
    func testByteCheckCost() {
        let texts = (0..<465).map { BenchmarkLibrary.markdown(bytes: 20_000 + $0 * 37, seed: UInt64($0 + 1)) }
        func ms(_ body: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        var sink = 0
        let full = (0..<3).map { _ in ms { for text in texts where reference(text) { sink += 1 } } }.min()!
        let flag = (0..<3).map { _ in ms { for text in texts where ProjectTags.hasAIDisclosure(text) { sink += 1 } } }.min()!
        print(String(format: "PERF disclosure-465x20k-full %.2f", full))
        print(String(format: "PERF disclosure-465x20k-flag %.2f", flag))
        XCTAssertEqual(sink, 0)
    }
}
