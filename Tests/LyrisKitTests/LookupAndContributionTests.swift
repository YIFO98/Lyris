import Foundation
import XCTest
@testable import LyrisKit

final class LookupAndContributionTests: XCTestCase {
    private final class MockHTTPClient: HTTPClient, @unchecked Sendable {
        let handler: @Sendable (HTTPRequest) throws -> HTTPResponse

        init(handler: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) {
            self.handler = handler
        }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            try handler(request)
        }
    }

    private func temporaryStore() -> (LyricsStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyris-lookup-contrib-\(UUID().uuidString)", isDirectory: true)
        return (LyricsStore(rootDirectory: directory), directory)
    }

    /// Reproduces the real Apple Music daily-playlist miss on Fish Leong's
    /// "愛久見人心": LRCLIB `/api/search` returns an empty stub with matching
    /// album (`score = 7.5` before filtering) alongside a full synced record on
    /// another album (`score = 7.0`). Empty stubs must never shadow real lyrics.
    func testEmptyStubRecordDoesNotShadowSyncedSiblingInSearch() async throws {
        let searchPayload = """
        [
          {
            "id": 11917675,
            "trackName": "愛久見人心",
            "artistName": "梁靜茹",
            "albumName": "愛久見人心",
            "duration": 296.0,
            "instrumental": false,
            "plainLyrics": null,
            "syncedLyrics": null
          },
          {
            "id": 13254649,
            "trackName": "愛久見人心",
            "artistName": "梁靜茹",
            "albumName": "久見人心",
            "duration": 296.62,
            "instrumental": false,
            "plainLyrics": "我冷漠 是不想被看出 太容易 被感動觸及",
            "syncedLyrics": "[00:14.80]我冷漠 是不想被看出 太容易 被感動觸及\\n[00:22.10]我比較喜歡 現在的自己 不太想 回到過去"
          }
        ]
        """

        let client = MockHTTPClient { request in
            if request.url.path.hasSuffix("/get") {
                return HTTPResponse(status: 404, data: Data())
            }
            return HTTPResponse(status: 200, data: Data(searchPayload.utf8))
        }

        let provider = LRCLIBProvider(client: client, userAgent: "LyrisTests")
        let track = Track(
            id: "apple:love-heart",
            title: "愛久見人心",
            artist: "梁靜茹",
            album: "愛久見人心",
            duration: 295.7
        )

        let result = try await provider.lyrics(for: track)
        guard case .found(let doc) = result else {
            return XCTFail("Expected synced lyrics to win over empty stub, got \(result)")
        }
        XCTAssertEqual(doc.kind, .synced)
        XCTAssertEqual(doc.lines.count, 2)
    }

    func testMultiArtistCollaboratorsExtractFullCreditAndCoArtistsWithoutSplittingSlashBands() {
        XCTAssertEqual(TextNormalizer.primaryArtist("古巨基&吕爵安"), "古巨基")
        XCTAssertEqual(TextNormalizer.primaryArtist("HUNTR/X"), "HUNTR/X")
        XCTAssertEqual(TextNormalizer.artistCollaborators("HUNTR/X"), [])
        XCTAssertEqual(TextNormalizer.artistCollaborators("R&B"), [])

        let collabs = TextNormalizer.artistCollaborators("古巨基 & Edan 吕爵安")
        XCTAssertTrue(collabs.contains("古巨基 & Edan 吕爵安"))
        XCTAssertTrue(collabs.contains("Edan 吕爵安"))
        XCTAssertTrue(collabs.contains("Edan"))
        XCTAssertTrue(collabs.contains("吕爵安"))

        let track = Track(
            id: "apple:duet",
            title: "不該",
            artist: "周杰倫 & 張惠妹",
            album: "周杰倫的床邊故事",
            duration: 290
        )
        let candidate = LyricsCandidate(
            title: "不該",
            artist: "張惠妹",
            album: "周杰倫的床邊故事",
            duration: 290,
            hasSyncedLyrics: true
        )
        XCTAssertNotNil(LyricsMatcher.bestIndex([candidate], for: track))
    }

    func testContributionDeltaAndValidationRejectPlaintextAndKeepOnlyNewSongs() throws {
        let h1 = SharedLineKey.key(for: "First original line")
        let h2 = SharedLineKey.key(for: "Second original line")

        let existing = SharedTranslationPack(
            formatVersion: 2,
            generatedOn: "2026-12-12",
            count: 1,
            entries: [
                .init(
                    lyricsKey: "old|artist|200",
                    targetLanguage: "zh-Hans",
                    fingerprint: "1111222233334444",
                    title: "Old Song",
                    artist: "Artist",
                    style: "poetic",
                    translations: [h1: "旧译文"]
                ),
            ]
        )

        let local = SharedTranslationPack(
            formatVersion: 2,
            generatedOn: "2026-12-12",
            count: 2,
            entries: existing.entries + [
                .init(
                    lyricsKey: "juliette|haileypicardi|148",
                    targetLanguage: "zh-Hans",
                    fingerprint: "7d826ea47d391eb8",
                    title: "juliette",
                    artist: "Hailey Picardi",
                    style: "poetic",
                    translations: [h2: "茱丽叶，请别转身离去"]
                ),
            ]
        )

        let delta = local.delta(excluding: existing)
        XCTAssertEqual(delta.entries.count, 1)
        XCTAssertEqual(delta.entries.first?.title, "juliette")
        XCTAssertNoThrow(try delta.validateForContribution())

        let leakedPlaintext = SharedTranslationPack(
            formatVersion: 2,
            entries: [
                .init(
                    lyricsKey: "bad|artist|180",
                    targetLanguage: "zh-Hans",
                    fingerprint: "abcdef0123456789",
                    translations: ["Un-hashed original lyric line": "这句带了原文键"]
                ),
            ]
        )
        XCTAssertThrowsError(try leakedPlaintext.validateForContribution()) { error in
            XCTAssertEqual(error as? SharedPackContributionValidationError, .unhashedLineKey(entryIndex: 0))
        }
    }

    func testPullingSharedPackNeverOverwritesPersonalTranslationsAndUpgradesSystemOnes() async {
        let (store, dir) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let line = "Hold me closer in the rain"
        let doc = LyricsDocument(kind: .synced, lines: [LyricLine(id: 0, time: 10, text: line)], source: "LRCLIB")
        let fp1 = "aaaa1111bbbb2222"
        let fp2 = LyricsStore.fileName(for: [line].joined(separator: "\u{1F}"))
        let fp3 = "eeee5555ffff6666"

        // 1) User A already paid for their own custom AI translation of Song 1
        await store.storeTranslations(
            [line: "【用户私人精翻】在雨里抱紧我"],
            lyricsKey: "song1|artist|200",
            identity: "openai:https://api.deepseek.com|deepseek-chat~natural",
            targetLanguage: "zh-Hans",
            fingerprint: fp1,
            title: "Song 1",
            artist: "Artist"
        )

        // 2) User A only had free macOS system translation (`apple:en`) for Song 2
        await store.storeTranslations(
            [line: "【系统机翻】在雨中靠近抱我"],
            lyricsKey: "song2|artist|210",
            identity: "apple:en",
            targetLanguage: "zh-Hans",
            fingerprint: fp2,
            title: "Song 2",
            artist: "Artist"
        )

        let incomingPack = SharedTranslationPack(
            formatVersion: 2,
            generatedOn: "2026-12-12",
            count: 3,
            entries: [
                .init(
                    lyricsKey: "song1|artist|200",
                    targetLanguage: "zh-Hans",
                    fingerprint: fp1,
                    title: "Song 1",
                    artist: "Artist",
                    style: "poetic",
                    translations: [SharedLineKey.key(for: line): "【共享词库】雨幕里将我拥紧"]
                ),
                .init(
                    lyricsKey: "song2|artist|210",
                    targetLanguage: "zh-Hans",
                    fingerprint: fp2,
                    title: "Song 2",
                    artist: "Artist",
                    style: "poetic",
                    translations: [SharedLineKey.key(for: line): "【共享词库】雨幕里将我拥紧"]
                ),
                .init(
                    lyricsKey: "song3|artist|220",
                    targetLanguage: "zh-Hans",
                    fingerprint: fp3,
                    title: "Song 3",
                    artist: "Artist",
                    style: "poetic",
                    translations: [SharedLineKey.key(for: line): "【共享词库】全新曲目零消耗双语"]
                ),
            ]
        )

        let mergeResult = await store.importSharedPack(incomingPack)
        XCTAssertEqual(mergeResult.skippedExisting, 1, "Personal paid translation must be skipped")
        XCTAssertEqual(mergeResult.imported, 2, "System-only song and brand-new song must import")

        // Verify Song 1 still keeps User A's personal translation untouched!
        let song1Archived = await store.archivedTranslations(
            lyricsKey: "song1|artist|200",
            targetLanguage: "zh-Hans",
            fingerprint: fp1
        )
        XCTAssertEqual(song1Archived.count, 1)
        XCTAssertEqual(song1Archived.first?.translations[line], "【用户私人精翻】在雨里抱紧我")

        // Verify Song 2 upgrades cleanly from `apple:en` to shared poetic pack via TranslationArchive!
        let song2Track = Track(id: "s2", title: "Song 2", artist: "Artist", album: "", duration: 210)
        let archive = TranslationArchive(store: store)
        let song2Lookup = await archive.lookup(
            doc,
            for: song2Track,
            targetLanguage: "zh-Hans",
            preferring: [TranslationIdentity.sharedPackIdentity(style: "poetic")]
        )
        XCTAssertEqual(song2Lookup?.document.lines.first?.translation, "【共享词库】雨幕里将我拥紧")
    }
}
