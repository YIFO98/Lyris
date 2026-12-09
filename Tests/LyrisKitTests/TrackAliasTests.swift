import XCTest
@testable import LyrisKit

private final class AliasHTTPClient: HTTPClient, @unchecked Sendable {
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

private func query(_ request: HTTPRequest) -> [String: String] {
    let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
}

private func json(_ text: String, status: Int = 200) -> HTTPResponse {
    HTTPResponse(status: status, data: Data(text.utf8))
}

private let vampire = Track(
    id: "music:1",
    title: "ヴァンパイア",
    artist: "MUCC",
    album: "壊れたピアノとリビングデッド",
    duration: 284
)

private let japaneseSearch = """
{"resultCount":3,"results":[
 {"wrapperType":"track","kind":"song","trackId":999,"trackName":"ヴァンパイア","artistName":"別のバンド","collectionName":"X","trackTimeMillis":284500},
 {"wrapperType":"track","kind":"song","trackId":1450139154,"trackName":"ヴァンパイア","artistName":"MUCC","collectionName":"壊れたピアノとリビングデッド","trackTimeMillis":285100},
 {"wrapperType":"track","kind":"music-video","trackId":5,"trackName":"ヴァンパイア","artistName":"MUCC","trackTimeMillis":285100}
]}
"""

private let usLookup = """
{"resultCount":1,"results":[
 {"wrapperType":"track","kind":"song","trackId":1450139154,"trackName":"Vampire","artistName":"MUCC","collectionName":"Kowareta Piano to Living Dead","trackTimeMillis":285100}
]}
"""

private func resolver(_ client: AliasHTTPClient) -> ITunesAliasResolver {
    ITunesAliasResolver(client: client, pacer: RequestPacer(limit: 100, window: 60), userAgent: "LyrisTests")
}

/// A song LRCLIB files under its US name is found through its track id.
final class ITunesAliasResolverTests: XCTestCase {
    func testFindsTheUSNameThroughTheTrackID() async throws {
        let client = AliasHTTPClient { request in
            request.url.path == "/search" ? json(japaneseSearch) : json(usLookup)
        }
        let alias = try await resolver(client).alias(for: vampire)
        XCTAssertEqual(alias, TrackAlias(title: "Vampire", artist: "MUCC", album: "Kowareta Piano to Living Dead"))

        let requests = client.requests
        XCTAssertEqual(requests.map(\.url.path), ["/search", "/lookup"])
        XCTAssertEqual(requests[0].url.host, "itunes.apple.com")
        XCTAssertEqual(query(requests[0])["term"], "ヴァンパイア MUCC")
        XCTAssertEqual(query(requests[0])["country"], "jp")
        XCTAssertEqual(query(requests[0])["entity"], "song")
        XCTAssertEqual(query(requests[1]), ["id": "1450139154", "country": "us"])
        XCTAssertEqual(requests[0].headers["User-Agent"], "LyrisTests")
    }

    func testStorefrontFollowsTheScriptOfTheTitle() {
        func stores(_ title: String, _ artist: String = "Artist") -> [String] {
            ITunesAliasResolver.storefronts(for: Track(id: "x", title: title, artist: artist, album: "", duration: 200))
        }
        XCTAssertEqual(stores("ヴァンパイア"), ["jp"])
        XCTAssertEqual(stores("残酷な天使のテーゼ"), ["jp"])
        XCTAssertEqual(stores("나야, 나 (PICK ME)"), ["kr"])
        XCTAssertEqual(stores("紅蓮華"), ["cn", "jp"])
        XCTAssertEqual(stores("紅蓮華", "LiSA (リサ)"), ["jp"])
        XCTAssertEqual(stores("晴天", "周杰倫"), ["cn", "jp"])
        // Latin titles need no other name; the middle dot alone is not kana.
        XCTAssertEqual(stores("Vampire", "ムック"), [])
        XCTAssertEqual(stores("A・B"), [])
    }

    func testLatinTitlesAndUnknownLengthsAskNothing() async throws {
        let client = AliasHTTPClient { _ in json(japaneseSearch) }
        let latin = Track(id: "x", title: "Vampire", artist: "MUCC", album: "", duration: 284)
        var noLength = vampire
        noLength.duration = 0
        let first = try await resolver(client).alias(for: latin)
        let second = try await resolver(client).alias(for: noLength)
        XCTAssertNil(first)
        XCTAssertNil(second)
        XCTAssertTrue(client.requests.isEmpty)
    }

