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
        var fallback: LyricsDocument?

        if let record = try await exactMatch(for: track),
           let document = Self.document(from: record) {
            if document.kind != .unsynced { return .found(document) }
            fallback = document
        }

        for query in searchQueries(for: track) {
            try Task.checkCancellation()
            let records = try await search(query)
            let viable = records.compactMap { record -> (candidate: LyricsCandidate, document: LyricsDocument)? in
                guard let document = Self.document(from: record) else { return nil }
                return (record.candidate, document)
            }
            if let index = LyricsMatcher.bestIndex(viable.map(\.candidate), for: track) {
                let document = viable[index].document
                if document.kind != .unsynced { return .found(document) }
                if fallback == nil { fallback = document }
            }
        }

        if let fallback { return .found(fallback) }
        return .notFound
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
    /// script variants -> title-only -> bilingual title variants (and their
    /// artist/script combinations).
    func searchQueries(for track: Track) -> [[(String, String)]] {
        let title = TextNormalizer.primaryTitle(track.title)
        let artist = TextNormalizer.primaryArtist(track.artist)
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

        append([("track_name", title), ("artist_name", artist)])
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
            if let artistScript, artistVariants.isEmpty {
                append([("track_name", title), ("artist_name", artistScript)])
            }
        }
        append([("track_name", title)])
        if let titleScript {
            append([("track_name", titleScript)])
        }

        for altTitle in titleVariants {
            let altTitleScript = TextNormalizer.scriptVariant(altTitle)
            append([("track_name", altTitle), ("artist_name", artist)])
            for altArtist in artistVariants {
                append([("track_name", altTitle), ("artist_name", altArtist)])
            }
            if let altTitleScript {
                append([("track_name", altTitleScript), ("artist_name", artistScript ?? artist)])
            }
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
    static let maximumSearches = 8

    private func exactMatch(for track: Track) async throws -> Record? {
        var query = [
            ("track_name", track.title),
            ("artist_name", TextNormalizer.primaryArtist(track.artist)),
            ("album_name", track.album),
        ]
        if track.duration > 0 {
            query.append(("duration", String(Int(track.duration.rounded()))))
        }
        let response = try await get("get", query: query)
        if response.status == 404 { return nil }
        try validate(response)
        let record = try decode(Record.self, from: response.data)
        // The exact endpoint trusts its inputs; still refuse an obviously
        // different recording.
        guard LyricsMatcher.score(record.candidate, for: track) != nil else { return nil }
        return record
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
                hasSyncedLyrics: hasUsableSyncedLyrics
            )
        }
    }
}

/// One entry of a manual LRCLIB search.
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

    public init(id: Int, title: String, artist: String, album: String, duration: TimeInterval?, isSynced: Bool, lrc: String) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.isSynced = isSynced
        self.lrc = lrc
    }

    init?(record: LRCLIBProvider.Record, fallbackID: Int) {
        let synced = record.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let plain = record.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasTimes = !synced.isEmpty && !LRCParser.parse(synced, source: LRCLIBProvider.sourceName).lines.isEmpty
        guard hasTimes || !plain.isEmpty else { return nil }
        self.init(
            id: record.id ?? fallbackID,
            title: record.trackName ?? "",
            artist: record.artistName ?? "",
            album: record.albumName ?? "",
            duration: record.duration.flatMap { $0 > 0 ? $0 : nil },
            isSynced: hasTimes,
            lrc: hasTimes ? synced : plain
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
