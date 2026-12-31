import XCTest
@testable import LyrisKit

private final class Round7HTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: HTTPResponse] = [:]
    private var _requests: [HTTPRequest] = []

    var requests: [HTTPRequest] { lock.withLock { _requests } }

    func route(_ key: String, status: Int = 200, json: String = "") {
        lock.withLock { routes[key] = HTTPResponse(status: status, data: Data(json.utf8)) }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock {
            _requests.append(request)
            return routes["\(request.method) \(request.url.path)"] ?? HTTPResponse(status: 404, data: Data())
        }
    }
}

/// Spotify or Apple Music: follow the one that is playing, and do not flip
/// back and forth.
final class PlayerSourceChooserTests: XCTestCase {
    func testFollowsTheAppThatIsPlaying() {
        XCTAssertEqual(PlayerSourceChooser.choose(preference: .automatic, current: .spotify, states: [.spotify: .paused, .appleMusic: .playing]), .appleMusic)
        XCTAssertEqual(PlayerSourceChooser.choose(preference: .automatic, current: .appleMusic, states: [.spotify: .playing]), .spotify)
    }

    func testStaysPutWhenBothPlayOrBothPause() {
        XCTAssertEqual(PlayerSourceChooser.choose(preference: .automatic, current: .appleMusic, states: [.spotify: .playing, .appleMusic: .playing]), .appleMusic)
        XCTAssertEqual(PlayerSourceChooser.choose(preference: .automatic, current: .spotify, states: [.spotify: .paused, .appleMusic: .paused]), .spotify)
    }

    func testMovesToAPausedSongOrAnOpenApp() {
        XCTAssertEqual(PlayerSourceChooser.choose(preference: .automatic, current: .spotify, states: [.spotify: .stopped, .appleMusic: .paused]), .appleMusic)
        XCTAssertEqual(PlayerSourceChooser.choose(preference: .automatic, current: .spotify, states: [.appleMusic: .stopped]), .appleMusic)
        XCTAssertEqual(PlayerSourceChooser.choose(preference: .automatic, current: .appleMusic, states: [:]), .appleMusic)
    }

    func testAFixedChoiceWins() {
        XCTAssertEqual(PlayerSourceChooser.choose(preference: .spotify, current: .appleMusic, states: [.appleMusic: .playing]), .spotify)
        XCTAssertEqual(PlayerSourceChooser.choose(preference: .appleMusic, current: .spotify, states: [.spotify: .playing]), .appleMusic)
        XCTAssertEqual(
            PlayerSourceChooser.choose(preference: .spotify, current: .spotify, states: [:], installed: [.appleMusic]),
            .spotify
        )
    }

    func testAutomaticFallsBackToInstalledAppWhenCurrentIsUninstalled() {
        // Spotify uninstalled, Apple Music installed but not running: switch to Apple Music.
        XCTAssertEqual(
            PlayerSourceChooser.choose(preference: .automatic, current: .spotify, states: [:], installed: [.appleMusic]),
            .appleMusic
        )
        // Apple Music unavailable, Spotify installed and idle: switch to Spotify.
        XCTAssertEqual(
            PlayerSourceChooser.choose(preference: .automatic, current: .appleMusic, states: [:], installed: [.spotify]),
            .spotify
        )
        // Both installed and neither running: stay put so the UI does not flip-flop.
        XCTAssertEqual(
            PlayerSourceChooser.choose(preference: .automatic, current: .spotify, states: [:], installed: [.spotify, .appleMusic]),
            .spotify
        )
        XCTAssertEqual(
            PlayerSourceChooser.choose(preference: .automatic, current: .appleMusic, states: [:], installed: [.spotify, .appleMusic]),
            .appleMusic
        )
        // Neither installed: stay on current.
        XCTAssertEqual(
            PlayerSourceChooser.choose(preference: .automatic, current: .spotify, states: [:], installed: []),
            .spotify
        )
    }

