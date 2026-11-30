import AppKit
import SwiftUI
import XCTest

/// A Google Doc (2026-11-12) or a Notion page (2026-11-13) given to a project: Add Link…, the box and
/// a link dropped on a project import it as a note listed in the project (no link item, no page
/// read, no summary); one that can't be imported stays a link item saying why; Import as Note on its
/// link item already in a project; Sheets and Slides links are never read as pages. Stubbed
/// downloads, Notion answers and pages (no network, no Google or Notion account), a fake reading
/// model, temp libraries only; the ids are made up.
@MainActor
final class ProjectLinkImportTests: XCTestCase {
    private let docID = "1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"
    private var docLink: String { "https://docs.google.com/document/d/\(docID)/edit?tab=t.0" }
    private var editLink: String { "https://docs.google.com/document/d/\(docID)/edit" }
    private var sheetsLink: String { "https://docs.google.com/spreadsheets/d/\(docID)/edit#gid=0" }
    private var slidesLink: String { "https://docs.google.com/presentation/u/0/d/\(docID)/edit" }
    private let otherLink = "https://example.com/q3"
    private let deal = "Projects/Deal"
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-project-doc-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    // MARK: - Recognising Google's links

    func testGoogleLinksAreKnownByHostAndPath() {
        XCTAssertEqual(GoogleWorkspaceLink(docLink), .document)
        XCTAssertEqual(GoogleWorkspaceLink("https://docs.google.com/document/d/e/2PACX-1vQabc123/pub"), .document,
                       "a published Doc is still a Doc link: its import says to use Share › Copy link")
        XCTAssertEqual(GoogleWorkspaceLink(sheetsLink), .spreadsheet)
        XCTAssertEqual(GoogleWorkspaceLink(slidesLink), .presentation)
        for other in [otherLink, "https://docs.google.com/forms/d/\(docID)/edit", "https://drive.google.com/file/d/\(docID)/view",
                      "https://docs.google.com.evil.example/document/d/\(docID)/edit", "https://example.com/document/d/\(docID)/edit"] {
            XCTAssertNil(GoogleWorkspaceLink(other), other)
        }
        XCTAssertEqual(GoogleWorkspaceLink.plainTitle("Garden Plan - Google Docs"), "Garden Plan")
        XCTAssertEqual(GoogleWorkspaceLink.plainTitle("Budget – Google Sheets"), "Budget")
        XCTAssertEqual(GoogleWorkspaceLink.plainTitle("Pitch - Google Slides"), "Pitch")
        XCTAssertEqual(GoogleWorkspaceLink.plainTitle(" - Google Docs"), " - Google Docs", "never empty")
        XCTAssertEqual(GoogleWorkspaceLink.plainTitle("Notes on Google Docs"), "Notes on Google Docs")
    }

    // MARK: - Add Link… with a Doc

    func testADocAddedToAProjectBecomesANoteListedThereAndShown() async throws {
        let (model, fake, spy) = try await makeModel()
        model.openProject(deal)
        model.addWebLink(folder: deal, urlString: "  \(docLink) ")
        XCTAssertEqual(model.projectFileStatus[deal], "Downloading the Doc…", "the import's own words, on the project's line")
        XCTAssertTrue(model.isImportingProjectDoc(folder: deal, link: docLink))
        await model.webTitleTask?.value

        let path = "Inbox/field-notes.md"
        XCTAssertEqual(fake.requested, [GoogleDocs.exportURL(documentID: docID)])
        let text = try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
        let body = GoogleDocs.note(markdown: GoogleDocsTests.export, name: nil).body
        XCTAssertEqual(text, "# Field Notes\n\n\(body)\n\nFrom Google Docs: [Field Notes](\(editLink))\n",
                       "where a project's new notes go (the top-level Inbox folder), titled and ending like every import")
        XCTAssertTrue(model.isInProject(path, deal), "listed like a new project note")
        let entry = try XCTUnwrap(model.project(deal)?.entries.first { $0.target == path })
        XCTAssertEqual(entry.type, .note)
        XCTAssertEqual(entry.section, .notes, "the default kind rules")
        XCTAssertEqual(entry.title, "Field Notes")
        XCTAssertFalse(model.project(deal)?.entries.contains { $0.type == .link } == true, "no link item for it")
        XCTAssertFalse(try projectText().contains("docs.google.com"))
        XCTAssertEqual(spy.fetches, 0, "Google's page is never read")
        XCTAssertEqual(spy.summaries, 0, "no summary request")
        XCTAssertEqual(model.openSheet?.path, path, "shown like a new project note")
        XCTAssertEqual(model.scope, .project(deal), "the project stays the list")
        XCTAssertEqual(model.projectFileStatus[deal], "Added Field Notes")
        XCTAssertFalse(model.isImportingProjectDoc(folder: deal, link: docLink))
        XCTAssertNil(model.errorMessage)

        // Added again later: a fresh one-way copy beside the first.
        model.addWebLink(folder: deal, urlString: docLink)
        await model.webTitleTask?.value
        let copies = try noteFiles().filter { $0.hasPrefix("Inbox/field-notes") }
        XCTAssertEqual(copies.count, 2, "\(copies)")
        XCTAssertTrue(copies.allSatisfy { model.isInProject($0, deal) })
    }

