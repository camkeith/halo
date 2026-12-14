import Foundation
import os

/// Connection setup and the once-only reply that `ServiceClient` and `SpeechServiceClient` share.
enum XPCConnection {
    struct Transport {
        let connection: NSXPCConnection
        let id: UUID
    }

    enum Destination {
        case embedded
        #if !HALO_DISTRIBUTION
            case endpoint(NSXPCListenerEndpoint)

            init(testEndpoint: NSXPCListenerEndpoint?) {
                self = testEndpoint.map(Self.endpoint) ?? .embedded
            }
        #endif
    }

    /// Creates and activates a connection to the embedded service, or to a development test endpoint.
    /// XPC calls the handlers on its own queue, so they are `@Sendable` and never actor-isolated. A client that
    /// receives one-way messages from the service (the language model's stream sink, add-ask D4) passes the object
    /// and its interface; both are set before `activate()`.
    static func open(
        kind: ServiceKind,
        destination: Destination,
        peerSigning: PeerSigningPolicy.Configuration,
        interface: NSXPCInterface,
        exportedInterface: NSXPCInterface? = nil,
        exportedObject: AnyObject? = nil,
        interruptionHandler: @escaping @Sendable (UUID) -> Void,
        invalidated: @escaping @Sendable (UUID) -> Void
    ) -> Transport {
        let connection: NSXPCConnection
        switch destination {
        case .embedded:
            connection = NSXPCConnection(
                serviceName: kind.serviceName(forMainBundleIdentifier: Bundle.main.bundleIdentifier ?? ""))
        #if !HALO_DISTRIBUTION
            case .endpoint(let endpoint):
                connection = NSXPCConnection(listenerEndpoint: endpoint)
        #endif
        }
        #if HALO_DISTRIBUTION
            connection.setCodeSigningRequirement(peerSigning.serviceRequirement(kind))
        #else
            if let peerSigning {
                connection.setCodeSigningRequirement(peerSigning.serviceRequirement(kind))
            }
        #endif
        connection.remoteObjectInterface = interface
        if let exportedInterface, let exportedObject {
            connection.exportedInterface = exportedInterface
            connection.exportedObject = exportedObject
        }
        // Queued callbacks can outlive the connection object and its address can be reused.
        let id = UUID()
        connection.interruptionHandler = { @Sendable in interruptionHandler(id) }
        connection.invalidationHandler = { @Sendable in
            HaloLog.xpc.notice("connection invalidated service=\(kind.rawValue, privacy: .public)")
            invalidated(id)
        }
        connection.activate()
        return Transport(connection: connection, id: id)
    }

    /// Sends one message with a reply. `send` gets the proxy and a `finish` that resumes the caller exactly once,
    /// whichever of the reply block and the connection's error handler fires first. It runs on the caller's actor,
    /// which owns `connection`. Authenticated clients expose only a content-free transport code.
    static func call<Proxy, Value: Sendable>(
        isolation: isolated (any Actor)? = #isolation,
        on connection: NSXPCConnection,
        authenticated: Bool,
        as _: Proxy.Type,
        _ send: (Proxy, _ finish: @escaping @Sendable (Result<Value, ServiceClientError>) -> Void) -> Void
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (Result<Value, ServiceClientError>) -> Void = { result in
                let first = resumed.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(with: result) }
            }
            let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
                let description = authenticated ? "xpc_transport" : error.localizedDescription
                finish(.failure(.connectionFailed(description: description)))
            }
            guard let service = proxy as? Proxy else {
                finish(.failure(.badReply(description: "proxy does not conform to \(Proxy.self)")))
                return
            }
            send(service, finish)
        }
    }
}