    func testInitialSourcePrefersRunningThenInstalled() {
        XCTAssertEqual(PlayerSourceChooser.initialSource(running: [], installed: [.appleMusic]), .appleMusic)
        XCTAssertEqual(PlayerSourceChooser.initialSource(running: [.appleMusic], installed: [.spotify, .appleMusic]), .appleMusic)
        XCTAssertEqual(PlayerSourceChooser.initialSource(running: [.spotify, .appleMusic], installed: [.spotify, .appleMusic]), .spotify)
        XCTAssertEqual(PlayerSourceChooser.initialSource(running: [], installed: [.spotify, .appleMusic]), .spotify)
        XCTAssertEqual(PlayerSourceChooser.initialSource(running: [], installed: []), .spotify)
    }

    func testReadsWhoStartedPlayingFromTheNotification() {
        XCTAssertTrue(PlayerSourceChooser.startedPlaying(userInfo: ["Player State": "Playing"]))
        XCTAssertFalse(PlayerSourceChooser.startedPlaying(userInfo: ["Player State": "Paused"]))
        XCTAssertFalse(PlayerSourceChooser.startedPlaying(userInfo: nil))
    }

    func testTrackIDsTellTheSource() {
        XCTAssertEqual(PlayerSource(trackID: "spotify:track:1"), .spotify)
        XCTAssertEqual(PlayerSource(trackID: "music:ABCDEF0123456789"), .appleMusic)
        XCTAssertNil(PlayerSource(trackID: "local:x"))
    }
}

final class MusicScriptOutputTests: XCTestCase {
    private let sep = String(SpotifyScriptOutput.separator)

    func testParsesAPlayingSong() throws {
        let line = ["playing", "42.5", "晴天", "周杰倫", "葉惠美", "269.6", "A1B2C3D4E5F60718", "true", "one", "35", "false"].joined(separator: sep)
        let snapshot = try XCTUnwrap(MusicScriptOutput.parse(line))
        XCTAssertEqual(snapshot.state, .playing)
        XCTAssertEqual(snapshot.track?.id, "music:A1B2C3D4E5F60718")
        XCTAssertEqual(snapshot.track?.title, "晴天")
        XCTAssertEqual(snapshot.track?.duration ?? 0, 269.6, accuracy: 0.01)
        XCTAssertEqual(snapshot.position, 42.5, accuracy: 0.01)
        XCTAssertEqual(snapshot.isShuffling, true)
        XCTAssertEqual(snapshot.repeatMode, .one)
        XCTAssertEqual(snapshot.volume, 35)
        XCTAssertEqual(snapshot.isFavorite, false)
        XCTAssertEqual(snapshot.track.flatMap { PlayerSource(trackID: $0.id) }, .appleMusic)
    }

    func testStoppedPausedAndCommaDecimals() throws {
        XCTAssertEqual(MusicScriptOutput.parse("stopped"), .stopped)
        let line = ["paused", "12,5", "Song", "Artist", "", "200,0", "", "false", "all", "80", ""].joined(separator: sep)
        let snapshot = try XCTUnwrap(MusicScriptOutput.parse(line))
        XCTAssertEqual(snapshot.state, .paused)
        XCTAssertEqual(snapshot.position, 12.5, accuracy: 0.01)
        XCTAssertEqual(snapshot.repeatMode, .all)
        XCTAssertNil(snapshot.isFavorite)
        // No persistent ID (a radio stream): the metadata stands in.
        XCTAssertEqual(snapshot.track?.id, "music:Song|Artist||200")
    }

    func testSpotifyRepeatIsTheList() throws {
        let line = ["playing", "1", "T", "A", "B", "200000", "spotify:track:x", "", "false", "true", "60"].joined(separator: sep)
        let snapshot = try XCTUnwrap(SpotifyScriptOutput.parse(line))
        XCTAssertEqual(snapshot.repeatMode, .all)
        XCTAssertEqual(snapshot.isRepeating, true)
    }
}

final class VolumeAndRepeatTests: XCTestCase {
    func testVolumeStaysInRange() {
        XCTAssertEqual(VolumeStep.adjusted(98, by: 5), 100)
        XCTAssertEqual(VolumeStep.adjusted(3, by: -5), 0)
        XCTAssertEqual(VolumeStep.adjusted(40, by: 5), 45)
    }

