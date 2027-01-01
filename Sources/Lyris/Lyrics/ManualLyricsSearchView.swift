import LyrisKit
import SwiftUI

/// "手动搜索 LRCLIB": type the song another way, look through what LRCLIB
/// has, and keep one entry as this song's lyrics. Used when the automatic
/// lookup found nothing or picked another recording; here nothing is
/// filtered out, the listener judges by artist, length and first words.
struct ManualLyricsSearchView: View {
    let model: AppModel

    private enum Phase {
        case idle
        case searching(Track)
        case results(ManualLyricsSearch.ResultPage, target: Track, generation: UInt)
        case failed(String)
    }

    private struct Review {
        let hit: LyricsSearchHit
        let document: LyricsDocument
        let target: Track
        let searchGeneration: UInt
        var suggestion: LyricAlignment.Suggestion?
        let initialBaseline: LyricsController.ManualAdoptionBaseline
    }

    private struct PlainReview {
        let hit: LyricsSearchHit
        let target: Track
        let searchGeneration: UInt
        let initialBaseline: LyricsController.ManualAdoptionBaseline
    }

    @State private var review: Review?
    @State private var plainReview: PlainReview?
    @State private var listener = LyricListener()
    @State private var tiedSuggestions: [Int: LyricAlignment.Suggestion] = [:]
    @State private var tiedSummary: String?
    @State private var lastReviewedHitIndex: Int?
    @State private var query: String
    @State private var queryTrack: Track?
    @State private var trackGeneration: UInt
    @State private var phase: Phase
    @State private var searchGeneration: UInt = 0
    @State private var searchTask: Task<Void, Never>?
    @State private var includeSupplemental = false
    @State private var trackChangedNotice: String?
    private let isPreview: Bool

    /// `previewHits` shows fixed results without asking LRCLIB, for the CI
    /// preview images.
    init(model: AppModel, previewQuery: String = "", previewHits: [LyricsSearchHit]? = nil) {
        self.model = model
        _query = State(initialValue: previewQuery)
        _queryTrack = State(initialValue: model.lyrics.track)
        _trackGeneration = State(initialValue: model.lyrics.trackGeneration)
        if let previewHits {
            let previewTrack = model.lyrics.track ?? Track(id: "preview", title: previewQuery, artist: "", album: "", duration: 0)
            _phase = State(initialValue: .results(.init(hits: previewHits), target: previewTrack, generation: 0))
            isPreview = true
        } else {
            _phase = State(initialValue: .idle)
            isPreview = false
        }
    }

    var body: some View {
        let track = model.lyrics.track
        VStack(spacing: 0) {
            if let review {
                LyricAlignmentView(
                    model: model, track: review.target, generation: trackGeneration,
                    document: review.document, candidate: review.hit, suggestion: review.suggestion,
                    initialBaseline: review.initialBaseline,
                    cancel: { self.review = nil }
                ) { timing, confirmedBaseline in
                    use(
                        review.hit,
                        for: review.target,
                        generation: review.searchGeneration,
                        timing: timing,
                        expectedBaseline: confirmedBaseline ?? review.initialBaseline
                    )
                }
            } else if let plainReview {
                PlainTextLyricsReviewView(
                    model: model,
                    track: plainReview.target,
                    generation: trackGeneration,
                    hit: plainReview.hit,
                    initialBaseline: plainReview.initialBaseline,
                    cancel: { self.plainReview = nil }
                ) { confirmedBaseline in
                    use(
                        plainReview.hit,
                        for: plainReview.target,
                        generation: plainReview.searchGeneration,
                        expectedBaseline: confirmedBaseline
                    )
                }
            } else {
                searchPage(track)
            }
        }
        .onAppear {
            guard !isPreview else { return }
            if track != queryTrack || trackGeneration != model.lyrics.trackGeneration {
                handleTrackChanged(to: track)
            } else if query.isEmpty, let track {
                query = ManualLyricsSearch.suggestedQuery(for: track)
            }
        }
        .onChange(of: model.lyrics.trackGeneration) { _, next in
            guard !isPreview, next != trackGeneration else { return }
            handleTrackChanged(to: model.lyrics.track)
        }
        .onChange(of: model.lyrics.track) { _, nextTrack in
            guard !isPreview, nextTrack == model.lyrics.track, nextTrack != queryTrack else { return }
            handleTrackChanged(to: nextTrack)
        }
        .onDisappear { cancelSearch() }
    }

