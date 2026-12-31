import XCTest
@testable import LyrisKit

private final class RecordingHTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private let response: HTTPResponse
    private var _requests: [HTTPRequest] = []

    init(status: Int = 200, json: String) {
        response = HTTPResponse(status: status, data: Data(json.utf8))
    }

    var requests: [HTTPRequest] { lock.withLock { _requests } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { _requests.append(request) }
        return response
    }
}

private final class CountingTranslator: LyricsTranslator, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [TranslationRequest] = []
    var calls: [TranslationRequest] { lock.withLock { _calls } }
    var cacheIdentity: String { "test" }

    func translate(_ request: TranslationRequest) async throws -> [String] {
        lock.withLock { _calls.append(request) }
        return request.lines.map { "译：" + $0 }
    }
}

private let track = Track(id: "spotify:track:9", title: "Song", artist: "Artist", album: "Album", duration: 200)

private func document(_ texts: [String]) -> LyricsDocument {
    LyricsDocument(
        kind: .synced,
        lines: texts.enumerated().map { LyricLine(id: $0.offset, time: Double($0.offset) * 4, text: $0.element) },
        source: "LRCLIB"
    )
}

final class TranslationPlannerTests: XCTestCase {
    func testUniqueLinesSkipInterludesAndRepeats() {
        let doc = document(["Hello", "", "World", "Hello ", "World"])
        XCTAssertEqual(TranslationPlanner.uniqueLines(in: doc), ["Hello", "World"])
    }

    func testApplyKeepsTimestampsAndFillsRepeats() {
        let doc = document(["Hello", "", "World", "Hello"])
        let result = TranslationPlanner.apply(["Hello": "你好", "World": "World"], to: doc)
        XCTAssertEqual(result.lines.map(\.time), doc.lines.map(\.time))
        XCTAssertEqual(result.lines.map(\.translation), ["你好", nil, nil, "你好"])
    }

    func testAlreadyTranslatedOrInstrumentalIsSkipped() {
        var bilingual = document(["Hello"])
        bilingual.lines[0].translation = "你好"
        XCTAssertFalse(TranslationPlanner.needsTranslation(bilingual))
        XCTAssertFalse(TranslationPlanner.needsTranslation(LyricsDocument(kind: .instrumental, lines: [], source: "LRCLIB")))
        XCTAssertTrue(TranslationPlanner.needsTranslation(document(["Hello"])))
    }

    func testParseAnswerAcceptsCodeFence() throws {
        XCTAssertEqual(try TranslationPrompt.parseAnswer("```json\n{\"translations\":[\"a\",\"b\"]}\n```"), ["a", "b"])
        XCTAssertThrowsError(try TranslationPrompt.parseAnswer("not json"))
    }
}

final class TranslationServiceTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testTranslatesOnceThenUsesCache() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let translator = CountingTranslator()
        let service = TranslationService(translator: translator, store: store)
        let doc = document(["Hello", "World", "Hello"])

        let first = try await service.translate(doc, for: track, targetLanguage: "zh-Hans")
        let second = try await service.translate(doc, for: track, targetLanguage: "zh-Hans")

        XCTAssertEqual(first.lines.map(\.translation), ["译：Hello", "译：World", "译：Hello"])
        XCTAssertEqual(second, first)
        XCTAssertEqual(translator.calls.count, 1)
        XCTAssertEqual(translator.calls.first?.lines, ["Hello", "World"])
    }

    func testChangedLyricsAreTranslatedAgain() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let translator = CountingTranslator()
        let service = TranslationService(translator: translator, store: store)
        _ = try await service.translate(document(["Hello"]), for: track, targetLanguage: "zh-Hans")
        _ = try await service.translate(document(["Hello", "Again"]), for: track, targetLanguage: "zh-Hans")
        XCTAssertEqual(translator.calls.count, 2)
    }

    func testClearingLyricsCacheKeepsTranslations() async throws {
        let store = LyricsStore(rootDirectory: directory)
        await store.storeTranslations(["a": "甲"], lyricsKey: "s|a|1", identity: "x", targetLanguage: "zh-Hans", fingerprint: "f")
        await store.clearCache()
        let kept = await store.translations(for: "s|a|1|x|zh-Hans", fingerprint: "f")
        XCTAssertEqual(kept, ["a": "甲"])
    }

    func testReportsUsageOnlyForNewTranslations() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let service = TranslationService(translator: BillingTranslator(), store: store)
        let doc = document(["Hello"])
        let first = try await service.translateWithDetails(doc, for: track, targetLanguage: "zh-Hans")
        let second = try await service.translateWithDetails(doc, for: track, targetLanguage: "zh-Hans")
        XCTAssertFalse(first.fromArchive)
        XCTAssertEqual(first.usage, TokenUsage(inputTokens: 100, outputTokens: 20))
        XCTAssertTrue(second.fromArchive)
        XCTAssertNil(second.usage)
    }
}

