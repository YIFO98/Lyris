import Foundation

/// The same recording under the name another catalogue gives it, e.g.
/// "ヴァンパイア" as "Vampire".
public struct TrackAlias: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String

    public init(title: String, artist: String, album: String) {
        self.title = title
        self.artist = artist
        self.album = album
    }
}

public protocol TrackAliasResolver: Sendable {
    /// Another name for `track`, or nil when there is none worth trying.
    func alias(for track: Track) async throws -> TrackAlias?
    /// Alternative names (title and/or artist) worth trying, best first.
    func aliases(for track: Track) async throws -> [TrackAlias]
    /// Whether alias lookups are currently enabled by user preferences.
    func isEnabled() async -> Bool
}

extension TrackAliasResolver {
    public func aliases(for track: Track) async throws -> [TrackAlias] {
        if let single = try await alias(for: track) { return [single] }
        return []
    }

    public func isEnabled() async -> Bool { true }
}

/// Spaces requests out so a public API's limit is never reached: at most
/// `limit` in any `window` seconds; the next one waits for room.
public final class RequestPacer: @unchecked Sendable {
    /// The iTunes Search API allows "approximately 20 calls per minute";
    /// Lyris stays comfortably under it.
    public static let iTunes = RequestPacer(limit: 15, window: 60)
    /// Supplemental Kugou lyric lookups, conservatively paced per minute.
    public static let kugou = RequestPacer(limit: 24, window: 60)

    private let limit: Int
    private let window: TimeInterval
    private let now: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var stamps: [TimeInterval] = []

    public init(
        limit: Int,
        window: TimeInterval,
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.limit = max(1, limit)
        self.window = window
        self.now = now
    }

    /// Takes a place for one request if there is room and answers 0;
    /// otherwise answers how many seconds until there may be.
    public func reserve() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        let time = now()
        stamps.removeAll { time - $0 >= window }
        if stamps.count < limit {
            stamps.append(time)
            return 0
        }
        return max(0.05, window - (time - stamps[0]))
    }

    /// Returns when one more request may be sent. Throws if cancelled
    /// while waiting.
    public func acquire() async throws {
        while true {
            try Task.checkCancellation()
            let wait = reserve()
            if wait <= 0 { return }
            try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
    }
}

/// Finds the name a Japanese, Korean or Chinese song goes by in the US
/// catalogue, through Apple's public iTunes Search API (no key, no
/// account): the song is found in its home storefront by title, artist and
/// length, then the same track id is looked up in the US storefront, whose
/// names are the romanized or English ones LRCLIB often files lyrics under.
public struct ITunesAliasResolver: TrackAliasResolver {
    public static let baseURL = URL(string: "https://itunes.apple.com")!
    /// How far the storefront's length may be from the player's.
    public static let durationTolerance: TimeInterval = 2

    private enum RequestPurpose: Sendable {
        case alias
        case artwork
    }

    private let client: HTTPClient
    private let pacer: RequestPacer
    private let userAgent: String
    private let baseURL: URL
    private let isAliasAllowed: (@Sendable () async -> Bool)?
    private let isArtworkAllowed: (@Sendable () async -> Bool)?
    private let cache = ResponseCache()

    public init(
        client: HTTPClient = URLSessionHTTPClient(),
        pacer: RequestPacer = .iTunes,
        userAgent: String,
        baseURL: URL = ITunesAliasResolver.baseURL,
        isAliasAllowed: (@Sendable () async -> Bool)? = nil,
        isArtworkAllowed: (@Sendable () async -> Bool)? = nil
    ) {
        self.client = client
        self.pacer = pacer
        self.userAgent = userAgent
        self.baseURL = baseURL
        self.isAliasAllowed = isAliasAllowed
        self.isArtworkAllowed = isArtworkAllowed
    }

    private func allowedPredicate(for purpose: RequestPurpose) -> (@Sendable () async -> Bool) {
        switch purpose {
        case .alias:
            let check = isAliasAllowed
            return {
                guard !Task.isCancelled else { return false }
                if let check { return await check() }
                return true
            }
        case .artwork:
            let check = isArtworkAllowed
            return {
                guard !Task.isCancelled else { return false }
                if let check { return await check() }
                return true
            }
        }
    }

    private func checkAllowed(_ purpose: RequestPurpose) async throws {
        try Task.checkCancellation()
        guard await allowedPredicate(for: purpose)() else {
            throw CancellationError()
        }
    }

    public func isEnabled() async -> Bool {
        if let isAliasAllowed { return await isAliasAllowed() }
        return true
    }

    public func alias(for track: Track) async throws -> TrackAlias? {
        try await resolveAliases(for: track, allowExtendedReverseLookup: false).first
    }

    public func aliases(for track: Track) async throws -> [TrackAlias] {
        try await resolveAliases(for: track, allowExtendedReverseLookup: true)
    }

