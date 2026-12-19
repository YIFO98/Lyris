#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Decides when the top-edge Dynamic Island should smoothly step aside and turn
/// click-through so the user can view or click menu bar status icons that sit
/// beside or behind it, without getting in the way of opening the island from
/// below.
///
/// Pure value-type state machine kept in `LyrisKit` (Foundation only) so every
/// pointer trajectory can be unit-tested deterministically on Linux and macOS.
public struct IslandMenuBarDodge: Equatable, Sendable {
    public struct Decision: Equatable, Sendable {
        /// Whether the island should step aside (slid up and click-through).
        public var shouldDodge: Bool
        /// Whether an already-expanded island should collapse immediately
        /// (true when the user explicitly holds ⌥ to reach covered icons).
        public var shouldCollapse: Bool

        public init(shouldDodge: Bool, shouldCollapse: Bool = false) {
            self.shouldDodge = shouldDodge
            self.shouldCollapse = shouldCollapse
        }
    }

    /// Horizontal halo beside the collapsed island inside the menu bar band:
    /// approaching from neighboring menu bar icons triggers dodge before the
    /// cursor hits a status icon clipped by the island's side edge.
    public static let approachMargin: CGFloat = 24
    /// Horizontal slack kept while already dodging so sweeping slightly past
    /// the island's previous edges does not make it bounce back and forth.
    public static let keepHorizontalMargin: CGFloat = 44
    /// Small vertical slack below the menu bar band while browsing icons
    /// without an open dropdown menu.
    public static let keepVerticalSlack: CGFloat = 14
    /// Vertical padding below the island for the explicit ⌥-dodge zone.
    public static let optionVerticalMargin: CGFloat = 12
    /// Area below a clicked menu bar icon where its dropdown or popover opens.
    public static let popoverHorizontalMargin: CGFloat = 160
    public static let popoverMaxHeight: CGFloat = 380

    /// The island is currently stepped aside.
    public private(set) var isDodging = false
    /// Pointer was recently in the menu bar band horizontally outside the
    /// island, distinguishing menu-bar scanning from moving up from below.
    public private(set) var armedFromMenuBar = false
    /// Horizontal position of a click performed in the menu bar while dodged,
    /// used to keep the island clear while interacting with an opened menu.
    public private(set) var menuClickX: CGFloat?
    /// Snapshot of the collapsed island bounds when dodge began, so lyric width
    /// changes mid-dodge never shrink the keep-zone out from under the cursor.
    private var dodgedRect: CGRect?

    public init() {}

    /// Height of the top menu-bar strip on `display` (at least the island's
    /// top notch/header height, and at least the system menu bar thickness).
    public static func topBarHeight(on display: DisplayDescriptor) -> CGFloat {
        let menuBar = max(0, display.frame.maxY - display.visibleFrame.maxY)
        let notch = IslandLayout.notchSize(on: display).height
        return max(menuBar, notch)
    }

    public mutating func reset() {
        isDodging = false
        armedFromMenuBar = false
        menuClickX = nil
        dodgedRect = nil
    }

