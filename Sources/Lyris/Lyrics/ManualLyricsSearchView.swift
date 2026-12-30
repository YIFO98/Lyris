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
        case results([LyricsSearchHit], target: Track, generation: UInt)
        case failed(String)
    }

    @State private var query: String
    @State private var queryTrack: Track?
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
        if let previewHits {
            let previewTrack = model.lyrics.track ?? Track(id: "preview", title: previewQuery, artist: "", album: "", duration: 0)
            _phase = State(initialValue: .results(previewHits, target: previewTrack, generation: 0))
            isPreview = true
        } else {
            _phase = State(initialValue: .idle)
            isPreview = false
        }
    }

    var body: some View {
        let track = model.lyrics.track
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
                TextField(tr("歌名、歌手，换英文名或罗马音试试", "Title, artist; try the English or romanized name"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(search)
                Button(tr("搜索", "Search"), action: search)
                    .keyboardShortcut(.defaultAction)
                    .disabled(track == nil || query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack(spacing: 10) {
                Text(tr(
                    "点击「搜索」后将发送上方搜索词到 LRCLIB 公开词库。",
                    "Clicking Search sends your query to the public LRCLIB catalogue."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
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
            HStack(alignment: .firstTextBaseline) {
                Text(tr(
                    "选中的歌词和导入的 LRC 一样保存在本机，以后这首歌都用它；想换回自动结果，在「…」菜单里选「移除本曲导入稿（保留备份）」。",
                    "The lyrics you pick are kept on this Mac like an imported LRC file and used for this song from now on. To go back to the automatic result, choose “Remove This Song’s Import (Keep Backup)” in the “…” menu."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button(tr("关闭", "Close")) { close() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 540, height: 470)
        .onAppear {
            guard !isPreview else { return }
            if track != queryTrack {
                handleTrackChanged(to: track)
            } else if query.isEmpty, let track {
                query = Self.suggestedQuery(for: track)
            }
        }
        .onChange(of: model.lyrics.track) { _, nextTrack in
            guard !isPreview, nextTrack == model.lyrics.track, nextTrack != queryTrack else { return }
            handleTrackChanged(to: nextTrack)
        }
        .onDisappear { cancelSearch() }
    }

    private static func suggestedQuery(for track: Track) -> String {
        [TextNormalizer.primaryTitle(track.title), TextNormalizer.primaryArtist(track.artist)]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func cancelSearch() {
        guard !isPreview else { return }
        searchGeneration &+= 1
        searchTask?.cancel()
        searchTask = nil
        phase = .idle
    }

    private func handleTrackChanged(to nextTrack: Track?) {
        cancelSearch()
        queryTrack = nextTrack
        if let nextTrack {
            query = Self.suggestedQuery(for: nextTrack)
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
        case .results(let hits, let targetTrack, let generation):
            if hits.isEmpty {
                ContentUnavailableView {
                    Label(tr("没有结果", "No results"), systemImage: "text.magnifyingglass")
                } description: {
                    Text(tr("换个写法再搜：只留歌名、用英文名或罗马音、去掉括号里的版本说明。", "Try another spelling: the title alone, the English or romanized name, or without the version note in brackets."))
                }
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 6) {
                        ForEach(hits) { hit in
                            ManualLyricsHitRow(
                                hit: hit,
                                track: targetTrack,
                                showsSourceBadge: includeSupplemental || hit.source != LRCLIBProvider.sourceName
                            ) {
                                use(hit, for: targetTrack, generation: generation)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // Match the controller's full Track check. Distinct credits can share
    // a storage key, and a late callback can arrive after a return to the song.
    private func isCurrentSearch(_ generation: UInt, for targetTrack: Track) -> Bool {
        guard generation == searchGeneration else { return false }
        guard model.lyrics.track == targetTrack else {
            handleTrackChanged(to: model.lyrics.track)
            return false
        }
        return true
    }

    private func use(_ hit: LyricsSearchHit, for targetTrack: Track, generation: UInt) {
        guard !isPreview, isCurrentSearch(generation, for: targetTrack) else { return }
        if model.lyrics.useLyrics(hit, for: targetTrack) {
            close()
        } else {
            handleTrackChanged(to: model.lyrics.track)
        }
    }

    private func search() {
        let words = query.trimmingCharacters(in: .whitespaces)
        guard !isPreview, !words.isEmpty, let targetTrack = model.lyrics.track else { return }
        // Playback may have changed before SwiftUI delivered onChange.
        guard queryTrack == targetTrack else {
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
    let track: Track?
    var showsSourceBadge = false
    let onUse: () -> Void

    var body: some View {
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
                if let duration = hit.duration {
                    Text(TimeFormatter.string(duration))
                        .font(.callout)
                        .monospacedDigit()
                }
                if let gap = track.flatMap({ hit.durationGap(to: $0) }) {
                    // More than a few seconds apart is usually another
                    // recording, whose line times will not fit.
                    Text(gap < 1 ? tr("时长一致", "Same length") : tr("差 \(Int(gap.rounded())) 秒", "\(Int(gap.rounded())) s apart"))
                        .font(.caption2)
                        .foregroundStyle(gap > 4 ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
                }
            }
            Button(tr("用这份", "Use"), action: onUse)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var detail: String {
        [hit.artist, hit.album].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
