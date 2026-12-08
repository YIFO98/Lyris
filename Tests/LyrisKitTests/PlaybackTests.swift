import XCTest
@testable import LyrisKit

final class PlaybackClockTests: XCTestCase {
    private func snapshot(
        id: String = "a",
        state: PlayerState = .playing,
        position: TimeInterval,
        duration: TimeInterval = 300
    ) -> PlayerSnapshot {
        PlayerSnapshot(
            track: Track(id: id, title: "T", artist: "A", album: "", duration: duration),
            state: state,
            position: position
        )
    }

    func testExtrapolatesWhilePlaying() {
        var clock = PlaybackClock()
        clock.apply(snapshot(position: 10), at: 100)
        XCTAssertEqual(clock.position(at: 102.5), 12.5, accuracy: 0.001)
    }

    func testFreezesWhenPaused() {
        var clock = PlaybackClock()
        clock.apply(snapshot(state: .paused, position: 10), at: 100)
        XCTAssertEqual(clock.position(at: 150), 10, accuracy: 0.001)
    }

    func testSmallJitterDoesNotMoveAnchor() {
        var clock = PlaybackClock()
        clock.apply(snapshot(position: 10), at: 100)
        clock.apply(snapshot(position: 10.8), at: 101) // projected 11.0
        XCTAssertEqual(clock.position(at: 101), 11, accuracy: 0.001)
    }

    func testLargeDriftReanchors() {
        var clock = PlaybackClock()
        clock.apply(snapshot(position: 10), at: 100)
        clock.apply(snapshot(position: 40), at: 101) // user seeked in Spotify
        XCTAssertEqual(clock.position(at: 101), 40, accuracy: 0.001)
    }

    func testFrozenReadingKeepsExtrapolating() {
        var clock = PlaybackClock()
        clock.apply(snapshot(position: 10), at: 100)
        clock.apply(snapshot(position: 11), at: 101)
        clock.apply(snapshot(position: 11), at: 102)
        clock.apply(snapshot(position: 11), at: 103)
        XCTAssertEqual(clock.position(at: 103), 13, accuracy: 0.001)
    }

    func testNewTrackResets() {
        var clock = PlaybackClock()
        clock.apply(snapshot(position: 100), at: 100)
        clock.apply(snapshot(id: "b", position: 0.5), at: 101)
        XCTAssertEqual(clock.trackID, "b")
        XCTAssertEqual(clock.position(at: 101), 0.5, accuracy: 0.001)
    }

    func testSeekIgnoresStaleReadings() {
        var clock = PlaybackClock()
        clock.apply(snapshot(position: 10), at: 100)
        clock.seek(to: 60, at: 101)
        // A reading taken before Spotify applied the seek.
        clock.apply(snapshot(position: 11.2), at: 101.3)
        XCTAssertEqual(clock.position(at: 101.5), 60.5, accuracy: 0.001)
        // After the settle time, readings count again.
        clock.apply(snapshot(position: 80), at: 103)
        XCTAssertEqual(clock.position(at: 103), 80, accuracy: 0.001)
    }

    func testPauseCommandHoldsUntilPlayerAgrees() {
        var clock = PlaybackClock()
        clock.apply(snapshot(position: 10), at: 100)
        clock.setPlaying(false, at: 102)
        clock.apply(snapshot(state: .playing, position: 12.1), at: 102.2)
        XCTAssertFalse(clock.isPlaying)
        XCTAssertEqual(clock.position(at: 105), 12, accuracy: 0.001)
    }

    func testClampsToDuration() {
        var clock = PlaybackClock()
        clock.apply(snapshot(position: 295, duration: 300), at: 100)
        XCTAssertEqual(clock.position(at: 200), 300, accuracy: 0.001)
    }
}

final class SpotifyScriptOutputTests: XCTestCase {
    private func line(_ fields: [String]) -> String {
        fields.joined(separator: String(SpotifyScriptOutput.separator))
    }

    func testParsesPlayingTrack() throws {
        let output = line([
            "playing", "12.5", "Song", "Artist", "Album", "215000",
            "spotify:track:abc", "https://i.scdn.co/image/x", "false", "true", "64",
        ])
        let snapshot = try XCTUnwrap(SpotifyScriptOutput.parse(output))
        XCTAssertEqual(snapshot.state, .playing)
        XCTAssertEqual(snapshot.position, 12.5, accuracy: 0.001)
        XCTAssertEqual(snapshot.track?.duration ?? 0, 215, accuracy: 0.001)
        XCTAssertEqual(snapshot.track?.id, "spotify:track:abc")
        XCTAssertEqual(snapshot.track?.artworkURL?.absoluteString, "https://i.scdn.co/image/x")
        XCTAssertEqual(snapshot.isShuffling, false)
        XCTAssertEqual(snapshot.isRepeating, true)
        XCTAssertEqual(snapshot.volume, 64)
    }

    func testDecimalCommaAndSecondsDuration() throws {
        let output = line(["paused", "7,25", "S", "A", "B", "180", "", "", "false", "false", "50"])
        let snapshot = try XCTUnwrap(SpotifyScriptOutput.parse(output))
        XCTAssertEqual(snapshot.state, .paused)
        XCTAssertEqual(snapshot.position, 7.25, accuracy: 0.001)
        XCTAssertEqual(snapshot.track?.duration ?? 0, 180, accuracy: 0.001)
        XCTAssertEqual(snapshot.track?.id.hasPrefix("local:"), true)
        XCTAssertNil(snapshot.track?.artworkURL)
    }

    func testStoppedAndGarbage() {
        XCTAssertEqual(SpotifyScriptOutput.parse("stopped"), .stopped)
        XCTAssertNil(SpotifyScriptOutput.parse("error"))
        XCTAssertNil(SpotifyScriptOutput.parse(line(["playing", "1"])))
    }

    func testEpisodesAreNotMusic() {
        let track = Track(id: "spotify:episode:1", title: "", artist: "", album: "", duration: 1)
        XCTAssertTrue(track.isSpotifyNonMusic)
    }
}
