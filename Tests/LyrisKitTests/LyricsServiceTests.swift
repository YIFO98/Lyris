import XCTest
@testable import LyrisKit

private final class StubHTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: HTTPResponse] = [:]
    private(set) var requestedPaths: [String] = []

    func route(_ path: String, status: Int, json: String) {
        routes[path] = HTTPResponse(status: status, data: Data(json.utf8))
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let path = request.url.path
        lock.withLock { requestedPaths.append(path) }
        XCTAssertEqual(request.headers["User-Agent"], "LyrisTests")
        return routes[path] ?? HTTPResponse(status: 404, data: Data())
    }
}

private let track = Track(
    id: "spotify:track:1",
    title: "Example Song - Remastered 2011",
    artist: "Example Artist, Guest",
    album: "Example Album",
    duration: 181
)

final class LRCLIBProviderTests: XCTestCase {
    func testExactMatch() async throws {
        let client = StubHTTPClient()
        client.route("/api/get", status: 200, json: """
        {"trackName":"Example Song","artistName":"Example Artist","albumName":"Example Album",
         "duration":181,"instrumental":false,"plainLyrics":"One","syncedLyrics":"[00:01.00]One"}
        """)
        let provider = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let result = try await provider.lyrics(for: track)
        guard case .found(let document) = result else { return XCTFail("expected lyrics") }
        XCTAssertEqual(document.kind, .synced)
        XCTAssertEqual(document.source, "LRCLIB")
        XCTAssertEqual(client.requestedPaths, ["/api/get"])
    }

    func testFallsBackToSearchAndPicksBestMatch() async throws {
        let client = StubHTTPClient()
        client.route("/api/search", status: 200, json: """
        [
          {"trackName":"Example Song","artistName":"Example Artist","albumName":"Other",
           "duration":240,"syncedLyrics":"[00:01.00]Wrong length"},
          {"trackName":"Example Song","artistName":"Example Artist","albumName":"Example Album",
           "duration":180.6,"syncedLyrics":"[00:01.00]Right"}
        ]
        """)
        let provider = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let result = try await provider.lyrics(for: track)
        guard case .found(let document) = result else { return XCTFail("expected lyrics") }
        XCTAssertEqual(document.lines.first?.text, "Right")
    }

    func testInstrumental() async throws {
        let client = StubHTTPClient()
        client.route("/api/get", status: 200, json: """
        {"trackName":"Example Song","artistName":"Example Artist","duration":181,"instrumental":true}
        """)
        let provider = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let result = try await provider.lyrics(for: track)
        XCTAssertEqual(result, .found(LyricsDocument(kind: .instrumental, lines: [], source: "LRCLIB")))
    }

    func testNotFound() async throws {
        let client = StubHTTPClient()
        client.route("/api/search", status: 200, json: "[]")
        let provider = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let result = try await provider.lyrics(for: track)
        XCTAssertEqual(result, .notFound)
    }

    func testServerErrorThrows() async {
        let client = StubHTTPClient()
        client.route("/api/get", status: 503, json: "")
        let provider = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        do {
            _ = try await provider.lyrics(for: track)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? LyricsProviderError, .server(status: 503))
        }
    }
}

private struct CountingProvider: LyricsProvider {
    let counter: Counter
    let result: LyricsLookupResult

    func lyrics(for track: Track) async throws -> LyricsLookupResult {
        await counter.increment()
        return result
    }
}

private actor Counter {
    var value = 0
    func increment() { value += 1 }
}

