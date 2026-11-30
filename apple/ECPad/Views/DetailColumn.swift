import PDFKit
import PencilKit
import QuickLook
import SwiftUI
#if os(macOS)
import Quartz
#endif

/// The right column: Insights or Highlights, a project's link or file, the project's overview, or
/// the note; with the columns away, the open item's project rail in its left margin (`ProjectRailHost`).
struct DetailColumn: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var size: CGSize = .zero

    var body: some View {
        // One answer for the rail and for the tables beside it (2026-11-17: a wide table, centred
        // on the pane, was drawn over the rail).
        let rail = model.projectRailShown(width: size.width, compact: isCompact, theme: theme)
        DetailColumnPage()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .overlay(alignment: .topLeading) {
                if let rail { ProjectRailHost(rail: rail, size: size) }
            }
            .onChange(of: rail == nil ? 0 : ProjectRail.reserve(theme), initial: true) { _, reserve in
                model.detailTableReserve = reserve
            }
    }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }
}

/// What the detail shows.
private struct DetailColumnPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.detailPage == .insights {
            InsightsPage()
        } else if model.detailPage == .highlights {
            HighlightsPage()
        } else if let folder = model.projectReadAllFolder {
            ProjectReadAllView(folder: folder)
        } else if let item = model.projectPreview {
            ProjectItemPreview(item: item)
        } else if let folder = model.showsProject {
            ProjectOverview(folder: folder)
        } else {
            NotePane()
        }
    }
}

/// Read bytes away from SwiftUI's render/update path; PDFKit receives only local data. The PDF is
/// read again only when its file's date or size changes, so a rescan keeps the page he is on; a
/// rescan retries one still downloading (its bytes may arrive without a new date).
///
/// A library file (`path`) with saved marks shows them (2026-11-18, `MarkedPDF`): the file at
/// once, then the marked pages in its place, on the same page, once they are made; made again
/// only when the marks' key changes (a save, another device's ink arriving), never per rescan.
/// Whenever they can't be made, the file is shown alone.
struct PDFPreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let url: URL
    /// The file's library path: its saved marks are shown over it (nil: the file alone).
    var path: String?
    /// Display title for new document markups created by direct Pencil highlighting.
    var title: String?
    /// Shared search controller (e.g. `model.pdfSearch` or `model.besidePDFSearch`); nil uses a
    /// local controller so previews in tests work standalone.
    var search: PDFSearchController?

    var body: some View {
        // One preview per file: a page kept across a swap is always this file's.
        PDFPreviewContent(url: url, path: path, title: title, externalSearch: search).id(url)
    }

    /// The file's modification date and size (one local stat, no read).
    static func stamp(_ url: URL) -> String {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return "-" }
        return "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)|\(info.st_size)"
    }
}

