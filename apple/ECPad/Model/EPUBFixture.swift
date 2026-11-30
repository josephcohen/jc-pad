#if DEBUG
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Small EPUBs built in memory for tests and the Simulator (`-ecpad.bookTestFixture YES`): ZIPs of
/// any files (stored or raw DEFLATE) and a sample book. Debug builds only.
enum EPUBFixture {
    struct File {
        var path: String
        var data: Data
        var deflate = true
    }

    /// A ZIP of `files` in order (`mimetype` first and stored, as EPUB asks), written by the app's
    /// own `ZipWriter`, names exactly as given (tests forge hostile names for the reader).
    static func zip(_ files: [File]) -> Data {
        let writer = ZipWriter(uncheckedNamesAt: Date())
        for file in files { try! writer.add(file.path, data: file.data, deflate: file.deflate) }
        try! writer.finish()
        return writer.data
    }

    // MARK: Books

    static func container(_ opf: String) -> File {
        File(path: "META-INF/container.xml", data: Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="\(opf)" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """.utf8))
    }

    static let mimetype = File(path: "mimetype", data: Data("application/epub+zip".utf8), deflate: false)

    /// A chapter: a heading and `paragraphs` paragraphs of plain prose (numbered, so tests can find them).
    static func chapter(_ title: String, paragraphs: [String]) -> Data {
        let body = paragraphs.map { "<p>\($0)</p>" }.joined(separator: "\n")
        return Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
            <head><title>\(title)</title><link rel="stylesheet" href="../style.css"/></head>
            <body><h1>\(title)</h1>
            \(body)
            </body></html>
            """.utf8)
    }

    /// Prose for chapter `n`: enough sentences to fill several pages on a phone.
    static func paragraphs(chapter n: Int, count: Int = 14) -> [String] {
        (1...count).map { index in
            "Chapter \(n) paragraph \(index). The river ran slow past the mill where the lanterns were lit each evening, "
                + "and the keeper wrote in the ledger what the day had carried down from the hills: timber, letters, "
                + "a cart wheel, once a violin with no strings. Nobody claimed it, so it stayed on the shelf by the door."
        }
    }

    /// An EPUB 3 book with a nav document and a cover (`Text Fixture`), or without a cover.
    static func epub3(title: String = "The Mill at Evening", author: String = "Ada Lane",
                      identifier: String = "urn:uuid:7c9d1e6a-epub3-fixture", chapters: Int = 3, cover: Bool = true) -> Data {
        var manifest = """
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="css" href="style.css" media-type="text/css"/>
            """
        var spine = ""
        var nav = ""
        var files: [File] = [mimetype, container("OEBPS/content.opf")]
        for n in 1...chapters {
            manifest += "\n<item id=\"c\(n)\" href=\"text/chapter%20\(n).xhtml\" media-type=\"application/xhtml+xml\"/>"
            spine += "<itemref idref=\"c\(n)\"/>"
            nav += "<li><a href=\"text/chapter%20\(n).xhtml\">Chapter \(n)</a></li>"
            files.append(File(path: "OEBPS/text/chapter \(n).xhtml", data: chapter("Chapter \(n)", paragraphs: paragraphs(chapter: n))))
        }
        if cover {
            manifest += "\n<item id=\"cover\" href=\"images/cover.png\" media-type=\"image/png\" properties=\"cover-image\"/>"
            files.append(File(path: "OEBPS/images/cover.png", data: coverPNG(title: title), deflate: false))
        }
        files.append(File(path: "OEBPS/style.css", data: Data("body { font-family: serif; color: #333; } p { text-indent: 1em; }".utf8)))
        files.append(File(path: "OEBPS/nav.xhtml", data: Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
            <head><title>Contents</title></head>
            <body><nav epub:type="toc" id="toc"><h1>Contents</h1><ol>\(nav)</ol></nav></body></html>
            """.utf8)))
        files.insert(File(path: "OEBPS/content.opf", data: Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="bookid">\(identifier)</dc:identifier>
                <dc:title>\(title)</dc:title>
                <dc:creator>\(author)</dc:creator>
                <dc:language>en</dc:language>
              </metadata>
              <manifest>\(manifest)</manifest>
              <spine>\(spine)</spine>
            </package>
            """.utf8)), at: 2)
        return zip(files)
    }

    /// An EPUB 2 book with an NCX table of contents and `<meta name="cover">`.
    static func epub2(title: String = "Letters &amp; Lanterns", author: String = "B. Hale") -> Data {
        let files: [File] = [
            mimetype, container("content.opf"),
            File(path: "content.opf", data: Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <package xmlns="http://www.idpf.org/2007/opf" xmlns:opf="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
                  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                    <dc:title>\(title)</dc:title>
                    <dc:creator opf:role="aut">\(author)</dc:creator>
                    <dc:identifier id="uid">isbn-0000-epub2</dc:identifier>
                    <meta name="cover" content="cover-img"/>
                  </metadata>
                  <manifest>
                    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
                    <item id="one" href="one.html" media-type="application/xhtml+xml"/>
                    <item id="two" href="two.html" media-type="application/xhtml+xml"/>
                    <item id="cover-img" href="pics/front.jpg" media-type="image/jpeg"/>
                  </manifest>
                  <spine toc="ncx"><itemref idref="one"/><itemref idref="two" linear="no"/></spine>
                </package>
                """.utf8)),
            File(path: "toc.ncx", data: Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><navMap>
                  <navPoint id="p1" playOrder="1"><navLabel><text>One</text></navLabel><content src="one.html"/>
                    <navPoint id="p1a" playOrder="2"><navLabel><text>One, part two</text></navLabel><content src="one.html#part2"/></navPoint>
                  </navPoint>
                  <navPoint id="p2" playOrder="3"><navLabel><text>Two</text></navLabel><content src="two.html"/></navPoint>
                </navMap></ncx>
                """.utf8)),
            File(path: "one.html", data: chapter("One", paragraphs: paragraphs(chapter: 1, count: 3))),
            File(path: "two.html", data: chapter("Two", paragraphs: paragraphs(chapter: 2, count: 3))),
            File(path: "pics/front.jpg", data: Data([0xFF, 0xD8, 0xFF, 0xD9]), deflate: false),
        ]
        return zip(files)
    }

    /// A tiny cover: a gray panel with the title's first letter shapes (no text rendering needed).
    static func coverPNG(title: String) -> Data {
        let width = 120, height = 180
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return Data() }
        context.setFillColor(gray: 0.85, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 0.25, alpha: 1)
        context.fill(CGRect(x: 16, y: 110, width: 88, height: 10))
        context.fill(CGRect(x: 16, y: 90, width: 60, height: 6))
        guard let image = context.makeImage() else { return Data() }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }
}
#endif
