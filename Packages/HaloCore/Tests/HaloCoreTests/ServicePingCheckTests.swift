import Foundation
import HaloCore
import Testing

@Suite(.timeLimit(.minutes(1))) struct ServicePingCheckTests {
    @Test func reportsOneSuccessAndOneFailureWithoutThrowing() async throws {
        let answering = ServiceListenerDelegate(responder: PingResponder(kind: .speech, version: "1.0", build: "7"))
        let rejecting = RejectingDelegate()
        let speechListener = startListener(answering)
        let llmListener = startListener(rejecting)
        defer {
            speechListener.invalidate()
            llmListener.invalidate()
        }

        let results = await ServicePingCheck.run([
            ServiceClient(kind: .speech, endpoint: speechListener.endpoint),
            ServiceClient(kind: .llm, endpoint: llmListener.endpoint),
        ])

        #expect(results.count == 2)
        #expect(try results[.speech]?.get().kind == .speech)
        guard case .failure(.connectionFailed) = results[.llm] else {
            Issue.record("expected llm connectionFailed, got \(String(describing: results[.llm]))")
            return
        }
        withExtendedLifetime((answering, rejecting)) {}
    }
}
