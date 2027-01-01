@preconcurrency import AVFoundation
import CoreMedia
import LyrisKit
import Observation
@preconcurrency import Speech
import os

/// One explicit click, one local player PID, one bounded ≤20 s capture held
/// only in a single-owner `ErasablePCMBuffer` (never written to disk, wiped in
/// place with `memset_s` immediately after DSP/recognition or cancellation),
/// then replayed sequentially (one language at a time) so offline recognizers
/// never starve each other with concurrent `error 1110` failures.
///
/// On macOS 26+, installed `SpeechTranscriber` locales are preferred (strictly
/// restricted to `SpeechTranscriber.installedLocales`, never calling
/// `AssetInventory.assetInstallationRequest`) with local lyric contextual
/// biasing and strictly tiered multi-alternative matching. On macOS 14.2–15
/// (or for locales unavailable in `SpeechTranscriber`), Lyris falls back cleanly
/// to on-device `SFSpeechRecognizer`.
@MainActor
@Observable
final class LyricListener {
    enum State: Equatable {
        case idle
        case authorizing
        case listening(secondsLeft: Int, activeLanguages: [String], skippedLanguages: [String])
        case recognizing(currentLanguage: String, index: Int, total: Int, skippedLanguages: [String])
        case finishing
        case matched(LyricAlignment.Selection)
        case ambiguous([LyricAlignment.Selection], activeLanguages: [String], skippedLanguages: [String])
        case failed(String)
    }

    private(set) var state = State.idle
    var isBusy: Bool {
        switch state {
        case .authorizing, .listening, .recognizing, .finishing: true
        default: false
        }
    }

    private enum OfflineEngine: Sendable {
        case transcriber(Locale)
        case legacy(String)
    }

    private struct RecognitionResult: Sendable {
        /// Preserves exact hypothesis tiers: index 0 is ALWAYS primary (may be empty),
        /// index 1 is alternative 1, index 2 is alternative 2. Never compacts or splices.
        let tiers: [[LyricAlignment.Heard]]
        let errored: Bool
    }

    @ObservationIgnored private let tap = PlayerAudioTap()
    @ObservationIgnored private var captureBuffer: LyricAudioCaptureBuffer?
    @ObservationIgnored private var activeAudioBuffers: [ErasablePCMBuffer] = []
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var attempt = UUID()

    func cancel() {
        attempt = UUID()
        runTask?.cancel()
        runTask = nil
        tap.stop()
        captureBuffer?.clear()
        captureBuffer = nil
        for buffer in activeAudioBuffers {
            buffer.erase()
        }
        activeAudioBuffers.removeAll(keepingCapacity: false)
        state = .idle
    }

    private func finish(_ result: State) {
        cancel()
        state = result
    }

