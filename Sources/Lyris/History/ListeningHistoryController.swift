import AppKit
import Foundation
import LyrisKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Orchestrates pure-local listening history tracking, Finder refresh sync,
/// temporary "Recently Played" queue actions, and multi-format export / Trash clearing.
@MainActor
@Observable
final class ListeningHistoryController {
    let store: ListeningHistoryStore
    let directoryURL: URL

    private(set) var entries: [ListeningHistoryStore.StoredEntry] = []
    var selectedRange: ListeningTimeRange = .allTime
    var sourceFilter: ListeningSourceFilter = .all
    var sortOrder: ListeningSortOrder = .recentFirst

    /// Incremented on every Finder refresh so the refresh button plays a crisp spin
    /// and views animate their updated totals.
    private(set) var refreshRevision = 0
    private(set) var isRefreshing = false
    /// Shown in the Listening Footprint & Stats page after refreshing, exporting, or clearing.
    private(set) var statusMessage: String?
    /// Compact ephemeral toast shown inside the floating/window Queue panel's "Recently Played" tab.
    private(set) var queueNotice: String?

    @ObservationIgnored private var tracker: ListeningSessionTracker
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?
    @ObservationIgnored private var queueNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var isPreviewPinned = false

    init(directory: URL, isEnabled: Bool) {
        self.directoryURL = directory.standardizedFileURL
        self.store = ListeningHistoryStore(directory: directory)
        self.tracker = ListeningSessionTracker(isEnabled: isEnabled)
    }

    deinit {
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
        queueNoticeTask?.cancel()
    }

    /// Player sources currently relevant on this Mac (installed or present in saved history).
    var sourceAvailability: ListeningHistoryAnalytics.SourceAvailability {
        ListeningHistoryAnalytics.sourceAvailability(
            entries: entries,
            appleMusicInstalled: PlayerBridge.isInstalled(.appleMusic),
            spotifyInstalled: PlayerBridge.isInstalled(.spotify)
        )
    }

    /// Resets `sourceFilter` to `.all` if the selected player is no longer installed or in history.
    func reconcileSourceFilter() {
        let normalized = sourceAvailability.normalizedFilter(sourceFilter)
        if sourceFilter != normalized {
            sourceFilter = normalized
        }
    }

    /// Live dashboard summary for the active time range, player filter, and sort order.
    var summary: ListeningStatsSummary {
        summary()
    }

    func summary(
        topTracksLimit: Int = ListeningHistoryAnalytics.topTracksLimit,
        topArtistsLimit: Int = ListeningHistoryAnalytics.topArtistsLimit,
        availability: ListeningHistoryAnalytics.SourceAvailability? = nil
    ) -> ListeningStatsSummary {
        let resolvedAvailability = availability ?? sourceAvailability
        let effectiveFilter = resolvedAvailability.normalizedFilter(sourceFilter)
        return ListeningHistoryAnalytics.summarize(
            entries: entries,
            range: selectedRange,
            sourceFilter: effectiveFilter,
            sortOrder: sortOrder,
            topTracksLimit: topTracksLimit,
            topArtistsLimit: topArtistsLimit
        )
    }

    /// Most recently played tracks across all sessions, used in `队列 › 最近听过`.
    var recentItems: [ListeningTrackSummary] {
        ListeningHistoryAnalytics.recentItems(entries: entries, limit: 40)
    }

