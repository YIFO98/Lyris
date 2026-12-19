#if canImport(CoreGraphics)
import CoreGraphics
#endif
import XCTest
@testable import LyrisKit

final class IslandMenuBarDodgeTests: XCTestCase {
    // External 2560×1440 display without a notch, 25pt menu bar at top.
    private let external = DisplayDescriptor(
        id: 2,
        name: "R27qe",
        frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 0, y: 70, width: 2560, height: 1345),
        notch: nil,
        isBuiltIn: false,
        hasMenuBar: true
    )

    // Built-in MacBook Retina display with a physical camera housing.
    private let builtIn = DisplayDescriptor(
        id: 1,
        name: "Built-in Retina Display",
        frame: CGRect(x: -1512, y: -200, width: 1512, height: 982),
        visibleFrame: CGRect(x: -1512, y: -200, width: 1512, height: 950),
        notch: CGSize(width: 185, height: 32),
        isBuiltIn: true,
        hasMenuBar: false
    )

    private var externalCompact: CGRect {
        IslandLayout.islandRect(on: external, metrics: .standard, expanded: false)
    }

    func testApproachingFromBelowNeverDodges() {
        var dodge = IslandMenuBarDodge()
        let rect = externalCompact
        let yBelow = external.frame.maxY - 220
        let yLyricShelf = external.frame.maxY - 45
        let yTopBar = external.frame.maxY - 12

        // Move straight up from desktop → lyric shelf → island top bar.
        XCTAssertFalse(dodge.update(
            location: CGPoint(x: rect.midX, y: yBelow),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)

        XCTAssertFalse(dodge.update(
            location: CGPoint(x: rect.midX, y: yLyricShelf),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)

        XCTAssertFalse(dodge.update(
            location: CGPoint(x: rect.midX, y: yTopBar),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)
        XCTAssertFalse(dodge.isDodging)
    }

    func testSweepingAlongMenuBarFromRightDodgesBeforeReachingEdge() {
        var dodge = IslandMenuBarDodge()
        let rect = externalCompact
        let yMenu = external.frame.maxY - 12

        // Far right of menu bar: armed, but does not prematurely dodge.
        XCTAssertFalse(dodge.update(
            location: CGPoint(x: rect.maxX + 180, y: yMenu),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)
        XCTAssertTrue(dodge.armedFromMenuBar)

        // Enters side approach halo (within 24pt of right edge): dodges immediately.
        XCTAssertTrue(dodge.update(
            location: CGPoint(x: rect.maxX + 16, y: yMenu),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)

        // Sweeps over the area where the island used to sit: stays dodged.
        XCTAssertTrue(dodge.update(
            location: CGPoint(x: rect.midX, y: yMenu),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)

        // Leaves downward back into the app: un-dodges cleanly.
        XCTAssertFalse(dodge.update(
            location: CGPoint(x: rect.midX, y: external.frame.maxY - 120),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)
        XCTAssertFalse(dodge.isDodging)
    }

    func testJumpingDirectlyOntoClippedSideIconDodgesImmediately() {
        var dodge = IslandMenuBarDodge()
        let rect = externalCompact

        // Cursor jumps directly from below onto a status icon clipped right
        // next to the island's right edge (within approachMargin).
        _ = dodge.update(
            location: CGPoint(x: rect.maxX + 8, y: external.frame.maxY - 200),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        )
        let decision = dodge.update(
            location: CGPoint(x: rect.maxX + 8, y: external.frame.maxY - 12),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        )
        XCTAssertTrue(decision.shouldDodge)
    }

    func testClickedMenuBarIconKeepsIslandClearForDropdownUntilDismissed() {
        var dodge = IslandMenuBarDodge()
        let rect = externalCompact
        let iconX = rect.maxX - 8
        let yMenu = external.frame.maxY - 12

        // Sweep in and dodge.
        XCTAssertTrue(dodge.update(
            location: CGPoint(x: rect.maxX + 10, y: yMenu),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)

        // Click on the revealed status icon (down + up inside menu bar).
        XCTAssertTrue(dodge.update(
            location: CGPoint(x: iconX, y: yMenu),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: true,
            didClickDown: true
        ).shouldDodge)
        XCTAssertEqual(dodge.menuClickX, iconX)

        XCTAssertTrue(dodge.update(
            location: CGPoint(x: iconX, y: yMenu),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false,
            didClickUp: true
        ).shouldDodge)
        XCTAssertEqual(dodge.menuClickX, iconX, "releasing the click inside the menu bar keeps popover protection active")

        // Move downward into the status item's dropdown menu: stays dodged.
        XCTAssertTrue(dodge.update(
            location: CGPoint(x: iconX + 20, y: external.frame.maxY - 180),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)

        // Click an item inside the dropdown (outside the menu bar): clears protection.
        XCTAssertFalse(dodge.update(
            location: CGPoint(x: iconX + 20, y: external.frame.maxY - 180),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false,
            didClickUp: true
        ).shouldDodge)
        XCTAssertNil(dodge.menuClickX)
    }

    func testOptionDodgeWorksEvenWhenExpandedOrAutoDodgeDisabled() {
        var dodge = IslandMenuBarDodge()
        let compact = externalCompact
        let expanded = IslandLayout.islandRect(on: external, metrics: .standard, expanded: true)

        // Auto-dodge disabled: sweeping the menu bar does NOT trigger dodge.
        XCTAssertFalse(dodge.update(
            location: CGPoint(x: compact.maxX + 10, y: external.frame.maxY - 12),
            on: external, compactRect: compact, currentRect: compact, expanded: false,
            autoDodgeEnabled: false, optionHeld: false, buttonDown: false
        ).shouldDodge)

        // Holding ⌥ over an expanded island immediately collapses and dodges.
        let decision = dodge.update(
            location: CGPoint(x: expanded.midX, y: external.frame.maxY - 40),
            on: external, compactRect: compact, currentRect: expanded, expanded: true,
            autoDodgeEnabled: false, optionHeld: true, buttonDown: false
        )
        XCTAssertTrue(decision.shouldDodge)
        XCTAssertTrue(decision.shouldCollapse)

        // Releasing ⌥ after moving up into the menu bar keeps it dodged so the
        // user can perform a normal (non-Option) click on the revealed icon.
        XCTAssertTrue(dodge.update(
            location: CGPoint(x: compact.midX, y: external.frame.maxY - 12),
            on: external, compactRect: compact, currentRect: compact, expanded: false,
            autoDodgeEnabled: false, optionHeld: false, buttonDown: false
        ).shouldDodge)
    }

    func testOptionFarAwayFromIslandDoesNotTriggerDodge() {
        var dodge = IslandMenuBarDodge()
        let rect = externalCompact
        let decision = dodge.update(
            location: CGPoint(x: rect.midX, y: 200),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: true, buttonDown: false
        )
        XCTAssertFalse(decision.shouldDodge)
    }

    func testDraggingWindowDoesNotTriggerAutoDodge() {
        var dodge = IslandMenuBarDodge()
        let rect = externalCompact
        let yMenu = external.frame.maxY - 12

        XCTAssertFalse(dodge.update(
            location: CGPoint(x: rect.maxX + 10, y: yMenu),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: true
        ).shouldDodge)
    }

    func testShorterLyricMidDodgeDoesNotShrinkKeepZonePrematurely() {
        var dodge = IslandMenuBarDodge()
        let wide = IslandLayout.islandRect(on: builtIn, metrics: .standard, expanded: false, lyricWidth: 460)
        let narrow = IslandLayout.islandRect(on: builtIn, metrics: .standard, expanded: false, lyricWidth: 120)
        let yMenu = builtIn.frame.maxY - 14

        // Dodge starts while the island is wide.
        XCTAssertTrue(dodge.update(
            location: CGPoint(x: wide.maxX + 10, y: yMenu),
            on: builtIn, compactRect: wide, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)

        // Lyric switches to a short line while cursor is near the old wide edge.
        XCTAssertTrue(dodge.update(
            location: CGPoint(x: wide.maxX - 4, y: yMenu),
            on: builtIn, compactRect: narrow, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)
    }

    func testMovingToAnotherDisplayResetsDodge() {
        var dodge = IslandMenuBarDodge()
        let rect = externalCompact

        XCTAssertTrue(dodge.update(
            location: CGPoint(x: rect.maxX + 10, y: external.frame.maxY - 12),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)

        // Pointer moves onto the built-in display to the left.
        let decision = dodge.update(
            location: CGPoint(x: builtIn.frame.midX, y: builtIn.frame.maxY - 12),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        )
        XCTAssertFalse(decision.shouldDodge)
        XCTAssertFalse(dodge.isDodging)
        XCTAssertFalse(dodge.armedFromMenuBar)
    }

    func testFastFlickFromFarMenuBarDirectlyOverIslandStillDodges() {
        var dodge = IslandMenuBarDodge()
        let rect = externalCompact
        let yMenu = external.frame.maxY - 12

        // Frame 1: cursor starts far to the right in the menu bar.
        XCTAssertFalse(dodge.update(
            location: CGPoint(x: rect.maxX + 260, y: yMenu),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)

        // Frame 2: high-speed flick jumps straight past the 24pt halo directly
        // over the island's top bar. Because armedFromMenuBar is true, it still dodges.
        XCTAssertTrue(dodge.update(
            location: CGPoint(x: rect.maxX - 10, y: yMenu),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)
    }

    func testReleasingOptionBelowMenuBarRestoresIsland() {
        var dodge = IslandMenuBarDodge()
        let rect = externalCompact

        // Hold ⌥ on the lyric shelf (below the menu bar band): dodges immediately.
        XCTAssertTrue(dodge.update(
            location: CGPoint(x: rect.midX, y: external.frame.maxY - 50),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: true, buttonDown: false
        ).shouldDodge)

        // Release ⌥ without moving up into the menu bar: restores cleanly.
        XCTAssertFalse(dodge.update(
            location: CGPoint(x: rect.midX, y: external.frame.maxY - 50),
            on: external, compactRect: rect, expanded: false,
            autoDodgeEnabled: true, optionHeld: false, buttonDown: false
        ).shouldDodge)
    }
}
