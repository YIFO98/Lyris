import Foundation

/// Where a dropped card or desktop lyrics bar settles: against an edge of
/// the usable screen area (below the menu bar, above the Dock), the same
/// margin away that `FloatingLayout` keeps, or centered left to right, when
/// it was let go close enough.
public enum EdgeSnap {
    /// How close, in points, counts as "near" an edge or the center line.
    public static let threshold: CGFloat = 18
    /// Room left between the panel and the edge; the same as the layout's,
    /// so a later re-layout never moves a snapped panel.
    public static let gap: CGFloat = FloatingLayout.edgeMargin

    /// The move to apply to the panel at `content`, inside `visible`, the
    /// screen's usable area. Zero when nothing is near.
    public static func offset(
        for content: CGRect,
        in visible: CGRect,
        threshold: CGFloat = threshold,
        gap: CGFloat = gap
    ) -> CGSize {
        let horizontal = [
            visible.minX + gap - content.minX,
            visible.maxX - gap - content.maxX,
            visible.midX - content.midX,
        ]
        let vertical = [
            visible.minY + gap - content.minY,
            visible.maxY - gap - content.maxY,
        ]
        return CGSize(width: nearest(horizontal, within: threshold), height: nearest(vertical, within: threshold))
    }

    /// The smallest move within reach; zero when none is.
    private static func nearest(_ moves: [CGFloat], within threshold: CGFloat) -> CGFloat {
        moves
            .filter { abs($0) <= threshold }
            .min { abs($0) < abs($1) } ?? 0
    }
}
