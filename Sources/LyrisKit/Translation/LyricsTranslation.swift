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

/// How freely an API model translates. System translation has no styles.
public enum TranslationStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Close to the original wording.
    case literal
    /// Natural lyrics that keep meaning and mood. The default, and the only
    /// style before round 4, so its translations keep their old identity.
    case natural
    /// Singable, with rhythm and rhyme where they fit.
    case poetic

    public var id: Self { self }

    public var title: String {
        switch self {
        case .literal: tr("直译", "Literal")
        case .natural: tr("意译", "Natural")
        case .poetic: tr("诗意押韵", "Poetic, rhymed")
        }
    }

    /// Added to an engine's `cacheIdentity`, so each style is stored apart.
    public var identitySuffix: String {
        self == .natural ? "" : "~" + rawValue
    }

    var instruction: String {
        switch self {
        case .literal:
            "Stay close to the original wording and line structure where the target language allows. Prefer accuracy over elegance, but keep every line readable."
        case .natural:
            "Keep the meaning, mood and imagery of the song, and make each line read naturally as a lyric rather than a word-for-word gloss."
        case .poetic:
            "Write the translation as lyrics someone could sing: natural rhythm, a length close to the original line, and rhyme at line ends where it fits without bending the meaning. Keep the imagery."
        }
    }
}

/// Asks a model what one lyric line means.
public struct ExplanationRequest: Equatable, Sendable {
    public var line: String
    /// Nearby lines in order, the asked line included, for context.
    public var context: [String]
    public var title: String
    public var artist: String
    /// Language of the answer, a BCP 47 code.
    public var targetLanguage: String

    public init(line: String, context: [String], title: String, artist: String, targetLanguage: String) {
        self.line = line
        self.context = context
        self.title = title
        self.artist = artist
        self.targetLanguage = targetLanguage
    }
}

public struct Explanation: Equatable, Codable, Sendable {
    public var text: String
    public var usage: TokenUsage?
    /// `cacheIdentity` of the model that wrote it.
    public var identity: String
    /// True when it was read from disk and cost nothing.
    public var fromArchive: Bool

    public init(text: String, usage: TokenUsage? = nil, identity: String, fromArchive: Bool = false) {
        self.text = text
        self.usage = usage
        self.identity = identity
        self.fromArchive = fromArchive
    }
}

/// An API model that can explain slang, idioms and references in a line.
public protocol LyricsExplainer: Sendable {
    /// The engine and model, without a translation style.
    var explanationIdentity: String { get }
    func explain(_ request: ExplanationRequest) async throws -> Explanation
}

/// Explains a line once, then serves it from disk.
public struct ExplanationService: Sendable {
    private let explainer: LyricsExplainer
    private let store: LyricsStore

    public init(explainer: LyricsExplainer, store: LyricsStore) {
        self.explainer = explainer
        self.store = store
    }

    public func explain(_ request: ExplanationRequest, lyricsKey: String, refresh: Bool = false) async throws -> Explanation {
        let key = Self.key(request, lyricsKey: lyricsKey, identity: explainer.explanationIdentity)
        if !refresh, let stored = await archived(request, lyricsKey: lyricsKey) {
            return stored
        }
        let answer = try await explainer.explain(request)
        let text = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw TranslationError.invalidResponse }
        await store.storeExplanation(text, for: key)
        return Explanation(text: text, usage: answer.usage, identity: explainer.explanationIdentity)
    }

    /// The stored explanation from this model, without calling it. Used
    /// while the API is paused.
    public func archived(_ request: ExplanationRequest, lyricsKey: String) async -> Explanation? {
        let key = Self.key(request, lyricsKey: lyricsKey, identity: explainer.explanationIdentity)
        guard let text = await store.explanation(for: key) else { return nil }
        return Explanation(text: text, identity: explainer.explanationIdentity, fromArchive: true)
    }

    static func key(_ request: ExplanationRequest, lyricsKey: String, identity: String) -> String {
        [lyricsKey, identity, request.targetLanguage, request.line].joined(separator: "|")
    }
}

/// Tokens one API call used, as the service reported them.
public struct TokenUsage: Equatable, Codable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int

    public init(inputTokens: Int, outputTokens: Int) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }

    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(inputTokens: lhs.inputTokens + rhs.inputTokens, outputTokens: lhs.outputTokens + rhs.outputTokens)
    }
}

