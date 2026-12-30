import Foundation

/// Supplemental synced LRC provider backed by Kugou's public lyric catalogue,
/// used when LRCLIB has no time-synced lyrics (especially Chinese OSTs,
/// Mandopop/Cantopop releases, and live recordings). Sends only song title,
/// artist, and duration over HTTPS—no account, cookie, or device identifier.
public struct KugouLyricsProvider: LyricsProvider {
    public static let sourceName = "酷狗词库"
    public static let defaultSongSearchBaseURL = URL(string: "https://mobileservice.kugou.com")!
    public static let defaultLyricsBaseURL = URL(string: "https://lyrics.kugou.com")!

    private let client: HTTPClient
    private let pacer: RequestPacer
    private let userAgent: String
    private let songSearchBaseURL: URL
    private let lyricsBaseURL: URL
    private let isAllowed: (@Sendable () async -> Bool)?

    public init(
        client: HTTPClient = URLSessionHTTPClient(),
        pacer: RequestPacer = .kugou,
        userAgent: String,
        songSearchBaseURL: URL = KugouLyricsProvider.defaultSongSearchBaseURL,
        lyricsBaseURL: URL = KugouLyricsProvider.defaultLyricsBaseURL,
        isAllowed: (@Sendable () async -> Bool)? = nil
    ) {
        self.client = client
        self.pacer = pacer
        self.userAgent = userAgent
        self.songSearchBaseURL = songSearchBaseURL
        self.lyricsBaseURL = lyricsBaseURL
        self.isAllowed = isAllowed
    }

    private func checkAllowed() async throws {
        try Task.checkCancellation()
        if let isAllowed, !(await isAllowed()) {
            throw CancellationError()
        }
        if let aliasAllowed = AliasLookupContext.isAllowed, !(await aliasAllowed()) {
            throw CancellationError()
        }
    }

    public func lyrics(for track: Track) async throws -> LyricsLookupResult {
        try await checkAllowed()
        let primaryTitle = TextNormalizer.primaryTitle(track.title)
        let primaryArtist = TextNormalizer.primaryArtist(track.artist)
        guard !primaryTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .notFound
        }

        // 1. Resolve exact recording hashes via song search first so soundtrack
        // songs with short names ("界", "宿") never pick a 30-second ringtone clip.
        var triedHashes = Set<String>()
        for keyword in Self.songSearchKeywords(for: track, primaryTitle: primaryTitle, primaryArtist: primaryArtist) {
            try await checkAllowed()
            let songs = try await searchSongs(keyword: keyword, limit: 8)
            let rankedSongs = Self.rankedSongs(songs, for: track)
            for song in rankedSongs.prefix(2) {
                guard triedHashes.insert(song.hash.lowercased()).inserted else { continue }
                try await checkAllowed()
                let durationMillis = Int(((song.duration > 0 ? song.duration : track.duration) * 1000).rounded())
                let candidates = try await searchLyricCandidates(
                    keyword: "",
                    durationMillis: durationMillis,
                    hash: song.hash
                )
                let verifiedHashCandidates = Self.rankedHashCandidates(candidates, for: track)
                if let document = try await firstValidDocument(
                    from: Array(verifiedHashCandidates.prefix(2)),
                    for: track
                ) {
                    return .found(document)
                }
            }
        }

        // 2. Direct lyric-candidate fallback for recordings (e.g. live tracks)
        // absent from the song index; every candidate must still pass LyricsMatcher.
        let simpTitle = TextNormalizer.toSimplified(primaryTitle)
        let simpArtist = TextNormalizer.toSimplified(primaryArtist)
        var directKeywords: [String] = []
        let firstDirect = primaryArtist.isEmpty ? primaryTitle : "\(primaryArtist) - \(primaryTitle)"
        directKeywords.append(firstDirect)
        let simpDirect = simpArtist.isEmpty ? simpTitle : "\(simpArtist) - \(simpTitle)"
        if simpDirect != firstDirect {
            directKeywords.append(simpDirect)
        }
        let durationMillis = track.duration > 0 ? Int((track.duration * 1000).rounded()) : 0
        for directKeyword in directKeywords {
            try await checkAllowed()
            let directCandidates = try await searchLyricCandidates(
                keyword: directKeyword,
                durationMillis: durationMillis,
                hash: ""
            )
            let matchedCandidates = Self.rankedDirectCandidates(directCandidates, for: track)
            if let document = try await firstValidDocument(
                from: Array(matchedCandidates.prefix(2)),
                for: track
            ) {
                return .found(document)
            }
        }

