import AppKit
import LyrisKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Loads lyrics for the playing track and keeps imported lyrics.
@MainActor
@Observable
final class LyricsController {
    enum State: Equatable {
        case idle
        case loading
        case loaded(LyricsDocument)
        case notFound
        case failed(String)
    }

    enum TranslationStatus: Equatable {
        case idle
        /// Automatic translation is off and nothing is stored for the song.
        case off
        /// The lyrics already carry a second language.
        case builtIn
        /// The lyrics are already in the target language.
        case notNeeded
        /// Working, with nothing on screen yet. Names the engine.
        case translating(String)
        /// Read from the archive at no cost. Names the engine that made it.
        case archived(String)
        /// A new translation, with a note when the chosen engine failed and
        /// another one stood in.
        case translated(String, note: String? = nil)
        /// `shown` is on screen while `by` makes a better one.
        case polishing(shown: String, by: String)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var track: Track?
    private(set) var translation: TranslationStatus = .idle
    /// Main language of the current lyrics, when detected.
    private(set) var lyricsLanguage: String?

    var document: LyricsDocument? {
        if case .loaded(let document) = state { return document }
        return nil
    }

    @ObservationIgnored private let service: LyricsService
    @ObservationIgnored let store: LyricsStore
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let usage: UsageTracker
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var translationTask: Task<Void, Never>?
    /// The lyrics as loaded, before translation.
    @ObservationIgnored private var original: LyricsDocument?

    init(directory: URL, userAgent: String, preferences: Preferences, usage: UsageTracker) {
        self.preferences = preferences
        self.usage = usage
        let folder = preferences.translationFolder
        store = LyricsStore(
            rootDirectory: directory,
            translationDirectory: folder.isEmpty ? nil : URL(fileURLWithPath: folder, isDirectory: true)
        )
        service = LyricsService(
            provider: LRCLIBProvider(userAgent: userAgent),
            store: store
        )
    }

    /// Follows the playing track. Results for a previous track are dropped.
    func trackDidChange(_ newTrack: Track?) {
        guard newTrack?.lyricsKey != track?.lyricsKey || newTrack?.id != track?.id else { return }
        track = newTrack
        load(refresh: false)
    }

    func retry() {
        load(refresh: true)
    }

