import Foundation
import HaloCore
import Testing

@Suite(.timeLimit(.minutes(1))) struct ServiceClientTests {
    @Test func roundTripReturnsKindAndProcessID() async throws {
        let delegate = ServiceListenerDelegate(responder: PingResponder(kind: .llm, version: "1.0", build: "7"))
        let listener = startListener(delegate)
        defer { listener.invalidate() }

        let reply = try await ServiceClient(kind: .llm, endpoint: listener.endpoint).ping()

        #expect(reply == PingReply(kind: .llm, version: "1.0", build: "7", processID: getpid()))
        withExtendedLifetime(delegate) {}
    }

    @Test func rejectedConnectionThrowsConnectionFailed() async {
        let delegate = RejectingDelegate()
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

    @Test func invalidatedConnectionThrowsInsteadOfHanging() async {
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

    @Test func droppedClientClosesItsConnection() async throws {
        let delegate = InvalidationCountingDelegate(
            responder: PingResponder(kind: .llm, version: "1.0", build: "7"))
        let listener = startListener(delegate)
        defer { listener.invalidate() }

        do {
            let client = ServiceClient(kind: .llm, endpoint: listener.endpoint)
            _ = try await client.ping()
        }

        let deadline = ContinuousClock.now + .seconds(10)
        while delegate.invalidations.withLock({ $0 }) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(delegate.invalidations.withLock { $0 } == 1)
        withExtendedLifetime(delegate) {}
    }
}
