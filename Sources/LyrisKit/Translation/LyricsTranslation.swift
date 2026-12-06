import Foundation

/// What a translator receives: the distinct lyric lines of one song.
public struct TranslationRequest: Equatable, Sendable {
    public var lines: [String]
    public var title: String
    public var artist: String
    /// BCP 47 code, such as `zh-Hans`.
    public var targetLanguage: String

    public init(lines: [String], title: String, artist: String, targetLanguage: String) {
        self.lines = lines
        self.title = title
        self.artist = artist
        self.targetLanguage = targetLanguage
    }
}

public enum TranslationError: Error, Equatable, Sendable {
    case missingAPIKey
    case unauthorized
    case rateLimited
    case server(status: Int, message: String)
    /// The model declined the request.
    case refused
    /// The answer was cut off before it was complete.
    case truncated
    case invalidResponse
    case countMismatch(expected: Int, received: Int)
    /// The engine cannot run here, with a reason for the user.
    case unavailable(String)
}

/// Translates all lines of a song in one call, so the engine sees the
/// whole song as context. Returns one translation per input line.
public protocol LyricsTranslator: Sendable {
    /// Names the engine and its settings in the translation cache, so a
    /// change of model does not reuse another model's output.
    var cacheIdentity: String { get }
    func translate(_ request: TranslationRequest) async throws -> [String]
}

/// Pure helpers that decide what to translate and merge the result back
/// onto the original timestamps.
public enum TranslationPlanner {
    /// Lyrics worth translating: they have words and no translation yet.
    public static func needsTranslation(_ document: LyricsDocument) -> Bool {
        document.kind != .instrumental
            && !document.hasTranslation
            && !uniqueLines(in: document).isEmpty
    }

    /// Distinct lines in order of first appearance. Choruses repeat, so
    /// this keeps requests short.
    public static func uniqueLines(in document: LyricsDocument) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for line in document.lines where !line.isInterlude {
            let text = normalized(line.text)
            if seen.insert(text).inserted {
                result.append(text)
            }
        }
        return result
    }

    /// Text of all lines, for language detection.
    public static func sample(of document: LyricsDocument, limit: Int = 1_200) -> String {
        String(uniqueLines(in: document).joined(separator: "\n").prefix(limit))
    }

    /// Attaches translations to every line with the same text. A
    /// translation identical to its line (names, "oh oh") is dropped.
    public static func apply(_ translations: [String: String], to document: LyricsDocument) -> LyricsDocument {
        var result = document
        for index in result.lines.indices {
            let text = normalized(result.lines[index].text)
            guard let translation = translations[text]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !translation.isEmpty,
                  translation != text else { continue }
            result.lines[index].translation = translation
        }
        return result
    }

    /// Stable fingerprint of the lines, so a cached translation is only
    /// reused for the same lyrics.
    public static func fingerprint(of lines: [String]) -> String {
        LyricsStore.fileName(for: lines.joined(separator: "\u{1F}"))
    }

    static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Translates a document once, then serves it from the disk cache.
public struct TranslationService: Sendable {
    private let translator: LyricsTranslator
    private let store: LyricsStore

    public init(translator: LyricsTranslator, store: LyricsStore) {
        self.translator = translator
        self.store = store
    }

    public func translate(
        _ document: LyricsDocument,
        for track: Track,
        targetLanguage: String,
        refresh: Bool = false
    ) async throws -> LyricsDocument {
        guard TranslationPlanner.needsTranslation(document) else { return document }
        let lines = TranslationPlanner.uniqueLines(in: document)
        let fingerprint = TranslationPlanner.fingerprint(of: lines)
        let cacheKey = "\(track.lyricsKey)|\(translator.cacheIdentity)|\(targetLanguage)"

        if !refresh, let cached = await store.translations(for: cacheKey, fingerprint: fingerprint) {
            return TranslationPlanner.apply(cached, to: document)
        }

        let request = TranslationRequest(
            lines: lines,
            title: track.title,
            artist: track.artist,
            targetLanguage: targetLanguage
        )
        let translated = try await translator.translate(request)
        try Task.checkCancellation()
        guard translated.count == lines.count else {
            throw TranslationError.countMismatch(expected: lines.count, received: translated.count)
        }
        let map = Dictionary(zip(lines, translated), uniquingKeysWith: { first, _ in first })
        await store.storeTranslations(map, for: cacheKey, fingerprint: fingerprint)
        return TranslationPlanner.apply(map, to: document)
    }
}

