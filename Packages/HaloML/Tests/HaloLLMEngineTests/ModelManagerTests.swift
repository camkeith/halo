import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloLLMEngine

/// Blocks callers of `wait()` until `open()`.
final class Gate: Sendable {
    private let state = Mutex<(isOpen: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state in
                if state.isOpen { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state in
            state.isOpen = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

let spec4B = fakeSpec("4b", bytes: 3_000_000_000)
let spec9B = fakeSpec("9b", bytes: 6_000_000_000)

/// Scheduling, admission, the switch transaction, beside or borrow and the transaction hook over fakes
/// (add-llm-service D6, D8, D12, task 6.3).
@Suite(.timeLimit(.minutes(1))) struct ModelManagerTests {
    @Test func interactiveRunsBeforeQueuedBackground() async throws {
        let manager = try await Harness().manager
        let gate = Gate()
        let order = Mutex<[String]>([])

        let firstJob: @Sendable () async throws -> Void = {
            order.withLock { $0.append("bg start") }
            await gate.wait()
            order.withLock { $0.append("bg end") }
        }
        let interactiveJob: @Sendable () async throws -> Void = {
            order.withLock { $0.append("interactive") }
        }
        let secondBackgroundJob: @Sendable () async throws -> Void = {
            order.withLock { $0.append("bg2") }
        }

        let first = Task { try await manager.submit(.background, firstJob) }
        await eventually { order.withLock { $0 } == ["bg start"] }

        let interactive = Task { try await manager.submit(.interactive, interactiveJob) }
        let secondBackground = Task { try await manager.submit(.background, secondBackgroundJob) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(order.withLock { $0 } == ["bg start"])

        gate.open()
        try await first.value
        try await interactive.value
        try await secondBackground.value
        #expect(order.withLock { $0 } == ["bg start", "bg end", "interactive", "bg2"])
    }

    @Test func twoJobsNeverOverlap() async throws {
        let manager = try await Harness().manager
        let state = Mutex((active: 0, maxActive: 0))
        let gate = Gate()

        let aJob: @Sendable () async throws -> Void = {
            state.withLock {
                $0.active += 1
                $0.maxActive = max($0.maxActive, $0.active)
            }
            await gate.wait()
            state.withLock { $0.active -= 1 }
        }
        let bJob: @Sendable () async throws -> Void = {
            state.withLock {
                $0.active += 1
                $0.maxActive = max($0.maxActive, $0.active)
            }
            state.withLock { $0.active -= 1 }
        }

        let a = Task { try await manager.submit(.interactive, aJob) }
        await eventually { state.withLock { $0.active } == 1 }
        let b = Task { try await manager.submit(.interactive, bJob) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(state.withLock { $0.maxActive } == 1)
        gate.open()
        try await a.value
        try await b.value
        #expect(state.withLock { $0.maxActive } == 1)
    }

    @Test func interactivePreemptsBackgroundAtAStepBoundaryAndBackgroundResumes() async throws {
        let h = try await Harness()
        #expect(await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true)) != .selected)
        let before = h.log.all.count
        let background = h.log.runnerCount + 1
        h.log.stepSeconds.withLock { $0 = 0.01 }
        let manager = h.manager
        let notes = Task {
            try await manager.generate(
                LLMRequest(role: .notes, messages: userMessage(String(repeating: "a", count: 3_000)), maxTokens: 4))
        }
        await eventually { h.log.steps(of: background).count >= 1 }
        let agent = try await manager.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        let notesResult = try await notes.value

        #expect(agent.text == "OK")
        #expect(agent.finish == .stop)
        #expect(notesResult.finish == .stop)
        #expect(notesResult.stats.preemptions >= 1)
        var order: [String] = []
        for step in h.log.all.dropFirst(before) {
            let name = step.runner == background ? "bg" : "interactive"
            if order.last != name { order.append(name) }
        }
        #expect(order == ["bg", "interactive", "bg"])
    }

    @Test func aBackgroundRequestWaitingForMemoryDoesNotBlockInteractiveWork() async throws {
        let clock = ManualClock()
        let h = try await Harness(clock: clock)
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        // Room for a short interactive request beside the 1 GiB margin, not for a 50k-token notes prefill.
        h.memory.free.withLock { $0 = (1 << 30) + 250_000_000 }
        let manager = h.manager
        let notes = Task {
            try await manager.generate(
                LLMRequest(role: .notes, messages: userMessage(String(repeating: "a", count: 50_000)), maxTokens: 4))
        }
        await eventually { clock.sleeperCount >= 1 }
        let agent = try await manager.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        #expect(agent.text == "OK")

        h.memory.free.withLock { $0 = 1 << 40 }
        clock.advance(by: .seconds(1))
        #expect(try await notes.value.finish == .stop)
    }

    @Test func aSelectionDuringASwitchWaitsForTheSwitch() async throws {
        let h = try await Harness()
        await h.gate.setGuard(held: true, sequence: 1)
        let manager = h.manager
        let first = Task { await manager.activate(ActivateRequest(spec: spec4B, loadNow: true)) }
        try await Task.sleep(for: .milliseconds(50))
        // Nothing is resident while the switch waits, but the service is not idle, so this is a switch too.
        let second = Task { await manager.activate(ActivateRequest(spec: spec9B)) }
        try await Task.sleep(for: .milliseconds(50))
        await h.gate.setGuard(held: false, sequence: 2)
        guard case .ready = await first.value, case .ready = await second.value else {
            Issue.record("both switches should load")
            return
        }
        #expect(await h.residency() == [spec9B.id: .main])
        let result = try await manager.generate(LLMRequest(role: .rewrite, messages: userMessage("hi"), maxTokens: 4))
        #expect(result.stats.modelID == spec9B.id)
    }

    @Test func aCheckThatEndsEarlyUnloadsItsModel() async throws {
        let h = try await Harness()
        h.log.stepSeconds.withLock { $0 = 0.005 }
        let manager = h.manager
        let check = Task { try await manager.speedCheck(spec9B) }
        // The load makes three runners (warm-up and calibration); the speed check's warm-up is the fourth.
        await eventually { h.log.runnerCount >= 5 }
        check.cancel()
        await #expect(throws: (any Error).self) { try await check.value }
        #expect(await h.residency().isEmpty)
        #expect(h.transaction.events.all.last == "end")
    }

    @Test func aFailedLoadRollsBackToThePreviousModel() async throws {
        let h = try await Harness()
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        h.loader.failing.withLock { _ = $0.insert(spec9B.id) }
        let outcome = await h.manager.activate(ActivateRequest(spec: spec9B, loadNow: true))
        #expect(outcome == .refused(.loadFailed(spec9B.id)))
        #expect(await h.residency() == [spec4B.id: .main])
        #expect(h.loader.loads.withLock { $0 } == [spec4B.id, spec4B.id])
    }

    @Test func tooLittleMemoryQueuesTheSwitch() async throws {
        let h = try await Harness()
        h.memory.free.withLock { $0 = 1 << 30 }
        let outcome = await h.manager.activate(ActivateRequest(spec: spec9B, loadNow: true))
        #expect(outcome == .queued(neededBytes: 6_000_000_000, freeBytes: 1 << 30))
        #expect(h.loader.loads.withLock { $0 }.isEmpty)
        #expect(await h.residency().isEmpty)
    }

    @Test func choosingWithNothingResidentSelectsWithoutALoad() async throws {
        let h = try await Harness()
        #expect(await h.manager.activate(ActivateRequest(spec: spec4B)) == .selected)
        #expect(h.loader.loads.withLock { $0 }.isEmpty)
        let result = try await h.manager.generate(
            LLMRequest(role: .rewrite, messages: userMessage("hi"), maxTokens: 4))
        #expect(result.text == "OK")
        #expect(result.stats.modelID == spec4B.id)
        #expect(h.loader.loads.withLock { $0 } == [spec4B.id])
    }

    @Test func loadTimeEndsWhenTheModelIsResident() async throws {
        // Every step takes 1 s. The load's warm-up and calibration steps count; the request's own runner, the last
        // one made, never does (task 9.5).
        let clock = ManualClock()
        let h = try await Harness(clock: clock)
        h.log.onStep.withLock { $0 = { _, _ in clock.advance(by: .seconds(1)) } }
        #expect(await h.manager.activate(ActivateRequest(spec: spec4B)) == .selected)
        let result = try await h.manager.generate(
            LLMRequest(role: .rewrite, messages: userMessage("hi"), maxTokens: 4))
        #expect(h.loader.loads.withLock { $0 } == [spec4B.id])
        let generationSteps = h.log.steps(of: h.log.runnerCount).count
        #expect(generationSteps >= 2)
        #expect(result.stats.loadMilliseconds == (h.log.all.count - generationSteps) * 1_000)
    }

    @Test func aSecondModelBorrowsTheMainSlotAndReturnsItAfterFiveMinutes() async throws {
        let clock = ManualClock()
        let h = try await Harness(gibibytes: 16, clock: clock)
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        let outcome = await h.manager.activate(ActivateRequest(spec: spec9B, slot: .second, loadNow: true))
        guard case .ready(_, let beside) = outcome else {
            Issue.record("the second model did not load: \(outcome)")
            return
        }
        #expect(!beside)
        #expect(await h.residency() == [spec9B.id: .second])
        let ask = try await h.manager.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        #expect(ask.stats.modelID == spec9B.id)

        await eventually { clock.sleeperCount >= 1 }
        clock.advance(by: .seconds(299))
        try await Task.sleep(for: .milliseconds(50))
        #expect(await h.residency() == [spec9B.id: .second])
        clock.advance(by: .seconds(1))
        await eventually { await h.residency() == [spec4B.id: .main] }
    }

    @Test func aCheckThatDoesNotFitBesideWaitsForAnIdleMainModel() async throws {
        let clock = ManualClock()
        let h = try await Harness(gibibytes: 16, clock: clock)
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        let manager = h.manager
        let check = Task { try await manager.quickCheck(spec9B) }
        await eventually { clock.sleeperCount >= 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await h.residency() == [spec4B.id: .main])
        #expect(h.loader.loads.withLock { $0 } == [spec4B.id])

        clock.advance(by: .seconds(300))
        let result = try await check.value
        #expect(result.passed)
        #expect(h.loader.loads.withLock { $0 } == [spec4B.id, spec9B.id])
        #expect(await h.residency().isEmpty)
    }

    /// With nothing loaded and too little memory a check ends, so a question that waits for it can say why. It loads
    /// nothing, also once dictation lets go.
    @Test func aCheckWithoutMemoryEndsAfterItsWait() async throws {
        let clock = ManualClock()
        let h = try await Harness(gibibytes: 16, clock: clock)
        h.memory.free.withLock { $0 = 1_000_000_000 }
        let manager = h.manager
        let start = clock.now()
        let check = Task { try await manager.quickCheck(spec9B) }
        while clock.now() - start < ModelManager.checkMemoryWait {
            await eventually { clock.sleeperCount >= 1 }
            clock.advance(by: ModelManager.memoryPoll)
        }
        let needed = spec9B.files.reduce(Int64(0)) { $0 + $1.size }
        await #expect(throws: LLMServiceError.notEnoughMemory(neededBytes: needed, freeBytes: 1_000_000_000)) {
            try await check.value
        }
        #expect(h.loader.loads.withLock { $0 }.isEmpty)
        // A question may wait for one other model's check and then its own.
        #expect(ModelManager.checkMemoryWait * 2 <= ModelManager.interactiveMemoryWait)

        h.memory.free.withLock { $0 = 1 << 40 }
        #expect(try await manager.quickCheck(spec9B).passed)
        #expect(await h.residency().isEmpty)
    }

    /// Review finding: MLX's cache is cleared after a prompt over 8,000 tokens and kept after a short one (D10).
    @Test func theCacheIsClearedAfterALongPromptOnly() async throws {
        let h = try await Harness()
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        let before = h.cacheClears.all.count
        _ = try await h.manager.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        #expect(h.cacheClears.all.count == before)
        let long = userMessage(String(repeating: "a", count: MemoryPolicy.clearCacheAbovePromptTokens + 1))
        _ = try await h.manager.generate(LLMRequest(role: .agent, messages: long, maxTokens: 4))
        #expect(h.cacheClears.all.count == before + 1)
    }

    // MARK: Continuing from the last Ask prompt (speed-up-answers D3 to D6)

    /// The prompt tokens the fake model read for a request with this much text.
    private func prefilled(
        _ h: Harness, _ characters: Int, role: ModelRole = .agent, removals: Int? = 0
    ) async throws -> Int {
        let before = h.log.all.count
        var request = LLMRequest(
            role: role, messages: userMessage(String(repeating: "a", count: characters)), maxTokens: 4)
        request.removals = removals
        #expect(try await h.manager.generate(request).text == "OK")
        return h.log.all.dropFirst(before).reduce(0) {
            if case .prefill(_, let tokens) = $1 { $0 + tokens } else { $0 }
        }
    }

    private func ready(clock: ManualClock? = nil) async throws -> Harness {
        let h = try await Harness(clock: clock)
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        return h
    }

    /// The kept states go at a memory warning, when memory is short and with their model. No other work touches them.
    @Test func anAskStepContinuesFromTheLastPrompt() async throws {
        let h = try await ready()
        let whole = try await prefilled(h, 1_200)
        #expect(whole > 1_200)
        #expect(try await prefilled(h, 1_200) == whole % 512)
        #expect(try await prefilled(h, 1_200, role: .notes) == whole)
        #expect(try await prefilled(h, 1_200, role: .rewrite) == whole)
        // Without a count a request uses nothing and leaves nothing.
        #expect(try await prefilled(h, 1_200, removals: nil) == whole)
        #expect(try await prefilled(h, 1_100, removals: nil) == whole - 100)
        #expect(try await prefilled(h, 1_200) == whole % 512)

        let clears = h.cacheClears.all.count
        await h.manager.handlePressure(.warning)
        #expect(h.cacheClears.all.count == clears + 1)
        #expect(try await prefilled(h, 1_200) == whole)
        #expect(try await prefilled(h, 1_200) == whole % 512)

        // Room for the request and the margin, but not for the states too: it neither waits nor keeps.
        h.memory.free.withLock { $0 = (1 << 30) + 250_000_000 }
        #expect(try await prefilled(h, 1_200) == whole)
        #expect(try await prefilled(h, 1_200) == whole)
        h.memory.free.withLock { $0 = 1 << 40 }
        #expect(try await prefilled(h, 1_200) == whole)
        #expect(try await prefilled(h, 1_200) == whole % 512)

        _ = await h.manager.activate(ActivateRequest(spec: spec9B, loadNow: true))
        #expect(try await prefilled(h, 1_200) == whole)
    }

    /// Memory the kept states hold never decides which model is loaded: they go before the free memory is read.
    @Test func loadingAnotherModelDropsWhatIsKeptFirst() async throws {
        let h = try await ready()
        _ = try await prefilled(h, 1_200)
        let clears = h.cacheClears.all.count
        let outcome = await h.manager.activate(ActivateRequest(spec: spec9B, slot: .second, loadNow: true))
        guard case .ready(_, beside: true) = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(h.cacheClears.all.count == clears + 1)
        _ = await h.manager.activate(ActivateRequest(spec: spec9B, slot: .second, loadNow: true))
        #expect(h.cacheClears.all.count == clears + 1)
    }

    /// The same for the model a question names.
    @Test func aQuestionForAnotherModelIsDecidedWithoutWhatIsKept() async throws {
        let h = try await ready()
        _ = try await prefilled(h, 1_200)
        h.memory.free.withLock { $0 = 0 }
        h.onCacheClear.run.withLock { $0 = { [memory = h.memory] in memory.free.withLock { $0 = 1 << 40 } } }
        let other = try #require(ModelRegistry.languageModels.first)
        var request = Self.ask(maxTokens: 4)
        request.expectedModelID = other.id
        #expect(try await h.manager.generate(request).text == "OK")
        #expect(await h.residency() == [spec4B.id: .main, other.id: .second])
    }

    /// A request that does not fit takes the kept states' memory before it waits.
    @Test func aRequestTakesTheKeptMemoryBeforeItWaits() async throws {
        let clock = ManualClock()
        let h = try await ready(clock: clock)
        let whole = try await prefilled(h, 1_200)
        h.memory.free.withLock { $0 = 0 }
        h.onCacheClear.run.withLock { $0 = { [memory = h.memory] in memory.free.withLock { $0 = 1 << 40 } } }
        #expect(try await prefilled(h, 1_200, role: .rewrite) == whole)
        #expect(try await prefilled(h, 1_200) == whole)
    }

    @Test func whatIsKeptGoesFiveMinutesAfterTheLastReply() async throws {
        let clock = ManualClock()
        let h = try await ready(clock: clock)
        let whole = try await prefilled(h, 1_200)
        #expect(ModelManager.reuseIdle == .seconds(300))
        await eventually { clock.sleeperCount == 1 }
        clock.advance(by: .seconds(299))
        #expect(try await prefilled(h, 1_200) == whole % 512)

        // That reply started the time again; a draft, which asks for no text, does not.
        await eventually { clock.sleeperCount == 1 }
        clock.advance(by: .seconds(299))
        var draft = LLMRequest(role: .agent, messages: userMessage("Hello"), maxTokens: 0)
        draft.expectedModelID = spec4B.id
        draft.removals = 0
        _ = try await h.manager.generate(draft)
        // Nor does one that names no model, nor any request that carries no count or is not a question.
        draft.id = UUID()
        draft.expectedModelID = nil
        _ = try await h.manager.generate(draft)
        _ = try await prefilled(h, 1_200, removals: nil)
        _ = try await prefilled(h, 1_200, role: .rewrite)
        _ = try await prefilled(h, 1_200, role: .notes)
        let clears = h.cacheClears.all.count
        clock.advance(by: .seconds(1))
        await eventually { h.cacheClears.all.count == clears + 1 }
        #expect(await h.residency() == [spec4B.id: .main])
        #expect(try await prefilled(h, 1_200) == whole)
    }

    /// A cancelled question may have kept its prompt already, so it starts the five minutes too.
    @Test func aCancelledQuestionStartsTheFiveMinutes() async throws {
        let clock = ManualClock()
        let h = try await Self.streaming(clock: clock)
        // Long enough to keep a whole step.
        var request = Self.ask(String(repeating: "a", count: 1_200), maxTokens: 2_000)
        request.removals = 0
        let (manager, sent) = (h.manager, request)
        let before = h.log.all.count
        h.log.stepSeconds.withLock { $0 = 0.001 }
        let asking = Task { try await manager.generate(sent) }
        await eventually { h.log.all.count > before + 3 }
        await manager.cancel(requestID: request.id)
        #expect(try await asking.value.finish == .cancelled)
        await eventually { clock.sleeperCount == 1 }
        let clears = h.cacheClears.all.count
        clock.advance(by: .seconds(300))
        await eventually { h.cacheClears.all.count == clears + 1 }
    }

    /// Audit code-r3: a question cancelled before its turn read nothing, so the time still counts from the last
    /// reply. Otherwise pressing Stop on queued questions would keep a state without end.
    @Test func aQuestionCancelledBeforeItsTurnLeavesTheFiveMinutes() async throws {
        let clock = ManualClock()
        let h = try await ready(clock: clock)
        _ = try await prefilled(h, 1_200)
        #expect(await !h.manager.keepsNothing)
        await eventually { clock.sleeperCount == 1 }
        clock.advance(by: .seconds(240))

        let manager = h.manager
        let (held, turn) = (Gate(), Gate())
        let busy = Task {
            try await manager.submit(.interactive) {
                held.open()
                await turn.wait()
            }
        }
        await held.wait()
        var request = Self.ask(String(repeating: "a", count: 1_200), maxTokens: 4)
        request.removals = 0
        let queued = Task { [request] in try await manager.generate(request) }
        await eventually { await manager.waitingJobs == 1 }
        await manager.cancel(requestID: request.id)
        #expect(try await queued.value.finish == .cancelled)
        turn.open()
        try await busy.value

        #expect(await !manager.keepsNothing)
        clock.advance(by: .seconds(61))
        await eventually { await manager.keepsNothing }
    }

    /// A question from before a removal can end long after one from after it. It leaves nothing, so what the newer one
    /// left still goes five minutes after that one ended (audit ask-engine 1, note 1).
    @Test func aQuestionFromBeforeARemovalLeavesTheFiveMinutes() async throws {
        let clock = ManualClock()
        let h = try await ready(clock: clock)
        let manager = h.manager
        func question(_ letter: Character, removals: Int) -> LLMRequest {
            var request = Self.ask(String(repeating: letter, count: 1_200), maxTokens: 4)
            request.removals = removals
            return request
        }
        // Dictation holds the old question right after it began to read, so it has the count from before the removal.
        await h.gate.setGuard(held: true, sequence: 1)
        let (old, new) = (question("a", removals: 0), question("b", removals: 1))
        let running = Task { try await manager.generate(old) }
        await eventually { await h.gate.waiterCount == 1 }
        await manager.textRemoved(count: 1)
        await h.gate.setGuard(held: false, sequence: 2)
        #expect(try await running.value.text == "OK")
        #expect(await manager.keepsNothing)
        #expect(clock.sleeperCount == 0)

        #expect(try await manager.generate(new).text == "OK")
        #expect(await !manager.keepsNothing)
        await eventually { clock.sleeperCount == 1 }
        clock.advance(by: .seconds(299))
        // Another one with the old count ends now, one second before the five minutes do.
        #expect(try await manager.generate(question("c", removals: 0)).text == "OK")
        #expect(await !manager.keepsNothing)
        clock.advance(by: .seconds(1))
        await eventually("an old question held what is kept") { await manager.keepsNothing }
    }

    /// Text that was removed is gone from what is kept, and a prompt that had read it leaves nothing.
    @Test func removedTextLeavesNothingBehind() async throws {
        let h = try await ready()
        let whole = try await prefilled(h, 1_200)
        let clears = h.cacheClears.all.count
        await h.manager.textRemoved(count: 1)
        #expect(h.cacheClears.all.count == clears + 1)
        #expect(try await prefilled(h, 1_200, removals: 1) == whole)
        #expect(try await prefilled(h, 1_200, removals: 1) == whole % 512)

        // A question that began to read before the removal, and arrives after it.
        #expect(try await prefilled(h, 1_200, removals: 0) == whole)
        #expect(h.cacheClears.all.count == clears + 2)

        // One that arrives before the signal does its work.
        #expect(try await prefilled(h, 1_200, removals: 2) == whole)
        #expect(h.cacheClears.all.count == clears + 3)
        #expect(try await prefilled(h, 1_200, removals: 2) == whole % 512)
    }

    /// The signal comes while a question is being answered and another one waits for its turn.
    @Test func aRunningAndAWaitingQuestionLeaveNothingAfterARemoval() async throws {
        let h = try await Self.streaming()
        h.log.stepSeconds.withLock { $0 = 0.001 }
        let requests = (0..<2).map { _ in
            var request = Self.ask(String(repeating: "a", count: 1_200), maxTokens: 100)
            request.removals = 0
            return request
        }
        let before = h.log.all.count
        let running = await Self.startTogether(h, requests)
        await eventually { h.log.all.count > before + 8 }
        await h.manager.textRemoved(count: 1)
        let clears = h.cacheClears.all.count
        for task in running { _ = try await task.value }
        #expect(h.cacheClears.all.count == clears + 2)
        #expect(await h.manager.keepsNothing)
    }

    /// Audit N4: the connection ends while a question is being read and before it kept anything. Dropping must also
    /// stop that question from keeping its state when it ends.
    @Test func aQuestionBeingReadWhenTheConnectionEndsKeepsNothing() async throws {
        let h = try await Self.streaming()
        let (entered, proceed) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let first = h.log.all.count + 1
        h.log.onStep.withLock {
            $0 = { _, count in
                if count == first {
                    entered.signal()
                    proceed.wait()
                }
            }
        }
        var request = Self.ask(String(repeating: "a", count: 1_200), maxTokens: 4)
        request.removals = 0
        let manager = h.manager
        let asking = Task { [request] in try await manager.generate(request) }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                entered.wait()
                continuation.resume()
            }
        }
        // The first step ends at token 512 and keeps nothing; the guard holds the question before the second.
        await h.gate.setGuard(held: true, sequence: 1)
        proceed.signal()
        await manager.dropKept()
        await h.gate.setGuard(held: false, sequence: 2)
        #expect(try await asking.value.finish == .length)
        #expect(h.log.checkpoints.withLock { $0 } == 0)
        #expect(await manager.keepsNothing)
    }

    /// Audit run-1 and run-2: a question that waits for its turn, here behind a request that dictation holds, does not
    /// hold what is kept past five minutes after the last reply. It starts after the drop, so it reads its whole prompt
    /// and keeps its own state, whose reply starts the five minutes again.
    @Test func aWaitingQuestionDoesNotStopTheFiveMinutes() async throws {
        let clock = ManualClock()
        let h = try await ready(clock: clock)
        let whole = try await prefilled(h, 1_200)
        await eventually { clock.sleeperCount == 1 }
        await h.gate.setGuard(held: true, sequence: 1)
        let manager = h.manager
        // A request that keeps nothing takes the turn and waits for dictation; the question waits for the turn.
        let holding = Task { try await manager.generate(Self.ask(maxTokens: 4)) }
        await eventually { await manager.reservedBytes > 0 }
        var request = Self.ask(String(repeating: "a", count: 1_200), maxTokens: 4)
        request.removals = 0
        let before = h.log.all.count
        let waiting = Task { [request] in try await manager.generate(request) }
        await eventually { await manager.waitingJobs == 1 }

        let clears = h.cacheClears.all.count
        clock.advance(by: ModelManager.reuseIdle)
        await eventually("the five minutes waited for a queued question") { await manager.keepsNothing }
        #expect(h.cacheClears.all.count == clears + 1)
        await h.gate.setGuard(held: false, sequence: 2)
        _ = try await holding.value
        #expect(try await waiting.value.text == "OK")
        // The question read its whole prompt; the request that held the turn read its own.
        var read: [Int: Int] = [:]
        for case .prefill(let runner, let tokens) in h.log.all.dropFirst(before) { read[runner, default: 0] += tokens }
        #expect(read.values.contains(whole))
        #expect(await !manager.keepsNothing)
        // The timer's task reaches the clock a moment after the reply returns.
        await eventually("the reply did not start the five minutes again") { clock.sleeperCount == 1 }
    }

    /// Audit run-2: a lone question that dictation holds before its first step when the five minutes run out has
    /// already started reading, so the drop also stops it from keeping anything.
    @Test func aQuestionHeldByDictationWhenTheFiveMinutesEndKeepsNothing() async throws {
        let clock = ManualClock()
        let h = try await ready(clock: clock)
        _ = try await prefilled(h, 1_200)
        await eventually { clock.sleeperCount == 1 }
        let checkpoints = h.log.checkpoints.withLock { $0 }
        await h.gate.setGuard(held: true, sequence: 1)
        var request = Self.ask(String(repeating: "b", count: 1_200), maxTokens: 4)
        request.removals = 0
        let manager = h.manager
        let asking = Task { [request] in try await manager.generate(request) }
        await eventually { await h.gate.waiterCount == 1 }
        #expect(await !manager.keepsNothing)

        clock.advance(by: ModelManager.reuseIdle)
        await eventually("the five minutes waited for a held question") { await manager.keepsNothing }
        await h.gate.setGuard(held: false, sequence: 2)
        #expect(try await asking.value.text == "OK")
        #expect(h.log.checkpoints.withLock { $0 } == checkpoints)
        #expect(await manager.keepsNothing)
    }

    /// Task 2.10's longest step: a request that may keep nothing (no count, another role, background steps) copies and
    /// restores no state, clears no cache and reserves what it reserved before kept states existed. An Ask request with
    /// a count, the control, makes one copy of a 1,200-token prompt, starts from it the next time, and reserves room
    /// for two states.
    @Test(arguments: zip([ModelRole.agent, .rewrite, .notes, .agent], [nil, 0, 0, 0]))
    func onlyAnAskRequestWithACountDoesReuseWork(role: ModelRole, removals: Int?) async throws {
        let h = try await Self.streaming()
        h.log.stepSeconds.withLock { $0 = 0.001 }
        let manager = h.manager
        let mayKeep = role == .agent && removals != nil
        let clears = h.cacheClears.all.count
        var whole: Int?
        for _ in 0..<2 {
            var request = LLMRequest(
                role: role, messages: userMessage(String(repeating: "a", count: 1_200)), maxTokens: 1_000)
            request.removals = removals
            let before = h.log.all.count
            let running = Task { [request] in try await manager.generate(request) }
            await eventually {
                h.log.all.dropFirst(before).contains { if case .decode = $0 { true } else { false } }
            }
            let reserved = await manager.reservedBytes
            await manager.cancel(requestID: request.id)
            #expect(try await running.value.finish == .cancelled)

            let prefilled = h.log.all.dropFirst(before).reduce(0) {
                if case .prefill(_, let tokens) = $1 { $0 + tokens } else { $0 }
            }
            // The second time an Ask request with a count starts from the copy after its last whole step.
            if let whole { #expect(prefilled == (mayKeep ? whole % 512 : whole)) } else { whole = prefilled }
            let promptTokens = Int64(whole! + 1)
            let (kv, context) = (Int64(1_000), Int(promptTokens) + 1_000)
            let step = role.isInteractive ? Generator.interactiveStepTokens : StepSizer.maximumTokens
            let fresh =
                kv * Int64(context)
                + FitEstimator.prefillTransient(stepTokens: step, context: context, kvBytesPerToken: kv)
            let states = mayKeep ? 2 * (kv * promptTokens + ModelManager.keptStateFixedBytes) : 0
            #expect(reserved == fresh + states)
        }
        #expect(h.log.checkpoints.withLock { $0 } == (mayKeep ? 1 : 0))
        #expect(h.log.restores.withLock { $0 } == (mayKeep ? 1 : 0))
        #expect(await manager.keepsNothing == !mayKeep)
        #expect(h.cacheClears.all.count == clears)
    }

    /// Review finding: a check that unloaded the idle main model gives way to an interactive request, which loads
    /// the main model again instead of waiting 30 s for memory the check holds.
    @Test func anInteractiveRequestDuringACheckThatUnloadedMainLoadsMainAgain() async throws {
        let clock = ManualClock()
        let h = try await Harness(gibibytes: 16, clock: clock)
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        h.loader.reply.withLock { $0 = Array(repeating: 120, count: 100) }
        h.log.stepSeconds.withLock { $0 = 0.02 }
        let manager = h.manager
        let check = Task { try await manager.quickCheck(spec9B) }
        await eventually { clock.sleeperCount >= 1 }
        clock.advance(by: .seconds(300))
        await eventually { await h.residency() == [spec9B.id: .second] }

        // The check model now holds the memory the main model needs.
        h.memory.free.withLock { $0 = 1_000_000_000 }
        h.loader.reply.withLock { $0 = FixtureTokenizer.tokens("OK") }
        let agent = Task {
            try await manager.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        }
        await #expect(throws: LLMServiceError.cancelled) { try await check.value }
        #expect(await h.residency().isEmpty)

        h.log.stepSeconds.withLock { $0 = 0 }
        // Free only once the request waits for it: one that never had to wait does not sleep.
        await eventually { clock.sleeperCount >= 1 }
        h.memory.free.withLock { $0 = 1 << 40 }
        clock.advance(by: .seconds(1))
        let result = try await agent.value
        #expect(result.finish == .stop)
        #expect(result.text == "OK")
        #expect(await h.residency() == [spec4B.id: .main])
        #expect(h.loader.loads.withLock { $0 } == [spec4B.id, spec9B.id, spec4B.id])
    }

    /// Review finding: a load cancelled while the guard is held mid-calibration runs no further step, before or
    /// after the guard is released (D9).
    @Test func aLoadCancelledWhileTheGuardIsHeldMidCalibrationRunsNoFurtherSteps() async throws {
        let h = try await Harness()
        _ = await h.manager.activate(ActivateRequest(spec: spec4B))
        let gate = h.gate
        // Step 1 is the warm-up decode, step 2 calibration's first prefill; a keyDown arrives during it.
        h.log.onStep.withLock {
            $0 = { _, count in
                guard count == 2 else { return }
                let held = DispatchSemaphore(value: 0)
                // The step's own priority, so the wait below is no priority inversion.
                Task.detached(priority: .high) {
                    await gate.setGuard(held: true, sequence: 1)
                    held.signal()
                }
                held.wait()
            }
        }
        let request = LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4)
        let manager = h.manager
        let job = Task { try await manager.generate(request) }
        await eventually { h.log.all.count == 2 }
        try await Task.sleep(for: .milliseconds(50))
        await manager.cancel(requestID: request.id)
        #expect(try await job.value.finish == .cancelled)
        #expect(h.log.all.count == 2)
        await h.gate.setGuard(held: false, sequence: 2)
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.log.all.count == 2)
        #expect(await h.residency().isEmpty)
    }

    @Test func aJobParkedOnTheGateEndsCancelledWhenItsModelIsUnloaded() async throws {
        let h = try await Harness()
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        await h.gate.setGuard(held: true, sequence: 1)
        let parkedRunner = h.log.runnerCount + 1
        let manager = h.manager
        let job = Task {
            try await manager.generate(LLMRequest(role: .notes, messages: userMessage("hello"), maxTokens: 4))
        }
        await eventually { h.log.runnerCount == parkedRunner }
        let unload = Task { await manager.unload() }
        #expect(try await job.value.finish == .cancelled)
        let activate = Task { await manager.activate(ActivateRequest(spec: spec9B, loadNow: true)) }
        try await Task.sleep(for: .milliseconds(50))
        await h.gate.setGuard(held: false, sequence: 2)
        await unload.value
        guard case .ready = await activate.value else {
            Issue.record("the switch after the unload did not load")
            return
        }
        #expect(await h.residency() == [spec9B.id: .main])
        #expect(h.log.steps(of: parkedRunner).isEmpty)
    }

    @Test func theTransactionCoversResidencyAndEndsAfterUnload() async throws {
        let h = try await Harness()
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        _ = try await h.manager.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        #expect(h.transaction.events.all == ["begin"])
        await h.manager.unload()
        #expect(h.transaction.events.all == ["begin", "end"])
    }

    @Test func embeddingsAndCleanupAreRefusedWithoutALoad() async throws {
        let h = try await Harness()
        _ = await h.manager.activate(ActivateRequest(spec: spec4B))
        for role in [ModelRole.embeddings, .cleanup] {
            await #expect(throws: LLMServiceError.unsupportedRole) {
                try await h.manager.generate(LLMRequest(role: role, messages: userMessage("hi"), maxTokens: 4))
            }
        }
        #expect(h.loader.loads.withLock { $0 }.isEmpty)
    }

