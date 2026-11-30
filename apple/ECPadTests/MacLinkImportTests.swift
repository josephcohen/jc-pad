import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest

/// The Mac's link import (2026-11-12): File › Import from Link… and a Google Docs or Notion link
/// dropped on the sidebar, a folder row or the note list. Which drops count as a link, the import
/// through Import to Annotate's model code with stubbed downloads (no network, no Google or Notion
/// account), the drop paths that must not change (notes onto folders), a link onto a project, and
/// offscreen snapshots of the sheet. Temp libraries only; the ids are made up.
@MainActor
final class MacLinkImportTests: XCTestCase {
    private let docID = "1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"
    private var docLink: String { "https://docs.google.com/document/d/\(docID)/edit?tab=t.0" }
    private var slidesLink: String { "https://docs.google.com/presentation/d/\(docID)/edit#slide=id.p" }
    private let notionLink = "https://www.notion.so/acme/Field-Notes-0123456789abcdef0123456789abcdef?pvs=4"
    private let otherLink = "https://www.example.com/articles/field-notes"
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-mac-link-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    // MARK: - Which dropped items are a link

    func testOnlyOneWebLinkCountsAsADroppedLink() {
        // A URL item (a browser's address bar or a hyperlink).
        XCTAssertEqual(AnnotateImport.droppedLink(url: URL(string: docLink), text: nil), docLink)
        XCTAssertEqual(AnnotateImport.droppedLink(url: URL(string: docLink), text: "Field Notes - Google Docs"), docLink,
                       "the URL item, not the page title beside it")
        XCTAssertNil(AnnotateImport.droppedLink(url: URL(fileURLWithPath: "/tmp/notes.md"), text: nil), "a file is not a link")
        XCTAssertNil(AnnotateImport.droppedLink(url: URL(string: "mailto:someone@example.com"), text: nil))
        // Plain text that is exactly one link.
        XCTAssertEqual(AnnotateImport.droppedLink(url: nil, text: "  \(docLink)\n"), docLink)
        XCTAssertEqual(AnnotateImport.droppedLink(url: nil, text: notionLink), notionLink)
        // Anything else.
        XCTAssertNil(AnnotateImport.droppedLink(url: nil, text: nil))
        XCTAssertNil(AnnotateImport.droppedLink(url: nil, text: ""))
        XCTAssertNil(AnnotateImport.droppedLink(url: nil, text: "Field notes for Thursday"))
        XCTAssertNil(AnnotateImport.droppedLink(url: nil, text: "See \(docLink)"), "a link inside a sentence")
        XCTAssertNil(AnnotateImport.droppedLink(url: nil, text: "Field notes\n\(docLink)"), "multi-line text")
        XCTAssertNil(AnnotateImport.droppedLink(url: nil, text: "\(docLink)\n\(notionLink)"), "two links")
        XCTAssertNil(AnnotateImport.droppedLink(url: nil, text: "docs.google.com/document/d/\(docID)/edit"), "no scheme")
        XCTAssertNil(AnnotateImport.droppedLink(url: nil, text: "ftp://example.com/notes"))

        // What the Mac does with a link: Docs and Notion import, Slides says so, other sites are left alone.
        XCTAssertTrue(AnnotateImport.takesDroppedLink(docLink))
        XCTAssertTrue(AnnotateImport.takesDroppedLink("https://docs.google.com/document/d/e/2PACX-1vQabc/pub"),
                      "a published Doc link is a Doc link: it says to use Share › Copy link")
        XCTAssertTrue(AnnotateImport.takesDroppedLink(notionLink))
        XCTAssertTrue(AnnotateImport.takesDroppedLink(slidesLink))
        XCTAssertFalse(AnnotateImport.takesDroppedLink(otherLink))
        XCTAssertFalse(AnnotateImport.takesDroppedLink("https://docs.google.com/spreadsheets/d/\(docID)/edit"))
    }

