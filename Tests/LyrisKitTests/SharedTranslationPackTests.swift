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
            "https://lyris.example.com/translations-pack-v2.json",
            "https://raw.githubusercontent.com/YIFO98/Lyris-Translations/main/translations-pack-v2.json",
            "https://ghfast.top/https://raw.githubusercontent.com/YIFO98/Lyris-Translations/main/translations-pack-v2.json",
            "https://gh-proxy.com/https://raw.githubusercontent.com/YIFO98/Lyris-Translations/main/translations-pack-v2.json",
        ])

        let withoutMirror = SharedTranslationSourceResolver.packURLs(configuredBaseURL: "   ")
        XCTAssertEqual(withoutMirror.count, 3)
        XCTAssertEqual(
            withoutMirror.first?.absoluteString,
            "https://raw.githubusercontent.com/YIFO98/Lyris-Translations/main/translations-pack-v2.json"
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
            "http://127.0.0.1:8765/translations-pack-v2.json"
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
            ["First snow": "初雪", "Alpha Centauri": "Alpha Centauri"],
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
        XCTAssertEqual(exported.formatVersion, 2)
        XCTAssertEqual(exported.generatedOn, "2026-12-12")
        XCTAssertEqual(exported.count, 2)
        XCTAssertEqual(exported.entries.map(\.artist), ["Alpha", "Zeta"])
        XCTAssertEqual(exported.entries.last?.translations[SharedLineKey.key(for: "Golden hour")], "落日熔金之时")
        XCTAssertNil(exported.entries.last?.translations["Golden hour"])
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
        // No lyric text: lines are replaced by their hashes.
        XCTAssertFalse(jsonText.contains("\"Golden hour\""))
        XCTAssertFalse(jsonText.contains("\"First snow\""))
        XCTAssertTrue(jsonText.contains("\"h1:d826d27be54d90af\""))
        // A line left as it was is not exported at all.
        XCTAssertFalse(jsonText.contains("Alpha Centauri"))
        XCTAssertEqual(exported.entries.first?.translations.count, 1)

        // Round-trip decode into a clean store works out of the box.
        let cleanDir = directory.appendingPathComponent("CleanReceiver", isDirectory: true)
        let receiverStore = LyricsStore(rootDirectory: cleanDir)
        let decoded = try JSONDecoder().decode(SharedTranslationPack.self, from: jsonData)
        let imported = await receiverStore.importSharedPack(decoded)
        XCTAssertEqual(imported.imported, 2)
        XCTAssertEqual(imported.skippedExisting, 0)

        // The receiver has only hashes, yet its lyrics get translated.
        let hit = await TranslationArchive(store: receiverStore).lookup(
            makeDocument(dupLines),
            for: Track(id: "spotify:track:golden", title: "Golden Hour", artist: "Zeta", album: "", duration: 182),
            targetLanguage: "zh-Hans"
        )
        XCTAssertEqual(hit?.document.lines.first?.translation, "落日熔金之时")
        XCTAssertEqual(hit?.identity, "community:shared~poetic")
    }

    // MARK: - Hashed Line Keys (format 2)

    func testSharedLineKeyIsShortStableAndMatchesTheSyncScript() {
        // Same values as `sha256(line.encode("utf-8")).hexdigest()[:16]` in
        // scripts/sync-translations-pack.sh.
        XCTAssertEqual(SharedLineKey.key(for: "Golden hour"), "h1:d826d27be54d90af")
        XCTAssertEqual(SharedLineKey.key(for: "First snow"), "h1:ab6d20c5b42bc75e")
        XCTAssertEqual(SharedLineKey.key(for: "夜に駆ける"), "h1:6fe76f84da5e87b6")
        XCTAssertEqual(SharedLineKey.key(for: "h1:d826d27be54d90af"), "h1:d826d27be54d90af")
        XCTAssertTrue(SharedLineKey.isHashed("h1:d826d27be54d90af"))
        XCTAssertFalse(SharedLineKey.isHashed("h1:D826D27BE54D90AF"))
        XCTAssertFalse(SharedLineKey.isHashed("Golden hour"))

        let mixed = SharedLineKey.hashed(["Golden hour": "plain wins", "h1:d826d27be54d90af": "hashed", "First snow": "初雪"])
        XCTAssertEqual(mixed, ["h1:d826d27be54d90af": "plain wins", "h1:ab6d20c5b42bc75e": "初雪"])
    }

    func testPlannerAppliesHashedKeysAndCountsCoveredLines() {
        let lines = ["Golden hour", "First snow", "Golden hour", "  "]
        let translations = SharedLineKey.hashed(["Golden hour": "落日熔金", "First snow": "初雪"])
        let applied = TranslationPlanner.apply(translations, to: makeDocument(lines))
        XCTAssertEqual(applied.lines.map(\.translation), ["落日熔金", "初雪", "落日熔金", nil])

        let unique = TranslationPlanner.uniqueLines(in: makeDocument(lines))
        XCTAssertEqual(TranslationPlanner.coveredLineCount(of: unique, in: translations), 2)
        XCTAssertEqual(TranslationPlanner.coveredLineCount(of: unique, in: ["h1:0000000000000000": "无关"]), 0)
    }

    func testSharedEntryThatFitsNoLineDoesNotHideTheSong() async {
        let store = LyricsStore(rootDirectory: directory)
        let lines = ["Golden hour"]
        let fingerprint = TranslationPlanner.fingerprint(of: lines)
        // What Lyris 2.1.0 would make of a format-2 pack it cannot read:
        // the entry is stored, but none of its keys is a line of the song.
        await store.storeTranslations(
            ["h1:0000000000000000": "对不上"],
            lyricsKey: "golden hour|zeta|182",
            identity: TranslationIdentity.sharedPack,
            targetLanguage: "zh-Hans",
            fingerprint: fingerprint
        )
        let track = Track(id: "spotify:track:golden", title: "Golden Hour", artist: "Zeta", album: "", duration: 182)
        let miss = await TranslationArchive(store: store).lookup(makeDocument(lines), for: track, targetLanguage: "zh-Hans")
        XCTAssertNil(miss)

        await store.storeTranslations(
            ["Golden hour": "系统直译"],
            lyricsKey: "golden hour|zeta|182",
            identity: "apple:en",
            targetLanguage: "zh-Hans",
            fingerprint: fingerprint
        )
        let system = await TranslationArchive(store: store).lookup(makeDocument(lines), for: track, targetLanguage: "zh-Hans")
        XCTAssertEqual(system?.identity, "apple:en")
    }

    func testNewerFormatIsNotImported() async throws {
        let rawJSON = """
        {"formatVersion": 3, "entries": [{"lyricsKey": "a|b|1", "targetLanguage": "zh-Hans",
          "fingerprint": "fp", "translations": {"h1:d826d27be54d90af": "x"}}]}
        """
        let pack = try JSONDecoder().decode(SharedTranslationPack.self, from: Data(rawJSON.utf8))
        XCTAssertFalse(pack.isReadable)
        let result = await LyricsStore(rootDirectory: directory).importSharedPack(pack)
        XCTAssertEqual(result.imported, 0)

        XCTAssertTrue(SharedTranslationPack(formatVersion: 1, entries: []).isReadable)
        XCTAssertTrue(SharedTranslationPack(entries: []).isReadable)
    }

    func testCompactJSONIsSmallerAndPreservesAllHashedEntries() throws {
        let entry = SharedTranslationPack.Entry(
            lyricsKey: "golden hour|zeta|182",
            targetLanguage: "zh-Hans",
            fingerprint: "abc1234567890",
            title: "Golden Hour",
            artist: "Zeta",
            style: "natural",
            translations: SharedLineKey.hashed(["Golden hour": "落日熔金", "First snow": "初雪"])
        )
        let pack = SharedTranslationPack(generatedOn: "2026-12-19", count: 1, entries: [entry])
        let pretty = try pack.encodedPrettyJSON()
        let compact = try pack.encodedCompactJSON()
        XCTAssertLessThan(compact.count, pretty.count)
        let decoded = try JSONDecoder().decode(SharedTranslationPack.self, from: compact)
        XCTAssertEqual(decoded.entries, pack.entries)
        XCTAssertNoThrow(try decoded.validateForContribution())
    }

    func testUnexpectedHTTPDiagnosticExtractsRayTitleAndRedactsTokens() {
        let cfHTML = Data("<html><head><title>lyris.duyifo.com | 502: Bad gateway</title></head><body>Error 1102</body></html>".utf8)
        let msg = SharedPackTransportDiagnostic.describeUnexpectedHTTP(
            statusCode: 502,
            cfRay: "8f1234567890abcd-SJC",
            body: cfHTML
        )
        XCTAssertEqual(msg, "HTTP 502（ray: 8f1234567890abcd-SJC · lyris.duyifo.com | 502: Bad gateway）")

        let leaked = Data("upstream rejected github_pat_11ABCDEF1234567890".utf8)
        let safe = SharedPackTransportDiagnostic.describeUnexpectedHTTP(
            statusCode: 502,
            cfRay: nil,
            body: leaked
        )
        XCTAssertFalse(safe.contains("github_pat_"))
        XCTAssertTrue(safe.contains("[redacted]"))

        XCTAssertEqual(
            SharedPackTransportDiagnostic.describeUnexpectedHTTP(statusCode: 502, cfRay: nil, body: Data()),
            "HTTP 502"
        )
    }
}