    private func resolveAliases(
        for track: Track,
        allowExtendedReverseLookup: Bool
    ) async throws -> [TrackAlias] {
        try await checkAllowed(.alias)
        let trimmedTitle = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard track.duration > 0, !trimmedTitle.isEmpty else { return [] }

        var results: [TrackAlias] = []
        @discardableResult
        func appendAlias(_ song: Song, sourceSong: Song? = nil, prepend: Bool = false) -> Bool {
            guard Self.isCompatibleAlias(song, for: track, sourceSong: sourceSong),
                  Self.isUsefulAlias(song, for: track) else { return false }
            let candidate = TrackAlias(title: song.title, artist: song.artist, album: song.album)
            let exists = results.contains {
                TextNormalizer.comparisonKey($0.title) == TextNormalizer.comparisonKey(candidate.title)
                    && TextNormalizer.comparisonKey(TextNormalizer.primaryArtist($0.artist))
                        == TextNormalizer.comparisonKey(TextNormalizer.primaryArtist(candidate.artist))
            }
            guard !exists else { return true }
            if prepend {
                results.insert(candidate, at: 0)
            } else {
                results.append(candidate)
            }
            return true
        }

        let artistScripts = Self.scripts(in: track.artist)
        let albumScripts = Self.scripts(in: track.album)
        let wantedArtists = Self.artistKeys(track.artist)
        let candidateStorefronts = Self.homeStorefronts(for: track)

        if !candidateStorefronts.isEmpty {
            for storefront in candidateStorefronts {
                try await checkAllowed(.alias)
                let songs = try await search(track, in: storefront, purpose: .alias)
                if let homeSong = Self.match(track, among: songs) {
                    let usSong = try await lookUp(homeSong.id, in: "us", purpose: .alias)
                    if allowExtendedReverseLookup, artistScripts.isEmpty {
                        appendAlias(homeSong)
                        if let usSong { appendAlias(usSong, sourceSong: homeSong) }
                        if results.isEmpty {
                            for altStore in candidateStorefronts where altStore != storefront && altStore != "cn" {
                                try await checkAllowed(.alias)
                                if let altSong = try await lookUp(homeSong.id, in: altStore, purpose: .alias) {
                                    if appendAlias(altSong, sourceSong: homeSong), !results.isEmpty { break }
                                }
                            }
                        }
                    } else {
                        if let usSong { appendAlias(usSong, sourceSong: homeSong) }
                        if allowExtendedReverseLookup {
                            appendAlias(homeSong)
                        }
                    }
                    if !results.isEmpty {
                        return Array(results.prefix(3))
                    }
                }

                // US Apple Music often pairs a CJK title with an English/romanized artist
                // ("Leave (離開)" / "Claire Kuo", "麻瓜" / "Angela Chang", "飄洋過海來看你" / "Fish Leong & Eve Ai").
                // Regional search returns the native artist ("郭靜", "張韶涵", "梁靜茹 & 艾怡良");
                // confirm via US lookup on the same trackId that its US artist matches `track.artist`.
                if allowExtendedReverseLookup, artistScripts.isEmpty, !wantedArtists.isEmpty {
                    let titleCandidates = Self.titleAndDurationMatches(track, among: songs)
                    for candidate in titleCandidates.prefix(2) {
                        try await checkAllowed(.alias)
                        if let usSong = try await lookUp(candidate.id, in: "us", purpose: .alias),
                           Self.artistsMatch(track.artist, usSong.artist),
                           Self.isCompatibleAlias(usSong, for: track, sourceSong: candidate) {
                            appendAlias(candidate)
                            appendAlias(usSong, sourceSong: candidate)
                            if !results.isEmpty {
                                return Array(results.prefix(3))
                            }
                        }
                    }
                }
            }

            if allowExtendedReverseLookup, artistScripts.isEmpty, !wantedArtists.isEmpty {
                try await checkAllowed(.alias)
                let usSongs = try await search(track, in: "us", purpose: .alias)
                if let usMatch = Self.match(track, among: usSongs) {
                    for storefront in candidateStorefronts.filter({ $0 != "cn" }).prefix(2) {
                        try await checkAllowed(.alias)
                        if let homeSong = try await lookUp(usMatch.id, in: storefront, purpose: .alias) {
                            if appendAlias(homeSong, sourceSong: usMatch), !Self.scripts(in: homeSong.artist).isEmpty { break }
                        }
                    }
                    appendAlias(usMatch)
                    if !results.isEmpty { return Array(results.prefix(3)) }
                }
            }
            return []
        }

        // Reverse lookup 1: Latin/romanized title with CJK-script artist or album
        // (e.g. "Rhythm of the Rain" / "周杰倫", "Kanata Haluka" / "RADWIMPS" / "铃芽之旅").
        if !artistScripts.isEmpty || !albumScripts.isEmpty {
            let reverseStores = Self.reverseStorefronts(artistScripts: artistScripts, albumScripts: albumScripts)
            let wantedTitles = Self.titleKeys(track.title)
            let wantedQualifiers = MusicLibraryMatcher.recordingQualifiers(forTitle: track.title)

            if artistScripts.isEmpty, !wantedArtists.isEmpty {
                try await checkAllowed(.alias)
                let usSongs = try await search(track, in: "us", purpose: .alias)
                if let usMatch = Self.match(track, among: usSongs) {
                    for storefront in reverseStores {
                        try await checkAllowed(.alias)
                        if let homeSong = try await lookUp(usMatch.id, in: storefront, purpose: .alias) {
                            if appendAlias(homeSong, sourceSong: usMatch),
                               !Self.scripts(in: homeSong.title).isEmpty || !Self.scripts(in: homeSong.artist).isEmpty {
                                break
                            }
                        }
                    }
                    if !results.isEmpty { return Array(results.prefix(3)) }
                }
            }

            for storefront in reverseStores {
                try await checkAllowed(.alias)
                let songs = try await search(track, in: storefront, purpose: .alias)
                if let matched = Self.match(track, among: songs) {
                    appendAlias(matched)
                    var primaryRegionalMissing = false
                    let primaryRegional = reverseStores.first ?? "tw"
                    if results.isEmpty, storefront != primaryRegional {
                        if let regionalSong = try await lookUp(matched.id, in: primaryRegional, purpose: .alias) {
                            appendAlias(regionalSong, sourceSong: matched)
                        } else {
                            primaryRegionalMissing = true
                        }
                    }
                    let usSong = try await lookUp(matched.id, in: "us", purpose: .alias)
                    if let usSong {
                        appendAlias(usSong, sourceSong: matched)
                    }
                    let lacksNewTitle = !results.contains {
                        TextNormalizer.comparisonKey($0.title) != TextNormalizer.comparisonKey(track.title)
                    }
                    if allowExtendedReverseLookup, primaryRegionalMissing, lacksNewTitle,
                       let albumMatched = try await resolveRegionalAlbumTrack(
                           usSong: usSong ?? matched,
                           track: track,
                           in: primaryRegional
                       ),
                       artistScripts.isEmpty || Self.artistsMatch(track.artist, albumMatched.artist) {
                        appendAlias(albumMatched, sourceSong: usSong ?? matched, prepend: true)
                    }
                    if !results.isEmpty { return Array(results.prefix(3)) }
                }

                // Confirm via US lookup on the same trackId that its English catalogue
                // title actually matches `track.title`; never guess by artist + duration alone.
                let artistMatches = Self.artistAndDurationMatches(track, among: songs)
                for candidate in artistMatches.prefix(2) where !Self.scripts(in: candidate.title).isEmpty {
                    try await checkAllowed(.alias)
                    if let usSong = try await lookUp(candidate.id, in: "us", purpose: .alias) {
                        let usTitles = Self.titleKeys(usSong.title)
                        if !wantedTitles.isDisjoint(with: usTitles),
                           MusicLibraryMatcher.recordingQualifiers(forTitle: usSong.title) == wantedQualifiers,
                           Self.isCompatibleAlias(usSong, for: track, sourceSong: candidate) {
                            appendAlias(candidate)
                            appendAlias(usSong, sourceSong: candidate)
                            if !results.isEmpty {
                                return Array(results.prefix(3))
                            }
                        }
                    }
                }
            }

            // Older Mandopop/Cantopop/J-Pop/K-Pop releases sometimes carry separate US and regional
            // collectionIds under the same artistId (e.g. "Gift" / "刘力扬" -> US "Gift" / "Jeno Liu"
            // vs TW "禮物" / "劉力揚", or "Fairy Tale" & "Feeling" / "林宥嘉" -> TW "說謊" & "感同身受").
            if allowExtendedReverseLookup {
                try await checkAllowed(.alias)
                let usSongs = try await search(track, in: "us", purpose: .alias)
                let usCandidates: [Song]
                if let exactUS = Self.match(track, among: usSongs) {
                    usCandidates = [exactUS]
                } else if !artistScripts.isEmpty {
                    usCandidates = Array(Self.titleAndDurationMatches(track, among: usSongs).prefix(2))
                } else {
                    usCandidates = []
                }

                for usCandidate in usCandidates {
                    var missingStores: [String] = []
                    for storefront in reverseStores {
                        try await checkAllowed(.alias)
                        if let regionalSong = try await lookUp(usCandidate.id, in: storefront, purpose: .alias) {
                            if artistScripts.isEmpty || Self.artistsMatch(track.artist, regionalSong.artist) {
                                let accepted = appendAlias(regionalSong, sourceSong: usCandidate)
                                if accepted {
                                    appendAlias(usCandidate)
                                    if !Self.scripts(in: regionalSong.title).isEmpty {
                                        return Array(results.prefix(3))
                                    }
                                }
                            }
                        } else {
                            missingStores.append(storefront)
                        }
                    }
                    let lacksNewTitle = !results.contains {
                        TextNormalizer.comparisonKey($0.title) != TextNormalizer.comparisonKey(track.title)
                    }
                    if !lacksNewTitle {
                        return Array(results.prefix(3))
                    }
                    if let primaryMissing = missingStores.first,
                       let albumMatched = try await resolveRegionalAlbumTrack(
                           usSong: usCandidate,
                           track: track,
                           in: primaryMissing
                       ),
                       artistScripts.isEmpty || Self.artistsMatch(track.artist, albumMatched.artist) {
                        appendAlias(albumMatched, sourceSong: usCandidate, prepend: true)
                        appendAlias(usCandidate)
                    }
                    if !results.isEmpty {
                        return Array(results.prefix(3))
                    }
                }
            }
            return []
        }

        // Reverse lookup 2: Pure-Latin US Apple Music / Spotify catalogue metadata
        guard allowExtendedReverseLookup else { return [] }
        try await checkAllowed(.alias)
        let usSongs = try await search(track, in: "us", purpose: .alias)
        guard let usMatch = Self.match(track, among: usSongs) else { return [] }

        let targetStores = Self.regionalStorefronts(forGenre: usMatch.genre)
        var missingInStores: [String] = []
        var sawConflictingDirectID = false
        for storefront in targetStores {
            try await checkAllowed(.alias)
            if let regionalSong = try await lookUp(usMatch.id, in: storefront, purpose: .alias) {
                if appendAlias(regionalSong, sourceSong: usMatch) {
                    if !Self.scripts(in: regionalSong.title).isEmpty {
                        return Array(results.prefix(3))
                    }
                } else if !Self.isCompatibleAlias(regionalSong, for: track, sourceSong: usMatch) {
                    sawConflictingDirectID = true
                }
            } else {
                missingInStores.append(storefront)
            }
        }

        let lacksNewTitle = !results.contains(where: {
            TextNormalizer.comparisonKey($0.title) != TextNormalizer.comparisonKey(track.title)
        })
        if lacksNewTitle, !sawConflictingDirectID, let primaryMissing = missingInStores.first {
            if let albumMatched = try await resolveRegionalAlbumTrack(
                usSong: usMatch,
                track: track,
                in: primaryMissing
            ) {
                appendAlias(albumMatched, sourceSong: usMatch, prepend: true)
            }
        }

        appendAlias(usMatch)
        return Array(results.prefix(3))
    }

