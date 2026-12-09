import Foundation

/// A device Spotify Connect can play on: this Mac, a phone, a speaker.
public struct SpotifyDevice: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// "Computer", "Smartphone", "Speaker", "TV"…
    public var type: String
    public var isActive: Bool
    /// Some devices (some TVs, cars) cannot be controlled through the API.
    public var isRestricted: Bool
    public var volume: Int?

    public init(id: String, name: String, type: String, isActive: Bool, isRestricted: Bool = false, volume: Int? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.isActive = isActive
        self.isRestricted = isRestricted
        self.volume = volume
    }

    /// An SF Symbol for the device type.
    public var symbol: String {
        switch type.lowercased() {
        case "computer": "laptopcomputer"
        case "smartphone": "iphone"
        case "tablet": "ipad"
        case "speaker": "hifispeaker"
        case "tv": "tv"
        case "avr", "stb": "hifispeaker.2"
        case "audiodongle", "castaudio", "castvideo": "airplayaudio"
        case "automobile": "car"
        case "gameconsole": "gamecontroller"
        default: "speaker.wave.2"
        }
    }
}

/// A song or episode waiting in Spotify's queue.
public struct SpotifyQueueItem: Equatable, Hashable, Sendable, Identifiable {
    public var uri: String
    public var title: String
    public var artist: String
    public var duration: TimeInterval?
    public var id: String { uri }

    public init(uri: String, title: String, artist: String, duration: TimeInterval? = nil) {
        self.uri = uri
        self.title = title
        self.artist = artist
        self.duration = duration
    }
}

/// What `GET /me/player` says about the session: the parts AppleScript
/// cannot tell (one-song repeat, where the music comes from, which device).
public struct SpotifyPlaybackState: Equatable, Sendable {
    public var repeatMode: RepeatMode
    public var isShuffling: Bool
    public var device: SpotifyDevice?
    /// `spotify:playlist:…`, `spotify:album:…`, `spotify:artist:…`, or the
    /// user's Liked Songs (`spotify:user:…:collection`).
    public var contextURI: String?
    public var contextType: String?

    public init(repeatMode: RepeatMode, isShuffling: Bool, device: SpotifyDevice? = nil, contextURI: String? = nil, contextType: String? = nil) {
        self.repeatMode = repeatMode
        self.isShuffling = isShuffling
        self.device = device
        self.contextURI = contextURI
        self.contextType = contextType
    }
}

/// Spotify Connect playback through the Web API: repeat one song, move
/// playback to another device, read the queue, start a playlist. Spotify
/// only allows these for Premium accounts; the reading of the song and
/// its position still comes from the local app.
public struct SpotifyPlayer: Sendable {
    /// Reading the session and queue, and changing playback.
    public static let scopes = [
        "user-read-playback-state",
        "user-modify-playback-state",
        "user-read-currently-playing",
    ]

    private let client: HTTPClient

    public init(client: HTTPClient = URLSessionHTTPClient()) {
        self.client = client
    }

    /// `nil` when nothing is playing anywhere (Spotify answers 204).
    public func playbackState(accessToken: String) async throws -> SpotifyPlaybackState? {
        let response = try await client.send(Self.request("GET", path: "me/player", accessToken: accessToken))
        if response.status == 204 { return nil }
        try SpotifyLibrary.checkStatus(response)
        return try Self.parsePlaybackState(response.data)
    }

    public func devices(accessToken: String) async throws -> [SpotifyDevice] {
        let response = try await client.send(Self.request("GET", path: "me/player/devices", accessToken: accessToken))
        try SpotifyLibrary.checkStatus(response)
        return try Self.parseDevices(response.data)
    }

    /// Moves playback to `deviceID` and keeps it playing.
    public func transfer(to deviceID: String, accessToken: String) async throws {
        let body = try? JSONSerialization.data(withJSONObject: ["device_ids": [deviceID], "play": true])
        let response = try await client.send(Self.request("PUT", path: "me/player", accessToken: accessToken, body: body))
        try SpotifyLibrary.checkStatus(response)
    }

    /// Up to `limit` items after the current one.
    public func queue(limit: Int = 20, accessToken: String) async throws -> [SpotifyQueueItem] {
        let response = try await client.send(Self.request("GET", path: "me/player/queue", accessToken: accessToken))
        try SpotifyLibrary.checkStatus(response)
        return Array(try Self.parseQueue(response.data).prefix(limit))
    }

    public func setRepeat(_ mode: RepeatMode, accessToken: String) async throws {
        let response = try await client.send(Self.request("PUT", path: "me/player/repeat", query: [("state", Self.repeatState(mode))], accessToken: accessToken))
        try SpotifyLibrary.checkStatus(response)
    }

    public func setShuffle(_ on: Bool, accessToken: String) async throws {
        let response = try await client.send(Self.request("PUT", path: "me/player/shuffle", query: [("state", on ? "true" : "false")], accessToken: accessToken))
        try SpotifyLibrary.checkStatus(response)
    }

