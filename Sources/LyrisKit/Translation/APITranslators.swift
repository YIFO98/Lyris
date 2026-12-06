import Foundation

/// Claude through the Anthropic Messages API, with JSON output enforced by
/// a schema.
public struct AnthropicTranslator: LyricsTranslator {
    public static let defaultModel = "claude-opus-5-5"
    public static let apiVersion = "2026-10-21"

    private let client: HTTPClient
    private let apiKey: String
    private let model: String
    private let endpoint: URL

    public init(
        apiKey: String,
        model: String = AnthropicTranslator.defaultModel,
        client: HTTPClient = URLSessionHTTPClient(),
        endpoint: URL = URL(string: "https://api.anthropic.com/v1/messages")!
    ) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = model.isEmpty ? Self.defaultModel : model
        self.client = client
        self.endpoint = endpoint
    }

    public var cacheIdentity: String { "anthropic:\(model)" }

    public func translate(_ request: TranslationRequest) async throws -> [String] {
        guard !apiKey.isEmpty else { throw TranslationError.missingAPIKey }
        let body = try JSONSerialization.data(withJSONObject: requestBody(for: request))
        var headers = [
            "content-type": "application/json",
            "x-api-key": apiKey,
            "anthropic-version": Self.apiVersion,
        ]
        if Self.supportsServerFallback(model) {
            headers["anthropic-beta"] = "server-side-fallback-2026-07-01"
        }
        let response = try await client.send(HTTPRequest(
            url: endpoint,
            method: "POST",
            headers: headers,
            body: body,
            timeout: 120
        ))
        try Self.checkStatus(response)
        return try Self.parse(response.data)
    }

    func requestBody(for request: TranslationRequest) -> [String: Any] {
        var outputConfig: [String: Any] = [
            "format": ["type": "json_schema", "schema": TranslationPrompt.schema],
        ]
        if Self.supportsEffort(model) {
            // Translation needs little reasoning; low effort keeps it fast
            // and cheap.
            outputConfig["effort"] = "low"
        }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16_000,
            "system": TranslationPrompt.system(targetLanguage: request.targetLanguage),
            "messages": [["role": "user", "content": TranslationPrompt.user(request)]],
            "output_config": outputConfig,
        ]
        if Self.supportsServerFallback(model) {
            // If a safety classifier declines, the API retries on a fallback
            // model inside the same call.
            body["fallbacks"] = "default"
        }
        return body
    }

    static func supportsEffort(_ model: String) -> Bool {
        ["claude-opus-5", "claude-sonnet-5", "claude-haiku-5", "claude-fable-5", "claude-opus-4-7", "claude-opus-4-8"]
            .contains { model.hasPrefix($0) }
    }

    static func supportsServerFallback(_ model: String) -> Bool {
        ["claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"]
            .contains(model)
    }

    static func checkStatus(_ response: HTTPResponse) throws {
        guard !(200..<300).contains(response.status) else { return }
        switch response.status {
        case 401, 403: throw TranslationError.unauthorized
        case 429: throw TranslationError.rateLimited
        default:
            throw TranslationError.server(status: response.status, message: errorMessage(in: response.data))
        }
    }

    static func parse(_ data: Data) throws -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranslationError.invalidResponse
        }
        switch object["stop_reason"] as? String {
        case "refusal": throw TranslationError.refused
        case "max_tokens": throw TranslationError.truncated
        default: break
        }
        let blocks = object["content"] as? [[String: Any]] ?? []
        let text = blocks
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
        return try TranslationPrompt.parseAnswer(text)
    }

    static func errorMessage(in data: Data) -> String {
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let error = object?["error"] as? [String: Any]
        return (error?["message"] as? String) ?? String(decoding: data.prefix(200), as: UTF8.self)
    }
}

/// Any service that speaks the OpenAI Chat Completions format.
public struct OpenAICompatibleTranslator: LyricsTranslator {
    public static let defaultBaseURL = "https://api.openai.com/v1"

    private let client: HTTPClient
    private let apiKey: String
    private let model: String
    private let baseURL: String

    public init(
        apiKey: String,
        model: String,
        baseURL: String = OpenAICompatibleTranslator.defaultBaseURL,
        client: HTTPClient = URLSessionHTTPClient()
    ) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = Self.defaultBaseURL }
        while base.hasSuffix("/") { base.removeLast() }
        self.baseURL = base
        self.client = client
    }

    public var cacheIdentity: String { "openai:\(baseURL)|\(model)" }

    public func translate(_ request: TranslationRequest) async throws -> [String] {
        guard !apiKey.isEmpty else { throw TranslationError.missingAPIKey }
        guard !model.isEmpty else { throw TranslationError.unavailable("请填写模型名称") }
        guard let url = URL(string: baseURL + "/chat/completions") else {
            throw TranslationError.unavailable("接口地址不正确")
        }
        let body = try JSONSerialization.data(withJSONObject: requestBody(for: request))
        let response = try await client.send(HTTPRequest(
            url: url,
            method: "POST",
            headers: [
                "content-type": "application/json",
                "authorization": "Bearer \(apiKey)",
            ],
            body: body,
            timeout: 120
        ))
        try AnthropicTranslator.checkStatus(response)
        return try Self.parse(response.data)
    }

    func requestBody(for request: TranslationRequest) -> [String: Any] {
        [
            "model": model,
            "messages": [
                ["role": "system", "content": TranslationPrompt.system(targetLanguage: request.targetLanguage)],
                ["role": "user", "content": TranslationPrompt.user(request)],
            ],
            "response_format": ["type": "json_object"],
        ]
    }

    static func parse(_ data: Data) throws -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (object["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any] else {
            throw TranslationError.invalidResponse
        }
        if let refusal = message["refusal"] as? String, !refusal.isEmpty {
            throw TranslationError.refused
        }
        if choice["finish_reason"] as? String == "length" {
            throw TranslationError.truncated
        }
        guard let content = message["content"] as? String else {
            throw TranslationError.invalidResponse
        }
        return try TranslationPrompt.parseAnswer(content)
    }
}
