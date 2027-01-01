import Foundation

public enum LyricsLookupResult: Equatable, Sendable {
    case found(LyricsDocument)
    case notFound
}

public enum LyricsProviderError: Error, Equatable, Sendable {
    case server(status: Int)
    case invalidResponse
}

public protocol LyricsProvider: Sendable {
    func lyrics(for track: Track) async throws -> LyricsLookupResult
    /// Whether this provider is currently enabled for automatic lookups.
    func isEnabled() async -> Bool
}

extension LyricsProvider {
    public func isEnabled() async -> Bool { true }
}

/// Lyrics from LRCLIB (https://lrclib.net), a free, open lyrics database
/// that needs no account or key.
public struct LRCLIBProvider: LyricsProvider {
    public static let sourceName = "LRCLIB"

    private let baseURL: URL
    private let client: HTTPClient
    private let userAgent: String

    public init(
        client: HTTPClient = URLSessionHTTPClient(),
        userAgent: String,
        baseURL: URL = URL(string: "https://lrclib.net/api")!
    ) {
        self.client = client
        self.userAgent = userAgent
        self.baseURL = baseURL
    }

    public func lyrics(for track: Track) async throws -> LyricsLookupResult {
        try await lyricsOutcome(for: track).result
    }

    func lyricsOutcome(
        for track: Track,
        shouldContinue: (@Sendable () async -> Bool)? = nil,
        alternateArtist: String? = nil
    ) async throws -> (result: LyricsLookupResult, cacheable: Bool) {
        func checkAllowed() async throws {
            try Task.checkCancellation()
            if let shouldContinue, !(await shouldContinue()) {
                throw CancellationError()
            }
        }
        try await checkAllowed()
        var fallback: LyricsDocument?
        var searchFailedTransiently = false
        let expectsInstrumental = TextNormalizer.hasInstrumentalMarker(track.title)

        switch try await exactMatch(for: track, expectsInstrumental: expectsInstrumental, alternateArtist: alternateArtist) {
        case .matched(let record):
            try await checkAllowed()
            if let document = Self.document(from: record) {
                if document.kind == .synced {
                    if !expectsInstrumental { return (.found(document), true) }
                } else if document.kind == .instrumental {
                    if expectsInstrumental { return (.found(document), true) }
                    // For unmarked tracks, keep an exact `instrumental: true` reply
                    // as fallback only so `/api/search` can still find real vocals.
                    fallback = Self.betterFallback(current: fallback, candidate: document)
                } else if !expectsInstrumental {
                    fallback = Self.betterFallback(current: fallback, candidate: document)
                }
            }
        case .rejectedVocalForInstrumental:
            try await checkAllowed()
            // LRCLIB's exact entry for this explicitly instrumental track carries
            // vocal lyrics rather than an instrumental flag; refuse vocal lyrics.
            return (.notFound, true)
        case .none:
            try await checkAllowed()
            break
        }

        for query in searchQueries(for: track, alternateArtist: alternateArtist) {
            try await checkAllowed()
            let records: [Record]
            do {
                records = try await search(query)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if fallback != nil {
                    searchFailedTransiently = true
                    break
                }
                throw error
            }
            try await checkAllowed()
            let viable = records.compactMap { record -> (candidate: LyricsCandidate, document: LyricsDocument)? in
                guard let document = Self.document(from: record) else { return nil }
                return (record.candidate, document)
            }
            if expectsInstrumental {
                let instrumentalViable = viable.filter { $0.document.kind == .instrumental }
                if let index = LyricsMatcher.bestIndex(instrumentalViable.map(\.candidate), for: track, alternateArtist: alternateArtist) {
                    return (.found(instrumentalViable[index].document), true)
                }
                continue
            }
            let vocalViable = viable.filter { $0.document.kind != .instrumental }
            if let vocalIndex = LyricsMatcher.bestIndex(vocalViable.map(\.candidate), for: track, alternateArtist: alternateArtist) {
                let document = vocalViable[vocalIndex].document
                if document.kind == .synced { return (.found(document), true) }
                fallback = Self.betterFallback(current: fallback, candidate: document)
                continue
            }
            if let index = LyricsMatcher.bestIndex(viable.map(\.candidate), for: track, alternateArtist: alternateArtist) {
                let document = viable[index].document
                if document.kind == .synced {
                    return (.found(document), true)
                }
                fallback = Self.betterFallback(current: fallback, candidate: document)
            }
        }

        try await checkAllowed()
        if let fallback {
            // Do not freeze a provisional unmarked `.instrumental` or `.unsynced`
            // fallback into disk cache when `/api/search` failed transiently (e.g. HTTP 503).
            let cacheable = !(searchFailedTransiently && !expectsInstrumental && fallback.kind != .synced)
            return (.found(fallback), cacheable)
        }
        return (.notFound, true)
    }

