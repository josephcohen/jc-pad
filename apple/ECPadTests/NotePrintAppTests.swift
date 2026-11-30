import AppKit
import PDFKit
import PencilKit
import XCTest

/// Print…'s way in (2026-11-17, `NotePrintAppModel.swift`): the open note handed to the print UI as
/// one PDF named after it, made off the main actor, a second Print… meanwhile doing nothing, the
/// note's ink going with it, nothing for an empty note; and the menus. A recorder stands in for
/// the system's print UI: no test shows a print dialog or runs a print operation. Temp libraries only.
@MainActor
final class NotePrintAppTests: XCTestCase {
    private var windows: [NSWindow] = []
    private var folders: [URL] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ec-print-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folders.append(url)
        return url
    }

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

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    private func makeModel(_ notes: [String: String]) async throws -> AppModel {
        let root = try temporaryDirectory()
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        for (path, text) in notes {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let suite = "ec-print-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") },
                             journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") }, scopeDefaults: defaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == notes.count }
        return model
    }

    /// Print… on the open note: one PDF handed to the print UI, named after the note, made off
    /// the main actor; a second Print… while it is being made does nothing. The pages are the
    /// paper the print system gives.
    func testPrintHandsOverOnePDFNamedAfterTheNoteMadeOffTheMainActor() async throws {
        let model = try await makeModel(["orchard.md": NotePrintTests.long(260), "empty.md": ""])
        let recorder = Recorder()
        let seen = Seen()
        model.printing.printer = recorder
        model.printing.paper = { .a4 }
        model.printing.makePDF = { job in
            seen.add(Thread.isMainThread)
            return try NotePrint.pdf(job)
        }
        model.selectedSheet = "orchard.md"
        try await until { model.openSheet?.path == "orchard.md" && model.canPrintCurrentNote }
        model.printCurrentNote()
        XCTAssertTrue(model.printing.isPreparing)
        model.printCurrentNote()
        await model.printing.waitForJob()
        XCTAssertEqual(seen.all, [false], "made once, off the main actor")
        XCTAssertEqual(recorder.jobs.count, 1, "one job")
        XCTAssertEqual(recorder.jobs.first?.name, "A long note")
        let pdf = try XCTUnwrap(recorder.jobs.first.flatMap { PDFDocument(data: $0.pdf) })
        XCTAssertGreaterThan(pdf.pageCount, 20)
        XCTAssertEqual(pdf.page(at: 0)?.bounds(for: .mediaBox).size, NotePrint.Paper.a4.size)
        XCTAssertFalse(model.printing.isPreparing)

        // The note's ink as the editor shows it goes with it: its handwriting and its markup.
        let manager = try XCTUnwrap(model.editor.markdownLayout)
        let layout = MarkupInkLayout(layout: manager, container: try XCTUnwrap(manager.textContainers.first))
        let paragraphs = HandwritingInk.paragraphs(model.editor.text)
        let sample = MarkupInkAnchoring.sampleInk(paragraphs: paragraphs, layout: layout)
        model.editor.handwriting = HandwritingLayer(controller: model.editor, ink: HandwritingInk.anchor(sample, paragraphs: paragraphs, layout: layout),
                                                    editable: false)
        model.editor.setMarkupInk(HandwritingInk.anchor(sample, paragraphs: paragraphs, layout: layout), source: nil)
        let job = try XCTUnwrap(model.currentNotePrintJob())
        XCTAssertEqual(job.ink.count, 2 * (model.editor.handwriting?.sources.count ?? 0))
        XCTAssertGreaterThan(job.ink.count, 0)
        XCTAssertEqual(job.typography, model.typography)

        // An empty note: nothing to print.
        model.selectedSheet = "empty.md"
        try await until { model.openSheet?.path == "empty.md" }
        XCTAssertFalse(model.canPrintCurrentNote)
        model.printCurrentNote()
        await model.printing.waitForJob()
        XCTAssertEqual(recorder.jobs.count, 1, "nothing more")
    }

    /// The menus: Print… in the note's “…” › Share on the Mac and on iOS (list rows' menus are the
    /// same menu); Print for Markup… stays the Mac's; ⌘P is Print's on both.
    func testTheMenusOfferPrintAndKeepPrintForMarkupOnTheMac() {
        XCTAssertEqual(NoteMenuPolicy.share(mac: true).map(\.title),
                       ["Share PDF…", "Send to Notion…", "Send to Personal OS", "Print…", "Print for Markup…", "Export…"])
        XCTAssertEqual(NoteMenuPolicy.share(mac: false).map(\.title), ["Share PDF…", "Send to Notion…", "Send to Personal OS", "Print…", "Export…"])
        XCTAssertEqual(AppShortcut.print.display, "⌘P")
        XCTAssertEqual(AppShortcut.print.menu, .file)
        XCTAssertFalse(AppShortcut.print.macOnly, "iPad and iPhone keyboards too")
    }
}
