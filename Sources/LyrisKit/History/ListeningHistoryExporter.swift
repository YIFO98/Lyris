import Foundation

/// Supported file formats for exporting local listening history.
public enum ListeningHistoryExportFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case csv
    case markdown
    case m3u8
    case json

    public var id: Self { self }

    public var fileExtension: String {
        switch self {
        case .csv: "csv"
        case .markdown: "md"
        case .m3u8: "m3u8"
        case .json: "json"
        }
    }

    public var title: String {
        switch self {
        case .csv: tr("CSV 表格 (.csv)", "CSV Table (.csv)")
        case .markdown: tr("Markdown 歌单 (.md)", "Markdown Playlist (.md)")
        case .m3u8: tr("M3U8 播放列表 (.m3u8)", "M3U8 Playlist (.m3u8)")
        case .json: tr("JSON 数据 (.json)", "JSON Data (.json)")
        }
    }

    public var shortTitle: String {
        switch self {
        case .csv: ".csv"
        case .markdown: ".md"
        case .m3u8: ".m3u8"
        case .json: ".json"
        }
    }
}

/// Post-export disposition chosen by the user.
public enum ListeningExportPostAction: String, CaseIterable, Codable, Sendable, Identifiable {
    case keep
    case moveToTrash

    public var id: Self { self }

    public var title: String {
        switch self {
        case .keep:
            tr("导出并继续保留", "Export and keep records")
        case .moveToTrash:
            tr("导出后清除这批记录（移入废纸篓）", "Export and clear these records (Move to Trash)")
        }
    }
}

/// Pure-Foundation formatter for exporting `ListeningStatsSummary` into `.csv`, `.md`, `.m3u8`, and `.json`.
public enum ListeningHistoryExporter {
    public struct JSONExportPayload: Codable, Equatable, Sendable {
        public struct SummaryBlock: Codable, Equatable, Sendable {
            public var range: String
            public var sourceFilter: String
            public var totalPlays: Int
            public var uniqueTracks: Int
            public var totalListenedSeconds: Double
            public var appleMusicPlays: Int
            public var spotifyPlays: Int
        }

        public struct TrackEntry: Codable, Equatable, Sendable {
            public var title: String
            public var artist: String
            public var album: String
            public var source: String
            public var periodPlays: Int
            public var totalPlays: Int
            public var periodListenedSeconds: Double
            public var firstPlayedAt: Date
            public var lastPlayedAt: Date
            public var trackID: String?
            public var plays: [ListeningPlayEvent]
        }

        public var exportedAt: Date
        public var summary: SummaryBlock
        public var tracks: [TrackEntry]
    }

    public static func defaultFileName(
        range: ListeningTimeRange,
        sourceFilter: ListeningSourceFilter = .all,
        format: ListeningHistoryExportFormat,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let dateStamp = formatter.string(from: now)
        let prefix = tr("Lyris-听歌足迹", "Lyris-listening-history")
        let sourcePart: String
        switch sourceFilter {
        case .all: sourcePart = ""
        case .appleMusic: sourcePart = "-AppleMusic"
        case .spotify: sourcePart = "-Spotify"
        }
        return "\(prefix)-\(range.fileSlug)\(sourcePart)-\(dateStamp).\(format.fileExtension)"
    }

