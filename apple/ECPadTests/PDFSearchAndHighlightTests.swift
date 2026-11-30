import AppKit
import CoreText
import PaperKit
import PDFKit
import PencilKit
import SwiftUI
import XCTest

/// Search within PDFs (`PDFSearchController`, `PDFSearchBar`, `PDFSearchGeometry`,
/// `MarkupPagePictures.search`, `SearchablePDFView`) and Apple Pencil PDF highlight extraction
/// (`PDFPencilHighlight`, project `sourceFile` highlight routing, Vision OCR fallback for scanned
/// PDFs, autosave highlight extraction, and opening PDF highlights on macOS). Temp libraries only.
@MainActor
final class PDFSearchAndHighlightTests: XCTestCase {
    private var folders: [URL] = []
    private var windows: [NSWindow] = []

    override func tearDown() {
        for window in windows { window.close() }
        windows = []
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        folders = []
        super.tearDown()
    }

    private func until(_ condition: () -> Bool, timeout: Double = 6, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<Int(timeout / 0.01) {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for condition", file: file, line: line)
    }

    /// Creates a multi-page Letter PDF (612 × 792) with crisp Helvetica text at known y coordinates.
    static func textPDF(pages: [[String]]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for lines in pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(box)
            context.textMatrix = .identity
            var y: CGFloat = 700
            for text in lines {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                    .font: CTFontCreateWithName("Helvetica" as CFString, 20, nil),
                    .foregroundColor: CGColor(gray: 0, alpha: 1)
                ]))
                context.textPosition = CGPoint(x: 72, y: y)
                CTLineDraw(line, context)
                y -= 48
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// Creates a rasterized (image-only, zero selectable text layer) PDF page containing drawn words.
    static func scannedPDF(text: String) throws -> Data {
        let size = NSSize(width: 612, height: 792)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont(name: "Helvetica-Bold", size: 28) ?? NSFont.boldSystemFont(ofSize: 28),
                .foregroundColor: NSColor.black
            ]
            (text as NSString).draw(at: NSPoint(x: 72, y: 660), withAttributes: attrs)
            return true
        }
        let doc = PDFDocument()
        let page = try XCTUnwrap(PDFPage(image: image))
        doc.insert(page, at: 0)
        return try XCTUnwrap(doc.dataRepresentation())
    }

    private func makeModel(withProject name: String = "Olto", pdfName: String = "Specs.pdf",
                           pdfData: Data) async throws -> (model: AppModel, root: URL, pdfPath: String, projectFolder: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-pdf-feat-\(UUID().uuidString)")
        folders.append(root)
        let projectFolder = "Projects/\(name)"
        let pdfPath = "\(projectFolder)/\(pdfName)"
        let pdfURL = root.appendingPathComponent(pdfPath)
        try FileManager.default.createDirectory(at: pdfURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try pdfData.write(to: pdfURL)
        try ProjectPageTests.writeProject(root, name: name, entries: [(pdfPath, .files)])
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
        try await until { model.project(projectFolder) != nil }
        return (model, root, pdfPath, projectFolder)
    }

    // MARK: 1. PDF Search

    func testPDFSearchFindsMatchesAcrossPagesWrapsAndSurvivesDocumentSwap() throws {
        let data = Self.textPDF(pages: [
            ["Battery architecture overview", "The résumé lists battery metrics."],
            ["Thermal management summary"],
            ["Final BATTERY validation report"]
        ])
        let doc1 = try XCTUnwrap(PDFDocument(data: data))
        let search = PDFSearchController()
        search.debounce = .zero
        search.attach(document: doc1)
        search.present()

        // Case-insensitive match across pages 0 and 2.
        search.setQuery("battery", immediate: true)
        XCTAssertEqual(search.matchCount, 3)
        XCTAssertEqual(search.currentIndex, 0)
        XCTAssertEqual(search.currentPageIndex, 0)
        XCTAssertEqual(search.statusText, "1 of 3")

        search.next()
        XCTAssertEqual(search.currentIndex, 1)
        XCTAssertEqual(search.currentPageIndex, 0)
        XCTAssertEqual(search.statusText, "2 of 3")

        search.next()
        XCTAssertEqual(search.currentIndex, 2)
        XCTAssertEqual(search.currentPageIndex, 2)
        XCTAssertEqual(search.statusText, "3 of 3")

        // Wraps forward and backward.
        search.next()
        XCTAssertEqual(search.currentIndex, 0)
        search.previous()
        XCTAssertEqual(search.currentIndex, 2)
        XCTAssertEqual(search.currentPageIndex, 2)

        // Diacritic-insensitive search.
        search.setQuery("resume", immediate: true)
        XCTAssertEqual(search.matchCount, 1)
        XCTAssertEqual(search.statusText, "1 of 1")

        // No matches state.
        search.setQuery("nonexistent-xyz", immediate: true)
        XCTAssertEqual(search.matchCount, 0)
        XCTAssertEqual(search.statusText, "No matches")

        // Re-search "battery", step to match #2 (index 1), then swap to a fresh PDFDocument (simulating MarkedPDF swap).
        search.setQuery("battery", immediate: true)
        search.next()
        XCTAssertEqual(search.currentIndex, 1)
        let pdfView = SearchablePDFView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        pdfView.document = doc1
        pdfView.searchController = search
        search.apply(to: pdfView, navigate: true)
        XCTAssertEqual(pdfView.highlightedSelections?.count, 3)

        let doc2 = try XCTUnwrap(PDFDocument(data: data))
        pdfView.swapDocument(doc2)
        search.attach(document: doc2)
        search.apply(to: pdfView, navigate: false)
        XCTAssertEqual(search.matchCount, 3)
        XCTAssertEqual(search.currentIndex, 1, "active match index preserved across MarkedPDF swap")
        XCTAssertTrue(search.matches.first?.pages.first?.document === doc2, "selections rebound to new document")
        XCTAssertEqual(pdfView.highlightedSelections?.count, 3)

        // Dismiss clears highlights.
        search.dismiss()
        search.apply(to: pdfView, navigate: false)
        XCTAssertNil(pdfView.highlightedSelections)
    }

    func testPDFSearchGeometryAndMarkupPagePicturesSearch() async throws {
        let data = Self.textPDF(pages: [
            ["First page alpha target"],
            ["Second page beta target"]
        ])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-pdf-search-\(UUID().uuidString)")
        folders.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("Doc.pdf")
        try data.write(to: url)

        let openedPictures = await MarkupPagePictures.open(url)
        let pictures = try XCTUnwrap(openedPictures)
        let matches = await pictures.search("target")
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(matches.map(\.pageIndex), [0, 1])
        for match in matches {
            XCTAssertFalse(match.rects.isEmpty)
            let rect = try XCTUnwrap(match.rects.first)
            XCTAssertGreaterThan(rect.width, 20)
            XCTAssertGreaterThan(rect.height, 10)
            XCTAssertLessThan(rect.maxX, pictures.sizes[match.pageIndex].width)
            XCTAssertLessThan(rect.maxY, pictures.sizes[match.pageIndex].height)
        }

        // Rotation geometry check: pencilPoints <-> HighlightGeometry.pdfPoint round-trip for 0/90/180/270.
        let doc = try XCTUnwrap(PDFDocument(data: data))
        let page = try XCTUnwrap(doc.page(at: 0))
        let sample = CGPoint(x: 180, y: 520)
        for rotation in [0, 90, 180, 270] {
            page.rotation = rotation
            let display = MarkupExport.displaySize(of: page)
            let pencilSize = MarkupExport.pixelSize(forPoints: display)
            let converted = PDFPencilHighlight.pencilPoints([sample], on: page)
            let pt = try XCTUnwrap(converted.first)
            let back = HighlightGeometry.pdfPoint(
                HighlightGeometry.displayPoint(pt, pencilSize: pencilSize, displaySize: display),
                mediaBox: page.bounds(for: .mediaBox),
                rotation: rotation
            )
            XCTAssertEqual(back.x, sample.x, accuracy: 0.5, "rotation \(rotation)")
            XCTAssertEqual(back.y, sample.y, accuracy: 0.5, "rotation \(rotation)")
        }
    }

    func testSearchablePDFViewRespondsToFindPanelActions() throws {
        let data = Self.textPDF(pages: [["Alpha beta alpha"]])
        let doc = try XCTUnwrap(PDFDocument(data: data))
        let search = PDFSearchController()
        search.debounce = .zero
        search.attach(document: doc)
        let view = SearchablePDFView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        view.document = doc
        view.searchController = search

        let showItem = NSMenuItem(title: "Find", action: #selector(SearchablePDFView.performFindPanelAction(_:)), keyEquivalent: "f")
        showItem.tag = NSTextFinder.Action.showFindInterface.rawValue
        XCTAssertTrue(view.validateUserInterfaceItem(showItem))
        view.performFindPanelAction(showItem)
        XCTAssertTrue(search.isPresented)

        search.setQuery("alpha", immediate: true)
        XCTAssertEqual(search.currentIndex, 0)

        let nextItem = NSMenuItem(title: "Find Next", action: #selector(SearchablePDFView.performFindPanelAction(_:)), keyEquivalent: "g")
        nextItem.tag = NSTextFinder.Action.nextMatch.rawValue
        XCTAssertTrue(view.validateUserInterfaceItem(nextItem))
        view.performFindPanelAction(nextItem)
        XCTAssertEqual(search.currentIndex, 1)
    }

    // MARK: 2. Apple Pencil PDF Highlight Extraction & Project Routing

    func testDirectPencilHighlightOnProjectPDFExtractsAndAddsToProjectHighlights() async throws {
        let pdfData = Self.textPDF(pages: [
            ["Battery density reaches 320 Wh/kg in production.", "Secondary cooling line stays passive."]
        ])
        let (model, root, pdfPath, projectFolder) = try await makeModel(pdfData: pdfData)
        let pdfURL = root.appendingPathComponent(pdfPath)
        let doc = try XCTUnwrap(PDFDocument(data: pdfData))
        let page = try XCTUnwrap(doc.page(at: 0))

        // Locate the first line in PDF coordinates and simulate an Apple Pencil highlight stroke
        // slightly shifted vertically (+3 pt off center) to verify real-world Pencil tolerance.
        let lineSelection = try XCTUnwrap(doc.findString("Battery density reaches 320 Wh/kg in production.", withOptions: []).first)
        let lineBounds = lineSelection.bounds(for: page)
        let pdfStrokePoints = (0...16).map { i -> CGPoint in
            let t = CGFloat(i) / 16
            return CGPoint(x: lineBounds.minX + 2 + (lineBounds.width - 4) * t, y: lineBounds.midY + 3)
        }
        let pencilPts = PDFPencilHighlight.pencilPoints(pdfStrokePoints, on: page)
        let stroke = try XCTUnwrap(PDFPencilHighlight.markerStroke(pencilPoints: pencilPts))

        let added = await model.addPDFPencilHighlights([0: [stroke]], forFile: pdfPath, title: "Specs", url: pdfURL)
        XCTAssertNil(model.errorMessage, "errorMessage: \(model.errorMessage ?? "")")
        XCTAssertEqual(added, 1, "one passage extracted immediately; items=\(model.highlights.items.map(\.quote))")

        // 1. In HighlightsController / library Highlights page.
        let extracted = try XCTUnwrap(model.highlights.items.first { $0.quote.contains("Battery density") })
        XCTAssertTrue(extracted.isDocument)
        XCTAssertEqual(extracted.documentTitle, "Specs")
        XCTAssertEqual(extracted.page, 0)

        // 2. Routed into the project's Highlights groups, count, Highlights.md, and AI Doc (NOT Highlights/ folder).
        XCTAssertEqual(model.projectHighlightCount(projectFolder), 1)
        let groups = model.projectHighlightGroups(projectFolder)
        XCTAssertEqual(groups.map(\.item.target), [pdfPath])
        let synth = model.projectSynthesisHighlights(projectFolder)
        XCTAssertTrue(synth.contains { $0.quote.contains("Battery density") })

        let projectHighlightsURL = root.appendingPathComponent(ProjectHighlightsPage.path(projectFolder))
        try await until { FileManager.default.fileExists(atPath: projectHighlightsURL.path) }
        let pageText = try String(contentsOf: projectHighlightsURL, encoding: .utf8)
        XCTAssertTrue(pageText.contains("Battery density reaches 320 Wh/kg"), pageText)
        XCTAssertTrue(pageText.contains("p. 1"), pageText)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Highlights").path),
                       "project PDF highlights belong on the project's Highlights page, not in Highlights/")

        // 3. Visual highlight persisted in markup package so MarkedPDF displays it on the PDF viewer.
        XCTAssertTrue(model.fileHasMarkup(pdfPath))
        let marks = try XCTUnwrap(model.markup.marks(forFile: pdfPath))
        let markedData = await marks.data()
        XCTAssertNotNil(markedData)

        // 4. Opening the PDF highlight on macOS works and queues page/quote navigation.
        XCTAssertTrue(model.canOpenHighlight(extracted))
        model.openHighlight(extracted)
        XCTAssertEqual(model.projectPreview?.target, pdfPath)
        XCTAssertEqual(model.pendingPDFNavigation?.path, pdfPath)
        XCTAssertEqual(model.pendingPDFNavigation?.page, 0)
    }

    #if SDK27
    @available(macOS 27, *)
    func testDirectPencilHighlightPreservesExistingPaperKitShapes() async throws {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27") }
        let pdfData = Self.textPDF(pages: [["Key chassis stiffness target achieved."]])
        let (model, root, pdfPath, projectFolder) = try await makeModel(pdfData: pdfData)
        let pdfURL = root.appendingPathComponent(pdfPath)

        // First mark up the PDF with a Box shape (schema 2 .paper file).
        let package = try await model.markup.importPDF(from: pdfURL, title: "Specs", sourceFile: pdfPath)
        let session = MarkupPaperSession(package: package, model: model,
                                         defaults: UserDefaults(suiteName: "ec-pdf-shapes-\(UUID().uuidString)")!)
        session.autosaveDelay = .seconds(60)
        await session.load()
        session.settings.tool = .box
        XCTAssertTrue(session.drawShape(page: 0, from: CGPoint(x: 200, y: 600), to: CGPoint(x: 500, y: 800)))
        let savedResult = await session.save(highlights: false)
        let savedWithBox = try XCTUnwrap(savedResult)
        XCTAssertEqual(savedWithBox.schema, MarkupPackage.shapesSchema)

        // Now highlight directly with Pencil on PDFPreview.
        let doc = try XCTUnwrap(PDFDocument(data: pdfData))
        let page = try XCTUnwrap(doc.page(at: 0))
        let sel = try XCTUnwrap(doc.findString("Key chassis stiffness target achieved.", withOptions: []).first)
        let bounds = sel.bounds(for: page)
        let stroke = try XCTUnwrap(PDFPencilHighlight.markerStroke(
            pencilPoints: PDFPencilHighlight.pencilPoints([CGPoint(x: bounds.minX + 2, y: bounds.midY),
                                                           CGPoint(x: bounds.maxX - 2, y: bounds.midY)], on: page)
        ))
        let added = await model.addPDFPencilHighlights([0: [stroke]], forFile: pdfPath, title: "Specs", url: pdfURL)
        XCTAssertEqual(added, 1)
        XCTAssertEqual(model.projectHighlightCount(projectFolder), 1)

        // Verify the Box shape survived intact in .paper alongside the new highlighter stroke.
        let latest = model.markup.latest(savedWithBox)
        let paperData = try XCTUnwrap(model.markup.savedPapers(latest)[0])
        let paper = try PaperMarkup(dataRepresentation: paperData)
        XCTAssertTrue(MarkupPaper.hasShapes(paper), "existing PaperKit shape must survive direct Pencil highlight")
        XCTAssertEqual(paper.subelements.strokes.count, 1)
    }
    #endif

    #if SDK27
    @available(macOS 27, *)
    func testMarkupPaperSessionAutosaveExtractsHighlighterStrokesImmediately() async throws {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { throw XCTSkip("macOS 27") }
        let pdfData = Self.textPDF(pages: [["Instant extraction on pause works cleanly."]])
        let (model, root, pdfPath, projectFolder) = try await makeModel(pdfData: pdfData)
        let pdfURL = root.appendingPathComponent(pdfPath)

        let package = try await model.markup.importPDF(from: pdfURL, title: "Specs", sourceFile: pdfPath)
        let session = MarkupPaperSession(package: package, model: model,
                                         defaults: UserDefaults(suiteName: "ec-pdf-auto-\(UUID().uuidString)")!)
        session.autosaveDelay = .milliseconds(50)
        await session.load()

        let doc = try XCTUnwrap(PDFDocument(data: pdfData))
        let page = try XCTUnwrap(doc.page(at: 0))
        let sel = try XCTUnwrap(doc.findString("Instant extraction on pause works cleanly.", withOptions: []).first)
        let bounds = sel.bounds(for: page)
        let stroke = try XCTUnwrap(PDFPencilHighlight.markerStroke(
            pencilPoints: PDFPencilHighlight.pencilPoints([CGPoint(x: bounds.minX + 2, y: bounds.midY),
                                                           CGPoint(x: bounds.maxX - 2, y: bounds.midY)], on: page)
        ))
        var pageMarkup = session.markups[0]
        pageMarkup.subelements.append(stroke)
        session.change(page: 0, to: pageMarkup, actionName: "Highlighter")

        // Without tapping Done, autosave alone extracts the highlight into Highlights and the project!
        try await until { model.projectHighlightCount(projectFolder) == 1 }
        XCTAssertTrue(model.highlights.items.contains { $0.quote.contains("Instant extraction") })
    }
    #endif

    func testScannedImageOnlyPDFExtractsHighlightViaVisionOCR() throws {
        let pdfData = try Self.scannedPDF(text: "SOLAR CAPACITY DOUBLED")
        let doc = try XCTUnwrap(PDFDocument(data: pdfData))
        let page = try XCTUnwrap(doc.page(at: 0))
        XCTAssertTrue((page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "confirm image-only PDF has no text layer")

        // Highlight across y ≈ 675 in PDF space (where the 28 pt text was drawn at y: 660).
        let pdfPts = (0...12).map { CGPoint(x: 68 + CGFloat($0) * 34, y: 675) }
        let pencilPts = PDFPencilHighlight.pencilPoints(pdfPts, on: page)
        let stroke = try XCTUnwrap(PDFPencilHighlight.markerStroke(pencilPoints: pencilPts, width: 40))
        let marks = HighlightStroke.markers(in: PKDrawing(strokes: [stroke]))
        let pkg = MarkupPackage.document(id: "ocr-doc-1", title: "Scanned Deck")

        let extracted = HighlightExtractor.extract(package: pkg, pdf: doc, strokes: [0: marks], created: Date())
        let combined = extracted.map(\.quote).joined(separator: " ").uppercased()
        XCTAssertTrue(combined.contains("SOLAR") && combined.contains("CAPACITY"), "OCR extracted: \(extracted.map(\.quote))")
    }

    // MARK: 3. Offscreen Visual Snapshots (Light & Dark)

    func testPDFSearchBarSnapshots() throws {
        let doc = try XCTUnwrap(PDFDocument(data: Self.textPDF(pages: [["Battery pack one", "Battery pack two"]])))

        func render(_ view: some View, size: CGSize, dark: Bool, name: String) throws {
            let host = NSHostingView(rootView: view
                .environment(\.theme, .standard)
                .environment(\.solidGlass, true)
                .padding(16)
                .frame(width: size.width, height: size.height)
                .background(Theme.standard.drawerBg.color))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            window.appearance = appearance
            window.contentView = host
            windows.append(window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                data = rep.representation(using: .png, properties: [:])
            }
            let url = try EditorSnapshotTests.write(try XCTUnwrap(data), name: name)
            print("snapshot: \(url.path)")
        }

        let matched = PDFSearchController()
        matched.debounce = .zero
        matched.attach(document: doc)
        matched.present(seed: "battery")

        let empty = PDFSearchController()
        empty.debounce = .zero
        empty.attach(document: doc)
        empty.present(seed: "unicorn")

        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            try render(PDFSearchBar(controller: matched), size: CGSize(width: 440, height: 84), dark: dark,
                       name: "pdf-search-bar-matched-\(mode)")
            try render(PDFSearchBar(controller: empty), size: CGSize(width: 340, height: 84), dark: dark,
                       name: "pdf-search-bar-empty-\(mode)")
        }
    }
}