    func testMuteRemembersTheLevel() {
        let muted = VolumeStep.toggledMute(volume: 37, remembered: nil)
        XCTAssertEqual(muted.volume, 0)
        XCTAssertEqual(muted.remembered, 37)
        let back = VolumeStep.toggledMute(volume: 0, remembered: muted.remembered)
        XCTAssertEqual(back.volume, 37)
        XCTAssertNil(back.remembered)
        XCTAssertEqual(VolumeStep.toggledMute(volume: 0, remembered: nil).volume, 50)
    }

    func testRepeatCyclesThroughOneOnlyWhenItCan() {
        XCTAssertEqual(RepeatMode.off.next(allowsOne: true), .all)
        XCTAssertEqual(RepeatMode.all.next(allowsOne: true), .one)
        XCTAssertEqual(RepeatMode.one.next(allowsOne: true), .off)
        XCTAssertEqual(RepeatMode.all.next(allowsOne: false), .off)
    }
}

final class SpotifyPlayerTests: XCTestCase {
    func testSignInsWithoutPlaybackMustSignInAgain() {
        XCTAssertFalse(SpotifyAuth.grantsPlayback(scope: (SpotifyAuth.libraryScopes + SpotifyAuth.playlistScopes).joined(separator: " ")))
        XCTAssertTrue(SpotifyAuth.grantsPlayback(scope: SpotifyAuth.scopes.joined(separator: " ")))
        XCTAssertTrue(SpotifyAuth.grantsPlaylists(scope: SpotifyAuth.scopes.joined(separator: " ")))
    }

    func testReadsTheSession() async throws {
        let client = Round7HTTPClient()
        client.route("GET /v1/me/player", json: """
        {"device":{"id":"d1","name":"小夫的 MacBook","type":"Computer","is_active":true,"volume_percent":64},
         "shuffle_state":true,"repeat_state":"track",
         "context":{"type":"playlist","uri":"spotify:playlist:abc"},"is_playing":true}
        """)
        let state = try await SpotifyPlayer(client: client).playbackState(accessToken: "t")
        XCTAssertEqual(state?.repeatMode, .one)
        XCTAssertEqual(state?.isShuffling, true)
        XCTAssertEqual(state?.device?.name, "小夫的 MacBook")
        XCTAssertEqual(state?.device?.volume, 64)
        XCTAssertEqual(state?.contextURI, "spotify:playlist:abc")
    }

    func testNothingPlayingAnywhere() async throws {
        let client = Round7HTTPClient()
        client.route("GET /v1/me/player", status: 204)
        let state = try await SpotifyPlayer(client: client).playbackState(accessToken: "t")
        XCTAssertNil(state)
    }

    func testDevicesSkipThoseWithoutAnID() async throws {
        let client = Round7HTTPClient()
        client.route("GET /v1/me/player/devices", json: """
        {"devices":[
          {"id":"d1","name":"MacBook","type":"Computer","is_active":true},
          {"id":null,"name":"Ghost","type":"Speaker","is_active":false},
          {"id":"d2","name":"iPhone","type":"Smartphone","is_active":false,"is_restricted":false}
        ]}
        """)
        let devices = try await SpotifyPlayer(client: client).devices(accessToken: "t")
        XCTAssertEqual(devices.map(\.name), ["MacBook", "iPhone"])
        XCTAssertEqual(devices.map(\.symbol), ["laptopcomputer", "iphone"])
    }