/// Human-readable language names used in prompts.
public enum LanguageName {
    public static func english(for code: String) -> String {
        switch code {
        case "zh-Hans": "Simplified Chinese"
        case "zh-Hant": "Traditional Chinese"
        case "en": "English"
        case "ja": "Japanese"
        case "ko": "Korean"
        case "fr": "French"
        case "de": "German"
        case "es": "Spanish"
        default: code
        }
    }
}

/// Languages lyrics can be translated into.
public struct TranslationTarget: Equatable, Hashable, Sendable, Identifiable {
    public var code: String
    /// The language's name in that language, for the picker.
    public var nativeName: String

    public var id: String { code }

    public static let defaultCode = "zh-Hans"

    public static let all: [TranslationTarget] = [
        TranslationTarget(code: "zh-Hans", nativeName: "简体中文"),
        TranslationTarget(code: "zh-Hant", nativeName: "繁體中文"),
        TranslationTarget(code: "en", nativeName: "English"),
        TranslationTarget(code: "ja", nativeName: "日本語"),
        TranslationTarget(code: "ko", nativeName: "한국어"),
        TranslationTarget(code: "fr", nativeName: "Français"),
        TranslationTarget(code: "de", nativeName: "Deutsch"),
        TranslationTarget(code: "es", nativeName: "Español"),
    ]

    public static func named(_ code: String) -> TranslationTarget {
        all.first { $0.code == code } ?? TranslationTarget(code: code, nativeName: code)
    }

    /// True when lyrics detected as `detected` need no translation into
    /// `target`. Simplified and Traditional Chinese count as the same
    /// language: readers of one can read the other.
    public static func isSameLanguage(_ detected: String?, as target: String) -> Bool {
        guard let detected else { return false }
        return baseLanguage(detected) == baseLanguage(target)
    }

    static func baseLanguage(_ code: String) -> String {
        String(code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
    }
}

/// Shared prompt so every model gets the same instructions.
enum TranslationPrompt {
    static func system(targetLanguage: String) -> String {
        let language = LanguageName.english(for: targetLanguage)
        return """
        You translate song lyrics for a lyrics display that shows each translated line under the original line.
        Translate every line into \(language). Keep the meaning, mood and imagery of the song, and make each line read naturally as a lyric rather than a word-for-word gloss. Keep lines short enough to sit under the original.
        Use the whole song as context, so pronouns, slang and repeated phrases stay consistent.
        Return exactly one translation per input line, in the same order. If a line is already in \(language), or is only a name or a vocal sound such as "oh" or "la la la", return it unchanged.
        """
    }

    static func user(_ request: TranslationRequest) -> String {
        let data = (try? JSONEncoder().encode(request.lines)) ?? Data("[]".utf8)
        let lines = String(decoding: data, as: UTF8.self)
        return """
        Song: \(request.title) — \(request.artist)
        The JSON array below has \(request.lines.count) lines. Answer with JSON of the form {"translations": [...]} holding exactly \(request.lines.count) strings.

        \(lines)
        """
    }

    /// JSON schema of the answer.
    static var schema: [String: Any] { [
        "type": "object",
        "properties": [
            "translations": [
                "type": "array",
                "items": ["type": "string"],
            ],
        ],
        "required": ["translations"],
        "additionalProperties": false,
    ] }

    struct Answer: Decodable {
        var translations: [String]
    }

    /// Reads `{"translations": [...]}`, tolerating a fenced code block.
    static func parseAnswer(_ text: String) throws -> [String] {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("```") {
            body = body
                .components(separatedBy: "\n")
                .dropFirst()
                .joined(separator: "\n")
            if let fence = body.range(of: "```", options: .backwards) {
                body = String(body[..<fence.lowerBound])
            }
        }
        guard let data = body.data(using: .utf8),
              let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
            throw TranslationError.invalidResponse
        }
        return answer.translations
    }
}