    private func load(refresh: Bool) {
        task?.cancel()
        translationTask?.cancel()
        original = nil
        translation = .idle
        lyricsLanguage = nil
        guard let track else {
            state = .idle
            return
        }
        state = .loading
        let service = service
        task = Task {
            do {
                let result = try await service.lyrics(for: track, refresh: refresh)
                guard !Task.isCancelled, self.track == track else { return }
                switch result {
                case .found(let document):
                    state = .loaded(document)
                    original = document
                    translate(document, for: track, refresh: false, countsArchiveHit: true)
                case .notFound:
                    state = .notFound
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.track == track else { return }
                state = .failed(Self.message(for: error))
            }
        }
    }

    /// Fixed lyrics for rendering previews.
    func showPreview(_ document: LyricsDocument, for track: Track) {
        task?.cancel()
        translationTask?.cancel()
        self.track = track
        original = document
        state = .loaded(document)
        translation = .translated("预览")
    }

    // MARK: Translation

    /// Translates the current lyrics again, skipping the stored result.
    func retranslate() {
        guard let track, let original else { return }
        state = .loaded(original)
        translate(original, for: track, refresh: true)
    }

    /// Applies changed translation settings to the current lyrics. Stored
    /// translations are read again, so this costs nothing unless the new
    /// settings need a translation the archive does not have.
    func translationSettingsChanged() {
        guard let track, let original else { return }
        translate(original, for: track, refresh: false)
    }

    /// The target language changed: show the stored translation for the new
    /// language, or translate again.
    func targetLanguageChanged() {
        guard let track, let original else { return }
        state = .loaded(original)
        translate(original, for: track, refresh: false)
    }

    /// The archive moved to another folder: read the current song from it.
    func translationFolderChanged() {
        translationSettingsChanged()
    }

    /// Order of work, cheapest first:
    /// 1. The archive, from any engine. Nothing is paid twice.
    /// 2. System translation, free and quick, so a line shows at once.
    /// 3. The chosen API engine, which replaces the system translation.
    /// `refresh` (the user asked to translate again) skips the archive and
    /// runs even with automatic translation off.
    private func translate(_ document: LyricsDocument, for track: Track, refresh: Bool, countsArchiveHit: Bool = false) {
        translationTask?.cancel()
        if document.hasTranslation {
            translation = .builtIn
            return
        }
        guard TranslationPlanner.needsTranslation(document) else {
            translation = .idle
            return
        }
        let language = LanguageDetector.dominantLanguage(of: TranslationPlanner.sample(of: document))
        lyricsLanguage = language
        let target = preferences.translationTarget
        if TranslationTarget.isSameLanguage(language, as: target) {
            translation = .notNeeded
            return
        }
        let plan = translationPlan(sourceLanguage: language ?? "en")
        let enabled = preferences.translationEnabled || refresh
        let apiAllowed = enabled && !preferences.translationAPIPaused
        let systemFirst = preferences.translationTwoStage
        let store = store
        let usage = usage

        translationTask = Task {
            /// What is on screen so far, by engine name.
            var shown: String?

            if !refresh {
                let preferred = [plan.api?.translator.cacheIdentity, plan.system?.cacheIdentity].compactMap { $0 }
                if let hit = await TranslationArchive(store: store).lookup(
                    document,
                    for: track,
                    targetLanguage: target,
                    preferring: preferred
                ) {
                    guard self.isCurrent(track, document) else { return }
                    state = .loaded(hit.document)
                    let name = TranslationIdentity.displayName(of: hit.identity)
                    translation = .archived(name)
                    if countsArchiveHit { usage.recordArchiveHit() }
                    // Only a stored system translation is worth replacing,
                    // and only when an API engine is chosen and allowed.
                    guard apiAllowed, plan.api != nil, TranslationIdentity.isSystem(hit.identity) else { return }
                    shown = name
                }
            }
            guard self.isCurrent(track, document) else { return }
            guard enabled else {
                state = .loaded(document)
                translation = .off
                return
            }

            let apiWillRun = plan.api != nil && apiAllowed
            if shown == nil, let system = plan.system, !apiWillRun || systemFirst {
                translation = .translating("系统翻译")
                do {
                    let outcome = try await TranslationService(translator: system, store: store)
                        .translateWithDetails(document, for: track, targetLanguage: target, refresh: refresh)
                    guard self.isCurrent(track, document) else { return }
                    state = .loaded(outcome.document)
                    shown = "系统翻译"
                    if !apiWillRun {
                        translation = .translated("系统翻译")
                        return
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard self.isCurrent(track, document) else { return }
                    if !apiWillRun {
                        translation = .failed(Self.translationMessage(for: error))
                        return
                    }
                }
            }

            guard let api = plan.api, apiAllowed else {
                if shown == nil {
                    translation = .failed(plan.api == nil
                        ? "系统翻译需要 macOS 26 或更新版本，请在设置里选一种 API"
                        : "API 已暂停，这台 Mac 也用不了系统翻译")
                }
                return
            }
            if let shown {
                translation = .polishing(shown: shown, by: api.name)
            } else {
                translation = .translating(api.name)
            }
            do {
                let outcome = try await TranslationService(translator: api.translator, store: store)
                    .translateWithDetails(document, for: track, targetLanguage: target, refresh: refresh)
                guard self.isCurrent(track, document) else { return }
                withAnimation(.easeInOut(duration: 0.4)) {
                    state = .loaded(outcome.document)
                }
                let name = TranslationIdentity.displayName(of: outcome.identity)
                if outcome.fromArchive {
                    translation = .archived(name)
                } else {
                    translation = .translated(name)
                    usage.recordTranslation(identity: outcome.identity, usage: outcome.usage)
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.isCurrent(track, document) else { return }
                let note = "\(api.name)没成功：\(Self.translationMessage(for: error))"
                if let shown {
                    translation = .translated(shown, note: note)
                    return
                }
                // Nothing on screen yet: system translation stands in.
                guard let system = plan.system else {
                    translation = .failed(Self.translationMessage(for: error))
                    return
                }
                do {
                    let outcome = try await TranslationService(translator: system, store: store)
                        .translateWithDetails(document, for: track, targetLanguage: target, refresh: refresh)
                    guard self.isCurrent(track, document) else { return }
                    state = .loaded(outcome.document)
                    translation = .translated("系统翻译", note: note)
                } catch is CancellationError {
                    return
                } catch {
                    guard self.isCurrent(track, document) else { return }
                    translation = .failed(note)
                }
            }
        }
    }

    /// A translation result still belongs to what is playing.
    private func isCurrent(_ track: Track, _ document: LyricsDocument) -> Bool {
        !Task.isCancelled && self.track == track && original == document
    }

    private struct TranslationPlan {
        /// The chosen API engine; nil when system translation is chosen.
        var api: (name: String, translator: LyricsTranslator)?
        /// nil before macOS 26.
        var system: LyricsTranslator?
    }

    private func translationPlan(sourceLanguage: String) -> TranslationPlan {
        let system: LyricsTranslator? = SystemTranslator.isSupported ? SystemTranslator(sourceLanguage: sourceLanguage) : nil
        let engine = preferences.translationEngine
        guard let account = engine.keychainAccount else {
            return TranslationPlan(api: nil, system: system)
        }
        guard let key = KeychainStore.read(account) else {
            // Say that the key is missing; system translation still runs.
            return TranslationPlan(api: (engine.shortName, MissingKeyTranslator()), system: system)
        }
        let translator: LyricsTranslator
        if let provider = engine.compatibleProvider {
            translator = OpenAICompatibleTranslator(
                apiKey: key,
                model: preferences.model(for: engine),
                baseURL: preferences.baseURL(for: engine),
                provider: provider
            )
        } else {
            translator = AnthropicTranslator(apiKey: key, model: preferences.model(for: engine))
        }
        return TranslationPlan(api: (engine.shortName, translator), system: system)
    }

    static func translationMessage(for error: Error?) -> String {
        guard let error else { return "翻译失败" }
        if let translationError = error as? TranslationError {
            switch translationError {
            case .missingAPIKey: return "还没有填 API Key"
            case .unauthorized: return "API Key 无效或没有权限"
            case .rateLimited: return "翻译接口请求太频繁，稍后再试"
            case .server(let status, let message): return "翻译接口出错（\(status)）：\(message)"
            case .refused: return "模型拒绝翻译这首歌"
            case .truncated: return "译文太长被截断了"
            case .invalidResponse: return "翻译接口返回了看不懂的内容"
            case .countMismatch: return "译文行数对不上，已放弃这次翻译"
            case .unavailable(let reason): return reason
            }
        }
        if (error as? URLError)?.code == .notConnectedToInternet {
            return "没有网络连接"
        }
        return error.localizedDescription
    }

    // MARK: Imported lyrics

    func importLRC() {
        guard let track else { return }
        let panel = NSOpenPanel()
        panel.title = "为「\(track.title)」导入歌词"
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText, .plainText]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try Self.readText(at: url)
            let parsed = LRCParser.parse(text, source: LyricsDocument.manualSource)
            guard !parsed.lines.isEmpty else {
                state = .failed("这个文件里没有可用的歌词")
                return
            }
            let key = track.lyricsKey
            let store = store
            Task {
                do {
                    try await store.saveManualLyrics(text, for: key)
                    if self.track?.lyricsKey == key { load(refresh: false) }
                } catch {
                    state = .failed("保存失败：\(error.localizedDescription)")
                }
            }
        } catch {
            state = .failed("读取失败：\(error.localizedDescription)")
        }
    }

    func exportLRC() {
        guard let track, let document else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(track.artist) - \(track.title).lrc"
            .replacingOccurrences(of: "/", with: "／")
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? LRCParser.serialize(document).write(to: url, atomically: true, encoding: .utf8)
    }

    func removeImportedLyrics() {
        guard let track else { return }
        let key = track.lyricsKey
        let store = store
        Task {
            await store.removeManualLyrics(for: key)
            if self.track?.lyricsKey == key { load(refresh: false) }
        }
    }

    var isShowingImportedLyrics: Bool {
        document?.source == LyricsDocument.manualSource
    }

    // MARK: Helpers

    private static func readText(at url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if let text = String(data: data, encoding: .utf8) { return text }
        // Many Chinese LRC files are GB18030.
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        if let text = String(data: data, encoding: gb18030) { return text }
        if let text = String(data: data, encoding: .utf16) { return text }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }

    private static func message(for error: Error) -> String {
        if let providerError = error as? LyricsProviderError {
            switch providerError {
            case .server(let status) where status == 429:
                return "歌词服务太忙，稍后再试"
            case .server(let status):
                return "歌词服务暂时不可用（\(status)）"
            case .invalidResponse:
                return "歌词服务返回了无法识别的内容"
            }
        }
        if (error as? URLError)?.code == .notConnectedToInternet {
            return "没有网络连接"
        }
        return error.localizedDescription
    }
}

/// Stands in for an API engine whose key has not been saved yet.
private struct MissingKeyTranslator: LyricsTranslator {
    var cacheIdentity: String { "missing-key" }

    func translate(_ request: TranslationRequest) async throws -> [String] {
        throw TranslationError.missingAPIKey
    }
}
