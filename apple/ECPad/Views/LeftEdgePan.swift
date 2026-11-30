#if os(iOS)
import SwiftUI
import UIKit

/// The iPhone's drawer swipe: a real `UIScreenEdgePanGestureRecognizer` from the left edge, so it
/// begins only at the screen's edge and every tap and scroll that starts beside it reaches the
/// card or list under it (2026-11-14: a 24 pt hit-testable strip took the left edge of every card
/// and scroll on Home). Draws nothing: placed behind the shell, it puts the pan on the view of the
/// view controller that holds the shell while it is in a window. Reports the
/// finger's horizontal travel while it moves and once when it lifts (0 when cancelled).
struct LeftEdgePan: UIViewRepresentable {
    var isEnabled: Bool
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        anchor.isAccessibilityElement = false
        anchor.accessibilityElementsHidden = true
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) {
        anchor.changed = changed
        anchor.ended = ended
        if anchor.pan.isEnabled != isEnabled { anchor.pan.isEnabled = isEnabled }
    }

    static func dismantleUIView(_ anchor: Anchor, coordinator: ()) { anchor.detach() }

    final class Anchor: UIView {
        let pan = UIScreenEdgePanGestureRecognizer()
        var changed: ((CGFloat) -> Void)?
        var ended: ((CGFloat) -> Void)?
        private weak var host: UIView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            pan.edges = .left
            pan.addTarget(self, action: #selector(moved(_:)))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { attach() }
        }

        /// The view of the view controller that holds the shell (its responder chain's first).
        private func attach() {
            var responder: UIResponder? = self
            while let current = responder, !(current is UIViewController) { responder = current.next }
            guard let root = (responder as? UIViewController)?.viewIfLoaded, root !== host else { return }
            detach()
            root.addGestureRecognizer(pan)
            host = root
        }

        func detach() {
            host?.removeGestureRecognizer(pan)
            host = nil
        }

        @objc private func moved(_ pan: UIScreenEdgePanGestureRecognizer) {
            let travel = pan.translation(in: pan.view).x
            switch pan.state {
            case .began, .changed: changed?(travel)
            case .ended: ended?(travel)
            case .cancelled, .failed: ended?(0)
            default: break
            }
        }
    }
}
#endif
