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

        await store.removeManualLyrics(for: appleMusicSamePrimary.lyricsKey)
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
    }
}
