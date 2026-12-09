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
        h.memory.free.withLock { $0 = 1 << 40 }
        await eventually { clock.sleeperCount >= 1 }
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
}
