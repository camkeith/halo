import Foundation
import HaloCore
import Testing

@testable import HaloLLMEngine

/// The responder behind a real in-process `NSXPCConnection`, over a manager with fake parts (add-llm-service D3,
/// task 6.8).
@Suite(.timeLimit(.minutes(1))) final class LLMServiceResponderTests {
    let harness: Harness
    let delegate: ServiceListenerDelegate
    let listener: NSXPCListener
    let client: LLMServiceClient
    private let cleanup = Recorder<Bool>()
    private let responders = Recorder<LLMServiceResponder>()

    init() async throws {
        harness = try await Harness()
        let manager = harness.manager
        let gate = harness.gate
        let ping = PingResponder(kind: .llm, version: "1", build: "1")
        let cleanup = cleanup
        let responders = responders
        delegate = ServiceListenerDelegate(
            makeResponder: {
                let responder = LLMServiceResponder(ping: ping, manager: manager, gate: gate) {
                    cleanup.append(true)
                }
                responders.append(responder)
                return responder
            },
            makeInterface: { NSXPCInterface(with: HaloLLMServiceXPC.self) })
        listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        client = LLMServiceClient(endpoint: listener.endpoint)
    }

    deinit { listener.invalidate() }

    @Test func pingStillAnswersAndLoadsNothing() async throws {
        let reply = try await ServiceClient(kind: .llm, endpoint: listener.endpoint).ping()
        #expect(reply.kind == .llm)
        #expect(harness.loader.loads.withLock { $0 }.isEmpty)
    }

    @Test func aGenerationRoundTrips() async throws {
        #expect(try await client.activate(ActivateRequest(spec: spec4B)) == .selected)
        let result = try await client.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        #expect(result.text == "OK")
        #expect(result.finish == .stop)
        #expect(result.stats.modelID == spec4B.id)
        #expect(result.stats.promptTokens > 0)
        let status = try await client.status()
        #expect(status.residency.map(\.modelID) == [spec4B.id])
    }

    @Test func embeddingsReplyUnsupportedRole() async throws {
        await #expect(throws: LLMServiceError.unsupportedRole) {
            try await self.client.generate(
                LLMRequest(role: .embeddings, messages: userMessage("hi"), maxTokens: 4))
        }
        #expect(harness.loader.loads.withLock { $0 }.isEmpty)
    }

    @Test func aMalformedRequestRepliesAnError() async throws {
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: HaloLLMServiceXPC.self)
        connection.activate()
        defer { connection.invalidate() }
        let proxy = try #require(connection.remoteObjectProxy as? any HaloLLMServiceXPC)
        let generated: Data = await withCheckedContinuation { continuation in
            proxy.generate(Data("not json".utf8)) { continuation.resume(returning: $0) }
        }
        guard case .failure(.malformedSpec) = try LLMReply<LLMResult>(jsonData: generated) else {
            Issue.record("a malformed generate request did not reply malformedSpec")
            return
        }
        let activated: Data = await withCheckedContinuation { continuation in
            proxy.activate(Data("{}".utf8)) { continuation.resume(returning: $0) }
        }
        guard case .failure(.malformedSpec) = try LLMReply<SwitchOutcome>(jsonData: activated) else {
            Issue.record("a malformed activate request did not reply malformedSpec")
            return
        }
        // The service still answers afterwards.
        #expect(try await ServiceClient(kind: .llm, endpoint: listener.endpoint).ping().kind == .llm)
    }

    @Test func theGuardReachesTheGateAndAConnectionEndReleasesIt() async throws {
        let gate = harness.gate
        _ = try await client.status()
        await client.setGuard(held: true)
        await eventually { await gate.isHeld }
        await client.setGuard(held: false)
        await eventually { !(await gate.isHeld) }

        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: HaloLLMServiceXPC.self)
        connection.activate()
        let proxy = try #require(connection.remoteObjectProxy as? any HaloLLMServiceXPC)
        proxy.setDictationGuard(held: true, sequence: 100)
        await eventually { await gate.isHeld }
        connection.invalidate()
        await eventually("a dropped connection did not release the gate") { !(await gate.isHeld) }
    }

    @Test func closingAnUnrelatedConnectionDoesNotReleaseTheGuard() async throws {
        let owner = NSXPCConnection(listenerEndpoint: listener.endpoint)
        owner.remoteObjectInterface = NSXPCInterface(with: HaloLLMServiceXPC.self)
        owner.activate()
        defer { owner.invalidate() }
        let proxy = try #require(owner.remoteObjectProxy as? any HaloLLMServiceXPC)
        proxy.setDictationGuard(held: true, sequence: 100)
        let gate = harness.gate
        await eventually { await gate.isHeld }

        let unrelated = NSXPCConnection(listenerEndpoint: listener.endpoint)
        unrelated.remoteObjectInterface = NSXPCInterface(with: HaloLLMServiceXPC.self)
        unrelated.activate()
        defer { unrelated.invalidate() }
        let otherProxy = try #require(unrelated.remoteObjectProxy as? any HaloLLMServiceXPC)
        await withCheckedContinuation { continuation in
            otherProxy.ping { _ in continuation.resume() }
        }
        try #require(responders.all.count == 2)
        #expect(cleanup.all.isEmpty)
        unrelated.invalidate()
        let cleanup = cleanup
        await eventually("unrelated responder did not finish guard cleanup") { cleanup.all.count == 1 }
        #expect(await gate.isHeld, "an unrelated disconnect released the owner's guard")

        owner.invalidate()
        await eventually("owner did not finish guard cleanup") { cleanup.all.count == 2 }
        #expect(!(await gate.isHeld), "closing the owner did not release its guard")
    }

    @Test func refusedPeerCannotReleaseTheGuard() async throws {
        _ = try await client.status()
        await client.setGuard(held: true)
        let gate = harness.gate
        await eventually { await gate.isHeld }

        let manager = harness.manager
        let ping = PingResponder(kind: .llm, version: "1", build: "1")
        let policy = try #require(PeerSigningPolicy(teamIdentifier: "ABCDE12345"))
        let refusedCleanup = Recorder<Bool>()
        // Retain the responder so deinit cannot stand in for the listener's invalidation callback.
        let refusedResponders = Recorder<LLMServiceResponder>()
        let rejectingDelegate = ServiceListenerDelegate(
            makeResponder: {
                let responder = LLMServiceResponder(ping: ping, manager: manager, gate: gate) {
                    refusedCleanup.append(true)
                }
                refusedResponders.append(responder)
                return responder
            },
            peerSigning: policy, makeInterface: { NSXPCInterface(with: HaloLLMServiceXPC.self) })
        let rejectingListener = NSXPCListener.anonymous()
        rejectingListener.delegate = rejectingDelegate
        rejectingListener.resume()
        defer {
            rejectingListener.invalidate()
            withExtendedLifetime(rejectingDelegate) {}
        }

        await #expect(throws: ServiceClientError.self) {
            try await ServiceClient(kind: .llm, endpoint: rejectingListener.endpoint).ping()
        }
        await eventually("refused responder did not finish guard cleanup") { refusedCleanup.all.count == 1 }
        #expect(refusedResponders.all.count == 1)
        #expect(await gate.isHeld, "refused peer cleanup released the owner's guard")
        await client.setGuard(held: false)
        await eventually { !(await gate.isHeld) }
    }

    #if DEBUG
        @Test func simulatedPressureReachesTheHandler() async throws {
            let client = client
            _ = try await client.status()
            await client.simulatePressure(.warning)
            await eventually { (try? await client.status().pressure) == .warning }
        }
    #endif
}
