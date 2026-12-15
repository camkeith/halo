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

        let deadline = ContinuousClock.now + .seconds(10)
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

        let deadline = ContinuousClock.now + .seconds(10)
        while delegate.invalidations.withLock({ $0 }) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(delegate.invalidations.withLock { $0 } == 1)
        withExtendedLifetime(delegate) {}
    }
}
