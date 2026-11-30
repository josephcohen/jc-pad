import CryptoKit
import Foundation

/// A DRM-free EPUB 2 or 3 book as EC Pad reads it: the package's metadata, the reading order
/// (spine), the table of contents (EPUB 3 nav, else the EPUB 2 NCX) and the cover. Every path is
/// a normalized path inside the container. Pure; parsed by `EPUBParser`, tested in `EPUBTests`.
struct EPUBBook: Equatable, Sendable {
    struct SpineItem: Equatable, Sendable {
        var id: String
        var path: String
        var mediaType: String
        var linear: Bool
        /// Unpacked bytes (for progress through the book); 0 when unknown.
        var size: Int
    }

    struct ContentsEntry: Equatable, Sendable, Identifiable {
        var id: Int
        var title: String
        var path: String
        var fragment: String?
        /// 0 for a top-level entry.
        var level: Int
        /// The spine item `path` is, when it is one.
        var spineIndex: Int?
    }

    /// Stable for the same book in any folder and on any device (`EPUBParser.bookID`).
    var bookID: String
    var identifier: String?
    var title: String
    var authors: [String]
    var language: String?
    var version: String
    var packagePath: String
    var spine: [SpineItem]
    var contents: [ContentsEntry]
    var coverPath: String?
    /// Fonts obfuscated by the publisher (not DRM): left out, the reader's font is used.
    var obfuscatedFonts: Set<String>
    /// Every manifest path with its media type (what the reader may serve).
    var manifest: [String: String]

    var author: String { authors.joined(separator: ", ") }

    /// The contents entry that starts at or before `spine` (its chapter title), else nil.
    func chapterTitle(spine index: Int) -> String? {
        contents.first { $0.spineIndex == index }?.title
            ?? contents.last { ($0.spineIndex ?? Int.max) < index }?.title
    }

    /// How far through the book a point is, 0…1, by the spine items' sizes.
    func progress(spine index: Int, fraction: Double) -> Double {
        guard !spine.isEmpty else { return 0 }
        let sizes = spine.map { max($0.size, 1) }
        let total = Double(sizes.reduce(0, +))
        let clamped = min(max(index, 0), spine.count - 1)
        let before = Double(sizes.prefix(clamped).reduce(0, +))
        return min(1, max(0, (before + Double(sizes[clamped]) * min(max(fraction, 0), 1)) / total))
    }
}

/// Why a book can't be opened, in the writer's words.
enum EPUBError: LocalizedError, Equatable {
    case notAnEPUB, copyProtected, damaged, unsafe, noText, tooLarge

    var errorDescription: String? {
        switch self {
        case .notAnEPUB: "This file isn't an EPUB book."
        case .copyProtected: "This book is copy-protected and can't be opened."
        case .damaged: "This book is damaged and can't be opened."
        case .unsafe: "This book holds files JC Pad won't unpack, so it can't be opened."
        case .noText: "This book has no pages to read."
        case .tooLarge: "This book is too large to open."
        }
    }

    static func from(_ failure: ZipArchive.Failure) -> EPUBError {
        switch failure {
        case .notAZip: .notAnEPUB
        case .unsafePath: .unsafe
        case .tooLarge: .tooLarge
        case .encrypted: .copyProtected
        case .corrupt, .unsupported, .missing: .damaged
        }
    }
}

/// Where a book's files come from: its ZIP, or a folder (an unpacked copy, or an `.epub` folder).
protocol EPUBSource: Sendable {
    func contains(_ path: String) -> Bool
    func read(_ path: String) throws -> Data
    func size(_ path: String) -> Int
}

extension ZipArchive: EPUBSource {
    func size(_ path: String) -> Int { entry(path)?.size ?? 0 }
}

/// A book's files in a folder; reads never leave it.
struct EPUBFolder: EPUBSource {
    let root: URL

    private func url(_ path: String) -> URL? {
        guard let safe = ZipArchive.safePath(path), !safe.hasSuffix("/") else { return nil }
        let url = root.appendingPathComponent(safe).standardizedFileURL
        return url.path.hasPrefix(root.standardizedFileURL.path + "/") ? url : nil
    }

