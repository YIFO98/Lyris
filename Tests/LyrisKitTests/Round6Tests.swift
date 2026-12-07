import XCTest
@testable import LyrisKit

/// Paid translations must never vanish: not through a clear, not through a
/// rename that fails half way.
final class ArchiveSafetyTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private var translationFolder: URL { LyricsStore.defaultTranslationDirectory(in: directory) }

    private func jsonFiles(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
            .sorted()
    }

    private func store(_ store: LyricsStore, text: String, title: String?) async {
        await store.storeTranslations(
            ["Hello": text],
            lyricsKey: "morninglight|lyris|200",
            identity: "openai:https://api.deepseek.com|deepseek-flash",
            targetLanguage: "zh-Hans",
            fingerprint: "f",
            title: title,
            artist: "Lyris"
        )
    }

    func testClearingSetsTheArchiveAsideInsteadOfDeleting() async throws {
        let store = LyricsStore(rootDirectory: directory)
        await self.store(store, text: "你好", title: "Morning Light")
        XCTAssertEqual(jsonFiles(in: translationFolder).count, 1)

        let cleared = await store.clearTranslations()
        let aside = try XCTUnwrap(cleared)
        XCTAssertEqual(jsonFiles(in: translationFolder).count, 0)
        XCTAssertEqual(jsonFiles(in: aside).count, 1, "the cleared files are kept elsewhere")
        let count = await store.translationCount()
        XCTAssertEqual(count, 0)

        // Putting the files back makes them readable again.
        try FileManager.default.createDirectory(at: translationFolder, withIntermediateDirectories: true)
        for name in jsonFiles(in: aside) {
            try FileManager.default.copyItem(at: aside.appendingPathComponent(name), to: translationFolder.appendingPathComponent(name))
        }
        let archived = await store.archivedTranslations(lyricsKey: "morninglight|lyris|200", targetLanguage: "zh-Hans", fingerprint: "f")
        XCTAssertEqual(archived.first?.translations, ["Hello": "你好"])
        try? FileManager.default.removeItem(at: aside)
    }

    func testOldFileStaysWhenTheNewOneCannotBeWritten() async throws {
        let store = LyricsStore(rootDirectory: directory)
        await self.store(store, text: "你好", title: nil)
        let before = jsonFiles(in: translationFolder)
        XCTAssertEqual(before.count, 1)

        // Block the readable name with a folder, so writing it fails.
        let key = "morninglight|lyris|200|openai:https://api.deepseek.com|deepseek-flash|zh-Hans"
        let readable = StoredFileName.make(title: "Morning Light", artist: "Lyris", tags: ["zh-Hans", "DeepSeek"], key: key, extension: "json")
        try FileManager.default.createDirectory(at: translationFolder.appendingPathComponent(readable), withIntermediateDirectories: true)

        await self.store(store, text: "哈喽", title: "Morning Light")
        XCTAssertEqual(jsonFiles(in: translationFolder).filter { $0 != readable }, before, "the old file is kept")
        let read = await LyricsStore(rootDirectory: directory).translations(for: key, fingerprint: "f")
        XCTAssertEqual(read, ["Hello": "你好"])
    }

    func testLongNamesFitInAFileName() async throws {
        let title = String(repeating: "很长的歌名", count: 30)
        let artist = String(repeating: "歌手", count: 40)
        let service = String(repeating: "自定义服务", count: 10)
        let name = StoredFileName.make(title: title, artist: artist, tags: ["zh-Hans", service, "诗意押韵"], key: "k", extension: "json")
        XCTAssertLessThanOrEqual(name.utf8.count, 255, name)
        XCTAssertEqual(StoredFileName.shortHash(ofName: name), StoredFileName.shortHash(of: "k"))
        XCTAssertTrue(name.hasPrefix("很长的歌名"))

        // And such a song is actually stored.
        let store = LyricsStore(rootDirectory: directory)
        await self.store(store, text: "你好", title: title)
        XCTAssertEqual(jsonFiles(in: translationFolder).count, 1)

        // Short names are unchanged.
        XCTAssertEqual(
            StoredFileName.make(title: "Morning Light", artist: "Lyris", tags: ["zh-Hans", "DeepSeek"], key: "k", extension: "json"),
            "Morning Light - Lyris [zh-Hans·DeepSeek·\(StoredFileName.shortHash(of: "k"))].json"
        )
    }
}

