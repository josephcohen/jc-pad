import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One lightweight overlay per editor. It never opens a window or takes the text view's
/// first responder. Geometry is shared with Ask/Enhance in SelectionPopover.swift.
@MainActor
final class EditorSelectionBar {
    private weak var controller: EditorController?
    private var pending: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var applying = false
    private var dragging = false
    private var actionRevision = 0
    private var resumeAfterSystemMenu = false
    var systemMenuOpen = false {
        didSet {
            if systemMenuOpen {
                dismiss()
                resumeAfterSystemMenu = true
            } else if oldValue && resumeAfterSystemMenu {
                selectionChanged()
            }
        }
    }
    private(set) var isVisible = false
    #if os(macOS)
    private var host: SelectionBarHostingView?
    private var eventMonitor: Any?
    private var formatMenuOpen = false
    #else
    private var host: UIHostingController<AnyView>?
    private var touchObserver: SelectionBarTouchObserver?
    #endif

    init(controller: EditorController) { self.controller = controller }

    deinit {
        pending?.cancel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        #if os(macOS)
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        #endif
    }

    func selectionChanged() {
        guard !applying else { return }
        dismiss()
        guard let controller, controller.onSelectionCommand != nil, controller.isEditable,
              controller.selection.length > 0 else { return }
        if systemMenuOpen { resumeAfterSystemMenu = true; return }
        #if os(macOS)
        if let scroll = controller.textView?.enclosingScrollView {
            installDismissalObservers(scroll: scroll)
        }
        #endif
        let selection = controller.selection
        let editCount = controller.storage.characterEditCount
        pending = Task { @MainActor [weak self, weak controller] in
            guard let delay = controller?.theme.selectionBarSettleDelay else { return }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, let controller, !Task.isCancelled,
                  controller.selection == selection, controller.storage.characterEditCount == editCount else { return }
            self.present()
        }
    }

    func beginSelecting() { dragging = true; dismiss() }
    func endSelecting() { dragging = false; selectionChanged() }
    func cancelSelecting() { dragging = false; dismiss() }

    /// Representables can replace their native view while the controller survives.
    func detach() {
        systemMenuOpen = false
        cancelSelecting()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        #if os(macOS)
        host?.removeFromSuperview()
        #else
        host?.willMove(toParent: nil)
        host?.view.removeFromSuperview()
        host?.removeFromParent()
        if let touchObserver { touchObserver.view?.removeGestureRecognizer(touchObserver) }
        touchObserver = nil
        #endif
    }

    func dismiss() {
        resumeAfterSystemMenu = false
        pending?.cancel()
        pending = nil
        isVisible = false
        #if os(macOS)
        host?.isHidden = true
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
        #else
        host?.view.isHidden = true
        #endif
    }

    private func present() {
        guard let controller, let tv = controller.textView, controller.canFormat else { return }
        #if os(macOS)
        let popoverOpen = controller.selectionPopover != nil
        let selecting = (tv as? EditorTextView)?.isMouseSelecting == true
        #else
        let popoverOpen = false // Ask/Enhance are currently Mac-only.
        let selecting = tv.isTracking || tv.isDragging || tv.isDecelerating
        #endif
        let rule = SelectionBarVisibility(selectionLength: controller.selection.length, settled: true,
            dragging: dragging || selecting, focusMode: controller.selectionBarFocusMode,
            tableEditing: controller.tableEditing != nil, popoverOpen: popoverOpen, systemMenuOpen: systemMenuOpen)
        guard rule.isVisible, let anchor = controller.selectionAnchorRect() else { return }
        let theme = controller.theme
        let state = SelectionBarState(text: controller.storage.nsString, selection: controller.selection,
                                      highlighted: controller.canRunSelectionCommand(.removeHighlight))
        let root = AnyView(SelectionBar(state: state,
            canComment: controller.canRunSelectionCommand(.comment), perform: { [weak self] in self?.perform($0) })
            .environment(\.theme, theme))
        #if os(macOS)
        guard let scroll = tv.enclosingScrollView else { return }
        if host == nil {
            let view = SelectionBarHostingView(rootView: root)
            view.setAccessibilityRole(.toolbar)
            view.setAccessibilityLabel("Selection formatting")
            host = view
        }
        guard let host else { return }
        host.rootView = root
        if host.superview !== scroll { host.removeFromSuperview(); scroll.addSubview(host) }
        let viewport = tv.visibleRect.insetBy(dx: theme.space2, dy: theme.space2)
        let rect = SelectionBarPlacement.frame(anchor: anchor, viewport: viewport,
            size: CGSize(width: theme.selectionBarWidth, height: theme.selectionBarHeight), gap: theme.space3)
        host.frame = scroll.convert(rect, from: tv)
        host.isHidden = false
        installDismissalObservers(scroll: scroll)
        #else
        if host == nil {
            let viewController = UIHostingController(rootView: root)
            viewController.view.backgroundColor = .clear
            viewController.view.accessibilityContainerType = .semanticGroup
            host = viewController
        }
        guard let host else { return }
        host.rootView = root
        if host.view.superview !== tv {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            var responder: UIResponder? = tv
            while let current = responder, !(current is UIViewController) { responder = current.next }
            let parent = responder as? UIViewController
            parent?.addChild(host)
            tv.addSubview(host.view)
            host.didMove(toParent: parent)
        }
        let inset = tv.adjustedContentInset
        let viewport = tv.bounds.inset(by: inset).insetBy(dx: theme.space2, dy: theme.space2)
        host.view.frame = SelectionBarPlacement.frame(anchor: anchor, viewport: viewport,
            size: CGSize(width: theme.selectionBarWidth, height: theme.selectionBarHeight), gap: theme.space3)
        host.view.isHidden = false
        tv.bringSubviewToFront(host.view)
        #endif
        isVisible = true
    }

