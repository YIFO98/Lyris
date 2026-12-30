import XCTest
@testable import LyrisKit

final class CreditRankingTests: XCTestCase {
    private func item(_ title: String, _ artist: String, seconds: Double = 211) -> Track {
        Track(id: "fixture", title: title, artist: artist, album: "Crossing", duration: seconds)
    }

    private func row(_ title: String, _ artist: String, seconds: Double = 211, album: String = "Crossing") -> LyricsCandidate {
        LyricsCandidate(title: title, artist: artist, album: album, duration: seconds, hasSyncedLyrics: true)
    }

    func testGuestIdentityAcrossFieldsAndDelimiters() {
        let title = "Beacon (feat. Iris, Reed, Live at North Hall, 2024, JP Ver.)"
        XCTAssertEqual(TextNormalizer.recordingCreditNames(title: title, artist: "Road feat. Iris"), ["Road", "Iris", "Reed"])
        XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Beacon ft. Iris", artist: "Road"), ["iris"])
        XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Beacon", artist: "Road (feat. Iris)"), ["iris"])
        XCTAssertFalse(TextNormalizer.hasConflictingCredits(
            title: title, artist: "Road", otherTitle: "Beacon", otherArtist: "Reed & Iris & Road"
        ))
        XCTAssertTrue(TextNormalizer.hasConflictingCredits(
            title: title, artist: "Road", otherTitle: "Beacon", otherArtist: "Road feat. Nora & Reed"
        ))
        XCTAssertEqual(TextNormalizer.fullArtistCreditKeys("10,000 Maniacs"), ["10000maniacs"])
        XCTAssertEqual(TextNormalizer.fullArtistCreditKeys("AC/DC, K/DA"), ["acdc", "kda"])
        XCTAssertNil(LyricsMatcher.bestIndex([row("Go", "10")], for: item("Go", "10,000 Maniacs")))
    }

    func testExplicitGuestConflictCannotWinOnAlbumOrDuration() {
        let wanted = item("Beacon", "Road feat. Iris")
        let wrong = row("Beacon (ft. Nora)", "Road")
        let right = row("Beacon (feat. Iris)", "Road", seconds: 212.1, album: "")
        XCTAssertNil(LyricsMatcher.score(wrong, for: wanted))
        XCTAssertEqual(LyricsMatcher.bestIndex([wrong, right], for: wanted), 1)
        XCTAssertEqual(LyricsMatcher.bestIndex([right, wrong], for: wanted), 0)
        for credit in ["Iris", "Road", "Iris & Road"] {
            XCTAssertEqual(LyricsMatcher.bestIndex([row("Beacon", credit)], for: wanted), 0)
        }
    }

    func testRegionalAndOriginalNamesAreTwoSeparateCredits() {
        let wanted = item("灯塔 (feat. 艾瑞丝)", "山路")
        let original = "Road feat. Iris"
        for (lead, guest, other) in [("山路", "艾瑞丝", "诺拉"), ("Road", "Iris", "Nora")] {
            let wrong = row("灯塔", "\(lead) feat. \(other)")
            let right = row("灯塔", "\(lead) feat. \(guest)")
            XCTAssertNil(LyricsMatcher.bestIndex([wrong], for: wanted, alternateArtist: original))
            XCTAssertEqual(LyricsMatcher.bestIndex([wrong, right], for: wanted, alternateArtist: original), 1)
        }
        let wrongEdition = row("灯塔 (Live)", original)
        XCTAssertNil(LyricsMatcher.bestIndex([wrongEdition], for: wanted, alternateArtist: original))
    }

    func testCatalogChoosesTheCompleteCreditBeforeLookingUpAnID() {
        let wanted = item("Beacon", "Road feat. Iris")
        let wrong = ITunesAliasResolver.Song(id: 1, title: "Beacon", artist: "Road feat. Nora", album: "", duration: 211)
        let partial = ITunesAliasResolver.Song(id: 2, title: "Beacon", artist: "Road", album: "", duration: 211)
        let right = ITunesAliasResolver.Song(id: 3, title: "Beacon (feat. Iris)", artist: "Road", album: "", duration: 212)
        XCTAssertNil(ITunesAliasResolver.match(wanted, among: [wrong]))
        XCTAssertEqual(ITunesAliasResolver.match(wanted, among: [wrong, partial, right])?.id, right.id)
        let reversed = ITunesAliasResolver.Song(id: 4, title: "Beacon", artist: "Iris & Road", album: "", duration: 211)
        XCTAssertEqual(ITunesAliasResolver.match(wanted, among: [wrong, reversed])?.id, reversed.id)
    }

    func testCommaSeparatedLiveVenueAndDateKeepIdentity() {
        let first = item("Beacon (Live, Oslo, May 12, 2024)", "Road")
        let alternate = item("Beacon (Live in Oslo May 12 2024)", "Road")
        XCTAssertEqual(first.editionStorageKey, alternate.editionStorageKey)
        for label in ["Live, Oslo, May 13, 2024", "Live, Rome, May 12, 2024"] {
            let title = "Beacon (\(label))"
            XCTAssertNotEqual(first.editionStorageKey, item(title, "Road").editionStorageKey)
            XCTAssertNil(LyricsMatcher.bestIndex([row(title, "Road")], for: first))
        }
        XCTAssertEqual(
            MusicLibraryMatcher.recordingQualifiers(forTitle: "Beacon (Live, Oslo, JP Ver., feat. Iris)"),
            ["live", "live:oslo", "lang:ja"]
        )
    }

    func testPlainSelfTitledSingleCanRecoverWhenDurationArrives() {
        let candidate = LyricsCandidate(title: "Beacon", artist: "Road", album: "Beacon", duration: 211, hasSyncedLyrics: false)
        var track = Track(id: "fixture", title: "Beacon", artist: "Road", album: "Beacon", duration: 0)
        XCTAssertNil(LyricsMatcher.bestIndex([candidate], for: track))
        track.duration = 211
        XCTAssertEqual(LyricsMatcher.bestIndex([candidate], for: track), 0)
    }
}