private struct BillingTranslator: LyricsTranslator {
    var cacheIdentity: String { "openai:https://api.deepseek.com|deepseek-flash" }

    func translate(_ request: TranslationRequest) async throws -> [String] {
        try await translateReportingUsage(request).lines
    }

    func translateReportingUsage(_ request: TranslationRequest) async throws -> TranslatedLines {
        TranslatedLines(lines: request.lines.map { "D:" + $0 }, usage: TokenUsage(inputTokens: 100, outputTokens: 20))
    }
}

private struct FixedTranslator: LyricsTranslator {
    var cacheIdentity: String
    var prefix: String

    func translate(_ request: TranslationRequest) async throws -> [String] {
        request.lines.map { prefix + $0 }
    }
}

final class TranslationArchiveTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func translate(_ doc: LyricsDocument, identity: String, prefix: String, store: LyricsStore) async throws {
        let service = TranslationService(translator: FixedTranslator(cacheIdentity: identity, prefix: prefix), store: store)
        _ = try await service.translate(doc, for: track, targetLanguage: "zh-Hans")
    }

    func testFindsTranslationFromAnyEngine() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let doc = document(["Hello", "World"])
        try await translate(doc, identity: "openai:https://api.deepseek.com|deepseek-flash", prefix: "D:", store: store)

        // A fresh store, as after relaunching, reads the folder again.
        let archive = TranslationArchive(store: LyricsStore(rootDirectory: directory))
        let hit = await archive.lookup(doc, for: track, targetLanguage: "zh-Hans", preferring: ["anthropic:claude-opus-5-5"])
        XCTAssertEqual(hit?.identity, "openai:https://api.deepseek.com|deepseek-flash")
        XCTAssertEqual(hit?.document.lines.map(\.translation), ["D:Hello", "D:World"])
        XCTAssertEqual(hit?.fromArchive, true)

        let otherLanguage = await archive.lookup(doc, for: track, targetLanguage: "ja")
        XCTAssertNil(otherLanguage)
        let otherLyrics = await archive.lookup(document(["Hello", "Changed"]), for: track, targetLanguage: "zh-Hans")
        XCTAssertNil(otherLyrics)
    }

    func testPrefersCurrentEngineThenAPIOverSystem() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let doc = document(["Hello"])
        try await translate(doc, identity: "anthropic:claude-opus-5-5", prefix: "C:", store: store)
        try await translate(doc, identity: "apple:en", prefix: "S:", store: store)
        let archive = TranslationArchive(store: store)

        let any = await archive.lookup(doc, for: track, targetLanguage: "zh-Hans")
        XCTAssertEqual(any?.identity, "anthropic:claude-opus-5-5")

        let preferred = await archive.lookup(doc, for: track, targetLanguage: "zh-Hans", preferring: ["apple:en"])
        XCTAssertEqual(preferred?.identity, "apple:en")

        // A new style must not fall back to the old style's translation.
        let exact = await archive.lookup(doc, for: track, targetLanguage: "zh-Hans", preferring: ["anthropic:claude-opus-5-5~poetic"], exactly: true)
        XCTAssertNil(exact)
        let exactHit = await archive.lookup(doc, for: track, targetLanguage: "zh-Hans", preferring: ["anthropic:claude-opus-5-5"], exactly: true)
        XCTAssertEqual(exactHit?.identity, "anthropic:claude-opus-5-5")
    }

    func testReadsRecordsWrittenBeforeRound3() async throws {
        // Older builds wrote only `key`, which joins song, engine and
        // language; the engine itself can contain "|".
        let lines = ["Hello"]
        let key = "song|artist|200|openai:https://api.deepseek.com|deepseek-flash|zh-Hans"
        let json = """
        {"key":"\(key)","fingerprint":"\(TranslationPlanner.fingerprint(of: lines))","storedAt":"2026-12-06T10:00:00Z","translations":{"Hello":"你好"}}
        """
        let folder = LyricsStore.defaultTranslationDirectory(in: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: folder.appendingPathComponent(LyricsStore.fileName(for: key) + ".json"))

        let archived = await LyricsStore(rootDirectory: directory).archivedTranslations(
            lyricsKey: "song|artist|200",
            targetLanguage: "zh-Hans",
            fingerprint: TranslationPlanner.fingerprint(of: lines)
        )
        XCTAssertEqual(archived.map(\.identity), ["openai:https://api.deepseek.com|deepseek-flash"])
        XCTAssertEqual(archived.first?.translations, ["Hello": "你好"])
    }

    func testMovingTheFolderCopiesAndKeepsTheOldFiles() async throws {
        let store = LyricsStore(rootDirectory: directory)
        let doc = document(["Hello"])
        try await translate(doc, identity: "apple:en", prefix: "S:", store: store)
        let oldFolder = LyricsStore.defaultTranslationDirectory(in: directory)
        let newFolder = directory.appendingPathComponent("iCloud/Lyris 翻译", isDirectory: true)

        let copied = try await store.useTranslationDirectory(newFolder)
        XCTAssertEqual(copied, 1)
        let oldCount = try FileManager.default.contentsOfDirectory(atPath: oldFolder.path).count
        XCTAssertEqual(oldCount, 1)
        let current = await store.currentTranslationDirectory
        XCTAssertEqual(current.standardizedFileURL, newFolder.standardizedFileURL)

        let hit = await TranslationArchive(store: LyricsStore(rootDirectory: directory, translationDirectory: newFolder))
            .lookup(doc, for: track, targetLanguage: "zh-Hans")
        XCTAssertEqual(hit?.identity, "apple:en")
        let again = try await store.useTranslationDirectory(newFolder)
        XCTAssertEqual(again, 0)
    }

    func testIdentityNames() {
        XCTAssertEqual(TranslationIdentity.displayName(of: "openai:https://api.deepseek.com|deepseek-flash"), "DeepSeek · deepseek-flash")
        XCTAssertEqual(TranslationIdentity.displayName(of: "openai:https://dashscope-intl.aliyuncs.com/compatible-mode/v1|qwen-plus"), "通义千问 · qwen-plus")
        XCTAssertEqual(TranslationIdentity.serviceName(of: "openai:https://generativelanguage.googleapis.com/v1beta/openai|gemini-3.8-flash"), "Gemini")
        XCTAssertEqual(TranslationIdentity.displayName(of: "anthropic:claude-haiku-5-5"), "Claude · claude-haiku-5-5")
        XCTAssertEqual(TranslationIdentity.displayName(of: "apple:en"), "系统翻译")
        XCTAssertEqual(TranslationIdentity.serviceName(of: "openai:https://llm.example.org/v1|m"), "llm.example.org")
        XCTAssertTrue(TranslationIdentity.isSystem("apple:ja"))
        XCTAssertNil(TranslationIdentity.model(of: "apple:ja"))
    }
}