/// A translator's answer with the tokens it cost, when known.
public struct TranslatedLines: Equatable, Sendable {
    public var lines: [String]
    public var usage: TokenUsage?

    public init(lines: [String], usage: TokenUsage? = nil) {
        self.lines = lines
        self.usage = usage
    }
}

/// Translates all lines of a song in one call, so the engine sees the
/// whole song as context. Returns one translation per input line.
public protocol LyricsTranslator: Sendable {
    /// Names the engine and its settings in the translation cache, so a
    /// change of model does not reuse another model's output.
    var cacheIdentity: String { get }
    func translate(_ request: TranslationRequest) async throws -> [String]
    /// Same as `translate`, plus the tokens used. Engines without a bill
    /// report no usage.
    func translateReportingUsage(_ request: TranslationRequest) async throws -> TranslatedLines
}

extension LyricsTranslator {
    public func translateReportingUsage(_ request: TranslationRequest) async throws -> TranslatedLines {
        TranslatedLines(lines: try await translate(request))
    }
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
    /// Translations from a shared pack are keyed by a hash of the line
    /// (`SharedLineKey`) and are found the same way.
    public static func apply(_ translations: [String: String], to document: LyricsDocument) -> LyricsDocument {
        var result = document
        let hasHashedKeys = translations.keys.contains(where: SharedLineKey.isHashed)
        for index in result.lines.indices {
            let text = normalized(result.lines[index].text)
            guard let translation = translation(of: text, in: translations, hashedKeys: hasHashedKeys),
                  translation != text else { continue }
            result.lines[index].translation = translation
        }
        return result
    }

    /// How many of `lines` (as `uniqueLines` gives them) have a translation
    /// in `translations`.
    public static func coveredLineCount(of lines: [String], in translations: [String: String]) -> Int {
        let hasHashedKeys = translations.keys.contains(where: SharedLineKey.isHashed)
        return lines.filter { translation(of: $0, in: translations, hashedKeys: hasHashedKeys) != nil }.count
    }

