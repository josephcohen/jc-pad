import XCTest

@MainActor
final class TranscriptSummaryTests: XCTestCase {
    private let transcript = "**Me:** I felt calmer after a walk.\n\n**Therapist:** Notice when that helps.\n"
    private func response(for input: String, invented: Bool = false) throws -> String {
        let chunks = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
        let chunk = try XCTUnwrap(chunks.first)
        let point = TranscriptSummaryEngine.Point(category: "Themes", text: "Walking was described as calming.",
            evidence: [.init(chunkID: chunk.id, quote: invented ? "Words never spoken" : String(chunk.text.suffix(100)))])
        return String(decoding: try JSONEncoder().encode(["points": [point]]), as: UTF8.self)
    }

    func testDatedSessionsPreserveTranscriptsAndSkipExistingSummaries() throws {
        let source = "# Therapy Notes\n\nMy introduction.\n\n## 2026-09-01\n\n### First meeting\n\n" + transcript + "\n## 2026-09-08\n\n### Second meeting\n\n" + transcript
        let sessions = TranscriptSections.pending(in: source)
        XCTAssertEqual(sessions.count, 2)
        XCTAssertTrue(sessions[0].title.contains("2026-09-01"))
        let result = TranscriptSections.insert(sessions.map { ($0, "A synthetic summary.") }, into: source, style: .therapy)
        XCTAssertTrue(result.hasPrefix("# Therapy Notes\n\nMy introduction."))
        XCTAssertEqual(result.components(separatedBy: transcript).count, 3)
        XCTAssertEqual(result.components(separatedBy: "#### Therapy notes (Claude)").count, 3)
        XCTAssertTrue(TranscriptSections.pending(in: result).isEmpty)
        let appended = result + "\n## 2026-09-15\n\n### Next meeting\n\n" + transcript
        let next = TranscriptSections.pending(in: appended)
        XCTAssertEqual(next.count, 1)
        XCTAssertTrue(next[0].title.contains("2026-09-15"))
    }

