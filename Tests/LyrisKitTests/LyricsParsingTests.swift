import XCTest
@testable import LyrisKit

final class LRCParserTests: XCTestCase {
    func testParsesTimestampsInOrder() {
        let document = LRCParser.parse(
            """
            [ti:Example]
            [ar:Someone]
            [00:12.50]Second
            [00:01.00]First
            [01:02.345]Third
            """,
            source: "test"
        )
        XCTAssertEqual(document.kind, .synced)
        XCTAssertEqual(document.lines.map(\.text), ["First", "Second", "Third"])
        XCTAssertEqual(document.lines[1].time, 12.5, accuracy: 0.001)
        XCTAssertEqual(document.lines[2].time, 62.345, accuracy: 0.001)
        XCTAssertEqual(document.lines.map(\.id), [0, 1, 2])
    }

    func testRepeatedTimestampsOnOneLineExpand() {
        let document = LRCParser.parse("[00:10.00][00:30.00]Chorus\n[00:20.00]Verse", source: "test")
        XCTAssertEqual(document.lines.map(\.text), ["Chorus", "Verse", "Chorus"])
        XCTAssertEqual(document.lines.map(\.time), [10, 20, 30])
    }

    func testOffsetTagShiftsEarlier() {
        let document = LRCParser.parse("[offset:+500]\n[00:10.00]Line", source: "test")
        XCTAssertEqual(document.lines[0].time, 9.5, accuracy: 0.001)
    }

    func testColonFractionAndMinuteOnlyForms() {
        XCTAssertEqual(LRCParser.timestamp("01:02:50") ?? -1, 62.5, accuracy: 0.001)
        XCTAssertEqual(LRCParser.timestamp("1:05") ?? -1, 65, accuracy: 0.001)
        XCTAssertNil(LRCParser.timestamp("ar:Artist"))
        XCTAssertNil(LRCParser.timestamp("00:75.00"))
    }

    func testBilingualLinesBecomeTranslations() {
        let document = LRCParser.parse(
            """
            [00:05.00]Hello
            [00:05.00]你好
            [00:09.00]World
            [00:09.00]世界
            """,
            source: "test"
        )
        XCTAssertEqual(document.lines.count, 2)
        XCTAssertEqual(document.lines[0].translation, "你好")
        XCTAssertEqual(document.lines[1].translation, "世界")
        XCTAssertTrue(document.hasTranslation)
    }

    func testEmptyLinesStayAsInterludes() {
        let document = LRCParser.parse("[00:01.00]A\n[00:05.00]\n[00:09.00]B", source: "test")
        XCTAssertEqual(document.lines.count, 3)
        XCTAssertTrue(document.lines[1].isInterlude)
    }

    func testEnhancedWordTagsAreStripped() {
        let document = LRCParser.parse("[00:01.00]<00:01.00>Hel<00:01.50>lo <00:02.00>there", source: "test")
        XCTAssertEqual(document.lines[0].text, "Hello there")
    }

    func testPlainTextBecomesUnsynced() {
        let document = LRCParser.parse("Line one\nLine two", source: "test")
        XCTAssertEqual(document.kind, .unsynced)
        XCTAssertEqual(document.lines.map(\.text), ["Line one", "Line two"])
    }

    func testSerializeRoundTrip() {
        let original = LyricsDocument(
            kind: .synced,
            lines: [
                LyricLine(id: 0, time: 1.5, text: "One", translation: "一"),
                LyricLine(id: 1, time: 65.25, text: "Two"),
            ],
            source: "test"
        )
        let text = LRCParser.serialize(original)
        XCTAssertEqual(text, "[00:01.50]One\n[00:01.50]一\n[01:05.25]Two")
        XCTAssertEqual(LRCParser.parse(text, source: "test").lines, original.lines)
    }
}

final class LyricsDocumentTests: XCTestCase {
    private let document = LyricsDocument(
        kind: .synced,
        lines: [
            LyricLine(id: 0, time: 5, text: "A"),
            LyricLine(id: 1, time: 10, text: "B"),
            LyricLine(id: 2, time: 20, text: "C"),
        ],
        source: "test"
    )

