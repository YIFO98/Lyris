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
}

/// Spaces requests out so a public API's limit is never reached: at most
/// `limit` in any `window` seconds; the next one waits for room.
public final class RequestPacer: @unchecked Sendable {
    /// The iTunes Search API allows "approximately 20 calls per minute";
    /// Lyris stays well under it.
    public static let iTunes = RequestPacer(limit: 12, window: 60)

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

    private let client: HTTPClient
    private let pacer: RequestPacer
    private let userAgent: String
    private let baseURL: URL

    public init(
        client: HTTPClient = URLSessionHTTPClient(),
        pacer: RequestPacer = .iTunes,
        userAgent: String,
        baseURL: URL = ITunesAliasResolver.baseURL
    ) {
        self.client = client
        self.pacer = pacer
        self.userAgent = userAgent
        self.baseURL = baseURL
    }

    public func alias(for track: Track) async throws -> TrackAlias? {
        let storefronts = Self.storefronts(for: track)
        guard !storefronts.isEmpty, track.duration > 0 else { return nil }
        for storefront in storefronts {
            try Task.checkCancellation()
            guard let id = try await trackID(of: track, in: storefront) else { continue }
            guard let song = try await lookUp(id, in: "us") else { return nil }
            // The US catalogue may simply repeat the original name.
            guard TextNormalizer.comparisonKey(song.title) != TextNormalizer.comparisonKey(track.title),
                  !song.title.isEmpty else { return nil }
            return TrackAlias(title: song.title, artist: song.artist, album: song.album)
        }
        return nil
    }

    // MARK: Cover

    /// The song's cover in Apple's catalogue, for a song the Music app
    /// plays without handing over a cover (songs from its online pages
    /// often come that way). The song is looked for in its home storefront
    /// and then in the US one; nil when neither has it.
    public func artworkURL(for track: Track, side: Int = 600) async throws -> URL? {
        guard !track.title.isEmpty else { return nil }
        var storefronts = Self.storefronts(for: track)
        if !storefronts.contains("us") { storefronts.append("us") }
        for storefront in storefronts {
            try Task.checkCancellation()
            let songs = try await search(track, in: storefront)
            if let cover = Self.cover(for: track, among: songs) {
                return Self.artworkURL(cover, side: side)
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
        let artists = keys(track.artist, variants: TextNormalizer.artistVariants)
        return songs.first { song in
            song.artwork != nil
                && TextNormalizer.comparisonKey(song.album) == album
                && !artists.isDisjoint(with: keys(song.artist, variants: TextNormalizer.artistVariants))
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
        case kana, hangul, han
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
        if title.contains(.kana) { return ["jp"] }
        if title.contains(.hangul) { return ["kr"] }
        let artist = scripts(in: track.artist)
        if artist.contains(.kana) { return ["jp"] }
        if artist.contains(.hangul) { return ["kr"] }
        return ["cn", "jp"]
    }

    // MARK: Requests

    struct Song: Equatable {
        var id: Int
        var title: String
        var artist: String
        var album: String
        var duration: TimeInterval?
        /// The cover as the API hands it out, 100 points a side.
        var artwork: URL?
    }

    private func trackID(of track: Track, in storefront: String) async throws -> Int? {
        Self.match(track, among: try await search(track, in: storefront))?.id
    }

    private func search(_ track: Track, in storefront: String) async throws -> [Song] {
        let term = [TextNormalizer.primaryTitle(track.title), TextNormalizer.primaryArtist(track.artist)]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return try await songs(path: "search", query: [
            ("term", term),
            ("country", storefront),
            ("media", "music"),
            ("entity", "song"),
            ("limit", "25"),
        ])
    }

    private func lookUp(_ id: Int, in storefront: String) async throws -> Song? {
        try await songs(path: "lookup", query: [("id", String(id)), ("country", storefront)])
            .first { $0.id == id }
    }

    private func songs(path: String, query: [(String, String)]) async throws -> [Song] {
        try await pacer.acquire()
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

    static func parseSongs(_ data: Data) throws -> [Song] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = object["results"] as? [Any] else {
            throw LyricsProviderError.invalidResponse
        }
        return results.compactMap { entry in
            guard let item = entry as? [String: Any],
                  item["kind"] as? String == "song",
                  let id = (item["trackId"] as? NSNumber)?.intValue,
                  let title = item["trackName"] as? String else { return nil }
            let milliseconds = (item["trackTimeMillis"] as? NSNumber)?.doubleValue
            return Song(
                id: id,
                title: title,
                artist: item["artistName"] as? String ?? "",
                album: item["collectionName"] as? String ?? "",
                duration: milliseconds.map { $0 / 1000 },
                artwork: (item["artworkUrl100"] as? String).flatMap(URL.init(string:))
            )
        }
    }

    /// The same recording: same title, same artist, and a length within two
    /// seconds. Anything looser risks another song's lyrics.
    static func match(_ track: Track, among songs: [Song]) -> Song? {
        let titles = keys(track.title, variants: TextNormalizer.titleVariants)
        let artists = keys(track.artist, variants: TextNormalizer.artistVariants)
        return songs
            .filter { song in
                guard let duration = song.duration,
                      abs(duration - track.duration) <= durationTolerance else { return false }
                return !titles.isDisjoint(with: keys(song.title, variants: TextNormalizer.titleVariants))
                    && !artists.isDisjoint(with: keys(song.artist, variants: TextNormalizer.artistVariants))
            }
            .min { abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration) }
    }

    private static func keys(_ text: String, variants: (String) -> [String]) -> Set<String> {
        Set(([text] + variants(text)).map(TextNormalizer.comparisonKey).filter { !$0.isEmpty })
    }
}
