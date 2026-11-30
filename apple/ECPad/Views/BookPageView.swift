import OSLog
import SwiftUI
import UniformTypeIdentifiers
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Serves a book's unpacked files to its page, and nothing else: `ecpad-book://book/<path>`
/// reads only inside the book's folder and only what its manifest lists (obfuscated fonts are
/// left out), with a Content-Security-Policy that allows no script and no network.
final class BookSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "ecpad-book"
    static let policy = "default-src 'none'; img-src ecpad-book: data:; style-src ecpad-book: 'unsafe-inline'; "
        + "font-src ecpad-book: data:; media-src ecpad-book:"

    private let source: EPUBFolder
    private let manifest: [String: String]
    private let blocked: Set<String>

    init(folder: URL, book: EPUBBook) {
        source = EPUBFolder(root: folder)
        manifest = book.manifest
        blocked = book.obfuscatedFonts
    }

    static func url(_ path: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "book"
        components.path = "/" + path
        return components.url
    }

    /// The container path a request names; nil outside the book. Pure.
    static func path(of url: URL) -> String? {
        guard url.scheme == scheme, url.host == "book" else { return nil }
        let raw = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        return ZipArchive.safePath(raw)
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let path = Self.path(of: url), !blocked.contains(path),
              manifest[path] != nil || path.hasPrefix("META-INF/") == false && source.contains(path),
              let data = try? source.read(path) else {
            let response = HTTPURLResponse(url: task.request.url ?? URL(fileURLWithPath: "/"), statusCode: 404, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Security-Policy": Self.policy])!
            task.didReceive(response)
            task.didFinish()
            return
        }
        let type = manifest[path].flatMap { $0.isEmpty ? nil : $0 } ?? Self.mimeType(path)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": type, "Content-Length": "\(data.count)",
                                                      "Content-Security-Policy": Self.policy])!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    static func mimeType(_ path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "xhtml", "xht": return "application/xhtml+xml"
        case "html", "htm": return "text/html"
        case "css": return "text/css"
        default: return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}

/// The page a chapter is shown on: a WKWebView with the book's scripts off, no network, its own
/// scheme, and the reader's script in its own world. Turns are the reader's (`BookReader`); this
/// only loads and answers.
@MainActor
final class BookPage: NSObject, BookPageDriver, WKNavigationDelegate, WKScriptMessageHandler {
    let webView: BookWebView
    private let world = WKContentWorld.world(name: BookReaderScript.world)
    private var loadContinuation: CheckedContinuation<Bool, Never>?
    /// The load awaited now: an earlier one interrupted by it must not answer for it.
    private var navigation: WKNavigation?
    weak var reader: BookReader?
    /// A link in the book to another place in it, or out of it (the system opens the web).
    var onLink: (URL) -> Void = { _ in }

