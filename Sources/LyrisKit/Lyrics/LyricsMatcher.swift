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

        let wantedTitle = TextNormalizer.matchKey(track.title)
        let foundTitle = TextNormalizer.matchKey(candidate.title)
        if wantedTitle == foundTitle {
            score += 3
        } else if !wantedTitle.isEmpty, !foundTitle.isEmpty,
                  wantedTitle.contains(foundTitle) || foundTitle.contains(wantedTitle) {
            score += 1.5
        } else {
            return nil
        }

        let wantedArtist = TextNormalizer.matchKey(TextNormalizer.primaryArtist(track.artist))
        let foundArtist = TextNormalizer.matchKey(candidate.artist)
        if wantedArtist == foundArtist {
            score += 2
        } else if !wantedArtist.isEmpty, !foundArtist.isEmpty,
                  wantedArtist.contains(foundArtist) || foundArtist.contains(wantedArtist) {
            score += 1.5
        }

        if !track.album.isEmpty,
           TextNormalizer.matchKey(track.album) == TextNormalizer.matchKey(candidate.album) {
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