    func testTheProjectBoxsAddLinkImportsADocToo() async throws {
        let (model, fake, _) = try await makeModel()
        model.projectBoxText = docLink
        let add = try XCTUnwrap(model.projectBoxSuggestions(deal).first {
            if case .addLink = $0.action { return true } else { return false }
        })
        model.runProjectBox(add, folder: deal)
        await model.webTitleTask?.value
        XCTAssertEqual(fake.requested.count, 1)
        XCTAssertTrue(model.isInProject("Inbox/field-notes.md", deal))
    }

    func testOneDocLinkMakesOneNoteWhileItDownloads() async throws {
        let (model, fake, _) = try await makeModel { file in
            try? await Task.sleep(for: .milliseconds(200))
            return try Self.markdown(GoogleDocsTests.export, file)
        }
        model.addWebLink(folder: deal, urlString: docLink)
        let first = try XCTUnwrap(model.webTitleTask)
        model.addWebLink(folder: deal, urlString: "https://docs.google.com/document/d/\(docID)/view")
        model.runProjectBox(ProjectBoxSuggestion(action: .addLink(docLink), title: "Add link"), folder: deal)
        await first.value
        XCTAssertEqual(fake.requested.count, 1)
        XCTAssertEqual(try noteFiles().filter { $0.hasPrefix("Inbox/field-notes") }, ["Inbox/field-notes.md"])
    }

    func testWithoutAnInboxFolderTheNoteGoesToUnfiled() async throws {
        let (model, _, _) = try await makeModel(inbox: false)
        model.addWebLink(folder: deal, urlString: docLink)
        await model.webTitleTask?.value
        XCTAssertTrue(model.isInProject("field-notes.md", deal))
    }

    // MARK: - A Doc that can't be imported

    func testAPrivateDocStaysALinkItemThatSaysWhy() async throws {
        let (model, _, spy) = try await makeModel { file in
            try Data("<html>Sign in</html>".utf8).write(to: file)
            return .init(file: file, status: 200, finalURL: URL(string: "https://accounts.google.com/v3/signin/identifier"),
                         contentType: "text/html")
        }
        let notes = try noteFiles()
        model.addWebLink(folder: deal, urlString: docLink)
        await model.webTitleTask?.value

        let reason = try XCTUnwrap(AnnotateImportError.docNotShared.errorDescription)
        XCTAssertEqual(try noteFiles(), notes, "no note")
        let entry = try XCTUnwrap(model.project(deal)?.entries.first { $0.target == docLink })
        XCTAssertEqual(entry.type, .link, "the link is kept, nothing lost")
        XCTAssertEqual(entry.detail, reason, "its description line says why, in the import's words")
        let file = try projectText()
        XCTAssertTrue(file.contains("- [docs.google.com/document/d/\(docID)/edit](\(docLink))\n  \(reason)\n"), file)
        let item = try XCTUnwrap(model.projectItems(deal).first { $0.target == docLink })
        XCTAssertEqual(item.detail, reason)
        XCTAssertEqual(model.projectFileStatus[deal], reason, "and the project's status line")
        XCTAssertNil(model.errorMessage, "no alert for the automatic attempt")
        XCTAssertEqual(spy.fetches, 0)
        XCTAssertEqual(spy.summaries, 0, "no page-summary request")

        // Added again while it is listed: the item stays as it is, the line says why again.
        model.showProjectFileStatus("", folder: deal)
        let before = try projectText()
        model.addWebLink(folder: deal, urlString: docLink)
        await model.webTitleTask?.value
        XCTAssertEqual(try projectText(), before)
        XCTAssertEqual(model.projectFileStatus[deal], reason)
    }