    init(folder: URL, book: EPUBBook) {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(BookSchemeHandler(folder: folder, book: book), forURLScheme: BookSchemeHandler.scheme)
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.suppressesIncrementalRendering = true
        #if os(iOS)
        configuration.dataDetectorTypes = []
        configuration.allowsInlineMediaPlayback = false
        #endif
        let controller = configuration.userContentController
        controller.addUserScript(WKUserScript(source: BookReaderScript.viewport, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true, in: world))
        controller.addUserScript(WKUserScript(source: BookReaderScript.source, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: world))
        controller.addUserScript(WKUserScript(source: Self.selectionWatcher, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: world))
        webView = BookWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600), configuration: configuration)
        super.init()
        controller.add(WeakMessageHandler(self), contentWorld: world, name: "ecpad")
        webView.navigationDelegate = self
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.allowsLinkPreview = false
        #else
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        #endif
        webView.allowsBackForwardNavigationGestures = false
        #if os(iOS)
        webView.accessibilityIdentifier = "book-page"
        #else
        webView.setAccessibilityIdentifier("book-page")
        #endif
    }

    /// Tells the reader when a selection starts or ends (its Highlight button).
    private static let selectionWatcher = """
    document.addEventListener('selectionchange', () => {
      const s = window.getSelection();
      window.webkit.messageHandlers.ecpad.postMessage({ selection: !!(s && !s.isCollapsed) });
    });
    """

    var pageSize: CGSize { webView.bounds.size }

    func load(_ path: String) async -> Bool {
        guard let url = BookSchemeHandler.url(path) else { return false }
        loadContinuation?.resume(returning: false)
        return await withCheckedContinuation { continuation in
            loadContinuation = continuation
            navigation = webView.load(URLRequest(url: url))
        }
    }

    /// Answers within `timeout` seconds or not at all (nil): a page whose content process is
    /// starting slowly or has gone never holds the reader.
    func call(_ body: String, _ arguments: [String: Any]) async -> Any? {
        await call(body, arguments, timeout: 8)
    }

    func call(_ body: String, _ arguments: [String: Any], timeout: TimeInterval) async -> Any? {
        final class Once: @unchecked Sendable {
            var continuation: CheckedContinuation<Any?, Never>?
            func finish(_ value: Any?) {
                continuation?.resume(returning: value)
                continuation = nil
            }
        }
        let once = Once()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: world) { result in
                once.finish(try? result.get())
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { once.finish(nil) }
        }
    }

    private func finishLoad(_ ok: Bool) {
        let continuation = loadContinuation
        loadContinuation = nil
        continuation?.resume(returning: ok)
    }

    // MARK: WKNavigationDelegate

    static let log = Logger(subsystem: "com.eddie.ecpad", category: "books")

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === self.navigation else { return }
        finishLoad(true)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard navigation === self.navigation else { return }
        let e = error as NSError
        Self.log.error("chapter load failed: \(e.domain, privacy: .public) \(e.code, privacy: .public)")
        finishLoad(false)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard navigation === self.navigation else { return }
        let e = error as NSError
        Self.log.error("chapter load failed early: \(e.domain, privacy: .public) \(e.code, privacy: .public)")
        finishLoad(false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Self.log.error("book page process ended; loading the chapter again")
        finishLoad(false)
        reader?.pageProcessEnded()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.navigationType == .other, url.scheme == BookSchemeHandler.scheme { return .allow }
        if action.navigationType == .linkActivated { onLink(url) }
        return .cancel
    }

    // MARK: WKScriptMessageHandler

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let selected = body["selection"] as? Bool else { return }
        reader?.selectionChanged(selected)
    }
}

/// `WKUserContentController` keeps its handlers strongly; this breaks the cycle.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// The page's web view: Highlight and Add Note in the selection's menu.
final class BookWebView: WKWebView {
    var onHighlight: () -> Void = {}
    var onAddNote: () -> Void = {}

    #if os(iOS)
    override func buildMenu(with builder: UIMenuBuilder) {
        if builder.system == .context {
            let highlight = UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak self] _ in self?.onHighlight() }
            let note = UIAction(title: "Add Note", image: UIImage(systemName: "text.bubble")) { [weak self] _ in self?.onAddNote() }
            builder.insertChild(UIMenu(title: "", options: .displayInline, children: [highlight, note]), atStartOfMenu: .root)
        }
        super.buildMenu(with: builder)
    }
    #else
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let note = NSMenuItem(title: "Add Note", action: #selector(addNoteFromMenu), keyEquivalent: "")
        note.target = self
        let highlight = NSMenuItem(title: "Highlight", action: #selector(highlightFromMenu), keyEquivalent: "")
        highlight.target = self
        menu.insertItem(.separator(), at: 0)
        menu.insertItem(note, at: 0)
        menu.insertItem(highlight, at: 0)
    }

    @objc private func highlightFromMenu() { onHighlight() }
    @objc private func addNoteFromMenu() { onAddNote() }
    #endif
}

// MARK: The page in SwiftUI

/// The chapter's page: the web view, plus (iPhone, iPad) the Pencil layer that turns strokes over
/// the text into highlights and the finger's turns (an edge tap, a swipe); on the Mac a click on
/// either edge turns. Any size change lays the chapter out again around the same words.
struct BookPageArea: View {
    let reader: BookReader
    let page: BookPage
    let style: BookPageStyle
    var onTapHighlight: (BookHighlight) -> Void = { _ in }

    var body: some View {
        BookPageRepresentable(reader: reader, page: page, style: style, onTapHighlight: onTapHighlight)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(reader.book.title)
            .accessibilityIdentifier("book-page-area")
    }
}

/// Where a tap turns the page: the outer fifth on either side. Pure.
enum BookTapZone: Equatable {
    case previous, next, middle

    static func of(x: CGFloat, width: CGFloat) -> BookTapZone {
        guard width > 0 else { return .middle }
        if x < width * 0.2 { return .previous }
        if x > width * 0.8 { return .next }
        return .middle
    }
}