    func contains(_ path: String) -> Bool {
        url(path).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    func read(_ path: String) throws -> Data {
        guard let url = url(path) else { throw ZipArchive.Failure.unsafePath(path) }
        do { return try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw ZipArchive.Failure.missing(path) }
    }

    func size(_ path: String) -> Int {
        guard let url = url(path) else { return 0 }
        return ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
    }
}

/// Paths inside the container. Pure.
enum EPUBPath {
    /// `href` (percent-encoded, maybe with `#fragment`) relative to the folder `base` ("" = root),
    /// as a container path and its fragment; nil when it leaves the container or is a URL.
    static func resolve(_ href: String, relativeTo base: String) -> (path: String, fragment: String?)? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let scheme = trimmed.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression), !scheme.isEmpty { return nil }
        var rest = Substring(trimmed)
        var fragment: String?
        if let hash = rest.firstIndex(of: "#") {
            let value = String(rest[rest.index(after: hash)...])
            fragment = value.isEmpty ? nil : (value.removingPercentEncoding ?? value)
            rest = rest[..<hash]
        }
        if let query = rest.firstIndex(of: "?") { rest = rest[..<query] }
        let decoded = String(rest).removingPercentEncoding ?? String(rest)
        var parts = decoded.hasPrefix("/") ? [] : base.split(separator: "/").map(String.init)
        for part in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else {
                parts.append(String(part))
            }
        }
        guard !parts.isEmpty || fragment != nil else { return nil }
        return (parts.joined(separator: "/"), fragment)
    }

    static func folder(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}

/// Reads a book's container. Pure (given its source).
enum EPUBParser {
    static let obfuscationAlgorithms: Set<String> = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"]

    static func parse(url: URL) throws -> EPUBBook {
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue {
            return try parse(EPUBFolder(root: url), fallbackTitle: url.deletingPathExtension().lastPathComponent)
        }
        let archive: ZipArchive
        do { archive = try ZipArchive(url: url) }
        catch let failure as ZipArchive.Failure { throw EPUBError.from(failure) }
        catch { throw EPUBError.notAnEPUB }
        return try parse(archive, fallbackTitle: url.deletingPathExtension().lastPathComponent)
    }

    static func parse(_ source: EPUBSource, fallbackTitle: String) throws -> EPUBBook {
        do { return try parseSource(source, fallbackTitle: fallbackTitle) }
        catch let failure as ZipArchive.Failure { throw EPUBError.from(failure) }
    }

