import XCTest


/// The in-repo ZIP reader and the EPUB 2/3 parser, on books built in memory (`EPUBFixture`):
/// metadata, spine, contents (nav and NCX), covers, percent-encoded paths, DRM refused, font
/// obfuscation tolerated, corrupt archives and `../` entries refused.
final class EPUBTests: XCTestCase {
    private typealias File = EPUBFixture.File

    // MARK: ZIP

    func testStoredAndDeflatedEntriesReadBack() throws {
        let long = Data(String(repeating: "the mill at evening ", count: 400).utf8)
        let archive = try ZipArchive(data: EPUBFixture.zip([File(path: "a.txt", data: Data("plain".utf8), deflate: false),
                                                            File(path: "dir/b.txt", data: long)]))
        XCTAssertEqual(archive.entries.map(\.path), ["a.txt", "dir/b.txt"])
        XCTAssertEqual(archive.entry("dir/b.txt")?.method, 8, "deflated")
        XCTAssertLessThan(archive.entry("dir/b.txt")!.compressedSize, long.count)
        XCTAssertEqual(try archive.read("a.txt"), Data("plain".utf8))
        XCTAssertEqual(try archive.read("dir/b.txt"), long)
        XCTAssertThrowsError(try archive.read("missing.txt"))
    }

    func testACorruptEntryFailsItsChecksum() throws {
        var data = EPUBFixture.zip([File(path: "a.txt", data: Data("plain text here".utf8), deflate: false)])
        let at = data.range(of: Data("plain".utf8))!.lowerBound
        data[at] = UInt8(ascii: "P")
        let archive = try ZipArchive(data: data)
        XCTAssertThrowsError(try archive.read("a.txt")) { error in
            XCTAssertEqual(error as? ZipArchive.Failure, .corrupt("a.txt"))
        }
    }

    func testNotAZipAndATruncatedZipAreRefused() {
        XCTAssertThrowsError(try ZipArchive(data: Data("not a zip at all".utf8))) { XCTAssertEqual($0 as? ZipArchive.Failure, .notAZip) }
        let whole = EPUBFixture.epub3()
        XCTAssertThrowsError(try ZipArchive(data: whole.prefix(whole.count - 30)))
        XCTAssertThrowsError(try EPUBParser.parse(ZipArchive(data: whole.prefix(whole.count / 2)), fallbackTitle: "x"))
    }

    func testPathTraversalEntriesRefuseTheWholeArchive() {
        for name in ["../evil.txt", "OEBPS/../../evil.txt", "/etc/passwd", "C:\\evil.txt", "a\\..\\..\\b"] {
            let data = EPUBFixture.zip([EPUBFixture.mimetype, File(path: name, data: Data("x".utf8))])
            XCTAssertThrowsError(try ZipArchive(data: data), name) { error in
                guard case .unsafePath = error as? ZipArchive.Failure else { return XCTFail("\(name): \(error)") }
            }
        }
        XCTAssertEqual(ZipArchive.safePath("OEBPS/./text/a.xhtml"), "OEBPS/text/a.xhtml")
        XCTAssertEqual(ZipArchive.safePath("OEBPS\\text\\a.xhtml"), "OEBPS/text/a.xhtml")
        XCTAssertEqual(ZipArchive.safePath("images/"), "images/")
        XCTAssertNil(ZipArchive.safePath(""))
    }

    func testABookWithATraversalEntryIsUnsafe() throws {
        let url = try temporaryFile(EPUBFixture.zip([EPUBFixture.mimetype, EPUBFixture.container("content.opf"),
                                                     File(path: "../../outside.xhtml", data: Data("x".utf8))]))
        XCTAssertThrowsError(try EPUBParser.parse(url: url)) { XCTAssertEqual($0 as? EPUBError, .unsafe) }
    }

