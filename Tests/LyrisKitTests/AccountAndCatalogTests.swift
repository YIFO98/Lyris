import Foundation
import XCTest
@testable import LyrisKit

private final class StubHTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private let status: Int
    private let data: Data
    private var _requests: [HTTPRequest] = []

    init(status: Int = 200, body: String) {
        self.status = status
        data = Data(body.utf8)
    }

    var requests: [HTTPRequest] { lock.withLock { _requests } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { _requests.append(request) }
        return HTTPResponse(status: status, data: data)
    }
}

final class ModelCatalogTests: XCTestCase {
    func testCompatibleListStripsPrefixAndKeepsTextModels() async throws {
        let client = StubHTTPClient(body: """
        {"object":"list","data":[
          {"id":"models/gemini-3.8-flash"},{"id":"models/text-embedding-005"},
          {"id":"deepseek-flash"},{"id":"qwen-plus"},{"id":"qwen-vl-max"},{"id":"qwen-plus"},
          {"id":"tts-1"},{"id":"gemini-3-pro-image"}
        ]}
        """)
        let models = try await ModelCatalog.compatibleModels(apiKey: " k ", baseURL: "https://api.example.com/v1/", client: client)
        XCTAssertEqual(models, ["deepseek-flash", "gemini-3.8-flash", "qwen-plus"])
        let request = try XCTUnwrap(client.requests.first)
        XCTAssertEqual(request.url.absoluteString, "https://api.example.com/v1/models")
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.headers["authorization"], "Bearer k")
    }

    func testAnthropicListSendsVersionHeader() async throws {
        let client = StubHTTPClient(body: #"{"data":[{"id":"claude-opus-5-5","type":"model"},{"id":"claude-haiku-5-5","type":"model"}],"has_more":false}"#)
        let models = try await ModelCatalog.anthropicModels(apiKey: "k", client: client)
        XCTAssertEqual(models, ["claude-haiku-5-5", "claude-opus-5-5"])
        XCTAssertEqual(client.requests.first?.headers["x-api-key"], "k")
        XCTAssertEqual(client.requests.first?.headers["anthropic-version"], AnthropicTranslator.apiVersion)
    }

    func testBadKeyIsUnauthorized() async {
        let client = StubHTTPClient(status: 401, body: #"{"error":{"message":"bad key"}}"#)
        do {
            _ = try await ModelCatalog.compatibleModels(apiKey: "k", baseURL: "https://api.deepseek.com", client: client)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? TranslationError, .unauthorized)
        }
    }

    func testMissingEndpointReportsStatus() async {
        let client = StubHTTPClient(status: 404, body: "not found")
        do {
            _ = try await ModelCatalog.compatibleModels(apiKey: "k", baseURL: "https://example.com/v1", client: client)
            XCTFail("expected an error")
        } catch TranslationError.server(let status, _) {
            XCTAssertEqual(status, 404)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testEmptyKeyFailsWithoutRequest() async {
        let client = StubHTTPClient(body: "{}")
        do {
            _ = try await ModelCatalog.compatibleModels(apiKey: "  ", baseURL: "https://example.com", client: client)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? TranslationError, .missingAPIKey)
            XCTAssertTrue(client.requests.isEmpty)
        }
    }
}

final class TranslationTargetTests: XCTestCase {
    func testDefaultIsSimplifiedChinese() {
        XCTAssertEqual(TranslationTarget.defaultCode, "zh-Hans")
        XCTAssertEqual(TranslationTarget.named("zh-Hans").nativeName, "简体中文")
    }

    func testSameLanguageSkipsTranslation() {
        XCTAssertTrue(TranslationTarget.isSameLanguage("zh-Hant", as: "zh-Hans"))
        XCTAssertTrue(TranslationTarget.isSameLanguage("en", as: "en"))
        XCTAssertTrue(TranslationTarget.isSameLanguage("en-US", as: "en"))
        XCTAssertFalse(TranslationTarget.isSameLanguage("en", as: "zh-Hans"))
        XCTAssertFalse(TranslationTarget.isSameLanguage("zh-Hans", as: "en"))
        XCTAssertFalse(TranslationTarget.isSameLanguage(nil, as: "zh-Hans"))
    }

    func testEveryTargetHasAnEnglishNameForThePrompt() {
        for target in TranslationTarget.all {
            XCTAssertNotEqual(LanguageName.english(for: target.code), target.code)
        }
    }
}

final class SpotifyAuthTests: XCTestCase {
    func testAuthorizationURLCarriesPKCEAndScopes() throws {
        let url = SpotifyAuth.authorizationURL(clientID: "abc", codeChallenge: "challenge", state: "xyz")
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        XCTAssertEqual(url.host, "accounts.spotify.com")
        XCTAssertEqual(value("client_id"), "abc")
        XCTAssertEqual(value("response_type"), "code")
        XCTAssertEqual(value("redirect_uri"), "http://127.0.0.1:43821/callback")
        XCTAssertEqual(value("code_challenge_method"), "S256")
        XCTAssertEqual(value("code_challenge"), "challenge")
        XCTAssertEqual(value("state"), "xyz")
        XCTAssertEqual(value("scope"), "user-library-read user-library-modify playlist-read-private playlist-read-collaborative playlist-modify-private playlist-modify-public user-read-playback-state user-modify-playback-state user-read-currently-playing")
    }

    func testBase64URLHasNoPaddingOrUnsafeCharacters() {
        let encoded = SpotifyAuth.base64URL(Data([0xfb, 0xff, 0xfe, 0x01]))
        XCTAssertEqual(encoded, "-__-AQ")
    }

    func testTokenRequestIsFormEncoded() throws {
        let request = SpotifyAuth.tokenRequest(code: "c/1", codeVerifier: "v", clientID: "id")
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url, SpotifyAuth.tokenEndpoint)
        XCTAssertEqual(request.headers["content-type"], "application/x-www-form-urlencoded")
        let body = String(decoding: try XCTUnwrap(request.body), as: UTF8.self)
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertTrue(body.contains("code=c%2F1"))
        XCTAssertTrue(body.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A43821%2Fcallback"))
        XCTAssertTrue(body.contains("code_verifier=v"))
        XCTAssertFalse(body.contains("client_secret"))
    }

    func testRefreshKeepsPreviousTokenWhenNoneReturned() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let data = Data(#"{"access_token":"new","token_type":"Bearer","expires_in":3600,"scope":"user-library-read"}"#.utf8)
        let tokens = try SpotifyAuth.parseTokens(data, previousRefreshToken: "old-refresh", now: now)
        XCTAssertEqual(tokens.accessToken, "new")
        XCTAssertEqual(tokens.refreshToken, "old-refresh")
        XCTAssertEqual(tokens.expiresAt, now.addingTimeInterval(3600))
        XCTAssertTrue(tokens.isFresh(at: now))
        XCTAssertFalse(tokens.isFresh(at: now.addingTimeInterval(3560)))
    }

    func testRevokedRefreshTokenMeansSignInAgain() {
        let data = Data(#"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#.utf8)
        XCTAssertThrowsError(try SpotifyAuth.parseTokens(data, previousRefreshToken: "r")) { error in
            XCTAssertEqual(error as? SpotifyError, .signInExpired)
        }
    }

    func testCallbackParsing() {
        XCTAssertEqual(
            SpotifyAuth.parseCallback(requestLine: "GET /callback?code=AQB&state=s1 HTTP/1.1"),
            .success(code: "AQB", state: "s1")
        )
        XCTAssertEqual(
            SpotifyAuth.parseCallback(requestLine: "GET /callback?error=access_denied&state=s1 HTTP/1.1"),
            .failure(error: "access_denied", state: "s1")
        )
        XCTAssertEqual(SpotifyAuth.parseCallback(requestLine: "GET /favicon.ico HTTP/1.1"), .other)
        XCTAssertEqual(SpotifyAuth.parseCallback(requestLine: ""), .other)
    }

    func testCallbackThroughProxyAndPastedAddress() {
        XCTAssertEqual(
            SpotifyAuth.parseCallback(requestLine: "GET http://127.0.0.1:43821/callback?code=AQB&state=s1 HTTP/1.1"),
            .success(code: "AQB", state: "s1")
        )
        XCTAssertEqual(
            SpotifyAuth.parseCallback(address: "  http://127.0.0.1:43821/callback?code=AQB&state=s1\n"),
            .success(code: "AQB", state: "s1")
        )
        // Safari can copy the address without the scheme.
        XCTAssertEqual(
            SpotifyAuth.parseCallback(address: "127.0.0.1:43821/callback?error=access_denied&state=s1"),
            .failure(error: "access_denied", state: "s1")
        )
        XCTAssertEqual(SpotifyAuth.parseCallback(address: "https://evil.example/callback?code=AQB"), .other)
        XCTAssertEqual(SpotifyAuth.parseCallback(address: "http://127.0.0.1:43821/callback?code="), .other)
        XCTAssertEqual(SpotifyAuth.parseCallback(address: "随便一段字"), .other)
    }

    func testDescribesStrayRequestsWithoutTheirQuery() {
        XCTAssertEqual(SpotifyAuth.describeRequest(Data()), "空连接")
        XCTAssertEqual(SpotifyAuth.describeRequest(Data([0x16, 0x03, 0x01])), "https")
        XCTAssertEqual(
            SpotifyAuth.describeRequest(Data("GET /favicon.ico?x=1 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)),
            "GET /favicon.ico"
        )
        XCTAssertEqual(SpotifyAuth.describeRequest(Data("garbage".utf8)), "看不懂的请求")
    }
}

final class SpotifyLibraryTests: XCTestCase {
    private let uri = "spotify:track:7a3LWj5xSFhFRYmztS8wgK"

    func testOnlyTracksCanBeSaved() {
        XCTAssertTrue(SpotifyLibrary.canSave(uri: uri))
        XCTAssertFalse(SpotifyLibrary.canSave(uri: "spotify:episode:123"))
        XCTAssertFalse(SpotifyLibrary.canSave(uri: "spotify:track:"))
        XCTAssertFalse(SpotifyLibrary.canSave(uri: "local:Artist:Title"))
    }

    func testContainsReadsFirstBoolean() async throws {
        let client = StubHTTPClient(body: "[true]")
        let saved = try await SpotifyLibrary(client: client).isSaved(uri: uri, accessToken: "t")
        XCTAssertTrue(saved)
        let request = try XCTUnwrap(client.requests.first)
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(
            request.url.absoluteString,
            "https://api.spotify.com/v1/me/library/contains?uris=spotify%3Atrack%3A7a3LWj5xSFhFRYmztS8wgK"
        )
        XCTAssertEqual(request.headers["authorization"], "Bearer t")
    }

    func testSaveAndRemoveUseLibraryEndpoint() async throws {
        let client = StubHTTPClient(body: "")
        let library = SpotifyLibrary(client: client)
        try await library.setSaved(true, uri: uri, accessToken: "t")
        try await library.setSaved(false, uri: uri, accessToken: "t")
        XCTAssertEqual(client.requests.map(\.method), ["PUT", "DELETE"])
        XCTAssertTrue(client.requests.allSatisfy { $0.url.path == "/v1/me/library" })
    }

    func testForbiddenCarriesMessage() async {
        let client = StubHTTPClient(status: 403, body: #"{"error":{"status":403,"message":"Insufficient client scope"}}"#)
        do {
            try await SpotifyLibrary(client: client).setSaved(true, uri: uri, accessToken: "t")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SpotifyError, .forbidden("Insufficient client scope"))
        }
    }
}
