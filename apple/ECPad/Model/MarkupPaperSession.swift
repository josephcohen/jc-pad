import CoreGraphics
import Foundation
import Observation
import PaperKit
import PDFKit
import PencilKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One PDF's or picture's page, drawn at its Pencil size (`MarkupExport.pixelSize`, scale 1): the
/// space its marks are kept in.
struct MarkupPageImage: @unchecked Sendable {
    let image: CGImage
    var size: CGSize { CGSize(width: image.width, height: image.height) }
}

enum MarkupPageImages {
    /// A page at its Pencil size on white: what the annotator shows under the marks and what a
    /// page's flattened `.png` is drawn on (`MarkupPagePictures` draws each as it is shown).
    static func image(_ page: PDFPage) -> CGImage? {
        let size = MarkupExport.pixelSize(forPoints: MarkupExport.displaySize(of: page))
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        #if os(macOS)
        var proposed = rect
        if let thumbnail = page.thumbnail(of: size, for: .mediaBox).cgImage(forProposedRect: &proposed, context: nil, hints: nil) {
            context.draw(thumbnail, in: rect)
        }
        #else
        if let thumbnail = page.thumbnail(of: size, for: .mediaBox).cgImage { context.draw(thumbnail, in: rect) }
        #endif
        return context.makeImage()
    }
}

// SDK27: set only when building with the iOS 27 / macOS 27 SDK (apple/project.yml, OTHER_SWIFT_FLAGS).
#if SDK27
/// A selection of marks on one page.
@available(macOS 27, iOS 27, *)
struct MarkupSelection: Equatable {
    var page: Int
    var ids: Set<MarkupPaper.ElementID>
}

/// Text being typed for the Text tool: a new box at `point`, or an existing one's words.
@available(macOS 27, iOS 27, *)
struct MarkupTextEntry: Equatable, Identifiable {
    var page: Int
    var point: CGPoint
    var editing: MarkupPaper.ElementID?
    var text = ""
    var id: String { "\(page)|\(point.x)|\(point.y)|\(editing.map { "\($0)" } ?? "")" }
}

/// An open PDF or picture in the markup bar's annotator (2026-11-18), the same on the Mac, iPhone
/// and iPad: its pages' sizes and pictures (drawn as pages are shown, `MarkupPagePictures`,
/// 2026-11-24), each page's marks (`PaperMarkup`), the bar's tool, colour and size, the
/// selection, Undo and Redo, and saving (as drawing pauses, when the app leaves, at Done). The
/// iOS pages (`PaperKit`'s own canvas) and the Mac's (`MacMarkupCanvas`) both edit through it.
@available(macOS 27, iOS 27, *)
@MainActor
@Observable
final class MarkupPaperSession {
    private(set) var package: MarkupPackage
    /// Each page's Pencil-space size (`MarkupExport.pixelSize`): its marks' space and its picture's size.
    private(set) var pageSizes: [CGSize] = []
    /// The pages' pictures, drawn when asked for.
    @ObservationIgnored private var pictures: MarkupPagePictures?
    /// Each page's marks now.
    private(set) var markups: [PaperMarkup] = []
    /// Each page's marks as last saved (what changed is written).
    @ObservationIgnored private(set) var saved: [PaperMarkup] = []
    private(set) var isLoaded = false
    /// Why the document can't be opened (a page made by a newer EC Pad, a missing PDF).
    private(set) var loadError: String?
    var error: String?

    var settings: MarkupToolSettings {
        didSet {
            if settings != oldValue {
                settings.save(defaults)
                onDisplayChange?()
            }
        }
    }
    var selection: MarkupSelection? {
        didSet { if selection != oldValue { onDisplayChange?() } }
    }
    var textEntry: MarkupTextEntry?
    /// In-document text search while annotating (`PaperAnnotatorView`, `MacMarkupView`).
    let search = PDFSearchController()
    /// Bumped on every change, so a canvas redraws and Undo's state refreshes.
    private(set) var revision = 0 {
        didSet { onDisplayChange?() }
    }
    /// Called immediately on tool, selection, or markup changes so mounted iOS page canvases apply
    /// without waiting for a SwiftUI representable diff pass.
    @ObservationIgnored var onDisplayChange: (() -> Void)?

    @ObservationIgnored let undoManager = UndoManager()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var autosave: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<MarkupPackage?, Never>?
    @ObservationIgnored private var highlightsPending = false
    /// How long after the last change marks are saved (a note's Mark Up's pause).
    @ObservationIgnored var autosaveDelay: Duration = MarkupController.autosaveDelay

