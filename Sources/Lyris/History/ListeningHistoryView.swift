import AppKit
import LyrisKit
import SwiftUI

/// Full "听歌足迹与统计" (Listening Footprint & Statistics) page in Settings.
/// Purely local & offline, styled in Lyris's warm dark glass aesthetic.
struct ListeningHistorySettingsView: View {
    let model: AppModel

    private static let tracksPerPage = 50

    @State private var copiedKey: String?
    @State private var isTracksExpanded = false
    @State private var isRankingsExpanded = false
    @State private var searchQuery = ""
    @State private var pageIndex = 0
    @Namespace private var sortLensNamespace

    var body: some View {
        @Bindable var preferences = model.preferences
        @Bindable var history = model.history
        let availability = history.sourceAvailability
        let summary = history.summary(
            topTracksLimit: isRankingsExpanded ? 20 : ListeningHistoryAnalytics.topTracksLimit,
            topArtistsLimit: isRankingsExpanded ? 10 : ListeningHistoryAnalytics.topArtistsLimit,
            availability: availability
        )

        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                headerCard(preferences: preferences, history: history)
                filterAndActionsCard(history: history, summary: summary, availability: availability)
                statsGrid(summary: summary, availability: availability)
                if summary.totalPlays > 0 {
                    rankingsCard(summary: summary)
                }
                tracksSection(history: history, summary: summary, availability: availability)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .onAppear {
            history.reconcileSourceFilter()
            history.refreshFromDisk(quiet: true)
        }
        .onChange(of: history.selectedRange) { _, _ in pageIndex = 0 }
        .onChange(of: history.sourceFilter) { _, _ in pageIndex = 0 }
        .onChange(of: history.sortOrder) { _, _ in pageIndex = 0 }
        .onChange(of: searchQuery) { _, _ in pageIndex = 0 }
    }

    // MARK: - 1. Local Recording Switch & Finder Originals

