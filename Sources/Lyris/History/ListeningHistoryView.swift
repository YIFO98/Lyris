import AppKit
import LyrisKit
import SwiftUI

/// Full "听歌足迹与统计" (Listening Footprint & Statistics) page in Settings.
/// Purely local & offline, styled in Lyris's warm dark glass aesthetic.
struct ListeningHistorySettingsView: View {
    let model: AppModel

    @State private var copiedKey: String?
    @Namespace private var periodLensNamespace
    @Namespace private var sortLensNamespace

    var body: some View {
        @Bindable var preferences = model.preferences
        @Bindable var history = model.history
        let summary = history.summary

        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                headerCard(preferences: preferences, history: history, summary: summary)
                filterBar(history: history)
                statsGrid(summary: summary)
                if summary.totalPlays > 0 {
                    rankingsCard(summary: summary)
                }
                tracksSection(history: history, summary: summary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .onAppear {
            history.refreshFromDisk(quiet: true)
        }
    }

    // MARK: - 1. Header & Finder Controls

    private func headerCard(
        preferences: Preferences,
        history: ListeningHistoryController,
        summary: ListeningStatsSummary
    ) -> some View {
        @Bindable var preferences = preferences
        return FootprintGlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Text(tr("记录本机听歌历史", "Record local listening history"))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(tr("纯本机离线", "100% Local"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(BrandBackdrop.teal)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(BrandBackdrop.teal.opacity(0.16))
                                        .overlay(Capsule().strokeBorder(BrandBackdrop.teal.opacity(0.35), lineWidth: 0.5))
                                )
                        }
                        Text(tr(
                            "仅存本机 Application Support/Lyris/History/（一首歌一份可读 JSON），0 联网、0 上传，绝不混入共享译文库；实际播放满 30 秒（或短曲半首）才记 1 次，单曲循环重播满阈值自动 +1。",
                            "Saved only under Application Support/Lyris/History/ (one readable JSON per song) with zero network or uploads, and never included in shared translation packs. Counts 1 play after 30s (or 50% of short tracks); Repeat One increments automatically."
                        ))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.64))
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: $preferences.recordsListeningHistory)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(BrandBackdrop.coral)
                }

                Rectangle()
                    .fill(.white.opacity(0.10))
                    .frame(height: 0.5)

                HStack(spacing: 8) {
                    Button {
                        history.revealInFinder()
                    } label: {
                        Label(tr("在访达中查看原件", "Show Originals in Finder"), systemImage: "folder")
                    }
                    .buttonStyle(ChipButtonStyle())
                    .help(tr(
                        "打开 History 文件夹；把不想留的歌曲 JSON 拖进废纸篓后，点右侧「刷新」即可立刻重算",
                        "Open the History folder; move unwanted song JSON files to the Trash, then click Refresh to recalculate"
                    ))

                    Button {
                        history.refreshFromDisk(quiet: false)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .semibold))
                                .rotationEffect(.degrees(Double(history.refreshRevision) * 360))
                                .animation(.spring(response: 0.45, dampingFraction: 0.72), value: history.refreshRevision)
                            Text(tr("刷新", "Refresh"))
                        }
                    }
                    .buttonStyle(ChipButtonStyle())
                    .disabled(history.isRefreshing)
                    .help(tr("按硬盘现存 JSON 原件立刻重算列表、临时歌单与全部统计", "Recalculate lists, recent queue, and all statistics from disk originals"))

                    Spacer(minLength: 6)

                    Button {
                        history.clearCurrentRange()
                    } label: {
                        Label(tr("清理该范围…", "Clear Range…"), systemImage: "trash")
                    }
                    .buttonStyle(ChipButtonStyle())
                    .disabled(summary.items.isEmpty)
                    .help(tr(
                        "仅把当前所选时间范围内的记录移入系统废纸篓，不误伤更早历史",
                        "Move only records inside the selected range to the Trash without affecting earlier history"
                    ))

                    Button {
                        history.exportCurrentView()
                    } label: {
                        Label(tr("导出当前范围…", "Export Range…"), systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(FootprintAccentButtonStyle())
                    .disabled(summary.items.isEmpty)
                    .help(tr(
                        "按当前所选时间范围导出为 .csv / .md / .m3u8 / .json，并可选导出后保留或移入废纸篓",
                        "Export the selected period as .csv / .md / .m3u8 / .json, with an option to keep or move those records to the Trash"
                    ))
                }

                if let message = history.statusMessage {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(BrandBackdrop.teal)
                        Text(message)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(.white.opacity(0.07))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
                            )
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    // MARK: - 2. Filters & Sort

    private func filterBar(history: ListeningHistoryController) -> some View {
        @Bindable var history = history
        return FootprintGlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(tr("范围", "Range"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                        .frame(width: 42, alignment: .leading)
                    HStack(spacing: 5) {
                        ForEach(ListeningTimeRange.allCases) { range in
                            let selected = history.selectedRange == range
                            Button {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.76)) {
                                    history.selectedRange = range
                                }
                            } label: {
                                Text(range.title)
                                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .frame(maxWidth: .infinity)
                                    .foregroundStyle(.white.opacity(selected ? 1 : 0.8))
                                    .background {
                                        if selected {
                                            PrismLensPill(cornerRadius: 12, accent: BrandBackdrop.coral)
                                                .matchedGeometryEffect(id: "historyPeriodLens", in: periodLensNamespace)
                                        } else {
                                            Capsule()
                                                .fill(.white.opacity(0.08))
                                                .overlay(Capsule().strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
                                        }
                                    }
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .noKeyboardFocus()
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text(tr("来源", "Player"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                        .frame(width: 42, alignment: .leading)
                    HStack(spacing: 5) {
                        ForEach(ListeningSourceFilter.allCases) { filter in
                            Button(filter.title) {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    history.sourceFilter = filter
                                }
                            }
                            .buttonStyle(ChipButtonStyle(selected: history.sourceFilter == filter))
                        }
                    }
                    Spacer(minLength: 4)
                }

                Text(tr(
                    "统计、明细、导出与「清理该范围」均按上方时间段生效；本机记录长期保留，不会自动过期清空。",
                    "Stats, list, export, and Clear Range follow this period; local records stay on this Mac permanently and never auto-expire."
                ))
                .font(.system(size: 10.8))
                .foregroundStyle(.white.opacity(0.50))
                .padding(.leading, 48)
            }
        }
    }

    // MARK: - 3. Offline Statistics Cards

    private func statsGrid(summary: ListeningStatsSummary) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                MetricTile(
                    icon: "play.circle.fill",
                    accent: BrandBackdrop.coral,
                    title: tr("累计播放次数", "Total Plays"),
                    value: tr("\(summary.totalPlays) 次", "\(summary.totalPlays)"),
                    subtitle: summary.range.title
                )
                MetricTile(
                    icon: "music.quarternote.3",
                    accent: BrandBackdrop.magenta,
                    title: tr("听过不同曲目数", "Unique Tracks"),
                    value: tr("\(summary.uniqueTracks) 首", "\(summary.uniqueTracks)"),
                    subtitle: summary.sourceFilter == .all
                        ? tr("跨播放器合计", "Across players")
                        : summary.sourceFilter.title
                )
            }
            HStack(spacing: 10) {
                MetricTile(
                    icon: "clock.fill",
                    accent: Color(red: 1.0, green: 0.74, blue: 0.36),
                    title: tr("累计听歌时长", "Listening Time"),
                    value: ListeningDurationFormatter.string(seconds: summary.totalListenedSeconds),
                    subtitle: summary.totalPlays > 0
                        ? tr("按实际播放秒数累计", "Actual audio time played")
                        : tr("暂无播放记录", "No plays in period")
                )
                SourceShareTile(summary: summary)
            }
        }
    }

    // MARK: - 4. Top 5 Tracks & Top 3 Artists Leaderboards

    private func rankingsCard(summary: ListeningStatsSummary) -> some View {
        FootprintGlassCard(padding: 12) {
            HStack(alignment: .top, spacing: 14) {
                if !summary.topTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Label(tr("循环最多单曲 Top 5", "Top 5 Tracks"), systemImage: "repeat.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                            Spacer()
                            Text(summary.range.title)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.48))
                        }
                        ForEach(Array(summary.topTracks.enumerated()), id: \.element.id) { index, item in
                            LeaderboardBarRow(
                                rank: index + 1,
                                title: item.title,
                                subtitle: item.artist.isEmpty ? item.source.displayName : item.artist,
                                trailing: tr("\(item.periodPlays) 次", "\(item.periodPlays)×"),
                                proportion: item.proportion,
                                colors: [BrandBackdrop.coral, BrandBackdrop.magenta]
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !summary.topTracks.isEmpty && !summary.topArtists.isEmpty {
                    Rectangle()
                        .fill(.white.opacity(0.10))
                        .frame(width: 0.5)
                        .padding(.vertical, 2)
                }

                if !summary.topArtists.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Label(tr("最常听歌手 Top 3", "Top 3 Artists"), systemImage: "person.wave.2.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                            Spacer()
                            Text(tr("次数与时长", "Plays & time"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.48))
                        }
                        ForEach(Array(summary.topArtists.enumerated()), id: \.element.id) { index, artist in
                            LeaderboardBarRow(
                                rank: index + 1,
                                title: artist.artist,
                                subtitle: tr(
                                    "\(artist.uniqueTracks) 首",
                                    artist.uniqueTracks == 1 ? "1 track" : "\(artist.uniqueTracks) tracks"
                                ),
                                trailing: tr(
                                    "\(artist.periodPlays) 次 · \(ListeningDurationFormatter.string(seconds: artist.periodListenedSeconds))",
                                    "\(artist.periodPlays)× · \(ListeningDurationFormatter.string(seconds: artist.periodListenedSeconds))"
                                ),
                                proportion: artist.proportion,
                                colors: [BrandBackdrop.teal, BrandBackdrop.coral.opacity(0.85)]
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - 5. Detailed Footprint List

    private func tracksSection(
        history: ListeningHistoryController,
        summary: ListeningStatsSummary
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(tr("听歌足迹明细（\(summary.items.count) 首）", "Listening Footprint (\(summary.items.count))"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))

                Spacer(minLength: 8)

                // Direct one-click segmented sort switch right above the list it reorders.
                HStack(spacing: 3) {
                    ForEach(ListeningSortOrder.allCases) { order in
                        let selected = history.sortOrder == order
                        Button {
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                                history.sortOrder = order
                            }
                        } label: {
                            Text(order.title)
                                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                .foregroundStyle(.white.opacity(selected ? 1 : 0.72))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background {
                                    if selected {
                                        PrismLensPill(
                                            cornerRadius: 11,
                                            accent: order == .mostPlayed ? BrandBackdrop.coral : BrandBackdrop.teal
                                        )
                                        .matchedGeometryEffect(id: "historySortLens", in: sortLensNamespace)
                                    }
                                }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .noKeyboardFocus()
                    }
                }
                .padding(2.5)
                .background(
                    Capsule()
                        .fill(.white.opacity(0.08))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.11), lineWidth: 0.5))
                )
            }
            .padding(.horizontal, 4)

            if summary.items.isEmpty {
                FootprintGlassCard {
                    VStack(spacing: 8) {
                        Image(systemName: "waveform.badge.magnifyingglass")
                            .font(.system(size: 26))
                            .foregroundStyle(.white.opacity(0.45))
                        Text(tr("当前筛选范围内还没有听歌记录", "No listening records in this filter range"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                        Text(tr(
                            "在 Apple Music 或 Spotify 实际播放一首歌满 30 秒（短曲满半首），记录就会自动保存在本机。",
                            "Play any song in Apple Music or Spotify for at least 30 seconds (or 50% of a short song) to record it locally."
                        ))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.58))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                }
            } else {
                FootprintGlassCard(padding: 6) {
                    VStack(spacing: 2) {
                        ForEach(Array(summary.items.enumerated()), id: \.element.id) { index, item in
                            FootprintTrackRow(
                                model: model,
                                item: item,
                                rank: index + 1,
                                sortOrder: history.sortOrder,
                                isCopied: copiedKey == item.id,
                                onCopied: {
                                    copiedKey = item.id
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .seconds(1.4))
                                        if copiedKey == item.id { copiedKey = nil }
                                    }
                                }
                            )
                            if index + 1 < summary.items.count {
                                Rectangle()
                                    .fill(.white.opacity(0.07))
                                    .frame(height: 0.5)
                                    .padding(.horizontal, 10)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Subviews

private struct FootprintGlassCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                shape.fill(.white.opacity(0.065))
                shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
            }
    }
}

private struct FootprintAccentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .background(
                Capsule().fill(
                    BrandBackdrop.coral.opacity(
                        !isEnabled ? 0.22 : (configuration.isPressed ? 0.68 : 0.88)
                    )
                )
            )
            .overlay(
                Capsule().strokeBorder(.white.opacity(isEnabled ? 0.28 : 0.08), lineWidth: 0.5)
            )
            .foregroundStyle(.white.opacity(isEnabled ? 1 : 0.42))
            .contentShape(Capsule())
    }
}

private struct MetricTile: View {
    let icon: String
    let accent: Color
    let title: String
    let value: String
    let subtitle: String

    var body: some View {
        FootprintGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }
                Text(value)
                    .font(.system(size: 20, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
            }
        }
    }
}

