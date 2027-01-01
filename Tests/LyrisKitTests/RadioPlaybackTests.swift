import XCTest
@testable import LyrisKit

final class RadioPlaybackTests: XCTestCase {
    private func track(
        _ title: String = "Sky", artist: String = "Arden", album: String = "Lake",
        duration: TimeInterval = 180, id: String = "music:STATION"
    ) -> Track {
        Track(id: id, title: title, artist: artist, album: album, duration: duration)
    }

    func testRadioIDDoesNotOverrideAnyKnownRecordingConflict() {
        let first = track()
        for next in [track("Rain"), track(artist: "Other"), track(duration: 210), track("Sky (Live)")] {
            XCTAssertFalse(MusicLibraryMatcher.isSamePlayingSong(first, as: next))
        }
        XCTAssertFalse(MusicLibraryMatcher.isSamePlayingSong(
            track("Sky (feat. Pine)"), as: track("Sky (feat. Moss)")
        ))
        XCTAssertFalse(MusicLibraryMatcher.isSamePlayingSong(first, as: nil))
        XCTAssertFalse(MusicLibraryMatcher.isSamePlayingSong(first, as: track(id: "spotify:track:STATION")))
    }

    func testMetadataCompletionAndLibraryMaterializationPreserveRecording() {
        let first = track()
        for next in [track(artist: "", album: "", duration: 0), track("", album: ""),
                     track(duration: 180.55), track(album: "Lake Deluxe", duration: 181, id: "music:LIBRARY")] {
            XCTAssertTrue(MusicLibraryMatcher.isSamePlayingSong(first, as: next))
            XCTAssertTrue(MusicLibraryMatcher.isSamePlayingSong(next, as: first))
        }
        XCTAssertFalse(MusicLibraryMatcher.isSamePlayingSong(
            first, as: track("Sky (Live)", id: "music:LIBRARY")
        ))
    }

    func testRadioHistoryKeepsQualifiedRowsAndOnlyForgetsThePlayingSong() {
        var history = PlayHistory()
        let songs = [track(), track("Rain"), track("Sky (Live)"), track(artist: "Other")]
        for song in songs { history.record(song) }
        XCTAssertEqual(history.items.map(\.title), ["Sky", "Rain", "Sky (Live)", "Sky"])
        XCTAssertEqual(Set(history.items.map(\.id)).count, 4)
        XCTAssertTrue(history.items.allSatisfy { !$0.isPlayable && $0.uri == nil && $0.playlistIndex == nil })
        history.forget(track(duration: 180.2))
        XCTAssertEqual(history.items.map(\.title), ["Rain", "Sky (Live)", "Sky"])
        XCTAssertEqual(history.items.last?.artist, "Other")
        history.forget(track("Rain", id: "music:LIBRARY"))
        XCTAssertEqual(history.items.map(\.title), ["Sky (Live)", "Sky"])
    }

    func testSpotifyQueueIdentityRemainsURIOnly() {
        let song = track(id: "spotify:track:one")
        let updated = track("Other title", id: song.id)
        var history = PlayHistory()
        history.record(song)
        history.record(updated)
        XCTAssertEqual(history.items.map(\.id), ["earlier:spotify:track:one"])
        XCTAssertEqual(history.items.first?.uri, song.id)
        XCTAssertTrue(MusicLibraryMatcher.isSamePlayingSong(song, as: updated))
        XCTAssertFalse(MusicLibraryMatcher.isSamePlayingSong(song, as: track(id: "spotify:track:two")))
    }
}
