import SwiftUI

/// A small control's hit area grown to the platform's minimum (`Theme.minimumHitTarget`: 44 pt on
/// iOS) without moving anything: the label is padded out to that size for hit-testing and the
/// padding is taken back from the layout, so the extra reaches over the room around the face and
/// the face, its row and its neighbours stay where they were. Apply it inside a Button's or a
/// Menu's label (a plain button hit-tests its label's shape).
struct TouchTarget: ViewModifier {
    @Environment(\.theme) private var theme
    /// The width is real layout instead (at least the minimum): for two small controls side by
    /// side whose spilled areas would overlap.
    var widthInLayout = false
    @State private var face: CGSize = .zero

    func body(content: Content) -> some View {
        let side = theme.minimumHitTarget
        let sized = content.frame(minWidth: widthInLayout ? side : nil)
        let (dx, dy) = Self.spill(face: face, minimum: side)
        sized
            .onGeometryChange(for: CGSize.self) { $0.size } action: { face = $0 }
            .padding(.horizontal, dx)
            .padding(.vertical, dy)
            .contentShape(Rectangle())
            .padding(.horizontal, -dx)
            .padding(.vertical, -dy)
    }

    /// How far the hit area reaches past each side of a `face`-sized label.
    static func spill(face: CGSize, minimum: CGFloat) -> (dx: CGFloat, dy: CGFloat) {
        (max(0, (minimum - face.width) / 2), max(0, (minimum - face.height) / 2))
    }
}

extension View {
    /// See `TouchTarget`.
    func touchTarget(widthInLayout: Bool = false) -> some View {
        modifier(TouchTarget(widthInLayout: widthInLayout))
    }
}
