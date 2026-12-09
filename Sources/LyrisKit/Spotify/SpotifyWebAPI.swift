import Foundation

/// Spotify sign-in with Authorization Code + PKCE, for a Client ID the user
/// creates in the Spotify Developer Dashboard. No client secret is involved.
///
/// Used for the library, playlists and Spotify Connect controls. Playback
/// position keeps coming from the local app, so signing in never affects
/// sync.
public enum SpotifyAuth {
    public static let authorizeEndpoint = URL(string: "https://accounts.spotify.com/authorize")!
    public static let tokenEndpoint = URL(string: "https://accounts.spotify.com/api/token")!
    public static let callbackPort: UInt16 = 43821
    public static let callbackPath = "/callback"
    /// Must be added, character for character, to the app's Redirect URIs.
    public static let redirectURI = "http://127.0.0.1:\(callbackPort)\(callbackPath)"
    public static let libraryScopes = ["user-library-read", "user-library-modify"]
    /// Listing the user's playlists and adding the current song to one.
    public static let playlistScopes = [
        "playlist-read-private",
        "playlist-read-collaborative",
        "playlist-modify-private",
        "playlist-modify-public",
    ]
    /// Round 7: shuffle, one-song repeat, devices, the queue, playing a
    /// playlist. A new permission, so earlier sign-ins sign in once more.
    public static let playbackScopes = SpotifyPlayer.scopes
    public static let scopes = libraryScopes + playlistScopes + playbackScopes

    /// True when a token's `scope` covers playlists. Sign-ins from before
    /// round 6 only asked for the library and must sign in again.
    public static func grantsPlaylists(scope: String) -> Bool {
        grants(playlistScopes, in: scope)
    }

    /// True when a token's `scope` covers Spotify Connect playback.
    public static func grantsPlayback(scope: String) -> Bool {
        grants(playbackScopes, in: scope)
    }

    private static func grants(_ wanted: [String], in scope: String) -> Bool {
        let granted = Set(scope.split(separator: " ").map(String.init))
        return Set(wanted).isSubset(of: granted)
    }

    public static func authorizationURL(clientID: String, codeChallenge: String, state: String) -> URL {
        var components = URLComponents(url: authorizeEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
        ]
        return components.url!
    }

    /// Base64url without padding, as PKCE requires.
    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func tokenRequest(code: String, codeVerifier: String, clientID: String) -> HTTPRequest {
        formRequest([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("client_id", clientID),
            ("code_verifier", codeVerifier),
        ])
    }

    public static func refreshRequest(refreshToken: String, clientID: String) -> HTTPRequest {
        formRequest([
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", clientID),
        ])
    }

    /// Reads a token response. A refresh may omit `refresh_token`; then the
    /// previous one stays valid and is kept.
    public static func parseTokens(_ data: Data, previousRefreshToken: String? = nil, now: Date = Date()) throws -> SpotifyTokens {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyError.invalidResponse
        }
        if let error = object["error"] as? String {
            if error == "invalid_grant" { throw SpotifyError.signInExpired }
            throw SpotifyError.denied(object["error_description"] as? String ?? error)
        }
        guard let access = object["access_token"] as? String,
              let refresh = (object["refresh_token"] as? String) ?? previousRefreshToken else {
            throw SpotifyError.invalidResponse
        }
        let lifetime = (object["expires_in"] as? Double) ?? (object["expires_in"] as? Int).map(Double.init) ?? 3600
        return SpotifyTokens(
            accessToken: access,
            refreshToken: refresh,
            expiresAt: now.addingTimeInterval(lifetime),
            scope: object["scope"] as? String ?? ""
        )
    }

    /// Reads the browser's request to the callback address. Takes the
    /// usual `GET /callback?… HTTP/1.1` and the absolute form a proxy can
    /// pass on (`GET http://127.0.0.1:43821/callback?… HTTP/1.1`).
    public static func parseCallback(requestLine: String) -> SpotifyCallback {
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return .other }
        let target = String(parts[1])
        return parseCallback(address: target.hasPrefix("/") ? "http://127.0.0.1" + target : target)
    }

    /// Reads the callback address as copied from the browser's address bar,
    /// for when the browser never reached Lyris.
    public static func parseCallback(address: String) -> SpotifyCallback {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "http://" + text }
        guard let components = URLComponents(string: text),
              components.path == callbackPath,
              let host = components.host?.lowercased(),
              ["127.0.0.1", "localhost", "[::1]", "::1"].contains(host) else {
            return .other
        }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            return .failure(error: error, state: value("state"))
        }
        guard let code = value("code"), !code.isEmpty else { return .other }
        return .success(code: code, state: value("state"))
    }

    /// A short, code-free description of a request that was not the
    /// callback, for the sign-in error: "https", "空连接" or its method and
    /// path without the query.
    public static func describeRequest(_ data: Data) -> String {
        guard let first = data.first else { return tr("空连接", "empty connection") }
        // A TLS ClientHello starts with 0x16: the browser tried https.
        if first == 0x16 { return "https" }
        let line = String(decoding: data.prefix(512), as: UTF8.self)
            .components(separatedBy: "\r\n").first ?? ""
        let parts = line.split(separator: " ")
        guard parts.count >= 2 else { return tr("看不懂的请求", "unreadable request") }
        let target = parts[1].split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
        return "\(parts[0]) \(target.prefix(80))"
    }

    private static func formRequest(_ fields: [(String, String)]) -> HTTPRequest {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = fields
            .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.1)" }
            .joined(separator: "&")
        return HTTPRequest(
            url: tokenEndpoint,
            method: "POST",
            headers: ["content-type": "application/x-www-form-urlencoded"],
            body: Data(body.utf8)
        )
    }
}

