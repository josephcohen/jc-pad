import XCTest

/// 2026-11-14: ⌘K's text search no longer lowercases a copy of every note per keystroke: an
/// ASCII query first asks a C byte search which notes could hold it, only those are lowercased and
/// searched, and the search runs off the main thread (`AppModel.searchResultsInBackground`). Same
/// notes, same order, same snippets as before, except in a note with an `İ` before the match,
/// where the old offsets drifted (each `İ` lowercases to two characters) and the snippet was cut
/// (and the image-line check made) in the wrong place.
final class SearchEquivalenceTests: XCTestCase {
    /// The search as it was before 2026-11-14, as the reference.
    private func reference(_ sheets: [SheetMeta], _ query: String, limit: Int = 50) -> [SearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        var hits: [SearchHit] = []
        for m in sheets {
            let lower = m.content.lowercased() as NSString
            var found = lower.range(of: q)
            while found.location != NSNotFound, lower.range(of: "![").location != NSNotFound,
                  NoteImages.isInImageLine(found.location, of: m.content) {
                let next = NSMaxRange(found)
                found = lower.range(of: q, range: NSRange(location: next, length: lower.length - next))
            }
            if found.location == NSNotFound && !m.title.lowercased().contains(q) { continue }
            let content = m.content as NSString
            let at = found.location == NSNotFound ? 0 : found.location
            let start = max(0, at - 60)
            let end = min(content.length, at + (q as NSString).length + 100)
            let slice = content.substring(with: NSRange(location: start, length: end - start))
            let body = MarkdownText.plain(slice).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            hits.append(SearchHit(sheet: m, snippet: (start > 0 ? "…" : "") + body + (end < content.length ? "…" : "")))
            if hits.count >= limit { break }
        }
        return hits
    }

    private func search(_ sheets: [SheetMeta], _ query: String, limit: Int = 50) -> [SearchHit] {
        var snapshot = LibrarySnapshot.empty
        snapshot.sheets = sheets
        return snapshot.search(query, limit: limit)
    }

    private func note(_ path: String, _ text: String, title: String? = nil) -> SheetMeta {
        SheetMeta(path: path, title: title ?? MarkdownText.titleFor(text, filename: path), excerpt: "", mtime: .distantPast, group: "", content: text)
    }

    private let corpus: [(String, String)] = [
        ("ascii.md", "# Harbor\n\nThe harbor at dawn. HARBOR again, and Harbors."),
        ("accents.md", "# Café\n\nCafé au lait, CAFÉ crème, cafe\u{301} decomposed, résumé, naïve."),
        ("emoji.md", "# Trip 🚢\n\nWe sailed 👍🏽 to the harbor 🌊 and back. 👨‍👩‍👧 family."),
        ("german.md", "# Straße\n\nDie Straße ist lang. STRASSE in capitals. Fuß, Maße, ẞ capital."),
        ("folding.md", "# Folding\n\nThe ſun, the ﬁle, ΟΔΟΣ and οδος, Kelvin \u{212A} and Ångström \u{212B}."),
        ("images.md", "# Images\n\n![harbor photo](assets/harbor-image-2026.png)\n\nNo text match here.\n\n![](b.png)"),
        ("image-then-text.md", "# Mixed\n\n![harbor](h.png)\n\nThe harbor in words, after the picture."),
        ("cjk.md", "# 港\n\n港の朝。ハーバー。harbor 港口。"),
        ("long.md", "# Long\n\n" + String(repeating: "Lorem ipsum dolor sit amet. ", count: 400) + "needle in the middle " + String(repeating: "consectetur ", count: 300)),
        ("title-only.md", "# Lighthouse keeper\n\nNothing about it in the body."),
        ("empty.md", ""),
        ("markdown.md", "# Notes\n\n- **Bold harbor** and `code harbor` and [a link](https://harbor.example.com)\n> quoted harbor"),
        ("stand-ins.md", "# Signs\n\n300 \u{212A} cold, a question\u{037E} and a varia \u{1FEF} mark, ① and ａ."),
        ("nul.md", "# Bytes\n\nbefore\u{0}after the harbor"),
    ]

