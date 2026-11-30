import AppKit
import PDFKit
import PencilKit
import SwiftUI
import XCTest

/// Save PDF to…: the annotated PDF written into a library folder or added to a project, replaced
/// on a second save to the same place, numbered beside an unrelated file, remembered on the
/// package; and folder PDFs listed in their folder (never as notes). Temporary libraries only.
@MainActor
final class MarkupSavePDFTests: XCTestCase {
    private var library: URL!
    private var source: URL!
    private let created = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        library = FileManager.default.temporaryDirectory.appendingPathComponent("ec-save-pdf-\(UUID().uuidString)")
        source = FileManager.default.temporaryDirectory.appendingPathComponent("ec-save-pdf-source-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Research/2026"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "# Kept\n\nA note in Research.\n".write(to: library.appendingPathComponent("Research/kept.md"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: library)
        try? FileManager.default.removeItem(at: source)
    }

    private func model() async throws -> AppModel {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("ec-save-pdf-support-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: support) }
        let model = meetingAppModel(support: support, granola: GranolaController(ledgerURL: support.appendingPathComponent("granola.json")))
        await model.openLibrary(library, persist: false)
        XCTAssertTrue(model.isUsable)
        return model
    }

    /// An imported two-page document with one pen stroke saved on page 1.
    private func document(_ model: AppModel, title: String = "Reading") async throws -> MarkupPackage {
        let file = source.appendingPathComponent("\(UUID().uuidString).pdf")
        try MarkupTests.pdfData(pages: 2).write(to: file)
        let package = try await model.markup.importPDF(from: file, title: title)
        let ink = MarkupTests.stroke(from: CGPoint(x: 200, y: 300), to: CGPoint(x: 700, y: 360))
        try model.markup.savePages([0: (drawing: ink.dataRepresentation(), png: Data([1]))], for: package)
        return try XCTUnwrap(model.markup.selected)
    }

    /// Rescans run in their own tasks: suspend (never spin the run loop) until `condition` holds, ≤ 5 s.
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func pdfs(in folder: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: library.appendingPathComponent(folder).path)
            .filter { $0.hasSuffix(".pdf") }.sorted()
    }

    private func stored(_ model: AppModel, _ package: MarkupPackage) throws -> MarkupPackage {
        try XCTUnwrap(MarkupStore.load(id: package.id, in: MarkupStore.root(in: library)))
    }

    func testSavingToAFolderWritesTheAnnotatedPDFAndRemembersIt() async throws {
        let model = try await model()
        let package = try await document(model)
        let notice = try await model.saveAnnotatedPDF(package, to: .folder("Research"))
        XCTAssertEqual(notice, "Saved to Research")
        XCTAssertEqual(model.markup.notice, MarkupNotice(packageID: package.id, text: "Saved to Research"))
        XCTAssertEqual(try pdfs(in: "Research"), ["Reading.pdf"])
        let saved = try XCTUnwrap(PDFDocument(url: library.appendingPathComponent("Research/Reading.pdf")))
        XCTAssertEqual(saved.pageCount, 2)
        XCTAssertTrue(MarkupExport.isAnnotatedExport(saved), "marked as EC Pad's annotated export")
        XCTAssertNil(ProjectFileText.text(of: library.appendingPathComponent("Research/Reading.pdf")), "never Claude's material")
        XCTAssertEqual(try stored(model, package).savedPDF,
                       MarkupSavedPDF(kind: .folder, target: "Research", file: "Research/Reading.pdf"))
        XCTAssertEqual(model.lastMarkupDestination(try stored(model, package)), .folder("Research"))

        // No folder (the root; listed in All) and a nested folder.
        try await model.saveAnnotatedPDF(try stored(model, package), to: .folder(""))
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent("Reading.pdf").path))
        XCTAssertEqual(model.markup.notice?.text, "Saved to No Folder")
        try await model.saveAnnotatedPDF(try stored(model, package), to: .folder("Research/2026"))
        XCTAssertEqual(try pdfs(in: "Research/2026"), ["Reading.pdf"])
        XCTAssertEqual(model.markup.notice?.text, "Saved to 2026")
    }

    func testSavingAgainReplacesAndAnUnrelatedFileKeepsItsName() async throws {
        let model = try await model()
        let unrelated = Data("%PDF-1.4 someone else's".utf8)
        try unrelated.write(to: library.appendingPathComponent("Research/Reading.pdf"))
        let package = try await document(model)

        try await model.saveAnnotatedPDF(package, to: .folder("Research"))
        XCTAssertEqual(try pdfs(in: "Research"), ["Reading 2.pdf", "Reading.pdf"], "numbered beside the unrelated file")
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent("Research/Reading.pdf")), unrelated)
        let first = try Data(contentsOf: library.appendingPathComponent("Research/Reading 2.pdf"))

        // More ink, then the same place again: the same file, replaced.
        var again = try stored(model, package)
        let more = MarkupTests.stroke(from: CGPoint(x: 100, y: 900), to: CGPoint(x: 900, y: 1000))
        try model.markup.savePages([1: (drawing: more.dataRepresentation(), png: Data([2]))], for: again)
        again = try stored(model, package)
        try await model.saveAnnotatedPDF(again, to: .folder("Research"))
        XCTAssertEqual(try pdfs(in: "Research"), ["Reading 2.pdf", "Reading.pdf"], "no Reading 3.pdf")
        XCTAssertNotEqual(try Data(contentsOf: library.appendingPathComponent("Research/Reading 2.pdf")), first, "replaced")
        XCTAssertEqual(try stored(model, package).savedPDF?.file, "Research/Reading 2.pdf")

        // The remembered file gone (deleted in the Finder): the next save writes the name afresh.
        try FileManager.default.removeItem(at: library.appendingPathComponent("Research/Reading 2.pdf"))
        try await model.saveAnnotatedPDF(try stored(model, package), to: .folder("Research"))
        XCTAssertEqual(try pdfs(in: "Research"), ["Reading 2.pdf", "Reading.pdf"])
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent("Research/Reading.pdf")), unrelated)

        // Another package with the same title is another file.
        let other = try await document(model)
        try await model.saveAnnotatedPDF(other, to: .folder("Research"))
        XCTAssertEqual(try pdfs(in: "Research"), ["Reading 2.pdf", "Reading 3.pdf", "Reading.pdf"])
    }

    func testSavingToAProjectAddsItOnceAndReplacesItAfter() async throws {
        let model = try await model()
        let store = try XCTUnwrap(model.store)
        let folder = try store.createProject(name: "Thesis")
        await model.refresh()
        let package = try await document(model, title: "Chapter: One/Two")
        let notice = try await model.saveAnnotatedPDF(package, to: .project(folder))
        XCTAssertEqual(notice, "Saved to Thesis")
        let path = "\(folder)/Chapter- One-Two.pdf"
        XCTAssertEqual(try stored(model, package).savedPDF, MarkupSavedPDF(kind: .project, target: folder, file: path))
        await model.refresh()
        XCTAssertEqual(model.project(folder)?.entries.filter { $0.target == path }.count, 1, "listed in project.md")

        try await model.saveAnnotatedPDF(try stored(model, package), to: .project(folder))
        await model.refresh()
        XCTAssertEqual(try pdfs(in: folder), ["Chapter- One-Two.pdf"], "replaced, not Chapter- One-Two 2.pdf")
        XCTAssertEqual(model.project(folder)?.entries.filter { $0.type == .file }.count, 1, "listed once")
        XCTAssertEqual(model.lastMarkupDestination(try stored(model, package)), .project(folder))
        XCTAssertNil(ProjectFileText.text(of: library.appendingPathComponent(path)), "the AI Doc never reads it")
        XCTAssertTrue(model.folderPDFs(in: folder).isEmpty, "a project's file is not a folder PDF")
    }

    func testANoteCopySavesItsNumberedPagesWithInk() async throws {
        let model = try await model()
        let copy = try model.markup.create(notePath: "Research/kept.md", text: "# Kept\n\nA note in Research.\n")
        let ink = MarkupTests.stroke(from: CGPoint(x: 200, y: 300), to: CGPoint(x: 700, y: 360))
        try model.markup.savePages([0: (drawing: ink.dataRepresentation(), png: Data([1]))], for: copy)
        let notice = try await model.saveAnnotatedPDF(try XCTUnwrap(model.markup.selected), to: .folder("Research"))
        XCTAssertEqual(notice, "Saved to Research")
        XCTAssertEqual(try pdfs(in: "Research"), ["Kept.pdf"], "named by the note's title, not its file name")
    }

    func testAnOldPackageDecodesWithoutASavedDestinationAndTheFieldRoundTrips() throws {
        // A document sidecar exactly as build 126 wrote it.
        let old = """
        {"created":"2027-01-15T08:00:00Z","drawingFiles":[],"id":"doc-old","kind":"document","noteText":"","notePath":"","pageImages":[],"paragraphs":[],"schema":1,"sourceURL":"https://example.com/a.pdf","state":{"waiting":{}},"title":"Field Guide","typedComments":[]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var decoded = try decoder.decode(MarkupPackage.self, from: Data(old.utf8))
        XCTAssertNil(decoded.savedPDF)
        XCTAssertEqual(decoded.title, "Field Guide")

        let root = MarkupStore.root(in: library)
        decoded.savedPDF = MarkupSavedPDF(kind: .project, target: "Projects/Thesis", file: "Projects/Thesis/Field Guide.pdf")
        try MarkupStore.update(decoded, in: root, coordinated: false)
        try MarkupTests.pdfData(pages: 1).write(to: MarkupStore.folder(id: decoded.id, in: root).appendingPathComponent(MarkupStore.pdfName))
        XCTAssertEqual(MarkupStore.load(id: decoded.id, in: root), decoded)

        // A note copy without a save keeps its JSON as before (no savedPDF key).
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let json = try XCTUnwrap(String(data: encoder.encode(MarkupPackage.make(id: "n", notePath: "a.md", text: "Hi")), encoding: .utf8))
        XCTAssertFalse(json.contains("savedPDF"))
    }

    func testAFoldersPDFIsListedThereButIsNeverANote() async throws {
        try MarkupTests.pdfData(pages: 1).write(to: library.appendingPathComponent("Research/Paper.pdf"))
        try MarkupTests.pdfData(pages: 1).write(to: library.appendingPathComponent("Research/.hidden.pdf"))
        try MarkupTests.pdfData(pages: 1).write(to: library.appendingPathComponent("Loose.PDF"))
        try Data([1, 2]).write(to: library.appendingPathComponent("Research/picture.png"))
        let model = try await model()

        XCTAssertEqual(model.folderPDFs(in: "Research").map(\.path), ["Research/Paper.pdf"])
        XCTAssertEqual(model.folderPDFs(in: "").map(\.path), ["Loose.PDF"])
        XCTAssertTrue(model.folderPDFs(in: "Research/2026").isEmpty)
        XCTAssertFalse(model.snapshot.sheets.contains { $0.path.lowercased().hasSuffix(".pdf") }, "not a note")
        XCTAssertEqual(model.snapshot.root.groups.first { $0.path == "Research" }?.sheetCount, 1, "only the note is counted")
        XCTAssertTrue(model.snapshot.search("Paper").isEmpty, "never a search hit")
        XCTAssertNotNil(model.projectFileMetadata("Research/Paper.pdf"), "the file viewer knows it")

        let file = try XCTUnwrap(model.folderPDFs(in: "Research").first)
        model.openFolderPDF(file)
        XCTAssertEqual(model.projectPreview?.type, .file)
        XCTAssertEqual(model.projectPreview?.target, "Research/Paper.pdf")
        XCTAssertEqual(model.projectPreview?.title, "Paper")
        XCTAssertNil(model.showsProject)

        // Delete moves it to the Trash (closing its preview); Undo puts it back.
        let undo = UndoManager()
        model.undoManager = undo
        model.trashFolderPDF("Research/Paper.pdf")
        XCTAssertNil(model.projectPreview)
        await waitUntil { model.folderPDFs(in: "Research").isEmpty && undo.canUndo }
        XCTAssertTrue(model.folderPDFs(in: "Research").isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent(".trash/Paper.pdf").path))
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent("Research/Paper.pdf").path), "put back")
        await waitUntil { !model.folderPDFs(in: "Research").isEmpty }
        XCTAssertEqual(model.folderPDFs(in: "Research").map(\.path), ["Research/Paper.pdf"])
    }

    // MARK: - Snapshots

    /// Research with a note and two PDFs: the Mac list (cards, then “PDFs”) and the iPhone's rows.
    func testAFolderListShowsItsPDFsAfterItsNotes() async throws {
        let model = try await model()
        let package = try await document(model, title: "Attention Is All You Need")
        try await model.saveAnnotatedPDF(package, to: .folder("Research"))
        try MarkupTests.pdfData(pages: 3).write(to: library.appendingPathComponent("Research/Seminar handout.pdf"))
        await model.refresh()
        model.selectScope(.folder("Research"))
        XCTAssertEqual(model.folderPDFs(in: "Research").map(\.name), ["Attention Is All You Need.pdf", "Seminar handout.pdf"])
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            try snapshot(NotesListView().environment(model).background(Theme.standard.drawerBg.color),
                         size: NSSize(width: 320, height: 640), dark: dark, name: "folder-pdfs-list-\(mode)")
            try snapshot(NotesListView().environment(model).environment(\.phoneLayout, true),
                         size: NSSize(width: 390, height: 700), dark: dark, name: "folder-pdfs-phone-\(mode)")
        }
        // Empty folder with only a PDF: no “No notes here” hint.
        try FileManager.default.removeItem(at: library.appendingPathComponent("Research/kept.md"))
        await model.refresh()
        try snapshot(NotesListView().environment(model).background(Theme.standard.drawerBg.color),
                     size: NSSize(width: 320, height: 400), dark: false, name: "folder-pdfs-only-light")
    }

    func testSavePDFSheetAndInboxNoticeSnapshots() async throws {
        let model = try await model()
        let store = try XCTUnwrap(model.store)
        _ = try store.createProject(name: "Thesis")
        _ = try store.createProject(name: "Reading Group")
        await model.refresh()
        let package = try await document(model, title: "Attention Is All You Need")
        try await model.saveAnnotatedPDF(package, to: .folder("Research"))
        let saved = try stored(model, package)
        _ = try model.markup.create(notePath: "Research/kept.md", text: "# Kept\n\nA note in Research.\n")
        model.markup.reload()
        await model.markup.waitForReload()
        XCTAssertEqual(model.markup.packages.count, 2)
        model.markup.show(MarkupNotice(packageID: package.id, text: "Saved to Research"))
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            try snapshot(MarkupSavePDFSheet(package: saved).environment(model), size: NSSize(width: 400, height: 620),
                         dark: dark, name: "save-pdf-sheet-\(mode)")
            try snapshot(MarkupSavePDFSheet(package: package, previewError: "Couldn't add the PDF to the project.").environment(model),
                         size: NSSize(width: 400, height: 620), dark: dark, name: "save-pdf-sheet-first-error-\(mode)")
            try snapshot(MarkupInboxView().environment(model), size: NSSize(width: 460, height: 360), dark: dark,
                         name: "save-pdf-inbox-\(mode)")
            try snapshot(MarkupInboxView().environment(model), size: NSSize(width: 360, height: 420), dark: dark,
                         name: "save-pdf-inbox-narrow-\(mode)")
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
        // A List fills its rows on a later pass.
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