    /// Evaluates one pointer update (move, modifier change, or click).
    ///
    /// - Parameters:
    ///   - location: Pointer position in AppKit global coordinates (y grows up).
    ///   - display: The display this island sits on.
    ///   - compactRect: Current collapsed bounds of the island on `display`.
    ///   - currentRect: Current rendered bounds (expanded when `expanded` is true,
    ///     otherwise `compactRect`).
    ///   - expanded: Whether the island is currently expanded.
    ///   - autoDodgeEnabled: Whether the user's "auto-dodge for menu bar" toggle is on.
    ///     Explicit `⌥` dodge remains available even when auto-dodge is off.
    ///   - optionHeld: Whether the Option (`⌥`) modifier key is currently held.
    ///   - buttonDown: Whether a mouse button is currently pressed.
    ///   - didClickDown: True on the mouse-down event itself.
    ///   - didClickUp: True on the mouse-up event itself.
    public mutating func update(
        location: CGPoint,
        on display: DisplayDescriptor,
        compactRect: CGRect,
        currentRect: CGRect? = nil,
        expanded: Bool,
        autoDodgeEnabled: Bool,
        optionHeld: Bool,
        buttonDown: Bool,
        didClickDown: Bool = false,
        didClickUp: Bool = false
    ) -> Decision {
        // Leaving this display entirely always clears dodge state for this screen.
        guard display.frame.contains(location) else {
            reset()
            return Decision(shouldDodge: false)
        }

        let topBarHeight = Self.topBarHeight(on: display)
        let menuBarBottom = display.frame.maxY - topBarHeight
        let inMenuBarBand = location.y >= menuBarBottom && location.y <= display.frame.maxY

        let activeCompact = dodgedRect ?? compactRect
        let renderedRect = currentRect ?? compactRect

        let inCompactHorizontally = location.x >= compactRect.minX && location.x <= compactRect.maxX
        let inApproachHorizontally = location.x >= compactRect.minX - Self.approachMargin
            && location.x <= compactRect.maxX + Self.approachMargin
        let inSideApproachHalo = inMenuBarBand && !inCompactHorizontally && inApproachHorizontally
        let inOptionZone = renderedRect
            .insetBy(dx: -Self.approachMargin, dy: -Self.optionVerticalMargin)
            .contains(location)

        if !isDodging {
            // Explicit ⌥ override works at all times (even when expanded or when
            // automatic menu-bar dodge is turned off).
            if optionHeld && inOptionZone {
                isDodging = true
                dodgedRect = compactRect
                menuClickX = nil
                return Decision(shouldDodge: true, shouldCollapse: expanded)
            }

            if autoDodgeEnabled && !expanded {
                if inMenuBarBand && !inCompactHorizontally {
                    armedFromMenuBar = true
                } else if !inMenuBarBand {
                    armedFromMenuBar = false
                }

                if !buttonDown {
                    let triggeredBySideSweep = armedFromMenuBar && inMenuBarBand && inApproachHorizontally
                    if triggeredBySideSweep || inSideApproachHalo {
                        isDodging = true
                        dodgedRect = compactRect
                        menuClickX = nil
                        return Decision(shouldDodge: true)
                    }
                }
            } else {
                armedFromMenuBar = false
            }

            return Decision(shouldDodge: false)
        }

        // Currently dodging: track menu bar clicks so an opened dropdown stays
        // unobstructed while the user moves downward to pick an item.
        if didClickDown && inMenuBarBand {
            menuClickX = location.x
        } else if (didClickDown || didClickUp) && !inMenuBarBand {
            menuClickX = nil
        }

        let keepOption = optionHeld && inOptionZone
        let keepMenuBarZone = location.y >= menuBarBottom - Self.keepVerticalSlack
            && location.y <= display.frame.maxY
            && location.x >= activeCompact.minX - Self.keepHorizontalMargin
            && location.x <= activeCompact.maxX + Self.keepHorizontalMargin
        let keepPopoverZone: Bool
        if let clickX = menuClickX {
            keepPopoverZone = location.y >= display.frame.maxY - Self.popoverMaxHeight
                && location.y <= display.frame.maxY
                && abs(location.x - clickX) <= Self.popoverHorizontalMargin
        } else {
            keepPopoverZone = false
        }

        if keepOption || keepMenuBarZone || keepPopoverZone {
            if autoDodgeEnabled && inMenuBarBand && !inCompactHorizontally {
                armedFromMenuBar = true
            }
            return Decision(shouldDodge: true)
        }

        isDodging = false
        dodgedRect = nil
        menuClickX = nil
        armedFromMenuBar = autoDodgeEnabled && inMenuBarBand && !inCompactHorizontally
        return Decision(shouldDodge: false)
    }
}
