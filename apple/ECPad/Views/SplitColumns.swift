#if os(iOS)
import SwiftUI
import UIKit

/// How the regular-width split (iPad, the iPhone Duo unfolded) shows its columns while the drawer
/// is open: the sidebar (and the list, when it shows) beside the note while it keeps an iPhone's
/// width (`Theme.splitColumnsFitBeside`), else sliding over it, where a tap on the dimmed note puts
/// them away (`SplitColumnsBridge`). Over the note the list column spans the floating sidebar and
/// UIKit insets its content past it, so the two stand side by side (2026-11-15).
struct SplitColumnsPlan: Equatable {
    let behavior: UISplitViewController.SplitBehavior
    let mode: UISplitViewController.DisplayMode

    /// nil while the columns are away (the drawer closed, Focus, Mark Up): SwiftUI's own state stands.
    /// `tileRefused`: the split could not tile at this width though the rule said it could
    /// (`SplitColumnsBridge.tileRefused`), so the columns go over the note.
    static func plan(open: Bool, withList: Bool, width: CGFloat, tileRefused: Bool = false, theme: Theme) -> SplitColumnsPlan? {
        guard open else { return nil }
        let beside = !tileRefused && theme.splitColumnsFitBeside(width: width, withList: withList)
        switch (withList, beside) {
        case (true, true): return SplitColumnsPlan(behavior: .tile, mode: .twoBesideSecondary)
        case (true, false): return SplitColumnsPlan(behavior: .overlay, mode: .twoOverSecondary)
        case (false, true): return SplitColumnsPlan(behavior: .tile, mode: .oneBesideSecondary)
        case (false, false): return SplitColumnsPlan(behavior: .overlay, mode: .oneOverSecondary)
        }
    }

    static func isOver(_ mode: UISplitViewController.DisplayMode) -> Bool {
        mode == .oneOverSecondary || mode == .twoOverSecondary
    }
}

/// The split's behavior follows the plan. SwiftUI writes its style's behavior onto the split on
/// every update: `.balanced` put tile back under columns planned over the note, UIKit then fell
/// back to “over” with the tile geometry (the list at x = 0 under the floating sidebar, the note
/// beside it, dimmed; 2026-11-15, the Duo in landscape). Both built-in styles resolve to one view
/// type, so `AnyView` keeps the split and its columns when the plan flips (a conditional would
/// rebuild them; `SplitSidebarButtonTests` checks the split survives).
struct SplitColumnsStyle: NavigationSplitViewStyle {
    let overlay: Bool

    func makeBody(configuration: Configuration) -> some View {
        overlay ? AnyView(ProminentDetailNavigationSplitViewStyle().makeBody(configuration: configuration))
            : AnyView(BalancedNavigationSplitViewStyle().makeBody(configuration: configuration))
    }
}