    private func searchPage(_ track: Track?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(tr("手动搜索歌词", "Search lyrics by hand"))
                    .font(.headline)
                if let track {
                    Text(tr(
                        "正在播放：\(track.title) · \(track.artist) · \(TimeFormatter.string(track.duration))",
                        "Playing: \(track.title) · \(track.artist) · \(TimeFormatter.string(track.duration))"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            HStack(spacing: 8) {
                TextField(tr("歌名、歌手，换英文名或罗马音试试", "Title, artist, English or romanized name"), text: Binding(
                    get: { query },
                    set: { newValue in
                        if query != newValue { cancelSearch() }
                        query = newValue
                    }
                ))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(search)
                Button(tr("搜索", "Search"), action: search)
                    .keyboardShortcut(.defaultAction)
                    .disabled(track == nil || query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack(spacing: 10) {
                Text(tr(
                    "点「搜索」将搜索词发给 LRCLIB。默认搜索找不到匹配的带时间歌词时，会只用歌名再查一次。",
                    "Search sends your query to LRCLIB. If the suggested search finds no matching timed lyrics, it retries with just the title."
                ))
                .font(.caption)
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if model.lyrics.canUseSupplementalManualSearch {
                    Toggle(tr("同时搜酷狗词库", "Also search Kugou"), isOn: $includeSupplemental)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }
            if let trackChangedNotice {
                Text(trackChangedNotice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            results(for: track)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(alignment: .center, spacing: 10) {
                if model.lyrics.mayTranslateNewImportOnline {
                    Label(
                        tr("采用新稿后按现有设置自动翻译，可能消耗 API 额度", "Adopting new lyrics may trigger paid translation API"),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(tr("选中的歌词保存在本机。要换回自动结果，请在「…」里移除本曲导入稿。",
                            "Saved on this Mac. To go back to automatic lyrics, remove this song’s import in the … menu."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(tr("关闭", "Close")) { close() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: LyricAlignmentView.size.width, height: LyricAlignmentView.size.height)
    }

    private func cancelSearch() {
        guard !isPreview else { return }
        searchGeneration &+= 1
        searchTask?.cancel()
        searchTask = nil
        listener.cancel()
        tiedSuggestions = [:]
        tiedSummary = nil
        lastReviewedHitIndex = nil
        review = nil
        plainReview = nil
        phase = .idle
    }

    private func handleTrackChanged(to nextTrack: Track?) {
        cancelSearch()
        trackGeneration = model.lyrics.trackGeneration
        queryTrack = nextTrack
        if let nextTrack {
            query = ManualLyricsSearch.suggestedQuery(for: nextTrack)
            trackChangedNotice = tr(
                "已切歌到「\(nextTrack.title)」，之前的搜索结果已清空以防覆盖当前歌曲歌词。",
                "Switched to “\(nextTrack.title)”; previous results were cleared so another song’s lyrics are never overwritten."
            )
        } else {
            query = ""
            trackChangedNotice = nil
        }
    }

    @ViewBuilder
    private func results(for track: Track?) -> some View {
        switch phase {
        case .idle:
            ContentUnavailableView {
                Label(tr("输入歌名或歌手后点「搜索」", "Enter a title or artist, then click Search"), systemImage: "magnifyingglass")
            } description: {
                Text(tr("确认上方搜索词无误后再发起查询，结果会锁定绑定到当前播放的这首歌。", "Review the query above before searching; picked lyrics stay bound to the currently playing song."))
            }
        case .searching:
            ProgressView(tr("正在搜索…", "Searching…"))
        case .failed(let message):
            ContentUnavailableView {
                Label(tr("搜索失败", "Search failed"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            }
        case .results(let page, let targetTrack, let generation):
            if page.hits.isEmpty {
                ContentUnavailableView {
                    Label(tr("没有结果", "No results"), systemImage: "text.magnifyingglass")
                } description: {
                    Text(page.fallbackFailed
                        ? tr("仅歌名补搜失败，请稍后再试。", "The title-only retry failed. Try again later.")
                        : tr("试试英文名、罗马音或去掉版本说明。", "Try the English title, romanization or removing version notes."))
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if page.fallbackFailed {
                        Text(tr("仅歌名补搜失败，已保留首次搜索结果。", "Title-only retry failed. Showing the first results."))
                            .foregroundStyle(.orange).font(.caption)
                    } else if page.usedTitleOnly {
                        Text(tr("已按歌名补搜。时长差不代表歌词偏移，同名歌曲请先核对。", "Also searched by title. A length difference is not a timing offset. Check the version."))
                            .foregroundStyle(.secondary).font(.caption)
                    }
                    let timedEntries = Array(page.hits.enumerated().lazy.filter { $0.element.isSynced }.prefix(8))
                    if timedEntries.count > 1 {
                        compareButton(timedEntries, target: targetTrack, generation: generation)
                    }
                    let existingState = model.lyrics.existingLyricsState(for: targetTrack)
                    let currentBaseline = model.lyrics.manualAdoptionBaseline(for: targetTrack)
                    ScrollViewReader { scrollProxy in
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 6) {
                                ForEach(Array(page.hits.enumerated()), id: \.offset) { hitIndex, hit in
                                    let tiedSuggestion = tiedSuggestions[hitIndex]
                                    ManualLyricsHitRow(
                                        hit: hit,
                                        track: targetTrack,
                                        existingLyrics: existingState,
                                        matchedSuggestion: tiedSuggestion,
                                        showsSourceBadge: includeSupplemental || hit.source != LRCLIBProvider.sourceName,
                                        onReview: {
                                            guard !isPreview, isCurrentSearch(generation, for: targetTrack) else { return }
                                            listener.cancel()
                                            lastReviewedHitIndex = hitIndex
                                            let baseline = model.lyrics.manualAdoptionBaseline(for: targetTrack)
                                            if hit.isSynced {
                                                let document = LRCParser.parse(hit.lrc, source: hit.source)
                                                review = Review(
                                                    hit: hit,
                                                    document: document,
                                                    target: targetTrack,
                                                    searchGeneration: generation,
                                                    suggestion: tiedSuggestion,
                                                    initialBaseline: baseline
                                                )
                                            } else {
                                                plainReview = PlainReview(
                                                    hit: hit,
                                                    target: targetTrack,
                                                    searchGeneration: generation,
                                                    initialBaseline: baseline
                                                )
                                            }
                                        }
                                    ) {
                                        let showsOffsetShift = tiedSuggestion.map { abs($0.timing.offset) >= 0.05 } ?? false
                                        use(
                                            hit,
                                            for: targetTrack,
                                            generation: generation,
                                            timing: showsOffsetShift ? .original : nil,
                                            expectedBaseline: currentBaseline
                                        )
                                    }
                                    .id(hitIndex)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .onAppear {
                            if let anchorIndex = lastReviewedHitIndex ?? tiedSuggestions.keys.sorted().first {
                                scrollProxy.scrollTo(anchorIndex, anchor: .top)
                            }
                        }
                        .onChange(of: tiedSuggestions.keys.sorted()) { _, matchedIndices in
                            if let firstHit = matchedIndices.first {
                                scrollProxy.scrollTo(firstHit, anchor: .top)
                            }
                        }
                    }
                }
            }
        }
    }

    private func compareButton(
        _ timedEntries: [(offset: Int, element: LyricsSearchHit)],
        target: Track,
        generation: UInt
    ) -> some View {
        HStack(spacing: 9) {
            if listener.isBusy {
                Button(tr("停止", "Stop"), systemImage: "stop.fill") { listener.cancel() }
                ProgressView().controlSize(.small)
            } else {
                Button(tr("听歌选词并对齐", "Find & Align"), systemImage: "waveform") {
                    guard !isPreview, isCurrentSearch(generation, for: target) else { return }
                    tiedSuggestions = [:]
                    tiedSummary = nil
                    lastReviewedHitIndex = nil
                    let drafts = timedEntries.map { LRCParser.parse($0.element.lrc, source: $0.element.source) }
                    listener.start(model: model, track: target, generation: trackGeneration, documents: drafts)
                }
                .disabled(!model.player.isPlaying)
                .buttonStyle(.borderedProminent)
            }
            Group {
                switch listener.state {
                case .idle, .matched:
                    if let tiedSummary, !tiedSuggestions.isEmpty {
                        Text(tiedSummary)
                            .foregroundStyle(.green)
                    } else {
                        Text(tr(
                            "本机比对前 \(timedEntries.count) 份，最多 3 种语言。只听播放器 20 秒以内，不开麦、不保存或上传音频。",
                            "First \(timedEntries.count) timed results, up to 3 offline languages. Player only, up to 20 s. No mic, saved audio or uploads."
                        ))
                    }
                case .authorizing:
                    Text(tr("等待系统授权与准备离线语言…", "Checking permission and offline languages…"))
                case .listening(let left, let active, let skipped):
                    let activeText = active.joined(separator: tr("、", ", "))
                    let skipTail = skipped.isEmpty ? "" : tr("（跳过未装：\(skipped.joined(separator: "、"))）", " (skipped: \(skipped.joined(separator: ", ")))")
                    Text(tr("正在听这首歌，还剩 \(left) 秒 · 拟识别：\(activeText)\(skipTail)", "Listening · \(left) s left · \(activeText)\(skipTail)"))
                case .recognizing(let lang, let idx, let total, let skipped):
                    let skipTail = skipped.isEmpty ? "" : tr("（跳过未装：\(skipped.joined(separator: "、"))）", " (skipped: \(skipped.joined(separator: ", ")))")
                    Text(tr("正在本机依次识别\(lang)（\(idx)/\(total)）…\(skipTail)", "Recognizing \(lang) offline (\(idx)/\(total))…\(skipTail)"))
                case .finishing:
                    Text(tr("正在本机比对唱词…", "Comparing lyrics on this Mac…"))
                case .ambiguous(let selections, let active, let skipped):
                    let activeText = active.joined(separator: tr("、", ", "))
                    let skipTail = skipped.isEmpty ? "" : tr("（跳过未装：\(skipped.joined(separator: "、"))）", " (skipped: \(skipped.joined(separator: ", ")))")
                    Text(tr(
                        "同时听中 \(selections.count) 份相近版本（已识别：\(activeText)\(skipTail)），已高亮标出，请点你想用的一份核对。",
                        "Matched \(selections.count) close drafts (\(activeText)\(skipTail)). Pick a highlighted row to review."
                    ))
                    .foregroundStyle(.green)
                case .failed(let message):
                    Text(message).foregroundStyle(.orange)
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .onChange(of: listener.state) { _, next in
            guard isCurrentSearch(generation, for: target) else { return }
            switch next {
            case .matched(let selection):
                guard timedEntries.indices.contains(selection.index) else { return }
                let matchedEntry = timedEntries[selection.index]
                let hit = matchedEntry.element
                tiedSuggestions = [:]
                tiedSummary = nil
                lastReviewedHitIndex = matchedEntry.offset
                listener.cancel()
                review = Review(
                    hit: hit, document: LRCParser.parse(hit.lrc, source: hit.source), target: target,
                    searchGeneration: generation, suggestion: selection.suggestion,
                    initialBaseline: model.lyrics.manualAdoptionBaseline(for: target)
                )
            case .ambiguous(let selections, let active, let skipped):
                var map: [Int: LyricAlignment.Suggestion] = [:]
                for item in selections where timedEntries.indices.contains(item.index) {
                    map[timedEntries[item.index].offset] = item.suggestion
                }
                tiedSuggestions = map
                let activeText = active.joined(separator: tr("、", ", "))
                let skipTail = skipped.isEmpty ? "" : tr("（跳过未装：\(skipped.joined(separator: "、"))）", " (skipped: \(skipped.joined(separator: ", ")))")
                tiedSummary = tr(
                    "同时听中 \(selections.count) 份相近版本（已识别：\(activeText)\(skipTail)），已高亮标出，请点你想用的一份核对。",
                    "Matched \(selections.count) close drafts (\(activeText)\(skipTail)). Pick a highlighted row to review."
                )
            case .failed, .idle:
                break
            case .authorizing, .listening, .recognizing, .finishing:
                break
            }
        }
    }

    // Match the controller's full Track check. Distinct credits can share
    // a storage key, and a late callback can arrive after a return to the song.
    private func isCurrentSearch(_ generation: UInt, for targetTrack: Track) -> Bool {
        guard generation == searchGeneration else { return false }
        guard model.isPlayingTrack(targetTrack, generation: trackGeneration) else {
            handleTrackChanged(to: model.lyrics.track)
            return false
        }
        return true
    }

    private func use(
        _ hit: LyricsSearchHit,
        for targetTrack: Track,
        generation: UInt,
        timing: LyricTiming? = nil,
        expectedBaseline: LyricsController.ManualAdoptionBaseline? = nil
    ) {
        guard !isPreview, isCurrentSearch(generation, for: targetTrack) else { return }
        if model.lyrics.useLyrics(hit, for: targetTrack, timing: timing, expectedBaseline: expectedBaseline) {
            close()
        } else if !model.isPlayingTrack(targetTrack, generation: trackGeneration) {
            handleTrackChanged(to: model.lyrics.track)
        }
    }

    private func search() {
        let words = query
        guard !isPreview, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let targetTrack = model.lyrics.track else { return }
        // Playback may have changed before SwiftUI delivered onChange.
        guard queryTrack == targetTrack, model.isPlayingTrack(targetTrack, generation: trackGeneration) else {
            handleTrackChanged(to: targetTrack)
            return
        }
        cancelSearch()
        let generation = searchGeneration
        trackChangedNotice = nil
        phase = .searching(targetTrack)
        let shouldIncludeSupplemental = includeSupplemental && model.lyrics.canUseSupplementalManualSearch
        searchTask = Task { @MainActor in
            guard isCurrentSearch(generation, for: targetTrack) else { return }
            let next: Phase
            do {
                try Task.checkCancellation()
                let hits = try await model.lyrics.searchLRCLIB(
                    words,
                    for: targetTrack,
                    includeSupplemental: shouldIncludeSupplemental
                )
                next = .results(hits, target: targetTrack, generation: generation)
            } catch is CancellationError {
                next = .idle
            } catch {
                next = .failed(LyricsController.message(for: error))
            }
            guard isCurrentSearch(generation, for: targetTrack) else { return }
            phase = Task.isCancelled ? .idle : next
            searchTask = nil
        }
    }

    private func close() {
        cancelSearch()
        model.lyrics.showsManualSearch = false
    }
}

private struct ManualLyricsHitRow: View {
    let hit: LyricsSearchHit
    let track: Track
    let existingLyrics: ManualLyricsSearch.ExistingLyricsState
    var matchedSuggestion: LyricAlignment.Suggestion? = nil
    var showsSourceBadge = false
    let onReview: () -> Void
    let onUse: () -> Void

    var body: some View {
        let matches = ManualLyricsSearch.matchesRecording(hit, for: track)
        let canUseDirectly = ManualLyricsSearch.allowsDirectUse(
            hit,
            for: track,
            existingLyrics: existingLyrics
        )
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(hit.title.isEmpty ? tr("（没有歌名）", "(untitled)") : hit.title)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Text(hit.isSynced ? tr("带时间", "Timed") : tr("纯文本", "Plain text"))
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.12), in: Capsule())
                        .foregroundStyle(hit.isSynced ? Color.primary : Color.secondary)
                        .fixedSize()
                    if showsSourceBadge {
                        Text(L10n.service(hit.source))
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    if let matchedSuggestion {
                        Label(
                            tr(
                                "已听中 \(matchedSuggestion.matchedLines) 句 · \(matchedSuggestion.timing.label)",
                                "Matched \(matchedSuggestion.matchedLines) · \(matchedSuggestion.timing.label)"
                            ),
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.green.opacity(0.18), in: Capsule())
                        .foregroundStyle(.green)
                        .fixedSize()
                    }
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                let preview = hit.preview()
                if !preview.isEmpty {
                    Text(preview)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                if let duration = hit.duration, duration.isFinite, (0..<360000).contains(duration) {
                    Text(TimeFormatter.string(duration))
                        .font(.callout)
                        .monospacedDigit()
                }
                if let gap = hit.durationGap(to: track), gap.isFinite, gap < 360000 {
                    // More than a few seconds apart is usually another
                    // recording, whose line times will not fit.
                    Text(gap < 1 ? tr("时长接近", "Similar length") : tr("时长差 \(Int(gap.rounded())) 秒", "Length Δ \(Int(gap.rounded())) s"))
                        .font(.caption2)
                        .foregroundStyle(gap > 4 ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
                }
            }
            if hit.isSynced {
                Button(matches ? tr("对齐…", "Align…") : tr("核对与对齐…", "Check & Align…"), action: onReview)
            } else {
                Button(tr("核对…", "Review…"), action: onReview)
            }
            if canUseDirectly {
                let showsOffsetShift = matchedSuggestion.map { abs($0.timing.offset) >= 0.05 } ?? false
                Button(showsOffsetShift ? tr("用原时间", "Use original") : tr("用这份", "Use"), action: onUse)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            matchedSuggestion != nil ? Color.green.opacity(0.11) : Color.primary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(matchedSuggestion != nil ? Color.green.opacity(0.45) : .clear, lineWidth: 1)
        )
    }

    private var detail: String {
        [hit.artist, hit.album].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Read-only confirmation sheet for plain-text hits whenever metadata/duration
/// is unverified, sync state is unknown (loading/failed), or adopting plain
/// text would replace existing synced lyrics. Observes live baseline changes
/// (late synced auto-lyrics or reloaded manual drafts) and requires explicit
/// re-acknowledgment whenever the underlying song lyrics change while open.
@MainActor
private struct PlainTextLyricsReviewView: View {
    let model: AppModel
    let track: Track
    let generation: UInt
    let hit: LyricsSearchHit
    let initialBaseline: LyricsController.ManualAdoptionBaseline
    let cancel: () -> Void
    let confirm: (LyricsController.ManualAdoptionBaseline) -> Void

    @State private var acknowledgedBaseline: LyricsController.ManualAdoptionBaseline
    @State private var hasInspectedDisk = false
    @State private var diskManualDocument: LyricsDocument?

    init(
        model: AppModel,
        track: Track,
        generation: UInt,
        hit: LyricsSearchHit,
        initialBaseline: LyricsController.ManualAdoptionBaseline,
        cancel: @escaping () -> Void,
        confirm: @escaping (LyricsController.ManualAdoptionBaseline) -> Void
    ) {
        self.model = model
        self.track = track
        self.generation = generation
        self.hit = hit
        self.initialBaseline = initialBaseline
        self.cancel = cancel
        self.confirm = confirm
        _acknowledgedBaseline = State(initialValue: initialBaseline)
        _hasInspectedDisk = State(initialValue: false)
        _diskManualDocument = State(initialValue: nil)
    }

    private var isCurrent: Bool {
        model.isPlayingTrack(track, generation: generation)
    }

    private var needsDiskInspection: Bool {
        model.lyrics.manualAdoptionBaseline(for: track).existingState == .unknown && !hasInspectedDisk
    }

    private var liveBaseline: LyricsController.ManualAdoptionBaseline {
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
        liveBaseline != acknowledgedBaseline
    }

    private var identityMatches: Bool {
        ManualLyricsSearch.matchesRecordingIdentity(hit, for: track)
    }

    private var previewLines: [String] {
        hit.lrc
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        let current = liveBaseline
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 3) {
                Text(tr("核对纯文本歌词", "Review plain-text lyrics"))
                    .font(.headline)
                Text([track.title, track.artist, TimeFormatter.string(track.duration)]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 8) {
                Text(hit.title.isEmpty ? tr("（没有歌名）", "(untitled)") : hit.title)
                    .fontWeight(.medium)
                    .lineLimit(1)
                let meta = [hit.artist, hit.album].filter { !$0.isEmpty }.joined(separator: " · ")
                if !meta.isEmpty {
                    Text(meta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let duration = hit.duration, duration.isFinite, (0..<360000).contains(duration) {
                    Text(TimeFormatter.string(duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if !identityMatches {
                let name = hit.artist.isEmpty ? hit.title : hit.artist
                Label(
                    tr(
                        "这份纯文本歌词来自「\(name)」，歌手、版本或时长不符，请先核对正文。",
                        "This plain-text draft from “\(name)” does not match the artist, version or length. Check the text first."
                    ),
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }
            if current.existingState == .synced {
                Label(
                    tr(
                        "当前歌曲已有带时间歌词。采用纯文本将失去实时滚动同步（原稿会自动备份）。",
                        "This song already has timed lyrics. Adopting plain text will lose live sync (the previous file is backed up)."
                    ),
                    systemImage: "clock.badge.exclamationmark"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            } else if current.existingState == .unknown {
                Label(
                    hasInspectedDisk
                        ? tr(
                            "当前无法确认是否已有带时间歌词（读取中或上次操作失败）。采用纯文本可能覆盖现有同步稿并失去同步。",
                            "Unable to verify whether timed lyrics exist right now. Adopting plain text may overwrite synced lyrics."
                        )
                        : tr(
                            "正在核对本曲磁盘原稿状态…请稍候再确认采用。",
                            "Checking existing lyrics on disk… wait before confirming."
                        ),
                    systemImage: "clock.badge.exclamationmark"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }
            if baselineChanged {
                HStack(spacing: 8) {
                    Label(
                        tr(
                            "当前歌曲的原稿状态已更新，请重新核对警告后再确认采用。",
                            "Current song lyrics changed while this preview was open. Review the updated warning before confirming."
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
                "纯文本歌词没有时间轴，不支持听歌对齐。确认正文无误后再采用。",
                "Plain-text lyrics have no timestamps and cannot be audio-aligned. Confirm the text before saving."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(previewLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(10)
            }
            .frame(minHeight: 120, maxHeight: .infinity)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            Divider()
            HStack(spacing: 10) {
                Button(tr("返回结果", "Back"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Spacer(minLength: 4)
                if model.lyrics.mayTranslateNewImportOnline {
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
                }
                Button(tr("确认用这份", "Use plain text")) {
                    guard isCurrent, !baselineChanged, !needsDiskInspection else { return }
                    confirm(current)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!isCurrent || baselineChanged || needsDiskInspection)
            }
        }
        .padding(18)
        .frame(width: LyricAlignmentView.size.width, height: LyricAlignmentView.size.height)
        .task(id: "\(track.editionStorageKey)|\(needsDiskInspection)") {
            guard needsDiskInspection else { return }
            let doc = await model.lyrics.inspectDiskManualDocument(for: track)
            guard !Task.isCancelled, isCurrent else { return }
            diskManualDocument = doc
            hasInspectedDisk = true
            // When the sheet opened in `.unknown` and the controller itself did
            // not change since opening, adopt the discovered on-disk draft as
            // the active baseline so the exact sync-loss warning is displayed
            // and CAS-locked on confirm. If the sheet opened in a known state
            // and only turned `.unknown` later (or the controller changed),
            // leave `acknowledgedBaseline` untouched so re-acknowledgment is required.
            if initialBaseline.existingState == .unknown,
               model.lyrics.manualAdoptionBaseline(for: track) == initialBaseline {
                acknowledgedBaseline = liveBaseline
            }
        }
        .onChange(of: isCurrent) { _, currentTrack in
            if !currentTrack { cancel() }
        }
    }
}