    func testOtherFailuresUseTheImportsWords() async throws {
        let (model, _, _) = try await makeModel { _ in throw URLError(.notConnectedToInternet) }
        model.addWebLink(folder: deal, urlString: docLink)
        await model.webTitleTask?.value
        XCTAssertEqual(model.project(deal)?.entries.first { $0.target == docLink }?.detail,
                       AnnotateImportError.offline.errorDescription)

        let published = "https://docs.google.com/document/d/e/2PACX-1vQabc123/pub"
        model.addWebLink(folder: deal, urlString: published)
        await model.webTitleTask?.value
        XCTAssertEqual(model.project(deal)?.entries.first { $0.target == published }?.detail,
                       AnnotateImportError.docPublished.errorDescription, "a published link never downloads")
    }

    // MARK: - Import as Note on a Doc's link item already there

    func testImportAsNoteReplacesTheLinkItemInOneStep() async throws {
        let failing = Answer()
        let (model, fake, spy) = try await makeModel(projectText: Self.projectWithDocLink(docLink)) { file in
            try await failing.answer(file)
        }
        let item = try XCTUnwrap(model.projectItems(deal).first { $0.type == .link && $0.target == docLink })
        XCTAssertEqual(item.title, "Garden Plan", "Google's “ - Google Docs” ending goes")
        XCTAssertEqual(item.detail, "", "a summary of Google's notice is not shown")
        let pages = await model.projectPages([ProjectWebLink(url: docLink, title: item.title)])
        XCTAssertTrue(pages.isEmpty)
        XCTAssertEqual(spy.fetches, 0, "the card never reads Google's page")

        // Not shared: nothing changes but the reason shown.
        let before = try projectText()
        let notes = try noteFiles()
        failing.privateDoc = true
        let failure = await model.importLinkItemAsNote(item)
        XCTAssertEqual(failure, .docNotShared)
        XCTAssertEqual(try projectText(), before, "project.md untouched")
        XCTAssertEqual(try noteFiles(), notes)
        XCTAssertEqual(model.projectFileStatus[deal], AnnotateImportError.docNotShared.errorDescription)
        XCTAssertNil(model.errorMessage)

        // Shared: the note is listed and the link item gone, project.md otherwise as it was.
        failing.privateDoc = false
        let done = await model.importLinkItemAsNote(item)
        XCTAssertNil(done)
        XCTAssertEqual(fake.requested.count, 2)
        let path = "Inbox/field-notes.md"
        XCTAssertEqual(try projectText(), Self.projectWithDocLink(nil, note: path))
        let text = try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
        XCTAssertTrue(text.hasSuffix("From Google Docs: [Field Notes](\(editLink))\n"), "the note's last line keeps the link")
        XCTAssertNil(model.projectItems(deal).first { $0.type == .link }, "the link item is gone")
        XCTAssertEqual(model.openSheet?.path, path, "the note is shown")
        XCTAssertNil(model.projectPreview)
        XCTAssertEqual(spy.summaries, 0)
    }

    // MARK: - Sheets and Slides

