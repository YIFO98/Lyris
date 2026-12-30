import Foundation
import XCTest
@testable import LyrisKit

/// Permanent regression coverage for P0 (01–06), P1 (07–15), and P2 audit items.
/// Uses purely synthetic offline fixtures and isolated temp directories.
final class AppleMusicAuditRegressionTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyris-audit-reg-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func track(
        id: String = "music:track",
        _ title: String,
        _ artist: String,
        _ album: String = "",
        _ duration: TimeInterval = 200
    ) -> Track {
        Track(id: id, title: title, artist: artist, album: album, duration: duration)
    }

    private func candidate(
        _ title: String,
        _ artist: String,
        _ album: String = "",
        _ duration: TimeInterval = 200,
        synced: Bool = true,
        instrumental: Bool = false
    ) -> LyricsCandidate {
        LyricsCandidate(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            hasSyncedLyrics: synced,
            isInstrumental: instrumental
        )
    }

    // MARK: - P0-02 & P1-15: Library Identity, Playlists & Queue Timeouts

    func testMusicLibraryMatcherRejectsTitleOnlyBatchMatchAndAmbiguousUnknownArtist() {
        let candidates = [
            MusicLibraryCandidate(index: 0, title: "Common", artist: "Artist-A", duration: 120, isLibraryKind: true),
            MusicLibraryCandidate(index: 1, title: "Common", artist: "Artist-B", duration: 330, isLibraryKind: true),
        ]
        // Title-only with empty artist and zero duration must refuse to match.
        XCTAssertFalse(MusicLibraryMatcher.hasReliableRecordingIdentity(title: "Common", artist: "", duration: 0))
        XCTAssertEqual(
            MusicLibraryMatcher.matchingIndices(title: "Common", artist: "", duration: 0, among: candidates),
            []
        )

        // Empty artist with conflicting distinct artists at the same duration must also refuse.
        let sameLengthConflict = [
            MusicLibraryCandidate(index: 0, title: "Common", artist: "Artist-A", duration: 200, isLibraryKind: true),
            MusicLibraryCandidate(index: 1, title: "Common", artist: "Artist-B", duration: 200, isLibraryKind: true),
        ]
        XCTAssertEqual(
            MusicLibraryMatcher.matchingIndices(title: "Common", artist: "", duration: 200, among: sameLengthConflict),
            []
        )

        // Single + Album copies by the same artist stay matched while Live stays isolated.
        let copies = [
            MusicLibraryCandidate(index: 0, title: "Common", artist: "Artist-A", duration: 200, isLibraryKind: true),
            MusicLibraryCandidate(index: 1, title: "Common", artist: "Artist-A", duration: 201, isLibraryKind: true),
            MusicLibraryCandidate(index: 2, title: "Common (Live)", artist: "Artist-A", duration: 200, isLibraryKind: true),
        ]
        XCTAssertEqual(
            MusicLibraryMatcher.matchingIndices(title: "Common", artist: "Artist-A", duration: 200, among: copies),
            [0, 1]
        )
    }

    func testIsSameRecordingRejectsDifferentDurationsAndDistinctEditions() {
        // H10: Same title and artist, distinct IDs, 120s vs 330s -> distinct recordings.
        XCTAssertFalse(MusicLibraryMatcher.isSameRecording(
            persistentID: "A", title: "Common", artist: "Artist", duration: 120,
            asPersistentID: "B", title: "Common", artist: "Artist", duration: 330
        ))
        // Same title and artist, distinct IDs, studio vs Live -> distinct recordings.
        XCTAssertFalse(MusicLibraryMatcher.isSameRecording(
            persistentID: "A", title: "Common", artist: "Artist", duration: 200,
            asPersistentID: "B", title: "Common (Live)", artist: "Artist", duration: 200
        ))
        // URL-track -> library-track transition of the same recording still matches.
        XCTAssertTrue(MusicLibraryMatcher.isSameRecording(
            persistentID: "URL1", title: "Common", artist: "Artist", duration: 200,
            asPersistentID: "LIB1", title: "Common", artist: "Artist", duration: 201.5
        ))
        // Same persistent ID always matches.
        XCTAssertTrue(MusicLibraryMatcher.isSameRecording(
            persistentID: "SAME", title: "Common", artist: "", duration: 0,
            asPersistentID: "SAME", title: "Common", artist: "", duration: 0
        ))
    }

    func testOrdinaryEditablePlaylistNamedFavoriteSongsIsNotMarkedBuiltInFavorites() {
        // H13: Editable user playlist named "Favorite Songs" must not be flagged as built-in Favorites.
        let ordinary = MusicPlaylist(id: "P1", name: "Favorite Songs", trackCount: 5, isEditable: true)
        XCTAssertFalse(ordinary.isFavorites)
        XCTAssertTrue(ordinary.isEditable)

        // Built-in smart Favorites playlist (`isEditable == false`) is still recognized.
        let builtIn = MusicPlaylist(id: "P2", name: "Favorite Songs", trackCount: 50, isEditable: false)
        XCTAssertTrue(builtIn.isFavorites)
        XCTAssertFalse(builtIn.isEditable)

        let sep = String(MusicPlaylistsOutput.separator)
        let parsed = MusicPlaylistsOutput.parse([
            "P1\(sep)Favorite Songs\(sep)5\(sep)true\(sep)false",
            "P2\(sep)喜爱歌曲\(sep)50\(sep)false\(sep)true",
        ].joined(separator: "\n"))
        XCTAssertEqual(parsed.map(\.id), ["P2", "P1"])
        XCTAssertEqual(parsed.map(\.isFavorites), [true, false])
    }

    func testMusicUpNextOutputDistinguishesTimeoutFromOnlineUnavailableAndParsesPersistentID() {
        let timedOut = MusicUpNextOutput.queue(MusicUpNextOutput.timedOut)
        XCTAssertTrue(timedOut.timedOut)
        XCTAssertTrue(timedOut.isAvailable)

        let unavailable = MusicUpNextOutput.queue(MusicUpNextOutput.unavailable)
        XCTAssertFalse(unavailable.timedOut)
        XCTAssertFalse(unavailable.isAvailable)

        let sep = String(MusicUpNextOutput.separator)
        let rows = MusicUpNextOutput.parse("Q1\(sep)Artist\(sep)210\(sep)2\(sep)n\(sep)true\(sep)PID-Q1")
        XCTAssertEqual(rows.first?.persistentID, "PID-Q1")
        XCTAssertEqual(rows.first?.isLiked, true)
    }

    // MARK: - P0-05: Mid-Flight Switch-Off & Multi-Purpose Shared Request Preservation

    func testITunesAndKugouStopImmediatelyWhenSwitchTurnsOffMidFlight() async throws {
        let flag = AtomicBool(true)
        let recorder = SwitchFlipHTTPClient { request in
            let host = request.url.host ?? ""
            if host == "itunes.apple.com" {
                flag.set(false)
                return HTTPResponse(status: 200, data: Data(#"{"results":[]}"#.utf8))
            }
            if host == "mobileservice.kugou.com" {
                flag.set(false)
                return HTTPResponse(
                    status: 200,
                    data: Data(#"{"status":1,"data":{"info":[{"songname":"Case","singername":"Artist","album_name":"Album","duration":180,"hash":"HASH1"}]}}"#.utf8)
                )
            }
            return HTTPResponse(status: 200, data: Data(#"{"status":200,"candidates":[]}"#.utf8))
        }

        // Apple alias switch turned off on first storefront -> zero subsequent storefront calls.
        let resolver = ITunesAliasResolver(
            client: recorder,
            pacer: RequestPacer(limit: 100, window: 1),
            userAgent: "Test",
            isAliasAllowed: { flag.value }
        )
        do {
            _ = try await resolver.aliases(for: track("样歌", "样歌手", "", 180))
            XCTFail("Expected CancellationError when alias switch turns off mid-flight")
        } catch is CancellationError {
            // Expected.
        }
        let appleSent = await recorder.requests.filter { $0.url.host == "itunes.apple.com" }
        XCTAssertEqual(appleSent.count, 1)

        // Kugou switch turned off after song search -> zero lyrics.kugou.com calls.
        flag.set(true)
        let kugou = KugouLyricsProvider(
            client: recorder,
            pacer: RequestPacer(limit: 100, window: 1),
            userAgent: "Test",
            isAllowed: { flag.value }
        )
        do {
            _ = try await kugou.lyrics(for: track("Case", "Artist", "Album", 180))
            XCTFail("Expected CancellationError when Kugou switch turns off mid-flight")
        } catch is CancellationError {
            // Expected.
        }
        let kugouLyricsCalls = await recorder.requests.filter { $0.url.host == "lyrics.kugou.com" }
        XCTAssertTrue(kugouLyricsCalls.isEmpty)
    }

    func testSharedITunesRequestContinuesForAllowedArtworkWhenAliasSwitchTurnsOff() async throws {
        let aliasAllowed = AtomicBool(true)
        let artworkAllowed = AtomicBool(true)
        let gate = AsyncGate()

        let client = SwitchFlipHTTPClient { request in
            if request.url.lastPathComponent == "search" {
                await gate.enterAndWait()
                let body = """
                {"results":[{"kind":"song","trackId":42,"trackName":"晓风","artistName":"林风","collectionName":"盘","trackTimeMillis":200000,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/100x100bb.jpg"}]}
                """
                return HTTPResponse(status: 200, data: Data(body.utf8))
            }
            return HTTPResponse(status: 200, data: Data(#"{"results":[]}"#.utf8))
        }
        let resolver = ITunesAliasResolver(
            client: client,
            pacer: RequestPacer(limit: 100, window: 1),
            userAgent: "Test",
            isAliasAllowed: { aliasAllowed.value },
            isArtworkAllowed: { artworkAllowed.value }
        )
        let song = track("晓风", "林风", "盘", 200)
        let aliasTask = Task { try await resolver.aliases(for: song) }
        await gate.waitUntilEntered()
        let artworkTask = Task { try await resolver.artworkURL(for: song) }
        try await Task.sleep(nanoseconds: 25_000_000)

        // Disable alias while keeping artwork allowed.
        aliasAllowed.set(false)
        await gate.release()

        let artURL = try await artworkTask.value
        XCTAssertEqual(artURL?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/600x600bb.jpg")
        do {
            _ = try await aliasTask.value
            XCTFail("Expected alias caller to observe cancellation after switch-off")
        } catch is CancellationError {
            // Expected.
        }
    }

    // MARK: - P1-07 & P1-08: Matcher Precision, Stylized Names, Self-Titled Singles & Versions

    func testMatcherRejectsStylizedFragmentsSelfTitledSinglesBilingualShortTitlesAndVersionConflicts() {
        // Stylized band / stage-name fragments.
        for (artist, fragment) in [
            ("AC/DC", "AC"), ("AC/DC", "DC"), ("K/DA", "DA"),
            ("HUNTR/X", "HUNTR"), ("10,000 Maniacs", "Maniacs"), ("(N)Nova", "Nova"),
        ] {
            XCTAssertNil(
                LyricsMatcher.bestIndex([candidate("Go", fragment)], for: track("Go", artist)),
                "\(artist) must reject fragment \(fragment)"
            )
        }

        // Same-title Single / EP is not independent album evidence.
        XCTAssertNil(LyricsMatcher.bestIndex([candidate("Go", "Else", "Go")], for: track("Go", "北风", "Go - Single")))
        XCTAssertNil(LyricsMatcher.bestIndex([candidate("光", "南雨", "光")], for: track("光", "Alice", "光 - EP")))

        // Bilingual titles matched on short fragments remain ambiguous across unknown artists.
        XCTAssertNil(LyricsMatcher.bestIndex([candidate("Light", "Else")], for: track("光 Light", "北风")))
        XCTAssertNil(LyricsMatcher.bestIndex([candidate("Go", "Else")], for: track("星光 Go", "北风")))
        XCTAssertNil(LyricsMatcher.bestIndex([candidate("星光", "Else")], for: track("星光 Go", "北风")))

        // Recording edition conflicts and Cover + shared-guest conflicts.
        XCTAssertNil(LyricsMatcher.bestIndex([candidate("Go (Live)", "Alice")], for: track("Go", "Alice")))
        XCTAssertNil(LyricsMatcher.bestIndex([candidate("Go (Acoustic)", "Alice")], for: track("Go (Remix)", "Alice")))
        XCTAssertNil(LyricsMatcher.bestIndex([candidate("Go (独唱版)", "Alice")], for: track("Go (合唱版)", "Alice")))
        XCTAssertNil(LyricsMatcher.bestIndex([candidate("Go (Cover)", "Alice")], for: track("Go", "Alice")))
        XCTAssertNil(LyricsMatcher.bestIndex([candidate("光 (翻唱)", "东雪 & 春雨")], for: track("光", "北风 & 春雨")))
        XCTAssertNil(LyricsMatcher.bestIndex([candidate("Go (Cover)", "Delta & Bravo")], for: track("Go", "Alpha & Bravo")))

        // Valid controls stay accepted.
        XCTAssertEqual(LyricsMatcher.bestIndex([candidate("Go (Remastered 2018)", "Alice")], for: track("Go", "Alice")), 0)
        XCTAssertEqual(LyricsMatcher.bestIndex([candidate("Go", "IU & Echo")], for: track("Go", "IU")), 0)
        XCTAssertEqual(LyricsMatcher.bestIndex([candidate("Go", "林雨")], for: track("Go", "Uu(林雨)")), 0)
        XCTAssertEqual(LyricsMatcher.bestIndex([candidate("Go", "Jolin Tsai")], for: track("Go", "JOLIN")), 0)
    }

    // MARK: - P1-10, P1-11, P1-12, P1-13 & P2: Kugou, LRCLIB, Fallback & Edition Isolation

    func testKugouHashValidationEnvelopeErrorAndManualTimeoutPropagation() async throws {
        // 1. Conflicting hash candidate skipped in favor of matching candidate.
        let hashClient = SwitchFlipHTTPClient { request in
            switch request.url.lastPathComponent {
            case "song":
                return HTTPResponse(status: 200, data: Data(#"{"status":1,"data":{"info":[{"songname":"Go","singername":"Alice","hash":"H1","duration":200}]}}"#.utf8))
            case "search":
                return HTTPResponse(status: 200, data: Data(#"{"status":200,"candidates":[{"id":"1","accesskey":"A","song":"Other (Cover)","singer":"Bob","duration":260000},{"id":"2","accesskey":"B","song":"Go","singer":"Alice","duration":200000}]}"#.utf8))
            default:
                let id = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value
                let lrc = Data("[00:01.00]\(id == "1" ? "WRONG" : "RIGHT")\n[02:55.00]END".utf8).base64EncodedString()
                return HTTPResponse(status: 200, data: Data("{\"content\":\"\(lrc)\"}".utf8))
            }
        }
        let hashProvider = KugouLyricsProvider(client: hashClient, pacer: RequestPacer(limit: 100, window: 1), userAgent: "Test")
        let result = try await hashProvider.lyrics(for: track("Go", "Alice", "", 200))
        guard case .found(let doc) = result else { return XCTFail("Expected right candidate") }
        XCTAssertEqual(doc.lines.first?.text, "RIGHT")

        // 2. HTTP 200 error envelope throws server error instead of writing .notFound.
        let errClient = SwitchFlipHTTPClient { _ in
            HTTPResponse(status: 200, data: Data(#"{"status":0,"error_code":503,"message":"temporary"}"#.utf8))
        }
        let errProvider = KugouLyricsProvider(client: errClient, pacer: RequestPacer(limit: 100, window: 1), userAgent: "Test")
        let store = LyricsStore(rootDirectory: directory)
        let service = LyricsService(provider: EmptyLyricsProvider(), store: store, supplemental: errProvider)
        _ = try await service.lyrics(for: track("Case", "Artist", "", 180))
        let cached = await store.cachedEntry(for: track("Case", "Artist", "", 180).lyricsKey)
        XCTAssertNil(cached)

        // 3. Manual timeout throws instead of silently returning empty.
        let timeoutClient = SwitchFlipHTTPClient { _ in throw URLError(.timedOut) }
        let timeoutProvider = KugouLyricsProvider(client: timeoutClient, pacer: RequestPacer(limit: 100, window: 1), userAgent: "Test")
        do {
            _ = try await timeoutProvider.hits(matching: "Case Artist")
            XCTFail("Expected URLError.timedOut")
        } catch let err as URLError {
            XCTAssertEqual(err.code, .timedOut)
        }
    }

    func testEditionCacheIsolationAndManualBackupOnOverwrite() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let studio = track("Case", "Artist", "Album", 180)
        let synced = LRCParser.parse("[00:01.00]studio-line\n[02:55.00]end", source: "LRCLIB")
        await store.storeProviderResult(.found(synced), for: studio.lyricsKey, title: studio.title, artist: studio.artist)

        for suffix in [" (Live版)", " (JP Ver.)", " (Remix)", " (Instrumental)"] {
            let variant = track(studio.title + suffix, studio.artist, studio.album, studio.duration)
            // Frozen matchKey invariant stays untouched.
            XCTAssertEqual(variant.lyricsKey, studio.lyricsKey)
            XCTAssertNotEqual(variant.editionStorageKey, studio.lyricsKey)
            let lookup = try await LyricsService(provider: EmptyLyricsProvider(), store: store).lyrics(for: variant)
            XCTAssertEqual(lookup, .notFound, "Studio cache must not bleed into \(suffix)")
        }

        // Manual overwrite creates a recoverable backup in ManualBackups/.
        try await store.saveManualLyrics("[00:01.00]First Draft", for: studio.editionStorageKey, title: studio.title, artist: studio.artist)
        try await store.saveManualLyrics("[00:01.00]Second Draft", for: studio.editionStorageKey, title: studio.title, artist: studio.artist)
        let current = await store.manualDocument(for: studio)
        XCTAssertEqual(current?.lines.first?.text, "Second Draft")
        let backupsDir = directory.appendingPathComponent("ManualBackups", isDirectory: true)
        let backupFiles = try FileManager.default.contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(backupFiles.count, 1)
        let backupText = try String(contentsOf: backupFiles[0], encoding: .utf8)
        XCTAssertTrue(backupText.contains("First Draft"))
    }

    func testManualBackupFailureAbortsOverwriteAndPreservesOriginalBytes() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let studio = track("BackupCase", "Artist", "Album", 195)
        let original = "[00:01.00]Keep Original Bytes"
        try await store.saveManualLyrics(original, for: studio.editionStorageKey, title: studio.title, artist: studio.artist)

        // Block ManualBackups creation with a regular file so backup cannot succeed.
        let blocker = directory.appendingPathComponent("ManualBackups")
        try Data("block".utf8).write(to: blocker, options: .atomic)

        do {
            try await store.saveManualLyrics("[00:01.00]Replacement", for: studio.editionStorageKey, title: studio.title, artist: studio.artist)
            XCTFail("Expected backup failure to abort overwrite")
        } catch {
            // Expected error.
        }

        let surviving = await store.manualDocument(for: studio)
        XCTAssertEqual(surviving?.lines.first?.text, "Keep Original Bytes")
    }

    func testReverseLegacyEditionIsolationAndStudioImportPreservesLegacyLiveManual() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let studio = track("Sample", "Demo Unit", "Album", 210)
        let live = track("Sample (Live)", "Demo Unit", "Album", 210)
        XCTAssertEqual(studio.lyricsKey, live.lyricsKey)

        // 1. Legacy rev-5 Live cache under baseKey must NOT leak into Studio, while still matching Live.
        let cacheDir = directory.appendingPathComponent("Cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let legacyCacheName = StoredFileName.make(title: live.title, artist: live.artist, tags: [], key: studio.lyricsKey, extension: "json")
        let legacyCacheJSON = #"{"key":"\#(studio.lyricsKey)","storedAt":"2026-12-01T00:00:00Z","lookupRevision":5,"document":{"kind":"synced","lines":[{"id":0,"time":1,"text":"legacy-live-cache"}],"source":"LRCLIB"}}"#
        try Data(legacyCacheJSON.utf8).write(to: cacheDir.appendingPathComponent(legacyCacheName), options: .atomic)

        let studioCache = await store.cachedEntry(for: studio.editionStorageKey, legacyBaseKey: nil, expectedEditionQualifiers: [])
        XCTAssertNil(studioCache)
        let liveCache = await store.cachedEntry(
            for: live.editionStorageKey,
            legacyBaseKey: studio.lyricsKey,
            expectedEditionQualifiers: MusicLibraryMatcher.recordingQualifiers(forTitle: live.title)
        )
        if case .document(let doc) = liveCache {
            XCTAssertEqual(doc.lines.first?.text, "legacy-live-cache")
        } else {
            XCTFail("Expected legacy rev-5 Live cache to remain readable for Live")
        }

        // 2. Legacy Live manual `.lrc` under baseKey must NOT leak into Studio, and saving Studio must NOT delete it.
        let manualDir = directory.appendingPathComponent("Manual", isDirectory: true)
        try FileManager.default.createDirectory(at: manualDir, withIntermediateDirectories: true)
        let legacyManualName = StoredFileName.make(title: live.title, artist: live.artist, tags: [], key: studio.lyricsKey, extension: "lrc")
        try Data("[00:01.00]old-live-manual".utf8).write(to: manualDir.appendingPathComponent(legacyManualName), options: .atomic)

        let freshStore = LyricsStore(rootDirectory: directory)
        let studioManualBefore = await freshStore.manualDocument(for: studio)
        let liveManualBefore = await freshStore.manualDocument(for: live)
        XCTAssertNil(studioManualBefore)
        XCTAssertEqual(liveManualBefore?.lines.first?.text, "old-live-manual")

        try await freshStore.saveManualLyrics("[00:01.00]new-studio-manual", for: studio.editionStorageKey, title: studio.title, artist: studio.artist)
        let studioManualAfter = await freshStore.manualDocument(for: studio)
        let liveManualAfter = await freshStore.manualDocument(for: live)
        XCTAssertEqual(studioManualAfter?.lines.first?.text, "new-studio-manual")
        XCTAssertEqual(liveManualAfter?.lines.first?.text, "old-live-manual")
    }

    func testTranslationArchiveCoexistsAcrossDistinctFingerprintsAndReusesIdenticalText() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let studio = track("Echo", "Fixture", "Album", 173)
        let live = track("Echo (Live)", "Fixture", "Album", 173)
        XCTAssertEqual(studio.lyricsKey, live.lyricsKey)

        let docA = LRCParser.parse("[00:01.00]Studio line one", source: "LRCLIB")
        let docB = LRCParser.parse("[00:01.00]Live line one", source: "LRCLIB")
        let fpA = TranslationPlanner.fingerprint(of: TranslationPlanner.uniqueLines(in: docA))
        let fpB = TranslationPlanner.fingerprint(of: TranslationPlanner.uniqueLines(in: docB))
        XCTAssertNotEqual(fpA, fpB)

        await store.storeTranslations(
            ["Studio line one": "录音室第一句"],
            lyricsKey: studio.lyricsKey,
            identity: "mock:round3",
            targetLanguage: "zh-Hans",
            fingerprint: fpA,
            title: studio.title,
            artist: studio.artist
        )
        await store.storeTranslations(
            ["Live line one": "现场第一句"],
            lyricsKey: live.lyricsKey,
            identity: "mock:round3",
            targetLanguage: "zh-Hans",
            fingerprint: fpB,
            title: live.title,
            artist: live.artist
        )

        // Reload from disk and verify BOTH fingerprints coexist intact.
        let reloaded = LyricsStore(rootDirectory: directory)
        let archive = TranslationArchive(store: reloaded)
        let hitA = await archive.lookup(docA, for: studio, targetLanguage: "zh-Hans", preferring: ["mock:round3"])
        let hitB = await archive.lookup(docB, for: live, targetLanguage: "zh-Hans", preferring: ["mock:round3"])
        let sameTextReuse = await archive.lookup(docA, for: live, targetLanguage: "zh-Hans", preferring: ["mock:round3"])
        XCTAssertEqual(hitA?.document.lines.first?.translation, "录音室第一句")
        XCTAssertEqual(hitB?.document.lines.first?.translation, "现场第一句")
        XCTAssertEqual(sameTextReuse?.document.lines.first?.translation, "录音室第一句")
    }

    func testMatchingIndicesRequiresPositiveCandidateDurationWhenTargetDurationKnown() {
        let candidates = [
            MusicLibraryCandidate(index: 0, title: "A", artist: "Artist", duration: 120, isLibraryKind: true),
            MusicLibraryCandidate(index: 1, title: "A", artist: "Artist", duration: 0, isLibraryKind: true),
        ]
        let matched = MusicLibraryMatcher.matchingIndices(title: "A", artist: "Artist", duration: 120, among: candidates)
        XCTAssertEqual(matched, [0])
    }

    func testNamedRemixLiveVenueSharedGuestAndBilingualFragmentMatching() {
        // Named remixes and distinct live venues must isolate.
        XCTAssertNil(LyricsMatcher.score(
            candidate("Rain (Moss Remix)", "Demo", "", 200),
            for: track("Rain (Aster Remix)", "Demo", "", 200)
        ))
        XCTAssertNotNil(LyricsMatcher.score(
            candidate("Rain (Aster Remix)", "Demo", "", 200),
            for: track("Rain (Aster Remix)", "Demo", "", 200)
        ))
        XCTAssertNil(LyricsMatcher.score(
            candidate("Rain (Live in Rome)", "Demo", "", 200),
            for: track("Rain (Live in Oslo)", "Demo", "", 200)
        ))
        XCTAssertNotNil(LyricsMatcher.score(
            candidate("Rain (Live in Oslo)", "Demo", "", 200),
            for: track("Rain (Live in Oslo)", "Demo", "", 200)
        ))

        // Shared guest collaborator cannot bridge two conflicting lead artists,
        // while matching the solo guest or lead still succeeds.
        XCTAssertNil(LyricsMatcher.score(
            candidate("Rain", "Delta & Nova", "", 200),
            for: track("Rain", "Alpha & Nova", "", 200)
        ))
        XCTAssertNotNil(LyricsMatcher.score(
            candidate("Rain", "Nova", "", 200),
            for: track("Rain", "Alpha & Nova", "", 200)
        ))
        XCTAssertNotNil(LyricsMatcher.score(
            candidate("Rain", "Alpha", "", 200),
            for: track("Rain", "Alpha & Nova", "", 200)
        ))

        // Bilingual 7-letter fragment with conflicting CJK halves must not match across unknown artists.
        XCTAssertNil(LyricsMatcher.score(
            candidate("昨天 Feeling", "Else", "", 200),
            for: track("明天 Feeling", "北风", "", 200)
        ))
    }

    func testInstrumentalStrictnessAndLanguageEditionPreservedAcrossUnmarkedAlias() async throws {
        // 1. `/api/search` vocal row titled "(Instrumental)" with instrumental=false must not beat instrumental=true.
        let searchClient = SwitchFlipHTTPClient { request in
            if request.url.lastPathComponent == "get" {
                return HTTPResponse(status: 404, data: Data())
            }
            let json = #"""
            [
              {"id":1,"trackName":"Rain (Instrumental)","artistName":"Demo","albumName":"A","duration":200,"instrumental":true,"plainLyrics":null,"syncedLyrics":null},
              {"id":2,"trackName":"Rain (Instrumental)","artistName":"Demo","albumName":"A","duration":200,"instrumental":false,"plainLyrics":"wrong","syncedLyrics":"[00:01.00]WRONG-VOCAL"}
            ]
            """#
            return HTTPResponse(status: 200, data: Data(json.utf8))
        }
        let provider = LRCLIBProvider(client: searchClient, userAgent: "Test")
        let instRes = try await provider.lyrics(for: track("Rain (Instrumental)", "Demo", "A", 200))
        XCTAssertEqual(instRes, .found(LyricsDocument(kind: .instrumental, lines: [], source: LRCLIBProvider.sourceName)))

        // 2. Unrelated `/api/get` vocal mismatch does not block valid instrumental `/api/search`.
        let getFallbackClient = SwitchFlipHTTPClient { request in
            if request.url.lastPathComponent == "get" {
                let wrong = #"{"id":9,"trackName":"Wrong","artistName":"Other","albumName":"Z","duration":45,"instrumental":false,"syncedLyrics":"[00:01.00]WRONG"}"#
                return HTTPResponse(status: 200, data: Data(wrong.utf8))
            }
            let hit = #"[{"id":10,"trackName":"Rain (Instrumental)","artistName":"Demo","albumName":"A","duration":200,"instrumental":true}]"#
            return HTTPResponse(status: 200, data: Data(hit.utf8))
        }
        let fallbackProvider = LRCLIBProvider(client: getFallbackClient, userAgent: "Test")
        let fallbackRes = try await fallbackProvider.lyrics(for: track("Rain (Instrumental)", "Demo", "A", 200))
        XCTAssertEqual(fallbackRes, .found(LyricsDocument(kind: .instrumental, lines: [], source: LRCLIBProvider.sourceName)))

        // 3. Explicit Japanese edition survives unmarked regional alias ("雨") and rejects Mandarin ("雨 (国语版)").
        struct StaticAlias: TrackAliasResolver {
            let alias: TrackAlias
            func alias(for track: Track) async throws -> TrackAlias? { alias }
            func aliases(for track: Track) async throws -> [TrackAlias] { [alias] }
        }
        let langClient = SwitchFlipHTTPClient { request in
            if request.url.lastPathComponent == "get" { return HTTPResponse(status: 404, data: Data()) }
            let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let trackName = query.first(where: { $0.name == "track_name" })?.value ?? ""
            if trackName == "雨" {
                let mandarin = #"[{"id":21,"trackName":"雨 (国语版)","artistName":"Demo","albumName":"A","duration":200,"instrumental":false,"syncedLyrics":"[00:01.00]WRONG-ZH"}]"#
                return HTTPResponse(status: 200, data: Data(mandarin.utf8))
            }
            return HTTPResponse(status: 200, data: Data("[]".utf8))
        }
        let store = LyricsStore(rootDirectory: directory)
        let service = LyricsService(
            provider: LRCLIBProvider(client: langClient, userAgent: "Test"),
            store: store,
            aliases: StaticAlias(alias: TrackAlias(title: "雨", artist: "Demo", album: "A"))
        )
        let jpMiss = try await service.lyrics(for: track("Rain (Japanese Ver.)", "Demo", "A", 200))
        XCTAssertEqual(jpMiss, .notFound)
    }

    func testProvisionalInstrumental503RecoversAndKugouDownloadEnvelopeAndAliasFallback() async throws {
        // 1. Provisional `.instrumental` when `/api/search` throws 503 is NOT frozen in disk cache.
        let searchFails = AtomicBool(true)
        let client = SwitchFlipHTTPClient { request in
            if request.url.lastPathComponent == "get" {
                let inst = #"{"id":1,"trackName":"Rain","artistName":"Demo","albumName":"A","duration":200,"instrumental":true}"#
                return HTTPResponse(status: 200, data: Data(inst.utf8))
            }
            if searchFails.value {
                return HTTPResponse(status: 503, data: Data())
            }
            let vocal = #"[{"id":2,"trackName":"Rain","artistName":"Demo","albumName":"A","duration":200,"instrumental":false,"syncedLyrics":"[00:01.00]RECOVERED"}]"#
            return HTTPResponse(status: 200, data: Data(vocal.utf8))
        }
        let store = LyricsStore(rootDirectory: directory)
        let service = LyricsService(provider: LRCLIBProvider(client: client, userAgent: "Test"), store: store)
        let t = track("Rain", "Demo", "A", 200)
        let first = try await service.lyrics(for: t)
        XCTAssertEqual(first, .found(LyricsDocument(kind: .instrumental, lines: [], source: LRCLIBProvider.sourceName)))

        searchFails.set(false)
        let recovered = try await service.lyrics(for: t, refresh: false)
        if case .found(let doc) = recovered {
            XCTAssertEqual(doc.lines.first?.text, "RECOVERED")
        } else {
            XCTFail("Expected recovered synced lyrics on next play")
        }

        // 2. Kugou download HTTP 200 error envelope throws server error.
        XCTAssertThrowsError(try KugouLyricsProvider.parseDownloadedLRC(Data(#"{"status":0,"error_code":503}"#.utf8)))
    }

    func testMultiDraftManualBackupPreservesAllDistinctExistingDrafts() async throws {
        let fm = FileManager.default
        let song = track("Lake", "Unit", "Album", 190)
        let firstStore = LyricsStore(rootDirectory: directory)
        let initial = "[00:01.00]initial-A\n[02:10.00]end"
        let alternate = "[00:01.00]alternate-A\n[02:10.00]end"
        let changed = "[00:01.00]changed-B\n[02:10.00]end"

        try await firstStore.saveManualLyrics(initial, for: song.editionStorageKey, title: song.title, artist: song.artist)
        let manualDir = directory.appendingPathComponent("Manual", isDirectory: true)
        let firstFile = try XCTUnwrap(try fm.contentsOfDirectory(at: manualDir, includingPropertiesForKeys: nil).first)
        let sibling = manualDir.appendingPathComponent("Alternate " + firstFile.lastPathComponent)
        try Data(alternate.utf8).write(to: sibling)

        let reloaded = LyricsStore(rootDirectory: directory)
        try await reloaded.saveManualLyrics(changed, for: song.editionStorageKey, title: song.title, artist: song.artist)
        let active = await LyricsStore(rootDirectory: directory).manualDocument(for: song)
        XCTAssertEqual(active?.lines.first?.text, "changed-B")

        let recoveredBytes = try Self.collectLRCAndBackupContents(under: directory)
        XCTAssertTrue(recoveredBytes.contains(Data(initial.utf8)))
        XCTAssertTrue(recoveredBytes.contains(Data(alternate.utf8)))
    }

    private static func collectLRCAndBackupContents(under root: URL) throws -> [Data] {
        var collected: [Data] = []
        if let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let file as URL in enumerator where !file.hasDirectoryPath {
                if file.pathExtension == "lrc" || file.pathExtension == "bak" {
                    collected.append(try Data(contentsOf: file))
                }
            }
        }
        return collected
    }

    func testLegacyEmptyArtistEditionTruncatedLongTitleAndTranslationCollisionLoop() async throws {
        let fm = FileManager.default
        let store = LyricsStore(rootDirectory: directory)
        // 1. U7: Legacy bare-key file for "Lake - Live" with empty artist must NOT be split as title="Lake", artist="Live".
        let emptyArtistLive = track("Lake - Live", "", "", 161)
        let emptyArtistStudio = track("Lake", "", "", 161)
        let legacyDoc = LRCParser.parse("[00:01.00]LIVE-ONLY", source: "legacy")
        try await store.saveManualLyrics("[00:01.00]LIVE-ONLY", for: emptyArtistLive.lyricsKey, title: emptyArtistLive.title, artist: emptyArtistLive.artist)
        let legacyCache = """
        {"key":"\(emptyArtistLive.lyricsKey)","storedAt":"2026-01-01T00:00:00Z","document":{"kind":"synced","lines":[{"id":0,"time":1,"text":"LIVE-ONLY"}],"source":"legacy"},"lookupRevision":5}
        """
        let cacheDir = directory.appendingPathComponent("Cache", isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let legacyName = StoredFileName.make(title: emptyArtistLive.title, artist: emptyArtistLive.artist, tags: [], key: emptyArtistLive.lyricsKey, extension: "json")
        try Data(legacyCache.utf8).write(to: cacheDir.appendingPathComponent(legacyName))

        let fresh = LyricsStore(rootDirectory: directory)
        let u7LiveManual = await fresh.manualDocument(for: emptyArtistLive)
        let u7StudioManual = await fresh.manualDocument(for: emptyArtistStudio)
        XCTAssertEqual(u7LiveManual?.lines.first?.text, "LIVE-ONLY")
        XCTAssertNil(u7StudioManual)
        let liveCacheHit = await fresh.cachedEntry(for: emptyArtistLive.editionStorageKey, legacyBaseKey: emptyArtistLive.lyricsKey, expectedEditionQualifiers: ["live"])
        let studioCacheHit = await fresh.cachedEntry(for: emptyArtistStudio.editionStorageKey, legacyBaseKey: nil, expectedEditionQualifiers: [])
        XCTAssertEqual(liveCacheHit, .document(legacyDoc))
        XCTAssertNil(studioCacheHit)

        // 2. U10: Truncated legacy bare-key `.lrc` is rejected by studio and preserved untouched when studio imports new lyrics.
        let longTitle = String(repeating: "星", count: 51)
        let longStudio = track(longTitle, "Artist", "", 161)
        let truncManualDir = directory.appendingPathComponent("Manual", isDirectory: true)
        let truncName = StoredFileName.make(title: longTitle + " (Live)", artist: "Artist", tags: [], key: longStudio.lyricsKey, extension: "lrc")
        let truncFile = truncManualDir.appendingPathComponent(truncName)
        try Data("[00:01.00]LEGACY-TRUNC".utf8).write(to: truncFile)
        let truncStore = LyricsStore(rootDirectory: directory)
        let beforeTruncRead = await truncStore.manualDocument(for: longStudio)
        XCTAssertNil(beforeTruncRead)
        try await truncStore.saveManualLyrics("[00:02.00]NEW-STUDIO", for: longStudio.editionStorageKey, title: longStudio.title, artist: longStudio.artist)
        XCTAssertEqual(try Data(contentsOf: truncFile), Data("[00:01.00]LEGACY-TRUNC".utf8))
        let afterTruncRead = await LyricsStore(rootDirectory: directory).manualDocument(for: longStudio)
        XCTAssertEqual(afterTruncRead?.lines.first?.text, "NEW-STUDIO")

        // 3. T3: Translation fingerprints sharing a 6-char prefix ("sample-A" vs "sample-B") coexist without overwriting.
        let trKey = LyricsStore.translationKey(lyricsKey: emptyArtistStudio.lyricsKey, identity: "offline", targetLanguage: "zh-Hans")
        for (fp, val) in [("first-record", "ONE"), ("sample-A", "TWO"), ("sample-B", "THREE")] {
            await fresh.storeTranslations(["line": val], lyricsKey: emptyArtistStudio.lyricsKey, identity: "offline", targetLanguage: "zh-Hans", fingerprint: fp, title: "Lake", artist: "Unit")
        }
        let trReload = LyricsStore(rootDirectory: directory)
        let trOne = await trReload.translations(for: trKey, fingerprint: "first-record")
        let trTwo = await trReload.translations(for: trKey, fingerprint: "sample-A")
        let trThree = await trReload.translations(for: trKey, fingerprint: "sample-B")
        XCTAssertEqual(trOne, ["line": "ONE"])
        XCTAssertEqual(trTwo, ["line": "TWO"])
        XCTAssertEqual(trThree, ["line": "THREE"])
    }

    func testAliasProvisional503PrimaryErrorLanguageManualAndToggleLifecycle() async throws {
        // 1. Alias-path provisional INST/PLAIN with `/api/search` 503 is NOT cached.
        for kind in ["INST", "PLAIN"] {
            let subDir = directory.appendingPathComponent("alias-503-\(kind)", isDirectory: true)
            let searchFails = AtomicBool(true)
            let client = SwitchFlipHTTPClient { request in
                let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let title = query.first(where: { $0.name == "track_name" })?.value ?? ""
                if request.url.lastPathComponent == "get" {
                    guard title == "山海" else { return HTTPResponse(status: 404, data: Data()) }
                    if kind == "INST" {
                        return HTTPResponse(status: 200, data: Data(#"{"id":1,"trackName":"山海","artistName":"雪峰","duration":198,"instrumental":true}"#.utf8))
                    }
                    return HTTPResponse(status: 200, data: Data(#"{"id":1,"trackName":"山海","artistName":"雪峰","duration":198,"plainLyrics":"PLAIN"}"#.utf8))
                }
                guard title == "山海" else { return HTTPResponse(status: 200, data: Data("[]".utf8)) }
                if searchFails.value { return HTTPResponse(status: 503, data: Data()) }
                return HTTPResponse(status: 200, data: Data(#"[{"id":2,"trackName":"山海","artistName":"雪峰","duration":198,"syncedLyrics":"[00:01.00]TIMED"}]"#.utf8))
            }
            struct ToggleAlias: TrackAliasResolver {
                let flag: AtomicBool
                func isEnabled() async -> Bool { flag.value }
                func alias(for track: Track) async throws -> TrackAlias? {
                    flag.value ? TrackAlias(title: "山海", artist: "雪峰", album: "Clouds") : nil
                }
                func aliases(for track: Track) async throws -> [TrackAlias] {
                    flag.value ? [TrackAlias(title: "山海", artist: "雪峰", album: "Clouds")] : []
                }
            }
            let store = LyricsStore(rootDirectory: subDir)
            let enabled = AtomicBool(true)
            let service = LyricsService(
                provider: LRCLIBProvider(client: client, userAgent: "Test"),
                store: store,
                aliases: ToggleAlias(flag: enabled)
            )
            let t = track("Tides", "Snowcap", "Clouds", 198)
            _ = try await service.lyrics(for: t)
            searchFails.set(false)
            let recovered = try await service.lyrics(for: t)
            if case .found(let doc) = recovered {
                XCTAssertEqual(doc.kind, .synced)
                XCTAssertEqual(doc.lines.first?.text, "TIMED")
            } else {
                XCTFail("Expected recovered timed lyrics after alias 503 for \(kind)")
            }
        }

        // 2. Primary 503 outage still preserves original Japanese edition when checking alias manual lyrics.
        let jpDir = directory.appendingPathComponent("primary-503-jp", isDirectory: true)
        let jpStore = LyricsStore(rootDirectory: jpDir)
        let baseAlias = track("山海", "雪峰", "Clouds", 198)
        let jpAlias = track("山海 (日文版)", "雪峰", "Clouds", 198)
        try await jpStore.saveManualLyrics("[00:01.00]BASE", for: baseAlias.editionStorageKey, title: baseAlias.title, artist: baseAlias.artist)
        try await jpStore.saveManualLyrics("[00:01.00]JAPANESE", for: jpAlias.editionStorageKey, title: jpAlias.title, artist: jpAlias.artist)
        let failingPrimary = SwitchFlipHTTPClient { _ in HTTPResponse(status: 503, data: Data()) }
        struct FixedAlias: TrackAliasResolver {
            func alias(for track: Track) async throws -> TrackAlias? { TrackAlias(title: "山海", artist: "雪峰", album: "Clouds") }
            func aliases(for track: Track) async throws -> [TrackAlias] { [TrackAlias(title: "山海", artist: "雪峰", album: "Clouds")] }
        }
        let jpService = LyricsService(
            provider: LRCLIBProvider(client: failingPrimary, userAgent: "Test"),
            store: jpStore,
            aliases: FixedAlias(),
            supplemental: EmptyLyricsProvider()
        )
        let jpRes = try await jpService.lyrics(for: track("Tides (Japanese Ver.)", "Snowcap", "Clouds", 198))
        if case .found(let doc) = jpRes {
            XCTAssertEqual(doc.lines.first?.text, "JAPANESE")
        } else {
            XCTFail("Expected Japanese manual alias during primary 503")
        }

        // 3. Replaying a song cached while aliases were OFF re-checks automatically once aliases turn ON.
        let replayDir = directory.appendingPathComponent("alias-replay", isDirectory: true)
        let aliasOn = AtomicBool(false)
        let replayClient = SwitchFlipHTTPClient { request in
            let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let title = query.first(where: { $0.name == "track_name" })?.value ?? ""
            if request.url.lastPathComponent == "search", title == "FixtureAlternate" {
                return HTTPResponse(status: 200, data: Data(#"[{"id":9,"trackName":"FixtureAlternate","artistName":"Artist","duration":160,"syncedLyrics":"[00:02.00]ALIAS-HIT"}]"#.utf8))
            }
            return HTTPResponse(status: request.url.lastPathComponent == "get" ? 404 : 200, data: Data("[]".utf8))
        }
        struct LiveToggleAlias: TrackAliasResolver {
            let flag: AtomicBool
            func isEnabled() async -> Bool { flag.value }
            func alias(for track: Track) async throws -> TrackAlias? {
                flag.value ? TrackAlias(title: "FixtureAlternate", artist: "Artist", album: "Album") : nil
            }
            func aliases(for track: Track) async throws -> [TrackAlias] {
                flag.value ? [TrackAlias(title: "FixtureAlternate", artist: "Artist", album: "Album")] : []
            }
        }
        let replayStore = LyricsStore(rootDirectory: replayDir)
        let replayService = LyricsService(
            provider: LRCLIBProvider(client: replayClient, userAgent: "Test"),
            store: replayStore,
            aliases: LiveToggleAlias(flag: aliasOn)
        )
        let song = track("合成样歌", "Artist", "Album", 160)
        let firstReplay = try await replayService.lyrics(for: song)
        XCTAssertEqual(firstReplay, .notFound)
        aliasOn.set(true)
        let replayHit = try await replayService.lyrics(for: song)
        if case .found(let doc) = replayHit {
            XCTAssertEqual(doc.lines.first?.text, "ALIAS-HIT")
        } else {
            XCTFail("Expected alias re-check after turning aliases ON")
        }
    }

    func testRemixVariantsRegroupingExactRankingInstrumentalistAndPartialQueueTimeout() {
        // 1. Same-producer Remix variants stay isolated; regrouped equivalent tags match.
        let baseRemix = MusicLibraryMatcher.recordingQualifiers(forTitle: "Tides (Bluefin Remix)")
        for variant in ["Bluefin Extended Remix", "Bluefin Mashup", "Bluefin VIP Remix", "Bluefin Radio Edit Remix"] {
            XCTAssertNotEqual(
                MusicLibraryMatcher.recordingQualifiers(forTitle: "Tides (\(variant))"),
                baseRemix,
                variant
            )
        }
        for (lhs, rhs) in [
            ("Tides (Live at Shore Hall)", "Tides (Live Version at Shore Hall)"),
            ("Tides (Bluefin Remix)", "Tides (Bluefin Remix Version)"),
            ("Tides (Live at Shore Hall) (Acoustic)", "Tides (Acoustic Live at Shore Hall)"),
            ("Tides (Live at Shore Hall) (Japanese Ver.)", "Tides (Live at Shore Hall, Japanese Ver.)"),
            ("Tides (Bluefin Remix) (English Ver.)", "Tides (Bluefin Remix, English Ver.)"),
        ] {
            XCTAssertEqual(
                MusicLibraryMatcher.recordingQualifiers(forTitle: lhs),
                MusicLibraryMatcher.recordingQualifiers(forTitle: rhs),
                "\(lhs) vs \(rhs)"
            )
        }

        // 2. Ordinary English words containing "instrumental" are NOT instrumental editions.
        XCTAssertFalse(TextNormalizer.hasInstrumentalMarker("The Instrumentalist"))
        XCTAssertFalse(TextNormalizer.hasInstrumentalMarker("Instrumentalists at Dawn"))
        XCTAssertTrue(TextNormalizer.hasInstrumentalMarker("Dawn (Instrumental)"))
        XCTAssertTrue(TextNormalizer.hasInstrumentalMarker("Dawn (Inst.)"))

        // 3. Exact full bilingual title and complete artist credit outrank partial overlap.
        let exactTitleTrack = track("南山 South", "雪峰", "Clouds", 198)
        let exactIdx = LyricsMatcher.bestIndex([
            candidate("北山 South", "雪峰", "Clouds", 198),
            candidate("南山 South", "雪峰", "Clouds", 198),
        ], for: exactTitleTrack)
        XCTAssertEqual(exactIdx, 1)

        let duetTrack = track("Tides", "Snowcap & Lakeside", "Clouds", 198)
        let duetIdx = LyricsMatcher.bestIndex([
            candidate("Tides", "Snowcap & Pine", "Clouds", 198),
            candidate("Tides", "Lakeside & Pine", "Clouds", 198),
            candidate("Tides", "Snowcap & Lakeside", "Clouds", 198),
        ], for: duetTrack)
        XCTAssertEqual(duetIdx, 2)

        // 4. MusicUpNextOutput preserves earlier rows while surfacing trailing timeout sentinel.
        let sep = String(MusicUpNextOutput.separator)
        let partial = "Prev\(sep)Artist\(sep)180\(sep)1\(sep)e\(sep)false\(sep)ID1\n\(MusicUpNextOutput.timedOut)\n"
        let queue = MusicUpNextOutput.queue(partial)
        XCTAssertEqual(queue.earlier.count, 1)
        XCTAssertTrue(queue.next.isEmpty)
        XCTAssertTrue(queue.timedOut)

        // 5. MusicLibraryMatcher.hasMatchingCandidates preserves ambiguous cross-artist pool for merging.
        let pool = [
            MusicLibraryCandidate(index: 0, title: "A", artist: "First", duration: 120, isLibraryKind: true),
            MusicLibraryCandidate(index: 1, title: "A", artist: "Second", duration: 120, isLibraryKind: true),
        ]
        XCTAssertTrue(MusicLibraryMatcher.hasMatchingCandidates(title: "A", artist: "", duration: 120, among: pool))
        XCTAssertTrue(MusicLibraryMatcher.matchingIndices(title: "A", artist: "", duration: 120, among: pool).isEmpty)
    }

    func testSamePersistentIDRejectsBlatantlyConflictingMetadata() {
        // P0-1: A torn snapshot that stitched A's metadata onto B's persistent ID
        // must be rejected when comparing against B.
        XCTAssertFalse(MusicLibraryMatcher.isSameRecording(
            persistentID: "PID-B",
            title: "Amber",
            artist: "Atlas",
            duration: 120,
            asPersistentID: "PID-B",
            title: "Blue",
            artist: "Birch",
            duration: 330
        ))
        XCTAssertFalse(MusicLibraryMatcher.isSameRecording(
            persistentID: "PID-B",
            title: "Amber",
            artist: "Atlas",
            duration: 120,
            asPersistentID: "PID-B",
            title: "Blue",
            artist: "Atlas",
            duration: 330
        ))
        // Still allow matching persistent ID when one side has missing fields (X08/X13)
        // or legitimate localized metadata of the same duration.
        XCTAssertTrue(MusicLibraryMatcher.isSameRecording(
            persistentID: "PID-A",
            title: "",
            artist: "Atlas",
            duration: 120,
            asPersistentID: "PID-A",
            title: "Amber",
            artist: "Atlas",
            duration: 120
        ))
        XCTAssertTrue(MusicLibraryMatcher.isSameRecording(
            persistentID: "PID-A",
            title: "Amber",
            artist: "Atlas",
            duration: 120,
            asPersistentID: "PID-A",
            title: "琥珀",
            artist: "Atlas",
            duration: 121
        ))
    }

    func testEmptyLabelTranslationFallbackNamesAdvanceAndCoexist() async throws {
        // P0-3: Punctuation-only title ("...") with empty artist produces empty cleaned label;
        // fallback filenames must still advance and let distinct fingerprints coexist.
        let song = track("...", "", "Album", 170)
        let key = LyricsStore.translationKey(lyricsKey: song.lyricsKey, identity: "offline:fixture", targetLanguage: "zh-Hans")
        let fp1 = TranslationPlanner.fingerprint(of: ["line-alpha"])
        let fp2 = TranslationPlanner.fingerprint(of: ["line-beta"])
        let sampleRow = LyricsStore.TranslationRecord(
            key: key,
            fingerprint: fp2,
            storedAt: Date(),
            translations: ["x": "y"],
            lyricsKey: song.lyricsKey,
            identity: "offline:fixture",
            targetLanguage: "zh-Hans",
            title: song.title,
            artist: song.artist
        )
        let base = LyricsStore.translationFileName(for: sampleRow)
        let short = StoredFileName.shortHash(of: fp2)
        let variants = [base] + [short, "\(short)-2", "\(short)-3", "\(short)-1000"].map {
            LyricsStore.translationFileName(for: sampleRow, fingerprintTag: $0)
        }
        XCTAssertEqual(Set(variants).count, 5)

        // Long CJK tags still preserve disambiguator inside `[...·shortHash]`.
        let longTagA = StoredFileName.make(
            title: "...",
            artist: "",
            tags: ["中文超长标签测试名称一二三四五六七八九十", "另一个超长模型标识"],
            disambiguator: "abc12345-2",
            key: key,
            extension: "json"
        )
        let longTagB = StoredFileName.make(
            title: "...",
            artist: "",
            tags: ["中文超长标签测试名称一二三四五六七八九十", "另一个超长模型标识"],
            disambiguator: "abc12345-3",
            key: key,
            extension: "json"
        )
        XCTAssertNotEqual(longTagA, longTagB)

        let store = LyricsStore(rootDirectory: directory.appendingPathComponent("empty-label-tr", isDirectory: true))
        await store.storeTranslations(
            ["a": "甲"],
            lyricsKey: song.lyricsKey,
            identity: "offline:fixture",
            targetLanguage: "zh-Hans",
            fingerprint: fp1,
            title: song.title,
            artist: song.artist
        )
        await store.storeTranslations(
            ["b": "乙"],
            lyricsKey: song.lyricsKey,
            identity: "offline:fixture",
            targetLanguage: "zh-Hans",
            fingerprint: fp2,
            title: song.title,
            artist: song.artist
        )
        let reloaded = LyricsStore(rootDirectory: directory.appendingPathComponent("empty-label-tr", isDirectory: true))
        let got1 = await reloaded.translations(for: key, fingerprint: fp1)
        let got2 = await reloaded.translations(for: key, fingerprint: fp2)
        XCTAssertEqual(got1, ["a": "甲"])
        XCTAssertEqual(got2, ["b": "乙"])
    }

    func testU10LegacyCacheAndManualBytesPreservedAcrossAllPhasesAndEllipsisControls() async throws {
        // P1-1 & P2-2: Legacy truncated bare-key Cache JSON and Manual LRC stay byte-identical
        // across read, import, auto miss, and auto hit; short natural ellipsis & artist-only
        // truncations are NOT misflagged as truncated titles.
        let longTitle = String(repeating: "星", count: 51)
        let longStudio = track(longTitle, "Artist", "", 161)
        let legacyCacheName = StoredFileName.make(title: longTitle + " (Live)", artist: "Artist", tags: [], key: longStudio.lyricsKey, extension: "json")
        let legacyManualName = StoredFileName.make(title: longTitle + " (Live)", artist: "Artist", tags: [], key: longStudio.lyricsKey, extension: "lrc")
        XCTAssertTrue(StoredFileName.isTruncatedTitle(in: legacyCacheName, hasArtist: true))

        // Controls: artist-only truncation and naturally ellipsis-ending short title.
        let artistOnlyName = StoredFileName.make(title: "Cloud", artist: String(repeating: "长", count: 46), tags: [], key: "cloud|artist|161", extension: "json")
        let endsEllipsisName = StoredFileName.make(title: "Loading…", artist: "Artist", tags: [], key: "loading|artist|161", extension: "json")
        XCTAssertFalse(StoredFileName.isTruncatedTitle(in: artistOnlyName, hasArtist: true))
        XCTAssertFalse(StoredFileName.isTruncatedTitle(in: endsEllipsisName, hasArtist: true))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        struct LegacyRev5Cache: Encodable {
            let key: String
            let storedAt: Date
            let lookupRevision: Int
            let document: LyricsDocument
        }
        let legacyDoc = LRCParser.parse("[00:01.00]LEGACY-LIVE\n[01:54.00]END", source: "legacy")
        let legacyCacheBytes = try encoder.encode(LegacyRev5Cache(
            key: longStudio.lyricsKey,
            storedAt: Date(timeIntervalSince1970: 1_767_000_000),
            lookupRevision: 5,
            document: legacyDoc
        ))
        let legacyManualBytes = Data("[00:01.00]LEGACY-LIVE\n[01:54.00]END".utf8)

        for phase in ["import", "miss", "hit"] {
            let root = directory.appendingPathComponent("u10-\(phase)", isDirectory: true)
            let cacheDir = root.appendingPathComponent("Cache", isDirectory: true)
            let manualDir = root.appendingPathComponent("Manual", isDirectory: true)
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: manualDir, withIntermediateDirectories: true)
            let oldCacheURL = cacheDir.appendingPathComponent(legacyCacheName)
            let oldManualURL = manualDir.appendingPathComponent(legacyManualName)
            try legacyCacheBytes.write(to: oldCacheURL)
            try legacyManualBytes.write(to: oldManualURL)

            let store = LyricsStore(rootDirectory: root)
            switch phase {
            case "import":
                try await store.saveManualLyrics("[00:02.00]NEW-STUDIO", for: longStudio.editionStorageKey, title: longStudio.title, artist: longStudio.artist)
                let reread = await LyricsStore(rootDirectory: root).manualDocument(for: longStudio)
                XCTAssertEqual(reread?.lines.first?.text, "NEW-STUDIO")
            case "miss":
                let svc = LyricsService(provider: EmptyLyricsProvider(), store: store)
                let res = try await svc.lyrics(for: longStudio)
                XCTAssertEqual(res, .notFound)
            default:
                let client = SwitchFlipHTTPClient { _ in
                    HTTPResponse(status: 200, data: Data(#"{"id":1,"trackName":"\#(longTitle)","artistName":"Artist","duration":161,"syncedLyrics":"[00:01.00]NEW-HIT"}"#.utf8))
                }
                let svc = LyricsService(provider: LRCLIBProvider(client: client, userAgent: "Test"), store: store)
                let res = try await svc.lyrics(for: longStudio)
                if case .found(let doc) = res {
                    XCTAssertEqual(doc.lines.first?.text, "NEW-HIT")
                } else {
                    XCTFail("Expected hit in U10 hit phase")
                }
            }
            XCTAssertEqual(try Data(contentsOf: oldCacheURL), legacyCacheBytes, "Legacy Cache overwritten in \(phase)")
            XCTAssertEqual(try Data(contentsOf: oldManualURL), legacyManualBytes, "Legacy Manual overwritten in \(phase)")
        }
    }

    func testAdmissionThresholdCreditRankingCommaQualifiersAndGuestCacheIsolation() async throws {
        // P1-2: Substring-only Reprise does not pass admission threshold even with full artist + album.
        let openSky = track("Open Sky", "Lake Echo", "Northbound", 204)
        XCTAssertNil(LyricsMatcher.bestIndex([
            candidate("Open Sky Reprise", "Lake Echo", "Northbound", 207, synced: false),
            candidate("Open Sky Reprise", "Lake Echo", "Northbound", 0, synced: true),
        ], for: openSky))
        let noDurationOpenSky = track("Open Sky", "Lake Echo", "Northbound", 0)
        XCTAssertNil(LyricsMatcher.bestIndex([
            candidate("Open Sky Reprise", "Lake Echo", "Northbound", 96, synced: true),
        ], for: noDurationOpenSky))

        // Featured credit distinction across feat./ft./featuring/&.
        for marker in [" feat. ", " ft. ", " featuring ", " & "] {
            let target = track("Cloudline", "Lake Echo\(marker)Aster", "Northbound", 204)
            let best = LyricsMatcher.bestIndex([
                candidate("Cloudline", "Lake Echo\(marker)Moss", "Northbound", 204),
                candidate("Cloudline", "Lake Echo\(marker)Aster", "Northbound", 204),
            ], for: target)
            XCTAssertEqual(best, 1, marker)
        }

        // Contradictory bilingual native half loses even without album or with 1.2s drift.
        let bilingual = track("暮色 Dusk", "北岸", "Northbound", 204)
        XCTAssertEqual(LyricsMatcher.bestIndex([
            candidate("晨光 Dusk", "北岸", "Northbound", 204),
            candidate("暮色 Dusk", "北岸", "", 204),
        ], for: bilingual), 1)
        XCTAssertEqual(LyricsMatcher.bestIndex([
            candidate("晨光 Dusk", "北岸", "Northbound", 204),
            candidate("暮色 Dusk", "北岸", "Northbound", 205.2),
        ], for: bilingual), 1)

        // Explicit language edition beats untagged even across normal 1.2s duration drift.
        let jpTrack = track("Cloudline (Japanese Ver.)", "Lake Echo", "Northbound", 204)
        XCTAssertEqual(LyricsMatcher.bestIndex([
            candidate("Cloudline", "Lake Echo", "Northbound", 204),
            candidate("Cloudline (Japanese Ver.)", "Lake Echo", "Northbound", 205.2),
        ], for: jpTrack), 1)

        // P1-3: Comma/semicolon qualifier splitting before feat., comma live year, split Extended & Club Mix.
        XCTAssertEqual(TextNormalizer.languageEdition("云间 (feat. Pine, KR Ver.)"), "ko")
        XCTAssertEqual(TextNormalizer.languageEdition("云间 (feat. Pine, JP Ver.)"), "ja")
        XCTAssertEqual(
            MusicLibraryMatcher.recordingQualifiers(forTitle: "Firelight (feat. Bayside, Live)"),
            ["live"]
        )
        XCTAssertEqual(
            MusicLibraryMatcher.recordingQualifiers(forTitle: "Firelight (Live at East Hall, 2021)"),
            MusicLibraryMatcher.recordingQualifiers(forTitle: "Firelight (Live at East Hall 2021)")
        )
        XCTAssertNotEqual(
            MusicLibraryMatcher.recordingQualifiers(forTitle: "Firelight (Live at East Hall, 2021)"),
            MusicLibraryMatcher.recordingQualifiers(forTitle: "Firelight (Live at East Hall, 2024)")
        )
        let baysideRemix = MusicLibraryMatcher.recordingQualifiers(forTitle: "Firelight (Bayside Remix)")
        let baysideExt = MusicLibraryMatcher.recordingQualifiers(forTitle: "Firelight (Bayside Extended Remix)")
        XCTAssertEqual(
            MusicLibraryMatcher.recordingQualifiers(forTitle: "Firelight (Bayside Remix, Extended)"),
            baysideExt
        )
        XCTAssertEqual(
            MusicLibraryMatcher.recordingQualifiers(forTitle: "Firelight (Bayside Remix) (Extended)"),
            baysideExt
        )
        XCTAssertNotEqual(baysideExt, baysideRemix)
        XCTAssertNotEqual(
            MusicLibraryMatcher.recordingQualifiers(forTitle: "Firelight (Bayside Club Mix)"),
            baysideRemix
        )

        // Conflicting featured guest does not reuse the other guest's Cache entry.
        let guestStore = LyricsStore(rootDirectory: directory.appendingPathComponent("guest-cache", isDirectory: true))
        let guestA = track("Cloudline", "Lake Echo feat. Pine", "Northbound", 204)
        let guestB = track("Cloudline", "Lake Echo feat. Moss", "Northbound", 204)
        let pineDoc = LRCParser.parse("[00:01.00]PINE", source: "fixture")
        await guestStore.storeProviderResult(.found(pineDoc), for: guestA.editionStorageKey, title: guestA.title, artist: guestA.artist)
        let hitA = await guestStore.cachedEntry(for: guestA.editionStorageKey, legacyBaseKey: nil, expectedEditionQualifiers: [], sourceTitle: guestA.title, sourceArtist: guestA.artist)
        let hitB = await guestStore.cachedEntry(for: guestB.editionStorageKey, legacyBaseKey: nil, expectedEditionQualifiers: [], sourceTitle: guestB.title, sourceArtist: guestB.artist)
        XCTAssertEqual(hitA, .document(pineDoc))
        XCTAssertNil(hitB)
    }

    func testPrimaryFallbackAlias503AliasManualFreshnessMidPrimaryActivationAndRevokedSupplementalAlias() async throws {
        // P1-4: Primary plain + alias /api/get 503 and /api/search 503 both recover on replay.
        for failPath in ["get", "search"] {
            let subDir = directory.appendingPathComponent("p1-4-\(failPath)", isDirectory: true)
            let failOnce = AtomicBool(true)
            let client = SwitchFlipHTTPClient { request in
                let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let title = query.first(where: { $0.name == "track_name" })?.value ?? ""
                let isAlias = title == "云间"
                if request.url.lastPathComponent == "get" {
                    if !isAlias {
                        return HTTPResponse(status: 200, data: Data(#"{"id":1,"trackName":"Cloudline","artistName":"Lake Echo","duration":204,"plainLyrics":"PRIMARY"}"#.utf8))
                    }
                    if failPath == "get" && failOnce.value {
                        failOnce.set(false)
                        return HTTPResponse(status: 503, data: Data())
                    }
                    return HTTPResponse(status: 404, data: Data())
                }
                if !isAlias { return HTTPResponse(status: 200, data: Data("[]".utf8)) }
                if failPath == "search" && failOnce.value {
                    failOnce.set(false)
                    return HTTPResponse(status: 503, data: Data())
                }
                return HTTPResponse(status: 200, data: Data(#"[{"id":2,"trackName":"云间","artistName":"湖声","duration":204,"syncedLyrics":"[00:01.00]TIMED"}]"#.utf8))
            }
            struct FixedCloudAlias: TrackAliasResolver {
                func alias(for track: Track) async throws -> TrackAlias? { TrackAlias(title: "云间", artist: "湖声", album: "Northbound") }
                func aliases(for track: Track) async throws -> [TrackAlias] { [TrackAlias(title: "云间", artist: "湖声", album: "Northbound")] }
            }
            let svc = LyricsService(
                provider: LRCLIBProvider(client: client, userAgent: "Test"),
                store: LyricsStore(rootDirectory: subDir),
                aliases: FixedCloudAlias(),
                supplemental: EmptyLyricsProvider()
            )
            let song = track("Cloudline", "Lake Echo", "Northbound", 204)
            let first = try await svc.lyrics(for: song)
            if case .found(let doc) = first { XCTAssertEqual(doc.kind, .unsynced) } else { XCTFail("Expected plain fallback") }
            let replay = try await svc.lyrics(for: song)
            if case .found(let doc) = replay {
                XCTAssertEqual(doc.kind, .synced)
                XCTAssertEqual(doc.lines.first?.text, "TIMED")
            } else {
                XCTFail("Expected replay recovery after alias \(failPath) 503")
            }
        }

        // P1-5a: Borrowed alias manual lyrics reflect edits immediately on replay (not frozen in Cache/).
        let manStore = LyricsStore(rootDirectory: directory.appendingPathComponent("alias-manual-fresh", isDirectory: true))
        let altTrack = track("FixtureAlternate", "Artist", "Album", 160)
        try await manStore.saveManualLyrics("[00:01.00]FIRST", for: altTrack.editionStorageKey, title: altTrack.title, artist: altTrack.artist)
        struct AltAlias: TrackAliasResolver {
            let flag: AtomicBool
            func isEnabled() async -> Bool { flag.value }
            func alias(for track: Track) async throws -> TrackAlias? { flag.value ? TrackAlias(title: "FixtureAlternate", artist: "Artist", album: "Album") : nil }
            func aliases(for track: Track) async throws -> [TrackAlias] { flag.value ? [TrackAlias(title: "FixtureAlternate", artist: "Artist", album: "Album")] : [] }
        }
        let alwaysOn = AtomicBool(true)
        let emptyClient = SwitchFlipHTTPClient { req in
            HTTPResponse(status: req.url.lastPathComponent == "get" ? 404 : 200, data: Data("[]".utf8))
        }
        let manSvc = LyricsService(
            provider: LRCLIBProvider(client: emptyClient, userAgent: "Test"),
            store: manStore,
            aliases: AltAlias(flag: alwaysOn)
        )
        let origTrack = track("合成样歌", "Artist", "Album", 160)
        let r1 = try await manSvc.lyrics(for: origTrack)
        if case .found(let d1) = r1 { XCTAssertEqual(d1.lines.first?.text, "FIRST") } else { XCTFail("Expected FIRST") }
        try await manStore.saveManualLyrics("[00:02.00]SECOND", for: altTrack.editionStorageKey, title: altTrack.title, artist: altTrack.artist)
        let r2 = try await manSvc.lyrics(for: origTrack)
        if case .found(let d2) = r2 { XCTAssertEqual(d2.lines.first?.text, "SECOND") } else { XCTFail("Expected SECOND") }

        // P1-5b: Enabling aliases mid-primary lookup records actual attempt so replay does not re-query.
        let midFlag = AtomicBool(false)
        let midClient = SwitchFlipHTTPClient { req in
            if req.url.lastPathComponent == "get",
               let q = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems,
               q.first(where: { $0.name == "track_name" })?.value == "合成样歌" {
                midFlag.set(true)
            }
            return HTTPResponse(status: req.url.lastPathComponent == "get" ? 404 : 200, data: Data("[]".utf8))
        }
        let midSvc = LyricsService(
            provider: LRCLIBProvider(client: midClient, userAgent: "Test"),
            store: LyricsStore(rootDirectory: directory.appendingPathComponent("mid-primary", isDirectory: true)),
            aliases: AltAlias(flag: midFlag)
        )
        _ = try await midSvc.lyrics(for: origTrack)
        let countAfterFirst = await midClient.requests.count
        _ = try await midSvc.lyrics(for: origTrack)
        let countAfterSecond = await midClient.requests.count
        XCTAssertEqual(countAfterFirst, countAfterSecond)

        // P2-3: Revoking alias during simulated Kugou lookup prevents follow-up alias-derived requests.
        let kgAliasOn = AtomicBool(true)
        let kgClient = SwitchFlipHTTPClient { req in
            let host = req.url.host ?? ""
            let q = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let isAlt = q.contains { $0.value?.contains("FixtureAlternate") == true }
            if host == "mobileservice.kugou.com" {
                if isAlt { kgAliasOn.set(false) }
                return HTTPResponse(status: 200, data: Data(#"{"data":{"info":[]}}"#.utf8))
            }
            if host == "lyrics.kugou.com" {
                return HTTPResponse(status: 200, data: Data(#"{"candidates":[]}"#.utf8))
            }
            return HTTPResponse(status: req.url.lastPathComponent == "get" ? 404 : 200, data: Data("[]".utf8))
        }
        let kgProvider = KugouLyricsProvider(
            client: kgClient,
            pacer: RequestPacer(limit: 1000, window: 1),
            userAgent: "Test",
            isAllowed: { true }
        )
        let kgSvc = LyricsService(
            provider: LRCLIBProvider(client: kgClient, userAgent: "Test"),
            store: LyricsStore(rootDirectory: directory.appendingPathComponent("kg-revoke", isDirectory: true)),
            aliases: AltAlias(flag: kgAliasOn),
            supplemental: kgProvider
        )
        _ = try await kgSvc.lyrics(for: origTrack)
        let kgRequests = await kgClient.requests
        let lateAliasKugou = kgRequests.filter { req in
            req.url.host == "lyrics.kugou.com"
                && (URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems ?? []).contains {
                    $0.value?.contains("FixtureAlternate") == true
                }
        }
        XCTAssertTrue(lateAliasKugou.isEmpty)
    }
}

private final class AtomicBool: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool
    init(_ initial: Bool) { storage = initial }
    var value: Bool { lock.withLock { storage } }
    func set(_ next: Bool) { lock.withLock { storage = next } }
}

private actor AsyncGate {
    private var entered = false
    private var enterWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        entered = true
        for waiter in enterWaiters { waiter.resume() }
        enterWaiters.removeAll()
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enterWaiters.append($0) }
    }

    func release() {
        for waiter in releaseWaiters { waiter.resume() }
        releaseWaiters.removeAll()
    }
}

private actor SwitchFlipHTTPClient: HTTPClient {
    let handler: @Sendable (HTTPRequest) async throws -> HTTPResponse
    private(set) var requests: [HTTPRequest] = []

    init(handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        return try await handler(request)
    }
}

private struct EmptyLyricsProvider: LyricsProvider {
    func lyrics(for track: Track) async throws -> LyricsLookupResult { .notFound }
}