final class LyricsServiceTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LyrisTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testCachesProviderResults() async throws {
        let counter = Counter()
        let document = LyricsDocument(kind: .synced, lines: [LyricLine(id: 0, time: 1, text: "Hi")], source: "LRCLIB")
        let service = LyricsService(
            provider: CountingProvider(counter: counter, result: .found(document)),
            store: LyricsStore(rootDirectory: directory)
        )
        let first = try await service.lyrics(for: track)
        let second = try await service.lyrics(for: track)
        XCTAssertEqual(first, .found(document))
        XCTAssertEqual(second, .found(document))
        let calls = await counter.value
        XCTAssertEqual(calls, 1)
    }

    func testNotFoundIsCachedButExpires() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let past = Date(timeIntervalSinceNow: -LyricsStore.notFoundLifetime - 10)
        await store.storeProviderResult(.notFound, for: "k", now: past)
        let expired = await store.cachedEntry(for: "k")
        XCTAssertNil(expired)
        await store.storeProviderResult(.notFound, for: "k")
        let fresh = await store.cachedEntry(for: "k")
        if case .notFound = fresh {} else { XCTFail("expected cached not-found") }
    }

    func testManualLyricsWin() async throws {
        let counter = Counter()
        let store = LyricsStore(rootDirectory: directory)
        try await store.saveManualLyrics("[00:02.00]Mine", for: track.lyricsKey)
        let service = LyricsService(
            provider: CountingProvider(counter: counter, result: .notFound),
            store: store
        )
        let result = try await service.lyrics(for: track)
        guard case .found(let document) = result else { return XCTFail("expected manual lyrics") }
        XCTAssertEqual(document.source, LyricsDocument.manualSource)
        XCTAssertEqual(document.lines.first?.text, "Mine")
        let calls = await counter.value
        XCTAssertEqual(calls, 0)

        await store.clearCache()
        let stillManual = await store.manualDocument(for: track.lyricsKey)
        XCTAssertNotNil(stillManual)
    }

    func testFileNameIsStable() {
        XCTAssertEqual(LyricsStore.fileName(for: "a"), "af63dc4c8601ec8c")
        XCTAssertEqual(LyricsStore.fileName(for: "").count, 16)
    }
}

private final class QueryStubHTTPClient: HTTPClient, @unchecked Sendable {
    private let handler: @Sendable (URL) -> HTTPResponse
    init(_ handler: @escaping @Sendable (URL) -> HTTPResponse) { self.handler = handler }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { handler(request.url) }
}

final class BilingualTitleLookupTests: XCTestCase {
    func testStripsLatinSuffixFromCJKTitlesOnly() {
        XCTAssertEqual(TextNormalizer.strippedLatinSuffix("別在傷口灑鹽 Bie Zai Shang Kou Sa Yan"), "別在傷口灑鹽")
        XCTAssertEqual(TextNormalizer.strippedLatinSuffix("聽海 / Ting Hai"), "聽海")
        XCTAssertEqual(TextNormalizer.strippedLatinSuffix("如果可以 - Red Scarf (電影主題曲)"), "如果可以")
        XCTAssertNil(TextNormalizer.strippedLatinSuffix("ATTITUDE"))
        XCTAssertNil(TextNormalizer.strippedLatinSuffix("Love Story"))
        XCTAssertNil(TextNormalizer.strippedLatinSuffix("別在傷口灑鹽"))
    }

    func testMatcherScoresStrippedCJKTitleAtFullWeight() {
        let bilingual = Track(
            id: "spotify:track:amei",
            title: "別在傷口灑鹽 Bie Zai Shang Kou Sa Yan",
            artist: "張惠妹",
            album: "BAD BOY",
            duration: 308
        )
        let candidate = LyricsCandidate(
            title: "別在傷口灑鹽",
            artist: "Amei 張惠妹",
            album: "",
            duration: 309,
            hasSyncedLyrics: true
        )
        let score = LyricsMatcher.score(candidate, for: bilingual)
        XCTAssertNotNil(score)
        XCTAssertGreaterThanOrEqual(score ?? 0, 7.0)
    }

    func testLRCLIBFallsBackToStrippedCJKTitle() async throws {
        let bilingual = Track(
            id: "spotify:track:amei",
            title: "別在傷口灑鹽 Bie Zai Shang Kou Sa Yan",
            artist: "張惠妹",
            album: "BAD BOY",
            duration: 308
        )
        let client = QueryStubHTTPClient { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let trackName = items.first(where: { $0.name == "track_name" })?.value ?? ""
            if url.path == "/api/search", trackName == "別在傷口灑鹽" {
                let json = """
                [{"trackName":"別在傷口灑鹽","artistName":"Amei 張惠妹","albumName":"","duration":309,"syncedLyrics":"[00:15.00]好久不見"}]
                """
                return HTTPResponse(status: 200, data: Data(json.utf8))
            }
            if url.path == "/api/search" {
                return HTTPResponse(status: 200, data: Data("[]".utf8))
            }
            return HTTPResponse(status: 404, data: Data())
        }
        let provider = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let result = try await provider.lyrics(for: bilingual)
        guard case .found(let document) = result else {
            return XCTFail("expected fallback CJK search to find lyrics")
        }
        XCTAssertEqual(document.lines.first?.text, "好久不見")
    }