    @Test func cancelByRequestIDEndsCancelled() async throws {
        let h = try await Harness()
        h.loader.reply.withLock { $0 = Array(repeating: 120, count: 1_000) }
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        h.log.stepSeconds.withLock { $0 = 0.005 }
        let request = LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 1_000)
        let manager = h.manager
        let job = Task { try await manager.generate(request) }
        try await Task.sleep(for: .milliseconds(50))
        await manager.cancel(requestID: request.id)
        #expect(try await job.value.finish == .cancelled)
    }

    /// A request takes three hops to reach the manager and its cancel one, so Stop pressed right after Return can
    /// arrive first. The job still ends cancelled instead of writing to its token limit (add-voice-commands build
    /// note 52).
    @Test func aCancelThatArrivesBeforeItsJobStillEndsIt() async throws {
        let h = try await Harness()
        h.loader.reply.withLock { $0 = Array(repeating: 120, count: 1_000) }
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        let request = LLMRequest(role: .rewrite, messages: userMessage("hi"), maxTokens: 1_000)
        await h.manager.cancel(requestID: request.id)
        let result = try await h.manager.generate(request)
        #expect(result.finish == .cancelled)
        // It is used once: the next request with another id runs.
        let next = try await h.manager.generate(LLMRequest(role: .rewrite, messages: userMessage("hi"), maxTokens: 4))
        #expect(next.finish != .cancelled)
    }

    @Test func anEarlyCancelExpires() async throws {
        let clock = ManualClock()
        let h = try await Harness(clock: clock)
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        let request = LLMRequest(role: .rewrite, messages: userMessage("hi"), maxTokens: 4)
        await h.manager.cancel(requestID: request.id)
        clock.advance(by: ModelManager.earlyCancelLifetime)
        #expect(try await h.manager.generate(request).finish != .cancelled)
    }

    @Test func noSelectionIsALoadFailure() async throws {
        let h = try await Harness()
        await #expect(throws: LLMServiceError.loadFailed("no main model")) {
            try await h.manager.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        }
    }

    @Test func aMalformedSpecIsRefused() async throws {
        let h = try await Harness()
        let spec = ModelSpec(
            id: spec4B.id, repo: spec4B.repo, revision: "main", files: spec4B.files, license: spec4B.license,
            attribution: spec4B.attribution)
        #expect(await h.manager.activate(ActivateRequest(spec: spec, loadNow: true)) == .refused(.malformedSpec))
        let file = spec4B.files[0]
        for path in ["../model.safetensors", "/etc/model.safetensors", "a//b", "./model.safetensors"] {
            let escaping = ModelSpec(
                id: spec4B.id, repo: spec4B.repo, revision: spec4B.revision,
                files: [ModelFile(path: path, size: file.size, sha256: file.sha256)], license: spec4B.license,
                attribution: spec4B.attribution)
            #expect(
                await h.manager.activate(ActivateRequest(spec: escaping, loadNow: true)) == .refused(.malformedSpec))
        }
        let repo = ModelSpec(
            id: spec4B.id, repo: "test/../..", revision: spec4B.revision, files: spec4B.files,
            license: spec4B.license, attribution: spec4B.attribution)
        #expect(await h.manager.activate(ActivateRequest(spec: repo, loadNow: true)) == .refused(.malformedSpec))
    }

    // MARK: Fair share and reservations (add-ask D5)

    /// A harness with the 4B model resident and replies long enough for any test below.
    private static func streaming(clock: ManualClock? = nil) async throws -> Harness {
        let h = try await Harness(clock: clock)
        h.loader.reply.withLock { $0 = Array(repeating: 120, count: 2_000) }
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        return h
    }

    private static func ask(_ text: String = "hi", maxTokens: Int) -> LLMRequest {
        LLMRequest(role: .agent, messages: userMessage(text), maxTokens: maxTokens)
    }

    /// Submits `requests` while the guard holds the first one at its first boundary, so all of them are queued
    /// before any step runs, then opens the guard.
    private static func startTogether(_ h: Harness, _ requests: [LLMRequest]) async -> [Task<LLMResult, any Error>] {
        await h.gate.setGuard(held: true, sequence: 1)
        let manager = h.manager
        var tasks: [Task<LLMResult, any Error>] = []
        for (index, request) in requests.enumerated() {
            tasks.append(Task { try await manager.generate(request) })
            await eventually { await manager.waitingJobs == index }
        }
        await h.gate.setGuard(held: false, sequence: 2)
        return tasks
    }

    @Test(arguments: [2, 3]) func interactiveJobsShareDecodeStepsWithin20Percent(count: Int) async throws {
        let h = try await Self.streaming()
        let first = h.log.runnerCount + 1
        let tasks = await Self.startTogether(h, (0..<count).map { _ in Self.ask(maxTokens: 200) })
        for task in tasks {
            let result = try await task.value
            #expect(result.finish == .length)
            #expect(result.stats.generatedTokens == 200)
        }
        let runners = Array(first..<(first + count))
        let steps = h.log.all
        // Shares while every job still runs: up to the last step of the first job to finish.
        let end = runners.map { runner in steps.lastIndex { $0.runner == runner }! }.min()!
        let shares = runners.map { runner in steps[...end].filter { $0 == .decode(runner: runner) }.count }
        let mean = Double(shares.reduce(0, +)) / Double(count)
        for share in shares {
            #expect(abs(Double(share) - mean) <= mean * 0.2, "decode shares \(shares)")
        }
    }

    @Test func aLongPrefillDelaysAnotherJobsNextDecodeByAtMostOneStep() async throws {
        let h = try await Self.streaming()
        h.log.stepSeconds.withLock { $0 = 0.001 }
        let manager = h.manager
        let a = h.log.runnerCount + 1
        let writing = Task { try await manager.generate(Self.ask(maxTokens: 1_000)) }
        await eventually { h.log.steps(of: a).filter { $0 == .decode(runner: a) }.count >= 5 }
        let b = h.log.runnerCount + 1
        let long = try await manager.generate(Self.ask(String(repeating: "a", count: 4_096), maxTokens: 4))
        #expect(long.finish == .length)
        let steps = h.log.all
        let bPrefills = steps.indices.filter {
            if case .prefill(b, _) = steps[$0] { return true }
            return false
        }
        #expect(bPrefills.count >= 8)
        // Between two of B's prefill steps A decodes again, so A's next decode waits at most one prefill step.
        for (earlier, later) in zip(bPrefills, bPrefills.dropFirst()) {
            #expect(steps[earlier..<later].contains(.decode(runner: a)), "prefill steps \(earlier) and \(later)")
        }
        writing.cancel()
        _ = try await writing.value
    }

    @Test func aGuardHoldStopsEveryInteractiveJobWithinOneStep() async throws {
        let h = try await Self.streaming()
        let gate = h.gate
        let start = h.log.all.count
        let holdAt = start + 60
        h.log.onStep.withLock {
            $0 = { _, count in
                guard count == holdAt else { return }
                let held = DispatchSemaphore(value: 0)
                Task.detached(priority: .high) {
                    await gate.setGuard(held: true, sequence: 3)
                    held.signal()
                }
                held.wait()
            }
        }
        let first = h.log.runnerCount + 1
        let tasks = await Self.startTogether(h, [Self.ask(maxTokens: 200), Self.ask(maxTokens: 200)])
        await eventually { h.log.all.count >= holdAt }
        try await Task.sleep(for: .milliseconds(200))
        #expect(h.log.all.count == holdAt)
        // Both jobs had started before the hold.
        #expect(!h.log.steps(of: first).isEmpty && !h.log.steps(of: first + 1).isEmpty)
        await gate.setGuard(held: false, sequence: 4)
        for task in tasks { #expect(try await task.value.finish == .length) }
    }

    @Test func backgroundNeverRunsWhileAnInteractiveJobWaits() async throws {
        let h = try await Self.streaming()
        let first = h.log.runnerCount + 1
        let notes = LLMRequest(role: .notes, messages: userMessage("summary"), maxTokens: 4)
        let tasks = await Self.startTogether(h, [Self.ask(maxTokens: 120), Self.ask(maxTokens: 120), notes])
        for task in tasks { _ = try await task.value }
        let steps = h.log.all
        let interactiveEnd = steps.lastIndex { $0.runner == first || $0.runner == first + 1 }!
        let backgroundStart = steps.firstIndex { $0.runner == first + 2 }!
        #expect(backgroundStart > interactiveEnd)
    }

    @Test func secondStreamWaitsWithoutStallingFirst() async throws {
        let clock = ManualClock()
        let h = try await Self.streaming(clock: clock)
        h.log.stepSeconds.withLock { $0 = 0.001 }
        let manager = h.manager
        let a = h.log.runnerCount + 1
        let writing = Task { try await manager.generate(Self.ask(maxTokens: 1_000)) }
        await eventually { await manager.reservedBytes > 0 }
        let reserved = await manager.reservedBytes
        // A's reservation leaves no room for B beside the 1 GiB margin.
        h.memory.free.withLock { $0 = (1 << 30) + reserved + reserved / 2 }

        let phases = Recorder<LLMStreamEvent.Kind>()
        let waiting = Task {
            try await manager.generate(Self.ask(maxTokens: 4)) { phases.append($0) }
        }
        await eventually { phases.all.contains(.phase(.waitingForMemory)) }
        await eventually { clock.sleeperCount >= 1 }
        let before = h.log.steps(of: a).count
        await eventually("the first stream stalled") { h.log.steps(of: a).count >= before + 40 }
        #expect(h.log.runnerCount == a)

        h.memory.free.withLock { $0 = 1 << 40 }
        clock.advance(by: .seconds(1))
        let second = try await waiting.value
        #expect(second.finish == .length)
        #expect(phases.all.contains(.phase(.writing)))
        writing.cancel()
        _ = try await writing.value
    }

    @Test func reservationsNeverOvercommit() async throws {
        let h = try await Self.streaming()
        h.log.stepSeconds.withLock { $0 = 0.001 }
        let manager = h.manager
        let first = Task { try await manager.generate(Self.ask(maxTokens: 150)) }
        await eventually { await manager.reservedBytes > 0 }
        let peak = await manager.reservedBytes
        // Room for one reservation and a half beside the 1 GiB margin.
        let free = (1 << 30) + peak + peak / 2
        h.memory.free.withLock { $0 = free }
        let others = [
            Task { try await manager.generate(Self.ask(maxTokens: 150)) },
            Task { try await manager.generate(Self.ask(maxTokens: 150)) },
        ]
        let highest = Mutex(Int64(0))
        let watch = Task {
            while !Task.isCancelled {
                let reserved = await manager.reservedBytes
                highest.withLock { $0 = max($0, reserved) }
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        for task in [first] + others { #expect(try await task.value.finish == .length) }
        watch.cancel()
        #expect(highest.withLock { $0 } == peak)
        #expect(highest.withLock { $0 } <= free - (1 << 30))
        #expect(await manager.reservedBytes == 0)
    }

    @Test func aCancelledJobsReservationIsReleased() async throws {
        let h = try await Self.streaming()
        h.log.stepSeconds.withLock { $0 = 0.002 }
        let manager = h.manager
        let request = Self.ask(maxTokens: 1_000)
        let job = Task { try await manager.generate(request) }
        await eventually { await manager.reservedBytes > 0 }
        await manager.cancel(requestID: request.id)
        #expect(try await job.value.finish == .cancelled)
        #expect(await manager.reservedBytes == 0)
    }

    // MARK: Loading while the owner types (speed-up-answers D2)

    static func load(_ spec: ModelSpec) -> LLMRequest {
        var request = LLMRequest(role: .agent, messages: userMessage("Hello"), maxTokens: 0)
        request.expectedModelID = spec.id
        return request
    }

    @Test func aRequestForNoTokensOnlyLoadsTheModel() async throws {
        let h = try await Harness()
        #expect(await h.manager.activate(ActivateRequest(spec: spec4B)) == .selected)
        await h.gate.setGuard(held: true, sequence: 1)
        let manager = h.manager
        let early = Task { try await manager.generate(Self.load(spec4B)) }
        try await Task.sleep(for: .milliseconds(50))
        // Dictation goes first.
        #expect(h.loader.loads.withLock { $0 }.isEmpty)
        await h.gate.setGuard(held: false, sequence: 2)
        #expect(try await early.value.text.isEmpty)
        #expect(h.loader.loads.withLock { $0 } == [spec4B.id])

        // With the model there, nothing happens at all.
        let runners = h.log.runnerCount
        let steps = h.log.all.count
        _ = try await manager.generate(Self.load(spec4B))
        #expect(h.log.runnerCount == runners && h.log.all.count == steps)
        let reply = try await manager.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        #expect(reply.text == "OK" && reply.stats.loadMilliseconds == 0)
        #expect(await h.residency() == [spec4B.id: .main])
        #expect(h.loader.loads.withLock { $0 } == [spec4B.id])
    }

    /// It must not hold the turn of the question it was meant to speed up.
    @Test func aRequestForNoTokensNeverWaitsForMemory() async throws {
        let clock = ManualClock()
        let h = try await Harness(clock: clock)
        #expect(await h.manager.activate(ActivateRequest(spec: spec4B)) == .selected)
        h.memory.free.withLock { $0 = 2 << 30 }
        await #expect(throws: LLMServiceError.notEnoughMemory(neededBytes: 3_000_000_000, freeBytes: 2 << 30)) {
            try await h.manager.generate(Self.load(spec4B))
        }
        #expect(clock.sleeperCount == 0)

        // The question itself still waits for memory, as before.
        let manager = h.manager
        let question = Task {
            try await manager.generate(LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4))
        }
        await eventually { clock.sleeperCount == 1 }
        h.memory.free.withLock { $0 = 1 << 40 }
        clock.advance(by: .seconds(1))
        #expect(try await question.value.text == "OK")
    }

    /// The question may unload the search model for its own; typing may not.
    @Test func aRequestForNoTokensLeavesTheSearchModelAlone() async throws {
        let h = try await Harness()
        #expect(await h.manager.activate(ActivateRequest(spec: spec4B)) == .selected)
        let search = fakeSpec("search", bytes: 1_000_000_000)
        _ = try await h.manager.embed(
            EmbeddingRequest(spec: search, texts: ["q"], purpose: .query, dimensions: 4))
        // Enough only with the search model's memory.
        h.memory.free.withLock { $0 = 3_500_000_000 }
        await #expect(throws: LLMServiceError.notEnoughMemory(neededBytes: 3_000_000_000, freeBytes: 3_500_000_000)) {
            try await h.manager.generate(Self.load(spec4B))
        }
        #expect(h.loader.loads.withLock { $0 } == [search.id])
        #expect(h.cacheClears.all.isEmpty)
    }

    /// On 16 GB the model of this one reply replaces the main model while it is used. That waits for the question.
    @Test func aRequestForNoTokensNeverReplacesTheMainModel() async throws {
        let main = ModelRegistry.qwen35_4B
        let other = ModelRegistry.qwen35_9B
        let small = try await Harness(gibibytes: 16)
        _ = await small.manager.activate(ActivateRequest(spec: main, loadNow: true))
        await #expect(throws: LLMServiceError.self) { try await small.manager.generate(Self.load(other)) }
        #expect(await small.residency() == [main.id: .main])

        let large = try await Harness()
        _ = await large.manager.activate(ActivateRequest(spec: main, loadNow: true))
        _ = try await large.manager.generate(Self.load(other))
        #expect(await large.residency() == [main.id: .main, other.id: .second])

        // Another second model would push that one out.
        let third = try #require(ModelRegistry.languageModels.first { $0.id != main.id && $0.id != other.id })
        await #expect(throws: LLMServiceError.loadFailed("model busy")) {
            try await large.manager.generate(Self.load(third))
        }
        #expect(await large.residency() == [main.id: .main, other.id: .second])
    }

    // MARK: Tools (add-agent-tools D2)

    private static let openItem = ToolCallTests.tools[1]

    private static func withTools(_ request: LLMRequest, _ tools: [LLMTool] = [ModelManagerTests.openItem])
        -> LLMRequest
    {
        var request = request
        request.tools = tools
        return request
    }

    /// A harness whose model teaches Qwen's calls and answers `reply`.
    private static func calling(_ reply: String) async throws -> Harness {
        let h = try await Harness()
        h.loader.toolCallFormat.withLock { $0 = .xmlFunction }
        h.loader.reply.withLock { $0 = FixtureTokenizer.tokens(reply) }
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        return h
    }

    private static func text(_ events: [LLMStreamEvent.Kind]) -> String {
        events.map { if case .text(let text) = $0 { text } else { "" } }.joined()
    }

    @Test func onlyTextOutsideACallIsStreamed() async throws {
        let call = ToolCallTests.call("open_item", [("item", "3")])
        let reply = "Let me look.\n\n" + call + "\nOne moment."
        let h = try await Self.calling(reply)
        // Longer than `StreamingText.interval`, so text goes out while the call is being written.
        h.log.stepSeconds.withLock { $0 = 0.005 }
        let events = Recorder<LLMStreamEvent.Kind>()

        let result = try await h.manager.generate(Self.withTools(Self.ask(maxTokens: 500))) { events.append($0) }

        #expect(result.finish == .stop)
        #expect(result.text == "Let me look.\n\n\nOne moment.")
        #expect(result.calls == [LLMToolCall(name: "open_item", arguments: #"{"item":3}"#)])
        #expect(result.malformedCalls == 0)
        let streamed = Self.text(events.all)
        #expect(streamed.hasPrefix("Let me look."))
        #expect(result.text.hasPrefix(streamed))
    }

    /// The client corrects a preview only when the reply ends, so the stream itself must not show a call.
    @Test(arguments: [[ModelManagerTests.openItem], []]) func aCallAfterAStrayBacktickIsNotStreamed(
        tools: [LLMTool]
    ) async throws {
        let call = ToolCallTests.call("open_item", [("item", "3")])
        let h = try await Self.calling("Press the ` key.\n\n" + call + "\n" + ToolCallReaderTests.bare + "\nDone.")
        h.log.stepSeconds.withLock { $0 = 0.005 }
        let events = Recorder<LLMStreamEvent.Kind>()

        let result = try await h.manager.generate(Self.withTools(Self.ask(maxTokens: 500), tools)) { events.append($0) }

        #expect(result.text == "Press the ` key.\n\n\n\nDone.")
        #expect(result.calls.count == tools.count && result.malformedCalls == 2 - tools.count)
        let streamed = Self.text(events.all)
        #expect(streamed.hasPrefix("Press the ` key.") && result.text.hasPrefix(streamed))
    }

    @Test func aCallCutOffAtTheLimitIsCounted() async throws {
        let call = ToolCallTests.call("open_item", [("item", "3")])
        let h = try await Self.calling(call)
        let result = try await h.manager.generate(Self.withTools(Self.ask(maxTokens: call.utf8.count - 20)))
        #expect(result.finish == .length)
        #expect(result.text.isEmpty && result.calls.isEmpty)
        #expect(result.malformedCalls == 1)
    }

    @Test func cancellingDuringACallGivesNoCall() async throws {
        let h = try await Self.calling(
            ToolCallTests.call("open_item", [("item", String(repeating: "3", count: 2_000))]))
        h.log.stepSeconds.withLock { $0 = 0.002 }
        let manager = h.manager
        let request = Self.withTools(Self.ask(maxTokens: 4_000))
        let events = Recorder<LLMStreamEvent.Kind>()
        let runner = h.log.runnerCount + 1
        let job = Task { try await manager.generate(request) { events.append($0) } }
        await eventually { h.log.steps(of: runner).count > 60 }
        await manager.cancel(requestID: request.id)
        let result = try await job.value
        #expect(result.finish == .cancelled)
        #expect(result.calls.isEmpty && result.malformedCalls == 0)
        #expect(Self.text(events.all).isEmpty)
    }

    /// The last round of a run offers none, but the model has seen calls and may still write one.
    @Test func anEmptyToolListKeepsCallsOutOfTheText() async throws {
        let h = try await Self.calling("Done. " + ToolCallTests.call("open_item", [("item", "3")]))
        let result = try await h.manager.generate(Self.withTools(Self.ask(maxTokens: 500), []))
        #expect(result.text == "Done. ")
        #expect(result.calls.isEmpty && result.malformedCalls == 1)
    }

    @Test func aTemplateWithoutCallsRefusesTools() async throws {
        let h = try await Harness()
        _ = await h.manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        let manager = h.manager
        await #expect(throws: LLMServiceError.toolsUnsupported) {
            try await manager.generate(Self.withTools(Self.ask(maxTokens: 4)))
        }
        #expect(await manager.reservedBytes == 0)
        #expect(try await manager.generate(Self.ask(maxTokens: 4)).text == "OK")
    }

    /// Nothing changes for a request without tools: the same prompt, and a reply that is not read for calls.
    @Test func aRequestWithoutToolsIsAnsweredAsBefore() async throws {
        let reply = "Let me look. " + ToolCallTests.call("open_item", [("item", "3")])
        let h = try await Self.calling(reply)
        let events = Recorder<LLMStreamEvent.Kind>()
        let result = try await h.manager.generate(Self.ask(maxTokens: 500)) { events.append($0) }
        #expect(result == LLMResult(text: reply, finish: .stop, stats: result.stats))
        #expect(Self.text(events.all) == reply)
        let prompt = try await FixtureTokenizer.load().render([["role": "user", "content": "hi"]], tools: nil)
        #expect(result.stats.promptTokens == prompt.count)
    }

    /// The fixture's template writes no calls; `ToolCallTests.theTemplateWritesAnEarlierCall` covers those.
    @Test func theToolsAndResultsAreInThePrompt() async throws {
        let h = try await Self.calling("OK")
        let call = LLMToolCall(name: "open_item", arguments: #"{"item":3}"#)
        var request = Self.withTools(Self.ask(maxTokens: 4))
        request.messages += [
            LLMMessage(role: .assistant, content: "Let me look.", calls: [call]),
            LLMMessage(role: .tool, content: "[3] Pier"),
        ]
        let result = try await h.manager.generate(request)
        let prompt = try await FixtureTokenizer.load().render(
            [
                ["role": "user", "content": "hi"], ["role": "assistant", "content": "Let me look."],
                ["role": "tool", "content": "[3] Pier"],
            ], tools: [Self.openItem.templateValue()])
        #expect(result.stats.promptTokens == prompt.count)
    }
}
