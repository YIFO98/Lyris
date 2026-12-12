#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// One window that is on screen now, as the window server lists it: in
/// global display coordinates (origin at the top-left of the main display,
/// y grows downward), not AppKit's. The server lists windows front to
/// back, and `FullScreenCover` reads an array of these in that order.
public struct ScreenWindow: Equatable, Sendable {
    public var bounds: CGRect
    /// The window level; 0 for ordinary windows.
    public var layer: Int
    public var alpha: Double
    /// Belongs to an app with a Dock icon, other than Lyris. Overlays of
    /// menu bar tools, the Dock and the wallpaper are not.
    public var isRegularApp: Bool

    public init(bounds: CGRect, layer: Int, alpha: Double = 1, isRegularApp: Bool) {
        self.bounds = bounds
        self.layer = layer
        self.alpha = alpha
        self.isRegularApp = isRegularApp
    }
}

/// A display in the same coordinates as `ScreenWindow`.
public struct ScreenArea: Equatable, Sendable {
    public var id: UInt32
    public var bounds: CGRect
    /// Height of the strip beside the camera housing; 0 without one.
    public var topInset: CGFloat

    public init(id: UInt32, bounds: CGRect, topInset: CGFloat = 0) {
        self.id = id
        self.bounds = bounds
        self.topInset = topInset
    }
}

/// Tells which displays a full-screen app has taken over, from the list of
/// windows on screen. Used when "在全屏应用上方也显示" is off: a panel that
/// joins every Space is drawn over full-screen apps too, so Lyris takes it
/// down itself on those displays and nowhere else.
public enum FullScreenCover {
    /// The menu bar's window level (`kCGMainMenuWindowLevel`).
    public static let menuBarLayer = 24
    /// Windows from here up are status items and overlays above them
    /// (`kCGStatusWindowLevel`): a screen-sharing frame, a screenshot
    /// tool's veil. They cover a display without being a full-screen app.
    public static let overlayLayer = 25
    /// Points a window may fall short of the display's edges.
    public static let tolerance: CGFloat = 4

    /// Displays that show their menu bar now.
    ///
    /// Remember these across calls and pass them to `coveredDisplays` as
    /// `menuBarSeen`: only a display whose menu bar has been seen can be
    /// said to have lost it.
    public static func menuBars(on displays: [ScreenArea], windows: [ScreenWindow]) -> Set<UInt32> {
        var shown: Set<UInt32> = []
        for display in displays where windows.contains(where: { isMenuBar($0, on: display) }) {
            shown.insert(display.id)
        }
        return shown
    }

    /// Displays covered by a full-screen app.
    ///
    /// A window of an ordinary app covers the whole display, the menu bar's
    /// strip included: that is a full-screen Space, or a player or a game
    /// that fills the screen itself.
    ///
    /// On a display with a camera housing a full-screen window stops below
    /// the housing, exactly where a zoomed window ends when the Dock is out
    /// of the way. The difference is the menu bar: over a zoomed window it
    /// is in front; in full screen it is gone, or still listed but behind
    /// the window. So there the window must reach from below the housing
    /// to the bottom, and no menu bar may be in front of it, on a display
    /// whose menu bar has been seen before.
    ///
    /// `windows` are in the window server's order, front to back.
    public static func coveredDisplays(
        _ displays: [ScreenArea],
        windows: [ScreenWindow],
        menuBarSeen: Set<UInt32>
    ) -> Set<UInt32> {
        func isCandidate(_ window: ScreenWindow) -> Bool {
            window.isRegularApp && window.alpha > 0.05 && (0..<overlayLayer).contains(window.layer)
        }
        guard windows.contains(where: isCandidate) else { return [] }
        var covered: Set<UInt32> = []
        for display in displays where display.bounds.width > 0 && display.bounds.height > 0 {
            let whole = display.bounds.insetBy(dx: tolerance, dy: tolerance)
            if windows.contains(where: { isCandidate($0) && $0.bounds.contains(whole) }) {
                covered.insert(display.id)
                continue
            }
            guard display.topInset > 0, menuBarSeen.contains(display.id) else { continue }
            var below = display.bounds
            below.origin.y += display.topInset
            below.size.height -= display.topInset
            let inner = below.insetBy(dx: tolerance, dy: tolerance)
            guard inner.height > 0,
                  let front = windows.firstIndex(where: { isCandidate($0) && $0.bounds.contains(inner) })
            else { continue }
            if !windows[..<front].contains(where: { isMenuBar($0, on: display) }) {
                covered.insert(display.id)
            }
        }
        return covered
    }

    /// The menu bar's own window on this display: at the menu bar's level,
    /// along the top edge, most of the display wide and only a strip high.
    static func isMenuBar(_ window: ScreenWindow, on display: ScreenArea) -> Bool {
        guard window.layer == menuBarLayer, window.alpha > 0.05 else { return false }
        let bounds = window.bounds
        return abs(bounds.minY - display.bounds.minY) <= tolerance
            && bounds.minX >= display.bounds.minX - tolerance
            && bounds.maxX <= display.bounds.maxX + tolerance
            && bounds.width >= display.bounds.width * 0.5
            && bounds.height > 0
            && bounds.height <= max(display.topInset, 24) + 40
    }
}