        return .notFound
    }

    /// Manual search entries for `ManualLyricsSearchView`, allowing the listener
    /// to pick Chinese OST or live LRC files by hand when needed.
    public func hits(matching text: String, limit: Int = 6) async throws -> [LyricsSearchHit] {
        try await checkAllowed()
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, limit > 0 else { return [] }

        var candidatePool: [(candidate: LyricCandidate, album: String)] = []
        var seenIDs = Set<String>()
        var anyRequestSucceeded = false
        var firstError: Error?

        func collect(_ candidate: LyricCandidate, album: String) {
            guard !candidate.id.isEmpty, !candidate.accessKey.isEmpty,
                  seenIDs.insert(candidate.id).inserted else { return }
            candidatePool.append((candidate, album))
        }

        let simplifiedWords = TextNormalizer.toSimplified(words)
        let queryVariants = simplifiedWords == words ? [words] : [words, simplifiedWords]

        for queryWord in queryVariants where candidatePool.count < limit {
            try await checkAllowed()
            do {
                let songs = try await searchSongs(keyword: queryWord, limit: 4)
                anyRequestSucceeded = true
                for song in songs.prefix(3) where !song.hash.isEmpty {
                    try await checkAllowed()
                    let millis = Int((song.duration * 1000).rounded())
                    do {
                        let list = try await searchLyricCandidates(keyword: "", durationMillis: millis, hash: song.hash)
                        anyRequestSucceeded = true
                        for item in list.prefix(2) {
                            collect(item, album: song.album)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        if firstError == nil { firstError = error }
                    }
                    if candidatePool.count >= limit { break }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        for queryWord in queryVariants where candidatePool.count < limit {
            try await checkAllowed()
            do {
                let direct = try await searchLyricCandidates(keyword: queryWord, durationMillis: 0, hash: "")
                anyRequestSucceeded = true
                for item in direct where candidatePool.count < limit {
                    collect(item, album: "")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        if !anyRequestSucceeded, let firstError {
            throw firstError
        }

        var hits: [LyricsSearchHit] = []
        var downloadSucceeded = false
        var firstDownloadError: Error?
        for (offset, entry) in candidatePool.prefix(limit).enumerated() {
            try await checkAllowed()
            let rawLRC: String?
            do {
                rawLRC = try await downloadLRC(id: entry.candidate.id, accessKey: entry.candidate.accessKey)
                downloadSucceeded = true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if firstDownloadError == nil { firstDownloadError = error }
                continue
            }
            guard let rawLRC else { continue }
            let cleaned = Self.cleanLRCText(rawLRC)
            let parsed = LRCParser.parse(cleaned, source: Self.sourceName)
            let vocalLines = parsed.lines.filter { !$0.isInterlude }
            guard !vocalLines.isEmpty, !Self.isPlaceholderNoLyrics(vocalLines) else { continue }
            let numericID: Int
            if let parsedID = Int(entry.candidate.id), parsedID > 0, parsedID < Int.max - 2_000_000 {
                numericID = -parsedID - 1_000_000
            } else {
                numericID = -(1_000_000 + offset + 1)
            }
            hits.append(LyricsSearchHit(
                id: numericID,
                title: entry.candidate.song,
                artist: entry.candidate.singer,
                album: entry.album,
                duration: entry.candidate.durationSeconds > 0 ? entry.candidate.durationSeconds : nil,
                isSynced: parsed.kind == .synced,
                lrc: cleaned,
                source: Self.sourceName
            ))
        }
        if hits.isEmpty, !candidatePool.isEmpty, !downloadSucceeded, let firstDownloadError {
            throw firstDownloadError
        }
        return hits
    }

    // MARK: - Candidate Validation & Ranking

    static func songSearchKeywords(for track: Track, primaryTitle: String, primaryArtist: String) -> [String] {
        var keywords: [String] = []
        func add(_ parts: [String]) {
            let joined = parts
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !joined.isEmpty, !keywords.contains(joined) {
                keywords.append(joined)
            }
        }
        let simpTitle = TextNormalizer.toSimplified(primaryTitle)
        let simpArtist = TextNormalizer.toSimplified(primaryArtist)

        add([primaryTitle, primaryArtist])
        if simpTitle != primaryTitle || simpArtist != primaryArtist {
            add([simpTitle, simpArtist])
        }
        for altArtist in TextNormalizer.artistVariants(primaryArtist) {
            add([simpTitle, TextNormalizer.toSimplified(altArtist)])
        }
        for altTitle in TextNormalizer.titleVariants(track.title) {
            add([TextNormalizer.toSimplified(altTitle), simpArtist])
        }
        if let scriptTitle = TextNormalizer.scriptVariant(primaryTitle) {
            let scriptArtist = TextNormalizer.scriptVariant(primaryArtist) ?? primaryArtist
            add([scriptTitle, scriptArtist])
        }
        if track.title != primaryTitle {
            add([track.title, primaryArtist])
        }
        return Array(keywords.prefix(4))
    }

    static func rankedSongs(_ songs: [SongItem], for track: Track) -> [SongItem] {
        songs.enumerated()
            .compactMap { offset, song -> (offset: Int, score: Double, song: SongItem)? in
                guard !song.hash.isEmpty else { return nil }
                let candidate = LyricsCandidate(
                    title: song.title,
                    artist: song.artist,
                    album: song.album,
                    duration: song.duration,
                    hasSyncedLyrics: true
                )
                guard let score = LyricsMatcher.score(candidate, for: track),
                      score >= LyricsMatcher.minimumScore else { return nil }
                return (offset, score, song)
            }
            .sorted { left, right in
                if left.score != right.score { return left.score > right.score }
                return left.offset < right.offset
            }
            .map(\.song)
    }

    /// Filters and ranks hash-matched lyric candidates, rejecting any entry with
    /// conflicting title, artist, cover/edition marker, or duration while still
    /// permitting genuinely blank metadata on an exact hash hit (ranked behind
    /// metadata-confirmed candidates).
    static func rankedHashCandidates(_ candidates: [LyricCandidate], for track: Track) -> [LyricCandidate] {
        candidates.enumerated()
            .compactMap { offset, item -> (offset: Int, verified: Bool, score: Double, item: LyricCandidate)? in
                if track.duration > 0, item.durationSeconds > 0,
                   abs(item.durationSeconds - track.duration) > LyricsMatcher.maximumDurationDifference {
                    return nil
                }
                let hasTitle = !item.song.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let hasArtist = !item.singer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if hasTitle || hasArtist {
                    let candidate = LyricsCandidate(
                        title: hasTitle ? item.song : track.title,
                        artist: hasArtist ? item.singer : track.artist,
                        album: "",
                        duration: item.durationSeconds,
                        hasSyncedLyrics: true
                    )
                    guard let score = LyricsMatcher.score(candidate, for: track),
                          score >= LyricsMatcher.minimumScore else {
                        return nil
                    }
                    return (offset, true, score, item)
                }
                return (offset, false, 0, item)
            }
            .sorted { left, right in
                if left.verified != right.verified { return left.verified }
                if left.score != right.score { return left.score > right.score }
                if left.item.providerScore != right.item.providerScore {
                    return left.item.providerScore > right.item.providerScore
                }
                return left.offset < right.offset
            }
            .map(\.item)
    }

    static func rankedDirectCandidates(_ candidates: [LyricCandidate], for track: Track) -> [LyricCandidate] {
        candidates.enumerated()
            .compactMap { offset, item -> (offset: Int, score: Double, item: LyricCandidate)? in
                let candidate = LyricsCandidate(
                    title: item.song,
                    artist: item.singer,
                    album: "",
                    duration: item.durationSeconds,
                    hasSyncedLyrics: true
                )
                guard let score = LyricsMatcher.score(candidate, for: track),
                      score >= LyricsMatcher.minimumScore else { return nil }
                return (offset, score, item)
            }
            .sorted { left, right in
                if left.score != right.score { return left.score > right.score }
                if left.item.providerScore != right.item.providerScore {
                    return left.item.providerScore > right.item.providerScore
                }
                return left.offset < right.offset
            }
            .map(\.item)
    }

    /// Rejects ringtone snippets, empty placeholders, and unsynced blobs so
    /// supplemental lookups only deliver real time-synced lyrics.
    static func validatedDocument(
        _ document: LyricsDocument,
        trackDuration: TimeInterval,
        trackTitle: String
    ) -> LyricsDocument? {
        let vocalLines = document.lines.filter { !$0.isInterlude }
        guard !vocalLines.isEmpty else { return nil }
        if isPlaceholderNoLyrics(vocalLines) {
            if TextNormalizer.hasInstrumentalMarker(trackTitle) {
                return LyricsDocument(kind: .instrumental, lines: [], source: sourceName)
            }
            return nil
        }
        if TextNormalizer.hasInstrumentalMarker(trackTitle) {
            return nil
        }
        guard document.kind == .synced else { return nil }
        if trackDuration >= 90, let lastTime = vocalLines.last?.time {
            let minimumSpan = min(trackDuration * 0.35, max(30, trackDuration - 75))
            guard lastTime >= minimumSpan else { return nil }
        }
        return document
    }

    private static func isPlaceholderNoLyrics(_ vocalLines: [LyricLine]) -> Bool {
        guard vocalLines.count <= 3 else { return false }
        let joined = TextNormalizer.toSimplified(vocalLines.map(\.text).joined(separator: " ")).lowercased()
        let stubs = ["纯音乐，请欣赏", "纯音乐 请欣赏", "此歌曲为没有填词的纯音乐", "暂无歌词"]
        return stubs.contains(where: { joined.contains($0) })
    }

    static func cleanLRCText(_ raw: String) -> String {
        var text = raw
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        let entities: [(String, String)] = [
            ("&apos;", "'"),
            ("&#39;", "'"),
            ("&quot;", "\""),
            ("&#34;", "\""),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&amp;", "&"),
        ]
        for (entity, replacement) in entities where text.contains(entity) {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        return text
    }

    private func firstValidDocument(
        from candidates: [LyricCandidate],
        for track: Track
    ) async throws -> LyricsDocument? {
        for candidate in candidates where !candidate.id.isEmpty && !candidate.accessKey.isEmpty {
            try await checkAllowed()
            guard let rawLRC = try await downloadLRC(id: candidate.id, accessKey: candidate.accessKey) else {
                continue
            }
            let cleaned = Self.cleanLRCText(rawLRC)
            let parsed = LRCParser.parse(cleaned, source: Self.sourceName)
            if let valid = Self.validatedDocument(parsed, trackDuration: track.duration, trackTitle: track.title) {
                return valid
            }
        }
        return nil
    }

    // MARK: - Network

    struct SongItem: Equatable {
        var hash: String
        var title: String
        var artist: String
        var album: String
        var duration: TimeInterval
    }

    struct LyricCandidate: Equatable {
        var id: String
        var accessKey: String
        var song: String
        var singer: String
        var durationSeconds: TimeInterval
        var providerScore: Int
    }

    private func searchSongs(keyword: String, limit: Int) async throws -> [SongItem] {
        let data = try await get(
            base: songSearchBaseURL,
            path: "api/v3/search/song",
            query: [
                ("format", "json"),
                ("keyword", keyword),
                ("page", "1"),
                ("pagesize", String(limit)),
                ("showtype", "1"),
            ]
        )
        return try Self.parseSongs(data)
    }

    private func searchLyricCandidates(
        keyword: String,
        durationMillis: Int,
        hash: String
    ) async throws -> [LyricCandidate] {
        var query: [(String, String)] = [
            ("ver", "1"),
            ("man", "yes"),
            ("client", "pc"),
            ("keyword", keyword),
        ]
        if durationMillis > 0 {
            query.append(("duration", String(durationMillis)))
        }
        query.append(("hash", hash))
        let data = try await get(base: lyricsBaseURL, path: "search", query: query)
        return try Self.parseCandidates(data)
    }

    private func downloadLRC(id: String, accessKey: String) async throws -> String? {
        let data = try await get(
            base: lyricsBaseURL,
            path: "download",
            query: [
                ("ver", "1"),
                ("client", "pc"),
                ("id", id),
                ("accesskey", accessKey),
                ("fmt", "lrc"),
                ("charset", "utf8"),
            ]
        )
        return try Self.parseDownloadedLRC(data)
    }

    private func get(base: URL, path: String, query: [(String, String)]) async throws -> Data {
        try await checkAllowed()
        try await pacer.acquire()
        try await checkAllowed()
        var components = URLComponents(
            url: base.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = components.url else { throw LyricsProviderError.invalidResponse }
        let response = try await client.send(
            HTTPRequest(
                url: url,
                headers: ["User-Agent": userAgent, "Accept": "application/json"],
                timeout: 10
            )
        )
        guard (200..<300).contains(response.status) else {
            throw LyricsProviderError.server(status: response.status)
        }
        // Re-check opt-out after the network round trip completes so a late
        // response arriving after disabling supplemental sources is dropped.
        try await checkAllowed()
        return response.data
    }

    private static func validateEnvelope(_ root: [String: Any]) throws {
        let errorCode = (root["error_code"] as? NSNumber)?.intValue
            ?? (root["errcode"] as? NSNumber)?.intValue
        if let status = (root["status"] as? NSNumber)?.intValue, status == 0 {
            throw LyricsProviderError.server(status: (errorCode ?? 0) > 0 ? errorCode! : 503)
        }
        if let errorCode, errorCode != 0, errorCode != 200 {
            throw LyricsProviderError.server(status: errorCode)
        }
    }

    static func parseSongs(_ data: Data) throws -> [SongItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LyricsProviderError.invalidResponse
        }
        try validateEnvelope(root)
        guard let container = root["data"] as? [String: Any],
              let list = container["info"] as? [Any] else {
            throw LyricsProviderError.invalidResponse
        }
        return list.compactMap { raw in
            guard let item = raw as? [String: Any],
                  let title = item["songname"] as? String else { return nil }
            let hash = (item["hash"] as? String) ?? ""
            let artist = (item["singername"] as? String) ?? ""
            let album = (item["album_name"] as? String) ?? ""
            let duration = (item["duration"] as? NSNumber)?.doubleValue ?? 0
            return SongItem(
                hash: hash,
                title: title,
                artist: artist,
                album: album,
                duration: duration
            )
        }
    }

    static func parseCandidates(_ data: Data) throws -> [LyricCandidate] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LyricsProviderError.invalidResponse
        }
        try validateEnvelope(root)
        guard let list = root["candidates"] as? [Any] else {
            throw LyricsProviderError.invalidResponse
        }
        return list.compactMap { raw in
            guard let item = raw as? [String: Any],
                  let accesskey = item["accesskey"] as? String,
                  !accesskey.isEmpty else { return nil }
            let id: String
            if let str = item["id"] as? String {
                id = str
            } else if let num = item["id"] as? NSNumber {
                id = num.stringValue
            } else {
                return nil
            }
            let rawDuration = (item["duration"] as? NSNumber)?.doubleValue ?? 0
            // Kugou candidate duration is reported in milliseconds (e.g. 244584);
            // values <= 3600 that already look like seconds are kept as-is.
            let seconds = rawDuration > 3_600 ? rawDuration / 1000 : rawDuration
            return LyricCandidate(
                id: id,
                accessKey: accesskey,
                song: (item["song"] as? String) ?? "",
                singer: (item["singer"] as? String) ?? "",
                durationSeconds: seconds,
                providerScore: (item["score"] as? NSNumber)?.intValue ?? 0
            )
        }
    }

    static func parseDownloadedLRC(_ data: Data) throws -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LyricsProviderError.invalidResponse
        }
        try validateEnvelope(root)
        guard let encoded = root["content"] as? String,
              !encoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        guard let decoded = Data(base64Encoded: encoded, options: [.ignoreUnknownCharacters]),
              let text = String(data: decoded, encoding: .utf8) else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : text
    }
}