    private let queries = ["harbor", "HARBOR", " harbor ", "café", "cafe\u{301}", "CAFÉ", "résumé", "straße", "strasse", "ss", "ß", "ẞ",
                           "s", "fi", "ﬁ", "σ", "ς", "Σ", "k", "\u{212A}", "å", "🚢", "👍", "👨‍👩‍👧", "港", "png", "image-2026",
                           "lighthouse", "needle", "lorem", "zzqx", "", "  ", "a", "e", "the harbor", "bold harbor", "harbor.example",
                           "300 k", "k cold", "question;", ";", "`", "varia `", "1", "after the"]

    func testSameHitsAndSnippetsAsBefore() {
        let sheets = corpus.map { note($0.0, $0.1) }
        for query in queries {
            let old = reference(sheets, query), new = search(sheets, query)
            XCTAssertEqual(new.map(\.sheet.path), old.map(\.sheet.path), "hits for \(query.debugDescription)")
            XCTAssertEqual(new.map(\.snippet), old.map(\.snippet), "snippets for \(query.debugDescription)")
        }
        XCTAssertEqual(search(sheets, "ss").map(\.sheet.path), ["german.md"], "only real s-s pairs, never ß")
        XCTAssertEqual(search(sheets, "png").map(\.sheet.path), [], "image syntax is not text")
    }

    func testTheLimitAndOrderHold() {
        let sheets = (0..<120).map { note("n-\($0).md", "# N \($0)\n\nharbor \($0)") }
        XCTAssertEqual(search(sheets, "harbor").map(\.sheet.path), reference(sheets, "harbor").map(\.sheet.path))
        XCTAssertEqual(search(sheets, "harbor").count, 50)
        XCTAssertEqual(search(sheets, "harbor", limit: 7).map(\.sheet.path), Array(sheets.prefix(7).map(\.path)))
    }