    func perform(_ action: SelectionBarAction) {
        guard let controller, controller.canFormat else { dismiss(); return }
        actionRevision += 1
        applying = true
        defer { applying = false }
        switch action {
        case .comment:
            dismiss()
            if controller.canRunSelectionCommand(.comment) { controller.onSelectionCommand?(.comment) }
            return
        case .highlight:
            // The same Highlight as the menus: stored, never written into the text.
            dismiss()
            if controller.canRunSelectionCommand(.removeHighlight) { controller.onSelectionCommand?(.removeHighlight) }
            else if controller.canRunSelectionCommand(.highlight) { controller.onSelectionCommand?(.highlight) }
            return
        case .heading(let level): controller.setHeading(level)
        case .inline(let marker): controller.toggleInline(marker)
        case .list(let kind): controller.toggleList(kind)
        case .link:
            #if os(macOS)
            let clipboard = NSPasteboard.general.string(forType: .string)
            #else
            let clipboard = UIPasteboard.general.string
            #endif
            controller.linkSelection(clipboard: clipboard)
        }
        // Rebuild the pressed state and anchor after the undoable change; formatting keeps the
        // passage selected, except an empty link destination, which deliberately gets a caret.
        present()
        if controller.selection.length == 0 { dismiss() }
    }

    #if os(macOS)
    private func installDismissalObservers(scroll: NSScrollView) {
        if observers.isEmpty {
            scroll.contentView.postsBoundsChangedNotifications = true
            for (name, object) in [(NSView.boundsDidChangeNotification, scroll.contentView as AnyObject),
                                    (NSWindow.didResignKeyNotification, scroll.window as AnyObject?),
                                    (NSWindow.didResizeNotification, scroll.window as AnyObject?)] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.dismiss() }
                })
            }
            for (name, open) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.formatMenuOpen = open }
                })
            }
        }
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                // Native menu items live in their own window. Hiding their source on mouse-down
                // can cancel the chosen item; let the menu finish its action first.
                if self.formatMenuOpen {
                    if event.type == .keyDown {
                        if event.keyCode == 53 { self.dismiss() }
                        return false
                    }
                    if event.window !== self.host?.window { return false }
                }
                if let host = self.host, event.window === host.window,
                   host.bounds.contains(host.convert(event.locationInWindow, from: nil)),
                   event.type != .keyDown { return false }
                let escape = self.isVisible && event.type == .keyDown && event.keyCode == 53
                self.dismiss()
                return escape
            }
            return consumed ? nil : event
        }
    }
    #else
    func installTouchObserver(on view: UITextView) {
        if touchObserver?.view === view.window { return }
        if let touchObserver { touchObserver.view?.removeGestureRecognizer(touchObserver) }
        guard let window = view.window else { touchObserver = nil; dismiss(); return }
        let observer = SelectionBarTouchObserver()
        observer.bar = self
        observer.editor = view
        observer.cancelsTouchesInView = false
        observer.delaysTouchesBegan = false
        observer.delaysTouchesEnded = false
        window.addGestureRecognizer(observer)
        touchObserver = observer
    }

    fileprivate func isToolbarTouch(_ touch: UITouch) -> Bool {
        guard let host, let view = touch.view else { return false }
        return view.isDescendant(of: host.view)
    }

    fileprivate func outsideTouchBegan() -> Int {
        pending?.cancel()
        return actionRevision
    }

    fileprivate func outsideTouchEnded(since revision: Int) {
        // Let a SwiftUI menu item finish dispatching before hiding its source view. A formatting
        // action refreshes the bar; any other outside tap dismisses it.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.actionRevision == revision else { return }
            self.dismiss()
        }
    }
    #endif
}

#if os(macOS)
private final class SelectionBarHostingView: NSHostingView<AnyView> {
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
#else
/// Observes a text-selection drag, including a held handle, without recognizing or consuming
/// any gesture. UIKit's selection gestures and edit-menu items keep their normal behavior.
private final class SelectionBarTouchObserver: UIGestureRecognizer {
    weak var bar: EditorSelectionBar?
    weak var editor: UITextView?
    private var observing = false
    private var outsideRevision: Int?

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, bar?.isToolbarTouch(touch) != true else { return }
        guard let editor, touch.view?.isDescendant(of: editor) == true else {
            outsideRevision = bar?.outsideTouchBegan()
            return
        }
        observing = true
        bar?.beginSelecting()
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if observing { bar?.endSelecting() }
        if let outsideRevision { bar?.outsideTouchEnded(since: outsideRevision) }
        observing = false
        outsideRevision = nil
        state = .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        observing = false
        outsideRevision = nil
        bar?.cancelSelecting()
        state = .failed
    }
}
#endif