    func testExtractStaysInItsFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try ZipArchive(data: EPUBFixture.epub3()).extract(to: folder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("OEBPS/text/chapter 1.xhtml").path))
        let book = try EPUBParser.parse(EPUBFolder(root: folder), fallbackTitle: "x")
        XCTAssertEqual(book.title, "The Mill at Evening")
        XCTAssertFalse(EPUBFolder(root: folder).contains("../\(folder.lastPathComponent)/mimetype"))
    }

    // MARK: EPUB 3

    func testEPUB3MetadataSpineNavAndCover() throws {
        let book = try EPUBParser.parse(ZipArchive(data: EPUBFixture.epub3()), fallbackTitle: "file name")
        XCTAssertEqual(book.title, "The Mill at Evening")
        XCTAssertEqual(book.authors, ["Ada Lane"])
        XCTAssertEqual(book.language, "en")
        XCTAssertEqual(book.version, "3.0")
        XCTAssertEqual(book.identifier, "urn:uuid:7c9d1e6a-epub3-fixture")
        XCTAssertEqual(book.packagePath, "OEBPS/content.opf")
        XCTAssertEqual(book.spine.map(\.path), ["OEBPS/text/chapter 1.xhtml", "OEBPS/text/chapter 2.xhtml", "OEBPS/text/chapter 3.xhtml"],
                       "percent-encoded hrefs with spaces resolve to the archive's names")
        XCTAssertTrue(book.spine.allSatisfy { $0.linear && $0.size > 1000 })
        XCTAssertEqual(book.contents.map(\.title), ["Chapter 1", "Chapter 2", "Chapter 3"])
        XCTAssertEqual(book.contents.map(\.spineIndex), [0, 1, 2])
        XCTAssertEqual(book.contents.map(\.level), [0, 0, 0])
        XCTAssertEqual(book.coverPath, "OEBPS/images/cover.png")
        XCTAssertEqual(book.chapterTitle(spine: 1), "Chapter 2")
        XCTAssertEqual(book.manifest["OEBPS/style.css"], "text/css")
        XCTAssertEqual(book.bookID.count, 16)
        XCTAssertEqual(book.bookID, EPUBParser.bookID(identifier: "urn:uuid:7c9d1e6a-epub3-fixture", title: "other", authors: []),
                       "the package identifier names the book, wherever it is")
    }

    func testMissingCoverIsNil() throws {
        let book = try EPUBParser.parse(ZipArchive(data: EPUBFixture.epub3(cover: false)), fallbackTitle: "x")
        XCTAssertNil(book.coverPath)
        XCTAssertEqual(book.spine.count, 3)
    }

    // MARK: EPUB 2

    func testEPUB2MetadataNCXAndMetaCover() throws {
        let book = try EPUBParser.parse(ZipArchive(data: EPUBFixture.epub2()), fallbackTitle: "x")
        XCTAssertEqual(book.title, "Letters & Lanterns")
        XCTAssertEqual(book.authors, ["B. Hale"])
        XCTAssertEqual(book.version, "2.0")
        XCTAssertEqual(book.spine.map(\.path), ["one.html", "two.html"])
        XCTAssertEqual(book.spine.map(\.linear), [true, false])
        XCTAssertEqual(book.contents.map(\.title), ["One", "One, part two", "Two"])
        XCTAssertEqual(book.contents.map(\.level), [0, 1, 0])
        XCTAssertEqual(book.contents[1].fragment, "part2")
        XCTAssertEqual(book.contents.map(\.spineIndex), [0, 0, 1])
        XCTAssertEqual(book.coverPath, "pics/front.jpg")
    }

    func testNoIdentifierNamesTheBookByTitleAndAuthor() {
        XCTAssertEqual(EPUBParser.bookID(identifier: nil, title: "A", authors: ["B"]), EPUBParser.bookID(identifier: "", title: "A", authors: ["B"]))
        XCTAssertNotEqual(EPUBParser.bookID(identifier: nil, title: "A", authors: ["B"]), EPUBParser.bookID(identifier: nil, title: "A", authors: ["C"]))
    }

    // MARK: DRM

    private func book(adding extra: [File]) -> Data {
        // The EPUB 3 fixture's files plus `extra` (encryption.xml, rights.xml).
        let archive = try! ZipArchive(data: EPUBFixture.epub3())
        let files = archive.entries.map { File(path: $0.path, data: try! archive.read($0)) }
        return EPUBFixture.zip(files + extra)
    }

    private func encryption(_ algorithm: String, _ uri: String) -> File {
        File(path: "META-INF/encryption.xml", data: Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
              <enc:EncryptedData>
                <enc:EncryptionMethod Algorithm="\(algorithm)"/>
                <enc:CipherData><enc:CipherReference URI="\(uri)"/></enc:CipherData>
              </enc:EncryptedData>
            </encryption>
            """.utf8))
    }

    func testEncryptedContentIsCopyProtected() throws {
        let data = book(adding: [encryption("http://www.w3.org/2001/04/xmlenc#aes128-cbc", "OEBPS/text/chapter%201.xhtml")])
        let url = try temporaryFile(data)
        XCTAssertThrowsError(try EPUBParser.parse(url: url)) { error in
            XCTAssertEqual(error as? EPUBError, .copyProtected)
            XCTAssertEqual(error.localizedDescription, "This book is copy-protected and can't be opened.")
        }
    }

    func testRightsFileIsCopyProtected() {
        let data = book(adding: [File(path: "META-INF/rights.xml", data: Data("<rights/>".utf8))])
        XCTAssertThrowsError(try EPUBParser.parse(ZipArchive(data: data), fallbackTitle: "x")) {
            XCTAssertEqual($0 as? EPUBError, .copyProtected)
        }
    }

    func testFontObfuscationAloneStillOpens() throws {
        let data = book(adding: [encryption("http://www.idpf.org/2008/embedding", "OEBPS/fonts/Body.otf")])
        let book = try EPUBParser.parse(ZipArchive(data: data), fallbackTitle: "x")
        XCTAssertEqual(book.obfuscatedFonts, ["OEBPS/fonts/Body.otf"])
        XCTAssertEqual(book.spine.count, 3)
    }

    // MARK: Damage

    func testACorruptPackageIsDamaged() throws {
        var data = EPUBFixture.zip([EPUBFixture.mimetype, EPUBFixture.container("content.opf"),
                                    File(path: "content.opf", data: Data("<package version=\"3.0\"></package>".utf8), deflate: false)])
        let at = data.range(of: Data("<package".utf8))!.lowerBound
        data[at + 1] = UInt8(ascii: "q")
        XCTAssertThrowsError(try EPUBParser.parse(ZipArchive(data: data), fallbackTitle: "x")) { XCTAssertEqual($0 as? EPUBError, .damaged) }
    }

    func testNoContainerIsNotAnEPUB() {
        let data = EPUBFixture.zip([EPUBFixture.mimetype, File(path: "hello.txt", data: Data("hi".utf8))])
        XCTAssertThrowsError(try EPUBParser.parse(ZipArchive(data: data), fallbackTitle: "x")) { XCTAssertEqual($0 as? EPUBError, .notAnEPUB) }
    }

    func testAnEmptySpineHasNoText() {
        let data = EPUBFixture.zip([EPUBFixture.mimetype, EPUBFixture.container("p.opf"), File(path: "p.opf", data: Data("""
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata/><manifest/><spine/></package>
            """.utf8))])
        XCTAssertThrowsError(try EPUBParser.parse(ZipArchive(data: data), fallbackTitle: "x")) { XCTAssertEqual($0 as? EPUBError, .noText) }
    }

    // MARK: Paths and entities

    func testHrefResolution() {
        XCTAssertEqual(EPUBPath.resolve("text/chapter%201.xhtml#p3", relativeTo: "OEBPS")?.path, "OEBPS/text/chapter 1.xhtml")
        XCTAssertEqual(EPUBPath.resolve("text/chapter%201.xhtml#p3", relativeTo: "OEBPS")?.fragment, "p3")
        XCTAssertEqual(EPUBPath.resolve("../images/a.png", relativeTo: "OEBPS/text")?.path, "OEBPS/images/a.png")
        XCTAssertEqual(EPUBPath.resolve("./a.xhtml?x=1", relativeTo: "")?.path, "a.xhtml")
        XCTAssertNil(EPUBPath.resolve("../outside.xhtml", relativeTo: ""))
        XCTAssertNil(EPUBPath.resolve("https://example.com/a.xhtml", relativeTo: "OEBPS"))
        XCTAssertNil(EPUBPath.resolve("mailto:a@b.c", relativeTo: "OEBPS"))
        XCTAssertNil(EPUBPath.resolve("  ", relativeTo: "OEBPS"))
    }

    func testHTMLEntitiesBecomeXML() {
        XCTAssertEqual(MiniXML.replacingNamedEntities("a&nbsp;b &amp; c&mdash;d &unknown; e"), "a&#160;b &amp; c&#8212;d   e")
        let nav = MiniXML.parse(Data("<html><body><nav><ol><li><a href=\"a.xhtml\">One&nbsp;Two</a></li></ol></nav></body></html>".utf8), html: true)
        XCTAssertEqual(nav?.descendants("a").first?.allText, "One\u{00A0}Two")
    }

    func testProgressWeighsSpineItemsBySize() throws {
        let book = try EPUBParser.parse(ZipArchive(data: EPUBFixture.epub3()), fallbackTitle: "x")
        XCTAssertEqual(book.progress(spine: 0, fraction: 0), 0)
        XCTAssertEqual(book.progress(spine: 2, fraction: 1), 1, accuracy: 0.0001)
        XCTAssertEqual(book.progress(spine: 1, fraction: 0.5), 0.5, accuracy: 0.02)
    }

    private func temporaryFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("book-\(UUID().uuidString).epub")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
