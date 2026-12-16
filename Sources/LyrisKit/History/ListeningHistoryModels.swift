import Foundation

/// One qualified listening session of a song, stored inside its per-song JSON file.
public struct ListeningPlayEvent: Codable, Equatable, Hashable, Sendable {
    public var playedAt: Date
    public var listenedSeconds: Double

    public init(playedAt: Date, listenedSeconds: Double) {
        self.playedAt = playedAt
        self.listenedSeconds = max(0, listenedSeconds)
    }
}

/// Finder-readable JSON document stored under `~/Library/Application Support/Lyris/History/`,
/// one file per `(source, song)`, such as `晴天 - 周杰伦 [AppleMusic·1a2b3c4d].json`.
public struct ListeningTrackRecord: Codable, Equatable, Sendable, Identifiable {
    public var key: String
    public var title: String
    public var artist: String
    public var album: String
    public var source: PlayerSource
    public var trackID: String?
    public var durationSeconds: Double?
    public var totalPlays: Int
    public var plays: [ListeningPlayEvent]

    public var id: String { key }

    public init(
        key: String,
        title: String,
        artist: String,
        album: String,
        source: PlayerSource,
        trackID: String? = nil,
        durationSeconds: Double? = nil,
        totalPlays: Int? = nil,
        plays: [ListeningPlayEvent]
    ) {
        self.key = key
        self.title = title
        self.artist = artist
        self.album = album
        self.source = source
        self.trackID = trackID
        self.durationSeconds = durationSeconds
        let sorted = plays.sorted { $0.playedAt < $1.playedAt }
        self.plays = sorted
        self.totalPlays = max(sorted.count, totalPlays ?? sorted.count)
    }

    /// Canonical key for one song on one player source. Case, diacritic, and
    /// width differences fold together while distinct titles (such as Live
    /// versions) and separate player sources stay distinct files in Finder.
    public static func makeKey(title: String, artist: String, source: PlayerSource) -> String {
        let foldedTitle = fold(title)
        let foldedArtist = fold(artist)
        return "\(source.rawValue)|\(foldedTitle)|\(foldedArtist)"
    }

    /// Readable file name in Finder: `Title - Artist [AppleMusic·1a2b3c4d].json`.
    public static func fileName(for record: ListeningTrackRecord) -> String {
        StoredFileName.make(
            title: record.title,
            artist: record.artist,
            tags: [record.source.fileTag],
            key: record.key,
            extension: "json"
        )
    }

    /// `"歌名 - 歌手"` string for one-click copy and catalog search.
    public var copyTitleArtist: String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanArtist.isEmpty ? cleanTitle : "\(cleanTitle) - \(cleanArtist)"
    }

    /// Query string suited for Apple Music / Spotify search.
    public var searchQuery: String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanArtist.isEmpty ? cleanTitle : "\(cleanTitle) \(cleanArtist)"
    }

    /// Spotify URI when this record came from a playable Spotify track.
    public var spotifyURI: String? {
        guard let trackID, trackID.hasPrefix("spotify:track:") || trackID.hasPrefix("spotify:episode:") else {
            return nil
        }
        return trackID
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
    }
}

/// Time window filter for the Listening Footprint & Statistics dashboard and exports.
public enum ListeningTimeRange: String, CaseIterable, Codable, Sendable, Identifiable {
    case today
    case last7Days
    case last30Days
    case allTime

    public var id: Self { self }

    public var title: String {
        switch self {
        case .today: tr("今天", "Today")
        case .last7Days: tr("近 7 天", "Last 7 Days")
        case .last30Days: tr("近 30 天", "Last 30 Days")
        case .allTime: tr("全部", "All")
        }
    }

    public var fileSlug: String {
        switch self {
        case .today: tr("今天", "today")
        case .last7Days: tr("近7天", "last-7-days")
        case .last30Days: tr("近30天", "last-30-days")
        case .allTime: tr("全部", "all")
        }
    }