    func testTransferKeepsPlaying() async throws {
        let client = Round7HTTPClient()
        client.route("PUT /v1/me/player", status: 204)
        try await SpotifyPlayer(client: client).transfer(to: "d2", accessToken: "t")
        let body = try XCTUnwrap(client.requests.last?.body)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["device_ids"] as? [String], ["d2"])
        XCTAssertEqual(object["play"] as? Bool, true)
    }

    func testQueueNamesSongsAndShows() async throws {
        let client = Round7HTTPClient()
        client.route("GET /v1/me/player/queue", json: """
        {"currently_playing":{"uri":"spotify:track:now","name":"Now"},
         "queue":[
          {"uri":"spotify:track:1","name":"一路向北","duration_ms":295000,"artists":[{"name":"周杰倫"}]},
          {"uri":"spotify:episode:2","name":"第 12 期","show":{"name":"播客"}},
          {"uri":"spotify:track:3","name":"Duet","artists":[{"name":"A"},{"name":"B"}]}
        ]}
        """)
        let queue = try await SpotifyPlayer(client: client).queue(limit: 2, accessToken: "t")
        XCTAssertEqual(queue.map(\.title), ["一路向北", "第 12 期"])
        XCTAssertEqual(queue.map(\.artist), ["周杰倫", "播客"])
        XCTAssertEqual(queue.map(\.duration), [295, nil])
        XCTAssertEqual(queue[0].upNext, UpNextItem(id: "spotify:track:1", title: "一路向北", artist: "周杰倫", duration: 295, uri: "spotify:track:1"))
    }

    func testRepeatShuffleAndPlayRequests() async throws {
        let client = Round7HTTPClient()
        client.route("PUT /v1/me/player/repeat", status: 204)
        client.route("PUT /v1/me/player/shuffle", status: 204)
        client.route("PUT /v1/me/player/play", status: 204)
        let player = SpotifyPlayer(client: client)
        try await player.setRepeat(.one, accessToken: "t")
        try await player.setShuffle(false, accessToken: "t")
        try await player.play(contextURI: SpotifyPlayer.likedSongsURI(userID: "me"), accessToken: "t")
        let requests = client.requests
        XCTAssertEqual(requests[0].url.query, "state=track")
        XCTAssertEqual(requests[1].url.query, "state=false")
        let body = try XCTUnwrap(requests[2].body)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["context_uri"] as? String, "spotify:user:me:collection")
    }

    func testPremiumRequiredShowsAsForbidden() async {
        let client = Round7HTTPClient()
        client.route("PUT /v1/me/player/shuffle", status: 403, json: #"{"error":{"status":403,"message":"Player command failed: Premium required","reason":"PREMIUM_REQUIRED"}}"#)
        do {
            try await SpotifyPlayer(client: client).setShuffle(true, accessToken: "t")
            XCTFail("expected forbidden")
        } catch SpotifyError.forbidden(let message) {
            XCTAssertTrue(message.contains("Premium"))
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testAllPlaylistsKeepFollowedOnes() async throws {
        let client = Round7HTTPClient()
        client.route("GET /v1/me", json: #"{"id":"me"}"#)
        client.route("GET /v1/me/playlists", json: """
        {"items":[
          {"id":"p1","name":"开车听","owner":{"id":"me"}},
          {"id":"p2","name":"Today's Top Hits","owner":{"id":"spotify"}}
        ],"next":null}
        """)
        let library = try await SpotifyPlaylists(client: client).allPlaylists(accessToken: "t")
        XCTAssertEqual(library.userID, "me")
        XCTAssertEqual(library.playlists.map(\.id), ["p1", "p2"])
    }
}

final class NewHotkeyTests: XCTestCase {
    func testOldSavedShortcutsGetTheVolumeKeys() {
        var saved = HotkeyAction.defaults
        saved[.volumeUp] = nil
        saved[.volumeDown] = nil
        saved[.earlier] = nil // cleared on purpose in round 6
        let merged = HotkeyAction.addingNewDefaults(to: saved, known: HotkeyAction.round6Actions)
        XCTAssertEqual(merged[.volumeUp]?.displayString, "⌃⌥⌘↑")
        XCTAssertEqual(merged[.volumeDown]?.displayString, "⌃⌥⌘↓")
        XCTAssertNil(merged[.earlier])
    }

    func testANewDefaultNeverStealsKeysInUse() {
        var saved = HotkeyAction.defaults
        saved[.volumeUp] = nil
        saved[.volumeDown] = nil
        saved[.immersive] = HotkeyAction.volumeUp.defaultCombo
        let merged = HotkeyAction.addingNewDefaults(to: saved, known: HotkeyAction.round6Actions)
        XCTAssertNil(merged[.volumeUp])
        XCTAssertEqual(merged[.immersive], HotkeyAction.volumeUp.defaultCombo)
        XCTAssertNotNil(merged[.volumeDown])
    }
}
