import Foundation
import HaloCore
import Network
import Synchronization

/// The local address that the browser comes back to (add-agent-tools D12): 127.0.0.1 only, one accepted request, then
/// it closes. A request that is not the awaited one is refused and changes nothing, so no page can end a sign-in by
/// guessing the port.
nonisolated final class MCPCallbackListener: Sendable {
    let port: Int
    private let listener: NWListener
    private let queue: DispatchQueue
    private let requests: AsyncStream<Request>

    /// One request line that arrived, with the connection that waits for its answer.
    private struct Request: Sendable {
        var path: String
        var connection: NWConnection
    }

    private init(listener: NWListener, queue: DispatchQueue, port: Int, requests: AsyncStream<Request>) {
        self.listener = listener
        self.queue = queue
        self.port = port
        self.requests = requests
    }

    static func start() async throws -> MCPCallbackListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "halo.mcp.callback")
        let (requests, request) = AsyncStream<Request>.makeStream()
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            // The browser that never sends its line does not hold the port open.
            queue.asyncAfter(deadline: .now() + 10) { [weak connection] in connection?.cancel() }
            readLine(of: connection, held: Data()) { request.yield(Request(path: $0, connection: connection)) }
        }
        let port = try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Int, any Error>) in
            let once = Mutex<CheckedContinuation<Int, any Error>?>(ready)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let port = Int(listener.port?.rawValue ?? 0)
                    once.withLock { $0.take() }?.resume(returning: port)
                case .failed(let error), .waiting(let error):
                    listener.cancel()
                    once.withLock { $0.take() }?.resume(throwing: error)
                case .cancelled: request.finish()
                default: break
                }
            }
            listener.start(queue: queue)
        }
        return MCPCallbackListener(listener: listener, queue: queue, port: port, requests: requests)
    }

    /// The first request that `accept` takes. The others get an answer that says nothing.
    func first<Value>(_ accept: (_ path: String) throws -> Value?) async throws -> Value {
        for await request in requests {
            let value: Value?
            do {
                value = try accept(request.path)
            } catch {
                Self.answer(request.connection, status: "200 OK", text: "The sign-in did not work. Go back to Halo.")
                throw error
            }
            guard let value else {
                Self.answer(request.connection, status: "404 Not Found", text: "Halo did not ask for this.")
                continue
            }
            Self.answer(request.connection, status: "200 OK", text: "Done. Go back to Halo.")
            return value
        }
        throw CancellationError()
    }

    func stop() { listener.cancel() }

    /// Reads until the end of the request line, at most 16 KB.
    private static func readLine(of connection: NWConnection, held: Data, found: @escaping @Sendable (String) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1_024) { data, _, isComplete, error in
            let held = held + (data ?? Data())
            if let end = held.firstIndex(of: UInt8(ascii: "\r")) {
                let parts = String(decoding: held[..<end], as: UTF8.self).split(separator: " ")
                guard parts.count == 3, parts[0] == "GET" else { return connection.cancel() }
                found(String(parts[1]))
            } else if isComplete || error != nil || held.count > 16 * 1_024 {
                connection.cancel()
            } else {
                readLine(of: connection, held: held, found: found)
            }
        }
    }

    private static func answer(_ connection: NWConnection, status: String, text: String) {
        let page = "<!doctype html><meta charset=\"utf-8\"><title>Halo</title><p>\(text)</p>"
        let head = [
            "HTTP/1.1 \(status)", "Content-Type: text/html; charset=utf-8", "Content-Length: \(page.utf8.count)",
            "Cache-Control: no-store", "Referrer-Policy: no-referrer", "Connection: close",
        ].joined(separator: "\r\n")
        connection.send(
            content: Data((head + "\r\n\r\n" + page).utf8), contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in connection.cancel() })
    }
}