    private func headerCard(
        preferences: Preferences,
        history: ListeningHistoryController
    ) -> some View {
        @Bindable var preferences = preferences
        return FootprintGlassCard {
            VStack(alignment: .leading, spacing: 11) {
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
                            "仅存本机 Application Support/Lyris/History/（一首歌一份可读 JSON，长期保留不自动清空），0 联网、0 上传；播放满 30 秒或短曲半首才记 1 次，单曲循环自动 +1。",
                            "Saved permanently under Application Support/Lyris/History/ (one readable JSON per song, never auto-deleted) with zero network or uploads. Counts 1 play after 30s (or 50% of short tracks); Repeat One increments automatically."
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
                        "打开 History 文件夹；在访达把不想留的 JSON 拖进废纸篓后，点右侧「刷新」即可立刻重算",
                        "Open the History folder; drag unwanted song JSON files to the Trash, then click Refresh to recalculate"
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

                    Text(tr("原件在访达手动删后点刷新同步", "Refresh after deleting files in Finder"))
                        .font(.system(size: 10.8))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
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

    // MARK: - 2. Scope Selection (Top) -> Scoped Actions (Directly Below)

    private func filterAndActionsCard(
        history: ListeningHistoryController,
        summary: ListeningStatsSummary,
        availability: ListeningHistoryAnalytics.SourceAvailability
    ) -> some View {
        @Bindable var history = history
        let rangeTitle = history.selectedRange.title
        let scopeTag: String = (!availability.showsSourceSelector || summary.sourceFilter == .all)
            ? rangeTitle
            : "\(rangeTitle) · \(summary.sourceFilter.title)"

        return FootprintGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Text(tr("范围", "Range"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                        .frame(width: 42, alignment: .leading)
                    PrismSlidingLensBar(
                        options: Array(ListeningTimeRange.allCases),
                        selection: $history.selectedRange,
                        cornerRadius: 13,
                        spacing: 5,
                        accent: BrandBackdrop.coral,
                        commitsLiveWhileDragging: true
                    ) { range, isSelected, isHovering in
                        Text(range.title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .foregroundStyle(.white.opacity(isSelected ? 1 : (isHovering ? 0.94 : 0.78)))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background {
                                if !isSelected {
                                    Capsule()
                                        .fill(.white.opacity(0.07))
                                        .overlay(Capsule().strokeBorder(.white.opacity(0.10), lineWidth: 0.5))
                                }
                            }
                    }
                    .frame(height: 27)
                }

                if availability.showsSourceSelector {
                    HStack(spacing: 8) {
                        Text(tr("来源", "Player"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.58))
                            .frame(width: 42, alignment: .leading)
                        HStack(spacing: 5) {
                            ForEach(availability.availableFilters) { filter in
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
                }

                Rectangle()
                    .fill(.white.opacity(0.10))
                    .frame(height: 0.5)

                // Scoped actions live directly below the Range + Player selectors so cause -> effect is immediate.
                HStack(spacing: 8) {
                    Text(tr(
                        "已选「\(scopeTag)」· \(summary.uniqueTracks) 首 / \(summary.totalPlays) 次",
                        "Selected “\(scopeTag)” · \(summary.uniqueTracks) tracks / \(summary.totalPlays) plays"
                    ))
                    .font(.system(size: 11.2, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                    .truncationMode(.tail)

                    Spacer(minLength: 6)

                    Button {
                        history.clearCurrentRange()
                    } label: {
                        Label(
                            tr("清理\(rangeTitle)", "Clear \(rangeTitle)"),
                            systemImage: "trash"
                        )
                    }
                    .buttonStyle(ChipButtonStyle())
                    .disabled(summary.items.isEmpty)
                    .help(tr(
                        "仅将「\(scopeTag)」内的记录移入系统废纸篓（确认后生效，不误伤更早历史）",
                        "Move only records in “\(scopeTag)” to the Trash after confirmation, keeping earlier history intact"
                    ))

                    Button {
                        history.exportCurrentView()
                    } label: {
                        Label(
                            tr("导出\(rangeTitle)", "Export \(rangeTitle)"),
                            systemImage: "square.and.arrow.up"
                        )
                    }
                    .buttonStyle(FootprintAccentButtonStyle())
                    .disabled(summary.items.isEmpty)
                    .help(tr(
                        "将「\(scopeTag)」导出为 .csv / .md / .m3u8 / .json，并可选导出后保留或移入废纸篓",
                        "Export “\(scopeTag)” as .csv / .md / .m3u8 / .json, optionally moving cleared records to the Trash"
                    ))
                }
            }
        }
    }

    // MARK: - 3. Offline Statistics Cards

    private func statsGrid(
        summary: ListeningStatsSummary,
        availability: ListeningHistoryAnalytics.SourceAvailability
    ) -> some View {
        let tracksSubtitle: String = {
            if !availability.showsSourceSelector {
                return availability.showsAppleMusic ? "Apple Music" : "Spotify"
            }
            return summary.sourceFilter == .all
                ? tr("跨播放器合计", "Across players")
                : summary.sourceFilter.title
        }()
        return VStack(spacing: 10) {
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
                    subtitle: tracksSubtitle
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
                SourceShareTile(summary: summary, availability: availability)
            }
        }
    }

    // MARK: - 4. Top Tracks & Top Artists Leaderboards (Top 5/3 default, fixed-scroll Top 20/10 on demand)

    private func rankingsCard(summary: ListeningStatsSummary) -> some View {
        let canExpandMore = summary.uniqueTracks > ListeningHistoryAnalytics.topTracksLimit
            || summary.topArtists.count >= ListeningHistoryAnalytics.topArtistsLimit
        let tracksHeader = isRankingsExpanded
            ? tr("循环最多单曲 Top \(summary.topTracks.count)", "Top \(summary.topTracks.count) Tracks")
            : tr("循环最多单曲 Top 5", "Top 5 Tracks")
        let artistsHeader = isRankingsExpanded
            ? tr("最常听歌手 Top \(summary.topArtists.count) · 按时长", "Top \(summary.topArtists.count) Artists · by time")
            : tr("最常听歌手 Top 3 · 按时长", "Top 3 Artists · by time")

        return FootprintGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Label(
                        tr("周期排行 · \(summary.range.title)", "Leaderboards · \(summary.range.title)"),
                        systemImage: "trophy.fill"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))

                    Spacer()

                    if canExpandMore {
                        Button {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                                isRankingsExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(isRankingsExpanded
                                    ? tr("收起至 Top 5 / 3", "Compact Top 5 / 3")
                                    : tr("展开 Top 20 / 10", "Expand Top 20 / 10"))
                                Image(systemName: isRankingsExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9, weight: .bold))
                            }
                        }
                        .buttonStyle(ChipButtonStyle())
                    }
                }

                let columns = HStack(alignment: .top, spacing: 14) {
                    if !summary.topTracks.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(tracksHeader)
                                .font(.system(size: 11.2, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.68))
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
                                Text(artistsHeader)
                                    .font(.system(size: 11.2, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.68))
                                Spacer()
                                Text(tr("点歌手筛明细", "Click to filter"))
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white.opacity(0.42))
                            }
                            ForEach(Array(summary.topArtists.enumerated()), id: \.element.id) { index, artist in
                                Button {
                                    withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                                        searchQuery = artist.artist
                                        pageIndex = 0
                                        isTracksExpanded = true
                                    }
                                } label: {
                                    LeaderboardBarRow(
                                        rank: index + 1,
                                        title: artist.artist,
                                        subtitle: tr(
                                            "\(artist.uniqueTracks) 首",
                                            artist.uniqueTracks == 1 ? "1 track" : "\(artist.uniqueTracks) tracks"
                                        ),
                                        trailing: tr(
                                            "\(ListeningDurationFormatter.string(seconds: artist.periodListenedSeconds)) · \(artist.periodPlays) 次",
                                            "\(ListeningDurationFormatter.string(seconds: artist.periodListenedSeconds)) · \(artist.periodPlays)×"
                                        ),
                                        proportion: artist.proportion,
                                        colors: [BrandBackdrop.teal, BrandBackdrop.coral.opacity(0.85)]
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .noKeyboardFocus()
                                .help(tr("在下方明细中筛选「\(artist.artist)」的全部曲目", "Filter the footprint list by “\(artist.artist)”"))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if isRankingsExpanded {
                    ScrollView(.vertical) {
                        columns
                            .padding(.trailing, 4)
                    }
                    .frame(height: 240)
                } else {
                    columns
                }
            }
        }
    }

    // MARK: - 5. Detailed Footprint List (Collapsed by Default; Fixed-Height Paginated Window for 800+ Tracks)

    private func tracksSection(
        history: ListeningHistoryController,
        summary: ListeningStatsSummary,
        availability: ListeningHistoryAnalytics.SourceAvailability
    ) -> some View {
        let page = ListeningHistoryAnalytics.filterAndPaginate(
            items: summary.items,
            query: searchQuery,
            pageIndex: pageIndex,
            pageSize: Self.tracksPerPage
        )

        return FootprintGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                            isTracksExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isTracksExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(.white.opacity(0.72))
                                .frame(width: 12)
                            Text(tr("听歌足迹明细（\(summary.items.count) 首）", "Listening Footprint (\(summary.items.count))"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                            if !isTracksExpanded && !summary.items.isEmpty {
                                Text(tr("默认收起 · 点此展开固定窗口浏览", "Collapsed · click to browse"))
                                    .font(.system(size: 10.8))
                                    .foregroundStyle(.white.opacity(0.48))
                                    .lineLimit(1)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .noKeyboardFocus()

                    Spacer(minLength: 8)

                    if isTracksExpanded {
                        // Direct one-click segmented sort switch right above the fixed list window.
                        HStack(spacing: 3) {
                            ForEach(ListeningSortOrder.allCases) { order in
                                let selected = history.sortOrder == order
                                Button {
                                    withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                                        history.sortOrder = order
                                    }
                                } label: {
                                    Text(order.title)
                                        .font(.system(size: 11.2, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(.white.opacity(selected ? 1 : 0.72))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 3.5)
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
                        .padding(2)
                        .background(
                            Capsule()
                                .fill(.white.opacity(0.08))
                                .overlay(Capsule().strokeBorder(.white.opacity(0.11), lineWidth: 0.5))
                        )
                    }

                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                            isTracksExpanded.toggle()
                        }
                    } label: {
                        Text(isTracksExpanded ? tr("收起", "Collapse") : tr("展开明细", "Show Tracks"))
                    }
                    .buttonStyle(ChipButtonStyle())
                }

                if isTracksExpanded {
                    if summary.items.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "waveform.badge.magnifyingglass")
                                .font(.system(size: 24))
                                .foregroundStyle(.white.opacity(0.45))
                            Text(tr("当前筛选范围内还没有听歌记录", "No listening records in this filter range"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                            Text(
                                availability.showsSourceSelector
                                    ? tr(
                                        "在 Apple Music 或 Spotify 实际播放一首歌满 30 秒（短曲满半首），记录就会自动保存在本机。",
                                        "Play any song in Apple Music or Spotify for at least 30 seconds (or 50% of a short song) to record it locally."
                                    )
                                    : availability.showsAppleMusic
                                        ? tr(
                                            "在 Apple Music 实际播放一首歌满 30 秒（短曲满半首），记录就会自动保存在本机。",
                                            "Play any song in Apple Music for at least 30 seconds (or 50% of a short song) to record it locally."
                                        )
                                        : tr(
                                            "在 Spotify 实际播放一首歌满 30 秒（短曲满半首），记录就会自动保存在本机。",
                                            "Play any song in Spotify for at least 30 seconds (or 50% of a short song) to record it locally."
                                        )
                            )
                            .font(.system(size: 11.2))
                            .foregroundStyle(.white.opacity(0.56))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                    } else {
                        // Inline instant search bar for 800+ track libraries.
                        HStack(spacing: 7) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.54))
                            TextField(
                                tr("搜索歌名、歌手或专辑（秒筛全部曲目）…", "Search title, artist, or album…"),
                                text: $searchQuery
                            )
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            if !searchQuery.isEmpty {
                                Text(tr("命中 \(page.filteredCount) 首", "\(page.filteredCount) matches"))
                                    .font(.system(size: 10.8, weight: .medium).monospacedDigit())
                                    .foregroundStyle(BrandBackdrop.teal)
                                Button {
                                    searchQuery = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                                .buttonStyle(.plain)
                                .noKeyboardFocus()
                                .help(tr("清空搜索", "Clear search"))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(.white.opacity(0.07))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
                                )
                        )

                        if page.items.isEmpty {
                            Text(tr("没有找到包含「\(searchQuery)」的曲目。", "No tracks matching “\(searchQuery)”."))
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.58))
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 24)
                        } else {
                            // Fixed-height lazy-scrolling viewport so 800+ songs never stretch the Settings page.
                            ScrollViewReader { proxy in
                                ScrollView(.vertical) {
                                    LazyVStack(spacing: 2) {
                                        Color.clear
                                            .frame(height: 0)
                                            .id("footprintListTop")
                                        ForEach(Array(page.items.enumerated()), id: \.element.id) { index, item in
                                            FootprintTrackRow(
                                                model: model,
                                                item: item,
                                                rank: page.displayStart + index,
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
                                            if index + 1 < page.items.count {
                                                Rectangle()
                                                    .fill(.white.opacity(0.07))
                                                    .frame(height: 0.5)
                                                    .padding(.horizontal, 10)
                                            }
                                        }
                                    }
                                    .padding(.trailing, 4)
                                }
                                .frame(height: 340)
                                .onChange(of: page.pageIndex) { _, _ in
                                    proxy.scrollTo("footprintListTop", anchor: .top)
                                }
                                .onChange(of: history.sortOrder) { _, _ in
                                    proxy.scrollTo("footprintListTop", anchor: .top)
                                }
                            }

                            Rectangle()
                                .fill(.white.opacity(0.10))
                                .frame(height: 0.5)

                            // Compact pagination bar with one-click first / prev / next / last jumps.
                            HStack(spacing: 8) {
                                Text(tr(
                                    "显示第 \(page.displayStart)–\(page.displayEnd) 首 · 共 \(page.filteredCount) 首（每页 \(page.pageSize) 首）",
                                    "Showing \(page.displayStart)–\(page.displayEnd) of \(page.filteredCount) (\(page.pageSize)/page)"
                                ))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.56))

                                Spacer(minLength: 6)

                                if page.totalPages > 1 {
                                    HStack(spacing: 4) {
                                        PaginationButton(
                                            symbol: "backward.end.fill",
                                            helpText: tr("回到第 1 页", "First page"),
                                            disabled: page.pageIndex == 0
                                        ) { pageIndex = 0 }

                                        PaginationButton(
                                            symbol: "chevron.left",
                                            helpText: tr("上一页", "Previous page"),
                                            disabled: page.pageIndex == 0
                                        ) { pageIndex = max(0, page.pageIndex - 1) }

                                        Text(tr("\(page.pageIndex + 1) / \(page.totalPages) 页", "\(page.pageIndex + 1) / \(page.totalPages)"))
                                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(.white.opacity(0.86))
                                            .padding(.horizontal, 6)

                                        PaginationButton(
                                            symbol: "chevron.right",
                                            helpText: tr("下一页", "Next page"),
                                            disabled: page.pageIndex + 1 >= page.totalPages
                                        ) { pageIndex = min(page.totalPages - 1, page.pageIndex + 1) }

                                        PaginationButton(
                                            symbol: "forward.end.fill",
                                            helpText: tr("直达末页（最早记录）", "Last page"),
                                            disabled: page.pageIndex + 1 >= page.totalPages
                                        ) { pageIndex = page.totalPages - 1 }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct PaginationButton: View {
    let symbol: String
    let helpText: String
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(disabled ? 0.28 : 0.86))
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.white.opacity(disabled ? 0.04 : 0.10))
                )
        }
        .buttonStyle(.plain)
        .noKeyboardFocus()
        .disabled(disabled)
        .help(helpText)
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
    let availability: ListeningHistoryAnalytics.SourceAvailability

    var body: some View {
        let amPct = Int((summary.appleMusicShare * 100).rounded())
        let spPct = max(0, 100 - amPct)
        let hasPlays = (summary.appleMusicPlays + summary.spotifyPlays) > 0
        let showsAppleMusic = availability.showsAppleMusic || summary.appleMusicPlays > 0
        let showsSpotify = availability.showsSpotify || summary.spotifyPlays > 0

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
                        if showsAppleMusic {
                            HStack(spacing: 4) {
                                Circle().fill(BrandBackdrop.coral).frame(width: 6, height: 6)
                                Text("Apple Music \(amPct)%")
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            }
                        }
                        if showsSpotify {
                            HStack(spacing: 4) {
                                Circle().fill(BrandBackdrop.teal).frame(width: 6, height: 6)
                                Text("Spotify \(spPct)%")
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            }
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

                    Text(breakdownText(showsAppleMusic: showsAppleMusic, showsSpotify: showsSpotify))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
                } else {
                    Text("—")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white.opacity(0.5))
                    Text(emptySourcesLabel(showsAppleMusic: showsAppleMusic, showsSpotify: showsSpotify))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
        }
    }

    private func breakdownText(showsAppleMusic: Bool, showsSpotify: Bool) -> String {
        switch (showsAppleMusic, showsSpotify) {
        case (true, true):
            return tr(
                "Apple Music \(summary.appleMusicPlays) 次 · Spotify \(summary.spotifyPlays) 次",
                "Apple Music \(summary.appleMusicPlays) · Spotify \(summary.spotifyPlays)"
            )
        case (true, false):
            return tr("Apple Music \(summary.appleMusicPlays) 次", "Apple Music \(summary.appleMusicPlays)")
        case (false, true):
            return tr("Spotify \(summary.spotifyPlays) 次", "Spotify \(summary.spotifyPlays)")
        case (false, false):
            return "—"
        }
    }

    private func emptySourcesLabel(showsAppleMusic: Bool, showsSpotify: Bool) -> String {
        switch (showsAppleMusic, showsSpotify) {
        case (true, true): return "Apple Music / Spotify"
        case (true, false): return "Apple Music"
        case (false, true): return "Spotify"
        case (false, false): return "Apple Music"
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
                    .frame(minWidth: 18, alignment: .leading)
                    .fixedSize()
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
                    .frame(minWidth: 28, alignment: .leading)
                    .fixedSize()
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