    func start(isEnabled: Bool) {
        guard !started else { return }
        started = true
        tracker.isEnabled = isEnabled
        guard ProcessInfo.processInfo.environment["LYRIS_RENDER_PREVIEWS"] == nil else {
            return
        }

        Task { [weak self] in
            guard let self else { return }
            self.entries = await self.store.reloadFromDisk()
            self.reconcileSourceFilter()
        }

        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushOnTermination()
            }
        }
    }

    func setRecordingEnabled(_ enabled: Bool) {
        guard tracker.isEnabled != enabled else { return }
        if !enabled {
            let pending = tracker.flush()
            apply(pending)
        }
        tracker.isEnabled = enabled
    }

    func observe(snapshot: PlayerSnapshot, source: PlayerSource, at uptime: TimeInterval) {
        guard ProcessInfo.processInfo.environment["LYRIS_RENDER_PREVIEWS"] == nil else {
            return
        }
        let actions = tracker.observe(snapshot, source: source, at: uptime, now: Date())
        apply(actions)
    }

    private func flushOnTermination() {
        let pending = tracker.flush()
        guard !pending.isEmpty else { return }
        let store = store
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            for action in pending {
                if case .updatePlayDuration(let key, let playedAt, let secs) = action {
                    _ = await store.updatePlayDuration(key: key, playedAt: playedAt, listenedSeconds: secs)
                }
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 0.4)
    }

    private func apply(_ actions: [ListeningSessionTracker.Action]) {
        guard !actions.isEmpty else { return }
        let store = store
        Task { [weak self] in
            for action in actions {
                switch action {
                case .recordPlay(let track, let source, let playedAt, let listenedSeconds):
                    _ = await store.recordPlay(
                        track: track,
                        source: source,
                        playedAt: playedAt,
                        listenedSeconds: listenedSeconds
                    )
                case .updatePlayDuration(let key, let playedAt, let listenedSeconds):
                    _ = await store.updatePlayDuration(
                        key: key,
                        playedAt: playedAt,
                        listenedSeconds: listenedSeconds
                    )
                }
            }
            let latest = await store.entries()
            guard let self else { return }
            self.entries = latest
        }
    }

    /// Injects sample in-memory entries for headless UI preview rendering without touching disk.
    func showPreview(_ sampleEntries: [ListeningHistoryStore.StoredEntry]) {
        isPreviewPinned = true
        entries = sampleEntries
    }

    // MARK: - Finder & Manual Refresh

    /// Re-reads `~/Library/Application Support/Lyris/History/` from disk so any JSON files
    /// the user moved to the Trash in Finder immediately vanish from memory and all stats.
    func refreshFromDisk(quiet: Bool = false) {
        guard !isPreviewPinned, !isRefreshing else { return }
        isRefreshing = true
        refreshRevision &+= 1
        let store = store
        Task { [weak self] in
            let reloaded = await store.reloadFromDisk()
            guard let self else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                self.entries = reloaded
                self.reconcileSourceFilter()
                self.isRefreshing = false
            }
            guard !quiet else { return }
            let allStats = ListeningHistoryAnalytics.summarize(entries: reloaded, range: .allTime)
            let msg = tr(
                "已按硬盘原件同步：共 \(allStats.uniqueTracks) 首曲目 · 累计 \(allStats.totalPlays) 次有效播放",
                "Synced from disk: \(allStats.uniqueTracks) tracks · \(allStats.totalPlays) qualified plays"
            )
            self.statusMessage = msg
            self.flashQueueNotice(tr(
                "已刷新：共 \(allStats.uniqueTracks) 首 · \(allStats.totalPlays) 次播放",
                "Refreshed: \(allStats.uniqueTracks) songs · \(allStats.totalPlays) plays"
            ))
        }
    }

    func revealInFinder(selecting fileURL: URL? = nil) {
        let dir = directoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        } else {
            NSWorkspace.shared.open(dir)
        }
    }

    func trashTrack(_ item: ListeningTrackSummary) {
        let key = item.record.key
        let title = item.title
        let store = store
        Task { [weak self] in
            _ = await store.trashTrack(key: key)
            let latest = await store.entries()
            guard let self else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self.entries = latest
                self.reconcileSourceFilter()
            }
            self.statusMessage = tr(
                "已将「\(title)」的原件移入废纸篓（可在访达废纸篓「放回原处」）。",
                "Moved “\(title)” to the Trash (choose Put Back in Finder Trash to undo)."
            )
        }
    }

    // MARK: - Replay, Copy & Search Actions

    func copyTitleArtist(_ record: ListeningTrackRecord) {
        let text = record.copyTitleArtist
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let note = tr("已复制「\(text)」", "Copied “\(text)”")
        statusMessage = note
        flashQueueNotice(note)
    }

    func searchInMusicApp(_ record: ListeningTrackRecord) {
        var components = URLComponents()
        components.scheme = "music"
        components.host = "music.apple.com"
        components.path = "/search"
        components.queryItems = [URLQueryItem(name: "term", value: record.searchQuery)]
        if let url = components.url, NSWorkspace.shared.open(url) {
            let note = tr("已在「音乐」App 搜索「\(record.title)」", "Searching Music for “\(record.title)”")
            statusMessage = note
            flashQueueNotice(note)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(record.copyTitleArtist, forType: .string)
        PlayerBridge.launch(.appleMusic)
        let fallback = tr("已打开「音乐」并复制「\(record.copyTitleArtist)」", "Opened Music and copied “\(record.copyTitleArtist)”")
        statusMessage = fallback
        flashQueueNotice(fallback)
    }

    func searchInSpotifyApp(_ record: ListeningTrackRecord) {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/:?#[]@"))
        let encoded = record.searchQuery.addingPercentEncoding(withAllowedCharacters: allowed) ?? record.title
        if let url = URL(string: "spotify:search:\(encoded)"), NSWorkspace.shared.open(url) {
            let note = tr("已在 Spotify 搜索「\(record.title)」", "Searching Spotify for “\(record.title)”")
            statusMessage = note
            flashQueueNotice(note)
            return
        }
        copyTitleArtist(record)
    }

    func replay(_ item: ListeningTrackSummary, using model: AppModel) {
        let record = item.record
        switch record.source {
        case .spotify:
            if let uri = record.spotifyURI {
                Task { @MainActor [weak self] in
                    if !PlayerBridge.isRunning(.spotify) {
                        if let deepLink = URL(string: uri), NSWorkspace.shared.open(deepLink) {
                            let note = tr("已在 Spotify 打开「\(record.title)」", "Opened “\(record.title)” in Spotify")
                            self?.statusMessage = note
                            self?.flashQueueNotice(note)
                            return
                        }
                    }
                    let useWebAPI = model.spotify.isSignedIn && model.spotify.playbackAccess != .needsSignIn
                    if useWebAPI {
                        let ok = await model.spotify.playTrack(uri, following: [])
                        if !ok {
                            try? await PlayerBridge(source: .spotify).perform(.playTrack(uri: uri, context: nil))
                        }
                    } else {
                        try? await PlayerBridge(source: .spotify).perform(.playTrack(uri: uri, context: nil))
                    }
                    model.player.refresh()
                    let note = tr("正在重播「\(record.title)」", "Replaying “\(record.title)”")
                    self?.statusMessage = note
                    self?.flashQueueNotice(note)
                }
            } else {
                searchInSpotifyApp(record)
            }

        case .appleMusic:
            Task { @MainActor [weak self] in
                if !PlayerBridge.isRunning(.appleMusic) {
                    PlayerBridge.launch(.appleMusic)
                    try? await Task.sleep(for: .milliseconds(900))
                }
                let played = (try? await PlayerBridge(source: .appleMusic).playMusicLibraryTrack(
                    title: record.title,
                    artist: record.artist,
                    duration: record.durationSeconds ?? 0
                )) ?? false
                if played {
                    model.player.refresh()
                    let note = tr("正在重播资料库曲目「\(record.title)」", "Replaying Library track “\(record.title)”")
                    self?.statusMessage = note
                    self?.flashQueueNotice(note)
                } else {
                    // Online streaming / radio song not added to Library: copy Title - Artist and open Music search.
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(record.copyTitleArtist, forType: .string)
                    self?.searchInMusicApp(record)
                    let note = tr(
                        "在线流媒体未入资料库：已复制「\(record.copyTitleArtist)」并在「音乐」打开搜索",
                        "Streaming track not in Library: copied “\(record.copyTitleArtist)” and opened search in Music"
                    )
                    self?.statusMessage = note
                    self?.flashQueueNotice(note)
                }
            }
        }
    }

    private func flashQueueNotice(_ text: String) {
        queueNotice = text
        queueNoticeTask?.cancel()
        queueNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled else { return }
            self?.queueNotice = nil
        }
    }

    // MARK: - Export + Keep or Move Period Records to Trash

    func exportCurrentView() {
        reconcileSourceFilter()
        let now = Date()
        let currentSummary = ListeningHistoryAnalytics.summarize(
            entries: entries,
            range: selectedRange,
            sourceFilter: sourceFilter,
            sortOrder: sortOrder,
            relativeTo: now
        )
        guard !currentSummary.items.isEmpty else {
            statusMessage = tr("当前筛选范围内没有可导出的听歌记录。", "No listening records in the current filter range to export.")
            return
        }

        let accessoryState = ExportPanelOptionsState(
            range: currentSummary.range,
            sourceFilter: currentSummary.sourceFilter,
            playCount: currentSummary.totalPlays,
            trackCount: currentSummary.uniqueTracks
        )

        let panel = NSSavePanel()
        panel.title = tr("导出听歌足迹与统计", "Export Listening History")
        panel.prompt = tr("导出", "Export")
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowsOtherFileTypes = false
        panel.allowedContentTypes = [Self.utType(for: accessoryState.format)]
        panel.nameFieldStringValue = ListeningHistoryExporter.defaultFileName(
            range: currentSummary.range,
            sourceFilter: currentSummary.sourceFilter,
            format: accessoryState.format,
            now: now
        )

        accessoryState.onFormatChanged = { [weak panel] newFormat in
            guard let panel else { return }
            panel.allowedContentTypes = [Self.utType(for: newFormat)]
            panel.nameFieldStringValue = ListeningHistoryExporter.replacingExtension(
                of: panel.nameFieldStringValue,
                with: newFormat
            )
        }

        let hosting = NSHostingView(rootView: ExportPanelAccessoryView(state: accessoryState))
        hosting.frame.size = hosting.fittingSize
        panel.accessoryView = hosting

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let rawDestination = panel.url else { return }

        let chosenFormat = accessoryState.format
        let chosenAction = accessoryState.postAction
        let destination: URL
        if rawDestination.pathExtension.lowercased() != chosenFormat.fileExtension {
            destination = rawDestination.deletingPathExtension().appendingPathExtension(chosenFormat.fileExtension)
        } else {
            destination = rawDestination
        }

        do {
            let data = try ListeningHistoryExporter.exportData(
                summary: currentSummary,
                format: chosenFormat,
                exportedAt: now
            )
            try data.write(to: destination, options: .atomic)
        } catch {
            statusMessage = tr(
                "导出失败（原记录未做任何清除）：\(error.localizedDescription)",
                "Export failed (records were left untouched): \(error.localizedDescription)"
            )
            return
        }

        if chosenAction == .keep {
            statusMessage = tr(
                "已导出 \(currentSummary.uniqueTracks) 首（\(currentSummary.totalPlays) 次播放）到「\(destination.lastPathComponent)」，本机记录继续保留。",
                "Exported \(currentSummary.uniqueTracks) tracks (\(currentSummary.totalPlays) plays) to “\(destination.lastPathComponent)”; local records kept."
            )
            return
        }

        let store = store
        let range = currentSummary.range
        let filter = currentSummary.sourceFilter
        Task { [weak self] in
            let cleared = await store.clearRecords(
                in: range,
                sourceFilter: filter,
                relativeTo: now
            )
            let remaining = await store.entries()
            guard let self else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self.entries = remaining
                self.reconcileSourceFilter()
                self.refreshRevision &+= 1
            }
            if cleared.keptPartialTracks > 0 {
                self.statusMessage = tr(
                    "已导出到「\(destination.lastPathComponent)」，并扣掉「\(range.title)」内 \(cleared.removedPlays) 次记录（改动前原件已移入废纸篓；\(cleared.keptPartialTracks) 首歌更早的历史完整保留）。",
                    "Exported to “\(destination.lastPathComponent)” and cleared \(cleared.removedPlays) plays from “\(range.title)” (pre-clear originals moved to Trash; earlier plays on \(cleared.keptPartialTracks) songs kept intact)."
                )
            } else {
                self.statusMessage = tr(
                    "已导出到「\(destination.lastPathComponent)」，并将这批共 \(cleared.trashedFiles) 份原件移入系统废纸篓。",
                    "Exported to “\(destination.lastPathComponent)” and moved \(cleared.trashedFiles) original files to the Trash."
                )
            }
        }
    }

    /// Moves listening records inside the currently selected period & player filter to the Trash
    /// after explicit confirmation, leaving plays outside that period intact.
    func clearCurrentRange() {
        reconcileSourceFilter()
        let now = Date()
        let currentSummary = ListeningHistoryAnalytics.summarize(
            entries: entries,
            range: selectedRange,
            sourceFilter: sourceFilter,
            sortOrder: sortOrder,
            relativeTo: now
        )
        guard !currentSummary.items.isEmpty else {
            statusMessage = tr("当前筛选范围内没有可清理的听歌记录。", "No listening records in the current range to clear.")
            return
        }

        let rangeTitle = currentSummary.range.title
        let sourceTitle = currentSummary.sourceFilter == .all
            ? tr("全部播放器", "all players")
            : currentSummary.sourceFilter.title

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = tr(
            "将「\(rangeTitle)」的听歌记录移入废纸篓？",
            "Move “\(rangeTitle)” listening records to the Trash?"
        )
        let scopeNote: String = currentSummary.range == .allTime
            ? tr(
                "共涉及 \(currentSummary.uniqueTracks) 首曲目、\(currentSummary.totalPlays) 次播放（来源：\(sourceTitle)）。原件将移入系统废纸篓，不会永久删除，可在访达废纸篓随时「放回原处」。",
                "Affects \(currentSummary.uniqueTracks) tracks and \(currentSummary.totalPlays) plays (\(sourceTitle)). Original JSON files will move to the Trash—never permanently deleted—and can be restored with Put Back."
            )
            : tr(
                "仅清除「\(rangeTitle)」内的 \(currentSummary.totalPlays) 次播放时间戳（共 \(currentSummary.uniqueTracks) 首，来源：\(sourceTitle)），不误伤更早历史；变动前的原件都会先移入系统废纸篓。",
                "Removes only the \(currentSummary.totalPlays) plays within “\(rangeTitle)” (\(currentSummary.uniqueTracks) tracks, \(sourceTitle)), keeping earlier history intact. Pre-change originals are moved to the Trash."
            )
        alert.informativeText = scopeNote
        alert.addButton(withTitle: tr("移入废纸篓", "Move to Trash"))
        alert.addButton(withTitle: tr("取消", "Cancel"))

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let store = store
        let range = currentSummary.range
        let filter = currentSummary.sourceFilter
        Task { [weak self] in
            let cleared = await store.clearRecords(
                in: range,
                sourceFilter: filter,
                relativeTo: now
            )
            let remaining = await store.entries()
            guard let self else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self.entries = remaining
                self.reconcileSourceFilter()
                self.refreshRevision &+= 1
            }
            if cleared.keptPartialTracks > 0 {
                self.statusMessage = tr(
                    "已清理「\(range.title)」内 \(cleared.removedPlays) 次记录（改动前原件已移入废纸篓；\(cleared.keptPartialTracks) 首歌更早的历史完整保留）。",
                    "Cleared \(cleared.removedPlays) plays in “\(range.title)” (pre-clear originals moved to Trash; earlier plays on \(cleared.keptPartialTracks) songs kept intact)."
                )
            } else {
                self.statusMessage = tr(
                    "已将「\(range.title)」共 \(cleared.trashedFiles) 份原件移入系统废纸篓。",
                    "Moved \(cleared.trashedFiles) original files from “\(range.title)” to the Trash."
                )
            }
        }
    }

    private static func utType(for format: ListeningHistoryExportFormat) -> UTType {
        switch format {
        case .csv:
            return .commaSeparatedText
        case .markdown:
            return UTType(filenameExtension: "md") ?? .plainText
        case .m3u8:
            return UTType(filenameExtension: "m3u8") ?? .m3uPlaylist
        case .json:
            return .json
        }
    }
}

