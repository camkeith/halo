import Foundation
import Security
import Testing
import os

@testable import HaloCore

@Suite struct PeerSigningPolicyTests {
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func refusesUntrustedPingPeer(checkOnClient: Bool) async throws {
        let policy = try #require(PeerSigningPolicy(teamIdentifier: "ABCDE12345"))
        let responder = AdmissionPingResponder()
        let delegate = ServiceListenerDelegate(responder: responder, peerSigning: checkOnClient ? nil : policy)
        let listener = startListener(delegate)
        defer {
            listener.invalidate()
            withExtendedLifetime(delegate) {}
        }
        let client = ServiceClient(
            kind: .speech, endpoint: listener.endpoint, peerSigning: checkOnClient ? policy : nil)
        await #expect(throws: ServiceClientError.connectionFailed(description: "xpc_transport")) {
            try await client.ping()
        }
        if !checkOnClient { #expect(responder.received.withLock { $0 } == 0) }
    }

    @Test(arguments: ["", "ABC123", "ABCDEFGHIJK", "abcdef1234", "ABCD1234\"!", "ABCD1234ÉZ"])
    func rejectsMalformedTeam(_ team: String) {
        #expect(PeerSigningPolicy(teamIdentifier: team) == nil)
    }

    @Test func pinsDeveloperIDApplicationChainTeamAndExactPeerIdentifiers() throws {
        let policy = try #require(PeerSigningPolicy(teamIdentifier: "ABCDE12345"))
        for (requirement, identifier) in [
            (policy.appRequirement, "io.github.camkeith.halo"),
            (policy.serviceRequirement(.speech), "io.github.camkeith.halo.speech"),
            (policy.serviceRequirement(.llm), "io.github.camkeith.halo.llm"),
        ] {
            #expect(
                requirement == """
                    identifier "\(identifier)" and anchor apple generic and \
                    certificate 1[field.1.2.840.113635.100.6.2.6] exists and \
                    certificate leaf[field.1.2.840.113635.100.6.1.13] exists and \
                    certificate leaf[subject.OU] = "ABCDE12345"
                    """)
            var compiled: SecRequirement?
            #expect(SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess)
            #expect(compiled != nil)
        }
    }
}

private final class AdmissionPingResponder: NSObject, HaloServiceXPC, Sendable {
    let received = OSAllocatedUnfairLock(initialState: 0)

    func ping(withReply reply: @escaping @Sendable (Data) -> Void) {
        received.withLock { $0 += 1 }
        reply(Data())
    }
}