    init(package: MarkupPackage, model: AppModel?, defaults: UserDefaults = .standard) {
        self.package = package
        self.model = model
        self.defaults = defaults
        settings = MarkupToolSettings.load(defaults)
        undoManager.groupsByEvent = false
    }

    // MARK: Loading

    /// The document's pages' sizes (no page is drawn: each is drawn when it is shown) and its
    /// marks as saved: a page's `.paper`, else its `.drawing` ink.
    func load() async {
        guard let markup = model?.markup else { return }
        let current = markup.latest(package)
        package = current
        guard let url = markup.pdfURL(current) else { loadError = "Open your library first."; return }
        guard let opened = await MarkupPagePictures.open(url) else {
            loadError = "This document isn't here yet. Try again when it has downloaded."
            return
        }
        let papers = markup.savedPapers(current)
        let drawings = markup.savedDrawings(current)
        var loaded: [PaperMarkup] = []
        loaded.reserveCapacity(opened.sizes.count)
        for (index, size) in opened.sizes.enumerated() {
            do { loaded.append(try MarkupPaper.page(paper: papers[index], drawing: drawings[index], size: size)) }
            catch {
                loadError = "These marks were made by a newer version of JC Pad. Update JC Pad to open them."
                return
            }
        }
        load(pictures: opened, markups: loaded)
    }

    /// Pages already drawn and their marks (tests).
    func load(pages: [MarkupPageImage], markups: [PaperMarkup]) {
        load(pictures: MarkupPagePictures(pictures: pages), markups: markups)
    }

    private func load(pictures: MarkupPagePictures, markups: [PaperMarkup]) {
        self.pictures = pictures
        pageSizes = pictures.sizes
        self.markups = markups
        saved = markups
        isLoaded = true
        search.attachPageSearch { query in
            await pictures.search(query)
        }
        revision += 1
    }

    /// Page `index`'s picture, drawn off the main actor unless it is one of the few kept (nil once
    /// the caller no longer wants it: its task was cancelled).
    func picture(_ index: Int) async -> MarkupPageImage? {
        await pictures?.picture(index)
    }

    /// Page pictures drawn so far (tests).
    var picturesDrawn: Int {
        get async { await pictures?.drawnCount ?? 0 }
    }

    // MARK: Changes

    /// Pages whose marks differ from what is saved.
    var changedPages: [Int] {
        markups.indices.filter { !saved.indices.contains($0) || markups[$0] != saved[$0] }
    }

    var hasShapes: Bool { markups.contains(where: MarkupPaper.hasShapes) }

    var canUndo: Bool { _ = revision; return undoManager.canUndo }
    var canRedo: Bool { _ = revision; return undoManager.canRedo }

    /// A page's marks became `value` (a stroke drawn, a mark moved on the canvas, or one of the
    /// bar's edits): one Undo step, then the pause before it is saved.
    func change(page: Int, to value: PaperMarkup, actionName: String = "Markup") {
        guard markups.indices.contains(page), markups[page] != value else { return }
        let before = markups[page]
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { session in session.restore(page: page, to: before, actionName: actionName) }
        undoManager.setActionName(actionName)
        undoManager.endUndoGrouping()
        markups[page] = value
        if let selection, selection.page == page {
            let kept = selection.ids.intersection(MarkupPaper.ids(value))
            self.selection = kept.isEmpty ? nil : MarkupSelection(page: page, ids: kept)
        }
        revision += 1
        scheduleAutosave()
    }

    private func restore(page: Int, to value: PaperMarkup, actionName: String) {
        guard markups.indices.contains(page) else { return }
        let current = markups[page]
        undoManager.registerUndo(withTarget: self) { session in session.restore(page: page, to: current, actionName: actionName) }
        undoManager.setActionName(actionName)
        markups[page] = value
        selection = nil
        revision += 1
        scheduleAutosave()
    }

    func undo() {
        guard undoManager.canUndo else { return }
        undoManager.undo()
        revision += 1
    }

    func redo() {
        guard undoManager.canRedo else { return }
        undoManager.redo()
        revision += 1
    }

    // MARK: The bar's tools

