import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloLLMEngine

/// A check beside other loads and under a memory warning (update-model-picks D5).
@Suite(.timeLimit(.minutes(1))) struct CheckMemoryTests {
    /// A check whose model stays loaded for about 0.2 s: one step blocks while `during` runs.
    private func blockOneStep(_ h: Harness, during: @escaping @Sendable () async -> Void) -> Recorder<Bool> {
        let done = Recorder<Bool>()
        let first = Mutex(true)
        h.log.onStep.withLock {
            $0 = { _, _ in
                let isFirst = first.withLock { value in
                    defer { value = false }
                    return value
                }
                guard isFirst else { return }
                Task {
                    await during()
                    done.append(true)
                }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        return done
    }

    /// The check's own load brings the warning: paused, it would keep the memory and so the warning.
    @Test func aWarningLetsACheckWithItsModelFinish() async throws {
        let h = try await Harness(clock: ManualClock())
        let manager = h.manager
        let warned = blockOneStep(h) { await manager.handlePressure(.warning) }
        let check = Task { try await manager.quickCheck(spec9B) }
        await eventually { !warned.all.isEmpty }
        await eventually { await h.residency().isEmpty }
        check.cancel()
        #expect(try await check.value.passed)
        #expect(await manager.status().pressure == .warning)
    }

    /// The same when the warning comes while the check waits behind a question for another model.
    @Test func aWarningLetsACheckFinishAfterAQuestion() async throws {
        let h = try await Harness(clock: ManualClock())
        let manager = h.manager
        _ = await manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        let question = Mutex<Task<LLMResult, any Error>?>(nil)
        let reading = Mutex(false)
        let warning = Mutex<Task<Void, Never>?>(nil)
        // Steps run on the manager, so what a step starts has its turn when the step ends.
        h.log.onStep.withLock {
            $0 = { _, _ in
                if question.withLock({ $0 }) == nil {
                    question.withLock {
                        $0 = Task {
                            try await manager.generate(
                                LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4),
                                events: { if $0 == .phase(.prefill) { reading.withLock { $0 = true } } })
                        }
                    }
                    Thread.sleep(forTimeInterval: 0.2)
                } else if reading.withLock({ $0 }), warning.withLock({ $0 }) == nil {
                    warning.withLock { $0 = Task { await manager.handlePressure(.warning) } }
                    Thread.sleep(forTimeInterval: 0.2)
                }
            }
        }
        let check = Task { try await manager.quickCheck(spec9B) }
        await eventually { warning.withLock { $0 } != nil }
        #expect(try await question.withLock { $0 }?.value.text == "OK")
        await warning.withLock { $0 }?.value
        await eventually { await h.residency() == [spec4B.id: .main] }
        check.cancel()
        #expect(try await check.value.passed)
    }

    enum Request: CaseIterable { case main, sameModel, second }

    /// While a check reads its weights the memory still looks free. The request must not load beside it.
    @Test(arguments: Request.allCases) func anActivationDuringACheckNeverLoadsBesideIt(request: Request) async throws {
        let h = try await Harness(gibibytes: 16)
        let manager = h.manager
        h.memory.free.withLock { $0 = 7_500_000_000 }
        let wanted = ActivateRequest(
            spec: request == .sameModel ? spec9B : spec4B, slot: request == .second ? .second : .main,
            initiator: .background, loadNow: true)
        let activation = Mutex<Task<SwitchOutcome, Never>?>(nil)
        h.loader.willLoad.withLock {
            $0 = { id in
                guard id == spec9B.id, activation.withLock({ $0 == nil }) else { return }
                activation.withLock { $0 = Task { await manager.activate(wanted) } }
                await eventually { await manager.waitingJobs == 1 }
                // With the check's model gone again, the 4B fits and the 9B does not.
                h.memory.free.withLock { $0 = 4_500_000_000 }
            }
        }
        let check = Task { try await manager.quickCheck(spec9B) }
        await #expect(throws: LLMServiceError.cancelled) { try await check.value }
        let outcome = await activation.withLock { $0 }?.value
        if request == .sameModel {
            #expect(outcome == .queued(neededBytes: 6_000_000_000, freeBytes: 4_500_000_000))
            #expect(await h.residency().isEmpty)
        } else {
            #expect(await h.residency() == [spec4B.id: wanted.slot])
        }
        #expect(h.loader.inMemory.most == 1)
        #expect(await manager.waitingJobs == 0)
    }

    /// A question for a second model ends a check that runs beside the main one, and is answered.
    @Test func aQuestionForASecondModelEndsTheCheck() async throws {
        let h = try await Harness()
        let manager = h.manager
        let wanted = ModelRegistry.qwen35_4B
        _ = await manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        let question = Mutex<Task<LLMResult, any Error>?>(nil)
        h.loader.willLoad.withLock {
            $0 = { id in
                guard id == spec9B.id else { return }
                question.withLock {
                    $0 = Task {
                        var request = LLMRequest(role: .agent, messages: userMessage("hi"), maxTokens: 4)
                        request.expectedModelID = wanted.id
                        return try await manager.generate(request)
                    }
                }
                await eventually { await manager.waitingJobs == 1 }
            }
        }
        let check = Task { try await manager.quickCheck(spec9B) }
        await #expect(throws: LLMServiceError.cancelled) { try await check.value }
        let result = try await question.withLock { $0 }?.value
        #expect(result?.stats.modelID == wanted.id)
        #expect(await h.residency() == [spec4B.id: .main, wanted.id: .second])
        #expect(h.loader.inMemory.most == 2)
    }

    /// The main model comes back after a second one borrowed its place: a check beside that one ends first.
    @Test func theMainModelComesBackWithoutACheckBesideIt() async throws {
        let clock = ManualClock()
        let h = try await Harness(clock: clock)
        let manager = h.manager
        let main = fakeSpec("20gb", bytes: 20_000_000_000)
        let second = fakeSpec("18gb", bytes: 18_000_000_000)
        _ = await manager.activate(ActivateRequest(spec: main, loadNow: true))
        _ = await manager.activate(ActivateRequest(spec: second, slot: .second, loadNow: true))
        #expect(await h.residency() == [second.id: .second])
        await eventually { clock.sleeperCount >= 1 }
        h.loader.willLoad.withLock {
            $0 = { id in
                guard id == spec4B.id else { return }
                clock.advance(by: .seconds(300))
                await eventually { await manager.waitingJobs == 1 }
            }
        }
        let check = Task { try await manager.quickCheck(spec4B) }
        await #expect(throws: LLMServiceError.cancelled) { try await check.value }
        await eventually { await h.residency() == [main.id: .main] }
        #expect(h.loader.loads.withLock { $0 } == [main.id, second.id, spec4B.id, main.id])
        #expect(h.loader.inMemory.most == 2)
    }

    /// A switch whose memory went while it waited for its turn leaves the main model as it is.
    @Test func aSwitchThatNoLongerFitsKeepsTheMainModel() async throws {
        let h = try await Harness(gibibytes: 16)
        let manager = h.manager
        _ = await manager.activate(ActivateRequest(spec: spec4B, loadNow: true))
        let turn = Gate()
        let busy = Task { try await manager.submit(.interactive) { await turn.wait() } }
        try await Task.sleep(for: .milliseconds(50))
        let activation = Task { await manager.activate(ActivateRequest(spec: spec9B, loadNow: true)) }
        await eventually { await manager.waitingJobs == 1 }
        h.memory.free.withLock { $0 = 1_000_000_000 }
        turn.open()
        try await busy.value
        #expect(await activation.value == .queued(neededBytes: 6_000_000_000, freeBytes: 4_000_000_000))
        #expect(await h.residency() == [spec4B.id: .main])
        #expect(h.loader.loads.withLock { $0 } == [spec4B.id])
    }

    /// The model loads for a summary while its check waits for memory: the check uses it and loads nothing.
    @Test func aWaitingCheckUsesTheModelThatLoadedMeanwhile() async throws {
        let clock = ManualClock()
        let h = try await Harness(gibibytes: 16, clock: clock)
        let manager = h.manager
        h.memory.free.withLock { $0 = 1_000_000_000 }
        let check = Task { try await manager.quickCheck(spec9B) }
        await eventually { clock.sleeperCount >= 1 }
        h.memory.free.withLock { $0 = 7_500_000_000 }
        _ = await manager.activate(ActivateRequest(spec: spec9B, initiator: .background, loadNow: true))
        h.memory.free.withLock { $0 = 1_500_000_000 }
        clock.advance(by: ModelManager.memoryPoll)
        let ended = Mutex(false)
        let result = Task {
            defer { ended.withLock { $0 = true } }
            return try await check.value
        }
        await eventually { ended.withLock { $0 } }
        check.cancel()
        #expect(try await result.value.passed)
        #expect(h.loader.loads.withLock { $0 } == [spec9B.id])
        #expect(await h.residency() == [spec9B.id: .main])
    }
}
