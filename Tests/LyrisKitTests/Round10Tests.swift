import XCTest
@testable import LyrisKit

/// Fixes from the 12-09 field report.
final class Round10Tests: XCTestCase {
    // MARK: Bracket aliases (the MUCC case)

    private let mucc = Track(
        id: "mucc",
        title: "ニルヴァーナ(Shangri-La Edit)",
        artist: "MUCC",
        album: "シャングリラ",
        duration: 240.8
    )
    private let muccRecord = LyricsCandidate(
        title: "Nirvana -Shangri-la edit- (ニルヴァーナ -Shangri-la edit-)",
        artist: "MUCC",
        album: "Shangri-La [Limited Edition B]",
        duration: 241,
        hasSyncedLyrics: true
    )

    func testBracketAliasInAnotherScriptIsAName() {
        XCTAssertEqual(TextNormalizer.bracketAliases("Nirvana (ニルヴァーナ)"), ["ニルヴァーナ"])
        XCTAssertEqual(TextNormalizer.bracketAliases("告白气球 (Love Confession)"), ["Love Confession"])
        XCTAssertEqual(TextNormalizer.bracketAliases(muccRecord.title), ["ニルヴァーナ"])
        XCTAssertEqual(TextNormalizer.bracketAliases("봄날 [Spring Day]"), ["Spring Day"])
    }

    func testVersionAndCreditBracketsAreNotNames() {
        XCTAssertEqual(TextNormalizer.bracketAliases(mucc.title), [])
        XCTAssertEqual(TextNormalizer.bracketAliases("夜曲 (Live)"), [])
        XCTAssertEqual(TextNormalizer.bracketAliases("晴天 (feat. Someone)"), [])
        XCTAssertEqual(TextNormalizer.bracketAliases("Song (Remastered 2011)"), [])
        // Same script as the title: a subtitle, not another name.
        XCTAssertEqual(TextNormalizer.bracketAliases("Song 2 (Woo Hoo)"), [])
    }

    func testWrappedVersionSuffixIsStripped() {
        XCTAssertEqual(TextNormalizer.primaryTitle("Nirvana -Shangri-la edit-"), "Nirvana")
        XCTAssertEqual(TextNormalizer.primaryTitle("夜に駆ける ～Acoustic ver.～"), "夜に駆ける")
        XCTAssertEqual(TextNormalizer.comparisonKey("Nirvana -Shangri-la edit-"), "nirvana")
        // Not a version note, and hyphenated words stay whole.
        XCTAssertEqual(TextNormalizer.primaryTitle("Love ~Destiny~"), "Love ~Destiny~")
        XCTAssertEqual(TextNormalizer.primaryTitle("Twenty-one-"), "Twenty-one-")
        XCTAssertEqual(TextNormalizer.primaryTitle("Forever -River-"), "Forever -River-")
    }

    func testStorageKeysDoNotChange() {
        // matchKey names files on disk; it keeps its old rules.
        XCTAssertEqual(TextNormalizer.matchKey("Nirvana -Shangri-la edit-"), "nirvanashangrilaedit")
        XCTAssertEqual(TextNormalizer.matchKey(mucc.title), "ニルヴァーナ")
    }

    func testMatcherAcceptsRecordThatNamesTheSongInBrackets() {
        let score = LyricsMatcher.score(muccRecord, for: mucc)
        XCTAssertNotNil(score)
        XCTAssertGreaterThanOrEqual(score ?? 0, LyricsMatcher.minimumScore)
        XCTAssertEqual(LyricsMatcher.bestIndex([muccRecord], for: mucc), 0)
    }

    func testMatcherAcceptsTheReverseToo() {
        // The player gives both names, the database only the Japanese one.
        let track = Track(id: "r", title: muccRecord.title, artist: "MUCC", album: "", duration: 241)
        let record = LyricsCandidate(title: "ニルヴァーナ", artist: "MUCC", album: "", duration: 241, hasSyncedLyrics: true)
        XCTAssertEqual(LyricsMatcher.bestIndex([record], for: track), 0)
    }

    func testMatcherStillRejectsAnotherSongByTheSameArtist() {
        let other = LyricsCandidate(title: "World", artist: "MUCC", album: "Shangri-La", duration: 241, hasSyncedLyrics: true)
        XCTAssertNil(LyricsMatcher.score(other, for: mucc))
    }

