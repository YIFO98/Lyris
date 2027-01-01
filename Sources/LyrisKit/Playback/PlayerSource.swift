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

/// Picks the app to follow. Only a running app counts in `states` (`nil` means
/// not running). When no app is running in automatic mode and `installed` is
/// supplied, falls back from an uninstalled source to an installed one so the
/// UI never gets stuck nagging about a removed player.
public enum PlayerSourceChooser {
    public static func initialSource(
        running: Set<PlayerSource>,
        installed: Set<PlayerSource>
    ) -> PlayerSource {
        if !running.contains(.spotify), running.contains(.appleMusic) {
            return .appleMusic
        }
        if !installed.contains(.spotify), installed.contains(.appleMusic) {
            return .appleMusic
        }
        return .spotify
    }

    public static func choose(
        preference: PlayerSourcePreference,
        current: PlayerSource,
        states: [PlayerSource: PlayerState],
        installed: Set<PlayerSource>? = nil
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
        if let open = PlayerSource.allCases.first(where: { states[$0] != nil }) { return open }
        // Nothing running: if the current source is not installed on this Mac,
        // move to one that is installed rather than staying on "not found".
        if let installed, !installed.contains(current),
           let available = PlayerSource.allCases.first(where: { installed.contains($0) }) {
            return available
        }
        return current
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
        if title.trimmingCharacters(in: .whitespaces).isEmpty,
           artist.trimmingCharacters(in: .whitespaces).isEmpty,
           persistentID.isEmpty {
            return .stopped
        }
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

/// Identity of a specific Apple Music track captured at the moment the user
/// clicked an action (favorite, add to playlist, or queue jump), so background
/// Apple Event work never mutates a different song after a track change.
public struct MusicTrackTarget: Equatable, Sendable {
    public var trackID: String
    public var persistentID: String
    public var title: String
    public var artist: String
    public var duration: TimeInterval

    public init(
        trackID: String,
        persistentID: String,
        title: String,
        artist: String,
        duration: TimeInterval
    ) {
        self.trackID = trackID
        self.persistentID = persistentID
        self.title = title
        self.artist = artist
        self.duration = duration
    }

    public init(track: Track) {
        let pid: String
        if track.id.hasPrefix(MusicScriptOutput.idPrefix), !track.id.contains("|") {
            pid = String(track.id.dropFirst(MusicScriptOutput.idPrefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            pid = ""
        }
        self.init(
            trackID: track.id,
            persistentID: pid,
            title: track.title,
            artist: track.artist,
            duration: track.duration
        )
    }
}

/// Outcome of setting `favorited` in the Music app after confirming persistence.
/// Apple Music catalog streams (`URL track`) update `favorited` asynchronously
/// in the cloud and materialize in `喜爱歌曲` / `Favorite Songs`; `.requiresLibrary`
/// is returned only when a non-catalog stream or offline player cannot persist it,
/// while `.interrupted` indicates the track changed or task was cancelled mid-poll.
public enum MusicFavoriteResult: Equatable, Sendable {
    case updated(Bool)
    case interrupted
    case requiresLibrary

    public static var libraryRequiredMessage: String {
        tr(
            "「音乐」App 暂未同步此流媒体曲目的喜爱状态，请先在「音乐」点 ★ 或 + 加入资料库",
            "The Music app could not favorite this stream directly; click ★ or + to add it to your Library in Music first."
        )
    }
}

/// One `Music.app` playlist search probe. Combined `title + artist` queries run
/// across all searchable fields (`namesOnly == false`) so short or common titles
/// like `"我"` or `"Love"` narrow to a handful of tracks instead of ratusan hits.
public struct MusicLibrarySearchQuery: Equatable, Sendable {
    public var term: String
    public var namesOnly: Bool

    public init(term: String, namesOnly: Bool) {
        self.term = term
        self.namesOnly = namesOnly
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
        var candidates = [title]
        if title.contains("（") || title.contains("）") || title.contains("【") || title.contains("】") {
            let halfWidth = title
                .replacingOccurrences(of: "（", with: "(")
                .replacingOccurrences(of: "）", with: ")")
                .replacingOccurrences(of: "【", with: "[")
                .replacingOccurrences(of: "】", with: "]")
            var spacedHalfWidth = ""
            for ch in halfWidth {
                if (ch == "(" || ch == "["),
                   let prev = spacedHalfWidth.last,
                   !prev.isWhitespace {
                    spacedHalfWidth.append(" ")
                }
                spacedHalfWidth.append(ch)
            }
            candidates.append(spacedHalfWidth)
            candidates.append(halfWidth)
        }
        candidates.append(TextNormalizer.primaryTitle(title))
        candidates += Array(TextNormalizer.titleVariants(title).prefix(1))
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !terms.contains(trimmed) {
                terms.append(trimmed)
            }
        }
        return terms
    }

    /// Ordered search probes for `Music.app`: tries combined `title + artist`
    /// queries first (fast O(1) narrowing even in 2,000+ track playlists and
    /// immune to short-title truncation on 1-character titles like `"我"`),
    /// then falls back to title-only `namesOnly` terms when artist credits use
    /// different scripts across regions.
    public static func searchQueries(forTitle title: String, artist: String) -> [MusicLibrarySearchQuery] {
        var queries: [MusicLibrarySearchQuery] = []
        var seen: Set<String> = []
        func append(_ term: String, namesOnly: Bool) {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = "\(namesOnly ? "N" : "A"):\(trimmed.lowercased())"
            if seen.insert(key).inserted {
                queries.append(MusicLibrarySearchQuery(term: trimmed, namesOnly: namesOnly))
            }
        }

        let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedArtist.isEmpty {
            let primaryTitle = TextNormalizer.primaryTitle(title).trimmingCharacters(in: .whitespacesAndNewlines)
            var titleSeeds: [String] = []
            if !primaryTitle.isEmpty { titleSeeds.append(primaryTitle) }
            for variant in TextNormalizer.titleVariants(title).prefix(1) where !titleSeeds.contains(variant) {
                titleSeeds.append(variant)
            }

            let leadArtist = TextNormalizer.primaryArtist(trimmedArtist).trimmingCharacters(in: .whitespacesAndNewlines)
            var artistSeeds: [String] = []
            if !leadArtist.isEmpty { artistSeeds.append(leadArtist) }
            for variant in TextNormalizer.artistVariants(trimmedArtist).prefix(2) where !artistSeeds.contains(variant) {
                artistSeeds.append(variant)
            }

            var combinedCount = 0
            outer: for tSeed in titleSeeds {
                for aSeed in artistSeeds {
                    append("\(tSeed) \(aSeed)", namesOnly: false)
                    combinedCount += 1
                    if combinedCount >= 3 { break outer }
                }
            }
        }

        for term in searchTerms(forTitle: title) {
            append(term, namesOnly: true)
        }
        return queries
    }

    /// Fast title + edition pre-check so large fallback search result lists can
    /// skip extra Apple Event IPC (`artist`, `duration`) on unrelated titles.
    public static func isTitleCandidate(_ candidateTitle: String, forTitle wantedTitle: String) -> Bool {
        let wantedTitles = keys(wantedTitle, variants: TextNormalizer.titleVariants)
        guard !wantedTitles.isEmpty else { return false }
        let candidateTitles = keys(candidateTitle, variants: TextNormalizer.titleVariants)
        guard !wantedTitles.isDisjoint(with: candidateTitles) else { return false }
        guard recordingQualifiers(forTitle: candidateTitle) == recordingQualifiers(forTitle: wantedTitle) else {
            return false
        }
        return !TextNormalizer.hasConflictingTitleSubtitle(candidateTitle, wantedTitle)
            && !TextNormalizer.hasConflictingAliasGuests(
                title: candidateTitle, artist: "",
                otherTitle: wantedTitle, otherArtist: ""
            )
    }

    /// Returns true when metadata is strong enough to safely match persisted
    /// library copies for mutating operations (favorite/unfavorite/playlist add).
    /// A bare title with neither artist nor positive duration is too ambiguous.
    public static func hasReliableRecordingIdentity(
        title: String,
        artist: String,
        duration: TimeInterval
    ) -> Bool {
        let wantedTitles = keys(title, variants: TextNormalizer.titleVariants)
        guard !wantedTitles.isEmpty else { return false }
        let wantedArtists = artistKeys(artist)
        return !wantedArtists.isEmpty || duration > 0
    }

    /// Returns true when two Apple Music track observations represent the same
    /// recording (tolerating transient URL-track <-> library-track persistent ID
    /// transitions while rejecting different songs of the same title/artist with
    /// incompatible durations or recording editions).
    public static func isSameRecording(
        persistentID lhsPID: String,
        title lhsTitle: String,
        artist lhsArtist: String,
        duration lhsDuration: TimeInterval,
        asPersistentID rhsPID: String,
        title rhsTitle: String,
        artist rhsArtist: String,
        duration rhsDuration: TimeInterval
    ) -> Bool {
        let leftPID = lhsPID.trimmingCharacters(in: .whitespacesAndNewlines)
        let rightPID = rhsPID.trimmingCharacters(in: .whitespacesAndNewlines)
        let leftTitles = keys(lhsTitle, variants: TextNormalizer.titleVariants)
        let rightTitles = keys(rhsTitle, variants: TextNormalizer.titleVariants)
        let leftArtists = artistKeys(lhsArtist)
        let rightArtists = artistKeys(rhsArtist)
        if !leftPID.isEmpty, !rightPID.isEmpty, leftPID == rightPID {
            // Even when persistent IDs match, reject snapshots whose known
            // title blatantly contradicts the other side along with a
            // conflicting known artist or incompatible duration (e.g. a
            // stale hybrid snapshot pairing A's metadata with B's ID).
            let titlesConflict = !leftTitles.isEmpty && !rightTitles.isEmpty
                && leftTitles.isDisjoint(with: rightTitles)
            if titlesConflict {
                let artistsConflict = !leftArtists.isEmpty && !rightArtists.isEmpty
                    && leftArtists.isDisjoint(with: rightArtists)
                let durationsConflict = lhsDuration > 0 && rhsDuration > 0
                    && abs(lhsDuration - rhsDuration) > durationTolerance
                if artistsConflict || durationsConflict {
                    return false
                }
            }
            return true
        }
        guard !leftTitles.isEmpty, !leftTitles.isDisjoint(with: rightTitles) else {
            return false
        }
        guard recordingQualifiers(forTitle: lhsTitle) == recordingQualifiers(forTitle: rhsTitle) else {
            return false
        }
        guard !TextNormalizer.hasConflictingTitleSubtitle(lhsTitle, rhsTitle) else {
            return false
        }
        guard !TextNormalizer.hasConflictingAliasGuests(
            title: lhsTitle, artist: lhsArtist, otherTitle: rhsTitle, otherArtist: rhsArtist
        ) else {
            return false
        }
        guard !TextNormalizer.hasConflictingCreditDisambiguator(
            title: lhsTitle, artist: lhsArtist, otherTitle: rhsTitle, otherArtist: rhsArtist
        ) else {
            return false
        }
        if !leftArtists.isEmpty, !rightArtists.isEmpty {
            guard !leftArtists.isDisjoint(with: rightArtists) else { return false }
        }
        if lhsDuration > 0, rhsDuration > 0 {
            guard abs(lhsDuration - rhsDuration) <= durationTolerance else { return false }
        } else if !leftPID.isEmpty, !rightPID.isEmpty, leftPID != rightPID {
            // Two distinct persistent IDs with missing duration on either side
            // cannot prove they are the same recording.
            return false
        }
        // Without a matching persistent ID, require at least artist agreement or
        // positive duration agreement (never match by bare title alone).
        let artistVerified = !leftArtists.isEmpty && !rightArtists.isEmpty
        let durationVerified = lhsDuration > 0 && rhsDuration > 0
        return artistVerified || durationVerified
    }

    /// A station can report one persistent ID for successive songs. Keep
    /// the existing recording checks for library transfers, but don't let
    /// that ID override contradictory metadata on the playing stream.
    public static func isSamePlayingSong(
        persistentID lhsPID: String, title lhsTitle: String, artist lhsArtist: String, duration lhsDuration: TimeInterval,
        asPersistentID rhsPID: String, title rhsTitle: String, artist rhsArtist: String, duration rhsDuration: TimeInterval
    ) -> Bool {
        guard isSameRecording(
            persistentID: lhsPID, title: lhsTitle, artist: lhsArtist, duration: lhsDuration,
            asPersistentID: rhsPID, title: rhsTitle, artist: rhsArtist, duration: rhsDuration
        ) else { return false }
        guard !TextNormalizer.hasConflictingAliasGuests(
            title: lhsTitle, artist: lhsArtist, otherTitle: rhsTitle, otherArtist: rhsArtist
        ) else { return false }
        guard !TextNormalizer.hasConflictingTitleSubtitle(lhsTitle, rhsTitle) else { return false }
        guard !TextNormalizer.hasConflictingCreditDisambiguator(
            title: lhsTitle, artist: lhsArtist, otherTitle: rhsTitle, otherArtist: rhsArtist
        ) else { return false }
        let id = lhsPID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id == rhsPID.trimmingCharacters(in: .whitespacesAndNewlines) else { return true }
        if lhsDuration > 0, rhsDuration > 0, abs(lhsDuration - rhsDuration) > durationTolerance { return false }
        if !lhsTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !rhsTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !isTitleCandidate(rhsTitle, forTitle: lhsTitle) { return false }
        if !lhsArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !rhsArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           artistKeys(lhsArtist).isDisjoint(with: artistKeys(rhsArtist)) { return false }
        return true
    }

    /// Spotify continues to use the URI. Apple Music can fill fields late,
    /// and saving the same recording to the library can replace its ID.
    public static func isSamePlayingSong(_ lhs: Track?, as rhs: Track?) -> Bool {
        guard let lhs, let rhs else { return lhs == rhs }
        guard PlayerSource(trackID: lhs.id) == .appleMusic, PlayerSource(trackID: rhs.id) == .appleMusic else {
            return lhs.id == rhs.id
        }
        if lhs == rhs { return true }
        let a = MusicTrackTarget(track: lhs)
        let b = MusicTrackTarget(track: rhs)
        return isSamePlayingSong(
            persistentID: a.persistentID, title: a.title, artist: a.artist, duration: a.duration,
            asPersistentID: b.persistentID, title: b.title, artist: b.artist, duration: b.duration
        )
    }

    /// Returns `true` when at least one candidate passes title, edition,
    /// known-artist, and duration filters (before cross-artist ambiguity
    /// disambiguation). Used when collecting raw candidates per playlist so
    /// conflicting artists in one playlist are preserved until merged across
    /// all playlists.
    public static func hasMatchingCandidates(
        title: String,
        artist: String,
        duration: TimeInterval,
        among candidates: [MusicLibraryCandidate]
    ) -> Bool {
        !filteredCandidates(title: title, artist: artist, duration: duration, among: candidates).isEmpty
    }

    private static func filteredCandidates(
        title: String,
        artist: String,
        duration: TimeInterval,
        among candidates: [MusicLibraryCandidate]
    ) -> [MusicLibraryCandidate] {
        let wantedTitles = keys(title, variants: TextNormalizer.titleVariants)
        guard !wantedTitles.isEmpty else { return [] }
        let wantedArtists = artistKeys(artist)
        // Never match library tracks by title alone when both artist and
        // duration are missing (prevents batch-mutating unrelated songs).
        guard !wantedArtists.isEmpty || duration > 0 else { return [] }
        let wantedQualifiers = recordingQualifiers(forTitle: title)

        return candidates.filter { candidate in
            guard candidate.isLibraryKind else { return false }
            let candidateTitles = keys(candidate.title, variants: TextNormalizer.titleVariants)
            guard !wantedTitles.isDisjoint(with: candidateTitles) else { return false }
            guard recordingQualifiers(forTitle: candidate.title) == wantedQualifiers else {
                return false
            }
            guard !TextNormalizer.hasConflictingTitleSubtitle(candidate.title, title) else {
                return false
            }
            guard !TextNormalizer.hasConflictingAliasGuests(
                title: title, artist: artist, otherTitle: candidate.title, otherArtist: candidate.artist
            ) else {
                return false
            }
            guard !TextNormalizer.hasConflictingCreditDisambiguator(
                title: title, artist: artist, otherTitle: candidate.title, otherArtist: candidate.artist
            ) else {
                return false
            }
            if !wantedArtists.isEmpty {
                let candidateArtists = artistKeys(candidate.artist)
                guard !candidateArtists.isEmpty, !wantedArtists.isDisjoint(with: candidateArtists) else {
                    return false
                }
            } else {
                // Without a wanted artist, require a verified duration on the candidate.
                guard candidate.duration > 0 else { return false }
            }
            if duration > 0 {
                guard candidate.duration > 0,
                      abs(candidate.duration - duration) <= durationTolerance else { return false }
            }
            return true
        }
    }

    /// Returns all matching library candidate `index` values ordered from best
    /// match (exact full-title match, then closest duration) to remaining copies
    /// (such as duplicate Single + Album releases in `喜爱歌曲`).
    public static func matchingIndices(
        title: String,
        artist: String,
        duration: TimeInterval,
        among candidates: [MusicLibraryCandidate]
    ) -> [Int] {
        let wantedArtists = artistKeys(artist)
        let wantedFullTitle = fullTitleKey(title)

        let matched = filteredCandidates(title: title, artist: artist, duration: duration, among: candidates)
            .sorted { left, right in
                let leftExact = !wantedFullTitle.isEmpty && fullTitleKey(left.title) == wantedFullTitle
                let rightExact = !wantedFullTitle.isEmpty && fullTitleKey(right.title) == wantedFullTitle
                if leftExact != rightExact {
                    return leftExact
                }
                let leftGap = duration > 0 && left.duration > 0 ? abs(left.duration - duration) : 0
                let rightGap = duration > 0 && right.duration > 0 ? abs(right.duration - duration) : 0
                if leftGap != rightGap {
                    return leftGap < rightGap
                }
                return left.index < right.index
            }

        // If artist was unknown and matching candidates belong to conflicting
        // distinct artists, refuse an ambiguous match rather than mutating both.
        if wantedArtists.isEmpty, matched.count > 1 {
            let distinctArtistGroups = Set(matched.compactMap { candidate -> String? in
                let key = TextNormalizer.comparisonKey(TextNormalizer.primaryArtist(candidate.artist))
                return key.isEmpty ? nil : key
            })
            if distinctArtistGroups.count > 1 {
                return []
            }
        }

        return matched.map(\.index)
    }

    /// Returns the `index` of the best matching library track, or nil when none
    /// of the candidates is the same song and recording edition in the user's
    /// Library or Favorite Songs.
    public static func bestMatchIndex(
        title: String,
        artist: String,
        duration: TimeInterval,
        among candidates: [MusicLibraryCandidate]
    ) -> Int? {
        matchingIndices(title: title, artist: artist, duration: duration, among: candidates).first
    }

    /// Read-only fallbacks, most recent first. Only the current rules can
    /// establish an active recording identity or select a new storage key.
    enum RecordingQualifierEra {
        case current, singleClause, extendedAngles, middle, legacy
    }

    static let legacyQualifierEras: [RecordingQualifierEra] = [.singleClause, .extendedAngles, .middle, .legacy]

    /// Normalized recording-edition tags (language version, live, acoustic, remix,
    /// instrumental, cover, demo, custom mixes, or custom version designators like
    /// `(7 ver.)`) so distinct recordings of similar length never cross-match.
    public static func recordingQualifiers(forTitle title: String) -> Set<String> {
        recordingQualifiers(forTitle: title, era: .current)
    }

    static func recordingQualifiers(forTitle title: String, includeExtended: Bool) -> Set<String> {
        recordingQualifiers(forTitle: title, era: includeExtended ? .current : .legacy)
    }

    static func recordingQualifiers(forTitle title: String, era: RecordingQualifierEra) -> Set<String> {
        let angleMode: TextNormalizer.AngleBracketMode = switch era {
        case .current: .current
        case .singleClause: .singleClause
        case .extendedAngles: .extendedLegacy
        case .middle: .shortLegacy
        case .legacy: .none
        }
        var tags: Set<String> = []
        if let lang = TextNormalizer.languageEdition(title, angleMode: angleMode) {
            tags.insert("lang:\(lang)")
        }
        if TextNormalizer.hasInstrumentalMarker(title, angleMode: angleMode) {
            tags.insert("instrumental")
        }
        if TextNormalizer.isCoverCredit(title) {
            tags.insert("cover")
        }

        let simplified = TextNormalizer.toSimplified(title)
        let packagingWords: Set<String> = [
            "remaster", "remastered", "deluxe", "bonus", "explicit", "clean", "anniversary",
        ]
        let sharedCrossEditionWords: Set<String> = [
            "acoustic", "unplugged", "不插电",
            "extended", "vip", "mashup", "bootleg", "club",
            "demo", "nightcore", "slowed", "sped", "up", "short", "radio", "tv", "size",
            "instrumental", "inst", "karaoke", "cover",
            "jp", "jpn", "japanese", "zh", "chn", "chinese", "mandarin", "cantonese",
            "en", "eng", "english", "kr", "kor", "korean",
            "日文版", "日语版", "中文版", "国语版", "粤语版", "英文版", "英语版", "韩文版", "韩语版",
        ]
        var hasStandaloneExtendedClause = false
        for rawSegment in TextNormalizer.qualifierSegments(of: simplified, angleMode: angleMode) {
            let foldedSegment = rawSegment.folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !foldedSegment.isEmpty else { continue }
            // Split comma/semicolon-grouped qualifiers BEFORE skipping `feat.` so
            // `(feat. Bayside, Live)`, `(Live at East Hall, 2021)`, and
            // `(Bayside Remix, Extended)` keep their non-credit clauses intact.
            let subClauses = TextNormalizer.recordingClauses(foldedSegment, mode: angleMode)
            var segmentLiveSpecific: [String]? = nil
            var readingLiveDetails = false
            for trimmed in subClauses {
                if TextNormalizer.isCreditOrSourceClause(trimmed, mode: angleMode) {
                    readingLiveDetails = false
                    continue
                }
                let tokens = qualifierTokens(trimmed)
                let tokenSet = Set(tokens)
                var matchedSpecificCategory = false
                let marksLive = tokenSet.contains("live") || trimmed.contains("现场") || trimmed.contains("演唱会")
                // Preserve the city and the complete date across punctuation:
                // "(Live, Oslo, May 12, 2024)" and "(Live in Oslo May 12 2024)".
                // A new edition or credit ends the run of venue/date clauses.
                if marksLive {
                    tags.insert("live")
                    matchedSpecificCategory = true
                    readingLiveDetails = true
                } else if readingLiveDetails {
                    readingLiveDetails = tokenSet.isDisjoint(with: packagingWords)
                        && tokenSet.isDisjoint(with: sharedCrossEditionWords)
                        && tokenSet.isDisjoint(with: ["ver", "version", "mix", "remix", "edit", "re-record"])
                        && !trimmed.contains("版") && !trimmed.contains("不插电")
                        && TextNormalizer.languageEdition("(\(trimmed))") == nil
                }
                if readingLiveDetails {
                    let genericLiveWords: Set<String> = [
                        "live", "ver", "version", "edit", "mix", "recording", "recorded", "performance",
                        "session", "sessions", "at", "in", "on", "from", "the", "of", "and",
                        "现场", "现场版", "演唱会", "演唱会版", "版", "纯享", "纯享版",
                    ]
                    let liveSpecific = tokens.filter {
                        !genericLiveWords.contains($0)
                            && !packagingWords.contains($0)
                            && !sharedCrossEditionWords.contains($0)
                    }
                    if !liveSpecific.isEmpty {
                        segmentLiveSpecific = (segmentLiveSpecific ?? []) + liveSpecific
                    }
                }
                if tokenSet.contains("acoustic") || tokenSet.contains("unplugged") || trimmed.contains("不插电") {
                    tags.insert("acoustic")
                    matchedSpecificCategory = true
                }
                if tokenSet.contains("remix") || tokenSet.contains("remixed") || tokenSet.contains("vip")
                    || tokenSet.contains("mashup") || tokenSet.contains("bootleg") || trimmed.contains("club mix")
                    || trimmed.contains("dj版") || trimmed.contains("混音版") {
                    tags.insert("remix")
                    matchedSpecificCategory = true
                    // Keep same-producer remix sub-variants distinct (`Extended`, `VIP`,
                    // `Mashup`, `Bootleg`, producer-credited `Club Mix`) while keeping
                    // uncredited `(Club Mix)` compatible with `["remix"]`.
                    if tokenSet.contains("extended") { tags.insert("extended") }
                    if tokenSet.contains("vip") { tags.insert("vip") }
                    if tokenSet.contains("mashup") { tags.insert("mashup") }
                    if tokenSet.contains("bootleg") { tags.insert("bootleg") }
                    let genericRemixWords: Set<String> = [
                        "remix", "remixed", "remixes", "vip", "mashup", "bootleg", "club", "mix",
                        "ver", "version", "edit", "radio", "extended", "original", "official", "full",
                        "dj", "混音", "混音版", "版", "by", "the", "a",
                    ]
                    let remixSpecific = tokens.filter {
                        !genericRemixWords.contains($0)
                            && !packagingWords.contains($0)
                            && !sharedCrossEditionWords.contains($0)
                    }
                    if !remixSpecific.isEmpty {
                        tags.insert("remix:\(remixSpecific.joined(separator: "_"))")
                        if trimmed.contains("club mix") {
                            tags.insert("clubmix")
                        }
                    }
                }
                if !matchedSpecificCategory,
                   tokenSet.contains("extended"),
                   !tokenSet.contains("mix") {
                    let extendedOnlyWords: Set<String> = ["extended", "ver", "version", "edit"]
                    if tokenSet.isSubset(of: extendedOnlyWords) {
                        hasStandaloneExtendedClause = true
                        matchedSpecificCategory = true
                    }
                }
                if tokenSet.contains("demo") || trimmed.contains("试听版") {
                    tags.insert("demo")
                    matchedSpecificCategory = true
                }
                if tokenSet.contains("nightcore") || trimmed.contains("sped up") || trimmed.contains("加速版") {
                    tags.insert("spedup")
                    matchedSpecificCategory = true
                }
                if tokenSet.contains("slowed") || trimmed.contains("降速版") {
                    tags.insert("slowed")
                    matchedSpecificCategory = true
                }
                if trimmed.contains("radio edit") || trimmed.contains("tv size")
                    || (tokenSet.contains("short") && (tokenSet.contains("ver") || tokenSet.contains("version") || tokenSet.contains("edit"))) {
                    tags.insert("short")
                    matchedSpecificCategory = true
                }
                if trimmed.contains("taylor's") || trimmed.contains("taylors version")
                    || trimmed.contains("re-record") || trimmed.contains("rerecord") || trimmed.contains("重制") {
                    tags.insert("rerecorded")
                    matchedSpecificCategory = true
                }
                if trimmed.contains("合唱版") {
                    tags.insert("chorus")
                    matchedSpecificCategory = true
                }
                if trimmed.contains("独唱版") {
                    tags.insert("solo")
                    matchedSpecificCategory = true
                }
                for cnEdition in ["钢琴版", "吉他版", "木吉他版", "摇滚版", "交响版", "管弦版", "纯享版"] where trimmed.contains(cnEdition) {
                    tags.insert("ver:\(cnEdition)")
                    matchedSpecificCategory = true
                }

                if !matchedSpecificCategory {
                    if tokenSet.contains("ver") || tokenSet.contains("version") {
                        if !tokenSet.isDisjoint(with: packagingWords) {
                            continue
                        }
                        let handledOrGeneric: Set<String> = [
                            "ver", "version", "album", "original", "single", "full", "studio", "standard", "main",
                            "live", "acoustic", "unplugged", "remix", "remixed", "vip", "mashup", "bootleg",
                            "demo", "nightcore", "slowed", "short", "radio", "edit", "tv", "size",
                            "instrumental", "inst", "karaoke", "cover", "taylor", "taylors", "s", "rerecorded",
                            "jp", "jpn", "japanese", "zh", "chn", "chinese", "mandarin", "cantonese",
                            "en", "eng", "english", "kr", "kor", "korean",
                        ]
                        let remaining = tokens.filter { !handledOrGeneric.contains($0) }
                        if !remaining.isEmpty {
                            tags.insert("ver:\(remaining.joined(separator: "_"))")
                        }
                    } else if tokenSet.contains("mix"), !trimmed.contains("club mix") {
                        if !tokenSet.isDisjoint(with: packagingWords) {
                            continue
                        }
                        let genericMixWords: Set<String> = [
                            "mix", "original", "album", "single", "full", "studio", "standard", "main",
                            "stereo", "mono", "live", "acoustic", "unplugged", "remix", "remixed",
                            "instrumental", "inst", "karaoke", "radio", "edit",
                        ]
                        let remaining = tokens.filter { !genericMixWords.contains($0) }
                        if !remaining.isEmpty {
                            tags.insert("mix:\(remaining.joined(separator: "_"))")
                        }
                    }
                }
            }
            if let liveSpecific = segmentLiveSpecific, !liveSpecific.isEmpty {
                tags.insert("live:\(liveSpecific.joined(separator: "_"))")
            }
        }
        if hasStandaloneExtendedClause {
            tags.insert("extended")
        }
        return tags
    }

    /// Splits alphanumeric tokens while breaking ASCII <-> CJK script transitions
    /// so hybrid labels like `"Live版"`, `"Remix版"`, `"Acoustic版"`, `"Demo版"`
    /// expose `"live"`, `"remix"`, `"acoustic"`, `"demo"` as discrete tokens.
    private static func qualifierTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var currentIsASCII: Bool?
        for ch in text {
            guard ch.isLetter || ch.isNumber else {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                    currentIsASCII = nil
                }
                continue
            }
            let isASCII = ch.unicodeScalars.allSatisfy(\.isASCII)
            if let prev = currentIsASCII, prev != isASCII, !current.isEmpty {
                tokens.append(current)
                current = ""
            }
            current.append(ch)
            currentIsASCII = isASCII
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func fullTitleKey(_ title: String) -> String {
        let folded = TextNormalizer.toSimplified(title).folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        let scalars = folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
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

/// A playlist in the local Music app (`喜爱歌曲`, custom user playlists, and
/// subscribed Apple Music playlists).
public struct MusicPlaylist: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var trackCount: Int
    /// True for ordinary user playlists (`smart == false && genius == false`)
    /// that accept adding songs via Apple events.
    public var isEditable: Bool
    /// True for Apple Music's built-in Favorite Songs smart playlist (`喜爱歌曲`).
    public var isFavorites: Bool

    public init(
        id: String,
        name: String,
        trackCount: Int,
        isEditable: Bool,
        isFavorites: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.trackCount = max(0, trackCount)
        self.isEditable = isEditable
        // Apple Music's built-in Favorite Songs is always a non-editable smart
        // playlist; an ordinary editable user playlist with the same name is not.
        self.isFavorites = isFavorites ?? (!isEditable && Self.isFavoriteSongsName(name))
    }

    /// Known localized names for Apple Music's built-in Favorite Songs smart playlist.
    public static let favoriteSongsKnownNames: [String] = [
        "喜爱歌曲", "喜愛的歌曲", "喜愛歌曲", "喜欢的歌曲", "喜歡的歌曲",
        "Favorite Songs", "Favourite Songs",
        "お気に入りの曲", "즐겨찾는 노래",
        "Lieblingstitel", "Morceaux favoris", "Canciones favoritas",
        "Brani preferiti", "Músicas favoritas", "Favoriete nummers",
        "Избранные песни", "Favori Parçalar", "Ulubione utwory",
        "เพลงโปรด", "Bài hát yêu thích", "Lagu Favorit", "Lagu Kegemaran",
        "الأغاني المفضلة", "Favoritlåtar", "Favoritsange", "Favorittsanger",
        "Suosikkikappaleet", "पसंदीदा गाने",
    ]

    public static func isFavoriteSongsName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return favoriteSongsKnownNames.contains { $0.lowercased() == trimmed }
    }
}

/// Parses Music playlist lines (`persistentID␟name␟count␟editable[␟favorites]`) and
/// pins `喜爱歌曲` / `Favorite Songs` at the top for instant one-click access.
public enum MusicPlaylistsOutput {
    public static let separator: Character = SpotifyScriptOutput.separator

    public static func parse(_ text: String) -> [MusicPlaylist] {
        var seen = Set<String>()
        var parsed: [MusicPlaylist] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 2 else { continue }
            let rawID = fields[0].trimmingCharacters(in: .whitespaces)
            let name = fields[1].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            let id = rawID.isEmpty ? "name:\(name)" : rawID
            guard seen.insert(id).inserted else { continue }
            let count = fields.count > 2 ? (Int(fields[2].trimmingCharacters(in: .whitespaces)) ?? 0) : 0
            let editable = fields.count > 3 ? (SpotifyScriptOutput.bool(fields[3]) ?? false) : false
            let explicitFav = fields.count > 4 ? SpotifyScriptOutput.bool(fields[4]) : nil
            parsed.append(MusicPlaylist(
                id: id,
                name: name,
                trackCount: count,
                isEditable: editable,
                isFavorites: explicitFav
            ))
        }
        return parsed.enumerated().sorted { left, right in
            if left.element.isFavorites != right.element.isFavorites {
                return left.element.isFavorites
            }
            return left.offset < right.offset
        }.map(\.element)
    }
}

/// Outcome of adding the playing track to an editable user playlist in Music.
public enum MusicPlaylistAddResult: Equatable, Sendable {
    case added
    case alreadyInPlaylist
    case requiresLibrary
    case interrupted

    public static var libraryRequiredMessage: String {
        tr(
            "在线歌曲请先点一下红心 ♥（或在「音乐」点 + 加入资料库），再加进普通歌单",
            "Click ♥ first (or + to add it to your Library in Music) before adding an online song to a custom playlist."
        )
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
