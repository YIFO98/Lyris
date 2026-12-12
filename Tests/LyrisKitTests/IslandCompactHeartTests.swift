#if canImport(CoreGraphics)
import CoreGraphics
#endif
import XCTest
@testable import LyrisKit

final class IslandCompactHeartTests: XCTestCase {
    func testAllCasesAndRawValues() {
        XCTAssertEqual(
            IslandCompactHeartStyle.allCases,
            [.besideBars, .coverBadge, .titleDot, .off]
        )
        XCTAssertEqual(IslandCompactHeartStyle.besideBars.rawValue, "besideBars")
        XCTAssertEqual(IslandCompactHeartStyle.coverBadge.rawValue, "coverBadge")
        XCTAssertEqual(IslandCompactHeartStyle.titleDot.rawValue, "titleDot")
        XCTAssertEqual(IslandCompactHeartStyle.off.rawValue, "off")
        for style in IslandCompactHeartStyle.allCases {
            XCTAssertEqual(style.id, style)
        }
    }

    func testCodableRoundTripAndBackwardCompatibility() throws {
        struct LegacySnapshot: Codable, Equatable {
            var islandCompactHeart: IslandCompactHeartStyle?
        }

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for style in IslandCompactHeartStyle.allCases {
            let encoded = try encoder.encode(style)
            let decoded = try decoder.decode(IslandCompactHeartStyle.self, from: encoded)
            XCTAssertEqual(decoded, style)

            let snapshotData = try encoder.encode(LegacySnapshot(islandCompactHeart: style))
            let snapshotDecoded = try decoder.decode(LegacySnapshot.self, from: snapshotData)
            XCTAssertEqual(snapshotDecoded.islandCompactHeart, style)
        }

        let olderBackupWithoutField = Data("{}".utf8)
        let decodedOlder = try decoder.decode(LegacySnapshot.self, from: olderBackupWithoutField)
        XCTAssertNil(decodedOlder.islandCompactHeart)

        XCTAssertThrowsError(try decoder.decode(IslandCompactHeartStyle.self, from: Data(#""unknownStyle""#.utf8)))
    }

    func testTitleDotFallsBackToBesideBarsOnNotchedDisplaysOnly() {
        let notched = DisplayDescriptor(
            id: 1,
            name: "Built-in Retina Display",
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
            notch: CGSize(width: 185, height: 32),
            isBuiltIn: true,
            hasMenuBar: true
        )
        let external = DisplayDescriptor(
            id: 2,
            name: "Studio Display",
            frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415),
            notch: nil,
            isBuiltIn: false,
            hasMenuBar: false
        )

        XCTAssertFalse(IslandLayout.namesSong(on: notched))
        XCTAssertTrue(IslandLayout.namesSong(on: external))

        XCTAssertEqual(IslandCompactHeartStyle.titleDot.resolved(namesSongInTopBar: false), .besideBars)
        XCTAssertEqual(IslandCompactHeartStyle.titleDot.resolved(namesSongInTopBar: true), .titleDot)

        for other in [IslandCompactHeartStyle.besideBars, .coverBadge, .off] {
            XCTAssertEqual(other.resolved(namesSongInTopBar: false), other)
            XCTAssertEqual(other.resolved(namesSongInTopBar: true), other)
        }
    }

    func testBesideBarsSpacingTightensInsideMinimumWing() {
        // Wide wing (>= 48pt): full visual spacing.
        XCTAssertEqual(IslandLayout.compactBesideBarsSpacing(wingWidth: 72, interactive: false), 6)
        XCTAssertEqual(IslandLayout.compactBesideBarsSpacing(wingWidth: 72, interactive: true), 3)
        XCTAssertEqual(IslandLayout.compactBesideBarsSpacing(wingWidth: 48, interactive: false), 6)

        // Narrowest wing (< 48pt, down to minimumWingWidth = 36pt): tightened so
        // 10.5pt heart (~12pt, or ~18pt with 3pt horizontal button padding) + spacing + 16pt bars <= 36pt.
        let narrowHoverSpacing = IslandLayout.compactBesideBarsSpacing(wingWidth: IslandLayout.minimumWingWidth, interactive: false)
        let narrowClickSpacing = IslandLayout.compactBesideBarsSpacing(wingWidth: IslandLayout.minimumWingWidth, interactive: true)
        XCTAssertEqual(narrowHoverSpacing, 3)
        XCTAssertEqual(narrowClickSpacing, 0)
        XCTAssertLessThanOrEqual(12 + narrowHoverSpacing + 16, IslandLayout.minimumWingWidth)
        XCTAssertLessThanOrEqual(18 + narrowClickSpacing + 16, IslandLayout.minimumWingWidth)
    }
}