private struct SourceShareTile: View {
    let summary: ListeningStatsSummary

    var body: some View {
        let amPct = Int((summary.appleMusicShare * 100).rounded())
        let spPct = max(0, 100 - amPct)
        let hasPlays = (summary.appleMusicPlays + summary.spotifyPlays) > 0

        return FootprintGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "chart.pie.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(BrandBackdrop.teal)
                    Text(tr("来源占比", "Player Sources"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }

                if hasPlays {
                    HStack(spacing: 10) {
                        HStack(spacing: 4) {
                            Circle().fill(BrandBackdrop.coral).frame(width: 6, height: 6)
                            Text("Apple Music \(amPct)%")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        }
                        HStack(spacing: 4) {
                            Circle().fill(BrandBackdrop.teal).frame(width: 6, height: 6)
                            Text("Spotify \(spPct)%")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                    GeometryReader { proxy in
                        let totalW = max(proxy.size.width, 1)
                        let amW = totalW * CGFloat(summary.appleMusicShare)
                        HStack(spacing: 2) {
                            if summary.appleMusicPlays > 0 {
                                Capsule()
                                    .fill(BrandBackdrop.coral)
                                    .frame(width: max(6, summary.spotifyPlays > 0 ? amW - 1 : totalW))
                            }
                            if summary.spotifyPlays > 0 {
                                Capsule()
                                    .fill(BrandBackdrop.teal)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .frame(height: 6)

                    Text(tr(
                        "Apple Music \(summary.appleMusicPlays) 次 · Spotify \(summary.spotifyPlays) 次",
                        "Apple Music \(summary.appleMusicPlays) · Spotify \(summary.spotifyPlays)"
                    ))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
                } else {
                    Text("—")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white.opacity(0.5))
                    Text(tr("Apple Music / Spotify", "Apple Music / Spotify"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
        }
    }
}

private struct LeaderboardBarRow: View {
    let rank: Int
    let title: String
    let subtitle: String
    let trailing: String
    let proportion: Double
    let colors: [Color]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("\(rank)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(rank == 1 ? colors[0] : .white.opacity(0.55))
                    .frame(width: 16, alignment: .leading)
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.52))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(trailing)
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.84))
                    .fixedSize()
            }

            GeometryReader { proxy in
                let fraction = min(1, max(0.04, proportion))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.08))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: colors,
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: proxy.size.width * CGFloat(fraction))
                }
            }
            .frame(height: 5)
            .padding(.leading, 24)
        }
    }
}

