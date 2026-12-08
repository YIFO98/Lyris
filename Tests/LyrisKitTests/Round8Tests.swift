import XCTest
@testable import LyrisKit

final class EdgeSnapTests: XCTestCase {
    private let visible = CGRect(x: 0, y: 0, width: 1920, height: 1050)

    func testFarFromEverythingStaysPut() {
        let card = CGRect(x: 300, y: 300, width: 336, height: 122)
        XCTAssertEqual(EdgeSnap.offset(for: card, in: visible), .zero)
    }

    func testNearTheTopRightCornerSnapsBothWays() {
        // 10 from the right edge and 16 below the top: both within reach.
        let card = CGRect(x: 1920 - 336 - 10, y: 1050 - 122 - 16, width: 336, height: 122)
        let move = EdgeSnap.offset(for: card, in: visible)
        XCTAssertEqual(move.width, -2)
        XCTAssertEqual(move.height, 4)
        let placed = card.offsetBy(dx: move.width, dy: move.height)
        XCTAssertEqual(visible.maxX - placed.maxX, EdgeSnap.gap)
        XCTAssertEqual(visible.maxY - placed.maxY, EdgeSnap.gap)
    }

    func testSnappedPanelSurvivesTheLayoutClamp() {
        let display = DisplayDescriptor(id: 1, name: "External", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visibleFrame: visible, notch: nil, isBuiltIn: false, hasMenuBar: true)
        let card = CGRect(x: 1920 - 336 - 20, y: 400, width: 336, height: 122)
        let snapped = card.offsetBy(dx: EdgeSnap.offset(for: card, in: visible).width, dy: 0)
        let placement = FloatingLayout.placement(for: snapped, style: .card, on: display)
        let again = FloatingLayout.frame(size: snapped.size, placement: placement, on: display, defaultCenter: .zero)
        XCTAssertEqual(again.maxX, snapped.maxX, accuracy: 1)
    }

    func testCentersLeftToRightWhenClose() {
        let bar = CGRect(x: 960 - 380 + 11, y: 100, width: 760, height: 120)
        let move = EdgeSnap.offset(for: bar, in: visible)
        XCTAssertEqual(move.width, -11)
        XCTAssertEqual(bar.offsetBy(dx: move.width, dy: 0).midX, visible.midX)
    }

    func testBottomEdgeAboveTheDockOnASecondScreen() {
        let screen = CGRect(x: -1512, y: 80, width: 1512, height: 870)
        let card = CGRect(x: -1200, y: 80 + 15, width: 336, height: 122)
        let move = EdgeSnap.offset(for: card, in: screen)
        XCTAssertEqual(move.height, -3)
        XCTAssertEqual(move.width, 0)
    }

    func testPicksTheNearestTarget() {
        // A narrow screen where the left edge and the center are both near.
        let narrow = CGRect(x: 0, y: 0, width: 380, height: 800)
        let card = CGRect(x: 4, y: 300, width: 336, height: 122)
        // Left edge wants +8, center wants +18: the left edge wins.
        XCTAssertEqual(EdgeSnap.offset(for: card, in: narrow).width, 8)
    }
}

final class GlassLevelTests: XCTestCase {
    func testClearestFadesTheGlassItself() {
        let level = GlassLevel(0)
        XCTAssertEqual(level.layerOpacity, 0.15, accuracy: 0.001)
        XCTAssertEqual(level.tintOpacity, 0)
    }

    func testOldDefaultIsALightVeilWithoutTint() {
        // 0.25 was the saved default before round 8.
        let level = GlassLevel(0.25)
        XCTAssertEqual(level.layerOpacity, 0.45, accuracy: 0.02)
        XCTAssertEqual(level.tintOpacity, 0)
    }

    func testRightEndIsSolidGlassWithATint() {
        let level = GlassLevel(1)
        XCTAssertEqual(level.layerOpacity, 1)
        XCTAssertEqual(level.tintOpacity, 0.45, accuracy: 0.001)
    }

    func testNeverGetsClearerWhileSliding() {
        var previous = GlassLevel(0)
        for step in 1...100 {
            let level = GlassLevel(Double(step) / 100)
            XCTAssertGreaterThanOrEqual(level.layerOpacity, previous.layerOpacity - 0.0001)
            XCTAssertGreaterThanOrEqual(level.tintOpacity, previous.tintOpacity - 0.0001)
            previous = level
        }
    }

    func testFrostLevelSpansAllMaterials() {
        XCTAssertEqual(FrostLevel(0).materialStep, 0)
        XCTAssertEqual(FrostLevel(1).materialStep, 4)
        XCTAssertEqual(FrostLevel(0).opacity, 0.5)
        XCTAssertEqual(FrostLevel(1).opacity, 1)
    }
}

final class MusicUpNextTests: XCTestCase {
    func testParsesNextTracksOfThePlaylist() {
        let sep = "\u{1F}"
        let text = [
            "晴天\(sep)周杰倫\(sep)269.5\(sep)5",
            "Radio Song\(sep)\(sep)0\(sep)6",
            "\(sep)nobody\(sep)100\(sep)7",
            "broken line",
        ].joined(separator: "\n")
        let items = MusicUpNextOutput.parse(text)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0], UpNextItem(id: "music-index:5", title: "晴天", artist: "周杰倫", duration: 269.5, playlistIndex: 5))
        XCTAssertNil(items[1].duration)
        XCTAssertEqual(items[1].playlistIndex, 6)
    }

    func testCommaDecimalsFromOtherLocales() {
        let sep = "\u{1F}"
        XCTAssertEqual(MusicUpNextOutput.parse("A\(sep)B\(sep)200,25\(sep)2").first?.duration, 200.25)
    }
}
