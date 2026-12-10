import XCTest
@testable import LyrisKit

final class CardGeometryTests: XCTestCase {
    private func content(_ width: CGFloat, _ height: CGFloat) -> CGSize { CGSize(width: width, height: height) }

    func testDefaultSizeIsTheCardAsItWas() {
        // 376 × 136 with a 6-point margin: the fixed card before resizing.
        let size = CardGeometry.contentSize(forPanel: CardGeometry.defaultPanelSize)
        XCTAssertEqual(size, content(364, 124))
        XCTAssertEqual(CardGeometry.form(forContent: size), .compact)
        XCTAssertFalse(CardGeometry.showsInlineQueue(forPanel: CardGeometry.defaultPanelSize))
    }

    func testFormFollowsTheHeight() {
        XCTAssertEqual(CardGeometry.form(forContent: content(340, 52)), .strip)
        XCTAssertEqual(CardGeometry.form(forContent: content(340, 99)), .strip)
        XCTAssertEqual(CardGeometry.form(forContent: content(340, 100)), .compact)
        XCTAssertEqual(CardGeometry.form(forContent: content(340, 149)), .compact)
        XCTAssertEqual(CardGeometry.form(forContent: content(340, 150)), .stacked)
        XCTAssertEqual(CardGeometry.form(forContent: content(340, 219)), .stacked)
        XCTAssertEqual(CardGeometry.form(forContent: content(340, 220)), .cover)
        // Width alone never changes the form.
        XCTAssertEqual(CardGeometry.form(forContent: content(700, 124)), .compact)
        // The smallest card is a strip.
        let smallest = CardGeometry.contentSize(forPanel: CardGeometry.minimumPanelSize)
        XCTAssertEqual(CardGeometry.form(forContent: smallest), .strip)
    }

    func testSizeIsKeptWithinLimits() {
        XCTAssertEqual(CardGeometry.clampedPanelSize(CGSize(width: 10, height: 10)), CardGeometry.minimumPanelSize)
        XCTAssertEqual(CardGeometry.clampedPanelSize(CGSize(width: 5000, height: 5000)), CardGeometry.maximumPanelSize)
        XCTAssertEqual(CardGeometry.clampedPanelSize(CGSize(width: 400.4, height: 300.6)), CGSize(width: 400, height: 301))
    }

    func testSquareCardIsMostlyCover() {
        // About square: the cover takes what the lines leave; no queue.
        let layout = CardGeometry.coverLayout(forContent: content(320, 320))
        XCTAssertEqual(layout.bannerHeight, 320 - 20 - CardGeometry.coverTextHeight - CardGeometry.coverSpacing)
        XCTAssertFalse(layout.showsQueue)
    }

    func testTallCardAddsTheQueueUnderTheLines() {
        // Pulled down: the banner stops at a square and the rest is queue.
        let size = content(320, 600)
        let layout = CardGeometry.coverLayout(forContent: size)
        XCTAssertEqual(layout.bannerHeight, 300)
        XCTAssertTrue(layout.showsQueue)
        let used = CardGeometry.coverPadding * 2 + layout.bannerHeight + CardGeometry.coverSpacing
            + CardGeometry.coverTextHeight + CardGeometry.coverSpacing + layout.queueHeight
        XCTAssertEqual(used, size.height)
        XCTAssertTrue(CardGeometry.showsInlineQueue(forPanel: CGSize(width: 332, height: 612)))

        // Just short of room for the queue: the space is not left empty
        // under the lines; the banner is simply as tall as it can be.
        let almost = CardGeometry.coverLayout(forContent: content(320, 480))
        XCTAssertFalse(almost.showsQueue)
        XCTAssertEqual(almost.bannerHeight, 300)
    }