    /// Rejects direct-ID or regional alias responses whose duration, artistId, or
    /// recording qualifiers contradict `track` (e.g. a reused ID pointing to a
    /// different artist or a Live track 40 seconds longer than the studio track).
    static func isCompatibleAlias(_ song: Song, for track: Track, sourceSong: Song? = nil) -> Bool {
        guard !LyricsMatcher.hasConflictingAliasGuests(track, title: song.title, artist: song.artist) else {
            return false
        }
        if let sourceArtistID = sourceSong?.artistId,
           let foundArtistID = song.artistId,
           sourceArtistID != foundArtistID {
            return false
        }
        if track.duration > 0, let duration = song.duration, duration > 0 {
            guard abs(duration - track.duration) <= max(Self.durationTolerance, 4) else {
                return false
            }
        }
        let wantedLang = TextNormalizer.languageEdition(track.title)
        let foundLang = TextNormalizer.languageEdition(song.title)
        if let wantedLang, let foundLang, wantedLang != foundLang {
            return false
        }
        let wantedNonLang = Set(MusicLibraryMatcher.recordingQualifiers(forTitle: track.title).filter { !$0.hasPrefix("lang:") })
        let foundNonLang = Set(MusicLibraryMatcher.recordingQualifiers(forTitle: song.title).filter { !$0.hasPrefix("lang:") })
        return wantedNonLang == foundNonLang
    }

