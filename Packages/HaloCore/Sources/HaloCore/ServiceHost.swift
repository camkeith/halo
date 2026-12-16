import Foundation

/// Entry point for an XPC service's `main.swift` (design.md D5).
public enum ServiceHost {
    /// For a service that exports a larger protocol than the ping (add-speech-service D1): `makeResponder`
    /// receives the service's `PingResponder` and returns the object exported on every connection.
    /// `makeRemoteInterface` is the interface of the object a client exports to receive one-way events (the
    /// language model's stream sink, add-ask D4); nil leaves the connection without one, as before.
    public static func run(
        kind: ServiceKind,
        peerSigning: PeerSigningPolicy.Configuration,
        interface: @escaping @Sendable () -> NSXPCInterface,
        makeRemoteInterface: (@Sendable () -> NSXPCInterface)? = nil,
        makeResponder: (PingResponder) -> any HaloServiceXPC & Sendable
    ) -> Never {
        run(
            kind: kind, peerSigning: peerSigning, interface: interface, makeRemoteInterface: makeRemoteInterface,
            makeResponderFactory: { ping in
                let responder = makeResponder(ping)
                return { responder }
            })
    }

    /// Use a factory when the exported responder owns connection-local state.
    public static func run(
        kind: ServiceKind,
        peerSigning: PeerSigningPolicy.Configuration,
        interface: @escaping @Sendable () -> NSXPCInterface,
        makeRemoteInterface: (@Sendable () -> NSXPCInterface)? = nil,
        makeResponderFactory: (PingResponder) -> ServiceListenerDelegate.ResponderFactory
    ) -> Never {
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
        let factory = makeResponderFactory(PingResponder(kind: kind, version: version, build: build))
        let delegate = ServiceListenerDelegate(
            makeResponder: factory, peerSigning: peerSigning, makeInterface: interface,
            makeRemoteInterface: makeRemoteInterface)
        let listener = NSXPCListener.service()
        listener.delegate = delegate  // weak
        // The optimizer may otherwise end the local's lifetime before resume(), which never returns.
        withExtendedLifetime(delegate) { listener.resume() }
        fatalError("NSXPCListener.resume() returned")
    }
}

/// Exports a responder on every connection a service accepts.
public final class ServiceListenerDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    public typealias ResponderFactory = @Sendable () -> any HaloServiceXPC & Sendable

    private let makeResponder: ResponderFactory
    private let peerSigning: PeerSigningPolicy.Configuration
    // A factory, not an interface: neither `NSXPCInterface` nor the ObjC `Protocol` is `Sendable`.
    private let makeInterface: @Sendable () -> NSXPCInterface
    private let makeRemoteInterface: (@Sendable () -> NSXPCInterface)?

    #if !HALO_DISTRIBUTION
        public convenience init(
            responder: any HaloServiceXPC & Sendable,
            peerSigning: PeerSigningPolicy? = nil,
            makeInterface: @escaping @Sendable () -> NSXPCInterface = { NSXPCInterface(with: HaloServiceXPC.self) },
            makeRemoteInterface: (@Sendable () -> NSXPCInterface)? = nil
        ) {
            self.init(
                makeResponder: { responder }, peerSigning: peerSigning, makeInterface: makeInterface,
                makeRemoteInterface: makeRemoteInterface)
        }

        public convenience init(
            makeResponder: @escaping ResponderFactory,
            makeInterface: @escaping @Sendable () -> NSXPCInterface,
            makeRemoteInterface: (@Sendable () -> NSXPCInterface)? = nil
        ) {
            self.init(
                makeResponder: makeResponder, peerSigning: nil, makeInterface: makeInterface,
                makeRemoteInterface: makeRemoteInterface)
        }
    #endif

    /// `makeRemoteInterface` sets each accepted connection's `remoteObjectInterface` before `activate()`, so the
    /// responder can send one-way events to the object the client exported (add-ask D4). Without it the
    /// connection has no remote interface, as before.
    public init(
        makeResponder: @escaping ResponderFactory,
        peerSigning: PeerSigningPolicy.Configuration,
        makeInterface: @escaping @Sendable () -> NSXPCInterface,
        makeRemoteInterface: (@Sendable () -> NSXPCInterface)? = nil
    ) {
        self.makeResponder = makeResponder
        self.peerSigning = peerSigning
        self.makeInterface = makeInterface
        self.makeRemoteInterface = makeRemoteInterface
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // A service listener cannot set a listener-wide requirement. Set it on each incoming connection.
        #if HALO_DISTRIBUTION
            connection.setCodeSigningRequirement(peerSigning.appRequirement)
        #else
            if let peerSigning {
                connection.setCodeSigningRequirement(peerSigning.appRequirement)
            }
        #endif
        let responder = makeResponder()
        connection.exportedInterface = makeInterface()
        connection.exportedObject = responder
        if let makeRemoteInterface {
            connection.remoteObjectInterface = makeRemoteInterface()
        }
        if let observer = responder as? any ServiceConnectionObserver {
            connection.invalidationHandler = { observer.connectionEnded() }
        }
        connection.activate()
        return true
    }
}

/// A responder that needs to know when a client's connection ends (the language model service releases the
/// dictation guard then, add-llm-service D9).
public protocol ServiceConnectionObserver: Sendable {
    func connectionEnded()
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
