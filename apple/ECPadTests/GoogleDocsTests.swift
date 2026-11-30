import XCTest

/// A Google Doc from its link in Import to Annotate: link parsing, private-Doc detection, cleaning
/// the Markdown export, the title, and the note it becomes, with a stubbed download (no network,
/// no Google account). The ids are made up.
@MainActor
final class GoogleDocsTests: XCTestCase {
    private let id = "1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"

    func testLinksParseToTheDocOrAreRejected() {
        let good = [
            "https://docs.google.com/document/d/\(id)/edit?tab=t.0",
            "https://docs.google.com/document/d/\(id)/edit?usp=sharing",
            "https://docs.google.com/document/d/\(id)/edit#heading=h.abc123",
            "https://docs.google.com/document/d/\(id)/edit?tab=t.qx1y2#heading=h.z",
            "https://docs.google.com/document/d/\(id)/view",
            "https://docs.google.com/document/d/\(id)/preview",
            "https://docs.google.com/document/d/\(id)",
            "https://docs.google.com/document/u/0/d/\(id)/edit",
            "https://docs.google.com/document/u/1/d/\(id)/edit?pli=1",
            "docs.google.com/document/d/\(id)/edit",
            "  https://DOCS.google.com/document/d/\(id)/edit  "
        ]
        for link in good { XCTAssertEqual(GoogleDocs.parse(link), .document(id), link) }
        XCTAssertEqual(GoogleDocs.parse("https://docs.google.com/document/d/e/2PACX-1vQabc123/pub"), .published)
        let bad = [
            "", "https://example.com/document/d/\(id)/edit",
            "https://docs.google.com/presentation/d/\(id)/edit",
            "https://docs.google.com/spreadsheets/d/\(id)/edit",
            "https://docs.google.com/document/d/short/edit",
            "https://docs.google.com/document/",
            "https://docs.google.com.evil.example/document/d/\(id)/edit",
            "https://www.notion.so/Field-Notes-0123456789abcdef0123456789abcdef",
            "not a link at all"
        ]
        for link in bad { XCTAssertEqual(GoogleDocs.parse(link), .other, link) }
        XCTAssertEqual(GoogleDocs.exportURL(documentID: id).absoluteString,
                       "https://docs.google.com/document/d/\(id)/export?format=md")
        XCTAssertEqual(GoogleDocs.editLink(documentID: id), "https://docs.google.com/document/d/\(id)/edit")
    }

    func testTheSheetRoutesEachLinkToItsOwnImporter() {
        XCTAssertEqual(AnnotateImport.linkKind("https://docs.google.com/document/d/\(id)/edit?tab=t.0"), .googleDoc)
        XCTAssertEqual(AnnotateImport.linkKind("https://docs.google.com/document/d/e/2PACX-1vQabc/pub"), .googleDoc,
                       "a published link goes to Docs, which explains it")
        XCTAssertEqual(AnnotateImport.linkKind("https://docs.google.com/presentation/d/\(id)/edit"), .googleSlides)
        XCTAssertEqual(AnnotateImport.linkKind("https://www.notion.so/acme/Field-Notes-0123456789abcdef0123456789abcdef?pvs=4"), .notion)
        XCTAssertEqual(AnnotateImport.linkKind("https://docs.google.com/spreadsheets/d/\(id)/edit"), .unsupported)
        XCTAssertEqual(AnnotateImport.linkKind("https://example.com/page"), .unsupported)
        XCTAssertEqual(AnnotateImportError.unsupportedLink.errorDescription,
                       "Paste a link to a Notion page, a Google Doc or a Google Slides deck, or choose a PDF.")
    }

    // MARK: - Cleaning

    /// Shaped like Google's export: escaped punctuation, `![][imageN]` with base64 definitions at
    /// the end, GFM tables.
    nonisolated private static let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    nonisolated static let export = """
    # Field Notes

    Birds arrived early this year\\. The first \\- a heron \\- came on 3/4\\.

    ## Observations

    1. First sighting at 6\\:30 \\(dawn\\)
    2. Second \\+ third

    * Bullet with **bold** and *italic* and [a link](https://example.com/a_b)
      * nested

    | Species | Count |
    | :---- | :---- |
    | Heron | 2 |
    | a \\| b | 1 |

    ![][image1]

    ![Map of the marsh][image2]

    ![Logo](https://example.com/logo.png)

    Price is \\$5 \\= cheap\\! Mail a\\_b@example\\.com, keep \\*stars\\* and \\=\\=marks\\=\\=

    \\# not a heading
    1\\. not a list
    \\- not a bullet
    \\> not a quote

    `code \\. span`

    ```
    fenced \\. code
    ```

    [image1]: <data:image/png;base64,\(GoogleDocsTests.pixel)>

    [image2]: <data:image/jpeg;base64,\(GoogleDocsTests.pixel)>
    """

