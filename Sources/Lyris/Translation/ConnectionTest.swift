import Foundation
import LyrisKit

/// Checks an API key from Settings. Listing models is free; when a service
/// has no model list, one short line is translated instead (a fraction of
/// a cent).
enum ConnectionTest {
    enum Outcome: Equatable {
        case models([String])
        case translated(String)
        case failed(String)
    }

    @MainActor
    static func run(engine: TranslationEngine, apiKey: String, preferences: Preferences) async -> Outcome {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failed("还没有填 API Key") }
        let model = preferences.model(for: engine)
        let baseURL = preferences.baseURL(for: engine)
        let target = preferences.translationTarget
        do {
            if let provider = engine.compatibleProvider {
                do {
                    return .models(try await ModelCatalog.compatibleModels(apiKey: key, baseURL: baseURL))
                } catch TranslationError.server(let status, _) where [404, 405, 501].contains(status) {
                    let translator = OpenAICompatibleTranslator(apiKey: key, model: model, baseURL: baseURL, provider: provider)
                    return .translated(try await sample(with: translator, target: target))
                } catch TranslationError.invalidResponse {
                    let translator = OpenAICompatibleTranslator(apiKey: key, model: model, baseURL: baseURL, provider: provider)
                    return .translated(try await sample(with: translator, target: target))
                }
            } else {
                return .models(try await ModelCatalog.anthropicModels(apiKey: key))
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