    /// Inclusive lower bound for this range relative to `now` in `calendar`,
    /// or `nil` for `.allTime`.
    public func cutoffDate(relativeTo now: Date, calendar: Calendar = .current) -> Date? {
        let startOfToday = calendar.startOfDay(for: now)
        switch self {
        case .today:
            return startOfToday
        case .last7Days:
            return calendar.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
        case .last30Days:
            return calendar.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday
        case .allTime:
            return nil
        }
    }

    /// Whether `date` falls inside this range relative to `now`.
    public func contains(_ date: Date, relativeTo now: Date, calendar: Calendar = .current) -> Bool {
        guard let cutoff = cutoffDate(relativeTo: now, calendar: calendar) else {
            return true
        }
        let startOfToday = calendar.startOfDay(for: now)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? .distantFuture
        let upperBound = max(startOfTomorrow, now.addingTimeInterval(1))
        return date >= cutoff && date < upperBound
    }
}

/// Player source filter for the Listening Footprint & Statistics dashboard.
public enum ListeningSourceFilter: String, CaseIterable, Codable, Sendable, Identifiable {
    case all
    case appleMusic
    case spotify

    public var id: Self { self }

    public var title: String {
        switch self {
        case .all: tr("全部", "All")
        case .appleMusic: "Apple Music"
        case .spotify: "Spotify"
        }
    }

    public func matches(_ source: PlayerSource) -> Bool {
        switch self {
        case .all: true
        case .appleMusic: source == .appleMusic
        case .spotify: source == .spotify
        }
    }
}

/// Sort order for the Listening Footprint list.
public enum ListeningSortOrder: String, CaseIterable, Codable, Sendable, Identifiable {
    case recentFirst
    case mostPlayed

    public var id: Self { self }

    public var title: String {
        switch self {
        case .recentFirst: tr("最近播放", "Recently Played")
        case .mostPlayed: tr("播放次数最多", "Most Played")
        }
    }
}

/// One song projected into the active time range (`M` plays in range vs `N` total plays).
public struct ListeningTrackSummary: Equatable, Sendable, Identifiable {
    public var record: ListeningTrackRecord
    public var fileURL: URL?
    public var periodPlays: Int
    public var totalPlays: Int
    public var periodListenedSeconds: Double
    public var firstPlayedAt: Date
    public var lastPlayedAt: Date
    public var playsInPeriod: [ListeningPlayEvent]

    public var id: String { record.key }
    public var title: String { record.title }
    public var artist: String { record.artist }
    public var album: String { record.album }
    public var source: PlayerSource { record.source }

    public init(
        record: ListeningTrackRecord,
        fileURL: URL? = nil,
        periodPlays: Int,
        totalPlays: Int,
        periodListenedSeconds: Double,
        firstPlayedAt: Date,
        lastPlayedAt: Date,
        playsInPeriod: [ListeningPlayEvent]
    ) {
        self.record = record
        self.fileURL = fileURL
        self.periodPlays = periodPlays
        self.totalPlays = totalPlays
        self.periodListenedSeconds = periodListenedSeconds
        self.firstPlayedAt = firstPlayedAt
        self.lastPlayedAt = lastPlayedAt
        self.playsInPeriod = playsInPeriod
    }
}

/// Ranked entry in "循环最多单曲 Top 5".
public struct ListeningTrackRank: Equatable, Sendable, Identifiable {
    public var key: String
    public var title: String
    public var artist: String
    public var source: PlayerSource
    public var periodPlays: Int
    public var totalPlays: Int
    public var periodListenedSeconds: Double
    /// `0...1` relative to the #1 song in this period, for horizontal bar rendering.
    public var proportion: Double

    public var id: String { key }

