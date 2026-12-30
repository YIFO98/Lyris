import Foundation
@testable import LyrisKit
import XCTest

final class ChineseLyricsTests: XCTestCase {
    func testTraditionalAndMixedChineseAreReadable() {
        let traditional = ["我想我不會愛你 這樣下去", "渺小的自尊都快要拋棄", "讓我歇斯底里"]
        XCTAssertTrue(TranslationTarget.isAlreadyReadable(lines: traditional, detected: "ja", target: "zh-Hans"))

        // A Mandarin song with an English hook.
        let mixed = ["Baby don't cry", "你的歎息 散落一地", "靠得太近一不小心", "Hold me tonight"]
        XCTAssertTrue(TranslationTarget.isAlreadyReadable(lines: mixed, detected: "en", target: "zh-Hans"))
        XCTAssertTrue(TranslationTarget.isAlreadyReadable(lines: traditional, detected: "zh-Hant", target: "zh-Hans"))
    }

    func testJapaneseKoreanAndEnglishStillTranslate() {
        let japanese = ["君の名前を呼んだ", "夜空に消えていく", "忘れないで"]
        XCTAssertFalse(TranslationTarget.isAlreadyReadable(lines: japanese, detected: "ja", target: "zh-Hans"))
        let korean = ["너를 사랑해", "오늘 밤에"]
        XCTAssertFalse(TranslationTarget.isAlreadyReadable(lines: korean, detected: "ko", target: "zh-Hans"))
        let english = ["Morning light is coming through", "Hold on", "We are almost home"]
        XCTAssertFalse(TranslationTarget.isAlreadyReadable(lines: english, detected: "en", target: "zh-Hans"))
        // Mostly English with one Chinese line.
        let mostlyEnglish = english + ["晨光"]
        XCTAssertFalse(TranslationTarget.isAlreadyReadable(lines: mostlyEnglish, detected: "en", target: "zh-Hans"))
        // Other targets are not affected by the Chinese check.
        XCTAssertFalse(TranslationTarget.isAlreadyReadable(lines: ["我想我不會愛你"], detected: "zh-Hant", target: "en"))
    }
}

