import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloLLMEngine

/// The embedding model in the language model service (add-context-retrieval D8).
@Suite(.timeLimit(.minutes(1))) struct EmbeddingTests {
    private let embeddingSpec = fakeSpec("embedder", bytes: 350_000_000)

    private func request(
        _ texts: [String], _ purpose: EmbeddingPurpose = .passage, dimensions: Int = 4
    ) -> EmbeddingRequest {
        EmbeddingRequest(spec: embeddingSpec, texts: texts, purpose: purpose, dimensions: dimensions)
    }

    @Test func vectorsComeBackInOrderAndTheModelLoadsOnce() async throws {
        let h = try await Harness()
        let reply = try await h.manager.embed(request(["a", "bbb", "cc"]))
        #expect(reply.vectors(count: 3) == [[1, 0, 0, 0], [3, 0, 0, 0], [2, 0, 0, 0]])
        _ = try await h.manager.embed(request(["d"], .query))
        #expect(h.loader.loads.withLock { $0 } == [embeddingSpec.id])
    }

    @Test func malformedRequestsAreRefused() async throws {
        let h = try await Harness()
        let tooMany = [String](repeating: "a", count: EmbeddingRequest.maximumTexts + 1)
        for bad in [request([]), request(tooMany), request(["a"], dimensions: 0)] {
            await #expect(throws: LLMServiceError.malformedSpec) { try await h.manager.embed(bad) }
        }
        #expect(h.loader.loads.withLock { $0 }.isEmpty)
    }

    @Test func noStepStartsWhileDictationHoldsTheGate() async throws {
        let h = try await Harness()
        _ = try await h.manager.embed(request(["warm"]))
        let before = h.loader.embedSteps.all.count
        await h.gate.setGuard(held: true, sequence: 1)
        let manager = h.manager
        let held = request(["a", "b"])
        let task = Task { try await manager.embed(held) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.loader.embedSteps.all.count == before)
        await h.gate.setGuard(held: false, sequence: 2)
        _ = try await task.value
        #expect(h.loader.embedSteps.all.count > before)
    }

    @Test func aQuestionGoesAheadOfPassagesBeingIndexed() async throws {
        let h = try await Harness()
        h.loader.willEmbedStep.withLock { $0 = { Thread.sleep(forTimeInterval: 0.01) } }
        let manager = h.manager
        // 300 tokens each, so no two fit in one step.
        let passages = request([String](repeating: String(repeating: "p", count: 300), count: 20))
        let indexing = Task { try await manager.embed(passages) }
        await eventually { !h.loader.embedSteps.all.isEmpty }
        _ = try await manager.embed(request(["q"], .query))
        let atAnswer = h.loader.embedSteps.all
        #expect(atAnswer.last == [1] || atAnswer.dropLast().last == [1])
        #expect(atAnswer.count < 20)
        #expect(try await indexing.value.vectors(count: 20)?.count == 20)
    }

    @Test func cancellingStopsBeforeTheNextStep() async throws {
        let h = try await Harness()
        h.loader.willEmbedStep.withLock { $0 = { Thread.sleep(forTimeInterval: 0.01) } }
        let manager = h.manager
        let passages = request([String](repeating: String(repeating: "p", count: 300), count: 50))
        let task = Task { try await manager.embed(passages) }
        await eventually { !h.loader.embedSteps.all.isEmpty }
        await manager.cancel(requestID: passages.id)
        await #expect(throws: LLMServiceError.cancelled) { try await task.value }
        #expect(h.loader.embedSteps.all.count < 50)
    }

    @Test func theModelLeavesAfterIdlingAndUnderPressureWithoutTouchingTheLanguageModel() async throws {
        let clock = ManualClock()
        let h = try await Harness(clock: clock)
        let main = fakeSpec("main", bytes: 1_000_000_000)
        _ = await h.manager.activate(ActivateRequest(spec: main, loadNow: true))
        _ = try await h.manager.embed(request(["a"]))
        #expect(await h.residency() == [main.id: .main])

        await eventually { clock.sleeperCount >= 1 }
        let clears = h.cacheClears.all.count
        clock.advance(by: ModelManager.embedderIdle)
        await eventually { h.cacheClears.all.count > clears }
        _ = try await h.manager.embed(request(["b"]))
        #expect(h.loader.loads.withLock { $0.filter { $0 == embeddingSpec.id }.count } == 2)

        await h.manager.handlePressure(.warning)
        await h.manager.handlePressure(.normal)
        _ = try await h.manager.embed(request(["c"], .query))
        #expect(h.loader.loads.withLock { $0.filter { $0 == embeddingSpec.id }.count } == 3)
        #expect(await h.residency() == [main.id: .main])
    }

    @Test func aMemoryWarningHoldsPassagesButNotAQuestion() async throws {
        let clock = ManualClock()
        let h = try await Harness(clock: clock)
        let manager = h.manager
        await manager.handlePressure(.warning)
        let passages = request(["aaa"])
        let cancelled = request(["bbbbb"])
        let waiting = Task { try await manager.embed(passages) }
        let dropped = Task { try await manager.embed(cancelled) }
        _ = try await manager.embed(request(["q"], .query))
        dropped.cancel()
        await #expect(throws: LLMServiceError.cancelled) { try await dropped.value }
        #expect(h.loader.embedSteps.all == [[1]])

        let sleepers = clock.sleeperCount
        await manager.handlePressure(.normal)
        await eventually { clock.sleeperCount > sleepers }
        clock.advance(by: ModelManager.normalResume)
        _ = try await waiting.value
        #expect(h.loader.embedSteps.all == [[1], [3]])
    }

    @Test func theServiceStaysOpenWhileTheEmbedderIsLoaded() async throws {
        let h = try await Harness()
        _ = try await h.manager.embed(request(["a"]))
        #expect(h.transaction.events.all == ["begin"])
        await h.manager.unload()
        #expect(h.transaction.events.all == ["begin", "end"])
    }
}
