import Foundation

/// Lists the models an API key can use. Listing is free on every supported
/// service, so it doubles as the connection test.
public enum ModelCatalog {
    public static func anthropicModels(
        apiKey: String,
        client: HTTPClient = URLSessionHTTPClient(),
        endpoint: URL = URL(string: "https://api.anthropic.com/v1/models?limit=100")!
    ) async throws -> [String] {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TranslationError.missingAPIKey }
        let response = try await client.send(HTTPRequest(
            url: endpoint,
            headers: [
                "x-api-key": key,
                "anthropic-version": AnthropicTranslator.apiVersion,
            ]
        ))
        try AnthropicTranslator.checkStatus(response)
        return chatModels(try parseList(response.data))
    }

    /// `GET {baseURL}/models` on a service that speaks the OpenAI format.
    public static func compatibleModels(
        apiKey: String,
        baseURL: String,
        client: HTTPClient = URLSessionHTTPClient()
    ) async throws -> [String] {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TranslationError.missingAPIKey }
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/models"), url.scheme?.hasPrefix("http") == true else {
            throw TranslationError.unavailable(tr("接口地址不正确", "The API address is not valid"))
        }
        let response = try await client.send(HTTPRequest(
            url: url,
            headers: ["authorization": "Bearer \(key)"]
        ))
        try AnthropicTranslator.checkStatus(response)
        return chatModels(try parseList(response.data))
    }

    /// Reads `data[].id`. Gemini can prefix ids with `models/`.
    static func parseList(_ data: Data) throws -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object["data"] as? [[String: Any]] else {
            throw TranslationError.invalidResponse
        }
        return entries.compactMap { entry in
            guard var id = entry["id"] as? String else { return nil }
            if id.hasPrefix("models/") { id.removeFirst("models/".count) }
            return id.isEmpty ? nil : id
        }
    }

    /// Text models only, without duplicates, sorted by name. Services list
    /// image, speech and embedding models next to chat models.
    public static func chatModels(_ ids: [String]) -> [String] {
        let excluded = [
            "embed", "tts", "asr", "whisper", "dall-e", "imagen", "image", "veo", "wanx", "wan2",
            "audio", "realtime", "rerank", "moderation", "transcribe", "speech", "omni", "aqa",
            "live", "vision", "-vl", "ocr", "video", "music", "lyria", "robotics", "computer-use",
        ]
        var seen = Set<String>()
        return ids
            .filter { id in
                let lower = id.lowercased()
                return !excluded.contains { lower.contains($0) }
            }
            .filter { seen.insert($0).inserted }
            .sorted { $0.compare($1, options: [.numeric, .caseInsensitive]) == .orderedAscending }
    }
}