public enum SpotifyCallback: Equatable, Sendable {
    case success(code: String, state: String?)
    case failure(error: String, state: String?)
    /// Not the callback, for example a favicon request.
    case other
}

public struct SpotifyTokens: Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date
    public var scope: String

    public init(accessToken: String, refreshToken: String, expiresAt: Date, scope: String) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scope = scope
    }

    /// Refresh a minute early so a request never races the expiry.
    public func isFresh(at now: Date = Date()) -> Bool {
        expiresAt.timeIntervalSince(now) > 60
    }
}

public enum SpotifyError: Error, Equatable, Sendable {
    case notSignedIn
    /// The refresh token was revoked or is past its six months.
    case signInExpired
    case denied(String)
    case unauthorized
    /// Usually a Development Mode app whose owner has no Premium, or a user
    /// who is not on the app's user list.
    case forbidden(String)
    case rateLimited
    case server(status: Int, message: String)
    case invalidResponse
}

/// Saved songs ("Liked Songs") through the library endpoints introduced in
/// February 2026, which take Spotify URIs.
public struct SpotifyLibrary: Sendable {
    public static let baseURL = URL(string: "https://api.spotify.com/v1")!

    private let client: HTTPClient

    public init(client: HTTPClient = URLSessionHTTPClient()) {
        self.client = client
    }

    /// Only tracks can be saved from Lyris; episodes and ads cannot.
    public static func canSave(uri: String) -> Bool {
        uri.hasPrefix("spotify:track:") && uri.count > "spotify:track:".count
    }

    public func isSaved(uri: String, accessToken: String) async throws -> Bool {
        let response = try await client.send(Self.request("GET", path: "me/library/contains", uri: uri, accessToken: accessToken))
        try Self.checkStatus(response)
        guard let values = try? JSONSerialization.jsonObject(with: response.data) as? [Bool], let first = values.first else {
            throw SpotifyError.invalidResponse
        }
        return first
    }

    /// Spotify's limit for one `contains` request.
    public static let containsLimit = 40

    /// Which of `uris` are in Liked Songs. Anything that cannot be saved
    /// (episodes, local files) is left out of the answer.
    public func savedStates(uris: [String], accessToken: String) async throws -> [String: Bool] {
        var seen = Set<String>()
        let wanted = uris.filter { Self.canSave(uri: $0) && seen.insert($0).inserted }
        var states: [String: Bool] = [:]
        var start = 0
        while start < wanted.count {
            let chunk = Array(wanted[start..<min(start + Self.containsLimit, wanted.count)])
            start += chunk.count
            let response = try await client.send(Self.request("GET", path: "me/library/contains", uri: chunk.joined(separator: ","), accessToken: accessToken))
            try Self.checkStatus(response)
            guard let values = try? JSONSerialization.jsonObject(with: response.data) as? [Bool], values.count == chunk.count else {
                throw SpotifyError.invalidResponse
            }
            for (uri, saved) in zip(chunk, values) { states[uri] = saved }
        }
        return states
    }

    public func setSaved(_ saved: Bool, uri: String, accessToken: String) async throws {
        let response = try await client.send(Self.request(saved ? "PUT" : "DELETE", path: "me/library", uri: uri, accessToken: accessToken))
        try Self.checkStatus(response)
    }

    static func request(_ method: String, path: String, uri: String, accessToken: String) -> HTTPRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "uris", value: uri)]
        // URLComponents leaves ":" alone; Spotify's examples encode it.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: ":", with: "%3A")
        return HTTPRequest(
            url: components.url!,
            method: method,
            headers: ["authorization": "Bearer \(accessToken)"]
        )
    }

    static func checkStatus(_ response: HTTPResponse) throws {
        guard !(200..<300).contains(response.status) else { return }
        let message = errorMessage(in: response.data)
        switch response.status {
        case 401: throw SpotifyError.unauthorized
        case 403: throw SpotifyError.forbidden(message)
        case 429: throw SpotifyError.rateLimited
        default: throw SpotifyError.server(status: response.status, message: message)
        }
    }

    static func errorMessage(in data: Data) -> String {
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let error = object?["error"] as? [String: Any], let message = error["message"] as? String {
            return message
        }
        return String(decoding: data.prefix(200), as: UTF8.self)
    }
}

