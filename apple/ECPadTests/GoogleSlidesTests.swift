import XCTest

/// Google Slides in Import to Annotate: link parsing, the export's title, and the import with a
/// stubbed download (no network, no Google account).
@MainActor
final class GoogleSlidesTests: XCTestCase {
    private let id = "1jnTELD4Vi1UyFxsaXxmgU_q-_P60e7G_nEZPgBl0nL4"

    func testLinksParseToTheDeckOrAreRejected() {
        let good = [
            "https://docs.google.com/presentation/d/\(id)/edit#slide=id.p",
            "https://docs.google.com/presentation/d/\(id)/edit?usp=sharing",
            "https://docs.google.com/presentation/d/\(id)/view",
            "https://docs.google.com/presentation/d/\(id)/pub?start=false&loop=false",
            "https://docs.google.com/presentation/d/\(id)/present",
            "https://docs.google.com/presentation/d/\(id)",
            "https://docs.google.com/presentation/u/0/d/\(id)/edit",
            "https://docs.google.com/presentation/u/1/d/\(id)/edit?pli=1#slide=id.g1",
            "docs.google.com/presentation/d/\(id)/edit",
            "  https://DOCS.google.com/presentation/d/\(id)/edit  ",
            "https://docs.google.com/presentation/d/1-sOstvLX7fGCdRdi_qPMa7h5YNHrXGYY/edit"
        ]
        for link in good {
            let expected = link.contains("1-sOst") ? "1-sOstvLX7fGCdRdi_qPMa7h5YNHrXGYY" : id
            XCTAssertEqual(GoogleSlides.parse(link), .deck(expected), link)
        }
        XCTAssertEqual(GoogleSlides.parse("https://docs.google.com/presentation/d/e/2PACX-1vQabc123/pub?start=false"), .published)
        let bad = [
            "", "https://example.com/presentation/d/\(id)/edit",
            "https://docs.google.com/document/d/\(id)/edit",
            "https://docs.google.com/spreadsheets/d/\(id)/edit",
            "https://docs.google.com/presentation/d/short/edit",
            "https://docs.google.com/presentation/",
            "https://docs.google.com.evil.example/presentation/d/\(id)/edit",
            "https://www.notion.so/Field-Notes-0123456789abcdef0123456789abcdef",
            "not a link at all"
        ]
        for link in bad { XCTAssertEqual(GoogleSlides.parse(link), .other, link) }
        XCTAssertEqual(GoogleSlides.exportURL(deckID: id).absoluteString,
                       "https://docs.google.com/presentation/d/\(id)/export/pdf")
    }

    func testTheSheetRoutesALinkByWhatItIs() {
        XCTAssertEqual(AnnotateImport.linkKind("https://docs.google.com/presentation/d/\(id)/edit"), .googleSlides)
        XCTAssertEqual(AnnotateImport.linkKind("https://docs.google.com/presentation/d/e/2PACX-1vQabc/pub"), .googleSlides,
                       "a published link goes to Slides, which explains it")
        XCTAssertEqual(AnnotateImport.linkKind("https://www.notion.so/acme/Field-Notes-0123456789abcdef0123456789abcdef?pvs=4"), .notion)
        XCTAssertEqual(AnnotateImport.linkKind("https://example.com/page"), .unsupported)
        XCTAssertEqual(AnnotateImport.linkKind("https://docs.google.com/document/d/\(id)/edit"), .googleDoc)
    }

    func testTheTitleComesFromTheExportsFileName() {
        XCTAssertEqual(GoogleSlides.title(contentDisposition:
            "attachment; filename=\"PresentationTemplate-Final.pdf\"; filename*=UTF-8''Presentation%20Template%20-%20Final.pdf"),
                       "Presentation Template - Final")
        XCTAssertEqual(GoogleSlides.title(contentDisposition: "attachment; filename=\"Quarterly Review.PDF\""), "Quarterly Review")
        XCTAssertEqual(GoogleSlides.title(contentDisposition:
            "attachment; filename*=UTF-8''FGST0019%20Red%20Aesthetics.pptx.pdf"), "FGST0019 Red Aesthetics")
        XCTAssertEqual(GoogleSlides.title(contentDisposition: nil), "Google Slides")
        XCTAssertEqual(GoogleSlides.title(contentDisposition: "attachment"), "Google Slides")
        XCTAssertEqual(GoogleSlides.title(contentDisposition: "attachment; filename=\".pdf\""), "Google Slides")
    }

    // MARK: - Import with a stubbed download

    private var library: URL!
    private var downloads: URL!

