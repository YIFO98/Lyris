import Foundation

/// Results for a listener to inspect. This path never selects or saves lyrics.
public enum ManualLyricsSearch {
    public struct ResultPage: Sendable {
        public let hits: [LyricsSearchHit]
        /// A second, title-only lookup was attempted.
        public let usedTitleOnly: Bool
        public let fallbackFailed: Bool

        public init(hits: [LyricsSearchHit], usedTitleOnly: Bool = false, fallbackFailed: Bool = false) {
            self.hits = hits
            self.usedTitleOnly = usedTitleOnly
            self.fallbackFailed = fallbackFailed
        }
    }

    public static func suggestedQuery(for track: Track) -> String {
        [TextNormalizer.primaryTitle(track.title), TextNormalizer.primaryArtist(track.artist)]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Only the untouched suggestion may also be searched without its artist.
    /// Both requests go through the same LRCLIB free-text lookup.
    public static func search(
        _ text: String,
        for track: Track?,
        lookup: @Sendable (String) async throws -> [LyricsSearchHit]
    ) async throws -> ResultPage {
        func request(_ query: String) async throws -> [LyricsSearchHit] {
            try Task.checkCancellation()
            do {
                let hits = try await lookup(query)
                try Task.checkCancellation()
                return hits
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                throw error
            }
        }

        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return ResultPage(hits: []) }
        var hits = try await request(words)
        guard let track else { return ResultPage(hits: unique(hits)) }

        let title = TextNormalizer.primaryTitle(track.title)
        let shouldBroaden = !title.isEmpty && words != title
            && text.utf8.elementsEqual(suggestedQuery(for: track).utf8)
            && !hits.contains { matchesRecording($0, for: track) }
        var fallbackFailed = false
        if shouldBroaden {
            do {
                hits += try await request(title)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                fallbackFailed = true
            }
        }
        let ordered = ranked(hits, for: track)
        try Task.checkCancellation()
        return ResultPage(hits: ordered, usedTitleOnly: shouldBroaden, fallbackFailed: fallbackFailed)
    }

    /// A same-name cover, another edition or a distant duration should never
    /// suppress the second search, even when it has timed lyrics.
    public static func matchesRecording(_ hit: LyricsSearchHit, for track: Track) -> Bool {
        guard hit.isSynced else { return false }
        return matchesRecordingIdentity(hit, for: track)
    }

    /// True when `hit` matches the track's title, recording edition, credits
    /// and duration, whether or not the draft carries line timestamps.
    public static func matchesRecordingIdentity(_ hit: LyricsSearchHit, for track: Track) -> Bool {
        guard let gap = hit.durationGap(to: track), gap <= LyricsMatcher.maximumDurationDifference else { return false }
        return matchesMetadata(hit, for: track)
    }

    /// Whether the currently playing track is known to already have synced lyrics.
    public enum ExistingLyricsState: Equatable, Sendable {
        /// Confirmed that no synced lyrics are present (not found, unsynced, or instrumental).
        case noneOrUnsynced
        /// Confirmed synced lyrics are currently present.
        case synced
        /// Loading, failed, idle, or disk state cannot be verified; never permit one-click downgrade.
        case unknown
    }

    /// True when a candidate may offer a one-click "Use" button in the search
    /// list without opening a review sheet first.
    /// Plain text requires review whenever its identity/duration is unverified,
    /// when the current track's synced status is unknown (loading/failed), or
    /// when the song already has synced lyrics that would lose timing.
    public static func allowsDirectUse(
        _ hit: LyricsSearchHit,
        for track: Track,
        existingLyrics: ExistingLyricsState
    ) -> Bool {
        guard existingLyrics != .unknown else { return false }
        if hit.isSynced {
            return matchesRecording(hit, for: track)
        }
        return existingLyrics == .noneOrUnsynced && matchesRecordingIdentity(hit, for: track)
    }

    /// Convenience overload when the caller has already established whether
    /// synced lyrics exist for `track`.
    public static func allowsDirectUse(
        _ hit: LyricsSearchHit,
        for track: Track,
        hasSyncedLyrics: Bool
    ) -> Bool {
        allowsDirectUse(hit, for: track, existingLyrics: hasSyncedLyrics ? .synced : .noneOrUnsynced)
    }

    private static func timedMatch(_ hit: LyricsSearchHit, for track: Track) -> Bool {
        hit.isSynced && matchesMetadata(hit, for: track)
    }

    private static func matchesMetadata(_ hit: LyricsSearchHit, for track: Track) -> Bool {
        guard MusicLibraryMatcher.isTitleCandidate(hit.title, forTitle: track.title),
              !TextNormalizer.primaryArtist(track.artist).isEmpty,
              !TextNormalizer.primaryArtist(hit.artist).isEmpty else { return false }
        guard !TextNormalizer.hasConflictingCreditDisambiguator(
            title: track.title, artist: track.artist,
            otherTitle: hit.title, otherArtist: hit.artist
        ) else { return false }
        let wanted = TextNormalizer.recordingCreditKeys(title: track.title, artist: track.artist)
        let found = TextNormalizer.recordingCreditKeys(title: hit.title, artist: hit.artist)
        guard let lead = wanted.first, !found.isEmpty else { return false }
        // Complete credits may be listed in reverse. In a partial credit,
        // require the same lead and reject explicit guest substitutions.
        let left = Set(wanted), right = Set(found)
        return left == right || (lead == found.first && !TextNormalizer.conflictingCreditKeys(left, right))
    }

    /// Rank once per hit. Keep provider order for equal candidates, including
    /// alternative takes for which no duration is available.
    public static func ranked(_ hits: [LyricsSearchHit], for track: Track) -> [LyricsSearchHit] {
        let title = TextNormalizer.comparisonKey(track.title)
        return unique(hits).enumerated().map { index, hit in
            let tier: Int
            let gap = hit.durationGap(to: track)
            // A different or missing duration still prompts a second search.
            // Prefer the right performer and edition to a similarly long
            // namesake, without granting the draft a verified match.
            if timedMatch(hit, for: track) {
                tier = 0
            } else if ((!title.isEmpty && title == TextNormalizer.comparisonKey(hit.title)
                        && !TextNormalizer.hasConflictingTitleSubtitle(hit.title, track.title))
                       || MusicLibraryMatcher.isTitleCandidate(hit.title, forTitle: track.title)) {
                tier = hit.isSynced ? 1 : 2
            } else {
                tier = hit.isSynced ? 3 : 4
            }
            let distance = gap ?? .infinity
            return (hit: hit, key: (tier, distance.isFinite ? distance : .infinity, index))
        }.sorted { $0.key < $1.key }.map(\.hit)
    }

    /// Results without catalogue IDs receive page-local negative IDs. Compare
    /// the full draft instead so equal IDs never erase a different timeline.
    private static func unique(_ hits: [LyricsSearchHit]) -> [LyricsSearchHit] {
        struct Draft: Hashable {
            let source, title, artist, album, lrc: String
            let duration: TimeInterval?
            let isSynced: Bool
        }
        var seen = Set<Draft>()
        return hits.filter { hit in
            seen.insert(Draft(
                source: hit.source, title: hit.title, artist: hit.artist, album: hit.album,
                lrc: hit.lrc, duration: hit.duration, isSynced: hit.isSynced
            )).inserted
        }
    }
}