    private static func artistAndDurationMatches(_ track: Track, among songs: [Song]) -> [Song] {
        let artists = artistKeys(track.artist)
        guard !artists.isEmpty else { return [] }
        let wantedQualifiers = MusicLibraryMatcher.recordingQualifiers(forTitle: track.title)
        return songs
            .filter { song in
                guard let duration = song.duration,
                      abs(duration - track.duration) <= durationTolerance else { return false }
                guard MusicLibraryMatcher.recordingQualifiers(forTitle: song.title) == wantedQualifiers else {
                    return false
                }
                return !artists.isDisjoint(with: artistKeys(song.artist))
            }
            .sorted { abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration) }
    }

    private static func titleAndDurationMatches(_ track: Track, among songs: [Song]) -> [Song] {
        let titles = titleKeys(track.title)
        guard !titles.isEmpty else { return [] }
        let wantedQualifiers = MusicLibraryMatcher.recordingQualifiers(forTitle: track.title)
        return songs
            .filter { song in
                guard let duration = song.duration,
                      abs(duration - track.duration) <= durationTolerance else { return false }
                guard MusicLibraryMatcher.recordingQualifiers(forTitle: song.title) == wantedQualifiers else {
                    return false
                }
                return !titles.isDisjoint(with: titleKeys(song.title))
            }
            .sorted { abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration) }
    }

    /// True when `song` adds either a new title or a new primary artist spelling
    /// (for example "了解" by "孙燕姿" -> "了解" by "Yanzi Sun").
    static func isUsefulAlias(_ song: Song, for track: Track) -> Bool {
        guard !song.title.isEmpty else { return false }
        if TextNormalizer.comparisonKey(song.title) != TextNormalizer.comparisonKey(track.title) {
            return true
        }
        let foundArtist = TextNormalizer.comparisonKey(TextNormalizer.primaryArtist(song.artist))
        let wantedArtist = TextNormalizer.comparisonKey(TextNormalizer.primaryArtist(track.artist))
        return !foundArtist.isEmpty && !wantedArtist.isEmpty && foundArtist != wantedArtist
    }

    // MARK: Cover

    /// The song's cover in Apple's catalogue, for a song the Music app
    /// plays without handing over a cover (songs from its online pages
    /// often come that way). Looks in the song's home storefronts and
    /// then in the US catalogue, verifying by `trackId` when title or
    /// artist is localized across regions; nil when none has it.
    public func artworkURL(for track: Track, side: Int = 600) async throws -> URL? {
        try await checkAllowed(.artwork)
        let storefronts = Self.artworkStorefronts(for: track)
        guard !storefronts.isEmpty else { return nil }
        let titleScripts = Self.scripts(in: track.title)
        let artistScripts = Self.scripts(in: track.artist)
        let wantedTitles = Self.titleKeys(track.title)
        let wantedArtists = Self.artistKeys(track.artist)
        let wantedQualifiers = MusicLibraryMatcher.recordingQualifiers(forTitle: track.title)

        for storefront in storefronts {
            try await checkAllowed(.artwork)
            let songs = try await search(track, in: storefront, purpose: .artwork)
            if let cover = Self.cover(for: track, among: songs) {
                return Self.artworkURL(cover, side: side)
            }
            guard track.duration > 0 else { continue }

            // Cross-storefront trackId verification when title or artist is
            // localized differently between regional and US catalogues:
            // 1. Latin title + CJK artist/catalogue title
            if storefront != "us", titleScripts.isEmpty {
                let candidates = Self.artistAndDurationMatches(track, among: songs)
                    .filter { !Self.scripts(in: $0.title).isEmpty }
                for candidate in candidates.prefix(2) {
                    try await checkAllowed(.artwork)
                    if let usSong = try await lookUp(candidate.id, in: "us", purpose: .artwork),
                       !wantedTitles.isDisjoint(with: Self.titleKeys(usSong.title)),
                       MusicLibraryMatcher.recordingQualifiers(forTitle: usSong.title) == wantedQualifiers,
                       let cover = candidate.artwork ?? usSong.artwork {
                        return Self.artworkURL(cover, side: side)
                    }
                }
            }

            // 2. CJK title + Latin artist
            if storefront != "us", artistScripts.isEmpty, !wantedArtists.isEmpty {
                let candidates = Self.titleAndDurationMatches(track, among: songs)
                    .filter { !Self.scripts(in: $0.artist).isEmpty }
                for candidate in candidates.prefix(2) {
                    try await checkAllowed(.artwork)
                    if let usSong = try await lookUp(candidate.id, in: "us", purpose: .artwork),
                       !wantedArtists.isDisjoint(with: Self.artistKeys(usSong.artist)),
                       let cover = candidate.artwork ?? usSong.artwork {
                        return Self.artworkURL(cover, side: side)
                    }
                }
            }

            // 3. US result with Latin artist when track's artist is in CJK
            if storefront == "us", !artistScripts.isEmpty, !wantedArtists.isEmpty {
                let verifyStores = Self.verificationStorefronts(forArtistScripts: artistScripts)
                let candidates = Self.titleAndDurationMatches(track, among: songs)
                    .filter { Self.scripts(in: $0.artist).isEmpty }
                for candidate in candidates.prefix(2) {
                    for verifyStore in verifyStores {
                        try await checkAllowed(.artwork)
                        if let homeSong = try await lookUp(candidate.id, in: verifyStore, purpose: .artwork),
                           !wantedArtists.isDisjoint(with: Self.artistKeys(homeSong.artist)),
                           let cover = homeSong.artwork ?? candidate.artwork {
                            return Self.artworkURL(cover, side: side)
                        }
                    }
                }
            }
        }
        return nil
    }

    /// The same recording's cover; failing that the cover of the same
    /// album by the same artist, which is the same picture.
    static func cover(for track: Track, among songs: [Song]) -> URL? {
        if track.duration > 0, let cover = match(track, among: songs)?.artwork { return cover }
        let album = TextNormalizer.comparisonKey(track.album)
        guard !album.isEmpty else { return nil }
        let artists = artistKeys(track.artist)
        return songs.first { song in
            song.artwork != nil
                && TextNormalizer.comparisonKey(song.album) == album
                && !artists.isDisjoint(with: artistKeys(song.artist))
        }?.artwork
    }

    /// The API's 100-point cover address at another size: the size is the
    /// start of the file name ("100x100bb.jpg").
    static func artworkURL(_ url: URL, side: Int) -> URL {
        let name = url.lastPathComponent
        let size = name.prefix { ("0"..."9").contains($0) || $0 == "x" }
        guard size.contains("x"), size.count >= 3 else { return url }
        return url.deletingLastPathComponent()
            .appendingPathComponent("\(side)x\(side)" + name.dropFirst(size.count))
    }

    // MARK: Storefronts

    enum Script: Hashable {
        case kana, hangul, han, thai
    }

    static func scripts(in text: String) -> Set<Script> {
        var found = Set<Script>()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3041...0x3096, 0x30A1...0x30FA, 0x31F0...0x31FF, 0xFF66...0xFF9D:
                found.insert(.kana)
            case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF:
                found.insert(.hangul)
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F:
                found.insert(.han)
            case 0x0E01...0x0E5B:
                found.insert(.thai)
            default:
                break
            }
        }
        return found
    }

    /// Where to look for the song, by what its title is written in. A
    /// title in Latin letters needs no other name, so the answer is empty.
    /// Kanji alone can be Chinese or Japanese: the artist's name decides,
    /// and failing that both are tried.
    public static func storefronts(for track: Track) -> [String] {
        let title = scripts(in: track.title)
        guard !title.isEmpty else { return [] }
        if title.contains(.thai) { return ["th"] }
        if title.contains(.kana) { return ["jp"] }
        if title.contains(.hangul) { return ["kr"] }
        let artist = scripts(in: track.artist)
        if artist.contains(.thai) { return ["th"] }
        if artist.contains(.kana) { return ["jp"] }
        if artist.contains(.hangul) { return ["kr"] }
        return ["cn", "jp"]
    }

    /// Ordered non-US storefronts for a CJK-titled track. Mandopop and
    /// Cantopop releases are overwhelmingly indexed in Taiwan (`tw`) and
    /// Hong Kong (`hk`) rather than `cn` (which returns empty on most
    /// streaming catalogue queries); ambiguous shared-Kanji titles with
    /// Latin artists (e.g. "紅蓮華" / "LiSA") keep `["cn", "jp", "tw", "hk"]`.
    static func homeStorefronts(for track: Track) -> [String] {
        let base = storefronts(for: track)
        guard base == ["cn", "jp"] else { return base }
        let artist = scripts(in: track.artist)
        let album = scripts(in: track.album)
        if album.contains(.kana) { return ["jp", "tw", "hk", "cn"] }
        if album.contains(.hangul) { return ["kr", "tw", "hk", "cn"] }
        let hasChineseContext = artist.contains(.han)
            || album.contains(.han)
            || TextNormalizer.toTraditional(track.title) != track.title
        if hasChineseContext {
            return ["tw", "hk", "jp", "cn"]
        }
        return ["cn", "jp", "tw", "hk"]
    }

    /// Ordered storefronts to search for album artwork, covering CJK titles,
    /// Latin titles by CJK-script artists/albums, and pure-Latin tracks.
    static func artworkStorefronts(for track: Track) -> [String] {
        let trimmedTitle = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return [] }
        if !scripts(in: trimmedTitle).isEmpty {
            var list = homeStorefronts(for: track)
            if !list.contains("us") { list.append("us") }
            return list
        }
        let artist = scripts(in: track.artist)
        if artist.contains(.kana) { return ["jp", "us"] }
        if artist.contains(.hangul) { return ["kr", "us"] }
        if artist.contains(.han) { return ["tw", "hk", "jp", "us"] }

        let album = scripts(in: track.album)
        if album.contains(.kana) { return ["us", "jp"] }
        if album.contains(.hangul) { return ["us", "kr"] }
        if album.contains(.han) { return ["us", "tw", "hk"] }
        return ["us"]
    }

    private static func verificationStorefronts(forArtistScripts scripts: Set<Script>) -> [String] {
        if scripts.contains(.thai) { return ["th"] }
        if scripts.contains(.kana) { return ["jp"] }
        if scripts.contains(.hangul) { return ["kr"] }
        if scripts.contains(.han) { return ["tw", "hk"] }
        return []
    }

    private static func reverseStorefronts(
        artistScripts: Set<Script>,
        albumScripts: Set<Script>
    ) -> [String] {
        let combined = artistScripts.isEmpty ? albumScripts : artistScripts
        if combined.contains(.thai) { return ["th"] }
        if combined.contains(.kana) { return ["jp", "tw"] }
        if combined.contains(.hangul) { return ["kr", "jp"] }
        return ["tw", "hk", "jp"]
    }

    private static func regionalStorefronts(forGenre genre: String?) -> [String] {
        let lowered = (genre ?? "").lowercased()
        if lowered.contains("cantopop") || lowered.contains("hk-pop") {
            return ["hk", "tw", "jp"]
        }
        if lowered.contains("mandopop") || lowered.contains("c-pop") || lowered.contains("chinese") || lowered.contains("tai-pop") {
            return ["tw", "hk", "jp"]
        }
        if lowered.contains("j-pop") || lowered.contains("anime") || lowered.contains("kayokyoku") || lowered.contains("enka") {
            return ["jp", "tw"]
        }
        if lowered.contains("k-pop") || lowered.contains("korean") {
            return ["kr", "jp", "tw"]
        }
        if lowered.contains("thai") {
            return ["th", "tw"]
        }
        if lowered.contains("indo") {
            return ["id", "tw"]
        }
        if lowered.contains("viet") {
            return ["vn", "tw"]
        }
        return ["tw", "jp", "kr"]
    }

    private static func isAsianGenre(_ genre: String?) -> Bool {
        let lowered = (genre ?? "").lowercased()
        let markers = [
            "mandopop", "cantopop", "hk-pop", "c-pop", "chinese", "tai-pop",
            "j-pop", "anime", "kayokyoku", "enka", "k-pop", "korean", "asia",
        ]
        return markers.contains(where: { lowered.contains($0) })
    }

    // MARK: Requests

    struct Song: Equatable, Sendable {
        var id: Int
        var title: String
        var artist: String
        var album: String
        var duration: TimeInterval?
        /// The cover as the API hands it out, 100 points a side.
        var artwork: URL?
        var artistId: Int?
        var collectionId: Int?
        var discNumber: Int?
        var trackNumber: Int?
        var trackCount: Int?
        var releaseYear: Int?
        var genre: String?

        init(
            id: Int,
            title: String,
            artist: String,
            album: String,
            duration: TimeInterval?,
            artwork: URL? = nil,
            artistId: Int? = nil,
            collectionId: Int? = nil,
            discNumber: Int? = nil,
            trackNumber: Int? = nil,
            trackCount: Int? = nil,
            releaseYear: Int? = nil,
            genre: String? = nil
        ) {
            self.id = id
            self.title = title
            self.artist = artist
            self.album = album
            self.duration = duration
            self.artwork = artwork
            self.artistId = artistId
            self.collectionId = collectionId
            self.discNumber = discNumber
            self.trackNumber = trackNumber
            self.trackCount = trackCount
            self.releaseYear = releaseYear
            self.genre = genre
        }
    }

    private struct AlbumCollection: Sendable {
        var id: Int
        var trackCount: Int
        var releaseYear: Int?
    }

    private func search(_ track: Track, in storefront: String, purpose: RequestPurpose) async throws -> [Song] {
        let term = [TextNormalizer.primaryTitle(track.title), TextNormalizer.primaryArtist(track.artist)]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return try await songs(path: "search", query: [
            ("term", term),
            ("country", storefront),
            ("media", "music"),
            ("entity", "song"),
            ("limit", "25"),
        ], purpose: purpose)
    }

    private func lookUp(_ id: Int, in storefront: String, purpose: RequestPurpose) async throws -> Song? {
        try await songs(path: "lookup", query: [("id", String(id)), ("country", storefront)], purpose: purpose)
            .first { $0.id == id }
    }

    private func albumSongs(collectionID: Int, in storefront: String, purpose: RequestPurpose) async throws -> [Song] {
        try await songs(path: "lookup", query: [
            ("id", String(collectionID)),
            ("entity", "song"),
            ("country", storefront),
        ], purpose: purpose)
    }

    private func artistCollections(artistID: Int, in storefront: String, purpose: RequestPurpose) async throws -> [AlbumCollection] {
        try await checkAllowed(purpose)
        try await pacer.acquire()
        try await checkAllowed(purpose)
        var components = URLComponents(url: baseURL.appendingPathComponent("lookup"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "id", value: String(artistID)),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "country", value: storefront),
        ]
        let response = try await client.send(HTTPRequest(
            url: components.url!,
            headers: ["User-Agent": userAgent, "Accept": "application/json"],
            timeout: 10
        ))
        guard (200..<300).contains(response.status) else {
            throw LyricsProviderError.server(status: response.status)
        }
        guard let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let results = object["results"] as? [Any] else {
            throw LyricsProviderError.invalidResponse
        }
        return results.compactMap { entry in
            guard let item = entry as? [String: Any],
                  item["wrapperType"] as? String == "collection",
                  let id = (item["collectionId"] as? NSNumber)?.intValue,
                  let count = (item["trackCount"] as? NSNumber)?.intValue else { return nil }
            let year = (item["releaseDate"] as? String).flatMap { Int($0.prefix(4)) }
            return AlbumCollection(id: id, trackCount: count, releaseYear: year)
        }
    }

    /// Matches a US song whose `trackId` is absent in `storefront` against a separate
    /// regional upload of the exact same album, requiring at least 75% (and >= 2) of
    /// unique `(discNumber, trackNumber)` positions across the declared overlap to
    /// match in duration within 1.5s, including the target slot itself and compatible
    /// artist identity.
    private func resolveRegionalAlbumTrack(
        usSong: Song,
        track: Track,
        in storefront: String
    ) async throws -> Song? {
        guard let artistID = usSong.artistId,
              let usCollectionID = usSong.collectionId,
              let trackCount = usSong.trackCount, trackCount >= 2,
              let wantedTrackNumber = usSong.trackNumber, wantedTrackNumber >= 1 else {
            return nil
        }
        let wantedDisc = usSong.discNumber ?? 1
        let targetSlot = wantedDisc * 1000 + wantedTrackNumber
        let usAlbumTracks = try await albumSongs(collectionID: usCollectionID, in: "us", purpose: .alias)
        guard usAlbumTracks.count >= 2 else { return nil }

        var usBySlot: [Int: Song] = [:]
        var conflictedUSSlots: Set<Int> = []
        for item in usAlbumTracks {
            if let itemCollectionID = item.collectionId, itemCollectionID != usCollectionID {
                continue
            }
            guard let num = item.trackNumber, num >= 1, let dur = item.duration, dur > 0 else { continue }
            let slot = (item.discNumber ?? 1) * 1000 + num
            if let existing = usBySlot[slot] {
                if existing.id != item.id {
                    conflictedUSSlots.insert(slot)
                }
            } else {
                usBySlot[slot] = item
            }
        }
        for slot in conflictedUSSlots {
            usBySlot.removeValue(forKey: slot)
        }
        let usDurationBySlot: [Int: TimeInterval] = usBySlot.compactMapValues(\.duration)
        let requiredUSCoverage = max(2, Int((Double(trackCount) * 0.75).rounded(.up)))
        guard usDurationBySlot.count >= requiredUSCoverage,
              let usTargetSong = usBySlot[targetSlot],
              usTargetSong.id == usSong.id,
              usTargetSong.artistId == nil || usTargetSong.artistId == artistID,
              let usTargetDuration = usTargetSong.duration else {
            return nil
        }

        let candidates = try await artistCollections(artistID: artistID, in: storefront, purpose: .alias)
            .filter { $0.id != usCollectionID && $0.trackCount >= 2 && abs($0.trackCount - trackCount) <= 4 }
            .sorted { lhs, rhs in
                let leftCountDiff = abs(lhs.trackCount - trackCount)
                let rightCountDiff = abs(rhs.trackCount - trackCount)
                if leftCountDiff != rightCountDiff { return leftCountDiff < rightCountDiff }
                let usYear = usSong.releaseYear ?? 0
                let leftGap = abs((lhs.releaseYear ?? usYear) - usYear)
                let rightGap = abs((rhs.releaseYear ?? usYear) - usYear)
                return leftGap < rightGap
            }

        let wantedQualifiers = MusicLibraryMatcher.recordingQualifiers(forTitle: track.title)
        for album in candidates.prefix(2) {
            try await checkAllowed(.alias)
            let regionalTracks = try await albumSongs(collectionID: album.id, in: storefront, purpose: .alias)
            // Require every matched item to belong to `album.id` (when present) and
            // reject slots with conflicting duplicate rows rather than picking the first.
            var regionalBySlot: [Int: Song] = [:]
            var conflictedRegionalSlots: Set<Int> = []
            for item in regionalTracks {
                if let itemCollectionID = item.collectionId, itemCollectionID != album.id {
                    continue
                }
                guard let num = item.trackNumber, num >= 1, let dur = item.duration, dur > 0 else { continue }
                let slot = (item.discNumber ?? 1) * 1000 + num
                if let existing = regionalBySlot[slot] {
                    if existing.id != item.id {
                        conflictedRegionalSlots.insert(slot)
                    }
                } else {
                    regionalBySlot[slot] = item
                }
            }
            for slot in conflictedRegionalSlots {
                regionalBySlot.removeValue(forKey: slot)
            }
            guard let targetCandidate = regionalBySlot[targetSlot],
                  let targetDur = targetCandidate.duration else {
                continue
            }
            // Reject substituted target track or explicit artistId conflict.
            guard abs(usTargetDuration - targetDur) <= 1.5,
                  abs(targetDur - track.duration) <= Self.durationTolerance,
                  MusicLibraryMatcher.recordingQualifiers(forTitle: targetCandidate.title) == wantedQualifiers else {
                continue
            }
            if let regionalArtistID = targetCandidate.artistId, regionalArtistID != artistID {
                continue
            }

            var matchedSlots = 0
            var comparedSlots = 0
            for (slot, regionalItem) in regionalBySlot {
                guard let usDur = usDurationBySlot[slot], let regDur = regionalItem.duration else { continue }
                comparedSlots += 1
                if abs(usDur - regDur) <= 1.5 {
                    matchedSlots += 1
                }
            }
            let declaredOverlap = min(trackCount, album.trackCount)
            let minSlots = album.trackCount == trackCount ? 2 : min(3, declaredOverlap)
            let requiredMatches = max(minSlots, Int((Double(declaredOverlap) * 0.75).rounded(.up)))
            if comparedSlots >= requiredMatches, matchedSlots >= requiredMatches {
                return targetCandidate
            }
        }
        return nil
    }

    private func songs(path: String, query: [(String, String)], purpose: RequestPurpose) async throws -> [Song] {
        try await checkAllowed(purpose)
        let cacheKey = Self.requestCacheKey(path: path, query: query)
        let pacer = self.pacer
        let client = self.client
        let baseURL = self.baseURL
        let userAgent = self.userAgent
        let isAllowed = allowedPredicate(for: purpose)
        return try await cache.value(for: cacheKey, isAllowed: isAllowed) { canProceed in
            guard await canProceed() else { throw CancellationError() }
            try await pacer.acquire()
            guard await canProceed() else { throw CancellationError() }
            var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
            let response = try await client.send(HTTPRequest(
                url: components.url!,
                headers: ["User-Agent": userAgent, "Accept": "application/json"],
                timeout: 10
            ))
            guard (200..<300).contains(response.status) else {
                throw LyricsProviderError.server(status: response.status)
            }
            return try Self.parseSongs(response.data)
        }
    }

    private static func requestCacheKey(path: String, query: [(String, String)]) -> String {
        var result = path
        result.append("?")
        for (index, item) in query.enumerated() {
            if index > 0 { result.append("&") }
            result.append(item.0)
            result.append("=")
            result.append(item.1)
        }
        return result
    }

    private static let cleanTrimSet = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{FEFF}\u{200B}\u{200E}\u{200F}"))

    static func parseSongs(_ data: Data) throws -> [Song] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = object["results"] as? [Any] else {
            throw LyricsProviderError.invalidResponse
        }
        return results.compactMap { entry in
            guard let item = entry as? [String: Any],
                  item["kind"] as? String == "song",
                  let id = (item["trackId"] as? NSNumber)?.intValue,
                  let rawTitle = item["trackName"] as? String else { return nil }
            let title = rawTitle.trimmingCharacters(in: cleanTrimSet)
            let artist = (item["artistName"] as? String ?? "").trimmingCharacters(in: cleanTrimSet)
            let album = (item["collectionName"] as? String ?? "").trimmingCharacters(in: cleanTrimSet)
            let milliseconds = (item["trackTimeMillis"] as? NSNumber)?.doubleValue
            let year = (item["releaseDate"] as? String).flatMap { Int($0.prefix(4)) }
            return Song(
                id: id,
                title: title,
                artist: artist,
                album: album,
                duration: milliseconds.map { $0 / 1000 },
                artwork: (item["artworkUrl100"] as? String).flatMap(URL.init(string:)),
                artistId: (item["artistId"] as? NSNumber)?.intValue,
                collectionId: (item["collectionId"] as? NSNumber)?.intValue,
                discNumber: (item["discNumber"] as? NSNumber)?.intValue,
                trackNumber: (item["trackNumber"] as? NSNumber)?.intValue,
                trackCount: (item["trackCount"] as? NSNumber)?.intValue,
                releaseYear: year,
                genre: item["primaryGenreName"] as? String
            )
        }
    }

    /// The same recording: same title, same artist, same recording edition,
    /// and a length within two seconds. Anything looser risks another song's
    /// lyrics or another edition's cover.
    static func match(_ track: Track, among songs: [Song]) -> Song? {
        let titles = titleKeys(track.title)
        let wantedQualifiers = MusicLibraryMatcher.recordingQualifiers(forTitle: track.title)
        let wantedCredits = Set(TextNormalizer.recordingCreditKeys(title: track.title, artist: track.artist))
        var best: (song: Song, fullCredit: Bool, gap: TimeInterval)?
        for song in songs {
            guard let duration = song.duration else { continue }
            let gap = abs(duration - track.duration)
            guard gap <= durationTolerance,
                  MusicLibraryMatcher.recordingQualifiers(forTitle: song.title) == wantedQualifiers,
                  !titles.isDisjoint(with: titleKeys(song.title)) else { continue }
            let credits = Set(TextNormalizer.recordingCreditKeys(title: song.title, artist: song.artist))
            guard !TextNormalizer.conflictingCreditKeys(wantedCredits, credits) else { continue }
            // Catalogues may reverse co-artists. Require actual artist fields:
            // a shared guest in two song titles alone is not artist evidence.
            let fullCredit = !wantedCredits.isEmpty && wantedCredits == credits
                && !TextNormalizer.primaryArtist(track.artist).isEmpty
                && !TextNormalizer.primaryArtist(song.artist).isEmpty
            guard fullCredit || artistsMatch(track.artist, song.artist) else { continue }
            if let previous = best {
                if previous.fullCredit && !fullCredit { continue }
                if fullCredit == previous.fullCredit && gap >= previous.gap { continue }
            }
            best = (song, fullCredit, gap)
        }
        return best?.song
    }

    private static func artistsMatch(_ lhs: String, _ rhs: String) -> Bool {
        let leftKeys = artistKeys(lhs)
        let rightKeys = artistKeys(rhs)
        if !leftKeys.isDisjoint(with: rightKeys) { return true }

        let leftPrimary = TextNormalizer.primaryArtist(lhs)
        let rightPrimary = TextNormalizer.primaryArtist(rhs)
        let lk = TextNormalizer.comparisonKey(leftPrimary)
        let rk = TextNormalizer.comparisonKey(rightPrimary)
        guard !lk.isEmpty, !rk.isEmpty, lk.contains(rk) || rk.contains(lk) else { return false }
        let shorter = lk.count <= rk.count ? lk : rk
        guard shorter.count >= 4 else { return false }
        let leftWords = Set(leftPrimary.lowercased().split(whereSeparator: \.isWhitespace).map { TextNormalizer.comparisonKey(String($0)) })
        let rightWords = Set(rightPrimary.lowercased().split(whereSeparator: \.isWhitespace).map { TextNormalizer.comparisonKey(String($0)) })
        return !leftWords.isDisjoint(with: rightWords)
    }

    private static func titleKeys(_ text: String) -> Set<String> {
        Set(([text] + TextNormalizer.titleVariants(text)).map(TextNormalizer.comparisonKey).filter { !$0.isEmpty })
    }

    private static func artistKeys(_ artist: String) -> Set<String> {
        let primary = TextNormalizer.primaryArtist(artist)
        let raw = [artist, primary] + TextNormalizer.artistVariants(artist) + TextNormalizer.artistVariants(primary)
        return Set(raw.map(TextNormalizer.comparisonKey).filter { !$0.isEmpty })
    }
}