private struct FootprintTrackRow: View {
    let model: AppModel
    let item: ListeningTrackSummary
    let rank: Int
    let sortOrder: ListeningSortOrder
    let isCopied: Bool
    let onCopied: () -> Void

    @State private var hovering = false

    var body: some View {
        let record = item.record
        let emphasizesPlays = sortOrder == .mostPlayed
        HStack(spacing: 10) {
            if emphasizesPlays {
                Text("#\(rank)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(rank <= 3 ? BrandBackdrop.coral : .white.opacity(0.45))
                    .frame(width: 24, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineLimit(1)
                    SourceBadge(source: item.source)
                }
                Text(artistAlbumLine)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if hovering {
                HStack(spacing: 6) {
                    RowIconButton(
                        symbol: "play.fill",
                        helpText: item.source == .appleMusic
                            ? tr("重播资料库曲目（在线流媒体则打开「音乐」搜索）", "Replay Library song (or search in Music)")
                            : tr("在 Spotify 重播", "Replay in Spotify")
                    ) {
                        model.history.replay(item, using: model)
                    }

                    RowIconButton(
                        symbol: isCopied ? "checkmark" : "doc.on.doc",
                        tint: isCopied ? BrandBackdrop.teal : nil,
                        helpText: tr("复制「\(record.copyTitleArtist)」", "Copy “\(record.copyTitleArtist)”")
                    ) {
                        model.history.copyTitleArtist(record)
                        onCopied()
                    }

                    if item.source == .appleMusic {
                        RowIconButton(
                            symbol: "magnifyingglass",
                            helpText: tr("在「音乐」App 搜索", "Search in Music app")
                        ) {
                            model.history.searchInMusicApp(record)
                        }
                    } else {
                        RowIconButton(
                            symbol: "magnifyingglass",
                            helpText: tr("在 Spotify 搜索", "Search in Spotify")
                        ) {
                            model.history.searchInSpotifyApp(record)
                        }
                    }

                    RowIconButton(
                        symbol: "folder",
                        helpText: tr("在访达中定位此 JSON 原件", "Reveal this JSON original in Finder")
                    ) {
                        model.history.revealInFinder(selecting: item.fileURL)
                    }
                }
                .transition(.opacity)
            }

            VStack(alignment: .trailing, spacing: 2) {
                Text(tr(
                    "本周期播了 \(item.periodPlays) 次（总计 \(item.totalPlays) 次）",
                    "Played \(item.periodPlays)× in period (\(item.totalPlays)× total)"
                ))
                .font(.system(size: 11.5, weight: emphasizesPlays ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(emphasizesPlays ? BrandBackdrop.coral : .white.opacity(0.84))
                .lineLimit(1)

                Text(HistoryTimestampFormatter.string(item.lastPlayedAt))
                    .font(.system(size: 10.5, weight: emphasizesPlays ? .regular : .medium).monospacedDigit())
                    .foregroundStyle(emphasizesPlays ? .white.opacity(0.46) : BrandBackdrop.teal.opacity(0.92))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.white.opacity(hovering ? 0.08 : 0))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button {
                model.history.replay(item, using: model)
            } label: {
                Label(
                    item.source == .appleMusic
                        ? tr("重播（资料库曲目）", "Replay (Library track)")
                        : tr("在 Spotify 重播", "Replay in Spotify"),
                    systemImage: "play.fill"
                )
            }
            Button {
                model.history.copyTitleArtist(record)
                onCopied()
            } label: {
                Label(tr("复制「歌名 - 歌手」", "Copy “Title - Artist”"), systemImage: "doc.on.doc")
            }
            if item.source == .appleMusic {
                Button {
                    model.history.searchInMusicApp(record)
                } label: {
                    Label(tr("在「音乐」App 搜索", "Search in Music App"), systemImage: "magnifyingglass")
                }
            } else {
                Button {
                    model.history.searchInSpotifyApp(record)
                } label: {
                    Label(tr("在 Spotify 搜索", "Search in Spotify"), systemImage: "magnifyingglass")
                }
            }
            Divider()
            Button {
                model.history.revealInFinder(selecting: item.fileURL)
            } label: {
                Label(tr("在访达中定位原件", "Reveal Original in Finder"), systemImage: "folder")
            }
            Button(role: .destructive) {
                model.history.trashTrack(item)
            } label: {
                Label(tr("将这首歌的原件移入废纸篓", "Move Original to Trash"), systemImage: "trash")
            }
        }
    }

    private var artistAlbumLine: String {
        let artist = item.artist.isEmpty ? tr("未知歌手", "Unknown Artist") : item.artist
        let album = item.album.trimmingCharacters(in: .whitespacesAndNewlines)
        return album.isEmpty ? artist : "\(artist) · \(album)"
    }
}

struct SourceBadge: View {
    let source: PlayerSource
    var compact = false

    var body: some View {
        let accent = source == .appleMusic ? BrandBackdrop.coral : BrandBackdrop.teal
        let text = compact ? (source == .appleMusic ? "AM" : "SP") : source.displayName
        Text(text)
            .font(.system(size: compact ? 9 : 10, weight: .semibold))
            .foregroundStyle(accent)
            .padding(.horizontal, compact ? 4.5 : 6)
            .padding(.vertical, compact ? 1 : 1.5)
            .background(
                Capsule()
                    .fill(accent.opacity(0.16))
                    .overlay(Capsule().strokeBorder(accent.opacity(0.32), lineWidth: 0.5))
            )
            .fixedSize()
    }
}

private struct RowIconButton: View {
    let symbol: String
    var tint: Color? = nil
    let helpText: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint ?? .white.opacity(hovering ? 1 : 0.78))
                .frame(width: 24, height: 24)
                .background(
                    Circle().fill(.white.opacity(hovering ? 0.16 : 0.08))
                )
        }
        .buttonStyle(.plain)
        .noKeyboardFocus()
        .onHover { hovering = $0 }
        .help(helpText)
    }
}

enum HistoryTimestampFormatter {
    static func string(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            return tr("今天 \(formatter.string(from: date))", "Today \(formatter.string(from: date))")
        }
        if calendar.isDateInYesterday(date) {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            return tr("昨天 \(formatter.string(from: date))", "Yesterday \(formatter.string(from: date))")
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let formatter = DateFormatter()
        formatter.dateFormat = sameYear ? "MM-dd HH:mm" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    static func shortQueueString(_ date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
        } else {
            formatter.dateFormat = "MM-dd"
        }
        return formatter.string(from: date)
    }
}