    private static func betterFallback(
        current: LyricsDocument?,
        candidate: LyricsDocument
    ) -> LyricsDocument {
        guard let current else { return candidate }
        // Real plain vocal lines carry actual words and beat an unmarked instrumental flag.
        if current.kind == .instrumental, candidate.kind == .unsynced {
            return candidate
        }
        return current
    }

    /// What LRCLIB has for words typed by hand, for the listener to pick
    /// from when the automatic lookup found nothing or the wrong song.
    /// Nothing is filtered by title, artist or length: that judgement is
    /// the listener's here. Entries without lyrics are left out.
    public func hits(matching text: String) async throws -> [LyricsSearchHit] {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return [] }
        return try await search([("q", words)]).enumerated().compactMap { index, record in
            LyricsSearchHit(record: record, fallbackID: -(index + 1))
        }
    }

    /// Ordered, deduplicated search queries from most specific to broadest:
    /// original title/artist -> bilingual artist variants -> Simplified/Traditional
    /// script variants -> artist-qualified bilingual title variants -> free-text
    /// and title-only fallbacks.
    func searchQueries(for track: Track, alternateArtist: String? = nil) -> [[(String, String)]] {
        let title = TextNormalizer.primaryTitle(track.title)
        let artist = TextNormalizer.primaryArtist(track.artist)
        let cleanedTitle = TextNormalizer.searchCleanedTitle(track.title)
        let hasLanguageEdition = TextNormalizer.languageEdition(track.title) != nil
        let hasRecordingQualifiers = !MusicLibraryMatcher.recordingQualifiers(forTitle: track.title).isEmpty
        let titleVariants = TextNormalizer.titleVariants(track.title)
        let artistVariants = TextNormalizer.artistVariants(artist)
        let collaborators = TextNormalizer.artistCollaborators(track.artist)
        let titleScript = TextNormalizer.scriptVariant(title)
        let artistScript = TextNormalizer.scriptVariant(artist)

        var queries: [[(String, String)]] = []
        var seen = Set<String>()

        func append(_ items: [(String, String)]) {
            let filtered = items.filter { !$0.1.isEmpty }
            guard !filtered.isEmpty else { return }
            let key = filtered.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
            if seen.insert(key).inserted {
                queries.append(filtered)
            }
        }

        if (hasLanguageEdition || hasRecordingQualifiers), track.title != title {
            append([("track_name", track.title), ("artist_name", artist)])
        }
        append([("track_name", title), ("artist_name", artist)])
        if let alternateArtist, !alternateArtist.isEmpty {
            append([("track_name", title), ("artist_name", TextNormalizer.primaryArtist(alternateArtist))])
        }
        if let cleanedTitle {
            append([("track_name", cleanedTitle), ("artist_name", artist)])
        }
        for altArtist in artistVariants {
            append([("track_name", title), ("artist_name", altArtist)])
        }
        for collaborator in collaborators.prefix(3) {
            append([("track_name", title), ("artist_name", collaborator)])
        }
        if titleScript != nil || artistScript != nil {
            append([("track_name", titleScript ?? title), ("artist_name", artistScript ?? artist)])
            if let titleScript {
                append([("track_name", titleScript), ("artist_name", artist)])
            }
            if let artistScript {
                append([("track_name", title), ("artist_name", artistScript)])
            }
        }
        for altArtist in artistVariants {
            if let altArtistScript = TextNormalizer.scriptVariant(altArtist) {
                append([("track_name", titleScript ?? title), ("artist_name", altArtistScript)])
                if titleScript != nil {
                    append([("track_name", title), ("artist_name", altArtistScript)])
                }
            } else if let titleScript {
                append([("track_name", titleScript), ("artist_name", altArtist)])
            }
        }

        for altTitle in titleVariants {
            let altTitleScript = TextNormalizer.scriptVariant(altTitle)
            append([("track_name", altTitle), ("artist_name", artist)])
            for altArtist in artistVariants {
                append([("track_name", altTitle), ("artist_name", altArtist)])
                if let altArtistScript = TextNormalizer.scriptVariant(altArtist) {
                    append([("track_name", altTitleScript ?? altTitle), ("artist_name", altArtistScript)])
                }
            }
            if let altTitleScript {
                append([("track_name", altTitleScript), ("artist_name", artistScript ?? artist)])
            } else if let artistScript {
                append([("track_name", altTitle), ("artist_name", artistScript)])
            }
        }

        if !artist.isEmpty {
            let qTitle = cleanedTitle ?? title
            append([("q", "\(qTitle) \(artist)")])
        }
        let cleanAlbum = TextNormalizer.primaryTitle(track.album)
        if !cleanAlbum.isEmpty,
           TextNormalizer.comparisonKey(cleanAlbum) != TextNormalizer.comparisonKey(title),
           !artist.unicodeScalars.contains(where: { !$0.isASCII }),
           cleanAlbum.unicodeScalars.contains(where: { !$0.isASCII }) {
            let qTitle = cleanedTitle ?? title
            append([("q", "\(qTitle) \(cleanAlbum)")])
        }
        append([("track_name", title)])
        if let titleScript {
            append([("track_name", titleScript)])
        }
        for altTitle in titleVariants {
            let altTitleScript = TextNormalizer.scriptVariant(altTitle)
            append([("track_name", altTitle)])
            if let altTitleScript {
                append([("track_name", altTitleScript)])
            }
        }
        // A bilingual title with a bilingual artist can spell out a dozen
        // searches; past the first few they rarely find anything new.
        return Array(queries.prefix(Self.maximumSearches))
    }

    /// At most this many searches per song after the exact lookup.
    static let maximumSearches = 10

    private enum ExactMatchOutcome {
        case matched(Record)
        case rejectedVocalForInstrumental
        case none
    }

    private func exactMatch(
        for track: Track, expectsInstrumental: Bool, alternateArtist: String?
    ) async throws -> ExactMatchOutcome {
        var query = [
            ("track_name", track.title),
            ("artist_name", TextNormalizer.primaryArtist(track.artist)),
            ("album_name", Self.cleanedAlbumForExactLookup(track.album)),
        ]
        if track.duration > 0 {
            query.append(("duration", String(Int(track.duration.rounded()))))
        }
        let response = try await get("get", query: query)
        if response.status == 404 { return .none }
        try validate(response)
        let record = try decode(Record.self, from: response.data)
        if expectsInstrumental, record.instrumental != true {
            // Only short-circuit when `/api/get` actually returned this song;
            // an unrelated vocal mismatch should still fall through to `/api/search`.
            var vocalIdentityProbe = record.candidate
            vocalIdentityProbe.isInstrumental = true
            if let score = LyricsMatcher.score(vocalIdentityProbe, for: track, alternateArtist: alternateArtist),
               score >= LyricsMatcher.minimumScore {
                return .rejectedVocalForInstrumental
            }
            return .none
        }
        // The exact endpoint trusts its inputs; apply the same acceptance
        // threshold as `/api/search` so weak hits are never accepted here.
        guard let score = LyricsMatcher.score(record.candidate, for: track, alternateArtist: alternateArtist),
              score >= LyricsMatcher.minimumScore else { return .none }
        return .matched(record)
    }

    /// Strips Apple Music's `" - Single"` and `" - EP"` container suffixes so
    /// `/api/get` matches LRCLIB records imported from Spotify or MusicBrainz.
    static func cleanedAlbumForExactLookup(_ album: String) -> String {
        let trimmed = album.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" - Single", " - EP"] {
            if let range = trimmed.range(of: suffix, options: [.caseInsensitive, .backwards]),
               range.upperBound == trimmed.endIndex {
                let prefix = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty { return prefix }
            }
        }
        return trimmed
    }

    private func search(_ query: [(String, String)]) async throws -> [Record] {
        let response = try await get("search", query: query)
        try validate(response)
        return try decode([Record].self, from: response.data)
    }

    private func get(_ path: String, query: [(String, String)]) async throws -> HTTPResponse {
        var components = URLComponents(
            url: baseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = query
            .filter { !$0.1.isEmpty }
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = components.url else { throw LyricsProviderError.invalidResponse }
        return try await client.send(
            HTTPRequest(url: url, headers: ["User-Agent": userAgent], timeout: 12)
        )
    }

    private func validate(_ response: HTTPResponse) throws {
        guard (200..<300).contains(response.status) else {
            throw LyricsProviderError.server(status: response.status)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw LyricsProviderError.invalidResponse
        }
    }

    static func document(from record: Record) -> LyricsDocument? {
        if record.instrumental == true {
            return LyricsDocument(kind: .instrumental, lines: [], source: sourceName)
        }
        if let synced = record.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines),
           !synced.isEmpty {
            let document = LRCParser.parse(synced, source: sourceName)
            if !document.lines.isEmpty { return document }
        }
        if let plain = record.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines),
           !plain.isEmpty {
            let lines = plain
                .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .enumerated()
                .map { LyricLine(id: $0.offset, time: 0, text: $0.element) }
            return LyricsDocument(kind: .unsynced, lines: lines, source: sourceName)
        }
        return nil
    }

    struct Record: Decodable, Equatable {
        var id: Int?
        var trackName: String?
        var artistName: String?
        var albumName: String?
        var duration: Double?
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?

        var hasUsableSyncedLyrics: Bool {
            guard let synced = syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !synced.isEmpty else { return false }
            return !LRCParser.parse(synced, source: LRCLIBProvider.sourceName).lines.isEmpty
        }

        var candidate: LyricsCandidate {
            LyricsCandidate(
                title: trackName ?? "",
                artist: artistName ?? "",
                album: albumName ?? "",
                duration: duration ?? 0,
                hasSyncedLyrics: hasUsableSyncedLyrics,
                isInstrumental: instrumental == true
            )
        }
    }
}