    func testTheExportIsCleanedToOrdinaryMarkdown() {
        let note = GoogleDocs.note(markdown: Self.export, name: "Field Notes (draft)")
        XCTAssertEqual(note.title, "Field Notes", "the opening heading, not the file name")
        XCTAssertEqual(note.body, """
        Birds arrived early this year. The first - a heron - came on 3/4.

        ## Observations

        1. First sighting at 6:30 (dawn)
        2. Second + third

        * Bullet with **bold** and *italic* and [a link](https://example.com/a_b)
          * nested

        | Species | Count |
        | :---- | :---- |
        | Heron | 2 |
        | a \\| b | 1 |

        *Image*

        *Image: Map of the marsh*

        ![Logo](https://example.com/logo.png)

        Price is $5 = cheap! Mail a\\_b@example.com, keep \\*stars\\* and \\=\\=marks\\=\\=

        \\# not a heading
        1\\. not a list
        \\- not a bullet
        \\> not a quote

        `code \\. span`

        ```
        fenced \\. code
        ```
        """)
    }

    func testEmbeddedImagesLeaveNothingOfTheirData() {
        let base64 = String(repeating: "QUJDRA", count: 400_000)   // ~2.4 MB, as a photo exports
        let export = "Intro line\r\n\r\n![][image1]\r\n\r\nAfter\r\n\r\n[image1]: <data:image/png;base64,\(base64)>\r\n"
        let note = GoogleDocs.note(markdown: export, name: nil)
        XCTAssertEqual(note.body, "Intro line\n\n*Image*\n\nAfter")
        XCTAssertFalse(note.body.contains("base64"))
        XCTAssertEqual(GoogleDocs.clean("Text ![x](data:image/png;base64,\(Self.pixel)) more"), "Text *Image: x* more")
        XCTAssertEqual(GoogleDocs.clean("![][image9]"), "![][image9]", "a reference to a real URL is left alone")
    }

    func testTheTitleIsTheOpeningHeadingElseTheDocsNameElseGoogleDoc() {
        XCTAssertEqual(GoogleDocs.note(markdown: "# Q\\&A \\- **2026**\n\nBody", name: "Other"),
                       .init(title: "Q&A - 2026", body: "Body"))
        XCTAssertEqual(GoogleDocs.note(markdown: "Just text.\n\n## Later heading", name: "Q3 Plan"),
                       .init(title: "Q3 Plan", body: "Just text.\n\n## Later heading"),
                       "a heading further down isn't the Doc's title")
        XCTAssertEqual(GoogleDocs.note(markdown: "Just text.", name: nil).title, "Google Doc")
        XCTAssertEqual(GoogleDocs.note(markdown: "\n\n", name: nil).body, "")
    }

    // MARK: - Import with a stubbed download

    private var library: URL!
    private var downloads: URL!

    override func setUp() async throws {
        library = FileManager.default.temporaryDirectory.appendingPathComponent("ec-docs-library-\(UUID().uuidString)")
        downloads = FileManager.default.temporaryDirectory.appendingPathComponent("ec-docs-downloads-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: library)
        try? FileManager.default.removeItem(at: downloads)
    }

    private final class FakeExport: @unchecked Sendable {
        var requested: [URL] = []
        var files: [URL] = []
    }

    private func model(answer: @escaping @Sendable (URL, URL) throws -> GoogleSlides.Download) async -> (AppModel, FakeExport) {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("ec-docs-support-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: support) }
        let model = meetingAppModel(support: support, granola: GranolaController(ledgerURL: support.appendingPathComponent("granola.json")))
        let fake = FakeExport()
        let folder = downloads!
        model.docsTransport = { url in
            let file = folder.appendingPathComponent(UUID().uuidString)
            fake.requested.append(url)
            fake.files.append(file)
            return try answer(url, file)
        }
        model.slidesTransport = { _ in XCTFail("a Doc never goes to Slides"); throw URLError(.badURL) }
        await model.openLibrary(library, persist: false)
        XCTAssertTrue(model.isUsable)
        return (model, fake)
    }

    private func notes() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: library.path).filter { $0.hasSuffix(".md") }
    }

    private func importError(_ model: AppModel, _ link: String) async -> AnnotateImportError? {
        do { _ = try await model.importGoogleDoc(link: link); return nil }
        catch { return error as? AnnotateImportError }
    }

    nonisolated private static func markdown(_ text: String, _ file: URL, name: String? = "FieldNotes.md") throws -> GoogleSlides.Download {
        try Data(text.utf8).write(to: file)
        return .init(file: file, status: 200, finalURL: URL(string: "https://doc-0g-3o-docstext.googleusercontent.com/export/x"),
                     contentType: "text/x-markdown; charset=utf-8",
                     contentDisposition: name.map { "attachment; filename=\"\($0)\"; filename*=UTF-8''\($0)" })
    }

