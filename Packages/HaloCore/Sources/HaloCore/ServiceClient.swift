import Foundation
import os

/// Talks to one embedded service over a lazily created `NSXPCConnection` (design.md D5).
/// The client owns its connection: releasing the client invalidates it.
public actor ServiceClient {
    public nonisolated let kind: ServiceKind
    private let destination: XPCConnection.Destination
    private let peerSigning: PeerSigningPolicy.Configuration
    private var connection: NSXPCConnection?

    /// The service embedded in the running app, named from the main bundle's identifier.
    public static func embedded(
        _ kind: ServiceKind, peerSigning: PeerSigningPolicy.Configuration
    ) -> ServiceClient {
        ServiceClient(kind: kind, destination: .embedded, peerSigning: peerSigning)
    }

    #if !HALO_DISTRIBUTION
        public static func embedded(_ kind: ServiceKind) -> ServiceClient {
            embedded(kind, peerSigning: nil)
        }

        /// A client for an explicit listener endpoint (tests use `NSXPCListener.anonymous()`).
        public init(kind: ServiceKind, endpoint: NSXPCListenerEndpoint) {
            self.init(kind: kind, endpoint: endpoint, peerSigning: nil)
        }

        init(kind: ServiceKind, endpoint: NSXPCListenerEndpoint, peerSigning: PeerSigningPolicy?) {
            self.init(kind: kind, destination: .endpoint(endpoint), peerSigning: peerSigning)
        }
    #endif

    private init(
        kind: ServiceKind, destination: XPCConnection.Destination, peerSigning: PeerSigningPolicy.Configuration
    ) {
        self.kind = kind
        self.destination = destination
        self.peerSigning = peerSigning
    }

    // An activated connection stays open until it is invalidated, even after its last reference is gone.
    isolated deinit {
        connection?.invalidate()
    }

    public func ping() async throws -> PingReply {
        try await XPCConnection.call(
            on: activeConnection(), authenticated: PeerSigningPolicy.authenticates(peerSigning),
            as: (any HaloServiceXPC).self
        ) { service, finish in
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
        let kind = kind
        let connection = XPCConnection.open(
            kind: kind, destination: destination, peerSigning: peerSigning,
            interface: NSXPCInterface(with: HaloServiceXPC.self),
            interruptionHandler: { @Sendable _ in
                HaloLog.xpc.error("connection interrupted service=\(kind.rawValue, privacy: .public)")
            },
            invalidated: { @Sendable [weak self] id in
                Task { await self?.connectionInvalidated(id) }
            })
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