    /// Box, Circle, Line or Arrow dragged from `start` to `end` on `page` (Pencil space).
    @discardableResult
    func drawShape(page: Int, from start: CGPoint, to end: CGPoint) -> Bool {
        guard markups.indices.contains(page) else { return false }
        var value = markups[page]
        guard MarkupPaper.insertShape(settings.tool, from: start, to: end, color: settings.color, size: settings.size,
                                      into: &value) != nil else { return false }
        change(page: page, to: value, actionName: settings.tool.title)
        return true
    }

    /// The next Number placed at `point` on `page`.
    func placeNumber(page: Int, at point: CGPoint) {
        guard markups.indices.contains(page) else { return }
        var value = markups[page]
        MarkupPaper.insertNumber(MarkupPaper.nextNumber(markups), at: point, color: settings.color, size: settings.size, into: &value)
        change(page: page, to: value, actionName: MarkupTool.number.title)
    }

    /// The Text tool clicked or tapped at `point`: words are asked for (`textEntry`).
    func beginText(page: Int, at point: CGPoint) {
        guard markups.indices.contains(page) else { return }
        textEntry = MarkupTextEntry(page: page, point: point)
    }

    /// A text box's words to change (Select, a double click or Edit Text).
    func beginEditingText(page: Int, id: MarkupPaper.ElementID) {
        guard markups.indices.contains(page), let words = MarkupPaper.text(of: id, in: markups[page]) else { return }
        textEntry = MarkupTextEntry(page: page, point: .zero, editing: id, text: words)
    }

    /// The words typed: a new box, or the edited box's new words (none: it goes).
    func commitText(_ text: String) {
        guard let entry = textEntry, markups.indices.contains(entry.page) else { textEntry = nil; return }
        textEntry = nil
        var value = markups[entry.page]
        if let id = entry.editing {
            MarkupPaper.replaceText(of: id, with: text, in: &value)
        } else {
            MarkupPaper.insertText(text, at: entry.point, color: settings.color, size: settings.size, into: &value)
        }
        change(page: entry.page, to: value, actionName: MarkupTool.text.title)
    }

    /// A Pen or Highlighter stroke (the Mac's mouse) added to `page`.
    func addStroke(_ stroke: PKStroke, page: Int) {
        guard markups.indices.contains(page) else { return }
        var value = markups[page]
        value.subelements.append(stroke)
        change(page: page, to: value, actionName: settings.tool.title)
    }

    /// The ink tool the bar's Pen or Highlighter draws with now.
    var inkTool: PKInkingTool {
        settings.tool == .highlighter ? MarkupPaper.highlighterTool(size: settings.size)
            : MarkupPaper.penTool(color: settings.color, size: settings.size)
    }

    func choose(_ tool: MarkupTool) {
        settings.tool = tool
        if tool != .select { selection = nil }
    }

    /// Colour: the next marks', and the selected marks' too.
    func choose(_ color: MarkupColor) {
        settings.color = color
        restyleSelection(color: color, size: nil)
    }

    /// Size: the next marks', and the selected marks' too.
    func choose(_ size: MarkupSize) {
        settings.size = size
        restyleSelection(color: nil, size: size)
    }

    private func restyleSelection(color: MarkupColor?, size: MarkupSize?) {
        guard let selection, markups.indices.contains(selection.page) else { return }
        var value = markups[selection.page]
        MarkupPaper.restyle(selection.ids, color: color, size: size, in: &value)
        change(page: selection.page, to: value, actionName: color != nil ? "Colour" : "Size")
    }

    /// The selected marks go (Delete on the bar, the Mac's Delete key).
    func deleteSelection() {
        guard let selection, markups.indices.contains(selection.page) else { return }
        var value = markups[selection.page]
        MarkupPaper.delete(selection.ids, in: &value)
        self.selection = nil
        change(page: selection.page, to: value, actionName: "Delete")
    }

    func select(page: Int, ids: Set<MarkupPaper.ElementID>) {
        selection = ids.isEmpty ? nil : MarkupSelection(page: page, ids: ids)
        guard let selection, selection.ids.count == 1, let id = selection.ids.first else { return }
        // The bar shows the selected mark's colour and size.
        let style = MarkupPaper.style(of: id, in: markups[page])
        if let color = style.color, color != settings.color { settings.color = color }
        if let size = style.size, size != settings.size { settings.size = size }
    }

    /// The selection moved by `offset` (the Mac's drag).
    func moveSelection(by offset: CGVector) {
        guard let selection, markups.indices.contains(selection.page), offset != .zero else { return }
        var value = markups[selection.page]
        MarkupPaper.move(selection.ids, by: offset, in: &value)
        change(page: selection.page, to: value, actionName: "Move")
    }

