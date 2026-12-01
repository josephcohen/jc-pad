import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest

/// Uploads show in All (2026-11-18, Eddie: “any note that I upload, including a PDF, should go to
/// all”): All lists the files with no folder and every project's PDFs, pictures and text files
/// among its notes, by date like a note; a file row opens in the detail as its project shows it,
/// and Back returns to All. Temp libraries only.
@MainActor
final class UploadsInAllTests: XCTestCase {
    private var root: URL!
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-uploads-all-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        window = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private var library: URL { root.appendingPathComponent("library") }
    private var support: URL { root.appendingPathComponent("support") }
    private let now = Date()

    /// A tiny PNG made in the test.
    static func pngData() -> Data {
        let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// Writes `data` at the library path, dated `ago` seconds before now.
    private func write(_ path: String, _ data: Data, ago: TimeInterval) throws {
        let url = library.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        let date = now.addingTimeInterval(-ago)
        try FileManager.default.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: url.path)
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }

    /// Notes at the root and in folders, a PDF and a picture with no folder, and a project “Olto”
    /// holding a PDF, a picture, a Markdown and a text file, a book, a web shortcut and EC Pad's
    /// own files. One note is listed by the project (so “Not in a project” is offered).
    private func makeModel() async throws -> AppModel {
        let hour: TimeInterval = 3_600, day: TimeInterval = 86_400
        try write("fresh.md", Data("# Fresh\n\nJust now.".utf8), ago: 2 * hour)
        try write("Work/plan.md", Data("# Plan\n\nWork.".utf8), ago: 1 * day + hour)
        try write("old.md", Data("# Old\n\nLast week.".utf8), ago: 5 * day)
        try write("shown.md", Data("# Shown\n\n![](diagram.png)".utf8), ago: 10 * day)
        try write("Price list.pdf", MarkupTests.pdfData(pages: 2), ago: 30 * 60)
        try write("Inbox/whiteboard.png", Self.pngData(), ago: 3 * day)
        try write("diagram.png", Self.pngData(), ago: 3 * day)                         // a note shows it
        try write("fresh-image-20261118-101010.png", Self.pngData(), ago: 3 * day)    // pasted into a note
        try write("Work/handout.pdf", MarkupTests.pdfData(pages: 1), ago: 4 * hour)  // a folder's PDF: its folder's list
        try ProjectPageTests.writeProject(library, name: "Olto", entries: [("Work/plan.md", .notes)])
        for (name, data, ago) in [("deck.pdf", MarkupTests.pdfData(pages: 3), 1 * day + 2 * hour), ("photo.png", Self.pngData(), 2 * day),
                                  ("brief.md", Data("# Brief".utf8), 4 * day), ("numbers.txt", Data("1 2 3".utf8), 6 * day),
                                  ("novel.epub", Data("zip".utf8), hour), ("site.webloc", Data("<plist/>".utf8), hour),
                                  ("CLAUDE.md", Data("# Claude".utf8), hour), ("AI Doc.md", Data("# AI".utf8), hour)] {
            try write("Projects/Olto/" + name, data, ago: ago)
        }
        try write("Projects/Olto/.history/AI Doc 1.md", Data("old".utf8), ago: hour)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.support.appendingPathComponent("c.json") },
                             pinsURL: { _ in self.support.appendingPathComponent("p.json") },
                             journalURL: { _ in self.support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in self.support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in self.support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        let scroll = model.editor.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentLayoutRect
        window.contentView = scroll
        self.window = window
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == 4 && model.project("Projects/Olto") != nil }
        model.selectScope(.all)
        return model
    }

    /// The All list's rows top to bottom: a note by its path, a file as “file:<path>”.
    private func rows(_ model: AppModel, tag: String? = nil) -> [String] {
        model.noteCards(tag: tag).cards.sections.flatMap(\.rows).map { entry in
            switch entry {
            case .note(let item): item.path
            case .file(let file): "file:" + file.path
            }
        }
    }

    func testAllListsUploadedFilesAmongItsNotesByDate() async throws {
        let model = try await makeModel()
        XCTAssertEqual(rows(model), [
            "file:Price list.pdf",            // 30 min ago: an upload is at the top
            "fresh.md",                      // 2 h
            "Work/plan.md",                  // 1 day 1 h
            "file:Projects/Olto/deck.pdf",   // 1 day 2 h
            "file:Projects/Olto/photo.png",  // 2 days
            "file:Inbox/whiteboard.png",     // 3 days, no folder
            "file:Projects/Olto/brief.md",   // 4 days
            "old.md",                        // 5 days
            "file:Projects/Olto/numbers.txt", // 6 days
            "shown.md",                      // 10 days
        ], "no book, link or EC Pad file of a project; no picture a note shows; no pasted image; no other folder's PDF")
        let files = model.listedFiles
        XCTAssertEqual(files.first { $0.path == "Projects/Olto/deck.pdf" }?.project, "Projects/Olto")
        XCTAssertEqual(files.first { $0.path == "Price list.pdf" }?.kind, .pdf)
        XCTAssertEqual(files.first { $0.path == "Projects/Olto/photo.png" }?.kind, .picture)
        XCTAssertEqual(files.first { $0.path == "Projects/Olto/brief.md" }?.kind, .text)
        XCTAssertNil(files.first { $0.path == "Price list.pdf" }?.project)

        // Files are not notes: the count, search and the cards' total stay the notes'.
        XCTAssertEqual(model.scopedSheets.count, 4)
        XCTAssertEqual(model.noteCards(tag: nil).cards.total, 4)
        XCTAssertTrue(model.searchResults("Price").isEmpty)

        // A folder's list keeps its own PDF, among its notes by date.
        model.selectScope(.folder("Work"))
        XCTAssertEqual(rows(model), ["file:Work/handout.pdf", "Work/plan.md"])
    }

    func testAProjectFileJustAddedSortsByItsDateAddedNotItsOldFileDate() async throws {
        let model = try await makeModel()
        // A copy keeps its source's dates (a PDF from last year); the project records when it came in.
        try write("Projects/Olto/contract.pdf", MarkupTests.pdfData(pages: 1), ago: 400 * 86_400)
        await model.refresh()
        try await until { model.projectFileMetadata("Projects/Olto/contract.pdf") != nil }
        model.projectOrderNow = now
        model.recordProjectAdditions()
        try await until { model.projectOrder.added("Projects/Olto")?["Projects/Olto/contract.pdf"] != nil }
        XCTAssertEqual(rows(model).first, "file:Projects/Olto/contract.pdf")
    }

    func testNotInAProjectAndATagLeaveFilesOut() async throws {
        let model = try await makeModel()
        XCTAssertTrue(model.showsNotInProjectFilter)
        model.setNotInProjectOnly(true)
        XCTAssertTrue(model.listedFiles.isEmpty, "the filter lists notes only, as before")
        XCTAssertFalse(rows(model).contains { $0.hasPrefix("file:") })
        model.setNotInProjectOnly(false)
        XCTAssertTrue(rows(model).contains("file:Price list.pdf"))

        // A tag filters notes; files have no tags and leave while it filters.
        let sheet = SheetMeta(path: "a.md", title: "A", excerpt: "", mtime: now, group: "", content: "# A")
        let file = ListedFile(file: Project.File(path: "b.pdf", size: 1, modified: now), kind: .pdf, project: nil, date: now)
        let list = NoteCardList.make(sheets: [sheet], files: [file], metadata: ["a.md": NoteCardMetadata(type: .note, tags: ["Raw"])],
                                     context: .allNotes, tag: "Raw", now: now)
        XCTAssertEqual(list.sections.flatMap(\.rows).map(\.id), ["dated/a.md"])
    }

    func testOpeningAFileRowShowsItAsItsProjectDoesAndBackReturnsToAll() async throws {
        let model = try await makeModel()
        let deck = try XCTUnwrap(model.listedFiles.first { $0.path == "Projects/Olto/deck.pdf" })
        model.openListedFile(deck)
        XCTAssertEqual(model.projectPreview?.target, deck.path)
        XCTAssertEqual(model.projectPreview?.type, .file)
        XCTAssertEqual(model.projectPreview, model.projectItems("Projects/Olto").first { $0.target == deck.path },
                       "the same item its project shows (its preview, saved marks and pen)")
        XCTAssertEqual(model.scope, .all, "the list stays All")
        XCTAssertEqual(model.listContent, .notes)
        XCTAssertTrue(model.isListedFileShown(deck))
        XCTAssertNil(model.listSelectedPath, "no note card is selected while the file shows")
        XCTAssertNotNil(model.penFile, "the pen draws on a project's file shown from All")

        // A PDF with no folder: the folder viewer, and the pen works on it too.
        let price = try XCTUnwrap(model.listedFiles.first { $0.path == "Price list.pdf" })
        model.openListedFile(price)
        XCTAssertEqual(model.projectPreview?.target, "Price list.pdf")
        XCTAssertNotNil(model.penFile)
        let picture = try XCTUnwrap(model.listedFiles.first { $0.path == "Inbox/whiteboard.png" })
        model.openListedFile(picture)
        XCTAssertEqual(model.projectPreview?.subtitle, "Picture")
        XCTAssertNotNil(model.penFile, "a picture with no folder can be drawn on")

        // iPhone: pushed over All's list like a note; Back returns to All, not the project.
        model.usesPhoneStack = true
        model.phoneShowList()
        model.openListedFile(deck)
        XCTAssertEqual(model.phonePath, [.list, .detail])
        model.phonePath.removeLast()
        XCTAssertNil(model.projectPreview, "Back closes the file")
        XCTAssertEqual(model.scope, .all)
        XCTAssertEqual(model.phonePath, [.list])
        XCTAssertEqual(model.listContent, .notes)
    }

    /// An outside file (Open In / Share), dated last year.
    private func outside(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent("outside").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-365 * 86_400)], ofItemAtPath: url.path)
        return url
    }

    private func unchanged(_ url: URL, _ data: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try Data(contentsOf: url), data, "the source is only read", file: file, line: line)
        let date = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        XCTAssertEqual(date.timeIntervalSince1970, now.addingTimeInterval(-365 * 86_400).timeIntervalSince1970, accuracy: 1,
                       file: file, line: line)
    }

    func testOpenInsAllMakesATextFileANoteAtTheRoot() async throws {
        let model = try await makeModel()
        let text = "# Meeting notes\n\nFrom another app.\n"
        let url = try outside("Meeting notes.md", Data(text.utf8))
        model.receiveIncomingFile(url, removeAfterCopy: false)
        let request = try XCTUnwrap(model.incomingProjectFile)
        XCTAssertTrue(model.incomingFileCanGoToAll(request), "All is offered first")
        let added = await model.addIncomingFileToAll(request)
        XCTAssertTrue(added)
        XCTAssertNil(model.incomingProjectFile)
        XCTAssertEqual(model.openSheet?.path, "meeting-notes.md", "a real note at the root, named from the file, and open")
        XCTAssertEqual(model.editor.text, text)
        try unchanged(url, Data(text.utf8))
        try await until { model.snapshot.contains("meeting-notes.md") }
        XCTAssertEqual(rows(model).first, "meeting-notes.md", "at the top of All")

        // The same name again: a second note beside it; a .txt the same way.
        let again = try outside("again/Meeting notes.md", Data("Second.".utf8))
        let txt = try outside("todo.txt", Data("milk\neggs".utf8))
        for source in [again, txt] {
            model.receiveIncomingFile(source, removeAfterCopy: false)
            let next = try XCTUnwrap(model.incomingProjectFile)
            let ok = await model.addIncomingFileToAll(next)
            XCTAssertTrue(ok)
        }
        XCTAssertEqual(model.openSheet?.path, "todo.md")
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent("meeting-notes-2.md"), encoding: .utf8), "Second.")
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent("todo.md"), encoding: .utf8), "milk\neggs")
    }

    func testOpenInsAllKeepsAPDFOrAPictureAtTheRootAndShowsIt() async throws {
        let model = try await makeModel()
        let pdf = MarkupTests.pdfData(pages: 2)
        let url = try outside("Price list.pdf", pdf)   // the library already has one
        let existing = try Data(contentsOf: library.appendingPathComponent("Price list.pdf"))
        model.receiveIncomingFile(url, removeAfterCopy: false)
        var request = try XCTUnwrap(model.incomingProjectFile)
        let added = await model.addIncomingFileToAll(request)
        XCTAssertTrue(added)
        let copy = library.appendingPathComponent("Price list 2.pdf")
        XCTAssertEqual(try Data(contentsOf: copy), pdf)
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent("Price list.pdf")), existing,
                       "the file already there is left alone")
        try unchanged(url, pdf)
        XCTAssertEqual(model.projectPreview?.target, "Price list 2.pdf", "shown in the detail")
        XCTAssertNotNil(model.penFile)
        XCTAssertEqual(rows(model).first, "file:Price list 2.pdf", "dated now: at the top of All, though the source is a year old")

        let png = Self.pngData()
        let picture = try outside("Sketch.png", png)
        model.receiveIncomingFile(picture, removeAfterCopy: false)
        request = try XCTUnwrap(model.incomingProjectFile)
        let pictureAdded = await model.addIncomingFileToAll(request)
        XCTAssertTrue(pictureAdded)
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent("Sketch.png")), png)
        try unchanged(picture, png)
        XCTAssertEqual(model.projectPreview?.target, "Sketch.png")
        XCTAssertEqual(rows(model).first, "file:Sketch.png")

        // A kind EC Pad can't show is offered projects only.
        let other = try outside("Budget.xlsx", Data("x".utf8))
        // Cancel removes only iOS's own Inbox copy (`isOwnedInboxCopy`): never a file anywhere else.
        model.receiveIncomingFile(other, removeAfterCopy: true)
        request = try XCTUnwrap(model.incomingProjectFile)
        XCTAssertFalse(model.incomingFileCanGoToAll(request))
        model.dismissIncomingFile(request)
        XCTAssertNil(model.incomingProjectFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "an outside file is never removed")
    }

    /// Import to Annotate (iPhone and iPad's sheet; the model is shared): the PDF or picture is kept
    /// as a file, the markup is that file's, so All lists it, it shows with its marks, and the pen
    /// reopens the same markup instead of importing a blank copy.
    func testImportToAnnotateKeepsTheFileAndThePenReopensItsMarkup() async throws {
        let model = try await makeModel()
        await model.markup.waitForReload()
        let pdf = MarkupTests.pdfData(pages: 2)
        let source = try outside("Olto price.pdf", pdf)
        let package = try await model.importPDFToAnnotate(from: source)
        XCTAssertEqual(package.sourceFile, "Olto price.pdf", "kept at the root: All shows no project")
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent("Olto price.pdf")), pdf)
        try unchanged(source, pdf)
        try await until { model.listedFiles.contains { $0.path == "Olto price.pdf" } }
        XCTAssertEqual(rows(model).first, "file:Olto price.pdf")

        // Ink saved in the annotator: the file shown from All shows it, and the pen reopens it.
        try model.markup.savePages([0: (drawing: MarkedPDFTests.ink(y: 300).dataRepresentation(), png: Data([1]))],
                                   for: model.markup.latest(package), select: false)
        await model.markup.waitForReload()
        XCTAssertNotNil(model.markup.marks(forFile: "Olto price.pdf"), "shown with its saved marks (MarkedPDF)")
        let row = try XCTUnwrap(model.listedFiles.first { $0.path == "Olto price.pdf" })
        model.openListedFile(row)
        let pen = try XCTUnwrap(model.penFile)
        let packages = model.markup.packages.count
        model.annotateProjectFile(pen)
        XCTAssertEqual(model.markup.selected?.id, package.id, "the same markup, not a new copy")
        await model.markup.waitForReload()
        XCTAssertEqual(model.markup.packages.count, packages)

        // In a project's list, a picture is kept as that project's file.
        model.selectScope(.project("Projects/Olto"))
        XCTAssertEqual(model.newNoteProject, "Projects/Olto")
        let picture = try outside("Whiteboard.png", Self.pngData())
        let drawn = try await model.importPDFToAnnotate(from: picture)
        XCTAssertEqual(drawn.sourceFile, "Projects/Olto/Whiteboard.png")
        try await until { model.project("Projects/Olto")?.files.contains { $0.path == "Projects/Olto/Whiteboard.png" } == true }
        XCTAssertTrue(model.project("Projects/Olto")?.entries.contains { $0.target == "Projects/Olto/Whiteboard.png" } == true,
                      "listed by the project like any file added to it")
        XCTAssertEqual(model.markup.documentMarkup(forFile: "Projects/Olto/Whiteboard.png")?.id, drawn.id)
        model.selectScope(.all)
        XCTAssertTrue(model.listedFiles.contains { $0.path == "Projects/Olto/Whiteboard.png" && $0.project == "Projects/Olto" })
    }

    /// Finder files dropped on the Mac's sidebar background or note list: taken while All (or
    /// Home) is shown, into All as Open In's “All”; refused while a folder or a project is shown.
    func testFilesDroppedWhileAllIsShownLandInAll() async throws {
        let model = try await makeModel()
        XCTAssertEqual(model.fileDropGroup, GroupID.inbox)
        model.selectScope(.folder("Work"))
        XCTAssertNil(model.fileDropGroup, "a folder's list refuses files, as before")
        model.selectScope(.project("Projects/Olto"))
        XCTAssertNil(model.fileDropGroup, "a project's list keeps its own drop")
        model.selectScope(.all)

        let pdf = try outside("Quote.pdf", MarkupTests.pdfData(pages: 1))
        let text = try outside("Ideas.md", Data("# Ideas\n\nOne.".utf8))
        let other = try outside("Budget.xlsx", Data("x".utf8))
        await model.addDroppedFilesToAll([pdf, text, other].map { NSItemProvider(object: $0 as NSURL) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent("Quote.pdf").path))
        XCTAssertEqual(try String(contentsOf: library.appendingPathComponent("ideas.md"), encoding: .utf8), "# Ideas\n\nOne.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent("Budget.xlsx").path))
        XCTAssertEqual(model.errorMessage, "JC Pad can't show Budget.xlsx.")
        for url in [pdf, text, other] { XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the dragged files stay") }
        try await until { model.listedFiles.contains { $0.path == "Quote.pdf" } && model.snapshot.contains("ideas.md") }
    }

    /// The Mac's Mark Up (build 169's markup mode) on a file opened from All: a PDF with no folder
    /// and a project's PDF each open their own markup in the markup sheet, the one kept for the
    /// file (its `sourceFile`), and the same one again the next time.
    func testMarkUpOnAFileFromAllOpensTheMacsMarkupMode() async throws {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 else { throw XCTSkip("macOS 27") }
        let model = try await makeModel()
        await model.markup.waitForReload()
        XCTAssertTrue(MacMarkUpButton.isAvailable)
        for path in ["Price list.pdf", "Projects/Olto/deck.pdf"] {
            model.markup.selected = nil
            let row = try XCTUnwrap(model.listedFiles.first { $0.path == path })
            model.openListedFile(row)
            XCTAssertEqual(model.scope, .all)
            let pen = try XCTUnwrap(model.penFile, "Mark Up shows where a note's controls sit (MacShell: penFile)")
            model.annotateProjectFile(pen)
            try await until { model.markup.selected != nil }
            let opened = try XCTUnwrap(model.markup.selected)
            XCTAssertTrue(opened.isDocument, "the markup sheet takes documents (ContentView's sheet)")
            XCTAssertEqual(opened.sourceFile, path)
            await model.markup.waitForReload()
            model.markup.selected = nil
            model.annotateProjectFile(pen)
            XCTAssertEqual(model.markup.selected?.id, opened.id, "\(path): its markup again, not a new copy")
        }
    }

    func testDeletingAFileWithNoFolderMovesItToTheTrash() async throws {
        let model = try await makeModel()
        model.trashFolderPDF("Inbox/whiteboard.png")
        try await until { !model.listedFiles.contains { $0.path == "Inbox/whiteboard.png" } }
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent("Inbox/whiteboard.png").path))
    }

    /// About 1,500 notes, 40 projects with 400 files: All's files and cards are built once per
    /// change and reused while nothing changed; a note's autosave keeps the files.
    func testAllWithManyFilesStaysQuick() async throws {
        let day: TimeInterval = 86_400
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        for index in 0..<1_500 {
            let folder = index % 3 == 0 ? "" : "Folder \(index % 12)/"
            try write("\(folder)note-\(index).md", Data("# Note \(index)\n\nSome words of note \(index).".utf8), ago: Double(index) * day / 7)
        }
        for project in 0..<40 {
            try ProjectPageTests.writeProject(library, name: "Project \(project)")
            for file in 0..<10 {
                let name = ["paper-\(file).pdf", "photo-\(file).png", "brief-\(file).md", "list-\(file).txt", "deck-\(file).pdf"][file % 5]
                try write("Projects/Project \(project)/\(name)", Data("x".utf8), ago: Double(project * 10 + file) * day / 3)
            }
        }
        for index in 0..<20 { try write("upload-\(index).pdf", Data("%PDF".utf8), ago: Double(index) * day) }
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in self.support.appendingPathComponent("c.json") },
                             pinsURL: { _ in self.support.appendingPathComponent("p.json") },
                             journalURL: { _ in self.support.appendingPathComponent("j.json") },
                             claudeNotesURL: { _ in self.support.appendingPathComponent("claude-notes.json") },
                             draftsURL: { _ in self.support.appendingPathComponent("drafts") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        await model.openLibrary(library, persist: false)
        try await until { model.snapshot.sheets.count == 1_500 && model.projects.count == 40 }
        model.selectScope(.all)
        func ms(_ body: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        let first = ms { _ = model.noteCards(tag: nil) }
        let files = model.listedFiles
        XCTAssertEqual(files.count, 420, "400 project files and 20 uploads")
        XCTAssertEqual(model.noteCards(tag: nil).cards.sections.flatMap(\.rows).count, 1_920)
        let builds = model.noteCardListBuilds
        let again = ms { for _ in 0..<20 { _ = model.noteCards(tag: nil) } } / 20
        XCTAssertEqual(model.noteCardListBuilds, builds, "a redraw reuses the cards")
        let filesOnly = ms { _ = ListedFiles.make(model.snapshot, folders: model.scopeFileFolders, projects: model.snapshot.projects,
                                                  added: { _, _ in nil }) }
        // One note saved elsewhere: a new snapshot, the same files; the cards are made again around them.
        try write("note-3.md", Data("# Note 3\n\nEdited.".utf8), ago: -60)
        await model.refresh()
        try await until { model.snapshot.sheets.first?.path == "note-3.md" }
        let rebuild = ms { _ = model.noteCards(tag: nil) }
        XCTAssertEqual(model.listedFiles, files)
        XCTAssertEqual(rows(model).first, "note-3.md")
        print(String(format: "PERF all-files first %.2f redraw %.3f files %.2f after-save %.2f", first, again, filesOnly, rebuild))
        XCTAssertLessThan(first, 1_000 * testMachineScale, "the first build of 1,500 cards and 420 files")
        XCTAssertLessThan(again, 2 * testMachineScale, "a redraw")
        XCTAssertLessThan(filesOnly, 50 * testMachineScale, "the files alone")
        XCTAssertLessThan(rebuild, 100 * testMachineScale, "after one note changed")
    }

    /// All on the Mac and the iPhone, with a PDF, a project's PDF and a picture among the notes.
    func testAllWithFilesSnapshots() async throws {
        let model = try await makeModel()
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            try snapshot(NotesListView().environment(model).background(Theme.standard.drawerBg.color),
                         size: NSSize(width: 340, height: 900), dark: dark, name: "uploads-all-list-\(mode)")
            try snapshot(NotesListView().environment(model).environment(\.phoneLayout, true),
                         size: NSSize(width: 390, height: 900), dark: dark, name: "uploads-all-phone-\(mode)")
        }
    }

    private func snapshot<V: View>(_ view: V, size: NSSize, dark: Bool, name: String) throws {
        let host = NSHostingView(rootView: view.environment(\.theme, .standard).environment(\.solidGlass, true))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // A List fills its rows, and the PDF thumbnails load, on a later pass.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let url = try EditorSnapshotTests.write(png, name: name)
        print("snapshot: \(url.path)")
        window.close()
    }
}