private actor ResponseCache {
    private struct CachedEntry {
        var songs: [ITunesAliasResolver.Song]
        var storedAt: TimeInterval
    }

    private struct InFlightEntry {
        var id: UUID
        var task: Task<[ITunesAliasResolver.Song], Error>
        var waiters: [UUID: @Sendable () async -> Bool]
    }

    private static let ttl: TimeInterval = 600
    private static let maxEntries = 256

    private var entries: [String: CachedEntry] = [:]
    private var inFlight: [String: InFlightEntry] = [:]

    func value(
        for key: String,
        isAllowed: @escaping @Sendable () async -> Bool,
        fetch: @escaping @Sendable (@escaping @Sendable () async -> Bool) async throws -> [ITunesAliasResolver.Song]
    ) async throws -> [ITunesAliasResolver.Song] {
        try Task.checkCancellation()
        guard await isAllowed() else { throw CancellationError() }

        let now = ProcessInfo.processInfo.systemUptime
        if let hit = entries[key], now - hit.storedAt < Self.ttl {
            return hit.songs
        }
        entries[key] = nil

        let waiterID = UUID()
        let entryID: UUID
        let task: Task<[ITunesAliasResolver.Song], Error>
        if var existing = inFlight[key] {
            existing.waiters[waiterID] = isAllowed
            inFlight[key] = existing
            entryID = existing.id
            task = existing.task
        } else {
            let id = UUID()
            let created = Task {
                try await fetch {
                    await self.hasAllowedWaiter(key: key, entryID: id)
                }
            }
            inFlight[key] = InFlightEntry(id: id, task: created, waiters: [waiterID: isAllowed])
            entryID = id
            task = created
        }

        return try await withTaskCancellationHandler {
            let songs: [ITunesAliasResolver.Song]
            do {
                songs = try await task.value
            } catch {
                // Only clear `inFlight[key]` when the shared fetch itself failed,
                // never when one waiter was cancelled after the fetch succeeded.
                completeFailure(key: key, id: entryID)
                throw error
            }
            if Task.isCancelled {
                dropWaiterWithoutCaching(key: key, id: entryID, waiterID: waiterID)
                throw CancellationError()
            }
            let callerAllowed = await isAllowed()
            if callerAllowed {
                completeSuccess(key: key, id: entryID, songs: songs)
                return songs
            }
            // This waiter's consent was revoked while the fetch ran: remove it
            // without touching surviving waiters, and clear in-flight without
            // populating the 600s cache if no waiter remains.
            dropWaiterWithoutCaching(key: key, id: entryID, waiterID: waiterID)
            throw CancellationError()
        } onCancel: {
            Task { await self.waiterCancelled(key: key, entryID: entryID, waiterID: waiterID) }
        }
    }

    private func hasAllowedWaiter(key: String, entryID: UUID) async -> Bool {
        var checked: Set<UUID> = []
        while true {
            guard !Task.isCancelled,
                  let current = inFlight[key],
                  current.id == entryID else {
                return false
            }
            let pending = current.waiters.filter { !checked.contains($0.key) }
            if pending.isEmpty { return false }
            for (waiterID, check) in pending {
                checked.insert(waiterID)
                let allowed = await check()
                guard !Task.isCancelled else { return false }
                if allowed,
                   let still = inFlight[key],
                   still.id == entryID,
                   still.waiters[waiterID] != nil {
                    return true
                }
            }
        }
    }

    private func dropWaiterWithoutCaching(
        key: String,
        id: UUID,
        waiterID: UUID
    ) {
        guard var current = inFlight[key], current.id == id else { return }
        current.waiters.removeValue(forKey: waiterID)
        if current.waiters.isEmpty {
            inFlight[key] = nil
        } else {
            inFlight[key] = current
        }
    }

    private func completeSuccess(key: String, id: UUID, songs: [ITunesAliasResolver.Song]) {
        // Only the currently active in-flight generation may populate the cache;
        // a cancelled stale task waking up later must never overwrite newer data.
        guard inFlight[key]?.id == id else { return }
        inFlight[key] = nil
        let now = ProcessInfo.processInfo.systemUptime
        if entries.count >= Self.maxEntries {
            entries = entries.filter { now - $0.value.storedAt < Self.ttl }
            if entries.count >= Self.maxEntries,
               let oldestKey = entries.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
                entries[oldestKey] = nil
            }
        }
        entries[key] = CachedEntry(songs: songs, storedAt: now)
    }

    private func completeFailure(key: String, id: UUID) {
        if inFlight[key]?.id == id {
            inFlight[key] = nil
        }
    }

    private func waiterCancelled(key: String, entryID: UUID, waiterID: UUID) {
        guard var current = inFlight[key], current.id == entryID else { return }
        current.waiters.removeValue(forKey: waiterID)
        if current.waiters.isEmpty {
            current.task.cancel()
            inFlight[key] = nil
        } else {
            inFlight[key] = current
        }
    }
}
