#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// A connected display, described in AppKit global coordinates (origin at
/// the bottom-left of the menu-bar display, y grows upward).
public struct DisplayDescriptor: Equatable, Sendable {
    public var id: UInt32
    public var name: String
    public var frame: CGRect
    /// Frame without the menu bar and Dock.
    public var visibleFrame: CGRect
    /// Size of the camera housing, when the display has one.
    public var notch: CGSize?
    public var isBuiltIn: Bool
    /// The display that holds the menu bar (first in `NSScreen.screens`).
    public var hasMenuBar: Bool

    public init(
        id: UInt32,
        name: String,
        frame: CGRect,
        visibleFrame: CGRect,
        notch: CGSize?,
        isBuiltIn: Bool,
        hasMenuBar: Bool
    ) {
        self.id = id
        self.name = name
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.notch = notch
        self.isBuiltIn = isBuiltIn
        self.hasMenuBar = hasMenuBar
    }
}

/// What Lyris shows on one display.
public enum OverlayStyle: String, Equatable, Hashable, Sendable, Codable, CaseIterable {
    /// Grows out of the camera housing; on a display without one it hangs
    /// from the top edge the same way.
    case island
    /// A small now-playing card in a corner.
    case card
    /// A large lyric bar with adjustable glass.
    case desktopLyrics
    case hidden

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if raw == "wallpaper" {
            self = .card
        } else if let value = Self(rawValue: raw) {
            self = value
        } else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unknown OverlayStyle: \(raw)")
            )
        }
    }
}

/// A style the user picked for one display.
public struct DisplayStyleRule: Equatable, Sendable, Codable {
    public var displayID: UInt32
    public var displayName: String
    public var style: OverlayStyle

    public init(displayID: UInt32, displayName: String, style: OverlayStyle) {
        self.displayID = displayID
        self.displayName = displayName
        self.style = style
    }
}

/// Finds the entry saved for a display. Display IDs can change after a
/// reconnect, so an entry whose ID is no longer connected is matched by
/// name instead. Two identical monitors keep their own entries as long as
/// their IDs are stable.
public enum DisplayMatcher {
    public static func index<Entry>(
        for display: DisplayDescriptor,
        among displays: [DisplayDescriptor],
        in entries: [Entry],
        id: (Entry) -> UInt32,
        name: (Entry) -> String
    ) -> Int? {
        if let exact = entries.firstIndex(where: { id($0) == display.id }) {
            return exact
        }
        let connected = Set(displays.map(\.id))
        return entries.firstIndex { entry in
            !connected.contains(id(entry)) && name(entry) == display.name
        }
    }
}

public enum DisplayStyleResolver {
    public static func style(
        for display: DisplayDescriptor,
        among displays: [DisplayDescriptor],
        rules: [DisplayStyleRule],
        defaultStyle: OverlayStyle
    ) -> OverlayStyle {
        rule(for: display, among: displays, rules: rules)?.style ?? defaultStyle
    }

    public static func rule(
        for display: DisplayDescriptor,
        among displays: [DisplayDescriptor],
        rules: [DisplayStyleRule]
    ) -> DisplayStyleRule? {
        DisplayMatcher.index(for: display, among: displays, in: rules, id: \.displayID, name: \.displayName)
            .map { rules[$0] }
    }

    /// `rules` with `display` set to `style`. `nil` makes the display follow
    /// the default again.
    public static func setting(
        _ style: OverlayStyle?,
        for display: DisplayDescriptor,
        among displays: [DisplayDescriptor],
        in rules: [DisplayStyleRule]
    ) -> [DisplayStyleRule] {
        var rules = rules
        if let index = DisplayMatcher.index(for: display, among: displays, in: rules, id: \.displayID, name: \.displayName) {
            rules.remove(at: index)
        }
        if let style {
            rules.append(DisplayStyleRule(displayID: display.id, displayName: display.name, style: style))
        }
        return rules
    }

