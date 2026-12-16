import Foundation

/// Repeat as the players name it: Spotify's AppleScript only knows on (the
/// list) and off; repeating one song takes the Web API there.
public enum RepeatMode: String, CaseIterable, Codable, Sendable {
    case off
    case all
    case one

    /// The next mode for a single repeat button: off, the list, one song.
    public func next(allowsOne: Bool) -> RepeatMode {
        switch self {
        case .off: .all
        case .all: allowsOne ? .one : .off
        case .one: .off
        }
    }
}

/// A music app on this Mac that Lyris reads through Apple events.
public enum PlayerSource: String, CaseIterable, Codable, Sendable {
    case spotify
    case appleMusic

    public var bundleIdentifier: String {
        switch self {
        case .spotify: "com.spotify.client"
        case .appleMusic: "com.apple.Music"
        }
    }

    public var displayName: String {
        switch self {
        case .spotify: "Spotify"
        case .appleMusic: "Apple Music"
        }
    }

    /// Compact tag used in Finder-readable archive file names (no spaces),
    /// such as `晴天 - 周杰伦 [AppleMusic·1a2b3c4d].json`.
    public var fileTag: String {
        switch self {
        case .spotify: "Spotify"
        case .appleMusic: "AppleMusic"
        }
    }

    /// The distributed notification the app posts when a song starts,
    /// pauses or changes.
    public var playbackNotification: String {
        switch self {
        case .spotify: "com.spotify.client.PlaybackStateChanged"
        case .appleMusic: "com.apple.Music.playerInfo"
        }
    }

    /// Which app a track id came from.
    public init?(trackID: String) {
        if trackID.hasPrefix("spotify:") {
            self = .spotify
        } else if trackID.hasPrefix(MusicScriptOutput.idPrefix) {
            self = .appleMusic
        } else {
            return nil
        }
    }
}

/// What the user picked in settings.
public enum PlayerSourcePreference: String, CaseIterable, Codable, Sendable {
    /// Whichever app is playing.
    case automatic
    case spotify
    case appleMusic

    public var fixedSource: PlayerSource? {
        switch self {
        case .automatic: nil
        case .spotify: .spotify
        case .appleMusic: .appleMusic
        }
    }
}

/// Picks the app to follow. Only a running app counts; `nil` in `states`
/// means not running.
public enum PlayerSourceChooser {
    public static func choose(
        preference: PlayerSourcePreference,
        current: PlayerSource,
        states: [PlayerSource: PlayerState]
    ) -> PlayerSource {
        if let fixed = preference.fixedSource { return fixed }
        let playing = PlayerSource.allCases.filter { states[$0] == .playing }
        // The one that is playing; with both playing, stay put so the
        // lyrics do not flip back and forth.
        if playing.count == 1 { return playing[0] }
        if playing.contains(current) { return current }
        // Nothing playing: keep a paused song where it is, else move to
        // an app that has one paused, else to one that is open at all.
        if states[current] == .paused { return current }
        if let paused = PlayerSource.allCases.first(where: { states[$0] == .paused }) { return paused }
        if states[current] != nil { return current }
        return PlayerSource.allCases.first { states[$0] != nil } ?? current
    }

    /// The app a distributed notification is about, when it says a song
    /// started playing there. Both apps put "Player State" in user info.
    public static func startedPlaying(userInfo: [AnyHashable: Any]?) -> Bool {
        (userInfo?["Player State"] as? String)?.lowercased() == "playing"
    }
}

/// Parses the one-line reading of the Music app, put together the same
/// way and separated by U+001F like Spotify's:
///
///     state ␟ position ␟ title ␟ artist ␟ album ␟ duration ␟ persistent ID ␟ shuffle ␟ repeat ␟ volume ␟ favorited
///
/// A stopped player prints only `stopped`.
public enum MusicScriptOutput {
    public static let idPrefix = "music:"

    public static func parse(_ output: String) -> PlayerSnapshot? {
        let trimmed = output.trimmingCharacters(in: .newlines)
        let fields = trimmed.split(separator: SpotifyScriptOutput.separator, omittingEmptySubsequences: false).map(String.init)
        guard let stateText = fields.first else { return nil }
        let stateName = stateText.trimmingCharacters(in: .whitespaces).lowercased()
        let state: PlayerState
        if stateName.contains("stop") {
            return .stopped
        } else if stateName.contains("pause") {
            state = .paused
        } else if stateName.contains("play") || stateName.contains("forward") || stateName.contains("rewind") {
            state = .playing
        } else {
            return nil
        }
        guard fields.count >= 7 else { return nil }

        let title = fields[2]
        let artist = fields[3]
        let album = fields[4]
        // Music reports seconds, as a real.
        let duration = SpotifyScriptOutput.number(fields[5]) ?? 0
        let persistentID = fields[6].trimmingCharacters(in: .whitespaces)
        let position = SpotifyScriptOutput.number(fields[1]) ?? 0
        let id = idPrefix + (persistentID.isEmpty
            ? [title, artist, album, String(Int(duration.rounded()))].joined(separator: "|")
            : persistentID)
        let track = Track(id: id, title: title, artist: artist, album: album, duration: duration)
        return PlayerSnapshot(
            track: track,
            state: state,
            position: max(0, duration > 0 ? min(position, duration) : position),
            volume: fields.count > 9 ? SpotifyScriptOutput.number(fields[9]).map { Int($0.rounded()) } : nil,
            isShuffling: fields.count > 7 ? SpotifyScriptOutput.bool(fields[7]) : nil,
            repeatMode: fields.count > 8 ? repeatMode(fields[8]) : nil,
            isFavorite: fields.count > 10 ? SpotifyScriptOutput.bool(fields[10]) : nil
        )
    }

