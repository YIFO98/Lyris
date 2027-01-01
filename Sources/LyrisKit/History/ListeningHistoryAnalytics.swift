import Foundation

/// Aggregates per-song history entries into day / 7-day / 30-day / all-time
/// summaries, source breakdowns, Top 5 tracks, Top 3 artists, and recent lists.
public enum ListeningHistoryAnalytics {
    public static let topTracksLimit = 5
    public static let topArtistsLimit = 3
    public static let defaultRecentLimit = 40

    public static func summarize(
        entries: [ListeningHistoryStore.StoredEntry],
        range: ListeningTimeRange,
        sourceFilter: ListeningSourceFilter = .all,
        sortOrder: ListeningSortOrder = .recentFirst,
        topTracksLimit: Int = ListeningHistoryAnalytics.topTracksLimit,
        topArtistsLimit: Int = ListeningHistoryAnalytics.topArtistsLimit,
        relativeTo now: Date = Date(),
        calendar: Calendar = .current
    ) -> ListeningStatsSummary {
        var projected: [ListeningTrackSummary] = []
        projected.reserveCapacity(entries.count)

        var totalPlays = 0
        var totalListenedSeconds: Double = 0
        var appleMusicPlays = 0
        var spotifyPlays = 0

        struct ArtistBucket {
            var displayArtist: String
            var latestAt: Date
            var periodPlays: Int
            var periodListenedSeconds: Double
            var trackKeys: Set<String>
        }
        var artistBuckets: [String: ArtistBucket] = [:]

        for entry in entries {
            let record = entry.record
            guard sourceFilter.matches(record.source) else { continue }

            let matchingPlays = record.plays.filter {
                range.contains($0.playedAt, relativeTo: now, calendar: calendar)
            }
            guard !matchingPlays.isEmpty,
                  let first = matchingPlays.first?.playedAt,
                  let last = matchingPlays.last?.playedAt else {
                continue
            }

            let count = matchingPlays.count
            let seconds = matchingPlays.reduce(0.0) { $0 + $1.listenedSeconds }
            let allTimeCount = max(record.totalPlays, record.plays.count)

            let summaryItem = ListeningTrackSummary(
                record: record,
                fileURL: entry.fileURL,
                periodPlays: count,
                totalPlays: allTimeCount,
                periodListenedSeconds: seconds,
                firstPlayedAt: first,
                lastPlayedAt: last,
                playsInPeriod: matchingPlays
            )
            projected.append(summaryItem)

            totalPlays += count
            totalListenedSeconds += seconds
            switch record.source {
            case .appleMusic: appleMusicPlays += count
            case .spotify: spotifyPlays += count
            }

            let cleanArtist = record.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanArtist.isEmpty {
                let artistKey = cleanArtist.folding(
                    options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                    locale: Locale(identifier: "en_US_POSIX")
                )
                if var existing = artistBuckets[artistKey] {
                    if last >= existing.latestAt {
                        existing.displayArtist = cleanArtist
                        existing.latestAt = last
                    }
                    existing.periodPlays += count
                    existing.periodListenedSeconds += seconds
                    existing.trackKeys.insert(record.key)
                    artistBuckets[artistKey] = existing
                } else {
                    artistBuckets[artistKey] = ArtistBucket(
                        displayArtist: cleanArtist,
                        latestAt: last,
                        periodPlays: count,
                        periodListenedSeconds: seconds,
                        trackKeys: [record.key]
                    )
                }
            }
        }

        let sortedByMostPlayed = projected.sorted { lhs, rhs in
            if lhs.periodPlays != rhs.periodPlays { return lhs.periodPlays > rhs.periodPlays }
            if lhs.periodListenedSeconds != rhs.periodListenedSeconds {
                return lhs.periodListenedSeconds > rhs.periodListenedSeconds
            }
            if lhs.lastPlayedAt != rhs.lastPlayedAt { return lhs.lastPlayedAt > rhs.lastPlayedAt }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        let maxTrackPlays = sortedByMostPlayed.first?.periodPlays ?? 0
        let topTracks = sortedByMostPlayed.prefix(max(1, topTracksLimit)).map { item in
            ListeningTrackRank(
                key: item.record.key,
                title: item.title,
                artist: item.artist,
                source: item.source,
                periodPlays: item.periodPlays,
                totalPlays: item.totalPlays,
                periodListenedSeconds: item.periodListenedSeconds,
                proportion: maxTrackPlays > 0 ? Double(item.periodPlays) / Double(maxTrackPlays) : 0
            )
        }

        let sortedArtists = artistBuckets.values.sorted { lhs, rhs in
            if lhs.periodListenedSeconds != rhs.periodListenedSeconds {
                return lhs.periodListenedSeconds > rhs.periodListenedSeconds
            }
            if lhs.periodPlays != rhs.periodPlays { return lhs.periodPlays > rhs.periodPlays }
            if lhs.latestAt != rhs.latestAt { return lhs.latestAt > rhs.latestAt }
            return lhs.displayArtist.localizedCaseInsensitiveCompare(rhs.displayArtist) == .orderedAscending
        }
        let maxArtistSeconds = sortedArtists.first?.periodListenedSeconds ?? 0
        let maxArtistPlays = sortedArtists.first?.periodPlays ?? 0
        let topArtists = sortedArtists.prefix(max(1, topArtistsLimit)).map { bucket in
            let proportion: Double
            if maxArtistSeconds > 0 {
                proportion = bucket.periodListenedSeconds / maxArtistSeconds
            } else if maxArtistPlays > 0 {
                proportion = Double(bucket.periodPlays) / Double(maxArtistPlays)
            } else {
                proportion = 0
            }
            return ListeningArtistRank(
                artist: bucket.displayArtist,
                periodPlays: bucket.periodPlays,
                periodListenedSeconds: bucket.periodListenedSeconds,
                uniqueTracks: bucket.trackKeys.count,
                proportion: proportion
            )
        }

        let items: [ListeningTrackSummary]
        switch sortOrder {
        case .recentFirst:
            items = projected.sorted { lhs, rhs in
                if lhs.lastPlayedAt != rhs.lastPlayedAt { return lhs.lastPlayedAt > rhs.lastPlayedAt }
                if lhs.periodPlays != rhs.periodPlays { return lhs.periodPlays > rhs.periodPlays }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        case .mostPlayed:
            items = sortedByMostPlayed
        }

        return ListeningStatsSummary(
            range: range,
            sourceFilter: sourceFilter,
            sortOrder: sortOrder,
            totalPlays: totalPlays,
            uniqueTracks: projected.count,
            totalListenedSeconds: totalListenedSeconds,
            appleMusicPlays: appleMusicPlays,
            spotifyPlays: spotifyPlays,
            topTracks: topTracks,
            topArtists: topArtists,
            items: items
        )
    }

    /// Most recently heard songs across all time (or filtered by player), newest first,
    /// used as the temporary playlist under `队列 › 最近听过`.
    public static func recentItems(
        entries: [ListeningHistoryStore.StoredEntry],
        sourceFilter: ListeningSourceFilter = .all,
        limit: Int = defaultRecentLimit
    ) -> [ListeningTrackSummary] {
        let all = summarize(
            entries: entries,
            range: .allTime,
            sourceFilter: sourceFilter,
            sortOrder: .recentFirst
        ).items
        return Array(all.prefix(max(1, limit)))
    }

    /// Paginated, search-filtered slice of `ListeningTrackSummary` items so large
    /// libraries (800+ songs) render lazily and jump cleanly to any page or end.
    public struct PageSlice: Equatable, Sendable {
        public let items: [ListeningTrackSummary]
        public let filteredCount: Int
        public let pageIndex: Int
        public let totalPages: Int
        public let pageSize: Int
        public let displayStart: Int
        public let displayEnd: Int
    }

    public static func filterAndPaginate(
        items: [ListeningTrackSummary],
        query: String,
        pageIndex: Int,
        pageSize: Int = 50
    ) -> PageSlice {
        let safePageSize = max(1, pageSize)
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered: [ListeningTrackSummary]
        if needle.isEmpty {
            filtered = items
        } else {
            let foldedNeedle = needle.folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            filtered = items.filter { item in
                let haystack = "\(item.title)\n\(item.artist)\n\(item.album)".folding(
                    options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                    locale: Locale(identifier: "en_US_POSIX")
                )
                return haystack.contains(foldedNeedle)
            }
        }

        let count = filtered.count
        guard count > 0 else {
            return PageSlice(
                items: [],
                filteredCount: 0,
                pageIndex: 0,
                totalPages: 1,
                pageSize: safePageSize,
                displayStart: 0,
                displayEnd: 0
            )
        }
        let totalPages = max(1, (count + safePageSize - 1) / safePageSize)
        let clampedPage = min(max(0, pageIndex), totalPages - 1)
        let start = clampedPage * safePageSize
        let end = min(count, start + safePageSize)
        return PageSlice(
            items: Array(filtered[start..<end]),
            filteredCount: count,
            pageIndex: clampedPage,
            totalPages: totalPages,
            pageSize: safePageSize,
            displayStart: start + 1,
            displayEnd: end
        )
    }

    /// Which player sources should be offered in the Listening History UI.
    /// Hides Spotify filter chips and 0% breakdowns when Spotify is neither
    /// installed on this Mac nor present in any saved listening record.
    public struct SourceAvailability: Equatable, Sendable {
        public let showsAppleMusic: Bool
        public let showsSpotify: Bool

        public init(showsAppleMusic: Bool, showsSpotify: Bool) {
            self.showsAppleMusic = showsAppleMusic
            self.showsSpotify = showsSpotify
        }

        public var availableFilters: [ListeningSourceFilter] {
            var list: [ListeningSourceFilter] = [.all]
            if showsAppleMusic { list.append(.appleMusic) }
            if showsSpotify { list.append(.spotify) }
            return list
        }

        public var showsSourceSelector: Bool {
            showsAppleMusic && showsSpotify
        }

        public func normalizedFilter(_ current: ListeningSourceFilter) -> ListeningSourceFilter {
            guard showsSourceSelector else { return .all }
            switch current {
            case .all:
                return .all
            case .appleMusic:
                return showsAppleMusic ? .appleMusic : .all
            case .spotify:
                return showsSpotify ? .spotify : .all
            }
        }
    }

    public static func sourceAvailability(
        entries: [ListeningHistoryStore.StoredEntry],
        appleMusicInstalled: Bool,
        spotifyInstalled: Bool
    ) -> SourceAvailability {
        let hasAppleMusicHistory = entries.contains { $0.record.source == .appleMusic && !$0.record.plays.isEmpty }
        let hasSpotifyHistory = entries.contains { $0.record.source == .spotify && !$0.record.plays.isEmpty }
        let showsAppleMusic = appleMusicInstalled || hasAppleMusicHistory
        let showsSpotify = spotifyInstalled || hasSpotifyHistory
        if !showsAppleMusic && !showsSpotify {
            return SourceAvailability(showsAppleMusic: true, showsSpotify: false)
        }
        return SourceAvailability(showsAppleMusic: showsAppleMusic, showsSpotify: showsSpotify)
    }
}