    func testBrowserDragsGiveTheirLinkAndNotesFilesAndProseDoNot() async throws {
        // A browser's drag: the URL object on a real pasteboard (public.url and its text).
        let urlDrag = try pasteboardProviders([NSURL(string: docLink)!])
        let fromURL = await LinkDropProvider.link(from: urlDrag)
        XCTAssertEqual(fromURL, docLink)
        let textDrag = try pasteboardProviders(["\(notionLink)\n" as NSString])
        let fromText = await LinkDropProvider.link(from: textDrag)
        XCTAssertEqual(fromText, notionLink)
        let prose = try pasteboardProviders(["Field notes\n\(docLink)" as NSString])
        let fromProse = await LinkDropProvider.link(from: prose)
        XCTAssertNil(fromProse)

        // A note's drag (its plain text is its path) and a Finder file are never links.
        let note = await LinkDropProvider.link(from: [NoteDragItem(path: "idea.md", title: "Idea").itemProvider()])
        XCTAssertNil(note)
        let file = root.appendingPathComponent("a.pdf")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("%PDF".utf8).write(to: file)
        let finder = await LinkDropProvider.link(from: try pasteboardProviders([file as NSURL]))
        XCTAssertNil(finder)
    }

    // MARK: - File › Import from Link…

    func testImportFromLinkMakesTheIPhonesNoteInUnfiledAndOpensIt() async throws {
        let (model, fake) = try await makeModel()
        let path = try await model.importLink(docLink)
        XCTAssertEqual(fake.requested, [GoogleDocs.exportURL(documentID: docID)])
        XCTAssertEqual(path, "field-notes.md", "in Unfiled, named by the Doc's title, like the iPhone's import")
        let text = try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
        let body = GoogleDocs.note(markdown: GoogleDocsTests.export, name: nil).body
        XCTAssertEqual(text, "# Field Notes\n\n\(body)\n\nFrom Google Docs: [Field Notes](https://docs.google.com/document/d/\(docID)/edit)\n")
        XCTAssertEqual(model.openSheet?.path, path, "the note is open")
        XCTAssertNil(model.markup.selected, "a Doc opens to read and edit, not Mark Up")
    }

    /// Import from Link… while a project is the list (2026-11-13): the note joins that project,
    /// in the place its new notes go; from All it joins none.
    func testImportFromLinkWhileAProjectIsTheListJoinsIt() async throws {
        let (model, _) = try await makeModel()
        model.openProject("Projects/Deal")
        let project = try XCTUnwrap(model.newNoteProject)
        let path = try await model.importLink(docLink, project: project)
        XCTAssertEqual(path, "field-notes.md")
        XCTAssertTrue(model.isInProject(path, "Projects/Deal"), "listed at creation")
        model.selectScope(.all)
        XCTAssertNil(model.newNoteProject, "All is no project")
    }

    func testANotionLinkOnTheMacOpensItsNoteWithoutAMarkupCopy() async throws {
        let (model, _) = try await makeModel()
        let fake = NotionFakeTransport(responses: [
            .json(200, ["object": "page", "id": "01234567-89ab-cdef-0123-456789abcdef",
                        "url": "https://www.notion.so/Field-Notes-0123456789abcdef0123456789abcdef",
                        "properties": ["title": ["type": "title", "title": [["plain_text": "Field Notes"]]]]]),
            .json(200, ["results": [["id": "p", "type": "paragraph", "has_children": false,
                                     "paragraph": ["rich_text": [["plain_text": "Birds arrived early.", "annotations": [:]]]]]],
                        "has_more": false])
        ])
        model.notionImportClient = { NotionClient(token: "secret", transport: { try await fake.call($0) }) }
        let path = try await model.importLink(notionLink)
        XCTAssertEqual(path, "field-notes.md")
        XCTAssertEqual(model.openSheet?.path, path)
        XCTAssertTrue(model.markup.packages.isEmpty, "the Mac never makes a Mark Up copy for an imported link")
    }

