import CoreGraphics
import Foundation

/// How the margin's ink becomes notes. Pure; tested in `BookMarginTests`.
enum BookMarginInk {
    /// Strokes written together: sorted by their tops, a stroke joins the group above it when it
    /// starts within `gap` of that group's bottom. Returns indexes into `bounds`, top to bottom.
    static func groups(_ bounds: [CGRect], gap: CGFloat = 28) -> [[Int]] {
        let order = bounds.indices.filter { !bounds[$0].isNull }.sorted { bounds[$0].minY < bounds[$1].minY }
        var result: [[Int]] = []
        var bottom = -CGFloat.infinity
        for index in order {
            let rect = bounds[index]
            if !result.isEmpty, rect.minY <= bottom + gap {
                result[result.count - 1].append(index)
                bottom = max(bottom, rect.maxY)
            } else {
                result.append([index])
                bottom = rect.maxY
            }
        }
        return result
    }

    /// How much a note's ink is scaled to fit a margin of `width` (written in a wider one: smaller;
    /// never enlarged).
    static func scale(noteWidth: Double, marginWidth: CGFloat) -> CGFloat {
        guard noteWidth > 0, marginWidth > 0 else { return 1 }
        return min(1, marginWidth / CGFloat(noteWidth))
    }

    /// Typed notes' tops on the page: each at its line, pushed down below the one above (`gap`
    /// apart) so none overlap. Pure.
    static func stacked(_ items: [(top: CGFloat, height: CGFloat)], gap: CGFloat = 6) -> [CGFloat] {
        let order = items.indices.sorted { items[$0].top < items[$1].top }
        var result = Array(repeating: CGFloat(0), count: items.count)
        var next = -CGFloat.infinity
        for index in order {
            let top = max(items[index].top, next)
            result[index] = top
            next = top + items[index].height + gap
        }
        return result
    }
}
