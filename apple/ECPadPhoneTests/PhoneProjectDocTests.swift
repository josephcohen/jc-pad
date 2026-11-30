import XCTest
@testable import EC_Pad

/// A Google Docs link added to a project on the iPhone (2026-11-12): the project's Add Link…
/// imports the Doc as a note listed in the project and pushes it, as a new project note is shown
/// there. A stubbed download (no network, no Google account), a temp library; the id is made up.
@MainActor
final class PhoneProjectDocTests: XCTestCase {
    func testADocAddedToAProjectOnThePhoneIsListedAndPushed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-doc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("library"), downloads = root.appendingPathComponent("downloads")
        for (path, text) in ["Inbox/later.md": "# Later", "Projects/Deal/project.md": "# Deal\n"] {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)

        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in root.appendingPathComponent("support/c.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        model.usesPhoneStack = true
        model.docsTransport = { _ in
            let file = downloads.appendingPathComponent(UUID().uuidString)
            try Data("# Field Notes\n\nBirds arrived early.\n".utf8).write(to: file)
            return .init(file: file, status: 200, finalURL: nil, contentType: "text/x-markdown; charset=utf-8")
        }
        await model.openLibrary(library, persist: false)
        for _ in 0..<300 where model.project("Projects/Deal") == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.openProject("Projects/Deal")
        model.phoneShowList()

        let id = "1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde"
        model.addWebLink(folder: "Projects/Deal", urlString: "https://docs.google.com/document/d/\(id)/edit")
        XCTAssertEqual(model.projectFileStatus["Projects/Deal"], "Downloading the Doc…")
        await model.webTitleTask?.value

        let path = "Inbox/field-notes.md"
        XCTAssertTrue(model.isInProject(path, "Projects/Deal"))
        XCTAssertFalse(model.project("Projects/Deal")?.entries.contains { $0.type == .link } == true)
        XCTAssertEqual(model.openSheet?.path, path)
        XCTAssertEqual(model.phonePath, [.list, .detail], "pushed over the project's list")
        let text = try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
        XCTAssertEqual(text, "# Field Notes\n\nBirds arrived early.\n\nFrom Google Docs: [Field Notes](https://docs.google.com/document/d/\(id)/edit)\n")
    }

    /// A Notion page added to a project on the iPhone (2026-11-13): the same path, read through a
    /// stubbed Notion API (no network, no Keychain), so it can be marked up from the project.
    func testANotionPageAddedToAProjectOnThePhoneIsListedAndPushed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ec-phone-notion-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("library")
        for (path, text) in ["Inbox/later.md": "# Later", "Projects/Deal/project.md": "# Deal\n"] {
            let url = library.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { _ in root.appendingPathComponent("support/c.json") })
        addTeardownBlock { @MainActor in model.libraryAI.cancel() }
        model.usesPhoneStack = true
        let pageURL = "https://www.notion.so/Field-Notes-0123456789abcdef0123456789abcdef"
        model.notionImportClient = {
            NotionClient(token: "secret", transport: { request in
                let page: [String: Any] = ["object": "page", "id": "01234567-89ab-cdef-0123-456789abcdef", "url": pageURL,
                                           "properties": ["title": ["type": "title", "title": [["plain_text": "Field Notes"]]]]]
                let blocks: [String: Any] = ["has_more": false, "results": [
                    ["id": "p", "type": "paragraph", "has_children": false,
                     "paragraph": ["rich_text": [["plain_text": "Birds arrived early.", "annotations": [:]]]]]
                ]]
                let body = request.path.hasPrefix("/v1/pages/") ? page : blocks
                return NotionResponse(status: 200, data: try JSONSerialization.data(withJSONObject: body), headers: [:])
            })
        }
        await model.openLibrary(library, persist: false)
        for _ in 0..<300 where model.project("Projects/Deal") == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.openProject("Projects/Deal")
        model.phoneShowList()

        model.addWebLink(folder: "Projects/Deal",
                         urlString: "https://app.notion.com/p/acme/Field-Notes-0123456789abcdef0123456789abcdef?source=copy_link")
        XCTAssertEqual(model.projectFileStatus["Projects/Deal"], "Reading the Notion page…")
        await model.webTitleTask?.value

        let path = "Inbox/field-notes.md"
        XCTAssertTrue(model.isInProject(path, "Projects/Deal"))
        XCTAssertFalse(model.project("Projects/Deal")?.entries.contains { $0.type == .link } == true)
        XCTAssertEqual(model.openSheet?.path, path)
        XCTAssertEqual(model.phonePath, [.list, .detail], "pushed over the project's list, ready for Mark Up")
        let text = try String(contentsOf: library.appendingPathComponent(path), encoding: .utf8)
        XCTAssertEqual(text, "# Field Notes\n\nBirds arrived early.\n\nFrom Notion: [Field Notes](\(pageURL))\n")
    }
}