    func testAPrivateDocSaysHowToShareItAndMakesNothing() async throws {
        let (model, _) = try await makeModel { file in
            try Data("<html>Forbidden</html>".utf8).write(to: file)
            return .init(file: file, status: 403, finalURL: nil, contentType: "text/html")
        }
        let before = try noteFiles()
        let error = await importError(model, docLink)
        XCTAssertEqual(error, .docNotShared)
        XCTAssertEqual(error?.errorDescription,
                       "JC Pad can't open that Doc. In Google Docs, set Share to “Anyone with the link”, then paste the link again.",
                       "the iPhone sheet's words")
        XCTAssertEqual(try noteFiles(), before, "nothing imported")
    }

    func testSlidesAndOtherLinksSayWhatTheMacTakesWithoutTheNetwork() async throws {
        let (model, fake) = try await makeModel { _ in XCTFail("no request"); throw URLError(.badURL) }
        let slides = await importError(model, slidesLink)
        XCTAssertEqual(slides, .slidesOnMac)
        XCTAssertEqual(slides?.errorDescription, "Slides decks import on iPhone and iPad.")
        let other = await importError(model, otherLink)
        XCTAssertEqual(other, .unsupportedMacLink)
        XCTAssertEqual(other?.errorDescription, "Paste a link to a Google Doc or a Notion page.")
        XCTAssertTrue(fake.requested.isEmpty)
    }