    /// Replaces the extension on a user-edited save-panel filename when switching export format.
    public static func replacingExtension(of fileName: String, with format: ListeningHistoryExportFormat) -> String {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Lyris.\(format.fileExtension)"
        }
        let knownExtensions = Set(ListeningHistoryExportFormat.allCases.map(\.fileExtension))
        if let dot = trimmed.lastIndex(of: ".") {
            let ext = String(trimmed[trimmed.index(after: dot)...]).lowercased()
            if knownExtensions.contains(ext) {
                return String(trimmed[..<dot]) + "." + format.fileExtension
            }
        }
        return trimmed + "." + format.fileExtension
    }

    public static func exportData(
        summary: ListeningStatsSummary,
        format: ListeningHistoryExportFormat,
        exportedAt: Date = Date()
    ) throws -> Data {
        switch format {
        case .csv:
            return Data(exportCSV(summary: summary).utf8)
        case .markdown:
            return Data(exportMarkdown(summary: summary, exportedAt: exportedAt).utf8)
        case .m3u8:
            return Data(exportM3U8(summary: summary).utf8)
        case .json:
            return try exportJSON(summary: summary, exportedAt: exportedAt)
        }
    }

    public static func exportString(
        summary: ListeningStatsSummary,
        format: ListeningHistoryExportFormat,
        exportedAt: Date = Date()
    ) throws -> String {
        let data = try exportData(summary: summary, format: format, exportedAt: exportedAt)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Formats

    public static func exportCSV(summary: ListeningStatsSummary) -> String {
        let iso = makeISO8601Formatter()
        let header = [
            tr("歌名", "Title"),
            tr("歌手", "Artist"),
            tr("专辑", "Album"),
            tr("来源", "Source"),
            tr("本周期次数", "Period Plays"),
            tr("总次数", "Total Plays"),
            tr("首次播放时间", "First Played"),
            tr("最近播放时间", "Last Played"),
        ].map(csvCell).joined(separator: ",")

        var lines = [header]
        lines.reserveCapacity(summary.items.count + 1)
        for item in summary.items {
            let row = [
                csvCell(item.title),
                csvCell(item.artist),
                csvCell(item.album),
                csvCell(item.source.displayName),
                String(item.periodPlays),
                String(item.totalPlays),
                csvCell(iso.string(from: item.firstPlayedAt)),
                csvCell(iso.string(from: item.lastPlayedAt)),
            ].joined(separator: ",")
            lines.append(row)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func exportMarkdown(
        summary: ListeningStatsSummary,
        exportedAt: Date = Date()
    ) -> String {
        let iso = makeISO8601Formatter()
        let titleLine = tr(
            "# Lyris 听歌足迹（\(summary.range.title)）",
            "# Lyris Listening History (\(summary.range.title))"
        )
        let durationText = ListeningDurationFormatter.string(seconds: summary.totalListenedSeconds)
        var lines: [String] = [
            titleLine,
            "",
            tr("- 导出时间：\(iso.string(from: exportedAt))", "- Exported at: \(iso.string(from: exportedAt))"),
            tr(
                "- 统计概览：共 \(summary.totalPlays) 次播放 · \(summary.uniqueTracks) 首不同曲目 · \(durationText)",
                "- Summary: \(summary.totalPlays) plays · \(summary.uniqueTracks) unique tracks · \(durationText)"
            ),
        ]
        if summary.sourceFilter != .all {
            lines.append(tr("- 播放器筛选：\(summary.sourceFilter.title)", "- Player filter: \(summary.sourceFilter.title)"))
        }
        lines.append("")
        lines.append(tr("## 歌单", "## Playlist"))
        lines.append("")

        if summary.items.isEmpty {
            lines.append(tr("_当前时间范围内暂无记录。_", "_No listening records in this period._"))
        } else {
            for (index, item) in summary.items.enumerated() {
                let artistPart = item.artist.isEmpty ? "" : " — \(item.artist)"
                let albumPart = item.album.isEmpty ? "" : tr(" ·《\(item.album)》", " · *\(item.album)*")
                let countBadge = tr(
                    "[\(item.source.displayName) · 本周期 \(item.periodPlays) 次 / 总计 \(item.totalPlays) 次]",
                    "[\(item.source.displayName) · \(item.periodPlays)× in period / \(item.totalPlays)× total]"
                )
                lines.append("\(index + 1). **\(escapeMarkdown(item.title))**\(artistPart)\(albumPart) `\(countBadge)`")
            }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public static func exportM3U8(summary: ListeningStatsSummary) -> String {
        var lines: [String] = [
            "#EXTM3U",
            "#PLAYLIST:Lyris - \(summary.range.title)",
        ]
        for item in summary.items {
            let duration = item.record.durationSeconds.map { max(-1, Int($0.rounded())) } ?? -1
            let display = item.artist.isEmpty ? item.title : "\(item.artist) - \(item.title)"
            let sanitizedDisplay = display.replacingOccurrences(of: "\n", with: " ")
            lines.append("#EXTINF:\(duration),\(sanitizedDisplay)")
            if let uri = item.record.spotifyURI {
                lines.append(uri)
            } else {
                lines.append(item.record.copyTitleArtist.replacingOccurrences(of: "\n", with: " "))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func exportJSON(
        summary: ListeningStatsSummary,
        exportedAt: Date = Date()
    ) throws -> Data {
        let payload = JSONExportPayload(
            exportedAt: exportedAt,
            summary: .init(
                range: summary.range.rawValue,
                sourceFilter: summary.sourceFilter.rawValue,
                totalPlays: summary.totalPlays,
                uniqueTracks: summary.uniqueTracks,
                totalListenedSeconds: (summary.totalListenedSeconds * 10).rounded() / 10,
                appleMusicPlays: summary.appleMusicPlays,
                spotifyPlays: summary.spotifyPlays
            ),
            tracks: summary.items.map { item in
                .init(
                    title: item.title,
                    artist: item.artist,
                    album: item.album,
                    source: item.source.displayName,
                    periodPlays: item.periodPlays,
                    totalPlays: item.totalPlays,
                    periodListenedSeconds: (item.periodListenedSeconds * 10).rounded() / 10,
                    firstPlayedAt: item.firstPlayedAt,
                    lastPlayedAt: item.lastPlayedAt,
                    trackID: item.record.trackID,
                    plays: item.playsInPeriod
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    private static func csvCell(_ value: String) -> String {
        let needsQuotes = value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r")
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func escapeMarkdown(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "*", with: "\\*")
    }

    private static func makeISO8601Formatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }
}
