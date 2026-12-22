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
            // As `Services/HaloLLM/main.swift` builds it, with the stream sink's interface (add-ask D4).
            makeInterface: { NSXPCInterface(with: HaloLLMServiceXPC.self) },
            makeRemoteInterface: { NSXPCInterface(with: HaloLLMStreamSinkXPC.self) })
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

    /// Events reach the client's sink while the generation runs, before its reply (add-ask D4).
    @Test func aStreamingGenerationSendsEventsBeforeTheReply() async throws {
        #expect(try await client.activate(ActivateRequest(spec: spec4B, loadNow: true)) != .selected)
        harness.log.stepSeconds.withLock { $0 = 0.01 }
        let events = Recorder<LLMStreamEvent>()
        let request = LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4)

        let result = try await client.generateStreaming(request) { events.append($0) }

        #expect(result.text == "OK")
        #expect(result.finish == .stop)
        let received = events.all
        #expect(!received.isEmpty)
        #expect(received.first?.kind == .phase(.prefill))
        #expect(received.allSatisfy { $0.requestID == request.id })
        #expect(zip(received, received.dropFirst()).allSatisfy { $0.sequence < $1.sequence })
        let text = received.compactMap { event -> String? in
            if case .text(let text) = event.kind { return text }
            return nil
        }
        #expect(result.text.hasPrefix(text.joined()))
    }

    /// Every request holds the owner's words: a question, a text to rewrite or a meeting (add-agent-tools 1.6a).
    @Test(arguments: [ModelRole.agent, .rewrite, .notes], [true, false])
    func noRoleLogsGenerationTokenCounts(role: ModelRole, streaming: Bool) async throws {
        #expect(try await client.activate(ActivateRequest(spec: spec4B, loadNow: true)) != .selected)

        let request = LLMRequest(role: role, messages: userMessage("Synthetic private words"), maxTokens: 4)
        let result =
            streaming
            ? try await client.generateStreaming(request) { _ in } : try await client.generate(request)
        #expect(result.stats.generatedTokens > 0)

        #expect(harness.generationDiagnostics.all.isEmpty)
        // Control: the recorder does see the counts of a request that is not private, as the gate runner's are.
        _ = try await harness.manager.generate(LLMRequest(role: role, messages: userMessage("x"), maxTokens: 4))
        let lines = harness.generationDiagnostics.all
        #expect(lines.contains { $0.contains("generatedTokens=") } && lines.contains { $0.hasPrefix("llmStep") })
    }

    @Test func aBoundAskStreamSelectsItsModelWithoutChangingTheMainSlot() async throws {
        let main = ModelRegistry.qwen35_4B
        let next = ModelRegistry.qwen35_9B
        #expect(try await client.activate(ActivateRequest(spec: main)) == .selected)
        var request = LLMRequest(role: .agent, messages: userMessage("Bound Ask request"), maxTokens: 4)
        request.expectedModelID = main.id
        #expect(try await client.generateStreaming(request) { _ in }.stats.modelID == main.id)
        request.id = UUID()
        request.expectedModelID = next.id
        #expect(try await client.generateStreaming(request) { _ in }.stats.modelID == next.id)
        request.id = UUID()
        request.expectedModelID = main.id
        #expect(try await client.generateStreaming(request) { _ in }.stats.modelID == main.id)
        #expect(await harness.residency() == [main.id: .main, next.id: .second])
        #expect(harness.loader.loads.withLock { $0 } == [main.id, next.id])
    }

    @Test func boundAskRequestDoesNotUseASelectedDifferentModelForAnUnknownID() async throws {
        #expect(try await client.activate(ActivateRequest(spec: spec4B)) == .selected)
        var request = LLMRequest(role: .agent, messages: userMessage("Bound Ask request"), maxTokens: 4)
        request.expectedModelID = "unknown"
        await #expect(throws: LLMServiceError.loadFailed("model changed")) {
            try await self.client.generateStreaming(request) { _ in }
        }
        #expect(harness.loader.loads.withLock { $0 }.isEmpty)
    }

    /// What an Ask prompt leaves goes when the app says that text was removed, and when the app can no longer say it.
    @Test(arguments: [true, false]) func whatIsKeptGoesWithASignalOrTheConnection(signal: Bool) async throws {
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: HaloLLMServiceXPC.self)
        connection.activate()
        defer { connection.invalidate() }
        let proxy = try #require(connection.remoteObjectProxy as? any HaloLLMServiceXPC)
        proxy.setDictationGuard(held: false, sequence: 0)
        _ = await harness.manager.activate(ActivateRequest(spec: spec4B))
        // Long enough to keep a whole step.
        var request = LLMRequest(
            role: .agent, messages: userMessage(String(repeating: "a", count: 1_200)), maxTokens: 4)
        request.removals = 0
        let data = try request.jsonData()
        _ = await withCheckedContinuation { continuation in
            proxy.generate(data) { continuation.resume(returning: $0) }
        }
        let manager = harness.manager
        #expect(await !manager.keepsNothing)
        if signal {
            let reply = await withCheckedContinuation { continuation in
                proxy.textRemoved(count: 1) { continuation.resume(returning: $0) }
            }
            guard case .value = try LLMReply<LLMAck>(jsonData: reply) else {
                Issue.record("the signal was not confirmed")
                return
            }
            #expect(await manager.keepsNothing)
        } else {
            connection.invalidate()
            await eventually("a lost connection kept the owner's text") { await manager.keepsNothing }
        }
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

    @Test(arguments: [false, true]) func firstActivationWaitsForAppliedGuard(retire: Bool) async throws {
        let entered = Recorder<Bool>()
        let release = DispatchSemaphore(value: 0)
        let harness = try await Harness(guardNow: {
            let first = entered.all.isEmpty
            entered.append(true)
            if first {
                if release.wait(timeout: .now() + waitLimit(.seconds(15)) / .seconds(1)) != .success {
                    Issue.record("fixture did not release the initial guard application")
                }
            }
            return .now
        })
        defer { release.signal() }
        let manager = harness.manager
        let gate = harness.gate
        let ping = PingResponder(kind: .llm, version: "1", build: "1")
        let responders = Recorder<LLMServiceResponder>()
        let cleanup = Recorder<Bool>()
        let delegate = ServiceListenerDelegate(
            makeResponder: {
                let responder = LLMServiceResponder(ping: ping, manager: manager, gate: gate) {
                    cleanup.append(true)
                }
                responders.append(responder)
                return responder
            },
            makeInterface: { NSXPCInterface(with: HaloLLMServiceXPC.self) })
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        defer {
            listener.invalidate()
            withExtendedLifetime(delegate) {}
        }
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: HaloLLMServiceXPC.self)
        connection.activate()
        defer { connection.invalidate() }
        let proxy = try #require(connection.remoteObjectProxy as? any HaloLLMServiceXPC)
        let activation = try ActivateRequest(spec: spec4B).jsonData()
        let (replies, reply) = AsyncStream<Data>.makeStream()

        proxy.setDictationGuard(held: true, sequence: 1)
        await eventually("initial guard application did not reach the gate") { !entered.all.isEmpty }
        proxy.activate(activation) {
            reply.yield($0)
            reply.finish()
        }
        // Ping bypasses the GPU guard. Its reply witnesses that this connection delivered the preceding RPC.
        await withCheckedContinuation { continuation in
            proxy.ping { _ in continuation.resume() }
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(harness.loader.architectureChecks.all.isEmpty, "manager entered before the guard was applied")
        #expect(!gate.flag.isHeld)

        if retire {
            // Call the same callback as invalidation, but keep the transport open to read the queued result.
            let responder = try #require(responders.all.first)
            responder.setDictationGuard(held: true, sequence: 2)
            responder.connectionEnded()
            responder.setDictationGuard(held: true, sequence: 3)
        }
        release.signal()
        var iterator = replies.makeAsyncIterator()
        let data = try #require(await iterator.next())
        let result = try LLMReply<SwitchOutcome>(jsonData: data)
        if retire {
            guard case .failure(.cancelled) = result else {
                Issue.record("retired connection admitted activation")
                return
            }
            await eventually("retired responder did not clean up") { cleanup.all == [true] }
            #expect(!gate.flag.isHeld)
            #expect(entered.all == [true], "a buffered hold reached the retired gate")
            #expect(harness.loader.architectureChecks.all.isEmpty)
        } else {
            guard case .value(.selected) = result else {
                Issue.record("activation did not run after guard admission")
                return
            }
            #expect(gate.flag.isHeld)
            #expect(harness.loader.architectureChecks.all == [spec4B.id])
        }
        #expect(harness.loader.loads.withLock { $0 }.isEmpty)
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