    func testSplitsBilingualArtistNamesOnly() {
        XCTAssertEqual(TextNormalizer.artistVariants("TANK 吕建忠"), ["TANK", "吕建忠"])
        XCTAssertEqual(TextNormalizer.artistVariants("JOLIN蔡依林"), ["JOLIN", "蔡依林"])
        XCTAssertEqual(TextNormalizer.artistVariants("Nicholas Teo張棟樑"), ["Nicholas Teo", "張棟樑"])
        XCTAssertEqual(TextNormalizer.artistVariants("周杰伦 Jay Chou"), ["周杰伦", "Jay Chou"])
        XCTAssertEqual(TextNormalizer.artistVariants("G.E.M. 邓紫棋"), ["G.E.M.", "邓紫棋"])
        XCTAssertEqual(TextNormalizer.artistVariants("A-Lin 黄丽玲"), ["A-Lin", "黄丽玲"])
        XCTAssertEqual(TextNormalizer.artistVariants("Taylor Swift"), [])
        XCTAssertEqual(TextNormalizer.artistVariants("張惠妹"), [])
        XCTAssertEqual(TextNormalizer.artistVariants("A妹"), [])
        XCTAssertEqual(TextNormalizer.primaryArtist("林俊傑 / 金莎"), "林俊傑")
        XCTAssertEqual(TextNormalizer.primaryArtist("林俊傑，金莎"), "林俊傑")
    }

    func testStripsChineseSubtitlesAndSplitsGluedBilingualTitles() {
        XCTAssertEqual(TextNormalizer.primaryTitle("幾分之幾 - 電影<花甲大人轉男孩>主題曲"), "幾分之幾")
        XCTAssertEqual(TextNormalizer.primaryTitle("如果可以 - 電影「月老」主題曲 - Live"), "如果可以")
        XCTAssertEqual(TextNormalizer.strippedLatinSuffix("甲乙丙丁Strangers"), "甲乙丙丁")
        XCTAssertEqual(TextNormalizer.titleVariants("甲乙丙丁Strangers"), ["甲乙丙丁", "Strangers"])
        XCTAssertEqual(TextNormalizer.titleVariants("Red Scarf 如果可以"), ["如果可以", "Red Scarf"])
        XCTAssertEqual(TextNormalizer.titleVariants("K歌之王"), [])
    }

    func testFallbackScriptMapIsPairedAndComparisonKeyUnifiesScripts() {
        XCTAssertEqual(
            TextNormalizer.fallbackTraditionalCharacters.count,
            TextNormalizer.fallbackSimplifiedCharacters.count
        )
        XCTAssertEqual(
            TextNormalizer.comparisonKey("被風吹過的夏天"),
            TextNormalizer.comparisonKey("被风吹过的夏天")
        )
        XCTAssertEqual(
            TextNormalizer.comparisonKey("林俊傑"),
            TextNormalizer.comparisonKey("林俊杰")
        )
        // Storage matchKey stays script-preserving so existing archives keep their keys.
        XCTAssertNotEqual(
            TextNormalizer.matchKey("被風吹過的夏天"),
            TextNormalizer.matchKey("被风吹过的夏天")
        )
        XCTAssertEqual(TextNormalizer.scriptVariant("被風吹過的夏天"), "被风吹过的夏天")
        XCTAssertNil(TextNormalizer.scriptVariant("Love Story"))
    }

    func testLRCLIBUpgradesUnsyncedToSyncedViaScriptVariant() async throws {
        let track = Track(
            id: "spotify:track:summer-wind",
            title: "被風吹過的夏天",
            artist: "林俊傑",
            album: "編號89757",
            duration: 257
        )
        let client = QueryStubHTTPClient { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let trackName = items.first(where: { $0.name == "track_name" })?.value ?? ""
            if url.path == "/api/search", trackName == "被風吹過的夏天" {
                let json = """
                [{"trackName":"被風吹過的夏天","artistName":"林俊傑","albumName":"編號89757","duration":257,"plainLyrics":"還記得昨天"}]
                """
                return HTTPResponse(status: 200, data: Data(json.utf8))
            }
            if url.path == "/api/search", trackName == "被风吹过的夏天" {
                let json = """
                [{"trackName":"被风吹过的夏天","artistName":"林俊杰","albumName":"编号89757","duration":256,"syncedLyrics":"[00:15.00]还记得昨天"}]
                """
                return HTTPResponse(status: 200, data: Data(json.utf8))
            }
            return HTTPResponse(status: 404, data: Data())
        }
        let provider = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let result = try await provider.lyrics(for: track)
        guard case .found(let document) = result else {
            return XCTFail("expected synced script-variant match")
        }
        XCTAssertEqual(document.kind, .synced)
        XCTAssertEqual(document.lines.first?.text, "还记得昨天")
    }