    /// Starts a playlist, album or Liked Songs from the top.
    public func play(contextURI: String, accessToken: String) async throws {
        let body = try? JSONSerialization.data(withJSONObject: ["context_uri": contextURI])
        let response = try await client.send(Self.request("PUT", path: "me/player/play", accessToken: accessToken, body: body))
        try SpotifyLibrary.checkStatus(response)
    }

    /// Plays a specific track silently over the Web API (never bringing the
    /// Spotify desktop window to the foreground). Tries jumping within
    /// `contextURI` first so the rest of the playlist/album continues. When
    /// that is refused (Liked Songs, a song from outside the context) it
    /// plays the track followed by `following`, the songs that were due
    /// after it, so the queue does not end with the one song.
    public func playTrack(
        _ trackURI: String,
        inContext contextURI: String? = nil,
        following: [String] = [],
        accessToken: String
    ) async throws {
        if let contextURI, !contextURI.isEmpty, !contextURI.contains(":collection") {
            let payload: [String: Any] = [
                "context_uri": contextURI,
                "offset": ["uri": trackURI],
            ]
            if let body = try? JSONSerialization.data(withJSONObject: payload),
               let response = try? await client.send(Self.request("PUT", path: "me/player/play", accessToken: accessToken, body: body)),
               (200..<300).contains(response.status) {
                return
            }
        }
        let body = try? JSONSerialization.data(withJSONObject: ["uris": Self.playList(trackURI, following: following)])
        let response = try await client.send(Self.request("PUT", path: "me/player/play", accessToken: accessToken, body: body))
        try SpotifyLibrary.checkStatus(response)
    }

    /// The track, then what follows it: songs and episodes only, each once.
    static func playList(_ trackURI: String, following: [String], limit: Int = 50) -> [String] {
        var seen: Set<String> = [trackURI]
        let rest = following.filter { uri in
            (uri.hasPrefix("spotify:track:") || uri.hasPrefix("spotify:episode:")) && seen.insert(uri).inserted
        }
        return Array(([trackURI] + rest).prefix(limit))
    }

    /// Liked Songs as a context to play.
    public static func likedSongsURI(userID: String) -> String {
        "spotify:user:\(userID):collection"
    }

    // MARK: Requests and parsing

    static func repeatState(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: "off"
        case .all: "context"
        case .one: "track"
        }
    }

    static func request(
        _ method: String,
        path: String,
        query: [(String, String)] = [],
        accessToken: String,
        body: Data? = nil
    ) -> HTTPRequest {
        var components = URLComponents(url: SpotifyLibrary.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        var headers = ["authorization": "Bearer \(accessToken)"]
        if body != nil { headers["content-type"] = "application/json" }
        return HTTPRequest(url: components.url!, method: method, headers: headers, body: body)
    }

    static func parsePlaybackState(_ data: Data) throws -> SpotifyPlaybackState {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyError.invalidResponse
        }
        let repeatMode: RepeatMode
        switch object["repeat_state"] as? String {
        case "track": repeatMode = .one
        case "context": repeatMode = .all
        default: repeatMode = .off
        }
        let context = object["context"] as? [String: Any]
        return SpotifyPlaybackState(
            repeatMode: repeatMode,
            isShuffling: object["shuffle_state"] as? Bool ?? false,
            device: (object["device"] as? [String: Any]).flatMap(parseDevice),
            contextURI: context?["uri"] as? String,
            contextType: context?["type"] as? String
        )
    }

    static func parseDevices(_ data: Data) throws -> [SpotifyDevice] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["devices"] as? [Any] else {
            throw SpotifyError.invalidResponse
        }
        return list.compactMap { ($0 as? [String: Any]).flatMap(parseDevice) }
    }

    static func parseDevice(_ device: [String: Any]) -> SpotifyDevice? {
        // A device without an id cannot be picked.
        guard let id = device["id"] as? String, !id.isEmpty else { return nil }
        return SpotifyDevice(
            id: id,
            name: device["name"] as? String ?? "",
            type: device["type"] as? String ?? "",
            isActive: device["is_active"] as? Bool ?? false,
            isRestricted: device["is_restricted"] as? Bool ?? false,
            volume: device["volume_percent"] as? Int
        )
    }

    static func parseQueue(_ data: Data) throws -> [SpotifyQueueItem] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["queue"] as? [Any] else {
            throw SpotifyError.invalidResponse
        }
        return list.compactMap { entry in
            guard let item = entry as? [String: Any],
                  let uri = item["uri"] as? String,
                  let name = item["name"] as? String else { return nil }
            let artists = (item["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            // Podcast episodes name their show instead of artists.
            let show = (item["show"] as? [String: Any])?["name"] as? String
            let milliseconds = (item["duration_ms"] as? NSNumber)?.doubleValue
            return SpotifyQueueItem(
                uri: uri,
                title: name,
                artist: artists.isEmpty ? (show ?? "") : artists.joined(separator: ", "),
                duration: milliseconds.map { $0 / 1000 }
            )
        }
    }
}
