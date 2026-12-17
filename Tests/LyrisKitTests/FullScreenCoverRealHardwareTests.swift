#if canImport(CoreGraphics)
import CoreGraphics
#endif
import XCTest
@testable import LyrisKit

final class FullScreenCoverRealHardwareTests: XCTestCase {
    // Real-hardware 3-display layout in global CGWindow coordinates:
    // two 2560x1440 external displays side by side, plus a built-in notched
    // MacBook Pro display to the right with topInset = 32.
    private let externalMain = ScreenArea(id: 2, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440), topInset: 0)
    private let externalRight = ScreenArea(id: 3, bounds: CGRect(x: 2560, y: 0, width: 2560, height: 1440), topInset: 0)
    private let notchedBuiltIn = ScreenArea(id: 1, bounds: CGRect(x: 5120, y: 458, width: 1512, height: 982), topInset: 32)

    private var threeDisplays: [ScreenArea] { [externalMain, externalRight, notchedBuiltIn] }

    private func menuBar(on display: ScreenArea, height: CGFloat? = nil) -> ScreenWindow {
        let stripHeight = height ?? max(24, display.topInset > 0 ? display.topInset + 1 : 24)
        return ScreenWindow(
            bounds: CGRect(
                x: display.bounds.minX,
                y: display.bounds.minY,
                width: display.bounds.width,
                height: stripHeight
            ),
            layer: FullScreenCover.menuBarLayer,
            alpha: 1.0,
            isRegularApp: false,
            ownerPID: 140
        )
    }

    private func desktop(on display: ScreenArea, pid: Int32 = 380) -> ScreenWindow {
        ScreenWindow(
            bounds: display.bounds,
            layer: FullScreenCover.desktopIconLayer,
            alpha: 1.0,
            isRegularApp: true,
            ownerPID: pid
        )
    }

    private func app(_ bounds: CGRect, pid: Int32, layer: Int = 0, alpha: Double = 1.0) -> ScreenWindow {
        ScreenWindow(
            bounds: bounds,
            layer: layer,
            alpha: alpha,
            isRegularApp: true,
            ownerPID: pid
        )
    }

    func testDesktopIconLayerMatchesCoreGraphicsConstant() {
        #if canImport(CoreGraphics)
        XCTAssertEqual(FullScreenCover.desktopIconLayer, Int(CGWindowLevelForKey(.desktopIconWindow)))
        #endif
        XCTAssertEqual(FullScreenCover.desktopIconLayer, -2_147_483_603)
    }

    func testDesktopsAreMatchedPerDisplayOnly() {
        let windows = [
            desktop(on: externalMain),
            // Wallpaper level (-2147483623) is not Finder's desktop icon window.
            ScreenWindow(
                bounds: externalRight.bounds,
                layer: -2_147_483_623,
                alpha: 1.0,
                isRegularApp: false,
                ownerPID: 140
            ),
            // Transparent desktop window does not count.
            ScreenWindow(
                bounds: notchedBuiltIn.bounds,
                layer: FullScreenCover.desktopIconLayer,
                alpha: 0.0,
                isRegularApp: true,
                ownerPID: 380
            ),
        ]
        // externalMain's 2560x1440 desktop window must not match notchedBuiltIn (1512x982).
        XCTAssertEqual(FullScreenCover.desktops(on: threeDisplays, windows: windows), [2])
    }

    // MARK: - C1: Chrome green-button fullscreen with "Always Show Toolbar in Full Screen"

    func testC1SplitToolbarFullScreenWithoutMenuBarCoversExternalDisplay() {
        let chromePID: Int32 = 4100
        let otherAppPID: Int32 = 5200
        let windows = [
            // Active window on externalRight (does not block externalMain).
            menuBar(on: externalRight, height: 24),
            app(CGRect(x: 2700, y: 80, width: 1800, height: 1100), pid: otherAppPID),
            // Chrome Full-Screen Space on externalMain: split toolbar + content, overlapping 88..124.
            app(CGRect(x: 0, y: 0, width: 2560, height: 124), pid: chromePID),
            app(CGRect(x: 0, y: 88, width: 2560, height: 1352), pid: chromePID),
            // Notched MacBook on normal Desktop Space.
            menuBar(on: notchedBuiltIn, height: 33),
            app(CGRect(x: 5250, y: 540, width: 1100, height: 760), pid: otherAppPID),
            // Finder Desktop present on displays 1 and 3, absent on display 2.
            desktop(on: externalRight),
            desktop(on: notchedBuiltIn),
        ]
        let desktopsNow = FullScreenCover.desktops(on: threeDisplays, windows: windows)
        XCTAssertEqual(desktopsNow, [1, 3])
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                threeDisplays,
                windows: windows,
                menuBarSeen: [1, 2, 3],
                desktopsNow: desktopsNow,
                desktopSeen: [1, 2, 3]
            ),
            [2]
        )
        // Rule 2 also covers `whole` directly without desktop tracking.
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(threeDisplays, windows: windows, menuBarSeen: [1, 2, 3]),
            [2]
        )
    }

    func testC1SplitToolbarFullScreenWithSlidingMenuBarCoversExternalDisplay() {
        let chromePID: Int32 = 4100
        let windows = [
            // Menu bar slides down to 41pt on externalMain; Chrome shifts toolbar to [0,41 2560x47].
            menuBar(on: externalMain, height: 41),
            app(CGRect(x: 0, y: 41, width: 2560, height: 47), pid: chromePID),
            app(CGRect(x: 0, y: 88, width: 2560, height: 1352), pid: chromePID),
            menuBar(on: externalRight, height: 24),
            menuBar(on: notchedBuiltIn, height: 33),
            desktop(on: externalRight),
            desktop(on: notchedBuiltIn),
        ]
        let desktopsNow = FullScreenCover.desktops(on: threeDisplays, windows: windows)
        XCTAssertEqual(desktopsNow, [1, 3])
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                threeDisplays,
                windows: windows,
                menuBarSeen: [1, 2, 3],
                desktopsNow: desktopsNow,
                desktopSeen: [1, 2, 3]
            ),
            [2]
        )
    }

    func testSplitWindowsFromDifferentAppsOrWithGapsDoNotCover() {
        // Two different PIDs covering top and bottom halves on a Desktop Space.
        let differentPIDs = [
            app(CGRect(x: 0, y: 0, width: 2560, height: 760), pid: 101),
            app(CGRect(x: 0, y: 720, width: 2560, height: 720), pid: 202),
            desktop(on: externalMain),
        ]
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                [externalMain],
                windows: differentPIDs,
                menuBarSeen: [2],
                desktopsNow: [2],
                desktopSeen: [2]
            ),
            []
        )

        // Same PID, but a vertical gap between top strip and bottom strip.
        let verticalGap = [
            app(CGRect(x: 0, y: 0, width: 2560, height: 80), pid: 101),
            app(CGRect(x: 0, y: 120, width: 2560, height: 1320), pid: 101),
            desktop(on: externalMain),
        ]
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                [externalMain],
                windows: verticalGap,
                menuBarSeen: [2],
                desktopsNow: [2],
                desktopSeen: [2]
            ),
            []
        )

        // Same PID, staggered overlapping windows leaving top-right & bottom-left desktop exposed.
        let staggeredCorners = [
            app(CGRect(x: 0, y: 0, width: 1500, height: 900), pid: 101),
            app(CGRect(x: 1100, y: 500, width: 1460, height: 940), pid: 101),
            desktop(on: externalMain),
        ]
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                [externalMain],
                windows: staggeredCorners,
                menuBarSeen: [2],
                desktopsNow: [2],
                desktopSeen: [2]
            ),
            []
        )

        // Another regular app's foreground window on the same display in front of split windows.
        let occludedByForegroundApp = [
            app(CGRect(x: 400, y: 200, width: 1200, height: 800), pid: 999),
            app(CGRect(x: 0, y: 0, width: 2560, height: 124), pid: 101),
            app(CGRect(x: 0, y: 88, width: 2560, height: 1352), pid: 101),
            desktop(on: externalMain),
        ]
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                [externalMain],
                windows: occludedByForegroundApp,
                menuBarSeen: [2],
                desktopsNow: [2],
                desktopSeen: [2]
            ),
            []
        )
    }

    func testNeighborDisplayEdgeSpillAndSmallFloatingPiPDoNotBlockSplitFullScreen() {
        let chromePID: Int32 = 4100
        let windows = [
            // Window on externalRight spilling 4pt across x=2560 onto externalMain.
            app(CGRect(x: 2556, y: 40, width: 2000, height: 1200), pid: 7000),
            // Small floating PiP window in the corner of externalMain.
            app(CGRect(x: 2120, y: 90, width: 360, height: 202), pid: 8000, layer: 3),
            app(CGRect(x: 0, y: 0, width: 2560, height: 124), pid: chromePID),
            app(CGRect(x: 0, y: 88, width: 2560, height: 1352), pid: chromePID),
            desktop(on: externalRight),
            desktop(on: notchedBuiltIn),
        ]
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                threeDisplays,
                windows: windows,
                menuBarSeen: [1, 2, 3],
                desktopsNow: [1, 3],
                desktopSeen: [1, 2, 3]
            ),
            [2]
        )
    }

    // MARK: - C4, C5, C6: Notched MacBook Pro Full-Screen Space vs Option-Zoomed Desktop

    func testC4SettledNotchedFullScreenWithPersistentMenuBarLayerInFrontIsCovered() {
        // Real-hardware C4 geometry: Window Server keeps a persistent black-strip
        // window at layer=24 [5120,458 1512x33] IN FRONT OF the fullscreen app
        // window [5120,491 1512x949], while Finder's Desktop disappears from display 1.
        let playerPID: Int32 = 6100
        let windows = [
            menuBar(on: notchedBuiltIn, height: 33),
            app(CGRect(x: 5120, y: 491, width: 1512, height: 949), pid: playerPID),
            menuBar(on: externalMain, height: 24),
            menuBar(on: externalRight, height: 24),
            app(CGRect(x: 200, y: 120, width: 1600, height: 1000), pid: 5200),
            desktop(on: externalMain),
            desktop(on: externalRight),
        ]
        let desktopsNow = FullScreenCover.desktops(on: threeDisplays, windows: windows)
        XCTAssertEqual(desktopsNow, [2, 3])
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                threeDisplays,
                windows: windows,
                menuBarSeen: [1, 2, 3],
                desktopsNow: desktopsNow,
                desktopSeen: [1, 2, 3]
            ),
            [1]
        )

        // Single-display notched MacBook after its desktop was previously seen.
        let singleDisplayWindows = [
            menuBar(on: notchedBuiltIn, height: 33),
            app(CGRect(x: 5120, y: 491, width: 1512, height: 949), pid: playerPID),
        ]
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                [notchedBuiltIn],
                windows: singleDisplayWindows,
                menuBarSeen: [1],
                desktopsNow: [],
                desktopSeen: [1]
            ),
            [1]
        )
    }

    func testC5NotchedOptionZoomedWindowWithDesktopPresentIsNotCovered() {
        // Identical app bounds [5120,491 1512x949] and layer=24 [5120,458 1512x33]
        // as C4, except Finder's Desktop window IS on screen on display 1.
        let editorPID: Int32 = 6100
        let windows = [
            menuBar(on: notchedBuiltIn, height: 33),
            app(CGRect(x: 5120, y: 491, width: 1512, height: 949), pid: editorPID),
            menuBar(on: externalMain, height: 24),
            menuBar(on: externalRight, height: 24),
            desktop(on: notchedBuiltIn),
            desktop(on: externalMain),
            desktop(on: externalRight),
        ]
        let desktopsNow = FullScreenCover.desktops(on: threeDisplays, windows: windows)
        XCTAssertEqual(desktopsNow, [1, 2, 3])
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                threeDisplays,
                windows: windows,
                menuBarSeen: [1, 2, 3],
                desktopsNow: desktopsNow,
                desktopSeen: [1, 2, 3]
            ),
            []
        )

        // Even if the user enables "Automatically hide and show the menu bar: Always"
        // on the Desktop (so layer=24 is absent), C5 still has Finder's desktop on display 1.
        let autoHiddenDesktopMenuBar = [
            app(CGRect(x: 5120, y: 491, width: 1512, height: 949), pid: editorPID),
            desktop(on: notchedBuiltIn),
            desktop(on: externalMain),
            desktop(on: externalRight),
        ]
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                threeDisplays,
                windows: autoHiddenDesktopMenuBar,
                menuBarSeen: [1, 2, 3],
                desktopsNow: [1, 2, 3],
                desktopSeen: [1, 2, 3]
            ),
            []
        )
    }

    func testC6SlidingMenuBarDuringFullScreenKeepsDisplaysCovered() {
        // Mouse moved to top edge in a Full-Screen Space: Window Server places
        // the revealed menu bar (layer=24) in front of the fullscreen app on
        // notched display 1 (and simultaneously on external display 2).
        let safariPID: Int32 = 6300
        let chromePID: Int32 = 4100
        let windows = [
            // Sliding menu bar + notch strip in front on display 1.
            menuBar(on: notchedBuiltIn, height: 38),
            menuBar(on: notchedBuiltIn, height: 33),
            app(CGRect(x: 5120, y: 491, width: 1512, height: 949), pid: safariPID),
            // Sliding menu bar in front of Chrome split-toolbar fullscreen on display 2.
            menuBar(on: externalMain, height: 41),
            app(CGRect(x: 0, y: 41, width: 2560, height: 47), pid: chromePID),
            app(CGRect(x: 0, y: 88, width: 2560, height: 1352), pid: chromePID),
            // Display 3 remains on normal Desktop Space.
            menuBar(on: externalRight, height: 24),
            desktop(on: externalRight),
        ]
        let desktopsNow = FullScreenCover.desktops(on: threeDisplays, windows: windows)
        XCTAssertEqual(desktopsNow, [3])
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                threeDisplays,
                windows: windows,
                menuBarSeen: [1, 2, 3],
                desktopsNow: desktopsNow,
                desktopSeen: [1, 2, 3]
            ),
            [1, 2]
        )
    }

    // MARK: - C3 & C9: Web Fullscreen in Normal Window and Show Desktop

    func testC3WebFullScreenInsideOrdinaryBrowserWindowIsNotCovered() {
        let browserPID: Int32 = 4100
        let windows = [
            menuBar(on: externalMain, height: 24),
            // In-tab / in-window video maximized inside a normal or zoomed Desktop browser window.
            app(CGRect(x: 0, y: 24, width: 2560, height: 1416), pid: browserPID),
            menuBar(on: notchedBuiltIn, height: 33),
            app(CGRect(x: 5180, y: 520, width: 1380, height: 860), pid: browserPID),
            desktop(on: externalMain),
            desktop(on: externalRight),
            desktop(on: notchedBuiltIn),
        ]
        let desktopsNow = FullScreenCover.desktops(on: threeDisplays, windows: windows)
        XCTAssertEqual(desktopsNow, [1, 2, 3])
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                threeDisplays,
                windows: windows,
                menuBarSeen: [1, 2, 3],
                desktopsNow: desktopsNow,
                desktopSeen: [1, 2, 3]
            ),
            []
        )
    }

    func testC9ShowDesktopExposingFinderDesktopIsNotCovered() {
        // Show Desktop pushes regular app windows aside to the edges while
        // Finder's Desktop window sits exposed on all three displays.
        let windows = [
            menuBar(on: externalMain, height: 24),
            menuBar(on: externalRight, height: 24),
            menuBar(on: notchedBuiltIn, height: 33),
            app(CGRect(x: -2420, y: 24, width: 2500, height: 1400), pid: 4100),
            app(CGRect(x: 5120, y: 1410, width: 1512, height: 949), pid: 6100),
            desktop(on: externalMain),
            desktop(on: externalRight),
            desktop(on: notchedBuiltIn),
        ]
        let desktopsNow = FullScreenCover.desktops(on: threeDisplays, windows: windows)
        XCTAssertEqual(desktopsNow, [1, 2, 3])
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                threeDisplays,
                windows: windows,
                menuBarSeen: [1, 2, 3],
                desktopsNow: desktopsNow,
                desktopSeen: [1, 2, 3]
            ),
            []
        )
    }

    // MARK: - C10: Transparent Floating Companion Overlay on Normal Desktop Space

    func testFloatingFullDisplayOverlayUnderMenuBarOnDesktopSpaceDoesNotCover() {
        // Real-hardware case on an external 2560x1440 monitor (e.g. R27qe):
        // ChatGPT keeps a full-display transparent floating canvas (layer = 3,
        // alpha = 1.0) on a normal Desktop Space where Window Server's Menu Bar
        // sits in front of it and Finder's Desktop window sits behind it.
        let chatGPTPID: Int32 = 6446
        let idePID: Int32 = 6431
        let windows = [
            menuBar(on: externalRight, height: 30),
            app(externalRight.bounds, pid: chatGPTPID, layer: 3),
            app(CGRect(x: 2815, y: 192, width: 2166, height: 1041), pid: chatGPTPID, layer: 0),
            app(CGRect(x: 2678, y: 216, width: 2413, height: 1039), pid: idePID, layer: 0),
            menuBar(on: externalMain, height: 24),
            menuBar(on: notchedBuiltIn, height: 33),
            desktop(on: externalMain),
            desktop(on: externalRight),
            desktop(on: notchedBuiltIn),
        ]
        let desktopsNow = FullScreenCover.desktops(on: threeDisplays, windows: windows)
        XCTAssertEqual(desktopsNow, [1, 2, 3])
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                threeDisplays,
                windows: windows,
                menuBarSeen: [1, 2, 3],
                desktopsNow: desktopsNow,
                desktopSeen: [1, 2, 3]
            ),
            []
        )

        // Even with Menu Bar auto-hidden on Desktop Space, the same app's ordinary
        // layer = 0 window behind its own layer = 3 canvas proves it is a transparent
        // companion overlay rather than a full-screen video player.
        let autoHiddenMenuBarWindows = [
            app(externalRight.bounds, pid: chatGPTPID, layer: 3),
            app(CGRect(x: 2815, y: 192, width: 2166, height: 1041), pid: chatGPTPID, layer: 0),
            desktop(on: externalMain),
            desktop(on: externalRight),
            desktop(on: notchedBuiltIn),
        ]
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                threeDisplays,
                windows: autoHiddenMenuBarWindows,
                menuBarSeen: [1, 2, 3],
                desktopsNow: [1, 2, 3],
                desktopSeen: [1, 2, 3]
            ),
            []
        )

        // Contrast: a real borderless floating full-screen player (layer = 3) hides the
        // Menu Bar and has no normal window of its own behind it, so it STILL covers.
        let realFloatingPlayerWindows = [
            app(externalRight.bounds, pid: 9001, layer: 3),
            menuBar(on: externalMain, height: 24),
            desktop(on: externalMain),
            desktop(on: externalRight),
            desktop(on: notchedBuiltIn),
        ]
        XCTAssertEqual(
            FullScreenCover.coveredDisplays(
                threeDisplays,
                windows: realFloatingPlayerWindows,
                menuBarSeen: [1, 2, 3],
                desktopsNow: [1, 2, 3],
                desktopSeen: [1, 2, 3]
            ),
            [3]
        )
    }
}