final class UsageLedgerTests: XCTestCase {
    func testBuiltInPrices() throws {
        let december = ISO8601DateFormatter().date(from: "2026-12-06T12:00:00Z")!
        let january = ISO8601DateFormatter().date(from: "2027-01-02T12:00:00Z")!
        XCTAssertEqual(ModelPricing.builtIn(for: "deepseek-flash")?.outputPerMillion, 1.20)
        XCTAssertEqual(ModelPricing.builtIn(for: "models/gemini-3.8-flash", on: december)?.inputPerMillion, 0.75)
        XCTAssertEqual(ModelPricing.builtIn(for: "gemini-3.8-flash", on: january)?.inputPerMillion, 1.50)
        XCTAssertEqual(ModelPricing.builtIn(for: "gemini-3.1-flash-lite")?.inputPerMillion, 0.25)
        XCTAssertEqual(ModelPricing.builtIn(for: "claude-haiku-5-5")?.outputPerMillion, 0.50)
        XCTAssertEqual(ModelPricing.builtIn(for: "gpt-6.2-sol"), ModelPrice(inputPerMillion: 2.00, outputPerMillion: 10.00))
        XCTAssertEqual(ModelPricing.builtIn(for: "gpt-6.2-sol-healthcare"), ModelPrice(inputPerMillion: 2.00, outputPerMillion: 10.00))
        XCTAssertEqual(ModelPricing.builtIn(for: "gpt-6.1-sol"), ModelPrice(inputPerMillion: 2.00, outputPerMillion: 10.00))
        XCTAssertEqual(ModelPricing.builtIn(for: "gpt-6-sol"), ModelPrice(inputPerMillion: 2.00, outputPerMillion: 10.00))
        XCTAssertEqual(ModelPricing.builtIn(for: "gpt-6.2-astra"), ModelPrice(inputPerMillion: 8.00, outputPerMillion: 40.00))
        XCTAssertEqual(ModelPricing.builtIn(for: "gpt-6.3-astra"), ModelPrice(inputPerMillion: 8.00, outputPerMillion: 40.00))
        XCTAssertEqual(ModelPricing.builtIn(for: "gpt-6.1-terra"), ModelPrice(inputPerMillion: 1.00, outputPerMillion: 5.00))
        XCTAssertEqual(ModelPricing.builtIn(for: "gpt-6-luna"), ModelPrice(inputPerMillion: 0.10, outputPerMillion: 0.50))
        XCTAssertEqual(ModelPricing.builtIn(for: "gemini-4-helium"), ModelPrice(inputPerMillion: 1.50, outputPerMillion: 7.50))
        XCTAssertEqual(ModelPricing.builtIn(for: "models/gemini-helium"), ModelPrice(inputPerMillion: 1.50, outputPerMillion: 7.50))
        XCTAssertEqual(ModelPricing.builtIn(for: "gemini-4-hydrogen"), ModelPrice(inputPerMillion: 1.50, outputPerMillion: 7.50))
        XCTAssertEqual(ModelPricing.builtIn(for: "gemini-4-neon"), ModelPrice(inputPerMillion: 3.00, outputPerMillion: 15.00))
        XCTAssertEqual(ModelPricing.builtIn(for: "gemini-4-carbon"), ModelPrice(inputPerMillion: 4.00, outputPerMillion: 20.00))
        XCTAssertEqual(ModelPricing.builtIn(for: "gemini-4-argon"), ModelPrice(inputPerMillion: 4.00, outputPerMillion: 20.00))
        XCTAssertNil(ModelPricing.builtIn(for: "some-new-model"))
    }

