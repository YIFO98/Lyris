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
        await store.storeTranslations(["a": "甲"], for: "k", fingerprint: "f")
        await store.clearCache()
        let kept = await store.translations(for: "k", fingerprint: "f")
        XCTAssertEqual(kept, ["a": "甲"])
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
