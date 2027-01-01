import Foundation

/// One song in "接下来播放", from Spotify's queue or the Music app's
/// playing playlist.
public struct UpNextItem: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var artist: String
    public var duration: TimeInterval?
    /// Music only: the song's place in the playing playlist, to play it.
    public var playlistIndex: Int?
    /// Music only: persistent ID of the track when reported by Music.app, used
    /// to detect playlist reordering before jumping to `playlistIndex`.
    public var persistentID: String?
    /// Spotify only: track URI (`spotify:track:...`) so clicking plays it.
    public var uri: String?
    /// A song from before the playing one: played earlier in this sitting
    /// (Spotify) or earlier in the playlist (Music). Listed above the queue.
    public var isEarlier: Bool
    /// In Liked Songs / a favorite, when the player has said so.
    public var isLiked: Bool?

    public var isPlayable: Bool {
        playlistIndex != nil || uri != nil
    }

    public init(
        id: String,
        title: String,
        artist: String,
        duration: TimeInterval? = nil,
        playlistIndex: Int? = nil,
        persistentID: String? = nil,
        uri: String? = nil,
        isEarlier: Bool = false,
        isLiked: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.duration = duration
        self.playlistIndex = playlistIndex
        self.persistentID = persistentID
        self.uri = uri
        self.isEarlier = isEarlier
        self.isLiked = isLiked
    }
}

/// The songs heard before the playing one, oldest first, so the queue can be
/// scrolled back. Spotify's queue only tells what comes next, and its
/// playlists cannot always be read, so Lyris remembers what it saw play.
public struct PlayHistory: Equatable, Sendable {
    public static let defaultLimit = 30

    private var tracks: [Track] = []
    public var items: [UpNextItem] {
        tracks.map { track in
            UpNextItem(
                id: Self.itemID(for: track),
                title: track.title,
                artist: track.artist,
                duration: track.duration > 0 ? track.duration : nil,
                uri: track.id.hasPrefix("spotify:") ? track.id : nil,
                isEarlier: true
            )
        }
    }
    public var limit: Int

    public init(limit: Int = PlayHistory.defaultLimit) {
        self.limit = max(1, limit)
    }

    /// Adds the song that just stopped being the playing one. A song heard
    /// twice is listed once, at its latest place.
    public mutating func record(_ track: Track) {
        guard !track.title.isEmpty, !track.id.hasPrefix("spotify:ad:") else { return }
        forget(track)
        tracks.append(track)
        if tracks.count > limit { tracks.removeFirst(tracks.count - limit) }
    }

    /// The playing song is not also listed as an earlier one.
    public mutating func forget(_ track: Track) {
        tracks.removeAll { MusicLibraryMatcher.isSamePlayingSong($0, as: track) }
    }

    public mutating func forget(trackID: String) {
        tracks.removeAll { $0.id == trackID }
    }

    public mutating func removeAll() {
        tracks.removeAll()
    }

    private static func itemID(for track: Track) -> String {
        guard PlayerSource(trackID: track.id) == .appleMusic else { return itemID(for: track.id) }
        let fields = [track.id, track.title, track.artist, track.album, String(track.duration)]
        return "earlier:music:" + fields.map { "\($0.utf8.count):\($0)" }.joined()
    }

    /// Never the same as a queue item's id, so one list can hold both.
    static func itemID(for trackID: String) -> String {
        "earlier:" + trackID
    }
}

/// What the Music app's playlist says around the playing song.
public struct MusicQueue: Equatable, Sendable {
    /// Songs before the playing one in the playlist, in playlist order.
    public var earlier: [UpNextItem] = []
    public var next: [UpNextItem] = []
    /// False when the playing song has no playlist to read: a song from
    /// Apple Music's online pages, a station, autoplay.
    public var isAvailable = true
    /// True when the Music app did not answer in time (-1712), distinct from
    /// an online page that genuinely has no playlist.
    public var timedOut = false

    public init(
        earlier: [UpNextItem] = [],
        next: [UpNextItem] = [],
        isAvailable: Bool = true,
        timedOut: Bool = false
    ) {
        self.earlier = earlier
        self.next = next
        self.isAvailable = isAvailable
        self.timedOut = timedOut
    }
}

/// The Music app's songs around the playing one in its current playlist,
/// one per line as title␟artist␟seconds␟index␟place␟favorited[␟persistentID],
/// where place is "e" for a song before the playing one. Music has no public
/// "Up Next"; with shuffle on, the real order is the app's own.
public enum MusicUpNextOutput {
    public static let separator: Character = "\u{1F}"
    /// What the script answers when there is no playlist to read.
    public static let unavailable = "unavailable"
    /// What the script answers when Music timed out (-1712) while reading the playlist.
    public static let timedOut = "timedout"

    public static func queue(_ text: String) -> MusicQueue {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == unavailable {
            return MusicQueue(isAvailable: false)
        }
        if trimmed == timedOut {
            return MusicQueue(isAvailable: true, timedOut: true)
        }
        let lines = text.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let didTimeOut = lines.contains(timedOut)
        let items = parse(text)
        return MusicQueue(
            earlier: items.filter(\.isEarlier),
            next: items.filter { !$0.isEarlier },
            isAvailable: true,
            timedOut: didTimeOut
        )
    }

    public static func parse(_ text: String) -> [UpNextItem] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 4, let index = Int(fields[3].trimmingCharacters(in: .whitespaces)) else { return nil }
            let title = fields[0].trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { return nil }
            let seconds = Double(fields[2].replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
            let place = fields.count > 4 ? fields[4].trimmingCharacters(in: .whitespaces) : ""
            let favorited = fields.count > 5 ? fields[5].trimmingCharacters(in: .whitespaces).lowercased() : ""
            let rawPID = fields.count > 6 ? fields[6].trimmingCharacters(in: .whitespaces) : ""
            return UpNextItem(
                id: "music-index:\(index)",
                title: title,
                artist: fields[1].trimmingCharacters(in: .whitespaces),
                duration: seconds.flatMap { $0 > 0 ? $0 : nil },
                playlistIndex: index,
                persistentID: rawPID.isEmpty ? nil : rawPID,
                isEarlier: place == "e",
                isLiked: favorited == "true" ? true : (favorited == "false" ? false : nil)
            )
        }
    }
}

extension SpotifyQueueItem {
    public var upNext: UpNextItem {
        UpNextItem(id: uri, title: title, artist: artist, duration: duration, uri: uri)
    }
}
