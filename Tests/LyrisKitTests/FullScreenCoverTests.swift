#if canImport(CoreGraphics)
import CoreGraphics
#endif
import XCTest
@testable import LyrisKit

final class FullScreenCoverTests: XCTestCase {
    // Window-server coordinates: the external display is the main one at
    // the origin, the MacBook sits to its left and a little lower.
    private let external = ScreenArea(id: 2, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    private let builtIn = ScreenArea(id: 1, bounds: CGRect(x: -1512, y: 98, width: 1512, height: 982), topInset: 38)

    private var displays: [ScreenArea] { [external, builtIn] }

    private func menuBar(on display: ScreenArea, height: CGFloat = 24) -> ScreenWindow {
        ScreenWindow(
            bounds: CGRect(x: display.bounds.minX, y: display.bounds.minY, width: display.bounds.width, height: max(height, display.topInset)),
            layer: FullScreenCover.menuBarLayer,
            isRegularApp: false
        )
    }

    private func app(_ bounds: CGRect, layer: Int = 0, alpha: Double = 1) -> ScreenWindow {
        ScreenWindow(bounds: bounds, layer: layer, alpha: alpha, isRegularApp: true)
    }

    /// A zoomed window: under the menu bar, the Dock hidden or elsewhere.
    private func zoomed(on display: ScreenArea) -> ScreenWindow {
        let bar = max(24, display.topInset)
        var bounds = display.bounds
        bounds.origin.y += bar
        bounds.size.height -= bar
        return app(bounds)
    }

    func testOrdinaryDesktopIsNotCovered() {
        let windows = [
            menuBar(on: external), menuBar(on: builtIn),
            app(CGRect(x: 200, y: 120, width: 1200, height: 800)),
            zoomed(on: external), zoomed(on: builtIn),
        ]
        XCTAssertEqual(FullScreenCover.coveredDisplays(displays, windows: windows, menuBarSeen: [1, 2]), [])
    }

    func testFullScreenWindowCoversOnlyItsDisplay() {
        let windows = [
            app(external.bounds),
            menuBar(on: builtIn),
            app(CGRect(x: -1400, y: 200, width: 900, height: 600)),
        ]
        XCTAssertEqual(FullScreenCover.coveredDisplays(displays, windows: windows, menuBarSeen: [1, 2]), [2])
    }

    func testWindowAFewPointsShortStillCounts() {
        let windows = [app(external.bounds.insetBy(dx: 2, dy: 2))]
        XCTAssertEqual(FullScreenCover.coveredDisplays(displays, windows: windows, menuBarSeen: []), [2])
        let short = [app(external.bounds.insetBy(dx: 0, dy: 12))]
        XCTAssertEqual(FullScreenCover.coveredDisplays(displays, windows: short, menuBarSeen: []), [])
    }

    func testWindowAcrossBothDisplaysCoversBoth() {
        let windows = [app(CGRect(x: -1512, y: 0, width: 3432, height: 1080))]
        XCTAssertEqual(FullScreenCover.coveredDisplays(displays, windows: windows, menuBarSeen: []), [1, 2])
    }

    func testOverlaysAndToolsDoNotCount() {
        let windows = [
            // A menu bar tool's click-through overlay.
            ScreenWindow(bounds: external.bounds, layer: 0, isRegularApp: false),
            // A screen-sharing frame above the status items.
            app(external.bounds, layer: 1000),
            // The wallpaper and the desktop icons.
            app(external.bounds, layer: -2_147_483_623),
            // A window faded out.
            app(external.bounds, alpha: 0),
            menuBar(on: external),
        ]
        XCTAssertEqual(FullScreenCover.coveredDisplays(displays, windows: windows, menuBarSeen: [2]), [])
    }

    func testFloatingWindowOfAnAppCounts() {
        // A player that fills the screen with a floating window of its own.
        let windows = [app(external.bounds, layer: 3)]
        XCTAssertEqual(FullScreenCover.coveredDisplays(displays, windows: windows, menuBarSeen: [2]), [2])
    }

    // MARK: Camera housing

    func testFullScreenBelowTheHousingNeedsTheMenuBarGone() {
        let fullScreen = zoomed(on: builtIn)
        // The same rectangle, but the menu bar is there: a zoomed window.
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(displays, windows: [menuBar(on: builtIn), fullScreen], menuBarSeen: [1]),
            []
        )
        // The menu bar is gone: full screen.
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(displays, windows: [fullScreen, menuBar(on: external)], menuBarSeen: [1, 2]),
            [1]
        )
    }

    func testMenuBarBehindTheWindowIsAsGoodAsGone() {
        // Front to back: a full-screen window with the menu bar of the
        // desktop still listed behind it.
        let fullScreen = zoomed(on: builtIn)
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(displays, windows: [fullScreen, menuBar(on: builtIn)], menuBarSeen: [1]),
            [1]
        )
        // A small window in front of everything changes nothing.
        let palette = app(CGRect(x: -400, y: 300, width: 200, height: 300))
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(displays, windows: [palette, fullScreen, menuBar(on: builtIn)], menuBarSeen: [1]),
            [1]
        )
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(displays, windows: [palette, menuBar(on: builtIn), fullScreen], menuBarSeen: [1]),
            []
        )
        // The other display's menu bar in front says nothing about this one.
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(displays, windows: [menuBar(on: external), fullScreen, menuBar(on: builtIn)], menuBarSeen: [1, 2]),
            [1]
        )
    }

    func testNoMenuBarEverSeenMeansNoGuess() {
        // "Displays have separate Spaces" off, or a menu bar this macOS
        // lists differently: nothing says the menu bar was ever there.
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(displays, windows: [zoomed(on: builtIn)], menuBarSeen: []),
            []
        )
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(displays, windows: [zoomed(on: builtIn)], menuBarSeen: [2]),
            []
        )
    }

    func testHiddenMenuBarAloneIsNotFullScreen() {
        // The menu bar hides itself, a small window is open.
        let windows = [app(CGRect(x: -1300, y: 300, width: 800, height: 500))]
        XCTAssertEqual(FullScreenCover.coveredDisplays(displays, windows: windows, menuBarSeen: [1, 2]), [])
    }

    func testWindowOverTheHousingStripCoversWithoutAskingTheMenuBar() {
        let windows = [app(builtIn.bounds), menuBar(on: builtIn)]
        XCTAssertEqual(FullScreenCover.coveredDisplays(displays, windows: windows, menuBarSeen: []), [1])
    }

    // MARK: Menu bar

    func testMenuBarsAreFoundPerDisplay() {
        XCTAssertEqual(
            FullScreenCover.menuBars(on: displays, windows: [menuBar(on: external), menuBar(on: builtIn)]),
            [1, 2]
        )
        XCTAssertEqual(FullScreenCover.menuBars(on: displays, windows: [menuBar(on: builtIn)]), [1])
        XCTAssertEqual(FullScreenCover.menuBars(on: displays, windows: []), [])
    }

    func testStatusItemsAndOtherStripsAreNotTheMenuBar() {
        let item = ScreenWindow(
            bounds: CGRect(x: 1700, y: 0, width: 30, height: 24),
            layer: FullScreenCover.menuBarLayer,
            isRegularApp: false
        )
        let wrongLevel = ScreenWindow(bounds: CGRect(x: 0, y: 0, width: 1920, height: 24), layer: 25, isRegularApp: false)
        let invisible = ScreenWindow(
            bounds: CGRect(x: 0, y: 0, width: 1920, height: 24),
            layer: FullScreenCover.menuBarLayer,
            alpha: 0,
            isRegularApp: false
        )
        let tooTall = ScreenWindow(
            bounds: CGRect(x: 0, y: 0, width: 1920, height: 400),
            layer: FullScreenCover.menuBarLayer,
            isRegularApp: false
        )
        // Slid up out of view, as in a full-screen Space.
        let slidAway = ScreenWindow(
            bounds: CGRect(x: 0, y: -24, width: 1920, height: 24),
            layer: FullScreenCover.menuBarLayer,
            isRegularApp: false
        )
        XCTAssertEqual(
            FullScreenCover.menuBars(on: displays, windows: [item, wrongLevel, invisible, tooTall, slidAway]),
            []
        )
    }
}
