#if os(iOS) && SDK27
// SDK27: set only when building with the iOS 27 / macOS 27 SDK (apple/project.yml, OTHER_SWIFT_FLAGS).
import PaperKit
import PencilKit
import SwiftUI
import UIKit

/// A PDF or a picture on iPhone and iPad with the markup bar (2026-11-18, Eddie: “for marking up
/// documents, i want them to be like clean shot”): each page a PaperKit canvas (shapes, text,
/// Number badges and Pencil ink, `MarkupPaperSession`), the bar along the bottom as a glass strip,
/// Undo and Redo at the top left, “…” (Share, Save PDF to…) and Done at the right. Marks save as
/// they are made (a pause), when the app leaves, when the annotator goes and at Done; highlighter
/// strokes become Highlights as before. A note's Mark Up and handwriting are not this view.
@available(iOS 27, *)
struct PaperAnnotatorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let package: MarkupPackage
    @State private var session: MarkupPaperSession?
    @State private var share: AppModel.ExportShare?
    @State private var isSharing = false
    @State private var savingPDF: MarkupPackage?
    /// The first Pencil touch this session: from then on a finger scrolls (`PencilInputPolicy`).
    @State private var sawPencil = false
    @State private var size: CGSize = .zero
    @State private var textDraft = ""
    @AppStorage("ecpad.markupPencilHintSeen") private var hintSeen = false

    var body: some View {
        NavigationStack {
            pages
                .background(theme.drawerBg.color)
                .navigationTitle(package.displayTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .safeAreaInset(edge: .bottom) { bar }
                .overlay(alignment: .top) { AnnotatorSavedNotice(packageID: package.id) }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .task { await open() }
        .onAppear { model.markup.flushDocument = { flush() } }
        .onDisappear {
            // Left any way at all (Done, another screen taking over, the Duo folding): nothing is lost.
            flush()
            model.markup.flushDocument = nil
            if model.markup.selected?.id != package.id { model.markup.documentSession = nil }
        }
        .alert("Couldn't Save Markup", isPresented: Binding(get: { session?.error != nil }, set: { if !$0 { session?.error = nil } })) {
            Button("OK", role: .cancel) { }
        } message: { Text(session?.error ?? "") }
        .alert(session?.textEntry?.editing == nil ? "Add Text" : "Edit Text",
               isPresented: Binding(get: { session?.textEntry != nil }, set: { if !$0 { session?.textEntry = nil } })) {
            TextField("Text", text: $textDraft, axis: .vertical)
                .accessibilityIdentifier("markup-text-field")
            Button("Cancel", role: .cancel) { session?.textEntry = nil }
            Button(session?.textEntry?.editing == nil ? "Add" : "Done") { session?.commitText(textDraft) }
        }
        .onChange(of: session?.textEntry) { _, entry in textDraft = entry?.text ?? "" }
        .sheet(item: $share) { share in ShareSheet(url: share.url) }
        .sheet(item: $savingPDF) { package in MarkupSavePDFSheet(package: package) }
    }

    @ViewBuilder private var pages: some View {
        if let message = session?.loadError {
            Text(message)
                .font(theme.ui(theme.uiSize)).foregroundStyle(theme.textMuted.color)
                .multilineTextAlignment(.center)
                .padding(theme.space6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let session, session.isLoaded {
            PaperDocumentView(session: session, revision: session.revision, settings: session.settings,
                              selection: session.selection, pageCount: session.pageSizes.count,
                              searchNavigationToken: session.search.navigationToken,
                              searchMatchCount: session.search.pageMatches.count,
                              searchCurrentIndex: session.search.currentIndex,
                              sawPencil: sawPencil, showsHint: !hintSeen, theme: theme,
                              onPencil: { sawPencil = true })
                .ignoresSafeArea()
                .overlay(alignment: .top) {
                    if session.search.isPresented {
                        PDFSearchBar(controller: session.search)
                            .padding(.horizontal, theme.space3)
                            .padding(.top, theme.space2)
                    }
                }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var bar: some View {
        if let session, session.isLoaded, session.loadError == nil {
            MarkupToolBar(settings: session.settings, hasSelection: session.selection != nil,
                          choose: { session.choose($0) }, chooseColor: { session.choose($0) },
                          chooseSize: { session.choose($0) }, delete: { session.deleteSelection() },
                          editText: session.selectedTextBox.map { box in { session.beginEditingText(page: box.page, id: box.id) } })
                .ecGlass(.control, in: RoundedRectangle(cornerRadius: theme.drawerRowRadius), floating: true)
                .padding(.horizontal, theme.space3)
                .padding(.bottom, theme.space2)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button { session?.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(session?.canUndo != true)
                .accessibilityIdentifier("annotator-undo")
            Button { session?.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(session?.canRedo != true)
                .accessibilityIdentifier("annotator-redo")
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                guard let session else { return }
                if session.search.isPresented { session.search.dismiss() } else { session.search.present() }
            } label: {
                Label("Find", systemImage: "magnifyingglass")
            }
            .disabled(!ready)
            .accessibilityLabel("Find in PDF")
            .accessibilityIdentifier("annotator-find")
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button(isSharing ? "Preparing…" : "Share") { shareDocument() }
                    .disabled(!ready || isSharing)
                Button("Save PDF to…") { saveThenPickFolder() }
                    .disabled(!ready || isSharing)
                    .accessibilityIdentifier("annotator-save-pdf")
            } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("More Actions")
                .accessibilityIdentifier("annotator-menu")
        }
        // Done: in the folding iPhone's vertical bar (landscape), the checkmark right under “…”.
        if MarkupDonePlacement.verticalBar(pad: UIDevice.current.userInterfaceIdiom == .pad, size: size) {
            ToolbarItem(placement: .primaryAction) {
                Button { done() } label: { Label("Done", systemImage: MarkupDonePlacement.symbol) }
                    .accessibilityIdentifier("annotator-done")
            }
        } else {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { done() }.accessibilityIdentifier("annotator-done")
            }
        }
    }

    private var ready: Bool { session?.isLoaded == true && session?.loadError == nil }

    /// The session for this document: the one already open (the annotator built again), else a new one.
    private func open() async {
        if let existing = model.markup.documentSession as? MarkupPaperSession, existing.package.id == package.id {
            session = existing
            return
        }
        let created = MarkupPaperSession(package: package, model: model)
        model.markup.documentSession = created
        session = created
        await created.load()
    }

    /// Saves what changed now (the app leaving, the annotator going); the system gives the save
    /// time to finish if the app is on its way to the background.
    private func flush() {
        guard let session, session.isLoaded else { return }
        let background = UIApplication.shared.beginBackgroundTask(withName: "Save markup")
        Task {
            await session.save(highlights: true, select: false)
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
    }

    private func done() {
        hintSeen = true
        guard let session, session.isLoaded else { model.markup.selected = nil; return }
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
            do { share = AppModel.ExportShare(url: try await session.exportPDF()) }
            catch { session.error = error.localizedDescription }
        }
    }

    private func saveThenPickFolder() {
        guard let session else { return }
        Task { if let saved = await session.save(highlights: true) { savingPDF = saved } }
    }
}

/// The document's zooming scroll surface (`PaperDocumentViewController`): two fingers pinch-zoom
/// up to 5× and pan smoothly around any page, while Apple Pencil touches never scroll or zoom and
/// go straight to the page's PaperKit canvas or shape layer. Pages have exact precomputed frames
/// (`PaperDocumentLayout`) and are mounted lazily only near the visible viewport, so long PDFs
/// stay fast and low-memory with zero lazy-stack jumping.
@available(iOS 27, *)
private struct PaperDocumentView: UIViewControllerRepresentable {
    let session: MarkupPaperSession
    let revision: Int
    let settings: MarkupToolSettings
    let selection: MarkupSelection?
    let pageCount: Int
    let searchNavigationToken: Int
    let searchMatchCount: Int
    let searchCurrentIndex: Int?
    let sawPencil: Bool
    let showsHint: Bool
    let theme: Theme
    let onPencil: () -> Void

    func makeUIViewController(context: Context) -> PaperDocumentViewController {
        PaperDocumentViewController(session: session, sawPencil: sawPencil, showsHint: showsHint,
                                    theme: theme, onPencil: onPencil)
    }

    func updateUIViewController(_ controller: PaperDocumentViewController, context: Context) {
        _ = revision
        _ = settings
        _ = selection
        _ = pageCount
        _ = searchMatchCount
        _ = searchCurrentIndex
        controller.sync(session: session, searchNavigationToken: searchNavigationToken,
                        sawPencil: sawPencil, showsHint: showsHint, theme: theme, onPencil: onPencil)
    }
}

/// The zooming `UIScrollView` that holds the document's pages. Excludes Apple Pencil touches from
/// panning and zooming (only fingers and trackpad/pointer scroll or pinch) and suppresses UIKit's
/// spontaneous `scrollRectToVisible` jumps when PaperKit becomes first responder or activates
/// selection/menus.
@available(iOS 27, *)
final class PaperDocumentScrollView: UIScrollView {
    var onLayout: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        minimumZoomScale = PaperDocumentLayout.minimumZoom
        maximumZoomScale = PaperDocumentLayout.maximumZoom
        bouncesZoom = true
        alwaysBounceVertical = true
        showsVerticalScrollIndicator = true
        showsHorizontalScrollIndicator = true
        delaysContentTouches = false
        canCancelContentTouches = true
        contentInsetAdjustmentBehavior = .automatic
        accessibilityIdentifier = "paper-document-scroll"
        // Apple Pencil writes on the pages; only fingers and trackpad/pointer pan or pinch-zoom.
        let nonPencil: [NSNumber] = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        panGestureRecognizer.allowedTouchTypes = nonPencil
        pinchGestureRecognizer?.allowedTouchTypes = nonPencil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }

    override func touchesShouldCancel(in view: UIView) -> Bool { true }

    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        // PaperKit becoming first responder or showing selection/edit UI must never jump the viewport.
    }
}

/// Hosts the zooming `PaperDocumentScrollView`, lays out exact page frames (`PaperDocumentLayout`),
/// and mounts `PaperPageHost` (with proper child view controller containment) only for pages near
/// the visible viewport.
@available(iOS 27, *)
@MainActor
final class PaperDocumentViewController: UIViewController, UIScrollViewDelegate {
    let scrollView = PaperDocumentScrollView()
    private let contentView = UIView()
    private let hintLabel = UILabel()
    private var session: MarkupPaperSession
    private var sawPencil: Bool
    private var showsHint: Bool
    private var theme: Theme
    private var onPencil: () -> Void

    private var layout = PaperDocumentLayout(pageSizes: [], viewportWidth: 1, padding: 16, spacing: 20)
    private var laidOutWidth: CGFloat = 0
    private var laidOutPageCount = -1
    private var laidOutShowsHint = false
    private var lastSearchNavigationToken = 0
    private var mounted: [Int: MountedPage] = [:]

    private struct MountedPage {
        let host: PaperPageHost
        let coordinator: PaperPageCoordinator
    }

    init(session: MarkupPaperSession, sawPencil: Bool, showsHint: Bool, theme: Theme, onPencil: @escaping () -> Void) {
        self.session = session
        self.sawPencil = sawPencil
        self.showsHint = showsHint
        self.theme = theme
        self.onPencil = onPencil
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var policy: PencilInputPolicy {
        PencilInputPolicy.make(isPad: UIDevice.current.userInterfaceIdiom == .pad, sawPencil: sawPencil)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.drawerBg.platform
        scrollView.backgroundColor = .clear
        scrollView.delegate = self
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.onLayout = { [weak self] in self?.handleScrollLayout() }
        view.addSubview(scrollView)
        contentView.backgroundColor = .clear
        scrollView.addSubview(contentView)

        hintLabel.text = "Write on the pages with Apple Pencil. Done keeps your marks; Share sends the PDF with them. Highlighter marks also go to Highlights."
        hintLabel.font = UIFont(name: "HelveticaNeue", size: theme.uiSizeSm) ?? UIFont.systemFont(ofSize: theme.uiSizeSm)
        hintLabel.textColor = theme.textMuted.platform
        hintLabel.numberOfLines = 0
        hintLabel.isHidden = !showsHint
        contentView.addSubview(hintLabel)

        PalmGuardRecognizer.install(on: scrollView)
        session.onDisplayChange = { [weak self] in self?.applyMounted() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        handleScrollLayout()
    }

    func sync(session: MarkupPaperSession, searchNavigationToken: Int, sawPencil: Bool, showsHint: Bool,
              theme: Theme, onPencil: @escaping () -> Void) {
        let sessionChanged = self.session !== session
        let layoutInvalid = sessionChanged || session.pageSizes.count != laidOutPageCount || showsHint != laidOutShowsHint
        if sessionChanged { self.session.onDisplayChange = nil }
        self.session = session
        self.session.onDisplayChange = { [weak self] in self?.applyMounted() }
        self.sawPencil = sawPencil
        self.showsHint = showsHint
        self.theme = theme
        self.onPencil = onPencil
        view.backgroundColor = theme.drawerBg.platform
        hintLabel.textColor = theme.textMuted.platform
        hintLabel.isHidden = !showsHint
        if sessionChanged { unmountAll() }
        applyMounted()
        if layoutInvalid { view.setNeedsLayout() }
        if searchNavigationToken != lastSearchNavigationToken {
            lastSearchNavigationToken = searchNavigationToken
            if let target = session.search.currentPageIndex { scrollToPage(target) }
        }
    }

    private func scrollToPage(_ index: Int) {
        guard layout.frames.indices.contains(index), scrollView.bounds.height > 0 else { return }
        let inset = scrollView.adjustedContentInset
        let y = layout.offsetY(for: (index, 0.5), viewportHeight: scrollView.bounds.height,
                               zoomScale: scrollView.zoomScale, topInset: inset.top, bottomInset: inset.bottom)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: true)
    }

    private func handleScrollLayout() {
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        let count = session.pageSizes.count
        let needsRelayout = abs(width - laidOutWidth) > 0.5 || count != laidOutPageCount || showsHint != laidOutShowsHint
        if needsRelayout {
            let previousWidth = laidOutWidth
            let anchor: (page: Int, yFraction: CGFloat)? = previousWidth > 0 && !layout.frames.isEmpty
                ? layout.anchor(for: scrollView.convert(scrollView.bounds, to: contentView)) : nil
            if scrollView.zoomScale != PaperDocumentLayout.minimumZoom {
                scrollView.zoomScale = PaperDocumentLayout.minimumZoom
            }
            let padding = theme.space4
            let spacing = theme.space5
            var topOffset: CGFloat = 0
            if showsHint {
                let innerWidth = max(width - padding * 2, 1)
                let size = hintLabel.sizeThatFits(CGSize(width: innerWidth, height: .greatestFiniteMagnitude))
                hintLabel.frame = CGRect(x: padding, y: padding, width: innerWidth, height: ceil(size.height))
                hintLabel.isHidden = false
                topOffset = ceil(size.height) + spacing
            } else {
                hintLabel.frame = .zero
                hintLabel.isHidden = true
            }
            layout = PaperDocumentLayout(pageSizes: session.pageSizes, viewportWidth: width,
                                         padding: padding, spacing: spacing, topOffset: topOffset)
            laidOutWidth = width
            laidOutPageCount = count
            laidOutShowsHint = showsHint
            contentView.transform = .identity
            contentView.frame = CGRect(origin: .zero, size: layout.contentSize)
            scrollView.contentSize = layout.contentSize
            for (index, page) in mounted where layout.frames.indices.contains(index) {
                page.host.frame = layout.frames[index]
            }
            if let anchor {
                let inset = scrollView.adjustedContentInset
                let y = layout.offsetY(for: anchor, viewportHeight: scrollView.bounds.height,
                                       zoomScale: scrollView.zoomScale, topInset: inset.top, bottomInset: inset.bottom)
                scrollView.setContentOffset(CGPoint(x: -inset.left, y: y), animated: false)
            }
        }
        centerContentView()
        updateVisiblePages()
    }

    private func centerContentView() {
        let origin = PaperDocumentLayout.contentOrigin(scaledContentSize: scrollView.contentSize,
                                                     viewportSize: scrollView.bounds.size)
        if contentView.frame.origin != origin { contentView.frame.origin = origin }
    }

    private func updateVisiblePages() {
        guard !layout.frames.isEmpty, scrollView.bounds.height > 0 else { return }
        let visible = scrollView.convert(scrollView.bounds, to: contentView)
        let mountBuffer = max(visible.height * 0.75, 200)
        let pictureBuffer = max(visible.height * 0.25, 80)
        let mountRange = layout.indices(inVerticalRange: (visible.minY - mountBuffer)...(visible.maxY + mountBuffer))
        let pictureRange = layout.indices(inVerticalRange: (visible.minY - pictureBuffer)...(visible.maxY + pictureBuffer))

        for index in Array(mounted.keys) where !mountRange.contains(index) {
            guard let page = mounted[index] else { continue }
            if session.selection?.page == index || page.host.capture.isCapturing { continue }
            page.coordinator.dropPicture()
            page.host.controller.willMove(toParent: nil)
            page.host.removeFromSuperview()
            page.host.controller.removeFromParent()
            mounted.removeValue(forKey: index)
        }

        for index in mountRange {
            if mounted[index] == nil { mount(index) }
        }

        for (index, page) in mounted {
            if pictureRange.contains(index) { page.coordinator.showPicture() } else { page.coordinator.dropPicture() }
        }
    }

    private func mount(_ index: Int) {
        guard session.pageSizes.indices.contains(index), session.markups.indices.contains(index),
              layout.frames.indices.contains(index) else { return }
        let size = session.pageSizes[index]
        let controller = PaperMarkupViewController(markup: session.markups[index], supportedFeatureSet: .latest)
        // The page's own size now, so ink lands in the same place before and after its picture.
        let picture = UIImageView(frame: CGRect(origin: .zero, size: size))
        picture.backgroundColor = .white
        controller.contentView = picture
        // A document's page is paper: its ink as on paper whatever the app's appearance.
        controller.overrideUserInterfaceStyle = .light
        let coordinator = PaperPageCoordinator(session: session, index: index, policy: { [weak self] in self?.policy ?? .anyInput },
                                               onPencil: { [weak self] in self?.onPencil() })
        controller.delegate = coordinator
        let host = PaperPageHost(controller: controller, pageSize: size)
        host.capture.page = index
        host.capture.session = session
        host.accessibilityLabel = "Page \(index + 1)"
        host.accessibilityIdentifier = "paper-page-\(index)"
        host.addGestureRecognizer(PencilTouchDetector { [weak self] in
            guard let self else { return }
            self.sawPencil = true
            self.applyMounted()
            self.onPencil()
        })
        coordinator.host = host
        coordinator.picture = picture

        addChild(controller)
        host.frame = layout.frames[index]
        host.setSearchHighlights(session.search.pageHighlights(for: index), theme: theme)
        contentView.addSubview(host)
        controller.didMove(toParent: self)
        coordinator.apply()
        mounted[index] = MountedPage(host: host, coordinator: coordinator)
    }

    private func unmountAll() {
        for (_, page) in mounted {
            page.coordinator.dropPicture()
            page.host.controller.willMove(toParent: nil)
            page.host.removeFromSuperview()
            page.host.controller.removeFromParent()
        }
        mounted.removeAll()
        laidOutPageCount = -1
    }

    private func applyMounted() {
        for (index, page) in mounted {
            page.coordinator.session = session
            page.coordinator.apply()
            page.host.setSearchHighlights(session.search.pageHighlights(for: index), theme: theme)
        }
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { contentView }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateVisiblePages()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContentView()
        updateVisiblePages()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        centerContentView()
        updateVisiblePages()
    }
}

/// Keeps one mounted page's PaperKit canvas synchronized with `MarkupPaperSession` (marks, tool,
/// touch policy, selection and lazy page picture).
@available(iOS 27, *)
@MainActor
final class PaperPageCoordinator: NSObject, @preconcurrency PaperMarkupViewController.Delegate {
    var session: MarkupPaperSession
    let index: Int
    private let policyProvider: () -> PencilInputPolicy
    private let onPencil: () -> Void
    weak var host: PaperPageHost?
    weak var picture: UIImageView?
    private var pictureTask: Task<Void, Never>?

    /// What this coordinator last put on (or read from) the canvas. The canvas's own properties
    /// are never read during SwiftUI updates: `PaperMarkupViewController` is observable.
    private var shownMarkup: PaperMarkup?
    private var shownTool: MarkupToolSettings?
    private var shownPolicy: PencilInputPolicy?
    private var shownSelection: Set<MarkupPaper.ElementID>?
    /// PaperKit reports marks this coordinator puts on the canvas as a change of its own, at once
    /// or a moment later. Ignore that echo within `echoWindow` when the ids match.
    private var pushed: (ids: Set<MarkupPaper.ElementID>, at: TimeInterval)?
    private var pushing = false
    static let echoWindow: TimeInterval = 0.6

    init(session: MarkupPaperSession, index: Int, policy: @escaping () -> PencilInputPolicy, onPencil: @escaping () -> Void) {
        self.session = session
        self.index = index
        self.policyProvider = policy
        self.onPencil = onPencil
    }

    /// The page's picture onto the page once it has been drawn.
    func showPicture() {
        guard picture?.image == nil, pictureTask == nil else { return }
        let session = self.session, index = self.index
        pictureTask = Task { [weak self] in
            let page = await session.picture(index)
            guard let self, !Task.isCancelled else { return }
            self.pictureTask = nil
            if let page { self.picture?.image = UIImage(cgImage: page.image) }
        }
    }

    /// The page left the visible area: drop its picture.
    func dropPicture() {
        pictureTask?.cancel()
        pictureTask = nil
        picture?.image = nil
    }

    /// Applies the session's marks, tool, touch policy and selection to the page's canvas.
    func apply() {
        guard let host else { return }
        let controller = host.controller
        guard session.markups.indices.contains(index) else { return }
        let markup = session.markups[index]
        if shownMarkup != markup {
            shownMarkup = markup
            pushed = (MarkupPaper.ids(markup), ProcessInfo.processInfo.systemUptime)
            pushing = true
            controller.markup = markup
            pushing = false
        }
        let settings = session.settings
        let policy = policyProvider()
        host.capture.policy = policy
        host.setCapturesInput(settings.tool.capturesInput)
        host.capture.tool = settings.tool
        host.capture.settings = settings
        if shownTool != settings || shownPolicy != policy {
            shownTool = settings
            shownPolicy = policy
            if settings.tool.inks {
                controller.drawingTool = session.inkTool
                controller.directTouchMode = .drawing
                // Once the Pencil has been seen (or on iPad), fingers scroll and pinch-zoom instead of drawing.
                controller.directTouchAutomaticallyDraws = (policy == .anyInput)
                controller.indirectPointerTouchMode = .drawing
            } else {
                controller.directTouchMode = .selection
                controller.directTouchAutomaticallyDraws = false
                controller.indirectPointerTouchMode = .selection
            }
        }
        let wanted = session.selection?.page == index ? session.selection?.ids ?? [] : []
        if shownSelection != wanted {
            shownSelection = wanted
            pushing = true
            controller.selection = wanted
            pushing = false
        }
    }

    func paperMarkupViewControllerDidChangeMarkup(_ controller: PaperMarkupViewController) {
        guard !pushing, let markup = controller.markup, session.markups.indices.contains(index) else { return }
        if let pushed, ProcessInfo.processInfo.systemUptime - pushed.at < Self.echoWindow, MarkupPaper.ids(markup) == pushed.ids {
            return
        }
        shownMarkup = markup
        pushed = nil
        guard markup != session.markups[index] else { return }
        session.change(page: index, to: markup, actionName: session.settings.tool.title)
    }

    func paperMarkupViewControllerDidChangeSelection(_ controller: PaperMarkupViewController) {
        guard !pushing else { return }
        let ids = controller.selection
        shownSelection = ids
        if ids.isEmpty {
            if session.selection?.page == index { session.select(page: index, ids: []) }
        } else if session.selection != MarkupSelection(page: index, ids: ids) {
            session.select(page: index, ids: ids)
        }
    }
}

/// A page's PaperKit canvas and the shape layer over it. Every touch reaches them: while UIKit
/// hit-tests a touch the event does not list it yet (its type is unknown there), so which touch
/// may draw is decided where the touch arrives (`MarkupCaptureView`, PaperKit's own canvas).
/// Deciding it here refused every touch once the Pencil was seen, the Pencil's too (2026-11-19).
@available(iOS 27, *)
final class PaperPageHost: UIView {
    let controller: PaperMarkupViewController
    let capture = MarkupCaptureView()
    let pageSize: CGSize
    private let searchOverlay = PaperSearchHighlightView()
    private var fittedWidth: CGFloat = 0
    /// Cached zoom last applied to `controller` so `layoutSubviews` never reads `PaperMarkupViewController`'s
    /// `@Observable` properties during a SwiftUI update pass.
    private var appliedZoom: CGFloat = 0

    init(controller: PaperMarkupViewController, pageSize: CGSize) {
        self.controller = controller
        self.pageSize = pageSize
        super.init(frame: .zero)
        backgroundColor = .white
        clipsToBounds = false
        layer.shadowColor = UIColor.black.withAlphaComponent(0.12).cgColor
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        layer.shadowOpacity = 1
        controller.view.clipsToBounds = true
        addSubview(controller.view)
        capture.backgroundColor = .clear
        capture.clipsToBounds = true
        capture.pageSize = pageSize
        addSubview(capture)
        searchOverlay.pageSize = pageSize
        addSubview(searchOverlay)
        let scroll = controller.scrollConfiguration
        scroll.isScrollEnabled = false
        scroll.scrollsToTop = false
        scroll.bounces = []
        scroll.alwaysBounces = []
        scroll.bouncesZoom = false
        scroll.visibleScrollIndicators = []
        scroll.contentInset = .zero
        scroll.contentInsetAdjustmentBehavior = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setSearchHighlights(_ highlights: (others: [CGRect], current: [CGRect]), theme: Theme) {
        searchOverlay.update(others: highlights.others, current: highlights.current, theme: theme)
    }

    /// Keeps `capture` in the view hierarchy only while a shape/text/number tool is active, so
    /// PaperKit's canvas is completely unobstructed (and UIKit's window hit-test cache invalidated)
    /// when Pen, Highlighter or Select is chosen.
    func setCapturesInput(_ enabled: Bool) {
        capture.isUserInteractionEnabled = enabled
        capture.isHidden = !enabled
        if enabled {
            if capture.superview !== self {
                insertSubview(capture, belowSubview: searchOverlay)
                capture.frame = bounds
            }
        } else if capture.superview === self {
            capture.removeFromSuperview()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        controller.view.frame = bounds
        capture.frame = bounds
        searchOverlay.frame = bounds
        layer.shadowPath = UIBezierPath(rect: bounds).cgPath
        guard bounds.width > 0, pageSize.width > 0 else { return }
        // The whole page across the canvas's width; zooming is owned by `PaperDocumentScrollView`.
        let zoom = bounds.width / pageSize.width
        if abs(appliedZoom - zoom) > 0.0001 {
            appliedZoom = zoom
            controller.zoomRange = zoom...zoom
            controller.scrollConfiguration.zoomScale = zoom
        }
        guard fittedWidth != bounds.width else { return }
        fittedWidth = bounds.width
        controller.setContentVisibleFrame(CGRect(origin: .zero, size: pageSize), animated: false)
    }
}

/// Non-interactive overlay drawing PDF search match rectangles over a mounted `PaperPageHost`.
private final class PaperSearchHighlightView: UIView {
    var pageSize: CGSize = .zero
    private var others: [CGRect] = []
    private var current: [CGRect] = []
    private var matchColor: UIColor = Theme.standard.pdfSearchMatch.platform
    private var currentColor: UIColor = Theme.standard.pdfSearchCurrentMatch.platform

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(others: [CGRect], current: [CGRect], theme: Theme) {
        let newMatch = theme.pdfSearchMatch.platform
        let newCurrent = theme.pdfSearchCurrentMatch.platform
        guard self.others != others || self.current != current
                || matchColor != newMatch || currentColor != newCurrent else { return }
        self.others = others
        self.current = current
        matchColor = newMatch
        currentColor = newCurrent
        isHidden = others.isEmpty && current.isEmpty
        if !isHidden { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        guard pageSize.width > 0, pageSize.height > 0, let context = UIGraphicsGetCurrentContext() else { return }
        let sx = bounds.width / pageSize.width
        let sy = bounds.height / pageSize.height
        context.setFillColor(matchColor.cgColor)
        for box in others {
            let scaled = CGRect(x: box.minX * sx, y: box.minY * sy, width: box.width * sx, height: box.height * sy)
                .insetBy(dx: -1.5, dy: -1)
            UIBezierPath(roundedRect: scaled, cornerRadius: 2).fill()
        }
        context.setFillColor(currentColor.cgColor)
        for box in current {
            let scaled = CGRect(x: box.minX * sx, y: box.minY * sy, width: box.width * sx, height: box.height * sy)
                .insetBy(dx: -1.5, dy: -1)
            UIBezierPath(roundedRect: scaled, cornerRadius: 2).fill()
        }
    }
}

/// EC Pad's layer for the tools PaperKit has no gesture for: a drag draws Box, Circle, Line or
/// Arrow (a live outline, then the shape at exactly that frame on release; the tool stays chosen);
/// a tap places Text (its words asked for) or the next Number. Points go to the page's Pencil
/// space (the canvas shows the page at its width, and UIKit maps touches through the outer scroll
/// view's zoom transform automatically). Two fingers always cancel capture so pinch-to-zoom works
/// with every tool; once the Pencil is seen (`policy`), a finger draws nothing here and scrolls.
@available(iOS 27, *)
final class MarkupCaptureView: UIView {
    weak var session: MarkupPaperSession?
    var page = 0
    var pageSize: CGSize = .zero
    var tool: MarkupTool = .pen
    var settings = MarkupToolSettings()
    var policy: PencilInputPolicy = .anyInput
    private let preview = CAShapeLayer()
    private var start: CGPoint?
    private weak var scroll: UIScrollView?

    /// A shape drag or tap is currently in progress.
    var isCapturing: Bool { start != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        preview.fillColor = nil
        preview.lineCap = .round
        preview.lineJoin = .round
        layer.addSublayer(preview)
        // Multiple touches reach us so a second finger immediately yields to two-finger pinch-zoom.
        isMultipleTouchEnabled = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Pencil space per point of this view.
    private var scale: CGFloat { bounds.width > 0 ? pageSize.width / bounds.width : 1 }

    func pagePoint(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * scale, y: point.y * scale) }

    private func enclosingScrollView() -> UIScrollView? {
        var ancestor = superview
        while let candidate = ancestor, !(candidate is UIScrollView) { ancestor = candidate.superview }
        return ancestor as? UIScrollView
    }

    private func activeTouchCount(_ touches: Set<UITouch>, event: UIEvent?) -> Int {
        if let all = event?.allTouches {
            let active = all.filter { $0.phase != .ended && $0.phase != .cancelled }.count
            if active > 0 { return active }
        }
        return touches.count
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let ancestor = enclosingScrollView()
        if activeTouchCount(touches, event: event) > 1 || ancestor?.isZooming == true {
            finish()
            return
        }
        guard let touch = touches.first, policy == .anyInput || touch.type == .pencil else { return }
        start = touch.location(in: self)
        scroll = ancestor
        // Pause finger pan only while a finger drags a shape; Pencil touches never drive the scroll view's pan.
        if touch.type != .pencil { ancestor?.panGestureRecognizer.isEnabled = false }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if activeTouchCount(touches, event: event) > 1 || scroll?.isZooming == true {
            finish()
            return
        }
        guard let start, let point = touches.first?.location(in: self), tool.dragsShape else { return }
        preview.path = MarkupGeometry.previewPath(tool, from: start, to: point, headLength: max(settings.size.strokeWidth * 3 / scale, 10))
        preview.strokeColor = settings.color.cgColor
        preview.lineWidth = settings.size.strokeWidth / scale
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        defer { finish() }
        guard let start, let end = touches.first?.location(in: self), let session else { return }
        let from = pagePoint(start), to = pagePoint(end)
        if tool.dragsShape {
            session.drawShape(page: page, from: from, to: to)
        } else if !MarkupGeometry.isDrag(from: from, to: to) {
            if tool == .number { session.placeNumber(page: page, at: to) }
            else if tool == .text { session.beginText(page: page, at: to) }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish() }

    private func finish() {
        start = nil
        preview.path = nil
        scroll?.panGestureRecognizer.isEnabled = true
        scroll = nil
    }
}
#endif