    override func setUp() async throws {
        library = FileManager.default.temporaryDirectory.appendingPathComponent("ec-slides-library-\(UUID().uuidString)")
        downloads = FileManager.default.temporaryDirectory.appendingPathComponent("ec-slides-downloads-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: library)
        try? FileManager.default.removeItem(at: downloads)
    }

    /// Records the URLs asked for and answers with `body` written to a fresh file.
    private final class FakeExport: @unchecked Sendable {
        var requested: [URL] = []
        var files: [URL] = []
    }

    private func model(answer: @escaping @Sendable (URL, URL) throws -> GoogleSlides.Download) async -> (AppModel, FakeExport) {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("ec-slides-support-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: support) }
        let model = meetingAppModel(support: support, granola: GranolaController(ledgerURL: support.appendingPathComponent("granola.json")))
        let fake = FakeExport()
        let folder = downloads!
        model.slidesTransport = { url in
            let file = folder.appendingPathComponent(UUID().uuidString)
            fake.requested.append(url)
            fake.files.append(file)
            return try answer(url, file)
        }
        await model.openLibrary(library, persist: false)
        XCTAssertTrue(model.isUsable)
        return (model, fake)
    }

    private func importError(_ model: AppModel, _ link: String) async -> AnnotateImportError? {
        do { _ = try await model.importGoogleSlides(link: link); return nil }
        catch { return error as? AnnotateImportError }
    }

    func testAPDFExportBecomesADocumentWithItsTitleAndSourceLink() async throws {
        let pdf = MarkupTests.pdfData(pages: 3)
        let (model, fake) = await model { url, file in
            try pdf.write(to: file)
            return .init(file: file, status: 200, finalURL: URL(string: "https://doc-0o-a0-slides.googleusercontent.com/export/x"),
                         contentType: "application/pdf",
                         contentDisposition: "attachment; filename=\"Q3Plan.pdf\"; filename*=UTF-8''Q3%20Plan.pdf")
        }
        let link = "https://docs.google.com/presentation/d/\(id)/edit#slide=id.p"
        let package = try await model.importGoogleSlides(link: link)
        XCTAssertEqual(fake.requested, [GoogleSlides.exportURL(deckID: id)])
        XCTAssertTrue(package.isDocument)
        XCTAssertEqual(package.title, "Q3 Plan")
        XCTAssertEqual(package.sourceURL, link)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.files[0].path), "the download is removed")
        let stored = try XCTUnwrap(model.markup.pdfURL(package))
        XCTAssertEqual(try Data(contentsOf: stored), pdf, "the deck's own pages")
        await model.markup.waitForReload()
        XCTAssertEqual(model.markup.packages.map(\.id), [package.id])
    }

    func testAPrivateDeckSaysHowToShareIt() async throws {
        let cases: [(Int, String?, Data)] = [
            (403, nil, Data("<html>Forbidden</html>".utf8)),
            (401, nil, Data()),
            (404, nil, Data("<html>Not found</html>".utf8)),
            // A sign-in page answers 200 with HTML after the redirect.
            (200, "https://accounts.google.com/v3/signin/identifier?continue=x", Data("<!doctype html><html>".utf8)),
            // HTML that claims to be a PDF is still not one.
            (200, "https://docs.google.com/presentation/d/x/export/pdf", Data("<!doctype html>".utf8))
        ]
        for (status, final, body) in cases {
            let (model, fake) = await model { _, file in
                try body.write(to: file)
                return .init(file: file, status: status, finalURL: final.flatMap(URL.init(string:)),
                             contentType: status == 200 && final?.contains("export") == true ? "application/pdf" : "text/html")
            }
            let error = await importError(model, "https://docs.google.com/presentation/d/\(id)/edit")
            XCTAssertEqual(error, .slidesNotShared, "\(status) \(final ?? "")")
            XCTAssertFalse(FileManager.default.fileExists(atPath: fake.files[0].path))
            await model.markup.waitForReload()
            XCTAssertTrue(model.markup.packages.isEmpty, "nothing imported")
        }
        XCTAssertEqual(AnnotateImportError.slidesNotShared.errorDescription,
                       "EC Pad can't open that deck. In Google Slides, set Share to “Anyone with the link”, or use File › Download › PDF and choose the file here.")
    }

    func testOfflinePublishedAndOtherLinksSayWhatHappened() async throws {
        let (offline, _) = await model { _, _ in throw URLError(.notConnectedToInternet) }
        let error = await importError(offline, "https://docs.google.com/presentation/d/\(id)/edit")
        XCTAssertEqual(error, .offline)
        XCTAssertEqual(AnnotateImportError.offline.errorDescription,
                       "EC Pad couldn't connect. Check your internet connection and try again.")
        XCTAssertFalse(AnnotateImportError.offline.errorDescription!.contains("Notion"), "right for both links")

        let (model, fake) = await model { _, _ in XCTFail("no request"); throw URLError(.badURL) }
        let published = await importError(model, "https://docs.google.com/presentation/d/e/2PACX-1vQabc/pub")
        XCTAssertEqual(published, .slidesPublished)
        let other = await importError(model, "https://example.com/deck")
        XCTAssertEqual(other, .unsupportedLink)
        XCTAssertTrue(fake.requested.isEmpty)

        let (failing, _) = await self.model { _, file in
            try Data().write(to: file)
            return .init(file: file, status: 500, finalURL: nil)
        }
        let server = await importError(failing, "https://docs.google.com/presentation/d/\(id)/edit")
        XCTAssertEqual(server, .slidesFailed)
    }
}