    func testSearchesTryTheBracketAlias() {
        let provider = LRCLIBProvider(userAgent: "test")
        let track = Track(id: "a", title: "Nirvana (ニルヴァーナ)", artist: "MUCC", album: "", duration: 241)
        let queries = provider.searchQueries(for: track).map { $0.map { "\($0.0)=\($0.1)" }.joined(separator: "&") }
        XCTAssertTrue(queries.contains("track_name=ニルヴァーナ&artist_name=MUCC"), "\(queries)")
    }

    // MARK: Translation archive shared by Spotify and Apple Music

    private func temporaryStore() -> (LyricsStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyris-round10-\(UUID().uuidString)", isDirectory: true)
        return (LyricsStore(rootDirectory: directory), directory)
    }

    func testSameLyricTextIsReusedUnderAnotherSongName() async {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Translated while playing in Spotify, where the guest is in the title.
        await store.storeTranslations(
            ["Hello": "你好"],
            lyricsKey: "only|nickiminaj|312",
            identity: "openai:https://api.deepseek.com|deepseek-flash",
            targetLanguage: "zh-Hans",
            fingerprint: "fp-only",
            title: "Only (feat. Drake, Lil Wayne & Chris Brown)",
            artist: "Nicki Minaj",
            source: "spotify"
        )
        // Apple Music names the same recording differently, one second off.
        let found = await store.archivedTranslations(
            lyricsKey: "onlyexplicit|nickiminajdrake|313",
            targetLanguage: "zh-Hans",
            fingerprint: "fp-only"
        )
        XCTAssertEqual(found.first?.translations, ["Hello": "你好"])
        let direct = await store.translations(
            for: LyricsStore.translationKey(
                lyricsKey: "onlyexplicit|nickiminajdrake|313",
                identity: "openai:https://api.deepseek.com|deepseek-flash",
                targetLanguage: "zh-Hans"
            ),
            fingerprint: "fp-only"
        )
        XCTAssertEqual(direct, ["Hello": "你好"])
    }

    func testOtherLyricsOrAnotherLanguageAreNotReused() async {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        await store.storeTranslations(
            ["Hello": "你好"],
            lyricsKey: "only|nickiminaj|312",
            identity: "x",
            targetLanguage: "zh-Hans",
            fingerprint: "fp-only"
        )
        let otherText = await store.archivedTranslations(lyricsKey: "a|b|1", targetLanguage: "zh-Hans", fingerprint: "fp-other")
        XCTAssertTrue(otherText.isEmpty)
        let otherLanguage = await store.archivedTranslations(lyricsKey: "a|b|1", targetLanguage: "en", fingerprint: "fp-only")
        XCTAssertTrue(otherLanguage.isEmpty)
        // Same song name, different lyric text: still not reused.
        let sameName = await store.archivedTranslations(lyricsKey: "only|nickiminaj|312", targetLanguage: "zh-Hans", fingerprint: "fp-other")
        XCTAssertTrue(sameName.isEmpty)
    }

    func testArchiveRecordsWhichPlayerTheSongCameFrom() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        await store.storeTranslations(
            ["Hello": "你好"],
            lyricsKey: "only|nickiminaj|312",
            identity: "x",
            targetLanguage: "zh-Hans",
            fingerprint: "fp-only",
            title: "Only",
            artist: "Nicki Minaj",
            source: PlayerSource(trackID: "music:ABC123")?.rawValue
        )
        let root = LyricsStore.defaultTranslationDirectory(in: directory)
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "json" } ?? []
        let text = try String(contentsOf: XCTUnwrap(files.first), encoding: .utf8)
        XCTAssertTrue(text.contains("\"source\""), text)
        XCTAssertTrue(text.contains("appleMusic"), text)
        // Records written before this field still load.
        let old = #"{"key":"a|b|1|x|zh-Hans","fingerprint":"f","storedAt":"2026-12-01T00:00:00Z","translations":{"a":"甲"}}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertNoThrow(try decoder.decode(LyricsStore.TranslationRecord.self, from: Data(old.utf8)))
    }
}