    func testQueueSwitchedOnSharesTheHeightWithTheBanner() {
        // Wide and tall, as in the reference. Without the queue the banner
        // takes everything above the lines.
        let size = content(600, 560)
        let plain = CardGeometry.coverLayout(forContent: size)
        XCTAssertFalse(plain.showsQueue)
        XCTAssertEqual(plain.bannerHeight, 440)
        // Switched on: banner, lines and queue all inside the card.
        let layout = CardGeometry.coverLayout(forContent: size, queueRequested: true)
        XCTAssertTrue(layout.showsQueue)
        XCTAssertGreaterThanOrEqual(layout.queueHeight, CardGeometry.inlineQueueMinimumHeight)
        XCTAssertGreaterThanOrEqual(layout.bannerHeight, CardGeometry.minimumBannerHeight)
        let used = CardGeometry.coverPadding * 2 + layout.bannerHeight + CardGeometry.coverSpacing
            + CardGeometry.coverTextHeight + CardGeometry.coverSpacing + layout.queueHeight
        XCTAssertEqual(used, size.height)
        XCTAssertTrue(CardGeometry.showsInlineQueue(forPanel: CGSize(width: 612, height: 572), queueRequested: true))
        XCTAssertFalse(CardGeometry.showsInlineQueue(forPanel: CGSize(width: 612, height: 572)))

        // Too low for both: the queue opens beside the card as before.
        XCTAssertFalse(CardGeometry.coverLayout(forContent: content(320, 260), queueRequested: true).showsQueue)
        XCTAssertFalse(CardGeometry.showsInlineQueue(forPanel: CardGeometry.defaultPanelSize, queueRequested: true))
    }

    func testDraggingAnEdgeKeepsTheOppositeOneInPlace() {
        let frame = CGRect(x: 100, y: 200, width: 376, height: 136)
        // Right edge out by 50.
        var result = CardGeometry.resized(frame, edges: .right, by: CGSize(width: 50, height: 9))
        XCTAssertEqual(result, CGRect(x: 100, y: 200, width: 426, height: 136))
        // Left edge out by 50: the right edge stays at 476.
        result = CardGeometry.resized(frame, edges: .left, by: CGSize(width: -50, height: 0))
        XCTAssertEqual(result.maxX, 476)
        XCTAssertEqual(result.width, 426)
        // Bottom edge down by 100 (y up): the top edge stays at 336.
        result = CardGeometry.resized(frame, edges: .bottom, by: CGSize(width: 0, height: -100))
        XCTAssertEqual(result.maxY, 336)
        XCTAssertEqual(result.height, 236)
        // The bottom-right corner moves both.
        result = CardGeometry.resized(frame, edges: [.bottom, .right], by: CGSize(width: 24, height: -64))
        XCTAssertEqual(result, CGRect(x: 100, y: 136, width: 400, height: 200))
        // The top-left corner too.
        result = CardGeometry.resized(frame, edges: [.top, .left], by: CGSize(width: -24, height: 64))
        XCTAssertEqual(result, CGRect(x: 76, y: 200, width: 400, height: 200))
    }

    func testDraggingStopsAtTheLimits() {
        let frame = CGRect(x: 100, y: 200, width: 376, height: 136)
        let least = CardGeometry.minimumPanelSize, most = CardGeometry.maximumPanelSize
        // Pushed far past the smallest size: the anchored edges hold.
        var result = CardGeometry.resized(frame, edges: [.left, .bottom], by: CGSize(width: 2000, height: 2000))
        XCTAssertEqual(result.size, least)
        XCTAssertEqual(result.maxX, frame.maxX)
        XCTAssertEqual(result.maxY, frame.maxY)
        result = CardGeometry.resized(frame, edges: [.right, .top], by: CGSize(width: 5000, height: 5000))
        XCTAssertEqual(result.size, most)
        XCTAssertEqual(result.origin, frame.origin)
    }

    func testDraggingStaysOnTheScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let frame = CGRect(x: 1000, y: 700, width: 376, height: 136)
        // Right edge dragged past the screen's edge stops at it.
        var result = CardGeometry.resized(frame, edges: .right, by: CGSize(width: 400, height: 0), in: screen)
        XCTAssertEqual(result.maxX, screen.maxX)
        // Bottom edge dragged below the screen stops at its bottom.
        result = CardGeometry.resized(frame, edges: .bottom, by: CGSize(width: 0, height: -2000), in: screen)
        XCTAssertEqual(result.minY, max(screen.minY, frame.maxY - CardGeometry.maximumPanelSize.height))
        XCTAssertEqual(result.maxY, frame.maxY)
    }
}