private struct PDFPreviewContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let url: URL
    let path: String?
    let title: String?
    let externalSearch: PDFSearchController?
    @State private var localSearch = PDFSearchController()
    /// The file itself.
    @State private var document: PDFDocument?
    @State private var retry = 0
    /// The file's marks over its markup's pages, while it has them.
    @State private var marked: PDFDocument?
    @State private var markedFailed = false
    @State private var markedRetry = 0
    /// Quiet inline status when a direct Pencil highlight is extracted and added to Highlights.
    @State private var highlightNotice: String?
    @State private var noticeTask: Task<Void, Never>?

    private var activeSearch: PDFSearchController { externalSearch ?? localSearch }
    private var displayTitle: String { title ?? url.deletingPathExtension().lastPathComponent }

    var body: some View {
        let marks = path.flatMap(model.markup.marks(forFile:))
        let shown = marked ?? document
        Group {
            if let shown {
                PDFDocumentPreview(
                    document: shown,
                    search: activeSearch,
                    pendingNavigation: path.flatMap { p in model.pendingPDFNavigation?.path == p ? model.pendingPDFNavigation : nil },
                    onConsumedNavigation: { model.pendingPDFNavigation = nil },
                    onPencilHighlight: path.map { filePath in
                        { strokesByPage in
                            Task {
                                let added = await model.addPDFPencilHighlights(strokesByPage, forFile: filePath, title: displayTitle, url: url)
                                showHighlightNotice(added: added)
                            }
                        }
                    }
                )
            } else {
                Text("In iCloud · Downloading…")
                    .font(theme.ui(theme.uiSize)).foregroundStyle(theme.textMuted.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .topTrailing) {
            if activeSearch.isPresented {
                PDFSearchBar(controller: activeSearch)
                    .padding(.top, theme.space3)
                    .padding(.horizontal, theme.space4)
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = highlightNotice {
                Text(verbatim: notice)
                    .font(theme.ui(theme.uiSizeSm, .medium))
                    .foregroundStyle(theme.textPrimary.color)
                    .padding(.horizontal, theme.space4)
                    .padding(.vertical, theme.space2)
                    .ecGlass(.control, in: Capsule(), floating: true)
                    .padding(.bottom, theme.space4)
                    .transition(.opacity)
                    .accessibilityIdentifier("pdf-highlight-notice")
            }
        }
        .task(id: "\(url.path)|\(PDFPreview.stamp(url))|\(retry)") {
            let data = await Task.detached(priority: .userInitiated) { try? MaterializedFile.readIfMaterialized(url) }.value
            guard !Task.isCancelled else { return }
            document = data.flatMap(PDFDocument.init(data:))
        }
        .task(id: "\(marks?.key ?? "-")|\(markedRetry)") {
            // The marks shown until new ones are made: never the bare file in between.
            guard let marks else { marked = nil; markedFailed = false; return }
            let covered = model.markup.selected?.id == marks.package.id
            let data = await MarkedPDF.build(marks, covered: covered)
            guard !Task.isCancelled else { return }
            marked = data.flatMap(PDFDocument.init(data:))
            markedFailed = marked == nil
        }
        .onChange(of: model.libraryContentRevision) {
            if document == nil { retry &+= 1 }
            if markedFailed { markedRetry &+= 1 }
        }
        .onDisappear { noticeTask?.cancel() }
    }

    private func showHighlightNotice(added: Int) {
        noticeTask?.cancel()
        highlightNotice = added > 0 ? "Added to Highlights" : "Highlight saved"
        noticeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            highlightNotice = nil
        }
    }
}

/// A project's link or file in the detail: a link's card (title, host, the page's first
/// paragraphs, Open in Browser), a PDF in PDFKit (with its saved marks), a picture with saved
/// marks as its marked one-page PDF, any other file in Quick Look.
struct ProjectItemPreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let item: ProjectItem

    var body: some View {
        Group {
            switch item.type {
            case .link:
                LinkPreviewCard(item: item)
            case .synthesis:
                SynthesisPreview(item: item)
            case .debate:
                ProjectDebateView(item: item)
            case .file:
                if model.projectFileMetadata(item.target)?.contentAvailable == false {
                    Text("In iCloud · Downloading…")
                        .font(theme.ui(theme.uiSize))
                        .foregroundStyle(theme.textMuted.color)
                } else if let url = model.libraryFileURL(item.target), model.projectFileMetadata(item.target) != nil {
                    // On iOS the pen at the top-right corner draws on a PDF or a picture (`PenBarButton`).
                    if url.pathExtension.lowercased() == "pdf" {
                        PDFPreview(url: url, path: item.target, title: item.title, search: model.pdfSearch)
                            .padding(.top, topInset)
                    } else if let marks = model.markup.marks(forFile: item.target) {
                        // A picture drawn on: its one-page PDF (what the ink was drawn on) with the
                        // ink; the picture itself is never changed.
                        PDFPreview(url: marks.folder.appendingPathComponent(MarkupStore.pdfName), path: item.target, title: item.title, search: model.pdfSearch)
                            .padding(.top, topInset)
                    } else {
                        FilePreview(url: url)
                            .padding(.top, topInset)
                    }
                } else {
                    missing
                }
            case .meeting:
                meetingMissing
            default:
                missing
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.mainBg.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(item.title)
    }

    private var missing: some View {
        Text("“\(item.title)” is not in its folder any more.")
            .font(theme.ui(theme.uiSize))
            .foregroundStyle(theme.textMuted.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var meetingMissing: some View {
        Text(GranolaMeetingLink.isMeeting(item.target)
             ? (model.granola.meetingStatus(for: item.target) ?? item.subtitle)
             : GranolaMeetingLink.iphoneMissingSubtitle)
            .font(theme.ui(theme.uiSize))
            .foregroundStyle(theme.textMuted.color)
            .multilineTextAlignment(.center)
            .frame(maxWidth: theme.insightsMeasure)
            .padding(theme.space6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var topInset: CGFloat {
        #if os(macOS)
        theme.titleBarHeight
        #else
        0
        #endif
    }
}

/// A web link's card: its title and host, the page's first paragraphs once read (read once a
/// session, through the same cache the summary uses), and Open in Browser. A Google Docs, Sheets
/// or Slides link is never read (its page is only Google's “enable JavaScript” notice): a Doc says
/// it can be imported and has Import as Note (the note replaces the link item); Sheets and Slides
/// show their title, host and Open in Browser only.
struct LinkPreviewCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL
    let item: ProjectItem
    /// Offscreen previews pin a Doc's card mid-download or showing why it failed.
    var previewWorking = false
    var previewFailure: String?
    @State private var page: WebPage?
    @State private var failed = false
    /// Why Import as Note didn't work (the import's words).
    @State private var importFailure: String?

    private var google: GoogleWorkspaceLink? { GoogleWorkspaceLink(item.target) }
    /// A Google Doc or a Notion page: imported as a note, never read here as a page.
    private var importable: ProjectImportLink? { ProjectImportLink(item.target) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.space4) {
                Text(verbatim: page?.title ?? item.title)
                    .font(theme.ui(theme.aiWindowTitleSize, .semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: item.subtitle)
                    .font(theme.ui(theme.uiSizeSm))
                    .foregroundStyle(theme.textMuted.color)
                if let importable {
                    docLine(importable)
                } else if google == nil {
                    pageText
                }
                HStack(spacing: theme.space3) {
                    if let importable {
                        Button("Import as Note") { importAsNote() }
                            .primaryAction(theme)
                            .disabled(working || !model.isUsable)
                            .help(importable.importHelp)
                            .accessibilityIdentifier("link-import-as-note")
                    }
                    Button("Open in Browser") { if let url = URL(string: item.target) { openURL(url) } }
                        .secondaryAction()
                }
                .padding(.top, theme.space3)
            }
            .font(theme.ui(theme.uiSize))
            .frame(maxWidth: theme.insightsMeasure, alignment: .leading)
            .padding(.horizontal, theme.space6)
            .padding(.top, topInset)
            .padding(.bottom, theme.space8)
            .frame(maxWidth: .infinity)
        }
        .task(id: item.target) {
            page = nil
            failed = false
            importFailure = nil
            guard google == nil, importable == nil else { return }
            let pages = await model.projectPages([ProjectWebLink(url: item.target, title: item.title)])
            page = pages.first.map { WebPage(title: $0.title, text: $0.text) }
            failed = page == nil
        }
    }

    /// The summary, then the page's first paragraphs (or why it couldn't be read).
    @ViewBuilder private var pageText: some View {
        if !item.detail.isEmpty {
            Text(verbatim: item.detail)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityLabel("Summary: \(item.detail)")
        }
        if let page {
            ForEach(Array(LinkPreviewCard.paragraphs(page.text).enumerated()), id: \.offset) { _, paragraph in
                Text(verbatim: paragraph)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        } else if failed {
            Text("The page could not be read here.").foregroundStyle(theme.textMuted.color)
        } else {
            HStack(spacing: theme.space3) {
                BusySpinner(label: "Reading the page")
                Text("Reading the page…").foregroundStyle(theme.textMuted.color)
            }
        }
    }

    /// A Doc's or Notion page's one line: importing, why it couldn't be imported, else that it can be.
    @ViewBuilder private func docLine(_ kind: ProjectImportLink) -> some View {
        if working {
            HStack(spacing: theme.space3) {
                BusySpinner(label: kind.progress)
                Text(verbatim: kind.progress).foregroundStyle(theme.textMuted.color)
            }
        } else {
            Text(verbatim: importFailure ?? previewFailure ?? (item.detail.isEmpty ? kind.cardLine : item.detail))
                .foregroundStyle(theme.textMuted.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private var working: Bool {
        previewWorking || model.projectListingLink(item.target).map { model.isImportingProjectDoc(folder: $0, link: item.target) } == true
    }

    private func importAsNote() {
        importFailure = nil
        let model = model, item = item
        Task { @MainActor in importFailure = await model.importLinkItemAsNote(item)?.localizedDescription }
    }

    /// The page's first paragraphs (at most `maxParagraphs`, each at most `maxCharacters`).
    static func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .map { $0.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 40 }
            .prefix(maxParagraphs)
            .map { $0.count > maxCharacters ? String($0.prefix(maxCharacters)) + "…" : $0 }
    }
    static let maxParagraphs = 4
    static let maxCharacters = 600

    private var topInset: CGFloat {
        #if os(macOS)
        theme.titleBarHeight + theme.space6
        #else
        theme.space5
        #endif
    }
}

extension PDFView {
    /// Shows `document` in place of the one shown, where the reader is (2026-11-18: the file's
    /// marks arriving, or the file read again, could send him to another page). Pages laid out the
    /// same (the marks over the file's own pages): the same scroll position, exactly. Otherwise the
    /// same page, clamped to the new document's last. The Mac keeps the spot from its
    /// `currentDestination` (the view's top-left corner, as `go(to:)` takes it); iOS reads another
    /// corner there and its `currentPage` is not always the top one, so it keeps the scroll offset.
    func swapDocument(_ document: PDFDocument) {
        guard self.document !== document else { return }
        let old = self.document
        let index = currentPage.flatMap { old?.index(for: $0) }
        #if os(macOS)
        let spot = currentDestination.flatMap { $0.page == currentPage ? $0.point : nil }
        #else
        let scroll = sequence(first: documentView, next: { $0?.superview }).lazy.compactMap { $0 as? UIScrollView }.first
        let offset = scroll?.contentOffset
        #endif
        self.document = document
        // Laid out for the new document first, or its own layout pass moves the page again.
        layoutDocumentView()
        guard let index, document.pageCount > 0, let page = document.page(at: min(index, document.pageCount - 1)) else { return }
        #if os(macOS)
        if let spot { return go(to: PDFDestination(page: page, at: spot)) }
        #else
        if let scroll, let offset, let old, Self.sameLayout(old, document, box: displayBox) { scroll.contentOffset = offset; return }
        #endif
        go(to: page)
    }

    /// The same number of pages, each shown at the same size (turned by its rotation).
    static func sameLayout(_ a: PDFDocument, _ b: PDFDocument, box: PDFDisplayBox) -> Bool {
        func shown(_ page: PDFPage) -> CGSize {
            let size = page.bounds(for: box).size
            return page.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
        }
        guard a.pageCount == b.pageCount else { return false }
        return (0..<a.pageCount).allSatisfy { index in
            guard let one = a.page(at: index), let two = b.page(at: index) else { return false }
            return shown(one) == shown(two)
        }
    }
    /// Jumps to a pending page/quote navigation target (e.g. from Highlights or a Highlights link).
    func applyPendingNavigation(_ nav: AppModel.PDFNavigationTarget) {
        guard let document else { return }
        if let query = nav.query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let hits = PDFSearchController.findSelections(for: needle, in: document)
            if let match = hits.first(where: { sel in
                guard let page = nav.page, let first = sel.pages.first else { return true }
                return document.index(for: first) == page
            }) ?? hits.first {
                setCurrentSelection(match, animate: true)
                go(to: match)
                return
            }
        }
        if let index = nav.page, document.pageCount > 0,
           let page = document.page(at: min(max(index, 0), document.pageCount - 1)) {
            go(to: page)
        }
    }
}

#if os(macOS)
/// A `PDFView` wired to EC Pad's `PDFSearchController` so Edit › Find (`⌘F`, `⌘G`, `⇧⌘G`, `⌘E`)
/// searches within the PDF whether focus is inside the PDF or on the surrounding window/list.
final class SearchablePDFView: PDFView {
    weak var searchController: PDFSearchController?
    private nonisolated(unsafe) var keyMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeKeyMonitor()
        guard window != nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleLocalKey(event) ?? event
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { removeKeyMonitor() }
        super.viewWillMove(toWindow: newWindow)
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handleLocalKey(_ event: NSEvent) -> NSEvent? {
        guard let window, window.isKeyWindow, let search = searchController else { return event }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags == .command || flags == [.command, .shift] else { return event }
        let key = event.charactersIgnoringModifiers?.lowercased()
        guard key == "f" || key == "g" else { return event }
        // Don't steal Find shortcuts from an active text editor (e.g. a note open beside this PDF)
        // or from our own search field while typing unless it's ⌘G / ⇧⌘G navigation.
        let responder = window.firstResponder
        let inOtherText = (responder is NSTextView || responder is NSTextField)
            && !((responder as? NSView)?.isDescendant(of: self) ?? false)
        if key == "f", flags == .command {
            guard !inOtherText else { return event }
            search.present(seed: currentSelection?.string)
            return nil
        }
        if key == "g", search.isPresented, search.matchCount > 0 {
            if flags == [.command, .shift] { search.previous() } else { search.next() }
            return nil
        }
        return event
    }

    @objc func performFindPanelAction(_ sender: Any?) {
        guard let search = searchController else { return }
        let tag = (sender as? NSValidatedUserInterfaceItem)?.tag ?? (sender as? NSControl)?.tag ?? 1
        switch NSTextFinder.Action(rawValue: tag) {
        case .showFindInterface:
            search.present(seed: currentSelection?.string)
        case .nextMatch:
            search.next()
        case .previousMatch:
            search.previous()
        case .setSearchString:
            search.present(seed: currentSelection?.string)
        case .hideFindInterface:
            search.dismiss()
        default:
            search.present()
        }
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(performFindPanelAction(_:)) {
            guard let search = searchController else { return false }
            switch NSTextFinder.Action(rawValue: item.tag) {
            case .showFindInterface, .hideFindInterface: return true
            case .nextMatch, .previousMatch: return search.matchCount > 0
            case .setSearchString: return !(currentSelection?.string ?? "").isEmpty
            default: return false
            }
        }
        if let action = item.action { return responds(to: action) }
        return true
    }
}

extension SearchablePDFView: NSUserInterfaceValidations {}

/// A PDF, scrolling, fit to the width, with integrated search and highlight navigation.
struct PDFDocumentPreview: NSViewRepresentable {
    @Environment(\.theme) private var theme
    let document: PDFDocument
    var search: PDFSearchController?
    var pendingNavigation: AppModel.PDFNavigationTarget?
    var onConsumedNavigation: () -> Void = {}
    var onPencilHighlight: (([Int: [PKStroke]]) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SearchablePDFView {
        let view = SearchablePDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = document
        view.searchController = search
        context.coordinator.bind(view: view, search: search, theme: theme)
        search?.attach(document: document)
        if let nav = pendingNavigation {
            view.applyPendingNavigation(nav)
            DispatchQueue.main.async { onConsumedNavigation() }
        }
        return view
    }

    func updateNSView(_ view: SearchablePDFView, context: Context) {
        let swapped = view.document !== document
        view.swapDocument(document)
        view.searchController = search
        context.coordinator.bind(view: view, search: search, theme: theme)
        search?.attach(document: document)
        if swapped { search?.apply(to: view, navigate: false, theme: theme) }
        if let nav = pendingNavigation {
            view.applyPendingNavigation(nav)
            DispatchQueue.main.async { onConsumedNavigation() }
        }
    }

    @MainActor
    final class Coordinator {
        private weak var boundSearch: PDFSearchController?
        private weak var view: SearchablePDFView?
        private var theme: Theme = .standard

        func bind(view: SearchablePDFView, search: PDFSearchController?, theme: Theme) {
            self.view = view
            self.theme = theme
            guard boundSearch !== search else { return }
            boundSearch?.onUpdate = nil
            boundSearch = search
            search?.onUpdate = { [weak self, weak view] navigate in
                guard let self, let view, let search = self.boundSearch else { return }
                search.apply(to: view, navigate: navigate, theme: self.theme)
            }
        }
    }
}

/// Any other file, in Quick Look.
struct FilePreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
    }
}
#else
/// Pencil-only gesture recognizer for direct highlighting right on `PDFView` (2026-11-29).
/// Uses `allowedTouchTypes = [.pencil]` (NEVER deciding touch type in `hitTest`, lesson 2026-11-19),
/// so finger scrolling, zooming, tapping and text selection stay 100% native `PDFView`.
final class PDFPencilHighlightGestureRecognizer: UIGestureRecognizer {
    var onStroke: ([Int: [PKStroke]]) -> Void = { _ in }
    var isHighlightingEnabled = true
    private weak var pdfView: PDFView?
    /// Active stroke drawn live under the Pencil tip.
    private let liveLayer = CAShapeLayer()
    /// Completed stroke preview kept visible until `MarkedPDF` swaps in the permanent highlight.
    private let pendingLayer = CAShapeLayer()
    private var livePath = UIBezierPath()
    private var pendingPath = UIBezierPath()
    private var pagePoints: [Int: [CGPoint]] = [:]
    private var clearTask: Task<Void, Never>?

    init(pdfView: PDFView) {
        self.pdfView = pdfView
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        let color = MarkupPaperColor.platform(Theme.markupHighlighter).withAlphaComponent(0.42).cgColor
        for layer in [pendingLayer, liveLayer] {
            layer.fillColor = nil
            layer.strokeColor = color
            layer.lineWidth = 16
            layer.lineCap = .round
            layer.lineJoin = .round
            pdfView.layer.addSublayer(layer)
        }
    }

    func clearPendingPreview() {
        clearTask?.cancel()
        clearTask = nil
        pendingPath = UIBezierPath()
        pendingLayer.path = nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard isHighlightingEnabled, let pdfView, let touch = touches.first, touch.type == .pencil else {
            state = .failed
            return
        }
        pagePoints = [:]
        livePath = UIBezierPath()
        let pt = touch.location(in: pdfView)
        livePath.move(to: pt)
        liveLayer.path = livePath.cgPath
        record(point: pt, in: pdfView)
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let pdfView, let touch = touches.first else { return }
        for sample in event.coalescedTouches(for: touch) ?? [touch] {
            let pt = sample.location(in: pdfView)
            livePath.addLine(to: pt)
            record(point: pt, in: pdfView)
        }
        liveLayer.path = livePath.cgPath
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let pdfView, let document = pdfView.document else {
            liveLayer.path = nil
            state = .cancelled
            return
        }
        if let touch = touches.first {
            let pt = touch.location(in: pdfView)
            livePath.addLine(to: pt)
            record(point: pt, in: pdfView)
        }
        var strokesByPage: [Int: [PKStroke]] = [:]
        for (pageIndex, pdfPts) in pagePoints where !pdfPts.isEmpty {
            guard let page = document.page(at: pageIndex) else { continue }
            let pencilPts = PDFPencilHighlight.pencilPoints(pdfPts, on: page)
            if let stroke = PDFPencilHighlight.markerStroke(pencilPoints: pencilPts) {
                strokesByPage[pageIndex, default: []].append(stroke)
            }
        }
        if !strokesByPage.isEmpty {
            pendingPath.append(livePath)
            pendingLayer.path = pendingPath.cgPath
            clearTask?.cancel()
            clearTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                self?.clearPendingPreview()
            }
            onStroke(strokesByPage)
        }
        liveLayer.path = nil
        livePath = UIBezierPath()
        pagePoints = [:]
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        liveLayer.path = nil
        livePath = UIBezierPath()
        pagePoints = [:]
        state = .cancelled
    }

    private func record(point: CGPoint, in pdfView: PDFView) {
        guard let document = pdfView.document, let page = pdfView.page(for: point, nearest: true) else { return }
        let index = document.index(for: page)
        guard index != NSNotFound else { return }
        let pdfPoint = pdfView.convert(point, to: page)
        if let last = pagePoints[index]?.last, hypot(pdfPoint.x - last.x, pdfPoint.y - last.y) < 1.5 { return }
        pagePoints[index, default: []].append(pdfPoint)
    }
}

/// A `PDFView` with hardware-keyboard Find shortcuts (`⌘F`, `⌘G`, `⇧⌘G`, `Esc`) and direct
/// Apple Pencil highlighting (`PDFPencilHighlightGestureRecognizer`).
final class SearchablePDFView: PDFView {
    weak var searchController: PDFSearchController?
    private(set) var pencilHighlighter: PDFPencilHighlightGestureRecognizer!

    override init(frame: CGRect) {
        super.init(frame: frame)
        pencilHighlighter = PDFPencilHighlightGestureRecognizer(pdfView: self)
        addGestureRecognizer(pencilHighlighter)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        pencilHighlighter = PDFPencilHighlightGestureRecognizer(pdfView: self)
        addGestureRecognizer(pencilHighlighter)
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        commands.append(UIKeyCommand(input: "f", modifierFlags: .command, action: #selector(findInPDF)))
        if searchController?.isPresented == true {
            commands.append(UIKeyCommand(input: "g", modifierFlags: .command, action: #selector(findNextInPDF)))
            commands.append(UIKeyCommand(input: "g", modifierFlags: [.command, .shift], action: #selector(findPreviousInPDF)))
            commands.append(UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(dismissFindInPDF)))
        }
        return commands
    }

    @objc private func findInPDF() { searchController?.present(seed: currentSelection?.string) }
    @objc private func findNextInPDF() { searchController?.next() }
    @objc private func findPreviousInPDF() { searchController?.previous() }
    @objc private func dismissFindInPDF() { searchController?.dismiss() }
}

/// A PDF, scrolling, fit to the width, with integrated search and direct Apple Pencil highlighting.
struct PDFDocumentPreview: UIViewRepresentable {
    @Environment(\.theme) private var theme
    let document: PDFDocument
    var search: PDFSearchController?
    var pendingNavigation: AppModel.PDFNavigationTarget?
    var onConsumedNavigation: () -> Void = {}
    var onPencilHighlight: (([Int: [PKStroke]]) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SearchablePDFView {
        let view = SearchablePDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = document
        view.searchController = search
        view.pencilHighlighter.isHighlightingEnabled = onPencilHighlight != nil
        view.pencilHighlighter.onStroke = { strokes in onPencilHighlight?(strokes) }
        context.coordinator.bind(view: view, search: search, theme: theme)
        search?.attach(document: document)
        if let nav = pendingNavigation {
            view.applyPendingNavigation(nav)
            DispatchQueue.main.async { onConsumedNavigation() }
        }
        return view
    }

    func updateUIView(_ view: SearchablePDFView, context: Context) {
        let swapped = view.document !== document
        view.swapDocument(document)
        if swapped { view.pencilHighlighter.clearPendingPreview() }
        view.searchController = search
        view.pencilHighlighter.isHighlightingEnabled = onPencilHighlight != nil
        view.pencilHighlighter.onStroke = { strokes in onPencilHighlight?(strokes) }
        context.coordinator.bind(view: view, search: search, theme: theme)
        search?.attach(document: document)
        if swapped { search?.apply(to: view, navigate: false, theme: theme) }
        if let nav = pendingNavigation {
            view.applyPendingNavigation(nav)
            DispatchQueue.main.async { onConsumedNavigation() }
        }
    }

    @MainActor
    final class Coordinator {
        private weak var boundSearch: PDFSearchController?
        private weak var view: SearchablePDFView?
        private var theme: Theme = .standard

        func bind(view: SearchablePDFView, search: PDFSearchController?, theme: Theme) {
            self.view = view
            self.theme = theme
            guard boundSearch !== search else { return }
            boundSearch?.onUpdate = nil
            boundSearch = search
            search?.onUpdate = { [weak self, weak view] navigate in
                guard let self, let view, let search = self.boundSearch else { return }
                search.apply(to: view, navigate: navigate, theme: self.theme)
            }
        }
    }
}

/// Any other file, in Quick Look.
struct FilePreview: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        if context.coordinator.url != url {
            context.coordinator.url = url
            controller.reloadData()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}
#endif