    /// Music's `song repeat`: "off", "one" or "all".
    static func repeatMode(_ text: String) -> RepeatMode? {
        switch text.trimmingCharacters(in: .whitespaces).lowercased() {
        case "off": .off
        case "one": .one
        case "all": .all
        default: nil
        }
    }
}

/// Outcome of setting `favorited` in the Music app after reading the value back.
/// Online catalog streams (`URL track` not yet in the user's Library) accept
/// `set favorited` without an error and leave `favorited` false.
public enum MusicFavoriteResult: Equatable, Sendable {
    case updated(Bool)
    case requiresLibrary

    public static var libraryRequiredMessage: String {
        tr(
            "「音乐」App 仅支持对已加入资料库的歌曲标记喜爱，请先在「音乐」点 + 加入资料库",
            "The Music app only lets other apps favorite songs that are in your Library; click + in Music first."
        )
    }
}

/// A candidate track from `library playlist 1` in the Music app.
public struct MusicLibraryCandidate: Equatable, Sendable {
    public var index: Int
    public var title: String
    public var artist: String
    public var duration: TimeInterval
    /// True for `shared track` and `file track`; false for raw `URL track` streams.
    public var isLibraryKind: Bool

    public init(index: Int, title: String, artist: String, duration: TimeInterval, isLibraryKind: Bool) {
        self.index = index
        self.title = title
        self.artist = artist
        self.duration = duration
        self.isLibraryKind = isLibraryKind
    }
}

/// Matches an online Apple Music stream against tracks already in the user's
/// Library (or Favorite Songs) and verifies `favorited` read-back.
public enum MusicLibraryMatcher {
    public static let durationTolerance: TimeInterval = 3

    /// Verifies that the Music app actually persisted the requested `favorited` value.
    public static func evaluateToggle(requested: Bool, readBack: Bool?) -> MusicFavoriteResult {
        readBack == requested ? .updated(requested) : .requiresLibrary
    }

    /// Deduplicated search strings to try with Music's `search ... only names`.
    public static func searchTerms(forTitle title: String) -> [String] {
        var terms: [String] = []
        let candidates = [title, TextNormalizer.primaryTitle(title)] + Array(TextNormalizer.titleVariants(title).prefix(1))
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !terms.contains(trimmed) {
                terms.append(trimmed)
            }
        }
        return terms
    }

    /// Returns the `index` of the best matching library track, or nil when none
    /// of the candidates is the same song in the user's Library.
    public static func bestMatchIndex(
        title: String,
        artist: String,
        duration: TimeInterval,
        among candidates: [MusicLibraryCandidate]
    ) -> Int? {
        let wantedTitles = keys(title, variants: TextNormalizer.titleVariants)
        guard !wantedTitles.isEmpty else { return nil }
        let wantedArtists = artistKeys(artist)

        return candidates
            .filter { candidate in
                guard candidate.isLibraryKind else { return false }
                let candidateTitles = keys(candidate.title, variants: TextNormalizer.titleVariants)
                guard !wantedTitles.isDisjoint(with: candidateTitles) else { return false }
                if !wantedArtists.isEmpty {
                    let candidateArtists = artistKeys(candidate.artist)
                    guard !candidateArtists.isEmpty, !wantedArtists.isDisjoint(with: candidateArtists) else {
                        return false
                    }
                }
                if duration > 0, candidate.duration > 0 {
                    guard abs(candidate.duration - duration) <= durationTolerance else { return false }
                }
                return true
            }
            .min { left, right in
                let leftGap = duration > 0 && left.duration > 0 ? abs(left.duration - duration) : 0
                let rightGap = duration > 0 && right.duration > 0 ? abs(right.duration - duration) : 0
                return leftGap < rightGap
            }?
            .index
    }

    private static func keys(_ text: String, variants: (String) -> [String]) -> Set<String> {
        Set(([text] + variants(text)).map(TextNormalizer.comparisonKey).filter { !$0.isEmpty })
    }

    private static func artistKeys(_ artist: String) -> Set<String> {
        let primary = TextNormalizer.primaryArtist(artist)
        let raw = [artist, primary] + TextNormalizer.artistVariants(artist) + TextNormalizer.artistVariants(primary)
        return Set(raw.map(TextNormalizer.comparisonKey).filter { !$0.isEmpty })
    }
}

/// Volume steps for the scroll wheel and shortcuts.
public enum VolumeStep {
    /// Clamped to 0...100. A trackpad sends many small deltas; they add up
    /// to whole steps instead of being dropped.
    public static func adjusted(_ volume: Int, by delta: Int) -> Int {
        min(100, max(0, volume + delta))
    }

    /// Mute remembers the level to come back to; unmuting a level that was
    /// already 0 goes to a sensible default.
    public static func toggledMute(volume: Int, remembered: Int?) -> (volume: Int, remembered: Int?) {
        if volume > 0 { return (0, volume) }
        let back = remembered ?? 50
        return (back > 0 ? back : 50, nil)
    }
}
