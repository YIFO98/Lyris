import LyrisKit
import SwiftUI

/// Both a search preview and an already-loaded draft use this sheet. Changes
/// stay in the preview until the user accepts them. Tapping never seeks.
@MainActor
struct LyricAlignmentView: View {
    let model: AppModel
    let track: Track
    let generation: UInt
    let document: LyricsDocument
    let candidate: LyricsSearchHit?
    let initialBaseline: LyricsController.ManualAdoptionBaseline?
    let cancel: () -> Void
    let save: (LyricTiming, LyricsController.ManualAdoptionBaseline?) -> Void
    @State private var timing: LyricTiming
    @State private var listener = LyricListener()
    @State private var first: LyricTiming.Anchor?
    @State private var wantsSecond = false
    @State private var notice: String?
    @State private var follows = true
    @State private var acknowledgedBaseline: LyricsController.ManualAdoptionBaseline?
    @State private var hasInspectedDisk = false
    @State private var diskManualDocument: LyricsDocument?

    static let size = CGSize(width: 580, height: 490)

    init(
        model: AppModel, track: Track, generation: UInt, document: LyricsDocument,
        candidate: LyricsSearchHit? = nil, suggestion: LyricAlignment.Suggestion? = nil,
        initialBaseline: LyricsController.ManualAdoptionBaseline? = nil,
        cancel: @escaping () -> Void,
        save: @escaping (LyricTiming) -> Void
    ) {
        self.init(
            model: model, track: track, generation: generation, document: document,
            candidate: candidate, suggestion: suggestion, initialBaseline: initialBaseline,
            cancel: cancel,
            saveWithBaseline: { timing, _ in save(timing) }
        )
    }

    init(
        model: AppModel, track: Track, generation: UInt, document: LyricsDocument,
        candidate: LyricsSearchHit? = nil, suggestion: LyricAlignment.Suggestion? = nil,
        initialBaseline: LyricsController.ManualAdoptionBaseline? = nil,
        cancel: @escaping () -> Void,
        saveWithBaseline: @escaping (LyricTiming, LyricsController.ManualAdoptionBaseline?) -> Void
    ) {
        self.model = model
        self.track = track
        self.generation = generation
        self.document = document
        self.candidate = candidate
        self.initialBaseline = initialBaseline
        self.cancel = cancel
        self.save = saveWithBaseline
        let stored = model.lyrics.savedTiming(for: track, document: document)
        _timing = State(initialValue: suggestion?.timing ?? stored)
        if let suggestion {
            _notice = State(initialValue: Self.matchMessage(suggestion))
        }
        _acknowledgedBaseline = State(initialValue: initialBaseline)
        _hasInspectedDisk = State(initialValue: false)
        _diskManualDocument = State(initialValue: nil)
    }

    private var isCurrent: Bool {
        model.isPlayingTrack(track, generation: generation)
    }

    private var needsDiskInspection: Bool {
        initialBaseline != nil
            && model.lyrics.manualAdoptionBaseline(for: track).existingState == .unknown
            && !hasInspectedDisk
    }

    private var liveBaseline: LyricsController.ManualAdoptionBaseline? {
        guard initialBaseline != nil else { return nil }
        let controllerBaseline = model.lyrics.manualAdoptionBaseline(for: track)
        guard controllerBaseline.existingState == .unknown, hasInspectedDisk else {
            return controllerBaseline
        }
        if let disk = diskManualDocument {
            let body = disk.lines.map { "\($0.time.bitPattern):\($0.text)" }.joined(separator: "\n")
            let sig = UpdateVerifier.sha256Hex(of: Data(body.utf8))
            return LyricsController.ManualAdoptionBaseline(
                existingState: disk.kind == .synced ? .synced : .noneOrUnsynced,
                documentKind: disk.kind,
                documentSource: disk.source,
                documentSignature: sig,
                manualOrigin: disk.manualDraftOrigin
            )
        }
        return LyricsController.ManualAdoptionBaseline(
            existingState: .unknown,
            documentKind: nil,
            documentSource: nil,
            documentSignature: nil,
            manualOrigin: nil,
            verifiedNoDirectManual: true
        )
    }