/// What a finger did on the page, for turning it.
enum BookTurnGesture: Equatable {
    case tap(CGPoint)
    /// Leftward (forward) or rightward.
    case swipe(forward: Bool)

    /// A quick touch that barely moved is a tap; a mostly sideways move of 40 pt or more a swipe;
    /// anything else (a long press selecting text, a scroll) nothing. Pure.
    static func classify(from start: CGPoint, to end: CGPoint, duration: TimeInterval) -> BookTurnGesture? {
        let dx = end.x - start.x, dy = end.y - start.y
        if abs(dx) < 10, abs(dy) < 10, duration < 0.35 { return .tap(end) }
        if abs(dx) >= 40, abs(dy) < abs(dx) * 0.6, duration < 0.8 { return .swipe(forward: dx < 0) }
        return nil
    }
}

#if os(iOS)
private struct BookPageRepresentable: UIViewRepresentable {
    let reader: BookReader
    let page: BookPage
    let style: BookPageStyle
    let onTapHighlight: (BookHighlight) -> Void

    func makeUIView(context: Context) -> BookPageContainer {
        let container = BookPageContainer(page: page)
        container.reader = reader
        container.onTapHighlight = onTapHighlight
        return container
    }

    func updateUIView(_ container: BookPageContainer, context: Context) {
        container.reader = reader
        container.style = style
        container.onTapHighlight = onTapHighlight
        container.attachIfSized()
    }
}

/// The web view under a Pencil layer. A finger reaches the page (select, tap an edge, swipe);
/// the Pencil draws on the layer, and what it covers becomes a highlight.
final class BookPageContainer: UIView {
    let page: BookPage
    let ink = BookInkOverlay()
    weak var reader: BookReader?
    var style: BookPageStyle?
    var onTapHighlight: (BookHighlight) -> Void = { _ in }

    init(page: BookPage) {
        self.page = page
        super.init(frame: .zero)
        page.webView.frame = bounds
        page.webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(page.webView)
        ink.frame = bounds
        ink.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(ink)
        ink.onStroke = { [weak self] points, width in
            guard let reader = self?.reader else { return }
            Task { @MainActor in
                _ = await reader.highlightStroke(points, band: max(4, width / 2))
                self?.ink.clear()
            }
        }
        // A finger's tap on an edge or a sideways swipe turns. WebKit's own recognizers take the
        // touches first, so this only watches them (it never recognizes) and decides at the end.
        let watcher = BookTurnWatcher { [weak self] gesture in self?.turn(gesture) }
        addGestureRecognizer(watcher)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        attachIfSized()
    }

    func attachIfSized() {
        guard let reader, let style, bounds.width > 1, bounds.height > 1 else { return }
        reader.attach(page, style: style)
    }

    private func turn(_ gesture: BookTurnGesture) {
        guard let reader, !reader.hasSelection else { return }
        switch gesture {
        case .swipe(let forward): if forward { reader.nextPage() } else { reader.previousPage() }
        case .tap(let location):
            let point = convert(location, to: page.webView)
            switch BookTapZone.of(x: point.x, width: page.webView.bounds.width) {
            case .previous: reader.previousPage()
            case .next: reader.nextPage()
            case .middle:
                Task { @MainActor [weak self] in
                    if let highlight = await reader.highlight(at: point) { self?.onTapHighlight(highlight) }
                }
            }
        }
    }

}

