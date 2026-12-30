import Foundation

/// A song as reported by the player.
public struct Track: Equatable, Hashable, Sendable, Codable {
    /// Stable identity for the current item: the Spotify URI when the player
    /// reports one, otherwise a fingerprint of the metadata.
    public var id: String
    public var title: String
    public var artist: String
    public var album: String
    /// Length in seconds.
    public var duration: TimeInterval
    public var artworkURL: URL?

    public init(
        id: String,
        title: String,
        artist: String,
        album: String,
        duration: TimeInterval,
        artworkURL: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artworkURL = artworkURL
    }

    /// Key used for lyric lookups and the lyric cache. Two plays of the same
    /// recording share a key even when the player URI differs (for example
    /// a single and the album version with identical metadata).
    public var lyricsKey: String {
        [
            TextNormalizer.matchKey(title),
            TextNormalizer.matchKey(artist),
            String(Int(duration.rounded())),
        ].joined(separator: "|")
    }

    /// Edition-scoped cache and manual-import key that isolates distinct
    /// recording editions (`Live`, `Remix`, `JP Ver.`, `Instrumental`, etc.)
    /// without altering the frozen `lyricsKey` used by studio recordings and
    /// existing translation archives.
    public var editionStorageKey: String {
        let qualifiers = MusicLibraryMatcher.recordingQualifiers(forTitle: title).sorted()
        guard !qualifiers.isEmpty else { return lyricsKey }
        return "\(lyricsKey)|ed:\(qualifiers.joined(separator: ","))"
    }

    /// True for Spotify podcast episodes and ads, which never have lyrics.
    public var isSpotifyNonMusic: Bool {
        id.hasPrefix("spotify:episode:") || id.hasPrefix("spotify:ad:")
    }
}

public enum PlayerState: String, Equatable, Sendable, Codable {
    case playing
    case paused
    case stopped
}

/// One reading of the player, taken at `capturedAt` (monotonic seconds).
public struct PlayerSnapshot: Equatable, Sendable {
    public var track: Track?
    public var state: PlayerState
    /// Playback position in seconds when the snapshot was captured.
    public var position: TimeInterval
    /// 0...100, when the player reports it.
    public var volume: Int?
    public var isShuffling: Bool?
    public var repeatMode: RepeatMode?
    /// Apple Music's favorite flag; Spotify's heart comes from the Web API.
    public var isFavorite: Bool?

    /// Spotify's AppleScript only knows on or off; "on" repeats the list.
    public var isRepeating: Bool? {
        repeatMode.map { $0 != .off }
    }

    public init(
        track: Track?,
        state: PlayerState,
        position: TimeInterval,
        volume: Int? = nil,
        isShuffling: Bool? = nil,
        repeatMode: RepeatMode? = nil,
        isFavorite: Bool? = nil
    ) {
        self.track = track
        self.state = state
        self.position = position
        self.volume = volume
        self.isShuffling = isShuffling
        self.repeatMode = repeatMode
        self.isFavorite = isFavorite
    }

    public static let stopped = PlayerSnapshot(track: nil, state: .stopped, position: 0)
}
