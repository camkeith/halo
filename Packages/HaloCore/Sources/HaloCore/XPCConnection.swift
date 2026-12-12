import Foundation
import os

/// Connection setup and the once-only reply that `ServiceClient` and `SpeechServiceClient` share.
enum XPCConnection {
    /// Creates and activates a connection to `endpoint`, or to the embedded service of `kind` when it is nil.
    /// XPC calls the handlers on its own queue, so they are `@Sendable` and never actor-isolated. A client that
    /// receives one-way messages from the service (the language model's stream sink, add-ask D4) passes the object
    /// and its interface; both are set before `activate()`.
    static func open(
        kind: ServiceKind,
        endpoint: NSXPCListenerEndpoint?,
        interface: NSXPCInterface,
        exportedInterface: NSXPCInterface? = nil,
        exportedObject: AnyObject? = nil,
        interruptionHandler: @escaping @Sendable () -> Void,
        invalidated: @escaping @Sendable (ObjectIdentifier) -> Void
    ) -> NSXPCConnection {
        let connection =
            if let endpoint {
                NSXPCConnection(listenerEndpoint: endpoint)
            } else {
                NSXPCConnection(
                    serviceName: kind.serviceName(forMainBundleIdentifier: Bundle.main.bundleIdentifier ?? ""))
            }
        connection.remoteObjectInterface = interface
        if let exportedInterface, let exportedObject {
            connection.exportedInterface = exportedInterface
            connection.exportedObject = exportedObject
        }
        let id = ObjectIdentifier(connection)
        connection.interruptionHandler = interruptionHandler
        connection.invalidationHandler = { @Sendable in
            HaloLog.xpc.notice("connection invalidated service=\(kind.rawValue, privacy: .public)")
            invalidated(id)
        }
        connection.activate()
        return connection
    }

    /// Sends one message with a reply. `send` gets the proxy and a `finish` that resumes the caller exactly once,
    /// whichever of the reply block and the connection's error handler fires first. It runs on the caller's actor,
    /// which owns `connection`.
    static func call<Proxy, Value: Sendable>(
        isolation: isolated (any Actor)? = #isolation,
        on connection: NSXPCConnection,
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
                finish(.failure(.connectionFailed(description: error.localizedDescription)))
            }
            guard let service = proxy as? Proxy else {
                finish(.failure(.badReply(description: "proxy does not conform to \(Proxy.self)")))
                return
            }
            send(service, finish)
        }
    }
}
