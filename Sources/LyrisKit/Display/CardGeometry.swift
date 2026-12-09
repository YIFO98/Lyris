import Foundation

/// How the card lays itself out. It follows the height the user dragged
/// the card to: lower forms drop what does not fit, taller ones add the
/// cover and, with room to spare, the queue.
public enum CardForm: String, Equatable, Sendable, CaseIterable {
    /// A low strip: cover, the current line, play and next.
    case strip
    /// The cover beside the song, the lines and the seek bar; controls
    /// take the song's place under the pointer. The size the card had
    /// before it could be resized.
    case compact
    /// Two rows: cover and lines above, the controls always shown below.
    case stacked
    /// A large cover on top, song and lines under it; controls float over
    /// the cover under the pointer.
    case cover
}

/// Edges of the card that a drag moves.
public struct CardResizeEdges: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let left = CardResizeEdges(rawValue: 1 << 0)
    public static let right = CardResizeEdges(rawValue: 1 << 1)
    /// Toward the top of the screen.
    public static let top = CardResizeEdges(rawValue: 1 << 2)
    public static let bottom = CardResizeEdges(rawValue: 1 << 3)
}

/// Sizes of the card. "Panel" sizes include the transparent margin the
/// panel keeps around the card for its shadow; "content" is the card drawn.
public enum CardGeometry {
    /// Transparent room on each side of the card inside its panel.
    public static let margin: CGFloat = 6
    public static let defaultPanelSize = CGSize(width: 376, height: 136)
    public static let minimumPanelSize = CGSize(width: 232, height: 64)
    public static let maximumPanelSize = CGSize(width: 760, height: 920)

    /// Content heights where one form gives way to the next.
    public static let compactFromHeight: CGFloat = 100
    public static let stackedFromHeight: CGFloat = 150
    public static let coverFromHeight: CGFloat = 220

    /// Room around the content of a cover card, and between its parts.
    public static let coverPadding: CGFloat = 10
    public static let coverSpacing: CGFloat = 8
    /// Song name plus the lines, under the cover.
    public static let coverTextHeight: CGFloat = 92
    /// The queue joins a cover card once this much height is left over.
    public static let inlineQueueMinimumHeight: CGFloat = 108
    /// A banner lower than this is not worth sharing the height for.
    public static let minimumBannerHeight: CGFloat = 96

    public static func contentSize(forPanel size: CGSize) -> CGSize {
        CGSize(width: max(0, size.width - margin * 2), height: max(0, size.height - margin * 2))
    }

    public static func clampedPanelSize(_ size: CGSize) -> CGSize {
        CGSize(
            width: min(max(size.width.rounded(), minimumPanelSize.width), maximumPanelSize.width),
            height: min(max(size.height.rounded(), minimumPanelSize.height), maximumPanelSize.height)
        )
    }

    public static func form(forContent size: CGSize) -> CardForm {
        if size.height < compactFromHeight { return .strip }
        if size.height < stackedFromHeight { return .compact }
        if size.height < coverFromHeight { return .stacked }
        return .cover
    }

    /// Heights of the parts of a cover card of the given content size.
    public struct CoverLayout: Equatable, Sendable {
        /// The banner the cover sits in. Never taller than it is wide.
        public var bannerHeight: CGFloat
        /// Height for the queue under the lines, or 0 when it does not fit.
        public var queueHeight: CGFloat

        public var showsQueue: Bool { queueHeight > 0 }
    }

    /// - Parameter queueRequested: the queue was switched on. It then
    ///   shares the height with the banner instead of waiting for height
    ///   to be left over, when the card is tall enough for both.
    public static func coverLayout(forContent size: CGSize, queueRequested: Bool = false) -> CoverLayout {
        let inner = CGSize(width: size.width - coverPadding * 2, height: size.height - coverPadding * 2)
        let withoutText = inner.height - coverTextHeight - coverSpacing
        // A square banner at most; what is left under the lines goes to
        // the queue once there is enough of it for a few rows.
        let tallest = max(0, min(inner.width, withoutText))
        let leftOver = withoutText - tallest - coverSpacing
        if leftOver >= inlineQueueMinimumHeight {
            return CoverLayout(bannerHeight: tallest.rounded(.down), queueHeight: leftOver.rounded(.down))
        }
        if queueRequested {
            // Half each, as long as both keep a useful height.
            let shared = withoutText - coverSpacing
            let queue = max(inlineQueueMinimumHeight, (shared / 2).rounded(.down))
            let banner = shared - queue
            if banner >= minimumBannerHeight {
                return CoverLayout(bannerHeight: banner.rounded(.down), queueHeight: queue)
            }
        }
        return CoverLayout(bannerHeight: tallest.rounded(.down), queueHeight: 0)
    }

    /// Whether a card of this panel size shows the queue inside itself, so
    /// the list that otherwise opens beside the card is not needed.
    public static func showsInlineQueue(forPanel size: CGSize, queueRequested: Bool = false) -> Bool {
        let content = contentSize(forPanel: size)
        return form(forContent: content) == .cover
            && coverLayout(forContent: content, queueRequested: queueRequested).showsQueue
    }

    /// `frame` (a panel frame, y up) after its `edges` were dragged by
    /// `delta`. The opposite edges stay where they are; the size stays
    /// within the limits and the frame inside `bounds`.
    public static func resized(
        _ frame: CGRect,
        edges: CardResizeEdges,
        by delta: CGSize,
        in bounds: CGRect? = nil
    ) -> CGRect {
        var minX = frame.minX, maxX = frame.maxX, minY = frame.minY, maxY = frame.maxY
        let smallest = minimumPanelSize, largest = maximumPanelSize
        if edges.contains(.right) {
            maxX = min(max(frame.maxX + delta.width, minX + smallest.width), minX + largest.width)
            if let bounds { maxX = max(min(maxX, bounds.maxX), minX + smallest.width) }
        } else if edges.contains(.left) {
            minX = max(min(frame.minX + delta.width, maxX - smallest.width), maxX - largest.width)
            if let bounds { minX = min(max(minX, bounds.minX), maxX - smallest.width) }
        }
        if edges.contains(.top) {
            maxY = min(max(frame.maxY + delta.height, minY + smallest.height), minY + largest.height)
            if let bounds { maxY = max(min(maxY, bounds.maxY), minY + smallest.height) }
        } else if edges.contains(.bottom) {
            minY = max(min(frame.minY + delta.height, maxY - smallest.height), maxY - largest.height)
            if let bounds { minY = min(max(minY, bounds.minY), maxY - smallest.height) }
        }
        return CGRect(x: minX.rounded(), y: minY.rounded(), width: (maxX - minX).rounded(), height: (maxY - minY).rounded())
    }
}
