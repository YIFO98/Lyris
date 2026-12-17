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
    /// Owning process identifier; 0 when omitted in synthetic tests.
    public var ownerPID: Int32

    public init(
        bounds: CGRect,
        layer: Int,
        alpha: Double = 1,
        isRegularApp: Bool,
        ownerPID: Int32 = 0
    ) {
        self.bounds = bounds
        self.layer = layer
        self.alpha = alpha
        self.isRegularApp = isRegularApp
        self.ownerPID = ownerPID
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
    /// Finder's Desktop window level (`kCGDesktopIconWindowLevel`,
    /// `Int(CGWindowLevelForKey(.desktopIconWindow))`). Present on normal
    /// Desktop Spaces and absent on macOS native Full-Screen Spaces.
    public static let desktopIconLayer = -2_147_483_603
    /// The menu bar's window level (`kCGMainMenuWindowLevel`).
    public static let menuBarLayer = 24
    /// Windows from here up are status items and overlays above them
    /// (`kCGStatusWindowLevel`): a screen-sharing frame, a screenshot
    /// tool's veil. They cover a display without being a full-screen app.
    public static let overlayLayer = 25
    /// Points a window may fall short of the display's edges.
    public static let tolerance: CGFloat = 4
    /// Maximum height of the top strip (notch bar or revealed menu bar)
    /// above a native Full-Screen Space's app window(s).
    private static let fullScreenTopAllowance: CGFloat = 48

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

    /// Displays that show Finder's Desktop window (`desktopIconLayer`) now.
    ///
    /// Remember these across calls and pass them to `coveredDisplays` as
    /// `desktopSeen`: on every normal Desktop Space Finder's desktop window
    /// stays on screen, whereas entering a macOS native Full-Screen Space
    /// removes it from that display.
    public static func desktops(on displays: [ScreenArea], windows: [ScreenWindow]) -> Set<UInt32> {
        var shown: Set<UInt32> = []
        for display in displays where windows.contains(where: { isDesktop($0, on: display) }) {
            shown.insert(display.id)
        }
        return shown
    }

    /// Displays covered by a full-screen app.
    ///
    /// A display `D` is covered when any of the following holds:
    /// 1. One candidate regular-app window covers `whole` (`D.bounds` inset
    ///    by `tolerance`).
    /// 2. Frontmost same-PID (`ownerPID != 0`) candidate windows on `D`
    ///    together cover `whole` without gaps (for example Chrome's split
    ///    toolbar and content windows in full screen).
    /// 3. Finder's Desktop window (`desktopIconLayer`) has been seen on `D`
    ///    or is present on another display now, is absent from `D` (meaning
    ///    `D` is in a native Full-Screen Space), and the frontmost app's
    ///    window(s) on `D` span its full width from below the notch /
    ///    sliding menu bar strip (`max(D.topInset, 48)`) to the bottom edge,
    ///    even when Window Server keeps a `layer = 24` strip in front.
    /// 4. When no desktop-window tracking is provided (`desktopsNow == nil`
    ///    and `desktopSeen` is empty, as in synthetic tests without desktop
    ///    windows), the notched fallback applies when `D.topInset > 0`,
    ///    `menuBarSeen` contains `D.id`, and no `isMenuBar` sits in front.
    ///
    /// `windows` are in the window server's order, front to back.
    public static func coveredDisplays(
        _ displays: [ScreenArea],
        windows: [ScreenWindow],
        menuBarSeen: Set<UInt32>,
        desktopsNow: Set<UInt32>? = nil,
        desktopSeen: Set<UInt32> = []
    ) -> Set<UInt32> {
        func isCandidate(_ window: ScreenWindow) -> Bool {
            window.isRegularApp && window.alpha > 0.05 && (0..<overlayLayer).contains(window.layer)
        }
        guard windows.contains(where: isCandidate) else { return [] }

        let detectedDesktops = desktops(on: displays, windows: windows)
        let currentDesktops = desktopsNow ?? detectedDesktops
        let useLegacyNotchFallback = desktopsNow == nil && desktopSeen.isEmpty && detectedDesktops.isEmpty

        var covered: Set<UInt32> = []
        for display in displays where display.bounds.width > 0 && display.bounds.height > 0 {
            let whole = display.bounds.insetBy(dx: tolerance, dy: tolerance)
            let hasDesktop = currentDesktops.contains(display.id)
            let menuBarIndex = windows.firstIndex(where: { isMenuBar($0, on: display) })

            func isDisplayCandidate(_ window: ScreenWindow, at index: Int) -> Bool {
                guard isCandidate(window) else { return false }
                if hasDesktop && window.layer > 0 {
                    // A regular app's floating canvas (e.g. a full-screen transparent
                    // companion/HUD window at layer = 3) on a normal Desktop Space is
                    // not a full-screen app when the display's Menu Bar sits visibly
                    // in front of it, or when the same app keeps an ordinary layer = 0
                    // window behind it on the same display.
                    if let menuBarIndex, menuBarIndex < index {
                        return false
                    }
                    if window.ownerPID != 0,
                       hasOrdinaryWindowBehind(
                           for: window.ownerPID,
                           after: index,
                           on: display,
                           whole: whole,
                           windows: windows
                       ) {
                        return false
                    }
                }
                return true
            }

            if whole.width > 0, whole.height > 0,
               windows.enumerated().contains(where: { index, window in
                   isDisplayCandidate(window, at: index) && window.bounds.contains(whole)
               }) {
                covered.insert(display.id)
                continue
            }

            if whole.width > 0, whole.height > 0,
               frontmostAppCovers(whole, on: display, windows: windows, allowSingleZeroPID: false, isCandidate: isDisplayCandidate) {
                covered.insert(display.id)
                continue
            }

            let desktopKnown = desktopSeen.contains(display.id) || !currentDesktops.isEmpty
            if desktopKnown && !hasDesktop {
                let topStrip = max(display.topInset, fullScreenTopAllowance)
                let minX = display.bounds.minX + tolerance
                let maxX = display.bounds.maxX - tolerance
                let minY = display.bounds.minY + topStrip + tolerance
                let maxY = display.bounds.maxY - tolerance
                if maxX > minX, maxY > minY {
                    let spaceTarget = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                    if frontmostAppCovers(spaceTarget, on: display, windows: windows, allowSingleZeroPID: true, isCandidate: isDisplayCandidate) {
                        covered.insert(display.id)
                        continue
                    }
                }
            }

            if useLegacyNotchFallback, display.topInset > 0, menuBarSeen.contains(display.id) {
                var below = display.bounds
                below.origin.y += display.topInset
                below.size.height -= display.topInset
                let inner = below.insetBy(dx: tolerance, dy: tolerance)
                guard inner.width > 0, inner.height > 0 else { continue }
                let inFrontOfMenuBar = menuBarIndex.map { Array(windows[..<$0]) } ?? windows
                if frontmostAppCovers(inner, on: display, windows: inFrontOfMenuBar, allowSingleZeroPID: true, isCandidate: { window, _ in isCandidate(window) }) {
                    covered.insert(display.id)
                }
            }
        }
        return covered
    }

    /// True when `pid` also owns an ordinary (`layer == 0`), non-full-screen
    /// window behind `index` occupying a substantial portion of `display`.
    /// Distinguishes transparent companion/HUD overlays (such as ChatGPT's
    /// full-display `layer = 3` canvas) from real borderless full-screen apps
    /// even when the user enables "Automatically hide and show the menu bar".
    private static func hasOrdinaryWindowBehind(
        for pid: Int32,
        after index: Int,
        on display: ScreenArea,
        whole: CGRect,
        windows: [ScreenWindow]
    ) -> Bool {
        guard index + 1 < windows.count else { return false }
        for other in windows[(index + 1)...] {
            guard other.ownerPID == pid,
                  other.isRegularApp,
                  other.layer == 0,
                  other.alpha > 0.05,
                  !other.bounds.contains(whole)
            else { continue }
            let overlap = other.bounds.intersection(display.bounds)
            guard !overlap.isNull, !overlap.isEmpty else { continue }
            if overlap.width >= display.bounds.width * 0.25
                && overlap.height >= display.bounds.height * 0.25 {
                return true
            }
        }
        return false
    }

    /// Whether the frontmost regular app on `display` covers `target`
    /// without gaps, with no other regular app's window covering `display`
    /// in front of it.
    private static func frontmostAppCovers(
        _ target: CGRect,
        on display: ScreenArea,
        windows: [ScreenWindow],
        allowSingleZeroPID: Bool,
        isCandidate: (ScreenWindow, Int) -> Bool
    ) -> Bool {
        guard target.width > 0, target.height > 0 else { return false }
        var rectsByPID: [Int32: [CGRect]] = [:]
        var lockedPID: Int32?

        for (index, window) in windows.enumerated() where isCandidate(window, index) {
            let overlap = window.bounds.intersection(display.bounds)
            guard !overlap.isNull, !overlap.isEmpty else { continue }
            let blocksOtherApps =
                (overlap.width >= display.bounds.width * 0.25 && overlap.height >= display.bounds.height * 0.25)
                || (overlap.width >= display.bounds.width * 0.5 && overlap.height > tolerance * 2)

            if window.ownerPID == 0 {
                if allowSingleZeroPID, lockedPID == nil, window.bounds.contains(target) {
                    return true
                }
                if blocksOtherApps {
                    return false
                }
                continue
            }

            if let currentLocked = lockedPID, currentLocked != window.ownerPID {
                if blocksOtherApps {
                    return false
                }
                continue
            }

            var rects = rectsByPID[window.ownerPID, default: []]
            rects.append(window.bounds)
            rectsByPID[window.ownerPID] = rects
            if covers(rects, target: target) {
                return true
            }

            if blocksOtherApps && lockedPID == nil {
                lockedPID = window.ownerPID
            }
        }
        return false
    }

    /// Whether the 2D union of `rects` completely covers `target` without gaps.
    private static func covers(_ rects: [CGRect], target: CGRect) -> Bool {
        guard target.width > 0, target.height > 0, !rects.isEmpty else { return false }
        if rects.contains(where: { $0.contains(target) }) {
            return true
        }
        let clipped: [CGRect] = rects.compactMap { rect in
            let part = rect.intersection(target)
            return (!part.isNull && !part.isEmpty) ? part : nil
        }
        guard !clipped.isEmpty else { return false }

        let epsilon: CGFloat = 1e-4
        var yCuts: [CGFloat] = [target.minY, target.maxY]
        for rect in clipped {
            if rect.minY > target.minY + epsilon && rect.minY < target.maxY - epsilon {
                yCuts.append(rect.minY)
            }
            if rect.maxY > target.minY + epsilon && rect.maxY < target.maxY - epsilon {
                yCuts.append(rect.maxY)
            }
        }
        yCuts.sort()

        for index in 0..<(yCuts.count - 1) {
            let y0 = yCuts[index]
            let y1 = yCuts[index + 1]
            if y1 - y0 <= epsilon { continue }

            let spans = clipped
                .filter { $0.minY <= y0 + epsilon && $0.maxY >= y1 - epsilon }
                .sorted { $0.minX < $1.minX }
            guard let first = spans.first, first.minX <= target.minX + epsilon else {
                return false
            }
            var coveredMaxX = first.maxX
            for span in spans.dropFirst() {
                if span.minX <= coveredMaxX + epsilon {
                    coveredMaxX = max(coveredMaxX, span.maxX)
                } else {
                    break
                }
            }
            if coveredMaxX < target.maxX - epsilon {
                return false
            }
        }
        return true
    }

    /// Finder's Desktop window on this display (`kCGDesktopIconWindowLevel`).
    static func isDesktop(_ window: ScreenWindow, on display: ScreenArea) -> Bool {
        guard window.layer == desktopIconLayer,
              window.alpha > 0.05,
              display.bounds.width > 0,
              display.bounds.height > 0
        else { return false }
        let whole = display.bounds.insetBy(dx: tolerance, dy: tolerance)
        if whole.width > 0, whole.height > 0, window.bounds.contains(whole) {
            return true
        }
        let overlap = window.bounds.intersection(display.bounds)
        guard !overlap.isNull, !overlap.isEmpty else { return false }
        return overlap.width >= display.bounds.width * 0.5
            && overlap.height >= display.bounds.height * 0.5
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
