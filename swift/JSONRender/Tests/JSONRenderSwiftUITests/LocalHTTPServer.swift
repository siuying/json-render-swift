import Foundation
import Network

/// A tiny HTTP/1.1 server on 127.0.0.1 for live WebKit tests. It counts every TCP connection (so a
/// preconnect that sends no request still shows) and every request path, and answers by path:
/// `/redirect?to=<path>` with a 302 to that path, `/embed` with a page loading `/from-same` (relative)
/// and `http://127.0.0.1:<port>/from-ip`, anything else with a small HTML page.
final class LocalHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalHTTPServer")
    private let lock = NSLock()
    private var _connections = 0
    private var _paths: [String] = []
    private var _pages: [String: String] = [:]

    /// Sets the HTML served at `path` (overriding the built-in answers).
    func serve(_ html: String, at path: String) { lock.withLock { _pages[path] = html } }

    /// Connections accepted so far.
    var connections: Int { lock.withLock { _connections } }
    /// Request paths received so far, in order.
    var paths: [String] { lock.withLock { _paths } }

    private(set) var port: UInt16 = 0

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        let ready = AsyncStream<UInt16> { continuation in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state { continuation.yield(listener.port?.rawValue ?? 0); continuation.finish() }
                if case .failed = state { continuation.finish() }
            }
        }
        listener.start(queue: queue)
        for await port in ready { self.port = port }
        guard port != 0 else { throw URLError(.cannotConnectToHost) }
    }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    func stop() { listener.cancel() }

    private func accept(_ connection: NWConnection) {
        lock.withLock { _connections += 1 }
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let path = head.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                self.lock.withLock { self._paths.append(path) }
                connection.send(content: self.response(for: path), completion: .contentProcessed { _ in connection.cancel() })
            } else if !done, error == nil {
                self.receive(on: connection, buffer: buffer)
            } else {
                connection.cancel()
            }
        }
    }

    private func response(for path: String) -> Data {
        if let page = lock.withLock({ _pages[path] }) {
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)".utf8)
        }
        if path.hasPrefix("/redirect?to="), let target = path.split(separator: "=", maxSplits: 1).last {
            return Data("HTTP/1.1 302 Found\r\nLocation: \(target)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        }
        let body = path == "/embed"
            ? "<html><body><img src=\"/from-same\"><img src=\"http://127.0.0.1:\(port)/from-ip\"></body></html>"
            : "<html><head><title>page \(path)</title></head><body><p id=\"p\">\(path)</p></body></html>"
        return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
    }
}