// MARK: - NSSavePanel Accessory View

@MainActor
@Observable
private final class ExportPanelOptionsState {
    let range: ListeningTimeRange
    let sourceFilter: ListeningSourceFilter
    let playCount: Int
    let trackCount: Int

    var format: ListeningHistoryExportFormat = .csv {
        didSet {
            if format != oldValue {
                onFormatChanged?(format)
            }
        }
    }
    var postAction: ListeningExportPostAction = .keep
    @ObservationIgnored var onFormatChanged: ((ListeningHistoryExportFormat) -> Void)?

    init(range: ListeningTimeRange, sourceFilter: ListeningSourceFilter, playCount: Int, trackCount: Int) {
        self.range = range
        self.sourceFilter = sourceFilter
        self.playCount = playCount
        self.trackCount = trackCount
    }
}

private struct ExportPanelAccessoryView: View {
    @Bindable var state: ExportPanelOptionsState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(tr("导出范围：", "Export scope:"))
                    .font(.callout.weight(.medium))
                Text(scopeSummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Text(tr("文件格式：", "Format:"))
                    .font(.callout.weight(.medium))
                Picker(tr("文件格式", "Format"), selection: $state.format) {
                    ForEach(ListeningHistoryExportFormat.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text(tr("导出完成后：", "After exporting:"))
                    .font(.callout.weight(.medium))
                Picker(tr("导出完成后", "After exporting"), selection: $state.postAction) {
                    Text(tr("导出并继续保留（默认）", "Export and keep records (Default)"))
                        .tag(ListeningExportPostAction.keep)
                    Text(tr("导出后清除这批记录（移入废纸篓）", "Export and clear these records (Move to Trash)"))
                        .tag(ListeningExportPostAction.moveToTrash)
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)

                if state.postAction == .moveToTrash {
                    Text(trashNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: 500, alignment: .leading)
    }

    private var scopeSummary: String {
        let playerText = state.sourceFilter == .all ? "" : " · \(state.sourceFilter.title)"
        return tr(
            "\(state.range.title)\(playerText)（共 \(state.trackCount) 首 · \(state.playCount) 次播放）",
            "\(state.range.title)\(playerText) (\(state.trackCount) songs · \(state.playCount) plays)"
        )
    }

    private var trashNote: String {
        if state.range == .allTime {
            return tr(
                "清除一律走系统废纸篓（不永久删除），清错了可随时在废纸篓「放回原处」。",
                "Cleared originals go to the macOS Trash (never permanently deleted) and can be restored with Put Back."
            )
        }
        return tr(
            "仅扣掉「\(state.range.title)」时间段内的播放记录，更早的听歌记录完整保留；改动前的原件同步移入废纸篓留底。",
            "Deducts only plays inside “\(state.range.title)”, preserving all earlier plays; pre-clear originals move to the Trash as a backup."
        )
    }
}