    /// Random notes and queries from the characters that matter (no `İ`: see the next test).
    func testSameHitsOnRandomText() {
        let pieces = ["a", "A", "s", "S", "ss", "SS", "ß", "ẞ", "ſ", "f", "i", "fi", "ﬁ", "σ", "ς", "Σ", "é", "e\u{301}", "É", "e", "k", "K", "\u{212A}",
                      "å", "Å", "\u{212B}", " ", "\n", "👍🏽", "港", "![x](y.png)\n", "harbor", "Harbor", ";", "\u{037E}", "`", "\u{1FEF}", "\u{0}", "1", "①"]
        var state: UInt64 = 0xC0FFEE
        func next(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
        func text(_ count: Int) -> String { (0..<count).map { _ in pieces[next(pieces.count)] }.joined() }
        var compared = 0, matched = 0
        for _ in 0..<300 {
            let sheets = (0..<8).map { index in note("r-\(index).md", "# T\n\n" + text(1 + next(60)), title: text(next(4))) }
            for _ in 0..<5 {
                let query = text(1 + next(3))
                let old = reference(sheets, query), new = search(sheets, query)
                XCTAssertEqual(new.map(\.sheet.path), old.map(\.sheet.path), "hits for \(query.debugDescription)")
                XCTAssertEqual(new.map(\.snippet), old.map(\.snippet), "snippets for \(query.debugDescription)")
                compared += 1
                matched += old.isEmpty ? 0 : 1
            }
        }
        XCTAssertGreaterThan(matched, compared / 4, "the corpus exercises hits and misses")
    }

    /// Where the old offsets were wrong: `İ` lowercases to `i` plus a combining dot, so every one
    /// before the match moved the old snippet one character late. The new snippet is cut around
    /// the match itself.
    func testDriftingOffsetsNowFindTheRightPlace() {
        let text = "# Istanbul\n\n" + String(repeating: "İ", count: 80) + " the harbor " + String(repeating: "x", count: 200)
        let sheets = [note("istanbul.md", text)]
        let old = reference(sheets, "harbor"), new = search(sheets, "harbor")
        XCTAssertEqual(new.map(\.sheet.path), old.map(\.sheet.path), "the same note")
        XCTAssertTrue(new[0].snippet.contains("İİİ the harbor xxx"), new[0].snippet)
        XCTAssertFalse(old[0].snippet.contains("harbor"), "the old window started past the match")
        let match = try! XCTUnwrap(LibrarySnapshot.firstMatch(of: "harbor", in: text))
        XCTAssertEqual((text as NSString).substring(with: NSRange(location: match, length: 6)), "harbor")
    }

    /// Random notes with `İ` (no images): the same notes match, and the match the new search
    /// places is the first offset of the text whose lowercased rest starts with the query.
    func testDriftingNotesOnRandomText() {
        let pieces = ["İ", "i", "I", "\u{307}", "a", "A", "s", "harbor", "Harbor", " ", "\n", "é", "👍🏽"]
        var state: UInt64 = 0xD1F7
        func next(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
        func text(_ count: Int) -> String { (0..<count).map { _ in pieces[next(pieces.count)] }.joined() }
        func expected(_ query: String, in text: String) -> Int? {
            let ns = text as NSString
            var offset = 0
            while offset < ns.length {
                let range = ns.rangeOfComposedCharacterSequence(at: offset)
                let rest = ns.substring(from: offset).lowercased() as NSString
                if rest.range(of: query).location == 0 { return offset }
                offset = NSMaxRange(range)
            }
            return nil
        }
        var placed = 0
        for _ in 0..<400 {
            let sheets = (0..<4).map { index in note("d-\(index).md", text(1 + next(40)), title: "") }
            let query = text(1 + next(2)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !query.isEmpty else { continue }
            XCTAssertEqual(search(sheets, query).map(\.sheet.path), reference(sheets, query).map(\.sheet.path), "hits for \(query.debugDescription)")
            // A query starting with a lone combining mark can match inside an `İ`'s lowercase (placed
            // at that `İ`); the reference below steps whole characters, so it is left out there.
            guard query.unicodeScalars.first?.properties.generalCategory != .nonspacingMark else { continue }
            for sheet in sheets {
                guard let at = LibrarySnapshot.firstMatch(of: query, in: sheet.content) else { continue }
                placed += 1
                XCTAssertEqual(at, expected(query, in: sheet.content), "\(query.debugDescription) in \(sheet.content.debugDescription)")
            }
        }
        XCTAssertGreaterThan(placed, 100)
    }

    func testAStoppedSearchEndsEarly() {
        let sheets = (0..<20).map { note("n-\($0).md", "# N\n\nharbor") }
        var snapshot = LibrarySnapshot.empty
        snapshot.sheets = sheets
        var asked = 0
        let hits = snapshot.search("harbor", shouldStop: { asked += 1; return asked > 3 })
        XCTAssertEqual(hits.count, 3)
    }

    @MainActor
    func testTheBackgroundSearchMatchesAndCancels() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-search-bg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (path, text) in corpus {
            let url = root.appendingPathComponent(path)
            try Data(text.utf8).write(to: url, options: .atomic)
        }
        let model = AppModel(lock: AppLock(enabled: false))
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<200 where model.snapshot.sheets.count < corpus.count { try await Task.sleep(for: .milliseconds(10)) }
        let background = await model.searchResultsInBackground("harbor")
        XCTAssertEqual(background?.map(\.sheet.path), model.searchResults("harbor").map(\.sheet.path))
        XCTAssertFalse(background?.isEmpty ?? true)
        let task = Task { await model.searchResultsInBackground("harbor") }
        task.cancel()
        let cancelled = await task.value
        XCTAssertNil(cancelled, "a cancelled search hands back nothing")
    }

    /// A query with no hits walks every note: the benchmark library and a 5× copy, before and after
    /// (printed; the old search ran on the main thread per keystroke).
    func testNoHitQueryCost() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-search-bench-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        BenchmarkLibrary.build(at: root)
        let sheets = try LibraryStore(root: root).scan().sheets
        XCTAssertEqual(sheets.count, BenchmarkLibrary.noteCount)
        let five = (0..<5).flatMap { copy in sheets.map { sheet in
            var sheet = sheet
            sheet.path = "copy-\(copy)/" + sheet.path
            return sheet
        } }
        func ms(_ body: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        for (name, library) in [("1x", sheets), ("5x", five)] {
            // An ASCII query (byte check first) and one with an accent (every note lowercased, as before).
            for query in ["zzqx", "zzqé"] {
                let old = (0..<5).map { _ in ms { XCTAssertTrue(reference(library, query).isEmpty) } }.min()!
                let new = (0..<5).map { _ in ms { XCTAssertTrue(search(library, query).isEmpty) } }.min()!
                print(String(format: "PERF search-%@-%@-before %.2f", query, name, old))
                print(String(format: "PERF search-%@-%@-after %.2f", query, name, new))
            }
        }
    }
}