    /// The selection stretched to `frame` (the Mac's handles).
    func resizeSelection(to frame: CGRect) {
        guard let selection, markups.indices.contains(selection.page),
              let old = MarkupPaper.frame(of: selection.ids, in: markups[selection.page]), old != frame else { return }
        var value = markups[selection.page]
        MarkupPaper.resize(selection.ids, from: old, to: frame, in: &value)
        change(page: selection.page, to: value, actionName: "Resize")
    }

    /// The one selected text box, if that is what is selected.
    var selectedTextBox: (page: Int, id: MarkupPaper.ElementID)? {
        guard let selection, selection.ids.count == 1, let id = selection.ids.first,
              MarkupPaper.text(of: id, in: markups[selection.page]) != nil else { return nil }
        return (selection.page, id)
    }

    // MARK: Saving

    private func scheduleAutosave() {
        autosave?.cancel()
        let delay = autosaveDelay
        autosave = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.autosave = nil
            // Extract highlights immediately on pause when any changed page touched marker strokes,
            // so Pencil highlights land in Highlights right away instead of waiting for Done.
            let extractHighlights = self.changedPages.contains { index in
                let nowHas = self.markups.indices.contains(index) && self.markups[index].subelements.strokes.contains(where: MarkupInkLayers.isHighlighter)
                let hadBefore = self.saved.indices.contains(index) && self.saved[index].subelements.strokes.contains(where: MarkupInkLayers.isHighlighter)
                return nowHas || hadBefore
            }
            _ = await self.save(highlights: extractHighlights)
        }
    }

    /// A save is waiting for the pause.
    var hasPendingAutosave: Bool { autosave != nil }

    /// Saves now what changed (the app leaving, Done, Share, Save PDF to…), reading highlights
    /// unless `highlights` is false (a pause in drawing). Saves run one at a time. Returns the
    /// package as saved (nil when a save failed: `error` says why).
    @discardableResult
    func save(highlights: Bool = true, select: Bool = true) async -> MarkupPackage? {
        autosave?.cancel()
        autosave = nil
        let previous = saving
        let task = Task { [weak self] () -> MarkupPackage? in
            _ = await previous?.value
            guard let self else { return nil }
            return await self.write(highlights: highlights, select: select)
        }
        saving = task
        return await task.value
    }

    private func write(highlights: Bool, select: Bool) async -> MarkupPackage? {
        guard isLoaded, let markup = model?.markup else { return nil }
        let changed = changedPages
        let snapshot = markups
        let dark = package.page?.dark ?? false
        do {
            if !changed.isEmpty {
                let shapes = snapshot.contains(where: MarkupPaper.hasShapes)
                var data: [Int: MarkupPaperPageData] = [:]
                for index in changed where pageSizes.indices.contains(index) {
                    let page = snapshot[index]
                    let paper = shapes ? try await page.dataRepresentation() : nil
                    // The page's picture as the annotator shows it (drawn now unless it is kept).
                    guard let picture = await pictures?.picture(index),
                          let image = await MarkupPaper.image(page, size: pageSizes[index], page: picture.image, dark: dark),
                          let png = MarkupPaper.png(image) else { throw CocoaError(.fileWriteUnknown) }
                    data[index] = MarkupPaperPageData(drawing: MarkupPaper.strokes(page).dataRepresentation(), png: png, paper: paper)
                }
                package = try await markup.savePaperPages(data, hasShapes: shapes, for: package, select: select)
                for index in changed where saved.indices.contains(index) { saved[index] = snapshot[index] }
                highlightsPending = true
            }
            if highlights, highlightsPending {
                // Every page's highlighter strokes: a document's highlights are what its ink shows now.
                let drawings = Dictionary(uniqueKeysWithValues: markups.enumerated().map { ($0.offset, MarkupPaper.strokes($0.element)) })
                model?.captureHighlights(markup.latest(package), drawings: drawings)
                highlightsPending = false
            }
            return package
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    /// The document as one PDF with its marks, in a temporary folder (Share).
    func exportPDF() async throws -> URL {
        guard let saved = await save(select: true), let item = model?.markup.shareItem(saved) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try await MarkupExport.annotatedPDF(for: item.package, in: item.folder)
    }
}
#endif // SDK27
