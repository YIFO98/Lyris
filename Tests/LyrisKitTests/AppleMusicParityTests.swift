import Foundation
import XCTest
@testable import LyrisKit

private final class SpyBillingTranslator: LyricsTranslator, @unchecked Sendable {
    private let lock = NSLock()
    private var _callCount = 0
    var callCount: Int { lock.withLock { _callCount } }

    var cacheIdentity: String { "openai:https://api.deepseek.com|deepseek-flash" }

    func translate(_ request: TranslationRequest) async throws -> [String] {
        try await translateReportingUsage(request).lines
    }

    func translateReportingUsage(_ request: TranslationRequest) async throws -> TranslatedLines {
        lock.withLock { _callCount += 1 }
        return TranslatedLines(
            lines: request.lines.map { "译：\($0)" },
            usage: TokenUsage(inputTokens: 420, outputTokens: 165)
        )
    }
}

private final class SpyLyricsProvider: LyricsProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _callCount = 0
    var callCount: Int { lock.withLock { _callCount } }

    func lyrics(for track: Track) async throws -> LyricsLookupResult {
        lock.withLock { _callCount += 1 }
        return .notFound
    }
}

final class AppleMusicParityTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyris-apple-music-parity-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    // MARK: - Cross-Platform Spotify <-> Apple Music Translation & Lyrics Parity

    func testSpotifyArchivedTranslationHitsAtZeroTokenCostOnAppleMusicWithTwoSecondDiffAndFeatVariation() async throws {
        let lyrics = LyricsDocument(
            kind: .synced,
            lines: [
                LyricLine(id: 0, time: 8.2, text: "I got my peaches out in Georgia"),
                LyricLine(id: 1, time: 12.5, text: "I get my weed from California"),
                LyricLine(id: 2, time: 16.9, text: "I took my chick up to the North, yeah"),
            ],
            source: "LRCLIB"
        )

        // 1. User listens on Spotify and pays once for AI translation.
        let spotifyTrack = Track(
            id: "spotify:track:4iJyoBOLtHqaGxP12qzhQI",
            title: "Peaches",
            artist: "Justin Bieber, Daniel Caesar, Giveon",
            album: "Justice",
            duration: 198.1
        )
        let translator = SpyBillingTranslator()
        let initialStore = LyricsStore(rootDirectory: directory, groupByArtist: true)
        let firstOutcome = try await TranslationService(translator: translator, store: initialStore)
            .translateWithDetails(lyrics, for: spotifyTrack, targetLanguage: "zh-Hans")

        XCTAssertFalse(firstOutcome.fromArchive)
        XCTAssertEqual(firstOutcome.usage, TokenUsage(inputTokens: 420, outputTokens: 165))
        XCTAssertEqual(translator.callCount, 1)

        // 2. Cold-reload the store from disk (as in a real session with artist subfolders),
        // then play the same song in Apple Music with a 2-second duration difference AND `(feat. ...)` title variation.
        let reloadedStore = LyricsStore(rootDirectory: directory, groupByArtist: true)
        let appleMusicTrack = Track(
            id: "music:790BEEF1B4911716",
            title: "Peaches (feat. Daniel Caesar & Giveon)",
            artist: "Justin Bieber",
            album: "Justice (Triple Chucks Deluxe)",
            duration: 200.3
        )
        XCTAssertEqual(PlayerSource(trackID: appleMusicTrack.id), .appleMusic)
        XCTAssertNotEqual(spotifyTrack.lyricsKey, appleMusicTrack.lyricsKey)

        // Archive lookup path (used first by LyricsController): 0 API calls, 0 tokens.
        let archiveHit = await TranslationArchive(store: reloadedStore).lookup(
            lyrics,
            for: appleMusicTrack,
            targetLanguage: "zh-Hans",
            preferring: [translator.cacheIdentity]
        )
        XCTAssertNotNil(archiveHit)
        XCTAssertEqual(archiveHit?.fromArchive, true)
        XCTAssertNil(archiveHit?.usage)
        XCTAssertEqual(
            archiveHit?.document.lines.map(\.translation),
            [
                "译：I got my peaches out in Georgia",
                "译：I get my weed from California",
                "译：I took my chick up to the North, yeah",
            ]
        )
        XCTAssertEqual(translator.callCount, 1)

        // Direct TranslationService path: also hits archive at 0 token cost without calling translator.
        let serviceHit = try await TranslationService(translator: translator, store: reloadedStore)
            .translateWithDetails(lyrics, for: appleMusicTrack, targetLanguage: "zh-Hans")
        XCTAssertTrue(serviceHit.fromArchive)
        XCTAssertNil(serviceHit.usage)
        XCTAssertEqual(serviceHit.document.lines.map(\.translation), firstOutcome.document.lines.map(\.translation))
        XCTAssertEqual(translator.callCount, 1, "Apple Music replay must not invoke the paid API translator again")

        // Reverse direction: `(feat. ...)` in Spotify -> edition suffix + 3s difference in Apple Music.
        let appleMusicDeluxeEdition = Track(
            id: "music:CEBB4C5CFC77B9D4",
            title: "Peaches - Bonus Track",
            artist: "Justin Bieber & Daniel Caesar",
            album: "Justice",
            duration: 201.0
        )
        let reverseHit = await TranslationArchive(store: reloadedStore).lookup(
            lyrics,
            for: appleMusicDeluxeEdition,
            targetLanguage: "zh-Hans"
        )
        XCTAssertEqual(reverseHit?.fromArchive, true)
        XCTAssertNil(reverseHit?.usage)
        XCTAssertEqual(translator.callCount, 1)
    }

    func testManualImportedLRCMToleratesSpotifyToAppleMusicTwoSecondDurationDifference() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let provider = SpyLyricsProvider()
        let service = LyricsService(provider: provider, store: store)

        let spotifyTrack = Track(
            id: "spotify:track:abc",
            title: "MOON MUSiC (feat. Jon Hopkins)",
            artist: "Coldplay",
            album: "Moon Music",
            duration: 274.4
        )
        try await store.saveManualLyrics(
            "[00:10.00]Once upon a time\n[00:15.00]I tried to get myself together",
            for: spotifyTrack.lyricsKey,
            title: spotifyTrack.title,
            artist: spotifyTrack.artist
        )

        let appleMusicSamePrimary = Track(
            id: "music:790BEEF1B4911716",
            title: "MOON MUSiC (feat. Jon Hopkins)",
            artist: "Coldplay",
            album: "Moon Music",
            duration: 276.5
        )
        XCTAssertNotEqual(spotifyTrack.lyricsKey, appleMusicSamePrimary.lyricsKey)

        let lookup = try await service.lyrics(for: appleMusicSamePrimary)
        if case .found(let doc) = lookup {
            XCTAssertEqual(doc.source, LyricsDocument.manualSource)
            XCTAssertEqual(doc.lines.count, 2)
        } else {
            XCTFail("Expected manual LRC imported on Spotify (274s) to match Apple Music (277s)")
        }
        XCTAssertEqual(provider.callCount, 0)

        // A nearby recording can display this import, but cannot remove
        // the original. Only the exact owner's displayed file can do that.
        guard case .found(let borrowed) = lookup else { return XCTFail("Missing nearby import") }
        XCTAssertFalse(borrowed.canRemoveManualLyrics)
        let rejected = await store.removeManualLyrics(for: appleMusicSamePrimary, displaying: borrowed)
        XCTAssertFalse(rejected)
        let direct = await store.manualDocument(for: spotifyTrack)
        let removed = await store.removeManualLyrics(for: spotifyTrack, displaying: try XCTUnwrap(direct))
        XCTAssertTrue(removed)
        let afterRemoval = await store.manualDocument(for: spotifyTrack.lyricsKey)
        XCTAssertNil(afterRemoval)
    }

    // MARK: - Music.app Streaming `URL track` Favorite Verification & Library Matching

    func testMusicFavoriteReadBackCatchesSilentIgnoreOnUnaddedStreamingURLTrack() {
        // Unadded Apple Music online catalog `URL track`: `set favorited to true` returns no error,
        // but reading `favorited` right back still returns `false`.
        XCTAssertEqual(MusicLibraryMatcher.evaluateToggle(requested: true, readBack: false), .requiresLibrary)
        // Non-modifiable stream where reading/setting `favorited` yields nil:
        XCTAssertEqual(MusicLibraryMatcher.evaluateToggle(requested: true, readBack: nil), .requiresLibrary)
        // Library tracks (`shared track` / `file track`) persist both favoriting and unfavoriting:
        XCTAssertEqual(MusicLibraryMatcher.evaluateToggle(requested: true, readBack: true), .updated(true))
        XCTAssertEqual(MusicLibraryMatcher.evaluateToggle(requested: false, readBack: false), .updated(false))

        let savedLanguage = L10n.language
        defer { L10n.language = savedLanguage }

        L10n.language = .chinese
        XCTAssertTrue(MusicFavoriteResult.libraryRequiredMessage.contains("加入资料库"))
        L10n.language = .english
        XCTAssertTrue(MusicFavoriteResult.libraryRequiredMessage.contains("Library"))
    }

    func testMusicLibraryMatcherFindsSharedOrFileTrackAndRejectsBrokenURLTracks() {
        let candidates = [
            // Broken `URL track` stream entry (`isLibraryKind == false`): must never be matched.
            MusicLibraryCandidate(
                index: 0,
                title: "MOON MUSiC",
                artist: "Coldplay & 乔恩・霍普金斯",
                duration: 276.48,
                isLibraryKind: false
            ),
            // Different song by the same artist.
            MusicLibraryCandidate(
                index: 1,
                title: "feelslikeimfallinginlove",
                artist: "Coldplay",
                duration: 237.0,
                isLibraryKind: true
            ),
            // Real `shared track` in the user's Library / Favorite Songs, with localized co-artist and 1.5s difference.
            MusicLibraryCandidate(
                index: 2,
                title: "MOON MUSiC",
                artist: "Coldplay & 乔恩・霍普金斯",
                duration: 276.48,
                isLibraryKind: true
            ),
        ]

        let matched = MusicLibraryMatcher.bestMatchIndex(
            title: "MOON MUSiC (feat. Jon Hopkins)",
            artist: "Coldplay & Jon Hopkins",
            duration: 275.0,
            among: candidates
        )
        XCTAssertEqual(matched, 2)

        // Unadded song by the same artist must return nil, never matching another song.
        let unadded = MusicLibraryMatcher.bestMatchIndex(
            title: "WE PRAY",
            artist: "Coldplay",
            duration: 233.0,
            among: candidates
        )
        XCTAssertNil(unadded)

        // Different live recording (> 3s duration difference) must not match studio track.
        let liveRecording = MusicLibraryMatcher.bestMatchIndex(
            title: "MOON MUSiC",
            artist: "Coldplay",
            duration: 295.0,
            among: candidates
        )
        XCTAssertNil(liveRecording)

        let terms = MusicLibraryMatcher.searchTerms(forTitle: "Peaches (feat. Daniel Caesar & Giveon)")
        XCTAssertEqual(terms, ["Peaches (feat. Daniel Caesar & Giveon)", "Peaches"])
    }

    // MARK: - MusicScriptOutput & Repeat One Without Login

    func testMusicScriptOutputParsesFavoritedRepeatModesAndRadioStreams() throws {
        let sep = String(SpotifyScriptOutput.separator)

        // Library track with `favorited == true` and `repeat == one`.
        let favOutput = [
            "playing", "42.25", "Mr. Liar", "MUCC", "シャングリラ", "255.947",
            "CEBB4C5CFC77B9D4", "true", "one", "70", "true",
        ].joined(separator: sep)
        let favSnapshot = try XCTUnwrap(MusicScriptOutput.parse(favOutput))
        XCTAssertEqual(favSnapshot.track?.id, "music:CEBB4C5CFC77B9D4")
        XCTAssertEqual(PlayerSource(trackID: favSnapshot.track?.id ?? ""), .appleMusic)
        XCTAssertEqual(favSnapshot.isFavorite, true)
        XCTAssertEqual(favSnapshot.isShuffling, true)
        XCTAssertEqual(favSnapshot.repeatMode, .one)
        XCTAssertEqual(favSnapshot.volume, 70)

        // Repeat cycles off -> all -> one -> off for Apple Music (`allowsOne == true` without any login).
        XCTAssertEqual(RepeatMode.off.next(allowsOne: true), .all)
        XCTAssertEqual(RepeatMode.all.next(allowsOne: true), .one)
        XCTAssertEqual(RepeatMode.one.next(allowsOne: true), .off)

        // Live radio stream without persistent ID, duration, or favorited property.
        let radioOutput = [
            "playing", "0", "Apple Music 1", "", "", "",
            "", "false", "off", "50", "",
        ].joined(separator: sep)
        let radioSnapshot = try XCTUnwrap(MusicScriptOutput.parse(radioOutput))
        XCTAssertNil(radioSnapshot.isFavorite)
        XCTAssertEqual(radioSnapshot.repeatMode, .off)

        // Transient empty buffer between tracks in Music.app must collapse to `.stopped`
        // rather than flashing an empty song title or polluting the lyric cache.
        let emptyTransition = [
            "playing", "0", "  ", "", "", "0",
            "", "false", "off", "50", "",
        ].joined(separator: sep)
        XCTAssertEqual(MusicScriptOutput.parse(emptyTransition), .stopped)
    }

    // MARK: - Apple Music Playlists, Full-Width OST Titles & Embedded Lyrics

    func testMusicPlaylistsOutputPinsFavoriteSongsFirstAndMarksEditablePlaylists() {
        let sep = String(MusicPlaylistsOutput.separator)
        let raw = [
            "AA11\(sep)周末开车\(sep)42\(sep)true",
            "BB22\(sep)喜爱歌曲\(sep)2431\(sep)false",
            "CC33\(sep)华语 OST 精选\(sep)18\(sep)false",
            "AA11\(sep)周末开车（重复行）\(sep)42\(sep)true",
            "DD44\(sep)   \(sep)0\(sep)true",
        ].joined(separator: "\n")

        let playlists = MusicPlaylistsOutput.parse(raw)
        XCTAssertEqual(playlists.map(\.id), ["BB22", "AA11", "CC33"])
        XCTAssertEqual(playlists.map(\.name), ["喜爱歌曲", "周末开车", "华语 OST 精选"])
        XCTAssertEqual(playlists.map(\.isFavorites), [true, false, false])
        XCTAssertEqual(playlists.map(\.isEditable), [false, true, false])
        XCTAssertEqual(playlists.first?.trackCount, 2431)
    }

    func testMusicLibraryMatcherAddsHalfWidthTermForFullWidthChineseOSTTitle() {
        let terms = MusicLibraryMatcher.searchTerms(forTitle: "宿（《斗破苍穹》陨落心炎插曲）")
        XCTAssertEqual(terms, [
            "宿（《斗破苍穹》陨落心炎插曲）",
            "宿 (《斗破苍穹》陨落心炎插曲)",
            "宿(《斗破苍穹》陨落心炎插曲)",
            "宿",
        ])
    }

    func testEmbeddedMusicLyricsSyncedWinsOfflineAndUnsyncedStandsInWhenOnlineMisses() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let spy = SpyLyricsProvider()
        let service = LyricsService(provider: spy, store: store)
        let track = Track(
            id: "music:1234567890ABCDEF",
            title: "自制 Demo",
            artist: "小夫",
            album: "Demo",
            duration: 180
        )

        // 1. Timed LRC embedded in Music.app resolves offline with 0 network calls.
        let syncedResult = try await service.lyrics(
            for: track,
            embeddedLyrics: "[00:04.50]第一句内嵌时间轴\n[00:09.00]第二句内嵌时间轴"
        )
        guard case .found(let syncedDoc) = syncedResult else {
            return XCTFail("Expected embedded synced LRC to be used")
        }
        XCTAssertEqual(syncedDoc.kind, .synced)
        XCTAssertEqual(syncedDoc.source, LyricsService.embeddedSource)
        XCTAssertEqual(spy.callCount, 0)

        // 2. Plain text embedded in Music.app lets online provider look for timed LRC first,
        // and falls back to the embedded plain text when online lookup finds nothing.
        let plainResult = try await service.lyrics(
            for: track,
            embeddedLyrics: "第一句纯文本内嵌歌词\n第二句纯文本内嵌歌词"
        )
        guard case .found(let plainDoc) = plainResult else {
            return XCTFail("Expected embedded plain lyrics fallback when provider misses")
        }
        XCTAssertEqual(plainDoc.kind, .unsynced)
        XCTAssertEqual(plainDoc.source, LyricsService.embeddedSource)
        XCTAssertEqual(spy.callCount, 1)
    }

    // MARK: - Kugou Supplemental LRC, Anti-Mismatch Guards & Bidirectional iTunes Aliases

    func testKugouSupplementalProviderFindsChineseOSTAndRejectsCoversAccompanimentsAndShortClips() async throws {
        let lrcText = """
        [00:00.00]宿 (《斗破苍穹》陨落心炎插曲) - 廖静媛
        [00:18.20]我要你看着我
        [00:22.45]恨意一时哑火
        [03:42.32]安全地被包裹
        """
        let shortClipLRC = "[00:05.00]片段试听\n[00:24.00]铃声结束"
        let encodedFull = Data(lrcText.utf8).base64EncodedString()
        let encodedClip = Data(shortClipLRC.utf8).base64EncodedString()

        let client = MockSupplementalHTTPClient { request in
            let path = request.url.path
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })

            if path.hasSuffix("/api/get") {
                return HTTPResponse(status: 404, data: Data())
            }
            if path.hasSuffix("/api/search") {
                // LRCLIB has nothing at all for this Chinese OST.
                return HTTPResponse(status: 200, data: Data("[]".utf8))
            }
            if path.hasSuffix("/api/v3/search/song") {
                // Includes an amateur cover, an accompaniment track, and the real vocal track:
                // only the real vocal track must pass LyricsMatcher!
                let body = """
                {"status":1,"data":{"info":[
                  {"songname":"宿(cover廖静媛)","singername":"一只蝈蝈","album_name":"宿","duration":245,"hash":"COVERHASH"},
                  {"songname":"宿 (伴奏)","singername":"廖静媛","album_name":"斗破苍穹 年番原声带","duration":245,"hash":"INSTHASH"},
                  {"songname":"宿","singername":"廖静媛","album_name":"斗破苍穹 年番原声带","duration":244,"hash":"REALHASH"}
                ]}}
                """
                return HTTPResponse(status: 200, data: Data(body.utf8))
            }
            if path.hasSuffix("/search") {
                XCTAssertEqual(query["hash"], "REALHASH", "Cover and accompaniment hashes must be rejected before lyric search")
                let body = """
                {"status":200,"candidates":[
                  {"id":"101","accesskey":"CLIPKEY","song":"宿","singer":"廖静媛","duration":244584,"score":60},
                  {"id":"102","accesskey":"FULLKEY","song":"宿","singer":"廖静媛","duration":244584,"score":50}
                ]}
                """
                return HTTPResponse(status: 200, data: Data(body.utf8))
            }
            if path.hasSuffix("/download") {
                let content = query["accesskey"] == "CLIPKEY" ? encodedClip : encodedFull
                let body = #"{"status":200,"fmt":"lrc","content":"\#(content)"}"#
                return HTTPResponse(status: 200, data: Data(body.utf8))
            }
            return HTTPResponse(status: 404, data: Data())
        }

        let store = LyricsStore(rootDirectory: directory)
        let lrclib = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let kugou = KugouLyricsProvider(
            client: client,
            pacer: RequestPacer(limit: 100, window: 60),
            userAgent: "LyrisTests"
        )
        let service = LyricsService(provider: lrclib, store: store, supplemental: kugou)
        let ostTrack = Track(
            id: "music:OST1",
            title: "宿（《斗破苍穹》陨落心炎插曲）",
            artist: "廖静媛",
            album: "斗破苍穹 年番原声带",
            duration: 244.545
        )

        let result = try await service.lyrics(for: ostTrack)
        guard case .found(let doc) = result else {
            return XCTFail("Expected supplemental Kugou provider to find synced Chinese OST lyrics")
        }
        XCTAssertEqual(doc.kind, .synced)
        XCTAssertEqual(doc.source, KugouLyricsProvider.sourceName)
        XCTAssertTrue(doc.lines.contains(where: { $0.text == "恨意一时哑火" }))
        XCTAssertEqual(doc.lines.last?.text, "安全地被包裹")

        let savedLang = L10n.language
        defer { L10n.language = savedLang }
        L10n.language = .english
        XCTAssertEqual(L10n.service(doc.source), "Kugou")
    }

    func testSupplementalUpgradesUnsyncedLRCLIBAndTransientFailureDoesNotFreezeNotFoundCache() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let track = Track(id: "music:GO1", title: "GO", artist: "BLACKPINK", album: "GO", duration: 194)

        // 1. Transient failure on supplemental when LRCLIB missed: returns `.notFound`
        // without throwing AND leaves disk cache empty so next play retries.
        let failingSupplemental = StubSupplementalProvider(mode: .fail(LyricsProviderError.server(status: 503)))
        let emptyPrimary = StubSupplementalProvider(mode: .result(.notFound))
        let transientService = LyricsService(provider: emptyPrimary, store: store, supplemental: failingSupplemental)
        let firstAttempt = try await transientService.lyrics(for: track)
        XCTAssertEqual(firstAttempt, .notFound)
        let cachedAfterTransientError = await store.cachedEntry(for: track.lyricsKey)
        XCTAssertNil(cachedAfterTransientError, "Transient supplemental network failure must not freeze a 3-day notFound cache entry")

        // 2. When LRCLIB only has plain unsynced lyrics, supplemental upgrades to synced LRC.
        let plainDoc = LyricsDocument(
            kind: .unsynced,
            lines: [LyricLine(id: 0, time: 0, text: "Plain GO lyrics")],
            source: LRCLIBProvider.sourceName
        )
        let syncedDoc = LyricsDocument(
            kind: .synced,
            lines: [LyricLine(id: 0, time: 12.5, text: "Timed GO lyrics")],
            source: KugouLyricsProvider.sourceName
        )
        let upgradeService = LyricsService(
            provider: StubSupplementalProvider(mode: .result(.found(plainDoc))),
            store: store,
            supplemental: StubSupplementalProvider(mode: .result(.found(syncedDoc)))
        )
        let upgraded = try await upgradeService.lyrics(for: track)
        XCTAssertEqual(upgraded, .found(syncedDoc))
    }

    func testITunesAliasResolverSupportsArtistOnlyAliasTaiwanFallbackAndReverseChineseTitleLookup() async throws {
        let client = MockSupplementalHTTPClient { request in
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let q = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            if request.url.path == "/search" {
                switch (q["country"], q["term"]) {
                case ("tw", "了解 孙燕姿"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":280798719,"trackName":"了解","artistName":"孫燕姿","collectionName":"未完成","trackTimeMillis":286640}]}"#.utf8))
                case ("hk", "Rhythm of the Rain 周杰倫"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1721458367,"trackName":"聽見下雨的聲音","artistName":"周杰倫","collectionName":"天台","trackTimeMillis":278500}]}"#.utf8))
                default:
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
                }
            }
            if request.url.path == "/lookup" {
                if q["id"] == "280798719", q["country"] == "us" {
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":280798719,"trackName":"了解","artistName":"Yanzi Sun","collectionName":"To Be Continued...","trackTimeMillis":286640}]}"#.utf8))
                }
                if q["id"] == "1721458367", q["country"] == "us" {
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1721458367,"trackName":"Rhythm of the Rain","artistName":"Jay Chou","collectionName":"The Rooftop","trackTimeMillis":278500}]}"#.utf8))
                }
            }
            return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
        }

        let resolver = ITunesAliasResolver(
            client: client,
            pacer: RequestPacer(limit: 100, window: 60),
            userAgent: "LyrisTests"
        )

        // 1. CJK title unchanged in US, but artist romanized ("孙燕姿" -> "Yanzi Sun") via TW fallback.
        let stefanie = Track(id: "music:1", title: "了解", artist: "孙燕姿", album: "未完成", duration: 286.6)
        let artistAlias = try await resolver.alias(for: stefanie)
        XCTAssertEqual(artistAlias, TrackAlias(title: "了解", artist: "Yanzi Sun", album: "To Be Continued..."))

        // 2. Reverse lookup: English title + Chinese-script artist ("Rhythm of the Rain" + "周杰倫")
        // recovers the Chinese title ("聽見下雨的聲音") AND English artist ("Jay Chou").
        let jay = Track(id: "spotify:track:rain", title: "Rhythm of the Rain", artist: "周杰倫", album: "", duration: 278)
        let reverseAliases = try await resolver.aliases(for: jay)
        XCTAssertEqual(reverseAliases.first?.title, "聽見下雨的聲音")
        XCTAssertTrue(reverseAliases.contains(where: { $0.artist == "Jay Chou" }))

        // 3. Anti-hallucination guard: if TW search returns a same-length Chinese track by the same
        // artist without US trackId title confirmation, reverse lookup must NOT guess it is the same song.
        let unverifiedClient = MockSupplementalHTTPClient { request in
            if request.url.path == "/search" {
                return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":545585730,"trackName":"談感情","artistName":"劉力揚","collectionName":"旅途","trackTimeMillis":250773}]}"#.utf8))
            }
            return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
        }
        let unverifiedResolver = ITunesAliasResolver(
            client: unverifiedClient,
            pacer: RequestPacer(limit: 100, window: 60),
            userAgent: "LyrisTests"
        )
        let unrelated = Track(id: "spotify:track:love", title: "Love", artist: "劉力揚", album: "", duration: 250.5)
        let guessed = try await unverifiedResolver.aliases(for: unrelated)
        XCTAssertTrue(guessed.isEmpty, "Must never guess a different Chinese song by artist + duration alone without US title confirmation")
    }

    func testLyricsServiceForwardsResolvedAliasesToSupplementalWithoutDuplicateAliasLookups() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let track = Track(id: "spotify:track:ost", title: "Fate", artist: "廖静媛", album: "", duration: 245)
        let syncedDoc = LRCParser.parse("[00:12.00]只一瞬", source: KugouLyricsProvider.sourceName)
        let aliasCounter = LockedCounter()
        let resolver = CountingAliasResolver(
            counter: aliasCounter,
            aliases: [TrackAlias(title: "宿", artist: "廖静媛", album: "斗破苍穹")]
        )
        let supplemental = TitleMatchingSupplementalProvider(expectedTitle: "宿", document: syncedDoc)
        let service = LyricsService(
            provider: StubSupplementalProvider(mode: .result(.notFound)),
            store: store,
            aliases: resolver,
            supplemental: supplemental
        )
        let found = try await service.lyrics(for: track)
        XCTAssertEqual(found, .found(syncedDoc))
        XCTAssertEqual(aliasCounter.value, 1, "iTunes alias lookup should run once and share results with supplemental")
    }

    func testLanguageEditionVersionSuffixAndBracketArtistVariants() {
        XCTAssertEqual(TextNormalizer.primaryTitle("THAT'S A NO NO - Japanese ver."), "THAT'S A NO NO")
        XCTAssertEqual(TextNormalizer.comparisonKey("THAT'S A NO NO - Japanese ver."), "thatsanono")
        XCTAssertEqual(TextNormalizer.languageEdition("THAT'S A NO NO - Japanese ver."), "ja")
        XCTAssertEqual(TextNormalizer.languageEdition("Moonlight - 中文版"), "zh")
        XCTAssertNil(TextNormalizer.languageEdition("I’m gonna TOESA (feat. Kian84)"))

        XCTAssertEqual(
            TextNormalizer.searchCleanedTitle("Ballad Medley ～Stuck In The Middle / Love, Maybe / DREAM～ (Live Version)"),
            "Ballad Medley Stuck In The Middle / Love, Maybe / DREAM"
        )
        XCTAssertEqual(TextNormalizer.searchCleanedTitle("I’m gonna TOESA"), "I'm gonna TOESA")
        XCTAssertTrue(TextNormalizer.artistVariants("Uu (刘梦妤)").contains("刘梦妤"))
        XCTAssertTrue(TextNormalizer.artistVariants("林宥嘉 (YOGA LIN)").contains("YOGA LIN"))

        let jpTrack = Track(id: "t1", title: "THAT'S A NO NO - Japanese ver.", artist: "ITZY", album: "", duration: 179)
        let koCand = LyricsCandidate(title: "THAT'S A NO NO", artist: "ITZY", album: "", duration: 180, hasSyncedLyrics: true)
        let jpCand = LyricsCandidate(title: "THAT'S A NO NO (Japanese ver.)", artist: "ITZY (있지)", album: "", duration: 180, hasSyncedLyrics: true)
        let zhCand = LyricsCandidate(title: "THAT'S A NO NO (中文版)", artist: "ITZY", album: "", duration: 180, hasSyncedLyrics: true)

        XCTAssertNil(LyricsMatcher.score(zhCand, for: jpTrack), "Conflicting language edition must be rejected")
        XCTAssertEqual(LyricsMatcher.bestIndex([koCand, jpCand], for: jpTrack), 1, "Matching Japanese edition must beat unmarked original")

        let origTrack = Track(id: "t2", title: "I’m gonna TOESA (feat. Kian84)", artist: "SOYEON", album: "", duration: 211.5)
        let jpTransCand = LyricsCandidate(title: "I'm Gonna Toesa (Japanese Version)", artist: "Soyeon", album: "", duration: 211, hasSyncedLyrics: true)
        let origCand = LyricsCandidate(title: "I’m gonna TOESA", artist: "SOYEON", album: "", duration: 211, hasSyncedLyrics: true)
        XCTAssertEqual(LyricsMatcher.bestIndex([jpTransCand, origCand], for: origTrack), 1, "Unmarked original must beat translated Japanese edition")
    }

    func testRevisionFiveNotFoundAndUnsyncedExpireAutomaticallyUnderRevisionSix() async throws {
        let cacheDir = directory.appendingPathComponent("Cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let isoNow = ISO8601DateFormatter().string(from: Date())
        let notFoundKey = "宿|廖静媛|245"
        let notFoundHash = StoredFileName.shortHash(of: notFoundKey)
        let notFoundJSON = """
        {"key":"\(notFoundKey)","storedAt":"\(isoNow)","lookupRevision":5}
        """
        try Data(notFoundJSON.utf8).write(to: cacheDir.appendingPathComponent("宿 - 廖静媛 [\(notFoundHash)].json"))

        let syncedKey = "清清如我|郁可唯|205"
        let syncedHash = StoredFileName.shortHash(of: syncedKey)
        let syncedJSON = """
        {"key":"\(syncedKey)","storedAt":"\(isoNow)","lookupRevision":5,"document":{"kind":"synced","source":"LRCLIB","lines":[{"id":0,"time":10,"text":"清清如我"}]}}
        """
        try Data(syncedJSON.utf8).write(to: cacheDir.appendingPathComponent("清清如我 - 郁可唯 [\(syncedHash)].json"))

        let store = LyricsStore(rootDirectory: directory)
        let staleMiss = await store.cachedEntry(for: notFoundKey)
        XCTAssertNil(staleMiss, "Revision-5 notFound cache entry must re-query automatically under revision 6")

        let preservedSynced = await store.cachedEntry(for: syncedKey)
        if case .document(let doc) = preservedSynced {
            XCTAssertEqual(doc.kind, .synced)
            XCTAssertEqual(doc.lines.first?.text, "清清如我")
        } else {
            XCTFail("Revision-5 synced cache entry must stay valid without re-downloading")
        }
    }

    func testKugouEdgeCasesEmptyTitleMalformedBase64PlaceholderAndManualHits() async throws {
        let countBox = LockedCounter()
        let emptyClient = MockSupplementalHTTPClient { _ in
            countBox.increment()
            return HTTPResponse(status: 200, data: Data("{}".utf8))
        }
        let provider = KugouLyricsProvider(
            client: emptyClient,
            pacer: RequestPacer(limit: 100, window: 60),
            userAgent: "LyrisTests"
        )

        // 1. Blank title makes zero network requests.
        let blankTrack = Track(id: "music:blank", title: "   ", artist: "廖静媛", album: "", duration: 200)
        let blankResult = try await provider.lyrics(for: blankTrack)
        XCTAssertEqual(blankResult, .notFound)
        let emptyManual = try await provider.hits(matching: "   ")
        XCTAssertTrue(emptyManual.isEmpty)
        XCTAssertEqual(countBox.value, 0)

        // 2. Malformed base64 and placeholder "纯音乐，请欣赏" are rejected; HTML entities decode cleanly.
        XCTAssertNil(try KugouLyricsProvider.parseDownloadedLRC(Data(#"{"content":"***not-base64***"}"#.utf8)))
        let placeholderDoc = LRCParser.parse("[00:00.00]此歌曲为没有填词的纯音乐，请欣赏", source: KugouLyricsProvider.sourceName)
        XCTAssertNil(KugouLyricsProvider.validatedDocument(placeholderDoc, trackDuration: 200, trackTitle: "宿"))
        let instDoc = KugouLyricsProvider.validatedDocument(placeholderDoc, trackDuration: 200, trackTitle: "宿 (伴奏)")
        XCTAssertEqual(instDoc?.kind, .instrumental)

        let cleanedEntities = KugouLyricsProvider.cleanLRCText("\u{FEFF}[00:05.00]That&apos;s a &quot;no&quot; &amp; go")
        XCTAssertEqual(cleanedEntities, "[00:05.00]That's a \"no\" & go")

        // 3. Manual search hits handle huge/non-numeric IDs safely without trapping and tag source as 酷狗词库.
        let lrcEncoded = Data("[00:10.00]手动命中第一句\n[00:15.00]手动命中第二句".utf8).base64EncodedString()
        let manualClient = MockSupplementalHTTPClient { req in
            if req.url.path.hasSuffix("/api/v3/search/song") {
                return HTTPResponse(status: 200, data: Data(#"{"data":{"info":[]}}"#.utf8))
            }
            if req.url.path.hasSuffix("/search") {
                let body = #"{"candidates":[{"id":"-9223372036854775808","accesskey":"K1","song":"宿","singer":"廖静媛","duration":244584,"score":60}]}"#
                return HTTPResponse(status: 200, data: Data(body.utf8))
            }
            return HTTPResponse(status: 200, data: Data(#"{"content":"\#(lrcEncoded)"}"#.utf8))
        }
        let manualProvider = KugouLyricsProvider(
            client: manualClient,
            pacer: RequestPacer(limit: 100, window: 60),
            userAgent: "LyrisTests"
        )
        let hits = try await manualProvider.hits(matching: "宿 廖静媛")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.source, KugouLyricsProvider.sourceName)
        XCTAssertEqual(hits.first?.isSynced, true)
        XCTAssertLessThan(hits.first?.id ?? 0, -1_000_000)
    }

    func testMusicLibraryMatcherIsolatesDistinctRecordingEditionsAndPrefersExactFullTitle() {
        let batterUpFavorites = [
            MusicLibraryCandidate(index: 0, title: "BATTER UP (Live Version)", artist: "BABYMONSTER", duration: 229.04, isLibraryKind: true),
            MusicLibraryCandidate(index: 1, title: "BATTER UP -JP Ver.", artist: "BABYMONSTER", duration: 188.80, isLibraryKind: true),
            MusicLibraryCandidate(index: 2, title: "BATTER UP", artist: "BABYMONSTER", duration: 188.18, isLibraryKind: true),
        ]

        // 7-member re-recording (188.88s, within 0.7s of the 6-member studio & JP versions!)
        // must NEVER match the 6-member original or JP edition when unadded.
        XCTAssertNil(
            MusicLibraryMatcher.bestMatchIndex(
                title: "BATTER UP (7 ver.)",
                artist: "BABYMONSTER",
                duration: 188.88,
                among: batterUpFavorites
            )
        )
        XCTAssertEqual(
            MusicLibraryMatcher.bestMatchIndex(
                title: "BATTER UP (Japanese Version)",
                artist: "BABYMONSTER",
                duration: 188.80,
                among: batterUpFavorites
            ),
            1
        )
        XCTAssertEqual(
            MusicLibraryMatcher.bestMatchIndex(
                title: "BATTER UP",
                artist: "BABYMONSTER",
                duration: 188.18,
                among: batterUpFavorites
            ),
            2
        )

        var withSevenVer = batterUpFavorites
        withSevenVer.append(
            MusicLibraryCandidate(index: 3, title: "BATTER UP (7 ver.)", artist: "BABYMONSTER", duration: 188.88, isLibraryKind: true)
        )
        XCTAssertEqual(
            MusicLibraryMatcher.bestMatchIndex(
                title: "BATTER UP (7 ver.)",
                artist: "BABYMONSTER",
                duration: 188.88,
                among: withSevenVer
            ),
            3
        )

        // Studio vs Live within 2.2s (`<= 3s` tolerance) must not cross-match.
        let sheeshCandidates = [
            MusicLibraryCandidate(index: 0, title: "SHEESH", artist: "BABYMONSTER", duration: 170.36, isLibraryKind: true),
            MusicLibraryCandidate(index: 1, title: "SHEESH (Live Version)", artist: "BABYMONSTER", duration: 172.55, isLibraryKind: true),
        ]
        XCTAssertEqual(
            MusicLibraryMatcher.bestMatchIndex(title: "SHEESH", artist: "BABYMONSTER", duration: 170.36, among: sheeshCandidates),
            0
        )
        XCTAssertEqual(
            MusicLibraryMatcher.bestMatchIndex(title: "SHEESH (Live)", artist: "BABYMONSTER", duration: 172.55, among: sheeshCandidates),
            1
        )
        XCTAssertNil(
            MusicLibraryMatcher.bestMatchIndex(
                title: "SHEESH (Live Version)",
                artist: "BABYMONSTER",
                duration: 172.55,
                among: [sheeshCandidates[0]]
            )
        )

        // Base titles containing words like "Live" or "Forever" must not trigger false edition tags.
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: "Live Forever").isEmpty)
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: "FOREVER (Remastered 2024)").isEmpty)
        XCTAssertEqual(MusicLibraryMatcher.recordingQualifiers(forTitle: "Live Forever (Live)"), ["live"])
        XCTAssertEqual(MusicLibraryMatcher.recordingQualifiers(forTitle: "FOREVER (Acoustic)"), ["acoustic"])
        XCTAssertEqual(MusicLibraryMatcher.recordingQualifiers(forTitle: "FOREVER (Club Mix)"), ["remix"])
        XCTAssertEqual(MusicLibraryMatcher.recordingQualifiers(forTitle: "宿 (伴奏)"), ["instrumental"])
        XCTAssertEqual(MusicLibraryMatcher.recordingQualifiers(forTitle: "宿 (钢琴版)"), ["ver:钢琴版"])

        // Exact full-title match beats stripped base-title match even with slightly larger duration gap.
        let ostCandidates = [
            MusicLibraryCandidate(index: 0, title: "宿", artist: "廖静媛", duration: 244.5, isLibraryKind: true),
            MusicLibraryCandidate(index: 1, title: "宿 (《斗破苍穹》陨落心炎插曲)", artist: "廖静媛", duration: 245.1, isLibraryKind: true),
        ]
        XCTAssertEqual(
            MusicLibraryMatcher.bestMatchIndex(
                title: "宿（《斗破苍穹》陨落心炎插曲）",
                artist: "廖静媛",
                duration: 244.5,
                among: ostCandidates
            ),
            1
        )
    }

    func testFavoriteSongsLocalizedPlaylistNamesAndPlaylistAddHint() {
        for name in ["喜爱歌曲", "喜愛的歌曲", "喜愛歌曲", "Favorite Songs", "Favourite Songs", "お気に入りの曲", "즐겨찾는 노래"] {
            XCTAssertTrue(MusicPlaylist.isFavoriteSongsName(name), "Expected \(name) to be recognized as Favorite Songs")
        }
        XCTAssertFalse(MusicPlaylist.isFavoriteSongsName("周末开车"))

        let savedLanguage = L10n.language
        defer { L10n.language = savedLanguage }

        L10n.language = .chinese
        XCTAssertTrue(MusicPlaylistAddResult.libraryRequiredMessage.contains("♥"))
        XCTAssertTrue(MusicPlaylistAddResult.libraryRequiredMessage.contains("加入资料库"))
        L10n.language = .english
        XCTAssertTrue(MusicPlaylistAddResult.libraryRequiredMessage.contains("♥"))
        XCTAssertTrue(MusicPlaylistAddResult.libraryRequiredMessage.contains("Library"))
    }

    func testLanguageEditionAndQualifiersRejectBaseTitleFalsePositivesAndCatchStackedDashesAndCustomMixes() {
        // French/Spanish "en" or featured artist "JP" in base title + "(Single/Acoustic Version)"
        // must NOT false-positive as an English or Japanese language edition.
        XCTAssertNil(TextNormalizer.languageEdition("La Vie en Rose (Single Version)"))
        XCTAssertNil(TextNormalizer.languageEdition("Bailando en la Oscuridad (Live Version)"))
        XCTAssertNil(TextNormalizer.languageEdition("September (feat. JP Cooper) [Acoustic Version]"))
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: "La Vie en Rose (Single Version)").isEmpty)
        XCTAssertEqual(
            MusicLibraryMatcher.recordingQualifiers(forTitle: "September (feat. JP Cooper) [Acoustic Version]"),
            ["acoustic"]
        )
        XCTAssertEqual(
            MusicLibraryMatcher.bestMatchIndex(
                title: "La Vie en Rose (Single Version)",
                artist: "Édith Piaf",
                duration: 187.0,
                among: [MusicLibraryCandidate(index: 0, title: "La Vie en Rose", artist: "Edith Piaf", duration: 187.5, isLibraryKind: true)]
            ),
            0
        )

        // Stacked trailing dash suffixes (" - Live - 2024 Remaster", "-JP Ver. - 2024 Remaster")
        // must peel iteratively so inner live / language qualifiers are never hidden by outer remaster tags.
        XCTAssertEqual(MusicLibraryMatcher.recordingQualifiers(forTitle: "Song - Live - 2024 Remaster"), ["live"])
        XCTAssertEqual(TextNormalizer.languageEdition("BATTER UP -JP Ver. - 2024 Remaster"), "ja")
        XCTAssertEqual(MusicLibraryMatcher.recordingQualifiers(forTitle: "BATTER UP -JP Ver. - 2024 Remaster"), ["lang:ja"])
        XCTAssertNil(
            MusicLibraryMatcher.bestMatchIndex(
                title: "Song - Live - 2024 Remaster",
                artist: "Artist",
                duration: 200.0,
                among: [MusicLibraryCandidate(index: 0, title: "Song", artist: "Artist", duration: 200.5, isLibraryKind: true)]
            )
        )

        // Custom mixes ("Extended Mix", "Dub Mix", "2019 Mix") must be isolated from unmarked originals,
        // whereas generic "(Original Mix)" / "(Stereo Mix)" / "(2024 Remastered Mix)" match the studio track.
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: "Song (Original Mix)").isEmpty)
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: "Song (Stereo Mix)").isEmpty)
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: "Song (2024 Remastered Mix)").isEmpty)
        XCTAssertEqual(MusicLibraryMatcher.recordingQualifiers(forTitle: "Song (Extended Mix)"), ["mix:extended"])
        XCTAssertEqual(MusicLibraryMatcher.recordingQualifiers(forTitle: "Song (Dub Mix)"), ["mix:dub"])
        XCTAssertEqual(MusicLibraryMatcher.recordingQualifiers(forTitle: "Come Together (2019 Mix)"), ["mix:2019"])
    }

    func testMatchingIndicesFindsAllDuplicateReleasesAndSearchQueriesPrioritizeTitlePlusArtist() {
        // Real-world Favorite Songs duplicates (e.g. Single + Album releases of BABYMONSTER "FOREVER").
        let duplicates = [
            MusicLibraryCandidate(index: 0, title: "FOREVER (Live Version)", artist: "BABYMONSTER", duration: 214.0, isLibraryKind: true),
            MusicLibraryCandidate(index: 1, title: "FOREVER", artist: "BABYMONSTER", duration: 212.734, isLibraryKind: true),
            MusicLibraryCandidate(index: 2, title: "FOREVER", artist: "BABYMONSTER", duration: 212.734, isLibraryKind: true),
        ]
        XCTAssertEqual(
            MusicLibraryMatcher.matchingIndices(
                title: "FOREVER",
                artist: "BABYMONSTER",
                duration: 212.734,
                among: duplicates
            ),
            [1, 2]
        )

        // Combined `title + artist` queries come first (`namesOnly == false`) so 1-character titles
        // like "我" by "JOLIN蔡依林" / "岑宁儿" narrow inside Music.app instead of truncating at 60 items.
        let jolinQueries = MusicLibraryMatcher.searchQueries(forTitle: "我", artist: "JOLIN蔡依林")
        XCTAssertEqual(jolinQueries.first, MusicLibrarySearchQuery(term: "我 JOLIN蔡依林", namesOnly: false))
        XCTAssertTrue(jolinQueries.contains(MusicLibrarySearchQuery(term: "我 蔡依林", namesOnly: false)))
        XCTAssertTrue(jolinQueries.contains(MusicLibrarySearchQuery(term: "我", namesOnly: true)))

        XCTAssertTrue(MusicLibraryMatcher.isTitleCandidate("我", forTitle: "我"))
        XCTAssertFalse(MusicLibraryMatcher.isTitleCandidate("我要你", forTitle: "我"))
        XCTAssertFalse(MusicLibraryMatcher.isTitleCandidate("我 (Live)", forTitle: "我"))

        // Expanded localized Favorite Songs names + explicit 5th-field fallback in MusicPlaylistsOutput.
        for localeName in ["Brani preferiti", "Músicas favoritas", "Избранные песни", "เพลงโปรด", "الأغاني المفضلة"] {
            XCTAssertTrue(MusicPlaylist.isFavoriteSongsName(localeName))
        }
        let sep = String(MusicPlaylistsOutput.separator)
        let customLocaleRaw = [
            "P1\(sep)My Roadtrip\(sep)12\(sep)true",
            "P2\(sep)Renamed Favorites Smart List\(sep)800\(sep)false\(sep)true",
        ].joined(separator: "\n")
        let parsed = MusicPlaylistsOutput.parse(customLocaleRaw)
        XCTAssertEqual(parsed.first?.id, "P2")
        XCTAssertEqual(parsed.first?.isFavorites, true)
        XCTAssertNotEqual(MusicFavoriteResult.interrupted, .requiresLibrary)
    }

    // MARK: - Cross-Region Apple Music Artwork Lookup, Edition Isolation & Coalesced Cache

    func testArtworkURLResolvesMandopopThroughTWFirstWhenCNIsEmptyAndUSIsEnglish() async throws {
        let queriedCountries = LockedArray<String>()
        let client = MockSupplementalHTTPClient { request in
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let q = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            if let country = q["country"] {
                queriedCountries.append(country)
            }
            if request.url.path == "/search" {
                switch q["country"] {
                case "cn":
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
                case "jp":
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1305657769,"trackName":"那個女孩 (feat. 盧廣仲)","artistName":"デビット・タオ","collectionName":"再見你好嗎","trackTimeMillis":267300,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music118/v4/jp/cover.jpg/100x100bb.jpg"}]}"#.utf8))
                case "tw", "hk":
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1305657769,"trackName":"那個女孩 (feat. 盧廣仲)","artistName":"陶喆","collectionName":"再見你好嗎","trackTimeMillis":267300,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music118/v4/tw/cover.jpg/100x100bb.jpg"}]}"#.utf8))
                case "us":
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1305657769,"trackName":"What a Girl (feat. Crowd Lu)","artistName":"David Tao","collectionName":"Hello Goodbye","trackTimeMillis":267300,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music118/v4/us/cover.jpg/100x100bb.jpg"}]}"#.utf8))
                default:
                    break
                }
            }
            return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
        }

        let resolver = ITunesAliasResolver(
            client: client,
            pacer: RequestPacer(limit: 100, window: 60),
            userAgent: "LyrisTests"
        )
        let track = Track(
            id: "music:url-tao",
            title: "那个女孩 (feat. 卢广仲)",
            artist: "陶喆",
            album: "再见你好吗",
            duration: 267
        )
        let cover = try await resolver.artworkURL(for: track)
        XCTAssertEqual(
            cover?.absoluteString,
            "https://is1-ssl.mzstatic.com/image/thumb/Music118/v4/tw/cover.jpg/600x600bb.jpg"
        )
        XCTAssertEqual(
            queriedCountries.values,
            ["tw"],
            "Mandopop tracks should hit TW first without wasting RequestPacer quota on empty CN or katakana JP queries"
        )

        // Multi-artist Apple Music credit ("陶喆 & 卢广仲") must also match lead artist "陶喆".
        let collabCredit = Track(
            id: "music:url-tao-collab",
            title: "那个女孩",
            artist: "陶喆 & 卢广仲",
            album: "再见你好吗",
            duration: 267
        )
        let collabCover = try await resolver.artworkURL(for: collabCredit)
        XCTAssertEqual(
            collabCover?.absoluteString,
            "https://is1-ssl.mzstatic.com/image/thumb/Music118/v4/tw/cover.jpg/600x600bb.jpg"
        )
    }

    func testArtworkURLHandlesLatinTitleWithChineseArtistAndCrossStorefrontVerification() async throws {
        let requestCount = LockedCounter()
        let client = MockSupplementalHTTPClient { request in
            requestCount.increment()
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let q = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            if request.url.path == "/search" {
                switch (q["country"], q["term"]) {
                case ("tw", "I'm O.K. 陶喆"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":905206480,"trackName":"I'm O.K.","artistName":"陶喆","collectionName":"I'm O.K.","trackTimeMillis":255700,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/imok/100x100bb.jpg"}]}"#.utf8))
                case ("us", "I'm O.K. 陶喆"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1807733311,"trackName":"On My Way","artistName":"David Tao","collectionName":"STUPID POP SONGS","trackTimeMillis":265500,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/wrong/100x100bb.jpg"}]}"#.utf8))
                case ("hk", "Rhythm of the Rain 周杰倫"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1721458367,"trackName":"聽見下雨的聲音","artistName":"周杰倫","collectionName":"哎呦,不錯哦","trackTimeMillis":279400,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/rain/100x100bb.jpg"}]}"#.utf8))
                case ("tw", "那个女孩 David Tao"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1305657769,"trackName":"那個女孩 (feat. 盧廣仲)","artistName":"陶喆","collectionName":"再見你好嗎","trackTimeMillis":267300,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/girl/100x100bb.jpg"}]}"#.utf8))
                case ("tw", "Love 劉力揚"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":545585730,"trackName":"談感情","artistName":"劉力揚","collectionName":"旅途","trackTimeMillis":250773,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/wrong-love/100x100bb.jpg"}]}"#.utf8))
                default:
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
                }
            }
            if request.url.path == "/lookup" {
                switch (q["country"], q["id"]) {
                case ("us", "1721458367"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1721458367,"trackName":"Rhythm of the Rain","artistName":"Jay Chou","collectionName":"Aiyo, Not Bad","trackTimeMillis":279400,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/rain/100x100bb.jpg"}]}"#.utf8))
                case ("us", "1305657769"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1305657769,"trackName":"What a Girl (feat. Crowd Lu)","artistName":"David Tao","collectionName":"Hello Goodbye","trackTimeMillis":267300,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/girl/100x100bb.jpg"}]}"#.utf8))
                case ("us", "545585730"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":545585730,"trackName":"Talk About Love","artistName":"Jeno Liu","collectionName":"Journey","trackTimeMillis":250773,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/wrong-love/100x100bb.jpg"}]}"#.utf8))
                default:
                    break
                }
            }
            return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
        }

        let resolver = ITunesAliasResolver(
            client: client,
            pacer: RequestPacer(limit: 100, window: 60),
            userAgent: "LyrisTests"
        )

        // 0. Blank/whitespace title makes zero network requests.
        let blankCover = try await resolver.artworkURL(for: Track(id: "b", title: "   ", artist: "陶喆", album: "", duration: 200))
        XCTAssertNil(blankCover)
        XCTAssertEqual(requestCount.value, 0)

        // 1. Direct match in TW for Latin title + Chinese artist ("I'm O.K." / "陶喆").
        let imOK = Track(id: "m1", title: "I'm O.K.", artist: "陶喆", album: "", duration: 255.7)
        let imOKCover = try await resolver.artworkURL(for: imOK)
        XCTAssertEqual(imOKCover?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music/imok/600x600bb.jpg")

        // 2. Cross-storefront trackId verification: English title + Chinese artist ("Rhythm of the Rain" / "周杰倫").
        let jayRain = Track(id: "m2", title: "Rhythm of the Rain", artist: "周杰倫", album: "", duration: 279)
        let jayCover = try await resolver.artworkURL(for: jayRain)
        XCTAssertEqual(jayCover?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music/rain/600x600bb.jpg")

        // 3. Cross-storefront trackId verification: Chinese title + English artist ("那个女孩 (feat. 卢广仲)" / "David Tao").
        let mixedGirl = Track(id: "m3", title: "那个女孩 (feat. 卢广仲)", artist: "David Tao", album: "", duration: 267.3)
        let mixedCover = try await resolver.artworkURL(for: mixedGirl)
        XCTAssertEqual(mixedCover?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music/girl/600x600bb.jpg")

        // 4. Anti-hallucination: different song of identical duration by same artist must return nil when US title differs.
        let wrongLove = Track(id: "m4", title: "Love", artist: "劉力揚", album: "", duration: 250.7)
        let wrongCover = try await resolver.artworkURL(for: wrongLove)
        XCTAssertNil(wrongCover)
    }

    func testArtworkURLIsolatesLiveAndInstrumentalEditionsWithinTwoSeconds() async throws {
        let client = MockSupplementalHTTPClient { request in
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let q = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            if q["term"] == "SUGAR HONEY ICE TEA BABYMONSTER" {
                let body = """
                {"resultCount":2,"results":[
                  {"kind":"song","trackId":6774417990,"trackName":"SUGAR HONEY ICE TEA","artistName":"BABYMONSTER","collectionName":"SUGAR HONEY ICE TEA - Single","trackTimeMillis":178000,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/studio/100x100bb.jpg"},
                  {"kind":"song","trackId":6844440301,"trackName":"SUGAR HONEY ICE TEA (Live Version)","artistName":"BABYMONSTER","collectionName":"2026-27 BABYMONSTER WORLD TOUR [CHOOM] IN JAPAN","trackTimeMillis":179700,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/live-tour/100x100bb.jpg"}
                ]}
                """
                return HTTPResponse(status: 200, data: Data(body.utf8))
            }
            if q["term"] == "宿 廖静媛" {
                let body = """
                {"resultCount":2,"results":[
                  {"kind":"song","trackId":6828543837,"trackName":"宿 (伴奏)","artistName":"廖靜媛","collectionName":"鬥破蒼穹 年番原聲帶","trackTimeMillis":244950,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/inst/100x100bb.jpg"},
                  {"kind":"song","trackId":6828543748,"trackName":"宿 (《鬥破蒼穹》隕落心炎插曲)","artistName":"廖靜媛","collectionName":"鬥破蒼穹 年番原聲帶","trackTimeMillis":244500,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/vocal/100x100bb.jpg"}
                ]}
                """
                return HTTPResponse(status: 200, data: Data(body.utf8))
            }
            return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
        }

        let resolver = ITunesAliasResolver(
            client: client,
            pacer: RequestPacer(limit: 100, window: 60),
            userAgent: "LyrisTests"
        )

        // Even though studio (178.0s) is 0.8s away from 178.8s while Live (179.7s) is 0.9s away,
        // Live Version must pick the tour live cover and never the studio single cover.
        let liveTrack = Track(
            id: "music:shit-live",
            title: "SUGAR HONEY ICE TEA (Live Version)",
            artist: "BABYMONSTER",
            album: "2026-27 BABYMONSTER WORLD TOUR [춤 (CHOOM)] IN JAPAN",
            duration: 178.8
        )
        let liveCover = try await resolver.artworkURL(for: liveTrack)
        XCTAssertEqual(liveCover?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music/live-tour/600x600bb.jpg")

        // Even though 宿 (伴奏) (244.95s) is closer to 245.0s than vocal (244.50s),
        // vocal track must match vocal ID 6828543748 and never the instrumental!
        let ostVocal = Track(id: "music:ost", title: "宿 (《斗破苍穹》陨落心炎插曲)", artist: "廖静媛", album: "", duration: 245.0)
        let ostCover = try await resolver.artworkURL(for: ostVocal)
        XCTAssertEqual(ostCover?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music/vocal/600x600bb.jpg")
    }

    func testSharedITunesResolverCoalescesConcurrentSearchAndDoesNotCacheErrors() async throws {
        let searchHits = LockedCounter()
        let lookupHits = LockedCounter()
        let failFirst = LockedFlag(true)

        let client = MockSupplementalHTTPClient { request in
            if failFirst.takeAndClear() {
                return HTTPResponse(status: 503, data: Data())
            }
            if request.url.path == "/search" {
                searchHits.increment()
                try await Task.sleep(nanoseconds: 50_000_000)
                return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1305657769,"trackName":"那個女孩 (feat. 盧廣仲)","artistName":"陶喆","collectionName":"再見你好嗎","trackTimeMillis":267300,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music118/v4/tw/cover.jpg/100x100bb.jpg"}]}"#.utf8))
            }
            if request.url.path == "/lookup" {
                lookupHits.increment()
                return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1305657769,"trackName":"What a Girl (feat. Crowd Lu)","artistName":"David Tao","collectionName":"Hello Goodbye","trackTimeMillis":267300,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music118/v4/us/cover.jpg/100x100bb.jpg"}]}"#.utf8))
            }
            return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
        }

        let resolver = ITunesAliasResolver(
            client: client,
            pacer: RequestPacer(limit: 100, window: 60),
            userAgent: "LyrisTests"
        )
        let track = Track(
            id: "music:tao",
            title: "那个女孩 (feat. 卢广仲)",
            artist: "陶喆",
            album: "再见你好吗",
            duration: 267
        )

        // 1. Transient 503 fails once and is NOT cached.
        do {
            _ = try await resolver.artworkURL(for: track)
            XCTFail("Expected initial 503 error")
        } catch LyricsProviderError.server(let status) {
            XCTAssertEqual(status, 503)
        }

        // 2. Concurrent `artworkURL` + `aliases` coalesce the exact same TW `/search` into ONE HTTP request;
        //    cancelling a third concurrent waiter mid-flight must NOT abort the surviving two waiters.
        let cancelledTask = Task { try await resolver.artworkURL(for: track) }
        try await Task.sleep(nanoseconds: 5_000_000)
        async let coverTask = resolver.artworkURL(for: track)
        async let aliasesTask = resolver.aliases(for: track)
        try await Task.sleep(nanoseconds: 5_000_000)
        cancelledTask.cancel()

        let (cover, aliases) = try await (coverTask, aliasesTask)

        XCTAssertEqual(cover?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music118/v4/tw/cover.jpg/600x600bb.jpg")
        XCTAssertEqual(aliases, [TrackAlias(title: "What a Girl (feat. Crowd Lu)", artist: "David Tao", album: "Hello Goodbye")])
        XCTAssertEqual(searchHits.value, 1, "Concurrent artworkURL + aliases must share the single TW search request")
        XCTAssertEqual(lookupHits.value, 1)

        // 3. Replaying hits the in-memory response cache with zero extra HTTP calls.
        let cachedCover = try await resolver.artworkURL(for: track)
        let cachedAliases = try await resolver.aliases(for: track)
        XCTAssertEqual(cachedCover, cover)
        XCTAssertEqual(cachedAliases, aliases)
        XCTAssertEqual(searchHits.value, 1)
        XCTAssertEqual(lookupHits.value, 1)
    }

    // MARK: - US Apple Music Romanized Artist / Pure-Latin Catalogue & Separate Regional Album Releases

    func testUSAppleMusicCJKTitleWithRomanizedArtistResolvesNativeArtistAndFindsSyncedLyrics() async throws {
        let muggleLRC = Data("[00:14.20]落寞随指尖飘洒\n[03:45.57]轮到我就尽快接受它".utf8).base64EncodedString()
        let wrongMuggleLRC = Data("[00:10.00]木可的另一首同名歌\n[03:45.00]错误歌词".utf8).base64EncodedString()

        let client = MockSupplementalHTTPClient { request in
            let path = request.url.path
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let q = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })

            // 1. Live case A: "Leave (離開)" by "Claire Kuo" (album "我不想忘記你", 261.68s).
            // LRCLIB has nothing under "Claire Kuo", only under "Leave" / "郭靜" (262.0s).
            if path.hasSuffix("/api/get") {
                return HTTPResponse(status: 404, data: Data())
            }
            if path.hasSuffix("/api/search") {
                if q["artist_name"] == "郭靜" || (q["q"] ?? "").contains("郭靜") {
                    let body = """
                    [{"id":30339887,"trackName":"Leave","artistName":"郭靜","albumName":"我不想忘記你","duration":262.0,"syncedLyrics":"[00:30.73]Oh 淚水 是一種防備\\n[03:59.81]我還是愛著你"}]
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                }
                return HTTPResponse(status: 200, data: Data("[]".utf8))
            }

            // iTunes Search & Lookup
            if request.url.host == "itunes.apple.com", path == "/search" {
                switch (q["country"], q["term"]) {
                case ("tw", "Leave Claire Kuo"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":535406239,"trackName":"\u00a0Leave (離開)","artistName":"郭靜","collectionName":"我不想忘記你","trackTimeMillis":261685}]}"#.utf8))
                case ("tw", "麻瓜 Angela Chang"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1786800323,"trackName":"麻瓜","artistName":"張韶涵","collectionName":"與世之爭","trackTimeMillis":244600}]}"#.utf8))
                default:
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
                }
            }
            if request.url.host == "itunes.apple.com", path == "/lookup" {
                switch (q["country"], q["id"]) {
                case ("us", "535406239"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":535406239,"trackName":"Leave (離開)","artistName":"Claire Kuo","collectionName":"我不想忘記你","trackTimeMillis":261685}]}"#.utf8))
                case ("us", "1786800323"):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1786800323,"trackName":"麻瓜","artistName":"Angela Chang","collectionName":"【与世之争】· 上 - EP","trackTimeMillis":244600}]}"#.utf8))
                default:
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
                }
            }

            // 2. Live case B: "麻瓜" by "Angela Chang" (244.60s, missing from LRCLIB, present on Kugou under Simplified "张韶涵").
            // Put an unrelated same-length "麻瓜" by "木可" FIRST in Kugou's response to prove artist alias ("張韶涵" -> "张韶涵") outranks it!
            if path.hasSuffix("/api/v3/search/song") {
                if q["keyword"] == "麻瓜 张韶涵" {
                    let body = """
                    {"status":1,"data":{"info":[
                      {"songname":"麻瓜","singername":"木可","album_name":"破","duration":245,"hash":"WRONGHASH"},
                      {"songname":"麻瓜","singername":"张韶涵","album_name":"与世之争","duration":244,"hash":"ANGELAHASH"}
                    ]}}
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                }
                return HTTPResponse(status: 200, data: Data(#"{"status":1,"data":{"info":[]}}"#.utf8))
            }
            if path.hasSuffix("/search") {
                let isAngela = q["hash"] == "ANGELAHASH"
                let key = isAngela ? "ANGELAKEY" : "WRONGKEY"
                let singer = isAngela ? "张韶涵" : "木可"
                let body = """
                {"status":200,"candidates":[{"id":"270608229","accesskey":"\(key)","song":"麻瓜","singer":"\(singer)","duration":244636,"score":60}]}
                """
                return HTTPResponse(status: 200, data: Data(body.utf8))
            }
            if path.hasSuffix("/download") {
                let encoded = q["accesskey"] == "ANGELAKEY" ? muggleLRC : wrongMuggleLRC
                return HTTPResponse(status: 200, data: Data(#"{"status":200,"fmt":"lrc","content":"\#(encoded)"}"#.utf8))
            }
            return HTTPResponse(status: 404, data: Data())
        }

        let store = LyricsStore(rootDirectory: directory)
        let pacer = RequestPacer(limit: 200, window: 60)
        let aliases = ITunesAliasResolver(client: client, pacer: pacer, userAgent: "LyrisTests")
        let lrclib = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let kugou = KugouLyricsProvider(client: client, pacer: pacer, userAgent: "LyrisTests")
        let service = LyricsService(provider: lrclib, store: store, aliases: aliases, supplemental: kugou)

        // Case A: "Leave (離開)" by "Claire Kuo" (with non-breaking space in iTunes response trimmed cleanly).
        let claireTrack = Track(
            id: "music:url-claire",
            title: "Leave (離開)",
            artist: "Claire Kuo",
            album: "",
            duration: 261.684
        )
        let claireResolved = try await aliases.aliases(for: claireTrack)
        XCTAssertEqual(claireResolved.first, TrackAlias(title: "Leave (離開)", artist: "郭靜", album: "我不想忘記你"))

        let claireLyrics = try await service.lyrics(for: claireTrack)
        guard case .found(let claireDoc) = claireLyrics else {
            return XCTFail("Expected Leave (離開) by Claire Kuo to resolve 郭靜 and match LRCLIB 262.0s synced lyrics")
        }
        XCTAssertEqual(claireDoc.kind, .synced)
        XCTAssertEqual(claireDoc.lines.first?.text, "Oh 淚水 是一種防備")

        // Case B: "麻瓜" by "Angela Chang" (album mismatching EP vs LP) simplifies "張韶涵" -> "张韶涵" on Kugou
        // even though "麻瓜" itself has no Simplified/Traditional diff, and beats same-duration "木可".
        let angelaTrack = Track(
            id: "music:url-angela",
            title: "麻瓜",
            artist: "Angela Chang",
            album: "【与世之争】· 上 - EP",
            duration: 244.599
        )
        let angelaLyrics = try await service.lyrics(for: angelaTrack)
        guard case .found(let angelaDoc) = angelaLyrics else {
            return XCTFail("Expected 麻瓜 by Angela Chang to resolve 張韶涵 -> 张韶涵 on Kugou")
        }
        XCTAssertEqual(angelaDoc.kind, .synced)
        XCTAssertEqual(angelaDoc.source, KugouLyricsProvider.sourceName)
        XCTAssertEqual(angelaDoc.lines.first?.text, "落寞随指尖飘洒")
    }

    func testUSAppleMusicPureLatinCatalogueAndMixedScriptArtistRetentionAndWholeAlbumFingerprint() async throws {
        let fallingLRC = Data("[00:18.00]慢慢往下坠\n[04:20.00]不再防备".utf8).base64EncodedString()
        let algtrLRC = Data("[00:15.00]有吗炒面\n[03:45.00]夜里上线".utf8).base64EncodedString()

        let client = MockSupplementalHTTPClient { request in
            let path = request.url.path
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let q = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })

            if path.hasSuffix("/api/get") {
                return HTTPResponse(status: 404, data: Data())
            }
            if path.hasSuffix("/api/search") {
                // Good Day / IU: LRCLIB indexes Korean title "좋은 날" with English artist "IU" and 1.64s length gap!
                if q["track_name"] == "좋은 날" {
                    let body = """
                    [{"id":901,"trackName":"좋은 날","artistName":"IU","albumName":"","duration":235.2,"syncedLyrics":"[00:16.00]어쩜 이렇게 하늘은 더 파란 건지\\n[03:40.00]나는요 오빠가 좋은 걸"}]
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                }
                // Fairy Tale / Yoga Lin -> 說謊 / 林宥嘉 via whole-album duration fingerprint!
                if q["track_name"] == "說謊" || q["track_name"] == "说谎" {
                    let body = """
                    [{"id":902,"trackName":"說謊","artistName":"林宥嘉","albumName":"感官/世界","duration":264.16,"syncedLyrics":"[00:22.00]是有過幾個不錯對象\\n[04:10.00]我沒有說謊"}]
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                }
                return HTTPResponse(status: 200, data: Data("[]".utf8))
            }

            if path == "/search", q["country"] == "us" {
                switch q["term"] {
                case "Falling Shara Lin":
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1702982982,"trackName":"Falling","artistName":"Shara Lin","collectionName":"Falling","trackTimeMillis":308008,"primaryGenreName":"Mandopop"}]}"#.utf8))
                case "Algtr Lexie Liu":
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1547765556,"trackName":"Algtr","artistName":"Lexie Liu","collectionName":"Gone Gold","trackTimeMillis":253888,"primaryGenreName":"Singer/Songwriter"}]}"#.utf8))
                case "Good Day IU":
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":409076748,"trackName":"Good Day","artistName":"IU","collectionName":"Real","trackTimeMillis":233560,"primaryGenreName":"K-Pop"}]}"#.utf8))
                case "Fairy Tale Yoga Lin":
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":464207307,"artistId":436847316,"collectionId":464207290,"discNumber":1,"trackNumber":6,"trackCount":4,"releaseDate":"2009-10-30T07:00:00Z","trackName":"Fairy Tale","artistName":"Yoga Lin","collectionName":"Senses Around","trackTimeMillis":264160,"primaryGenreName":"Mandopop"}]}"#.utf8))
                case "Unmatched Track Yoga Lin":
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":999901,"artistId":436847316,"collectionId":999900,"discNumber":1,"trackNumber":6,"trackCount":4,"releaseDate":"2011-05-06T07:00:00Z","trackName":"Unmatched Track","artistName":"Yoga Lin","collectionName":"Other Album","trackTimeMillis":264160,"primaryGenreName":"Mandopop"}]}"#.utf8))
                default:
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
                }
            }

            if request.url.host == "itunes.apple.com", path == "/lookup" {
                switch (q["country"], q["id"], q["entity"]) {
                case ("tw", "1702982982", nil):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1702982982,"trackName":"墜","artistName":"林逸欣","collectionName":"墜","trackTimeMillis":308008}]}"#.utf8))
                case ("tw", "1547765556", nil):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":1547765556,"trackName":"有嗎炒麵","artistName":"劉柏辛Lexie","collectionName":"上線了","trackTimeMillis":253888}]}"#.utf8))
                case ("kr", "409076748", nil):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":409076748,"trackName":"좋은 날","artistName":"아이유","collectionName":"Real","trackTimeMillis":233560}]}"#.utf8))
                case ("us", "464207290", "song"):
                    let body = """
                    {"resultCount":5,"results":[
                      {"wrapperType":"collection","collectionId":464207290,"trackCount":4},
                      {"kind":"song","trackId":1,"discNumber":1,"trackNumber":1,"trackName":"Intro","artistName":"Yoga Lin","trackTimeMillis":195000},
                      {"kind":"song","trackId":2,"discNumber":1,"trackNumber":2,"trackName":"Dejavu","artistName":"Yoga Lin","trackTimeMillis":230000},
                      {"kind":"song","trackId":3,"discNumber":1,"trackNumber":3,"trackName":"Another","artistName":"Yoga Lin","trackTimeMillis":248000},
                      {"kind":"song","trackId":464207307,"discNumber":1,"trackNumber":6,"trackName":"Fairy Tale","artistName":"Yoga Lin","trackTimeMillis":264160}
                    ]}
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                case ("us", "999900", "song"):
                    // Different album where only track #6 happens to share 264.16s, while tracks 1..3 differ wildly!
                    let body = """
                    {"resultCount":5,"results":[
                      {"wrapperType":"collection","collectionId":999900,"trackCount":4},
                      {"kind":"song","trackId":91,"discNumber":1,"trackNumber":1,"trackName":"A","artistName":"Yoga Lin","trackTimeMillis":120000},
                      {"kind":"song","trackId":92,"discNumber":1,"trackNumber":2,"trackName":"B","artistName":"Yoga Lin","trackTimeMillis":140000},
                      {"kind":"song","trackId":93,"discNumber":1,"trackNumber":3,"trackName":"C","artistName":"Yoga Lin","trackTimeMillis":160000},
                      {"kind":"song","trackId":999901,"discNumber":1,"trackNumber":6,"trackName":"Unmatched Track","artistName":"Yoga Lin","trackTimeMillis":264160}
                    ]}
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                case ("tw", "436847316", "album"):
                    let body = """
                    {"resultCount":2,"results":[
                      {"wrapperType":"collection","collectionId":547158777,"collectionName":"感官/世界","trackCount":4,"releaseDate":"2009-10-30T07:00:00Z"}
                    ]}
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                case ("tw", "547158777", "song"):
                    let body = """
                    {"resultCount":5,"results":[
                      {"wrapperType":"collection","collectionId":547158777,"trackCount":4},
                      {"kind":"song","trackId":51,"discNumber":1,"trackNumber":1,"trackName":"關於我","artistName":"林宥嘉","trackTimeMillis":195000},
                      {"kind":"song","trackId":52,"discNumber":1,"trackNumber":2,"trackName":"解High人","artistName":"林宥嘉","trackTimeMillis":230000},
                      {"kind":"song","trackId":53,"discNumber":1,"trackNumber":3,"trackName":"看見什麼吃什麼","artistName":"林宥嘉","trackTimeMillis":248000},
                      {"kind":"song","trackId":56,"discNumber":1,"trackNumber":6,"trackName":"說謊","artistName":"林宥嘉","collectionName":"感官/世界","trackTimeMillis":264160}
                    ]}
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                default:
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
                }
            }

            if path.hasSuffix("/api/v3/search/song") {
                if q["keyword"] == "坠 林逸欣" {
                    let body = #"{"status":1,"data":{"info":[{"songname":"坠","singername":"林逸欣","album_name":"坠","duration":308,"hash":"FALLHASH"}]}}"#
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                }
                if q["keyword"] == "有吗炒面 刘柏辛" {
                    let body = #"{"status":1,"data":{"info":[{"songname":"有吗炒面","singername":"刘柏辛","album_name":"上线了","duration":254,"hash":"ALGTRHASH"}]}}"#
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                }
                return HTTPResponse(status: 200, data: Data(#"{"status":1,"data":{"info":[]}}"#.utf8))
            }
            if path.hasSuffix("/search") {
                if q["hash"] == "FALLHASH" {
                    return HTTPResponse(status: 200, data: Data(#"{"status":200,"candidates":[{"id":"1","accesskey":"FALLKEY","song":"坠","singer":"林逸欣","duration":308000,"score":60}]}"#.utf8))
                }
                if q["hash"] == "ALGTRHASH" {
                    return HTTPResponse(status: 200, data: Data(#"{"status":200,"candidates":[{"id":"2","accesskey":"ALGTRKEY","song":"有吗炒面","singer":"刘柏辛","duration":253900,"score":60}]}"#.utf8))
                }
                return HTTPResponse(status: 200, data: Data(#"{"status":200,"candidates":[]}"#.utf8))
            }
            if path.hasSuffix("/download") {
                let encoded = q["accesskey"] == "FALLKEY" ? fallingLRC : algtrLRC
                return HTTPResponse(status: 200, data: Data(#"{"status":200,"fmt":"lrc","content":"\#(encoded)"}"#.utf8))
            }
            return HTTPResponse(status: 404, data: Data())
        }

        let store = LyricsStore(rootDirectory: directory)
        let pacer = RequestPacer(limit: 200, window: 60)
        let aliases = ITunesAliasResolver(client: client, pacer: pacer, userAgent: "LyrisTests")
        let lrclib = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let kugou = KugouLyricsProvider(client: client, pacer: pacer, userAgent: "LyrisTests")
        let service = LyricsService(provider: lrclib, store: store, aliases: aliases, supplemental: kugou)

        // 1. Live case C: "Falling" by "Shara Lin" (100% pure-Latin US metadata) -> "墜" / "林逸欣" -> Kugou "坠 林逸欣".
        let shara = Track(id: "music:url-shara", title: "Falling", artist: "Shara Lin", album: "Falling", duration: 308.007)
        guard case .found(let sharaDoc) = try await service.lyrics(for: shara) else {
            return XCTFail("Expected Falling by Shara Lin to resolve 墜 / 林逸欣 and find Kugou synced LRC")
        }
        XCTAssertEqual(sharaDoc.kind, .synced)
        XCTAssertEqual(sharaDoc.lines.first?.text, "慢慢往下坠")

        // 2. Non-Asian US genre ("Singer/Songwriter"): "Algtr" by "Lexie Liu" -> "有嗎炒麵" / "劉柏辛Lexie" -> Kugou "有吗炒面 刘柏辛".
        let lexie = Track(id: "music:url-lexie", title: "Algtr", artist: "Lexie Liu", album: "Gone Gold", duration: 253.89)
        guard case .found(let lexieDoc) = try await service.lyrics(for: lexie) else {
            return XCTFail("Expected Algtr by Lexie Liu to resolve 有嗎炒麵 / 劉柏辛Lexie and match Simplified 刘柏辛")
        }
        XCTAssertEqual(lexieDoc.kind, .synced)
        XCTAssertEqual(lexieDoc.lines.first?.text, "有吗炒面")

        // 3. Mixed-script retention: "Good Day" by "IU" resolves KR alias ("좋은 날" / "아이유"), and still matches
        // LRCLIB record ("좋은 날" / "IU", 235.2s, 1.64s diff) because original artist "IU" is retained as collaborator!
        let iu = Track(id: "music:url-iu", title: "Good Day", artist: "IU", album: "Real", duration: 233.56)
        guard case .found(let iuDoc) = try await service.lyrics(for: iu) else {
            return XCTFail("Expected Good Day by IU to retain original artist IU when matching Korean title 좋은 날")
        }
        XCTAssertEqual(iuDoc.kind, .synced)
        XCTAssertTrue(iuDoc.lines.first?.text.contains("하늘은") == true)

        // 4. Separate regional album upload: "Fairy Tale" by "Yoga Lin" ("Senses Around" #6) matches "感官/世界" #6 ("說謊") via whole-album fingerprint.
        let yoga = Track(id: "music:url-yoga", title: "Fairy Tale", artist: "Yoga Lin", album: "Senses Around", duration: 264.16)
        guard case .found(let yogaDoc) = try await service.lyrics(for: yoga) else {
            return XCTFail("Expected Fairy Tale by Yoga Lin to verify whole-album fingerprint and resolve 說謊")
        }
        XCTAssertEqual(yogaDoc.kind, .synced)
        XCTAssertEqual(yogaDoc.lines.last?.text, "我沒有說謊")

        // 5. Anti-hallucination: when whole-album slot durations do NOT match >= 75%, separate album lookup refuses to guess.
        let mismatchedAlbum = Track(id: "music:url-bad", title: "Unmatched Track", artist: "Yoga Lin", album: "Other Album", duration: 264.16)
        let badAliases = try await aliases.aliases(for: mismatchedAlbum)
        XCTAssertTrue(badAliases.isEmpty, "Must reject separate regional album when sibling track durations do not match")
    }

    func testMidWordParenthesesShortLanguageTagsSemicolonCreditsAndRevisionSevenCacheInvalidation() async throws {
        // 1. Mid-word stylized parentheses ("Ho(l)e") stay intact in primaryTitle instead of collapsing to "Hoe",
        //    while "(Untitled)" stays "(Untitled)" and "[Alexandros]" matches "Alexandros".
        XCTAssertEqual(TextNormalizer.primaryTitle("Ho(l)e"), "Ho(l)e")
        XCTAssertTrue(TextNormalizer.titleVariants("Ho(l)e").contains("Hole"))
        XCTAssertEqual(TextNormalizer.primaryTitle("(Untitled)"), "(Untitled)")
        XCTAssertEqual(TextNormalizer.comparisonKey("[Alexandros]"), TextNormalizer.comparisonKey("Alexandros"))

        let holeTrack = Track(id: "music:hole", title: "Ho(l)e", artist: "Whyte", album: "", duration: 192.0)
        let holeLRCLIB = LyricsCandidate(title: "Ho(l)e", artist: "?te", album: "", duration: 192.0, hasSyncedLyrics: true)
        let holeKugou = LyricsCandidate(title: "Ho (l) e", artist: "壞特？te", album: "", duration: 191.5, hasSyncedLyrics: true)
        let holeUnwrapped = LyricsCandidate(title: "Hole", artist: "Whyte", album: "", duration: 192.0, hasSyncedLyrics: true)
        XCTAssertGreaterThanOrEqual(LyricsMatcher.score(holeLRCLIB, for: holeTrack) ?? 0, LyricsMatcher.minimumScore)
        XCTAssertGreaterThanOrEqual(LyricsMatcher.score(holeKugou, for: holeTrack) ?? 0, LyricsMatcher.minimumScore)
        XCTAssertGreaterThanOrEqual(LyricsMatcher.score(holeUnwrapped, for: holeTrack) ?? 0, LyricsMatcher.minimumScore)

        // 2. Trailing hashtag variant, compact feat. without space, invisible BOM/NBSP trimming, and semicolon multi-artist credits.
        XCTAssertEqual(TextNormalizer.primaryTitle("\u{FEFF}温柔 #MaydayBlue20th (feat.孙燕姿)"), "温柔 #MaydayBlue20th")
        XCTAssertEqual(TextNormalizer.primaryTitle("温柔 feat.孙燕姿"), "温柔")
        XCTAssertTrue(TextNormalizer.titleVariants("温柔 #MaydayBlue20th (feat.孙燕姿)").contains("温柔"))
        XCTAssertEqual(TextNormalizer.primaryArtist("林家謙；JACE 陳凱詠"), "林家謙")
        XCTAssertTrue(TextNormalizer.artistCollaborators("林家謙；JACE 陳凱詠").contains("陳凱詠"))

        // 3. Short HK/TW language tags ("斷點 (國)" vs "斷點 (粵)") without false positives on base titles ("中國話").
        XCTAssertEqual(TextNormalizer.languageEdition("斷點 (國)"), "zh")
        XCTAssertEqual(TextNormalizer.languageEdition("斷點 (粵)"), "yue")
        XCTAssertNil(TextNormalizer.languageEdition("中國話"))
        XCTAssertNil(TextNormalizer.languageEdition("英國人"))

        // 4. Short 2-letter ASCII artist "IU" must NOT substring-match inside "Lexie Liu" (+1.5 false artist credit),
        //    whereas 5-letter "JOLIN" still matches "Jolin Tsai".
        let iuTrack = Track(id: "music:iu", title: "X", artist: "IU", album: "", duration: 200)
        let lexieCand = LyricsCandidate(title: "X", artist: "Lexie Liu", album: "", duration: 202.5, hasSyncedLyrics: true)
        XCTAssertNil(LyricsMatcher.bestIndex([lexieCand], for: iuTrack), "IU must not receive false artist credit from Lexie Liu")

        let jolinTrack = Track(id: "music:jolin", title: "Accompany With Me", artist: "JOLIN", album: "Butterfly", duration: 260.4)
        let jolinCand = LyricsCandidate(title: "Accompany with Me", artist: "Jolin Tsai", album: "Butterfly", duration: 260.0, hasSyncedLyrics: true)
        XCTAssertEqual(LyricsMatcher.bestIndex([jolinCand], for: jolinTrack), 0)

        // 5. Revision-6 stale notFound cache entries expire automatically under revision 7,
        //    and manual LRC imported under a Chinese title on Spotify matches the English Apple Music alias.
        let cacheDir = directory.appendingPathComponent("Cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let isoNow = ISO8601DateFormatter().string(from: Date())
        let staleKey = "falling|sharalin|308"
        let staleHash = StoredFileName.shortHash(of: staleKey)
        try Data(#"{"key":"\#(staleKey)","storedAt":"\#(isoNow)","lookupRevision":6}"#.utf8)
            .write(to: cacheDir.appendingPathComponent("Falling - Shara Lin [\(staleHash)].json"))

        let store = LyricsStore(rootDirectory: directory)
        let expiredRev6 = await store.cachedEntry(for: staleKey)
        XCTAssertNil(expiredRev6, "Revision-6 notFound cache entry must re-query automatically under revision 7")

        let cnSpotifyTrack = Track(id: "spotify:track:jolin", title: "我的依賴", artist: "JOLIN蔡依林", album: "花蝴蝶", duration: 260.0)
        try await store.saveManualLyrics("[00:12.00]手动导入的依赖", for: cnSpotifyTrack.lyricsKey, title: cnSpotifyTrack.title, artist: cnSpotifyTrack.artist)
        let aliasCounter = LockedCounter()
        let service = LyricsService(
            provider: StubSupplementalProvider(mode: .result(.notFound)),
            store: store,
            aliases: CountingAliasResolver(
                counter: aliasCounter,
                aliases: [TrackAlias(title: "我的依賴", artist: "JOLIN蔡依林", album: "花蝴蝶")]
            )
        )
        let manualViaAlias = try await service.lyrics(for: jolinTrack)
        guard case .found(let manualDoc) = manualViaAlias else {
            return XCTFail("Expected manual LRC imported under Chinese title on Spotify to match English Apple Music track via alias")
        }
        XCTAssertEqual(manualDoc.source, LyricsDocument.manualSource)
        XCTAssertEqual(manualDoc.lines.first?.text, "手动导入的依赖")
        XCTAssertEqual(
            TextNormalizer.fallbackTraditionalCharacters.count,
            TextNormalizer.fallbackSimplifiedCharacters.count
        )
    }

    func testLatinTitleWithChineseArtistSeparateRegionalAlbumDeluxeTrackCountAndShortTitleAntiHijack() async throws {
        let client = MockSupplementalHTTPClient { request in
            let path = request.url.path
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let q = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })

            if path.hasSuffix("/api/get") {
                return HTTPResponse(status: 404, data: Data())
            }
            if path.hasSuffix("/api/search") {
                // Title-only LRCLIB search for "Feeling" returns an unrelated French song of identical 218.0s length!
                if q["track_name"] == "Feeling", q["artist_name"] == nil {
                    let body = """
                    [{"id":7095528,"trackName":"Feeling","artistName":"Youv Dee","albumName":"Pas d'Accord !","duration":218.0,"syncedLyrics":"[00:42.34]C'est si dur de ne pas en abuser"}]
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                }
                if q["track_name"] == "感同身受" {
                    let body = """
                    [{"id":8801,"trackName":"感同身受","artistName":"林宥嘉","albumName":"感官/世界","duration":218.1,"syncedLyrics":"[00:18.00]有誰流過眼淚 請說"}]
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                }
                if q["track_name"] == "禮物" || q["track_name"] == "礼物" {
                    let body = """
                    [{"id":8802,"trackName":"禮物","artistName":"劉力揚","albumName":"轉寄","duration":325.0,"syncedLyrics":"[00:24.00]終於可以在今天劃上句點"}]
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                }
                return HTTPResponse(status: 200, data: Data("[]".utf8))
            }

            if request.url.host == "itunes.apple.com", path == "/search" {
                switch (q["country"], q["term"]) {
                case ("jp", "Feeling 林宥嘉"):
                    // Real JP behaviour: returns English title + bilingual artist, whereas TW has a separate collectionId!
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":464207330,"artistId":436847316,"collectionId":464207290,"discNumber":1,"trackNumber":4,"trackCount":4,"releaseDate":"2009-10-30T07:00:00Z","trackName":"Feeling","artistName":"林宥嘉 (YOGA LIN)","collectionName":"Senses Around","trackTimeMillis":218093}]}"#.utf8))
                case ("us", "Gift 刘力扬"), ("us", "Gift Jeno Liu"):
                    // Real US behaviour: tagged "Pop" (not "Mandopop"), 4-track standard EP vs 6-track TW deluxe EP!
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":464248718,"artistId":545234363,"collectionId":464248712,"discNumber":1,"trackNumber":1,"trackCount":4,"releaseDate":"2009-11-06T07:00:00Z","trackName":"Gift","artistName":"Jeno Liu","collectionName":"Forward - EP","trackTimeMillis":324667,"primaryGenreName":"Pop"}]}"#.utf8))
                default:
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
                }
            }

            if request.url.host == "itunes.apple.com", path == "/lookup" {
                switch (q["country"], q["id"], q["entity"]) {
                case ("us", "464207330", nil):
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":1,"results":[{"kind":"song","trackId":464207330,"artistId":436847316,"collectionId":464207290,"discNumber":1,"trackNumber":4,"trackCount":4,"releaseDate":"2009-10-30T07:00:00Z","trackName":"Feeling","artistName":"Yoga Lin","collectionName":"Senses Around","trackTimeMillis":218093,"primaryGenreName":"Mandopop"}]}"#.utf8))
                case ("us", "464207290", "song"):
                    let body = """
                    {"resultCount":5,"results":[
                      {"wrapperType":"collection","collectionId":464207290,"trackCount":4},
                      {"kind":"song","trackId":1,"discNumber":1,"trackNumber":1,"trackName":"Intro","artistName":"Yoga Lin","trackTimeMillis":195000},
                      {"kind":"song","trackId":2,"discNumber":1,"trackNumber":2,"trackName":"Dejavu","artistName":"Yoga Lin","trackTimeMillis":230000},
                      {"kind":"song","trackId":3,"discNumber":1,"trackNumber":3,"trackName":"Another","artistName":"Yoga Lin","trackTimeMillis":248000},
                      {"kind":"song","trackId":464207330,"discNumber":1,"trackNumber":4,"trackName":"Feeling","artistName":"Yoga Lin","trackTimeMillis":218093}
                    ]}
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                case ("tw", "436847316", "album"):
                    let body = """
                    {"resultCount":2,"results":[
                      {"wrapperType":"collection","collectionId":547158777,"collectionName":"感官/世界","trackCount":4,"releaseDate":"2009-10-30T07:00:00Z"}
                    ]}
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                case ("tw", "547158777", "song"):
                    let body = """
                    {"resultCount":5,"results":[
                      {"wrapperType":"collection","collectionId":547158777,"trackCount":4},
                      {"kind":"song","trackId":51,"discNumber":1,"trackNumber":1,"trackName":"關於我","artistName":"林宥嘉","trackTimeMillis":195000},
                      {"kind":"song","trackId":52,"discNumber":1,"trackNumber":2,"trackName":"解High人","artistName":"林宥嘉","trackTimeMillis":230000},
                      {"kind":"song","trackId":53,"discNumber":1,"trackNumber":3,"trackName":"看見什麼吃什麼","artistName":"林宥嘉","trackTimeMillis":248000},
                      {"kind":"song","trackId":54,"discNumber":1,"trackNumber":4,"trackName":"感同身受","artistName":"林宥嘉","collectionName":"感官/世界","trackTimeMillis":218093}
                    ]}
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                case ("us", "464248712", "song"):
                    let body = """
                    {"resultCount":5,"results":[
                      {"wrapperType":"collection","collectionId":464248712,"trackCount":4},
                      {"kind":"song","trackId":464248718,"discNumber":1,"trackNumber":1,"trackName":"Gift","artistName":"Jeno Liu","trackTimeMillis":324667},
                      {"kind":"song","trackId":464248719,"discNumber":1,"trackNumber":2,"trackName":"Worship","artistName":"Jeno Liu","trackTimeMillis":191000},
                      {"kind":"song","trackId":464248720,"discNumber":1,"trackNumber":3,"trackName":"Alone","artistName":"Jeno Liu","trackTimeMillis":242000},
                      {"kind":"song","trackId":464248721,"discNumber":1,"trackNumber":4,"trackName":"Light Year","artistName":"Jeno Liu","trackTimeMillis":323840}
                    ]}
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                case ("tw", "545234363", "album"):
                    // TW Deluxe EP has 6 tracks (vs 4 in US) — within +/-4 bonus-track tolerance!
                    let body = """
                    {"resultCount":2,"results":[
                      {"wrapperType":"collection","collectionId":549388195,"collectionName":"轉寄 (豪華版)","trackCount":6,"releaseDate":"2009-11-06T07:00:00Z"}
                    ]}
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                case ("tw", "549388195", "song"):
                    let body = """
                    {"resultCount":7,"results":[
                      {"wrapperType":"collection","collectionId":549388195,"trackCount":6},
                      {"kind":"song","trackId":549388198,"discNumber":1,"trackNumber":1,"trackName":"禮物","artistName":"劉力揚","collectionName":"轉寄","trackTimeMillis":324667},
                      {"kind":"song","trackId":549388199,"discNumber":1,"trackNumber":2,"trackName":"崇拜你","artistName":"劉力揚","trackTimeMillis":191000},
                      {"kind":"song","trackId":549388200,"discNumber":1,"trackNumber":3,"trackName":"一個人就好","artistName":"劉力揚","trackTimeMillis":242000},
                      {"kind":"song","trackId":549388201,"discNumber":1,"trackNumber":4,"trackName":"寂寞光年","artistName":"劉力揚","trackTimeMillis":323840},
                      {"kind":"song","trackId":549388202,"discNumber":1,"trackNumber":5,"trackName":"Bonus 1","artistName":"劉力揚","trackTimeMillis":210000},
                      {"kind":"song","trackId":549388203,"discNumber":1,"trackNumber":6,"trackName":"Bonus 2","artistName":"劉力揚","trackTimeMillis":215000}
                    ]}
                    """
                    return HTTPResponse(status: 200, data: Data(body.utf8))
                default:
                    return HTTPResponse(status: 200, data: Data(#"{"resultCount":0,"results":[]}"#.utf8))
                }
            }
            return HTTPResponse(status: 200, data: Data(#"{"status":1,"data":{"info":[]},"candidates":[]}"#.utf8))
        }

        let store = LyricsStore(rootDirectory: directory)
        let pacer = RequestPacer(limit: 200, window: 60)
        let aliases = ITunesAliasResolver(client: client, pacer: pacer, userAgent: "LyrisTests")
        let lrclib = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let service = LyricsService(provider: lrclib, store: store, aliases: aliases)

        // 1. "Feeling" by "林宥嘉" must NOT be hijacked by Youv Dee's French rap "Feeling" (218.0s),
        //    and must recover "感同身受" even after JP lookup returns "Feeling" / "林宥嘉 (YOGA LIN)".
        let feeling = Track(id: "music:600", title: "Feeling", artist: "林宥嘉", album: "Senses Around", duration: 218.093)
        guard case .found(let feelingDoc) = try await service.lyrics(for: feeling) else {
            return XCTFail("Expected Feeling by 林宥嘉 to resolve 感同身受 and find synced Chinese lyrics")
        }
        XCTAssertEqual(feelingDoc.kind, .synced)
        XCTAssertEqual(feelingDoc.lines.first?.text, "有誰流過眼淚 請說")

        // 2. Both "Gift" / "刘力扬" (Chinese artist) and "Gift" / "Jeno Liu" (US "Pop" genre, 4 vs 6 deluxe trackCount)
        //    resolve "禮物" / "劉力揚" via whole-album slot fingerprint.
        let giftCN = Track(id: "music:125", title: "Gift", artist: "刘力扬", album: "Forward - EP", duration: 324.667)
        guard case .found(let giftCNDoc) = try await service.lyrics(for: giftCN) else {
            return XCTFail("Expected Gift by 刘力扬 to resolve 禮物 across 4-track US vs 6-track TW deluxe EP")
        }
        XCTAssertEqual(giftCNDoc.lines.first?.text, "終於可以在今天劃上句點")

        let giftUS = Track(id: "music:125us", title: "Gift", artist: "Jeno Liu", album: "Forward - EP", duration: 324.667)
        guard case .found(let giftUSDoc) = try await service.lyrics(for: giftUS) else {
            return XCTFail("Expected Gift by Jeno Liu (Pop genre) to resolve 禮物")
        }
        XCTAssertEqual(giftUSDoc.lines.first?.text, "終於可以在今天劃上句點")

        // 3. Anti-hijack guards when alias lookup is OFF:
        //    - Short title "麻瓜" by "Angela Chang" must NOT match unrelated singer "木可" on album "破".
        //    - Conflicting plain Latin artists ("Claire Kuo" vs "Youv Dee") must NOT match even on multi-word titles.
        //    - Short title substrings ("一" in "一加一", "If" in "Life", "TA" in "Stay") must NOT match.
        let angelaTrack = Track(id: "music:angela", title: "麻瓜", artist: "Angela Chang", album: "【与世之争】· 上 - EP", duration: 244.6)
        let wrongMuke = LyricsCandidate(title: "麻瓜", artist: "木可", album: "破", duration: 245.0, hasSyncedLyrics: true)
        XCTAssertNil(LyricsMatcher.bestIndex([wrongMuke], for: angelaTrack))

        let claireMultiWord = Track(id: "music:claire2", title: "Next Dawn", artist: "Claire Kuo", album: "Next Dawn", duration: 240.0)
        let wrongWestern = LyricsCandidate(title: "Next Dawn", artist: "Youv Dee", album: "", duration: 240.2, hasSyncedLyrics: true)
        XCTAssertNil(LyricsMatcher.bestIndex([wrongWestern], for: claireMultiWord))

        let oneCharTrack = Track(id: "music:aga1", title: "一", artist: "AGA", album: "Ginadoll", duration: 270.8)
        let onePlusOne = LyricsCandidate(title: "一加一", artist: "AGA", album: "Ginadoll", duration: 270.5, hasSyncedLyrics: true)
        XCTAssertNil(LyricsMatcher.bestIndex([onePlusOne], for: oneCharTrack))

        let ifTrack = Track(id: "music:dingke", title: "If", artist: "丁可", album: "Island", duration: 151.8)
        let lifeCand = LyricsCandidate(title: "Life", artist: "丁可", album: "Island", duration: 151.8, hasSyncedLyrics: true)
        XCTAssertNil(LyricsMatcher.bestIndex([lifeCand], for: ifTrack))
    }

    func testPoisonedLRCLIBInstrumentalUpgradesViaSupplementalPrimary429FallbackAndRevisionEightInvalidation() async throws {
        let vocalDoc = LRCParser.parse("[00:15.00]霓虹灯在闪耀\n[03:50.00]After tonight", source: KugouLyricsProvider.sourceName)
        let store = LyricsStore(rootDirectory: directory)

        // 1. Reproduces #2222 "After Tonight" by "邓紫棋": LRCLIB returns poisoned `.instrumental`,
        //    but title has no instrumental marker so supplemental upgrades it to real `.synced` lyrics.
        let gemTrack = Track(id: "music:2222", title: "After Tonight", artist: "邓紫棋", album: "Xposed", duration: 277.0)
        let poisonedPrimary = StubSupplementalProvider(
            mode: .result(.found(LyricsDocument(kind: .instrumental, lines: [], source: LRCLIBProvider.sourceName)))
        )
        let upgradeService = LyricsService(
            provider: poisonedPrimary,
            store: store,
            supplemental: StubSupplementalProvider(mode: .result(.found(vocalDoc)))
        )
        let upgraded = try await upgradeService.lyrics(for: gemTrack)
        XCTAssertEqual(upgraded, .found(vocalDoc))

        // Genuine instrumental without supplemental vocal lyrics stays `.instrumental`.
        let introTrack = Track(id: "music:2156", title: "Intro", artist: "周杰伦", album: "十二新作", duration: 38.0)
        let introService = LyricsService(
            provider: poisonedPrimary,
            store: store,
            supplemental: StubSupplementalProvider(mode: .result(.notFound))
        )
        let introResult = try await introService.lyrics(for: introTrack)
        XCTAssertEqual(introResult, .found(LyricsDocument(kind: .instrumental, lines: [], source: LRCLIBProvider.sourceName)))

        // Explicitly marked "(Instrumental)" is terminal immediately without asking supplemental.
        let markedTrack = Track(id: "music:inst", title: "After Tonight (Instrumental)", artist: "邓紫棋", album: "Xposed", duration: 277.0)
        let markedResult = try await upgradeService.lyrics(for: markedTrack)
        XCTAssertEqual(markedResult, .found(LyricsDocument(kind: .instrumental, lines: [], source: LRCLIBProvider.sourceName)))

        // 2. Primary provider 429 / 503 falls back to supplemental and delivers synced lyrics;
        //    when supplemental also misses, primary error is rethrown without caching `.notFound`.
        let rateLimitedTrack = Track(id: "music:429hit", title: "宿", artist: "廖静媛", album: "斗破苍穹", duration: 244.5)
        let fallbackOn429 = LyricsService(
            provider: StubSupplementalProvider(mode: .fail(LyricsProviderError.server(status: 429))),
            store: store,
            supplemental: StubSupplementalProvider(mode: .result(.found(vocalDoc)))
        )
        let rescued = try await fallbackOn429.lyrics(for: rateLimitedTrack)
        XCTAssertEqual(rescued, .found(vocalDoc))

        let bothFailTrack = Track(id: "music:429miss", title: "Unknown", artist: "Nobody", album: "", duration: 200.0)
        let rethrowOn429 = LyricsService(
            provider: StubSupplementalProvider(mode: .fail(LyricsProviderError.server(status: 429))),
            store: store,
            supplemental: StubSupplementalProvider(mode: .result(.notFound))
        )
        do {
            _ = try await rethrowOn429.lyrics(for: bothFailTrack)
            XCTFail("Expected 429 error when both primary and supplemental miss")
        } catch LyricsProviderError.server(let status) {
            XCTAssertEqual(status, 429)
        }
        let uncachedAfter429 = await store.cachedEntry(for: bothFailTrack.lyricsKey)
        XCTAssertNil(uncachedAfter429, "Transient primary 429 must never cache notFound")

        // 3. Revision-7 stale notFound, unsynced, and poisoned instrumental cache files expire under revision 8.
        XCTAssertEqual(LyricsStore.currentLookupRevision, 8)
        let cacheDir = directory.appendingPathComponent("Cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let isoNow = ISO8601DateFormatter().string(from: Date())

        let rev7MissKey = "gift|刘力扬|325"
        let rev7MissHash = StoredFileName.shortHash(of: rev7MissKey)
        try Data(#"{"key":"\#(rev7MissKey)","storedAt":"\#(isoNow)","lookupRevision":7}"#.utf8)
            .write(to: cacheDir.appendingPathComponent("Gift - 刘力扬 [\(rev7MissHash)].json"))

        let rev7InstKey = "aftertonight|邓紫棋|277"
        let rev7InstHash = StoredFileName.shortHash(of: rev7InstKey)
        try Data(#"{"key":"\#(rev7InstKey)","storedAt":"\#(isoNow)","lookupRevision":7,"document":{"kind":"instrumental","lines":[],"source":"LRCLIB"}}"#.utf8)
            .write(to: cacheDir.appendingPathComponent("After Tonight - 邓紫棋 [\(rev7InstHash)].json"))

        let reloadedStore = LyricsStore(rootDirectory: directory)
        let expiredMiss = await reloadedStore.cachedEntry(for: rev7MissKey)
        let expiredInst = await reloadedStore.cachedEntry(for: rev7InstKey)
        XCTAssertNil(expiredMiss)
        XCTAssertNil(expiredInst)
    }

    func testCompactMultiArtistCreditsBracketedArtistsHybridQualifiersSingleEPLookupAndThaiStorefront() {
        // 1. Compact `/` and `,` multi-artist separators (Kugou/LRCLIB style) vs stylized single-act names.
        XCTAssertEqual(TextNormalizer.primaryArtist("范玮琪/郭静/张韶涵"), "范玮琪")
        XCTAssertTrue(TextNormalizer.artistCollaborators("范玮琪/郭静/张韶涵").contains("郭静"))
        XCTAssertTrue(TextNormalizer.artistCollaborators("VaVa毛衍七 (VAVA)/Aaron Gordon").contains("Aaron Gordon"))
        XCTAssertEqual(TextNormalizer.primaryArtist("JISOO/ZAYN"), "JISOO")
        XCTAssertTrue(TextNormalizer.artistCollaborators("JISOO/ZAYN").contains("ZAYN"))
        XCTAssertEqual(TextNormalizer.primaryArtist("周杰伦,张惠妹"), "周杰伦")
        XCTAssertTrue(TextNormalizer.artistCollaborators("周杰伦,张惠妹").contains("张惠妹"))

        XCTAssertEqual(TextNormalizer.primaryArtist("HUNTR/X"), "HUNTR/X")
        XCTAssertEqual(TextNormalizer.primaryArtist("K/DA"), "K/DA")
        XCTAssertEqual(TextNormalizer.primaryArtist("AC/DC"), "AC/DC")
        XCTAssertEqual(TextNormalizer.primaryArtist("10,000 Maniacs"), "10,000 Maniacs")

        // 2. Bracketed artist names retain the unbracketed primary name AND bracket alias; Whyte <-> ?te pairs cleanly.
        XCTAssertEqual(TextNormalizer.artistVariants("Uu(刘梦妤)"), ["Uu", "刘梦妤"])
        XCTAssertTrue(TextNormalizer.artistVariants("Whyte").contains("?te"))
        XCTAssertTrue(TextNormalizer.artistVariants("壞特？te").contains("Whyte"))

        // 3. Apple Music `- Single` and `- EP` normalization without touching words containing `ep` or `ost`.
        XCTAssertEqual(LRCLIBProvider.cleanedAlbumForExactLookup("余额 - Single"), "余额")
        XCTAssertEqual(LRCLIBProvider.cleanedAlbumForExactLookup("I feel - EP"), "I feel")
        XCTAssertEqual(TextNormalizer.comparisonKey("I feel - EP"), TextNormalizer.comparisonKey("I feel"))
        XCTAssertEqual(TextNormalizer.primaryTitle("Deep"), "Deep")
        XCTAssertEqual(TextNormalizer.primaryTitle("Ghost"), "Ghost")

        // 4. Hybrid ASCII+CJK live/remix edition tags ("Woods (Live版)") and Thai script storefront routing.
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: "Woods (Live版)").contains("live"))
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: "Song (Remix版)").contains("remix"))
        XCTAssertEqual(
            ITunesAliasResolver.storefronts(for: Track(id: "th1", title: "เพลงรัก", artist: "Three Man Down", album: "", duration: 210)),
            ["th"]
        )
    }
}

private final class LockedArray<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [Element] = []
    var values: [Element] { lock.withLock { _values } }
    func append(_ element: Element) { lock.withLock { _values.append(element) } }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool
    init(_ initial: Bool) { _value = initial }
    func takeAndClear() -> Bool {
        lock.withLock {
            let was = _value
            _value = false
            return was
        }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0
    var value: Int { lock.withLock { _value } }
    func increment() { lock.withLock { _value += 1 } }
}

private final class MockSupplementalHTTPClient: HTTPClient, @unchecked Sendable {
    private let handler: @Sendable (HTTPRequest) async throws -> HTTPResponse

    init(handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await handler(request)
    }
}

private struct StubSupplementalProvider: LyricsProvider {
    enum Mode: Sendable {
        case result(LyricsLookupResult)
        case fail(Error)
    }

    let mode: Mode

    func lyrics(for track: Track) async throws -> LyricsLookupResult {
        switch mode {
        case .result(let value): return value
        case .fail(let error): throw error
        }
    }
}

private struct CountingAliasResolver: TrackAliasResolver {
    let counter: LockedCounter
    let aliases: [TrackAlias]

    func alias(for track: Track) async throws -> TrackAlias? {
        counter.increment()
        return aliases.first
    }

    func aliases(for track: Track) async throws -> [TrackAlias] {
        counter.increment()
        return aliases
    }
}

private struct TitleMatchingSupplementalProvider: LyricsProvider {
    let expectedTitle: String
    let document: LyricsDocument

    func lyrics(for track: Track) async throws -> LyricsLookupResult {
        track.title == expectedTitle ? .found(document) : .notFound
    }
}