    /// Switching style from the island, card or desktop lyrics on
    /// `display`. Everywhere: every connected display shows the new style,
    /// except the ones the user hid, which stay hidden. Otherwise only
    /// `display` changes. The default style, used by displays without a
    /// rule such as a newly connected one, stays as set in settings.
    public static func switching(
        to style: OverlayStyle,
        from display: DisplayDescriptor,
        among displays: [DisplayDescriptor],
        rules: [DisplayStyleRule],
        defaultStyle: OverlayStyle,
        everywhere: Bool
    ) -> (defaultStyle: OverlayStyle, rules: [DisplayStyleRule]) {
        guard everywhere else {
            return (defaultStyle, setting(style, for: display, among: displays, in: rules))
        }
        let targets = displays.filter { other in
            other.id == display.id
                || self.style(for: other, among: displays, rules: rules, defaultStyle: defaultStyle) != .hidden
        }
        return (defaultStyle, applying(style, to: targets, among: displays, rules: rules, defaultStyle: defaultStyle))
    }

    /// The same style on every connected display, hidden ones included.
    /// Unplugged displays keep their own style and the default stays.
    public static func showing(
        _ style: OverlayStyle,
        on displays: [DisplayDescriptor],
        rules: [DisplayStyleRule],
        defaultStyle: OverlayStyle
    ) -> (defaultStyle: OverlayStyle, rules: [DisplayStyleRule]) {
        (defaultStyle, applying(style, to: displays, among: displays, rules: rules, defaultStyle: defaultStyle))
    }

    /// Sets `style` on each target; a style equal to the default is stored
    /// as no rule.
    private static func applying(
        _ style: OverlayStyle,
        to targets: [DisplayDescriptor],
        among displays: [DisplayDescriptor],
        rules: [DisplayStyleRule],
        defaultStyle: OverlayStyle
    ) -> [DisplayStyleRule] {
        var rules = rules
        for target in targets {
            rules = setting(style == defaultStyle ? nil : style, for: target, among: displays, in: rules)
        }
        return rules
    }

    /// The display that shows most of `rect`.
    public static func display(
        containing rect: CGRect,
        among displays: [DisplayDescriptor]
    ) -> DisplayDescriptor? {
        var best: (display: DisplayDescriptor, area: CGFloat)?
        for display in displays {
            let overlap = display.frame.intersection(rect)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if best == nil || area > best!.area {
                best = (display, area)
            }
        }
        return best?.display
    }
}

/// Island size. The compact island shows two lines (lyric and translation)
/// under the camera housing; `large` uses bigger type and a wider body.
public struct IslandMetrics: Equatable, Sendable {
    /// Width added on each side of the camera housing.
    public var wingWidth: CGFloat
    /// Height of the two-line lyric area under the camera housing.
    public var shelfHeight: CGFloat
    public var primaryFontSize: CGFloat
    public var secondaryFontSize: CGFloat

    public init(wingWidth: CGFloat, shelfHeight: CGFloat, primaryFontSize: CGFloat, secondaryFontSize: CGFloat) {
        self.wingWidth = wingWidth
        self.shelfHeight = shelfHeight
        self.primaryFontSize = primaryFontSize
        self.secondaryFontSize = secondaryFontSize
    }

    public static let standard = IslandMetrics(wingWidth: 72, shelfHeight: 46, primaryFontSize: 14, secondaryFontSize: 11.5)
    public static let large = IslandMetrics(wingWidth: 110, shelfHeight: 56, primaryFontSize: 17, secondaryFontSize: 13.5)
}