final class SameFileTests: XCTestCase {
    /// The round 5 loss: an archive file named from the lower-case key is
    /// renamed to the real spelling when the song plays. On a Mac's disk
    /// the two names are one file, and the translation must survive.
    func testRenamingOnlyTheCaseKeepsTheTranslation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LyricsStore(rootDirectory: directory)
        await store.storeTranslations(
            ["Hello": "你好"],
            lyricsKey: "hello|adele|295",
            identity: "openai:https://api.deepseek.com|deepseek-flash",
            targetLanguage: "zh-Hans",
            fingerprint: "f"
        )
        let archived = await store.archivedTranslations(
            lyricsKey: "hello|adele|295", targetLanguage: "zh-Hans", fingerprint: "f", title: "Hello", artist: "Adele"
        )
        XCTAssertEqual(archived.first?.translations, ["Hello": "你好"])
        let folder = LyricsStore.defaultTranslationDirectory(in: directory)
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }
        XCTAssertEqual(files.count, 1, "the file is still there: \(files)")
        let fresh = await LyricsStore(rootDirectory: directory).archivedTranslations(
            lyricsKey: "hello|adele|295", targetLanguage: "zh-Hans", fingerprint: "f"
        )
        XCTAssertEqual(fresh.first?.translations, ["Hello": "你好"])
    }

    func testTwoNamesForOneFileAreRecognized() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lower = directory.appendingPathComponent("hello - adele [k].json")
        let upper = directory.appendingPathComponent("Hello - Adele [k].json")
        let other = directory.appendingPathComponent("other.json")
        try Data("{}".utf8).write(to: lower)
        try Data("{}".utf8).write(to: other)
        // On a case-insensitive disk (a Mac's default) both spellings
        // already open the same file; elsewhere a hard link stands in.
        if !FileManager.default.fileExists(atPath: upper.path) {
            try FileManager.default.linkItem(at: lower, to: upper)
        }
        let store = LyricsStore(rootDirectory: directory)
        let same = await store.isSameFile(lower, upper)
        let different = await store.isSameFile(lower, other)
        let missing = await store.isSameFile(lower, directory.appendingPathComponent("none.json"))
        XCTAssertTrue(same)
        XCTAssertFalse(different)
        XCTAssertFalse(missing)
    }
}

private final class RoutedHTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: [HTTPResponse]] = [:]
    private var _requests: [HTTPRequest] = []

    var requests: [HTTPRequest] { lock.withLock { _requests } }

    /// Responses for "METHOD path", used in order; the last one repeats.
    func route(_ key: String, status: Int = 200, json: String) {
        lock.withLock { routes[key, default: []].append(HTTPResponse(status: status, data: Data(json.utf8))) }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock {
            _requests.append(request)
            let key = "\(request.method) \(request.url.path)"
            guard var queue = routes[key], !queue.isEmpty else { return HTTPResponse(status: 404, data: Data()) }
            let response = queue.count > 1 ? queue.removeFirst() : queue[0]
            routes[key] = queue
            return response
        }
    }
}

final class SpotifyPlaylistTests: XCTestCase {
    func testOldSignInsMustSignInAgainForPlaylists() {
        XCTAssertFalse(SpotifyAuth.grantsPlaylists(scope: "user-library-read user-library-modify"))
        XCTAssertTrue(SpotifyAuth.grantsPlaylists(scope: SpotifyAuth.scopes.joined(separator: " ")))
    }

