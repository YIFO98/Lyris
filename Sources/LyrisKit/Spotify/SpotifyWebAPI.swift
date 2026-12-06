import Foundation

/// Spotify sign-in with Authorization Code + PKCE, for a Client ID the user
/// creates in the Spotify Developer Dashboard. No client secret is involved.
///
/// Used only for library actions (saving songs). Playback position keeps
/// coming from the local Spotify app, so signing in never affects sync.
public enum SpotifyAuth {
    public static let authorizeEndpoint = URL(string: "https://accounts.spotify.com/authorize")!
    public static let tokenEndpoint = URL(string: "https://accounts.spotify.com/api/token")!
    public static let callbackPort: UInt16 = 43821
    public static let callbackPath = "/callback"
    /// Must be added, character for character, to the app's Redirect URIs.
    public static let redirectURI = "http://127.0.0.1:\(callbackPort)\(callbackPath)"
    public static let scopes = ["user-library-read", "user-library-modify"]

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

    /// Reads the browser's request to the callback address.
    public static func parseCallback(requestLine: String) -> SpotifyCallback {
        // "GET /callback?code=…&state=… HTTP/1.1"
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2,
              let components = URLComponents(string: "http://127.0.0.1" + parts[1]),
              components.path == callbackPath else {
            return .other
        }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            return .failure(error: error, state: value("state"))
        }
        guard let code = value("code") else { return .other }
        return .success(code: code, state: value("state"))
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
