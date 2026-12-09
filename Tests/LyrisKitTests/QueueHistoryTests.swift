import XCTest
@testable import LyrisKit

private final class QueueHTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [HTTPRequest] = []
    private let answer: @Sendable (HTTPRequest) -> HTTPResponse

    init(answer: @escaping @Sendable (HTTPRequest) -> HTTPResponse) {
        self.answer = answer
    }

    var requests: [HTTPRequest] { lock.withLock { _requests } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { _requests.append(request) }
        return answer(request)
    }
}

private func body(_ request: HTTPRequest) -> [String: Any] {
    guard let data = request.body else { return [:] }
    return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

private func song(_ name: String, seconds: TimeInterval = 200) -> Track {
    Track(id: "spotify:track:\(name)", title: name, artist: "歌手", album: "", duration: seconds)
}

/// The queue can be scrolled back to what played before.
final class PlayHistoryTests: XCTestCase {
    func testListsWhatPlayedOldestFirst() {
        var history = PlayHistory()
        history.record(song("a"))
        history.record(song("b", seconds: 0))
        XCTAssertEqual(history.items.map(\.title), ["a", "b"])
        XCTAssertEqual(history.items[0].uri, "spotify:track:a")
        XCTAssertTrue(history.items.allSatisfy { $0.isEarlier && $0.isPlayable })
        XCTAssertEqual(history.items.map(\.duration), [200, nil])
    }

    func testASongHeardTwiceIsListedOnceAtItsLatestPlace() {
        var history = PlayHistory()
        history.record(song("a"))
        history.record(song("b"))
        history.record(song("a"))
        XCTAssertEqual(history.items.map(\.title), ["b", "a"])
    }

    func testGoingBackToASongTakesItOffTheList() {
        var history = PlayHistory()
        history.record(song("a"))
        history.record(song("b"))
        // "c" was playing and the listener clicked "a".
        history.record(song("c"))
        history.forget(trackID: "spotify:track:a")
        XCTAssertEqual(history.items.map(\.title), ["b", "c"])
    }

    func testKeepsOnlyTheLatestSongs() {
        var history = PlayHistory(limit: 3)
        for name in ["a", "b", "c", "d", "e"] { history.record(song(name)) }
        XCTAssertEqual(history.items.map(\.title), ["c", "d", "e"])
    }

    func testAdsAndNamelessItemsAreNotKept() {
        var history = PlayHistory()
        history.record(Track(id: "spotify:ad:1", title: "Advertisement", artist: "", album: "", duration: 30))
        history.record(Track(id: "spotify:track:x", title: "", artist: "", album: "", duration: 30))
        XCTAssertTrue(history.items.isEmpty)
    }

    func testEarlierItemsNeverShareAnIDWithTheQueue() {
        var history = PlayHistory()
        history.record(song("a"))
        let queued = SpotifyQueueItem(uri: "spotify:track:a", title: "a", artist: "歌手").upNext
        XCTAssertNotEqual(history.items[0].id, queued.id)
        XCTAssertFalse(queued.isEarlier)
    }

    func testSongsFromMusicAreListedButNotPlayableByURI() {
        var history = PlayHistory()
        history.record(Track(id: "ABCDEF0123456789", title: "晴天", artist: "周杰倫", album: "", duration: 269))
        XCTAssertNil(history.items[0].uri)
        XCTAssertFalse(history.items[0].isPlayable)
    }
}

/// Which queued songs are in Liked Songs.
final class SpotifyLikedMarksTests: XCTestCase {
    func testAsksForSeveralSongsInOneRequest() async throws {
        let client = QueueHTTPClient { _ in HTTPResponse(status: 200, data: Data("[true,false]".utf8)) }
        let states = try await SpotifyLibrary(client: client).savedStates(
            uris: ["spotify:track:a", "spotify:episode:e", "spotify:track:b", "spotify:track:a"],
            accessToken: "t"
        )
        XCTAssertEqual(states, ["spotify:track:a": true, "spotify:track:b": false])
        XCTAssertEqual(client.requests.count, 1)
        XCTAssertEqual(client.requests[0].url.path, "/v1/me/library/contains")
        XCTAssertEqual(client.requests[0].url.query, "uris=spotify%3Atrack%3Aa,spotify%3Atrack%3Ab")
    }

    func testSplitsLongListsAtSpotifysLimit() async throws {
        let client = QueueHTTPClient { request in
            let count = (request.url.query ?? "").components(separatedBy: ",").count
            return HTTPResponse(status: 200, data: Data("[\(Array(repeating: "true", count: count).joined(separator: ","))]".utf8))
        }
        let uris = (0..<45).map { "spotify:track:\($0)" }
        let states = try await SpotifyLibrary(client: client).savedStates(uris: uris, accessToken: "t")
        XCTAssertEqual(states.count, 45)
        XCTAssertEqual(client.requests.count, 2)
        XCTAssertEqual((client.requests[0].url.query ?? "").components(separatedBy: ",").count, SpotifyLibrary.containsLimit)
    }

    func testNothingToAskMakesNoRequest() async throws {
        let client = QueueHTTPClient { _ in HTTPResponse(status: 500, data: Data()) }
        let states = try await SpotifyLibrary(client: client).savedStates(uris: ["spotify:episode:e"], accessToken: "t")
        XCTAssertTrue(states.isEmpty)
        XCTAssertTrue(client.requests.isEmpty)
    }

    func testAnAnswerOfTheWrongLengthIsNotTrusted() async {
        let client = QueueHTTPClient { _ in HTTPResponse(status: 200, data: Data("[true]".utf8)) }
        do {
            _ = try await SpotifyLibrary(client: client).savedStates(uris: ["spotify:track:a", "spotify:track:b"], accessToken: "t")
            XCTFail("expected invalidResponse")
        } catch SpotifyError.invalidResponse {
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}

/// Clicking a song in the list keeps the songs after it.
final class SpotifyPlayTrackTests: XCTestCase {
    func testJumpsInsideThePlaylistWhenSpotifyAllowsIt() async throws {
        let client = QueueHTTPClient { _ in HTTPResponse(status: 204, data: Data()) }
        try await SpotifyPlayer(client: client).playTrack(
            "spotify:track:b",
            inContext: "spotify:playlist:p",
            following: ["spotify:track:c"],
            accessToken: "t"
        )
        XCTAssertEqual(client.requests.count, 1)
        let sent = body(client.requests[0])
        XCTAssertEqual(sent["context_uri"] as? String, "spotify:playlist:p")
        XCTAssertEqual((sent["offset"] as? [String: Any])?["uri"] as? String, "spotify:track:b")
        XCTAssertNil(sent["uris"])
    }

    func testASongOutsideThePlaylistBringsTheRestOfTheQueueAlong() async throws {
        let client = QueueHTTPClient { request in
            HTTPResponse(status: body(request)["context_uri"] == nil ? 204 : 404, data: Data())
        }
        try await SpotifyPlayer(client: client).playTrack(
            "spotify:track:b",
            inContext: "spotify:playlist:p",
            following: ["spotify:track:c", "spotify:track:b", "spotify:local:x", "spotify:episode:e", "spotify:track:c"],
            accessToken: "t"
        )
        XCTAssertEqual(client.requests.count, 2)
        XCTAssertEqual(body(client.requests[1])["uris"] as? [String], ["spotify:track:b", "spotify:track:c", "spotify:episode:e"])
    }

    func testLikedSongsSkipsTheJumpAndKeepsTheQueue() async throws {
        let client = QueueHTTPClient { _ in HTTPResponse(status: 204, data: Data()) }
        try await SpotifyPlayer(client: client).playTrack(
            "spotify:track:b",
            inContext: "spotify:user:me:collection",
            following: ["spotify:track:c"],
            accessToken: "t"
        )
        XCTAssertEqual(client.requests.count, 1)
        XCTAssertEqual(body(client.requests[0])["uris"] as? [String], ["spotify:track:b", "spotify:track:c"])
    }

    func testTheListSentToSpotifyIsCapped() {
        let following = (0..<80).map { "spotify:track:\($0)" }
        XCTAssertEqual(SpotifyPlayer.playList("spotify:track:x", following: following).count, 50)
    }
}

/// Music: the songs before the playing one, favorites, and songs from the
/// online pages that have no playlist to read.
final class MusicQueueTests: XCTestCase {
    private let sep = "\u{1F}"

    func testSplitsThePlaylistAroundThePlayingSong() {
        let text = [
            "前一首\(sep)歌手\(sep)200\(sep)3\(sep)e\(sep)true",
            "后一首\(sep)歌手\(sep)210\(sep)5\(sep)n\(sep)false",
            "再后一首\(sep)歌手\(sep)220\(sep)6\(sep)n\(sep)",
        ].joined(separator: "\n")
        let queue = MusicUpNextOutput.queue(text)
        XCTAssertTrue(queue.isAvailable)
        XCTAssertEqual(queue.earlier.map(\.title), ["前一首"])
        XCTAssertEqual(queue.earlier.first?.playlistIndex, 3)
        XCTAssertEqual(queue.earlier.first?.isLiked, true)
        XCTAssertEqual(queue.next.map(\.title), ["后一首", "再后一首"])
        XCTAssertEqual(queue.next.map(\.isLiked), [false, nil])
    }

    func testLinesFromTheOlderScriptAreAllNextSongs() {
        let queue = MusicUpNextOutput.queue("晴天\(sep)周杰倫\(sep)269.5\(sep)5")
        XCTAssertTrue(queue.earlier.isEmpty)
        XCTAssertEqual(queue.next.count, 1)
        XCTAssertNil(queue.next[0].isLiked)
    }

    func testOnlinePagesHaveNoPlaylistToRead() {
        let queue = MusicUpNextOutput.queue("unavailable\n")
        XCTAssertFalse(queue.isAvailable)
        XCTAssertTrue(queue.next.isEmpty)
    }

    func testTheLastSongOfAPlaylistIsNotTheSameAsNoPlaylist() {
        XCTAssertTrue(MusicUpNextOutput.queue("").isAvailable)
        XCTAssertTrue(MusicUpNextOutput.queue("前一首\(sep)歌手\(sep)200\(sep)3\(sep)e\(sep)").isAvailable)
    }
}