    func testSheetsAndSlidesLinksAreNeverReadOrSummarized() async throws {
        let (model, fake, spy) = try await makeModel()
        for link in [sheetsLink, slidesLink] {
            model.addWebLink(folder: deal, urlString: link)
            await model.webTitleTask?.value
            let item = try XCTUnwrap(model.projectItems(deal).first { $0.target == link })
            XCTAssertEqual(item.type, .link, "a link item, as before")
            XCTAssertEqual(item.title, ProjectLinks.webTitle(link), "its host and path: the page's title is not read")
            XCTAssertEqual(item.detail, "")
            let pages = await model.projectPages([ProjectWebLink(url: link, title: item.title)], cached: false)
            XCTAssertTrue(pages.isEmpty)
        }
        XCTAssertEqual(spy.fetches, 0, "no page fetch")
        XCTAssertEqual(spy.summaries, 0, "no summary request")
        XCTAssertTrue(fake.requested.isEmpty, "never downloaded as a Doc")
        XCTAssertEqual(try noteFiles().filter { $0.hasPrefix("Inbox/") }, ["Inbox/later.md"])

        // A summary written before (of Google's notice) is not shown; the loaded title loses its ending.
        let link = "https://docs.google.com/spreadsheets/d/\(docID)/edit"
        let text = ProjectFile.describing(target: link, detail: "The page says JavaScript is required.",
                                          in: ProjectFile.adding(title: "Budget - Google Sheets", target: link, section: .links,
                                                                 to: ProjectFile.initial(name: "Old"), path: "Projects/Old/project.md"),
                                          path: "Projects/Old/project.md")
        let old = try XCTUnwrap(ProjectItems.items(Project(folder: "Projects/Old", text: text), library: .init(sheets: [:])).first)
        XCTAssertEqual(old.title, "Budget")
        XCTAssertEqual(old.detail, "")
    }

    func testOtherLinksAreReadAndSummarizedAsBefore() async throws {
        let (model, fake, spy) = try await makeModel()
        model.addWebLink(folder: deal, urlString: otherLink)
        await model.webTitleTask?.value
        let entry = try XCTUnwrap(model.project(deal)?.entries.first { $0.target == otherLink })
        XCTAssertEqual(entry.title, "Q3 Report")
        XCTAssertEqual(entry.detail, "A report on Q3.")
        XCTAssertEqual(spy.fetches, 1)
        XCTAssertEqual(spy.summaries, 1)
        XCTAssertTrue(fake.requested.isEmpty)
        XCTAssertNil(model.projectFileStatus[deal])
    }

    // MARK: - Dropping on a project (Mac)

    func testOneWebLinkDroppedOnAProjectGoesThroughAddLink() async throws {
        let (model, fake, spy) = try await makeModel()
        for target in ProjectDropTarget.allCases {
            XCTAssertTrue(ProjectDropHandler.acceptedTypes.contains(.url), "\(target): a browser's link is offered")
        }
        // A Doc from the address bar onto the sidebar row: a note in the project.
        let doc = await ProjectDropHandler.perform(try pasteboardProviders([NSURL(string: docLink)!]), on: .sidebarProjectRow,
                                                   model: model, folder: deal, keepBoth: false)
        XCTAssertTrue(doc)
        await model.webTitleTask?.value
        XCTAssertEqual(fake.requested.count, 1)
        XCTAssertTrue(model.isInProject("Inbox/field-notes.md", deal))
        XCTAssertFalse(model.project(deal)?.entries.contains { $0.type == .link && $0.target.contains("docs.google") } == true)

        // Any other link as text onto the items area: a link item, read and summarized as before.
        let other = await ProjectDropHandler.perform(try pasteboardProviders(["\(otherLink)\n" as NSString]), on: .itemsArea,
                                                     model: model, folder: deal, keepBoth: false)
        XCTAssertTrue(other)
        await model.webTitleTask?.value
        XCTAssertEqual(model.project(deal)?.entries.first { $0.target == otherLink }?.title, "Q3 Report")
        XCTAssertEqual(spy.summaries, 1)

        // Text that isn't exactly one link does nothing.
        let before = try projectText()
        for text in ["See \(otherLink)", "Field notes\n\(otherLink)", "\(otherLink)\n\(docLink)", "Field notes"] {
            let performed = await ProjectDropHandler.perform(try pasteboardProviders([text as NSString]), on: .dropZone,
                                                             model: model, folder: deal, keepBoth: false)
            XCTAssertFalse(performed, text)
        }
        await model.webTitleTask?.value
        XCTAssertEqual(try projectText(), before)
        XCTAssertEqual(fake.requested.count, 1)
    }

