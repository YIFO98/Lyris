import XCTest
@testable import LyrisKit

final class SharedTranslationPackTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        L10n.language = .chinese
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeDocument(_ lines: [String]) -> LyricsDocument {
        LyricsDocument(
            kind: .synced,
            lines: lines.enumerated().map { index, line in
                LyricLine(id: index, time: Double(index) * 4, text: line)
            },
            source: "LRCLIB"
        )
    }

    // MARK: - Source Resolver & JSON Tolerance

    func testSourceResolverOrdersChinaDirectGitHubAndMirrors() {
        let withMirror = SharedTranslationSourceResolver.packURLs(
            configuredBaseURL: "https://lyris.example.com/"
        )
        XCTAssertEqual(withMirror.map(\.absoluteString), [
            "https://lyris.example.com/translations-pack.json",
            "https://raw.githubusercontent.com/YIFO98/Lyris-Translations/main/translations-pack.json",
            "https://ghfast.top/https://raw.githubusercontent.com/YIFO98/Lyris-Translations/main/translations-pack.json",
            "https://gh-proxy.com/https://raw.githubusercontent.com/YIFO98/Lyris-Translations/main/translations-pack.json",
        ])

        let withoutMirror = SharedTranslationSourceResolver.packURLs(configuredBaseURL: "   ")
        XCTAssertEqual(withoutMirror.count, 3)
        XCTAssertEqual(
            withoutMirror.first?.absoluteString,
            "https://raw.githubusercontent.com/YIFO98/Lyris-Translations/main/translations-pack.json"
        )

        // Insecure non-loopback HTTP base URL is ignored; loopback HTTP is allowed for local QA.
        let insecureIgnored = SharedTranslationSourceResolver.packURLs(
            configuredBaseURL: "http://untrusted.example.com"
        )
        XCTAssertEqual(insecureIgnored.count, 3)

        let loopbackAllowed = SharedTranslationSourceResolver.packURLs(
            configuredBaseURL: "http://127.0.0.1:8765/translations-pack.json"
        )
        XCTAssertEqual(
            loopbackAllowed.first?.absoluteString,
            "http://127.0.0.1:8765/translations-pack.json"
        )
    }

    func testDecodingToleratesExtraFieldsAndIdentityLocalizesCleanly() throws {
        let rawJSON = """
        {
          "formatVersion": 1,
          "generatedOn": "2026-12-12",
          "count": 1,
          "extraRootField": "ignored-safely",
          "entries": [
            {
              "lyricsKey": "morning light|lyris|200",
              "targetLanguage": "zh-Hans",
              "fingerprint": "fp-morning-light",
              "title": "Morning Light",
              "artist": "Lyris",
              "style": "natural",
              "contributorHandle": "ignored",
              "extraFlag": true,
              "translations": {
                "Morning light is coming through": "晨光正照进来"
              }
            }
          ]
        }
        """
        let pack = try JSONDecoder().decode(SharedTranslationPack.self, from: Data(rawJSON.utf8))
        XCTAssertEqual(pack.formatVersion, 1)
        XCTAssertEqual(pack.generatedOn, "2026-12-12")
        XCTAssertEqual(pack.count, 1)
        XCTAssertEqual(pack.entries.count, 1)
        XCTAssertEqual(pack.entries.first?.title, "Morning Light")
        XCTAssertEqual(pack.entries.first?.translations["Morning light is coming through"], "晨光正照进来")

        L10n.language = .chinese
        XCTAssertEqual(TranslationIdentity.displayName(of: TranslationIdentity.sharedPack), "共享词库")
        XCTAssertEqual(TranslationIdentity.displayName(of: "community:shared~poetic"), "共享词库 · 诗意押韵")

        L10n.language = .english
        XCTAssertEqual(TranslationIdentity.displayName(of: TranslationIdentity.sharedPack), "Shared Pack")
        XCTAssertEqual(TranslationIdentity.displayName(of: "community:shared~poetic"), "Shared Pack · Poetic, rhymed")
    }

    // MARK: - Non-Destructive Import & Zero-Cost Playback Lookup

    func testImportNeverOverwritesPersonalPaidTranslationsAndUpgradesSystemTranslations() async throws {
        let store = LyricsStore(rootDirectory: directory)

        let paidLines = ["City lights fade out", "Hold my hand"]
        let paidFingerprint = TranslationPlanner.fingerprint(of: paidLines)
        await store.storeTranslations(
            [
                "City lights fade out": "我的精翻：城市灯火渐熄",
                "Hold my hand": "我的精翻：握紧我的手",
            ],
            lyricsKey: "city lights|aurora|198",
            identity: "openai:https://api.deepseek.com|deepseek-flash",
            targetLanguage: "zh-Hans",
            fingerprint: paidFingerprint,
            title: "City Lights",
            artist: "Aurora",
            source: "spotify"
        )

        let systemLines = ["Shadows on the wall"]
        let systemFingerprint = TranslationPlanner.fingerprint(of: systemLines)
        await store.storeTranslations(
            ["Shadows on the wall": "墙上的影子（系统直译）"],
            lyricsKey: "shadows|echo|210",
            identity: "apple:en",
            targetLanguage: "zh-Hans",
            fingerprint: systemFingerprint,
            title: "Shadows",
            artist: "Echo",
            source: "appleMusic"
        )

        let freshLines = ["Every line arrives right on time", "Hold on"]
        let freshFingerprint = TranslationPlanner.fingerprint(of: freshLines)

        let pack = SharedTranslationPack(
            generatedOn: "2026-12-12",
            count: 3,
            entries: [
                SharedTranslationPack.Entry(
                    lyricsKey: "city lights|aurora|200",
                    targetLanguage: "zh-Hans",
                    fingerprint: paidFingerprint,
                    title: "City Lights",
                    artist: "Aurora",
                    style: "natural",
                    translations: [
                        "City lights fade out": "共享词库版：灯火淡去",
                        "Hold my hand": "共享词库版：牵着我",
                    ]
                ),
                SharedTranslationPack.Entry(
                    lyricsKey: "shadows|echo|210",
                    targetLanguage: "zh-Hans",
                    fingerprint: systemFingerprint,
                    title: "Shadows",
                    artist: "Echo",
                    style: "natural",
                    translations: ["Shadows on the wall": "墙垣上的暗影（共享精翻）"]
                ),
                SharedTranslationPack.Entry(
                    lyricsKey: "morning light|lyris|200",
                    targetLanguage: "zh-Hans",
                    fingerprint: freshFingerprint,
                    title: "Morning Light",
                    artist: "Lyris",
                    style: "natural",
                    translations: [
                        "Every line arrives right on time": "每一句都准时出现",
                        "Hold on": "坚持住",
                    ]
                ),
            ]
        )

        let firstSync = await store.importSharedPack(pack)
        XCTAssertEqual(firstSync.imported, 2, "System-only and brand-new songs import; paid API song is skipped")
        XCTAssertEqual(firstSync.skippedExisting, 1)

        // Repeat sync is idempotent: 0 newly imported, 3 skipped.
        let secondSync = await store.importSharedPack(pack)
        XCTAssertEqual(secondSync.imported, 0)
        XCTAssertEqual(secondSync.skippedExisting, 3)

        // 1) Personal paid translation remains untouched and wins on lookup.
        let archive = TranslationArchive(store: store)
        let paidTrack = Track(id: "spotify:track:1", title: "City Lights", artist: "Aurora", album: "A", duration: 198)
        let rawPaidHit = await archive.lookup(
            makeDocument(paidLines),
            for: paidTrack,
            targetLanguage: "zh-Hans"
        )
        let paidHit = try XCTUnwrap(rawPaidHit)
        XCTAssertEqual(paidHit.identity, "openai:https://api.deepseek.com|deepseek-flash")
        XCTAssertEqual(paidHit.document.lines.first?.translation, "我的精翻：城市灯火渐熄")

        // 2) Song that previously only had `apple:en` now hits `community:shared` at 0 API cost,
        //    even when the user has configured an API engine like Claude!
        let systemTrack = Track(id: "apple:track:2", title: "Shadows", artist: "Echo", album: "B", duration: 210)
        let rawUpgradedHit = await archive.lookup(
            makeDocument(systemLines),
            for: systemTrack,
            targetLanguage: "zh-Hans",
            preferring: ["anthropic:claude-haiku-5-5"]
        )
        let upgradedHit = try XCTUnwrap(rawUpgradedHit)
        XCTAssertEqual(upgradedHit.identity, TranslationIdentity.sharedPack)
        XCTAssertTrue(upgradedHit.fromArchive)
        XCTAssertFalse(TranslationIdentity.isSystem(upgradedHit.identity))
        XCTAssertEqual(upgradedHit.document.lines.first?.translation, "墙垣上的暗影（共享精翻）")

        // 3) Cross-player playback hit at 0 cost (Apple Music track with 3s duration difference
        //    and "(Remastered)" title suffix matches shared pack entry by fingerprint!).
        let appleMusicTrack = Track(
            id: "appleMusic:999",
            title: "Morning Light (Remastered 2026)",
            artist: "Lyris",
            album: "Sample",
            duration: 203
        )
        let freshStoreArchive = TranslationArchive(store: LyricsStore(rootDirectory: directory))
        let rawSharedHit = await freshStoreArchive.lookup(
            makeDocument(freshLines),
            for: appleMusicTrack,
            targetLanguage: "zh-Hans",
            preferring: ["openai:https://api.deepseek.com|deepseek-flash"]
        )
        let sharedHit = try XCTUnwrap(rawSharedHit)
        XCTAssertEqual(sharedHit.identity, TranslationIdentity.sharedPack)
        XCTAssertTrue(sharedHit.fromArchive)
        XCTAssertNil(sharedHit.usage)
        XCTAssertEqual(sharedHit.document.lines.map(\.translation), ["每一句都准时出现", "坚持住"])
    }

    // MARK: - Sanitized Contributor Export

    func testExportSanitizedPackStripsTimestampsSourcesAndSystemTranslations() async throws {
        let store = LyricsStore(rootDirectory: directory, groupByArtist: true)

        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_750_000_000)

        let dupLines = ["Golden hour"]
        let dupFingerprint = TranslationPlanner.fingerprint(of: dupLines)

        // Older translation for the same lyric fingerprint
        await store.storeTranslations(
            ["Golden hour": "旧版金色时刻"],
            lyricsKey: "golden hour|zeta|180",
            identity: "openai:https://my-private-gateway.internal.example/v1|custom-llm",
            targetLanguage: "zh-Hans",
            fingerprint: dupFingerprint,
            title: "Golden Hour",
            artist: "Zeta",
            source: "spotify",
            now: olderDate
        )
        // Newer poetic translation for the exact same lyric fingerprint (different duration)
        await store.storeTranslations(
            ["Golden hour": "落日熔金之时"],
            lyricsKey: "golden hour|zeta|182",
            identity: "anthropic:claude-opus-5-5~poetic",
            targetLanguage: "zh-Hans",
            fingerprint: dupFingerprint,
            title: "Golden Hour",
            artist: "Zeta",
            source: "appleMusic",
            now: newerDate
        )

        // Second artist ("Alpha") to verify deterministic artist/title sorting
        let alphaLines = ["First snow"]
        await store.storeTranslations(
            ["First snow": "初雪"],
            lyricsKey: "first snow|alpha|195",
            identity: "openai:https://api.deepseek.com|deepseek-flash",
            targetLanguage: "zh-Hans",
            fingerprint: TranslationPlanner.fingerprint(of: alphaLines),
            title: "First Snow",
            artist: "Alpha",
            source: "spotify",
            now: olderDate
        )

        // System translation (`apple:en`) MUST NOT be exported
        let sysLines = ["System only"]
        await store.storeTranslations(
            ["System only": "系统直译不导出"],
            lyricsKey: "system only|beta|150",
            identity: "apple:en",
            targetLanguage: "zh-Hans",
            fingerprint: TranslationPlanner.fingerprint(of: sysLines),
            title: "System Only",
            artist: "Beta",
            source: "spotify",
            now: newerDate
        )

        let exported = await store.exportSanitizedPack(generatedOn: "2026-12-12")
        XCTAssertEqual(exported.formatVersion, 1)
        XCTAssertEqual(exported.generatedOn, "2026-12-12")
        XCTAssertEqual(exported.count, 2)
        XCTAssertEqual(exported.entries.map(\.artist), ["Alpha", "Zeta"])
        XCTAssertEqual(exported.entries.last?.translations["Golden hour"], "落日熔金之时")
        XCTAssertEqual(exported.entries.last?.style, "poetic")

        let jsonData = try exported.encodedPrettyJSON()
        let jsonText = try XCTUnwrap(String(data: jsonData, encoding: .utf8))

        // Verify zero timestamps, zero player sources, and zero private gateway hostnames!
        XCTAssertFalse(jsonText.contains("storedAt"))
        XCTAssertFalse(jsonText.contains("\"source\""))
        XCTAssertFalse(jsonText.contains("spotify"))
        XCTAssertFalse(jsonText.contains("appleMusic"))
        XCTAssertFalse(jsonText.contains("my-private-gateway"))
        XCTAssertFalse(jsonText.contains("系统直译不导出"))

        // Round-trip decode into a clean store works out of the box.
        let cleanDir = directory.appendingPathComponent("CleanReceiver", isDirectory: true)
        let receiverStore = LyricsStore(rootDirectory: cleanDir)
        let decoded = try JSONDecoder().decode(SharedTranslationPack.self, from: jsonData)
        let imported = await receiverStore.importSharedPack(decoded)
        XCTAssertEqual(imported.imported, 2)
        XCTAssertEqual(imported.skippedExisting, 0)
    }
}
