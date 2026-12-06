import Foundation
import LyrisKit
import Network

/// Receives the browser's redirect after Spotify sign-in on
/// `http://127.0.0.1:<port>/callback`, answers with a short page, and hands
/// the code back. Listens on the loopback address only, and only while a
/// sign-in is in progress.
final class LoopbackServer: @unchecked Sendable {
    enum Failure: Error {
        case portUnavailable
        case timedOut
    }

    private let port: UInt16
    private let queue = DispatchQueue(label: "com.dyifoo.lyris.spotify-callback")
    private let lock = NSLock()
    private var listener: NWListener?
    private var continuation: CheckedContinuation<SpotifyCallback, Error>?
    private var result: Result<SpotifyCallback, Error>?

    init(port: UInt16) {
        self.port = port
    }

    func start() throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw Failure.portUnavailable }
        let parameters = NWParameters.tcp
        parameters.acceptLocalOnly = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        let listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish(.failure(Failure.portUnavailable)) }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.start(queue: queue)
        lock.withLock { self.listener = listener }
    }

    func stop() {
        let listener = lock.withLock { () -> NWListener? in
            let current = self.listener
            self.listener = nil
            return current
        }
        listener?.cancel()
    }

    /// Waits for the redirect. Throws `timedOut` after `timeout` seconds.
    func waitForCallback(timeout: TimeInterval) async throws -> SpotifyCallback {
        let timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if !Task.isCancelled { self?.finish(.failure(Failure.timedOut)) }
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
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let firstLine = request.components(separatedBy: "\r\n").first ?? ""
            let callback = SpotifyAuth.parseCallback(requestLine: firstLine)
            let (status, page) = Self.page(for: callback)
            let body = Data(page.utf8)
            let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
                connection.cancel()
            })
            if callback != .other {
                self?.finish(.success(callback))
            }
        }
    }

    private static func page(for callback: SpotifyCallback) -> (String, String) {
        let message: String
        let status: String
        switch callback {
        case .success:
            status = "200 OK"
            message = "Lyris 已连上 Spotify，可以关掉这个页面了。"
        case .failure:
            status = "200 OK"
            message = "没有完成登录，可以回到 Lyris 再试一次。"
        case .other:
            return ("404 Not Found", "")
        }
        let html = """
        <!doctype html><html lang="zh-Hans"><meta charset="utf-8"><title>Lyris</title>
        <body style="font: 17px -apple-system, sans-serif; display: grid; place-items: center; height: 90vh; color: #333">
        <p>\(message)</p></body></html>
        """
        return (status, html)
    }
}