/// A playlist the current song can be added to.
public struct SpotifyPlaylist: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var ownerID: String
    public var isCollaborative: Bool
    public var itemCount: Int?

    public init(id: String, name: String, ownerID: String, isCollaborative: Bool = false, itemCount: Int? = nil) {
        self.id = id
        self.name = name
        self.ownerID = ownerID
        self.isCollaborative = isCollaborative
        self.itemCount = itemCount
    }
}

/// The user's playlists, read with `GET /me/playlists`, and adding a song
/// with `POST /playlists/{id}/items` (the February 2026 name of the old
/// `/tracks` endpoint).
public struct SpotifyPlaylists: Sendable {
    /// Pages of 50; enough for anyone's own playlists without endless paging.
    public static let pageSize = 50
    public static let maxPages = 6

    private let client: HTTPClient

    public init(client: HTTPClient = URLSessionHTTPClient()) {
        self.client = client
    }

    public func currentUserID(accessToken: String) async throws -> String {
        let request = HTTPRequest(
            url: SpotifyLibrary.baseURL.appendingPathComponent("me"),
            headers: ["authorization": "Bearer \(accessToken)"]
        )
        let response = try await client.send(request)
        try SpotifyLibrary.checkStatus(response)
        guard let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let id = object["id"] as? String else {
            throw SpotifyError.invalidResponse
        }
        return id
    }

    /// Playlists the user owns or collaborates on, in Spotify's order.
    public func editablePlaylists(accessToken: String) async throws -> [SpotifyPlaylist] {
        let library = try await allPlaylists(accessToken: accessToken)
        return Self.editable(library.playlists, userID: library.userID)
    }

    /// Every playlist in the user's library, followed ones too (they can be
    /// played, not added to), and the user's id.
    public func allPlaylists(accessToken: String) async throws -> (userID: String, playlists: [SpotifyPlaylist]) {
        let userID = try await currentUserID(accessToken: accessToken)
        var all: [SpotifyPlaylist] = []
        for page in 0..<Self.maxPages {
            var components = URLComponents(url: SpotifyLibrary.baseURL.appendingPathComponent("me/playlists"), resolvingAgainstBaseURL: false)!
            components.queryItems = [
                URLQueryItem(name: "limit", value: String(Self.pageSize)),
                URLQueryItem(name: "offset", value: String(page * Self.pageSize)),
            ]
            let response = try await client.send(HTTPRequest(url: components.url!, headers: ["authorization": "Bearer \(accessToken)"]))
            try SpotifyLibrary.checkStatus(response)
            let parsed = try Self.parsePage(response.data)
            all += parsed.playlists
            if !parsed.hasMore { break }
        }
        return (userID, all)
    }

    public static func editable(_ playlists: [SpotifyPlaylist], userID: String) -> [SpotifyPlaylist] {
        playlists.filter { $0.ownerID == userID || $0.isCollaborative }
    }

    static func parsePage(_ data: Data) throws -> (playlists: [SpotifyPlaylist], hasMore: Bool) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["items"] as? [Any] else {
            throw SpotifyError.invalidResponse
        }
        let playlists = items.compactMap { item -> SpotifyPlaylist? in
            guard let playlist = item as? [String: Any],
                  let id = playlist["id"] as? String,
                  let name = playlist["name"] as? String else { return nil }
            let owner = (playlist["owner"] as? [String: Any])?["id"] as? String ?? ""
            // "items" since February 2026, "tracks" before.
            let contents = (playlist["items"] as? [String: Any]) ?? (playlist["tracks"] as? [String: Any])
            return SpotifyPlaylist(
                id: id,
                name: name,
                ownerID: owner,
                isCollaborative: playlist["collaborative"] as? Bool ?? false,
                itemCount: contents?["total"] as? Int
            )
        }
        let hasMore = !(object["next"] is NSNull) && object["next"] != nil
        return (playlists, hasMore)
    }

    /// Appends `uri` to the playlist. Falls back to the old `/tracks` path
    /// if Spotify does not take `/items` for this app.
    public func add(uri: String, to playlistID: String, accessToken: String) async throws {
        var lastError: Error = SpotifyError.invalidResponse
        for path in ["items", "tracks"] {
            let response = try await client.send(Self.addRequest(uri: uri, playlistID: playlistID, path: path, accessToken: accessToken))
            do {
                try SpotifyLibrary.checkStatus(response)
                return
            } catch SpotifyError.server(let status, let message) where status == 404 || status == 405 {
                lastError = SpotifyError.server(status: status, message: message)
                continue
            }
        }
        throw lastError
    }

    static func addRequest(uri: String, playlistID: String, path: String, accessToken: String) -> HTTPRequest {
        let body = try? JSONSerialization.data(withJSONObject: ["uris": [uri]])
        return HTTPRequest(
            url: SpotifyLibrary.baseURL.appendingPathComponent("playlists/\(playlistID)/\(path)"),
            method: "POST",
            headers: ["authorization": "Bearer \(accessToken)", "content-type": "application/json"],
            body: body
        )
    }
}