/// Where the favorite heart appears on the collapsed Dynamic Island.
public enum IslandCompactHeartStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    /// To the left of the equalizer bars in the right wing (`♥ ||||`).
    case besideBars
    /// Small badge at the bottom-right corner of the cover artwork when liked.
    case coverBadge
    /// Replaces the middle dot in `Title · Artist` on displays without a camera housing;
    /// falls back to `.besideBars` on notched MacBook displays.
    case titleDot
    /// No favorite heart while collapsed.
    case off

    public var id: Self { self }

    /// Effective style for a display: `.titleDot` falls back to `.besideBars`
    /// when a camera housing occupies the middle of the top bar.
    public func resolved(namesSongInTopBar: Bool) -> IslandCompactHeartStyle {
        if self == .titleDot && !namesSongInTopBar {
            return .besideBars
        }
        return self
    }
}

/// Geometry of the island at the top of a display.
///
/// The island panel is sized once for the expanded state and never resized
/// while it morphs; the SwiftUI content animates inside it. Hover and click
/// handling use `islandRect`, the area actually drawn.
public enum IslandLayout {
    /// Width of the black top bar on a display without a camera housing.
    public static let virtualNotchWidth: CGFloat = 180
    /// Menu bar height used when a display shows no menu bar.
    public static let fallbackMenuBarHeight: CGFloat = 24
    public static let expandedWidth: CGFloat = 560
    /// Height of the expanded content below the camera housing.
    public static let expandedBodyHeight: CGFloat = 168
    /// Extra height added inside the expanded island when its queue dropdown is open.
    public static let queueHeight: CGFloat = 176
    /// The island is flat against the top edge of the screen on every
    /// display, with straight sides; only its bottom corners are rounded.
    public static let expandedCornerRadius: CGFloat = 28
    public static let compactCornerRadius: CGFloat = 16
    /// The expanded island's shadow: blur radius and how far it drops.
    public static let shadowRadius: CGFloat = 14
    public static let shadowDrop: CGFloat = 6
    /// Transparent room the panel keeps beside the island for that shadow. A blur fades out over about three times its radius
    /// (measured on a real panel: radius 20 reached zero 60 points out);
    /// with less room the panel's edge cuts the shadow off in a straight,
    /// visible line.
    public static let shadowMargin: CGFloat = shadowRadius * 3 + 2
    /// The same below the island, where the shadow also drops.
    public static let shadowMarginBelow: CGFloat = shadowRadius * 3 + shadowDrop + 2
    /// How much wider than its full size the compact island may grow for a
    /// long line, short of the expanded width so expanding still reads as
    /// growing.
    public static let compactGapToExpanded: CGFloat = 40

    /// The camera housing, or a stand-in of menu-bar height on displays
    /// without one, so the island looks the same everywhere.
    public static func notchSize(on display: DisplayDescriptor) -> CGSize {
        if let notch = display.notch { return notch }
        let menuBar = display.frame.maxY - display.visibleFrame.maxY
        return CGSize(
            width: virtualNotchWidth,
            height: menuBar >= 18 ? menuBar : fallbackMenuBarHeight
        )
    }

    /// Narrowest wing: still room for the cover and the level bars.
    public static let minimumWingWidth: CGFloat = 36

    /// Spacing between the compact favorite heart and `EqualizerBars` in the
    /// right wing. Tightens when `wingWidth < 48` so heart + spacing + 16pt
    /// bars always fit cleanly inside `minimumWingWidth` (36pt).
    public static func compactBesideBarsSpacing(wingWidth: CGFloat, interactive: Bool = false) -> CGFloat {
        let visualGap: CGFloat = wingWidth < 48 ? 3 : 6
        return interactive ? max(0, visualGap - 3) : visualGap
    }

