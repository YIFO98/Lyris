import Foundation
import LyrisKit
import NaturalLanguage
#if canImport(Translation)
import Translation
#endif

enum LanguageDetector {
    /// BCP 47 code of the main language, such as `en`, `ja` or `zh-Hans`.
    static func dominantLanguage(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage?.rawValue
    }

    static func displayName(for code: String) -> String {
        Locale(identifier: L10n.language.rawValue).localizedString(forIdentifier: code) ?? code
    }
}

/// Apple's on-device translation. Free and offline, but it translates line
/// by line and needs the language pack installed.
struct SystemTranslator: LyricsTranslator {
    let sourceLanguage: String

    var cacheIdentity: String { "apple:\(sourceLanguage)" }

    static var isSupported: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }

    func translate(_ request: TranslationRequest) async throws -> [String] {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            return try await Self.run(request, source: sourceLanguage)
        }
        #endif
        throw TranslationError.unavailable(tr("系统翻译需要 macOS 26 或更新版本，可以改用 API 翻译", "System translation needs macOS 26 or later. You can use an API engine instead"))
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    @MainActor
    private static func run(_ request: TranslationRequest, source: String) async throws -> [String] {
        let sourceLanguage = Locale.Language(identifier: source)
        let targetLanguage = Locale.Language(identifier: request.targetLanguage)
        let status = await LanguageAvailability().status(from: sourceLanguage, to: targetLanguage)
        switch status {
        case .installed:
            break
        case .supported:
            throw TranslationError.unavailable(
                tr("还没下载「\(LanguageDetector.displayName(for: source))→\(LanguageDetector.displayName(for: request.targetLanguage))」翻译语言，到 Lyris 设置 › 翻译 里下载", "The “\(LanguageDetector.displayName(for: source)) → \(LanguageDetector.displayName(for: request.targetLanguage))” translation languages are not downloaded yet. Download them in Lyris Settings › Translation")
            )
        case .unsupported:
            throw TranslationError.unavailable(tr("系统翻译不支持\(LanguageDetector.displayName(for: source))", "System translation does not support \(LanguageDetector.displayName(for: source))"))
        @unknown default:
            break
        }
        let session = TranslationSession(installedSource: sourceLanguage, target: targetLanguage)
        let requests = request.lines.enumerated().map { index, line in
            TranslationSession.Request(sourceText: line, clientIdentifier: String(index))
        }
        let responses = try await session.translations(from: requests)
        var result = request.lines
        for response in responses {
            if let identifier = response.clientIdentifier,
               let index = Int(identifier),
               result.indices.contains(index) {
                result[index] = response.targetText
            }
        }
        return result
    }
    #endif
}
