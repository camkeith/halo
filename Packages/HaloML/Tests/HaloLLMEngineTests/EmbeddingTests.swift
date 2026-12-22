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

    /// A 16 GB Mac where `main` fits only once the search model has given its memory back.
    private func tightHarness(_ clock: ManualClock) async throws -> Harness {
        let h = try await Harness(gibibytes: 16, clock: clock)
        h.memory.free.withLock { $0 = 4_000_000_000 }
        return h
    }

    /// Runs `body` while the fake memory returns to 4 GB as soon as the manager clears the cache after `clears`.
    private func whileFreeing<T: Sendable>(
        _ h: Harness, _ clock: ManualClock, _ body: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        h.memory.free.withLock { $0 = 3_650_000_000 }
        let clears = h.cacheClears.all.count
        let done = Mutex(false)
        let task = Task {
            defer { done.withLock { $0 = true } }
            return try await body()
        }
        for _ in 0..<500 where !done.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(10))
            if h.cacheClears.all.count > clears { h.memory.free.withLock { $0 = 4_000_000_000 } }
            if clock.sleeperCount > 0 { clock.advance(by: .seconds(1)) }
        }
        return try await task.value
    }

    @Test func aLanguageModelThatNeedsTheMemoryLoadsAfterAQuestion() async throws {
        let clock = ManualClock()
        let h = try await tightHarness(clock)
        let main = fakeSpec("main", bytes: 2_700_000_000)
        _ = await h.manager.activate(ActivateRequest(spec: main, loadNow: false))
        _ = try await h.manager.embed(request(["q"], .query))
        let manager = h.manager
        _ = try await whileFreeing(h, clock) {
            try await manager.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        }
        #expect(await h.residency() == [main.id: .main])
    }

    @Test(arguments: [ModelSlot.main, .second]) func choosingAModelIsNotRefusedForTheSearchModelsMemory(
        slot: ModelSlot
    ) async throws {
        let clock = ManualClock()
        let h = try await tightHarness(clock)
        _ = try await h.manager.embed(request(["q"], .query))
        let manager = h.manager
        let spec = fakeSpec("chosen", bytes: 2_700_000_000)
        let outcome = try await whileFreeing(h, clock) {
            await manager.activate(ActivateRequest(spec: spec, slot: slot, loadNow: true))
        }
        guard case .ready = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(await h.residency() == [spec.id: slot])
        #expect(h.cacheClears.all.count >= 1)
    }

    /// Passages that wait for their turn hold the weights until they end, so they end when the memory is needed.
    @Test func passagesWaitingForTheirTurnGiveTheMemoryBack() async throws {
        let clock = ManualClock()
        let h = try await tightHarness(clock)
        let main = fakeSpec("main", bytes: 2_700_000_000)
        _ = await h.manager.activate(ActivateRequest(spec: main, loadNow: false))
        h.loader.willEmbedStep.withLock { $0 = { Thread.sleep(forTimeInterval: 0.005) } }
        let manager = h.manager
        let passages = request([String](repeating: String(repeating: "p", count: 300), count: 60))
        let indexing = Task { try await manager.embed(passages) }
        await eventually { !h.loader.embedSteps.all.isEmpty }
        _ = try await whileFreeing(h, clock) {
            try await manager.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        }
        // Not `cancelled`: the index waits longer after that.
        #expect(Self.isMemoryRefusal(await indexing.result))
        #expect(h.loader.embedSteps.all.count < 60)
    }

    private static func isMemoryRefusal(_ result: Result<EmbeddingReply, any Error>) -> Bool {
        if case .failure(LLMServiceError.notEnoughMemory) = result { true } else { false }
    }

    /// Both are background work and take turns, so a summary does not wait for the end of the indexing, and neither
    /// model unloads the other when both fit (add-meeting-notes).
    @Test func aSummaryStartsWhileIndexingRuns() async throws {
        let h = try await Harness()
        _ = await h.manager.activate(ActivateRequest(spec: fakeSpec("main", bytes: 2_700_000_000), loadNow: true))
        h.loader.willEmbedStep.withLock { $0 = { Thread.sleep(forTimeInterval: 0.002) } }
        let manager = h.manager
        let indexing = Task {
            while !Task.isCancelled { _ = try await manager.embed(request(["p", "pp"])) }
        }
        await eventually { !h.loader.embedSteps.all.isEmpty }
        let summary = try await manager.generate(
            LLMRequest(role: .notes, messages: userMessage("hi"), maxTokens: 4))
        #expect(summary.stats.generatedTokens > 0)
        let steps = h.loader.embedSteps.all.count
        await eventually { h.loader.embedSteps.all.count > steps }
        indexing.cancel()
        _ = await indexing.result
        #expect(h.loader.loads.withLock { $0.sorted() } == [embeddingSpec.id, "test/main"])
    }

    /// A summary waiting for memory unloads the search model only when that makes room, and only once.
    @Test(arguments: [(1_100_000_000 as Int64, 1), (1_200_000_000, 2)])
    func aWaitingSummaryDoesNotKeepUnloadingTheSearchModel(free: Int64, loads: Int) async throws {
        let clock = ManualClock()
        let h = try await Harness(gibibytes: 16, clock: clock)
        _ = await h.manager.activate(
            ActivateRequest(spec: fakeSpec("main", bytes: 2_700_000_000), loadNow: true))
        let small = fakeSpec("small-embedder", bytes: 100_000_000)
        func embed() async throws {
            _ = try await h.manager.embed(
                EmbeddingRequest(spec: small, texts: ["p"], purpose: .passage, dimensions: 4))
        }
        func loaded() -> Int { h.loader.loads.withLock { $0.filter { $0 == small.id }.count } }
        h.memory.free.withLock { $0 = 1_200_000_000 }
        try await embed()
        h.memory.free.withLock { $0 = free }
        let manager = h.manager
        let steps = h.log.all.count
        let summary = Task {
            try await manager.generate(
                LLMRequest(role: .notes, messages: userMessage("hi"), maxTokens: 4_000))
        }
        await eventually { clock.sleeperCount > 0 }
        for _ in 0..<5 {
            try await embed()
            clock.advance(by: .seconds(1))
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(h.log.all.count == steps)
        #expect(loaded() == loads)
        summary.cancel()
        _ = await summary.result
    }

    /// The same for a check of a new model, also while no main model is loaded.
    @Test(arguments: [(1_000_000_000 as Int64, 1), (3_750_000_000, 2)])
    func aWaitingCheckDoesNotKeepUnloadingTheSearchModel(free: Int64, loads: Int) async throws {
        let clock = ManualClock()
        let h = try await Harness(gibibytes: 16, clock: clock)
        let small = fakeSpec("small-embedder", bytes: 100_000_000)
        func embed() async throws {
            _ = try await h.manager.embed(
                EmbeddingRequest(spec: small, texts: ["p"], purpose: .passage, dimensions: 4))
        }
        h.memory.free.withLock { $0 = 4_000_000_000 }
        try await embed()
        h.memory.free.withLock { $0 = free }
        let manager = h.manager
        let spec = fakeSpec("checked", bytes: 2_700_000_000)
        let check = Task { try await manager.quickCheck(spec) }
        await eventually { clock.sleeperCount > 0 }
        h.memory.free.withLock { $0 = max($0, 1_300_000_000) }
        for _ in 0..<5 {
            try await embed()
            clock.advance(by: .seconds(1))
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(h.loader.loads.withLock { $0.filter { $0 == small.id }.count } == loads)
        #expect(!h.loader.loads.withLock { $0.contains(spec.id) })
        check.cancel()
        _ = await check.result
    }

    /// A question's search never waits for memory, so what the last answer left must not turn it into word search. With
    /// room for both, the kept states stay for the question itself.
    @Test(arguments: [true, false]) func theSearchModelTakesTheKeptMemoryOnlyWhenItNeedsIt(fits: Bool) async throws {
        let h = try await Harness()
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        var ask = LLMRequest(role: .agent, messages: userMessage(String(repeating: "a", count: 1_200)), maxTokens: 4)
        ask.removals = 0
        _ = try await h.manager.generate(ask)
        #expect(await !h.manager.keepsNothing)
        if !fits {
            h.memory.free.withLock { $0 = 0 }
            h.onCacheClear.run.withLock { $0 = { [memory = h.memory] in memory.free.withLock { $0 = 1 << 40 } } }
        }
        #expect(try await h.manager.embed(request(["q"], .query)).vectors(count: 1)?.count == 1)
        #expect(await h.manager.keepsNothing == !fits)
    }

    /// Word search answers at once instead of after a wait for memory that a question cannot use.
    @Test func aQuestionDoesNotWaitForMemory() async throws {
        let clock = ManualClock()
        let h = try await tightHarness(clock)
        h.memory.free.withLock { $0 = 1_000_000_000 }
        let manager = h.manager
        let question = request(["q"], .query)
        let asked = Task { try await manager.embed(question) }
        await eventually { await manager.waitingJobs == 0 }
        #expect(Self.isMemoryRefusal(await asked.result))
        #expect(clock.sleeperCount == 0)
        h.memory.free.withLock { $0 = 4_000_000_000 }
        _ = try await manager.embed(request(["q"], .query))
    }

    @Test func criticalPressureEndsPassagesAsCancelled() async throws {
        let h = try await Harness()
        h.loader.willEmbedStep.withLock { $0 = { Thread.sleep(forTimeInterval: 0.01) } }
        let manager = h.manager
        let passages = request([String](repeating: String(repeating: "p", count: 300), count: 60))
        let indexing = Task { try await manager.embed(passages) }
        await eventually { !h.loader.embedSteps.all.isEmpty }
        await manager.handlePressure(.critical)
        await #expect(throws: LLMServiceError.cancelled) { try await indexing.value }
    }

    @Test func theServiceStaysOpenWhileTheEmbedderIsLoaded() async throws {
        let h = try await Harness()
        _ = try await h.manager.embed(request(["a"]))
        #expect(h.transaction.events.all == ["begin"])
        await h.manager.unload()
        #expect(h.transaction.events.all == ["begin", "end"])
    }
}
