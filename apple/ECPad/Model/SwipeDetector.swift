import CoreGraphics
#if os(macOS)
import AppKit
#endif

/// Two-finger horizontal trackpad swipe -> hide or show the drawer, once per gesture.
/// Pure: fed phase + deltas (from `NSEvent` on the Mac), returns a decision.
struct SwipeDetector {
    enum Phase { case began, changed, ended, other }

    /// Finger travel (pt) before a swipe counts, and how much more horizontal than vertical it must be.
    static let threshold: CGFloat = 60
    static let dominance: CGFloat = 2

    private var dx: CGFloat = 0
    private var dy: CGFloat = 0
    private var fired = false

    /// Returns `true` (hide: fingers moved left), `false` (show: fingers moved right), or nil.
    /// `fingerDX` is already normalized to finger direction (positive = right).
    mutating func feed(phase: Phase, momentum: Bool, precise: Bool, fingerDX: CGFloat, dy deltaY: CGFloat) -> Bool? {
        guard precise, !momentum else { return nil }
        if phase == .began { dx = 0; dy = 0; fired = false }
        guard phase == .began || phase == .changed else { return nil }
        dx += fingerDX
        dy += abs(deltaY)
        guard !fired, abs(dx) > Self.threshold, abs(dx) > dy * Self.dominance else { return nil }
        fired = true
        return dx < 0
    }

    #if os(macOS)
    /// Scroll-wheel events from a trackpad (precise deltas with a phase; momentum ignored).
    mutating func feed(_ event: NSEvent) -> Bool? {
        guard event.type == .scrollWheel else { return nil }
        let phase: Phase = event.phase.contains(.began) ? .began
            : event.phase.contains(.changed) ? .changed
            : event.phase.contains(.ended) || event.phase.contains(.cancelled) ? .ended : .other
        // Natural scrolling inverts the deltas; normalize to finger direction.
        let finger = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        return feed(phase: phase, momentum: !event.momentumPhase.isEmpty, precise: event.hasPreciseScrollingDeltas,
                    fingerDX: finger, dy: event.scrollingDeltaY)
    }
    #endif
}
