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
        lock.lock()
        requestedPaths.append(path)
        lock.unlock()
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