    public init(
        key: String,
        title: String,
        artist: String,
        source: PlayerSource,
        periodPlays: Int,
        totalPlays: Int,
        periodListenedSeconds: Double,
        proportion: Double
    ) {
        self.key = key
        self.title = title
        self.artist = artist
        self.source = source
        self.periodPlays = periodPlays
        self.totalPlays = totalPlays
        self.periodListenedSeconds = periodListenedSeconds
        self.proportion = proportion
    }
}

/// Ranked entry in "最常听歌手 Top 3".
public struct ListeningArtistRank: Equatable, Sendable, Identifiable {
    public var artist: String
    public var periodPlays: Int
    public var periodListenedSeconds: Double
    public var uniqueTracks: Int
    /// `0...1` relative to the #1 artist in this period, for horizontal bar rendering.
    public var proportion: Double

    public var id: String { artist.lowercased() }

    public init(
        artist: String,
        periodPlays: Int,
        periodListenedSeconds: Double,
        uniqueTracks: Int,
        proportion: Double
    ) {
        self.artist = artist
        self.periodPlays = periodPlays
        self.periodListenedSeconds = periodListenedSeconds
        self.uniqueTracks = uniqueTracks
        self.proportion = proportion
    }
}

/// Complete offline statistics snapshot for the selected time range and player filter.
public struct ListeningStatsSummary: Equatable, Sendable {
    public var range: ListeningTimeRange
    public var sourceFilter: ListeningSourceFilter
    public var sortOrder: ListeningSortOrder
    public var totalPlays: Int
    public var uniqueTracks: Int
    public var totalListenedSeconds: Double
    public var appleMusicPlays: Int
    public var spotifyPlays: Int
    public var topTracks: [ListeningTrackRank]
    public var topArtists: [ListeningArtistRank]
    public var items: [ListeningTrackSummary]

    public var appleMusicShare: Double {
        let sum = appleMusicPlays + spotifyPlays
        guard sum > 0 else { return 0 }
        return Double(appleMusicPlays) / Double(sum)
    }

    public var spotifyShare: Double {
        let sum = appleMusicPlays + spotifyPlays
        guard sum > 0 else { return 0 }
        return Double(spotifyPlays) / Double(sum)
    }

    public init(
        range: ListeningTimeRange = .allTime,
        sourceFilter: ListeningSourceFilter = .all,
        sortOrder: ListeningSortOrder = .recentFirst,
        totalPlays: Int = 0,
        uniqueTracks: Int = 0,
        totalListenedSeconds: Double = 0,
        appleMusicPlays: Int = 0,
        spotifyPlays: Int = 0,
        topTracks: [ListeningTrackRank] = [],
        topArtists: [ListeningArtistRank] = [],
        items: [ListeningTrackSummary] = []
    ) {
        self.range = range
        self.sourceFilter = sourceFilter
        self.sortOrder = sortOrder
        self.totalPlays = totalPlays
        self.uniqueTracks = uniqueTracks
        self.totalListenedSeconds = totalListenedSeconds
        self.appleMusicPlays = appleMusicPlays
        self.spotifyPlays = spotifyPlays
        self.topTracks = topTracks
        self.topArtists = topArtists
        self.items = items
    }
}

/// Human-friendly duration formatting for the listening dashboard (e.g. `约 6 小时 18 分`).
public enum ListeningDurationFormatter {
    public static func string(seconds: Double) -> String {
        let totalSeconds = max(0, Int(seconds.rounded()))
        if totalSeconds == 0 {
            return tr("0 分钟", "0 min")
        }
        if totalSeconds < 60 {
            return tr("约 \(totalSeconds) 秒", "About \(totalSeconds) sec")
        }
        let totalMinutes = max(1, Int((Double(totalSeconds) / 60.0).rounded()))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours == 0 {
            return tr("约 \(minutes) 分钟", "About \(minutes) min")
        }
        if minutes == 0 {
            return tr("约 \(hours) 小时", "About \(hours) hr")
        }
        return tr("约 \(hours) 小时 \(minutes) 分", "About \(hours) hr \(minutes) min")
    }
}
