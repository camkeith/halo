import Foundation
import os

/// Talks to one embedded service over a lazily created `NSXPCConnection` (design.md D5).
/// The client owns its connection: releasing the client invalidates it.
public actor ServiceClient {
    public nonisolated let kind: ServiceKind
    private let destination: XPCConnection.Destination
    private let peerSigning: PeerSigningPolicy.Configuration
    private var transport: XPCConnection.Transport?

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
        transport?.connection.invalidate()
    }

    public func ping() async throws -> PingReply {
        let active = activeTransport()
        do {
            return try await XPCConnection.call(
                on: active.connection, authenticated: PeerSigningPolicy.authenticates(peerSigning),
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
        } catch let error as ServiceClientError {
            if case .connectionFailed = error {
                // Refusal can fail the RPC without promptly delivering invalidation.
                retire(active.id)
            }
            throw error
        }
    }

    private func activeTransport() -> XPCConnection.Transport {
        if let transport { return transport }
        let active = XPCConnection.open(
            kind: kind, destination: destination, peerSigning: peerSigning,
            interface: NSXPCInterface(with: HaloServiceXPC.self),
            interruptionHandler: { @Sendable [weak self] id in
                Task { await self?.connectionInterrupted(id) }
            },
            invalidated: { @Sendable [weak self] id in
                Task { await self?.connectionInvalidated(id) }
            })
        transport = active
        return active
    }

    #if !HALO_DISTRIBUTION
        var hasConnection: Bool { transport != nil }
        var connectionIdentity: UUID? { transport?.id }
    #endif

    func connectionInterrupted(_ id: UUID) {
        guard transport?.id == id else { return }
        HaloLog.xpc.error("connection interrupted service=\(self.kind.rawValue, privacy: .public)")
        retire(id)
    }

    private func retire(_ id: UUID) {
        guard let transport, transport.id == id else { return }
        self.transport = nil
        transport.connection.invalidate()
    }

    /// Drops the invalidated connection so the next call reconnects.
    func connectionInvalidated(_ id: UUID) {
        guard transport?.id == id else { return }
        transport = nil
    }
}
