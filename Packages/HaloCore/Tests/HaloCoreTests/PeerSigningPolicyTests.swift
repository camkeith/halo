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
        let accepted = OSAllocatedUnfairLock(initialState: 0)
        let delegate = ServiceListenerDelegate(
            makeResponder: {
                accepted.withLock { $0 += 1 }
                return responder
            },
            peerSigning: checkOnClient ? nil : policy,
            makeInterface: { NSXPCInterface(with: HaloServiceXPC.self) })
        let listener = startListener(delegate)
        defer {
            listener.invalidate()
            withExtendedLifetime(delegate) {}
        }
        let client = ServiceClient(
            kind: .speech, endpoint: listener.endpoint, peerSigning: checkOnClient ? policy : nil)
        for attempt in 1...2 {
            let error = await #expect(throws: ServiceClientError.self) {
                try await client.ping()
            }
            guard case .connectionFailed(let description) = error else {
                Issue.record("expected connectionFailed")
                return
            }
            #expect((description == "xpc_transport") == checkOnClient)
            #expect(await !client.hasConnection)
            #expect(accepted.withLock { $0 } == attempt)
            // A client-side requirement rejects the reply. Only a listener-side requirement protects the handler.
            if !checkOnClient { #expect(responder.received.withLock { $0 } == 0) }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func delayedPingCallbacksLeaveReplacementIntact() async throws {
        let accepted = OSAllocatedUnfairLock(initialState: 0)
        let delegate = ServiceListenerDelegate(
            makeResponder: {
                let attempt = accepted.withLock { count in
                    count += 1
                    return count
                }
                return PingResponder(kind: .speech, version: "1", build: String(attempt))
            }, peerSigning: nil, makeInterface: { NSXPCInterface(with: HaloServiceXPC.self) })
        let listener = startListener(delegate)
        defer {
            listener.invalidate()
            withExtendedLifetime(delegate) {}
        }

        let client = ServiceClient(kind: .speech, endpoint: listener.endpoint)
        #expect(try await client.ping().build == "1")
        let retired = try #require(await client.connectionIdentity)
        await client.connectionInterrupted(retired)
        #expect(await !client.hasConnection)
        #expect(accepted.withLock { $0 } == 1)

        #expect(try await client.ping().build == "2")
        let replacement = try #require(await client.connectionIdentity)
        try #require(replacement != retired)
        await client.connectionInterrupted(retired)
        await client.connectionInvalidated(retired)
        #expect(try await client.ping().build == "2")
        #expect(await client.connectionIdentity == replacement)
        #expect(accepted.withLock { $0 } == 2)
    }

    @Test(arguments: ["", "ABC123", "ABCDEFGHIJK", "abcdef1234", "ABCD1234\"!", "ABCD1234ÉZ"])
    func rejectsMalformedTeam(_ team: String) {
        #expect(PeerSigningPolicy(teamIdentifier: team) == nil)
    }

    @Test(arguments: ["app", "speech", "llm"])
    func rejectsWrongIdentifierWithOtherIdentityHeldFixed(peer: String) throws {
        let policy = try #require(PeerSigningPolicy(teamIdentifier: "ABCDE12345"))
        let (production, expectedIdentifier) =
            switch peer {
            case "app": (policy.appRequirement, "io.github.camkeith.halo")
            case "speech": (policy.serviceRequirement(.speech), "io.github.camkeith.halo.speech")
            default: (policy.serviceRequirement(.llm), "io.github.camkeith.halo.llm")
            }
        let (code, ownIdentifier) = try Self.signedTestProcess()
        try #require(ownIdentifier != expectedIdentifier)
        // Isolate the identifier from the Developer ID trust clauses, which the fixture cannot satisfy.
        // Both checks evaluate the same signed process; only the expected identifier changes.
        let identifierClause = try #require(production.components(separatedBy: " and anchor apple generic").first)
        let matchingClause = identifierClause.replacingOccurrences(
            of: "\"\(expectedIdentifier)\"", with: "\"\(ownIdentifier)\"")
        #expect(SecCodeCheckValidity(code, [], try Self.compileRequirement(matchingClause)) == errSecSuccess)
        #expect(SecCodeCheckValidity(code, [], try Self.compileRequirement(identifierClause)) == errSecCSReqFailed)
    }

    private static func signedTestProcess() throws -> (SecCode, String) {
        var runningCode: SecCode?
        try #require(SecCodeCopySelf([], &runningCode) == errSecSuccess)
        let code = try #require(runningCode)
        var fileCode: SecStaticCode?
        try #require(SecCodeCopyStaticCode(code, [], &fileCode) == errSecSuccess)
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        try #require(SecCodeCopySigningInformation(try #require(fileCode), flags, &information) == errSecSuccess)
        let fields = try #require(information as? [String: Any])
        let identifier = try #require(fields[kSecCodeInfoIdentifier as String] as? String)
        try #require(!identifier.isEmpty && !identifier.contains("\"") && !identifier.contains("\\"))
        return (code, identifier)
    }

    private static func compileRequirement(_ text: String) throws -> SecRequirement {
        var compiled: SecRequirement?
        try #require(SecRequirementCreateWithString(text as CFString, [], &compiled) == errSecSuccess)
        return try #require(compiled)
    }

    @Test(.timeLimit(.minutes(1)))
    func admitsMatchingIdentifierBeforePing() async throws {
        let (_, identifier) = try Self.signedTestProcess()
        let requirement = "identifier \"\(identifier)\""
        let delegate = MatchingIdentifierDelegate(requirement: requirement)
        let listener = startListener(delegate)
        defer {
            listener.invalidate()
            withExtendedLifetime(delegate) {}
        }
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        defer { connection.invalidate() }
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: HaloServiceXPC.self)
        connection.activate()
        let reply: PingReply = try await XPCConnection.call(
            on: connection, authenticated: true, as: (any HaloServiceXPC).self
        ) { service, finish in
            service.ping { @Sendable data in
                if let reply = try? PingReply(jsonData: data) {
                    finish(.success(reply))
                } else {
                    finish(.failure(.badReply(description: "fixture_reply")))
                }
            }
        }
        #expect(reply == PingReply(kind: .speech, version: "1", build: "2", processID: getpid()))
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

private final class MatchingIdentifierDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    private let requirement: String

    init(requirement: String) {
        self.requirement = requirement
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: HaloServiceXPC.self)
        connection.exportedObject = PingResponder(kind: .speech, version: "1", build: "2")
        connection.activate()
        return true
    }
}

private final class AdmissionPingResponder: NSObject, HaloServiceXPC, Sendable {
    let received = OSAllocatedUnfairLock(initialState: 0)

    func ping(withReply reply: @escaping @Sendable (Data) -> Void) {
        received.withLock { $0 += 1 }
        reply(Data())
    }
}