    func testAnotherArtistOrAnotherLengthIsNotTheSameSong() async throws {
        let search = """
        {"resultCount":3,"results":[
         {"kind":"song","trackId":1,"trackName":"ヴァンパイア","artistName":"別のバンド","trackTimeMillis":284000},
         {"kind":"song","trackId":2,"trackName":"ヴァンパイア","artistName":"MUCC","trackTimeMillis":287000},
         {"kind":"song","trackId":3,"trackName":"ヴァンパイア (Live)","artistName":"MUCC"},
         {"kind":"song","trackId":4,"trackName":"蘭鋳","artistName":"MUCC","trackTimeMillis":284000}
        ]}
        """
        let client = AliasHTTPClient { _ in json(search) }
        let alias = try await resolver(client).alias(for: vampire)
        XCTAssertNil(alias)
        XCTAssertEqual(client.requests.map(\.url.path), ["/search"])
    }

    // MARK: Cover

    func testFindsTheCoverOfALatinTitleInTheUSStore() async throws {
        let search = """
        {"resultCount":2,"results":[
         {"kind":"song","trackId":1,"trackName":"CLASSIC","artistName":"Someone Else","collectionName":"X","trackTimeMillis":203000,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/other/100x100bb.jpg"},
         {"kind":"song","trackId":2,"trackName":"CLASSIC","artistName":"MUCC","collectionName":"CLASSIC - Single","trackTimeMillis":203400,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/v4/ab/cd/cover.jpg/100x100bb.jpg"}
        ]}
        """
        let client = AliasHTTPClient { _ in json(search) }
        let track = Track(id: "music:1", title: "CLASSIC", artist: "MUCC", album: "CLASSIC - Single", duration: 203)
        let url = try await resolver(client).artworkURL(for: track)
        XCTAssertEqual(url?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/ab/cd/cover.jpg/600x600bb.jpg")
        XCTAssertEqual(client.requests.map { query($0)["country"] }, ["us"])
        XCTAssertEqual(query(client.requests[0])["term"], "CLASSIC MUCC")
    }

    func testTheCoverIsLookedForAtHomeFirstThenInTheUS() async throws {
        let client = AliasHTTPClient { _ in json(#"{"resultCount":0,"results":[]}"#) }
        let url = try await resolver(client).artworkURL(for: vampire)
        XCTAssertNil(url)
        XCTAssertEqual(client.requests.map { query($0)["country"] }, ["jp", "us"])
    }

    func testAnotherVersionOnTheSameAlbumStillGivesTheCover() {
        let cover = URL(string: "https://is1-ssl.mzstatic.com/image/a/100x100bb.jpg")!
        let songs = [
            ITunesAliasResolver.Song(id: 1, title: "Nirvana (Live)", artist: "MUCC", album: "THE END OF THE WORLD", duration: 300, artwork: cover),
            ITunesAliasResolver.Song(id: 2, title: "Nirvana", artist: "Another Band", album: "THE END OF THE WORLD", duration: 250, artwork: URL(string: "https://example.com/100x100bb.jpg")),
        ]
        let track = Track(id: "music:2", title: "Nirvana", artist: "MUCC", album: "The End of the World", duration: 250)
        XCTAssertEqual(ITunesAliasResolver.cover(for: track, among: songs), cover)
        // Neither the same recording nor the same album: no cover.
        var single = track
        single.album = "Nirvana - Single"
        XCTAssertNil(ITunesAliasResolver.cover(for: single, among: songs))
        single.album = ""
        XCTAssertNil(ITunesAliasResolver.cover(for: single, among: songs))
    }

    func testCoverAddressAtAnotherSize() {
        func sized(_ text: String) -> String {
            ITunesAliasResolver.artworkURL(URL(string: text)!, side: 600).absoluteString
        }
        XCTAssertEqual(sized("https://a.mzstatic.com/x/y.jpg/100x100bb.jpg"), "https://a.mzstatic.com/x/y.jpg/600x600bb.jpg")
        XCTAssertEqual(sized("https://a.mzstatic.com/x/y.png/60x60bb.png"), "https://a.mzstatic.com/x/y.png/600x600bb.png")
        // An address in another shape is left alone.
        XCTAssertEqual(sized("https://a.mzstatic.com/x/cover.jpg"), "https://a.mzstatic.com/x/cover.jpg")
    }

    func testTheClosestLengthWinsAmongVersions() {
        let songs = [
            ITunesAliasResolver.Song(id: 1, title: "ヴァンパイア", artist: "MUCC", album: "", duration: 285.9),
            ITunesAliasResolver.Song(id: 2, title: "ヴァンパイア", artist: "MUCC", album: "", duration: 284.2),
        ]
        XCTAssertEqual(ITunesAliasResolver.match(vampire, among: songs)?.id, 2)
    }

    func testAUSNameThatSaysNothingNewIsNoAlias() async throws {
        let same = """
        {"resultCount":1,"results":[{"kind":"song","trackId":1450139154,"trackName":"ヴァンパイア","artistName":"MUCC","collectionName":"A","trackTimeMillis":285100}]}
        """
        let client = AliasHTTPClient { request in
            request.url.path == "/search" ? json(japaneseSearch) : json(same)
        }
        let alias = try await resolver(client).alias(for: vampire)
        XCTAssertNil(alias)
    }

    func testASongMissingFromTheUSCatalogueIsNoAlias() async throws {
        let client = AliasHTTPClient { request in
            request.url.path == "/search" ? json(japaneseSearch) : json(#"{"resultCount":0,"results":[]}"#)
        }
        let alias = try await resolver(client).alias(for: vampire)
        XCTAssertNil(alias)
        XCTAssertEqual(client.requests.count, 2)
    }

    func testKanjiTitlesTryChinaThenJapan() async throws {
        let track = Track(id: "x", title: "紅蓮華", artist: "LiSA", album: "", duration: 237)
        let found = """
        {"resultCount":1,"results":[{"kind":"song","trackId":77,"trackName":"紅蓮華","artistName":"LiSA","collectionName":"紅蓮華 - EP","trackTimeMillis":237500}]}
        """
        let us = """
        {"resultCount":1,"results":[{"kind":"song","trackId":77,"trackName":"Gurenge","artistName":"LiSA","collectionName":"Gurenge - EP","trackTimeMillis":237500}]}
        """
        let client = AliasHTTPClient { request in
            if request.url.path == "/lookup" { return json(us) }
            return query(request)["country"] == "jp" ? json(found) : json(#"{"resultCount":0,"results":[]}"#)
        }
        let alias = try await resolver(client).alias(for: track)
        XCTAssertEqual(alias?.title, "Gurenge")
        XCTAssertEqual(client.requests.compactMap { query($0)["country"] }, ["cn", "jp", "us"])
    }

    func testServerTroubleIsAnError() async {
        let client = AliasHTTPClient { _ in json("", status: 403) }
        do {
            _ = try await resolver(client).alias(for: vampire)
            XCTFail("expected an error")
        } catch LyricsProviderError.server(let status) {
            XCTAssertEqual(status, 403)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _time: TimeInterval = 0

    var time: TimeInterval { lock.withLock { _time } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { _time += seconds }
    }
}

final class RequestPacerTests: XCTestCase {
    func testLetsTheFirstRequestsThroughAtOnce() {
        let clock = FakeClock()
        let pacer = RequestPacer(limit: 3, window: 60, now: { clock.time })
        XCTAssertEqual((0..<3).map { _ in pacer.reserve() }, [0, 0, 0])
    }

    func testTheNextRequestWaitsForTheWindowToMove() {
        let clock = FakeClock()
        let pacer = RequestPacer(limit: 2, window: 60, now: { clock.time })
        XCTAssertEqual(pacer.reserve(), 0)
        clock.advance(10)
        XCTAssertEqual(pacer.reserve(), 0)
        // The third must wait out the rest of the first request's minute,
        // and asking again early does not take a place.
        XCTAssertEqual(pacer.reserve(), 50)
        clock.advance(20)
        XCTAssertEqual(pacer.reserve(), 30)
        clock.advance(30)
        XCTAssertEqual(pacer.reserve(), 0)
        // Now the second request's minute is the one in the way.
        XCTAssertEqual(pacer.reserve(), 10)
    }

    func testAcquireReturnsAtOnceWhileThereIsRoom() async throws {
        let pacer = RequestPacer(limit: 2, window: 60)
        try await pacer.acquire()
        try await pacer.acquire()
    }

    func testACancelledWaitGivesUp() async throws {
        let pacer = RequestPacer(limit: 1, window: 60)
        try await pacer.acquire()
        let waiting = Task { try await pacer.acquire() }
        waiting.cancel()
        let result = await waiting.result
        switch result {
        case .success: XCTFail("expected cancellation")
        case .failure(let error): XCTAssertTrue(error is CancellationError)
        }
    }
}

private actor Calls {
    var tracks: [Track] = []
    var aliasRequests = 0
    func add(_ track: Track) { tracks.append(track) }
    func askedForAlias() { aliasRequests += 1 }
}

private struct RenamedOnlyProvider: LyricsProvider {
    let calls: Calls
    let knownTitle: String

    func lyrics(for track: Track) async throws -> LyricsLookupResult {
        await calls.add(track)
        guard track.title == knownTitle else { return .notFound }
        return .found(LyricsDocument(kind: .synced, lines: [LyricLine(id: 0, time: 1, text: "found")], source: "LRCLIB"))
    }
}

private struct FixedAliases: TrackAliasResolver {
    let calls: Calls
    let alias: TrackAlias?
    var error: Error?

    func alias(for track: Track) async throws -> TrackAlias? {
        await calls.askedForAlias()
        if let error { throw error }
        return alias
    }
}

/// The lyric lookup asks again under the other name, once.
final class LyricsServiceAliasTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LyrisAliasTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private let alias = TrackAlias(title: "Vampire", artist: "MUCC", album: "Kowareta Piano to Living Dead")

    func testAsksAgainUnderTheOtherNameAndRemembersTheAnswer() async throws {
        let calls = Calls()
        let service = LyricsService(
            provider: RenamedOnlyProvider(calls: calls, knownTitle: "Vampire"),
            store: LyricsStore(rootDirectory: directory),
            aliases: FixedAliases(calls: calls, alias: alias)
        )
        let first = try await service.lyrics(for: vampire)
        guard case .found = first else { return XCTFail("expected lyrics") }
        let asked = await calls.tracks
        XCTAssertEqual(asked.map(\.title), ["ヴァンパイア", "Vampire"])
        XCTAssertEqual(asked[1].album, "Kowareta Piano to Living Dead")
        // The player's own length is what LRCLIB is asked to match.
        XCTAssertEqual(asked[1].duration, 284)

        // The next play reads the cache under the song's own name.
        let second = try await service.lyrics(for: vampire)
        guard case .found = second else { return XCTFail("expected cached lyrics") }
        let total = await calls.tracks.count
        let aliasRequests = await calls.aliasRequests
        XCTAssertEqual(total, 2)
        XCTAssertEqual(aliasRequests, 1)
    }

    func testAMissIsRememberedTooSoTheDetourIsNotRepeated() async throws {
        let calls = Calls()
        let service = LyricsService(
            provider: RenamedOnlyProvider(calls: calls, knownTitle: "Something Else"),
            store: LyricsStore(rootDirectory: directory),
            aliases: FixedAliases(calls: calls, alias: alias)
        )
        let first = try await service.lyrics(for: vampire)
        let second = try await service.lyrics(for: vampire)
        XCTAssertEqual(first, .notFound)
        XCTAssertEqual(second, .notFound)
        let aliasRequests = await calls.aliasRequests
        let total = await calls.tracks.count
        XCTAssertEqual(aliasRequests, 1)
        XCTAssertEqual(total, 2)
    }

    func testSongsThatAreFoundNeverTakeTheDetour() async throws {
        let calls = Calls()
        let service = LyricsService(
            provider: RenamedOnlyProvider(calls: calls, knownTitle: "ヴァンパイア"),
            store: LyricsStore(rootDirectory: directory),
            aliases: FixedAliases(calls: calls, alias: alias)
        )
        _ = try await service.lyrics(for: vampire)
        let aliasRequests = await calls.aliasRequests
        XCTAssertEqual(aliasRequests, 0)
    }

    func testTroubleWithTheAliasServiceLeavesNotFound() async throws {
        let calls = Calls()
        let service = LyricsService(
            provider: RenamedOnlyProvider(calls: calls, knownTitle: "Vampire"),
            store: LyricsStore(rootDirectory: directory),
            aliases: FixedAliases(calls: calls, alias: alias, error: LyricsProviderError.server(status: 403))
        )
        let result = try await service.lyrics(for: vampire)
        XCTAssertEqual(result, .notFound)
    }

    func testWithoutAResolverNothingChanges() async throws {
        let calls = Calls()
        let service = LyricsService(
            provider: RenamedOnlyProvider(calls: calls, knownTitle: "Vampire"),
            store: LyricsStore(rootDirectory: directory)
        )
        let result = try await service.lyrics(for: vampire)
        XCTAssertEqual(result, .notFound)
        let total = await calls.tracks.count
        XCTAssertEqual(total, 1)
    }
}

/// Searching LRCLIB by hand and picking an entry.
final class ManualLyricsSearchTests: XCTestCase {
    private let results = """
    [
     {"id":11,"trackName":"Vampire","artistName":"MUCC","albumName":"A","duration":285.1,"plainLyrics":"one\\ntwo","syncedLyrics":"[00:01.00]one\\n[00:05.00]two\\n[00:09.00]three"},
     {"id":12,"trackName":"Vampire","artistName":"Someone","albumName":"B","duration":200,"plainLyrics":"la\\n\\nla la","syncedLyrics":null},
     {"id":13,"trackName":"Vampire (Live)","artistName":"MUCC","albumName":"C","duration":284,"plainLyrics":"","syncedLyrics":"[00:02.00]live one"},
     {"id":14,"trackName":"Silence","artistName":"MUCC","albumName":"D","duration":100,"instrumental":true,"plainLyrics":null,"syncedLyrics":null}
    ]
    """

    func testSearchesByFreeTextAndLeavesOutEntriesWithoutLyrics() async throws {
        let client = AliasHTTPClient { _ in json(self.results) }
        let hits = try await LRCLIBProvider(client: client, userAgent: "LyrisTests").hits(matching: "  vampire mucc ")
        XCTAssertEqual(client.requests.count, 1)
        XCTAssertEqual(client.requests[0].url.path, "/api/search")
        XCTAssertEqual(query(client.requests[0]), ["q": "vampire mucc"])
        XCTAssertEqual(hits.map(\.id), [11, 12, 13])
        XCTAssertEqual(hits.map(\.isSynced), [true, false, true])
        XCTAssertTrue(hits[0].lrc.hasPrefix("[00:01.00]one"))
        XCTAssertEqual(hits[1].lrc, "la\n\nla la")
        XCTAssertEqual(hits[0].preview(), "one / two")
        XCTAssertEqual(hits[1].preview(), "la / la la")
    }

    func testAnEmptySearchAsksNothing() async throws {
        let client = AliasHTTPClient { _ in json("[]") }
        let hits = try await LRCLIBProvider(client: client, userAgent: "LyrisTests").hits(matching: "   ")
        XCTAssertTrue(hits.isEmpty)
        XCTAssertTrue(client.requests.isEmpty)
    }

    func testTimedLyricsOfTheClosestLengthComeFirst() async throws {
        let client = AliasHTTPClient { _ in json(self.results) }
        let hits = try await LRCLIBProvider(client: client, userAgent: "LyrisTests").hits(matching: "vampire")
        let ranked = LyricsSearchHit.ranked(hits, for: vampire)
        XCTAssertEqual(ranked.map(\.id), [13, 11, 12])
        XCTAssertEqual(ranked[0].durationGap(to: vampire), 0)
        XCTAssertNil(ranked[0].durationGap(to: Track(id: "x", title: "t", artist: "a", album: "", duration: 0)))
    }

    func testAPickedEntryReadsBackAsImportedLyrics() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LyrisPickTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = AliasHTTPClient { _ in json(self.results) }
        let hits = try await LRCLIBProvider(client: client, userAgent: "LyrisTests").hits(matching: "vampire")
        let store = LyricsStore(rootDirectory: directory)
        try await store.saveManualLyrics(hits[0].lrc, for: vampire.lyricsKey, title: vampire.title, artist: vampire.artist)
        let document = await store.manualDocument(for: vampire.lyricsKey)
        XCTAssertEqual(document?.kind, .synced)
        XCTAssertEqual(document?.lines.map(\.text), ["one", "two", "three"])
        XCTAssertEqual(document?.source, LyricsDocument.manualSource)
    }
}