    func testActiveLine() {
        XCTAssertNil(document.activeLineIndex(at: 4.9))
        XCTAssertEqual(document.activeLineIndex(at: 5), 0)
        XCTAssertEqual(document.activeLineIndex(at: 9.99), 0)
        XCTAssertEqual(document.activeLineIndex(at: 10), 1)
        XCTAssertEqual(document.activeLineIndex(at: 500), 2)
    }

    func testLineProgress() {
        XCTAssertEqual(document.lineProgress(at: 15, trackDuration: 30), 0.5, accuracy: 0.001)
        XCTAssertEqual(document.lineProgress(at: 25, trackDuration: 30), 0.5, accuracy: 0.001)
        XCTAssertEqual(document.lineProgress(at: 1, trackDuration: 30), 0)
    }

    func testUnsyncedHasNoActiveLine() {
        var unsynced = document
        unsynced.kind = .unsynced
        XCTAssertNil(unsynced.activeLineIndex(at: 12))
    }
}

final class TextNormalizerTests: XCTestCase {
    func testMatchKeyIgnoresVersionsAndAccents() {
        XCTAssertEqual(
            TextNormalizer.matchKey("Here Comes the Sun - Remastered 2009"),
            TextNormalizer.matchKey("Here Comes The Sun")
        )
        XCTAssertEqual(TextNormalizer.matchKey("Déjà Vu (feat. Someone)"), "dejavu")
        XCTAssertEqual(TextNormalizer.matchKey("晴天（Live）"), "晴天")
        XCTAssertEqual(TextNormalizer.matchKey("Song ft. Guest"), "song")
    }

    func testKeepsMeaningfulDashSuffix() {
        XCTAssertNotEqual(
            TextNormalizer.matchKey("Part One - The Return"),
            TextNormalizer.matchKey("Part One")
        )
    }

    func testPrimaryTitleKeepsSpelling() {
        XCTAssertEqual(TextNormalizer.primaryTitle("Yesterday - Remastered 2009"), "Yesterday")
        XCTAssertEqual(TextNormalizer.primaryTitle("Song (Live) [Bonus]"), "Song")
        XCTAssertEqual(TextNormalizer.primaryTitle("(Untitled)"), "(Untitled)")
    }

    func testPrimaryArtist() {
        XCTAssertEqual(TextNormalizer.primaryArtist("Daft Punk, Pharrell Williams"), "Daft Punk")
        XCTAssertEqual(TextNormalizer.primaryArtist("Simon & Garfunkel"), "Simon")
        XCTAssertEqual(TextNormalizer.primaryArtist("周杰伦"), "周杰伦")
    }
}

final class LyricsMatcherTests: XCTestCase {
    private let track = Track(
        id: "spotify:track:1",
        title: "Blinding Lights",
        artist: "The Weeknd",
        album: "After Hours",
        duration: 200
    )

    func testPrefersCloseDurationAndSyncedLyrics() {
        let candidates = [
            LyricsCandidate(title: "Blinding Lights", artist: "The Weeknd", album: "X", duration: 203, hasSyncedLyrics: false),
            LyricsCandidate(title: "Blinding Lights", artist: "The Weeknd", album: "After Hours", duration: 200, hasSyncedLyrics: true),
        ]
        XCTAssertEqual(LyricsMatcher.bestIndex(candidates, for: track), 1)
    }

    func testRejectsDifferentRecording() {
        let candidates = [
            LyricsCandidate(title: "Blinding Lights", artist: "The Weeknd", album: "", duration: 260, hasSyncedLyrics: true),
            LyricsCandidate(title: "Save Your Tears", artist: "The Weeknd", album: "", duration: 200, hasSyncedLyrics: true),
        ]
        XCTAssertNil(LyricsMatcher.bestIndex(candidates, for: track))
    }

    func testArtistMismatchNeedsExactLength() {
        let cover = LyricsCandidate(title: "Blinding Lights", artist: "Cover Band", album: "", duration: 203, hasSyncedLyrics: true)
        XCTAssertNil(LyricsMatcher.bestIndex([cover], for: track))
        let sameLength = LyricsCandidate(title: "Blinding Lights", artist: "威肯", album: "", duration: 200.4, hasSyncedLyrics: true)
        XCTAssertEqual(LyricsMatcher.bestIndex([sameLength], for: track), 0)
    }
}