    func testNoteDragsAndFinderFilesStillTakeTheirOldPaths() async throws {
        let (model, fake, spy) = try await makeModel { _ in XCTFail("a note or file drop never downloads"); throw URLError(.badURL) }
        let note = await ProjectDropHandler.perform([NoteDragItem(path: "Inbox/later.md", title: "Later").itemProvider()],
                                                    on: .itemsArea, model: model, folder: deal, keepBoth: false)
        XCTAssertTrue(note)
        XCTAssertTrue(model.isInProject("Inbox/later.md", deal), "a note drag lists the note")

        let outside = root.appendingPathComponent("drop")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let file = outside.appendingPathComponent("memo.txt")
        try Data("A memo.".utf8).write(to: file)
        let finder = await ProjectDropHandler.perform(try pasteboardProviders([file as NSURL]), on: .dropZone,
                                                      model: model, folder: deal, keepBoth: false)
        XCTAssertTrue(finder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent("\(deal)/memo.txt").path),
                      "a Finder file is copied into the project")
        XCTAssertEqual(model.project(deal)?.entries.filter { $0.type == .link }.count, 0, "neither became a link")
        XCTAssertTrue(fake.requested.isEmpty)
        XCTAssertEqual(spy.fetches, 0)
    }

    // MARK: - The card, offscreen

    func testADocsLinkCardShowsImportAsNote() async throws {
        let (model, _, _) = try await makeModel(projectText: Self.projectWithDocLink(docLink))
        let item = try XCTUnwrap(model.projectItems(deal).first { $0.type == .link })
        let reason = AnnotateImportError.docNotShared.errorDescription
        let states: [(String, LinkPreviewCard)] = [
            ("idle", LinkPreviewCard(item: item)),
            ("working", LinkPreviewCard(item: item, previewWorking: true)),
            ("failed", LinkPreviewCard(item: item, previewFailure: reason))
        ]
        for (name, card) in states {
            for dark in [false, true] {
                try snapshot(card.environment(model).environment(\.theme, .standard).environment(\.solidGlass, true),
                             name: "project-doc-link-card-\(name)-\(dark ? "dark" : "light")", dark: dark)
            }
        }
        XCTAssertEqual(ProjectImportLink.googleDoc.cardLine, "This Google Doc can be imported as a note.")
    }

    // MARK: - A Notion page (2026-11-13)

    /// The shape Notion's Share › Copy link gives today (app.notion.com, a workspace, `?source=`).
    private let notionLink = "https://app.notion.com/p/acme/Field-Notes-0123456789abcdef0123456789abcdef?source=copy_link"
    private let notionPageURL = "https://www.notion.so/Field-Notes-0123456789abcdef0123456789abcdef"

    func testANotionPageAddedToAProjectBecomesANoteListedThereAndShown() async throws {
        let (model, docs, spy) = try await makeModel()
        let notion = useNotion(model, [notionPage(), notionBlocks])
        model.openProject(deal)
        XCTAssertEqual(ProjectImportLink(notionLink), .notion)
        model.addWebLink(folder: deal, urlString: "  \(notionLink) ")
        XCTAssertEqual(model.projectFileStatus[deal], "Reading the Notion page…", "the import's own words, on the project's line")
        XCTAssertTrue(model.isImportingProjectDoc(folder: deal, link: notionLink))
        // The same page by another of its links while it imports: ignored (one read, one note).
        model.addWebLink(folder: deal, urlString: notionPageURL)
        await model.webTitleTask?.value

        let path = "Inbox/field-notes.md"
        let text = try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
        XCTAssertEqual(text, "# Field Notes\n\nBirds arrived early this year.\n\nFrom Notion: [Field Notes](\(notionPageURL))\n",
                       "where a project's new notes go, titled and ending like every Notion import")
        XCTAssertTrue(model.isInProject(path, deal), "listed like a new project note")
        let entry = try XCTUnwrap(model.project(deal)?.entries.first { $0.target == path })
        XCTAssertEqual(entry.section, .notes, "the default kind rules")
        XCTAssertEqual(entry.title, "Field Notes")
        XCTAssertFalse(model.project(deal)?.entries.contains { $0.type == .link } == true, "no link item for it")
        XCTAssertFalse(try projectText().contains("notion"))
        XCTAssertEqual(spy.fetches, 0, "Notion's page is never read as a web page")
        XCTAssertEqual(spy.summaries, 0, "no summary request")
        XCTAssertTrue(docs.requested.isEmpty, "never downloaded as a Doc")
        let requests = await notion.requests
        XCTAssertEqual(requests.map(\.method), ["GET", "GET"], "importing only reads Notion, once")
        XCTAssertEqual(requests.first?.path, "/v1/pages/01234567-89ab-cdef-0123-456789abcdef")
        XCTAssertEqual(model.openSheet?.path, path, "shown like a new project note")
        XCTAssertEqual(model.scope, .project(deal), "the project stays the list")
        XCTAssertEqual(model.projectFileStatus[deal], "Added Field Notes")
        XCTAssertFalse(model.isImportingProjectDoc(folder: deal, link: notionLink))
        XCTAssertNil(model.errorMessage)
    }

    func testANotionPageNotSharedStaysALinkItemUntilImportAsNoteWorks() async throws {
        let (model, _, spy) = try await makeModel()
        let notFound = NotionFakeTransport.Response.json(404, ["object": "error"])
        let notion = useNotion(model, [notFound, notFound, notionPage(), notionBlocks])
        let notes = try noteFiles()
        model.addWebLink(folder: deal, urlString: notionLink)
        await model.webTitleTask?.value

        let reason = try XCTUnwrap(AnnotateImportError.notShared.errorDescription)
        XCTAssertEqual(try noteFiles(), notes, "no note")
        let entry = try XCTUnwrap(model.project(deal)?.entries.first { $0.target == notionLink })
        XCTAssertEqual(entry.type, .link, "the link is kept, nothing lost")
        XCTAssertEqual(entry.detail, reason, "its description line says to share the page with the integration")
        let item = try XCTUnwrap(model.projectItems(deal).first { $0.target == notionLink })
        XCTAssertEqual(item.detail, reason)
        XCTAssertEqual(model.projectFileStatus[deal], reason, "and the project's status line")
        XCTAssertNil(model.errorMessage, "no alert for the automatic attempt")
        let pages = await model.projectPages([ProjectWebLink(url: notionLink, title: item.title)], cached: false)
        XCTAssertTrue(pages.isEmpty, "the box and the AI Doc never read Notion's shell")
        XCTAssertEqual(spy.fetches, 0)
        XCTAssertEqual(spy.summaries, 0)

        // Still not shared: Import as Note changes nothing but the reason shown.
        let before = try projectText()
        let failure = await model.importLinkItemAsNote(item)
        XCTAssertEqual(failure, .notShared)
        XCTAssertEqual(try projectText(), before, "project.md untouched")
        XCTAssertEqual(try noteFiles(), notes)

        // Shared now: the note is listed and the link item gone, in one step.
        let done = await model.importLinkItemAsNote(item)
        XCTAssertNil(done)
        let path = "Inbox/field-notes.md"
        XCTAssertTrue(model.isInProject(path, deal))
        XCTAssertNil(model.projectItems(deal).first { $0.type == .link }, "the link item is gone")
        XCTAssertFalse(try projectText().contains("notion"))
        XCTAssertEqual(model.openSheet?.path, path, "the note is shown")
        let requests = await notion.requests
        XCTAssertEqual(requests.count, 4)
    }

    func testWithoutANotionTokenTheLinkSaysWhereToAddIt() async throws {
        let (model, _, spy) = try await makeModel()
        model.notionImportClient = { nil }
        model.addWebLink(folder: deal, urlString: notionLink)
        await model.webTitleTask?.value
        XCTAssertEqual(model.project(deal)?.entries.first { $0.target == notionLink }?.detail,
                       AnnotateImportError.noNotionToken.errorDescription)
        XCTAssertEqual(spy.fetches, 0)

        // A Notion link listed before 2026-11-13, with a summary of Notion's shell: not shown.
        let old = ProjectFile.describing(target: notionLink, detail: "A page asking you to log in to Notion.",
                                         in: ProjectFile.adding(title: "Notion", target: notionLink, section: .links,
                                                                to: ProjectFile.initial(name: "Old"), path: "Projects/Old/project.md"),
                                         path: "Projects/Old/project.md")
        let item = try XCTUnwrap(ProjectItems.items(Project(folder: "Projects/Old", text: old), library: .init(sheets: [:])).first)
        XCTAssertEqual(item.detail, "")
    }

    func testANotionLinkCardShowsImportAsNote() async throws {
        let (model, _, _) = try await makeModel()
        let item = ProjectItem(type: .link, title: ProjectLinks.webTitle(notionLink), target: notionLink, subtitle: "app.notion.com")
        let states: [(String, LinkPreviewCard)] = [
            ("idle", LinkPreviewCard(item: item)),
            ("failed", LinkPreviewCard(item: item, previewFailure: AnnotateImportError.notShared.errorDescription))
        ]
        for (name, card) in states {
            try snapshot(card.environment(model).environment(\.theme, .standard).environment(\.solidGlass, true),
                         name: "project-notion-link-card-\(name)-light", dark: false)
        }
        XCTAssertEqual(ProjectImportLink.notion.cardLine, "This Notion page can be imported as a note.")
        XCTAssertEqual(ProjectImportLink.notion.progress, "Reading the Notion page…")
    }

    // MARK: - Helpers

    private var library: URL { root.appendingPathComponent("library") }

    private final class FakeExport: @unchecked Sendable {
        var requested: [URL] = []
    }

    /// Page fetches and summary requests, counted.
    private final class Spy: @unchecked Sendable {
        private let lock = NSLock()
        private var fetchCount = 0
        private var summaryCount = 0
        func fetched() { lock.withLock { fetchCount += 1 } }
        func summarized() { lock.withLock { summaryCount += 1 } }
        var fetches: Int { lock.withLock { fetchCount } }
        var summaries: Int { lock.withLock { summaryCount } }
    }

    private struct SpyFetcher: WebFetching {
        let spy: Spy
        func page(_ url: URL) async throws -> WebPage {
            spy.fetched()
            return WebPage(title: "Q3 Report", text: "Revenue grew 12% in Q3.")
        }
    }

    /// A download that answers as a private Doc while `privateDoc`, else with the canned export.
    private final class Answer: @unchecked Sendable {
        var privateDoc = false
        func answer(_ file: URL) async throws -> GoogleSlides.Download {
            guard privateDoc else { return try ProjectLinkImportTests.markdown(GoogleDocsTests.export, file) }
            try Data("<html>Forbidden</html>".utf8).write(to: file)
            return .init(file: file, status: 403, finalURL: nil, contentType: "text/html")
        }
    }

    nonisolated static func markdown(_ text: String, _ file: URL) throws -> GoogleSlides.Download {
        try Data(text.utf8).write(to: file)
        return .init(file: file, status: 200, finalURL: URL(string: "https://doc-0g-3o-docstext.googleusercontent.com/export/x"),
                     contentType: "text/x-markdown; charset=utf-8",
                     contentDisposition: "attachment; filename=\"FieldNotes.md\"; filename*=UTF-8''FieldNotes.md")
    }

    /// The Deal project as Eddie's: a note, then a Doc's link item titled by Google with a summary
    /// of Google's notice under it (`link` nil: without it, and `note` listed instead).
    private static func projectWithDocLink(_ link: String?, note: String? = nil) -> String {
        var lines = ["# Deal", "", "## Notes", "- [Plan](../../Work/plan.md)"]
        if let note { lines.append("- [Field Notes](../../\(note))") }
        if let link {
            lines += ["", "## Links", "- [Garden Plan - Google Docs](\(link))",
                      "  The page says JavaScript isn't enabled in the browser, so the file can't be opened."]
        }
        lines += ["", "## People", "- Ali — counsel", ""]
        return lines.joined(separator: "\n")
    }

    /// A temp library (Inbox/later.md, Work/plan.md, the projects Deal and Launch; no Inbox folder
    /// when `inbox` is false) whose Doc downloads are answered by `answer` (default: the canned
    /// export), whose pages and summaries are counted, and whose Slides downloads fail the test.
    private func makeModel(inbox: Bool = true, projectText: String? = nil,
                           answer: (@Sendable (URL) async throws -> GoogleSlides.Download)? = nil) async throws -> (AppModel, FakeExport, Spy) {
        let support = root.appendingPathComponent("support"), downloads = root.appendingPathComponent("downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        var files = ["Work/plan.md": "# Plan"]
        if inbox { files["Inbox/later.md"] = "# Later" }
        for (path, text) in files {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        if let projectText {
            let url = library.appendingPathComponent(ProjectFile.path(folder: deal))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(projectText.utf8).write(to: url)
        } else {
            try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/plan.md", .notes)])
        }
        try ProjectPageTests.writeProject(library, name: "Launch")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let spy = Spy()
        let request: AIRequest = { _, _ in
            spy.summarized()
            return #"{"summary":"A report on Q3."}"#
        }
        let ai = LibraryAIController(requestProvider: { role in role == .reading ? request : nil },
                                     location: { _ in support.appendingPathComponent("ai/index.json") },
                                     projectSynthesis: ProjectSynthesisController(automatic: false),
                                     projectKinds: ProjectKindController(delay: .seconds(60)))
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") }, libraryAI: ai,
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in ai.cancel(); ai.projectKinds.cancel() }
        let fake = FakeExport()
        let answer = answer ?? { file in try Self.markdown(GoogleDocsTests.export, file) }
        model.docsTransport = { url in
            fake.requested.append(url)
            return try await answer(downloads.appendingPathComponent(UUID().uuidString))
        }
        model.slidesTransport = { _ in XCTFail("a project never downloads a deck"); throw URLError(.badURL) }
        model.webFetcher = SpyFetcher(spy: spy)
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == files.count && model.projects.count == 2 }
        return (model, fake, spy)
    }

    /// `model` reads Notion through a fake answering `responses` in order (no network, no Keychain).
    private func useNotion(_ model: AppModel, _ responses: [NotionFakeTransport.Response]) -> NotionFakeTransport {
        let fake = NotionFakeTransport(responses: responses)
        model.notionImportClient = { NotionClient(token: "secret", transport: { try await fake.call($0) }) }
        return fake
    }

    private func notionPage(_ title: String = "Field Notes") -> NotionFakeTransport.Response {
        .json(200, ["object": "page", "id": "01234567-89ab-cdef-0123-456789abcdef", "url": notionPageURL,
                    "properties": ["title": ["type": "title", "title": [["plain_text": title]]]]])
    }

    private var notionBlocks: NotionFakeTransport.Response {
        .json(200, ["results": [["id": "p", "type": "paragraph", "has_children": false,
                                 "paragraph": ["rich_text": [["plain_text": "Birds arrived early this year.", "annotations": [:]]]]]],
                    "has_more": false])
    }

    private func projectText() throws -> String {
        try String(contentsOf: library.appendingPathComponent(ProjectFile.path(folder: deal)), encoding: .utf8)
    }

    /// Every note in the library (Markdown outside `Projects/`), as library paths.
    private func noteFiles() throws -> [String] {
        let enumerator = FileManager.default.enumerator(at: library, includingPropertiesForKeys: nil)
        var paths: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "md" else { continue }
            let path = String(url.resolvingSymlinksInPath().path.dropFirst(library.resolvingSymlinksInPath().path.count + 1))
            if !path.hasPrefix(ProjectFile.folder + "/") { paths.append(path) }
        }
        return paths.sorted()
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    /// Objects written to a private pasteboard and read back as item providers (what a real drag
    /// from a browser or the Finder crosses before `DropInfo` vends providers).
    private func pasteboardProviders(_ objects: [NSPasteboardWriting]) throws -> [NSItemProvider] {
        let pasteboard = NSPasteboard(name: .init("ecpad-project-doc-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects(objects))
        return try XCTUnwrap(pasteboard.pasteboardItems).map { item in
            let provider = NSItemProvider()
            for type in item.types {
                guard let representation = item.data(forType: type) else { continue }
                provider.registerDataRepresentation(forTypeIdentifier: type.rawValue, visibility: .all) { completion in
                    completion(representation, nil)
                    return nil
                }
            }
            return provider
        }
    }

    private func snapshot(_ view: some View, name: String, dark: Bool) throws {
        let host = NSHostingView(rootView: view.frame(width: 640, height: 420).background(Theme.standard.mainBg.color))
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 420)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        window.appearance = appearance
        window.contentView = host
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: name)
    }
}
