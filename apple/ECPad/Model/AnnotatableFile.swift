import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What can be drawn on with the pen (2026-11-17, Eddie: “there is a png and i want to draw on
/// it”): a note (its own Mark Up), a PDF, or a picture ImageIO can read (PNG, JPEG, HEIC, TIFF,
/// GIF's first frame, …). A PDF is annotated as a copy of itself; a picture as a one-page PDF of it
/// (`PicturePDF`). Pure.
enum AnnotatableFile {
    enum Kind: Equatable { case pdf, picture }

    /// The kind of the file at `path` (a library path or a file name), by its extension.
    static func kind(of path: String) -> Kind? {
        let ext = (path as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return nil }
        if type.conforms(to: .pdf) { return .pdf }
        guard type.conforms(to: .image) else { return nil }
        return readablePictureTypes.contains(type.identifier) ? .picture : nil
    }

    /// Only what ImageIO decodes (no SVG, no raw formats it can't read); asked once, since All
    /// sorts every project file by kind on each change (2026-11-18).
    private static let readablePictureTypes = Set((CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [])

    /// The file the pen draws on, when the screen shows one: a project's (or a folder's) PDF or
    /// picture in the detail, listed and downloaded. Nil when a page (Insights, Highlights, a
    /// project's Read All) covers it, for a link or the AI Doc, a file gone from its folder, or one
    /// still downloading from iCloud (the preview says “Downloading…”: nothing to draw on yet).
    static func penFile(preview: ProjectItem?, coveredByPage: Bool, listed: Bool, downloaded: Bool) -> ProjectItem? {
        guard let preview, !coveredByPage, preview.type == .file, listed, downloaded,
              kind(of: preview.target) != nil else { return nil }
        return preview
    }
}

/// A picture as a single-page PDF for the annotator: the page is the picture's size (one pixel,
/// one point) as it is meant to be seen (EXIF orientation applied), its longest side at most
/// `maxLongSide`; a JPEG already upright and within it is embedded as it is (no re-encoding),
/// anything else is drawn once and stored losslessly. The picture file itself is never written.
enum PicturePDF {
    /// The longest side kept, in pixels: well above what Pencil's page space uses (1,600 px) and
    /// any screen shows, without a 48-megapixel photo making a 150 MB page.
    static let maxLongSide: CGFloat = 4_096

    /// The page for a picture of `width` × `height` pixels with EXIF `orientation` (1–8): turned
    /// for orientations 5–8, scaled down (aspect kept) when its longest side is over the cap.
    static func pageSize(width: Int, height: Int, orientation: Int) -> CGSize {
        guard width > 0, height > 0 else { return .zero }
        let turned = (5...8).contains(orientation)
        let w = CGFloat(turned ? height : width), h = CGFloat(turned ? width : height)
        let scale = min(1, maxLongSide / max(w, h))
        return CGSize(width: max(1, (w * scale).rounded()), height: max(1, (h * scale).rounded()))
    }

    /// The one-page PDF of the picture in `data`. Throws `MarkupError.unreadablePicture` when
    /// ImageIO can't read it. Synchronous image work: call it off the main actor.
    static func pdfData(fromPicture data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw MarkupError.unreadablePicture }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let page = pageSize(width: width, height: height, orientation: orientation)
        guard let image = image(source: source, data: data, page: page, upright: orientation == 1,
                                full: page.width == CGFloat(width) && page.height == CGFloat(height)) else {
            throw MarkupError.unreadablePicture
        }
        let pdf = NSMutableData()
        var media = CGRect(origin: .zero, size: page)
        guard let consumer = CGDataConsumer(data: pdf as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &media, nil) else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        // A transparent picture sits on white, as the annotator's pages do.
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(media)
        context.interpolationQuality = .high
        context.draw(image, in: media)
        context.endPDFPage()
        context.closePDF()
        return pdf as Data
    }

    /// The image to embed: an upright, uncapped JPEG straight from its bytes (Quartz embeds those
    /// as they are); else decoded once, turned upright and capped by ImageIO.
    private static func image(source: CGImageSource, data: Data, page: CGSize, upright: Bool, full: Bool) -> CGImage? {
        if upright, full, let type = CGImageSourceGetType(source) as String?, type == UTType.jpeg.identifier,
           let provider = CGDataProvider(data: data as CFData),
           let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            return jpeg
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: Int(max(page.width, page.height))]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
