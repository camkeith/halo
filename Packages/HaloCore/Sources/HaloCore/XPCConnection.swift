import Foundation
import os

/// Connection setup and the once-only reply that `ServiceClient` and `SpeechServiceClient` share.
enum XPCConnection {
    /// Creates and activates a connection to `endpoint`, or to the embedded service of `kind` when it is nil.
    /// XPC calls the handlers on its own queue, so they are `@Sendable` and never actor-isolated.
    static func open(
        kind: ServiceKind,
        endpoint: NSXPCListenerEndpoint?,
        peerSigning: PeerSigningPolicy?,
        interface: NSXPCInterface,
        interruptionHandler: @escaping @Sendable (ObjectIdentifier) -> Void,
        invalidated: @escaping @Sendable (ObjectIdentifier) -> Void
    ) -> NSXPCConnection {
        let connection =
            if let endpoint {
                NSXPCConnection(listenerEndpoint: endpoint)
            } else {
                NSXPCConnection(
                    serviceName: kind.serviceName(forMainBundleIdentifier: Bundle.main.bundleIdentifier ?? ""))
            }
        if let peerSigning {
            connection.setCodeSigningRequirement(peerSigning.serviceRequirement(kind))
        }
        connection.remoteObjectInterface = interface
        let id = ObjectIdentifier(connection)
        connection.interruptionHandler = { @Sendable in interruptionHandler(id) }
        connection.invalidationHandler = { @Sendable in
            HaloLog.xpc.notice("connection invalidated service=\(kind.rawValue, privacy: .public)")
            invalidated(id)
        }
        connection.activate()
        return connection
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
