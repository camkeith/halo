import Foundation
import Testing

@testable import HaloCore

@Suite(.timeLimit(.minutes(1))) struct ServiceClientTests {
    @Test func roundTripReturnsKindAndProcessID() async throws {
        let delegate = ServiceListenerDelegate(responder: PingResponder(kind: .llm, version: "1.0", build: "7"))
        let listener = startListener(delegate)
        defer { listener.invalidate() }

        let reply = try await ServiceClient(kind: .llm, endpoint: listener.endpoint).ping()

        #expect(reply == PingReply(kind: .llm, version: "1.0", build: "7", processID: getpid()))
        withExtendedLifetime(delegate) {}
    }

    /// Pings through a connection that exports `sink`, so a service with a remote interface can reach it.
    private static func pingExporting(_ sink: RecordingSink, endpoint: NSXPCListenerEndpoint) async throws -> PingReply
    {
        let connection = XPCConnection.open(
            kind: .llm, destination: .endpoint(endpoint), peerSigning: nil,
            interface: NSXPCInterface(with: HaloServiceXPC.self),
            exportedInterface: NSXPCInterface(with: HaloLLMStreamSinkXPC.self), exportedObject: sink,
            interruptionHandler: { _ in }, invalidated: { _ in }
        ).connection
        defer { connection.invalidate() }
        let data: Data = try await XPCConnection.call(
            on: connection, authenticated: false, as: (any HaloServiceXPC).self
        ) { service, finish in
            service.ping { finish(.success($0)) }
        }
        return try PingReply(jsonData: data)
    }

    /// The speech service and the ping path pass no remote interface, so their connections stay as before (add-ask
    /// D4), even when the client exports an object.
    @Test func delegateWithoutRemoteInterfaceLeavesItNil() async throws {
        let delegate = ServiceListenerDelegate(responder: RemoteInterfaceProbe())
        let listener = startListener(delegate)
        defer { listener.invalidate() }
        let sink = RecordingSink()

        let reply = try await Self.pingExporting(sink, endpoint: listener.endpoint)

        #expect(reply.version == "none")
        #expect(sink.events.withLock { $0 }.isEmpty)
        withExtendedLifetime(delegate) {}
    }

    /// With the factory, every accepted connection has the remote interface from its first message, so a one-way
    /// event sent during a call reaches the client's exported sink before the reply.
    @Test func delegateSetsRemoteInterfaceBeforeActivate() async throws {
        let delegate = ServiceListenerDelegate(
            responder: RemoteInterfaceProbe(),
            makeRemoteInterface: { NSXPCInterface(with: HaloLLMStreamSinkXPC.self) })
        let listener = startListener(delegate)
        defer { listener.invalidate() }
        let sink = RecordingSink()

        let reply = try await Self.pingExporting(sink, endpoint: listener.endpoint)

        #expect(reply.version == "remote")
        // NSXPC may run the reply before the client's queue delivers the event sent ahead of it.
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while sink.events.withLock({ $0 }).isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let events = try sink.events.withLock { $0 }.map { try LLMStreamEvent(jsonData: $0) }
        #expect(events.map(\.kind) == [.phase(.prefill)])
        withExtendedLifetime(delegate) {}
    }

    @Test func rejectedConnectionThrowsConnectionFailed() async {
        let delegate = RejectingDelegate()
        let listener = startListener(delegate)
        defer { listener.invalidate() }

        let error = await #expect(throws: ServiceClientError.self) {
            try await ServiceClient(kind: .speech, endpoint: listener.endpoint).ping()
        }

        guard case .connectionFailed(let description) = error else {
            Issue.record("expected connectionFailed, got \(String(describing: error))")
            return
        }
        #expect(!description.isEmpty)
        #expect(description != "xpc_transport")
        withExtendedLifetime(delegate) {}
    }

    @Test func serverInvalidationInterruptsAndThrowsInsteadOfHanging() async {
        let delegate = ServiceListenerDelegate(responder: InvalidatingResponder())
        let listener = startListener(delegate)
        defer { listener.invalidate() }

        let error = await #expect(throws: ServiceClientError.self) {
            try await ServiceClient(kind: .speech, endpoint: listener.endpoint).ping()
        }

        guard case .connectionFailed = error else {
            Issue.record("expected connectionFailed, got \(String(describing: error))")
            return
        }
        withExtendedLifetime(delegate) {}
    }

    // No service by this name exists for the test runner, so XPC invalidates the client's end (error 4099), the
    // path a missing or refused embedded service takes; the client must throw and drop that connection. (An
    // invalidated anonymous listener is not used: depending on timing XPC reports that as an interruption.)
    @Test func missingServiceInvalidatesAndDropsTheConnection() async throws {
        let client = ServiceClient.embedded(.llm)

        let error = await #expect(throws: ServiceClientError.self) { try await client.ping() }
        guard case .connectionFailed = error else {
            Issue.record("expected connectionFailed, got \(String(describing: error))")
            return
        }

        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        while await client.hasConnection, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await client.hasConnection == false)
    }

    @Test func droppedClientClosesItsConnection() async throws {
        let delegate = InvalidationCountingDelegate(
            responder: PingResponder(kind: .llm, version: "1.0", build: "7"))
        let listener = startListener(delegate)
        defer { listener.invalidate() }

        do {
            let client = ServiceClient(kind: .llm, endpoint: listener.endpoint)
            _ = try await client.ping()
        }

        let deadline = ContinuousClock.now + waitLimit(.seconds(10))
        while delegate.invalidations.withLock({ $0 }) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(delegate.invalidations.withLock { $0 } == 1)
        withExtendedLifetime(delegate) {}
    }
}