    func testLRCLIBKeepsUnsyncedFallbackWhenNoSyncedMatchExists() async throws {
        let track = Track(
            id: "spotify:track:plain-only",
            title: "被風吹過的夏天",
            artist: "林俊傑",
            album: "編號89757",
            duration: 257
        )
        let client = QueryStubHTTPClient { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let trackName = items.first(where: { $0.name == "track_name" })?.value ?? ""
            if url.path == "/api/search", trackName == "被風吹過的夏天" {
                let json = """
                [{"trackName":"被風吹過的夏天","artistName":"林俊傑","albumName":"編號89757","duration":257,"plainLyrics":"還記得昨天"}]
                """
                return HTTPResponse(status: 200, data: Data(json.utf8))
            }
            if url.path == "/api/search" {
                return HTTPResponse(status: 200, data: Data("[]".utf8))
            }
            return HTTPResponse(status: 404, data: Data())
        }
        let provider = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let result = try await provider.lyrics(for: track)
        guard case .found(let document) = result else {
            return XCTFail("expected unsynced fallback")
        }
        XCTAssertEqual(document.kind, .unsynced)
        XCTAssertEqual(document.lines.first?.text, "還記得昨天")
    }

    func testLRCLIBFallsBackToBilingualArtistVariant() async throws {
        let track = Track(
            id: "spotify:track:tank-childhood",
            title: "Childhood",
            artist: "TANK 吕建忠",
            album: "Fighting !",
            duration: 252
        )
        let client = QueryStubHTTPClient { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let trackName = items.first(where: { $0.name == "track_name" })?.value ?? ""
            let artistName = items.first(where: { $0.name == "artist_name" })?.value ?? ""
            if url.path == "/api/search", trackName == "Childhood", artistName == "TANK" {
                let json = """
                [{"trackName":"Childhood","artistName":"Tank","albumName":"Fighting !","duration":253,"syncedLyrics":"[00:12.00]池塘邊的榕樹上"}]
                """
                return HTTPResponse(status: 200, data: Data(json.utf8))
            }
            if url.path == "/api/search" {
                return HTTPResponse(status: 200, data: Data("[]".utf8))
            }
            return HTTPResponse(status: 404, data: Data())
        }
        let provider = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let result = try await provider.lyrics(for: track)
        guard case .found(let document) = result else {
            return XCTFail("expected bilingual artist fallback to find lyrics")
        }
        XCTAssertEqual(document.lines.first?.text, "池塘邊的榕樹上")
    }
}

final class LookupKeyStabilityTests: XCTestCase {
    /// Cache, manual-import and translation keys must not move when the
    /// matcher learns new suffixes; only the comparison key may.
    func testMatchKeyKeepsItsOriginalSuffixRules() {
        XCTAssertEqual(TextNormalizer.matchKey("Song - Remastered 2011"), "song")
        XCTAssertEqual(TextNormalizer.matchKey("Song - Live - Remastered 2011"), "songlive")
        XCTAssertEqual(TextNormalizer.matchKey("Song — Live"), "songlive")
        XCTAssertNotEqual(TextNormalizer.matchKey("如果可以 - 電影「月老」主題曲"), TextNormalizer.matchKey("如果可以"))
        XCTAssertNotEqual(TextNormalizer.matchKey("被風吹過的夏天"), TextNormalizer.matchKey("被风吹过的夏天"))
    }

    func testComparisonKeyUsesTheNewSuffixRules() {
        XCTAssertEqual(TextNormalizer.comparisonKey("Song - Live - Remastered 2011"), "song")
        XCTAssertEqual(TextNormalizer.comparisonKey("Song — Live"), "song")
        XCTAssertEqual(TextNormalizer.comparisonKey("如果可以 - 電影「月老」主題曲"), TextNormalizer.comparisonKey("如果可以"))
    }

    func testBilingualSongsSearchAFewTimesAtMost() {
        let track = Track(
            id: "spotify:track:salt",
            title: "別在傷口灑鹽 Bie Zai Shang Kou Sa Yan",
            artist: "TANK 呂建忠",
            album: "",
            duration: 240
        )
        let queries = LRCLIBProvider(client: StubHTTPClient(), userAgent: "LyrisTests").searchQueries(for: track)
        XCTAssertLessThanOrEqual(queries.count, LRCLIBProvider.maximumSearches)
        XCTAssertEqual(queries.first?.map(\.1), ["別在傷口灑鹽 Bie Zai Shang Kou Sa Yan", "TANK 呂建忠"])
    }
}