    /// - Parameter lyricWidth: width the current lines need, padding
    ///   included. The island then follows the lines: down to the camera
    ///   housing plus two narrow wings for a short one, up to a little
    ///   under the expanded width for a long one. nil keeps the full size,
    ///   which never moves.
    public static func compactSize(on display: DisplayDescriptor, metrics: IslandMetrics, lyricWidth: CGFloat? = nil) -> CGSize {
        let notch = notchSize(on: display)
        let full = fullCompactWidth(on: display, metrics: metrics)
        var width = full
        if let lyricWidth {
            let narrowest = notch.width + min(metrics.wingWidth, minimumWingWidth) * 2
            let widest = max(full, expandedSize(on: display, metrics: metrics).width - compactGapToExpanded)
            width = min(widest, max(narrowest, lyricWidth.rounded(.up)))
        }
        return CGSize(width: width, height: notch.height + metrics.shelfHeight)
    }

    private static func fullCompactWidth(on display: DisplayDescriptor, metrics: IslandMetrics) -> CGFloat {
        notchSize(on: display).width + metrics.wingWidth * 2
    }

    /// Room on each side of the camera housing in a compact island of
    /// `width`: what the cover and the level bars have to fit in.
    public static func wingWidth(on display: DisplayDescriptor, compactWidth width: CGFloat) -> CGFloat {
        max(0, (width - notchSize(on: display).width) / 2)
    }

    public static func expandedSize(on display: DisplayDescriptor, metrics: IslandMetrics, showsQueue: Bool = false) -> CGSize {
        let notch = notchSize(on: display)
        return CGSize(
            width: max(expandedWidth, fullCompactWidth(on: display, metrics: metrics) + compactGapToExpanded),
            height: notch.height + expandedBodyHeight + (showsQueue ? queueHeight : 0)
        )
    }

    /// Whether the middle of the island's top row is free for the song's
    /// name: only where no camera housing sits there.
    public static func namesSong(on display: DisplayDescriptor) -> Bool {
        display.notch == nil
    }

    /// Top edge the island hangs from.
    public static func topEdge(on display: DisplayDescriptor) -> CGFloat {
        display.frame.maxY
    }

    public static func panelFrame(on display: DisplayDescriptor, metrics: IslandMetrics) -> CGRect {
        let expanded = expandedSize(on: display, metrics: metrics, showsQueue: true)
        let compact = compactSize(on: display, metrics: metrics)
        let width = max(expanded.width, compact.width) + shadowMargin * 2
        let height = max(expanded.height, compact.height) + shadowMarginBelow
        return CGRect(
            x: (display.frame.midX - width / 2).rounded(),
            y: (topEdge(on: display) - height).rounded(),
            width: width.rounded(),
            height: height.rounded()
        )
    }

    /// Whether the island reacts to the pointer: takes clicks and counts as
    /// hovered. A pointer that arrives with the button already down is
    /// carrying something (a file, a tab, a window), so the island stays out
    /// of its way until the button is let go; a press that began on the
    /// island keeps it until the pointer leaves.
    public static func pointerIsOver(inside: Bool, buttonDown: Bool, wasOver: Bool) -> Bool {
        inside && (wasOver || !buttonDown)
    }

    /// Screen area covered by the island in the given state.
    public static func islandRect(
        on display: DisplayDescriptor,
        metrics: IslandMetrics,
        expanded: Bool,
        showsQueue: Bool = false,
        lyricWidth: CGFloat? = nil
    ) -> CGRect {
        let size = expanded
            ? expandedSize(on: display, metrics: metrics, showsQueue: showsQueue)
            : compactSize(on: display, metrics: metrics, lyricWidth: lyricWidth)
        return CGRect(
            x: display.frame.midX - size.width / 2,
            y: topEdge(on: display) - size.height,
            width: size.width,
            height: size.height
        )
    }
}

/// Where the user left a card or the desktop lyrics on one display.
public struct OverlayPlacement: Equatable, Sendable, Codable {
    public var style: OverlayStyle
    public var displayID: UInt32
    public var displayName: String
    /// Panel center relative to the display's visible frame, 0...1, so the
    /// position survives resolution and Dock changes.
    public var relativeCenterX: Double
    public var relativeCenterY: Double

