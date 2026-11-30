import Foundation
import ImageIO
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension NSAttributedString.Key {
    /// On the characters of an image paragraph (`![alt](path)` alone on its line): its `ImageBlock`,
    /// which `MarkdownLayoutManager` draws in the space the paragraph style reserves.
    static let mdImage = NSAttributedString.Key("ECPad.mdImage")
}

/// What one image paragraph shows, decided when it is styled (`EditorImages.block`): the picture
/// at `size` (points, scaled to the column, never upscaled, capped in height), or a muted
/// placeholder box (missing file, or an http(s) image not loaded yet / unavailable).
final class ImageBlock: NSObject {
    enum Kind: Equatable { case image, missing, remote }

    let kind: Kind
    /// The destination as written, and the alt text.
    let source: String
    let alt: String
    /// The resolved picture (a file, or an http(s) address).
    let url: URL?
    /// The drawn size in points (a placeholder: the column width × `editorImagePlaceholderHeight`).
    let size: CGSize
    /// The file's modification date (part of the thumbnail key; nil for remote pictures).
    let modified: Date?

    init(kind: Kind, source: String, alt: String, url: URL?, size: CGSize, modified: Date? = nil) {
        self.kind = kind
        self.source = source
        self.alt = alt
        self.url = url
        self.size = size
        self.modified = modified
    }

    /// The file name (or host) the placeholder and VoiceOver name it by.
    var name: String {
        if let url, url.isFileURL { return url.lastPathComponent }
        if let host = url?.host, !host.isEmpty { return host }
        let decoded = source.removingPercentEncoding ?? source
        return (decoded as NSString).lastPathComponent
    }

    /// The placeholder's words (nil for a picture).
    var placeholderText: String? {
        switch kind {
        case .image: nil
        case .missing: "Image not found · \(name)"
        case .remote: name
        }
    }

    /// What VoiceOver reads: "Image, <alt or file name>".
    var spokenLabel: String { "Image, \(alt.isEmpty ? name : alt)" }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? ImageBlock else { return false }
        return kind == other.kind && source == other.source && alt == other.alt && url == other.url
            && size == other.size && modified == other.modified
    }

    override var hash: Int {
        var h = Hasher()
        h.combine(source)
        h.combine(size.width)
        h.combine(size.height)
        return h.finalize()
    }
}

/// The open note's pictures: resolves an image paragraph's destination, measures it (the file's
/// header only, cached by path + modification date), decodes thumbnails off the main thread
/// (`NSCache`, keyed by URL + modification date + pixel width) and fetches http(s) pictures once
/// per session (≤ `NoteImages.remoteMaxBytes`, kept in memory). Used on the main thread; only the
/// decoding runs on a background queue. One per `MarkdownTextStorage`.
final class EditorImages: @unchecked Sendable {
    /// The open note's folder: relative destinations resolve against it.
    var folder: URL?
    /// The text column's width (the container's): pictures scale down to it.
    var columnWidth: CGFloat = Theme.standard.editorMeasure
    var maxHeight: CGFloat = Theme.standard.editorImageMaxHeight
    var placeholderHeight: CGFloat = Theme.standard.editorImagePlaceholderHeight
    /// A picture became available (main thread): a thumbnail (`needsLayout` false: redraw) or a
    /// remote picture's size (true: image paragraphs restyle to their new height).
    var onLoaded: ((_ needsLayout: Bool) -> Void)?
    /// Fetches an http(s) picture (tests stand in a fake; the app uses URLSession).
    var fetch: (URL, @escaping @Sendable (Data?) -> Void) -> Void = EditorImages.download
    /// Pages drawn once, offscreen (Print…): a picture is decoded when it is drawn, at least this
    /// many pixels per point, instead of in the background for a later redraw. Nil: the editor's way.
    var inlineScale: CGFloat?

    private struct Measured { let modified: Date; let size: CGSize }
    private var measured: [String: Measured] = [:]
    private let thumbnails = NSCache<NSString, ThumbnailBox>()
    private var decoding: Set<String> = []
    private static let queue = DispatchQueue(label: "com.eddie.ecpad.images", qos: .userInitiated, attributes: .concurrent)

    private enum Remote { case loading, loaded(Data, CGSize), failed }
    /// Remote pictures fetched this session (all editors share them).
    nonisolated(unsafe) private static var remote: [URL: Remote] = [:]

    // MARK: Resolving and measuring

    /// The picture a destination names: an http(s) or `file://` URL, else a path relative to
    /// `folder` (URL-decoded). Nil for other schemes or when there is no folder.
    static func resolve(_ source: String, folder: URL?) -> URL? {
        if let url = URL(string: source), let scheme = url.scheme?.lowercased(), scheme.count > 1 {
            return ["http", "https", "file"].contains(scheme) ? url : nil
        }
        let path = source.removingPercentEncoding ?? source
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        return folder?.appendingPathComponent(path).standardizedFileURL
    }

    /// `natural` scaled to fit `width` × `maxHeight`, never up; whole points.
    static func fit(_ natural: CGSize, width: CGFloat, maxHeight: CGFloat) -> CGSize {
        guard natural.width > 0, natural.height > 0 else { return .zero }
        let scale = min(1, max(1, width) / natural.width, maxHeight / natural.height)
        return CGSize(width: max(1, (natural.width * scale).rounded()), height: max(1, (natural.height * scale).rounded()))
    }