    private static func translation(of text: String, in translations: [String: String], hashedKeys: Bool) -> String? {
        let found = translations[text] ?? (hashedKeys ? translations[SharedLineKey.key(for: text)] : nil)
        guard let trimmed = found?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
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

/// A translated document and where its translation came from.
public struct TranslationOutcome: Equatable, Sendable {
    public var document: LyricsDocument
    /// `cacheIdentity` of the engine that made the translation.
    public var identity: String
    /// True when the translation was read from disk and cost nothing.
    public var fromArchive: Bool
    /// Tokens a new API translation used.
    public var usage: TokenUsage?

    /// Saving the translation failed. The result and any billed usage are
    /// still valid and must not be discarded or automatically retried.
    public var archiveSaveFailed: Bool = false

    public init(document: LyricsDocument, identity: String, fromArchive: Bool, usage: TokenUsage? = nil) {
        self.document = document
        self.identity = identity
        self.fromArchive = fromArchive
        self.usage = usage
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
        try await translateWithDetails(document, for: track, targetLanguage: targetLanguage, refresh: refresh).document
    }

    public func translateWithDetails(
        _ document: LyricsDocument,
        for track: Track,
        targetLanguage: String,
        refresh: Bool = false
    ) async throws -> TranslationOutcome {
        let identity = translator.cacheIdentity
        guard TranslationPlanner.needsTranslation(document) else {
            return TranslationOutcome(document: document, identity: identity, fromArchive: true)
        }
        let lines = TranslationPlanner.uniqueLines(in: document)
        let fingerprint = TranslationPlanner.fingerprint(of: lines)
        let cacheKey = LyricsStore.translationKey(lyricsKey: track.lyricsKey, identity: identity, targetLanguage: targetLanguage)

        if !refresh, let cached = await store.translations(for: cacheKey, fingerprint: fingerprint) {
            return TranslationOutcome(
                document: TranslationPlanner.apply(cached, to: document),
                identity: identity,
                fromArchive: true
            )
        }

        let request = TranslationRequest(
            lines: lines,
            title: track.title,
            artist: track.artist,
            targetLanguage: targetLanguage
        )
        let translated = try await translator.translateReportingUsage(request)
        try Task.checkCancellation()
        guard translated.lines.count == lines.count else {
            throw TranslationError.countMismatch(expected: lines.count, received: translated.lines.count)
        }
        let map = Dictionary(zip(lines, translated.lines), uniquingKeysWith: { first, _ in first })
        let saved = await store.storeTranslations(
            map,
            lyricsKey: track.lyricsKey,
            identity: identity,
            targetLanguage: targetLanguage,
            fingerprint: fingerprint,
            title: track.title,
            artist: track.artist,
            source: PlayerSource(trackID: track.id)?.rawValue
        )
        var outcome = TranslationOutcome(
            document: TranslationPlanner.apply(map, to: document),
            identity: identity,
            fromArchive: false,
            usage: translated.usage
        )
        outcome.archiveSaveFailed = !saved
        return outcome
    }
}

/// Reads stored translations from any engine, so a song translated once is
/// never paid for again, even after switching engines or turning
/// automatic translation off.
public struct TranslationArchive: Sendable {
    private let store: LyricsStore

    public init(store: LyricsStore) {
        self.store = store
    }

    /// The best stored translation of `document`: one from the first engine
    /// in `preferring` that has one, else the newest from an API model,
    /// else the newest system translation. With `exactly`, only engines in
    /// `preferring` count.
    public func lookup(
        _ document: LyricsDocument,
        for track: Track,
        targetLanguage: String,
        preferring identities: [String] = [],
        exactly: Bool = false
    ) async -> TranslationOutcome? {
        guard TranslationPlanner.needsTranslation(document) else { return nil }
        let lines = TranslationPlanner.uniqueLines(in: document)
        let allCandidates = await store.archivedTranslations(
            lyricsKey: track.lyricsKey,
            targetLanguage: targetLanguage,
            fingerprint: TranslationPlanner.fingerprint(of: lines),
            title: track.title,
            artist: track.artist
        )
        // A shared-pack entry that fits none of these lines (a pack in a
        // format this version reads wrongly, say) must not hide the song
        // from the system translation and the API.
        let candidates = allCandidates.filter { candidate in
            !TranslationIdentity.isSharedPack(candidate.identity)
                || TranslationPlanner.coveredLineCount(of: lines, in: candidate.translations) > 0
        }
        let preferred = identities.lazy.compactMap { identity in candidates.first { $0.identity == identity } }.first
        let chosen = exactly ? preferred : preferred
            ?? candidates.first { !TranslationIdentity.isSystem($0.identity) && !TranslationIdentity.isSharedPack($0.identity) }
            ?? candidates.first { TranslationIdentity.isSharedPack($0.identity) }
            ?? candidates.first
        guard let chosen else { return nil }
        return TranslationOutcome(
            document: TranslationPlanner.apply(chosen.translations, to: document),
            identity: chosen.identity,
            fromArchive: true
        )
    }
}

/// Shared prompt for explaining one line.
enum ExplanationPrompt {
    static func system(targetLanguage: String) -> String {
        let language = LanguageName.english(for: targetLanguage)
        return """
        You help a listener understand song lyrics. Answer in \(language).
        Explain the given line: what it means in this song, and any slang, idioms, wordplay or cultural references in it.
        Use two to five short sentences of plain text, without Markdown, lists or headings. Do not repeat the line. If the line is plain and has nothing special, give its meaning in one sentence.
        """
    }

    static func user(_ request: ExplanationRequest) -> String {
        """
        Song: \(request.title) — \(request.artist)
        Lines around it:
        \(request.context.joined(separator: "\n"))

        Explain this line: \(request.line)
        """
    }
}

/// Reads an engine's `cacheIdentity` back into words for the user.
public enum TranslationIdentity {
    /// Identity prefix for the static open-source shared translation pack.
    public static let sharedPack = "community:shared"

    /// macOS system translation, which costs nothing.
    public static func isSystem(_ identity: String) -> Bool {
        identity.hasPrefix("apple:")
    }

    /// Static community translation pack, matched offline at no cost.
    public static func isSharedPack(_ identity: String) -> Bool {
        withoutStyle(identity) == sharedPack
    }

    /// Canonical `cacheIdentity` for an entry from `SharedTranslationPack`.
    public static func sharedPackIdentity(style: String? = nil) -> String {
        guard let raw = style?.trimmingCharacters(in: .whitespacesAndNewlines),
              let parsed = TranslationStyle(rawValue: raw) else {
            return sharedPack
        }
        return sharedPack + parsed.identitySuffix
    }

    /// The translation style named in `identity`.
    public static func style(of identity: String) -> TranslationStyle {
        guard let tilde = identity.lastIndex(of: "~") else { return .natural }
        return TranslationStyle(rawValue: String(identity[identity.index(after: tilde)...])) ?? .natural
    }

    /// `identity` without its style.
    public static func withoutStyle(_ identity: String) -> String {
        guard let tilde = identity.lastIndex(of: "~"),
              TranslationStyle(rawValue: String(identity[identity.index(after: tilde)...])) != nil else { return identity }
        return String(identity[..<tilde])
    }

    /// The model name, or nil for system translation.
    public static func model(of identity: String) -> String? {
        let identity = withoutStyle(identity)
        if identity.hasPrefix("anthropic:") {
            return String(identity.dropFirst("anthropic:".count))
        }
        if identity.hasPrefix("openai:"), let bar = identity.lastIndex(of: "|") {
            return String(identity[identity.index(after: bar)...])
        }
        return nil
    }

    /// The service's name: Claude, DeepSeek, 通义千问, Gemini, 共享词库, 系统翻译 or
    /// the host of another compatible service.
    public static func serviceName(of identity: String) -> String {
        if isSystem(identity) { return "系统翻译" }
        if isSharedPack(identity) { return "共享词库" }
        if identity.hasPrefix("anthropic:") { return "Claude" }
        guard identity.hasPrefix("openai:") else { return identity }
        var base = String(identity.dropFirst("openai:".count))
        if let bar = base.lastIndex(of: "|") { base = String(base[..<bar]) }
        let host = URL(string: base)?.host ?? base
        if host.hasSuffix("deepseek.com") { return CompatibleProvider.deepSeek.name }
        if host.contains("dashscope") || host.hasSuffix("aliyuncs.com") { return CompatibleProvider.qwen.name }
        if host.hasSuffix("googleapis.com") { return CompatibleProvider.gemini.name }
        if host.hasSuffix("openai.com") { return CompatibleProvider.openAI.name }
        return host
    }

    /// "DeepSeek · deepseek-flash", "Claude · claude-haiku-5-5 · 诗意押韵",
    /// "共享词库", or "系统翻译".
    public static func displayName(of identity: String) -> String {
        let service = L10n.service(serviceName(of: identity))
        let style = style(of: identity)
        guard let model = model(of: identity), !model.isEmpty else {
            return style == .natural ? service : "\(service) · \(style.title)"
        }
        return style == .natural ? "\(service) · \(model)" : "\(service) · \(model) · \(style.title)"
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

    /// Lyrics a reader of `target` reads already, with the default rules:
    /// the detected language matches, or the target is Chinese and the
    /// lines are mostly Chinese characters, in either script.
    public static func isAlreadyReadable(lines: [String], detected: String?, target: String) -> Bool {
        skipReason(lines: lines, detected: detected, target: target, rules: .default) != nil
    }

    /// Why these lyrics are not translated, or nil to translate them.
    ///
    /// With a Chinese target, lines that are mostly Chinese characters count
    /// as Chinese even when the detector says Japanese or English, which
    /// happens with Cantonese and with songs that mix in English lines. The
    /// same script as the target is never translated; the other script
    /// (traditional for a simplified reader, often Cantonese) follows
    /// `rules.skipsOtherChineseScript`.
    public static func skipReason(
        lines: [String],
        detected: String?,
        target: String,
        rules: TranslationSkipRules
    ) -> TranslationSkip? {
        let targetBase = baseLanguage(target)
        if targetBase == "zh", ScriptProfile(lines).looksChinese || baseLanguage(detected ?? "") == "zh" {
            let lyricsScript = ChineseScript.of(lines, detected: detected)
            if lyricsScript == ChineseScript.of(target: target) { return .sameLanguage }
            return rules.skipsOtherChineseScript ? .otherChineseScript(lyricsScript) : nil
        }
        if isSameLanguage(detected, as: target) { return .sameLanguage }
        if let detected, rules.neverTranslate.contains(baseLanguage(detected)) {
            return .language(baseLanguage(detected))
        }
        return nil
    }

    public static func baseLanguage(_ code: String) -> String {
        String(code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
    }
}

/// Shared prompt so every model gets the same instructions.
enum TranslationPrompt {
    static func system(targetLanguage: String, style: TranslationStyle = .natural) -> String {
        let language = LanguageName.english(for: targetLanguage)
        return """
        You translate song lyrics for a lyrics display that shows each translated line under the original line.
        Translate every line into \(language). \(style.instruction) Keep lines short enough to sit under the original.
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

/// Counts writing systems in lyric lines, to tell Chinese from Japanese and
/// Korean, which the language detector can confuse on short or mixed text.
/// Which lyrics are left untranslated, besides those already in the
/// target language.
public struct TranslationSkipRules: Equatable, Sendable {
    /// For a simplified Chinese reader, skip traditional Chinese (and the
    /// other way round). On by default: most readers read both.
    public var skipsOtherChineseScript: Bool
    /// Base language codes never to translate, such as "en".
    public var neverTranslate: Set<String>

    public init(skipsOtherChineseScript: Bool = true, neverTranslate: Set<String> = []) {
        self.skipsOtherChineseScript = skipsOtherChineseScript
        self.neverTranslate = neverTranslate
    }

    public static let `default` = TranslationSkipRules()
}

public enum TranslationSkip: Equatable, Sendable {
    /// Already in the target language.
    case sameLanguage
    /// Chinese in the other script, skipped by the rules.
    case otherChineseScript(ChineseScript)
    /// A language the user chose never to translate.
    case language(String)
}

/// Simplified or traditional Chinese, told apart by common characters that
/// are written differently in the two.
public enum ChineseScript: Equatable, Sendable {
    case simplified
    case traditional

    static let traditionalOnly = Set("這個們來時說會對為過還愛與見無麼給讓從開關點長頭問題實發現樣經當應東車門書馬魚鳥電話學習認識記憶夢聲聽歡陽風飛雲淚戀幾邊離誰隨難處熱寫張臉嗎歲語覺親紅靜戲傷憂請讀錯號懷變遠勝負輕謝萬")
    static let simplifiedOnly = Set("这个们来时说会对为过还爱与见无么给让从开关点长头问题实发现样经当应东车门书马鱼鸟电话学习认识记忆梦声听欢阳风飞云泪恋几边离谁随难处热写张脸吗岁语觉亲红静戏伤忧请读错号怀变远胜负轻谢万")

    public static func of(_ lines: [String], detected: String?) -> ChineseScript {
        var traditional = 0
        var simplified = 0
        for line in lines {
            for character in line {
                if traditionalOnly.contains(character) { traditional += 1 }
                else if simplifiedOnly.contains(character) { simplified += 1 }
            }
        }
        if traditional != simplified { return traditional > simplified ? .traditional : .simplified }
        return detected.map(isTraditionalCode) == true ? .traditional : .simplified
    }

    public static func of(target: String) -> ChineseScript {
        isTraditionalCode(target) ? .traditional : .simplified
    }

    /// zh-Hant, zh-TW, zh-HK and zh-MO.
    static func isTraditionalCode(_ code: String) -> Bool {
        let parts = code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" })
        return parts.contains("hant") || parts.contains("tw") || parts.contains("hk") || parts.contains("mo")
    }
}

public struct ScriptProfile: Equatable, Sendable {
    /// Lines with letters of any script.
    public private(set) var lines = 0
    /// Lines with at least one Chinese character.
    public private(set) var hanLines = 0
    public private(set) var han = 0
    public private(set) var kana = 0
    public private(set) var hangul = 0

    public init(_ text: [String]) {
        for line in text {
            var letters = 0
            var lineHan = 0
            for scalar in line.unicodeScalars {
                switch scalar.value {
                case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D:
                    kana += 1
                    letters += 1
                case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF:
                    hangul += 1
                    letters += 1
                case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F:
                    han += 1
                    lineHan += 1
                    letters += 1
                default:
                    if scalar.properties.isAlphabetic { letters += 1 }
                }
            }
            guard letters > 0 else { continue }
            lines += 1
            if lineHan > 0 { hanLines += 1 }
        }
    }

    /// At least half the lines have Chinese characters, and kana and
    /// hangul are rare: Japanese and Korean lyrics use them on almost every
    /// line, while a Chinese song may borrow a word or two.
    public var looksChinese: Bool {
        lines > 0
            && hanLines * 2 >= lines
            && kana * 20 <= han
            && hangul * 20 <= han
    }
}
