import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture on its way into a note (pasted or dropped): its bytes and its file extension
/// (lowercase, no dot).
struct IncomingImage: Equatable, Sendable {
    var data: Data
    var ext: String
}

/// Pictures in notes, as plain files and standard Markdown: a pasted or dropped image is saved
/// beside the note (`<note-stem>-image-<yyyyMMdd-HHmmss>[-n].<ext>`) and the note gets a line
/// `![](name.png)`. A paragraph that is exactly one image renders as the picture
/// (`MarkdownHighlighter`, `MarkdownLayoutManager`); word counts, Claude and search leave it
/// out. Pure and platform-free (ImageIO converts formats); unit-tested in `NoteImagesTests`.
enum NoteImages {
    /// The text has `![` somewhere: a byte search (`memmem`), since Foundation's Unicode-aware
    /// `contains` took ~120 ms over a 400-note list's cards (2026-10-22).
    static func mayContainImage(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            guard let base = bytes.baseAddress, bytes.count >= 2 else { return false }
            return memmem(base, bytes.count, "![", 2) != nil
        }
    }

    /// Typing right beside a picture starts its own paragraph instead of joining the image line
    /// (which would turn the picture back into its syntax): after it, the text goes on a new
    /// paragraph below; before it, on a new paragraph above. Nil when the caret is not beside one,
    /// or the keystroke is a line break.
    static func typingBeside(images: [NSRange], caret: NSRange, typed: String) -> (range: NSRange, replacement: String, caret: Int)? {
        guard caret.length == 0, !typed.isEmpty, !typed.contains(where: \.isNewline) else { return nil }
        let typedLength = (typed as NSString).length
        for image in images {
            if caret.location == NSMaxRange(image) {
                return (caret, "\n\n" + typed, caret.location + 2 + typedLength)
            }
            if caret.location == image.location {
                return (caret, typed + "\n\n", caret.location + typedLength)
            }
        }
        return nil
    }

    /// Larger files are refused (`tooLargeMessage` in the footer).
    static let maxBytes = 20 * 1024 * 1024
    /// An http(s) image is fetched once per session up to this size.
    static let remoteMaxBytes = 10 * 1024 * 1024
    static let tooLargeMessage = "Images over 20 MB can't be added."
    /// What Claude reads in place of an image line.
    static let promptPlaceholder = "[image]"

    /// Extensions a pasted or dropped file may have (anything else is not taken as an image).
    static let fileExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif"]

    static func isImageFile(_ url: URL) -> Bool { fileExtensions.contains(url.pathExtension.lowercased()) }

    // MARK: Image lines

    /// One image paragraph: its alt text and its destination as written (`<…>` removed).
    struct Line: Equatable {
        let alt: String
        let source: String
    }

    /// `![alt](path)`, `![alt](<path with spaces>)`, an optional title, nothing else on the line;
    /// also inside a blockquote (`> ![…](…)`, an excerpt box's picture, 2026-11-12).
    private static let linePattern = try! NSRegularExpression(
        pattern: #"^[ \t]{0,3}(?:>[ \t]?)?!\[([^\]\n]*)\]\([ \t]*(<[^<>\n]*>|[^\s()<>]+)(?:[ \t]+(?:"[^"\n]*"|'[^'\n]*'|\([^()\n]*\)))?[ \t]*\)[ \t]*$"#)
    /// Any image anywhere (for references: a note may also link a picture inline).
    private static let inlinePattern = try! NSRegularExpression(
        pattern: #"!\[[^\]\n]*\]\([ \t]*(<[^<>\n]*>|[^\s()<>]+)(?:[ \t]+(?:"[^"\n]*"|'[^'\n]*'|\([^()\n]*\)))?[ \t]*\)"#)

    /// The image `line` (without its line break) is, when it is exactly one image.
    static func parse(_ line: String) -> Line? {
        let ns = line as NSString
        guard ns.range(of: "![").location != NSNotFound,
              let m = linePattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let source = destination(ns.substring(with: m.range(at: 2)))
        guard !source.isEmpty else { return nil }
        return Line(alt: ns.substring(with: m.range(at: 1)), source: source)
    }

    private static func destination(_ raw: String) -> String {
        var s = raw
        if s.hasPrefix("<"), s.hasSuffix(">") { s = String(s.dropFirst().dropLast()) }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// Every image paragraph of `text` outside code fences: the line without its break, and the image.
    static func lines(in text: String) -> [(range: NSRange, line: Line)] {
        let ns = text as NSString
        guard ns.range(of: "![").location != NSNotFound else { return [] }
        var out: [(NSRange, Line)] = []
        var fence: String?
        var start = 0
        while start < ns.length {
            var next = 0, end = 0
            ns.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: start, length: 0))
            let range = NSRange(location: start, length: end - start)
            let content = ns.substring(with: range)
            let trimmed = content.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3))
            } else if let line = parse(content) {
                out.append((range, line))
            }
            start = next
        }
        return out
    }

    /// `text` as Claude reads it: each image paragraph becomes `[image]`.
    static func promptText(_ text: String) -> String {
        let found = lines(in: text)
        guard !found.isEmpty else { return text }
        let out = NSMutableString(string: text)
        for (range, _) in found.reversed() { out.replaceCharacters(in: range, with: promptPlaceholder) }
        return out as String
    }

    /// The parts of `range` of `text` outside every image paragraph, in order (`range` itself
    /// when there is none): passages (`AICorpus`) stay verbatim text at their location.
    static func included(_ range: NSRange, of text: String) -> [NSRange] {
        let cuts = lines(in: text).map(\.range)
        guard !cuts.isEmpty else { return [range] }
        var result: [NSRange] = []
        var start = range.location
        for cut in cuts where NSMaxRange(cut) > start && cut.location < NSMaxRange(range) {
            if cut.location > start { result.append(NSRange(location: start, length: cut.location - start)) }
            start = max(start, NSMaxRange(cut))
        }
        if start < NSMaxRange(range) { result.append(NSRange(location: start, length: NSMaxRange(range) - start)) }
        return result
    }

    /// True when `location` lies inside an image paragraph of `text`.
    static func isInImageLine(_ location: Int, of text: String) -> Bool {
        lines(in: text).contains { NSLocationInRange(location, $0.range) }
    }

    /// The text with every image paragraph removed (word counts).
    static func removingLines(from text: String) -> String {
        let found = lines(in: text)
        guard !found.isEmpty else { return text }
        let out = NSMutableString(string: text)
        for (range, _) in found.reversed() { out.deleteCharacters(in: range) }
        return out as String
    }

    // MARK: Files

    /// `<stem>-image-<yyyyMMdd-HHmmss>[-n].<ext>`: the first name `taken` says is free.
    static func fileName(stem: String, date: Date, ext: String, taken: (String) -> Bool) -> String {
        let base = "\(stem)-image-\(stamp.string(from: date))"
        var i = 1
        while true {
            let name = "\(base)\(i == 1 ? "" : "-\(i)").\(ext)"
            if !taken(name) { return name }
            i += 1
        }
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    /// Save `image` in `dir` (outside the library: the Draft pane's folder) as `fileName`.
    static func write(_ image: IncomingImage, in dir: URL, stem: String, date: Date = Date()) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = fileName(stem: stem, date: date, ext: image.ext) { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }
        let url = dir.appendingPathComponent(name)
        try image.data.write(to: url, options: [.withoutOverwriting])
        return url
    }

    /// What a paste or drop saves: nil when any image is over `maxBytes` (all are refused), else
    /// each in its saved format (`normalized`; unreadable data left out).
    static func prepared(_ images: [IncomingImage]) -> [IncomingImage]? {
        guard images.allSatisfy({ $0.data.count <= maxBytes }) else { return nil }
        return images.compactMap(normalized)
    }

    private static let pastedName = try! NSRegularExpression(pattern: #"-image-\d{8}-\d{6}(-\d+)?\.[A-Za-z0-9]+$"#)

    /// A file EC Pad saved for a paste or drop (`fileName`), whatever note stem it carries.
    static func isPastedName(_ name: String) -> Bool {
        pastedName.firstMatch(in: name, range: NSRange(location: 0, length: (name as NSString).length)) != nil
    }

    /// The Markdown paragraph for the file `name` beside the note (`<…>` when it has spaces).
    static func markdown(forFile name: String) -> String {
        name.contains(where: { " \t()".contains($0) }) ? "![](<\(name)>)" : "![](\(name))"
    }

    /// File names the note links as images in its own folder (bare relative names, URL-decoded).
    static func referencedNames(in text: String) -> Set<String> {
        Set(referencedPaths(in: text).filter { !$0.contains("/") })
    }

    /// Relative paths the note links as images (URL-decoded): no scheme, nothing absolute, no
    /// hidden or `..` part (`charts/q3.png` for a Claude Code note's chart, `q3.png` beside it).
    static func referencedPaths(in text: String) -> Set<String> {
        let ns = text as NSString
        guard ns.range(of: "![").location != NSNotFound else { return [] }
        var paths = Set<String>()
        for m in inlinePattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let raw = destination(ns.substring(with: m.range(at: 1)))
            let path = raw.removingPercentEncoding ?? raw
            guard !path.isEmpty, !path.contains(":"), !path.hasPrefix("/"),
                  !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0.hasPrefix(".") }) else { continue }
            paths.insert(path)
        }
        return paths
    }

    /// `text` with each image link whose (URL-decoded) destination is a key of `map` pointing at
    /// its value instead (`<…>` when the new one has spaces or brackets); everything else as written.
    static func relinking(_ map: [String: String], in text: String) -> String {
        guard !map.isEmpty else { return text }
        let ns = text as NSString
        var out = text
        for m in inlinePattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let raw = destination(ns.substring(with: m.range(at: 1)))
            guard let new = map[raw.removingPercentEncoding ?? raw] else { continue }
            let written = new.contains(where: { " \t()<>".contains($0) }) ? "<\(new)>" : new
            out = (out as NSString).replacingCharacters(in: m.range(at: 1), with: written)
        }
        return out
    }

    // MARK: Formats

    /// The bytes as saved: png, jpg/jpeg, gif and webp keep their format; heic becomes jpg and
    /// tiff png. Nil when the data is not an image ImageIO can read, or the type is unknown.
    static func normalized(_ image: IncomingImage) -> IncomingImage? {
        let ext = image.ext.lowercased()
        guard let source = CGImageSourceCreateWithData(image.data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        switch ext {
        case "png", "jpg", "jpeg", "gif", "webp":
            return IncomingImage(data: image.data, ext: ext)
        case "heic", "heif":
            return convert(source, to: .jpeg).map { IncomingImage(data: $0, ext: "jpg") }
        case "tiff", "tif":
            return convert(source, to: .png).map { IncomingImage(data: $0, ext: "png") }
        default:
            return nil
        }
    }

    /// The first image of `source` re-encoded as `type` (orientation and metadata kept).
    private static func convert(_ source: CGImageSource, to type: UTType) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(destination, source, 0, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    // MARK: Inserting

    /// One edit putting `lines` (image paragraphs) in place of `selection`, each its own paragraph:
    /// a blank line before and after as needed, the caret on the line after the blank one below.
    static func insertion(of lines: [String], in text: NSString, replacing selection: NSRange)
        -> (range: NSRange, replacement: String, caret: Int) {
        let body = lines.joined(separator: "\n\n")
        let before = text.substring(to: selection.location)
        let after = text.substring(from: NSMaxRange(selection))
        let lead = before.isEmpty || before.hasSuffix("\n\n") ? "" : before.hasSuffix("\n") ? "\n" : "\n\n"
        let trail = after.hasPrefix("\n\n") ? "" : after.hasPrefix("\n") ? "\n" : "\n\n"
        let replacement = lead + body + trail
        let caret = selection.location + ((lead + body) as NSString).length + 2
        return (selection, replacement, caret)
    }
}