    func testADocBecomesAnUnfiledNoteThatOpens() async throws {
        let (model, fake) = await model { _, file in try Self.markdown(Self.export, file) }
        let link = "https://docs.google.com/document/d/\(id)/edit?tab=t.0"
        let path = try await model.importGoogleDoc(link: link)
        XCTAssertEqual(fake.requested, [GoogleDocs.exportURL(documentID: id)])
        XCTAssertEqual(path, "field-notes.md", "in Unfiled, named by the Doc's title")
        let text = try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
        let body = GoogleDocs.note(markdown: Self.export, name: nil).body
        XCTAssertEqual(text, "# Field Notes\n\n\(body)\n\nFrom Google Docs: [Field Notes](https://docs.google.com/document/d/\(id)/edit)\n")
        XCTAssertFalse(text.contains("base64"))
        XCTAssertEqual(model.openSheet?.path, path, "the note is open")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.files[0].path), "the download is removed")

        // The sheet closes onto the open note: nothing else opens.
        model.showAnnotateImport = true
        model.finishAnnotateImport(.openNote)
        XCTAssertFalse(model.showAnnotateImport)
        model.annotateImportDismissed()
        XCTAssertNil(model.markup.selected)
        XCTAssertEqual(model.openSheet?.path, path)

        // A second import of the same Doc is a second note, never an overwrite.
        let again = try await model.importGoogleDoc(link: link)
        XCTAssertNotEqual(again, path)
    }

    func testADocWithoutAHeadingIsTitledByItsName() async throws {
        let (model, _) = await model { _, file in try Self.markdown("Plain opening.\n\nMore\\.", file, name: "Q3%20Plan.md") }
        let path = try await model.importGoogleDoc(link: "https://docs.google.com/document/u/0/d/\(id)/view")
        let text = try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
        XCTAssertEqual(text, "# Q3 Plan\n\nPlain opening.\n\nMore.\n\nFrom Google Docs: [Q3 Plan](https://docs.google.com/document/d/\(id)/edit)\n")
    }

    func testAPrivateDocSaysHowToShareIt() async throws {
        let cases: [(Int, String?, String, String)] = [
            (403, nil, "text/html", "<html>Forbidden</html>"),
            (401, nil, "text/html", ""),
            (404, nil, "text/html; charset=utf-8", "<!DOCTYPE html><html lang=\"en\">"),
            // A sign-in page answers 200 with HTML after the redirect.
            (200, "https://accounts.google.com/v3/signin/identifier?continue=x", "text/html", "<!doctype html><html>"),
            // HTML that claims to be Markdown is still a sign-in page.
            (200, "https://docs.google.com/document/d/x/export?format=md", "text/x-markdown", "\n  <!DOCTYPE html>\n<html>"),
            (200, "https://docs.google.com/document/d/x/export?format=md", "text/html; charset=utf-8", "Sign in")
        ]
        for (status, final, type, body) in cases {
            let (model, fake) = await model { _, file in
                try Data(body.utf8).write(to: file)
                return .init(file: file, status: status, finalURL: final.flatMap(URL.init(string:)), contentType: type)
            }
            let error = await importError(model, "https://docs.google.com/document/d/\(id)/edit")
            XCTAssertEqual(error, .docNotShared, "\(status) \(final ?? "") \(type)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: fake.files[0].path))
            XCTAssertEqual(try notes(), [], "nothing imported")
        }
        XCTAssertEqual(AnnotateImportError.docNotShared.errorDescription,
                       "EC Pad can't open that Doc. In Google Docs, set Share to “Anyone with the link”, then paste the link again.")
    }

    func testOfflinePublishedEmptyAndFailedExportsSayWhatHappened() async throws {
        let (offline, _) = await model { _, _ in throw URLError(.notConnectedToInternet) }
        let notConnected = await importError(offline, "https://docs.google.com/document/d/\(id)/edit")
        XCTAssertEqual(notConnected, .offline)

        let (model, fake) = await model { _, _ in XCTFail("no request"); throw URLError(.badURL) }
        let published = await importError(model, "https://docs.google.com/document/d/e/2PACX-1vQabc/pub")
        XCTAssertEqual(published, .docPublished)
        let other = await importError(model, "https://example.com/doc")
        XCTAssertEqual(other, .unsupportedLink)
        XCTAssertTrue(fake.requested.isEmpty)

        let (failing, _) = await self.model { _, file in
            try Data().write(to: file)
            return .init(file: file, status: 500, finalURL: nil)
        }
        let server = await importError(failing, "https://docs.google.com/document/d/\(id)/edit")
        XCTAssertEqual(server, .docFailed)

        let (empty, _) = await self.model { _, file in try Self.markdown("\n\n[image1]: <data:image/png;base64,\(Self.pixel)>\n", file) }
        let nothing = await importError(empty, "https://docs.google.com/document/d/\(id)/edit")
        XCTAssertEqual(nothing, .emptyDoc)
        XCTAssertEqual(try notes(), [])
    }
}
