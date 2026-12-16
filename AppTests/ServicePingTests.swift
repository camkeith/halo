import Foundation
import HaloCore
import Testing

/// Runs in the Halo.app test host, because embedded XPC services are reachable only from their containing app.
@Suite struct ServicePingTests {
    @Test(.timeLimit(.minutes(1)), arguments: ServiceKind.allCases)
    func embeddedServiceAnswers(kind: ServiceKind) async throws {
        let reply = try await ServiceClient.embedded(kind).ping()
        let info = Bundle.main.infoDictionary
        #expect(reply.kind == kind)
        #expect(reply.processID != ProcessInfo.processInfo.processIdentifier)
        #expect(reply.version == info?["CFBundleShortVersionString"] as? String)
        #expect(reply.build == info?["CFBundleVersion"] as? String)
    }
}
