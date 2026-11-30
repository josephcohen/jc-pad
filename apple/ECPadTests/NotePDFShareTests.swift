import AppKit
import PDFKit
import PencilKit
import XCTest

/// Share PDF… (2026-11-28): ordinary notes, Claude Code research notes (with tables & charts),
/// project Highlights pages, and project AI Docs rendered to clean light PDFs off the main actor
/// and handed to the system share sheet. Uses a recorder in place of `SystemNotePDFSharer` and
/// temporary libraries only.
@MainActor
final class NotePDFShareTests: XCTestCase {
    private var windows: [NSWindow] = []
    private var folders: [URL] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private final class Recorder: NotePDFSharing {
        var items: [(url: URL, title: String)] = []
        func present(_ url: URL, title: String) { items.append((url, title)) }
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []
        func add(_ value: Bool) { lock.withLock { values.append(value) } }
        var all: [Bool] { lock.withLock { values } }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ec-pdf-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folders.append(url)
        return url
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    private func makeLibrary(_ files: [String: Data]) async throws -> (AppModel, URL, URL) {
        let root = try temporaryDirectory()
        let library = root.appendingPathComponent("library"), support = root.appendingPathComponent("support")
        let exportBase = root.appendingPathComponent("exports")
        for (path, data) in files {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let suite = "ec-pdf-share-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") },
                             journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") }, scopeDefaults: defaults)
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        model.pdfShare.writePDF = { pdf, title in try NotePDFShare.write(pdf, title: title, in: exportBase) }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        windows.append(window)
        await model.openLibrary(library, persist: false)
        try await until { model.hasScannedLibrary }
        return (model, library, exportBase)
    }

    private func makePNG(size: CGSize, r: CGFloat = 0.15, g: CGFloat = 0.55, b: CGFloat = 0.35) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        let image = try XCTUnwrap(context.makeImage())
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    private func snapshot(_ page: PDFPage, name: String) throws {
        let box = page.bounds(for: .mediaBox)
        let scale: CGFloat = 2
        let width = Int(box.width * scale), height = Int(box.height * scale)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        let image = try XCTUnwrap(context.makeImage())
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let url = try EditorSnapshotTests.write(png, name: name)
        print("snapshot: \(url.path)")
    }

    // MARK: Filenames & temp storage

