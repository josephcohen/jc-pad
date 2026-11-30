import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest

/// The pen on a picture (2026-11-17, Eddie: “there is a png and i want to draw on it”): a project's
/// picture, or one chosen in Import to Annotate, becomes a one-page PDF of itself in a document
/// package, like a project's PDF: the page is the picture's size, upright as it is meant to be
/// seen, capped for very large photos; the picture is never written; the pen on the same picture
/// reopens its one markup. And the pen's rule: it shows only where a PDF or a picture is on screen.
/// Temp libraries only.
@MainActor
final class PictureAnnotateTests: XCTestCase {
    private var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        super.tearDown()
    }

    private func temp(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ec-picture-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folders.append(url)
        return url
    }

    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    // MARK: Fixtures

    /// A white picture `width` × `height` pixels with a red block in its stored top-left corner.
    private static func picture(width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        // CoreGraphics' origin is the bottom left: the block at the top left of the stored pixels.
        let block = min(width, height) / 4
        context.fill(CGRect(x: 0, y: height - block, width: block, height: block))
        return context.makeImage()!
    }

    private static func encode(_ image: CGImage, as type: UTType, orientation: Int? = nil) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil)!
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// The PDF's one page drawn at `scale`, and whether the pixel at the normalized point is red.
    private static func isRed(_ pdf: Data, at point: CGPoint, scale: CGFloat = 0.25) throws -> Bool {
        let document = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: pdf as CFData)!))
        let page = try XCTUnwrap(document.page(at: 1))
        let box = page.getBoxRect(.mediaBox)
        let width = Int(box.width * scale), height = Int(box.height * scale)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        context.drawPDFPage(page)
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        // Row 0 of the buffer is the top of the page.
        let x = Int(point.x * CGFloat(width - 1)), y = Int(point.y * CGFloat(height - 1))
        let pixel = bytes + (y * width + x) * 4
        return pixel[0] > 200 && pixel[1] < 60 && pixel[2] < 60
    }

    private static func pageSize(_ pdf: Data) throws -> CGSize {
        let document = try XCTUnwrap(PDFDocument(data: pdf))
        XCTAssertEqual(document.pageCount, 1, "one page")
        return try XCTUnwrap(document.page(at: 0)).bounds(for: .mediaBox).size
    }

    // MARK: What can be drawn on

    func testKinds() {
        for name in ["photo.png", "Photo.PNG", "a.jpg", "b.jpeg", "IMG_1.HEIC", "scan.tiff", "c.gif"] {
            XCTAssertEqual(AnnotatableFile.kind(of: "Projects/Trip/\(name)"), .picture, name)
        }
        XCTAssertEqual(AnnotatableFile.kind(of: "Deck.pdf"), .pdf)
        XCTAssertEqual(AnnotatableFile.kind(of: "Deck.PDF"), .pdf)
        for name in ["note.md", "data.csv", "clip.mov", "song.m4a", "logo.svg", "noextension", "Book.epub"] {
            XCTAssertNil(AnnotatableFile.kind(of: name), name)
        }
    }

    /// The pen shows only where a PDF or a picture is on screen, listed and downloaded.
    func testThePenShowsOnlyOnADrawableFile() {
        let png = ProjectItem(type: .file, title: "Photo", target: "Projects/Trip/photo.png", subtitle: "")
        let pdf = ProjectItem(type: .file, title: "Deck", target: "Deck.pdf", subtitle: "")
        func pen(_ item: ProjectItem?, covered: Bool = false, listed: Bool = true, downloaded: Bool = true) -> ProjectItem? {
            AnnotatableFile.penFile(preview: item, coveredByPage: covered, listed: listed, downloaded: downloaded)
        }
        XCTAssertEqual(pen(png), png, "a picture")
        XCTAssertEqual(pen(pdf), pdf, "a PDF")
        XCTAssertNil(pen(nil), "no file on screen (Home, a list, a project page, a note: its own Mark Up)")
        XCTAssertNil(pen(ProjectItem(type: .file, title: "Data", target: "Projects/Trip/data.csv", subtitle: "")), "another file")
        XCTAssertNil(pen(ProjectItem(type: .link, title: "Site", target: "https://example.com/a.png", subtitle: "")), "a link")
        XCTAssertNil(pen(ProjectItem(type: .synthesis, title: "AI Doc", target: "Projects/Trip/AI Doc.md", subtitle: "")), "the AI Doc")
        XCTAssertNil(pen(png, covered: true), "Insights, Highlights or Read All covers it")
        XCTAssertNil(pen(png, listed: false), "gone from its folder")
        XCTAssertNil(pen(png, downloaded: false), "still downloading from iCloud")
    }

    // MARK: The page

    func testThePageIsThePicturesSizeUprightAndCapped() {
        XCTAssertEqual(PicturePDF.pageSize(width: 4032, height: 3024, orientation: 1), CGSize(width: 4032, height: 3024), "full size")
        XCTAssertEqual(PicturePDF.pageSize(width: 4032, height: 3024, orientation: 6), CGSize(width: 3024, height: 4032), "turned")
        XCTAssertEqual(PicturePDF.pageSize(width: 4032, height: 3024, orientation: 8), CGSize(width: 3024, height: 4032), "turned")
        XCTAssertEqual(PicturePDF.pageSize(width: 4032, height: 3024, orientation: 3), CGSize(width: 4032, height: 3024), "upside down")
        XCTAssertEqual(PicturePDF.pageSize(width: 8064, height: 6048, orientation: 1), CGSize(width: 4096, height: 3072), "a 48 MP photo, capped")
        XCTAssertEqual(PicturePDF.pageSize(width: 100, height: 8000, orientation: 1), CGSize(width: 51, height: 4096), "aspect kept")
        XCTAssertEqual(PicturePDF.pageSize(width: 0, height: 10, orientation: 1), .zero)
    }

    func testAPNGBecomesOnePageOfItsSize() throws {
        let png = Self.encode(Self.picture(width: 640, height: 480), as: .png)
        let pdf = try PicturePDF.pdfData(fromPicture: png)
        XCTAssertEqual(try Self.pageSize(pdf), CGSize(width: 640, height: 480))
        XCTAssertTrue(try Self.isRed(pdf, at: CGPoint(x: 0.05, y: 0.05)), "the block at the top left")
        XCTAssertFalse(try Self.isRed(pdf, at: CGPoint(x: 0.95, y: 0.95)))
        XCTAssertNotNil(PDFDocument(data: pdf), "the annotator's PDFKit reads it")
    }

    /// A photo stored sideways with EXIF orientation 6 (turn 90° clockwise to view) is upright on
    /// the page: the stored top-left block shows at the top right.
    func testAnEXIFRotatedPhotoIsUpright() throws {
        let jpeg = Self.encode(Self.picture(width: 400, height: 200), as: .jpeg, orientation: 6)
        let pdf = try PicturePDF.pdfData(fromPicture: jpeg)
        XCTAssertEqual(try Self.pageSize(pdf), CGSize(width: 200, height: 400))
        XCTAssertTrue(try Self.isRed(pdf, at: CGPoint(x: 0.95, y: 0.05)), "turned clockwise: top right")
        XCTAssertFalse(try Self.isRed(pdf, at: CGPoint(x: 0.05, y: 0.05)))
    }

    /// An upright JPEG within the cap is embedded as it is: its own JPEG bytes, not re-encoded.
    func testAnUprightJPEGIsEmbeddedAsItIs() throws {
        let jpeg = Self.encode(Self.picture(width: 1200, height: 900), as: .jpeg)
        let pdf = try PicturePDF.pdfData(fromPicture: jpeg)
        XCTAssertEqual(try Self.pageSize(pdf), CGSize(width: 1200, height: 900))
        XCTAssertNotNil(pdf.range(of: Data("/DCTDecode".utf8)), "JPEG data in the PDF")
        XCTAssertNotNil(pdf.range(of: jpeg.prefix(64)), "the picture's own bytes")
    }

    func testAVeryLargePictureIsCappedKeepingItsShape() throws {
        let png = Self.encode(Self.picture(width: 6000, height: 1500), as: .png)
        let pdf = try PicturePDF.pdfData(fromPicture: png)
        XCTAssertEqual(try Self.pageSize(pdf), CGSize(width: 4096, height: 1024))
        XCTAssertTrue(try Self.isRed(pdf, at: CGPoint(x: 0.01, y: 0.05), scale: 0.1))
    }

    func testSomethingThatIsNotAPictureSaysSo() {
        XCTAssertThrowsError(try PicturePDF.pdfData(fromPicture: Data("not a picture".utf8))) {
            XCTAssertEqual($0 as? MarkupError, .unreadablePicture)
            XCTAssertEqual(($0 as? LocalizedError)?.errorDescription, "That picture isn't one EC Pad can open.")
        }
    }

    // MARK: Through the app

    /// The pen on a project's picture: a document package with a one-page PDF of it, marked with
    /// its source file; the picture untouched; the pen again opens the same markup.
    func testAProjectPictureOpensItsOneMarkupAndStaysUntouched() async throws {
        let root = try temp("library")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Work"), withIntermediateDirectories: true)
        let picture = root.appendingPathComponent("Work/photo.png")
        let bytes = Self.encode(Self.picture(width: 320, height: 240), as: .png)
        try bytes.write(to: picture)
        let modified = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: picture.path)[.modificationDate] as? Date)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        defer { model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        await model.markup.waitForReload()
        let item = ProjectItem(type: .file, title: "photo", target: "Work/photo.png", subtitle: "")

        model.annotateProjectFile(item)
        try await until { model.markup.selected != nil }
        let first = try XCTUnwrap(model.markup.selected)
        XCTAssertTrue(first.isDocument)
        XCTAssertEqual(first.sourceFile, "Work/photo.png")
        XCTAssertEqual(first.title, "photo")
        let folder = MarkupStore.folder(id: first.id, in: MarkupStore.root(in: root))
        let pdf = try Data(contentsOf: folder.appendingPathComponent(MarkupStore.pdfName))
        XCTAssertEqual(try Self.pageSize(pdf), CGSize(width: 320, height: 240))
        XCTAssertEqual(try Data(contentsOf: picture), bytes, "the picture is never written")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: picture.path)[.modificationDate] as? Date, modified)
        model.markup.selected = nil
        await model.markup.waitForReload()
        XCTAssertTrue(model.fileHasMarkup("Work/photo.png"), "its pen shows the marks")

        model.annotateProjectFile(item)
        try await until { model.markup.selected != nil }
        XCTAssertEqual(model.markup.selected?.id, first.id, "the picture's own markup, not a second copy")
        await model.markup.waitForReload()
        XCTAssertEqual(model.markup.packages.filter(\.isDocument).count, 1)
        XCTAssertEqual(try Data(contentsOf: picture), bytes)
    }

    /// Import to Annotate's picker takes a picture too: it opens as a one-page copy, like a PDF.
    func testImportToAnnotateTakesAPicture() async throws {
        let root = try temp("library")
        let outside = try temp("files").appendingPathComponent("Whiteboard.jpg")
        let bytes = Self.encode(Self.picture(width: 800, height: 600), as: .jpeg)
        try bytes.write(to: outside)
        let model = AppModel(lock: AppLock(enabled: false), connectionURL: { $0.appendingPathComponent("support/c.json") })
        defer { model.libraryAI.cancel() }
        await model.openLibrary(root, persist: false)
        await model.markup.waitForReload()

        let package = try await model.importPDFToAnnotate(from: outside)
        XCTAssertTrue(package.isDocument)
        XCTAssertEqual(package.title, "Whiteboard")
        // 2026-11-18: kept in the library as a file (All lists it), the markup that file's.
        XCTAssertEqual(package.sourceFile, "Whiteboard.jpg", "from Files: kept at the root, like a chosen PDF")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Whiteboard.jpg")), bytes)
        let pdf = try Data(contentsOf: MarkupStore.folder(id: package.id, in: MarkupStore.root(in: root)).appendingPathComponent(MarkupStore.pdfName))
        XCTAssertEqual(try Self.pageSize(pdf), CGSize(width: 800, height: 600))
        XCTAssertEqual(try Data(contentsOf: outside), bytes, "the chosen file stays as it is")
    }
}