    func start(model: AppModel, track: Track, generation: UInt, documents: [LyricsDocument]) {
        cancel()
        guard #available(macOS 14.2, *) else {
            state = .failed(tr("听歌对齐需要 macOS 14.2 或更新版本。", "Listen & Align requires macOS 14.2 or later."))
            return
        }
        let source = model.player.source
        guard !documents.isEmpty, documents.allSatisfy({ $0.kind == .synced }), !track.isSpotifyNonMusic,
              model.isPlayingTrack(track, generation: generation), model.player.isPlaying,
              let pid = model.player.processForAlignment() else {
            state = .failed(tr("请在有人声时播放这首歌。", "Play a vocal section of this song."))
            return
        }
        state = .authorizing
        let token = attempt
        let valid: @MainActor @Sendable () -> Bool = {
            model.isPlayingTrack(track, generation: generation)
                && model.player.isPlaying && model.player.source == source
                && model.player.processForAlignment() == pid
        }
        runTask = Task { @MainActor [weak self] in
            guard let self, token == self.attempt, !Task.isCancelled else { return }
            await self.runPipeline(pid: pid, player: model.player, documents: documents, token: token, valid: valid)
        }
    }

    private static var playbackChanged: String {
        tr("播放已中断或进度改变，请重新对齐。", "Playback changed or skipped. Align again.")
    }

    private static var unavailable: String {
        tr("没读到播放器声音，可能受保护或未授权。可点一句对齐。", "No player audio. It may be protected or access was denied. Tap a line instead.")
    }

    private static var permissionSettling: String {
        tr("尚未收到播放器音频，请先确认系统权限与播放状态后再点一次对齐。", "No player audio arrived yet. Confirm system permission and playback, then click Align again.")
    }

    private static var mutedOrProtected: String {
        tr("当前播放器音量为零（静音）或音频受保护，请调大音量后重试，或点一句对齐。", "Player audio is muted (zero volume) or protected. Raise volume and retry, or tap a line.")
    }

    private func runPipeline(
        pid: pid_t,
        player: PlayerController,
        documents: [LyricsDocument],
        token: UUID,
        valid: @escaping @MainActor @Sendable () -> Bool
    ) async {
        guard valid() else { finish(.failed(Self.playbackChanged)); return }

        // 1. Discover installed offline engines (strictly on-device, zero downloads).
        let languages = documents.map { LanguageDetector.dominantLanguage(of: TranslationPlanner.sample(of: $0)) }
        guard let plan = await Self.buildOfflinePlan(for: languages) else {
            guard token == attempt, !Task.isCancelled else { return }
            finish(.failed(tr(
                "读取离线语言超时，请稍后重试或点一句对齐。",
                "Checking offline languages timed out. Try again later or tap a line to align."
            )))
            return
        }
        guard token == attempt, !Task.isCancelled else { return }
        guard valid() else { finish(.failed(Self.playbackChanged)); return }

        let skippedNames = plan.skipped.map(LyricAlignment.languageDisplayName)
        guard !plan.selected.isEmpty else {
            let msg: String
            if skippedNames.isEmpty {
                msg = tr("没有可用的离线识别语言，可点一句对齐。", "No supported offline language. Tap a line instead.")
            } else {
                let list = Self.joinNames(skippedNames)
                msg = tr("本机未安装\(list)离线语音模型，可点一句对齐。", "Offline speech models for \(list) are not installed on this Mac. Tap a line instead.")
            }
            finish(.failed(msg))
            return
        }

        // 2. Request legacy Speech permission only if any selected slot uses SFSpeechRecognizer.
        let needsLegacyAuth = plan.selected.contains {
            if case .legacy = $0.engine { return true }
            return false
        }
        var promptedForSpeechAuth = false
        if needsLegacyAuth {
            let status = await Self.legacyAuthorizationStatus()
            guard token == attempt, !Task.isCancelled else { return }
            guard valid() else { finish(.failed(Self.playbackChanged)); return }
            if status == .notDetermined {
                promptedForSpeechAuth = true
                let granted = await Self.requestLegacySpeechAuthorization()
                guard token == attempt, !Task.isCancelled else { return }
                guard granted else {
                    finish(.failed(tr("未获语音识别权限，可以点一句对齐。", "Speech permission unavailable. Tap a line instead.")))
                    return
                }
            } else if status != .authorized {
                finish(.failed(tr("未获语音识别权限，可以点一句对齐。", "Speech permission unavailable. Tap a line instead.")))
                return
            }
            guard valid() else { finish(.failed(Self.playbackChanged)); return }
        }

        // 3. Single bounded capture (≤20 s) into RAM only.
        let bufferStore = LyricAudioCaptureBuffer()
        captureBuffer = bufferStore
        let tapOpenStarted = ProcessInfo.processInfo.systemUptime
        do {
            try await tap.start(pid: pid) { buffer, time in
                bufferStore.receive(buffer, at: time)
            }
        } catch {
            guard token == attempt, !Task.isCancelled else { return }
            let elapsedOpen = ProcessInfo.processInfo.systemUptime - tapOpenStarted
            if promptedForSpeechAuth || elapsedOpen >= 1.5 {
                finish(.failed(Self.permissionSettling))
            } else {
                finish(.failed(Self.unavailable))
            }
            return
        }
        guard token == attempt, !Task.isCancelled else { return }
        guard valid() else { finish(.failed(Self.playbackChanged)); return }

        let tapOpenDuration = ProcessInfo.processInfo.systemUptime - tapOpenStarted
        let hadPermissionDelay = promptedForSpeechAuth || tapOpenDuration >= 1.5
        let started = ProcessInfo.processInfo.systemUptime
        let origin = started - player.position()
        let continuous: @MainActor @Sendable () -> Bool = {
            valid() && abs(player.position() - (ProcessInfo.processInfo.systemUptime - origin)) <= 0.55
        }
        let activeNames = plan.selected.map { LyricAlignment.languageDisplayName(for: $0.base) }
        state = .listening(
            secondsLeft: Int(LyricAudioCaptureBuffer.limit),
            activeLanguages: activeNames,
            skippedLanguages: skippedNames
        )

        while !Task.isCancelled {
            guard token == attempt else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let sample = bufferStore.sample
            guard continuous(), !sample.interrupted else {
                finish(.failed(Self.playbackChanged))
                return
            }
            if elapsed >= 6 {
                if sample.receivedFrames == 0 {
                    finish(.failed(hadPermissionDelay ? Self.permissionSettling : Self.unavailable))
                    return
                }
                if !sample.audible {
                    finish(.failed(Self.mutedOrProtected))
                    return
                }
            }
            if elapsed >= LyricAudioCaptureBuffer.limit {
                break
            }
            let remaining = max(1, Int(ceil(LyricAudioCaptureBuffer.limit - elapsed)))
            let nextState = State.listening(
                secondsLeft: remaining,
                activeLanguages: activeNames,
                skippedLanguages: skippedNames
            )
            if state != nextState { state = nextState }
            try? await Task.sleep(for: .milliseconds(200))
        }

        guard token == attempt, !Task.isCancelled else { return }
        tap.stop()
        let (sample, rawBuffer) = bufferStore.takeCapture()
        captureBuffer = nil
        if let rawBuffer {
            activeAudioBuffers.append(rawBuffer)
        }
        defer { rawBuffer?.erase() }

        guard continuous(), !sample.interrupted else {
            finish(.failed(Self.playbackChanged))
            return
        }
        if sample.receivedFrames == 0 {
            finish(.failed(hadPermissionDelay ? Self.permissionSettling : Self.unavailable))
            return
        }
        guard sample.audible, let rawBuffer, !rawBuffer.isEmpty, sample.seconds > 0 else {
            finish(.failed(Self.mutedOrProtected))
            return
        }

        // 4. Vocal conditioning (vDSP bandpass + active-frame AGC) into a new
        // erasable buffer; wipe the original capture buffer in place immediately.
        state = .finishing
        let clipStart = (sample.start ?? origin) - origin
        let clipLength = sample.seconds
        let phrases = LyricAlignment.contextualPhrases(for: documents, around: max(0, clipStart))

        let enhancedBuffer = await Task.detached(priority: .userInitiated) {
            defer { rawBuffer.erase() }
            return LyricAudioProcessor.enhanceForVocals(rawBuffer)
        }.value
        defer { enhancedBuffer.erase() }

        guard token == attempt, !Task.isCancelled else { return }
        activeAudioBuffers.append(enhancedBuffer)
        guard continuous() else { finish(.failed(Self.playbackChanged)); return }

        // 5. Sequential one-language-at-a-time offline replay (eliminates concurrent error 1110).
        var languageRuns: [[[LyricAlignment.Heard]]] = []
        var completedNames: [String] = []
        var erroredNames: [String] = []

        for (index, item) in plan.selected.enumerated() {
            guard token == attempt, !Task.isCancelled else { return }
            guard continuous() else { finish(.failed(Self.playbackChanged)); return }
            let displayName = LyricAlignment.languageDisplayName(for: item.base)
            state = .recognizing(
                currentLanguage: displayName,
                index: index + 1,
                total: plan.selected.count,
                skippedLanguages: skippedNames
            )

            let result = await Self.recognizeSingleLanguage(
                engine: item.engine,
                pcmBuffer: enhancedBuffer,
                phrases: phrases,
                clipStart: clipStart,
                clipLength: clipLength,
                timeoutSeconds: 12
            )
            guard token == attempt, !Task.isCancelled else { return }
            if result.errored {
                erroredNames.append(displayName)
            } else {
                completedNames.append(displayName)
                if result.tiers.contains(where: { !$0.isEmpty }) {
                    languageRuns.append(result.tiers)
                }
            }
        }

        // Wipe the enhanced PCM buffer in place immediately after all recognizers complete.
        enhancedBuffer.erase()

        guard token == attempt, !Task.isCancelled else { return }
        guard continuous() else { finish(.failed(Self.playbackChanged)); return }

        // 6. Evaluate strictly tiered hypotheses without auto-selecting ties or overriding conflicts.
        state = .finishing
        let runsSnapshot = languageRuns
        let outcome = await Task.detached(priority: .userInitiated) {
            LyricAlignment.evaluateRanked(in: documents, runs: runsSnapshot)
        }.value

        guard token == attempt, !Task.isCancelled else { return }
        guard continuous() else { finish(.failed(Self.playbackChanged)); return }

        switch outcome {
        case .matched(let selection):
            finish(.matched(selection))
        case .ambiguous(let selections):
            finish(.ambiguous(selections, activeLanguages: completedNames, skippedLanguages: skippedNames))
        case .noMatch:
            finish(.failed(Self.noMatchMessage(
                completed: completedNames,
                errored: erroredNames,
                skipped: skippedNames
            )))
        }
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private nonisolated static func installedLanguages() async -> [Locale]? {
        // The system query may ignore cancellation. The waiter must not keep
        // the player or the selected lyrics alive while waiting for a reply.
        let (values, result) = AsyncStream<[Locale]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let lookup = Task {
            guard !Task.isCancelled else { return }
            let installed = await SpeechTranscriber.installedLocales
            guard !Task.isCancelled else { return }
            result.yield(installed)
            result.finish()
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { result.finish() }
        }
        defer {
            lookup.cancel()
            timeout.cancel()
            result.finish()
        }
        var iterator = values.makeAsyncIterator()
        return await iterator.next()
    }
    #endif

    private final class PlanGate: @unchecked Sendable {
        private struct State {
            var finished = false
            var continuation: CheckedContinuation<LyricAlignment.LanguagePlan<OfflineEngine>?, Never>?
        }
        private let lock = OSAllocatedUnfairLock(uncheckedState: State())

        var isFinished: Bool {
            lock.withLockUnchecked { $0.finished }
        }

        func install(_ continuation: CheckedContinuation<LyricAlignment.LanguagePlan<OfflineEngine>?, Never>) -> Bool {
            let immediate = lock.withLockUnchecked { state -> Bool in
                if state.finished { return true }
                state.continuation = continuation
                return false
            }
            if immediate {
                continuation.resume(returning: nil)
                return false
            }
            return true
        }

        func finish(_ plan: LyricAlignment.LanguagePlan<OfflineEngine>?) {
            let continuation = lock.withLockUnchecked { state -> CheckedContinuation<LyricAlignment.LanguagePlan<OfflineEngine>?, Never>? in
                guard !state.finished else { return nil }
                state.finished = true
                let cont = state.continuation
                state.continuation = nil
                return cont
            }
            continuation?.resume(returning: plan)
        }
    }

    private nonisolated static func buildOfflinePlan(for languages: [String?]) async -> LyricAlignment.LanguagePlan<OfflineEngine>? {
        var installedTranscriberLocales: [Locale] = []
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), SpeechTranscriber.isAvailable {
            guard let locales = await installedLanguages(), !Task.isCancelled else { return nil }
            installedTranscriberLocales = locales
        }
        #endif
        guard !Task.isCancelled else { return nil }
        let snapshotLocales = installedTranscriberLocales
        let gate = PlanGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<LyricAlignment.LanguagePlan<OfflineEngine>?, Never>) in
                guard gate.install(continuation) else { return }
                // Keep synchronous `SFSpeechRecognizer` availability checks off
                // `@MainActor` so a slow OS speech service never stalls Stop.
                DispatchQueue.global(qos: .userInitiated).async {
                    guard !gate.isFinished else { return }
                    let plan = LyricAlignment.offlinePlan(for: languages) { identifier -> OfflineEngine? in
                        guard !gate.isFinished else { return nil }
                        #if compiler(>=6.2)
                        if #available(macOS 26.0, *), !snapshotLocales.isEmpty {
                            let want = Locale(identifier: identifier)
                            if let exact = snapshotLocales.first(where: {
                                $0.language.languageCode == want.language.languageCode && $0.region == want.region
                            }) {
                                return .transcriber(exact)
                            }
                            // For Chinese, `offlinePlan` already orders `zh-CN` and `zh-TW`
                            // explicitly; avoid matching Cantonese (`zh-HK`) ahead of the
                            // other Mandarin variant via a loose same-language fallback.
                            if want.language.languageCode != .chinese,
                               let sameLang = snapshotLocales.first(where: {
                                   $0.language.languageCode == want.language.languageCode
                               }) {
                                return .transcriber(sameLang)
                            }
                        }
                        #endif
                        let locale = Locale(identifier: identifier)
                        guard let engine = SFSpeechRecognizer(locale: locale),
                              engine.isAvailable,
                              engine.locale.language.languageCode == locale.language.languageCode,
                              engine.supportsOnDeviceRecognition else { return nil }
                        return .legacy(identifier)
                    }
                    gate.finish(plan)
                }
            }
        } onCancel: {
            gate.finish(nil)
        }
    }

    private enum LegacyAuthorizationState: Sendable {
        case notDetermined
        case authorized
        case denied
    }

    private final class LegacyAuthStatusGate: @unchecked Sendable {
        private struct State {
            var continuation: CheckedContinuation<LegacyAuthorizationState, Never>?
            var finished = false
        }
        private let lock = OSAllocatedUnfairLock(uncheckedState: State())

        func install(_ continuation: CheckedContinuation<LegacyAuthorizationState, Never>) -> Bool {
            let immediate = lock.withLockUnchecked { state -> Bool in
                if state.finished { return true }
                state.continuation = continuation
                return false
            }
            if immediate {
                continuation.resume(returning: .denied)
                return false
            }
            return true
        }

        func finish(_ status: LegacyAuthorizationState) {
            let continuation = lock.withLockUnchecked { state -> CheckedContinuation<LegacyAuthorizationState, Never>? in
                guard !state.finished else { return nil }
                state.finished = true
                let cont = state.continuation
                state.continuation = nil
                return cont
            }
            continuation?.resume(returning: status)
        }
    }

    private nonisolated static func legacyAuthorizationStatus() async -> LegacyAuthorizationState {
        guard !Task.isCancelled else { return .denied }
        let gate = LegacyAuthStatusGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<LegacyAuthorizationState, Never>) in
                guard gate.install(continuation) else { return }
                // Keep synchronous `SFSpeechRecognizer.authorizationStatus()` off
                // `@MainActor` so a slow speech service never blocks Stop.
                DispatchQueue.global(qos: .userInitiated).async {
                    switch SFSpeechRecognizer.authorizationStatus() {
                    case .notDetermined: gate.finish(.notDetermined)
                    case .authorized: gate.finish(.authorized)
                    default: gate.finish(.denied)
                    }
                }
            }
        } onCancel: {
            gate.finish(.denied)
        }
    }

    private final class LegacyAuthGate: @unchecked Sendable {
        private struct State {
            var finished = false
            var continuation: CheckedContinuation<Bool, Never>?
        }
        private let lock = OSAllocatedUnfairLock(uncheckedState: State())

        func install(_ continuation: CheckedContinuation<Bool, Never>) -> Bool {
            let immediate = lock.withLockUnchecked { state -> Bool in
                if state.finished { return true }
                state.continuation = continuation
                return false
            }
            if immediate {
                continuation.resume(returning: false)
                return false
            }
            return true
        }

        func finish(_ granted: Bool) {
            let continuation = lock.withLockUnchecked { state -> CheckedContinuation<Bool, Never>? in
                guard !state.finished else { return nil }
                state.finished = true
                let cont = state.continuation
                state.continuation = nil
                return cont
            }
            continuation?.resume(returning: granted)
        }
    }

    private nonisolated static func requestLegacySpeechAuthorization() async -> Bool {
        guard !Task.isCancelled else { return false }
        let gate = LegacyAuthGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                guard gate.install(continuation) else { return }
                SFSpeechRecognizer.requestAuthorization { status in
                    gate.finish(status == .authorized)
                }
            }
        } onCancel: {
            gate.finish(false)
        }
    }

    /// Single atomic gate covering an entire per-language recognition run from
    /// BEFORE asset status / context / preparation through analysis and reading.
    /// Unlike `withTaskGroup`, cancellation or timeout immediately resumes the
    /// caller without blocking on a non-cooperative system endpoint, and invokes
    /// any registered endpoint cancellation handler at most once.
    private final class SingleLanguageGate: @unchecked Sendable {
        private struct State {
            var cancelled = false
            var finished = false
            var worker: Task<Void, Never>?
            var timeout: Task<Void, Never>?
            var cancelHandlers: [@Sendable () -> Void] = []
            var handlersInvoked = false
            var continuation: CheckedContinuation<RecognitionResult, Never>?
        }

        private let lock = OSAllocatedUnfairLock(uncheckedState: State())

        var isCancelled: Bool {
            lock.withLockUnchecked { $0.cancelled || $0.finished }
        }

        func installContinuation(_ continuation: CheckedContinuation<RecognitionResult, Never>) -> Bool {
            let immediate = lock.withLockUnchecked { s -> Bool in
                if s.cancelled || s.finished {
                    s.finished = true
                    return true
                }
                s.continuation = continuation
                return false
            }
            if immediate {
                continuation.resume(returning: RecognitionResult(tiers: [], errored: true))
                return false
            }
            return true
        }

        func register(worker: Task<Void, Never>, timeout: Task<Void, Never>) {
            let alreadyDone = lock.withLockUnchecked { s -> Bool in
                if s.cancelled || s.finished { return true }
                s.worker = worker
                s.timeout = timeout
                return false
            }
            if alreadyDone {
                timeout.cancel()
                worker.cancel()
            }
        }

        func addCancelHandler(_ handler: @escaping @Sendable () -> Void) {
            let runImmediately = lock.withLockUnchecked { s -> Bool in
                if s.cancelled || s.finished || s.handlersInvoked {
                    return true
                }
                s.cancelHandlers.append(handler)
                return false
            }
            if runImmediately {
                handler()
            }
        }

        func runCancelHandlersOnce() {
            let handlers = lock.withLockUnchecked { s -> [@Sendable () -> Void] in
                guard !s.handlersInvoked else { return [] }
                s.handlersInvoked = true
                let list = s.cancelHandlers
                s.cancelHandlers.removeAll(keepingCapacity: false)
                return list
            }
            for handler in handlers {
                handler()
            }
        }

        func finish(_ result: RecognitionResult, cancelled: Bool) {
            let action = lock.withLockUnchecked { s -> (
                worker: Task<Void, Never>?,
                timeout: Task<Void, Never>?,
                handlers: [@Sendable () -> Void],
                cont: CheckedContinuation<RecognitionResult, Never>?
            ) in
                if cancelled { s.cancelled = true }
                let w = cancelled ? s.worker : nil
                let t = s.timeout
                if cancelled || s.finished {
                    s.worker = nil
                }
                s.timeout = nil
                let handlers: [@Sendable () -> Void]
                if cancelled && !s.handlersInvoked {
                    s.handlersInvoked = true
                    handlers = s.cancelHandlers
                    s.cancelHandlers.removeAll(keepingCapacity: false)
                } else {
                    handlers = []
                }
                let c = s.finished ? nil : s.continuation
                s.finished = true
                s.continuation = nil
                return (w, t, handlers, c)
            }
            action.timeout?.cancel()
            action.worker?.cancel()
            for handler in action.handlers {
                handler()
            }
            action.cont?.resume(returning: result)
        }
    }

    /// Runs a single language recognition bounded by `timeoutSeconds` and parent
    /// cancellation from the very first preparation call onward. Guaranteed to
    /// return promptly even if an underlying endpoint hangs during status check,
    /// `setContext`, `prepareToAnalyze`, analysis, finalize, or result reading.
    private nonisolated static func recognizeSingleLanguage(
        engine: OfflineEngine,
        pcmBuffer: ErasablePCMBuffer,
        phrases: [String],
        clipStart: TimeInterval,
        clipLength: TimeInterval,
        timeoutSeconds: Double
    ) async -> RecognitionResult {
        guard !Task.isCancelled else { return RecognitionResult(tiers: [], errored: true) }
        switch engine {
        case .transcriber(let locale):
            let gate = SingleLanguageGate()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    guard gate.installContinuation(continuation) else { return }
                    let worker = Task {
                        let result: RecognitionResult
                        #if compiler(>=6.2)
                        if #available(macOS 26.0, *) {
                            result = await runSpeechTranscriber(
                                locale: locale,
                                pcmBuffer: pcmBuffer,
                                phrases: phrases,
                                clipStart: clipStart,
                                clipLength: clipLength,
                                gate: gate
                            )
                        } else {
                            result = RecognitionResult(tiers: [], errored: true)
                        }
                        #else
                        result = RecognitionResult(tiers: [], errored: true)
                        #endif
                        gate.finish(result, cancelled: false)
                    }
                    let timeout = Task {
                        try? await Task.sleep(for: .seconds(timeoutSeconds))
                        guard !Task.isCancelled else { return }
                        gate.finish(RecognitionResult(tiers: [], errored: true), cancelled: true)
                    }
                    gate.register(worker: worker, timeout: timeout)
                }
            } onCancel: {
                gate.finish(RecognitionResult(tiers: [], errored: true), cancelled: true)
            }
        case .legacy(let identifier):
            return await runLegacyRecognizer(
                identifier: identifier,
                pcmBuffer: pcmBuffer,
                phrases: phrases,
                clipStart: clipStart,
                clipLength: clipLength,
                timeoutSeconds: timeoutSeconds
            )
        }
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private nonisolated static func runSpeechTranscriber(
        locale: Locale,
        pcmBuffer: ErasablePCMBuffer,
        phrases: [String],
        clipStart: TimeInterval,
        clipLength: TimeInterval,
        gate: SingleLanguageGate
    ) async -> RecognitionResult {
        do {
            try Task.checkCancellation()
            guard !gate.isCancelled else { return RecognitionResult(tiers: [], errored: true) }
            // Strictly restrict to locales already present in `installedLocales`;
            // never call `AssetInventory.assetInstallationRequest`. On macOS 26/27
            // installed modules can still report `.supported` when unreserved yet
            // prepare cleanly offline, so only reject `.unsupported` / `.downloading`.
            let installed = await SpeechTranscriber.installedLocales
            guard !gate.isCancelled, !Task.isCancelled,
                  installed.contains(where: { $0.identifier == locale.identifier }) else {
                return RecognitionResult(tiers: [], errored: true)
            }
            let transcriber = SpeechTranscriber(
                locale: locale,
                preset: .timeIndexedTranscriptionWithAlternatives
            )
            let assetStatus = await AssetInventory.status(forModules: [transcriber])
            guard !gate.isCancelled, !Task.isCancelled,
                  assetStatus != .unsupported && assetStatus != .downloading else {
                return RecognitionResult(tiers: [], errored: true)
            }

            let srcFormat = AVAudioFormat(
                standardFormatWithSampleRate: LyricAudioCaptureBuffer.targetSampleRate,
                channels: 1
            )
            let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [transcriber],
                considering: srcFormat
            ) ?? srcFormat
            guard !gate.isCancelled, !Task.isCancelled, let bestFormat else {
                return RecognitionResult(tiers: [], errored: true)
            }

            let context = AnalysisContext()
            if !phrases.isEmpty {
                context.contextualStrings[.general] = phrases
            }
            let analyzer = SpeechAnalyzer(
                modules: [transcriber],
                options: .init(priority: .userInitiated, modelRetention: .whileInUse)
            )
            // Guard `cancelAndFinishNow()` with a single-fire lock so cancel/timeout
            // + error unwinding never invoke it twice on the same analyzer.
            let analyzerCancelled = OSAllocatedUnfairLock(initialState: false)
            let cancelAnalyzerOnce: @Sendable () -> Void = {
                let first = analyzerCancelled.withLock { done -> Bool in
                    guard !done else { return false }
                    done = true
                    return true
                }
                guard first else { return }
                Task { await analyzer.cancelAndFinishNow() }
            }
            gate.addCancelHandler(cancelAnalyzerOnce)

            try await analyzer.setContext(context)
            guard !gate.isCancelled, !Task.isCancelled else {
                cancelAnalyzerOnce()
                return RecognitionResult(tiers: [], errored: true)
            }
            try await analyzer.prepareToAnalyze(in: bestFormat)
            guard !gate.isCancelled, !Task.isCancelled else {
                cancelAnalyzerOnce()
                return RecognitionResult(tiers: [], errored: true)
            }

            let slicesLock = OSAllocatedUnfairLock(uncheckedState: [AVAudioPCMBuffer]())
            var slicesHandedOff = false
            defer {
                if !slicesHandedOff {
                    Self.eraseModernSlices(slicesLock)
                }
            }

            let stream: AsyncStream<AnalyzerInput>
            do {
                // Defer allocating the full replay copy until preparation succeeded
                // and the run is still active so cancelled/stalled preparation never
                // leaves an extra 320,000-float PCM copy in memory; erase it right
                // after slicing completes rather than holding it across analysis.
                guard let fullBuffer = LyricAudioProcessor.makePCMBuffer(
                    from: pcmBuffer,
                    sampleRate: LyricAudioCaptureBuffer.targetSampleRate,
                    targetFormat: bestFormat
                ) else {
                    cancelAnalyzerOnce()
                    return RecognitionResult(tiers: [], errored: true)
                }
                defer { LyricAudioProcessor.erasePCMBuffer(fullBuffer) }

                stream = AsyncStream<AnalyzerInput> { continuation in
                    let format = fullBuffer.format
                    let chunkFrames = max(1024, Int(format.sampleRate))
                    let totalFrames = Int(fullBuffer.frameLength)
                    var offset = 0
                    while offset < totalFrames, !Task.isCancelled, !gate.isCancelled {
                        let count = min(chunkFrames, totalFrames - offset)
                        if let slice = sliceBuffer(fullBuffer, offset: offset, count: count) {
                            slicesLock.withLockUnchecked { $0.append(slice) }
                            continuation.yield(AnalyzerInput(buffer: slice))
                        }
                        offset += count
                    }
                    continuation.finish()
                }
            }

            // Keep alternative tiers strictly separate — never backfill a missing
            // alternative chunk with `primarySegs` (prevents cross-tier splicing).
            let readTask = Task { () throws -> [[(text: String, timestamp: TimeInterval, duration: TimeInterval)]] in
                var tracks: [[(text: String, timestamp: TimeInterval, duration: TimeInterval)]] = [[], [], []]
                for try await result in transcriber.results {
                    try Task.checkCancellation()
                    let primarySegs = extractTimedSegments(from: result.text)
                    tracks[0].append(contentsOf: primarySegs)
                    let alts = result.alternatives
                    for altIdx in 1..<3 {
                        if alts.indices.contains(altIdx) {
                            tracks[altIdx].append(contentsOf: extractTimedSegments(from: alts[altIdx]))
                        }
                    }
                }
                return tracks
            }
            defer { readTask.cancel() }
            gate.addCancelHandler { readTask.cancel() }

            slicesHandedOff = true
            let tracks: [[(text: String, timestamp: TimeInterval, duration: TimeInterval)]]? =
                await Self.awaitModernTranscriber(
                    analyzer: analyzer,
                    stream: stream,
                    readTask: readTask,
                    slicesLock: slicesLock,
                    cancelAnalyzerOnce: cancelAnalyzerOnce
                )

            guard !Task.isCancelled, !gate.isCancelled, let tracks else {
                return RecognitionResult(tiers: [], errored: true)
            }

            // Preserve exact tier positions (index 0 = primary, even if empty)
            // so a lower-tier alternative can never be promoted into primary slot 0.
            let tiers = tracks.map { rawSegments -> [LyricAlignment.Heard] in
                guard !rawSegments.isEmpty else { return [] }
                return LyricAlignment.timedWords(
                    rawSegments,
                    clipStart: clipStart,
                    clipLength: clipLength
                )
            }
            return RecognitionResult(tiers: tiers, errored: false)
        } catch {
            return RecognitionResult(tiers: [], errored: true)
        }
    }

    @available(macOS 26.0, *)
    private final class ModernCancelGate: @unchecked Sendable {
        typealias Tracks = [[(text: String, timestamp: TimeInterval, duration: TimeInterval)]]
        private struct State {
            var cancelled = false
            var finished = false
            var runner: Task<Void, Never>?
            var continuation: CheckedContinuation<Tracks?, Never>?
        }
        private let lock = OSAllocatedUnfairLock(uncheckedState: State())

        func install(_ continuation: CheckedContinuation<Tracks?, Never>) -> Bool {
            let immediate: Bool = lock.withLockUnchecked { s in
                if s.cancelled || s.finished {
                    s.finished = true
                    return true
                }
                s.continuation = continuation
                return false
            }
            if immediate {
                continuation.resume(returning: nil)
                return false
            }
            return true
        }

        func registerRunner(_ runner: Task<Void, Never>) {
            let shouldCancel = lock.withLockUnchecked { s -> Bool in
                if s.cancelled || s.finished { return true }
                s.runner = runner
                return false
            }
            if shouldCancel { runner.cancel() }
        }

        func finish(_ value: Tracks?, cancelled: Bool) {
            let action = lock.withLockUnchecked { s -> (runner: Task<Void, Never>?, cont: CheckedContinuation<Tracks?, Never>?) in
                if cancelled { s.cancelled = true }
                let r = cancelled ? s.runner : nil
                if cancelled || s.finished { s.runner = nil }
                let c = s.finished ? nil : s.continuation
                s.finished = true
                s.continuation = nil
                return (r, c)
            }
            action.runner?.cancel()
            action.cont?.resume(returning: value)
        }
    }

    @available(macOS 26.0, *)
    private nonisolated static func eraseModernSlices(_ slicesLock: OSAllocatedUnfairLock<[AVAudioPCMBuffer]>) {
        let created = slicesLock.withLockUnchecked { list -> [AVAudioPCMBuffer] in
            let copy = list
            list.removeAll(keepingCapacity: false)
            return copy
        }
        for slice in created {
            LyricAudioProcessor.erasePCMBuffer(slice)
        }
    }

    @available(macOS 26.0, *)
    private nonisolated static func awaitModernTranscriber(
        analyzer: SpeechAnalyzer,
        stream: AsyncStream<AnalyzerInput>,
        readTask: Task<[[(text: String, timestamp: TimeInterval, duration: TimeInterval)]], Error>,
        slicesLock: OSAllocatedUnfairLock<[AVAudioPCMBuffer]>,
        cancelAnalyzerOnce: @escaping @Sendable () -> Void
    ) async -> [[(text: String, timestamp: TimeInterval, duration: TimeInterval)]]? {
        let gate = ModernCancelGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ModernCancelGate.Tracks?, Never>) in
                guard gate.install(continuation) else {
                    Self.eraseModernSlices(slicesLock)
                    return
                }
                let runner = Task {
                    // Wipe the yielded PCM slices as soon as `analyzeSequence` finishes
                    // (before `finalizeAndFinishThroughEndOfInput`), and also on any
                    // error/cancellation exit so normal runs never race with active reads.
                    defer { Self.eraseModernSlices(slicesLock) }
                    do {
                        try Task.checkCancellation()
                        _ = try await analyzer.analyzeSequence(stream)
                        Self.eraseModernSlices(slicesLock)
                        try Task.checkCancellation()
                        try await analyzer.finalizeAndFinishThroughEndOfInput()
                        try Task.checkCancellation()
                        let collected = try await readTask.value
                        gate.finish(collected, cancelled: false)
                    } catch {
                        readTask.cancel()
                        cancelAnalyzerOnce()
                        gate.finish(nil, cancelled: false)
                    }
                }
                gate.registerRunner(runner)
            }
        } onCancel: {
            readTask.cancel()
            gate.finish(nil, cancelled: true)
            cancelAnalyzerOnce()
            // Give a cooperative analyzer a brief window to unwind `analyzeSequence`
            // and wipe slices in `runner`'s defer without racing; if a stuck OS
            // service refuses to return, fall back to wiping slices anyway so raw
            // audio never lingers in memory after cancellation.
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .milliseconds(120))
                Self.eraseModernSlices(slicesLock)
            }
        }
    }

    @available(macOS 26.0, *)
    private nonisolated static func extractTimedSegments(
        from attributed: AttributedString
    ) -> [(text: String, timestamp: TimeInterval, duration: TimeInterval)] {
        var out: [(text: String, timestamp: TimeInterval, duration: TimeInterval)] = []
        for run in attributed.runs {
            guard let range = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self] else { continue }
            let start = range.start.seconds
            let duration = range.duration.seconds
            let text = String(attributed[run.range].characters)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            out.append((text, start, duration))
        }
        return out
    }
    #endif

    /// Only the delivery worker writes to the request. A blocked registration
    /// or append must not prevent a timeout from releasing the caller.
    private final class LegacyRecognitionGate: @unchecked Sendable {
        private struct State {
            var finished = false
            var recognizer: SFSpeechRecognizer?
            var task: SFSpeechRecognitionTask?
            var continuation: CheckedContinuation<RecognitionResult, Never>?
        }

        private let stateLock = OSAllocatedUnfairLock(uncheckedState: State())
        private let request: SFSpeechAudioBufferRecognitionRequest

        init(request: SFSpeechAudioBufferRecognitionRequest) {
            self.request = request
        }

        private var isActive: Bool {
            stateLock.withLockUnchecked { !$0.finished }
        }

        func installContinuation(_ continuation: CheckedContinuation<RecognitionResult, Never>) -> Bool {
            let installed = stateLock.withLockUnchecked { state in
                guard !state.finished else { return false }
                state.continuation = continuation
                return true
            }
            if !installed {
                continuation.resume(returning: RecognitionResult(tiers: [], errored: true))
            }
            return installed
        }

        func finish(result: RecognitionResult, cancelTask: Bool) {
            let action = stateLock.withLockUnchecked { state -> (
                recognizer: SFSpeechRecognizer?,
                task: SFSpeechRecognitionTask?,
                continuation: CheckedContinuation<RecognitionResult, Never>?
            ) in
                guard !state.finished else { return (nil, nil, nil) }
                state.finished = true
                let recognizer = state.recognizer
                let task = cancelTask ? state.task : nil
                let continuation = state.continuation
                state.recognizer = nil
                state.task = nil
                state.continuation = nil
                return (recognizer, task, continuation)
            }
            if let task = action.task {
                // Keep potentially blocking legacy task cancellation off `@MainActor`.
                let retainedRecognizer = action.recognizer
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = retainedRecognizer
                    task.cancel()
                }
            }
            action.continuation?.resume(returning: result)
        }

        /// Never hold a lock or the entire replay copy across a Speech call.
        /// The slice in use belongs to this worker until append returns.
        func deliver(
            identifier: String,
            pcmBuffer: ErasablePCMBuffer,
            clipStart: TimeInterval,
            clipLength: TimeInterval
        ) {
            defer { request.endAudio() }
            guard isActive else { return }
            let rate = LyricAudioCaptureBuffer.targetSampleRate
            let locale = Locale(identifier: identifier)
            guard let engine = SFSpeechRecognizer(locale: locale), engine.isAvailable,
                  engine.locale.language.languageCode == locale.language.languageCode,
                  engine.supportsOnDeviceRecognition,
                  let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
                finish(result: RecognitionResult(tiers: [], errored: true), cancelTask: false)
                return
            }
            guard isActive else { return }
            let recognitionTask = engine.recognitionTask(with: request) { [weak self] result, error in
                guard let self, self.isActive, error != nil || result?.isFinal == true else { return }
                if error != nil {
                    self.finish(result: RecognitionResult(tiers: [], errored: true), cancelTask: false)
                    return
                }
                let segments = result?.bestTranscription.segments ?? []
                let words = segments.count <= 800
                    ? LyricAlignment.timedWords(
                        segments.map { ($0.substring, $0.timestamp, $0.duration) },
                        clipStart: clipStart,
                        clipLength: clipLength
                    )
                    : []
                self.finish(result: RecognitionResult(tiers: [words], errored: false), cancelTask: false)
            }
            let registered = stateLock.withLockUnchecked { state in
                guard !state.finished else { return false }
                state.recognizer = engine
                state.task = recognitionTask
                return true
            }
            guard registered else {
                recognitionTask.cancel()
                return
            }

            let frames = pcmBuffer.count
            for offset in stride(from: 0, to: frames, by: Int(rate)) {
                guard isActive else { return }
                let count = min(Int(rate), frames - offset)
                guard let slice = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                      let output = slice.floatChannelData?[0] else {
                    finish(result: RecognitionResult(tiers: [], errored: true), cancelTask: true)
                    return
                }
                slice.frameLength = AVAudioFrameCount(count)
                defer { LyricAudioProcessor.erasePCMBuffer(slice) }
                let copied = pcmBuffer.withReadAccess { source in
                    guard let input = source.baseAddress, offset + count <= source.count else { return false }
                    output.update(from: input.advanced(by: offset), count: count)
                    return true
                }
                guard copied, isActive else { return }
                request.append(slice)
            }
        }
    }

    private nonisolated static func runLegacyRecognizer(
        identifier: String,
        pcmBuffer: ErasablePCMBuffer,
        phrases: [String],
        clipStart: TimeInterval,
        clipLength: TimeInterval,
        timeoutSeconds: Double
    ) async -> RecognitionResult {
        guard !Task.isCancelled else {
            return RecognitionResult(tiers: [], errored: true)
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        if !phrases.isEmpty {
            request.contextualStrings = phrases
        }

        let gate = LegacyRecognitionGate(request: request)
        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled else { return }
            gate.finish(result: RecognitionResult(tiers: [], errored: true), cancelTask: true)
        }
        defer { timeoutTask.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard gate.installContinuation(continuation) else { return }

                // Continuations cannot return until this closure has exited.
                // Keep synchronous Speech calls off both this closure and the main actor.
                DispatchQueue.global(qos: .userInitiated).async {
                    gate.deliver(
                        identifier: identifier,
                        pcmBuffer: pcmBuffer,
                        clipStart: clipStart,
                        clipLength: clipLength
                    )
                }
            }
        } onCancel: {
            gate.finish(result: RecognitionResult(tiers: [], errored: true), cancelTask: true)
        }
    }

    private nonisolated static func sliceBuffer(
        _ source: AVAudioPCMBuffer,
        offset: Int,
        count: Int
    ) -> AVAudioPCMBuffer? {
        guard count > 0, offset >= 0, offset + count <= Int(source.frameLength),
              let slice = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: AVAudioFrameCount(count)) else {
            return nil
        }
        slice.frameLength = AVAudioFrameCount(count)
        let channels = Int(source.format.channelCount)
        let isInterleaved = source.format.isInterleaved
        let bytesPerFrame = Int(source.format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0 else { return nil }
        if isInterleaved {
            guard let src = source.audioBufferList.pointee.mBuffers.mData,
                  let dst = slice.mutableAudioBufferList.pointee.mBuffers.mData else { return nil }
            memcpy(dst, src.advanced(by: offset * bytesPerFrame), count * bytesPerFrame)
        } else {
            let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source.audioBufferList))
            let dstList = UnsafeMutableAudioBufferListPointer(slice.mutableAudioBufferList)
            for ch in 0..<min(channels, min(srcList.count, dstList.count)) {
                guard let src = srcList[ch].mData, let dst = dstList[ch].mData else { continue }
                memcpy(dst, src.advanced(by: offset * bytesPerFrame), count * bytesPerFrame)
            }
        }
        return slice
    }

    private static func joinNames(_ names: [String]) -> String {
        names.joined(separator: tr("、", ", "))
    }

    private static func noMatchMessage(
        completed: [String],
        errored: [String],
        skipped: [String]
    ) -> String {
        var parts: [String] = []
        if completed.isEmpty, !errored.isEmpty {
            let errText = joinNames(errored)
            parts.append(tr("离线识别（\(errText)）提前结束，未能完成比对。", "Offline recognition (\(errText)) stopped early."))
        } else if !completed.isEmpty {
            let doneText = joinNames(completed)
            parts.append(tr("已本机识别\(doneText)，没对上足够的词句。", "Checked \(doneText) on this Mac, but not enough lines matched."))
            if !errored.isEmpty {
                let errText = joinNames(errored)
                parts.append(tr("\(errText)识别失败。", "\(errText) failed."))
            }
        } else {
            parts.append(tr("没对上足够的词句。", "No reliable match."))
        }
        if !skipped.isEmpty {
            let skipText = joinNames(skipped)
            parts.append(tr("跳过未装离线模型：\(skipText)。", "Skipped uninstalled models: \(skipText)."))
        }
        parts.append(tr("请换一段清晰人声再试，或点一句对齐。", "Try a clearer vocal passage, or tap a line."))
        return parts.joined(separator: tr("", " "))
    }
}
