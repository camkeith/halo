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

    init() async throws {
        harness = try await Harness()
        let responder = LLMServiceResponder(
            ping: PingResponder(kind: .llm, version: "1", build: "1"), manager: harness.manager, gate: harness.gate)
        // As `Services/HaloLLM/main.swift` builds it, with the stream sink's interface (add-ask D4).
        delegate = ServiceListenerDelegate(
            responder: responder, makeInterface: { NSXPCInterface(with: HaloLLMServiceXPC.self) },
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

    @Test func askStreamDoesNotLogGenerationTokenCounts() async throws {
        #expect(try await client.activate(ActivateRequest(spec: spec4B, loadNow: true)) != .selected)

        var request = LLMRequest(role: .agent, messages: userMessage("Synthetic private Ask words"), maxTokens: 4)
        request.expectedModelID = spec4B.id
        let result = try await client.generateStreaming(request) { _ in }
        #expect(result.stats.generatedTokens > 0)
        _ = try await client.generate(
            LLMRequest(role: .rewrite, messages: userMessage("Ordinary control"), maxTokens: 4))

        let lines = harness.generationDiagnostics.all
        #expect(lines.contains { $0.contains("role=rewrite") && $0.contains("generatedTokens=") })
        #expect(lines.contains { $0.hasPrefix("llmStep role=rewrite") })
        #expect(lines.contains("llmFirstToken role=rewrite"))
        #expect(!lines.contains { $0.contains("role=agent") })
        #expect(!lines.contains { $0.contains("Synthetic private Ask words") || $0.contains("OK") })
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

    #if DEBUG
        @Test func simulatedPressureReachesTheHandler() async throws {
            let client = client
            _ = try await client.status()
            await client.simulatePressure(.warning)
            await eventually { (try? await client.status().pressure) == .warning }
        }
    #endif
}