final class ReadableFileNameTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private var translationFolder: URL { LyricsStore.defaultTranslationDirectory(in: directory) }

    private func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { !$0.hasPrefix(".") && $0 != "Explanations" }
            .sorted()
    }

    func testNamesAreReadableAndSafe() {
        let name = StoredFileName.make(
            title: "AC/DC: Back [Live]",
            artist: "Band\nName",
            tags: ["zh-Hans", "DeepSeek"],
            key: "k",
            extension: "json"
        )
        XCTAssertTrue(name.hasPrefix("AC／DC： Back (Live) - Band Name [zh-Hans·DeepSeek·"), name)
        XCTAssertEqual(StoredFileName.shortHash(ofName: name), StoredFileName.shortHash(of: "k"))
        XCTAssertEqual(StoredFileName.shortHash(ofName: LyricsStore.fileName(for: "k") + ".json"), StoredFileName.shortHash(of: "k"))
        XCTAssertTrue(StoredFileName.isLegacy(LyricsStore.fileName(for: "k") + ".json"))
        XCTAssertFalse(StoredFileName.isLegacy(name))
        XCTAssertNil(StoredFileName.shortHash(ofName: "notes.txt"))
        // Without a title the name falls back to the hash.
        XCTAssertEqual(StoredFileName.make(title: nil, artist: nil, tags: [], key: "k", extension: "lrc"), LyricsStore.fileName(for: "k") + ".lrc")
    }

    func testTranslationsUseReadableNames() async throws {
        let store = LyricsStore(rootDirectory: directory)
        await store.storeTranslations(
            ["Hello": "你好"],
            lyricsKey: "morninglight|lyris|200",
            identity: "openai:https://api.deepseek.com|deepseek-flash~poetic",
            targetLanguage: "zh-Hans",
            fingerprint: "f",
            title: "Morning Light",
            artist: "Lyris"
        )
        let files = names(in: translationFolder)
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(files[0].hasPrefix("Morning Light - Lyris [zh-Hans·DeepSeek·诗意押韵·"), files[0])

        let key = "morninglight|lyris|200|openai:https://api.deepseek.com|deepseek-flash~poetic|zh-Hans"
        let read = await LyricsStore(rootDirectory: directory).translations(for: key, fingerprint: "f")
        XCTAssertEqual(read, ["Hello": "你好"])

        // Storing again replaces the file instead of adding a second one.
        await store.storeTranslations(
            ["Hello": "哈喽"],
            lyricsKey: "morninglight|lyris|200",
            identity: "openai:https://api.deepseek.com|deepseek-flash~poetic",
            targetLanguage: "zh-Hans",
            fingerprint: "f",
            title: "Morning Light",
            artist: "Lyris"
        )
        XCTAssertEqual(names(in: translationFolder).count, 1)
        let again = await store.translations(for: key, fingerprint: "f")
        XCTAssertEqual(again, ["Hello": "哈喽"])
    }

    func testOldHashNamedFilesAreReadThenRenamed() async throws {
        let lines = ["Hello"]
        let fingerprint = TranslationPlanner.fingerprint(of: lines)
        let key = "我想我不会爱你|田馥甄|243|anthropic:claude-haiku-5-5|zh-Hans"
        let json = """
        {"key":"\(key)","fingerprint":"\(fingerprint)","storedAt":"2026-12-06T10:00:00Z","translations":{"Hello":"你好"},"lyricsKey":"我想我不会爱你|田馥甄|243","identity":"anthropic:claude-haiku-5-5","targetLanguage":"zh-Hans"}
        """
        try FileManager.default.createDirectory(at: translationFolder, withIntermediateDirectories: true)
        let legacy = LyricsStore.fileName(for: key) + ".json"
        try Data(json.utf8).write(to: translationFolder.appendingPathComponent(legacy))

        // Found by key under the old name.
        let store = LyricsStore(rootDirectory: directory)
        let direct = await store.translations(for: key, fingerprint: fingerprint)
        XCTAssertEqual(direct, ["Hello": "你好"])

        // Reading the archive renames it from the song key, keeping it.
        let archived = await store.archivedTranslations(lyricsKey: "我想我不会爱你|田馥甄|243", targetLanguage: "zh-Hans", fingerprint: fingerprint)
        XCTAssertEqual(archived.count, 1)
        var files = names(in: translationFolder)
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(files[0].hasPrefix("我想我不会爱你 - 田馥甄 [zh-Hans·Claude·"), files[0])
        let afterRename = await store.translations(for: key, fingerprint: fingerprint)
        XCTAssertEqual(afterRename, ["Hello": "你好"])

        // Playing the song again gives it the real spelling.
        _ = await store.archivedTranslations(
            lyricsKey: "我想我不会爱你|田馥甄|243",
            targetLanguage: "zh-Hans",
            fingerprint: fingerprint,
            title: "我想我不會愛你",
            artist: "田馥甄"
        )
        files = names(in: translationFolder)
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(files[0].hasPrefix("我想我不會愛你 - 田馥甄 [zh-Hans·Claude·"), files[0])
        let fresh = await LyricsStore(rootDirectory: directory).translations(for: key, fingerprint: fingerprint)
        XCTAssertEqual(fresh, ["Hello": "你好"])
    }

    func testManualLyricsAndCacheUseReadableNames() async throws {
        let store = LyricsStore(rootDirectory: directory)
        try await store.saveManualLyrics("[00:01.00]Mine", for: "song|artist|200", title: "Song", artist: "Artist")
        let manualFolder = directory.appendingPathComponent("Manual")
        XCTAssertTrue(names(in: manualFolder).first?.hasPrefix("Song - Artist [") == true)
        let manual = await LyricsStore(rootDirectory: directory).manualDocument(for: "song|artist|200")
        XCTAssertEqual(manual?.lines.first?.text, "Mine")

        // An import from an older build is still found and replaced.
        try Data("[00:01.00]Old".utf8).write(to: manualFolder.appendingPathComponent(LyricsStore.fileName(for: "other|artist|100") + ".lrc"))
        let fresh = LyricsStore(rootDirectory: directory)
        let old = await fresh.manualDocument(for: "other|artist|100")
        XCTAssertEqual(old?.lines.first?.text, "Old")
        try await fresh.saveManualLyrics("[00:01.00]New", for: "other|artist|100", title: "Other", artist: "Artist")
        XCTAssertEqual(names(in: manualFolder).count, 2)
        let replaced = await fresh.manualDocument(for: "other|artist|100")
        XCTAssertEqual(replaced?.lines.first?.text, "New")
        let other = Track(id: "fixture", title: "Other", artist: "Artist", album: "", duration: 100)
        let direct = await fresh.manualDocument(for: other)
        let removed = await fresh.removeManualLyrics(for: other, displaying: try XCTUnwrap(direct))
        XCTAssertTrue(removed)
        XCTAssertEqual(names(in: manualFolder).count, 1)

        await store.storeProviderResult(.notFound, for: "song|artist|200", title: "Song", artist: "Artist")
        XCTAssertTrue(names(in: directory.appendingPathComponent("Cache")).first?.hasPrefix("Song - Artist [") == true)
        let cached = await LyricsStore(rootDirectory: directory).cachedEntry(for: "song|artist|200")
        XCTAssertNotNil(cached)
    }
}

final class LineSweepTests: XCTestCase {
    func testCountsSyllables() {
        XCTAssertEqual(LineSweep.syllables(in: "你好世界"), 4)
        XCTAssertEqual(LineSweep.syllables(in: "君の名は"), 4)
        XCTAssertEqual(LineSweep.syllables(in: "きょう"), 2)
        XCTAssertEqual(LineSweep.syllables(in: "사랑해"), 3)
        XCTAssertEqual(LineSweep.syllables(in: "I love you"), 3)
        XCTAssertEqual(LineSweep.syllables(in: "Yesterday, all my troubles"), 7)
        XCTAssertEqual(LineSweep.syllables(in: "我 love 你"), 3)
        XCTAssertEqual(LineSweep.syllables(in: "♪"), 0)
    }

