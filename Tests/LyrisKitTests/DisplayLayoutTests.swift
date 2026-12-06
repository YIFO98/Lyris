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

    func testAutomaticPrefersNotchedDisplay() {
        let chosen = DisplayResolver.display(for: .automatic, among: [external, builtIn])
        XCTAssertEqual(chosen?.id, 1)
    }

    func testAutomaticFallsBackToMenuBarDisplayInClamshell() {
        let chosen = DisplayResolver.display(for: .automatic, among: [external])
        XCTAssertEqual(chosen?.id, 2)
    }

    func testSpecificDisplayByIDThenName() {
        XCTAssertEqual(
            DisplayResolver.display(for: .specific(id: 2, name: "LG UltraFine"), among: [external, builtIn])?.id,
            2
        )
        var reconnected = external
        reconnected.id = 9
        XCTAssertEqual(
            DisplayResolver.display(for: .specific(id: 2, name: "LG UltraFine"), among: [reconnected, builtIn])?.id,
            9
        )
        XCTAssertEqual(
            DisplayResolver.display(for: .specific(id: 7, name: "Gone"), among: [external, builtIn])?.id,
            1
        )
    }

    func testDisplayContainingRect() {
        let rect = CGRect(x: -400, y: 300, width: 600, height: 100)
        XCTAssertEqual(DisplayResolver.display(containing: rect, among: [external, builtIn])?.id, 1)
    }

    func testAutomaticPresentation() {
        XCTAssertEqual(DisplayResolver.presentation(for: .automatic, on: builtIn), .island)
        XCTAssertEqual(DisplayResolver.presentation(for: .automatic, on: external), .floating)
        XCTAssertEqual(DisplayResolver.presentation(for: .island, on: external), .island)
        XCTAssertEqual(DisplayResolver.presentation(for: .floating, on: nil), .hidden)
    }

    func testIslandHangsFromNotchedTopEdge() {
        let compact = IslandLayout.islandRect(on: builtIn, expanded: false)
        XCTAssertEqual(compact.maxY, builtIn.frame.maxY)
        XCTAssertEqual(compact.midX, builtIn.frame.midX)
        XCTAssertEqual(compact.width, 185 + IslandLayout.wingWidth * 2)
        let panel = IslandLayout.panelFrame(on: builtIn)
        XCTAssertEqual(panel.maxY, builtIn.frame.maxY)
        XCTAssertTrue(panel.contains(IslandLayout.islandRect(on: builtIn, expanded: true)))
    }

    func testIslandOnExternalSitsBelowMenuBar() {
        let compact = IslandLayout.islandRect(on: external, expanded: false)
        XCTAssertEqual(compact.maxY, external.visibleFrame.maxY - IslandLayout.externalTopGap)
        XCTAssertEqual(compact.size, IslandLayout.externalCompactSize)
    }

    func testFloatingDefaultsToPreferredDisplay() {
        let frame = FloatingLayout.frame(for: nil, displays: [external, builtIn], fallback: builtIn)
        XCTAssertTrue(builtIn.visibleFrame.contains(frame))
        XCTAssertEqual(frame.width, FloatingLayout.defaultWidth)
    }

    func testFloatingPlacementRoundTripsAcrossDisplays() {
        let original = CGRect(x: 1800, y: 900, width: 700, height: FloatingLayout.height)
        let placement = FloatingLayout.placement(for: original, on: external)
        let restored = FloatingLayout.frame(for: placement, displays: [builtIn, external], fallback: builtIn)
        XCTAssertEqual(restored.midX, original.midX, accuracy: 1)
        XCTAssertEqual(restored.midY, original.midY, accuracy: 1)
        XCTAssertEqual(restored.width, 700, accuracy: 0.5)
    }

    func testFloatingFallsBackWhenDisplayDisconnects() {
        let placement = FloatingLayout.placement(
            for: CGRect(x: 1800, y: 900, width: 700, height: FloatingLayout.height),
            on: external
        )
        let restored = FloatingLayout.frame(for: placement, displays: [builtIn], fallback: builtIn)
        XCTAssertTrue(builtIn.visibleFrame.contains(restored))
    }

    func testFloatingWidthClampsToSmallDisplay() {
        let small = DisplayDescriptor(
            id: 5,
            name: "Portrait",
            frame: CGRect(x: 3000, y: 0, width: 600, height: 1000),
            visibleFrame: CGRect(x: 3000, y: 0, width: 600, height: 975),
            notch: nil,
            isBuiltIn: false,
            hasMenuBar: false
        )
        let placement = FloatingPlacement(
            displayID: 5,
            displayName: "Portrait",
            relativeCenterX: 0.5,
            relativeCenterY: 0.5,
            width: 1200
        )
        let frame = FloatingLayout.frame(for: placement, displays: [small], fallback: small)
        XCTAssertLessThanOrEqual(frame.width, 600 - 16)
        XCTAssertTrue(small.visibleFrame.contains(frame))
    }

    func testPreferenceCodableRoundTrip() throws {
        let value = DisplayPreference.specific(id: 3, name: "Studio Display")
        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(DisplayPreference.self, from: data), value)
    }
}
