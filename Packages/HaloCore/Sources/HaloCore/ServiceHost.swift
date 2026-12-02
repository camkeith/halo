import Foundation

/// Entry point for an XPC service's `main.swift` (design.md D5).
public enum ServiceHost {
    public static func run(kind: ServiceKind) -> Never {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        let log =
            switch kind {
            case .speech: HaloLog.speech
            case .llm: HaloLog.llm
            }
        log.notice(
            "service start kind=\(kind.rawValue, privacy: .public) version=\(version, privacy: .public) build=\(build, privacy: .public) pid=\(getpid())"
        )

        // A local, not a global: the function never returns, so it lives as long as the process.
        let delegate = ServiceListenerDelegate(responder: PingResponder(kind: kind, version: version, build: build))
        let listener = NSXPCListener.service()
        listener.delegate = delegate  // weak
        // The optimizer may otherwise end the local's lifetime before resume(), which never returns.
        withExtendedLifetime(delegate) { listener.resume() }
        fatalError("NSXPCListener.resume() returned")
    }
}

/// Exports a responder on every connection a service accepts.
public final class ServiceListenerDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    private let responder: any HaloServiceXPC & Sendable

    public init(responder: any HaloServiceXPC & Sendable) {
        self.responder = responder
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: HaloServiceXPC.self)
        connection.exportedObject = responder
        connection.activate()
        return true
    }
}

/// Answers a ping with the service's kind, version, build and process id.
public final class PingResponder: NSObject, HaloServiceXPC, Sendable {
    private let reply: PingReply

    public init(kind: ServiceKind, version: String, build: String) {
        reply = PingReply(kind: kind, version: version, build: build, processID: getpid())
    }

    public func ping(withReply reply: @escaping @Sendable (Data) -> Void) {
        // Encoding four plain fields cannot fail; empty data would surface as badReply on the client.
        reply((try? self.reply.jsonData()) ?? Data())
    }
}