    /// The picture's natural size in points from its header: pixels at 72 dpi (a 144-dpi
    /// screenshot shows at half its pixels), EXIF rotation applied.
    static func naturalSize(_ source: CGImageSource) -> CGSize? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0 else { return nil }
        let dpi = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let points = dpi > 72 ? 72 / dpi : 1
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let size = CGSize(width: w * points, height: h * points)
        return orientation >= 5 ? CGSize(width: size.height, height: size.width) : size
    }

    /// The block an image paragraph shows (called while styling: no layout, file header only),
    /// `inset` narrower on each side than the column (a picture in an excerpt box).
    func block(for line: NoteImages.Line, inset: CGFloat = 0) -> ImageBlock {
        let width = max(1, columnWidth - 2 * inset)
        let placeholder = CGSize(width: width.rounded(), height: placeholderHeight)
        guard let url = Self.resolve(line.source, folder: folder) else {
            return ImageBlock(kind: .missing, source: line.source, alt: line.alt, url: nil, size: placeholder)
        }
        if !url.isFileURL {
            switch Self.remote[url] {
            case .loaded(_, let natural):
                return ImageBlock(kind: .image, source: line.source, alt: line.alt, url: url,
                                  size: Self.fit(natural, width: width, maxHeight: maxHeight))
            case .loading, .failed:
                break
            case nil:
                load(url)
            }
            return ImageBlock(kind: .remote, source: line.source, alt: line.alt, url: url, size: placeholder)
        }
        guard let (modified, natural) = measure(url) else {
            return ImageBlock(kind: .missing, source: line.source, alt: line.alt, url: url, size: placeholder)
        }
        return ImageBlock(kind: .image, source: line.source, alt: line.alt, url: url,
                          size: Self.fit(natural, width: width, maxHeight: maxHeight), modified: modified)
    }

    /// A local file's modification date and natural size (nil: missing or not a picture).
    private func measure(_ url: URL) -> (Date, CGSize)? {
        var st = stat()
        guard stat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, let modified = LibraryStore.date(st.st_mtimespec) else { return nil }
        if let known = measured[url.path], known.modified == modified { return (modified, known.size) }
        guard !MaterializedFile.isPending(url), let source = CGImageSourceCreateWithURL(url as CFURL, nil), let size = Self.naturalSize(source) else { return nil }
        measured[url.path] = Measured(modified: modified, size: size)
        return (modified, size)
    }

    // MARK: Thumbnails

    /// The decoded picture for `block` at `scale` pixels per point, or nil while it decodes (it is
    /// then started; `onLoaded` follows).
    func thumbnail(for block: ImageBlock, scale: CGFloat) -> CGImage? {
        guard block.kind == .image, let url = block.url else { return nil }
        let scale = max(scale, inlineScale ?? 0)
        let pixels = Int((max(block.size.width, block.size.height) * scale).rounded(.up))
        let key = "\(url.absoluteString)|\(block.modified?.timeIntervalSinceReferenceDate ?? 0)|\(pixels)"
        if let box = thumbnails.object(forKey: key as NSString) { return box.image }
        guard !decoding.contains(key) else { return nil }
        let data: Data?
        if url.isFileURL { data = nil } else if case .loaded(let bytes, _) = Self.remote[url] { data = bytes } else { return nil }
        if inlineScale != nil {
            guard data != nil || !MaterializedFile.isPending(url) else { return nil }
            let box = ThumbnailBox(Self.decode(url, data: data, pixels: pixels))
            thumbnails.setObject(box, forKey: key as NSString)
            return box.image
        }
        decoding.insert(key)
        Self.queue.async { [weak self] in
            if data == nil && MaterializedFile.isPending(url) {
                DispatchQueue.main.async { [weak self] in self?.decoding.remove(key) }
                return
            }
            let box = ThumbnailBox(Self.decode(url, data: data, pixels: pixels))
            DispatchQueue.main.async {
                guard let self else { return }
                self.decoding.remove(key)
                self.thumbnails.setObject(box, forKey: key as NSString)
                self.onLoaded?(false)
            }
        }
        return nil
    }

    /// The picture at `url` (or in `data`), its longest side at most `pixels`, EXIF rotation applied.
    private static func decode(_ url: URL, data: Data?, pixels: Int) -> CGImage? {
        let source = data.map { CGImageSourceCreateWithData($0 as CFData, nil) } ?? CGImageSourceCreateWithURL(url as CFURL, nil)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(1, pixels)]
        return source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
    }

    /// Thumbnails still decoding (tests wait for none).
    var isDecoding: Bool { !decoding.isEmpty }

    // MARK: Remote pictures

    private func load(_ url: URL) {
        Self.remote[url] = .loading
        fetch(url) { [weak self] data in
            let natural = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap(Self.naturalSize)
            DispatchQueue.main.async {
                if let data, let natural { Self.remote[url] = .loaded(data, natural) } else { Self.remote[url] = .failed }
                self?.onLoaded?(natural != nil)
            }
        }
    }

    /// One GET, at most `NoteImages.remoteMaxBytes`, an image content type.
    static func download(_ url: URL, done: @escaping @Sendable (Data?) -> Void) {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { data, response, _ in
            guard let data, data.count <= NoteImages.remoteMaxBytes,
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  http.mimeType?.hasPrefix("image/") != false else { return done(nil) }
            done(data)
        }.resume()
    }

    /// Forget fetched remote pictures (tests).
    static func resetRemote() { remote = [:] }
}

/// `NSCache` holds objects; a failed decode is cached as nil too (no retry loop).
private final class ThumbnailBox {
    let image: CGImage?
    init(_ image: CGImage?) { self.image = image }
}