    func testFollowsTheVoiceNotTheGap() {
        // Four syllables take about 2.6 s, whether the next line comes in
        // 3 s or after a 20 s solo.
        XCTAssertEqual(LineSweep.duration(for: "你好世界", interval: 3), 2.6, accuracy: 0.001)
        XCTAssertEqual(LineSweep.duration(for: "你好世界", interval: 20), 2.6, accuracy: 0.001)
        XCTAssertEqual(LineSweep.progress(for: "你好世界", elapsed: 1.3, interval: 20), 0.5, accuracy: 0.001)
        XCTAssertEqual(LineSweep.progress(for: "你好世界", elapsed: 5, interval: 20), 1)
    }

    func testFinishesBeforeAFastNextLine() {
        let duration = LineSweep.duration(for: "a very long line that is sung really fast", interval: 2)
        XCTAssertEqual(duration, 1.8, accuracy: 0.001)
        XCTAssertEqual(LineSweep.progress(for: "x", elapsed: 0, interval: 0), 1)
        XCTAssertEqual(LineSweep.progress(for: "你", elapsed: -1, interval: 3), 0)
    }

    func testDocumentProgress() {
        let document = LyricsDocument(
            kind: .synced,
            lines: [
                LyricLine(id: 0, time: 10, text: "你好世界"),
                LyricLine(id: 1, time: 30, text: "再见"),
            ],
            source: "test"
        )
        XCTAssertEqual(document.sweepProgress(at: 5, trackDuration: 60), 0)
        XCTAssertEqual(document.sweepProgress(at: 11.3, trackDuration: 60), 0.5, accuracy: 0.001)
        XCTAssertEqual(document.sweepProgress(at: 25, trackDuration: 60), 1)
        // Last line runs until the end of the song.
        XCTAssertEqual(document.sweepProgress(at: 30.75, trackDuration: 60), 0.5, accuracy: 0.001)
    }
}

final class CurrencyTests: XCTestCase {
    func testFormatsEachCurrency() {
        XCTAssertEqual(Currency.usd.format(0), "$0")
        XCTAssertEqual(Currency.usd.format(0.0123), "$0.012")
        XCTAssertEqual(Currency.usd.format(0.00123), "$0.0012")
        XCTAssertEqual(Currency.cny.format(12.5), "¥12.50")
        XCTAssertEqual(Currency.eur.format(0.5), "€0.500")
        XCTAssertEqual(Currency.jpy.format(160.9), "JP¥161")
        XCTAssertEqual(Currency.jpy.format(0.16), "JP¥0.16")
    }

    func testConvertsFromDollars() {
        let rates = ExchangeRates.defaults
        XCTAssertEqual(rates.fromDollars(1, to: .cny), 6.6686, accuracy: 0.0001)
        XCTAssertEqual(rates.fromDollars(1, to: .eur), 0.9243, accuracy: 0.0001)
        XCTAssertEqual(rates.toDollars(6.6686, from: .cny), 1, accuracy: 0.0001)
        XCTAssertEqual(rates.format(dollars: 2, in: .jpy), "JP¥322")
        // A broken rate falls back to the default instead of dividing by 0.
        var broken = rates
        broken.perDollar["cny"] = 0
        XCTAssertEqual(broken.rate(for: .cny), 6.6686, accuracy: 0.0001)
    }

    func testPricesInYuanAreRecordedInDollars() {
        var ledger = UsageLedger()
        let price = ModelPrice(inputPerMillion: 2, outputPerMillion: 8, currency: .cny)
        ledger.record(
            service: "DeepSeek",
            model: "deepseek-flash",
            usage: TokenUsage(inputTokens: 1_000_000, outputTokens: 0),
            price: price,
            rates: ExchangeRates(perDollar: [.cny: 8], checkedOn: "test")
        )
        XCTAssertEqual(ledger.totalCost, 0.25, accuracy: 0.0001)
    }

    func testOldPricesAreDollars() throws {
        let data = Data(#"{"inputPerMillion":1,"outputPerMillion":2}"#.utf8)
        let price = try JSONDecoder().decode(ModelPrice.self, from: data)
        XCTAssertEqual(price.currency, .usd)
        let roundTrip = try JSONDecoder().decode(ModelPrice.self, from: JSONEncoder().encode(ModelPrice(inputPerMillion: 1, outputPerMillion: 2, currency: .eur)))
        XCTAssertEqual(roundTrip.currency, .eur)
    }

    func testPreferredCurrencyFollowsRegion() {
        XCTAssertEqual(Currency.preferred(for: Locale(identifier: "zh_CN")), .cny)
        XCTAssertEqual(Currency.preferred(for: Locale(identifier: "ja_JP")), .jpy)
        XCTAssertEqual(Currency.preferred(for: Locale(identifier: "de_DE")), .eur)
        XCTAssertEqual(Currency.preferred(for: Locale(identifier: "zh_Hans_US")), .usd)
    }
}