    public init(style: OverlayStyle, displayID: UInt32, displayName: String, relativeCenterX: Double, relativeCenterY: Double) {
        self.style = style
        self.displayID = displayID
        self.displayName = displayName
        self.relativeCenterX = relativeCenterX
        self.relativeCenterY = relativeCenterY
    }
}

public enum FloatingLayout {
    /// Default spot for the desktop lyrics: centered, a little above the Dock.
    public static let desktopLyricsDefaultCenter = CGPoint(x: 0.5, y: 0.14)
    /// Default spot for the card: top-right corner, below the menu bar.
    public static let cardDefaultCenter = CGPoint(x: 1, y: 1)
    public static let edgeMargin: CGFloat = 12

    public static func defaultCenter(for style: OverlayStyle) -> CGPoint {
        style == .card ? cardDefaultCenter : desktopLyricsDefaultCenter
    }

    /// Frame of `size` on `display`, at the saved placement or the default
    /// spot, kept fully inside the visible frame.
    public static func frame(
        size: CGSize,
        placement: OverlayPlacement?,
        on display: DisplayDescriptor,
        defaultCenter: CGPoint
    ) -> CGRect {
        let visible = display.visibleFrame
        let width = min(size.width, visible.width - edgeMargin * 2)
        let height = min(size.height, visible.height - edgeMargin * 2)
        let relativeX = placement?.relativeCenterX ?? Double(defaultCenter.x)
        let relativeY = placement?.relativeCenterY ?? Double(defaultCenter.y)
        let centerX = visible.minX + CGFloat(clamp(relativeX)) * visible.width
        let centerY = visible.minY + CGFloat(clamp(relativeY)) * visible.height
        var rect = CGRect(x: centerX - width / 2, y: centerY - height / 2, width: width, height: height)
        rect.origin.x = min(max(rect.minX, visible.minX + edgeMargin), visible.maxX - edgeMargin - rect.width)
        rect.origin.y = min(max(rect.minY, visible.minY + edgeMargin), visible.maxY - edgeMargin - rect.height)
        return rect.integral
    }

    /// Placement that reproduces `frame` on `display`.
    public static func placement(for frame: CGRect, style: OverlayStyle, on display: DisplayDescriptor) -> OverlayPlacement {
        let visible = display.visibleFrame
        let relativeX = visible.width > 0 ? Double((frame.midX - visible.minX) / visible.width) : 0.5
        let relativeY = visible.height > 0 ? Double((frame.midY - visible.minY) / visible.height) : 0.5
        return OverlayPlacement(
            style: style,
            displayID: display.id,
            displayName: display.name,
            relativeCenterX: clamp(relativeX),
            relativeCenterY: clamp(relativeY)
        )
    }

    public static func placement(
        for style: OverlayStyle,
        on display: DisplayDescriptor,
        among displays: [DisplayDescriptor],
        in placements: [OverlayPlacement]
    ) -> OverlayPlacement? {
        let candidates = placements.filter { $0.style == style }
        return DisplayMatcher.index(for: display, among: displays, in: candidates, id: \.displayID, name: \.displayName)
            .map { candidates[$0] }
    }

    /// `placements` with the entry for the same style and display replaced.
    public static func storing(
        _ placement: OverlayPlacement,
        among displays: [DisplayDescriptor],
        in placements: [OverlayPlacement]
    ) -> [OverlayPlacement] {
        var others = placements.filter { $0.style != placement.style }
        var same = placements.filter { $0.style == placement.style }
        if let display = displays.first(where: { $0.id == placement.displayID }),
           let index = DisplayMatcher.index(for: display, among: displays, in: same, id: \.displayID, name: \.displayName) {
            same.remove(at: index)
        }
        // Every entry for this display goes, not only the first: a second
        // one left behind would be read back as the saved place.
        same.removeAll { $0.displayID == placement.displayID }
        same.append(placement)
        others.append(contentsOf: same)
        return others
    }

    private static func clamp(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }
}
