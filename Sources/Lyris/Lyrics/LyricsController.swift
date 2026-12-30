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
        /// Not translated: already in the target language, or skipped by
        /// the rules in Settings.
        case notNeeded(TranslationSkip)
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

    /// What an API model said about one line, shown in the lyrics window.
    struct LineExplanation: Equatable {
        enum Phase: Equatable {
            case loading(String)
            /// `source` says where it came from and whether it cost anything.
            case done(text: String, source: String)
            case failed(String)
        }

        var lineID: Int
        var line: String
        var phase: Phase
    }

    private(set) var state: State = .idle
    private(set) var track: Track?
    private(set) var translation: TranslationStatus = .idle
    private(set) var explanation: LineExplanation?
    /// Main language of the current lyrics, when detected.
    private(set) var lyricsLanguage: String?

    var document: LyricsDocument? {
        if case .loaded(let document) = state { return document }
        return nil
    }

    /// The lyrics window's "搜 LRCLIB" sheet is open.
    var showsManualSearch = false

    @ObservationIgnored private let service: LyricsService
    @ObservationIgnored private let lrclib: LRCLIBProvider
    @ObservationIgnored private let kugou: KugouLyricsProvider
    @ObservationIgnored let store: LyricsStore
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let usage: UsageTracker
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var translationTask: Task<Void, Never>?
    @ObservationIgnored private var explanationTask: Task<Void, Never>?
    /// The lyrics as loaded, before translation.
    @ObservationIgnored private var original: LyricsDocument?

    init(
        directory: URL,
        userAgent: String,
        preferences: Preferences,
        usage: UsageTracker,
        aliasResolver: TrackAliasResolver? = nil
    ) {
        self.preferences = preferences
        self.usage = usage
        let folder = preferences.translationFolder
        store = LyricsStore(
            rootDirectory: directory,
            translationDirectory: folder.isEmpty ? nil : URL(fileURLWithPath: folder, isDirectory: true),
            groupByArtist: preferences.organizesArchiveByArtist
        )
        lrclib = LRCLIBProvider(userAgent: userAgent)
        let aliasAllowed: @Sendable () async -> Bool = {
            await MainActor.run { preferences.findsLyricsByOtherName }
        }
        let supplementalAllowed: @Sendable () async -> Bool = {
            await MainActor.run {
                PublicBuildPolicy.allowsSupplementalKugouLyrics && preferences.findsLyricsFromSupplementalSources
            }
        }
        kugou = KugouLyricsProvider(userAgent: userAgent, isAllowed: supplementalAllowed)
        let resolvedAliases = aliasResolver ?? ITunesAliasResolver(
            userAgent: userAgent,
            isAliasAllowed: aliasAllowed
        )
        service = LyricsService(
            provider: lrclib,
            store: store,
            aliases: SwitchedAliasResolver(resolver: resolvedAliases, isOn: aliasAllowed),
            supplemental: SwitchedLyricsProvider(provider: kugou, isOn: supplementalAllowed)
        )
    }

    /// Follows the playing track. Results for a previous track are dropped.
    func trackDidChange(_ newTrack: Track?) {
        guard newTrack?.editionStorageKey != track?.editionStorageKey
            || newTrack?.lyricsKey != track?.lyricsKey
            || newTrack?.id != track?.id
            || newTrack?.artist != track?.artist || newTrack?.title != track?.title else { return }
        track = newTrack
        load(refresh: false)
    }

    func retry() {
        load(refresh: true)
    }

    /// Looks again for a song that had no lyrics (or only unsynced plain text,
    /// or an unmarked instrumental hit), after a setting that widens the search
    /// was turned on.
    func retryIfNotFound() {
        switch state {
        case .notFound:
            retry()
        case .loaded(let document) where document.kind == .unsynced:
            retry()
        case .loaded(let document) where document.kind == .instrumental:
            if let track, !TextNormalizer.hasInstrumentalMarker(track.title) {
                retry()
            }
        default:
            break
        }
    }

    private func load(refresh: Bool) {
        task?.cancel()
        translationTask?.cancel()
        dismissExplanation()
        original = nil
        translation = .idle
        lyricsLanguage = nil
        guard let track else {
            state = .idle
            return
        }
        state = .loading
        let service = service
        let isAppleMusic = PlayerSource(trackID: track.id) == .appleMusic
        let isPreview = ProcessInfo.processInfo.environment["LYRIS_RENDER_PREVIEWS"] != nil
        task = Task {
            do {
                var embeddedLyrics: String?
                if isAppleMusic, !isPreview {
                    embeddedLyrics = await PlayerBridge(source: .appleMusic)
                        .readCurrentTrackLyrics(expectedTrackID: track.id)
                    guard !Task.isCancelled, self.track == track else { return }
                }
                let result = try await service.lyrics(
                    for: track,
                    embeddedLyrics: embeddedLyrics,
                    refresh: refresh
                )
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
    func showPreview(_ document: LyricsDocument, for track: Track, explanation: LineExplanation? = nil) {
        task?.cancel()
        translationTask?.cancel()
        self.explanation = explanation
        self.track = track
        original = document
        state = .loaded(document)
        translation = .translated(tr("预览", "Preview"))
    }

    /// "没有找到歌词", for rendering previews.
    func showPreviewNotFound(for track: Track) {
        task?.cancel()
        translationTask?.cancel()
        explanation = nil
        self.track = track
        original = nil
        state = .notFound
        translation = .idle
    }

    // MARK: Translation

    /// Translates the current lyrics again, skipping the stored result.
    /// True when the settings leave this song untranslated but it could be
    /// translated: "翻译这首" in the lyrics window.
    var canTranslateAnyway: Bool {
        if case .notNeeded(let reason) = translation, reason != .sameLanguage { return true }
        return false
    }

    var isTranslationForced: Bool {
        track.map { preferences.forcedTranslationSongs.contains($0.lyricsKey) } ?? false
    }

    /// Translates this song from now on, whatever the language rules say.
    func translateAnyway() {
        guard let track, let original else { return }
        var songs = preferences.forcedTranslationSongs.filter { $0 != track.lyricsKey }
        songs.append(track.lyricsKey)
        preferences.forcedTranslationSongs = Array(songs.suffix(500))
        state = .loaded(original)
        translate(original, for: track, refresh: false)
    }

    /// Back to the language rules for this song.
    func stopTranslatingAnyway() {
        guard let track, let original else { return }
        preferences.forcedTranslationSongs.removeAll { $0 == track.lyricsKey }
        state = .loaded(original)
        translate(original, for: track, refresh: false)
    }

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

    /// The model or the address of the chosen engine changed: a translation
    /// that failed, or fell back to another engine, is tried again.
    func retryTranslationIfFailed() {
        switch translation {
        case .failed, .translated(_, note: _?): translationSettingsChanged()
        default: break
        }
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

    /// The translation style changed. The current song is shown in the new
    /// style, from the archive when it is there; other songs keep whatever
    /// the archive has until they are translated again.
    func translationStyleChanged() {
        guard let track, let original else { return }
        state = .loaded(original)
        translate(original, for: track, refresh: false, exactEngine: true)
    }

    /// Order of work, cheapest first:
    /// 1. The archive, from any engine. Nothing is paid twice.
    /// 2. System translation, free and quick, so a line shows at once.
    /// 3. The chosen API engine, which replaces the system translation.
    /// `refresh` (the user asked to translate again) skips the archive and
    /// runs even with automatic translation off. `exactEngine` reads only
    /// the chosen engine's own archive, so a new style is not hidden by an
    /// old one.
    private func translate(
        _ document: LyricsDocument,
        for track: Track,
        refresh: Bool,
        countsArchiveHit: Bool = false,
        exactEngine: Bool = false
    ) {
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
        let lines = TranslationPlanner.uniqueLines(in: document)
        let forced = preferences.forcedTranslationSongs.contains(track.lyricsKey)
        if let reason = TranslationTarget.skipReason(lines: lines, detected: language, target: target, rules: preferences.translationSkipRules),
           !(forced && reason != .sameLanguage) {
            translation = .notNeeded(reason)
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
            var shownNote: String?
            let unsaved = tr("译文未存档，请检查存档文件夹", "Translation not saved. Check the archive folder.")

            if !refresh {
                let preferred = [plan.api?.translator.cacheIdentity].compactMap { $0 }
                let exact = exactEngine && plan.api != nil
                if let hit = await TranslationArchive(store: store).lookup(
                    document,
                    for: track,
                    targetLanguage: target,
                    preferring: exact ? Array(preferred.prefix(1)) : preferred,
                    exactly: exact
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
                translation = .translating(tr("系统翻译", "System translation"))
                do {
                    let outcome = try await TranslationService(translator: system, store: store)
                        .translateWithDetails(document, for: track, targetLanguage: target, refresh: refresh)
                    guard self.isCurrent(track, document) else { return }
                    state = .loaded(outcome.document)
                    shown = tr("系统翻译", "System translation")
                    shownNote = outcome.archiveSaveFailed ? unsaved : nil
                    if !apiWillRun {
                        translation = .translated(tr("系统翻译", "System translation"), note: shownNote)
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
                        ? tr("系统翻译需要 macOS 26 或更新版本，请在设置里选一种 API", "System translation needs macOS 26 or later. Choose an API engine in Settings")
                        : tr("API 已暂停，这台 Mac 也用不了系统翻译", "The API is paused, and this Mac cannot use system translation"))
                }
                return
            }
            if let shown {
                translation = .polishing(shown: shown, by: L10n.service(api.name))
            } else {
                translation = .translating(L10n.service(api.name))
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
                    translation = .translated(name, note: outcome.archiveSaveFailed ? unsaved : nil)
                    usage.recordTranslation(identity: outcome.identity, usage: outcome.usage)
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.isCurrent(track, document) else { return }
                let note = tr("\(api.name)没成功：\(Self.translationMessage(for: error))", "\(L10n.service(api.name)) failed: \(Self.translationMessage(for: error))")
                if let shown {
                    translation = .translated(shown, note: shownNote.map { $0 + " · " + note } ?? note)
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
                    translation = .translated(tr("系统翻译", "System translation"), note: outcome.archiveSaveFailed ? unsaved + " · " + note : note)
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
        guard engine.keychainAccount != nil else {
            return TranslationPlan(api: nil, system: system)
        }
        guard let translator: LyricsTranslator = apiTranslator() else {
            // Say that the key is missing; system translation still runs.
            return TranslationPlan(api: (engine.shortName, MissingKeyTranslator()), system: system)
        }
        return TranslationPlan(api: (engine.shortName, translator), system: system)
    }

    /// The chosen API engine with its saved key, or nil when system
    /// translation is chosen or the key is missing.
    private func apiTranslator() -> (LyricsTranslator & LyricsExplainer)? {
        let engine = preferences.translationEngine
        guard let account = engine.keychainAccount, let key = KeychainStore.read(account) else { return nil }
        let style = preferences.translationStyle
        if let provider = engine.compatibleProvider {
            return OpenAICompatibleTranslator(
                apiKey: key,
                model: preferences.model(for: engine),
                baseURL: preferences.baseURL(for: engine),
                provider: provider,
                style: style
            )
        }
        return AnthropicTranslator(apiKey: key, model: preferences.model(for: engine), style: style)
    }

    // MARK: Explaining a line

    /// Why lines cannot be explained, or nil when an API engine is chosen.
    /// Cheap: menus read it on every redraw, so it does not touch the
    /// Keychain; a missing key shows when the user asks.
    var explanationUnavailableReason: String? {
        preferences.translationEngine.keychainAccount == nil
            ? tr("解释要用 API 引擎，系统翻译做不了。在设置的「翻译」里选一个 API", "Explanations need an API engine; system translation cannot do them. Choose an API in Settings › Translation")
            : nil
    }

    /// Asks the chosen API model what `line` means. Reads the archive first,
    /// so a line is paid for once; while the API is paused only the archive
    /// is read.
    func explain(_ line: LyricLine) {
        guard let track, let document, !line.isInterlude else { return }
        explanationTask?.cancel()
        let engine = preferences.translationEngine
        guard let explainer = apiTranslator() else {
            let reason = explanationUnavailableReason ?? tr("还没有填\(engine.shortName)的 API Key", "No API key for \(engine.shortName) yet")
            explanation = LineExplanation(lineID: line.id, line: line.text, phase: .failed(reason))
            return
        }
        let lines = document.lines.filter { !$0.isInterlude }
        let position = lines.firstIndex { $0.id == line.id } ?? 0
        let context = lines[max(0, position - 2)..<min(lines.count, position + 3)].map(\.text)
        let request = ExplanationRequest(
            line: line.text,
            context: context,
            title: track.title,
            artist: track.artist,
            targetLanguage: preferences.translationTarget
        )
        let service = ExplanationService(explainer: explainer, store: store)
        let paused = preferences.translationAPIPaused
        let key = track.lyricsKey
        let usage = usage
        explanation = LineExplanation(lineID: line.id, line: line.text, phase: .loading(tr("\(engine.shortName)正在看这一句…", "\(engine.shortName) is reading this line…")))
        explanationTask = Task {
            let result: Explanation
            do {
                if paused {
                    guard let stored = await service.archived(request, lyricsKey: key) else {
                        guard !Task.isCancelled, self.explanation?.lineID == line.id else { return }
                        explanation?.phase = .failed(tr("API 已暂停，这一句还没有存档的解释", "The API is paused, and this line has no archived explanation yet"))
                        return
                    }
                    result = stored
                } else {
                    result = try await service.explain(request, lyricsKey: key)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.explanation?.lineID == line.id else { return }
                explanation?.phase = .failed(Self.translationMessage(for: error))
                return
            }
            // Paid for even if the user has moved on, so count it first.
            if !result.fromArchive {
                usage.recordExplanation(identity: result.identity, usage: result.usage)
            }
            guard !Task.isCancelled, self.track?.lyricsKey == key, self.explanation?.lineID == line.id else { return }
            let name = TranslationIdentity.displayName(of: result.identity)
            explanation?.phase = .done(
                text: result.text,
                source: result.fromArchive ? tr("本地存档（0 消耗）· \(name)", "Local archive (no cost) · \(name)") : tr("\(name) · 新解释", "\(name) · new explanation")
            )
        }
    }

    func dismissExplanation() {
        explanationTask?.cancel()
        explanationTask = nil
        explanation = nil
    }

    static func translationMessage(for error: Error?) -> String {
        guard let error else { return tr("翻译失败", "Translation failed") }
        if let translationError = error as? TranslationError {
            switch translationError {
            case .missingAPIKey: return tr("还没有填 API Key", "No API key yet")
            case .unauthorized: return tr("API Key 无效或没有权限", "The API key is invalid or lacks permission")
            case .rateLimited: return tr("翻译接口请求太频繁，稍后再试", "Too many requests to the translation API. Try again later")
            case .server(let status, let message): return tr("翻译接口出错（\(status)）：\(message)", "The translation API returned an error (\(status)): \(message)")
            case .refused: return tr("模型拒绝翻译这首歌", "The model declined to translate this song")
            case .truncated: return tr("译文太长被截断了", "The translation was too long and got cut off")
            case .invalidResponse: return tr("翻译接口返回了看不懂的内容", "The translation API returned something unreadable")
            case .countMismatch: return tr("译文行数对不上，已放弃这次翻译", "The translated line count did not match, so this translation was dropped")
            case .unavailable(let reason): return reason
            }
        }
        if (error as? URLError)?.code == .notConnectedToInternet {
            return tr("没有网络连接", "No network connection")
        }
        return error.localizedDescription
    }

    // MARK: Imported lyrics

    func importLRC() {
        guard let track else { return }
        let panel = NSOpenPanel()
        panel.title = tr("为「\(track.title)」导入歌词", "Import lyrics for “\(track.title)”")
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText, .plainText]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try Self.readText(at: url)
            let parsed = LRCParser.parse(text, source: LyricsDocument.manualSource)
            guard !parsed.lines.isEmpty else {
                state = .failed(tr("这个文件里没有可用的歌词", "This file has no usable lyrics"))
                return
            }
            let targetTrack = track
            let key = targetTrack.editionStorageKey
            let store = store
            Task {
                do {
                    guard self.track == targetTrack else { return }
                    try await store.saveManualLyrics(text, for: key, title: targetTrack.title, artist: targetTrack.artist)
                    if self.track == targetTrack {
                        load(refresh: false)
                    }
                } catch {
                    if self.track == targetTrack {
                        state = .failed(tr("保存失败：\(error.localizedDescription)", "Could not save: \(error.localizedDescription)"))
                    }
                }
            }
        } catch {
            state = .failed(tr("读取失败：\(error.localizedDescription)", "Could not read: \(error.localizedDescription)"))
        }
    }

    /// Whether the user may opt into the supplemental catalogue in manual search.
    var canUseSupplementalManualSearch: Bool {
        PublicBuildPolicy.allowsSupplementalKugouLyrics && preferences.findsLyricsFromSupplementalSources
    }

    /// Searches LRCLIB for words typed by hand, ranking closest hits for `targetTrack`.
    /// Free-text input is sent ONLY to LRCLIB unless the user explicitly opts in
    /// to an enabled, policy-allowed supplemental source (`includeSupplemental`).
    func searchLRCLIB(
        _ text: String,
        for targetTrack: Track? = nil,
        includeSupplemental: Bool = false
    ) async throws -> [LyricsSearchHit] {
        let rankingTrack = targetTrack ?? track
        let useSupplemental = includeSupplemental
            && PublicBuildPolicy.allowsSupplementalKugouLyrics
            && preferences.findsLyricsFromSupplementalSources
        let lrclib = lrclib
        let kugou = kugou
        guard useSupplemental else {
            let hits = try await lrclib.hits(matching: text)
            guard let rankingTrack else { return hits }
            return LyricsSearchHit.ranked(hits, for: rankingTrack)
        }
        async let primaryTask: Result<[LyricsSearchHit], Error> = {
            do { return .success(try await lrclib.hits(matching: text)) }
            catch { return .failure(error) }
        }()
        async let supplementalTask: Result<[LyricsSearchHit], Error> = {
            do { return .success(try await kugou.hits(matching: text)) }
            catch { return .failure(error) }
        }()
        let primary = await primaryTask
        let extra = await supplementalTask
        try Task.checkCancellation()
        let supplementalStillAllowed = PublicBuildPolicy.allowsSupplementalKugouLyrics
            && preferences.findsLyricsFromSupplementalSources
        let combined: [LyricsSearchHit]
        switch (primary, extra) {
        case (.success(let a), .success(let b)):
            combined = supplementalStillAllowed ? (a + b) : a
        case (.success(let a), .failure(let err)):
            if a.isEmpty, supplementalStillAllowed, !(err is CancellationError) {
                throw err
            }
            combined = a
        case (.failure(let err), .success(let b)):
            if !supplementalStillAllowed || b.isEmpty { throw err }
            combined = b
        case (.failure(let err), .failure):
            throw err
        }
        guard let rankingTrack else { return combined }
        return LyricsSearchHit.ranked(combined, for: rankingTrack)
    }

    /// Keeps a picked search result as the locked song's lyrics, refusing to
    /// overwrite another song if playback changed while the sheet was open.
    @discardableResult
    func useLyrics(_ hit: LyricsSearchHit, for expectedTrack: Track? = nil) -> Bool {
        guard let current = track else { return false }
        if let expectedTrack {
            guard current == expectedTrack else {
                return false
            }
        }
        let targetTrack = expectedTrack ?? current
        let key = targetTrack.editionStorageKey
        let store = store
        Task {
            do {
                guard self.track == targetTrack else { return }
                try await store.saveManualLyrics(hit.lrc, for: key, title: targetTrack.title, artist: targetTrack.artist)
                if self.track == targetTrack {
                    load(refresh: false)
                }
            } catch {
                if self.track == targetTrack {
                    state = .failed(tr("保存失败：\(error.localizedDescription)", "Could not save: \(error.localizedDescription)"))
                }
            }
        }
        return true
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

    func removeImportedLyrics(for target: Track, displaying selected: LyricsDocument) {
        guard track == target, selected.canRemoveManualLyrics else { return }
        let store = store
        Task {
            guard self.track == target else { return }
            let removed = await store.removeManualLyrics(for: target, displaying: selected)
            guard self.track == target else { return }
            if removed {
                load(refresh: false)
            } else {
                state = .failed(tr("无法安全移除这份歌词，请重新载入后再试。", "Could not safely remove these lyrics. Reload and try again."))
            }
        }
    }

    var isShowingImportedLyrics: Bool {
        document?.canRemoveManualLyrics == true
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

    static func message(for error: Error) -> String {
        if let providerError = error as? LyricsProviderError {
            switch providerError {
            case .server(let status) where status == 429:
                return tr("歌词服务太忙，稍后再试", "The lyrics service is busy. Try again later")
            case .server(let status):
                return tr("歌词服务暂时不可用（\(status)）", "The lyrics service is temporarily unavailable (\(status))")
            case .invalidResponse:
                return tr("歌词服务返回了无法识别的内容", "The lyrics service returned something unrecognizable")
            }
        }
        if (error as? URLError)?.code == .notConnectedToInternet {
            return tr("没有网络连接", "No network connection")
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

/// The other-name lookup, asked only while its setting is on.
private struct SwitchedAliasResolver: TrackAliasResolver {
    let resolver: TrackAliasResolver
    let isOn: @Sendable () async -> Bool

    init(resolver: TrackAliasResolver, isOn: @escaping @Sendable () async -> Bool) {
        self.resolver = resolver
        self.isOn = isOn
    }

    func isEnabled() async -> Bool {
        await isOn()
    }

    func alias(for track: Track) async throws -> TrackAlias? {
        guard await isOn() else { return nil }
        return try await resolver.alias(for: track)
    }

    func aliases(for track: Track) async throws -> [TrackAlias] {
        guard await isOn() else { return [] }
        return try await resolver.aliases(for: track)
    }
}

/// The supplemental lyric lookup, asked only while its setting is on.
private struct SwitchedLyricsProvider: LyricsProvider {
    let provider: LyricsProvider
    let isOn: @Sendable () async -> Bool

    init(provider: LyricsProvider, isOn: @escaping @Sendable () async -> Bool) {
        self.provider = provider
        self.isOn = isOn
    }

    func isEnabled() async -> Bool {
        await isOn()
    }

    func lyrics(for track: Track) async throws -> LyricsLookupResult {
        guard await isOn() else { return .notFound }
        let result = try await provider.lyrics(for: track)
        guard await isOn() else { return .notFound }
        return result
    }
}
