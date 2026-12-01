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
}
