import AppKit
import CoreText
import PDFKit
import PencilKit
import SwiftUI
import XCTest

/// Print all files in a project (`ProjectPrint`, `ProjectPrintAppModel`, `ProjectPrintSheet`,
/// 2026-11-30): collects Docs (My Doc, AI Doc, Highlights) and all printable Items (notes, Claude
/// Code notes, PDFs with saved Pencil annotations, pictures, plain-text files), reports skipped
/// links/unsupported files, combines selected items off the main actor into one print-ready PDF,
/// hands it to the injected `NotePrinting` / `NotePDFSharing` recorder (no real print dialog), and
/// renders light & dark offscreen snapshots. Temp libraries only.
@MainActor
final class ProjectPrintTests: XCTestCase {
    private var folders: [URL] = []
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private final class PrintRecorder: NotePrinting {
        var jobs: [(pdf: Data, name: String)] = []
        func present(_ pdf: Data, jobName: String) { jobs.append((pdf, jobName)) }
    }

    private final class ShareRecorder: NotePDFSharing {
        var presented: [(url: URL, title: String)] = []
        func present(_ url: URL, title: String) { presented.append((url, title)) }
    }

    private func until(_ condition: () -> Bool, timeout: Double = 6, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<Int(timeout / 0.01) {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for condition", file: file, line: line)
    }

    private static func makePDF(pages: [String]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for text in pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(box)
            context.textMatrix = .identity
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: CTFontCreateWithName("Helvetica" as CFString, 22, nil),
                .foregroundColor: CGColor(gray: 0, alpha: 1)
            ]))
            context.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func makePNG() throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 120,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 200, height: 120).fill()
        NSColor.black.setFill()
        NSRect(x: 40, y: 30, width: 120, height: 60).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func makeFixture() async throws -> (model: AppModel, root: URL, folder: String, pdfPath: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-proj-print-\(UUID().uuidString)")
        folders.append(root)
        let folder = "Projects/Olto"
        let files: [(String, Data)] = [
            ("Work/strategy.md", Data("# Strategy Note\n\nTarget margin is 42 percent.\n".utf8)),
            ("\(folder)/My Doc.md", Data("# Olto · My Doc\n\nShip the flagship scooter in Q3.\n".utf8)),
            ("\(folder)/AI Doc.md", Data("# Olto · AI Doc\n\n## Summary\n\nSynthesis confirms strong demand.\n".utf8)),
            ("\(folder)/Highlights.md", Data("# Olto · Highlights\n\n> [!excerpt]\n> Key battery quote.\n".utf8)),
            ("\(folder)/Claude Code/pricing.md", Data("# Pricing Research\n\nRetail price lands at $3,995.\n".utf8)),
            ("\(folder)/Deck.pdf", Self.makePDF(pages: ["Deck Page One Alpha", "Deck Page Two Beta"])),
            ("\(folder)/Diagram.png", try Self.makePNG()),
            ("\(folder)/bom.txt", Data("Frame, Battery, Controller\n".utf8)),
            ("\(folder)/audio.m4a", Data([0x00, 0x01, 0x02, 0x03])),
        ]
        for (rel, data) in files {
            let url = root.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try ProjectPageTests.writeProject(root, name: "Olto", entries: [
            ("Work/strategy.md", .notes),
            ("\(folder)/Deck.pdf", .files),
            ("\(folder)/Diagram.png", .files),
            ("\(folder)/bom.txt", .files),
            ("\(folder)/audio.m4a", .files),
            ("https://example.com/spec", .links),
        ])
        let support = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-support")
        folders.append(support)
        let model = AppModel(
            lock: AppLock(enabled: false),
            connectionURL: { _ in support.appendingPathComponent("c.json") },
            pinsURL: { _ in support.appendingPathComponent("p.json") },
            journalURL: { _ in support.appendingPathComponent("j.json") },
            claudeNotesURL: { _ in support.appendingPathComponent("claude.json") },
            draftsURL: { _ in support.appendingPathComponent("drafts") }
        )
        addTeardownBlock { @MainActor in model.libraryAI.cancel(); model.highlightNotes.cancelRetries() }
        await model.openLibrary(root, persist: false)
        await model.markup.waitForReload()
        try await until { model.project(folder) != nil && model.snapshot.sheets.count >= 1 }
        return (model, root, folder, "\(folder)/Deck.pdf")
    }

    // MARK: 1. Packet collection & combined PDF print

    func testPrintProjectCombinesDocsNotesMarkedPDFPictureAndTextAndSkipsUnprintable() async throws {
        let (model, root, folder, pdfPath) = try await makeFixture()
        let printer = PrintRecorder()
        let sharer = ShareRecorder()
        model.printing.printer = printer
        model.printing.paper = { .letter }
        model.pdfShare.sharer = sharer

        // Add a Pencil highlight/pen mark to Deck.pdf so we verify marked PDFs print with their ink.
        let deckURL = root.appendingPathComponent(pdfPath)
        let stroke = try XCTUnwrap(PDFPencilHighlight.markerStroke(
            pencilPoints: [CGPoint(x: 150, y: 170), CGPoint(x: 650, y: 170)]
        ))
        _ = await model.addPDFPencilHighlights([0: [stroke]], forFile: pdfPath, title: "Deck", url: deckURL)

        model.openProjectPrint(folder)
        let request = try XCTUnwrap(model.projectPrint)
        XCTAssertEqual(request.name, "Olto")

        // Docs first, then live printable items; link + m4a audio skipped.
        let titles = request.items.map(\.title)
        XCTAssertTrue(titles.contains(where: { $0.contains("My Doc") }), "\(titles)")
        XCTAssertTrue(titles.contains(where: { $0.contains("AI Doc") }), "\(titles)")
        XCTAssertTrue(titles.contains(where: { $0.contains("Highlights") }), "\(titles)")
        XCTAssertTrue(titles.contains("Strategy Note"), "\(titles)")
        XCTAssertTrue(titles.contains("Pricing Research"), "\(titles)")
        XCTAssertTrue(titles.contains(where: { $0.contains("Deck") }), "\(titles)")
        XCTAssertTrue(titles.contains(where: { $0.contains("Diagram") }), "\(titles)")
        XCTAssertTrue(titles.contains(where: { $0.contains("bom") }), "\(titles)")
        XCTAssertTrue(request.allReadySelected)
        XCTAssertEqual(request.items.first { $0.kind == .pdf }?.subtitle, "PDF · Marked")

        let skippedSummary = try XCTUnwrap(request.skippedSummary)
        XCTAssertTrue(skippedSummary.contains("1 web link"), skippedSummary)
        XCTAssertTrue(skippedSummary.contains("1 unsupported file"), skippedSummary)

        // Print all selected items into one combined PDF.
        model.startProjectPrint(request)
        await model.waitForProjectPrint()
        XCTAssertNil(model.projectPrint, "sheet dismisses cleanly after handing off to print UI")
        XCTAssertEqual(printer.jobs.count, 1)
        let job = try XCTUnwrap(printer.jobs.first)
        XCTAssertEqual(job.name, "Olto")

        let combined = try XCTUnwrap(PDFDocument(data: job.pdf))
        // 3 Docs + 1 Note + 1 Claude Code note + 2-page PDF + 1 PNG + 1 txt = at least 9 pages.
        XCTAssertGreaterThanOrEqual(combined.pageCount, 9)
        let fullText = combined.string ?? ""
        XCTAssertTrue(fullText.contains("Ship the flagship scooter"), "My Doc included")
        XCTAssertTrue(fullText.contains("Synthesis confirms strong demand"), "AI Doc included")
        XCTAssertTrue(fullText.contains("Key battery quote"), "Highlights included")
        XCTAssertTrue(fullText.contains("Target margin is 42 percent"), "Note included")
        XCTAssertTrue(fullText.contains("Retail price lands at $3,995"), "Claude Code note included")
        XCTAssertTrue(fullText.contains("Deck Page One Alpha"), "PDF page 1 included")
        XCTAssertTrue(fullText.contains("Deck Page Two Beta"), "PDF page 2 included")
        XCTAssertTrue(fullText.contains("Frame, Battery, Controller"), "Plain text file included")

        // Save PDF… / Share PDF… flow exports a subset when toggled.
        model.openProjectPrint(folder)
        let second = try XCTUnwrap(model.projectPrint)
        second.toggleAll()
        XCTAssertTrue(second.selectedItems.isEmpty)
        let firstItem = try XCTUnwrap(second.items.first)
        second.toggle(firstItem.id)
        XCTAssertEqual(second.selectedItems.count, 1)
        model.exportProjectPrintPDF(second)
        await model.waitForProjectPrint()
        XCTAssertEqual(sharer.presented.count, 1)
        let exportedURL = try XCTUnwrap(sharer.presented.first?.url)
        let exportedDoc = try XCTUnwrap(PDFDocument(url: exportedURL))
        XCTAssertEqual(exportedDoc.pageCount, 1, "only the single selected item was exported")
    }

    func testCorruptPDFIsSkippedWhileRemainingProjectFilesStillPrint() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-proj-print-bad-\(UUID().uuidString)")
        folders.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let badURL = root.appendingPathComponent("Broken.pdf")
        try Data("not a valid pdf".utf8).write(to: badURL)

        let items = [
            ProjectPrint.Item(
                id: "note:1", title: "Good Note", kind: .note, subtitle: "Note",
                payload: .markdown(text: "# Good Note\n\nEverything else still prints.\n", imageFolder: nil, ink: []),
                status: .ready, inkNotePath: nil
            ),
            ProjectPrint.Item(
                id: "pdf:bad", title: "Broken.pdf", kind: .pdf, subtitle: "PDF",
                payload: .pdf(url: badURL, marks: nil),
                status: .ready, inkNotePath: nil
            )
        ]
        let result = try await ProjectPrint.build(items: items, typography: .default, paper: .letter)
        XCTAssertEqual(result.includedCount, 1)
        XCTAssertEqual(result.pageCount, 1)
        XCTAssertEqual(result.failedItems, ["Broken.pdf"])
        let doc = try XCTUnwrap(PDFDocument(data: result.pdf))
        XCTAssertTrue((doc.string ?? "").contains("Everything else still prints."))
    }

    func testPrintCurrentViewRoutesProjectOverviewAndSinglePDF() async throws {
        let (model, _, folder, pdfPath) = try await makeFixture()
        let printer = PrintRecorder()
        model.printing.printer = printer

        // Viewing the project overview (no note open): ⌘P opens Print Project… sheet.
        model.openProject(folder)
        XCTAssertTrue(model.canPrintCurrentView)
        model.printCurrentView()
        XCTAssertEqual(model.projectPrint?.folder, folder)
        model.closeProjectPrint()

        // Viewing a single PDF in the project: ⌘P prints that PDF directly.
        let pdfItem = try XCTUnwrap(model.projectItems(folder).first { $0.target == pdfPath })
        model.openProjectItem(pdfItem)
        XCTAssertTrue(model.isViewingPDF)
        XCTAssertTrue(model.canPrintCurrentView)
        model.printCurrentView()
        await model.waitForProjectPrint()
        XCTAssertEqual(printer.jobs.count, 1)
        let pdf = try XCTUnwrap(printer.jobs.first.flatMap { PDFDocument(data: $0.pdf) })
        XCTAssertEqual(pdf.pageCount, 2)
    }

    func testLargeFoldedTranscriptRendersQuicklyWithoutLayoutLoop() async throws {
        // Regression for a 100k+ char collapsed meeting transcript: HiddenGlyphs must preserve
        // control characters (\n) in folded blocks so NSATSTypesetter never merges all folded lines
        // into a single >65k-glyph paragraph and loops on NSRangeException.
        let speakerLine = "> Speaker A: Reviewing the manufacturing schedule, tolerance targets, and next quarter milestones in full detail.\n"
        let transcript = String(repeating: speakerLine, count: 1_000) // ~108,000 chars (> 65,536 glyphs)
        let noteText = "# Weekly Ops Sync\n\nKey decision: ship the revised print flow today.\n\n\(MarkdownHighlighter.meetingTranscriptLabel)\n\n\(transcript)"
        let item = ProjectPrint.Item(
            id: "meeting:big",
            title: "Weekly Ops Sync",
            kind: .meeting,
            subtitle: "Meeting",
            payload: .markdown(text: noteText, imageFolder: nil, ink: []),
            status: .ready,
            inkNotePath: nil
        )
        let started = Date()
        let result = try await ProjectPrint.build(items: [item], typography: .default, paper: .letter)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 5.0 * testMachineScale, "Large folded transcript should lay out quickly without looping")
        XCTAssertEqual(result.includedCount, 1)
        XCTAssertTrue(result.failedItems.isEmpty)
        let doc = try XCTUnwrap(PDFDocument(data: result.pdf))
        XCTAssertEqual(doc.pageCount, 1, "Collapsed transcript should not add blank pages")
        let extracted = doc.string ?? ""
        XCTAssertTrue(extracted.contains("Weekly Ops Sync"))
        XCTAssertTrue(extracted.contains("ship the revised print flow today"))
    }

    func testMountedSheetWaitsForDismissalBeforePresentingPrintDialog() async throws {
        let (model, _, folder, _) = try await makeFixture()
        let printer = PrintRecorder()
        model.printing.printer = printer

        model.openProjectPrint(folder)
        let request = try XCTUnwrap(model.projectPrint)
        model.projectPrintSheetMounted = true

        model.startProjectPrint(request)
        await model.waitForProjectPrint()

        XCTAssertNil(model.projectPrint, "Sheet should dismiss once the combined PDF is ready")
        XCTAssertTrue(printer.jobs.isEmpty, "Print dialog must wait for onDismiss so sheets never stack")

        model.didDismissProjectPrint()
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(printer.jobs.count, 1, "Print dialog should present cleanly right after dismissal")
    }

    // MARK: 2. Offscreen Visual Snapshots (Light & Dark)

    func testProjectPrintSheetSnapshots() async throws {
        let (model, _, folder, _) = try await makeFixture()
        let request = model.makeProjectPrintRequest(folder)

        func render(_ req: ProjectPrintRequest, dark: Bool, name: String) throws {
            let view = ProjectPrintSheet(model: model, request: req)
                .environment(\.theme, .standard)
                .environment(\.solidGlass, true)
            let host = NSHostingView(rootView: view)
            let fitting = host.fittingSize
            let size = NSSize(width: 460, height: max(360, fitting.height))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            window.appearance = appearance
            window.contentView = host
            windows.append(window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
            let url = try EditorSnapshotTests.write(try XCTUnwrap(data), name: name)
            print("snapshot: \(url.path)")
        }

        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            try render(request, dark: dark, name: "project-print-sheet-\(mode)")
        }
        request.phase = .preparing(done: 4, total: request.items.count)
        try render(request, dark: false, name: "project-print-sheet-preparing-light")
    }
}