    func testConnectedSummaryWithoutHeadingIsNotSummarizedAgain() throws {
        let collection = """
        # Therapy Notes

        ## 2026-08-17

        ### Therapy

        [Open in Granola](https://notes.granola.ai/d/abc)

        **Key points**

        - I will be away for three weeks. [1]

        **Supporting excerpts**

        > [1] I'll be away for three weeks.

        ## 2026-08-24

        ### Therapy

        **Me:** Some spoken text.

        """
        let sessions = TranscriptSections.pending(in: collection)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.title, "2026-08-24 · Therapy")
        XCTAssertEqual(sessions.first?.text.trimmingCharacters(in: .whitespacesAndNewlines), "**Me:** Some spoken text.")
    }

    func testIndividualImportSummarizesOnlyTranscriptAndKeepsOtherSections() throws {
        let original = "# Meeting\n\n## Notes\nMy manual notes.\n\n## Transcript\n" + transcript + "\n## Links\nA reference."
        let session = try XCTUnwrap(TranscriptSections.pending(in: original).first)
        XCTAssertEqual(session.level, 2)
        XCTAssertFalse(session.needsTranscriptHeading)
        XCTAssertFalse(session.text.contains("manual notes"))
        XCTAssertFalse(session.text.contains("A reference"))
        let next = TranscriptSections.insert([(session, "Key points")], into: original, style: .general)
        XCTAssertTrue(next.contains("## Notes\nMy manual notes."))
        XCTAssertEqual(next.components(separatedBy: "## Transcript").count, 2)
        XCTAssertTrue(next.hasSuffix("## Links\nA reference."))
        XCTAssertTrue(TranscriptSections.pending(in: next).isEmpty)
    }

    func testProseNoteWithTitleGetsSummaryAtTheEnd() throws {
        let original = "# Garden plans\n\nI want raised beds by the fence.\nTomatoes need more sun this year.\n\n## Budget\nAbout two hundred dollars.\n"
        let sessions = TranscriptSections.pending(in: original)
        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.source, .note)
        XCTAssertFalse(session.needsTranscriptHeading)
        XCTAssertEqual(session.insertion, (original as NSString).length - 1)
        let result = TranscriptSections.insert([(session, "Raised beds by the fence.\n")], into: original, style: .general)
        XCTAssertEqual(result, "# Garden plans\n\nI want raised beds by the fence.\nTomatoes need more sun this year.\n\n## Budget\nAbout two hundred dollars.\n\n## Summary (Claude)\n\nAI summary of this note.\n\nRaised beds by the fence.\n")
        XCTAssertFalse(result.contains("Transcript"))
        XCTAssertEqual(MarkdownText.titleFromContent(result), "Garden plans")
        XCTAssertTrue(TranscriptSections.pending(in: result).isEmpty)
    }

    func testProseNoteWithoutTitleKeepsItsFirstLineAndDrawerTitle() throws {
        let original = "Thoughts on the move\nI keep thinking about the new flat and the light in the mornings."
        let session = try XCTUnwrap(TranscriptSections.pending(in: original).first)
        XCTAssertEqual(session.source, .note)
        XCTAssertEqual(session.insertion, (original as NSString).length)
        let result = TranscriptSections.insert([(session, "The light matters to me.")], into: original, style: .general)
        XCTAssertTrue(result.hasPrefix(original + "\n\n"))
        XCTAssertEqual(result.components(separatedBy: "\n").first, "Thoughts on the move")
        XCTAssertEqual(MarkdownText.titleFromContent(result), MarkdownText.titleFromContent(original))
        XCTAssertEqual(MarkdownText.titleFromContent(result), "Thoughts on the move")
        XCTAssertTrue(result.hasSuffix("AI summary of this note.\n\nThe light matters to me."))
        XCTAssertTrue(TranscriptSections.pending(in: result).isEmpty)
    }

    func testJournalDaysAreSummarizedUnderTheirOwnText() throws {
        let journal = "# Journal\n\n## 2026-10-04\n\nA long walk by the river. I felt clear.\n\n## 2026-10-03\n\nWrote all morning, then called my sister.\n"
        let sessions = TranscriptSections.pending(in: journal)
        XCTAssertEqual(sessions.count, 2)
        XCTAssertTrue(sessions.allSatisfy { $0.source == .note && !$0.needsTranscriptHeading && $0.level == 4 })
        let result = TranscriptSections.insert(sessions.map { ($0, "Summary of \($0.title).") }, into: journal, style: .general)
        XCTAssertEqual(result, "# Journal\n\n## 2026-10-04\n\nA long walk by the river. I felt clear.\n\n#### Summary (Claude)\n\nAI summary of this note.\n\nSummary of 2026-10-04.\n\n## 2026-10-03\n\nWrote all morning, then called my sister.\n\n#### Summary (Claude)\n\nAI summary of this note.\n\nSummary of 2026-10-03.\n")
        XCTAssertFalse(result.contains("#### Transcript"))
        XCTAssertTrue(TranscriptSections.pending(in: result).isEmpty)
    }

    func testTherapyCollectionRegionsKeepTranscriptHeading() throws {
        let day = "**Me:** I slept badly.\n\n**Therapist:** What kept you up?\n\n**Me:** Work, mostly.\n"
        let collection = "# Therapy\n\n## 2026-10-01\n\n" + day + "\n## 2026-10-02\n\nHandwritten thoughts after the session.\n"
        let sessions = TranscriptSections.pending(in: collection)
        XCTAssertEqual(sessions.map(\.source), [.transcript, .note])
        XCTAssertTrue(sessions[0].needsTranscriptHeading)
        let result = TranscriptSections.insert(sessions.map { ($0, "S.") }, into: collection, style: .therapy)
        XCTAssertTrue(result.contains("## 2026-10-01\n\n#### Therapy notes (Claude)\n\nAI summary of this transcript.\n\nS.\n\n#### Transcript\n"))
        XCTAssertTrue(result.contains(day))
        XCTAssertTrue(result.hasSuffix("Handwritten thoughts after the session.\n\n#### Therapy notes (Claude)\n\nAI summary of this note.\n\nS.\n"))
        XCTAssertEqual(result.components(separatedBy: "#### Transcript").count, 2)
        XCTAssertTrue(TranscriptSections.pending(in: result).isEmpty)
    }

    func testSpeakerLabeledNoteStillGetsTranscriptHeading() throws {
        let labeled = "# Call\n\n**Me:** Hello there.\n\n**Alex:** Hi, good to see you.\n\nMe: Shall we start?\nAlex: Yes.\n"
        let session = try XCTUnwrap(TranscriptSections.pending(in: labeled).first)
        XCTAssertEqual(session.source, .transcript)
        XCTAssertTrue(session.needsTranscriptHeading)
        let result = TranscriptSections.insert([(session, "Greetings.")], into: labeled, style: .general)
        XCTAssertTrue(result.contains("AI summary of this transcript.\n\nGreetings.\n\n## Transcript\n"))
        // Clock times, links and list items are not speaker labels.
        XCTAssertFalse(TranscriptSections.isTranscriptLike("At 10:32 we met.\nhttps://example.com\n- Note: one\n10:45 again\n**Me:** once"))
        XCTAssertTrue(TranscriptSections.isTranscriptLike("**Me:** a\nTherapist: b\n**Me:** c"))
    }

    private func granolaImport(title: String, includeTranscript: Bool, summary: String = "We agreed to meet on Friday.") -> String {
        let detail = GranolaNoteDetail(id: "synthetic", title: title,
            webURL: "https://notes.granola.ai/d/synthetic", attendees: [.init(name: "Test attendee")],
            summaryMarkdown: summary)
        return GranolaSync.markdown(title: title, date: .distantPast, detail: detail,
            transcript: [.init(text: "Let's meet on Friday.", speaker: "Alex")],
            options: .init(allowedFolderIDs: [], includeTranscripts: includeTranscript))
    }

    func testSummaryOnlyGranolaImportUsesSavedNotesWithoutClaimingTranscript() throws {
        let original = granolaImport(title: "Weekend plans", includeTranscript: false,
            summary: "### Plans\nWe agreed to meet on Friday.\n\n## 2026-09-28\nA dated detail.") + "\n## My notes\nBring a book.\n"
        let session = try XCTUnwrap(TranscriptSections.pending(in: original).first)
        XCTAssertEqual(session.source, .notes)
        XCTAssertFalse(session.needsTranscriptHeading)
        XCTAssertTrue(session.text.contains("### Plans"))
        XCTAssertFalse(session.text.contains("Test attendee"))
        XCTAssertTrue(session.text.contains("A dated detail."))
        XCTAssertTrue(session.text.contains("Bring a book"))
        XCTAssertEqual(TranscriptSections.pending(in: original).count, 1)
        let result = TranscriptSections.insert([(session, "Meet on Friday.")], into: original, style: .general)
        XCTAssertTrue(result.contains("A full transcript was not included."))
        XCTAssertFalse(result.contains("## Transcript"))
        XCTAssertTrue(result.hasSuffix("## Summary\n\n### Plans\nWe agreed to meet on Friday.\n\n## 2026-09-28\nA dated detail.\n\n## My notes\nBring a book.\n"))
        XCTAssertTrue(TranscriptSections.pending(in: result).isEmpty)
        XCTAssertTrue(TranscriptSections.pending(in: granolaImport(title: "Empty", includeTranscript: false, summary: "")).isEmpty)
    }

    func testFullGranolaImportPrefersTranscriptOverSavedSummary() throws {
        let original = granolaImport(title: "Project review", includeTranscript: true)
        let session = try XCTUnwrap(TranscriptSections.pending(in: original).first)
        XCTAssertEqual(session.source, .transcript)
        XCTAssertTrue(session.text.contains("Let's meet on Friday."))
        XCTAssertFalse(session.text.contains("We agreed"))
        let result = TranscriptSections.insert([(session, "Friday meeting.")], into: original, style: .general)
        XCTAssertTrue(result.contains("## Summary\n\nWe agreed to meet on Friday."))
        XCTAssertTrue(result.contains("AI summary of this transcript."))
    }

    func testGeneralSummariesCoverIndividualNotesAndConnectedCollections() async throws {
        let collection = "# Learning\n\n## 2026-09-28\n\n### First lesson\n\nWe discussed painting.\n\n## 2026-09-28\n\n### Second lesson\n\nWe discussed drawing.\n"
        let sources = [granolaImport(title: "Team meeting", includeTranscript: true),
                       granolaImport(title: "Friends", includeTranscript: false), collection]
        for (index, original) in sources.enumerated() {
            let controller = TranscriptSummaryController()
            var result: String?
            var requests = 0
            controller.start(text: original, style: .general, request: { system, input in
                requests += 1
                XCTAssertTrue(system.contains("Allowed categories: Key points, Decisions, Next steps, Open questions."))
                XCTAssertTrue(system.contains("Write every point in the first person"))
                XCTAssertEqual(system.contains("saved meeting notes, not a full transcript"), index == 1)
                let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
                let point = TranscriptSummaryEngine.Point(category: "Key points", text: "A synthetic general summary.",
                    evidence: [.init(chunkID: chunk.id, quote: chunk.text.trimmingCharacters(in: .whitespacesAndNewlines))])
                return String(decoding: try JSONEncoder().encode(["points": [point]]), as: UTF8.self)
            }, isCurrent: { true }, commit: { result = $0 })
            for _ in 0..<100 where controller.isWorking { try await Task.sleep(for: .milliseconds(10)) }
            let saved = try XCTUnwrap(result)
            XCTAssertEqual(requests, index == 2 ? 2 : 1)
            XCTAssertEqual(saved.components(separatedBy: "Summary (Claude)").count - 1, requests)
            XCTAssertFalse(saved.contains("Therapy notes (Claude)"))
            XCTAssertTrue(TranscriptSections.pending(in: saved).isEmpty)
            for source in TranscriptSections.pending(in: original) { XCTAssertTrue(saved.contains(source.text)) }
            if index == 1 {
                for dark in [false, true] {
                    let image = try XCTUnwrap(EditorSnapshotTests.render(saved, dark: dark))
                    _ = try EditorSnapshotTests.write(image, name: "granola-note-summary-\(dark ? "dark" : "light")")
                }
            }
        }
    }

    func testPlainTranscriptUnicodeAndFencedHeadings() throws {
        let original = "# 😀 Session\n\n" + transcript + "\n```\n## 2026-01-01\n## Therapy notes (Claude)\n```\n"
        let session = try XCTUnwrap(TranscriptSections.pending(in: original).first)
        XCTAssertEqual(TranscriptSections.pending(in: original).count, 1)
        let next = TranscriptSections.insert([(session, "Summary")], into: original, style: .therapy)
        XCTAssertTrue(next.hasPrefix("# 😀 Session\n"))
        XCTAssertTrue(next.hasPrefix(original.trimmingCharacters(in: .newlines)))
        XCTAssertTrue(TranscriptSections.pending(in: " \n").isEmpty)
    }

    func testLongTranscriptIncludesEndingAcrossMultipleReductionBatches() async throws {
        let original = String(repeating: "A detail from the session. ", count: 22000) + "Important final reflection."
        let session = try XCTUnwrap(TranscriptSections.pending(in: original).first)
        var read: [String] = []
        var reductions = 0
        let engine = TranscriptSummaryEngine { _, input in
            if input.first == "[" {
                let chunks = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
                XCTAssertLessThanOrEqual(chunks.map(\.text.count).reduce(0, +), 48_000)
                read += chunks.map(\.text)
                let last = try XCTUnwrap(chunks.last)
                return try self.response(for: String(decoding: JSONEncoder().encode([last]), as: UTF8.self))
            }
            reductions += 1
            struct Reply: Decodable { var points: [TranscriptSummaryEngine.Point] }
            let points = try JSONDecoder().decode(Reply.self, from: Data(input.utf8)).points
            XCTAssertLessThanOrEqual(points.count, 96)
            return String(decoding: try JSONEncoder().encode(["points": [try XCTUnwrap(points.first), try XCTUnwrap(points.last)]]), as: UTF8.self)
        }
        let summary = try await engine.summarize(session, style: .therapy, isCurrent: { true })
        XCTAssertEqual(read.joined(), original)
        XCTAssertGreaterThan(reductions, 1)
        XCTAssertTrue(summary.contains("Important final reflection."))
        XCTAssertTrue(summary.contains("**Supporting excerpts**"))
    }

    func testTypicalFullMeetingUsesOneRequestWithoutDroppingItsEnding() async throws {
        let original = String(repeating: "A detail from the session. ", count: 1400) + "Important final reflection."
        let session = try XCTUnwrap(TranscriptSections.pending(in: original).first)
        var calls = 0
        var received = ""
        var phases: [String] = []
        let engine = TranscriptSummaryEngine { _, input in
            calls += 1
            if input.first != "[" { return input }
            let chunks = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
            received += chunks.map(\.text).joined()
            let last = try XCTUnwrap(chunks.last)
            let point = TranscriptSummaryEngine.Point(category: "Key points", text: "Session reflection.",
                evidence: [.init(chunkID: last.id, quote: String(last.text.suffix(100)))])
            return String(decoding: try JSONEncoder().encode(["points": [point]]), as: UTF8.self)
        }
        let summary = try await engine.summarize(session, style: .general, isCurrent: { true }, progress: { phases.append($0) })
        XCTAssertEqual(phases, ["Reading the full transcript", "Summary ready"])
        XCTAssertEqual(calls, 1, "A normal meeting should not wait through a separate request for every small passage")
        XCTAssertEqual(received, original)
        XCTAssertTrue(summary.contains("Important final reflection."))
    }

    func testJournalRendersProseParagraphsWithExcerpts() async throws {
        let session = try XCTUnwrap(TranscriptSections.pending(in: transcript).first)
        let engine = TranscriptSummaryEngine { _, input in
            let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
            let points = [
                TranscriptSummaryEngine.Point(category: "Entry", text: "I felt calmer after a walk.",
                    evidence: [.init(chunkID: chunk.id, quote: "I felt calmer after a walk.")]),
                TranscriptSummaryEngine.Point(category: "Entry", text: "I want to notice when that helps.",
                    evidence: [.init(chunkID: chunk.id, quote: "Notice when that helps.")])
            ]
            return String(decoding: try JSONEncoder().encode(["points": points]), as: UTF8.self)
        }
        let result = try await engine.summarize(session, style: .journal, isCurrent: { true })
        XCTAssertTrue(result.hasPrefix("I felt calmer after a walk. [1]\n\nI want to notice when that helps. [2]\n\n**Supporting excerpts**\n\n"))
        XCTAssertTrue(result.contains("> [1] I felt calmer after a walk."))
        XCTAssertTrue(result.contains("> [2] Notice when that helps."))
        XCTAssertFalse(result.contains("**Entry**"))
        XCTAssertFalse(result.contains("- "))
    }

    func testOnlyJournalPromptAsksForAJournalEntry() async throws {
        let session = try XCTUnwrap(TranscriptSections.pending(in: transcript).first)
        for style in [TranscriptSummaryStyle.journal, .general] {
            var prompt = ""
            let engine = TranscriptSummaryEngine { system, input in
                prompt = system
                let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
                let point = TranscriptSummaryEngine.Point(category: style.categories[0], text: "I felt calmer.",
                    evidence: [.init(chunkID: chunk.id, quote: "I felt calmer after a walk.")])
                return String(decoding: try JSONEncoder().encode(["points": [point]]), as: UTF8.self)
            }
            _ = try await engine.summarize(session, style: style, isCurrent: { true })
            XCTAssertEqual(prompt.contains("journal entry"), style == .journal)
            XCTAssertTrue(prompt.contains("first person"))
            XCTAssertTrue(prompt.contains("Never write \"the client\""))
            XCTAssertTrue(prompt.contains("Return JSON only"))
        }
    }

    func testSchemaAllowsEveryStyleCategory() throws {
        let points = try XCTUnwrap((TranscriptSummaryFormat.schema["properties"] as? [String: Any])?["points"] as? [String: Any])
        let point = try XCTUnwrap(points["items"] as? [String: Any])
        let category = try XCTUnwrap((point["properties"] as? [String: Any])?["category"] as? [String: Any])
        let allowed = try XCTUnwrap(category["enum"] as? [String])
        for style in TranscriptSummaryStyle.allCases {
            for name in style.categories { XCTAssertTrue(allowed.contains(name), name) }
        }
        XCTAssertEqual(allowed.count, Set(allowed).count)
    }

    func testJSONCodeFenceIsAcceptedWithoutRelaxingEvidenceChecks() async throws {
        let session = try XCTUnwrap(TranscriptSections.pending(in: transcript).first)
        let engine = TranscriptSummaryEngine { _, input in
            "```json\n" + (try self.response(for: input)) + "\n```"
        }
        let result = try await engine.summarize(session, style: .therapy, isCurrent: { true })
        XCTAssertTrue(result.contains("Walking was described as calming."))
    }

    func testRejectedEvidenceRetriesOnceWithOriginalSourceAndShortIDs() async throws {
        let session = try XCTUnwrap(TranscriptSections.pending(in: transcript).first)
        var calls = 0
        var phases: [String] = []
        let engine = TranscriptSummaryEngine { _, input in
            calls += 1
            let chunks = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
            XCTAssertEqual(chunks.first?.id, "source-1")
            XCTAssertEqual(chunks.first?.text, self.transcript)
            return try self.response(for: input, invented: calls == 1)
        }
        let result = try await engine.summarize(session, style: .therapy, isCurrent: { true }, progress: { phases.append($0) })
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(phases.contains("Retrying summary format and source quotes"))
        XCTAssertTrue(result.contains("Walking was described as calming."))
    }

    func testValidSummaryAboveRequestedPointTargetIsNotDiscarded() async throws {
        let session = try XCTUnwrap(TranscriptSections.pending(in: transcript).first)
        let engine = TranscriptSummaryEngine { _, input in
            let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
            let points = (1...14).map { index in
                TranscriptSummaryEngine.Point(category: "Themes", text: "Supported point \(index).",
                    evidence: [.init(chunkID: chunk.id, quote: "I felt calmer after a walk.")])
            }
            return String(decoding: try JSONEncoder().encode(["points": points]), as: UTF8.self)
        }
        let summary = try await engine.summarize(session, style: .therapy, isCurrent: { true })
        XCTAssertTrue(summary.contains("Supported point 14."))
    }

    func testEvidenceWhitespaceAndWrongPassageIDResolveToActualSource() async throws {
        let original = "We agreed\n  to meet Friday.\n" + String(repeating: "Other transcript detail. ", count: 300)
        let session = try XCTUnwrap(TranscriptSections.pending(in: original).first)
        let engine = TranscriptSummaryEngine { _, input in
            let chunks = try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8))
            XCTAssertGreaterThan(chunks.count, 1)
            let point = TranscriptSummaryEngine.Point(category: "Next steps", text: "Meet Friday.",
                evidence: [.init(chunkID: try XCTUnwrap(chunks.last).id, quote: "We agreed to meet Friday.")])
            return String(decoding: try JSONEncoder().encode(["points": [point]]), as: UTF8.self)
        }
        let result = try await engine.summarize(session, style: .general, isCurrent: { true })
        XCTAssertTrue(result.contains("Meet Friday."))
    }

    private func summarizeSingleQuote(source: String, quote: String) async throws -> String {
        let session = try XCTUnwrap(TranscriptSections.pending(in: source).first)
        let engine = TranscriptSummaryEngine { _, input in
            let chunk = try XCTUnwrap(try JSONDecoder().decode([AIChunk].self, from: Data(input.utf8)).first)
            let point = TranscriptSummaryEngine.Point(category: "Themes", text: "Quoted point.",
                evidence: [.init(chunkID: chunk.id, quote: quote)])
            return String(decoding: try JSONEncoder().encode(["points": [point]]), as: UTF8.self)
        }
        return try await engine.summarize(session, style: .therapy, isCurrent: { true })
    }

    func testTypographicPunctuationInQuoteResolvesToStraightSourceText() async throws {
        let result = try await summarizeSingleQuote(source: "I don't think that's \"right\" - not yet.\n",
                                                    quote: "I don’t think that’s “right” – not yet")
        XCTAssertTrue(result.contains("Quoted point."))
        XCTAssertTrue(result.contains("I don't think that's \"right\" - not yet"))
        XCTAssertFalse(result.contains("’"))
        XCTAssertFalse(result.contains("“"))
    }

    func testEllipsisCharacterInQuoteResolvesToThreeSourceDots() async throws {
        let result = try await summarizeSingleQuote(source: "Well... maybe next week.\n", quote: "Well… maybe next week")
        XCTAssertTrue(result.contains("Well... maybe next week"))
        XCTAssertFalse(result.contains("…"))
    }

    func testParaphrasedQuoteWithTypographicPunctuationIsRejected() async throws {
        do {
            _ = try await summarizeSingleQuote(source: "I don't think that's \"right\" - not yet.\n",
                                               quote: "I don’t believe that’s “correct” – not yet")
            XCTFail("A paraphrase must not become a saved quote")
        } catch LibraryAIError.ungrounded { }
    }

    func testInventedEvidenceIsRejected() async throws {
        let session = try XCTUnwrap(TranscriptSections.pending(in: transcript).first)
        let engine = TranscriptSummaryEngine { _, input in try self.response(for: input, invented: true) }
        do {
            _ = try await engine.summarize(session, style: .therapy, isCurrent: { true })
            XCTFail("Invented evidence must not become saved therapy notes")
        } catch LibraryAIError.ungrounded { }
    }

    func testCancellationDiscardsDelayedResponseAndNeverCommits() async throws {
        let controller = TranscriptSummaryController()
        var continuation: CheckedContinuation<String, Error>?
        var input = ""
        var commits = 0
        controller.start(text: transcript, style: .therapy, request: { _, body in
            input = body
            return try await withCheckedThrowingContinuation { continuation = $0 }
        }, isCurrent: { true }, commit: { _ in commits += 1 })
        for _ in 0..<100 where continuation == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(continuation)
        controller.cancel()
        continuation?.resume(returning: try response(for: input))
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(controller.isWorking)
        XCTAssertEqual(commits, 0)
    }

    func testChangedSourcePreventsCommitWithoutExplicitCancellation() async throws {
        let controller = TranscriptSummaryController()
        var current = true
        var commits = 0
        controller.start(text: transcript, style: .therapy, request: { _, body in
            current = false
            return try self.response(for: body)
        }, isCurrent: { current }, commit: { _ in commits += 1 })
        for _ in 0..<100 where controller.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(controller.isWorking)
        XCTAssertEqual(commits, 0)
    }

    func testAppSavesSummaryWithoutLibraryAIAndDoesNotRepeatIt() async throws {
        try await withModel { root, model in
            model.summarizeTranscripts(style: .therapy)
            for _ in 0..<100 where model.transcriptSummary.isWorking { try await Task.sleep(for: .milliseconds(10)) }
            let saved = try String(contentsOf: root.appendingPathComponent("note.md"), encoding: .utf8)
            XCTAssertTrue(saved.contains("## Therapy notes (Claude)"))
            XCTAssertFalse(saved.contains("\\*"), "Supporting excerpts should not display Markdown escape slashes")
            XCTAssertTrue(saved.contains(self.transcript))
            for dark in [false, true] {
                let image = try XCTUnwrap(EditorSnapshotTests.render(saved, dark: dark))
                _ = try EditorSnapshotTests.write(image, name: "transcript-summary-\(dark ? "dark" : "light")")
            }
            XCTAssertEqual(saved, model.editor.text)
            XCTAssertFalse(model.libraryAI.enabled)
            model.summarizeTranscripts(style: .therapy)
            XCTAssertFalse(model.transcriptSummary.isWorking)
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("note.md"), encoding: .utf8), saved)
        }
    }

    func testExternalEditDuringRequestIsNeverOverwritten() async throws {
        try await withModel(externalEdit: true) { root, model in
            model.summarizeTranscripts(style: .therapy)
            for _ in 0..<100 where model.transcriptSummary.isWorking { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("note.md"), encoding: .utf8), "Outside edit")
            XCTAssertFalse(model.transcriptSummary.status?.hasPrefix("Added") == true)
        }
    }

    private func withModel(externalEdit: Bool = false, body: (URL, AppModel) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-summary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(("# Session\n\n" + transcript).utf8).write(to: root.appendingPathComponent("note.md"))
        let ai = LibraryAIController(requestProvider: { { _, input in
            if externalEdit { try Data("Outside edit".utf8).write(to: root.appendingPathComponent("note.md")) }
            return try self.response(for: input)
        } }, location: { $0.appendingPathComponent("support/ai.json") })
        let granola = GranolaController(clientProvider: { XCTFail("No Granola request"); return nil }, ledgerURL: root.appendingPathComponent("support/granola.json"))
        let model = AppModel(lock: AppLock(enabled: false), granola: granola,
            connectionURL: { $0.appendingPathComponent("support/connections.json") }, libraryAI: ai,
            pinsURL: { $0.appendingPathComponent("support/pins.json") })
        defer { model.transcriptSummary.cancel(); ai.cancel() }
        await model.openLibrary(root, persist: false)
        for _ in 0..<100 where model.snapshot.sheets.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.selectedSheet = "note.md"
        try await body(root, model)
    }
}
