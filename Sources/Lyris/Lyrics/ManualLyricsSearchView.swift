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
        case searching
        case results([LyricsSearchHit])
        case failed(String)
    }

    @State private var query: String
    @State private var phase: Phase
    @State private var searchTask: Task<Void, Never>?
    private let isPreview: Bool

    /// `previewHits` shows fixed results without asking LRCLIB, for the CI
    /// preview images.
    init(model: AppModel, previewQuery: String = "", previewHits: [LyricsSearchHit]? = nil) {
        self.model = model
        _query = State(initialValue: previewQuery)
        _phase = State(initialValue: previewHits.map(Phase.results) ?? .idle)
        isPreview = previewHits != nil
    }

    var body: some View {
        let track = model.lyrics.track
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(tr("手动搜索 LRCLIB", "Search LRCLIB by hand"))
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
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            results(for: track)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(alignment: .firstTextBaseline) {
                Text(tr(
                    "选中的歌词和导入的 LRC 一样保存在本机，以后这首歌都用它；想换回自动结果，在「…」菜单里选「删除导入的歌词」。",
                    "The lyrics you pick are kept on this Mac like an imported LRC file and used for this song from now on. To go back to the automatic result, choose “Delete imported lyrics” in the “…” menu."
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
        .frame(width: 540, height: 460)
        .onAppear {
            guard !isPreview, query.isEmpty, let track else { return }
            query = [TextNormalizer.primaryTitle(track.title), TextNormalizer.primaryArtist(track.artist)]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            search()
        }
        .onDisappear { searchTask?.cancel() }
    }

    @ViewBuilder
    private func results(for track: Track?) -> some View {
        switch phase {
        case .idle:
            Color.clear
        case .searching:
            ProgressView(tr("正在搜索…", "Searching…"))
        case .failed(let message):
            ContentUnavailableView {
                Label(tr("搜索失败", "Search failed"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            }
        case .results(let hits):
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
                            ManualLyricsHitRow(hit: hit, track: track) {
                                model.lyrics.useLyrics(hit)
                                close()
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func search() {
        let words = query.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return }
        searchTask?.cancel()
        phase = .searching
        searchTask = Task {
            do {
                let hits = try await model.lyrics.searchLRCLIB(words)
                guard !Task.isCancelled else { return }
                phase = .results(hits)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(LyricsController.message(for: error))
            }
        }
    }

    private func close() {
        model.lyrics.showsManualSearch = false
    }
}

private struct ManualLyricsHitRow: View {
    let hit: LyricsSearchHit
    let track: Track?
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