    private var baselineChanged: Bool {
        guard let current = liveBaseline, let ack = acknowledgedBaseline else { return false }
        return current != ack
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(tr("本曲对齐", "Align this song")).font(.headline)
                    Text([track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " · "))
                        .lineLimit(1).foregroundStyle(.secondary)
                }
                Spacer()
                if listener.isBusy {
                    Button(tr("停止", "Stop"), systemImage: "stop.fill") { listener.cancel() }
                } else {
                    Button(tr("听歌对齐", "Listen & Align"), systemImage: "waveform") {
                        notice = nil
                        listener.start(model: model, track: track, generation: generation, documents: [document])
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isCurrent || !model.player.isPlaying)
                }
            }
            if let candidate, !ManualLyricsSearch.matchesRecording(candidate, for: track) {
                let name = candidate.artist.isEmpty ? candidate.title : candidate.artist
                Label(tr("这份歌词来自「\(name)」，可能是其他版本，请先核对。", "Lyrics by “\(name)” may be a different version. Check before saving."),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).lineLimit(2)
            }
            if candidate != nil, baselineChanged, let current = liveBaseline {
                HStack(spacing: 8) {
                    Label(
                        tr(
                            "当前歌曲的原稿状态已更新，请重新核对后再采用。",
                            "Current song lyrics changed while this preview was open. Review before saving."
                        ),
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(tr("已了解最新状态", "Acknowledge update")) {
                        acknowledgedBaseline = current
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            Text(tr(
                "听歌对齐只在本机分析当前播放器，最多 20 秒。不开麦、不存音频、不上传。",
                "Listen & Align analyzes only this player on this Mac for up to 20 seconds. No mic, audio files or uploads."
            ))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                if listener.isBusy { ProgressView().controlSize(.small) }
                status
                    .font(.callout)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Toggle(tr("跟随", "Follow"), isOn: $follows).toggleStyle(.checkbox).font(.caption)
            }
            preview
                .frame(minHeight: 100, idealHeight: 180, maxHeight: .infinity)
                .layoutPriority(-1)
                .clipped()
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            HStack(spacing: 8) {
                Button { nudge(-0.1) } label: { Image(systemName: "minus") }
                    .help(tr("本曲提前 0.1 秒", "This song 0.1 s earlier"))
                    .disabled(timing.offset <= -60)
                Text(timing.label)
                    .font(.callout).monospacedDigit().fixedSize()
                Button { nudge(0.1) } label: { Image(systemName: "plus") }
                    .help(tr("本曲推后 0.1 秒", "This song 0.1 s later"))
                    .disabled(timing.offset >= 60)
                Spacer()
                if first != nil {
                    Toggle(tr("再点一句校速", "Use a second cue"), isOn: $wantsSecond)
                        .toggleStyle(.checkbox).font(.caption)
                        .onChange(of: wantsSecond) { _, _ in notice = nil }
                }
                Button(tr("本曲归零", "Reset song")) { replace(with: .original) }
            }
            .disabled(listener.isBusy)
            Divider()
            HStack(spacing: 10) {
                Button(candidate == nil ? tr("取消", "Cancel") : tr("返回结果", "Back")) {
                    listener.cancel()
                    cancel()
                }.keyboardShortcut(.cancelAction)
                Spacer(minLength: 4)
                if candidate != nil && model.lyrics.mayTranslateNewImportOnline {
                    Label(
                        tr("采用新稿可能消耗翻译 API 额度", "May use translation API credit"),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                    .lineLimit(1)
                } else {
                    Text(tr("只记住本曲这份歌词", "Only this song and lyric version"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button(candidate == nil ? tr("保存校准", "Save timing") : tr("用这份", "Use these lyrics")) {
                    guard isCurrent, !baselineChanged, !needsDiskInspection else { return }
                    listener.cancel()
                    save(timing, liveBaseline)
                }
                .disabled(!isCurrent || listener.isBusy || wantsSecond || baselineChanged || needsDiskInspection)
            }
        }
        .padding(18)
        .frame(width: Self.size.width, height: Self.size.height)
        .task(id: "\(track.editionStorageKey)|\(needsDiskInspection)") {
            guard needsDiskInspection else { return }
            let doc = await model.lyrics.inspectDiskManualDocument(for: track)
            guard !Task.isCancelled, isCurrent else { return }
            diskManualDocument = doc
            hasInspectedDisk = true
            if initialBaseline?.existingState == .unknown,
               model.lyrics.manualAdoptionBaseline(for: track) == initialBaseline {
                acknowledgedBaseline = liveBaseline
            }
        }
        .onChange(of: listener.state) { _, next in
            if case .matched(let result) = next, isCurrent {
                timing = result.suggestion.timing
                first = nil
                wantsSecond = false
                follows = true
            }
        }
        .onChange(of: isCurrent) { _, current in
            if !current { listener.cancel(); cancel() }
        }
        .onDisappear { listener.cancel() }
    }

    @ViewBuilder private var status: some View {
        switch listener.state {
        case .authorizing:
            Text(tr("等待系统授权与准备离线语言…", "Checking permission and offline languages…"))
        case .listening(let seconds, let active, let skipped):
            let activeText = active.joined(separator: tr("、", ", "))
            let skipTail = skipped.isEmpty ? "" : tr("（跳过未装：\(skipped.joined(separator: "、"))）", " (skipped: \(skipped.joined(separator: ", ")))")
            Text(tr("正在听这首歌，还剩 \(seconds) 秒 · 拟识别：\(activeText)\(skipTail)", "Listening · \(seconds) s left · \(activeText)\(skipTail)"))
        case .recognizing(let lang, let idx, let total, let skipped):
            let skipTail = skipped.isEmpty ? "" : tr("（跳过未装：\(skipped.joined(separator: "、"))）", " (skipped: \(skipped.joined(separator: ", ")))")
            Text(tr("正在本机识别\(lang)（\(idx)/\(total)）…\(skipTail)", "Recognizing \(lang) offline (\(idx)/\(total))…\(skipTail)"))
        case .finishing:
            Text(tr("正在本机比对唱词…", "Checking matches on this Mac…"))
        case .matched(let match):
            Text(Self.matchMessage(match.suggestion))
                .foregroundStyle(.green)
        case .ambiguous:
            Text(tr("多份版本听中相近结果，请核对正文或点一句对齐。", "Multiple close versions matched. Check the text or tap a line."))
                .foregroundStyle(.orange)
        case .failed(let message):
            Text(message).foregroundStyle(.orange)
        case .idle:
            if let notice {
                Text(notice)
            } else if wantsSecond {
                Text(tr("再点一句相隔至少 20 秒的歌词，校准快慢。", "Tap a line at least 20 seconds away to adjust the tempo."))
            } else if model.player.isPlaying {
                Text(tr("也可以在开唱的瞬间点那一句，整首一起对齐。", "Or tap a line when it starts to align the whole song."))
            } else {
                Text(tr("播放后可听歌对齐。暂停时可点一句对准当前位置。", "Play to listen, or tap a line to match the paused position."))
            }
        }
    }

    private static func matchMessage(_ result: LyricAlignment.Suggestion) -> String {
        tr("已对上 \(result.matchedLines) 句，请预览后保存。", "\(result.matchedLines) lines matched. Review before saving.")
    }

    private var preview: some View {
        ScrollViewReader { reader in
            TimelineView(.periodic(from: .now, by: 0.15)) { _ in
                let global = model.preferences.lyricOffset
                let position = timing.lyricTime(at: model.player.position() - global)
                let active = document.activeLineIndex(at: position)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(document.lines) { line in
                            if !line.isInterlude {
                                let selected = active.map { document.lines[$0].id == line.id } ?? false
                                Button {
                                    align(line)
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        let corrected = timing.playbackTime(for: line.time) + global
                                        let tenths = Int((min(359999, max(0, corrected)) * 10).rounded())
                                        Text("\(TimeFormatter.string(Double(tenths / 10))).\(tenths % 10)")
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        Text(line.text)
                                            .fontWeight(selected ? .semibold : .regular)
                                            .multilineTextAlignment(.leading)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.vertical, 7).padding(.horizontal, 9)
                                    .background(selected ? Color.accentColor.opacity(0.24) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!isCurrent)
                                .help(tr("将这一句对准现在，不跳转播放", "Align this line to now without seeking"))
                                .id(line.id)
                            }
                        }
                    }.padding(5)
                }
                .onChange(of: follows ? active : nil, initial: true) { _, index in
                    guard let index else { return }
                    let line = document.lines[index...].first { !$0.isInterlude }
                    if let line { reader.scrollTo(line.id, anchor: .center) }
                }
            }
        }
    }

    private func replace(with value: LyricTiming) {
        listener.cancel()
        timing = value
        first = nil
        wantsSecond = false
        notice = nil
    }

    private func nudge(_ delta: Double) {
        let adjusted = min(60, max(-60, timing.offset + delta))
        if let value = LyricTiming(offset: adjusted, rate: timing.rate) { replace(with: value) }
    }

    private func align(_ line: LyricLine) {
        guard isCurrent else { return }
        let point = LyricTiming.Anchor(lineTime: line.time, playbackTime: model.player.position() - model.preferences.lyricOffset)
        listener.cancel()
        if wantsSecond, let first {
            guard let adjusted = LyricTiming.aligned(to: first, and: point) else {
                notice = tr("两句需相隔至少 20 秒，速度差须在 8% 内。", "Choose lines at least 20 s apart with a tempo difference within 8%.")
                return
            }
            replace(with: adjusted)
        } else {
            guard let adjusted = LyricTiming.aligned(to: point) else {
                notice = tr("相差超过 60 秒，请核对唱词和版本。", "Over 60 s apart. Check the line and version.")
                return
            }
            replace(with: adjusted)
            first = point
            notice = tr("已对齐。后面越唱越偏时，可再点一句校速。", "Aligned. If timing drifts later, use a second cue.")
        }
        follows = true
    }
}

extension LyricTiming {
    var label: String {
        let shift = abs(offset) < 0.05 ? tr("原时间", "Original") : OffsetFormatter.string(offset)
        let percent = String(format: "%+.1f%%", (rate - 1) * 100)
        return abs(rate - 1) < 0.0005 ? shift : "\(shift) · \(percent)"
    }
}
