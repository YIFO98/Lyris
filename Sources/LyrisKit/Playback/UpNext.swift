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
    /// Spotify only: track URI (`spotify:track:...`) so clicking plays it.
    public var uri: String?

    public var isPlayable: Bool {
        playlistIndex != nil || uri != nil
    }

    public init(
        id: String,
        title: String,
        artist: String,
        duration: TimeInterval? = nil,
        playlistIndex: Int? = nil,
        uri: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.duration = duration
        self.playlistIndex = playlistIndex
        self.uri = uri
    }
}

/// The Music app's next songs: the tracks after the playing one in its
/// current playlist, one per line as title␟artist␟seconds␟index. Music has
/// no public "Up Next"; with shuffle on, the real order is the app's own.
public enum MusicUpNextOutput {
    public static let separator: Character = "\u{1F}"

    public static func parse(_ text: String) -> [UpNextItem] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 4, let index = Int(fields[3].trimmingCharacters(in: .whitespaces)) else { return nil }
            let title = fields[0].trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { return nil }
            let seconds = Double(fields[2].replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
            return UpNextItem(
                id: "music-index:\(index)",
                title: title,
                artist: fields[1].trimmingCharacters(in: .whitespaces),
                duration: seconds.flatMap { $0 > 0 ? $0 : nil },
                playlistIndex: index
            )
        }
    }
}

extension SpotifyQueueItem {
    public var upNext: UpNextItem {
        UpNextItem(id: uri, title: title, artist: artist, duration: duration, uri: uri)
    }
}
