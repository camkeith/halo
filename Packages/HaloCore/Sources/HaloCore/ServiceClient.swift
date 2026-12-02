import Foundation
import os

/// Talks to one embedded service over a lazily created `NSXPCConnection` (design.md D5).
/// The client owns its connection: releasing the client invalidates it.
public actor ServiceClient {
    public nonisolated let kind: ServiceKind
    private let endpoint: NSXPCListenerEndpoint?
    private var connection: NSXPCConnection?

    /// The service embedded in the running app, named from the main bundle's identifier.
    public static func embedded(_ kind: ServiceKind) -> ServiceClient {
        ServiceClient(kind: kind)
    }

    /// A client for an explicit listener endpoint (tests use `NSXPCListener.anonymous()`).
    public init(kind: ServiceKind, endpoint: NSXPCListenerEndpoint) {
        self.kind = kind
        self.endpoint = endpoint
    }

    private init(kind: ServiceKind) {
        self.kind = kind
        self.endpoint = nil
    }

    // An activated connection stays open until it is invalidated, even after its last reference is gone.
    isolated deinit {
        connection?.invalidate()
    }

    public func ping() async throws -> PingReply {
        let connection = activeConnection()
        return try await withCheckedThrowingContinuation { continuation in
            // Resume exactly once, whichever of the reply block and the error handler fires.
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (Result<PingReply, ServiceClientError>) -> Void = { result in
                let first = resumed.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(with: result) }
            }
            let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
                finish(.failure(.connectionFailed(description: error.localizedDescription)))
            }
            guard let service = proxy as? any HaloServiceXPC else {
                finish(.failure(.badReply(description: "proxy does not conform to HaloServiceXPC")))
                return
            }
            service.ping { @Sendable data in
                do {
                    finish(.success(try PingReply(jsonData: data)))
                } catch {
                    finish(.failure(.badReply(description: String(describing: error))))
                }
            }
        }
    }

    private func activeConnection() -> NSXPCConnection {
        if let connection { return connection }
        let connection =
            if let endpoint {
                NSXPCConnection(listenerEndpoint: endpoint)
            } else {
                NSXPCConnection(
                    serviceName: kind.serviceName(forMainBundleIdentifier: Bundle.main.bundleIdentifier ?? ""))
            }
        connection.remoteObjectInterface = NSXPCInterface(with: HaloServiceXPC.self)
        // XPC calls these on its own queue; they must not be inferred actor-isolated.
        let kind = kind
        let id = ObjectIdentifier(connection)
        connection.interruptionHandler = { @Sendable in
            HaloLog.xpc.error("connection interrupted service=\(kind.rawValue, privacy: .public)")
        }
        connection.invalidationHandler = { @Sendable [weak self] in
            HaloLog.xpc.notice("connection invalidated service=\(kind.rawValue, privacy: .public)")
            Task { await self?.connectionInvalidated(id) }
        }
        connection.activate()
        self.connection = connection
        return connection
    }

    /// Whether a connection is held; tests read it to see an invalidated connection dropped.
    var hasConnection: Bool { connection != nil }

    /// Drops the invalidated connection so the next call reconnects.
    private func connectionInvalidated(_ id: ObjectIdentifier) {
        if let connection, ObjectIdentifier(connection) == id {
            self.connection = nil
        }
    }
}