    func testRecalculatesHistoricalTokensWhenPriceIsAddedOrCustomized() throws {
        var ledger = UsageLedger()
        let now = Date(timeIntervalSince1970: 1_796_000_000)

        // Recorded earlier while gpt-6.2-sol and gemini-4-helium had no built-in price.
        ledger.record(
            service: "OpenAI",
            model: "gpt-6.2-sol",
            usage: TokenUsage(inputTokens: 93_500, outputTokens: 73_100),
            price: nil,
            at: now
        )
        ledger.record(
            service: "Gemini",
            model: "gemini-4-helium",
            usage: TokenUsage(inputTokens: 5_400, outputTokens: 3_100),
            price: nil,
            at: now
        )
        // Recorded earlier with a built-in price already present.
        ledger.record(
            service: "DeepSeek",
            model: "deepseek-flash",
            usage: TokenUsage(inputTokens: 192_900, outputTokens: 107_900),
            price: ModelPrice(inputPerMillion: 0.30, outputPerMillion: 1.20),
            at: now
        )

        // Built-in prices now recalculate previously unpriced entries automatically.
        let totalWithBuiltIn = ledger.estimatedTotalCost(
            priceFor: { (ModelPricing.builtIn(for: $0), false) },
            rates: .defaults
        )
        let expectedSol = (93_500 * 2.0 + 73_100 * 10.0) / 1_000_000
        let expectedHelium = (5_400 * 1.5 + 3_100 * 7.5) / 1_000_000
        let expectedDeepSeek = (192_900 * 0.3 + 107_900 * 1.2) / 1_000_000
        XCTAssertEqual(totalWithBuiltIn.unpricedCalls, 0)
        XCTAssertTrue(totalWithBuiltIn.isRecalculated)
        XCTAssertEqual(totalWithBuiltIn.dollars, expectedSol + expectedHelium + expectedDeepSeek, accuracy: 0.0001)

        // A custom price overrides even an already-priced entry (including CNY conversion).
        let rates = ExchangeRates(perDollar: [.cny: 8], checkedOn: "test")
        let customDeepSeek = ModelPrice(inputPerMillion: 1.2, outputPerMillion: 4.8, currency: .cny)
        let deepSeekEntry = try XCTUnwrap(ledger.entries.first { $0.model == "deepseek-flash" })
        let customEstimate = deepSeekEntry.estimatedCost(price: customDeepSeek, isCustomPrice: true, rates: rates)
        let expectedCustomUSD = ((192_900 * 1.2 + 107_900 * 4.8) / 1_000_000) / 8.0
        XCTAssertTrue(customEstimate.isRecalculated)
        XCTAssertEqual(customEstimate.unpricedCalls, 0)
        XCTAssertEqual(customEstimate.dollars, expectedCustomUSD, accuracy: 0.0001)

        // Clearing custom price falls back to historically recorded cost when unpricedSongs == 0.
        let reverted = deepSeekEntry.estimatedCost(
            price: ModelPrice(inputPerMillion: 99, outputPerMillion: 99),
            isCustomPrice: false,
            rates: rates
        )
        XCTAssertFalse(reverted.isRecalculated)
        XCTAssertEqual(reverted.dollars, expectedDeepSeek, accuracy: 0.0001)

        // An unpriced call with zero recorded tokens stays honestly unpriced instead of showing $0.
        var zeroTokenLedger = UsageLedger()
        zeroTokenLedger.record(service: "OpenAI", model: "gpt-6.2-sol", usage: nil, price: nil, at: now)
        let zeroEstimate = zeroTokenLedger.estimatedTotalCost(
            priceFor: { (ModelPricing.builtIn(for: $0), false) },
            rates: .defaults
        )
        XCTAssertEqual(zeroEstimate.unpricedCalls, 1)
        XCTAssertEqual(zeroEstimate.dollars, 0, accuracy: 0.0001)
    }

