#if canImport(CoreGraphics)
import CoreGraphics
#endif
import XCTest
@testable import LyrisKit

final class DisplayLayoutTests: XCTestCase {
    // External 2560×1440 display holds the menu bar; the MacBook sits to its
    // left at a different height, which is the arrangement that used to send
    // the island to the wrong screen.
    private let external = DisplayDescriptor(
        id: 2,
        name: "LG UltraFine",
        frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 0, y: 70, width: 2560, height: 1345),
        notch: nil,
        isBuiltIn: false,
        hasMenuBar: true
    )
    private let builtIn = DisplayDescriptor(
        id: 1,
        name: "Built-in Retina Display",
        frame: CGRect(x: -1512, y: -200, width: 1512, height: 982),
        visibleFrame: CGRect(x: -1512, y: -200, width: 1512, height: 950),
        notch: CGSize(width: 185, height: 32),
        isBuiltIn: true,
        hasMenuBar: false
    )

    private var displays: [DisplayDescriptor] { [external, builtIn] }

    func testEveryDisplayUsesDefaultWithoutRules() {
        for display in displays {
            XCTAssertEqual(
                DisplayStyleResolver.style(for: display, among: displays, rules: [], defaultStyle: .island),
                .island
            )
        }
    }

    func testRuleAppliesToItsDisplayOnly() {
        let rules = DisplayStyleResolver.setting(.desktopLyrics, for: external, among: displays, in: [])
        XCTAssertEqual(DisplayStyleResolver.style(for: external, among: displays, rules: rules, defaultStyle: .island), .desktopLyrics)
        XCTAssertEqual(DisplayStyleResolver.style(for: builtIn, among: displays, rules: rules, defaultStyle: .island), .island)
    }

    func testRuleFollowsDisplayAfterReconnectWithNewID() {
        let rules = DisplayStyleResolver.setting(.card, for: external, among: displays, in: [])
        var reconnected = external
        reconnected.id = 9
        XCTAssertEqual(
            DisplayStyleResolver.style(for: reconnected, among: [reconnected, builtIn], rules: rules, defaultStyle: .island),
            .card
        )
    }

    func testIdenticalMonitorsKeepTheirOwnStyles() {
        var left = external
        left.id = 3
        var right = external
        right.id = 4
        right.frame.origin.x = 2560
        let all = [left, right]
        var rules = DisplayStyleResolver.setting(.hidden, for: left, among: all, in: [])
        rules = DisplayStyleResolver.setting(.card, for: right, among: all, in: rules)
        XCTAssertEqual(DisplayStyleResolver.style(for: left, among: all, rules: rules, defaultStyle: .island), .hidden)
        XCTAssertEqual(DisplayStyleResolver.style(for: right, among: all, rules: rules, defaultStyle: .island), .card)
        XCTAssertEqual(rules.count, 2)
    }

    func testClearingRuleReturnsToDefault() {
        var rules = DisplayStyleResolver.setting(.card, for: external, among: displays, in: [])
        rules = DisplayStyleResolver.setting(.hidden, for: external, among: displays, in: rules)
        XCTAssertEqual(rules.count, 1)
        rules = DisplayStyleResolver.setting(nil, for: external, among: displays, in: rules)
        XCTAssertTrue(rules.isEmpty)
    }

    func testSwitchingFromASurfaceReplacesItEverywhere() {
        // Desktop lyrics on the external display, island on the laptop.
        let rules = DisplayStyleResolver.setting(.desktopLyrics, for: external, among: displays, in: [])
        let result = DisplayStyleResolver.switching(
            to: .card, from: builtIn, among: displays, rules: rules, defaultStyle: .island, everywhere: true
        )
        for display in displays {
            XCTAssertEqual(
                DisplayStyleResolver.style(for: display, among: displays, rules: result.rules, defaultStyle: result.defaultStyle),
                .card,
                "no desktop lyrics are left behind"
            )
        }
    }

    func testSwitchingEverywhereKeepsHiddenDisplaysHidden() {
        let rules = DisplayStyleResolver.setting(.hidden, for: external, among: displays, in: [])
        let result = DisplayStyleResolver.switching(
            to: .desktopLyrics, from: builtIn, among: displays, rules: rules, defaultStyle: .island, everywhere: true
        )
        XCTAssertEqual(DisplayStyleResolver.style(for: external, among: displays, rules: result.rules, defaultStyle: result.defaultStyle), .hidden)
        XCTAssertEqual(DisplayStyleResolver.style(for: builtIn, among: displays, rules: result.rules, defaultStyle: result.defaultStyle), .desktopLyrics)
    }

    func testSwitchingEverywhereKeepsTheDefaultForNewDisplays() {
        // 小夫: the default stays what was chosen in settings; switching
        // from a surface changes what the connected displays show.
        let result = DisplayStyleResolver.switching(
            to: .desktopLyrics, from: builtIn, among: displays, rules: [], defaultStyle: .island, everywhere: true
        )
        XCTAssertEqual(result.defaultStyle, .island)
        for display in displays {
            XCTAssertEqual(DisplayStyleResolver.style(for: display, among: displays, rules: result.rules, defaultStyle: result.defaultStyle), .desktopLyrics)
        }
        let newcomer = DisplayDescriptor(
            id: 9, name: "Projector", frame: CGRect(x: 4000, y: 0, width: 1280, height: 720),
            visibleFrame: CGRect(x: 4000, y: 0, width: 1280, height: 720), notch: nil,
            isBuiltIn: false, hasMenuBar: false
        )
        let withNewcomer = displays + [newcomer]
        XCTAssertEqual(DisplayStyleResolver.style(for: newcomer, among: withNewcomer, rules: result.rules, defaultStyle: result.defaultStyle), .island)
    }

    func testShowingEverywhereKeepsTheDefaultAndRemembersUnpluggedDisplays() {
        let projector = DisplayStyleRule(displayID: 9, displayName: "Projector", style: .card)
        let rules = DisplayStyleResolver.setting(.hidden, for: external, among: displays, in: [projector])
        let result = DisplayStyleResolver.showing(.desktopLyrics, on: displays, rules: rules, defaultStyle: .island)
        XCTAssertEqual(result.defaultStyle, .island)
        for display in displays {
            // The menu-bar "all" row means all, hidden ones included.
            XCTAssertEqual(DisplayStyleResolver.style(for: display, among: displays, rules: result.rules, defaultStyle: .island), .desktopLyrics)
        }
        XCTAssertTrue(result.rules.contains(projector), "an unplugged display keeps its own style")
        // Back to the default: no leftover rules for connected displays.
        let reset = DisplayStyleResolver.showing(.island, on: displays, rules: result.rules, defaultStyle: .island)
        XCTAssertEqual(reset.rules, [projector])
    }

    func testSwitchingOnlyThisDisplay() {
        let result = DisplayStyleResolver.switching(
            to: .card, from: external, among: displays, rules: [], defaultStyle: .island, everywhere: false
        )
        XCTAssertEqual(result.defaultStyle, .island)
        XCTAssertEqual(DisplayStyleResolver.style(for: external, among: displays, rules: result.rules, defaultStyle: result.defaultStyle), .card)
        XCTAssertEqual(DisplayStyleResolver.style(for: builtIn, among: displays, rules: result.rules, defaultStyle: result.defaultStyle), .island)
    }

    func testDisplayContainingRect() {
        let rect = CGRect(x: -400, y: 300, width: 600, height: 100)
        XCTAssertEqual(DisplayStyleResolver.display(containing: rect, among: displays)?.id, 1)
    }

    func testIslandHangsFromNotchedTopEdge() {
        let metrics = IslandMetrics.standard
        let compact = IslandLayout.islandRect(on: builtIn, metrics: metrics, expanded: false)
        XCTAssertEqual(compact.maxY, builtIn.frame.maxY)
        XCTAssertEqual(compact.midX, builtIn.frame.midX)
        XCTAssertEqual(compact.width, 185 + metrics.wingWidth * 2)
        XCTAssertEqual(compact.height, 32 + metrics.shelfHeight)
        for metrics in [IslandMetrics.standard, .large] {
            let panel = IslandLayout.panelFrame(on: builtIn, metrics: metrics)
            XCTAssertEqual(panel.maxY, builtIn.frame.maxY)
            XCTAssertTrue(panel.contains(IslandLayout.islandRect(on: builtIn, metrics: metrics, expanded: true)))
            XCTAssertTrue(panel.contains(IslandLayout.islandRect(on: builtIn, metrics: metrics, expanded: false)))
        }
    }

    func testCompactIslandNarrowsToFitShortLines() {
        let metrics = IslandMetrics.standard
        let full = 185 + metrics.wingWidth * 2
        // A short line: down to the housing plus two narrow wings.
        let short = IslandLayout.compactSize(on: builtIn, metrics: metrics, lyricWidth: 120)
        XCTAssertEqual(short.width, 185 + IslandLayout.minimumWingWidth * 2)
        // In between: exactly what the line needs, rounded up.
        XCTAssertEqual(IslandLayout.compactSize(on: builtIn, metrics: metrics, lyricWidth: 290.2).width, 291)
        // A longer line widens it, short of the expanded island; past that
        // the line scrolls.
        XCTAssertEqual(IslandLayout.compactSize(on: builtIn, metrics: metrics, lyricWidth: 420).width, 420)
        let widest = IslandLayout.expandedSize(on: builtIn, metrics: metrics).width - IslandLayout.compactGapToExpanded
        XCTAssertEqual(IslandLayout.compactSize(on: builtIn, metrics: metrics, lyricWidth: 900).width, widest)
        XCTAssertGreaterThan(widest, full)
        // Fixed width: never moves.
        XCTAssertEqual(IslandLayout.compactSize(on: builtIn, metrics: metrics).width, full)
        // The narrowest wing still holds the 24-point cover.
        XCTAssertGreaterThanOrEqual(IslandLayout.wingWidth(on: builtIn, compactWidth: short.width), 24 + 8)
        XCTAssertEqual(IslandLayout.wingWidth(on: builtIn, compactWidth: full), metrics.wingWidth)
        // Still centered under the housing, and inside the panel.
        let rect = IslandLayout.islandRect(on: builtIn, metrics: metrics, expanded: false, lyricWidth: 120)
        XCTAssertEqual(rect.midX, builtIn.frame.midX)
        XCTAssertTrue(IslandLayout.panelFrame(on: builtIn, metrics: metrics).contains(rect))
        XCTAssertEqual(short.height, 32 + metrics.shelfHeight)
    }

    func testIslandOnExternalHangsFromTopEdgeWithMenuBarHeight() {
        let notch = IslandLayout.notchSize(on: external)
        XCTAssertEqual(notch.height, 25)
        XCTAssertEqual(notch.width, IslandLayout.virtualNotchWidth)
        let compact = IslandLayout.islandRect(on: external, metrics: .standard, expanded: false)
        XCTAssertEqual(compact.maxY, external.frame.maxY)
        XCTAssertEqual(compact.midX, external.frame.midX)
    }

    func testIslandIsFlushWithTheTopEdgeOnEveryDisplay() {
        // No gap above it anywhere: on an external display a gap under the
        // menu bar's top edge looked like a part that was not fitted.
        for display in [builtIn, external] {
            for expanded in [false, true] {
                let rect = IslandLayout.islandRect(on: display, metrics: .standard, expanded: expanded)
                XCTAssertEqual(rect.maxY, display.frame.maxY)
                XCTAssertEqual(rect.midX, display.frame.midX)
            }
        }
        // The song is named in the top row only where no camera sits.
        XCTAssertTrue(IslandLayout.namesSong(on: external))
        XCTAssertFalse(IslandLayout.namesSong(on: builtIn))
    }

    func testIslandOnDisplayWithoutMenuBarUsesFallbackHeight() {
        var secondary = external
        secondary.visibleFrame = CGRect(x: 0, y: 70, width: 2560, height: 1370)
        XCTAssertEqual(IslandLayout.notchSize(on: secondary).height, IslandLayout.fallbackMenuBarHeight)
    }

    func testCardDefaultsToTopRightCorner() {
        let size = CGSize(width: 340, height: 150)
        let frame = FloatingLayout.frame(size: size, placement: nil, on: external, defaultCenter: FloatingLayout.cardDefaultCenter)
        XCTAssertEqual(frame.maxX, external.visibleFrame.maxX - FloatingLayout.edgeMargin)
        XCTAssertEqual(frame.maxY, external.visibleFrame.maxY - FloatingLayout.edgeMargin)
        XCTAssertEqual(frame.size, size)
    }

    func testPlacementRoundTrips() {
        let original = CGRect(x: 1800, y: 900, width: 700, height: 110)
        let placement = FloatingLayout.placement(for: original, style: .desktopLyrics, on: external)
        let restored = FloatingLayout.frame(size: original.size, placement: placement, on: external, defaultCenter: .zero)
        XCTAssertEqual(restored.midX, original.midX, accuracy: 1)
        XCTAssertEqual(restored.midY, original.midY, accuracy: 1)
    }

    func testPlacementsAreKeptPerStyleAndDisplay() {
        let all = displays
        let lyricsOnExternal = FloatingLayout.placement(for: CGRect(x: 100, y: 100, width: 600, height: 100), style: .desktopLyrics, on: external)
        let cardOnExternal = FloatingLayout.placement(for: CGRect(x: 2000, y: 1200, width: 340, height: 150), style: .card, on: external)
        let lyricsOnBuiltIn = FloatingLayout.placement(for: CGRect(x: -1000, y: 0, width: 600, height: 100), style: .desktopLyrics, on: builtIn)
        var book: [OverlayPlacement] = []
        for placement in [lyricsOnExternal, cardOnExternal, lyricsOnBuiltIn] {
            book = FloatingLayout.storing(placement, among: all, in: book)
        }
        XCTAssertEqual(book.count, 3)
        XCTAssertEqual(FloatingLayout.placement(for: .card, on: external, among: all, in: book), cardOnExternal)
        XCTAssertEqual(FloatingLayout.placement(for: .desktopLyrics, on: builtIn, among: all, in: book), lyricsOnBuiltIn)
        XCTAssertNil(FloatingLayout.placement(for: .card, on: builtIn, among: all, in: book))

        let moved = FloatingLayout.placement(for: CGRect(x: 500, y: 500, width: 600, height: 100), style: .desktopLyrics, on: external)
        book = FloatingLayout.storing(moved, among: all, in: book)
        XCTAssertEqual(book.count, 3)
        XCTAssertEqual(FloatingLayout.placement(for: .desktopLyrics, on: external, among: all, in: book), moved)
    }

    func testStoringClearsDuplicateEntriesForTheDisplay() {
        // Two entries for the same style and display were found in a real
        // settings file; only the first used to be replaced, so the stale
        // second one kept being read back as the saved place.
        let all = displays
        let first = FloatingLayout.placement(for: CGRect(x: 100, y: 100, width: 340, height: 150), style: .card, on: external)
        let second = FloatingLayout.placement(for: CGRect(x: 900, y: 700, width: 340, height: 150), style: .card, on: external)
        let other = FloatingLayout.placement(for: CGRect(x: -1000, y: 0, width: 340, height: 150), style: .card, on: builtIn)
        let moved = FloatingLayout.placement(for: CGRect(x: 400, y: 300, width: 340, height: 150), style: .card, on: external)
        let book = FloatingLayout.storing(moved, among: all, in: [first, other, second])
        XCTAssertEqual(book.filter { $0.style == .card && $0.displayID == external.id }, [moved])
        XCTAssertEqual(book.count, 2)
        XCTAssertEqual(FloatingLayout.placement(for: .card, on: external, among: all, in: book), moved)
        XCTAssertEqual(FloatingLayout.placement(for: .card, on: builtIn, among: all, in: book), other)
    }

    func testFrameClampsToSmallDisplay() {
        let small = DisplayDescriptor(
            id: 5,
            name: "Portrait",
            frame: CGRect(x: 3000, y: 0, width: 600, height: 1000),
            visibleFrame: CGRect(x: 3000, y: 0, width: 600, height: 975),
            notch: nil,
            isBuiltIn: false,
            hasMenuBar: false
        )
        let frame = FloatingLayout.frame(
            size: CGSize(width: 1200, height: 120),
            placement: nil,
            on: small,
            defaultCenter: FloatingLayout.desktopLyricsDefaultCenter
        )
        XCTAssertLessThanOrEqual(frame.width, 600 - FloatingLayout.edgeMargin * 2)
        XCTAssertTrue(small.visibleFrame.contains(frame))
    }

    func testRulesCodableRoundTrip() throws {
        let value = [DisplayStyleRule(displayID: 3, displayName: "Studio Display", style: .card)]
        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode([DisplayStyleRule].self, from: data), value)
    }

    func testIslandIgnoresPointerThatArrivesMidDrag() {
        // Plain hover.
        XCTAssertTrue(IslandLayout.pointerIsOver(inside: true, buttonDown: false, wasOver: false))
        XCTAssertFalse(IslandLayout.pointerIsOver(inside: false, buttonDown: false, wasOver: true))
        // A file dragged across the island: it stays click-through.
        XCTAssertFalse(IslandLayout.pointerIsOver(inside: true, buttonDown: true, wasOver: false))
        // A press that began on the island (its slider) keeps it.
        XCTAssertTrue(IslandLayout.pointerIsOver(inside: true, buttonDown: true, wasOver: true))
        // Leaving always lets go, button or not.
        XCTAssertFalse(IslandLayout.pointerIsOver(inside: false, buttonDown: true, wasOver: true))
    }

    func testIslandPanelLeavesRoomForTheWholeShadow() {
        // A blur fades out over about three times its radius. With less
        // room the panel edge cuts the shadow in a straight dark line.
        let reach = IslandLayout.shadowRadius * 3
        for metrics in [IslandMetrics.standard, .large] {
            let panel = IslandLayout.panelFrame(on: builtIn, metrics: metrics)
            let island = IslandLayout.islandRect(on: builtIn, metrics: metrics, expanded: true, showsQueue: true)
            XCTAssertGreaterThanOrEqual(island.minX - panel.minX, reach)
            XCTAssertGreaterThanOrEqual(panel.maxX - island.maxX, reach)
            XCTAssertGreaterThanOrEqual(island.minY - panel.minY, reach + IslandLayout.shadowDrop)
            // The widest compact island fits too.
            let wide = IslandLayout.islandRect(on: builtIn, metrics: metrics, expanded: false, lyricWidth: 2000)
            XCTAssertTrue(panel.contains(wide))
        }
    }
}