    func testFileNameSanitizationAndStaleExportPruning() throws {
        XCTAssertEqual(NotePDFShare.fileName(title: "Q4 / Market: Research\\Draft"), "Q4 - Market- Research-Draft.pdf")
        XCTAssertEqual(NotePDFShare.fileName(title: "   "), "Untitled.pdf")

        let base = try temporaryDirectory()
        let now = Date()
        let first = try NotePDFShare.write(Data("%PDF-1.4\n1".utf8), title: "Memo", in: base, now: now)
        let second = try NotePDFShare.write(Data("%PDF-1.4\n2".utf8), title: "Memo", in: base, now: now)
        XCTAssertEqual(first.lastPathComponent, "Memo.pdf")
        XCTAssertEqual(second.lastPathComponent, "Memo.pdf")
        XCTAssertNotEqual(first.deletingLastPathComponent(), second.deletingLastPathComponent(),
                          "two shares never overwrite each other's temp file")
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))

        // Age the first folder past staleAge; a third write prunes it while keeping the fresh one.
        let oldDate = now.addingTimeInterval(-(NotePDFShare.staleAge + 60))
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: first.deletingLastPathComponent().path)
        _ = try NotePDFShare.write(Data("%PDF-1.4\n3".utf8), title: "Memo", in: base, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path), "stale export pruned")
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path), "fresh export kept")
    }

    // MARK: Ordinary note (open & closed)

    func testShareOpenNoteRunsOffMainSingleFlightWithCleanCreator() async throws {
        let (model, _, _) = try await makeLibrary([
            "orchard.md": Data(NotePrintTests.typical.utf8),
            "empty.md": Data(),
        ])
        let recorder = Recorder()
        let seen = Seen()
        model.pdfShare.sharer = recorder
        model.pdfShare.paper = { .letter }
        model.pdfShare.makePDF = { job in
            seen.add(Thread.isMainThread)
            return try NotePrint.pdf(job)
        }

        model.selectedSheet = "orchard.md"
        try await until { model.openSheet?.path == "orchard.md" && model.canSharePDF }
        XCTAssertEqual(model.pdfShareTarget, .openNote)

        model.shareCurrentPDF()
        XCTAssertTrue(model.pdfShare.isPreparing)
        model.shareCurrentPDF()   // ignored while preparing
        await model.pdfShare.waitForJob()

        XCTAssertEqual(seen.all, [false], "PDF generated once, off the main actor")
        XCTAssertEqual(recorder.items.count, 1)
        let item = try XCTUnwrap(recorder.items.first)
        XCTAssertEqual(item.title, "Orchard report")
        XCTAssertEqual(item.url.lastPathComponent, "Orchard report.pdf")
        let pdf = try XCTUnwrap(PDFDocument(url: item.url))
        XCTAssertGreaterThanOrEqual(pdf.pageCount, 1)
        XCTAssertEqual(pdf.documentAttributes?[PDFDocumentAttribute.creatorAttribute] as? String, NotePrint.creator)
        XCTAssertFalse(MarkupExport.isAnnotatedExport(pdf), "clean note PDF is not tagged as an annotated copy")
        let text = try XCTUnwrap(pdf.string)
        XCTAssertTrue(text.contains("Orchard report"))
        XCTAssertTrue(text.contains("Pears"))
        XCTAssertFalse(text.contains("# "), "hidden Markdown stays hidden")
        XCTAssertFalse(model.pdfShare.isPreparing)

        // Empty note cannot be shared.
        model.selectedSheet = "empty.md"
        try await until { model.openSheet?.path == "empty.md" }
        XCTAssertNil(model.pdfShareTarget)
        XCTAssertFalse(model.canSharePDF)
        model.shareCurrentPDF()
        await model.pdfShare.waitForJob()
        XCTAssertEqual(recorder.items.count, 1)
    }

    // MARK: Research notes (Claude Code notes, AI Doc, Project Highlights)

    func testShareClaudeCodeResearchNoteClosedAndOpenWithChartAndTable() async throws {
        let research = """
        # Competitor Pricing Study

        Three competitors raised prices in **Q4 2026** while keeping entry tiers flat.

        ## Summary

        | Company | Entry | Pro | Change |
        | --- | --- | --- | --- |
        | Northwind | $19 | $49 | +12% |
        | Contoso | $25 | $59 | +8% |

        ![Price trend](charts/trend.png)

        > Pricing power held strongest among annual plans.
        """
        let chart = try makePNG(size: CGSize(width: 900, height: 450))
        let (model, _, _) = try await makeLibrary([
            "other.md": Data("# Scratchpad\n\nStill open.".utf8),
            "Projects/Pricing/project.md": Data("# Pricing\n".utf8),
            "Projects/Pricing/Claude Code/competitor-study.md": Data(research.utf8),
            "Projects/Pricing/Claude Code/charts/trend.png": chart,
        ])
        let recorder = Recorder()
        model.pdfShare.sharer = recorder
        model.pdfShare.paper = { .letter }

        model.selectedSheet = "other.md"
        try await until { model.openSheet?.path == "other.md" }

        let researchPath = "Projects/Pricing/Claude Code/competitor-study.md"
        XCTAssertTrue(model.canShareProjectDocumentPDF(researchPath))

        // Share directly from the project card without switching the open note.
        model.shareProjectDocumentPDF(researchPath)
        await model.pdfShare.waitForJob()

        XCTAssertEqual(model.openSheet?.path, "other.md", "sharing a non-open research note keeps the open note")
        let item = try XCTUnwrap(recorder.items.first)
        XCTAssertEqual(item.title, "Competitor Pricing Study")
        XCTAssertEqual(item.url.lastPathComponent, "Competitor Pricing Study.pdf")
        let pdf = try XCTUnwrap(PDFDocument(url: item.url))
        let text = try XCTUnwrap(pdf.string)
        XCTAssertTrue(text.contains("Competitor Pricing Study"))
        XCTAssertTrue(text.contains("Northwind"))
        XCTAssertTrue(text.contains("annual plans"))
        XCTAssertFalse(text.contains("**"))
        XCTAssertFalse(text.contains("# "))
        XCTAssertEqual(pdf.pageCount, 2, "table on page 1, chart and quote on page 2")
        try snapshot(try XCTUnwrap(pdf.page(at: 0)), name: "share-pdf-research-p1")
        try snapshot(try XCTUnwrap(pdf.page(at: 1)), name: "share-pdf-research-p2")

        // Now open the Claude Code research note and share via File › Share PDF… (`shareCurrentPDF`).
        model.openNote(researchPath)
        try await until { model.openSheet?.path == researchPath && model.canSharePDF }
        XCTAssertEqual(model.pdfShareTarget, .openNote)
        model.shareCurrentPDF()
        await model.pdfShare.waitForJob()
        XCTAssertEqual(recorder.items.count, 2)
        XCTAssertEqual(recorder.items[1].url.lastPathComponent, "Competitor Pricing Study.pdf")
    }

    func testShareProjectAIDocOpenAndClosedAndHighlightsPage() async throws {
        let aiDoc = """
        # Pricing — AI Doc

        Key finding: «annual plans held 94% retention» across all interviews.

        ## Open Questions

        - Should we bundle hardware support?
        """
        let highlights = """
        # Highlights: Pricing

        > Retention stayed above 90% after the adjustment.
        """
        let (model, _, _) = try await makeLibrary([
            "Projects/Pricing/project.md": Data("# Pricing\n".utf8),
            "Projects/Pricing/AI Doc.md": Data(aiDoc.utf8),
            "Projects/Pricing/Highlights.md": Data(highlights.utf8),
        ])
        let recorder = Recorder()
        model.pdfShare.sharer = recorder
        model.pdfShare.paper = { .letter }

        // 1. Share AI Doc from Docs row (not open).
        XCTAssertTrue(model.canShareProjectSynthesisPDF("Projects/Pricing"))
        model.shareProjectSynthesisPDF("Projects/Pricing")
        await model.pdfShare.waitForJob()
        let first = try XCTUnwrap(recorder.items.first)
        XCTAssertEqual(first.url.lastPathComponent, "Pricing · AI Doc.pdf")
        let aiPDF = try XCTUnwrap(PDFDocument(url: first.url))
        let aiText = try XCTUnwrap(aiPDF.string)
        XCTAssertTrue(aiText.contains("“annual plans held 94% retention”"), "legacy guillemets normalized like SynthesisPreview")
        XCTAssertFalse(aiText.contains("«"))

        // 2. Open AI Doc in detail and share via File › Share PDF… (`pdfShareTarget`).
        model.openProjectSynthesis("Projects/Pricing")
        XCTAssertEqual(model.pdfShareTarget, .synthesis(folder: "Projects/Pricing"))
        XCTAssertTrue(model.canSharePDF)
        model.shareCurrentPDF()
        await model.pdfShare.waitForJob()
        XCTAssertEqual(recorder.items.count, 2)
        XCTAssertEqual(recorder.items[1].url.lastPathComponent, "Pricing · AI Doc.pdf")

        // 3. Open Project Highlights page and verify its title is preserved (not "Untitled").
        model.openProjectHighlightsPage("Projects/Pricing")
        try await until { model.openSheet?.path == "Projects/Pricing/Highlights.md" && model.canSharePDF }
        XCTAssertEqual(model.currentNoteTitle(), "Highlights: Pricing")
        model.shareCurrentPDF()
        await model.pdfShare.waitForJob()
        XCTAssertEqual(recorder.items.count, 3)
        XCTAssertEqual(recorder.items[2].url.lastPathComponent, "Highlights- Pricing.pdf")
    }

    func testShareNonOpenNoteDoesNotSwitchEditorAndIncludesSavedHandwriting() async throws {
        let (model, _, _) = try await makeLibrary([
            "open.md": Data("# Open Note\n\nWorking here.".utf8),
            "target.md": Data("# Field Notes\n\nObservations from the site visit.".utf8),
        ])
        let recorder = Recorder()
        var capturedJobs: [NotePrint.Job] = []
        model.pdfShare.sharer = recorder
        model.pdfShare.paper = { .letter }
        model.pdfShare.makePDF = { job in
            return try NotePrint.pdf(job)
        }

        // Open target briefly to anchor a sample handwriting stroke and save it to disk, then switch to open.md.
        model.selectedSheet = "target.md"
        try await until { model.openSheet?.path == "target.md" }
        let manager = try XCTUnwrap(model.editor.markdownLayout)
        let layout = MarkupInkLayout(layout: manager, container: try XCTUnwrap(manager.textContainers.first))
        layout.ensureLayout()
        let paragraphs = HandwritingInk.paragraphs(model.editor.text)
        let sample = MarkupInkAnchoring.sampleInk(paragraphs: paragraphs, layout: layout)
        let anchored = HandwritingInk.anchor(sample, paragraphs: paragraphs, layout: layout)
        model.handwriting.save(path: "target.md", text: model.editor.text, width: 500, sources: anchored.sources)
        await model.handwriting.waitForWrites()

        model.selectedSheet = "open.md"
        try await until { model.openSheet?.path == "open.md" }

        let targetSheet = try XCTUnwrap(model.snapshot.sheets.first { $0.path == "target.md" })
        let box = LockBox()
        model.pdfShare.makePDF = { job in
            box.append(job)
            return try NotePrint.pdf(job)
        }

        model.shareNotePDF(targetSheet)
        await model.pdfShare.waitForJob()
        capturedJobs = box.jobs

        XCTAssertEqual(model.openSheet?.path, "open.md", "open note stays untouched")
        XCTAssertEqual(capturedJobs.count, 1)
        XCTAssertEqual(capturedJobs.first?.title, "Field Notes")
        XCTAssertFalse(capturedJobs.first?.ink.isEmpty ?? true, "saved handwriting thawed for non-open note")
        XCTAssertEqual(recorder.items.first?.url.lastPathComponent, "Field Notes.pdf")
    }

    // MARK: Menus, shortcut & artifact policy

    func testMenusShortcutAndArtifactPolicy() {
        XCTAssertEqual(NoteMenuPolicy.share(mac: true).first?.title, "Share PDF…")
        XCTAssertEqual(NoteMenuPolicy.share(mac: false).first?.title, "Share PDF…")
        XCTAssertEqual(AppShortcut.sharePDF.display, "⇧⌘P")
        XCTAssertEqual(AppShortcut.sharePDF.menu, .file)
        XCTAssertFalse(AppShortcut.sharePDF.macOnly)

        let liveNote = ProjectItem(type: .note, title: "Notes", target: "notes.md", subtitle: "")
        let liveResearch = ProjectItem(type: .claudeCode, title: "Study", target: "Projects/P/Claude Code/study.md", subtitle: "Claude Code")
        let missingNote = ProjectItem(type: .note, title: "Gone", target: "gone.md", subtitle: "", state: .missing)
        let link = ProjectItem(type: .link, title: "Site", target: "https://example.com", subtitle: "example.com")
        let pdfFile = ProjectItem(type: .file, title: "Deck", target: "Projects/P/deck.pdf", subtitle: "PDF")

        XCTAssertTrue(ProjectArtifact.sharesPDF(liveNote))
        XCTAssertTrue(ProjectArtifact.sharesPDF(liveResearch))
        XCTAssertFalse(ProjectArtifact.sharesPDF(missingNote))
        XCTAssertFalse(ProjectArtifact.sharesPDF(link))
        XCTAssertFalse(ProjectArtifact.sharesPDF(pdfFile))
    }

    private final class LockBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [NotePrint.Job] = []
        func append(_ job: NotePrint.Job) { lock.withLock { storage.append(job) } }
        var jobs: [NotePrint.Job] { lock.withLock { storage } }
    }
}
