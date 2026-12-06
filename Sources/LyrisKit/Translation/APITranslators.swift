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
        try await translateReportingUsage(request).lines
    }

    public func translateReportingUsage(_ request: TranslationRequest) async throws -> TranslatedLines {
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
        return TranslatedLines(lines: try Self.parse(response.data), usage: Self.usage(in: response.data))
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

    /// `usage.input_tokens` (plus any cached input) and
    /// `usage.output_tokens`.
    static func usage(in data: Data) -> TokenUsage? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = object["usage"] as? [String: Any],
              let input = (usage["input_tokens"] as? NSNumber)?.intValue,
              let output = (usage["output_tokens"] as? NSNumber)?.intValue else { return nil }
        let cacheRead = (usage["cache_read_input_tokens"] as? NSNumber)?.intValue ?? 0
        let cacheWrite = (usage["cache_creation_input_tokens"] as? NSNumber)?.intValue ?? 0
        return TokenUsage(inputTokens: input + cacheRead + cacheWrite, outputTokens: output)
    }

    static func errorMessage(in data: Data) -> String {
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let error = object?["error"] as? [String: Any]
        return (error?["message"] as? String) ?? String(decoding: data.prefix(200), as: UTF8.self)
    }
}

/// Settings for one service that speaks the OpenAI Chat Completions
/// format. Each service accepts a different JSON mode and turns its
/// reasoning off in its own way.
public struct CompatibleProvider: Equatable, Sendable {
    public enum JSONMode: Equatable, Sendable {
        /// `response_format: json_schema` with the answer schema.
        case jsonSchema
        /// `response_format: json_object`; the prompt names the shape.
        case jsonObject
    }

    /// Request fields that keep translation fast: lyrics need no reasoning.
    public enum Reasoning: Equatable, Sendable {
        case unchanged
        /// DeepSeek: `thinking: {type: disabled}`.
        case deepSeekDisabled
        /// Qwen on Model Studio: `enable_thinking: false`.
        case qwenDisabled
        /// Gemini and OpenAI: `reasoning_effort: low`.
        case lowEffort
    }

    public var name: String
    public var baseURL: String
    public var defaultModel: String
    public var jsonMode: JSONMode
    public var reasoning: Reasoning

    public init(name: String, baseURL: String, defaultModel: String, jsonMode: JSONMode, reasoning: Reasoning) {
        self.name = name
        self.baseURL = baseURL
        self.defaultModel = defaultModel
        self.jsonMode = jsonMode
        self.reasoning = reasoning
    }

    /// https://api-docs.deepseek.com (checked 2026-12-06)
    public static let deepSeek = CompatibleProvider(
        name: "DeepSeek",
        baseURL: "https://api.deepseek.com",
        defaultModel: "deepseek-flash",
        jsonMode: .jsonObject,
        reasoning: .deepSeekDisabled
    )

    /// Alibaba Cloud Model Studio, international (Singapore) legacy domain,
    /// which still works for keys from that region (checked 2026-12-06).
    public static let qwen = CompatibleProvider(
        name: "通义千问",
        baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
        defaultModel: "qwen-plus",
        jsonMode: .jsonObject,
        reasoning: .qwenDisabled
    )

    /// Mainland China (Beijing) Model Studio keys use this domain.
    public static let qwenChinaBaseURL = "https://dashscope.aliyuncs.com/compatible-mode/v1"

    /// https://ai.google.dev/gemini-api/docs/openai (updated 2026-10-26)
    public static let gemini = CompatibleProvider(
        name: "Gemini",
        baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
        defaultModel: "gemini-3.8-flash",
        jsonMode: .jsonSchema,
        reasoning: .lowEffort
    )

    /// Any other compatible service; the user fills in address and model.
    public static let custom = CompatibleProvider(
        name: "OpenAI 兼容接口",
        baseURL: "https://api.openai.com/v1",
        defaultModel: "",
        jsonMode: .jsonObject,
        reasoning: .unchanged
    )
}

/// Any service that speaks the OpenAI Chat Completions format.
public struct OpenAICompatibleTranslator: LyricsTranslator {
    public static let defaultBaseURL = CompatibleProvider.custom.baseURL

    private let client: HTTPClient
    private let apiKey: String
    private let model: String
    private let baseURL: String
    private let provider: CompatibleProvider

    public init(
        apiKey: String,
        model: String,
        baseURL: String = OpenAICompatibleTranslator.defaultBaseURL,
        provider: CompatibleProvider = .custom,
        client: HTTPClient = URLSessionHTTPClient()
    ) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = model.isEmpty ? provider.defaultModel : model
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = provider.baseURL }
        while base.hasSuffix("/") { base.removeLast() }
        self.baseURL = base
        self.provider = provider
        self.client = client
    }

    public var cacheIdentity: String { "openai:\(baseURL)|\(model)" }

    public func translate(_ request: TranslationRequest) async throws -> [String] {
        try await translateReportingUsage(request).lines
    }

    public func translateReportingUsage(_ request: TranslationRequest) async throws -> TranslatedLines {
        guard !apiKey.isEmpty else { throw TranslationError.missingAPIKey }
        guard !model.isEmpty else { throw TranslationError.unavailable("请填写模型名称") }
        guard let url = URL(string: baseURL + "/chat/completions") else {
            throw TranslationError.unavailable("接口地址不正确")
        }
        do {
            return try await send(request, to: url, relaxed: false)
        } catch TranslationError.server(let status, _) where status == 400 {
            // A model that rejects the schema or the reasoning switch gets
            // a plain JSON request instead; the prompt asks for JSON too.
            return try await send(request, to: url, relaxed: true)
        } catch TranslationError.invalidResponse {
            // DeepSeek documents that JSON mode can return blank content
            // now and then; one retry usually fixes it.
            return try await send(request, to: url, relaxed: false)
        }
    }

    private func send(_ request: TranslationRequest, to url: URL, relaxed: Bool) async throws -> TranslatedLines {
        let body = try JSONSerialization.data(withJSONObject: requestBody(for: request, relaxed: relaxed))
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
        return TranslatedLines(lines: try Self.parse(response.data), usage: Self.usage(in: response.data))
    }

    /// `relaxed` drops the schema and reasoning fields for services that
    /// reject them.
    func requestBody(for request: TranslationRequest, relaxed: Bool = false) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": TranslationPrompt.system(targetLanguage: request.targetLanguage)],
                ["role": "user", "content": TranslationPrompt.user(request)],
            ],
        ]
        if relaxed {
            body["response_format"] = ["type": "json_object"]
            return body
        }
        switch provider.jsonMode {
        case .jsonSchema:
            body["response_format"] = [
                "type": "json_schema",
                "json_schema": ["name": "lyrics_translation", "strict": true, "schema": TranslationPrompt.schema],
            ]
        case .jsonObject:
            body["response_format"] = ["type": "json_object"]
        }
        switch provider.reasoning {
        case .unchanged: break
        case .deepSeekDisabled: body["thinking"] = ["type": "disabled"]
        case .qwenDisabled: body["enable_thinking"] = false
        case .lowEffort: body["reasoning_effort"] = "low"
        }
        return body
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

    /// `usage.prompt_tokens` and `usage.completion_tokens`; reasoning
    /// tokens are part of the completion count.
    static func usage(in data: Data) -> TokenUsage? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = object["usage"] as? [String: Any],
              let input = (usage["prompt_tokens"] as? NSNumber)?.intValue,
              let output = (usage["completion_tokens"] as? NSNumber)?.intValue else { return nil }
        return TokenUsage(inputTokens: input, outputTokens: output)
    }
}