    func testACancelledImportMakesNoNote() async throws {
        // The download ignores cancellation and still answers: the note must not be written.
        let (model, _) = try await makeModel { file in
            try? await Task.sleep(for: .milliseconds(300))
            return try Self.markdown(GoogleDocsTests.export, file)
        }
        let before = try noteFiles()
        let task = Task { try await model.importLink(docLink) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(try noteFiles(), before)
        XCTAssertNotEqual(model.openSheet?.path, "field-notes.md")
    }

    func testImportFromLinkIsAFileMenuCommandWithAFreeShortcut() {
        XCTAssertEqual(AppShortcut.importFromLink.title, "Import from Link")
        XCTAssertEqual(AppShortcut.importFromLink.display, "⌃⌘L")
        XCTAssertEqual(AppShortcut.importFromLink.menu, .file)
        XCTAssertTrue(AppShortcut.importFromLink.macOnly, "iPhone and iPad keep Import to Annotate…")
        XCTAssertFalse(LinkImportSheet.canImport(link: "  \n", working: false), "empty: Import is disabled")
        XCTAssertFalse(LinkImportSheet.canImport(link: docLink, working: true), "downloading: Import is disabled")
        XCTAssertTrue(LinkImportSheet.canImport(link: docLink, working: false))
    }

    // MARK: - Dropping a link

    func testALinkDroppedOnAFolderRowImportsIntoThatFolder() async throws {
        let (model, fake) = try await makeModel()
        let providers = try pasteboardProviders([NSURL(string: docLink)!])
        let performed = await FolderDropHandler.perform(providers, model: model, group: "Work")
        XCTAssertTrue(performed)
        XCTAssertEqual(fake.requested.count, 1)
        let text = try String(contentsOf: library.appendingPathComponent("Work/field-notes.md"), encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# Field Notes\n\n"))
        XCTAssertTrue(text.hasSuffix("From Google Docs: [Field Notes](https://docs.google.com/document/d/\(docID)/edit)\n"))
        XCTAssertEqual(model.openSheet?.path, "Work/field-notes.md")
        XCTAssertNil(model.linkImportStatus, "the sidebar's line goes once it is done")
        XCTAssertNil(model.errorMessage)
    }

    func testANoteDroppedOnAFolderStillMovesThereAndNeverDownloads() async throws {
        let (model, fake) = try await makeModel { _ in XCTFail("a note drop never downloads"); throw URLError(.badURL) }
        let performed = await FolderDropHandler.perform([NoteDragItem(path: "idea.md", title: "Idea").itemProvider()],
                                                        model: model, group: "Work")
        XCTAssertTrue(performed)
        try await until { FileManager.default.fileExists(atPath: self.library.appendingPathComponent("Work/idea.md").path) }
        XCTAssertTrue(fake.requested.isEmpty)
    }

    /// Since 2026-11-12 a link dropped on a project goes through the project's Add Link (a Doc
    /// becomes a note listed there; `ProjectLinkImportTests`), never the sidebar's Unfiled import.
    func testALinkDroppedOnAProjectGoesToThatProject() async throws {
        let (model, fake) = try await makeModel()
        let providers = try pasteboardProviders([NSURL(string: docLink)!])
        let performed = await ProjectDropHandler.perform(providers, on: .sidebarProjectRow, model: model,
                                                         folder: "Projects/Deal", keepBoth: false)
        XCTAssertTrue(performed)
        await model.webTitleTask?.value
        XCTAssertEqual(fake.requested.count, 1)
        XCTAssertTrue(model.isInProject("field-notes.md", "Projects/Deal"), "listed in the project (no Inbox folder here: Unfiled)")
        XCTAssertNil(model.linkImportStatus, "the project's own status line, not the sidebar's")
        XCTAssertNil(model.errorMessage)
        // …and the note list showing a project still refuses links (its items keep their own drop).
        model.openProject("Projects/Deal")
        XCTAssertNil(model.listLinkDropGroup)
    }

    func testTheNoteListDropsIntoTheFolderItShowsElseTheRoot() async throws {
        let (model, _) = try await makeModel()
        model.selectScope(.folder("Work"))
        XCTAssertEqual(model.listLinkDropGroup, "Work")
        model.selectScope(.all)
        XCTAssertEqual(model.listLinkDropGroup, GroupID.inbox, "All Notes is not a folder: the root")
    }

    func testAFailedDropIsReportedAndOtherLinksAreLeftAlone() async throws {
        let (model, fake) = try await makeModel { file in
            try Data("<!doctype html><html>".utf8).write(to: file)
            return .init(file: file, status: 200, finalURL: URL(string: "https://accounts.google.com/v3/signin/identifier"),
                         contentType: "text/html")
        }
        let notes = try noteFiles()

        let ignored = await model.importDroppedLink(otherLink)
        XCTAssertFalse(ignored)
        XCTAssertNil(model.errorMessage, "no alert for a link EC Pad doesn't import")
        XCTAssertTrue(fake.requested.isEmpty)

        let slides = await model.importDroppedLink(slidesLink)
        XCTAssertTrue(slides)
        XCTAssertEqual(model.errorTitle, "Couldn't Import Link")
        XCTAssertEqual(model.errorMessage, "Slides decks import on iPhone and iPad.")
        XCTAssertTrue(fake.requested.isEmpty)
        model.errorMessage = nil

        let privateDoc = await model.importDroppedLink(docLink)
        XCTAssertTrue(privateDoc)
        XCTAssertEqual(model.errorTitle, "Couldn't Import Link")
        XCTAssertEqual(model.errorMessage, AnnotateImportError.docNotShared.errorDescription)
        XCTAssertEqual(try noteFiles(), notes, "nothing imported")
        XCTAssertNil(model.linkImportStatus)
    }

    func testOneDropMakesOneNoteAndTheSidebarSaysItIsDownloading() async throws {
        let (model, fake) = try await makeModel { file in
            try? await Task.sleep(for: .milliseconds(200))
            return try Self.markdown(GoogleDocsTests.export, file)
        }
        let first = Task { await model.importDroppedLink(self.docLink) }
        try await until { model.linkImportStatus != nil }
        XCTAssertEqual(model.linkImportStatus, "Downloading the Doc…", "the iPhone sheet's words")
        let second = await model.importDroppedLink(docLink)
        XCTAssertTrue(second, "taken, not reported")
        _ = await first.value
        XCTAssertEqual(fake.requested.count, 1)
        XCTAssertEqual(try noteFiles().filter { $0.hasPrefix("field-notes") }, ["field-notes.md"])
        XCTAssertNil(model.linkImportStatus)
    }

    // MARK: - The sheet, offscreen

    func testLinkImportSheetSnapshots() throws {
        let support = root.appendingPathComponent("snapshot-support")
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") })
        let states: [(String, LinkImportSheet)] = [
            ("empty", LinkImportSheet()),
            ("working", LinkImportSheet(previewLink: docLink, previewWorking: .googleDoc)),
            ("error", LinkImportSheet(previewLink: docLink, previewError: AnnotateImportError.docNotShared.localizedDescription))
        ]
        for (name, sheet) in states {
            for dark in [false, true] {
                let host = NSHostingView(rootView: sheet.environment(model).environment(\.theme, .standard).environment(\.solidGlass, true))
                let size = host.fittingSize
                XCTAssertEqual(size.width, Theme.standard.linkImportWidth, accuracy: 1)
                host.frame = NSRect(origin: .zero, size: size)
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
                _ = try EditorSnapshotTests.write(XCTUnwrap(data), name: "link-import-sheet-\(name)-\(dark ? "dark" : "light")")
            }
        }
    }

    // MARK: - Helpers

    private var library: URL { root.appendingPathComponent("library") }

    private final class FakeExport: @unchecked Sendable {
        var requested: [URL] = []
    }

    nonisolated private static func markdown(_ text: String, _ file: URL) throws -> GoogleSlides.Download {
        try Data(text.utf8).write(to: file)
        return .init(file: file, status: 200, finalURL: URL(string: "https://doc-0g-3o-docstext.googleusercontent.com/export/x"),
                     contentType: "text/x-markdown; charset=utf-8",
                     contentDisposition: "attachment; filename=\"FieldNotes.md\"; filename*=UTF-8''FieldNotes.md")
    }

    /// A temp library (Unfiled, Work, Home, the projects Deal and Launch) whose Doc downloads are
    /// answered by `answer` (default: the canned export); Slides downloads fail the test.
    private func makeModel(answer: (@Sendable (URL) async throws -> GoogleSlides.Download)? = nil) async throws -> (AppModel, FakeExport) {
        let support = root.appendingPathComponent("support"), downloads = root.appendingPathComponent("downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        for (path, text) in ["Work/plan.md": "# Plan", "idea.md": "# Idea", "Home/garden.md": "# Garden"] {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try ProjectPageTests.writeProject(library, name: "Deal", entries: [("Work/plan.md", .notes)])
        try ProjectPageTests.writeProject(library, name: "Launch")
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in support.appendingPathComponent("c.json") },
                             pinsURL: { _ in support.appendingPathComponent("p.json") }, journalURL: { _ in support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let fake = FakeExport()
        let answer = answer ?? { file in try Self.markdown(GoogleDocsTests.export, file) }
        model.docsTransport = { url in
            fake.requested.append(url)
            return try await answer(downloads.appendingPathComponent(UUID().uuidString))
        }
        model.slidesTransport = { _ in XCTFail("the Mac never downloads a deck"); throw URLError(.badURL) }
        model.notionImportClient = { XCTFail("no Notion client unless a test injects one"); return nil }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == 3 && model.projects.count == 2 }
        return (model, fake)
    }

    private func importError(_ model: AppModel, _ link: String) async -> AnnotateImportError? {
        do { _ = try await model.importLink(link); return nil }
        catch { return error as? AnnotateImportError }
    }

    /// Every Markdown file in the library, Projects included, as library paths.
    private func noteFiles() throws -> [String] {
        let enumerator = FileManager.default.enumerator(at: library, includingPropertiesForKeys: nil)
        var paths: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "md" else { continue }
            paths.append(String(url.resolvingSymlinksInPath().path.dropFirst(library.resolvingSymlinksInPath().path.count + 1)))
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

    /// Writes objects to a private pasteboard and reads them back as item providers, the boundary
    /// a real drag from a browser or the Finder crosses before `DropInfo` vends providers.
    private func pasteboardProviders(_ objects: [NSPasteboardWriting]) throws -> [NSItemProvider] {
        let pasteboard = NSPasteboard(name: .init("ecpad-link-tests-\(UUID().uuidString)"))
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
}
