#if os(macOS)
import AppKit
import PaperKit
import PencilKit
import SwiftUI

// SDK27: set only when building with the iOS 27 / macOS 27 SDK (apple/project.yml, OTHER_SWIFT_FLAGS).
#if SDK27
/// The Mac's markup mode (2026-11-18, Eddie: “for marking up documents, i want them to be like
/// clean shot”): a project's or folder's PDF or picture, or an imported document from the Markup
/// inbox, with the same bar as iPhone and iPad across the top, its pages below (the scroll wheel
/// and two fingers scroll, a pinch zooms). Undo and Redo (⌘Z, ⇧⌘Z and the Edit menu), “…”
/// (Share…, Save PDF to…) and Done. Marks save as they are made (a pause), when the app leaves and
/// at Done. The pages are EC Pad's own canvas over the same PaperKit marks the iPhone and iPad
/// draw (`MarkupPaperSession`): PaperKit's Mac canvas runs out of process, where EC Pad can't
/// place its shape tools or test it.
@available(macOS 27, *)
struct MacMarkupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let package: MarkupPackage
    @State private var session: MarkupPaperSession?
    @State private var savingPDF: MarkupPackage?
    @State private var textDraft = ""
    @State private var zoom: CGFloat = 1
    @State private var pinch: CGFloat = 1
    @State private var isSharing = false
    /// Offscreen snapshots: the session as given, no loading.
    var preview: MarkupPaperSession?

    var body: some View {
        VStack(spacing: 0) {
            header
            if let session, session.isLoaded, session.loadError == nil {
                MarkupToolBar(settings: session.settings, hasSelection: session.selection != nil,
                              choose: { session.choose($0) }, chooseColor: { session.choose($0) },
                              chooseSize: { session.choose($0) }, delete: { session.deleteSelection() },
                              editText: session.selectedTextBox.map { box in { session.beginEditingText(page: box.page, id: box.id) } })
                    .frame(maxWidth: .infinity)
                    .background(theme.drawerBg.color)
                    .overlay(alignment: .bottom) { Rectangle().fill(theme.mdHr.color).frame(height: theme.selectionBarSeparatorWidth) }
            }
            pages
        }
        .background(theme.drawerBg.color)
        .frame(minWidth: theme.markupMacMinSize.width, idealWidth: theme.markupMacIdealSize.width,
               minHeight: theme.markupMacMinSize.height, idealHeight: theme.markupMacIdealSize.height)
        .task { await open() }
        .onAppear { model.markup.flushDocument = { flush() } }
        .onDisappear {
            flush()
            model.markup.flushDocument = nil
            if model.markup.selected?.id != package.id { model.markup.documentSession = nil }
        }
        .alert("Couldn't Save Markup", isPresented: Binding(get: { session?.error != nil }, set: { if !$0 { session?.error = nil } })) {
            Button("OK", role: .cancel) { }
        } message: { Text(session?.error ?? "") }
        .alert(session?.textEntry?.editing == nil ? "Add Text" : "Edit Text",
               isPresented: Binding(get: { session?.textEntry != nil }, set: { if !$0 { session?.textEntry = nil } })) {
            TextField("Text", text: $textDraft)
            Button("Cancel", role: .cancel) { session?.textEntry = nil }
            Button(session?.textEntry?.editing == nil ? "Add" : "Done") { session?.commitText(textDraft) }
        }
        .onChange(of: session?.textEntry) { _, entry in textDraft = entry?.text ?? "" }
        .sheet(item: $savingPDF) { package in MarkupSavePDFSheet(package: package) }
    }

    private var header: some View {
        HStack(spacing: theme.space3) {
            Text(verbatim: package.displayTitle)
                .font(theme.ui(theme.uiSize, .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: theme.space4)
            Button {
                guard let session else { return }
                if session.search.isPresented { session.search.dismiss() } else { session.search.present() }
            } label: { Image(systemName: "magnifyingglass") }
                .disabled(!ready)
                .help("Find in PDF (⌘F)")
                .accessibilityLabel("Find in PDF")
                .accessibilityIdentifier("annotator-find")
            Button { session?.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(session?.canUndo != true)
                .help("Undo")
                .accessibilityLabel("Undo")
            Button { session?.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(session?.canRedo != true)
                .help("Redo")
                .accessibilityLabel("Redo")
            Menu {
                Button(isSharing ? "Preparing…" : "Share…") { shareDocument() }.disabled(!ready || isSharing)
                Button("Save PDF to…") { saveThenPickFolder() }.disabled(!ready || isSharing)
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More Actions")
                .accessibilityLabel("More Actions")
            Button("Done") { done() }
                .keyboardShortcut(.defaultAction)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(theme.iconFg.color)
        .padding(.horizontal, theme.space4)
        .frame(height: theme.titleBarHeight)
        .background(theme.drawerBg.color)
    }

    @ViewBuilder private var pages: some View {
        if let message = session?.loadError {
            Text(message).font(theme.ui(theme.uiSize)).foregroundStyle(theme.textMuted.color)
                .multilineTextAlignment(.center).padding(theme.space6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let session, session.isLoaded {
            GeometryReader { geometry in
                let width = pageWidth(available: geometry.size.width)
                ScrollViewReader { proxy in
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(spacing: theme.space5) {
                            ForEach(session.pageSizes.indices, id: \.self) { index in
                                let size = session.pageSizes[index]
                                MacMarkupPage(session: session, index: index)
                                    .frame(width: width, height: width * size.height / size.width)
                                    .background { Color.white.shadow(color: Color.black.opacity(0.12), radius: 4, y: 2) }
                                    .id(index)
                                    .accessibilityLabel("Page \(index + 1)")
                            }
                        }
                        .padding(theme.space5)
                        .frame(minWidth: geometry.size.width)
                    }
                    .onChange(of: session.search.navigationToken) {
                        guard let target = session.search.currentPageIndex else { return }
                        withAnimation { proxy.scrollTo(target, anchor: .center) }
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if session.search.isPresented {
                        PDFSearchBar(controller: session.search)
                            .padding(.top, theme.space3)
                            .padding(.trailing, theme.space4)
                    }
                }
                .gesture(MagnifyGesture()
                    .onChanged { pinch = $0.magnification }
                    .onEnded { value in
                        zoom = MacMarkupLayout.clampZoom(zoom * value.magnification)
                        pinch = 1
                    })
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func pageWidth(available: CGFloat) -> CGFloat {
        MacMarkupLayout.pageWidth(available: available, zoom: MacMarkupLayout.clampZoom(zoom * pinch), theme: theme)
    }

    private var ready: Bool { session?.isLoaded == true && session?.loadError == nil }

    private func open() async {
        if let preview { session = preview; return }
        if let existing = model.markup.documentSession as? MarkupPaperSession, existing.package.id == package.id {
            session = existing
            return
        }
        let created = MarkupPaperSession(package: package, model: model)
        model.markup.documentSession = created
        session = created
        await created.load()
    }

    private func flush() {
        guard preview == nil, let session, session.isLoaded else { return }
        Task { await session.save(highlights: true, select: false) }
    }

    private func done() {
        guard let session, session.isLoaded, preview == nil else { model.markup.selected = nil; return }
        Task {
            await session.save(highlights: true, select: false)
            model.markup.documentSession = nil
            model.markup.selected = nil
        }
    }

    private func shareDocument() {
        guard let session else { return }
        isSharing = true
        Task {
            defer { isSharing = false }
            do {
                let url = try await session.exportPDF()
                guard let view = NSApp.keyWindow?.contentView else { return }
                let anchor = NSRect(x: view.bounds.maxX - 120, y: view.bounds.maxY - theme.titleBarHeight, width: 1, height: 1)
                NSSharingServicePicker(items: [url]).show(relativeTo: anchor, of: view, preferredEdge: .minY)
            } catch { session.error = error.localizedDescription }
        }
    }

    private func saveThenPickFolder() {
        guard let session else { return }
        Task { if let saved = await session.save(highlights: true) { savingPDF = saved } }
    }
}

#endif // SDK27

/// The Mac's page width: the window's width less the margins, at most `markupMacPageMax`, times the
/// pinch's zoom. Pure.
enum MacMarkupLayout {
    static let zoomRange: ClosedRange<CGFloat> = 0.5...3

    static func clampZoom(_ zoom: CGFloat) -> CGFloat { min(max(zoom, zoomRange.lowerBound), zoomRange.upperBound) }

    static func pageWidth(available: CGFloat, zoom: CGFloat, theme: Theme) -> CGFloat {
        max(theme.markupMacPageMin, min(available - theme.space5 * 2, theme.markupMacPageMax) * zoom)
    }
}

#if SDK27
/// One page on the Mac (`MacMarkupCanvas`).
@available(macOS 27, *)
struct MacMarkupPage: NSViewRepresentable {
    let session: MarkupPaperSession
    let index: Int

    func makeNSView(context: Context) -> MacMarkupCanvas {
        MacMarkupCanvas(session: session, index: index)
    }

    func updateNSView(_ canvas: MacMarkupCanvas, context: Context) {
        // What the canvas draws, read here so a change redraws it.
        _ = session.revision
        _ = session.selection
        _ = session.settings
        _ = session.search.isPresented
        _ = session.search.currentIndex
        _ = session.search.pageMatches.count
        canvas.refresh()
    }
}

/// A page's canvas on the Mac: the page's picture, its marks (PaperKit drawing them), a live
/// outline while a shape, a stroke, a move or a resize is dragged, and the selection's outline
/// and handles. The picture is asked for when the page is first drawn (it is on screen) and let go
/// when the page leaves the window or scrolls out of sight; until it arrives the page is white
/// paper (its size is known, so nothing moves when it does). The mouse and trackpad draw with the bar's tool; Select clicks a mark (Shift adds),
/// drags it or a handle, double-clicks a text box to edit it; Delete removes, Esc deselects.
@available(macOS 27, *)
final class MacMarkupCanvas: NSView {
    let session: MarkupPaperSession
    let index: Int
    /// The marks as drawn last (`MarkupInkLayers`: highlights blended over the page's words).
    private var rendered: (markup: PaperMarkup, layers: MarkupInkLayers)?
    private var rendering: PaperMarkup?
    private var drag: Drag?
    /// The page's picture while the page is on screen (`MarkupPaperSession.picture`).
    private var picture: MarkupPageImage?
    private var pictureTask: Task<Void, Never>?
    private var scrollObserver: NSObjectProtocol?

    enum Handle: CaseIterable { case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left }

    private enum Drag {
        case shape(start: CGPoint, end: CGPoint)
        case ink(points: [CGPoint])
        case tap(start: CGPoint, end: CGPoint)
        case move(start: CGPoint, end: CGPoint)
        case resize(handle: Handle, frame: CGRect, end: CGPoint)
    }

    init(session: MarkupPaperSession, index: Int) {
        self.session = session
        self.index = index
        super.init(frame: .zero)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var pageSize: CGSize { session.pageSizes[index] }
    /// View points per Pencil-space pixel.
    private var scale: CGFloat { pageSize.width > 0 ? bounds.width / pageSize.width : 1 }
    private var markup: PaperMarkup { session.markups[index] }

    func pagePoint(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x / scale, y: point.y / scale) }
    func viewRect(_ rect: CGRect) -> CGRect { rect.applying(CGAffineTransform(scaleX: scale, y: scale)) }

    /// The marks changed (or the selection, or the tool): draw them again.
    func refresh() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        guard session.markups.indices.contains(index) else { return }
        let current = markup
        guard rendered?.markup != current, rendering != current else { return }
        rendering = current
        let size = pageSize
        Task { @MainActor [weak self] in
            let layers = await MarkupPaper.layers(current, size: size)
            guard let self, self.rendering == current else { return }
            self.rendering = nil
            self.rendered = (current, layers)
            self.needsDisplay = true
        }
    }

    /// The page's picture and marks drawn now (tests: before a snapshot).
    func renderNow() async {
        let current = markup
        rendered = (current, await MarkupPaper.layers(current, size: pageSize))
        rendering = nil
        if picture == nil {
            pictureTask?.cancel()
            pictureTask = nil
            picture = await session.picture(index)
        }
        needsDisplay = true
    }

    /// The page shows its picture now (tests).
    var hasPicture: Bool { picture != nil }

    // MARK: The page's picture

    private func requestPicture() {
        guard picture == nil, pictureTask == nil else { return }
        pictureTask = Task { @MainActor [weak self, session, index] in
            let picture = await session.picture(index)
            guard let self, !Task.isCancelled else { return }
            self.pictureTask = nil
            // A page that can't be drawn stays white paper: no redraw, which would only ask again.
            guard let picture else { return }
            self.picture = picture
            self.needsDisplay = true
        }
    }

    private func dropPicture() {
        pictureTask?.cancel()
        pictureTask = nil
        picture = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = nil
        guard window != nil else { dropPicture(); return }
        // Scrolled out of sight while still in the window: the picture goes (drawn again if it comes back).
        guard let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.picture != nil || self.pictureTask != nil, self.visibleRect.isEmpty else { return }
                self.dropPicture()
            }
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, session.pageSizes.indices.contains(index) else { return }
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        // White paper until the page's picture arrives: a page still being drawn is blank paper.
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        if let picture { context.draw(picture.image, in: bounds) } else { requestPicture() }
        rendered?.layers.draw(in: context, rect: bounds, dark: false)
        context.restoreGState()
        drawSearchMatches(context)
        drawDrag(context)
        drawSelection(context)
    }

    private func drawSearchMatches(_ context: CGContext) {
        let highlights = session.search.pageHighlights(for: index)
        guard !highlights.others.isEmpty || !highlights.current.isEmpty else { return }
        let theme = Theme.standard
        context.saveGState()
        context.setFillColor(theme.pdfSearchMatch.platform.cgColor)
        for rect in highlights.others {
            let path = CGPath(roundedRect: viewRect(rect).insetBy(dx: -1.5, dy: -1), cornerWidth: 2, cornerHeight: 2, transform: nil)
            context.addPath(path)
            context.fillPath()
        }
        context.setFillColor(theme.pdfSearchCurrentMatch.platform.cgColor)
        for rect in highlights.current {
            let path = CGPath(roundedRect: viewRect(rect).insetBy(dx: -1.5, dy: -1), cornerWidth: 2, cornerHeight: 2, transform: nil)
            context.addPath(path)
            context.fillPath()
        }
        context.restoreGState()
    }

    private func drawDrag(_ context: CGContext) {
        guard let drag else { return }
        let settings = session.settings
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch drag {
        case .shape(let start, let end):
            let a = CGPoint(x: start.x * scale, y: start.y * scale), b = CGPoint(x: end.x * scale, y: end.y * scale)
            context.addPath(MarkupGeometry.previewPath(settings.tool, from: a, to: b,
                                                       headLength: max(settings.size.strokeWidth * 3 * scale, 8)))
            context.setStrokeColor(settings.color.cgColor)
            context.setLineWidth(settings.size.strokeWidth * scale)
            context.strokePath()
        case .ink(let points):
            guard let first = points.first else { break }
            let tool = session.inkTool
            context.move(to: CGPoint(x: first.x * scale, y: first.y * scale))
            for point in points.dropFirst() { context.addLine(to: CGPoint(x: point.x * scale, y: point.y * scale)) }
            // The highlighter's outline is laid as its saved stroke will be (`MarkupInkLayers`).
            if tool.inkType == .marker { context.setBlendMode(MarkupInkLayers.highlightBlend(dark: false)) }
            context.setStrokeColor(tool.color.cgColor)
            context.setLineWidth(tool.width * scale)
            context.strokePath()
        case .move(let start, let end):
            if let frame = selectionFrame {
                outline(context, viewRect(frame).offsetBy(dx: (end.x - start.x) * scale, dy: (end.y - start.y) * scale), dashed: true)
            }
        case .resize(let handle, let frame, let end):
            outline(context, viewRect(Self.resized(frame, handle: handle, to: end)), dashed: true)
        case .tap:
            break
        }
        context.restoreGState()
    }

    private var selectionFrame: CGRect? {
        guard let selection = session.selection, selection.page == index else { return nil }
        return MarkupPaper.frame(of: selection.ids, in: markup)
    }

    private func drawSelection(_ context: CGContext) {
        guard let frame = selectionFrame else { return }
        let rect = viewRect(frame)
        outline(context, rect, dashed: false)
        let theme = Theme.standard
        let handle = theme.markupSelectionHandle
        for point in Self.handlePoints(rect).values {
            let square = CGRect(x: point.x - handle / 2, y: point.y - handle / 2, width: handle, height: handle)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(square)
            context.setStrokeColor(theme.markupSelectionColor.platform.cgColor)
            context.setLineWidth(theme.markupSelectionStroke)
            context.stroke(square)
        }
    }

    private func outline(_ context: CGContext, _ rect: CGRect, dashed: Bool) {
        let theme = Theme.standard
        context.saveGState()
        context.setStrokeColor(theme.markupSelectionColor.platform.cgColor)
        context.setLineWidth(theme.markupSelectionStroke)
        if dashed { context.setLineDash(phase: 0, lengths: [4, 3]) }
        context.stroke(rect.insetBy(dx: -2, dy: -2))
        context.restoreGState()
    }

    static func handlePoints(_ rect: CGRect) -> [Handle: CGPoint] {
        [.topLeft: CGPoint(x: rect.minX, y: rect.minY), .top: CGPoint(x: rect.midX, y: rect.minY),
         .topRight: CGPoint(x: rect.maxX, y: rect.minY), .right: CGPoint(x: rect.maxX, y: rect.midY),
         .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY), .bottom: CGPoint(x: rect.midX, y: rect.maxY),
         .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY), .left: CGPoint(x: rect.minX, y: rect.midY)]
    }

    /// `frame` (Pencil space) with `handle` dragged to `point`. Pure.
    static func resized(_ frame: CGRect, handle: Handle, to point: CGPoint) -> CGRect {
        var minX = frame.minX, minY = frame.minY, maxX = frame.maxX, maxY = frame.maxY
        switch handle {
        case .topLeft: minX = point.x; minY = point.y
        case .top: minY = point.y
        case .topRight: maxX = point.x; minY = point.y
        case .right: maxX = point.x
        case .bottomRight: maxX = point.x; maxY = point.y
        case .bottom: maxY = point.y
        case .bottomLeft: minX = point.x; maxY = point.y
        case .left: minX = point.x
        }
        return CGRect(x: min(minX, maxX), y: min(minY, maxY), width: max(abs(maxX - minX), 1), height: max(abs(maxY - minY), 1))
    }

    // MARK: Mouse and keys

    override func resetCursorRects() {
        let cursor: NSCursor = switch session.settings.tool {
        case .box, .circle, .line, .arrow, .number, .pen, .highlighter: .crosshair
        case .text: .iBeam
        case .select: .arrow
        }
        addCursorRect(bounds, cursor: cursor)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = pagePoint(convert(event.locationInWindow, from: nil))
        let tool = session.settings.tool
        switch tool {
        case .select:
            if event.clickCount == 2, let id = MarkupPaper.element(at: point, in: markup), MarkupPaper.text(of: id, in: markup) != nil {
                session.select(page: index, ids: [id])
                session.beginEditingText(page: index, id: id)
                return
            }
            if let frame = selectionFrame, let handle = handle(at: convert(event.locationInWindow, from: nil), frame: frame) {
                drag = .resize(handle: handle, frame: frame, end: point)
                return
            }
            guard let id = MarkupPaper.element(at: point, in: markup) else {
                session.select(page: index, ids: [])
                drag = nil
                return
            }
            var ids = session.selection?.page == index ? session.selection?.ids ?? [] : []
            if event.modifierFlags.contains(.shift) {
                if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
            } else if !ids.contains(id) {
                ids = [id]
            }
            session.select(page: index, ids: ids)
            drag = ids.isEmpty ? nil : .move(start: point, end: point)
        case .box, .circle, .line, .arrow:
            drag = .shape(start: point, end: point)
        case .pen, .highlighter:
            drag = .ink(points: [point])
        case .text, .number:
            drag = .tap(start: point, end: point)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = pagePoint(convert(event.locationInWindow, from: nil))
        switch drag {
        case .shape(let start, _): drag = .shape(start: start, end: point)
        case .ink(var points):
            if let last = points.last, hypot(point.x - last.x, point.y - last.y) >= 1 { points.append(point) }
            drag = .ink(points: points)
        case .tap(let start, _): drag = .tap(start: start, end: point)
        case .move(let start, _): drag = .move(start: start, end: point)
        case .resize(let handle, let frame, _): drag = .resize(handle: handle, frame: frame, end: point)
        case nil: return
        }
        autoscroll(with: event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let finished = drag
        drag = nil
        needsDisplay = true
        switch finished {
        case .shape(let start, let end):
            session.drawShape(page: index, from: start, to: end)
        case .ink(let points):
            if let stroke = MarkupPaper.stroke(through: points, tool: session.inkTool) { session.addStroke(stroke, page: index) }
        case .tap(let start, let end):
            guard !MarkupGeometry.isDrag(from: start, to: end) else { return }
            if session.settings.tool == .number { session.placeNumber(page: index, at: end) }
            else { session.beginText(page: index, at: end) }
        case .move(let start, let end):
            guard MarkupGeometry.isDrag(from: start, to: end) else { return }
            session.moveSelection(by: CGVector(dx: end.x - start.x, dy: end.y - start.y))
        case .resize(let handle, let frame, let end):
            session.resizeSelection(to: Self.resized(frame, handle: handle, to: end))
        case nil:
            break
        }
    }

    /// The selection handle under `point` (view points), if any.
    private func handle(at point: CGPoint, frame: CGRect) -> Handle? {
        let reach = Theme.standard.markupSelectionHandle
        return Self.handlePoints(viewRect(frame)).first { abs($0.value.x - point.x) <= reach && abs($0.value.y - point.y) <= reach }?.key
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117:   // Delete, Forward Delete
            if session.selection?.page == index { session.deleteSelection() } else { super.keyDown(with: event) }
        case 53:        // Esc
            session.select(page: index, ids: [])
        default:
            super.keyDown(with: event)
        }
    }

    // ⌘Z and ⇧⌘Z (and the Edit menu) undo and redo the marks while a page has the focus.
    override var undoManager: UndoManager? { session.undoManager }
    @objc func undo(_ sender: Any?) { session.undo() }
    @objc func redo(_ sender: Any?) { session.redo() }
    @objc func performFindPanelAction(_ sender: Any?) {
        let tag = (sender as? NSValidatedUserInterfaceItem)?.tag ?? (sender as? NSControl)?.tag ?? 1
        switch NSTextFinder.Action(rawValue: tag) {
        case .showFindInterface: session.search.present()
        case .nextMatch: session.search.next()
        case .previousMatch: session.search.previous()
        case .hideFindInterface: session.search.dismiss()
        default: session.search.present()
        }
    }

}

@available(macOS 27, *)
extension MacMarkupCanvas: NSUserInterfaceValidations {
    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): session.canUndo
        case #selector(redo(_:)): session.canRedo
        case #selector(performFindPanelAction(_:)):
            switch NSTextFinder.Action(rawValue: item.tag) {
            case .nextMatch, .previousMatch: session.search.matchCount > 0
            case .showFindInterface, .hideFindInterface: true
            default: false
            }
        default: true
        }
    }
}

#endif // SDK27

/// The markup sheet on the Mac (a document `markup.selected`; macOS 27).
struct MacMarkupSheet: View {
    let package: MarkupPackage

    var body: some View {
        #if SDK27
        if #available(macOS 27, *) {
            MacMarkupView(package: package)
        }
        #endif
    }
}

/// Mark Up on a PDF or a picture in the Mac's detail (a project's or a folder's file): its
/// markup with its marks, else a copy to mark up (a picture as a one-page PDF of it). The file
/// itself is never changed. Labeled, at the top right where a note's controls sit.
struct MacMarkUpButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let file: ProjectItem
    var trailingInset = true
    @State private var hovering = false

    static let title = "Mark Up"
    static let symbol = "pencil.tip.crop.circle"

    var body: some View {
        Button { model.annotateProjectFile(file) } label: {
            HStack(spacing: theme.space2) {
                Image(systemName: model.fileHasMarkup(file.target) ? "pencil.tip.crop.circle.fill" : Self.symbol)
                    .font(theme.glyph(theme.uiSizeSm, .medium))
                Text(Self.title).font(theme.ui(theme.uiSize, .medium))
            }
            .padding(.horizontal, theme.space3)
            .frame(height: theme.titleIconSize)
        }
        .buttonStyle(.plain)
        .disabled(!model.isUsable)
        .help("Mark up this file with shapes, text, numbers, the pen and the highlighter")
        .accessibilityLabel(Self.title)
        .accessibilityIdentifier("mac-mark-up")
        .foregroundStyle((hovering ? theme.textPrimary : theme.iconFg).color)
        .ecGlass(.control, in: Capsule())
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .padding(.trailing, trailingInset ? theme.drawerInset : 0)
        .frame(height: trailingInset ? theme.titleBarHeight : nil)
    }

    /// The Mac has the markup mode (macOS 27).
    static var isAvailable: Bool {
        #if SDK27
        if #available(macOS 27, *) { return true }
        #endif
        return false
    }
}

/// Find button beside `MacMarkUpButton` when viewing a PDF in the Mac's detail column.
struct MacPDFFindButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button {
            if model.pdfSearch.isPresented { model.pdfSearch.dismiss() } else { model.pdfSearch.present() }
        } label: {
            HStack(spacing: theme.space2) {
                Image(systemName: "magnifyingglass")
                    .font(theme.glyph(theme.uiSizeSm, .medium))
                Text("Find").font(theme.ui(theme.uiSize, .medium))
            }
            .padding(.horizontal, theme.space3)
            .frame(height: theme.titleIconSize)
        }
        .buttonStyle(.plain)
        .disabled(!model.isUsable)
        .help("Find in PDF (⌘F)")
        .accessibilityLabel("Find in PDF")
        .accessibilityIdentifier("mac-pdf-find")
        .foregroundStyle((hovering || model.pdfSearch.isPresented ? theme.textPrimary : theme.iconFg).color)
        .ecGlass(.control, in: Capsule())
        .contentShape(Capsule())
        .onHover { hovering = $0 }
    }
}
#endif