/// Watches one finger on the page without taking part: it never recognizes, so WebKit's
/// selection and links work as ever, and it reports a tap or swipe when the finger lifts.
final class BookTurnWatcher: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let report: (BookTurnGesture) -> Void
    private var start: (point: CGPoint, time: TimeInterval)?

    init(_ report: @escaping (BookTurnGesture) -> Void) {
        self.report = report
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // A touch that is drawing (the Pencil's layer took it) is never a turn.
        guard start == nil, touches.count == 1, let touch = touches.first, (event.allTouches?.count ?? 1) == 1,
              !(touch.view is BookInkOverlay) else {
            start = nil
            state = .failed
            return
        }
        start = (touch.location(in: view), touch.timestamp)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let start, let touch = touches.first,
           let gesture = BookTurnGesture.classify(from: start.point, to: touch.location(in: view), duration: touch.timestamp - start.time) {
            report(gesture)
        }
        self.start = nil
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        start = nil
        state = .failed
    }

    override func reset() {
        super.reset()
        start = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// The Pencil's layer over the text: it takes only Apple Pencil touches (a finger passes through
/// to the page), shows the stroke as a soft gray band while it is drawn, and hands its points
/// over when the Pencil lifts. In the Simulator's UI tests (`-ecpad.bookTestFingerInk YES`) a
/// finger draws too, since there is no Pencil there.
final class BookInkOverlay: UIView {
    var onStroke: ([CGPoint], CGFloat) -> Void = { _, _ in }
    static let strokeWidth: CGFloat = 18
    private let band = CAShapeLayer()
    private var points: [CGPoint] = []
    private var tracking: UITouch?
    private var fingerInk: Bool { UserDefaults.standard.bool(forKey: "ecpad.bookTestFingerInk") }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = false
        band.fillColor = nil
        band.lineCap = .round
        band.lineJoin = .round
        band.lineWidth = Self.strokeWidth
        band.strokeColor = UIColor.systemGray.withAlphaComponent(0.35).cgColor
        layer.addSublayer(band)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Only the Pencil lands here; anything else goes to the page beneath.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard self.point(inside: point, with: event) else { return nil }
        // The Simulator's stand-in: the middle of the page draws, its edges still turn it.
        if fingerInk { return BookTapZone.of(x: point.x, width: bounds.width) == .middle ? self : nil }
        guard let touches = event?.allTouches, touches.contains(where: { $0.type == .pencil }) else { return nil }
        return self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard tracking == nil, let touch = touches.first, touch.type == .pencil || fingerInk else { return }
        tracking = touch
        points = [touch.location(in: self)]
        redraw()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let tracking, touches.contains(tracking) else { return }
        for sample in event?.coalescedTouches(for: tracking) ?? [tracking] { points.append(sample.location(in: self)) }
        redraw()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let tracking, touches.contains(tracking) else { return }
        points.append(tracking.location(in: self))
        self.tracking = nil
        let stroke = points
        onStroke(stroke, Self.strokeWidth)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        tracking = nil
        clear()
    }

    func clear() {
        points = []
        redraw()
    }

    private func redraw() {
        let path = UIBezierPath()
        if let first = points.first {
            path.move(to: first)
            for point in points.dropFirst() { path.addLine(to: point) }
            if points.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y)) }
        }
        band.path = points.isEmpty ? nil : path.cgPath
    }
}
#else
private struct BookPageRepresentable: NSViewRepresentable {
    let reader: BookReader
    let page: BookPage
    let style: BookPageStyle
    let onTapHighlight: (BookHighlight) -> Void

    func makeNSView(context: Context) -> BookPageContainer {
        let container = BookPageContainer(page: page)
        container.reader = reader
        return container
    }

    func updateNSView(_ container: BookPageContainer, context: Context) {
        container.reader = reader
        container.style = style
        container.onTapHighlight = onTapHighlight
        container.attachIfSized()
    }
}

/// The web view; a click on either edge turns the page, a click on a highlight offers to remove it.
final class BookPageContainer: NSView, NSGestureRecognizerDelegate {
    let page: BookPage
    weak var reader: BookReader?
    var style: BookPageStyle?
    var onTapHighlight: (BookHighlight) -> Void = { _ in }

    init(page: BookPage) {
        self.page = page
        super.init(frame: .zero)
        page.webView.frame = bounds
        page.webView.autoresizingMask = [.width, .height]
        addSubview(page.webView)
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
        click.delegate = self
        page.webView.addGestureRecognizer(click)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        attachIfSized()
    }

    func attachIfSized() {
        guard let reader, let style, bounds.width > 1, bounds.height > 1 else { return }
        reader.attach(page, style: style)
    }

    @objc private func clicked(_ recognizer: NSClickGestureRecognizer) {
        guard let reader, !reader.hasSelection else { return }
        let location = recognizer.location(in: page.webView)
        // AppKit is y-up; the page's script counts from the top.
        let point = CGPoint(x: location.x, y: page.webView.isFlipped ? location.y : page.webView.bounds.height - location.y)
        switch BookTapZone.of(x: point.x, width: page.webView.bounds.width) {
        case .previous: reader.previousPage()
        case .next: reader.nextPage()
        case .middle:
            Task { @MainActor [weak self] in
                if let highlight = await reader.highlight(at: point) { self?.onTapHighlight(highlight) }
            }
        }
    }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: NSGestureRecognizer) -> Bool { true }
}
#endif