/// One entry of a manual lyrics search.
public struct LyricsSearchHit: Equatable, Sendable, Identifiable {
    public var id: Int
    public var title: String
    public var artist: String
    public var album: String
    public var duration: TimeInterval?
    /// Has line times; otherwise plain text that cannot follow the song.
    public var isSynced: Bool
    /// The lyrics as LRC (or plain lines), ready to keep as imported lyrics.
    public var lrc: String
    /// Where this entry came from (e.g. "LRCLIB", "酷狗词库").
    public var source: String

    public init(
        id: Int,
        title: String,
        artist: String,
        album: String,
        duration: TimeInterval?,
        isSynced: Bool,
        lrc: String,
        source: String = LRCLIBProvider.sourceName
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.isSynced = isSynced
        self.lrc = lrc
        self.source = source
    }

    init?(record: LRCLIBProvider.Record, fallbackID: Int) {
        let synced = record.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let plain = record.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Some records put plain text in syncedLyrics. Preserve those words
        // without treating them (or empty interlude stamps) as a timeline.
        let parsed = LRCParser.parse(synced, source: LRCLIBProvider.sourceName)
        let hasWords = parsed.lines.contains { line in
            line.text.contains { $0.isLetter || $0.isNumber }
        }
        let hasTimes = parsed.kind == .synced && hasWords
        let lyrics = hasTimes || (plain.isEmpty && hasWords) ? synced : plain
        guard !lyrics.isEmpty else { return nil }
        self.init(
            id: record.id ?? fallbackID,
            title: record.trackName ?? "",
            artist: record.artistName ?? "",
            album: record.albumName ?? "",
            duration: record.duration.flatMap { $0 > 0 ? $0 : nil },
            isSynced: hasTimes,
            lrc: lyrics,
            source: LRCLIBProvider.sourceName
        )
    }

    /// The first words of the lyrics, to tell versions apart at a glance.
    public func preview(lines count: Int = 2) -> String {
        LRCParser.parse(lrc, source: LRCLIBProvider.sourceName).lines
            .map { $0.text.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(count)
            .joined(separator: " / ")
    }

    /// How far its length is from the playing song's, in seconds.
    public func durationGap(to track: Track) -> TimeInterval? {
        guard let duration, track.duration > 0 else { return nil }
        return abs(duration - track.duration)
    }

    /// Most useful first: lyrics with times before plain text, then the
    /// closest length to the playing song. LRCLIB's own order breaks ties.
    public static func ranked(_ hits: [LyricsSearchHit], for track: Track) -> [LyricsSearchHit] {
        hits.enumerated().sorted { left, right in
            if left.element.isSynced != right.element.isSynced { return left.element.isSynced }
            let leftGap = left.element.durationGap(to: track) ?? .greatestFiniteMagnitude
            let rightGap = right.element.durationGap(to: track) ?? .greatestFiniteMagnitude
            if leftGap != rightGap { return leftGap < rightGap }
            return left.offset < right.offset
        }.map(\.element)
    }
}
