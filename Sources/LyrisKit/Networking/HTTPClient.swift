import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPResponse: Sendable {
    public var status: Int
    public var data: Data

    public init(status: Int, data: Data) {
        self.status = status
        self.data = data
    }
}

public struct HTTPRequest: Sendable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    public var timeout: TimeInterval

    public init(
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 15
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public protocol HTTPClient: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

public struct URLSessionHTTPClient: HTTPClient {
    private static let sessionDelegate = IsolatedRedirectDelegate()

    /// Dedicated ephemeral session with cookies, disk/memory caches, and
    /// credential storage disabled so third-party queries stay stateless and
    /// never echo or persist cookies across requests.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: sessionDelegate, delegateQueue: nil)
    }()

    public init() {}

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        urlRequest.httpShouldHandleCookies = false
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        for (field, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = Self.session.dataTask(with: urlRequest) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    continuation.resume(returning: HTTPResponse(status: status, data: data ?? Data()))
                }
                box.set(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// Prevents HTTPS->HTTP protocol downgrades, strips cookies unconditionally,
/// and refuses cross-origin redirects (scheme, host, or effective port change)
/// for requests carrying authentication headers or request bodies. Public
/// read-only GET/HEAD requests without credentials may follow cross-origin
/// redirects with sensitive headers and body stripped.
private final class IsolatedRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private struct Origin: Equatable {
        var scheme: String
        var host: String
        var port: Int

        init?(_ url: URL?) {
            guard let url,
                  let scheme = url.scheme?.lowercased(),
                  let host = url.host?.lowercased(),
                  !scheme.isEmpty,
                  !host.isEmpty else {
                return nil
            }
            let effectivePort: Int
            if let explicit = url.port {
                effectivePort = explicit
            } else if scheme == "https" {
                effectivePort = 443
            } else if scheme == "http" {
                effectivePort = 80
            } else {
                return nil
            }
            self.scheme = scheme
            self.host = host
            self.port = effectivePort
        }
    }

    private static let readOnlyMethods: Set<String> = ["GET", "HEAD"]

    private static func isSensitiveHeaderName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower == "authorization" || lower == "proxy-authorization" || lower == "cookie" {
            return true
        }
        return lower.contains("api-key")
            || lower.contains("apikey")
            || lower.contains("token")
            || lower.contains("secret")
            || lower.contains("auth")
    }

    private static func hasSensitivePayload(_ request: URLRequest?) -> Bool {
        guard let request else { return false }
        let method = (request.httpMethod ?? "GET").uppercased()
        if !readOnlyMethods.contains(method) {
            return true
        }
        if let body = request.httpBody, !body.isEmpty {
            return true
        }
        if request.httpBodyStream != nil {
            return true
        }
        if let headers = request.allHTTPHeaderFields {
            for (field, value) in headers where !value.isEmpty && isSensitiveHeaderName(field) {
                return true
            }
        }
        return false
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let originalURL = task.originalRequest?.url ?? response.url
        let originalScheme = originalURL?.scheme?.lowercased()
        let nextScheme = request.url?.scheme?.lowercased()
        if originalScheme == "https", nextScheme != "https" {
            completionHandler(nil)
            return
        }
        guard let originalOrigin = Origin(originalURL),
              let nextOrigin = Origin(request.url) else {
            completionHandler(nil)
            return
        }
        let sameOrigin = (originalOrigin == nextOrigin)
        // These queries carry listening metadata or the listener's typed
        // search, even when they have no sensitive headers. Image downloads
        // use ArtworkLoader's separate CDN policy.
        if originalOrigin.host == "itunes.apple.com" || originalOrigin.host == "lrclib.net" {
            guard sameOrigin, request.url?.user == nil, request.url?.password == nil else {
                completionHandler(nil)
                return
            }
        }
        if !sameOrigin {
            let sensitive = Self.hasSensitivePayload(task.originalRequest)
                || Self.hasSensitivePayload(task.currentRequest)
                || Self.hasSensitivePayload(request)
            if sensitive {
                completionHandler(nil)
                return
            }
        }
        var sanitized = request
        sanitized.httpShouldHandleCookies = false
        sanitized.cachePolicy = .reloadIgnoringLocalCacheData
        sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        if sameOrigin {
            // URLSession strips standard `Authorization` on HTTP 307 redirects
            // by default; restore it ONLY when scheme, host, and effective port
            // are strictly identical (never across origins).
            if sanitized.value(forHTTPHeaderField: "Authorization") == nil,
               let originalAuth = task.originalRequest?.value(forHTTPHeaderField: "Authorization"),
               !originalAuth.isEmpty {
                sanitized.setValue(originalAuth, forHTTPHeaderField: "Authorization")
            }
        } else {
            if let fields = sanitized.allHTTPHeaderFields {
                for field in fields.keys where Self.isSensitiveHeaderName(field) {
                    sanitized.setValue(nil, forHTTPHeaderField: field)
                }
            }
            sanitized.httpBody = nil
            sanitized.httpBodyStream = nil
        }
        completionHandler(sanitized)
    }
}

/// Lets the cancellation handler reach the data task created inside the
/// continuation.
private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false

    func set(_ task: URLSessionDataTask) {
        lock.lock()
        self.task = task
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel { task.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }
}