/// Puts `SplitColumnsPlan` on the `UISplitViewController` behind SwiftUI's `NavigationSplitView`.
/// SwiftUI's `.all` leaves it preferring `.oneBesideSecondary`, so after the first hide the drawer
/// came back as the list alone: the sidebar column, and with it the only Hide Sidebar button, stayed
/// off screen (2026-11-11, “how do I hide the sidebar in landscape on the Duo”). Columns over the
/// note go away on a tap on the note: UIKit's dimming view doesn't dismiss a preferred overlay mode,
/// so a tap outside the columns calls `dismiss` (the drawer closes, as the iPhone's does), whenever
/// the split shows them over the note, whatever the plan asked. UIKit tiles three columns only while
/// the note keeps about 464 pt (measured 2026-11-15; `minimumSecondaryColumnWidth` doesn't lower it),
/// so where the rule says tile and the split can't (880–933 pt) the bridge reports it
/// (`tileRefused`) and the plan goes over the note, with the geometry that keeps the list beside
/// the sidebar. Draws nothing.
///
/// The model's drawer is the split's only source: `ContentView` doesn't adopt the split's own
/// display-mode changes (a split made to replace another reports “secondary only” from its first
/// layout, which closed the drawer the moment a sidebar note opened, 2026-11-14) and bumps
/// `revision` instead, so the plan is put back. It is applied whenever the plan or revision
/// changes, and to every new split it finds (a replaced split gets it on its first layout), never
/// only once.
struct SplitColumnsBridge: UIViewRepresentable {
    let plan: SplitColumnsPlan?
    /// Bumped when the split changed its display mode on its own (`ContentView`).
    var revision = 0
    let dismiss: () -> Void
    /// The plan asked for tile and the split could not: it showed the columns over the note laid out
    /// as tiles (the list under the sidebar, the note beside it), or the list without the sidebar.
    var tileRefused: () -> Void = {}

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.isAccessibilityElement = false
        probe.accessibilityElementsHidden = true
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.plan = plan
        probe.revision = revision
        probe.dismiss = dismiss
        probe.tileRefused = tileRefused
        probe.applySoon(animated: context.transaction.animation != nil)
    }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var plan: SplitColumnsPlan?
        var revision = 0
        var dismiss: (() -> Void)?
        var tileRefused: (() -> Void)?
        private weak var tapHost: UIView?
        /// The split last driven: a different one (the split was replaced) gets the plan again.
        private weak var drivenSplit: UISplitViewController?
        private lazy var outsideTap: UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer(target: self, action: #selector(tappedOutside))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            return tap
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            applySoon(animated: false)
        }

        /// The detail column lays out whenever its split does (a new split's first layout, a
        /// display-mode change): a split that left the plan gets it back.
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let split = enclosingSplit else { return }
            if split !== drivenSplit || !matches(split) { applySoon(animated: false) }
            checkTileSoon()
        }

        /// Bumped by every layout and apply: only the last one's check runs.
        private var tileCheck = 0

        /// Once the split has settled (`drawerAnimation` after its last layout), a split that still
        /// shows what UIKit falls back to when it cannot tile reports it (`tileRefused`). Columns
        /// over the note with the note spanning the split are only on their way to tiles.
        private func checkTileSoon() {
            tileCheck &+= 1
            guard plan?.behavior == .tile else { return }
            let check = tileCheck
            DispatchQueue.main.asyncAfter(deadline: .now() + Theme.standard.drawerAnimation) { [weak self] in
                guard let self, check == tileCheck else { return }
                guard let plan, plan.behavior == .tile, let split = enclosingSplit, !split.isCollapsed, matches(split),
                      let note = split.viewController(for: .secondary)?.view, note.window != nil else { return }
                let noteBeside = note.convert(note.bounds, to: split.view).minX > 0
                let fellBack = SplitColumnsPlan.isOver(split.displayMode) && noteBeside
                    || plan.mode == .twoBesideSecondary && split.displayMode == .oneBesideSecondary
                if fellBack { tileRefused?() }
            }
        }

        /// On the next turn, after SwiftUI has set the split up for this update.
        func applySoon(animated: Bool) {
            DispatchQueue.main.async { [weak self] in self?.apply(animated: animated) }
        }

        /// The split prefers what the plan asks (the note alone while the columns are away).
        private func matches(_ split: UISplitViewController) -> Bool {
            guard let plan else { return split.preferredDisplayMode == .secondaryOnly }
            return split.preferredSplitBehavior == plan.behavior && split.preferredDisplayMode == plan.mode
                && split.displayMode != .secondaryOnly
        }

        private func apply(animated: Bool) {
            guard window != nil, let split = enclosingSplit else { return }
            drivenSplit = split
            if tapHost !== split.view {
                tapHost?.removeGestureRecognizer(outsideTap)
                split.view.addGestureRecognizer(outsideTap)
                tapHost = split.view
            }
            // Ours is the only sidebar button (`.toolbar(removing: .sidebarToggle)` doesn't always
            // reach the two-column split), and ours the only swipes (`IPadPanelSwipeGesture`): the
            // split never shows or hides its columns by itself.
            if split.displayModeButtonVisibility != .never { split.displayModeButtonVisibility = .never }
            if split.presentsWithGesture { split.presentsWithGesture = false }
            guard !split.isCollapsed, !matches(split) else { return }
            let change = {
                if let plan = self.plan {
                    // UIKit puts columns that are over the note away on a size change (the Duo
                    // turned or unfolded) and keeps preferring them: show them again.
                    let putAway = split.preferredDisplayMode == plan.mode
                    split.preferredSplitBehavior = plan.behavior
                    split.preferredDisplayMode = plan.mode
                    if putAway { split.show(.primary) }   // the list comes with the sidebar
                } else {
                    split.preferredDisplayMode = .secondaryOnly
                }
            }
            if animated && !Motion.systemReduced {
                UIView.animate(withDuration: Theme.standard.drawerAnimation, animations: change)
            } else {
                change()
            }
            checkTileSoon()
        }

        @objc func tappedOutside() { dismiss?() }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let split = enclosingSplit else { return false }
            return dismissesTap(at: touch.location(in: split.view))
        }

        /// A tap at `point` (in the split's view) puts the columns away: only on the note while the
        /// split shows the columns over it, never on the columns themselves.
        func dismissesTap(at point: CGPoint) -> Bool {
            guard let split = enclosingSplit, SplitColumnsPlan.isOver(split.displayMode) else { return false }
            let columns = [UISplitViewController.Column.primary, .supplementary].compactMap { split.viewController(for: $0)?.view }
            return !columns.contains { $0.window != nil && $0.convert($0.bounds, to: split.view).contains(point) }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        private var enclosingSplit: UISplitViewController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UIViewController, let split = controller.splitViewController { return split }
                responder = current.next
            }
            return nil
        }
    }
}
#endif