    func testListsOnlyPlaylistsTheUserCanEdit() async throws {
        let client = RoutedHTTPClient()
        client.route("GET /v1/me", json: #"{"id":"me","display_name":"小夫"}"#)
        client.route("GET /v1/me/playlists", json: """
        {"items":[
          {"id":"p1","name":"开车听","owner":{"id":"me"},"collaborative":false,"items":{"total":12}},
          {"id":"p2","name":"Today's Top Hits","owner":{"id":"spotify"},"collaborative":false,"items":{"total":50}},
          {"id":"p3","name":"一起编","owner":{"id":"friend"},"collaborative":true,"tracks":{"total":3}}
        ],"next":null}
        """)
        let playlists = try await SpotifyPlaylists(client: client).editablePlaylists(accessToken: "t")
        XCTAssertEqual(playlists.map(\.id), ["p1", "p3"])
        XCTAssertEqual(playlists.map(\.itemCount), [12, 3])
        XCTAssertEqual(client.requests.last?.headers["authorization"], "Bearer t")
    }

    func testPagesUntilThereIsNoNext() async throws {
        let client = RoutedHTTPClient()
        client.route("GET /v1/me", json: #"{"id":"me"}"#)
        client.route("GET /v1/me/playlists", json: #"{"items":[{"id":"a","name":"A","owner":{"id":"me"}}],"next":"https://api.spotify.com/v1/me/playlists?offset=50"}"#)
        client.route("GET /v1/me/playlists", json: #"{"items":[{"id":"b","name":"B","owner":{"id":"me"}}],"next":null}"#)
        let playlists = try await SpotifyPlaylists(client: client).editablePlaylists(accessToken: "t")
        XCTAssertEqual(playlists.map(\.id), ["a", "b"])
        let offsets = client.requests
            .filter { $0.url.path == "/v1/me/playlists" }
            .compactMap { URLComponents(url: $0.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "offset" }?.value }
        XCTAssertEqual(offsets, ["0", "50"])
    }

    func testAddsWithTheItemsEndpoint() async throws {
        let client = RoutedHTTPClient()
        client.route("POST /v1/playlists/p1/items", status: 201, json: #"{"snapshot_id":"s"}"#)
        try await SpotifyPlaylists(client: client).add(uri: "spotify:track:1", to: "p1", accessToken: "t")
        let request = try XCTUnwrap(client.requests.first)
        XCTAssertEqual(request.method, "POST")
        let body = try XCTUnwrap(request.body)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: [String]])
        XCTAssertEqual(object["uris"], ["spotify:track:1"])
        XCTAssertEqual(client.requests.count, 1)
    }

    func testFallsBackToTracksWhenItemsIsNotAccepted() async throws {
        let client = RoutedHTTPClient()
        client.route("POST /v1/playlists/p1/items", status: 405, json: "")
        client.route("POST /v1/playlists/p1/tracks", status: 201, json: #"{"snapshot_id":"s"}"#)
        try await SpotifyPlaylists(client: client).add(uri: "spotify:track:1", to: "p1", accessToken: "t")
        XCTAssertEqual(client.requests.map(\.url.path), ["/v1/playlists/p1/items", "/v1/playlists/p1/tracks"])
    }

    func testForbiddenIsReportedNotRetried() async throws {
        let client = RoutedHTTPClient()
        client.route("POST /v1/playlists/p1/items", status: 403, json: #"{"error":{"status":403,"message":"Forbidden"}}"#)
        do {
            try await SpotifyPlaylists(client: client).add(uri: "spotify:track:1", to: "p1", accessToken: "t")
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error as? SpotifyError, .forbidden("Forbidden"))
        }
        XCTAssertEqual(client.requests.count, 1)
    }
}

final class TranslationSkipTests: XCTestCase {
    private let simplifiedSong = ["我们一起走过的时光", "你说这是最后一次", "Baby 我还在等你"]
    private let traditionalSong = ["我們一起走過的時光", "你說這是最後一次", "Baby 我還在等你"]
    private let cantonese = ["我哋今晚唔好返屋企", "你講過會陪我", "點解你要走"]

    func testCharacterListsPairUp() {
        XCTAssertEqual(ChineseScript.traditionalOnly.count, ChineseScript.simplifiedOnly.count)
        XCTAssertTrue(ChineseScript.traditionalOnly.isDisjoint(with: ChineseScript.simplifiedOnly))
    }

    func testTellsTheScriptsApart() {
        XCTAssertEqual(ChineseScript.of(simplifiedSong, detected: nil), .simplified)
        XCTAssertEqual(ChineseScript.of(traditionalSong, detected: nil), .traditional)
        XCTAssertEqual(ChineseScript.of(cantonese, detected: "zh-Hant"), .traditional)
        XCTAssertEqual(ChineseScript.of(["你好"], detected: "zh-Hant"), .traditional, "no telling characters: the detector decides")
        XCTAssertEqual(ChineseScript.of(target: "zh-Hant"), .traditional)
        XCTAssertEqual(ChineseScript.of(target: "zh-Hans"), .simplified)
    }

    func testDefaultRulesSkipBothScripts() {
        XCTAssertEqual(TranslationTarget.skipReason(lines: simplifiedSong, detected: "zh-Hans", target: "zh-Hans", rules: .default), .sameLanguage)
        XCTAssertEqual(TranslationTarget.skipReason(lines: traditionalSong, detected: "zh-Hant", target: "zh-Hans", rules: .default), .otherChineseScript(.traditional))
        XCTAssertTrue(TranslationTarget.isAlreadyReadable(lines: traditionalSong, detected: "ja", target: "zh-Hans"))
    }

    func testTraditionalCanBeTranslatedWhenTheSwitchIsOff() {
        let rules = TranslationSkipRules(skipsOtherChineseScript: false)
        XCTAssertNil(TranslationTarget.skipReason(lines: traditionalSong, detected: "zh-Hant", target: "zh-Hans", rules: rules))
        XCTAssertNil(TranslationTarget.skipReason(lines: cantonese, detected: "zh-Hant", target: "zh-Hans", rules: rules))
        // Simplified stays untranslated for a simplified reader.
        XCTAssertEqual(TranslationTarget.skipReason(lines: simplifiedSong, detected: "zh-Hans", target: "zh-Hans", rules: rules), .sameLanguage)
        // And the other way round for a traditional reader.
        XCTAssertNil(TranslationTarget.skipReason(lines: simplifiedSong, detected: "zh-Hans", target: "zh-Hant", rules: rules))
        XCTAssertEqual(TranslationTarget.skipReason(lines: traditionalSong, detected: "zh-Hant", target: "zh-Hant", rules: rules), .sameLanguage)
    }

    func testLanguagesTheUserNeverTranslates() {
        let rules = TranslationSkipRules(neverTranslate: ["en"])
        XCTAssertEqual(TranslationTarget.skipReason(lines: ["Hello darkness my old friend"], detected: "en", target: "zh-Hans", rules: rules), .language("en"))
        XCTAssertEqual(TranslationTarget.skipReason(lines: ["Hello"], detected: "en-GB", target: "zh-Hans", rules: rules), .language("en"))
        XCTAssertNil(TranslationTarget.skipReason(lines: ["夜に駆ける"], detected: "ja", target: "zh-Hans", rules: rules))
    }
}