    func testRecordsSongsTokensAndCost() throws {
        var ledger = UsageLedger()
        let price = ModelPrice(inputPerMillion: 0.30, outputPerMillion: 1.20)
        // Whole seconds, because the file stores ISO 8601 dates.
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        ledger.record(service: "DeepSeek", model: "deepseek-flash", usage: TokenUsage(inputTokens: 1_000_000, outputTokens: 500_000), price: price, at: now)
        ledger.record(service: "DeepSeek", model: "deepseek-flash", usage: TokenUsage(inputTokens: 1_000, outputTokens: 1_000), price: nil, at: now)
        ledger.recordArchiveHit(at: now)

        let entry = try XCTUnwrap(ledger.entries.first)
        XCTAssertEqual(ledger.entries.count, 1)
        XCTAssertEqual(entry.songs, 2)
        XCTAssertEqual(entry.inputTokens, 1_001_000)
        XCTAssertEqual(entry.cost, 0.90, accuracy: 0.0001)
        XCTAssertEqual(entry.unpricedSongs, 1)
        XCTAssertEqual(ledger.archiveHits, 1)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        ledger.save(to: url)
        XCTAssertEqual(UsageLedger.load(from: url), ledger)
    }

    func testParsesUsageFromBothFormats() {
        let anthropic = Data(#"{"usage":{"input_tokens":120,"cache_read_input_tokens":30,"output_tokens":45}}"#.utf8)
        XCTAssertEqual(AnthropicTranslator.usage(in: anthropic), TokenUsage(inputTokens: 150, outputTokens: 45))
        let openAI = Data(#"{"usage":{"prompt_tokens":200,"completion_tokens":80,"total_tokens":280}}"#.utf8)
        XCTAssertEqual(OpenAICompatibleTranslator.usage(in: openAI), TokenUsage(inputTokens: 200, outputTokens: 80))
        XCTAssertNil(OpenAICompatibleTranslator.usage(in: Data("{}".utf8)))
    }
}

final class AnthropicTranslatorTests: XCTestCase {
    private let request = TranslationRequest(lines: ["Hello", "World"], title: "Song", artist: "Artist", targetLanguage: "zh-Hans")

    func testBuildsSchemaRequestAndParsesAnswer() async throws {
        let client = RecordingHTTPClient(json: """
        {"stop_reason":"end_turn","content":[{"type":"text","text":"{\\"translations\\":[\\"你好\\",\\"世界\\"]}"}]}
        """)
        let translator = AnthropicTranslator(apiKey: " key ", client: client)
        let result = try await translator.translate(request)
        XCTAssertEqual(result, ["你好", "世界"])

        let sent = try XCTUnwrap(client.requests.first)
        XCTAssertEqual(sent.url.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(sent.headers["x-api-key"], "key")
        XCTAssertEqual(sent.headers["anthropic-version"], "2026-10-21")
        XCTAssertEqual(sent.headers["anthropic-beta"], "server-side-fallback-2026-07-01")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sent.body)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(body["fallbacks"] as? String, "default")
        let output = try XCTUnwrap(body["output_config"] as? [String: Any])
        XCTAssertEqual(output["effort"] as? String, "low")
        XCTAssertEqual((output["format"] as? [String: Any])?["type"] as? String, "json_schema")
    }

    func testOtherModelsSkipFallbackHeader() async throws {
        let client = RecordingHTTPClient(json: """
        {"stop_reason":"end_turn","content":[{"type":"text","text":"{\\"translations\\":[\\"a\\",\\"b\\"]}"}]}
        """)
        _ = try await AnthropicTranslator(apiKey: "k", model: "claude-haiku-5-5", client: client).translate(request)
        let sent = try XCTUnwrap(client.requests.first)
        XCTAssertNil(sent.headers["anthropic-beta"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sent.body)) as? [String: Any])
        XCTAssertNil(body["fallbacks"])
    }

    func testRefusalAndErrors() async {
        let refusal = RecordingHTTPClient(json: #"{"stop_reason":"refusal","content":[]}"#)
        await assertThrows(TranslationError.refused) {
            _ = try await AnthropicTranslator(apiKey: "k", client: refusal).translate(self.request)
        }
        let unauthorized = RecordingHTTPClient(status: 401, json: #"{"error":{"message":"bad key"}}"#)
        await assertThrows(TranslationError.unauthorized) {
            _ = try await AnthropicTranslator(apiKey: "k", client: unauthorized).translate(self.request)
        }
        await assertThrows(TranslationError.missingAPIKey) {
            _ = try await AnthropicTranslator(apiKey: "  ", client: refusal).translate(self.request)
        }
    }
}

final class OpenAICompatibleTranslatorTests: XCTestCase {
    func testChatCompletions() async throws {
        let client = RecordingHTTPClient(json: """
        {"choices":[{"finish_reason":"stop","message":{"content":"{\\"translations\\":[\\"你好\\"]}"}}]}
        """)
        let translator = OpenAICompatibleTranslator(apiKey: "k", model: "some-model", baseURL: "https://example.com/v1/", client: client)
        let result = try await translator.translate(
            TranslationRequest(lines: ["Hello"], title: "S", artist: "A", targetLanguage: "zh-Hans")
        )
        XCTAssertEqual(result, ["你好"])
        let sent = try XCTUnwrap(client.requests.first)
        XCTAssertEqual(sent.url.absoluteString, "https://example.com/v1/chat/completions")
        XCTAssertEqual(sent.headers["authorization"], "Bearer k")
    }
}

private func assertThrows(
    _ expected: TranslationError,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ body: () async throws -> Void
) async {
    do {
        try await body()
        XCTFail("expected \(expected)", file: file, line: line)
    } catch {
        XCTAssertEqual(error as? TranslationError, expected, file: file, line: line)
    }
}

private final class SequenceHTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [HTTPResponse]
    private var _bodies: [[String: Any]] = []

    init(_ responses: [(Int, String)]) {
        self.responses = responses.map { HTTPResponse(status: $0.0, data: Data($0.1.utf8)) }
    }

    var bodies: [[String: Any]] { lock.withLock { _bodies } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return lock.withLock {
            _bodies.append(body)
            return responses.isEmpty ? HTTPResponse(status: 500, data: Data()) : responses.removeFirst()
        }
    }
}

final class CompatibleProviderTests: XCTestCase {
    private let request = TranslationRequest(lines: ["Hello"], title: "S", artist: "A", targetLanguage: "zh-Hans")
    private let answer = #"{"choices":[{"finish_reason":"stop","message":{"content":"{\"translations\":[\"你好\"]}"}}]}"#

    func testPresetsSetJSONModeAndTurnReasoningDown() throws {
        let deepSeek = OpenAICompatibleTranslator(apiKey: "k", model: "", provider: .deepSeek)
            .requestBody(for: request)
        XCTAssertEqual(deepSeek["model"] as? String, "deepseek-flash")
        XCTAssertEqual((deepSeek["response_format"] as? [String: Any])?["type"] as? String, "json_object")
        XCTAssertEqual((deepSeek["thinking"] as? [String: Any])?["type"] as? String, "disabled")

        let qwen = OpenAICompatibleTranslator(apiKey: "k", model: "", provider: .qwen).requestBody(for: request)
        XCTAssertEqual(qwen["enable_thinking"] as? Bool, false)

        let gemini = OpenAICompatibleTranslator(apiKey: "k", model: "", provider: .gemini).requestBody(for: request)
        XCTAssertEqual(gemini["model"] as? String, "gemini-3.8-flash")
        XCTAssertEqual((gemini["response_format"] as? [String: Any])?["type"] as? String, "json_schema")
        XCTAssertEqual(gemini["reasoning_effort"] as? String, "low")

        let openAI = OpenAICompatibleTranslator(apiKey: "k", model: "", provider: .openAI).requestBody(for: request)
        XCTAssertEqual(openAI["model"] as? String, "gpt-5.4-mini")
        XCTAssertEqual((openAI["response_format"] as? [String: Any])?["type"] as? String, "json_schema")
        XCTAssertEqual(openAI["reasoning_effort"] as? String, "low")
    }

    func testOpenAIPresetBaseURLAndPricing() async throws {
        let client = RecordingHTTPClient(json: answer)
        _ = try await OpenAICompatibleTranslator(apiKey: "k", model: "", baseURL: "", provider: .openAI, client: client)
            .translate(request)
        XCTAssertEqual(
            client.requests.first?.url.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(CompatibleProvider.openAI.name, "OpenAI")
        XCTAssertEqual(ModelPricing.builtIn(for: "gpt-5.4-mini"), ModelPrice(inputPerMillion: 0.75, outputPerMillion: 4.50))
        XCTAssertEqual(ModelPricing.builtIn(for: "gpt-5.5"), ModelPrice(inputPerMillion: 5.00, outputPerMillion: 30.00))
        XCTAssertEqual(TranslationIdentity.serviceName(of: "openai:https://api.openai.com/v1|gpt-5.4-mini"), "OpenAI")
    }

    func testCustomProviderRejectsEmptyBaseURL() async {
        let client = RecordingHTTPClient(json: answer)
        let translator = OpenAICompatibleTranslator(apiKey: "k", model: "my-model", baseURL: "", provider: .custom, client: client)
        do {
            _ = try await translator.translate(request)
            XCTFail("Expected invalid base URL error")
        } catch TranslationError.unavailable {
            XCTAssertTrue(client.requests.isEmpty)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testPresetBaseURLIsUsedWhenFieldIsEmpty() async throws {
        let client = RecordingHTTPClient(json: answer)
        _ = try await OpenAICompatibleTranslator(apiKey: "k", model: "", baseURL: "", provider: .gemini, client: client)
            .translate(request)
        XCTAssertEqual(
            client.requests.first?.url.absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        )
    }

    func testBadRequestRetriesWithPlainJSON() async throws {
        let client = SequenceHTTPClient([(400, #"{"error":{"message":"unknown field"}}"#), (200, answer)])
        let result = try await OpenAICompatibleTranslator(apiKey: "k", model: "", provider: .gemini, client: client)
            .translate(request)
        XCTAssertEqual(result, ["你好"])
        XCTAssertEqual(client.bodies.count, 2)
        XCTAssertNil(client.bodies[1]["reasoning_effort"])
        XCTAssertEqual((client.bodies[1]["response_format"] as? [String: Any])?["type"] as? String, "json_object")
    }

    func testBlankContentIsRetriedOnce() async throws {
        let blank = #"{"choices":[{"finish_reason":"stop","message":{"content":"  "}}]}"#
        let client = SequenceHTTPClient([(200, blank), (200, answer)])
        let result = try await OpenAICompatibleTranslator(apiKey: "k", model: "", provider: .deepSeek, client: client)
            .translate(request)
        XCTAssertEqual(result, ["你好"])
    }
}

final class Round4CoreTests: XCTestCase {
    func testStylesChangePromptAndIdentity() async throws {
        let client = RecordingHTTPClient(json: """
        {"choices":[{"finish_reason":"stop","message":{"content":"{\\"translations\\":[\\"晨光\\"]}"}}],"usage":{"prompt_tokens":10,"completion_tokens":5}}
        """)
        let poetic = OpenAICompatibleTranslator(apiKey: "k", model: "deepseek-flash", baseURL: "https://api.deepseek.com", provider: .deepSeek, style: .poetic, client: client)
        XCTAssertEqual(poetic.cacheIdentity, "openai:https://api.deepseek.com|deepseek-flash~poetic")
        XCTAssertEqual(poetic.explanationIdentity, "openai:https://api.deepseek.com|deepseek-flash")
        let natural = OpenAICompatibleTranslator(apiKey: "k", model: "deepseek-flash", baseURL: "https://api.deepseek.com", provider: .deepSeek)
        XCTAssertEqual(natural.cacheIdentity, "openai:https://api.deepseek.com|deepseek-flash")

        _ = try await poetic.translate(TranslationRequest(lines: ["Morning light"], title: "S", artist: "A", targetLanguage: "zh-Hans"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(client.requests.first?.body)) as? [String: Any])
        let system = try XCTUnwrap((body["messages"] as? [[String: Any]])?.first?["content"] as? String)
        XCTAssertTrue(system.contains("rhyme"))

        XCTAssertEqual(TranslationIdentity.style(of: poetic.cacheIdentity), .poetic)
        XCTAssertEqual(TranslationIdentity.model(of: poetic.cacheIdentity), "deepseek-flash")
        XCTAssertEqual(TranslationIdentity.displayName(of: poetic.cacheIdentity), "DeepSeek · deepseek-flash · 诗意押韵")
        XCTAssertEqual(TranslationIdentity.displayName(of: "anthropic:claude-haiku-5-5~literal"), "Claude · claude-haiku-5-5 · 直译")
        XCTAssertEqual(TranslationIdentity.withoutStyle("apple:en"), "apple:en")
    }

    func testExplainsOnceThenReadsArchive() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = RecordingHTTPClient(json: """
        {"stop_reason":"end_turn","content":[{"type":"text","text":"  这里的 morning light 指新的开始。  "}],"usage":{"input_tokens":80,"output_tokens":30}}
        """)
        let explainer = AnthropicTranslator(apiKey: "k", model: "claude-haiku-5-5", style: .poetic, client: client)
        let service = ExplanationService(explainer: explainer, store: LyricsStore(rootDirectory: directory))
        let request = ExplanationRequest(line: "Morning light", context: ["Hold on", "Morning light"], title: "S", artist: "A", targetLanguage: "zh-Hans")

        let first = try await service.explain(request, lyricsKey: "s|a|200")
        XCTAssertEqual(first.text, "这里的 morning light 指新的开始。")
        XCTAssertEqual(first.usage, TokenUsage(inputTokens: 80, outputTokens: 30))
        XCTAssertFalse(first.fromArchive)
        XCTAssertEqual(first.identity, "anthropic:claude-haiku-5-5")

        let second = try await service.explain(request, lyricsKey: "s|a|200")
        XCTAssertTrue(second.fromArchive)
        XCTAssertEqual(client.requests.count, 1)

        // Reading the archive alone never calls the model.
        let stored = await service.archived(request, lyricsKey: "s|a|200")
        XCTAssertEqual(stored?.text, first.text)
        let other = await service.archived(ExplanationRequest(line: "Hold on", context: [], title: "S", artist: "A", targetLanguage: "zh-Hans"), lyricsKey: "s|a|200")
        XCTAssertNil(other)
        XCTAssertEqual(client.requests.count, 1)

        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(client.requests.first?.body)) as? [String: Any])
        XCTAssertNil(body["output_config"].flatMap { ($0 as? [String: Any])?["format"] })
        XCTAssertTrue((body["system"] as? String)?.contains("Simplified Chinese") == true)
    }

    func testUsageCountsExplanationsAndReadsRound3Files() throws {
        var ledger = UsageLedger()
        ledger.record(service: "Claude", model: "claude-haiku-5-5", usage: TokenUsage(inputTokens: 10, outputTokens: 10), price: nil, kind: .explanation)
        XCTAssertEqual(ledger.entries.first?.explanations, 1)
        XCTAssertEqual(ledger.entries.first?.songs, 0)

        let round3 = Data("""
        {"archiveHits":2,"entries":[{"cost":0.01,"firstUsed":"2026-12-06T10:00:00Z","inputTokens":5,"lastUsed":"2026-12-06T10:00:00Z","model":"deepseek-flash","outputTokens":6,"service":"DeepSeek","songs":3,"unpricedSongs":0}]}
        """.utf8)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try round3.write(to: url)
        let loaded = UsageLedger.load(from: url)
        XCTAssertEqual(loaded.entries.first?.songs, 3)
        XCTAssertEqual(loaded.entries.first?.explanations, 0)
        XCTAssertEqual(loaded.archiveHits, 2)
    }

    func testKeyCombos() {
        XCTAssertEqual(HotkeyAction.toggleLyrics.defaultCombo.displayString, "⌃⌥⌘L")
        XCTAssertEqual(HotkeyAction.earlier.defaultCombo.displayString, "⌃⌥⌘←")
        XCTAssertTrue(HotkeyAction.defaults.values.allSatisfy(\.isAllowed))
        XCTAssertEqual(Set(HotkeyAction.defaults.values).count, HotkeyAction.allCases.count)
        XCTAssertFalse(KeyCombo(keyCode: 37, modifiers: [.option, .shift]).isAllowed)
        XCTAssertFalse(KeyCombo(keyCode: 200, modifiers: [.command]).isAllowed)

        var bindings = HotkeyAction.defaults
        let taken = HotkeyAction.toggleLyrics.defaultCombo
        XCTAssertEqual(HotkeyAction.conflict(for: taken, assigning: .immersive, in: bindings), .toggleLyrics)
        XCTAssertNil(HotkeyAction.conflict(for: taken, assigning: .toggleLyrics, in: bindings))
        bindings[.toggleLyrics] = nil
        XCTAssertNil(HotkeyAction.conflict(for: taken, assigning: .immersive, in: bindings))

        let data = try! JSONEncoder().encode(HotkeyAction.defaults)
        XCTAssertEqual(try? JSONDecoder().decode([HotkeyAction: KeyCombo].self, from: data), HotkeyAction.defaults)
    }

    func testLinksAndAutoHide() {
        XCTAssertEqual(LyrisCommand(url: URL(string: "lyris://hide")!), .hide)
        XCTAssertEqual(LyrisCommand(url: URL(string: "LYRIS://Show")!), .show)
        XCTAssertEqual(LyrisCommand(url: URL(string: "lyris:toggle")!), .toggle)
        XCTAssertEqual(LyrisCommand(url: URL(string: "lyris://fullscreen")!), .immersive)
        XCTAssertNil(LyrisCommand(url: URL(string: "lyris://delete-everything")!))
        XCTAssertNil(LyrisCommand(url: URL(string: "https://hide")!))
        XCTAssertEqual(LyrisCommand(url: LyrisCommand.like.url), .like)

        let watched = WatchedApp.defaults
        XCTAssertNil(AutoHide.reason(manual: false, running: ["com.apple.finder"], watched: watched))
        XCTAssertEqual(AutoHide.reason(manual: false, running: ["com.obsproject.obs-studio"], watched: watched), .app("OBS Studio"))
        XCTAssertEqual(AutoHide.reason(manual: true, running: [], watched: watched), .manual)
    }

    func testImmersiveMetrics() {
        let external = ImmersiveMetrics(screenWidth: 1920, screenHeight: 1080)
        XCTAssertEqual(external.line, 60)
        XCTAssertEqual(external.translation, 33)
        XCTAssertEqual(external.spacing, 36)
        let laptop = ImmersiveMetrics(screenWidth: 1512, screenHeight: 982)
        XCTAssertEqual(laptop.line, 50)
        let tiny = ImmersiveMetrics(screenWidth: 400, screenHeight: 300)
        XCTAssertEqual(tiny.line, 28)
        let huge = ImmersiveMetrics(screenWidth: 6016, screenHeight: 3384)
        XCTAssertEqual(huge.line, 80)
    }
}
