import Foundation

/// Metadata of a lyrics search result, independent of the provider.
public struct LyricsCandidate: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var duration: TimeInterval
    public var hasSyncedLyrics: Bool

    public init(
        title: String,
        artist: String,
        album: String,
        duration: TimeInterval,
        hasSyncedLyrics: Bool
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.hasSyncedLyrics = hasSyncedLyrics
    }
}

/// Picks the search result that is most likely the playing recording.
/// Wrong lyrics are worse than none, so weak matches are rejected.
public enum LyricsMatcher {
    /// Results whose length differs by more than this are another recording.
    public static let maximumDurationDifference: TimeInterval = 4
    public static let minimumScore: Double = 5.5

    public static func score(_ candidate: LyricsCandidate, for track: Track) -> Double? {
        var score: Double = 0

        if track.duration > 0, candidate.duration > 0 {
            let difference = abs(candidate.duration - track.duration)
            guard difference <= maximumDurationDifference else { return nil }
            score += difference <= 1 ? 2 : 1
        }

        let wantedTitle = TextNormalizer.comparisonKey(track.title)
        let foundTitle = TextNormalizer.comparisonKey(candidate.title)
        let wantedTitleVariants = Set(TextNormalizer.titleVariants(track.title).map(TextNormalizer.comparisonKey))
        let foundTitleVariants = Set(TextNormalizer.titleVariants(candidate.title).map(TextNormalizer.comparisonKey))
        if wantedTitle == foundTitle
            || wantedTitleVariants.contains(foundTitle)
            || foundTitleVariants.contains(wantedTitle)
            || !wantedTitleVariants.isDisjoint(with: foundTitleVariants) {
            score += 3
        } else if !wantedTitle.isEmpty, !foundTitle.isEmpty,
                  wantedTitle.contains(foundTitle) || foundTitle.contains(wantedTitle) {
            score += 1.5
        } else {
            return nil
        }

        let wantedArtistRaw = TextNormalizer.primaryArtist(track.artist)
        let wantedArtist = TextNormalizer.comparisonKey(wantedArtistRaw)
        let foundArtist = TextNormalizer.comparisonKey(candidate.artist)
        var wantedArtistVariants = Set(TextNormalizer.artistVariants(wantedArtistRaw).map(TextNormalizer.comparisonKey))
        for collaborator in TextNormalizer.artistCollaborators(track.artist) {
            let key = TextNormalizer.comparisonKey(collaborator)
            if !key.isEmpty { wantedArtistVariants.insert(key) }
        }
        var foundArtistVariants = Set(TextNormalizer.artistVariants(candidate.artist).map(TextNormalizer.comparisonKey))
        for collaborator in TextNormalizer.artistCollaborators(candidate.artist) {
            let key = TextNormalizer.comparisonKey(collaborator)
            if !key.isEmpty { foundArtistVariants.insert(key) }
        }
        if wantedArtist == foundArtist
            || wantedArtistVariants.contains(foundArtist)
            || foundArtistVariants.contains(wantedArtist)
            || !wantedArtistVariants.isDisjoint(with: foundArtistVariants) {
            score += 2
        } else if !wantedArtist.isEmpty, !foundArtist.isEmpty,
                  wantedArtist.contains(foundArtist) || foundArtist.contains(wantedArtist) {
            score += 1.5
        }

        if !track.album.isEmpty,
           TextNormalizer.comparisonKey(track.album) == TextNormalizer.comparisonKey(candidate.album) {
            score += 0.5
        }
        if candidate.hasSyncedLyrics {
            score += 1
        }
        return score
    }

    /// Index of the best acceptable candidate.
    public static func bestIndex(_ candidates: [LyricsCandidate], for track: Track) -> Int? {
        var best: (index: Int, score: Double)?
        for (index, candidate) in candidates.enumerated() {
            guard let score = score(candidate, for: track), score >= minimumScore else { continue }
            if best == nil || score > best!.score {
                best = (index, score)
            }
        }
        return best?.index
    }
}
