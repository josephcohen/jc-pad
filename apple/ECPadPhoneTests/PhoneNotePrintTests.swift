import PDFKit
import UIKit
import XCTest
@testable import EC_Pad

/// Print… on iPhone and iPad (2026-11-17; Eddie: “build a mode that allows me to print”), in the
/// host app: the open note goes to the print UI as one PDF named after it, made off the main
/// actor, a second Print… meanwhile does nothing, nothing for an empty note, and Print… is in the
/// note's “…” › Share. A recorder stands in for `UIPrintInteractionController`: no test shows a
/// print dialog. Temp libraries only.
@MainActor
final class PhoneNotePrintTests: XCTestCase {
    private final class Recorder: NotePrinting {
        var jobs: [(pdf: Data, name: String)] = []
        func present(_ pdf: Data, jobName: String) { jobs.append((pdf, jobName)) }
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []
        func add(_ value: Bool) { lock.withLock { values.append(value) } }
        var all: [Bool] { lock.withLock { values } }
    }

    func testPrintHandsTheOpenNoteToThePrintUIOnce() async throws {
        let editor = try await PhoneEditorHarness.withModel(PhoneNotes.long(), path: "Work/long-note.md")
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let recorder = Recorder()
        let seen = Seen()
        model.printing.printer = recorder
        model.printing.makePDF = { job in
            seen.add(Thread.isMainThread)
            return try NotePrint.pdf(job)
        }
        XCTAssertTrue(model.canPrintCurrentNote)
        model.printCurrentNote()
        model.printCurrentNote()
        await model.printing.waitForJob()
        XCTAssertEqual(seen.all, [false], "made once, off the main actor")
        XCTAssertEqual(recorder.jobs.count, 1)
        XCTAssertEqual(recorder.jobs.first?.name, "Long note")
        let pdf = try XCTUnwrap(recorder.jobs.first.flatMap { PDFDocument(data: $0.pdf) })
        XCTAssertGreaterThanOrEqual(pdf.pageCount, 1)
        let paper = NotePrintController.systemPaper()
        XCTAssertTrue([NotePrint.Paper.letter, .a4].contains(paper), "the region's usual paper")
        XCTAssertEqual(pdf.page(at: 0)?.bounds(for: .mediaBox).size, paper.size)
        XCTAssertTrue(pdf.string?.contains("Long note") ?? false)
        XCTAssertEqual(NoteMenuPolicy.share(mac: false).map(\.title), ["Send to Notion…", "Send to Personal OS", "Print…", "Export…"])
        XCTAssertFalse(AppShortcut.print.macOnly, "⌘P on a hardware keyboard")
    }

    func testAnEmptyNoteCannotBePrinted() async throws {
        let editor = try await PhoneEditorHarness.withModel("")
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        let recorder = Recorder()
        model.printing.printer = recorder
        XCTAssertFalse(model.canPrintCurrentNote, "disabled")
        model.printCurrentNote()
        await model.printing.waitForJob()
        XCTAssertTrue(recorder.jobs.isEmpty)
    }

    /// A project's Claude Code note (no library entry) prints like a note, under its own title.
    func testAClaudeCodeNotePrints() async throws {
        let editor = try await PhoneEditorHarness.withModel(PhoneNotes.long(), path: "Projects/Pricing/Claude Code/long-note.md")
        defer { editor.close() }
        let model = try XCTUnwrap(editor.model)
        XCTAssertTrue(model.isClaudeCodeNoteOpen)
        let recorder = Recorder()
        model.printing.printer = recorder
        XCTAssertTrue(model.canPrintCurrentNote)
        model.printCurrentNote()
        await model.printing.waitForJob()
        XCTAssertEqual(recorder.jobs.map(\.name), ["Long note"])
    }
}