    private static func parseSource(_ source: EPUBSource, fallbackTitle: String) throws -> EPUBBook {
        let obfuscated = try protection(source)
        guard source.contains("META-INF/container.xml"),
              let container = MiniXML.parse(try source.read("META-INF/container.xml")) else { throw EPUBError.notAnEPUB }
        let rootfiles = container.descendants("rootfile")
        let chosen = rootfiles.first { $0["media-type"] == "application/oebps-package+xml" } ?? rootfiles.first
        guard let fullPath = chosen?["full-path"], let packagePath = EPUBPath.resolve(fullPath, relativeTo: "")?.path,
              source.contains(packagePath) else { throw EPUBError.notAnEPUB }
        guard let package = MiniXML.parse(try source.read(packagePath)), package.name == "package" else { throw EPUBError.damaged }
        let base = EPUBPath.folder(of: packagePath)

        // Metadata.
        let metadata = package.child("metadata")
        let title = metadata?.children("title").map(\.allText.collapsingWhitespace).first { !$0.isEmpty } ?? fallbackTitle
        let authors = metadata?.children("creator").map(\.allText.collapsingWhitespace).filter { !$0.isEmpty } ?? []
        let language = metadata?.children("language").map(\.allText.collapsingWhitespace).first { !$0.isEmpty }
        let identifiers = metadata?.children("identifier") ?? []
        let unique = package["unique-identifier"]
        let identifier = (identifiers.first { unique != nil && $0["id"] == unique } ?? identifiers.first)?.allText
            .collapsingWhitespace

        // Manifest.
        struct Item { var id: String; var path: String; var mediaType: String; var properties: [String] }
        var items: [String: Item] = [:]
        var manifest: [String: String] = [:]
        for node in package.child("manifest")?.children("item") ?? [] {
            guard let id = node["id"], let href = node["href"], let resolved = EPUBPath.resolve(href, relativeTo: base) else { continue }
            let item = Item(id: id, path: resolved.path, mediaType: node["media-type"] ?? "",
                            properties: (node["properties"] ?? "").split(separator: " ").map(String.init))
            items[id] = item
            manifest[item.path] = item.mediaType
        }

        // Spine.
        let spineNode = package.child("spine")
        let spine: [EPUBBook.SpineItem] = (spineNode?.children("itemref") ?? []).compactMap { ref in
            guard let idref = ref["idref"], let item = items[idref], source.contains(item.path) else { return nil }
            return EPUBBook.SpineItem(id: item.id, path: item.path, mediaType: item.mediaType,
                                      linear: ref["linear"] != "no", size: source.size(item.path))
        }
        guard !spine.isEmpty else { throw EPUBError.noText }

        // Contents: EPUB 3's nav document, else the NCX the spine names (or any NCX).
        var contents: [(title: String, path: String, fragment: String?, level: Int)] = []
        if let nav = items.values.first(where: { $0.properties.contains("nav") }), source.contains(nav.path),
           let document = MiniXML.parse(try source.read(nav.path), html: true) {
            contents = navEntries(document, base: EPUBPath.folder(of: nav.path))
        }
        if contents.isEmpty {
            let ncx = spineNode?["toc"].flatMap { items[$0] }
                ?? items.values.first { $0.mediaType == "application/x-dtbncx+xml" }
            if let ncx, source.contains(ncx.path), let document = MiniXML.parse(try source.read(ncx.path)) {
                contents = ncxEntries(document, base: EPUBPath.folder(of: ncx.path))
            }
        }
        let spineIndex = Dictionary(spine.enumerated().map { ($0.element.path, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let entries = contents.enumerated().map { index, entry in
            EPUBBook.ContentsEntry(id: index, title: entry.title, path: entry.path, fragment: entry.fragment,
                                   level: entry.level, spineIndex: spineIndex[entry.path])
        }

        // Cover: EPUB 3's cover-image, EPUB 2's <meta name="cover">, else an image named so.
        let isImage: (Item) -> Bool = { $0.mediaType.hasPrefix("image/") }
        let coverMeta = metadata?.children("meta").first { $0["name"] == "cover" }?["content"]
        let cover = items.values.first { $0.properties.contains("cover-image") && isImage($0) }
            ?? coverMeta.flatMap { items[$0] }.flatMap { isImage($0) ? $0 : nil }
            ?? items.values.sorted { $0.path < $1.path }.first { isImage($0) && ($0.id.lowercased().contains("cover") || $0.path.lowercased().contains("cover")) }

        return EPUBBook(bookID: bookID(identifier: identifier, title: title, authors: authors),
                        identifier: identifier, title: title,
                        authors: authors, language: language, version: package["version"] ?? "2.0",
                        packagePath: packagePath, spine: spine, contents: entries,
                        coverPath: cover.flatMap { source.contains($0.path) ? $0.path : nil },
                        obfuscatedFonts: obfuscated, manifest: manifest)
    }

    /// The same book (its package identifier, else its title and authors) gets the same id in any
    /// folder and on any device: its reading place, highlights and margin notes follow it.
    static func bookID(identifier: String?, title: String, authors: [String]) -> String {
        let key = identifier.flatMap { $0.isEmpty ? nil : "id:\($0)" } ?? "title:\(title)\u{0}\(authors.joined(separator: "\u{0}"))"
        return SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Throws `.copyProtected` for DRM (`rights.xml`, or `encryption.xml` encrypting anything but
    /// with font obfuscation); returns the obfuscated fonts, which the reader leaves out.
    static func protection(_ source: EPUBSource) throws -> Set<String> {
        if source.contains("META-INF/rights.xml") { throw EPUBError.copyProtected }
        guard source.contains("META-INF/encryption.xml") else { return [] }
        guard let encryption = MiniXML.parse(try source.read("META-INF/encryption.xml")) else { throw EPUBError.copyProtected }
        var fonts: Set<String> = []
        for item in encryption.descendants("EncryptedData") {
            let algorithm = item.descendants("EncryptionMethod").first?["Algorithm"] ?? ""
            let uri = item.descendants("CipherReference").first?["URI"] ?? ""
            guard obfuscationAlgorithms.contains(algorithm) else { throw EPUBError.copyProtected }
            if let path = EPUBPath.resolve(uri, relativeTo: "")?.path { fonts.insert(path) }
        }
        return fonts
    }

    private static func navEntries(_ document: MiniXML.Node, base: String) -> [(title: String, path: String, fragment: String?, level: Int)] {
        let navs = document.descendants("nav")
        guard let toc = navs.first(where: { ($0["type"] ?? "").split(separator: " ").contains("toc") }) ?? navs.first,
              let list = toc.descendants("ol").first else { return [] }
        var result: [(title: String, path: String, fragment: String?, level: Int)] = []
        func walk(_ list: MiniXML.Node, level: Int) {
            for item in list.children("li") {
                let link = item.children.first { $0.name == "a" || $0.name == "span" }
                let title = (link?.allText ?? "").collapsingWhitespace
                if let href = link?["href"], let resolved = EPUBPath.resolve(href, relativeTo: base), !title.isEmpty {
                    result.append((title, resolved.path, resolved.fragment, level))
                }
                for nested in item.children("ol") { walk(nested, level: level + 1) }
            }
        }
        walk(list, level: 0)
        return result
    }

    private static func ncxEntries(_ document: MiniXML.Node, base: String) -> [(title: String, path: String, fragment: String?, level: Int)] {
        guard let map = document.descendants("navMap").first else { return [] }
        var result: [(title: String, path: String, fragment: String?, level: Int)] = []
        func walk(_ node: MiniXML.Node, level: Int) {
            for point in node.children("navPoint") {
                let title = (point.child("navLabel")?.descendants("text").first?.allText ?? "").collapsingWhitespace
                if let src = point.child("content")?["src"], let resolved = EPUBPath.resolve(src, relativeTo: base), !title.isEmpty {
                    result.append((title, resolved.path, resolved.fragment, level))
                }
                walk(point, level: level + 1)
            }
        }
        walk(map, level: 0)
        return result
    }
}

/// A small DOM over `XMLParser`, enough for container.xml, the OPF, NCX, nav and encryption.xml.
/// Element names are local (namespaces dropped); an attribute is found by its qualified or local
/// name. `html` first turns HTML's named entities (`&nbsp;`) into characters XML accepts.
enum MiniXML {
    final class Node {
        let name: String
        let attributes: [String: String]
        var children: [Node] = []
        var text = ""

        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }

        subscript(_ attribute: String) -> String? { attributes[attribute] }

        func child(_ name: String) -> Node? { children.first { $0.name == name } }
        func children(_ name: String) -> [Node] { children.filter { $0.name == name } }
        func descendants(_ name: String) -> [Node] {
            children.flatMap { ($0.name == name ? [$0] : []) + $0.descendants(name) }
        }
        /// Its own text and every descendant's, in order.
        var allText: String { text + children.map(\.allText).joined() }
    }

    static func parse(_ data: Data, html: Bool = false) -> Node? {
        var data = data
        if html, var source = String(data: data, encoding: .utf8) {
            source = replacingNamedEntities(source)
            data = Data(source.utf8)
        }
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        guard parser.parse() || builder.root != nil, let root = builder.root else { return nil }
        return root
    }

    /// HTML named entities XML doesn't know become numeric references (unknown ones a space). Pure.
    static func replacingNamedEntities(_ source: String) -> String {
        guard source.contains("&") else { return source }
        let known: [String: Int] = ["nbsp": 160, "ensp": 8194, "emsp": 8195, "thinsp": 8201, "mdash": 8212, "ndash": 8211,
                                    "hellip": 8230, "lsquo": 8216, "rsquo": 8217, "ldquo": 8220, "rdquo": 8221,
                                    "laquo": 171, "raquo": 187, "copy": 169, "reg": 174, "trade": 8482, "middot": 183,
                                    "bull": 8226, "eacute": 233, "egrave": 232, "aacute": 225, "agrave": 224,
                                    "ouml": 246, "uuml": 252, "auml": 228, "ccedil": 231, "shy": 173, "zwnj": 8204]
        let xml: Set<String> = ["amp", "lt", "gt", "quot", "apos"]
        guard let regex = try? NSRegularExpression(pattern: "&([A-Za-z][A-Za-z0-9]*);") else { return source }
        let ns = source as NSString
        var result = ""
        var last = 0
        for match in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: match.range(at: 1))
            guard !xml.contains(name) else { continue }
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            result += known[name].map { "&#\($0);" } ?? " "
            last = NSMaxRange(match.range)
        }
        return result + ns.substring(from: last)
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: Node?
        private var stack: [Node] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            var attributes = attributeDict
            for (key, value) in attributeDict {
                if let colon = key.lastIndex(of: ":") { attributes[String(key[key.index(after: colon)...])] = value }
            }
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            let node = Node(name: local, attributes: attributes)
            if let parent = stack.last { parent.children.append(node) } else if root == nil { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard let node = stack.last else { return }
            // Text after a child is kept as a text child, so `allText` reads in document order.
            if node.children.isEmpty { node.text += string; return }
            if let tail = node.children.last, tail.name == "#text" { tail.text += string; return }
            let tail = Node(name: "#text", attributes: [:])
            tail.text = string
            node.children.append(tail)
        }
    }
}

extension String {
    /// Runs of whitespace as one space, trimmed.
    var collapsingWhitespace: String {
        split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
