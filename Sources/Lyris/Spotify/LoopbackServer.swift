import Foundation
import LyrisKit
import Network

/// Receives the browser's redirect after Spotify sign-in on
/// `http://127.0.0.1:<port>/callback`, answers with a short page, and hands
/// the code back. Listens on the loopback address only, and only while a
/// sign-in is in progress.
///
/// When the browser never gets here (a proxy, an https-only setting), the
/// address it was sent to can be pasted in instead; see `deliver`.
final class LoopbackServer: @unchecked Sendable {
    enum Failure: Error {
        /// The port could not be opened; the system's reason.
        case portUnavailable(String)
        /// No callback in time; what did arrive, for the message.
        case timedOut(String)
    }

    private let port: UInt16
    private let queue = DispatchQueue(label: "com.dyifoo.lyris.spotify-callback")
    private let lock = NSLock()
    private var listener: NWListener?
    private var continuation: CheckedContinuation<SpotifyCallback, Error>?
    private var result: Result<SpotifyCallback, Error>?
    private var connections = 0
    private var strayRequests: [String] = []

    init(port: UInt16) {
        self.port = port
    }

    /// Opens the port and returns once it accepts connections, so the
    /// browser is never sent to a closed port.
    func start() async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw Failure.portUnavailable(tr("端口号不对", "Invalid port number")) }
        let parameters = NWParameters.tcp
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        let listener = try NWListener(using: parameters)
        lock.withLock { self.listener = listener }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        try await withCheckedThrowingContinuation { (started: CheckedContinuation<Void, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    once.run { started.resume() }
                case .waiting(let error), .failed(let error):
                    // Waiting means the port is taken; it would never open.
                    let failure = Failure.portUnavailable(error.localizedDescription)
                    once.run { started.resume(throwing: failure) }
                    self?.finish(.failure(failure))
                case .cancelled:
                    once.run { started.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) {
                once.run { started.resume(throwing: Failure.portUnavailable(tr("5 秒内没能打开", "did not open within 5 seconds"))) }
            }
        }
    }

    func stop() {
        let listener = lock.withLock { () -> NWListener? in
            let current = self.listener
            self.listener = nil
            return current
        }
        listener?.cancel()
    }

    /// The callback read from a pasted address.
    func deliver(_ callback: SpotifyCallback) {
        guard callback != .other else { return }
        finish(.success(callback))
    }

    /// Waits for the redirect. Throws `timedOut` after `timeout` seconds.
    func waitForCallback(timeout: TimeInterval) async throws -> SpotifyCallback {
        let timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.finish(.failure(Failure.timedOut(self.diagnosis())))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ready = lock.withLock { () -> Result<SpotifyCallback, Error>? in
                    if let result { return result }
                    self.continuation = continuation
                    return nil
                }
                if let ready { continuation.resume(with: ready) }
            }
        } onCancel: { [weak self] in
            self?.finish(.failure(CancellationError()))
        }
    }

    /// What reached the port, in words: nothing, https, or other requests.
    private func diagnosis() -> String {
        lock.withLock {
            if connections == 0 { return tr("浏览器一次也没有连到 Lyris", "The browser never reached Lyris") }
            if strayRequests.contains("https") {
                return tr("浏览器用 https 连过来，Lyris 只认 http（可能开了「总是使用安全连接」）", "The browser connected over https, but Lyris only accepts http (“Always use secure connections” may be on)")
            }
            let last = strayRequests.last ?? tr("空连接", "empty connection")
            return tr("收到 \(connections) 次连接，都不是登录回传，最后一次是「\(last)」", "Got \(connections) connections, none of them the sign-in callback; the last one was “\(last)”")
        }
    }

    private func finish(_ outcome: Result<SpotifyCallback, Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<SpotifyCallback, Error>? in
            guard result == nil else { return nil }
            result = outcome
            let waiting = continuation
            continuation = nil
            return waiting
        }
        waiting?.resume(with: outcome)
    }

    private func handle(_ connection: NWConnection) {
        lock.withLock { connections += 1 }
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    /// Reads until the request line is complete; a browser can send it in
    /// more than one piece.
    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            let hasLine = buffer.range(of: Data("\r\n".utf8)) != nil
            if !hasLine, buffer.first != 0x16, !isComplete, error == nil, buffer.count < 16_384 {
                self.receive(on: connection, buffer: buffer)
                return
            }
            self.respond(to: buffer, on: connection)
        }
    }

    private func respond(to request: Data, on connection: NWConnection) {
        let firstLine = String(decoding: request.prefix(16_384), as: UTF8.self)
            .components(separatedBy: "\r\n").first ?? ""
        let callback = SpotifyAuth.parseCallback(requestLine: firstLine)
        if callback == .other {
            let summary = SpotifyAuth.describeRequest(request)
            lock.withLock { strayRequests.append(summary) }
            // Nothing sensible to say to a TLS handshake.
            if summary == "https" || summary == tr("空连接", "empty connection") {
                connection.cancel()
                return
            }
        }
        let (status, page) = Self.page(for: callback)
        let body = Data(page.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
            connection.cancel()
        })
        if callback != .other {
            finish(.success(callback))
        }
    }

    private static func page(for callback: SpotifyCallback) -> (String, String) {
        let message: String
        let status: String
        switch callback {
        case .success:
            status = "200 OK"
            message = tr("Lyris 已连上 Spotify，可以关掉这个页面了。", "Lyris is connected to Spotify. You can close this page.")
        case .failure(let error, _):
            status = "200 OK"
            message = error == "access_denied"
                ? tr("你在 Spotify 页面上点了取消。回到 Lyris 可以再试一次。", "You clicked Cancel on the Spotify page. Go back to Lyris to try again.")
                : tr("Spotify 没有完成登录，返回的原因是：\(error)。回到 Lyris 可以再试一次。", "Spotify did not finish signing in. The reason it gave: \(error). Go back to Lyris to try again.")
        case .other:
            status = "404 Not Found"
            message = tr("Lyris 在等 Spotify 的登录回传，这个地址不是。", "Lyris is waiting for the sign-in callback from Spotify, and this address is not it.")
        }
        let html = """
        <!doctype html><html lang="\(L10n.language.rawValue)"><meta charset="utf-8"><title>Lyris</title>
        <body style="font: 17px -apple-system, sans-serif; display: grid; place-items: center; height: 90vh; color: #333">
        <p>\(message)</p></body></html>
        """
        return (status, html)
    }
}

/// Runs a closure at most once, from any thread.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        let first = lock.withLock { () -> Bool in
            if done { return false }
            done = true
            return true
        }
        if first { body() }
    }
}
