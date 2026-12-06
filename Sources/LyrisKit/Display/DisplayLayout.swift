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

/// Which display Lyris should use. Stored in preferences.
public enum DisplayPreference: Equatable, Hashable, Sendable, Codable {
    /// Notched display, else the built-in display, else the menu-bar display.
    case automatic
    case specific(id: UInt32, name: String)
}

/// How lyrics are shown on screen.
public enum PresentationStyle: String, Equatable, Sendable, Codable, CaseIterable {
    /// Island on a notched display, floating lyrics elsewhere.
    case automatic
    case island
    case floating
    case hidden
}

public enum ResolvedPresentation: Equatable, Sendable {
    case island
    case floating
    case hidden
}

public enum DisplayResolver {
    public static func display(
        for preference: DisplayPreference,
        among displays: [DisplayDescriptor]
    ) -> DisplayDescriptor? {
        if case .specific(let id, let name) = preference {
            if let match = displays.first(where: { $0.id == id }) { return match }
            // Display IDs can change after a reconnect; the name is stable.
            if let match = displays.first(where: { $0.name == name }) { return match }
        }
        return displays.first(where: { $0.notch != nil })
            ?? displays.first(where: \.isBuiltIn)
            ?? displays.first(where: \.hasMenuBar)
            ?? displays.first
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

    public static func presentation(
        for style: PresentationStyle,
        on display: DisplayDescriptor?
    ) -> ResolvedPresentation {
        guard let display else { return .hidden }
        switch style {
        case .automatic: return display.notch != nil ? .island : .floating
        case .island: return .island
        case .floating: return .floating
        case .hidden: return .hidden
        }
    }
}

/// Geometry of the island at the top of a display.
///
/// The island panel is sized once for the expanded state and never resized
/// while it morphs; the SwiftUI content animates inside it. Hover and click
/// handling use `islandRect`, the area actually drawn.
public enum IslandLayout {
    /// Width added on each side of the camera housing in the compact state.
    /// Kept narrow: the wings cover menu-bar space next to the notch.
    public static let wingWidth: CGFloat = 44
    /// Height of the lyric line shown under the camera housing.
    public static let lyricShelfHeight: CGFloat = 26
    /// Compact island on a display without a camera housing.
    public static let externalCompactSize = CGSize(width: 360, height: 34)
    /// Gap between the menu bar and an island on a display without a notch.
    public static let externalTopGap: CGFloat = 6
    public static let expandedWidth: CGFloat = 540
    /// Height of the expanded content below the camera housing.
    public static let expandedBodyHeight: CGFloat = 164
    /// Transparent room around the expanded island for its shadow.
    public static let shadowMargin: CGFloat = 28

    public static func compactSize(on display: DisplayDescriptor) -> CGSize {
        guard let notch = display.notch else { return externalCompactSize }
        return CGSize(
            width: notch.width + wingWidth * 2,
            height: notch.height + lyricShelfHeight
        )
    }

    public static func expandedSize(on display: DisplayDescriptor) -> CGSize {
        let notch = display.notch ?? .zero
        return CGSize(
            width: max(expandedWidth, notch.width + wingWidth * 2 + 40),
            height: notch.height + expandedBodyHeight
        )
    }

    /// Top edge the island hangs from.
    public static func topEdge(on display: DisplayDescriptor) -> CGFloat {
        display.notch != nil
            ? display.frame.maxY
            : display.visibleFrame.maxY - externalTopGap
    }

    public static func panelFrame(on display: DisplayDescriptor) -> CGRect {
        let expanded = expandedSize(on: display)
        let width = expanded.width + shadowMargin * 2
        let height = expanded.height + shadowMargin
        return CGRect(
            x: (display.frame.midX - width / 2).rounded(),
            y: (topEdge(on: display) - height).rounded(),
            width: width.rounded(),
            height: height.rounded()
        )
    }

    /// Screen area covered by the island in the given state.
    public static func islandRect(on display: DisplayDescriptor, expanded: Bool) -> CGRect {
        let size = expanded ? expandedSize(on: display) : compactSize(on: display)
        return CGRect(
            x: display.frame.midX - size.width / 2,
            y: topEdge(on: display) - size.height,
            width: size.width,
            height: size.height
        )
    }
}

/// Where the user left the floating lyrics, per display.
public struct FloatingPlacement: Equatable, Sendable, Codable {
    public var displayID: UInt32
    public var displayName: String
    /// Panel center relative to the display's visible frame, 0...1, so the
    /// position survives resolution and Dock changes.
    public var relativeCenterX: Double
    public var relativeCenterY: Double
    public var width: Double

    public init(
        displayID: UInt32,
        displayName: String,
        relativeCenterX: Double,
        relativeCenterY: Double,
        width: Double
    ) {
        self.displayID = displayID
        self.displayName = displayName
        self.relativeCenterX = relativeCenterX
        self.relativeCenterY = relativeCenterY
        self.width = width
    }
}

public enum FloatingLayout {
    public static let height: CGFloat = 108
    public static let defaultWidth: CGFloat = 660
    public static let minimumWidth: CGFloat = 400
    public static let maximumWidth: CGFloat = 1_400
    /// Default spot: centered, a little above the Dock.
    public static let defaultRelativeCenterY: Double = 0.14
    static let edgeMargin: CGFloat = 8

    /// Frame for the floating lyrics. Uses the saved placement when its
    /// display is still connected, otherwise the default spot on `fallback`.
    public static func frame(
        for placement: FloatingPlacement?,
        displays: [DisplayDescriptor],
        fallback: DisplayDescriptor,
        preferredWidth: CGFloat? = nil
    ) -> CGRect {
        var display = fallback
        var width = preferredWidth ?? defaultWidth
        var relativeX = 0.5
        var relativeY = defaultRelativeCenterY
        if let placement,
           let saved = displays.first(where: { $0.id == placement.displayID })
                ?? displays.first(where: { $0.name == placement.displayName }) {
            display = saved
            width = preferredWidth ?? CGFloat(placement.width)
            relativeX = placement.relativeCenterX
            relativeY = placement.relativeCenterY
        }
        let visible = display.visibleFrame
        let clampedWidth = min(
            max(width, minimumWidth),
            min(maximumWidth, visible.width - edgeMargin * 2)
        )
        let centerX = visible.minX + CGFloat(min(max(relativeX, 0), 1)) * visible.width
        let centerY = visible.minY + CGFloat(min(max(relativeY, 0), 1)) * visible.height
        var rect = CGRect(
            x: centerX - clampedWidth / 2,
            y: centerY - height / 2,
            width: clampedWidth,
            height: height
        )
        rect.origin.x = min(max(rect.minX, visible.minX + edgeMargin), visible.maxX - edgeMargin - rect.width)
        rect.origin.y = min(max(rect.minY, visible.minY + edgeMargin), visible.maxY - edgeMargin - rect.height)
        return rect.integral
    }

    /// Placement that reproduces `frame` on `display`.
    public static func placement(for frame: CGRect, on display: DisplayDescriptor) -> FloatingPlacement {
        let visible = display.visibleFrame
        let relativeX = visible.width > 0 ? Double((frame.midX - visible.minX) / visible.width) : 0.5
        let relativeY = visible.height > 0 ? Double((frame.midY - visible.minY) / visible.height) : defaultRelativeCenterY
        return FloatingPlacement(
            displayID: display.id,
            displayName: display.name,
            relativeCenterX: min(max(relativeX, 0), 1),
            relativeCenterY: min(max(relativeY, 0), 1),
            width: Double(frame.width)
        )
    }
}
