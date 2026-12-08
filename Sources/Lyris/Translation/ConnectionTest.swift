import Foundation
import LyrisKit

/// Checks an API key from Settings. Listing models is free; when a service
/// has no model list, one short line is translated instead (a fraction of
/// a cent).
enum ConnectionTest {
    enum Outcome: Equatable {
        /// Models the key can use, and how long the list took.
        case models([String], milliseconds: Int)
        case translated(String, milliseconds: Int)
        case failed(String)
    }

    @MainActor
    static func run(engine: TranslationEngine, apiKey: String, preferences: Preferences) async -> Outcome {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failed(tr("还没有填 API Key", "No API key yet")) }
        let model = preferences.model(for: engine)
        let baseURL = preferences.baseURL(for: engine)
        let target = preferences.translationTarget
        let clock = ContinuousClock()
        var start = clock.now
        func elapsed() -> Int {
            let duration = start.duration(to: clock.now)
            return Int(duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000)
        }
        do {
            if let provider = engine.compatibleProvider {
                do {
                    let models = try await ModelCatalog.compatibleModels(apiKey: key, baseURL: baseURL)
                    return .models(models, milliseconds: elapsed())
                } catch TranslationError.server(let status, _) where [404, 405, 501].contains(status) {
                    start = clock.now
                    let translator = OpenAICompatibleTranslator(apiKey: key, model: model, baseURL: baseURL, provider: provider)
                    let line = try await sample(with: translator, target: target)
                    return .translated(line, milliseconds: elapsed())
                } catch TranslationError.invalidResponse {
                    start = clock.now
                    let translator = OpenAICompatibleTranslator(apiKey: key, model: model, baseURL: baseURL, provider: provider)
                    let line = try await sample(with: translator, target: target)
                    return .translated(line, milliseconds: elapsed())
                }
            } else {
                let models = try await ModelCatalog.anthropicModels(apiKey: key)
                return .models(models, milliseconds: elapsed())
            }
        } catch {
            return .failed(LyricsController.translationMessage(for: error))
        }
    }

    private static func sample(with translator: LyricsTranslator, target: String) async throws -> String {
        let request = TranslationRequest(lines: ["See you in the morning light"], title: "Connection test", artist: "Lyris", targetLanguage: target)
        return try await translator.translate(request).first ?? ""
    }
}
